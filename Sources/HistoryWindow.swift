import AppKit
import Carbon
import ImageIO
import SwiftUI

/// The History window: keyboard routing, the list model, lazy thumbnails and file checks.
/// Everything that writes the clipboard or pastes goes through the closures AppDelegate sets.
final class HistoryWindowController: NSObject, NSWindowDelegate {
    // Set by AppDelegate.
    var restore: (ClipEntry) -> Bool = { _ in false }
    /// ⌥↩: a fixed terminal copy's original text back on the clipboard.
    var restoreOriginal: (ClipEntry) -> Bool = { _ in false }
    /// Brings the app forward and presses ⌘V in it (or says "copied" when it can't).
    var paste: (NSRunningApplication?) -> Void = { _ in }
    /// Writes plain text to the clipboard (and history). Returns false on failure.
    var copyString: (String) -> Bool = { _ in false }
    var showError: (String) -> Void = { _ in }
    var resume: () -> Void = {}
    var copyKey: () -> String? = { nil }

    private let store: ClipStore
    private let settings: HistorySettings
    private let model = HistoryViewModel()
    private var panel: HistoryPanel?
    /// The app that was in front when History opened: where ↩ pastes.
    private(set) var previousApp: NSRunningApplication?
    private var rowCache: [UUID: HistoryRow] = [:]
    private var missingFiles: [UUID: Bool] = [:]
    private var imageSizes: [UUID: CGSize] = [:]
    private var loading = Set<UUID>()
    private let thumbnails = NSCache<NSUUID, NSImage>()
    private var reloadScheduled = false

    init(store: ClipStore, settings: HistorySettings) {
        self.store = store
        self.settings = settings
        super.init()
        thumbnails.countLimit = 300
        model.onQueryChange = { [weak self] query in
            self?.model.query = query
            self?.reload()
        }
        model.onFilterChange = { [weak self] filter in
            self?.model.filter = filter
            self?.reload()
        }
        model.onSelect = { [weak self] id in
            self?.model.selectedID = id
            // A click on a card moves focus to the list, so ⌫ deletes it.
            self?.panel?.makeFirstResponder(nil)
        }
        model.onActivate = { [weak self] id in
            self?.model.selectedID = id
            self?.choose(paste: true)
        }
        model.onResume = { [weak self] in
            self?.resume()
            self?.reload()
        }
        model.onClear = { [weak self] in self?.clearConfirmed() }
        model.onCancelClear = { [weak self] in self?.model.confirmingClear = false }
        model.onRowAppear = { [weak self] id in self?.loadDetails(id) }
    }

    var isVisible: Bool { panel?.isVisible == true }
    var isKey: Bool { panel?.isKeyWindow == true }

    // MARK: Showing

    /// Opens History in front of the current app (or closes it when it's already in front).
    /// `confirmClear` opens it with "Clear all N copies?" up.
    func toggle(confirmClear: Bool = false) {
        if isKey && !confirmClear { dismiss(); return }
        let front = NSWorkspace.shared.frontmostApplication
        if !isVisible {
            previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        }
        let panel = self.panel ?? makePanel()
        // Fresh times, file checks and size limits each time it opens.
        rowCache.removeAll()
        missingFiles.removeAll()
        model.query = ""
        model.searchField?.stringValue = ""
        model.filter = .all
        model.selectedID = nil
        model.confirmingClear = confirmClear && !store.entries.isEmpty
        if !settings.historyPaused { store.captureNow() }
        store.applyLimits()
        reload()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.async { [weak self] in self?.focusSearch() }
    }

    func dismiss() {
        panel?.orderOut(nil)
        model.confirmingClear = false
        model.thumbnails.removeAll()
        previousApp?.activate(options: [])
    }

    /// ⌘W or the close button: hand focus back like Esc does.
    func windowWillClose(_ notification: Notification) {
        model.confirmingClear = false
        model.thumbnails.removeAll()
        previousApp?.activate(options: [])
    }

    /// After history changed elsewhere (pause, clear from Settings).
    func refresh() {
        guard isVisible else { return }
        reload()
    }

    private func makePanel() -> HistoryPanel {
        let panel = HistoryPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 660),
                                 styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = "Clipboard History"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.minSize = NSSize(width: 600, height: 420)
        panel.isReleasedWhenClosed = false
        // On the Space you're on, and over a full-screen app; above other windows while it's open.
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.level = .floating
        panel.delegate = self
        // Pluck sets this window's size itself. Without this, SwiftUI and the window keep resizing each
        // other and AppKit aborts the app (crash 3 Dec 18:17, NSWindow _postWindowNeedsUpdateConstraints).
        let host = NSHostingView(rootView: HistoryView(model: model))
        host.sizingOptions = []
        panel.contentView = host
        panel.center()
        panel.navigate = { [weak self] offset in self?.move(offset) }
        panel.choose = { [weak self] paste in self?.choose(paste: paste) }
        panel.chooseOriginal = { [weak self] in self?.chooseOriginal() }
        panel.markdown = { [weak self] in self?.copyMarkdown() }
        panel.dismissPicker = { [weak self] in self?.dismiss() }
        panel.deleteSelection = { [weak self] in self?.deleteSelected() }
        panel.searchText = { [weak self] in self?.model.query ?? "" }
        panel.clearSearch = { [weak self] in
            self?.model.query = ""
            self?.model.searchField?.stringValue = ""
            self?.reload()
        }
        panel.focusSearch = { [weak self] in self?.focusSearch() }
        panel.searchField = { [weak self] in self?.model.searchField }
        panel.confirming = { [weak self] in self?.model.confirmingClear == true }
        panel.confirmClear = { [weak self] in self?.clearConfirmed() }
        panel.cancelClear = { [weak self] in self?.model.confirmingClear = false }
        self.panel = panel
        return panel
    }

    private func focusSearch() {
        guard let field = model.searchField else { return }
        panel?.makeFirstResponder(field)
    }

    // MARK: List

    private func reload() {
        let now = Date()
        let entries = store.search(model.query.trimmingCharacters(in: .whitespacesAndNewlines))
        let listing = HistoryListing.make(entries, filter: model.filter, now: now) { entry in
            if let row = rowCache[entry.id] { return row }
            let row = HistoryRow.make(entry, now: now, missingFiles: missingFiles[entry.id] ?? false, imageSize: imageSizes[entry.id])
            rowCache[entry.id] = row
            return row
        }
        model.listing = listing
        model.totalCount = store.entries.count
        model.paused = settings.historyPaused
        model.pasteTarget = previousApp?.localizedName
        model.copyKey = copyKey()
        let ids = listing.ids
        if model.selectedID.map({ !ids.contains($0) }) ?? true { model.selectedID = ids.first }
    }

    /// Coalesces reloads from thumbnails and file checks arriving one by one.
    private func scheduleReload() {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.reloadScheduled = false
            self?.reload()
        }
    }

    private func move(_ offset: Int) {
        model.selectedID = movedSelection(model.selectedID, by: offset, in: model.listing.ids)
    }

    private var selectedEntry: ClipEntry? {
        guard let id = model.selectedID else { return nil }
        return store.entries.first { $0.id == id }
    }

    private func choose(paste: Bool) {
        guard let entry = selectedEntry else { NSSound.beep(); return }
        guard restore(entry) else { return }
        panel?.orderOut(nil)
        model.thumbnails.removeAll()
        if paste { self.paste(previousApp) } else { previousApp?.activate(options: []) }
    }

    /// ⌥↩: pastes the copy as it was before Pluck fixed its format (other entries paste as usual).
    private func chooseOriginal() {
        guard let entry = selectedEntry else { NSSound.beep(); return }
        guard entry.formatFix != nil else { choose(paste: true); return }
        guard restoreOriginal(entry) else { showError("Could not put the original text back on the clipboard."); return }
        panel?.orderOut(nil)
        model.thumbnails.removeAll()
        paste(previousApp)
    }

    private func copyMarkdown() {
        guard let entry = selectedEntry else { NSSound.beep(); return }
        if entry.capture?.mode == .markdown {
            // Already a Markdown table: copy it as it is.
            choose(paste: false)
            return
        }
        guard let bytes = store.items(for: entry)?.first?[tabularType.rawValue],
              let tsv = String(data: bytes, encoding: .utf8), let output = markdownTable(from: tsv) else {
            showError("This entry could not be converted to a Markdown table.")
            return
        }
        guard copyString(output) else { showError("Could not copy the Markdown table."); return }
        panel?.orderOut(nil)
        model.thumbnails.removeAll()
        previousApp?.activate(options: [])
    }

    private func deleteSelected() {
        let ids = model.listing.ids
        guard let id = model.selectedID, let index = ids.firstIndex(of: id) else { NSSound.beep(); return }
        store.delete(id)
        rowCache[id] = nil
        reload()
        model.selectedID = selectionAfterDelete(at: index, in: model.listing.ids)
    }

    private func clearConfirmed() {
        store.clear()
        rowCache.removeAll()
        model.thumbnails.removeAll()
        model.confirmingClear = false
        reload()
    }

    // MARK: Thumbnails and file checks

    private func loadDetails(_ id: UUID) {
        guard !loading.contains(id), let entry = store.entries.first(where: { $0.id == id }) else { return }
        switch HistoryFilter.category(of: entry) {
        case .images where entry.kind == .image:
            if let cached = thumbnails.object(forKey: id as NSUUID) {
                if model.thumbnails[id] == nil { model.thumbnails[id] = cached }
                return
            }
            loading.insert(id)
            store.loadItems(for: entry) { [weak self] items in
                let data = items?.first.flatMap { $0[NSPasteboard.PasteboardType.png.rawValue] ?? $0[NSPasteboard.PasteboardType.tiff.rawValue] }
                DispatchQueue.global(qos: .utility).async {
                    let made = data.flatMap { makeThumbnail($0, maxPixels: 256) }
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.loading.remove(id)
                        guard let made else { return }
                        self.thumbnails.setObject(made.image, forKey: id as NSUUID)
                        if self.isVisible { self.model.thumbnails[id] = made.image }
                        if entry.capture?.width == nil, self.imageSizes[id] == nil {
                            self.imageSizes[id] = made.pixelSize
                            self.rowCache[id] = nil
                            self.scheduleReload()
                        }
                    }
                }
            }
        case .files where entry.kind == .files:
            guard missingFiles[id] == nil else { return }
            loading.insert(id)
            store.loadItems(for: entry) { [weak self] items in
                let urls = fileURLs(in: items ?? [])
                DispatchQueue.global(qos: .utility).async {
                    let missing = allFilesMissing(urls)
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.loading.remove(id)
                        self.missingFiles[id] = missing
                        if missing {
                            self.rowCache[id] = nil
                            self.scheduleReload()
                        }
                    }
                }
            }
        default:
            break
        }
    }
}

/// A small image of `data` (PNG or TIFF) at most `maxPixels` on its long side, and the image's
/// full pixel size. Decodes only what the thumbnail needs.
func makeThumbnail(_ data: Data, maxPixels: Int) -> (image: NSImage, pixelSize: CGSize)? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let width = (props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
    let height = (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                    kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                                    kCGImageSourceCreateThumbnailWithTransform: true]
    guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    let image = NSImage(cgImage: thumb, size: NSSize(width: thumb.width, height: thumb.height))
    return (image, CGSize(width: width, height: height))
}

/// The History window. Keys are routed here, before the search field sees them, except while the
/// input method is composing (Korean and other IMEs): then every key goes to the composition.
final class HistoryPanel: NSPanel {
    var navigate: ((Int) -> Void)?
    var choose: ((_ paste: Bool) -> Void)?
    var chooseOriginal: (() -> Void)?
    var markdown: (() -> Void)?
    var dismissPicker: (() -> Void)?
    var deleteSelection: (() -> Void)?
    /// The search text, so Esc and ⌘⌫ act on it before acting on the window or list.
    var searchText: (() -> String)?
    var clearSearch: (() -> Void)?
    var focusSearch: (() -> Void)?
    var searchField: (() -> NSTextField?)?
    var confirming: (() -> Bool)?
    var confirmClear: (() -> Void)?
    var cancelClear: (() -> Void)?

    /// The search field is being edited; otherwise the list has focus.
    private var searchHasFocus: Bool {
        guard let editor = firstResponder as? NSTextView, let field = searchField?() else { return false }
        return editor.delegate === field
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, isKeyWindow,
           (firstResponder as? NSTextView)?.hasMarkedText() != true {
            let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
            let code = Int(event.keyCode)
            if confirming?() == true {
                switch (code, modifiers) {
                case (kVK_Escape, []): cancelClear?(); return
                case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []): confirmClear?(); return
                case (kVK_ANSI_W, .command): break
                default: return
                }
            }
            switch (code, modifiers) {
            case (kVK_UpArrow, []): navigate?(-1); return
            case (kVK_DownArrow, []): navigate?(1); return
            case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []): choose?(true); return
            case (kVK_Return, .command), (kVK_ANSI_KeypadEnter, .command): choose?(false); return
            case (kVK_Return, .option), (kVK_ANSI_KeypadEnter, .option): chooseOriginal?(); return
            case (kVK_ANSI_M, .command): markdown?(); return
            case (kVK_ANSI_F, .command): focusSearch?(); return
            case (kVK_Escape, []):
                // Esc first clears a search, then closes.
                if searchText?().isEmpty == false { clearSearch?() } else { dismissPicker?() }
                return
            case (kVK_Delete, .command), (kVK_ForwardDelete, .command):
                // While typing a search, ⌘⌫ edits the text; it deletes the row only from the list
                // or from an empty search field.
                if !searchHasFocus || searchText?().isEmpty != false { deleteSelection?(); return }
            case (kVK_Delete, []) where !searchHasFocus: deleteSelection?(); return
            case (kVK_ForwardDelete, []) where !searchHasFocus: deleteSelection?(); return
            default:
                // Typing with the list focused goes to the search.
                if !searchHasFocus, modifiers.isSubset(of: [.shift]), let text = event.characters,
                   !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) {
                    focusSearch?()
                    (firstResponder as? NSTextView)?.moveToEndOfDocument(nil)
                    super.sendEvent(event)
                    return
                }
            }
        }
        super.sendEvent(event)
    }
}

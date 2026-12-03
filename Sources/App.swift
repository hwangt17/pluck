import AppKit
import Carbon
import ApplicationServices
import ImageIO

private final class HistoryPanel: NSPanel {
    var navigate: ((Int) -> Void)?
    var choose: ((_ paste: Bool) -> Void)?
    var dismissPicker: (() -> Void)?
    var deleteSelection: (() -> Void)?
    /// The search text, so Esc and ⌘⌫ act on it before acting on the window or list.
    var searchText: (() -> String)?
    var clearSearch: (() -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, isKeyWindow,
           (firstResponder as? NSTextView)?.hasMarkedText() != true {
            let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
            switch (Int(event.keyCode), modifiers) {
            case (kVK_UpArrow, []): navigate?(-1); return
            case (kVK_DownArrow, []): navigate?(1); return
            case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []): choose?(true); return
            case (kVK_Return, .command), (kVK_ANSI_KeypadEnter, .command): choose?(false); return
            case (kVK_Escape, []):
                // Esc first clears a search, then closes.
                if searchText?().isEmpty == false { clearSearch?() } else { dismissPicker?() }
                return
            case (kVK_Delete, .command), (kVK_ForwardDelete, .command):
                // While typing a search, ⌘⌫ edits the text; it deletes the row only from the list
                // or from an empty search field.
                if firstResponder is NSTableView || searchText?().isEmpty != false { deleteSelection?(); return }
            case (kVK_Delete, []) where firstResponder is NSTableView: deleteSelection?(); return
            case (kVK_ForwardDelete, []) where firstResponder is NSTableView: deleteSelection?(); return
            default: break
            }
        }
        super.sendEvent(event)
    }
}

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    static func main() {
        let application = NSApplication.shared
        // One Pluck at a time (LSMultipleInstancesProhibited covers launches through Launch Services;
        // this covers running the executable directly). Hand over to the running copy and quit.
        let me = ProcessInfo.processInfo.processIdentifier
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? AppFolders.bundleID)
            .first(where: { $0.processIdentifier != me && !$0.isTerminated }) {
            running.activate(options: [])
            exit(0)
        }
        prepareDataFromOldName()
        // Constructed only after the move above: its ClipStore creates the Pluck folder.
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }

    /// Moves history and settings from the ScreenCopy name (local.screencopy.app) once. A build
    /// with the old bundle id would keep writing to the old folder while it's copied, so ask it
    /// to quit first; if it won't, keep everything where it is and tell the user.
    private static func prepareDataFromOldName() {
        let legacy = NSRunningApplication.runningApplications(withBundleIdentifier: AppFolders.legacyBundleID)
        if !legacy.isEmpty {
            legacy.forEach { $0.terminate() }
            let deadline = Date().addingTimeInterval(5)
            while legacy.contains(where: { !$0.isTerminated }), Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
            if legacy.contains(where: { !$0.isTerminated }) {
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "Quit the older Pluck first"
                alert.informativeText = "An older copy of Pluck is still running. Quit it from its menu bar icon, then open Pluck again so your clipboard history moves over."
                alert.runModal()
                exit(0)
            }
        }
        if case .failed(let reason) = migrateLegacyHistoryFolder(in: AppFolders.applicationSupport) {
            // Pluck starts with an empty history and won't retry (the new folder now exists), so say where the old one is.
            let old = AppFolders.applicationSupport.appendingPathComponent(AppFolders.legacyFolderName).path
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Clipboard history wasn't moved"
            alert.informativeText = "Pluck couldn't move your earlier clipboard history (\(reason)). It's still in \(old); nothing was deleted. Pluck starts with a new history."
            alert.runModal()
        }
        migrateLegacyDefaults(from: UserDefaults.standard.persistentDomain(forName: AppFolders.legacyBundleID), to: .standard)
    }

    private let settings = HistorySettings.standard
    private let store = ClipStore(settings: .standard)
    private var historyPaused: Bool {
        get { settings.historyPaused }
        set { settings.historyPaused = newValue }
    }
    private var pauseItem: NSMenuItem?
    private var loginItem: NSMenuItem?
    private let launchAtLogin = LaunchAtLogin.standard
    private var statusItem: NSStatusItem!
    private let shortcuts = ShortcutSettings.standard
    private lazy var hotKeyCenter = HotKeyCenter(registrar: CarbonHotKeyRegistrar { [weak self] action in self?.perform(action) })
    private var actionItems: [ShortcutAction: NSMenuItem] = [:]
    private var busy = false
    private var previousApp: NSRunningApplication?
    private var historyWindow: NSPanel?
    private var searchField: NSSearchField?
    private var markdownButton: NSButton?
    private var historyTable: NSTableView?
    private var shownEntries: [ClipEntry] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.hiddenMainMenu()
        if !historyPaused { store.start() }
        setupMenu()
        registerHotKeys()
        NotificationCenter.default.addObserver(forName: .pluckShortcutsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.registerHotKeys()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.stop()
        store.flush()
        hotKeyCenter.unregisterAll()
    }

    /// Never shown (Pluck has no menu bar of its own), but its key equivalents make ⌘X/⌘C/⌘V/⌘A/⌘Z
    /// work in the History search field and ⌘W close the panel.
    private static func hiddenMainMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [(String, Selector, String, NSEvent.ModifierFlags)]) {
            let menu = NSMenu(title: title)
            for (title, action, key, modifiers) in items {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
                item.keyEquivalentModifierMask = modifiers
                menu.addItem(item)
            }
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
        }
        submenu("Pluck", [])
        submenu("Edit", [("Undo", Selector(("undo:")), "z", .command), ("Redo", Selector(("redo:")), "z", [.command, .shift]),
                         ("Cut", #selector(NSText.cut(_:)), "x", .command), ("Copy", #selector(NSText.copy(_:)), "c", .command),
                         ("Paste", #selector(NSText.paste(_:)), "v", .command),
                         ("Select All", #selector(NSText.selectAll(_:)), "a", .command)])
        submenu("Window", [("Close", #selector(NSWindow.performClose(_:)), "w", .command)])
        return main
    }

    private func setupMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "bird.fill", accessibilityDescription: "Pluck")
        statusItem.button?.toolTip = "Pluck"
        let menu = NSMenu()
        addItem("Copy Text or Table", action: #selector(captureText), for: .copyText, to: menu)
        addItem("Capture Table", action: #selector(captureTable), for: .captureTable, to: menu)
        addItem("Copy Table as Markdown", action: #selector(captureMarkdown), for: .copyTableMarkdown, to: menu)
        addItem("Capture Image", action: #selector(captureImage), for: .captureImageArea, to: menu)
        addItem("Capture Window", action: #selector(captureWindow), for: .captureWindow, to: menu)
        addItem("Capture Full Screen", action: #selector(captureFullScreen), for: .captureFullScreen, to: menu)
        addItem("Copy Terminal Area Exactly", action: #selector(captureTerminalExactly), for: .copyTerminal, to: menu)
        addItem("Copy Terminal Area", action: #selector(captureTerminal), key: "", to: menu)
        menu.addItem(.separator())
        addItem("Clipboard History…", action: #selector(showHistory), for: .openHistory, to: menu)
        addItem("Enable Original Text Access…", action: #selector(enableOriginalText), key: "", to: menu)
        let hint = NSMenuItem(title: "For selected terminal text, use ⌘C for exact text", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        menu.addItem(.separator())
        let pause = NSMenuItem(title: historyPaused ? "Resume History" : "Pause History", action: #selector(toggleHistory), keyEquivalent: "")
        pause.target = self
        menu.addItem(pause)
        pauseItem = pause
        addItem("Clear History", action: #selector(clearHistory), key: "", to: menu)
        addItem("Open at Login", action: #selector(toggleOpenAtLogin), key: "", to: menu)
        loginItem = menu.items.last
        addItem("About Pluck", action: #selector(aboutPluck), key: "", to: menu)
        addItem("Quit Pluck", action: #selector(quit), key: "q", to: menu)
        menu.delegate = self
        statusItem.menu = menu
    }

    /// The login item can also change in System Settings, so read it each time the menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        loginItem?.state = launchAtLogin.isEnabled ? .on : .off
    }

    @objc private func toggleOpenAtLogin() {
        do {
            try launchAtLogin.setEnabled(!launchAtLogin.isEnabled)
            if launchAtLogin.state == .needsApproval {
                if showAlert("Allow Pluck to open at login", "Turn Pluck on in System Settings → General → Login Items.",
                             buttons: ["Open System Settings", "Cancel"]) == 0 { launchAtLogin.openSystemSettings() }
            }
        } catch {
            showError("Could not change Open at Login: \(error.localizedDescription)")
        }
    }

    @objc private func aboutPluck() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    private func addItem(_ title: String, action: Selector, key: String, modifiers: NSEvent.ModifierFlags = .command, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.keyEquivalentModifierMask = modifiers
        menu.addItem(item)
    }

    /// A menu item for an action that can have a global shortcut; shows the current one.
    private func addItem(_ title: String, action: Selector, for shortcut: ShortcutAction, to menu: NSMenu) {
        addItem(title, action: action, key: "", modifiers: [], to: menu)
        actionItems[shortcut] = menu.items.last
    }

    /// Registers the chosen shortcuts (re-registering only changed ones) and updates the menu.
    private func registerHotKeys() {
        let wanted = shortcuts.all
        let failed = hotKeyCenter.apply(wanted)
        for (action, item) in actionItems {
            let combo = failed.contains(action) ? nil : wanted[action]
            item.keyEquivalent = combo?.menuKeyEquivalent ?? ""
            item.keyEquivalentModifierMask = combo?.menuModifiers ?? []
        }
        if !failed.isEmpty {
            let names = failed.compactMap { wanted[$0]?.display }.joined(separator: ", ")
            showError("Pluck could not register \(names). The menu still works.")
        }
    }

    private func perform(_ action: ShortcutAction) {
        switch action {
        case .copyText: capture(as: .text)
        case .captureTable: capture(as: .table)
        case .copyTableMarkdown: capture(as: .markdown)
        case .copyTerminal: capture(as: .exactTerminal)
        case .captureImageArea: capture(as: .image)
        case .captureWindow: capture(as: .window)
        case .captureFullScreen: capture(as: .fullScreen)
        case .openHistory: showHistory()
        }
    }

    private enum CaptureKind { case text, table, markdown, image, window, fullScreen, terminal, exactTerminal }
    @objc private func captureText() { capture(as: .text) }
    @objc private func captureTable() { capture(as: .table) }
    @objc private func captureMarkdown() { capture(as: .markdown) }
    @objc private func captureImage() { capture(as: .image) }
    @objc private func captureWindow() { capture(as: .window) }
    @objc private func captureFullScreen() { capture(as: .fullScreen) }
    @objc private func captureTerminalExactly() { capture(as: .exactTerminal) }
    @objc private func captureTerminal() { capture(as: .terminal) }

    @objc private func enableOriginalText() {
        if AXIsProcessTrusted() {
            showAlert("Original text access is enabled", "Pluck checks for original text whenever you capture a text area.")
        } else {
            requestPermission(.accessibility)
        }
    }

    private enum Permission {
        case screenRecording, accessibility

        var askedKey: String { self == .screenRecording ? "askedScreenRecording" : "askedAccessibility" }
        var settingsURL: URL? {
            URL(string: "x-apple.systempreferences:com.apple.preference.security?" + (self == .screenRecording ? "Privacy_ScreenCapture" : "Privacy_Accessibility"))
        }
        var title: String { self == .screenRecording ? "Allow Pluck to capture the screen" : "Allow Pluck to read original text" }
        var text: String {
            let pane = self == .screenRecording ? "Screen & System Audio Recording" : "Accessibility"
            let use = self == .screenRecording ? "Pluck needs Screen Recording to capture what you select."
                : "Pluck needs Accessibility to read the original text behind a capture and to paste for you."
            return use + " Turn Pluck on in System Settings → Privacy & Security → \(pane).\n\nIf Pluck is already on there, select it, remove it with –, and add it again."
        }
    }

    /// The first time, only macOS asks (its own prompt; Pluck shows nothing on top of it). After
    /// that macOS stays silent, so Pluck shows one alert that opens the right Privacy pane.
    private func requestPermission(_ permission: Permission) {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: permission.askedKey) {
            defaults.set(true, forKey: permission.askedKey)
            switch permission {
            case .screenRecording: _ = CGRequestScreenCaptureAccess()
            case .accessibility:
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
                _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
            }
            return
        }
        if showAlert(permission.title, permission.text, buttons: ["Open System Settings", "Cancel"]) == 0,
           let url = permission.settingsURL {
            NSWorkspace.shared.open(url)
        }
    }

    private func capture(as kind: CaptureKind) {
        guard !busy else { NSSound.beep(); return }
        if kind == .exactTerminal && !AXIsProcessTrusted() {
            requestPermission(.accessibility)
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            requestPermission(.screenRecording)
            return
        }
        // Read the pointer's screen now, on the main thread, before the capture starts.
        let region = kind == .fullScreen ? screenRectUnderPointer() : nil
        busy = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let outcome = self.performCapture(kind, region: region)
            DispatchQueue.main.async { self.finishCapture(outcome) }
        }
    }

    /// The display under the mouse pointer, in the top-left global points screencapture -R takes.
    private func screenRectUnderPointer() -> CGRect? {
        let screens = NSScreen.screens.map(\.frame)
        return screenCaptureRect(containing: NSEvent.mouseLocation, screenFrames: screens)
    }

    private enum CaptureOutcome {
        case copied(NSPasteboardItem)
        case cancelled
        case exactCopyFailed(ExactCopyFailure)
        case failed(Error)
    }

    /// Runs off the main thread. Never touches the UI or `busy`; `finishCapture` does.
    private func performCapture(_ kind: CaptureKind, region: CGRect?) -> CaptureOutcome {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Pluck-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            let mode: [String]
            switch kind {
            case .window: mode = ["-i", "-w"]
            case .fullScreen:
                // -m is always the main display; -R picks the one under the pointer.
                mode = region.map { ["-R" + [$0.minX, $0.minY, $0.width, $0.height].map { String(Int($0)) }.joined(separator: ",")] } ?? ["-m"]
            default: mode = ["-i"]
            }
            process.arguments = mode + ["-x", "-t", "png", url.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            // screencapture may return success without creating a file when selection is cancelled.
            guard FileManager.default.fileExists(atPath: url.path) else { return .cancelled }
            guard process.terminationStatus == 0 else { throw CaptureError.failed }
            if kind == .image || kind == .window || kind == .fullScreen {
                let data = try Data(contentsOf: url)
                let item = NSPasteboardItem()
                guard item.setData(data, forType: .png) else { throw CaptureError.failed }
                return .copied(item)
            }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CaptureError.failed }
            return .copied(try textItem(from: image, at: url, kind: kind))
        } catch let error as ExactCopyFailure {
            return .exactCopyFailed(error)
        } catch {
            return .failed(error)
        }
    }

    /// On the main thread. `busy` stays set while a capture's own alert is up (so a second capture
    /// can't start under it) and is always cleared when this returns.
    private func finishCapture(_ outcome: CaptureOutcome) {
        defer { busy = false }
        switch outcome {
        case .copied(let item):
            copyToClipboard(item)
        case .cancelled:
            if !CGPreflightScreenCaptureAccess() { requestPermission(.screenRecording) }
        case .exactCopyFailed(let error):
            let choice = showAlert("Exact copy unavailable",
                                   error.reason + "\n\nFor exact text, select it in the source app and press ⌘C. Or copy the text recognized from this capture.",
                                   buttons: ["Cancel", "Copy Recognized Text"])
            if choice == 1 {
                let item = NSPasteboardItem()
                item.setString(error.recognized, forType: .string)
                copyToClipboard(item)
            }
        case .failed(let error):
            showError("Capture failed: \(error.localizedDescription)")
        }
    }

    private func copyToClipboard(_ item: NSPasteboardItem) {
        let board = NSPasteboard.general
        board.clearContents()
        guard board.writeObjects([item]) else { showError("Could not write the capture to the clipboard."); return }
        if !historyPaused { store.captureNow() }
    }

    private struct ExactCopyFailure: Error {
        let reason: String
        let recognized: String
    }

    private func textItem(from image: CGImage, at url: URL, kind: CaptureKind) throws -> NSPasteboardItem {
        var lineBoxes: [CGRect] = []
        var wordBoxes: [CGRect] = []
        let recordLines: ([CGRect]) -> Void = { lineBoxes = $0 }
        let optical: NSPasteboardItem
        do {
            optical = (kind == .terminal || kind == .exactTerminal)
                ? try recognizeTerminalCapture(image, reportLines: recordLines)
                : try recognizeCapture(image, asTable: kind == .table || kind == .markdown, reportWords: { wordBoxes = $0 }, reportLines: recordLines)
        } catch RecognitionError.noText {
            // Vision may return no observation for a single period or semicolon.
            guard kind == .text || kind == .terminal || kind == .exactTerminal, AXIsProcessTrusted(),
                  let rect = captureRectangle(at: url), rect.width <= 120, rect.height <= 40,
                  let native = nativeTextCapture(in: rect, lineRects: [rect], requireTightRow: true),
                  let raw = native.string(forType: .string),
                  isIsolatedSymbolRun(raw), selectionIsUnchanged(image, in: rect) else {
                throw RecognitionError.noText
            }
            return native
        }
        let tableRequested = kind == .table || kind == .markdown
        let textOrTable = tableRequested || kind == .text
        let opticalText = optical.string(forType: .string) ?? ""
        if kind == .exactTerminal {
            func failure(_ reason: String) -> ExactCopyFailure {
                ExactCopyFailure(reason: reason, recognized: opticalText)
            }
            guard AXIsProcessTrusted() else { throw failure("Pluck needs Accessibility access to read original text.") }
            guard let rect = captureRectangle(at: url) else { throw failure("macOS did not provide the location of this capture.") }
            let anchors = screenLines(lineBoxes, in: rect)
            guard let native = nativeTextCapture(in: rect, lineRects: anchors, allowRectangle: true), let value = native.string(forType: .string) else {
                throw failure("The app did not provide a verifiable text range for this rectangle. Try selecting complete lines inside one text area.")
            }
            guard agreesWithCapture(value, opticalText) else {
                throw failure("The original text and the screenshot reading differed too much to verify this selection.")
            }
            if !selectionIsUnchanged(image, in: rect) {
                // Retry once during the next cursor blink phase, while still requiring
                // both the same native source and an exact match to the original pixels.
                Thread.sleep(forTimeInterval: 0.35)
                guard let retry = nativeTextCapture(in: rect, lineRects: anchors, allowRectangle: true),
                      retry.string(forType: .string) == value, selectionIsUnchanged(image, in: rect) else {
                    throw failure("The selected screen region could not be matched to the original screenshot. Try leaving the cursor or live output outside the selection.")
                }
                return retry
            }
            return native
        }
        var table = optical.string(forType: tabularType)
        var verifiedGrid = false
        var nativeText: NSPasteboardItem?
        if AXIsProcessTrusted(), let rect = captureRectangle(at: url) {
            let anchors = screenLines(lineBoxes, in: rect)
            if textOrTable, tableRequested || table != nil,
               let structured = nativeTableTSV(in: rect, lineRects: screenLines(wordBoxes, in: rect)),
               tableContentMatches(structured, opticalText), selectionIsUnchanged(image, in: rect) {
                table = structured
                verifiedGrid = true
            } else if let native = nativeTextCapture(in: rect, lineRects: anchors),
                      let value = native.string(forType: .string),
                      agreesWithCapture(value, opticalText), selectionIsUnchanged(image, in: rect) {
                nativeText = native
                if textOrTable, let parsed = terminalTableTSV(value) { table = parsed; verifiedGrid = true }
            }
        }
        if textOrTable {
            if !verifiedGrid, tableRequested || table != nil, let structured = documentTableTSV(image),
               tableContentMatches(structured, opticalText) { table = structured }
            if let table {
                if kind == .markdown {
                    guard let value = markdownTable(from: table) else { throw CaptureError.invalidTable }
                    let item = NSPasteboardItem()
                    item.setString(value, forType: .string)
                    return item
                }
                return tablePasteItem(tsv: table)
            }
        }
        if let nativeText { return nativeText }
        return optical
    }

    private enum CaptureError: LocalizedError {
        case failed, invalidTable
        var errorDescription: String? {
            switch self {
            case .failed: return "The screen capture could not be read."
            case .invalidTable: return "Could not convert this selection to a Markdown table."
            }
        }
    }

    @objc private func showHistory() {
        if historyWindow?.isKeyWindow == true { dismissHistory(); return }
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        if historyWindow == nil { createHistoryWindow() }
        searchField?.stringValue = ""
        if !historyPaused { store.captureNow() }
        store.applyLimits()
        reloadHistory()
        NSApp.activate(ignoringOtherApps: true)
        historyWindow?.title = previousApp?.localizedName.map { "Paste into " + $0 } ?? "Clipboard History"
        historyWindow?.makeKeyAndOrderFront(nil)
        if let searchField { historyWindow?.makeFirstResponder(searchField) }
    }

    private func createHistoryWindow() {
        let panel = HistoryPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 400), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.navigate = { [weak self] offset in
            guard let self, let table = self.historyTable, !self.shownEntries.isEmpty else { return }
            let row = min(self.shownEntries.count - 1, max(0, table.selectedRow + offset))
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
        panel.choose = { [weak self] paste in
            if paste { self?.restoreSelectedEntry() } else { self?.copySelectedEntry() }
        }
        panel.dismissPicker = { [weak self] in self?.dismissHistory() }
        panel.deleteSelection = { [weak self] in self?.deleteSelectedEntry() }
        panel.searchText = { [weak self] in self?.searchField?.stringValue ?? "" }
        panel.clearSearch = { [weak self] in
            self?.searchField?.stringValue = ""
            self?.reloadHistory()
        }
        panel.title = "Clipboard History"
        panel.center()
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        let search = NSSearchField(frame: .zero)
        search.placeholderString = "Search clipboard history"
        search.delegate = self
        search.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView(frame: .zero)
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let table = NSTableView(frame: .zero)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("entry"))
        column.title = "Clipboard entries"
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 42
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(restoreSelectedEntry)
        scroll.documentView = table
        let restore = NSButton(title: "Paste", target: self, action: #selector(restoreSelectedEntry))
        let copy = NSButton(title: "Copy", target: self, action: #selector(copySelectedEntry))
        restore.keyEquivalent = "\r"
        copy.keyEquivalent = "\r"
        copy.keyEquivalentModifierMask = .command
        copy.toolTip = "Copy without pasting (⌘Return)"
        copy.translatesAutoresizingMaskIntoConstraints = false
        restore.translatesAutoresizingMaskIntoConstraints = false
        let markdown = NSButton(title: "Copy as Markdown", target: self, action: #selector(copySelectedMarkdown))
        markdown.translatesAutoresizingMaskIntoConstraints = false
        markdown.isEnabled = false
        markdownButton = markdown
        let content = panel.contentView!
        [search, scroll, restore, copy, markdown].forEach { content.addSubview($0) }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: content.topAnchor, constant: 14), search.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14), search.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10), scroll.leadingAnchor.constraint(equalTo: search.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: search.trailingAnchor), scroll.bottomAnchor.constraint(equalTo: restore.topAnchor, constant: -10),
            restore.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14), restore.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            markdown.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14), markdown.centerYAnchor.constraint(equalTo: restore.centerYAnchor), copy.trailingAnchor.constraint(equalTo: restore.leadingAnchor, constant: -8), copy.centerYAnchor.constraint(equalTo: restore.centerYAnchor), markdown.trailingAnchor.constraint(lessThanOrEqualTo: copy.leadingAnchor, constant: -8)
        ])
        historyWindow = panel
        searchField = search
        historyTable = table
    }

    private func reloadHistory(selecting row: Int = 0) {
        let query = searchField?.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        shownEntries = store.search(query)
        historyTable?.reloadData()
        if !shownEntries.isEmpty {
            let selected = min(max(0, row), shownEntries.count - 1)
            historyTable?.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
            historyTable?.scrollRowToVisible(selected)
        }
        updateMarkdownButton()
    }
    func tableViewSelectionDidChange(_ notification: Notification) { updateMarkdownButton() }
    private func updateMarkdownButton() {
        let row = historyTable?.selectedRow ?? -1
        markdownButton?.isEnabled = shownEntries.indices.contains(row) && shownEntries[row].isTable
    }

    @objc private func copySelectedMarkdown() {
        guard let row = historyTable?.selectedRow, shownEntries.indices.contains(row),
              let bytes = store.items(for: shownEntries[row])?.first?[tabularType.rawValue],
              let tsv = String(data: bytes, encoding: .utf8), let output = markdownTable(from: tsv) else {
            showError("This entry could not be converted to a Markdown table.")
            return
        }
        let board = NSPasteboard.general
        board.clearContents()
        guard board.setString(output, forType: .string) else { showError("Could not copy the Markdown table."); return }
        if !historyPaused { store.captureNow() }
        historyWindow?.orderOut(nil)
        previousApp?.activate(options: [])
    }
    func controlTextDidChange(_ obj: Notification) { reloadHistory() }
    func numberOfRows(in tableView: NSTableView) -> Int { shownEntries.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard shownEntries.indices.contains(row) else { return nil }
        let label = NSTextField(wrappingLabelWithString: shownEntries[row].title)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 2
        label.font = .systemFont(ofSize: 13)
        return label
    }

    /// ⌘W or the close button: hand focus back like Esc does.
    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === historyWindow else { return }
        previousApp?.activate(options: [])
    }

    private func dismissHistory() {
        historyWindow?.orderOut(nil)
        previousApp?.activate(options: [])
    }

    @objc private func copySelectedEntry() {
        guard let row = historyTable?.selectedRow, shownEntries.indices.contains(row) else { NSSound.beep(); return }
        guard restore(shownEntries[row]) else { return }
        historyWindow?.orderOut(nil)
        previousApp?.activate(options: [])
    }

    @objc private func restoreSelectedEntry() {
        guard let row = historyTable?.selectedRow, shownEntries.indices.contains(row) else { NSSound.beep(); return }
        guard restore(shownEntries[row]) else { return }
        historyWindow?.orderOut(nil)
        // No app to go back to (it quit, or Pluck itself was in front): just say it's copied.
        guard let app = previousApp, !app.isTerminated else { showCopiedMessage(); return }
        app.activate(options: [])
        guard AXIsProcessTrusted() else { showCopiedMessage(); return }
        let clipboardVersion = NSPasteboard.general.changeCount
        // Paste as soon as the app is in front, rather than after a fixed delay; give up after 1.5 s.
        let deadline = Date().addingTimeInterval(1.5)
        func attempt() {
            guard NSPasteboard.general.changeCount == clipboardVersion else { return }
            guard !app.isTerminated else { showCopiedMessage(); return }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
                if Date() < deadline {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { attempt() }
                } else {
                    showCopiedMessage()
                }
                return
            }
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
                showCopiedMessage(); return
            }
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.postToPid(app.processIdentifier)
            up.postToPid(app.processIdentifier)
        }
        attempt()
    }

    private func showCopiedMessage() {
        if AXIsProcessTrusted() {
            showAlert("Copied — press ⌘V", "Pluck couldn't paste into your app, so paste it yourself with ⌘V.")
        } else if showAlert("Copied — press ⌘V", "To have Pluck paste for you, allow it in System Settings → Privacy & Security → Accessibility.",
                            buttons: ["OK", "Open System Settings"]) == 1,
                  let url = Permission.accessibility.settingsURL {
            NSWorkspace.shared.open(url)
        }
    }
    @objc private func toggleHistory() {
        historyPaused.toggle()
        UserDefaults.standard.set(historyPaused, forKey: "historyPaused")
        if historyPaused { store.stop() } else { store.start() }
        pauseItem?.title = historyPaused ? "Resume History" : "Pause History"
    }
    private func restore(_ entry: ClipEntry) -> Bool {
        if entry.kind == .tooBig {
            showError("This copy was too big to keep in clipboard history, so it can't be pasted again.")
            return false
        }
        guard store.restore(entry) else { showError("Could not restore this entry to the clipboard."); return false }
        return true
    }
    private func deleteSelectedEntry() {
        guard let row = historyTable?.selectedRow, shownEntries.indices.contains(row) else { NSSound.beep(); return }
        store.delete(shownEntries[row].id)
        reloadHistory(selecting: row)
    }
    @objc private func clearHistory() {
        guard showAlert("Clear clipboard history?", "This removes every saved copy, including images. It can't be undone.",
                        buttons: ["Clear History", "Cancel"]) == 0 else { return }
        store.clear()
        reloadHistory()
    }
    @objc private func quit() { NSApp.terminate(nil) }
    private func showError(_ message: String) {
        showAlert("Pluck", message, style: .warning)
    }

    /// Every alert goes through here. Pluck is an accessory app, so without activating first the
    /// alert opens behind the front app and looks like a hang. Returns the index of the button chosen.
    @discardableResult
    private func showAlert(_ title: String, _ text: String, style: NSAlert.Style = .informational, buttons: [String] = ["OK"]) -> Int {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = text
        for button in buttons { alert.addButton(withTitle: button) }
        return alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }
}

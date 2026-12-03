import AppKit
import CryptoKit

enum ClipKind: String, Codable {
    case text, image, files
    /// The copy was over the size cap; only its kind and size are kept.
    case tooBig
}

/// The app a copy came from (the front app, or the org.nspasteboard.source tag).
struct ClipSource: Codable, Equatable {
    var bundleID: String?
    var name: String?
}

/// How Pluck made a copy, when Pluck made it. Copies from other apps have none.
struct CaptureInfo: Codable, Equatable {
    enum Mode: String, Codable {
        case text, table, markdown, terminal, image, window, screen
    }

    var mode: Mode
    /// The app's own text (true) or a reading of the pixels (false); nil when that doesn't apply (images).
    var exact: Bool?
    /// Code or terminal text: shown in a monospaced font.
    var monospaced = false
    var lines: Int?
    var rows: Int?
    var columns: Int?
    var width: Int?
    var height: Int?
}

struct ClipEntry: Codable {
    let id: UUID
    var date: Date
    let kind: ClipKind
    /// Plain text of the copy (first 8,000 characters), used for display and search.
    let preview: String
    /// Dedupe key: hash of the plain string, file list or image data.
    let key: String
    /// Bytes kept for this entry (0 for placeholders).
    let byteCount: Int
    /// Pasteboard types per item, so the UI can inspect an entry without loading its data.
    let types: [[String]]
    /// Small entries keep their data in the index; larger ones live in blobs/<id>.plist.
    let inlineItems: [[String: Data]]?
    /// Where the copy came from. Missing in entries saved by older builds.
    var source: ClipSource?
    /// How Pluck captured it, when Pluck did. Missing in older entries and in other apps' copies.
    var capture: CaptureInfo?
    /// A terminal copy whose format Pluck fixed: what changed ("Joined 6 wrapped lines · table").
    /// The copy as it was is kept in the item data under `ClipStore.originalType`.
    var formatFix: String?
    /// Lowercased, precomposed UTF-8 of the preview. Built once, never persisted.
    private(set) var searchKey: [UInt8] = []

    private enum CodingKeys: String, CodingKey {
        case id, date, kind, preview, key, byteCount, types, inlineItems, source, capture, formatFix
    }

    init(id: UUID = UUID(), date: Date, kind: ClipKind, preview: String, key: String, byteCount: Int,
         types: [[String]], inlineItems: [[String: Data]]?, source: ClipSource? = nil, capture: CaptureInfo? = nil) {
        self.id = id
        self.date = date
        self.kind = kind
        self.preview = preview
        self.key = key
        self.byteCount = byteCount
        self.types = types
        self.inlineItems = inlineItems
        self.source = source
        self.capture = capture
        searchKey = Self.searchBytes(preview)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), date: try c.decode(Date.self, forKey: .date),
                  kind: try c.decode(ClipKind.self, forKey: .kind), preview: try c.decode(String.self, forKey: .preview),
                  key: try c.decode(String.self, forKey: .key), byteCount: try c.decode(Int.self, forKey: .byteCount),
                  types: try c.decode([[String]].self, forKey: .types),
                  inlineItems: try c.decodeIfPresent([[String: Data]].self, forKey: .inlineItems),
                  // Optional, and ignored when unreadable, so an index from any build still loads.
                  source: (try? c.decodeIfPresent(ClipSource.self, forKey: .source)) ?? nil,
                  capture: (try? c.decodeIfPresent(CaptureInfo.self, forKey: .capture)) ?? nil)
        formatFix = (try? c.decodeIfPresent(String.self, forKey: .formatFix)) ?? nil
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(date, forKey: .date)
        try c.encode(kind, forKey: .kind)
        try c.encode(preview, forKey: .preview)
        try c.encode(key, forKey: .key)
        try c.encode(byteCount, forKey: .byteCount)
        try c.encode(types, forKey: .types)
        try c.encodeIfPresent(inlineItems, forKey: .inlineItems)
        try c.encodeIfPresent(source, forKey: .source)
        try c.encodeIfPresent(capture, forKey: .capture)
        try c.encodeIfPresent(formatFix, forKey: .formatFix)
    }

    /// Short text for a history row.
    var title: String { String(preview.prefix(300)) }
    var isStoredAsBlob: Bool { inlineItems == nil && kind != .tooBig }
    var isTable: Bool { types.count == 1 && types[0].contains(tabularType.rawValue) }

    static func searchBytes(_ text: String) -> [UInt8] {
        Array(text.precomposedStringWithCanonicalMapping.lowercased().utf8)
    }

    func matches(_ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty else { return true }
        guard searchKey.count >= needle.count else { return false }
        return searchKey.withUnsafeBytes { hay in
            needle.withUnsafeBytes { memmem(hay.baseAddress, hay.count, $0.baseAddress, $0.count) != nil }
        }
    }

    func matches(_ query: String) -> Bool { matches(Self.searchBytes(query)) }
}

private struct HistoryIndex: Codable {
    var version = 2
    var entries: [ClipEntry]
}

/// The single History.plist written by builds before the index + blobs layout.
private struct LegacyEntry: Decodable {
    let preview: String
    let date: Date
    let items: [[String: Data]]
}

/// Clipboard history. Use from the main thread only; file writes run on a private serial queue.
///
/// Layout in `directory` (0700): Index.plist (0600) holds every entry and the data of small ones;
/// blobs/<id>.plist (0600) holds the data of entries over 16 KB. The index is saved debounced and
/// off the main thread. A History.plist from older builds is migrated on load.
final class ClipStore {
    static let indexName = "Index.plist"
    static let legacyName = "History.plist"
    static let blobFolderName = "blobs"
    static let sourceType = "org.nspasteboard.source"
    static let universalClipboardType = "com.apple.is-remote-clipboard"
    /// Copies carrying any of these types are never recorded (see nspasteboard.org).
    static let skipMarkers: Set<String> = [
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType",
        "de.petermaurer.TransientPasteboardType", "com.typeit4me.clipping", "net.antelle.keeweb",
        "Pasteboard generator type", "com.agilebits.onepassword"
    ]
    static let textLimit = 500
    static let inlineLimit = 16 * 1024
    /// Non-image entries at least this big share the image budget.
    static let largeThreshold = 256 * 1024
    static let entryCap = 64 * 1024 * 1024
    static let previewLimit = 8000
    /// On Pluck's own writes of a fixed (or un-fixed) copy, so it is never fixed again.
    static let reformattedType = "local.pluck.reformatted"
    /// In a fixed entry's item data: the copy as it was. Never written to the pasteboard by `restore`.
    static let originalType = "local.pluck.original"

    let settings: HistorySettings
    let directory: URL
    var saveDelay: TimeInterval = 0.5

    /// Fixes a terminal copy's format: (text, strict) → fix. Runs on `fixQueue`. Nil: the feature is off.
    var copyFixer: ((String, Bool) -> FormatFix?)?
    /// The "Fix copies from the terminal" setting, read on the main thread for each copy.
    var fixEnabled: () -> Bool = { true }
    /// Where `copyFixer` runs; nil runs it inline (tests).
    var fixQueue: DispatchQueue? = DispatchQueue(label: "Pluck.ClipStore.fix", qos: .userInitiated)
    /// After a fixed copy went on the clipboard: the history entry (nil while history is paused), the
    /// fix and the copy as it was.
    var onReformat: ((ClipEntry?, FormatFix, String) -> Void)?
    private(set) var entries: [ClipEntry] = []

    private let board: NSPasteboard
    private let blobDirectory: URL
    private let indexURL: URL
    private let legacyURL: URL
    private let now: () -> Date
    private let frontmostBundleID: () -> String?
    private let appName: (String) -> String?
    private let io = DispatchQueue(label: "Pluck.ClipStore.io", qos: .utility)
    private var timer: Timer?
    private var fastPolling = false
    /// The clipboard's change count right after the last fixed copy was written (for Undo).
    private var fixedChange: Int?
    private var change: Int
    private var pendingSave: DispatchWorkItem?

    private static let formats: [NSPasteboard.PasteboardType] = [
        .string, .rtf, .rtfd, .html, .URL, .fileURL, .png, .tiff, tabularType
    ]

    init(board: NSPasteboard = .general, directory: URL? = nil, settings: HistorySettings = .standard,
         now: @escaping () -> Date = { Date() },
         frontmostBundleID: @escaping () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
         appName: @escaping (String) -> String? = ClipStore.installedAppName) {
        self.board = board
        self.settings = settings
        self.now = now
        self.frontmostBundleID = frontmostBundleID
        self.appName = appName
        change = board.changeCount
        let base = directory ?? AppFolders.history
        self.directory = base
        blobDirectory = base.appendingPathComponent(Self.blobFolderName, isDirectory: true)
        indexURL = base.appendingPathComponent(Self.indexName)
        legacyURL = base.appendingPathComponent(Self.legacyName)
        load()
    }

    /// The largest copy that is kept; bigger ones become a placeholder.
    var maxEntryBytes: Int { min(Self.entryCap, imageBudget) }
    private var imageBudget: Int { max(1, settings.imageBudgetMB) * 1024 * 1024 }

    // MARK: Polling

    /// Every 0.5 s; every 0.1 s while a terminal is in front, so a quick ⌘C ⌘V gets the fixed text.
    var pollInterval: TimeInterval { fastPolling ? 0.1 : 0.5 }

    func start() {
        guard timer == nil else { return }
        change = board.changeCount
        let poll = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in self?.captureNow() }
        RunLoop.main.add(poll, forMode: .common)
        timer = poll
    }

    /// Reading the change count is cheap, so the fast interval costs next to nothing.
    func setFastPolling(_ fast: Bool) {
        guard fast != fastPolling else { return }
        fastPolling = fast
        guard let running = timer else { return }
        running.invalidate()
        timer = nil
        let version = change
        start()
        change = version  // a copy made just before the switch is still picked up
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Records the clipboard if it changed since the last look. `capture` describes the copy when
    /// Pluck itself just made it (same main-thread turn as the write); `ownWrite` marks any write of
    /// Pluck's own (never fixed). Returns the entry this call added, or nil when nothing was recorded
    /// (unchanged, paused, skipped or ignored). A terminal copy is recorded as it is, then fixed.
    @discardableResult
    func captureNow(capture: CaptureInfo? = nil, ownWrite: Bool = false) -> ClipEntry? {
        let version = board.changeCount
        guard change != version else { return nil }
        change = version
        guard !settings.historyPaused, let originals = board.pasteboardItems, !originals.isEmpty else { return nil }
        // Legacy names such as "Pasteboard generator type" show up only in the board's own type list.
        let allTypes = Set(originals.flatMap { $0.types.map(\.rawValue) } + (board.types ?? []).map(\.rawValue))
        guard allTypes.isDisjoint(with: Self.skipMarkers) else { return nil }
        if settings.skipUniversalClipboard, allTypes.contains(Self.universalClipboardType) { return nil }
        let sourceType = NSPasteboard.PasteboardType(Self.sourceType)
        let tagged = allTypes.contains(Self.sourceType)
            ? originals.lazy.compactMap { $0.string(forType: sourceType) }.first { !$0.isEmpty } : nil
        let sourceID = tagged ?? frontmostBundleID()
        if let sourceID, settings.ignoredBundleIDs.contains(sourceID) { return nil }
        // Pluck's own windows (History's Markdown copy, Settings) aren't a source worth showing.
        let source = sourceID.flatMap { Self.ownBundleIDs.contains($0) ? nil : ClipSource(bundleID: $0, name: appName($0)) }

        let cap = maxEntryBytes
        var copies = [[String: Data]]()
        var size = 0
        var tooBig = false
        reading: for item in originals {
            let types = item.types
            var copy = [String: Data]()
            for type in Self.formats where types.contains(type) {
                // A PNG is enough; reading TIFF too doubles the size and makes apps render a lazy TIFF.
                if type == .tiff, types.contains(.png) { continue }
                guard let data = item.data(forType: type) else { continue }
                size += data.count
                if size > cap { tooBig = true; break reading }
                copy[type.rawValue] = data
            }
            guard !copy.isEmpty else { return nil }
            copies.append(copy)
        }
        guard board.changeCount == version else { return nil }
        var entry: ClipEntry
        var blob: [[String: Data]]?
        if tooBig {
            entry = Self.placeholder(types: originals[0].types.map(\.rawValue), size: size, date: now())
        } else if let made = Self.makeEntry(items: copies, date: now()) {
            entry = made.entry
            blob = made.blob
            entry.capture = capture
        } else {
            return nil
        }
        entry.source = source
        insert(entry, blob: blob)
        if !tooBig, capture == nil, !ownWrite, copyFixer != nil, copies.count == 1,
           let data = copies[0][NSPasteboard.PasteboardType.string.rawValue], let text = String(data: data, encoding: .utf8),
           let kind = TerminalCopy.kind(bundleID: sourceID, types: allTypes, itemCount: originals.count, textBytes: data.count),
           fixEnabled() {
            scheduleFix(text, strict: kind == .editor, version: version, entryID: entry.id)
        }
        return entries.first { $0.id == entry.id }
    }

    // MARK: Fixing terminal copies

    private func scheduleFix(_ text: String, strict: Bool, version: Int, entryID: UUID) {
        guard let fixer = copyFixer else { return }
        guard let queue = fixQueue else {
            if let fix = fixer(text, strict) { applyFix(fix, original: text, version: version, entryID: entryID) }
            return
        }
        queue.async { [weak self] in
            guard let fix = fixer(text, strict) else { return }
            DispatchQueue.main.async { self?.applyFix(fix, original: text, version: version, entryID: entryID) }
        }
    }

    /// Puts the fixed text on the clipboard, unless something else was copied meanwhile, and turns the
    /// history entry into the fixed one (same id and date) that keeps the original.
    private func applyFix(_ fix: FormatFix, original: String, version: Int, entryID: UUID) {
        guard board.changeCount == version, write(fix.text) else { return }
        fixedChange = board.changeCount
        var fixed: ClipEntry?
        if let index = entries.firstIndex(where: { $0.id == entryID }) {
            let old = entries[index]
            let items = [[NSPasteboard.PasteboardType.string.rawValue: Data(fix.text.utf8), Self.originalType: Data(original.utf8)]]
            if var made = Self.makeEntry(items: items, date: old.date, id: old.id) {
                made.entry.source = old.source
                made.entry.formatFix = fix.summary
                let duplicates = entries.filter { $0.key == made.entry.key && $0.id != old.id }
                entries.removeAll { $0.key == made.entry.key && $0.id != old.id }
                if let position = entries.firstIndex(where: { $0.id == old.id }) { entries[position] = made.entry }
                // The old blob (if any) goes first; the io queue keeps the order.
                removeBlobs(of: [old] + duplicates)
                if let blob = made.blob {
                    let url = blobURL(made.entry.id), folder = blobDirectory
                    io.async {
                        do { try Self.writeBlob(blob, to: url, folder: folder) }
                        catch { NSLog("Pluck could not save a clipboard history item: %@", error.localizedDescription) }
                    }
                }
                scheduleSave()
                fixed = made.entry
            }
        }
        onReformat?(fixed, fix, original)
    }

    /// Writes plain text marked as Pluck's own, so it's neither recorded again nor fixed again.
    @discardableResult
    func write(_ text: String) -> Bool {
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType(Self.reformattedType))
        board.clearContents()
        let written = board.writeObjects([item])
        change = board.changeCount
        return written
    }

    /// The pop-up's Undo: the original back on the clipboard, only while the fixed text is still there
    /// (a newer copy is never replaced).
    @discardableResult
    func undoFix(_ original: String) -> Bool {
        guard let fixedChange, board.changeCount == fixedChange else { return false }
        self.fixedChange = nil
        return write(original)
    }

    /// Puts a fixed entry's original text back on the clipboard (⌥↩ in History) and moves it to the top.
    @discardableResult
    func restoreOriginal(_ entry: ClipEntry) -> Bool {
        guard entry.formatFix != nil, let data = items(for: entry)?.first?[Self.originalType],
              let text = String(data: data, encoding: .utf8), write(text) else { return false }
        moveToTop(entry.id)
        return true
    }

    /// Pluck's bundle ids (this build and the ScreenCopy name).
    static let ownBundleIDs: Set<String> = [AppFolders.bundleID, AppFolders.legacyBundleID]

    /// The name Finder shows for an installed app, or nil.
    static func installedAppName(_ bundleID: String) -> String? {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName {
            return running
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let name = FileManager.default.displayName(atPath: url.path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    // MARK: Entries

    /// Entries whose preview contains `query`, ignoring case. Never reads stored data.
    func search(_ query: String) -> [ClipEntry] {
        let needle = ClipEntry.searchBytes(query)
        return needle.isEmpty ? entries : entries.filter { $0.matches(needle) }
    }

    /// The pasteboard data of an entry, from the index or its blob. Nil for placeholders.
    func items(for entry: ClipEntry) -> [[String: Data]]? {
        if let inline = entry.inlineItems { return inline }
        guard entry.isStoredAsBlob else { return nil }
        let url = blobURL(entry.id)
        return io.sync { try? Self.readBlob(url) }
    }

    /// `items(for:)` read on a background queue (for thumbnails and file checks); `done` runs on the
    /// main queue. Safe to call from the main thread: it only reads the entry value and blob files.
    func loadItems(for entry: ClipEntry, queue: DispatchQueue = .global(qos: .utility), done: @escaping ([[String: Data]]?) -> Void) {
        if let inline = entry.inlineItems { done(inline); return }
        guard entry.isStoredAsBlob else { done(nil); return }
        let url = blobURL(entry.id), io = self.io
        queue.async {
            // Through `io`, so a blob still being written is read after the write.
            let items = io.sync { try? Self.readBlob(url) }
            DispatchQueue.main.async { done(items) }
        }
    }

    /// Puts the entry back on the pasteboard and moves it to the top of the history.
    @discardableResult
    func restore(_ entry: ClipEntry) -> Bool {
        guard let stored = items(for: entry), !stored.isEmpty else { return false }
        let items = stored.map { formats -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in formats where type != Self.originalType { item.setData(data, forType: .init(type)) }
            return item
        }
        board.clearContents()
        let written = board.writeObjects(items)
        change = board.changeCount
        guard written else { return false }
        moveToTop(entry.id)
        return true
    }

    private func moveToTop(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var moved = entries.remove(at: index)
        moved.date = now()
        entries.insert(moved, at: 0)
        scheduleSave()
    }

    func delete(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        removeBlobs(of: [entries.remove(at: index)])
        scheduleSave(immediately: true)
    }

    func clear() {
        entries.removeAll()
        change = board.changeCount
        let folder = blobDirectory
        io.async {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        }
        scheduleSave(immediately: true)
    }

    /// Applies the age, count and image-budget limits now (for example after a settings change).
    func applyLimits() {
        let removed = enforceLimits()
        guard !removed.isEmpty else { return }
        removeBlobs(of: removed)
        scheduleSave()
    }

    /// Writes any pending index save and waits for all queued file work.
    func flush() {
        if pendingSave != nil { enqueueIndexWrite() }
        io.sync {}
    }

    // MARK: Building entries

    static func makeEntry(items: [[String: Data]], date: Date, id: UUID = UUID(), fallbackPreview: String? = nil)
        -> (entry: ClipEntry, blob: [[String: Data]]?)? {
        guard !items.isEmpty, !items.contains(where: \.isEmpty) else { return nil }
        func values(_ type: NSPasteboard.PasteboardType) -> [Data] { items.compactMap { $0[type.rawValue] } }
        let strings = values(.string).compactMap { String(data: $0, encoding: .utf8) }
        let files = values(.fileURL).compactMap { String(data: $0, encoding: .utf8) }
        let images = items.compactMap { $0[NSPasteboard.PasteboardType.png.rawValue] ?? $0[NSPasteboard.PasteboardType.tiff.rawValue] }
        let kind: ClipKind
        let key: String
        var title: String?
        if !files.isEmpty {
            // Finder also puts the file name in the plain string; two files with one name are still two copies.
            kind = .files
            key = "f:" + digest(files.map { Data($0.utf8) })
            title = strings.isEmpty ? files.map { URL(string: $0)?.path ?? $0 }.joined(separator: "\n") : strings.joined(separator: "\n")
        } else if !strings.isEmpty {
            kind = .text
            key = "t:" + digest(strings.map { Data($0.utf8) })
            title = strings.joined(separator: "\n")
        } else if !images.isEmpty {
            kind = .image
            key = "i:" + digest(images)
        } else {
            kind = .text
            key = "d:" + digest(items.flatMap { $0.sorted { $0.key < $1.key }.flatMap { [Data($0.key.utf8), $0.value] } })
            if let url = values(.URL).first.flatMap({ String(data: $0, encoding: .utf8) }) {
                title = url
            } else if let rtf = values(.rtf).first {
                title = NSAttributedString(rtf: rtf, documentAttributes: nil)?.string
            }
        }
        let preview = String((title ?? fallbackPreview ?? (kind == .image ? "Image" : "Formatted text")).prefix(previewLimit))
        let bytes = items.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } }
        let inline = bytes <= inlineLimit ? items : nil
        let entry = ClipEntry(id: id, date: date, kind: kind, preview: preview, key: key, byteCount: bytes,
                              types: items.map { $0.keys.sorted() }, inlineItems: inline)
        return (entry, inline == nil ? items : nil)
    }

    static func placeholder(types: [String], size: Int, date: Date) -> ClipEntry {
        let kind: ClipKind
        let noun: String
        if types.contains(NSPasteboard.PasteboardType.string.rawValue) { kind = .text; noun = "Text" }
        else if types.contains(NSPasteboard.PasteboardType.fileURL.rawValue) { kind = .files; noun = "Files" }
        else if types.contains(NSPasteboard.PasteboardType.png.rawValue) || types.contains(NSPasteboard.PasteboardType.tiff.rawValue) { kind = .image; noun = "Image" }
        else { kind = .text; noun = "Copy" }
        let shown = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        return ClipEntry(date: date, kind: .tooBig, preview: "\(noun) too big to keep (over \(shown))",
                         key: "big:\(kind.rawValue):\(size)", byteCount: 0, types: [types], inlineItems: nil)
    }

    private static func digest(_ parts: [Data]) -> String {
        var hasher = SHA256()
        for part in parts {
            withUnsafeBytes(of: UInt64(part.count).bigEndian) { hasher.update(bufferPointer: $0) }
            hasher.update(data: part)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func isLarge(_ entry: ClipEntry) -> Bool {
        entry.kind == .image || entry.byteCount >= largeThreshold
    }

    // MARK: Limits

    private func insert(_ entry: ClipEntry, blob: [[String: Data]]?) {
        var removed = entries.filter { $0.key == entry.key }
        entries.removeAll { $0.key == entry.key }
        entries.insert(entry, at: 0)
        if let blob {
            let url = blobURL(entry.id), folder = blobDirectory
            io.async {
                do { try Self.writeBlob(blob, to: url, folder: folder) }
                catch { NSLog("Pluck could not save a clipboard history item: %@", error.localizedDescription) }
            }
        }
        removed += enforceLimits()
        removeBlobs(of: removed)
        scheduleSave()
    }

    /// Removes expired entries, text entries past the count limit, and the oldest images (then other large
    /// entries) while large entries exceed the image budget. The newest entry is never evicted for space.
    private func enforceLimits() -> [ClipEntry] {
        var removed = [ClipEntry]()
        if settings.keepDays > 0 {
            let cutoff = now().addingTimeInterval(-Double(settings.keepDays) * 86_400)
            removed += entries.filter { $0.date < cutoff }
            entries.removeAll { $0.date < cutoff }
        }
        var kept = 0
        entries.removeAll { entry in
            guard !Self.isLarge(entry) else { return false }
            kept += 1
            if kept > Self.textLimit { removed.append(entry); return true }
            return false
        }
        let budget = imageBudget
        var total = entries.reduce(0) { $0 + (Self.isLarge($1) ? $1.byteCount : 0) }
        for imagesOnly in [true, false] where total > budget {
            var index = entries.count - 1
            while total > budget, index > 0 {
                let entry = entries[index]
                if Self.isLarge(entry), !imagesOnly || entry.kind == .image {
                    total -= entry.byteCount
                    removed.append(entries.remove(at: index))
                }
                index -= 1
            }
        }
        return removed
    }

    // MARK: Files

    private func blobURL(_ id: UUID) -> URL {
        blobDirectory.appendingPathComponent(id.uuidString + ".plist")
    }

    private func removeBlobs(of removed: [ClipEntry]) {
        let urls = removed.filter(\.isStoredAsBlob).map { blobURL($0.id) }
        guard !urls.isEmpty else { return }
        io.async { for url in urls { try? FileManager.default.removeItem(at: url) } }
    }

    private func scheduleSave(immediately: Bool = false) {
        if immediately { enqueueIndexWrite(); return }
        guard pendingSave == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.enqueueIndexWrite() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + saveDelay, execute: work)
    }

    private func enqueueIndexWrite() {
        pendingSave?.cancel()
        pendingSave = nil
        let snapshot = HistoryIndex(entries: entries)
        let url = indexURL, folder = directory, blobs = blobDirectory
        io.async {
            do { try Self.writeIndex(snapshot, to: url, folder: folder, blobs: blobs) }
            catch { NSLog("Pluck could not save clipboard history: %@", error.localizedDescription) }
        }
    }

    private static func prepare(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }

    private static func writeProtected(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func writeIndex(_ index: HistoryIndex, to url: URL, folder: URL, blobs: URL) throws {
        try prepare(folder)
        try prepare(blobs)
        try writeProtected(PropertyListEncoder().encode(index), to: url)
    }

    private static func writeBlob(_ items: [[String: Data]], to url: URL, folder: URL) throws {
        try prepare(folder)
        try writeProtected(PropertyListEncoder().encode(items), to: url)
    }

    private static func readBlob(_ url: URL) throws -> [[String: Data]] {
        try PropertyListDecoder().decode([[String: Data]].self, from: Data(contentsOf: url))
    }

    // MARK: Loading and migration

    private func load() {
        let fm = FileManager.default
        do {
            try Self.prepare(directory)
            try Self.prepare(blobDirectory)
        } catch {
            NSLog("Pluck could not prepare the clipboard history folder: %@", error.localizedDescription)
        }
        var indexLoaded = false
        if fm.fileExists(atPath: indexURL.path) {
            do {
                let index = try PropertyListDecoder().decode(HistoryIndex.self, from: Data(contentsOf: indexURL))
                entries = index.entries.filter { !$0.isStoredAsBlob || fm.fileExists(atPath: blobURL($0.id).path) }
                indexLoaded = true
                if entries.count != index.entries.count { scheduleSave() }
            } catch {
                // Keep the unreadable index and the blobs it pointed to for inspection; start fresh.
                NSLog("Pluck could not read clipboard history (%@); moving it aside", error.localizedDescription)
                moveAside(indexURL, as: "Index-corrupt")
                moveAside(blobDirectory, as: "blobs-corrupt")
                try? Self.prepare(blobDirectory)
            }
        }
        if fm.fileExists(atPath: legacyURL.path) {
            if migrateLegacy() { indexLoaded = true }
        }
        if indexLoaded { removeOrphanBlobs() }
        let removed = enforceLimits()
        if !removed.isEmpty {
            removeBlobs(of: removed)
            scheduleSave()
        }
    }

    /// Reads History.plist from older builds, merges it into the current entries, writes the new layout,
    /// and deletes the old file only after the new index is written. Returns true when the index was written.
    private func migrateLegacy() -> Bool {
        let legacy: [LegacyEntry]
        do {
            legacy = try PropertyListDecoder().decode([LegacyEntry].self, from: Data(contentsOf: legacyURL))
        } catch {
            NSLog("Pluck could not read old clipboard history (%@); moving it aside", error.localizedDescription)
            moveAside(legacyURL, as: "History-corrupt")
            return false
        }
        var blobs = [UUID: [[String: Data]]]()
        var migrated = [ClipEntry]()
        for old in legacy {
            let items = old.items.map { formats -> [String: Data] in
                var formats = formats
                if formats[NSPasteboard.PasteboardType.png.rawValue] != nil {
                    formats[NSPasteboard.PasteboardType.tiff.rawValue] = nil
                }
                return formats
            }
            let bytes = items.reduce(0) { $0 + $1.values.reduce(0) { $0 + $1.count } }
            guard bytes <= maxEntryBytes, let made = Self.makeEntry(items: items, date: old.date, fallbackPreview: old.preview)
            else { continue }
            migrated.append(made.entry)
            if let blob = made.blob { blobs[made.entry.id] = blob }
        }
        let previous = entries
        var seen = Set<String>()
        entries = (entries + migrated).sorted { $0.date > $1.date }.filter { seen.insert($0.key).inserted }
        _ = enforceLimits()
        do {
            for entry in entries {
                if let blob = blobs[entry.id] { try Self.writeBlob(blob, to: blobURL(entry.id), folder: blobDirectory) }
            }
            try Self.writeIndex(HistoryIndex(entries: entries), to: indexURL, folder: directory, blobs: blobDirectory)
            try FileManager.default.removeItem(at: legacyURL)
            NSLog("Pluck moved %d clipboard history entries to the new format", migrated.count)
            return true
        } catch {
            NSLog("Pluck could not migrate clipboard history (%@); keeping the old file", error.localizedDescription)
            entries = previous
            return false
        }
    }

    private func removeOrphanBlobs() {
        let known = Set(entries.filter(\.isStoredAsBlob).map { $0.id.uuidString + ".plist" })
        let names = (try? FileManager.default.contentsOfDirectory(atPath: blobDirectory.path)) ?? []
        for name in names where !known.contains(name) {
            try? FileManager.default.removeItem(at: blobDirectory.appendingPathComponent(name))
        }
    }

    private func moveAside(_ url: URL, as prefix: String) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let suffix = url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        var target = directory.appendingPathComponent(prefix + "-" + formatter.string(from: now()) + suffix)
        if FileManager.default.fileExists(atPath: target.path) {
            target = directory.appendingPathComponent(prefix + "-" + formatter.string(from: now()) + "-" + UUID().uuidString.prefix(8) + suffix)
        }
        do {
            try FileManager.default.moveItem(at: url, to: target)
            NSLog("Pluck moved unreadable clipboard history to %@", target.path)
        } catch {
            NSLog("Pluck could not move unreadable clipboard history aside: %@", error.localizedDescription)
        }
    }
}

// MARK: - Which copies get fixed

/// Which copies "Fix copies from the terminal" looks at.
enum TerminalCopy {
    enum Kind: Equatable {
        /// A terminal: always looked at.
        case terminal
        /// An editor with a terminal (VS Code, Cursor): plain text only, and fixed only on clear signs.
        case editor
    }

    static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm"
    ]
    static let editorBundleIDs: Set<String> = ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92"]
    /// Plain text and the source tag: all an editor's terminal puts on the clipboard.
    static let plainTypes: Set<String> = [
        "public.utf8-plain-text", "NSStringPboardType", "public.utf16-plain-text", "public.utf16-external-plain-text",
        "com.apple.traditional-mac-plain-text", ClipStore.sourceType
    ]
    /// Files, images, links and attachments: never touched. (Terminal.app's ⌘C adds RTF of the same
    /// text, and some terminals add HTML: a terminal's rich text is just its styling, so it may go.)
    static let blockingTypes: Set<String> = [
        "public.file-url", "NSFilenamesPboardType", "public.url", "Apple URL pasteboard type", "public.png", "public.tiff",
        "NeXT TIFF v4.0 pasteboard type", "public.jpeg", "com.adobe.pdf", "Apple PDF pasteboard type", "public.rtfd",
        "com.apple.flat-rtfd", "NeXT RTFD pasteboard type", "com.apple.webarchive", ClipStore.reformattedType
    ]

    static func isTerminal(_ bundleID: String?) -> Bool { bundleID.map(terminalBundleIDs.contains) ?? false }

    /// `types`: every type on the pasteboard. Nil when the copy is left alone.
    static func kind(bundleID: String?, types: Set<String>, itemCount: Int, textBytes: Int) -> Kind? {
        guard let bundleID, itemCount == 1, textBytes > 0, textBytes <= CopyFormat.maxBytes,
              types.contains("public.utf8-plain-text"), types.isDisjoint(with: blockingTypes),
              types.isDisjoint(with: ClipStore.skipMarkers) else { return nil }
        if terminalBundleIDs.contains(bundleID) { return .terminal }
        if editorBundleIDs.contains(bundleID), types.isSubset(of: plainTypes) { return .editor }
        return nil
    }
}

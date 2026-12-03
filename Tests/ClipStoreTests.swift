import AppKit

// Clipboard history store tests. Every test uses its own temp directory, its own
// UserDefaults suite and a uniquely named pasteboard; nothing touches the general
// pasteboard or the real history folder.

private var failures = 0
private func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() {
        failures += 1
        print("  FAIL (line \(line)): \(message)")
    }
}

private func randomData(_ count: Int) -> Data {
    var data = Data(count: count)
    data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, count) }
    return data
}

private final class Fixture {
    let directory: URL
    let board: NSPasteboard
    let suite: String
    let settings: HistorySettings
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    var frontmost: String? = "com.example.editor"
    private var stores: [ClipStore] = []

    init() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ClipStoreTests-" + UUID().uuidString)
        board = NSPasteboard(name: .init("ClipStoreTests-" + UUID().uuidString))
        suite = "ClipStoreTests-" + UUID().uuidString
        settings = HistorySettings(defaults: UserDefaults(suiteName: suite)!)
    }

    func makeStore() -> ClipStore {
        let store = ClipStore(board: board, directory: directory, settings: settings,
                              now: { [unowned self] in self.clock }, frontmostBundleID: { [unowned self] in self.frontmost })
        stores.append(store)
        return store
    }

    func copy(_ setup: (NSPasteboardItem) -> Void) {
        let item = NSPasteboardItem()
        setup(item)
        board.clearContents()
        precondition(board.writeObjects([item]))
    }

    func copyText(_ text: String, rtf: String? = nil) {
        copy { item in
            item.setString(text, forType: .string)
            if let rtf { item.setData(Data(rtf.utf8), forType: .rtf) }
        }
    }

    func blobFiles() -> [String] {
        let folder = directory.appendingPathComponent(ClipStore.blobFolderName)
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    func cleanUp() {
        for store in stores { store.flush() }
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: directory)
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }
}

private func test(_ name: String, _ body: (Fixture) throws -> Void) rethrows {
    print("- " + name)
    let fixture = Fixture()
    defer { fixture.cleanUp() }
    try body(fixture)
}

/// Independent copy of the History.plist format written by builds before the index + blobs layout.
private struct OldEntry: Codable {
    let preview: String
    let date: Date
    let items: [[String: Data]]
}

private final class TIFFPromise: NSObject, NSPasteboardItemDataProvider {
    var requested = false
    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        requested = true
        item.setData(Data(count: 1024), forType: type)
    }
}

@main struct ClipStoreTests {
    static func main() throws {
        _ = NSApplication.shared

        try test("eviction never drops text to make room for images") { f in
            f.settings.imageBudgetMB = 40
            let store = f.makeStore()
            for i in 0..<30 {
                f.copyText("note \(i)")
                store.captureNow()
                f.clock += 1
            }
            for _ in 0..<5 {
                f.copy { $0.setData(randomData(15 * 1024 * 1024), forType: .png) }
                store.captureNow()
                f.clock += 1
            }
            store.flush()
            check(store.entries.filter { $0.kind == .text }.count == 30, "all 30 texts kept")
            let images = store.entries.filter { $0.kind == .image }
            check(images.count == 2, "two newest 15 MB images fit a 40 MB budget, got \(images.count)")
            check(store.entries.first?.kind == .image, "newest image is first")
            check(f.blobFiles().count == 2, "evicted image blobs removed, got \(f.blobFiles().count)")
            let reopened = f.makeStore()
            check(reopened.entries.count == 32, "reloaded index has 32 entries, got \(reopened.entries.count)")
        }

        try test("keepDays defaults to 0 so old history survives an upgrade") { f in
            check(f.settings.keepDays == 0, "default keepDays is 0, got \(f.settings.keepDays)")
            let store = f.makeStore()
            f.copyText("from last year")
            store.captureNow()
            f.clock += 400 * 86_400
            store.applyLimits()
            store.flush()
            let reopened = f.makeStore()
            check(store.entries.count == 1 && reopened.entries.count == 1, "nothing removed by age by default")
        }

        try test("age limit removes old entries; 0 keeps forever") { f in
            f.settings.keepDays = 30
            let store = f.makeStore()
            f.copyText("old")
            store.captureNow()
            f.clock += 31 * 86_400
            f.copyText("new")
            store.captureNow()
            check(store.entries.map(\.preview) == ["new"], "31-day-old entry dropped: \(store.entries.map(\.preview))")
            f.settings.keepDays = 0
            f.clock += 400 * 86_400
            store.applyLimits()
            check(store.entries.count == 1, "keepDays 0 keeps everything")
        }

        try test("TIFF is neither read nor stored when PNG is present") { f in
            let store = f.makeStore()
            let promise = TIFFPromise()
            f.copy { item in
                item.setData(randomData(70_000), forType: .png)
                item.setDataProvider(promise, forTypes: [.tiff])
            }
            store.captureNow()
            check(!promise.requested, "lazy TIFF was not requested")
            check(store.entries.count == 1 && store.entries[0].kind == .image, "image recorded")
            check(store.entries.first?.types == [[NSPasteboard.PasteboardType.png.rawValue]], "only PNG stored")
        }

        try test("oversize copy becomes a placeholder") { f in
            f.settings.imageBudgetMB = 1
            let store = f.makeStore()
            f.copy { $0.setData(randomData(2 * 1024 * 1024), forType: .png) }
            store.captureNow()
            check(store.entries.count == 1, "placeholder recorded")
            let entry = store.entries[0]
            check(entry.kind == .tooBig && entry.byteCount == 0, "placeholder kind and no data")
            check(entry.preview.hasPrefix("Image too big to keep"), "placeholder says what it was: \(entry.preview)")
            check(!store.restore(entry), "placeholder cannot be restored")
            store.flush()
            check(f.blobFiles().isEmpty, "no blob for placeholder")
        }

        try test("corrupt index is moved aside and history starts fresh") { f in
            try FileManager.default.createDirectory(at: f.directory, withIntermediateDirectories: true)
            try Data("not a plist".utf8).write(to: f.directory.appendingPathComponent(ClipStore.indexName))
            let blobs = f.directory.appendingPathComponent(ClipStore.blobFolderName)
            try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: blobs.appendingPathComponent(UUID().uuidString + ".plist"))
            let store = f.makeStore()
            check(store.entries.isEmpty, "fresh history")
            check(f.files().contains { $0.hasPrefix("Index-corrupt-") && $0.hasSuffix(".plist") }, "index kept aside: \(f.files())")
            check(f.files().contains { $0.hasPrefix("blobs-corrupt-") }, "its blobs kept aside")
            f.copyText("after")
            store.captureNow()
            store.flush()
            check(f.makeStore().entries.map(\.preview) == ["after"], "new history saves normally")
        }

        try test("corrupt old History.plist is moved aside") { f in
            try FileManager.default.createDirectory(at: f.directory, withIntermediateDirectories: true)
            try Data("garbage".utf8).write(to: f.directory.appendingPathComponent(ClipStore.legacyName))
            let store = f.makeStore()
            check(store.entries.isEmpty, "fresh history")
            check(f.files().contains { $0.hasPrefix("History-corrupt-") && $0.hasSuffix(".plist") }, "old file kept aside: \(f.files())")
            check(!f.files().contains(ClipStore.legacyName), "old name freed")
        }

        try test("old History.plist migrates and round-trips") { f in
            try FileManager.default.createDirectory(at: f.directory, withIntermediateDirectories: true)
            let png = randomData(300_000)
            let rtf = Data("{\\rtf1 hello}".utf8)
            let old = [
                OldEntry(preview: "hello", date: f.clock, items: [["public.utf8-plain-text": Data("hello".utf8), "public.rtf": rtf]]),
                OldEntry(preview: "Image", date: f.clock - 60, items: [["public.png": png, "public.tiff": randomData(900_000)]]),
                OldEntry(preview: "hello", date: f.clock - 120, items: [["public.utf8-plain-text": Data("hello".utf8)]])
            ]
            try PropertyListEncoder().encode(old).write(to: f.directory.appendingPathComponent(ClipStore.legacyName))
            let store = f.makeStore()
            check(store.entries.map(\.kind) == [.text, .image], "duplicate text merged: \(store.entries.map(\.preview))")
            check(!f.files().contains(ClipStore.legacyName), "old file removed after the new index was written")
            check(f.files().contains(ClipStore.indexName), "index written")
            check(f.blobFiles().count == 1, "image moved to a blob")
            let attributes = try FileManager.default.attributesOfItem(atPath: f.directory.appendingPathComponent(ClipStore.indexName).path)
            check((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "index is 0600")
            let folder = try FileManager.default.attributesOfItem(atPath: f.directory.path)
            check((folder[.posixPermissions] as? NSNumber)?.intValue == 0o700, "folder is 0700")
            let reopened = f.makeStore()
            check(reopened.entries.map(\.id) == store.entries.map(\.id), "same entries after reopening")
            check(reopened.restore(reopened.entries[1]), "image restores")
            check(f.board.data(forType: .png) == png, "PNG data intact")
            check(reopened.entries.first { $0.kind == .image }?.types == [["public.png"]], "TIFF dropped in migration")
            check(reopened.items(for: reopened.entries.first { $0.kind == .text }!)?.first?["public.rtf"] == rtf, "newest text keeps its RTF")
        }

        try test("delete one entry removes its blob") { f in
            let store = f.makeStore()
            f.copyText("a"); store.captureNow()
            f.copy { $0.setData(randomData(100_000), forType: .png) }; store.captureNow()
            f.copyText("c"); store.captureNow()
            store.flush()
            check(f.blobFiles().count == 1, "one blob")
            store.delete(store.entries[1].id)
            store.flush()
            check(store.entries.map(\.preview) == ["c", "a"], "image deleted")
            check(f.blobFiles().isEmpty, "its blob deleted")
            check(f.makeStore().entries.map(\.preview) == ["c", "a"], "deletion saved")
        }

        try test("clear removes entries and blobs") { f in
            let store = f.makeStore()
            f.copy { $0.setData(randomData(100_000), forType: .png) }; store.captureNow()
            f.copyText("x"); store.captureNow()
            store.flush()
            store.clear()
            store.flush()
            check(store.entries.isEmpty && f.blobFiles().isEmpty, "nothing left: \(f.blobFiles())")
            check(f.makeStore().entries.isEmpty, "clear saved")
        }

        try test("restore moves the entry to the top with the current date") { f in
            let store = f.makeStore()
            f.copyText("first"); store.captureNow()
            f.clock += 10
            f.copyText("second"); store.captureNow()
            f.clock += 10
            check(store.restore(store.entries[1]), "restored")
            check(store.entries.map(\.preview) == ["first", "second"], "moved to top")
            check(store.entries[0].date == f.clock, "date updated")
            check(f.board.string(forType: .string) == "first", "pasteboard holds it")
            store.captureNow()
            check(store.entries.count == 2, "restore is not recorded again")
        }

        try test("dedupe on plain string, newest wins") { f in
            let store = f.makeStore()
            f.copyText("same", rtf: "{\\rtf1 one}"); store.captureNow()
            f.copyText("other"); store.captureNow()
            f.copyText("same", rtf: "{\\rtf1 two}"); store.captureNow()
            f.copyText("same", rtf: "{\\rtf1 three}"); store.captureNow()
            check(store.entries.map(\.preview) == ["same", "other"], "one row per text: \(store.entries.map(\.preview))")
            check(store.items(for: store.entries[0])?.first?["public.rtf"] == Data("{\\rtf1 three}".utf8), "newest formatting kept")
            let png = randomData(50_000)
            f.copy { $0.setData(png, forType: .png) }; store.captureNow()
            f.copy { $0.setData(png, forType: .png); $0.setData(Data(count: 10), forType: .tiff) }; store.captureNow()
            check(store.entries.filter { $0.kind == .image }.count == 1, "same PNG is one row")
        }

        try test("files with the same name stay separate; same file dedupes") { f in
            let store = f.makeStore()
            for path in ["/tmp/a/README.md", "/tmp/b/README.md", "/tmp/a/README.md"] {
                f.copy { item in
                    item.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
                    item.setString("README.md", forType: .string)
                }
                store.captureNow()
            }
            check(store.entries.count == 2 && store.entries.allSatisfy { $0.kind == .files }, "two file rows: \(store.entries.map(\.kind))")
            check(store.entries.first?.preview == "README.md", "row shows the file name")
        }

        try test("debounced save reaches disk without flush") { f in
            let store = f.makeStore()
            store.saveDelay = 0.05
            f.copyText("debounced")
            store.captureNow()
            check(!FileManager.default.fileExists(atPath: f.directory.appendingPathComponent(ClipStore.indexName).path),
                  "not written synchronously on capture")
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let other = ClipStore(board: f.board, directory: f.directory, settings: f.settings)
            check(other.entries.map(\.preview) == ["debounced"], "saved by the timer: \(other.entries.map(\.preview))")
        }

        try test("ignored apps, concealed markers and Universal Clipboard are skipped") { f in
            let store = f.makeStore()
            f.frontmost = "com.apple.Passwords"
            f.copyText("hunter2"); store.captureNow()
            check(store.entries.isEmpty, "frontmost Passwords app ignored")
            f.frontmost = "com.example.editor"
            f.copy { $0.setString("vault", forType: .string); $0.setString("com.bitwarden.desktop", forType: .init("org.nspasteboard.source")) }
            store.captureNow()
            check(store.entries.isEmpty, "org.nspasteboard.source app ignored")
            f.copy { $0.setString("tagged", forType: .string); $0.setString("com.example.notes", forType: .init("org.nspasteboard.source")) }
            store.captureNow()
            check(store.entries.map(\.preview) == ["tagged"], "source tag alone does not skip")
            for marker in ClipStore.skipMarkers {
                if marker.contains(" ") {
                    // Not a UTI; apps set it with the legacy pasteboard API.
                    f.board.declareTypes([.string, .init(marker)], owner: nil)
                    f.board.setString("secret " + marker, forType: .string)
                    f.board.setData(Data(), forType: .init(marker))
                } else {
                    f.copy { $0.setString("secret " + marker, forType: .string); $0.setData(Data(), forType: .init(marker)) }
                }
                store.captureNow()
            }
            check(store.entries.count == 1, "every marker skipped: \(store.entries.map(\.preview))")
            f.copy { $0.setString("from phone", forType: .string); $0.setData(Data(), forType: .init("com.apple.is-remote-clipboard")) }
            store.captureNow()
            check(store.entries.count == 2, "Universal Clipboard kept by default")
            f.settings.skipUniversalClipboard = true
            f.copy { $0.setString("from phone 2", forType: .string); $0.setData(Data(), forType: .init("com.apple.is-remote-clipboard")) }
            store.captureNow()
            check(store.entries.count == 2, "Universal Clipboard skipped when the option is on")
            f.settings.historyPaused = true
            f.copyText("while paused"); store.captureNow()
            check(store.entries.count == 2, "paused history records nothing")
        }

        try test("search uses the cached preview, ignoring case") { f in
            let store = f.makeStore()
            f.copyText("Hello World"); store.captureNow()
            f.copyText("한국어 텍스트"); store.captureNow()
            f.copyText("Cafe\u{301} menu"); store.captureNow()
            check(store.search("WORLD").map(\.preview) == ["Hello World"], "case-insensitive")
            check(store.search("국어").count == 1, "Korean substring")
            check(store.search("café").count == 1, "decomposed and precomposed match")
            check(store.search("").count == 3 && store.search("zzz").isEmpty, "empty and no match")
        }

        try test("CRLF TSV pastes without stray carriage returns") { _ in
            let item = tablePasteItem(tsv: "a\tb\r\nc\td\r\ne\tf")
            let text = item.string(forType: .string) ?? ""
            check(text == "a\tb\nc\td\ne\tf", "plain text normalized: \(text.debugDescription)")
            check(item.string(forType: tabularType) == text, "TSV normalized")
            let html = String(data: item.data(forType: .html) ?? Data(), encoding: .utf8) ?? ""
            check(!html.contains("\r") && html.contains("<td>b</td></tr><tr><td>c</td>"), "HTML rows clean")
            check(item.data(forType: .rtf) != nil, "rich table built (rows have equal cell counts)")
        }

        try test("entries keep their source app and Pluck's capture info across a reload") { f in
            let store = f.makeStore()
            f.frontmost = "com.apple.Terminal"
            f.copyText("npm run build")
            let info = CaptureInfo(mode: .terminal, exact: true, monospaced: true, lines: 1)
            let added = store.captureNow(capture: info)
            check(added?.capture == info && added?.source?.bundleID == "com.apple.Terminal", "returned entry carries the metadata")
            f.frontmost = "com.example.editor"
            f.clock += 1
            f.copyText("someone else's copy")
            let plain = store.captureNow()
            check(plain?.capture == nil && plain?.source?.bundleID == "com.example.editor", "other copies: source only")
            check(store.captureNow() == nil, "nothing new: nil")
            f.frontmost = AppFolders.bundleID
            f.clock += 1
            f.copyText("from Pluck's own window")
            check(store.captureNow()?.source == nil, "Pluck itself isn't recorded as a source")
            store.flush()
            let reopened = f.makeStore()
            let terminal = reopened.entries.first { $0.preview == "npm run build" }
            check(terminal?.capture == info, "capture info survives a reload")
            check(terminal?.source?.bundleID == "com.apple.Terminal", "source survives a reload")
            f.frontmost = "com.apple.Passwords"
            f.copyText("secret")
            check(reopened.captureNow(capture: info) == nil, "ignored apps stay out, with or without capture info")
        }

        try test("an index written before source and capture existed still loads") { f in
            // The version-2 index of earlier builds: no source, no capture keys.
            let entry = ClipEntry(date: f.clock, kind: .text, preview: "old copy", key: "t:old", byteCount: 8,
                                  types: [["public.utf8-plain-text"]], inlineItems: [["public.utf8-plain-text": Data("old copy".utf8)]])
            var dict = try PropertyListSerialization.propertyList(from: PropertyListEncoder().encode([entry]), format: nil) as! [[String: Any]]
            check(dict[0]["source"] == nil && dict[0]["capture"] == nil, "nil metadata isn't written")
            dict[0]["capture"] = ["mode": "hologram"] // a mode from some future build: ignored, not fatal
            let index: [String: Any] = ["version": 2, "entries": dict]
            try FileManager.default.createDirectory(at: f.directory, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: index, format: .binary, options: 0)
                .write(to: f.directory.appendingPathComponent(ClipStore.indexName))
            let store = f.makeStore()
            check(store.entries.count == 1 && store.entries[0].preview == "old copy", "old entry loaded")
            check(store.entries[0].source == nil && store.entries[0].capture == nil, "and simply lacks metadata")
            check(!f.files().contains { $0.hasPrefix("Index-corrupt") }, "not moved aside as corrupt")
        }

        let wrapped = "⏺ The terminal hands macOS whatever is drawn on the screen, row by\n  row, so a long line arrives broken."
        let wrappedFixed = "The terminal hands macOS whatever is drawn on the screen, row by row, so a long line arrives broken."
        let rtf = "{\\rtf1\\ansi {\\fonttbl\\f0 Menlo;} \\f0 text}"

        try test("a terminal copy is recorded, fixed on the clipboard and keeps its original") { f in
            f.frontmost = "com.apple.Terminal"
            let store = f.makeStore()
            store.fixQueue = nil
            store.copyFixer = { text, strict in CopyFormat.fix(text, context: FormatContext(strict: strict)) }
            var reported: [(ClipEntry?, FormatFix, String)] = []
            store.onReformat = { reported.append(($0, $1, $2)) }
            // Terminal.app's ⌘C carries RTF of the same text: it's only styling, so it goes.
            f.copyText(wrapped, rtf: rtf)
            let recorded = store.captureNow()
            check(f.board.string(forType: .string) == wrappedFixed, "the clipboard holds the fixed text")
            let types = Set((f.board.types ?? []).map(\.rawValue))
            check(types.contains(ClipStore.reformattedType) && !types.contains("public.rtf"), "marked as Pluck's, no stale RTF: \(types)")
            check(store.entries.count == 1, "one entry, not two")
            let entry = store.entries[0]
            check(entry.id == recorded?.id && entry.preview == wrappedFixed, "the entry became the fixed text")
            check(entry.formatFix == "Joined 1 wrapped line · Claude Code marks removed", "what changed: \(entry.formatFix ?? "nil")")
            check(entry.source?.bundleID == "com.apple.Terminal", "source kept")
            let original = store.items(for: entry)?.first?[ClipStore.originalType].flatMap { String(data: $0, encoding: .utf8) }
            check(original == wrapped, "the original is kept")
            check(reported.count == 1 && reported.first?.2 == wrapped && reported.first?.0?.id == entry.id, "reported once")
            check(store.captureNow() == nil, "Pluck's own write isn't recorded again")
            check(store.undoFix(wrapped) && f.board.string(forType: .string) == wrapped, "Undo puts the original back")
            check(store.captureNow() == nil && reported.count == 1, "and it isn't recorded or fixed again")
            check(!store.undoFix("again"), "Undo works once")
            f.copyText(wrapped)
            store.captureNow()
            f.copyText("newer")
            check(!store.undoFix(wrapped) && f.board.string(forType: .string) == "newer", "Undo after a newer copy leaves it alone")
            store.captureNow()
            // ↩ in History: the fixed text, without the private original type.
            f.copyText("something else")
            store.captureNow()
            check(store.restore(entry), "restore")
            let restoredTypes = Set((f.board.types ?? []).map(\.rawValue))
            check(f.board.string(forType: .string) == wrappedFixed && !restoredTypes.contains(ClipStore.originalType),
                  "restore pastes the fixed text and never the private type: \(restoredTypes)")
            // ⌥↩: the original, marked so it isn't fixed again.
            f.copyText("another")
            store.captureNow()
            check(store.restoreOriginal(store.entries.first { $0.formatFix != nil }!), "restore original")
            check(f.board.string(forType: .string) == wrapped, "the original is on the clipboard")
            check(store.captureNow() == nil && store.entries[0].formatFix != nil, "no new entry; the fixed one moved to the top")
            check(reported.count == 2, "the original isn't fixed again (two real copies were): \(reported.count)")
            check(store.restoreOriginal(store.entries.first { $0.formatFix == nil }!) == false, "an unfixed entry has no original")
            store.flush()
            let reopened = f.makeStore()
            check(reopened.entries.contains { $0.formatFix == entry.formatFix && $0.preview == wrappedFixed }, "the fix note survives a reload")
        }

        try test("the same copy twice keeps one fixed entry") { f in
            f.frontmost = "com.googlecode.iterm2"
            let store = f.makeStore()
            store.fixQueue = nil
            store.copyFixer = { text, _ in CopyFormat.fix(text) }
            f.copyText(wrapped)
            store.captureNow()
            f.clock += 1
            f.copyText(wrapped)
            store.captureNow()
            check(store.entries.count == 1 && store.entries[0].formatFix != nil, "deduped on the fixed text: \(store.entries.count)")
        }

        try test("copies that are left alone") { f in
            let store = f.makeStore()
            store.fixQueue = nil
            var asked = 0
            store.copyFixer = { text, _ in asked += 1; return CopyFormat.fix(text) }
            func attempt(_ app: String?, enabled: Bool = true, own: Bool = false, capture: CaptureInfo? = nil, _ setup: (NSPasteboardItem) -> Void) -> Bool {
                f.frontmost = app
                store.fixEnabled = { enabled }
                f.clock += 1
                f.copy(setup)
                store.captureNow(capture: capture, ownWrite: own)
                return f.board.string(forType: .string) != wrapped && f.board.string(forType: .string) != nil
            }
            let plain: (NSPasteboardItem) -> Void = { $0.setString(wrapped, forType: .string) }
            check(!attempt("com.apple.TextEdit", plain), "an app that isn't a terminal")
            check(!attempt("com.apple.Terminal", enabled: false, plain), "the setting is off")
            check(!attempt("com.apple.Terminal", own: true, plain), "Pluck's own write (Copy read text, Undo)")
            check(!attempt("com.apple.Terminal", capture: CaptureInfo(mode: .terminal, exact: true), plain), "Pluck's own capture")
            check(!attempt("com.apple.Terminal") { $0.setString(wrapped, forType: .string); $0.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")) },
                  "a concealed copy")
            check(!attempt("com.apple.Terminal") { $0.setString(wrapped, forType: .string); $0.setString("file:///tmp/a", forType: .fileURL) }, "with files")
            check(!attempt("com.microsoft.VSCode") { $0.setString(wrapped, forType: .string); $0.setString("<b>x</b>", forType: .html) },
                  "VS Code's editor (rich text)")
            check(asked == 0, "the fixer wasn't even asked: \(asked)")
            check(attempt("com.microsoft.VSCode", plain), "VS Code's terminal with Claude Code's marks is fixed")
            check(attempt("com.apple.Terminal", plain), "and Terminal")
            f.settings.historyPaused = true
            f.copy(plain)
            check(store.captureNow() == nil && f.board.string(forType: .string) == wrapped, "paused history: nothing is read")
        }

        try test("a copy made while the fix runs wins") { f in
            f.frontmost = "com.apple.Terminal"
            let store = f.makeStore()
            store.fixQueue = DispatchQueue(label: "ClipStoreTests.fix")
            store.copyFixer = { text, _ in Thread.sleep(forTimeInterval: 0.05); return CopyFormat.fix(text) }
            var reported = 0
            store.onReformat = { _, _, _ in reported += 1 }
            f.copyText(wrapped)
            store.captureNow()
            f.copyText("newer copy")
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            check(f.board.string(forType: .string) == "newer copy" && reported == 0, "the newer copy stays")
            f.copyText(wrapped)
            store.captureNow()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            check(f.board.string(forType: .string) == wrappedFixed && reported == 1, "an untouched copy is fixed off the main thread")
        }

        try test("which copies are looked at") { _ in
            let plain: Set<String> = ["public.utf8-plain-text"]
            check(TerminalCopy.kind(bundleID: "com.apple.Terminal", types: plain.union(["public.rtf"]), itemCount: 1, textBytes: 10) == .terminal, "Terminal with RTF")
            check(TerminalCopy.kind(bundleID: "com.mitchellh.ghostty", types: plain.union(["public.html"]), itemCount: 1, textBytes: 10) == .terminal, "Ghostty with HTML")
            check(TerminalCopy.kind(bundleID: "com.todesktop.230313mzl4w4u92", types: plain.union([ClipStore.sourceType]), itemCount: 1, textBytes: 10) == .editor, "Cursor, plain")
            check(TerminalCopy.kind(bundleID: "com.microsoft.VSCode", types: plain.union(["vscode-editor-data"]), itemCount: 1, textBytes: 10) == nil, "VS Code's editor")
            check(TerminalCopy.kind(bundleID: "com.apple.Terminal", types: plain, itemCount: 2, textBytes: 10) == nil, "two items")
            check(TerminalCopy.kind(bundleID: "com.apple.Terminal", types: plain, itemCount: 1, textBytes: 256 * 1024 + 1) == nil, "over 256 KB")
            check(TerminalCopy.kind(bundleID: "com.apple.Terminal", types: plain.union([ClipStore.reformattedType]), itemCount: 1, textBytes: 10) == nil, "already Pluck's")
            check(TerminalCopy.kind(bundleID: "com.apple.Terminal", types: plain.union(["org.nspasteboard.TransientType"]), itemCount: 1, textBytes: 10) == nil, "transient")
            check(TerminalCopy.kind(bundleID: "com.apple.Terminal", types: ["public.rtf"], itemCount: 1, textBytes: 10) == nil, "no plain text")
            check(TerminalCopy.kind(bundleID: nil, types: plain, itemCount: 1, textBytes: 10) == nil, "unknown app")
        }

        try test("polling speeds up while a terminal is in front") { f in
            let store = f.makeStore()
            check(store.pollInterval == 0.5, "half a second normally")
            store.setFastPolling(true)
            check(store.pollInterval == 0.1, "a tenth while a terminal is in front")
            store.start()
            store.setFastPolling(false)
            check(store.pollInterval == 0.5, "back to half a second")
            store.stop()
        }

        if failures > 0 {
            print("ClipStoreTests: \(failures) failure(s)")
            exit(1)
        }
        print("ClipStoreTests: all passed")
    }
}

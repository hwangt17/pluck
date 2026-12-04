import AppKit

// Folder and settings migration from the ScreenCopy name. Every test works in its own temp
// directory and UserDefaults suite; the real Application Support folders are never touched.

private var failures = 0
private func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() {
        failures += 1
        print("  FAIL (line \(line)): \(message)")
    }
}

private let fm = FileManager.default
private let day = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15

private func test(_ name: String, _ body: (URL) throws -> Void) rethrows {
    print("- " + name)
    let base = fm.temporaryDirectory.appendingPathComponent("AppFoldersTests-" + UUID().uuidString, isDirectory: true)
    try? fm.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    try body(base)
}

private func names(_ folder: URL) -> [String] {
    ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0 != ".DS_Store" }.sorted()
}

/// A ScreenCopy folder like the one the old builds left: Index.plist, a blob and History.plist.
private func makeLegacyFolder(in base: URL) throws -> (folder: URL, blob: Data) {
    let old = base.appendingPathComponent("ScreenCopy", isDirectory: true)
    let blobs = old.appendingPathComponent("blobs", isDirectory: true)
    try fm.createDirectory(at: blobs, withIntermediateDirectories: true)
    let index = try PropertyListSerialization.data(fromPropertyList: ["version": 2, "entries": [Any]()], format: .binary, options: 0)
    try index.write(to: old.appendingPathComponent("Index.plist"))
    let history = try PropertyListSerialization.data(fromPropertyList: [Any](), format: .binary, options: 0)
    try history.write(to: old.appendingPathComponent("History.plist"))
    var blob = Data(count: 300_000)
    blob.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, 300_000) }
    try blob.write(to: blobs.appendingPathComponent(UUID().uuidString + ".plist"))
    return (old, blob)
}

@main enum AppFoldersTests {
    static func main() throws {
        try test("old folder moves to Pluck byte for byte and is kept as ScreenCopy-migrated-<date>") { base in
            let (old, blob) = try makeLegacyFolder(in: base)
            let snapshot = base.appendingPathComponent("snapshot")
            try fm.copyItem(at: old, to: snapshot)
            let result = migrateLegacyHistoryFolder(in: base, now: day)
            let archive = base.appendingPathComponent("ScreenCopy-migrated-20270115")
            check(result == .migrated(archive: archive), "result: \(result)")
            let new = base.appendingPathComponent("Pluck")
            check(fm.contentsEqual(atPath: new.path, andPath: snapshot.path), "Pluck equals the old folder")
            check(fm.contentsEqual(atPath: archive.path, andPath: snapshot.path), "old folder kept intact under the archive name")
            check(!fm.fileExists(atPath: old.path), "ScreenCopy renamed, not left in place")
            let blobName = names(new.appendingPathComponent("blobs")).first ?? ""
            check((try? Data(contentsOf: new.appendingPathComponent("blobs/" + blobName))) == blob, "blob bytes equal")
            check(names(base) == ["Pluck", "ScreenCopy-migrated-20270115", "snapshot"], "no temp folders left: \(names(base))")
            check(migrateLegacyHistoryFolder(in: base, now: day) == .nothingToMigrate, "second run does nothing")
        }

        try test("ClipStore opens the migrated history") { base in
            let old = base.appendingPathComponent("ScreenCopy")
            let suite = "AppFoldersTests-" + UUID().uuidString
            defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
            let settings = HistorySettings(defaults: UserDefaults(suiteName: suite)!)
            let board = NSPasteboard(name: .init("AppFoldersTests-" + UUID().uuidString))
            defer { board.releaseGlobally() }
            let writer = ClipStore(board: board, directory: old, settings: settings, frontmostBundleID: { nil })
            board.clearContents()
            board.setString("kept across the rename", forType: .string)
            writer.captureNow()
            writer.flush()
            _ = migrateLegacyHistoryFolder(in: base, now: day)
            let reader = ClipStore(board: board, directory: base.appendingPathComponent("Pluck"), settings: settings, frontmostBundleID: { nil })
            check(reader.entries.map(\.preview) == ["kept across the rename"], "entries: \(reader.entries.map(\.preview))")
        }

        try test("Pluck with history already present: nothing moves") { base in
            let (old, _) = try makeLegacyFolder(in: base)
            let new = base.appendingPathComponent("Pluck")
            try fm.createDirectory(at: new, withIntermediateDirectories: true)
            try Data("new".utf8).write(to: new.appendingPathComponent("Index.plist"))
            check(migrateLegacyHistoryFolder(in: base, now: day) == .alreadyMigrated, "already migrated")
            check(names(old) == ["History.plist", "Index.plist", "blobs"], "old folder untouched")
            check((try? Data(contentsOf: new.appendingPathComponent("Index.plist"))) == Data("new".utf8), "new index untouched")
        }

        try test("an empty Pluck folder (only an empty blobs folder) is replaced by the old history") { base in
            _ = try makeLegacyFolder(in: base)
            try fm.createDirectory(at: base.appendingPathComponent("Pluck/blobs"), withIntermediateDirectories: true)
            guard case .migrated = migrateLegacyHistoryFolder(in: base, now: day) else { check(false, "not migrated"); return }
            check(names(base.appendingPathComponent("Pluck")) == ["History.plist", "Index.plist", "blobs"], "history moved in")
        }

        try test("a leftover partial copy is discarded and the move redone") { base in
            _ = try makeLegacyFolder(in: base)
            let partial = base.appendingPathComponent("Pluck.migrating-1234")
            try fm.createDirectory(at: partial, withIntermediateDirectories: true)
            try Data("half".utf8).write(to: partial.appendingPathComponent("Index.plist"))
            guard case .migrated = migrateLegacyHistoryFolder(in: base, now: day) else { check(false, "not migrated"); return }
            check(names(base) == ["Pluck", "ScreenCopy-migrated-20270115"], "partial removed: \(names(base))")
        }

        try test("an existing archive name gets a counter") { base in
            _ = try makeLegacyFolder(in: base)
            try fm.createDirectory(at: base.appendingPathComponent("ScreenCopy-migrated-20270115"), withIntermediateDirectories: true)
            let result = migrateLegacyHistoryFolder(in: base, now: day)
            check(result == .migrated(archive: base.appendingPathComponent("ScreenCopy-migrated-20270115-2")), "result: \(result)")
        }

        try test("unreadable Index.plist: nothing changes") { base in
            let (old, _) = try makeLegacyFolder(in: base)
            try Data("not a plist".utf8).write(to: old.appendingPathComponent("Index.plist"))
            guard case .failed = migrateLegacyHistoryFolder(in: base, now: day) else { check(false, "should fail"); return }
            check(names(base) == ["ScreenCopy"], "only the old folder remains: \(names(base))")
        }

        try test("no old folder: nothing to do") { base in
            check(migrateLegacyHistoryFolder(in: base, now: day) == .nothingToMigrate, "nothing to migrate")
            check(names(base).isEmpty, "nothing created")
        }

        try test("history settings copy once from the old domain, never overwriting") { _ in
            let suite = "AppFoldersTests-" + UUID().uuidString
            defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
            let defaults = UserDefaults(suiteName: suite)!
            defaults.set(7, forKey: HistorySettings.Key.keepDays)
            let legacy: [String: Any] = [HistorySettings.Key.historyPaused: true, HistorySettings.Key.keepDays: 30,
                                         HistorySettings.Key.ignoredBundleIDs: ["com.example.vault"], "NSStatusItem Visible": true]
            check(migrateLegacyDefaults(from: legacy, to: defaults) == 2, "paused + ignored copied")
            let settings = HistorySettings(defaults: defaults)
            check(settings.historyPaused, "paused history stays paused")
            check(settings.keepDays == 7, "existing value kept")
            check(settings.ignoredBundleIDs == ["com.example.vault"], "ignored apps copied")
            check(defaults.object(forKey: "NSStatusItem Visible") == nil, "unrelated keys not copied")
            settings.historyPaused = false
            check(migrateLegacyDefaults(from: legacy, to: defaults) == 0 && !settings.historyPaused, "runs only once")
        }

        if failures > 0 {
            print("AppFoldersTests: \(failures) failure(s)")
            exit(1)
        }
        print("AppFoldersTests: all passed")
    }
}

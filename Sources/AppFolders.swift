import Foundation

// Names and one-time moves from the app's old name (ScreenCopy, bundle id
// local.screencopy.app) to Pluck (local.pluck.app).
enum AppFolders {
    static let bundleID = "local.pluck.app"
    static let legacyBundleID = "local.screencopy.app"
    static let folderName = "Pluck"
    static let legacyFolderName = "ScreenCopy"

    static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    /// ~/Library/Application Support/Pluck, where clipboard history lives.
    static var history: URL {
        applicationSupport.appendingPathComponent(folderName, isDirectory: true)
    }
}

enum FolderMigration: Equatable {
    /// There is no old folder.
    case nothingToMigrate
    /// The new folder already holds history; the old folder (if any) was left alone.
    case alreadyMigrated
    /// The old folder was copied, verified, and renamed to `archive` (nil if that rename failed;
    /// the copy is complete and the old folder is still in place).
    case migrated(archive: URL?)
    /// Nothing was changed except removing our own partial copy; the old folder is untouched.
    case failed(String)
}

/// Moves `<base>/ScreenCopy` to `<base>/Pluck` once, safely:
/// - does nothing if Pluck already holds history (an empty Pluck folder, e.g. made by a launch
///   that skipped migration, is replaced);
/// - copies to a temporary sibling, checks the copy is byte-identical and its plists are
///   readable, and only then renames it to Pluck, so a crash never leaves a half-copied Pluck;
/// - keeps the old folder, renamed to `ScreenCopy-migrated-<date>`, instead of deleting it.
@discardableResult
func migrateLegacyHistoryFolder(in base: URL, now: Date = Date()) -> FolderMigration {
    let fm = FileManager.default
    let old = base.appendingPathComponent(AppFolders.legacyFolderName, isDirectory: true)
    let new = base.appendingPathComponent(AppFolders.folderName, isDirectory: true)
    var isDirectory: ObjCBool = false
    guard fm.fileExists(atPath: old.path, isDirectory: &isDirectory), isDirectory.boolValue else {
        return .nothingToMigrate
    }
    // Partial copies left by an interrupted earlier attempt; the old folder is still the source.
    let tempPrefix = AppFolders.folderName + ".migrating-"
    for name in (try? fm.contentsOfDirectory(atPath: base.path)) ?? [] where name.hasPrefix(tempPrefix) {
        try? fm.removeItem(at: base.appendingPathComponent(name))
    }
    if fm.fileExists(atPath: new.path) {
        guard isEmptyHistoryFolder(new) else { return .alreadyMigrated }
        do { try fm.removeItem(at: new) } catch { return .failed("could not replace the empty Pluck folder: \(error.localizedDescription)") }
    }
    let temp = base.appendingPathComponent(tempPrefix + UUID().uuidString, isDirectory: true)
    do {
        try fm.copyItem(at: old, to: temp)
        guard fm.contentsEqual(atPath: old.path, andPath: temp.path) else {
            throw MigrationError("the copy did not match the original")
        }
        for name in [ClipStore.indexName, ClipStore.legacyName] {
            let file = temp.appendingPathComponent(name)
            guard fm.fileExists(atPath: file.path) else { continue }
            _ = try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
        }
        try fm.moveItem(at: temp, to: new)
    } catch {
        try? fm.removeItem(at: temp)
        NSLog("Pluck could not move clipboard history from %@ (%@); left it in place", old.path, error.localizedDescription)
        return .failed(error.localizedDescription)
    }
    let archive = archiveURL(for: old, in: base, now: now)
    do {
        try fm.moveItem(at: old, to: archive)
        NSLog("Pluck moved clipboard history to %@; the old folder is kept as %@", new.path, archive.path)
        return .migrated(archive: archive)
    } catch {
        NSLog("Pluck copied clipboard history to %@ but could not rename the old folder: %@", new.path, error.localizedDescription)
        return .migrated(archive: nil)
    }
}

private struct MigrationError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// True when the folder has no history: nothing, or only an empty blobs folder (and .DS_Store).
private func isEmptyHistoryFolder(_ folder: URL) -> Bool {
    let fm = FileManager.default
    guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return false }
    for name in names where name != ".DS_Store" {
        guard name == ClipStore.blobFolderName,
              let blobs = try? fm.contentsOfDirectory(atPath: folder.appendingPathComponent(name).path),
              blobs.allSatisfy({ $0 == ".DS_Store" }) else { return false }
    }
    return true
}

private func archiveURL(for old: URL, in base: URL, now: Date) -> URL {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd"
    let stem = AppFolders.legacyFolderName + "-migrated-" + formatter.string(from: now)
    var candidate = base.appendingPathComponent(stem, isDirectory: true)
    var counter = 2
    while FileManager.default.fileExists(atPath: candidate.path) {
        candidate = base.appendingPathComponent(stem + "-\(counter)", isDirectory: true)
        counter += 1
    }
    return candidate
}

/// Copies history settings from the old app's defaults domain once, so a paused history stays
/// paused and ignored apps stay ignored after the bundle id change. Never overwrites a value
/// already set for Pluck and never changes the old domain. Returns the number of keys copied.
@discardableResult
func migrateLegacyDefaults(from legacy: [String: Any]?, to defaults: UserDefaults) -> Int {
    let doneKey = "migratedLegacyDefaults"
    guard !defaults.bool(forKey: doneKey) else { return 0 }
    var copied = 0
    if let legacy {
        let keys = [HistorySettings.Key.historyPaused, HistorySettings.Key.keepDays, HistorySettings.Key.imageBudgetMB,
                    HistorySettings.Key.ignoredBundleIDs, HistorySettings.Key.skipUniversalClipboard]
        for key in keys where defaults.object(forKey: key) == nil {
            guard let value = legacy[key] else { continue }
            defaults.set(value, forKey: key)
            copied += 1
        }
    }
    defaults.set(true, forKey: doneKey)
    return copied
}

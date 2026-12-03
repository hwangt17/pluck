import Foundation

// Clipboard history settings in one place, backed by UserDefaults so a later
// Settings window can bind to the same keys.
final class HistorySettings {
    enum Key {
        static let historyPaused = "historyPaused"
        static let keepDays = "keepDays"
        static let imageBudgetMB = "imageBudgetMB"
        static let ignoredBundleIDs = "ignoredBundleIDs"
        static let skipUniversalClipboard = "skipUniversalClipboard"
    }

    static let defaultIgnoredBundleIDs = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password",
        "com.agilebits.onepassword7", "com.bitwarden.desktop"
    ]

    static let standard = HistorySettings()

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var historyPaused: Bool {
        get { defaults.bool(forKey: Key.historyPaused) }
        set { defaults.set(newValue, forKey: Key.historyPaused) }
    }

    /// Entries older than this are removed. 0 (the default) keeps them forever, so a
    /// first launch or an upgrade never deletes history the user already has.
    var keepDays: Int {
        get { (defaults.object(forKey: Key.keepDays) as? NSNumber)?.intValue ?? 0 }
        set { defaults.set(max(0, newValue), forKey: Key.keepDays) }
    }

    /// Disk budget for images and other large entries. Text is never evicted to make room for them.
    var imageBudgetMB: Int {
        get { (defaults.object(forKey: Key.imageBudgetMB) as? NSNumber)?.intValue ?? 200 }
        set { defaults.set(max(1, newValue), forKey: Key.imageBudgetMB) }
    }

    var ignoredBundleIDs: [String] {
        get { defaults.stringArray(forKey: Key.ignoredBundleIDs) ?? Self.defaultIgnoredBundleIDs }
        set { defaults.set(newValue, forKey: Key.ignoredBundleIDs) }
    }

    /// Skip items that arrive from another device through Universal Clipboard.
    var skipUniversalClipboard: Bool {
        get { defaults.bool(forKey: Key.skipUniversalClipboard) }
        set { defaults.set(newValue, forKey: Key.skipUniversalClipboard) }
    }
}

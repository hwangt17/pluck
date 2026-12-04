import AppKit
import Carbon

// Settings that need deciding rather than drawing: what a key pressed in the shortcut recorder
// does, the choices in the History tab's menus, and the names shown for ignored apps. Pure, so
// tests can check them without a window.

enum SettingsTab: String, CaseIterable {
    case general, shortcuts, history, permissions, about

    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .shortcuts: return "keyboard"
        case .history: return "doc.text"
        case .permissions: return "checkmark.shield"
        case .about: return "info.circle"
        }
    }
}

extension ShortcutAction {
    /// Sentence-case names for the Shortcuts tab (menus keep their title-case `title`).
    var settingsTitle: String {
        switch self {
        case .copyText: return "Copy text or table"
        case .captureTable: return "Capture table"
        case .copyTableMarkdown: return "Copy table as Markdown"
        case .copyTerminal: return "Copy terminal area"
        case .captureImageArea: return "Capture area as image"
        case .captureWindow: return "Capture window"
        case .captureFullScreen: return "Capture full screen"
        case .openHistory: return "Open history"
        }
    }

    var settingsSubtitle: String? {
        switch self {
        case .copyText: return "Drag over anything on screen"
        case .copyTerminal: return "Exact text when the terminal allows it"
        default: return nil
        }
    }

    /// The subtitle with the user's keys: Capture window points at the area key, then Space
    /// (screencapture -i switches to a window on Space, as macOS's own ⇧⌘4 does).
    func settingsSubtitle(keys: [ShortcutAction: String]) -> String? {
        if self == .captureWindow, let area = keys[.captureImageArea] { return "Or \(area), then Space" }
        return settingsSubtitle
    }
}

/// What the recorder does with one key press.
enum RecorderOutcome: Equatable {
    /// Free: save it.
    case save(KeyCombo)
    /// Refused (macOS, every app, another Pluck action, or no modifier): say why, don't save.
    case refuse(String)
    /// An app-level clash: ask "Use it anyway" or keep the old one.
    case confirm(KeyCombo, String)
    /// Esc: stop recording, change nothing.
    case cancel
    /// ⌫: remove the shortcut ("Set key").
    case clear

    /// `modifiers` are Carbon flags (cmdKey, optionKey, controlKey, shiftKey).
    static func decide(keyCode: Int, modifiers: Int, for action: ShortcutAction, current: [ShortcutAction: KeyCombo],
                       checker: ShortcutClashChecker) -> RecorderOutcome {
        let combo = KeyCombo(keyCode: keyCode, modifiers: modifiers)
        if combo.modifiers == 0 {
            if keyCode == kVK_Escape { return .cancel }
            if keyCode == kVK_Delete || keyCode == kVK_ForwardDelete { return .clear }
        }
        switch checker.check(combo, for: action, current: current) {
        case nil: return .save(combo)
        case .refuse(let message)?: return .refuse(message)
        case .warn(let message)?: return .confirm(combo, message)
        }
    }
}

/// Carbon modifier flags from an NSEvent's.
func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> Int {
    var result = 0
    if flags.contains(.command) { result |= cmdKey }
    if flags.contains(.option) { result |= optionKey }
    if flags.contains(.control) { result |= controlKey }
    if flags.contains(.shift) { result |= shiftKey }
    return result
}

/// The recorder's footnote: the screenshot keys are the Mac's own.
let shortcutFootnote = "Area and full screen start on the Mac’s own screenshot keys, ⇧⌘4 and ⇧⌘3; Space after ⇧⌘4 switches to a window, as on any Mac."

/// System Settings → Keyboard, where Keyboard Shortcuts → Screenshots lives. Opening it changes nothing.
func openKeyboardShortcutsSettings() {
    for link in ["x-apple.systempreferences:com.apple.Keyboard-Settings.extension", "x-apple.systempreferences:com.apple.preference.keyboard?Shortcuts"] {
        if let url = URL(string: link), NSWorkspace.shared.open(url) { return }
    }
}

/// What "Fix copies from the terminal" does.
let terminalFixFootnote = "Joins lines the terminal or Claude Code wrapped, drops Claude Code’s marks and margin, and turns box tables into Markdown. Code, lists and real line breaks stay. Undo in the pop-up, or ⌥↩ in History, gives back the copy as it was."

/// What "Keep an accuracy log" keeps, and where it stays.
let accuracyLogFootnote = "Keeps each ⌥C’s picture, the text read from its pixels and the app’s own text when Pluck can read it, so you can see how well Pluck reads. Two weeks and 200 MB at most, oldest first; apps in “Never save from” are skipped and removed. Turning it off deletes it. Nothing leaves this Mac."

/// "Keep copies for": 0 = forever.
let keepDayChoices: [(title: String, value: Int)] = [("Forever", 0), ("7 days", 7), ("30 days", 30), ("90 days", 90)]
/// "Space for images", in MB.
let imageBudgetChoices: [(title: String, value: Int)] = [("50 MB", 50), ("100 MB", 100), ("200 MB", 200), ("500 MB", 500)]

/// The menu's choices, plus the current value when it isn't one of them (set by an older build),
/// so the chip never shows a blank.
func choices(_ base: [(title: String, value: Int)], including value: Int, unit: (Int) -> String) -> [(title: String, value: Int)] {
    base.contains { $0.value == value } ? base : base + [(unit(value), value)]
}

/// Names for "Never save from" chips: the installed app's name, or a known name for the default
/// password managers, or the bundle id.
func ignoredAppName(_ bundleID: String, installed: (String) -> String? = ClipStore.installedAppName) -> String {
    if let name = installed(bundleID) { return name }
    let known = ["com.apple.Passwords": "Passwords", "com.apple.keychainaccess": "Keychain Access",
                 "com.1password.1password": "1Password", "com.agilebits.onepassword7": "1Password 7",
                 "com.bitwarden.desktop": "Bitwarden"]
    return known[bundleID] ?? bundleID
}

/// "Pluck 0.1" from the bundle.
func pluckVersion(_ bundle: Bundle = .main) -> String {
    (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
}

import AppKit
import Carbon

// Global shortcuts: which actions have one, how they are stored, how they are registered with
// the system, and whether a new combination clashes with macOS, well-known app shortcuts or
// another Pluck action. The future shortcut recorder binds to `ShortcutSettings` and
// `ShortcutClashChecker`; `HotKeyCenter` keeps the registered hot keys in step.

/// A key plus Carbon modifier flags (cmdKey, optionKey, controlKey, shiftKey).
struct KeyCombo: Hashable {
    static let modifierMask = UInt32(cmdKey | optionKey | controlKey | shiftKey)

    let keyCode: UInt32
    let modifiers: UInt32

    init(keyCode: Int, modifiers: Int) {
        self.keyCode = UInt32(keyCode)
        self.modifiers = UInt32(modifiers) & Self.modifierMask
    }

    var hasCommand: Bool { modifiers & UInt32(cmdKey) != 0 }
    var hasOption: Bool { modifiers & UInt32(optionKey) != 0 }
    var hasControl: Bool { modifiers & UInt32(controlKey) != 0 }
    var hasShift: Bool { modifiers & UInt32(shiftKey) != 0 }

    /// For example "⌃⌥⌘V", in the order macOS menus use.
    var display: String {
        (hasControl ? "⌃" : "") + (hasOption ? "⌥" : "") + (hasShift ? "⇧" : "") + (hasCommand ? "⌘" : "")
            + (KeyNames.display[Int(keyCode)] ?? "Key \(keyCode)")
    }

    /// The menu item key equivalent; empty when the key has no menu form.
    var menuKeyEquivalent: String { KeyNames.menu[Int(keyCode)] ?? "" }

    var menuModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if hasCommand { flags.insert(.command) }
        if hasOption { flags.insert(.option) }
        if hasControl { flags.insert(.control) }
        if hasShift { flags.insert(.shift) }
        return flags
    }

    var isFunctionKey: Bool { KeyNames.functionKeys.contains(Int(keyCode)) }
}

enum ShortcutAction: String, CaseIterable {
    // New actions go at the end: `hotKeyID` is the position.
    case copyText, captureTable, copyTableMarkdown, copyTerminal, captureImageArea, captureWindow,
         captureFullScreen, openHistory, quickLook

    var title: String {
        switch self {
        case .copyText: return "Copy Text or Table"
        case .captureTable: return "Capture Table"
        case .copyTableMarkdown: return "Copy Table as Markdown"
        case .copyTerminal: return "Copy Terminal Area Exactly"
        case .captureImageArea: return "Capture Image"
        case .captureWindow: return "Capture Window"
        case .captureFullScreen: return "Capture Full Screen"
        case .openHistory: return "Clipboard History"
        case .quickLook: return "Quick Look Last Copy"
        }
    }

    var defaultCombo: KeyCombo? {
        switch self {
        case .copyText: return KeyCombo(keyCode: kVK_ANSI_C, modifiers: optionKey)
        case .openHistory: return KeyCombo(keyCode: kVK_ANSI_V, modifiers: controlKey | optionKey | cmdKey)
        // History's ⌃⌥⌘ with C. ⌥⇧C would type Ç in text fields (the checker warns about it).
        case .quickLook: return KeyCombo(keyCode: kVK_ANSI_C, modifiers: controlKey | optionKey | cmdKey)
        // The Mac's own screenshot keys. Window has none: on a Mac it's ⇧⌘4, then Space, and so in Pluck.
        case .captureImageArea: return KeyCombo(keyCode: kVK_ANSI_4, modifiers: cmdKey | shiftKey)
        case .captureFullScreen: return KeyCombo(keyCode: kVK_ANSI_3, modifiers: cmdKey | shiftKey)
        default: return nil
        }
    }

    /// The id inside the 'PLCK' hot key signature. Stable: never renumber.
    var hotKeyID: UInt32 { UInt32(Self.allCases.firstIndex(of: self)! + 1) }

    init?(hotKeyID: UInt32) {
        guard hotKeyID >= 1, Int(hotKeyID) <= Self.allCases.count else { return nil }
        self = Self.allCases[Int(hotKeyID) - 1]
    }
}

extension Notification.Name {
    static let pluckShortcutsChanged = Notification.Name("PluckShortcutsChanged")
}

/// Shortcut choices in UserDefaults under "shortcut.<action>". A missing key means "use the
/// default"; an empty dictionary means the user removed the shortcut, so a removed ⌥C stays removed.
final class ShortcutSettings {
    static let standard = ShortcutSettings()
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func key(for action: ShortcutAction) -> String { "shortcut." + action.rawValue }

    func combo(for action: ShortcutAction) -> KeyCombo? {
        guard let stored = defaults.dictionary(forKey: Self.key(for: action)) else {
            // A default added in a newer build (⌃⌥⌘C) stays unset while the user has it on another action.
            guard let combo = action.defaultCombo else { return nil }
            let taken = ShortcutAction.allCases.contains { $0 != action && storedCombo(for: $0) == combo }
            return taken ? nil : combo
        }
        return Self.combo(from: stored)
    }

    /// The combination the user chose for `action`, if they chose one (not a default, not removed).
    private func storedCombo(for action: ShortcutAction) -> KeyCombo? {
        defaults.dictionary(forKey: Self.key(for: action)).flatMap(Self.combo(from:))
    }

    private static func combo(from stored: [String: Any]) -> KeyCombo? {
        guard let key = (stored["keyCode"] as? NSNumber)?.intValue,
              let modifiers = (stored["modifiers"] as? NSNumber)?.intValue else { return nil }
        return KeyCombo(keyCode: key, modifiers: modifiers)
    }

    /// Sets or (with nil) removes the shortcut. Callers check `ShortcutClashChecker` first.
    func setCombo(_ combo: KeyCombo?, for action: ShortcutAction) {
        let value: [String: Int] = combo.map { ["keyCode": Int($0.keyCode), "modifiers": Int($0.modifiers)] } ?? [:]
        defaults.set(value, forKey: Self.key(for: action))
        NotificationCenter.default.post(name: .pluckShortcutsChanged, object: self)
    }

    func resetToDefault(_ action: ShortcutAction) {
        defaults.removeObject(forKey: Self.key(for: action))
        NotificationCenter.default.post(name: .pluckShortcutsChanged, object: self)
    }

    /// Every action's default shortcut (⌥C, ⌃⌥⌘V, ⌃⌥⌘C, ⇧⌘4 and ⇧⌘3).
    static var defaultCombos: [ShortcutAction: KeyCombo] {
        var result = [ShortcutAction: KeyCombo]()
        for action in ShortcutAction.allCases { result[action] = action.defaultCombo }
        return result
    }

    /// Every action that currently has a shortcut.
    var all: [ShortcutAction: KeyCombo] {
        var result = [ShortcutAction: KeyCombo]()
        for action in ShortcutAction.allCases { result[action] = combo(for: action) }
        return result
    }
}

enum ShortcutClash: Equatable {
    /// Don't allow it: macOS, every app, or another Pluck action already uses it.
    case refuse(String)
    /// Allowed, but the user should know what it takes over.
    case warn(String)

    var message: String {
        switch self { case .refuse(let text), .warn(let text): return text }
    }
}

struct ShortcutClashChecker {
    /// Enabled macOS shortcuts (System Settings → Keyboard → Keyboard Shortcuts). Injectable for tests.
    var systemShortcuts: () -> Set<KeyCombo> = ShortcutClashChecker.enabledSystemShortcuts

    /// Checks a new combination for `action`. `current` is every action's shortcut now.
    /// Note that RegisterEventHotKey says nothing useful here: it returns noErr even when
    /// another app has registered the same combination, so clashes must be found up front.
    func check(_ combo: KeyCombo, for action: ShortcutAction,
               current: [ShortcutAction: KeyCombo] = ShortcutSettings.standard.all) -> ShortcutClash? {
        if !combo.hasCommand, !combo.hasControl, !combo.hasOption, !combo.isFunctionKey {
            return .refuse("Add ⌘, ⌥ or ⌃: without them this key just types.")
        }
        if let other = current.first(where: { $0.key != action && $0.value == combo })?.key {
            return .refuse("Pluck already uses \(combo.display) for \(other.title).")
        }
        if Self.screenshotCombos.contains(combo) {
            // Pluck may take the Mac's screenshot keys, but while macOS's own are on it keeps them.
            return systemShortcuts().contains(combo) ? .warn(Self.screenshotNote(combo)) : nil
        }
        if systemShortcuts().contains(combo) {
            return .refuse("macOS uses \(combo.display). Choose another, or turn it off in System Settings → Keyboard → Keyboard Shortcuts.")
        }
        if let known = Self.wellKnown[combo] { return known }
        if combo.hasOption, !combo.hasCommand, !combo.hasControl, !combo.isFunctionKey {
            return .warn("\(combo.display) types a special character in text fields, so you won't be able to type it while Pluck uses it.")
        }
        return nil
    }

    /// macOS's screenshot shortcuts (symbolic hot keys 28–31: ⇧⌘3, ⌃⇧⌘3, ⇧⌘4, ⌃⇧⌘4), under System
    /// Settings → Keyboard → Keyboard Shortcuts → Screenshots. While one is on, macOS most likely
    /// takes the keys before any app (screenshot apps tell people to turn these off); not yet checked
    /// by pressing the keys, so it could also be that both fire. Either way Pluck says so.
    static let screenshotCombos: Set<KeyCombo> = [
        KeyCombo(keyCode: kVK_ANSI_3, modifiers: cmdKey | shiftKey), KeyCombo(keyCode: kVK_ANSI_3, modifiers: cmdKey | shiftKey | controlKey),
        KeyCombo(keyCode: kVK_ANSI_4, modifiers: cmdKey | shiftKey), KeyCombo(keyCode: kVK_ANSI_4, modifiers: cmdKey | shiftKey | controlKey)
    ]

    /// What the Shortcuts tab says under a key macOS's screenshots still hold.
    static func screenshotNote(_ combo: KeyCombo) -> String {
        "macOS uses \(combo.display) for its own screenshots. Turn those off in System Settings → Keyboard → Keyboard Shortcuts → Screenshots so Pluck gets them."
    }

    /// Pluck's keys that an enabled macOS screenshot shortcut takes first.
    func screenshotClashes(_ current: [ShortcutAction: KeyCombo]) -> [ShortcutAction: KeyCombo] {
        let candidates = current.filter { Self.screenshotCombos.contains($0.value) }
        guard !candidates.isEmpty else { return [:] }
        let enabled = systemShortcuts()
        return candidates.filter { enabled.contains($0.value) }
    }

    static func enabledSystemShortcuts() -> Set<KeyCombo> {
        var array: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&array) == noErr,
              let entries = array?.takeRetainedValue() as? [[String: Any]] else { return [] }
        var result = Set<KeyCombo>()
        for entry in entries {
            guard (entry["kHISymbolicHotKeyEnabled"] as? NSNumber)?.boolValue == true,
                  let code = (entry["kHISymbolicHotKeyCode"] as? NSNumber)?.intValue, code < 0xFFFF,
                  let modifiers = (entry["kHISymbolicHotKeyModifiers"] as? NSNumber)?.intValue else { continue }
            result.insert(KeyCombo(keyCode: code, modifiers: modifiers))
        }
        return result
    }

    /// Shortcuts that macOS or nearly every app gives a meaning (refuse), or that common apps use (warn).
    static let wellKnown: [KeyCombo: ShortcutClash] = {
        let cmd = cmdKey, shift = shiftKey, option = optionKey, control = controlKey
        var table = [KeyCombo: ShortcutClash]()
        func refuse(_ key: Int, _ modifiers: Int, _ text: String) {
            let combo = KeyCombo(keyCode: key, modifiers: modifiers)
            table[combo] = .refuse("\(combo.display) is \(text). Choose another.")
        }
        func warn(_ key: Int, _ modifiers: Int, _ text: String) {
            let combo = KeyCombo(keyCode: key, modifiers: modifiers)
            table[combo] = .warn("\(combo.display): \(text). Pluck will take it over in every app.")
        }
        refuse(kVK_ANSI_C, cmd, "Copy in every app")
        refuse(kVK_ANSI_V, cmd, "Paste in every app")
        refuse(kVK_ANSI_X, cmd, "Cut in every app")
        refuse(kVK_ANSI_A, cmd, "Select All in every app")
        refuse(kVK_ANSI_Z, cmd, "Undo in every app")
        refuse(kVK_ANSI_Z, cmd | shift, "Redo in every app")
        refuse(kVK_ANSI_Q, cmd, "Quit in every app")
        refuse(kVK_ANSI_W, cmd, "Close Window in every app")
        refuse(kVK_ANSI_Comma, cmd, "Settings in every app")
        refuse(kVK_ANSI_S, cmd, "Save in every app")
        refuse(kVK_ANSI_N, cmd, "New in every app")
        refuse(kVK_ANSI_O, cmd, "Open in every app")
        refuse(kVK_ANSI_P, cmd, "Print in every app")
        refuse(kVK_ANSI_F, cmd, "Find in every app")
        refuse(kVK_ANSI_T, cmd, "New Tab in most apps")
        refuse(kVK_ANSI_H, cmd, "Hide in every app")
        refuse(kVK_ANSI_M, cmd, "Minimize in every app")
        refuse(kVK_Tab, cmd, "the app switcher")
        refuse(kVK_Space, cmd, "Spotlight")
        refuse(kVK_ANSI_Grave, cmd, "Cycle Windows in every app")
        refuse(kVK_Escape, cmd | option, "Force Quit")
        refuse(kVK_ANSI_Q, cmd | control, "Lock Screen")
        refuse(kVK_ANSI_F, cmd | control, "Full Screen in most apps")
        // ⇧⌘3 / ⇧⌘4 (and their ⌃ clipboard forms) are allowed: see `screenshotCombos`.
        refuse(kVK_ANSI_5, cmd | shift, "the macOS Screenshot app")
        refuse(kVK_ANSI_6, cmd | shift, "the macOS Touch Bar screenshot")
        warn(kVK_ANSI_V, cmd | shift, "Paste and Match Style in Notes, Mail, Pages and TextEdit; plain paste in Chrome and Slack")
        warn(kVK_ANSI_C, option, "types ç; Meta-C (capitalize word) in terminals")
        warn(kVK_ANSI_V, cmd | option, "Move Item Here in Finder (after ⌘C); Paste Style in Pages and Keynote")
        warn(kVK_ANSI_C, cmd | option, "Copy as Pathname in Finder; Copy Style in Pages and Keynote")
        warn(kVK_ANSI_C, cmd | shift, "Inspect Element in Chrome; Colors in many editors")
        warn(kVK_ANSI_T, cmd | shift, "Reopen Closed Tab in browsers")
        warn(kVK_ANSI_N, cmd | shift, "New Folder in Finder; new private window in browsers")
        warn(kVK_ANSI_A, cmd | shift, "Applications folder in Finder")
        return table
    }()
}

/// Registers hot keys with the system. A protocol so tests can check re-registration without
/// taking real global shortcuts away from the user's running copy of Pluck.
protocol HotKeyRegistrar: AnyObject {
    /// Returns a token, or nil if the system refused. Success does not prove the combination is free.
    func register(_ combo: KeyCombo, id: UInt32) -> AnyObject?
    func unregister(_ token: AnyObject)
}

/// Keeps the registered hot keys equal to the chosen shortcuts, re-registering only what changed.
final class HotKeyCenter {
    private let registrar: HotKeyRegistrar
    private var registered: [ShortcutAction: (combo: KeyCombo, token: AnyObject)] = [:]

    init(registrar: HotKeyRegistrar) {
        self.registrar = registrar
    }

    var registeredCombos: [ShortcutAction: KeyCombo] { registered.mapValues(\.combo) }

    /// Unregisters changed or removed shortcuts, then registers new ones. Returns the actions the
    /// system refused (usually because Pluck itself already registered that combination).
    @discardableResult
    func apply(_ wanted: [ShortcutAction: KeyCombo]) -> [ShortcutAction] {
        for (action, entry) in registered where wanted[action] != entry.combo {
            registrar.unregister(entry.token)
            registered[action] = nil
        }
        var failed = [ShortcutAction]()
        for action in ShortcutAction.allCases {
            guard let combo = wanted[action], registered[action] == nil else { continue }
            if let token = registrar.register(combo, id: action.hotKeyID) {
                registered[action] = (combo, token)
            } else {
                failed.append(action)
            }
        }
        return failed
    }

    func unregisterAll() { apply([:]) }
}

private let hotKeySignature: OSType = 0x504C434B // 'PLCK'

/// The real registrar: Carbon RegisterEventHotKey plus one application event handler.
final class CarbonHotKeyRegistrar: HotKeyRegistrar {
    private final class Token { let ref: EventHotKeyRef; init(_ ref: EventHotKeyRef) { self.ref = ref } }
    private var handler: EventHandlerRef?
    private let onPress: (ShortcutAction) -> Void

    /// `onPress` runs on the main queue.
    init(onPress: @escaping (ShortcutAction) -> Void) {
        self.onPress = onPress
    }

    deinit {
        if let handler { RemoveEventHandler(handler) }
    }

    private func installHandler() -> Bool {
        if handler != nil { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
            guard result == noErr, identifier.signature == hotKeySignature,
                  let action = ShortcutAction(hotKeyID: identifier.id) else { return OSStatus(eventNotHandledErr) }
            let registrar = Unmanaged<CarbonHotKeyRegistrar>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { registrar.onPress(action) }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        if status != noErr { NSLog("Pluck could not install its shortcut handler (error %d)", status) }
        return status == noErr
    }

    func register(_ combo: KeyCombo, id: UInt32) -> AnyObject? {
        guard installHandler() else { return nil }
        var reference: EventHotKeyRef?
        // noErr here does not mean the combination is free: when another app has registered the same
        // keys, Carbon still returns noErr and the other app keeps receiving them. Clashes are found
        // with ShortcutClashChecker before a shortcut is saved, not from this result.
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, EventHotKeyID(signature: hotKeySignature, id: id),
                                         GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else {
            NSLog("Pluck could not register %@ (error %d)", combo.display, status)
            return nil
        }
        return Token(reference)
    }

    func unregister(_ token: AnyObject) {
        guard let token = token as? Token else { return }
        UnregisterEventHotKey(token.ref)
    }
}

/// Key names for display and for menu key equivalents, by Carbon virtual key code.
enum KeyNames {
    static let functionKeys: Set<Int> = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                                         kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]

    static let display: [Int: String] = {
        var names = [Int: String]()
        for (code, character) in characters { names[code] = character.uppercased() }
        let special: [Int: String] = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Escape: "⎋",
                                      kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_LeftArrow: "←", kVK_RightArrow: "→",
                                      kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘",
                                      kVK_PageUp: "⇞", kVK_PageDown: "⇟"]
        names.merge(special) { $1 }
        for (index, code) in functionKeyOrder.enumerated() { names[code] = "F\(index + 1)" }
        return names
    }()

    static let menu: [Int: String] = {
        var keys = characters
        let special: [Int: Int] = [kVK_Return: 0x0D, kVK_Tab: 0x09, kVK_Escape: 0x1B, kVK_Delete: 0x08,
                                   kVK_ForwardDelete: NSDeleteFunctionKey, kVK_LeftArrow: NSLeftArrowFunctionKey,
                                   kVK_RightArrow: NSRightArrowFunctionKey, kVK_UpArrow: NSUpArrowFunctionKey,
                                   kVK_DownArrow: NSDownArrowFunctionKey, kVK_Home: NSHomeFunctionKey, kVK_End: NSEndFunctionKey,
                                   kVK_PageUp: NSPageUpFunctionKey, kVK_PageDown: NSPageDownFunctionKey]
        for (code, scalar) in special { keys[code] = String(UnicodeScalar(UInt32(scalar)).map(Character.init) ?? " ") }
        keys[kVK_Space] = " "
        for (index, code) in functionKeyOrder.enumerated() {
            keys[code] = String(UnicodeScalar(UInt32(NSF1FunctionKey + index)).map(Character.init) ?? " ")
        }
        return keys
    }()

    private static let functionKeyOrder = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                                           kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]

    /// ANSI (US layout) positions. Shortcuts are stored by key position, as Carbon registers them.
    private static let characters: [Int: String] = [
        kVK_ANSI_A: "a", kVK_ANSI_B: "b", kVK_ANSI_C: "c", kVK_ANSI_D: "d", kVK_ANSI_E: "e", kVK_ANSI_F: "f",
        kVK_ANSI_G: "g", kVK_ANSI_H: "h", kVK_ANSI_I: "i", kVK_ANSI_J: "j", kVK_ANSI_K: "k", kVK_ANSI_L: "l",
        kVK_ANSI_M: "m", kVK_ANSI_N: "n", kVK_ANSI_O: "o", kVK_ANSI_P: "p", kVK_ANSI_Q: "q", kVK_ANSI_R: "r",
        kVK_ANSI_S: "s", kVK_ANSI_T: "t", kVK_ANSI_U: "u", kVK_ANSI_V: "v", kVK_ANSI_W: "w", kVK_ANSI_X: "x",
        kVK_ANSI_Y: "y", kVK_ANSI_Z: "z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
        kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
        kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".",
        kVK_ANSI_Slash: "/", kVK_ANSI_Backslash: "\\", kVK_ANSI_Grave: "`"
    ]
}

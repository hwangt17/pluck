import AppKit
import Carbon

// Shortcut defaults, persistence, re-registration and the clash checker. Uses its own
// UserDefaults suite and a fake registrar: no real global hot key is registered, and the
// live macOS shortcut list is replaced by a fixed one.

private var failures = 0
private func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() {
        failures += 1
        print("  FAIL (line \(line)): \(message)")
    }
}

private func test(_ name: String, _ body: (ShortcutSettings) throws -> Void) rethrows {
    print("- " + name)
    let suite = "ShortcutsTests-" + UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
    try body(ShortcutSettings(defaults: UserDefaults(suiteName: suite)!))
}

private final class FakeRegistrar: HotKeyRegistrar {
    final class Token { let combo: KeyCombo; init(_ combo: KeyCombo) { self.combo = combo } }
    var live = [KeyCombo]()
    var log = [String]()
    var refuse: Set<KeyCombo> = []
    func register(_ combo: KeyCombo, id: UInt32) -> AnyObject? {
        log.append("+\(combo.display)#\(id)")
        guard !refuse.contains(combo) else { return nil }
        live.append(combo)
        return Token(combo)
    }
    func unregister(_ token: AnyObject) {
        let combo = (token as! Token).combo
        log.append("-\(combo.display)")
        live.removeAll { $0 == combo }
    }
}

private let optionC = KeyCombo(keyCode: kVK_ANSI_C, modifiers: optionKey)
private let historyKeys = KeyCombo(keyCode: kVK_ANSI_V, modifiers: controlKey | optionKey | cmdKey)

@main enum ShortcutsTests {
    static func main() throws {
        try test("defaults: ⌥C copies text, ⌃⌥⌘V opens history, nothing else") { settings in
            check(settings.combo(for: .copyText) == optionC, "copyText")
            check(settings.combo(for: .openHistory) == historyKeys, "openHistory")
            check(historyKeys.display == "⌃⌥⌘V" && optionC.display == "⌥C", "display \(historyKeys.display) \(optionC.display)")
            for action in ShortcutAction.allCases where action != .copyText && action != .openHistory {
                check(settings.combo(for: action) == nil, "\(action) has no default")
            }
            check(settings.all.count == 2, "two shortcuts by default")
            let removed = [KeyCombo(keyCode: kVK_ANSI_3, modifiers: cmdKey | shiftKey), KeyCombo(keyCode: kVK_ANSI_4, modifiers: cmdKey | shiftKey),
                           KeyCombo(keyCode: kVK_ANSI_V, modifiers: cmdKey | shiftKey)]
            check(Set(settings.all.values).isDisjoint(with: removed), "⌘⇧3, ⌘⇧4 and ⌘⇧V are no longer global")
        }

        try test("a changed or removed shortcut persists; reset restores the default") { settings in
            let f5 = KeyCombo(keyCode: kVK_F5, modifiers: 0)
            settings.setCombo(f5, for: .captureFullScreen)
            settings.setCombo(nil, for: .copyText)
            let reread = ShortcutSettings(defaults: settings.defaults)
            check(reread.combo(for: .captureFullScreen) == f5, "new shortcut kept")
            check(reread.combo(for: .copyText) == nil, "removed ⌥C stays removed (not back to default)")
            reread.resetToDefault(.copyText)
            check(reread.combo(for: .copyText) == optionC, "reset brings ⌥C back")
        }

        try test("setting a shortcut posts a change notification") { settings in
            var posted = 0
            let token = NotificationCenter.default.addObserver(forName: .pluckShortcutsChanged, object: settings, queue: nil) { _ in posted += 1 }
            defer { NotificationCenter.default.removeObserver(token) }
            settings.setCombo(nil, for: .openHistory)
            settings.resetToDefault(.openHistory)
            check(posted == 2, "posted \(posted)")
        }

        try test("hot keys re-register live: only changed ones, old one unregistered first") { settings in
            let fake = FakeRegistrar()
            let center = HotKeyCenter(registrar: fake)
            check(center.apply(settings.all).isEmpty, "defaults registered")
            check(Set(fake.live) == [optionC, historyKeys], "live: \(fake.live.map(\.display))")
            fake.log.removeAll()
            let newKeys = KeyCombo(keyCode: kVK_ANSI_H, modifiers: controlKey | optionKey | cmdKey)
            settings.setCombo(newKeys, for: .openHistory)
            center.apply(settings.all)
            check(fake.log == ["-⌃⌥⌘V", "+⌃⌥⌘H#\(ShortcutAction.openHistory.hotKeyID)"], "log: \(fake.log)")
            check(Set(fake.live) == [optionC, newKeys], "live after change: \(fake.live.map(\.display))")
            settings.setCombo(nil, for: .copyText)
            center.apply(settings.all)
            check(fake.live == [newKeys], "⌥C unregistered")
            center.unregisterAll()
            check(fake.live.isEmpty && center.registeredCombos.isEmpty, "all unregistered")
        }

        try test("a refused registration is reported and retried on the next apply") { settings in
            let fake = FakeRegistrar()
            fake.refuse = [optionC]
            let center = HotKeyCenter(registrar: fake)
            check(center.apply(settings.all) == [.copyText], "copyText reported")
            fake.refuse = []
            check(center.apply(settings.all).isEmpty && fake.live.contains(optionC), "registered on retry")
        }

        try test("hot key ids round-trip and are stable") { _ in
            for action in ShortcutAction.allCases {
                check(ShortcutAction(hotKeyID: action.hotKeyID) == action, "\(action)")
            }
            check(ShortcutAction.copyText.hotKeyID == 1, "copyText is 1")
            check(ShortcutAction(hotKeyID: 0) == nil && ShortcutAction(hotKeyID: 99) == nil, "unknown ids")
        }

        try test("menu key equivalents") { _ in
            check(optionC.menuKeyEquivalent == "c" && optionC.menuModifiers == .option, "⌥C")
            check(historyKeys.menuKeyEquivalent == "v" && historyKeys.menuModifiers == [.control, .option, .command], "⌃⌥⌘V")
            let f5 = KeyCombo(keyCode: kVK_F5, modifiers: 0)
            check(f5.display == "F5" && f5.menuKeyEquivalent.unicodeScalars.first?.value == UInt32(NSF5FunctionKey), "F5")
        }

        try test("clash checker: system, well-known, duplicates") { settings in
            let spotlightLike = KeyCombo(keyCode: kVK_ANSI_J, modifiers: cmdKey | optionKey)
            let checker = ShortcutClashChecker(systemShortcuts: { [spotlightLike] })
            let current = settings.all
            func result(_ key: Int, _ modifiers: Int, for action: ShortcutAction = .captureWindow) -> ShortcutClash? {
                checker.check(KeyCombo(keyCode: key, modifiers: modifiers), for: action, current: current)
            }
            // Defaults may warn but are never refused.
            if case .refuse(let text)? = checker.check(optionC, for: .copyText, current: current) { check(false, "⌥C refused: \(text)") }
            if case .refuse(let text)? = checker.check(historyKeys, for: .openHistory, current: current) { check(false, "⌃⌥⌘V refused: \(text)") }
            guard case .warn(let text)? = checker.check(optionC, for: .copyText, current: current) else { check(false, "⌥C should warn"); return }
            check(text.contains("ç") && text.contains("Meta-C"), "⌥C warning text: \(text)")
            check(checker.check(historyKeys, for: .openHistory, current: current) == nil, "⌃⌥⌘V is clean")

            guard case .warn(let paste)? = result(kVK_ANSI_V, cmdKey | shiftKey) else { check(false, "⌘⇧V should warn"); return }
            check(paste.contains("Paste and Match Style in Notes, Mail, Pages and TextEdit; plain paste in Chrome and Slack"), "⌘⇧V text: \(paste)")
            for (key, modifiers) in [(kVK_ANSI_C, cmdKey), (kVK_ANSI_V, cmdKey), (kVK_ANSI_X, cmdKey), (kVK_ANSI_A, cmdKey),
                                     (kVK_ANSI_Z, cmdKey), (kVK_ANSI_Q, cmdKey), (kVK_ANSI_W, cmdKey), (kVK_ANSI_Comma, cmdKey),
                                     (kVK_ANSI_3, cmdKey | shiftKey), (kVK_ANSI_4, cmdKey | shiftKey), (kVK_ANSI_5, cmdKey | shiftKey)] {
                guard case .refuse? = result(key, modifiers) else {
                    check(false, "\(KeyCombo(keyCode: key, modifiers: modifiers).display) should be refused"); continue
                }
            }
            guard case .refuse(let system)? = result(kVK_ANSI_J, cmdKey | optionKey) else { check(false, "system shortcut refused"); return }
            check(system.contains("macOS uses"), "system text: \(system)")
            guard case .refuse(let duplicate)? = result(kVK_ANSI_C, optionKey, for: .captureWindow) else { check(false, "duplicate refused"); return }
            check(duplicate.contains("Copy Text or Table"), "duplicate names the other action: \(duplicate)")
            guard case .refuse? = result(kVK_ANSI_K, 0) else { check(false, "bare letter refused"); return }
            guard case .refuse? = result(kVK_ANSI_K, shiftKey) else { check(false, "⇧K refused"); return }
            check(result(kVK_F6, 0) == nil, "bare F6 allowed")
            guard case .warn? = result(kVK_ANSI_K, optionKey) else { check(false, "⌥K warns (types ˚)"); return }
            check(result(kVK_ANSI_K, controlKey | optionKey | cmdKey) == nil, "⌃⌥⌘K clean")
        }

        try test("the live macOS shortcut list can be read") { _ in
            // Only checks that reading works; what it contains depends on this Mac's settings.
            _ = ShortcutClashChecker.enabledSystemShortcuts()
        }

        if failures > 0 {
            print("ShortcutsTests: \(failures) failure(s)")
            exit(1)
        }
        print("ShortcutsTests: all passed")
    }
}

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
private let shiftCmd4 = KeyCombo(keyCode: kVK_ANSI_4, modifiers: cmdKey | shiftKey)
private let shiftCmd3 = KeyCombo(keyCode: kVK_ANSI_3, modifiers: cmdKey | shiftKey)

@main enum ShortcutsTests {
    static func main() throws {
        try test("defaults: ⌥C copies text, ⌃⌥⌘V opens history, the Mac's ⇧⌘4 and ⇧⌘3 capture") { settings in
            check(settings.combo(for: .copyText) == optionC, "copyText")
            check(settings.combo(for: .openHistory) == historyKeys, "openHistory")
            check(historyKeys.display == "⌃⌥⌘V" && optionC.display == "⌥C", "display \(historyKeys.display) \(optionC.display)")
            check(settings.combo(for: .captureImageArea) == shiftCmd4 && shiftCmd4.display == "⇧⌘4", "area is ⇧⌘4")
            check(settings.combo(for: .captureFullScreen) == shiftCmd3 && shiftCmd3.display == "⇧⌘3", "full screen is ⇧⌘3")
            check(settings.combo(for: .captureWindow) == nil, "window has no key of its own: ⇧⌘4, then Space")
            check(settings.combo(for: .quickLook)?.display == "⌃⌥⌘C", "Quick Look is ⌃⌥⌘C")
            for action in ShortcutAction.allCases where ![.copyText, .openHistory, .quickLook, .captureImageArea, .captureFullScreen].contains(action) {
                check(settings.combo(for: action) == nil, "\(action) has no default")
            }
            check(settings.all.count == 5, "five shortcuts by default")
            check(!settings.all.values.contains(KeyCombo(keyCode: kVK_ANSI_V, modifiers: cmdKey | shiftKey)), "⌘⇧V is not global")
        }

        try test("new defaults never replace a key the user set or removed") { settings in
            let f7 = KeyCombo(keyCode: kVK_F7, modifiers: 0)
            // As an older build stored them: area set by hand, full screen removed.
            settings.defaults.set(["keyCode": kVK_F7, "modifiers": 0], forKey: ShortcutSettings.key(for: .captureImageArea))
            settings.defaults.set([String: Int](), forKey: ShortcutSettings.key(for: .captureFullScreen))
            let reread = ShortcutSettings(defaults: settings.defaults)
            check(reread.combo(for: .captureImageArea) == f7, "the user's area key stays")
            check(reread.combo(for: .captureFullScreen) == nil, "a removed full-screen key stays removed")
            reread.resetToDefault(.captureFullScreen)
            check(reread.combo(for: .captureFullScreen) == shiftCmd3, "reset brings ⇧⌘3")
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
            let quickLookKeys = KeyCombo(keyCode: kVK_ANSI_C, modifiers: controlKey | optionKey | cmdKey)
            check(Set(fake.live) == [optionC, historyKeys, shiftCmd4, shiftCmd3, quickLookKeys], "live: \(fake.live.map(\.display))")
            fake.log.removeAll()
            let newKeys = KeyCombo(keyCode: kVK_ANSI_H, modifiers: controlKey | optionKey | cmdKey)
            settings.setCombo(newKeys, for: .openHistory)
            center.apply(settings.all)
            check(fake.log == ["-⌃⌥⌘V", "+⌃⌥⌘H#\(ShortcutAction.openHistory.hotKeyID)"], "log: \(fake.log)")
            check(Set(fake.live) == [optionC, newKeys, shiftCmd4, shiftCmd3, quickLookKeys], "live after change: \(fake.live.map(\.display))")
            settings.setCombo(nil, for: .copyText)
            center.apply(settings.all)
            check(Set(fake.live) == [newKeys, shiftCmd4, shiftCmd3, quickLookKeys], "⌥C unregistered")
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
                                     (kVK_ANSI_5, cmdKey | shiftKey)] {
                guard case .refuse? = result(key, modifiers) else {
                    check(false, "\(KeyCombo(keyCode: key, modifiers: modifiers).display) should be refused"); continue
                }
            }
            // The Mac's screenshot keys: Pluck may have them. Free while macOS's own are off; a note while on.
            var mine = current
            mine[.captureImageArea] = nil
            check(checker.check(shiftCmd4, for: .captureImageArea, current: mine) == nil, "⇧⌘4 is free with macOS's screenshots off")
            check(checker.check(shiftCmd3, for: .captureFullScreen, current: current) == nil, "⇧⌘3 is Pluck's default")
            let screenshotsOn = ShortcutClashChecker(systemShortcuts: { ShortcutClashChecker.screenshotCombos })
            guard case .warn(let note)? = screenshotsOn.check(shiftCmd4, for: .captureImageArea, current: current) else {
                check(false, "⇧⌘4 with macOS's screenshots on should warn"); return
            }
            check(note == "macOS uses ⇧⌘4 for its own screenshots. Turn those off in System Settings → Keyboard → Keyboard Shortcuts → Screenshots so Pluck gets them.", note)
            guard case .refuse(let taken)? = checker.check(shiftCmd4, for: .captureTable, current: current) else { check(false, "⇧⌘4 is the area's"); return }
            check(taken.contains("Capture Image"), taken)
            check(screenshotsOn.screenshotClashes(current) == [.captureImageArea: shiftCmd4, .captureFullScreen: shiftCmd3], "both defaults noted")
            check(checker.screenshotClashes(current).isEmpty, "no note while macOS's are off")
            let onlyArea = ShortcutClashChecker(systemShortcuts: { [shiftCmd4] })
            check(onlyArea.screenshotClashes(current) == [.captureImageArea: shiftCmd4], "only the keys macOS still holds")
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

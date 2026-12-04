import AppKit
import Carbon

// Settings and welcome-window decisions: the shortcut recorder, permission status and advice,
// asking macOS only once, and which onboarding step Continue / Back / Skip lead to. Uses a
// throwaway UserDefaults suite and injected permission checks, so nothing real is read or asked.

@main enum SettingsTests {
    static func main() {
        recorder()
        modifiers()
        menuChoices()
        permissionStatus()
        permissionCenter()
        onboardingFlow()
        onboardingState()
        settingsFits()
        print("Settings tests passed")
    }

    /// Every tab draws, and General (with the accuracy log on, so its Show button shows) fits in 830 pt
    /// with the window's title strip, as the window controller sizes it.
    static func settingsFits() {
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 600),
                                  styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: true)
            let strip = max(0, window.frame.height - window.contentLayoutRect.height)
            for tab in SettingsTab.allCases {
                let size = measuredSize(SettingsView(model: ScreenRenderer.settingsModel(tab)))
                precondition(size.width > 0 && size.height > 0, "\(tab) draws")
                if tab == .general {
                    print("General: \(Int(size.height + strip)) pt tall (title strip \(Int(strip)))")
                    precondition(size.height + strip <= 830, "General fits 830 pt: \(size.height + strip)")
                }
            }
        }
    }

    static let noSystem = ShortcutClashChecker(systemShortcuts: { [] })
    static let defaults = ShortcutSettings.defaultCombos
    static let cmd = cmdKey, opt = optionKey, ctl = controlKey, shift = shiftKey

    static func recorder() {
        precondition(defaults[.copyText]?.display == "⌥C" && defaults[.openHistory]?.display == "⌃⌥⌘V", "real defaults")
        precondition(defaults[.captureImageArea]?.display == "⇧⌘4" && defaults[.captureFullScreen]?.display == "⇧⌘3", "the Mac's screenshot keys")
        precondition(defaults.count == 4, "every other action starts unset")

        func decide(_ key: Int, _ mods: Int, _ action: ShortcutAction = .captureTable) -> RecorderOutcome {
            RecorderOutcome.decide(keyCode: key, modifiers: mods, for: action, current: defaults, checker: noSystem)
        }
        precondition(decide(kVK_Escape, 0) == .cancel, "Esc cancels")
        precondition(decide(kVK_Delete, 0) == .clear && decide(kVK_ForwardDelete, 0) == .clear, "⌫ removes the shortcut")
        precondition(decide(kVK_Escape, cmd) != .cancel && decide(kVK_Delete, cmd) != .clear, "with a modifier they're keys")

        let free = decide(kVK_ANSI_T, ctl | opt)
        precondition(free == .save(KeyCombo(keyCode: kVK_ANSI_T, modifiers: ctl | opt)), "a free combination saves: \(free)")
        guard case .refuse(let plain) = decide(kVK_ANSI_T, 0) else { preconditionFailure("a plain letter types") }
        precondition(plain.contains("⌘"), plain)
        guard case .refuse(let shiftOnly) = decide(kVK_ANSI_T, shift) else { preconditionFailure("⇧ alone still types") }
        precondition(!shiftOnly.isEmpty)
        guard case .refuse(let taken) = decide(kVK_ANSI_C, opt) else { preconditionFailure("⌥C belongs to Copy text") }
        precondition(taken.contains("Copy"), "names the action that has it: \(taken)")
        guard case .confirm = decide(kVK_ANSI_C, opt, .copyText) else {
            preconditionFailure("your own ⌥ key isn't 'taken', but still warns about special characters")
        }
        guard case .refuse(let screenshot) = decide(kVK_ANSI_4, cmd | shift) else { preconditionFailure("⇧⌘4 is Capture area's") }
        precondition(screenshot.contains("Capture Image"), screenshot)
        precondition(decide(kVK_ANSI_4, cmd | shift, .captureImageArea) == .save(KeyCombo(keyCode: kVK_ANSI_4, modifiers: cmd | shift)))
        let screenshotsOn = ShortcutClashChecker(systemShortcuts: { ShortcutClashChecker.screenshotCombos })
        guard case let .confirm(_, note) = RecorderOutcome.decide(keyCode: kVK_ANSI_4, modifiers: cmd | shift, for: .captureImageArea,
                                                                   current: defaults, checker: screenshotsOn) else {
            preconditionFailure("with macOS's screenshots on, ask")
        }
        precondition(SettingsView.splitLead(note).lead == "macOS uses ⇧⌘4 for its own screenshots.", note)
        precondition(SettingsView.splitLead(note).rest.hasPrefix("Turn those off in System Settings → Keyboard → Keyboard Shortcuts → Screenshots"))
        precondition(ShortcutAction.captureWindow.settingsSubtitle(keys: [.captureImageArea: "⇧⌘4"]) == "Or ⇧⌘4, then Space")
        precondition(ShortcutAction.captureWindow.settingsSubtitle(keys: [:]) == nil, "no area key, no hint")
        guard case let .confirm(combo, message) = decide(kVK_ANSI_V, cmd | shift, .openHistory) else {
            preconditionFailure("⇧⌘V clashes with apps' Paste and Match Style: ask")
        }
        precondition(combo.display == "⇧⌘V" && message.contains("Paste"), message)

        let system = ShortcutClashChecker(systemShortcuts: { [KeyCombo(keyCode: kVK_Space, modifiers: ctl)] })
        let spotlight = RecorderOutcome.decide(keyCode: kVK_Space, modifiers: ctl, for: .captureTable, current: defaults, checker: system)
        if case .refuse = spotlight {} else { preconditionFailure("an enabled macOS shortcut is refused: \(spotlight)") }
    }

    static func modifiers() {
        precondition(carbonModifiers([]) == 0)
        precondition(carbonModifiers([.command, .shift]) == cmd | shift)
        precondition(carbonModifiers([.control, .option, .command]) == ctl | opt | cmd)
        precondition(carbonModifiers([.capsLock, .function, .option]) == opt, "caps lock and fn are not modifiers here")
    }

    static func menuChoices() {
        precondition(choices(keepDayChoices, including: 30) { "\($0) days" }.count == 4)
        let odd = choices(imageBudgetChoices, including: 300) { "\($0) MB" }
        precondition(odd.count == 5 && odd.last?.title == "300 MB", "a value from an older build still shows")
        precondition(keepDayChoices.first?.value == 0 && keepDayChoices.first?.title == "Forever")
        precondition(ignoredAppName("com.bitwarden.desktop", installed: { _ in nil }) == "Bitwarden")
        precondition(ignoredAppName("com.example.thing", installed: { _ in nil }) == "com.example.thing")
        precondition(ignoredAppName("com.example.thing", installed: { _ in "Thing" }) == "Thing")
        precondition(SettingsTab.permissions.title == "Permissions" && SettingsTab.allCases.count == 5)
    }

    static func permissionStatus() {
        precondition(PermissionStatus.from(granted: true, seenGrantedBefore: false) == .allowed)
        precondition(PermissionStatus.from(granted: true, seenGrantedBefore: true) == .allowed)
        precondition(PermissionStatus.from(granted: false, seenGrantedBefore: false) == .notAllowed)
        precondition(PermissionStatus.from(granted: false, seenGrantedBefore: true) == .needsReset)
        precondition(PermissionStatus.allowed.pill == "✓ Allowed" && PermissionStatus.needsReset.pill == "Needs a reset")

        for permission in Permission.allCases { precondition(PermissionAdvice.make(permission, .allowed) == nil, "no card when allowed") }
        let screenOff = PermissionAdvice.make(.screenRecording, .notAllowed)!
        precondition(screenOff.buttons == [.openSettings, .relaunch])
        let screenReset = PermissionAdvice.make(.screenRecording, .needsReset)!
        precondition(screenReset.buttons.first == .openSettings && screenReset.buttons.contains(.showMe) && screenReset.buttons.contains(.relaunch))
        precondition(screenReset.lead.hasPrefix("If System Settings shows"), "worded so it's right even if the user switched it off")
        let axOff = PermissionAdvice.make(.accessibility, .notAllowed)!
        precondition(axOff.buttons == [.openSettings], "optional: no relaunch nag")
        precondition(PermissionAdvice.make(.accessibility, .needsReset)!.buttons.contains(.showMe))
        precondition(PermissionAdvice.resetSteps(.accessibility).count == 3 && PermissionAdvice.resetSteps(.accessibility)[0].contains("Accessibility"))
        precondition(Permission.screenRecording.settingsURL?.absoluteString.hasSuffix("Privacy_ScreenCapture") == true)
        precondition(Permission.accessibility.settingsURL?.absoluteString.hasSuffix("Privacy_Accessibility") == true)
        precondition(Permission.screenRecording.askedKey == "askedScreenRecording", "same key as before: people who were asked aren't asked again")
    }

    static func suite() -> UserDefaults {
        let name = "local.pluck.tests.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    static func permissionCenter() {
        let defaults = suite()
        var granted: Set<Permission> = []
        var asked: [Permission] = []
        var opened: [URL] = []
        let center = PermissionCenter(defaults: defaults, granted: { granted.contains($0) }, request: { asked.append($0) }, open: { opened.append($0) })

        precondition(center.status(.screenRecording) == .notAllowed)
        center.fix(.screenRecording)
        precondition(asked == [.screenRecording] && opened.isEmpty, "first time: macOS's own prompt only")
        center.fix(.screenRecording)
        precondition(asked == [.screenRecording, .screenRecording] && opened == [Permission.screenRecording.settingsURL!],
                     "after that: ask again (no second prompt, but it lists Pluck in Privacy) and open the Privacy pane")
        precondition(!center.askSystem(.screenRecording), "the automatic prompt happens once")

        granted.insert(.screenRecording)
        precondition(center.status(.screenRecording) == .allowed)
        granted.remove(.screenRecording)
        precondition(center.status(.screenRecording) == .needsReset, "seen allowed, now missing")
        precondition(center.status(.accessibility) == .notAllowed, "per permission")
    }

    static func onboardingFlow() {
        var flow = OnboardingFlow()
        precondition(flow.step == .asleep && !flow.canContinue(screenAccess: true), "step 1 wakes by click, not Continue")
        precondition(flow.next(screenAccess: false) == .hello, "the wake click moves on")
        flow.step = .hello
        precondition(flow.canContinue(screenAccess: false) && !flow.showsBack)
        precondition(flow.next(screenAccess: false) == .screen)

        flow.step = .screen
        precondition(!flow.canContinue(screenAccess: false), "Screen Recording is required")
        precondition(flow.next(screenAccess: false) == .screen, "Continue does nothing until it's allowed")
        precondition(flow.next(screenAccess: true) == .accessibility)
        precondition(flow.showsBack && flow.back() == .hello && flow.step.progress == 1)

        flow.step = .accessibility
        precondition(flow.canContinue(screenAccess: true), "Accessibility is optional")
        flow.accessibilityChoice = .notNow
        precondition(flow.next(screenAccess: true) == .practice && flow.step.progress == 2)

        flow.step = .practice
        precondition(!flow.canContinue(screenAccess: true), "Continue waits for the practice pluck")
        precondition(flow.skipped() == .done, "Skip goes to the end")
        flow.practiceLines = 2
        precondition(flow.canContinue(screenAccess: true) && flow.next(screenAccess: true) == .done)
        flow.step = .done
        precondition(flow.next(screenAccess: true) == nil, "Start plucking closes")
        precondition(flow.skipped() == .done && OnboardingFlow().skipped() == .asleep, "Skip only on the practice step")

        var repair = OnboardingFlow()
        repair.repairOnly = true
        repair.step = .screen
        precondition(!repair.showsBack && repair.back() == .screen, "the repair is one step")
        precondition(repair.next(screenAccess: false) == .screen && repair.next(screenAccess: true) == nil, "done once allowed")

        precondition(OnboardingFlow.offersRelaunch(openedSettings: true, screenAccess: false))
        precondition(!OnboardingFlow.offersRelaunch(openedSettings: false, screenAccess: false), "not before they went to System Settings")
        precondition(!OnboardingFlow.offersRelaunch(openedSettings: true, screenAccess: true))
        precondition(OnboardingStep.allCases.count == 6 && OnboardingStep.done.progress == nil)
    }

    static func onboardingState() {
        let state = OnboardingState(defaults: suite())
        precondition(state.showAtLaunch && !state.done && state.savedStep == .asleep, "first launch shows it")
        state.savedStep = .screen
        state.resumeAfterRelaunch = true
        state.done = true
        precondition(state.showAtLaunch && state.savedStep == .screen, "comes back after our own relaunch, at the same step")
        state.resumeAfterRelaunch = false
        precondition(!state.showAtLaunch, "done: not again")
        state.defaults.set(99, forKey: OnboardingState.Key.step)
        precondition(state.savedStep == .asleep, "a bad saved step starts over")
    }
}

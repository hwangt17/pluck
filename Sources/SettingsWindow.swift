import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// The Settings window (⌘, from any Pluck window, the panel, or the right-click menu). Reads and
/// writes the same settings objects the rest of Pluck uses, so changes apply at once.
final class SettingsWindowController: NSObject, NSWindowDelegate {
    // Set by AppDelegate.
    /// Pluck's own hot keys are switched off while the recorder listens, or ⌥C would start a capture.
    var suspendHotKeys: (Bool) -> Void = { _ in }
    /// Pause / Resume, through the same path as the menu (store polling, glyph).
    var togglePause: () -> Void = {}
    /// History changed here (cleared, trimmed): redraw the History window.
    var historyChanged: () -> Void = {}
    /// Menu bar icon changed here: redraw the status item.
    var menuBarIconChanged: () -> Void = {}
    var showError: (String) -> Void = { _ in }

    private let store: ClipStore
    private let history: HistorySettings
    private let general: GeneralSettings
    private let shortcuts: ShortcutSettings
    private let launchAtLogin: LaunchAtLogin
    private let permissions: PermissionCenter
    var checker = ShortcutClashChecker()

    private let model = SettingsViewModel()
    private var window: NSWindow?
    private var keyMonitor: Any?
    private var poll: Timer?
    private var observers: [NSObjectProtocol] = []

    init(store: ClipStore, history: HistorySettings, general: GeneralSettings, shortcuts: ShortcutSettings,
         launchAtLogin: LaunchAtLogin, permissions: PermissionCenter) {
        self.store = store
        self.history = history
        self.general = general
        self.shortcuts = shortcuts
        self.launchAtLogin = launchAtLogin
        self.permissions = permissions
        super.init()
        wire()
        observers.append(NotificationCenter.default.addObserver(forName: .pluckShortcutsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            guard self?.window?.isVisible == true else { return }
            self?.refresh()
        })
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0); NSWorkspace.shared.notificationCenter.removeObserver($0) }
    }

    var isVisible: Bool { window?.isVisible == true }

    func show(tab: SettingsTab? = nil) {
        if let tab { select(tab) }
        let window = self.window ?? makeWindow()
        refresh()
        model.windowOpen = true
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        updatePolling()
    }

    private func makeWindow() -> NSWindow {
        let controller = NSHostingController(rootView: SettingsView(model: model, scrolls: true))
        // The window takes the size of the tab's content, but Pluck sets it (`fitToContent`), a
        // turn after the content changes: SwiftUI resizing the window from inside a layout pass
        // loops until AppKit aborts (NSWindow _postWindowNeedsUpdateConstraints).
        controller.sizingOptions = []
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.title = "Pluck Settings"
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self
        self.window = window
        fitToContent(animate: false)
        window.center()
        sizing = model.objectWillChange.sink { [weak self] _ in
            // objectWillChange fires before the change lands: measure on the next turn.
            DispatchQueue.main.async { self?.fitToContent(animate: true) }
        }
        return window
    }

    private var sizing: AnyCancellable?

    /// Sizes the window to the current tab's content, keeping its top edge where it is.
    private func fitToContent(animate: Bool) {
        guard let window else { return }
        var size = measuredSize(SettingsView(model: model))
        guard size.width > 0, size.height > 0 else { return }
        // The content runs under the transparent title bar (full-size content view), which keeps
        // that strip as a safe area; a detached measurement has none, so add it back.
        size.height += max(0, window.frame.height - window.contentLayoutRect.height)
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame
        size.height = Self.cappedHeight(size.height, visibleHeight: visible?.height)
        let content = window.contentRect(forFrameRect: window.frame)
        guard abs(content.width - size.width) > 0.5 || abs(content.height - size.height) > 0.5 else { return }
        var frame = window.frameRect(forContentRect: NSRect(origin: content.origin, size: size))
        frame.origin.y = window.frame.maxY - frame.height
        if let visible {
            // Keep it on screen: up if the bottom went under the Dock, down if the top left the screen.
            frame.origin.y = max(frame.origin.y, visible.minY)
            frame.origin.y = min(frame.origin.y, visible.maxY - frame.height)
        }
        window.setFrame(frame, display: true, animate: animate && window.isVisible)
    }

    /// The window's content height for a tab `height` tall (title strip included): on a screen too
    /// small for it, 40 pt short of the screen's visible height, and the tab scrolls (General with the
    /// accuracy log on is taller than a 900 pt screen).
    static func cappedHeight(_ height: CGFloat, visibleHeight: CGFloat?) -> CGFloat {
        guard let visibleHeight else { return height }
        return min(height, visibleHeight - 40)
    }

    func windowDidResignKey(_ notification: Notification) { stopRecording() }

    func windowWillClose(_ notification: Notification) {
        stopRecording()
        model.pending = nil
        model.refusal = nil
        model.confirmingClear = false
        model.showingSteps = nil
        model.windowOpen = false
        updatePolling(closing: true)
    }

    // MARK: Model

    private func select(_ tab: SettingsTab) {
        stopRecording()
        model.refusal = nil
        model.pending = nil
        model.tab = tab
        refresh()
        updatePolling()
    }

    /// Reads every setting into the model.
    func refresh() {
        model.openAtLogin = launchAtLogin.isEnabled
        model.loginNeedsApproval = launchAtLogin.state == .needsApproval
        model.showPopup = general.showPluckedPopup
        model.playSound = general.playSound
        model.fixTerminalCopies = general.fixTerminalCopies
        model.exactTextSwitches = general.exactTextSwitches
        model.keepAccuracyLog = general.keepAccuracyLog
        model.menuBarIcon = general.menuBarIcon
        model.sound = general.sound
        model.imageSound = general.imageSound
        model.appearance = general.appearance
        model.keys = shortcuts.all.mapValues(\.display)
        model.screenshotClashes = checker.screenshotClashes(shortcuts.all).mapValues(ShortcutClashChecker.screenshotNote)
        model.saving = !history.historyPaused
        model.keepDays = history.keepDays
        model.imageBudgetMB = history.imageBudgetMB
        model.ignoredApps = history.ignoredBundleIDs.map { IgnoredApp(bundleID: $0, name: ignoredAppName($0)) }
        model.skipUniversalClipboard = history.skipUniversalClipboard
        model.historyCount = store.entries.count
        if model.tab == .permissions || window?.isVisible != true {
            for permission in Permission.allCases { model.status[permission] = permissions.status(permission) }
        }
        model.version = pluckVersion()
        model.copyright = (Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String) ?? "© 2026"
    }

    /// Permissions are re-read every 2 s while their tab is showing (System Settings has no callback).
    private func updatePolling(closing: Bool = false) {
        let wanted = !closing && model.tab == .permissions && window?.isVisible == true
        if wanted, poll == nil {
            let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
                guard let self else { return }
                for permission in Permission.allCases {
                    let status = self.permissions.status(permission)
                    if self.model.status[permission] != status { self.model.status[permission] = status }
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            poll = timer
        } else if !wanted {
            poll?.invalidate()
            poll = nil
        }
    }

    private func wire() {
        model.onTab = { [weak self] tab in self?.select(tab) }
        model.onOpenAtLogin = { [weak self] in
            guard let self else { return }
            do {
                try self.launchAtLogin.setEnabled(!self.launchAtLogin.isEnabled)
            } catch {
                self.showError("Could not change Open at Login: \(error.localizedDescription)")
            }
            self.refresh()
        }
        model.onOpenLoginItems = { [weak self] in self?.launchAtLogin.openSystemSettings() }
        model.onShowPopup = { [weak self] in
            guard let self else { return }
            self.general.showPluckedPopup.toggle()
            self.refresh()
        }
        model.onPlaySound = { [weak self] in
            guard let self else { return }
            self.general.playSound.toggle()
            if self.general.playSound { self.general.sound.play() }
            self.refresh()
        }
        model.onFixTerminalCopies = { [weak self] in
            guard let self else { return }
            self.general.fixTerminalCopies.toggle()
            self.refresh()
        }
        model.onExactTextSwitches = { [weak self] in
            guard let self else { return }
            self.general.exactTextSwitches.toggle()
            self.refresh()
        }
        model.onKeepAccuracyLog = { [weak self] in
            guard let self else { return }
            self.general.keepAccuracyLog.toggle()
            // Off deletes what it kept; on starts within its limits.
            let on = self.general.keepAccuracyLog, days = self.general.accuracyLogDays, megabytes = self.general.accuracyLogMB
            AccuracyLog.queue.async {
                if on { AccuracyLog().prune(maxDays: days, maxMB: megabytes) } else { AccuracyLog().deleteAll() }
            }
            self.refresh()
        }
        model.onShowAccuracyLog = { [weak self] in
            do {
                NSWorkspace.shared.open(try AccuracyLog().ensureRoot())
            } catch {
                self?.showError("Could not open the accuracy log: \(error.localizedDescription)")
            }
        }
        model.onSound = { [weak self] sound in
            guard let self else { return }
            self.general.sound = sound
            sound.play()
            self.refresh()
        }
        model.onImageSound = { [weak self] sound in
            guard let self else { return }
            self.general.imageSound = sound
            sound.play()
            self.refresh()
        }
        model.onAppearance = { [weak self] appearance in
            guard let self else { return }
            self.general.appearance = appearance
            appearance.apply()
            self.refresh()
        }
        model.onMenuBarIcon = { [weak self] icon in
            guard let self else { return }
            self.general.menuBarIcon = icon
            self.menuBarIconChanged()
            self.refresh()
        }
        model.onRecord = { [weak self] action in self?.record(action) }
        model.onUseAnyway = { [weak self] in
            guard let self, let pending = self.model.pending else { return }
            self.model.pending = nil
            self.shortcuts.setCombo(pending.combo, for: pending.action)
        }
        model.onKeepOld = { [weak self] in self?.model.pending = nil }
        model.onOpenKeyboardShortcuts = { openKeyboardShortcutsSettings() }
        model.onSaving = { [weak self] in
            self?.togglePause()
            self?.refresh()
        }
        model.onKeepDays = { [weak self] days in
            guard let self else { return }
            self.history.keepDays = days
            self.store.applyLimits()
            self.historyChanged()
            self.refresh()
        }
        model.onImageBudget = { [weak self] megabytes in
            guard let self else { return }
            self.history.imageBudgetMB = megabytes
            self.store.applyLimits()
            self.historyChanged()
            self.refresh()
        }
        model.onRemoveApp = { [weak self] bundleID in
            guard let self else { return }
            self.history.ignoredBundleIDs.removeAll { $0 == bundleID }
            self.refresh()
        }
        model.onAddApp = { [weak self] in self?.addIgnoredApps() }
        model.onSkipUniversal = { [weak self] in
            guard let self else { return }
            self.history.skipUniversalClipboard.toggle()
            self.refresh()
        }
        model.onClear = { [weak self] in
            guard let self, !self.store.entries.isEmpty else { NSSound.beep(); return }
            self.model.confirmingClear = true
        }
        model.onConfirmClear = { [weak self] in
            guard let self else { return }
            self.store.clear()
            self.model.confirmingClear = false
            self.historyChanged()
            self.refresh()
        }
        model.onCancelClear = { [weak self] in self?.model.confirmingClear = false }
        model.onOpenSettings = { [weak self] permission in self?.permissions.fix(permission) }
        model.onShowSteps = { [weak self] permission in self?.model.showingSteps = permission }
        model.onRelaunch = { relaunchPluck() }
    }

    // MARK: Shortcut recorder

    private func record(_ action: ShortcutAction) {
        if model.recording == action { stopRecording(); return }
        stopRecording()
        model.refusal = nil
        model.pending = nil
        model.recording = action
        suspendHotKeys(true)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.model.recording != nil else { return event }
            self.recorderKey(event)
            return nil // the recorder takes every key while it listens
        }
    }

    private func recorderKey(_ event: NSEvent) {
        guard let action = model.recording, !event.isARepeat else { return }
        let outcome = RecorderOutcome.decide(keyCode: Int(event.keyCode), modifiers: carbonModifiers(event.modifierFlags),
                                             for: action, current: shortcuts.all, checker: checker)
        stopRecording()
        switch outcome {
        case .cancel: break
        case .clear: shortcuts.setCombo(nil, for: action)
        case .save(let combo): shortcuts.setCombo(combo, for: action)
        case .refuse(let message): model.refusal = (action, message)
        case let .confirm(combo, message): model.pending = (action, combo, message)
        }
    }

    private func stopRecording() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        guard model.recording != nil else { return }
        model.recording = nil
        suspendHotKeys(false)
    }

    // MARK: Ignored apps

    private func addIgnoredApps() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Never save"
        panel.message = "Copies made in these apps won’t be saved to history."
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK else { return }
            var ids = self.history.ignoredBundleIDs
            for url in panel.urls {
                guard let id = Bundle(url: url)?.bundleIdentifier, !ids.contains(id) else { continue }
                ids.append(id)
            }
            self.history.ignoredBundleIDs = ids
            // Captures already in the accuracy log that show these apps go too.
            let added = Set(ids)
            AccuracyLog.queue.async { AccuracyLog().remove(bundleIDs: added) }
            self.refresh()
        }
    }
}

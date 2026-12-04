import AppKit
import Carbon
import ApplicationServices
import ImageIO

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static func main() {
        // Developer mode (PNG renders with sample data). Before anything touches history, settings,
        // hot keys or a running Pluck.
        if ScreenRenderer.handle(CommandLine.arguments) { exit(0) }
        // `Pluck --accuracy-report [folder]`: sums up the accuracy log and exits (reads files only).
        if AccuracyReport.handle(CommandLine.arguments) { exit(0) }
        let application = NSApplication.shared
        // One Pluck at a time (LSMultipleInstancesProhibited covers launches through Launch Services;
        // this covers running the executable directly). Hand over to the running copy and quit.
        let me = ProcessInfo.processInfo.processIdentifier
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? AppFolders.bundleID)
            .first(where: { $0.processIdentifier != me && !$0.isTerminated }) {
            running.activate(options: [])
            exit(0)
        }
        prepareDataFromOldName()
        // Constructed only after the move above: its ClipStore creates the Pluck folder.
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }

    /// Moves history and settings from the ScreenCopy name (local.screencopy.app) once. A build
    /// with the old bundle id would keep writing to the old folder while it's copied, so ask it
    /// to quit first; if it won't, keep everything where it is and tell the user.
    private static func prepareDataFromOldName() {
        let legacy = NSRunningApplication.runningApplications(withBundleIdentifier: AppFolders.legacyBundleID)
        if !legacy.isEmpty {
            legacy.forEach { $0.terminate() }
            let deadline = Date().addingTimeInterval(5)
            while legacy.contains(where: { !$0.isTerminated }), Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
            if legacy.contains(where: { !$0.isTerminated }) {
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "Quit the older Pluck first"
                alert.informativeText = "An older copy of Pluck is still running. Quit it from its menu bar icon, then open Pluck again so your clipboard history moves over."
                alert.runModal()
                exit(0)
            }
        }
        if case .failed(let reason) = migrateLegacyHistoryFolder(in: AppFolders.applicationSupport) {
            // Pluck starts with an empty history and won't retry (the new folder now exists), so say where the old one is.
            let old = AppFolders.applicationSupport.appendingPathComponent(AppFolders.legacyFolderName).path
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Clipboard history wasn't moved"
            alert.informativeText = "Pluck couldn't move your earlier clipboard history (\(reason)). It's still in \(old); nothing was deleted. Pluck starts with a new history."
            alert.runModal()
        }
        migrateLegacyDefaults(from: UserDefaults.standard.persistentDomain(forName: AppFolders.legacyBundleID), to: .standard)
    }

    private let settings = HistorySettings.standard
    private let store = ClipStore(settings: .standard)
    private var historyPaused: Bool {
        get { settings.historyPaused }
        set { settings.historyPaused = newValue }
    }
    private var pauseItem: NSMenuItem?
    private var loginItem: NSMenuItem?
    private let launchAtLogin = LaunchAtLogin.standard
    private var statusItem: NSStatusItem!
    private let shortcuts = ShortcutSettings.standard
    private lazy var hotKeyCenter = HotKeyCenter(registrar: CarbonHotKeyRegistrar { [weak self] action in self?.perform(action) })
    private var actionItems: [ShortcutAction: NSMenuItem] = [:]
    private var busy = false
    private lazy var history = makeHistoryWindow()
    private let general = GeneralSettings.standard
    private let permissions = PermissionCenter.standard
    private lazy var settingsWindow = makeSettingsWindow()
    private lazy var onboarding = makeOnboarding()
    /// True while the Settings recorder listens for a new shortcut.
    private var hotKeysSuspended = false
    private var glyph: GlyphAnimator!
    private let hud = PluckHUD()
    private let menuPanel = MenuPanelController()
    private let quickLook = QuickLookController()
    private let textCheck = TextCheckWindow()
    /// The right-click menu. Attached to the status item only while it's open, so a left click opens the panel.
    private var statusMenu: NSMenu!
    /// The app that was in front when the panel opened: where its Paste goes.
    private var panelTarget: NSRunningApplication?
    /// The text behind the pop-up's Show text and Copy read text buttons.
    private var hudText: String?
    private var readingCard: DispatchWorkItem?
    private var readingTable = false
    /// Where the pointer and the selection were when the selection ended, for placing the pop-up.
    private var capturePointer: CGPoint?
    private var captureSelection: CGRect?
    /// The copy as it was, behind the "Fixed the format" pop-up's Undo.
    private var undoOriginal: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.hiddenMainMenu()
        general.appearance.apply()
        setupTerminalFix()
        tidyAccuracyLog()
        if !historyPaused { store.start() }
        setupMenu()
        setupFeedback()
        registerHotKeys()
        NotificationCenter.default.addObserver(forName: .pluckShortcutsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.registerHotKeys()
        }
        // Screen Recording can be switched off in System Settings at any time; look again whenever apps change.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            self?.refreshScreenAccess()
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.updatePollingSpeed(front: app?.bundleIdentifier)
        }
        refreshScreenAccess()
        let welcome = OnboardingState.standard
        // Someone who used Pluck before the welcome window existed was already asked for Screen
        // Recording: don't greet them as new. "Show Welcome…" in the menu still opens it.
        if !welcome.done, UserDefaults.standard.bool(forKey: Permission.screenRecording.askedKey) { welcome.done = true }
        if welcome.showAtLaunch { onboarding.show() }
    }

    private func makeOnboarding() -> OnboardingController {
        let welcome = OnboardingController(permissions: permissions, state: .standard)
        welcome.copyKey = { [weak self] in self?.shortcuts.combo(for: .copyText)?.display }
        welcome.historyKey = { [weak self] in self?.shortcuts.combo(for: .openHistory)?.display }
        welcome.captureText = { [weak self] in self?.capture(as: .text) }
        welcome.accessChanged = { [weak self] in self?.refreshScreenAccess() }
        welcome.menuBarIcon = { [weak self] in self?.general.menuBarIcon ?? .face }
        return welcome
    }

    @objc private func showWelcome() {
        menuPanel.close()
        onboarding.show(at: .asleep)
    }

    private func setupFeedback() {
        hud.onButton = { [weak self] button in self?.hudButtonPressed(button) }
        textCheck.onCopy = { [weak self] text in
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            self?.copyToClipboard(item)
        }
        menuPanel.onReturn = { [weak self] id in self?.pastePanelEntry(id) }
        quickLook.onCopy = { [weak self] id in self?.copyAgain(id) }
        menuPanel.onSettings = { [weak self] in self?.openSettings() }
    }

    /// "Fix copies from the terminal": ClipStore asks the fixer (tmux, then the heuristics) off the
    /// main thread and reports here once the fixed text is on the clipboard.
    private func setupTerminalFix() {
        let fixer = TerminalCopyFixer()
        store.copyFixer = { text, strict in fixer.fix(text, strict: strict) }
        store.fixEnabled = { [general] in general.fixTerminalCopies }
        store.onReformat = { [weak self] _, fix, original in self?.formatFixed(fix, original: original) }
        updatePollingSpeed(front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    private func updatePollingSpeed(front: String?) {
        store.setFastPolling(general.fixTerminalCopies && TerminalCopy.isTerminal(front))
    }

    private func formatFixed(_ fix: FormatFix, original: String) {
        undoOriginal = original
        capturePointer = nil
        captureSelection = nil
        // A copy Pluck reformatted is a copy that worked: the copy sound, as after a capture. (Pluck's
        // own captures are never reformatted, so this doesn't play twice; an unchanged ⌘C stays silent.)
        if general.playSound { general.sound.play() }
        showCard(.card(for: .formatFixed(changes: fix.changes)))
        history.refresh()
    }

    /// The menu bar hen's badge when Pluck can't capture the screen.
    private func refreshScreenAccess() {
        let missing = !CGPreflightScreenCaptureAccess()
        if glyph.timeline.screenAccessMissing != missing { glyph.update { $0.screenAccessMissing = missing } }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.stop()
        store.flush()
        hotKeyCenter.unregisterAll()
    }

    /// Never shown (Pluck has no menu bar of its own), but its key equivalents make ⌘X/⌘C/⌘V/⌘A/⌘Z
    /// work in the History search field and ⌘W close the panel.
    private static func hiddenMainMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ items: [(String, Selector, String, NSEvent.ModifierFlags)]) {
            let menu = NSMenu(title: title)
            for (title, action, key, modifiers) in items {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
                item.keyEquivalentModifierMask = modifiers
                menu.addItem(item)
            }
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = menu
            main.addItem(holder)
        }
        submenu("Pluck", [("Settings…", #selector(AppDelegate.openSettings), ",", .command)])
        submenu("Edit", [("Undo", Selector(("undo:")), "z", .command), ("Redo", Selector(("redo:")), "z", [.command, .shift]),
                         ("Cut", #selector(NSText.cut(_:)), "x", .command), ("Copy", #selector(NSText.copy(_:)), "c", .command),
                         ("Paste", #selector(NSText.paste(_:)), "v", .command),
                         ("Select All", #selector(NSText.selectAll(_:)), "a", .command)])
        submenu("Window", [("Close", #selector(NSWindow.performClose(_:)), "w", .command)])
        return main
    }

    private func setupMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.toolTip = "Pluck"
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusItemClicked)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        glyph = GlyphAnimator(button: statusItem.button)
        glyph.style = general.menuBarIcon
        glyph.update { $0.historyPaused = historyPaused }
        let menu = NSMenu()
        addItem("Copy Text or Table", action: #selector(captureText), for: .copyText, to: menu)
        addItem("Capture Table", action: #selector(captureTable), for: .captureTable, to: menu)
        addItem("Copy Table as Markdown", action: #selector(captureMarkdown), for: .copyTableMarkdown, to: menu)
        addItem("Capture Image", action: #selector(captureImage), for: .captureImageArea, to: menu)
        addItem("Capture Window", action: #selector(captureWindow), for: .captureWindow, to: menu)
        addItem("Capture Full Screen", action: #selector(captureFullScreen), for: .captureFullScreen, to: menu)
        addItem("Copy Terminal Area Exactly", action: #selector(captureTerminalExactly), for: .copyTerminal, to: menu)
        addItem("Copy Terminal Area", action: #selector(captureTerminal), key: "", to: menu)
        menu.addItem(.separator())
        addItem("Clipboard History…", action: #selector(showHistory), for: .openHistory, to: menu)
        addItem("Quick Look Last Copy", action: #selector(showQuickLook), for: .quickLook, to: menu)
        addItem("Enable Original Text Access…", action: #selector(enableOriginalText), key: "", to: menu)
        let hint = NSMenuItem(title: "For selected terminal text, use ⌘C for exact text", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        menu.addItem(.separator())
        let pause = NSMenuItem(title: historyPaused ? "Resume History" : "Pause History", action: #selector(toggleHistory), keyEquivalent: "")
        pause.target = self
        menu.addItem(pause)
        pauseItem = pause
        addItem("Clear History", action: #selector(clearHistory), key: "", to: menu)
        addItem("Open at Login", action: #selector(toggleOpenAtLogin), key: "", to: menu)
        loginItem = menu.items.last
        addItem("Settings…", action: #selector(openSettings), key: ",", to: menu)
        addItem("Show Welcome…", action: #selector(showWelcome), key: "", to: menu)
        addItem("About Pluck", action: #selector(aboutPluck), key: "", to: menu)
        addItem("Quit Pluck", action: #selector(quit), key: "q", to: menu)
        menu.delegate = self
        statusMenu = menu
    }

    // MARK: Status item: panel on a left click, the plain menu on a right click

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            showStatusMenu()
        } else {
            togglePanel()
        }
    }

    private func showStatusMenu() {
        menuPanel.close()
        statusItem.menu = statusMenu
        statusItem.button?.performClick(nil) // opens the menu in its native place, with the highlight
        statusItem.menu = nil
    }

    private func togglePanel() {
        if menuPanel.isVisible { menuPanel.close(); return }
        let front = NSWorkspace.shared.frontmostApplication
        panelTarget = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        refreshScreenAccess()
        if !historyPaused { store.captureNow() }
        // Thumbnails for the recent card's image pages, read and scaled off the main thread.
        menuPanel.thumbnails.prepare(Array(store.entries.prefix(RecentCard.limit))) { [weak self] entry, done in
            guard let self else { done(nil); return }
            self.store.loadItems(for: entry, done: done)
        }
        menuPanel.toggle(model: panelModel(), actions: panelActions(), under: statusItem.button)
    }

    private func panelModel() -> PanelModel {
        let now = Date()
        let keys = hotKeyCenter.registeredCombos.mapValues(\.display)
        return PanelModel(historyPaused: historyPaused, screenAccess: CGPreflightScreenCaptureAccess(),
                          recent: recentCards(store.entries, now: now),
                          historyCount: store.entries.count, todayCount: todayCount(store.entries, now: now), keys: keys)
    }

    private func panelActions() -> PanelActions {
        PanelActions(
            paste: { [weak self] id in self?.pastePanelEntry(id) },
            copyAgain: { [weak self] id in self?.copyAgain(id) },
            capture: { [weak self] action in
                guard let self else { return }
                // capture(as:) closes the panel and waits for it to leave the screen.
                if action == .copyTerminal {
                    // The tile reads exactly when it can, from pixels otherwise.
                    self.capture(as: AXIsProcessTrusted() ? .exactTerminal : .terminal)
                } else {
                    if action == .openHistory { self.menuPanel.close() }
                    self.perform(action)
                }
            },
            openHistory: { [weak self] in
                self?.menuPanel.close()
                self?.showHistory()
            },
            openSettings: { [weak self] in self?.openSettings() },
            togglePause: { [weak self] in
                guard let self else { return }
                self.toggleHistory()
                self.menuPanel.update(model: self.panelModel(), actions: self.panelActions())
            },
            fixAccess: { [weak self] in
                // The welcome window's Screen Recording step, on its own.
                self?.menuPanel.close()
                self?.onboarding.show(repair: true)
            })
    }

    /// Copy again (the panel's page, or ↩ in Quick Look): the same restore History uses, then the
    /// Copied again pop-up.
    private func copyAgain(_ id: UUID) {
        guard let entry = store.entries.first(where: { $0.id == id }) else { NSSound.beep(); return }
        menuPanel.close()
        quickLook.close()
        guard restore(entry) else { return }
        capturePointer = nil
        captureSelection = nil
        showCard(.card(for: .copiedAgain(detail: entrySummary(entry))))
    }

    /// Quick Look Last Copy: the newest copies in full; pressed again, the next older one.
    @objc private func showQuickLook() {
        menuPanel.close()
        if !quickLook.isVisible {
            if !historyPaused { store.captureNow() }
            quickLook.images.prepare(Array(store.entries.prefix(RecentCard.limit))) { [weak self] entry, done in
                guard let self else { done(nil); return }
                self.store.loadItems(for: entry, done: done)
            }
        }
        quickLook.shortcutPressed(items: historyPaused ? [] : peekItems(store.entries, now: Date()))
    }

    /// The panel's Paste (and ↩): the recent copy showing (the newest when none is), into the app
    /// that was in front.
    private func pastePanelEntry(_ id: UUID?) {
        let entry = id.map { id in store.entries.first { $0.id == id } } ?? (historyPaused ? nil : store.entries.first)
        guard let entry else { NSSound.beep(); return }
        menuPanel.close()
        guard restore(entry) else { return }
        paste(into: panelTarget)
    }

    @objc private func openSettings() {
        menuPanel.close()
        settingsWindow.show()
    }

    private func makeSettingsWindow() -> SettingsWindowController {
        let window = SettingsWindowController(store: store, history: settings, general: general, shortcuts: shortcuts,
                                              launchAtLogin: launchAtLogin, permissions: permissions)
        window.suspendHotKeys = { [weak self] suspended in
            guard let self else { return }
            self.hotKeysSuspended = suspended
            self.registerHotKeys()
        }
        window.togglePause = { [weak self] in self?.toggleHistory() }
        window.historyChanged = { [weak self] in self?.history.refresh() }
        window.menuBarIconChanged = { [weak self] in
            guard let self else { return }
            self.glyph.style = self.general.menuBarIcon
        }
        window.showError = { [weak self] message in self?.showError(message) }
        return window
    }

    /// The login item can also change in System Settings, so read it each time the menu opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        loginItem?.state = launchAtLogin.isEnabled ? .on : .off
    }

    @objc private func toggleOpenAtLogin() {
        do {
            try launchAtLogin.setEnabled(!launchAtLogin.isEnabled)
            if launchAtLogin.state == .needsApproval {
                if showAlert("Allow Pluck to open at login", "Turn Pluck on in System Settings → General → Login Items.",
                             buttons: ["Open System Settings", "Cancel"]) == 0 { launchAtLogin.openSystemSettings() }
            }
        } catch {
            showError("Could not change Open at Login: \(error.localizedDescription)")
        }
    }

    @objc private func aboutPluck() {
        settingsWindow.show(tab: .about)
    }

    private func addItem(_ title: String, action: Selector, key: String, modifiers: NSEvent.ModifierFlags = .command, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.keyEquivalentModifierMask = modifiers
        menu.addItem(item)
    }

    /// A menu item for an action that can have a global shortcut; shows the current one.
    private func addItem(_ title: String, action: Selector, for shortcut: ShortcutAction, to menu: NSMenu) {
        addItem(title, action: action, key: "", modifiers: [], to: menu)
        actionItems[shortcut] = menu.items.last
    }

    /// Registers the chosen shortcuts (re-registering only changed ones) and updates the menu.
    /// While the shortcut recorder listens, none are registered.
    private func registerHotKeys() {
        let wanted = shortcuts.all
        let failed = hotKeyCenter.apply(hotKeysSuspended ? [:] : wanted)
        for (action, item) in actionItems {
            let combo = failed.contains(action) ? nil : wanted[action]
            item.keyEquivalent = combo?.menuKeyEquivalent ?? ""
            item.keyEquivalentModifierMask = combo?.menuModifiers ?? []
        }
        if !failed.isEmpty {
            let names = failed.compactMap { wanted[$0]?.display }.joined(separator: ", ")
            showError("Pluck could not register \(names). The menu still works.")
        }
    }

    private func perform(_ action: ShortcutAction) {
        switch action {
        case .copyText: capture(as: .text)
        case .captureTable: capture(as: .table)
        case .copyTableMarkdown: capture(as: .markdown)
        case .copyTerminal: capture(as: .exactTerminal)
        case .captureImageArea: capture(as: .image)
        case .captureWindow: capture(as: .window)
        case .captureFullScreen: capture(as: .fullScreen)
        case .openHistory: showHistory()
        case .quickLook: showQuickLook()
        }
    }

    private enum CaptureKind { case text, table, markdown, image, window, fullScreen, terminal, exactTerminal }
    @objc private func captureText() { capture(as: .text) }
    @objc private func captureTable() { capture(as: .table) }
    @objc private func captureMarkdown() { capture(as: .markdown) }
    @objc private func captureImage() { capture(as: .image) }
    @objc private func captureWindow() { capture(as: .window) }
    @objc private func captureFullScreen() { capture(as: .fullScreen) }
    @objc private func captureTerminalExactly() { capture(as: .exactTerminal) }
    @objc private func captureTerminal() { capture(as: .terminal) }

    @objc private func enableOriginalText() {
        if AXIsProcessTrusted() {
            showAlert("Original text access is enabled", "Pluck checks for original text whenever you capture a text area.")
        } else {
            requestPermission(.accessibility)
        }
    }

    /// The first time, only macOS asks (its own prompt; Pluck shows nothing on top of it). After
    /// that macOS stays silent, so Pluck shows a pop-up by the pointer whose button opens the right
    /// Privacy pane.
    private func requestPermission(_ permission: Permission) {
        if askSystem(permission) { return }
        showCard(.card(for: permission == .screenRecording ? .noScreenAccess : .needsAccessibility))
    }

    /// Shows macOS's own prompt if Pluck never asked; returns false when it already did.
    private func askSystem(_ permission: Permission) -> Bool { permissions.askSystem(permission) }

    /// A Fix it / Turn on button: macOS's prompt the first time, the Privacy pane after that.
    private func fixPermission(_ permission: Permission) { permissions.fix(permission) }

    private func hudButtonPressed(_ button: HUDButton) {
        switch button {
        case .showText: textCheck.show(hudText ?? "")
        case .fixScreenRecording: fixPermission(.screenRecording)
        case .turnOnAccessibility: fixPermission(.accessibility)
        case .undoFormat:
            // Marked as Pluck's own, so it isn't fixed again; History keeps the fixed entry (⌥↩ there too).
            if let original = undoOriginal { store.undoFix(original) }
            undoOriginal = nil
        case .copyReadText:
            let item = NSPasteboardItem()
            item.setString(hudText ?? "", forType: .string)
            copyToClipboard(item)
        }
    }

    /// Shows a pop-up by the pointer (by the last selection, after a capture). Success cards follow
    /// the "Show the Plucked pop-up" setting; problems always show.
    private func showCard(_ card: HUDCard) {
        if card.isSuccess && !general.showPluckedPopup { hud.hide(); return }
        hud.show(card, pointer: capturePointer ?? NSEvent.mouseLocation, avoid: captureSelection)
    }

    private func capture(as kind: CaptureKind) {
        // A second press while Pluck is still selecting or reading is ignored, quietly.
        guard !busy else { return }
        capturePointer = nil
        captureSelection = nil
        if kind == .exactTerminal && !AXIsProcessTrusted() {
            requestPermission(.accessibility)
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            refreshScreenAccess()
            requestPermission(.screenRecording)
            return
        }
        if menuPanel.isVisible {
            // A shortcut pressed with the panel open: let the panel leave the screen first, so a
            // window or full-screen capture doesn't include it.
            menuPanel.close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.capture(as: kind) }
            return
        }
        hud.hide(animated: false)
        // Read the pointer's screen and the front app now, on the main thread, before the capture starts.
        let region = kind == .fullScreen ? screenRectUnderPointer() : nil
        let front = NSWorkspace.shared.frontmostApplication
        let app = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front?.localizedName
        busy = true
        // Settings are read here, on the main thread: the accuracy log keeps ⌥C copies only.
        // Never for apps in "Never save from" (the log keeps pictures): checked again against the
        // window under the selection after it's made.
        let logging = general.keepAccuracyLog && kind == .text && !settings.ignoredBundleIDs.contains(front?.bundleIdentifier ?? "")
        // AppKit's scroller settings are read here, on the main thread; the capture runs on another.
        legacyScrollerWidth = NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        readingTable = kind == .table || kind == .markdown
        if kind != .fullScreen { glyph.update { $0.beginSelecting() } }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let outcome = self.performCapture(kind, region: region, app: app, logging: logging, front: front) { stage in
                DispatchQueue.main.async { self.captureStageChanged(stage) }
            }
            DispatchQueue.main.async { self.finishCapture(outcome) }
        }
    }

    private enum CaptureStage {
        /// The selection is done (Quartz rect, when macOS reports it) and Pluck is reading it.
        case reading(selection: CGRect?)
        /// Reading a table's cells, the slow part.
        case table
    }

    private func captureStageChanged(_ stage: CaptureStage) {
        switch stage {
        case .reading(let selection):
            capturePointer = NSEvent.mouseLocation
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            captureSelection = selection.map { cocoaRect(fromQuartz: $0, primaryScreenHeight: primaryHeight) }
            glyph.update { $0.beginWorking(at: Date()) }
            // "Reading…" only when the work takes a while.
            readingCard?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.busy, self.general.showPluckedPopup else { return }
                self.showCard(.card(for: .reading(table: self.readingTable)))
            }
            readingCard = work
            DispatchQueue.main.asyncAfter(deadline: .now() + GlyphTimeline.readDelay, execute: work)
        case .table:
            readingTable = true
            if hud.isShowingProgress { showCard(.card(for: .reading(table: true))) }
        }
    }

    /// The display under the mouse pointer, in the top-left global points screencapture -R takes.
    private func screenRectUnderPointer() -> CGRect? {
        let screens = NSScreen.screens.map(\.frame)
        return screenCaptureRect(containing: NSEvent.mouseLocation, screenFrames: screens)
    }

    private enum CaptureOutcome {
        /// `text`: what the pop-up's Show text shows. `info`: what history records about the capture.
        case copied(NSPasteboardItem, report: PluckReport, text: String?, info: CaptureInfo, log: PendingLog? = nil)
        case cancelled
        case exactCopyFailed(ExactCopyFailure)
        case failed(Error)
    }

    /// One capture for the accuracy log, written after the copy.
    private struct PendingLog {
        let record: AccuracyRecord
        let png: Data?
        /// Every app with a window in the selection, and the front app.
        let apps: [String]
    }

    /// Runs off the main thread. Never touches the UI or `busy`; `finishCapture` does. `stage` reports
    /// progress (from this thread). `logging`: keep what the accuracy log needs (⌥C with the log on).
    private func performCapture(_ kind: CaptureKind, region: CGRect?, app: String?, logging: Bool = false,
                                front: NSRunningApplication? = nil, stage: (CaptureStage) -> Void) -> CaptureOutcome {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Pluck-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            let mode: [String]
            switch kind {
            case .window: mode = ["-i", "-w"]
            case .fullScreen:
                // -m is always the main display; -R picks the one under the pointer.
                mode = region.map { ["-R" + [$0.minX, $0.minY, $0.width, $0.height].map { String(Int($0)) }.joined(separator: ",")] } ?? ["-m"]
            default: mode = ["-i"]
            }
            process.arguments = mode + ["-x", "-t", "png", url.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            // screencapture may return success without creating a file when selection is cancelled.
            guard FileManager.default.fileExists(atPath: url.path) else { return .cancelled }
            guard process.terminationStatus == 0 else { throw CaptureError.failed }
            let readStart = ProcessInfo.processInfo.systemUptime
            // The windows on screen as the capture was taken, for the accuracy log's privacy check.
            let windowsAtCapture = logging
                ? CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] : nil
            stage(.reading(selection: captureRectangle(at: url)))
            if kind == .image || kind == .window || kind == .fullScreen {
                let data = try Data(contentsOf: url)
                let item = NSPasteboardItem()
                guard item.setData(data, forType: .png) else { throw CaptureError.failed }
                let size = CGImageSourceCreateWithData(data as CFData, nil)
                    .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
                let width = (size?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
                let height = (size?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
                let mode: CaptureInfo.Mode = kind == .window ? .window : kind == .fullScreen ? .screen : .image
                return .copied(item, report: .image(width: width, height: height, app: app), text: nil,
                               info: CaptureInfo(mode: mode, exact: nil, width: width, height: height))
            }
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CaptureError.failed }
            var trace = ReadTrace()
            let result = try textItem(from: image, at: url, kind: kind, frontPID: front?.processIdentifier, trace: &trace) { stage(.table) }
            let text = result.item.string(forType: .string) ?? ""
            let report: PluckReport
            var info: CaptureInfo
            if let tsv = result.tableTSV {
                let size = tableSize(tsv: tsv)
                report = .table(rows: size.rows, columns: size.columns, markdown: kind == .markdown)
                info = CaptureInfo(mode: kind == .markdown ? .markdown : .table, exact: result.exact, rows: size.rows, columns: size.columns)
            } else {
                report = .text(lines: lineCount(text), exact: result.exact, codeLike: result.codeLike, app: app)
                let terminal = kind == .terminal || kind == .exactTerminal
                info = CaptureInfo(mode: terminal ? .terminal : .text, exact: result.exact, monospaced: result.monospaced,
                                   lines: lineCount(text))
            }
            var log: PendingLog?
            // Logged only when the app under the selection and every app with a window in it (as the
            // capture was taken) are known, so "Never save from" can be checked against all of them.
            let me = ProcessInfo.processInfo.processIdentifier
            if logging, let rect = captureRectangle(at: url), let list = windowsAtCapture,
               let under = windowUnder(rect, windows: list, excluding: me),
               let bundleID = NSRunningApplication(processIdentifier: under.pid)?.bundleIdentifier {
                let ids = windowOwners(intersecting: rect, windows: list, excluding: me).map { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
                var record = AccuracyRecord(date: Date(), bundleID: bundleID, trace: trace,
                                            totalSeconds: ProcessInfo.processInfo.systemUptime - readStart,
                                            pixelWidth: image.width, pixelHeight: image.height, selection: rect)
                // A window whose app can't be named can't be shown safe.
                if !ids.contains(nil) {
                    let apps = Array(Set(ids.compactMap { $0 } + [bundleID] + [front?.bundleIdentifier].compactMap { $0 })).sorted()
                    record.apps = apps
                    log = PendingLog(record: record, png: try? Data(contentsOf: url), apps: apps)
                }
            }
            return .copied(result.item, report: report, text: text, info: info, log: log)
        } catch let error as ExactCopyFailure {
            return .exactCopyFailed(error)
        } catch {
            return .failed(error)
        }
    }

    /// On the main thread. Always clears `busy`; results and problems show as a pop-up by the pointer.
    private func finishCapture(_ outcome: CaptureOutcome) {
        defer {
            busy = false
            refreshScreenAccess()
        }
        readingCard?.cancel()
        readingCard = nil
        var success = false
        switch outcome {
        case let .copied(item, report, text, info, log):
            // History records how Pluck made it (same turn as the write, so it's this copy's entry).
            guard copyToClipboard(item, capture: info) else { break }
            if let log { keepInAccuracyLog(log) }
            success = true
            hudText = text
            switch report {
            case .text(let lines, _, _, _): onboarding.practiceSucceeded(lines: lines)
            case .table(let rows, _, _): onboarding.practiceSucceeded(lines: rows)
            default: break
            }
            if general.playSound {
                // Images (area, window, full screen) have their own sound.
                if case .image = report { general.imageSound.play() } else { general.sound.play() }
            }
            showCard(.card(for: report))
        case .cancelled:
            // Esc: nothing to say, unless the capture failed for want of Screen Recording.
            hud.hide()
            if !CGPreflightScreenCaptureAccess() { requestPermission(.screenRecording) }
        case .exactCopyFailed(let error):
            hudText = error.recognized
            showCard(.card(for: .exactUnavailable(reason: error.reason)))
        case .failed(let error):
            showCard(.card(for: error is RecognitionError ? .noText : .failed(error.localizedDescription)))
        }
        glyph.update { $0.finish(success: success, at: Date()) }
    }

    private var accuracyLogQueue: DispatchQueue { AccuracyLog.queue }

    /// At launch: a log that's on is pruned to its limits; one that's off has nothing left in it.
    private func tidyAccuracyLog() {
        let on = general.keepAccuracyLog, days = general.accuracyLogDays, megabytes = general.accuracyLogMB
        accuracyLogQueue.async {
            if on { AccuracyLog().prune(maxDays: days, maxMB: megabytes) } else { AccuracyLog().deleteAll() }
        }
    }

    /// Writes a capture to the accuracy log, off the main thread. Apps in "Never save from" (password
    /// managers) are never logged: the log keeps pictures.
    private func keepInAccuracyLog(_ log: PendingLog) {
        let ignored = Set(settings.ignoredBundleIDs)
        guard general.keepAccuracyLog, log.record.bundleID != nil, ignored.isDisjoint(with: log.apps) else { return }
        let days = general.accuracyLogDays, megabytes = general.accuracyLogMB
        accuracyLogQueue.async {
            do {
                try AccuracyLog().record(log.record, png: log.png, maxDays: days, maxMB: megabytes)
            } catch {
                NSLog("Pluck could not write the accuracy log: %@", error.localizedDescription)
            }
        }
    }

    @discardableResult
    private func copyToClipboard(_ item: NSPasteboardItem, capture: CaptureInfo? = nil) -> Bool {
        let board = NSPasteboard.general
        board.clearContents()
        guard board.writeObjects([item]) else {
            showCard(.card(for: .failed("Pluck couldn’t write to the clipboard.")))
            return false
        }
        if !historyPaused { store.captureNow(capture: capture, ownWrite: true) }
        return true
    }

    private struct ExactCopyFailure: Error {
        let reason: String
        let recognized: String
    }

    /// Scroll bars that always show take this much of a terminal window's right side (set when a capture starts).
    private var legacyScrollerWidth: CGFloat = 0

    private struct TextCapture {
        let item: NSPasteboardItem
        /// The app's own text (Accessibility), not a reading of the pixels.
        let exact: Bool
        /// Read from pixels and preformatted (code or terminal), where l/1 and O/0 can swap.
        var codeLike = false
        /// Code or terminal text, read either way: history shows it monospaced.
        var monospaced = false
        /// The table that was copied (as cells or as Markdown).
        var tableTSV: String?
    }

    /// `onTable` runs (on this thread) when Pluck starts reading a table's cells.
    /// `trace` records how the text was read, for the accuracy log.
    /// `frontPID`: the app in front when the capture started (an app's accessibility switch is
    /// only turned on when it's in front and its own window is under the selection).
    private func textItem(from image: CGImage, at url: URL, kind: CaptureKind, frontPID: pid_t?, trace: inout ReadTrace,
                          onTable: () -> Void) throws -> TextCapture {
        var lineBoxes: [CGRect] = []
        var lineTexts: [String] = []
        var wordBoxes: [CGRect] = []
        let recordLines: ([CGRect]) -> Void = { lineBoxes = $0 }
        // Copy Text over a terminal: rows Claude Code or the terminal wrapped at the window's width go back together.
        let terminal = kind == .text ? terminalWindow(around: url) : nil
        var reflow: TerminalColumns?
        let optical: NSPasteboardItem
        let ocrStart = ProcessInfo.processInfo.systemUptime
        defer { if trace.ocrSeconds == 0 { trace.ocrSeconds = ProcessInfo.processInfo.systemUptime - ocrStart } }
        do {
            optical = (kind == .terminal || kind == .exactTerminal)
                ? try recognizeTerminalCapture(image, reportLines: recordLines)
                : try recognizeCapture(image, asTable: kind == .table || kind == .markdown, terminal: terminal, reportWords: { wordBoxes = $0 },
                                       reportLines: recordLines, reportLineTexts: { lineTexts = $0 }, reportReflow: { reflow = $0 })
        } catch RecognitionError.noText {
            // Vision may return no observation for a single period or semicolon.
            guard kind == .text || kind == .terminal || kind == .exactTerminal, AXIsProcessTrusted(),
                  let rect = captureRectangle(at: url), rect.width <= 120, rect.height <= 40,
                  let native = nativeTextCapture(in: rect, lineRects: [rect], requireTightRow: true),
                  let raw = native.string(forType: .string),
                  isIsolatedSymbolRun(raw), selectionIsUnchanged(image, in: rect) else {
                throw RecognitionError.noText
            }
            trace.appText = raw
            trace.appSource = "text element"
            trace.verdict = .used
            trace.used = "app"
            return TextCapture(item: native, exact: true)
        }
        trace.ocrSeconds = ProcessInfo.processInfo.systemUptime - ocrStart
        let tableRequested = kind == .table || kind == .markdown
        let textOrTable = tableRequested || kind == .text
        let opticalText = optical.string(forType: .string) ?? ""
        trace.ocrText = opticalText
        if kind == .exactTerminal {
            func failure(_ reason: String) -> ExactCopyFailure {
                ExactCopyFailure(reason: reason, recognized: opticalText)
            }
            guard AXIsProcessTrusted() else { throw failure("Pluck needs Accessibility access to read original text.") }
            guard let rect = captureRectangle(at: url) else { throw failure("macOS did not provide the location of this capture.") }
            let anchors = screenLines(lineBoxes, in: rect)
            guard let native = nativeTextCapture(in: rect, lineRects: anchors, allowRectangle: true), let value = native.string(forType: .string) else {
                throw failure("The app did not provide a verifiable text range for this rectangle. Try selecting complete lines inside one text area.")
            }
            guard agreesWithCapture(value, opticalText) else {
                throw failure("The original text and the screenshot reading differed too much to verify this selection.")
            }
            if !selectionIsUnchanged(image, in: rect) {
                // Retry once during the next cursor blink phase, while still requiring
                // both the same native source and an exact match to the original pixels.
                Thread.sleep(forTimeInterval: 0.35)
                guard let retry = nativeTextCapture(in: rect, lineRects: anchors, allowRectangle: true),
                      retry.string(forType: .string) == value, selectionIsUnchanged(image, in: rect) else {
                    throw failure("The selected screen region could not be matched to the original screenshot. Try leaving the cursor or live output outside the selection.")
                }
                return TextCapture(item: retry, exact: true, monospaced: true)
            }
            return TextCapture(item: native, exact: true, monospaced: true)
        }
        var table = optical.string(forType: tabularType)
        var verifiedGrid = false
        var nativeText: NSPasteboardItem?
        if textOrTable, tableRequested || table != nil { onTable() }
        if AXIsProcessTrusted(), let rect = captureRectangle(at: url) {
            let started = ProcessInfo.processInfo.systemUptime
            let anchors = screenLines(lineBoxes, in: rect)
            if textOrTable, tableRequested || table != nil,
               let structured = nativeTableTSV(in: rect, lineRects: screenLines(wordBoxes, in: rect)),
               tableContentMatches(structured, opticalText), selectionIsUnchanged(image, in: rect) {
                table = structured
                verifiedGrid = true
            } else if let native = nativeTextCapture(in: rect, lineRects: anchors),
                      let value = native.string(forType: .string) {
                trace.appText = value
                trace.appSource = "text element"
                if !agreesWithCapture(value, opticalText) {
                    trace.verdict = .disagreed
                } else if !selectionIsUnchanged(image, in: rect) {
                    trace.verdict = .changed
                } else {
                    trace.verdict = .used
                    nativeText = native
                    if textOrTable, let parsed = terminalTableTSV(value) { table = parsed; verifiedGrid = true }
                }
            }
            // Web content (Safari, Mail; Chromium and Electron only when their accessibility is on)
            // has no one text element to read: read it row by row, in 0.3 s at most, and only
            // after a quick first try.
            if nativeText == nil, !verifiedGrid, kind == .text, table == nil, reflow == nil, terminal == nil,
               lineTexts.count == anchors.count, ProcessInfo.processInfo.systemUptime - started < 0.6,
               let owner = appUnder(rect) {
                let read = webTextCapture(selection: rect, rows: zip(anchors, lineTexts).map { (box: $0.0, text: $0.1) },
                                          pid: owner.pid, seconds: 0.3)
                // Slack, Discord, Notion: switch on their accessibility for next time, off this path,
                // only when the app is in front and nothing else's window covers the selection.
                if general.exactTextSwitches, AccessibilitySwitch.attribute(for: owner.bundleID) != nil, owner.pid == frontPID,
                   let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]],
                   topWindowOwner(at: CGPoint(x: rect.midX, y: rect.midY), windows: list,
                                  excluding: ProcessInfo.processInfo.processIdentifier) == owner.pid {
                    let memory = accessibilitySwitches
                    DispatchQueue.global(qos: .utility).async {
                        switchOnAccessibility(pid: owner.pid, bundleID: owner.bundleID, launched: owner.launched, memory: memory)
                    }
                }
                if read.candidate != nil || trace.appText == nil {
                    trace.appText = read.candidate
                    trace.appSource = "web"
                    trace.verdict = read.verdict
                }
                if let value = read.text {
                    if !agreesWithCapture(value, opticalText) {
                        trace.verdict = .disagreed
                    } else if !selectionIsUnchanged(image, in: rect) {
                        trace.verdict = .changed
                    } else {
                        let item = NSPasteboardItem()
                        if item.setString(value, forType: .string) { nativeText = item }
                    }
                }
            }
            trace.appSeconds = ProcessInfo.processInfo.systemUptime - started
        }
        if textOrTable {
            if !verifiedGrid, tableRequested || table != nil, let structured = documentTableTSV(image),
               tableContentMatches(structured, opticalText) { table = structured }
            if let table {
                trace.used = verifiedGrid ? "app table" : "table"
                if kind == .markdown {
                    guard let value = markdownTable(from: table) else { throw CaptureError.invalidTable }
                    let item = NSPasteboardItem()
                    item.setString(value, forType: .string)
                    return TextCapture(item: item, exact: verifiedGrid, tableTSV: table)
                }
                return TextCapture(item: tablePasteItem(tsv: table), exact: verifiedGrid, tableTSV: table)
            }
        }
        let preformatted = optical.data(forType: .html).map { String(decoding: $0, as: UTF8.self).contains("<body><pre>") } ?? false
        let code = kind == .terminal || preformatted
        if let nativeText {
            trace.used = "app"
            // The pixels' rows were Claude Code's word wraps: the app's own rows get the same joins, in the
            // same place in the window. Rearranged, so not the app's text as it was.
            if let reflow, let value = nativeText.string(forType: .string) {
                var rows = value.components(separatedBy: "\n").map { CopyFormat.trimTrailing($0) }
                let indent = rows.filter { !$0.isEmpty }.map { $0.prefix { $0 == " " }.count }.min() ?? 0
                rows = rows.map { String($0.dropFirst(min(indent, $0.prefix { $0 == " " }.count))) }
                if let joined = reflowedTerminalRows(rows, place: reflow) {
                    return TextCapture(item: preformattedItem(joined), exact: false, monospaced: true)
                }
            }
            return TextCapture(item: nativeText, exact: true, monospaced: code)
        }
        return TextCapture(item: optical, exact: false, codeLike: code, monospaced: code)
    }

    /// The app whose window is under a capture (not the front app: the selection can be over
    /// another window). Window owners need no permission.
    private func appUnder(_ rect: CGRect) -> (pid: pid_t, bundleID: String?, launched: Date?)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let window = windowUnder(rect, windows: list, excluding: ProcessInfo.processInfo.processIdentifier) else { return nil }
        let app = NSRunningApplication(processIdentifier: window.pid)
        return (window.pid, app?.bundleIdentifier, app?.launchDate)
    }

    /// Electron apps whose accessibility switch Pluck turned on, per launch.
    private let accessibilitySwitches = AccessibilitySwitchMemory()

    /// The terminal window a capture was taken in (Terminal, iTerm2, Ghostty…), as `recognizeCapture`
    /// wants it, or nil when the window under it isn't a terminal's. Window bounds need no permission.
    private func terminalWindow(around url: URL) -> TerminalWindow? {
        guard let rect = captureRectangle(at: url),
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let window = windowUnder(rect, windows: list, excluding: ProcessInfo.processInfo.processIdentifier),
              TerminalCopy.isTerminal(NSRunningApplication(processIdentifier: window.pid)?.bundleIdentifier) else { return nil }
        // Scroll bars that always show take their width from the window's right side.
        return terminalWindowPlace(window: window.bounds, capture: rect, rightChrome: legacyScrollerWidth)
    }

    private enum CaptureError: LocalizedError {
        case failed, invalidTable
        var errorDescription: String? {
            switch self {
            case .failed: return "The screen capture could not be read."
            case .invalidTable: return "Could not convert this selection to a Markdown table."
            }
        }
    }

    @objc private func showHistory() { history.toggle() }

    private func makeHistoryWindow() -> HistoryWindowController {
        let window = HistoryWindowController(store: store, settings: settings)
        window.restore = { [weak self] entry in self?.restore(entry) ?? false }
        window.restoreOriginal = { [weak self] entry in self?.store.restoreOriginal(entry) ?? false }
        window.paste = { [weak self] app in self?.paste(into: app) }
        window.copyString = { [weak self] text in
            let item = NSPasteboardItem()
            item.setString(text, forType: .string)
            return self?.copyToClipboard(item) ?? false
        }
        window.showError = { [weak self] message in self?.showError(message) }
        window.resume = { [weak self] in
            guard let self, self.historyPaused else { return }
            self.toggleHistory()
        }
        window.copyKey = { [weak self] in self?.hotKeyCenter.registeredCombos[.copyText]?.display }
        return window
    }

    /// Brings `app` to the front and presses ⌘V in it once it's there. Without Accessibility, or
    /// without an app to go back to, the copy stays on the clipboard and a pop-up says so.
    private func paste(into target: NSRunningApplication?) {
        // No app to go back to (it quit, or Pluck itself was in front): just say it's copied.
        guard let app = target, !app.isTerminated else { showCopiedMessage(); return }
        app.activate(options: [])
        guard AXIsProcessTrusted() else { showCopiedMessage(); return }
        let clipboardVersion = NSPasteboard.general.changeCount
        // Paste as soon as the app is in front, rather than after a fixed delay; give up after 1.5 s.
        let deadline = Date().addingTimeInterval(1.5)
        func attempt() {
            guard NSPasteboard.general.changeCount == clipboardVersion else { return }
            guard !app.isTerminated else { showCopiedMessage(); return }
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
                if Date() < deadline {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { attempt() }
                } else {
                    showCopiedMessage()
                }
                return
            }
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else {
                showCopiedMessage(); return
            }
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.postToPid(app.processIdentifier)
            up.postToPid(app.processIdentifier)
        }
        attempt()
    }

    private func showCopiedMessage() {
        capturePointer = nil
        captureSelection = nil
        showCard(.card(for: .copied(accessibilityOff: !AXIsProcessTrusted())))
    }
    @objc private func toggleHistory() {
        historyPaused.toggle()
        UserDefaults.standard.set(historyPaused, forKey: "historyPaused")
        if historyPaused { store.stop() } else { store.start() }
        pauseItem?.title = historyPaused ? "Resume History" : "Pause History"
        glyph.update { $0.historyPaused = historyPaused }
        history.refresh()
    }
    private func restore(_ entry: ClipEntry) -> Bool {
        if entry.kind == .tooBig {
            showError("This copy was too big to keep in clipboard history, so it can't be pasted again.")
            return false
        }
        guard store.restore(entry) else { showError("Could not restore this entry to the clipboard."); return false }
        return true
    }
    /// Clear History from the menu: History opens with "Clear all N copies?" up.
    @objc private func clearHistory() {
        history.toggle(confirmClear: true)
    }
    @objc private func quit() { NSApp.terminate(nil) }
    private func showError(_ message: String) {
        showAlert("Pluck", message, style: .warning)
    }

    /// Every alert goes through here. Pluck is an accessory app, so without activating first the
    /// alert opens behind the front app and looks like a hang. Returns the index of the button chosen.
    @discardableResult
    private func showAlert(_ title: String, _ text: String, style: NSAlert.Style = .informational, buttons: [String] = ["OK"]) -> Int {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = style
        alert.messageText = title
        alert.informativeText = text
        for button in buttons { alert.addButton(withTitle: button) }
        return alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }
}

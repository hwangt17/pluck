import AppKit
import SwiftUI

// The welcome window, after ~/Pages/pluck/screens.html #onboarding: wake the hen, hello, Screen
// Recording (needed), Accessibility (optional), a practice pluck, and the keys to remember.
// `OnboardingFlow` decides what Continue does; the window controller polls the permissions.

enum OnboardingStep: Int, CaseIterable {
    case asleep = 1, hello, screen, accessibility, practice, done

    /// The progress bar's "1/3" … "3/3" on the three steps that ask for something.
    var progress: Int? {
        switch self {
        case .screen: return 1
        case .accessibility: return 2
        case .practice: return 3
        default: return nil
        }
    }
}

struct OnboardingFlow: Equatable {
    enum AccessibilityChoice: Equatable { case allow, notNow }

    var step: OnboardingStep = .asleep
    /// Opened again from "Fix access" when Screen Recording went missing: only the screen step.
    var repairOnly = false
    var accessibilityChoice: AccessibilityChoice = .allow
    /// Lines of the practice pluck, once it worked.
    var practiceLines: Int?

    /// Continue is on only when the step is done. Screen Recording is required; the practice can
    /// be skipped with its own link instead.
    func canContinue(screenAccess: Bool) -> Bool {
        switch step {
        case .asleep: return false
        case .screen: return screenAccess
        case .practice: return practiceLines != nil
        case .hello, .accessibility, .done: return true
        }
    }

    var showsBack: Bool { step.progress != nil && !repairOnly }

    /// The step after Continue; nil when the window should close (finished, or the repair is done).
    func next(screenAccess: Bool) -> OnboardingStep? {
        guard canContinue(screenAccess: screenAccess) || step == .asleep else { return step }
        if repairOnly && step == .screen { return nil }
        return OnboardingStep(rawValue: step.rawValue + 1)
    }

    /// The practice's Skip link.
    func skipped() -> OnboardingStep? { step == .practice ? .done : step }

    func back() -> OnboardingStep {
        guard showsBack else { return step }
        return OnboardingStep(rawValue: step.rawValue - 1) ?? step
    }

    /// "Quit & reopen Pluck" once the user went to System Settings and Pluck still can't see the
    /// screen: Screen Recording often only takes effect after a relaunch.
    static func offersRelaunch(openedSettings: Bool, screenAccess: Bool) -> Bool { openedSettings && !screenAccess }
}

/// Where the welcome window is, across launches (a relaunch for Screen Recording comes back to it).
final class OnboardingState {
    static let standard = OnboardingState()
    enum Key {
        static let done = "onboardingDone"
        static let step = "onboardingStep"
        static let resume = "onboardingResume"
    }

    let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var done: Bool {
        get { defaults.bool(forKey: Key.done) }
        set { defaults.set(newValue, forKey: Key.done) }
    }

    var savedStep: OnboardingStep {
        get { OnboardingStep(rawValue: defaults.integer(forKey: Key.step)) ?? .asleep }
        set { defaults.set(newValue.rawValue, forKey: Key.step) }
    }

    /// Set just before Pluck quits to reopen, so the next launch shows the window again.
    var resumeAfterRelaunch: Bool {
        get { defaults.bool(forKey: Key.resume) }
        set { defaults.set(newValue, forKey: Key.resume) }
    }

    /// Show at launch: the first launch, or coming back from our own relaunch.
    var showAtLaunch: Bool { !done || resumeAfterRelaunch }
}

// MARK: - Model and view

final class OnboardingViewModel: ObservableObject {
    @Published var flow = OnboardingFlow()
    @Published var screenAccess = false
    @Published var accessibility = false
    @Published var openedScreenSettings = false
    /// The hen is waking (step 1's bounce).
    @Published var waking = false
    @Published var copyKey: String?
    @Published var historyKey: String?
    /// The hen the menu bar shows (Settings → Menu bar icon), for the last step's row.
    @Published var menuBarIcon: MenuBarIcon = .face

    var onWake: () -> Void = {}
    var onContinue: () -> Void = {}
    var onBack: () -> Void = {}
    var onSkip: () -> Void = {}
    var onOpenScreenSettings: () -> Void = {}
    var onRelaunch: () -> Void = {}
    var onChoose: (OnboardingFlow.AccessibilityChoice) -> Void = { _ in }
    var onCaptureNow: () -> Void = {}
}

struct OnboardingView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: OnboardingViewModel

    static let size = CGSize(width: 330, height: 540)

    var body: some View {
        let p = PluckPalette.of(scheme)
        ZStack(alignment: .top) {
            p.canvas
            if model.flow.step == .asleep || model.flow.step == .hello { wedge(p) }
            VStack(alignment: .leading, spacing: 0) {
                switch model.flow.step {
                case .asleep: asleep(p)
                case .hello: hello(p)
                case .screen: screen(p)
                case .accessibility: accessibility(p)
                case .practice: practice(p)
                case .done: done(p)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 18)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    // MARK: Parts

    /// .wedge: a pale diagonal band behind the hen.
    private func wedge(_ p: PluckPalette) -> some View {
        Path { path in
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: Self.size.width, y: 0))
            path.addLine(to: CGPoint(x: Self.size.width, y: 250 * 0.62))
            path.addLine(to: CGPoint(x: 0, y: 250))
            path.closeSubpath()
        }
        .fill(p.chip.opacity(0.55))
        .frame(width: Self.size.width, height: 250)
    }

    private func title(_ text: String, _ p: PluckPalette) -> some View {
        Text(text).font(.system(size: 25, weight: .heavy)).tracking(-0.875).foregroundStyle(p.ink)
            .lineSpacing(-2).fixedSize(horizontal: false, vertical: true)
    }

    private func paragraph(_ text: String, _ p: PluckPalette) -> some View {
        Text(text).font(.system(size: 14)).foregroundStyle(p.muted).lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
    }

    private func continueButton(_ p: PluckPalette, title: String = "Continue") -> some View {
        let on = model.flow.canContinue(screenAccess: model.screenAccess)
        return Button(action: model.onContinue) { PluckButtonLabel(title: title, small: false, arrow: true) }
            .buttonStyle(.plain)
            .disabled(!on)
            .opacity(on ? 1 : 0.42)
            .keyboardShortcut(.defaultAction)
    }

    private func progress(_ p: PluckPalette) -> some View {
        let n = model.flow.step.progress ?? 0
        return HStack(spacing: 12) {
            Button(action: model.onBack) {
                Text("←").font(.system(size: 15)).foregroundStyle(p.ink)
                    .frame(width: 30, height: 30).background(Circle().fill(p.chip)).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(model.flow.showsBack ? 1 : 0)
            .accessibilityLabel("Back")
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(p.chip)
                    Capsule().fill(p.ink).frame(width: geo.size.width * CGFloat(n) / 3)
                }
            }
            .frame(height: 6)
            Text("\(n)/3").font(.system(size: 12)).foregroundStyle(p.muted)
        }
        .padding(.top, 22)
        .padding(.bottom, 6)
    }

    private func centered<V: View>(_ view: V) -> some View {
        HStack { Spacer(minLength: 0); view; Spacer(minLength: 0) }
    }

    // MARK: Steps

    private func asleep(_ p: PluckPalette) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            HenCharacter(mood: model.waking ? .happy : .sleep, width: 230)
                .offset(y: model.waking ? -14 : 0)
                .scaleEffect(model.waking ? 1.04 : 1)
            Text("z z z").font(.system(size: 15, weight: .heavy)).tracking(0.3).foregroundStyle(p.faint)
                .padding(.top, -6)
                .opacity(model.waking ? 0 : 1)
            Spacer(minLength: 0)
            title("Click to wake Pluck", p).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(perform: model.onWake)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func hello(_ p: PluckPalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            centered(HenCharacter(mood: .happy, width: 230))
            Spacer(minLength: 0)
            title("Hi! I’m Pluck.", p)
            paragraph("I copy text you can’t select: screenshots, videos, images, apps that won’t let you.", p)
            continueButton(p).padding(.top, 18)
        }
    }

    private func screen(_ p: PluckPalette) -> some View {
        let relaunch = OnboardingFlow.offersRelaunch(openedSettings: model.openedScreenSettings, screenAccess: model.screenAccess)
        return VStack(alignment: .leading, spacing: 0) {
            progress(p)
            centered(HenCharacter(width: 170))
            title("Let me see your screen", p)
            paragraph("Only the area you drag over, only when you press the key. Nothing leaves your Mac.", p)
            VStack(alignment: .leading, spacing: 0) {
                SettingRow(title: "Screen Recording", subtitle: nil) {
                    if model.screenAccess {
                        Pill(text: "✓ Allowed", foreground: p.ok, background: p.okSoft)
                    } else {
                        Pill(text: "Not yet", foreground: p.warn, background: p.warnSoft)
                    }
                }
                if !model.screenAccess {
                    Button(action: model.onOpenScreenSettings) {
                        Text("Open System Settings").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(p.accent))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 10)
                    if relaunch {
                        Text("Switched it on? macOS needs Pluck to reopen first.")
                            .font(.system(size: 12.5)).foregroundStyle(p.muted).padding(.top, 8)
                        Button(action: model.onRelaunch) {
                            Text("Quit & reopen Pluck").font(.system(size: 13, weight: .semibold)).foregroundStyle(p.ink)
                                .frame(maxWidth: .infinity).padding(.vertical, 7)
                                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(p.chip))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 6)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(p.card))
            .padding(.top, 12)
            Spacer(minLength: 8)
            continueButton(p, title: model.flow.repairOnly ? "Done" : "Continue")
        }
    }

    private func accessibility(_ p: PluckPalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            progress(p)
            centered(HenCharacter(mood: .up, width: 150))
            title("Want the exact text from apps?", p)
            paragraph("With Accessibility I copy an app’s real text instead of reading pixels, so code comes out right.", p)
            option(model.accessibility ? "✓ Accessibility is on" : "Yes, allow Accessibility", .allow, p).padding(.top, 4)
            option("Not now, pixels are fine", .notNow, p)
            Spacer(minLength: 8)
            continueButton(p)
        }
    }

    private func option(_ text: String, _ choice: OnboardingFlow.AccessibilityChoice, _ p: PluckPalette) -> some View {
        let on = model.flow.accessibilityChoice == choice
        return Button { model.onChoose(choice) } label: {
            Text(text).font(.system(size: 14.5, weight: .medium)).foregroundStyle(p.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 15).padding(.vertical, 13)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(p.card))
                .overlay { if on { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(p.accent, lineWidth: 2) } }
                .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func practice(_ p: PluckPalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            progress(p)
            HStack(spacing: 8) {
                title(model.copyKey == nil ? "Try it" : "Try it: press", p)
                if let key = model.copyKey { KeyCap(text: key) }
            }
            .padding(.top, 6)
            if model.copyKey == nil {
                paragraph("Copy Text has no key yet. Start one here, then drag over the text below.", p)
                SmallButton(title: "Copy text", action: model.onCaptureNow).padding(.top, 10)
            } else {
                paragraph("Then drag over the text below.", p)
            }
            Text("Pluck copies text out of\nanything you can see.")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(p.ink).lineSpacing(3)
                .padding(.horizontal, 3).padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(p.accent.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.accent, style: StrokeStyle(lineWidth: 2, dash: [5, 3])))
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(p.card))
                .padding(.top, 14)
            if let lines = model.flow.practiceLines {
                centered(HStack(spacing: 12) {
                    HenHead(mood: .happy, width: 38)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Plucked · first try!").font(.system(size: 13, weight: .semibold)).foregroundStyle(p.eyebrow)
                        Text(linesText(lines)).font(.system(size: 22, weight: .heavy)).tracking(-0.88).foregroundStyle(p.ink)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(p.card)))
                .padding(.top, 16)
            }
            Spacer(minLength: 8)
            if model.flow.practiceLines == nil {
                HStack {
                    Spacer()
                    Button("Skip", action: model.onSkip).buttonStyle(.plain)
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(p.muted)
                    Spacer()
                }
                .padding(.bottom, 10)
            }
            continueButton(p)
        }
    }

    private func done(_ p: PluckPalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            centered(HenCharacter(mood: .happy, width: 170)).padding(.top, 12)
            title("You’re all set!", p)
            paragraph("I live in your menu bar. Here’s what to press:", p)
            CardList {
                SettingRow(title: "Copy text", subtitle: nil) { KeyCap(text: model.copyKey ?? "Set key", dimmed: model.copyKey == nil) }
                SettingRow(title: "History", subtitle: nil) { KeyCap(text: model.historyKey ?? "Set key", dimmed: model.historyKey == nil) }
                SettingRow(title: "Menu bar", subtitle: nil) { GlyphView(frame: GlyphFrame(.idle), size: 18, color: p.ink, style: model.menuBarIcon) }
            }
            .padding(.top, 12)
            Spacer(minLength: 8)
            continueButton(p, title: "Start plucking")
        }
    }
}

// MARK: - Window

/// Shows the welcome window and keeps its permission checks live (every second).
final class OnboardingController: NSObject, NSWindowDelegate {
    var copyKey: () -> String? = { nil }
    var historyKey: () -> String? = { nil }
    var menuBarIcon: () -> MenuBarIcon = { .face }
    /// Starts a Copy Text capture (the practice step's button when ⌥C is unset).
    var captureText: () -> Void = {}
    /// The screen step was finished: Pluck's glyph and panel should look again.
    var accessChanged: () -> Void = {}

    private let permissions: PermissionCenter
    private let state: OnboardingState
    private let model = OnboardingViewModel()
    private var window: NSWindow?
    private var poll: Timer?
    private var finished = false

    init(permissions: PermissionCenter, state: OnboardingState) {
        self.permissions = permissions
        self.state = state
        super.init()
        wire()
    }

    var isVisible: Bool { window?.isVisible == true }
    /// The practice step is showing: a capture there counts as the first pluck.
    var isPracticing: Bool { isVisible && model.flow.step == .practice }

    /// `repair`: only the Screen Recording step (from the panel's "Fix access").
    func show(at step: OnboardingStep? = nil, repair: Bool = false) {
        finished = false
        var flow = OnboardingFlow()
        flow.repairOnly = repair
        flow.step = repair ? .screen : step ?? state.savedStep
        model.flow = flow
        model.waking = false
        model.openedScreenSettings = false
        state.resumeAfterRelaunch = false
        refresh()
        let window = self.window ?? makeWindow()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        startPolling()
    }

    /// A capture finished while the practice step was up.
    func practiceSucceeded(lines: Int) {
        guard isPracticing else { return }
        model.flow.practiceLines = max(1, lines)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: OnboardingView.size),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.title = "Welcome to Pluck"
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        // Stays visible next to System Settings while you switch permissions on.
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        // Pluck sets this window's size itself. Without this, SwiftUI and the window keep resizing each
        // other and AppKit aborts the app (crash 3 Dec 18:17, NSWindow _postWindowNeedsUpdateConstraints).
        let host = NSHostingView(rootView: OnboardingView(model: model))
        host.sizingOptions = []
        window.contentView = host
        window.delegate = self
        window.center()
        self.window = window
        return window
    }

    func windowWillClose(_ notification: Notification) {
        poll?.invalidate()
        poll = nil
        // Closed early: don't show it at every launch. "Show Welcome…" in the menu brings it back.
        if !finished { state.done = true }
    }

    private func refresh() {
        model.screenAccess = permissions.isGranted(.screenRecording)
        model.accessibility = permissions.isGranted(.accessibility)
        model.copyKey = copyKey()
        model.historyKey = historyKey()
        let icon = menuBarIcon()
        if model.menuBarIcon != icon { model.menuBarIcon = icon }
    }

    private func startPolling() {
        guard poll == nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let screen = self.permissions.isGranted(.screenRecording)
            let ax = self.permissions.isGranted(.accessibility)
            if screen != self.model.screenAccess {
                self.model.screenAccess = screen
                self.accessChanged()
            }
            if ax != self.model.accessibility { self.model.accessibility = ax }
        }
        RunLoop.main.add(timer, forMode: .common)
        poll = timer
    }

    private func go(to step: OnboardingStep?) {
        guard let step else { finish(); return }
        model.flow.step = step
        if !model.flow.repairOnly { state.savedStep = step }
        refresh()
    }

    private func finish() {
        finished = true
        if !model.flow.repairOnly {
            state.done = true
            state.savedStep = .asleep
        }
        window?.close()
    }

    private func wire() {
        model.onWake = { [weak self] in
            guard let self, !self.model.waking else { return }
            let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            withAnimation(reduce ? nil : .spring(response: 0.28, dampingFraction: 0.45)) { self.model.waking = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + (reduce ? 0.2 : 0.7)) { self.go(to: .hello) }
        }
        model.onContinue = { [weak self] in
            guard let self else { return }
            if self.model.flow.step == .done { self.finish(); return }
            self.go(to: self.model.flow.next(screenAccess: self.model.screenAccess))
        }
        model.onBack = { [weak self] in
            guard let self else { return }
            self.go(to: self.model.flow.back())
        }
        model.onSkip = { [weak self] in
            guard let self else { return }
            self.go(to: self.model.flow.skipped())
        }
        model.onOpenScreenSettings = { [weak self] in
            guard let self else { return }
            // macOS's own prompt once (it also adds Pluck to the list), then the Privacy pane.
            if !self.permissions.askSystem(.screenRecording) { self.permissions.openSettings(.screenRecording) }
            self.model.openedScreenSettings = true
        }
        model.onRelaunch = { [weak self] in
            guard let self else { return }
            self.state.savedStep = self.model.flow.repairOnly ? .screen : self.model.flow.step
            self.state.resumeAfterRelaunch = true
            // A moment for the button press to show, then quit and come back.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { relaunchPluck() }
        }
        model.onChoose = { [weak self] choice in
            guard let self else { return }
            self.model.flow.accessibilityChoice = choice
            if choice == .allow, !self.model.accessibility {
                if !self.permissions.askSystem(.accessibility) { self.permissions.openSettings(.accessibility) }
            }
        }
        model.onCaptureNow = { [weak self] in self?.captureText() }
    }
}

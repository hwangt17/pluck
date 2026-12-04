import AppKit
import SwiftUI

// The Settings window's content, after ~/Pages/pluck/screens.html #settings: tabs under the
// traffic lights, a big title, grouped white cards with grey titles and one-line footnotes.
// The window controller fills the model and handles the actions.

struct IgnoredApp: Equatable, Identifiable {
    var bundleID: String
    var name: String
    var id: String { bundleID }
}

final class SettingsViewModel: ObservableObject {
    @Published var tab: SettingsTab = .general
    /// False while the window is closed (it's kept), so the About hen stops moving.
    @Published var windowOpen = true

    // General
    @Published var openAtLogin = false
    @Published var loginNeedsApproval = false
    @Published var showPopup = true
    @Published var playSound = true
    @Published var fixTerminalCopies = true
    @Published var exactTextSwitches = true
    @Published var keepAccuracyLog = false
    @Published var menuBarIcon: MenuBarIcon = .face
    @Published var sound: PluckSound = .copyDefault
    @Published var imageSound: PluckSound = .camera
    @Published var appearance: AppAppearance = .system

    // Shortcuts
    @Published var keys: [ShortcutAction: String] = [:]
    @Published var recording: ShortcutAction?
    /// A refused key under its row: (action, why).
    @Published var refusal: (action: ShortcutAction, message: String)?
    /// An app-level clash waiting for "Use it anyway" / "Keep …".
    @Published var pending: (action: ShortcutAction, combo: KeyCombo, message: String)?
    /// Pluck keys an enabled macOS screenshot shortcut takes first, with what to say under each.
    @Published var screenshotClashes: [ShortcutAction: String] = [:]

    // History
    @Published var saving = true
    @Published var keepDays = 0
    @Published var imageBudgetMB = 200
    @Published var ignoredApps: [IgnoredApp] = []
    @Published var skipUniversalClipboard = false
    @Published var historyCount = 0
    @Published var confirmingClear = false

    // Permissions
    @Published var status: [Permission: PermissionStatus] = [:]
    /// The Show me card for this permission.
    @Published var showingSteps: Permission?

    var version = "1.0"
    var copyright = "© 2026"

    // Actions (set by the window controller).
    var onTab: (SettingsTab) -> Void = { _ in }
    var onOpenAtLogin: () -> Void = {}
    var onOpenLoginItems: () -> Void = {}
    var onShowPopup: () -> Void = {}
    var onPlaySound: () -> Void = {}
    var onFixTerminalCopies: () -> Void = {}
    var onExactTextSwitches: () -> Void = {}
    var onKeepAccuracyLog: () -> Void = {}
    var onShowAccuracyLog: () -> Void = {}
    var onMenuBarIcon: (MenuBarIcon) -> Void = { _ in }
    var onSound: (PluckSound) -> Void = { _ in }
    var onImageSound: (PluckSound) -> Void = { _ in }
    var onAppearance: (AppAppearance) -> Void = { _ in }
    var onRecord: (ShortcutAction) -> Void = { _ in }
    var onUseAnyway: () -> Void = {}
    var onKeepOld: () -> Void = {}
    var onOpenKeyboardShortcuts: () -> Void = {}
    var onSaving: () -> Void = {}
    var onKeepDays: (Int) -> Void = { _ in }
    var onImageBudget: (Int) -> Void = { _ in }
    var onRemoveApp: (String) -> Void = { _ in }
    var onAddApp: () -> Void = {}
    var onSkipUniversal: () -> Void = {}
    var onClear: () -> Void = {}
    var onConfirmClear: () -> Void = {}
    var onCancelClear: () -> Void = {}
    var onOpenSettings: (Permission) -> Void = { _ in }
    var onShowSteps: (Permission?) -> Void = { _ in }
    var onRelaunch: () -> Void = {}
}

struct SettingsView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var model: SettingsViewModel
    /// The live window scrolls the tab when its height is capped to a small screen. Off when the
    /// window measures its content (`fitToContent`) and in `--render-screens`.
    var scrolls = false

    static let width: CGFloat = 600

    var body: some View {
        let p = PluckPalette.of(scheme)
        VStack(spacing: 0) {
            tabs(p)
            if scrolls {
                ScrollView(.vertical) { page(p) }
                    .scrollBounceBehavior(.basedOnSize)
            } else {
                page(p)
            }
        }
        .frame(width: Self.width)
        .frame(maxHeight: scrolls ? .infinity : nil, alignment: .top)
        .background(p.canvas)
        .overlay {
            if model.confirmingClear {
                ConfirmOverlay(onCancel: model.onCancelClear) {
                    ClearConfirmView(count: model.historyCount, onClear: model.onConfirmClear, onCancel: model.onCancelClear)
                }
            } else if let permission = model.showingSteps {
                ConfirmOverlay(onCancel: { model.onShowSteps(nil) }) { StepsCard(permission: permission, model: model) }
            }
        }
    }

    /// The tab's title and content, under the tab bar.
    private func page(_ p: PluckPalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // About leads with the hen and Pluck's name instead.
            if model.tab != .about {
                Text(model.tab.title).font(.system(size: 30, weight: .heavy)).tracking(-1.2).foregroundStyle(p.ink)
                    .padding(.top, 6)
            }
            switch model.tab {
            case .general: general(p)
            case .shortcuts: shortcuts(p)
            case .history: history(p)
            case .permissions: permissions(p)
            case .about: about(p)
            }
        }
        .padding(.horizontal, 26)
        .padding(.top, 6)
        .padding(.bottom, 16)
    }

    // MARK: Tabs

    private func tabs(_ p: PluckPalette) -> some View {
        HStack(spacing: 4) {
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                let on = model.tab == tab
                Button { model.onTab(tab) } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.symbol).font(.system(size: 17, weight: .regular)).frame(height: 22)
                        Text(tab.title).font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(on ? p.eyebrow : p.muted)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(minWidth: 66)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(on ? p.soft : Color.clear))
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.top, 36)
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
    }

    // MARK: General

    private func general(_ p: PluckPalette) -> some View {
        VStack(spacing: 0) {
            GroupTitle(text: "Pluck")
            CardList {
                SettingRow(title: "Open at login", subtitle: model.loginNeedsApproval ? "Allow Pluck in System Settings → General → Login Items" : nil) {
                    if model.loginNeedsApproval { SmallButton(title: "Open", ghost: true, action: model.onOpenLoginItems) }
                    PluckToggle(isOn: model.openAtLogin, action: model.onOpenAtLogin)
                }
                SettingRow(title: "Show the “Plucked” pop-up", subtitle: "By the pointer after each copy; problems always show") {
                    PluckToggle(isOn: model.showPopup, action: model.onShowPopup)
                }
                // The switch covers both sounds; each has its own row and menu, greyed out while the
                // sound is off. Choosing one plays it.
                SettingRow(title: "Play a sound", subtitle: nil) {
                    PluckToggle(isOn: model.playSound, action: model.onPlaySound)
                }
                SettingRow(title: "Copy sound", subtitle: nil) {
                    ChipMenu(options: PluckSound.available.map { (title: $0.title, value: $0) }, selected: model.sound, onSelect: model.onSound)
                        .accessibilityLabel("Copy sound: \(model.sound.title)")
                }
                .disabled(!model.playSound)
                .opacity(model.playSound ? 1 : 0.45)
                SettingRow(title: "Image capture sound", subtitle: nil) {
                    ChipMenu(options: PluckSound.forImages.map { (title: $0.title, value: $0) }, selected: model.imageSound, onSelect: model.onImageSound)
                        .accessibilityLabel("Image capture sound: \(model.imageSound.title)")
                }
                .disabled(!model.playSound)
                .opacity(model.playSound ? 1 : 0.45)
                SettingRow(title: "Appearance", subtitle: nil) {
                    SegmentedChoice(options: AppAppearance.allCases.map { (title: $0.title, value: $0) },
                                    selected: model.appearance, onSelect: model.onAppearance)
                        .accessibilityLabel("Appearance")
                }
                SettingRow(title: "Menu bar icon", subtitle: nil) {
                    MenuBarIconPicker(selected: model.menuBarIcon, onSelect: model.onMenuBarIcon)
                }
            }
            GroupTitle(text: "Copying")
            CardList {
                SettingRow(title: "Fix copies from the terminal", subtitle: "Terminal, iTerm, Ghostty, Warp, kitty and more") {
                    PluckToggle(isOn: model.fixTerminalCopies, action: model.onFixTerminalCopies)
                }
            }
            Footnote(text: terminalFixFootnote)
            GroupTitle(text: "Accuracy")
            CardList {
                SettingRow(title: "Exact text from Slack, Discord and Notion", subtitle: "Turns on their accessibility support; they can run a little slower") {
                    PluckToggle(isOn: model.exactTextSwitches, action: model.onExactTextSwitches)
                }
                SettingRow(title: "Keep an accuracy log (local only)", subtitle: "Each ⌥C’s capture and both readings") {
                    PluckToggle(isOn: model.keepAccuracyLog, action: model.onKeepAccuracyLog)
                }
                if model.keepAccuracyLog {
                    SettingRow(title: "Show accuracy log", subtitle: nil) {
                        SmallButton(title: "Show", ghost: true, action: model.onShowAccuracyLog)
                    }
                }
            }
            Footnote(text: accuracyLogFootnote)
        }
    }

    // MARK: Shortcuts

    private func shortcuts(_ p: PluckPalette) -> some View {
        let capture = ShortcutAction.allCases.filter { $0 != .openHistory && $0 != .quickLook }
        return VStack(spacing: 0) {
            GroupTitle(text: "Capture")
            CardList {
                ForEach(capture, id: \.self) { action in shortcutRow(action, p) }
            }
            Footnote(text: shortcutFootnote)
            GroupTitle(text: "History")
            CardList {
                shortcutRow(.openHistory, p)
                shortcutRow(.quickLook, p)
            }
            Footnote(text: "Click a shortcut, then press the new keys. Esc cancels, ⌫ removes it.")
        }
    }

    private func shortcutRow(_ action: ShortcutAction, _ p: PluckPalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingRow(title: action.settingsTitle, subtitle: action.settingsSubtitle(keys: model.keys)) { recorder(action, p) }
            if let refusal = model.refusal, refusal.action == action {
                Text(refusal.message)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(scheme == .dark ? Color(hex: 0xFF7A6B) : Color(hex: 0xC8321E))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            if let pending = model.pending, pending.action == action {
                let message = pending.message
                let old = model.keys[action]
                WarnBox(lead: Self.splitLead(message).lead, text: Self.splitLead(message).rest) {
                    SmallButton(title: "Use it anyway", ghost: true, action: model.onUseAnyway)
                    SmallButton(title: old.map { "Keep " + $0 } ?? "Keep no key", action: model.onKeepOld)
                }
                .padding(.top, 10)
            } else if let message = model.screenshotClashes[action] {
                let note = Self.splitLead(message)
                WarnBox(lead: note.lead, text: note.rest) {
                    SmallButton(title: "Open Keyboard Shortcuts", ghost: true, action: model.onOpenKeyboardShortcuts)
                }
                .padding(.top, 10)
            }
        }
    }

    /// "⇧⌘V: Paste and Match Style in …" → "⇧⌘V:" bold, the rest plain; "⌥X types …" → "⌥X" bold.
    static func splitLead(_ message: String) -> (lead: String, rest: String) {
        // "macOS uses ⇧⌘4 for its own screenshots. Turn those off …": the first sentence is the lead.
        if message.hasPrefix("macOS uses "), let stop = message.range(of: ". ") {
            return (String(message[..<stop.lowerBound]) + ".", String(message[stop.upperBound...]))
        }
        if let colon = message.range(of: ": ") {
            return (String(message[..<colon.lowerBound]) + ":", String(message[colon.upperBound...]))
        }
        guard let space = message.firstIndex(of: " ") else { return (message, "") }
        return (String(message[..<space]), String(message[message.index(after: space)...]))
    }

    @ViewBuilder private func recorder(_ action: ShortcutAction, _ p: PluckPalette) -> some View {
        let recording = model.recording == action
        Button { model.onRecord(action) } label: {
            if recording || model.pending?.action == action {
                Text(recording ? "Type a shortcut…" : model.pending?.combo.display ?? "")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(p.eyebrow)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(p.accent, style: StrokeStyle(lineWidth: 2, dash: [4, 3])))
            } else if let key = model.keys[action] {
                KeyCap(text: key)
            } else {
                KeyCap(text: "Set key", dimmed: true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(recording ? "Recording a shortcut for \(action.settingsTitle)" : "\(action.settingsTitle): \(model.keys[action] ?? "no shortcut")")
    }

    // MARK: History

    private func history(_ p: PluckPalette) -> some View {
        VStack(spacing: 0) {
            GroupTitle(text: "Saving")
            CardList {
                SettingRow(title: "Save what I copy", subtitle: "Every app, not just Pluck") {
                    PluckToggle(isOn: model.saving, action: model.onSaving)
                }
                SettingRow(title: "Keep copies for", subtitle: nil) {
                    ChipMenu(options: choices(keepDayChoices, including: model.keepDays) { "\($0) days" }, selected: model.keepDays, onSelect: model.onKeepDays)
                }
                SettingRow(title: "Space for images", subtitle: "Text always keeps its own room") {
                    ChipMenu(options: choices(imageBudgetChoices, including: model.imageBudgetMB) { "\($0) MB" }, selected: model.imageBudgetMB, onSelect: model.onImageBudget)
                }
            }
            Footnote(text: "Big images never push text out. When images run out of room, the oldest image goes first.")
            GroupTitle(text: "Never save from")
            CardList {
                FlowChips(apps: model.ignoredApps, onRemove: model.onRemoveApp, onAdd: model.onAddApp)
                SettingRow(title: "Skip copies from my iPhone", subtitle: "Universal Clipboard") {
                    PluckToggle(isOn: model.skipUniversalClipboard, action: model.onSkipUniversal)
                }
            }
            CardList {
                Button(action: model.onClear) {
                    Text("Clear history…").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(p.accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 16)
        }
    }

    // MARK: Permissions

    private func permissions(_ p: PluckPalette) -> some View {
        VStack(spacing: 0) {
            GroupTitle(text: "Needed")
            CardList { permissionRow(.screenRecording, subtitle: "Lets Pluck read the area you drag over", p) }
            Footnote(text: "Pluck only looks at the area you choose, only when you press the key. Nothing leaves your Mac.")
            GroupTitle(text: "Optional")
            CardList { permissionRow(.accessibility, subtitle: "Exact text from apps, and pasting for you", p) }
            Footnote(text: "Without Accessibility, Pluck still works: it reads pixels, and pastes become “copied, press ⌘V”.")
        }
    }

    private func permissionRow(_ permission: Permission, subtitle: String, _ p: PluckPalette) -> some View {
        let status = model.status[permission] ?? .notAllowed
        return VStack(alignment: .leading, spacing: 0) {
            SettingRow(title: permission.title, subtitle: subtitle) {
                switch status {
                case .allowed: Pill(text: status.pill, foreground: p.ok, background: p.okSoft)
                case .notAllowed, .needsReset: Pill(text: status.pill, foreground: p.warn, background: p.warnSoft)
                }
            }
            if let advice = PermissionAdvice.make(permission, status) {
                WarnBox(lead: advice.lead, text: advice.text) {
                    ForEach(Array(advice.buttons.enumerated()), id: \.offset) { index, button in
                        switch button {
                        case .openSettings:
                            SmallButton(title: "Open \(permission.title) settings", ghost: index > 0) { model.onOpenSettings(permission) }
                        case .showMe:
                            SmallButton(title: "Show me", ghost: true) { model.onShowSteps(permission) }
                        case .relaunch:
                            SmallButton(title: "Quit & reopen", ghost: true, action: model.onRelaunch)
                        }
                    }
                }
                .padding(.top, 10)
            }
        }
    }

    // MARK: About

    /// A native About page: Plucky large in the middle, what Pluck is in two sentences, three things
    /// it's good at, then the small print. The keys live in Shortcuts; only ⌥C (or whatever it is now)
    /// is mentioned, because that's how you start.
    private func about(_ p: PluckPalette) -> some View {
        VStack(spacing: 0) {
            IdleHen(width: 150, active: model.windowOpen)
                .padding(.top, 6)
            Text("Pluck").font(.system(size: 30, weight: .heavy)).tracking(-1.2).foregroundStyle(p.ink)
                .padding(.top, 8)
            Text("Version \(model.version)").font(.system(size: 12.5, weight: .medium)).foregroundStyle(p.muted)
                .padding(.top, 1)
            Text(aboutLede)
                .font(.system(size: 14.5)).foregroundStyle(p.ink.opacity(0.86))
                .lineSpacing(3)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440)
                .padding(.top, 18)
            VStack(alignment: .leading, spacing: 13) {
                ForEach(Self.goodAt, id: \.lead) { point in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: point.symbol)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(p.accent)
                            .frame(width: 20)
                        (Text(point.lead).fontWeight(.semibold).foregroundColor(p.ink) + Text("  " + point.detail).foregroundColor(p.muted))
                            .font(.system(size: 13.5))
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(p.card))
            .padding(.top, 24)
            HStack(spacing: 8) {
                Text(model.copyright)
                Text("·").foregroundStyle(p.faint)
                aboutLink("GitHub", url: Self.repository)
                Text("·").foregroundStyle(p.faint)
                aboutLink("Sound credits", url: Self.soundCredits)
            }
            .font(.system(size: 12.5))
            .foregroundStyle(p.muted)
            .padding(.top, 20)
        }
        .frame(maxWidth: .infinity)
    }

    /// What Pluck is and how to start, with the copy key as it's set now.
    private var aboutLede: String {
        let start = model.keys[.copyText].map { "Press \($0) and drag over it." } ?? "Give it a key in Shortcuts, then drag over it."
        return "Pluck copies the text you can see, from any app, image or terminal. \(start) "
            + "It reads the pixels, or takes the app’s own text when that matches what’s on screen."
    }

    // A plain button, not Link: --render-screens' ImageRenderer can't draw Link.
    private func aboutLink(_ title: String, url: URL) -> some View {
        Button { NSWorkspace.shared.open(url) } label: {
            Text(title).fontWeight(.semibold).foregroundStyle(PluckPalette.of(scheme).eyebrow)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isLink)
        .accessibilityHint(url.absoluteString)
    }

    static let repository = URL(string: "https://github.com/hwangt17/pluck")!
    /// Where the bundled Freesound recordings are credited (Resources/Sounds/CREDITS.md).
    static let soundCredits = URL(string: "https://github.com/hwangt17/pluck/blob/main/Resources/Sounds/CREDITS.md")!

    /// About's three lines: what Pluck is good at, one line each.
    static let goodAt: [(symbol: String, lead: String, detail: String)] = [
        ("text.viewfinder", "Text you can’t select.", "Screenshots, video frames, PDFs, locked apps."),
        ("terminal", "Clean terminal copies.", "⌘C unwraps lines, even from Claude Code."),
        ("lock", "Stays on this Mac.", "Your history is kept here. Nothing goes online.")
    ]
}

/// Plucky in full on the About page: she breathes (a slow 2 % rise from her feet) and blinks every
/// few seconds; clicked, she smiles. Still under Reduce Motion and in `--render-screens`. Her own
/// state, never the model's, so the window isn't re-measured as she moves.
struct IdleHen: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pluckStill) private var still
    var width: CGFloat
    var active = true
    @State private var mood: HenMood = .normal
    @State private var breathing = false

    var body: some View {
        let moving = active && !reduceMotion && !still
        HenCharacter(mood: mood, width: width)
            .scaleEffect(x: 1, y: breathing ? 1.02 : 1, anchor: .bottom)
            .contentShape(Rectangle())
            .onTapGesture {
                guard moving else { return }
                mood = .happy
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { if mood == .happy { mood = .normal } }
            }
            .task(id: moving) {
                guard moving else { withAnimation(.easeOut(duration: 0.2)) { breathing = false }; mood = .normal; return }
                withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { breathing = true }
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64.random(in: 2_600_000_000...5_200_000_000))
                    guard !Task.isCancelled, mood == .normal else { continue }
                    mood = .sleep
                    try? await Task.sleep(nanoseconds: 140_000_000)
                    if mood == .sleep { mood = .normal }
                }
            }
            .accessibilityHidden(true)
    }
}

/// Menu bar icon: the three hens as small menu bar swatches (drawn by the menu bar's own code), each
/// with its name; the chosen one is ringed in orange.
struct MenuBarIconPicker: View {
    @Environment(\.colorScheme) private var scheme
    var selected: MenuBarIcon
    var onSelect: (MenuBarIcon) -> Void

    var body: some View {
        let p = PluckPalette.of(scheme)
        HStack(spacing: 6) {
            ForEach(MenuBarIcon.allCases) { icon in
                let on = icon == selected
                Button { onSelect(icon) } label: {
                    VStack(spacing: 2) {
                        GlyphView(frame: GlyphFrame(.idle), size: 18, color: p.ink, style: icon)
                            .frame(width: 44, height: 24)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(p.chip))
                        Text(icon.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(on ? p.eyebrow : p.muted)
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(on ? p.soft : Color.clear))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(on ? p.accent : Color.clear, lineWidth: 1.5))
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(icon.title) menu bar icon")
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

/// A small segmented control (System | Light | Dark): grey track, the chosen segment raised on a
/// card-coloured thumb. Drawn, not NSSegmentedControl, so `--render-screens` shows it.
struct SegmentedChoice<Value: Hashable>: View {
    @Environment(\.colorScheme) private var scheme
    var options: [(title: String, value: Value)]
    var selected: Value
    var onSelect: (Value) -> Void

    var body: some View {
        let p = PluckPalette.of(scheme)
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let on = option.value == selected
                Button { onSelect(option.value) } label: {
                    Text(option.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(on ? p.ink : p.muted)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .frame(minWidth: 52)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(scheme == .dark ? Color(hex: 0x5A5A5E) : p.card)
                                    .shadow(color: .black.opacity(scheme == .dark ? 0.3 : 0.12), radius: 1, y: 0.5)
                            }
                        }
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(p.chip))
    }
}

/// "Never save from": app chips with an ×, then "+ Add app".
struct FlowChips: View {
    @Environment(\.colorScheme) private var scheme
    var apps: [IgnoredApp]
    var onRemove: (String) -> Void
    var onAdd: () -> Void

    var body: some View {
        let p = PluckPalette.of(scheme)
        FlowLayout(spacing: 6) {
            ForEach(apps) { app in
                HStack(spacing: 6) {
                    Text(app.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.muted).lineLimit(1)
                    Button { onRemove(app.bundleID) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(p.faint)
                            .frame(width: 14, height: 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop ignoring \(app.name)")
                }
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .padding(.vertical, 5)
                .background(Capsule().fill(p.chip))
            }
            Button(action: onAdd) {
                Text("+ Add app").font(.system(size: 13, weight: .semibold)).foregroundStyle(p.eyebrow)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(p.soft))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

/// Lays children out in rows, wrapping when a row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += row + spacing; row = 0 }
            x += size.width + spacing
            widest = max(widest, x - spacing)
            row = max(row, size.height)
        }
        return CGSize(width: proposal.width ?? widest, height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += row + spacing; row = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            row = max(row, size.height)
        }
    }
}

/// Show me: the three reset steps.
struct StepsCard: View {
    @Environment(\.colorScheme) private var scheme
    var permission: Permission
    @ObservedObject var model: SettingsViewModel

    var body: some View {
        let p = PluckPalette.of(scheme)
        VStack(alignment: .leading, spacing: 0) {
            Text("Reset \(permission.title)").font(.system(size: 22, weight: .heavy)).tracking(-0.88).foregroundStyle(p.ink)
            Text("Takes a minute. Pluck notices by itself when it’s back.").font(.system(size: 13.5)).foregroundStyle(p.muted).padding(.top, 4)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(PermissionAdvice.resetSteps(permission).enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1)").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 20, height: 20).background(Circle().fill(p.accent))
                        Text(step).font(.system(size: 14)).foregroundStyle(p.ink).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(p.card))
            .padding(.top, 14)
            HStack(spacing: 8) {
                SmallButton(title: "Open \(permission.title) settings") { model.onOpenSettings(permission) }
                SmallButton(title: "Done", ghost: true) { model.onShowSteps(nil) }
            }
            .padding(.top, 16)
        }
        .padding(22)
        .frame(width: 380)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.canvas))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12), lineWidth: 0.5))
        .compositingGroup()
        .shadow(color: .black.opacity(scheme == .dark ? 0.6 : 0.28), radius: 30, y: 16)
    }
}

import AppKit
import SwiftUI

// Developer mode: `Pluck --render-screens <dir> [--dark]` draws the menu panel, every pop-up card,
// the menu bar glyph in each state and the app icon to PNGs, with sample data, then exits. It runs
// before anything else in main(): no history folder, no UserDefaults, no hot keys, no pasteboard.
enum ScreenRenderer {
    /// Handles the render flags; returns false when there are none.
    static func handle(_ arguments: [String]) -> Bool {
        guard let flag = arguments.firstIndex(of: "--render-screens"), flag + 1 < arguments.count else { return false }
        let dir = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let schemes: [ColorScheme] = arguments.contains("--dark") ? [.dark] : arguments.contains("--light") ? [.light] : [.light, .dark]
        // `--only history` draws just the files whose names start with "history".
        if let index = arguments.firstIndex(of: "--only"), index + 1 < arguments.count { only = arguments[index + 1] }
        MainActor.assumeIsolated {
            for scheme in schemes {
                renderScreens(scheme, to: dir)
                renderHistory(scheme, to: dir)
                renderQuickLook(scheme, to: dir)
                renderSettings(scheme, to: dir)
                renderOnboarding(scheme, to: dir)
            }
            if only == nil || only == "glyph" { renderGlyphs(to: dir) }
            if only == nil || only == "icon" { renderIcon(to: dir) }
        }
        return true
    }

    // MARK: Sample data

    static func sampleKeys() -> [ShortcutAction: String] {
        var keys = [ShortcutAction: String]()
        for action in ShortcutAction.allCases { keys[action] = action.defaultCombo?.display }
        return keys
    }

    static func samplePanel(paused: Bool = false, access: Bool = true, empty: Bool = false, count: Int = RecentCard.limit) -> PanelModel {
        let now = Date()
        let recent = recentCards(Array(sampleRecent(now: now).prefix(count)), now: now)
        return PanelModel(historyPaused: paused, screenAccess: access, recent: empty ? [] : recent,
                          historyCount: empty ? 0 : 214, todayCount: empty ? 0 : 38, keys: sampleKeys())
    }

    /// The panel's recent copies, newest first: prose, a terminal command, a table, an image and a note.
    static func sampleRecent(now: Date = Date()) -> [ClipEntry] {
        func entry(_ preview: String, ago: TimeInterval, kind: ClipKind = .text, types: [String] = ["public.utf8-plain-text"],
                   app: (String, String), capture: CaptureInfo?, id: String) -> ClipEntry {
            ClipEntry(id: UUID(uuidString: id)!, date: now.addingTimeInterval(-ago), kind: kind, preview: preview, key: id,
                      byteCount: preview.utf8.count, types: [types], inlineItems: nil,
                      source: ClipSource(bundleID: app.0, name: app.1), capture: capture)
        }
        let text = "The quarterly report shows revenue grew 18% while costs stayed flat across all three regions.\nNorth: 21%\nSouth: 16%\nWest: 17%"
        return [
            entry(text, ago: 20, app: ("com.apple.Safari", "Safari"), capture: CaptureInfo(mode: .text, exact: true, lines: 4),
                  id: "00000000-0000-0000-0000-000000000001"),
            entry("cd ~/projects/site\nnpm install --save-dev prettier\nnpm run build -- --watch", ago: 4 * 60,
                  app: ("com.apple.Terminal", "Terminal"), capture: CaptureInfo(mode: .terminal, exact: true, monospaced: true, lines: 3),
                  id: "00000000-0000-0000-0000-000000000002"),
            entry("Region\tQ3 revenue\tGrowth\nNorth\t4.2M\t21%\nSouth\t3.1M\t16%\nWest\t2.7M\t17%\nEast\t1.9M\t12%", ago: 14 * 60,
                  types: ["public.utf8-plain-text", tabularType.rawValue], app: ("com.apple.iWork.Numbers", "Numbers"),
                  capture: CaptureInfo(mode: .table, exact: false, rows: 5, columns: 3), id: "00000000-0000-0000-0000-000000000003"),
            entry("Image", ago: 3600, kind: .image, types: ["public.png"], app: ("com.apple.Safari", "Safari"),
                  capture: CaptureInfo(mode: .image, exact: nil, width: 1280, height: 720), id: "00000000-0000-0000-0000-000000000004"),
            entry("Meeting moved to Thursday 3pm, same room.", ago: 2 * 3600, app: ("com.apple.Notes", "Notes"), capture: nil,
                  id: "00000000-0000-0000-0000-000000000005")
        ]
    }

    static let sampleReports: [(String, PluckReport)] = [
        ("reading", .reading(table: true)),
        ("exact", .text(lines: 4, exact: true, codeLike: false, app: "Safari")),
        ("pixels-code", .text(lines: 12, exact: false, codeLike: true, app: "Terminal")),
        ("pixels-plain", .text(lines: 3, exact: false, codeLike: false, app: "Preview")),
        ("table", .table(rows: 5, columns: 3, markdown: false)),
        ("markdown", .table(rows: 5, columns: 3, markdown: true)),
        ("image", .image(width: 1280, height: 720, app: "Safari")),
        ("no-text", .noText),
        ("no-screen", .noScreenAccess),
        ("needs-accessibility", .needsAccessibility),
        ("exact-unavailable", .exactUnavailable(reason: "The app didn’t give Pluck its text for this area.")),
        ("copied", .copied(accessibilityOff: true)),
        ("copied-paste-failed", .copied(accessibilityOff: false)),
        ("copied-again", .copiedAgain(detail: "4 lines")),
        ("format-fixed", .formatFixed(changes: ["Joined 6 wrapped lines", "Table as Markdown"])),
        ("failed", .failed("The screen capture could not be read."))
    ]

    // MARK: Rendering

    @MainActor private static func renderScreens(_ scheme: ColorScheme, to dir: URL) {
        let suffix = scheme == .dark ? "dark" : "light"
        // The last number is the recent card's page: the newest copy, then the code, table and image pages.
        let panels: [(String, PanelModel, Int)] = [
            ("normal", samplePanel(), 0), ("empty", samplePanel(empty: true), 0),
            ("paused", samplePanel(paused: true), 0), ("paused-no-access", samplePanel(paused: true, access: false), 0),
            ("no-access", samplePanel(access: false), 0),
            ("recent-code", samplePanel(), 1), ("recent-table", samplePanel(), 2), ("recent-image", samplePanel(), 3),
            ("recent-two", samplePanel(count: 2), 1), ("recent-one", samplePanel(count: 1), 0)
        ]
        for (name, model, page) in panels {
            let thumbnails = PanelThumbnails()
            if let image = model.recent.first(where: \.isImage) { thumbnails.set(sampleThumbnail(), for: image.id) }
            let pager = PanelPager(page: model.recent.indices.contains(page) ? model.recent[page].id : nil)
            let view = PanelView(model: model, pager: pager, thumbnails: thumbnails)
                .environment(\.pluckStill, true)
                .compositingGroup()
                .shadow(color: .black.opacity(scheme == .dark ? 0.6 : 0.28), radius: 30, y: 18)
                .padding(40)
                .background(desk(scheme))
            write(view, scheme: scheme, to: dir.appendingPathComponent("panel-\(name)-\(suffix).png"))
        }
        for (name, report) in sampleReports {
            let view = HUDWindowContent(card: .card(for: report)).background(desk(scheme))
            write(view, scheme: scheme, to: dir.appendingPathComponent("hud-\(name)-\(suffix).png"))
        }
        // All cards together, like the design's #popups section.
        let sheet = VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(stride(from: 0, to: sampleReports.count, by: 3)), id: \.self) { start in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(start..<min(start + 3, sampleReports.count), id: \.self) { i in
                        HUDWindowContent(card: .card(for: sampleReports[i].1))
                    }
                }
            }
        }
        .padding(10)
        .background(desk(scheme))
        write(sheet, scheme: scheme, to: dir.appendingPathComponent("huds-\(suffix).png"))
    }

    // MARK: Quick Look

    /// The peek on each kind of copy: prose, the terminal command, the table, the image, and nothing yet.
    @MainActor private static func renderQuickLook(_ scheme: ColorScheme, to dir: URL) {
        let suffix = scheme == .dark ? "dark" : "light"
        let now = Date()
        var entries = sampleRecent(now: now)
        // A longer note than the panel's, to show the peek wraps and scrolls.
        entries[0] = ClipEntry(id: entries[0].id, date: entries[0].date, kind: .text,
                               preview: "The quarterly report shows revenue grew 18% while costs stayed flat across all three regions.\n\n"
                                   + "North: 21%, helped by two new stores and a strong holiday season.\nSouth: 16%, in line with the plan.\n"
                                   + "West: 17%, after a slow first month.\n\nNext quarter we expect growth to slow a little as the new stores settle in, "
                                   + "and we will keep costs flat by sharing one warehouse between the North and West regions.",
                               key: "sample", byteCount: 600, types: [["public.utf8-plain-text"]], inlineItems: nil,
                               source: entries[0].source, capture: CaptureInfo(mode: .text, exact: true, lines: 8))
        let items = peekItems(entries, now: now)
        let images = PanelThumbnails()
        if let image = items.first(where: \.isImage) { images.set(sampleThumbnail(), for: image.id) }
        let shots: [(String, [PeekItem], Int)] = [("text", items, 0), ("code", items, 1), ("table", items, 2), ("image", items, 3), ("empty", [], 0)]
        for (name, list, page) in shots {
            let pager = PanelPager(page: list.indices.contains(page) ? list[page].id : nil)
            let view = PeekView(items: list, pager: pager, images: images)
                .environment(\.pluckStill, true)
                .compositingGroup()
                .shadow(color: .black.opacity(scheme == .dark ? 0.6 : 0.28), radius: 30, y: 18)
                .padding(40)
                .background(desk(scheme))
            write(view, scheme: scheme, to: dir.appendingPathComponent("quicklook-\(name)-\(suffix).png"))
        }
    }

    // MARK: History

    static func sampleHistory(now: Date = Date()) -> [ClipEntry] {
        func entry(_ preview: String, ago: TimeInterval, kind: ClipKind = .text, types: [String] = ["public.utf8-plain-text"],
                   app: (String, String)?, capture: CaptureInfo? = nil, bytes: Int = 120) -> ClipEntry {
            ClipEntry(date: now.addingTimeInterval(-ago), kind: kind, preview: preview, key: UUID().uuidString, byteCount: bytes,
                      types: [types], inlineItems: nil, source: app.map { ClipSource(bundleID: $0.0, name: $0.1) }, capture: capture)
        }
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now)!
        let yesterdayEvening = Calendar.current.date(bySettingHour: 18, minute: 40, second: 0, of: yesterday)!
        var fixed = entry("The terminal hands macOS whatever is drawn on the screen, row by row, so a long line arrives broken.",
                          ago: 40, app: ("com.apple.Terminal", "Terminal"))
        fixed.formatFix = "Joined 6 wrapped lines · Claude Code marks removed"
        return [
            fixed,
            entry("npm install @pluck/cli --save-dev && npm run build", ago: 120, app: ("com.apple.Terminal", "Terminal"),
                  capture: CaptureInfo(mode: .terminal, exact: true, monospaced: true, lines: 1)),
            entry("Region\tQ3 revenue\tGrowth\nNorth\t4.2M\t21%\nSouth\t3.1M\t16%\nWest\t2.7M\t17%\nEast\t1.9M\t12%", ago: 14 * 60,
                  types: ["public.utf8-plain-text", tabularType.rawValue], app: ("com.apple.iWork.Numbers", "Numbers"),
                  capture: CaptureInfo(mode: .table, exact: false, rows: 5, columns: 3)),
            entry("Image", ago: 3600, kind: .image, types: ["public.png"], app: ("com.apple.Safari", "Safari"),
                  capture: CaptureInfo(mode: .image, exact: nil, width: 1280, height: 720), bytes: 420_000),
            entry("The quarterly report shows revenue grew 18% while costs stayed flat across all three regions.\nNorth: 21%\nSouth: 16%\nWest: 17%",
                  ago: 2 * 3600, app: ("com.apple.Safari", "Safari"), capture: CaptureInfo(mode: .text, exact: false, lines: 4)),
            entry("Q4-plan.pdf", ago: now.timeIntervalSince(yesterdayEvening), kind: .files,
                  types: ["public.file-url", "public.utf8-plain-text"], app: ("com.apple.finder", "Finder")),
            entry("https://pluck.app/help/shortcuts", ago: now.timeIntervalSince(yesterdayEvening) + 600, app: ("com.apple.Safari", "Safari")),
            entry("Meeting moved to Thursday 3pm, same room.", ago: 4 * 86_400, app: ("com.apple.MobileSMS", "Messages"))
        ]
    }

    /// A stand-in screenshot for the image row's thumbnail (the design's peach-to-blue card).
    static func sampleThumbnail() -> NSImage {
        NSImage(size: NSSize(width: 208, height: 128), flipped: false) { rect in
            let gradient = NSGradient(colors: [NSColor(red: 1, green: 0.81, blue: 0.71, alpha: 1), NSColor(red: 0.98, green: 0.64, blue: 0.42, alpha: 1),
                                               NSColor(red: 0.48, green: 0.65, blue: 0.88, alpha: 1)])
            gradient?.draw(in: rect, angle: -35)
            NSColor.white.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: NSRect(x: 28, y: 44, width: 152, height: 60), xRadius: 12, yRadius: 12).fill()
            return true
        }
    }

    @MainActor static func historyModel(empty: Bool = false, paused: Bool = false, confirm: Bool = false, selectFixed: Bool = false) -> HistoryViewModel {
        let model = HistoryViewModel()
        let now = Date()
        let entries = empty ? [] : sampleHistory(now: now)
        let missing = Set(entries.filter { $0.kind == .files }.map(\.id))
        model.listing = HistoryListing.make(entries, filter: .all, now: now) { HistoryRow.make($0, now: now, missingFiles: missing.contains($0.id)) }
        model.totalCount = empty ? 0 : 214
        // The fixed terminal copy is first; select the next one unless the render is about it.
        model.selectedID = selectFixed ? entries.first?.id : entries.dropFirst().first?.id
        model.paused = paused
        model.pasteTarget = "Notes"
        model.confirmingClear = confirm
        model.copyKey = ShortcutAction.copyText.defaultCombo?.display
        if let image = entries.first(where: { $0.kind == .image }) { model.thumbnails[image.id] = sampleThumbnail() }
        return model
    }

    @MainActor private static func renderHistory(_ scheme: ColorScheme, to dir: URL) {
        let suffix = scheme == .dark ? "dark" : "light"
        let shots: [(String, HistoryViewModel, CGSize)] = [
            ("normal", historyModel(), CGSize(width: 720, height: 760)),
            ("format-fixed", historyModel(selectFixed: true), CGSize(width: 720, height: 760)),
            ("paused", historyModel(paused: true), CGSize(width: 720, height: 760)),
            ("empty", historyModel(empty: true), CGSize(width: 720, height: 520)),
            ("clear-confirm", historyModel(confirm: true), CGSize(width: 720, height: 760))
        ]
        for (name, model, size) in shots {
            let view = window(HistoryView(model: model), size: size, scheme: scheme)
            write(view, scheme: scheme, to: dir.appendingPathComponent("history-\(name)-\(suffix).png"))
        }
    }

    // MARK: Settings

    @MainActor static func settingsModel(_ tab: SettingsTab) -> SettingsViewModel {
        let model = SettingsViewModel()
        model.tab = tab
        model.openAtLogin = true
        model.showPopup = true
        model.playSound = true
        model.fixTerminalCopies = true
        model.keepAccuracyLog = true // shows the accuracy log's Show button
        model.menuBarIcon = .face
        model.keys = sampleKeys().compactMapValues { $0 }
        model.saving = true
        model.keepDays = 0
        model.imageBudgetMB = 200
        model.ignoredApps = HistorySettings.defaultIgnoredBundleIDs.filter { $0 != "com.agilebits.onepassword7" }
            .map { IgnoredApp(bundleID: $0, name: ignoredAppName($0, installed: { _ in nil })) }
        model.historyCount = 214
        model.status = [.screenRecording: .allowed, .accessibility: .allowed]
        model.version = pluckVersion()
        model.copyright = "© 2026 hwangt17"
        return model
    }

    @MainActor private static func renderSettings(_ scheme: ColorScheme, to dir: URL) {
        let suffix = scheme == .dark ? "dark" : "light"
        let checker = ShortcutClashChecker(systemShortcuts: { [] })
        var shots: [(String, SettingsViewModel)] = []
        for tab in SettingsTab.allCases { shots.append((tab.rawValue, settingsModel(tab))) }
        let recording = settingsModel(.shortcuts)
        recording.recording = .copyTerminal
        shots.append(("shortcuts-recording", recording))
        // The design's case: ⇧⌘V for history warns about Paste and Match Style.
        let warning = settingsModel(.shortcuts)
        let shiftV = KeyCombo(keyCode: 9, modifiers: 0x100 | 0x200) // ⇧⌘V (kVK_ANSI_V, cmdKey | shiftKey)
        if case let .confirm(combo, message) = RecorderOutcome.decide(keyCode: Int(shiftV.keyCode), modifiers: Int(shiftV.modifiers), for: .openHistory,
                                                                      current: ShortcutSettings.defaultCombos, checker: checker) {
            warning.pending = (.openHistory, combo, message)
        }
        shots.append(("shortcuts-warning", warning))
        let refused = settingsModel(.shortcuts)
        if case let .refuse(message) = RecorderOutcome.decide(keyCode: 23, modifiers: 0x100 | 0x200, for: .captureWindow,
                                                              current: ShortcutSettings.defaultCombos, checker: checker) {
            refused.refusal = (.captureWindow, message) // ⇧⌘5
        }
        shots.append(("shortcuts-refused", refused))
        // macOS's own screenshot shortcuts still on: a note under ⇧⌘4 and ⇧⌘3.
        let macOS = settingsModel(.shortcuts)
        let withScreenshots = ShortcutClashChecker(systemShortcuts: { ShortcutClashChecker.screenshotCombos })
        macOS.screenshotClashes = withScreenshots.screenshotClashes(ShortcutSettings.defaultCombos).mapValues(ShortcutClashChecker.screenshotNote)
        shots.append(("shortcuts-macos-screenshots", macOS))
        let reset = settingsModel(.permissions)
        reset.status = [.screenRecording: .allowed, .accessibility: .needsReset]
        shots.append(("permissions-needs-reset", reset))
        let off = settingsModel(.permissions)
        off.status = [.screenRecording: .needsReset, .accessibility: .notAllowed]
        shots.append(("permissions-screen-off", off))
        let steps = settingsModel(.permissions)
        steps.status = [.screenRecording: .allowed, .accessibility: .needsReset]
        steps.showingSteps = .accessibility
        shots.append(("permissions-show-me", steps))
        let clear = settingsModel(.history)
        clear.confirmingClear = true
        shots.append(("history-clear-confirm", clear))
        for (name, model) in shots {
            let view = window(SettingsView(model: model), size: nil, scheme: scheme)
            write(view, scheme: scheme, to: dir.appendingPathComponent("settings-\(name)-\(suffix).png"))
        }
    }

    // MARK: Onboarding

    @MainActor static func onboardingModel(_ step: OnboardingStep) -> OnboardingViewModel {
        let model = OnboardingViewModel()
        model.flow.step = step
        model.copyKey = ShortcutAction.copyText.defaultCombo?.display
        model.historyKey = ShortcutAction.openHistory.defaultCombo?.display
        return model
    }

    @MainActor private static func renderOnboarding(_ scheme: ColorScheme, to dir: URL) {
        let suffix = scheme == .dark ? "dark" : "light"
        var shots: [(String, OnboardingViewModel)] = OnboardingStep.allCases.map { ("\($0.rawValue)-\($0)", onboardingModel($0)) }
        let relaunch = onboardingModel(.screen)
        relaunch.openedScreenSettings = true
        shots.append(("3-screen-relaunch", relaunch))
        let allowed = onboardingModel(.screen)
        allowed.screenAccess = true
        shots.append(("3-screen-allowed", allowed))
        let plucked = onboardingModel(.practice)
        plucked.flow.practiceLines = 2
        shots.append(("5-practice-plucked", plucked))
        let noKey = onboardingModel(.practice)
        noKey.copyKey = nil
        shots.append(("5-practice-no-key", noKey))
        for (name, model) in shots {
            let view = window(OnboardingView(model: model), size: OnboardingView.size, scheme: scheme)
            write(view, scheme: scheme, to: dir.appendingPathComponent("onboarding-\(name)-\(suffix).png"))
        }
        // All six steps in a row, like the design's #onboarding.
        let steps: [OnboardingViewModel] = [onboardingModel(.asleep), onboardingModel(.hello), onboardingModel(.screen),
                                            onboardingModel(.accessibility), plucked, onboardingModel(.done)]
        let sheet = HStack(spacing: 0) {
            ForEach(0..<steps.count, id: \.self) { i in
                window(OnboardingView(model: steps[i]), size: OnboardingView.size, scheme: scheme, desk: false)
            }
        }
        .background(desk(scheme))
        write(sheet, scheme: scheme, to: dir.appendingPathComponent("onboarding-all-\(suffix).png"))
    }

    /// A window as the design draws it (.win): rounded canvas, traffic lights, shadow, on the desk.
    /// `size` nil: as tall as the content.
    @ViewBuilder static func window<V: View>(_ content: V, size: CGSize?, scheme: ColorScheme, desk showDesk: Bool = true) -> some View {
        let framed = windowFrame(content, size: size, scheme: scheme)
        if showDesk { framed.background(desk(scheme)) } else { framed }
    }

    private static func windowFrame<V: View>(_ content: V, size: CGSize?, scheme: ColorScheme) -> some View {
        content
            .environment(\.pluckStill, true)
            .frame(width: size?.width, height: size?.height)
            .fixedSize(horizontal: false, vertical: size == nil)
            .overlay(alignment: .topLeading) {
                HStack(spacing: 8) {
                    ForEach([0xFF5F57, 0xFEBC2E, 0x28C840] as [UInt32], id: \.self) { Circle().fill(Color(hex: $0)).frame(width: 12, height: 12) }
                }
                .padding(16)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.22), lineWidth: 0.5))
            .compositingGroup()
            .shadow(color: .black.opacity(scheme == .dark ? 0.6 : 0.28), radius: 30, y: 18)
            .padding(40)
    }

    private static func desk(_ scheme: ColorScheme) -> LinearGradient {
        scheme == .dark
            ? LinearGradient(colors: [Color(hex: 0x1B2340), Color(hex: 0x33294A), Color(hex: 0x4A3326)], startPoint: .topLeading, endPoint: .bottomTrailing)
            : LinearGradient(colors: [Color(hex: 0x9DB4DC), Color(hex: 0xCDB7DC), Color(hex: 0xF1CFB2)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private static var only: String?

    @MainActor private static func write<V: View>(_ view: V, scheme: ColorScheme, to url: URL) {
        if let only, !url.lastPathComponent.hasPrefix(only) { return }
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
        renderer.scale = 2
        guard let image = renderer.cgImage else {
            FileHandle.standardError.write(Data("could not render \(url.lastPathComponent)\n".utf8))
            return
        }
        writePNG(image, to: url)
    }

    private static func writePNG(_ image: CGImage, to url: URL) {
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print(url.path)
    }

    /// Each glyph state in each Menu bar icon style at 1× and 2× (real pixels, as the menu bar draws
    /// them), plus a magnified sheet per style: rows = states, columns = 1× and 2× on a light and a
    /// dark menu bar. Face keeps the old names (glyph-idle@2x.png); the others add theirs.
    private static func renderGlyphs(to dir: URL) {
        let frames: [(String, GlyphFrame)] = [
            ("idle", GlyphFrame(.idle)), ("aim", GlyphFrame(.aim)), ("read", GlyphFrame(.read)),
            ("read-pulse", GlyphFrame.at(.read, time: 0.4, reduceMotion: false)), ("plucked", GlyphFrame(.plucked)),
            ("plucked-peck", GlyphFrame.at(.plucked, time: 0.2, reduceMotion: false)), ("paused", GlyphFrame(.paused)),
            ("alert", GlyphFrame(.alert))
        ]
        for style in MenuBarIcon.allCases {
            let prefix = style == .face ? "glyph" : "glyph-\(style.rawValue)"
            var tiles: [[CGImage]] = []
            for (name, frame) in frames {
                var row: [CGImage] = []
                for scale in [1, 2] {
                    guard let raw = glyphBitmap(frame, style: style, scale: scale) else { continue }
                    writePNG(raw, to: dir.appendingPathComponent("\(prefix)-\(name)@\(scale)x.png"))
                    row.append(raw)
                }
                tiles.append(row)
            }
            // Magnified sheet, nearest neighbour so the pixels stay visible.
            let cell = 144, gap = 12
            let columns = 4
            let width = columns * cell + (columns + 1) * gap, height = tiles.count * cell + (tiles.count + 1) * gap
            guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            ctx.setFillColor(NSColor(white: 0.6, alpha: 1).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.interpolationQuality = .none
            for (r, row) in tiles.enumerated() where row.count == 2 {
                for (c, background, ink) in [(0, 0.93, 0.0), (1, 0.93, 0.0), (2, 0.16, 1.0), (3, 0.16, 1.0)] {
                    let image = row[c % 2]
                    let rect = CGRect(x: gap + c * (cell + gap), y: height - (r + 1) * (cell + gap), width: cell, height: cell)
                    ctx.setFillColor(NSColor(white: background, alpha: 1).cgColor)
                    ctx.fill(rect)
                    if style.isTemplate {
                        // Template: tint the glyph's alpha with the menu bar's ink.
                        ctx.saveGState()
                        ctx.clip(to: rect, mask: image)
                        ctx.setFillColor(NSColor(white: ink, alpha: 1).cgColor)
                        ctx.fill(rect)
                        ctx.restoreGState()
                    } else {
                        ctx.draw(image, in: rect)
                    }
                }
            }
            if let sheet = ctx.makeImage() { writePNG(sheet, to: dir.appendingPathComponent("\(prefix)-sheet.png")) }
        }
    }

    private static func glyphBitmap(_ frame: GlyphFrame, style: MenuBarIcon, scale: Int) -> CGImage? {
        let px = 18 * scale
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: 18, height: 18)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        PluckGlyph.image(frame, style: style).draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    /// The icon Finder shows for this bundle (its Pluck.icns), at 512 and 32 px.
    private static func renderIcon(to dir: URL) {
        let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        for px in [512, 64, 32] {
            var rect = NSRect(x: 0, y: 0, width: px, height: px)
            if let cg = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                writePNG(cg, to: dir.appendingPathComponent("icon-\(px).png"))
            }
        }
    }
}

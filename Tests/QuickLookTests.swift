import AppKit

// Quick Look Last Copy: the same copies as the panel's recent card, shown in full; what pressing
// the shortcut again does; and its default key, which must not clash. No windows, no pasteboard.

private var failures = 0
private func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() {
        failures += 1
        print("  FAIL (line \(line)): \(message)")
    }
}

@main enum QuickLookTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func entry(_ preview: String, ago: TimeInterval = 60, kind: ClipKind = .text, types: [String] = ["public.utf8-plain-text"],
                      source: ClipSource? = nil, capture: CaptureInfo? = nil) -> ClipEntry {
        ClipEntry(date: now.addingTimeInterval(-ago), kind: kind, preview: preview, key: UUID().uuidString, byteCount: 2048,
                  types: [types], inlineItems: nil, source: source, capture: capture)
    }

    static func main() {
        items()
        bodies()
        shortcutAgain()
        defaultKey()
        if failures > 0 {
            print("Quick Look tests: \(failures) failed")
            exit(1)
        }
        print("Quick Look tests passed")
    }

    static func items() {
        print("- the carousel's copies")
        check(peekItems([], now: now).isEmpty, "nothing copied, nothing to show")
        let entries = (0..<7).map { entry("note \($0)", ago: TimeInterval($0 * 60)) }
        let peek = peekItems(entries, now: now)
        check(peek.map(\.id) == recentCards(entries, now: now).map(\.id), "same entries and order as the panel")
        check(peek.count == 5, "five at most")
        let safari = PeekItem.make(entry("hello", ago: 5, source: ClipSource(bundleID: "com.apple.Safari", name: "Safari"),
                                         capture: CaptureInfo(mode: .text, exact: false, lines: 1)), now: now)
        check(safari.time == "Just now" && safari.appName == "Safari" && safari.appBundleID == "com.apple.Safari", "source and time")
        check(safari.badge == .pixels && safari.canPaste, "badge")
    }

    static func bodies() {
        print("- bodies")
        let long = (1...40).map { "Line \($0) of a long note" }.joined(separator: "\n")
        check(PeekItem.make(entry("\n\n" + long + "\n\n"), now: now).body == .text(long, monospaced: false), "all of the text, without blank ends")
        let code = PeekItem.make(entry("  if x {\n    y()\n  }", capture: CaptureInfo(mode: .terminal, exact: true, monospaced: true, lines: 3)), now: now)
        check(code.body == .text("  if x {\n    y()\n  }", monospaced: true), "code keeps its indent, monospaced")
        let table = PeekItem.make(entry("Region\tQ3\nNorth\t4.2\nSouth", types: ["public.utf8-plain-text", tabularType.rawValue]), now: now)
        check(table.body == .table(rows: [["Region", "Q3"], ["North", "4.2"], ["South", ""]], more: 0), "table cells, padded: \(table.body)")
        let rows = (0..<50).map { "r\($0)\tv" }.joined(separator: "\n")
        if case .table(let shown, let more) = PeekItem.make(entry(rows, types: ["public.utf8-plain-text", tabularType.rawValue]), now: now).body {
            check(shown.count == PeekItem.maxRows && more == 50 - PeekItem.maxRows, "long tables are cut with a count")
        } else { check(false, "a table") }
        let wide = (0..<12).map { "c\($0)" }.joined(separator: "\t")
        check(PeekItem.tableCells(wide).first?.count == PeekItem.maxColumns, "wide tables are cut")
        let markdown = PeekItem.make(entry("| a | b |\n|---|---|", capture: CaptureInfo(mode: .markdown, exact: false, rows: 1, columns: 2)), now: now)
        check(markdown.body == .text("| a | b |\n|---|---|", monospaced: true), "a Markdown table shows as its text")
        let image = PeekItem.make(entry("Image", kind: .image, types: ["public.png"], capture: CaptureInfo(mode: .screen, exact: nil, width: 3024, height: 1964)), now: now)
        check(image.body == .image(title: "Screen capture", size: "3024 × 1964") && image.isImage, "image: \(image.body)")
        let files = PeekItem.make(entry("file:///tmp/a.pdf\nfile:///tmp/b.png", kind: .files, types: ["public.file-url"]), now: now)
        check(files.body == .files(["a.pdf", "b.png"]), "file names")
        let big = PeekItem.make(ClipStore.placeholder(types: ["public.utf8-plain-text"], size: 1 << 30, date: now), now: now)
        check(!big.canPaste, "too big can't be copied again")
    }

    static func shortcutAgain() {
        print("- the shortcut again")
        let ids = (0..<3).map { _ in UUID() }
        check(peekShortcutStep(showing: ids[0], ids: ids) == .show(ids[1]), "newest → the next older")
        check(peekShortcutStep(showing: ids[1], ids: ids) == .show(ids[2]), "and on")
        check(peekShortcutStep(showing: ids[2], ids: ids) == .close, "after the oldest it closes")
        check(peekShortcutStep(showing: ids[0], ids: [ids[0]]) == .close, "a single copy closes")
        check(peekShortcutStep(showing: nil, ids: []) == .close, "nothing showing closes")
        check(peekShortcutStep(showing: UUID(), ids: ids) == .close, "an unknown copy closes")
    }

    static func defaultKey() {
        print("- default key")
        let combo = ShortcutAction.quickLook.defaultCombo
        check(combo?.display == "⌃⌥⌘C", "⌃⌥⌘C, got \(combo?.display ?? "none")")
        check(ShortcutAction.quickLook.hotKeyID == UInt32(ShortcutAction.allCases.count), "added last, so older ids keep their numbers")
        check(ShortcutAction.openHistory.hotKeyID == 8, "History keeps id 8")
        let checker = ShortcutClashChecker(systemShortcuts: { [] })
        if let combo {
            check(checker.check(combo, for: .quickLook, current: ShortcutSettings.defaultCombos) == nil, "no clash or warning with the defaults")
        }
        // ⌥⇧C, the first idea, types Ç: the checker warns, which is why it isn't the default.
        let optionShiftC = KeyCombo(keyCode: 8, modifiers: 0x800 | 0x200) // kVK_ANSI_C, optionKey | shiftKey
        if case .warn? = checker.check(optionShiftC, for: .quickLook, current: ShortcutSettings.defaultCombos) {} else {
            check(false, "⌥⇧C warns")
        }
        check(Set(ShortcutSettings.defaultCombos.values).count == ShortcutSettings.defaultCombos.count, "defaults are all different")

        // Someone who already put ⌃⌥⌘C on another action keeps it; Quick Look starts unset.
        let suite = "QuickLookTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let settings = ShortcutSettings(defaults: defaults)
        check(settings.combo(for: .quickLook)?.display == "⌃⌥⌘C", "free: the default")
        defaults.set(["keyCode": 8, "modifiers": 0x1000 | 0x800 | 0x100], forKey: ShortcutSettings.key(for: .captureTable))
        check(settings.combo(for: .captureTable)?.display == "⌃⌥⌘C", "the user's key")
        check(settings.combo(for: .quickLook) == nil, "the new default doesn't take it")
        check(settings.combo(for: .openHistory)?.display == "⌃⌥⌘V", "other defaults unchanged")
    }
}

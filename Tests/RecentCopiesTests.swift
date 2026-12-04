import AppKit

// The menu panel's recent copies: order, the limit of five, the empty state, each page's kind,
// the page state behind ‹ › and ← →, and Copy again on a page (through a private pasteboard and a
// temp folder, never the general pasteboard or the real history).

private var failures = 0
private func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() {
        failures += 1
        print("  FAIL (line \(line)): \(message)")
    }
}

@main enum RecentCopiesTests {
    static var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return c
    }()
    static let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 13, minute: 5))!

    static func entry(_ preview: String, ago: TimeInterval = 60, kind: ClipKind = .text, types: [String] = ["public.utf8-plain-text"],
                      source: ClipSource? = nil, capture: CaptureInfo? = nil) -> ClipEntry {
        ClipEntry(date: now.addingTimeInterval(-ago), kind: kind, preview: preview, key: UUID().uuidString, byteCount: 2048,
                  types: [types], inlineItems: nil, source: source, capture: capture)
    }

    static func main() {
        _ = NSApplication.shared
        orderAndLimit()
        kinds()
        codeLines()
        pager()
        copyAgain()
        if failures > 0 {
            print("Recent copies tests: \(failures) failed")
            exit(1)
        }
        print("Recent copies tests passed")
    }

    static func orderAndLimit() {
        print("- order, limit and empty")
        check(recentCards([], now: now).isEmpty, "no history, no pages")
        let entries = (0..<8).map { entry("note \($0)", ago: TimeInterval($0 * 60)) }
        let cards = recentCards(entries, now: now, calendar: calendar)
        check(cards.count == 5 && RecentCard.limit == 5, "at most five, got \(cards.count)")
        check(cards.map(\.id) == entries.prefix(5).map(\.id), "history order kept, newest first")
        // History order wins over dates: a copy used again moves to the top (and gets a new date there).
        let reordered = [entries[3], entries[0], entries[1]]
        check(recentCards(reordered, now: now).map(\.id) == reordered.map(\.id), "store order, not re-sorted")
        check(recentCards(Array(entries.prefix(2)), now: now).count == 2, "two entries, two pages, no empty slots")
        check(recentCards(entries, now: now, limit: 0).isEmpty && recentCards(entries, now: now, limit: -1).isEmpty, "a zero limit is empty")
    }

    static func kinds() {
        print("- page kinds")
        let prose = RecentCard.make(entry("The quarterly report\nshows growth.", ago: 20, source: ClipSource(bundleID: "com.apple.Safari", name: "Safari"),
                                          capture: CaptureInfo(mode: .text, exact: true, lines: 2)), now: now, calendar: calendar)
        check(prose.body == .text("The quarterly report shows growth."), "prose is one paragraph: \(prose.body)")
        check(prose.eyebrow == "Just now · Safari" && prose.badge == .exact && prose.canPaste, "eyebrow \(prose.eyebrow)")
        check(prose.detail == "Text · 2 lines · exact", "detail \(prose.detail)")

        let terminal = RecentCard.make(entry("ls -la\ncd src", capture: CaptureInfo(mode: .terminal, exact: true, monospaced: true, lines: 2)), now: now)
        check(terminal.body == .code(["ls -la", "cd src"]), "terminal keeps its lines: \(terminal.body)")
        let monospaced = RecentCard.make(entry("let x = 1", capture: CaptureInfo(mode: .text, exact: false, monospaced: true, lines: 1)), now: now)
        check(monospaced.body == .code(["let x = 1"]), "monospaced text is code")
        var fixed = entry("joined line")
        fixed.formatFix = "Joined 2 wrapped lines"
        check(RecentCard.make(fixed, now: now).body == .code(["joined line"]), "a fixed terminal copy is code")

        let table = RecentCard.make(entry("Region\tQ3\nNorth\t4.2", types: ["public.utf8-plain-text", tabularType.rawValue],
                                          capture: CaptureInfo(mode: .table, exact: false, rows: 2, columns: 2)), now: now)
        check(table.body == .table(title: "Region · Q3", size: "2 × 2"), "table: \(table.body)")

        let image = RecentCard.make(entry("Image", kind: .image, types: ["public.png"], capture: CaptureInfo(mode: .window, exact: nil, width: 800, height: 600)), now: now)
        check(image.body == .image(title: "Window capture", size: "800 × 600") && image.isImage, "image: \(image.body)")

        let file = RecentCard.make(entry("file:///tmp/Report.pdf", kind: .files, types: ["public.file-url"]), now: now)
        check(file.body == .text("Report.pdf"), "files show names: \(file.body)")

        let big = RecentCard.make(ClipStore.placeholder(types: ["public.utf8-plain-text"], size: 1 << 30, date: now), now: now)
        check(!big.canPaste, "too big can't be pasted")
        check(RecentCard.make(entry("   \n  "), now: now).body == .text("Blank text"), "blank text says so")
    }

    static func codeLines() {
        print("- code lines")
        check(RecentCard.codeLines("\n\n    a\n      b\n    c\n    d") == ["a", "  b", "c"], "first three, shared indent removed")
        check(RecentCard.codeLines("x  \n\n") == ["x"], "trailing spaces and blank lines dropped")
        check(RecentCard.codeLines("\tif x {") == ["if x {"], "tabs count as indent")
        check(RecentCard.codeLines("a\n\nb") == ["a", "", "b"], "a blank line inside stays")
        check(RecentCard.codeLines("") == [], "empty")
    }

    static func pager() {
        print("- pages")
        let ids = (0..<3).map { _ in UUID() }
        let pager = PanelPager()
        check(pager.current(in: ids) == ids[0], "starts on the newest")
        check(pager.current(in: []) == nil, "no pages")
        check(!pager.move(by: -1, in: ids), "can't go before the newest")
        check(pager.move(by: 1, in: ids) && pager.page == ids[1], "→ goes to an older copy")
        check(pager.move(by: 1, in: ids) && !pager.move(by: 1, in: ids) && pager.page == ids[2], "stops at the oldest")
        check(pager.index(in: ids) == 2, "index")
        pager.keep(ids)
        check(pager.page == ids[2], "a redraw keeps the page")
        pager.keep(Array(ids.prefix(2)))
        check(pager.page == ids[0], "a page whose entry went falls back to the newest")
        pager.page = ids[1]
        pager.reset(ids)
        check(pager.page == ids[0], "opening again starts on the newest")
        check(!PanelPager().move(by: 1, in: [ids[0]]), "one page doesn't turn")

        // The scroll view is rebuilt (at its first page) whenever the pages start over.
        let start = pager.generation
        pager.page = ids[2]
        pager.reset(ids)
        check(pager.generation == start + 1 && pager.page == ids[0], "opening rebuilds and shows the newest")
        // Copy again on an older page moves it to the top; opening again must rebuild even though
        // the page id it lands on is the one already held.
        pager.page = ids[2]
        let moved = [ids[2], ids[0], ids[1]]
        pager.reset(moved)
        check(pager.generation == start + 2 && pager.page == ids[2], "same id, still rebuilt")
        pager.move(by: 1, in: moved)
        pager.redraw(moved, shownBefore: moved)
        check(pager.generation == start + 2 && pager.page == ids[0], "a redraw keeps the page and the scroll view")
        pager.redraw([], shownBefore: moved)
        check(pager.generation == start + 2, "paused: the card is hidden, nothing to rebuild")
        pager.redraw(moved, shownBefore: [])
        check(pager.generation == start + 3 && pager.page == ids[2], "resumed: the card comes back on the newest, rebuilt")
    }

    /// Copy again on a page restores that entry (the restore History uses) and moves it to the top,
    /// so the next opening shows it first.
    static func copyAgain() {
        print("- copy again")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("RecentCopiesTests-" + UUID().uuidString)
        let board = NSPasteboard(name: .init("RecentCopiesTests-" + UUID().uuidString))
        let suite = "RecentCopiesTests-" + UUID().uuidString
        let settings = HistorySettings(defaults: UserDefaults(suiteName: suite)!)
        var clock = now
        let store = ClipStore(board: board, directory: directory, settings: settings, now: { clock }, frontmostBundleID: { "com.example.editor" })
        defer {
            store.flush()
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        for text in ["first", "second", "third"] {
            board.clearContents()
            board.setString(text, forType: .string)
            store.captureNow()
            clock += 10
        }
        let cards = recentCards(store.entries, now: clock)
        check(cards.map { if case .text(let t) = $0.body { return t } else { return "" } } == ["third", "second", "first"], "newest first")
        // The panel hands the tapped page's id to its action; the app finds the entry and restores it.
        var tapped: UUID?
        let actions = PanelActions(copyAgain: { tapped = $0 })
        actions.copyAgain(cards[2].id)
        check(tapped == cards[2].id, "the action gets the page's entry id")
        guard let entry = store.entries.first(where: { $0.id == tapped }) else { check(false, "entry found"); return }
        check(store.restore(entry), "restored")
        check(board.string(forType: .string) == "first", "its text is on the (private) pasteboard")
        store.captureNow()
        let after = recentCards(store.entries, now: clock)
        check(after.first?.id == entry.id && after.count == 3, "it moved to the top without a duplicate")
    }
}

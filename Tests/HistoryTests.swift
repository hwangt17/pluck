import AppKit

// The History window's list: filter chips, Today / Yesterday / Earlier, row text, and the
// selection after moving or deleting. No windows, no store, no pasteboard.

@main enum HistoryTests {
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
        filters()
        sections()
        rows()
        selection()
        files()
        print("History tests passed")
    }

    static func filters() {
        let text = entry("hello there")
        let table = entry("a\tb\n1\t2", types: ["public.utf8-plain-text", tabularType.rawValue])
        let markdown = entry("| a | b |\n|---|---|", capture: CaptureInfo(mode: .markdown, exact: false, rows: 1, columns: 2))
        let image = entry("Image", kind: .image, types: ["public.png"])
        let file = entry("report.pdf", kind: .files, types: ["public.file-url", "public.utf8-plain-text"])
        let link = entry("https://example.com/a?b=c")
        let urlType = entry("Example", types: [NSPasteboard.PasteboardType.URL.rawValue])
        let notLink = entry("see https://example.com for more")
        let bigImage = ClipStore.placeholder(types: ["public.png"], size: 1 << 30, date: now)
        let bigText = ClipStore.placeholder(types: ["public.utf8-plain-text"], size: 1 << 30, date: now)

        func category(_ e: ClipEntry) -> HistoryFilter { HistoryFilter.category(of: e) }
        precondition(category(text) == .text && category(notLink) == .text)
        precondition(category(table) == .tables && category(markdown) == .tables, "TSV tables and Markdown captures are tables")
        precondition(category(image) == .images && category(bigImage) == .images, "too-big images still filter as images")
        precondition(category(file) == .files)
        precondition(category(link) == .links && category(urlType) == .links)
        precondition(category(bigText) == .text)
        precondition(category(entry("ftp://x.y")) == .text && category(entry("https://")) == .text, "only real http(s) addresses")

        let all = [text, table, markdown, image, file, link, notLink]
        precondition(all.filter(HistoryFilter.all.includes).count == all.count)
        precondition(all.filter(HistoryFilter.tables.includes).map(\.id) == [table.id, markdown.id])
        precondition(all.filter(HistoryFilter.links.includes).map(\.id) == [link.id])
        precondition(HistoryFilter.allCases.map(\.title) == ["All", "Text", "Tables", "Images", "Files", "Links"])
    }

    static func sections() {
        func section(_ hour: Int, day: Int = 3, month: Int = 12) -> HistorySection {
            HistorySection.of(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!, now: now, calendar: calendar)
        }
        precondition(section(0) == .today && section(13) == .today)
        precondition(section(23, day: 2) == .yesterday && section(0, day: 2) == .yesterday)
        precondition(section(23, day: 1) == .earlier && section(9, day: 28, month: 11) == .earlier)
        precondition(HistorySection.of(now.addingTimeInterval(3600), now: now, calendar: calendar) == .today, "a clock set back: today")

        let entries = [entry("a", ago: 60), entry("b", ago: 3600), entry("c", ago: 20 * 3600), entry("d", ago: 9 * 86_400), entry("e", ago: 26 * 3600)]
        let listing = HistoryListing.make(entries, filter: .all, now: now, calendar: calendar) { HistoryRow.make($0, now: now, calendar: calendar) }
        precondition(listing.groups.map(\.section) == [.today, .yesterday, .earlier])
        precondition(listing.groups[0].rows.map(\.title) == ["a", "b"])
        precondition(listing.groups[1].rows.map(\.title) == ["c", "e"], "keeps history order inside a section")
        precondition(listing.groups[2].rows.map(\.title) == ["d"])
        precondition(listing.ids.count == 5)
        let none = HistoryListing.make(entries, filter: .images, now: now, calendar: calendar) { HistoryRow.make($0, now: now) }
        precondition(none.isEmpty && none.groups.isEmpty, "empty sections aren't listed")
    }

    static func rows() {
        var fixedEntry = ClipEntry(date: now, kind: .text, preview: "joined text", key: "t:fixed", byteCount: 11,
                                   types: [["public.utf8-plain-text", ClipStore.originalType]], inlineItems: nil)
        precondition(!HistoryRow.make(fixedEntry, now: now).formatFixed)
        fixedEntry.formatFix = "Joined 2 wrapped lines"
        precondition(HistoryRow.make(fixedEntry, now: now).formatFixed, "a fixed terminal copy shows the Format fixed pill")
        let terminal = HistoryRow.make(entry("\n   npm run build  \nsecond", source: ClipSource(bundleID: "com.apple.Terminal", name: "Terminal"),
                                             capture: CaptureInfo(mode: .terminal, exact: true, monospaced: true, lines: 2)),
                                       now: now, calendar: calendar)
        precondition(terminal.title == "npm run build" && terminal.monospaced && terminal.badge == .exact)
        precondition(terminal.appName == "Terminal" && terminal.time == "1 min ago" && terminal.kind == "Text · 2 lines")
        precondition(terminal.leading == .none && terminal.canPaste && !terminal.isTable)

        let pixels = HistoryRow.make(entry("one\ntwo\nthree", capture: CaptureInfo(mode: .text, exact: false)), now: now)
        precondition(pixels.badge == .pixels && pixels.kind == "Text · 3 lines" && !pixels.monospaced)
        let plain = HistoryRow.make(entry("copied in Notes"), now: now)
        precondition(plain.badge == nil && plain.appName == nil, "older entries: no badge, no app")

        let table = HistoryRow.make(entry("Region\tQ3 revenue\tGrowth\nNorth\t4.2M\t21%", types: ["public.utf8-plain-text", tabularType.rawValue],
                                          capture: CaptureInfo(mode: .table, exact: false, rows: 5, columns: 3)), now: now)
        precondition(table.title == "Region · Q3 revenue · Growth" && table.kind == "Table · 5 × 3" && table.leading == .table && table.isTable)
        let numbers = HistoryRow.make(entry("a\tb\n1\t2\n3\t4", types: ["public.utf8-plain-text", tabularType.rawValue]), now: now)
        precondition(numbers.kind == "Table · 3 × 2", "another app's table: size from its text")
        let markdown = HistoryRow.make(entry("| Region | Growth |\n|---|---|\n| North | 21% |",
                                             capture: CaptureInfo(mode: .markdown, exact: false, rows: 2, columns: 2)), now: now)
        precondition(markdown.title == "Region · Growth" && markdown.isTable)

        let area = HistoryRow.make(entry("Image", kind: .image, types: ["public.png"],
                                         capture: CaptureInfo(mode: .image, width: 1280, height: 720)), now: now)
        precondition(area.title == "Area capture" && area.kind == "Image · 1280 × 720" && area.leading == .image)
        let window = HistoryRow.make(entry("Image", kind: .image, types: ["public.png"], capture: CaptureInfo(mode: .window)), now: now)
        precondition(window.title == "Window capture" && window.kind.hasPrefix("Image · ") && window.kind.hasSuffix("KB"))
        let pasted = HistoryRow.make(entry("Image", kind: .image, types: ["public.png"]), now: now, imageSize: CGSize(width: 640, height: 480))
        precondition(pasted.title == "Image" && pasted.kind == "Image · 640 × 480", "size read from the image")

        let file = HistoryRow.make(entry("file:///Users/me/Q4-plan.pdf", kind: .files, types: ["public.file-url"]), now: now, missingFiles: true)
        precondition(file.title == "Q4-plan.pdf" && file.kind == "File · moved or deleted" && file.faded)
        let files = HistoryRow.make(entry("/tmp/a.txt\n/tmp/b.txt\n/tmp/c.txt", kind: .files, types: ["public.file-url"]), now: now)
        precondition(files.title == "a.txt + 2 more" && files.kind == "3 files" && !files.faded)

        let link = HistoryRow.make(entry(" https://pluck.app/help \n"), now: now)
        precondition(link.title == "https://pluck.app/help" && link.kind == "Link" && link.category == .links)

        let big = HistoryRow.make(ClipStore.placeholder(types: ["public.png"], size: 1 << 30, date: now), now: now)
        precondition(!big.canPaste && big.kind == "Too big to keep")
        precondition(HistoryRow.make(entry("   \n  "), now: now).title == "Blank text")
        precondition(HistoryRow.make(entry(String(repeating: "x", count: 1000)), now: now).title.count == 200)
    }

    static func selection() {
        let ids = (0..<4).map { _ in UUID() }
        precondition(movedSelection(nil, by: 1, in: ids) == ids[0])
        precondition(movedSelection(ids[0], by: 1, in: ids) == ids[1])
        precondition(movedSelection(ids[0], by: -1, in: ids) == ids[0], "stops at the top")
        precondition(movedSelection(ids[3], by: 1, in: ids) == ids[3], "stops at the bottom")
        precondition(movedSelection(UUID(), by: 1, in: ids) == ids[0], "a row filtered away: start over")
        precondition(movedSelection(ids[0], by: 1, in: []) == nil)
        // Deleting row 1 of 4 selects what slid into its place; deleting the last selects the new last.
        let after = [ids[0], ids[2], ids[3]]
        precondition(selectionAfterDelete(at: 1, in: after) == ids[2])
        precondition(selectionAfterDelete(at: 3, in: after) == ids[3])
        precondition(selectionAfterDelete(at: 0, in: []) == nil)
    }

    static func files() {
        let a = URL(fileURLWithPath: "/tmp/a"), b = URL(fileURLWithPath: "/tmp/b")
        let items: [[String: Data]] = [[NSPasteboard.PasteboardType.fileURL.rawValue: Data(a.absoluteString.utf8)],
                                       [NSPasteboard.PasteboardType.fileURL.rawValue: Data(b.absoluteString.utf8)],
                                       ["public.utf8-plain-text": Data("x".utf8)]]
        precondition(fileURLs(in: items) == [a, b])
        precondition(allFilesMissing([a, b]) { _ in false })
        precondition(!allFilesMissing([a, b]) { $0 == b }, "one file left: not faded")
        precondition(!allFilesMissing([]) { _ in false }, "nothing to check: not missing")
        // Thumbnails: the long side is capped, the full size is reported.
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 600, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = rep.representation(using: .png, properties: [:])!
        let thumb = makeThumbnail(png, maxPixels: 256)!
        precondition(thumb.pixelSize == CGSize(width: 1200, height: 600))
        precondition(max(thumb.image.size.width, thumb.image.size.height) <= 256)
        precondition(makeThumbnail(Data("not an image".utf8), maxPixels: 256) == nil)
    }
}

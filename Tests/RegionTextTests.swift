import AppKit

// Exact text from web content, on fakes: which lines may be used (bounds inside the selection,
// the line under the anchor), how they join, the per-line gate, the time budget, an app that
// refuses, and the accessibility switch's once-per-launch memory. Nothing here talks to a real app.

/// An app's lines as a page would report them. `perCall` advances a fake clock on every call.
final class FakeSource: RegionTextSource {
    var lines: [SourceLine]
    var gaps: [String: String] = [:]
    var refuses = false
    var clock: TimeInterval = 0
    var perCall: TimeInterval = 0
    var calls = 0

    init(_ lines: [SourceLine]) { self.lines = lines }

    func line(at point: CGPoint) -> SourceLine? {
        calls += 1
        clock += perCall
        if refuses { return nil }
        // Like a text marker for a position: the line under the point, else the nearest one.
        if let hit = lines.first(where: { $0.bounds.insetBy(dx: -1, dy: -1).contains(point) }) { return hit }
        return lines.min { abs($0.bounds.midY - point.y) < abs($1.bounds.midY - point.y) }
    }

    func gap(from first: SourceLine, to second: SourceLine) -> String? {
        calls += 1
        clock += perCall
        return refuses ? nil : gaps[first.text + "|" + second.text] ?? ""
    }
}

@main enum RegionTextTests {
    static let selection = CGRect(x: 100, y: 100, width: 400, height: 200)

    static func line(_ text: String, row: Int, x: CGFloat = 110, width: CGFloat = 300, trailing: String = "") -> SourceLine {
        SourceLine(text: text, trailing: trailing, bounds: CGRect(x: x, y: 110 + CGFloat(row) * 20, width: width, height: 16))
    }

    /// What OCR saw on a row: a box a little inside the line's glyphs.
    static func row(_ text: String, _ row: Int, x: CGFloat = 112, width: CGFloat = 296) -> (box: CGRect, text: String) {
        (CGRect(x: x, y: 111 + CGFloat(row) * 20, width: width, height: 14), text)
    }

    static func read(_ source: FakeSource, _ rows: [(box: CGRect, text: String)], seconds: TimeInterval = 0.3,
                     in rect: CGRect = selection) -> RegionRead {
        readRegionText(from: source, selection: rect, rows: rows, budget: ReadBudget(seconds: seconds, now: { source.clock }))
    }

    static func main() {
        joins()
        gate()
        geometry()
        harm()
        switches()
        print("Region text tests passed")
    }

    static func joins() {
        // A soft-wrapped paragraph: the app's text wins over OCR's misreads, rows join with a space.
        let paragraph = FakeSource([line("The quick brown fox jumps over", row: 0, trailing: " "),
                                    line("the lazy dog near the river bank.", row: 1)])
        let soft = read(paragraph, [row("The quick brown fox jumps 0ver", 0), row("the 1azy dog near the river bank.", 1)])
        precondition(soft.verdict == .used && soft.text == "The quick brown fox jumps over the lazy dog near the river bank.",
                     "soft wrap: \(soft)")

        // A newline between lines is a break; blank lines only as many as the pixels have room for.
        for (gap, nextRow, join) in [("\n", 1, "\n"), ("\n\n", 2, "\n\n"), ("\n\n\n\n", 2, "\n\n"), ("\n\n", 1, "\n"),
                                      ("\n\n\n", 3, "\n\n\n")] {
            let source = FakeSource([line("First heading here", row: 0, width: 150), line("Second line of body text", row: nextRow)])
            source.gaps["First heading here|Second line of body text"] = gap
            let result = read(source, [row("First heading here", 0, width: 146), row("Second line of body text", nextRow)])
            precondition(result.text == "First heading here" + join + "Second line of body text", "gap \(gap.debugDescription): \(result)")
        }
        // A short heading the app runs straight into the next block ("end.Next"): the pixels show
        // a new line, so it gets one, whether the app had no space or a space.
        for gap in ["", " "] {
            let glued = FakeSource([line("Short heading.", row: 0, width: 120), line("Next block of text runs on", row: 1)])
            glued.gaps["Short heading.|Next block of text runs on"] = gap
            let result = read(glued, [row("Short heading.", 0, width: 116), row("Next block of text runs on", 1)])
            precondition(result.text == "Short heading.\nNext block of text runs on", "glued \(gap.debugDescription): \(result)")
        }
        // A two-row paragraph (the last row shorter) is a wrap; the block's edge comes from the other rows.
        let twoRows = FakeSource([line("A first row of a paragraph", row: 0), line("ends here.", row: 1, width: 80)])
        twoRows.gaps["A first row of a paragraph|ends here."] = " "
        precondition(read(twoRows, [row("A first row of a paragraph", 0), row("ends here.", 1, width: 76)]).text
                     == "A first row of a paragraph ends here.")
        let blockless = PixelJoin(previous: (CGRect(x: 0, y: 0, width: 100, height: 14), "a row"), next: (CGRect(x: 0, y: 20, width: 100, height: 14), "next"),
                                  blockRight: nil)
        precondition(!blockless.soft && !blockless.glued, "no other row to go by: no wrap")
        // A full row that ends a sentence isn't a word wrapped mid-way.
        let sentence = FakeSource([line("This full row ends a sentence.", row: 0), line("Another one starts here", row: 1)])
        precondition(read(sentence, [row("This full row ends a sentence.", 0), row("Another one starts here", 1)]).text
                     == "This full row ends a sentence.\nAnother one starts here")
        // The next row indented further than the first: not a soft wrap.
        let indentedNext = FakeSource([line("A full row of ordinary text", row: 0), line("an indented row", row: 1, x: 140, width: 200)])
        indentedNext.gaps["A full row of ordinary text|an indented row"] = " "
        precondition(read(indentedNext, [row("A full row of ordinary text", 0), row("an indented row", 1, x: 142, width: 196)]).text
                     == "A full row of ordinary text\nan indented row")
        // WebKit keeps a paragraph's end in the line itself ("until evening.\n\n"), with an empty gap.
        let ends = FakeSource([line("until evening.", row: 0, width: 100, trailing: "\n\n"), line("Next paragraph starts", row: 2)])
        precondition(read(ends, [row("until evening.", 0, width: 96), row("Next paragraph starts", 2)]).text == "until evening.\n\nNext paragraph starts")
        // A word the page wrapped mid-way (a URL) joins with nothing.
        let url = FakeSource([line("https://example.com/a/very/long/", row: 0), line("path/to/the/page", row: 1)])
        precondition(read(url, [row("https://example.com/a/very/long/", 0), row("path/to/the/page", 1)]).text
                     == "https://example.com/a/very/long/path/to/the/page")

        // Vision split one row into two anchors: one app line, both OCR pieces checked together.
        let split = FakeSource([line("Name and value on one line", row: 0)])
        let pieces = read(split, [row("Name and", 0, x: 112, width: 80), row("value on one line", 0, x: 220, width: 180)])
        precondition(pieces.verdict == .used && pieces.text == "Name and value on one line", "split: \(pieces)")
        precondition(split.calls == 2, "no gap query for one line")

        // A line above the previous one (another column) starts a new line without asking for a gap.
        let columns = FakeSource([line("Right column words", row: 1, x: 320, width: 160), line("Left column words", row: 0, width: 150)])
        let mixed = read(columns, [row("Right column words", 1, x: 322, width: 156), row("Left column words", 0, width: 146)])
        precondition(mixed.text == "Right column words\nLeft column words" && columns.calls == 2, "columns: \(mixed)")

        // Text between two lines that the selection didn't show: a new line, nothing invented.
        let skipped = FakeSource([line("Top line of text", row: 0), line("Bottom line of text", row: 2)])
        skipped.gaps["Top line of text|Bottom line of text"] = "\nmiddle line\n"
        precondition(read(skipped, [row("Top line of text", 0), row("Bottom line of text", 2)]).text == "Top line of text\nBottom line of text")

        // Code in a <pre>: indentation the app has after a break stays, relative to the first line.
        var body = line("return value", row: 1)
        body.leading = "    "
        var head = line("func example() {", row: 0)
        head.leading = "  "
        let code = FakeSource([head, body, line("}", row: 2, width: 10)])
        code.gaps["func example() {|return value"] = "\n"
        code.gaps["return value|}"] = "\n  "
        let indented = read(code, [row("func example() {", 0), row("return value", 1), row("}", 2, width: 8)])
        precondition(indented.text == "func example() {\n  return value\n}", "code: \(indented)")
        precondition(sourceIndent(" ") == "" && sourceIndent("\t") == "\t" && sourceIndent(" x") == "")

        // Soft hyphens and zero-width spaces never reach the clipboard.
        let hidden = FakeSource([line("hyphen\u{00AD}ation zero\u{200B}width", row: 0)])
        precondition(read(hidden, [row("hyphenation zerowidth", 0)]).text == "hyphenation zerowidth")
    }

    static func gate() {
        precondition(sourceLineAgrees("Hello world", "Hello world"))
        precondition(sourceLineAgrees("ls -la ~/Documents", "1s -1a ~/Documents"), "look-alikes fold")
        precondition(sourceLineAgrees("It’s a “quoted” word—really", "It's a \"quoted\" word-really"), "quote and dash variants")
        precondition(sourceLineAgrees("Illegal value in the Log", "1llegal va1ue in the log"), "look-alikes and case")
        precondition(!sourceLineAgrees("A sentence with one misread character in it", "A sentence with one mlsread charactor in it"),
                     "other misreads: the pixels' reading stays")
        // Short words must be the same word, and no edit adds or drops a prefix.
        for (app, pixels) in [("It is now done", "It is not done"), ("Turn it on here", "Turn it in here"), ("This is safe", "This is unsafe"),
                              ("This is unsafe", "This is safe"), ("a valid entry", "a invalid entry"), ("the blocking call", "the nonblocking call"),
                              ("can go", "con go"), ("as is", "is is")] {
            precondition(!sourceLineAgrees(app, pixels), "\(app) vs \(pixels)")
        }
        precondition(sourceLineAgrees("Version v1.2 costs 10%", "Version vl.2 costs 1O%"), "look-alikes inside numbers")
        // Digits, signs and symbols must match: one free edit is not for them.
        for (app, pixels) in [("Growth was 5.2% this year", "Growth was -5.2% this year"), ("Growth was -5.2%", "Growth was 5.2%"),
                              ("Price $5 today", "Price S5 today"), ("Total 1,250 items", "Total 1,350 items"),
                              ("Rate 4.5 now", "Rate 45 now"), ("a + b", "a - b"), ("x = 1", "x - 1"), ("Room 42", "Room 4Z")] {
            precondition(!sourceLineAgrees(app, pixels), "\(app) vs \(pixels)")
        }
        // The same words in the same order: a dropped "not" fails, however long the line.
        precondition(!sourceLineAgrees("The change is not ready", "The change is ready"))
        precondition(!sourceLineAgrees("The new build on this machine is not ready for the release we planned today",
                                       "The new build on this machine is ready for the release we planned today"), "a 15-word line")
        precondition(!sourceLineAgrees("is", "is not"))
        precondition(!sourceLineAgrees("one two three", "one three two"), "order")
        precondition(!sourceLineAgrees("Read more about the new release", "Read more"), "hidden words in the line")
        precondition(!sourceLineAgrees("Helloworld", "Hello world"), "two runs read as one word")
        precondition(!sourceLineAgrees("Monday 14 March", "Tuesday 15 April"))
        precondition(!sourceLineAgrees("", "x") && !sourceLineAgrees("x", ""))
    }

    static func geometry() {
        let box = CGRect(x: 110, y: 110, width: 300, height: 16)
        precondition(lineFitsSelection(box, selection))
        precondition(lineFitsSelection(box.offsetBy(dx: -11.5, dy: 0), selection), "within a fraction of a glyph")
        precondition(!lineFitsSelection(box.offsetBy(dx: -14, dy: 0), selection), "a glyph past the left edge")
        precondition(!lineFitsSelection(CGRect(x: 110, y: 110, width: 395, height: 16), selection), "a glyph past the right edge")
        precondition(lineFitsSelection(CGRect(x: 110, y: 96, width: 300, height: 16), selection), "ascent above a tight selection")
        precondition(!lineFitsSelection(CGRect(x: 110, y: 90, width: 300, height: 16), selection), "a row cut in half")
        precondition(!lineFitsSelection(.null, selection) && !lineFitsSelection(.zero, selection))
    }

    static func harm() {
        // AX text from outside the rectangle: the app's line runs past the selection's right edge.
        let wide = FakeSource([line("Visible part and then more text past the edge", row: 0, width: 420)])
        let outside = read(wide, [row("Visible part and then more", 0)])
        precondition(outside.verdict == .outside && outside.text == nil && outside.candidate == nil, "outside: \(outside)")

        // AX text that disagrees with the OCR (a stale page, an overlay the pixels show).
        let stale = FakeSource([line("Yesterday's headline about markets", row: 0)])
        let differs = read(stale, [row("Cookie settings and preferences", 0)])
        precondition(differs.verdict == .disagreed && differs.text == nil && differs.candidate == "Yesterday's headline about markets",
                     "disagrees: \(differs)")
        // One good row doesn't carry a bad one.
        let mixed = FakeSource([line("A line that matches exactly", row: 0), line("Another line the app reports", row: 1)])
        precondition(read(mixed, [row("A line that matches exactly", 0), row("Something else on screen", 1)]).verdict == .disagreed)

        // A slow app: each call takes 0.2 s of a 0.3 s budget; the second call ends the read.
        let slow = FakeSource([line("First row of text", row: 0), line("Second row of text", row: 1), line("Third row", row: 2)])
        slow.perCall = 0.2
        let late = read(slow, [row("First row of text", 0), row("Second row of text", 1), row("Third row", 2)])
        precondition(late.verdict == .slow && late.text == nil, "slow: \(late)")
        precondition(slow.calls == 2, "no calls after the budget ran out: \(slow.calls)")
        // One call that comes back after the deadline counts as slow, even with an answer.
        let stuck = FakeSource([line("Only row", row: 0)])
        stuck.perCall = 0.5
        precondition(read(stuck, [row("Only row", 0)]).verdict == .slow)

        // An app that refuses accessibility (or has no web area here).
        let refusing = FakeSource([line("Some text", row: 0)])
        refusing.refuses = true
        let refused = read(refusing, [row("Some text", 0)])
        precondition(refused.verdict == .unsupported && refused.text == nil)

        // The nearest text somewhere else isn't the text under the anchor.
        let far = FakeSource([line("Text far below the selection", row: 6)])
        precondition(read(far, [row("Text far below the selection", 0)]).verdict == .unsupported)

        // Rows that don't line up with the app's lines (the same line again after another).
        let twice = FakeSource([line("Line one text", row: 0), line("Line two text", row: 1)])
        precondition(read(twice, [row("Line one text", 0), row("Line two text", 1), row("Line one text", 0)]).verdict == .unsupported)

        // Nothing to anchor on, or too many rows to read in time.
        precondition(read(FakeSource([]), []).verdict == .unsupported)
        precondition(read(FakeSource([]), Array(repeating: row("x", 0), count: 81)).verdict == .unsupported)
        // A row outside the selection (bad metadata) is never read.
        let off = FakeSource([line("Text", row: 0)])
        precondition(read(off, [(CGRect(x: 10, y: 10, width: 50, height: 14), "Text")]).verdict == .unsupported && off.calls == 0)
    }

    static func switches() {
        let memory = AccessibilitySwitchMemory()
        var writes: [String] = []
        let launch = Date(timeIntervalSinceReferenceDate: 1000)
        func prepare(_ pid: pid_t, _ bundle: String?, launched: Date? = launch, allowed: Bool = true, on: Bool? = false) -> Bool {
            memory.prepare(pid: pid, launched: launched, bundleID: bundle, allowed: allowed,
                           read: { _ in on }, write: { writes.append("\(pid):\($0)"); return true })
        }
        precondition(prepare(10, "com.tinyspeck.slackmacgap"), "Slack: switched on, the first time")
        precondition(!prepare(10, "com.tinyspeck.slackmacgap") && writes == ["10:AXManualAccessibility"], "once per launch")
        precondition(prepare(10, "com.tinyspeck.slackmacgap", launched: Date(timeIntervalSinceReferenceDate: 2000)), "a relaunch with the same pid")
        writes.removeAll()
        for bundle in ["com.google.Chrome", "company.thebrowser.Browser", "com.brave.Browser", "com.microsoft.VSCode",
                       "com.apple.Safari", "com.apple.TextEdit", nil] as [String?] {
            precondition(!prepare(20, bundle), "never switched: \(bundle ?? "nil")")
        }
        precondition(!prepare(30, "com.hnc.Discord", allowed: false), "the setting is off")
        precondition(!prepare(31, "notion.id", on: true), "already on: left alone")
        precondition(writes.isEmpty, "\(writes)")
        precondition(AccessibilitySwitch.attribute(for: "com.google.Chrome") == nil, "Chrome never gets AXEnhancedUserInterface")
    }
}

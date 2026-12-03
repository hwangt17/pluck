import AppKit

// ⌥C over a terminal: Claude Code (Ink) word-wraps at the window's width, so the screen rows are
// not the text's lines. These render Claude-Code-shaped text into a fake terminal window of N
// columns (SF Mono and Menlo, 1x and 2x, a few insets and scroll-bar widths), run Pluck's real
// recognition with the window's place, and compare to the text it was made from. Code, a listing
// and a diff must come back exactly as they do without the window.
// Run: ./test.sh

private var failures = 0
private func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() {
        failures += 1
        print("  FAIL (line \(line)): \(message)")
    }
}

/// Claude Code's layout: a 2-cell margin, words wrapped up to the last cell, a list item's wrapped
/// rows back at the item's own indent, a word longer than a row cut at the edge. Blocks are
/// separated by a blank row; each line of a block is a paragraph or a list item.
private func inkRows(_ blocks: [String], columns: Int) -> [String] {
    var rows: [String] = []
    for (index, block) in blocks.enumerated() {
        if index > 0 { rows.append("") }
        for item in block.components(separatedBy: "\n") {
            var row = "  ", hasWord = false
            for piece in item.split(separator: " ") {
                var word = String(piece)
                if hasWord, row.count + 1 + word.count <= columns { row += " " + word; continue }
                if hasWord { rows.append(row); row = "  " }
                while row.count + word.count > columns {
                    let take = columns - row.count
                    rows.append(row + word.prefix(take))
                    row = "  "
                    word = String(word.dropFirst(take))
                }
                row += word
                hasWord = true
            }
            rows.append(row)
        }
    }
    return rows
}

private struct Window {
    let image: CGImage
    /// The window's width in points, and the cell width.
    let width: CGFloat, cell: CGFloat
}

/// A terminal window `columns` wide: `left` and `right` points of chrome beside the cells.
private func terminalWindow(_ rows: [String], columns: Int, font: NSFont, scale: CGFloat, left: CGFloat, right: CGFloat, dark: Bool) -> Window {
    let cell = ("M" as NSString).size(withAttributes: [.font: font]).width
    let lineHeight = (font.ascender - font.descender + font.leading).rounded(.up) + 1
    let width = left + CGFloat(columns) * cell + right
    let height = CGFloat(rows.count) * lineHeight + 8
    let context = CGContext(data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: scale, y: scale)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
    context.translateBy(x: 0, y: height); context.scaleBy(x: 1, y: -1)
    (dark ? NSColor(white: 0.1, alpha: 1) : NSColor.white).setFill()
    NSRect(x: 0, y: 0, width: width, height: height).fill()
    let color = dark ? NSColor(white: 0.9, alpha: 1) : NSColor.black
    for (index, row) in rows.enumerated() {
        (row as NSString).draw(at: NSPoint(x: left, y: 4 + CGFloat(index) * lineHeight), withAttributes: [.font: font, .foregroundColor: color])
    }
    NSGraphicsContext.restoreGraphicsState()
    return Window(image: context.makeImage()!, width: width, cell: cell)
}

/// Levenshtein distance over characters.
private func distance(_ a: String, _ b: String) -> Int {
    let a = Array(a), b = Array(b)
    if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
    var previous = Array(0...b.count)
    for i in 1...a.count {
        var current = [i] + Array(repeating: 0, count: b.count)
        for j in 1...b.count {
            current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
        }
        previous = current
    }
    return previous[b.count]
}

/// Same lines (exactly), each line's characters within 3% (OCR misreads a glyph now and then).
private func matches(_ text: String, _ truth: [String]) -> Bool {
    let lines = text.components(separatedBy: "\n")
    guard lines.count == truth.count else { return false }
    return zip(lines, truth).allSatisfy { distance($0, $1) * 100 <= max(3, $1.count * 3) }
}

private let claude = [
    "Run 7 keeps case k-14 beside the verdict: all six sessions asked for the status at call 3, which is what the guide itself says to do for a status question (docs/guide.md:18). Five reviewers looked and four of five say k-14 should not decide run 7 as built.",
    "1. Past results stay as recorded: k-14 failed in runs 3, 6 and 21, and the archive keeps every one of those transcripts unchanged.\n"
        // At 160 columns this row ends after "project-loop;", as in a real copy (3 Dec).
        + "2. A fresh agent that has seen no results and no k-14 text writes one new case in plain operator words, asking to run or record a cycle; key project-loop; kept outside the repo like k-03 and k-09. The hub checks the case and key before run 7.\n"
        + "3. If preparing the new case would push run 7 past the deadline, say so first and I pick.",
    "- The hub checks the case and the key before run 7 and refuses a case that names a result it has seen.\n"
        + "- Details: https://github.com/example/pluck/blob/main/Sources/CopyFormat.swift?plain=1#L120-L180&view=blame&context=run-seven-review are in the review.",
]

private let harm: [(name: String, rows: [String])] = [
    ("code", ["func fix(_ text: String, context: FormatContext = FormatContext()) -> FormatFix? {",
              "    guard !text.isEmpty, text.utf8.count <= maxBytes else { return nil }",
              "    var normalized = text.replacingOccurrences(of: \"\\r\\n\", with: \"\\n\")",
              "    let endsWithNewline = normalized.hasSuffix(\"\\n\")",
              "    if endsWithNewline { normalized.removeLast() }",
              "    return FormatFix(text: normalized, changes: [\"Joined 2 wrapped lines\", \"Margin removed\"])",
              "}"]),
    ("ls -la", ["$ ls -la ~/code/ScreenCopy/Sources",
                "total 1184",
                "drwxr-xr-x  36 devops  staff   1152 Dec  3 21:40 .",
                "drwxr-xr-x  18 devops  staff    576 Dec  3 20:15 ..",
                "-rw-r--r--   1 devops  staff  37811 Dec  3 21:40 App.swift",
                "-rw-r--r--   1 devops  staff  24120 Dec  3 22:27 CopyFormat.swift",
                "-rw-r--r--   1 devops  staff  49870 Dec  3 21:58 Recognition.swift"]),
    ("diff", ["diff --git a/Sources/CopyFormat.swift b/Sources/CopyFormat.swift",
              "@@ -286,7 +286,7 @@ private struct Fixer {",
              "         guard margin == 2 else { return false }",
              "         let widths = filled.map { $0.element.width }",
              "-        return context.paneWidths.contains { widest <= $0 && widest >= $0 - 6 }",
              "+        return context.paneWidths.contains { widest <= $0 && widest >= $0 - 8 && $0 >= 30 }",
              "     }"]),
]

private let verbose = ProcessInfo.processInfo.environment["PLUCK_REFLOW_VERBOSE"] != nil

@main
struct TerminalReflowTests {
    static func main() throws {
        _ = NSApplication.shared
        let truth = claude.flatMap { $0.components(separatedBy: "\n") + [""] }.dropLast().map { $0 }
        // (font, scale, columns, chrome left/right, dark, crop to the first word)
        let cases: [(NSFont, CGFloat, Int, CGFloat, CGFloat, Bool, Bool)] = [
            (NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), 1, 100, 5, 5, true, false),
            (NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), 2, 160, 2, 17, false, true),
            (NSFont(name: "Menlo", size: 12)!, 1, 160, 5, 20, false, true),
            (NSFont(name: "Menlo", size: 11)!, 2, 100, 0.5, 0.5, false, false),
        ]
        for (font, scale, columns, left, right, dark, crop) in cases {
            let label = "\(font.fontName) \(Int(font.pointSize))pt \(Int(scale))x \(columns) cols chrome \(left)/\(right)\(crop ? " cropped" : "")"
            let rows = inkRows(claude, columns: columns)
            let window = terminalWindow(rows, columns: columns, font: font, scale: scale, left: left, right: right, dark: dark)
            var image = window.image
            var frame = TerminalWindow(left: 0, right: 1)
            if crop {
                // The selection starts at the first word (column 2) and ends inside the window's right edge.
                let x0 = left + 1.8 * window.cell, x1 = window.width - right / 2
                image = image.cropping(to: CGRect(x: x0 * scale, y: 0, width: (x1 - x0) * scale, height: CGFloat(image.height)))!
                frame = TerminalWindow(left: -x0 / (x1 - x0), right: (window.width - x0) / (x1 - x0))
            }
            var reported = 0
            let text = try recognizeCapture(image, asTable: false, terminal: frame, reportColumns: { reported = $0 }).string(forType: .string) ?? ""
            check(reported >= columns && reported <= columns + 3, "\(label): window read as \(reported) columns")
            check(matches(text, truth), "\(label): rows not joined back:\n\(text)")
            if columns == 100 && !dark {
                // Without the window Pluck joins only some prose rows (list items keep their rows).
                let rowsOnly = try recognizeCapture(image, asTable: false).string(forType: .string) ?? ""
                check(!matches(rowsOnly, truth), "\(label): joined as well without the window")
                if verbose { print(rowsOnly) }
            }
        }

        // Do no harm: code, a listing and a diff, at the shell's column 0 in a window one cell wider
        // than the longest row, and behind Claude Code's margin in a wider window.
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        for (name, rows) in harm {
            for (scale, margin) in [(CGFloat(1), ""), (CGFloat(2), "  ")] {
                let columns = (rows.map(\.count).max() ?? 0) + (margin.isEmpty ? 1 : 14)
                let window = terminalWindow(rows.map { margin + $0 }, columns: columns, font: font, scale: scale, left: 5, right: 5, dark: false)
                let plain = try recognizeCapture(window.image, asTable: false).string(forType: .string) ?? ""
                let framed = try recognizeCapture(window.image, asTable: false, terminal: TerminalWindow(left: 0, right: 1)).string(forType: .string) ?? ""
                check(plain == framed, "\(name) at \(Int(scale))x changed:\n\(framed)\n--- without the window:\n\(plain)")
            }
        }

        if failures > 0 { print("TerminalReflowTests: \(failures) failed"); exit(1) }
        print("TerminalReflowTests passed")
    }
}

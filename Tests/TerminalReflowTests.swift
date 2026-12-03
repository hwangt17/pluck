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
            let text = try recognizeCapture(image, asTable: false, terminal: frame, reportReflow: { reported = $0.columns }).string(forType: .string) ?? ""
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

        // Do no harm where a row only seems to reach the window's edge. Each must come back exactly as
        // it does without the window (or, where Claude Code cut a long word, with that word whole).
        func unchanged(_ label: String, _ image: CGImage, _ frame: TerminalWindow) throws {
            let plain = try recognizeCapture(image, asTable: false).string(forType: .string) ?? ""
            let framed = try recognizeCapture(image, asTable: false, terminal: frame).string(forType: .string) ?? ""
            check(plain == framed, "\(label) changed:\n\(framed)\n--- without the window:\n\(plain)")
        }
        // Output cut at the window's last cell (ps aux, htop, less -S, an editor without wrapping), at the
        // shell's column 0 and behind a 2-cell margin, cut at the last cell and one short of it.
        let listing = ["USER   PID  %CPU %MEM COMMAND",
                       "devops 4182  12.0  3.1 /Applications/Visual Studio Code.app/Contents/MacOS/Electron --type=renderer --enable-features=Something",
                       "devops 4190   8.4  1.2 /usr/local/bin/node /Users/devops/code/app/node_modules/.bin/vite --port 5173 --host 127.0.0.1 --strict",
                       "root    311   2.1  0.4 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer -daemon and more words",
                       "devops 5521   1.0  0.2 /bin/zsh -l -c source /Users/devops/.zshrc and then run the long build script with many flags set",
                       "devops 6604   0.4  0.1 tmux new-session -A -s main with a status line and a very long option list after it here"]
        let prose = ["  The release notes describe every change that went into this version of the app and why",
                     "  Each section lists the pull requests that were merged and the people who reviewed them all",
                     "  Some entries link to the design documents that explain the larger decisions in more depth",
                     "  The last section thanks everyone who reported a bug or suggested an improvement this cycle",
                     "  Older notes stay in the archive so that nobody has to dig through the history to find them"]
        for (name, rows) in [("ps aux", listing), ("less -S", prose)] {
            for columns in [70, 80] {
                for short in [0, 1] {
                    let cut = rows.map { String($0.prefix(columns - short)) }
                    let window = terminalWindow(cut, columns: columns, font: font, scale: 1, left: 5, right: 5, dark: true)
                    try unchanged("\(name) cut at \(columns - short) of \(columns)", window.image, TerminalWindow(left: 0, right: 1))
                }
            }
        }
        // A long URL and a hash wider than the window, hard-wrapped by the terminal (column 0) or cut by
        // Claude Code (margin 2), with the window read one cell wider than it is.
        let url = "https://github.com/example/pluck/blob/main/Sources/CopyFormat.swift?plain=1#L120-L180&view=blame&context=run-seven-review-again"
        let hash = "sha256:9f1c0e7a3b4d500c1e0a8f20d0b6c3e0a4f9d0109f1c0e7a3b4d500c1e0a8f20d0b6c3e0a4f9d0109f1c0e7a3b4d500c1e0a8f20d0b6c3e0a4f9d010"
        for margin in ["", "  "] {
            let columns = 64
            var rows = ["\(margin)Fetch it from the link below and check the digest:"]
            for token in [url, hash] {
                var rest = Substring(token)
                while !rest.isEmpty {
                    let take = columns - margin.count
                    rows.append(margin + rest.prefix(take))
                    rest = rest.dropFirst(take)
                }
            }
            rows.append("\(margin)Then run the installer.")
            let window = terminalWindow(rows, columns: columns, font: font, scale: 2, left: 5, right: 5, dark: false)
            let wider = TerminalWindow(left: 0, right: (window.width + window.cell) / window.width)
            let plain = try recognizeCapture(window.image, asTable: false).string(forType: .string) ?? ""
            let framed = try recognizeCapture(window.image, asTable: false, terminal: wider).string(forType: .string) ?? ""
            if verbose { print("margin \(margin.count):\n\(framed)\n--- without:\n\(plain)") }
            // Either left as it was, or the URL and the hash came back whole (no space put inside either).
            let squeezed = framed.replacingOccurrences(of: "\n", with: "")
            check(plain == framed || squeezed.contains(url) && squeezed.contains(hash) && !framed.contains(String(url.prefix(20)) + " "),
                  "margin \(margin.count): a cut token joined wrong:\n\(framed)")
            if margin.isEmpty { check(plain == framed, "hard-wrapped at column 0 changed:\n\(framed)\n--- without the window:\n\(plain)") }
        }
        // Two panes side by side (tmux, iTerm2, Ghostty): Claude Code in each, the right one hard-wrapping a
        // path. Captures of the right pane alone and of both panes; and a selection that stops mid-window.
        let leftRows = inkRows([claude[0]], columns: 78)
        let rightRows = inkRows([claude[1]], columns: 79) + ["/Users/devops/code/ScreenCopy/Sources/Recognition.swift:1240:12: warning: unused var",
                                                              "iable 'grid' was never used; consider replacing with '_' or removing it"]
        let height = max(leftRows.count, rightRows.count)
        let split = (0..<height).map { index -> String in
            let left = index < leftRows.count ? leftRows[index] : ""
            let right = index < rightRows.count ? rightRows[index] : ""
            return left.padding(toLength: 78, withPad: " ", startingAt: 0) + "│" + right
        }
        let panes = terminalWindow(split, columns: 158, font: font, scale: 1, left: 5, right: 5, dark: true)
        let x0 = 5 + 79 * panes.cell
        let rightPane = panes.image.cropping(to: CGRect(x: x0, y: 0, width: panes.width - x0, height: CGFloat(panes.image.height)))!
        try unchanged("right pane", rightPane, TerminalWindow(left: -x0 / (panes.width - x0), right: panes.width / (panes.width - x0)))
        try unchanged("both panes", panes.image, TerminalWindow(left: 0, right: 1))
        let wide = terminalWindow(inkRows(claude, columns: 160), columns: 160, font: font, scale: 1, left: 5, right: 5, dark: false)
        let x1 = 5 + 120.4 * wide.cell
        let clipped = wide.image.cropping(to: CGRect(x: 0, y: 0, width: x1, height: CGFloat(wide.image.height)))!
        try unchanged("selection ending mid-window", clipped, TerminalWindow(left: 0, right: wide.width / x1))

        if failures > 0 { print("TerminalReflowTests: \(failures) failed"); exit(1) }
        print("TerminalReflowTests passed")
    }
}

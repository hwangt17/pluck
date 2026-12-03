import Foundation

// Keep the format: text copied from a terminal arrives broken at the pane's width, padded with
// spaces, indented by a TUI's margin and decorated with Claude Code's marks (⏺ ⎿ ✻) and box tables.
// This puts it back the way it was meant: lines the terminal or Claude Code wrapped are joined,
// intentional breaks, lists and code keep their lines, box tables become Markdown.
//
// Pure Foundation, no AppKit: `CopyFormat.fix` takes the copied text and what is known about the
// terminal (tmux pane widths, whether tmux already rejoined its own wraps) and returns the fixed
// text with a list of what changed, or nil when there's nothing worth changing.

/// What fixing a copy did.
struct FormatFix: Equatable {
    var text: String
    /// "Joined 6 wrapped lines", "Table as Markdown", "Claude Code marks removed"…
    var changes: [String]
    /// One line for History: "Joined 6 wrapped lines · Table as Markdown".
    var summary: String { changes.joined(separator: " · ") }
}

/// What is known about where the copy came from.
struct FormatContext: Equatable {
    /// Widths (in cells) of the terminal panes the copy may come from, when tmux is running.
    var paneWidths: [Int] = []
    /// The text came from `tmux capture-pane -J`: tmux already joined the rows it wrapped.
    var terminalWrapsResolved = false
    /// Only act on clear signs (Claude Code marks, or tmux found the text): for editors that also
    /// have a terminal (VS Code, Cursor).
    var strict = false
    /// The rows came from reading a terminal window's pixels (⌥C), not from the terminal's own copy:
    /// only Claude Code's (Ink's) word wraps are put back, and nothing else changes. No terminal
    /// wraps (the window's width is measured, so a listing cut at the edge would look wrapped), no
    /// tables, marks or bullets (the copy shows what the screen showed).
    var inkWrapsOnly = false
}

// MARK: - Cell widths

/// Terminal cells a character takes: 2 for East Asian wide and emoji, 0 for combining marks.
func terminalCellWidth(_ character: Character) -> Int {
    guard let first = character.unicodeScalars.first else { return 0 }
    let value = first.value
    if value < 0x300 { return value < 0x20 || value == 0x7F ? 0 : 1 }
    switch first.properties.generalCategory {
    case .nonspacingMark, .enclosingMark: return 0
    default: break
    }
    if isWideScalar(value) { return 2 }
    if character.unicodeScalars.contains(where: { $0.value == 0xFE0F }) || first.properties.isEmojiPresentation { return 2 }
    return 1
}

private func isWideScalar(_ v: UInt32) -> Bool {
    switch v {
    case 0x1100...0x115F, 0x2329...0x232A, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
         0xA000...0xA4CF, 0xA960...0xA97F, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE10...0xFE19, 0xFE30...0xFE6F,
         0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F300...0x1F64F, 0x1F900...0x1F9FF, 0x20000...0x2FFFD, 0x30000...0x3FFFD:
        return true
    default:
        return false
    }
}

/// Display width in terminal cells (tabs stop every 8 cells).
func terminalWidth<S: StringProtocol>(_ text: S) -> Int {
    var width = 0
    for character in text {
        if character == "\t" { width += 8 - width % 8 } else { width += terminalCellWidth(character) }
    }
    return width
}

// MARK: - Fixing

enum CopyFormat {
    /// Claude Code's marks at the start of a line: message, tool result, spinner.
    /// (Not ●: Jest and other test runners start lines with it.)
    static let chromeGlyphs: Set<Character> = ["⏺", "⎿", "✻", "✽", "✶", "✳", "✢", "⎯"]
    /// The biggest copy worth looking at.
    static let maxBytes = 256 * 1024

    /// The fixed text, or nil when the copy is fine as it is (or only had trailing spaces).
    static func fix(_ text: String, context: FormatContext = FormatContext()) -> FormatFix? {
        guard !text.isEmpty, text.utf8.count <= maxBytes else { return nil }
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let endsWithNewline = normalized.hasSuffix("\n")
        if endsWithNewline { normalized.removeLast() }
        let raw = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        let lines = raw.map { trimTrailing($0) }
        // One line has nothing to join; trailing spaces alone aren't worth a pop-up.
        guard lines.count > 1 else { return nil }
        var context = context
        if context.paneWidths.isEmpty, let width = paddedWidth(raw) { context.paneWidths = [width] }
        var fixer = Fixer(lines: lines, context: context)
        guard let fixed = fixer.run() else { return nil }
        let output = fixed.text + (endsWithNewline ? "\n" : "")
        let baseline = lines.joined(separator: "\n") + (endsWithNewline ? "\n" : "")
        guard output != baseline, !fixed.changes.isEmpty else { return nil }
        return FormatFix(text: output, changes: fixed.changes)
    }

    /// The terminal's width, read from the copy itself: Terminal.app keeps the spaces a TUI drew to the
    /// end of each row, so two or more rows padded out to the same widest width give it away. Used when
    /// tmux can't say (the session runs on another Mac over ssh, or outside tmux).
    static func paddedWidth(_ raw: [Substring]) -> Int? {
        let widths = raw.map { terminalWidth($0) }
        guard let widest = widths.max(), widest >= 40 else { return nil }
        let padded = zip(raw, widths).filter { $0.1 == widest && $0.0.hasSuffix(" ") }.count
        let full = widths.filter { $0 == widest }.count
        return padded >= 1 && full >= 2 ? widest : nil
    }

    static func trimTrailing<S: StringProtocol>(_ line: S) -> String {
        var end = line.endIndex
        while end > line.startIndex {
            let before = line.index(before: end)
            guard line[before] == " " || line[before] == "\t" || line[before] == "\u{00A0}" else { break }
            end = before
        }
        return String(line[line.startIndex..<end])
    }
}

/// One row as copied, after Claude Code's marks became spaces (so columns stay where they were).
private struct Row {
    var text: String
    var width: Int
    var indent: Int
    /// A Markdown table row made from a box table, or a box/rule line: never joined.
    var locked = false

    init(_ text: String, locked: Bool = false) {
        self.text = text
        width = terminalWidth(text)
        indent = terminalWidth(text.prefix { $0 == " " || $0 == "\t" })
        self.locked = locked
    }

    var isBlank: Bool { text.allSatisfy { $0 == " " || $0 == "\t" } }
    var content: Substring { text.drop { $0 == " " || $0 == "\t" } }
}

private enum Join: Equatable {
    case none
    /// Joined with nothing between (a character wrap). `dropIndent`: the next row's hanging indent goes.
    case tight(dropIndent: Bool)
    /// Joined with one space (a word wrap); the next row's indent goes.
    case space
}

private struct Fixer {
    var rows: [Row]
    let context: FormatContext
    var changes: [String] = []
    var chrome = false
    var tables = 0

    init(lines: [String], context: FormatContext) {
        rows = lines.map { Row($0) }
        self.context = context
    }

    mutating func run() -> (text: String, changes: [String])? {
        if context.inkWrapsOnly { return inkWrapsOnly() }
        let framed = stripInputBox()
        chrome = stripChrome() || framed
        tables = convertTables()
        // A box table behind a uniform margin is a TUI's drawing too.
        let marked = chrome || tables > 0 && hasUniformMargin()
        // No marks: Claude Code's 2-cell margin and width are only a hint. Act on them only when some
        // paragraph really wrapped (a join the fit test finds), never on margin alone.
        var ink = marked
        if !marked, inkWidthMatches(), wordWrapJoins(skipping: [Join](repeating: .none, count: rows.count)).contains(where: { $0.1 != .none }) {
            ink = true
        }
        // VS Code / Cursor: only clear signs (Claude Code's marks, or tmux found the copy).
        if context.strict && !chrome && !context.terminalWrapsResolved { return nil }
        var joins = [Join](repeating: .none, count: rows.count)
        var charJoins = 0
        var wordJoins = 0
        // Claude Code (Ink) draws to the pane's width and never past it: its rows are not terminal wraps.
        if !context.terminalWrapsResolved && !chrome && !ink {
            for (index, join) in characterWrapJoins() where join != .none {
                joins[index] = join
                charJoins += 1
            }
        }
        // tmux is running but these rows stop short of every pane's edge and nothing says Claude Code:
        // likely a rectangle cut out of the screen, where a URL's "continuation" is a different part.
        let clipped = !context.paneWidths.isEmpty && maxWidth < (context.paneWidths.max() ?? 0) - 1 && !ink
        for (index, join) in (clipped ? [] : shapeJoins()) where joins[index] == .none && join != .none {
            joins[index] = join
            charJoins += 1
        }
        if ink {
            if bulletsToDashes() { /* counted with the marks */ }
            for (index, join) in wordWrapJoins(skipping: joins) where joins[index] == .none && join != .none {
                joins[index] = join
                wordJoins += 1
            }
        }
        var output = merge(joins)
        if ink { output = removeMargin(output) }
        let joined = charJoins + wordJoins
        if joined > 0 { changes.append(joined == 1 ? "Joined 1 wrapped line" : "Joined \(joined) wrapped lines") }
        if tables > 0 { changes.append(tables == 1 ? "Table as Markdown" : "\(tables) tables as Markdown") }
        if chrome { changes.append("Claude Code marks removed") }
        if changes.isEmpty, ink { changes.append("Margin removed") }
        return (output.joined(separator: "\n"), changes)
    }

    // MARK: Claude Code marks

    /// The ╭─╮ │ > … │ ╰─╯ frame of Claude Code's input box: the frame goes, the text stays.
    mutating func stripInputBox() -> Bool {
        var changed = false
        var inside = false
        var index = 0
        while index < rows.count {
            let content = rows[index].content
            if content.hasPrefix("╭─"), content.hasSuffix("╮") {
                rows.remove(at: index); inside = true; changed = true; continue
            }
            if content.hasPrefix("╰─"), content.hasSuffix("╯") {
                rows.remove(at: index); inside = false; changed = true; continue
            }
            if inside, content.hasPrefix("│"), content.hasSuffix("│") {
                // Keep the columns: the frame and the prompt become spaces.
                let margin = String(repeating: " ", count: rows[index].indent)
                var inner = String(content.dropFirst().dropLast())
                if inner.hasPrefix(" > ") { inner = "   " + inner.dropFirst(3) }
                rows[index] = Row(CopyFormat.trimTrailing(margin + " " + inner))
            }
            index += 1
        }
        return changed
    }

    /// ⏺ ⎿ ✻ … at the start of a line become spaces, so continuation lines still line up.
    mutating func stripChrome() -> Bool {
        var changed = false
        for index in rows.indices {
            let text = rows[index].text
            guard let first = text.firstIndex(where: { $0 != " " }), CopyFormat.chromeGlyphs.contains(text[first]) else { continue }
            let after = text.index(after: first)
            guard after == text.endIndex || text[after] == " " else { continue }
            var replaced = text
            replaced.replaceSubrange(first..<after, with: " ")
            rows[index] = Row(CopyFormat.trimTrailing(replaced))
            changed = true
        }
        return changed
    }

    /// "• item" → "- item" (Markdown bullets).
    mutating func bulletsToDashes() -> Bool {
        var changed = false
        for index in rows.indices where !rows[index].locked {
            let text = rows[index].text
            guard let first = text.firstIndex(where: { $0 != " " }), text[first] == "•" else { continue }
            let after = text.index(after: first)
            guard after < text.endIndex, text[after] == " " else { continue }
            var replaced = text
            replaced.replaceSubrange(first..<after, with: "-")
            rows[index] = Row(replaced)
            changed = true
        }
        return changed
    }

    // MARK: Widths

    /// The widest rows, the way a terminal wraps: the longest row is the wrap width.
    var maxWidth: Int { rows.filter { !$0.locked }.map(\.width).max() ?? 0 }

    /// Claude Code's word wraps and nothing else, for rows read off the screen. A row that ends at the
    /// pane's last cell in the middle of a word too long for any row was cut there (a URL, a hash):
    /// it joins with nothing between.
    func inkWrapsOnly() -> (text: String, changes: [String])? {
        guard inkWidthMatches() else { return nil }
        var joins = [Join](repeating: .none, count: rows.count)
        for (index, join) in shapeJoins() where join != .none { joins[index] = join }
        let wraps = wordWrapJoins(skipping: joins).filter { $0.1 != .none }
        guard !wraps.isEmpty else { return nil }
        // Ink's rows end wherever the next word didn't fit. Rows that nearly all end at the same last
        // cell were cut there (ps, htop, less -S, an editor without wrapping): not a wrap.
        let widest = maxWidth
        let atEdge = (joins.indices.filter { joins[$0] != .none } + wraps.map(\.0)).filter { rows[$0].width >= widest - 1 }.count
        guard atEdge < 3 || atEdge * 2 < wraps.count + joins.filter({ $0 != .none }).count else { return nil }
        let pane = context.paneWidths.max() ?? 0
        for (index, _) in wraps {
            let row = rows[index], next = rows[index + 1]
            let last = row.content.split(separator: " ").last.map { terminalWidth($0) } ?? 0
            let first = next.content.split(separator: " ").first.map { terminalWidth($0) } ?? 0
            let cut = row.width >= pane - 1 && last + first > pane - row.indent
            joins[index] = cut ? .tight(dropIndent: true) : .space
        }
        let joined = joins.filter { $0 != .none }.count
        let output = removeMargin(merge(joins))
        return (output.joined(separator: "\n"), [joined == 1 ? "Joined 1 wrapped line" : "Joined \(joined) wrapped lines"])
    }

    /// Every row but the first (which the selection may have started inside) sits behind a margin of 2+.
    func hasUniformMargin() -> Bool {
        let rest = rows.enumerated().filter { $0.offset > 0 && !$0.element.isBlank && !$0.element.content.hasPrefix("> ") }
        return !rest.isEmpty && rest.allSatisfy { $0.element.indent >= 2 }
    }

    /// Text that Claude Code (Ink) wrapped: every row sits behind its 2-cell margin (the first row may
    /// have lost it to the selection), and the widest row stops a few cells short of a pane's edge.
    func inkWidthMatches() -> Bool {
        guard !context.paneWidths.isEmpty else { return false }
        let filled = rows.enumerated().filter { !$0.element.isBlank && !$0.element.locked }
        guard filled.count >= 2 else { return false }
        guard hasUniformMargin() else { return false }
        let rest = filled.filter { $0.offset > 0 && !$0.element.content.hasPrefix("> ") }
        let margin = rest.map(\.element.indent).min() ?? 0
        // Claude Code's margin is two cells; deeper indents are code, config or quotes.
        guard margin == 2 else { return false }
        let widths = filled.map { $0.offset == 0 && $0.element.indent == 0 ? $0.element.width + margin : $0.element.width }
        guard let widest = widths.max() else { return false }
        // Ink wraps inside the pane, up to and including its last cell (seen on a real 160-column copy, 3 Dec).
        return context.paneWidths.contains { pane in widest <= pane && widest >= pane - 8 && pane >= 30 }
    }

    // MARK: Character wraps (terminal rows)

    /// Rows cut at the terminal's width: the next row continues the same line, nothing between.
    func characterWrapJoins() -> [(Int, Join)] {
        let widest = maxWidth
        guard rows.count > 1, widest >= 20 else { return [] }
        // The pane width, when tmux says which one this is (full rows sit at it, or one short).
        let hinted = context.paneWidths.first { widest == $0 || widest == $0 - 1 }
        let width = hinted ?? widest
        var candidates: [(Int, Join)] = []
        for index in 0..<(rows.count - 1) {
            let row = rows[index], next = rows[index + 1]
            guard !row.locked, !next.locked, !row.isBlank, !next.isBlank, !isBoxLine(row.content) else { continue }
            if row.text.hasSuffix("\\") { continue }
            // A statement or block that ends at the edge by chance, then an indented line: code.
            if let last = row.text.last, "{};,:".contains(last), next.indent > 0 { continue }
            if row.width == width {
                candidates.append((index, .tight(dropIndent: false)))
            } else if row.width == width - 1 {
                // One cell short: a wide character that didn't fit, or a space the copy trimmed.
                let wideNext = next.text.first.map { terminalCellWidth($0) == 2 } ?? false
                guard hinted != nil || wideNext else { continue }
                candidates.append((index, wideNext ? .tight(dropIndent: false) : .space))
            }
        }
        if hinted != nil {
            candidates = candidates.filter { !isArt(rows[$0.0].content) && !isArt(rows[$0.0 + 1].content) }
            // One row that happens to be as wide as the pane proves nothing (the line may simply be that
            // long). Several full rows, most of the rows that continue, or a cut no word wrap makes, do.
            let continuing = (0..<(rows.count - 1)).filter { !rows[$0].isBlank && !rows[$0 + 1].isBlank && !rows[$0].locked }.count
            let many = candidates.count >= 3 && candidates.count * 10 >= continuing * 6
            return many || cutsMidToken(candidates) ? candidates : []
        }
        // tmux is running and these rows stop short of every pane's edge: a rectangle cut out of the
        // screen, or text that was never wrapped. Rows wider than every pane came from somewhere else.
        if !context.paneWidths.isEmpty, widest < (context.paneWidths.max() ?? 0) { return [] }
        // No pane width to go by: only exact full rows, several of them, in text that isn't art or code.
        let full = candidates.filter { rows[$0.0].width == width && !isArt(rows[$0.0].content) && !isArt(rows[$0.0 + 1].content) }
        guard full.count >= 2, width >= 40 else { return [] }
        return cutsMidToken(full) ? full : []
    }

    /// Hand-wrapped prose also has rows that tie for the widest. Only a terminal cuts where a word wrap
    /// never would: before a space, between two digits, inside a path or query.
    func cutsMidToken(_ joins: [(Int, Join)]) -> Bool {
        joins.contains { index, _ in
            let row = rows[index].text, next = rows[index + 1].text
            guard let last = row.last, let first = next.first else { return false }
            // One space: the cut fell just before a space. Indented code starts with more.
            if first == " ", next.dropFirst().first != " " { return true }
            if last.isNumber && first.isNumber { return true }
            // (Not brackets: code lines end with an opening one and start with a closing one.)
            return "/=&?#_%".contains(last) || "/=&?#._%".contains(first)
        }
    }

    // MARK: Known shapes

    /// A URL or path cut at the edge: Claude Code hard-wraps a long URL with its hanging indent.
    func shapeJoins() -> [(Int, Join)] {
        let widest = maxWidth
        guard widest >= 20 else { return [] }
        var joins: [(Int, Join)] = []
        var continuing = false  // this row continues a URL cut on the row before
        for index in 0..<(rows.count - 1) {
            let row = rows[index], next = rows[index + 1]
            let inURL = continuing
            continuing = false
            guard !row.locked, !next.locked, !next.isBlank, row.width >= widest - 1 else { continue }
            guard let token = row.text.split(separator: " ").last,
                  inURL && row.content.split(separator: " ").count == 1 || isLinkLike(token) && token.count >= 16 else { continue }
            let rest = next.content
            guard let first = rest.split(separator: " ").first, !first.isEmpty,
                  first.allSatisfy({ isURLCharacter($0) }) else { continue }
            // The URL is the whole row, the continuation is the whole next row, or it reads as part of
            // a URL (a dot, slash, digit…): a cut, not a URL followed by a word.
            let wholeRow = row.content.split(separator: " ").count == 1 || row.content.hasPrefix(token)
            let urlish = first.contains { $0.isNumber || "/.?=&#%_".contains($0) }
            guard wholeRow || urlish || rest.split(separator: " ").count == 1 else { continue }
            continuing = true
            // Ink indents the continuation like the row it continues; a terminal starts at column 0.
            joins.append((index, .tight(dropIndent: next.indent > 0 && next.indent <= row.indent + 4)))
        }
        return joins
    }

    // MARK: Word wraps (Claude Code / Ink)

    /// Paragraph and list-item lines that Ink broke at a space to fit the pane.
    func wordWrapJoins(skipping existing: [Join]) -> [(Int, Join)] {
        let prose = rows.filter { !$0.locked && !$0.isBlank && !isCode($0.content) && !isBoxLine($0.content) }
        // A copy that started at the first word of an indented paragraph lost the margin of its first row.
        let margin = rows.dropFirst().filter { !$0.isBlank && !$0.locked }.map(\.indent).min() ?? 0
        var widths = prose.map(\.width)
        if let first = rows.first, !first.isBlank, !first.locked, first.indent == 0, !first.content.hasPrefix("> ") {
            widths.append(first.width + margin)
        }
        guard var wrap = widths.max(), wrap >= 24 else { return [] }
        if let pane = context.paneWidths.first(where: { wrap <= $0 && wrap >= $0 - 6 }) { wrap = max(wrap, pane - 2) }
        var joins: [(Int, Join)] = []
        var paragraphIndent: Int?
        var paragraphBase: Int?
        var toolCall = 0  // open parentheses of a "Bash(…" call
        var joinedIntoThis = false
        for index in 0..<(rows.count - 1) {
            let row = rows[index], next = rows[index + 1]
            let continued = joinedIntoThis
            joinedIntoThis = false
            if row.isBlank || row.locked { paragraphIndent = nil; toolCall = 0; continue }
            let content = row.content
            let lostMargin = index == 0 && row.indent == 0 && !content.hasPrefix("> ")
            let indent = lostMargin ? margin : row.indent
            let width = lostMargin ? row.width + margin : row.width
            // Where this paragraph's text starts: under the text of a list item, or at the row's indent.
            if !continued {
                paragraphIndent = indent + listMarkerWidth(content)
                paragraphBase = indent
                toolCall = isToolCallStart(content) ? parenBalance(content) : 0
            }
            if existing[index] != .none { joinedIntoThis = true; continue }
            guard !next.isBlank, !next.locked else { continue }
            let nextContent = next.content
            if startsBlock(nextContent) || isCode(nextContent) && toolCall <= 0 { continue }
            if row.text.hasSuffix("\\") { continue }
            // A Bash(…) call whose command didn't fit: everything up to the closing parenthesis.
            if toolCall > 0, next.indent >= indent {
                joins.append((index, .space))
                joinedIntoThis = true
                toolCall += parenBalance(nextContent)
                continue
            }
            if isCode(content) || isBoxLine(content) || isArt(content) { continue }
            // Under the item's text, or (as Claude Code draws list items) back at the item's own indent.
            guard let expected = paragraphIndent, next.indent == expected || next.indent == paragraphBase else { continue }
            // The next word would not have fit on this row: Ink moved it down.
            let firstWord = nextContent.split(separator: " ").first.map { terminalWidth($0) } ?? 0
            // A word too long for any row (a URL) moved down whatever the row's length.
            let tooLong = firstWord * 2 >= wrap
            guard width + 1 + firstWord > wrap, tooLong || width * 10 >= wrap * 6 else { continue }
            joins.append((index, .space))
            joinedIntoThis = true
        }
        return joins
    }

    // MARK: Tables

    /// Box tables (┌─┬─┐ │ a │ b │ ├─┼─┤ └─┴─┘) become Markdown pipe tables.
    mutating func convertTables() -> Int {
        var count = 0
        var index = 0
        while index < rows.count {
            let top = rows[index].content
            guard top.hasPrefix("┌"), top.hasSuffix("┐"), top.allSatisfy({ "┌┐─┬".contains($0) }),
                  let end = rows[(index + 1)...].firstIndex(where: { $0.content.hasPrefix("└") }),
                  let table = markdownTable(rows[(index + 1)..<end].map(\.content), columns: top.filter { $0 == "┬" }.count + 1)
            else { index += 1; continue }
            let margin = String(repeating: " ", count: rows[index].indent)
            let made = table.map { Row(margin + $0, locked: true) }
            rows.replaceSubrange(index...end, with: made)
            index += made.count
            count += 1
        }
        return count
    }

    /// The table's rows between the top and bottom border, or nil when they don't form one.
    func markdownTable(_ lines: [Substring], columns: Int) -> [String]? {
        guard columns >= 2 else { return nil }
        var groups: [[[String]]] = [[]]
        var rules = 0
        for line in lines {
            if line.hasPrefix("├") {
                guard line.allSatisfy({ "├┤─┼".contains($0) }) else { return nil }
                rules += 1
                groups.append([])
                continue
            }
            guard line.hasPrefix("│"), line.hasSuffix("│") else { return nil }
            let cells = line.dropFirst().dropLast().split(separator: "│", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count == columns else { return nil }
            groups[groups.count - 1].append(cells)
        }
        groups.removeAll { $0.isEmpty }
        guard !groups.isEmpty else { return nil }
        func merged(_ group: [[String]]) -> [String] {
            (0..<columns).map { column in group.map { $0[column] }.filter { !$0.isEmpty }.joined(separator: " ") }
        }
        var tableRows: [[String]]
        if rules >= 2 || groups.count == 1 && rules == 0 && groups[0].count == 1 {
            // A rule under every row: each group is one row, its lines a wrapped cell.
            tableRows = groups.map(merged)
        } else if rules == 1 {
            tableRows = [merged(groups[0])] + groups.dropFirst().flatMap { $0 }
        } else {
            tableRows = groups.flatMap { $0 }
        }
        guard tableRows.count >= 1 else { return nil }
        func line(_ cells: [String]) -> String {
            "| " + cells.map { $0.replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |"
        }
        let separator = "| " + Array(repeating: "---", count: columns).joined(separator: " | ") + " |"
        return [line(tableRows[0]), separator] + tableRows.dropFirst().map(line)
    }

    // MARK: Output

    func merge(_ joins: [Join]) -> [String] {
        var output: [String] = []
        for (index, row) in rows.enumerated() {
            if index > 0 {
                switch joins[index - 1] {
                case .none: break
                case .tight(let dropIndent):
                    output[output.count - 1] += dropIndent ? String(row.content) : row.text
                    continue
                case .space:
                    output[output.count - 1] += " " + row.content
                    continue
                }
            }
            output.append(row.text)
        }
        return output
    }

    /// The left margin every line shares goes (a first line that lost it to the selection counts as having it).
    func removeMargin(_ lines: [String]) -> [String] {
        func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }
        let filled = lines.enumerated().filter { !$0.element.allSatisfy { $0 == " " } }
        var margins = filled.map { indent($0.element) }
        if filled.count > 1, filled[0].offset == 0, margins[0] == 0 { margins.removeFirst() }
        guard let margin = margins.min(), margin > 0 else { return lines }
        return lines.map { line in String(line.dropFirst(min(margin, indent(line)))) }
    }
}

// MARK: - Line shapes

/// "- ", "* ", "• ", "1. ", "12) ": the width of a list item's marker and its space, or 0.
private func listMarkerWidth(_ content: Substring) -> Int {
    if let first = content.first, "-*•+>".contains(first), content.dropFirst().first == " " { return 2 }
    let digits = content.prefix { $0.isASCII && $0.isNumber }
    guard !digits.isEmpty, digits.count <= 3 else { return 0 }
    let rest = content.dropFirst(digits.count)
    guard let mark = rest.first, mark == "." || mark == ")", rest.dropFirst().first == " " else { return 0 }
    return digits.count + 2
}

/// A line that starts something of its own: a list item, heading, quote, prompt, fence or table.
private func startsBlock(_ content: Substring) -> Bool {
    if listMarkerWidth(content) > 0 { return true }
    for prefix in ["#", "> ", "$ ", "% ", "❯ ", "› ", "```", "~~~", "|", "│", "┌", "├", "└"] where content.hasPrefix(prefix) {
        return true
    }
    return isToolCallStart(content)
}

/// "Bash(npm test", "Update(src/a.ts)": a Claude Code tool call.
private func isToolCallStart(_ content: Substring) -> Bool {
    guard let open = content.firstIndex(of: "("), open > content.startIndex else { return false }
    let name = content[..<open]
    return name.count <= 24 && name.first?.isUppercase == true && name.allSatisfy { $0.isLetter || $0.isNumber }
}

private func parenBalance(_ text: Substring) -> Int {
    text.reduce(0) { $0 + ($1 == "(" ? 1 : $1 == ")" ? -1 : 0) }
}

/// Code: statement ends, operators, prompts and comment marks. Prose with a `name()` in it isn't.
private func isCode(_ content: Substring) -> Bool {
    guard let last = content.last else { return false }
    // A sentence that wrapped right after a semicolon ("…a cycle; key project-loop;") is prose: many plain
    // words and no code punctuation before it.
    if last == ";", content.split(separator: " ").count >= 8,
       !content.dropLast().contains(where: { "{}=<>$".contains($0) }) { return false }
    if "{};([\\".contains(last) { return true }
    if content == "}" || content.hasPrefix("} ") || content.hasPrefix(")") || content.hasPrefix("]") { return true }
    for prefix in ["$ ", "% ", "# ", "//", "/*", "*/", "#!", "```", "~~~", "<", "@"] where content.hasPrefix(prefix) { return true }
    for op in [" = ", " := ", " += ", " -= ", "==", "!=", "=>", " -> ", "&&", "||", "::", "</"] where content.contains(op) { return true }
    let keywords = ["import ", "from ", "def ", "class ", "func ", "let ", "var ", "const ", "return ", "fn ", "pub ",
                    "use ", "package ", "struct ", "enum ", "guard ", "elif ", "else:", "try:", "except", "async ",
                    "export ", "private ", "public ", "static ", "#include", "if (", "for (", "while (", "if let ", "echo "]
    if keywords.contains(where: { content.hasPrefix($0) }) { return true }
    // YAML / config: "key: value" with no spaces in the key, or a bare "key:".
    if let colon = content.firstIndex(of: ":"), content[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == "." }),
       content.index(after: colon) == content.endIndex || content[content.index(after: colon)] == " ",
       content.split(separator: " ").count <= 4 {
        return true
    }
    return false
}

/// Box-drawing rules and frames.
private func isBoxLine(_ content: Substring) -> Bool {
    guard let first = content.first else { return false }
    return "┌┐└┘├┤┬┴┼│─╭╮╰╯═║╔╗╚╝+".contains(first) && content.filter({ "─═-+".contains($0) }).count * 2 >= content.count
}

/// ASCII art and banners: mostly symbols, few letters.
private func isArt(_ content: Substring) -> Bool {
    let visible = content.filter { $0 != " " }
    guard visible.count >= 6 else { return false }
    let letters = visible.filter { $0.isLetter || $0.isNumber }.count
    return letters * 2 < visible.count
}

private func isLinkLike(_ token: Substring) -> Bool {
    if token.hasPrefix("http://") || token.hasPrefix("https://") || token.hasPrefix("file://") { return true }
    return (token.hasPrefix("/") || token.hasPrefix("~/") || token.hasPrefix("./")) && token.filter({ $0 == "/" }).count >= 2
}

private func isURLCharacter(_ character: Character) -> Bool {
    character.isASCII && (character.isLetter || character.isNumber || "-._~:/?#[]@!$&'()*+,;=%".contains(character))
}

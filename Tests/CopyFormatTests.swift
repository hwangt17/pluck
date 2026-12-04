import Foundation

// "Keep the format" engine tests. Fixtures in Tests/Fixtures/CopyFormat (scripts/make_format_fixtures.py):
// tmux/  real rows from a private tmux server (stream, full rows, clipped rectangle) with the truth;
// ink/   Claude Code style renderings with the text they were made from;
// harm/  ordinary text that must come back unchanged (after trailing spaces).
// One live check runs a private tmux server (-L pluckfmt) and stops it with kill-server.
// PLUCK_FMT_VERBOSE=1 prints every miss.

private var failures = 0
private func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    if !condition() {
        failures += 1
        print("  FAIL (line \(line)): \(message)")
    }
}

private let verbose = ProcessInfo.processInfo.environment["PLUCK_FMT_VERBOSE"] != nil
private let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Tests/Fixtures/CopyFormat")

private struct Fixture {
    var name: String
    var width: Int
    var copied: String
    var truth: String
    var pane: String?

    static func load(_ url: URL) -> Fixture? {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var sections: [String: [String]] = [:]
        var width = 0
        var key: String?
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("@@ ") {
                let rest = String(line.dropFirst(3))
                if rest.hasPrefix("width ") { width = Int(rest.dropFirst(6)) ?? 0; key = nil; continue }
                key = rest == "end" ? nil : rest
                if let key { sections[key] = [] }
                continue
            }
            if let key { sections[key]?.append(line) }
        }
        guard let copied = sections["copied"], let truth = sections["truth"] else { return nil }
        return Fixture(name: url.deletingPathExtension().lastPathComponent, width: width, copied: copied.joined(separator: "\n"),
                       truth: truth.joined(separator: "\n"), pane: sections["pane"]?.joined(separator: "\n"))
    }
}

private func fixtures(_ folder: String) -> [Fixture] {
    let dir = root.appendingPathComponent(folder)
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".fixture") }.sorted()
    return names.compactMap { Fixture.load(dir.appendingPathComponent($0)) }
}

private func trimmed(_ text: String) -> String {
    text.components(separatedBy: "\n").map { CopyFormat.trimTrailing($0) }.joined(separator: "\n")
}

private enum Mode: String, CaseIterable {
    /// tmux found the copy in the pane (capture-pane -J), then the heuristics.
    case tmux
    /// tmux is running (its pane width is known) but the copy wasn't found in the pane.
    case hint
    /// No tmux at all.
    case bare

    func run(_ fixture: Fixture) -> String {
        let result: FormatFix?
        switch self {
        case .tmux:
            let pane = TmuxPane(id: "%0", width: fixture.width, text: fixture.pane ?? "")
            result = TerminalCopyFixer.fix(fixture.copied, strict: false, panes: [pane])
        case .hint: result = CopyFormat.fix(fixture.copied, context: FormatContext(paneWidths: [fixture.width]))
        case .bare: result = CopyFormat.fix(fixture.copied)
        }
        return result?.text ?? trimmed(fixture.copied)
    }
}

/// Exact matches per mode: (before, after per mode, total).
private func score(_ set: [Fixture], label: String, modes: [Mode] = Mode.allCases) -> [Mode: Int] {
    var hits: [Mode: Int] = [:]
    let before = set.filter { trimmed($0.copied) == trimmed($0.truth) }.count
    for mode in modes {
        for fixture in set {
            let output = mode.run(fixture)
            if output == trimmed(fixture.truth) {
                hits[mode, default: 0] += 1
            } else if verbose {
                print("  miss [\(mode.rawValue)] \(fixture.name)\n----- got\n\(output)\n----- want\n\(trimmed(fixture.truth))\n-----")
            }
        }
    }
    let cells = modes.map { "\($0.rawValue) \(hits[$0, default: 0])/\(set.count)" }.joined(separator: "  ")
    print(String(format: "  %-22@ before %d/%d  →  %@", label as NSString, before, set.count, cells as NSString))
    return hits
}

@main struct CopyFormatTests {
    static func main() {
        print("- cell widths")
        check(terminalWidth("abc") == 3, "ASCII is one cell")
        check(terminalWidth("한국어") == 6, "Hangul is two cells")
        check(terminalWidth("⏺ x") == 3, "Claude Code's mark is one cell")
        check(terminalWidth("é") == 1, "a combining accent adds nothing")
        check(terminalWidth("\tx") == 9, "tabs stop every 8 cells")

        print("- small cases")
        check(CopyFormat.fix("one line   ") == nil, "one line: nothing to do")
        check(CopyFormat.fix("a  \nb  ") == nil, "trailing spaces alone aren't worth a fix")
        let table = "  ┌──────┬───────┐\n  │ Name │ Value │\n  ├──────┼───────┤\n  │ foo  │ 1     │\n  ├──────┼───────┤\n  │ bar  │ 2     │\n  └──────┴───────┘"
        let converted = CopyFormat.fix(table)
        check(converted?.text == "| Name | Value |\n| --- | --- |\n| foo | 1 |\n| bar | 2 |", "box table → Markdown (its margin goes too): \(converted?.text ?? "nil")")
        check(converted?.changes == ["Table as Markdown"], "the change says table: \(converted?.changes ?? [])")
        let wrappedCell = "┌──────┬─────────────┐\n│ Name │ Note        │\n├──────┼─────────────┤\n│ foo  │ first half  │\n│      │ second half │\n├──────┼─────────────┤\n│ bar  │ two         │\n└──────┴─────────────┘"
        check(CopyFormat.fix(wrappedCell)?.text == "| Name | Note |\n| --- | --- |\n| foo | first half second half |\n| bar | two |", "a cell wrapped over two lines is one cell")
        let pipe = "┌───┬─────┐\n│ a │ b|c │\n├───┼─────┤\n│ 1 │ 2   │\n└───┴─────┘"
        check(CopyFormat.fix(pipe)?.text == "| a | b\\|c |\n| --- | --- |\n| 1 | 2 |", "a pipe in a cell is escaped")
        let continued = "⏺ Run this:\n\n  docker run --rm -it -v \"$PWD:/work\" -w /work -e NODE_ENV=production \\\n    node:22-alpine npm run build"
        check(CopyFormat.fix(continued)?.text == "Run this:\n\ndocker run --rm -it -v \"$PWD:/work\" -w /work -e NODE_ENV=production \\\n  node:22-alpine npm run build",
              "a backslash continuation keeps its line: \(CopyFormat.fix(continued)?.text ?? "nil")")
        let bullets = "⏺ Done:\n  • first thing\n  • second thing"
        check(CopyFormat.fix(bullets)?.text == "Done:\n- first thing\n- second thing", "• bullets become - bullets")
        let box = "╭──────────────────────────────╮\n│ > fix the parser please       │\n╰──────────────────────────────╯"
        check(CopyFormat.fix(box)?.text == "fix the parser please", "the input box frame goes: \(CopyFormat.fix(box)?.text ?? "nil")")
        check(CopyFormat.fix("x\n", context: FormatContext(strict: true)) == nil, "strict and nothing clear: nothing")
        check(CopyFormat.fix(table, context: FormatContext(strict: true)) == nil, "strict: a table alone isn't a clear sign")
        let jest = "  ● HistoryRow › shows the pill\n\n    Expected: true\n    Received: false"
        check(CopyFormat.fix(jest, context: FormatContext(paneWidths: [40])) == nil, "Jest's ● isn't Claude Code's mark")
        let ink = "⏺ The terminal hands macOS whatever is drawn on the screen, row by\n  row, so a long line arrives broken."
        check(CopyFormat.fix(ink, context: FormatContext(strict: true))?.text == "The terminal hands macOS whatever is drawn on the screen, row by row, so a long line arrives broken.",
              "strict still fixes Claude Code text")
        let summary = CopyFormat.fix("⏺ A paragraph that Claude Code wrapped because it was far too long for\n  the pane.\n\n" + table)
        check(summary?.summary == "Joined 1 wrapped line · Table as Markdown · Claude Code marks removed", "summary: \(summary?.summary ?? "nil")")

        print("- tmux matching")
        let pane = TmuxPane(id: "%1", width: 20, text: "$ echo hello world and more words here\nhello world and more words here\n$ ")
        let copied = "echo hello world and\n more words here"
        check(TmuxMatch.recover(copied, in: [pane])?.text == "echo hello world and more words here", "a stream is found and rejoined")
        let twice = TmuxPane(id: "%2", width: 20, text: "abc def ghi jkl mno\nabc def ghi jkl mno")
        check(TmuxMatch.recover("abc def ghi\n jkl mno", in: [twice])?.text == "abc def ghi jkl mno", "the same text twice is still one answer")
        let different = TmuxPane(id: "%3", width: 20, text: "abc def\nghi jkl mno\nabcdef ghijkl mno")
        check(TmuxMatch.recover("abc def ghi\njkl mno", in: [different]) == nil, "places that differ: no answer")
        check(TmuxMatch.recover("short\nx", in: [pane]) == nil, "too short to trust")
        let indented = TmuxPane(id: "%4", width: 20, text: "    let a = alpha + beta\n    let b = 2")
        check(TmuxMatch.recover("    let a = alpha + b\neta\n    let b = 2", in: [indented])?.text == "    let a = alpha + beta\n    let b = 2",
              "the first line's indent comes along")

        print("- live private tmux server")
        liveTmux()

        print("- fixtures (exact match with the truth)")
        let tmuxSet = fixtures("tmux")
        let rows = tmuxSet.filter { !$0.name.hasSuffix("-rect") }
        let rects = tmuxSet.filter { $0.name.hasSuffix("-rect") }
        let inkSet = fixtures("ink") + fixtures("ink-hand")
        check(rows.count >= 50 && inkSet.count >= 20, "fixtures load (\(rows.count) tmux, \(inkSet.count) ink)")
        let rowHits = score(rows, label: "tmux rows")
        let rectHits = score(rects, label: "tmux clipped (no harm)")
        let inkHits = score(inkSet, label: "Claude Code")
        check(rowHits[.tmux] == rows.count, "with tmux every terminal copy comes back exactly")
        check(rectHits[.tmux] == rects.count && rectHits[.hint] == rects.count, "clipped rectangles are left alone when tmux is running")
        // Not found in the pane (scrolled past the history read, or another machine's tmux): full rows
        // are judged by the pane's width. A stream's first row starts mid-row and can't be judged.
        let fullRows = rows.filter { $0.name.hasSuffix("-full") }
        let fullHits = score(fullRows, label: "tmux full rows", modes: [.hint])
        // Doing no harm comes first here: rows that merely tie the pane's width need more evidence.
        check((fullHits[.hint] ?? 0) * 10 >= fullRows.count * 5, "pane width known: at least half of the full rows exact")
        check((inkHits[.tmux] ?? 0) * 10 >= inkSet.count * 9, "Claude Code text through tmux: at least 90% exact")

        print("- do no harm")
        let harmDir = root.appendingPathComponent("harm")
        let harmNames = ((try? FileManager.default.contentsOfDirectory(atPath: harmDir.path)) ?? []).filter { $0.hasSuffix(".txt") }.sorted()
        var harm: [Fixture] = []
        for name in harmNames {
            guard let text = try? String(contentsOf: harmDir.appendingPathComponent(name), encoding: .utf8) else { continue }
            let body = text.hasSuffix("\n") ? String(text.dropLast()) : text
            // Shown in a 120-cell pane, the way it would be in tmux.
            harm.append(Fixture(name: name, width: 120, copied: body, truth: body, pane: body))
        }
        check(harm.count >= 12, "do-no-harm set loads")
        let harmHits = score(harm, label: "do no harm")
        for mode in Mode.allCases { check(harmHits[mode] == harm.count, "do no harm (\(mode.rawValue)): \(harmHits[mode, default: 0])/\(harm.count)") }
        // The same text in panes just wider than its widest row, where Claude Code's own text would sit.
        var swept: [Fixture] = []
        for fixture in harm {
            let widest = fixture.copied.components(separatedBy: "\n").map { terminalWidth($0) }.max() ?? 0
            for width in widest...(widest + 10) {
                var copy = fixture
                copy.name += "@\(width)"
                copy.width = width
                swept.append(copy)
            }
        }
        let sweptHits = score(swept, label: "do no harm, tight panes", modes: [.tmux, .hint])
        check(sweptHits[.tmux] == swept.count && sweptHits[.hint] == swept.count, "no harm in panes just wider than the text")

        if let out = ProcessInfo.processInfo.environment["PLUCK_FMT_REAL_OUT"] { realTmux(out) }

        if failures > 0 {
            print("CopyFormatTests: \(failures) failure(s)")
            exit(1)
        }
        print("CopyFormatTests: all passed")
    }

    /// Opt-in (PLUCK_FMT_REAL_OUT=<file>): times reading the user's real tmux server, the way Pluck
    /// does after a copy, and writes each Claude Code pane's last rows before and after the fix to
    /// <file> to read by eye. Read-only: list-panes and capture-pane. The file is never committed.
    static func realTmux(_ out: String) {
        print("- real tmux server (opt-in, read-only)")
        let reader = TmuxReader()
        var times: [Double] = []
        var panes: [TmuxPane] = []
        for _ in 0..<5 {
            let start = Date()
            panes = reader.panes()
            times.append(Date().timeIntervalSince(start) * 1000)
        }
        let untimed = TmuxReader()
        untimed.timeout = 5
        let all = untimed.panes()
        print(String(format: "  panes: %d (within 150 ms) of %d; read in %@ ms", panes.count, all.count,
                     times.map { String(format: "%.0f", $0) }.joined(separator: ", ")))
        var report = ""
        for pane in all where pane.text.contains("⏺") {
            let lines = pane.text.components(separatedBy: "\n").map { CopyFormat.trimTrailing($0) }
            var tail = Array(lines.suffix(80))
            while tail.last?.isEmpty == true { tail.removeLast() }
            let copy = tail.joined(separator: "\n")
            let start = Date()
            let fixed = CopyFormat.fix(copy, context: FormatContext(paneWidths: [pane.width]))
            report += "=== pane \(pane.id) width \(pane.width), fixed in \(Int(Date().timeIntervalSince(start) * 1000)) ms: \(fixed?.summary ?? "unchanged")\n"
            report += "--- before\n\(copy)\n--- after\n\(fixed?.text ?? copy)\n\n"
        }
        try? report.write(toFile: out, atomically: true, encoding: .utf8)
        print("  Claude Code panes written to \(out)")
    }

    /// Prints a long command in a private tmux server, then reads it back through TmuxReader.
    static func liveTmux() {
        guard let binary = TmuxReader.findBinary() else { print("  (tmux not installed: skipped)"); return }
        let socket = "pluckfmt"
        func tmux(_ args: [String]) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = ["-u", "-L", socket, "-f", "/dev/null"] + args
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try? process.run()
            process.waitUntilExit()
        }
        defer {
            tmux(["kill-server"])
            // tmux can leave the socket file behind: only this private server's.
            try? FileManager.default.removeItem(atPath: "/private/tmp/tmux-\(getuid())/\(socket)")
        }
        let line = "git log --since=\"2 weeks ago\" --format=\"%h %ad %s\" --date=short -- Sources/ClipStore.swift 한국어 문장"
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("pluckfmt-\(UUID().uuidString).txt")
        try? (line + "\n").write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        tmux(["new-session", "-d", "-x", "40", "-y", "10", "cat '\(file.path)'; exec sleep 30"])
        let reader = TmuxReader(socketArguments: ["-L", socket], binary: binary)
        reader.attachedOnly = false
        reader.timeout = 2
        var panes: [TmuxPane] = []
        for _ in 0..<40 {
            panes = reader.panes()
            if panes.first?.text.contains("문장") == true { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        check(panes.count == 1 && panes.first?.width == 40, "one pane, 40 cells wide: \(panes.map(\.width))")
        // What a selection of the three rows copies.
        var rows: [String] = []
        var row = "", used = 0
        for character in line {
            let cells = terminalCellWidth(character)
            if used + cells > 40 { rows.append(row); row = ""; used = 0 }
            row.append(character)
            used += cells
        }
        rows.append(row)
        let copy = rows.map { CopyFormat.trimTrailing($0) }.joined(separator: "\n")
        let fixed = TerminalCopyFixer(tmux: reader).fix(copy, strict: false)
        check(fixed?.text == line, "read back from tmux: \(fixed?.text ?? "nil")")
        check(fixed?.changes.first == "Joined \(rows.count - 1) wrapped lines", "counted tmux's joins: \(fixed?.changes ?? [])")
    }
}

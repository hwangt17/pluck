import Foundation

// Exact recovery through tmux. A copy made by selecting tmux's screen in the terminal app has a hard
// break at the end of every row. tmux itself knows which rows it wrapped: `capture-pane -J` gives
// the pane's text with those rows joined. Find the copied fragment in that text (ignoring all
// whitespace, which the copy may have padded, trimmed or broken) and take the matching slice.
// Only read-only commands are run: list-panes and capture-pane.

/// One tmux pane's text, as `capture-pane -p -J` gives it.
struct TmuxPane: Equatable {
    var id: String
    var width: Int
    var text: String
}

enum TmuxMatch {
    /// Copies shorter than this (in non-space characters) could match anywhere.
    static let minimumCharacters = 12

    /// The slice of a pane's joined text that the copy came from, with tmux's own line breaks, and
    /// that pane's width. Nil when the copy isn't found, or is found in places that differ.
    static func recover(_ copied: String, in panes: [TmuxPane]) -> (text: String, width: Int)? {
        let needle = Array(copied.unicodeScalars.filter { !isSpace($0) })
        guard needle.count >= minimumCharacters, copied.contains("\n") else { return nil }
        let leading = copied.prefix { $0 == " " || $0 == "\t" }.count
        var found: [(text: String, width: Int)] = []
        for pane in panes {
            for slice in slices(of: needle, in: pane.text, leading: leading) {
                found.append((slice, pane.width))
            }
        }
        guard let first = found.first, found.allSatisfy({ $0.text == first.text }) else { return nil }
        return first
    }

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace || scalar.value == 0xA0
    }

    /// Every place `needle` (non-space scalars) occurs in `text`, as slices of `text` running from its
    /// first to its last scalar, plus up to `leading` spaces before it on the same line.
    private static func slices(of needle: [Unicode.Scalar], in text: String, leading: Int) -> [String] {
        let scalars = Array(text.unicodeScalars)
        var hay: [Unicode.Scalar] = []
        var positions: [Int] = []  // index in `scalars` of each hay scalar
        hay.reserveCapacity(scalars.count)
        positions.reserveCapacity(scalars.count)
        for (index, scalar) in scalars.enumerated() where !isSpace(scalar) {
            hay.append(scalar)
            positions.append(index)
        }
        guard hay.count >= needle.count else { return [] }
        var results: [String] = []
        let first = needle[0]
        var start = 0
        let last = hay.count - needle.count
        while start <= last {
            if hay[start] == first, hay[start..<(start + needle.count)].elementsEqual(needle) {
                var from = positions[start]
                let to = positions[start + needle.count - 1]
                var extra = 0
                while extra < leading, from > 0, scalars[from - 1] == " " || scalars[from - 1] == "\t" { from -= 1; extra += 1 }
                var view = String.UnicodeScalarView()
                view.append(contentsOf: scalars[from...to])
                results.append(String(view))
                if results.count > 4 { return results }  // repeated output: ambiguous anyway
                start += needle.count
            } else {
                start += 1
            }
        }
        return results
    }
}

/// Runs the read-only tmux commands, off the main thread, with a time limit.
final class TmuxReader {
    /// Extra arguments before the command: `["-L", "pluckfmt"]` for a private test server.
    let socketArguments: [String]
    let binary: String?
    var historyLines = 3000
    /// For all commands together.
    var timeout: TimeInterval = 0.15
    /// Panes of attached sessions only (the user's screen). Tests' private servers have no client.
    var attachedOnly = true

    init(socketArguments: [String] = [], binary: String? = TmuxReader.findBinary()) {
        self.socketArguments = socketArguments
        self.binary = binary
    }

    static func findBinary(environment: [String: String] = ProcessInfo.processInfo.environment,
                           exists: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> String? {
        let fixed = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"]
        let path = (environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/tmux" }
        return (fixed + path + ["/usr/bin/tmux"]).first(where: exists)
    }

    /// Widths of the visible panes, and their joined text when `withText`.
    func panes(withText: Bool = true) -> [TmuxPane] {
        guard let binary else { return [] }
        let deadline = Date().addingTimeInterval(timeout)
        let format = "#{pane_id}\t#{pane_width}\t#{window_active}\t#{session_attached}"
        guard let list = run(binary, ["list-panes", "-a", "-F", format], deadline: deadline) else { return [] }
        var panes: [TmuxPane] = []
        for line in list.split(separator: "\n") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 4, let width = Int(fields[1]) else { continue }
            if attachedOnly, fields[2] != "1" || (Int(fields[3]) ?? 0) < 1 { continue }
            panes.append(TmuxPane(id: String(fields[0]), width: width, text: ""))
        }
        guard withText else { return panes }
        for index in panes.indices {
            let args = ["capture-pane", "-p", "-J", "-S", "-\(historyLines)", "-t", panes[index].id]
            guard let text = run(binary, args, deadline: deadline) else { return panes.filter { !$0.text.isEmpty } }
            panes[index].text = text
        }
        return panes
    }

    /// Output of one tmux command, or nil on failure or when the deadline passes (the process is stopped).
    private func run(_ binary: String, _ arguments: [String], deadline: Date) -> String? {
        let remaining = deadline.timeIntervalSinceNow
        guard remaining > 0 else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["-u"] + socketArguments + arguments
        var environment = ProcessInfo.processInfo.environment
        environment["LANG"] = environment["LANG"] ?? "en_US.UTF-8"
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return nil }
        // Read while it runs: a pane's history is bigger than the pipe's buffer.
        var data = Data()
        let reader = DispatchQueue(label: "Pluck.tmux.read")
        let read = DispatchSemaphore(value: 0)
        reader.async {
            data = output.fileHandleForReading.readDataToEndOfFile()
            read.signal()
        }
        if done.wait(timeout: .now() + remaining) == .timedOut {
            // Only the process this reader started.
            process.terminate()
            _ = done.wait(timeout: .now() + 0.1)
            _ = read.wait(timeout: .now() + 0.1)
            return nil
        }
        _ = read.wait(timeout: .now() + max(0.01, deadline.timeIntervalSinceNow))
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Fixes a copy from a terminal: tmux first (exact), then the heuristics. Safe off the main thread.
final class TerminalCopyFixer {
    let tmux: TmuxReader?

    init(tmux: TmuxReader? = TmuxReader()) {
        self.tmux = tmux
    }

    /// `strict`: an editor with a terminal (VS Code, Cursor): act only on clear signs.
    func fix(_ text: String, strict: Bool) -> FormatFix? {
        guard text.utf8.count <= CopyFormat.maxBytes, text.contains("\n") else { return nil }
        return Self.fix(text, strict: strict, panes: tmux?.panes() ?? [])
    }

    /// The same, with the panes already read (tests pass fixture panes).
    static func fix(_ text: String, strict: Bool, panes: [TmuxPane]) -> FormatFix? {
        guard text.utf8.count <= CopyFormat.maxBytes, text.contains("\n") else { return nil }
        var context = FormatContext(paneWidths: Array(Set(panes.map(\.width))).sorted(), strict: strict)
        if let found = TmuxMatch.recover(text, in: panes) {
            context.terminalWrapsResolved = true
            context.paneWidths = [found.width]
            let trailing = text.hasSuffix("\n") ? "\n" : ""
            let recovered = found.text + trailing
            // tmux's rows joined, then Claude Code's own wrapping and marks.
            if let fixed = CopyFormat.fix(recovered, context: context) {
                return FormatFix(text: fixed.text, changes: joinedNote(original: text, recovered: recovered, fixed: fixed))
            }
            let baseline = text.split(separator: "\n", omittingEmptySubsequences: false).map { CopyFormat.trimTrailing($0) }.joined(separator: "\n")
            let clean = recovered.split(separator: "\n", omittingEmptySubsequences: false).map { CopyFormat.trimTrailing($0) }.joined(separator: "\n")
            guard clean != baseline else { return nil }
            let rows = lineBreaks(baseline) - lineBreaks(clean)
            return FormatFix(text: clean, changes: [rows == 1 ? "Joined 1 wrapped line" : "Joined \(rows) wrapped lines"])
        }
        return CopyFormat.fix(text, context: context)
    }

    private static func lineBreaks(_ text: String) -> Int { text.filter { $0 == "\n" }.count }

    /// The joins tmux did count too.
    private static func joinedNote(original: String, recovered: String, fixed: FormatFix) -> [String] {
        let tmuxJoins = lineBreaks(original) - lineBreaks(recovered)
        guard tmuxJoins > 0 else { return fixed.changes }
        var changes = fixed.changes
        if let index = changes.firstIndex(where: { $0.hasPrefix("Joined ") }) {
            let words = changes[index].split(separator: " ")
            let count = (Int(words.count > 1 ? words[1] : "0") ?? 0) + tmuxJoins
            changes[index] = "Joined \(count) wrapped lines"
        } else {
            changes.insert(tmuxJoins == 1 ? "Joined 1 wrapped line" : "Joined \(tmuxJoins) wrapped lines", at: 0)
        }
        return changes
    }
}

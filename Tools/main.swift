import AppKit
import Darwin

// pluck-text: copies a command's output to the clipboard as plain text plus styled HTML.
// The input is completed output, not a terminal replay: escape sequences other than SGR
// styling are dropped, a carriage return keeps the line's last segment (progress bars), and
// a backspace removes the character before it (man-page overstrike).

let usage = """
Usage: command | pluck-text
Copies the command's output to the clipboard with its spacing and ANSI colours.

Options:
  -h, --help   Show this help.
"""

struct Style {
    var bold = false
    var italic = false
    var underline = false
    var foreground: String?
    var background: String?

    var css: String {
        [bold ? "font-weight:bold" : nil, italic ? "font-style:italic" : nil,
         underline ? "text-decoration:underline" : nil,
         foreground.map { "color:" + $0 }, background.map { "background-color:" + $0 }]
            .compactMap { $0 }.joined(separator: ";")
    }

    static func rgb(_ r: Int, _ g: Int, _ b: Int) -> String {
        String(format: "#%02x%02x%02x", r, g, b)
    }

    static func color(_ index: Int) -> String? {
        let palette = ["#000000","#aa0000","#00aa00","#aa5500","#0000aa","#aa00aa","#00aaaa","#aaaaaa",
                       "#555555","#ff5555","#55ff55","#ffff55","#5555ff","#ff55ff","#55ffff","#ffffff"]
        switch index {
        case 0..<16: return palette[index]
        case 16..<232:
            let n = index - 16, levels = [0,95,135,175,215,255]
            return rgb(levels[n / 36], levels[n / 6 % 6], levels[n % 6])
        case 232..<256:
            let gray = 8 + (index - 232) * 10
            return rgb(gray, gray, gray)
        default: return nil
        }
    }

    /// An extended colour from its arguments after 38/48/58: [5, n] or [2, r, g, b].
    static func extendedColor(_ arguments: [Int]) -> String? {
        switch arguments.first {
        case 5 where arguments.count >= 2: return color(arguments[1])
        case 2 where arguments.count >= 4:
            let channels = Array(arguments[1...3])
            return channels.allSatisfy({ (0...255).contains($0) }) ? rgb(channels[0], channels[1], channels[2]) : nil
        default: return nil
        }
    }

    /// Applies the parameters of one SGR sequence (the text between "ESC [" and "m").
    /// Handles both 38;2;r;g;b and the colon form 38:2::r:g:b (with or without a colour-space id);
    /// an unrecognised parameter is ignored rather than treated as a reset.
    mutating func apply(_ parameters: Substring) {
        let fields = parameters.split(separator: ";", omittingEmptySubsequences: false)
        if fields.isEmpty { self = Style(); return }
        var i = 0
        while i < fields.count {
            let field = fields[i]
            i += 1
            if field.contains(":") {
                let parts = field.split(separator: ":", omittingEmptySubsequences: false)
                guard let code = Int(parts[0]) else { continue }
                var arguments = parts.dropFirst().map { Int($0) }
                switch code {
                case 38, 48, 58:
                    // 38:2:<colour space>:r:g:b carries an extra (often empty) id before the channels.
                    if arguments.first == 2, arguments.count >= 5 { arguments.remove(at: 1) }
                    let value = Self.extendedColor(arguments.map { $0 ?? 0 })
                    if code == 38 { foreground = value } else if code == 48 { background = value }
                case 4: underline = (arguments.first ?? 1) != 0 // 4:0 off, 4:1…4:5 underline styles
                default: break
                }
                continue
            }
            // An empty field means 0 (ESC[m and ESC[;1m reset).
            guard let code = field.isEmpty ? 0 : Int(field) else { continue }
            switch code {
            case 0: self = Style()
            case 1, 22: bold = code == 1
            case 3, 23: italic = code == 3
            case 4, 24: underline = code == 4
            case 30...37: foreground = Self.color(code - 30)
            case 90...97: foreground = Self.color(code - 90 + 8)
            case 40...47: background = Self.color(code - 40)
            case 100...107: background = Self.color(code - 100 + 8)
            case 39: foreground = nil
            case 49: background = nil
            case 38, 48, 58:
                // Semicolon form: consume the colour's own arguments so they aren't read as codes.
                let mode = i < fields.count ? Int(fields[i]) : nil
                let count = mode == 5 ? 2 : mode == 2 ? 4 : 0
                let arguments = fields[i..<min(fields.count, i + count)].map { Int($0) ?? 0 }
                i += min(count, fields.count - i)
                let value = arguments.count == count && count > 0 ? Self.extendedColor(arguments) : nil
                if code == 38 { foreground = value } else if code == 48 { background = value }
            default: break
            }
        }
    }
}

private enum Token {
    case text(String)
    case escape(String)
}

/// CSI; OSC; DCS/SOS/PM/APC strings; escapes with intermediates such as the charset
/// designations ESC ( B and ESC ) 0; and single-character escapes such as ESC 7 or ESC =.
private let escapePattern = try! NSRegularExpression(pattern:
    #"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[PX^_][^\x1b]*(?:\x1b\\)?|\x1b[ -/]+[0-~]|\x1b[0-~]"#)

private func tokenize(_ input: String) -> [Token] {
    let source = input as NSString
    var tokens = [Token](), position = 0
    for match in escapePattern.matches(in: input, range: NSRange(location: 0, length: source.length)) {
        if match.range.location > position {
            tokens.append(.text(source.substring(with: NSRange(location: position, length: match.range.location - position))))
        }
        tokens.append(.escape(source.substring(with: match.range)))
        position = NSMaxRange(match.range)
    }
    if position < source.length { tokens.append(.text(source.substring(from: position))) }
    return tokens
}

private func isSGR(_ escape: String) -> Bool { escape.hasPrefix("\u{1b}[") && escape.hasSuffix("m") }

/// One output line: a carriage return keeps only its last non-empty segment (with the styling set
/// before it), a backspace deletes the character before it, and other control characters go.
private func settle(_ line: [Token]) -> [Token] {
    var segments: [[Token]] = [[]]
    for token in line {
        guard case .text(let text) = token, text.contains("\r") else { segments[segments.count - 1].append(token); continue }
        let pieces = text.components(separatedBy: "\r")
        for (index, piece) in pieces.enumerated() {
            if index > 0 { segments.append([]) }
            if !piece.isEmpty { segments[segments.count - 1].append(.text(piece)) }
        }
    }
    let hasText: ([Token]) -> Bool = { $0.contains { if case .text(let t) = $0 { return !t.isEmpty } else { return false } } }
    let kept = segments.lastIndex(where: hasText) ?? segments.count - 1
    // Styling from overwritten segments still applies to what follows.
    var result: [Token] = segments[..<kept].flatMap { $0.filter { if case .escape(let e) = $0 { return isSGR(e) } else { return false } } }
    for token in segments[kept] {
        guard case .text(let text) = token else { result.append(token); continue }
        var current = ""
        for character in text {
            switch character {
            case "\u{8}":
                if !current.isEmpty { current.removeLast(); continue }
                // Remove the last character of an earlier text token on this line.
                if let index = result.lastIndex(where: { if case .text(let t) = $0 { return !t.isEmpty } else { return false } }),
                   case .text(var earlier) = result[index] {
                    earlier.removeLast()
                    result[index] = .text(earlier)
                }
            case "\t": current.append(character)
            default:
                if let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1,
                   scalar.value < 0x20 || scalar.value == 0x7f { continue }
                current.append(character)
            }
        }
        result.append(.text(current))
    }
    return result
}

func render(_ input: String) throws -> (String, String) {
    let normalized = input.replacingOccurrences(of: "\r\n", with: "\n")
    var lines: [[Token]] = [[]]
    for token in tokenize(normalized) {
        guard case .text(let text) = token else { lines[lines.count - 1].append(token); continue }
        let parts = text.components(separatedBy: "\n")
        for (index, part) in parts.enumerated() {
            if index > 0 { lines.append([]) }
            if !part.isEmpty { lines[lines.count - 1].append(.text(part)) }
        }
    }
    // The pasteboard HTML has no HTTP headers, so declare UTF-8 for non-ASCII text such as Korean.
    var style = Style(), plain = "", html = "<meta charset=\"utf-8\"><pre style=\"font-family:Menlo,monospace;white-space:pre\">"
    for (index, line) in lines.enumerated() {
        if index > 0 { plain += "\n"; html += "\n" }
        for token in settle(line) {
            switch token {
            case .escape(let escape):
                if isSGR(escape) { style.apply(escape.dropFirst(2).dropLast()) }
            case .text(let chunk):
                guard !chunk.isEmpty else { continue }
                plain += chunk
                let escaped = chunk.replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                html += style.css.isEmpty ? escaped : "<span style=\"\(style.css)\">\(escaped)</span>"
            }
        }
    }
    return (plain, html + "</pre>")
}

enum CLICommand: Equatable {
    case help
    case run
    case failure(String)
}

func parseArguments(_ arguments: [String], stdinIsTerminal: Bool) -> CLICommand {
    if arguments.contains("-h") || arguments.contains("--help") { return .help }
    if let first = arguments.first {
        return .failure("pluck-text: unknown argument '\(first)'\n\n" + usage)
    }
    if stdinIsTerminal {
        return .failure("pluck-text: nothing to copy. Pipe a command into it, for example: ls -l | pluck-text\n")
    }
    return .run
}

enum CLIInput: Equatable {
    case empty
    case binary
    /// `repaired` is true when invalid UTF-8 bytes were replaced with U+FFFD.
    case text(String, repaired: Bool)
}

func decodeInput(_ data: Data) -> CLIInput {
    if data.isEmpty { return .empty }
    if data.contains(0) { return .binary }
    if let text = String(data: data, encoding: .utf8) { return .text(text, repaired: false) }
    return .text(String(decoding: data, as: UTF8.self), repaired: true)
}

// MARK: - Main (writes the general pasteboard; test.sh compiles only the code above this line)

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data(message.utf8))
    exit(code)
}

switch parseArguments(Array(CommandLine.arguments.dropFirst()), stdinIsTerminal: isatty(STDIN_FILENO) != 0) {
case .help: print(usage); exit(0)
case .failure(let message): fail(message, code: 2)
case .run: break
}
let source: String
switch decodeInput(FileHandle.standardInput.readDataToEndOfFile()) {
case .empty: fail("pluck-text: the input was empty, so nothing was copied.\n", code: 1)
case .binary: fail("pluck-text: the input looks like binary data (it contains NUL bytes), so nothing was copied.\n", code: 1)
case .text(let text, let repaired):
    if repaired { FileHandle.standardError.write(Data("pluck-text: some bytes weren't valid UTF-8 and were replaced with �.\n".utf8)) }
    source = text
}
let (plain, html) = try render(source)
let item = NSPasteboardItem()
item.setString(plain, forType: .string)
item.setData(Data(html.utf8), forType: .html)
let board = NSPasteboard.general
board.clearContents()
exit(board.writeObjects([item]) ? 0 : 1)

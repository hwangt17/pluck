import AppKit
import Darwin

// Convert a text stream with SGR styling. The input is completed output, not a terminal replay.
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

    mutating func apply(_ codes: [Int]) {
        var i = 0
        while i < codes.count {
            let code = codes[i]
            switch code {
            case 0: self = Style()
            case 1,22: bold = code == 1
            case 3,23: italic = code == 3
            case 4,24: underline = code == 4
            case 30...37: foreground = Self.color(code - 30)
            case 90...97: foreground = Self.color(code - 90 + 8)
            case 40...47: background = Self.color(code - 40)
            case 100...107: background = Self.color(code - 100 + 8)
            case 39: foreground = nil
            case 49: background = nil
            case 38,48:
                var value: String?
                if i + 2 < codes.count, codes[i+1] == 5 {
                    value = Self.color(codes[i+2])
                    i += 2
                } else if i + 4 < codes.count, codes[i+1] == 2 {
                    let channels = codes[(i+2)...(i+4)]
                    if channels.allSatisfy({ (0...255).contains($0) }) {
                        value = Self.rgb(codes[i+2],codes[i+3],codes[i+4])
                    }
                    i += 4
                }
                if code == 38 { foreground = value } else { background = value }
            default: break
            }
            i += 1
        }
    }
}

func render(_ input: String) throws -> (String, String) {
    let pattern = #"\x1b\[[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b[@-_]"#
    let regex = try NSRegularExpression(pattern: pattern)
    let source = input as NSString
    // The pasteboard HTML has no HTTP headers, so declare UTF-8 for non-ASCII text such as Korean.
    var style = Style(), pos = 0, plain = "", html = "<meta charset=\"utf-8\"><pre style=\"font-family:Menlo,monospace;white-space:pre\">"
    func append(_ end: Int) {
        guard pos < end else { return }
        let chunk = source.substring(with: NSRange(location: pos, length: end-pos))
        plain += chunk
        let escaped = chunk.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        html += style.css.isEmpty ? escaped : "<span style=\"\(style.css)\">\(escaped)</span>"
    }
    for match in regex.matches(in: input, range: NSRange(location: 0, length: source.length)) {
        append(match.range.location)
        let token = source.substring(with: match.range)
        if token.hasPrefix("\u{1b}["), token.hasSuffix("m") {
            let params = token.dropFirst(2).dropLast()
            let numbers = params.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
            style.apply(numbers.isEmpty ? [0] : numbers)
        }
        pos = NSMaxRange(match.range)
    }
    append(source.length)
    return (plain, html + "</pre>")
}

if CommandLine.arguments.count != 1 || isatty(STDIN_FILENO) != 0 {
    print("Usage: command | screencopy-text\nCopies UTF-8 output with whitespace and ANSI styling.")
    exit(CommandLine.arguments.dropFirst() == ["--help"] ? 0 : 1)
}
let input = FileHandle.standardInput.readDataToEndOfFile()
guard let source = String(data: input, encoding: .utf8), !source.isEmpty else {
    FileHandle.standardError.write(Data("Expected nonempty UTF-8 input.\n".utf8))
    exit(1)
}
let (plain, html) = try render(source)
let item = NSPasteboardItem()
item.setString(plain, forType: .string)
item.setData(Data(html.utf8), forType: .html)
let board = NSPasteboard.general
board.clearContents()
exit(board.writeObjects([item]) ? 0 : 1)

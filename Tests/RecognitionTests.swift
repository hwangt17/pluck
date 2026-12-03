import AppKit

// Run: swiftc -swift-version 5 Sources/Recognition.swift Tests/RecognitionTests.swift -o /tmp/screencopy-recognition-tests && /tmp/screencopy-recognition-tests
@main
struct RecognitionTests {
    static func image(_ rows: [(CGFloat, CGFloat, String)], monospaced: Bool = false, dark: Bool = false, size: CGFloat = 26) -> CGImage {
        let image = NSImage(size: NSSize(width: 1200, height: 500))
        image.lockFocus()
        (dark ? NSColor.black : NSColor.white).setFill()
        NSRect(x: 0, y: 0, width: 1200, height: 500).fill()
        let font = monospaced ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : NSFont.systemFont(ofSize: size)
        for (x, y, text) in rows {
            text.draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: dark ? NSColor.white : NSColor.black])
        }
        image.unlockFocus()
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }
    static func terminalImage(size: CGFloat, dark: Bool) -> CGImage {
        let image = NSImage(size: NSSize(width: 1400, height: 350))
        image.lockFocus()
        (dark ? NSColor.black : NSColor.white).setFill()
        NSRect(x: 0, y: 0, width: 1400, height: 350).fill()
        let lines = ["const value = object.method(arg);", "echo \"hello.world; test!\" && ls -la", "if (x >= 10) { return x + 1; }"]
        for (index, line) in lines.enumerated() {
            line.draw(at: NSPoint(x: 30, y: 280 - CGFloat(index) * (size + 12)),
                      withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
                                       .foregroundColor: dark ? NSColor.white : NSColor.black])
        }
        image.unlockFocus()
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }
    static func text(_ item: NSPasteboardItem) -> String { item.string(forType: .string) ?? "" }
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { fatalError(message) }
    }
    static func main() throws {
        setbuf(stdout, nil)
        let prose = image([(30, 440, "터미널에 복사할 때 띄어쓰기 유지됐어요."), (30, 405, "더 더 허용해 주세요. Copy!"), (30, 370, "This is a wrapped sentence that continues"), (30, 335, "on the next line with repeated repeated words."), (30, 265, "A separate paragraph follows.")])
        var boxes: [CGRect] = []
        let result = try recognizeCapture(prose, asTable: false, reportLines: { boxes = $0 })
        let value = text(result)
        print("prose: \(value)")
        check(value.contains("더 더 허용해 주세요."), "Korean spacing and repetition")
        check(value.contains("repeated repeated words."), "English repetition")
        check(value.contains("continues on the next line"), "wrapped prose")
        check(value.contains("\n\nA separate paragraph"), "paragraph boundary")
        check(!value.contains("\t"), "prose classified as table")
        check(boxes.count == 5 && boxes.allSatisfy { $0.minX >= 0 && $0.maxX <= 1 && $0.minY >= 0 && $0.maxY <= 1 }, "normalized row boxes")
        let narrow = image([(30, 440, "A narrow line of text"), (30, 405, "continues here today."), (30, 335, "Another paragraph.")])
        let narrowText = text(try recognizeCapture(narrow, asTable: false))
        print("narrow: \(narrowText)")
        check(narrowText.contains("text continues here today."), "narrow wrapping")
        check(narrowText.contains("\n\nAnother paragraph."), "narrow paragraph")
        let broad = image([(30, 440, "This broader sentence stretches across the image before it"), (30, 405, "continues with punctuation, quotes, and repeated repeated words.")])
        let broadText = text(try recognizeCapture(broad, asTable: false))
        print("broad: \(broadText)")
        check(broadText.contains("it continues with punctuation,"), "broad wrapping and punctuation")
        check(!broadText.contains("\t"), "broad prose classified as table")
        let uneven = image([(30, 440, "First prose"), (300, 440, "has a gap."), (30, 405, "Second line"), (500, 405, "has another gap.")])
        let unevenText = text(try recognizeCapture(uneven, asTable: false))
        print("uneven prose: \(unevenText)")
        check(!unevenText.contains("\t"), "unaligned gaps classified as a two-row table")
        let table = image([(30, 440, "Name"), (400, 440, "Count"), (30, 405, "Apple"), (400, 405, "12")])
        let automatic = text(try recognizeCapture(table, asTable: false))
        print("two-row table: \(automatic)")
        check(automatic.contains("Name\tCount") && automatic.contains("Apple\t12"), "automatic two-row table")
        let blank = image([(30, 440, "Name"), (400, 440, "Count"), (750, 440, "Status"), (30, 405, "Apple"), (750, 405, "Ready"), (30, 370, "Orange"), (400, 370, "24"), (750, 370, "Done")])
        let cells = text(try recognizeCapture(blank, asTable: true))
        print("blank cell: \(cells)")
        check(cells.contains("Apple\t\tReady"), "blank cell")
        let code = image([(30, 440, "~~~"), (30, 405, "if ready {"), (85, 370, "print(value)"), (30, 335, "}"), (30, 300, "~~~")], monospaced: true)
        var terminalBoxes: [CGRect] = []
        let codeText = text(try recognizeTerminalCapture(code, reportLines: { terminalBoxes = $0 }))
        print("code: \(codeText)")
        check(codeText.contains("\n  ") && codeText.contains("print"), "indented code")
        check(terminalBoxes.count >= 3, "terminal row boxes")
        let dark = image([(20, 450, "권한을 한 번 더 더 허용해 주세요."), (20, 400, "Run Copy or paste here.")],
                         monospaced: true, dark: true, size: 16)
        let darkText = text(try recognizeTerminalCapture(dark))
        print("dark: " + darkText)
        check(darkText.contains("더 더 허용해 주세요.") && darkText.contains("or paste here."), "small white terminal type")
        let literal = image([(30, 440, "TC and TC are ordinary text.")])
        let literalText = text(try recognizeCapture(literal, asTable: false))
        check(literalText.contains("TC and TC"), "literal TC preserved")
        for size: CGFloat in [26, 14] {
            for dark in [false, true] {
                let terminal = text(try recognizeTerminalCapture(terminalImage(size: size, dark: dark)))
                print("terminal punctuation size=\(size) dark=\(dark): \(terminal)")
                check(terminal.contains("object.method(arg);"), "terminal period and semicolon")
                check(terminal.contains("hello.world; test!"), "terminal punctuation inside quotes")
                check(terminal.contains("x >= 10") && terminal.contains("x + 1;"), "terminal operators and semicolon")
            }
        }
        for commands in [["cat one.txt two.txt", "cat new.txt old.txt"],
                         ["printf first second", "printf third fourth"],
                         ["mkdir -p first", "mkdir -p other"]] {
            let capture = image([(30, 440, commands[0]), (30, 405, commands[1])], monospaced: true)
            let result = text(try recognizeTerminalCapture(capture))
            check(result == commands.joined(separator: "\n"), "independent command lines: " + result)
        }
        print("Recognition tests passed")
    }
}

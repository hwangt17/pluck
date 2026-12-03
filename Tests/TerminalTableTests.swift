import AppKit

// Run: swiftc -swift-version 5 Sources/Recognition.swift Sources/TerminalTable.swift Tests/TerminalTableTests.swift -o /tmp/screencopy-terminal-table-tests && /tmp/screencopy-terminal-table-tests
@main struct TerminalTableTests {
    static func image(_ text: String) -> CGImage {
        let image = NSImage(size: NSSize(width: 800, height: 300))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 800, height: 300).fill()
        for (i, line) in text.components(separatedBy: "\n").enumerated() {
            line.draw(at: NSPoint(x: 25, y: CGFloat(240 - i * 34)), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 24, weight: .regular), .foregroundColor: NSColor.black])
        }
        image.unlockFocus()
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }
    static func main() throws {
        let ascii = "+--------+-------+--------+\n| Name   | Count | Status |\n+--------+-------+--------+\n| Apple  | 12    | Ready  |\n| Orange |       | Done   |\n+--------+-------+--------+"
        let unicode = "┌────────┬───────┬────────┐\n│ Name   │ Count │ Status │\n├────────┼───────┼────────┤\n│ Apple  │ 12    │ Ready  │\n│ Orange │       │ Done   │\n└────────┴───────┴────────┘"
        let markdown = "| Name | Note |\n| :--- | ---: |\n| Apple | a\\|b |\n| Pear | |"
        let expected = "Name\tCount\tStatus\nApple\t12\tReady\nOrange\t\tDone"
        precondition(terminalTableTSV(ascii) == expected)
        precondition(terminalTableTSV(unicode) == expected)
        precondition(terminalTableTSV(markdown) == "Name\tNote\nApple\ta|b\nPear\t")
        precondition(terminalTableTSV("| Path | Value |\n| --- | --- |\n| C:\\tmp | 1 |") == "Path\tValue\nC:\\tmp\t1")
        precondition(terminalTableTSV("| a | b |\n| c | d |") == nil)
        precondition(terminalTableTSV("| a | b |\n| --- | --- |\n| c |") == nil)
        for (name, sample) in [("ASCII", ascii), ("Unicode", unicode)] {
            let observed = try recognizeTerminalCapture(image(sample)).string(forType: .string) ?? ""
            print("\(name) OCR:\n\(observed)\nparsed: \(terminalTableTSV(observed) ?? "nil")")
        }
        print("Terminal table tests passed")
    }
}

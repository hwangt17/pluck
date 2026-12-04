import AppKit

// Run: ./test.sh
@main enum PunctuationTests {
    static func render(_ lines: [String], font: NSFont, scale: CGFloat, leading: CGFloat = 1.6) -> CGImage {
        let size = font.pointSize, width: CGFloat = 520
        let height = CGFloat(lines.count) * size * leading + 30
        let context = CGContext(data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 14, y: height - 15 - CGFloat(index + 1) * size * leading),
                                    withAttributes: [.font: font, .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    static func main() throws {
        _ = NSApplication.shared
        // Text rules.
        for (input, expected) in [("example•com", "example.com"), ("v1•2•3", "v1.2.3"), ("https;//a.b", "https://a.b"),
                                  ("http;//x", "http://x"), ("12;30", "12:30"), ("(9;05)", "(9:05)"), ("•", "•"),
                                  ("1;234", "1;234"), ("a;b", "a;b"), ("3;45;6", "3;45;6"), ("서울•부산", "서울•부산")] {
            precondition(correctPunctuationText(input) == expected, "\(input) -> \(correctPunctuationText(input))")
        }
        // Absence of a comma tail or second dot needs enough pixels to prove.
        precondition(acceptsPunctuation(";", over: ":", letterHeight: 8))
        precondition(!acceptsPunctuation(":", over: ";", letterHeight: 8))
        precondition(acceptsPunctuation(":", over: ";", letterHeight: 14))
        precondition(!acceptsPunctuation(".", over: ":", letterHeight: 20))
        precondition(acceptsPunctuation(";", over: "i", letterHeight: 9) && !acceptsPunctuation("·", over: "i", letterHeight: 9))

        // Pixel checks on cases Vision got wrong before (synthetic renders).
        // Before: `d;e:f` read as `die:t`/`die:f`, `·` always read as `•`.
        let helvetica = { (size: CGFloat) in NSFont(name: "Helvetica", size: size)! }
        let cases: [(String, NSFont, CGFloat)] = [
            ("a.b.c, d;e:f", helvetica(12), 1), ("a.b.c, d;e:f", helvetica(14), 2),
            ("a · b middle", NSFont.systemFont(ofSize: 12), 1), ("a · b middle", NSFont.systemFont(ofSize: 12), 2),
            ("a · b middle", NSFont.monospacedSystemFont(ofSize: 14, weight: .regular), 2),
        ]
        for (line, font, scale) in cases {
            let got = try recognizeCapture(render([line], font: font, scale: scale), asTable: false).string(forType: .string) ?? ""
            print("\(font.fontName) \(Int(font.pointSize))pt \(Int(scale))x: \(got.debugDescription)")
            precondition(got == line, "expected \(line.debugDescription), got \(got.debugDescription)")
        }
        // Real bullets survive, at the start of a line and between items.
        for scale: CGFloat in [1, 2] {
            for font in [helvetica(12), NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)] {
                let got = try recognizeCapture(render(["• item", "item one • item two"], font: font, scale: scale), asTable: false).string(forType: .string) ?? ""
                precondition(got.hasPrefix("•") && got.contains("one • item"), "bullets at \(font.fontName) \(scale)x: \(got.debugDescription)")
            }
        }
        // Tight leading: an `i` dot from the row below fell into this row's band and,
        // paired with this row's `i` dot, read as a semicolon (`time` -> `t;me`).
        let stacked = Array(repeating: "nobody was surprised this time, it is quite likely", count: 4)
        for (font, scale) in [(NSFont.systemFont(ofSize: 16), CGFloat(1)), (NSFont.systemFont(ofSize: 13), 1), (NSFont.systemFont(ofSize: 13), 2)] {
            let text = try recognizeCapture(render(stacked, font: font, scale: scale, leading: 1.1), asTable: false).string(forType: .string) ?? ""
            precondition(!text.contains(";"), "\(font.pointSize)pt \(scale)x tight leading: \(text)")
        }
        print("Punctuation tests passed")
    }
}

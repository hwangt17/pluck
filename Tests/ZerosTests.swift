import AppKit

// Run: ./test.sh
@main enum ZerosTests {
    static func render(_ lines: [String], font: NSFont, scale: CGFloat, dark: Bool = false) -> CGImage {
        let size = font.pointSize, width: CGFloat = 640
        let height = CGFloat(lines.count) * size * 1.5 + 30
        let context = CGContext(data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 14, y: height - 15 - CGFloat(index + 1) * size * 1.5),
                                    withAttributes: [.font: font, .foregroundColor: dark ? NSColor(white: 0.9, alpha: 1) : NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    static func main() throws {
        _ = NSApplication.shared
        // Words alone, no pixels: numbers, hex, versions and lone marks are zeros.
        let none: [ZeroShape?] = []
        for (input, expected) in [("Ø", "0"), ("θ", "0"), ("v1.Ø.Ø", "v1.0.0"), ("127.Ø.Ø.1", "127.0.0.1"), ("1ØØ", "100"),
                                  ("3e@a4f9d010", "3e0a4f9d010"), ("1O0", "100"), ("0xOF", "0x0F"), ("ex0F", "0x0F"), ("8x1F", "0x1F"),
                                  ("0o17", "0o17"), ("Ørsted", "Ørsted"), ("Søren", "Søren"), ("exec", "exec"), ("user@host", "user@host"),
                                  ("Oxford", "Oxford"), ("e", "e"), ("o", "o")] {
            let got = resolveZeros(input, shapes: none, code: true, zerosMarked: false)
            precondition(got == expected, "\(input) -> \(got), expected \(expected)")
        }
        // Outside code only words with a digit change; Danish stays Danish.
        precondition(resolveZeros("Ø", shapes: none, code: false, zerosMarked: false) == "Ø")
        precondition(resolveZeros("Ørsted", shapes: [.markedZero], code: false, zerosMarked: true) == "Ørsted")
        precondition(resolveZeros("1Ø", shapes: none, code: false, zerosMarked: false) == "10")
        // Pixel verdicts.
        precondition(resolveZeros("e", shapes: [.tall], code: true, zerosMarked: false) == "0")
        precondition(resolveZeros("return", shapes: [nil, .markedZero, nil, nil, nil, nil], code: true, zerosMarked: true) == "return")
        precondition(resolveZeros("0017", shapes: [nil, .smallRing, nil, nil], code: true, zerosMarked: false) == "0o17")
        precondition(resolveZeros("0000", shapes: [.ring, .markedZero, .ring, .markedZero], code: true, zerosMarked: true) == "O0O0")
        precondition(resolveZeros("0000", shapes: [.ring, .ring, .ring, .ring], code: true, zerosMarked: false) == "0000")
        precondition(resolveZeros("88", shapes: [.markedZero, .eight], code: true, zerosMarked: true) == "08")
        precondition(resolveZeros("0Ø", shapes: [nil, .eight], code: true, zerosMarked: false) == "08")

        // Synthetic renders. Before: `return Ø`, `exit e`, `0017`, `0000`, `…3e@a4f…`.
        let lines = ["return 0", "exit 0", "O0O0", "0o17", "1000000", "0x0F", "127.0.0.1", "v1.0.0",
                     "9f1c0e7a3b4d500c1e0a8f20d0b6c3e0a4f9d010", "$ ls -la ~/code"]
        let fonts = [NSFont.monospacedSystemFont(ofSize: 14, weight: .regular), NSFont(name: "Menlo-Regular", size: 12)!,
                     NSFont(name: "Monaco", size: 12)!]
        for font in fonts {
            let capture = render(lines, font: font, scale: 2)
            for (mode, item) in [("terminal", try recognizeTerminalCapture(capture)), ("text", try recognizeCapture(capture, asTable: false))] {
                let got = item.string(forType: .string) ?? ""
                precondition(got == lines.joined(separator: "\n"), "\(font.fontName) 2x \(mode):\n\(got)")
            }
        }
        // 1x: lone zeros and hashes; O vs 0 and 0o need 2x (see the report).
        let small = ["return 0", "exit 0", "1000000", "v1.0.0", "$ ls -la ~/code"]
        let got = try recognizeTerminalCapture(render(small, font: NSFont.monospacedSystemFont(ofSize: 14, weight: .regular), scale: 1)).string(forType: .string) ?? ""
        precondition(got == small.joined(separator: "\n"), "SF Mono 1x:\n\(got)")
        // 1x Menlo and SF Mono on a dark terminal: a slashed zero's steep slash is no 8's waist (`4950` came out `4958`).
        let numbers = ["(3, 12) 4950", "listen on 8080 and 80", "since v2.4.0 and 0.04%", "from $1,250,000 to 1.9"]
        for font in [NSFont(name: "Menlo-Regular", size: 11)!, NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)] {
            let text = try recognizeCapture(render(numbers, font: font, scale: 1, dark: true), asTable: false).string(forType: .string) ?? ""
            for number in ["4950", "8080", "v2.4.0", "0.04%", "1,250,000"] {
                precondition(text.contains(number), "\(font.fontName) 1x lost \(number): \(text)")
            }
        }
        // Real 8s at the same small sizes stay 8s (a small 8's counters stack; only a slash splits them sideways).
        let eights = ["(8, 18) 8858", "listen on 8888 and 88", "since v8.8.1 and 1.88%", "hash 8f88a8 at the end"]
        for font in [NSFont(name: "Menlo-Regular", size: 11)!, NSFont(name: "Menlo-Regular", size: 10)!, NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                     NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)] {
            for dark in [true, false] {
                let text = try recognizeCapture(render(eights, font: font, scale: 1, dark: dark), asTable: false).string(forType: .string) ?? ""
                for number in ["8858", "8888", "v8.8.1", "1.88%", "8f88a8"] {
                    precondition(text.contains(number), "\(font.fontName) \(Int(font.pointSize)) 1x \(dark ? "dark" : "light") lost \(number): \(text)")
                }
            }
        }
        // Danish prose keeps Ø and ø.
        for scale: CGFloat in [1, 2] {
            let prose = try recognizeCapture(render(["Ørsted og Søren går til Østerbro."], font: NSFont.systemFont(ofSize: 14), scale: scale), asTable: false)
            let text = prose.string(forType: .string) ?? ""
            precondition(text.contains("Ørsted") && text.contains("Søren") && text.contains("Østerbro"), "Danish at \(scale)x: \(text)")
        }
        // Old-style figures draw zeros at x-height; in prose they stay digits.
        precondition(resolveZeros("2025,", shapes: [nil, .smallRing, nil, nil, nil], code: false, zerosMarked: false) == "2025,")
        precondition(resolveZeros("10일", shapes: [nil, .smallRing, nil], code: false, zerosMarked: false) == "10일")
        precondition(resolveZeros("f0r", shapes: [nil, .smallRing, nil], code: false, zerosMarked: false) == "for")
        let figures = ["Costs rose from $1,250,000 in 2025 to 0.04% of 1500,", "and v2.4.0 shipped on the 10th with 30% less."]
        for font in [NSFont(name: "Georgia", size: 13)!, NSFont(descriptor: NSFont.systemFont(ofSize: 14).fontDescriptor.withDesign(.serif)!, size: 14)!] {
            for scale: CGFloat in [1, 2] {
                let text = try recognizeCapture(render(figures, font: font, scale: scale), asTable: false).string(forType: .string) ?? ""
                for number in ["1,250,000", "2025", "0.04%", "1500", "v2.4.0", "30%"] {
                    precondition(text.contains(number), "\(font.fontName) \(scale)x lost \(number): \(text)")
                }
            }
        }
        print("Zero tests passed")
    }
}

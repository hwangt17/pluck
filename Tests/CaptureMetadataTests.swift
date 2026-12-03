import AppKit

// Run: ./test.sh
@main
enum CaptureMetadataTests {
    static func main() {
        let selection = CGRect(x: -700, y: 50, width: 400, height: 200)
        let actual = screenLines([CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25)], in: selection)
        precondition(actual == [CGRect(x: -600, y: 100, width: 200, height: 50)])
        let edge = screenLines([CGRect(x: -0.003, y: 0.1, width: 0.8, height: 0.4)], in: selection)[0]
        precondition(edge.minX == selection.minX && selection.contains(edge))
        let source = "앞 문단입니다.\n\n⌥C로 복사할 때, 권한을 한 번 더 허용해 주세요."
        precondition(agreesWithCapture(source, "앞 문단입니다. TC로 복 사할 때, 권한을 한 번 더 더 허용해 허용해 주세요."))
        precondition(agreesWithCapture("한글", "한글"))
        precondition(agreesWithCapture("⌥C", "TC"))
        precondition(!agreesWithCapture("⌥V", "TC"))
        for (original, optical) in [("x;", "x:"), ("a.b", "ab"), ("f();", "f()"), (".", ","), (";", ":")] {
            precondition(agreesWithCapture(original, optical))
        }
        for (original, optical) in [("x;", "y:"), ("0.1", "0.7"), ("foo", "fob"), ("ls -la", "cd -la"), ("wc -l", "wc -w")] {
            precondition(!agreesWithCapture(original, optical), "\(original) must not match \(optical)")
        }
        // OCR confuses l/1/I/| and O/0/o in code fonts; exact AX text must still win.
        for (original, optical) in [("ls -la", "1s -la"), ("ls -la", "Is -la"), ("ls -la", "1s -1a"), ("wc -l", "wc -1"),
                                    ("git log", "git 1og"), ("foo", "fo0"), ("9f1c0e7a3b4d5l1I0O", "9f1c0e7a3b4d511100")] {
            precondition(agreesWithCapture(original, optical), "\(original) should match \(optical)")
        }
        precondition(!agreesWithCapture("X", ""))
        precondition(!agreesWithCapture(String(repeating: "content ", count: 6), "content"))
        precondition(!agreesWithCapture("completely different", "복사할 때 한 번 더 허용해 주세요"))
        let threeLines = "First original line\nSecond original line\nThird original line"
        precondition(agreesWithCapture(threeLines, "Second original line\nThird original line"))
        precondition(agreesWithCapture(threeLines, "First original line\nThird original line"))
        precondition(agreesWithCapture(threeLines, "First original line\nSecond original line"))
        let color = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                            space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let old = ctx.makeImage()!
        precondition(samePixels(old, ctx.makeImage()!))
        ctx.setFillColor(CGColor.white)
        ctx.fill(CGRect(x: 2, y: 2, width: 1, height: 1))
        precondition(!samePixels(old, ctx.makeImage()!))
        print("Coordinate conversion and source-text validation passed")
    }
}

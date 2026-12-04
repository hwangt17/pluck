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
        // A half-point Retina selection is compared inside its whole-point enclosure.
        let half = CGRect(x: 100.5, y: 40.5, width: 50, height: 20.5)
        precondition(half.integral == CGRect(x: 100, y: 40, width: 51, height: 21))
        let crop = pixelCrop(of: half, in: half.integral, capturedPixels: CGSize(width: 102, height: 42), originalPixels: CGSize(width: 100, height: 41))
        precondition(crop == CGRect(x: 1, y: 1, width: 100, height: 41), "crop \(String(describing: crop))")
        let whole = CGRect(x: 10, y: 10, width: 30, height: 20)
        precondition(pixelCrop(of: whole, in: whole, capturedPixels: CGSize(width: 60, height: 40), originalPixels: CGSize(width: 60, height: 40))
                     == CGRect(x: 0, y: 0, width: 60, height: 40))
        // Different scales (selection on a 2x display, recapture at 1x) never compare.
        precondition(pixelCrop(of: whole, in: whole, capturedPixels: CGSize(width: 30, height: 20), originalPixels: CGSize(width: 60, height: 40)) == nil)
        let image = CGContext(data: nil, width: 102, height: 42, bitsPerComponent: 8, bytesPerRow: 408, space: color,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        image.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        image.fill(CGRect(x: 1, y: 0, width: 100, height: 41)) // bottom-left origin: rows 1...41 from the top
        let captured = image.makeImage()!
        let part = captured.cropping(to: crop!)!
        let expected = CGContext(data: nil, width: 100, height: 41, bitsPerComponent: 8, bytesPerRow: 400, space: color,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        expected.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        expected.fill(CGRect(x: 0, y: 0, width: 100, height: 41))
        precondition(samePixels(expected.makeImage()!, part), "cropped part matches the original selection")

        // Full-screen capture uses the display under the pointer, in top-left global points.
        let mainScreen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let leftAbove = CGRect(x: -1920, y: 982 - 300, width: 1920, height: 1080) // left of the main display, its bottom 682 pt up
        precondition(screenCaptureRect(containing: CGPoint(x: 700, y: 500), screenFrames: [mainScreen, leftAbove]) == CGRect(x: 0, y: 0, width: 1512, height: 982))
        precondition(screenCaptureRect(containing: CGPoint(x: -100, y: 1500), screenFrames: [mainScreen, leftAbove])
                     == CGRect(x: -1920, y: 982 - (682 + 1080), width: 1920, height: 1080))
        precondition(screenCaptureRect(containing: CGPoint(x: 1512, y: 982), screenFrames: [mainScreen]) == mainScreen, "top-right corner counts")
        precondition(screenCaptureRect(containing: CGPoint(x: 5000, y: 0), screenFrames: [mainScreen]) == nil)

        // ⌥C over a terminal: the window under the capture, front to back, never Pluck's own or a menu bar item.
        func entry(_ pid: Int32, _ layer: Int, _ rect: CGRect) -> [String: Any] {
            [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowLayer as String: layer,
             kCGWindowBounds as String: rect.dictionaryRepresentation as NSDictionary]
        }
        let terminalFrame = CGRect(x: 100, y: 80, width: 1200, height: 700)
        let windows = [entry(1, 25, CGRect(x: 0, y: 0, width: 2000, height: 30)), entry(42, 0, CGRect(x: 300, y: 300, width: 200, height: 200)),
                       entry(7, 0, terminalFrame), entry(9, 0, CGRect(x: 0, y: 0, width: 1800, height: 1100))]
        let capture = CGRect(x: 120, y: 200, width: 800, height: 300)
        precondition(windowUnder(capture, windows: windows, excluding: 42).map { [$0.pid] == [7] && $0.bounds == terminalFrame } == true)
        precondition(windowUnder(CGRect(x: 1500, y: 900, width: 10, height: 10), windows: windows, excluding: 42)?.pid == 9)
        precondition(windowUnder(CGRect(x: 5000, y: 5000, width: 10, height: 10), windows: windows, excluding: 42) == nil)
        // Every window a capture touches, at any layer: a floating panel (layer 3) counts.
        func window(_ pid: Int32, _ frame: CGRect, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
            [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowLayer as String: layer,
             kCGWindowAlpha as String: NSNumber(value: alpha), kCGWindowBounds as String: frame.dictionaryRepresentation as NSDictionary]
        }
        let stack = [window(42, CGRect(x: 0, y: 0, width: 50, height: 50)), window(5, CGRect(x: 100, y: 100, width: 80, height: 40), layer: 3),
                     window(6, CGRect(x: 0, y: 0, width: 400, height: 400), alpha: 0), window(7, CGRect(x: 0, y: 0, width: 800, height: 600)),
                     window(7, CGRect(x: 10, y: 10, width: 20, height: 20)), window(8, CGRect(x: 900, y: 0, width: 50, height: 50)),
                     window(9, CGRect(x: 0, y: 0, width: 2000, height: 30), layer: Int(CGWindowLevelForKey(.mainMenuWindow))),
                     window(10, CGRect(x: 0, y: 500, width: 2000, height: 80), layer: Int(CGWindowLevelForKey(.dockWindow))),
                     window(11, CGRect(x: 0, y: 0, width: 2000, height: 1200), layer: Int(CGWindowLevelForKey(.desktopWindow))),
                     window(12, CGRect(x: 150, y: 150, width: 30, height: 30), layer: Int(CGWindowLevelForKey(.popUpMenuWindow)))]
        let touched = windowOwners(intersecting: CGRect(x: 20, y: 20, width: 200, height: 600), windows: stack, excluding: 42)
        precondition(touched == [5, 7, 12], "panels and pop-ups count; invisible, menu bar, Dock and desktop don't: \(touched)")
        precondition(topWindowOwner(at: CGPoint(x: 120, y: 120), windows: stack, excluding: 42) == 5, "the floating panel is on top")
        precondition(topWindowOwner(at: CGPoint(x: 300, y: 300), windows: stack, excluding: 42) == 7, "an invisible window doesn't count")
        precondition(topWindowOwner(at: CGPoint(x: 5000, y: 5000), windows: stack, excluding: 42) == nil)
        // In the capture's normalized x: the window starts 20 pt before it and ends (less a 15 pt scroll bar) 365 pt after it.
        precondition(terminalWindowPlace(window: terminalFrame, capture: capture, rightChrome: 15)
                     == TerminalWindow(left: -20.0 / 800, right: (1300.0 - 15 - 120) / 800))
        precondition(terminalWindowPlace(window: terminalFrame, capture: CGRect(x: 1500, y: 0, width: 50, height: 50)) == nil)
        print("Coordinate conversion and source-text validation passed")
    }
}

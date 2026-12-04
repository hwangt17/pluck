import AppKit

// The menu bar glyph: which state shows when, its animation frames, that each state draws
// something different in every style, and the Menu bar icon setting. No status item is created;
// the setting is tested in its own UserDefaults suite.

@main enum GlyphTests {
    static func main() {
        timeline()
        frames()
        drawing()
        styles()
        setting()
        print("Glyph tests passed")
    }

    static func timeline() {
        let t0 = Date(timeIntervalSince1970: 1_000)
        var line = GlyphTimeline()
        precondition(line.state(at: t0) == .idle && line.nextChange(after: t0) == nil)
        line.historyPaused = true
        precondition(line.state(at: t0) == .paused)
        line.screenAccessMissing = true
        precondition(line.state(at: t0) == .alert, "a missing permission beats paused")

        line.beginSelecting()
        precondition(line.state(at: t0) == .aim, "a capture beats the resting badge")
        line.beginWorking(at: t0)
        precondition(line.state(at: t0.addingTimeInterval(0.1)) == .alert, "no dots for quick work")
        precondition(line.nextChange(after: t0) == t0.addingTimeInterval(GlyphTimeline.readDelay))
        precondition(line.state(at: t0.addingTimeInterval(0.31)) == .read)
        precondition(line.nextChange(after: t0.addingTimeInterval(0.5)) == nil)
        precondition(abs(line.animationTime(at: t0.addingTimeInterval(0.5)) - 0.2) < 1e-9)

        let t1 = t0.addingTimeInterval(2)
        line.finish(success: true, at: t1)
        precondition(line.state(at: t1.addingTimeInterval(0.3)) == .plucked)
        precondition(line.state(at: t1.addingTimeInterval(0.6)) == .alert, "one peck, then back to rest")
        precondition(line.nextChange(after: t1) == t1.addingTimeInterval(GlyphTimeline.pluckedDuration))

        line.screenAccessMissing = false
        line.historyPaused = false
        line.beginSelecting()
        line.finish(success: false, at: t1)
        precondition(line.state(at: t1) == .idle, "a cancel goes straight back")
    }

    static func frames() {
        // Reduce Motion: still frames only.
        precondition(GlyphFrame.at(.read, time: 0.4, reduceMotion: true) == GlyphFrame(.read))
        precondition(GlyphFrame.at(.plucked, time: 0.2, reduceMotion: true) == GlyphFrame(.plucked))
        // Dots pulse 0.25 → 1 → 0.25 each second, the second and third 0.15 s and 0.3 s later.
        let start = GlyphFrame.at(.read, time: 0, reduceMotion: false)
        precondition(abs(start.dots[0] - 0.25) < 1e-6)
        let peak = GlyphFrame.at(.read, time: 0.4, reduceMotion: false)
        precondition(abs(peak.dots[0] - 1) < 1e-6 && peak.dots[1] < 1 && peak.dots[2] < peak.dots[1])
        precondition(GlyphFrame.at(.read, time: 0.55, reduceMotion: false).dots[1] > 0.99)
        let again = GlyphFrame.at(.read, time: 1.4, reduceMotion: false)
        precondition(zip(peak.dots, again.dots).allSatisfy { abs($0 - $1) < 1e-6 }, "every second the same")
        // The peck tips in, then back.
        precondition(GlyphFrame.at(.plucked, time: 0, reduceMotion: false).peck == 0)
        precondition(abs(GlyphFrame.at(.plucked, time: 0.2, reduceMotion: false).peck - 1) < 1e-6)
        precondition(GlyphFrame.at(.plucked, time: 0.5, reduceMotion: false).peck == 0)
        precondition(GlyphFrame.at(.plucked, time: 3, reduceMotion: false).peck == 0)
        precondition(GlyphFrame(.idle).isAnimated == false && GlyphFrame(.read).isAnimated)
        precondition(GlyphFrame.at(.paused, time: 5, reduceMotion: false) == GlyphFrame(.paused))
    }

    /// RGBA of an 18 × 18 pt rendering at `scale` (2: 36 × 36), row 0 at the top.
    static func rgba(_ frame: GlyphFrame, style: MenuBarIcon = .face, scale: Int = 2) -> [UInt8] {
        let px = 18 * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: px * 4, bitsPerPixel: 32)!
        rep.size = NSSize(width: 18, height: 18)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let image = PluckGlyph.image(frame, style: style)
        precondition(image.isTemplate == (style != .colour) && image.size == NSSize(width: 18, height: 18))
        image.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
        NSGraphicsContext.restoreGraphicsState()
        let data = rep.bitmapData!
        return Array(UnsafeBufferPointer(start: data, count: px * px * 4))
    }

    /// Alpha of a 36 × 36 (2×) rendering, row 0 at the top.
    static func pixels(_ frame: GlyphFrame, style: MenuBarIcon = .face, scale: Int = 2) -> [UInt8] {
        let data = rgba(frame, style: style, scale: scale)
        return stride(from: 3, to: data.count, by: 4).map { data[$0] }
    }

    static func drawing() {
        func alpha(_ p: [UInt8], _ x: Double, _ y: Double) -> UInt8 { p[Int(y * 2) * 36 + Int(x * 2)] }
        let idle = pixels(GlyphFrame(.idle))
        // SVG coordinates (y down): comb top centre is ink, lens centre is a hole with a happy arc in it.
        precondition(alpha(idle, 9, 2) > 200, "comb")
        precondition(alpha(idle, 9, 8) > 200, "face")
        precondition(alpha(idle, 4.2, 12.2) < 40, "left lens is a hole")
        precondition(alpha(idle, 5.4, 10.2) > 150 && alpha(idle, 12.6, 10.2) > 150, "happy arcs, top middle")
        precondition(alpha(idle, 5.4, 11.4) < 60 && alpha(idle, 12.6, 11.4) < 60, "under the arcs is clear: eyes closed")
        precondition(alpha(idle, 9, 14) < 40, "beak hole")
        precondition(alpha(idle, 0.5, 17.5) == 0, "outside the head")

        let aim = pixels(GlyphFrame(.aim))
        precondition(alpha(aim, 5.4, 11.2) > 200 && alpha(aim, 5.4, 9.3) < 80, "pupils drop to look down")
        precondition(evenEyes(aim, left: 5.4, right: 12.6, y: 10.4, radius: 2.4), "two even pupils")
        let paused = pixels(GlyphFrame(.paused))
        precondition(alpha(paused, 5.4, 10.6) > 150 && alpha(paused, 6, 9.6) < 60, "eyes shut")
        let read = pixels(GlyphFrame(.read))
        precondition(alpha(read, 7.4, 14.6) < 40 && alpha(read, 9, 13.6) > 150, "dots, not a beak")
        let plucked = pixels(GlyphFrame(.plucked))
        precondition(alpha(plucked, 8, 15.4) < 40, "slip hole")
        let alert = pixels(GlyphFrame(.alert))
        precondition(alpha(alert, 13.6, 1.4) > 150 && alpha(alert, 15.2, 2.4) < 80, "badge with a cut-out mark")
        precondition(alpha(alert, 12.6, 5.0) < 60 && alpha(idle, 12.6, 5.0) > 150, "a gap around the badge")
        let states: [[UInt8]] = [idle, aim, paused, read, plucked, alert]
        precondition(Set(states.map { $0.map(String.init).joined(separator: ",") }).count == states.count, "every state looks different")
        precondition(pixels(GlyphFrame.at(.plucked, time: 0.2, reduceMotion: false)) != plucked, "the peck moves the head")
    }

    /// The ink inside each lens covers the same rows, and about as many pixels: no side-eye.
    static func evenEyes(_ p: [UInt8], left: Double, right: Double, y: Double, radius: Double, scale: Int = 2) -> Bool {
        let side = 18 * scale
        func ink(_ cx: Double) -> (rows: Set<Int>, count: Int) {
            var rows = Set<Int>(), count = 0
            for row in 0..<side {
                for col in 0..<side {
                    let x = (Double(col) + 0.5) / Double(scale), yy = (Double(row) + 0.5) / Double(scale)
                    guard (x - cx) * (x - cx) + (yy - y) * (yy - y) < radius * radius, p[row * side + col] > 128 else { continue }
                    rows.insert(row); count += 1
                }
            }
            return (rows, count)
        }
        let a = ink(left), b = ink(right)
        return a.count > 0 && a.rows == b.rows && abs(a.count - b.count) <= 2
    }

    static let allFrames: [GlyphFrame] = [
        GlyphFrame(.idle), GlyphFrame(.aim), GlyphFrame(.read), GlyphFrame(.plucked), GlyphFrame(.paused), GlyphFrame(.alert)
    ]

    static func styles() {
        BrandArt.directory = URL(fileURLWithPath: "Resources/Brand")
        precondition(ColourGlyph.isAvailable, "run from the repo root: the colour art is in Resources/Brand")
        for style in MenuBarIcon.allCases {
            for scale in [1, 2] {
                for frame in allFrames {
                    let p = pixels(frame, style: style, scale: scale)
                    precondition(p.filter { $0 > 128 }.count > 18 * scale * scale, "\(style) draws \(frame.state) at \(scale)×")
                }
                // Colour's states share a silhouette, so compare colour as well as alpha.
                let drawn = allFrames.map { rgba($0, style: style, scale: scale) }
                precondition(Set(drawn.map { $0.map(String.init).joined(separator: ",") }).count == drawn.count,
                             "every \(style) state looks different at \(scale)×")
                let still = rgba(GlyphFrame(.plucked), style: style, scale: scale)
                precondition(rgba(GlyphFrame.at(.plucked, time: 0.2, reduceMotion: false), style: style, scale: scale) != still, "\(style) pecks at \(scale)×")
            }
        }
        // Face at 1×: even pupils, and happy eyes that aren't the paused line.
        let aim1 = pixels(GlyphFrame(.aim), scale: 1)
        precondition(evenEyes(aim1, left: 5.5, right: 12.5, y: 10.5, radius: 2.4, scale: 1), "even pupils at 1×")
        // Body: hollow lenses with happy eyes and even pupils (2× centres 6.6 / 11.4).
        let body = pixels(GlyphFrame(.idle), style: .body)
        func alpha(_ p: [UInt8], _ x: Double, _ y: Double) -> UInt8 { p[Int(y * 2) * 36 + Int(x * 2)] }
        precondition(alpha(body, 9, 2) > 200 && alpha(body, 9, 7) > 200 && alpha(body, 2.2, 12) > 200, "comb, body, wing")
        precondition(alpha(body, 7, 16.5) > 200 && alpha(body, 9, 16.5) < 40, "two feet")
        precondition(alpha(body, 6.6, 10.6) < 40 && alpha(body, 6.6, 9.0) > 150, "happy eye in a hole")
        precondition(evenEyes(pixels(GlyphFrame(.aim), style: .body), left: 6.6, right: 11.4, y: 9.3, radius: 2.0), "body: even pupils")
        // Colour is the artwork: coloured pixels, not a tinted template.
        let colour = rgba(GlyphFrame(.idle), style: .colour)
        let orange = stride(from: 0, to: colour.count, by: 4).filter { (i: Int) -> Bool in
            let red = Int(colour[i]), blue = Int(colour[i + 2])
            return colour[i + 3] > 200 && red - blue > 80
        }
        precondition(orange.count > 4, "the colour hen has her orange comb")
        precondition(ColourGlyph.artName(.paused) == "hen-sleep" && ColourGlyph.artName(.aim) == "hen-up" && ColourGlyph.artName(.plucked) == "hen-happy")
    }

    static func setting() {
        let suite = "pluck.tests.glyph.\(ProcessInfo.processInfo.processIdentifier)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(GeneralSettings(defaults: defaults).menuBarIcon == .face, "Face unless chosen")
        GeneralSettings(defaults: defaults).menuBarIcon = .body
        precondition(GeneralSettings(defaults: defaults).menuBarIcon == .body, "the choice persists")
        precondition(defaults.string(forKey: "menuBarIcon") == "body")
        GeneralSettings(defaults: defaults).menuBarIcon = .colour
        precondition(GeneralSettings(defaults: defaults).menuBarIcon == .colour)
        defaults.set("rainbow", forKey: "menuBarIcon")
        precondition(GeneralSettings(defaults: defaults).menuBarIcon == .face, "an unknown value reads as Face")
        precondition(MenuBarIcon.allCases.map(\.title) == ["Face", "Body", "Colour"])
    }
}

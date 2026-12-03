import AppKit

// The menu bar glyph: which state shows when, its animation frames, and that each state draws
// something different. No status item is created.

@main enum GlyphTests {
    static func main() {
        timeline()
        frames()
        drawing()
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

    /// Alpha of a 36 × 36 (2×) rendering, row 0 at the top.
    static func pixels(_ frame: GlyphFrame) -> [UInt8] {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 36, pixelsHigh: 36, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 36 * 4, bitsPerPixel: 32)!
        rep.size = NSSize(width: 18, height: 18)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let image = PluckGlyph.image(frame)
        precondition(image.isTemplate && image.size == NSSize(width: 18, height: 18))
        image.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
        NSGraphicsContext.restoreGraphicsState()
        let data = rep.bitmapData!
        return (0..<(36 * 36)).map { data[$0 * 4 + 3] }
    }

    static func drawing() {
        func alpha(_ p: [UInt8], _ x: Double, _ y: Double) -> UInt8 { p[Int(y * 2) * 36 + Int(x * 2)] }
        let idle = pixels(GlyphFrame(.idle))
        // SVG coordinates (y down): comb top centre is ink, lens centre is a hole with a pupil beside it.
        precondition(alpha(idle, 9, 2) > 200, "comb")
        precondition(alpha(idle, 9, 8) > 200, "face")
        precondition(alpha(idle, 4.2, 11.4) < 40, "left lens is a hole")
        precondition(alpha(idle, 6, 9.9) > 200, "left pupil")
        precondition(alpha(idle, 9, 14) < 40, "beak hole")
        precondition(alpha(idle, 0.5, 17.5) == 0, "outside the head")

        let aim = pixels(GlyphFrame(.aim))
        precondition(alpha(aim, 6, 11) > 200 && alpha(aim, 6, 9.6) < 80, "pupils drop to look down")
        let paused = pixels(GlyphFrame(.paused))
        precondition(alpha(paused, 5.4, 10.6) > 150 && alpha(paused, 6, 9.6) < 60, "eyes shut")
        let read = pixels(GlyphFrame(.read))
        precondition(alpha(read, 7.4, 14.6) < 40 && alpha(read, 9, 13.7) > 150, "dots, not a beak")
        let plucked = pixels(GlyphFrame(.plucked))
        precondition(alpha(plucked, 8, 15.4) < 40, "slip hole")
        let alert = pixels(GlyphFrame(.alert))
        precondition(alpha(alert, 13.6, 1.4) > 150 && alpha(alert, 15.2, 2.4) < 80, "badge with a cut-out mark")
        precondition(alpha(alert, 12.6, 5.0) < 60 && alpha(idle, 12.6, 5.0) > 150, "a gap around the badge")
        let states: [[UInt8]] = [idle, aim, paused, read, plucked, alert]
        precondition(Set(states.map { $0.map(String.init).joined(separator: ",") }).count == states.count, "every state looks different")
        precondition(pixels(GlyphFrame.at(.plucked, time: 0.2, reduceMotion: false)) != plucked, "the peck moves the head")
    }
}

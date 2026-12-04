import AppKit

// The menu bar hen, drawn with Core Graphics in one of three styles (Settings → General → Menu bar
// icon): Face, her head as an 18 pt template image (the default); Body, her front full body, also a
// template; Colour, the brand artwork itself. Geometry is in 18 × 18 units, y down, as in the
// mock-ups (glyphopts/opts.swift), so it can be checked number for number.

/// Which hen the menu bar shows. The raw value is what UserDefaults keeps.
enum MenuBarIcon: String, CaseIterable, Identifiable {
    case face, body, colour

    var id: String { rawValue }
    var title: String {
        switch self {
        case .face: return "Face"
        case .body: return "Body"
        case .colour: return "Colour"
        }
    }
    /// Template styles take the menu bar's ink; Colour keeps its own colours.
    var isTemplate: Bool { self != .colour }
}

enum GlyphState: Equatable {
    case idle
    /// The user is dragging a selection: two even pupils look down at it.
    case aim
    /// Text recognition is running: three dots in place of the beak.
    case read
    /// Copied: the slip is in her beak (and she pecks once).
    case plucked
    /// History is paused: eyes shut.
    case paused
    /// Screen Recording is missing: a badge top right.
    case alert
}

/// One drawn frame: a state plus the animation values for it.
struct GlyphFrame: Equatable {
    var state: GlyphState
    /// 0…1, how far into the peck (plucked only).
    var peck: CGFloat = 0
    /// Opacity of the three read dots, 0…1 each.
    var dots: [CGFloat] = [1, 1, 1]

    init(_ state: GlyphState, peck: CGFloat = 0, dots: [CGFloat] = [1, 1, 1]) {
        self.state = state
        self.peck = peck
        self.dots = dots
    }

    /// Frame `t` seconds into `state`'s animation (brand page: dots pulse every second, staggered
    /// 0.15 s; the peck tips forward and back in 0.5 s). Reduce Motion gets the still frame.
    static func at(_ state: GlyphState, time t: TimeInterval, reduceMotion: Bool) -> GlyphFrame {
        guard !reduceMotion else { return GlyphFrame(state) }
        switch state {
        case .read:
            let dots = [0.0, 0.15, 0.3].map { delay -> CGFloat in
                let p = (t - delay).truncatingRemainder(dividingBy: 1)
                let phase = p < 0 ? p + 1 : p
                // 0 → 40 %: .25 → 1, 40 % → 100 %: 1 → .25.
                let up = phase < 0.4 ? phase / 0.4 : 1 - (phase - 0.4) / 0.6
                return CGFloat(0.25 + 0.75 * up)
            }
            return GlyphFrame(.read, dots: dots)
        case .plucked:
            let p = min(1, max(0, t / 0.5))
            let amount = p < 0.4 ? p / 0.4 : 1 - (p - 0.4) / 0.6
            return GlyphFrame(.plucked, peck: CGFloat(amount))
        default:
            return GlyphFrame(state)
        }
    }

    var isAnimated: Bool { state == .read || state == .plucked }
}

enum PluckGlyph {
    static let size: CGFloat = 18

    /// The status item image, drawn again for each representation (1× and 2×). On a 1× display the
    /// template styles use `drawPixels`, the same hen on whole pixels, so the lenses don't blur into
    /// grey; Colour uses artwork scaled down for that pixel size.
    static func image(_ frame: GlyphFrame, style requested: MenuBarIcon = .face) -> NSImage {
        // Without its artwork (a broken bundle), Colour shows Face rather than nothing.
        let style = requested == .colour && !ColourGlyph.isAvailable ? .face : requested
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            // Drawn once per representation, so this is the real scale (1 or 2). Only here: GlyphView
            // draws `draw` under a canvas scale that says nothing about the display.
            let oneX = cg.userSpaceToDeviceSpaceTransform.a < 1.5
            switch style {
            case .colour: ColourGlyph.draw(frame, in: cg, scale: oneX ? 1 : 2)
            case .face, .body: oneX ? drawPixels(frame, style: style, in: cg) : draw(frame, style: style, in: cg)
            }
            return true
        }
        image.isTemplate = style.isTemplate
        image.accessibilityDescription = "Pluck"
        return image
    }

    /// Draws into an 18 × 18 y-up context (black ink, transparent holes; Colour ignores `color`).
    static func draw(_ frame: GlyphFrame, style: MenuBarIcon = .face, in cg: CGContext, color: CGColor = NSColor.black.cgColor) {
        switch style {
        case .face: drawFace(frame, in: cg, color: color)
        case .body: BodyGlyph.draw(frame, in: cg, color: color)
        case .colour: ColourGlyph.draw(frame, in: cg, scale: 2)
        }
    }

    /// The 1× template hen: the same parts moved onto whole pixels. Colour has no pixel variant.
    static func drawPixels(_ frame: GlyphFrame, style: MenuBarIcon = .face, in cg: CGContext, color: CGColor = NSColor.black.cgColor) {
        switch style {
        case .face: drawFacePixels(frame, in: cg, color: color)
        case .body: BodyGlyph.drawPixels(frame, in: cg, color: color)
        case .colour: ColourGlyph.draw(frame, in: cg, scale: 1)
        }
    }

    /// Face: comb, square head with two lens rings, a beak cut out, and closed happy eyes.
    private static func drawFace(_ frame: GlyphFrame, in cg: CGContext, color: CGColor) {
        cg.saveGState()
        defer { cg.restoreGState() }
        // SVG units from here on: origin top left, y down.
        cg.translateBy(x: 0, y: size)
        cg.scaleBy(x: 1, y: -1)
        cg.setFillColor(color)
        cg.setStrokeColor(color)
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { cg.endTransparencyLayer() }

        let state = frame.state == .alert ? GlyphState.idle : frame.state
        cg.saveGState()
        if frame.peck > 0 {
            // transform-origin 30 % 60 % of the head's box (x 1.75…16.25, y 0.5…16.7).
            let origin = CGPoint(x: 6.1, y: 10.2)
            cg.translateBy(x: 0.7 * frame.peck, y: 0.9 * frame.peck)
            cg.translateBy(x: origin.x, y: origin.y)
            cg.rotate(by: 6 * frame.peck * .pi / 180)
            cg.translateBy(x: -origin.x, y: -origin.y)
        }
        // Head: comb, square face and the two lens bulges.
        addComb(cg, centerX: 9, base: 5.0)
        cg.addPath(CGPath(roundedRect: CGRect(x: 2.3, y: 4.5, width: 13.4, height: 12.2), cornerWidth: 3.6, cornerHeight: 3.6, transform: nil))
        cg.addPath(circle(5.4, 10.4, 3.65))
        cg.addPath(circle(12.6, 10.4, 3.65))
        cg.fillPath(using: .winding)

        // Holes: lenses and the beak (or the read dots, or the slip).
        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        cg.addPath(circle(5.4, 10.4, 2.55))
        cg.addPath(circle(12.6, 10.4, 2.55))
        cg.fillPath()
        switch state {
        case .read:
            for (index, x) in [7.4, 9.0, 10.6].enumerated() {
                let alpha = index < frame.dots.count ? frame.dots[index] : 1
                cg.setFillColor(NSColor.black.withAlphaComponent(alpha).cgColor)
                cg.addPath(circle(x, 14.6, 0.7))
                cg.fillPath()
            }
        case .plucked:
            cg.addPath(CGPath(roundedRect: CGRect(x: 7.4, y: 13.5, width: 3.2, height: 2.4), cornerWidth: 0.5, cornerHeight: 0.5, transform: nil))
            cg.fillPath()
        default:
            addBeak(cg, centerX: 9, top: 13.4, width: 2, height: 1.6)
            cg.fillPath()
        }
        cg.restoreGState()

        // Eyes in the lens holes: shut lines, two even pupils looking down, or happy arcs.
        switch state {
        case .paused:
            cg.setLineWidth(0.95)
            cg.setLineCap(.round)
            cg.move(to: CGPoint(x: 4, y: 10.6)); cg.addLine(to: CGPoint(x: 6.8, y: 10.6))
            cg.move(to: CGPoint(x: 11.2, y: 10.6)); cg.addLine(to: CGPoint(x: 14, y: 10.6))
            cg.strokePath()
        case .aim:
            cg.addPath(circle(5.4, 11.2, 1.05))
            cg.addPath(circle(12.6, 11.2, 1.05))
            cg.fillPath()
        default:
            happyEye(cg, 5.4, 10.6, 1.25)
            happyEye(cg, 12.6, 10.6, 1.25)
        }
        cg.restoreGState()

        if frame.state == .alert { drawBadge(cg) }
    }

    /// The alert badge top right: a clear ring, the badge, and an "!" cut out of it.
    static func drawBadge(_ cg: CGContext) {
        // Clear a ring around the badge, fill the badge, then cut an "!" out of it.
        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        cg.addPath(circle(15.2, 2.8, 3.6))
        cg.fillPath()
        cg.restoreGState()
        cg.addPath(circle(15.2, 2.8, 2.6))
        cg.fillPath()
        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        cg.setLineWidth(0.9)
        cg.setLineCap(.round)
        cg.move(to: CGPoint(x: 15.2, y: 1.6)); cg.addLine(to: CGPoint(x: 15.2, y: 3.1))
        cg.strokePath()
        cg.addPath(circle(15.2, 4.1, 0.45))
        cg.fillPath()
        cg.restoreGState()
    }

    /// The 1× face: the same parts as `drawFace`, moved onto whole pixels (18 × 18, SVG units, y down).
    /// Face 14 × 12 at x 2…16, y 5…17; lenses 7 px with 5 px holes, so each ring is one clean pixel;
    /// happy eyes 3 px wide, pupils 2 × 2; a 2 × 2 beak; comb spikes 2 px wide with 1 px gaps. Everything is centred on x 9.
    private static func drawFacePixels(_ frame: GlyphFrame, in cg: CGContext, color: CGColor) {
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.translateBy(x: 0, y: size)
        cg.scaleBy(x: 1, y: -1)
        cg.setFillColor(color)
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { cg.endTransparencyLayer() }
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
        func clear(_ draw: () -> Void) {
            cg.saveGState()
            cg.setBlendMode(.destinationOut)
            draw()
            cg.restoreGState()
        }

        let state = frame.state == .alert ? GlyphState.idle : frame.state
        // A whole-pixel peck: one pixel right and down at the bottom of the nod.
        let nod: CGFloat = frame.peck > 0.5 ? 1 : 0
        cg.saveGState()
        cg.translateBy(x: nod, y: nod)
        // Comb: the middle spike is taller; the outer two lean out by half a spike at the top.
        cg.fill([rect(8, 1, 2, 4), rect(5, 2, 2, 3), rect(5, 1, 1, 1), rect(11, 2, 2, 3), rect(12, 1, 1, 1)])
        cg.addPath(CGPath(roundedRect: rect(2, 5, 14, 12), cornerWidth: 3, cornerHeight: 3, transform: nil))
        cg.fillPath()
        clear {
            // Lens holes (5 px rounds in 7 px lenses), then the beak, read dots or slip.
            cg.fill(lensHolePixels(x: 3, y: 8) + lensHolePixels(x: 10, y: 8))
            switch state {
            case .read:
                for (index, x) in [CGFloat(6), 8, 10].enumerated() {
                    let alpha = index < frame.dots.count ? frame.dots[index] : 1
                    cg.setFillColor(NSColor.black.withAlphaComponent(alpha).cgColor)
                    cg.fill(rect(x, 14, 1, 1))
                }
            case .plucked:
                cg.fill(rect(7, 14, 4, 2))
            default:
                cg.fill(rect(8, 14, 2, 2))
            }
        }
        cg.setFillColor(color)
        switch state {
        case .paused:
            cg.fill([rect(4, 10, 3, 1), rect(11, 10, 3, 1)])
        case .aim:
            // Both pupils the same size, row and offset in their lens (not mirrored: no cross-eye).
            cg.fill([rect(5, 10, 2, 2), rect(12, 10, 2, 2)])
        default:
            // Happy eyes: a 3 px "^" in each 5 px hole, a clear pixel either side.
            cg.fill(happyPixels(centerX: 5, top: 10) + happyPixels(centerX: 12, top: 10))
        }
        cg.restoreGState()

        if frame.state == .alert { drawPixelBadge(cg, color: color) }
    }

    /// A 5 × 5 lens hole with its corners left on: crisp at 1×, where an anti-aliased circle greys
    /// the pixels around the eye.
    static func lensHolePixels(x: CGFloat, y: CGFloat) -> [CGRect] {
        [CGRect(x: x + 1, y: y, width: 3, height: 1), CGRect(x: x, y: y + 1, width: 5, height: 3), CGRect(x: x + 1, y: y + 4, width: 3, height: 1)]
    }

    /// A closed happy eye on whole pixels: one pixel on top, two below either side of it.
    static func happyPixels(centerX x: CGFloat, top y: CGFloat) -> [CGRect] {
        [CGRect(x: x, y: y, width: 1, height: 1), CGRect(x: x - 1, y: y + 1, width: 1, height: 1), CGRect(x: x + 1, y: y + 1, width: 1, height: 1)]
    }

    /// The 1× badge: 5 px top right with a one-pixel clear ring and an "!" cut out of it.
    static func drawPixelBadge(_ cg: CGContext, color: CGColor) {
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        cg.fillEllipse(in: rect(12, -1, 7, 7))
        cg.restoreGState()
        cg.setFillColor(color)
        cg.fillEllipse(in: rect(13, 0, 5, 5))
        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        cg.fill([rect(15, 1, 1, 2), rect(15, 4, 1, 1)])
        cg.restoreGState()
    }

    static func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2), transform: nil)
    }

    /// A pill `w` × `h` centred on (cx, cy), turned `degrees` about its centre.
    static func pill(_ cx: CGFloat, _ cy: CGFloat, _ w: CGFloat, _ h: CGFloat, _ degrees: CGFloat) -> CGPath {
        var t = CGAffineTransform(translationX: cx, y: cy).rotated(by: degrees * .pi / 180)
        return CGPath(roundedRect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h), cornerWidth: w / 2, cornerHeight: w / 2, transform: &t)
    }

    /// The comb: three pills on `base`, the outer two leaning out 24°.
    static func addComb(_ cg: CGContext, centerX cx: CGFloat, base: CGFloat) {
        cg.addPath(pill(cx - 2.3, base - 1.4, 1.9, 3.6, -24))
        cg.addPath(pill(cx, base - 1.9, 2.1, 4.2, 0))
        cg.addPath(pill(cx + 2.3, base - 1.4, 1.9, 3.6, 24))
    }

    /// A downward triangle beak, `top` its flat edge.
    static func addBeak(_ cg: CGContext, centerX cx: CGFloat, top: CGFloat, width: CGFloat, height: CGFloat) {
        cg.move(to: CGPoint(x: cx - width / 2, y: top))
        cg.addLine(to: CGPoint(x: cx + width / 2, y: top))
        cg.addLine(to: CGPoint(x: cx, y: top + height))
        cg.closePath()
    }

    /// A closed, smiling eye: an arch `w` either side of (x, y), 1 unit thick with round ends.
    static func happyEye(_ cg: CGContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat) {
        cg.saveGState()
        cg.setLineWidth(1.0)
        cg.setLineCap(.round)
        cg.move(to: CGPoint(x: x - w, y: y + w * 0.45))
        cg.addQuadCurve(to: CGPoint(x: x + w, y: y + w * 0.45), control: CGPoint(x: x, y: y - w * 0.8))
        cg.strokePath()
        cg.restoreGState()
    }
}

/// Which glyph the menu bar shows, from what Pluck is doing. Pure, so the timing can be tested.
/// Priority: what a capture is doing (aim, read, plucked) over a missing permission over paused.
struct GlyphTimeline {
    /// "Reading…" (glyph dots and the pop-up) only shows when the work takes longer than this.
    static let readDelay: TimeInterval = 0.3
    static let pluckedDuration: TimeInterval = 0.6

    enum Phase: Equatable {
        case none
        case selecting
        case working(since: Date)
        case plucked(at: Date)
    }

    var screenAccessMissing = false
    var historyPaused = false
    private(set) var phase: Phase = .none

    mutating func beginSelecting() { phase = .selecting }
    /// The selection is done and Pluck is reading it.
    mutating func beginWorking(at now: Date) { phase = .working(since: now) }
    /// The capture ended: success pecks, anything else goes straight back to rest.
    mutating func finish(success: Bool, at now: Date) { phase = success ? .plucked(at: now) : .none }

    var restingState: GlyphState {
        screenAccessMissing ? .alert : historyPaused ? .paused : .idle
    }

    func state(at now: Date) -> GlyphState {
        switch phase {
        case .none: return restingState
        case .selecting: return .aim
        case .working(let since): return now.timeIntervalSince(since) >= Self.readDelay ? .read : restingState
        case .plucked(let at): return now.timeIntervalSince(at) < Self.pluckedDuration ? .plucked : restingState
        }
    }

    /// When `state(at:)` next changes on its own, if it will.
    func nextChange(after now: Date) -> Date? {
        switch phase {
        case .working(let since):
            let at = since.addingTimeInterval(Self.readDelay)
            return at > now ? at : nil
        case .plucked(let at):
            let end = at.addingTimeInterval(Self.pluckedDuration)
            return end > now ? end : nil
        default: return nil
        }
    }

    /// Seconds into the current state's animation.
    func animationTime(at now: Date) -> TimeInterval {
        switch phase {
        case .working(let since): return now.timeIntervalSince(since) - Self.readDelay
        case .plucked(let at): return now.timeIntervalSince(at)
        default: return 0
        }
    }
}

/// Drives the status item image from a `GlyphTimeline`, ticking only while something moves.
final class GlyphAnimator {
    private weak var button: NSStatusBarButton?
    private(set) var timeline = GlyphTimeline()
    private var timer: Timer?
    private var shown: GlyphFrame?
    /// Which hen to draw (Settings → Menu bar icon). A change redraws at once.
    var style: MenuBarIcon = .face {
        didSet {
            guard style != oldValue else { return }
            shown = nil
            refresh()
        }
    }

    init(button: NSStatusBarButton?) {
        self.button = button
        refresh()
    }

    func update(_ change: (inout GlyphTimeline) -> Void) {
        change(&timeline)
        refresh()
    }

    private func refresh() {
        let now = Date()
        let state = timeline.state(at: now)
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        show(GlyphFrame.at(state, time: timeline.animationTime(at: now), reduceMotion: reduce))
        let moving = GlyphFrame(state).isAnimated && !reduce
        if moving || timeline.nextChange(after: now) != nil {
            if timer == nil {
                let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.refresh() }
                RunLoop.main.add(t, forMode: .common)
                timer = t
            }
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    private func show(_ frame: GlyphFrame) {
        guard frame != shown else { return }
        shown = frame
        button?.image = PluckGlyph.image(frame, style: style)
    }
}

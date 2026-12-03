import AppKit

// The menu bar hen: brand.js GLYPH.A drawn with Core Graphics as an 18 pt template image.
// The geometry is the SVG's (y down, 18 × 18 units), so it can be checked number for number.

enum GlyphState: Equatable {
    case idle
    /// The user is dragging a selection: pupils drop to look at it.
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

    /// The status item image: a template, drawn again for each representation (1× and 2×). On a 1×
    /// display it uses `drawPixels`, the same hen on whole pixels, so the lenses don't blur into grey.
    static func image(_ frame: GlyphFrame) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            // Drawn once per representation, so this is the real scale (1 or 2). Only here: GlyphView
            // draws `draw` under a canvas scale that says nothing about the display.
            if cg.userSpaceToDeviceSpaceTransform.a < 1.5 {
                drawPixels(frame, in: cg)
            } else {
                draw(frame, in: cg)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Pluck"
        return image
    }

    /// Draws into an 18 × 18 y-up context (black ink, transparent holes).
    static func draw(_ frame: GlyphFrame, in cg: CGContext, color: CGColor = NSColor.black.cgColor) {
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
        for path in combPaths() { cg.addPath(path) }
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
            cg.addPath(beakPath())
            cg.fillPath()
        }
        cg.restoreGState()

        // Pupils (or shut eyes), drawn in the lens holes.
        if state == .paused {
            cg.setLineWidth(0.95)
            cg.setLineCap(.round)
            cg.move(to: CGPoint(x: 4, y: 10.6)); cg.addLine(to: CGPoint(x: 6.8, y: 10.6))
            cg.move(to: CGPoint(x: 11.2, y: 10.6)); cg.addLine(to: CGPoint(x: 14, y: 10.6))
            cg.strokePath()
        } else {
            let leftY: CGFloat = state == .aim ? 11 : 9.9
            let rightY: CGFloat = state == .aim ? 11 : 10.8
            cg.addPath(circle(6, leftY, 1.05))
            cg.addPath(circle(13.1, rightY, 1.05))
            cg.fillPath()
        }
        cg.restoreGState()

        if frame.state == .alert {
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
    }

    /// The 1× hen: the same parts as `draw`, moved onto whole pixels (18 × 18, SVG units, y down).
    /// Face 14 × 12 at x 2…16, y 5…17; lenses 7 px with 5 px holes, so each ring is one clean pixel;
    /// pupils 2 × 2; a 2 × 2 beak; comb spikes 2 px wide with 1 px gaps. Everything is centred on x 9.
    static func drawPixels(_ frame: GlyphFrame, in cg: CGContext, color: CGColor = NSColor.black.cgColor) {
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
            // Lens holes (5 px circles in 7 px lenses), then the beak, read dots or slip.
            cg.addEllipse(in: rect(3, 8, 5, 5))
            cg.addEllipse(in: rect(10, 8, 5, 5))
            cg.fillPath()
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
            cg.fill([rect(5, 10, 2, 2), rect(12, 10, 2, 2)])
        default:
            cg.fill([rect(5, 9, 2, 2), rect(12, 10, 2, 2)])
        }
        cg.restoreGState()

        if frame.state == .alert {
            // A 5 px badge top right with a one-pixel clear ring and an "!" cut out of it.
            clear { cg.fillEllipse(in: rect(12, -1, 7, 7)) }
            cg.fillEllipse(in: rect(13, 0, 5, 5))
            clear { cg.fill([rect(15, 1, 1, 2), rect(15, 4, 1, 1)]) }
        }
    }

    private static func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> CGPath {
        CGPath(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2), transform: nil)
    }

    /// Three pills; the outer two lean out 20° about their own centres.
    private static func combPaths() -> [CGPath] {
        func pill(_ rect: CGRect, rotate degrees: CGFloat, about center: CGPoint) -> CGPath {
            var t = CGAffineTransform(translationX: center.x, y: center.y)
                .rotated(by: degrees * .pi / 180)
                .translatedBy(x: -center.x, y: -center.y)
            return CGPath(roundedRect: rect, cornerWidth: 0.85, cornerHeight: 0.85, transform: &t)
        }
        return [
            pill(CGRect(x: 6.4, y: 1.2, width: 1.7, height: 4.2), rotate: -20, about: CGPoint(x: 7.25, y: 3.3)),
            pill(CGRect(x: 8.15, y: 0.6, width: 1.7, height: 4.6), rotate: 0, about: .zero),
            pill(CGRect(x: 9.9, y: 1.2, width: 1.7, height: 4.2), rotate: 20, about: CGPoint(x: 10.75, y: 3.3))
        ]
    }

    /// M7.9 13.6 Q9 13.1 10.1 13.6 Q9.7 14.7 9 15.2 Q8.3 14.7 7.9 13.6 Z
    private static func beakPath() -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 7.9, y: 13.6))
        p.addQuadCurve(to: CGPoint(x: 10.1, y: 13.6), control: CGPoint(x: 9, y: 13.1))
        p.addQuadCurve(to: CGPoint(x: 9, y: 15.2), control: CGPoint(x: 9.7, y: 14.7))
        p.addQuadCurve(to: CGPoint(x: 7.9, y: 13.6), control: CGPoint(x: 8.3, y: 14.7))
        p.closeSubpath()
        return p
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
        button?.image = PluckGlyph.image(frame)
    }
}

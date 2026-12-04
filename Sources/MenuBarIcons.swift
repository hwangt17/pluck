import AppKit
import ImageIO

// The two other menu bar hens (see PluckGlyph for Face and the states):
// Body, Plucky's front full body as a template (glyphopts/opts.swift "B"), and
// Colour, the brand artwork (Resources/Brand/hen*.png) scaled down, with its own badge and dots.

/// Body: comb, a boxy body with two wing pills and feet, lens holes with happy eyes, a beak cut out.
enum BodyGlyph {
    /// Draws into an 18 × 18 y-up context (black ink, transparent holes).
    static func draw(_ frame: GlyphFrame, in cg: CGContext, color: CGColor) {
        typealias G = PluckGlyph
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.translateBy(x: 0, y: G.size)
        cg.scaleBy(x: 1, y: -1)
        cg.setFillColor(color)
        cg.setStrokeColor(color)
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { cg.endTransparencyLayer() }

        let state = frame.state == .alert ? GlyphState.idle : frame.state
        cg.saveGState()
        // Plucked: a small hop (the comb has 1.4 units of room above it).
        if frame.peck > 0 { cg.translateBy(x: 0, y: -1.2 * frame.peck) }
        G.addComb(cg, centerX: 9, base: 5.4)
        cg.addPath(CGPath(roundedRect: CGRect(x: 3.2, y: 4.8, width: 11.6, height: 10.8), cornerWidth: 3.6, cornerHeight: 3.6, transform: nil))
        cg.addPath(G.pill(2.6, 11.6, 2.0, 4.0, 18))
        cg.addPath(G.pill(15.4, 11.6, 2.0, 4.0, -18))
        cg.fillPath(using: .winding)
        cg.fill([CGRect(x: 6.3, y: 15.4, width: 1.8, height: 1.9), CGRect(x: 9.9, y: 15.4, width: 1.8, height: 1.9)])

        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        cg.addPath(G.circle(6.6, 9.3, 2.2))
        cg.addPath(G.circle(11.4, 9.3, 2.2))
        cg.fillPath()
        switch state {
        case .read:
            for (index, x) in [7.5, 9.0, 10.5].enumerated() {
                let alpha = index < frame.dots.count ? frame.dots[index] : 1
                cg.setFillColor(NSColor.black.withAlphaComponent(alpha).cgColor)
                cg.addPath(G.circle(x, 12.6, 0.62))
                cg.fillPath()
            }
        case .plucked:
            cg.addPath(CGPath(roundedRect: CGRect(x: 7.6, y: 11.6, width: 2.8, height: 2.2), cornerWidth: 0.45, cornerHeight: 0.45, transform: nil))
            cg.fillPath()
        default:
            G.addBeak(cg, centerX: 9, top: 11.6, width: 2, height: 1.5)
            cg.fillPath()
        }
        cg.restoreGState()

        switch state {
        case .paused:
            cg.setLineWidth(0.95)
            cg.setLineCap(.round)
            cg.move(to: CGPoint(x: 5.4, y: 9.5)); cg.addLine(to: CGPoint(x: 7.8, y: 9.5))
            cg.move(to: CGPoint(x: 10.2, y: 9.5)); cg.addLine(to: CGPoint(x: 12.6, y: 9.5))
            cg.strokePath()
        case .aim:
            cg.addPath(G.circle(6.6, 10.0, 0.95))
            cg.addPath(G.circle(11.4, 10.0, 0.95))
            cg.fillPath()
        default:
            G.happyEye(cg, 6.6, 9.4, 1.15)
            G.happyEye(cg, 11.4, 9.4, 1.15)
        }
        cg.restoreGState()

        if frame.state == .alert { G.drawBadge(cg) }
    }

    /// The 1× body on whole pixels: body 14 × 11 at x 2…16, y 5…16 (wider than at 2×, so each lens
    /// is a 5 px hole with a one-pixel ring, as Face's); wings 1 px out, tips 2 px; feet 2 × 2.
    static func drawPixels(_ frame: GlyphFrame, in cg: CGContext, color: CGColor) {
        typealias G = PluckGlyph
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.translateBy(x: 0, y: G.size)
        cg.scaleBy(x: 1, y: -1)
        cg.setFillColor(color)
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { cg.endTransparencyLayer() }
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }

        let state = frame.state == .alert ? GlyphState.idle : frame.state
        cg.saveGState()
        cg.translateBy(x: 0, y: frame.peck > 0.5 ? -1 : 0)
        // Comb as Face's 1× comb; wings lean in at the top.
        cg.fill([rect(8, 1, 2, 4), rect(5, 2, 2, 3), rect(5, 1, 1, 1), rect(11, 2, 2, 3), rect(12, 1, 1, 1)])
        cg.addPath(CGPath(roundedRect: rect(2, 5, 14, 11), cornerWidth: 3, cornerHeight: 3, transform: nil))
        cg.fillPath()
        cg.fill([rect(1, 10, 1, 4), rect(0, 12, 1, 2), rect(16, 10, 1, 4), rect(17, 12, 1, 2)])
        cg.fill([rect(6, 16, 2, 2), rect(10, 16, 2, 2)])
        cg.saveGState()
        cg.setBlendMode(.destinationOut)
        cg.fill(G.lensHolePixels(x: 3, y: 7) + G.lensHolePixels(x: 10, y: 7))
        switch state {
        case .read:
            for (index, x) in [CGFloat(6), 8, 10].enumerated() {
                let alpha = index < frame.dots.count ? frame.dots[index] : 1
                cg.setFillColor(NSColor.black.withAlphaComponent(alpha).cgColor)
                cg.fill(rect(x, 13, 1, 1))
            }
        case .plucked:
            cg.fill(rect(7, 12, 4, 2))
        default:
            cg.fill(rect(8, 12, 2, 2))
        }
        cg.restoreGState()
        cg.setFillColor(color)
        switch state {
        case .paused:
            cg.fill([rect(4, 9, 3, 1), rect(11, 9, 3, 1)])
        case .aim:
            cg.fill([rect(5, 9, 2, 2), rect(12, 9, 2, 2)])
        default:
            cg.fill(G.happyPixels(centerX: 5, top: 9) + G.happyPixels(centerX: 12, top: 9))
        }
        cg.restoreGState()

        if frame.state == .alert { G.drawPixelBadge(cg, color: color) }
    }
}

/// Colour: the brand hen. idle hen, aim hen-up, plucked hen-happy (with a bob), paused hen-sleep,
/// read hen with three pulsing dots, alert hen with a badge. Not a template.
enum ColourGlyph {
    /// The artwork's drawn part in its 600 × 539 canvas (the same box in all four), top-left origin.
    static let artBox = CGRect(x: 43, y: 11, width: 545, height: 525)
    static let accent = CGColor(srgbRed: 0xE5 / 255.0, green: 0x53 / 255.0, blue: 0x1A / 255.0, alpha: 1)

    /// Downscaled art per name and pixel scale: the status item redraws at 30 fps while it moves.
    private static var cache: [String: CGImage] = [:]

    static var isAvailable: Bool { BrandArt.url("hen") != nil }

    static func artName(_ state: GlyphState) -> String {
        switch state {
        case .aim: return "hen-up"
        case .plucked: return "hen-happy"
        case .paused: return "hen-sleep"
        case .idle, .read, .alert: return "hen"
        }
    }

    /// `name` cropped to `artBox` and fitted, bottom-aligned, into an 18 × 18 pt square at `scale`
    /// pixels per point. Halved step by step first, so the downscale doesn't alias.
    static func art(_ name: String, scale: Int) -> CGImage? {
        let key = "\(name)@\(scale)"
        if let hit = cache[key] { return hit }
        guard let url = BrandArt.url(name), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let full = CGImageSourceCreateImageAtIndex(source, 0, nil), var image = full.cropping(to: artBox) else { return nil }
        let side = Int(PluckGlyph.size) * scale
        let fit = CGFloat(side) / CGFloat(max(image.width, image.height))
        let target = CGSize(width: CGFloat(image.width) * fit, height: CGFloat(image.height) * fit)
        while image.width > Int(target.width) * 2, let half = resample(image, to: CGSize(width: image.width / 2, height: image.height / 2)) {
            image = half
        }
        guard let ctx = context(side, side) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: (CGFloat(side) - target.width) / 2, y: 0, width: target.width, height: target.height))
        let result = ctx.makeImage()
        cache[key] = result
        return result
    }

    private static func context(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func resample(_ image: CGImage, to size: CGSize) -> CGImage? {
        guard let ctx = context(Int(size.width), Int(size.height)) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(origin: .zero, size: size))
        return ctx.makeImage()
    }

    /// Draws into an 18 × 18 y-up context with art made for `scale` pixels per point.
    static func draw(_ frame: GlyphFrame, in cg: CGContext, scale: Int) {
        guard let image = art(artName(frame.state), scale: scale) else { return }
        let size = PluckGlyph.size
        cg.saveGState()
        defer { cg.restoreGState() }
        cg.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { cg.endTransparencyLayer() }
        // Plucked bobs down (a peck) by up to one point, on whole pixels at 1×.
        let bob = scale == 1 ? (frame.peck > 0.5 ? 1 : 0) : (frame.peck * 2).rounded() / 2
        cg.interpolationQuality = .high
        cg.draw(image, in: CGRect(x: 0, y: -bob, width: size, height: size))

        // Overlays in y-down units, like the template glyphs.
        cg.translateBy(x: 0, y: size)
        cg.scaleBy(x: 1, y: -1)
        switch frame.state {
        case .read:
            // Three dots over the ground shadow, pulsing like the template dots, each with a clear rim.
            let xs: [CGFloat] = [5.6, 9, 12.4]
            cg.saveGState()
            cg.setBlendMode(.destinationOut)
            for x in xs { cg.addPath(PluckGlyph.circle(x, 16.2, 1.75)) }
            cg.fillPath()
            cg.restoreGState()
            for (index, x) in xs.enumerated() {
                let alpha = index < frame.dots.count ? frame.dots[index] : 1
                cg.setFillColor(accent.copy(alpha: alpha) ?? accent)
                cg.addPath(PluckGlyph.circle(x, 16.2, 1.15))
                cg.fillPath()
            }
        case .alert:
            cg.saveGState()
            cg.setBlendMode(.destinationOut)
            cg.addPath(PluckGlyph.circle(15.2, 2.8, 3.4))
            cg.fillPath()
            cg.restoreGState()
            cg.setFillColor(accent)
            cg.addPath(PluckGlyph.circle(15.2, 2.8, 2.6))
            cg.fillPath()
            cg.setStrokeColor(.white)
            cg.setFillColor(.white)
            cg.setLineWidth(0.9)
            cg.setLineCap(.round)
            cg.move(to: CGPoint(x: 15.2, y: 1.6)); cg.addLine(to: CGPoint(x: 15.2, y: 3.1))
            cg.strokePath()
            cg.addPath(PluckGlyph.circle(15.2, 4.1, 0.45))
            cg.fillPath()
        default:
            break
        }
    }
}

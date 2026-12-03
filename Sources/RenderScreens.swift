import AppKit
import SwiftUI

// Developer mode: `Pluck --render-screens <dir> [--dark]` draws the menu panel, every pop-up card,
// the menu bar glyph in each state and the app icon to PNGs, with sample data, then exits. It runs
// before anything else in main(): no history folder, no UserDefaults, no hot keys, no pasteboard.
enum ScreenRenderer {
    /// Handles the render flags; returns false when there are none.
    static func handle(_ arguments: [String]) -> Bool {
        guard let flag = arguments.firstIndex(of: "--render-screens"), flag + 1 < arguments.count else { return false }
        let dir = URL(fileURLWithPath: arguments[flag + 1], isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let schemes: [ColorScheme] = arguments.contains("--dark") ? [.dark] : arguments.contains("--light") ? [.light] : [.light, .dark]
        MainActor.assumeIsolated {
            for scheme in schemes { renderScreens(scheme, to: dir) }
            renderGlyphs(to: dir)
            renderIcon(to: dir)
        }
        return true
    }

    // MARK: Sample data

    static func sampleKeys() -> [ShortcutAction: String] {
        var keys = [ShortcutAction: String]()
        for action in ShortcutAction.allCases { keys[action] = action.defaultCombo?.display }
        return keys
    }

    static func samplePanel(paused: Bool = false, access: Bool = true, empty: Bool = false) -> PanelModel {
        let now = Date()
        let text = "The quarterly report shows revenue grew 18% while costs stayed flat across all three regions.\nNorth: 21%\nSouth: 16%\nWest: 17%"
        let entry = ClipEntry(date: now.addingTimeInterval(-20), kind: .text, preview: text, key: "sample", byteCount: text.utf8.count,
                              types: [["public.utf8-plain-text"]], inlineItems: nil,
                              source: ClipSource(bundleID: "com.apple.Safari", name: "Safari"),
                              capture: CaptureInfo(mode: .text, exact: true, lines: 4))
        let last = LastCard.make(entry: entry, now: now)
        return PanelModel(historyPaused: paused, screenAccess: access, last: empty ? nil : last,
                          historyCount: empty ? 0 : 214, todayCount: empty ? 0 : 38, keys: sampleKeys())
    }

    static let sampleReports: [(String, PluckReport)] = [
        ("reading", .reading(table: true)),
        ("exact", .text(lines: 4, exact: true, codeLike: false, app: "Safari")),
        ("pixels-code", .text(lines: 12, exact: false, codeLike: true, app: "Terminal")),
        ("pixels-plain", .text(lines: 3, exact: false, codeLike: false, app: "Preview")),
        ("table", .table(rows: 5, columns: 3, markdown: false)),
        ("markdown", .table(rows: 5, columns: 3, markdown: true)),
        ("image", .image(width: 1280, height: 720, app: "Safari")),
        ("no-text", .noText),
        ("no-screen", .noScreenAccess),
        ("needs-accessibility", .needsAccessibility),
        ("exact-unavailable", .exactUnavailable(reason: "The app didn’t give Pluck its text for this area.")),
        ("copied", .copied(accessibilityOff: true)),
        ("copied-paste-failed", .copied(accessibilityOff: false)),
        ("copied-again", .copiedAgain(detail: "4 lines")),
        ("failed", .failed("The screen capture could not be read."))
    ]

    // MARK: Rendering

    @MainActor private static func renderScreens(_ scheme: ColorScheme, to dir: URL) {
        let suffix = scheme == .dark ? "dark" : "light"
        let panels: [(String, PanelModel)] = [
            ("normal", samplePanel()), ("empty", samplePanel(empty: true)),
            ("paused", samplePanel(paused: true)), ("paused-no-access", samplePanel(paused: true, access: false)),
            ("no-access", samplePanel(access: false))
        ]
        for (name, model) in panels {
            let view = PanelView(model: model)
                .compositingGroup()
                .shadow(color: .black.opacity(scheme == .dark ? 0.6 : 0.28), radius: 30, y: 18)
                .padding(40)
                .background(desk(scheme))
            write(view, scheme: scheme, to: dir.appendingPathComponent("panel-\(name)-\(suffix).png"))
        }
        for (name, report) in sampleReports {
            let view = HUDWindowContent(card: .card(for: report)).background(desk(scheme))
            write(view, scheme: scheme, to: dir.appendingPathComponent("hud-\(name)-\(suffix).png"))
        }
        // All cards together, like the design's #popups section.
        let sheet = VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(stride(from: 0, to: sampleReports.count, by: 3)), id: \.self) { start in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(start..<min(start + 3, sampleReports.count), id: \.self) { i in
                        HUDWindowContent(card: .card(for: sampleReports[i].1))
                    }
                }
            }
        }
        .padding(10)
        .background(desk(scheme))
        write(sheet, scheme: scheme, to: dir.appendingPathComponent("huds-\(suffix).png"))
    }

    private static func desk(_ scheme: ColorScheme) -> LinearGradient {
        scheme == .dark
            ? LinearGradient(colors: [Color(hex: 0x1B2340), Color(hex: 0x33294A), Color(hex: 0x4A3326)], startPoint: .topLeading, endPoint: .bottomTrailing)
            : LinearGradient(colors: [Color(hex: 0x9DB4DC), Color(hex: 0xCDB7DC), Color(hex: 0xF1CFB2)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    @MainActor private static func write<V: View>(_ view: V, scheme: ColorScheme, to url: URL) {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme))
        renderer.scale = 2
        guard let image = renderer.cgImage else {
            FileHandle.standardError.write(Data("could not render \(url.lastPathComponent)\n".utf8))
            return
        }
        writePNG(image, to: url)
    }

    private static func writePNG(_ image: CGImage, to url: URL) {
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print(url.path)
    }

    /// Each glyph state at 1× and 2× (real pixels, as the menu bar draws them), plus a magnified
    /// sheet: rows = states, columns = 1× and 2× on a light and a dark menu bar.
    private static func renderGlyphs(to dir: URL) {
        let frames: [(String, GlyphFrame)] = [
            ("idle", GlyphFrame(.idle)), ("aim", GlyphFrame(.aim)), ("read", GlyphFrame(.read)),
            ("read-pulse", GlyphFrame.at(.read, time: 0.4, reduceMotion: false)), ("plucked", GlyphFrame(.plucked)),
            ("plucked-peck", GlyphFrame.at(.plucked, time: 0.2, reduceMotion: false)), ("paused", GlyphFrame(.paused)),
            ("alert", GlyphFrame(.alert))
        ]
        var tiles: [[CGImage]] = []
        for (name, frame) in frames {
            var row: [CGImage] = []
            for scale in [1, 2] {
                guard let raw = glyphBitmap(frame, scale: scale) else { continue }
                writePNG(raw, to: dir.appendingPathComponent("glyph-\(name)@\(scale)x.png"))
                row.append(raw)
            }
            tiles.append(row)
        }
        // Magnified sheet, nearest neighbour so the pixels stay visible.
        let cell = 144, gap = 12
        let columns = 4
        let width = columns * cell + (columns + 1) * gap, height = tiles.count * cell + (tiles.count + 1) * gap
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.setFillColor(NSColor(white: 0.6, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .none
        for (r, row) in tiles.enumerated() {
            for (c, background, ink) in [(0, 0.93, 0.0), (1, 0.93, 0.0), (2, 0.16, 1.0), (3, 0.16, 1.0)] {
                let image = row[c % 2]
                let rect = CGRect(x: gap + c * (cell + gap), y: height - (r + 1) * (cell + gap), width: cell, height: cell)
                ctx.setFillColor(NSColor(white: background, alpha: 1).cgColor)
                ctx.fill(rect)
                // Template: tint the glyph's alpha with the menu bar's ink.
                ctx.saveGState()
                ctx.clip(to: rect, mask: image)
                ctx.setFillColor(NSColor(white: ink, alpha: 1).cgColor)
                ctx.fill(rect)
                ctx.restoreGState()
            }
        }
        if let sheet = ctx.makeImage() { writePNG(sheet, to: dir.appendingPathComponent("glyph-sheet.png")) }
    }

    private static func glyphBitmap(_ frame: GlyphFrame, scale: Int) -> CGImage? {
        let px = 18 * scale
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: 18, height: 18)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        PluckGlyph.image(frame).draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage
    }

    /// The icon Finder shows for this bundle (its Pluck.icns), at 512 and 32 px.
    private static func renderIcon(to dir: URL) {
        let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        for px in [512, 64, 32] {
            var rect = NSRect(x: 0, y: 0, width: px, height: px)
            if let cg = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil) {
                writePNG(cg, to: dir.appendingPathComponent("icon-\(px).png"))
            }
        }
    }
}

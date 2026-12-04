import AppKit
import SwiftUI

// The menu panel and the pop-up card, after ~/Pages/pluck/screens.html (#panel, #popups):
// a pale canvas, white rounded cards, one hot orange for actions, heavy tight titles, small
// orange eyebrows and the hen. Views are plain functions of their models, so the live windows
// and `--render-screens` draw the same thing.

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// The screens page's tokens (.scr), light and dark.
struct PluckPalette {
    let canvas, card, ink, muted, faint, line, chip, accent, eyebrow, soft, ok, okSoft, warn, warnSoft: Color

    static let light = PluckPalette(
        canvas: Color(hex: 0xF1F1F1), card: Color(hex: 0xFFFFFF), ink: Color(hex: 0x0E1413), muted: Color(hex: 0x6E6E73),
        faint: Color(hex: 0xA1A1A6), line: Color(hex: 0x000000, opacity: 0.07), chip: Color(hex: 0xE6E6E6),
        accent: Color(hex: 0xE5531A), eyebrow: Color(hex: 0xD4561A), soft: Color(hex: 0xFBE6DC),
        ok: Color(hex: 0x1E9E4A), okSoft: Color(hex: 0xDFF3E5), warn: Color(hex: 0xB76E00), warnSoft: Color(hex: 0xFFF0D6))
    static let dark = PluckPalette(
        canvas: Color(hex: 0x1A1A1B), card: Color(hex: 0x262628), ink: Color(hex: 0xF3F3F3), muted: Color(hex: 0xA3A3A8),
        faint: Color(hex: 0x6C6C71), line: Color(hex: 0xFFFFFF, opacity: 0.08), chip: Color(hex: 0x333336),
        accent: Color(hex: 0xFF6A2B), eyebrow: Color(hex: 0xFF8A55), soft: Color(hex: 0x3B251B),
        ok: Color(hex: 0x3CC46A), okSoft: Color(hex: 0x173022), warn: Color(hex: 0xF2B144), warnSoft: Color(hex: 0x3A2C12))

    static func of(_ scheme: ColorScheme) -> PluckPalette { scheme == .dark ? dark : light }
}

/// Hen artwork from the app bundle (Resources/Brand), cached.
enum BrandArt {
    private static var cache: [String: NSImage] = [:]
    /// Where to look when the bundle has no artwork (tests point it at Resources/Brand).
    static var directory: URL?

    static func url(_ name: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png") { return url }
        guard let directory else { return nil }
        let url = directory.appendingPathComponent(name + ".png")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func image(_ name: String) -> NSImage? {
        if let hit = cache[name] { return hit }
        guard let url = url(name), let image = NSImage(contentsOf: url) else { return nil }
        cache[name] = image
        return image
    }
}

// MARK: - Small parts

struct HenHead: View {
    var mood: HenMood = .normal
    var width: CGFloat

    var body: some View {
        // The head artwork is 240 × 256.
        Group {
            if let image = BrandArt.image(mood.headName) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Color.clear
            }
        }
        .frame(width: width, height: width * 256 / 240)
        .accessibilityHidden(true)
    }
}

struct KeyCap: View {
    @Environment(\.colorScheme) private var scheme
    var text: String
    var onAccent = false
    var small = false
    var dimmed = false

    var body: some View {
        let p = PluckPalette.of(scheme)
        Text(text)
            .font(.system(size: small ? 11 : 12, weight: .semibold))
            .foregroundStyle(onAccent ? Color.white : p.ink)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, small ? 5 : 7)
            .padding(.vertical, small ? 1 : 2)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(onAccent ? Color.white.opacity(0.22) : p.chip))
            .opacity(dimmed ? 0.6 : 1)
    }
}

struct Pill: View {
    var text: String
    var foreground: Color
    var background: Color

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(foreground)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Capsule().fill(background))
    }
}

/// .p-btn: orange (or grey "ghost") with a label left and an optional key cap or arrow right.
struct PluckButtonLabel: View {
    @Environment(\.colorScheme) private var scheme
    var title: String
    var ghost = false
    var small = true
    var key: String?
    var arrow = false
    var stretch = true

    var body: some View {
        let p = PluckPalette.of(scheme)
        HStack(spacing: 10) {
            Text(title).lineLimit(1)
            if stretch { Spacer(minLength: 0) }
            if let key { KeyCap(text: key, onAccent: !ghost) }
            if arrow { Text("→") }
        }
        .font(.system(size: small ? 13 : 14, weight: .semibold))
        .foregroundStyle(ghost ? p.ink : Color.white)
        .padding(.horizontal, small ? 12 : 16)
        .padding(.vertical, small ? 7 : 12)
        .frame(maxWidth: stretch ? .infinity : nil, minHeight: small ? 0 : 0)
        .background(RoundedRectangle(cornerRadius: small ? 11 : 14, style: .continuous).fill(ghost ? p.chip : p.accent))
        .contentShape(RoundedRectangle(cornerRadius: small ? 11 : 14, style: .continuous))
    }
}

/// Clucky's two tilted squares (yellow behind, orange in front) with a white symbol; 60-unit box.
struct TileArtView: View {
    var art: TileArt
    var size: CGFloat = 42

    var body: some View {
        Canvas { ctx, canvas in
            let s = canvas.width / 60
            ctx.scaleBy(x: s, y: s)
            var back = ctx
            back.translateBy(x: 21, y: 25)
            back.rotate(by: .degrees(-12))
            back.fill(Path(roundedRect: CGRect(x: -15, y: -15, width: 30, height: 30), cornerRadius: 9, style: .continuous),
                      with: .color(Color(hex: 0xF2AE1C)))
            var front = ctx
            front.translateBy(x: 36, y: 36)
            front.rotate(by: .degrees(10))
            front.fill(Path(roundedRect: CGRect(x: -17, y: -17, width: 34, height: 34), cornerRadius: 10, style: .continuous),
                       with: .color(Color(hex: 0xD4561A)))
            front.scaleBy(x: 0.82, y: 0.82)
            Self.drawSymbol(art, in: &front)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private static func drawSymbol(_ art: TileArt, in ctx: inout GraphicsContext) {
        let white = GraphicsContext.Shading.color(.white)
        func stroke(_ path: Path, _ width: CGFloat) {
            ctx.stroke(path, with: white, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        }
        switch art {
        case .text:
            var p = Path()
            p.move(to: CGPoint(x: -9, y: -6)); p.addLine(to: CGPoint(x: 9, y: -6))
            p.move(to: CGPoint(x: -9, y: 0)); p.addLine(to: CGPoint(x: 9, y: 0))
            p.move(to: CGPoint(x: -9, y: 6)); p.addLine(to: CGPoint(x: 2, y: 6))
            stroke(p, 3)
        case .table:
            var p = Path(CGRect(x: -9, y: -8, width: 18, height: 16))
            p.move(to: CGPoint(x: -9, y: -2)); p.addLine(to: CGPoint(x: 9, y: -2))
            p.move(to: CGPoint(x: -9, y: 3)); p.addLine(to: CGPoint(x: 9, y: 3))
            p.move(to: CGPoint(x: -2, y: -8)); p.addLine(to: CGPoint(x: -2, y: 8))
            ctx.stroke(p, with: white, style: StrokeStyle(lineWidth: 2.6, lineCap: .butt, lineJoin: .round))
        case .terminal:
            var p = Path()
            p.move(to: CGPoint(x: -9, y: -6)); p.addLine(to: CGPoint(x: -3, y: -1)); p.addLine(to: CGPoint(x: -9, y: 4))
            p.move(to: CGPoint(x: 0, y: 5)); p.addLine(to: CGPoint(x: 9, y: 5))
            stroke(p, 3)
        case .image:
            var p = Path()
            p.move(to: CGPoint(x: -9, y: 7)); p.addLine(to: CGPoint(x: -3, y: -1)); p.addLine(to: CGPoint(x: 2, y: 5))
            p.addLine(to: CGPoint(x: 5, y: 2)); p.addLine(to: CGPoint(x: 10, y: 7)); p.closeSubpath()
            ctx.fill(p, with: white)
            ctx.fill(Path(ellipseIn: CGRect(x: 2, y: -8, width: 6, height: 6)), with: white)
        case .window:
            ctx.stroke(Path(roundedRect: CGRect(x: -10, y: -8, width: 20, height: 16), cornerRadius: 3), with: white, lineWidth: 2.6)
            var p = Path()
            p.move(to: CGPoint(x: -10, y: -3)); p.addLine(to: CGPoint(x: 10, y: -3))
            ctx.stroke(p, with: white, lineWidth: 2.6)
        case .screen:
            ctx.stroke(Path(roundedRect: CGRect(x: -10, y: -8, width: 20, height: 13), cornerRadius: 2.5), with: white, lineWidth: 2.6)
            var p = Path()
            p.move(to: CGPoint(x: -4, y: 9)); p.addLine(to: CGPoint(x: 4, y: 9))
            stroke(p, 2.6)
        }
    }
}

/// The menu bar glyph drawn in colour at any size (the "Reading…" card's icon, Settings' and the
/// welcome window's previews). Template styles take `color`; Colour keeps its own.
struct GlyphView: View {
    var frame: GlyphFrame
    var size: CGFloat
    var color: Color
    var style: MenuBarIcon = .face

    var body: some View {
        Canvas { ctx, canvas in
            let cgColor = NSColor(color).cgColor
            ctx.withCGContext { cg in
                // SwiftUI's context is y-down; PluckGlyph.draw expects y-up.
                cg.translateBy(x: 0, y: canvas.height)
                cg.scaleBy(x: canvas.width / PluckGlyph.size, y: -canvas.height / PluckGlyph.size)
                PluckGlyph.draw(frame, style: style, in: cg, color: cgColor)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Pop-up card

struct HUDView: View {
    @Environment(\.colorScheme) private var scheme
    var card: HUDCard
    var onButton: (HUDButton) -> Void = { _ in }

    var body: some View {
        let p = PluckPalette.of(scheme)
        HStack(alignment: .center, spacing: 12) {
            icon(p)
            VStack(alignment: .leading, spacing: 0) {
                Text(card.eyebrow)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(card.tone == .warn ? p.warn : card.tone == .muted ? p.muted : p.eyebrow)
                    .fixedSize(horizontal: false, vertical: true)
                if let number = card.number {
                    Text(number)
                        .font(.system(size: 28, weight: .heavy))
                        .tracking(-1.12)
                        .foregroundStyle(p.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .padding(.top, 1)
                }
                if let sub = card.sub {
                    Text(sub)
                        .font(.system(size: 12.5))
                        .foregroundStyle(p.muted)
                        .lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
                if let button = card.button {
                    Button { onButton(button) } label: {
                        PluckButtonLabel(title: button.title, stretch: false)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .frame(width: 250)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(p.card))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
            .strokeBorder(scheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.1), lineWidth: 0.5))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func icon(_ p: PluckPalette) -> some View {
        switch card.icon {
        case .head(let mood): HenHead(mood: mood, width: 44)
        case .tile(let art): TileArtView(art: art, size: 46)
        case .glyph(let state): GlyphView(frame: GlyphFrame(state), size: 34, color: p.ink)
        }
    }
}

/// Plays a compact pop-up's exit: set by `PluckHUD.hide` just before the window goes.
final class HenPopMotion: ObservableObject {
    @Published var leaving = false
}

/// A speech bubble with its tail at the bottom left, pointing back at the hen.
struct ShoutBubble: Shape {
    static let tail: CGFloat = 7

    /// One outline, the tail taking the place of the bottom-left corner, so body and tail can't
    /// part (two overlapping subpaths drawn in opposite directions leave a seam).
    func path(in rect: CGRect) -> Path {
        let tail = Self.tail
        let body = CGRect(x: rect.minX + tail, y: rect.minY, width: rect.width - tail, height: rect.height - tail)
        let r = min(10, body.height / 2)
        var path = Path()
        path.move(to: CGPoint(x: body.minX, y: body.minY + r))
        path.addArc(tangent1End: CGPoint(x: body.minX, y: body.minY), tangent2End: CGPoint(x: body.minX + r, y: body.minY), radius: r)
        path.addLine(to: CGPoint(x: body.maxX - r, y: body.minY))
        path.addArc(tangent1End: CGPoint(x: body.maxX, y: body.minY), tangent2End: CGPoint(x: body.maxX, y: body.minY + r), radius: r)
        path.addLine(to: CGPoint(x: body.maxX, y: body.maxY - r))
        path.addArc(tangent1End: CGPoint(x: body.maxX, y: body.maxY), tangent2End: CGPoint(x: body.maxX - r, y: body.maxY), radius: r)
        path.addLine(to: CGPoint(x: body.minX + 16, y: body.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: body.minX, y: body.maxY - r * 0.7))
        path.closeSubpath()
        return path
    }
}

/// The hen pop-up's button: a small white pill, quieter than the bubble it sits under.
struct HenPopButtonLabel: View {
    var title: String

    var body: some View {
        Text(title)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Color(hex: 0xD4561A))
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(Color.white))
            .overlay(Capsule().strokeBorder(Color.black.opacity(0.1), lineWidth: 0.5))
            .contentShape(Capsule())
    }
}

/// The small pop-up for successes and progress: the hen, no box around it, shouting "Pluck!" in a
/// bubble. It hops in, the bubble pops a beat later, and both hop away at the end. The card's
/// button (Undo, Show text) sits under the bubble when it has one.
struct HenPop: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var card: HUDCard
    @ObservedObject var motion: HenPopMotion
    var onButton: (HUDButton) -> Void = { _ in }
    @State private var henUp: Bool
    @State private var bubbleUp: Bool

    /// `animated`: start hidden and pop in (the live pop-up); false draws it at rest (rendered screens).
    init(card: HUDCard, motion: HenPopMotion = HenPopMotion(), animated: Bool = false, onButton: @escaping (HUDButton) -> Void = { _ in }) {
        self.card = card
        self.motion = motion
        self.onButton = onButton
        _henUp = State(initialValue: !animated)
        _bubbleUp = State(initialValue: !animated)
    }

    static let henWidth: CGFloat = 46

    var body: some View {
        let still = reduceMotion
        let hen = (henUp || still) && !motion.leaving
        let bubble = (bubbleUp || still) && !motion.leaving
        HStack(alignment: .top, spacing: -3) {
            HenCharacter(mood: card.mood, width: Self.henWidth)
                .padding(.top, 14)
                .scaleEffect(x: hen ? 1 : 0.5, y: hen ? 1 : 0.3, anchor: .bottom)
                .offset(y: hen || still ? 0 : 10)
                .opacity(hen ? 1 : 0)
            VStack(alignment: .leading, spacing: 4) {
                Text(card.shout)
                    .font(.system(size: 14, weight: .black))
                    .tracking(-0.3)
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10)
                    .padding(.top, 5)
                    .padding(.bottom, 5 + ShoutBubble.tail)
                    .padding(.leading, ShoutBubble.tail)
                    .background(ShoutBubble().fill(Color(hex: 0xE5531A)))
                    .scaleEffect(bubble ? 1 : 0.2, anchor: .bottomLeading)
                    .rotationEffect(.degrees(bubble || still ? -5 : -18), anchor: .bottomLeading)
                    .opacity(bubble ? 1 : 0)
                if let button = card.button {
                    Button { onButton(button) } label: {
                        HenPopButtonLabel(title: button.title)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, ShoutBubble.tail + 2)
                    .opacity(bubble ? 1 : 0)
                }
            }
        }
        .onAppear {
            guard !henUp else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { henUp = true }
            withAnimation(.spring(response: 0.26, dampingFraction: 0.45).delay(0.1)) { bubbleUp = true }
        }
        // With a button, its own title stays in what VoiceOver reads; the pop-up's announcement says the rest.
        .accessibilityElement(children: card.button == nil ? .ignore : .contain)
        .accessibilityLabel(card.eyebrow)
    }

    /// How long the exit takes; the window goes when it's done.
    static let exitDuration: TimeInterval = 0.15
}

/// The pop-up as its window shows it: the shouting hen for successes and progress, the card (with room
/// for its soft shadow) for problems.
struct HUDWindowContent: View {
    @Environment(\.colorScheme) private var scheme
    var card: HUDCard
    /// Set by the live pop-up, a new value per pop-up so the hen pops up again; nil draws it at rest.
    var token: Int? = nil
    /// The live pop-up's exit switch (see `HenPopMotion`).
    var motion = HenPopMotion()
    var onButton: (HUDButton) -> Void = { _ in }

    /// Space around the visible pop-up: the card's soft shadow, or the hen's bounce.
    static func room(for card: HUDCard) -> CGFloat { card.compact ? 16 : 28 }

    var body: some View {
        if card.compact {
            HenPop(card: card, motion: motion, animated: token != nil, onButton: onButton)
                .id(token ?? 0)
                .padding(Self.room(for: card))
        } else {
            HUDView(card: card, onButton: onButton)
                .compositingGroup()
                .shadow(color: .black.opacity(scheme == .dark ? 0.6 : 0.22), radius: 18, y: 10)
                .padding(Self.room(for: card))
        }
    }
}

// MARK: - Menu panel

struct PanelModel: Equatable {
    var historyPaused: Bool
    var screenAccess: Bool
    /// The newest history entries (at most `RecentCard.limit`), newest first; empty when history is.
    var recent: [RecentCard]
    var historyCount: Int
    var todayCount: Int
    /// Display strings ("⌥C") for actions that have a shortcut.
    var keys: [ShortcutAction: String]
}

struct PanelActions {
    /// Paste (and ↩) and Copy again act on the page showing, by entry id.
    var paste: (UUID) -> Void = { _ in }
    var copyAgain: (UUID) -> Void = { _ in }
    var capture: (ShortcutAction) -> Void = { _ in }
    var openHistory: () -> Void = {}
    var openSettings: () -> Void = {}
    var togglePause: () -> Void = {}
    var fixAccess: () -> Void = {}
}

struct PanelView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.pluckStill) private var still
    var model: PanelModel
    var actions = PanelActions()
    @ObservedObject var pager = PanelPager()
    @ObservedObject var thumbnails = PanelThumbnails()

    static let width: CGFloat = 340
    /// The recent card's page width: the panel less its padding.
    private static let pageWidth: CGFloat = width - 32
    /// The preview slot's height, the same for text, code, a table and an image, so every page (and
    /// the panel, which measures itself once) is the same height.
    private static let slotHeight: CGFloat = 64
    private static let tiles: [(caps: String, title: String, action: ShortcutAction, art: TileArt)] = [
        ("Text", "Copy text", .copyText, .text), ("Table", "Table", .captureTable, .table),
        ("Terminal", "Terminal", .copyTerminal, .terminal), ("Image", "Area", .captureImageArea, .image),
        ("Window", "Window", .captureWindow, .window), ("Screen", "Screen", .captureFullScreen, .screen)
    ]

    var body: some View {
        let p = PluckPalette.of(scheme)
        VStack(alignment: .leading, spacing: 0) {
            header(p)
            if !model.screenAccess {
                accessCard(p).padding(.top, 12)
            }
            if model.historyPaused {
                pausedCard(p).padding(.top, model.screenAccess ? 12 : 8)
            }
            if model.screenAccess && !model.historyPaused {
                Group {
                    if model.recent.isEmpty { emptyCard(p) } else { recentCarousel(p) }
                }
                .padding(.top, 12)
            }
            tiles(p).padding(.top, 10)
            historyRow(p).padding(.top, 10)
            footer(p).padding(.top, 12)
        }
        .padding(16)
        .frame(width: Self.width)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(p.canvas))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func header(_ p: PluckPalette) -> some View {
        HStack {
            HStack(spacing: 7) {
                HenHead(width: 30)
                Text("Pluck").font(.system(size: 24, weight: .heavy)).tracking(-0.96).foregroundStyle(p.ink)
            }
            Spacer()
            if model.historyPaused {
                Pill(text: "Paused", foreground: p.warn, background: p.warnSoft)
            } else {
                Pill(text: "History on", foreground: p.ok, background: p.okSoft)
            }
        }
    }

    private func card<Content: View>(_ p: PluckPalette, fill: Color? = nil, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(fill ?? p.card))
    }

    // MARK: Recent copies

    /// The newest copies as pages of one card: swipe or scroll sideways, ‹ › or ← →. Every page has
    /// the same height (a hidden copy of the first sets it), so turning one never resizes the panel.
    private func recentCarousel(_ p: PluckPalette) -> some View {
        let ids = model.recent.map(\.id)
        return VStack(spacing: 0) {
            recentPage(model.recent[0], p)
                .hidden()
                .accessibilityHidden(true)
                .overlay {
                    if still, let shown = model.recent.first(where: { $0.id == pager.current(in: ids) }) {
                        // ImageRenderer draws scroll views blank: renders show the page on its own.
                        recentPage(shown, p)
                    } else {
                        recentScroller(p)
                    }
                }
            if ids.count > 1 {
                pageControl(ids, p).padding(.top, 8)
            }
        }
    }

    private func recentScroller(_ p: PluckPalette) -> some View {
        let ids = model.recent.map(\.id)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(model.recent) { recentPage($0, p).frame(width: Self.pageWidth) }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $pager.page)
        .scrollDisabled(ids.count < 2)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .id(pager.generation)
    }

    private func recentPage(_ item: RecentCard, _ p: PluckPalette) -> some View {
        card(p) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.eyebrow).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.eyebrow).lineLimit(1)
                            Text(item.detail).font(.system(size: 12.5)).foregroundStyle(p.muted).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        switch item.badge {
                        case .exact?: Pill(text: "✓ Exact", foreground: p.ok, background: p.okSoft)
                        case .pixels?: Pill(text: "From pixels", foreground: p.warn, background: p.warnSoft)
                        case nil: EmptyView()
                        }
                    }
                    recentSlot(item, p)
                        .frame(maxWidth: .infinity, minHeight: Self.slotHeight, maxHeight: Self.slotHeight, alignment: .topLeading)
                        .padding(.top, 9)
                }
                .contentShape(Rectangle())
                .onTapGesture { if item.canPaste { actions.copyAgain(item.id) } }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(item.canPaste ? "Copies it again" : "")
                HStack(spacing: 8) {
                    Button { actions.paste(item.id) } label: { PluckButtonLabel(title: "Paste", key: "↩") }
                        .buttonStyle(.plain).disabled(!item.canPaste).opacity(item.canPaste ? 1 : 0.42)
                    Button { actions.copyAgain(item.id) } label: { PluckButtonLabel(title: "Copy again", ghost: true) }
                        .buttonStyle(.plain).disabled(!item.canPaste).opacity(item.canPaste ? 1 : 0.42)
                }
                .padding(.top, 12)
            }
        }
    }

    @ViewBuilder private func recentSlot(_ item: RecentCard, _ p: PluckPalette) -> some View {
        switch item.body {
        case .text(let text):
            Text(text)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(p.ink)
                .lineSpacing(2.5)
                .lineLimit(3)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
        case .code(let lines):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(p.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        case .table(let title, let size):
            HStack(spacing: 14) {
                miniGrid(p)
                artCaption(title, size, p)
            }
        case .image(let title, let size):
            HStack(spacing: 14) {
                thumbnail(thumbnails.images[item.id], p)
                artCaption(title, size, p)
            }
        }
    }

    private func artCaption(_ title: String, _ size: String, _ p: PluckPalette) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(p.ink).lineLimit(2).truncationMode(.tail)
            Text(size).font(.system(size: 12.5)).foregroundStyle(p.muted).lineLimit(1)
        }
        .frame(maxHeight: .infinity, alignment: .leading)
    }

    /// History's 3 × 3 table hint, at the slot's height.
    private func miniGrid(_ p: PluckPalette) -> some View {
        VStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { r in
                HStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 3, style: .continuous).fill(r == 0 ? p.soft : p.chip).frame(width: 30, height: 12)
                    }
                }
            }
        }
        .frame(width: 104, height: Self.slotHeight)
        .accessibilityHidden(true)
    }

    /// History's image thumbnail, or its photo placeholder while it loads.
    private func thumbnail(_ image: NSImage?, _ p: PluckPalette) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.chip)
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(width: 104, height: Self.slotHeight)
                    .clipped()
            } else {
                Image(systemName: "photo").font(.system(size: 18)).foregroundStyle(p.faint)
            }
        }
        .frame(width: 104, height: Self.slotHeight)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
    }

    /// ‹ dots › on the left, Show all (the History window) on the right, in the footer's type.
    private func pageControl(_ ids: [UUID], _ p: PluckPalette) -> some View {
        let index = pager.index(in: ids) ?? 0
        return HStack(spacing: 0) {
            HStack(spacing: 8) {
                chevron("‹", label: "Newer copy", enabled: index > 0, p) { turn(-1, ids) }
                HStack(spacing: 6) {
                    ForEach(Array(ids.enumerated()), id: \.element) { i, id in
                        Button { withAnimation(.snappy(duration: 0.25)) { pager.page = id } } label: {
                            Circle().fill(i == index ? p.muted : p.faint.opacity(0.45)).frame(width: 6, height: 6)
                                .padding(2)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Copy \(i + 1) of \(ids.count)")
                    }
                }
                chevron("›", label: "Older copy", enabled: index < ids.count - 1, p) { turn(1, ids) }
            }
            Spacer()
            Button(action: actions.openHistory) {
                HStack(spacing: 4) { Text("Show all"); Text("›").font(.system(size: 15)) }
            }
            .buttonStyle(.plain)
            .font(.system(size: 13))
            .foregroundStyle(p.muted)
        }
        .padding(.horizontal, 4)
    }

    private func chevron(_ glyph: String, label: String, enabled: Bool, _ p: PluckPalette, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(glyph).font(.system(size: 17, weight: .medium)).foregroundStyle(enabled ? p.muted : p.faint.opacity(0.5))
                .frame(width: 14, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private func turn(_ offset: Int, _ ids: [UUID]) {
        withAnimation(.snappy(duration: 0.25)) { _ = pager.move(by: offset, in: ids) }
    }

    private func emptyCard(_ p: PluckPalette) -> some View {
        card(p) {
            HStack(spacing: 14) {
                HenHead(mood: .sleep, width: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Nothing plucked yet").font(.system(size: 17, weight: .heavy)).tracking(-0.6).foregroundStyle(p.ink)
                    Group {
                        if let key = model.keys[.copyText] {
                            Text("Press ") + Text(key).fontWeight(.semibold).foregroundColor(p.ink) + Text(" and drag over any text. Your copies land here too.")
                        } else {
                            Text("Pick a capture below and drag over any text. Your copies land here too.")
                        }
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(p.muted)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func accessCard(_ p: PluckPalette) -> some View {
        card(p, fill: p.warnSoft) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Pluck can’t see your screen").font(.system(size: 13, weight: .semibold)).foregroundStyle(p.warn)
                Text("Screen Recording is off for this copy of Pluck. It takes one step to fix.")
                    .font(.system(size: 14))
                    .foregroundStyle(p.ink)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
                Button(action: actions.fixAccess) { PluckButtonLabel(title: "Fix access", arrow: true) }
                    .buttonStyle(.plain)
                    .padding(.top, 10)
            }
        }
    }

    private func pausedCard(_ p: PluckPalette) -> some View {
        card(p) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("History is paused").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(p.ink)
                    Text("New copies aren’t saved. Old ones are still here.")
                        .font(.system(size: 12.5)).foregroundStyle(p.muted)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(action: actions.togglePause) { PluckButtonLabel(title: "Resume", ghost: true, stretch: false) }
                    .buttonStyle(.plain)
            }
        }
    }

    private func tiles(_ p: PluckPalette) -> some View {
        VStack(spacing: 8) {
            ForEach(0..<2, id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(0..<3, id: \.self) { column in
                        tile(Self.tiles[row * 3 + column], p)
                    }
                }
            }
        }
    }

    private func tile(_ t: (caps: String, title: String, action: ShortcutAction, art: TileArt), _ p: PluckPalette) -> some View {
        Button { actions.capture(t.action) } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(t.caps.uppercased()).font(.system(size: 11, weight: .bold)).tracking(0.55).foregroundStyle(p.faint)
                Text(t.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.ink).lineLimit(1).padding(.top, 3)
                Spacer(minLength: 0)
            }
            .padding(.leading, 11).padding(.trailing, 11).padding(.top, 10).padding(.bottom, 9)
            .frame(maxWidth: .infinity, minHeight: 92, maxHeight: 92, alignment: .topLeading)
            .overlay(alignment: .bottomLeading) {
                KeyCap(text: model.keys[t.action] ?? "Set key", small: true, dimmed: model.keys[t.action] == nil)
                    .padding(.leading, 10).padding(.bottom, 8)
            }
            .overlay(alignment: .bottomTrailing) { TileArtView(art: t.art, size: 42).offset(x: 4, y: 4) }
            .background(p.card)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.caps + ", " + t.title)
    }

    private func historyRow(_ p: PluckPalette) -> some View {
        Button(action: actions.openHistory) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("History").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(p.ink)
                    Text(model.historyCount == 0 ? "No copies yet"
                         : "\(model.historyCount) \(model.historyCount == 1 ? "copy" : "copies") · Today \(model.todayCount)")
                        .font(.system(size: 12.5)).foregroundStyle(p.muted)
                }
                Spacer()
                HStack(spacing: 8) {
                    KeyCap(text: model.keys[.openHistory] ?? "Set key", dimmed: model.keys[.openHistory] == nil)
                    Text("›").font(.system(size: 15)).foregroundStyle(p.muted)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(p.card))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func footer(_ p: PluckPalette) -> some View {
        HStack {
            Button(action: actions.openSettings) {
                HStack(spacing: 5) { Text("Settings"); KeyCap(text: "⌘,") }
            }
            .buttonStyle(.plain)
            Spacer()
            Button(action: actions.togglePause) { Text(model.historyPaused ? "Resume history" : "Pause history") }
                .buttonStyle(.plain)
        }
        .font(.system(size: 13))
        .foregroundStyle(p.muted)
        .padding(.horizontal, 4)
    }
}

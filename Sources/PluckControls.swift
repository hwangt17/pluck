import AppKit
import SwiftUI

// Controls shared by History, Settings and the welcome window, drawn in SwiftUI after
// ~/Pages/pluck/screens.html (.tg toggles, .kc chips, .lst grouped cards, .grp titles, .p-foot
// footnotes, .warnbox). They're drawn rather than AppKit-backed so `--render-screens`
// (ImageRenderer, which can't draw NSView-backed controls) shows them as the windows do.

private struct StillRenderKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// True while `--render-screens` draws a view: scroll views become plain stacks and text
    /// fields become their look-alikes, which ImageRenderer can draw.
    var pluckStill: Bool {
        get { self[StillRenderKey.self] }
        set { self[StillRenderKey.self] = newValue }
    }
}

/// .tg: a 40 × 24 orange switch.
struct PluckToggle: View {
    @Environment(\.colorScheme) private var scheme
    var isOn: Bool
    var action: () -> Void = {}

    var body: some View {
        let p = PluckPalette.of(scheme)
        Button(action: action) {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? p.accent : p.chip).frame(width: 40, height: 24)
                Circle().fill(Color.white).frame(width: 18, height: 18)
                    .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
                    .padding(3)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// A choice shown as a key-cap chip ("30 days ▾") that opens a menu of `options`.
struct ChipMenu<Value: Hashable>: View {
    var options: [(title: String, value: Value)]
    var selected: Value
    var onSelect: (Value) -> Void

    var body: some View {
        let title = options.first { $0.value == selected }?.title ?? "—"
        Button {
            let menu = NSMenu()
            for option in options {
                let item = ClosureMenuItem(title: option.title) { onSelect(option.value) }
                item.state = option.value == selected ? .on : .off
                menu.addItem(item)
            }
            menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        } label: {
            KeyCap(text: title + " ▾")
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

/// An NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}

/// .grp: a grey group title above a card list.
struct GroupTitle: View {
    @Environment(\.colorScheme) private var scheme
    var text: String

    var body: some View {
        Text(text)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(PluckPalette.of(scheme).muted)
            .padding(.horizontal, 4)
            .padding(.top, 18)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// .p-foot: one line of explanation under a card list.
struct Footnote: View {
    @Environment(\.colorScheme) private var scheme
    var text: String

    var body: some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(PluckPalette.of(scheme).muted)
            .lineSpacing(2.5)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// .lst: white rounded card with hairlines between its rows.
struct CardList<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder var content: () -> Content

    var body: some View {
        let p = PluckPalette.of(scheme)
        VStack(spacing: 0) {
            _VariadicView.Tree(DividedLayout(line: p.line)) { content() }
        }
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.card))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct DividedLayout: _VariadicView_MultiViewRoot {
    var line: Color

    func body(children: _VariadicView.Children) -> some View {
        let last = children.last?.id
        ForEach(children) { child in
            child
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
            if child.id != last {
                Rectangle().fill(line).frame(height: 1)
            }
        }
    }
}

/// A row in a card list: title, optional subtitle, and a control on the right.
struct SettingRow<Trailing: View>: View {
    @Environment(\.colorScheme) private var scheme
    var title: String
    var subtitle: String?
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        let p = PluckPalette.of(scheme)
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(p.ink)
                if let subtitle {
                    Text(subtitle).font(.system(size: 12.5)).foregroundStyle(p.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

/// .warnbox: a pale amber box; the first sentence bold amber, then text, then buttons.
struct WarnBox<Buttons: View>: View {
    @Environment(\.colorScheme) private var scheme
    var lead: String
    var text: String
    @ViewBuilder var buttons: () -> Buttons

    var body: some View {
        let p = PluckPalette.of(scheme)
        VStack(alignment: .leading, spacing: 9) {
            (Text(lead).fontWeight(.semibold).foregroundColor(p.warn) + Text(text.isEmpty ? "" : " " + text).foregroundColor(p.ink))
                .font(.system(size: 13))
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) { buttons() }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(p.warnSoft))
    }
}

/// A small action button (.p-btn.sm2), orange or grey.
struct SmallButton: View {
    var title: String
    var ghost = false
    var action: () -> Void

    var body: some View {
        Button(action: action) { PluckButtonLabel(title: title, ghost: ghost, stretch: false) }
            .buttonStyle(.plain)
    }
}

/// The whole hen (Resources/Brand/hen-*.png, 600 × 539).
struct HenCharacter: View {
    var mood: HenMood = .normal
    var width: CGFloat

    var body: some View {
        Group {
            if let image = BrandArt.image(mood.henName) {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else {
                Color.clear
            }
        }
        .frame(width: width, height: width * 539 / 600)
        .accessibilityHidden(true)
    }
}

/// .app: the source app's icon at 16 pt, or a letter badge when the app isn't installed.
struct AppBadge: View {
    var name: String
    var bundleID: String?

    var body: some View {
        if let icon = AppIcons.icon(for: bundleID) {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: 16, height: 16)
        } else {
            Text(String(name.prefix(1)).uppercased())
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Self.color(for: name)))
        }
    }

    static func color(for name: String) -> Color {
        let colors: [UInt32] = [0x2B2B2B, 0x2E9E5B, 0x3B82F6, 0x6E6E73, 0xD4561A, 0x8B5CF6, 0xB76E00]
        let sum = name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return Color(hex: colors[sum % colors.count])
    }
}

/// App icons by bundle id, looked up once each.
enum AppIcons {
    private static var cache: [String: NSImage?] = [:]

    static func icon(for bundleID: String?) -> NSImage? {
        guard let bundleID else { return nil }
        if let hit = cache[bundleID] { return hit }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
        cache[bundleID] = icon
        return icon
    }
}

/// "Clear all N copies?" (#history, Clear history asks first): a card on a dimmed backdrop.
struct ClearConfirmView: View {
    @Environment(\.colorScheme) private var scheme
    var count: Int
    var onClear: () -> Void
    var onCancel: () -> Void

    var body: some View {
        let p = PluckPalette.of(scheme)
        VStack(spacing: 0) {
            HenHead(width: 84)
            Text(count == 1 ? "Clear 1 copy?" : "Clear all \(count) copies?")
                .font(.system(size: 22, weight: .heavy)).tracking(-0.88).foregroundStyle(p.ink)
                .multilineTextAlignment(.center)
                .padding(.top, 6)
            (Text("They’re gone for good. To remove just one, select it and press ") + Text("⌫").fontWeight(.semibold).foregroundColor(p.ink) + Text("."))
                .font(.system(size: 13.5)).foregroundStyle(p.muted)
                .lineSpacing(2.5)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            Button(action: onClear) {
                Text("Clear history").frame(maxWidth: .infinity)
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(p.accent))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 18)
            Button(action: onCancel) {
                Text("Cancel").frame(maxWidth: .infinity)
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(p.ink)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(p.chip))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
        }
        .padding(.horizontal, 22)
        .padding(.top, 24)
        .padding(.bottom, 22)
        .frame(width: 340)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.canvas))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(scheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12), lineWidth: 0.5))
        .compositingGroup()
        .shadow(color: .black.opacity(scheme == .dark ? 0.6 : 0.28), radius: 30, y: 16)
    }
}

/// The overlay that holds a `ClearConfirmView`: dims what's under it; a click outside cancels.
struct ConfirmOverlay<Card: View>: View {
    var onCancel: () -> Void
    @ViewBuilder var card: () -> Card

    var body: some View {
        ZStack {
            Color.black.opacity(0.28).contentShape(Rectangle()).onTapGesture(perform: onCancel)
            card()
        }
    }
}

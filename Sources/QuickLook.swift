import AppKit
import SwiftUI

// Quick Look Last Copy: a shortcut that shows the newest copy in full, near the top of the screen,
// without switching apps. ← → (or the shortcut again) step through the same few copies the menu
// panel's recent card shows; ↩ copies the one showing again; Esc, a click elsewhere or another app
// coming forward closes it.

/// One copy as the peek shows it: all of it that history keeps, not a three-line preview.
struct PeekItem: Identifiable, Equatable {
    enum Body: Equatable {
        /// Wrapped text; code and terminal text keep their lines, in a monospaced font.
        case text(String, monospaced: Bool)
        /// The first rows and columns as cells, and how many rows didn't fit.
        case table(rows: [[String]], more: Int)
        /// The image (loaded separately), its capture kind and its size.
        case image(title: String, size: String)
        case files([String])
    }

    static let maxRows = 40
    static let maxColumns = 8

    let id: UUID
    /// "Just now", "Text · 4 lines · exact".
    var time: String
    var detail: String
    var appName: String?
    var appBundleID: String?
    var badge: LastCard.Badge?
    var canPaste: Bool
    var body: Body

    var isImage: Bool { if case .image = body { return true } else { return false } }

    static func make(_ entry: ClipEntry, now: Date, calendar: Calendar = .current) -> PeekItem {
        let last = LastCard.make(entry: entry, now: now, calendar: calendar)
        let row = HistoryRow.make(entry, now: now, calendar: calendar)
        let body: Body
        switch (entry.kind, row.category) {
        case (.tooBig, _):
            body = .text(last.preview, monospaced: false)
        case (_, .images):
            body = .image(title: row.title, size: entrySummary(entry))
        case (_, .files):
            body = .files(HistoryRow.fileNames(entry.preview))
        case (_, .tables) where entry.capture?.mode == .markdown:
            body = .text(trimmedText(entry.preview), monospaced: true)
        case (_, .tables):
            let all = tableCells(entry.preview)
            body = .table(rows: Array(all.prefix(maxRows)), more: max(0, all.count - maxRows))
        default:
            let text = trimmedText(entry.preview)
            body = .text(text.isEmpty ? "Blank text" : text, monospaced: RecentCard.isCode(entry))
        }
        return PeekItem(id: entry.id, time: relativeTime(entry.date, now: now, calendar: calendar), detail: last.detail,
                        appName: entry.source?.name, appBundleID: entry.source?.bundleID, badge: last.badge,
                        canPaste: last.canPaste, body: body)
    }

    /// Without the blank lines around it (inside, the text is kept as it is).
    static func trimmedText(_ text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        while lines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeFirst() }
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// Tab-separated rows as cells, at most `maxColumns` wide, every row as wide as the widest.
    static func tableCells(_ tsv: String) -> [[String]] {
        var rows: [[String]] = []
        tsv.enumerateLines { line, _ in
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            rows.append(line.split(separator: "\t", omittingEmptySubsequences: false).prefix(maxColumns)
                .map { $0.trimmingCharacters(in: .whitespaces) })
        }
        let width = rows.map(\.count).max() ?? 0
        return rows.map { $0 + Array(repeating: "", count: width - $0.count) }
    }
}

/// The peek's copies: the same entries, in the same order, as the menu panel's recent card.
func peekItems(_ entries: [ClipEntry], now: Date, calendar: Calendar = .current, limit: Int = RecentCard.limit) -> [PeekItem] {
    entries.prefix(max(0, limit)).map { PeekItem.make($0, now: now, calendar: calendar) }
}

/// What the shortcut does while the peek is open: the next older copy, and after the oldest (or
/// with a single copy) it closes.
enum PeekShortcutStep: Equatable {
    case show(UUID)
    case close
}

func peekShortcutStep(showing: UUID?, ids: [UUID]) -> PeekShortcutStep {
    guard let showing, let index = ids.firstIndex(of: showing), index + 1 < ids.count else { return .close }
    return .show(ids[index + 1])
}

// MARK: - View

struct PeekView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.pluckStill) private var still
    var items: [PeekItem]
    @ObservedObject var pager = PanelPager()
    @ObservedObject var images = PanelThumbnails()
    var onCopy: (UUID) -> Void = { _ in }
    var onClose: () -> Void = {}

    static let width: CGFloat = 460
    /// The body's height, the same for every copy, so stepping through them never resizes the window.
    static let bodyHeight: CGFloat = 248

    var body: some View {
        let p = PluckPalette.of(scheme)
        let ids = items.map(\.id)
        let item = pager.current(in: ids).flatMap { id in items.first { $0.id == id } }
        VStack(alignment: .leading, spacing: 0) {
            if let item {
                header(item, p)
                content(item, p)
                    .frame(maxWidth: .infinity, minHeight: Self.bodyHeight, maxHeight: Self.bodyHeight, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(p.card))
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .padding(.top, 12)
                footer(item, ids, p).padding(.top, 12)
            } else {
                empty(p)
            }
        }
        .padding(16)
        .frame(width: Self.width)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(p.canvas))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
            .strokeBorder(scheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.1), lineWidth: 0.5))
    }

    private func header(_ item: PeekItem, _ p: PluckPalette) -> some View {
        HStack(alignment: .center, spacing: 10) {
            HenHead(width: 30)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(item.time)
                    if let app = item.appName {
                        Text("·")
                        AppBadge(name: app, bundleID: item.appBundleID)
                        Text(app)
                    }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(p.eyebrow)
                .lineLimit(1)
                Text(item.detail).font(.system(size: 12.5)).foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            switch item.badge {
            case .exact?: Pill(text: "✓ Exact", foreground: p.ok, background: p.okSoft)
            case .pixels?: Pill(text: "From pixels", foreground: p.warn, background: p.warnSoft)
            case nil: EmptyView()
            }
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder private func content(_ item: PeekItem, _ p: PluckPalette) -> some View {
        switch item.body {
        case .text(let text, let monospaced):
            scrolling(.vertical) {
                Text(text)
                    .font(monospaced ? .system(size: 13, design: .monospaced) : .system(size: 15))
                    .foregroundStyle(p.ink)
                    .lineSpacing(monospaced ? 3 : 3.5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
        case .table(let rows, let more):
            scrolling([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 0) {
                    Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { r, cells in
                            GridRow {
                                ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                                    Text(cell.isEmpty ? " " : cell)
                                        .font(.system(size: 13, weight: r == 0 ? .semibold : .regular))
                                        .foregroundStyle(p.ink)
                                        .lineLimit(1)
                                        .frame(minWidth: 60, maxWidth: 220, alignment: .leading)
                                        .padding(.horizontal, 10).padding(.vertical, 6)
                                        .background(r == 0 ? p.soft : Color.clear)
                                }
                            }
                            if r > 0 && r < rows.count - 1 { Divider().overlay(p.line).gridCellUnsizedAxes(.horizontal) }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    if more > 0 {
                        Text("+ \(more) more \(more == 1 ? "row" : "rows")").font(.system(size: 12.5)).foregroundStyle(p.muted)
                            .padding(.top, 8).padding(.leading, 10)
                    }
                }
                .padding(12)
            }
        case .image(let title, let size):
            ZStack(alignment: .bottomLeading) {
                p.chip.opacity(0.5)
                if let image = images.images[item.id] {
                    Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Image(systemName: "photo").font(.system(size: 28)).foregroundStyle(p.faint)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text("\(title) · \(size)")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(p.ink)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Capsule().fill(p.card.opacity(0.92)))
                    .padding(10)
            }
        case .files(let names):
            scrolling(.vertical) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(names.enumerated()), id: \.offset) { _, name in
                        HStack(spacing: 8) {
                            Image(systemName: "doc").font(.system(size: 13)).foregroundStyle(p.muted)
                            Text(name).font(.system(size: 15, weight: .semibold)).foregroundStyle(p.ink).lineLimit(1).truncationMode(.middle)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        }
    }

    /// A scroll view, or (in renders, which draw scroll views blank) the content from its top.
    @ViewBuilder private func scrolling<Content: View>(_ axes: Axis.Set, @ViewBuilder _ content: () -> Content) -> some View {
        if still {
            content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
        } else {
            ScrollView(axes) { content() }
        }
    }

    private func footer(_ item: PeekItem, _ ids: [UUID], _ p: PluckPalette) -> some View {
        let index = pager.index(in: ids) ?? 0
        return HStack(spacing: 8) {
            if ids.count > 1 {
                HStack(spacing: 6) {
                    ForEach(Array(ids.enumerated()), id: \.element) { i, id in
                        Button { pager.page = id } label: {
                            Circle().fill(i == index ? p.muted : p.faint.opacity(0.45)).frame(width: 6, height: 6)
                                .padding(2).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Copy \(i + 1) of \(ids.count)")
                    }
                }
                HStack(spacing: 4) { KeyCap(text: "←", small: true); KeyCap(text: "→", small: true) }
                    .padding(.leading, 4)
            }
            Spacer()
            Button(action: onClose) { HStack(spacing: 5) { Text("Close"); KeyCap(text: "esc", small: true) } }
                .buttonStyle(.plain)
                .font(.system(size: 13)).foregroundStyle(p.muted)
                .padding(.trailing, 6)
            Button { onCopy(item.id) } label: { PluckButtonLabel(title: "Copy again", key: "↩", stretch: false) }
                .buttonStyle(.plain)
                .disabled(!item.canPaste).opacity(item.canPaste ? 1 : 0.42)
        }
        .padding(.leading, 4)
    }

    private func empty(_ p: PluckPalette) -> some View {
        HStack(spacing: 14) {
            HenHead(mood: .sleep, width: 46)
            VStack(alignment: .leading, spacing: 4) {
                Text("Nothing copied yet").font(.system(size: 17, weight: .heavy)).tracking(-0.6).foregroundStyle(p.ink)
                Text("Your copies show up here.").font(.system(size: 13)).foregroundStyle(p.muted)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(p.card))
    }
}

// MARK: - Window

/// The peek's window: the menu panel's kind (borderless, takes keys without activating Pluck, so
/// the app in front stays in front), near the top of the screen under the pointer.
final class QuickLookController: NSObject, NSWindowDelegate {
    /// ↩ or Copy again: the copy showing.
    var onCopy: (UUID) -> Void = { _ in }
    let pager = PanelPager()
    /// Fit-size images, scaled off the main thread and kept for the next peek.
    let images = PanelThumbnails(maxPixels: 1200)
    private let panel = MenuPanelWindow()
    private let hosting = NSHostingView(rootView: AnyView(EmptyView()))
    private var items: [PeekItem] = []
    private var outsideClicks: Any?

    override init() {
        super.init()
        hosting.sizingOptions = []  // the window sets its own size (see measuredSize)
        panel.contentView = hosting
        panel.delegate = self
        panel.onKey = { [weak self] key in
            guard let self else { return false }
            let ids = self.items.map(\.id)
            switch key {
            case .escape: self.close(); return true
            case .returnKey: self.copyShowing(); return true
            case .left, .right:
                self.pager.move(by: key == .left ? -1 : 1, in: ids)
                return true
            case .settings: return false
            }
        }
    }

    var isVisible: Bool { panel.isVisible }

    /// The shortcut: opens on the newest copy; while open, the next older one, closing after the oldest.
    func shortcutPressed(items: [PeekItem]) {
        if panel.isVisible {
            switch peekShortcutStep(showing: pager.current(in: self.items.map(\.id)), ids: self.items.map(\.id)) {
            case .show(let id): pager.page = id
            case .close: close()
            }
            return
        }
        self.items = items
        pager.reset(items.map(\.id))
        let view = PeekView(items: items, pager: pager, images: images,
                            onCopy: { [weak self] id in self?.copy(id) }, onClose: { [weak self] in self?.close() })
        hosting.rootView = AnyView(view)
        let size = measuredSize(view)
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let y = visible.maxY - min(120, visible.height * 0.12) - size.height
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: max(visible.minY, y), width: size.width, height: size.height), display: true)
        panel.makeKeyAndOrderFront(nil)
        panel.invalidateShadow()
        if outsideClicks == nil {
            outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.close()
            }
        }
    }

    func close() {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    private func copyShowing() {
        guard let id = pager.current(in: items.map(\.id)) else { NSSound.beep(); return }
        copy(id)
    }

    private func copy(_ id: UUID) {
        guard items.first(where: { $0.id == id })?.canPaste == true else { NSSound.beep(); return }
        close()
        onCopy(id)
    }
}

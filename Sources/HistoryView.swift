import AppKit
import SwiftUI

// The History window's content, after ~/Pages/pluck/screens.html #history: a big title, a search
// field, filter chips, Today / Yesterday / Earlier and one white card per copy, with a key-hint bar
// at the bottom. The window controller fills the model; `--render-screens` fills it with samples.

final class HistoryViewModel: ObservableObject {
    @Published var listing = HistoryListing(groups: [])
    @Published var selectedID: UUID?
    @Published var filter: HistoryFilter = .all
    /// The search text (mirrors the field).
    @Published var query = ""
    @Published var totalCount = 0
    @Published var paused = false
    /// "Paste into Notes": the app ↩ pastes into.
    @Published var pasteTarget: String?
    @Published var confirmingClear = false
    /// Thumbnails by entry, filled in as they're made.
    @Published var thumbnails: [UUID: NSImage] = [:]
    /// The Copy Text shortcut, for the empty state ("Press ⌥C…").
    @Published var copyKey: String?

    // Actions (set by the window controller).
    var onQueryChange: (String) -> Void = { _ in }
    var onFilterChange: (HistoryFilter) -> Void = { _ in }
    var onSelect: (UUID) -> Void = { _ in }
    var onActivate: (UUID) -> Void = { _ in }
    var onResume: () -> Void = {}
    var onClear: () -> Void = {}
    var onCancelClear: () -> Void = {}
    /// A row came on screen: load its thumbnail or check its files.
    var onRowAppear: (UUID) -> Void = { _ in }
    /// The live search field, so ⌘F and typing can focus it.
    weak var searchField: NSTextField?

    var selectedRow: HistoryRow? {
        guard let selectedID else { return nil }
        for group in listing.groups { if let row = group.rows.first(where: { $0.id == selectedID }) { return row } }
        return nil
    }
}

struct HistoryView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.pluckStill) private var still
    @ObservedObject var model: HistoryViewModel

    var body: some View {
        let p = PluckPalette.of(scheme)
        ZStack {
            VStack(spacing: 0) {
                if model.totalCount == 0 {
                    emptyState(p)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        header(p)
                        if model.paused { pausedBanner(p).padding(.top, 14) }
                        chips(p).padding(.top, 14)
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 54)
                    list(p)
                    keyBar(p)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(p.canvas)
            if model.confirmingClear {
                ConfirmOverlay(onCancel: model.onCancelClear) {
                    ClearConfirmView(count: model.totalCount, onClear: model.onClear, onCancel: model.onCancelClear)
                }
            }
        }
    }

    // MARK: Header

    private func header(_ p: PluckPalette) -> some View {
        HStack(alignment: .bottom) {
            Text("History").font(.system(size: 34, weight: .heavy)).tracking(-1.36).foregroundStyle(p.ink)
            Spacer(minLength: 16)
            searchBox(p)
        }
    }

    private func searchBox(_ p: PluckPalette) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .semibold)).foregroundStyle(p.faint)
            Group {
                if still {
                    Text(model.query.isEmpty ? placeholder : model.query)
                        .foregroundStyle(model.query.isEmpty ? p.faint : p.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    SearchField(model: model, placeholder: placeholder, ink: NSColor(p.ink), faint: NSColor(p.faint))
                }
            }
            .font(.system(size: 13.5))
            KeyCap(text: "⌘F")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(width: 250)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.card))
    }

    private var placeholder: String { "Search \(model.totalCount) \(model.totalCount == 1 ? "copy" : "copies")" }

    private func chips(_ p: PluckPalette) -> some View {
        HStack(spacing: 6) {
            ForEach(HistoryFilter.allCases, id: \.self) { filter in
                let on = model.filter == filter
                Button { model.onFilterChange(filter) } label: {
                    Text(filter.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(on ? p.canvas : p.muted)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(on ? p.ink : p.card))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }

    private func pausedBanner(_ p: PluckPalette) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("History is paused").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(p.ink)
                Text("New copies aren’t saved. Old ones are still here.").font(.system(size: 12.5)).foregroundStyle(p.muted)
            }
            Spacer(minLength: 0)
            SmallButton(title: "Resume", ghost: true, action: model.onResume)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.warnSoft))
    }

    // MARK: List

    @ViewBuilder private func list(_ p: PluckPalette) -> some View {
        if model.listing.isEmpty {
            VStack(spacing: 6) {
                Text("No matches").font(.system(size: 17, weight: .heavy)).foregroundStyle(p.ink)
                Text(model.query.isEmpty ? "Nothing in \(model.filter.title.lowercased()) yet." : "Nothing in history has “\(model.query)”.")
                    .font(.system(size: 13)).foregroundStyle(p.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if still {
            // The renders: as much of the list as fits, cut at the bottom like a scrolled list.
            rows(p).padding(.horizontal, 22).padding(.bottom, 14)
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    rows(p).padding(.horizontal, 22).padding(.bottom, 14)
                }
                .onChange(of: model.selectedID) { _, id in
                    guard let id else { return }
                    proxy.scrollTo(id)
                }
            }
        }
    }

    private func rows(_ p: PluckPalette) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(model.listing.groups, id: \.section) { group in
                Text(group.section.rawValue.uppercased())
                    .font(.system(size: 11, weight: .bold)).tracking(0.55).foregroundStyle(p.faint)
                    .padding(.horizontal, 4).padding(.top, 16).padding(.bottom, 2)
                ForEach(group.rows) { row in
                    HistoryCard(row: row, selected: row.id == model.selectedID, thumbnail: model.thumbnails[row.id])
                        .id(row.id)
                        // Selects on the first click at once; a double click also pastes.
                        .onTapGesture { model.onSelect(row.id) }
                        .simultaneousGesture(TapGesture(count: 2).onEnded { model.onActivate(row.id) })
                        .onAppear { model.onRowAppear(row.id) }
                }
            }
        }
        // Room for the selection ring.
        .padding(.horizontal, 2)
    }

    // MARK: Key hints

    private func keyBar(_ p: PluckPalette) -> some View {
        let tableSelected = model.selectedRow?.isTable == true
        return HStack(spacing: 16) {
            hint("↩", model.pasteTarget.map { "Paste into " + $0 } ?? "Paste")
            hint("⌘↩", "Copy")
            // A fixed terminal copy is never a table: its spot shows how to paste the copy as it was.
            if model.selectedRow?.formatFixed == true {
                hint("⌥↩", "Original")
            } else {
                hint("⌘M", "Markdown").opacity(tableSelected ? 1 : 0.45)
            }
            hint("⌫", "Delete")
            hint("esc", model.query.isEmpty ? "Close" : "Clear search")
        }
        .font(.system(size: 12.5))
        .foregroundStyle(p.muted)
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(p.canvas)
        .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1) }
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 6) { KeyCap(text: key); Text(label).lineLimit(1) }
    }

    // MARK: Empty

    private func emptyState(_ p: PluckPalette) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("History").font(.system(size: 28, weight: .heavy)).tracking(-1.12).foregroundStyle(p.ink)
                Spacer()
            }
            if model.paused { pausedBanner(p).padding(.top, 14) }
            Spacer(minLength: 12)
            HenCharacter(mood: .sleep, width: 170)
            Text("Nothing plucked yet").font(.system(size: 21, weight: .heavy)).tracking(-0.84).foregroundStyle(p.ink)
                .padding(.top, 6)
            Group {
                if let key = model.copyKey {
                    Text("Press ") + Text(key).fontWeight(.semibold).foregroundColor(p.ink) + Text(" and drag over any text.\nEverything you copy lands here too.")
                } else {
                    Text("Pick Copy Text from the menu bar hen and drag over any text.\nEverything you copy lands here too.")
                }
            }
            .font(.system(size: 13.5))
            .foregroundStyle(p.muted)
            .lineSpacing(3)
            .multilineTextAlignment(.center)
            .padding(.top, 6)
            Spacer(minLength: 12)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
        .padding(.top, 54)
        .padding(.bottom, 26)
    }
}

/// .hc: one history card.
struct HistoryCard: View {
    @Environment(\.colorScheme) private var scheme
    var row: HistoryRow
    var selected: Bool
    var thumbnail: NSImage?

    var body: some View {
        let p = PluckPalette.of(scheme)
        HStack(spacing: 14) {
            switch row.leading {
            case .table: miniGrid(p)
            case .image: thumb(p)
            case .none: EmptyView()
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(row.title)
                    .font(row.monospaced ? .system(size: 15.5, weight: .bold, design: .monospaced) : .system(size: 17, weight: .bold))
                    .tracking(row.monospaced ? 0 : -0.17)
                    .foregroundStyle(p.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                meta(p).padding(.top, 5)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if selected && row.canPaste {
                KeyCap(text: "↩ Paste")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(p.card))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 21.25, style: .continuous).strokeBorder(p.accent, lineWidth: 2.5).padding(-2.5)
            }
        }
        .opacity(row.faded ? 0.5 : 1)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func meta(_ p: PluckPalette) -> some View {
        HStack(spacing: 10) {
            if let app = row.appName {
                HStack(spacing: 4) {
                    AppBadge(name: app, bundleID: row.appBundleID)
                    Text(app).lineLimit(1)
                }
            }
            Text(row.time).lineLimit(1)
            Text(row.kind).lineLimit(1)
            switch row.badge {
            case .exact?: Pill(text: "✓ Exact", foreground: p.ok, background: p.okSoft)
            case .pixels?: Pill(text: "From pixels", foreground: p.warn, background: p.warnSoft)
            case nil: EmptyView()
            }
            if row.formatFixed { Pill(text: "Format fixed", foreground: p.eyebrow, background: p.soft) }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(p.muted)
    }

    private func miniGrid(_ p: PluckPalette) -> some View {
        VStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { r in
                HStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 3, style: .continuous).fill(r == 0 ? p.soft : p.chip).frame(width: 38, height: 12)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func thumb(_ p: PluckPalette) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.chip)
            if let thumbnail {
                Image(nsImage: thumbnail).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(width: 104, height: 64)
                    .clipped()
            } else {
                Image(systemName: "photo").font(.system(size: 18)).foregroundStyle(p.faint)
            }
        }
        .frame(width: 104, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// The search field: a borderless AppKit text field (so the IME's marked text, ⌘A/⌘V and the
/// window's key routing work as before), styled to sit in the white rounded box.
struct SearchField: NSViewRepresentable {
    @ObservedObject var model: HistoryViewModel
    var placeholder: String
    var ink: NSColor
    var faint: NSColor

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13.5)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Search history")
        model.searchField = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.model = model
        model.searchField = field
        if field.stringValue != model.query, field.currentEditor() == nil || model.query.isEmpty { field.stringValue = model.query }
        field.textColor = ink
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.foregroundColor: faint, .font: NSFont.systemFont(ofSize: 13.5)])
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var model: HistoryViewModel
        init(model: HistoryViewModel) { self.model = model }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            model.onQueryChange(field.stringValue)
        }
    }
}

import AppKit
import SwiftUI

// The menu panel's recent copies: the newest few history entries as pages of one card, newest
// first. Pure values here (testable, and shared by the live panel and `--render-screens`), plus the
// two small observables the panel keeps between redraws: which page is showing, and thumbnails.

/// One page of the panel's recent-copies card.
struct RecentCard: Identifiable, Equatable {
    /// What sits in the preview slot.
    enum Body: Equatable {
        /// Prose, as one paragraph (the panel's old preview).
        case text(String)
        /// Code or terminal text: up to three lines as they were, in a monospaced font.
        case code([String])
        /// The decorative grid, the first row's cells as the title, and the size.
        case table(title: String, size: String)
        /// The image's thumbnail (loaded separately), its capture kind and its size.
        case image(title: String, size: String)
    }

    /// How many entries the panel shows.
    static let limit = 5

    let id: UUID
    /// "Just now · Safari", "Text · 4 lines · exact", the Exact / From pixels badge, and whether it can be pasted.
    var eyebrow: String
    var detail: String
    var badge: LastCard.Badge?
    var canPaste: Bool
    var body: Body

    var isImage: Bool { if case .image = body { return true } else { return false } }

    static func make(_ entry: ClipEntry, now: Date, calendar: Calendar = .current) -> RecentCard {
        let last = LastCard.make(entry: entry, now: now, calendar: calendar)
        let row = HistoryRow.make(entry, now: now, calendar: calendar)
        let body: Body
        switch (entry.kind, row.category) {
        case (.tooBig, _):
            body = .text(last.preview)
        case (_, .images):
            body = .image(title: row.title, size: entrySummary(entry))
        case (_, .tables):
            body = .table(title: row.title, size: entrySummary(entry))
        case (_, .files):
            body = .text(row.title)
        default:
            let lines = isCode(entry) ? codeLines(entry.preview) : []
            body = lines.isEmpty ? .text(last.preview.isEmpty ? "Blank text" : last.preview) : .code(lines)
        }
        return RecentCard(id: entry.id, eyebrow: last.eyebrow, detail: last.detail, badge: last.badge, canPaste: last.canPaste, body: body)
    }

    /// Code or terminal text: a monospaced capture, a terminal capture, or a copy whose terminal format Pluck fixed.
    static func isCode(_ entry: ClipEntry) -> Bool {
        entry.capture?.monospaced == true || entry.capture?.mode == .terminal || entry.formatFix != nil
    }

    /// The first `count` lines from the first one with text, tabs as four spaces, without the indent
    /// they share or trailing spaces (the panel truncates each line itself).
    static func codeLines(_ text: String, count: Int = 3) -> [String] {
        var lines: [String] = []
        text.enumerateLines { line, stop in
            let line = line.replacingOccurrences(of: "\t", with: "    ")
            let trimmed = String(line.reversed().drop(while: { $0 == " " }).reversed())
            if lines.isEmpty && trimmed.isEmpty { return }
            lines.append(String(trimmed.prefix(300)))
            if lines.count == count { stop = true }
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        let indent = lines.filter { !$0.isEmpty }.map { $0.prefix(while: { $0 == " " }).count }.min() ?? 0
        return lines.map { $0.isEmpty ? $0 : String($0.dropFirst(indent)) }
    }
}

/// The panel's pages: the first `limit` entries in history order (newest first; a copy used again
/// moves to the top), none when history is empty.
func recentCards(_ entries: [ClipEntry], now: Date, calendar: Calendar = .current, limit: Int = RecentCard.limit) -> [RecentCard] {
    entries.prefix(max(0, limit)).map { RecentCard.make($0, now: now, calendar: calendar) }
}

/// Which page the panel shows. Lives as long as the panel controller; the panel opens on the newest
/// copy, and a redraw (Pause, for example) keeps the page while its entry is still listed.
final class PanelPager: ObservableObject {
    @Published var page: UUID?
    /// Changes when the pages start over (the panel opening, or the card coming back after Pause):
    /// the carousel's scroll view is rebuilt then, so it can't keep showing an old position while
    /// `page` says the newest (a new scroll view starts at the first page).
    @Published private(set) var generation = 0

    init(page: UUID? = nil) { self.page = page }

    /// The page showing: `page` while it's listed, the first one otherwise.
    func current(in ids: [UUID]) -> UUID? {
        if let page, ids.contains(page) { return page }
        return ids.first
    }

    func index(in ids: [UUID]) -> Int? { current(in: ids).flatMap(ids.firstIndex(of:)) }

    /// Back to the newest copy, with a fresh scroll view (the panel opening).
    func reset(_ ids: [UUID]) {
        page = ids.first
        generation += 1
    }

    /// A redraw of an open panel: the card coming back (it was hidden while paused) starts over;
    /// otherwise the page stays.
    func redraw(_ ids: [UUID], shownBefore old: [UUID]) {
        if old.isEmpty && !ids.isEmpty { reset(ids) } else { keep(ids) }
    }

    /// The same page if it's still listed, the newest one otherwise.
    func keep(_ ids: [UUID]) {
        let current = current(in: ids)
        if page != current { page = current }
    }

    /// One page left (-1) or right (+1), stopping at the ends. False when it didn't move.
    @discardableResult
    func move(by offset: Int, in ids: [UUID]) -> Bool {
        let from = current(in: ids)
        let to = movedSelection(from, by: offset, in: ids)
        guard to != from else { return false }
        page = to
        return true
    }
}

/// Thumbnails for the image pages: read and scaled off the main thread when the panel opens, then
/// kept (the panel shows the same few entries most times it opens).
final class PanelThumbnails: ObservableObject {
    @Published private(set) var images: [UUID: NSImage] = [:]
    private let cache = NSCache<NSUUID, NSImage>()
    private var loading = Set<UUID>()
    private let maxPixels: Int

    /// `maxPixels`: the long side, in pixels (the panel's 104 × 64 pt thumbnails need 256; Quick
    /// Look's fit-size view more).
    init(maxPixels: Int = 256) {
        self.maxPixels = maxPixels
        cache.countLimit = 24
    }

    /// Thumbnails for the image entries among `entries`. `load` hands over an entry's stored data on
    /// the main queue (ClipStore.loadItems reads it on a background queue).
    func prepare(_ entries: [ClipEntry], load: (ClipEntry, @escaping ([[String: Data]]?) -> Void) -> Void) {
        var shown: [UUID: NSImage] = [:]
        let maxPixels = self.maxPixels
        for entry in entries where entry.kind == .image {
            let id = entry.id
            if let cached = cache.object(forKey: id as NSUUID) { shown[id] = cached; continue }
            guard loading.insert(id).inserted else { continue }
            load(entry) { [weak self] items in
                let data = items?.first.flatMap { $0[NSPasteboard.PasteboardType.png.rawValue] ?? $0[NSPasteboard.PasteboardType.tiff.rawValue] }
                DispatchQueue.global(qos: .utility).async {
                    let image = data.flatMap { makeThumbnail($0, maxPixels: maxPixels) }?.image
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.loading.remove(id)
                        guard let image else { return }
                        self.cache.setObject(image, forKey: id as NSUUID)
                        self.images[id] = image
                    }
                }
            }
        }
        if shown != images { images = shown }
    }

    /// For renders and tests: a thumbnail without loading anything.
    func set(_ image: NSImage, for id: UUID) {
        cache.setObject(image, forKey: id as NSUUID)
        images[id] = image
    }
}

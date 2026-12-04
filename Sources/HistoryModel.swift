import AppKit

// What the History window lists: filter chips, Today / Yesterday / Earlier sections and one row
// model per entry. Pure values and functions (no windows, no store), so they can be tested and the
// window, the live list and `--render-screens` all draw the same rows.

enum HistoryFilter: String, CaseIterable {
    case all, text, tables, images, files, links

    var title: String {
        switch self {
        case .all: return "All"
        case .text: return "Text"
        case .tables: return "Tables"
        case .images: return "Images"
        case .files: return "Files"
        case .links: return "Links"
        }
    }

    /// The chip an entry belongs to (never `.all`).
    static func category(of entry: ClipEntry) -> HistoryFilter {
        switch entry.kind {
        case .image: return .images
        case .files: return .files
        case .tooBig:
            let types = Set(entry.types.first ?? [])
            if types.contains(NSPasteboard.PasteboardType.fileURL.rawValue) { return .files }
            if types.contains(NSPasteboard.PasteboardType.png.rawValue) || types.contains(NSPasteboard.PasteboardType.tiff.rawValue) { return .images }
            return .text
        case .text:
            if entry.isTable || entry.capture?.mode == .table || entry.capture?.mode == .markdown { return .tables }
            if isLink(entry) { return .links }
            return .text
        }
    }

    func includes(_ entry: ClipEntry) -> Bool {
        self == .all || Self.category(of: entry) == self
    }

    /// A copied link: a URL type, or a single http(s) address and nothing else.
    static func isLink(_ entry: ClipEntry) -> Bool {
        if entry.types.count == 1, entry.types[0].contains(NSPasteboard.PasteboardType.URL.rawValue) { return true }
        let text = entry.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count < 2048, !text.contains(where: { $0.isWhitespace }) else { return false }
        let lower = text.lowercased()
        return (lower.hasPrefix("https://") || lower.hasPrefix("http://")) && URL(string: text)?.host != nil
    }
}

enum HistorySection: String, CaseIterable {
    case today = "Today", yesterday = "Yesterday", earlier = "Earlier"

    static func of(_ date: Date, now: Date, calendar: Calendar = .current) -> HistorySection {
        // A date in the future (a clock set back) counts as today.
        if date >= now || calendar.isDate(date, inSameDayAs: now) { return .today }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return .yesterday
        }
        return .earlier
    }
}

/// Entries grouped by section, keeping each entry's order (history is newest first).
func historySections<T>(_ items: [T], date: (T) -> Date, now: Date, calendar: Calendar = .current) -> [(section: HistorySection, items: [T])] {
    var groups: [HistorySection: [T]] = [:]
    for item in items { groups[HistorySection.of(date(item), now: now, calendar: calendar), default: []].append(item) }
    return HistorySection.allCases.compactMap { section in groups[section].map { (section, $0) } }
}

/// One history card.
struct HistoryRow: Identifiable, Equatable {
    enum Leading: Equatable {
        case none
        /// The decorative 3 × 3 grid.
        case table
        /// A thumbnail of the image (the window fills it in when it's ready).
        case image
    }

    let id: UUID
    /// The bold first line.
    var title: String
    var monospaced: Bool
    var appName: String?
    var appBundleID: String?
    var time: String
    /// "Text · 1 line", "Table · 5 × 3", "Image · 1280 × 720", "File · moved or deleted"…
    var kind: String
    var badge: LastCard.Badge?
    /// A terminal copy whose format Pluck fixed: ⌥↩ pastes the original.
    var formatFixed = false
    var category: HistoryFilter
    var leading: Leading
    /// A file copy whose files are all gone: shown faded.
    var faded: Bool
    var canPaste: Bool
    /// ⌘M can copy it as a Markdown table.
    var isTable: Bool

    /// `missingFiles`: the window found that this file entry's files no longer exist.
    /// `imageSize`: pixel size read from the image, for images Pluck didn't capture.
    static func make(_ entry: ClipEntry, now: Date, calendar: Calendar = .current, missingFiles: Bool = false,
                     imageSize: CGSize? = nil) -> HistoryRow {
        let category = HistoryFilter.category(of: entry)
        var title: String
        var kind: String
        var leading = Leading.none
        switch (entry.kind, category) {
        case (.tooBig, _):
            title = entry.preview
            kind = "Too big to keep"
        case (_, .images):
            switch entry.capture?.mode {
            case .window?: title = "Window capture"
            case .screen?: title = "Screen capture"
            case .image?: title = "Area capture"
            default: title = "Image"
            }
            let width = entry.capture?.width ?? imageSize.map { Int($0.width) }
            let height = entry.capture?.height ?? imageSize.map { Int($0.height) }
            if let width, let height {
                kind = "Image · \(width) × \(height)"
            } else {
                kind = "Image · " + ByteCountFormatter.string(fromByteCount: Int64(entry.byteCount), countStyle: .file)
            }
            leading = .image
        case (_, .files):
            let names = fileNames(entry.preview)
            title = names.count > 1 ? names[0] + " + \(names.count - 1) more" : names.first ?? "File"
            let noun = names.count > 1 ? "\(names.count) files" : "File"
            kind = missingFiles ? noun + " · moved or deleted" : noun
        case (_, .tables):
            let tsv = entry.preview
            title = firstLine(tsv).split(separator: "\t", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " · ")
            if entry.capture?.mode == .markdown {
                // Markdown text: "| Region | Q3 |" reads better without the pipes.
                title = firstLine(tsv).split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }.joined(separator: " · ")
            }
            if title.isEmpty { title = "Table" }
            kind = "Table · " + entrySummary(entry)
            leading = .table
        case (_, .links):
            title = entry.preview.trimmingCharacters(in: .whitespacesAndNewlines)
            kind = "Link"
        default:
            title = firstLine(entry.preview)
            if title.isEmpty { title = "Blank text" }
            kind = "Text · " + entrySummary(entry)
        }
        return HistoryRow(id: entry.id, title: String(title.prefix(200)), monospaced: entry.capture?.monospaced ?? false,
                          appName: entry.source?.name, appBundleID: entry.source?.bundleID,
                          time: relativeTime(entry.date, now: now, calendar: calendar), kind: kind,
                          badge: entry.capture?.exact.map { $0 ? .exact : .pixels }, formatFixed: entry.formatFix != nil,
                          category: category, leading: leading,
                          faded: missingFiles, canPaste: entry.kind != .tooBig,
                          isTable: entry.isTable || entry.capture?.mode == .markdown)
    }

    /// The first line with text in it, trimmed (code keeps nothing of its indent here: it's a title).
    static func firstLine(_ text: String) -> String {
        var found = ""
        text.enumerateLines { line, stop in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { found = trimmed; stop = true }
        }
        return found
    }

    /// File names, not raw paths or file:// URLs.
    static func fileNames(_ preview: String) -> [String] {
        preview.components(separatedBy: .newlines).compactMap { line -> String? in
            let line = line.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            if line.hasPrefix("file://"), let url = URL(string: line) { return url.lastPathComponent }
            if line.hasPrefix("/") { return (line as NSString).lastPathComponent }
            return line
        }
    }
}

/// The file URLs in an entry's stored data (for the "moved or deleted" check).
func fileURLs(in items: [[String: Data]]) -> [URL] {
    items.compactMap { $0[NSPasteboard.PasteboardType.fileURL.rawValue] }
        .compactMap { String(data: $0, encoding: .utf8) }
        .compactMap { URL(string: $0) }
        .filter(\.isFileURL)
}

/// True when every file is gone (a copy of several files fades only when none is left).
func allFilesMissing(_ urls: [URL], exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> Bool {
    !urls.isEmpty && !urls.contains(where: exists)
}

/// The list the History window shows for a search and a chip: rows grouped by day.
struct HistoryListing: Equatable {
    struct Group: Equatable {
        var section: HistorySection
        var rows: [HistoryRow]
    }
    var groups: [Group]

    /// Rows top to bottom, for ↑ and ↓.
    var ids: [UUID] { groups.flatMap { $0.rows.map(\.id) } }
    var isEmpty: Bool { groups.isEmpty }

    /// `entries` is already searched (ClipStore.search, over cached previews). `row` builds or
    /// reuses a row for an entry.
    static func make(_ entries: [ClipEntry], filter: HistoryFilter, now: Date, calendar: Calendar = .current,
                     row: (ClipEntry) -> HistoryRow) -> HistoryListing {
        let kept = entries.filter(filter.includes)
        let groups = historySections(kept, date: \.date, now: now, calendar: calendar)
        return HistoryListing(groups: groups.map { Group(section: $0.section, rows: $0.items.map(row)) })
    }
}

/// The row after `id` moves by `offset` in `ids` (clamped); the first row when `id` isn't listed.
func movedSelection(_ id: UUID?, by offset: Int, in ids: [UUID]) -> UUID? {
    guard !ids.isEmpty else { return nil }
    guard let id, let index = ids.firstIndex(of: id) else { return ids[0] }
    return ids[min(ids.count - 1, max(0, index + offset))]
}

/// After deleting the row at `index`, the row that takes its place (or the new last one).
func selectionAfterDelete(at index: Int, in ids: [UUID]) -> UUID? {
    guard !ids.isEmpty else { return nil }
    return ids[min(max(0, index), ids.count - 1)]
}

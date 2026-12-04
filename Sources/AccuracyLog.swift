import AppKit

// The accuracy log (Settings → General, off unless turned on): each ⌥C keeps its capture, what
// OCR read, the app's own text when Pluck could read it, which one was copied, the app, timing
// and size, in ~/Library/Application Support/Pluck/AccuracyLog/<date>/. Pruned by age and size,
// oldest first. `Pluck --accuracy-report [folder]` sums it up per app: where the app's text
// exists, how much of it the pixels' reading got right. Nothing here leaves the Mac.

/// How one ⌥C read its text. Filled while reading, written to the log after the copy.
struct ReadTrace {
    var ocrText = ""
    /// The app's own text, when it was read from inside the selection (used or not).
    var appText: String?
    /// "text element" (one native text view) or "web" (a web area, row by row).
    var appSource: String?
    var verdict: RegionVerdict?
    /// "app", "pixels", "table" or "app table" (the app's own cells).
    var used = "pixels"
    var ocrSeconds = 0.0
    var appSeconds = 0.0
}

/// One logged capture (the JSON file beside its PNG).
struct AccuracyRecord: Codable, Equatable {
    var date: Date
    var bundleID: String?
    var ocrText: String
    var appText: String?
    var appSource: String?
    var verdict: String?
    var used: String
    var ocrSeconds: Double
    var appSeconds: Double
    var totalSeconds: Double
    var pixelWidth: Int
    var pixelHeight: Int
    /// The selection in screen points: x, y, width, height.
    var selection: [Double]?
    /// The capture's file name in the same folder.
    var image: String?
    /// Every app with a window in the selection (for removing them if they're later ignored).
    var apps: [String]?

    init(date: Date, bundleID: String?, trace: ReadTrace, totalSeconds: Double, pixelWidth: Int, pixelHeight: Int,
         selection: CGRect?) {
        self.date = date
        self.bundleID = bundleID
        ocrText = trace.ocrText
        appText = trace.appText
        appSource = trace.appSource
        verdict = trace.verdict?.rawValue
        used = trace.used
        ocrSeconds = trace.ocrSeconds
        appSeconds = trace.appSeconds
        self.totalSeconds = totalSeconds
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.selection = selection.map { [$0.minX, $0.minY, $0.width, $0.height].map(Double.init) }
    }
}

final class AccuracyLog {
    static let folderName = "AccuracyLog"
    /// Every write, prune and delete runs here, one at a time.
    static let queue = DispatchQueue(label: "local.pluck.accuracy-log", qos: .utility)
    /// ~/Library/Application Support/Pluck/AccuracyLog
    static var defaultRoot: URL { AppFolders.history.appendingPathComponent(folderName, isDirectory: true) }

    let root: URL
    private let now: () -> Date
    private let calendar: Calendar

    init(root: URL = AccuracyLog.defaultRoot, now: @escaping () -> Date = Date.init, calendar: Calendar = .current) {
        self.root = root
        self.now = now
        self.calendar = calendar
    }

    private func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        return formatter
    }

    /// The folder, made private to this user, created if needed.
    @discardableResult
    func ensureRoot() throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return root
    }

    /// Writes one capture (PNG and JSON, same name) into today's folder, then prunes.
    @discardableResult
    func record(_ record: AccuracyRecord, png: Data?, maxDays: Int, maxMB: Int) throws -> URL {
        // Never write what can't be pruned or deleted again (see `rootIsLinked`).
        guard !rootIsLinked else { throw CocoaError(.fileWriteNoPermission) }
        try ensureRoot()
        let day = root.appendingPathComponent(formatter("yyyy-MM-dd").string(from: record.date), isDirectory: true)
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stem = formatter("HHmmss-SSS").string(from: record.date) + "-" + UUID().uuidString.prefix(6).lowercased()
        var record = record
        if let png {
            record.image = stem + ".png"
            try png.write(to: day.appendingPathComponent(stem + ".png"), options: .atomic)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let json = day.appendingPathComponent(stem + ".json")
        try encoder.encode(record).write(to: json, options: .atomic)
        prune(maxDays: maxDays, maxMB: maxMB)
        return json
    }

    private static func isSymlink(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeSymbolicLink
    }

    /// True when the root or any folder above it is a symbolic link: then nothing is deleted.
    private var rootIsLinked: Bool {
        var path = URL(fileURLWithPath: "/")
        for component in root.pathComponents.dropFirst() where component != "." {
            path.appendPathComponent(component)
            if Self.isSymlink(path) { return true }
        }
        return false
    }

    /// True only when the folder could be listed and holds nothing (or just .DS_Store).
    private static func isEmptyFolder(_ url: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return false }
        return names.allSatisfy { $0 == ".DS_Store" }
    }

    /// Day folders Pluck made (yyyy-MM-dd), oldest first. Anything else in the folder, and any
    /// symbolic link, is left alone; nothing at all when the root's path goes through a link.
    private func dayFolders() -> [(name: String, url: URL)] {
        guard !rootIsLinked else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil }.sorted()
            .map { ($0, root.appendingPathComponent($0, isDirectory: true)) }
            .filter { !Self.isSymlink($0.url) }
    }

    /// One logged capture's files (JSON and PNG share a name), oldest first.
    private func entries() -> [(stem: String, files: [URL], bytes: Int)] {
        var result: [(stem: String, files: [URL], bytes: Int)] = []
        for day in dayFolders() {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: day.url.path)) ?? [])
                .filter { $0.hasSuffix(".json") || $0.hasSuffix(".png") }
            let stems = Set(names.map { ($0 as NSString).deletingPathExtension }).sorted()
            for stem in stems {
                let files = names.filter { ($0 as NSString).deletingPathExtension == stem }.map { day.url.appendingPathComponent($0) }
                    .filter { !Self.isSymlink($0) }
                let bytes = files.reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: $1.path)[.size] as? Int) ?? 0) }
                result.append((day.name + "/" + stem, files, bytes))
            }
        }
        return result
    }

    /// Removes days older than `maxDays` (today counts as one), then the oldest captures until the
    /// log fits in `maxMB`. Empty day folders go too.
    func prune(maxDays: Int, maxMB: Int) {
        let fm = FileManager.default
        if maxDays > 0, let first = calendar.date(byAdding: .day, value: -(min(maxDays, 3650) - 1), to: calendar.startOfDay(for: now())) {
            let oldest = formatter("yyyy-MM-dd").string(from: first)
            for day in dayFolders() where day.name < oldest { try? fm.removeItem(at: day.url) }
        }
        if maxMB > 0 {
            let all = entries()
            var total = all.reduce(0) { $0 + $1.bytes }
            let limit = min(max(maxMB, 1), 10_000) * 1_000_000
            for entry in all where total > limit {
                entry.files.forEach { try? fm.removeItem(at: $0) }
                total -= entry.bytes
            }
        }
        for day in dayFolders() where Self.isEmptyFolder(day.url) {
            try? fm.removeItem(at: day.url)
        }
    }

    /// Deletes every capture and day folder Pluck made, then the folder itself if nothing else is
    /// in it (turning the log off).
    func deleteAll() {
        let fm = FileManager.default
        for day in dayFolders() { try? fm.removeItem(at: day.url) }
        if !rootIsLinked, Self.isEmptyFolder(root) {
            try? fm.removeItem(at: root)
        }
    }

    /// Deletes captures that show any of these apps (added to "Never save from" later).
    func remove(bundleIDs: Set<String>) {
        guard !bundleIDs.isEmpty else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for entry in entries() {
            guard let json = entry.files.first(where: { $0.pathExtension == "json" }) else {
                entry.files.forEach { try? FileManager.default.removeItem(at: $0) }
                continue
            }
            let record = (try? Data(contentsOf: json)).flatMap { try? decoder.decode(AccuracyRecord.self, from: $0) }
            // A record that doesn't read can't be cleared as safe: it goes too.
            let apps = Set([record?.bundleID].compactMap { $0 } + (record?.apps ?? []))
            if record == nil || !apps.isDisjoint(with: bundleIDs) { entry.files.forEach { try? FileManager.default.removeItem(at: $0) } }
        }
        prune(maxDays: 0, maxMB: 0)
    }

    /// Every logged capture, oldest first (files that don't read are skipped).
    func records() -> [AccuracyRecord] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return entries().compactMap { entry in
            entry.files.first { $0.pathExtension == "json" }
                .flatMap { try? Data(contentsOf: $0) }
                .flatMap { try? decoder.decode(AccuracyRecord.self, from: $0) }
        }
    }
}

// MARK: - Report

/// Longest common subsequence of two word lists (how many of the app's words OCR got, in order).
func commonWordCount(_ a: [Substring], _ b: [Substring]) -> Int {
    guard !a.isEmpty, !b.isEmpty else { return 0 }
    var previous = [Int](repeating: 0, count: b.count + 1)
    var current = previous
    for i in 1...a.count {
        for j in 1...b.count {
            current[j] = a[i - 1] == b[j - 1] ? previous[j - 1] + 1 : max(previous[j], current[j - 1])
        }
        swap(&previous, &current)
    }
    return previous[b.count]
}

/// One app's line in the report. Scores are strict: no look-alike folding, case and punctuation
/// count, so they measure what OCR gets wrong where the app's text is known.
struct AccuracySummary: Equatable {
    var app: String
    var captures = 0
    /// Captures where the app's own text was read from inside the selection.
    var withAppText = 0
    /// Captures that copied the app's text.
    var usedAppText = 0
    /// The app's words, and how many of them OCR read the same, in order.
    var appWords = 0
    var wordsFound = 0
    /// Captures where OCR read every word the same.
    var allWordsRight = 0
    var seconds = 0.0

    var wordRate: Double? { appWords > 0 ? Double(wordsFound) / Double(appWords) : nil }
}

func accuracySummaries(_ records: [AccuracyRecord]) -> [AccuracySummary] {
    var byApp: [String: AccuracySummary] = [:]
    var total = AccuracySummary(app: "All apps")
    for record in records {
        let app = record.bundleID ?? "unknown app"
        var summary = byApp[app] ?? AccuracySummary(app: app)
        var line = AccuracySummary(app: app, captures: 1, seconds: record.totalSeconds)
        if record.used == "app" { line.usedAppText = 1 }
        if let appText = record.appText, !appText.isEmpty {
            let words = appText.split(whereSeparator: \.isWhitespace), read = record.ocrText.split(whereSeparator: \.isWhitespace)
            if words.count <= 3000, read.count <= 3000 {
                line.withAppText = 1
                line.appWords = words.count
                line.wordsFound = commonWordCount(words, read)
                if words == read { line.allWordsRight = 1 }
            }
        }
        for target in [\AccuracySummary.captures, \.withAppText, \.usedAppText, \.appWords, \.wordsFound, \.allWordsRight] {
            summary[keyPath: target] += line[keyPath: target]
            total[keyPath: target] += line[keyPath: target]
        }
        summary.seconds += line.seconds
        total.seconds += line.seconds
        byApp[app] = summary
    }
    let apps = byApp.values.sorted { ($0.captures, $1.app) > ($1.captures, $0.app) }
    return records.isEmpty ? [] : apps + [total]
}

func accuracyReport(_ records: [AccuracyRecord], folder: String) -> String {
    guard !records.isEmpty else {
        return "Pluck accuracy log: nothing logged yet in \(folder).\nTurn it on in Settings → General → Keep an accuracy log, then use ⌥C as usual.\n"
    }
    let day = DateFormatter()
    day.locale = Locale(identifier: "en_US_POSIX")
    day.dateFormat = "yyyy-MM-dd"
    let dates = records.map(\.date)
    var out = "Pluck accuracy log: \(records.count) capture\(records.count == 1 ? "" : "s"), "
        + "\(day.string(from: dates.min()!)) to \(day.string(from: dates.max()!)), in \(folder)\n\n"
    func pad(_ text: String, _ width: Int, left: Bool = false) -> String {
        let cut = text.count > width ? String(text.prefix(width - 1)) + "…" : text
        let space = String(repeating: " ", count: max(0, width - cut.count))
        return left ? cut + space : space + cut
    }
    out += pad("App", 34, left: true) + pad("Captures", 10) + pad("App text", 10) + pad("Copied", 8)
        + pad("Words OCR got", 15) + pad("All right", 11) + pad("Avg time", 10) + "\n"
    for summary in accuracySummaries(records) {
        let rate = summary.wordRate.map { String(format: "%.1f%%", $0 * 100) } ?? "–"
        let allRight = summary.withAppText > 0 ? "\(summary.allWordsRight)/\(summary.withAppText)" : "–"
        let time = String(format: "%.2f s", summary.seconds / Double(max(1, summary.captures)))
        out += pad(summary.app, 34, left: true) + pad("\(summary.captures)", 10) + pad("\(summary.withAppText)", 10)
            + pad("\(summary.usedAppText)", 8) + pad(rate, 15) + pad(allRight, 11) + pad(time, 10) + "\n"
    }
    out += "\nApp text: captures where the app's own text was read inside the selection. Copied: how many of those "
        + "copied it (the rest disagreed with the pixels and copied the OCR text). Words OCR got: the app's words OCR "
        + "read exactly, in order; a rough real-world accuracy. Captures without the app's text aren't scored.\n"
    return out
}

/// `Pluck --accuracy-report [folder]`: prints the report and returns true (the app then exits).
enum AccuracyReport {
    static let flag = "--accuracy-report"

    static func handle(_ arguments: [String], output: (String) -> Void = { print($0, terminator: "") }) -> Bool {
        guard let index = arguments.firstIndex(of: flag) else { return false }
        var root = AccuracyLog.defaultRoot
        if index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") {
            root = URL(fileURLWithPath: (arguments[index + 1] as NSString).expandingTildeInPath, isDirectory: true)
        }
        output(accuracyReport(AccuracyLog(root: root).records(), folder: (root.path as NSString).abbreviatingWithTildeInPath))
        return true
    }
}

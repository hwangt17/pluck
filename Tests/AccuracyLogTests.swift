import AppKit

// The accuracy log and its report: writes into a throwaway folder, prunes by days and by size
// (oldest first, nothing it didn't make), sums up OCR against the app's text per app, and the
// settings behind it in a throwaway UserDefaults suite. Never the real folder or defaults.

@main enum AccuracyLogTests {
    static func main() {
        // Resolved: /var is itself a link to /private/var, and a linked path is never deleted from.
        // (realpath: resolvingSymlinksInPath strips /private again.)
        let temp = URL(fileURLWithPath: realpath(FileManager.default.temporaryDirectory.path, nil).map { String(cString: $0) } ?? "/private/tmp")
            .appendingPathComponent("AccuracyLogTests-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        precondition(AccuracyLog.defaultRoot.path.hasSuffix("Application Support/Pluck/AccuracyLog"))
        writing(temp.appendingPathComponent("write"))
        pruning(temp.appendingPathComponent("prune"))
        report(temp.appendingPathComponent("report"))
        cleanup(temp.appendingPathComponent("cleanup"))
        settings()
        print("Accuracy log tests passed")
    }

    static var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    static func day(_ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    static func record(_ date: Date, app: String?, ocr: String, appText: String?, used: String = "pixels") -> AccuracyRecord {
        var trace = ReadTrace()
        trace.ocrText = ocr
        trace.appText = appText
        trace.appSource = appText == nil ? nil : "web"
        trace.verdict = appText == nil ? .unsupported : used == "app" ? .used : .disagreed
        trace.used = used
        trace.ocrSeconds = 0.2
        return AccuracyRecord(date: date, bundleID: app, trace: trace, totalSeconds: 0.5, pixelWidth: 400, pixelHeight: 100,
                              selection: CGRect(x: 10, y: 20, width: 200, height: 50))
    }

    static func files(_ folder: URL) -> [String] {
        let all = FileManager.default.enumerator(atPath: folder.path)?.allObjects as? [String] ?? []
        return all.filter { $0.hasSuffix(".json") || $0.hasSuffix(".png") }.sorted()
    }

    static func writing(_ root: URL) {
        let log = AccuracyLog(root: root, now: { day(4) }, calendar: calendar)
        let png = Data(repeating: 7, count: 1000)
        let written = try! log.record(record(day(4, hour: 9), app: "com.apple.Safari", ocr: "Hel1o world", appText: "Hello world", used: "app"),
                                      png: png, maxDays: 14, maxMB: 200)
        precondition(written.deletingLastPathComponent().lastPathComponent == "2026-12-04", written.path)
        let names = files(root)
        precondition(names.count == 2 && names.allSatisfy({ $0.hasPrefix("2026-12-04/090000-000-") }), "\(names)")
        let permissions = try! FileManager.default.attributesOfItem(atPath: root.path)[.posixPermissions] as! Int
        precondition(permissions == 0o700, "private to this user: \(String(permissions, radix: 8))")
        let back = log.records()
        precondition(back.count == 1)
        let first = back[0]
        precondition(first.ocrText == "Hel1o world" && first.appText == "Hello world" && first.used == "app" && first.verdict == "used"
                     && first.bundleID == "com.apple.Safari" && first.pixelWidth == 400 && first.selection == [10, 20, 200, 50], "\(first)")
        precondition(first.image.map { names.contains("2026-12-04/" + $0) } == true, "the record names its picture")
        precondition(try! Data(contentsOf: root.appendingPathComponent("2026-12-04/" + first.image!)) == png)
        // No picture (it couldn't be read): just the JSON.
        try! log.record(record(day(4, hour: 10), app: nil, ocr: "text", appText: nil), png: nil, maxDays: 14, maxMB: 200)
        precondition(files(root).count == 3 && log.records().count == 2 && log.records()[1].image == nil)
    }

    static func pruning(_ root: URL) {
        var today = day(1)
        let log = AccuracyLog(root: root, now: { today }, calendar: calendar)
        for date in 1...5 {
            today = day(date)
            try! log.record(record(day(date), app: "a", ocr: "x", appText: nil), png: Data(count: 10), maxDays: 3, maxMB: 200)
        }
        // Someone else's file in the folder, and an unrelated folder: never touched.
        let stray = root.appendingPathComponent("notes.txt"), other = root.appendingPathComponent("keep-me", isDirectory: true)
        try! "mine".write(to: stray, atomically: true, encoding: .utf8)
        try! FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        log.prune(maxDays: 3, maxMB: 200)
        let days = Set(files(root).map { String($0.prefix(10)) })
        precondition(days == ["2026-12-03", "2026-12-04", "2026-12-05"], "three days, today included: \(days)")
        precondition(FileManager.default.fileExists(atPath: stray.path) && FileManager.default.fileExists(atPath: other.path))
        precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent("2026-12-01").path), "empty day folders go")

        // By size: 400 KB pictures under a 1 MB cap keep the newest two.
        let sized = AccuracyLog(root: root.appendingPathComponent("sized"), now: { day(5) }, calendar: calendar)
        for hour in 1...4 {
            try! sized.record(record(day(5, hour: hour), app: "a", ocr: "x", appText: nil), png: Data(count: 400_000), maxDays: 0, maxMB: 1)
        }
        let kept = files(root.appendingPathComponent("sized"))
        precondition(kept.count == 4 && kept.first!.contains("/030000-") && kept.last!.contains("/040000-"), "oldest first: \(kept)")
        // Zero means no cap.
        sized.prune(maxDays: 0, maxMB: 0)
        precondition(files(root.appendingPathComponent("sized")).count == 4)
    }

    static func report(_ root: URL) {
        precondition(commonWordCount(["a", "b", "c", "d"], ["a", "x", "c", "d"]) == 3)
        precondition(commonWordCount([], ["a"]) == 0)
        let records = [
            record(day(2), app: "com.apple.Safari", ocr: "The quick brown fox", appText: "The quick brown fox", used: "app"),
            record(day(3), app: "com.apple.Safari", ocr: "jumps 0ver the dog", appText: "jumps over the dog", used: "app"),
            record(day(3), app: "com.tinyspeck.slackmacgap", ocr: "Cookie banner text", appText: "Different text here"),
            record(day(4), app: "com.google.Chrome", ocr: "only pixels", appText: nil),
        ]
        let summaries = accuracySummaries(records)
        precondition(summaries.map(\.app) == ["com.apple.Safari", "com.google.Chrome", "com.tinyspeck.slackmacgap", "All apps"],
                     "\(summaries.map(\.app))")
        let safari = summaries[0]
        precondition(safari.captures == 2 && safari.withAppText == 2 && safari.usedAppText == 2 && safari.appWords == 8
                     && safari.wordsFound == 7 && safari.allWordsRight == 1, "\(safari)")
        precondition(safari.wordRate == 7.0 / 8.0)
        let chrome = summaries[1]
        precondition(chrome.withAppText == 0 && chrome.wordRate == nil, "no app text, no score")
        let all = summaries[3]
        precondition(all.captures == 4 && all.withAppText == 3 && all.usedAppText == 2 && all.appWords == 11 && all.wordsFound == 8)
        precondition(accuracySummaries([]).isEmpty)

        let text = accuracyReport(records, folder: "~/log")
        precondition(text.contains("4 captures, 2026-12-02 to 2026-12-04") || text.contains("4 captures, 2026-12-0"), text)
        precondition(text.contains("87.5%") && text.contains("1/2") && text.contains("–"), text)
        precondition(accuracyReport([], folder: "~/log").contains("nothing logged yet"))

        // The flag: reads the folder it's given, prints, and says it handled the launch.
        let log = AccuracyLog(root: root, now: { day(4) }, calendar: calendar)
        for item in records { try! log.record(item, png: nil, maxDays: 0, maxMB: 0) }
        var printed = ""
        precondition(AccuracyReport.handle(["Pluck", "--accuracy-report", root.path], output: { printed += $0 }))
        precondition(printed.contains("com.apple.Safari") && printed.contains("87.5%"), printed)
        precondition(!AccuracyReport.handle(["Pluck"], output: { _ in preconditionFailure("no flag, no report") }))
    }

    static func cleanup(_ root: URL) {
        let log = AccuracyLog(root: root, now: { day(4) }, calendar: calendar)
        var a = record(day(4, hour: 1), app: "com.example.notes", ocr: "x", appText: nil)
        a.apps = ["com.example.notes"]
        var b = record(day(4, hour: 2), app: "com.example.notes", ocr: "x", appText: nil)
        b.apps = ["com.example.notes", "com.example.vault"] // a vault panel floated over the selection
        try! log.record(a, png: Data(count: 10), maxDays: 0, maxMB: 0)
        try! log.record(b, png: Data(count: 10), maxDays: 0, maxMB: 0)
        // A stray PNG with no record can't be shown safe: removing an app takes it too.
        try! Data(count: 10).write(to: root.appendingPathComponent("2026-12-04/235959-999-orphan.png"))
        log.remove(bundleIDs: ["com.example.vault"])
        precondition(log.records().map(\.date) == [day(4, hour: 1)] && files(root).count == 2, "\(files(root))")

        // Symbolic links are never followed or counted: a linked day or file stays, and so does its target.
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside-" + UUID().uuidString)
        try! FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let target = outside.appendingPathComponent("big.png")
        try! Data(count: 3_000_000).write(to: target)
        try! FileManager.default.createSymbolicLink(at: root.appendingPathComponent("2026-12-04/000000-000-link.png"), withDestinationURL: target)
        try! FileManager.default.createSymbolicLink(at: root.appendingPathComponent("2026-12-03"), withDestinationURL: outside)
        log.prune(maxDays: 0, maxMB: 1)
        precondition(log.records().count == 1, "a 3 MB link doesn't push real captures out")
        log.deleteAll()
        precondition(FileManager.default.fileExists(atPath: target.path), "a link's target is never deleted")
        precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent("2026-12-04").path))
        precondition(FileManager.default.fileExists(atPath: root.path), "the linked day stays, so the folder does")
        try! FileManager.default.removeItem(at: root.appendingPathComponent("2026-12-03"))
        log.deleteAll()
        precondition(!FileManager.default.fileExists(atPath: root.path), "turning the log off leaves nothing")
        try? FileManager.default.removeItem(at: outside)

        // A root reached through a linked folder: nothing is deleted, ever.
        let real = root.deletingLastPathComponent().appendingPathComponent("real-" + UUID().uuidString, isDirectory: true)
        let linked = root.deletingLastPathComponent().appendingPathComponent("linked-" + UUID().uuidString, isDirectory: true)
        try! FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try! FileManager.default.createSymbolicLink(at: linked, withDestinationURL: real)
        let throughLink = AccuracyLog(root: linked.appendingPathComponent("AccuracyLog"), now: { day(4) }, calendar: calendar)
        precondition((try? throughLink.record(record(day(1), app: "a", ocr: "x", appText: nil), png: nil, maxDays: 1, maxMB: 1)) == nil,
                     "nothing is written where it couldn't be deleted again")
        precondition(files(real).isEmpty)
        let planted = real.appendingPathComponent("AccuracyLog/2026-12-01", isDirectory: true)
        try! FileManager.default.createDirectory(at: planted, withIntermediateDirectories: true)
        try! Data("{}".utf8).write(to: planted.appendingPathComponent("old.json"))
        throughLink.deleteAll()
        throughLink.remove(bundleIDs: ["a"])
        precondition(files(real).count == 1, "kept: \(files(real))")
        // A huge cap doesn't overflow; zero still means none.
        throughLink.prune(maxDays: Int.max, maxMB: Int.max)
        try? FileManager.default.removeItem(at: linked)
        try? FileManager.default.removeItem(at: real)
    }

    static func settings() {
        let suite = "AccuracyLogTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let general = GeneralSettings(defaults: defaults)
        precondition(!general.keepAccuracyLog, "the log is off unless turned on")
        precondition(general.accuracyLogDays == 14 && general.accuracyLogMB == 200)
        precondition(general.exactTextSwitches, "Electron switches are on unless turned off")
        general.keepAccuracyLog = true
        general.exactTextSwitches = false
        general.accuracyLogDays = 3
        precondition(general.keepAccuracyLog && !general.exactTextSwitches && general.accuracyLogDays == 3)
        precondition(accuracyLogFootnote.contains("Nothing leaves this Mac") && accuracyLogFootnote.contains("Turning it off deletes it"))
    }
}

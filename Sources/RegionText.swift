import AppKit
import ApplicationServices

// Exact text from web content under a selection: Safari and Mail, and Chromium browsers and
// Electron apps only when their accessibility is on (Pluck never turns it on in Chrome), whose text lives in an AXWebArea that `nativeTextCapture` can't read (each run
// is its own element). Each OCR row is an anchor: the app's text marker at the row's centre gives
// the visual line under it, its text as the app has it and its glyph bounds. A line is used only
// when its bounds sit inside the selection and its text agrees with the pixels' reading of that
// row; anything else, or a missed time budget, leaves the OCR text in place.
//
// The decisions (bounds, line merging, joins, the per-line gate, the budget) are pure and run on
// a `RegionTextSource`, so tests drive them with fakes; `WebAreaTextSource` is the live reader.

/// One visual line of an app's text, as the app reports it.
struct SourceLine {
    /// The line's characters as the app has them, without leading or trailing whitespace.
    var text: String
    /// Whitespace the app keeps around `text` on this line (newlines included).
    var leading = ""
    var trailing = ""
    /// Screen bounds (points, top-left origin) of `text`'s glyphs.
    var bounds: CGRect
    /// Opaque handles for gap queries (text markers in the live reader).
    var start: AnyObject?
    var end: AnyObject?
}

protocol RegionTextSource {
    /// The visual line under `point`, or nil when the app can't say (or ran out of time).
    func line(at point: CGPoint) -> SourceLine?
    /// The text the app has from the end of `first` to the start of `second`, or nil.
    func gap(from first: SourceLine, to second: SourceLine) -> String?
}

/// An overall time limit for one read. `now` is injectable so tests can make a call "slow".
struct ReadBudget {
    let deadline: TimeInterval
    let now: () -> TimeInterval

    init(seconds: TimeInterval, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
        deadline = now() + seconds
    }

    var remaining: TimeInterval { deadline - now() }
    var expired: Bool { remaining <= 0 }
    /// Each AX call may take at most this long: 0.25 s, less near the deadline.
    var callTimeout: Float { Float(min(0.25, max(0.02, remaining))) }
}

/// What happened to the app's own text for one capture (also what the accuracy log records).
enum RegionVerdict: String, Codable {
    /// It agreed with the pixels and was copied.
    case used
    /// It was read but disagreed with the pixels' reading; the OCR text was copied.
    case disagreed
    /// A line the app reported reaches outside the selection.
    case outside
    /// The read missed its time budget.
    case slow
    /// The app has no readable text here (not a web area, refused, unsupported attribute).
    case unsupported
    /// The screen changed between the capture and the read.
    case changed
}

struct RegionRead {
    /// The text to copy, only when every check passed.
    var text: String?
    /// What the app's text read as, when it was read from inside the selection (for the log).
    var candidate: String?
    var verdict: RegionVerdict
}

/// Characters a page keeps but never shows: soft hyphens, zero-width spaces, BOMs.
func visibleSourceText(_ text: String) -> String {
    text.filter { !["\u{00AD}", "\u{200B}", "\u{FEFF}"].contains($0) }
}

/// True when a line's glyph bounds sit inside the selection. The slack is a fraction of a glyph:
/// advance boxes reach a little past the ink a selection is drawn around, and line boxes include
/// the font's ascent and descent.
func lineFitsSelection(_ bounds: CGRect, _ selection: CGRect) -> Bool {
    guard !bounds.isNull, !bounds.isInfinite, bounds.width > 0, bounds.height > 0, bounds.height < 400 else { return false }
    let sx = min(2, bounds.height * 0.15), sy = bounds.height * 0.3
    return bounds.minX >= selection.minX - sx && bounds.maxX <= selection.maxX + sx
        && bounds.minY >= selection.minY - sy && bounds.maxY <= selection.maxY + sy
}

/// The same visual line reported twice (Vision split a row into two anchors).
func isSameSourceLine(_ a: SourceLine, _ b: SourceLine) -> Bool {
    a.text == b.text && abs(a.bounds.minX - b.bounds.minX) < 1 && abs(a.bounds.minY - b.bounds.minY) < 1
        && abs(a.bounds.maxX - b.bounds.maxX) < 1
}

/// What goes between two lines by the app's own whitespace between them. A newline in it is a
/// line or paragraph break, other whitespace is a soft wrap (one space), nothing at all is a word
/// the page wrapped mid-way (a URL, CJK text). Lines that aren't next to each other in the app's
/// text (another column, text between them the pixels didn't show) go on new lines. The pixels
/// then get a say (`PixelJoin`).
func sourceJoin(_ a: SourceLine, _ b: SourceLine, gap: String?) -> String {
    guard b.bounds.minY >= a.bounds.minY - a.bounds.height * 0.3, let gap else { return "\n" }
    let between = a.trailing + gap + b.leading
    guard between.count <= 200, between.allSatisfy(\.isWhitespace) else { return "\n" }
    let newlines = between.filter(\.isNewline).count
    if newlines > 0 {
        let after = between.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last.map(String.init) ?? ""
        return String(repeating: "\n", count: newlines) + sourceIndent(after)
    }
    return between.isEmpty ? "" : " "
}

/// What the pixels allow between two OCR rows (screen rectangles, top-left origin): a soft wrap
/// only when the next row is right below, starts no further right, and the first row ends where
/// the next row's first word wouldn't have fitted; no space at all only when the first row also
/// runs to the block's right edge and doesn't end a sentence; and no more line breaks than the
/// gap between the rows has room for.
struct PixelJoin: Equatable {
    var soft: Bool
    var glued: Bool
    var maxNewlines: Int

    init(previous: (box: CGRect, text: String), next: (box: CGRect, text: String), blockRight: CGFloat) {
        let height = max(1, min(previous.box.height, next.box.height))
        let char = height * 0.5
        let gap = next.box.minY - previous.box.maxY
        let below = next.box.minY > previous.box.midY
        let firstWord = next.text.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        let firstWordWidth = next.box.width * CGFloat(firstWord.count) / CGFloat(max(1, next.text.count))
        let room = blockRight - previous.box.maxX
        soft = below && gap <= height * 0.8 && next.box.minX <= previous.box.minX + char && room <= firstWordWidth + char
        let last = previous.text.last, first = next.text.first
        glued = soft && room <= char * 1.5 && last.map { !$0.isWhitespace && !".!?;:".contains($0) } == true
            && first.map { !$0.isWhitespace } == true
        // A blank row takes about a line's pitch (the row's height plus leading).
        maxNewlines = below ? 1 + max(0, Int((gap / (height * 1.4)).rounded())) : 1
    }
}

/// The app's join, checked against the pixels: a join the pixels don't show becomes a line break,
/// and blank lines are capped at what the pixels show.
func checkedJoin(_ join: String, _ pixels: PixelJoin) -> String {
    if join.isEmpty { return pixels.glued ? "" : "\n" }
    if join == " " { return pixels.soft ? " " : "\n" }
    let newlines = join.prefix { $0 == "\n" }.count
    guard newlines > 0 else { return "\n" }
    return String(repeating: "\n", count: max(1, min(newlines, pixels.maxNewlines))) + join.dropFirst(newlines)
}

/// A line's indentation as the app has it (code in a <pre>): two or more spaces, or tabs. A
/// single space at a line's start is layout, not indentation.
func sourceIndent(_ whitespace: String) -> String {
    guard whitespace.allSatisfy({ $0 == " " || $0 == "\t" }), whitespace.count >= 2 || whitespace.contains("\t") else { return "" }
    return whitespace
}

/// Takes the indentation every line shares off all of them (the selection's left edge is where
/// the copy starts).
func removingCommonIndent(_ text: String) -> String {
    let rows = text.components(separatedBy: "\n")
    let indents = rows.filter { !$0.allSatisfy(\.isWhitespace) }.map { $0.prefix { $0 == " " || $0 == "\t" }.count }
    guard let common = indents.min(), common > 0 else { return text }
    return rows.map { String($0.dropFirst(min(common, $0.prefix { $0 == " " || $0 == "\t" }.count))) }.joined(separator: "\n")
}

/// Words for the per-line gate, with quote and dash variants as one.
private func gateWords(_ text: String) -> [[Character]] {
    text.split(whereSeparator: \.isWhitespace).map { word in
        word.map { character in
            switch character {
            case "‘", "’", "‚", "′", "`": return "'"
            case "“", "”", "„", "″": return "\""
            case "–", "—", "−": return "-"
            default: return character
            }
        }
    }
}

/// Characters a misreading changes the meaning of: digits, signs, currency and math symbols.
func isProtectedCharacter(_ character: Character) -> Bool {
    if character.isNumber || "+-±%‰#".contains(character) { return true }
    return character.unicodeScalars.contains {
        $0.properties.generalCategory == .currencySymbol || $0.properties.generalCategory == .mathSymbol
    }
}

/// Vision's known look-alikes (l/1/I/|, O/0/o) count as the same character.
private func sameGlyph(_ a: Character, _ b: Character) -> Bool {
    a == b || confusableCanonical(a) == confusableCanonical(b)
}

/// Letter edits between the app's word and OCR's, or nil when they can't be the same word:
/// a word with a digit must match character for character (look-alikes aside), and no edit
/// may add, drop or change a digit, sign or symbol.
func wordEdits(_ source: [Character], _ optical: [Character]) -> Int? {
    if source.count == optical.count, zip(source, optical).allSatisfy(sameGlyph) { return 0 }
    if source.contains(where: \.isNumber) { return nil }
    let blocked = 1_000_000
    var previous = [Int](repeating: 0, count: optical.count + 1)
    for j in stride(from: 1, through: optical.count, by: 1) {
        previous[j] = isProtectedCharacter(optical[j - 1]) ? blocked : previous[j - 1] + 1
    }
    for i in stride(from: 1, through: source.count, by: 1) {
        var current = [Int](repeating: 0, count: optical.count + 1)
        let sourceProtected = isProtectedCharacter(source[i - 1])
        current[0] = sourceProtected ? blocked : previous[0] + 1
        for j in stride(from: 1, through: optical.count, by: 1) {
            let opticalProtected = isProtectedCharacter(optical[j - 1])
            let substitute = sameGlyph(source[i - 1], optical[j - 1]) ? previous[j - 1]
                : (sourceProtected || opticalProtected ? blocked : previous[j - 1] + 1)
            let delete = sourceProtected ? blocked : previous[j] + 1
            let insert = opticalProtected ? blocked : current[j - 1] + 1
            current[j] = min(blocked, substitute, delete, insert)
        }
        previous = current
    }
    let edits = previous[optical.count]
    return edits < blocked && edits <= max(1, source.count / 3) ? edits : nil
}

/// The stricter gate this path adds on top of `agreesWithCapture`: one app line against the
/// pixels' reading of the same row. The words must be the same words in the same order (an
/// added or dropped word, such as "not" or hidden text, fails; so do two runs read as one
/// word); within a word only misread letters pass, a few per line (the reason to prefer the
/// app's text). Digits, signs and symbols must match (`wordEdits`).
func sourceLineAgrees(_ source: String, _ optical: String) -> Bool {
    let a = gateWords(source), o = gateWords(optical)
    guard !a.isEmpty, a.count == o.count, a.joined().count <= 2000, o.joined().count <= 2000 else { return false }
    var edits = 0
    for (word, read) in zip(a, o) {
        guard let count = wordEdits(word, read) else { return false }
        edits += count
    }
    return edits <= max(1, a.joined().count * 8 / 100)
}

/// Reads the app's text for a selection, one OCR row at a time. `rows` are the OCR rows in the
/// order the OCR text has them, as screen rectangles with what OCR read in each.
func readRegionText(from source: RegionTextSource, selection: CGRect, rows: [(box: CGRect, text: String)],
                    budget: ReadBudget) -> RegionRead {
    guard (1...80).contains(rows.count), !selection.isNull, !selection.isInfinite, !selection.isEmpty else {
        return RegionRead(verdict: .unsupported)
    }
    var groups: [(line: SourceLine, optical: [String], boxes: [CGRect])] = []
    for row in rows {
        guard !budget.expired else { return RegionRead(verdict: .slow) }
        guard !row.box.isEmpty, !row.box.isInfinite, selection.insetBy(dx: -1, dy: -1).contains(row.box) else {
            return RegionRead(verdict: .unsupported)
        }
        let anchor = CGPoint(x: row.box.midX, y: row.box.midY)
        let found = source.line(at: anchor)
        // A call that came back after the deadline counts as slow, whatever it returned.
        guard !budget.expired else { return RegionRead(verdict: .slow) }
        guard var line = found else { return RegionRead(verdict: .unsupported) }
        line.text = visibleSourceText(line.text)
        guard !line.text.isEmpty else { return RegionRead(verdict: .unsupported) }
        // The line must be the one under the anchor, not the nearest text somewhere else.
        let slack = line.bounds.height * 0.3
        guard line.bounds.insetBy(dx: -slack, dy: -slack).contains(anchor) else { return RegionRead(verdict: .unsupported) }
        guard lineFitsSelection(line.bounds, selection) else { return RegionRead(verdict: .outside) }
        if let last = groups.last, isSameSourceLine(last.line, line) {
            groups[groups.count - 1].optical.append(row.text)
            groups[groups.count - 1].boxes.append(row.box)
            continue
        }
        // The same line again after another: the rows and the app's lines don't line up.
        guard !groups.contains(where: { isSameSourceLine($0.line, line) }) else { return RegionRead(verdict: .unsupported) }
        groups.append((line, [row.text], [row.box]))
    }
    var text = groups.first.map { sourceIndent($0.line.leading) } ?? ""
    for (index, group) in groups.enumerated() {
        if index > 0 {
            let previous = groups[index - 1].line
            guard !budget.expired else { return RegionRead(verdict: .slow) }
            let gap = group.line.bounds.minY >= previous.bounds.minY - previous.bounds.height * 0.3
                ? source.gap(from: previous, to: group.line) : nil
            guard !budget.expired else { return RegionRead(verdict: .slow) }
            let before = groups[index - 1]
            let previousBox = before.boxes.last!, nextBox = group.boxes.first!
            // The block's right edge: the furthest any row reaching across the previous row ends.
            let blockRight = rows.map(\.box).filter { $0.minX < previousBox.maxX && $0.maxX > previousBox.minX }.map(\.maxX).max() ?? previousBox.maxX
            let pixels = PixelJoin(previous: (previousBox, before.optical.last!), next: (nextBox, group.optical.first!), blockRight: blockRight)
            text += checkedJoin(sourceJoin(previous, group.line, gap: gap.map(visibleSourceText)), pixels)
        }
        text += group.line.text
    }
    text = removingCommonIndent(text)
    for group in groups where !sourceLineAgrees(group.line.text, group.optical.joined(separator: " ")) {
        return RegionRead(candidate: text, verdict: .disagreed)
    }
    return RegionRead(text: text, candidate: text, verdict: .used)
}

// MARK: - Accessibility switches

/// Electron apps build their accessibility tree only when asked (it's off by default for
/// performance). `AXManualAccessibility` is Electron's documented switch for that; unlike
/// `AXEnhancedUserInterface` it isn't the system-wide "a screen reader is running" signal. Its
/// cost: the app keeps a full accessibility tree until it quits, so it can run a little slower.
///
/// Never switched:
/// - Chrome, Arc, Brave, Edge: Chrome's own code listens only to `AXEnhancedUserInterface`, and
///   turns on its complete screen-reader mode, for every tab until Chrome quits, 2 s after the
///   request. That attribute is also known to break window managers' moves (Magnet, Rectangle).
///   Pluck reads their text only when their tree is already on (VoiceOver or another assistant).
/// - VS Code and other editors: Electron tells the app accessibility turned on, which VS Code is
///   believed to take as a screen reader (unverified), and its editor shows only a few lines to
///   accessibility anyway.
enum AccessibilitySwitch {
    static let attribute = "AXManualAccessibility"
    /// Electron apps where the switch is worth its cost: chat and notes, mostly prose.
    static let electronApps: Set<String> = ["com.tinyspeck.slackmacgap", "com.hnc.Discord", "notion.id"]

    static func attribute(for bundleID: String?) -> String? {
        guard let bundleID, electronApps.contains(bundleID) else { return nil }
        return attribute
    }
}

/// Turns an app's switch on once per launch of that app: the first ⌥C over it, never before.
/// Remembered per process (pid and launch time, so a reused pid isn't mistaken for the old app).
final class AccessibilitySwitchMemory {
    private var done: Set<String> = []
    private let lock = NSLock()

    /// Returns true when the switch was turned on by this call (the app's tree is still being
    /// built, so this capture won't get its text). `read`/`write` talk to the app.
    @discardableResult
    func prepare(pid: pid_t, launched: Date?, bundleID: String?, allowed: Bool,
                 read: (String) -> Bool?, write: (String) -> Bool) -> Bool {
        guard allowed, let attribute = AccessibilitySwitch.attribute(for: bundleID) else { return false }
        let key = "\(pid)@\(launched?.timeIntervalSinceReferenceDate ?? 0)"
        lock.lock()
        defer { lock.unlock() }
        guard !done.contains(key) else { return false }
        done.insert(key)
        if read(attribute) == true { return false }
        return write(attribute)
    }
}

// MARK: - Live reader

/// Text markers of the web area under a point (WebKit and Chromium both answer these).
final class WebAreaTextSource: RegionTextSource {
    let area: AXUIElement
    let budget: ReadBudget

    private init(area: AXUIElement, budget: ReadBudget) {
        self.area = area
        self.budget = budget
    }

    /// The web area holding the element under `point` in app `pid`, or nil (not web content, a
    /// password field, no answer in time).
    static func locate(at point: CGPoint, pid: pid_t, budget: ReadBudget) -> WebAreaTextSource? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, budget.callTimeout)
        var hit: AXUIElement?
        guard !budget.expired else { return nil }
        if AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) != .success {
            // Some windows don't answer hit tests on the app; what's on screen at the point does.
            // The system-wide element's timeout is the process's global one: put it back after.
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, budget.callTimeout)
            defer { AXUIElementSetMessagingTimeout(system, 0) }
            hit = nil
            guard !budget.expired, AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success else { return nil }
        }
        guard let hit else { return nil }
        return locate(from: hit, budget: budget)
    }

    /// The web area holding `element` (itself or an ancestor), or nil.
    static func locate(from element: AXUIElement, budget: ReadBudget) -> WebAreaTextSource? {
        var current = element
        for _ in 0..<40 {
            guard !budget.expired else { return nil }
            AXUIElementSetMessagingTimeout(current, budget.callTimeout)
            var role: CFTypeRef?, subrole: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXRoleAttribute as CFString, &role) == .success,
                  let name = role as? String else { return nil }
            AXUIElementCopyAttributeValue(current, kAXSubroleAttribute as CFString, &subrole)
            if name == "AXSecureTextField" || (subrole as? String) == "AXSecureTextField" { return nil }
            if name == "AXWebArea" { return WebAreaTextSource(area: current, budget: budget) }
            if name == kAXWindowRole as String || name == kAXApplicationRole as String { return nil }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success,
                  let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
            current = parent as! AXUIElement
        }
        return nil
    }

    private func parameter(_ name: String, _ input: CFTypeRef) -> CFTypeRef? {
        guard !budget.expired else { return nil }
        AXUIElementSetMessagingTimeout(area, budget.callTimeout)
        var result: CFTypeRef?
        return AXUIElementCopyParameterizedAttributeValue(area, name as CFString, input, &result) == .success ? result : nil
    }

    private func marker(_ value: CFTypeRef?) -> AXTextMarker? {
        guard let value, CFGetTypeID(value) == AXTextMarkerGetTypeID() else { return nil }
        return (value as! AXTextMarker)
    }

    private func range(_ value: CFTypeRef?) -> AXTextMarkerRange? {
        guard let value, CFGetTypeID(value) == AXTextMarkerRangeGetTypeID() else { return nil }
        return (value as! AXTextMarkerRange)
    }

    private func string(_ range: AXTextMarkerRange) -> String? {
        parameter(kAXStringForTextMarkerRangeParameterizedAttribute as String, range) as? String
    }

    private func bounds(_ range: AXTextMarkerRange) -> CGRect? {
        guard let value = parameter(kAXBoundsForTextMarkerRangeParameterizedAttribute as String, range),
              CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &rect), !rect.isNull, !rect.isInfinite else { return nil }
        return rect
    }

    /// The marker `offset` UTF-16 units after `marker`, by the area's character index. (Stepping
    /// marker by marker follows visual positions, which skip a letter at a soft wrap.)
    private func marker(_ marker: AXTextMarker, offset: Int) -> AXTextMarker? {
        guard let index = parameter(kAXIndexForTextMarkerParameterizedAttribute as String, marker) as? NSNumber, index.intValue >= 0 else { return nil }
        return self.marker(parameter(kAXTextMarkerForIndexParameterizedAttribute as String, NSNumber(value: index.intValue + offset)))
    }

    func line(at point: CGPoint) -> SourceLine? {
        var position = point
        guard let pointValue = AXValueCreate(.cgPoint, &position),
              let hit = marker(parameter(kAXTextMarkerForPositionParameterizedAttribute as String, pointValue)),
              let line = range(parameter(kAXLineTextMarkerRangeForTextMarkerParameterizedAttribute as String, hit)),
              let raw = string(line) else { return nil }
        let start = AXTextMarkerRangeCopyStartMarker(line), end = AXTextMarkerRangeCopyEndMarker(line)
        let leading = String(raw.prefix(while: \.isWhitespace))
        let rest = raw.dropFirst(leading.count)
        let trailing = String(rest.reversed().prefix(while: \.isWhitespace).reversed())
        let text = String(rest.dropLast(trailing.count))
        guard !text.isEmpty, leading.count <= 200, trailing.count <= 200 else { return nil }
        var box: CGRect?
        if leading.isEmpty && trailing.isEmpty {
            box = bounds(line)
        } else {
            // Bounds of the characters alone: trailing spaces would reach past a tight selection. The
            // range must read back as exactly those characters, or the line isn't used.
            let head = (leading as NSString).length, body = (text as NSString).length
            guard let first = marker(start, offset: head), let last = marker(start, offset: head + body),
                  let trimmed = range(parameter(kAXTextMarkerRangeForUnorderedTextMarkersParameterizedAttribute as String,
                                                [first, last] as CFArray)),
                  string(trimmed) == text else { return nil }
            box = bounds(trimmed)
        }
        guard let box else { return nil }
        return SourceLine(text: text, leading: leading, trailing: trailing, bounds: box, start: start, end: end)
    }

    func gap(from first: SourceLine, to second: SourceLine) -> String? {
        guard let end = first.end, let start = second.start,
              CFGetTypeID(end) == AXTextMarkerGetTypeID(), CFGetTypeID(start) == AXTextMarkerGetTypeID() else { return nil }
        let between = AXTextMarkerRangeCreate(nil, end as! AXTextMarker, start as! AXTextMarker)
        return string(between)
    }
}

/// Turns on an Electron app's accessibility switch, once per launch (see `AccessibilitySwitch`).
/// Run off the capture's path: the app's tree takes a while to build, so the capture that turned
/// it on can't use it anyway, and the calls never count against ⌥C's time.
func switchOnAccessibility(pid: pid_t, bundleID: String?, launched: Date?, memory: AccessibilitySwitchMemory) {
    guard AXIsProcessTrusted() else { return }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.25)
    memory.prepare(pid: pid, launched: launched, bundleID: bundleID, allowed: true, read: { name in
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, name as CFString, &value) == .success else { return nil }
        return (value as? Bool) ?? (value as? NSNumber)?.boolValue
    }, write: { name in
        AXUIElementSetAttributeValue(app, name as CFString, kCFBooleanTrue) == .success
    })
}

/// The live read for one capture: finds the web area under the first row in app `pid` and reads
/// the rows within `seconds`.
func webTextCapture(selection: CGRect, rows: [(box: CGRect, text: String)], pid: pid_t, seconds: TimeInterval) -> RegionRead {
    guard AXIsProcessTrusted(), let first = rows.first else { return RegionRead(verdict: .unsupported) }
    let budget = ReadBudget(seconds: seconds)
    guard let source = WebAreaTextSource.locate(at: CGPoint(x: first.box.midX, y: first.box.midY), pid: pid, budget: budget) else {
        return RegionRead(verdict: budget.expired ? .slow : .unsupported)
    }
    return readRegionText(from: source, selection: selection, rows: rows, budget: budget)
}

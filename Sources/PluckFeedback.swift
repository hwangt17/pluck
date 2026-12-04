import AppKit

// What Pluck tells the user after a capture: which pop-up card to show, what the menu panel's
// "last plucked" card says, and the General settings that switch the pop-up and sound. Pure
// values and functions, so they can be tested without windows.

/// The hen artwork in Resources/Brand.
enum HenMood: String, CaseIterable {
    case normal, happy, sleep, up
    var headName: String { self == .normal ? "head" : "head-" + rawValue }
    var henName: String { self == .normal ? "hen" : "hen-" + rawValue }
}

/// The capture tiles' art (two tilted squares with a white symbol).
enum TileArt: String, CaseIterable {
    case text, table, terminal, image, window, screen
}

/// What happened, in the terms the pop-up needs.
enum PluckReport: Equatable {
    /// Still working after `GlyphTimeline.readDelay`.
    case reading(table: Bool)
    /// `exact`: the app's own text (Accessibility). `codeLike`: read from pixels and looks like code
    /// or terminal text, where l/1 and O/0 can swap.
    case text(lines: Int, exact: Bool, codeLike: Bool, app: String?)
    case table(rows: Int, columns: Int, markdown: Bool)
    case image(width: Int, height: Int, app: String?)
    case noText
    case noScreenAccess
    /// Copy Terminal Area Exactly without Accessibility.
    case needsAccessibility
    /// Exact terminal copy couldn't be verified; the read text can still be copied.
    case exactUnavailable(reason: String)
    /// Pasting from history fell back to the clipboard.
    case copied(accessibilityOff: Bool)
    /// The panel's Copy again: the last entry is back on the clipboard. `detail`: "4 lines", "Image"…
    case copiedAgain(detail: String)
    /// A terminal copy's format was fixed on the clipboard: what changed, one item per line.
    case formatFixed(changes: [String])
    case failed(String)
}

extension PluckReport {
    /// The app the capture came from, when the report knows it.
    var app: String? {
        switch self {
        case let .text(_, _, _, app), let .image(_, _, app): return app
        default: return nil
        }
    }
}

enum HUDButton: Equatable {
    case showText, fixScreenRecording, turnOnAccessibility, copyReadText, undoFormat

    var title: String {
        switch self {
        case .showText: return "Show text"
        case .fixScreenRecording: return "Fix it"
        case .turnOnAccessibility: return "Turn on"
        case .copyReadText: return "Copy read text"
        case .undoFormat: return "Undo"
        }
    }
}

struct HUDCard: Equatable {
    enum Icon: Equatable {
        case head(HenMood)
        case glyph(GlyphState)
        case tile(TileArt)
    }
    enum Tone: Equatable { case accent, warn, muted }

    var icon: Icon
    var eyebrow: String
    var tone: Tone = .accent
    var number: String?
    var sub: String?
    var button: HUDButton?
    /// A success card: the "Show the Plucked pop-up" setting can turn it off. Problems always show.
    var isSuccess = false
    /// A progress card stays until the result replaces it.
    var stays = false

    /// Successes and progress show only the hen (with the card's one button, if it has one): the hen
    /// popping up by the pointer is the sign it worked. Problems keep the card, since they need words.
    var compact: Bool { isSuccess || stays }
    /// The hen a compact pop-up shows: the card's own head, else happy (or plain while reading).
    var mood: HenMood {
        if case .head(let mood) = icon { return mood }
        return stays ? .normal : .happy
    }

    /// What the hen shouts in a compact pop-up.
    var shout: String { stays ? "Hmm…" : "Pluck!" }

    /// The hen alone: 0.9 s (its pop settles in about 0.7 s), then a 0.15 s hop away. A card: 1.5 s.
    /// 4 s when there's a button to reach.
    var duration: TimeInterval { button != nil ? 4 : compact ? 0.9 : 1.5 }

    static func card(for report: PluckReport) -> HUDCard {
        switch report {
        case .reading(let table):
            return HUDCard(icon: .glyph(.read), eyebrow: "Reading…", sub: table ? "Table found, getting cells" : nil, stays: true)
        case let .text(lines, exact, codeLike, app):
            let from = app.map { "From " + $0 }
            if exact {
                return HUDCard(icon: .head(.happy), eyebrow: "Plucked · ✓ exact", number: linesText(lines), sub: from, isSuccess: true)
            }
            if codeLike {
                return HUDCard(icon: .head(.up), eyebrow: "From pixels · check it", tone: .warn, number: linesText(lines),
                               sub: "Looks like code: l/1 and O/0 can swap", button: .showText, isSuccess: true)
            }
            return HUDCard(icon: .head(.happy), eyebrow: "Plucked", number: linesText(lines), sub: from, isSuccess: true)
        case let .table(rows, columns, markdown):
            return HUDCard(icon: .tile(.table), eyebrow: markdown ? "Table · Markdown" : "Table", number: "\(rows) × \(columns)",
                           sub: markdown ? "Pastes as a Markdown table" : "Pastes as cells in Numbers and Notes", isSuccess: true)
        case let .image(width, height, app):
            return HUDCard(icon: .tile(.image), eyebrow: "Plucked · image", number: "\(width) × \(height)",
                           sub: app.map { "From " + $0 }, isSuccess: true)
        case .noText:
            return HUDCard(icon: .head(.sleep), eyebrow: "Couldn’t find text", tone: .muted, number: "Try again",
                           sub: "Drag a bit wider, or zoom in first")
        case .noScreenAccess:
            return HUDCard(icon: .head(.normal), eyebrow: "Pluck can’t see the screen", tone: .warn,
                           sub: "Screen Recording is off", button: .fixScreenRecording)
        case .needsAccessibility:
            return HUDCard(icon: .head(.normal), eyebrow: "Exact text needs Accessibility", tone: .warn,
                           sub: "Turn it on to copy terminal text exactly", button: .turnOnAccessibility)
        case .exactUnavailable(let reason):
            return HUDCard(icon: .head(.up), eyebrow: "Couldn’t copy it exactly", tone: .warn, sub: reason, button: .copyReadText)
        case .copied(let accessibilityOff):
            return HUDCard(icon: .tile(.text), eyebrow: "Copied", number: "Press ⌘V",
                           sub: accessibilityOff ? "Pluck can paste for you with Accessibility" : "Pluck couldn’t paste into that app",
                           button: accessibilityOff ? .turnOnAccessibility : nil)
        case .copiedAgain(let detail):
            return HUDCard(icon: .head(.happy), eyebrow: "Copied again", number: detail, sub: "Ready to paste with ⌘V", isSuccess: true)
        case .formatFixed(let changes):
            return HUDCard(icon: .tile(.terminal), eyebrow: "Fixed the format", sub: changes.joined(separator: "\n"),
                           button: .undoFormat, isSuccess: true)
        case .failed(let message):
            return HUDCard(icon: .head(.sleep), eyebrow: "Something went wrong", tone: .muted, sub: message)
        }
    }
}

func linesText(_ count: Int) -> String { count == 1 ? "1 line" : "\(count) lines" }

/// Lines of copied text, not counting a trailing newline. Empty text has none.
func lineCount(_ text: String) -> Int {
    var lines = text.components(separatedBy: .newlines)
    while lines.last?.isEmpty == true { lines.removeLast() }
    return lines.count
}

/// Rows and columns of a TSV table (the widest row counts).
func tableSize(tsv: String) -> (rows: Int, columns: Int) {
    let rows = tsv.components(separatedBy: .newlines).filter { !$0.isEmpty }
    return (rows.count, rows.map { $0.components(separatedBy: "\t").count }.max() ?? 0)
}

/// "Just now", "5 min ago", "2 h ago", "Yesterday 18:40", "28 Nov" (and "28 Nov 2025" in another year).
func relativeTime(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
    let seconds = now.timeIntervalSince(date)
    if seconds < 60 { return "Just now" }
    if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
    if calendar.isDate(date, inSameDayAs: now) { return "\(Int(seconds / 3600)) h ago" }
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.locale = Locale(identifier: "en_GB")
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
        formatter.dateFormat = "HH:mm"
        return "Yesterday " + formatter.string(from: date)
    }
    formatter.dateFormat = calendar.component(.year, from: date) == calendar.component(.year, from: now) ? "d MMM" : "d MMM yyyy"
    return formatter.string(from: date)
}

/// Where the pop-up goes (Cocoa coordinates): by the pointer, below and to the right of it, so it
/// doesn't sit on the selection the pointer just finished dragging. Tries the other corners when it
/// would leave the screen or cover `avoid`, and is always kept on screen.
func hudOrigin(size: CGSize, pointer: CGPoint, visible: CGRect, avoid: CGRect? = nil, gap: CGFloat = 14) -> CGPoint {
    let candidates = [
        CGPoint(x: pointer.x + gap, y: pointer.y - gap - size.height),  // below right
        CGPoint(x: pointer.x - gap - size.width, y: pointer.y - gap - size.height),  // below left
        CGPoint(x: pointer.x + gap, y: pointer.y + gap),  // above right
        CGPoint(x: pointer.x - gap - size.width, y: pointer.y + gap)  // above left
    ]
    func fits(_ origin: CGPoint) -> Bool {
        let frame = CGRect(origin: origin, size: size)
        return visible.contains(frame) && !(avoid.map { frame.intersects($0) } ?? false)
    }
    func clamp(_ origin: CGPoint) -> CGPoint {
        CGPoint(x: min(max(origin.x, visible.minX), visible.maxX - size.width),
                y: min(max(origin.y, visible.minY), visible.maxY - size.height))
    }
    if let good = candidates.first(where: fits) { return good }
    // Covering the selection beats leaving the screen.
    if let onScreen = candidates.first(where: { visible.contains(CGRect(origin: $0, size: size)) }) { return onScreen }
    return clamp(candidates[0])
}

/// A Quartz (top-left origin) global rect, as screencapture reports it, in Cocoa coordinates.
func cocoaRect(fromQuartz rect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
    CGRect(x: rect.minX, y: primaryScreenHeight - rect.maxY, width: rect.width, height: rect.height)
}

// MARK: - Last plucked

/// The panel's "last plucked" card, from the newest history entry (its source app and, when Pluck
/// made it, how: exact or from pixels).
struct LastCard: Equatable {
    enum Badge: Equatable { case exact, pixels }
    var eyebrow: String
    var detail: String
    var preview: String
    var badge: Badge?
    var canPaste: Bool

    static func make(entry: ClipEntry, now: Date, calendar: Calendar = .current) -> LastCard {
        var eyebrow = relativeTime(entry.date, now: now, calendar: calendar)
        if let app = entry.source?.name { eyebrow += " · " + app }
        var detail: String
        switch entry.kind {
        case .text: detail = entry.isTable ? "Table" : "Text · " + linesText(max(1, entry.capture?.lines ?? lineCount(entry.preview)))
        case .image: detail = "Image"
        case .files:
            let count = entry.preview.components(separatedBy: .newlines).filter { !$0.isEmpty }.count
            detail = count > 1 ? "\(count) files" : "File"
        case .tooBig: detail = "Too big to keep"
        }
        var badge: Badge?
        if let exact = entry.capture?.exact {
            detail += exact ? " · exact" : " · from pixels"
            badge = exact ? .exact : .pixels
        }
        let preview = entry.kind == .tooBig ? "This copy was too big to keep, so it can’t be pasted again." : panelPreview(entry.preview)
        return LastCard(eyebrow: eyebrow, detail: detail, preview: preview, badge: badge, canPaste: entry.kind != .tooBig)
    }
}

/// The short size of a copy: "4 lines", "5 × 3" (a table), "1280 × 720" (an image), "2 files".
func entrySummary(_ entry: ClipEntry) -> String {
    switch entry.kind {
    case .text:
        if entry.isTable {
            if let rows = entry.capture?.rows, let columns = entry.capture?.columns { return "\(rows) × \(columns)" }
            let size = tableSize(tsv: entry.preview)
            return "\(size.rows) × \(size.columns)"
        }
        return linesText(max(1, entry.capture?.lines ?? lineCount(entry.preview)))
    case .image:
        if let width = entry.capture?.width, let height = entry.capture?.height { return "\(width) × \(height)" }
        return "Image"
    case .files:
        let count = entry.preview.components(separatedBy: .newlines).filter { !$0.isEmpty }.count
        return count > 1 ? "\(count) files" : "1 file"
    case .tooBig: return "Too big"
    }
}

/// A preview that reads as one paragraph: line breaks and runs of spaces become single spaces, and a
/// long text is cut at a word near `limit` characters with one "…" (never "regions.…"), so the
/// panel's three lines rarely need SwiftUI's own truncation.
func panelPreview(_ text: String, limit: Int = 130) -> String {
    let words = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
    var flat = words.joined(separator: " ")
    guard flat.count > limit else { return flat }
    flat = String(flat.prefix(limit))
    if let space = flat.lastIndex(of: " "), flat.distance(from: flat.startIndex, to: space) > limit / 2 {
        flat = String(flat[..<space])
    }
    while let last = flat.last, last.isWhitespace || ".,;:…-–—".contains(last) { flat.removeLast() }
    return flat + "…"
}

/// Copies saved today (for the panel's History row).
func todayCount(_ entries: [ClipEntry], now: Date, calendar: Calendar = .current) -> Int {
    entries.filter { calendar.isDate($0.date, inSameDayAs: now) }.count
}

// MARK: - Sounds

/// A capture sound: a recording shipped in the bundle's Resources/Sounds (Bawk, Bawk Bawk, Cluck
/// Cluck, Feather, Wing Flap: CC0 recordings from Freesound, see Resources/Sounds/CREDITS.md),
/// offered only when its file is there; one of macOS's own (Pop, Tink, Bottle, Morse, Purr, in
/// /System/Library/Sounds since long before macOS 14); or one of its camera sounds (Camera, Shutter:
/// the files its own screenshots play, read from where macOS keeps them, never copied into Pluck).
/// `rawValue` is what UserDefaults keeps.
struct PluckSound: Hashable, Identifiable {
    let rawValue: String
    /// The file it plays (a camera sound or one shipped with Pluck); nil for a macOS sound played by name.
    let url: URL?

    static let pop = PluckSound(rawValue: "pop", url: nil)
    static let builtIn: [PluckSound] = ["pop", "tink", "bottle", "morse", "purr"].map { PluckSound(rawValue: $0, url: nil) }

    /// Where macOS keeps its screenshot and camera sounds.
    static let systemSoundsFolder = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system",
                                        isDirectory: true)
    /// The camera sounds' names and files: Camera is the sound of macOS's own screenshots.
    /// (macOS's Grab.aif is the same file as Shutter.aif, so it isn't offered twice.)
    static let cameraFiles: [(name: String, file: String)] = [("camera", "Screen Capture.aif"), ("shutter", "Shutter.aif")]
    /// Names an earlier build offered, and the sound each now reads as.
    static let renamed: [String: String] = ["grab": "shutter"]

    /// Camera and Shutter, read from `folder`. Offered even when a file is missing: it plays Pop then.
    static func cameras(in folder: URL = systemSoundsFolder) -> [PluckSound] {
        cameraFiles.map { PluckSound(rawValue: $0.name, url: folder.appendingPathComponent($0.file)) }
    }

    static let cameraSounds: [PluckSound] = cameras()
    /// The image captures' sound unless chosen.
    static let camera = cameraSounds[0]
    static let bundledTypes: Set<String> = ["caf", "aiff", "aif", "wav", "m4a"]

    /// The copy sound unless chosen: the shipped Bawk, or Pop in a build without it.
    static let bawkName = "bawk"
    /// Shipped recordings are mastered louder than macOS's sounds (about −23 LUFS against Pop's −29),
    /// so they play at this volume to sit roughly level with Pop.
    static let shippedVolume: Float = 0.6

    var id: String { rawValue }
    /// The name in the menus: each hyphen-separated word capitalized (bawk-bawk is Bawk Bawk).
    var title: String {
        rawValue.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// Sound files in `folder` (Resources/Sounds), by name, skipping any that share a macOS sound's
    /// name or an old one's (`renamed`: a stored Grab reads as Shutter, so a Grab file couldn't be kept).
    static func bundled(in folder: URL?) -> [PluckSound] {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        let taken = Set(builtIn.map(\.rawValue) + cameraFiles.map(\.name) + renamed.keys)
        return files.filter { bundledTypes.contains($0.pathExtension.lowercased()) }
            .map { PluckSound(rawValue: $0.deletingPathExtension().lastPathComponent.lowercased(), url: $0) }
            .filter { !taken.contains($0.rawValue) }
            .sorted { $0.rawValue < $1.rawValue }
    }

    /// Where the bundle keeps the sounds shipped with Pluck.
    static let shippedFolder = Bundle.main.resourceURL?.appendingPathComponent("Sounds", isDirectory: true)
    /// Sounds shipped with Pluck (none unless Resources/Sounds has some).
    static let shipped: [PluckSound] = bundled(in: shippedFolder)

    /// What the copy sound's menu offers: the shipped recordings, then macOS's sounds, then its camera sounds.
    static func copyMenu(shipped: [PluckSound]) -> [PluckSound] { shipped + builtIn + cameraSounds }
    /// What the image capture sound's menu offers: the shipped recordings, then the camera sounds, then macOS's.
    static func imageMenu(shipped: [PluckSound]) -> [PluckSound] { shipped + cameraSounds + builtIn }
    /// The copy sound unless chosen: Bawk when it's shipped, else Pop.
    static func defaultCopySound(in offered: [PluckSound]) -> PluckSound {
        offered.first { $0.rawValue == bawkName } ?? .pop
    }

    static let available: [PluckSound] = copyMenu(shipped: shipped)
    static let forImages: [PluckSound] = imageMenu(shipped: shipped)
    /// The copy sound unless chosen (Bawk in a built app).
    static let copyDefault: PluckSound = defaultCopySound(in: available)
    /// Whether this is a recording shipped with Pluck (played at `shippedVolume`), not one of macOS's.
    var isShipped: Bool { url != nil && !Self.cameraFiles.contains { $0.name == rawValue } }

    /// The offered sound stored as `rawValue` (an old name reads as its new one: Grab as Shutter);
    /// nil for one no longer offered.
    init?(rawValue: String, from offered: [PluckSound] = PluckSound.available) {
        let name = Self.renamed[rawValue] ?? rawValue
        guard let match = offered.first(where: { $0.rawValue == name }) else { return nil }
        self = match
    }

    private init(rawValue: String, url: URL?) {
        self.rawValue = rawValue
        self.url = url
    }

    /// Loaded once each and kept: an NSSound stops when it's released.
    private static var loaded: [String: NSSound] = [:]

    /// The sound to play: a file's (by reference, so macOS's own files aren't copied), else the macOS
    /// sound by name; Pop when the file is missing or unreadable.
    func makeSound() -> NSSound? {
        if let url {
            guard FileManager.default.fileExists(atPath: url.path), let sound = NSSound(contentsOf: url, byReference: true) else { return NSSound(named: "Pop") }
            if isShipped { sound.volume = Self.shippedVolume }
            return sound
        }
        return NSSound(named: title) ?? NSSound(named: "Pop")
    }

    func play() {
        let sound: NSSound?
        if let hit = Self.loaded[rawValue] {
            sound = hit
        } else {
            sound = makeSound()
            Self.loaded[rawValue] = sound
        }
        sound?.stop()
        sound?.play()
    }
}

// MARK: - General settings

/// Settings → General → Appearance: Pluck's windows follow macOS (System), or stay Light or Dark.
/// The menu bar icon always follows the real menu bar.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// What NSApp.appearance gets: nil follows macOS.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    /// Every Pluck window (panel, History, Settings, pop-ups, welcome) takes it from the app. The
    /// status item's window keeps the menu bar's own appearance whatever the app's is.
    func apply(to app: NSApplication = .shared) {
        app.appearance = nsAppearance
    }
}

/// General settings, in UserDefaults so the Settings window (part B) binds to the same keys.
final class GeneralSettings {
    enum Key {
        static let showPluckedPopup = "showPluckedPopup"
        static let playSound = "playSound"
        static let fixTerminalCopies = "fixTerminalCopies"
        static let exactTextSwitches = "exactTextSwitches"
        static let keepAccuracyLog = "keepAccuracyLog"
        static let accuracyLogDays = "accuracyLogDays"
        static let accuracyLogMB = "accuracyLogMB"
        static let menuBarIcon = "menuBarIcon"
        static let sound = "sound"
        static let imageSound = "imageSound"
        static let appearance = "appearance"
    }

    static let standard = GeneralSettings()
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The success pop-up after a capture. On unless turned off. Problem pop-ups always show.
    var showPluckedPopup: Bool {
        get { defaults.object(forKey: Key.showPluckedPopup) == nil ? true : defaults.bool(forKey: Key.showPluckedPopup) }
        set { defaults.set(newValue, forKey: Key.showPluckedPopup) }
    }

    /// Copies from a terminal get their wrapped lines joined and Claude Code's marks removed. On unless turned off.
    var fixTerminalCopies: Bool {
        get { defaults.object(forKey: Key.fixTerminalCopies) == nil ? true : defaults.bool(forKey: Key.fixTerminalCopies) }
        set { defaults.set(newValue, forKey: Key.fixTerminalCopies) }
    }

    /// Slack, Discord and Notion get their accessibility switched on (once per launch, the first
    /// time ⌥C is used over them) so Pluck can read their own text. On unless turned off.
    var exactTextSwitches: Bool {
        get { defaults.object(forKey: Key.exactTextSwitches) == nil ? true : defaults.bool(forKey: Key.exactTextSwitches) }
        set { defaults.set(newValue, forKey: Key.exactTextSwitches) }
    }

    /// Each ⌥C's capture and readings kept in a local folder (AccuracyLog). Off unless turned on.
    var keepAccuracyLog: Bool {
        get { defaults.bool(forKey: Key.keepAccuracyLog) }
        set { defaults.set(newValue, forKey: Key.keepAccuracyLog) }
    }

    /// How long the accuracy log keeps captures, in days (today counts as one). 14 unless set.
    var accuracyLogDays: Int {
        get { defaults.integer(forKey: Key.accuracyLogDays) > 0 ? defaults.integer(forKey: Key.accuracyLogDays) : 14 }
        set { defaults.set(newValue, forKey: Key.accuracyLogDays) }
    }

    /// The most space the accuracy log takes, in MB; the oldest captures go first. 200 unless set.
    var accuracyLogMB: Int {
        get { defaults.integer(forKey: Key.accuracyLogMB) > 0 ? defaults.integer(forKey: Key.accuracyLogMB) : 200 }
        set { defaults.set(newValue, forKey: Key.accuracyLogMB) }
    }

    /// Which hen the menu bar shows. Face unless chosen; anything unknown reads as Face.
    var menuBarIcon: MenuBarIcon {
        get { defaults.string(forKey: Key.menuBarIcon).flatMap(MenuBarIcon.init(rawValue:)) ?? .face }
        set { defaults.set(newValue.rawValue, forKey: Key.menuBarIcon) }
    }

    /// Which sound a successful copy plays (when `playSound` is on). Bawk unless chosen (a stored
    /// choice, Pop included, is kept); a sound no longer offered reads as Bawk.
    var sound: PluckSound {
        get { defaults.string(forKey: Key.sound).flatMap { PluckSound(rawValue: $0) } ?? .copyDefault }
        set { defaults.set(newValue.rawValue, forKey: Key.sound) }
    }

    /// Which sound a successful image capture (area, window, full screen) plays (when `playSound` is
    /// on). Camera unless chosen; a sound no longer offered reads as Camera.
    var imageSound: PluckSound {
        get { defaults.string(forKey: Key.imageSound).flatMap { PluckSound(rawValue: $0) } ?? .camera }
        set { defaults.set(newValue.rawValue, forKey: Key.imageSound) }
    }

    /// A sound with the hen on a successful capture: `sound` for text, `imageSound` for images. On unless turned off.
    var playSound: Bool {
        get { defaults.object(forKey: Key.playSound) == nil ? true : defaults.bool(forKey: Key.playSound) }
        set { defaults.set(newValue, forKey: Key.playSound) }
    }

    /// Light, Dark or System (follow macOS). System unless chosen; anything unknown reads as System.
    var appearance: AppAppearance {
        get { defaults.string(forKey: Key.appearance).flatMap(AppAppearance.init(rawValue:)) ?? .system }
        set { defaults.set(newValue.rawValue, forKey: Key.appearance) }
    }
}

import AppKit

// Pop-up card choice, panel text, relative times, pop-up placement and the General settings.
// No windows, no pasteboard, no real defaults.

@main enum FeedbackTests {
    static func main() {
        cards()
        counting()
        times()
        placement()
        lastCard()
        settings()
        print("Feedback tests passed")
    }

    static func cards() {
        let exact = HUDCard.card(for: .text(lines: 4, exact: true, codeLike: false, app: "Safari"))
        precondition(exact.eyebrow == "Plucked · ✓ exact" && exact.number == "4 lines" && exact.sub == "From Safari")
        precondition(exact.icon == .head(.happy) && exact.button == nil && exact.isSuccess && exact.duration == 0.9)
        precondition(exact.compact && exact.mood == .happy, "a success is just the hen")

        // Exact text is trusted even when it looks like code.
        precondition(HUDCard.card(for: .text(lines: 2, exact: true, codeLike: true, app: nil)).button == nil)
        precondition(HUDCard.card(for: .text(lines: 1, exact: true, codeLike: false, app: nil)).sub == nil)

        let pixels = HUDCard.card(for: .text(lines: 12, exact: false, codeLike: true, app: "Terminal"))
        precondition(pixels.eyebrow == "From pixels · check it" && pixels.tone == .warn && pixels.number == "12 lines")
        precondition(pixels.button == .showText && pixels.duration == 4 && pixels.isSuccess)
        precondition(pixels.compact && pixels.mood == .up, "the hen looks up, with its Show text button")
        precondition(HUDCard.card(for: .table(rows: 2, columns: 2, markdown: false)).mood == .happy, "tables get the happy hen too")
        let readingPop = HUDCard.card(for: .reading(table: false))
        precondition(readingPop.compact && readingPop.mood == .normal)
        precondition(exact.shout == "Pluck!" && readingPop.shout == "Hmm…")
        for problem in [PluckReport.noText, .noScreenAccess, .needsAccessibility, .failed("x"), .exactUnavailable(reason: "x"), .copied(accessibilityOff: true)] {
            precondition(!HUDCard.card(for: problem).compact, "problems keep the card: they need words")
        }
        precondition(HUDCard.card(for: .noText).duration == 1.5)
        precondition(HUDCard.card(for: .formatFixed(changes: ["x"])).compact, "a format fix is the hen with Undo")
        precondition(HUDWindowContent.room(for: exact) == 16 && HUDWindowContent.room(for: HUDCard.card(for: .noText)) == 28)

        let prose = HUDCard.card(for: .text(lines: 1, exact: false, codeLike: false, app: "Preview"))
        precondition(prose.eyebrow == "Plucked" && prose.number == "1 line" && prose.button == nil)

        let table = HUDCard.card(for: .table(rows: 5, columns: 3, markdown: false))
        precondition(table.eyebrow == "Table" && table.number == "5 × 3" && table.sub == "Pastes as cells in Numbers and Notes")
        precondition(table.icon == .tile(.table))
        precondition(HUDCard.card(for: .table(rows: 2, columns: 2, markdown: true)).eyebrow == "Table · Markdown")

        let none = HUDCard.card(for: .noText)
        precondition(none.eyebrow == "Couldn’t find text" && none.number == "Try again" && !none.isSuccess && none.tone == .muted)

        let screen = HUDCard.card(for: .noScreenAccess)
        precondition(screen.button == .fixScreenRecording && screen.sub == "Screen Recording is off" && !screen.isSuccess)
        precondition(screen.button?.title == "Fix it")

        let copied = HUDCard.card(for: .copied(accessibilityOff: true))
        precondition(copied.number == "Press ⌘V" && copied.button == .turnOnAccessibility && copied.button?.title == "Turn on")
        precondition(!copied.isSuccess, "the paste fallback always shows")
        precondition(HUDCard.card(for: .copied(accessibilityOff: false)).button == nil)

        let reading = HUDCard.card(for: .reading(table: true))
        precondition(reading.stays && reading.sub == "Table found, getting cells" && reading.icon == .glyph(.read))
        precondition(HUDCard.card(for: .reading(table: false)).sub == nil)

        precondition(HUDCard.card(for: .exactUnavailable(reason: "x")).button == .copyReadText)
        precondition(HUDCard.card(for: .needsAccessibility).button == .turnOnAccessibility)
        precondition(HUDCard.card(for: .image(width: 10, height: 20, app: nil)).number == "10 × 20")

        precondition(PluckReport.text(lines: 1, exact: true, codeLike: false, app: "Notes").app == "Notes")
        precondition(PluckReport.image(width: 1, height: 1, app: "Safari").app == "Safari")
        precondition(PluckReport.noText.app == nil)
    }

    static func counting() {
        precondition(lineCount("") == 0)
        precondition(lineCount("one") == 1)
        precondition(lineCount("one\ntwo\n") == 2, "a trailing newline isn't a line")
        precondition(lineCount("one\n\nthree") == 3, "blank lines inside count")
        precondition(lineCount("a\r\nb") == 2 || lineCount("a\r\nb") == 3)
        let size = tableSize(tsv: "a\tb\tc\n1\t2\n3\t4\t5\n")
        precondition(size.rows == 3 && size.columns == 3)
        precondition(tableSize(tsv: "").rows == 0 && tableSize(tsv: "").columns == 0)
        precondition(linesText(1) == "1 line" && linesText(0) == "0 lines")
    }

    static func times() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 13, minute: 5))!
        func ago(_ seconds: TimeInterval) -> String { relativeTime(now.addingTimeInterval(-seconds), now: now, calendar: calendar) }
        precondition(ago(0) == "Just now" && ago(59) == "Just now")
        precondition(ago(60) == "1 min ago" && ago(14 * 60 + 30) == "14 min ago")
        precondition(ago(3600) == "1 h ago" && ago(2 * 3600 + 59 * 60) == "2 h ago")
        precondition(ago(13 * 3600) == "13 h ago", "00:05 is still today")
        let yesterday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 18, minute: 40))!
        precondition(relativeTime(yesterday, now: now, calendar: calendar) == "Yesterday 18:40")
        let late = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 23, minute: 50))!
        precondition(relativeTime(late, now: now, calendar: calendar) == "Yesterday 23:50", "over an hour but not today")
        let older = calendar.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 9))!
        precondition(relativeTime(older, now: now, calendar: calendar) == "28 Nov")
        let lastYear = calendar.date(from: DateComponents(year: 2025, month: 11, day: 28, hour: 9))!
        precondition(relativeTime(lastYear, now: now, calendar: calendar) == "28 Nov 2025")
        // A clock set back: treat a future date as now.
        precondition(ago(-30) == "Just now")
    }

    static func placement() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
        let size = CGSize(width: 250, height: 90)
        // Room everywhere: below right of the pointer.
        let origin = hudOrigin(size: size, pointer: CGPoint(x: 600, y: 500), visible: screen)
        precondition(origin == CGPoint(x: 614, y: 396))
        // Right edge: flips left.
        let right = hudOrigin(size: size, pointer: CGPoint(x: 1400, y: 500), visible: screen)
        precondition(right.x == 1400 - 14 - 250 && right.y == 396)
        // Bottom edge: flips above.
        let bottom = hudOrigin(size: size, pointer: CGPoint(x: 600, y: 40), visible: screen)
        precondition(bottom == CGPoint(x: 614, y: 54))
        // The selection below and right of the pointer (dragged up-left): go where it isn't.
        let selection = CGRect(x: 590, y: 300, width: 400, height: 210)
        let avoided = hudOrigin(size: size, pointer: CGPoint(x: 600, y: 500), visible: screen, avoid: selection)
        precondition(!CGRect(origin: avoided, size: size).intersects(selection))
        precondition(screen.contains(CGRect(origin: avoided, size: size)))
        // Nowhere fits: stays on screen.
        let tiny = CGRect(x: 0, y: 0, width: 300, height: 100)
        let clamped = hudOrigin(size: size, pointer: CGPoint(x: 150, y: 50), visible: tiny)
        precondition(tiny.contains(CGRect(origin: clamped, size: size)))
        // Second screen to the left of the main one (negative x).
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let onLeft = hudOrigin(size: size, pointer: CGPoint(x: -20, y: 600), visible: left)
        precondition(left.contains(CGRect(origin: onLeft, size: size)))

        let quartz = CGRect(x: 100, y: 50, width: 200, height: 80)
        precondition(cocoaRect(fromQuartz: quartz, primaryScreenHeight: 900) == CGRect(x: 100, y: 770, width: 200, height: 80))
    }

    static func lastCard() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let text = "The quarterly report\nNorth\nSouth\nWest"
        func entry(_ preview: String = text, source: ClipSource? = nil, capture: CaptureInfo? = nil) -> ClipEntry {
            ClipEntry(date: now.addingTimeInterval(-10), kind: .text, preview: preview, key: "k1", byteCount: 10,
                      types: [["public.utf8-plain-text"]], inlineItems: nil, source: source, capture: capture)
        }
        let mine = LastCard.make(entry: entry(source: ClipSource(bundleID: "com.apple.Safari", name: "Safari"),
                                              capture: CaptureInfo(mode: .text, exact: true, lines: 4)), now: now)
        precondition(mine.eyebrow == "Just now · Safari" && mine.detail == "Text · 4 lines · exact" && mine.badge == .exact)
        precondition(mine.canPaste && mine.preview == "The quarterly report North South West", "line breaks read as spaces")
        let pixels = LastCard.make(entry: entry(capture: CaptureInfo(mode: .text, exact: false)), now: now)
        precondition(pixels.eyebrow == "Just now" && pixels.detail == "Text · 4 lines · from pixels" && pixels.badge == .pixels)
        // Another app's copy: its app, no exactness.
        let other = LastCard.make(entry: entry(source: ClipSource(bundleID: "com.apple.Notes", name: "Notes")), now: now)
        precondition(other.eyebrow == "Just now · Notes" && other.detail == "Text · 4 lines" && other.badge == nil)
        // An entry from an older build: no source, no capture.
        let old = LastCard.make(entry: entry(), now: now)
        precondition(old.eyebrow == "Just now" && old.badge == nil)
        let image = ClipEntry(date: now.addingTimeInterval(-600), kind: .image, preview: "Image", key: "k2", byteCount: 10,
                              types: [["public.png"]], inlineItems: nil, source: ClipSource(bundleID: nil, name: "Safari"),
                              capture: CaptureInfo(mode: .image, exact: nil, width: 10, height: 10))
        let imageCard = LastCard.make(entry: image, now: now)
        precondition(imageCard.eyebrow == "10 min ago · Safari" && imageCard.detail == "Image" && imageCard.badge == nil)
        let big = ClipStore.placeholder(types: ["public.png"], size: 1 << 30, date: now)
        precondition(!LastCard.make(entry: big, now: now).canPaste)
        let table = ClipEntry(date: now, kind: .text, preview: "a b", key: "k3", byteCount: 3,
                              types: [["public.utf8-plain-text", tabularType.rawValue]], inlineItems: nil)
        precondition(LastCard.make(entry: table, now: now).detail == "Table")

        // Long previews: one ellipsis, never after a full stop.
        let long = "The quarterly report shows revenue grew 18% while costs stayed flat across all three regions.\nNorth: 21%\nSouth: 16%\nWest: 17%"
        let cut = panelPreview(long, limit: 94)
        precondition(cut == "The quarterly report shows revenue grew 18% while costs stayed flat across all three regions…", cut)
        precondition(!panelPreview(String(repeating: "word. ", count: 60)).contains(".…"))
        precondition(panelPreview("  a \n\n b  ") == "a b")
        precondition(panelPreview(String(repeating: "x", count: 300)).count == 131, "no space: cut at the limit")

        let again = HUDCard.card(for: .copiedAgain(detail: "4 lines"))
        precondition(again.eyebrow == "Copied again" && again.number == "4 lines" && again.isSuccess && again.button == nil)

        let fixed = HUDCard.card(for: .formatFixed(changes: ["Joined 6 wrapped lines", "Table as Markdown"]))
        precondition(fixed.eyebrow == "Fixed the format" && fixed.sub == "Joined 6 wrapped lines\nTable as Markdown")
        precondition(fixed.button == .undoFormat && HUDButton.undoFormat.title == "Undo" && fixed.isSuccess && fixed.duration == 4,
                     "a success card (the pop-up setting can hide it) with Undo, up long enough to reach")
        let generalSuite = "FeedbackTests-fix-" + UUID().uuidString
        let generalSettings = GeneralSettings(defaults: UserDefaults(suiteName: generalSuite)!)
        precondition(generalSettings.fixTerminalCopies, "fixing terminal copies is on by default")
        generalSettings.fixTerminalCopies = false
        precondition(!generalSettings.fixTerminalCopies)
        UserDefaults.standard.removePersistentDomain(forName: generalSuite)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let noon = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 12))!
        let entries = [noon, noon.addingTimeInterval(-3600 * 11), noon.addingTimeInterval(-3600 * 13)].map {
            ClipEntry(date: $0, kind: .text, preview: "x", key: UUID().uuidString, byteCount: 1, types: [], inlineItems: nil)
        }
        precondition(todayCount(entries, now: noon, calendar: calendar) == 2)
    }

    static func settings() {
        let suite = "PluckFeedbackTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let general = GeneralSettings(defaults: defaults)
        precondition(general.showPluckedPopup, "the pop-up is on by default")
        precondition(general.playSound, "the sound is on by default")
        general.showPluckedPopup = false
        general.playSound = false
        let reread = GeneralSettings(defaults: defaults)
        precondition(!reread.showPluckedPopup && !reread.playSound)

        // Appearance: System unless chosen, kept under "appearance", anything unknown reads as System.
        precondition(defaults.string(forKey: "appearance") == nil && reread.appearance == .system, "System when never chosen")
        precondition(AppAppearance.system.nsAppearance == nil, "System follows macOS")
        precondition(AppAppearance.light.nsAppearance?.name == .aqua && AppAppearance.dark.nsAppearance?.name == .darkAqua)
        for choice in AppAppearance.allCases {
            reread.appearance = choice
            precondition(defaults.string(forKey: "appearance") == choice.rawValue && GeneralSettings(defaults: defaults).appearance == choice, "\(choice) is kept")
        }
        for unknown in ["", "auto", "Dark", "midnight"] {
            defaults.set(unknown, forKey: "appearance")
            precondition(GeneralSettings(defaults: defaults).appearance == .system, "\(unknown) reads as System")
        }
        defaults.set(3, forKey: "appearance")
        precondition(GeneralSettings(defaults: defaults).appearance == .system, "a non-string reads as System")
        defaults.removeObject(forKey: "appearance")

        // The sound: the default unless chosen (Bawk where it's shipped, Pop in this test binary,
        // which ships none), kept under "sound", anything not offered reads as the default.
        precondition(defaults.string(forKey: "sound") == nil && reread.sound == .copyDefault, "the default when never chosen")
        precondition(PluckSound.shipped.isEmpty && PluckSound.copyDefault == .pop, "a build without sounds falls back to Pop")
        reread.sound = PluckSound(rawValue: "tink")!
        precondition(GeneralSettings(defaults: defaults).sound.rawValue == "tink" && defaults.string(forKey: "sound") == "tink")
        reread.sound = .pop
        precondition(defaults.string(forKey: "sound") == "pop" && GeneralSettings(defaults: defaults).sound == .pop, "a stored Pop is kept")
        for gone in ["cluck", "pluck", "peck", "moo", ""] {
            defaults.set(gone, forKey: "sound")
            precondition(GeneralSettings(defaults: defaults).sound == .copyDefault, "\(gone) is not offered: the default")
        }
        precondition(PluckSound.builtIn.map(\.title) == ["Pop", "Tink", "Bottle", "Morse", "Purr"])
        for sound in PluckSound.builtIn {
            precondition(sound.url == nil && NSSound(named: sound.title) != nil, "\(sound.title) is a macOS sound")
        }
        // Bundled sounds: listed when a file is there, not otherwise, never shadowing a macOS name.
        precondition(PluckSound.bundled(in: nil).isEmpty)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PluckSounds-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        precondition(PluckSound.bundled(in: folder).isEmpty, "an empty folder offers nothing")
        for name in ["Hen.caf", "pop.aiff", "notes.txt"] { FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data()) }
        let found = PluckSound.bundled(in: folder)
        precondition(found.map(\.rawValue) == ["hen"] && found[0].url?.lastPathComponent == "Hen.caf", "\(found.map(\.rawValue))")
        let offered = PluckSound.builtIn + found
        precondition(PluckSound(rawValue: "hen", from: offered)?.url != nil && PluckSound(rawValue: "hen") == nil, "listed only where shipped")
        shippedSounds()
        imageSound()
    }

    /// The five recordings in Resources/Sounds (test.sh runs from the repo root): found, named,
    /// listed first in both menus, Bawk the copy default, played quieter than macOS's own sounds.
    static func shippedSounds() {
        let shipped = PluckSound.bundled(in: URL(fileURLWithPath: "Resources/Sounds", isDirectory: true))
        precondition(shipped.map(\.rawValue) == ["bawk", "bawk-bawk", "cluck-cluck", "feather", "wing-flap"], "\(shipped.map(\.rawValue))")
        precondition(shipped.map(\.title) == ["Bawk", "Bawk Bawk", "Cluck Cluck", "Feather", "Wing Flap"], "\(shipped.map(\.title))")
        precondition(shipped.allSatisfy { $0.url?.pathExtension == "caf" && $0.isShipped }, "CREDITS.md isn't a sound")
        precondition(!PluckSound.pop.isShipped && !PluckSound.camera.isShipped, "macOS's own sounds aren't")

        let copyMenu = PluckSound.copyMenu(shipped: shipped)
        let imageMenu = PluckSound.imageMenu(shipped: shipped)
        precondition(copyMenu.map(\.rawValue) == shipped.map(\.rawValue) + ["pop", "tink", "bottle", "morse", "purr", "camera", "shutter"])
        precondition(imageMenu.map(\.rawValue) == shipped.map(\.rawValue) + ["camera", "shutter", "pop", "tink", "bottle", "morse", "purr"])
        let bawk = PluckSound.defaultCopySound(in: copyMenu)
        precondition(bawk.rawValue == "bawk" && bawk.title == "Bawk" && bawk.url?.lastPathComponent == "bawk.caf", "the copy default is Bawk")
        precondition(PluckSound.defaultCopySound(in: PluckSound.builtIn) == .pop, "Pop without Bawk")
        precondition(PluckSound(rawValue: "wing-flap", from: imageMenu)?.title == "Wing Flap", "images offer the recordings too")
        precondition(PluckSound(rawValue: "peck", from: copyMenu) == nil, "the rejected peck isn't shipped")

        // Each file loads, and plays at the shipped volume; Pop stays at full volume.
        for sound in shipped {
            guard let loaded = sound.makeSound() else { preconditionFailure("\(sound.title) loads") }
            precondition(loaded.name != "Pop" && abs(loaded.volume - PluckSound.shippedVolume) < 0.001, "\(sound.title) plays at \(loaded.volume)")
            precondition(loaded.duration > 0.3 && loaded.duration < 1, "\(sound.title) is short: \(loaded.duration) s")
        }
        precondition(PluckSound.pop.makeSound().map { $0.volume == 1 } ?? false, "Pop at full volume")
    }

    /// Image captures' own sound: Camera unless chosen, kept under "imageSound", apart from the text sound.
    static func imageSound() {
        let suite = "PluckFeedbackTests-image-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let general = GeneralSettings(defaults: defaults)
        precondition(general.sound == .copyDefault && general.imageSound == .camera, "copies the copy default, images Camera by default")
        precondition(PluckSound.camera.rawValue == "camera" && PluckSound.camera != PluckSound.pop)

        general.imageSound = PluckSound(rawValue: "shutter")!
        let reread = GeneralSettings(defaults: defaults)
        precondition(reread.imageSound.rawValue == "shutter" && defaults.string(forKey: "imageSound") == "shutter", "kept")
        precondition(reread.sound == .copyDefault && defaults.string(forKey: "sound") == nil, "the text sound is its own")
        reread.imageSound = .pop
        reread.sound = PluckSound(rawValue: "shutter")!
        precondition(GeneralSettings(defaults: defaults).imageSound == .pop && GeneralSettings(defaults: defaults).sound.rawValue == "shutter",
                     "each picker offers the other's sounds")
        // Grab was the same file as Shutter: a stored Grab reads as Shutter, for either sound.
        defaults.set("grab", forKey: "sound")
        defaults.set("grab", forKey: "imageSound")
        let old = GeneralSettings(defaults: defaults)
        precondition(old.sound == PluckSound(rawValue: "shutter")! && old.imageSound.rawValue == "shutter", "grab reads as shutter")
        precondition(PluckSound(rawValue: "grab", from: PluckSound.forImages)?.url?.lastPathComponent == "Shutter.aif")
        for gone in ["moo", "cluck", ""] {
            defaults.set(gone, forKey: "imageSound")
            precondition(GeneralSettings(defaults: defaults).imageSound == .camera, "\(gone) is not offered: Camera")
        }

        // Camera and Shutter are macOS's own files, read in place; Grab (a second copy of Shutter) isn't offered.
        precondition(PluckSound.cameraSounds.map(\.title) == ["Camera", "Shutter"])
        precondition(PluckSound.cameraSounds.map { $0.url?.lastPathComponent } == ["Screen Capture.aif", "Shutter.aif"])
        precondition(!(PluckSound.available + PluckSound.forImages).contains { $0.rawValue == "grab" }, "no Grab in either menu")
        precondition(PluckSound.cameraSounds.allSatisfy { $0.url?.deletingLastPathComponent().path == PluckSound.systemSoundsFolder.path })
        // The pickers with nothing shipped (this test binary): images list the camera sounds first, then
        // macOS's; copies list macOS's first. Shipped recordings go ahead of both (shippedSounds).
        precondition(PluckSound.forImages.map(\.rawValue) == ["camera", "shutter", "pop", "tink", "bottle", "morse", "purr"])
        precondition(PluckSound.available.map(\.rawValue) == ["pop", "tink", "bottle", "morse", "purr", "camera", "shutter"])
        // A missing file plays Pop.
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("PluckNoSounds-\(UUID().uuidString)", isDirectory: true)
        let missing = PluckSound.cameras(in: empty)
        precondition(missing.allSatisfy { $0.makeSound()?.name == "Pop" }, "a missing camera file falls back to Pop")
        // A shipped file can't take a camera sound's name.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PluckSounds-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        FileManager.default.createFile(atPath: folder.appendingPathComponent("Camera.caf").path, contents: Data())
        FileManager.default.createFile(atPath: folder.appendingPathComponent("Grab.caf").path, contents: Data())
        precondition(PluckSound.bundled(in: folder).isEmpty, "camera is taken, and grab (it reads as Shutter)")
        FileManager.default.createFile(atPath: folder.appendingPathComponent("Click.wav").path, contents: Data())
        precondition(PluckSound.bundled(in: folder).map(\.rawValue) == ["click"], "other shipped files still list")
    }
}

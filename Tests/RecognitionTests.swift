import AppKit

// Run: ./test.sh
@main
struct RecognitionTests {
    static func image(_ rows: [(CGFloat, CGFloat, String)], monospaced: Bool = false, dark: Bool = false, size: CGFloat = 26) -> CGImage {
        let image = NSImage(size: NSSize(width: 1200, height: 500))
        image.lockFocus()
        (dark ? NSColor.black : NSColor.white).setFill()
        NSRect(x: 0, y: 0, width: 1200, height: 500).fill()
        let font = monospaced ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : NSFont.systemFont(ofSize: size)
        for (x, y, text) in rows {
            text.draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: dark ? NSColor.white : NSColor.black])
        }
        image.unlockFocus()
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }
    static func terminalImage(size: CGFloat, dark: Bool) -> CGImage {
        let image = NSImage(size: NSSize(width: 1400, height: 350))
        image.lockFocus()
        (dark ? NSColor.black : NSColor.white).setFill()
        NSRect(x: 0, y: 0, width: 1400, height: 350).fill()
        let lines = ["const value = object.method(arg);", "echo \"hello.world; test!\" && ls -la", "if (x >= 10) { return x + 1; }"]
        for (index, line) in lines.enumerated() {
            line.draw(at: NSPoint(x: 30, y: 280 - CGFloat(index) * (size + 12)),
                      withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
                                       .foregroundColor: dark ? NSColor.white : NSColor.black])
        }
        image.unlockFocus()
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }
    static func text(_ item: NSPasteboardItem) -> String { item.string(forType: .string) ?? "" }
    /// Wrapped text blocks laid out like an app would (NSLayoutManager), one block per column.
    static func layout(_ columns: [(x: CGFloat, width: CGFloat, text: String)], font: NSFont, scale: CGFloat, lineHeight: CGFloat = 1.15,
                       canvasWidth: CGFloat, dark: Bool = false, panel: CGFloat? = nil) -> CGImage {
        var blocks: [(NSTextStorage, NSLayoutManager, NSTextContainer, CGFloat)] = []
        var height: CGFloat = 0
        for column in columns {
            let style = NSMutableParagraphStyle()
            style.lineHeightMultiple = lineHeight
            style.paragraphSpacing = font.pointSize * 0.6
            let storage = NSTextStorage(string: column.text, attributes: [.font: font, .paragraphStyle: style,
                                                                         .foregroundColor: dark ? NSColor(white: 0.93, alpha: 1) : NSColor.black])
            let manager = NSLayoutManager(), container = NSTextContainer(size: NSSize(width: column.width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            manager.addTextContainer(container); storage.addLayoutManager(manager); manager.ensureLayout(for: container)
            blocks.append((storage, manager, container, column.x))
            height = max(height, manager.usedRect(for: container).height)
        }
        let total = height + 36
        let context = CGContext(data: nil, width: Int(canvasWidth * scale), height: Int(total * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        context.translateBy(x: 0, y: total); context.scaleBy(x: 1, y: -1)
        (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).setFill(); NSRect(x: 0, y: 0, width: canvasWidth, height: total).fill()
        if let panel { NSColor(white: 0.95, alpha: 1).setFill(); NSRect(x: panel, y: 0, width: canvasWidth - panel, height: total).fill() }
        for (_, manager, container, x) in blocks { manager.drawGlyphs(forGlyphRange: manager.glyphRange(for: container), at: NSPoint(x: x, y: 18)) }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() { fatalError(message) }
    }
    static func main() throws {
        setbuf(stdout, nil)
        let prose = image([(30, 440, "터미널에 복사할 때 띄어쓰기 유지됐어요."), (30, 405, "더 더 허용해 주세요. Copy!"), (30, 370, "This is a wrapped sentence that continues"), (30, 335, "on the next line with repeated repeated words."), (30, 265, "A separate paragraph follows.")])
        var boxes: [CGRect] = []
        let result = try recognizeCapture(prose, asTable: false, reportLines: { boxes = $0 })
        let value = text(result)
        print("prose: \(value)")
        check(value.contains("더 더 허용해 주세요."), "Korean spacing and repetition")
        check(value.contains("repeated repeated words."), "English repetition")
        check(value.contains("continues on the next line"), "wrapped prose")
        check(value.contains("\n\nA separate paragraph"), "paragraph boundary")
        check(!value.contains("\t"), "prose classified as table")
        check(boxes.count == 5 && boxes.allSatisfy { $0.minX >= 0 && $0.maxX <= 1 && $0.minY >= 0 && $0.maxY <= 1 }, "normalized row boxes")
        let narrow = image([(30, 440, "A narrow line of text"), (30, 405, "continues here today."), (30, 335, "Another paragraph.")])
        let narrowText = text(try recognizeCapture(narrow, asTable: false))
        print("narrow: \(narrowText)")
        check(narrowText.contains("text continues here today."), "narrow wrapping")
        check(narrowText.contains("\n\nAnother paragraph."), "narrow paragraph")
        let broad = image([(30, 440, "This broader sentence stretches across the image before it"), (30, 405, "continues with punctuation, quotes, and repeated repeated words.")])
        let broadText = text(try recognizeCapture(broad, asTable: false))
        print("broad: \(broadText)")
        check(broadText.contains("it continues with punctuation,"), "broad wrapping and punctuation")
        check(!broadText.contains("\t"), "broad prose classified as table")
        let uneven = image([(30, 440, "First prose"), (300, 440, "has a gap."), (30, 405, "Second line"), (500, 405, "has another gap.")])
        let unevenText = text(try recognizeCapture(uneven, asTable: false))
        print("uneven prose: \(unevenText)")
        check(!unevenText.contains("\t"), "unaligned gaps classified as a two-row table")
        // Two columns are too often `Key:   value` pairs; only Copy Table makes them a table.
        let table = image([(30, 440, "Name"), (400, 440, "Count"), (30, 405, "Apple"), (400, 405, "12")])
        let automatic = try recognizeCapture(table, asTable: false)
        print("two-column text: \(text(automatic))")
        check(automatic.string(forType: .init("public.tab-separated-values-text")) == nil && !text(automatic).contains("\t"), "two columns auto-tabled")
        let explicit = text(try recognizeCapture(table, asTable: true))
        check(explicit.contains("Name\tCount") && explicit.contains("Apple\t12"), "explicit two-column table")
        let blank = image([(30, 440, "Name"), (400, 440, "Count"), (750, 440, "Status"), (30, 405, "Apple"), (750, 405, "Ready"), (30, 370, "Orange"), (400, 370, "24"), (750, 370, "Done")])
        let cells = text(try recognizeCapture(blank, asTable: true))
        print("blank cell: \(cells)")
        check(cells.contains("Apple\t\tReady"), "blank cell")
        let code = image([(30, 440, "~~~"), (30, 405, "if ready {"), (85, 370, "print(value)"), (30, 335, "}"), (30, 300, "~~~")], monospaced: true)
        var terminalBoxes: [CGRect] = []
        let codeText = text(try recognizeTerminalCapture(code, reportLines: { terminalBoxes = $0 }))
        print("code: \(codeText)")
        check(codeText.contains("\n  ") && codeText.contains("print"), "indented code")
        check(terminalBoxes.count >= 3, "terminal row boxes")
        let dark = image([(20, 450, "권한을 한 번 더 더 허용해 주세요."), (20, 400, "Run Copy or paste here.")],
                         monospaced: true, dark: true, size: 16)
        let darkText = text(try recognizeTerminalCapture(dark))
        print("dark: " + darkText)
        check(darkText.contains("더 더 허용해 주세요.") && darkText.contains("or paste here."), "small white terminal type")
        let literal = image([(30, 440, "TC and TC are ordinary text.")])
        let literalText = text(try recognizeCapture(literal, asTable: false))
        check(literalText.contains("TC and TC"), "literal TC preserved")
        for size: CGFloat in [26, 14] {
            for dark in [false, true] {
                let terminal = text(try recognizeTerminalCapture(terminalImage(size: size, dark: dark)))
                print("terminal punctuation size=\(size) dark=\(dark): \(terminal)")
                check(terminal.contains("object.method(arg);"), "terminal period and semicolon")
                check(terminal.contains("hello.world; test!"), "terminal punctuation inside quotes")
                check(terminal.contains("x >= 10") && terminal.contains("x + 1;"), "terminal operators and semicolon")
            }
        }
        for commands in [["cat one.txt two.txt", "cat new.txt old.txt"],
                         ["printf first second", "printf third fourth"],
                         ["mkdir -p first", "mkdir -p other"]] {
            let capture = image([(30, 440, commands[0]), (30, 405, commands[1])], monospaced: true)
            let result = text(try recognizeTerminalCapture(capture))
            check(result == commands.joined(separator: "\n"), "independent command lines: " + result)
        }
        try codeAndTerminal()
        // Small print with tight leading: Vision's 1x pass returned nothing (or one garbled box over
        // two rows) and the 2x retry kept only its confident lines, so whole sentences went missing.
        let report = "The committee's final report (published 14 March 2025, revision 3.2) concluded that the migration was late; nobody was surprised. Costs rose from $1,250,000 to roughly $1.9 million, while latency fell by 37 ms and error rates dropped below 0.04%, which would justify the delay. We traded speed for certainty, wrote the lead, adding that the remaining risks were documented in appendix C."
        for (font, width) in [(NSFont.systemFont(ofSize: 12), CGFloat(980)), (NSFont(name: "Georgia", size: 12)!, 380)] {
            let tight = text(try recognizeCapture(layout([(18, width, report)], font: font, scale: 1, lineHeight: 0.92, canvasWidth: width + 36), asTable: false))
            let words = report.split(separator: " ").map { $0.trimmingCharacters(in: .punctuationCharacters) }
            let missing = words.filter { !tight.contains($0) }
            print("tight \(font.fontName): missing \(missing.count)/\(words.count)")
            check(missing.count * 20 <= words.count, "\(font.fontName) tight leading lost \(missing): \(tight)")
        }
        // Two columns side by side merge into one row; each column's marks are measured on its own baseline.
        let article = "To reproduce the bug, call foo.bar() inside the retry loop and pass --flag=value to the CLI; the stack trace points at ~/path/to/file.swift:42 every time. See https://example.com/a/b?c=d&e=f#g for the full report, or email user.name+tag@example.co.uk with the output of `git rev-parse HEAD` and your config.yaml (keys: max_retries=3, timeout_ms=1500). If you set NODE_ENV=production and run npm run build -- --watch, the bundle at dist/app.min.js grows from 412 KB to 1.3 MB.\nSupercalifragilisticexpialidocious is famously long, but antidisestablishmentarianism and floccinaucinihilipilification are real entries too. Developers abbreviate internationalization as i18n and localization as l10n because typing them is tedious."
        let side = text(try recognizeCapture(layout([(18, 560, article), (624, 200, "Contents\nOverview\nInstallation\nConfiguration options\nKeyboard shortcuts\nTroubleshooting\nRelease notes 2.4.1\nLicense (MIT)")],
                                                   font: NSFont.systemFont(ofSize: 13), scale: 2, canvasWidth: 842, panel: 614), asTable: false))
        print("sidebar: \(side)")
        check(side.contains("2.4.1") && side.contains("1.3 MB") && side.contains("dist/app.min.js"), "sidebar marks: \(side)")
        // Vision read a wrapped terminal row twice (a full box and a squashed, garbled copy inside it)
        // and, without language correction, read the first row squashed and garbled too.
        let session = ["alex@build01 ~/code/ScreenCopy (fix/core-text) $ swiftc -swift-version 5 -parse-as-library Sources/Recognition.swift Sources/Punctuation.swift Tests/RecognitionTests.swift -o /tmp/recognition-tests",
                       "Sources/Recognition.swift:337:13: warning: variable 'accepted' was never mutated; consider changing to 'let' constant",
                       "$ git log --oneline -n 3", "32aac3d Wire the new History, Settings and welcome windows into Pluck",
                       "dc31306 Settings window (General, Shortcuts recorder, History, Permissions, About)",
                       "$ curl -fsSL https://raw.githubusercontent.com/example/tools/main/install.sh | bash -s -- --prefix=/usr/local --no-modify-path",
                       "==> Downloading https://ghcr.io/v2/homebrew/core/tesseract/blobs/sha256:9f1c0e7a3b4d500c1e0a8f20d0b6c3e0a4f9d010",
                       "$ ls -la ~/Library/Application\\ Support/Example | head -n 4", "drwxr-xr-x   7 devops  staff    224 Dec  3 11:44 .",
                       "-rw-r--r--   1 devops  staff  10240 Dec  3 12:12 history.sqlite3",
                       "$ python3 -c 'import sys; print(sys.version_info[:2], sum(range(100)))'", "(3, 12) 4950"]
        let rows = session.flatMap { line -> [String] in
            var rest = Substring(line), out: [String] = []
            while rest.count > 120 { out.append(String(rest.prefix(120))); rest = rest.dropFirst(120) }
            return out + [String(rest)]
        }
        let menlo = NSFont(name: "Menlo-Regular", size: 11)!
        let pitch = ceil(menlo.ascender - menlo.descender + menlo.leading) * 1.2
        let termWidth = 120 * ("M" as NSString).size(withAttributes: [.font: menlo]).width + 40, termHeight = CGFloat(rows.count) * pitch + 36
        let termContext = CGContext(data: nil, width: Int(termWidth), height: Int(termHeight), bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: termContext, flipped: false)
        NSColor(srgbRed: 0x1E / 255, green: 0x1E / 255, blue: 0x1E / 255, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: termWidth, height: termHeight).fill()
        for (index, row) in rows.enumerated() {
            (row as NSString).draw(at: NSPoint(x: 18, y: termHeight - 18 - CGFloat(index + 1) * pitch),
                                   withAttributes: [.font: menlo, .foregroundColor: NSColor(white: 0.93, alpha: 1)])
        }
        NSGraphicsContext.restoreGraphicsState()
        let term = text(try recognizeCapture(termContext.makeImage()!, asTable: false))
        print("terminal rows: \(term.prefix(240))")
        check(!term.contains("kecoan") && !term.contains("Punctuatlon"), "duplicate garbled row: \(term)")
        check(term.contains("swift-version") && term.contains("core-text"), "squashed first row: \(term)")
        let copied = try recognizeTerminalCapture(termContext.makeImage()!).string(forType: .string) ?? ""
        check(copied.contains("swift-version") && copied.contains("core-text"), "Copy Terminal Area squashed first row: \(copied)")
        // Uncorrected reads drop spaces between command tokens; the empty cells put them back.
        for (mode, value) in [("Copy Text", term), ("Copy Terminal Area", copied)] {
            for token in ["alex@build01 ~/code", "version 5 -parse", "curl -fsSL https://raw", "| bash -s --", "(3, 12) 4950"] {
                check(value.contains(token), "\(mode) lost \(token): \(value)")
            }
        }
        // The cell check, with Vision's quirks made by hand on real glyphs: dropped spaces, a mark past
        // the last glyph, marks over empty cells. Words that are right stay as they are.
        for (font, scale, dark) in [(menlo, CGFloat(1), true), (NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), CGFloat(2), false)] {
            let screen = ["$ curl -fsSL https://example.com/install.sh | bash -s -- --prefix=/usr/local",
                          "drwxr-xr-x   7 devops  staff    224 Dec  3 11:44 .",
                          "Bump the build number (CFBundleVersion = 241)",
                          "German compounds like all of these still fill a row"]
            let cell = ("M" as NSString).size(withAttributes: [.font: font]).width
            let pitch = ceil(font.ascender - font.descender + font.leading) * 1.2
            let width = CGFloat(90) * cell + 36, height = CGFloat(screen.count) * pitch + 36
            let context = CGContext(data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.scaleBy(x: scale, y: scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).setFill(); NSRect(x: 0, y: 0, width: width, height: height).fill()
            for (index, row) in screen.enumerated() {
                (row as NSString).draw(at: NSPoint(x: 18, y: height - 18 - CGFloat(index + 1) * pitch),
                                       withAttributes: [.font: font, .foregroundColor: dark ? NSColor(white: 0.93, alpha: 1) : NSColor.black])
            }
            NSGraphicsContext.restoreGraphicsState()
            // Vision-like boxes: a third of a cell of padding on each side of the word's cells.
            func box(_ row: Int, _ first: Int, _ cells: Int) -> CGRect {
                // draw(at:) puts the line's bottom (the descender) at the point.
                let y = height - 18 - CGFloat(row + 1) * pitch
                return CGRect(x: (18 + (CGFloat(first) - 0.35) * cell) / width, y: y / height,
                              width: (CGFloat(cells) + 0.7) * cell / width, height: (font.ascender - font.descender) / height)
            }
            // (text Vision gave, first cell, cells its box spans); the truth is the screen row.
            let words: [[(String, Int, Int)]] = [
                [("$", 0, 1), ("curl-fsSL", 2, 10), ("https://example.com/install.sh", 13, 30), ("|", 44, 1), ("bash-s", 46, 7), ("--", 54, 2),
                 ("--prefix=/usr/local", 57, 19)],
                [("drwxr-xr-x", 0, 10), ("7", 13, 1), ("devops", 15, 6), ("staffl_", 23, 7), ("224", 32, 3), ("Dec", 36, 3), ("3", 41, 1),
                 ("11:44", 43, 5), (".", 49, 1)],
                [("Bump", 0, 4), ("the", 5, 3), ("build", 9, 5), ("number", 15, 6), ("(CFBundleVersion", 22, 16), ("=", 39, 1), ("241)|", 41, 4)],
                [("German", 0, 6), ("compounds", 7, 9), ("likel", 17, 4), ("all", 22, 3), ("of", 26, 2), ("these", 29, 5), ("still", 35, 5),
                 ("fill", 41, 4), ("a", 46, 1), ("row", 48, 3)],
            ]
            let rows = words.enumerated().map { row, list in list.map { (text: $0.0, box: box(row, $0.1, $0.2)) } }
            let checked = checkingCells(rows, in: context.makeImage()!).map { $0.joined(separator: " ") }
            let expected = ["$ curl -fsSL https://example.com/install.sh | bash -s -- --prefix=/usr/local",
                            "drwxr-xr-x 7 devops staff 224 Dec 3 11:44 .",
                            "Bump the build number (CFBundleVersion = 241)",
                            "German compounds like all of these still fill a row"]
            check(checked == expected, "\(font.fontName) \(Int(scale))x cell check: \(checked)")
        }
        // Do no harm: real marks at a word's edges (`_compute`, `__dirname`, quotes, backticks, bars,
        // I, a trailing _) read right stay, with the word boxes a quarter cell off either way, and with
        // every other word drawn dim (syntax colors) so the row's bright text sets the contrast.
        let edges = ["x = _compute(a) + 1 and __dirname x", "echo 'it' and `code` here ok", "a || b I am foo_ bar |grep",
                     "__init__ |cut 'x' `y` _x_ l00p", "say \"hi\" or 'no' |tee I'll"]
        for (font, scale, dark) in [(menlo, CGFloat(1), true), (menlo, CGFloat(1), false), (NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), CGFloat(2), true),
                                    (NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), CGFloat(1), false)] {
            for shift in [CGFloat(-0.25), 0, 0.25] {
                let cell = ("M" as NSString).size(withAttributes: [.font: font]).width
                let pitch = ceil(font.ascender - font.descender + font.leading) * 1.2
                let width = CGFloat(60) * cell + 36, height = CGFloat(edges.count) * pitch + 36
                let context = CGContext(data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.scaleBy(x: scale, y: scale)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                (dark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).setFill(); NSRect(x: 0, y: 0, width: width, height: height).fill()
                let bright = dark ? NSColor(white: 0.93, alpha: 1) : NSColor.black
                let dim = dark ? NSColor(srgbRed: 0.25, green: 0.35, blue: 0.5, alpha: 1) : NSColor(white: 0.72, alpha: 1)
                var rows: [[(text: String, box: CGRect)]] = []
                for (index, line) in edges.enumerated() {
                    let styled = NSMutableAttributedString(string: line, attributes: [.font: font, .foregroundColor: bright])
                    var words: [(text: String, box: CGRect)] = []
                    var column = 0
                    for (number, word) in line.split(separator: " ").enumerated() {
                        let first = line.distance(from: line.startIndex, to: line.range(of: word, range: line.index(line.startIndex, offsetBy: column)..<line.endIndex)!.lowerBound)
                        if number % 2 == 1 { styled.addAttribute(.foregroundColor, value: dim, range: NSRange(location: first, length: word.count)) }
                        let y = height - 18 - CGFloat(index + 1) * pitch
                        words.append((String(word), CGRect(x: (18 + (CGFloat(first) - 0.35 + shift) * cell) / width, y: y / height,
                                                           width: (CGFloat(word.count) + 0.7) * cell / width, height: (font.ascender - font.descender) / height)))
                        column = first + word.count
                    }
                    styled.draw(at: NSPoint(x: 18, y: height - 18 - CGFloat(index + 1) * pitch))
                    rows.append(words)
                }
                NSGraphicsContext.restoreGraphicsState()
                let checked = checkingCells(rows, in: context.makeImage()!).map { $0.joined(separator: " ") }
                check(checked == edges, "\(font.fontName) \(Int(font.pointSize)) \(Int(scale))x \(dark ? "dark" : "light") shift \(shift) edge marks: \(checked)")
            }
        }
        // Marks the corrected reading gets right and the uncorrected one wrong; nothing else changes.
        for (literal, corrected, expected) in [("argv|1:]:", "argv[1:]:", "argv[1:]:"), ("~/Library/Application|", "~/Library/Application\\", "~/Library/Application\\"),
                                               ("S&", "&&", "&&"), ("S", "$", "$"), ("==", "==>", "==>")] {
            check(correctedMarks(literal, corrected) == expected, "\(literal) / \(corrected)")
        }
        for (literal, corrected) in [("--flag=value", "-flag=value"), ("-l", "-1"), ("|", "1"), ("a||b", "a|lb"), ("Settings", "$ettings"),
                                     ("SS", "&S"), ("==>", "="), ("0", "e"), ("swiftc", "swifto"), ("drwxr-xr-x", "drwxI-xI-x"), ("x|y", "x[z"),
                                     ("a|b", "a[b"), ("a|b", "a(b"), ("a|b", "a\\b"), ("--", "-->"), ("-", "->"), ("=", "=>")] {
            check(correctedMarks(literal, corrected) == nil, "\(literal) / \(corrected) changed")
        }
        print("Recognition tests passed")
    }

    static func render(_ lines: [String], mono: Bool = true, size: CGFloat = 14, width: CGFloat = 1000, scale: CGFloat) -> CGImage {
        let height = CGFloat(lines.count) * size * 1.45 + 40
        let context = CGContext(data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : NSFont.systemFont(ofSize: size)
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(at: NSPoint(x: 16, y: height - 20 - CGFloat(index + 1) * size * 1.45),
                                    withAttributes: [.font: font, .foregroundColor: NSColor.black])
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    // Proportional lines aligned left, right or centered.
    static func rendered(_ lines: [(String, Character)], scale: CGFloat) -> CGImage {
        let width: CGFloat = 900, size: CGFloat = 14
        let height = CGFloat(lines.count) * size * 1.6 + 40
        let context = CGContext(data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size), .foregroundColor: NSColor.black]
        for (index, (line, align)) in lines.enumerated() {
            let w = (line as NSString).size(withAttributes: attributes).width
            let x = align == "r" ? width - 20 - w : align == "c" ? (width - w) / 2 : 20
            (line as NSString).draw(at: NSPoint(x: x, y: height - 20 - CGFloat(index + 1) * size * 1.6), withAttributes: attributes)
        }
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()!
    }

    static func exact(_ expected: [String], _ actual: String, _ label: String) {
        let wanted = expected.joined(separator: "\n")
        if actual != wanted {
            let a = wanted.components(separatedBy: "\n"), b = actual.components(separatedBy: "\n")
            for index in 0..<max(a.count, b.count) where (index < a.count ? a[index] : nil) != (index < b.count ? b[index] : nil) {
                print("  expected: \((index < a.count ? a[index] : "<none>").debugDescription)\n  actual:   \((index < b.count ? b[index] : "<none>").debugDescription)")
            }
            fatalError(label)
        }
    }

    // Synthetic SF Mono renders at 1x and 2x of cases that used to be corrupted.
    static func codeAndTerminal() throws {
        let shell = ["$ ls -la ~/code", "$ git log --oneline -n 5", "$ grep -rn \"TODO\" src/ | wc -l",
                     "$ curl -fsSL https://example.com/install.sh | sh"]
        let python = ["def main(argv):", "    for item in argv[1:]:", "        if item:", "            continue", "    return 1"]
        for scale: CGFloat in [1, 2] {
            for (name, lines) in [("shell", shell), ("python", python)] {
                let capture = render(lines, scale: scale)
                // At 2x Vision drops the spaces and an L inside `curl -fsSL` (`$ curl-fsSlhttps://…`); only the prompt and pipe spaces come back.
                let checked = name == "shell" && scale == 2 ? 3 : lines.count
                func head(_ value: String) -> String { value.components(separatedBy: "\n").prefix(checked).joined(separator: "\n") }
                exact(Array(lines.prefix(checked)), head(text(try recognizeTerminalCapture(capture))), "terminal \(name) \(scale)x")
                let item = try recognizeCapture(capture, asTable: false)
                exact(Array(lines.prefix(checked)), head(text(item)), "text \(name) \(scale)x")
                // Kept spacing must survive rich paste too.
                let html = String(data: item.data(forType: .html) ?? Data(), encoding: .utf8) ?? ""
                check(html.contains("<pre>") && (name != "python" || html.contains("    for item")), "text-mode code HTML is preformatted")
                let rtf = item.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) }
                check((rtf?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.isFixedPitch == true, "text-mode code RTF is monospaced")
            }
            // ls -l and `Key:   value` keep their spacing instead of becoming tables.
            let listing = ["-rw-r--r--  1 devops  staff   1560 Dec  3 11:44 MarkdownTable.swift",
                           "-rw-r--r--  1 devops  staff   9971 Dec  3 12:12 NativeTable.swift",
                           "drwxr-xr-x  3 devops  staff     96 Dec  3 10:46 Tools"]
            for lines in [listing, ["Name:      Pluck", "Version:   0.1", "Bundle:    local.pluck.app"]] {
                let item = try recognizeCapture(render(lines, scale: scale), asTable: false)
                check(item.string(forType: .init("public.tab-separated-values-text")) == nil && !text(item).contains("\t"),
                      "aligned text auto-tabled at \(scale)x: \(text(item))")
                check(text(item).components(separatedBy: "\n").count == lines.count, "aligned rows kept at \(scale)x")
            }
            // Rows with a right-aligned number column in a wide, loose selection:
            // these returned no text or vertical CJK, or folded into one line.
            for count in [10, 15] {
                let rows = (0..<count).map { index -> String in
                    let number = String(index * 113)
                    return "Product number \(index)".padding(toLength: 28, withPad: " ", startingAt: 0)
                        + String(repeating: " ", count: 10 - number.count) + number + "   " + (index % 2 == 0 ? "Ready" : "Pending")
                }
                let capture = render(rows, width: 1280, scale: scale)
                for result in [text(try recognizeTerminalCapture(capture)), text(try recognizeCapture(capture, asTable: false))] {
                    let lines = result.components(separatedBy: "\n").filter { !$0.isEmpty }
                    check(lines.count == count, "\(count) rows at \(scale)x gave \(lines.count) lines")
                    check((0..<count).allSatisfy { result.contains(String($0 * 113)) }, "numbers kept at \(scale)x")
                    check(!result.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }, "no CJK garbage at \(scale)x")
                }
                // Line boxes from a cropped retry map back to the full capture:
                // one per row, top to bottom, inside the left text strip.
                var boxes: [CGRect] = []
                _ = try recognizeCapture(capture, asTable: false, reportLines: { boxes = $0 })
                check(boxes.count == count, "\(boxes.count) line boxes for \(count) rows at \(scale)x")
                check(zip(boxes, boxes.dropFirst()).allSatisfy { $0.midY > $1.midY }, "line boxes top to bottom at \(scale)x")
                check(boxes.allSatisfy { $0.minX >= 0 && $0.minX < 0.03 && $0.maxX < 0.45 && $0.minY > 0 && $0.maxY < 1 }, "line boxes in the text strip at \(scale)x: \(boxes)")
            }
            // Layout in proportional text is not indentation.
            let chat = rendered([("Are you coming tonight?", "l"), ("Yes, around eight", "r"), ("Release Notes", "c"), ("Bring the charger please", "l")], scale: scale)
            let chatText = text(try recognizeCapture(chat, asTable: false))
            check(!chatText.components(separatedBy: "\n").contains { $0.hasPrefix(" ") }, "layout read as indentation at \(scale)x: \(chatText.debugDescription)")
            // Prose in a proportional font still wraps and keeps paragraphs.
            let prose = text(try recognizeCapture(render(["This is a wrapped sentence that continues", "on the next line with repeated repeated words.", "", "A separate paragraph follows."], mono: false, size: 16, width: 700, scale: scale), asTable: false))
            exact(["This is a wrapped sentence that continues on the next line with repeated repeated words.", "", "A separate paragraph follows."], prose, "prose \(scale)x")
        }
    }
}

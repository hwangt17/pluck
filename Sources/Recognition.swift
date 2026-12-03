import AppKit
import CoreImage
import Vision

private struct OCRWord {
    var text: String
    let box: CGRect
}

// One recognized observation in normalized coordinates of the full capture.
private struct Reading {
    let text: String
    let box: CGRect
    let words: [OCRWord]
    var confidence: Float = 1
}

private struct OCRLine {
    var words: [OCRWord]
    var box: CGRect
}

enum RecognitionError: LocalizedError {
    case noText

    var errorDescription: String? { "No text was recognized in the capture." }
}

private func escapeHTML(_ text: String) -> String {
    text.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
}

private func isHangul(_ ch: Character) -> Bool {
    ch.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
}

private func textRequest(languageCorrection: Bool) -> VNRecognizeTextRequest {
    let request = VNRecognizeTextRequest()
    request.automaticallyDetectsLanguage = true
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = languageCorrection
    return request
}

private func visionReadings(in image: CGImage, languageCorrection: Bool) throws -> [Reading] {
    let request = textRequest(languageCorrection: languageCorrection)
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])

    var observations = request.results ?? []
    // The full-size pass often misses small, isolated glyphs, and small print with
    // tight leading can come back empty or as one garbled box spanning two rows.
    // Read the same pixels at twice the size; the better reading is the base and
    // the other adds only confidently detected regions it missed.
    let smallPrint = observations.isEmpty || observations.contains { $0.boundingBox.height * CGFloat(image.height) < 24 }
        || (languageCorrection && image.width * image.height <= 1_000_000)
    if smallPrint, image.width <= 6_000_000 / max(image.height, 1),
       let context = CGContext(data: nil, width: image.width * 2, height: image.height * 2,
                               bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        if let enlarged = context.makeImage() {
            let retry = textRequest(languageCorrection: languageCorrection)
            if (try? VNImageRequestHandler(cgImage: enlarged).perform([retry])) != nil {
                var extras = retry.results ?? []
                // The enlarged read becomes the base only when it is clearly better (the full-size
                // pass came back empty or garbled); when both are good the enlarged one trades
                // `e:f` for `e:t`. Literal reads (code, terminals) always keep the full-size base:
                // there it trades `0x0F` for `0X0F`.
                if languageCorrection, readingWeight(extras) > readingWeight(observations) * 1.25 { swap(&observations, &extras) }
                for extra in extras {
                    guard let reading = extra.topCandidates(1).first else { continue }
                    let isolatedDigit = reading.string.count == 1 && reading.string.allSatisfy(\.isNumber)
                    guard reading.confidence >= (isolatedDigit ? 0.5 : 0.75) else { continue }
                    let bounds = extra.boundingBox
                    let alreadyRead = observations.contains { previous in
                        let overlap = previous.boundingBox.intersection(bounds)
                        guard !overlap.isNull else { return false }
                        let area = min(previous.boundingBox.width * previous.boundingBox.height, bounds.width * bounds.height)
                        return overlap.width * overlap.height > 0.15 * area
                    }
                    if !alreadyRead { observations.append(extra) }
                }
            }
        }
    }

    if !languageCorrection, observations.contains(where: { $0.topCandidates(1).first?.string.contains(where: isHangul) == true }) {
        // Korean prose benefits from language correction; keep code observations from the original pass.
        let corrected = VNRecognizeTextRequest()
        corrected.recognitionLevel = .accurate
        corrected.recognitionLanguages = ["ko-KR", "en-US"]
        corrected.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image).perform([corrected])
        let containsKorean: (VNRecognizedTextObservation) -> Bool = {
            $0.topCandidates(1).first?.string.contains(where: isHangul) == true
        }
        let korean = (corrected.results ?? []).filter(containsKorean)
        // Replace only matching Korean observations, retaining code and English
        // observations from the uncorrected pass in mixed captures.
        observations = observations.map { original in
            guard containsKorean(original) else { return original }
            let box = original.boundingBox
            let area = box.width * box.height
            guard area > 0 else { return original }
            return korean.first { candidate in
                let other = candidate.boundingBox
                let otherArea = other.width * other.height
                let overlap = box.intersection(other)
                guard otherArea > 0, !overlap.isNull else { return false }
                let intersection = overlap.width * overlap.height
                return intersection / area > 0.7 && intersection / otherArea > 0.7
            } ?? original
        }
    }
    let readings = try observations.compactMap(reading)
    // Vision reads a tall capture at a reduced size where body text can drop out
    // (a 4,000-pixel page lost a sixth of its rows); strips keep full resolution.
    guard image.height > 2400, image.width * image.height > 4_000_000, uncoveredInkRows(readings, in: image) > 0.05 else { return readings }
    return combined(readings, try stripReadings(in: image, languageCorrection: languageCorrection))
}

// The share of inked pixel rows that no reading's box covers: rows of text Vision skipped.
private func uncoveredInkRows(_ readings: [Reading], in image: CGImage) -> Double {
    let width = min(image.width, 600), height = image.height
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
          let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return 1 }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    var histogram = [Int](repeating: 0, count: 256)
    for y in 0..<height { histogram[Int(pixels[y * width])] += 1; histogram[Int(pixels[y * width + width - 1])] += 1 }
    let background = histogram.indices.max { histogram[$0] < histogram[$1] } ?? 255
    var covered = [Bool](repeating: false, count: height)
    for reading in readings {
        let top = max(0, Int((1 - reading.box.maxY) * CGFloat(height))), bottom = min(height - 1, Int((1 - reading.box.minY) * CGFloat(height)))
        if top <= bottom { for y in top...bottom { covered[y] = true } }
    }
    var inked = 0, missed = 0
    for y in 0..<height where (0..<width).contains(where: { abs(Int(pixels[y * width + $0]) - background) > 48 }) {
        inked += 1
        if !covered[y] { missed += 1 }
    }
    return inked == 0 ? 0 : Double(missed) / Double(inked)
}

// Letters and digits read, weighted by Vision's confidence.
private func readingWeight(_ observations: [VNRecognizedTextObservation]) -> Float {
    observations.reduce(0) { total, observation in
        guard let candidate = observation.topCandidates(1).first else { return total }
        return total + Float(candidate.string.filter { $0.isLetter || $0.isNumber }.count) * candidate.confidence
    }
}

private func overlapsMostly(_ a: CGRect, _ b: CGRect, by fraction: CGFloat) -> Bool {
    let overlap = a.intersection(b)
    guard !overlap.isNull else { return false }
    return overlap.width * overlap.height > fraction * min(a.width * a.height, b.width * b.height)
}

// The better-weighted reading, plus confident regions only the other one found.
private func combined(_ first: [Reading], _ second: [Reading]) -> [Reading] {
    let weight = { (list: [Reading]) in list.reduce(Float(0)) { $0 + Float($1.text.filter { $0.isLetter || $0.isNumber }.count) * $1.confidence } }
    let (base, other) = weight(first) >= weight(second) ? (first, second) : (second, first)
    return base + other.filter { extra in extra.confidence >= 0.75 && !base.contains { overlapsMostly($0.box, extra.box, by: 0.15) } }
}

// Reads a tall capture in overlapping horizontal strips, in the capture's normalized coordinates.
private func stripReadings(in image: CGImage, languageCorrection: Bool) throws -> [Reading] {
    let stripHeight = 1200, overlap = 200
    var found: [(reading: Reading, margin: CGFloat)] = []
    var top = 0
    while top < image.height {
        let height = min(stripHeight, image.height - top)
        guard let strip = image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: height)) else { break }
        let request = textRequest(languageCorrection: languageCorrection)
        try VNImageRequestHandler(cgImage: strip, options: [:]).perform([request])
        let y0 = CGFloat(top), h = CGFloat(height), total = CGFloat(image.height)
        func place(_ box: CGRect) -> CGRect {
            CGRect(x: box.minX, y: 1 - (y0 + (1 - box.minY) * h) / total, width: box.width, height: box.height * h / total)
        }
        for observation in request.results ?? [] {
            guard let read = try reading(observation) else { continue }
            let above = (1 - read.box.maxY) * h, below = read.box.minY * h
            // A row cut by a strip edge is read whole by the neighboring strip.
            if (top > 0 && above < 2) || (top + height < image.height && below < 2) { continue }
            found.append((Reading(text: read.text, box: place(read.box), words: read.words.map { OCRWord(text: $0.text, box: place($0.box)) },
                                  confidence: read.confidence), min(above, below)))
        }
        if top + height >= image.height { break }
        top += stripHeight - overlap
    }
    // Overlapping strips read some rows twice; keep the copy farther from a cut.
    var kept: [Reading] = []
    for item in found.sorted(by: { $0.margin > $1.margin }) where !kept.contains(where: { overlapsMostly($0.box, item.reading.box, by: 0.5) }) {
        kept.append(item.reading)
    }
    return kept
}

private func reading(_ observation: VNRecognizedTextObservation) throws -> Reading? {
    guard let candidate = observation.topCandidates(1).first else { return nil }
    let text = candidate.string
    let line = observation.boundingBox
    let fullRange = NSRange(text.startIndex..., in: text)
    var words: [OCRWord] = []
    for match in try NSRegularExpression(pattern: "\\S+").matches(in: text, range: fullRange) {
        guard let range = Range(match.range, in: text) else { continue }
        // Vision reports word positions in the same normalized image coordinates
        // as the observation. Estimate missing positions to preserve source order.
        let measured = (try? candidate.boundingBox(for: range))?.boundingBox
        let box: CGRect
        if let measured, !measured.isEmpty, measured != line || match.range == fullRange {
            box = measured
        } else {
            let unit = line.width / CGFloat(fullRange.length)
            box = CGRect(x: line.minX + CGFloat(match.range.location) * unit, y: line.minY,
                         width: CGFloat(match.range.length) * unit, height: line.height)
        }
        words.append(OCRWord(text: String(text[range]), box: box))
    }
    return Reading(text: text, box: line, words: words, confidence: candidate.confidence)
}

extension GrayRaster {
    /// A test for ink inside rectangles of one row: anything that differs from the band's
    /// background (its most common shade) by more than `1/divisor` of the band's contrast.
    func inkTest(in band: CGRect, divisor: Int = 3) -> ((CGRect) -> Bool)? {
        let x0 = max(0, Int(band.minX.rounded(.down))), x1 = min(width - 1, Int(band.maxX.rounded(.up)))
        let y0 = max(0, Int(band.minY.rounded(.down))), y1 = min(height - 1, Int(band.maxY.rounded(.up)))
        guard x1 > x0, y1 > y0 else { return nil }
        var histogram = [Int](repeating: 0, count: 256)
        for y in y0...y1 { for x in x0...x1 { histogram[Int(pixels[y * width + x])] += 1 } }
        let background = histogram.indices.max { histogram[$0] < histogram[$1] } ?? 255
        let contrast = histogram.indices.filter { histogram[$0] > 0 }.map { abs($0 - background) }.max() ?? 0
        guard contrast >= 60 else { return nil }
        let threshold = contrast / divisor
        return { rect in
            let ax = max(x0, Int(rect.minX.rounded())), bx = min(x1, Int(rect.maxX.rounded()) - 1)
            let ay = max(y0, Int(rect.minY.rounded(.down))), by = min(y1, Int(rect.maxY.rounded(.up)))
            // A rectangle too thin to hold a pixel can't prove a cell empty.
            guard bx >= ax, by > ay else { return true }
            for y in ay...by { for x in ax...bx where abs(Int(self.pixels[y * self.width + x]) - background) > threshold { return true } }
            return false
        }
    }
}

// Vision occasionally reads a sparse capture as one tall column of vertical
// CJK glyphs. Real horizontal text of several characters is wider than tall.
private func isVertical(_ reading: Reading, in image: CGImage) -> Bool {
    reading.text.filter { !$0.isWhitespace }.count >= 3
        && reading.box.height * CGFloat(image.height) > reading.box.width * CGFloat(image.width) * 2
}

// Pixel bounds (top-left origin) of everything that differs from the border color.
private func inkBounds(_ image: CGImage) -> CGRect? {
    let scale = min(1, 1200 / CGFloat(max(image.width, image.height, 1)))
    let width = max(1, Int(CGFloat(image.width) * scale)), height = max(1, Int(CGFloat(image.height) * scale))
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
          let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    var histogram = [Int](repeating: 0, count: 256)
    for x in 0..<width { histogram[Int(pixels[x])] += 1; histogram[Int(pixels[(height - 1) * width + x])] += 1 }
    for y in 0..<height { histogram[Int(pixels[y * width])] += 1; histogram[Int(pixels[y * width + width - 1])] += 1 }
    let background = histogram.indices.max { histogram[$0] < histogram[$1] } ?? 255
    var minX = width, minY = height, maxX = -1, maxY = -1
    for y in 0..<height {
        for x in 0..<width where abs(Int(pixels[y * width + x]) - background) > 48 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
    }
    guard maxX >= minX, maxY >= minY else { return nil }
    let margin = 12 * scale
    let bounds = CGRect(x: CGFloat(minX) - margin, y: CGFloat(minY) - margin,
                        width: CGFloat(maxX - minX + 1) + 2 * margin, height: CGFloat(maxY - minY + 1) + 2 * margin)
        .applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)).integral
    return bounds.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
}

private func readingScore(_ readings: [Reading]) -> Int {
    readings.reduce(0) { $0 + $1.text.filter { $0.isLetter || $0.isNumber }.count }
}

private func recognizedLines(in image: CGImage, languageCorrection: Bool = true) throws -> [OCRLine] {
    var readings = try visionReadings(in: image, languageCorrection: languageCorrection)
    // Vision can return nothing, a vertical CJK column, or only part of a wide
    // capture whose text sits in a narrow strip. Reading the inked area alone
    // avoids that, so retry on a crop when the first result looks unreliable.
    if let ink = inkBounds(image), ink.width * ink.height < 0.8 * CGFloat(image.width * image.height) {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let normalizedInk = CGRect(x: ink.minX / full.width, y: 1 - ink.maxY / full.height,
                                   width: ink.width / full.width, height: ink.height / full.height)
        let covered = readings.filter { !isVertical($0, in: image) }.reduce(CGRect.null) { $0.union($1.box) }
        let coverage = covered.isNull ? 0 : covered.intersection(normalizedInk).width * covered.intersection(normalizedInk).height
            / max(normalizedInk.width * normalizedInk.height, 0.000001)
        if readings.isEmpty || readings.contains(where: { isVertical($0, in: image) }) || coverage < 0.6,
           let cropped = image.cropping(to: ink) {
            func place(_ box: CGRect) -> CGRect {
                CGRect(x: normalizedInk.minX + box.minX * normalizedInk.width, y: normalizedInk.minY + box.minY * normalizedInk.height,
                       width: box.width * normalizedInk.width, height: box.height * normalizedInk.height)
            }
            let retry = try visionReadings(in: cropped, languageCorrection: languageCorrection).map { reading in
                Reading(text: reading.text, box: place(reading.box), words: reading.words.map {
                    OCRWord(text: $0.text, box: place($0.box))
                }, confidence: reading.confidence)
            }
            let usable = { (list: [Reading]) in list.filter { !isVertical($0, in: image) } }
            if readingScore(usable(retry)) > readingScore(usable(readings)) { readings = retry }
        }
    }
    var lines = try assembleLines(readings.filter { !isVertical($0, in: image) })
    // One grayscale copy serves both glyph checks, made only when one needs it.
    var cached: GrayRaster??
    let raster = { () -> GrayRaster? in
        if cached == nil { cached = .some(GrayRaster(image)) }
        return cached!
    }
    verifyPunctuation(&lines, in: image, raster: raster)
    verifyZeros(&lines, in: image, code: !languageCorrection, raster: raster)
    if !languageCorrection { restoreSpaces(&lines, in: image, raster: raster) }
    return lines
}

// Without language correction Vision drops the space between tokens of code and commands
// (`curl-fsSL`, `bash-s`, `alex@build01~/code`), and now and then reads a mark that isn't there
// at a word's end (`241)|`, `likel`, `staffl_`). On a character grid each cell holds one
// character and the word's box spans its cells, so the ink in each cell settles both: a word that
// spans more cells than it has characters gets a space in each empty cell between its glyphs,
// and a thin mark (| l I _ " ' `) that sits on an empty cell, or past the last inked one, goes.
private let phantomMarks: Set<Character> = ["|", "l", "I", "_", "\"", "'", "`"]
/// Code starts names with an underscore (`_compute`, `__dirname`): never taken from a word's front.
private let leadingPhantomMarks = phantomMarks.subtracting(["_"])

private func restoreSpaces(_ lines: inout [OCRLine], in image: CGImage, raster makeRaster: () -> GrayRaster?) {
    guard lines.count >= 2 || lines.first.map({ $0.words.count >= 2 }) == true else { return }
    let grid = gridMetrics(lines)
    let width = CGFloat(image.width), height = CGFloat(image.height)
    let cell = grid.charWidth * width
    guard cell >= 3 else { return }
    func cells(_ word: OCRWord) -> Int? {
        guard word.text.count >= 3, word.text.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { return nil }
        return Int(((word.box.width - grid.padding) / grid.charWidth).rounded())
    }
    func candidate(_ word: OCRWord) -> Bool {
        guard let span = cells(word) else { return false }
        let extra = span - word.text.count
        if extra > 0 { return extra * 3 <= word.text.count }
        return extra >= -1 && (phantomMarks.contains(word.text.first!) || phantomMarks.contains(word.text.last!))
    }
    guard lines.contains(where: { $0.words.contains(where: candidate) }), let raster = makeRaster() else { return }
    // Where each word's cells start: on the grid, corrected by how far the boxes of the words around
    // it (25 columns either way, every row) sit off the grid. One box is off by up to half a cell;
    // the grid's pitch, a hair off, drifts across a long row.
    func column(_ word: OCRWord) -> CGFloat { ((word.box.minX - grid.origin) / grid.charWidth).rounded() }
    let offsets = lines.flatMap(\.words).map { (column: column($0), offset: ($0.box.minX - grid.origin) / grid.charWidth - column($0)) }
    func cellStart(_ word: OCRWord) -> CGFloat {
        let first = column(word)
        let near = offsets.filter { abs($0.column - first) <= 25 }.map(\.offset).sorted()
        let phase = near.isEmpty ? 0 : near[near.count / 2]
        return (grid.origin + grid.padding / 2 + (first + phase) * grid.charWidth) * width
    }
    for lineIndex in lines.indices {
        let row = lines[lineIndex].box
        let top = (1 - row.maxY) * height, bottom = (1 - row.minY) * height
        let band = CGRect(x: row.minX * width, y: top - (bottom - top) * 0.1, width: row.width * width, height: (bottom - top) * 1.2)
        // Taking a character out needs its cell clearly empty: a taller band (an underscore sits
        // below the baseline) and faint ink (a dim or colored glyph) count too.
        let deep = CGRect(x: band.minX, y: band.minY, width: band.width, height: (bottom - top) * 1.3)
        guard let ink = raster.inkTest(in: band), let faint = raster.inkTest(in: deep, divisor: 12) else { continue }
        for wordIndex in lines[lineIndex].words.indices {
            let word = lines[lineIndex].words[wordIndex]
            guard candidate(word), let span = cells(word) else { continue }
            // The middle of each cell: glyphs sit centered in their cells, so a neighbor's ink stays out.
            let start = cellStart(word)
            // Emptiness, to take a mark out, is checked across nearly the whole cell.
            func cellRect(_ index: Int, _ band: CGRect, inner: CGFloat = 0.6) -> CGRect {
                CGRect(x: start + CGFloat(index) * cell + cell * (1 - inner) / 2, y: band.minY, width: cell * inner, height: band.height)
            }
            var characters = Array(word.text)
            if span > characters.count {
                let marks = (0..<span).map { ink(cellRect($0, band)) }
                guard let firstInk = marks.firstIndex(of: true), let lastInk = marks.lastIndex(of: true),
                      marks[firstInk...lastInk].filter({ $0 }).count == characters.count else { continue }
                let empty = marks[firstInk...lastInk].filter { !$0 }.count
                guard empty > 0, empty <= span - characters.count else { continue }
                var next = characters.makeIterator()
                lines[lineIndex].words[wordIndex].text = String((firstInk...lastInk).map { marks[$0] ? next.next()! : " " })
                continue
            }
            let marks = (0..<span).map { faint(cellRect($0, deep, inner: 0.9)) }
            // A word whose box sits on the grid has no ink right before or after it.
            guard !faint(cellRect(-1, deep)), !faint(cellRect(span, deep)) else { continue }
            var box = word.box
            if characters.count == span + 1 {
                // One character more than the box holds, every cell inked: the extra mark has no glyph.
                guard marks.allSatisfy({ $0 }) else { continue }
                if phantomMarks.contains(characters.last!) { characters.removeLast() }
                else if leadingPhantomMarks.contains(characters.first!) { characters.removeFirst() }
                else { continue }
            } else {
                let lead = marks.prefix { !$0 }.count, trail = marks.reversed().prefix { !$0 }.count
                guard lead + trail >= 1, lead + trail <= 2, span - lead - trail >= 2, marks[lead..<(span - trail)].allSatisfy({ $0 }),
                      characters.prefix(lead).allSatisfy(leadingPhantomMarks.contains), characters.suffix(trail).allSatisfy(phantomMarks.contains)
                else { continue }
                characters = Array(characters[lead..<(span - trail)])
                box = CGRect(x: box.minX + CGFloat(lead) * grid.charWidth, y: box.minY,
                             width: box.width - CGFloat(lead + trail) * grid.charWidth, height: box.height)
            }
            lines[lineIndex].words[wordIndex] = OCRWord(text: String(characters), box: box)
        }
    }
}

/// For tests: the cell check on words given as text and normalized box, rows top to bottom.
func checkingCells(_ rows: [[(text: String, box: CGRect)]], in image: CGImage) -> [[String]] {
    var lines = rows.map { words in
        OCRLine(words: words.map { OCRWord(text: $0.text, box: $0.box) }, box: words.dropFirst().reduce(words[0].box) { $0.union($1.box) })
    }
    restoreSpaces(&lines, in: image, raster: { GrayRaster(image) })
    return lines.map { $0.words.map(\.text) }
}

// A row's words split into runs at gaps wider than 1.5 row heights (a column gutter
// or a sidebar). Rows of side-by-side columns merge into one line, but their
// baselines differ, so each run's marks are measured against its own ink.
private func inkRuns(_ line: OCRLine, width: CGFloat, height: CGFloat) -> [(Range<Int>, CGRect)] {
    var runs: [(Range<Int>, CGRect)] = []
    var start = 0
    for index in line.words.indices {
        let last = index == line.words.count - 1
        if !last {
            let gap = (line.words[index + 1].box.minX - line.words[index].box.maxX) * width
            let rowHeight = max(line.words[index].box.height, line.words[index + 1].box.height) * height
            guard gap > rowHeight * 1.5 else { continue }
        }
        let box = line.words[start...index].reduce(line.words[start].box) { $0.union($1.box) }
        runs.append((start..<(index + 1), box))
        start = index + 1
    }
    return runs
}

// Checks each recognized `. , : ; • ·` (and an `i` that may be `;`) against the
// ink at its estimated position, then applies the safe text rules.
private func verifyPunctuation(_ lines: inout [OCRLine], in image: CGImage, raster makeRaster: () -> GrayRaster?) {
    let targets = checkedPunctuation.union(["i"])
    if lines.contains(where: { $0.words.contains { $0.text.contains(where: targets.contains) } }),
       let raster = makeRaster() {
        let monospaced = isMonospaced(lines)
        let width = CGFloat(image.width), height = CGFloat(image.height)
        for lineIndex in lines.indices {
            let line = lines[lineIndex]
            // Hangul has no Latin baseline to measure marks against; trust Vision there.
            guard line.words.contains(where: { $0.text.contains(where: targets.contains) }),
                  !line.words.contains(where: { $0.text.contains(where: isHangul) }) else { continue }
            for (run, box) in inkRuns(line, width: width, height: height) {
                let rect = CGRect(x: box.minX * width - 2, y: (1 - box.maxY - box.height * 0.3) * height,
                                  width: box.width * width + 4, height: box.height * height * 1.6)
                guard let ink = LineInk(raster.components(in: rect)) else { continue }
                for wordIndex in run {
                    let word = line.words[wordIndex]
                    var characters = Array(word.text)
                    guard characters.contains(where: targets.contains) else { continue }
                    let advances = characters.map { monospaced ? 1 : proportionalAdvances[$0] ?? (isHangul($0) ? 90 : 55) }
                    let total = advances.reduce(0, +)
                    let left = Double(word.box.minX * width), span = Double(word.box.width * width)
                    var offset = 0.0
                    for index in characters.indices {
                        defer { offset += advances[index] }
                        let character = characters[index]
                        guard targets.contains(character) else { continue }
                        let center = left + (offset + advances[index] / 2) / total * span
                        let half = max(advances[index] / total * span * 0.8, ink.letterHeight * 0.5)
                        let leading = wordIndex == run.lowerBound && characters.count == 1
                        guard let found = ink.classify(near: center, halfWidth: half, leading: leading),
                              acceptsPunctuation(found, over: character, letterHeight: ink.letterHeight) else { continue }
                        characters[index] = found
                    }
                    lines[lineIndex].words[wordIndex].text = String(characters)
                }
            }
        }
    }
    for lineIndex in lines.indices {
        for wordIndex in lines[lineIndex].words.indices {
            lines[lineIndex].words[wordIndex].text = correctPunctuationText(lines[lineIndex].words[wordIndex].text)
        }
    }
}

// Checks zero-like characters against their glyphs (see Zeros.swift). `code`:
// the capture was read as code or terminal text, so every line is a candidate;
// otherwise only words containing a digit are.
private func verifyZeros(_ lines: inout [OCRLine], in image: CGImage, code: Bool, raster makeRaster: () -> GrayRaster?) {
    func candidate(_ word: OCRWord) -> Bool {
        word.text.contains(where: zeroCandidates.contains) && (code || word.text.contains { $0.isASCII && $0.isNumber })
    }
    guard code || lines.contains(where: { $0.words.contains(where: candidate) }), let raster = makeRaster() else { return }
    let monospaced = code || isMonospaced(lines)
    let width = CGFloat(image.width), height = CGFloat(image.height)
    var shapes: [[[ZeroShape?]]] = lines.map { $0.words.map { Array(repeating: nil, count: $0.text.count) } }
    var readZeros: [ZeroShape?] = []
    var smallGlyphs = false
    for lineIndex in lines.indices {
        let line = lines[lineIndex]
        guard line.words.contains(where: candidate) else { continue }
        for (run, box) in inkRuns(line, width: width, height: height) where line.words[run].contains(where: candidate) {
            let band = CGRect(x: box.minX * width - 2, y: (1 - box.maxY - box.height * 0.3) * height,
                              width: box.width * width + 4, height: box.height * height * 1.6)
            let ink = LineInk(raster.components(in: band))
            let digitHeight = ink?.letterHeight
            let heights = ink?.components.map(\.height).filter { $0 >= 3 }.sorted() ?? []
            let xHeight = heights.isEmpty ? nil : Double(heights[heights.count / 2])
            for wordIndex in run where candidate(line.words[wordIndex]) {
                let word = line.words[wordIndex]
                let characters = Array(word.text)
                let advances = characters.map { monospaced ? 1 : proportionalAdvances[$0] ?? (isHangul($0) ? 90 : 55) }
                let total = advances.reduce(0, +)
                let left = Double(word.box.minX * width), span = Double(word.box.width * width)
                var offset = 0.0
                for index in characters.indices {
                    defer { offset += advances[index] }
                    guard zeroCandidates.contains(characters[index]) else { continue }
                    let cell = advances[index] / total * span
                    let center = left + (offset + advances[index] / 2) / total * span
                    let rect = CGRect(x: center - cell * 0.8, y: band.minY, width: cell * 1.6, height: band.height)
                    guard let glyph = raster.glyph(in: rect, centerX: center) else { continue }
                    let lineHeight = digitHeight ?? Double(glyph.height)
                    shapes[lineIndex][wordIndex][index] = glyph.shape(digitHeight: lineHeight, xHeight: xHeight, baseline: ink?.baseline)
                    if characters[index] == "0" || characters[index] == "Ø" {
                        if lineHeight >= 12 { readZeros.append(shapes[lineIndex][wordIndex][index]) } else { smallGlyphs = true }
                    }
                }
            }
        }
    }
    // The font marks its zeros when most zeros show the mark (the rest are often
    // O read as 0), and a missing mark proves an O only in glyphs big enough to show one.
    let marked = readZeros.filter { $0 == .markedZero }.count, rings = readZeros.filter { $0 == .ring }.count
    let zerosMarked = !smallGlyphs && marked >= 3 && marked > rings
    for lineIndex in lines.indices {
        for wordIndex in lines[lineIndex].words.indices {
            let word = lines[lineIndex].words[wordIndex].text
            guard word.contains(where: zeroCandidates.contains) else { continue }
            lines[lineIndex].words[wordIndex].text = resolveZeros(word, shapes: shapes[lineIndex][wordIndex], code: code, zerosMarked: zerosMarked)
        }
    }
    // Vision drops a lone zero after a word (`return 0` read as `return`). In
    // code, a marked zero one space after the last word is added back.
    if code {
        for lineIndex in lines.indices {
            guard let last = lines[lineIndex].words.last, !last.text.isEmpty else { continue }
            let cell = Double(last.box.width * width) / Double(last.text.count)
            let box = lines[lineIndex].box
            let band = CGRect(x: 0, y: (1 - box.maxY - box.height * 0.3) * height, width: width, height: box.height * height * 1.6)
            let center = Double(last.box.maxX * width) + cell * 1.5
            guard center + cell < Double(width) else { continue }
            let rect = CGRect(x: center - cell * 0.8, y: band.minY, width: cell * 1.6, height: band.height)
            let digitHeight = LineInk(raster.components(in: band.intersection(CGRect(x: Double(box.minX * width) - 2, y: band.minY, width: Double(box.width * width) + cell * 3, height: band.height))))?.letterHeight
            guard let glyph = raster.glyph(in: rect, centerX: center), Double(glyph.minX) > Double(last.box.maxX * width) + cell * 0.4,
                  glyph.shape(digitHeight: max(digitHeight ?? 0, Double(glyph.height))) == .markedZero else { continue }
            let found = CGRect(x: CGFloat(glyph.minX) / width, y: 1 - CGFloat(glyph.maxY + 1) / height,
                               width: CGFloat(glyph.width) / width, height: CGFloat(glyph.height) / height)
            lines[lineIndex].words.append(OCRWord(text: "0", box: found))
            lines[lineIndex].box = lines[lineIndex].box.union(found)
        }
    }
}

private func assembleLines(_ readings: [Reading]) throws -> [OCRLine] {
    var words: [OCRWord] = []
    // Vision can return the same region more than once. Suppress only nearly
    // coincident observations of a similar height, so one oversized box can
    // never hide the separate lines it happens to cover.
    let candidates = readings.enumerated().sorted {
        let a = $0.element.box, b = $1.element.box
        return a.width * a.height > b.width * b.height
    }
    var accepted: [Reading] = []
    for (_, reading) in candidates {
        let box = reading.box
        let area = box.width * box.height
        guard area > 0 else { continue }
        let overlaps = accepted.contains { other in
            let intersection = box.intersection(other.box)
            guard !intersection.isNull, intersection.width * intersection.height / area > 0.85 else { return false }
            if other.box.height <= box.height * 1.5 { return true }
            // Vision sometimes reads one row twice: a full-height box and a squashed,
            // garbled copy inside it. Same span and about as much text: the same row.
            return other.box.height <= box.height * 2.2 && abs(other.box.width - box.width) <= other.box.width * 0.1
                && abs(other.text.count - reading.text.count) <= max(4, other.text.count / 4)
        }
        guard !overlaps else { continue }
        accepted.append(reading)
        words += reading.words
    }
    words.sort { $0.box.midY > $1.box.midY }
    var lines: [OCRLine] = []
    for word in words {
        if let index = lines.indices.min(by: {
            abs(lines[$0].box.midY - word.box.midY) < abs(lines[$1].box.midY - word.box.midY)
        }), abs(lines[index].box.midY - word.box.midY) <= max(lines[index].box.height, word.box.height) * 0.55 {
            lines[index].words.append(word)
            lines[index].box = lines[index].box.union(word.box)
        } else {
            lines.append(OCRLine(words: [word], box: word.box))
        }
    }
    lines.sort { $0.box.midY > $1.box.midY }
    for index in lines.indices {
        lines[index].words.sort { $0.box.minX < $1.box.minX }
        let corrected = correctCommandTokens(foldingCyrillicLookalikes(lines[index].words.map(\.text)))
        for (word, text) in corrected.enumerated() { lines[index].words[word].text = text }
    }
    guard !lines.isEmpty else { throw RecognitionError.noText }
    return lines
}

private let cyrillicLookalikes: [Character: Character] = [
    "з": "3", "З": "3", "О": "O", "о": "o", "а": "a", "е": "e", "р": "p", "с": "c", "х": "x", "у": "y", "і": "i",
    "І": "I", "ѕ": "s", "ј": "j", "А": "A", "В": "B", "Е": "E", "К": "K", "М": "M", "Н": "H", "Р": "P", "С": "C",
    "Т": "T", "Х": "X",
]

private func isCyrillic(_ character: Character) -> Bool {
    character.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
}

// Without language correction Vision sometimes reads a Latin glyph or digit as
// its Cyrillic twin (`Dec з` for `Dec 3`). Fold them back only when the line has
// no real Cyrillic word (two or more Cyrillic letters together).
func foldingCyrillicLookalikes(_ words: [String]) -> [String] {
    guard words.contains(where: { $0.contains(where: isCyrillic) }),
          !words.contains(where: { $0.filter(isCyrillic).count >= 2 }) else { return words }
    return words.map { String($0.map { cyrillicLookalikes[$0] ?? $0 }) }
}

// Options, redirections and common command invocations are strong evidence of a
// hard line break. Concatenating two commands changes what a terminal receives.
private func looksLikeCommand(_ text: String) -> Bool {
    let commands: Set<Substring> = ["cat", "cp", "mv", "mkdir", "printf", "rg", "grep", "sed",
                                    "awk", "curl", "python3",
                                    "swiftc", "pnpm", "npm", "docker"]
    if let first = text.split(separator: " ").first, commands.contains(first) { return true }
    return text.hasSuffix("\\") || text.range(of: #"(?:^|\s)(?:-{1,2}[A-Za-z][\w-]*|\|{1,2}|&&|\d?>>?)(?:\s|$)"#,
                                             options: .regularExpression) != nil
}

private func isCodeLine(_ text: String) -> Bool {
    looksLikeCommand(text) || text.range(of: #"(^([$>#%]|//|\+ |git |npm |sudo |cd |ls |echo |export |let |var |def |func |return |import |class |if |for |while )|[{};=]|\w\([^)]*\))"#, options: .regularExpression) != nil
}

private func hasColumnGap(_ line: OCRLine) -> Bool {
    let widths = line.words.map { $0.box.width / CGFloat(max($0.text.count, 1)) }.sorted()
    guard widths.count > 1 else { return false }
    let unit = widths[widths.count / 2]
    return zip(line.words, line.words.dropFirst()).contains { $1.box.minX - $0.box.maxX > unit * 2 }
}

// Screenshots have no soft-wrap metadata. Use the previous row's spare width
// and the following word's width to distinguish likely wraps from hard returns.
private func wrappedRows(_ lines: [OCRLine]) -> Set<Int> {
    let rightEdge = lines.map { $0.box.maxX }.max() ?? 0
    var joined = Set<Int>()
    var fenced = false
    var previousWasCode = false
    for (index, line) in lines.enumerated() {
        let text = line.words.map(\.text).joined(separator: " ")
        let fence = text.hasPrefix("```") || text.hasPrefix("~~~")
        let code = fenced || fence || isCodeLine(text)
        if fence { fenced.toggle() }
        defer { previousWasCode = code }
        guard index > 0, !code, !previousWasCode, let first = line.words.first else { continue }
        let previous = lines[index - 1]
        let previousText = previous.words.map(\.text).joined(separator: " ")
        let unit = max(0.0001, first.box.width / CGFloat(max(1, first.text.count)))
        let startsItem = text.range(of: #"^(?:[-*•●❯]|\d+[.)])(?:\s|$)"#, options: .regularExpression) != nil
        let inset = line.box.minX - previous.box.minX
        // Aligned columns (a right-aligned number, `Key:   value`) are rows, not wraps.
        guard !startsItem, abs(inset) <= unit * 1.5, !hasColumnGap(line), !hasColumnGap(previous),
              previous.words.count >= 3,
              previousText.last.map({ !".!?:。！？：".contains($0) }) == true,
              rightEdge - previous.box.maxX < min(first.box.width, unit * 10) + unit * 1.5,
              previous.box.minY - line.box.maxY <= max(previous.box.height, line.box.height) * 0.8
        else { continue }
        joined.insert(index)
    }
    return joined
}

private struct Grid {
    let origin: CGFloat
    let charWidth: CGFloat
    // Vision pads each word box by about the same amount at any word length.
    let padding: CGFloat
}

// Robust (Theil-Sen) fit of box width against character count: the slope is
// the character pitch and the intercept the box padding. Width divided by
// length overstates the pitch (4 spaces became 3), and Vision collapses runs of
// spaces inside an observation, so neither ratios nor word positions are reliable.
private func gridMetrics(_ lines: [OCRLine]) -> Grid {
    let words = lines.flatMap(\.words)
    let origin = words.map { $0.box.minX }.min() ?? 0
    // Single glyphs get a minimum box size, so they say little about the pitch.
    let samples = words.filter { $0.text.count >= 2 && $0.text.allSatisfy(\.isASCII) }
        .prefix(300).map { (CGFloat($0.text.count), $0.box.width) }
    var slopes: [CGFloat] = []
    for (i, a) in samples.enumerated() {
        for b in samples[(i + 1)...] where abs(b.0 - a.0) >= 2 {
            slopes.append((b.1 - a.1) / (b.0 - a.0))
        }
    }
    slopes = slopes.filter { $0 > 0 }.sorted()
    if slopes.count >= 3 {
        var pitch = slopes[slopes.count / 2]
        var start = origin
        // On a character grid every word starts a whole number of cells from
        // the others. Refine the pitch near the width estimate (far from its
        // harmonics) by maximizing that phase agreement, then snap the origin.
        let starts = words.filter { $0.text.allSatisfy(\.isASCII) }.map { Double($0.box.minX) }
        func coherence(_ cell: Double) -> (Double, Double) {
            let re = starts.reduce(0) { $0 + cos(2 * .pi * $1 / cell) }, im = starts.reduce(0) { $0 + sin(2 * .pi * $1 / cell) }
            return ((re * re + im * im).squareRoot() / Double(starts.count), atan2(im, re))
        }
        if starts.count >= 8 {
            var best = (Double(pitch), coherence(Double(pitch)))
            for step in -120...120 {
                let cell = Double(pitch) * (1 + Double(step) / 1000)
                let score = coherence(cell)
                if score.0 > best.1.0 { best = (cell, score) }
            }
            if best.1.0 >= 0.6 {
                pitch = CGFloat(best.0)
                let phase = best.1.1 / (2 * .pi) * best.0
                start = CGFloat(phase + ((Double(origin) - phase) / best.0).rounded() * best.0)
            }
        }
        let intercepts = samples.map { $0.1 - pitch * $0.0 }.sorted()
        return Grid(origin: start, charWidth: pitch, padding: max(0, intercepts[intercepts.count / 2]))
    }
    let widths = words.filter { $0.text.count >= 2 }.map { $0.box.width / CGFloat($0.text.count) }.sorted()
    return Grid(origin: origin, charWidth: max(widths.isEmpty ? 0.01 : widths[widths.count / 2], 0.0001), padding: 0)
}

// OCR drops spaces around pipes and after a prompt inside one word. When the
// word box spans more cells than it has characters, restore those spaces first.
private func respaced(_ text: String, missing: Int) -> String {
    guard missing > 0 else { return text }
    var characters = Array(text)
    var budget = missing
    if characters.count > 1, "$%#❯".contains(characters[0]), characters[1] != " " {
        characters.insert(" ", at: 1)
        budget -= 1
    }
    var index = 1
    while budget > 0, index < characters.count - 1 {
        let operatorStart = characters[index] == "|" || (characters[index] == "&" && characters[index + 1] == "&")
        guard operatorStart else { index += 1; continue }
        let length = characters[index] == "|" && characters[index + 1] == "|" || characters[index] == "&" ? 2 : 1
        if characters[index - 1] != " " { characters.insert(" ", at: index); index += 1; budget -= 1 }
        let after = index + length
        if budget > 0, after < characters.count, characters[after] != " " { characters.insert(" ", at: after); budget -= 1 }
        index = after + 1
    }
    return String(characters)
}

// Places each word at its character cell so indentation and alignment survive.
private func gridText(_ line: OCRLine, grid: Grid) -> String {
    var result = ""
    var cursor = 0
    var previousEnd: CGFloat?
    for word in line.words {
        let cells = Int(((word.box.width - grid.padding) / grid.charWidth).rounded())
        let text = word.text.allSatisfy(\.isASCII) ? respaced(word.text, missing: cells - word.text.count) : word.text
        let target = max(0, Int(((word.box.minX - grid.origin) / grid.charWidth).rounded()))
        var spaces = max(result.isEmpty ? 0 : 1, target - cursor)
        // Cell rounding can add a space after a long run; the pixel gap to the
        // previous word is local, so trust it when it shows a single space.
        if spaces > 1, let end = previousEnd, (word.box.minX - end + grid.padding) / grid.charWidth < 1.5 { spaces = 1 }
        result += String(repeating: " ", count: spaces) + text
        cursor += spaces + text.count
        previousEnd = word.box.maxX
    }
    if line.words.contains(where: { $0.text.contains(where: isHangul) }) {
        result = String(result.prefix(while: { $0 == " " })) + line.words.map(\.text).joined(separator: " ")
    }
    return result
}

// System-font advances of printable ASCII, the reference for proportional text.
private let proportionalAdvances: [Character: Double] = {
    let font = NSFont.systemFont(ofSize: 100)
    var table: [Character: Double] = [:]
    for scalar in (33...126).compactMap(Unicode.Scalar.init) {
        table[Character(scalar)] = Double((String(scalar) as NSString).size(withAttributes: [.font: font]).width)
    }
    return table
}()

// Monospaced word widths follow their character counts; proportional widths
// follow glyph shapes (`ill` vs `mom`). Compare how well each model fits.
private func isMonospaced(_ lines: [OCRLine]) -> Bool {
    let samples = lines.flatMap(\.words).filter { word in
        word.text.count >= 2 && word.text.allSatisfy { proportionalAdvances[$0] != nil } && word.text.contains(where: \.isLetter)
    }.map { (Double($0.text.count), $0.text.reduce(0) { $0 + (proportionalAdvances[$1] ?? 0) }, Double($0.box.width)) }
    // Fewer words fit either model by chance (measured on synthetic renders).
    guard samples.count >= 6 else { return false }
    func residual(_ x: [Double]) -> Double? {
        let y = samples.map(\.2)
        let n = Double(x.count), mx = x.reduce(0, +) / n, my = y.reduce(0, +) / n
        let sxx = zip(x, x).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - mx) }
        guard sxx > 0 else { return nil }
        let slope = zip(x, y).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) } / sxx
        return zip(x, y).reduce(0) { $0 + pow($1.1 - my - slope * ($1.0 - mx), 2) }
    }
    guard let byCount = residual(samples.map(\.0)), let byShape = residual(samples.map(\.1)) else { return false }
    // Measured residual ratios: monospaced 0.02-0.75, proportional 1.2-31.
    return byCount < byShape * 0.8
}

// Leading indentation in character cells relative to the leftmost row. Rows
// that are centered or right-aligned (titles, dialogs) carry no indentation.
private func leadingIndentation(_ lines: [OCRLine]) -> [Int] {
    let none = Array(repeating: 0, count: lines.count)
    guard lines.count > 1 else { return none }
    let grid = gridMetrics(lines)
    // Glyph ink makes left edges wobble by up to a cell; ignore offsets below that.
    let offsets = lines.map { line -> Int in
        let cells = (line.box.minX - grid.origin) / grid.charWidth
        return cells < 1.5 ? 0 : Int(cells.rounded())
    }
    guard offsets.contains(where: { $0 > 0 }) else { return none }
    func spread(_ values: [CGFloat]) -> CGFloat { ((values.max() ?? 0) - (values.min() ?? 0)) / grid.charWidth }
    if spread(lines.map(\.box.midX)) <= 1.5 || spread(lines.map(\.box.maxX)) <= 1.5 { return none }
    return offsets
}

// Monospaced text keeps its character grid: indentation, aligned columns and
// one output row per screen row, except prose rows that clearly wrap.
private func preformattedContent(_ lines: [OCRLine]) -> String {
    let grid = gridMetrics(lines)
    let wraps = wrappedRows(lines)
    var text = ""
    for (index, line) in lines.enumerated() {
        let row = gridText(line, grid: grid)
        if index > 0 {
            let previous = lines[index - 1]
            if wraps.contains(index) {
                text += " " + row.trimmingCharacters(in: .whitespaces)
                continue
            }
            text += previous.box.minY - line.box.maxY > max(previous.box.height, line.box.height) * 0.8 ? "\n\n" : "\n"
        }
        text += row
    }
    return text
}

private func documentContent(_ lines: [OCRLine]) -> (String, String) {
    var paragraphs: [[OCRLine]] = []
    for line in lines {
        if let previous = paragraphs.last?.last {
            let gap = previous.box.minY - line.box.maxY
            if gap > max(previous.box.height, line.box.height) * 0.8 {
                paragraphs.append([line])
            } else {
                paragraphs[paragraphs.count - 1].append(line)
            }
        } else {
            paragraphs.append([line])
        }
    }
    let wraps = wrappedRows(lines)
    // Proportional text keeps indentation only when it reads as code; chat
    // bubbles, centered titles and right-aligned dates are layout, not indents.
    let codeLines = lines.filter { isCodeLine($0.words.map(\.text).joined(separator: " ")) }.count
    var indents = codeLines * 2 >= lines.count ? leadingIndentation(lines) : Array(repeating: 0, count: lines.count)
    if (indents.max() ?? 0) > 24 { indents = Array(repeating: 0, count: lines.count) }
    var row = 0
    let paragraphText = paragraphs.map { paragraph in
        var content = ""
        for line in paragraph {
            let joined = wraps.contains(row)
            if !content.isEmpty { content += joined ? " " : "\n" }
            if !joined { content += String(repeating: " ", count: indents[row]) }
            content += line.words.map(\.text).joined(separator: " ")
            row += 1
        }
        return content
    }
    let plain = paragraphText.joined(separator: "\n\n")
    let html = paragraphText.map { paragraph in
        "<p>" + paragraph.components(separatedBy: "\n").map(escapeHTML).joined(separator: "<br>\n") + "</p>"
    }.joined(separator: "\n")
    return (plain, html)
}

private func tableContent(_ lines: [OCRLine]) -> (String, String) {
    // A column boundary is a wide horizontal gap supported by multiple rows.
    // Its intersection remains usable even when a row has an empty cell.
    struct Gap { let left: CGFloat; let right: CGFloat; let row: Int }
    var gaps: [Gap] = []
    var occupied: [ClosedRange<CGFloat>] = []
    for (row, line) in lines.enumerated() {
        let words = line.words
        guard let firstWord = words.first, let lastWord = words.last else { continue }
        var clusterStart = firstWord.box.minX
        let widths = words.map { $0.box.width / CGFloat(max($0.text.count, 1)) }.sorted()
        let charWidth = widths[widths.count / 2]
        for index in 1..<words.count {
            let left = words[index - 1].box.maxX
            let right = words[index].box.minX
            if right - left > max(charWidth * 2.0, 0.012) {
                occupied.append(clusterStart...max(clusterStart, left))
                clusterStart = right
                gaps.append(Gap(left: left, right: right, row: row))
            }
        }
        occupied.append(clusterStart...max(clusterStart, lastWord.box.maxX))
    }
    // Sweep all gap endpoints and retain intervals covered by enough distinct rows.
    let points = Array(Set(gaps.flatMap { [$0.left, $0.right] } + occupied.flatMap { [$0.lowerBound, $0.upperBound] })).sorted()
    let minimumRows = lines.count > 1 ? 2 : 1
    var intervals: [(CGFloat, CGFloat)] = []
    if points.count > 1 {
        for index in 1..<points.count {
            let left = points[index - 1], right = points[index]
            let midpoint = (left + right) / 2
            let support = Set(gaps.filter { $0.left < midpoint && $0.right > midpoint }.map(\.row)).count
            if support >= minimumRows && !occupied.contains(where: { $0.contains(midpoint) }) {
                if let last = intervals.last, abs(last.1 - left) < 0.000001 {
                    intervals[intervals.count - 1].1 = right
                } else {
                    intervals.append((left, right))
                }
            }
        }
    }
    // A sparse table can have only one row with multiple populated cells.
    // Its gaps are still useful when other rows occupy both sides and no
    // word from any row crosses the proposed boundary.
    if intervals.isEmpty && lines.count >= 3 {
        for gap in gaps {
            let midpoint = (gap.left + gap.right) / 2
            let crossing = lines.contains { line in
                line.words.contains { $0.box.minX < midpoint && $0.box.maxX > midpoint }
            }
            let leftRows = Set(lines.enumerated().compactMap { row, line in
                row != gap.row && line.words.contains { $0.box.maxX < midpoint } ? row : nil
            })
            let rightRows = Set(lines.enumerated().compactMap { row, line in
                row != gap.row && line.words.contains { $0.box.minX > midpoint } ? row : nil
            })
            if !crossing && !leftRows.isEmpty && !rightRows.isEmpty {
                intervals.append((gap.left, gap.right))
            }
        }
    }
    let boundaries = intervals.map { ($0.0 + $0.1) / 2 }.sorted()
    let rows = lines.map { line -> [String] in
        var cells = Array(repeating: [String](), count: boundaries.count + 1)
        for word in line.words {
            let column = boundaries.filter { word.box.midX > $0 }.count
            cells[column].append(word.text)
        }
        return cells.map { $0.joined(separator: " ") }
    }
    let plain = rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
    let html = "<table>\n" + rows.map { row in
        "<tr>" + row.map { "<td>" + escapeHTML($0) + "</td>" }.joined() + "</tr>"
    }.joined(separator: "\n") + "\n</table>"
    return (plain, html)
}

// Require three or more repeated, populated columns before automatically treating text as a table.
private func isLikelyTable(_ lines: [OCRLine], text: String) -> Bool {
    guard lines.count >= 2 else { return false }
    if lines.count == 2 {
        // Two rows need unusually strong alignment and separation to avoid
        // mistaking incidental gaps in prose for columns.
        let candidates = lines.map { line -> [(CGFloat, CGFloat)] in
            let widths = line.words.map { $0.box.width / CGFloat(max($0.text.count, 1)) }.sorted()
            guard let unit = widths.dropFirst(widths.count / 2).first else { return [] }
            return zip(line.words, line.words.dropFirst()).compactMap { left, right in
                right.box.minX - left.box.maxX >= unit * 4 ? (right.box.minX, unit) : nil
            }
        }
        guard candidates[0].contains(where: { first in
            candidates[1].contains { second in
                abs(first.0 - second.0) <= max(first.1, second.1) * 1.5
            }
        }) else { return false }
    }
    let rows = text.components(separatedBy: "\n").map { $0.components(separatedBy: "\t") }
    // Two columns are too often `Key:   value` pairs or a label and a number.
    guard let columns = rows.first?.count, columns >= 3 else { return false }
    let populated = rows.filter { $0.filter { !$0.isEmpty }.count >= 2 }.count
    guard populated * 4 >= rows.count * 3 else { return false }
    return (0..<columns).allSatisfy { column in
        rows.filter { column < $0.count && !$0[column].isEmpty }.count >= 2
    }
}

// Without language correction Vision now and then reads a row as a squashed box of
// garbled text (`swittc -switt-version` for `swiftc -swift-version`). Such a row is much
// shorter than its neighbors; the corrected reading of the same row, at full height, replaces it.
private func typicalRowHeight(_ lines: [OCRLine]) -> CGFloat? {
    let heights = lines.map(\.box.height).sorted()
    return heights.count >= 3 ? heights[heights.count / 2] : nil
}

/// The uncorrected reading of a mark, replaced by the corrected reading of the same word where the
/// corrected one was right every time on the test corpus (and the uncorrected one never): `|` for a
/// `[` the word closes or a word-final `\` (`argv|1:]`, `Application| Support`), `S` for `&` beside
/// another `&` or for a lone `$` prompt, and Homebrew's arrow without its head (`==` for `==>`).
/// Nil when anything else differs.
func correctedMarks(_ literal: String, _ corrected: String) -> String? {
    let a = Array(literal), b = Array(corrected)
    if a.count == b.count, a != b {
        for index in a.indices where a[index] != b[index] {
            // An opening bracket the word closes later, or a backslash that escapes the space after the word.
            let bracket = a[index] == "|" && (b[index] == "[" && b[(index + 1)...].contains("]") || b[index] == "\\" && index == b.count - 1)
            let ampersand = a[index] == "S" && b[index] == "&" && [index - 1, index + 1].contains { b.indices.contains($0) && b[$0] == "&" }
            let prompt = a == ["S"] && b == ["$"]
            guard bracket || ampersand || prompt else { return nil }
        }
        return corrected
    }
    if literal == "==", corrected == "==>" { return corrected }
    return nil
}

private func adoptingCorrectedMarks(_ literal: [OCRLine], corrected: [OCRLine]) -> [OCRLine] {
    var lines = literal
    func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat { max(0, min(a.maxX, b.maxX) - max(a.minX, b.minX)) }
    for lineIndex in lines.indices {
        let row = lines[lineIndex].box
        guard let match = corrected.first(where: { abs($0.box.midY - row.midY) < row.height * 0.5 }) else { continue }
        for wordIndex in lines[lineIndex].words.indices {
            let word = lines[lineIndex].words[wordIndex]
            guard word.text.contains(where: { "|S=-".contains($0) }),
                  let other = match.words.max(by: { overlap($0.box, word.box) < overlap($1.box, word.box) }),
                  overlap(other.box, word.box) > 0.6 * min(word.box.width, other.box.width),
                  let fixed = correctedMarks(word.text, other.text) else { continue }
            lines[lineIndex].words[wordIndex].text = fixed
        }
    }
    return lines
}

private func hasSquashedRow(_ lines: [OCRLine]) -> Bool {
    guard let typical = typicalRowHeight(lines) else { return false }
    return lines.contains { $0.box.height < typical * 0.75 }
}

private func keepingFullRows(_ literal: [OCRLine], corrected: [OCRLine]) -> [OCRLine] {
    guard let typical = typicalRowHeight(literal) else { return literal }
    return literal.map { line in
        guard line.box.height < typical * 0.75,
              let match = corrected.first(where: { abs($0.box.midY - line.box.midY) < typical * 0.5 && $0.box.height >= typical * 0.9 })
        else { return line }
        return match
    }
}

/// Recognizes a captured image locally and returns pasteboard representations.
/// `terminal`: the terminal window the capture came from, when known; monospaced rows that a
/// program (Claude Code) or the terminal wrapped at the window's width are then joined back.
/// `reportReflow`: where the text sits in the window, only when its rows were joined back.
func recognizeCapture(_ image: CGImage, asTable: Bool, terminal: TerminalWindow? = nil, reportWords: ([CGRect]) -> Void = { _ in },
                      reportLines: ([CGRect]) -> Void = { _ in }, reportLineTexts: ([String]) -> Void = { _ in },
                      reportReflow: (TerminalColumns) -> Void = { _ in }) throws -> NSPasteboardItem {
    var lines = try recognizedLines(in: image)
    let original = lines
    let monospaced = !asTable && isMonospaced(lines)
    if monospaced, let literal = try? recognizedLines(in: terminalRecognitionImage(image), languageCorrection: false) {
        // Language correction inserts spaces into code (`main (argv)`); read
        // monospaced captures the way Copy Terminal Area does.
        lines = keepingFullRows(literal, corrected: lines)
        // Rows taken from the corrected reading can miss spaces too.
        if hasSquashedRow(literal) { restoreSpaces(&lines, in: image, raster: { GrayRaster(image) }) }
        lines = adoptingCorrectedMarks(lines, corrected: original)
    }
    reportWords(lines.flatMap { $0.words.map(\.box) })
    reportLines(lines.map(\.box))
    // What OCR read on each of those rows, for checking an app's own text row by row.
    reportLineTexts(lines.map { $0.words.map(\.text).joined(separator: " ") })
    if monospaced {
        // Code and terminal text: keep spacing; only a boxed grid becomes a table.
        let text = preformattedContent(lines)
        if let boxed = terminalTableTSV(text) {
            let rows = boxed.components(separatedBy: "\n").map { $0.components(separatedBy: "\t") }
            let body = "<table>\n" + rows.map { "<tr>" + $0.map { "<td>" + escapeHTML($0) + "</td>" }.joined() + "</tr>" }
                .joined(separator: "\n") + "\n</table>"
            return pasteboardItem(plain: boxed, htmlBody: body, table: true, monospaced: false)
        }
        // Vision often drops box-drawing rules entirely; when the pixels show
        // ruled lines and the corrected reading has aligned columns, keep the table.
        let table = tableContent(original)
        if isLikelyTable(original, text: table.0), hasHorizontalRules(in: image, around: original) {
            let rows = table.0.components(separatedBy: "\n").filter { !isRuleRow($0) }
            if rows.count >= 2 {
                let tsv = rows.joined(separator: "\n")
                let body = "<table>\n" + rows.map { "<tr>" + $0.components(separatedBy: "\t").map { "<td>" + escapeHTML($0) + "</td>" }.joined() + "</tr>" }
                    .joined(separator: "\n") + "\n</table>"
                return pasteboardItem(plain: tsv, htmlBody: body, table: true, monospaced: false)
            }
        }
        if let terminal, lines.count >= 2 {
            let grid = gridMetrics(lines)
            if let place = terminalColumns(lines, grid: grid, window: terminal),
               let reflowed = reflowedTerminalRows(screenRows(lines, grid: grid), place: place) {
                reportReflow(place)
                return pasteboardItem(plain: reflowed, htmlBody: "<pre>\(escapeHTML(reflowed))</pre>", table: false, monospaced: true)
            }
        }
        return pasteboardItem(plain: text, htmlBody: "<pre>\(escapeHTML(text))</pre>", table: false, monospaced: true)
    }
    let table = tableContent(lines)
    let useTable = asTable || isLikelyTable(lines, text: table.0)
    let (plain, body) = useTable ? table : documentContent(lines)
    return pasteboardItem(plain: plain, htmlBody: body, table: useTable, monospaced: false)
}

// A TSV row made only of rule characters (`+---+`, `|`, OCR'd box lines).
private func isRuleRow(_ row: String) -> Bool {
    row.allSatisfy { " \t+-|.:=_─━═│┃║┼┬┴├┤┌┐└┘十ーナ一".contains($0) }
}

// Long horizontal ink runs (table rules) at two or more heights of the text block.
private func hasHorizontalRules(in image: CGImage, around lines: [OCRLine]) -> Bool {
    guard let raster = GrayRaster(image) else { return false }
    let block = lines.map(\.box).reduce(lines[0].box) { $0.union($1) }
    let lineHeight = lines.map(\.box.height).sorted()[lines.count / 2] * CGFloat(raster.height)
    let x0 = max(0, Int(block.minX * CGFloat(raster.width))), x1 = min(raster.width - 1, Int(block.maxX * CGFloat(raster.width)))
    let y0 = max(0, Int((1 - block.maxY) * CGFloat(raster.height) - lineHeight))
    let y1 = min(raster.height - 1, Int((1 - block.minY) * CGFloat(raster.height) + lineHeight))
    guard x1 - x0 > 20, y1 > y0 else { return false }
    var histogram = [Int](repeating: 0, count: 256)
    for y in stride(from: y0, through: y1, by: 2) { for x in stride(from: x0, through: x1, by: 2) { histogram[Int(raster.pixels[y * raster.width + x])] += 1 } }
    let background = histogram.indices.max { histogram[$0] < histogram[$1] } ?? 255
    let needed = Int(Double(x1 - x0) * 0.4)
    var ruleRows: [Int] = []
    for y in y0...y1 {
        var run = 0, longest = 0
        for x in x0...x1 {
            if abs(Int(raster.pixels[y * raster.width + x]) - background) > 60 { run += 1; longest = max(longest, run) } else { run = 0 }
        }
        if longest >= needed { ruleRows.append(y) }
    }
    guard let first = ruleRows.first, let last = ruleRows.last else { return false }
    return CGFloat(last - first) > lineHeight * 0.5
}

private func pasteboardItem(plain: String, htmlBody body: String, table useTable: Bool, monospaced: Bool) -> NSPasteboardItem {
    let html = "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>\(body)</body></html>"
    let item = NSPasteboardItem()
    item.setString(plain, forType: .string)
    item.setData(Data(html.utf8), forType: .html)
    if useTable {
        item.setString(plain, forType: .init("public.tab-separated-values-text"))
        return item
    }
    let font = monospaced ? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular) : NSFont.systemFont(ofSize: 12)
    let attributed = NSAttributedString(string: plain, attributes: [.font: font])
    if let rtf = try? attributed.data(from: NSRange(location: 0, length: attributed.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
        item.setData(rtf, forType: .rtf)
    }
    return item
}

// Vision can confuse small bright punctuation on dark terminal backgrounds.
// Invert mostly dark captures before OCR, preserving geometry and all pixels.
private func terminalRecognitionImage(_ image: CGImage) -> CGImage {
    let size = 64
    guard let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                  bytesPerRow: size, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue),
          let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return image }
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    let dark = (0..<(size * size)).filter { pixels[$0] < 90 }.count
    guard dark > size * size * 3 / 4,
          let filter = CIFilter(name: "CIColorInvert") else { return image }
    filter.setValue(CIImage(cgImage: image), forKey: kCIInputImageKey)
    guard let output = filter.outputImage,
          let inverted = CIContext(options: nil).createCGImage(output, from: output.extent) else { return image }
    return inverted
}

/// Preserves the visible rows and approximate character-grid spacing of terminal output.
func recognizeTerminalCapture(_ image: CGImage, reportLines: ([CGRect]) -> Void = { _ in }) throws -> NSPasteboardItem {
    var lines = try recognizedLines(in: terminalRecognitionImage(image), languageCorrection: false)
    if hasSquashedRow(lines), let corrected = try? recognizedLines(in: image) {
        lines = keepingFullRows(lines, corrected: corrected)
        restoreSpaces(&lines, in: image, raster: { GrayRaster(image) })
    }
    reportLines(lines.map(\.box))
    let grid = gridMetrics(lines)
    // Every screen row stays a row: terminals hard-wrap, and joining aligned
    // rows folds listings and tables into one line.
    return preformattedItem(screenRows(lines, grid: grid).joined(separator: "\n"))
}

/// One string per screen row, blank rows included, each word at its character cell.
private func screenRows(_ lines: [OCRLine], grid: Grid) -> [String] {
    let rowSteps = zip(lines, lines.dropFirst()).map { $0.box.midY - $1.box.midY }.sorted()
    let heights = lines.map { $0.box.height }.sorted()
    let typicalHeight = heights[heights.count / 2]
    let rowStep = max(typicalHeight, min(rowSteps.first ?? typicalHeight, typicalHeight * 1.65))
    var rows: [String] = []
    for (index, line) in lines.enumerated() {
        if index > 0, rowStep > 0 {
            let distance = lines[index - 1].box.midY - line.box.midY
            let breaks = min(100, max(1, Int((distance / rowStep).rounded())))
            rows += Array(repeating: "", count: breaks - 1)
        }
        rows.append(gridText(line, grid: grid))
    }
    return rows
}

/// Monospaced text as plain text, `<pre>` HTML and monospaced RTF.
func preformattedItem(_ text: String) -> NSPasteboardItem {
    let html = "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body><pre>\(escapeHTML(text))</pre></body></html>"
    let item = NSPasteboardItem()
    item.setString(text, forType: .string)
    item.setData(Data(html.utf8), forType: .html)
    let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)])
    if let rtf = try? attributed.data(from: NSRange(location: 0, length: attributed.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
        item.setData(rtf, forType: .rtf)
    }
    return item
}

// MARK: - Terminal windows

/// The terminal window around a capture: the left and right edges of its content area in the
/// capture's normalized x (0 is the capture's left edge, 1 its right; the window can reach past both).
struct TerminalWindow: Equatable {
    var left: CGFloat
    var right: CGFloat
}

/// Where a capture's character grid sits in its terminal window: the window's width in cells, the
/// window column of the capture's leftmost text, and the window column where the capture ends.
struct TerminalColumns: Equatable {
    var columns: Int
    var firstColumn: Int
    var captureEnd: Int
}

/// The grid's place in the window. A terminal draws its cells from a small inset, under one cell
/// wide (Terminal, iTerm2, Ghostty, kitty, Alacritty), so the text's leftmost cell is the whole
/// cells between the window's left edge and the text.
private func terminalColumns(_ lines: [OCRLine], grid: Grid, window: TerminalWindow) -> TerminalColumns? {
    let cell = grid.charWidth
    guard cell > 0, window.right - window.left > cell * 20 else { return nil }
    // Vision pads a word's box by about the same on both sides (a third of a cell in SF Mono and
    // Menlo at 1x and 2x), so the cell starts half the padding after the box. A little slack lets
    // an inset of almost nothing round to its own cell.
    let offset = (grid.origin + grid.padding / 2 - window.left) / cell
    guard offset > -0.5 else { return nil }
    let first = max(0, Int((offset + 0.15).rounded(.down)))
    let inset = max(0, offset - CGFloat(first)) * cell
    let columns = Int(((window.right - window.left - 2 * inset) / cell).rounded())
    guard columns >= 20, columns <= 2000 else { return nil }
    let captureEnd = Int(((1 - window.left - inset) / cell).rounded(.down))
    return TerminalColumns(columns: columns, firstColumn: first, captureEnd: captureEnd)
}

/// Rows of a terminal window (read off its pixels, or the terminal's own text for the same
/// rectangle) with the lines Claude Code word-wrapped at the window's width joined back. Nil
/// unless it joined some; then the text's common indentation goes, as in Pluck's other output.
/// Only Claude Code's wraps (`inkWrapsOnly`): a row that merely reaches the edge proves nothing
/// when the width was measured, so rows cut by a capture that stops short of the window's edge,
/// rows beside another pane, and listings cut at the edge stay as they are.
func reflowedTerminalRows(_ screen: [String], place: TerminalColumns) -> String? {
    guard screen.filter({ !$0.allSatisfy { $0 == " " } }).count >= 2 else { return nil }
    let margin = String(repeating: " ", count: place.firstColumn)
    let rows = screen.map { $0.allSatisfy { $0 == " " } ? "" : margin + $0 }
    // A row past the window's edge means the grid or the window was misread.
    let widest = rows.map { terminalWidth($0) }.max() ?? 0
    guard widest <= place.columns + 1 else { return nil }
    // The capture stops short of the window's edge and the text reaches it: rows may be cut by
    // the selection, not wrapped.
    if place.captureEnd < place.columns - 1, widest >= place.captureEnd - 2 { return nil }
    // Columns of spaces inside a row: a pane or column beside this text (tmux, a split, a sidebar).
    if rows.contains(where: { row in
        let content = row.drop { $0 == " " }
        return content.trimmingCharacters(in: .whitespaces).contains("   ") || content.contains { "│┃║".contains($0) }
    }) { return nil }
    // A bar at the same column on several rows: a pane border read as `|`.
    let bars = rows.flatMap { row in row.enumerated().filter { $0.element == "|" }.map(\.offset) }
    if Dictionary(grouping: bars, by: { $0 }).values.contains(where: { $0.count >= 2 }) { return nil }
    let columns = max(place.columns, widest)
    guard let fix = CopyFormat.fix(rows.joined(separator: "\n"), context: FormatContext(paneWidths: [columns], inkWrapsOnly: true)),
          fix.changes.contains(where: { $0.hasPrefix("Joined ") }) else { return nil }
    let fixed = fix.text.components(separatedBy: "\n")
    let indent = fixed.filter { !$0.allSatisfy { $0 == " " } }.map { $0.prefix { $0 == " " }.count }.min() ?? 0
    return fixed.map { String($0.dropFirst(min(indent, $0.prefix { $0 == " " }.count))) }.joined(separator: "\n")
}

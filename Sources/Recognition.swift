import AppKit
import CoreImage
import Vision

private struct OCRWord {
    let text: String
    let box: CGRect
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

private func recognizedLines(in image: CGImage, languageCorrection: Bool = true) throws -> [OCRLine] {
    let request = VNRecognizeTextRequest()
    request.automaticallyDetectsLanguage = true
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = languageCorrection
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])

    var observations = request.results ?? []
    // The full-size pass often misses small, isolated glyphs. Read the same
    // pixels at a larger scale and adopt only confidently detected new regions.
    let smallPrint = observations.isEmpty || observations.contains { $0.boundingBox.height * CGFloat(image.height) < 24 }
    if smallPrint, image.width <= 6_000_000 / max(image.height, 1),
       let context = CGContext(data: nil, width: image.width * 2, height: image.height * 2,
                               bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: context.width, height: context.height))
        if let enlarged = context.makeImage() {
            let retry = VNRecognizeTextRequest()
            retry.recognitionLevel = .accurate
            retry.automaticallyDetectsLanguage = true
            retry.usesLanguageCorrection = languageCorrection
            if (try? VNImageRequestHandler(cgImage: enlarged).perform([retry])) != nil {
                for extra in retry.results ?? [] {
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
        let merged = observations.map { original in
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
        return try assembleLines(merged, image: image)
    }
    return try assembleLines(observations, image: image)
}

private func assembleLines(_ observations: [VNRecognizedTextObservation], image: CGImage) throws -> [OCRLine] {
    var words: [OCRWord] = []
    // Vision can return the same region more than once. Suppress only nearly
    // coincident observations; spatially separate repetitions remain intact.
    let candidates = observations.filter { $0.topCandidates(1).first != nil }.sorted {
        let a = $0.boundingBox, b = $1.boundingBox
        return a.width * a.height > b.width * b.height
    }
    var accepted: [VNRecognizedTextObservation] = []
    for observation in candidates {
        let box = observation.boundingBox
        let area = box.width * box.height
        guard area > 0 else { continue }
        let overlaps = accepted.contains { other in
            let intersection = box.intersection(other.boundingBox)
            guard !intersection.isNull else { return false }
            return intersection.width * intersection.height / area > 0.85
        }
        if !overlaps { accepted.append(observation) }
    }
    let regex = try NSRegularExpression(pattern: "\\S+")
    for observation in accepted {
        guard let candidate = observation.topCandidates(1).first else { continue }
        let text = candidate.string
        let fullRange = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: fullRange) {
            guard let range = Range(match.range, in: text) else { continue }
            // Vision reports word positions in the same normalized image coordinates
            // as the observation. Estimate missing positions to preserve source order.
            let line = observation.boundingBox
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
    }
    guard !lines.isEmpty else { throw RecognitionError.noText }
    return lines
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
        let code = fenced || fence || looksLikeCommand(text) || text.range(of: #"(^([$>#%]|//|\+ |git |npm |sudo |cd |ls |echo |export |let |var |def |func |return |import |class |if |for |while )|[{};=]|\w\([^)]*\))"#, options: .regularExpression) != nil
        if fence { fenced.toggle() }
        defer { previousWasCode = code }
        guard index > 0, !code, !previousWasCode, let first = line.words.first else { continue }
        let previous = lines[index - 1]
        let previousText = previous.words.map(\.text).joined(separator: " ")
        let unit = max(0.0001, first.box.width / CGFloat(max(1, first.text.count)))
        let startsItem = text.range(of: #"^(?:[-*•●❯]|\d+[.)])(?:\s|$)"#, options: .regularExpression) != nil
        let inset = line.box.minX - previous.box.minX
        guard !startsItem, abs(inset) <= unit * 1.5,
              previous.words.count >= 3,
              previousText.last.map({ !".!?:。！？：".contains($0) }) == true,
              rightEdge - previous.box.maxX < min(first.box.width, unit * 10) + unit * 1.5,
              previous.box.minY - line.box.maxY <= max(previous.box.height, line.box.height) * 0.8
        else { continue }
        joined.insert(index)
    }
    return joined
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
    var row = 0
    let paragraphText = paragraphs.map { paragraph in
        var content = ""
        for line in paragraph {
            if !content.isEmpty { content += wraps.contains(row) ? " " : "\n" }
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

// Require repeated, populated columns before automatically treating prose as a table.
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
    guard let columns = rows.first?.count, columns >= 2 else { return false }
    let populated = rows.filter { $0.filter { !$0.isEmpty }.count >= 2 }.count
    guard populated * 4 >= rows.count * 3 else { return false }
    return (0..<columns).allSatisfy { column in
        rows.filter { column < $0.count && !$0[column].isEmpty }.count >= 2
    }
}

/// Recognizes a captured image locally and returns pasteboard representations.
func recognizeCapture(_ image: CGImage, asTable: Bool, reportWords: ([CGRect]) -> Void = { _ in }, reportLines: ([CGRect]) -> Void = { _ in }) throws -> NSPasteboardItem {
    let lines = try recognizedLines(in: image)
    reportWords(lines.flatMap { $0.words.map(\.box) })
    reportLines(lines.map(\.box))
    let table = tableContent(lines)
    let useTable = asTable || isLikelyTable(lines, text: table.0)
    let (plain, body) = useTable ? table : documentContent(lines)
    let html = "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>\(body)</body></html>"
    let item = NSPasteboardItem()
    item.setString(plain, forType: .string)
    item.setData(Data(html.utf8), forType: .html)
    if useTable {
        item.setString(plain, forType: .init("public.tab-separated-values-text"))
        return item
    }
    let attributed = NSAttributedString(string: plain, attributes: [.font: NSFont.systemFont(ofSize: 12)])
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
    let lines = try recognizedLines(in: terminalRecognitionImage(image), languageCorrection: false)
    reportLines(lines.map(\.box))
    let words = lines.flatMap(\.words)
    let widths = words.filter { $0.text.count >= 2 }.map {
        $0.box.width / CGFloat($0.text.count)
    }.sorted()
    let charWidth = max(widths.isEmpty ? 0.01 : widths[widths.count / 2], 0.0001)
    let origin = words.map { $0.box.minX }.min() ?? 0
    let rowSteps = zip(lines, lines.dropFirst()).map { $0.box.midY - $1.box.midY }.sorted()
    let heights = lines.map { $0.box.height }.sorted()
    let typicalHeight = heights[heights.count / 2]
    let rowStep = max(typicalHeight, min(rowSteps.first ?? typicalHeight, typicalHeight * 1.65))
    let wraps = wrappedRows(lines)
    let text = lines.enumerated().map { index, line -> String in
        var result = ""
        var cursor = 0
        for word in line.words {
            let target = max(0, Int(((word.box.minX - origin) / charWidth).rounded()))
            let spaces = max(result.isEmpty ? 0 : 1, target - cursor)
            result += String(repeating: " ", count: spaces) + word.text
            cursor += spaces + word.text.count
        }
        if line.words.contains(where: { $0.text.contains(where: isHangul) }) {
            result = String(result.prefix(while: { $0 == " " })) + line.words.map(\.text).joined(separator: " ")
        }
        guard index > 0, rowStep > 0 else { return result }
        let distance = lines[index - 1].box.midY - line.box.midY
        let breaks = min(100, max(1, Int((distance / rowStep).rounded())))
        if breaks == 1, wraps.contains(index) {
            return " " + result.trimmingCharacters(in: .whitespaces)
        }
        return String(repeating: "\n", count: breaks) + result
    }.joined()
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

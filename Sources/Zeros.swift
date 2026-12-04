import CoreGraphics
import Foundation

// Terminal fonts mark the zero with a slash (SF Mono, Menlo, Monaco) or a dot
// (Andale Mono, JetBrains Mono), and Vision reads it as Ø, θ, e, @, 8 or O. The
// shape is clear in the pixels: a slash splits the counter into two diagonal
// halves, a dot sits alone inside it, an 8 has two counters stacked above a
// waist, and an unmarked ring in a font that marks its zeros is the letter O.
// Characters change only when that shape is clear or the token is plainly a
// number; real Ø and ø in words stay.

/// Characters whose glyph is checked for a zero.
let zeroCandidates: Set<Character> = ["0", "Ø", "ø", "θ", "Θ", "⊘", "∅", "O", "o", "8", "D", "Q", "e", "@"]
private let zeroLookalikes: Set<Character> = ["Ø", "ø", "θ", "Θ", "⊘", "∅"]

/// What the pixels of one glyph show.
enum ZeroShape: Equatable {
    case markedZero   // ring with a slash or a dot inside: a zero in a code font
    case eight        // two counters stacked over a waist
    case ring         // one empty counter, cap or digit height
    case smallRing    // one empty counter at x-height
    case tall         // digit height with a counter, standing above the x-height letters
}

struct GlyphInk {
    var minX: Int, minY: Int, maxX: Int, maxY: Int
    var holes: [(x: Double, y: Double, area: Int, inner: Int)]
    var waist: Double   // ink width between two stacked counters / widest row
    var width: Int { maxX - minX + 1 }
    var height: Int { maxY - minY + 1 }
}

extension GrayRaster {
    /// The glyph whose ink is nearest `centerX` inside `rect`, with its counters.
    func glyph(in rect: CGRect, centerX: Double) -> GlyphInk? {
        let x0 = max(0, Int(rect.minX.rounded(.down))), x1 = min(width - 1, Int(rect.maxX.rounded(.up)))
        let y0 = max(0, Int(rect.minY.rounded(.down))), y1 = min(height - 1, Int(rect.maxY.rounded(.up)))
        guard x1 - x0 >= 3, y1 - y0 >= 4 else { return nil }
        let w = x1 - x0 + 1, h = y1 - y0 + 1
        var histogram = [Int](repeating: 0, count: 256)
        for x in x0...x1 { histogram[Int(pixels[y0 * width + x])] += 1; histogram[Int(pixels[y1 * width + x])] += 1 }
        let background = histogram.indices.max { histogram[$0] < histogram[$1] } ?? 255
        var contrast = 0
        for y in y0...y1 { for x in x0...x1 { contrast = max(contrast, abs(Int(pixels[y * width + x]) - background)) } }
        guard contrast >= 40 else { return nil }
        let threshold = contrast * 45 / 100
        var ink = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w { ink[y * w + x] = abs(Int(pixels[(y + y0) * width + x + x0]) - background) > threshold } }

        // Ink components, 8-connected; keep the largest one near the center.
        var label = [Int](repeating: -1, count: w * h)
        var components: [(minX: Int, minY: Int, maxX: Int, maxY: Int, count: Int)] = []
        for start in 0..<(w * h) where ink[start] && label[start] < 0 {
            let id = components.count
            var stack = [start]
            label[start] = id
            var c = (minX: Int.max, minY: Int.max, maxX: Int.min, maxY: Int.min, count: 0)
            while let index = stack.popLast() {
                let x = index % w, y = index / w
                c.minX = min(c.minX, x); c.maxX = max(c.maxX, x); c.minY = min(c.minY, y); c.maxY = max(c.maxY, y); c.count += 1
                for dy in -1...1 { for dx in -1...1 {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                    let next = ny * w + nx
                    if ink[next] && label[next] < 0 { label[next] = id; stack.append(next) }
                } }
            }
            components.append(c)
        }
        let center = centerX - Double(x0)
        let near = components.indices.filter {
            let c = components[$0]
            return Double(c.minX) <= center + 1 && Double(c.maxX) >= center - 1 && c.minY > 0 && c.maxY < h - 1
        }
        guard let main = near.max(by: { components[$0].count < components[$1].count }) else { return nil }
        let m = components[main]
        guard m.minX > 0, m.maxX < w - 1, m.maxY - m.minY >= 3 else { return nil }

        // Counters: non-main pixels inside the glyph box that the outside cannot reach (4-connected).
        let bw = m.maxX - m.minX + 3, bh = m.maxY - m.minY + 3
        func isMain(_ bx: Int, _ by: Int) -> Bool {
            let x = bx + m.minX - 1, y = by + m.minY - 1
            guard x >= 0, y >= 0, x < w, y < h else { return false }
            return label[y * w + x] == main
        }
        var region = [Int](repeating: -1, count: bw * bh)
        var outside = [0]
        region[0] = 0
        while let index = outside.popLast() {
            let x = index % bw, y = index / bw
            for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let nx = x + dx, ny = y + dy
                guard nx >= 0, ny >= 0, nx < bw, ny < bh else { continue }
                let next = ny * bw + nx
                if region[next] < 0 && !isMain(nx, ny) { region[next] = 0; outside.append(next) }
            }
        }
        var holes: [(x: Double, y: Double, area: Int, inner: Int)] = []
        for start in 0..<(bw * bh) where region[start] < 0 && !isMain(start % bw, start / bw) {
            var stack = [start]
            region[start] = holes.count + 1
            var sx = 0, sy = 0, area = 0, inner = 0
            while let index = stack.popLast() {
                let x = index % bw, y = index / bw
                sx += x; sy += y; area += 1
                let gx = x + m.minX - 1, gy = y + m.minY - 1
                if ink[gy * w + gx] { inner += 1 }
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < bw, ny < bh else { continue }
                    let next = ny * bw + nx
                    if region[next] < 0 && !isMain(nx, ny) { region[next] = holes.count + 1; stack.append(next) }
                }
            }
            holes.append((x: Double(sx) / Double(area) + Double(m.minX - 1), y: Double(sy) / Double(area) + Double(m.minY - 1), area: area, inner: inner))
        }
        // Ink width of the row between two stacked counters, against the widest row.
        var waist = 1.0
        if holes.count == 2 {
            func rowWidth(_ y: Int) -> Int {
                let xs = (m.minX...m.maxX).filter { label[y * w + $0] == main }
                return (xs.max() ?? 0) - (xs.min() ?? 0) + 1
            }
            let between = Int(((holes[0].y + holes[1].y) / 2).rounded())
            let widest = (m.minY...m.maxY).map(rowWidth).max() ?? 1
            waist = Double(rowWidth(min(max(between, m.minY), m.maxY))) / Double(widest)
        }
        return GlyphInk(minX: m.minX + x0, minY: m.minY + y0, maxX: m.maxX + x0, maxY: m.maxY + y0, holes: holes, waist: waist)
    }
}

extension GlyphInk {
    /// The shape, given the line's digit height; nil when it is not clear.
    func shape(digitHeight: Double, xHeight: Double? = nil, baseline: Double? = nil) -> ZeroShape? {
        let counters = holes.filter { $0.area >= 1 }
        let tall = Double(height) >= digitHeight * 0.85
        // Short, round and on the baseline: an o, even when its counter is too small to see.
        if let baseline, Double(height) <= digitHeight * 0.75, Double(width) >= Double(height) * 0.6,
           abs(Double(maxY) - baseline) <= max(1, digitHeight * 0.1), digitHeight >= 6 {
            return .smallRing
        }
        // Read as e or o but as tall as the digits.
        let standsTall = tall && (xHeight.map { Double(height) >= $0 * 1.2 } ?? false)
        switch counters.count {
        case 1:
            let hole = counters[0]
            if hole.inner > 0 {
                // A dot alone in the middle of the counter.
                return tall && hole.inner * 3 <= hole.area ? .markedZero : (standsTall ? .tall : nil)
            }
            if tall { return .ring }
            return Double(height) <= digitHeight * 0.78 ? .smallRing : nil
        case 2:
            guard tall else { return nil }
            let a = counters[0], b = counters[1]
            let dx = abs(a.x - b.x), dy = abs(a.y - b.y)
            guard dy >= Double(height) * 0.15 else { return nil }
            // Below 12 px an 8's waist does not show, and a slashed zero's steep slash
            // (Menlo, SF Mono at 1x) looks like one: only a clearly diagonal split counts.
            if height < 12 { return dx >= Double(width) * 0.25 && dx >= 2 ? .markedZero : (standsTall ? .tall : nil) }
            // A slash leaves diagonal halves (steep in Menlo: dx can be a sixth of
            // the width) and no waist; an 8 stacks its counters over a waist.
            if waist <= 0.85 { return dx < Double(width) * 0.15 && dy >= Double(height) * 0.3 ? .eight : (standsTall ? .tall : nil) }
            return dx >= Double(width) * 0.1 || waist > 0.9 ? .markedZero : nil
        default:
            return standsTall && !counters.isEmpty ? .tall : nil
        }
    }
}

private func isDigit(_ c: Character) -> Bool { c.isASCII && c.isNumber }
private func isHex(_ c: Character) -> Bool { c.isASCII && c.isHexDigit }

/// Chooses each zero-like character of a word from Vision's reading, the glyph
/// shapes measured for it (nil where unmeasured or unclear) and the word itself.
/// Outside code (`code` false) only words that contain a digit are touched.
/// `zerosMarked`: the capture's font clearly marks its zeros and the glyphs are
/// big enough to show a mark, so an empty ring is an O.
func resolveZeros(_ word: String, shapes: [ZeroShape?], code: Bool, zerosMarked: Bool) -> String {
    var characters = Array(word)
    guard code || characters.contains(where: isDigit) else { return word }
    var decided = Set<Int>()
    for index in characters.indices where index < shapes.count {
        guard let shape = shapes[index] else { continue }
        let character = characters[index]
        switch shape {
        case .markedZero:
            // Ø and ø look the same as a slashed zero; the word decides those below.
            // A letter read inside a word (`return`) needs the word to be a number.
            let letterInWord = character.isLetter && characters.count > 1 && !characters.contains(where: isDigit)
            if !zeroLookalikes.contains(character) && !letterInWord { characters[index] = "0" }
        case .eight:
            if ["0", "Ø", "ø", "θ", "Θ"].contains(character) { characters[index] = "8" }
        case .smallRing:
            // Old-style figures (Georgia, New York) draw every zero at x-height, so in
            // prose a short zero stays a zero unless a Latin letter touches it (`f0r`).
            let touchesLetter = [index - 1, index + 1].contains { characters.indices.contains($0) && characters[$0].isASCII && characters[$0].isLetter }
            if character == "0" && (code || touchesLetter) { characters[index] = "o" }
        case .ring:
            if character == "0" && zerosMarked { characters[index] = "O" }
        case .tall:
            // A lone e or o standing as tall as the digits (`return e`) is a zero
            // that lost its mark; so is one inside a number.
            if (character == "e" || character == "o") && (characters.count == 1 || characters.contains(where: isDigit)) {
                characters[index] = "0"
            }
        }
        decided.insert(index)
    }
    let others = characters.filter { !zeroLookalikes.contains($0) }
    let numeric = others.contains(where: isDigit)
    let hexLike = characters.count >= 2 && others.allSatisfy { isHex($0) || ".:-x".contains($0) }
    for index in characters.indices where zeroLookalikes.contains(characters[index]) {
        // In a number, a hex string or on its own (`return Ø`), it is a zero.
        if numeric || hexLike || (code && others.isEmpty) { characters[index] = "0" }
    }
    let hexBody = characters.filter { $0 != "@" }
    if characters.contains("@"), hexBody.count >= 7, hexBody.allSatisfy(isHex), hexBody.contains(where: isDigit) {
        for index in characters.indices where characters[index] == "@" { characters[index] = "0" }
    }
    // `ex0F`, `8x1F`: a hex prefix whose zero was misread, followed by a digit.
    if characters.count > 2, "eoOØθ8B".contains(characters[0]), characters[1] == "x",
       characters.dropFirst(2).allSatisfy(isHex), characters.dropFirst(2).contains(where: isDigit) {
        characters[0] = "0"
    }
    let hexPrefix = characters.count > 2 && characters[0] == "0" && "xX".contains(characters[1])
    for index in characters.indices where "Oo".contains(characters[index]) && !decided.contains(index) {
        // `0o17` is an octal literal, not 0017.
        let octalPrefix = index == 1 && characters[0] == "0" && characters.dropFirst(2).allSatisfy { ("0"..."7").contains($0) }
        let between = !octalPrefix && index > 0 && index < characters.count - 1 && isDigit(characters[index - 1]) && isDigit(characters[index + 1])
        if between || (hexPrefix && index >= 2) { characters[index] = "0" }
    }
    return String(characters)
}

import CoreGraphics
import Foundation

// Vision often swaps small punctuation: `;` for `:`, `,` for `.`, `·` for `•`,
// and reads `d;e` as `die`. The glyphs differ in ways a few pixels show
// clearly: how many dots, whether the lower one dips below the baseline, and
// whether a dot sits on the baseline or floats at mid x-height. Characters are
// replaced only when that geometry is unambiguous; otherwise Vision's choice stays.

/// Characters whose identity is checked against the captured pixels.
let checkedPunctuation: Set<Character> = [".", ",", ":", ";", "•", "·", "‧", "・"]

/// A dark (ink) connected component in top-left pixel coordinates.
struct InkComponent {
    var minX: Int, minY: Int, maxX: Int, maxY: Int
    var width: Int { maxX - minX + 1 }
    var height: Int { maxY - minY + 1 }
    var midX: Double { Double(minX + maxX) / 2 }
}

/// Grayscale copy of an image for component analysis.
struct GrayRaster {
    let width: Int, height: Int
    let pixels: [UInt8]

    init?(_ image: CGImage) {
        let width = image.width, height = image.height
        guard width > 0, height > 0, width <= 20_000_000 / height else { return nil }
        self.width = width
        self.height = height
        var buffer = [UInt8](repeating: 0, count: width * height)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        pixels = buffer
    }

    /// Connected ink components (8-connected) inside `rect`, measured against its border color.
    func components(in rect: CGRect) -> [InkComponent] {
        let x0 = max(0, Int(rect.minX.rounded(.down))), x1 = min(width - 1, Int(rect.maxX.rounded(.up)))
        let y0 = max(0, Int(rect.minY.rounded(.down))), y1 = min(height - 1, Int(rect.maxY.rounded(.up)))
        guard x1 - x0 >= 2, y1 - y0 >= 2 else { return [] }
        var histogram = [Int](repeating: 0, count: 256)
        for x in x0...x1 { histogram[Int(pixels[y0 * width + x])] += 1; histogram[Int(pixels[y1 * width + x])] += 1 }
        for y in y0...y1 { histogram[Int(pixels[y * width + x0])] += 1; histogram[Int(pixels[y * width + x1])] += 1 }
        let background = histogram.indices.max { histogram[$0] < histogram[$1] } ?? 255
        var contrast = 0
        for y in y0...y1 { for x in x0...x1 { contrast = max(contrast, abs(Int(pixels[y * width + x]) - background)) } }
        guard contrast >= 40 else { return [] }
        let threshold = contrast * 45 / 100
        let w = x1 - x0 + 1, h = y1 - y0 + 1
        var ink = [Bool](repeating: false, count: w * h)
        for y in 0..<h { for x in 0..<w { ink[y * w + x] = abs(Int(pixels[(y + y0) * width + x + x0]) - background) > threshold } }
        var seen = [Bool](repeating: false, count: w * h)
        var result: [InkComponent] = []
        for start in 0..<(w * h) where ink[start] && !seen[start] {
            var stack = [start]
            seen[start] = true
            var component = InkComponent(minX: Int.max, minY: Int.max, maxX: Int.min, maxY: Int.min)
            while let index = stack.popLast() {
                let x = index % w, y = index / w
                component.minX = min(component.minX, x + x0); component.maxX = max(component.maxX, x + x0)
                component.minY = min(component.minY, y + y0); component.maxY = max(component.maxY, y + y0)
                for dy in -1...1 { for dx in -1...1 {
                    let nx = x + dx, ny = y + dy
                    guard nx >= 0, ny >= 0, nx < w, ny < h else { continue }
                    let next = ny * w + nx
                    if ink[next] && !seen[next] { seen[next] = true; stack.append(next) }
                } }
            }
            // Ink cut by the crop edge belongs to a neighboring line.
            if component.minY > y0 && component.maxY < y1 { result.append(component) }
        }
        return result
    }
}

/// Line metrics from its glyph components: baseline row and letter height.
struct LineInk {
    let components: [InkComponent]
    let baseline: Double
    let letterHeight: Double

    init?(_ components: [InkComponent]) {
        let heights = components.map(\.height).sorted()
        guard heights.count >= 2 else { return nil }
        let tall = Double(heights[min(heights.count - 1, heights.count * 4 / 5)])
        let letters = components.filter { Double($0.height) >= tall * 0.6 }
        guard !letters.isEmpty, tall >= 6 else { return nil }
        let bottoms = letters.map { Double($0.maxY) }.sorted()
        self.components = components
        baseline = bottoms[bottoms.count / 2]
        letterHeight = tall
    }

    /// The punctuation mark drawn around `center` (pixels), or nil when unclear.
    /// A lone mark opening a line is usually a list bullet, so `leading` asks
    /// for a clearly small dot before calling it `·`.
    func classify(near center: Double, halfWidth: Double, leading: Bool = false) -> Character? {
        let minimum = letterHeight >= 10 ? 2 : 1
        let small = components.filter {
            Double($0.height) <= letterHeight * 0.6 && Double($0.width) <= letterHeight * 0.6
                && max($0.width, $0.height) >= minimum
                && abs($0.midX - center) <= halfWidth
                && Double($0.minY) >= baseline - letterHeight * 1.3 && Double($0.maxY) <= baseline + letterHeight * 0.6
        }
        guard let nearest = small.min(by: { abs($0.midX - center) < abs($1.midX - center) }) else { return nil }
        let group = small.filter { $0.minX <= nearest.maxX + 1 && $0.maxX >= nearest.minX - 1 }.sorted { $0.minY < $1.minY }
        let h = letterHeight
        let slack = max(1.0, h * 0.1)
        func descends(_ c: InkComponent) -> Bool { Double(c.maxY) - baseline >= max(1.5, h * 0.14) }
        func onBaseline(_ c: InkComponent) -> Bool { abs(Double(c.maxY) - baseline) <= slack }
        // At 1x a dot can be 1x2 pixels; allow one pixel of slack.
        func round(_ c: InkComponent) -> Bool { Double(max(c.width, c.height)) <= Double(min(c.width, c.height)) * 1.35 + 1 }
        func elongated(_ c: InkComponent) -> Bool { c.height >= 3 && Double(c.height) >= Double(c.width) * 1.6 }
        switch group.count {
        case 2:
            let upper = group[0], lower = group[1]
            guard upper.maxY < lower.minY, round(upper), Double(upper.maxY) < baseline - h * 0.25 else { return nil }
            // Both parts of a mark sit around this line's baseline with nothing between
            // them. With tight leading an `i` dot from the next row drops into the band,
            // and the stem between the dots shows it is a letter (`time`, not `t;me`).
            guard Double(lower.minY) <= baseline,
                  !components.contains(where: { $0.minY > upper.maxY && $0.maxY < lower.minY
                      && $0.minX <= max(upper.maxX, lower.maxX) && $0.maxX >= min(upper.minX, lower.minX) }) else { return nil }
            if descends(lower) || elongated(lower) { return ";" }
            if onBaseline(lower), round(lower) { return ":" }
            return nil
        case 1:
            let dot = group[0]
            let raised = baseline - Double(dot.maxY)
            if raised >= h * 0.2 {
                guard round(dot) else { return nil }
                // Mean side length: a middle dot measured 0.14-0.23 of the
                // letter height across fonts and scales, a bullet 0.25-0.56.
                let size = Double(dot.width + dot.height) / 2
                if size >= h * 0.25 { return "•" }
                if size <= h * (leading ? 0.2 : 0.235) { return "·" }
                return nil
            }
            if descends(dot) || elongated(dot) { return "," }
            if onBaseline(dot), round(dot), Double(dot.height) <= h * 0.25 { return "." }
            return nil
        default:
            return nil
        }
    }
}

/// Whether the pixels justify replacing Vision's `read` with `found`. Proof that
/// a mark is absent (no comma tail, no second dot) needs enough pixels, so `;`
/// becomes `:` and `,` becomes `.` only at a letter height of 12 px or more,
/// and a two-part mark never loses a part.
func acceptsPunctuation(_ found: Character, over read: Character, letterHeight: Double) -> Bool {
    guard found != read else { return false }
    if read == "i" { return found == ";" }
    let twoPart: Set<Character> = [":", ";"]
    if twoPart.contains(read) && !twoPart.contains(found) { return false }
    if (read == ";" && found == ":") || (read == "," && found == ".") { return letterHeight >= 12 }
    return true
}

/// Cheap text rules that are safe without pixels: `example•com` -> `example.com`,
/// `https;//` -> `https://`, `12;30` -> `12:30`. A leading bullet stays.
func correctPunctuationText(_ word: String) -> String {
    var characters = Array(word)
    for index in characters.indices.dropFirst().dropLast() where "•·‧・".contains(characters[index]) {
        let before = characters[index - 1], after = characters[index + 1]
        if (before.isLetter || before.isNumber) && (after.isLetter || after.isNumber) && before.isASCII && after.isASCII {
            characters[index] = "."
        }
    }
    var text = String(characters)
    for scheme in ["https", "http", "ftp", "file", "ssh"] {
        for wrong in [";//", ".//", ",//"] where text.lowercased().hasPrefix(scheme + wrong) {
            text = String(text.prefix(scheme.count)) + "://" + text.dropFirst(scheme.count + 3)
        }
    }
    // A clock time: one or two digits, `;`, two digits, not part of a longer number.
    text = text.replacingOccurrences(of: #"(?<![\d.,;:])([01]?\d|2[0-3]);([0-5]\d)(?![\d.,;:])"#, with: "$1:$2", options: .regularExpression)
    return text
}

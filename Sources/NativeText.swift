import AppKit
import ApplicationServices

// OCR line rectangles are only anchors for finding AX text. Their contents are never
// copied; all returned characters and formatting come from the source element.
func nativeTextCapture(in rect: CGRect, lineRects: [CGRect], requireTightRow: Bool = false, allowRectangle: Bool = false) -> NSPasteboardItem? {
    guard AXIsProcessTrusted(), !rect.isNull, !rect.isInfinite, !rect.isEmpty,
          !lineRects.isEmpty, lineRects.count <= 200,
          lineRects.allSatisfy({ !$0.isEmpty && !$0.isInfinite && rect.contains($0) }) else { return nil }
    let deadline = ProcessInfo.processInfo.systemUptime + 2.0
    func hasTime() -> Bool { ProcessInfo.processInfo.systemUptime < deadline }
    let system = AXUIElementCreateSystemWide()
    // The system-wide element's timeout is the process's global one: put it back when done.
    AXUIElementSetMessagingTimeout(system, 0.2)
    defer { AXUIElementSetMessagingTimeout(system, 0) }
    func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        guard hasTime() else { return nil }
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }
    func parameter(_ element: AXUIElement, _ name: String, _ input: CFTypeRef) -> CFTypeRef? {
        guard hasTime() else { return nil }
        var result: CFTypeRef?
        return AXUIElementCopyParameterizedAttributeValue(element, name as CFString, input, &result) == .success ? result : nil
    }
    func rangeValue(_ range: NSRange) -> AXValue? {
        var cfRange = CFRange(location: range.location, length: range.length)
        return AXValueCreate(.cfRange, &cfRange)
    }
    func rangeResult(_ value: CFTypeRef?) -> NSRange? {
        guard let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }
    func bounds(_ element: AXUIElement, _ range: NSRange) -> CGRect? {
        guard let input = rangeValue(range),
              let result = parameter(element, kAXBoundsForRangeParameterizedAttribute, input),
              CFGetTypeID(result) == AXValueGetTypeID() else { return nil }
        var value = CGRect.zero
        guard AXValueGetValue(result as! AXValue, .cgRect, &value), !value.isNull, !value.isInfinite else { return nil }
        return value
    }
    var element: AXUIElement?
    var lines: [NSRange] = []
    var lineNumbers: [Int] = []
    for anchor in lineRects {
        guard hasTime() else { return nil }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(anchor.midX), Float(anchor.midY), &hit) == .success,
              let hit else { return nil }
        AXUIElementSetMessagingTimeout(hit, 0.2)
        if let element, !CFEqual(element, hit) { return nil }
        element = hit
        var point = CGPoint(x: anchor.midX, y: anchor.midY)
        guard let pointValue = AXValueCreate(.cgPoint, &point),
              let charRange = rangeResult(parameter(hit, kAXRangeForPositionParameterizedAttribute, pointValue)),
              let lineNumber = parameter(hit, kAXLineForIndexParameterizedAttribute, NSNumber(value: charRange.location)) as? NSNumber,
              lineNumber.intValue >= 0,
              let line = rangeResult(parameter(hit, kAXRangeForLineParameterizedAttribute, lineNumber)) else { return nil }
        if !lines.contains(line) { lines.append(line); lineNumbers.append(lineNumber.intValue) }
    }
    guard let element, let role = attribute(element, kAXRoleAttribute) as? String,
          [kAXStaticTextRole as String, kAXTextAreaRole as String].contains(role) else { return nil }
    var ancestor: AXUIElement? = element
    for _ in 0..<100 {
        guard let current = ancestor, let role = attribute(current, kAXRoleAttribute) as? String else { return nil }
        let subrole = attribute(current, kAXSubroleAttribute) as? String ?? ""
        let forbidden = ["AXSecureTextField", "AXTable", "AXOutline", "AXGrid", "AXRow", "AXCell"]
        if forbidden.contains(role) || forbidden.contains(subrole) { return nil }
        if role == kAXWindowRole as String || role == kAXApplicationRole as String { ancestor = nil; break }
        guard let parent = attribute(current, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return nil }
        ancestor = (parent as! AXUIElement)
        AXUIElementSetMessagingTimeout(ancestor!, 0.2)
    }
    guard ancestor == nil else { return nil }
    // Explore neighboring source lines, including gaps between OCR anchors. A line's
    // AX bounds establish vertical intersection; individual glyphs are verified below.
    // A bounded scan fails closed when AX cannot describe an adjacent line.
    if !requireTightRow {
        guard let number = attribute(element, kAXNumberOfCharactersAttribute) as? NSNumber,
              number.intValue > 0, let firstNumber = lineNumbers.min(),
              let lastNumber = lineNumbers.max(), lastNumber - firstNumber < 200 else { return nil }
        let characterCount = number.intValue
        guard lastNumber <= characterCount else { return nil }
        func sourceLine(_ number: Int) -> NSRange? {
            guard number >= 0, let line = rangeResult(parameter(element, kAXRangeForLineParameterizedAttribute, NSNumber(value: number))),
                  line.length > 0, line.location < characterCount,
                  line.length <= characterCount - line.location else { return nil }
            return line
        }
        func verticalIntersection(_ line: NSRange) -> Bool? {
            guard let box = bounds(element, line), !box.isEmpty else { return nil }
            return box.maxY > rect.minY && box.minY < rect.maxY
        }
        var all: [NSRange] = []
        for number in firstNumber...lastNumber {
            guard let line = sourceLine(number), let intersects = verticalIntersection(line), intersects else { return nil }
            all.append(line)
        }
        var lower = firstNumber
        while lower > 0 {
            guard all.count < 200, let line = sourceLine(lower - 1),
                  let intersects = verticalIntersection(line) else { return nil }
            if !intersects { break }
            all.insert(line, at: 0)
            lower -= 1
        }
        var upper = lastNumber
        while let last = all.last, NSMaxRange(last) < characterCount {
            guard all.count < 200, let line = sourceLine(upper + 1),
                  let intersects = verticalIntersection(line) else { return nil }
            if !intersects { break }
            all.append(line)
            upper += 1
        }
        for index in 1..<all.count {
            guard NSMaxRange(all[index - 1]) == all[index].location else { return nil }
        }
        lines = all
    }
    lines.sort { $0.location < $1.location }
    guard let start = lines.first?.location, let end = lines.last,
          end.length <= Int.max - end.location else { return nil }
    let length = NSMaxRange(end) - start
    guard length > 0, length <= 4000,
          lines.allSatisfy({ $0.location - start <= length && $0.length <= length - ($0.location - start) }),
          let span = rangeValue(NSRange(location: start, length: length)),
          let value = parameter(element, kAXStringForRangeParameterizedAttribute, span) as? String,
          (value as NSString).length == length else { return nil }
    let source = value as NSString
    lines = lines.map { NSRange(location: $0.location - start, length: $0.length) }
    func absolute(_ range: NSRange) -> NSRange {
        NSRange(location: start + range.location, length: range.length)
    }
    var included: [NSRange] = []
    var coverage = CGRect.null
    for line in lines {
        var index = line.location
        while index < NSMaxRange(line) {
            let character = source.rangeOfComposedCharacterSequence(at: index)
            guard NSMaxRange(character) <= NSMaxRange(line), let box = bounds(element, absolute(character)) else { return nil }
            let text = source.substring(with: character)
            if text.rangeOfCharacter(from: .newlines) != nil {
                index = NSMaxRange(character)
                continue
            }
            if !box.isEmpty && box.intersects(rect) {
                if allowRectangle && !rect.contains(CGPoint(x: box.midX, y: box.midY)) {
                    index = NSMaxRange(character)
                    continue
                }
                // A character centered in the selection must be fully enclosed.
                guard rect.contains(box) else { return nil }
                guard hasTime() else { return nil }
                var hit: AXUIElement?
                guard AXUIElementCopyElementAtPosition(system, Float(box.midX), Float(box.midY), &hit) == .success,
                      let hit, CFEqual(hit, element) else { return nil }
                included.append(character)
                coverage = coverage.union(box)
            } else if !box.isEmpty && text.rangeOfCharacter(from: .newlines) == nil {
                // Other characters on this line may be outside the selection.
            }
            index = NSMaxRange(character)
        }
    }
    guard let first = included.first, let last = included.last else { return nil }
    if requireTightRow {
        guard lines.count == 1, !coverage.isEmpty else { return nil }
        let allowed = coverage.insetBy(dx: -coverage.height * 0.5, dy: -coverage.height * 0.25)
        guard allowed.contains(rect) else { return nil }
    }
    let selected = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
    if let visible = attribute(element, kAXVisibleCharacterRangeAttribute) {
        guard let visibleRange = rangeResult(visible), NSIntersectionRange(visibleRange, absolute(selected)) == absolute(selected) else { return nil }
    } else if role == kAXTextAreaRole as String {
        return nil
    }
    // Every non-newline character between the endpoints must be represented and fully
    // inside the selection. This rejects gaps, clipped rows and missing OCR anchors.
    var index = selected.location
    var includedIndex = 0
    var contiguous = true
    while index < NSMaxRange(selected) {
        let character = source.rangeOfComposedCharacterSequence(at: index)
        if includedIndex < included.count && included[includedIndex] == character {
            includedIndex += 1
        } else if source.substring(with: character).rangeOfCharacter(from: .newlines) == nil {
            guard allowRectangle else { return nil }
            contiguous = false
        }
        index = NSMaxRange(character)
    }
    guard hasTime() else { return nil }
    if !contiguous {
        var rows: [String] = []
        var cursor = 0
        for line in lines where NSIntersectionRange(line, selected).length > 0 {
            let begin = cursor
            while cursor < included.count && NSLocationInRange(included[cursor].location, line) { cursor += 1 }
            let pieces = included[begin..<cursor]
            guard let head = pieces.first, let tail = pieces.last else { rows.append(""); continue }
            let span = NSRange(location: head.location, length: NSMaxRange(tail) - head.location)
            guard pieces.reduce(0, { $0 + $1.length }) == span.length else { return nil }
            rows.append(source.substring(with: span))
        }
        guard cursor == included.count else { return nil }
        let item = NSPasteboardItem()
        return item.setString(rows.joined(separator: "\n"), forType: .string) ? item : nil
    }
    let text = source.substring(with: selected)
    let item = NSPasteboardItem()
    guard item.setString(text, forType: .string) else { return nil }
    if let range = rangeValue(absolute(selected)),
       let attributed = parameter(element, kAXAttributedStringForRangeParameterizedAttribute, range) as? NSAttributedString,
       attributed.string == text,
       let data = try? attributed.data(from: NSRange(location: 0, length: attributed.length),
                                       documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
        item.setData(data, forType: .rtf)
    }
    return item
}

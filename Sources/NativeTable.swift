import AppKit
import ApplicationServices

// AX and Quartz both use global top-left-origin screen coordinates here.
// OCR rectangles identify occupied cells, but never supply the returned text.
func nativeTableTSV(in rect: CGRect, lineRects: [CGRect]) -> String? {
    guard AXIsProcessTrusted(), !rect.isEmpty, !rect.isNull, !rect.isInfinite,
          !lineRects.isEmpty, lineRects.count <= 200,
          lineRects.allSatisfy({ !$0.isEmpty && !$0.isInfinite && rect.contains($0) }) else { return nil }
    let deadline = ProcessInfo.processInfo.systemUptime + 2
    func timeLeft() -> Bool { ProcessInfo.processInfo.systemUptime < deadline }
    let system = AXUIElementCreateSystemWide()
    // The system-wide element's timeout is the process's global one: put it back when done.
    AXUIElementSetMessagingTimeout(system, 0.15)
    defer { AXUIElementSetMessagingTimeout(system, 0) }
    func get(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        guard timeLeft() else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }
    func elements(_ element: AXUIElement, _ name: String) -> [AXUIElement]? {
        guard let value = get(element, name), CFGetTypeID(value) == CFArrayGetTypeID(),
              let array = value as? [AnyObject], array.count <= 250 else { return nil }
        var result: [AXUIElement] = []
        for value in array {
            guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            let child = value as! AXUIElement
            AXUIElementSetMessagingTimeout(child, 0.15)
            result.append(child)
        }
        return result
    }
    func parent(_ element: AXUIElement) -> AXUIElement? {
        guard let value = get(element, kAXParentAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let result = value as! AXUIElement
        AXUIElementSetMessagingTimeout(result, 0.15)
        return result
    }
    func role(_ element: AXUIElement) -> String? { get(element, kAXRoleAttribute) as? String }
    func safe(_ element: AXUIElement) -> Bool {
        guard let role = role(element) else { return false }
        let subrole = get(element, kAXSubroleAttribute) as? String ?? ""
        return role != "AXSecureTextField" && subrole != "AXSecureTextField"
    }
    func frame(_ element: AXUIElement) -> CGRect? {
        guard let p = get(element, kAXPositionAttribute), let s = get(element, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero; var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        let result = CGRect(origin: point, size: size)
        return result.isEmpty || result.isNull || result.isInfinite ? nil : result
    }
    func index(_ cell: AXUIElement, _ name: String) -> Int? {
        guard let value = get(cell, name), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length == 1 else { return nil }
        return range.location
    }
    func hit(_ point: CGPoint) -> AXUIElement? {
        guard timeLeft() else { return nil }
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element) == .success,
              let element else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.15)
        return element
    }
    // Ascend from a visible point, validating the entire chain up to the table.
    func cellAndTable(_ point: CGPoint) -> (AXUIElement, AXUIElement)? {
        guard var current = hit(point) else { return nil }
        var cell: AXUIElement?
        for _ in 0..<30 {
            guard safe(current), let currentRole = role(current) else { return nil }
            if currentRole == "AXCell" { cell = current }
            if currentRole == "AXTable" { return cell.map { ($0, current) } }
            guard let next = parent(current) else { return nil }
            current = next
        }
        return nil
    }
    var table: AXUIElement?
    var anchorCells: [AXUIElement] = []
    for anchor in lineRects {
        guard let (cell, candidate) = cellAndTable(CGPoint(x: anchor.midX, y: anchor.midY)) else { return nil }
        if let table, !CFEqual(table, candidate) { return nil }
        table = candidate
        anchorCells.append(cell)
    }
    guard let table, let tableFrame = frame(table), tableFrame.contains(rect),
          let rows = elements(table, "AXVisibleRows"), !rows.isEmpty, rows.count <= 100 else { return nil }
    // Reject secure ancestors and nested tables.
    var ancestor = table
    var reachedWindow = false
    for _ in 0..<30 {
        guard safe(ancestor), let r = role(ancestor) else { return nil }
        if r == kAXWindowRole as String || r == kAXApplicationRole as String { reachedWindow = true; break }
        guard let next = parent(ancestor) else { return nil }
        ancestor = next
    }
    guard reachedWindow else { return nil }

    struct Cell { let element: AXUIElement; let row: Int; let column: Int; let text: String }
    var selected: [Cell] = []
    for row in rows {
        guard safe(row), role(row) == "AXRow", let children = elements(row, kAXChildrenAttribute), children.count <= 100 else { return nil }
        for cell in children {
            guard safe(cell), role(cell) == "AXCell", let box = frame(cell) else { return nil }
            guard box.intersects(rect) else { continue }
            // A selected cell must be entirely onscreen and wholly inside the rectangle.
            guard rect.contains(box), let rowIndex = index(cell, "AXRowIndexRange"),
                  let columnIndex = index(cell, "AXColumnIndexRange") else { return nil }
            // Require hit testing at center and four corners to resolve to this exact cell.
            for (x, y) in [(0.1, 0.1), (0.9, 0.1), (0.5, 0.5), (0.1, 0.9), (0.9, 0.9)] {
                guard let (visibleCell, visibleTable) = cellAndTable(CGPoint(x: box.minX + box.width * x, y: box.minY + box.height * y)),
                      CFEqual(visibleCell, cell), CFEqual(visibleTable, table) else { return nil }
            }
            // A value without text geometry can include clipped or hidden content.
            // Require a single static-text child with bounds for its entire value.
            guard let descendants = elements(cell, kAXChildrenAttribute), descendants.count <= 1 else { return nil }
            let text: String
            if let child = descendants.first {
                guard safe(child), role(child) == kAXStaticTextRole as String,
                      let childFrame = frame(child), box.contains(childFrame), rect.contains(childFrame),
                      let value = get(child, kAXValueAttribute) as? String else { return nil }
                if let direct = get(cell, kAXValueAttribute) as? String, direct != value { return nil }
                if !value.isEmpty {
                    var range = CFRange(location: 0, length: (value as NSString).length)
                    if let visible = get(child, kAXVisibleCharacterRangeAttribute) {
                        guard CFGetTypeID(visible) == AXValueGetTypeID() else { return nil }
                        var visibleRange = CFRange()
                        guard AXValueGetValue(visible as! AXValue, .cfRange, &visibleRange),
                              visibleRange.location == 0, visibleRange.length >= range.length else { return nil }
                    }
                    guard let rangeValue = AXValueCreate(.cfRange, &range), timeLeft() else { return nil }
                    var result: CFTypeRef?
                    guard AXUIElementCopyParameterizedAttributeValue(child, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                                     rangeValue, &result) == .success,
                          let result, CFGetTypeID(result) == AXValueGetTypeID() else { return nil }
                    var textBounds = CGRect.zero
                    guard AXValueGetValue(result as! AXValue, .cgRect, &textBounds), !textBounds.isEmpty,
                          childFrame.contains(textBounds), box.contains(textBounds), rect.contains(textBounds) else { return nil }
                }
                text = value
            } else {
                guard let direct = get(cell, kAXValueAttribute) as? String, direct.isEmpty else { return nil }
                text = ""
            }
            guard !text.contains("\t"), !text.contains("\n"), !text.contains("\r") else { return nil }
            if !text.isEmpty && !anchorCells.contains(where: { CFEqual($0, cell) }) { return nil }
            selected.append(Cell(element: cell, row: rowIndex, column: columnIndex, text: text))
            guard selected.count <= 100 else { return nil }
        }
    }
    guard !selected.isEmpty, anchorCells.allSatisfy({ anchor in selected.contains { CFEqual($0.element, anchor) } }),
          let minRow = selected.map(\.row).min(), let maxRow = selected.map(\.row).max(),
          let minColumn = selected.map(\.column).min(), let maxColumn = selected.map(\.column).max(),
          maxRow - minRow < 100, maxColumn - minColumn < 100,
          (maxRow - minRow + 1) * (maxColumn - minColumn + 1) == selected.count else { return nil }
    var output: [String] = []
    for row in minRow...maxRow {
        var fields: [String] = []
        for column in minColumn...maxColumn {
            let matches = selected.filter { $0.row == row && $0.column == column }
            guard matches.count == 1 else { return nil }
            fields.append(matches[0].text)
        }
        output.append(fields.joined(separator: "\t"))
    }
    return timeLeft() ? output.joined(separator: "\n") : nil
}

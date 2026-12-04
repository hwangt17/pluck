import AppKit

// RTF-only editors need real table cells. Tabs and paragraph stops lose the
// structure when one cell is empty or the surrounding document changes font.
func addRichTable(to item: NSPasteboardItem) {
    guard item.data(forType: .rtf) == nil, let tsv = item.string(forType: tabularType) else { return }
    let rows = tsv.components(separatedBy: "\n").map { $0.components(separatedBy: "\t") }
    guard let columns = rows.first?.count, columns > 0, columns <= 256,
          rows.count <= 4000 / columns, rows.allSatisfy({ $0.count == columns }) else { return }
    let table = NSTextTable()
    table.numberOfColumns = columns
    table.collapsesBorders = true
    let doc = NSMutableAttributedString()
    for (r, row) in rows.enumerated() {
        for (c, value) in row.enumerated() {
            let cell = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
            cell.setWidth(0.5, type: .absoluteValueType, for: .border)
            cell.setBorderColor(.lightGray)
            cell.setWidth(3, type: .absoluteValueType, for: .padding)
            let paragraph = NSMutableParagraphStyle()
            paragraph.textBlocks = [cell]
            doc.append(NSAttributedString(string: value + "\n", attributes: [.paragraphStyle: paragraph]))
        }
    }
    if let data = try? doc.data(from: NSRange(location: 0, length: doc.length),
                                documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
        item.setData(data, forType: .rtf)
    }
}

func tablePasteItem(tsv source: String) -> NSPasteboardItem {
    let item = NSPasteboardItem()
    // Windows-style CRLF (or old Mac CR) rows would leave a stray \r in every last cell.
    let tsv = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    let rows = tsv.components(separatedBy: "\n")
    let body = rows.map { row in
        let cells = row.components(separatedBy: "\t").map { value in
            let escaped = value.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            return "<td>\(escaped)</td>"
        }
        return "<tr>" + cells.joined() + "</tr>"
    }
    let html = "<meta charset=\"utf-8\"><table>" + body.joined() + "</table>"
    item.setData(Data(html.utf8), forType: .html)
    item.setString(tsv, forType: tabularType)
    item.setString(tsv, forType: .string)
    addRichTable(to: item)
    return item
}

// Wrapped cells have a different reading order in the OCR lines than they have
// in a spreadsheet. Compare the visible content without relying on reading order.
func tableContentMatches(_ table: String, _ optical: String) -> Bool {
    func counts(_ text: String) -> [Character: Int] {
        var result = [Character: Int]()
        for ch in text where ch.isLetter || ch.isNumber { result[ch, default: 0] += 1 }
        return result
    }
    let a = counts(table), b = counts(optical)
    let count = max(a.values.reduce(0,+), b.values.reduce(0,+))
    guard count > 0 else { return false }
    let common = a.reduce(0) { $0 + min($1.value, b[$1.key] ?? 0) }
    return Double(common) >= Double(count) * 0.87
}

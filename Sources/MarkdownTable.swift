import AppKit

let tabularType = NSPasteboard.PasteboardType("public.tab-separated-values-text")

// ScreenCopy's OCR represents each cell as a single line of TSV.
func markdownTable(from tsv: String) -> String? {
    var rows = tsv.replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
    if rows.last == "" { rows.removeLast() }
    guard let first = rows.first, rows.count <= 50_000 else { return nil }
    let columns = first.components(separatedBy: "\t").count
    guard columns <= 256, !tsv.isEmpty else { return nil }

    func format(_ cells: [String]) -> String {
        let escaped = cells.map { cell in
            var output = ""
            for ch in cell {
                switch ch {
                case "&": output += "&amp;"
                case "<": output += "&lt;"
                case ">": output += "&gt;"
                case "\\", "|", "*", "_", "`", "[", "]", "~": output += "\\" + String(ch)
                default: output.append(ch)
                }
            }
            return output
        }
        return "| " + escaped.joined(separator: " | ") + " |"
    }

    var lines = [String]()
    for (index, row) in rows.enumerated() {
        let cells = row.components(separatedBy: "\t")
        guard cells.count == columns else { return nil }
        lines.append(format(cells))
        if index == 0 { lines.append("| " + Array(repeating: "---", count: columns).joined(separator: " | ") + " |") }
    }
    return lines.joined(separator: "\n")
}

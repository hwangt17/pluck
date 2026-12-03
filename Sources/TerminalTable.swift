import Foundation

/// Extracts cells only from consistently delimited boxed or Markdown tables.
func terminalTableTSV(_ text: String) -> String? {
    let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard lines.count >= 3 else { return nil }
    var rows: [[String]] = []
    var hasRule = false
    var delimiter: Character?
    for line in lines {
        let chars = Array(line)
        let ruleChars = CharacterSet(charactersIn: " +-─━═┼┬┴├┤┌┐└┘╋┳┻┣┫┏┓┗┛╔╗╚╝╠╣╦╩╬│┃║")
        if line.unicodeScalars.allSatisfy({ ruleChars.contains($0) }),
           line.contains(where: { "-─━═".contains($0) }) {
            hasRule = true
            continue
        }
        guard let first = chars.first, first == "|" || first == "│" || first == "┃" || first == "║",
              chars.last == first, chars.count >= 3,
              delimiter == nil || delimiter == first else { return nil }
        delimiter = first
        // An escaped Markdown pipe is cell content, not a separator.
        var cells: [String] = [], cell = "", escaped = false
        for ch in chars.dropFirst().dropLast() {
            if escaped {
                if ch != first && ch != "\\" { cell.append("\\") }
                cell.append(ch); escaped = false; continue
            }
            if ch == "\\" { escaped = true; continue }
            if ch == first { cells.append(cell.trimmingCharacters(in: .whitespaces)); cell = "" }
            else { cell.append(ch) }
        }
        guard !escaped else { return nil }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        guard cells.count >= 2 else { return nil }
        let markdownRule = first == "|" && cells.allSatisfy { cell in
            let value = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            return value.count >= 3 && value.allSatisfy { $0 == "-" }
        }
        if markdownRule { hasRule = true; continue }
        guard !cells.contains(where: { $0.contains("\t") }) else { return nil }
        rows.append(cells)
    }
    guard hasRule, rows.count >= 2, let count = rows.first?.count,
          rows.allSatisfy({ $0.count == count }) else { return nil }
    return rows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
}

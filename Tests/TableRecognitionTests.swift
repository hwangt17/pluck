import AppKit

// Run: swiftc -swift-version 5 Sources/Recognition.swift Tests/TableRecognitionTests.swift -o /tmp/screencopy-table-tests && /tmp/screencopy-table-tests
@main struct TableRecognitionTests {
    static func image(_ rows: [[String]]) -> CGImage {
        let image = NSImage(size: NSSize(width: 1200, height: 420))
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 1200, height: 420).fill()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor.black]
        for (row, cells) in rows.enumerated() {
            for (column, cell) in cells.enumerated() where !cell.isEmpty {
                let text = cell as NSString
                let x: CGFloat = column == 0 ? 30 : column == 1 ? 650 - text.size(withAttributes: attrs).width : 800
                text.draw(at: NSPoint(x: x, y: CGFloat(355 - row * 44)), withAttributes: attrs)
            }
        }
        image.unlockFocus()
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }
    static func main() throws {
        let rows = [["Product Name", "Amount", "Status"], ["Large green apple", "1,250", "In stock"], ["Tea", "25", ""], ["", "", "Pending"], ["Coffee beans", "9,800", "Ready"], ["한국 상품", "300", "완료"]]
        let img = image(rows)
        let sparseRows = [["Product Name", "Amount", "Status"], ["Apple", "", ""], ["", "125", ""], ["", "", "Ready"]]
        let sparse = image(sparseRows)
        let sparseText = try recognizeCapture(sparse, asTable: true).string(forType: .string) ?? ""
        print("sparse explicit:\n\(sparseText)")
        precondition(sparseText == sparseRows.map { $0.joined(separator: "\t") }.joined(separator: "\n"), "sparse cells")
        let sparseAuto = try recognizeCapture(sparse, asTable: false)
        precondition(sparseAuto.string(forType: .init("public.tab-separated-values-text")) == nil, "sparse prose must not be auto-classified")
        for automatic in [false, true] {
            let item = try recognizeCapture(img, asTable: !automatic)
            let actual = item.string(forType: .string) ?? ""
            print("automatic=\(automatic)\n\(actual)")
            precondition(actual == rows.map { $0.joined(separator: "\t") }.joined(separator: "\n"), "cell alignment")
            precondition(item.string(forType: .init("public.tab-separated-values-text")) == actual, "TSV format")
            let html = String(data: item.data(forType: .html) ?? Data(), encoding: .utf8) ?? ""
            precondition(html.contains("<td></td><td></td><td>Pending</td>"), "sparse HTML cells")
        }
        // Two bodies with both outer cells occupied can otherwise bridge the
        // interior gaps and collapse real header columns into the same output cell.
        let bridging = [["Stage", "Goal", "Your part"], ["Plan", "", "Review"], ["Build", "", "Test"], ["", "125", ""]]
        let parsed = try recognizeCapture(image(bridging), asTable: true)
        precondition(parsed.string(forType: .string) == bridging.map { $0.joined(separator: "\t") }.joined(separator: "\n"))
        print("Table recognition tests passed")
    }
}

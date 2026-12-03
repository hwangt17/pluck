import AppKit

// Run: swiftc -swift-version 5 Sources/{Recognition,DocumentTable}.swift Tests/DocumentTableTests.swift -o /tmp/screencopy-document-table-tests && /tmp/screencopy-document-table-tests
@main struct DocumentTableTests {
    static func image(outside: Bool = false, ruled: Bool = true) -> CGImage {
        let image = NSImage(size: NSSize(width: 1400, height: 600)); image.lockFocus()
        NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 1400, height: 600).fill()
        let xs: [CGFloat] = [20,170,380,780,1120,1380], ys: [CGFloat] = [550,485,365,245,125]
        NSColor.black.setStroke()
        for x in xs { let path = NSBezierPath(); path.move(to: NSPoint(x: x, y: 125)); path.line(to: NSPoint(x: x, y: 550)); if ruled { path.stroke() } }
        for y in ys { let path = NSBezierPath(); path.move(to: NSPoint(x: 20, y: y)); path.line(to: NSPoint(x: 1380, y: y)); if ruled { path.stroke() } }
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black]
        let rows = [["", "Stage", "Goal", "Done when", "Your part"], ["1", "Plan", "Understand the task\nand choose a goal", "The goal is clear", "Ask questions"], ["", "Build", "Create the first\nworking version", "Tests pass\nand users can try it", "Review results"], ["3", "Finish", "Ship it", "Ready", ""]]
        for (row, cells) in rows.enumerated() { for (column, value) in cells.enumerated() {
            (value as NSString).draw(in: NSRect(x: xs[column]+8, y: ys[row+1]+8, width: xs[column+1]-xs[column]-16, height: ys[row]-ys[row+1]-16), withAttributes: attributes)
        } }
        if outside { ("Unrelated content" as NSString).draw(at: NSPoint(x: 30, y: 50), withAttributes: attributes) }
        image.unlockFocus(); return image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    }
    static func main() {
        guard #available(macOS 26.0, *) else { precondition(documentTableTSV(image()) == nil); print("unsupported OS: skipped"); return }
        let actual = documentTableTSV(image())
        print("structured output:\n\(actual ?? "nil")")
        let expected = "\tStage\tGoal\tDone when\tYour part\n1\tPlan\tUnderstand the task and choose a goal\tThe goal is clear\tAsk questions\n\tBuild\tCreate the first working version\tTests pass and users can try it\tReview results\n3\tFinish\tShip it\tReady\t"
        precondition(actual == expected, "table rows, wrapped cells, or empty cells differ")
        let unruled = try! recognizeCapture(image(ruled: false), asTable: true)
        precondition(unruled.string(forType: .string)?.components(separatedBy: "\n").allSatisfy { $0.components(separatedBy: "\t").count == 5 } == true, "unruled table columns")
        precondition(documentTableTSV(image(outside: true)) == nil, "partial table should be rejected")
        if CommandLine.arguments.count > 1 {
            let source = NSImage(contentsOfFile: CommandLine.arguments[1])!
            let screenshot = source.cgImage(forProposedRect: nil, context: nil, hints: nil)!
            let result = documentTableTSV(screenshot) ?? ""
            let rows = result.components(separatedBy: "\n").map { $0.components(separatedBy: "\t") }
            precondition(rows.count == 9 && rows.allSatisfy { $0.count == 5 })
            precondition(rows.map { $0[0] } == ["#", "0", "0'", "1", "2", "3", "4", "5", "6"])
            precondition(rows[5][4].hasPrefix("Approve the quote."))
            precondition(!rows[5][3].contains("Approve the quote."))
            print("screenshot first column and Checkpoint cells passed")
        }
        print("Document table tests passed")
    }
}

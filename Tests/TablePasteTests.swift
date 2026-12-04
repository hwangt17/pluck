import AppKit

@main struct TablePasteTests {
    static func main() throws {
        _ = NSApplication.shared
        let tsv = "\tStage\tGoal\tDone when\tYour part\n1\t계획\tChoose <A> & B\tReady\t\n2\tBuild\t\tPassed\tReview"
        let item = tablePasteItem(tsv: tsv)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let store = ClipStore(board: board, directory: dir)
        board.clearContents()
        precondition(board.writeObjects([item]))
        store.captureNow()
        store.flush()
        let history = ClipStore(board: board, directory: dir)
        precondition(history.restore(history.entries[0]))
        precondition(board.string(forType: tabularType) == tsv && board.string(forType: .string) == tsv)
        let editor = NSTextView()
        editor.isRichText = true
        precondition(editor.readSelection(from: board, type: .rtf))
        let pasted = editor.attributedString()
        var cells = [[String]](repeating: [String](repeating: "", count: 5), count: 3)
        var blockCount = 0
        pasted.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: pasted.length)) { style, range, _ in
            if let cell = (style as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock {
                cells[cell.startingRow][cell.startingColumn] = (pasted.string as NSString).substring(with: range).trimmingCharacters(in: .newlines)
                blockCount += 1
            }
        }
        precondition(blockCount == 15 && cells.map { $0.joined(separator: "\t") }.joined(separator: "\n") == tsv)
        if CommandLine.arguments.count == 2 {
            try board.data(forType: .html)!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
        }
        print("All 15 cells, including the empty top-left cell, survived clipboard history and rich paste.")
    }
}

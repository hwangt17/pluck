import AppKit

// Run: ./test.sh (compiles Tools/main.swift without its pasteboard-writing tail, so the clipboard is untouched)
@main enum CLIRenderTests {
    static func main() throws {
        _ = NSApplication.shared
        let source = "한글 출력 \u{1b}[1mbold\u{1b}[0m"
        let (plain, html) = try render(source)
        precondition(plain == "한글 출력 bold", "plain text: \(plain)")
        precondition(html.hasPrefix("<meta charset=\"utf-8\">"), "HTML declares no charset")
        // Rich-text targets decode pasteboard HTML without a transport charset.
        let decoded = try NSAttributedString(data: Data(html.utf8), options: [.documentType: NSAttributedString.DocumentType.html], documentAttributes: nil)
        precondition(decoded.string.contains("한글 출력"), "Korean decoded as: \(decoded.string)")
        print("CLI render tests passed")
    }
}

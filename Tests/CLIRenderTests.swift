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

        // Charset designations (tput sgr0 emits ESC ( B) and other non-SGR escapes leave no residue.
        for input in ["\u{1b}(Bplain\u{1b}[m", "\u{1b})0plain", "\u{1b}#8plain", "\u{1b}7plain\u{1b}8", "\u{1b}=plain\u{1b}>",
                      "\u{1b}]0;title\u{7}plain", "\u{1b}]8;;https://example.com\u{1b}\\plain\u{1b}]8;;\u{1b}\\", "\u{1b}Pq#0\u{1b}\\plain"] {
            let (text, _) = try render(input)
            precondition(text == "plain", "\(input.debugDescription) left \(text.debugDescription)")
        }

        // Colon SGR forms set colours and do not reset bold.
        let (_, colon) = try render("\u{1b}[1m\u{1b}[38:2::255:0:0mred\u{1b}[0m")
        precondition(colon.contains("font-weight:bold;color:#ff0000"), "colon truecolor with colour-space slot: \(colon)")
        let (_, colonNoSpace) = try render("\u{1b}[1;38:2:0:128:255mx")
        precondition(colonNoSpace.contains("font-weight:bold;color:#0080ff"), "colon truecolor without slot: \(colonNoSpace)")
        let (_, indexed) = try render("\u{1b}[1m\u{1b}[48:5:196mx")
        precondition(indexed.contains("font-weight:bold;background-color:#ff0000"), "colon 256-colour: \(indexed)")
        let (_, curly) = try render("\u{1b}[1m\u{1b}[4:3mx\u{1b}[4:0my")
        precondition(curly.contains("font-weight:bold;text-decoration:underline\">x") && curly.contains("font-weight:bold\">y"), "underline styles: \(curly)")
        // Underline colour (58) consumes its arguments instead of reading the final 0 as a reset.
        let (_, underlineColour) = try render("\u{1b}[1;58;2;255;0;0mx")
        precondition(underlineColour.contains("font-weight:bold"), "58;2;r;g;b kept bold: \(underlineColour)")
        let (_, semicolon) = try render("\u{1b}[38;5;46;1mx")
        precondition(semicolon.contains("font-weight:bold;color:#00ff00"), "semicolon 256-colour then bold: \(semicolon)")
        let (_, reset) = try render("\u{1b}[1mx\u{1b}[;3my")
        precondition(reset.contains("font-style:italic\">y") && !reset.contains("bold;font-style"), "empty field resets: \(reset)")

        // Carriage-return progress lines keep their last segment, with earlier styling.
        let (progress, progressHTML) = try render("Downloading  10%\rDownloading  55%\rDownloading 100%\ndone\n")
        precondition(progress == "Downloading 100%\ndone\n", "progress: \(progress.debugDescription)")
        precondition(!progressHTML.contains("10%"), "overwritten segments gone from HTML")
        let (styled, styledHTML) = try render("\u{1b}[32mworking…\rfinished\u{1b}[0m")
        precondition(styled == "finished" && styledHTML.contains("color:#00aa00\">finished"), "style carried: \(styledHTML)")
        let (trailing, _) = try render("50%\r100%\r\nnext")
        precondition(trailing == "100%\nnext", "CRLF is a newline: \(trailing.debugDescription)")
        let (spinner, _) = try render("result\r")
        precondition(spinner == "result", "trailing \\r keeps the text: \(spinner.debugDescription)")

        // Backspaces remove the previous character (man-page overstrike, typo fixes); stray controls go.
        let (overstrike, _) = try render("N\u{8}NA\u{8}AM\u{8}ME\u{8}E _\u{8}u_\u{8}s_\u{8}e")
        precondition(overstrike == "NAME use", "overstrike: \(overstrike.debugDescription)")
        let (across, _) = try render("ab\u{1b}[1m\u{8}c")
        precondition(across == "ac", "backspace across a style change: \(across.debugDescription)")
        let (bell, _) = try render("a\u{7}b\u{1b}")
        precondition(bell == "ab", "BEL and a lone ESC dropped: \(bell.debugDescription)")
        let (tabs, _) = try render("a\tb")
        precondition(tabs == "a\tb", "tabs kept")

        // Arguments: help to stdout with exit 0; anything else is an error.
        precondition(parseArguments(["--help"], stdinIsTerminal: true) == .help)
        precondition(parseArguments(["-h"], stdinIsTerminal: false) == .help)
        precondition(parseArguments([], stdinIsTerminal: false) == .run)
        guard case .failure(let unknown) = parseArguments(["-x"], stdinIsTerminal: false) else { preconditionFailure("-x accepted") }
        precondition(unknown.contains("unknown argument '-x'") && unknown.contains("Usage:"), unknown)
        guard case .failure(let terminal) = parseArguments([], stdinIsTerminal: true) else { preconditionFailure("terminal stdin accepted") }
        precondition(terminal.contains("Pipe a command"), terminal)

        // Input: invalid UTF-8 is repaired, not rejected; empty and binary input get their own messages.
        precondition(decodeInput(Data()) == .empty)
        precondition(decodeInput(Data([0x61, 0x00, 0x62])) == .binary)
        precondition(decodeInput(Data("ok".utf8)) == .text("ok", repaired: false))
        precondition(decodeInput(Data([0x61, 0xff, 0x62])) == .text("a\u{fffd}b", repaired: true))
        print("CLI render tests passed")
    }
}

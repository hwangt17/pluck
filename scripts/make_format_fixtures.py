#!/usr/bin/env python3
"""Builds Tests/Fixtures/CopyFormat/{tmux,ink}/*.fixture for Tests/CopyFormatTests.swift.

tmux fixtures are real: each source text is printed in a PRIVATE tmux server
(`tmux -L pluckfmt -f /dev/null`, never the user's), at widths 60/80/100/140.
`capture-pane -p` gives the hard rows a terminal selection copies; `-J` gives tmux's
joined text (what Pluck reads back); the source file is the truth. Three shapes per
capture: full rows, a stream that starts and ends mid-row, and a clipped rectangle
(a do-no-harm case: it must not be joined).

Ink fixtures mimic Claude Code's rendering (2-cell margin, ⏺/⎿ marks, word-wrapped
paragraphs with hanging indents, lists, unfenced code, box tables, a long URL cut
at the edge). They are written from a structured source, so the truth is known.

The private server is stopped only with `tmux -L pluckfmt kill-server`.
Run: python3 -I scripts/make_format_fixtures.py
"""
import os
import subprocess
import sys
import time
import unicodedata

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FIX = os.path.join(ROOT, "Tests", "Fixtures", "CopyFormat")
SOCKET = "pluckfmt"
WIDTHS = [60, 80, 100, 140]


def tmux_binary():
    for path in ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux"]:
        if os.access(path, os.X_OK):
            return path
    sys.exit("tmux not found")


TMUX = tmux_binary()
ENV = dict(os.environ, LANG="en_US.UTF-8", LC_ALL="en_US.UTF-8")


def tmux(*args):
    return subprocess.run([TMUX, "-u", "-L", SOCKET, "-f", "/dev/null", *args], env=ENV,
                          capture_output=True, text=True, timeout=10).stdout


def cell(ch):
    if unicodedata.combining(ch):
        return 0
    return 2 if unicodedata.east_asian_width(ch) in ("W", "F") else 1


def width(text):
    return sum(cell(c) for c in text)


def wrap_rows(line, w):
    """How tmux wraps one logical line into rows of w cells: (row text, char offset)."""
    rows, current, used, start = [], "", 0, 0
    for i, ch in enumerate(line):
        c = cell(ch)
        if used + c > w:
            rows.append((current, start))
            current, used, start = "", 0, i
        current += ch
        used += c
    rows.append((current, start))
    return rows


def col_to_char(text, col):
    used = 0
    for i, ch in enumerate(text):
        if used >= col:
            return i
        used += cell(ch)
    return len(text)


def clip(text, a, b):
    out, used = "", 0
    for ch in text:
        if used >= a and used + cell(ch) <= b:
            out += ch
        used += cell(ch)
    return out


def write(kind, name, sections):
    folder = os.path.join(FIX, kind)
    os.makedirs(folder, exist_ok=True)
    body = []
    for key, value in sections:
        if key == "width":
            body.append("@@ width %d" % value)
            continue
        for line in value.split("\n"):
            assert not line.startswith("@@ "), name
        body.append("@@ " + key)
        body.append(value)
    body.append("@@ end")
    with open(os.path.join(folder, name + ".fixture"), "w", encoding="utf-8") as f:
        f.write("\n".join(body) + "\n")


def rstrip_lines(text):
    return "\n".join(l.rstrip(" ") for l in text.split("\n"))


def tmux_fixtures():
    sources = sorted(f for f in os.listdir(os.path.join(FIX, "source")) if f.endswith(".txt"))
    tmux("kill-server")
    count = 0
    try:
        for w in WIDTHS:
            for src in sources:
                path = os.path.join(FIX, "source", src)
                truth = open(path, encoding="utf-8").read().rstrip("\n")
                session = "s%d" % count
                count += 1
                tmux("new-session", "-d", "-s", session, "-x", str(w), "-y", "120", "cat '%s'; exec sleep 600" % path)
                rows = []
                for _ in range(50):
                    time.sleep(0.05)
                    rows = tmux("capture-pane", "-p", "-t", session).rstrip("\n").split("\n")
                    if rows and rows[-1].strip() and len("".join(rows)) > 10:
                        break
                joined = tmux("capture-pane", "-p", "-J", "-t", session).rstrip("\n")
                tmux("kill-session", "-t", session)
                while rows and not rows[-1].strip():
                    rows.pop()
                rows = [r.rstrip(" ") for r in rows]
                joined = rstrip_lines(joined).rstrip("\n")
                if joined != truth:
                    print("warning: -J differs from source for", src, w)
                name = "%s-%d" % (src[:-4], w)
                copied = "\n".join(rows)
                write("tmux", name + "-full", [("width", w), ("copied", copied), ("truth", truth), ("pane", joined)])
                # A stream from mid-row of the 2nd logical line to mid-row of the 2nd-to-last one.
                logical = truth.split("\n")
                simulated = [r for line in logical for r, _ in wrap_rows(line, w)]
                if [r.rstrip(" ") for r in simulated] == rows and len(logical) >= 3:
                    first, last = 1, len(logical) - 2
                    while first < len(logical) and not logical[first].strip():
                        first += 1
                    while last > first and not logical[last].strip():
                        last -= 1
                    if last > first:
                        r0 = wrap_rows(logical[first], w)
                        r1 = wrap_rows(logical[last], w)
                        c0 = min(4, width(r0[0][0]) - 1)
                        last_row, last_start = r1[-1]
                        c1 = max(1, width(last_row) - 3)
                        start_char = col_to_char(r0[0][0], c0)
                        end_char = last_start + col_to_char(last_row, c1)
                        truth_slice = "\n".join([logical[first][start_char:]] + logical[first + 1:last] + [logical[last][:end_char]])
                        before = sum(len(wrap_rows(l, w)) for l in logical[:first])
                        through = sum(len(wrap_rows(l, w)) for l in logical[:last + 1])
                        sel = rows[before:through]
                        sel[0] = sel[0][len(r0[0][0][:start_char]):]
                        tail = rows[through - 1]
                        cut = len(last_row[:col_to_char(last_row, c1)])
                        sel[-1] = tail[:cut] if len(sel) > 1 else sel[-1][:cut - start_char]
                        write("tmux", name + "-stream", [("width", w), ("copied", "\n".join(r.rstrip(" ") for r in sel)),
                                                         ("truth", truth_slice.rstrip(" ")), ("pane", joined)])
                else:
                    print("note: wrap simulation differs for", src, w, "- no stream shape")
                # A clipped rectangle (columns 0 ..< 55% of the width): must stay as it is.
                b = int(w * 0.55)
                rect = "\n".join(clip(r, 0, b).rstrip(" ") for r in rows)
                write("tmux", name + "-rect", [("width", w), ("copied", rect), ("truth", rect), ("pane", joined)])
    finally:
        tmux("kill-server")
        # tmux can leave the private socket file behind.
        sock = "/private/tmp/tmux-%d/%s" % (os.getuid(), SOCKET)
        if os.path.exists(sock):
            os.remove(sock)


# --- Claude Code (Ink) style ---------------------------------------------------------------

def wrap_words(text, w):
    """Word wrap at w cells; a word longer than w is cut (Ink's hard wrap)."""
    rows, current = [], ""
    for word in text.split(" "):
        while width(word) > w:
            if current:
                rows.append(current)
                current = ""
            cut, used = 0, 0
            for i, ch in enumerate(word):
                if used + cell(ch) > w:
                    break
                used += cell(ch)
                cut = i + 1
            rows.append(word[:cut])
            word = word[cut:]
        if not current:
            current = word
        elif width(current) + 1 + width(word) <= w:
            current += " " + word
        else:
            rows.append(current)
            current = word
    rows.append(current)
    return rows


def box_table(table, rule_every_row):
    cols = len(table[0])
    widths = [max(width(r[c]) for r in table) for c in range(cols)]
    def line(l, m, r):
        return l + m.join("─" * (x + 2) for x in widths) + r
    def row(cells):
        return "│" + "│".join(" " + c + " " * (widths[i] - width(c) + 1) for i, c in enumerate(cells)) + "│"
    out = [line("┌", "┬", "┐"), row(table[0]), line("├", "┼", "┤")]
    for i, r in enumerate(table[1:]):
        out.append(row(r))
        if rule_every_row and i < len(table) - 2:
            out.append(line("├", "┼", "┤"))
    out.append(line("└", "┴", "┘"))
    md = ["| " + " | ".join(table[0]) + " |", "| " + " | ".join(["---"] * cols) + " |"]
    md += ["| " + " | ".join(r) + " |" for r in table[1:]]
    return out, md


def render(blocks, pane):
    """Claude Code rows and the meant text for a list of blocks."""
    text_w = pane - 4  # text area: 2-cell margin on the left, 2 cells spare on the right
    rows, truth = [], []
    for block in blocks:
        kind = block[0]
        if kind == "msg":  # ("msg", [parts]) one assistant message; parts are blocks below
            first = True
            for part in block[1]:
                part_rows, part_truth = render_part(part, text_w)
                for i, r in enumerate(part_rows):
                    prefix = "⏺ " if first and i == 0 else "  "
                    rows.append((prefix + r).rstrip(" ") if r else "")
                truth += part_truth
                first = False
                rows.append("")
                truth.append("")
        elif kind == "tool":  # ("tool", "Bash(npm test)", [output lines])
            call_rows = wrap_words(block[1], text_w)
            rows.append("⏺ " + call_rows[0])
            rows += ["  " + r for r in call_rows[1:]]
            truth.append(block[1])
            for i, out in enumerate(block[2]):
                rows.append(("  ⎿  " if i == 0 else "     ") + out)
                truth.append("   " + out)
            rows.append("")
            truth.append("")
        elif kind == "user":
            wrapped = wrap_words(block[1], text_w)
            rows.append("> " + wrapped[0])
            rows += ["  " + r for r in wrapped[1:]]
            truth.append("> " + block[1])
            rows.append("")
            truth.append("")
    while rows and rows[-1] == "":
        rows.pop()
    while truth and truth[-1] == "":
        truth.pop()
    return rows, truth


def render_part(part, w):
    kind = part[0]
    if kind == "p":
        return wrap_words(part[1], w), [part[1]]
    if kind == "list":  # ("list", marker style, [items])
        rows, truth = [], []
        for n, item in enumerate(part[2]):
            marker = "- " if part[1] == "-" else "%d. " % (n + 1)
            wrapped = wrap_words(item, w - len(marker))
            rows.append(marker + wrapped[0])
            rows += [" " * len(marker) + r for r in wrapped[1:]]
            truth.append(marker + item)
        return rows, truth
    if kind == "code":
        return list(part[1]), list(part[1])
    if kind == "table":
        box, md = box_table(part[1], part[2])
        return box, md
    if kind == "h":
        return [part[1]], [part[1]]
    raise ValueError(kind)


INK = {
    "explain": [
        ("user", "why does the clipboard history lose formatting when I copy from tmux?"),
        ("msg", [
            ("p", "The terminal hands macOS whatever is drawn on the screen, row by row. tmux draws every row itself, so a long line that tmux wrapped arrives as two or three separate lines, and the spaces it uses to pad the right edge come along too."),
            ("p", "There are three ways to get the original back:"),
            ("list", "1", [
                "Ask tmux for the pane's text with capture-pane -J, which joins the rows it wrapped and keeps the real line breaks.",
                "Guess from the shape of the text: rows that end exactly at the pane's width were cut by the terminal.",
                "Use the terminal's own copy, which works without tmux but not through it."]),
            ("p", "Pluck tries the first and falls back to the second, so the copy pastes the way it looked before it was wrapped."),
        ]),
    ],
    "tooling": [
        ("tool", "Bash(git status --short && git log --oneline -3)", [
            "M Sources/ClipStore.swift",
            "?? Sources/CopyFormat.swift",
            "0b2d257 Fix a crash: windows size themselves"]),
        ("msg", [
            ("p", "Two files changed. ClipStore.swift now records the original copy before the fixed one replaces it, and CopyFormat.swift is new: it holds the engine and nothing that touches AppKit, so it can be tested on its own."),
            ("list", "-", [
                "Rows that tmux wrapped are joined from capture-pane -J when tmux is running.",
                "Paragraphs that Claude Code wrapped are joined when the next word would not have fit.",
                "Code, lists and tables keep their lines."]),
        ]),
    ],
    "code": [
        ("msg", [
            ("p", "Here is the polling change. While a terminal is in front the timer runs every tenth of a second, which costs almost nothing because it only reads the pasteboard's change count:"),
            ("code", [
                "func setFastPolling(_ fast: Bool) {",
                "    guard fast != isFast else { return }",
                "    isFast = fast",
                "    timer?.invalidate()",
                "    timer = nil",
                "    start()",
                "}"]),
            ("p", "Everything else stays at half a second, as before."),
        ]),
    ],
    "table": [
        ("msg", [
            ("p", "Here is how each terminal behaves when you copy a line that wrapped at the edge of the window:"),
            ("table", [["Terminal", "Joins its own wraps", "Through tmux"],
                       ["Terminal.app", "Yes", "No"],
                       ["iTerm2", "Yes", "No"],
                       ["Ghostty", "Yes", "No"]], True),
            ("p", "So the fix matters most when tmux is in the middle, which is how you work."),
        ]),
    ],
    "url": [
        ("msg", [
            ("p", "The pull request is ready for review at https://github.com/example1/pluck/pull/128/files#diff-6f1a2b3c4d5e6f708192a3b4c5d6e7f8091a2b3c4d5e6f708192a3b4c5d6e7f80 and the tests pass locally."),
            ("p", "I left the old behaviour behind a setting so you can compare the two."),
        ]),
    ],
    "korean": [
        ("msg", [
            ("p", "터미널에서 복사한 글은 창의 너비에서 줄이 끊기기 때문에, 다른 앱에 붙여 넣으면 문단이 여러 줄로 쪼개져 보입니다. 이 기능은 그 줄들을 다시 이어 붙입니다."),
            ("list", "-", ["목록과 코드는 그대로 둡니다.", "원래 글은 기록에 남아 있어서 언제든 되돌릴 수 있습니다."]),
        ]),
    ],
}


def ink_fixtures():
    for name, blocks in INK.items():
        for pane in [60, 80, 100, 140]:
            rows, truth = render(blocks, pane)
            fixture = "%s-%d" % (name, pane)
            write("ink", fixture + "-full", [("width", pane), ("copied", "\n".join(rows)), ("truth", "\n".join(truth)),
                                             ("pane", "\n".join(rows))])
            # Selected from the first word of the first paragraph: the row's margin is not copied.
            starts = [i for i, r in enumerate(rows) if r.startswith("⏺ ") and not r.startswith("⏺ Bash")]
            if starts:
                i = starts[0]
                sel = [rows[i][2:]] + rows[i + 1:]
                t = truth[[k for k, line in enumerate(truth) if line and not line.startswith(">")][0]:]
                if not blocks[0][0] == "tool":
                    write("ink", fixture + "-word", [("width", pane), ("copied", "\n".join(sel)), ("truth", "\n".join(t)),
                                                     ("pane", "\n".join(rows))])


if __name__ == "__main__":
    tmux_fixtures()
    ink_fixtures()
    print("fixtures written to", FIX)

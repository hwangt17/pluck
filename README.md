<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Pluck app icon: a boxy white hen with round glasses">
</p>

<h1 align="center">Pluck</h1>

<p align="center">Copy the text you can see, from anywhere on your Mac.</p>

<p align="center">
  <img src="docs/images/panel-light.png" width="380" alt="Pluck's menu bar panel showing the last copy, capture actions and History">
</p>

Pluck is a small macOS menu bar app. Press ⌥C, drag over anything on screen, and the text under the selection is on your clipboard: a web page, a PDF, a video frame, a screenshot, a terminal. It also keeps a searchable clipboard history and fixes the line breaks a terminal puts into copied text.

Everything runs on your Mac. Pluck has no network code.

## What it does

- **⌥C copies text from the screen.** Pluck reads the selection with Apple's Vision OCR. When the app under the selection can give its own text through Accessibility, and that text agrees with what is drawn on screen, Pluck uses the app's exact text instead.
- **Tables.** A table copies as real cells (it pastes into Numbers, Excel, Google Sheets or a rich-text editor), or as Markdown.
- **Terminal exact copy.** Copies a terminal area as the terminal's own text when the terminal allows it.
- **Image capture.** Capture an area, a window or the full screen to the clipboard as a PNG.
- **Clipboard history (⌃⌥⌘V).** Every copy, from any app, is saved locally and can be searched by text, table, image, file or link, then pasted again. The menu bar panel shows the last five copies as a carousel, and ⌃⌥⌘C shows them in full without leaving the app you're in.
- **Terminal ⌘C fix.** When you copy with ⌘C in a terminal, Pluck joins the lines that the terminal or Claude Code wrapped, drops Claude Code's marks and margin, and turns box-drawn tables into Markdown. Code, lists and real line breaks stay. You can undo it from the pop-up, or with ⌥↩ in History.
- **Accuracy log (optional, off by default).** Keeps each ⌥C capture next to both readings, so you can see how well Pluck reads your apps. It stays on your Mac.
- **Plucky.** After a copy, Pluck's hen pops up by the pointer and shouts "Pluck!". When the copy has a follow-up action, such as Undo or Show text, it appears under the hen.

<p align="center">
  <img src="docs/images/hen-popup.png" width="294" alt="The hen pop-up shouting Pluck! with an Undo button">
</p>

## Shortcuts

You can change or remove every shortcut in Settings → Shortcuts. Pluck warns you when a shortcut clashes with macOS, a well-known app shortcut or another Pluck action.

| Action | Default |
| --- | --- |
| Copy Text or Table (drag over anything) | ⌥C |
| Capture Image (drag an area; press Space to pick a window) | ⇧⌘4 |
| Capture Full Screen (the display under the pointer) | ⇧⌘3 |
| Clipboard History | ⌃⌥⌘V |
| Quick Look Last Copy (the last five copies in full; ← → or the key again for older ones, ↩ copies again) | ⌃⌥⌘C |
| Capture Table | not set |
| Copy Table as Markdown | not set |
| Copy Terminal Area Exactly | not set |

⇧⌘4 and ⇧⌘3 are also macOS's own screenshot keys. While those are on, macOS gets the keys first: turn them off in System Settings → Keyboard → Keyboard Shortcuts → Screenshots (Settings → Shortcuts has a button for it), or give Pluck different keys.
| Capture Window | not set |

These keys work in the History window:

| Key | Action |
| --- | --- |
| ↩ | Paste into the app you came from |
| ⌘↩ | Copy only |
| ⌥↩ | Paste the copy as it was before a format fix |
| ⌘M | Copy a table as Markdown |
| ⌘F | Search |
| ⌫ | Delete the entry |
| esc | Clear the search, then close |

<p align="center">
  <img src="docs/images/history-light.png" width="440" alt="History window, light appearance">
  <img src="docs/images/history-dark.png" width="440" alt="History window, dark appearance">
</p>

## Install

There is no prebuilt or notarized release. To use Pluck, build it from source.

**Requirements**

- macOS 14 or later, on Apple silicon. `build.sh` targets `arm64-apple-macos14.0`. To build for Intel, change that target.
- The Xcode Command Line Tools, for `swiftc`. To install them, run `xcode-select --install`. You don't need Xcode or an Xcode project.

**Build**

```sh
git clone https://github.com/hwangt17/pluck.git
cd pluck
./scripts/make_signing_cert.sh   # optional, recommended: see below
./build.sh
```

The script builds `build/Pluck.app`. It has no install step: move the app into `/Applications` or `~/Applications` yourself, then open it. Pluck has no Dock icon. It lives in the menu bar: left-click for the panel, right-click for the menu.

**Signing.** `build.sh` signs the app with a local code-signing identity named "Pluck Local Signing" if one exists in your keychain.

- **Without the identity**, the build is ad-hoc signed and still runs, but every rebuild has a new signature. macOS then forgets the Screen Recording and Accessibility grants, so you have to grant them again after each build. The build prints a warning when this happens.
- **To avoid this**, run `scripts/make_signing_cert.sh` once. It creates a self-signed identity, valid for 10 years, in your login keychain, so your grants survive rebuilds. The identity is only for your own builds. It is not an Apple Developer ID, and the app is not notarized.

To remove the identity later, run:

```sh
security delete-identity -c "Pluck Local Signing" ~/Library/Keychains/login.keychain-db
```

The build also places a small command-line helper inside the app at `Pluck.app/Contents/MacOS/pluck-text`. Running `command | pluck-text` copies a command's output to the clipboard as plain text plus styled HTML, with its spacing and ANSI colours kept.

## Permissions

| Permission | Needed? | Why |
| --- | --- | --- |
| Screen Recording | Required | To read the area you drag over. Pluck looks only at that area, and only when you press a shortcut. macOS may ask you to quit and reopen Pluck after you allow it. |
| Accessibility | Optional | To read an app's exact text (web pages, Mail, Electron apps, terminals), to copy a terminal area exactly, and to paste for you. Without it, Pluck reads pixels only, and a paste becomes "Copied, press ⌘V". |

The welcome window walks you through both permissions. Settings → Permissions shows their status. If a grant stops working after a rebuild or a move, it also shows how to reset it.

## Privacy

- **Nothing leaves your Mac.** Pluck makes no network requests. OCR runs on your Mac through Apple's Vision framework.
- **Screen captures are temporary.** Each capture goes to a temporary PNG, which Pluck deletes once it has read it.
- **Clipboard history is stored in `~/Library/Application Support/Pluck`.** It saves every copy from every app, not only Pluck's, and keeps it forever unless you change that. You control it in Settings → History:
  - set how long to keep copies and how much space images may use (200 MB by default);
  - add apps to "Never save from" (Passwords, Keychain Access, 1Password and Bitwarden are on the list by default);
  - skip copies from your iPhone (Universal Clipboard);
  - clear the history.

  You can also pause the history from the panel. Copies that an app marks as concealed or transient, as password managers do, are never saved.
- **The accuracy log is off until you turn it on** in Settings → General. It saves each ⌥C capture's picture, the text read from its pixels and the app's own text in `~/Library/Application Support/Pluck/AccuracyLog`. It keeps at most two weeks and 200 MB, deleting the oldest first. Captures from apps on the "Never save from" list are skipped, and turning the log off deletes it. Running `Pluck --accuracy-report` summarizes the log per app; it only reads the log's files.

<p align="center">
  <img src="docs/images/settings-general.png" width="420" alt="Settings, General tab, rendered with sample settings">
</p>

## Accuracy

- **Pixels.** Text is read with Vision OCR, then checked against the captured pixels:
  - punctuation;
  - zeros against O and 8, including slashed zeros at small sizes;
  - l, 1, I and | in shell words;
  - spacing and indentation in code and terminal text.
- **Exact text, only when it agrees with the pixels.** Pluck asks for the app's own text through Accessibility in Safari, Mail, Chrome-family browsers and Electron apps. It uses that text only when every row has OCR's words in OCR's order, with digits, signs and symbols matching. Otherwise it keeps the OCR reading.
  - Slack, Discord and Notion need their accessibility support switched on. Pluck does this once per launch; you can turn this off in Settings, as it can make those apps a little slower.
  - The pop-up and History mark each copy as "Exact" or "From pixels".
- **Tables.** Pluck finds the grid in the pixels. On macOS 26 it can also use Vision's document table recognition.
- **Terminal copies.** Inside tmux, Pluck asks tmux which rows it wrapped. Elsewhere it joins only the wraps it can show, and leaves a copy alone when the rows are cut at the window's edge or sit beside another pane.

## Tests

```sh
./test.sh
```

Each file in `Tests/` is compiled with the app's sources and run as its own program. The tests use plain `swiftc` and don't need XCTest, and they never touch your clipboard. The script exits non-zero if any test fails to build or fails when it runs.

## License

MIT. See [LICENSE](LICENSE).

Sounds: CC0 recordings from Freesound, see [Resources/Sounds/CREDITS.md](Resources/Sounds/CREDITS.md).

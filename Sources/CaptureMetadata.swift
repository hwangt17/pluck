import AppKit
import Darwin

// screencapture attaches the selection in Quartz screen points as a binary plist.
func captureRectangle(at url: URL) -> CGRect? {
    let key = "com.apple.metadata:kMDItemScreenCaptureGlobalRect"
    let length = getxattr(url.path, key, nil, 0, 0, 0)
    guard length > 0, length <= 1024 else { return nil }
    var bytes = [UInt8](repeating: 0, count: length)
    guard getxattr(url.path, key, &bytes, length, 0, 0) == length,
          let values = (try? PropertyListSerialization.propertyList(from: Data(bytes), format: nil)) as? [Double],
          values.count == 4, values.allSatisfy(\.isFinite), values[2] > 0, values[3] > 0 else { return nil }
    return CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
}

// Vision uses a bottom-left origin, while Accessibility uses a top-left origin.
func screenLines(_ boxes: [CGRect], in selection: CGRect) -> [CGRect] {
    let imageBounds = CGRect(x: 0, y: 0, width: 1, height: 1)
    return boxes.map { reported in
        // Vision can fit a rotated word box a fraction of a pixel past the image edge.
        let box = reported.intersection(imageBounds)
        guard !box.isNull, !box.isEmpty else { return CGRect.null }
        return CGRect(x: selection.minX + box.minX * selection.width,
               y: selection.minY + (1 - box.maxY) * selection.height,
               width: box.width * selection.width, height: box.height * selection.height).intersection(selection)
    }
}

func confusableCanonical(_ character: Character) -> Character {
    switch character {
    case "1", "I", "|": return "l"
    case "0", "O": return "o"
    default: return character
    }
}

func isIsolatedSymbolRun(_ text: String) -> Bool {
    let token = text.trimmingCharacters(in: .whitespaces)
    return (1...8).contains(token.count) && token.allSatisfy { $0.isSymbol || $0.isPunctuation }
}

// Scrolling or animation can change the content after a screenshot. Check word
// order and coverage before using a source string in place of the captured text.
func agreesWithCapture(_ original: String, _ optical: String) -> Bool {
    // OCR cannot reliably tell l/1/I/| or O/0/o apart in code fonts (`ls -la`
    // reads as `1s -1a`). Compare them as one glyph so exact source text wins.
    func signature(_ value: String) -> [Character] {
        value.filter { !$0.isWhitespace }.map(confusableCanonical)
    }
    let source = signature(original), captured = signature(optical)
    guard !source.isEmpty, !captured.isEmpty else { return false }
    if source == captured { return true }
    // An isolated keyboard shortcut may differ by its one modifier glyph. AX
    // supplies the actual symbol, and the caller also requires identical pixels.
    if source.count == 2, captured.count == 2, "⌘⌥⌃⇧".contains(source[0]),
       source[1].isASCII, source[1].isLetter, source[1] == captured[1] { return true }
    // Short code tokens rarely contain five characters of matching context.
    // Accept punctuation-only discrepancies when source letters and digits match;
    // native bounds checks and the second screenshot are still required.
    if max(source.count, captured.count) <= 32 {
        let originalLetters = source.filter { $0.isLetter || $0.isNumber }
        let observedLetters = captured.filter { $0.isLetter || $0.isNumber }
        if !originalLetters.isEmpty, originalLetters == observedLetters,
           source.allSatisfy({ $0.isLetter || $0.isNumber || $0.isPunctuation || $0.isSymbol }),
           captured.allSatisfy({ $0.isLetter || $0.isNumber || $0.isPunctuation || $0.isSymbol }),
           abs(source.count - captured.count) <= 2 { return true }
        if source.count == captured.count, source.count <= 3,
           (source + captured).allSatisfy({ ".,:;".contains($0) }) { return true }
    }
    // If OCR missed entire rows, exact matches to the remaining complete lines
    // still corroborate the AX result. The caller separately verifies every AX
    // character is visible inside the rectangle and checks the captured pixels.
    if original.contains("\n"), source.count > captured.count, captured.count >= 12,
       captured.count * 2 >= source.count {
        let sourceLines = original.split(whereSeparator: \.isNewline).map { signature(String($0)) }
        let visibleLines = optical.split(whereSeparator: \.isNewline).map { signature(String($0)) }.filter { !$0.isEmpty }
        var next = sourceLines.startIndex
        let exactRows = visibleLines.allSatisfy { line in
            guard let match = sourceLines[next...].firstIndex(of: line) else { return false }
            next = sourceLines.index(after: match)
            return true
        }
        if exactRows { return true }
    }
    let shorter = min(source.count, captured.count), longer = max(source.count, captured.count)
    guard shorter >= 5, Double(shorter) >= Double(longer) * 0.78,
          longer <= 12000 else { return false }
    // Do not silently accept an omitted heading or an unrelated trailing sentence.
    // A changed shortcut glyph near either edge still has surrounding context.
    for (a, b) in [(Array(source.prefix(12)), Array(captured.prefix(12))),
                   (Array(source.suffix(12)), Array(captured.suffix(12)))] {
        let aPairs = Set(zip(a, a.dropFirst()).map { String([$0, $1]) })
        let bPairs = Set(zip(b, b.dropFirst()).map { String([$0, $1]) })
        guard !aPairs.isDisjoint(with: bPairs) else { return false }
    }
    // Bound alignment cost for entirely different long strings.
    var offsets = [Character: [Int]]()
    for (index, character) in captured.enumerated() { offsets[character, default: []].append(index) }
    var cursor = 0, hits = 0
    for character in source {
        guard let positions = offsets[character] else { continue }
        var lo = 0, hi = positions.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if positions[mid] < cursor { lo = mid + 1 } else { hi = mid }
        }
        if lo < positions.count && positions[lo] - cursor <= 8 {
            hits += 1
            cursor = positions[lo] + 1
        }
    }
    return Double(hits) >= Double(longer) * 0.78
}

// AX reads the live app after the drag has finished. Only accept its corrections
// while the same pixels are still visible at the original coordinates.
func selectionIsUnchanged(_ original: CGImage, in rect: CGRect) -> Bool {
    // A Retina selection can sit on half points; screencapture -R takes whole points, so
    // capture the enclosing whole-point rectangle and compare the original's part of it.
    let outer = rect.integral
    guard !outer.isEmpty, original.width <= 8_000_000 / max(1, original.height) else { return false }
    let target = FileManager.default.temporaryDirectory.appendingPathComponent("Pluck-check-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: target) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    let region = [outer.minX, outer.minY, outer.width, outer.height].map { String(Int($0)) }.joined(separator: ",")
    process.arguments = ["-x", "-R" + region, "-t", "png", target.path]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return false }
    process.waitUntilExit()
    guard process.terminationStatus == 0,
          let source = CGImageSourceCreateWithURL(target as CFURL, nil),
          let current = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let crop = pixelCrop(of: rect, in: outer, capturedPixels: CGSize(width: current.width, height: current.height),
                               originalPixels: CGSize(width: original.width, height: original.height)),
          let part = current.cropping(to: crop) else { return false }
    return samePixels(original, part)
}

/// Where a selection's pixels sit inside a capture of `outer` (its whole-point enclosure), in the
/// capture's top-left pixel space. Nil when the scales don't line up, e.g. across two displays.
func pixelCrop(of selection: CGRect, in outer: CGRect, capturedPixels: CGSize, originalPixels: CGSize) -> CGRect? {
    guard outer.width > 0, outer.height > 0, selection.width > 0, outer.contains(selection) else { return nil }
    let scale = capturedPixels.width / outer.width
    guard scale > 0, abs(capturedPixels.height / outer.height - scale) < 0.01 else { return nil }
    let crop = CGRect(x: ((selection.minX - outer.minX) * scale).rounded(), y: ((selection.minY - outer.minY) * scale).rounded(),
                      width: originalPixels.width, height: originalPixels.height)
    guard crop.maxX <= capturedPixels.width, crop.maxY <= capturedPixels.height,
          abs(selection.width * scale - originalPixels.width) <= 1, abs(selection.height * scale - originalPixels.height) <= 1
    else { return nil }
    return crop
}

/// The frame of the display containing `point` (both in AppKit's bottom-left global coordinates),
/// converted to the top-left global points screencapture -R expects. `screenFrames[0]` is the main display.
func screenCaptureRect(containing point: CGPoint, screenFrames: [CGRect]) -> CGRect? {
    guard let main = screenFrames.first else { return nil }
    // A pointer on a display's top or right edge isn't inside its frame by contains(), so also allow the closed edges.
    guard let frame = screenFrames.first(where: { $0.contains(point) })
        ?? screenFrames.first(where: { point.x >= $0.minX && point.x <= $0.maxX && point.y >= $0.minY && point.y <= $0.maxY })
    else { return nil }
    return CGRect(x: frame.minX, y: main.maxY - frame.maxY, width: frame.width, height: frame.height)
}

func samePixels(_ left: CGImage, _ right: CGImage) -> Bool {
    guard left.width == right.width, left.height == right.height,
          let rgb = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
    func raster(_ image: CGImage) -> CGContext? {
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                bytesPerRow: image.width * 4, space: rgb,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.setBlendMode(.copy)
        context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context
    }
    guard let a = raster(left), let b = raster(right), let p = a.data, let q = b.data else { return false }
    return memcmp(p, q, a.bytesPerRow * a.height) == 0
}

/// The window a capture was taken from: the frontmost ordinary window (layer 0) under the capture's
/// center that isn't `excluding`'s. `windows`: CGWindowListCopyWindowInfo's list, front to back, in
/// the same top-left global points as the capture.
func windowUnder(_ capture: CGRect, windows: [[String: Any]], excluding pid: pid_t) -> (pid: pid_t, bounds: CGRect)? {
    let center = CGPoint(x: capture.midX, y: capture.midY)
    for window in windows {
        guard (window[kCGWindowLayer as String] as? Int) == 0,
              let owner = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, owner != pid,
              let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) }),
              bounds.width > 0, bounds.contains(center) else { continue }
        return (owner, bounds)
    }
    return nil
}

/// Every visible window the capture touches, front to back (CGWindowList order), by owner, except
/// `pid`'s own. Floating panels and pop-ups count (a password manager's isn't at layer 0); the
/// desktop and wallpaper (below layer 0), the Dock and the menu bar don't, or Finder and the Dock
/// would be in every capture.
func windowOwners(intersecting capture: CGRect, windows: [[String: Any]], excluding pid: pid_t) -> [pid_t] {
    let skipped: Set<Int> = [Int(CGWindowLevelForKey(.dockWindow)), Int(CGWindowLevelForKey(.mainMenuWindow))]
    var owners: [pid_t] = []
    for window in windows {
        guard let owner = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, owner != pid,
              let layer = window[kCGWindowLayer as String] as? Int, layer >= 0, !skipped.contains(layer),
              ((window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
              let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) }),
              bounds.intersects(capture), !owners.contains(owner) else { continue }
        owners.append(owner)
    }
    return owners
}

/// The owner of the frontmost visible window at `point`, at any layer, except `pid`'s own: a
/// floating window over an app hides that app here.
func topWindowOwner(at point: CGPoint, windows: [[String: Any]], excluding pid: pid_t) -> pid_t? {
    for window in windows {
        guard let owner = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, owner != pid,
              ((window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
              let bounds = (window[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0 as CFDictionary) }),
              bounds.contains(point) else { continue }
        return owner
    }
    return nil
}

/// A terminal window's content area relative to a capture inside it (both in global points), for
/// `recognizeCapture`. `rightChrome`: space the window keeps at its right edge, such as a scroll bar.
func terminalWindowPlace(window: CGRect, capture: CGRect, rightChrome: CGFloat = 0) -> TerminalWindow? {
    guard capture.width > 0, window.width > rightChrome, window.intersects(capture) else { return nil }
    return TerminalWindow(left: (window.minX - capture.minX) / capture.width,
                          right: (window.maxX - rightChrome - capture.minX) / capture.width)
}

import AppKit
import Vision

/// Attempts structure-aware extraction on macOS 26; call from a worker thread.
/// Returns nil when there is no single table covering all recognized text.
func documentTableTSV(_ image: CGImage) -> String? {
    guard #available(macOS 26.0, *) else { return nil }
    guard image.width <= 6_000_000 / max(1, image.height) else { return nil }
    let result = DocumentTableResult()
    let done = DispatchSemaphore(value: 0)
    let task = Task.detached {
        let value = await recognizedDocumentTable(image)
        result.set(value)
        done.signal()
    }
    guard done.wait(timeout: .now() + 20) == .success else {
        task.cancel()
        return nil
    }
    return result.get()
}

private final class DocumentTableResult: @unchecked Sendable {
    private let lock = NSLock()
    private var value: String?
    func set(_ value: String?) { lock.lock(); defer { lock.unlock() }; self.value = value }
    func get() -> String? { lock.lock(); defer { lock.unlock() }; return value }
}

// The document model exposes each cell's rectangular region through its
// content; recognize its pixels separately to avoid cross-column attribution.
private func recognizeCell(_ image: CGImage, region: CGRect) -> String? {
    let rect = CGRect(x: region.minX * CGFloat(image.width),
                      y: (1 - region.maxY) * CGFloat(image.height),
                      width: region.width * CGFloat(image.width),
                      height: region.height * CGFloat(image.height)).integral
        .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard !rect.isEmpty, let crop = image.cropping(to: rect) else { return nil }
    let scale = 2, pad = 20
    let width = crop.width * scale + pad * 2, height = crop.height * scale + pad * 2
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.setFillColor(NSColor.white.cgColor)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.interpolationQuality = .high
    context.draw(crop, in: CGRect(x: pad, y: pad, width: crop.width * scale, height: crop.height * scale))
    guard let scaled = context.makeImage() else { return nil }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.automaticallyDetectsLanguage = true
    guard (try? VNImageRequestHandler(cgImage: scaled).perform([request])) != nil else { return nil }
    return (request.results ?? []).sorted { $0.boundingBox.midY > $1.boundingBox.midY }
        .compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
}

@available(macOS 26.0, *)
private func recognizedDocumentTable(_ image: CGImage) async -> String? {
    guard let documents = try? await RecognizeDocumentsRequest().perform(on: image),
          documents.count == 1, documents[0].document.tables.count == 1,
          let table = documents[0].document.tables.first,
          table.rows.count >= 2, table.columns.count >= 2, table.rows.count <= 2048 / table.columns.count else { return nil }

    // Check an independent OCR pass, so surrounding text cannot be silently
    // omitted merely because the document model chose a partial table.
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    guard (try? VNImageRequestHandler(cgImage: image).perform([request])) != nil,
          let observations = request.results, !observations.isEmpty else { return nil }
    let bounds = table.boundingRegion.boundingBox.cgRect.insetBy(dx: -0.005, dy: -0.005)
    guard observations.allSatisfy({ bounds.contains(CGPoint(x: $0.boundingBox.midX, y: $0.boundingBox.midY)) }) else { return nil }

    // Small standalone glyphs are sometimes missed in isolated crops. A second
    // whole-image pass at higher resolution retains their surrounding context.
    let scaledRequest = VNRecognizeTextRequest()
    scaledRequest.recognitionLevel = .accurate
    var scaledObservations: [VNRecognizedTextObservation] = []
    if let context = CGContext(data: nil, width: image.width * 2, height: image.height * 2,
                               bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width * 2, height: image.height * 2))
        if let enlarged = context.makeImage(),
           (try? VNImageRequestHandler(cgImage: enlarged).perform([scaledRequest])) != nil {
            scaledObservations = scaledRequest.results ?? []
        }
    }
    var output: [String] = []
    var textRegions: [CGRect] = []
    for row in 0..<table.rows.count {
        var cells: [String] = []
        for column in 0..<table.columns.count {
            guard !Task.isCancelled else { return nil }
            guard let cell = table.cell(row: row, col: column),
                  cell.rowRange == row...row, cell.columnRange == column...column else { return nil }
            if !cell.content.text.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                textRegions.append(cell.content.text.boundingRegion.boundingBox.cgRect.insetBy(dx: -0.01, dy: -0.01))
            }
            // TSV cannot encode embedded tabs/newlines without an agreed quoting
            // convention, so keep wrapped text within its logical cell.
            let region = cell.content.text.boundingRegion.boundingBox.cgRect
            guard let cellText = recognizeCell(image, region: region) else { return nil }
            let shortObservations = scaledObservations.filter {
                region.contains(CGPoint(x: $0.boundingBox.midX, y: $0.boundingBox.midY))
            }
            let shortText = shortObservations.count == 1 ? shortObservations[0].topCandidates(1).first?.string : nil
            var chosen = shortText.map { $0.count <= 3 && cellText.count <= 3 ? $0 : cellText } ?? cellText
            let model = cell.content.text.transcript
            let corroboration = observations.filter {
                region.insetBy(dx: -0.002, dy: -0.002).contains($0.boundingBox)
            }.sorted { $0.boundingBox.midY > $1.boundingBox.midY }
                .compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
            let compactModel = model.filter { !$0.isWhitespace }
            if !model.isEmpty, abs(compactModel.count - chosen.filter({ !$0.isWhitespace }).count) <= 1,
               compactModel == corroboration.filter({ !$0.isWhitespace }) {
                chosen = model
            }
            // A nonempty cell with no independent reading is too uncertain to
            // erase. Let the caller retain its previous extraction instead.
            if chosen.isEmpty && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
            cells.append(chosen.components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }.joined(separator: " "))
        }
        output.append(cells.joined(separator: "\t"))
    }
    guard observations.allSatisfy({ observation in
        let center = CGPoint(x: observation.boundingBox.midX, y: observation.boundingBox.midY)
        return textRegions.contains { $0.contains(center) }
    }) else { return nil }
    return output.joined(separator: "\n")
}

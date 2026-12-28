import Foundation
import Vision

/// Reads the text in a stored image with the system's own recognition, which runs
/// entirely on this Mac.
public enum ImageTextRecognizer {
    /// Recognised lines from top to bottom, and after them what QR codes and barcodes say. An empty
    /// string when there is neither.
    ///
    /// macOS prepares the accurate model the first time an installed version of the app
    /// asks for it, which was measured at about 25 seconds; after that an image takes a
    /// fraction of a second. The fast level needs no preparation but misreads more.
    public static func text(inImageAt url: URL, isAccurate: Bool = true, priority: TaskPriority = .userInitiated) async throws -> String {
        try await Task.detached(priority: priority) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = isAccurate ? .accurate : .fast
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true
            let codes = VNDetectBarcodesRequest()
            let handler = VNImageRequestHandler(url: url)
            try handler.perform([request])
            // An extra: an image whose codes cannot be looked for still has its text.
            try? handler.perform([codes])
            var lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            for payload in (codes.results ?? []).compactMap(\.payloadStringValue) where !payload.isEmpty && !lines.contains(payload) { lines.append(payload) }
            return lines.joined(separator: "\n")
        }.value
    }
}

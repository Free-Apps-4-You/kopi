import Foundation
import Vision

/// Reads the text in a stored image with the system's own recognition, which runs
/// entirely on this Mac.
public enum ImageTextRecognizer {
    /// Recognised lines from top to bottom, or an empty string when there is no text.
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
            try VNImageRequestHandler(url: url).perform([request])
            return (request.results ?? [])
                .compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n")
        }.value
    }
}

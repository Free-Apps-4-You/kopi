import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture in another format or size.
public enum ImageConversion: String, Sendable, Hashable, CaseIterable, Identifiable {
    case png, jpeg, half, quarter

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .half: "Half Size"
        case .quarter: "Quarter Size"
        }
    }

    public struct Result: Sendable {
        public let data: Data
        public let kind: ClipboardRepresentationKind
    }

    public func convert(imageAt url: URL) async throws -> Result {
        try await Task.detached(priority: .userInitiated) { try render(url) }.value
    }

    private func render(_ url: URL) throws -> Result {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { throw ThumbnailError.unreadableImage(url.path) }
        let divisor = self == .half ? 2 : (self == .quarter ? 4 : 1)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            // Applies the orientation of photographs, which not every format can carry along.
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, max(width, height) / divisor)
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ThumbnailError.generationFailed(url.path)
        }
        let kind: ClipboardRepresentationKind = self == .jpeg ? .jpeg : .png
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, kind.pasteboardType as CFString, 1, nil) else {
            throw ThumbnailError.generationFailed(url.path)
        }
        var written: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        // Without its resolution a screenshot of a Retina display is pasted at twice its size.
        for key in [kCGImagePropertyDPIWidth, kCGImagePropertyDPIHeight] { written[key] = properties[key] }
        CGImageDestinationAddImage(destination, self == .jpeg ? try Self.onWhite(image) : image, written as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ThumbnailError.generationFailed(url.path) }
        return Result(data: output as Data, kind: kind)
    }

    /// JPEG has no transparency, and clear parts would turn black.
    private static func onWhite(_ image: CGImage) throws -> CGImage {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(bounds)
        context.draw(image, in: bounds)
        return context.makeImage() ?? image
    }
}

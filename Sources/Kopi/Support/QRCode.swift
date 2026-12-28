import CoreImage.CIFilterBuiltins
import Foundation

/// Draws a text as a QR code, to carry a link or a few words over to a phone. Nothing leaves the
/// Mac for it.
enum QRCode {
    /// More than this makes a code that hardly any phone reads off a screen.
    static let maximumByteCount = 1_200

    static func canShow(_ text: String) -> Bool { !text.isEmpty && text.utf8.count <= maximumByteCount }

    /// - Parameter minimumSide: Width in pixels. The code is a little larger, so that every module of
    ///   it has the same whole number of pixels and stays sharp.
    static func image(for text: String, minimumSide: Int = 720) -> CGImage? {
        guard canShow(text) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let code = filter.outputImage, code.extent.width > 0 else { return nil }
        // A code needs four modules of white around it to be found.
        let border: CGFloat = 4
        let scale = (CGFloat(minimumSide) / (code.extent.width + border * 2)).rounded(.up)
        let side = Int((code.extent.width + border * 2) * scale)
        // A few black squares are not worth waking the graphics processor for.
        guard let modules = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(code, from: code.extent),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .none
        let inset = border * scale
        context.draw(modules, in: CGRect(x: inset, y: inset, width: code.extent.width * scale, height: code.extent.height * scale))
        return context.makeImage()
    }
}

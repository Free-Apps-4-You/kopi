import AppKit
import KopiCore

/// Icons of the applications copies came from, small enough to keep for every one of them.
@MainActor
enum AppIcons {
    private static let pointSize: CGFloat = 16
    private static var icons: [String: CGImage?] = [:]

    /// The icon of an installed application, or `nil` when it is not on this Mac any more.
    static func icon(for bundleIdentifier: String?) -> CGImage? {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return nil }
        if let known = icons[bundleIdentifier] { return known }
        let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier)
            .flatMap { render(NSWorkspace.shared.icon(forFile: $0.path)) }
        icons[bundleIdentifier] = icon
        return icon
    }

    /// The same icon in the form menus take.
    static func menuImage(for bundleIdentifier: String?) -> NSImage? {
        icon(for: bundleIdentifier).map { NSImage(cgImage: $0, size: NSSize(width: pointSize, height: pointSize)) }
    }

    /// Application icons come in many sizes. One small picture is quicker to draw on every
    /// card than choosing among them each time.
    private static func render(_ image: NSImage) -> CGImage? {
        let pixels = Int(pointSize * 2)
        guard let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }
}

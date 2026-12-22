import AppKit

/// Where the pointer is in Kopi's panel, measured from its top left corner.
@MainActor
enum PointerInPanel {
    static var location: CGPoint? {
        guard let panel = NSApp.windows.first(where: { $0 is KopiPanel && $0.isVisible && $0.contentView is WindowTransitionHost }),
              panel.frame.contains(NSEvent.mouseLocation) else { return nil }
        return CGPoint(x: NSEvent.mouseLocation.x - panel.frame.minX, y: panel.frame.maxY - NSEvent.mouseLocation.y)
    }

    /// A point of the panel in fractions of a surface that is centred in `area`.
    static func unitPoint(_ point: CGPoint, in area: CGRect, surface: CGSize) -> UnitPointValue? {
        guard surface.width > 0, surface.height > 0 else { return nil }
        let left = area.midX - surface.width / 2, top = area.midY - surface.height / 2
        return UnitPointValue(x: (point.x - left) / surface.width, y: (point.y - top) / surface.height)
    }
}

struct UnitPointValue: Equatable {
    let x: CGFloat
    let y: CGFloat
}

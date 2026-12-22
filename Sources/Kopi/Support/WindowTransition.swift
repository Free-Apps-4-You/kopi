import AppKit
import QuartzCore
import SwiftUI

/// A dedicated animated surface keeps SwiftUI and AppKit from replacing the
/// transform of the layer that presents the expansion. The grid always lays out
/// at its final size; only this compositor surface changes during the reveal.
@MainActor
final class WindowTransitionHost: NSView {
    let animatedSurface = FlippedSurface()

    init<Content: View>(rootView: Content) {
        super.init(frame: .zero)
        let hosting = FirstMouseHostingView(rootView: rootView)
        hosting.sizingOptions = []
        wantsLayer = true
        animatedSurface.wantsLayer = true
        addSubview(animatedSurface)
        animatedSurface.addSubview(hosting)
        for (child, parent) in [(animatedSurface as NSView, self), (hosting as NSView, animatedSurface)] {
            child.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
                child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
                child.topAnchor.constraint(equalTo: parent.topAnchor),
                child.bottomAnchor.constraint(equalTo: parent.bottomAnchor)
            ])
        }
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    /// A click that brings the panel forward must also act on the card under the
    /// pointer, instead of being spent on activating the window.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    final class FlippedSurface: NSView {
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}

@MainActor
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Opening and closing of whole windows.
///
/// Core Animation plays these on its own, so they stay smooth even while the main thread is
/// busy filling the window.
@MainActor
enum WindowTransition {
    static let animationKey = "kopi.windowTransition"
    /// Distance of the eye from the screen, in points. Closer looks more dramatic.
    private static let eyeDistance: CGFloat = 1100

    /// Collapse to a notch-sized shape at the top centre, independent of resolution.
    /// With no physical notch, the same reveal starts from the top menu-bar centre.
    ///
    /// `anchor` is the layer's own anchor point. AppKit gives the layers of its views the
    /// corner rather than the centre, and transforms are always applied around it.
    static func collapsedTransform(size: CGSize, fromTop: Bool, isFlipped: Bool, sourceWidth: CGFloat? = nil,
                                   anchor: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> CATransform3D {
        guard size.width > 0, size.height > 0 else { return CATransform3DIdentity }
        guard fromTop else {
            return around(CGPoint(x: 0.5, y: 0.5), of: size, anchor: anchor, CATransform3DMakeScale(0.94, 0.94, 1))
        }
        let width = sourceWidth.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 180
        let scale = CATransform3DMakeScale(min(1, max(120, width) / size.width), min(1, 32 / size.height), 1)
        return around(top(isFlipped: isFlipped), of: size, anchor: anchor, scale)
    }

    /// The window at a moment of its opening: 0 is hidden, 1 is in place.
    ///
    /// The panel hangs from the top edge of the screen and swings down from behind it. A
    /// window in the middle of the screen leans back a little and straightens up.
    static func swungTransform(progress: CGFloat, size: CGSize, fromTop: Bool, isFlipped: Bool, sourceWidth: CGFloat? = nil,
                               anchor: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> CATransform3D {
        guard size.width > 0, size.height > 0 else { return CATransform3DIdentity }
        let remaining = 1 - progress
        guard remaining != 0 else { return CATransform3DIdentity }
        // The lower edge moves away from the viewer. Coming closer it would grow past the
        // window, which cuts off whatever leaves it.
        let direction: CGFloat = isFlipped ? -1 : 1
        let degrees: CGFloat = fromTop ? 78 : 14
        let startWidth = fromTop ? max(0.3, min(1, (sourceWidth ?? 180) / size.width)) : 0.94
        let startHeight: CGFloat = fromTop ? 0.55 : 0.94
        var transform = CATransform3DMakeScale(1 - (1 - startWidth) * remaining, 1 - (1 - startHeight) * remaining, 1)
        transform = CATransform3DConcat(transform, CATransform3DMakeRotation(direction * degrees * remaining * .pi / 180, 1, 0, 0))
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / eyeDistance
        transform = CATransform3DConcat(transform, perspective)
        let hinge = fromTop ? top(isFlipped: isFlipped) : CGPoint(x: 0.5, y: 0.5)
        return around(hinge, of: size, anchor: anchor, transform)
    }

    private static func top(isFlipped: Bool) -> CGPoint { CGPoint(x: 0.5, y: isFlipped ? 0 : 1) }

    /// Applies a transform around a point given in fractions of the size.
    private static func around(_ point: CGPoint, of size: CGSize, anchor: CGPoint, _ transform: CATransform3D) -> CATransform3D {
        let x = (point.x - anchor.x) * size.width, y = (point.y - anchor.y) * size.height
        return CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-x, -y, 0), transform),
                                   CATransform3DMakeTranslation(x, y, 0))
    }

    /// Quick at first and without overshoot, so the window never leaves its own frame.
    private static func eased(_ time: CGFloat) -> CGFloat {
        guard time < 1 else { return 1 }
        let speed: CGFloat = 6.5
        let value = 1 - (1 + speed * time) * exp(-speed * time)
        return value / (1 - (1 + speed) * exp(-speed))
    }

    static func animate(_ view: NSView?, opening: Bool, fromTop: Bool, duration: TimeInterval, sourceWidth: CGFloat? = nil,
                        inDepth: Bool = true, completion: (@MainActor () -> Void)? = nil) {
        guard let view else { completion?(); return }
        view.layoutSubtreeIfNeeded()
        let surface = (view as? WindowTransitionHost)?.animatedSurface ?? view
        surface.wantsLayer = true
        guard let layer = surface.layer else { completion?(); return }
        let interrupted = layer.animation(forKey: animationKey) != nil ? layer.presentation()?.transform : nil
        layer.removeAnimation(forKey: animationKey)
        guard duration > 0 else { completion?(); return }
        let size = surface.bounds.size, isFlipped = surface.isFlipped, anchor = layer.anchorPoint
        func swung(_ progress: CGFloat) -> CATransform3D {
            swungTransform(progress: progress, size: size, fromTop: fromTop, isFlipped: isFlipped, sourceWidth: sourceWidth, anchor: anchor)
        }
        let hidden = inDepth ? swung(opening ? 0 : 0.45)
            : collapsedTransform(size: size, fromTop: fromTop, isFlipped: isFlipped, sourceWidth: sourceWidth, anchor: anchor)
        let animation: CAPropertyAnimation
        if inDepth, interrupted == nil {
            // Every step is a real position of the swing. Core Animation blends matrices,
            // which between two far apart ones would bend the window instead of turning it.
            let steps = 40
            let swing = CAKeyframeAnimation(keyPath: "transform")
            swing.values = (0...steps).map { step in
                let progress = eased(CGFloat(step) / CGFloat(steps))
                return NSValue(caTransform3D: swung(opening ? progress : 1 - progress * 0.55))
            }
            swing.calculationMode = .linear
            animation = swing
        } else {
            let change = CABasicAnimation(keyPath: "transform")
            change.fromValue = NSValue(caTransform3D: interrupted ?? (opening ? hidden : CATransform3DIdentity))
            change.toValue = NSValue(caTransform3D: opening ? CATransform3DIdentity : hidden)
            change.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
            animation = change
        }
        animation.duration = duration
        animation.isRemovedOnCompletion = opening
        animation.fillMode = .forwards
        CATransaction.begin()
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated { completion?() }
        }
        layer.add(animation, forKey: animationKey)
        CATransaction.commit()
    }

    static func clear(_ view: NSView?) {
        let surface = (view as? WindowTransitionHost)?.animatedSurface ?? view
        surface?.layer?.removeAnimation(forKey: animationKey)
    }
}

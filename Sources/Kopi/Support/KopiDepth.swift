import QuartzCore
import SwiftUI
import KopiCore

/// The third dimension of the interface: how far things turn, and what may turn.
///
/// Depth always means something here. The panel swings down from the edge it lives behind,
/// a card leans towards the pointer that is about to pick it up, a tab turns in from the
/// side it is on. Everything is short, settles without wobbling, and is left out entirely
/// when macOS asks for reduced motion or the user switched it off in Settings.
enum KopiDepth {
    /// Strength of the perspective of everything drawn by SwiftUI.
    static let perspective: CGFloat = 0.5

    /// Farthest a card leans, reached when the pointer is at its edge.
    static let maximumTilt: Double = 7
    /// A hovered card comes forward by this much, which stays inside the grid's spacing.
    static let liftScale: CGFloat = 1.025

    /// Depth costs the graphics chip some work, which Low Power Mode asks to avoid.
    static func isAllowed(bySetting isOn: Bool) -> Bool { isOn && !ProcessInfo.processInfo.isLowPowerModeEnabled }

    static let turn = Animation.spring(response: 0.28, dampingFraction: 0.88)
    static let settle = Animation.spring(response: 0.32, dampingFraction: 0.84)
    /// Short enough to feel attached to the pointer, long enough to hide its steps.
    static let follow = Animation.interactiveSpring(response: 0.16, dampingFraction: 0.86)

    /// How a card leans for a pointer at `point`: its near side goes down, as if the
    /// pointer had weight.
    static func tilt(at point: CGPoint, in size: CGSize) -> (x: Double, y: Double) {
        guard size.width > 0, size.height > 0 else { return (0, 0) }
        func offset(_ value: CGFloat, _ length: CGFloat) -> Double { Double(min(1, max(-1, value / length * 2 - 1))) }
        return (x: -offset(point.y, size.height) * maximumTilt, y: offset(point.x, size.width) * maximumTilt)
    }
}

/// Turns a view in space. Used everywhere instead of SwiftUI's own `rotation3DEffect`.
///
/// Perspective depends on the size of what is turned. For a view without one, such as a list
/// whose items are still loading, SwiftUI's effect divides by zero, even at an angle of zero,
/// and the position of everything inside becomes "not a number" for good. AppKit stops the
/// application when it is asked to place a keyboard focus there.
struct DepthRotation: GeometryEffect {
    var degrees: Double
    let axis: (x: CGFloat, y: CGFloat, z: CGFloat)
    var anchor = UnitPoint.center

    var animatableData: Double {
        get { degrees }
        set { degrees = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(Self.transform(degrees: degrees, axis: axis, anchor: anchor, size: size))
    }

    static func transform(degrees: Double, axis: (x: CGFloat, y: CGFloat, z: CGFloat), anchor: UnitPoint, size: CGSize) -> CATransform3D {
        let depth = max(size.width, size.height)
        guard degrees.isFinite, abs(degrees) > 0.001, depth.isFinite, size.width > 0, size.height > 0 else { return CATransform3DIdentity }
        // Seen exactly from the side a view has no width, and nothing can be found in it.
        let angle = min(89, max(-89, degrees)) * .pi / 180
        let x = anchor.x * size.width, y = anchor.y * size.height
        var perspective = CATransform3DIdentity
        perspective.m34 = -KopiDepth.perspective / depth
        let turned = CATransform3DConcat(CATransform3DMakeRotation(angle, axis.x, axis.y, axis.z), perspective)
        return CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-x, -y, 0), turned), CATransform3DMakeTranslation(x, y, 0))
    }
}

extension View {
    /// Turns the view around an axis through `anchor`, with the perspective of the app.
    nonisolated func turned(_ degrees: Double, axis: (x: CGFloat, y: CGFloat, z: CGFloat), anchor: UnitPoint = .center) -> some View {
        modifier(DepthRotation(degrees: degrees, axis: axis, anchor: anchor))
    }
}

private struct DepthEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

private struct OverlayIsLeavingKey: EnvironmentKey {
    static let defaultValue = false
}

private struct OverlayOriginKey: EnvironmentKey {
    static let defaultValue: UnitPoint? = nil
}

extension EnvironmentValues {
    /// The setting alone. Views combine it with the system's Reduce Motion.
    var kopiDepthEnabled: Bool {
        get { self[DepthEnabledKey.self] }
        set { self[DepthEnabledKey.self] = newValue }
    }

    /// Set while an overlay is being removed, so its surface can sink back.
    var kopiOverlayIsLeaving: Bool {
        get { self[OverlayIsLeavingKey.self] }
        set { self[OverlayIsLeavingKey.self] = newValue }
    }

    /// Where an overlay comes from, in fractions of its own size: the card that was clicked.
    var kopiOverlayOrigin: UnitPoint? {
        get { self[OverlayOriginKey.self] }
        set { self[OverlayOriginKey.self] = newValue }
    }

    var kopiMovesInDepth: Bool { kopiDepthEnabled && !accessibilityReduceMotion }
}

// MARK: - Cards

/// A card that leans towards the pointer and catches the light where it points.
///
/// Only this modifier follows the pointer. The card's own content is not evaluated again
/// while it moves, and the area that listens for the pointer does not lean along, so the
/// card can never slip out from under it.
struct CardTilt: ViewModifier {
    let size: CGSize
    /// Changes whenever the card was copied, which answers with a short dip.
    let copyToken: Int
    @StateObject private var pointer: PanelState<CGPoint?>
    @Environment(\.kopiMovesInDepth) private var isEnabled

    /// - Parameter pointer: Where the pointer already is, for drawing a leaning card.
    init(size: CGSize, copyToken: Int = 0, pointer: CGPoint? = nil) {
        self.size = size
        self.copyToken = copyToken
        _pointer = StateObject(wrappedValue: PanelState(pointer))
    }

    func body(content: Content) -> some View {
        let point = isEnabled ? pointer.value : nil
        let tilt = point.map { KopiDepth.tilt(at: $0, in: size) } ?? (x: 0, y: 0)
        content
            .overlay {
                if let point {
                    RadialGradient(
                        colors: [.white.opacity(0.10), .white.opacity(0)],
                        center: UnitPoint(x: point.x / max(1, size.width), y: point.y / max(1, size.height)),
                        startRadius: 0, endRadius: size.width * 0.75
                    )
                    .clipShape(RoundedRectangle(cornerRadius: KopiTheme.cardCornerRadius, style: .continuous))
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            // The light comes from above, so the shadow falls to the side the card lifts.
            .background {
                if point != nil {
                    RoundedRectangle(cornerRadius: KopiTheme.cardCornerRadius, style: .continuous)
                        .fill(KopiTheme.cardSurface)
                        .shadow(color: .black.opacity(0.32), radius: 13, x: CGFloat(-tilt.y) * 0.9, y: 7 + CGFloat(tilt.x) * 0.7)
                        .transition(.opacity)
                }
            }
            .modifier(CopyDip(token: isEnabled ? copyToken : 0))
            .turned(tilt.x, axis: (x: 1, y: 0, z: 0))
            .turned(tilt.y, axis: (x: 0, y: 1, z: 0))
            .scaleEffect(point == nil ? 1 : KopiDepth.liftScale)
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    withAnimation(KopiDepth.follow) { pointer.value = location }
                case .ended:
                    withAnimation(KopiDepth.settle) { pointer.value = nil }
                }
            }
    }
}

/// The answer to a copy: the card is pushed back and comes up again.
private struct CopyDip: ViewModifier {
    let token: Int

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 0.0, trigger: token) { view, depth in
            // The mark also goes away again later, which must not dip the card once more.
            let depth = token == 0 ? 0 : depth
            view
                .turned(depth * 9, axis: (x: 1, y: 0, z: 0))
                .scaleEffect(1 - depth * 0.045)
        } keyframes: { _ in
            CubicKeyframe(1, duration: 0.09)
            SpringKeyframe(0, duration: 0.34, spring: .snappy)
        }
    }
}

// MARK: - Turning

/// Shows new content by turning it in from one side.
struct TurnOnChange<Value: Equatable>: ViewModifier {
    let value: Value
    /// The side the content for the new value comes from: 1 is the right, -1 the left, and
    /// 0 does not turn.
    let direction: (_ old: Value, _ new: Value) -> Double
    var degrees = 16.0
    var travel: CGFloat = 34
    /// Turns around the middle, like a card being turned over, instead of around an edge.
    var isCentred = false
    var center = UnitPoint.center
    @StateObject private var turn = PanelState(0.0)
    @Environment(\.kopiMovesInDepth) private var isEnabled

    func body(content: Content) -> some View {
        content
            .turned(turn.value * degrees, axis: (x: 0, y: 1, z: 0),
                              anchor: isCentred ? center : (turn.value > 0 ? .leading : .trailing))
            .offset(x: CGFloat(turn.value) * travel)
            .opacity(1 - abs(turn.value) * 0.7)
            .onChange(of: value) { old, new in
                guard isEnabled else { return }
                let side = direction(old, new)
                guard side != 0 else { return }
                turn.value = side
                withAnimation(KopiDepth.turn) { turn.value = 0 }
            }
    }
}

// MARK: - Transitions

/// A view partly turned around one of its edges, for things that come and go.
private struct Hinge: ViewModifier {
    let degrees: Double
    let axis: (x: CGFloat, y: CGFloat, z: CGFloat)
    let anchor: UnitPoint
    let scale: CGFloat
    let opacity: Double

    func body(content: Content) -> some View {
        content
            .scaleEffect(scale)
            .turned(degrees, axis: axis, anchor: anchor)
            .opacity(opacity)
    }
}

extension AnyTransition {
    /// A card falling into the grid, or folding away from it.
    static var kopiCard: AnyTransition {
        .asymmetric(
            insertion: hinge(-62, axis: (1, 0, 0), anchor: .top, scale: 0.94),
            removal: hinge(48, axis: (1, 0, 0), anchor: .bottom, scale: 0.82)
        )
    }

    /// The small mark in a card's corner turning over.
    static var kopiFlip: AnyTransition {
        .asymmetric(insertion: hinge(90, axis: (0, 1, 0), anchor: .center, scale: 1),
                    removal: hinge(-90, axis: (0, 1, 0), anchor: .center, scale: 1))
    }

    private static func hinge(_ degrees: Double, axis: (x: CGFloat, y: CGFloat, z: CGFloat), anchor: UnitPoint, scale: CGFloat) -> AnyTransition {
        .modifier(
            active: Hinge(degrees: degrees, axis: axis, anchor: anchor, scale: scale, opacity: 0),
            identity: Hinge(degrees: 0, axis: axis, anchor: anchor, scale: 1, opacity: 1)
        )
    }
}

extension AnyTransition {
    /// An overlay with its dimmed backdrop. The backdrop only fades; the surface on it is
    /// told that it is leaving and moves by itself.
    static var kopiOverlay: AnyTransition {
        .asymmetric(insertion: .opacity,
                    removal: .modifier(active: OverlayLeaving(isLeaving: true), identity: OverlayLeaving(isLeaving: false)))
    }
}

private struct OverlayLeaving: ViewModifier {
    let isLeaving: Bool

    func body(content: Content) -> some View {
        content
            .environment(\.kopiOverlayIsLeaving, isLeaving)
            .opacity(isLeaving ? 0 : 1)
    }
}

/// Lets a surface come forward out of the panel as it appears, and sink back as it goes.
///
/// The surface does this itself, instead of a transition around it: the dimmed backdrop it
/// lies on fills the panel and has to stay flat.
struct RiseFromPanel: ViewModifier {
    @StateObject private var isUp = PanelState(false)
    @Environment(\.kopiMovesInDepth) private var isEnabled
    @Environment(\.kopiOverlayIsLeaving) private var isLeaving
    @Environment(\.kopiOverlayOrigin) private var origin

    func body(content: Content) -> some View {
        let isArriving = isEnabled && !isUp.value
        let isSinking = isEnabled && isLeaving
        content
            // Out of the card it belongs to, when it was opened by clicking one.
            .scaleEffect(isArriving ? (origin == nil ? 0.9 : 0.35) : (isSinking ? 0.93 : 1), anchor: origin ?? .center)
            .turned(isArriving ? 18 : (isSinking ? -10 : 0), axis: (x: 1, y: 0, z: 0), anchor: .bottom)
            .offset(y: isArriving && origin == nil ? 22 : (isSinking ? 16 : 0))
            .opacity(isArriving ? 0 : 1)
            .onAppear {
                guard isEnabled else { return }
                withAnimation(KopiDepth.settle) { isUp.value = true }
            }
    }
}

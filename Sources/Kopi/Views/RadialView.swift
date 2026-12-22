import SwiftUI
import CoreText
import KopiCore

/// Adjoining annular segments form one wheel around the compact cancel hub.
struct RadialView: View {
    @ObservedObject var state: RadialState
    let previews: PreviewStore
    let choose: (Int) -> Void
    let page: (Int) -> Void
    var show: (RadialSource) -> Void = { _ in }
    let cancel: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var entrance = PanelState(false)

    private var movesInDepth: Bool { state.usesDepthEffects && !reduceMotion }
    private static let wheelAnchor = UnitPoint(x: RadialGeometry.wheelCenterX / RadialGeometry.windowWidth,
                                               y: RadialGeometry.wheelCenterY / RadialGeometry.windowHeight)

    private var shown: Bool { entrance.value && state.presented }
    private var action: String { state.pastesDirectly ? "paste" : "copy" }
    private var scale: CGFloat { CGFloat(state.options.size.scale) }
    private let wheelSize = RadialGeometry.outerRadius * 2

    var body: some View {
        ZStack {
            Circle().fill(KopiTheme.surface.opacity(reduceTransparency ? 1 : 0.12))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.1)))
                .shadow(color: .black.opacity(0.2), radius: 20, y: 9)
                .frame(width: wheelSize, height: wheelSize).position(x: RadialGeometry.wheelCenterX, y: RadialGeometry.wheelCenterY)
                .allowsHitTesting(false)
            ZStack {
                ForEach(Array(state.items.enumerated()), id: \.element.id) { index, item in
                    segment(item, index: index)
                }
            }
            // The wheel turns to its other side for older or newer cards.
            .modifier(TurnOnChange(value: state.shownPage, direction: { $1 > $0 ? 1 : -1 }, degrees: 42, travel: 0, isCentred: true, center: Self.wheelAnchor))
            center.position(x: RadialGeometry.wheelCenterX, y: RadialGeometry.wheelCenterY)
            dock.position(x: RadialGeometry.wheelCenterX,
                          y: state.controlsY).zIndex(3)

        }
        .frame(width: RadialGeometry.windowWidth, height: RadialGeometry.windowHeight)
        .scaleEffect(shown ? 1 : (movesInDepth ? 0.82 : 0.94), anchor: Self.wheelAnchor)
        .turned(shown || !movesInDepth ? 0 : 38, axis: (x: 1, y: 0, z: 0), anchor: Self.wheelAnchor)
        .opacity(shown ? 1 : 0)
        .animation(reduceMotion ? nil : (state.presented ? .spring(response: 0.28, dampingFraction: 0.86) : .easeOut(duration: 0.1)), value: shown)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82), value: state.selected)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.9), value: state.items)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82), value: state.controlsY)
        .onChange(of: state.selected) { _, selected in
            let requested = RadialGeometry.dockY(focused: selected, count: state.items.count, reduceMotion: reduceMotion)
            // Once controls move down, keep them there for this opening. Moving
            // toward them must not make them jump back up under the pointer.
            if requested > state.controlsY { state.controlsY = requested }
        }
        .onAppear { entrance.value = true }
        .environment(\.kopiDepthEnabled, state.usesDepthEffects)
        // The whole wheel is laid out in one size and drawn in another, so its geometry and
        // that of the pointer stay the same.
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: RadialGeometry.windowWidth * scale, height: RadialGeometry.windowHeight * scale, alignment: .topLeading)
    }

    private func segment(_ item: ClipboardItemSummary, index: Int) -> some View {
        let count = max(1, state.items.count)
        let angle = Double(index) * 2 * .pi / Double(count) - .pi / 2
        let selected = state.selected == index && !state.loading
        let shape = RadialSegment(index: index, count: count)
        let bounds = shape.path(in: CGRect(x: 0, y: 0, width: wheelSize, height: wheelSize)).boundingRect
        return Button { choose(index) } label: {
            ZStack {
                shape.fill((selected ? KopiTheme.selectedCardSurface : KopiTheme.cardSurface)
                    .opacity(reduceTransparency ? 1 : (selected ? 0.552 : 0.216)), style: FillStyle(eoFill: count == 1))
                if item.kind == .image {
                    RadialImagePreview(item: item, previews: previews, layout: RadialContentLayout(index: index, count: count), bounds: bounds, reduceTransparency: reduceTransparency)
                } else if let color = item.radialColor {
                    RadialSwatch(color: color, rect: RadialContentLayout(index: index, count: count).imageRect(aspectRatio: 1.35))
                } else {
                    segmentText(item, index: index)
                }
                HStack(spacing: 4) {
                    Text("\(index + 1)")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(selected ? KopiTheme.accent : KopiTheme.secondaryText)
                    if let icon = AppIcons.icon(for: item.sourceApp?.bundleIdentifier) {
                        Image(decorative: icon, scale: 2).resizable().frame(width: 14, height: 14)
                    }
                }
                .position(x: 220 + cos(angle) * 67, y: 220 + sin(angle) * 67)
                shape.stroke(selected ? KopiTheme.accent : Color.primary.opacity(0.14), lineWidth: selected ? 1.5 : 0.75)
            }
            .frame(width: wheelSize, height: wheelSize)
            .clipShape(shape, style: FillStyle(eoFill: count == 1))
            .contentShape(shape, eoFill: count == 1)
            .opacity(state.loading ? 0.35 : 1)
        }
        .buttonStyle(.plain)
        .contentShape(shape, eoFill: count == 1)
        .disabled(state.loading)
        .accessibilityLabel("\(index + 1). Copy \(item.displayTitle)")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        // Scaling from the shared wheel center preserves the wedge's boundary
        // rays. It grows outward inside its own sector, never over a neighbor.
        .scaleEffect(selected && !reduceMotion ? (count == 1 ? RadialGeometry.singleItemHoverScale : RadialGeometry.hoverScale) : 1,
                     anchor: .center)
        .zIndex(selected ? 2 : 0)
        .position(x: RadialGeometry.wheelCenterX, y: RadialGeometry.wheelCenterY)
        .transition(reduceMotion ? .identity : .opacity)
    }

    private func segmentText(_ item: ClipboardItemSummary, index: Int) -> some View {
        let layout = RadialContentLayout(index: index, count: state.items.count)
        let label = item.label?.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = label.flatMap { $0.isEmpty ? nil : $0 } ?? (item.kind == .files ? item.displayTitle : item.excerpt)
        return Canvas { context, size in
            let lines = RadialTextFlow.lines(text, layout: layout, color: .labelColor)
            context.withCGContext { cg in
                cg.translateBy(x: 0, y: size.height)
                cg.scaleBy(x: 1, y: -1)
                for line in lines {
                    let width = line.width
                    // Short snippets stay centered. Long paragraphs follow the
                    // wedge's changing left edge for more readable, fuller lines.
                    let inset = lines.count < 4 ? max(0, (line.rect.width - width) / 2) : 0
                    cg.textPosition = CGPoint(x: line.rect.minX + inset, y: size.height - line.rect.minY - 12)
                    CTLineDraw(line.text, cg)
                }
            }
        }
        .frame(width: wheelSize, height: wheelSize)
        .allowsHitTesting(false)
    }

    private var center: some View {
        Button(action: cancel) {
            VStack(spacing: 5) {
                if state.loading {
                    ProgressView().controlSize(.small)
                } else if let item = state.selectedItem {
                    // What is about to be taken, where the eye already is.
                    Image(systemName: item.radialColor == nil ? KindBadge.symbol(for: item.kind) : "paintpalette")
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(KopiTheme.accent)
                    Text(item.radialColor == nil ? item.kind.displayName : "Color").font(.system(size: 11, weight: .semibold)).foregroundStyle(.primary)
                    Text(CardTimestamp.short(for: item.lastCopiedAt)).font(.system(size: 10, weight: .medium)).monospacedDigit()
                } else {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .medium))
                    Text("Cancel").font(.system(size: 11, weight: .medium))
                }
            }
            .lineLimit(1)
            .foregroundStyle(KopiTheme.secondaryText).frame(width: 92, height: 92)
            .background(KopiTheme.surface.opacity(reduceTransparency ? 1 : 0.42), in: Circle())
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.12)))
            .contentShape(Circle())
        }
        .buttonStyle(KopiPressStyle())
        .accessibilityLabel("Cancel radial clipboard")
        .zIndex(4)
    }

    private var dock: some View {
        VStack(spacing: 9) {
            HStack(spacing: 2) {
                ForEach(RadialSource.allCases) { source in
                    let isShown = state.source == source
                    Button { show(source) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: source.symbol).font(.system(size: 10, weight: .semibold))
                            if isShown { Text(source.title).font(.system(size: 11, weight: .semibold)) }
                        }
                        .fixedSize()
                        .foregroundStyle(isShown ? KopiTheme.accent : KopiTheme.secondaryText)
                        .padding(.horizontal, 8).frame(height: 24)
                        .background(isShown ? KopiTheme.accentWash : .clear, in: Capsule())
                        .contentShape(Capsule())
                    }
                    .accessibilityLabel("Show \(source.title.lowercased()) cards")
                    .accessibilityAddTraits(isShown ? [.isSelected] : [])
                }
                Text(state.items.isEmpty ? (state.loading ? "" : state.message) : "\(state.totalCount) card\(state.totalCount == 1 ? "" : "s")")
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(KopiTheme.secondaryText)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
                if state.pageCount > 1 {
                    Divider().frame(height: 17).padding(.horizontal, 3)
                    Button { page(-1) } label: { Image(systemName: "chevron.left").frame(width: 20, height: 26).contentShape(Rectangle()) }
                        .disabled(state.page == 0 || state.loading).accessibilityLabel("Previous cards")
                    Text("\(state.page + 1)/\(state.pageCount)").font(.system(size: 11, weight: .medium, design: .rounded))
                        .monospacedDigit().foregroundStyle(KopiTheme.secondaryText).frame(minWidth: 34)
                    Button { page(1) } label: { Image(systemName: "chevron.right").frame(width: 20, height: 26).contentShape(Rectangle()) }
                        .disabled(state.page + 1 >= state.pageCount || state.loading).accessibilityLabel("Next cards")
                }
            }
            .buttonStyle(.plain)
            .lineLimit(1)
            .frame(width: 290, height: 28)
            .padding(5).background(KopiTheme.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
            .shadow(color: .black.opacity(0.1), radius: 10, y: 4)
            Text(Self.hint(hasSelection: state.selectedItem != nil, isLatched: state.isLatched, action: action))
                .font(.system(size: 11, weight: .medium)).foregroundStyle(KopiTheme.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 12).padding(.vertical, 4)
                .background(KopiTheme.surface, in: Capsule())
        }.frame(width: 330)
    }

    /// What can be done now. A wheel that was opened from Settings, or that stayed open after
    /// a tap, has no key to release.
    static func hint(hasSelection: Bool, isLatched: Bool, action: String) -> String {
        guard hasSelection else { return "Scroll or ← → for older  ·  P pinned  ·  C collection" }
        return isLatched ? "Click or press Return to \(action)  ·  Esc cancels" : "Release to \(action)  ·  Center cancels"
    }
}

private extension ClipboardItemSummary {
    var radialColor: ClipboardColor? {
        guard kind == .text || kind == .richText else { return nil }
        return ClipboardColor.parse(excerpt)
    }
}

/// A copied colour, shown as itself.
private struct RadialSwatch: View {
    let color: ClipboardColor
    let rect: CGRect

    var body: some View {
        VStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color(red: Double(color.red) / 255, green: Double(color.green) / 255, blue: Double(color.blue) / 255).opacity(color.alpha))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
            Text(color.hexString).font(.system(size: 11, weight: .semibold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY)
        .frame(width: RadialGeometry.outerRadius * 2, height: RadialGeometry.outerRadius * 2)
    }
}

/// Matches the controller's clockwise sectors, beginning at twelve o'clock.
/// The hole is the same size as the pointer's safe cancellation area.
struct RadialSegment: Shape {
    let index: Int
    let count: Int

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        let inner = radius * (RadialGeometry.cancelRadius / RadialGeometry.outerRadius)
        let sweep = 2 * Double.pi / Double(max(1, count))
        let start = Double(index) * sweep - .pi / 2 - sweep / 2
        // A one-degree chord deviates from the circle by less than 0.01 pt.
        // Explicit contours avoid OS-dependent boolean-path hit-test results at
        // the hub's center, and need no live path subtraction during animation.
        let steps = max(2, Int(ceil(sweep / (.pi / 180))))
        func point(_ angle: Double, radius: Double) -> CGPoint {
            let x = cos(angle), y = sin(angle)
            return CGPoint(x: center.x + (abs(x) < 1e-10 ? 0 : x) * radius,
                           y: center.y + (abs(y) < 1e-10 ? 0 : y) * radius)
        }
        let outer = (0...steps).map { point(start + sweep * Double($0) / Double(steps), radius: radius) }
        let hole = (0...steps).reversed().map { point(start + sweep * Double($0) / Double(steps), radius: inner) }
        var path = Path()
        if let first = outer.first { path.move(to: first) }
        for point in outer.dropFirst() { path.addLine(to: point) }
        if count <= 1 {
            path.closeSubpath()
            if let first = hole.first { path.move(to: first) }
            for point in hole.dropFirst() { path.addLine(to: point) }
        } else {
            for point in hole { path.addLine(to: point) }
        }
        path.closeSubpath()
        return path
    }
}

/// A complete, sharp image, fitted to the actual available sector rather than
/// cropped into its bounding box. The surrounding glass stays consistent.
private struct RadialImagePreview: View {
    let item: ClipboardItemSummary
    let previews: PreviewStore
    let layout: RadialContentLayout
    let bounds: CGRect
    let reduceTransparency: Bool
    @ObservedObject private var entry: PreviewStore.Entry

    init(item: ClipboardItemSummary, previews: PreviewStore, layout: RadialContentLayout, bounds: CGRect, reduceTransparency: Bool) {
        self.item = item
        self.previews = previews
        self.layout = layout
        self.bounds = bounds
        self.reduceTransparency = reduceTransparency
        entry = previews.entry(for: item.id)
    }

    var body: some View {
        let aspect = entry.image.map { Double($0.width) / Double(max(1, $0.height)) } ?? 1.5
        let rect = layout.imageRect(aspectRatio: aspect)
        ZStack {
            if let image = entry.image {
                if !reduceTransparency {
                    // Only a soft wash reaches the wedge edges. The sharp preview
                    // remains complete and the background never competes with it.
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .frame(width: bounds.width, height: bounds.height)
                        .clipped().blur(radius: 22).opacity(0.19)
                        .position(x: bounds.midX, y: bounds.midY)
                }
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .frame(width: rect.width, height: rect.height)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.22), radius: 5, y: 2)
                    .position(x: rect.midX, y: rect.midY)
            } else {
                Image(systemName: "photo").font(.system(size: 25)).foregroundStyle(.secondary)
                    .position(x: rect.midX, y: rect.midY)
            }
        }
        .frame(width: RadialGeometry.outerRadius * 2, height: RadialGeometry.outerRadius * 2)
        .accessibilityLabel("Image preview")
        .task(id: item.fingerprint) { await previews.load(item, maxPixelSize: 640) }
    }
}

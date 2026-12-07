import Combine
import LuttyCore
import SwiftUI

struct StyleBrushCanvas: View {
    let pictureFrame: CGRect
    let framing: PictureFraming?
    let transformStack: () -> FrameTransformStack?
    @ObservedObject private var stabilisationSession: StabilisationSession
    let redrawPublisher: AnyPublisher<Void, Never>
    let brush: StyleBrushSettings
    let mask: StyleMaskMode
    /// Optional delivered crop rectangle (normalized `0...1` in canvas coordinates, bottom-left origin) and ratio label
    /// (e.g. `"9:16 crop"`), drawn over the canvas while brushing on a cropped file (`UX-057`).
    var deliveredCropRect: CGRect? = nil
    var deliveredCropLabel: String? = nil
    /// Pending sticky strokes in normalized source coordinates (bottom-left Y), rendered dashed while awaiting commit.
    let pendingStickyStrokes: () -> [StyleBrushStroke]
    /// Called when a new drag gesture begins so pending sticky commit timers can pause during multi-stroke scribbles.
    let onStrokeBegan: (() -> Void)?
    /// Every run of one drag, delivered together on mouse-up so the gesture is one edit.
    let onStroke: ([StyleBrushStroke]) -> Void

    @StateObject private var interaction = Interaction()

    init(pictureFrame: CGRect, framing: PictureFraming? = nil,
         transformStack: @escaping () -> FrameTransformStack? = { nil },
         stabilisationSession: StabilisationSession,
         redrawPublisher: AnyPublisher<Void, Never> = Empty().eraseToAnyPublisher(),
         brush: StyleBrushSettings, mask: StyleMaskMode,
         deliveredCropRect: CGRect? = nil,
         deliveredCropLabel: String? = nil,
         pendingStickyStrokes: @escaping () -> [StyleBrushStroke] = { [] },
         onStrokeBegan: (() -> Void)? = nil,
         onStroke: @escaping ([StyleBrushStroke]) -> Void) {
        self.pictureFrame = pictureFrame
        self.framing = framing
        self.transformStack = transformStack
        _stabilisationSession = ObservedObject(wrappedValue: stabilisationSession)
        self.redrawPublisher = redrawPublisher
        self.brush = brush
        self.mask = mask
        self.deliveredCropRect = deliveredCropRect
        self.deliveredCropLabel = deliveredCropLabel
        self.pendingStickyStrokes = pendingStickyStrokes
        self.onStrokeBegan = onStrokeBegan
        self.onStroke = onStroke
    }

    var body: some View {
        let _ = stabilisationSession.solutionRevision
        let _ = interaction.redrawTick
        if brush.enabled, pictureFrame.width > 0, pictureFrame.height > 0 {
            Canvas { canvas, size in
                let liveStack = transformStack()
                let settings = interaction.activeBrush ?? brush
                let isSticky = settings.stickyObject
                let removes = isSticky ? settings.erases : removesStyle(settings)
                // Flash active strokes in ruby overlay red (or amber when erasing) so subtle looks give
                // immediate spatial feedback while dragging (`UX-057`). Sticky Object uses dashed cyan/orange prompts.
                let color: Color = isSticky ? (settings.erases ? .orange : .cyan) : (removes ? .orange : .red)
                let cursorColor: Color = removes ? .orange : .cyan
                let points = interaction.points.map {
                    CGPoint(x: $0.x * size.width, y: (1 - $0.y) * size.height)
                }
                if let cropRect = deliveredCropPixelRect(in: size) {
                    var dim = Path(CGRect(origin: .zero, size: size))
                    dim.addRect(cropRect)
                    canvas.fill(dim, with: .color(.black.opacity(0.45)), style: FillStyle(eoFill: true))
                    canvas.stroke(Path(cropRect), with: .color(.white.opacity(0.85)),
                                  style: StrokeStyle(lineWidth: 1.25, dash: [5, 3]))
                }
                if brush.stickyObject || isSticky {
                    let pending = pendingStickyStrokes()
                    if !pending.isEmpty {
                        var pendingLayer = canvas
                        if let stage2 = framingOutline(in: size) {
                            pendingLayer.clip(to: stage2)
                        }
                        if let stage1 = stabilisedSourceOutline(in: size, stack: liveStack) {
                            pendingLayer.clip(to: stage1)
                        }
                        for stroke in pending {
                            let screenPts = screenPoints(forSourceStroke: stroke, in: size, stack: liveStack)
                            drawStickyPromptStroke(
                                points: screenPts,
                                radius: stroke.radius,
                                erases: stroke.erases,
                                in: pendingLayer,
                                size: size
                            )
                        }
                    }
                }
                if !points.isEmpty {
                    var trail = canvas
                    if let stage2 = framingOutline(in: size) {
                        trail.clip(to: stage2)
                    }
                    if let stage1 = stabilisedSourceOutline(in: size, stack: liveStack) {
                        trail.clip(to: stage1)
                    }
                    if isSticky {
                        drawStickyPromptStroke(
                            points: points,
                            radius: settings.radius,
                            erases: settings.erases,
                            in: trail,
                            size: size
                        )
                    } else {
                        // Show the paint as it will be stored: only on the picture, and with each dab's own shape
                        // and size, which perspective and stretch vary along the stroke.
                        trail.opacity = 0.42
                        trail.drawLayer { layer in
                            for dab in trailFootprints(points, settings: settings, in: size, stack: liveStack) {
                                layer.fill(dab, with: .color(color))
                            }
                        }
                    }
                }
                if let cursor = interaction.cursor {
                    if isSticky {
                        drawStickyCursor(
                            at: cursor,
                            settings: settings,
                            cursorColor: cursorColor,
                            in: canvas,
                            size: size,
                            stack: liveStack
                        )
                    } else {
                        if settings.feather > 0 {
                            let outer = footprint(at: cursor, scale: 1 + settings.feather, settings: settings,
                                                  in: size, stack: liveStack).path
                            canvas.stroke(outer, with: .color(cursorColor.opacity(0.8)),
                                          style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        }
                        let border = footprint(at: cursor, scale: 1, settings: settings,
                                               in: size, stack: liveStack).path
                        canvas.stroke(border, with: .color(.black.opacity(0.8)), lineWidth: 3)
                        canvas.stroke(border, with: .color(cursorColor), lineWidth: 1.5)
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if let cropRect = deliveredCropPixelRect(in: pictureFrame.size),
                   let deliveredCropLabel, !deliveredCropLabel.isEmpty {
                    Text(deliveredCropLabel)
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.75), in: Capsule())
                        .offset(x: cropRect.minX + 6, y: cropRect.minY + 6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .onReceive(redrawPublisher) { _ in
                interaction.redrawTick &+= 1
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    interaction.cursor = location
                    interaction.redrawTick &+= 1
                case .ended:
                    interaction.cursor = nil
                }
            }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    if interaction.activeBrush == nil {
                        interaction.wasCancelled = false
                        interaction.activeBrush = brush
                        onStrokeBegan?()
                        addPoint(value.startLocation)
                    }
                    addPoint(value.location)
                    interaction.cursor = value.location
                }
                .onEnded { value in
                    if interaction.wasCancelled {
                        interaction.clearStroke()
                        return
                    }
                    let settings = interaction.activeBrush ?? brush
                    if interaction.points.isEmpty { addPoint(value.startLocation) }
                    addPoint(value.location)
                    let canvasPoints = interaction.points
                    interaction.clearStroke()
                    guard !canvasPoints.isEmpty else { return }
                    // Clamping a point over the empty canvas onto the source would paint along the picture's
                    // edge, so a drag is cut where it leaves the picture and dabs beside it are dropped.
                    let liveStack = transformStack()
                    let strokes: [[StyleMaskPoint]]
                    if let stack = liveStack, !stack.stabilisation.isIdentity {
                        strokes = Self.sourceStrokes(forCanvas: canvasPoints.map { CGPoint(x: $0.x, y: $0.y) },
                                                     using: stack)
                            .map { run in run.map { StyleMaskPoint(x: $0.x, y: $0.y) } }
                    } else if let framing {
                        strokes = framing.sourceStrokes(forCanvas: canvasPoints.map { CGPoint(x: $0.x, y: $0.y) })
                            .map { run in run.map { StyleMaskPoint(x: $0.x, y: $0.y) } }
                    } else {
                        strokes = [canvasPoints]
                    }
                    // The runs stay separate strokes so no paint joins them across the empty canvas, but they are
                    // one gesture: one grade edit, one Undo and one recorded Automation step.
                    let runs = strokes.filter { !$0.isEmpty }.map { points in
                        StyleBrushStroke(points: points, radius: settings.radius, hardness: settings.hardness,
                                         erases: settings.erases, feather: settings.feather > 0 ? settings.feather : nil)
                    }
                    if !runs.isEmpty { onStroke(runs) }
                })
            .onChange(of: brush.stickyObject) { _, _ in
                interaction.cancelActiveStroke()
            }
            .onChange(of: brush.enabled) { _, enabled in
                if !enabled {
                    interaction.cancelActiveStroke()
                    interaction.cursor = nil
                }
            }
            .onDisappear { interaction.clear() }
            .frame(width: pictureFrame.width, height: pictureFrame.height)
            .clipped()
            .position(x: pictureFrame.midX, y: pictureFrame.midY)
            .accessibilityLabel(
                brush.stickyObject
                    ? (brush.erases ? "Exclude area from sticky object" : "Brush object to snap mask")
                    : (removesStyle(brush) ? "Brush out style" : "Brush in style")
            )
        }
    }

    private func removesStyle(_ settings: StyleBrushSettings) -> Bool {
        settings.erases != (mask == .inverseBrush)
    }

    /// Maps a source-space normalized stroke (bottom-left Y) onto screen canvas coordinates.
    private func screenPoints(forSourceStroke stroke: StyleBrushStroke, in size: CGSize, stack: FrameTransformStack?) -> [CGPoint] {
        guard size.width > 0, size.height > 0 else { return [] }
        if let stack, !stack.stabilisation.isIdentity,
           stack.sourceExtent.width > 0, stack.sourceExtent.height > 0,
           stack.cropBounds.width > 0, stack.cropBounds.height > 0 {
            let source = stack.sourceExtent, crop = stack.cropBounds
            return stroke.points.compactMap { pt in
                guard pt.x.isFinite, pt.y.isFinite else { return nil }
                let src = CGPoint(x: source.minX + pt.x * source.width,
                                  y: source.minY + pt.y * source.height)
                let out = stack.sourceToOutput(src)
                let onScreen = CGPoint(x: out.x / crop.width * size.width,
                                       y: (1 - out.y / crop.height) * size.height)
                return (onScreen.x.isFinite && onScreen.y.isFinite) ? onScreen : nil
            }
        }
        if let framing,
           framing.source.width > 0, framing.source.height > 0,
           framing.canvas.width > 0, framing.canvas.height > 0 {
            let source = framing.source, canvas = framing.canvas
            return stroke.points.compactMap { pt in
                guard pt.x.isFinite, pt.y.isFinite else { return nil }
                let src = CGPoint(x: source.minX + pt.x * source.width,
                                  y: source.minY + pt.y * source.height)
                let drawn = framing.point(src)
                let onScreen = CGPoint(x: (drawn.x - canvas.minX) / canvas.width * size.width,
                                       y: (1 - (drawn.y - canvas.minY) / canvas.height) * size.height)
                return (onScreen.x.isFinite && onScreen.y.isFinite) ? onScreen : nil
            }
        }
        return stroke.points.compactMap { pt in
            guard pt.x.isFinite, pt.y.isFinite else { return nil }
            return CGPoint(x: pt.x * size.width, y: (1 - pt.y) * size.height)
        }
    }

    /// Renders a Sticky Object prompt stroke distinctly from solid paint: translucent halo + dashed centerline.
    private func drawStickyPromptStroke(
        points: [CGPoint],
        radius: Double,
        erases: Bool,
        in canvas: GraphicsContext,
        size: CGSize
    ) {
        guard let first = points.first else { return }
        let strokeColor: Color = erases ? .orange : .cyan
        let minSide = min(size.width, size.height)
        let haloWidth = max(8, min(48, radius * minSide * 1.35))
        if points.count == 1 {
            let r = max(5, min(18, radius * minSide * 0.5))
            let rect = CGRect(x: first.x - r, y: first.y - r, width: r * 2, height: r * 2)
            canvas.fill(Path(ellipseIn: rect), with: .color(strokeColor.opacity(0.20)))
            canvas.stroke(Path(ellipseIn: rect), with: .color(.black.opacity(0.65)),
                          style: StrokeStyle(lineWidth: 3.5, lineCap: .round, dash: [5, 4]))
            canvas.stroke(Path(ellipseIn: rect), with: .color(strokeColor),
                          style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 4]))
            return
        }
        var path = Path()
        path.addLines(points)
        canvas.stroke(path, with: .color(strokeColor.opacity(0.16)),
                      style: StrokeStyle(lineWidth: haloWidth, lineCap: .round, lineJoin: .round))
        canvas.stroke(path, with: .color(.black.opacity(0.7)),
                      style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round, dash: [7, 5]))
        canvas.stroke(path, with: .color(strokeColor),
                      style: StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round, dash: [7, 5]))
    }

    /// Renders the Sticky Object brush cursor: dashed ring, center prompt dot, and a small drawn magnet badge.
    private func drawStickyCursor(
        at cursor: CGPoint,
        settings: StyleBrushSettings,
        cursorColor: Color,
        in canvas: GraphicsContext,
        size: CGSize,
        stack: FrameTransformStack?
    ) {
        let border = footprint(at: cursor, scale: 1, settings: settings, in: size, stack: stack)
        canvas.stroke(border.path, with: .color(.black.opacity(0.8)),
                      style: StrokeStyle(lineWidth: 3.5, lineCap: .round, dash: [6, 4]))
        canvas.stroke(border.path, with: .color(cursorColor),
                      style: StrokeStyle(lineWidth: 1.75, lineCap: .round, dash: [6, 4]))

        // Small center dot showing prompt sampling center.
        let dotRect = CGRect(x: cursor.x - 2.5, y: cursor.y - 2.5, width: 5, height: 5)
        canvas.fill(Path(ellipseIn: dotRect.insetBy(dx: -1, dy: -1)), with: .color(.black.opacity(0.8)))
        canvas.fill(Path(ellipseIn: dotRect), with: .color(cursorColor))

        // Compact U-magnet badge offset to the upper-right of the brush ring (pure Path, zero SF Symbol dependency).
        let badgeOffset = max(10, border.radius * 0.72)
        let badgeCenter = CGPoint(x: cursor.x + badgeOffset, y: cursor.y - badgeOffset)
        let badgeRadius: CGFloat = 7
        let badgeRect = CGRect(x: badgeCenter.x - badgeRadius, y: badgeCenter.y - badgeRadius,
                               width: badgeRadius * 2, height: badgeRadius * 2)
        canvas.fill(Path(ellipseIn: badgeRect), with: .color(.black.opacity(0.82)))
        canvas.stroke(Path(ellipseIn: badgeRect), with: .color(cursorColor.opacity(0.9)), lineWidth: 1)

        var magnet = Path()
        let halfW: CGFloat = 3
        let topY = badgeCenter.y - 3
        let bendY = badgeCenter.y + 0.5
        magnet.move(to: CGPoint(x: badgeCenter.x - halfW, y: topY))
        magnet.addLine(to: CGPoint(x: badgeCenter.x - halfW, y: bendY))
        magnet.addQuadCurve(
            to: CGPoint(x: badgeCenter.x + halfW, y: bendY),
            control: CGPoint(x: badgeCenter.x, y: bendY + halfW * 1.45)
        )
        magnet.addLine(to: CGPoint(x: badgeCenter.x + halfW, y: topY))
        canvas.stroke(magnet, with: .color(cursorColor),
                      style: StrokeStyle(lineWidth: 1.6, lineCap: .butt, lineJoin: .round))
    }

    private func deliveredCropPixelRect(in size: CGSize) -> CGRect? {
        guard let crop = deliveredCropRect,
              crop.width > 0, crop.height > 0,
              size.width > 0, size.height > 0,
              crop != CGRect(x: 0, y: 0, width: 1, height: 1) else { return nil }
        return CGRect(
            x: crop.minX * size.width,
            y: (1 - crop.maxY) * size.height,
            width: crop.width * size.width,
            height: crop.height * size.height
        )
    }

    /// The outline a brush dab leaves on screen, and its mean radius there.
    /// The mask is painted on the source picture, where a dab is a circle sized from the source's shorter side.
    /// Rotation, stretch, perspective and lens correction reshape that circle on the way to the screen, so the
    /// outline is the circle carried through the same geometry: what the cursor shows is what gets painted.
    private func footprint(at point: CGPoint, scale: Double, settings: StyleBrushSettings,
                           in size: CGSize, stack: FrameTransformStack?) -> (path: Path, radius: CGFloat) {
        if let stack, !stack.stabilisation.isIdentity,
           stack.sourceExtent.width > 0, stack.sourceExtent.height > 0,
           stack.cropBounds.width > 0, stack.cropBounds.height > 0,
           size.width > 0, size.height > 0 {
            let source = stack.sourceExtent, crop = stack.cropBounds
            let canvasPt = CGPoint(x: crop.minX + point.x / size.width * crop.width,
                                   y: crop.minY + (1 - point.y / size.height) * crop.height)
            let stabilised = stack.pictureTransform.sourcePoint(canvasPt)
            let middle = stack.stabilisedToSource(stabilised)
            let reach = min(0.5, settings.radius) * scale * min(source.width, source.height)
            var outline: [CGPoint] = []
            var total = 0.0
            for step in 0..<48 {
                let angle = Double(step) / 48 * 2 * .pi
                let out = stack.sourceToOutput(CGPoint(x: middle.x + cos(angle) * reach,
                                                       y: middle.y + sin(angle) * reach))
                let onScreen = CGPoint(x: out.x / crop.width * size.width,
                                       y: (1 - out.y / crop.height) * size.height)
                guard onScreen.x.isFinite, onScreen.y.isFinite else { continue }
                outline.append(onScreen)
                total += hypot(onScreen.x - point.x, onScreen.y - point.y)
            }
            guard outline.count > 2 else { return (Path(), 0) }
            var path = Path()
            path.addLines(outline)
            path.closeSubpath()
            return (path, total / Double(outline.count))
        }
        guard let framing, framing.source.width > 0, framing.source.height > 0, framing.canvas.width > 0,
              framing.canvas.height > 0, size.width > 0, size.height > 0 else {
            let radius = settings.radius * scale * min(size.width, size.height)
            return (Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)), radius)
        }
        let source = framing.source, canvas = framing.canvas
        let middle = framing.sourcePoint(CGPoint(x: canvas.minX + point.x / size.width * canvas.width,
                                                 y: canvas.minY + (1 - point.y / size.height) * canvas.height))
        let reach = min(0.5, settings.radius) * scale * min(source.width, source.height)
        var outline: [CGPoint] = []
        var total = 0.0
        for step in 0..<48 {
            let angle = Double(step) / 48 * 2 * .pi
            let drawn = framing.point(CGPoint(x: middle.x + cos(angle) * reach, y: middle.y + sin(angle) * reach))
            let onScreen = CGPoint(x: (drawn.x - canvas.minX) / canvas.width * size.width,
                                   y: (1 - (drawn.y - canvas.minY) / canvas.height) * size.height)
            guard onScreen.x.isFinite, onScreen.y.isFinite else { continue }
            outline.append(onScreen)
            total += hypot(onScreen.x - point.x, onScreen.y - point.y)
        }
        guard outline.count > 2 else { return (Path(), 0) }
        var path = Path()
        path.addLines(outline)
        path.closeSubpath()
        return (path, total / Double(outline.count))
    }

    /// Stage 1 warped source outline on screen when stabilisation is active.
    private func stabilisedSourceOutline(in size: CGSize, stack: FrameTransformStack?) -> Path? {
        guard let stack, !stack.stabilisation.isIdentity,
              stack.cropBounds.width > 0, stack.cropBounds.height > 0,
              size.width > 0, size.height > 0 else { return nil }
        let source = stack.sourceExtent, crop = stack.cropBounds
        var outline: [CGPoint] = []
        let sides: [(CGPoint, CGPoint)] = [
            (CGPoint(x: source.minX, y: source.minY), CGPoint(x: source.maxX, y: source.minY)),
            (CGPoint(x: source.maxX, y: source.minY), CGPoint(x: source.maxX, y: source.maxY)),
            (CGPoint(x: source.maxX, y: source.maxY), CGPoint(x: source.minX, y: source.maxY)),
            (CGPoint(x: source.minX, y: source.maxY), CGPoint(x: source.minX, y: source.minY)),
        ]
        for (start, end) in sides {
            for step in 0..<16 {
                let along = Double(step) / 16
                let out = stack.sourceToOutput(CGPoint(x: start.x + (end.x - start.x) * along,
                                                       y: start.y + (end.y - start.y) * along))
                let onScreen = CGPoint(x: out.x / crop.width * size.width,
                                       y: (1 - out.y / crop.height) * size.height)
                guard onScreen.x.isFinite, onScreen.y.isFinite else { return nil }
                outline.append(onScreen)
            }
        }
        var path = Path()
        path.addLines(outline)
        path.closeSubpath()
        return path
    }

    /// Stage 2 picture framing outline on screen (lens correction and geometry quad).
    private func framingOutline(in size: CGSize) -> Path? {
        guard let framing, framing.canvas.width > 0, framing.canvas.height > 0, size.width > 0, size.height > 0 else { return nil }
        let source = framing.source, canvas = framing.canvas
        var outline: [CGPoint] = []
        let sides: [(CGPoint, CGPoint)] = [
            (CGPoint(x: source.minX, y: source.minY), CGPoint(x: source.maxX, y: source.minY)),
            (CGPoint(x: source.maxX, y: source.minY), CGPoint(x: source.maxX, y: source.maxY)),
            (CGPoint(x: source.maxX, y: source.maxY), CGPoint(x: source.minX, y: source.maxY)),
            (CGPoint(x: source.minX, y: source.maxY), CGPoint(x: source.minX, y: source.minY)),
        ]
        for (start, end) in sides {
            for step in 0..<16 {
                let along = Double(step) / 16
                let drawn = framing.point(CGPoint(x: start.x + (end.x - start.x) * along, y: start.y + (end.y - start.y) * along))
                let onScreen = CGPoint(x: (drawn.x - canvas.minX) / canvas.width * size.width,
                                       y: (1 - (drawn.y - canvas.minY) / canvas.height) * size.height)
                guard onScreen.x.isFinite, onScreen.y.isFinite else { return nil }
                outline.append(onScreen)
            }
        }
        var path = Path()
        path.addLines(outline)
        path.closeSubpath()
        return path
    }

    /// Splits a normalized canvas drag into oriented clean-aperture source strokes through `FrameTransformStack`
    /// (inverting Stage 2 geometry and Stage 1 stabilisation), cutting cleanly at the valid warped source boundary.
    private static func sourceStrokes(forCanvas points: [CGPoint], using stack: FrameTransformStack) -> [[CGPoint]] {
        var strokes: [[CGPoint]] = []
        var current: [CGPoint] = []
        var previous: (canvas: CGPoint, source: CGPoint?)?
        func edge(from inside: CGPoint, toward outside: CGPoint) -> CGPoint? {
            var low = 0.0, high = 1.0
            for _ in 0..<20 {
                let middle = (low + high) / 2
                let pt = CGPoint(x: inside.x + (outside.x - inside.x) * middle,
                                 y: inside.y + (outside.y - inside.y) * middle)
                if stack.normalizedOutputToSource(pt) != nil { low = middle } else { high = middle }
            }
            return stack.normalizedOutputToSource(CGPoint(x: inside.x + (outside.x - inside.x) * low,
                                                          y: inside.y + (outside.y - inside.y) * low))
        }
        for point in points {
            let mapped = stack.normalizedOutputToSource(point)
            switch (previous?.source, mapped) {
            case (.some, .some(let here)):
                current.append(here)
            case (.some, .none):
                if let previous, let crossing = edge(from: previous.canvas, toward: point) { current.append(crossing) }
                if !current.isEmpty { strokes.append(current) }
                current = []
            case (.none, .some(let here)):
                if let previous, let crossing = edge(from: point, toward: previous.canvas), crossing != here {
                    current.append(crossing)
                }
                current.append(here)
            case (.none, .none):
                break
            }
            previous = (point, mapped)
        }
        if !current.isEmpty { strokes.append(current) }
        return strokes
    }

    /// Dab outlines along the live trail, close enough that they overlap into a solid stroke. Each dab is the
    /// footprint at its own position, so the trail widens and narrows the way the stored stroke will.
    private func trailFootprints(_ points: [CGPoint], settings: StyleBrushSettings,
                                 in size: CGSize, stack: FrameTransformStack?) -> [Path] {
        guard let first = points.first else { return [] }
        var last = footprint(at: first, scale: 1, settings: settings, in: size, stack: stack)
        var centre = first
        var dabs = [last.path]
        for (offset, point) in points.dropFirst().enumerated() {
            let spacing = max(1, last.radius * 0.5)
            let distance = hypot(point.x - centre.x, point.y - centre.y)
            // Dense pointer samples closer than the spacing add nothing but work, except the latest one.
            guard distance >= spacing || offset == points.count - 2 else { continue }
            let steps = min(64, max(1, Int((distance / spacing).rounded(.up))))
            for step in 1...steps {
                let along = Double(step) / Double(steps)
                last = footprint(at: CGPoint(x: centre.x + (point.x - centre.x) * along, y: centre.y + (point.y - centre.y) * along),
                                 scale: 1, settings: settings, in: size, stack: stack)
                dabs.append(last.path)
            }
            centre = point
            // Bound the work per redraw however long the drag.
            if dabs.count >= 2_000 { break }
        }
        return dabs
    }

    private func addPoint(_ location: CGPoint) {
        let x = max(0, min(1, location.x / pictureFrame.width))
        let y = max(0, min(1, 1 - location.y / pictureFrame.height))
        if let last = interaction.points.last {
            let dx = (x - last.x) * pictureFrame.width
            let dy = (y - last.y) * pictureFrame.height
            guard dx * dx + dy * dy >= 1 else { return }
        }
        interaction.points.append(StyleMaskPoint(x: x, y: y))
    }

    private final class Interaction: ObservableObject {
        @Published var points: [StyleMaskPoint] = []
        @Published var cursor: CGPoint?
        @Published var redrawTick: UInt64 = 0
        var activeBrush: StyleBrushSettings?
        var wasCancelled = false

        func clearStroke() {
            points.removeAll(keepingCapacity: true)
            activeBrush = nil
            wasCancelled = false
        }

        func cancelActiveStroke() {
            if activeBrush != nil || !points.isEmpty {
                points.removeAll(keepingCapacity: true)
                activeBrush = nil
                wasCancelled = true
                redrawTick &+= 1
            }
        }

        func clear() {
            clearStroke()
            cursor = nil
        }
    }
}

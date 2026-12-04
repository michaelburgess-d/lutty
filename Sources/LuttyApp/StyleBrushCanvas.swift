import LuttyCore
import SwiftUI

struct StyleBrushCanvas: View {
    let pictureFrame: CGRect
    let framing: PictureFraming?
    let brush: StyleBrushSettings
    let mask: StyleMaskMode
    let onStroke: (StyleBrushStroke) -> Void

    @StateObject private var interaction = Interaction()

    init(pictureFrame: CGRect, framing: PictureFraming? = nil, brush: StyleBrushSettings, mask: StyleMaskMode,
         onStroke: @escaping (StyleBrushStroke) -> Void) {
        self.pictureFrame = pictureFrame
        self.framing = framing
        self.brush = brush
        self.mask = mask
        self.onStroke = onStroke
    }

    var body: some View {
        if brush.enabled, pictureFrame.width > 0, pictureFrame.height > 0 {
            Canvas { canvas, size in
                let settings = interaction.activeBrush ?? brush
                let color: Color = removesStyle(settings) ? .orange : .cyan
                let points = interaction.points.map {
                    CGPoint(x: $0.x * size.width, y: (1 - $0.y) * size.height)
                }
                if let first = points.first {
                    let radius = footprint(at: interaction.cursor ?? points.last ?? first, scale: 1, settings: settings, in: size).radius
                    if points.count == 1 {
                        canvas.fill(footprint(at: first, scale: 1, settings: settings, in: size).path, with: .color(color.opacity(0.28)))
                    } else {
                        var path = Path()
                        path.addLines(points)
                        canvas.stroke(path, with: .color(color.opacity(0.28)),
                                      style: StrokeStyle(lineWidth: radius * 2, lineCap: .round, lineJoin: .round))
                    }
                }
                if let cursor = interaction.cursor {
                    if settings.feather > 0 {
                        let outer = footprint(at: cursor, scale: 1 + settings.feather, settings: settings, in: size).path
                        canvas.stroke(outer, with: .color(color.opacity(0.8)),
                                      style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                    let border = footprint(at: cursor, scale: 1, settings: settings, in: size).path
                    canvas.stroke(border, with: .color(.black.opacity(0.8)), lineWidth: 3)
                    canvas.stroke(border, with: .color(color), lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): interaction.cursor = location
                case .ended: interaction.cursor = nil
                }
            }
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { value in
                    if interaction.activeBrush == nil {
                        interaction.activeBrush = brush
                        addPoint(value.startLocation)
                    }
                    addPoint(value.location)
                    interaction.cursor = value.location
                }
                .onEnded { value in
                    let settings = interaction.activeBrush ?? brush
                    if interaction.points.isEmpty { addPoint(value.startLocation) }
                    addPoint(value.location)
                    let canvasPoints = interaction.points
                    interaction.clearStroke()
                    guard !canvasPoints.isEmpty else { return }
                    let sourcePoints: [StyleMaskPoint]
                    if let framing {
                        sourcePoints = canvasPoints.map { pt in
                            let src = framing.normalizedSourcePoint(for: CGPoint(x: pt.x, y: pt.y))
                            return StyleMaskPoint(x: max(0, min(1, src.x)), y: max(0, min(1, src.y)))
                        }
                    } else {
                        sourcePoints = canvasPoints
                    }
                    onStroke(StyleBrushStroke(points: sourcePoints, radius: settings.radius,
                                              hardness: settings.hardness, erases: settings.erases,
                                              feather: settings.feather > 0 ? settings.feather : nil))
                })
            .onDisappear { interaction.clear() }
            .frame(width: pictureFrame.width, height: pictureFrame.height)
            .clipped()
            .position(x: pictureFrame.midX, y: pictureFrame.midY)
            .accessibilityLabel(removesStyle(brush) ? "Brush out style" : "Brush in style")
        }
    }

    private func removesStyle(_ settings: StyleBrushSettings) -> Bool {
        settings.erases != (mask == .inverseBrush)
    }

    /// The outline a brush dab leaves on screen, and its mean radius there.
    /// The mask is painted on the source picture, where a dab is a circle sized from the source's shorter side.
    /// Rotation, stretch, perspective and lens correction reshape that circle on the way to the screen, so the
    /// outline is the circle carried through the same geometry: what the cursor shows is what gets painted.
    private func footprint(at point: CGPoint, scale: Double, settings: StyleBrushSettings,
                           in size: CGSize) -> (path: Path, radius: CGFloat) {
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
        var activeBrush: StyleBrushSettings?

        func clearStroke() {
            points.removeAll(keepingCapacity: true)
            activeBrush = nil
        }

        func clear() {
            clearStroke()
            cursor = nil
        }
    }
}

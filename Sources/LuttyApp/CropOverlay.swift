import LuttyCore
import SwiftUI

@Observable @MainActor
final class CropDraft {
    var rect = CropGeometry.full
}

struct CropOverlay: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        GeometryReader { geometry in
            let frame = workspace.fittedSourceFrame(in: geometry.size)
            if frame.width > 0, frame.height > 0 {
                let crop = workspace.cropRegion.rect
                let screen = CGRect(x: frame.minX + crop.minX * frame.width,
                                    y: frame.minY + (1 - crop.maxY) * frame.height,
                                    width: crop.width * frame.width, height: crop.height * frame.height)
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in
                        var shade = Path(frame)
                        shade.addRect(screen)
                        context.fill(shade, with: .color(.black.opacity(0.60)), style: FillStyle(eoFill: true))
                        context.stroke(Path(screen), with: .color(.white), lineWidth: 1)
                        var thirds = Path()
                        for fraction in [1.0 / 3, 2.0 / 3] {
                            let x = screen.minX + screen.width * fraction
                            let y = screen.minY + screen.height * fraction
                            thirds.move(to: CGPoint(x: x, y: screen.minY))
                            thirds.addLine(to: CGPoint(x: x, y: screen.maxY))
                            thirds.move(to: CGPoint(x: screen.minX, y: y))
                            thirds.addLine(to: CGPoint(x: screen.maxX, y: y))
                        }
                        context.stroke(thirds, with: .color(.white.opacity(0.40)), lineWidth: 0.6)
                    }
                    .allowsHitTesting(false)
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .frame(width: screen.width, height: screen.height)
                        .position(x: screen.midX, y: screen.midY)
                        .gesture(drag([], in: frame))
                        .accessibilityLabel("Move crop")
                    ForEach(Handle.allCases, id: \.self) { handle in
                        handle.marker
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                            .position(x: screen.minX + screen.width * handle.point.x,
                                      y: screen.minY + screen.height * handle.point.y)
                            .gesture(drag(handle.edges, in: frame))
                            .accessibilityLabel(handle.rawValue)
                    }
                }
                .coordinateSpace(name: "cropEditor")
            }
        }
    }

    private func drag(_ edges: CropGeometry.Edges, in frame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("cropEditor"))
            .onChanged { value in
                let start = workspace.cropDragStart ?? workspace.cropRegion.rect
                workspace.cropDragStart = start
                workspace.cropRegion.rect = CropGeometry.adjust(start, edges: edges,
                    delta: CGSize(width: value.translation.width / frame.width,
                                  height: -value.translation.height / frame.height),
                    minimum: CGSize(width: 24 / frame.width, height: 24 / frame.height),
                    lockAspect: workspace.cropPreset != .original)
            }
            .onEnded { _ in workspace.cropDragStart = nil }
    }

    private enum Handle: String, CaseIterable {
        case topLeft = "Top left crop handle"
        case top = "Top crop handle"
        case topRight = "Top right crop handle"
        case right = "Right crop handle"
        case bottomRight = "Bottom right crop handle"
        case bottom = "Bottom crop handle"
        case bottomLeft = "Bottom left crop handle"
        case left = "Left crop handle"

        var edges: CropGeometry.Edges {
            switch self {
            case .topLeft: [.top, .left]
            case .top: .top
            case .topRight: [.top, .right]
            case .right: .right
            case .bottomRight: [.bottom, .right]
            case .bottom: .bottom
            case .bottomLeft: [.bottom, .left]
            case .left: .left
            }
        }

        var point: CGPoint {
            CGPoint(x: edges.contains(.left) ? 0 : edges.contains(.right) ? 1 : 0.5,
                    y: edges.contains(.top) ? 0 : edges.contains(.bottom) ? 1 : 0.5)
        }

        var marker: some View {
            Path { path in
                let center = CGPoint(x: 14, y: 14)
                if point.x != 0.5 && point.y != 0.5 {
                    path.move(to: CGPoint(x: center.x + (point.x == 0 ? 11 : -11), y: center.y))
                    path.addLine(to: center)
                    path.addLine(to: CGPoint(x: center.x, y: center.y + (point.y == 0 ? 11 : -11)))
                } else if point.x == 0.5 {
                    path.move(to: CGPoint(x: 7, y: 14))
                    path.addLine(to: CGPoint(x: 21, y: 14))
                } else {
                    path.move(to: CGPoint(x: 14, y: 7))
                    path.addLine(to: CGPoint(x: 14, y: 21))
                }
            }
            .stroke(.white, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
            .shadow(color: .black.opacity(0.6), radius: 1)
        }
    }
}

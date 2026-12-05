import AppKit
import LuttyCore
import SwiftUI

/// Interactive viewer overlay for `Click` smart masks (SAM 2.1 Small):
/// - 60 ms debounced hover preview highlighting the candidate object under the cursor
/// - Click commits a positive point (`+`, cyan pin)
/// - Option-click commits a negative/exclude point (`−`, orange pin)
/// - Click-drag (≥ 8 pt) draws a dashed cyan box and commits a bounding-box prompt
///
/// All pointer locations map through `FrameTransformStack.viewportToNormalizedSource(_:topLeftOrigin: true)`
/// and saved prompts map back through `FrameTransformStack.normalizedSourceToViewport(_:topLeftOrigin: true)`
/// so pins and box outlines stay pixel-locked across crop, geometry, zoom, pan, and Retina backing scales.
struct SmartMaskOverlay: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session: SmartMaskSession
    @ObservedObject private var models: ModelStoreController
    @Environment(\.displayScale) private var displayScale
    @StateObject private var interaction = Interaction()

    private static let boxDragThreshold: CGFloat = 8
    private static let pinDiameter: CGFloat = 16

    init(workspace: Workspace) {
        self.workspace = workspace
        _session = ObservedObject(wrappedValue: workspace.smartMaskSession)
        _models = ObservedObject(wrappedValue: workspace.models)
    }

    var body: some View {
        if workspace.clickMaskOverlayActive, let layer = workspace.activeClickMaskLayer, let config = layer.smartMask {
            let tokens = config.promptTokenCount
            let atPointLimit = tokens + 1 > SmartMaskPrompt.maximumTokens
            let atBoxLimit = tokens + 2 > SmartMaskPrompt.maximumTokens
            GeometryReader { proxy in
                let mapping = workspace.smartMaskTransformStack(in: proxy.size, displayScale: displayScale)
                ZStack(alignment: .top) {
                    Canvas { canvas, _ in
                        guard let mapping else { return }
                        drawPrompts(config.prompts, in: &canvas, mapping: mapping)
                        if let dragRect = interaction.activeBoxRect {
                            drawDragBox(dragRect, in: &canvas, blocked: atBoxLimit)
                        }
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard !interaction.isDragging else { return }
                            guard !atPointLimit, let mapping,
                                  let normalized = Self.viewportToPromptPoint(location, mapping: mapping) else {
                                workspace.clearClickHoverPreview()
                                return
                            }
                            workspace.updateClickHoverPreview(normalizedPoint: normalized)
                        case .ended:
                            workspace.clearClickHoverPreview()
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local)
                            .onChanged { value in
                                if interaction.dragStart == nil {
                                    interaction.dragStart = value.startLocation
                                }
                                interaction.dragCurrent = value.location
                                if interaction.activeBoxRect != nil {
                                    workspace.clearClickHoverPreview()
                                }
                            }
                            .onEnded { value in
                                let start = interaction.dragStart ?? value.startLocation
                                let end = value.location
                                interaction.clearDrag()
                                guard let mapping else { return }
                                let dist = hypot(end.x - start.x, end.y - start.y)
                                if dist >= Self.boxDragThreshold {
                                    guard !atBoxLimit else { return }
                                    if let box = Self.viewportRectToPromptBox(from: start, to: end, mapping: mapping) {
                                        workspace.addSmartMaskPrompt(box, to: layer.id)
                                    }
                                } else {
                                    guard !atPointLimit else { return }
                                    if let pt = Self.viewportToPromptPoint(end, mapping: mapping) {
                                        let exclude = NSEvent.modifierFlags.contains(.option)
                                        workspace.addSmartMaskPrompt(
                                            .point(x: Double(pt.x), y: Double(pt.y), positive: !exclude),
                                            to: layer.id
                                        )
                                    }
                                }
                            }
                    )
                    .contextMenu {
                        StyleMaskQuickActionsMenu(workspace: workspace, layer: layer)
                    }
                    .help(atPointLimit
                          ? "Prompt limit reached (\(SmartMaskPrompt.maximumTokens)/\(SmartMaskPrompt.maximumTokens)). Undo or clear points to add more."
                          : "Click to add an object, ⌥-click to exclude, or drag a box.")
                    .accessibilityLabel("Click mask selection overlay")
                    .accessibilityValue(promptAccessibilitySummary(config.prompts, atLimit: atPointLimit))

                    if atPointLimit {
                        Text("Prompt limit reached (\(tokens)/\(SmartMaskPrompt.maximumTokens)) — Undo or Clear to add more")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.black.opacity(0.75), in: Capsule())
                            .overlay(Capsule().strokeBorder(.orange.opacity(0.8), lineWidth: 1))
                            .padding(.top, 10)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            }
            .onDisappear {
                interaction.clearDrag()
                workspace.clearClickHoverPreview()
            }
        }
    }

    // MARK: - Coordinate Mapping (FrameTransformStack)

    /// Converts a SwiftUI top-left viewport point into normalized `[0, 1]^2` top-left oriented source coordinates
    /// matching `SmartMaskPrompt` and `SAM2MatteProvider`.
    private static func viewportToPromptPoint(
        _ viewPoint: CGPoint,
        mapping: Workspace.SmartMaskViewportMapping
    ) -> CGPoint? {
        let drawablePoint = CGPoint(x: viewPoint.x * mapping.scaleX, y: viewPoint.y * mapping.scaleY)
        guard let bottomLeftSource = mapping.stack.viewportToNormalizedSource(drawablePoint, topLeftOrigin: true) else {
            return nil
        }
        return CGPoint(
            x: min(1.0, max(0.0, bottomLeftSource.x)),
            y: min(1.0, max(0.0, 1.0 - bottomLeftSource.y))
        )
    }

    /// Converts a saved normalized `[0, 1]^2` top-left source coordinate back to SwiftUI top-left viewport points.
    private static func promptPointToViewport(
        x: Double,
        y: Double,
        mapping: Workspace.SmartMaskViewportMapping
    ) -> CGPoint? {
        let bottomLeftSource = CGPoint(x: x, y: 1.0 - y)
        guard let drawablePoint = mapping.stack.normalizedSourceToViewport(bottomLeftSource, topLeftOrigin: true) else {
            return nil
        }
        return CGPoint(x: drawablePoint.x / mapping.scaleX, y: drawablePoint.y / mapping.scaleY)
    }

    /// Maps a viewport drag rectangle into a normalized top-left source bounding box, preserving accuracy across
    /// crop, rotation, perspective, zoom, and pan.
    private static func viewportRectToPromptBox(
        from start: CGPoint,
        to end: CGPoint,
        mapping: Workspace.SmartMaskViewportMapping
    ) -> SmartMaskPrompt.Kind? {
        guard let fit = mapping.stack.viewportFit else { return nil }
        let picRect = CGRect(
            x: fit.flippedFrame.minX / mapping.scaleX,
            y: fit.flippedFrame.minY / mapping.scaleY,
            width: fit.flippedFrame.width / mapping.scaleX,
            height: fit.flippedFrame.height / mapping.scaleY
        )
        let rawRect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        let clipped = rawRect.intersection(picRect)
        guard !clipped.isNull, clipped.width > 1, clipped.height > 1 else { return nil }

        let corners = [
            CGPoint(x: clipped.minX, y: clipped.minY),
            CGPoint(x: clipped.maxX, y: clipped.minY),
            CGPoint(x: clipped.maxX, y: clipped.maxY),
            CGPoint(x: clipped.minX, y: clipped.maxY),
        ]
        let mapped = corners.compactMap { viewportToPromptPoint($0, mapping: mapping) }
        guard mapped.count >= 2 else { return nil }
        let minX = mapped.map(\.x).min() ?? 0
        let maxX = mapped.map(\.x).max() ?? 0
        let minY = mapped.map(\.y).min() ?? 0
        let maxY = mapped.map(\.y).max() ?? 0
        let width = min(1.0 - minX, maxX - minX)
        let height = min(1.0 - minY, maxY - minY)
        guard width > 1e-4, height > 1e-4 else { return nil }
        return .box(x: Double(minX), y: Double(minY), width: Double(width), height: Double(height))
    }

    // MARK: - Drawing

    private func drawPrompts(
        _ prompts: [SmartMaskPrompt],
        in canvas: inout GraphicsContext,
        mapping: Workspace.SmartMaskViewportMapping
    ) {
        for prompt in prompts {
            switch prompt.kind {
            case let .box(x, y, width, height):
                let corners = [
                    Self.promptPointToViewport(x: x, y: y, mapping: mapping),
                    Self.promptPointToViewport(x: x + width, y: y, mapping: mapping),
                    Self.promptPointToViewport(x: x + width, y: y + height, mapping: mapping),
                    Self.promptPointToViewport(x: x, y: y + height, mapping: mapping),
                ].compactMap { $0 }
                guard corners.count == 4 else { continue }
                var path = Path()
                path.move(to: corners[0])
                for corner in corners.dropFirst() { path.addLine(to: corner) }
                path.closeSubpath()
                canvas.fill(path, with: .color(.cyan.opacity(0.06)))
                canvas.stroke(path, with: .color(.black.opacity(0.7)), lineWidth: 3)
                canvas.stroke(path, with: .color(.cyan), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))

            case let .point(x, y, positive):
                guard let center = Self.promptPointToViewport(x: x, y: y, mapping: mapping) else { continue }
                drawPin(at: center, positive: positive, in: &canvas)
            }
        }
    }

    private func drawPin(at center: CGPoint, positive: Bool, in canvas: inout GraphicsContext) {
        let r = Self.pinDiameter * 0.5
        let circleRect = CGRect(x: center.x - r, y: center.y - r, width: Self.pinDiameter, height: Self.pinDiameter)
        let circle = Path(ellipseIn: circleRect)
        let fill: Color = positive ? .cyan : .orange
        canvas.fill(circle, with: .color(fill))
        canvas.stroke(circle, with: .color(.black.opacity(0.85)), lineWidth: 1.5)

        var glyph = Path()
        let arm: CGFloat = 3.5
        glyph.move(to: CGPoint(x: center.x - arm, y: center.y))
        glyph.addLine(to: CGPoint(x: center.x + arm, y: center.y))
        if positive {
            glyph.move(to: CGPoint(x: center.x, y: center.y - arm))
            glyph.addLine(to: CGPoint(x: center.x, y: center.y + arm))
        }
        canvas.stroke(glyph, with: .color(.black.opacity(0.9)),
                      style: StrokeStyle(lineWidth: 2, lineCap: .round))
    }

    private func drawDragBox(_ rect: CGRect, in canvas: inout GraphicsContext, blocked: Bool) {
        let path = Path(rect)
        let color: Color = blocked ? .orange : .cyan
        canvas.fill(path, with: .color(color.opacity(0.08)))
        canvas.stroke(path, with: .color(.black.opacity(0.75)), lineWidth: 3)
        canvas.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
    }

    private func promptAccessibilitySummary(_ prompts: [SmartMaskPrompt], atLimit: Bool) -> String {
        if prompts.isEmpty {
            return "No prompts placed. Click to add an object."
        }
        var summary = "\(prompts.count) prompt" + (prompts.count == 1 ? "" : "s")
        if atLimit { summary += ", limit reached" }
        return summary
    }

    @MainActor
    private final class Interaction: ObservableObject {
        @Published var dragStart: CGPoint?
        @Published var dragCurrent: CGPoint?

        var isDragging: Bool { dragStart != nil }

        var activeBoxRect: CGRect? {
            guard let start = dragStart, let current = dragCurrent,
                  hypot(current.x - start.x, current.y - start.y) >= SmartMaskOverlay.boxDragThreshold else {
                return nil
            }
            return CGRect(
                x: min(start.x, current.x),
                y: min(start.y, current.y),
                width: abs(current.x - start.x),
                height: abs(current.y - start.y)
            )
        }

        func clearDrag() {
            dragStart = nil
            dragCurrent = nil
        }
    }
}

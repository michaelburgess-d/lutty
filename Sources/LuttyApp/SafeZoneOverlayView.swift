import LuttyCore
import SwiftUI

/// Non-interactive framing overlay rendering Instagram safe-zone masks, hairlines, and 3:4 profile-grid guides.
struct SafeZoneOverlayView: View {
    private enum Source {
        case workspace(Workspace)
        case geometry(SafeZoneOverlayGeometry?)
    }

    private let source: Source

    init(workspace: Workspace) {
        self.source = .workspace(workspace)
    }

    init(geometry: SafeZoneOverlayGeometry?) {
        self.source = .geometry(geometry)
    }

    var body: some View {
        switch source {
        case .workspace(let workspace):
            WorkspaceSafeZoneOverlay(workspace: workspace)
        case .geometry(let geometry):
            if let geometry {
                SafeZoneCanvas(geometry: geometry)
            }
        }
    }
}

/// The safe-zone guide on a Reel or Composite export preview, over the picture fitted in the stage. The guides mark
/// Instagram's buttons on an upright picture, so other shapes have neither the guide nor its control.
struct ExportSafeZoneOverlay: View {
    /// What "Follow Export Preset" follows here: an upright project is posted as a Reel, whatever the Photo and Video
    /// export is set to.
    static let preset = ExportTarget.instagramReel.rawValue

    static func applies(to canvas: CGSize) -> Bool { canvas.width > 0 && canvas.width * 16 == canvas.height * 9 }

    @ObservedObject var workspace: Workspace
    /// The export's size in pixels.
    let canvas: CGSize

    var body: some View {
        if Self.applies(to: canvas) {
            GeometryReader { proxy in
                let scale = min(proxy.size.width / canvas.width, proxy.size.height / canvas.height)
                let size = CGSize(width: canvas.width * scale, height: canvas.height * scale)
                let frame = CGRect(x: (proxy.size.width - size.width) / 2, y: (proxy.size.height - size.height) / 2,
                                   width: size.width, height: size.height)
                SafeZoneOverlayView(geometry: SafeZoneLayout.regions(
                    for: workspace.layout.safeZoneGuide,
                    in: frame,
                    exportPreset: Self.preset,
                    showGridCrop: workspace.layout.showReelGridCrop,
                    topLeftOrigin: true
                ))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct WorkspaceSafeZoneOverlay: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { proxy in
            if let geometry = workspace.safeZoneGeometry(in: proxy.size, displayScale: displayScale) {
                SafeZoneCanvas(geometry: geometry)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SafeZoneCanvas: View {
    let geometry: SafeZoneOverlayGeometry

    var body: some View {
        Canvas { context, canvasSize in
            drawOverlay(in: &context, canvasSize: canvasSize)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawOverlay(in context: inout GraphicsContext, canvasSize: CGSize) {
        let frame = geometry.frame
        let tintFill = LuttyTheme.live.opacity(0.16)
        let hatchColor = Color.white.opacity(0.12)
        let darkHalo = Color.black.opacity(0.55)
        let lightStroke = Color.white.opacity(0.74)

        if geometry.guide == .instagramGridCrop, let gridRect = geometry.gridCropRect {
            var outerVeil = Path(frame)
            outerVeil.addRect(gridRect)
            context.fill(outerVeil, with: .color(.black.opacity(0.18)), style: FillStyle(eoFill: true))
        }

        for region in geometry.excludedRects {
            let rect = region.rect
            guard rect.width > 0.5, rect.height > 0.5 else { continue }
            context.fill(Path(rect), with: .color(tintFill))
            drawDiagonalHatch(in: rect, color: hatchColor, context: &context)
            let outline = Path(rect)
            context.stroke(outline, with: .color(darkHalo), lineWidth: 2)
            context.stroke(outline, with: .color(lightStroke), lineWidth: 0.9)
            drawRegionLabel(region, context: &context)
        }

        if let gridRect = geometry.gridCropRect, gridRect.width > 2, gridRect.height > 2 {
            let dashedHalo = StrokeStyle(lineWidth: 2.2, dash: [6, 5])
            let dashedLight = StrokeStyle(lineWidth: 1.0, dash: [6, 5])
            let gridPath = Path(gridRect)
            context.stroke(gridPath, with: .color(darkHalo), style: dashedHalo)
            context.stroke(gridPath, with: .color(Color.white.opacity(0.84)), style: dashedLight)
        }

        if let squareRect = geometry.squareCropRect, squareRect.width > 12, squareRect.height > 12 {
            drawCornerTicks(in: squareRect, darkHalo: darkHalo, lightStroke: Color.white.opacity(0.75), context: &context)
        }

        drawAspectMismatchNote(in: &context, canvasSize: canvasSize)
    }

    private func drawAspectMismatchNote(in context: inout GraphicsContext, canvasSize: CGSize) {
        guard let note = geometry.aspectMismatchNote else { return }
        let visibleFrame = geometry.frame.intersection(CGRect(origin: .zero, size: canvasSize))
        guard !visibleFrame.isNull, visibleFrame.width >= 110, visibleFrame.height >= 44 else { return }
        let maxPillWidth = max(0, visibleFrame.width - 16)
        guard maxPillWidth >= 40 else { return }
        let resolved = context.resolve(
            Text(note)
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundColor(.white)
        )
        let maxTextWidth = max(0, maxPillWidth - 14)
        let measured = resolved.measure(in: CGSize(width: maxTextWidth, height: 28))
        let pillWidth = min(maxPillWidth, measured.width + 14)
        let pillHeight = min(visibleFrame.height - 16, measured.height + 6)
        let pillRect = CGRect(
            x: visibleFrame.minX + 8,
            y: visibleFrame.minY + 8,
            width: pillWidth,
            height: pillHeight
        )
        context.drawLayer { layer in
            layer.clip(to: Path(visibleFrame))
            let pillPath = Path(roundedRect: pillRect, cornerRadius: pillHeight / 2)
            layer.fill(pillPath, with: .color(.black.opacity(0.68)))
            layer.stroke(pillPath, with: .color(.white.opacity(0.28)), lineWidth: 0.75)
            layer.clip(to: pillPath)
            layer.draw(resolved, in: pillRect.insetBy(dx: 7, dy: 3))
        }
    }

    private func drawDiagonalHatch(in rect: CGRect, color: Color, context: inout GraphicsContext) {
        let step: CGFloat = 14
        var hatch = Path()
        let span = rect.width + rect.height
        var offset: CGFloat = -rect.height
        while offset < span {
            hatch.move(to: CGPoint(x: rect.minX + offset, y: rect.maxY))
            hatch.addLine(to: CGPoint(x: rect.minX + offset + rect.height, y: rect.minY))
            offset += step
        }
        context.drawLayer { layer in
            layer.clip(to: Path(rect))
            layer.stroke(hatch, with: .color(color), lineWidth: 0.75)
        }
    }

    private func drawRegionLabel(_ region: SafeZoneRegion, context: inout GraphicsContext) {
        let rect = region.rect
        switch region.role {
        case .topBar:
            guard rect.width >= 68, rect.height >= 24 else { return }
        case .rightActions:
            guard rect.width >= 44, rect.height >= 40 else { return }
        case .bottomBar:
            guard rect.width >= 96, rect.height >= 24 else { return }
        }
        let title = region.role.label(for: geometry.guide)
        let resolved = context.resolve(
            Text(title)
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundColor(.white.opacity(0.92))
        )
        let textSize = resolved.measure(in: rect.size)
        let pillSize = CGSize(width: textSize.width + 12, height: textSize.height + 5)
        guard pillSize.width <= rect.width - 4, pillSize.height <= rect.height - 4 else { return }
        let pillRect = CGRect(
            x: rect.midX - pillSize.width / 2,
            y: rect.midY - pillSize.height / 2,
            width: pillSize.width,
            height: pillSize.height
        )
        let pillPath = Path(roundedRect: pillRect, cornerRadius: pillSize.height / 2)
        context.fill(pillPath, with: .color(.black.opacity(0.55)))
        context.stroke(pillPath, with: .color(.white.opacity(0.26)), lineWidth: 0.75)
        context.draw(resolved, at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
    }

    private func drawCornerTicks(in rect: CGRect, darkHalo: Color, lightStroke: Color, context: inout GraphicsContext) {
        let tick = min(14, min(rect.width, rect.height) * 0.12)
        var path = Path()
        // Top-left
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + tick))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + tick, y: rect.minY))
        // Top-right
        path.move(to: CGPoint(x: rect.maxX - tick, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + tick))
        // Bottom-right
        path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - tick))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - tick, y: rect.maxY))
        // Bottom-left
        path.move(to: CGPoint(x: rect.minX + tick, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - tick))

        context.stroke(path, with: .color(darkHalo), lineWidth: 2.2)
        context.stroke(path, with: .color(lightStroke), lineWidth: 1.0)
    }
}

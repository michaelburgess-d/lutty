import AppKit
import LuttyCore
import SwiftUI

/// Photoshop-style Retouch overlay renderer drawn over the viewer in `RetouchViewMapping` coordinates:
/// - Outer brush diameter ring + inner dashed hardness ring
/// - `⌥` held target reticle cursor
/// - Persistent Sampled Area Indicator at the picked donor source
/// - Live Donor Sample Overlay Preview clipped inside the brush ring before clicking
/// - Synchronized moving source crosshair (`+`) during drag
/// - Non-blocking missing-donor prompt pill
/// - Patch freehand lasso & dragged marquee overlay
/// - Find Dust clickable candidate markers
/// - Legacy spots & committed operations guides
@MainActor
enum RetouchOverlayCursor {
    static let missingDonorMessage = "Option-click or Right-click to pick source"

    static func draw(
        in context: inout GraphicsContext,
        mapping: RetouchViewMapping,
        workspace: Workspace,
        session: RetouchSession,
        overLegacyTarget: Bool
    ) {
        let picture = mapping.pictureRect
        context.clip(to: Path(picture))

        if session.temporaryCompareActive {
            drawBadgePill(
                "Before · Retouch Off (press \\ to return)",
                at: CGPoint(x: picture.midX, y: picture.minY + 24),
                in: &context,
                bounds: picture
            )
            return
        }

        let accent = LuttyTheme.accent
        let brush = workspace.retouchBrush
        let pointer = session.pointerState
        let currentTime = workspace.overlayTime

        // 1. Committed legacy spots & Plan 14 operations when overlays are shown
        if workspace.showRetouchSpots {
            drawLegacySpots(in: &context, mapping: mapping, workspace: workspace, session: session, accent: accent)
            drawCommittedOperations(in: &context, mapping: mapping, workspace: workspace, session: session, currentTime: currentTime, accent: accent)
        }

        // 2. Pending legacy spot search ring
        if let pending = session.pendingCenter {
            let outline = mapping.outline(center: pending, radius: brush.spotRadius)
            ring(outline.path, in: &context, color: accent, width: 1.5, dash: [2, 3])
        }

        // 3. Find Dust candidate markers (clickable accept + dismiss badge)
        if !session.dustCandidates.isEmpty {
            drawDustCandidates(in: &context, mapping: mapping, candidates: session.dustCandidates)
        }

        // 4. Patch freehand lasso & dragged marquee indicator
        if let contour = pointer.activePatchContour, !contour.isEmpty {
            drawPatchLasso(
                in: &context,
                mapping: mapping,
                contour: contour,
                offset: pointer.activePatchOffset,
                mode: brush.patchMode,
                accent: accent
            )
        }

        // 5. Persistent Sampled Area Indicator & synchronized moving donor crosshair
        if brush.tool.requiresManualDonor {
            drawDonorIndicators(
                in: &context,
                mapping: mapping,
                brush: brush,
                pointer: pointer,
                accent: accent
            )
        }

        // 6. Active brush cursor (or ⌥ target reticle) + live donor sample overlay preview
        guard !session.spacePanHeld, session.donorDrag == nil, session.spotDrag == nil else { return }

        if let hover = session.hover,
           !overLegacyTarget,
           let center = mapping.fraction(at: hover, insideCrop: true) {
            if session.optionKeyHeld && brush.tool.requiresManualDonor {
                drawOptionTargetReticle(at: hover, mapping: mapping, center: center, brush: brush, accent: accent, in: &context)
            } else if brush.tool == .patch {
                drawPatchCursor(at: hover, hasContour: pointer.activePatchContour != nil, in: &context)
            } else {
                drawBrushCursor(
                    at: hover,
                    center: center,
                    mapping: mapping,
                    brush: brush,
                    session: session,
                    in: &context
                )
            }

            // 7. Non-blocking cursor pill when painting Heal/Clone without an active donor source
            if pointer.needsDonorPrompt && brush.tool.requiresManualDonor && pointer.activeDonorSource == nil {
                drawBadgePill(
                    missingDonorMessage,
                    at: CGPoint(x: hover.x, y: hover.y + max(24, mapping.outline(center: center, radius: brush.radius).radius + 18)),
                    in: &context,
                    bounds: picture
                )
            }
        }
    }

    // MARK: - Brush Cursor & Live Donor Overlay

    private static func drawBrushCursor(
        at viewPoint: CGPoint,
        center: CGPoint,
        mapping: RetouchViewMapping,
        brush: RetouchBrush,
        session: RetouchSession,
        in context: inout GraphicsContext
    ) {
        let outer = mapping.outline(center: center, radius: brush.radius)

        // Optional live donor sample overlay preview clipped inside the brush ring before/during painting
        if session.showSourceOverlay,
           brush.tool.requiresManualDonor,
           session.sourceOverlayOpacity > 0.01,
           let preview = session.sourceOverlayPreview,
           !outer.path.isEmpty {
            let bounds = outer.path.boundingRect
            if bounds.width > 2, bounds.height > 2 {
                var clipped = context
                clipped.clip(to: outer.path)
                clipped.opacity = min(1, max(0, session.sourceOverlayOpacity))
                clipped.draw(Image(nsImage: preview), in: bounds)
            }
        }

        // Solid outer brush diameter ring
        ring(outer.path, in: &context, color: .white, width: 1.25)

        // Inner dashed hardness / feather falloff ring (`radius * hardness`)
        if brush.hardness > 0.02 && brush.hardness < 0.98 {
            let inner = mapping.outline(center: center, radius: brush.radius * brush.hardness)
            context.stroke(inner.path, with: .color(.black.opacity(0.45)), style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
            context.stroke(inner.path, with: .color(.white.opacity(0.75)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }

        // Subtle centre dot for precision alignment on larger brushes
        if outer.radius >= 14 {
            let dot = Path(ellipseIn: CGRect(x: viewPoint.x - 1.5, y: viewPoint.y - 1.5, width: 3, height: 3))
            context.fill(dot, with: .color(.black.opacity(0.7)))
            context.fill(Path(ellipseIn: CGRect(x: viewPoint.x - 1, y: viewPoint.y - 1, width: 2, height: 2)), with: .color(.white))
        }
    }

    // MARK: - Option-Held Reticle Cursor

    private static func drawOptionTargetReticle(
        at viewPoint: CGPoint,
        mapping: RetouchViewMapping,
        center: CGPoint,
        brush: RetouchBrush,
        accent: Color,
        in context: inout GraphicsContext
    ) {
        let outer = mapping.outline(center: center, radius: brush.radius)
        let targetRadius = max(12, min(22, outer.radius))
        let targetRing = Path(ellipseIn: CGRect(
            x: viewPoint.x - targetRadius,
            y: viewPoint.y - targetRadius,
            width: targetRadius * 2,
            height: targetRadius * 2
        ))
        // Faint brush-size preview ring if brush is larger than the target reticle
        if outer.radius > targetRadius + 4 {
            ring(outer.path, in: &context, color: accent.opacity(0.55), width: 1, dash: [4, 3])
        }
        ring(targetRing, in: &context, color: accent, width: 1.6)
        drawCrosshair(at: viewPoint, arm: targetRadius + 5, gap: 4, color: accent, in: &context)
    }

    // MARK: - Sampled Area Indicator & Synchronized Source Crosshair

    private static func drawDonorIndicators(
        in context: inout GraphicsContext,
        mapping: RetouchViewMapping,
        brush: RetouchBrush,
        pointer: RetouchPointerState,
        accent: Color
    ) {
        let isDraggingStroke = pointer.activeStroke != nil
        if isDraggingStroke,
           let liveDonor = pointer.synchronizedDonorPoint(aspectRatio: mapping.aspectRatio),
           RetouchOverlayCursor.isInsideUnit(liveDonor) {
            let donorView = mapping.viewPoint(fraction: liveDonor)
            let scaledRadius = brush.radius / max(0.25, brush.sourceTransform.scale)
            let donorOutline = mapping.outline(center: liveDonor, radius: scaledRadius)

            // Faint connector from synchronized source to active brush tip
            if let tip = pointer.activeStroke?.points.last?.cgPoint {
                let tipView = mapping.viewPoint(fraction: tip)
                var link = Path()
                link.move(to: donorView)
                link.addLine(to: tipView)
                context.stroke(link, with: .color(.black.opacity(0.45)), style: StrokeStyle(lineWidth: 2, dash: [3, 4]))
                context.stroke(link, with: .color(accent.opacity(0.75)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            }

            ring(donorOutline.path, in: &context, color: accent.opacity(0.85), width: 1.25, dash: [4, 3])
            drawCrosshair(at: donorView, arm: 9, gap: 2, color: accent, in: &context)
        } else if let picked = pointer.activeDonorSource, RetouchOverlayCursor.isInsideUnit(picked) {
            // Persistent Sampled Area Indicator at the picked donor coordinates
            let displayDonor = pointer.synchronizedDonorPoint(aspectRatio: mapping.aspectRatio) ?? picked
            let anchorPoint = RetouchOverlayCursor.isInsideUnit(displayDonor) ? displayDonor : picked
            let donorView = mapping.viewPoint(fraction: anchorPoint)
            let scaledRadius = brush.radius / max(0.25, brush.sourceTransform.scale)
            let outer = mapping.outline(center: anchorPoint, radius: scaledRadius)
            ring(outer.path, in: &context, color: accent, width: 1.4, dash: [5, 4])
            if brush.hardness > 0.02 && brush.hardness < 0.98 {
                let inner = mapping.outline(center: anchorPoint, radius: scaledRadius * brush.hardness)
                context.stroke(inner.path, with: .color(accent.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
            drawCrosshair(at: donorView, arm: 8, gap: 2, color: accent, in: &context)
        }
    }

    // MARK: - Patch Freehand Lasso & Dragged Marquee

    private static func drawPatchCursor(at viewPoint: CGPoint, hasContour: Bool, in context: inout GraphicsContext) {
        drawCrosshair(at: viewPoint, arm: hasContour ? 8 : 10, gap: 3, color: .white, in: &context)
    }

    private static func drawPatchLasso(
        in context: inout GraphicsContext,
        mapping: RetouchViewMapping,
        contour: [CGPoint],
        offset: CGPoint?,
        mode: RetouchPatchMode,
        accent: Color
    ) {
        let viewVerts = contour.map { mapping.viewPoint(fraction: $0) }
        guard !viewVerts.isEmpty else { return }
        var basePath = Path()
        basePath.move(to: viewVerts[0])
        for pt in viewVerts.dropFirst() { basePath.addLine(to: pt) }
        if viewVerts.count >= 3 { basePath.closeSubpath() }

        context.fill(basePath, with: .color(accent.opacity(offset == nil ? 0.12 : 0.07)))
        ring(basePath, in: &context, color: .white, width: 1.5, dash: [5, 4])

        if let offset, offset != .zero {
            let shifted = contour.map { CGPoint(x: $0.x + offset.x, y: $0.y + offset.y) }
            let shiftedView = shifted.map { mapping.viewPoint(fraction: $0) }
            var shiftedPath = Path()
            shiftedPath.move(to: shiftedView[0])
            for pt in shiftedView.dropFirst() { shiftedPath.addLine(to: pt) }
            if shiftedView.count >= 3 { shiftedPath.closeSubpath() }

            ring(shiftedPath, in: &context, color: accent, width: 1.75, dash: [4, 3])

            let baseCenter = centroid(of: viewVerts)
            let shiftedCenter = centroid(of: shiftedView)
            var arrow = Path()
            if mode == .sourceToDestination {
                arrow.move(to: shiftedCenter)
                arrow.addLine(to: baseCenter)
            } else {
                arrow.move(to: baseCenter)
                arrow.addLine(to: shiftedCenter)
            }
            context.stroke(arrow, with: .color(.black.opacity(0.65)), style: StrokeStyle(lineWidth: 3))
            context.stroke(arrow, with: .color(accent), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        }
    }

    // MARK: - Find Dust Candidate Markers

    static func dustDismissBadgeCenter(for candidate: RetouchDustCandidate, mapping: RetouchViewMapping) -> CGPoint {
        let outline = mapping.outline(center: candidate.center, radius: max(candidate.radius, 0.008))
        let r = max(10, outline.radius)
        let angle = -CGFloat.pi / 4
        return CGPoint(x: outline.center.x + cos(angle) * (r + 5), y: outline.center.y + sin(angle) * (r + 5))
    }

    private static func drawDustCandidates(
        in context: inout GraphicsContext,
        mapping: RetouchViewMapping,
        candidates: [RetouchDustCandidate]
    ) {
        let amber = LuttyTheme.warning
        for candidate in candidates {
            let outline = mapping.outline(center: candidate.center, radius: max(candidate.radius, 0.006))
            let r = max(10, outline.radius)
            let circle = Path(ellipseIn: CGRect(x: outline.center.x - r, y: outline.center.y - r, width: r * 2, height: r * 2))
            context.fill(circle, with: .color(amber.opacity(0.14)))
            ring(circle, in: &context, color: amber, width: 1.5, dash: [3, 3])

            // Small clickable dismiss badge (`×`) at top-right of each marker
            let badge = dustDismissBadgeCenter(for: candidate, mapping: mapping)
            let badgeCircle = Path(ellipseIn: CGRect(x: badge.x - 6, y: badge.y - 6, width: 12, height: 12))
            context.fill(badgeCircle, with: .color(.black.opacity(0.85)))
            context.stroke(badgeCircle, with: .color(.white.opacity(0.85)), lineWidth: 1)
            var xMark = Path()
            xMark.move(to: CGPoint(x: badge.x - 2.5, y: badge.y - 2.5))
            xMark.addLine(to: CGPoint(x: badge.x + 2.5, y: badge.y + 2.5))
            xMark.move(to: CGPoint(x: badge.x + 2.5, y: badge.y - 2.5))
            xMark.addLine(to: CGPoint(x: badge.x - 2.5, y: badge.y + 2.5))
            context.stroke(xMark, with: .color(.white), lineWidth: 1.2)
        }
    }

    // MARK: - Committed Legacy Spots & Operations (numbered overlays + UX-281 handles)

    /// Position of the trailing edge resize handle on a placed spot's ring (UX-281).
    static func spotEdgeHandlePoint(for outline: (path: Path, center: CGPoint, radius: CGFloat)) -> CGPoint {
        CGPoint(x: outline.center.x + max(8, outline.radius), y: outline.center.y)
    }

    private static func drawSpotHandles(
        for outline: (path: Path, center: CGPoint, radius: CGFloat),
        color: Color,
        in context: inout GraphicsContext
    ) {
        // Centre move handle
        let centerDot = Path(ellipseIn: CGRect(x: outline.center.x - 3.5, y: outline.center.y - 3.5, width: 7, height: 7))
        context.fill(centerDot, with: .color(color))
        context.stroke(centerDot, with: .color(.black.opacity(0.75)), lineWidth: 1.2)
        // Edge resize handle
        let edge = spotEdgeHandlePoint(for: outline)
        let edgeDot = Path(ellipseIn: CGRect(x: edge.x - 4, y: edge.y - 4, width: 8, height: 8))
        context.fill(edgeDot, with: .color(.white))
        context.stroke(edgeDot, with: .color(color), lineWidth: 1.6)
    }

    private static func drawNumberBadge(
        _ number: Int,
        near center: CGPoint,
        radius: CGFloat,
        selected: Bool,
        accent: Color,
        in context: inout GraphicsContext
    ) {
        let badgeCenter = CGPoint(x: center.x - max(8, radius * 0.72), y: center.y - max(8, radius * 0.72))
        let resolved = context.resolve(
            Text("\(number)")
                .font(LuttyTheme.captionFont.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
        )
        let size = resolved.measure(in: CGSize(width: 28, height: 18))
        let w = max(15, size.width + 6)
        let h = max(15, size.height + 2)
        let rect = CGRect(x: badgeCenter.x - w / 2, y: badgeCenter.y - h / 2, width: w, height: h)
        let shape = Path(roundedRect: rect, cornerRadius: LuttyTheme.badgeCornerRadius)
        context.fill(shape, with: .color(selected ? accent.opacity(0.92) : .black.opacity(0.75)))
        context.stroke(shape, with: .color(.white.opacity(selected ? 0.9 : 0.45)), lineWidth: 0.9)
        context.draw(resolved, at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
    }

    private static func drawLegacySpots(
        in context: inout GraphicsContext,
        mapping: RetouchViewMapping,
        workspace: Workspace,
        session: RetouchSession,
        accent: Color
    ) {
        let spots = workspace.grade.retouch
        let opsOffset = workspace.grade.retouchOperations.count
        let selected = workspace.selectedRetouchSpot
        let donorDrag = session.donorDrag
        let spotDrag = session.spotDrag
        for (idx, spot) in spots.enumerated() {
            let targetID = EditableRetouchSpotTarget.legacy(spot.id)
            let isSelected = spot.id == selected
            let isHovered = session.hoveredSpotTarget == targetID
            let activeDrag = spotDrag?.target == targetID ? spotDrag : nil
            let center = activeDrag?.center ?? spot.center
            let radius = activeDrag?.radius ?? (isSelected && session.sliderActive ? workspace.retouchBrush.spotRadius : spot.radius)
            let target = mapping.outline(center: center, radius: radius)
            let ringColor: Color = isSelected ? accent : .white
            ring(target.path, in: &context, color: ringColor, width: isSelected || isHovered ? 2 : 1.25)
            drawNumberBadge(opsOffset + idx + 1, near: target.center, radius: target.radius,
                            selected: isSelected, accent: accent, in: &context)
            if isSelected || isHovered {
                drawSpotHandles(for: target, color: isSelected ? accent : .white, in: &context)
            }
            guard isSelected else { continue }
            var donorCenter = CGPoint(x: center.x + spot.sourceOffset.x, y: center.y + spot.sourceOffset.y)
            if let donorDrag, donorDrag.target == targetID { donorCenter = donorDrag.donor }
            let donor = mapping.outline(center: donorCenter, radius: radius)
            var link = Path()
            link.move(to: target.center)
            link.addLine(to: donor.center)
            context.stroke(link, with: .color(.black.opacity(0.6)), style: StrokeStyle(lineWidth: 3))
            context.stroke(link, with: .color(accent.opacity(0.9)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            ring(donor.path, in: &context, color: accent, width: 1.5, dash: [5, 4])
            let handle = Path(ellipseIn: CGRect(x: donor.center.x - 4, y: donor.center.y - 4, width: 8, height: 8))
            context.fill(handle, with: .color(accent))
            context.stroke(handle, with: .color(.black.opacity(0.7)), lineWidth: 1)
        }
    }

    private static func drawCommittedOperations(
        in context: inout GraphicsContext,
        mapping: RetouchViewMapping,
        workspace: Workspace,
        session: RetouchSession,
        currentTime: Double?,
        accent: Color
    ) {
        let selectedID = workspace.selectedRetouchOperation
        let spotDrag = session.spotDrag
        let donorDrag = session.donorDrag
        for (idx, operation) in workspace.grade.retouchOperations.enumerated() {
            let number = idx + 1
            let targetID = EditableRetouchSpotTarget.operation(operation.id)
            let isSelected = operation.id == selectedID
            let isHovered = session.hoveredSpotTarget == targetID
            let active = operation.isActive(at: currentTime)
            let baseColor: Color = isSelected ? accent : (isHovered ? .white : (active ? .white.opacity(0.65) : .white.opacity(0.28)))
            let width: CGFloat = (isSelected || isHovered) ? 1.8 : 1.0
            let dash: [CGFloat] = active ? ((isSelected || isHovered) ? [] : [3, 3]) : [2, 4]
            let activeDrag = spotDrag?.target == targetID ? spotDrag : nil

            switch operation {
            case .spot(let spot):
                let center = activeDrag?.center ?? spot.center
                let radius = activeDrag?.radius ?? spot.radius
                let outline = mapping.outline(center: center, radius: radius)
                ring(outline.path, in: &context, color: baseColor, width: width, dash: dash)
                drawNumberBadge(number, near: outline.center, radius: outline.radius,
                                selected: isSelected, accent: accent, in: &context)
                if isSelected || isHovered {
                    drawSpotHandles(for: outline, color: isSelected ? accent : .white, in: &context)
                }
            case .stroke(let stroke):
                guard let first = stroke.points.first else { continue }
                if stroke.points.count == 1 {
                    let center = activeDrag?.center ?? first.cgPoint
                    let radius = activeDrag?.radius ?? stroke.radius
                    let outline = mapping.outline(center: center, radius: radius)
                    ring(outline.path, in: &context, color: baseColor, width: width, dash: dash)
                    drawNumberBadge(number, near: outline.center, radius: outline.radius,
                                    selected: isSelected, accent: accent, in: &context)
                    if (isSelected || isHovered), Workspace.isEditableSpotOperation(operation) {
                        drawSpotHandles(for: outline, color: isSelected ? accent : .white, in: &context)
                    }
                    if isSelected, let offset = stroke.sourceOffset {
                        var donor = CGPoint(x: center.x + Double(offset.x), y: center.y + Double(offset.y))
                        if let donorDrag, donorDrag.target == targetID { donor = donorDrag.donor }
                        if isInsideUnit(donor) {
                            let donorOutline = mapping.outline(center: donor, radius: radius)
                            var link = Path()
                            link.move(to: donorOutline.center)
                            link.addLine(to: outline.center)
                            context.stroke(link, with: .color(.black.opacity(0.55)), style: StrokeStyle(lineWidth: 2.5, dash: [4, 3]))
                            context.stroke(link, with: .color(accent), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            ring(donorOutline.path, in: &context, color: accent, width: 1.4, dash: [5, 4])
                            drawCrosshair(at: donorOutline.center, arm: 6, gap: 2, color: accent, in: &context)
                        }
                    }
                } else {
                    var path = Path()
                    let firstView = mapping.viewPoint(fraction: first.cgPoint)
                    path.move(to: firstView)
                    for pt in stroke.points.dropFirst() {
                        path.addLine(to: mapping.viewPoint(fraction: pt.cgPoint))
                    }
                    context.stroke(path, with: .color(.black.opacity(0.55)),
                                   style: StrokeStyle(lineWidth: width + 2, lineCap: .round, lineJoin: .round, dash: dash))
                    context.stroke(path, with: .color(baseColor),
                                   style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: dash))
                    drawNumberBadge(number, near: firstView, radius: 10, selected: isSelected, accent: accent, in: &context)
                    if isSelected {
                        let startRing = mapping.outline(center: first.cgPoint, radius: stroke.radius)
                        ring(startRing.path, in: &context, color: accent.opacity(0.75), width: 1.2, dash: [4, 3])
                    }
                    if isSelected, let offset = stroke.sourceOffset {
                        let donor = CGPoint(x: first.x + Double(offset.x), y: first.y + Double(offset.y))
                        if isInsideUnit(donor) {
                            let donorView = mapping.viewPoint(fraction: donor)
                            var link = Path()
                            link.move(to: donorView)
                            link.addLine(to: firstView)
                            context.stroke(link, with: .color(.black.opacity(0.55)), style: StrokeStyle(lineWidth: 2.5, dash: [4, 3]))
                            context.stroke(link, with: .color(accent), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            drawCrosshair(at: donorView, arm: 6, gap: 2, color: accent, in: &context)
                        }
                    }
                }
            case .patch(let patch):
                let verts = patch.contour.map { mapping.viewPoint(fraction: $0) }
                guard verts.count >= 3 else { continue }
                var path = Path()
                path.move(to: verts[0])
                for pt in verts.dropFirst() { path.addLine(to: pt) }
                path.closeSubpath()
                ring(path, in: &context, color: baseColor, width: width, dash: dash)
                drawNumberBadge(number, near: centroid(of: verts), radius: 12, selected: isSelected, accent: accent, in: &context)
            }
        }
    }

    // MARK: - Primitives

    static func ring(
        _ path: Path,
        in context: inout GraphicsContext,
        color: Color,
        width: CGFloat,
        dash: [CGFloat] = []
    ) {
        context.stroke(path, with: .color(.black.opacity(0.65)), style: StrokeStyle(lineWidth: width + 2, dash: dash))
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, dash: dash))
    }

    private static func drawCrosshair(
        at center: CGPoint,
        arm: CGFloat,
        gap: CGFloat,
        color: Color,
        in context: inout GraphicsContext
    ) {
        var lines = Path()
        lines.move(to: CGPoint(x: center.x - arm, y: center.y))
        lines.addLine(to: CGPoint(x: center.x - gap, y: center.y))
        lines.move(to: CGPoint(x: center.x + gap, y: center.y))
        lines.addLine(to: CGPoint(x: center.x + arm, y: center.y))
        lines.move(to: CGPoint(x: center.x, y: center.y - arm))
        lines.addLine(to: CGPoint(x: center.x, y: center.y - gap))
        lines.move(to: CGPoint(x: center.x, y: center.y + gap))
        lines.addLine(to: CGPoint(x: center.x, y: center.y + arm))
        context.stroke(lines, with: .color(.black.opacity(0.75)), style: StrokeStyle(lineWidth: 3, lineCap: .round))
        context.stroke(lines, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
    }

    private static func drawBadgePill(
        _ message: String,
        at proposedCenter: CGPoint,
        in context: inout GraphicsContext,
        bounds: CGRect
    ) {
        let resolved = context.resolve(
            Text(message)
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(.white)
        )
        let textSize = resolved.measure(in: CGSize(width: max(120, bounds.width - 24), height: 40))
        let pillSize = CGSize(width: textSize.width + 18, height: textSize.height + 10)
        let clampedX = min(bounds.maxX - pillSize.width / 2 - 8, max(bounds.minX + pillSize.width / 2 + 8, proposedCenter.x))
        let clampedY = min(bounds.maxY - pillSize.height / 2 - 8, max(bounds.minY + pillSize.height / 2 + 8, proposedCenter.y))
        let rect = CGRect(
            x: clampedX - pillSize.width / 2,
            y: clampedY - pillSize.height / 2,
            width: pillSize.width,
            height: pillSize.height
        )
        let pill = Path(roundedRect: rect, cornerRadius: pillSize.height / 2)
        context.fill(pill, with: .color(.black.opacity(0.82)))
        context.stroke(pill, with: .color(.white.opacity(0.22)), lineWidth: 1)
        context.draw(resolved, at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
    }

    private static func centroid(of points: [CGPoint]) -> CGPoint {
        guard !points.isEmpty else { return .zero }
        let count = CGFloat(points.count)
        let sx = points.reduce(CGFloat(0)) { $0 + $1.x }
        let sy = points.reduce(CGFloat(0)) { $0 + $1.y }
        return CGPoint(x: sx / count, y: sy / count)
    }

    private static func isInsideUnit(_ point: CGPoint) -> Bool {
        point.x.isFinite && point.y.isFinite && (0...1).contains(point.x) && (0...1).contains(point.y)
    }
}

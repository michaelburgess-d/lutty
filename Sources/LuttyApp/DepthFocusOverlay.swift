import AppKit
import Combine
import LuttyCore
import SwiftUI

/// Interactive viewer focus-picker overlay mounted inside `WorkspaceStage.previewCanvas` when on `.picture`,
/// `Pick Focus` (`F`) is active, and no compare/reference/crop/retouch/brush session is active.
///
/// Maps SwiftUI viewport pointer coordinates through `FrameTransformStack.viewportToNormalizedSource(_:topLeftOrigin: true)`
/// with Retina drawable scaling (matching `SmartMaskOverlay.swift`), samples `DepthMap`, renders a circular focus
/// reticle + depth readout, and drives the live cyan `focusBand` `DepthOverlay` in the Metal viewer.
/// Disambiguates single-click focus picking from double-click-to-config so click #1 of a double-click
/// never commits an unwanted focus pick or undo step (`A-M2`).
@MainActor
private final class DepthFocusClickCoordinator: ObservableObject {
    private static let doubleClickDistanceTolerance: CGFloat = 6

    @Published var redrawTick: UInt64 = 0
    private var pendingTask: Task<Void, Never>?
    private var pendingLocation: CGPoint?
    private var pendingAction: (() -> Void)?

    func handleClick(
        at location: CGPoint,
        clickCount: Int,
        onSingleClick: (() -> Void)?,
        onDoubleClick: () -> Void
    ) {
        let isNearPending = pendingLocation.map {
            hypot(location.x - $0.x, location.y - $0.y) < Self.doubleClickDistanceTolerance
        } ?? false

        if clickCount >= 2 || (pendingTask != nil && isNearPending) {
            cancel()
            onDoubleClick()
            return
        }

        // A fast second click elsewhere commits the first click immediately rather than dropping it.
        flushPending()

        let delaySeconds = min(0.22, NSEvent.doubleClickInterval * 0.5)
        let delayNanoseconds = UInt64(max(0.05, delaySeconds) * 1_000_000_000)
        pendingLocation = location
        pendingAction = onSingleClick
        pendingTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled, let self else { return }
            let action = self.pendingAction
            self.pendingTask = nil
            self.pendingLocation = nil
            self.pendingAction = nil
            action?()
        }
    }

    func flushPending() {
        pendingTask?.cancel()
        pendingTask = nil
        pendingLocation = nil
        let action = pendingAction
        pendingAction = nil
        action?()
    }

    func cancel() {
        pendingTask?.cancel()
        pendingTask = nil
        pendingLocation = nil
        pendingAction = nil
    }
}

struct DepthFocusOverlay: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session: DepthSession
    @ObservedObject private var stabilisationSession: StabilisationSession
    @Environment(\.displayScale) private var displayScale
    @StateObject private var clickCoordinator = DepthFocusClickCoordinator()

    private static let reticleRadius: CGFloat = 18

    init(workspace: Workspace) {
        self.workspace = workspace
        _session = ObservedObject(wrappedValue: workspace.depthSession)
        _stabilisationSession = ObservedObject(wrappedValue: workspace.stabilisationSession)
    }

    var body: some View {
        let _ = stabilisationSession.solutionRevision
        let _ = clickCoordinator.redrawTick
        let isPickingFocus = workspace.depthFocusOverlayActive
        let isPickingMask = workspace.depthMaskPickOverlayActive
        let isPickingCinematic = workspace.cinematicFocusOverlayActive
        if isPickingFocus || isPickingMask || isPickingCinematic {
            GeometryReader { proxy in
                let mapping = workspace.smartMaskTransformStack(in: proxy.size, displayScale: displayScale)
                let blur = workspace.grade.picture.effectiveDepth.blur
                ZStack(alignment: .top) {
                    Canvas { canvas, _ in
                        guard let mapping else { return }
                        if isPickingFocus,
                           blur.focusMode == .point,
                           let saved = blur.focusPoint,
                           let center = Self.sourcePointToViewport(saved, mapping: mapping) {
                            drawReticle(at: center, locked: true, in: &canvas)
                        }
                        if let pinned = session.pinnedReticlePoint,
                           (!isPickingFocus || pinned != blur.focusPoint),
                           let center = Self.sourcePointToViewport(pinned, mapping: mapping) {
                            drawReticle(at: center, locked: true, in: &canvas)
                        }
                        if let hovered = session.hoverNormalizedPoint,
                           let center = Self.sourcePointToViewport(hovered, mapping: mapping) {
                            drawReticle(at: center, locked: false, in: &canvas)
                        }
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let mapping,
                                  let normalized = Self.viewportToSourcePoint(location, mapping: mapping) else {
                                workspace.clearDepthFocusHover()
                                return
                            }
                            workspace.updateDepthFocusHover(normalizedPoint: normalized)
                        case .ended:
                            workspace.clearDepthFocusHover()
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local)
                            .onEnded { value in
                                let isClick = hypot(value.translation.width, value.translation.height) < 6
                                let clickCount = NSApp.currentEvent?.clickCount ?? 1
                                let normalized = mapping.flatMap { Self.viewportToSourcePoint(value.location, mapping: $0) }
                                if !isClick {
                                    clickCoordinator.cancel()
                                    guard let normalized else { return }
                                    if isPickingCinematic {
                                        workspace.pickCinematicFocusSubject(at: normalized)
                                    } else if isPickingMask {
                                        workspace.pickDepthMaskRange(at: normalized)
                                    } else {
                                        workspace.pickFocusPoint(at: normalized)
                                    }
                                    return
                                }
                                clickCoordinator.handleClick(
                                    at: value.location,
                                    clickCount: clickCount,
                                    onSingleClick: normalized.map { point in
                                        {
                                            if isPickingCinematic {
                                                guard workspace.cinematicFocusOverlayActive else { return }
                                                workspace.pickCinematicFocusSubject(at: point)
                                            } else if isPickingMask {
                                                guard workspace.depthMaskPickOverlayActive else { return }
                                                workspace.pickDepthMaskRange(at: point)
                                            } else {
                                                guard workspace.depthFocusOverlayActive else { return }
                                                workspace.pickFocusPoint(at: point)
                                            }
                                        }
                                    },
                                    onDoubleClick: {
                                        workspace.openInspectorSection(isPickingMask ? "styles.mask" : "picture.depth")
                                    }
                                )
                            }
                    )
                    .help(isPickingCinematic
                          ? "Click a subject to focus from the playhead forward. Double-click to open Depth settings. Press Esc to finish."
                          : isPickingMask
                              ? "Click anywhere on the image to centre this depth mask range on that depth. Double-click to open Mask settings. Press Esc to finish."
                              : "Click anywhere on the image to lock Lens Blur focus to that depth. Double-click to open Depth settings. Press Esc to finish.")
                    .accessibilityLabel(isPickingCinematic
                                        ? "Cinematic focus picker overlay"
                                        : (isPickingMask ? "Depth mask picker overlay" : "Depth focus picker overlay"))
                    .accessibilityValue(accessibilitySummary(isPickingMask: isPickingMask, isPickingCinematic: isPickingCinematic))

                    modeBarPill(isPickingMask: isPickingMask, isPickingCinematic: isPickingCinematic)
                        .padding(.top, 10)
                }
            }
            .onReceive(workspace.viewerRedraw) { _ in
                clickCoordinator.redrawTick &+= 1
            }
            .onDisappear {
                clickCoordinator.cancel()
                workspace.clearDepthFocusHover()
            }
        }
    }

    private func modeBarPill(isPickingMask: Bool, isPickingCinematic: Bool) -> some View {
        let text: String = if isPickingCinematic {
            "Cinematic Focus: click a subject to focus from the playhead"
        } else if let depth = session.hoverSampledDepth {
            isPickingMask
                ? "Picking Depth Mask · \(Int((depth * 100).rounded()))% — click to centre mask"
                : "Picking Focus · \(Int((depth * 100).rounded()))% — click the subject"
        } else if workspace.grade.depthMap == nil {
            isPickingMask
                ? "Picking Depth Mask — estimating depth…"
                : "Picking Focus — estimating depth…"
        } else {
            isPickingMask
                ? "Picking Depth Mask — click to centre mask"
                : "Picking Focus — click the subject"
        }
        return HStack(spacing: 8) {
            Image(systemName: isPickingCinematic ? "viewfinder.circle" : "scope")
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.accent)
                .accessibilityHidden(true)
            Text(text)
                .font(LuttyTheme.secondaryFont.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
            Text("—")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(.white.opacity(0.6))
                .accessibilityHidden(true)
            Button("Done") {
                if isPickingCinematic {
                    workspace.endChoosingCinematicFocus()
                } else if isPickingMask {
                    workspace.endPickingDepthMask()
                } else {
                    workspace.endPickingDepthFocus()
                }
            }
            .font(LuttyTheme.secondaryFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.accent)
            .padding(.horizontal, 8)
            .frame(minWidth: 24, minHeight: 24)
            .background(.white.opacity(0.14), in: Capsule())
            .buttonStyle(.plain)
            Text("(Esc)")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(.white.opacity(0.65))
                .accessibilityHidden(true)
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
        .background(.black.opacity(0.75), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1))
    }

    private func accessibilitySummary(isPickingMask: Bool, isPickingCinematic: Bool) -> String {
        if isPickingCinematic {
            return "Click a subject to focus from the playhead"
        }
        if let depth = session.hoverSampledDepth {
            return "Hovering depth \(Int((depth * 100).rounded())) percent"
        }
        return isPickingMask ? "Click to pick depth mask range" : "Click to pick focus plane"
    }

    // MARK: - Coordinate Mapping (FrameTransformStack)

    /// Converts a SwiftUI top-left viewport point into normalized `[0, 1]^2` top-left oriented source coordinates
    /// matching `DepthMap.sampleDepth(atNormalizedSourcePoint:)` and `SmartMaskOverlay`.
    private static func viewportToSourcePoint(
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

    /// Converts a normalized `[0, 1]^2` top-left source point back to SwiftUI top-left viewport coordinates.
    private static func sourcePointToViewport(
        _ point: CGPoint,
        mapping: Workspace.SmartMaskViewportMapping
    ) -> CGPoint? {
        let bottomLeftSource = CGPoint(x: point.x, y: 1.0 - point.y)
        guard let drawablePoint = mapping.stack.normalizedSourceToViewport(bottomLeftSource, topLeftOrigin: true) else {
            return nil
        }
        return CGPoint(x: drawablePoint.x / mapping.scaleX, y: drawablePoint.y / mapping.scaleY)
    }

    // MARK: - Reticle Drawing

    private func drawReticle(at center: CGPoint, locked: Bool, in canvas: inout GraphicsContext) {
        let r = locked ? Self.reticleRadius : Self.reticleRadius * 1.15
        let ringRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        let ring = Path(ellipseIn: ringRect)
        let strokeColor: Color = locked ? .white : .cyan

        canvas.stroke(ring, with: .color(.black.opacity(0.75)), lineWidth: 3.5)
        canvas.stroke(
            ring,
            with: .color(strokeColor),
            style: locked ? StrokeStyle(lineWidth: 1.75) : StrokeStyle(lineWidth: 1.5, dash: [4, 3])
        )

        let dotRect = CGRect(x: center.x - 2.5, y: center.y - 2.5, width: 5, height: 5)
        canvas.fill(Path(ellipseIn: dotRect), with: .color(strokeColor))
        canvas.stroke(Path(ellipseIn: dotRect), with: .color(.black.opacity(0.8)), lineWidth: 1)

        var ticks = Path()
        let inner = r - 4
        let outer = r + 5
        ticks.move(to: CGPoint(x: center.x - outer, y: center.y))
        ticks.addLine(to: CGPoint(x: center.x - inner, y: center.y))
        ticks.move(to: CGPoint(x: center.x + inner, y: center.y))
        ticks.addLine(to: CGPoint(x: center.x + outer, y: center.y))
        ticks.move(to: CGPoint(x: center.x, y: center.y - outer))
        ticks.addLine(to: CGPoint(x: center.x, y: center.y - inner))
        ticks.move(to: CGPoint(x: center.x, y: center.y + inner))
        ticks.addLine(to: CGPoint(x: center.x, y: center.y + outer))
        canvas.stroke(ticks, with: .color(.black.opacity(0.75)), lineWidth: 3)
        canvas.stroke(ticks, with: .color(strokeColor), lineWidth: 1.5)
    }
}

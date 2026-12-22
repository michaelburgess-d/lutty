import AppKit
import LuttyCore
import SwiftUI

enum CropGuideOverlay: String, CaseIterable, Identifiable {
    case thirds = "Rule of Thirds"
    case golden = "Golden Ratio"
    case grid = "Grid (4×4)"
    case diagonal = "Diagonals"
    case crosshair = "Crosshairs"
    case safeArea = "Safe Area"
    case off = "Off"

    var id: Self { self }

    /// Approved display title (UX-065): renames `Safe Area` to `Broadcast Margins` while keeping stored raw values intact.
    var displayTitle: String {
        switch self {
        case .thirds: "Rule of Thirds"
        case .golden: "Golden Ratio"
        case .grid: "Grid"
        case .diagonal: "Diagonals"
        case .crosshair: "Crosshair"
        case .safeArea: "Broadcast Margins"
        case .off: "Off"
        }
    }

    var settingSlug: String {
        switch self {
        case .thirds: "thirds"
        case .golden: "golden"
        case .grid: "grid"
        case .diagonal: "diagonal"
        case .crosshair: "crosshair"
        case .safeArea: "safeArea"
        case .off: "off"
        }
    }

    init?(settingSlug: String) {
        switch SettingsMigration.cropGuideSlug(from: settingSlug) {
        case "thirds": self = .thirds
        case "golden": self = .golden
        case "grid": self = .grid
        case "diagonal": self = .diagonal
        case "crosshair": self = .crosshair
        case "safeArea": self = .safeArea
        case "off": self = .off
        default: return nil
        }
    }
}

@Observable @MainActor
final class CropDraft {
    /// A pending tab switch, file switch, or conflicting tool entry awaiting the user's O-4 decision.
    struct PendingDraftTransition {
        let proceed: @MainActor () -> Void
    }

    var rect = CropGeometry.full
    var geometry = PictureGeometry()
    var customRatio: Double?
    /// Saved crops in the draft geometry's coordinates. Turns and flips carry them; Apply commits them with it.
    var variants: [String: CGRect] = [:]
    /// Outlined while an edit is being stopped by the edge of the picture.
    private(set) var flashEdgeRect: CGRect?
    /// Whether an edit feedback pulse is active (limit outline timing).
    private(set) var showsSize = false
    /// Pending O-4 dirty-draft confirmation transition (`Apply / Discard / Keep Editing`).
    var pendingDraftTransition: PendingDraftTransition?
    var isPromptingDraftDecision: Bool { pendingDraftTransition != nil }
    /// Pinned one-line Auto Frame explanation shown beneath the Auto Frame button until settled (UX-068).
    var autoFrameReason: String?
    var autoFrameHasPendingSuggestion = false
    /// Inline notice shown beneath Saved Crops when saving a variant during an unapplied crop draft (UX-063).
    var savedVariantStagedNotice: String?
    /// Asset URL for which the first-drag Straighten explanation is shown (UX-064).
    var straightenHintAsset: URL?
    var pinchStart: CGRect?
    /// The last pointer offset that counted toward the active drag, to tell pushing from holding still.
    @ObservationIgnored var lastDragDelta: CGSize?
    @ObservationIgnored private var feedbackTask: Task<Void, Never>?

    /// Shows the size readout, and the limit outline when the picture edge stopped the edit.
    /// Feedback stays up while a gesture is `holding`, then fades shortly after the last edit.
    func noteEdit(blocked: Bool, holding: Bool) {
        feedbackTask?.cancel()
        feedbackTask = nil
        if !showsSize { showsSize = true }
        let flash = blocked ? rect : nil
        if flashEdgeRect != flash { flashEdgeRect = flash }
        guard !holding else { return }
        feedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(blocked ? 450 : 900))
            guard !Task.isCancelled, let self else { return }
            self.flashEdgeRect = nil
            self.showsSize = false
        }
    }

    /// Drops gesture state and feedback that would otherwise leak into the next crop session.
    func endInteraction() {
        feedbackTask?.cancel()
        feedbackTask = nil
        pinchStart = nil
        lastDragDelta = nil
        if flashEdgeRect != nil { flashEdgeRect = nil }
        if showsSize { showsSize = false }
    }
}

struct CropOverlay: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var stabilisationSession: StabilisationSession
    @Environment(\.displayScale) private var displayScale

    init(workspace: Workspace) {
        self.workspace = workspace
        _stabilisationSession = ObservedObject(wrappedValue: workspace.stabilisationSession)
    }

    var body: some View {
        GeometryReader { geometry in
            let framing = workspace.activeFraming
            let frame = workspace.cropCanvasFrame(in: geometry.size, displayScale: displayScale)
            if frame.width > 0, frame.height > 0 {
                let crop = workspace.cropRegion.rect
                let screen = Self.screenRect(for: crop, in: frame)
                // Read here so the canvas redraws: its renderer runs outside observation tracking.
                let flash = workspace.cropRegion.flashEdgeRect
                let _ = stabilisationSession.solutionRevision
                let pixels = pixelSize(of: crop, framing: framing)
                ZStack(alignment: .topLeading) {
                    CropOverlayCanvas(
                        frame: frame,
                        screen: screen,
                        framing: framing,
                        cropGuide: workspace.cropGuide,
                        showAlignmentGrid: workspace.geometryDragging,
                        stabilisationSafeArea: activeStabilisationSafeArea,
                        flash: flash
                    )
                    if let safeZones = SafeZoneLayout.regions(
                        for: workspace.layout.safeZoneGuide,
                        in: screen,
                        exportPreset: workspace.activeExportPresetID,
                        showGridCrop: workspace.layout.showReelGridCrop,
                        topLeftOrigin: true
                    ) {
                        SafeZoneOverlayView(geometry: safeZones)
                    }
                    CropDragArea(
                        workspace: workspace,
                        crop: crop,
                        frame: frame,
                        screen: screen,
                        framing: framing,
                        pixels: pixels
                    )
                    CropHandleOverlay(
                        workspace: workspace,
                        frame: frame,
                        screen: screen,
                        bounds: geometry.size,
                        framing: framing,
                        pixels: pixels
                    )
                    if workspace.autoFraming {
                        badge {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Looking for a frame…")
                            }
                        }
                        .position(x: frame.midX, y: frame.minY + 22)
                    }
                }
                .coordinateSpace(name: "cropEditor")
            }
        }
        .confirmationDialog("Apply crop?", isPresented: draftDecisionBinding, titleVisibility: .visible) {
            Button("Apply") { workspace.resolveCropDraftDecision(.apply) }
            Button("Discard", role: .destructive) { workspace.resolveCropDraftDecision(.discard) }
            Button("Keep Editing", role: .cancel) { workspace.resolveCropDraftDecision(.keepEditing) }
        } message: {
            Text("Your crop changes have not been applied. Apply them, discard them, or keep editing.")
        }
    }

    /// The pointer target around each handle. A constant, so the handles' path builders can read it off the main actor.
    nonisolated static let handleSize: CGFloat = 32

    private var activeStabilisationSafeArea: CGRect? {
        guard workspace.cropEditing, workspace.isVideo,
              workspace.grade.stabilisation.enabled,
              let rect = workspace.activeStabilisationSolution?.safeAreaNormalizedRect,
              rect.width > 0, rect.height > 0 else {
            return nil
        }
        return rect
    }

    private var draftDecisionBinding: Binding<Bool> {
        Binding(
            get: { workspace.cropRegion.isPromptingDraftDecision },
            set: { presented in
                if !presented, workspace.cropRegion.isPromptingDraftDecision {
                    workspace.resolveCropDraftDecision(.keepEditing)
                }
            }
        )
    }

    nonisolated fileprivate static func screenRect(for normalized: CGRect, in frame: CGRect) -> CGRect {
        CGRect(x: frame.minX + normalized.minX * frame.width,
               y: frame.minY + (1 - normalized.maxY) * frame.height,
               width: normalized.width * frame.width,
               height: normalized.height * frame.height)
    }

    private func badge(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .font(.caption.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.68), in: Capsule())
            .fixedSize()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func pixelSize(of crop: CGRect, framing: PictureFraming) -> (width: Int, height: Int) {
        // Rounded edge by edge, as the render rounds it, so the readout is the size that is delivered.
        let size = framing.pixels(crop).size
        return (max(1, Int(size.width)), max(1, Int(size.height)))
    }

    nonisolated fileprivate static func minimumSize(in frame: CGRect) -> CGSize {
        CGSize(width: 24 / frame.width, height: 24 / frame.height)
    }

    /// Whether a rectangle sits against the edge of the canvas, where an edit has nowhere further to go.
    nonisolated fileprivate static func touchesCanvasEdge(_ rect: CGRect) -> Bool {
        rect.minX <= 1e-9 || rect.minY <= 1e-9 || rect.maxX >= 1 - 1e-9 || rect.maxY >= 1 - 1e-9
    }

    /// One discrete move or resize of 1% of the canvas, for assistive actions.
    fileprivate static func step(
        _ edges: CropGeometry.Edges,
        x: Double,
        y: Double,
        in frame: CGRect,
        framing: PictureFraming,
        workspace: Workspace
    ) {
        guard workspace.cropDragStart == nil, workspace.cropRegion.pinchStart == nil else { return }
        let start = workspace.cropRegion.rect
        let proposed = CropGeometry.adjust(start, edges: edges, delta: CGSize(width: x * 0.01, height: y * 0.01),
                                           minimum: minimumSize(in: frame), lockAspect: workspace.cropAspectLocked)
        let result = framing.constrain(from: start, to: proposed)
        if result != start {
            workspace.cropRegion.rect = result
            workspace.updateStabilisationCropPreview()
        }
        workspace.cropRegion.noteEdit(blocked: result == start, holding: false)
        if result == start {
            AccessibilityNotification.Announcement("The crop cannot go further.").post()
        }
    }

    fileprivate static func drag(
        _ edges: CropGeometry.Edges,
        in frame: CGRect,
        framing: PictureFraming,
        workspace: Workspace
    ) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("cropEditor"))
            .onChanged { value in
                let draft = workspace.cropRegion
                let start = workspace.cropDragStart ?? draft.rect
                workspace.cropDragStart = start
                let delta = CGSize(width: value.translation.width / frame.width,
                                   height: -value.translation.height / frame.height)
                let proposed = CropGeometry.adjust(start, edges: edges, delta: delta,
                                                   minimum: minimumSize(in: frame),
                                                   lockAspect: workspace.cropAspectLocked)
                let result = framing.constrain(from: start, to: proposed)
                // Only the axes this handle can move count as pushing against a limit.
                let horizontal = edges.isEmpty || edges.contains(.left) || edges.contains(.right)
                let vertical = edges.isEmpty || edges.contains(.top) || edges.contains(.bottom)
                let relevant = CGSize(width: horizontal ? delta.width : 0, height: vertical ? delta.height : 0)
                let pushed = relevant != .zero && relevant != (draft.lastDragDelta ?? .zero)
                let blocked = pushed && result == draft.rect && (result != proposed || touchesCanvasEdge(result))
                draft.lastDragDelta = relevant
                if result != draft.rect {
                    draft.rect = result
                    workspace.updateStabilisationCropPreview()
                }
                // A plain click should not flash the readout; wait until the pointer has moved.
                if relevant != .zero || draft.showsSize { draft.noteEdit(blocked: blocked, holding: true) }
            }
            .onEnded { _ in
                workspace.cropDragStart = nil
                workspace.cropRegion.lastDragDelta = nil
                if workspace.cropRegion.showsSize { workspace.cropRegion.noteEdit(blocked: false, holding: false) }
            }
    }
}

private struct CropOverlayCanvas: View {
    let frame: CGRect
    let screen: CGRect
    let framing: PictureFraming
    let cropGuide: CropGuideOverlay
    let showAlignmentGrid: Bool
    let stabilisationSafeArea: CGRect?
    let flash: CGRect?

    var body: some View {
        Canvas { context, _ in
            var shade = Path(frame)
            shade.addRect(screen)
            context.fill(shade, with: .color(.black.opacity(0.60)), style: FillStyle(eoFill: true))
            if !framing.isRectilinear {
                let quadPoints = framing.normalizedQuad.map { pt in
                    CGPoint(x: frame.minX + pt.x * frame.width, y: frame.minY + (1 - pt.y) * frame.height)
                }
                if quadPoints.count == 4 {
                    var quadPath = Path()
                    quadPath.addLines(quadPoints)
                    quadPath.closeSubpath()
                    context.stroke(quadPath, with: .color(.white.opacity(0.32)),
                                   style: StrokeStyle(lineWidth: 0.8, dash: [4, 4]))
                }
            }
            if let safeArea = stabilisationSafeArea {
                drawStabilisationSafeArea(safeArea, context: &context)
            }
            context.stroke(Path(screen), with: .color(.white), lineWidth: 1)
            drawGuides(in: screen, guide: cropGuide, context: &context)
            if showAlignmentGrid {
                drawAlignmentGrid(in: screen, context: &context)
            }
            if let flash {
                let flashScreen = CropOverlay.screenRect(for: flash, in: frame)
                context.stroke(Path(flashScreen), with: .color(.accentColor.opacity(0.9)), lineWidth: 2.5)
            }
        }
        .allowsHitTesting(false)
    }

    private func drawStabilisationSafeArea(_ safeArea: CGRect, context: inout GraphicsContext) {
        let safeScreen = CropOverlay.screenRect(for: safeArea, in: frame)
        context.stroke(Path(safeScreen), with: .color(LuttyTheme.guide.opacity(0.65)),
                       style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        if safeScreen.width >= 160, safeScreen.height >= 44 {
            let label = context.resolve(
                Text("Stabilised area — framing outside it may show edges")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(.white)
            )
            let measured = label.measure(in: CGSize(width: max(80, safeScreen.width - 16), height: 24))
            let pillW = min(safeScreen.width - 8, measured.width + 12)
            let pillH = measured.height + 6
            let pillRect = CGRect(
                x: safeScreen.midX - pillW / 2,
                y: safeScreen.minY + 6,
                width: pillW,
                height: pillH
            )
            let pill = Path(roundedRect: pillRect, cornerRadius: LuttyTheme.badgeCornerRadius)
            context.fill(pill, with: .color(.black.opacity(0.68)))
            context.stroke(pill, with: .color(LuttyTheme.guide.opacity(0.65)), lineWidth: 0.75)
            context.draw(label, at: CGPoint(x: pillRect.midX, y: pillRect.midY), anchor: .center)
        }
    }

    private func drawGuides(in screen: CGRect, guide: CropGuideOverlay, context: inout GraphicsContext) {
        var path = Path()
        switch guide {
        case .off:
            return
        case .thirds:
            for fraction in [1.0 / 3, 2.0 / 3] {
                let x = screen.minX + screen.width * fraction
                let y = screen.minY + screen.height * fraction
                path.move(to: CGPoint(x: x, y: screen.minY))
                path.addLine(to: CGPoint(x: x, y: screen.maxY))
                path.move(to: CGPoint(x: screen.minX, y: y))
                path.addLine(to: CGPoint(x: screen.maxX, y: y))
            }
        case .golden:
            for fraction in [0.382, 0.618] {
                let x = screen.minX + screen.width * fraction
                let y = screen.minY + screen.height * fraction
                path.move(to: CGPoint(x: x, y: screen.minY))
                path.addLine(to: CGPoint(x: x, y: screen.maxY))
                path.move(to: CGPoint(x: screen.minX, y: y))
                path.addLine(to: CGPoint(x: screen.maxX, y: y))
            }
        case .grid:
            for step in 1...3 {
                let fraction = Double(step) / 4
                let x = screen.minX + screen.width * fraction
                let y = screen.minY + screen.height * fraction
                path.move(to: CGPoint(x: x, y: screen.minY))
                path.addLine(to: CGPoint(x: x, y: screen.maxY))
                path.move(to: CGPoint(x: screen.minX, y: y))
                path.addLine(to: CGPoint(x: screen.maxX, y: y))
            }
        case .diagonal:
            path.move(to: CGPoint(x: screen.minX, y: screen.minY))
            path.addLine(to: CGPoint(x: screen.maxX, y: screen.maxY))
            path.move(to: CGPoint(x: screen.maxX, y: screen.minY))
            path.addLine(to: CGPoint(x: screen.minX, y: screen.maxY))
        case .crosshair:
            path.move(to: CGPoint(x: screen.midX, y: screen.minY))
            path.addLine(to: CGPoint(x: screen.midX, y: screen.maxY))
            path.move(to: CGPoint(x: screen.minX, y: screen.midY))
            path.addLine(to: CGPoint(x: screen.maxX, y: screen.midY))
        case .safeArea:
            for inset in [0.05, 0.10] {
                path.addRect(screen.insetBy(dx: screen.width * inset, dy: screen.height * inset))
            }
        }
        context.stroke(path, with: .color(.white.opacity(0.42)), lineWidth: 0.6)
    }

    private func drawAlignmentGrid(in screen: CGRect, context: inout GraphicsContext) {
        var grid = Path()
        for step in 1...7 {
            let fraction = Double(step) / 8
            let x = screen.minX + screen.width * fraction
            let y = screen.minY + screen.height * fraction
            grid.move(to: CGPoint(x: x, y: screen.minY))
            grid.addLine(to: CGPoint(x: x, y: screen.maxY))
            grid.move(to: CGPoint(x: screen.minX, y: y))
            grid.addLine(to: CGPoint(x: screen.maxX, y: y))
        }
        context.stroke(grid, with: .color(.white.opacity(0.28)), lineWidth: 0.5)
    }
}

private struct CropDragArea: View {
    let workspace: Workspace
    let crop: CGRect
    let frame: CGRect
    let screen: CGRect
    let framing: PictureFraming
    let pixels: (width: Int, height: Int)

    var body: some View {
        Rectangle()
            .fill(.clear)
            .contentShape(Rectangle())
            .frame(width: screen.width, height: screen.height)
            .position(x: screen.midX, y: screen.midY)
            .gesture(CropOverlay.drag([], in: frame, framing: framing, workspace: workspace))
            .simultaneousGesture(pinch(in: frame, framing: framing))
            .onTapGesture(count: 2) {
                let cropConfigVisible = workspace.page == .picture
                    && workspace.layout.isShown(.inspector)
                    && !workspace.previewFullscreen
                    && LuttySettings.shared.isSectionExpanded("picture.crop", default: LuttySectionRegistry.defaultExpanded)
                if cropConfigVisible {
                    workspace.finishCrop()
                } else {
                    workspace.openInspectorSection("picture.crop")
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Crop area")
            .accessibilityValue(describe(crop, pixels: pixels))
            .accessibilityHint("Use the actions to move, apply or cancel the crop.")
            .accessibilityAction(named: "Move Left") { CropOverlay.step([], x: -1, y: 0, in: frame, framing: framing, workspace: workspace) }
            .accessibilityAction(named: "Move Right") { CropOverlay.step([], x: 1, y: 0, in: frame, framing: framing, workspace: workspace) }
            .accessibilityAction(named: "Move Up") { CropOverlay.step([], x: 0, y: 1, in: frame, framing: framing, workspace: workspace) }
            .accessibilityAction(named: "Move Down") { CropOverlay.step([], x: 0, y: -1, in: frame, framing: framing, workspace: workspace) }
            .accessibilityAction(named: "Apply Crop") { workspace.finishCrop() }
            .accessibilityAction(named: "Cancel Crop") { workspace.cancelCrop() }
    }

    private func describe(_ crop: CGRect, pixels: (width: Int, height: Int)) -> String {
        let left = Int((crop.minX * 100).rounded()), top = Int(((1 - crop.maxY) * 100).rounded())
        return "\(pixels.width) by \(pixels.height) pixels, \(left) percent from the left, \(top) percent from the top"
    }

    private func pinch(in frame: CGRect, framing: PictureFraming) -> some Gesture {
        MagnificationGesture()
            .onChanged { scale in
                // Command-pinch is reserved for viewer zoom (UX-060); plain pinch resizes the crop box.
                guard !NSEvent.modifierFlags.contains(.command) else { return }
                let draft = workspace.cropRegion
                let start = draft.pinchStart ?? draft.rect
                draft.pinchStart = start
                guard scale.isFinite, scale > 0.05 else { return }
                // One factor for both sides, so hitting the canvas edge or the minimum never bends the aspect.
                let minimum = CropOverlay.minimumSize(in: frame)
                let smallest = min(1, max(minimum.width / start.width, minimum.height / start.height))
                let largest = max(1, min(1 / start.width, 1 / start.height))
                let factor = min(max(1 / scale, smallest), largest)
                let width = start.width * factor
                let height = start.height * factor
                let proposed = CGRect(x: min(max(0, start.midX - width / 2), 1 - width),
                                      y: min(max(0, start.midY - height / 2), 1 - height),
                                      width: width, height: height)
                let result = framing.constrain(from: start, to: proposed)
                let blocked = result == draft.rect && (factor != 1 / scale || result != proposed)
                if result != draft.rect {
                    draft.rect = result
                    workspace.updateStabilisationCropPreview()
                }
                draft.noteEdit(blocked: blocked, holding: true)
            }
            .onEnded { _ in
                workspace.cropRegion.pinchStart = nil
                workspace.cropRegion.noteEdit(blocked: false, holding: false)
            }
    }
}

private struct CropHandleOverlay: View {
    let workspace: Workspace
    let frame: CGRect
    let screen: CGRect
    let bounds: CGSize
    let framing: PictureFraming
    let pixels: (width: Int, height: Int)

    var body: some View {
        let sizeValue = "\(pixels.width) by \(pixels.height) pixels"
        ZStack(alignment: .topLeading) {
            ForEach(Handle.allCases, id: \.self) { handle in
                // The marker stays on the crop's corner or edge; only its pointer target moves inward.
                handle.marker
                    .frame(width: CropOverlay.handleSize, height: CropOverlay.handleSize)
                    .position(x: screen.minX + screen.width * handle.point.x,
                              y: screen.minY + screen.height * handle.point.y)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                Color.clear
                    .frame(width: CropOverlay.handleSize, height: CropOverlay.handleSize)
                    .contentShape(Rectangle())
                    .position(handlePosition(handle))
                    .gesture(CropOverlay.drag(handle.edges, in: frame, framing: framing, workspace: workspace))
                    .accessibilityElement()
                    .accessibilityLabel(handle.rawValue)
                    .accessibilityValue(sizeValue)
                    .accessibilityAdjustableAction { direction in
                        // Increment grows the crop outward from this handle; decrement pulls it in.
                        let sign: Double = direction == .increment ? 1 : -1
                        let edges = handle.edges
                        CropOverlay.step(
                            edges,
                            x: edges.contains(.left) ? -sign : edges.contains(.right) ? sign : 0,
                            y: edges.contains(.bottom) ? -sign : edges.contains(.top) ? sign : 0,
                            in: frame,
                            framing: framing,
                            workspace: workspace
                        )
                    }
            }
        }
    }

    /// The centre of a handle's pointer target, moved inward where the crop meets the edge of the view so the whole
    /// target stays on the canvas. Otherwise half of it lies under the inspector or the tray when the picture fills the view.
    private func handlePosition(_ handle: Handle) -> CGPoint {
        let inset = CropOverlay.handleSize / 2
        let x = screen.minX + screen.width * handle.point.x
        let y = screen.minY + screen.height * handle.point.y
        return CGPoint(x: min(max(x, inset), max(inset, bounds.width - inset)),
                       y: min(max(y, inset), max(inset, bounds.height - inset)))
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

        /// An L at each corner and a bar at each edge, drawn over a dark outline so it reads on bright footage.
        var marker: some View {
            let path = Path { path in
                let center = CGPoint(x: CropOverlay.handleSize / 2, y: CropOverlay.handleSize / 2)
                if point.x != 0.5 && point.y != 0.5 {
                    path.move(to: CGPoint(x: center.x + (point.x == 0 ? 13 : -13), y: center.y))
                    path.addLine(to: center)
                    path.addLine(to: CGPoint(x: center.x, y: center.y + (point.y == 0 ? 13 : -13)))
                } else if point.x == 0.5 {
                    path.move(to: CGPoint(x: center.x - 9, y: center.y))
                    path.addLine(to: CGPoint(x: center.x + 9, y: center.y))
                } else {
                    path.move(to: CGPoint(x: center.x, y: center.y - 9))
                    path.addLine(to: CGPoint(x: center.x, y: center.y + 9))
                }
            }
            return ZStack {
                path.stroke(.black.opacity(0.7), style: StrokeStyle(lineWidth: 5.5, lineCap: .round, lineJoin: .round))
                path.stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
        }
    }
}

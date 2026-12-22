import AppKit
import LuttyCore
import SwiftUI

/// Maps between Retouch coordinates and the viewer through `FrameTransformStack`, sharing exact
/// Stage 1 stabilisation, Stage 2 picture geometry, Stage 3 crop, and Stage 4 viewport zoom/pan parity.
/// Retouch spots/strokes are fractions of the oriented source from the lower left; view points are SwiftUI's,
/// from the top left of the preview canvas.
struct RetouchViewMapping {
    let stack: FrameTransformStack
    /// The pixel-snapped viewer fit projected into view points (lower-left origin).
    let projected: PictureFit.Projected
    let inverse: CGAffineTransform
    let sourceSize: CGSize

    @MainActor
    init?(workspace: Workspace, size: CGSize, displayScale: CGFloat) {
        let source = workspace.sourceSize
        guard source.width > 0, source.height > 0, size.width > 0, size.height > 0 else { return nil }
        let bounds = CGRect(origin: .zero, size: source)
        let grade = workspace.grade
        let framing = PictureFraming(source: bounds, geometry: grade.geometry)
        let crop = grade.cropBounds(in: bounds)
        guard crop.width > 0, crop.height > 0, framing.canvas.width > 0, framing.canvas.height > 0 else { return nil }
        let drawable = workspace.viewerMetrics.resolvedDrawableSize(for: size, displayScale: displayScale)
        guard drawable.width >= 1, drawable.height >= 1 else { return nil }
        let pixelPan = CGSize(width: workspace.pan.width * (drawable.width / size.width),
                              height: workspace.pan.height * (drawable.height / size.height))
        guard let pixelFit = PictureFit(extent: CGRect(origin: .zero, size: crop.size), in: drawable,
                                        zoom: workspace.zoom, pan: pixelPan, anchor: workspace.pictureAnchor),
              let projected = pixelFit.projected(to: size) else { return nil }
        let warp = workspace.currentStabilisationWarp(for: bounds, bypassForCropOrCompare: true)
        stack = FrameTransformStack(
            sourceExtent: bounds,
            stabilisation: warp,
            pictureTransform: framing,
            cropBounds: crop,
            viewportFit: pixelFit
        )
        self.projected = projected
        inverse = projected.transform.inverted()
        sourceSize = source
    }

    var longEdge: CGFloat { max(sourceSize.width, sourceSize.height) }
    var aspectRatio: Double { Double(sourceSize.width / max(1, sourceSize.height)) }
    var crop: CGRect { stack.cropBounds }

    /// The visible picture on screen, in view points.
    var pictureRect: CGRect { projected.flippedFrame }

    func viewPoint(sourcePixel point: CGPoint) -> CGPoint {
        let output = stack.sourceToOutput(point)
        let drawn = output.applying(projected.transform)
        return PictureFit.flipped(drawn, height: projected.viewSize.height)
    }

    func viewPoint(fraction: CGPoint) -> CGPoint {
        viewPoint(sourcePixel: CGPoint(x: fraction.x * sourceSize.width, y: fraction.y * sourceSize.height))
    }

    /// The source position under a view point, or nil off the picture. With `insideCrop`, only the delivered
    /// crop counts, which is all the viewer shows.
    func fraction(at view: CGPoint, insideCrop: Bool) -> CGPoint? {
        let local = PictureFit.flipped(view, height: projected.viewSize.height).applying(inverse)
        guard local.x.isFinite, local.y.isFinite else { return nil }
        if insideCrop, !CGRect(origin: .zero, size: crop.size).contains(local) { return nil }
        guard let sourcePx = stack.outputToSource(local) else { return nil }
        let u = (sourcePx.x - stack.sourceExtent.minX) / stack.sourceExtent.width
        let v = (sourcePx.y - stack.sourceExtent.minY) / stack.sourceExtent.height
        guard u.isFinite, v.isFinite else { return nil }
        return CGPoint(x: min(1, max(0, u)), y: min(1, max(0, v)))
    }

    /// A source circle drawn through active stabilisation and picture geometry, so a turned, straightened,
    /// corrected, or stabilised picture shows the exact footprint that gets rendered.
    func outline(center: CGPoint, radius: Double) -> (path: Path, center: CGPoint, radius: CGFloat) {
        let middle = CGPoint(x: center.x * sourceSize.width, y: center.y * sourceSize.height)
        let reach = radius * longEdge
        let onScreen = viewPoint(sourcePixel: middle)
        var points: [CGPoint] = []
        var total: CGFloat = 0
        for step in 0..<40 {
            let angle = Double(step) / 40 * 2 * .pi
            let point = viewPoint(sourcePixel: CGPoint(x: middle.x + cos(angle) * reach, y: middle.y + sin(angle) * reach))
            guard point.x.isFinite, point.y.isFinite else { continue }
            points.append(point)
            total += hypot(point.x - onScreen.x, point.y - onScreen.y)
        }
        guard points.count > 2 else { return (Path(), onScreen, 0) }
        var path = Path()
        path.addLines(points)
        path.closeSubpath()
        return (path, onScreen, total / CGFloat(points.count))
    }
}

/// The Retouch layer over the viewer: Photoshop-style brush cursor, live donor overlay, synchronized moving
/// source crosshair, Patch lasso, Find Dust markers, legacy spot guides, and pointer input.
struct RetouchCanvas: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var session: RetouchSession
    @ObservedObject private var stabilisationSession: StabilisationSession
    @Environment(\.displayScale) private var displayScale

    init(workspace: Workspace) {
        self.workspace = workspace
        _session = ObservedObject(wrappedValue: workspace.retouchSession)
        _stabilisationSession = ObservedObject(wrappedValue: workspace.stabilisationSession)
    }

    var body: some View {
        GeometryReader { proxy in
            let _ = session.revision
            let _ = session.liveStrokeRevision
            let _ = stabilisationSession.solutionRevision
            let mapping = RetouchViewMapping(workspace: workspace, size: proxy.size, displayScale: displayScale)
            ZStack {
                if let mapping {
                    Canvas { context, _ in
                        let overLegacy = session.hover.map {
                            hitEditableSpot(at: $0, mapping: mapping) != nil || hitDonor(at: $0, mapping: mapping) != nil
                        } ?? false
                        RetouchOverlayCursor.draw(
                            in: &context,
                            mapping: mapping,
                            workspace: workspace,
                            session: session,
                            overLegacyTarget: overLegacy
                        )
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                RetouchInputView(
                    handlers: handlers(mapping: mapping),
                    spacePanHeld: session.spacePanHeld
                )
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Retouch")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Option-click or Right-click to pick a source, then drag to paint. Use TouchUp, Retouch to switch tools or manage edits.")
        .accessibilityAction(named: "Next Source") { workspace.cycleOrResetRetouchSource() }
        .accessibilityAction(named: "Delete Selected Edit") {
            if let opID = workspace.selectedRetouchOperation {
                workspace.deleteRetouchOperation(opID)
            } else if let spotID = workspace.selectedRetouchSpot {
                workspace.deleteRetouchSpot(spotID)
            }
        }
        .accessibilityAction(named: "Done") { workspace.endRetouch(resumeCrop: false) }
        .accessibilityIdentifier("lutty.stage.retouch")
    }

    private var accessibilityValue: String {
        let total = workspace.grade.retouch.count + workspace.grade.retouchOperations.count
        let summary = total == 1 ? "1 edit" : "\(total) edits"
        return "\(workspace.retouchBrush.tool.touchUpTitle), \(summary)"
    }

    // MARK: Hit Testing (UX-281 direct spot move & edge-resize)

    private enum SpotHitKind {
        case move(Workspace.EditableSpotDescriptor)
        case resize(Workspace.EditableSpotDescriptor)
    }

    /// Hit-tests all placed editable spots (both legacy `RetouchSpot` and single-point Spot Heal / Heal / Clone
    /// operations). Checks the trailing edge resize handle and perimeter first, then the centre/interior for move.
    private func hitEditableSpot(at point: CGPoint, mapping: RetouchViewMapping) -> SpotHitKind? {
        guard workspace.showRetouchSpots, mapping.pictureRect.contains(point) else { return nil }
        let spots = workspace.editableRetouchSpots()
        // Check resize handles first (hovered or selected spots first, then topmost).
        for descriptor in spots.reversed() {
            let outline = mapping.outline(center: descriptor.center, radius: descriptor.radius)
            let edgeHandle = RetouchOverlayCursor.spotEdgeHandlePoint(for: outline)
            let distToHandle = hypot(point.x - edgeHandle.x, point.y - edgeHandle.y)
            if distToHandle <= 9 {
                return .resize(descriptor)
            }
            if outline.radius >= 12 {
                let distToCenter = hypot(point.x - outline.center.x, point.y - outline.center.y)
                if abs(distToCenter - outline.radius) <= 4.5 {
                    return .resize(descriptor)
                }
            }
        }
        // Check spot centre / interior for move.
        for descriptor in spots.reversed() {
            let outline = mapping.outline(center: descriptor.center, radius: descriptor.radius)
            if outline.path.contains(point) || hypot(point.x - outline.center.x, point.y - outline.center.y) <= 8 {
                return .move(descriptor)
            }
        }
        return nil
    }

    /// The selected editable spot's donor circle under a view point, with the pointer's offset from its centre.
    private func hitDonor(at point: CGPoint, mapping: RetouchViewMapping) -> (target: EditableRetouchSpotTarget, grab: CGPoint)? {
        guard workspace.showRetouchSpots, mapping.pictureRect.contains(point) else { return nil }
        guard let selected = workspace.editableRetouchSpots().first(where: \.selected),
              let donor = selected.donor else { return nil }
        let outline = mapping.outline(center: donor, radius: selected.radius)
        guard outline.path.contains(point) || hypot(point.x - outline.center.x, point.y - outline.center.y) <= 8,
              let under = mapping.fraction(at: point, insideCrop: false) else { return nil }
        return (selected.target, CGPoint(x: under.x - donor.x, y: under.y - donor.y))
    }

    /// Checks whether a click hits a Find Dust candidate's dismiss badge or its accept ring.
    private func hitDustCandidate(at point: CGPoint, mapping: RetouchViewMapping) -> (id: UUID, dismiss: Bool)? {
        guard !session.dustCandidates.isEmpty, mapping.pictureRect.contains(point) else { return nil }
        for candidate in session.dustCandidates {
            let badge = RetouchOverlayCursor.dustDismissBadgeCenter(for: candidate, mapping: mapping)
            if hypot(point.x - badge.x, point.y - badge.y) <= 8 {
                return (candidate.id, true)
            }
        }
        for candidate in session.dustCandidates {
            let outline = mapping.outline(center: candidate.center, radius: max(candidate.radius, 0.006))
            let r = max(10, outline.radius)
            if hypot(point.x - outline.center.x, point.y - outline.center.y) <= r + 2 {
                return (candidate.id, false)
            }
        }
        return nil
    }

    // MARK: Live Draft Preview Helper

    private func buildLiveOperation(from state: RetouchPointerState) -> RetouchOperation? {
        if let stroke = state.activeStroke {
            return .stroke(stroke)
        }
        if let contour = state.activePatchContour,
           let offset = state.activePatchOffset,
           offset != .zero,
           let draft = try? RetouchPatch(
               contour: contour,
               sourceOffset: offset,
               mode: state.config.patchMode,
               feather: state.config.patchFeather,
               opacity: state.config.opacity,
               visible: true,
               start: state.config.start,
               end: state.config.end
           ) {
            return .patch(draft)
        }
        return nil
    }

    // MARK: Input Handlers

    private func handlers(mapping: RetouchViewMapping?) -> RetouchInputView.Handlers {
        RetouchInputView.Handlers(
            down: { point, modifiers, pressure in
                session.pressStart = point
                session.pressLast = point
                session.pressMoved = false
                guard let mapping else { return }

                // Space-drag temporarily pans the canvas even while zoomed in.
                if session.spacePanHeld {
                    session.press = .pan
                    return
                }

                // Option+Left-click on a placed spot drags its donor source (UX-281); elsewhere on manual-donor
                // tools picks the brush's donor source directly.
                if modifiers.contains(.option) {
                    if let spotHit = hitEditableSpot(at: point, mapping: mapping) {
                        let descriptor: Workspace.EditableSpotDescriptor = switch spotHit {
                        case .move(let d), .resize(let d): d
                        }
                        workspace.selectEditableSpot(descriptor.target)
                        if let under = mapping.fraction(at: point, insideCrop: false) {
                            let donor = descriptor.donor ?? descriptor.center
                            session.press = .donor(target: descriptor.target,
                                                   grab: CGPoint(x: under.x - donor.x, y: under.y - donor.y))
                            return
                        }
                    }
                    if workspace.retouchBrush.tool.requiresManualDonor {
                        guard let fraction = mapping.fraction(at: point, insideCrop: true) else { return }
                        session.syncBrush(workspace.retouchBrush)
                        let effect = RetouchPointerReducer.reduce(
                            state: &session.pointerState,
                            event: .mouseDown(point: fraction, button: .left, modifiers: modifiers, pressure: pressure)
                        )
                        handleReducerEffect(effect, destination: fraction, mapping: mapping)
                        return
                    }
                }

                // Click a Find Dust marker to accept or dismiss it.
                if let dustHit = hitDustCandidate(at: point, mapping: mapping) {
                    if dustHit.dismiss {
                        workspace.dismissDustCandidate(dustHit.id)
                    } else {
                        workspace.acceptDustCandidate(dustHit.id)
                    }
                    return
                }

                // Direct donor handle drag, edge-drag resize, and centre-drag move on placed spots (UX-281).
                if let hit = hitDonor(at: point, mapping: mapping) {
                    session.press = .donor(target: hit.target, grab: hit.grab)
                    return
                }
                if let spotHit = hitEditableSpot(at: point, mapping: mapping) {
                    switch spotHit {
                    case .resize(let descriptor):
                        workspace.selectEditableSpot(descriptor.target)
                        session.press = .resizeSpot(
                            target: descriptor.target,
                            center: descriptor.center,
                            startRadius: descriptor.radius
                        )
                    case .move(let descriptor):
                        workspace.selectEditableSpot(descriptor.target)
                        let under = mapping.fraction(at: point, insideCrop: false) ?? descriptor.center
                        let grab = CGPoint(x: under.x - descriptor.center.x, y: under.y - descriptor.center.y)
                        session.press = .moveSpot(
                            target: descriptor.target,
                            grab: grab,
                            startCenter: descriptor.center,
                            radius: descriptor.radius
                        )
                    }
                    return
                }

                // Continuous brush painting or Patch two-phase lasso/drag via RetouchPointerReducer.
                if workspace.grade.retouchOperations.count >= RetouchOperation.maximumCount {
                    workspace.reportRetouch("This item has reached its limit of \(RetouchOperation.maximumCount) retouch edits. Delete one to add another.")
                    return
                }
                guard let fraction = mapping.fraction(at: point, insideCrop: true) else { return }
                session.syncBrush(workspace.retouchBrush)
                session.press = .reducer
                let effect = RetouchPointerReducer.reduce(
                    state: &session.pointerState,
                    event: .mouseDown(point: fraction, button: .left, modifiers: modifiers, pressure: pressure)
                )
                handleReducerEffect(effect, destination: fraction, mapping: mapping)
            },
            rightDown: { point, modifiers, pressure in
                // Never let a context menu steal right-click during active painting or on manual-donor tools.
                if session.press != nil || session.pointerState.activeStroke != nil || session.pointerState.patchDragStart != nil {
                    return true
                }
                guard workspace.retouchBrush.tool.requiresManualDonor else { return false }
                guard let mapping, let fraction = mapping.fraction(at: point, insideCrop: true) else { return true }
                session.syncBrush(workspace.retouchBrush)
                let effect = RetouchPointerReducer.reduce(
                    state: &session.pointerState,
                    event: .mouseDown(point: fraction, button: .right, modifiers: modifiers, pressure: pressure)
                )
                handleReducerEffect(effect, destination: fraction, mapping: mapping)
                return true
            },
            dragged: { point, pressure in
                guard let press = session.press, let start = session.pressStart else { return }
                let last = session.pressLast ?? point
                session.pressLast = point
                if hypot(point.x - start.x, point.y - start.y) > 3 { session.pressMoved = true }
                session.hover = point

                switch press {
                case .pan:
                    workspace.retouchPan(by: CGSize(width: point.x - last.x, height: point.y - last.y))
                case .donor(let target, let grab):
                    guard session.pressMoved, let mapping, let under = mapping.fraction(at: point, insideCrop: false) else { return }
                    let donor = CGPoint(x: min(1, max(0, under.x - grab.x)), y: min(1, max(0, under.y - grab.y)))
                    session.donorDrag = .init(target: target, donor: donor)
                case .moveSpot(let target, let grab, _, let radius):
                    guard session.pressMoved, let mapping, let under = mapping.fraction(at: point, insideCrop: false) else { return }
                    let center = CGPoint(x: min(1, max(0, under.x - grab.x)), y: min(1, max(0, under.y - grab.y)))
                    session.spotDrag = .init(target: target, kind: .move, center: center, radius: radius)
                case .resizeSpot(let target, let center, _):
                    guard session.pressMoved, let mapping, let under = mapping.fraction(at: point, insideCrop: false) else { return }
                    let dxPx = (under.x - center.x) * mapping.sourceSize.width
                    let dyPx = (under.y - center.y) * mapping.sourceSize.height
                    let rawRadius = Double(hypot(dxPx, dyPx) / max(1, mapping.longEdge))
                    let range = workspace.editableSpotDescriptor(for: target)?.radiusRange ?? RetouchSpot.radiusRange
                    let clamped = min(range.upperBound, max(range.lowerBound, rawRadius))
                    session.spotDrag = .init(target: target, kind: .resize, center: center, radius: clamped)
                case .reducer:
                    guard let mapping, let fraction = mapping.fraction(at: point, insideCrop: false) else { return }
                    let effect = RetouchPointerReducer.reduce(
                        state: &session.pointerState,
                        event: .mouseDragged(point: fraction, pressure: pressure)
                    )
                    handleReducerEffect(effect, destination: fraction, mapping: mapping)
                }
            },
            up: { point, pressure in
                let press = session.press
                let moved = session.pressMoved
                let donorDrag = session.donorDrag
                let spotDrag = session.spotDrag
                session.press = nil
                session.pressStart = nil
                session.pressLast = nil
                session.pressMoved = false
                if session.donorDrag != nil { session.donorDrag = nil }
                if session.spotDrag != nil { session.spotDrag = nil }
                session.hover = point

                switch press {
                case .donor(let target, _):
                    if moved, let donorDrag, donorDrag.target == target {
                        workspace.commitSpotDonorMove(target, to: donorDrag.donor)
                    }
                case .moveSpot(let target, _, _, _):
                    if moved, let spotDrag, spotDrag.target == target {
                        workspace.commitSpotMove(target, to: spotDrag.center)
                    }
                case .resizeSpot(let target, _, _):
                    if moved, let spotDrag, spotDrag.target == target {
                        workspace.commitSpotResize(target, to: spotDrag.radius)
                    }
                case .reducer:
                    let fraction = mapping?.fraction(at: point, insideCrop: false)
                        ?? session.pointerState.hoverPoint
                        ?? CGPoint(x: 0.5, y: 0.5)
                    let effect = RetouchPointerReducer.reduce(
                        state: &session.pointerState,
                        event: .mouseUp(point: fraction, pressure: pressure)
                    )
                    if let mapping {
                        handleReducerEffect(effect, destination: fraction, mapping: mapping)
                    } else {
                        if case .committed(let op) = effect {
                            workspace.commitRetouchOperation(op)
                        } else {
                            session.clearActiveOperation()
                        }
                    }
                case .pan, nil:
                    break
                }
            },
            moved: { point in
                if session.hover != point { session.hover = point }
                guard let mapping else {
                    if session.hoveredSpotTarget != nil { session.hoveredSpotTarget = nil }
                    session.clearSourceOverlayPreview()
                    return
                }
                let hoveredTarget: EditableRetouchSpotTarget? = point.flatMap { pt in
                    switch hitEditableSpot(at: pt, mapping: mapping) {
                    case .move(let d), .resize(let d): d.target
                    case nil: nil
                    }
                }
                if session.hoveredSpotTarget != hoveredTarget {
                    session.hoveredSpotTarget = hoveredTarget
                }
                if let point, let fraction = mapping.fraction(at: point, insideCrop: true) {
                    _ = RetouchPointerReducer.reduce(state: &session.pointerState, event: .mouseMoved(point: fraction))
                    workspace.updateRetouchSourceOverlayPreview(at: fraction, mapping: mapping)
                } else {
                    session.clearSourceOverlayPreview()
                }
            },
            flagsChanged: { flags in
                let option = flags.contains(.option)
                if session.optionKeyHeld != option {
                    session.optionKeyHeld = option
                    if option {
                        session.clearSourceOverlayPreview()
                    } else if let mapping, let hover = session.hover,
                              let fraction = mapping.fraction(at: hover, insideCrop: true) {
                        workspace.updateRetouchSourceOverlayPreview(at: fraction, mapping: mapping)
                    }
                    session.revision &+= 1
                }
            },
            scroll: { event in workspace.retouchScroll(event) },
            magnify: { event in workspace.retouchMagnify(event) },
            contextMenu: { isRightClick in
                // Suppress context menu on plain right-click while painting or using manual-donor tools.
                if isRightClick && (workspace.retouchBrush.tool.requiresManualDonor || session.press != nil) {
                    return nil
                }
                return makeContextMenu()
            }
        )
    }

    private func handleReducerEffect(_ effect: RetouchPointerEffect, destination: CGPoint, mapping: RetouchViewMapping) {
        switch effect {
        case .none:
            break
        case .pickedDonor:
            session.clearActiveOperation()
            session.clearSourceOverlayPreview()
            workspace.updateRetouchSourceOverlayPreview(at: destination, mapping: mapping)
            session.revision &+= 1
            workspace.reportRetouch("Source area set. Drag to paint with \(workspace.retouchBrush.tool.touchUpTitle).")
        case .missingDonorPrompt:
            session.clearActiveOperation()
            session.revision &+= 1
            workspace.reportRetouch("Option-click or Right-click on the picture to pick a clean source area.")
        case .sameAsDonorPrompt:
            session.clearActiveOperation()
            session.revision &+= 1
            workspace.reportRetouch("Click away from the source area to paint.")
        case .updatedDraft:
            let draft = buildLiveOperation(from: session.pointerState)
            session.updateActiveOperation(draft)
            session.revision &+= 1
            workspace.requestViewerRedraw()
            if draft == nil,
               session.pointerState.config.tool == .patch,
               let contour = session.pointerState.activePatchContour,
               contour.count >= 3,
               session.pointerState.patchDragStart == nil {
                workspace.reportRetouch("Patch outline ready. Drag onto a clean area to apply.")
            }
        case .committed(let operation):
            workspace.commitRetouchOperation(operation)
            session.clearSourceOverlayPreview()
            workspace.updateRetouchSourceOverlayPreview(at: destination, mapping: mapping)
            session.revision &+= 1
            workspace.requestViewerRedraw()
        case .cancelled:
            session.clearActiveOperation()
            session.revision &+= 1
            workspace.requestViewerRedraw()
        }
    }

    /// Compact `⌃`-click (or right-click on direct brushes) context menu: Delete, Toggle Visibility, Switch Tool.
    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu(title: "Retouch")
        if let op = workspace.selectedRetouchOperationValue {
            let toggle = NSMenuItem(
                title: op.visible ? "Hide Selected Edit" : "Show Selected Edit",
                action: #selector(RetouchContextMenuTarget.toggleSelectedVisibility),
                keyEquivalent: ""
            )
            let delete = NSMenuItem(
                title: "Delete Selected Edit",
                action: #selector(RetouchContextMenuTarget.deleteSelected),
                keyEquivalent: ""
            )
            let target = RetouchContextMenuTarget.shared
            target.workspace = workspace
            toggle.target = target
            delete.target = target
            menu.addItem(toggle)
            menu.addItem(delete)
            menu.addItem(.separator())
        } else if workspace.selectedRetouchSpotValue != nil {
            let nextSource = NSMenuItem(
                title: "Next Source",
                action: #selector(RetouchContextMenuTarget.nextSource),
                keyEquivalent: ""
            )
            let delete = NSMenuItem(
                title: "Delete Selected Spot",
                action: #selector(RetouchContextMenuTarget.deleteSelected),
                keyEquivalent: ""
            )
            let target = RetouchContextMenuTarget.shared
            target.workspace = workspace
            nextSource.target = target
            delete.target = target
            menu.addItem(nextSource)
            menu.addItem(delete)
            menu.addItem(.separator())
        }

        let switchItem = NSMenuItem(title: "Switch Tool", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Switch Tool")
        let target = RetouchContextMenuTarget.shared
        target.workspace = workspace
        for tool in RetouchBrush.pixelRepairTools {
            let item = NSMenuItem(
                title: tool.touchUpTitle,
                action: #selector(RetouchContextMenuTarget.selectTool(_:)),
                keyEquivalent: ""
            )
            item.target = target
            item.representedObject = tool.rawValue
            item.state = workspace.retouchBrush.tool == tool ? .on : .off
            submenu.addItem(item)
        }
        switchItem.submenu = submenu
        menu.addItem(switchItem)

        if !workspace.grade.retouch.isEmpty || !workspace.grade.retouchOperations.isEmpty {
            menu.addItem(.separator())
            let clear = NSMenuItem(
                title: "Clear All Retouch Edits",
                action: #selector(RetouchContextMenuTarget.clearAll),
                keyEquivalent: ""
            )
            clear.target = target
            menu.addItem(clear)
        }
        return menu
    }
}

@MainActor
private final class RetouchContextMenuTarget: NSObject {
    static let shared = RetouchContextMenuTarget()
    weak var workspace: Workspace?

    @objc func toggleSelectedVisibility() {
        guard let workspace, let id = workspace.selectedRetouchOperation else { return }
        workspace.toggleRetouchOperationVisibility(id)
    }

    @objc func deleteSelected() {
        guard let workspace else { return }
        if let opID = workspace.selectedRetouchOperation {
            workspace.deleteRetouchOperation(opID)
        } else if let spotID = workspace.selectedRetouchSpot {
            workspace.deleteRetouchSpot(spotID)
        }
    }

    @objc func nextSource() {
        workspace?.cycleOrResetRetouchSource()
    }

    @objc func selectTool(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let tool = RetouchToolKind(rawValue: raw) else { return }
        workspace?.selectRetouchTool(tool)
    }

    @objc func clearAll() {
        workspace?.clearAllRetouch()
    }
}

/// Pointer input for the Retouch canvas. An AppKit view so right-click donor picking, Option-click,
/// `flagsChanged`, pressure, scrolling, and pinching reach Retouch cleanly.
struct RetouchInputView: NSViewRepresentable {
    struct Handlers {
        var down: (CGPoint, RetouchPointerModifiers, Double) -> Void
        var rightDown: (CGPoint, RetouchPointerModifiers, Double) -> Bool
        var dragged: (CGPoint, Double) -> Void
        var up: (CGPoint, Double) -> Void
        var moved: (CGPoint?) -> Void
        var flagsChanged: (NSEvent.ModifierFlags) -> Void
        var scroll: (NSEvent) -> Void
        var magnify: (NSEvent) -> Void
        var contextMenu: (Bool) -> NSMenu?
    }

    let handlers: Handlers
    let spacePanHeld: Bool

    func makeNSView(context: Context) -> InputView {
        let view = InputView()
        view.handlers = handlers
        view.spacePanHeld = spacePanHeld
        return view
    }

    func updateNSView(_ view: InputView, context: Context) {
        view.handlers = handlers
        if view.spacePanHeld != spacePanHeld {
            view.spacePanHeld = spacePanHeld
            view.window?.invalidateCursorRects(for: view)
        }
    }

    final class InputView: NSView {
        var handlers: Handlers?
        var spacePanHeld = false
        private var tracking: NSTrackingArea?

        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, window.isKeyWindow else { return }
                let textual = window.firstResponder as? NSTextView
                if textual?.isEditable != true && textual?.isFieldEditor != true && !(window.firstResponder is NSControl) {
                    window.makeFirstResponder(self)
                }
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate,
                                                             .activeInKeyWindow, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
        }

        private var activeCursor: NSCursor {
            spacePanHeld ? .openHand : .crosshair
        }

        override func cursorUpdate(with event: NSEvent) {
            activeCursor.set()
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: activeCursor)
        }

        private func location(_ event: NSEvent) -> CGPoint {
            convert(event.locationInWindow, from: nil)
        }

        private func modifiers(_ flags: NSEvent.ModifierFlags) -> RetouchPointerModifiers {
            var result: RetouchPointerModifiers = []
            if flags.contains(.option) { result.insert(.option) }
            if flags.contains(.shift) { result.insert(.shift) }
            if flags.contains(.control) { result.insert(.control) }
            if flags.contains(.command) { result.insert(.command) }
            return result
        }

        private func pressure(_ event: NSEvent) -> Double {
            event.pressure > 0 ? Double(event.pressure) : 1.0
        }

        override func mouseDown(with event: NSEvent) {
            // Clicking the picture ends typing in an inspector field, so Retouch's keys reach Retouch.
            window?.makeFirstResponder(self)
            // Control+Left-click opens the compact context menu via AppKit's standard `menu(for:)`.
            if event.modifierFlags.contains(.control), let menu = handlers?.contextMenu(false) {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
                return
            }
            handlers?.down(location(event), modifiers(event.modifierFlags), pressure(event))
        }

        override func rightMouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            if handlers?.rightDown(location(event), modifiers(event.modifierFlags), pressure(event)) == true {
                return
            }
            if let menu = handlers?.contextMenu(true) {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            let isRightClick = event.type == .rightMouseDown
            return handlers?.contextMenu(isRightClick)
        }

        override func mouseDragged(with event: NSEvent) {
            handlers?.dragged(location(event), pressure(event))
        }

        override func mouseUp(with event: NSEvent) {
            handlers?.up(location(event), pressure(event))
        }

        override func mouseMoved(with event: NSEvent) {
            handlers?.moved(location(event))
        }

        override func mouseEntered(with event: NSEvent) {
            handlers?.flagsChanged(event.modifierFlags)
            handlers?.moved(location(event))
        }

        override func mouseExited(with event: NSEvent) {
            handlers?.moved(nil)
        }

        override func flagsChanged(with event: NSEvent) {
            handlers?.flagsChanged(event.modifierFlags)
            super.flagsChanged(with: event)
        }

        override func scrollWheel(with event: NSEvent) {
            handlers?.scroll(event)
        }

        override func magnify(with event: NSEvent) {
            handlers?.magnify(event)
        }
    }
}

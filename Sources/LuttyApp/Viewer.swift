import AppKit
import Combine
import CoreImage
import CoreMedia
import LuttyCore
import MetalKit
import SwiftUI
import os

struct Viewer: NSViewRepresentable {
    @ObservedObject var workspace: Workspace
    /// When true (`UX-252` second-display clean viewing), always renders at Zoom to Fit with zero
    /// interactive overlays, hover outlines, or metrics reporting.
    var cleanExternalOutput: Bool = false
    @ObservedObject private var stabilisationSession: StabilisationSession
    @ObservedObject private var retouchSession: RetouchSession
    @ObservedObject private var settings = LuttySettings.shared

    init(workspace: Workspace, cleanExternalOutput: Bool = false) {
        self.workspace = workspace
        self.cleanExternalOutput = cleanExternalOutput
        _stabilisationSession = ObservedObject(wrappedValue: workspace.stabilisationSession)
        _retouchSession = ObservedObject(wrappedValue: workspace.retouchSession)
    }

    func makeCoordinator() -> Renderer { Renderer(workspace: workspace, cleanExternalOutput: cleanExternalOutput) }

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView(frame: .zero, device: context.coordinator.device)
        view.cleanExternalOutput = cleanExternalOutput
        view.renderer = context.coordinator
        view.delegate = context.coordinator
        context.coordinator.view = view
        view.framebufferOnly = false
        // The renderer's display link drives playback; the view itself only draws on demand.
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        context.coordinator.updateDrawing(in: view)
        if !cleanExternalOutput {
            let hoverDeco = view.hoverDecoration
            hoverDeco.frame = view.bounds
            hoverDeco.autoresizingMask = [.width, .height]
            hoverDeco.wantsLayer = true
            hoverDeco.layer?.zPosition = 0.5
            view.addSubview(hoverDeco)

            let decoration = view.textInteraction.decoration
            decoration.frame = view.bounds
            decoration.autoresizingMask = [.width, .height]
            decoration.outlineChanged = { [weak view] in
                guard let view else { return }
                view.window?.invalidateCursorRects(for: view)
            }
            // Its own layer, above the Metal layer, so the selection draws on top of the rendered frame.
            decoration.wantsLayer = true
            decoration.layer?.zPosition = 1
            view.addSubview(decoration)
            view.textInteraction.host = view
            view.textInteraction.redraw = { [weak view] in view?.redrawText() }
        }
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        _ = workspace.activeGeometry // Observe draft-only geometry while the canvas is open.
        _ = workspace.cropRegion.rect // Text is laid out in the draft crop while the whole canvas is shown.
        _ = settings.expandedSections // Observe Batch › Export disclosure for Batch export preview (`UX-101`).
        _ = workspace.exportPreviewPlan // Observe async Export and Batch export preview plans (`UX-101`).
        _ = stabilisationSession.solutionRevision
        _ = retouchSession.liveStrokeRevision
        _ = retouchSession.temporaryCompareActive
        _ = workspace.activeSectionCompare
        if !cleanExternalOutput {
            view.showCaptureSnapshot(workspace.captureImage)
        }
        context.coordinator.updateDrawing(in: view)
        if !cleanExternalOutput { view.startRequestedTyping() }
    }

    static func dismantleNSView(_ view: CanvasView, coordinator: Renderer) {
        view.closeTextAdjustments()
        view.textInteraction.finishTyping()
        coordinator.invalidateDisplayLink()
        coordinator.clearMetrics()
    }
}

final class CanvasView: MTKView {
    weak var renderer: Renderer?
    var cleanExternalOutput = false
    let textInteraction = TextCanvasInteraction()
    let hoverDecoration = TextHoverDecoration(frame: .zero)
    fileprivate var hoverTextTargets: [TextOverlayHitTarget] = []
    private var hoverTrackingArea: NSTrackingArea?
    private var previewPress: (location: CGPoint, source: URL)?
    /// What the last click did to playback, so a double-click can put it back.
    private var clickPlayback: (source: URL, wasPlaying: Bool, playhead: Double)?

    override var acceptsFirstResponder: Bool { !cleanExternalOutput }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
            hoverTrackingArea = nil
        }
        guard !cleanExternalOutput else { return }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard !cleanExternalOutput,
              let workspace = renderer?.workspace,
              !isCanvasModalToolActive(workspace),
              !hoverTextTargets.isEmpty else {
            hoverDecoration.hoverOutline = nil
            return
        }
        let point = textPoint(for: event)
        let allowsDirectTextEdit = workspace.page == .text || workspace.isEditingTextOnCanvas
        if let hit = TextOverlayHitTest.topmost(at: point, in: hoverTextTargets),
           !allowsDirectTextEdit || hit.overlay.id != workspace.selectedTextOverlay {
            hoverDecoration.hoverOutline = hit.bounds
        } else {
            hoverDecoration.hoverOutline = nil
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoverDecoration.hoverOutline = nil
    }

    override func layout() {
        super.layout()
        if !cleanExternalOutput {
            renderer?.scheduleMetricsUpdate(for: self)
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if !cleanExternalOutput {
            renderer?.scheduleMetricsUpdate(for: self)
        }
        needsDisplay = true
    }

    /// Content capture only: the rendered frame, drawn below the text selection. AppKit's view capture cannot read
    /// the Metal layer, so this stands in for it while every other subview stays live.
    private var captureSnapshot: CaptureSnapshotView?

    func showCaptureSnapshot(_ image: NSImage?) {
        guard !cleanExternalOutput, let image = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            captureSnapshot?.removeFromSuperview()
            captureSnapshot = nil
            return
        }
        let snapshot = captureSnapshot ?? CaptureSnapshotView(frame: bounds)
        snapshot.frame = bounds
        snapshot.autoresizingMask = [.width, .height]
        snapshot.image = image
        if snapshot.superview == nil {
            addSubview(snapshot, positioned: .below, relativeTo: textInteraction.decoration)
        }
        captureSnapshot = snapshot
    }

    private func isCanvasModalToolActive(_ workspace: Workspace) -> Bool {
        workspace.cropEditing || workspace.retouchEditing || workspace.brushEditing
            || workspace.depthFocusOverlayActive || workspace.depthMaskPickOverlayActive || workspace.colourPickOverlayActive
            || workspace.cinematicFocusOverlayActive
            || (workspace.clickMaskOverlayActive && workspace.clickMaskEditing)
            || workspace.hasInteractiveObjectBoxes
    }

    /// Uniform canvas click precedence (`UX-030`, `UXP-12`):
    /// active canvas mode (crop / brush / retouch / pick focus) > text layer hit (or double-click on any tab)
    /// > double-click active overlay config / zoom reset > immediate playback toggle.
    override func mouseDown(with event: NSEvent) {
        guard !cleanExternalOutput, let workspace = renderer?.workspace else {
            super.mouseDown(with: event)
            return
        }
        previewPress = nil
        if event.modifierFlags.contains(.control) {
            super.mouseDown(with: event)
            return
        }
        guard !isCanvasModalToolActive(workspace) else {
            super.mouseDown(with: event)
            return
        }
        // The first click of a double-click already played or paused. Put that back before doing anything else.
        if event.clickCount == 2 { undoClickPlayback(in: workspace) }
        clickPlayback = nil
        let allowsDirectTextEdit = workspace.page == .text || workspace.isEditingTextOnCanvas
        if (allowsDirectTextEdit || event.clickCount == 2),
           textInteraction.begin(at: textPoint(for: event), clickCount: event.clickCount, workspace: workspace) {
            hoverDecoration.hoverOutline = nil
            window?.makeFirstResponder(self)
            redrawText()
            return
        }
        if event.clickCount == 2 {
            if let overlay = workspace.viewerMaskOverlay, overlay.isLayerMask {
                workspace.openInspectorSection("styles.mask")
                return
            }
            if workspace.viewerDepthOverlay != nil {
                workspace.openInspectorSection("picture.depth")
                return
            }
            if workspace.page == .export {
                workspace.openInspectorSection("export.settings")
                return
            }
            if workspace.selection != nil {
                workspace.toggleViewerZoom(at: textPoint(for: event))
                needsDisplay = true
                return
            }
        }
        if event.clickCount == 1, let source = workspace.selection, workspace.isVideo {
            previewPress = (event.locationInWindow, source)
            return
        }
        super.mouseDown(with: event)
    }

    /// Returns playback to how it was before the first click of a double-click.
    private func undoClickPlayback(in workspace: Workspace) {
        guard let click = clickPlayback, workspace.selection == click.source,
              workspace.playing != click.wasPlaying else { return }
        workspace.togglePlayback()
        if !click.wasPlaying { workspace.scrub(to: click.playhead, precise: true) }
    }

    override func mouseUp(with event: NSEvent) {
        guard !cleanExternalOutput, let workspace = renderer?.workspace else {
            super.mouseUp(with: event)
            return
        }
        if let press = previewPress {
            previewPress = nil
            guard !isCanvasModalToolActive(workspace),
                  workspace.selection == press.source,
                  workspace.isVideo,
                  bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            // Immediate click-to-play across all non-modal tabs with zero doubleClickInterval delay (`UX-030`).
            clickPlayback = (press.source, workspace.playing, workspace.playhead)
            workspace.togglePlayback()
            CanvasPlaybackGlyphNotifier.shared.flash(playing: workspace.playing)
            return
        }
        if textInteraction.end(at: textPoint(for: event), shift: event.modifierFlags.contains(.shift),
                               workspace: workspace) {
            redrawText()
        } else {
            super.mouseUp(with: event)
        }
    }

    /// Right-click or Control-click on text in the Text tab opens the same menu as its Text Layers row;
    /// on the Styles tab with a selected style layer it offers smart-mask quick actions.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let workspace = renderer?.workspace else { return super.menu(for: event) }
        if let target = textInteraction.contextTarget(at: textPoint(for: event), workspace: workspace) {
            redrawText()
            let anchor = target.bounds
            return TextOverlayMenu(workspace: workspace, overlayID: target.id) { [weak self] in
                self?.showTextAdjustments(for: target.id, at: anchor)
            }.nsMenu()
        }
        if workspace.page == .looks, !workspace.cropEditing, !workspace.retouchEditing,
           let layer = workspace.selectedStyleLayerForContextMenu {
            return StyleViewerContextMenu(workspace: workspace, layer: layer).nsMenu()
        }
        return super.menu(for: event)
    }

    private var textAdjustmentPopover: NSPopover?

    func showTextAdjustments(for id: UUID, at bounds: CGRect) {
        guard let workspace = renderer?.workspace else { return }
        textAdjustmentPopover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(
            rootView: ViewerTextAdjustPopover(workspace: workspace, overlayID: id) { [weak popover] in
                popover?.close()
            }
        )
        // Text frames use a bottom-left origin; convert if this view is ever flipped.
        let frame = isFlipped ? CGRect(x: bounds.minX, y: self.bounds.height - bounds.maxY,
                                       width: bounds.width, height: bounds.height) : bounds
        let anchor = frame.intersection(self.bounds)
        popover.show(relativeTo: anchor.isNull || anchor.isEmpty ? CGRect(x: self.bounds.midX, y: self.bounds.midY, width: 1, height: 1) : anchor,
                     of: self, preferredEdge: .maxX)
        textAdjustmentPopover = popover
    }

    /// Types the title that a command asked for, such as Add Title, once the update that draws it has finished.
    func startRequestedTyping() {
        guard let workspace = renderer?.workspace, !workspace.colourPickOverlayActive,
              let request = TextInlineEditFocusBus.shared.takeCanvasRequest() else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let workspace = self.renderer?.workspace, !workspace.colourPickOverlayActive else { return }
            self.closeTextAdjustments()
            self.textInteraction.type(request.overlayID, selectsAll: request.selectAll, workspace: workspace)
        }
    }

    func closeTextAdjustments() {
        textAdjustmentPopover?.close()
        textAdjustmentPopover = nil
    }

    override func flagsChanged(with event: NSEvent) {
        if textInteraction.changeModifiers(shift: event.modifierFlags.contains(.shift)) { redrawText() }
        else { super.flagsChanged(with: event) }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, textInteraction.cancel() { redrawText() }
        else if event.keyCode == 53, let workspace = renderer?.workspace, workspace.activeSectionCompare != nil {
            workspace.clearSectionCompare()
        }
        else { super.keyDown(with: event) }
    }

    private func textPoint(for event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: point.x, y: isFlipped ? bounds.height - point.y : point.y)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard let outline = textInteraction.decoration.outline else { return }
        let tolerance = TextCanvasInteraction.handleTolerance
        for corner in TextOverlayLayout.Corner.allCases {
            let point = corner.point(in: outline)
            let y = isFlipped ? bounds.height - point.y : point.y
            let rect = CGRect(x: point.x - tolerance, y: y - tolerance,
                              width: 2 * tolerance, height: 2 * tolerance).intersection(bounds)
            if !rect.isEmpty { addCursorRect(rect, cursor: Self.resizeCursor(for: corner)) }
        }
    }

    private static func resizeCursor(for corner: TextOverlayLayout.Corner) -> NSCursor {
        if #available(macOS 15, *) {
            let position: NSCursor.FrameResizePosition = switch corner {
            case .bottomLeft: .bottomLeft
            case .bottomRight: .bottomRight
            case .topLeft: .topLeft
            case .topRight: .topRight
            }
            return .frameResize(position: position, directions: .all)
        }
        return corner == .bottomLeft || corner == .topRight ? ascendingResizeCursor : descendingResizeCursor
    }

    private static let ascendingResizeCursor = diagonalCursor(symbol: "arrow.up.right.and.arrow.down.left")
    private static let descendingResizeCursor = diagonalCursor(symbol: "arrow.up.left.and.arrow.down.right")

    private static func diagonalCursor(symbol: String) -> NSCursor {
        let size = CGSize(width: 20, height: 20)
        guard let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .semibold))?
            .withSymbolConfiguration(.init(paletteColors: [.white])) else { return .crosshair }
        let image = NSImage(size: size, flipped: false) { _ in
            NSColor.black.withAlphaComponent(0.82).setFill()
            NSBezierPath(ovalIn: CGRect(origin: .zero, size: size)).fill()
            glyph.draw(in: CGRect(x: 3, y: 3, width: 14, height: 14))
            return true
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: 10, y: 10))
    }

    fileprivate func redrawText() {
        renderer?.updateDrawing(in: self)
    }

    /// Trackpad pinch zooms the viewer even while crop editing (`UX-030`).
    override func magnify(with event: NSEvent) {
        guard !cleanExternalOutput, let workspace = renderer?.workspace else { return }
        workspace.magnifyViewer(by: 1 + event.magnification, at: textPoint(for: event))
    }

    /// `⌘`-scroll zooms the viewer (including while crop editing, `UX-030`); plain vertical scroll
    /// never alters Preview Speed (`UX-030`). Two fingers or a mouse wheel pan a zoomed picture; ⇧ turns a wheel sideways.
    override func scrollWheel(with event: NSEvent) {
        guard !cleanExternalOutput, let workspace = renderer?.workspace else { return }
        if event.modifierFlags.contains(.command) {
            // A mouse wheel reports lines, not points, so one notch is about 10% and a trackpad stays smooth.
            let points = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 14
            let clamped = Double(min(60, max(-60, points)))
            workspace.magnifyViewer(by: exp(clamped / 150), at: textPoint(for: event))
        } else if workspace.zoom > 1 {
            var delta = CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY)
            if !event.hasPreciseScrollingDeltas {
                delta = CGSize(width: delta.width * 14, height: delta.height * 14)
                // AppKit already turns a ⇧-scroll sideways for most mice; do it here for the rest.
                if event.modifierFlags.contains(.shift), delta.width == 0 {
                    delta = CGSize(width: delta.height, height: 0)
                }
            }
            workspace.panViewer(by: delta)
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard !cleanExternalOutput else { return }
        if let press = previewPress,
           hypot(press.location.x - event.locationInWindow.x, press.location.y - event.locationInWindow.y) > 4 {
            previewPress = nil
        }
        if textInteraction.move(to: textPoint(for: event), shift: event.modifierFlags.contains(.shift)) {
            redrawText()
            return
        }
        guard let workspace = renderer?.workspace, workspace.zoom > 1 else { return }
        workspace.panViewer(by: CGSize(width: event.deltaX, height: event.deltaY))
        needsDisplay = true
    }
}

/// Hosts `TextOverlayEditor` in the canvas popover and offers a one-click jump to the Text tab when opened from another tab.
private struct ViewerTextAdjustPopover: View {
    @ObservedObject var workspace: Workspace
    let overlayID: UUID
    let onDismiss: () -> Void
    @ObservedObject private var focusBus = TextInlineEditFocusBus.shared

    init(workspace: Workspace, overlayID: UUID, onDismiss: @escaping () -> Void) {
        self.workspace = workspace
        self.overlayID = overlayID
        self.onDismiss = onDismiss
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextOverlayEditor(workspace: workspace, overlayID: overlayID, focusRequest: focusBus.request)
            if workspace.page != .text {
                Divider()
                HStack {
                    Spacer()
                    LuttyIconButton(
                        title: "Open in Text Tab",
                        systemImage: Page.text.icon,
                        detail: "Switch to the Text tab to access presets, fonts and all text layers.",
                        showsTitle: true
                    ) {
                        onDismiss()
                        workspace.selectedTextOverlay = overlayID
                        workspace.openInspectorSection("text.layers")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
    }
}

/// Faint bounding outline drawn on hover over text layers on the preview canvas (`UX-031`).
/// Viewer chrome only — never reaches export or Save Frame rendering.
final class TextHoverDecoration: NSView {
    var hoverOutline: CGRect? {
        didSet {
            guard hoverOutline != oldValue else { return }
            needsDisplay = true
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let hoverOutline else { return }
        let frame = hoverOutline.insetBy(dx: -1, dy: -1)
        let path = NSBezierPath(roundedRect: frame, xRadius: 2, yRadius: 2)
        path.lineWidth = 1.25
        let pattern: [CGFloat] = [4, 3]
        path.setLineDash(pattern, count: pattern.count, phase: 0)
        NSColor.white.withAlphaComponent(0.55).setStroke()
        path.stroke()
    }
}

/// The rendered frame for a content capture. It fills the canvas, as the Metal drawable does, and ignores the
/// pointer so it never changes what the canvas does.
private final class CaptureSnapshotView: NSView {
    var image: CGImage? { didSet { needsDisplay = true } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let image, let context = NSGraphicsContext.current?.cgContext else { return }
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
    }
}

@MainActor
final class Renderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let engine: GradeEngine
    unowned let workspace: Workspace
    let cleanExternalOutput: Bool

    fileprivate weak var view: MTKView?
    private var controlsChanged = true
    private var lastPan = CGSize.zero
    private var lastOverlayTime: Double?
    private var lastRender: RenderKey?
    private var requestedFrame: RenderKey?
    private var lastSubmittedVersion: RenderVersion?
    private let frameSlots = DispatchSemaphore(value: 2)
    /// The still `drawNewStill` last drew, by the workspace's frame revision.
    private var drawnStillRevision: Int?
    private let renderQueue = DispatchQueue(label: "Lutty.Viewer.Render", qos: .userInitiated)
    private let renderVersion = OSAllocatedUnfairLock(initialState: RenderVersion())
    /// Bounded redraws after the latest frame fails on the GPU.
    private let gpuFailures = OSAllocatedUnfairLock(initialState: RenderFailureRetries())
    private var sourceChange: AnyCancellable?
    private var redrawRequest: AnyCancellable?
    private var displaySettingsChange: AnyCancellable?
    private var retryDraw: Task<Void, Never>?
    private var pendingMetricsUpdate: Task<Void, Never>?
    private var prewarm: Task<Void, Never>?
    private var profileLastTrace: UInt64?
    private var profileLastSample: UInt64 = 0
    private var displayLink: CADisplayLink?
    /// The host time the next frame will reach the display, from the display link.
    private var displayTarget: CFTimeInterval?
    private var surface = ViewerSurface.legacy
    private var surfaceConfigured = false

    private struct RenderVersion: Equatable, Sendable {
        var source = 0
        var request = 0
    }

    // The worker acquires the drawable lazily, when Core Image first needs the texture, so the
    // main thread never waits on the drawable pool. The worker owns encoding, presenting and
    // committing the command buffer.
    private struct Submission: @unchecked Sendable {
        let layer: CAMetalLayer
        let commands: MTLCommandBuffer
        let pixelFormat: MTLPixelFormat
        let surface: ViewerSurface
    }

    /// Hands Core Image the next drawable's texture. When no drawable arrives in time, or the
    /// drawable no longer matches the frame size or format, Core Image renders into a throwaway
    /// texture and nothing is presented.
    private final class LazyDrawable: @unchecked Sendable {
        let layer: CAMetalLayer
        let size: CGSize
        let pixelFormat: MTLPixelFormat
        private(set) var drawable: CAMetalDrawable?
        private var scratch: MTLTexture?

        init(layer: CAMetalLayer, size: CGSize, pixelFormat: MTLPixelFormat) {
            self.layer = layer
            self.size = size
            self.pixelFormat = pixelFormat
        }

        func texture() -> MTLTexture {
            if let drawable { return drawable.texture }
            if let scratch { return scratch }
            if let next = layer.nextDrawable(), next.texture.width == Int(size.width),
               next.texture.height == Int(size.height), next.texture.pixelFormat == pixelFormat {
                drawable = next
                return next.texture
            }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: pixelFormat, width: max(1, Int(size.width)), height: max(1, Int(size.height)),
                mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
            descriptor.storageMode = .private
            let device = layer.device ?? MTLCreateSystemDefaultDevice()!
            let texture = device.makeTexture(descriptor: descriptor)!
            scratch = texture
            return texture
        }
    }

    private struct RenderKey: Equatable {
        let frame: Int
        let size: CGSize
        let zoom: Double
        let pan: CGSize
        let profile: InputProfile
        let rendering: LogRendering
        let usesLanczos: Bool
        let autoMode: AutoMode
        let auto: AutoAdjustment?
        let autoBias: AutoBias?
        let technical: UUID?
        let look: UUID?
        let strength: Double
        let crop: FrameCrop
        let area: CGRect?
        let customCropRatio: Double?
        let showFullCanvas: Bool
        let geometry: PictureGeometry
        let stabilisation: StabilisationSettings
        let stabilisationSolutionRevision: UInt64
        let stabilisationWarp: StabilisationFrameWarp
        let sourceTime: CMTime?
        let exportSize: CGSize?
        let exportPreservesAlpha: Bool?
        let exportJPEGBackground: String?
        let exportFill: ProductionExport.FillMode?
        let exportMatteWidth: Double?
        let exportMatteColor: String?
        let exportFillColor: String?
        let picture: PictureAdjustments
        let pictureOwner: UUID?
        let shotPictureDelta: ShotPictureDelta?
        let shotMatch: ShotMatchLayer?
        let retouch: [RetouchSpot]
        let retouchOperations: [RetouchOperation]
        let activeRetouchOperation: RetouchOperation?
        let activeRetouchRevision: UInt64
        let retouchCompare: Bool
        let layers: [StyleLayerDecision]
        let layerLooks: [UUID?]
        let mattes: SmartMatteSet
        let maskOverlay: StyleMaskOverlay?
        let maskTrackRevision: UInt64
        let hoverPreviewRevision: UInt64
        let trackedMaskTime: Double?
        let depthMapKey: String?
        let depthRevision: UInt64
        let depthOverlay: DepthOverlay?
        let interactiveDepth: Bool
        let trackedDepthTime: Double?
        let overlays: [TextOverlay]
        let textTokenContext: TextTokenContext?
        let clipMotion: ClipMotion
        let videoFX: [VideoFXSpan]
        let pictureReplacements: [PictureReplacement]
        let pictureReplacementRevision: UInt64
        let animatedTime: Double?
        let transitionKey: String?
        let clipDuration: Double?
        let fullResolution: Bool
        let viewing: ViewingTransform
        let highDynamicRange: Bool
        let headroom: CGFloat
        let anchor: PictureAnchor
        let backingScale: CGFloat
        /// Shot Match reference comparison (`ViewerReferenceOverlay.swift`); monitoring only, not part of the grade.
        let referenceCompare: ViewerReferenceCompare?
        let frameFXRevision: UInt64
        let compareMode: String?
        let activeSectionCompare: SectionCompareScope?
    }

    init(workspace: Workspace, cleanExternalOutput: Bool = false) {
        device = MTLCreateSystemDefaultDevice()!
        queue = device.makeCommandQueue()!
        engine = GradeEngine(context: CIContext(mtlCommandQueue: queue, options: GradeEngine.contextOptions))
        self.workspace = workspace
        self.cleanExternalOutput = cleanExternalOutput
        super.init()
        sourceChange = workspace.$selection.removeDuplicates().dropFirst().sink { [renderVersion] _ in
            renderVersion.withLock { $0.source &+= 1 }
        }
        redrawRequest = workspace.viewerRedraw.sink { [weak self] in
            guard let self, let view = self.view else { return }
            self.updateDrawing(in: view)
            self.drawNewStill(in: view)
        }
        // The viewing transform and surface preference are user defaults; moving to another display or
        // changing its settings can change EDR headroom. Each of these chooses the surface and redraws.
        // The value at creation is the baseline, so the first real change reconfigures the viewer and
        // notifications for unrelated defaults do not redraw.
        let viewerSettings = {
            ViewingTransform.viewerSetting().rawValue + "|"
                + (ViewerSurface.preference() ?? "")
        }
        let settings = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in viewerSettings() }
            .prepend(viewerSettings())
            .removeDuplicates()
            .dropFirst()
            .map { _ in () }
        let screens = NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification))
            .map { _ in () }
        displaySettingsChange = settings.merge(with: screens)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self, let view = self.view else { return }
                self.updateDrawing(in: view)
            }
    }

    fileprivate func updateDrawing(in view: MTKView) {
        controlsChanged = true
        configureSurface(of: view)
        if !view.isPaused { view.isPaused = true }
        if !view.enableSetNeedsDisplay { view.enableSetNeedsDisplay = true }
        // Run the display link only while frames change on their own; idle viewers draw on request.
        let continuous = workspace.viewerPlaysContinuously
        let link = displayLink(for: view)
        if link.isPaused == continuous { link.isPaused = !continuous }
        if !continuous {
            displayTarget = nil
            view.needsDisplay = true
        }
    }

    /// Draws a still that has just opened now. The window's own pass comes after every control has caught up with the new
    /// selection, which takes longer than drawing the picture.
    private func drawNewStill(in view: MTKView) {
        guard !workspace.isVideo, workspace.stillImage != nil || workspace.provisionalStill != nil,
              drawnStillRevision != workspace.frameRevision, view.window != nil else { return }
        drawnStillRevision = workspace.frameRevision
        view.draw()
    }

    private var drawsOnDemand: Bool { displayLink?.isPaused != false }

    private func displayLink(for view: MTKView) -> CADisplayLink {
        if let displayLink { return displayLink }
        let link = view.displayLink(target: self, selector: #selector(displayLinkFired(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 60)
        link.isPaused = true
        link.add(to: .main, forMode: .common)
        displayLink = link
        return link
    }

    @objc private func displayLinkFired(_ link: CADisplayLink) {
        guard let view, workspace.viewerPlaysContinuously else {
            link.isPaused = true
            displayTarget = nil
            view?.needsDisplay = true
            return
        }
        // Pull the picture for the moment it reaches the screen, not for now, so video does not
        // trail audio by a refresh.
        displayTarget = link.targetTimestamp
        view.draw()
    }

    /// The display link retains its target, so the viewer breaks the cycle when it goes away.
    func invalidateDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        pendingMetricsUpdate?.cancel()
        pendingMetricsUpdate = nil
        prewarm?.cancel()
    }

    /// Compiles the kernels of the common edits once the first picture shows, so the first use of a control does
    /// not wait for them. Each step waits until the viewer has been still for half a second.
    private func prewarmKernels() {
        guard prewarm == nil, !cleanExternalOutput else { return }
        prewarm = Task.detached(priority: .utility) { [engine, renderVersion] in
            for grade in GradeEngine.prewarmGrades() {
                var seen: RenderVersion
                repeat {
                    seen = renderVersion.withLock({ $0 })
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                } while renderVersion.withLock({ $0 }) != seen
                engine.prewarm(grade)
            }
        }
    }

    func clearMetrics() {
        guard !cleanExternalOutput else { return }
        pendingMetricsUpdate?.cancel()
        pendingMetricsUpdate = nil
        let owner = ObjectIdentifier(self)
        Task { @MainActor [weak workspace] in
            workspace?.viewerMetrics.clear(owner: owner)
        }
    }

    fileprivate func scheduleMetricsUpdate(for view: MTKView) {
        guard !cleanExternalOutput else { return }
        let owner = ObjectIdentifier(self)
        let pointSize = view.bounds.size
        let drawableSize = view.drawableSize
        let backingScale = Self.backingScale(for: view)
        let metrics = workspace.viewerMetrics
        guard metrics.owner != owner || metrics.pointSize != pointSize ||
              metrics.drawableSize != drawableSize || metrics.backingScale != backingScale else { return }
        pendingMetricsUpdate?.cancel()
        pendingMetricsUpdate = Task { @MainActor [weak self, weak view] in
            guard !Task.isCancelled, let self, let view else { return }
            self.pendingMetricsUpdate = nil
            let currentPoints = view.bounds.size
            let currentDrawable = view.drawableSize
            let currentScale = Self.backingScale(for: view)
            self.workspace.viewerMetrics.update(owner: ObjectIdentifier(self), pointSize: currentPoints,
                                                drawableSize: currentDrawable, backingScale: currentScale)
        }
    }

    private static func backingScale(for view: MTKView) -> CGFloat {
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        return scale.isFinite && scale > 0 ? scale : 1
    }

    /// Resolves the owning timeline `Section.id` for the displayed video frame against snapped rational segments.
    private func resolvedPictureOwner(for grade: Grade) -> UUID? {
        workspace.displayedPictureOwner(for: grade)
    }

    /// Chooses the drawable format for this GPU, display and source. See `ViewerSurface`.
    fileprivate func configureSurface(of view: MTKView) {
        let screen = view.window?.screen ?? NSScreen.main
        let referenceIsHDR = workspace.viewerReferenceComparison?.isHighDynamicRange ?? false
        let chosen = ViewerSurface.choose(
            gpuSupportsFloatSurface: device.supportsFamily(.mac2),
            potentialHeadroom: screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1,
            sourceIsHighDynamicRange: isHDRVideo(input: workspace.grade.input) || referenceIsHDR,
            preference: ViewerSurface.preference())
        guard !surfaceConfigured || chosen != surface else { return }
        surfaceConfigured = true
        surface = chosen
        view.colorPixelFormat = chosen.depth.metalPixelFormat
        // EDR layers take extended linear light; SDR layers keep extended sRGB or sRGB.
        view.colorspace = chosen.layerColorSpace
        (view.layer as? CAMetalLayer)?.wantsExtendedDynamicRangeContent = chosen.extendedDynamicRange
        lastRender = nil
    }

    private func isHDRVideo(input: InputProfile) -> Bool {
        workspace.isVideo && ViewerSurface.isHighDynamicRange(
            sourceIsTaggedHDR: workspace.sourceIsHighDynamicRange, input: input)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        if !cleanExternalOutput {
            workspace.viewportSize = size
            let scale = Double(view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
            if workspace.viewportStore.backingScale != scale { workspace.viewportStore.backingScale = scale }
            workspace.syncViewerZoomIfNeeded()
            scheduleMetricsUpdate(for: view)
        }
        view.needsDisplay = true
    }

    func draw(in view: MTKView) {
        let profile = LuttyProfiler.active
        let started = profile.map { _ in DispatchTime.now().uptimeNanoseconds }
        let bounds = CGRect(origin: .zero, size: view.drawableSize)
        let hostTime = displayTarget
        displayTarget = nil
        guard bounds.width > 0, bounds.height > 0 else { return }
        let sectionCompare = workspace.compareMode == nil ? workspace.activeSectionCompare : nil
        let bypassFrameFX = workspace.compareMode != nil || sectionCompare == .frameProcessing
        let activeFrameFX = bypassFrameFX ? nil : workspace.activeFrameFXViewerFrame()
        var source = activeFrameFX?.image
            ?? workspace.trimPreviewFrame(over: workspace.frame(using: engine, at: hostTime), using: engine)
        let frameFXRevision = activeFrameFX?.revision ?? 0
        let skipSpatialDenoise = activeFrameFX?.temporalApplied ?? false
        let usesLanczos = !workspace.viewerPlaysContinuously
        // Keep the surface's previous frame while the next asset is still decoding.
        guard source != nil || workspace.previewLoadFailed else { return }
        let page = profile.map { _ in workspace.page.automationName }
        let logicalTrace = source == nil ? nil : workspace.profilePreviewRequest
        let newTrace = logicalTrace != nil && logicalTrace != profileLastTrace
        var sampleTrace: UInt64?
        var outcome = "cached"
        defer {
            if let profile, let started {
                if outcome == "cached", newTrace { profileLastTrace = logicalTrace }
                if sampleTrace != nil || (newTrace && outcome == "cached") ||
                    DispatchTime.now().uptimeNanoseconds - started >= 8_000_000 {
                    profile.record("viewer.main", trace: sampleTrace ?? logicalTrace, since: started,
                                   page: page, outcome: outcome)
                }
            }
        }
        let capture = !cleanExternalOutput && workspace.awaitingCapture
        let effectivePictureReplacements: [PictureReplacement] = {
            guard let preview = workspace.pictureReplacementPreview else { return workspace.grade.pictureReplacements }
            var probe = workspace.grade
            probe.setPictureReplacement(preview)
            return probe.pictureReplacements
        }()
        let time: Double? = if workspace.isVideo, !workspace.scrubbing, !effectivePictureReplacements.isEmpty {
            workspace.lastFrameTime ?? workspace.overlayTime
        } else {
            workspace.overlayTime
        }
        let pictureOwner = resolvedPictureOwner(for: workspace.grade)
        let shotPictureDelta = (workspace.compareMode == "normalized" || sectionCompare == .adjustments)
            ? nil : workspace.grade.shotGrades.pictureDelta(for: pictureOwner)
        let effectiveShotMatch = (workspace.compareMode != nil || sectionCompare == .adjustments)
            ? nil : workspace.grade.effectiveShotMatch(for: pictureOwner)
        let backingScale = Self.backingScale(for: view)
        let panScaleX = view.bounds.width > 0 ? bounds.width / view.bounds.width : backingScale
        let panScaleY = view.bounds.height > 0 ? bounds.height / view.bounds.height : backingScale
        let pixelPan = CGSize(width: workspace.pan.width * panScaleX, height: workspace.pan.height * panScaleY)
        scheduleMetricsUpdate(for: view)
        let referenceCompare = workspace.viewerReferenceComparison
        let maskTrackRevision = workspace.smartMaskSession.maskTrackRevision
        let textHoverHost = TextPresetHoverPreviewHost.shared
        let hoverPreviewRevision = (workspace.smartMaskSession.hoverPreviewRevision &<< 32)
            | (textHoverHost.revision & 0xFFFF_FFFF)
        let hasTrackedSmartMask = workspace.hasTrackedSmartMask
        let sourceTime = workspace.isVideo ? workspace.currentStabilisationSourceTime() : nil
        let stabRevision = workspace.stabilisationSession.solutionRevision
        let depthRevision = workspace.depthSession.depthRevision
        let hasTrackedDepthMap = workspace.hasTrackedDepthMap
        let activeDepthOverlay = workspace.viewerDepthOverlay
        let interactiveDepthNow = workspace.depthSession.interactiveDepth || workspace.scrubbing
        let retouchCompare = (workspace.retouchEditing && workspace.retouchSession.temporaryCompareActive)
            || workspace.compareMode == "normalized"
            || sectionCompare == .retouch
        let activeRetouchOperation = workspace.retouchEditing && !retouchCompare
            ? workspace.retouchSession.activeOperation : nil
        // Finished strokes still waiting for their donor search, other than the active one.
        let waitingRetouchOperations = workspace.retouchEditing && !retouchCompare
            ? workspace.retouchSession.pendingCommits.map(\.operation).filter { $0.id != activeRetouchOperation?.id } : []
        let activeRetouchRevision = workspace.retouchSession.liveStrokeRevision
        let hasTimedRetouch = workspace.grade.retouchOperations.contains(where: \.isTimed)
        let isAnimated = workspace.grade.hasAnimatedGrade || workspace.pictureReplacementPreview != nil
        let activeTransition: TransitionFramePayload? = if workspace.isVideo,
            !workspace.showingTimelineGap,
            workspace.compareMode == nil,
            workspace.grade.timeline.hasTransitions {
            workspace.transitionMailbox.latest(
                near: time ?? workspace.playhead,
                tolerance: workspace.scrubbing ? 0.12 : 0.05
            )
        } else {
            nil
        }
        let transitionSamples: [TimelineTimeSample] = activeTransition.map { payload in
            let timeline = workspace.grade.timeline
            let duration = workspace.sourceDurationTime
            let segments = workspace.timelineSegments
            let spans = timeline.resolvedTransitions(segments: segments, sourceDuration: duration)
            let map = TimelineTimeMap(segments: segments, sourceDuration: duration, transitions: spans)
            return map.samples(atEditedTime: TimelineEdits.roundedTime(payload.editedTime))
        } ?? []
        let transitionKey: String? = activeTransition.map { payload in
            let quantizedProgress = Int((payload.progress * 1000.0).rounded())
            return "\(payload.incomingSectionID.uuidString)|\(payload.transition.kind.rawValue)|\(payload.transition.direction.rawValue)|\(quantizedProgress)"
        }
        let clipDuration: Double? = workspace.videoDuration > 0 ? workspace.videoDuration : nil
        // Reuse the render decision when neither its source nor its presentation changed.
        if !controlsChanged, !capture, let lastRender, lastRender.frame == workspace.frameRevision,
           lastRender.size == bounds.size, lastRender.backingScale == backingScale,
           lastRender.usesLanczos == usesLanczos, lastPan == pixelPan,
           lastRender.pictureOwner == pictureOwner, lastRender.shotPictureDelta == shotPictureDelta,
           lastRender.shotMatch == effectiveShotMatch, lastRender.referenceCompare == referenceCompare,
           lastRender.maskTrackRevision == maskTrackRevision,
           lastRender.hoverPreviewRevision == hoverPreviewRevision,
           lastRender.stabilisationSolutionRevision == stabRevision,
           lastRender.activeRetouchRevision == activeRetouchRevision,
           lastRender.retouchCompare == retouchCompare,
           (!workspace.grade.stabilisation.enabled || lastRender.sourceTime == sourceTime),
           lastRender.depthRevision == depthRevision,
           lastRender.depthOverlay == activeDepthOverlay,
           lastRender.interactiveDepth == interactiveDepthNow,
           lastRender.frameFXRevision == frameFXRevision,
           lastRender.compareMode == workspace.compareMode,
           lastRender.activeSectionCompare == sectionCompare,
           lastRender.transitionKey == transitionKey,
           lastRender.pictureReplacements == effectivePictureReplacements,
           lastRender.pictureReplacementRevision == workspace.pictureReplacementRevision,
           (!isAnimated && workspace.grade.textOverlays.isEmpty && !textHoverHost.hasActivePreview && !hasTrackedSmartMask && !hasTrackedDepthMap && !hasTimedRetouch) || lastOverlayTime == time { return }
        controlsChanged = true
        var grade = workspace.grade
        if let preview = workspace.pictureReplacementPreview {
            grade.setPictureReplacement(preview)
        }
        if !grade.pictureReplacements.isEmpty {
            grade.pictureReplacementSession = workspace.previewPictureReplacements
        }
        grade.retouchOperations += waitingRetouchOperations
        if !workspace.isVideo {
            // Render with the input the loaded still was developed for, so a RAW whose development is
            // still reloading never meets the other rendering.
            grade.input = workspace.stillInput
            grade.technicalLook = nil
        }
        let canvasView = view as? CanvasView
        if let preview = canvasView?.textInteraction.preview(in: workspace),
           let index = grade.textOverlays.firstIndex(where: { $0.id == preview.id }) {
            grade.textOverlays[index] = preview
        }
        workspace.applyHoverStyle(to: &grade)
        textHoverHost.applyHoverOverlay(
            to: &grade, page: workspace.page, hasSelection: workspace.selection != nil
        )
        grade.autoAdjustment = workspace.currentAutoAdjustment
        if workspace.cropEditing {
            grade.stabilisation.enabled = false
            grade.stabilisationSolution = nil
            grade.picture.motionBlur = 0
            grade.picture.temporalNoiseReduction = false
        }
        let exportPreviewOn = workspace.page == .export
        let exportPlan = (exportPreviewOn && workspace.exportPreviewSource == workspace.selection)
            ? workspace.exportPreviewPlan
            : nil
        var zoom = cleanExternalOutput ? 1.0 : workspace.zoom
        var pan = cleanExternalOutput ? CGSize.zero : pixelPan
        if !cleanExternalOutput, workspace.cropEditing {
            // Keep viewer zoom & pan working while cropEditing == true (`UX-030`), while showing the full canvas.
            let showsText = grade.textOverlays.contains { $0.isVisible(at: time) }
            let textFrame = workspace.cropRegion.rect
            grade.geometry = workspace.activeGeometry
            grade.crop = .original
            grade.cropRectangle = showsText && CropGeometry.isValid(textFrame) ? textFrame : nil
        }
        if let compareMode = workspace.compareMode {
            applyingGlobalCompare(mode: compareMode, to: &grade)
        } else if let sectionCompare {
            applyingSectionCompare(sectionCompare, to: &grade)
            if !workspace.isVideo, workspace.stillInput == .cameraRaw, sectionCompare == .inputProfile {
                // Keep linear RAW scene development readable without reloading the still.
                grade.input = .cameraRaw
                grade.rendering = .neutral
            }
        }
        if let exportPlan {
            grade.crop = .original
            grade.cropRectangle = exportPlan.normalizedCrop
            if workspace.isVideo, grade.stabilisation.enabled {
                grade.stabilisationSolution = workspace.exportPreviewStabilisationSolution(
                    for: exportPlan,
                    baseGrade: grade
                ) ?? grade.stabilisationSolution
            }
            zoom = 1
            pan = .zero
        }
        // At 100% and above, render the visible region from the full-resolution still rather than
        // magnifying the reduced preview, so detail and spatial filters match export. A JPEG or HEIF decodes quickly,
        // so its reduced preview is only for stepping, and the picture someone stops at always has every pixel.
        var fullResolution = false
        if activeFrameFX == nil, let still = source, workspace.stillPreviewIsReduced,
           !workspace.isRawStill || exportPlan == nil && ViewerResolution.needsFullResolution(
               canvas: grade.cropBounds(in: still.extent), previewIsReduced: true, viewport: bounds.size, zoom: zoom, pan: pan),
           let native = workspace.fullResolutionStillImage() {
            source = native
            fullResolution = true
        }
        let exportSize = exportPlan.map { CGSize(width: $0.width, height: $0.height) }
        // HLG and PQ sources show their highlights on an EDR surface, limited to the screen's current
        // headroom; SDR frames go through the viewer's viewing transform (or a still plan's).
        let viewing = ViewingTransform.viewerSetting()
        let effectiveViewing = ViewingTransform.forViewer(viewing, exportPlan: exportPlan)
        // The track and input decide the EDR surface; each frame decides whether it has HDR highlights to restore,
        // as in an HLG export: an SDR buffer in a mixed track, or an HDR buffer read as camera log, has none.
        let sourceIsHDR = isHDRVideo(input: grade.input)
            && (workspace.lastPixels.map { GradeEngine.receivesHDRInputTransform($0, input: grade.input) }
                ?? false)
        let activeReferenceCompare = exportPlan == nil ? referenceCompare : nil
        let referenceIsHDR = activeReferenceCompare?.isHighDynamicRange ?? false
        let compositeIsHDR = surface.showsHighDynamicRange(sourceIsHDR: sourceIsHDR || referenceIsHDR,
                                                           exportPlan: exportPlan)
        let screen = view.window?.screen ?? NSScreen.main
        let headroom = compositeIsHDR
            ? ViewerSurface.quantizedHeadroom(screen?.maximumExtendedDynamicRangeColorComponentValue ?? 1) : 1
        let overlays = grade.textOverlays.filter { $0.isVisible(at: time) }
        grade.textOverlays = overlays
        let tokenContext: TextTokenContext?
        if let asset = workspace.selection, overlays.contains(where: { TextTokens.containsTokens($0.content) }) {
            workspace.ensureTextTokenMetadata(for: asset)
            tokenContext = workspace.textTokenContext(for: asset)
        } else {
            tokenContext = nil
        }
        grade.textTokenContext = tokenContext
        // One placement for the frame, the text hit targets and the render key, read once per draw.
        let anchor = cleanExternalOutput ? PictureAnchor.center : workspace.pictureAnchor
        let hoverOverlayID = textHoverHost.activeOverlay?.id
        let interactiveOverlays = hoverOverlayID.map { id in overlays.filter { $0.id != id } } ?? overlays
        if let canvasView, !cleanExternalOutput {
            let allowsTextInteraction = !workspace.cropEditing && !workspace.retouchEditing && !workspace.brushEditing
                && !workspace.depthFocusOverlayActive && !workspace.depthMaskPickOverlayActive && !workspace.colourPickOverlayActive
                && !workspace.cinematicFocusOverlayActive && !(workspace.clickMaskOverlayActive && workspace.clickMaskEditing)
                && !workspace.hasInteractiveObjectBoxes
                && workspace.compareMode == nil && sectionCompare != .textLayers && activeReferenceCompare == nil
            let directTextEdit = workspace.page == .text || workspace.isEditingTextOnCanvas
            if allowsTextInteraction, (directTextEdit || !interactiveOverlays.isEmpty),
               let source, let asset = workspace.selection {
                let canvas: CGRect = if let exportSize {
                    CGRect(origin: .zero, size: exportSize)
                } else {
                    CGRect(origin: .zero, size: grade.cropBounds(in: source.extent).size)
                }
                if let fit = PictureFit(extent: canvas, in: bounds.size, zoom: zoom, pan: pan, anchor: anchor),
                   let projected = fit.projected(to: canvasView.bounds.size) {
                    canvasView.textInteraction.update(asset: asset, overlays: interactiveOverlays, canvas: canvas,
                                                      transform: projected.transform,
                                                      selected: workspace.selectedTextOverlay,
                                                      tokenContext: tokenContext,
                                                      showSelectionDecoration: directTextEdit)
                    canvasView.hoverTextTargets = TextOverlayHitTest.targets(
                        for: interactiveOverlays,
                        canvas: canvas,
                        transform: projected.transform,
                        context: tokenContext
                    )
                } else {
                    canvasView.textInteraction.clear()
                    canvasView.hoverTextTargets = []
                    canvasView.hoverDecoration.hoverOutline = nil
                }
            } else {
                canvasView.textInteraction.clear()
                canvasView.hoverTextTargets = []
                canvasView.hoverDecoration.hoverOutline = nil
            }
        }
        let maskOverlay: StyleMaskOverlay? = if !cleanExternalOutput && exportPlan == nil && workspace.compareMode == nil
            && sectionCompare != .localMasks && activeReferenceCompare == nil,
            let candidate = workspace.viewerMaskOverlay,
            !(sectionCompare == .adjustments && !candidate.isLayerMask) {
            candidate
        } else {
            nil
        }
        if retouchCompare {
            let savedAuto = grade.autoAdjustment
            grade.retouch = []
            grade.retouchOperations = []
            grade.autoAdjustment = savedAuto
        }
        let activeStabilisationWarp = source.map {
            grade.stabilisationWarp(atSourceTime: sourceTime, sourceExtent: $0.extent)
        } ?? .identity
        let depthOverlay = !cleanExternalOutput && exportPlan == nil && workspace.compareMode == nil
            && sectionCompare != .depthEffects && activeReferenceCompare == nil
            ? activeDepthOverlay : nil
        let interactiveDepth = exportPlan == nil && interactiveDepthNow
        let showFullCanvas = !cleanExternalOutput && workspace.cropEditing
        let key = RenderKey(frame: workspace.frameRevision, size: bounds.size, zoom: zoom, pan: pan,
                            profile: grade.input, rendering: grade.rendering, usesLanczos: usesLanczos,
                            autoMode: grade.autoMode,
                            auto: grade.autoAdjustment, autoBias: grade.autoBias, technical: grade.technicalLook?.id,
                            look: grade.look?.id, strength: grade.strength, crop: grade.crop,
                            area: grade.cropRectangle, customCropRatio: grade.customCropRatio,
                            showFullCanvas: showFullCanvas,
                            geometry: grade.geometry.normalized,
                            stabilisation: grade.stabilisation,
                            stabilisationSolutionRevision: stabRevision,
                            stabilisationWarp: activeStabilisationWarp,
                            sourceTime: sourceTime,
                            exportSize: exportSize,
                            exportPreservesAlpha: exportPlan?.preservesAlpha,
                            exportJPEGBackground: exportPlan?.jpegBackground,
                            exportFill: exportPlan?.fill, exportMatteWidth: exportPlan?.matteWidth,
                            exportMatteColor: exportPlan?.matteColor, exportFillColor: exportPlan?.fillColor,
                            picture: grade.picture,
                            pictureOwner: pictureOwner,
                            shotPictureDelta: grade.shotGrades.pictureDelta(for: pictureOwner),
                            shotMatch: grade.effectiveShotMatch(for: pictureOwner),
                            retouch: grade.retouch,
                            retouchOperations: grade.retouchOperations,
                            activeRetouchOperation: activeRetouchOperation,
                            activeRetouchRevision: activeRetouchRevision,
                            retouchCompare: retouchCompare,
                            layers: grade.styleLayers, layerLooks: grade.styleLayers.map { layer in
                                layer.styleKey.flatMap { grade.layerStyles[$0]?.id }
                            }, mattes: grade.smartMattes, maskOverlay: maskOverlay,
                            maskTrackRevision: maskTrackRevision,
                            hoverPreviewRevision: hoverPreviewRevision,
                            trackedMaskTime: hasTrackedSmartMask ? time : nil,
                            depthMapKey: grade.depthMap?.key,
                            depthRevision: depthRevision,
                            depthOverlay: depthOverlay,
                            interactiveDepth: interactiveDepth,
                            trackedDepthTime: hasTrackedDepthMap ? time : nil,
                            overlays: overlays, textTokenContext: tokenContext,
                            clipMotion: grade.clipMotion,
                            videoFX: grade.videoFX,
                            pictureReplacements: grade.pictureReplacements,
                            pictureReplacementRevision: workspace.pictureReplacementRevision,
                            animatedTime: isAnimated ? time : nil,
                            transitionKey: transitionKey,
                            clipDuration: clipDuration,
                            fullResolution: fullResolution,
                            viewing: effectiveViewing, highDynamicRange: compositeIsHDR, headroom: headroom,
                            anchor: anchor, backingScale: backingScale,
                            referenceCompare: activeReferenceCompare,
                            frameFXRevision: frameFXRevision,
                            compareMode: workspace.compareMode,
                            activeSectionCompare: sectionCompare)
        lastOverlayTime = time
        lastPan = pixelPan
        if requestedFrame != key {
            requestedFrame = key
            renderVersion.withLock { $0.request &+= 1 }
            gpuFailures.withLock { $0.requested() }
        }
        guard key != lastRender || capture else {
            controlsChanged = false
            return
        }
        // Acquiring a Metal drawable can block the main thread when the GPU is backed up.
        // While paused, request another draw if the render queue is full.
        guard frameSlots.wait(timeout: .now()) == .success else {
            outcome = "backpressure"
            if let started, started >= profileLastSample + 250_000_000 {
                profileLastSample = started
                sampleTrace = logicalTrace ?? started
            }
            if drawsOnDemand, retryDraw == nil {
                retryDraw = Task { [weak self, weak view] in
                    try? await Task.sleep(for: .milliseconds(16))
                    guard !Task.isCancelled else { return }
                    self?.retryDraw = nil
                    view?.needsDisplay = true
                }
            }
            return
        }
        guard let layer = view.layer as? CAMetalLayer, let commands = queue.makeCommandBuffer() else {
            outcome = "no drawable"
            frameSlots.signal()
            return
        }
        let submission = Submission(layer: layer, commands: commands, pixelFormat: view.colorPixelFormat,
                                    surface: surface)
        var renderGrade = workspace.showingTimelineGap ? workspace.gapGrade(from: grade) : grade
        let savedRenderAuto = renderGrade.autoAdjustment
        let incrementalRetouch: (fingerprint: String, spots: [RetouchSpot], completed: [RetouchOperation], active: RetouchOperation)?
        if let activeRetouchOperation, !workspace.showingTimelineGap, exportPlan == nil {
            let canUseBakeCache = !sourceIsHDR && renderGrade.input != .cameraRaw && !renderGrade.input.isLog
                && (!renderGrade.retouch.isEmpty || !renderGrade.retouchOperations.isEmpty)
            if canUseBakeCache, let asset = workspace.selection {
                let sourceTimeMs = sourceTime.flatMap { $0.isNumeric ? Int64(($0.seconds * 1000.0).rounded()) : nil } ?? -1
                let fp = "\(asset.path)#\(workspace.frameRevision)#\(fullResolution ? 1 : 0)#\(renderGrade.input.rawValue)#\(sourceTimeMs)"
                incrementalRetouch = (fp, renderGrade.retouch, renderGrade.retouchOperations, activeRetouchOperation)
                renderGrade.retouch = []
                renderGrade.retouchOperations = []
                renderGrade.autoAdjustment = savedRenderAuto
            } else {
                incrementalRetouch = nil
                if renderGrade.retouchOperations.count < RetouchOperation.maximumCount {
                    renderGrade.retouchOperations.append(activeRetouchOperation)
                    renderGrade.autoAdjustment = savedRenderAuto
                }
            }
        } else {
            incrementalRetouch = nil
        }
        let frame = ViewerRenderFrame(source: source,
                                      grade: renderGrade,
                                      time: time, bounds: bounds, zoom: zoom, pan: pan,
                                      usesLanczos: usesLanczos, exportPlan: exportPlan,
                                      showFullCanvas: showFullCanvas,
                                      sourceScale: workspace.isVideo || fullResolution ? 1 : workspace.stillSourceScale,
                                      pictureAnchor: anchor,
                                      pictureOwner: pictureOwner,
                                      backingScale: backingScale,
                                      maskOverlay: maskOverlay,
                                      sourceTime: workspace.showingTimelineGap ? .invalid : sourceTime,
                                      depthOverlay: depthOverlay,
                                      interactiveDepth: interactiveDepth,
                                      sourceIsHDR: workspace.showingTimelineGap ? false : sourceIsHDR,
                                      skipSpatialNoiseReduction: skipSpatialDenoise)
        let frameCompare = key.referenceCompare
        let transitionGeometry = workspace.videoGeometry
        let transitionOrientation = workspace.orientation
        let version = renderVersion.withLock { $0 }
        let captureHandler: (@Sendable (CGImage?) -> Void)?
        if capture, source != nil {
            captureHandler = { [weak workspace, weak view, renderVersion] snapshot in
                Task { @MainActor in
                    guard renderVersion.withLock({ $0.source == version.source }) else { return }
                    workspace?.recordCaptureWindow(view?.window, image: snapshot)
                }
            }
        } else {
            captureHandler = nil
        }
        let capturePixels = captureHandler != nil && workspace.needsContentSnapshot
        let firstPicture: (@Sendable () -> Void)?
        if prewarm == nil, source != nil, !cleanExternalOutput {
            firstPicture = { [weak self] in
                Task { @MainActor in self?.prewarmKernels() }
            }
        } else {
            firstPicture = nil
        }
        let queuedAt: UInt64?
        if let started, newTrace || started >= profileLastSample + 250_000_000 {
            profileLastSample = started
            sampleTrace = newTrace ? logicalTrace : started
            queuedAt = DispatchTime.now().uptimeNanoseconds
            profileLastTrace = logicalTrace
            profile?.record("viewer.queued", trace: sampleTrace, page: page, counts: [
                "width": Int(bounds.width), "height": Int(bounds.height),
                "layers": grade.styleLayers.count, "overlays": overlays.count,
            ])
        } else {
            queuedAt = nil
        }
        outcome = "queued"
        let trace = sampleTrace
        // Forget this frame so the next draw renders it again, unless a newer frame has been submitted since.
        // Slot accounting is separate: each submission returns its slot exactly once, wherever it ends.
        let invalidate: @Sendable (_ gpuFailure: Bool, _ superseded: Bool) -> Void = {
            [weak self, weak view, gpuFailures] gpuFailure, superseded in
            Task { @MainActor in
                guard let self else { return }
                let latest = self.lastSubmittedVersion == version
                if gpuFailure {
                    guard gpuFailures.withLock({ $0.failed(isLatest: latest) }) else { return }
                } else {
                    guard latest else { return }
                }
                self.lastRender = nil
                self.controlsChanged = true
                if trace != nil, self.profileLastTrace == logicalTrace { self.profileLastTrace = nil }
                guard self.drawsOnDemand, let view else { return }
                // The newest frame found no free slot, and one is free now: draw it without waiting for a refresh.
                if superseded, view.window != nil { view.draw() } else { view.needsDisplay = true }
            }
        }
        let discard: @Sendable (_ superseded: Bool) -> Void = { [frameSlots] superseded in
            frameSlots.signal()
            invalidate(false, superseded)
        }
        // A preview can rasterize brush masks and compile Core Image kernels on the CPU.
        // Keep that work off the UI thread, and cap the number of queued frames with frameSlots.
        renderQueue.async { [engine, frameSlots, renderVersion, gpuFailures] in
            autoreleasepool {
                // During playback or a scrub, skip queued frames once a newer one is available.
                guard renderVersion.withLock({ $0 == version }) else {
                    if trace != nil { profile?.record("viewer.discard", trace: trace, since: queuedAt, outcome: "superseded") }
                    discard(true)
                    return
                }
                let commands = submission.commands
                let graphStart = trace.map { _ in DispatchTime.now().uptimeNanoseconds }
                if trace != nil { profile?.record("viewer.queue", trace: trace, since: queuedAt, page: page) }
                let effectiveFrame: ViewerRenderFrame
                if let inc = incrementalRetouch, let baseSource = frame.source {
                    let baked = RetouchBakeCache.shared.renderWithActiveOperation(
                        source: baseSource,
                        sourceFingerprint: inc.fingerprint,
                        spots: inc.spots,
                        completedOperations: inc.completed,
                        activeOperation: inc.active,
                        at: frame.time,
                        engine: engine
                    )
                    effectiveFrame = ViewerRenderFrame(
                        source: baked,
                        grade: frame.grade,
                        time: frame.time,
                        bounds: frame.bounds,
                        zoom: frame.zoom,
                        pan: frame.pan,
                        usesLanczos: frame.usesLanczos,
                        exportPlan: frame.exportPlan,
                        showFullCanvas: frame.showFullCanvas,
                        sourceScale: frame.sourceScale,
                        pictureAnchor: frame.pictureAnchor,
                        pictureOwner: frame.pictureOwner,
                        backingScale: frame.backingScale,
                        maskOverlay: frame.maskOverlay,
                        sourceTime: frame.sourceTime,
                        depthOverlay: frame.depthOverlay,
                        interactiveDepth: frame.interactiveDepth,
                        sourceIsHDR: frame.sourceIsHDR,
                        skipSpatialNoiseReduction: frame.skipSpatialNoiseReduction
                    )
                } else {
                    effectiveFrame = frame
                }
                let output: ViewerOutput
                let snapshot: CGImage?
                if let frameCompare, effectiveFrame.exportPlan == nil {
                    output = ViewerReferenceCompare.output(
                        frame: effectiveFrame,
                        compare: frameCompare,
                        liveIsHDR: sourceIsHDR,
                        surface: submission.surface,
                        headroom: headroom,
                        viewing: viewing,
                        compositeIsHDR: compositeIsHDR,
                        engine: engine
                    )
                    guard renderVersion.withLock({ $0.source == version.source }) else {
                        if trace != nil { profile?.record("viewer.discard", trace: trace, since: queuedAt, outcome: "source changed") }
                        discard(false)
                        return
                    }
                    if trace != nil { profile?.record("viewer.graph", trace: trace, since: graphStart, page: page) }
                    snapshot = capturePixels
                        ? engine.context.createCGImage(
                            ViewerReferenceCompare.image(frame: effectiveFrame, compare: frameCompare, engine: engine),
                            from: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB
                        )
                        : nil
                } else {
                    let display: CIImage
                    if effectiveFrame.exportPlan == nil {
                        display = Self.renderStageImage(
                            frame: effectiveFrame,
                            transition: activeTransition,
                            transitionSamples: transitionSamples,
                            videoGeometry: transitionGeometry,
                            orientation: transitionOrientation,
                            clipDuration: clipDuration,
                            using: engine
                        )
                    } else {
                        display = effectiveFrame.image(using: engine)
                    }
                    guard renderVersion.withLock({ $0.source == version.source }) else {
                        if trace != nil { profile?.record("viewer.discard", trace: trace, since: queuedAt, outcome: "source changed") }
                        discard(false)
                        return
                    }
                    if trace != nil { profile?.record("viewer.graph", trace: trace, since: graphStart, page: page) }
                    snapshot = capturePixels
                        ? engine.context.createCGImage(display, from: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB)
                        : nil
                    output = submission.surface.output(display, sourceIsHDR: sourceIsHDR,
                                                       exportPlan: effectiveFrame.exportPlan, headroom: headroom,
                                                       viewing: viewing)
                }
                let encodeStart = trace.map { _ in DispatchTime.now().uptimeNanoseconds }
                let target = LazyDrawable(layer: submission.layer, size: bounds.size,
                                          pixelFormat: submission.pixelFormat)
                let destination = CIRenderDestination(width: Int(bounds.width), height: Int(bounds.height),
                                                      pixelFormat: submission.pixelFormat, commandBuffer: commands,
                                                      mtlTextureProvider: { target.texture() })
                destination.colorSpace = output.colorSpace
                destination.isClamped = output.isClamped
                destination.isDithered = output.isDithered
                let encoded = (try? engine.context.startTask(toRender: output.image, from: bounds, to: destination,
                                                              at: .zero)) != nil
                if trace != nil { profile?.record("viewer.encode", trace: trace, since: encodeStart, page: page) }
                guard encoded, let drawable = target.drawable else {
                    if trace != nil {
                        profile?.record("viewer.discard", trace: trace, since: queuedAt,
                                        outcome: encoded ? "no drawable" : "encode failed")
                    }
                    discard(false)
                    return
                }
                if renderVersion.withLock({ $0.source == version.source }) {
                    if let trace {
                        drawable.addPresentedHandler { _ in
                            let start = newTrace ? logicalTrace : queuedAt
                            profile?.record("viewer.presented", trace: trace, since: start, page: page)
                        }
                    }
                    commands.present(drawable)
                }
                let committedAt = trace.map { _ in DispatchTime.now().uptimeNanoseconds }
                commands.addCompletedHandler { [gpuFailures] buffer in
                    frameSlots.signal()
                    // A failed command buffer presented nothing new, but the frame was already recorded as drawn.
                    // Redraw it if it is still the latest, a bounded number of times.
                    if buffer.status == .completed {
                        gpuFailures.withLock { $0.completed() }
                    } else {
                        invalidate(true, false)
                    }
                    if trace != nil {
                        let gpuTime = max(0, buffer.gpuEndTime - buffer.gpuStartTime)
                        profile?.record("viewer.complete", trace: trace, since: committedAt, page: page,
                                        outcome: buffer.status == .completed ? "completed" : "failed",
                                        counts: ["gpuMicroseconds": Int(gpuTime * 1_000_000)])
                    }
                    if buffer.status == .completed {
                        captureHandler?(snapshot)
                        firstPicture?()
                    }
                }
                commands.commit()
            }
        }
        controlsChanged = false
        lastRender = key
        lastSubmittedVersion = version
    }

    /// Renders a stage frame directly through `GradeEngine`, handling dual-branch live transitions
    /// (`TransitionFramePayload`) and forwarding `clipDuration` for animated text / Video FX envelopes.
    private nonisolated static func renderStageImage(
        frame: ViewerRenderFrame,
        transition: TransitionFramePayload?,
        transitionSamples: [TimelineTimeSample],
        videoGeometry: VideoFrameGeometry?,
        orientation: CGAffineTransform,
        clipDuration: Double?,
        using engine: GradeEngine
    ) -> CIImage {
        let graded: CIImage
        if let payload = transition {
            let input = frame.grade.input
            let outgoingImage = videoGeometry.map { $0.present(payload.outgoingPixelBuffer, using: engine, input: input) }
                ?? engine.videoFrame(payload.outgoingPixelBuffer, orientation: orientation, input: input)
            let incomingImage = videoGeometry.map { $0.present(payload.incomingPixelBuffer, using: engine, input: input) }
                ?? engine.videoFrame(payload.incomingPixelBuffer, orientation: orientation, input: input)
            graded = engine.renderTransition(
                outgoing: outgoingImage,
                incoming: incomingImage,
                outgoingOwner: payload.outgoingSectionID,
                incomingOwner: payload.incomingSectionID,
                outgoingSourceTime: transitionSamples.first { $0.segmentID == payload.outgoingSectionID }?.sourceTime ?? frame.sourceTime,
                incomingSourceTime: transitionSamples.first { $0.segmentID == payload.incomingSectionID }?.sourceTime ?? frame.sourceTime,
                transition: payload.transition,
                progress: payload.progress,
                with: frame.grade,
                at: frame.time ?? payload.editedTime,
                includeText: true,
                showFullCanvas: frame.showFullCanvas,
                sourceScale: frame.sourceScale,
                sourceIsHDR: frame.sourceIsHDR,
                skipSpatialNoiseReduction: frame.skipSpatialNoiseReduction,
                clipDuration: clipDuration
            )
        } else if let source = frame.source {
            graded = engine.render(
                source,
                with: frame.grade,
                at: frame.time,
                showFullCanvas: frame.showFullCanvas,
                sourceScale: frame.sourceScale,
                pictureOwner: frame.pictureOwner,
                maskOverlay: frame.maskOverlay,
                sourceTime: frame.sourceTime,
                depthOverlay: frame.depthOverlay,
                interactiveDepth: frame.interactiveDepth,
                sourceIsHDR: frame.sourceIsHDR,
                skipSpatialNoiseReduction: frame.skipSpatialNoiseReduction,
                clipDuration: clipDuration
            )
        } else {
            return CIImage(color: .black).cropped(to: frame.bounds)
        }
        guard frame.usesLanczos,
              let fit = PictureFit(extent: graded.extent, in: frame.bounds.size, zoom: frame.zoom, pan: frame.pan,
                                   anchor: frame.pictureAnchor),
              fit.scaleX < 1 || fit.scaleY < 1 else {
            return engine.viewport(graded, size: frame.bounds.size, zoom: frame.zoom, pan: frame.pan,
                                   anchor: frame.pictureAnchor)
        }
        let rasterBounds = CGRect(origin: .zero, size: fit.viewSize)
        let scaled = PreviewMedia.downscale(graded, scaleX: fit.scaleX, scaleY: fit.scaleY,
                                            targetSize: fit.frame.size)
        let positioned = scaled.transformed(by: CGAffineTransform(translationX: fit.frame.minX, y: fit.frame.minY))
        return positioned.composited(over: CIImage(color: .black).cropped(to: rasterBounds)).cropped(to: rasterBounds)
    }
}

private extension ViewerSurface.Depth {
    var metalPixelFormat: MTLPixelFormat {
        switch self {
        case .float16: .rgba16Float
        case .tenBit: .bgr10a2Unorm
        case .eightBit: .bgra8Unorm
        }
    }
}

/// Preview-only SwiftUI hairline legends for Export and Batch export previews (`UX-107`).
/// Draws a subtle hairline along the cropped picture edge (`Your crop <ratio>`) and labels the
/// padded margin (`Fill`) whenever `exportPreviewContentRect` is inset from `plan.width × plan.height`.
/// Strictly SwiftUI overlay chrome — never renders into exports or Save Frame.
struct ExportFramingLegendOverlay: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        _ = settings.expandedSections
        return GeometryReader { proxy in
            if let layout = legendLayout(in: proxy.size) {
                Canvas { context, canvasSize in
                    draw(layout: layout, in: &context, canvasSize: canvasSize)
                }
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct LegendLayout {
        let frame: CGRect
        let cropRect: CGRect
        let cropLabel: String
    }

    private func legendLayout(in pointSize: CGSize) -> LegendLayout? {
        guard workspace.page == .export,
              workspace.selection != nil,
              workspace.exportPreviewSource == workspace.selection,
              let plan = workspace.exportPreviewPlan,
              let contentRect = workspace.exportPreviewContentRect,
              plan.width > 0, plan.height > 0,
              pointSize.width > 0, pointSize.height > 0 else { return nil }

        let planWidth = CGFloat(plan.width)
        let planHeight = CGFloat(plan.height)
        let tolerance: CGFloat = 1.5
        let isInset = contentRect.minX > tolerance
            || contentRect.minY > tolerance
            || (planWidth - contentRect.maxX) > tolerance
            || (planHeight - contentRect.maxY) > tolerance
        guard isInset else { return nil }

        let drawable = workspace.viewerMetrics.resolvedDrawableSize(for: pointSize, displayScale: displayScale)
        guard let fit = PictureFit(
            extent: CGRect(x: 0, y: 0, width: planWidth, height: planHeight),
            in: drawable,
            zoom: 1,
            pan: .zero,
            anchor: workspace.pictureAnchor
        ),
            let projected = fit.projected(to: pointSize) else { return nil }

        let frame = projected.flippedFrame
        guard frame.width > 4, frame.height > 4 else { return nil }

        let scaleX = frame.width / planWidth
        let scaleY = frame.height / planHeight
        // `contentRect` uses a bottom-left origin; convert to SwiftUI's top-left coordinates.
        let cropRect = CGRect(
            x: frame.minX + contentRect.minX * scaleX,
            y: frame.minY + (planHeight - contentRect.maxY) * scaleY,
            width: contentRect.width * scaleX,
            height: contentRect.height * scaleY
        )
        let cropLabel: String = if let ratio = workspace.currentCommittedCropLabel {
            "Your crop \(ratio)"
        } else {
            "Your crop"
        }
        return LegendLayout(frame: frame, cropRect: cropRect, cropLabel: cropLabel)
    }

    private func draw(layout: LegendLayout, in context: inout GraphicsContext, canvasSize: CGSize) {
        let visibleBounds = CGRect(origin: .zero, size: canvasSize)
        let frame = layout.frame
        let cropRect = layout.cropRect
        guard cropRect.width > 4, cropRect.height > 4 else { return }

        // Subtle dashed hairline along the cropped picture edge separating picture from padded fill.
        let outlinePath = Path(cropRect.insetBy(dx: 0.5, dy: 0.5))
        context.stroke(
            outlinePath,
            with: .color(Color.black.opacity(0.45)),
            style: StrokeStyle(lineWidth: 2.0, dash: [4, 3])
        )
        context.stroke(
            outlinePath,
            with: .color(Color.white.opacity(0.65)),
            style: StrokeStyle(lineWidth: 1.0, dash: [4, 3])
        )

        // Legend 1: `Your crop <ratio>` anchored cleanly along the cropped picture's lower-leading edge
        // so it never collides with the top-centre passive stage pill.
        let cropPillSize = measurePill(layout.cropLabel, in: &context)
        if cropRect.width >= cropPillSize.width + 12, cropRect.height >= cropPillSize.height + 12 {
            let x = max(visibleBounds.minX + 6, cropRect.minX + 8)
            let y = min(visibleBounds.maxY - cropPillSize.height - 6, cropRect.maxY - cropPillSize.height - 8)
            let pillRect = CGRect(origin: CGPoint(x: x, y: max(cropRect.minY + 6, y)), size: cropPillSize)
            drawPill(layout.cropLabel, in: pillRect, context: &context)
        }

        // Legend 2: `Fill` placed inside the largest padded margin around `cropRect`.
        let fillPillSize = measurePill("Fill", in: &context)
        let margins: [CGRect] = [
            CGRect(x: cropRect.maxX, y: frame.minY, width: max(0, frame.maxX - cropRect.maxX), height: frame.height),
            CGRect(x: frame.minX, y: cropRect.maxY, width: frame.width, height: max(0, frame.maxY - cropRect.maxY)),
            CGRect(x: frame.minX, y: frame.minY, width: max(0, cropRect.minX - frame.minX), height: frame.height),
            CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: max(0, cropRect.minY - frame.minY)),
        ]
        if let bestMargin = margins
            .filter({ $0.width >= fillPillSize.width + 6 && $0.height >= fillPillSize.height + 6 })
            .max(by: { ($0.width * $0.height) < ($1.width * $1.height) }) {
            let isSideMargin = bestMargin.height > bestMargin.width * 1.5
            let pillX = bestMargin.midX - fillPillSize.width / 2
            let pillY = isSideMargin
                ? min(bestMargin.maxY - fillPillSize.height - 8, max(bestMargin.minY + 8, cropRect.maxY - fillPillSize.height - 8))
                : bestMargin.midY - fillPillSize.height / 2
            let clampedX = min(visibleBounds.maxX - fillPillSize.width - 4, max(visibleBounds.minX + 4, pillX))
            let clampedY = min(visibleBounds.maxY - fillPillSize.height - 4, max(visibleBounds.minY + 4, pillY))
            drawPill("Fill", in: CGRect(origin: CGPoint(x: clampedX, y: clampedY), size: fillPillSize), context: &context)
        }
    }

    private func measurePill(_ text: String, in context: inout GraphicsContext) -> CGSize {
        let resolved = context.resolve(
            Text(text)
                .font(LuttyTheme.microFont.weight(.medium))
                .foregroundColor(.white.opacity(0.92))
        )
        let measured = resolved.measure(in: CGSize(width: 240, height: 24))
        return CGSize(width: ceil(measured.width) + 12, height: max(18, ceil(measured.height) + 4))
    }

    private func drawPill(_ text: String, in rect: CGRect, context: inout GraphicsContext) {
        let resolved = context.resolve(
            Text(text)
                .font(LuttyTheme.microFont.weight(.medium))
                .foregroundColor(.white.opacity(0.92))
        )
        let capsule = Path(roundedRect: rect, cornerRadius: rect.height / 2)
        context.fill(capsule, with: .color(Color.black.opacity(0.60)))
        context.stroke(capsule, with: .color(Color.white.opacity(0.24)), lineWidth: 0.75)
        context.draw(resolved, at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
    }
}

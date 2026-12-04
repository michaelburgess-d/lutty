import AppKit
import Combine
import CoreImage
import LuttyCore
import MetalKit
import SwiftUI
import os

struct Viewer: NSViewRepresentable {
    @ObservedObject var workspace: Workspace

    func makeCoordinator() -> Renderer { Renderer(workspace: workspace) }

    func makeNSView(context: Context) -> CanvasView {
        let view = CanvasView(frame: .zero, device: context.coordinator.device)
        view.renderer = context.coordinator
        view.delegate = context.coordinator
        context.coordinator.view = view
        view.framebufferOnly = false
        view.colorPixelFormat = .bgra8Unorm
        view.colorspace = GradeEngine.sRGB
        view.preferredFramesPerSecond = 60
        context.coordinator.updateDrawing(in: view)
        let decoration = view.textInteraction.decoration
        decoration.frame = view.bounds
        decoration.autoresizingMask = [.width, .height]
        decoration.outlineChanged = { [weak view] in
            guard let view else { return }
            view.window?.invalidateCursorRects(for: view)
        }
        view.addSubview(decoration)
        return view
    }

    func updateNSView(_ view: CanvasView, context: Context) {
        _ = workspace.activeGeometry // Observe draft-only geometry while the canvas is open.
        _ = workspace.cropRegion.rect // Text is laid out in the draft crop while the whole canvas is shown.
        context.coordinator.updateDrawing(in: view)
    }

    static func dismantleNSView(_ view: CanvasView, coordinator: Renderer) {
        view.cancelPreviewClick()
        view.closeTextAdjustments()
    }
}

final class CanvasView: MTKView {
    weak var renderer: Renderer?
    let textInteraction = TextCanvasInteraction()
    private var speedScrollDistance = 0.0
    private var previewPress: (location: CGPoint, source: URL)?
    private var pendingPreviewClick: Task<Void, Never>?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if let workspace = renderer?.workspace, workspace.page == .media {
            previewPress = nil
            if event.clickCount >= 2 {
                cancelPreviewClick()
                if event.clickCount == 2 { workspace.doubleClickPreview() }
            } else if let source = workspace.selection, workspace.isVideo {
                previewPress = (event.locationInWindow, source)
            }
            return
        }
        if let workspace = renderer?.workspace,
           textInteraction.begin(at: textPoint(for: event), clickCount: event.clickCount, workspace: workspace) {
            window?.makeFirstResponder(self)
            redrawText()
        } else {
            super.mouseDown(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        if let workspace = renderer?.workspace, workspace.page == .media {
            let press = previewPress
            previewPress = nil
            guard let press, workspace.selection == press.source,
                  bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            cancelPreviewClick()
            pendingPreviewClick = Task { [weak self, weak workspace] in
                try? await Task.sleep(for: .seconds(NSEvent.doubleClickInterval))
                guard !Task.isCancelled, let self else { return }
                pendingPreviewClick = nil
                guard let workspace, workspace.page == .media, workspace.selection == press.source else { return }
                workspace.togglePlayback()
            }
            return
        }
        if let workspace = renderer?.workspace,
           textInteraction.end(at: textPoint(for: event), shift: event.modifierFlags.contains(.shift),
                               workspace: workspace) {
            redrawText()
        } else {
            super.mouseUp(with: event)
        }
    }

    func cancelPreviewClick() {
        pendingPreviewClick?.cancel()
        pendingPreviewClick = nil
    }

    /// Right-click or Control-click on text in the Text tab opens the same menu as its Text Layers row.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let workspace = renderer?.workspace,
              let target = textInteraction.contextTarget(at: textPoint(for: event), workspace: workspace) else {
            return super.menu(for: event)
        }
        redrawText()
        let anchor = target.bounds
        return TextOverlayMenu(workspace: workspace, overlayID: target.id) { [weak self] in
            self?.showTextAdjustments(for: target.id, at: anchor)
        }.nsMenu()
    }

    private var textAdjustmentPopover: NSPopover?

    func showTextAdjustments(for id: UUID, at bounds: CGRect) {
        guard let workspace = renderer?.workspace else { return }
        textAdjustmentPopover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: TextOverlayEditor(workspace: workspace, overlayID: id))
        // Text frames use a bottom-left origin; convert if this view is ever flipped.
        let frame = isFlipped ? CGRect(x: bounds.minX, y: self.bounds.height - bounds.maxY,
                                       width: bounds.width, height: bounds.height) : bounds
        let anchor = frame.intersection(self.bounds)
        popover.show(relativeTo: anchor.isNull || anchor.isEmpty ? CGRect(x: self.bounds.midX, y: self.bounds.midY, width: 1, height: 1) : anchor,
                     of: self, preferredEdge: .maxX)
        textAdjustmentPopover = popover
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

    private func redrawText() {
        renderer?.updateDrawing(in: self)
    }

    override func magnify(with event: NSEvent) {
        if let workspace = renderer?.workspace, !workspace.cropEditing {
            workspace.zoom = min(8, max(1, workspace.zoom * (1 + event.magnification)))
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let workspace = renderer?.workspace else { return }
        if event.modifierFlags.contains(.command) {
            if !workspace.cropEditing {
                workspace.zoom = min(8, max(1, workspace.zoom * exp(event.scrollingDeltaY / 150)))
            }
        } else if workspace.isVideo, abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
            handleSpeedScroll(event, workspace: workspace)
        } else if !workspace.cropEditing, workspace.zoom > 1, event.hasPreciseScrollingDeltas {
            let scale = window?.backingScaleFactor ?? 1
            workspace.pan.width += event.scrollingDeltaX * scale
            workspace.pan.height -= event.scrollingDeltaY * scale
            needsDisplay = true
        }
    }

    private func handleSpeedScroll(_ event: NSEvent, workspace: Workspace) {
        guard event.momentumPhase.isEmpty else { return }
        if event.phase == .began { speedScrollDistance = 0 }
        let delta = Double(event.scrollingDeltaY)
        if event.hasPreciseScrollingDeltas {
            if (speedScrollDistance > 0 && delta < 0) || (speedScrollDistance < 0 && delta > 0) {
                speedScrollDistance = 0
            }
            speedScrollDistance += delta
            let step = Int(speedScrollDistance / 32)
            if step != 0 {
                workspace.changePreviewSpeed(by: step)
                speedScrollDistance -= Double(step) * 32
            }
        } else if delta != 0 {
            workspace.changePreviewSpeed(by: delta > 0 ? 1 : -1)
        }
        if event.phase == .ended || event.phase == .cancelled { speedScrollDistance = 0 }
    }

    override func mouseDragged(with event: NSEvent) {
        if let press = previewPress,
           hypot(press.location.x - event.locationInWindow.x, press.location.y - event.locationInWindow.y) > 4 {
            previewPress = nil
        }
        if textInteraction.move(to: textPoint(for: event), shift: event.modifierFlags.contains(.shift)) {
            redrawText()
            return
        }
        guard let workspace = renderer?.workspace, !workspace.cropEditing, workspace.zoom > 1 else { return }
        let scale = window?.backingScaleFactor ?? 1
        workspace.pan.width += event.deltaX * scale
        workspace.pan.height -= event.deltaY * scale
        needsDisplay = true
    }
}

@MainActor
final class Renderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let engine: GradeEngine
    unowned let workspace: Workspace

    fileprivate weak var view: MTKView?
    private var controlsChanged = true
    private var lastPan = CGSize.zero
    private var lastOverlayTime: Double?
    private var lastRender: RenderKey?
    private var requestedFrame: RenderKey?
    private var lastSubmittedVersion: RenderVersion?
    private let frameSlots = DispatchSemaphore(value: 2)
    private let renderQueue = DispatchQueue(label: "Lutty.Viewer.Render", qos: .userInitiated)
    private let renderVersion = OSAllocatedUnfairLock(initialState: RenderVersion())
    private var sourceChange: AnyCancellable?
    private var redrawRequest: AnyCancellable?
    private var retryDraw: Task<Void, Never>?
    private var profileLastTrace: UInt64?
    private var profileLastSample: UInt64 = 0

    private struct RenderVersion: Equatable, Sendable {
        var source = 0
        var request = 0
    }

    // Metal acquires the drawable during the view's draw callback. The worker owns
    // encoding and submitting its command buffer after that handoff.
    private struct Submission: @unchecked Sendable {
        let drawable: CAMetalDrawable
        let commands: MTLCommandBuffer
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
        let technical: UUID?
        let look: UUID?
        let strength: Double
        let crop: FrameCrop
        let area: CGRect?
        let customCropRatio: Double?
        let showFullCanvas: Bool
        let geometry: PictureGeometry
        let exportSize: CGSize?
        let exportPreservesAlpha: Bool?
        let exportJPEGBackground: String?
        let exportFill: ProductionExport.FillMode?
        let exportMatteWidth: Double?
        let exportMatteColor: String?
        let picture: PictureAdjustments
        let layers: [StyleLayerDecision]
        let layerLooks: [UUID?]
        let overlays: [TextOverlay]
    }

    init(workspace: Workspace) {
        device = MTLCreateSystemDefaultDevice()!
        queue = device.makeCommandQueue()!
        engine = GradeEngine(context: CIContext(mtlCommandQueue: queue, options: GradeEngine.contextOptions))
        self.workspace = workspace
        super.init()
        sourceChange = workspace.$selection.removeDuplicates().dropFirst().sink { [renderVersion] _ in
            renderVersion.withLock { $0.source &+= 1 }
        }
        redrawRequest = workspace.viewerRedraw.sink { [weak self] in
            guard let self, let view = self.view else { return }
            self.updateDrawing(in: view)
        }
    }

    fileprivate func updateDrawing(in view: MTKView) {
        controlsChanged = true
        let onDemand = !workspace.viewerPlaysContinuously
        if view.isPaused != onDemand {
            view.enableSetNeedsDisplay = onDemand
            view.isPaused = onDemand
        }
        if onDemand { view.needsDisplay = true }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        workspace.viewportSize = size
        view.needsDisplay = true
    }

    func draw(in view: MTKView) {
        let profile = LuttyProfiler.active
        let started = profile.map { _ in DispatchTime.now().uptimeNanoseconds }
        let bounds = CGRect(origin: .zero, size: view.drawableSize)
        guard bounds.width > 0, bounds.height > 0 else { return }
        let source = workspace.frame(using: engine)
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
        let capture = workspace.awaitingCapture
        let time = workspace.overlayTime
        // Reuse the render decision when neither its source nor its presentation changed.
        if !controlsChanged, !capture, let lastRender, lastRender.frame == workspace.frameRevision,
           lastRender.size == bounds.size, lastRender.usesLanczos == usesLanczos, lastPan == workspace.pan,
           workspace.grade.textOverlays.isEmpty || lastOverlayTime == time { return }
        controlsChanged = true
        var grade = workspace.grade
        if !workspace.isVideo {
            grade.input = .display
            grade.technicalLook = nil
        }
        let canvasView = view as? CanvasView
        if let preview = canvasView?.textInteraction.preview(in: workspace),
           let index = grade.textOverlays.firstIndex(where: { $0.id == preview.id }) {
            grade.textOverlays[index] = preview
        }
        workspace.applyHoverStyle(to: &grade)
        if workspace.compareMode != nil {
            grade.look = nil
            grade.styleLayers = []
        }
        grade.autoAdjustment = workspace.compareMode == "normalized" ? nil : workspace.currentAutoAdjustment
        let exportPlan = workspace.page == .export ? workspace.exportPreviewPlan : nil
        var zoom = workspace.zoom
        var pan = workspace.pan
        if workspace.cropEditing || workspace.brushEditing {
            // The rectangle only places text in the frame it will be delivered in; the whole canvas is still shown.
            // Without visible text it stays nil, so moving the crop does not re-render the picture.
            let showsText = grade.textOverlays.contains { $0.isVisible(at: time) }
            let textFrame = workspace.cropEditing ? workspace.cropRegion.rect : workspace.grade.normalizedCrop(for: workspace.sourceSize)
            if workspace.cropEditing { grade.geometry = workspace.activeGeometry }
            grade.crop = .original
            grade.cropRectangle = showsText && CropGeometry.isValid(textFrame) ? textFrame : nil
            zoom = 1
            pan = .zero
        }
        if let exportPlan {
            grade.cropRectangle = exportPlan.normalizedCrop
            zoom = 1
            pan = .zero
        }
        let exportSize = exportPlan.map { CGSize(width: $0.width, height: $0.height) }
        let overlays = grade.textOverlays.filter { $0.isVisible(at: time) }
        grade.textOverlays = overlays
        if let canvasView {
            if workspace.page == .text, let source, let asset = workspace.selection {
                let canvas = CGRect(origin: .zero, size: grade.cropBounds(in: source.extent).size)
                if let viewport = GradeEngine.viewportTransform(for: canvas, in: bounds.size, zoom: zoom, pan: pan) {
                    let points = CGAffineTransform(scaleX: canvasView.bounds.width / bounds.width,
                                                   y: canvasView.bounds.height / bounds.height)
                    canvasView.textInteraction.update(asset: asset, overlays: overlays, canvas: canvas,
                                                      transform: viewport.concatenating(points),
                                                      selected: workspace.selectedTextOverlay)
                } else { canvasView.textInteraction.clear() }
            } else { canvasView.textInteraction.clear() }
        }
        let key = RenderKey(frame: workspace.frameRevision, size: bounds.size, zoom: zoom, pan: pan,
                            profile: grade.input, rendering: grade.rendering, usesLanczos: usesLanczos,
                            autoMode: grade.autoMode,
                            auto: grade.autoAdjustment, technical: grade.technicalLook?.id,
                            look: grade.look?.id, strength: grade.strength, crop: grade.crop,
                            area: grade.cropRectangle, customCropRatio: grade.customCropRatio,
                            showFullCanvas: workspace.cropEditing || workspace.brushEditing,
                            geometry: grade.geometry.normalized, exportSize: exportSize,
                            exportPreservesAlpha: exportPlan?.preservesAlpha,
                            exportJPEGBackground: exportPlan?.jpegBackground,
                            exportFill: exportPlan?.fill, exportMatteWidth: exportPlan?.matteWidth,
                            exportMatteColor: exportPlan?.matteColor, picture: grade.picture,
                            layers: grade.styleLayers, layerLooks: grade.styleLayers.map { layer in
                                layer.styleKey.flatMap { grade.layerStyles[$0]?.id }
                            }, overlays: overlays)
        lastOverlayTime = time
        lastPan = workspace.pan
        if requestedFrame != key {
            requestedFrame = key
            renderVersion.withLock { $0.request &+= 1 }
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
            if view.isPaused, retryDraw == nil {
                retryDraw = Task { [weak self, weak view] in
                    try? await Task.sleep(for: .milliseconds(16))
                    guard !Task.isCancelled else { return }
                    self?.retryDraw = nil
                    view?.needsDisplay = true
                }
            }
            return
        }
        guard let drawable = view.currentDrawable, let commands = queue.makeCommandBuffer() else {
            outcome = "no drawable"
            frameSlots.signal()
            return
        }
        let submission = Submission(drawable: drawable, commands: commands)
        let frame = ViewerRenderFrame(source: source,
                                      grade: workspace.showingTimelineGap ? workspace.gapGrade(from: grade) : grade,
                                      time: time, bounds: bounds, zoom: zoom, pan: pan,
                                      usesLanczos: usesLanczos, exportPlan: exportPlan,
                                      showFullCanvas: workspace.cropEditing || workspace.brushEditing)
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
        let discard: @Sendable () -> Void = { [weak self, weak view, frameSlots] in
            frameSlots.signal()
            Task { @MainActor in
                guard let self, self.lastSubmittedVersion == version else { return }
                self.lastRender = nil
                self.controlsChanged = true
                if trace != nil, self.profileLastTrace == logicalTrace { self.profileLastTrace = nil }
                if view?.isPaused == true { view?.needsDisplay = true }
            }
        }
        // A preview can rasterize brush masks and compile Core Image kernels on the CPU.
        // Keep that work off the UI thread, and cap the number of queued frames with frameSlots.
        renderQueue.async { [engine, frameSlots, renderVersion] in
            autoreleasepool {
                // During playback or a scrub, skip queued frames once a newer one is available.
                guard renderVersion.withLock({ $0 == version }) else {
                    if trace != nil { profile?.record("viewer.discard", trace: trace, since: queuedAt, outcome: "superseded") }
                    discard()
                    return
                }
                let commands = submission.commands
                let drawable = submission.drawable
                let graphStart = trace.map { _ in DispatchTime.now().uptimeNanoseconds }
                if trace != nil { profile?.record("viewer.queue", trace: trace, since: queuedAt, page: page) }
                let display = frame.image(using: engine)
                guard renderVersion.withLock({ $0.source == version.source }) else {
                    if trace != nil { profile?.record("viewer.discard", trace: trace, since: queuedAt, outcome: "source changed") }
                    discard()
                    return
                }
                if trace != nil { profile?.record("viewer.graph", trace: trace, since: graphStart, page: page) }
                let snapshot = capturePixels
                    ? engine.context.createCGImage(display, from: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB)
                    : nil
                let encodeStart = trace.map { _ in DispatchTime.now().uptimeNanoseconds }
                engine.context.render(display, to: drawable.texture, commandBuffer: commands, bounds: bounds,
                                      colorSpace: GradeEngine.sRGB)
                if trace != nil { profile?.record("viewer.encode", trace: trace, since: encodeStart, page: page) }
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
                commands.addCompletedHandler { buffer in
                    frameSlots.signal()
                    if trace != nil {
                        let gpuTime = max(0, buffer.gpuEndTime - buffer.gpuStartTime)
                        profile?.record("viewer.complete", trace: trace, since: committedAt, page: page,
                                        outcome: buffer.status == .completed ? "completed" : "failed",
                                        counts: ["gpuMicroseconds": Int(gpuTime * 1_000_000)])
                    }
                    if buffer.status == .completed { captureHandler?(snapshot) }
                }
                commands.commit()
            }
        }
        controlsChanged = false
        lastRender = key
        lastSubmittedVersion = version
    }
}

struct ViewerRenderFrame: Sendable {
    let source: CIImage?
    let grade: Grade
    let time: Double?
    let bounds: CGRect
    let zoom: Double
    let pan: CGSize
    let usesLanczos: Bool
    let exportPlan: ProductionExport.Plan?

    var showFullCanvas = false

    func image(using engine: GradeEngine) -> CIImage {
        guard let source else { return CIImage(color: .black).cropped(to: bounds) }
        guard let exportPlan else {
            let graded = engine.render(source, with: grade, at: time, showFullCanvas: showFullCanvas)
            guard usesLanczos,
                  let transform = GradeEngine.viewportTransform(for: graded.extent, in: bounds.size,
                                                                zoom: zoom, pan: pan),
                  transform.a < 1 else {
                return engine.viewport(graded, size: bounds.size, zoom: zoom, pan: pan)
            }
            let scaled = PreviewMedia.downscale(graded, scaleX: transform.a, scaleY: transform.d)
            let positioned = scaled.transformed(by: CGAffineTransform(translationX: transform.tx, y: transform.ty))
            return positioned.composited(over: CIImage(color: .black).cropped(to: bounds)).cropped(to: bounds)
        }
        let ratio = Double(exportPlan.width) / Double(exportPlan.height)
        let width = min(bounds.width, bounds.height * ratio)
        let height = width / ratio
        let frame = CGRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2,
                           width: width, height: height)
        let workspaceFill = CIImage(color: CIColor(red: 0.11, green: 0.11, blue: 0.12)).cropped(to: bounds)
        let outline = CIImage(color: CIColor(red: 0.46, green: 0.46, blue: 0.48))
            .cropped(to: frame.insetBy(dx: -2, dy: -2).intersection(bounds))
        let preview = ProductionExport.renderPreview(source, plan: exportPlan, grade: grade,
                                                     engine: engine, time: time, size: frame.size)
        var backing = outline.composited(over: workspaceFill)
        if exportPlan.preservesAlpha, let pattern = Self.transparencyPattern {
            backing = pattern.cropped(to: frame).composited(over: backing)
        }
        return preview.transformed(by: CGAffineTransform(translationX: frame.minX, y: frame.minY))
            .composited(over: backing)
            .cropped(to: bounds)
    }

    private static let transparencyPattern = CIFilter(name: "CICheckerboardGenerator", parameters: [
        "inputColor0": CIColor(red: 0.19, green: 0.19, blue: 0.20),
        "inputColor1": CIColor(red: 0.27, green: 0.27, blue: 0.29),
        "inputWidth": 12
    ])?.outputImage
}

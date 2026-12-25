import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import SwiftUI

/// Determinate/stage video tracking progress for one style layer.
struct SmartMaskTrackingProgress: Equatable {
    var fraction: Double?
    var stage: String
    var scope: MaskTrackScope
}

/// Cut-boundary notice shown in `StyleLayerMaskRow` when the playhead sits in an untracked segment of a tracked clip.
struct SmartMaskCutBanner: Equatable {
    let cutTimeFormatted: String
    let cutSourceSeconds: Double
}

/// Interactive input mode for `Click` smart masks (`Point / Box` pins vs `Smart Brush` scribbles).
enum SmartMaskClickInputMode: String, CaseIterable, Equatable, Sendable {
    case pointOrBox
    case smartBrush
}

/// Edited-timeline coverage and cut markers rendered as a 4 pt band in the timeline.
struct SmartMaskTimelineCoverage: Equatable {
    struct Span: Equatable, Identifiable {
        let id: Int
        let start: Double
        let end: Double
        let tracked: Bool
    }

    struct LostSpan: Equatable, Identifiable {
        let id: Int
        let start: Double
        let end: Double
    }

    let layerID: UUID
    let duration: Double
    let spans: [Span]
    let cuts: [Double]
    let lostSpans: [LostSpan]
    let correctionTimes: [Double]
    let accessibilitySummary: String

    init(
        layerID: UUID,
        duration: Double,
        spans: [Span],
        cuts: [Double],
        lostSpans: [LostSpan] = [],
        correctionTimes: [Double] = [],
        accessibilitySummary: String
    ) {
        self.layerID = layerID
        self.duration = duration
        self.spans = spans
        self.cuts = cuts
        self.lostSpans = lostSpans
        self.correctionTimes = correctionTimes
        self.accessibilitySummary = accessibilitySummary
    }
}

/// Transient smart-mask analysis, hover preview, tracking, and overlay state. Kept off `Workspace` so status,
/// hover, and progress updates redraw only the mask controls, timeline bar, and viewer.
/// Ready/empty states are never cached here; they are derived from `StyleLayerDecision` + `grade.smartMattes`.
@MainActor
final class SmartMaskSession: ObservableObject {
    /// Snapshot of a layer's mask mode and smart-mask identity, used to scope transient states so
    /// Undo/Redo or mask transitions never display a status from a different mask state.
    struct LayerTag: Equatable {
        let mask: StyleMaskMode
        let identity: SmartMaskConfig.Identity?

        init(layer: StyleLayerDecision) {
            self.mask = layer.mask
            self.identity = layer.mask == .smart ? layer.smartMask?.identity : nil
        }
    }

    enum TransientStatus: Equatable {
        case analysing(kind: SmartMaskKind, tag: LayerTag)
        case failed(reason: String, tag: LayerTag, config: SmartMaskConfig? = nil)
    }

    struct PendingChoice: Equatable {
        let choice: StyleMaskChoice
        let kind: SmartMaskKind?
        let tag: LayerTag

        var title: String {
            if let kind, kind.isCameraAuxiliary {
                return "\(kind.title) (Camera)"
            }
            return choice.title
        }
    }

    struct TrackingRun {
        let runID: UUID
        var task: Task<Void, Never>?
        var delayedJob: DelayedBackgroundJob?
        var schedulerJobID: UUID?
        var schedulerEventHandlerID: UUID?
    }

    struct ObjectDetectionKey: Equatable {
        let file: URL
        let sourceTime: Double?

        func matches(file: URL?, sourceTime: Double?, isVideo: Bool) -> Bool {
            guard let file, self.file == file else { return false }
            guard isVideo else { return self.sourceTime == nil }
            switch (self.sourceTime, sourceTime) {
            case (nil, nil): return true
            case let (lhs?, rhs?): return lhs.isFinite && rhs.isFinite && abs(lhs - rhs) <= 0.04
            default: return false
            }
        }
    }

    @Published var status: [UUID: TransientStatus] = [:]
    @Published var pending: [UUID: PendingChoice] = [:]
    @Published var overlay: MaskOverlayMode = .off
    @Published var availableCameraMattes: [SmartMaskKind] = []
    @Published var clickDownloadPromptLayerID: UUID?
    @Published var depthDownloadPromptLayerID: UUID?
    /// Explicit interactive prompt-editing session for `Click` smart masks (exited via Done, Esc, or tab switch).
    @Published var clickMaskEditing: Bool = false
    /// Active input mode while editing a `Click` smart mask (`Point / Box` or `Smart Brush`).
    @Published var clickInputMode: SmartMaskClickInputMode = .pointOrBox
    @Published var hoverPreviewMatte: CGImage?
    @Published var hoverPreviewLayerID: UUID?
    @Published var hoverPreviewRevision: UInt64 = 0
    /// 1-based person instance index currently hovered in `StyleLayerMaskRow`, if any.
    @Published var hoveredPersonInstance: Int?
    @Published var maskTrackRevision: UInt64 = 0
    @Published var trackingProgress: [UUID: SmartMaskTrackingProgress] = [:]
    @Published var dismissedCutBanners: [UUID: Set<Int64>] = [:]
    /// Plan 15 Stage 1: single-frame object detection results, source identity, picking layer, and hover highlight.
    @Published var detectedObjects: [DetectedObject] = []
    @Published var objectDetectionSource: ObjectDetectionKey?
    @Published var isDetectingObjects = false
    @Published var objectDetectionError: String?
    @Published var hoveredObjectIndex: Int?
    /// Layer currently showing Object picking UI before a box/chip is bound (unbound `.object` configs are invalid).
    @Published var objectPickLayerID: UUID?
    /// Plan 15 Stage 3: layer armed for `Correct Here…` picking at the current playhead frame.
    @Published var objectCorrectionLayerID: UUID?
    /// Plan 15 Stage 3: cached `ObjectTrackSidecar` confidence/Lost records keyed by `SmartMaskConfig.Identity`.
    @Published var objectTrackSidecars: [SmartMaskConfig.Identity: ObjectTrackSidecar] = [:]
    /// Where the selected layer's mask finds nothing.
    @Published var maskGaps: MaskGaps?
    /// Plan 15 Stage 2: pending canvas-space (bottom-left Y) sticky brush strokes awaiting debounce commit.
    @Published var pendingStickyStrokes: [StyleBrushStroke] = []
    @Published var pendingStickyLayerID: UUID?

    var lastNonOffOverlay: MaskOverlayMode = .ruby
    var overlayExplicitlySet = false
    /// Prior overlay saved when the user explicitly toggles overlay during a brush session (`UX-057`),
    /// so leaving brush mode restores the user's chosen overlay.
    var overlayBeforeBrush: MaskOverlayMode?
    var overlayChangedDuringBrush = false
    /// Distinct person counts seen for a layer in the active shot (`UX-212`), to flag changing crowd counts on video.
    var observedPersonCounts: [UUID: Set<Int>] = [:]
    var observedPersonCountShotID: UUID?
    var task: Task<Void, Never>?
    var hoverTask: Task<Void, Never>?
    var clickModelCheckTask: Task<Void, Never>?
    var depthModelCheckTask: Task<Void, Never>?
    var objectDetectionTask: Task<Void, Never>?
    var objectDetectionRunID: UUID?
    var stickyCommitTask: Task<Void, Never>?
    var isStickyRequestPending = false
    var trackingRuns: [UUID: TrackingRun] = [:]
    var lastResolvedTaskKey: SmartMaskTaskKey.Signature?
    var lastAnnouncementTime: ContinuousClock.Instant?
    var lastAnnouncementText: String?

    func cancelRequest() {
        task?.cancel()
        task = nil
        isStickyRequestPending = false
        for id in Array(status.keys) {
            if case .analysing = status[id] {
                status[id] = nil
            }
        }
        if !pending.isEmpty { pending.removeAll() }
    }

    func cancelObjectDetection() {
        objectDetectionTask?.cancel()
        objectDetectionTask = nil
        objectDetectionRunID = nil
        if isDetectingObjects { isDetectingObjects = false }
    }

    func clearHover() -> Bool {
        hoverTask?.cancel()
        hoverTask = nil
        let hadHover = hoverPreviewMatte != nil || hoverPreviewLayerID != nil || hoveredPersonInstance != nil
        hoverPreviewLayerID = nil
        hoveredPersonInstance = nil
        guard hoverPreviewMatte != nil else { return hadHover && false }
        hoverPreviewMatte = nil
        hoverPreviewRevision &+= 1
        return true
    }

    func reset(finishingJobs jobs: BackgroundJobs? = nil) {
        cancelRequest()
        cancelObjectDetection()
        _ = clearHover()
        clickModelCheckTask?.cancel()
        clickModelCheckTask = nil
        depthModelCheckTask?.cancel()
        depthModelCheckTask = nil
        stickyCommitTask?.cancel()
        stickyCommitTask = nil
        isStickyRequestPending = false
        cancelAllTracking(finishingJobs: jobs)
        lastResolvedTaskKey = nil
        if !status.isEmpty { status.removeAll() }
        if !availableCameraMattes.isEmpty { availableCameraMattes.removeAll() }
        if !dismissedCutBanners.isEmpty { dismissedCutBanners.removeAll() }
        if clickDownloadPromptLayerID != nil { clickDownloadPromptLayerID = nil }
        if depthDownloadPromptLayerID != nil { depthDownloadPromptLayerID = nil }
        if clickMaskEditing { clickMaskEditing = false }
        if clickInputMode != .pointOrBox { clickInputMode = .pointOrBox }
        if !detectedObjects.isEmpty { detectedObjects.removeAll() }
        if objectDetectionSource != nil { objectDetectionSource = nil }
        if objectDetectionError != nil { objectDetectionError = nil }
        if hoveredObjectIndex != nil { hoveredObjectIndex = nil }
        if objectPickLayerID != nil { objectPickLayerID = nil }
        if objectCorrectionLayerID != nil { objectCorrectionLayerID = nil }
        if !objectTrackSidecars.isEmpty { objectTrackSidecars.removeAll() }
        if maskGaps != nil { maskGaps = nil }
        if !pendingStickyStrokes.isEmpty { pendingStickyStrokes.removeAll() }
        if pendingStickyLayerID != nil { pendingStickyLayerID = nil }
        if overlay != .off { overlay = .off }
        overlayExplicitlySet = false
        overlayBeforeBrush = nil
        overlayChangedDuringBrush = false
        if !observedPersonCounts.isEmpty { observedPersonCounts.removeAll() }
        observedPersonCountShotID = nil
    }

    func cancelTracking(for layerID: UUID, finishingJobs jobs: BackgroundJobs?) {
        _ = jobs
        guard let run = trackingRuns.removeValue(forKey: layerID) else {
            trackingProgress[layerID] = nil
            return
        }
        run.task?.cancel()
        if let handlerID = run.schedulerEventHandlerID {
            Task { await AnalysisScheduler.shared.removeEventHandler(handlerID) }
        }
        run.delayedJob?.finish(state: .cancelled)
        trackingProgress[layerID] = nil
    }

    func cancelAllTracking(finishingJobs jobs: BackgroundJobs?) {
        for layerID in Array(trackingRuns.keys) {
            cancelTracking(for: layerID, finishingJobs: jobs)
        }
        if !trackingProgress.isEmpty { trackingProgress.removeAll() }
    }
}

/// Bindings and callbacks passed from `Workspace` to `StyleLayerMaskRow`.
@MainActor
struct SmartMaskRowContext {
    let session: SmartMaskSession
    let depthSession: DepthSession
    let models: ModelStoreController
    let isVideo: Bool
    let status: (UUID) -> SmartMaskStatus?
    let pending: (UUID) -> SmartMaskSession.PendingChoice?
    let isCameraOrigin: (UUID) -> Bool
    let trackedRangeSummary: (UUID) -> String?
    let cutBanner: (UUID) -> SmartMaskCutBanner?
    let isTracked: (UUID) -> Bool
    let isFullyTracked: (UUID) -> Bool
    let choose: (UUID, StyleMaskChoice) -> Void
    let chooseKind: (UUID, SmartMaskKind) -> Void
    let activateClick: (UUID) -> Void
    let dismissClickDownload: (UUID) -> Void
    let activateDepth: (UUID) -> Void
    let dismissDepthDownload: (UUID) -> Void
    let depthRange: (UUID, WritableKeyPath<DepthMaskRange, Double>) -> Binding<Double>
    let setDepthRange: (UUID, DepthMaskRange) -> Void
    let togglePickDepth: (UUID) -> Void
    let analyzeDepth: (DepthTrackScope, Bool) -> Void
    let cancelDepthAnalysis: () -> Void
    let depthTrackSummary: () -> String?
    let depthTrackFullyStabilized: () -> Bool
    let retry: (UUID) -> Void
    let setInverted: (UUID, Bool) -> Void
    let setInstances: (UUID, [Int]?) -> Void
    let setFineEdges: (UUID, Bool) -> Void
    let brushRefinement: (UUID) -> Binding<Bool>
    let undoPrompt: (UUID) -> Void
    let clearPrompts: (UUID) -> Void
    let track: (UUID, MaskTrackScope, Bool) -> Void
    let cancelTracking: (UUID) -> Void
    let dismissCutBanner: (UUID, Double) -> Void
    let refinement: (UUID, WritableKeyPath<SmartMaskRefinement, Double>) -> Binding<Double>
    let resetRefinement: (UUID) -> Void
    let overlay: Binding<MaskOverlayMode>
    /// True when a Person mask hit Vision's >4-person combined-matte fallback (`UX-212`).
    let isCrowdFallback: (UUID) -> Bool
    /// True on video when the detected person count varies across frames of the tracked shot (`UX-212`).
    let personCountVariesInShot: (UUID) -> Bool
    /// Coverage fraction `0...1` of the resolved smart matte (`UX-057`), or `nil` when unresolved.
    let coverageFraction: (UUID) -> Double?
    /// Resolved smart matte image for the `32×18` matte thumbnail (`UX-057`), or `nil` when unresolved.
    let matteThumbnail: (UUID) -> CGImage?
    /// Selects a layer and enables the mask overlay when clicking its `32×18` matte thumbnail (`UX-057`).
    let showMaskThumbnailOverlay: (UUID) -> Void
    /// Plan 15 Stage 1: runs on-device single-frame object detection for `layerID`.
    let findObjects: (UUID) -> Void
    /// Plan 15 Stage 1: cancels an in-flight object detection pass.
    let cancelObjectDetection: () -> Void
    /// Plan 15 Stage 1: binds `layerID` to a detected object instance.
    let bindObject: (UUID, DetectedObject) -> Void
    /// Plan 15 Stage 4: creates a new style layer duplicating the active layer's content, pre-bound to `detected`.
    let newLayerForObject: (DetectedObject) -> Void
    /// Plan 15 Stage 1: detaches `layerID` from its object back to Whole Frame.
    let clearObject: (UUID) -> Void
    /// Plan 15 Stage 1: highlights a detected object box in the viewer on chip hover.
    let setHoveredObjectIndex: (Int?) -> Void
    /// True when `session.detectedObjects` matches the active file and (for video) current paused frame time.
    let objectDetectionIsFresh: () -> Bool
    /// Index into `objects` matching the layer's currently bound `ObjectTrackRef`, if any.
    let boundObjectIndex: (UUID, [DetectedObject]) -> Int?
    /// Plan 15 Stage 2: cancels pending sticky brush strokes when leaving Sticky Object mode.
    let cancelPendingSticky: () -> Void
    /// Plan 15 Stage 3: arms `Correct Here…` object picking at the current playhead frame.
    let correctObjectHere: (UUID) -> Void
    /// Plan 15 Stage 3: true when the object track sidecar marks the current playhead frame as Lost.
    let isObjectLostAtPlayhead: (UUID) -> Bool
}

/// Key driving `.task(id:)` background matte resolution for the selected media.
struct SmartMaskTaskKey: Equatable {
    struct Signature: Equatable {
        let source: URL?
        let modified: Date?
        let input: InputProfile
        let rawLensCorrection: Bool
        let defaultVideoStartMilliseconds: Int64?
        let identities: [SmartMaskConfig.Identity]
    }

    let source: URL?
    let modified: Date?
    let input: InputProfile
    let rawLensCorrection: Bool
    let defaultVideoStartMilliseconds: Int64?
    let identities: [SmartMaskConfig.Identity]
    let hasMissingMatte: Bool

    var signature: Signature {
        Signature(
            source: source,
            modified: modified,
            input: input,
            rawLensCorrection: rawLensCorrection,
            defaultVideoStartMilliseconds: defaultVideoStartMilliseconds,
            identities: identities
        )
    }
}

@MainActor
extension Workspace {
    /// Viewport mapping pairing `FrameTransformStack` (in drawable pixels) with drawable/point scale factors.
    struct SmartMaskViewportMapping {
        let stack: FrameTransformStack
        let scaleX: CGFloat
        let scaleY: CGFloat
    }

    /// Background resolution trigger for `.task(id: workspace.smartMaskTaskKey)`.
    var smartMaskTaskKey: SmartMaskTaskKey {
        let input = selection.map { grade.input.supported(for: $0) } ?? .display
        let identities = SmartMatteSet.activeIdentities(in: grade.styleLayers)
        let defaultVideoStartMilliseconds: Int64?
        if isVideo, identities.contains(where: { $0.sourceTimeMilliseconds == nil }) {
            let start = sourceDuration > 0
                ? (grade.timeline.segments(sourceDuration: sourceDuration).first(where: { !$0.isGap })?.sourceStart ?? 0)
                : 0
            defaultVideoStartMilliseconds = Int64((start * 1000).rounded())
        } else {
            defaultVideoStartMilliseconds = nil
        }
        let hasMissingMatte = identities.contains { grade.smartMattes.matte(for: $0) == nil }
        return SmartMaskTaskKey(
            source: selection,
            modified: selection.flatMap { mediaDates[$0] },
            input: input,
            rawLensCorrection: !isRawStill || grade.geometry.rawLensCorrection,
            defaultVideoStartMilliseconds: defaultVideoStartMilliseconds,
            identities: identities,
            hasMissingMatte: hasMissingMatte
        )
    }

    /// Selected layer if it is currently editable by `SmartMaskOverlay` (Click mode).
    var activeClickMaskLayer: StyleLayerDecision? {
        guard let selectedID = selectedStyleLayer,
              let layer = grade.styleLayers.first(where: { $0.id == selectedID }),
              layer.enabled,
              layer.mask == .smart,
              layer.smartMask?.kind == .click else {
            return nil
        }
        return layer
    }

    /// Selected layer if it is currently in Object mask mode (bound to an object or actively picking one).
    var activeObjectMaskLayer: StyleLayerDecision? {
        guard let selectedID = selectedStyleLayer,
              let layer = displayedStyleLayer(withID: selectedID),
              layer.enabled else {
            return nil
        }
        let isBoundObject = layer.mask == .smart && layer.smartMask?.kind == .object
        let isPickingObject = smartMaskSession.objectPickLayerID == selectedID
        guard isBoundObject || isPickingObject else { return nil }
        return layer
    }

    /// Selected displayed style layer (including a promoted legacy look) for viewer context menu quick actions.
    var selectedStyleLayerForContextMenu: StyleLayerDecision? {
        if let id = selectedStyleLayer, let layer = displayedStyleLayer(withID: id) {
            return layer
        }
        return grade.styleLayers.last ?? legacyStyleLayer
    }

    /// Whether the viewer is currently in interactive `Click` selection editing mode (`Edit Selection` / `Done`).
    var clickMaskEditing: Bool {
        get { smartMaskSession.clickMaskEditing }
        set { setClickMaskEditing(newValue) }
    }

    /// Active input mode (`Point / Box` or `Smart Brush`) while editing a `Click` smart mask.
    var clickInputMode: SmartMaskClickInputMode {
        get { smartMaskSession.clickInputMode }
        set {
            guard smartMaskSession.clickInputMode != newValue else { return }
            objectWillChange.send()
            smartMaskSession.clickInputMode = newValue
            if newValue == .smartBrush {
                clearClickHoverPreview()
            }
            viewerRedraw.send()
        }
    }

    /// Toggles the explicit `Click` mask editing session, ending conflicting brush/depth modes and clearing hover on exit.
    func setClickMaskEditing(_ editing: Bool) {
        let target = editing && activeClickMaskLayer != nil
        if smartMaskSession.clickMaskEditing == target {
            if !target { clearClickHoverPreview() }
            return
        }
        objectWillChange.send()
        smartMaskSession.clickMaskEditing = target
        if target {
            endPickingColour()
            if styleBrush.enabled {
                endBrushing()
            }
            if depthSession.depthMaskPickLayerID != nil {
                endPickingDepthMask()
            }
        } else {
            clearClickHoverPreview()
        }
        viewerRedraw.send()
    }

    /// True when `SmartMaskOverlay` may mount for the selected `Click` layer (interactive when `clickMaskEditing` is true,
    /// or passive dimmed pins when an explicit mask overlay is shown).
    var clickMaskOverlayActive: Bool {
        guard page == .looks,
              selection != nil,
              sourceSize.width > 0, sourceSize.height > 0,
              compareMode == nil,
              matchReferenceSession == nil,
              exportPreviewPlan == nil,
              !cropEditing,
              !retouchEditing,
              !brushEditing,
              depthSession.depthMaskPickLayerID == nil,
              !colourPickOverlayActive,
              activeClickMaskLayer != nil else {
            return false
        }
        return models.isReady(CoreMLSAM2Backend.manifestModelID)
    }

    /// True when `SmartMaskOverlay` should draw Object detection boxes and/or the bound object's bounds.
    var objectMaskOverlayActive: Bool {
        guard page == .looks,
              selection != nil,
              sourceSize.width > 0, sourceSize.height > 0,
              compareMode == nil,
              matchReferenceSession == nil,
              exportPreviewPlan == nil,
              !cropEditing,
              !retouchEditing,
              !brushEditing,
              depthSession.depthMaskPickLayerID == nil,
              !colourPickOverlayActive,
              activeObjectMaskLayer != nil else {
            return false
        }
        return true
    }

    /// True when `smartMaskSession.detectedObjects` was computed for the current file and (for video) paused frame.
    var isObjectDetectionFresh: Bool {
        guard let sourceKey = smartMaskSession.objectDetectionSource else { return false }
        return sourceKey.matches(file: selection, sourceTime: smartMaskSourceTime(), isVideo: isVideo)
    }

    /// Detected boxes to display in `SmartMaskOverlay`, with `dimmed == true` when showing previous boxes during re-detection.
    var visibleDetectedObjectsForOverlay: (objects: [DetectedObject], dimmed: Bool) {
        if isObjectDetectionFresh {
            return (smartMaskSession.detectedObjects, smartMaskSession.isDetectingObjects)
        }
        if smartMaskSession.isDetectingObjects,
           let sourceKey = smartMaskSession.objectDetectionSource,
           sourceKey.file == selection,
           !smartMaskSession.detectedObjects.isEmpty {
            return (smartMaskSession.detectedObjects, true)
        }
        return ([], false)
    }

    /// True when `SmartMaskOverlay` has clickable detected object boxes (and should take canvas pointer precedence).
    var hasInteractiveObjectBoxes: Bool {
        guard objectMaskOverlayActive else { return false }
        let visible = visibleDetectedObjectsForOverlay
        return !visible.dimmed && !visible.objects.isEmpty
    }

    /// Current video source time for object overlay keyframe lookup, or `nil` for stills.
    var currentSmartMaskSourceTime: Double? {
        smartMaskSourceTime()
    }

    /// Nearest persisted keyframe for an object-bound layer at the current source time.
    func boundObjectKeyframe(for layer: StyleLayerDecision) -> ObjectKeyframe? {
        guard layer.mask == .smart,
              layer.smartMask?.kind == .object,
              let track = layer.smartMask?.objectTrack else { return nil }
        return SmartMaskResolver.selectKeyframe(
            from: track,
            forSourceTime: smartMaskSourceTime(),
            isVideo: isVideo
        )
    }

    /// Index into `objects` matching `layer`'s currently bound `ObjectTrackRef`, if any.
    func boundObjectIndex(for layerID: UUID, in objects: [DetectedObject]) -> Int? {
        guard !objects.isEmpty,
              let layer = displayedStyleLayer(withID: layerID),
              layer.mask == .smart,
              let config = layer.smartMask,
              config.kind == .object,
              let track = config.objectTrack,
              let keyframe = boundObjectKeyframe(for: layer) else { return nil }
        let targetCanonical = keyframe.bounds.canonical
        if let exact = objects.firstIndex(where: { $0.bounds.canonical == targetCanonical }) {
            return exact
        }
        var bestIndex: Int?
        var bestIoU = 0.92
        for (index, candidate) in objects.enumerated() where candidate.label == track.label {
            let overlap = ObjectDetectionMerge.iou(candidate.bounds, keyframe.bounds)
            if overlap >= bestIoU {
                bestIoU = overlap
                bestIndex = index
            }
        }
        return bestIndex
    }

    /// True when any active smart mask on the current video carries a tracked `.lmask` handle.
    var hasTrackedSmartMask: Bool {
        guard isVideo else { return false }
        for layer in grade.styleLayers where layer.enabled && layer.mask == .smart {
            if let config = layer.smartMask, grade.smartMattes.matte(for: config)?.track != nil {
                return true
            }
        }
        return false
    }

    /// Builds `FrameTransformStack` matching the viewer's live rendered picture (same pattern as `WorkspaceInstagram`
    /// and `Viewer`) so Click overlay pointer coordinates stay pixel-locked across crop, geometry, zoom, pan, and Retina.
    func smartMaskTransformStack(in pointSize: CGSize, displayScale: CGFloat) -> SmartMaskViewportMapping? {
        guard sourceSize.width > 0, sourceSize.height > 0,
              pointSize.width > 0, pointSize.height > 0 else { return nil }
        let drawable = viewerMetrics.resolvedDrawableSize(for: pointSize, displayScale: displayScale)
        guard drawable.width > 0, drawable.height > 0 else { return nil }
        let sourceExtent = CGRect(origin: .zero, size: sourceSize)
        let cropBounds = grade.cropBounds(in: sourceExtent)
        guard cropBounds.width > 0, cropBounds.height > 0 else { return nil }
        let scaleX = drawable.width / pointSize.width
        let scaleY = drawable.height / pointSize.height
        let pixelPan = CGSize(width: pan.width * scaleX, height: pan.height * scaleY)
        guard let fit = PictureFit(
            extent: CGRect(origin: .zero, size: cropBounds.size),
            in: drawable,
            zoom: zoom,
            pan: pixelPan,
            anchor: pictureAnchor
        ) else { return nil }
        let evalTime = (overlayTime?.isFinite == true) ? (overlayTime ?? 0) : 0
        let clipDuration: Double? = videoDuration > 0 ? videoDuration : nil
        let sectionCompare = compareMode == nil ? activeSectionCompare : nil
        let bypassMotion = compareMode == "normalized" || sectionCompare == .clipMotion
        let bypassFX = compareMode == "normalized" || sectionCompare == .videoFX
        let baseMotion = (bypassMotion || grade.clipMotion.isNeutral)
            ? ClipMotionSample.identity
            : grade.clipMotion.sample(at: evalTime)
        let fxMotion = (bypassFX || grade.videoFX.isEmpty)
            ? ClipMotionSample.identity
            : VideoFXSpan.combinedTransformOffset(spans: grade.videoFX, at: evalTime, clipDuration: clipDuration)
        let combinedMotion = baseMotion.combining(fxMotion)
        let stack = FrameTransformStack(
            sourceExtent: sourceExtent,
            stabilisation: currentStabilisationWarp(for: sourceExtent, bypassForCropOrCompare: true),
            pictureTransform: currentFraming,
            cropBounds: cropBounds,
            viewportFit: fit,
            clipMotion: combinedMotion.isIdentity ? nil : combinedMotion
        )
        return SmartMaskViewportMapping(stack: stack, scaleX: scaleX, scaleY: scaleY)
    }

    /// Preview-only mask overlay target: active only on Styles, never during Export or Compare preview.
    var viewerMaskOverlay: StyleMaskOverlay? {
        if let highlight = viewerColourHighlight {
            return StyleMaskOverlay(layerID: highlight.change.id, colourHighlight: highlight)
        }
        if let lostDetailOverlay { return lostDetailOverlay }
        guard page == .looks,
              exportPreviewPlan == nil,
              compareMode == nil,
              matchReferenceSession == nil,
              let selectedID = selectedStyleLayer,
              let layer = grade.styleLayers.first(where: { $0.id == selectedID }),
              layer.enabled,
              layer.mask != .whole else {
            return nil
        }
        let isClick = layer.mask == .smart && layer.smartMask?.kind == .click
        let isObject = layer.mask == .smart && layer.smartMask?.kind == .object
        guard layer.hasActiveContent || isClick || isObject else { return nil }

        let effectiveMode: MaskOverlayMode
        if brushEditing && !smartMaskSession.overlayChangedDuringBrush && smartMaskSession.overlay == .off {
            // Default to Ruby while painting (`UX-057`), returning to the user's chosen overlay on Done.
            effectiveMode = .ruby
        } else if isClick && smartMaskSession.clickMaskEditing && !smartMaskSession.overlayExplicitlySet && !brushEditing {
            effectiveMode = .outline
        } else {
            effectiveMode = smartMaskSession.overlay
        }
        let showsClickHover = clickMaskOverlayActive && smartMaskSession.clickMaskEditing
        let showsPersonHover = layer.mask == .smart
            && layer.smartMask?.kind == .person
            && smartMaskSession.hoverPreviewLayerID == selectedID
        let hoverMatte = (showsClickHover || showsPersonHover) ? smartMaskSession.hoverPreviewMatte : nil
        let hoverID = hoverMatte != nil ? smartMaskSession.hoverPreviewRevision : nil

        guard effectiveMode != .off || hoverMatte != nil else { return nil }
        return StyleMaskOverlay(
            layerID: selectedID,
            mode: effectiveMode,
            previewMatte: hoverMatte,
            previewMatteID: hoverID
        )
    }

    /// True when `layerID` is a tracked video object mask whose confidence sidecar marks the current playhead frame as Lost.
    func isObjectTrackLostAtPlayhead(for layerID: UUID) -> Bool {
        guard isVideo,
              let layer = displayedStyleLayer(withID: layerID),
              layer.mask == .smart,
              let config = layer.smartMask,
              config.kind == .object,
              let track = grade.smartMattes.matte(for: config)?.track,
              let sidecar = smartMaskSession.objectTrackSidecars[config.identity],
              !sidecar.lostRanges.isEmpty,
              let sourceTime = smartMaskSourceTime() else {
            return false
        }
        if track.covers(sourceSeconds: sourceTime) {
            return false
        }
        let tolerance = max(1e-3, 1.5 * track.nominalFrameDuration)
        return sidecar.lostRanges.contains { $0.contains(sourceTime, tolerance: tolerance) }
    }

    /// True when the selected object-bound layer is inside a Lost span at the current playhead.
    var isActiveObjectTrackLostAtPlayhead: Bool {
        guard let layer = activeObjectMaskLayer else { return false }
        return isObjectTrackLostAtPlayhead(for: layer.id)
    }

    /// Edited-timeline coverage spans and cut timestamps for the timeline's 4 pt top coverage bar.
    var smartMaskTimelineCoverage: SmartMaskTimelineCoverage? {
        guard isVideo, duration > 0, sourceDuration > 0,
              let id = selectedStyleLayer,
              let layer = grade.styleLayers.first(where: { $0.id == id }),
              layer.mask == .smart,
              let config = layer.smartMask,
              let matte = grade.smartMattes.matte(for: config),
              let track = matte.track else {
            return nil
        }
        let sidecar: ObjectTrackSidecar? = config.kind == .object
            ? smartMaskSession.objectTrackSidecars[config.identity]
            : nil
        let rawLostRanges = sidecar?.lostRanges ?? []
        guard !track.coverageRanges.isEmpty || !rawLostRanges.isEmpty else {
            return nil
        }

        let segments = timelineSegments
        guard !segments.isEmpty else { return nil }

        var spans: [SmartMaskTimelineCoverage.Span] = []
        var lostSpans: [SmartMaskTimelineCoverage.LostSpan] = []
        var nextID = 0
        var nextLostID = 0
        var trackedEditedSeconds = 0.0
        var clipEditedSeconds = 0.0
        let tolerance = max(1e-3, 1.5 * track.nominalFrameDuration)
        let sourceDurationCM = CMTime(seconds: sourceDuration, preferredTimescale: 600_000)
        let timeMap = grade.timeline.timeMap(sourceDuration: sourceDurationCM)

        func projectedIntervals(from ranges: [MaskTrackRange], in seg: TimelineSegment) -> [(Double, Double)] {
            let segMap = TimelineTimeMap(segments: [seg], sourceDuration: sourceDurationCM)
            var clipped: [(Double, Double)] = []
            for range in ranges {
                let lo = max(seg.sourceStart, range.start - tolerance)
                let hi = min(seg.sourceEnd, range.end + tolerance)
                guard hi > lo + 1e-5 else { continue }
                let cmStart = CMTime(seconds: max(0, lo), preferredTimescale: 600_000)
                let cmEnd = CMTime(seconds: max(0, hi), preferredTimescale: 600_000)
                let cmRange = CMTimeRange(start: cmStart, duration: cmEnd - cmStart)
                for fragment in segMap.visibleEditedRanges(forSourceRange: cmRange, includeFreezes: false) {
                    let edStart = max(seg.start, fragment.start.seconds)
                    let edEnd = min(seg.end, fragment.end.seconds)
                    if edStart.isFinite, edEnd.isFinite, edEnd > edStart + 1e-5 {
                        clipped.append((edStart, edEnd))
                    }
                }
            }
            clipped.sort { $0.0 < $1.0 }
            var merged: [(Double, Double)] = []
            for interval in clipped {
                if let last = merged.last, interval.0 <= last.1 + 1e-3 {
                    merged[merged.count - 1].1 = max(last.1, interval.1)
                } else {
                    merged.append(interval)
                }
            }
            return merged
        }

        for seg in segments {
            let segDuration = seg.end - seg.start
            guard segDuration > 1e-6 else { continue }
            if seg.isGap { continue }
            clipEditedSeconds += segDuration
            let isExcluded = config.excludedSegments.contains(seg.id) || config.excludedSegments.contains(seg.sectionID)

            if seg.isFreeze {
                let covered = track.covers(sourceSeconds: seg.sourceStart)
                if covered { trackedEditedSeconds += segDuration }
                spans.append(.init(id: nextID, start: seg.start, end: seg.end, tracked: covered))
                nextID += 1
                if !covered && !isExcluded && rawLostRanges.contains(where: { $0.contains(seg.sourceStart, tolerance: tolerance) }) {
                    lostSpans.append(.init(id: nextLostID, start: seg.start, end: seg.end))
                    nextLostID += 1
                }
                continue
            }

            let merged = projectedIntervals(from: track.coverageRanges, in: seg)
            var cursor = seg.start
            for (tStart, tEnd) in merged {
                if tStart > cursor + 1e-3 {
                    spans.append(.init(id: nextID, start: cursor, end: tStart, tracked: false))
                    nextID += 1
                }
                spans.append(.init(id: nextID, start: tStart, end: tEnd, tracked: true))
                nextID += 1
                trackedEditedSeconds += (tEnd - tStart)
                cursor = tEnd
            }
            if seg.end > cursor + 1e-3 {
                spans.append(.init(id: nextID, start: cursor, end: seg.end, tracked: false))
                nextID += 1
            }

            if !rawLostRanges.isEmpty, !isExcluded {
                for (lStart, lEnd) in projectedIntervals(from: rawLostRanges, in: seg) {
                    lostSpans.append(.init(id: nextLostID, start: lStart, end: lEnd))
                    nextLostID += 1
                }
            }
        }

        if let gaps = smartMaskSession.maskGaps, gaps.key == maskGapsKey {
            lostSpans = gaps.ranges.enumerated().map { .init(id: $0.offset, start: $0.element.start, end: $0.element.end) }
        }

        func projectSourceTimes(_ sourceTimes: [Double]) -> [Double] {
            var edited: [Double] = []
            for t in sourceTimes where t.isFinite {
                let cm = CMTime(seconds: max(0, t), preferredTimescale: 600_000)
                for ed in timeMap.editedTimes(forSourceTime: cm) where ed.isNumeric {
                    let s = ed.seconds
                    if s.isFinite && s >= 0 && s <= duration {
                        edited.append(s)
                    }
                }
            }
            edited.sort()
            var deduped: [Double] = []
            for value in edited {
                if let last = deduped.last, abs(value - last) < 0.02 { continue }
                deduped.append(value)
            }
            return deduped
        }

        let dedupCuts = projectSourceTimes(track.cutsDetected)
        let correctionSourceTimes: [Double] = config.kind == .object
            ? (config.objectTrack?.keyframes.filter { $0.seed == .correction }.map(\.sourceTime) ?? [])
            : []
        let dedupCorrections = projectSourceTimes(correctionSourceTimes)

        let percent = clipEditedSeconds > 0
            ? Int(((trackedEditedSeconds / clipEditedSeconds) * 100).rounded())
            : 0
        var summary = "Tracked \(percent)% of clip"
        if !dedupCuts.isEmpty {
            summary += ", \(dedupCuts.count) cut" + (dedupCuts.count == 1 ? "" : "s") + " detected"
        }
        if !lostSpans.isEmpty {
            summary += ", \(lostSpans.count) gap" + (lostSpans.count == 1 ? "" : "s")
        }
        if !dedupCorrections.isEmpty {
            summary += ", \(dedupCorrections.count) correction" + (dedupCorrections.count == 1 ? "" : "s")
        }
        return SmartMaskTimelineCoverage(
            layerID: id,
            duration: duration,
            spans: spans,
            cuts: dedupCuts,
            lostSpans: lostSpans,
            correctionTimes: dedupCorrections,
            accessibilitySummary: summary
        )
    }

    /// Context passed into `StyleLayerControls` for the Smart Masks row.
    var smartMaskRowContext: SmartMaskRowContext {
        SmartMaskRowContext(
            session: smartMaskSession,
            depthSession: depthSession,
            models: models,
            isVideo: isVideo,
            status: { [weak self] id in self?.smartMaskStatus(for: id) },
            pending: { [weak self] id in self?.smartMaskPending(for: id) },
            isCameraOrigin: { [weak self] id in self?.smartMaskIsCameraOrigin(for: id) ?? false },
            trackedRangeSummary: { [weak self] id in self?.smartMaskTrackedRangeSummary(for: id) },
            cutBanner: { [weak self] id in self?.smartMaskCutBanner(for: id) },
            isTracked: { [weak self] id in self?.smartMaskTrackHandle(for: id) != nil },
            isFullyTracked: { [weak self] id in self?.smartMaskIsFullyTracked(for: id) ?? false },
            choose: { [weak self] id, choice in self?.setStyleLayerMaskChoice(id, to: choice) },
            chooseKind: { [weak self] id, kind in self?.setStyleLayerSmartMaskKind(id, to: kind) },
            activateClick: { [weak self] id in self?.activateClickMask(for: id) },
            dismissClickDownload: { [weak self] id in
                if self?.smartMaskSession.clickDownloadPromptLayerID == id {
                    self?.smartMaskSession.clickDownloadPromptLayerID = nil
                }
            },
            activateDepth: { [weak self] id in self?.activateDepthMask(for: id) },
            dismissDepthDownload: { [weak self] id in
                if self?.smartMaskSession.depthDownloadPromptLayerID == id {
                    self?.smartMaskSession.depthDownloadPromptLayerID = nil
                }
            },
            depthRange: { [weak self] id, path in
                self?.depthMaskRangeBinding(for: id, path) ?? .constant(0)
            },
            setDepthRange: { [weak self] id, range in
                self?.setDepthMaskRange(range, on: id)
            },
            togglePickDepth: { [weak self] id in
                self?.togglePickingDepthMask(for: id)
            },
            analyzeDepth: { [weak self] scope, force in
                self?.analyzeVideoDepth(scope: scope, force: force)
            },
            cancelDepthAnalysis: { [weak self] in
                self?.cancelVideoDepthAnalysis()
            },
            depthTrackSummary: { [weak self] in
                self?.depthTrackRangeSummary()
            },
            depthTrackFullyStabilized: { [weak self] in
                self?.isVideoDepthFullyStabilized ?? false
            },
            retry: { [weak self] id in self?.retrySmartMask(id) },
            setInverted: { [weak self] id, inverted in self?.setStyleLayerMaskInverted(id, inverted) },
            setInstances: { [weak self] id, instances in self?.setSmartMaskInstances(id, instances) },
            setFineEdges: { [weak self] id, enabled in self?.setSmartMaskFineEdges(enabled, on: id) },
            brushRefinement: { [weak self] id in
                self?.smartMaskBrushRefinementBinding(for: id) ?? .constant(false)
            },
            undoPrompt: { [weak self] id in self?.undoLastSmartMaskPrompt(on: id) },
            clearPrompts: { [weak self] id in self?.clearSmartMaskPrompts(on: id) },
            track: { [weak self] id, scope, anchorAtPlayhead in
                self?.trackSmartMask(layerID: id, scope: scope, anchorAtPlayhead: anchorAtPlayhead)
            },
            cancelTracking: { [weak self] id in self?.cancelSmartMaskTracking(id) },
            dismissCutBanner: { [weak self] id, cutSeconds in
                self?.dismissSmartMaskCutBanner(for: id, cutSourceSeconds: cutSeconds)
            },
            refinement: { [weak self] id, path in
                self?.smartMaskRefinementBinding(for: id, path) ?? .constant(0)
            },
            resetRefinement: { [weak self] id in
                self?.resetSmartMaskRefinement(id)
            },
            overlay: Binding(
                get: { [weak self] in self?.effectiveSmartMaskOverlayForControls ?? .off },
                set: { [weak self] mode in self?.setSmartMaskOverlay(mode) }
            ),
            isCrowdFallback: { [weak self] id in self?.smartMaskIsCrowdFallback(for: id) ?? false },
            personCountVariesInShot: { [weak self] id in self?.smartMaskPersonCountVariesInShot(for: id) ?? false },
            coverageFraction: { [weak self] id in self?.smartMaskCoverageFraction(for: id) },
            matteThumbnail: { [weak self] id in self?.smartMaskMatteThumbnail(for: id) },
            showMaskThumbnailOverlay: { [weak self] id in self?.showMaskOverlayFromThumbnail(for: id) },
            findObjects: { [weak self] id in self?.findObjects(for: id) },
            cancelObjectDetection: { [weak self] in self?.cancelObjectDetection() },
            bindObject: { [weak self] id, detected in self?.bindObject(layerID: id, detected: detected) },
            newLayerForObject: { [weak self] detected in self?.newLayerForObject(detected) },
            clearObject: { [weak self] id in self?.clearObject(layerID: id) },
            setHoveredObjectIndex: { [weak self] index in
                guard let self, self.smartMaskSession.hoveredObjectIndex != index else { return }
                self.smartMaskSession.hoveredObjectIndex = index
            },
            objectDetectionIsFresh: { [weak self] in self?.isObjectDetectionFresh ?? false },
            boundObjectIndex: { [weak self] id, objects in self?.boundObjectIndex(for: id, in: objects) },
            cancelPendingSticky: { [weak self] in self?.cancelPendingStickyStrokes(resetToPaint: false) },
            correctObjectHere: { [weak self] id in self?.correctObjectTrackHere(id) },
            isObjectLostAtPlayhead: { [weak self] id in self?.isObjectTrackLostAtPlayhead(for: id) ?? false }
        )
    }

    private var effectiveSmartMaskOverlayForControls: MaskOverlayMode {
        if brushEditing && !smartMaskSession.overlayChangedDuringBrush && smartMaskSession.overlay == .off {
            return .ruby
        }
        if activeClickMaskLayer != nil, smartMaskSession.clickMaskEditing, !smartMaskSession.overlayExplicitlySet, !brushEditing {
            return .outline
        }
        return smartMaskSession.overlay
    }

    /// Restores the user's chosen mask overlay when exiting brush painting (`UX-057`).
    func endBrushOverlayDefault() {
        smartMaskSession.overlayChangedDuringBrush = false
        if let prior = smartMaskSession.overlayBeforeBrush {
            smartMaskSession.overlayBeforeBrush = nil
            if smartMaskSession.overlay != prior {
                smartMaskSession.overlay = prior
            }
        }
    }

    /// Selects `id` and turns on the mask overlay when clicking a layer's `32×18` matte thumbnail (`UX-057`).
    func showMaskOverlayFromThumbnail(for id: UUID) {
        selectStyleLayer(id)
        if effectiveSmartMaskOverlayForControls == .off {
            setSmartMaskOverlay(smartMaskSession.lastNonOffOverlay)
        }
    }

    /// True when Vision fell back to a combined crowd matte (>4 people) on a ready Person mask (`UX-212`).
    func smartMaskIsCrowdFallback(for id: UUID) -> Bool {
        guard let layer = displayedStyleLayer(withID: id),
              layer.mask == .smart,
              layer.smartMask?.kind == .person,
              case .ready(let count, let coverage, _, _, _) = smartMaskStatus(for: id),
              coverage > 0 else { return false }
        return count == 0 || count > SmartMaskConfig.maximumInstances
    }

    /// True on video when multiple distinct person counts were observed within the current shot (`UX-212`).
    func smartMaskPersonCountVariesInShot(for id: UUID) -> Bool {
        guard isVideo,
              let layer = displayedStyleLayer(withID: id),
              layer.mask == .smart,
              layer.smartMask?.kind == .person else { return false }
        if smartMaskSession.observedPersonCountShotID != activeShotPictureOwner {
            smartMaskSession.observedPersonCountShotID = activeShotPictureOwner
            smartMaskSession.observedPersonCounts.removeAll()
        }
        if case .ready(let count, let coverage, _, _, _) = smartMaskStatus(for: id), coverage > 0, count > 0 {
            smartMaskSession.observedPersonCounts[id, default: []].insert(count)
        }
        return (smartMaskSession.observedPersonCounts[id]?.count ?? 0) > 1
    }

    /// Resolved coverage fraction `0...1` for a smart mask layer (`UX-057`).
    func smartMaskCoverageFraction(for id: UUID) -> Double? {
        guard case .ready(_, let coverage, _, _, _) = smartMaskStatus(for: id) else { return nil }
        return coverage
    }

    /// Resolved grayscale `CGImage` for a smart mask layer's `32×18` matte thumbnail (`UX-057`).
    func smartMaskMatteThumbnail(for id: UUID) -> CGImage? {
        guard let layer = displayedStyleLayer(withID: id),
              layer.mask == .smart,
              let config = layer.smartMask else { return nil }
        if config.kind == .depth {
            let effectiveDepth = grade.depthMap ?? grade.smartMattes.matte(for: config)?.depthMap
            return effectiveDepth?.resolvedImage(atEditedTime: isVideo ? playhead : nil, timeline: grade.timeline)?.image
        }
        guard let matte = grade.smartMattes.matte(for: config) else { return nil }
        return matte.resolvedImage(atEditedTime: isVideo ? playhead : nil, timeline: grade.timeline)?.image ?? matte.image
    }

    /// Returns a copy of `grade` with runtime `smartMattes`, `stabilisationSolution`, and `depthMap` cleared so
    /// `decisions` does not retain per-file runtime caches or stale solutions across clip switches.
    func gradeWithoutSmartMattes() -> Grade {
        var copy = grade
        copy.smartMattes.removeAll()
        copy.stabilisationSolution = nil
        copy.depthMap = nil
        return copy
    }

    /// Cancels in-flight smart-mask work, hover previews, and video tracking when switching media.
    func smartMaskSelectionChanged() {
        smartMaskSession.reset(finishingJobs: jobs)
    }

    /// Discovers Plan 94 camera-embedded ImageIO auxiliary mattes off the main actor when the selected still changes.
    func refreshAvailableCameraMattes() async {
        guard let asset = selection, !GradeEngine.isVideo(asset) else {
            if !smartMaskSession.availableCameraMattes.isEmpty {
                smartMaskSession.availableCameraMattes = []
            }
            return
        }
        let task = Task.detached(priority: .utility) {
            SmartMaskResolver.live.availableCameraMattes(for: asset)
        }
        let found = await withTaskCancellationHandler(
            operation: { await task.value },
            onCancel: { task.cancel() }
        )
        guard !Task.isCancelled, selection == asset else { return }
        if smartMaskSession.availableCameraMattes != found {
            smartMaskSession.availableCameraMattes = found
        }
    }

    /// True when the single diff between `original` and `grade` is a smart-mask Feather, Expand, or Depth Range drag.
    func isSmartMaskRefinementEdit(from original: Grade) -> Bool {
        smartMaskContinuousEditLabel(from: original) != nil
    }

    /// Distinguishes continuous Depth Mask range drags (`"Depth Mask"`) from Feather/Expand drags (`"Refine Mask"`).
    func smartMaskContinuousEditLabel(from original: Grade) -> String? {
        guard original.styleLayers != grade.styleLayers,
              original.styleLayers.map(\.id) == grade.styleLayers.map(\.id) else { return nil }
        let changes = zip(original.styleLayers, grade.styleLayers).filter(!=)
        guard changes.count == 1, let (old, next) = changes.first,
              let key = SmartMaskEditing.refinementEditKey(from: old, to: next) else { return nil }
        return key.hasPrefix("mask-depth-range.") ? "Depth Mask" : "Refine Mask"
    }

    func setSmartMaskOverlay(_ mode: MaskOverlayMode) {
        if brushEditing {
            if !smartMaskSession.overlayChangedDuringBrush {
                if smartMaskSession.overlayBeforeBrush == nil {
                    smartMaskSession.overlayBeforeBrush = smartMaskSession.overlay
                }
                smartMaskSession.overlayChangedDuringBrush = true
            }
        } else {
            smartMaskSession.overlayExplicitlySet = true
        }
        if mode != .off {
            smartMaskSession.lastNonOffOverlay = mode
        }
        guard smartMaskSession.overlay != mode else {
            viewerRedraw.send()
            return
        }
        smartMaskSession.overlay = mode
        viewerRedraw.send()
    }

    /// Toggles the mask overlay between `.off` and the last non-off overlay mode.
    func toggleSmartMaskOverlay() {
        let current = effectiveSmartMaskOverlayForControls
        if current == .off {
            setSmartMaskOverlay(smartMaskSession.lastNonOffOverlay)
        } else {
            setSmartMaskOverlay(.off)
        }
    }

    /// Toggles mask inversion on the selected style layer (shortcut `⇧I`).
    func toggleSmartMaskInvert() {
        guard let id = selectedStyleLayer,
              let layer = displayedStyleLayer(withID: id),
              layer.mask != .whole else { return }
        setStyleLayerMaskInverted(id, !layer.maskInverted)
    }

    /// Duplicates `id` directly above it with the complementary inverted mask (one undoable edit).
    func duplicateStyleLayerWithInvertedMask(_ id: UUID) {
        guard let current = displayedStyleLayer(withID: id),
              current.mask != .whole else { return }
        var settings = grade
        let wasLegacy = id == originalStyleID && styleToken(settings.look) != nil
        promoteLegacyStyle(in: &settings)
        let targetID = wasLegacy ? settings.styleLayers.first?.id : id
        guard let targetID,
              let index = settings.styleLayers.firstIndex(where: { $0.id == targetID }) else { return }
        var copy = settings.styleLayers[index]
        copy.id = UUID()
        let baseName = copy.name.hasSuffix(" (Inverted)")
            ? String(copy.name.dropLast(" (Inverted)".count))
            : "\(copy.name) (Inverted)"
        let used = Set(settings.styleLayers.map(\.name))
        if !used.contains(baseName) {
            copy.name = baseName
        } else {
            var n = 2
            while used.contains("\(baseName) \(n)") { n += 1 }
            copy.name = "\(baseName) \(n)"
        }
        SmartMaskEditing.setInverted(!copy.maskInverted, on: &copy)
        settings.styleLayers.insert(copy, at: index + 1)
        edit("Duplicate \(current.name) with Inverted Mask", scope: .styles, grade: settings)
        if stylesDrilledMaskID != nil || copy.isLocalMask {
            drillIntoLocalMask(copy.id)
            openMaskEditor()
        } else {
            selectedStyleLayer = copy.id
        }
        styleBrush.enabled = false
        clearClickHoverPreview()
        viewerRedraw.send()
    }

    // MARK: - Click Mode Interactive Hover & Prompts

    /// Frame-matching tolerance (seconds) for associating video Click prompts with the displayed frame.
    private var clickPromptFrameTolerance: Double {
        guard isVideo else { return .infinity }
        let frameDur = sourceFrameDuration?.seconds
            ?? (videoFrameRate > 0 ? 1.0 / videoFrameRate : 1.0 / 30.0)
        return max(0.02, frameDur * 1.5)
    }

    /// Returns the subset of `config.prompts` anchored at `sourceTime` on video, or all prompts on stills.
    func clickPrompts(in config: SmartMaskConfig, at sourceTime: Double?) -> [SmartMaskPrompt] {
        guard isVideo else { return config.prompts }
        guard let current = sourceTime, current.isFinite else { return [] }
        let tol = clickPromptFrameTolerance
        return config.prompts.filter { prompt in
            let t = prompt.sourceTime ?? config.sourceTime
            guard let t, t.isFinite else { return false }
            return abs(t - current) <= tol
        }
    }

    /// Runs 60 ms debounced SAM 2.1 hover preview at `normalizedPoint` (top-left `[0, 1]^2` source coordinates).
    /// On video, always evaluates on the current displayed frame (never stale Shot 1 `config.sourceTime`).
    func updateClickHoverPreview(normalizedPoint: CGPoint, positive: Bool = true) {
        guard clickMaskOverlayActive,
              smartMaskSession.clickMaskEditing,
              smartMaskSession.clickInputMode == .pointOrBox,
              let asset = selection,
              let layer = activeClickMaskLayer,
              let config = layer.smartMask else {
            clearClickHoverPreview()
            return
        }
        let currentSourceTime = isVideo ? smartMaskSourceTime() : nil
        if isVideo && currentSourceTime == nil {
            clearClickHoverPreview()
            return
        }
        let activePrompts = clickPrompts(in: config, at: currentSourceTime)
        if !positive && activePrompts.isEmpty {
            clearClickHoverPreview()
            return
        }
        let layerID = layer.id
        let gradeSnapshot = grade

        smartMaskSession.hoverTask?.cancel()
        smartMaskSession.hoverTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(60))
            } catch {
                return
            }
            guard let self, !Task.isCancelled,
                  self.selection == asset,
                  self.clickMaskOverlayActive,
                  self.smartMaskSession.clickMaskEditing,
                  self.selectedStyleLayer == layerID else { return }

            let work = Task.detached(priority: .userInitiated) {
                try await SmartMaskResolver.live.previewClickMatte(
                    hoverPoint: normalizedPoint,
                    existingPrompts: activePrompts,
                    positive: positive,
                    source: asset,
                    grade: gradeSnapshot,
                    sourceTime: currentSourceTime
                )
            }
            let result: SmartMatteResult?
            do {
                result = try await withTaskCancellationHandler(
                    operation: { try await work.value },
                    onCancel: { work.cancel() }
                )
            } catch {
                result = nil
            }
            guard !Task.isCancelled,
                  self.selection == asset,
                  self.clickMaskOverlayActive,
                  self.smartMaskSession.clickMaskEditing,
                  self.selectedStyleLayer == layerID,
                  let result else { return }
            self.smartMaskSession.hoverPreviewLayerID = layerID
            self.smartMaskSession.hoverPreviewMatte = result.image
            self.smartMaskSession.hoverPreviewRevision &+= 1
            self.viewerRedraw.send()
        }
    }

    func clearClickHoverPreview() {
        if smartMaskSession.clearHover() {
            viewerRedraw.send()
        }
    }

    /// Commits a positive/negative point or bounding-box prompt onto a `Click` layer through undoable `EditHistory`
    /// immediately so pins appear without delay and rapid consecutive clicks accumulate, then resolves the matte asynchronously.
    func addSmartMaskPrompt(_ kind: SmartMaskPrompt.Kind, to layerID: UUID) {
        clearClickHoverPreview()
        cancelSmartMaskTracking(layerID)
        smartMaskSession.dismissedCutBanners[layerID] = nil
        guard let asset = selection,
              let current = displayedStyleLayer(withID: layerID),
              current.mask == .smart,
              var config = current.smartMask,
              config.kind == .click else { return }
        guard config.promptTokenCount + kind.tokenCount <= SmartMaskPrompt.maximumTokens else { return }
        let previousConfig = config
        let promptTime = isVideo ? smartMaskSourceTime() : nil
        let segID = currentTimelineSegmentID()
        let prompt = SmartMaskPrompt(
            kind: kind,
            sourceTime: promptTime,
            segmentID: segID
        )
        config.prompts.append(prompt)
        if let promptTime {
            config.sourceTime = promptTime
        }
        if let segID {
            config.trackedSegments.removeAll { $0 == segID }
            config.excludedSegments.removeAll { $0 == segID }
        } else {
            config.trackedSegments = []
        }
        if let priorMatte = grade.smartMattes.matte(for: previousConfig),
           priorMatte.track != nil,
           !config.trackedSegments.isEmpty {
            grade.smartMattes.insert(priorMatte, for: config.identity)
        }
        let label: String = switch kind {
        case .point(_, _, true): "Add Mask Point"
        case .point(_, _, false): "Exclude Mask Point"
        case .box: "Add Mask Box"
        }
        guard let targetID = updateStyleLayer(layerID, label, { layer in
            SmartMaskEditing.apply(config, to: &layer)
        }) else { return }
        viewerRedraw.send()
        let committedLayer = displayedStyleLayer(withID: targetID) ?? current
        let autoTrackVideo = isVideo
        runSmartMaskResolution(
            layerID: targetID,
            expectedLayer: committedLayer,
            choice: .click,
            config: config,
            asset: asset,
            label: label,
            onCommitted: autoTrackVideo ? { [weak self] committedID, committedConfig in
                guard let self,
                      self.grade.smartMattes.matte(for: committedConfig)?.isEmpty == false else { return }
                self.trackSmartMask(layerID: committedID, scope: .clip, anchorAtPlayhead: false)
            } : nil
        )
    }

    /// Repositions an existing Click prompt pin to `point` (normalized top-left `[0, 1]^2`) as one undoable edit.
    func moveSmartMaskPrompt(id: UUID, to point: CGPoint, in layerID: UUID) {
        guard point.x.isFinite, point.y.isFinite else { return }
        clearClickHoverPreview()
        cancelSmartMaskTracking(layerID)
        smartMaskSession.dismissedCutBanners[layerID] = nil
        guard let asset = selection,
              let current = displayedStyleLayer(withID: layerID),
              current.mask == .smart,
              var config = current.smartMask,
              config.kind == .click,
              let promptIndex = config.prompts.firstIndex(where: { $0.id == id }) else { return }
        let clampedX = min(1.0, max(0.0, Double(point.x)))
        let clampedY = min(1.0, max(0.0, Double(point.y)))
        let updatedKind: SmartMaskPrompt.Kind
        switch config.prompts[promptIndex].kind {
        case .point(_, _, let positive):
            updatedKind = .point(x: clampedX, y: clampedY, positive: positive)
        case .box(_, _, let width, let height):
            let maxX = max(0.0, 1.0 - width)
            let maxY = max(0.0, 1.0 - height)
            updatedKind = .box(
                x: min(maxX, max(0.0, clampedX - width * 0.5)),
                y: min(maxY, max(0.0, clampedY - height * 0.5)),
                width: width,
                height: height
            )
        }
        guard config.prompts[promptIndex].kind != updatedKind else { return }
        config.prompts[promptIndex].kind = updatedKind
        if let segID = config.prompts[promptIndex].segmentID ?? currentTimelineSegmentID() {
            config.trackedSegments.removeAll { $0 == segID }
        } else {
            config.trackedSegments = []
        }
        guard let targetID = updateStyleLayer(layerID, "Move Mask Point", { layer in
            SmartMaskEditing.apply(config, to: &layer)
        }) else { return }
        viewerRedraw.send()
        let committedLayer = displayedStyleLayer(withID: targetID) ?? current
        let autoTrackVideo = isVideo
        runSmartMaskResolution(
            layerID: targetID,
            expectedLayer: committedLayer,
            choice: .click,
            config: config,
            asset: asset,
            label: "Move Mask Point",
            onCommitted: autoTrackVideo ? { [weak self] committedID, committedConfig in
                guard let self,
                      self.grade.smartMattes.matte(for: committedConfig)?.isEmpty == false else { return }
                self.trackSmartMask(layerID: committedID, scope: .clip, anchorAtPlayhead: false)
            } : nil
        )
    }

    /// Removes one Click prompt pin or box by `id` (undoable) and re-resolves the matte if prompts remain.
    func removeSmartMaskPrompt(id: UUID, from layerID: UUID) {
        clearClickHoverPreview()
        cancelSmartMaskTracking(layerID)
        smartMaskSession.dismissedCutBanners[layerID] = nil
        guard let current = displayedStyleLayer(withID: layerID),
              current.mask == .smart,
              var config = current.smartMask,
              config.kind == .click,
              let promptIndex = config.prompts.firstIndex(where: { $0.id == id }) else { return }
        let removed = config.prompts.remove(at: promptIndex)
        if let segID = removed.segmentID ?? currentTimelineSegmentID() {
            config.trackedSegments.removeAll { $0 == segID }
        } else {
            config.trackedSegments = []
        }
        if config.prompts.isEmpty {
            config.sourceTime = nil
            config.trackedSegments = []
            smartMaskSession.cancelRequest()
            _ = updateStyleLayer(layerID, "Remove Mask Point") { layer in
                SmartMaskEditing.apply(config, to: &layer)
            }
            viewerRedraw.send()
            return
        }
        if isVideo, let currentAnchor = config.sourceTime,
           clickPrompts(in: config, at: currentAnchor).isEmpty {
            config.sourceTime = config.prompts.last?.sourceTime
        }
        guard let targetID = updateStyleLayer(layerID, "Remove Mask Point", { layer in
            SmartMaskEditing.apply(config, to: &layer)
        }) else { return }
        viewerRedraw.send()
        if let asset = selection {
            let committedLayer = displayedStyleLayer(withID: targetID) ?? current
            runSmartMaskResolution(
                layerID: targetID,
                expectedLayer: committedLayer,
                choice: .click,
                config: config,
                asset: asset,
                label: "Remove Mask Point"
            )
        }
    }

    /// Toggles an existing Click point prompt between Include (`+`) and Exclude (`−`) as one undoable edit.
    func toggleSmartMaskPromptPolarity(id: UUID, in layerID: UUID) {
        clearClickHoverPreview()
        cancelSmartMaskTracking(layerID)
        smartMaskSession.dismissedCutBanners[layerID] = nil
        guard let asset = selection,
              let current = displayedStyleLayer(withID: layerID),
              current.mask == .smart,
              var config = current.smartMask,
              config.kind == .click,
              let promptIndex = config.prompts.firstIndex(where: { $0.id == id }),
              case let .point(x, y, positive) = config.prompts[promptIndex].kind else { return }
        config.prompts[promptIndex].kind = .point(x: x, y: y, positive: !positive)
        if let segID = config.prompts[promptIndex].segmentID ?? currentTimelineSegmentID() {
            config.trackedSegments.removeAll { $0 == segID }
        } else {
            config.trackedSegments = []
        }
        let label = positive ? "Switch Mask Point to Exclude" : "Switch Mask Point to Include"
        guard let targetID = updateStyleLayer(layerID, label, { layer in
            SmartMaskEditing.apply(config, to: &layer)
        }) else { return }
        viewerRedraw.send()
        let committedLayer = displayedStyleLayer(withID: targetID) ?? current
        runSmartMaskResolution(
            layerID: targetID,
            expectedLayer: committedLayer,
            choice: .click,
            config: config,
            asset: asset,
            label: label
        )
    }

    /// Converts a Smart Brush scribble (`normalizedPoints` in top-left `[0, 1]^2`) into SAM 2.1 prompts via
    /// `SmartBrushPromptExtractor.extractPrompts(...)` and commits them as one undoable edit.
    func commitSmartBrushStroke(normalizedPoints: [CGPoint], positive: Bool, to layerID: UUID) {
        clearClickHoverPreview()
        cancelSmartMaskTracking(layerID)
        smartMaskSession.dismissedCutBanners[layerID] = nil
        guard !normalizedPoints.isEmpty,
              let asset = selection,
              let current = displayedStyleLayer(withID: layerID),
              current.mask == .smart,
              var config = current.smartMask,
              config.kind == .click else { return }
        let remainingTokens = SmartMaskPrompt.maximumTokens - config.promptTokenCount
        guard remainingTokens > 0 else { return }
        let previousConfig = config
        let promptTime = isVideo ? smartMaskSourceTime() : nil
        let segID = currentTimelineSegmentID()
        let extracted = SmartBrushPromptExtractor.extractPrompts(
            fromNormalizedPoints: normalizedPoints,
            positive: positive,
            sourceTime: promptTime,
            segmentID: segID,
            maxPoints: min(remainingTokens, 5)
        )
        guard !extracted.isEmpty else { return }
        var addedCount = 0
        for prompt in extracted {
            guard prompt.isValid,
                  config.promptTokenCount + prompt.tokenCount <= SmartMaskPrompt.maximumTokens else { continue }
            config.prompts.append(prompt)
            addedCount += 1
        }
        guard addedCount > 0 else { return }
        if let promptTime {
            config.sourceTime = promptTime
        }
        if let segID {
            config.trackedSegments.removeAll { $0 == segID }
            config.excludedSegments.removeAll { $0 == segID }
        } else {
            config.trackedSegments = []
        }
        if let priorMatte = grade.smartMattes.matte(for: previousConfig),
           priorMatte.track != nil,
           !config.trackedSegments.isEmpty {
            grade.smartMattes.insert(priorMatte, for: config.identity)
        }
        let label = positive ? "Smart Brush Include" : "Smart Brush Exclude"
        guard let targetID = updateStyleLayer(layerID, label, { layer in
            SmartMaskEditing.apply(config, to: &layer)
        }) else { return }
        viewerRedraw.send()
        let committedLayer = displayedStyleLayer(withID: targetID) ?? current
        let autoTrackVideo = isVideo
        runSmartMaskResolution(
            layerID: targetID,
            expectedLayer: committedLayer,
            choice: .click,
            config: config,
            asset: asset,
            label: label,
            onCommitted: autoTrackVideo ? { [weak self] committedID, committedConfig in
                guard let self,
                      self.grade.smartMattes.matte(for: committedConfig)?.isEmpty == false else { return }
                self.trackSmartMask(layerID: committedID, scope: .clip, anchorAtPlayhead: false)
            } : nil
        )
    }

    /// All tracked-object layers (`Click` or `Object` smart masks) in stack order.
    var trackedObjectLayers: [StyleLayerDecision] {
        grade.styleLayers.filter { layer in
            guard layer.mask == .smart, let kind = layer.smartMask?.kind else { return false }
            return kind == .click || kind == .object
        }
    }

    /// Currently selected tracked-object layer, or `nil` when Whole Image or a non-object layer is selected.
    var selectedTrackedObjectLayer: StyleLayerDecision? {
        guard let selected = selectedStyleLayerDecision,
              selected.mask == .smart,
              let kind = selected.smartMask?.kind,
              kind == .click || kind == .object else { return nil }
        return selected
    }

    /// Creates a brand-new Click object-mask layer, drills into it, and arms viewer picking (`Plan 107`).
    func addTrackedObjectLayer() {
        addSelectObjectLocalMask()
    }

    /// Unified `+ Add Mask` Choice 1: Subject mask. Creates a Subject Local Mask, drills straight into it,
    /// and automatically starts full-clip tracking (`Follow Motion` ON) on video.
    /// - Parameter inverted: Covers everything but the subject, which is the background.
    func addSubjectLocalMask(inverted: Bool = false) {
        guard let asset = selection else { return }
        prepareForNewLocalMask()

        var settings = grade
        promoteLegacyStyle(in: &settings)
        let name = StyleStackEditing.uniqueLayerName(base: inverted ? "Background Mask" : "Subject Mask", in: settings.styleLayers)
        var refinement = SmartMaskRefinement()
        refinement.invert = inverted
        let config = SmartMaskConfig(
            kind: .subject,
            instances: nil,
            sourceTime: smartMaskSourceTime(),
            refinement: refinement
        )
        let newLayer = StyleLayerDecision(
            name: name,
            styleKey: nil,
            strength: 1.0,
            enabled: true,
            mask: .smart,
            smartMask: config
        )
        settings.styleLayers.append(newLayer)
        edit(inverted ? "Add Background Mask" : "Add Subject Mask", scope: .styles, grade: settings)
        drillIntoLocalMask(newLayer.id)
        if page != .looks { page = .looks }
        openMaskEditor()

        let autoTrackVideo = isVideo
        runSmartMaskResolution(
            layerID: newLayer.id,
            expectedLayer: newLayer,
            choice: .subject,
            config: config,
            asset: asset,
            label: "Mask Subject on \(name)",
            onCommitted: autoTrackVideo ? { [weak self] committedID, committedConfig in
                guard let self,
                      self.grade.smartMattes.matte(for: committedConfig)?.isEmpty == false else { return }
                self.trackSmartMask(layerID: committedID, scope: .clip, anchorAtPlayhead: false)
            } : nil
        )
    }

    /// Unified `+ Add Mask` Choice 2: Select Object mask. Creates a Click/Object Local Mask, drills into it,
    /// activates interactive canvas selection, and auto-tracks on video once seeded.
    func addSelectObjectLocalMask() {
        guard selection != nil else { return }
        prepareForNewLocalMask()

        var settings = grade
        promoteLegacyStyle(in: &settings)
        let name = StyleStackEditing.uniqueLayerName(base: "Object Mask", in: settings.styleLayers)
        var newLayer = StyleLayerDecision(
            name: name,
            styleKey: nil,
            strength: 1.0,
            enabled: true,
            mask: .smart
        )
        newLayer.smartMask = SmartMaskConfig(kind: .click)
        settings.styleLayers.append(newLayer)
        edit("Add Object Mask", scope: .styles, grade: settings)
        drillIntoLocalMask(newLayer.id)
        if page != .looks { page = .looks }
        openMaskEditor(showingSelection: true)
        if !models.isReady(CoreMLSAM2Backend.manifestModelID) {
            smartMaskSession.clickDownloadPromptLayerID = newLayer.id
            status = "Download Subject Masks (SAM 2.1) to select objects by clicking"
            return
        }
        smartMaskSession.overlayExplicitlySet = false
        setClickMaskEditing(true)
        status = "Click an object in the preview to isolate and track it"
    }

    /// Unified `+ Add Mask` Choice 4: Depth mask. Creates a Depth Local Mask with the chosen range preset
    /// (reusing the cached Depth Anything V2 map when available), drills into it, and optionally enters
    /// interactive `Pick on Picture` mode.
    func addDepthLocalMask(
        range: DepthMaskRange = DepthMaskRange(),
        startPicking: Bool = false,
        presetName: String? = nil
    ) {
        guard selection != nil else { return }
        prepareForNewLocalMask()

        var settings = grade
        promoteLegacyStyle(in: &settings)
        let baseName = presetName.map { "\($0) Mask" } ?? "Depth Mask"
        let name = StyleStackEditing.uniqueLayerName(base: baseName, in: settings.styleLayers)
        let config = SmartMaskConfig(
            kind: .depth,
            instances: nil,
            sourceTime: smartMaskSourceTime(),
            refinement: SmartMaskRefinement(),
            depthRange: range
        )
        let newLayer = StyleLayerDecision(
            name: name,
            styleKey: nil,
            strength: 1.0,
            enabled: true,
            mask: .smart,
            smartMask: config
        )
        settings.styleLayers.append(newLayer)
        edit("Add \(baseName)", scope: .styles, grade: settings)
        drillIntoLocalMask(newLayer.id)
        if page != .looks { page = .looks }
        openMaskEditor(showingSelection: true)

        let depthAvailable = depthSession.hasCameraAuxiliaryDepth
            || grade.depthMap != nil
            || models.isReady(CoreMLDepthBackend.manifestModelID)
        if !depthAvailable {
            smartMaskSession.depthDownloadPromptLayerID = newLayer.id
            status = "Download Depth Anything V2 to use depth masks"
            return
        }
        activateDepthMask(for: newLayer.id)
        if startPicking {
            togglePickingDepthMask(for: newLayer.id)
        }
    }

    /// Unified `+ Add Mask` Choice 5: Person or camera auxiliary matte (`Hair`, `Skin`, `Sky`).
    func addPersonOrAuxiliaryLocalMask(kind: SmartMaskKind, name baseTitle: String? = nil,
                                       adjustments: PictureAdjustments? = nil) {
        guard let asset = selection, kind.isSupported else { return }
        prepareForNewLocalMask()

        var settings = grade
        promoteLegacyStyle(in: &settings)
        let baseName = baseTitle ?? "\(kind.title) Mask"
        let name = StyleStackEditing.uniqueLayerName(base: baseName, in: settings.styleLayers)
        let config = SmartMaskConfig(
            kind: kind,
            instances: nil,
            sourceTime: kind.isCameraAuxiliary ? nil : smartMaskSourceTime(),
            refinement: SmartMaskRefinement()
        )
        let newLayer = StyleLayerDecision(
            name: name,
            styleKey: nil,
            strength: 1.0,
            enabled: true,
            mask: .smart,
            smartMask: config,
            adjustments: adjustments
        )
        settings.styleLayers.append(newLayer)
        edit("Add \(baseName)", scope: .styles, grade: settings)
        drillIntoLocalMask(newLayer.id)
        if page != .looks { page = .looks }
        openMaskEditor()

        let autoTrackVideo = isVideo && kind == .person
        runSmartMaskResolution(
            layerID: newLayer.id,
            expectedLayer: newLayer,
            choice: kind == .person ? .person : .subject,
            config: config,
            asset: asset,
            label: "Mask \(kind.title) on \(name)",
            onCommitted: autoTrackVideo ? { [weak self] committedID, committedConfig in
                guard let self,
                      self.grade.smartMattes.matte(for: committedConfig)?.isEmpty == false else { return }
                self.trackSmartMask(layerID: committedID, scope: .clip, anchorAtPlayhead: false)
            } : nil
        )
    }

    /// The camera's own skin matte when the photo has one, otherwise every person found.
    var brightenFaceMaskKind: SmartMaskKind {
        smartMaskSession.availableCameraMattes.contains(.cameraSkin) ? .cameraSkin : .person
    }

    /// Adds a mask over the people in the picture with Exposure already raised, for the most common local edit.
    func addBrightenFaceMask() {
        var adjustments = PictureAdjustments()
        adjustments.exposure = 0.5
        addPersonOrAuxiliaryLocalMask(kind: brightenFaceMaskKind, name: "Brighten Face", adjustments: adjustments)
    }

    /// Opens a mask on what people make masks for: its light sliders. Selection opens too when the mask still needs
    /// something chosen.
    func openMaskEditor(showingSelection: Bool = false) {
        LuttySectionRegistry.open("styles.mask.controls")
        LuttySectionRegistry.open("styles.controls.light")
        if showingSelection { LuttySectionRegistry.open("styles.mask") }
    }

    private func prepareForNewLocalMask() {
        if styleBrush.enabled { endBrushing() }
        if smartMaskSession.clickMaskEditing { setClickMaskEditing(false) }
        if depthSession.depthMaskPickLayerID != nil { endPickingDepthMask() }
        endPickingColour()
        if cropEditing { finishCrop() }
        if retouchEditing { endRetouch() }
        StyleTileHoverController.shared.cancel(in: self)
    }

    // MARK: - Unified Video Motion Tracking (`Follow Motion`, Plan 107)

    /// True when `layerID` is actively tracked or tracking across video frames.
    func isLocalMaskFollowingMotion(_ layerID: UUID) -> Bool {
        guard isVideo, let layer = displayedStyleLayer(withID: layerID) else { return false }
        if smartMaskSession.trackingProgress[layerID] != nil { return true }
        if layer.mask.usesBrush {
            return layer.brushTrack != nil
        }
        if layer.mask == .smart, let kind = layer.smartMask?.kind {
            if kind == .depth {
                return depthSession.analysisProgress != nil || depthTrackRangeSummary() != nil
            }
            return smartMaskTrackHandle(for: layerID) != nil
        }
        return false
    }

    /// Enables or disables motion tracking on `layerID` through one unified `Follow Motion` toggle.
    func setLocalMaskFollowMotion(_ layerID: UUID, enabled: Bool) {
        guard isVideo, let layer = displayedStyleLayer(withID: layerID) else { return }
        if layer.mask.usesBrush {
            if enabled {
                guard !layer.strokes.isEmpty else { return }
                trackBrushLayer(layerID, scope: .clip)
            } else {
                clearBrushTrack(for: layerID)
            }
            return
        }
        guard layer.mask == .smart, let kind = layer.smartMask?.kind, !kind.isCameraAuxiliary else { return }
        if kind == .depth {
            if enabled {
                analyzeVideoDepth(scope: .clip, force: false)
            } else {
                cancelVideoDepthAnalysis()
            }
            return
        }
        if enabled {
            trackSmartMask(layerID: layerID, scope: .clip, anchorAtPlayhead: false)
        } else {
            clearSmartMaskVideoTrack(for: layerID)
        }
    }

    /// Stops tracking and detaches the video `.lmask` track on a smart mask, returning it to a static-frame matte.
    func clearSmartMaskVideoTrack(for layerID: UUID) {
        cancelSmartMaskTracking(layerID)
        guard let current = displayedStyleLayer(withID: layerID),
              current.mask == .smart,
              var config = current.smartMask else { return }
        if let existing = grade.smartMattes.matte(for: config), existing.track != nil {
            let staticImage = existing.resolvedImage(atEditedTime: playhead, timeline: grade.timeline)?.image ?? existing.image
            let staticMatte = SmartMatte(
                key: existing.key,
                image: staticImage,
                instanceCount: existing.instanceCount,
                coverage: existing.coverage,
                frameTime: smartMaskSourceTime() ?? existing.frameTime,
                isEmpty: existing.isEmpty,
                modelID: existing.modelID,
                origin: existing.origin,
                track: nil,
                depthMap: existing.depthMap,
                sourceDuration: existing.sourceDuration
            )
            grade.smartMattes.insert(staticMatte, for: config.identity)
        }
        if !config.trackedSegments.isEmpty {
            config.trackedSegments = []
            _ = updateStyleLayer(layerID, "Stop Following Motion on \(current.name)") { layer in
                SmartMaskEditing.apply(config, to: &layer)
            }
        }
        smartMaskSession.maskTrackRevision &+= 1
        viewerRedraw.send()
    }

    /// True when tracking is lost or interrupted at the current playhead frame (`Plan 107`).
    func isLocalMaskTrackingLostAtPlayhead(_ layerID: UUID) -> Bool {
        guard isVideo else { return false }
        if isObjectTrackLostAtPlayhead(for: layerID) { return true }
        return smartMaskCutBanner(for: layerID) != nil
    }

    /// Single recovery action (`"Click object to re-lock here"`) when tracking drifts or loses lock at the playhead.
    func relockLocalMaskHere(_ layerID: UUID) {
        guard isVideo, let layer = displayedStyleLayer(withID: layerID) else { return }
        if layer.mask.usesBrush {
            trackBrushLayer(layerID, scope: .segment)
            return
        }
        guard layer.mask == .smart, let kind = layer.smartMask?.kind else { return }
        switch kind {
        case .object:
            correctObjectTrackHere(layerID)
        case .click:
            reanchorSmartMaskHere(for: layerID)
            setClickMaskEditing(true)
        case .depth:
            analyzeVideoDepth(scope: .shot, force: true)
        default:
            trackSmartMask(layerID: layerID, scope: .segment, anchorAtPlayhead: true)
        }
    }

    /// Concise inline tracking status string for the `Follow Motion` row and Local Masks chips.
    func localMaskTrackingStatusText(for layer: StyleLayerDecision) -> String? {
        guard isVideo else { return nil }
        if let progress = smartMaskSession.trackingProgress[layer.id] {
            if let frac = progress.fraction, frac.isFinite {
                return "Tracking \(Int((min(1, max(0, frac)) * 100).rounded()))%"
            }
            return "Tracking…"
        }
        if isLocalMaskTrackingLostAtPlayhead(layer.id) {
            return "Tracking lost here"
        }
        if layer.mask.usesBrush {
            if let track = layer.brushTrack {
                let count = track.keyframes.count
                return count == 1 ? "Tracked · 1 frame" : "Tracked · \(count) frames"
            }
            return layer.strokes.isEmpty ? "Paint a stroke to track" : "Fixed in frame"
        }
        if layer.mask == .smart, let kind = layer.smartMask?.kind {
            if kind == .depth {
                if let progress = depthSession.analysisProgress {
                    if let frac = progress.fraction, frac.isFinite {
                        return "Tracking \(Int((min(1, max(0, frac)) * 100).rounded()))%"
                    }
                    return "Tracking…"
                }
                if depthTrackRangeSummary() != nil {
                    return "Tracked"
                }
                return "Static frame"
            }
            if let handle = smartMaskTrackHandle(for: layer.id) {
                let count = handle.frameCount
                return count > 0 ? "Tracked · \(count) frames" : "Tracked"
            }
            return "Static frame"
        }
        return nil
    }

    /// Selects `layerID` and toggles interactive preview picking for that tracked object.
    func togglePickTrackedObject(_ layerID: UUID) {
        guard selection != nil,
              let layer = displayedStyleLayer(withID: layerID),
              layer.mask == .smart,
              let kind = layer.smartMask?.kind else { return }
        if styleBrush.enabled { endBrushing() }
        if cropEditing { finishCrop() }
        if retouchEditing { endRetouch() }
        if selectedStyleLayer != layerID {
            selectStyleLayer(layerID)
        }
        if kind == .object {
            correctObjectTrackHere(layerID)
            return
        }
        if !models.isReady(CoreMLSAM2Backend.manifestModelID) {
            smartMaskSession.clickDownloadPromptLayerID = layerID
            status = "Download Subject Masks (SAM 2.1) to select objects by clicking"
            return
        }
        let next = !smartMaskSession.clickMaskEditing
        setClickMaskEditing(next)
        if next {
            status = "Click to include · ⌥-click to exclude · drag a box"
        }
    }

    /// Assigns (or clears) a style key directly on a tracked-object layer with undo and smart auto-naming.
    func applyStyleKey(_ styleKey: String?, toTrackedObject layerID: UUID) {
        guard selection != nil else { return }
        cancelStylePreview()
        var settings = grade
        promoteLegacyStyle(in: &settings)
        guard let index = settings.styleLayers.firstIndex(where: { $0.id == layerID }) else { return }
        guard settings.styleLayers[index].styleKey != styleKey else { return }

        let priorKey = settings.styleLayers[index].styleKey
        let priorTitle = priorKey.flatMap { titleForStyleKey($0) }
        settings.styleLayers[index].styleKey = styleKey

        let actionLabel: String
        if let styleKey {
            let newTitle = titleForStyleKey(styleKey) ?? URL(fileURLWithPath: styleKey).deletingPathExtension().lastPathComponent
            settings.styleLayers[index].enabled = true
            let currentName = settings.styleLayers[index].name
            let isGenericName = currentName == "Object"
                || currentName.hasPrefix("Object ")
                || currentName == "Click"
                || currentName == "Layer \(index + 1)"
                || (priorTitle.map { currentName == $0 || currentName == "\($0) Object" || currentName == "\($0) · Click" } ?? false)
            if isGenericName {
                settings.styleLayers[index].name = "\(newTitle) Object"
            }
            if smartMaskSession.clickMaskEditing,
               !(settings.styleLayers[index].smartMask?.prompts.isEmpty ?? true) {
                setClickMaskEditing(false)
            }
            actionLabel = "Apply \(newTitle) to \(settings.styleLayers[index].name)"
        } else {
            actionLabel = "Clear Style on \(settings.styleLayers[index].name)"
        }
        edit(actionLabel, scope: .styles, grade: settings)
        if styleKey != nil {
            ensureTrackedObjectVideoTrack(for: layerID)
        }
    }

    /// Starts full-clip video tracking automatically when a video tracked-object layer has prompts
    /// (or a bound object) and isn't tracked or already tracking yet.
    func ensureTrackedObjectVideoTrack(for layerID: UUID) {
        guard isVideo,
              let layer = displayedStyleLayer(withID: layerID),
              layer.mask == .smart,
              let config = layer.smartMask,
              config.kind == .click || config.kind == .object else { return }
        let hasSelection = config.kind == .click
            ? !config.prompts.isEmpty
            : !(config.objectTrack?.keyframes.isEmpty ?? true)
        guard hasSelection,
              !isSmartMaskTracked(layerID),
              smartMaskSession.trackingRuns[layerID] == nil,
              smartMaskSession.pending[layerID] == nil else { return }
        trackSmartMask(layerID: layerID, scope: .clip, anchorAtPlayhead: false)
    }

    /// Resolves a human-readable title for a stock or imported style token.
    func titleForStyleKey(_ key: String) -> String? {
        if let stock = StockLook(rawValue: key) { return stock.title }
        if let match = qualifiedStyleLayerChoices.first(where: { $0.id == key }) { return match.title }
        return looks.first(where: { styleToken($0) == key })?.title
    }

    /// Removes every tracked-object layer in one undoable edit (`Object Tracking` header reset).
    func removeAllTrackedObjectLayers() {
        let trackedIDs = Set(trackedObjectLayers.map(\.id))
        guard !trackedIDs.isEmpty else { return }
        if smartMaskSession.clickMaskEditing {
            setClickMaskEditing(false)
        }
        for id in trackedIDs {
            cancelSmartMaskTracking(id)
        }
        var settings = grade
        settings.styleLayers.removeAll { trackedIDs.contains($0.id) }
        if let selected = selectedStyleLayer, trackedIDs.contains(selected) {
            selectedStyleLayer = settings.styleLayers.last?.id
        }
        edit("Remove Tracked Objects", scope: .styles, grade: settings)
    }

    /// One-click entry: drills into (or creates) a Click object-mask layer and enters viewer Click selection.
    func beginSelectObjectForStyle() {
        guard selection != nil else { return }
        if let existing = selectedTrackedObjectLayer {
            drillIntoLocalMask(existing.id)
            LuttySectionRegistry.open("styles.mask")
            togglePickTrackedObject(existing.id)
            return
        }
        addSelectObjectLocalMask()
    }

    /// Seeks the video playhead back to the frame where `layerID`'s smart mask is anchored.
    func jumpToSmartMaskAnchor(for layerID: UUID) {
        guard isVideo, duration > 0,
              let layer = displayedStyleLayer(withID: layerID),
              layer.mask == .smart,
              let config = layer.smartMask else { return }
        guard let anchorSource = config.sourceTime ?? grade.smartMattes.matte(for: config)?.frameTime,
              anchorSource.isFinite else { return }
        let editedTarget: Double
        if sourceDuration > 0,
           let mapped = grade.timeline.editedTime(forSourceTime: anchorSource, sourceDuration: sourceDuration) {
            editedTarget = mapped
        } else {
            editedTarget = anchorSource
        }
        if playing {
            stopTransport()
        }
        let clamped = min(duration, max(0, editedTarget))
        scrub(to: clamped, precise: true)
    }

    /// Re-anchors `layerID`'s smart mask to the current video playhead frame.
    /// For `Click` masks, preserves other tracked shots' prompts/segments and enters Click prompt-pick mode here.
    func reanchorSmartMaskHere(for layerID: UUID) {
        guard isVideo,
              let asset = selection,
              let current = displayedStyleLayer(withID: layerID),
              current.mask == .smart,
              var config = current.smartMask,
              let currentSource = smartMaskSourceTime(),
              currentSource.isFinite else { return }
        clearClickHoverPreview()
        cancelSmartMaskTracking(layerID)
        smartMaskSession.dismissedCutBanners[layerID] = nil
        let segID = currentTimelineSegmentID()

        if config.kind == .click {
            let previousConfig = config
            let hasOtherTrackedSegments = !config.trackedSegments.filter({ $0 != segID }).isEmpty
            if hasOtherTrackedSegments, let segID {
                config.prompts.removeAll { $0.segmentID == segID }
                config.trackedSegments.removeAll { $0 == segID }
                config.excludedSegments.removeAll { $0 == segID }
            } else {
                config.prompts.removeAll()
                config.trackedSegments = []
                if let segID {
                    config.excludedSegments.removeAll { $0 == segID }
                }
            }
            config.sourceTime = currentSource
            if let priorMatte = grade.smartMattes.matte(for: previousConfig),
               priorMatte.track != nil,
               !config.trackedSegments.isEmpty {
                grade.smartMattes.insert(priorMatte, for: config.identity)
            }
            guard let target = updateStyleLayer(layerID, "Re-anchor Mask Here", { layer in
                SmartMaskEditing.apply(config, to: &layer)
            }) else { return }
            selectedStyleLayer = target
            setClickMaskEditing(true)
            viewerRedraw.send()
            return
        }

        config.sourceTime = currentSource
        if let segID {
            config.trackedSegments.removeAll { $0 == segID }
            config.excludedSegments.removeAll { $0 == segID }
        } else {
            config.trackedSegments = []
        }
        runSmartMaskResolution(
            layerID: layerID,
            expectedLayer: current,
            choice: Self.maskChoice(for: config.kind),
            config: config,
            asset: asset,
            label: "Re-anchor \(config.kind.title) Mask"
        )
    }

    /// Previews one detected Person instance (`1...4`) in the viewer when hovering its chip, or clears hover on `nil`.
    func hoverPersonInstance(_ index: Int?, for layerID: UUID) {
        guard let index, (1...SmartMaskConfig.maximumInstances).contains(index) else {
            if smartMaskSession.hoveredPersonInstance != nil || smartMaskSession.hoverPreviewLayerID == layerID {
                clearClickHoverPreview()
            }
            return
        }
        guard page == .looks,
              let asset = selection,
              let layer = displayedStyleLayer(withID: layerID),
              layer.mask == .smart,
              var config = layer.smartMask,
              config.kind == .person else {
            clearClickHoverPreview()
            return
        }
        if smartMaskSession.hoveredPersonInstance == index,
           smartMaskSession.hoverPreviewLayerID == layerID,
           smartMaskSession.hoverPreviewMatte != nil {
            return
        }
        smartMaskSession.hoveredPersonInstance = index
        config.instances = [index]
        config.refinement = SmartMaskRefinement()
        config.trackedSegments = []

        if let cached = grade.smartMattes.matte(for: config) {
            smartMaskSession.hoverTask?.cancel()
            smartMaskSession.hoverTask = nil
            smartMaskSession.hoverPreviewLayerID = layerID
            smartMaskSession.hoverPreviewMatte = cached.image
            smartMaskSession.hoverPreviewRevision &+= 1
            viewerRedraw.send()
            return
        }

        let previewConfig = config
        let gradeSnapshot = grade
        smartMaskSession.hoverTask?.cancel()
        smartMaskSession.hoverTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                try await SmartMaskResolver.live.matte(for: previewConfig, source: asset, grade: gradeSnapshot)
            }
            let matte: SmartMatte?
            do {
                matte = try await withTaskCancellationHandler(
                    operation: { try await work.value },
                    onCancel: { work.cancel() }
                )
            } catch {
                matte = nil
            }
            guard let self, !Task.isCancelled,
                  self.selection == asset,
                  self.page == .looks,
                  self.smartMaskSession.hoveredPersonInstance == index,
                  let matte, !matte.isEmpty else { return }
            self.smartMaskSession.hoverPreviewLayerID = layerID
            self.smartMaskSession.hoverPreviewMatte = matte.image
            self.smartMaskSession.hoverPreviewRevision &+= 1
            self.viewerRedraw.send()
        }
    }

    /// Copies the smart mask (or brush mask) configuration cleanly from `sourceLayerID` onto `targetLayerID` as one undoable edit.
    func reuseSmartMask(from sourceLayerID: UUID, to targetLayerID: UUID) {
        guard sourceLayerID != targetLayerID,
              let sourceLayer = displayedStyleLayer(withID: sourceLayerID),
              let targetLayer = displayedStyleLayer(withID: targetLayerID),
              sourceLayer.mask != .whole else { return }
        clearClickHoverPreview()
        cancelSmartMaskTracking(targetLayerID)
        smartMaskSession.dismissedCutBanners[targetLayerID] = nil
        if smartMaskSession.pending[targetLayerID] != nil {
            smartMaskSession.cancelRequest()
        }
        if smartMaskSession.objectPickLayerID == targetLayerID {
            smartMaskSession.objectPickLayerID = nil
            smartMaskSession.hoveredObjectIndex = nil
        }
        if smartMaskSession.objectCorrectionLayerID == targetLayerID {
            smartMaskSession.objectCorrectionLayerID = nil
        }
        let label = "Reuse Mask from \(sourceLayer.name)"
        guard let updatedID = updateStyleLayer(targetLayerID, label, { layer in
            switch sourceLayer.mask {
            case .smart:
                if let config = sourceLayer.smartMask {
                    SmartMaskEditing.apply(config, to: &layer)
                    layer.strokes = sourceLayer.strokes
                    layer.brushTrack = nil
                }
            case .brush, .inverseBrush:
                layer.mask = sourceLayer.mask
                layer.smartMask = nil
                layer.strokes = sourceLayer.strokes
                layer.brushTrack = sourceLayer.brushTrack
            case .whole:
                break
            }
        }) else { return }
        if selectedStyleLayer == updatedID {
            endBrushing()
            setClickMaskEditing(false)
        }
        smartMaskSession.status[targetLayerID] = nil
        smartMaskSession.status[updatedID] = nil
        smartMaskSession.maskTrackRevision &+= 1
        viewerRedraw.send()
        _ = targetLayer
    }

    /// Seeks the video playhead from an interactive timeline coverage bar click, optionally surfacing Follow Motion.
    func seekToSmartMaskTime(_ editedTime: Double, promptTrack: Bool = false) {
        guard isVideo, duration > 0, editedTime.isFinite else { return }
        if playing {
            stopTransport()
        }
        let clamped = min(duration, max(0, editedTime))
        scrub(to: clamped, precise: true)
        if promptTrack {
            if let layerID = selectedStyleLayer {
                smartMaskSession.dismissedCutBanners[layerID] = nil
            }
            LuttySectionRegistry.open("styles.mask")
            status = "Playhead moved to untracked span — use Follow Motion to extend the mask."
        }
    }

    /// Persists `"Continue Without Mask"` into `config.excludedSegments` (undoable) in addition to dismissing the banner
    /// so Export's auto-track respects the user's choice.
    func dismissSmartMaskCutBanner(for layerID: UUID, cutSourceSeconds: Double) {
        let key = Int64((cutSourceSeconds * 1000.0).rounded())
        smartMaskSession.dismissedCutBanners[layerID, default: []].insert(key)
        guard let segID = currentTimelineSegmentID(),
              let current = displayedStyleLayer(withID: layerID),
              current.mask == .smart,
              var config = current.smartMask,
              !config.excludedSegments.contains(segID) else { return }
        config.excludedSegments.append(segID)
        _ = updateStyleLayer(layerID, "Continue Without Mask") { layer in
            SmartMaskEditing.apply(config, to: &layer)
        }
        viewerRedraw.send()
    }

    /// Tracks a video brush layer's strokes via `BrushMotionTracker.trackBrush(...)` with progress in the Jobs tray,
    /// storing the resulting parametric `BrushMotionTrack` on `layer.brushTrack` as one undoable edit.
    func trackBrushLayer(_ layerID: UUID, scope: MaskTrackScope = .segment) {
        guard isVideo,
              let asset = selection,
              let current = displayedStyleLayer(withID: layerID),
              current.mask.usesBrush,
              !current.strokes.isEmpty else { return }

        cancelSmartMaskTracking(layerID)
        let anchorTime = current.strokes.compactMap(\.sourceTime).last ?? smartMaskSourceTime() ?? 0
        let strokesSnapshot = current.strokes
        let timelineSnapshot = grade.timeline
        let layerName = current.name

        let runID = UUID()
        let initialStage = scope == .clip ? "Tracking brush across clip…" : "Tracking brush…"
        smartMaskSession.trackingProgress[layerID] = SmartMaskTrackingProgress(
            fraction: 0,
            stage: initialStage,
            scope: scope
        )

        let jobTitle = "Track Brush on \(layerName)"
        let dedupKey = "brush-track:\(asset.standardizedFileURL.path):\(layerID.uuidString)"
        let delayedJob = jobs.startDelayed(
            after: .milliseconds(500),
            jobTitle,
            kind: .analysis,
            detail: initialStage,
            scope: asset.lastPathComponent,
            resumable: false,
            sourceDestination: .picture(file: asset, section: "styles.mask"),
            deduplicationKey: dedupKey,
            isStillValid: { [weak self] in
                self?.smartMaskSession.trackingRuns[layerID]?.runID == runID
            },
            cancellation: { [weak self] in self?.cancelSmartMaskTracking(layerID) }
        )

        let task = Task { [weak self] in
            guard let self else { return }
            let progressCallback: @Sendable (Double) -> Void = { [weak self] fraction in
                let clamped = fraction.isFinite ? min(1, max(0, fraction)) : 0
                Task { @MainActor [weak self] in
                    guard let self,
                          self.smartMaskSession.trackingRuns[layerID]?.runID == runID else { return }
                    self.smartMaskSession.trackingProgress[layerID] = SmartMaskTrackingProgress(
                        fraction: clamped,
                        stage: initialStage,
                        scope: scope
                    )
                    self.smartMaskSession.trackingRuns[layerID]?.delayedJob?.updateFraction(
                        clamped,
                        detail: initialStage
                    )
                }
            }

            let work = Task.detached(priority: .userInitiated) {
                try await BrushMotionTracker.trackBrush(
                    strokes: strokesSnapshot,
                    anchorTime: anchorTime,
                    source: asset,
                    timeline: timelineSnapshot,
                    scope: scope,
                    onProgress: progressCallback
                )
            }

            let outcome: Result<BrushMotionTrack, Error>
            do {
                outcome = .success(try await withTaskCancellationHandler(
                    operation: { try await work.value },
                    onCancel: { work.cancel() }
                ))
            } catch {
                outcome = .failure(error)
            }

            guard self.smartMaskSession.trackingRuns[layerID]?.runID == runID else { return }
            let run = self.smartMaskSession.trackingRuns.removeValue(forKey: layerID)
            self.smartMaskSession.trackingProgress[layerID] = nil

            if Task.isCancelled || self.selection != asset {
                run?.delayedJob?.finish(state: .cancelled)
                return
            }

            switch outcome {
            case .failure(let error):
                if error is CancellationError {
                    run?.delayedJob?.finish(state: .cancelled)
                    return
                }
                self.report(error, doing: "track the brush", unaffected: "The brush still works where it is.",
                            delayed: run?.delayedJob)

            case .success(let brushTrack):
                self.succeeded(doing: "track the brush")
                run?.delayedJob?.finish(state: .completed, detail: "Tracked \(brushTrack.keyframes.count) frames")
                guard let live = self.displayedStyleLayer(withID: layerID),
                      live.mask.usesBrush,
                      !live.strokes.isEmpty else { return }
                _ = self.updateStyleLayer(layerID, "Track Brush on \(live.name)") { layer in
                    layer.brushTrack = brushTrack
                }
                self.smartMaskSession.maskTrackRevision &+= 1
                self.viewerRedraw.send()
                self.announceSmartMaskStatus("Brush tracked across \(brushTrack.keyframes.count) frames.")
            }
        }

        smartMaskSession.trackingRuns[layerID] = SmartMaskSession.TrackingRun(
            runID: runID,
            task: task,
            delayedJob: delayedJob
        )
    }

    /// Clears a motion-tracked brush curve back to a fixed-in-frame brush mask (undoable).
    func clearBrushTrack(for layerID: UUID) {
        cancelSmartMaskTracking(layerID)
        guard let current = displayedStyleLayer(withID: layerID),
              current.brushTrack != nil else { return }
        _ = updateStyleLayer(layerID, "Clear Brush Track") { layer in
            layer.brushTrack = nil
        }
        smartMaskSession.maskTrackRevision &+= 1
        viewerRedraw.send()
    }

    /// Removes the last prompt from a `Click` layer (undoable) and re-resolves the matte.
    func undoLastSmartMaskPrompt(on layerID: UUID) {
        clearClickHoverPreview()
        cancelSmartMaskTracking(layerID)
        smartMaskSession.dismissedCutBanners[layerID] = nil
        guard let current = displayedStyleLayer(withID: layerID),
              current.mask == .smart,
              var config = current.smartMask,
              config.kind == .click,
              !config.prompts.isEmpty else { return }
        let removed = config.prompts.removeLast()
        if let segID = removed.segmentID ?? currentTimelineSegmentID() {
            config.trackedSegments.removeAll { $0 == segID }
        } else {
            config.trackedSegments = []
        }
        if config.prompts.isEmpty {
            config.sourceTime = nil
            config.trackedSegments = []
            smartMaskSession.cancelRequest()
            _ = updateStyleLayer(layerID, "Undo Mask Point") { layer in
                SmartMaskEditing.apply(config, to: &layer)
            }
            if selectedStyleLayer == layerID {
                smartMaskSession.clickMaskEditing = true
            }
            viewerRedraw.send()
        } else {
            if isVideo, let currentAnchor = config.sourceTime,
               clickPrompts(in: config, at: currentAnchor).isEmpty {
                config.sourceTime = config.prompts.last?.sourceTime
            }
            guard let targetID = updateStyleLayer(layerID, "Undo Mask Point", { layer in
                SmartMaskEditing.apply(config, to: &layer)
            }) else { return }
            viewerRedraw.send()
            if let asset = selection {
                let committedLayer = displayedStyleLayer(withID: targetID) ?? current
                runSmartMaskResolution(
                    layerID: targetID,
                    expectedLayer: committedLayer,
                    choice: .click,
                    config: config,
                    asset: asset,
                    label: "Undo Mask Point"
                )
            }
        }
    }

    /// Clears all prompts on a `Click` layer (undoable).
    func clearSmartMaskPrompts(on layerID: UUID) {
        clearClickHoverPreview()
        cancelSmartMaskTracking(layerID)
        smartMaskSession.dismissedCutBanners[layerID] = nil
        smartMaskSession.cancelRequest()
        guard let current = displayedStyleLayer(withID: layerID),
              current.mask == .smart,
              var config = current.smartMask,
              config.kind == .click,
              !config.prompts.isEmpty else { return }
        config.prompts.removeAll()
        config.sourceTime = nil
        config.trackedSegments = []
        _ = updateStyleLayer(layerID, "Clear Mask Points") { layer in
            SmartMaskEditing.apply(config, to: &layer)
        }
        if selectedStyleLayer == layerID {
            smartMaskSession.clickMaskEditing = true
        }
        viewerRedraw.send()
    }

    /// Toggles `Fine Edges` guided-filter refinement on a smart mask layer (undoable).
    func setSmartMaskFineEdges(_ enabled: Bool, on layerID: UUID) {
        guard let current = displayedStyleLayer(withID: layerID),
              current.mask == .smart,
              var config = current.smartMask,
              config.refinement.fineEdges != enabled else { return }
        config.refinement.fineEdges = enabled
        let label = (enabled ? "Enable" : "Disable") + " Fine Edges on \(current.name)"
        _ = updateStyleLayer(layerID, label) { layer in
            SmartMaskEditing.apply(config, to: &layer)
        }
        viewerRedraw.send()
    }

    // MARK: - Video Tracking & BackgroundJobs Integration

    /// Tracks a video smart mask across `scope` (`.segment` or `.clip`), reporting progress in place and
    /// registering in `BackgroundJobs` (`.analysis`) after 500 ms with cancellation support.
    func trackSmartMask(layerID: UUID, scope: MaskTrackScope, anchorAtPlayhead: Bool = false) {
        guard isVideo,
              let asset = selection,
              let current = displayedStyleLayer(withID: layerID),
              current.mask == .smart,
              var config = current.smartMask,
              config.kind.isSupported,
              !config.kind.isCameraAuxiliary else { return }
        if config.kind == .object {
            trackObjectMask(layerID: layerID, scope: scope, forceRetrack: anchorAtPlayhead)
            return
        }
        if config.kind == .click && config.prompts.isEmpty { return }

        let currentSourceTime = smartMaskSourceTime()
        let activeSegmentID = currentTimelineSegmentID()

        // Multi-shot Click `Re-track Here`: when invoked after a cut on a frame with no prompts for this shot,
        // enter prompt-pick mode at the playhead WITHOUT clearing Shot 1's tracked segments or prompts.
        if config.kind == .click && anchorAtPlayhead && clickPrompts(in: config, at: currentSourceTime).isEmpty {
            cancelSmartMaskTracking(layerID)
            clearClickHoverPreview()
            smartMaskSession.dismissedCutBanners[layerID] = nil
            if let activeSegmentID, config.excludedSegments.contains(activeSegmentID) {
                config.excludedSegments.removeAll { $0 == activeSegmentID }
                _ = updateStyleLayer(layerID, "Re-track Shot") { layer in
                    SmartMaskEditing.apply(config, to: &layer)
                }
            }
            selectedStyleLayer = layerID
            if styleBrush.enabled { endBrushing() }
            setClickMaskEditing(true)
            status = "Click or brush the object in this shot, then turn on Follow Motion."
            announceSmartMaskStatus("Select the object in this shot to re-track.")
            viewerRedraw.send()
            return
        }

        cancelSmartMaskTracking(layerID)
        clearClickHoverPreview()
        smartMaskSession.dismissedCutBanners[layerID] = nil

        if scope == .clip {
            config.excludedSegments = []
        } else if let activeSegmentID {
            config.excludedSegments.removeAll { $0 == activeSegmentID }
        }

        let anchorTime: Double? = anchorAtPlayhead ? currentSourceTime : (config.sourceTime ?? currentSourceTime)
        if anchorAtPlayhead, let anchorTime {
            config.sourceTime = anchorTime
        }

        let runID = UUID()
        let initialStage = scope == .clip ? "Tracking whole clip…" : "Tracking shot…"
        smartMaskSession.trackingProgress[layerID] = SmartMaskTrackingProgress(
            fraction: 0,
            stage: initialStage,
            scope: scope
        )

        let jobTitle = "Track \(config.kind.title) Mask"
        let canonicalAsset = asset.resolvingSymlinksInPath().standardizedFileURL
        let dedupKey = "smartmask-track:\(asset.standardizedFileURL.path):\(layerID.uuidString)"
        let delayedJob = jobs.startDelayed(
            after: .milliseconds(500),
            jobTitle,
            kind: .analysis,
            detail: initialStage,
            scope: asset.lastPathComponent,
            resumable: true,
            sourceDestination: .picture(file: asset, section: "styles.mask"),
            deduplicationKey: dedupKey,
            pauseControls: BackgroundJob.PauseControls(
                onPause: { [weak self] in
                    self?.controlSmartMaskTrackingScheduler(layerID: layerID, title: jobTitle, canonicalAsset: canonicalAsset, action: .pause)
                },
                onResume: { [weak self] in
                    self?.controlSmartMaskTrackingScheduler(layerID: layerID, title: jobTitle, canonicalAsset: canonicalAsset, action: .resume)
                },
                onRunNow: { [weak self] in
                    self?.controlSmartMaskTrackingScheduler(layerID: layerID, title: jobTitle, canonicalAsset: canonicalAsset, action: .runNow)
                }
            ),
            isStillValid: { [weak self] in
                self?.smartMaskSession.trackingRuns[layerID]?.runID == runID
            },
            cancellation: { [weak self] in self?.cancelSmartMaskTracking(layerID) }
        )

        let gradeSnapshot = grade
        let sourceDur = sourceDuration
        let expectedConfig = config

        let task = Task { [weak self] in
            guard let self else { return }

            let handlerID = await AnalysisScheduler.shared.addEventHandler { [weak self] eventJobID, event in
                switch event {
                case .queued, .started, .paused, .resumed:
                    break
                default:
                    return
                }
                Task { @MainActor [weak self] in
                    guard let self,
                          self.smartMaskSession.trackingRuns[layerID]?.runID == runID else { return }
                    if self.smartMaskSession.trackingRuns[layerID]?.schedulerJobID == nil {
                        let active = await AnalysisScheduler.shared.activeJobs()
                        guard self.smartMaskSession.trackingRuns[layerID]?.runID == runID else { return }
                        if active.contains(where: {
                            $0.id == eventJobID
                                && $0.title == jobTitle
                                && $0.sourceURL.resolvingSymlinksInPath().standardizedFileURL == canonicalAsset
                        }) {
                            self.smartMaskSession.trackingRuns[layerID]?.schedulerJobID = eventJobID
                        }
                    }
                    guard self.smartMaskSession.trackingRuns[layerID]?.schedulerJobID == eventJobID else { return }
                    switch event {
                    case .paused(let rawReason):
                        self.smartMaskSession.trackingRuns[layerID]?.delayedJob?.markPaused(reason: rawReason.pauseReason)
                    case .resumed:
                        self.smartMaskSession.trackingRuns[layerID]?.delayedJob?.markResumed()
                    default:
                        break
                    }
                }
            }
            if self.smartMaskSession.trackingRuns[layerID]?.runID == runID {
                self.smartMaskSession.trackingRuns[layerID]?.schedulerEventHandlerID = handlerID
            } else {
                await AnalysisScheduler.shared.removeEventHandler(handlerID)
                return
            }

            let progressCallback: @Sendable (AnalysisProgress) -> Void = { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.smartMaskSession.trackingRuns[layerID]?.runID == runID else { return }
                    self.smartMaskSession.trackingProgress[layerID] = SmartMaskTrackingProgress(
                        fraction: progress.fraction,
                        stage: progress.stage,
                        scope: scope
                    )
                    self.smartMaskSession.trackingRuns[layerID]?.delayedJob?.updateFraction(
                        progress.fraction,
                        detail: progress.stage
                    )
                }
            }

            let work = Task.detached(priority: .userInitiated) {
                try await SmartMaskResolver.live.track(
                    config: expectedConfig,
                    source: asset,
                    grade: gradeSnapshot,
                    scope: scope,
                    anchorSourceTime: anchorTime,
                    priority: .interactive,
                    scheduler: .shared,
                    forceRetrack: anchorAtPlayhead,
                    onProgress: progressCallback
                )
            }

            let outcome: Result<MaskTrackResult, Error>
            do {
                outcome = .success(try await withTaskCancellationHandler(
                    operation: { try await work.value },
                    onCancel: { work.cancel() }
                ))
            } catch {
                outcome = .failure(error)
            }

            await AnalysisScheduler.shared.removeEventHandler(handlerID)

            guard self.smartMaskSession.trackingRuns[layerID]?.runID == runID else { return }
            let run = self.smartMaskSession.trackingRuns.removeValue(forKey: layerID)
            self.smartMaskSession.trackingProgress[layerID] = nil

            if Task.isCancelled || self.selection != asset {
                run?.delayedJob?.finish(state: .cancelled)
                return
            }

            switch outcome {
            case .failure(let error):
                if error is CancellationError {
                    run?.delayedJob?.finish(state: .cancelled)
                    return
                }
                let failure = FailureText(doing: "track the mask", unaffected: "The mask is unchanged.", error: error)
                self.report(failure, delayed: run?.delayedJob)
                if let live = self.displayedStyleLayer(withID: layerID) {
                    self.smartMaskSession.status[layerID] = .failed(reason: failure.text, tag: .init(layer: live), config: expectedConfig)
                }

            case .success(let result):
                self.succeeded(doing: "track the mask")
                run?.delayedJob?.finish(state: .completed, detail: "Tracked \(result.framesTracked) frames")
                guard let live = self.displayedStyleLayer(withID: layerID),
                      live.mask == .smart,
                      var updatedConfig = live.smartMask,
                      updatedConfig.kind == expectedConfig.kind,
                      updatedConfig.identity.prompts == expectedConfig.identity.prompts,
                      updatedConfig.identity.instances == expectedConfig.identity.instances else { return }

                if anchorAtPlayhead, let anchorTime {
                    updatedConfig.sourceTime = anchorTime
                }
                if scope == .clip {
                    updatedConfig.trackedSegments = result.trackedSegmentIDs
                    updatedConfig.excludedSegments = []
                } else {
                    var mergedSegments = updatedConfig.trackedSegments
                    for segID in result.trackedSegmentIDs where !mergedSegments.contains(segID) {
                        mergedSegments.append(segID)
                    }
                    updatedConfig.trackedSegments = mergedSegments
                    updatedConfig.excludedSegments.removeAll { result.trackedSegmentIDs.contains($0) }
                }

                let sourceDurCM: CMTime? = sourceDur > 0
                    ? CMTime(seconds: sourceDur, preferredTimescale: 600_000)
                    : nil
                let baseMatte = self.grade.smartMattes.matte(for: updatedConfig)
                    ?? self.grade.smartMattes.matte(for: expectedConfig)
                let fallbackImage = baseMatte?.image ?? result.handle.decodeFrame(at: 0)
                if let fallbackImage {
                    let trackedMatte = SmartMatte(
                        key: baseMatte?.key ?? result.handle.key,
                        image: fallbackImage,
                        instanceCount: baseMatte?.instanceCount ?? 1,
                        coverage: baseMatte?.coverage ?? 0.5,
                        frameTime: updatedConfig.sourceTime ?? baseMatte?.frameTime,
                        isEmpty: result.handle.frameCount == 0,
                        modelID: result.modelID,
                        origin: baseMatte?.origin ?? .model,
                        track: result.handle,
                        sourceDuration: sourceDurCM
                    )
                    self.grade.smartMattes.insert(trackedMatte, for: updatedConfig.identity)
                }

                if live.smartMask != updatedConfig {
                    _ = self.updateStyleLayer(layerID, "Track \(updatedConfig.kind.title) Mask") { layer in
                        SmartMaskEditing.apply(updatedConfig, to: &layer)
                    }
                }
                self.smartMaskSession.status[layerID] = nil
                self.smartMaskSession.maskTrackRevision &+= 1
                self.viewerRedraw.send()
                self.announceSmartMaskStatus("Tracked \(result.framesTracked) frames.")
            }
        }

        smartMaskSession.trackingRuns[layerID] = SmartMaskSession.TrackingRun(
            runID: runID,
            task: task,
            delayedJob: delayedJob
        )
    }

    func cancelSmartMaskTracking(_ layerID: UUID) {
        smartMaskSession.cancelTracking(for: layerID, finishingJobs: jobs)
    }

    // MARK: - Object Video Tracking & Correction (Plan 15 Stage 3)

    /// True when `id` currently has a resolved tracked video matte handle in `grade.smartMattes`.
    func isSmartMaskTracked(_ id: UUID) -> Bool {
        smartMaskTrackHandle(for: id) != nil
    }

    /// Tracks a video `.object` smart mask across `scope` (`.segment` or `.clip`) via `SmartMaskResolver.trackObject`,
    /// reusing the existing status-row progress, `BackgroundJobs`, `AnalysisScheduler` pause/resume, and cancel flows.
    func trackObjectMask(layerID: UUID, scope: MaskTrackScope, forceRetrack: Bool = false) {
        guard isVideo,
              let asset = selection,
              let current = displayedStyleLayer(withID: layerID),
              current.mask == .smart,
              let config = current.smartMask,
              config.kind == .object,
              let objectTrack = config.objectTrack,
              !objectTrack.keyframes.isEmpty else { return }

        let anchorTime: Double? = forceRetrack
            ? (smartMaskSourceTime() ?? config.sourceTime ?? objectTrack.keyframes.first?.sourceTime)
            : (config.sourceTime ?? objectTrack.keyframes.first?.sourceTime ?? smartMaskSourceTime())
        let jobTitle = "Track \(objectTrack.name)"
        let initialStage = scope == .clip
            ? "Tracking \(objectTrack.name) across clip…"
            : "Tracking \(objectTrack.name)…"
        let gradeSnapshot = grade
        let expectedConfig = config

        runObjectTrackingTask(
            layerID: layerID,
            asset: asset,
            expectedConfig: expectedConfig,
            scope: scope,
            jobTitle: jobTitle,
            initialStage: initialStage,
            commitConfigUpdate: true,
            commitLabel: "Track \(objectTrack.name)"
        ) { progressCallback in
            try await SmartMaskResolver.live.trackObject(
                config: expectedConfig,
                source: asset,
                grade: gradeSnapshot,
                scope: scope,
                anchorSourceTime: anchorTime,
                priority: .interactive,
                scheduler: .shared,
                forceRetrack: forceRetrack,
                onProgress: progressCallback
            )
        }
    }

    /// Arms `Correct Here…` at the current playhead frame: pauses playback, selects `layerID`, and runs single-frame
    /// detection so clicking any detected box (or chip) appends a `.correction` keyframe and re-propagates the
    /// neighbouring interval only.
    func correctObjectTrackHere(_ layerID: UUID) {
        guard isVideo,
              selection != nil,
              let current = displayedStyleLayer(withID: layerID),
              current.mask == .smart,
              let config = current.smartMask,
              config.kind == .object,
              config.objectTrack != nil else { return }
        if playing {
            stopTransport()
        }
        clearClickHoverPreview()
        if styleBrush.enabled {
            cancelPendingStickyStrokes(resetToPaint: true)
            styleBrush.enabled = false
            endBrushOverlayDefault()
        }
        if depthSession.depthMaskPickLayerID != nil {
            endPickingDepthMask()
        }
        endPickingColour()
        selectedStyleLayer = layerID
        smartMaskSession.objectCorrectionLayerID = layerID
        smartMaskSession.hoveredObjectIndex = nil
        findObjects(for: layerID)
        viewerRedraw.send()
    }

    /// Seeks the playhead to `editedTime` (start of a clicked Lost span) and arms `Correct Here…` for `layerID`.
    func seekToLostObjectSpan(layerID: UUID, editedTime: Double) {
        guard isVideo, duration > 0 else { return }
        if playing {
            stopTransport()
        }
        let clamped = min(duration, max(0, editedTime))
        scrub(to: clamped, precise: true)
        correctObjectTrackHere(layerID)
    }

    /// Commits ONE undoable `"Correct Object Track"` edit appending a `.correction` keyframe for `detected` at the
    /// current playhead time, then re-propagates only the neighbouring keyframe interval via `ObjectTracker.trackCorrection`.
    private func applyObjectCorrection(layerID: UUID, detected: DetectedObject) {
        guard isVideo,
              let asset = selection,
              let current = displayedStyleLayer(withID: layerID),
              current.mask == .smart,
              let oldConfig = current.smartMask,
              oldConfig.kind == .object,
              var track = oldConfig.objectTrack,
              detected.isValid else {
            smartMaskSession.objectCorrectionLayerID = nil
            return
        }

        smartMaskSession.objectCorrectionLayerID = nil
        smartMaskSession.objectPickLayerID = nil
        smartMaskSession.hoveredObjectIndex = nil
        clearClickHoverPreview()
        cancelSmartMaskTracking(layerID)
        smartMaskSession.dismissedCutBanners[layerID] = nil

        let priorTrack = grade.smartMattes.matte(for: oldConfig)?.track
        let priorSidecar = smartMaskSession.objectTrackSidecars[oldConfig.identity]

        let resolvedSourceTime = detected.sourceTime ?? smartMaskSourceTime() ?? 0
        let keyframeTime = max(0, resolvedSourceTime)
        let box = detected.bounds
        let boxPrompt = SmartMaskPrompt(
            kind: .box(x: box.x, y: box.y, width: box.width, height: box.height),
            sourceTime: keyframeTime,
            segmentID: currentTimelineSegmentID()
        )
        let keyframe = ObjectKeyframe(
            sourceTime: keyframeTime,
            seed: .correction,
            prompts: [boxPrompt],
            bounds: box
        )
        track.keyframes = Self.upsertingStickyKeyframe(keyframe, into: track.keyframes)

        do {
            try track.validate()
        } catch {
            let failure = FailureText(doing: "correct the mask", unaffected: "The mask is unchanged.", error: error)
            smartMaskSession.status[layerID] = .failed(reason: failure.text, tag: .init(layer: current), config: nil)
            report(failure)
            return
        }
        succeeded(doing: "correct the mask")

        var newConfig = oldConfig
        newConfig.sourceTime = keyframeTime
        newConfig.objectTrack = track

        guard let targetID = updateStyleLayer(layerID, "Correct Object Track", { layer in
            SmartMaskEditing.apply(newConfig, to: &layer)
        }) else { return }
        viewerRedraw.send()

        runObjectTrackCorrection(
            layerID: targetID,
            asset: asset,
            oldConfig: oldConfig,
            newConfig: newConfig,
            correctionSourceTime: keyframeTime,
            priorTrack: priorTrack,
            priorSidecar: priorSidecar
        )
    }

    /// Runs bounded `ObjectTracker.trackCorrection` over the neighbour interval of `correctionSourceTime`, splicing
    /// into `priorTrack`/`priorSidecar` without creating a second undo entry.
    private func runObjectTrackCorrection(
        layerID: UUID,
        asset: URL,
        oldConfig: SmartMaskConfig,
        newConfig: SmartMaskConfig,
        correctionSourceTime: Double,
        priorTrack: MaskTrackHandle?,
        priorSidecar: ObjectTrackSidecar?
    ) {
        guard let objectTrack = newConfig.objectTrack else { return }
        let scope = objectTrack.scope
        let jobTitle = "Track \(objectTrack.name)"
        let initialStage = "Correcting \(objectTrack.name)…"
        let gradeSnapshot = grade

        runObjectTrackingTask(
            layerID: layerID,
            asset: asset,
            expectedConfig: newConfig,
            scope: scope,
            jobTitle: jobTitle,
            initialStage: initialStage,
            commitConfigUpdate: false,
            commitLabel: "Correct Object Track"
        ) { progressCallback in
            let baseTrack: MaskTrackHandle?
            if let priorTrack {
                baseTrack = priorTrack
            } else {
                baseTrack = await SmartMaskResolver.live.cachedTrack(
                    for: oldConfig, source: asset, grade: gradeSnapshot
                )
            }
            let baseSidecar: ObjectTrackSidecar?
            if let priorSidecar {
                baseSidecar = priorSidecar
            } else {
                baseSidecar = await SmartMaskResolver.live.objectTrackSidecar(
                    for: oldConfig, source: asset, grade: gradeSnapshot
                )
            }
            return try await ObjectTracker.trackCorrection(
                config: newConfig,
                source: asset,
                grade: gradeSnapshot,
                correctionSourceTime: correctionSourceTime,
                scope: scope,
                priority: .interactive,
                scheduler: .shared,
                existingTrack: baseTrack,
                existingSidecar: baseSidecar,
                onProgress: progressCallback
            )
        }
    }

    private func runObjectTrackingTask(
        layerID: UUID,
        asset: URL,
        expectedConfig: SmartMaskConfig,
        scope: MaskTrackScope,
        jobTitle: String,
        initialStage: String,
        commitConfigUpdate: Bool,
        commitLabel: String,
        work operation: @escaping @Sendable (@escaping @Sendable (AnalysisProgress) -> Void) async throws -> ObjectTrackResult
    ) {
        cancelSmartMaskTracking(layerID)
        clearClickHoverPreview()
        smartMaskSession.dismissedCutBanners[layerID] = nil
        if smartMaskSession.objectCorrectionLayerID == layerID {
            smartMaskSession.objectCorrectionLayerID = nil
        }

        let runID = UUID()
        smartMaskSession.trackingProgress[layerID] = SmartMaskTrackingProgress(
            fraction: 0,
            stage: initialStage,
            scope: scope
        )

        let canonicalAsset = asset.resolvingSymlinksInPath().standardizedFileURL
        let dedupKey = "smartmask-track:\(asset.standardizedFileURL.path):\(layerID.uuidString)"
        let delayedJob = jobs.startDelayed(
            after: .milliseconds(500),
            jobTitle,
            kind: .analysis,
            detail: initialStage,
            scope: asset.lastPathComponent,
            resumable: true,
            sourceDestination: .picture(file: asset, section: "styles.mask"),
            deduplicationKey: dedupKey,
            pauseControls: BackgroundJob.PauseControls(
                onPause: { [weak self] in
                    self?.controlSmartMaskTrackingScheduler(layerID: layerID, title: jobTitle, canonicalAsset: canonicalAsset, action: .pause)
                },
                onResume: { [weak self] in
                    self?.controlSmartMaskTrackingScheduler(layerID: layerID, title: jobTitle, canonicalAsset: canonicalAsset, action: .resume)
                },
                onRunNow: { [weak self] in
                    self?.controlSmartMaskTrackingScheduler(layerID: layerID, title: jobTitle, canonicalAsset: canonicalAsset, action: .runNow)
                }
            ),
            isStillValid: { [weak self] in
                self?.smartMaskSession.trackingRuns[layerID]?.runID == runID
            },
            cancellation: { [weak self] in self?.cancelSmartMaskTracking(layerID) }
        )

        let sourceDur = sourceDuration

        let task = Task { [weak self] in
            guard let self else { return }

            let handlerID = await AnalysisScheduler.shared.addEventHandler { [weak self] eventJobID, event in
                switch event {
                case .queued, .started, .paused, .resumed:
                    break
                default:
                    return
                }
                Task { @MainActor [weak self] in
                    guard let self,
                          self.smartMaskSession.trackingRuns[layerID]?.runID == runID else { return }
                    if self.smartMaskSession.trackingRuns[layerID]?.schedulerJobID == nil {
                        let active = await AnalysisScheduler.shared.activeJobs()
                        guard self.smartMaskSession.trackingRuns[layerID]?.runID == runID else { return }
                        if active.contains(where: {
                            $0.id == eventJobID
                                && $0.title == jobTitle
                                && $0.sourceURL.resolvingSymlinksInPath().standardizedFileURL == canonicalAsset
                        }) {
                            self.smartMaskSession.trackingRuns[layerID]?.schedulerJobID = eventJobID
                        }
                    }
                    guard self.smartMaskSession.trackingRuns[layerID]?.schedulerJobID == eventJobID else { return }
                    switch event {
                    case .paused(let rawReason):
                        self.smartMaskSession.trackingRuns[layerID]?.delayedJob?.markPaused(reason: rawReason.pauseReason)
                    case .resumed:
                        self.smartMaskSession.trackingRuns[layerID]?.delayedJob?.markResumed()
                    default:
                        break
                    }
                }
            }
            if self.smartMaskSession.trackingRuns[layerID]?.runID == runID {
                self.smartMaskSession.trackingRuns[layerID]?.schedulerEventHandlerID = handlerID
            } else {
                await AnalysisScheduler.shared.removeEventHandler(handlerID)
                return
            }

            let progressCallback: @Sendable (AnalysisProgress) -> Void = { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.smartMaskSession.trackingRuns[layerID]?.runID == runID else { return }
                    self.smartMaskSession.trackingProgress[layerID] = SmartMaskTrackingProgress(
                        fraction: progress.fraction,
                        stage: progress.stage,
                        scope: scope
                    )
                    self.smartMaskSession.trackingRuns[layerID]?.delayedJob?.updateFraction(
                        progress.fraction,
                        detail: progress.stage
                    )
                }
            }

            let work = Task.detached(priority: .userInitiated) {
                try await operation(progressCallback)
            }

            let outcome: Result<ObjectTrackResult, Error>
            do {
                outcome = .success(try await withTaskCancellationHandler(
                    operation: { try await work.value },
                    onCancel: { work.cancel() }
                ))
            } catch {
                outcome = .failure(error)
            }

            await AnalysisScheduler.shared.removeEventHandler(handlerID)

            guard self.smartMaskSession.trackingRuns[layerID]?.runID == runID else { return }
            let run = self.smartMaskSession.trackingRuns.removeValue(forKey: layerID)
            self.smartMaskSession.trackingProgress[layerID] = nil

            if Task.isCancelled || self.selection != asset {
                run?.delayedJob?.finish(state: .cancelled)
                return
            }

            switch outcome {
            case .failure(let error):
                if error is CancellationError {
                    run?.delayedJob?.finish(state: .cancelled)
                    return
                }
                let failure = FailureText(doing: "track the mask", unaffected: "The mask is unchanged.", error: error)
                self.report(failure, delayed: run?.delayedJob)
                if let live = self.displayedStyleLayer(withID: layerID) {
                    self.smartMaskSession.status[layerID] = .failed(reason: failure.text, tag: .init(layer: live), config: expectedConfig)
                }

            case .success(let result):
                self.succeeded(doing: "track the mask")
                run?.delayedJob?.finish(state: .completed, detail: "Tracked \(result.framesTracked) frames")
                guard let live = self.displayedStyleLayer(withID: layerID),
                      live.mask == .smart,
                      var updatedConfig = live.smartMask,
                      updatedConfig.kind == .object,
                      updatedConfig.identity.objectTrack == expectedConfig.identity.objectTrack else { return }

                if commitConfigUpdate {
                    updatedConfig.trackedSegments = result.trackedSegmentIDs
                    updatedConfig.objectTrack?.scope = scope
                }

                let sourceDurCM: CMTime? = sourceDur > 0
                    ? CMTime(seconds: sourceDur, preferredTimescale: 600_000)
                    : nil
                let baseMatte = self.grade.smartMattes.matte(for: updatedConfig)
                    ?? self.grade.smartMattes.matte(for: expectedConfig)
                let fallbackImage = baseMatte?.image ?? result.handle.decodeFrame(at: 0)
                if let fallbackImage {
                    let trackedMatte = SmartMatte(
                        key: baseMatte?.key ?? result.handle.key,
                        image: fallbackImage,
                        instanceCount: baseMatte?.instanceCount ?? 1,
                        coverage: baseMatte?.coverage ?? 0.5,
                        frameTime: updatedConfig.sourceTime ?? baseMatte?.frameTime,
                        isEmpty: result.handle.frameCount == 0,
                        modelID: result.modelID,
                        origin: baseMatte?.origin ?? .model,
                        track: result.handle,
                        sourceDuration: sourceDurCM
                    )
                    self.grade.smartMattes.insert(trackedMatte, for: updatedConfig.identity)
                }
                self.smartMaskSession.objectTrackSidecars[updatedConfig.identity] = result.sidecar

                if commitConfigUpdate, live.smartMask != updatedConfig {
                    _ = self.updateStyleLayer(layerID, commitLabel) { layer in
                        SmartMaskEditing.apply(updatedConfig, to: &layer)
                    }
                }
                self.smartMaskSession.status[layerID] = nil
                self.smartMaskSession.maskTrackRevision &+= 1
                self.viewerRedraw.send()
                let lostCount = result.lostRanges.count
                if lostCount > 0 {
                    let noun = lostCount == 1 ? "lost span" : "lost spans"
                    self.announceSmartMaskStatus("Tracked \(result.framesTracked) frames, \(lostCount) \(noun).")
                } else {
                    self.announceSmartMaskStatus("Tracked \(result.framesTracked) frames.")
                }
            }
        }

        smartMaskSession.trackingRuns[layerID] = SmartMaskSession.TrackingRun(
            runID: runID,
            task: task,
            delayedJob: delayedJob
        )
    }

    private enum SmartMaskSchedulerAction {
        case pause, resume, runNow
    }

    private func controlSmartMaskTrackingScheduler(
        layerID: UUID,
        title: String,
        canonicalAsset: URL,
        action: SmartMaskSchedulerAction
    ) {
        let cachedID = smartMaskSession.trackingRuns[layerID]?.schedulerJobID
        Task {
            let targetID: UUID?
            if let cachedID {
                targetID = cachedID
            } else {
                let active = await AnalysisScheduler.shared.activeJobs()
                targetID = active.first(where: {
                    $0.title == title
                        && $0.sourceURL.resolvingSymlinksInPath().standardizedFileURL == canonicalAsset
                })?.id
            }
            guard let targetID else { return }
            switch action {
            case .pause: await AnalysisScheduler.shared.pause(jobID: targetID)
            case .resume: await AnalysisScheduler.shared.resume(jobID: targetID)
            case .runNow: await AnalysisScheduler.shared.runNow(jobID: targetID)
            }
        }
    }

    // MARK: - Background Matte Resolution

    /// Resolves any missing or stale smart mattes for the current selection off the main actor, then patches only
    /// `grade.smartMattes` (which is not on `grade`'s history/Automation list) and requests a viewer redraw.
    func refreshSmartMattes() async {
        pruneDeletedSmartMaskLayers()
        guard let asset = selection else { return }
        pruneStaleSmartMaskFailures()
        let key = smartMaskTaskKey
        guard !key.identities.isEmpty else {
            smartMaskSession.lastResolvedTaskKey = nil
            return
        }
        if smartMaskSession.lastResolvedTaskKey == key.signature && !key.hasMissingMatte {
            await refreshMissingObjectTrackSidecars(asset: asset)
            return
        }
        let snapshot = grade
        let isVideoClip = isVideo
        let task: Task<(Grade, [SmartMaskConfig.Identity: ObjectTrackSidecar]), Error> = Task.detached(priority: .userInitiated) {
            let resolved = try await SmartMaskResolver.live.resolve(snapshot, source: asset)
            var sidecars: [SmartMaskConfig.Identity: ObjectTrackSidecar] = [:]
            if isVideoClip {
                for layer in resolved.styleLayers where layer.enabled && layer.mask == .smart && layer.hasActiveContent {
                    guard let config = layer.smartMask,
                          config.kind == .object,
                          resolved.smartMattes.matte(for: config)?.track != nil else { continue }
                    if let sidecar = await SmartMaskResolver.live.objectTrackSidecar(
                        for: config, source: asset, grade: resolved
                    ) {
                        sidecars[config.identity] = sidecar
                    }
                }
            }
            return (resolved, sidecars)
        }
        let outcome: Result<(Grade, [SmartMaskConfig.Identity: ObjectTrackSidecar]), Error>
        do {
            outcome = .success(try await withTaskCancellationHandler(
                operation: { try await task.value },
                onCancel: { task.cancel() }
            ))
        } catch {
            outcome = .failure(error)
        }
        guard !Task.isCancelled, selection == asset else { return }
        switch outcome {
        case .success(let payload):
            let (resolved, sidecars) = payload
            let activeSet = Set(SmartMatteSet.activeIdentities(in: grade.styleLayers))
            var updated = grade.smartMattes
            var changed = false
            var trackChanged = false
            for layer in grade.styleLayers where layer.enabled && layer.mask == .smart {
                guard let config = layer.smartMask, config.kind.isSupported,
                      layer.hasActiveContent || (config.kind == .click && !config.prompts.isEmpty),
                      activeSet.contains(config.identity),
                      let matte = resolved.smartMattes.matte(for: config) else { continue }
                let existing = updated.matte(for: config)
                if existing?.track != nil && matte.track == nil {
                    continue
                }
                if existing != matte {
                    if existing?.track != matte.track { trackChanged = true }
                    updated.insert(matte, for: config.identity)
                    changed = true
                }
                if config.kind == .object,
                   let sidecar = sidecars[config.identity],
                   smartMaskSession.objectTrackSidecars[config.identity] != sidecar {
                    smartMaskSession.objectTrackSidecars[config.identity] = sidecar
                    trackChanged = true
                }
                if grade.depthMap == nil, let map = matte.depthMap {
                    grade.depthMap = map
                    depthSession.depthRevision &+= 1
                }
                if smartMaskSession.pending[layer.id] == nil,
                   case .failed = smartMaskSession.status[layer.id] {
                    smartMaskSession.status[layer.id] = nil
                }
            }
            pruneStaleSmartMaskFailures()
            if changed {
                grade.smartMattes = updated
                if trackChanged { smartMaskSession.maskTrackRevision &+= 1 }
                viewerRedraw.send()
            } else if trackChanged {
                smartMaskSession.maskTrackRevision &+= 1
                viewerRedraw.send()
            }
            let currentKey = smartMaskTaskKey
            if currentKey.signature == key.signature && !currentKey.hasMissingMatte {
                smartMaskSession.lastResolvedTaskKey = key.signature
            }
        case .failure(let error):
            guard !(error is CancellationError) else { return }
            smartMaskSession.lastResolvedTaskKey = nil
            let reason = FailureText(doing: "update the mask", error: error).text
            let activeSet = Set(SmartMatteSet.activeIdentities(in: grade.styleLayers))
            for layer in grade.styleLayers where layer.enabled && layer.mask == .smart {
                guard let config = layer.smartMask, config.kind.isSupported,
                      layer.hasActiveContent || (config.kind == .click && !config.prompts.isEmpty),
                      activeSet.contains(config.identity),
                      grade.smartMattes.matte(for: config) == nil,
                      smartMaskSession.pending[layer.id] == nil else { continue }
                smartMaskSession.status[layer.id] = .failed(reason: reason, tag: .init(layer: layer), config: config)
            }
        }
    }

    /// Loads cached `ObjectTrackSidecar` records for any active tracked `.object` video layers missing from session memory
    /// (e.g. after Undo/Redo or reopening a clip with an existing `.lmask` track).
    private func refreshMissingObjectTrackSidecars(asset: URL) async {
        guard isVideo else { return }
        let missingConfigs: [SmartMaskConfig] = grade.styleLayers.compactMap { layer in
            guard layer.enabled, layer.mask == .smart, layer.hasActiveContent,
                  let config = layer.smartMask, config.kind == .object,
                  grade.smartMattes.matte(for: config)?.track != nil,
                  smartMaskSession.objectTrackSidecars[config.identity] == nil else {
                return nil
            }
            return config
        }
        guard !missingConfigs.isEmpty else { return }
        let snapshot = grade
        let task: Task<[SmartMaskConfig.Identity: ObjectTrackSidecar], Never> = Task.detached(priority: .utility) {
            var loaded: [SmartMaskConfig.Identity: ObjectTrackSidecar] = [:]
            for config in missingConfigs {
                if Task.isCancelled { break }
                if let sidecar = await SmartMaskResolver.live.objectTrackSidecar(
                    for: config, source: asset, grade: snapshot
                ) {
                    loaded[config.identity] = sidecar
                }
            }
            return loaded
        }
        let loaded = await withTaskCancellationHandler(
            operation: { await task.value },
            onCancel: { task.cancel() }
        )
        guard !Task.isCancelled, selection == asset, !loaded.isEmpty else { return }
        var changed = false
        for (identity, sidecar) in loaded {
            if smartMaskSession.objectTrackSidecars[identity] != sidecar {
                smartMaskSession.objectTrackSidecars[identity] = sidecar
                changed = true
            }
        }
        if changed {
            smartMaskSession.maskTrackRevision &+= 1
            viewerRedraw.send()
        }
    }

    /// Retries matte resolution for a failed or unresolved smart mask layer without duplicating undo history.
    func retrySmartMask(_ id: UUID) {
        guard let asset = selection,
              let current = displayedStyleLayer(withID: id) else { return }
        let config: SmartMaskConfig
        let choice: StyleMaskChoice
        if current.mask == .smart, let existing = current.smartMask, existing.kind.isSupported {
            config = existing
            choice = current.maskChoice
        } else if case .failed(_, let failureTag, let failedConfig) = smartMaskSession.status[id],
                  failureTag == SmartMaskSession.LayerTag(layer: current),
                  let failedConfig, failedConfig.kind.isSupported {
            config = failedConfig
            choice = Self.maskChoice(for: failedConfig.kind)
        } else {
            return
        }
        if config.kind == .click && config.prompts.isEmpty {
            smartMaskSession.status[id] = nil
            return
        }
        smartMaskSession.status[id] = nil
        let isStickyRetry = config.kind == .object
            && config.objectTrack?.keyframes.contains(where: { $0.seed == .stickyStroke }) == true
            && (current.mask != .smart || current.smartMask != config)
        runSmartMaskResolution(
            layerID: id,
            expectedLayer: current,
            choice: choice,
            config: config,
            asset: asset,
            label: isStickyRetry ? "Stick Brush to Object" : "Mask \(config.kind.title) on \(current.name)",
            rejectEmptyMatteReason: isStickyRetry ? Self.stickyEmptyMatteMessage : nil,
            isStickyRequest: isStickyRetry
        )
    }

    /// Switches a layer to a Plan 94 camera auxiliary matte (`Hair`, `Skin`, `Sky`) or any `SmartMaskKind`.
    func setStyleLayerSmartMaskKind(_ id: UUID, to kind: SmartMaskKind) {
        guard kind.isSupported else { return }
        if !kind.isCameraAuxiliary {
            setStyleLayerMaskChoice(id, to: Self.maskChoice(for: kind))
            return
        }
        guard let asset = selection,
              let current = displayedStyleLayer(withID: id) else { return }
        clearClickHoverPreview()
        smartMaskSession.clickDownloadPromptLayerID = nil
        if smartMaskSession.objectPickLayerID == id {
            smartMaskSession.objectPickLayerID = nil
            smartMaskSession.hoveredObjectIndex = nil
        }
        if smartMaskSession.objectCorrectionLayerID == id {
            smartMaskSession.objectCorrectionLayerID = nil
        }
        let refinement: SmartMaskRefinement = if current.mask == .smart, let existing = current.smartMask {
            existing.refinement
        } else {
            SmartMaskRefinement(invert: current.maskInverted)
        }
        let config = SmartMaskConfig(
            kind: kind,
            instances: nil,
            sourceTime: nil,
            refinement: refinement
        )
        runSmartMaskResolution(
            layerID: id,
            expectedLayer: current,
            choice: .subject,
            config: config,
            asset: asset,
            label: "Mask \(kind.title) on \(current.name)"
        )
    }

    /// Switches a layer's mask choice (`Whole`, `Subject`, `Person`, `Click`, `Brush`).
    /// For `Subject` and `Person`, computes the matte first off-main, then commits one undoable edit.
    /// For `Click`, checks `sam2.1-small` availability (skipping any prompt when bundled/installed) and enters
    /// interactive viewer selection mode immediately once ready.
    func setStyleLayerMaskChoice(_ id: UUID, to choice: StyleMaskChoice) {
        guard choice.isAvailable else { return }
        guard let current = displayedStyleLayer(withID: id) else { return }

        if choice != .click {
            if smartMaskSession.clickMaskEditing {
                smartMaskSession.clickMaskEditing = false
            }
            clearClickHoverPreview()
            if smartMaskSession.clickDownloadPromptLayerID == id {
                smartMaskSession.clickDownloadPromptLayerID = nil
            }
        }
        if choice != .depth {
            if depthSession.depthMaskPickLayerID == id {
                endPickingDepthMask()
            }
            if smartMaskSession.depthDownloadPromptLayerID == id {
                smartMaskSession.depthDownloadPromptLayerID = nil
            }
        }
        if choice != .object {
            if smartMaskSession.objectPickLayerID == id {
                smartMaskSession.objectPickLayerID = nil
                smartMaskSession.hoveredObjectIndex = nil
                viewerRedraw.send()
            }
            if smartMaskSession.objectCorrectionLayerID == id {
                smartMaskSession.objectCorrectionLayerID = nil
            }
        }

        let isSameChoice = current.maskChoice == choice && !(current.mask == .smart && current.smartMask?.kind.isCameraAuxiliary == true)
        if isSameChoice {
            if (choice == .subject || choice == .person || choice == .depth || choice == .object),
               current.smartMask.flatMap({ grade.smartMattes.matte(for: $0) }) == nil {
                retrySmartMask(id)
                return
            }
            if choice == .click {
                activateClickMask(for: id)
                return
            }
            if choice == .object {
                selectedStyleLayer = id
                if styleBrush.enabled { styleBrush.enabled = false }
                if !isObjectDetectionFresh && !smartMaskSession.isDetectingObjects {
                    findObjects(for: id)
                }
                return
            }
            if smartMaskSession.pending[id] != nil {
                smartMaskSession.cancelRequest()
            }
            if case .failed = smartMaskSession.status[id] {
                smartMaskSession.status[id] = nil
            }
            return
        }

        switch choice {
        case .whole, .brush:
            cancelPendingStickyStrokes(resetToPaint: true)
            if smartMaskSession.pending[id] != nil {
                smartMaskSession.cancelRequest()
            }
            cancelSmartMaskTracking(id)
            smartMaskSession.status[id] = nil
            smartMaskSession.pending[id] = nil
            let title = choice == .whole ? "Whole Frame" : "Brush"
            guard let target = updateStyleLayer(id, "Set Mask to " + title, { layer in
                SmartMaskEditing.setChoice(choice, on: &layer)
            }) else { return }
            if target != id {
                smartMaskSession.status[target] = nil
                smartMaskSession.pending[target] = nil
            }
            styleBrush.erases = false
            let updatedMask = grade.styleLayers.first(where: { $0.id == target })?.mask
            if updatedMask?.usesBrush == true {
                startBrushing(target)
            } else if selectedStyleLayer == target {
                styleBrush.enabled = false
            }
            if choice == .whole {
                viewerRedraw.send()
            }

        case .subject, .person:
            guard let asset = selection else { return }
            cancelSmartMaskTracking(id)
            let kind: SmartMaskKind = choice == .subject ? .subject : .person
            let refinement: SmartMaskRefinement = if current.mask == .smart, let existing = current.smartMask {
                existing.refinement
            } else {
                SmartMaskRefinement(invert: current.maskInverted)
            }
            let config = SmartMaskConfig(
                kind: kind,
                instances: nil,
                sourceTime: smartMaskSourceTime(),
                refinement: refinement
            )
            runSmartMaskResolution(
                layerID: id,
                expectedLayer: current,
                choice: choice,
                config: config,
                asset: asset,
                label: "Mask \(kind.title) on \(current.name)"
            )

        case .click:
            cancelSmartMaskTracking(id)
            preflightSmartMaskModel(
                modelID: CoreMLSAM2Backend.manifestModelID,
                asset: selection,
                checkTask: \.clickModelCheckTask,
                onReady: { $0.activateClickMask(for: id) },
                onUnavailable: { $0.smartMaskSession.clickDownloadPromptLayerID = id }
            )

        case .depth:
            cancelSmartMaskTracking(id)
            preflightSmartMaskModel(
                modelID: CoreMLDepthBackend.manifestModelID,
                asset: selection,
                alreadyAvailable: { $0.depthSession.hasCameraAuxiliaryDepth || $0.grade.depthMap != nil },
                checkTask: \.depthModelCheckTask,
                onReady: { $0.activateDepthMask(for: id) },
                onUnavailable: { $0.smartMaskSession.depthDownloadPromptLayerID = id }
            )

        case .object:
            // Plan 15 Stage 1: unbound Object configs are invalid per `SmartMaskEditing.validate`, so
            // enter session picking mode and run detection without mutating the layer until a box/chip is clicked.
            cancelPendingStickyStrokes(resetToPaint: true)
            cancelSmartMaskTracking(id)
            if smartMaskSession.pending[id] != nil {
                smartMaskSession.cancelRequest()
            }
            if depthSession.depthMaskPickLayerID != nil {
                endPickingDepthMask()
            }
            endPickingColour()
            selectedStyleLayer = id
            if styleBrush.enabled {
                styleBrush.enabled = false
            }
            smartMaskSession.objectPickLayerID = id
            smartMaskSession.hoveredObjectIndex = nil
            findObjects(for: id)
            viewerRedraw.send()
        }
    }

    // MARK: - Object Detection & Binding (Plan 15 Stage 1)

    /// Runs on-device single-frame object detection for `layerID` at the current still or paused video frame.
    /// Supersedes any previous detection run and records `(file, sourceTime)` so stale results are detectable.
    func findObjects(for layerID: UUID) {
        guard let asset = selection,
              displayedStyleLayer(withID: layerID) != nil else { return }
        smartMaskSession.cancelObjectDetection()
        if let existingSource = smartMaskSession.objectDetectionSource, existingSource.file != asset {
            smartMaskSession.detectedObjects = []
            smartMaskSession.objectDetectionSource = nil
        }

        let runID = UUID()
        smartMaskSession.objectDetectionRunID = runID
        smartMaskSession.isDetectingObjects = true
        smartMaskSession.objectDetectionError = nil
        smartMaskSession.hoveredObjectIndex = nil

        let gradeSnapshot = grade
        let requestedTime = smartMaskSourceTime()
        let video = isVideo

        smartMaskSession.objectDetectionTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                try await SmartMaskResolver.live.detectObjects(
                    source: asset,
                    grade: gradeSnapshot,
                    sourceTime: requestedTime,
                    minConfidence: 0
                )
            }
            let outcome: Result<[DetectedObject], Error>
            do {
                outcome = .success(try await withTaskCancellationHandler(
                    operation: { try await work.value },
                    onCancel: { work.cancel() }
                ))
            } catch {
                outcome = .failure(error)
            }

            guard let self, !Task.isCancelled,
                  self.smartMaskSession.objectDetectionRunID == runID else { return }
            self.smartMaskSession.objectDetectionTask = nil
            self.smartMaskSession.objectDetectionRunID = nil
            self.smartMaskSession.isDetectingObjects = false

            guard self.selection == asset else { return }

            switch outcome {
            case .failure(let error):
                if error is CancellationError { return }
                let failure = FailureText(doing: "find objects in this frame", error: error)
                self.smartMaskSession.objectDetectionError = failure.text
                self.report(failure)

            case .success(let objects):
                self.succeeded(doing: "find objects in this frame")
                let effectiveTime = video ? (requestedTime ?? objects.first?.sourceTime) : nil
                self.smartMaskSession.detectedObjects = objects
                self.smartMaskSession.objectDetectionSource = SmartMaskSession.ObjectDetectionKey(
                    file: asset,
                    sourceTime: effectiveTime
                )
                self.smartMaskSession.objectDetectionError = nil
                self.smartMaskSession.hoveredObjectIndex = nil
                self.viewerRedraw.send()
                if objects.isEmpty {
                    self.announceSmartMaskStatus("No objects found in this frame.")
                } else {
                    let noun = objects.count == 1 ? "object" : "objects"
                    self.announceSmartMaskStatus("\(objects.count) \(noun) found. Click one to style it.")
                }
                if self.tutorials.run?.source == asset {
                    self.tutorials.perform(.maskObjects)
                }
            }
        }
    }

    func cancelObjectDetection() {
        smartMaskSession.cancelObjectDetection()
        if smartMaskSession.objectCorrectionLayerID != nil {
            smartMaskSession.objectCorrectionLayerID = nil
        }
    }

    /// Binds `layerID` to `detected` through the compute-then-commit undo path (`runSmartMaskResolution` -> `updateStyleLayer`),
    /// or appends a `.correction` keyframe + bounded re-track when `Correct Here…` is armed for `layerID`.
    /// Preserves existing smart-mask refinement and keeps the layer's user/style name (matching Subject/Person/Click/Depth).
    func bindObject(layerID: UUID, detected: DetectedObject) {
        if smartMaskSession.objectCorrectionLayerID == layerID {
            applyObjectCorrection(layerID: layerID, detected: detected)
            return
        }
        guard let asset = selection,
              let current = displayedStyleLayer(withID: layerID),
              detected.isValid else { return }
        clearClickHoverPreview()
        cancelSmartMaskTracking(layerID)
        smartMaskSession.dismissedCutBanners[layerID] = nil
        smartMaskSession.clickDownloadPromptLayerID = nil
        smartMaskSession.depthDownloadPromptLayerID = nil
        if depthSession.depthMaskPickLayerID == layerID {
            endPickingDepthMask()
        }

        let resolvedSourceTime: Double? = isVideo ? (detected.sourceTime ?? smartMaskSourceTime()) : nil
        let keyframeTime = max(0, resolvedSourceTime ?? 0)
        let box = detected.bounds
        let boxPrompt = SmartMaskPrompt(
            kind: .box(x: box.x, y: box.y, width: box.width, height: box.height),
            sourceTime: resolvedSourceTime,
            segmentID: currentTimelineSegmentID()
        )
        let keyframe = ObjectKeyframe(
            sourceTime: keyframeTime,
            seed: .detectedBox,
            prompts: [boxPrompt],
            bounds: box
        )
        let track = ObjectTrackRef(
            trackID: UUID(),
            name: detected.label,
            label: detected.label,
            keyframes: [keyframe],
            scope: .segment
        )
        let refinement: SmartMaskRefinement = if current.mask == .smart, let existing = current.smartMask {
            existing.refinement
        } else {
            SmartMaskRefinement(invert: current.maskInverted)
        }
        let config = SmartMaskConfig(
            kind: .object,
            instances: nil,
            sourceTime: resolvedSourceTime,
            refinement: refinement,
            prompts: [],
            trackedSegments: [],
            objectTrack: track
        )
        runSmartMaskResolution(
            layerID: layerID,
            expectedLayer: current,
            choice: .object,
            config: config,
            asset: asset,
            label: "Mask \(detected.label) on \(current.name)"
        )
    }

    /// Creates a new style layer duplicating the selected layer's style/adjustment content, pre-bound to `detected`
    /// with a fresh `ObjectTrackRef`. Resolves the matte off-main first and commits ONE undoable history entry.
    func newLayerForObject(_ detected: DetectedObject) {
        guard let asset = selection,
              detected.isValid,
              let sourceLayer = selectedStyleLayerDecision ?? displayedStyleLayers.wrappedValue.last else { return }

        clearClickHoverPreview()
        cancelPendingStickyStrokes(resetToPaint: true)
        smartMaskSession.clickDownloadPromptLayerID = nil
        smartMaskSession.depthDownloadPromptLayerID = nil
        if depthSession.depthMaskPickLayerID != nil {
            endPickingDepthMask()
        }

        let resolvedSourceTime: Double? = isVideo ? (detected.sourceTime ?? smartMaskSourceTime()) : nil
        let keyframeTime = max(0, resolvedSourceTime ?? 0)
        let box = detected.bounds
        let boxPrompt = SmartMaskPrompt(
            kind: .box(x: box.x, y: box.y, width: box.width, height: box.height),
            sourceTime: resolvedSourceTime,
            segmentID: currentTimelineSegmentID()
        )
        let keyframe = ObjectKeyframe(
            sourceTime: keyframeTime,
            seed: .detectedBox,
            prompts: [boxPrompt],
            bounds: box
        )
        let track = ObjectTrackRef(
            trackID: UUID(),
            name: detected.label,
            label: detected.label,
            keyframes: [keyframe],
            scope: .segment
        )
        let config = SmartMaskConfig(
            kind: .object,
            instances: nil,
            sourceTime: resolvedSourceTime,
            refinement: SmartMaskRefinement(),
            prompts: [],
            trackedSegments: [],
            objectTrack: track
        )

        let anchorID = sourceLayer.id
        let tag = SmartMaskSession.LayerTag(layer: sourceLayer)
        smartMaskSession.cancelRequest()
        smartMaskSession.isStickyRequestPending = false
        smartMaskSession.pending[anchorID] = .init(choice: .object, kind: .object, tag: tag)
        smartMaskSession.status[anchorID] = .analysing(kind: .object, tag: tag)

        let gradeSnapshot = grade
        smartMaskSession.task = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                try await SmartMaskResolver.live.matte(for: config, source: asset, grade: gradeSnapshot)
            }
            let outcome: Result<SmartMatte, Error>
            do {
                outcome = .success(try await withTaskCancellationHandler(
                    operation: { try await work.value },
                    onCancel: { work.cancel() }
                ))
            } catch {
                outcome = .failure(error)
            }

            guard let self, !Task.isCancelled else { return }
            self.smartMaskSession.task = nil
            self.smartMaskSession.pending[anchorID] = nil

            guard self.selection == asset,
                  let liveSource = self.displayedStyleLayer(withID: anchorID),
                  SmartMaskSession.LayerTag(layer: liveSource) == tag else {
                if case .analysing = self.smartMaskSession.status[anchorID] {
                    self.smartMaskSession.status[anchorID] = nil
                }
                return
            }

            switch outcome {
            case .failure(let error):
                if error is CancellationError {
                    self.smartMaskSession.status[anchorID] = nil
                    return
                }
                let failure = FailureText(doing: "make the mask", unaffected: "No layer was added.", error: error)
                self.smartMaskSession.status[anchorID] = .failed(reason: failure.text, tag: tag, config: config)
                self.report(failure)

            case .success(let matte):
                self.succeeded(doing: "make the mask")
                // Attach runtime matte before committing so the new layer renders immediately with no empty frame.
                self.grade.smartMattes.insert(matte, for: config.identity)
                var settings = self.grade
                let wasLegacy = anchorID == self.originalStyleID && self.styleToken(settings.look) != nil
                self.promoteLegacyStyle(in: &settings)
                let resolvedAnchorID = wasLegacy ? settings.styleLayers.first?.id : anchorID
                guard let resolvedAnchorID,
                      let index = settings.styleLayers.firstIndex(where: { $0.id == resolvedAnchorID }) else {
                    if case .analysing = self.smartMaskSession.status[anchorID] {
                        self.smartMaskSession.status[anchorID] = nil
                    }
                    return
                }
                var copy = settings.styleLayers[index]
                copy.id = UUID()
                copy.enabled = true
                copy.strokes = []
                let baseName = "\(copy.name) · \(detected.label)"
                let used = Set(settings.styleLayers.map(\.name))
                if !used.contains(baseName) {
                    copy.name = baseName
                } else {
                    var n = 2
                    while used.contains("\(baseName) \(n)") { n += 1 }
                    copy.name = "\(baseName) \(n)"
                }
                SmartMaskEditing.apply(config, to: &copy)
                settings.styleLayers.insert(copy, at: index + 1)

                self.edit("New Layer for \(detected.label)", scope: .styles, grade: settings)
                self.selectedStyleLayer = copy.id
                self.smartMaskSession.status[anchorID] = nil
                self.smartMaskSession.objectPickLayerID = nil
                self.smartMaskSession.objectCorrectionLayerID = nil
                self.smartMaskSession.hoveredObjectIndex = nil
                let wasBrushing = self.styleBrush.enabled
                self.styleBrush.stickyObject = false
                self.styleBrush.enabled = false
                if wasBrushing {
                    self.endBrushOverlayDefault()
                }
                self.viewerRedraw.send()
                self.announceSmartMaskStatus("New layer created for \(detected.label).")
            }
        }
    }

    /// Detaches `layerID` from its bound object mask back to Whole Frame (undoable).
    func clearObject(layerID: UUID) {
        guard let current = displayedStyleLayer(withID: layerID) else { return }
        cancelPendingStickyStrokes(resetToPaint: true)
        if smartMaskSession.pending[layerID] != nil {
            smartMaskSession.cancelRequest()
        }
        cancelSmartMaskTracking(layerID)
        smartMaskSession.status[layerID] = nil
        smartMaskSession.pending[layerID] = nil
        smartMaskSession.hoveredObjectIndex = nil
        if smartMaskSession.objectPickLayerID == layerID {
            smartMaskSession.objectPickLayerID = nil
        }
        if smartMaskSession.objectCorrectionLayerID == layerID {
            smartMaskSession.objectCorrectionLayerID = nil
        }
        guard current.mask != .whole else {
            viewerRedraw.send()
            return
        }
        if let target = updateStyleLayer(layerID, "Clear Object Mask", { layer in
            SmartMaskEditing.setChoice(.whole, on: &layer)
        }) {
            if target != layerID {
                smartMaskSession.status[target] = nil
                smartMaskSession.pending[target] = nil
            }
            if selectedStyleLayer == target {
                styleBrush.enabled = false
            }
        }
        viewerRedraw.send()
    }

    // MARK: - Sticky Object Conversion (Plan 15 Stage 2)

    static let stickyEmptyMatteMessage = "No object found under that stroke — try brushing more of the object or switch to Paint."

    /// Converts canvas-space (bottom-left Y) sticky brush strokes into an Object smart mask through the
    /// compute-then-commit undo path (`runSmartMaskResolution`). Preserves existing user paint strokes
    /// on `layer.strokes` as brush-over-matte refinements and leaves the layer unchanged if segmentation is empty.
    func applyStickyBrushStrokes(_ canvasStrokes: [StyleBrushStroke], to layerID: UUID) {
        guard let asset = selection,
              let current = displayedStyleLayer(withID: layerID),
              current.enabled,
              current.hasActiveContent else { return }

        let flippedStrokes = Self.stickyKeyframeStrokes(fromCanvas: canvasStrokes)
        let positiveStrokes = flippedStrokes.filter { !$0.erases }
        let eraseStrokes = flippedStrokes.filter(\.erases)
        guard !positiveStrokes.isEmpty,
              let derived = ObjectDetectionEngine.stickyPrompts(
                  strokes: positiveStrokes,
                  eraseStrokes: eraseStrokes
              ),
              derived.box.isValid else {
            let reason = Self.stickyEmptyMatteMessage
            smartMaskSession.status[layerID] = .failed(reason: reason, tag: .init(layer: current), config: nil)
            status = reason
            announceSmartMaskStatus(reason)
            return
        }

        clearClickHoverPreview()
        cancelSmartMaskTracking(layerID)
        smartMaskSession.objectDetectionError = nil
        smartMaskSession.dismissedCutBanners[layerID] = nil
        smartMaskSession.clickDownloadPromptLayerID = nil
        smartMaskSession.depthDownloadPromptLayerID = nil
        if depthSession.depthMaskPickLayerID == layerID {
            endPickingDepthMask()
        }

        let resolvedSourceTime: Double? = isVideo ? smartMaskSourceTime() : nil
        let keyframeTime = max(0, resolvedSourceTime ?? 0)

        let existingObjectConfig: SmartMaskConfig? = if current.mask == .smart,
                                                        let existing = current.smartMask,
                                                        existing.kind == .object {
            existing
        } else {
            nil
        }
        let priorTrackHandle: MaskTrackHandle? = if isVideo, let existingObjectConfig {
            grade.smartMattes.matte(for: existingObjectConfig)?.track
        } else {
            nil
        }
        let isStickyTrackCorrection = isVideo && existingObjectConfig != nil && priorTrackHandle != nil
        let priorSidecar: ObjectTrackSidecar? = existingObjectConfig.flatMap {
            smartMaskSession.objectTrackSidecars[$0.identity]
        }

        // For an already-tracked video object layer, sticky strokes upsert a `.correction` keyframe (carrying
        // derived prompts so SAM 2.1 receives the full sticky positive/negative/box prompt set) and trigger
        // bounded neighbour-interval re-tracking after commit. Otherwise use `.stickyStroke` with empty prompts
        // so `SmartMaskResolver.objectPrompts(for:)` derives prompts authoritatively from `stickyStrokes`.
        let keyframe = ObjectKeyframe(
            sourceTime: keyframeTime,
            seed: isStickyTrackCorrection ? .correction : .stickyStroke,
            prompts: isStickyTrackCorrection ? derived.prompts : [],
            stickyStrokes: flippedStrokes,
            bounds: derived.box
        )

        let track: ObjectTrackRef
        if let existing = existingObjectConfig, var existingTrack = existing.objectTrack {
            existingTrack.keyframes = Self.upsertingStickyKeyframe(keyframe, into: existingTrack.keyframes)
            track = existingTrack
        } else {
            let label: String
            if isObjectDetectionFresh,
               let center = Self.stickyStrokeCenter(in: positiveStrokes) {
                label = Self.bestStickyObjectLabel(containing: center, in: smartMaskSession.detectedObjects)
            } else {
                label = "Object"
            }
            track = ObjectTrackRef(
                trackID: UUID(),
                name: label,
                label: label,
                keyframes: [keyframe],
                scope: .segment
            )
        }

        do {
            try track.validate()
        } catch {
            let failure = FailureText(doing: "correct the mask", unaffected: "The mask is unchanged.", error: error)
            smartMaskSession.status[layerID] = .failed(reason: failure.text, tag: .init(layer: current), config: nil)
            report(failure)
            return
        }
        succeeded(doing: "correct the mask")

        let refinement: SmartMaskRefinement = if current.mask == .smart, let existing = current.smartMask {
            existing.refinement
        } else {
            SmartMaskRefinement(invert: current.maskInverted)
        }
        let config = SmartMaskConfig(
            kind: .object,
            instances: nil,
            sourceTime: resolvedSourceTime,
            refinement: refinement,
            prompts: [],
            trackedSegments: isStickyTrackCorrection ? (existingObjectConfig?.trackedSegments ?? []) : [],
            objectTrack: track
        )
        let onCommitted: (UUID, SmartMaskConfig) -> Void = { [weak self] targetID, committedConfig in
            guard let self else { return }
            if self.tutorials.run?.source == asset {
                self.tutorials.perform(.maskSticky)
            }
            if isStickyTrackCorrection, let oldConfig = existingObjectConfig {
                self.runObjectTrackCorrection(
                    layerID: targetID,
                    asset: asset,
                    oldConfig: oldConfig,
                    newConfig: committedConfig,
                    correctionSourceTime: keyframeTime,
                    priorTrack: priorTrackHandle,
                    priorSidecar: priorSidecar
                )
            }
        }
        runSmartMaskResolution(
            layerID: layerID,
            expectedLayer: current,
            choice: .object,
            config: config,
            asset: asset,
            label: isStickyTrackCorrection ? "Correct Object Track" : "Stick Brush to Object",
            rejectEmptyMatteReason: Self.stickyEmptyMatteMessage,
            isStickyRequest: true,
            onCommitted: onCommitted
        )
    }

    /// Replaces any existing keyframe at the same source time (within spacing tolerance) or inserts `keyframe`
    /// sorted ascending by `sourceTime`, enforcing `ObjectTrackRef.maximumKeyframes`.
    nonisolated static func upsertingStickyKeyframe(
        _ keyframe: ObjectKeyframe,
        into existing: [ObjectKeyframe]
    ) -> [ObjectKeyframe] {
        let tolerance = max(0.005, ObjectTrackRef.minimumKeyframeTimeSpacing * 2)
        var updated = existing.filter { abs($0.sourceTime - keyframe.sourceTime) > tolerance }
        updated.append(keyframe)
        updated.sort { $0.sourceTime < $1.sourceTime }
        while updated.count > ObjectTrackRef.maximumKeyframes {
            if let farthestIndex = updated.indices.max(by: {
                abs(updated[$0].sourceTime - keyframe.sourceTime) < abs(updated[$1].sourceTime - keyframe.sourceTime)
            }) {
                updated.remove(at: farthestIndex)
            } else {
                break
            }
        }
        return updated
    }

    /// Midpoint of the positive sticky strokes' bounding box in top-left normalized coordinates.
    nonisolated static func stickyStrokeCenter(in topLeftPositiveStrokes: [StyleBrushStroke]) -> (x: Double, y: Double)? {
        var minX = Double.infinity
        var minY = Double.infinity
        var maxX = -Double.infinity
        var maxY = -Double.infinity
        for stroke in topLeftPositiveStrokes where !stroke.erases {
            for point in stroke.points where point.x.isFinite && point.y.isFinite {
                if point.x < minX { minX = point.x }
                if point.y < minY { minY = point.y }
                if point.x > maxX { maxX = point.x }
                if point.y > maxY { maxY = point.y }
            }
        }
        guard minX.isFinite, minY.isFinite, maxX.isFinite, maxY.isFinite else { return nil }
        return (x: (minX + maxX) * 0.5, y: (minY + maxY) * 0.5)
    }

    /// Picks the smallest containing detected object's label at `center` (top-left normalized), or `"Object"`.
    nonisolated static func bestStickyObjectLabel(
        containing center: (x: Double, y: Double),
        in detections: [DetectedObject]
    ) -> String {
        let matching = detections.filter { object in
            let box = object.bounds
            return box.isValid
                && center.x >= box.minX && center.x <= box.maxX
                && center.y >= box.minY && center.y <= box.maxY
        }
        if let best = matching.min(by: { lhs, rhs in
            if lhs.bounds.area != rhs.bounds.area { return lhs.bounds.area < rhs.bounds.area }
            return lhs.confidence > rhs.confidence
        }) {
            return best.label
        }
        return "Object"
    }

    private func preflightSmartMaskModel(
        modelID: String,
        asset: URL?,
        alreadyAvailable: @escaping @MainActor (Workspace) -> Bool = { _ in false },
        checkTask keyPath: ReferenceWritableKeyPath<SmartMaskSession, Task<Void, Never>?>,
        onReady: @escaping @MainActor (Workspace) -> Void,
        onUnavailable: @escaping @MainActor (Workspace) -> Void
    ) {
        if alreadyAvailable(self) || models.isReady(modelID) {
            onReady(self)
            return
        }
        guard models.availability(modelID) == .unknown else {
            onUnavailable(self)
            return
        }
        smartMaskSession[keyPath: keyPath]?.cancel()
        smartMaskSession[keyPath: keyPath] = Task { [weak self] in
            guard let self else { return }
            let resolved = await self.models.ensureAvailability(modelID: modelID)
            guard !Task.isCancelled, self.selection == asset else { return }
            if alreadyAvailable(self) || resolved == .ready {
                onReady(self)
            } else {
                onUnavailable(self)
            }
        }
    }

    /// Activates `.depth` smart mask on `id`, reusing any cached `grade.depthMap` with zero duplicate inference.
    func activateDepthMask(for id: UUID) {
        guard let asset = selection,
              let current = displayedStyleLayer(withID: id) else { return }
        smartMaskSession.depthDownloadPromptLayerID = nil
        if smartMaskSession.objectPickLayerID == id {
            smartMaskSession.objectPickLayerID = nil
            smartMaskSession.hoveredObjectIndex = nil
        }
        if smartMaskSession.objectCorrectionLayerID == id {
            smartMaskSession.objectCorrectionLayerID = nil
        }
        smartMaskSession.status[id] = nil
        if smartMaskSession.pending[id] != nil {
            smartMaskSession.cancelRequest()
        }
        let refinement: SmartMaskRefinement = if current.mask == .smart, let existing = current.smartMask {
            existing.refinement
        } else {
            SmartMaskRefinement(invert: current.maskInverted)
        }
        let existingRange = current.smartMask?.depthRange ?? DepthMaskRange()
        let config = SmartMaskConfig(
            kind: .depth,
            instances: nil,
            sourceTime: smartMaskSourceTime(),
            refinement: refinement,
            depthRange: existingRange
        )
        // Fast path: reuse the already-resolved shared `grade.depthMap` immediately when its key/time matches,
        // evaluating the real depth-range matte and measuring coverage (never storing raw 16-bit depth).
        if let sharedMap = grade.depthMap {
            let matchesTime: Bool = if sharedMap.track != nil || !isVideo {
                true
            } else if let requested = config.sourceTime, let existing = sharedMap.frameTime, existing.isFinite {
                abs(existing - requested) <= 0.04
            } else {
                config.sourceTime == nil && sharedMap.frameTime == nil
            }
            if matchesTime,
               let matte = SmartMaskResolver.evaluateDepthMatte(
                   from: sharedMap,
                   range: existingRange,
                   atSourceTime: config.sourceTime
               ) {
                grade.smartMattes.insert(matte, for: config.identity)
                if let target = updateStyleLayer(id, "Mask Depth on \(current.name)", { layer in
                    SmartMaskEditing.apply(config, to: &layer)
                }) {
                    selectedStyleLayer = target
                    styleBrush.enabled = false
                    viewerRedraw.send()
                    announceSmartMaskStatus("Depth mask ready.")
                }
                return
            }
        }
        runSmartMaskResolution(
            layerID: id,
            expectedLayer: current,
            choice: .depth,
            config: config,
            asset: asset,
            label: "Mask Depth on \(current.name)"
        )
    }

    /// Commits `Click` mask mode onto `id` (undoable) and activates interactive viewer prompting.
    func activateClickMask(for id: UUID) {
        guard selection != nil,
              let current = displayedStyleLayer(withID: id) else { return }
        if depthSession.depthMaskPickLayerID != nil {
            endPickingDepthMask()
        }
        endPickingColour()
        smartMaskSession.clickDownloadPromptLayerID = nil
        if smartMaskSession.objectPickLayerID == id {
            smartMaskSession.objectPickLayerID = nil
            smartMaskSession.hoveredObjectIndex = nil
        }
        if smartMaskSession.objectCorrectionLayerID == id {
            smartMaskSession.objectCorrectionLayerID = nil
        }
        smartMaskSession.status[id] = nil
        if smartMaskSession.pending[id] != nil {
            smartMaskSession.cancelRequest()
        }
        if current.mask == .smart, current.smartMask?.kind == .click {
            selectedStyleLayer = id
            if styleBrush.enabled { endBrushing() }
            smartMaskSession.clickMaskEditing = true
            viewerRedraw.send()
            return
        }
        let refinement: SmartMaskRefinement = if current.mask == .smart, let existing = current.smartMask {
            existing.refinement
        } else {
            SmartMaskRefinement(invert: current.maskInverted)
        }
        let config = SmartMaskConfig(
            kind: .click,
            instances: nil,
            sourceTime: nil,
            refinement: refinement,
            prompts: []
        )
        guard let target = updateStyleLayer(id, "Select Object Mask on \(current.name)", { layer in
            SmartMaskEditing.apply(config, to: &layer)
        }) else { return }
        selectedStyleLayer = target
        if styleBrush.enabled { endBrushing() }
        smartMaskSession.clickMaskEditing = true
        viewerRedraw.send()
    }

    /// Toggles mask inversion on a smart mask (`refinement.invert`) or brush mask (`.brush` <-> `.inverseBrush`).
    func setStyleLayerMaskInverted(_ id: UUID, _ inverted: Bool) {
        guard let current = displayedStyleLayer(withID: id),
              current.mask != .whole,
              current.maskInverted != inverted else { return }
        _ = updateStyleLayer(id, "Invert Mask on \(current.name)") { layer in
            SmartMaskEditing.setInverted(inverted, on: &layer)
        }
    }

    /// Updates selected person instances (`nil` for All, or sorted 1-based indices) via the compute-then-commit path.
    func setSmartMaskInstances(_ id: UUID, _ instances: [Int]?) {
        guard let asset = selection,
              let current = displayedStyleLayer(withID: id),
              current.mask == .smart,
              var config = current.smartMask,
              config.kind == .person else { return }
        let normalized: [Int]? = instances.flatMap { values in
            let sorted = Array(Set(values.filter { (1...SmartMaskConfig.maximumInstances).contains($0) })).sorted()
            return sorted.isEmpty ? nil : sorted
        }
        guard config.instances != normalized else { return }
        cancelSmartMaskTracking(id)
        smartMaskSession.dismissedCutBanners[id] = nil
        config.instances = normalized
        config.trackedSegments = []
        runSmartMaskResolution(
            layerID: id,
            expectedLayer: current,
            choice: .person,
            config: config,
            asset: asset,
            label: "Mask Person on \(current.name)"
        )
    }

    // MARK: Private helpers

    private static func maskChoice(for kind: SmartMaskKind) -> StyleMaskChoice {
        switch kind {
        case .subject: .subject
        case .person: .person
        case .click: .click
        case .object: .object
        case .depth: .depth
        default: .subject
        }
    }

    private static func clampSmartMaskValue(_ value: Double, to range: ClosedRange<Double>) -> Double {
        value.isFinite ? max(range.lowerBound, min(range.upperBound, value)) : 0
    }

    func displayedStyleLayer(withID id: UUID) -> StyleLayerDecision? {
        if let layer = grade.styleLayers.first(where: { $0.id == id }) { return layer }
        if id == originalStyleID, let legacy = legacyStyleLayer { return legacy }
        return nil
    }

    private func smartMaskSourceTime() -> Double? {
        guard isVideo else { return nil }
        if sourceDuration > 0 {
            if let mapped = grade.timeline.sourceTime(at: playhead, sourceDuration: sourceDuration) {
                return mapped
            }
            return grade.timeline.segments(sourceDuration: sourceDuration)
                .first(where: { !$0.isGap })?.sourceStart ?? 0
        }
        return max(0, playhead)
    }

    private func currentTimelineSegmentID() -> UUID? {
        guard isVideo else { return nil }
        return TimelineSegment.containing(playhead, in: timelineSegments)?.id
    }

    private func isSmartMaskFrameRemoved(sourceTime: Double?) -> Bool {
        guard isVideo, sourceDuration > 0, let time = sourceTime, time.isFinite else { return false }
        return grade.timeline.editedTime(forSourceTime: time, sourceDuration: sourceDuration) == nil
    }

    private func smartMaskIsCameraOrigin(for id: UUID) -> Bool {
        guard let layer = displayedStyleLayer(withID: id),
              layer.mask == .smart,
              let config = layer.smartMask else { return false }
        if let matte = grade.smartMattes.matte(for: config) {
            return matte.origin == .cameraAuxiliary
        }
        return config.kind.isCameraAuxiliary
    }

    private func smartMaskTrackHandle(for id: UUID) -> MaskTrackHandle? {
        guard isVideo,
              let layer = displayedStyleLayer(withID: id),
              layer.mask == .smart,
              let config = layer.smartMask else { return nil }
        return grade.smartMattes.matte(for: config)?.track
    }

    private func smartMaskIsFullyTracked(for id: UUID) -> Bool {
        guard let track = smartMaskTrackHandle(for: id), sourceDuration > 0 else { return false }
        let clipSegments = timelineSegments.filter { !$0.isGap }
        guard !clipSegments.isEmpty else { return false }
        let coveredByTrack = clipSegments.allSatisfy { seg in
            if seg.isFreeze {
                return track.covers(sourceSeconds: seg.sourceStart)
            }
            return track.covers(rangeStart: seg.sourceStart, rangeEnd: seg.sourceEnd)
        }
        if coveredByTrack { return true }
        guard let layer = displayedStyleLayer(withID: id),
              layer.mask == .smart,
              let config = layer.smartMask,
              config.kind == .object,
              let sidecar = smartMaskSession.objectTrackSidecars[config.identity],
              !sidecar.lostRanges.isEmpty else {
            return false
        }
        let tolerance = max(1e-3, 1.5 * track.nominalFrameDuration)
        let expanded = (track.coverageRanges + sidecar.lostRanges)
            .filter { $0.start.isFinite && $0.end.isFinite }
            .map { (start: $0.start - tolerance, end: $0.end + tolerance) }
            .sorted { $0.start < $1.start }
        guard !expanded.isEmpty else { return false }
        var merged: [(start: Double, end: Double)] = []
        for interval in expanded {
            if let last = merged.last, interval.start <= last.end + 1e-6 {
                merged[merged.count - 1].end = max(last.end, interval.end)
            } else {
                merged.append(interval)
            }
        }
        return clipSegments.allSatisfy { seg in
            if seg.isFreeze {
                return merged.contains { $0.start <= seg.sourceStart && $0.end >= seg.sourceStart }
            }
            return merged.contains { $0.start <= seg.sourceStart && $0.end >= seg.sourceEnd }
        }
    }

    private func smartMaskTrackedRangeSummary(for id: UUID) -> String? {
        guard let track = smartMaskTrackHandle(for: id) else { return nil }
        let config = displayedStyleLayer(withID: id)?.smartMask
        let sidecar: ObjectTrackSidecar? = if let config, config.kind == .object {
            smartMaskSession.objectTrackSidecars[config.identity]
        } else {
            nil
        }
        let rangeStart: Double
        let rangeEnd: Double
        if let first = track.coverageRanges.first, let last = track.coverageRanges.last {
            rangeStart = first.start
            rangeEnd = last.end
        } else if let first = sidecar?.lostRanges.first, let last = sidecar?.lostRanges.last {
            rangeStart = first.start
            rangeEnd = last.end
        } else {
            return nil
        }
        var parts = ["Tracked \(Self.formatTimecode(rangeStart))–\(Self.formatTimecode(rangeEnd))"]
        if let config, config.kind == .object {
            let corrections = config.objectTrack?.keyframes.filter { $0.seed == .correction }.count ?? 0
            if corrections > 0 {
                parts.append("\(corrections) " + (corrections == 1 ? "correction" : "corrections"))
            }
            let lostCount = sidecar?.lostRanges.count ?? 0
            if lostCount > 0 {
                parts.append("\(lostCount) lost")
            }
        }
        return parts.joined(separator: " · ")
    }

    private func smartMaskCutBanner(for id: UUID) -> SmartMaskCutBanner? {
        guard isVideo,
              !isObjectTrackLostAtPlayhead(for: id),
              let track = smartMaskTrackHandle(for: id),
              !track.coverageRanges.isEmpty,
              let currentSource = smartMaskSourceTime(),
              !track.covers(sourceSeconds: currentSource) else { return nil }
        if let segID = currentTimelineSegmentID(),
           let config = displayedStyleLayer(withID: id)?.smartMask,
           config.excludedSegments.contains(segID) {
            return nil
        }
        // Find the nearest cut boundary (detected cut or edge of tracked range) between tracked coverage and playhead.
        let candidates: [Double] = track.cutsDetected
            + track.coverageRanges.flatMap { [$0.start, $0.end] }
        let nearest = candidates.min(by: { abs($0 - currentSource) < abs($1 - currentSource) }) ?? currentSource
        let cutKey = Int64((nearest * 1000.0).rounded())
        if smartMaskSession.dismissedCutBanners[id]?.contains(cutKey) == true {
            return nil
        }
        return SmartMaskCutBanner(
            cutTimeFormatted: Self.formatTimecode(nearest),
            cutSourceSeconds: nearest
        )
    }

    private static func formatTimecode(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00.00" }
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        let hundredths = Int(((seconds - floor(seconds)) * 100).rounded()) % 100
        return String(format: "%02d:%02d.%02d", mins, secs, hundredths)
    }

    private func status(for config: SmartMaskConfig, matte: SmartMatte, isVideo: Bool) -> SmartMaskStatus {
        if matte.isEmpty {
            return .empty(kind: config.kind)
        }
        let frameTime = matte.frameTime ?? config.sourceTime
        return .ready(
            instanceCount: matte.instanceCount,
            coverage: matte.coverage,
            isVideo: isVideo,
            sourceTime: frameTime,
            frameRemoved: isSmartMaskFrameRemoved(sourceTime: frameTime)
        )
    }

    private func pruneDeletedSmartMaskLayers() {
        let validIDs = Set(grade.styleLayers.map(\.id))
        for trackedID in Array(smartMaskSession.trackingRuns.keys) where !validIDs.contains(trackedID) && trackedID != originalStyleID {
            cancelSmartMaskTracking(trackedID)
        }
        if let promptID = smartMaskSession.clickDownloadPromptLayerID,
           !validIDs.contains(promptID), promptID != originalStyleID {
            smartMaskSession.clickDownloadPromptLayerID = nil
        }
        if let depthPromptID = smartMaskSession.depthDownloadPromptLayerID,
           !validIDs.contains(depthPromptID), depthPromptID != originalStyleID {
            smartMaskSession.depthDownloadPromptLayerID = nil
        }
        if let objectPickID = smartMaskSession.objectPickLayerID,
           !validIDs.contains(objectPickID), objectPickID != originalStyleID {
            smartMaskSession.objectPickLayerID = nil
            smartMaskSession.hoveredObjectIndex = nil
        }
        if let objectCorrectionID = smartMaskSession.objectCorrectionLayerID,
           !validIDs.contains(objectCorrectionID), objectCorrectionID != originalStyleID {
            smartMaskSession.objectCorrectionLayerID = nil
        }
    }

    private func pruneStaleSmartMaskFailures() {
        for (id, entry) in smartMaskSession.status {
            guard case .failed(_, let failureTag, _) = entry else { continue }
            guard let layer = displayedStyleLayer(withID: id),
                  SmartMaskSession.LayerTag(layer: layer) == failureTag else {
                smartMaskSession.status[id] = nil
                continue
            }
        }
    }

    private func smartMaskPending(for id: UUID) -> SmartMaskSession.PendingChoice? {
        guard let pending = smartMaskSession.pending[id],
              let layer = displayedStyleLayer(withID: id),
              pending.tag == SmartMaskSession.LayerTag(layer: layer) else {
            return nil
        }
        return pending
    }

    private func smartMaskStatus(for id: UUID) -> SmartMaskStatus? {
        guard let layer = displayedStyleLayer(withID: id) else { return nil }
        let tag = SmartMaskSession.LayerTag(layer: layer)

        if let transient = smartMaskSession.status[id] {
            switch transient {
            case .analysing(let kind, let analysingTag):
                if let pending = smartMaskSession.pending[id],
                   pending.tag == tag,
                   analysingTag == tag {
                    return .analysing(kind: kind)
                }
            case .failed(let reason, let failureTag, _):
                if failureTag == tag {
                    return .failed(reason)
                }
            }
        }

        guard layer.mask == .smart, let config = layer.smartMask else { return nil }
        if config.kind == .click && config.prompts.isEmpty {
            return .idle
        }
        if let matte = grade.smartMattes.matte(for: config) {
            return status(for: config, matte: matte, isVideo: isVideo)
        }
        if layer.enabled,
           layer.hasActiveContent || (config.kind == .click && !config.prompts.isEmpty),
           Self.clampSmartMaskValue(layer.strength, to: 0...1) > 0,
           config.kind.isSupported,
           SmartMatteSet.activeIdentities(in: grade.styleLayers).contains(config.identity) {
            return .analysing(kind: config.kind)
        }
        return nil
    }

    private func smartMaskBrushRefinementBinding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { [self] in
                selectedStyleLayer == id && styleBrush.enabled
            },
            set: { [self] enabled in
                guard let layer = displayedStyleLayer(withID: id),
                      layer.mask == .smart,
                      layer.enabled,
                      layer.hasActiveContent else {
                    styleBrush.enabled = false
                    return
                }
                if enabled {
                    if smartMaskSession.clickMaskEditing {
                        smartMaskSession.clickMaskEditing = false
                    }
                    clearClickHoverPreview()
                    if depthSession.depthMaskPickLayerID != nil {
                        endPickingDepthMask()
                    }
                    if smartMaskSession.objectPickLayerID != nil {
                        smartMaskSession.objectPickLayerID = nil
                        smartMaskSession.hoveredObjectIndex = nil
                    }
                    if smartMaskSession.objectCorrectionLayerID != nil {
                        smartMaskSession.objectCorrectionLayerID = nil
                    }
                    selectedStyleLayer = id
                    beginBrushing(fresh: false, erases: false)
                } else {
                    endBrushing()
                }
                viewerRedraw.send()
            }
        )
    }

    private func smartMaskRefinementBinding(
        for id: UUID,
        _ path: WritableKeyPath<SmartMaskRefinement, Double>
    ) -> Binding<Double> {
        Binding(
            get: { [self] in
                grade.styleLayers.first(where: { $0.id == id })?.smartMask?.refinement[keyPath: path] ?? 0
            },
            set: { [self] value in
                guard let index = grade.styleLayers.firstIndex(where: { $0.id == id }),
                      grade.styleLayers[index].mask == .smart,
                      var config = grade.styleLayers[index].smartMask else { return }
                let range: ClosedRange<Double> = if path == \.feather {
                    SmartMaskRefinement.featherRange
                } else if path == \.expand {
                    SmartMaskRefinement.expandRange
                } else {
                    0.0...1.0
                }
                let clamped = Self.clampSmartMaskValue(value, to: range)
                guard config.refinement[keyPath: path] != clamped else { return }
                config.refinement[keyPath: path] = clamped
                // Mutate `grade` without `editIntent` so `continuousEditKey` coalesces slider drags into one undo
                // entry and one Automation step via `SmartMaskEditing.refinementEditKey`.
                grade.styleLayers[index].smartMask = config
            }
        )
    }

    private func runSmartMaskResolution(
        layerID: UUID,
        expectedLayer: StyleLayerDecision,
        choice: StyleMaskChoice,
        config: SmartMaskConfig,
        asset: URL,
        label: String,
        rejectEmptyMatteReason: String? = nil,
        isStickyRequest: Bool = false,
        onCommitted: ((UUID, SmartMaskConfig) -> Void)? = nil
    ) {
        let tag = SmartMaskSession.LayerTag(layer: expectedLayer)
        smartMaskSession.cancelRequest()
        smartMaskSession.isStickyRequestPending = isStickyRequest
        smartMaskSession.pending[layerID] = .init(choice: choice, kind: config.kind, tag: tag)
        smartMaskSession.status[layerID] = .analysing(kind: config.kind, tag: tag)

        let gradeSnapshot = grade
        let video = isVideo
        smartMaskSession.task = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                try await SmartMaskResolver.live.matte(for: config, source: asset, grade: gradeSnapshot)
            }
            let outcome: Result<SmartMatte, Error>
            do {
                outcome = .success(try await withTaskCancellationHandler(
                    operation: { try await work.value },
                    onCancel: { work.cancel() }
                ))
            } catch {
                outcome = .failure(error)
            }

            guard let self, !Task.isCancelled else { return }
            self.smartMaskSession.task = nil
            self.smartMaskSession.isStickyRequestPending = false
            self.smartMaskSession.pending[layerID] = nil

            guard self.selection == asset,
                  let liveLayer = self.displayedStyleLayer(withID: layerID),
                  SmartMaskSession.LayerTag(layer: liveLayer) == tag else {
                if case .analysing = self.smartMaskSession.status[layerID] {
                    self.smartMaskSession.status[layerID] = nil
                }
                return
            }

            switch outcome {
            case .failure(let error):
                if error is CancellationError {
                    self.smartMaskSession.status[layerID] = nil
                    return
                }
                let failure = FailureText(doing: "make the mask", unaffected: "The layer is unchanged.", error: error)
                self.smartMaskSession.status[layerID] = .failed(reason: failure.text, tag: tag, config: config)
                self.report(failure)
                // Selection holds the reason and Try Again.
                if self.stylesDrilledMaskID == layerID { LuttySectionRegistry.open("styles.mask") }

            case .success(let matte):
                if matte.isEmpty, let emptyReason = rejectEmptyMatteReason {
                    self.smartMaskSession.status[layerID] = .failed(reason: emptyReason, tag: tag, config: config)
                    self.status = emptyReason
                    self.announceSmartMaskStatus(emptyReason)
                    self.viewerRedraw.send()
                    return
                }
                // Runtime matte attaches before commit so the layer renders immediately without an empty frame.
                self.succeeded(doing: "make the mask")
                self.grade.smartMattes.insert(matte, for: config.identity)
                if self.grade.depthMap == nil, let map = matte.depthMap {
                    self.grade.depthMap = map
                    self.depthSession.depthRevision &+= 1
                }
                let target: UUID
                if liveLayer.mask == .smart,
                   let liveConfig = liveLayer.smartMask,
                   liveConfig.identity == config.identity,
                   liveConfig.depthRange == config.depthRange,
                   liveConfig.objectTrack == config.objectTrack {
                    target = layerID
                } else {
                    var configToCommit = config
                    if liveLayer.mask == .smart, let liveConfig = liveLayer.smartMask,
                       liveConfig.kind == config.kind {
                        configToCommit.refinement = liveConfig.refinement
                    }
                    guard let updated = self.updateStyleLayer(layerID, label, { layer in
                        SmartMaskEditing.apply(configToCommit, to: &layer)
                    }) else {
                        if case .analysing = self.smartMaskSession.status[layerID] {
                            self.smartMaskSession.status[layerID] = nil
                        }
                        return
                    }
                    target = updated
                }
                self.smartMaskSession.status[layerID] = nil
                if target != layerID {
                    self.smartMaskSession.status[target] = nil
                    self.smartMaskSession.pending[target] = nil
                }
                if config.kind == .object,
                   self.smartMaskSession.objectPickLayerID == layerID || self.smartMaskSession.objectPickLayerID == target {
                    self.smartMaskSession.objectPickLayerID = nil
                }
                if config.kind == .object,
                   self.smartMaskSession.objectCorrectionLayerID == layerID || self.smartMaskSession.objectCorrectionLayerID == target {
                    self.smartMaskSession.objectCorrectionLayerID = nil
                }
                if self.selectedStyleLayer == target {
                    let wasBrushing = self.styleBrush.enabled
                    self.styleBrush.stickyObject = false
                    self.styleBrush.enabled = false
                    if wasBrushing {
                        self.endBrushOverlayDefault()
                    }
                }
                let resolvedStatus = self.status(for: config, matte: matte, isVideo: video)
                self.viewerRedraw.send()
                if matte.isEmpty {
                    self.announceSmartMaskStatus(resolvedStatus.message)
                } else if config.kind == .person, matte.instanceCount >= 2 {
                    self.announceSmartMaskStatus("\(config.kind.title) mask ready, \(matte.instanceCount) people detected.")
                    // Selection lets the person choose who to keep.
                    if self.stylesDrilledMaskID == target { LuttySectionRegistry.open("styles.mask") }
                } else {
                    self.announceSmartMaskStatus("\(config.kind.title) mask ready.")
                }
                onCommitted?(target, config)
            }
        }
    }

    private func announceSmartMaskStatus(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let now = ContinuousClock.now
        if let last = smartMaskSession.lastAnnouncementTime {
            let elapsed = last.duration(to: now)
            if smartMaskSession.lastAnnouncementText == trimmed, elapsed < .milliseconds(1500) { return }
            if elapsed < .milliseconds(600) { return }
        }
        smartMaskSession.lastAnnouncementTime = now
        smartMaskSession.lastAnnouncementText = trimmed
        luttyAnnounce(trimmed)
    }
}

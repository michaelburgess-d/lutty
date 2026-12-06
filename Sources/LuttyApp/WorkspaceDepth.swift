import AVFoundation
#if canImport(Cinematic)
import Cinematic
#endif
import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore
import SwiftUI

/// Simple staged Background Blur preset choices (UX-066).
enum BackgroundBlurPreset: String, CaseIterable, Identifiable, Sendable {
    case off
    case light
    case strong

    var id: Self { self }

    var title: String {
        switch self {
        case .off: "Off"
        case .light: "Light"
        case .strong: "Strong"
        }
    }

    var amount: Double {
        switch self {
        case .off: 0.0
        case .light: 0.35
        case .strong: 0.70
        }
    }

    static func matching(amount: Double) -> BackgroundBlurPreset? {
        if amount <= 0.005 { return .off }
        if abs(amount - 0.35) <= 0.02 { return .light }
        if abs(amount - 0.70) <= 0.02 { return .strong }
        return nil
    }
}

/// One user-placed Cinematic Focus subject decision at a clip timestamp (UX-253).
struct CinematicFocusDecision: Equatable, Identifiable, Sendable {
    let id: UUID
    let sourceTime: Double
    let normalizedPoint: CGPoint

    init(id: UUID = UUID(), sourceTime: Double, normalizedPoint: CGPoint) {
        self.id = id
        self.sourceTime = sourceTime
        self.normalizedPoint = normalizedPoint
    }
}

/// Session state for Cinematic-mode video focus editing (UX-253; hidden on non-Cinematic media).
struct CinematicFocusState: Equatable, Sendable {
    var isCinematicClip = false
    var recordedAperture: Double = 4.5
    var aperture: Double = 4.5
    var apertureRange: ClosedRange<Double> = 2.0...16.0
    var decisions: [CinematicFocusDecision] = []
    var isPickingSubject = false

    var isEdited: Bool {
        !decisions.isEmpty || abs(aperture - recordedAperture) > 0.05
    }

    var formattedAperture: String {
        String(format: "f/%.1f", aperture)
    }

    /// UXP-3 summary for the Cinematic Focus group header (`"Recorded focus · f/4.5"` or `"Edited focus · N changes"`).
    var headerSummary: String {
        if !isEdited {
            return "Recorded focus · \(formattedAperture)"
        }
        let changes = decisions.count + (abs(aperture - recordedAperture) > 0.05 ? 1 : 0)
        return changes == 1 ? "Edited focus · 1 change" : "Edited focus · \(changes) changes"
    }
}

/// Determinate/stage video depth analysis progress for `DepthEffectsControls` and `BackgroundJobs`.
struct DepthAnalysisProgressState: Equatable {
    var fraction: Double?
    var stage: String
    var detail: String
    var scope: DepthTrackScope
}

/// UI status for depth map estimation / stabilization on the current media.
enum DepthStatus: Equatable {
    case idle
    case estimating
    case ready(origin: DepthOrigin, isFlat: Bool, shotSummary: String?)
    case failed(String)
}

/// Edited-timeline coverage spans, shot boundaries, and `DepthFocusKeyframe` markers for `TimelineEditor`.
struct DepthTimelineCoverage: Equatable {
    struct Span: Equatable, Identifiable {
        let id: Int
        let start: Double
        let end: Double
        let analyzed: Bool
    }

    struct KeyframeMarker: Equatable, Identifiable {
        let id: Int
        let sourceTime: Double
        let editedTime: Double
        let focusDepth: Double
    }

    let duration: Double
    let spans: [Span]
    let shotBoundaries: [Double]
    let keyframes: [KeyframeMarker]
    let accessibilitySummary: String
}

/// Transient Depth Effects and Depth Mask session state. Kept off `Workspace`'s `@Published` properties so hover
/// sampling, focus reticle, progress, and overlay updates redraw only Depth UI, timeline, and viewer.
@MainActor
final class DepthSession: ObservableObject {
    struct VideoAnalysisRun {
        let runID: UUID
        var task: Task<Void, Never>?
        var jobDelayTask: Task<Void, Never>?
        var jobID: UUID?
        var schedulerJobID: UUID?
        var schedulerEventHandlerID: UUID?
        var pendingPauseReason: AnalysisScheduler.PauseReason?
    }

    @Published var isPickingFocus = false
    @Published var cinematicFocus = CinematicFocusState()
    @Published var depthMaskPickLayerID: UUID?
    @Published var overlayMode: DepthOverlayMode = .off
    @Published var interactiveDepth = false
    @Published var hasCameraAuxiliaryDepth = false
    @Published var hoverNormalizedPoint: CGPoint?
    @Published var hoverSampledDepth: Double?
    @Published var pinnedReticlePoint: CGPoint?
    @Published var status: DepthStatus = .idle
    @Published var analysisProgress: DepthAnalysisProgressState?
    @Published var depthRevision: UInt64 = 0
    @Published var showDownloadPrompt = false

    var lastNonOffOverlay: DepthOverlayMode = .depthMap
    var resolveTask: Task<Void, Never>?
    var modelCheckTask: Task<Void, Never>?
    var reticleFadeTask: Task<Void, Never>?
    var videoAnalysisRun: VideoAnalysisRun?
    var lastResolvedTaskKey: DepthTaskKey.Signature?
    var lastAnnouncementTime: ContinuousClock.Instant?
    var lastAnnouncementText: String?

    func clearHover() -> Bool {
        let hadHover = hoverNormalizedPoint != nil || hoverSampledDepth != nil
        if hoverNormalizedPoint != nil { hoverNormalizedPoint = nil }
        if hoverSampledDepth != nil { hoverSampledDepth = nil }
        return hadHover
    }

    func endPickingFocus() -> Bool {
        let changed = isPickingFocus || cinematicFocus.isPickingSubject || clearHover()
        if isPickingFocus { isPickingFocus = false }
        if cinematicFocus.isPickingSubject { cinematicFocus.isPickingSubject = false }
        return changed
    }

    func endPickingDepthMask() -> Bool {
        let changed = depthMaskPickLayerID != nil || clearHover()
        if depthMaskPickLayerID != nil { depthMaskPickLayerID = nil }
        return changed
    }

    func cancelVideoAnalysis(finishingJobs jobs: BackgroundJobs?) {
        guard let run = videoAnalysisRun else {
            if analysisProgress != nil { analysisProgress = nil }
            return
        }
        videoAnalysisRun = nil
        run.jobDelayTask?.cancel()
        run.task?.cancel()
        if let handlerID = run.schedulerEventHandlerID {
            Task { await AnalysisScheduler.shared.removeEventHandler(handlerID) }
        }
        if let jobID = run.jobID {
            jobs?.finish(jobID, state: .cancelled)
        }
        analysisProgress = nil
    }

    func reset(finishingJobs jobs: BackgroundJobs? = nil) {
        resolveTask?.cancel()
        resolveTask = nil
        modelCheckTask?.cancel()
        modelCheckTask = nil
        reticleFadeTask?.cancel()
        reticleFadeTask = nil
        cancelVideoAnalysis(finishingJobs: jobs)
        lastResolvedTaskKey = nil
        if isPickingFocus { isPickingFocus = false }
        if cinematicFocus != CinematicFocusState() { cinematicFocus = CinematicFocusState() }
        if depthMaskPickLayerID != nil { depthMaskPickLayerID = nil }
        if overlayMode != .off { overlayMode = .off }
        if interactiveDepth { interactiveDepth = false }
        if hasCameraAuxiliaryDepth { hasCameraAuxiliaryDepth = false }
        _ = clearHover()
        if pinnedReticlePoint != nil { pinnedReticlePoint = nil }
        if status != .idle { status = .idle }
        if showDownloadPrompt { showDownloadPrompt = false }
    }
}

/// Key driving `.task(id:)` background depth map resolution for the selected media.
struct DepthTaskKey: Equatable {
    struct Signature: Equatable {
        let source: URL?
        let modified: Date?
        let input: InputProfile
        let rawLensCorrection: Bool
        let videoAnchorMilliseconds: Int64?
        let cameraAuxiliaryAvailable: Bool
        let modelReady: Bool
    }

    let source: URL?
    let modified: Date?
    let input: InputProfile
    let rawLensCorrection: Bool
    let videoAnchorMilliseconds: Int64?
    let cameraAuxiliaryAvailable: Bool
    let modelReady: Bool
    let needsDepth: Bool
    let hasDepthMap: Bool

    var signature: Signature {
        Signature(
            source: source,
            modified: modified,
            input: input,
            rawLensCorrection: rawLensCorrection,
            videoAnchorMilliseconds: videoAnchorMilliseconds,
            cameraAuxiliaryAvailable: cameraAuxiliaryAvailable,
            modelReady: modelReady
        )
    }
}

@MainActor
extension Workspace {
    /// True while viewer focus picking (`F`) is active on Picture.
    var isPickingDepthFocus: Bool {
        get { depthSession.isPickingFocus }
        set {
            if newValue {
                beginPickingDepthFocus()
            } else {
                endPickingDepthFocus()
            }
        }
    }

    /// Active preview-only depth overlay mode (`Off`, `Focus Band`, `Depth Map`).
    var depthOverlayMode: DepthOverlayMode {
        get { depthSession.overlayMode }
        set { setDepthOverlayMode(newValue) }
    }

    /// True during continuous depth slider drags or scrubbing for fast 16-tap bokeh preview.
    var interactiveDepth: Bool {
        get { depthSession.interactiveDepth }
        set {
            guard depthSession.interactiveDepth != newValue else { return }
            depthSession.interactiveDepth = newValue
            viewerRedraw.send()
        }
    }

    /// True when the active media can resolve depth right now (either embedded camera depth or installed model).
    var canResolveDepthNow: Bool {
        depthSession.hasCameraAuxiliaryDepth || models.isReady(CoreMLDepthBackend.manifestModelID)
    }

    /// True when any active Picture depth effect, Depth Mask, focus picker, depth mask picker, or Depth View needs a depth map.
    var workspaceNeedsDepthMap: Bool {
        DepthResolver.gradeRequiresDepth(grade)
            || (page == .picture && (depthSession.overlayMode != .off || depthSession.isPickingFocus))
            || (page == .looks && depthSession.depthMaskPickLayerID != nil)
    }

    /// True when the current video carries a stabilized depth track or focus keyframes.
    var hasTrackedDepthMap: Bool {
        guard isVideo else { return false }
        if grade.depthMap?.track != nil { return true }
        if let keyframes = grade.picture.depth?.blur.keyframes, !keyframes.isEmpty { return true }
        return false
    }

    /// Background resolution trigger for `.task(id: workspace.depthTaskKey)`.
    var depthTaskKey: DepthTaskKey {
        let input = selection.map { grade.input.supported(for: $0) } ?? .display
        let needs = workspaceNeedsDepthMap
        let videoAnchorMilliseconds: Int64?
        if isVideo, needs, grade.depthMap == nil {
            let t = depthSourceTime() ?? 0
            videoAnchorMilliseconds = Int64((t * 1000.0).rounded())
        } else {
            videoAnchorMilliseconds = nil
        }
        return DepthTaskKey(
            source: selection,
            modified: selection.flatMap { mediaDates[$0] },
            input: input,
            rawLensCorrection: !isRawStill || grade.geometry.rawLensCorrection,
            videoAnchorMilliseconds: videoAnchorMilliseconds,
            cameraAuxiliaryAvailable: depthSession.hasCameraAuxiliaryDepth,
            modelReady: models.isReady(CoreMLDepthBackend.manifestModelID),
            needsDepth: needs,
            hasDepthMap: grade.depthMap != nil
        )
    }

    /// True when `DepthFocusOverlay` should mount for Cinematic Focus subject picking (UX-253).
    var cinematicFocusOverlayActive: Bool {
        guard page == .picture,
              selection != nil,
              isVideo,
              sourceSize.width > 0, sourceSize.height > 0,
              depthSession.cinematicFocus.isCinematicClip,
              depthSession.cinematicFocus.isPickingSubject,
              compareMode == nil,
              matchReferenceSession == nil,
              exportPreviewPlan == nil,
              !cropEditing,
              !retouchEditing,
              !brushEditing else {
            return false
        }
        return true
    }

    /// Probes whether the selected video is an iPhone Cinematic-mode clip (`CNAssetInfo`, UX-253).
    /// Always sets `isCinematicClip = false` on stills and non-Cinematic videos.
    func refreshCinematicFocusAvailability() async {
        guard let asset = selection, GradeEngine.isVideo(asset) else {
            if depthSession.cinematicFocus.isCinematicClip {
                depthSession.cinematicFocus = CinematicFocusState()
            }
            return
        }
        let detected: (isCinematic: Bool, fNumber: Double)? = await Task.detached(priority: .utility) {
            #if canImport(Cinematic)
            if #available(macOS 14.0, *) {
                let avAsset = AVURLAsset(url: asset)
                guard let info = try? await CNAssetInfo(asset: avAsset) else { return nil }
                _ = info
                return (true, 4.5)
            }
            #endif
            return nil
        }.value
        guard !Task.isCancelled, selection == asset else { return }
        if let detected, detected.isCinematic {
            var state = depthSession.cinematicFocus
            if !state.isCinematicClip {
                state.isCinematicClip = true
                state.recordedAperture = detected.fNumber
                state.aperture = detected.fNumber
                depthSession.cinematicFocus = state
            }
        } else if depthSession.cinematicFocus.isCinematicClip {
            depthSession.cinematicFocus = CinematicFocusState()
        }
    }

    /// Enters explicit Cinematic Focus subject-picking mode, honouring O-4 on a dirty crop draft (UX-253).
    func beginChoosingCinematicFocus() {
        guard selection != nil, isVideo, depthSession.cinematicFocus.isCinematicClip else { return }
        if page != .picture { page = .picture }
        leaveCropOrConfirm { [weak self] in
            guard let self else { return }
            if self.retouchEditing { self.endRetouch(resumeCrop: false) }
            if self.depthSession.isPickingFocus { _ = self.depthSession.endPickingFocus() }
            if self.compareMode != nil { self.compareMode = nil }
            if self.isComparingMatchReference { self.endMatchReferenceComparison() }
            if self.styleBrush.enabled { self.styleBrush.enabled = false }
            self.depthSession.cinematicFocus.isPickingSubject = true
            self.viewerRedraw.send()
            self.announceDepthStatus("Cinematic Focus: click a subject to focus from the playhead.")
        }
    }

    func endChoosingCinematicFocus() {
        guard depthSession.cinematicFocus.isPickingSubject else { return }
        depthSession.cinematicFocus.isPickingSubject = false
        _ = depthSession.clearHover()
        viewerRedraw.send()
    }

    func toggleChoosingCinematicFocus() {
        if depthSession.cinematicFocus.isPickingSubject {
            endChoosingCinematicFocus()
        } else {
            beginChoosingCinematicFocus()
        }
    }

    /// Records a Cinematic Focus subject decision at the current playhead (UX-253).
    func pickCinematicFocusSubject(at normalizedSourcePoint: CGPoint) {
        guard selection != nil, isVideo, depthSession.cinematicFocus.isCinematicClip,
              normalizedSourcePoint.x.isFinite, normalizedSourcePoint.y.isFinite else { return }
        let clamped = CGPoint(
            x: min(1.0, max(0.0, normalizedSourcePoint.x)),
            y: min(1.0, max(0.0, normalizedSourcePoint.y))
        )
        let sourceTime = depthSourceTime() ?? 0
        depthSession.cinematicFocus.decisions.append(
            CinematicFocusDecision(sourceTime: sourceTime, normalizedPoint: clamped)
        )
        pinDepthFocusReticle(at: clamped)
        viewerRedraw.send()
        announceDepthStatus("Focused subject at \(Self.formatDepthTimecode(sourceTime)).")
    }

    func setCinematicAperture(_ fNumber: Double) {
        guard depthSession.cinematicFocus.isCinematicClip, fNumber.isFinite else { return }
        let range = depthSession.cinematicFocus.apertureRange
        let clamped = min(range.upperBound, max(range.lowerBound, fNumber))
        guard abs(depthSession.cinematicFocus.aperture - clamped) > 1e-4 else { return }
        depthSession.cinematicFocus.aperture = clamped
        viewerRedraw.send()
    }

    /// Restores the camera's recorded Cinematic Focus decisions and aperture (UX-253).
    func revertCinematicFocusToRecorded() {
        guard depthSession.cinematicFocus.isCinematicClip, depthSession.cinematicFocus.isEdited else { return }
        depthSession.cinematicFocus.decisions.removeAll()
        depthSession.cinematicFocus.aperture = depthSession.cinematicFocus.recordedAperture
        depthSession.cinematicFocus.isPickingSubject = false
        viewerRedraw.send()
        announceDepthStatus("Reverted to recorded camera focus.")
    }

    /// Applies one of the staged Background Blur presets (`Off | Light | Strong`) with Auto Foreground focus (UX-066).
    func setBackgroundBlurPreset(_ preset: BackgroundBlurPreset) {
        guard selection != nil else { return }
        var next = grade
        var depth = next.picture.effectiveDepth
        depth.blur.amount = preset.amount
        if preset != .off {
            depth.blur.focusMode = .autoForeground
            depth.blur.focusPoint = nil
            if let autoFocus = grade.depthMap?.statistics.autoForegroundFocus {
                depth.blur.focus = Self.clampDepthUnit(autoFocus)
            }
            if !canResolveDepthNow && grade.depthMap == nil {
                depthSession.showDownloadPrompt = true
            }
        }
        next.picture.depth = Self.storedDepth(depth)
        guard next.picture.depth != grade.picture.depth else { return }
        edit("Background Blur", scope: .picture, grade: next)
        viewerRedraw.send()
    }

    /// True when `DepthFocusOverlay` should mount and capture viewer pointer events.
    var depthFocusOverlayActive: Bool {
        guard page == .picture,
              selection != nil,
              sourceSize.width > 0, sourceSize.height > 0,
              depthSession.isPickingFocus,
              compareMode == nil,
              matchReferenceSession == nil,
              exportPreviewPlan == nil,
              !cropEditing,
              !retouchEditing,
              !brushEditing else {
            return false
        }
        return true
    }

    /// True when `DepthFocusOverlay` should mount in Styles to click-pick a `.depth` smart mask range.
    var depthMaskPickOverlayActive: Bool {
        guard page == .looks,
              selection != nil,
              sourceSize.width > 0, sourceSize.height > 0,
              let layerID = depthSession.depthMaskPickLayerID,
              let layer = grade.styleLayers.first(where: { $0.id == layerID }),
              layer.mask == .smart,
              layer.smartMask?.kind == .depth,
              compareMode == nil,
              matchReferenceSession == nil,
              exportPreviewPlan == nil,
              !cropEditing,
              !retouchEditing,
              !brushEditing else {
            return false
        }
        return true
    }

    /// Preview-only depth overlay passed to `ViewerRenderFrame` -> `GradeEngine.render`. Never shown on export/compare.
    var viewerDepthOverlay: DepthOverlay? {
        guard exportPreviewPlan == nil,
              compareMode == nil,
              matchReferenceSession == nil,
              grade.depthMap != nil else {
            return nil
        }
        if page == .looks {
            guard depthMaskPickOverlayActive,
                  let hovered = depthSession.hoverSampledDepth,
                  let layerID = depthSession.depthMaskPickLayerID,
                  let range = grade.styleLayers.first(where: { $0.id == layerID })?.smartMask?.depthRange else {
                return nil
            }
            let halfWidth = min(0.35, max(0.08, (range.far - range.near) * 0.5))
            return DepthOverlay(mode: .focusBand, focusDepth: hovered, focusRange: halfWidth * 2.0)
        }
        guard page == .picture else { return nil }
        let blur = grade.picture.effectiveDepth.blur
        if depthFocusOverlayActive, let hovered = depthSession.hoverSampledDepth {
            if depthSession.overlayMode == .depthMap {
                return DepthOverlay(mode: .depthMap, focusDepth: hovered, focusRange: blur.focusRange)
            }
            return DepthOverlay(mode: .focusBand, focusDepth: hovered, focusRange: blur.focusRange)
        }
        guard depthSession.overlayMode != .off else { return nil }
        let resolvedFocus = blur.resolvedFocus(
            atSourceTime: depthSourceTime(),
            depthMap: grade.depthMap,
            editedTime: overlayTime,
            timeline: grade.timeline
        )
        return DepthOverlay(mode: depthSession.overlayMode, focusDepth: resolvedFocus, focusRange: blur.focusRange)
    }

    /// Active depth status derived from `depthSession` and `grade.depthMap`.
    var effectiveDepthStatus: DepthStatus {
        if case .estimating = depthSession.status { return .estimating }
        if case .failed = depthSession.status { return depthSession.status }
        if let map = grade.depthMap {
            let shotSummary = depthTrackRangeSummary(for: map)
            return .ready(origin: map.origin, isFlat: map.statistics.isFlat, shotSummary: shotSummary)
        }
        if depthSession.hasCameraAuxiliaryDepth {
            return .ready(origin: .cameraAuxiliary, isFlat: false, shotSummary: nil)
        }
        return depthSession.status
    }

    /// Edited-timeline depth coverage and `DepthFocusKeyframe` markers rendered in `TimelineEditor`.
    var depthTimelineCoverage: DepthTimelineCoverage? {
        guard isVideo, duration > 0, sourceDuration > 0 else { return nil }
        let track = grade.depthMap?.track
        let keyframes = grade.picture.depth?.blur.keyframes ?? []
        let hasTrackCoverage = track.map { !$0.coverageRanges.isEmpty } ?? false
        let depthActive = DepthResolver.gradeRequiresDepth(grade) || hasTrackCoverage || !keyframes.isEmpty
        guard depthActive, hasTrackCoverage || !keyframes.isEmpty else { return nil }

        let segments = timelineSegments
        guard !segments.isEmpty else { return nil }

        var spans: [DepthTimelineCoverage.Span] = []
        var nextID = 0
        var analyzedEditedSeconds = 0.0
        var clipEditedSeconds = 0.0

        if let track, hasTrackCoverage {
            let tolerance = max(1e-3, 1.5 * track.nominalFrameDuration)
            for seg in segments {
                let segDuration = seg.end - seg.start
                guard segDuration > 1e-6 else { continue }
                if seg.isGap { continue }
                clipEditedSeconds += segDuration

                if seg.isFreeze {
                    let covered = track.covers(sourceSeconds: seg.sourceStart)
                    if covered { analyzedEditedSeconds += segDuration }
                    spans.append(.init(id: nextID, start: seg.start, end: seg.end, analyzed: covered))
                    nextID += 1
                    continue
                }

                let srcLen = max(1e-6, seg.sourceEnd - seg.sourceStart)
                var clipped: [(Double, Double)] = []
                for range in track.coverageRanges {
                    let lo = max(seg.sourceStart, range.start - tolerance)
                    let hi = min(seg.sourceEnd, range.end + tolerance)
                    if hi > lo + 1e-5 {
                        let edStart = seg.start + ((lo - seg.sourceStart) / srcLen) * segDuration
                        let edEnd = seg.start + ((hi - seg.sourceStart) / srcLen) * segDuration
                        clipped.append((max(seg.start, edStart), min(seg.end, edEnd)))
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
                var cursor = seg.start
                for (tStart, tEnd) in merged {
                    if tStart > cursor + 1e-3 {
                        spans.append(.init(id: nextID, start: cursor, end: tStart, analyzed: false))
                        nextID += 1
                    }
                    spans.append(.init(id: nextID, start: tStart, end: tEnd, analyzed: true))
                    nextID += 1
                    analyzedEditedSeconds += (tEnd - tStart)
                    cursor = tEnd
                }
                if seg.end > cursor + 1e-3 {
                    spans.append(.init(id: nextID, start: cursor, end: seg.end, analyzed: false))
                    nextID += 1
                }
            }
        }

        let sourceDurationCM = CMTime(seconds: sourceDuration, preferredTimescale: 600_000)
        let timeMap = grade.timeline.timeMap(sourceDuration: sourceDurationCM)

        var boundaries: [Double] = []
        if let track, track.shots.count > 1 {
            for shot in track.shots.dropFirst() where shot.start.isFinite {
                let cm = CMTime(seconds: max(0, shot.start), preferredTimescale: 600_000)
                for ed in timeMap.editedTimes(forSourceTime: cm) where ed.isNumeric {
                    let s = ed.seconds
                    if s.isFinite && s >= 0 && s <= duration {
                        boundaries.append(s)
                    }
                }
            }
        }
        boundaries.sort()
        var dedupBoundaries: [Double] = []
        for b in boundaries {
            if let last = dedupBoundaries.last, abs(b - last) < 0.02 { continue }
            dedupBoundaries.append(b)
        }

        var markers: [DepthTimelineCoverage.KeyframeMarker] = []
        var markerID = 0
        for kf in keyframes.sorted(by: { $0.sourceTime < $1.sourceTime }) where kf.sourceTime.isFinite {
            let cm = CMTime(seconds: max(0, kf.sourceTime), preferredTimescale: 600_000)
            for ed in timeMap.editedTimes(forSourceTime: cm) where ed.isNumeric {
                let s = ed.seconds
                if s.isFinite && s >= 0 && s <= duration {
                    markers.append(.init(id: markerID, sourceTime: kf.sourceTime, editedTime: s, focusDepth: kf.focusDepth))
                    markerID += 1
                }
            }
        }

        var summaryParts: [String] = []
        if hasTrackCoverage {
            let percent = clipEditedSeconds > 0
                ? Int(((analyzedEditedSeconds / clipEditedSeconds) * 100).rounded())
                : 0
            summaryParts.append("Depth stabilised \(percent)% of clip")
        }
        if !markers.isEmpty {
            summaryParts.append("\(markers.count) focus keyframe" + (markers.count == 1 ? "" : "s"))
        }
        return DepthTimelineCoverage(
            duration: duration,
            spans: spans,
            shotBoundaries: dedupBoundaries,
            keyframes: markers,
            accessibilitySummary: summaryParts.joined(separator: ", ")
        )
    }

    // MARK: - Lifecycle & Discovery

    /// Resets transient depth state and cancels in-flight video depth analysis when media selection changes.
    func depthSelectionChanged() {
        depthSession.reset(finishingJobs: jobs)
    }

    /// Clears transient focus-picking, depth-mask picking, hover, model-check tasks, and interactive drag modes when switching tabs.
    func depthPageChanged(from oldPage: Page, to newPage: Page) {
        depthSession.modelCheckTask?.cancel()
        depthSession.modelCheckTask = nil
        var needsRedraw = false
        if oldPage == .picture && newPage != .picture {
            if depthSession.endPickingFocus() { needsRedraw = true }
            if depthSession.interactiveDepth { depthSession.interactiveDepth = false }
            needsRedraw = true
        }
        if oldPage == .looks && newPage != .looks {
            if depthSession.endPickingDepthMask() { needsRedraw = true }
        }
        if needsRedraw {
            viewerRedraw.send()
        }
    }

    /// Probes Plan 94 ImageIO camera-embedded auxiliary depth/disparity off the main actor when a still is selected.
    func refreshCameraAuxiliaryDepth() async {
        guard let asset = selection, !GradeEngine.isVideo(asset) else {
            if depthSession.hasCameraAuxiliaryDepth {
                depthSession.hasCameraAuxiliaryDepth = false
            }
            return
        }
        let task = Task.detached(priority: .utility) {
            DepthResolver.live.hasCameraAuxiliaryDepth(for: asset)
        }
        let found = await withTaskCancellationHandler(
            operation: { await task.value },
            onCancel: { task.cancel() }
        )
        guard !Task.isCancelled, selection == asset else { return }
        if depthSession.hasCameraAuxiliaryDepth != found {
            depthSession.hasCameraAuxiliaryDepth = found
        }
        if found && depthSession.showDownloadPrompt {
            depthSession.showDownloadPrompt = false
        }
    }

    /// Resolves `grade.depthMap` off the main actor whenever Depth Effects, Depth Mask, Pick Focus, or Depth View needs it.
    /// Zero ML cost and zero cache I/O when inactive.
    func refreshDepthMap(force: Bool = false) async {
        guard let asset = selection else { return }
        let key = depthTaskKey
        guard key.needsDepth else {
            depthSession.lastResolvedTaskKey = nil
            if case .estimating = depthSession.status {
                depthSession.status = .idle
            }
            return
        }
        if !force, depthSession.lastResolvedTaskKey == key.signature, grade.depthMap != nil {
            return
        }

        // Check availability before running ML inference (never block non-depth editing).
        if !depthSession.hasCameraAuxiliaryDepth {
            let state = models.availability(CoreMLDepthBackend.manifestModelID)
            if state == .unknown {
                await models.refresh()
                guard !Task.isCancelled, selection == asset else { return }
            }
            let refreshedKey = depthTaskKey
            guard refreshedKey.needsDepth else {
                depthSession.lastResolvedTaskKey = nil
                if case .estimating = depthSession.status { depthSession.status = .idle }
                return
            }
            if !models.isReady(CoreMLDepthBackend.manifestModelID) {
                // Still check disk/memory cache read-only in case a cached map exists.
                let snapshot = grade
                let anchor = depthSourceTime()
                let cached = await Task.detached(priority: .userInitiated) {
                    await DepthResolver.live.cachedDepthMap(for: asset, grade: snapshot, frameTime: anchor)
                }.value
                guard !Task.isCancelled,
                      selection == asset,
                      depthTaskKey.signature == refreshedKey.signature,
                      depthTaskKey.needsDepth else { return }
                if let cached {
                    attachResolvedDepthMap(cached)
                    depthSession.lastResolvedTaskKey = refreshedKey.signature
                    return
                }
                depthSession.showDownloadPrompt = true
                if case .estimating = depthSession.status { depthSession.status = .idle }
                return
            }
        }

        let activeKey = depthTaskKey
        guard activeKey.needsDepth else {
            depthSession.lastResolvedTaskKey = nil
            if case .estimating = depthSession.status { depthSession.status = .idle }
            return
        }
        if !force, depthSession.lastResolvedTaskKey == activeKey.signature, grade.depthMap != nil {
            return
        }

        depthSession.showDownloadPrompt = false
        depthSession.status = .estimating
        let snapshot = grade
        let anchorTime = depthSourceTime()

        let work = Task.detached(priority: .userInitiated) {
            try await DepthResolver.live.depthMapStatus(
                for: asset,
                grade: snapshot,
                frameTime: anchorTime,
                force: force
            )
        }
        let outcome: Result<(map: DepthMap, cacheHit: Bool), Error>
        do {
            outcome = .success(try await withTaskCancellationHandler(
                operation: { try await work.value },
                onCancel: { work.cancel() }
            ))
        } catch {
            outcome = .failure(error)
        }

        guard !Task.isCancelled,
              selection == asset,
              depthTaskKey.signature == activeKey.signature,
              depthTaskKey.needsDepth else { return }
        switch outcome {
        case .success(let resolved):
            attachResolvedDepthMap(resolved.map)
            depthSession.lastResolvedTaskKey = depthTaskKey.signature
            if resolved.map.origin == .cameraAuxiliary {
                depthSession.hasCameraAuxiliaryDepth = true
            }
        case .failure(let error):
            guard !(error is CancellationError) else {
                if case .estimating = depthSession.status { depthSession.status = .idle }
                return
            }
            depthSession.lastResolvedTaskKey = nil
            if error is ModelStoreError {
                depthSession.showDownloadPrompt = true
                depthSession.status = .idle
            } else {
                let reason = error.localizedDescription
                depthSession.status = .failed(reason)
                status = reason
                announceDepthStatus(reason)
            }
        }
    }

    func scheduleDepthMapRefresh(force: Bool = false) {
        depthSession.resolveTask?.cancel()
        depthSession.resolveTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshDepthMap(force: force)
        }
    }

    func reanalyzeDepth() {
        depthSession.lastResolvedTaskKey = nil
        scheduleDepthMapRefresh(force: true)
    }

    private func attachResolvedDepthMap(_ map: DepthMap) {
        grade.depthMap = map
        depthSession.depthRevision &+= 1
        depthSession.status = .ready(
            origin: map.origin,
            isFlat: map.statistics.isFlat,
            shotSummary: depthTrackRangeSummary(for: map)
        )
        viewerRedraw.send()
    }

    // MARK: - Pick Focus & Depth Overlay

    func beginPickingDepthFocus() {
        guard let asset = selection else { return }
        if page != .picture { page = .picture }
        // O-4: starting Pick Focus while a changed crop draft is pending prompts Apply / Discard / Keep Editing.
        leaveCropOrConfirm { [weak self] in
            guard let self, self.selection == asset else { return }
            self.startPickingDepthFocusAfterCropCheck(for: asset)
        }
    }

    private func startPickingDepthFocusAfterCropCheck(for asset: URL) {
        LuttySectionRegistry.open("picture.depth")
        if !canResolveDepthNow && grade.depthMap == nil {
            let state = models.availability(CoreMLDepthBackend.manifestModelID)
            if state == .unknown {
                depthSession.modelCheckTask?.cancel()
                depthSession.modelCheckTask = Task { [weak self] in
                    guard let self else { return }
                    await self.models.refresh()
                    guard !Task.isCancelled, self.selection == asset, self.page == .picture else { return }
                    if self.canResolveDepthNow {
                        self.activateDepthFocusPicker()
                    } else {
                        self.depthSession.showDownloadPrompt = true
                    }
                }
                return
            }
            depthSession.showDownloadPrompt = true
            return
        }
        activateDepthFocusPicker()
    }

    private func activateDepthFocusPicker() {
        if retouchEditing { endRetouch(resumeCrop: false) }
        if depthSession.cinematicFocus.isPickingSubject { endChoosingCinematicFocus() }
        if compareMode != nil { compareMode = nil }
        if isComparingMatchReference { endMatchReferenceComparison() }
        if styleBrush.enabled { styleBrush.enabled = false }
        _ = depthSession.endPickingDepthMask()
        depthSession.showDownloadPrompt = false
        depthSession.isPickingFocus = true
        viewerRedraw.send()
        if grade.depthMap == nil {
            scheduleDepthMapRefresh()
        }
    }

    func endPickingDepthFocus(resumeCrop: Bool = false) {
        _ = resumeCrop
        let changed = depthSession.endPickingFocus()
        if changed {
            viewerRedraw.send()
        }
    }

    func togglePickingDepthFocus() {
        if depthSession.isPickingFocus {
            endPickingDepthFocus()
        } else {
            beginPickingDepthFocus()
        }
    }

    // MARK: - Depth Mask Range Picker (Styles)

    func beginPickingDepthMask(for layerID: UUID) {
        guard selection != nil,
              let layer = grade.styleLayers.first(where: { $0.id == layerID }),
              layer.mask == .smart,
              layer.smartMask?.kind == .depth else { return }
        if page != .looks { page = .looks }
        if compareMode != nil { compareMode = nil }
        if isComparingMatchReference { endMatchReferenceComparison() }
        if styleBrush.enabled { styleBrush.enabled = false }
        selectedStyleLayer = layerID
        _ = depthSession.endPickingFocus()
        depthSession.depthMaskPickLayerID = layerID
        viewerRedraw.send()
        if grade.depthMap == nil {
            scheduleDepthMapRefresh()
        }
    }

    func endPickingDepthMask() {
        if depthSession.endPickingDepthMask() {
            viewerRedraw.send()
        }
    }

    func togglePickingDepthMask(for layerID: UUID) {
        if depthSession.depthMaskPickLayerID == layerID {
            endPickingDepthMask()
        } else {
            beginPickingDepthMask(for: layerID)
        }
    }

    /// Click-picks a depth mask band centered on the depth at `normalizedSourcePoint`, preserving the layer's
    /// current band width clamped to `[0.16, 0.70]` (`halfWidth` in `0.08...0.35`).
    func pickDepthMaskRange(at normalizedSourcePoint: CGPoint) {
        guard selection != nil,
              let layerID = depthSession.depthMaskPickLayerID,
              let layer = grade.styleLayers.first(where: { $0.id == layerID }),
              layer.mask == .smart,
              let config = layer.smartMask,
              config.kind == .depth,
              normalizedSourcePoint.x.isFinite, normalizedSourcePoint.y.isFinite else { return }
        let clamped = CGPoint(
            x: min(1.0, max(0.0, normalizedSourcePoint.x)),
            y: min(1.0, max(0.0, normalizedSourcePoint.y))
        )
        let currentRange = config.depthRange ?? DepthMaskRange()
        guard let sampled = grade.depthMap?.sampleDepth(
            atNormalizedSourcePoint: clamped,
            atEditedTime: overlayTime,
            timeline: grade.timeline
        ) else { return }
        let center = Self.clampDepthUnit(sampled)
        let halfWidth = min(0.35, max(0.08, (currentRange.far - currentRange.near) * 0.5))
        var near = center - halfWidth
        var far = center + halfWidth
        if near < 0 {
            far = min(1.0, far - near)
            near = 0
        }
        if far > 1.0 {
            near = max(0.0, near - (far - 1.0))
            far = 1.0
        }
        let nextRange = DepthMaskRange(near: near, far: far, falloff: currentRange.falloff)
        setDepthMaskRange(nextRange, on: layerID, label: "Depth Mask")
        pinDepthFocusReticle(at: clamped)
        let pct = Int((center * 100).rounded())
        announceDepthStatus("Depth mask centred at \(pct) percent.")
    }

    /// Live hover update from `DepthFocusOverlay` in top-left normalized `[0, 1]^2` source coordinates.
    func updateDepthFocusHover(normalizedPoint: CGPoint) {
        guard depthFocusOverlayActive || depthMaskPickOverlayActive else {
            clearDepthFocusHover()
            return
        }
        let clamped = CGPoint(
            x: min(1.0, max(0.0, normalizedPoint.x)),
            y: min(1.0, max(0.0, normalizedPoint.y))
        )
        let sampled = grade.depthMap?.sampleDepth(
            atNormalizedSourcePoint: clamped,
            atEditedTime: overlayTime,
            timeline: grade.timeline
        )
        let depthChanged = depthSession.hoverSampledDepth != sampled
        depthSession.hoverNormalizedPoint = clamped
        depthSession.hoverSampledDepth = sampled
        if depthChanged {
            viewerRedraw.send()
        }
    }

    func clearDepthFocusHover() {
        if depthSession.clearHover() {
            viewerRedraw.send()
        }
    }

    /// Commits a clicked focus point in top-left normalized `[0, 1]^2` source coordinates through undoable `EditHistory`.
    func pickFocusPoint(at normalizedSourcePoint: CGPoint) {
        guard selection != nil, normalizedSourcePoint.x.isFinite, normalizedSourcePoint.y.isFinite else { return }
        let clamped = CGPoint(
            x: min(1.0, max(0.0, normalizedSourcePoint.x)),
            y: min(1.0, max(0.0, normalizedSourcePoint.y))
        )
        var next = grade
        var depth = next.picture.effectiveDepth
        let sampled = grade.depthMap?.sampleDepth(
            atNormalizedSourcePoint: clamped,
            atEditedTime: overlayTime,
            timeline: grade.timeline
        ) ?? depth.blur.focus
        let clampedFocus = Self.clampDepthUnit(sampled)
        depth.blur.focusMode = .point
        depth.blur.focusPoint = clamped
        depth.blur.focus = clampedFocus
        if depth.blur.amount == 0 {
            // Clicking to focus with Blur at 0% brings Lens Blur in gently so the pick is immediately visible and persisted.
            depth.blur.amount = 0.35
        }
        // On a video that already uses focus keyframes, picking focus updates/inserts a keyframe at the playhead.
        if isVideo, !depth.blur.keyframes.isEmpty, let srcTime = depthSourceTime() {
            Self.upsertKeyframe(
                in: &depth.blur.keyframes,
                sourceTime: srcTime,
                focusDepth: clampedFocus,
                focusPoint: clamped
            )
        }
        next.picture.depth = depth
        edit("Pick Focus", scope: .picture, grade: next)
        pinDepthFocusReticle(at: clamped)
        viewerRedraw.send()
        let pct = Int((clampedFocus * 100).rounded())
        announceDepthStatus("Focus set to \(pct) percent.")
    }

    private func pinDepthFocusReticle(at point: CGPoint) {
        depthSession.reticleFadeTask?.cancel()
        depthSession.pinnedReticlePoint = point
        depthSession.reticleFadeTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            if self.depthSession.pinnedReticlePoint == point {
                self.depthSession.pinnedReticlePoint = nil
            }
        }
    }

    func setDepthOverlayMode(_ mode: DepthOverlayMode) {
        if mode != .off {
            depthSession.lastNonOffOverlay = mode
            if !canResolveDepthNow && grade.depthMap == nil {
                depthSession.showDownloadPrompt = true
                LuttySectionRegistry.open("picture.depth")
            }
        }
        guard depthSession.overlayMode != mode else {
            viewerRedraw.send()
            return
        }
        depthSession.overlayMode = mode
        viewerRedraw.send()
        if mode != .off && grade.depthMap == nil && canResolveDepthNow {
            scheduleDepthMapRefresh()
        }
    }

    /// Cycles Depth Overlay between `.off` and the last active mode (`D` shortcut).
    func toggleDepthOverlay() {
        if depthSession.overlayMode == .off {
            setDepthOverlayMode(depthSession.lastNonOffOverlay)
        } else {
            setDepthOverlayMode(.off)
        }
    }

    // MARK: - Depth Effects Bindings & Edits

    /// Tracks continuous depth slider drags: enables fast interactive bokeh during drag, coalesces `EditHistory`
    /// and `Automation`, and triggers a full-quality 48-tap settled redraw on pointer release.
    func depthSliderEditing(_ editing: Bool) {
        if depthSession.interactiveDepth != editing {
            depthSession.interactiveDepth = editing
        }
        sliderEditing(editing)
        if !editing {
            viewerRedraw.send()
        }
    }

    func lensBlurBinding(_ keyPath: WritableKeyPath<LensBlurSettings, Double>, range: ClosedRange<Double> = 0...1) -> Binding<Double> {
        Binding(
            get: { [self] in
                let blur = grade.picture.effectiveDepth.blur
                if keyPath == \.focus {
                    return blur.resolvedFocus(
                        atSourceTime: depthSourceTime(),
                        depthMap: grade.depthMap,
                        editedTime: overlayTime,
                        timeline: grade.timeline
                    )
                }
                return blur[keyPath: keyPath]
            },
            set: { [self] value in
                let clamped = Self.clampDepth(value, to: range)
                var depth = grade.picture.effectiveDepth
                if keyPath == \.focus {
                    let currentResolved = depth.blur.resolvedFocus(
                        atSourceTime: depthSourceTime(),
                        depthMap: grade.depthMap,
                        editedTime: overlayTime,
                        timeline: grade.timeline
                    )
                    if isVideo, !depth.blur.keyframes.isEmpty, let srcTime = depthSourceTime() {
                        guard abs(currentResolved - clamped) > 1e-6 else { return }
                        depth.blur.focus = clamped
                        depth.blur.focusMode = .manual
                        depth.blur.focusPoint = nil
                        Self.upsertKeyframe(
                            in: &depth.blur.keyframes,
                            sourceTime: srcTime,
                            focusDepth: clamped,
                            focusPoint: nil
                        )
                    } else {
                        guard abs(depth.blur.focus - clamped) > 1e-6 || depth.blur.focusMode != .manual else { return }
                        depth.blur.focus = clamped
                        depth.blur.focusMode = .manual
                        depth.blur.focusPoint = nil
                    }
                } else {
                    guard abs(depth.blur[keyPath: keyPath] - clamped) > 1e-6 else { return }
                    depth.blur[keyPath: keyPath] = clamped
                }
                applyContinuousDepthChange(depth)
            }
        )
    }

    func atmosphericHazeBinding(_ keyPath: WritableKeyPath<AtmosphericHazeSettings, Double>, range: ClosedRange<Double> = 0...1) -> Binding<Double> {
        Binding(
            get: { [self] in grade.picture.effectiveDepth.haze[keyPath: keyPath] },
            set: { [self] value in
                let clamped = Self.clampDepth(value, to: range)
                var depth = grade.picture.effectiveDepth
                guard abs(depth.haze[keyPath: keyPath] - clamped) > 1e-6 else { return }
                depth.haze[keyPath: keyPath] = clamped
                applyContinuousDepthChange(depth)
            }
        )
    }

    func setLensBlurFocusMode(_ mode: DepthFocusMode) {
        var next = grade
        var depth = next.picture.effectiveDepth
        if mode == .point {
            beginPickingDepthFocus()
            return
        }
        if depthSession.isPickingFocus {
            endPickingDepthFocus()
        }
        let clearsKeyframes = mode == .autoForeground && !depth.blur.keyframes.isEmpty
        guard depth.blur.focusMode != mode || clearsKeyframes else { return }
        depth.blur.focusMode = mode
        if mode != .point {
            depth.blur.focusPoint = nil
        }
        if clearsKeyframes {
            depth.blur.keyframes.removeAll()
        }
        if mode == .autoForeground, let autoFocus = grade.depthMap?.statistics.autoForegroundFocus {
            depth.blur.focus = Self.clampDepthUnit(autoFocus)
        }
        next.picture.depth = Self.storedDepth(depth)
        edit("Pick Focus", scope: .picture, grade: next)
        viewerRedraw.send()
    }

    func setLensBlurAperture(_ shape: ApertureShape) {
        var next = grade
        var depth = next.picture.effectiveDepth
        guard depth.blur.aperture != shape else { return }
        depth.blur.aperture = shape
        next.picture.depth = Self.storedDepth(depth)
        edit("Lens Blur", scope: .picture, grade: next)
        viewerRedraw.send()
    }

    func resetLensBlur() {
        var next = grade
        var depth = next.picture.effectiveDepth
        guard depth.blur != LensBlurSettings() else { return }
        depth.blur = LensBlurSettings()
        next.picture.depth = Self.storedDepth(depth)
        edit("Reset Lens Blur", scope: .picture, grade: next)
        viewerRedraw.send()
    }

    func resetAtmosphericHaze() {
        var next = grade
        var depth = next.picture.effectiveDepth
        guard depth.haze != AtmosphericHazeSettings() else { return }
        depth.haze = AtmosphericHazeSettings()
        next.picture.depth = Self.storedDepth(depth)
        edit("Reset Atmospheric Haze", scope: .picture, grade: next)
        viewerRedraw.send()
    }

    func resetDepthEffects() {
        guard grade.picture.depth != nil else { return }
        var next = grade
        next.picture.depth = nil
        edit("Reset Depth Effects", scope: .picture, grade: next)
        viewerRedraw.send()
    }

    private func applyContinuousDepthChange(_ depth: DepthAdjustments) {
        if !canResolveDepthNow && !depth.isIdentity && grade.depthMap == nil {
            depthSession.showDownloadPrompt = true
        }
        grade.picture.depth = Self.storedDepth(depth)
    }

    private static func storedDepth(_ depth: DepthAdjustments) -> DepthAdjustments? {
        if depth.blur == LensBlurSettings() && depth.haze == AtmosphericHazeSettings() {
            return nil
        }
        return depth
    }

    /// Continuous edit coalescing key when a single depth slider changed inside `PictureAdjustments.depth`.
    func depthContinuousEditKey(from old: PictureAdjustments, to next: PictureAdjustments) -> String? {
        guard old.withoutDepth == next.withoutDepth, old.depth != next.depth else { return nil }
        let a = old.effectiveDepth
        let b = next.effectiveDepth
        var changed: [String] = []
        if a.blur.amount != b.blur.amount { changed.append("blur.amount") }
        if a.blur.focus != b.blur.focus { changed.append("blur.focus") }
        if a.blur.focusRange != b.blur.focusRange { changed.append("blur.focusRange") }
        if a.blur.highlightBoost != b.blur.highlightBoost { changed.append("blur.highlightBoost") }
        if a.blur.edgeProtect != b.blur.edgeProtect { changed.append("blur.edgeProtect") }
        if a.blur.aperture != b.blur.aperture { changed.append("blur.aperture") }
        if a.blur.keyframes != b.blur.keyframes { changed.append("blur.keyframes") }
        if a.haze.amount != b.haze.amount { changed.append("haze.amount") }
        if a.haze.startDistance != b.haze.startDistance { changed.append("haze.startDistance") }
        if a.haze.falloff != b.haze.falloff { changed.append("haze.falloff") }
        if a.haze.tint != b.haze.tint { changed.append("haze.tint") }
        if changed == ["blur.focus", "blur.keyframes"] || changed == ["blur.keyframes"] {
            return "picture.depth.blur.focus"
        }
        return changed.count == 1 ? "picture.depth.\(changed[0])" : nil
    }

    // MARK: - Video Depth Stabilization & Analysis

    /// Runs video depth stabilization (`shot` or `clip`) via `DepthResolver.live.analyze` with live progress,
    /// `BackgroundJobs` integration after 500 ms, and cancellation support.
    func analyzeVideoDepth(scope: DepthTrackScope, force: Bool = false) {
        guard isVideo, let asset = selection else { return }
        if !models.isReady(CoreMLDepthBackend.manifestModelID) {
            depthSession.showDownloadPrompt = true
            LuttySectionRegistry.open("picture.depth")
            return
        }

        cancelVideoDepthAnalysis()
        depthSession.showDownloadPrompt = false
        let runID = UUID()
        let initialStage = scope == .clip ? "Stabilising clip depth…" : "Stabilising shot depth…"
        depthSession.analysisProgress = DepthAnalysisProgressState(
            fraction: 0,
            stage: initialStage,
            detail: "",
            scope: scope
        )

        let jobTitle = scope == .clip ? "Analyse Clip Depth" : "Analyse Shot Depth"
        let canonicalAsset = asset.resolvingSymlinksInPath().standardizedFileURL
        let dedupKey = "depth-analyze:\(asset.standardizedFileURL.path):\(scope == .clip ? "clip" : "shot")"
        let jobDelayTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            guard let self,
                  self.depthSession.videoAnalysisRun?.runID == runID,
                  self.depthSession.videoAnalysisRun?.jobID == nil else { return }
            let progress = self.depthSession.analysisProgress
            let jobID = self.jobs.start(
                jobTitle,
                kind: .analysis,
                detail: progress?.stage ?? asset.lastPathComponent,
                scope: asset.lastPathComponent,
                resumable: true,
                sourceDestination: .picture(file: asset, section: "picture.depth"),
                deduplicationKey: dedupKey,
                pauseControls: BackgroundJob.PauseControls(
                    onPause: { [weak self] in
                        self?.controlDepthAnalysisScheduler(canonicalAsset: canonicalAsset, action: .pause)
                    },
                    onResume: { [weak self] in
                        self?.controlDepthAnalysisScheduler(canonicalAsset: canonicalAsset, action: .resume)
                    },
                    onRunNow: { [weak self] in
                        self?.controlDepthAnalysisScheduler(canonicalAsset: canonicalAsset, action: .runNow)
                    }
                ),
                cancellation: { [weak self] in self?.cancelVideoDepthAnalysis() }
            )
            if let fraction = progress?.fraction {
                self.jobs.updateFraction(jobID, fraction: fraction, detail: progress?.detail.isEmpty == false ? progress?.detail : progress?.stage)
            }
            if let paused = self.depthSession.videoAnalysisRun?.pendingPauseReason {
                self.jobs.markPaused(jobID, reason: paused)
            }
            self.depthSession.videoAnalysisRun?.jobID = jobID
        }

        let gradeSnapshot = grade
        let snapshotInput = gradeSnapshot.input.supported(for: asset)
        let snapshotLensCorrection = !isRawStill || gradeSnapshot.geometry.rawLensCorrection
        let anchorTime = depthSourceTime()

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
                          self.depthSession.videoAnalysisRun?.runID == runID else { return }
                    if self.depthSession.videoAnalysisRun?.schedulerJobID == nil {
                        let active = await AnalysisScheduler.shared.activeJobs()
                        guard self.depthSession.videoAnalysisRun?.runID == runID else { return }
                        if active.contains(where: {
                            $0.id == eventJobID
                                && $0.featureID == "depth.map"
                                && $0.sourceURL.resolvingSymlinksInPath().standardizedFileURL == canonicalAsset
                        }) {
                            self.depthSession.videoAnalysisRun?.schedulerJobID = eventJobID
                        }
                    }
                    guard self.depthSession.videoAnalysisRun?.schedulerJobID == eventJobID else { return }
                    switch event {
                    case .paused(let rawReason):
                        let reason = rawReason.pauseReason
                        self.depthSession.videoAnalysisRun?.pendingPauseReason = reason
                        if let uiJobID = self.depthSession.videoAnalysisRun?.jobID {
                            self.jobs.markPaused(uiJobID, reason: reason)
                        }
                    case .resumed:
                        self.depthSession.videoAnalysisRun?.pendingPauseReason = nil
                        if let uiJobID = self.depthSession.videoAnalysisRun?.jobID {
                            self.jobs.markResumed(uiJobID)
                        }
                    default:
                        break
                    }
                }
            }
            if self.depthSession.videoAnalysisRun?.runID == runID {
                self.depthSession.videoAnalysisRun?.schedulerEventHandlerID = handlerID
            } else {
                await AnalysisScheduler.shared.removeEventHandler(handlerID)
                return
            }

            let progressCallback: @Sendable (AnalysisProgress) -> Void = { [weak self] progress in
                Task { @MainActor [weak self] in
                    guard let self,
                          self.depthSession.videoAnalysisRun?.runID == runID else { return }
                    let detailText = progress.detail ?? ""
                    self.depthSession.analysisProgress = DepthAnalysisProgressState(
                        fraction: progress.fraction,
                        stage: progress.stage,
                        detail: detailText,
                        scope: scope
                    )
                    if let jobID = self.depthSession.videoAnalysisRun?.jobID {
                        self.jobs.updateFraction(jobID, fraction: progress.fraction, detail: detailText.isEmpty ? progress.stage : detailText)
                    }
                }
            }

            let work = Task.detached(priority: .userInitiated) {
                try await DepthResolver.live.analyze(
                    source: asset,
                    grade: gradeSnapshot,
                    scope: scope,
                    sourceTime: anchorTime,
                    force: force,
                    onProgress: progressCallback
                )
            }

            let outcome: Result<DepthAnalysisReport, Error>
            do {
                outcome = .success(try await withTaskCancellationHandler(
                    operation: { try await work.value },
                    onCancel: { work.cancel() }
                ))
            } catch {
                outcome = .failure(error)
            }

            await AnalysisScheduler.shared.removeEventHandler(handlerID)

            guard self.depthSession.videoAnalysisRun?.runID == runID else { return }
            let run = self.depthSession.videoAnalysisRun
            self.depthSession.videoAnalysisRun = nil
            run?.jobDelayTask?.cancel()
            self.depthSession.analysisProgress = nil

            if Task.isCancelled || self.selection != asset {
                if let jobID = run?.jobID { self.jobs.finish(jobID, state: .cancelled) }
                return
            }

            switch outcome {
            case .failure(let error):
                if error is CancellationError {
                    if let jobID = run?.jobID { self.jobs.finish(jobID, state: .cancelled) }
                    return
                }
                let reason = error.localizedDescription
                if let jobID = run?.jobID { self.jobs.finish(jobID, state: .failed, detail: reason) }
                self.depthSession.status = .failed(reason)
                self.status = reason
                self.announceDepthStatus(reason)

            case .success(let report):
                if let jobID = run?.jobID {
                    self.jobs.finish(jobID, state: .completed, detail: "Stabilised \(report.framesAnalyzed) frames")
                }
                guard self.grade.input.supported(for: asset) == snapshotInput,
                      (!self.isRawStill || self.grade.geometry.rawLensCorrection) == snapshotLensCorrection else {
                    return
                }
                self.attachResolvedDepthMap(report.map)
                self.depthSession.lastResolvedTaskKey = self.depthTaskKey.signature
                self.announceDepthStatus("Depth stabilised across \(report.framesAnalyzed) frames.")
            }
        }

        depthSession.videoAnalysisRun = DepthSession.VideoAnalysisRun(
            runID: runID,
            task: task,
            jobDelayTask: jobDelayTask,
            jobID: nil
        )
    }

    func cancelVideoDepthAnalysis() {
        depthSession.cancelVideoAnalysis(finishingJobs: jobs)
    }

    private enum DepthSchedulerAction {
        case pause, resume, runNow
    }

    private func controlDepthAnalysisScheduler(
        canonicalAsset: URL,
        action: DepthSchedulerAction
    ) {
        let cachedID = depthSession.videoAnalysisRun?.schedulerJobID
        Task {
            let targetID: UUID?
            if let cachedID {
                targetID = cachedID
            } else {
                let active = await AnalysisScheduler.shared.activeJobs()
                targetID = active.first(where: {
                    $0.featureID == "depth.map"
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

    var isVideoDepthFullyStabilized: Bool {
        guard isVideo, let track = grade.depthMap?.track, sourceDuration > 0 else { return false }
        let clipSegments = timelineSegments.filter { !$0.isGap }
        guard !clipSegments.isEmpty else { return false }
        return clipSegments.allSatisfy { seg in
            if seg.isFreeze {
                return track.covers(sourceSeconds: seg.sourceStart)
            }
            return track.covers(rangeStart: seg.sourceStart, rangeEnd: seg.sourceEnd)
        }
    }

    // MARK: - Video Focus Keyframes

    private static let keyframeMatchTolerance = 0.04

    var depthFocusKeyframeAtPlayhead: DepthFocusKeyframe? {
        guard isVideo, let srcTime = depthSourceTime(),
              let keyframes = grade.picture.depth?.blur.keyframes else { return nil }
        return keyframes.first { abs($0.sourceTime - srcTime) <= Self.keyframeMatchTolerance }
    }

    func upsertDepthFocusKeyframe() {
        guard isVideo, let srcTime = depthSourceTime() else { return }
        var next = grade
        var depth = next.picture.effectiveDepth
        let currentFocus = depth.blur.resolvedFocus(
            atSourceTime: srcTime,
            depthMap: grade.depthMap,
            editedTime: overlayTime,
            timeline: grade.timeline
        )
        let hadMatch = depth.blur.keyframes.contains { abs($0.sourceTime - srcTime) <= Self.keyframeMatchTolerance }
        Self.upsertKeyframe(
            in: &depth.blur.keyframes,
            sourceTime: srcTime,
            focusDepth: currentFocus,
            focusPoint: depth.blur.focusPoint
        )
        if depth.blur.amount == 0 {
            depth.blur.amount = 0.35
        }
        next.picture.depth = depth
        edit(hadMatch ? "Update Focus Keyframe" : "Add Focus Keyframe", scope: .picture, grade: next)
        viewerRedraw.send()
    }

    func deleteDepthFocusKeyframe(atSourceTime sourceTime: Double? = nil) {
        guard isVideo else { return }
        guard let targetTime = sourceTime ?? depthSourceTime() else { return }
        var next = grade
        var depth = next.picture.effectiveDepth
        guard let idx = depth.blur.keyframes.firstIndex(where: { abs($0.sourceTime - targetTime) <= Self.keyframeMatchTolerance }) else {
            return
        }
        depth.blur.keyframes.remove(at: idx)
        next.picture.depth = Self.storedDepth(depth)
        edit("Remove Focus Keyframe", scope: .picture, grade: next)
        viewerRedraw.send()
    }

    func clearDepthFocusKeyframes() {
        guard let keyframes = grade.picture.depth?.blur.keyframes, !keyframes.isEmpty else { return }
        var next = grade
        var depth = next.picture.effectiveDepth
        depth.blur.keyframes.removeAll()
        next.picture.depth = Self.storedDepth(depth)
        edit("Clear Focus Keyframes", scope: .picture, grade: next)
        viewerRedraw.send()
    }

    func seekToDepthFocusKeyframe(_ keyframe: DepthFocusKeyframe) {
        guard isVideo else { return }
        let edited: Double
        if sourceDuration > 0,
           let mapped = grade.timeline.editedTime(forSourceTime: keyframe.sourceTime, sourceDuration: sourceDuration) {
            edited = mapped
        } else {
            edited = max(0, min(duration, keyframe.sourceTime))
        }
        seek(to: edited)
    }

    private static func upsertKeyframe(
        in keyframes: inout [DepthFocusKeyframe],
        sourceTime: Double,
        focusDepth: Double,
        focusPoint: CGPoint?
    ) {
        let clampedTime = max(0, sourceTime)
        let clampedFocus = clampDepthUnit(focusDepth)
        let entry = DepthFocusKeyframe(sourceTime: clampedTime, focusDepth: clampedFocus, focusPoint: focusPoint)
        if let idx = keyframes.firstIndex(where: { abs($0.sourceTime - clampedTime) <= keyframeMatchTolerance }) {
            keyframes[idx] = entry
        } else if keyframes.count < LensBlurSettings.maximumKeyframes {
            keyframes.append(entry)
        }
        keyframes.sort { $0.sourceTime < $1.sourceTime }
    }

    // MARK: - Depth Mask Range Helpers (Style Layers)

    /// Continuous slider binding for `DepthMaskRange` (`near`, `far`, `falloff`) on a `.depth` smart mask layer.
    /// Enforces `0 <= near <= far <= 1` and coalesces drags into a single `"Depth Mask"` undo/Automation step.
    func depthMaskRangeBinding(
        for layerID: UUID,
        _ keyPath: WritableKeyPath<DepthMaskRange, Double>
    ) -> Binding<Double> {
        Binding(
            get: { [self] in
                let range = grade.styleLayers.first(where: { $0.id == layerID })?.smartMask?.depthRange ?? DepthMaskRange()
                return range[keyPath: keyPath]
            },
            set: { [self] value in
                guard let index = grade.styleLayers.firstIndex(where: { $0.id == layerID }),
                      grade.styleLayers[index].mask == .smart,
                      var config = grade.styleLayers[index].smartMask,
                      config.kind == .depth else { return }
                var range = config.depthRange ?? DepthMaskRange()
                let clamped = Self.clampDepthUnit(value)
                if keyPath == \.near {
                    range.near = clamped
                    if range.far < range.near { range.far = range.near }
                } else if keyPath == \.far {
                    range.far = clamped
                    if range.near > range.far { range.near = range.far }
                } else {
                    range[keyPath: keyPath] = clamped
                }
                guard config.depthRange != range else { return }
                config.depthRange = range
                grade.styleLayers[index].smartMask = config
            }
        )
    }

    /// Applies a discrete `DepthMaskRange` (e.g. Foreground / Midground / Background preset or reset) as one undoable edit.
    func setDepthMaskRange(_ range: DepthMaskRange, on layerID: UUID, label: String = "Depth Mask") {
        guard let current = grade.styleLayers.first(where: { $0.id == layerID }),
              current.mask == .smart,
              var config = current.smartMask,
              config.kind == .depth,
              range.isValid,
              config.depthRange != range else { return }
        config.depthRange = range
        _ = updateStyleLayer(layerID, label) { layer in
            SmartMaskEditing.apply(config, to: &layer)
        }
        viewerRedraw.send()
    }

    // MARK: - Helpers

    func depthSourceTime() -> Double? {
        guard isVideo else { return nil }
        let current = overlayTime ?? playhead
        if sourceDuration > 0 {
            if let mapped = grade.timeline.sourceTime(at: current, sourceDuration: sourceDuration) {
                return mapped
            }
            return grade.timeline.segments(sourceDuration: sourceDuration)
                .first(where: { !$0.isGap })?.sourceStart ?? 0
        }
        return max(0, current)
    }

    func depthTrackRangeSummary(for map: DepthMap? = nil) -> String? {
        let active = map ?? grade.depthMap
        guard let track = active?.track,
              let first = track.coverageRanges.first,
              let last = track.coverageRanges.last else { return nil }
        return "Stabilised · \(Self.formatDepthTimecode(first.start))–\(Self.formatDepthTimecode(last.end))"
    }

    static func formatDepthTimecode(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00.00" }
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        let hundredths = Int(((seconds - floor(seconds)) * 100).rounded()) % 100
        return String(format: "%02d:%02d.%02d", mins, secs, hundredths)
    }

    private static func clampDepthUnit(_ value: Double) -> Double {
        value.isFinite ? max(0.0, min(1.0, value)) : 0
    }

    private static func clampDepth(_ value: Double, to range: ClosedRange<Double>) -> Double {
        value.isFinite ? max(range.lowerBound, min(range.upperBound, value)) : range.lowerBound
    }

    private func announceDepthStatus(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let now = ContinuousClock.now
        if let last = depthSession.lastAnnouncementTime {
            let elapsed = last.duration(to: now)
            if depthSession.lastAnnouncementText == trimmed, elapsed < .milliseconds(1500) { return }
            if elapsed < .milliseconds(600) { return }
        }
        depthSession.lastAnnouncementTime = now
        depthSession.lastAnnouncementText = trimmed
        AccessibilityNotification.Announcement(trimmed).post()
    }
}

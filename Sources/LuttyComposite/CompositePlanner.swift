import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Optional saved per-file Lutty edits applied to a single source during Composite planning, preview, and export.
public struct CompositeSourceEditOverrides: Sendable {
    public var timeMap: TimelineTimeMap?
    /// The cuts and speeds behind `timeMap`, so the project's own cuts can be added to them.
    public var timeline: TimelineEdits?
    public var audioEdits: AudioEdits?
    public var inputProfile: InputProfile?
    public var grade: Grade?
    public var cropRectangle: CGRect?
    public var geometry: PictureGeometry?

    public init(
        timeMap: TimelineTimeMap? = nil,
        timeline: TimelineEdits? = nil,
        audioEdits: AudioEdits? = nil,
        inputProfile: InputProfile? = nil,
        grade: Grade? = nil,
        cropRectangle: CGRect? = nil,
        geometry: PictureGeometry? = nil
    ) {
        self.timeMap = timeMap
        self.timeline = timeline
        self.audioEdits = audioEdits
        self.inputProfile = inputProfile
        self.grade = grade
        self.cropRectangle = cropRectangle
        self.geometry = geometry
    }

    public var isEmpty: Bool {
        timeMap == nil && audioEdits == nil && inputProfile == nil && grade == nil && cropRectangle == nil && geometry == nil
    }

    /// Builds `CompositeSourceEditOverrides` from a resolved per-file Lutty `Grade` and optional `sourceDuration`,
    /// preserving every active visual, input-profile, timeline, audio, crop, and geometry edit across App and CLI.
    public static func from(grade: Grade, sourceDuration: CMTime? = nil) -> CompositeSourceEditOverrides {
        let timeMap: TimelineTimeMap?
        if grade.timeline.changesPlayback || grade.timeline.changesShotLevels,
           let sourceDuration,
           sourceDuration.isNumeric,
           sourceDuration > .zero {
            timeMap = grade.timeline.timeMap(sourceDuration: sourceDuration)
        } else {
            timeMap = nil
        }
        let audioEdits: AudioEdits? = grade.audio.isNeutral ? nil : grade.audio
        let inputProfile: InputProfile? = grade.input == .display ? nil : grade.input
        let cropRectangle = grade.cropRectangle
        let geometry: PictureGeometry? = grade.geometry.isIdentity ? nil : grade.geometry
        let hasVisualEdit = grade.rendersScene
            || grade.technicalLook != nil
            || grade.look != nil
            || !grade.styleLayers.isEmpty
            || grade.picture != PictureAdjustments()
            || grade.crop != .original
            || cropRectangle != nil
            || geometry != nil
            || (grade.autoMode != .off && grade.autoAdjustment != nil)
            || grade.shotMatch != nil
            || !grade.retouch.isEmpty
            || !grade.retouchOperations.isEmpty
            || !grade.textOverlays.isEmpty
            || !grade.shotGrades.isEmpty
            || !grade.pictureReplacements.isEmpty
        return CompositeSourceEditOverrides(
            timeMap: timeMap,
            timeline: timeMap == nil ? nil : grade.timeline,
            audioEdits: audioEdits,
            inputProfile: inputProfile,
            grade: hasVisualEdit ? grade : nil,
            cropRectangle: cropRectangle,
            geometry: geometry
        )
    }

    /// The time that the clip's timed edits (replaced screens, text) use: seconds in the clip as edited in Video.
    /// `cutMap` is the clip's timing in the project, when the project leaves out more of it.
    public func gradeTime(for sample: SourceSampleTime, cutMap: TimelineTimeMap?) -> Double? {
        guard sample.sourceTime.isNumeric else { return nil }
        // The held last frame is still part of the clip, although its time is the end.
        let step = CMTime(value: 1, timescale: 1000)
        let sourceTime = sample.isHeld && !sample.isFrozen ? max(.zero, sample.sourceTime - step) : sample.sourceTime
        guard let timeMap else { return sourceTime.seconds }
        let time = sample.isHeld ? max(.zero, sample.localEditedTime - step) : sample.localEditedTime
        guard let cutMap else { return time.seconds }
        if sample.isFrozen, let shown = cutMap.segments.first(where: { $0.id == sample.segmentID }),
           let whole = timeMap.segments.first(where: { $0.isFreeze && $0.sourceStartTime == shown.sourceStartTime }) {
            return min(whole.startTime + (time - shown.startTime), whole.endTime - step).seconds
        }
        // Cuts only move later parts up, so the time before them is never earlier than the time after. A freeze of this
        // frame is another moment.
        let freezes = timeMap.segments.filter(\.isFreeze).map(\.startTime)
        func played(_ source: CMTime) -> [CMTime] {
            timeMap.editedTimes(forSourceTime: source).filter { !freezes.contains($0) }
        }
        var candidates = played(sourceTime)
        // The end of a cut part belongs to no segment.
        if candidates.isEmpty { candidates = played(sourceTime - step) }
        return (candidates.first { $0 >= time - step } ?? candidates.last ?? time).seconds
    }

    /// Draws a replaced screen over the whole frame and takes it out of `grade`. Call it before a part of the frame is
    /// cropped out or covered: after that, the whole replacement would be squeezed into every part.
    package static func drawReplacedScreen(on image: inout CIImage, grade: inout Grade, at time: Double?, engine: GradeEngine) -> Bool {
        guard let time, let replacement = grade.activePictureReplacement(at: time) else { return false }
        image = PictureReplacementRenderer.frame(for: replacement, at: time, targetExtent: image.extent, engine: engine,
                                                 session: grade.pictureReplacementSession)
        // As `GradeEngine` does: ordinary SDR video that stabilisation never moves.
        grade.pictureReplacements = []
        grade.input = .display
        grade.technicalLook = nil
        grade.stabilisation.enabled = false
        grade.stabilisationSolution = nil
        return true
    }

    /// Merges explicit `grade`, `cropRectangle`, and `geometry` overrides into a single `Grade` to run through
    /// `GradeEngine.render`, or returns `nil` when no visual grade/crop/geometry edit is active.
    public func effectiveVisualGrade() -> Grade? {
        guard grade != nil || cropRectangle != nil || geometry != nil else {
            return nil
        }
        var resolved = grade ?? Grade()
        // Video frames decoded through `CompositionSourceReaderPool` already ran HDR/sRGB working-space normalization;
        // retain `.display` unless log scene rendering is explicitly requested on the grade.
        if resolved.input.hdrTransferOverride != nil {
            resolved.input = .display
        }
        if let cropRectangle {
            resolved.cropRectangle = cropRectangle
        }
        if let geometry {
            resolved.geometry = geometry
        }
        return resolved
    }
}

/// One resolved slot within a `CompositePlannedScene`, with both top-left and bottom-left pixel bounds.
public struct CompositePlannedSlot: Equatable, Sendable {
    public let slot: CompositeSlot
    public let sourceID: String?
    public let frameTopLeft: CGRect
    public let frameBottomLeft: CGRect
    public let focusRegion: CompositeRect?

    public init(
        slot: CompositeSlot,
        sourceID: String?,
        frameTopLeft: CGRect,
        frameBottomLeft: CGRect,
        focusRegion: CompositeRect? = nil
    ) {
        self.slot = slot
        self.sourceID = sourceID
        self.frameTopLeft = frameTopLeft
        self.frameBottomLeft = frameBottomLeft
        self.focusRegion = focusRegion
    }

    /// Maps `focusRegion` (normalized top-left `0...1`) into exact source pixel coordinates inside `sourceExtent`.
    /// Returns `sourceExtent` unchanged when `focusRegion` is `nil`.
    public func sourceCropRect(
        for sourceExtent: CGRect,
        origin: CompositeCoordinateOrigin = .bottomLeft
    ) -> CGRect {
        Self.sourceCropRect(for: focusRegion, in: sourceExtent, origin: origin)
    }

    /// Pure mapping from an optional normalized top-left `CompositeRect` into pixel coordinates inside `sourceExtent`.
    public static func sourceCropRect(
        for focusRegion: CompositeRect?,
        in sourceExtent: CGRect,
        origin: CompositeCoordinateOrigin = .bottomLeft
    ) -> CGRect {
        guard let focusRegion,
              !sourceExtent.isEmpty, !sourceExtent.isInfinite,
              focusRegion.x.isFinite, focusRegion.y.isFinite,
              focusRegion.width.isFinite, focusRegion.height.isFinite,
              focusRegion.width > 0, focusRegion.height > 0 else {
            return sourceExtent
        }
        let clampedX = min(1.0, max(0.0, focusRegion.x))
        let clampedY = min(1.0, max(0.0, focusRegion.y))
        let clampedW = min(1.0 - clampedX, max(0.0, focusRegion.width))
        let clampedH = min(1.0 - clampedY, max(0.0, focusRegion.height))
        guard clampedW > 0, clampedH > 0 else { return sourceExtent }

        let x = sourceExtent.minX + CGFloat(clampedX) * sourceExtent.width
        let w = CGFloat(clampedW) * sourceExtent.width
        let h = CGFloat(clampedH) * sourceExtent.height
        let y: CGFloat
        switch origin {
        case .topLeft:
            y = sourceExtent.minY + CGFloat(clampedY) * sourceExtent.height
        case .bottomLeft:
            y = sourceExtent.minY + CGFloat(1.0 - clampedY - clampedH) * sourceExtent.height
        }
        let rect = CGRect(x: x, y: y, width: w, height: h).intersection(sourceExtent)
        return rect.isEmpty ? sourceExtent : rect
    }
}

/// One resolved non-overlapping scene interval `[startTime, endTime)` on the Composite master timeline.
public struct CompositePlannedScene: Equatable, Sendable {
    public let sceneID: String
    public let name: String?
    public let startTime: CMTime
    public let endTime: CMTime
    public let layout: CompositeLayout
    public let slots: [CompositePlannedSlot]
    public let focusSourceID: String?
    public let secondarySourceID: String?
    public let focusRegion: CompositeRect?
    public let titleCard: CompositeTitleCard?
    public let transitionIn: CompositeTransition

    public init(
        sceneID: String,
        name: String? = nil,
        startTime: CMTime,
        endTime: CMTime,
        layout: CompositeLayout,
        slots: [CompositePlannedSlot],
        focusSourceID: String? = nil,
        secondarySourceID: String? = nil,
        focusRegion: CompositeRect? = nil,
        titleCard: CompositeTitleCard? = nil,
        transitionIn: CompositeTransition = .cut
    ) {
        self.sceneID = sceneID
        self.name = name
        self.startTime = startTime
        self.endTime = endTime
        self.layout = layout
        self.slots = slots
        self.focusSourceID = focusSourceID
        self.secondarySourceID = secondarySourceID
        self.focusRegion = focusRegion
        self.titleCard = titleCard
        self.transitionIn = transitionIn
    }

    public var duration: CMTime {
        TimelineTimeMath.offset(.zero, from: startTime, to: endTime)
    }

    fileprivate func timed(from start: CMTime, to end: CMTime, transitionIn: CompositeTransition) -> Self {
        CompositePlannedScene(sceneID: sceneID, name: name, startTime: start, endTime: end, layout: layout,
                              slots: slots, focusSourceID: focusSourceID, secondarySourceID: secondarySourceID,
                              focusRegion: focusRegion, titleCard: titleCard, transitionIn: transitionIn)
    }

    public func slot(for role: CompositeSlotRole) -> CompositePlannedSlot? {
        slots.first { $0.slot.role == role }
    }

    /// Map of per-slot focus regions for passing directly into `CompositeRenderer.compose(...)`.
    public var focusRegionsByRole: [CompositeSlotRole: CompositeRect] {
        var result: [CompositeSlotRole: CompositeRect] = [:]
        for planned in slots {
            if let region = planned.focusRegion {
                result[planned.slot.role] = region
            }
        }
        return result
    }
}

/// One resolved audio voice planned for `CompositionAudioMixer`.
public struct CompositePlannedAudioVoice: Equatable, Sendable {
    public let sourceID: String
    public let role: CompositeSourceRole
    public let masterOffset: CMTime
    public let editedDuration: CMTime
    public let timeMap: TimelineTimeMap?
    public let audioEdits: AudioEdits
    public let baseGain: Double
    public let gainEnvelope: CompositionGainEnvelope
    public let fadeInDuration: Double
    public let fadeOutDuration: Double
    public let isPrimaryVoice: Bool
    public let isDucked: Bool

    public init(
        sourceID: String,
        role: CompositeSourceRole,
        masterOffset: CMTime,
        editedDuration: CMTime,
        timeMap: TimelineTimeMap? = nil,
        audioEdits: AudioEdits = AudioEdits(),
        baseGain: Double = 1.0,
        gainEnvelope: CompositionGainEnvelope = .unity,
        fadeInDuration: Double = 0,
        fadeOutDuration: Double = 0,
        isPrimaryVoice: Bool = false,
        isDucked: Bool = false
    ) {
        self.sourceID = sourceID
        self.role = role
        self.masterOffset = masterOffset
        self.editedDuration = editedDuration
        self.timeMap = timeMap
        self.audioEdits = audioEdits
        self.baseGain = baseGain
        self.gainEnvelope = gainEnvelope
        self.fadeInDuration = fadeInDuration
        self.fadeOutDuration = fadeOutDuration
        self.isPrimaryVoice = isPrimaryVoice
        self.isDucked = isDucked
    }
}

/// Resolved source binding and sample time for one active slot at a given master timestamp.
public struct CompositeSlotSample: Equatable, Sendable {
    public let sourceID: String
    public let sampleTime: SourceSampleTime

    public init(sourceID: String, sampleTime: SourceSampleTime) {
        self.sourceID = sourceID
        self.sampleTime = sampleTime
    }
}

/// Complete resolved frame state at one master timestamp (including optional incoming crossfade blend).
public struct CompositeFrameState: Equatable, Sendable {
    public let masterTime: CMTime
    public let scene: CompositePlannedScene
    public let slotSamples: [CompositeSlotRole: CompositeSlotSample]
    public let outgoingScene: CompositePlannedScene?
    public let outgoingSlotSamples: [CompositeSlotRole: CompositeSlotSample]
    /// `1.0` outside transitions; `0.0...1.0` inside a `.crossfade` transition window (`0` = outgoing, `1` = incoming).
    public let transitionProgress: Double

    public init(
        masterTime: CMTime,
        scene: CompositePlannedScene,
        slotSamples: [CompositeSlotRole: CompositeSlotSample],
        outgoingScene: CompositePlannedScene? = nil,
        outgoingSlotSamples: [CompositeSlotRole: CompositeSlotSample] = [:],
        transitionProgress: Double = 1.0
    ) {
        self.masterTime = masterTime
        self.scene = scene
        self.slotSamples = slotSamples
        self.outgoingScene = outgoingScene
        self.outgoingSlotSamples = outgoingSlotSamples
        self.transitionProgress = transitionProgress
    }

    /// Tuple-view projection matching `[CompositeSlotRole: (sourceID: String, sampleTime: SourceSampleTime)]`.
    public var slotSampleTuples: [CompositeSlotRole: (sourceID: String, sampleTime: SourceSampleTime)] {
        slotSamples.mapValues { (sourceID: $0.sourceID, sampleTime: $0.sampleTime) }
    }
}

/// Pure, deterministic execution plan produced by `CompositePlanner.plan(...)`.
public struct CompositePlan: Equatable, Sendable {
    public let project: CompositeProject
    public let duration: CMTime
    public let frameRate: FrameRate
    public let canvasSize: CGSize
    public let clock: MultiSourceTimelineClock
    public let scenes: [CompositePlannedScene]
    public let audioVoices: [CompositePlannedAudioVoice]
    public let ceilingDB: Double
    public let sourceDurations: [String: CMTime]
    /// The project's callouts in time order, placed with each recording's cuts and speed changes.
    public let annotations: [CompositePlacedAnnotation]
    /// Resolved chapters in exported time derived from `project.marks`.
    public let chapters: [CompositePlannedChapter]

    /// The timing of a recording that this project cuts, for `CompositeSourceEditOverrides.gradeTime`. Nil without cuts.
    public func cutMap(forSourceID id: String) -> TimelineTimeMap? {
        guard project.source(forID: id)?.removedRanges.isEmpty == false else { return nil }
        return clock.source(for: SourceSlotID(id))?.timeMap
    }

    /// The frame a blurred title card shows. Where the recording isn't playing, it is the first frame the project uses.
    package func blurredCardSample(forSourceID id: String, at masterTime: CMTime) -> SourceSampleTime {
        let slotID = SourceSlotID(id)
        if let sample = clock.sampleTime(for: slotID, at: masterTime) { return sample }
        let sourceTime = CompositeProject.blurredSourceFallbackTime(for: project.source(forID: id))
        if let timeline = clock.source(for: slotID) {
            if let local = timeline.timeMap.editedTimes(forSourceTime: sourceTime).first {
                return SourceSampleTime(sourceTime: sourceTime, localEditedTime: local)
            }
            // The original opening may have been cut in Video or Remove Passage.
            // Sample the retained timeline so the grade and picture stay paired.
            if let first = timeline.timeMap.segments.first(where: { $0.kind != .gap }) {
                return SourceSampleTime(sourceTime: first.sourceStartTime, localEditedTime: first.startTime,
                                        segmentID: first.id, isFrozen: first.kind == .freeze)
            }
        }
        return SourceSampleTime(sourceTime: sourceTime, localEditedTime: .zero)
    }

    public init(
        project: CompositeProject,
        duration: CMTime,
        frameRate: FrameRate,
        canvasSize: CGSize,
        clock: MultiSourceTimelineClock,
        scenes: [CompositePlannedScene],
        audioVoices: [CompositePlannedAudioVoice],
        ceilingDB: Double,
        sourceDurations: [String: CMTime]
    ) {
        self.project = project
        self.duration = duration
        self.frameRate = frameRate
        self.canvasSize = canvasSize
        self.clock = clock
        self.scenes = scenes
        self.audioVoices = audioVoices
        self.ceilingDB = ceilingDB
        self.sourceDurations = sourceDurations
        self.annotations = project.placedAnnotations(clock: clock)
        self.chapters = CompositeProject.resolvePlannedChapters(
            marks: project.marks,
            exportedDurationSeconds: TimelineTimeMath.isTimelineTime(duration) ? duration.seconds : 0
        )
    }

    /// Export chapters derived from `project.marks` in exported video time.
    public var exportChapters: [ExportChapter] {
        chapters.map(\.exportChapter)
    }

    /// Total number of output frames covering `[0, duration)` at `frameRate`.
    public var frameCount: Int {
        MultiSourceTimelineClock.frameCount(for: duration, frameRate: frameRate)
    }

    /// Returns the active planned scene covering `masterTime`, or `nil` if out of range.
    public func scene(at masterTime: CMTime) -> CompositePlannedScene? {
        guard TimelineTimeMath.isTimelineTime(masterTime), masterTime >= .zero, !scenes.isEmpty else {
            return nil
        }
        if let exact = scenes.first(where: { $0.startTime <= masterTime && masterTime < $0.endTime }) {
            return exact
        }
        if let last = scenes.last, masterTime == last.endTime {
            return last
        }
        return nil
    }

    /// Resolves the active scene, per-slot source sample times, and any active crossfade outgoing scene at `masterTime`.
    public func frameState(at masterTime: CMTime) -> CompositeFrameState? {
        guard TimelineTimeMath.isTimelineTime(masterTime), masterTime >= .zero, !scenes.isEmpty else {
            return nil
        }
        let sceneIndex: Int
        if let found = scenes.firstIndex(where: { $0.startTime <= masterTime && masterTime < $0.endTime }) {
            sceneIndex = found
        } else if let last = scenes.last, masterTime == last.endTime {
            sceneIndex = scenes.count - 1
        } else {
            return nil
        }

        let activeScene = scenes[sceneIndex]
        let activeSamples = resolveSlotSamples(for: activeScene, at: masterTime)

        if sceneIndex > 0, case let .crossfade(requestedDuration) = activeScene.transitionIn, requestedDuration > 0 {
            let previousScene = scenes[sceneIndex - 1]
            let elapsed = (masterTime - activeScene.startTime).seconds
            let effectiveDuration = min(requestedDuration, max(0, activeScene.duration.seconds))
            if effectiveDuration > 0, elapsed >= 0, elapsed < effectiveDuration {
                let progress = min(1.0, max(0.0, elapsed / effectiveDuration))
                let outgoingSamples = resolveSlotSamples(for: previousScene, at: masterTime)
                return CompositeFrameState(
                    masterTime: masterTime,
                    scene: activeScene,
                    slotSamples: activeSamples,
                    outgoingScene: previousScene,
                    outgoingSlotSamples: outgoingSamples,
                    transitionProgress: progress
                )
            }
        }

        return CompositeFrameState(
            masterTime: masterTime,
            scene: activeScene,
            slotSamples: activeSamples,
            outgoingScene: nil,
            outgoingSlotSamples: [:],
            transitionProgress: 1.0
        )
    }

    private func resolveSlotSamples(
        for scene: CompositePlannedScene,
        at masterTime: CMTime
    ) -> [CompositeSlotRole: CompositeSlotSample] {
        var result: [CompositeSlotRole: CompositeSlotSample] = [:]
        for plannedSlot in scene.slots {
            guard let sourceID = plannedSlot.sourceID else { continue }
            guard let sample = clock.sampleTime(for: SourceSlotID(sourceID), at: masterTime) else {
                continue
            }
            if let source = project.source(forID: sourceID), let region = source.region {
                let nativeSeconds = sample.sourceTime.isNumeric
                    ? sample.sourceTime.seconds
                    : CompositeProject.nativeTime(for: source, atMasterSeconds: masterTime.seconds)
                let isTerminalFrame = masterTime == duration
                    && region.endSeconds.map { abs(nativeSeconds - $0) <= 1e-2 } == true
                if !region.covers(timeSeconds: nativeSeconds) && !isTerminalFrame {
                    continue
                }
            }
            result[plannedSlot.slot.role] = CompositeSlotSample(sourceID: sourceID, sampleTime: sample)
        }
        return result
    }
}

/// Pure, deterministic Composite planner compiling a `CompositeProject` into a `CompositePlan`
/// backed by `MultiSourceTimelineClock`, resolved per-aspect slot frames, focus regions, and ducked audio voices.
public enum CompositePlanner {
    private static let defaultTitleOrStillDurationSeconds: Double = 3.0
    private static let defaultDuckRampSeconds: Double = 0.25

    public static func plan(
        _ project: CompositeProject,
        sourceDurations: [String: CMTime] = [:],
        sourceEdits: [String: CompositeSourceEditOverrides] = [:],
        speechRanges: [String: [SpeechActivityRange]] = [:]
    ) throws -> CompositePlan {
        try project.validate()

        let canvasSize = project.output.canvasSize
        let frameRate = project.output.frameRate

        // 1. Resolve per-source durations and non-still timelines first so we know natural composition duration.
        var resolvedDurations: [String: CMTime] = [:]
        var nonStillTimelines: [CompositionSourceTimeline] = []
        var stillSources: [CompositeSource] = []

        for source in project.sources {
            let override = sourceEdits[source.id]
            let masterOffset = TimelineEdits.roundedTime(source.offsetSeconds)

            if source.isStillImage {
                stillSources.append(source)
                if let explicit = sourceDurations[source.id], TimelineTimeMath.isTimelineTime(explicit), explicit > .zero {
                    resolvedDurations[source.id] = explicit
                } else if let seconds = source.durationSeconds, seconds.isFinite, seconds > 0 {
                    resolvedDurations[source.id] = TimelineEdits.roundedTime(seconds)
                }
                continue
            }

            let timeMap: TimelineTimeMap
            let cutMap = source.removedRanges.isEmpty ? nil
                : effectiveTimeMap(for: source, duration: sourceDurations[source.id], sourceEdits: sourceEdits)
            if let customMap = cutMap ?? override?.timeMap {
                timeMap = customMap
                resolvedDurations[source.id] = customMap.sourceDuration
            } else {
                let dur: CMTime
                if let probed = sourceDurations[source.id], TimelineTimeMath.isTimelineTime(probed), probed > .zero {
                    dur = probed
                } else if let stored = source.durationSeconds, stored.isFinite, stored > 0 {
                    dur = TimelineEdits.roundedTime(stored)
                } else {
                    dur = .zero
                }
                resolvedDurations[source.id] = dur
                let segID = Self.deterministicSegmentUUID(forSourceID: source.id)
                let segments: [TimelineSegment]
                if dur > .zero {
                    if source.trimStartSeconds != nil || source.trimEndSeconds != nil {
                        let rawDurSeconds = dur.seconds
                        let trimStart = min(rawDurSeconds, max(0, source.trimStartSeconds ?? 0))
                        let trimEnd = min(rawDurSeconds, source.trimEndSeconds ?? rawDurSeconds)
                        if trimEnd > trimStart + 1e-6 {
                            let sStart = TimelineEdits.roundedTime(trimStart)
                            let sEnd = TimelineEdits.roundedTime(trimEnd)
                            let editedDur = TimelineTimeMath.offset(.zero, from: sStart, to: sEnd)
                            segments = [TimelineSegment(
                                id: segID,
                                kind: .clip,
                                startTime: .zero,
                                endTime: editedDur,
                                sourceStartTime: sStart,
                                sourceEndTime: sEnd
                            )]
                        } else {
                            segments = [TimelineSegment(id: segID, kind: .clip, startTime: .zero, endTime: dur, sourceStartTime: .zero, sourceEndTime: dur)]
                        }
                    } else {
                        segments = [TimelineSegment(id: segID, kind: .clip, startTime: .zero, endTime: dur, sourceStartTime: .zero, sourceEndTime: dur)]
                    }
                } else {
                    segments = []
                }
                timeMap = TimelineTimeMap(segments: segments, sourceDuration: max(.zero, dur))
            }

            nonStillTimelines.append(CompositionSourceTimeline(
                slotID: SourceSlotID(source.id),
                timeMap: timeMap,
                masterOffset: masterOffset,
                endPolicy: project.output.endPolicy
            ))
        }

        let preliminaryClock = MultiSourceTimelineClock(sources: nonStillTimelines)

        // 2. Determine total composition duration from non-still media extent and explicit scene ends.
        var totalDuration = preliminaryClock.naturalDuration
        let sortedScenes = project.scenes.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.startSeconds != rhs.element.startSeconds {
                    return lhs.element.startSeconds < rhs.element.startSeconds
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        // Regions follow the footage, so once it is cut shorter a later region's scene must not hold the video open.
        let cutRegionSourceIDs = Set(project.sources.filter {
            $0.region?.isTimeBounded == true && (sourceEdits[$0.id]?.timeMap != nil || !$0.removedRanges.isEmpty)
        }.map(\.id))
        func showsCutRegion(_ scene: CompositeScene) -> Bool {
            scene.titleCard == nil && [scene.focusSourceID, scene.secondarySourceID, scene.cameraSourceID]
                .contains { $0.map(cutRegionSourceIDs.contains) ?? false }
        }

        for scene in sortedScenes {
            let start = TimelineEdits.roundedTime(scene.startSeconds)
            if start >= totalDuration, showsCutRegion(scene) { continue }
            if let durSec = scene.durationSeconds {
                let end = TimelineTimeMath.add(start, TimelineEdits.roundedTime(durSec))
                if TimelineTimeMath.isTimelineTime(end), end > totalDuration {
                    totalDuration = end
                }
            } else if scene.layoutID == "title-card" || scene.titleCard != nil {
                let minEnd = TimelineTimeMath.add(start, TimelineEdits.roundedTime(defaultTitleOrStillDurationSeconds))
                if TimelineTimeMath.isTimelineTime(minEnd), minEnd > totalDuration {
                    totalDuration = minEnd
                }
            } else if start > totalDuration {
                let minEnd = TimelineTimeMath.add(start, TimelineEdits.roundedTime(defaultTitleOrStillDurationSeconds))
                if TimelineTimeMath.isTimelineTime(minEnd), minEnd > totalDuration {
                    totalDuration = minEnd
                }
            }
        }

        if totalDuration <= .zero {
            let maxStillDuration = stillSources.compactMap { resolvedDurations[$0.id] }.max() ?? .zero
            if maxStillDuration > .zero {
                totalDuration = maxStillDuration
            } else if !sortedScenes.isEmpty || !stillSources.isEmpty {
                totalDuration = TimelineEdits.roundedTime(defaultTitleOrStillDurationSeconds)
            }
        }

        // 3. Build final `MultiSourceTimelineClock` including still-image sources (represented as freeze frames).
        var allTimelines = nonStillTimelines
        for still in stillSources {
            let masterOffset = TimelineEdits.roundedTime(still.offsetSeconds)
            let explicitDuration = resolvedDurations[still.id]
            let span: CMTime
            if let explicitDuration, explicitDuration > .zero {
                span = explicitDuration
            } else {
                let needed = TimelineTimeMath.offset(.zero, from: min(.zero, masterOffset), to: max(totalDuration, masterOffset))
                span = needed > .zero ? needed : TimelineEdits.roundedTime(defaultTitleOrStillDurationSeconds)
            }
            resolvedDurations[still.id] = span
            let freezeSegment = TimelineSegment(
                id: Self.deterministicSegmentUUID(forSourceID: still.id),
                kind: .freeze,
                startTime: .zero,
                endTime: span,
                sourceStartTime: .zero,
                sourceEndTime: .zero
            )
            let stillMap = TimelineTimeMap(segments: [freezeSegment], sourceDuration: span)
            allTimelines.append(CompositionSourceTimeline(
                slotID: SourceSlotID(still.id),
                timeMap: stillMap,
                masterOffset: masterOffset,
                endPolicy: explicitDuration != nil ? project.output.endPolicy : .holdLastFrame
            ))
        }
        let clock = MultiSourceTimelineClock(sources: allTimelines)
        for scene in project.scenes {
            guard case let .blurredSource(id) = scene.titleCard?.background,
                  sourceEdits[id]?.timeMap != nil || project.source(forID: id)?.removedRanges.isEmpty == false
            else { continue }
            guard clock.source(for: SourceSlotID(id))?.timeMap.segments.contains(where: { $0.kind != .gap }) == true else {
                throw CompositeProjectError.validationFailed("The blurred title has no remaining picture. Choose a different background.")
            }
        }

        // 4. Plan non-overlapping scenes with bound slots, pixel frames (both origins), and focus regions.
        let effectiveScenes: [CompositeScene]
        if sortedScenes.isEmpty {
            let defaultFocus = project.defaultFocusSourceID(at: 0)
            let defaultSecondary = project.defaultSecondarySourceID(excluding: defaultFocus, at: 0)
            let defaultCamera = project.defaultCameraSourceID(at: 0)
            effectiveScenes = [
                CompositeScene(
                    id: "scene-1",
                    startSeconds: 0,
                    layoutID: "presenter",
                    focusSourceID: defaultFocus,
                    secondarySourceID: defaultSecondary,
                    cameraSourceID: defaultCamera,
                    transitionIn: .cut
                ),
            ]
        } else {
            effectiveScenes = sortedScenes
        }

        let backgroundSourceID = project.sources.first(where: { $0.role == .background })?.id

        var plannedScenes: [CompositePlannedScene] = []
        plannedScenes.reserveCapacity(effectiveScenes.count)

        for idx in effectiveScenes.indices {
            let scene = effectiveScenes[idx]
            let startTime = TimelineEdits.roundedTime(scene.startSeconds)
            let nextStart: CMTime = idx + 1 < effectiveScenes.count
                ? TimelineEdits.roundedTime(effectiveScenes[idx + 1].startSeconds)
                : totalDuration
            let rawEnd: CMTime
            if let durSeconds = scene.durationSeconds {
                rawEnd = TimelineTimeMath.add(startTime, TimelineEdits.roundedTime(durSeconds))
            } else {
                rawEnd = max(startTime, nextStart)
            }
            let endTime: CMTime = idx + 1 < effectiveScenes.count
                ? min(rawEnd, nextStart)
                : max(startTime, rawEnd)

            // A cut can leave a scene past the end while its footage still plays earlier on.
            guard endTime > startTime || effectiveScenes.count == 1 || showsCutRegion(scene) else { continue }

            let layout: CompositeLayout
            if let custom = scene.customLayout {
                layout = custom
            } else if let found = project.layout(forID: scene.layoutID) {
                layout = found
            } else {
                throw CompositeProjectError.validationFailed(
                    "Scene '\(scene.id)' references unknown layoutID '\(scene.layoutID)'."
                )
            }

            let resolvedFocusID = scene.focusSourceID ?? project.defaultFocusSourceID(at: scene.startSeconds)
            let resolvedSecondaryID = scene.secondarySourceID ?? project.defaultSecondarySourceID(excluding: resolvedFocusID, at: scene.startSeconds)
            let resolvedCameraID = scene.cameraSourceID ?? project.defaultCameraSourceID(at: scene.startSeconds)

            let topLeftFrames = layout.resolvedFrames(
                canvasWidth: Double(canvasSize.width),
                canvasHeight: Double(canvasSize.height),
                origin: .topLeft,
                snapToPixels: true
            )
            let bottomLeftFrames = layout.resolvedFrames(
                canvasWidth: Double(canvasSize.width),
                canvasHeight: Double(canvasSize.height),
                origin: .bottomLeft,
                snapToPixels: true
            )

            let hasFocusSlot = topLeftFrames.contains { $0.0.role == .focus }
            var plannedSlots: [CompositePlannedSlot] = []
            plannedSlots.reserveCapacity(topLeftFrames.count)

            for ((slot, topLeft), (_, bottomLeft)) in zip(topLeftFrames, bottomLeftFrames) {
                let boundSourceID: String?
                switch slot.role {
                case .background:
                    boundSourceID = backgroundSourceID
                case .camera:
                    boundSourceID = resolvedCameraID
                case .focus:
                    boundSourceID = resolvedFocusID
                case .secondary:
                    boundSourceID = resolvedSecondaryID
                case .card:
                    boundSourceID = nil
                }

                let slotFocusRegion: CompositeRect?
                if let draft = project.appliedDraft, scene.focusRegion == draft.focusRegion {
                    // The draft framed one recording. Another put in its place later shows whole.
                    slotFocusRegion = slot.role == .focus && boundSourceID == draft.framedSourceID ? draft.focusRegion : nil
                } else if slot.role == .focus {
                    slotFocusRegion = scene.focusRegion
                } else if slot.role == .camera && !hasFocusSlot {
                    slotFocusRegion = scene.focusRegion
                } else {
                    slotFocusRegion = nil
                }

                plannedSlots.append(CompositePlannedSlot(
                    slot: slot,
                    sourceID: boundSourceID,
                    frameTopLeft: topLeft,
                    frameBottomLeft: bottomLeft,
                    focusRegion: slotFocusRegion
                ))
            }

            plannedScenes.append(CompositePlannedScene(
                sceneID: scene.id,
                name: scene.name,
                startTime: startTime,
                endTime: endTime,
                layout: layout,
                slots: plannedSlots,
                focusSourceID: resolvedFocusID,
                secondarySourceID: resolvedSecondaryID,
                focusRegion: scene.focusRegion,
                titleCard: scene.titleCard,
                transitionIn: scene.transitionIn
            ))
        }

        plannedScenes = scenesFollowingRegions(
            plannedScenes, in: project, clock: clock, totalDuration: totalDuration,
            sourceDurations: sourceDurations, sourceEdits: sourceEdits)

        // 5. Plan audio voices with primary voice, duplicate suppression, non-primary default off, and music ducking.
        let plannedAudioVoices = planAudioVoices(
            for: project,
            clock: clock,
            totalDuration: totalDuration,
            sourceEdits: sourceEdits,
            speechRanges: speechRanges
        )

        return CompositePlan(
            project: project,
            duration: totalDuration,
            frameRate: frameRate,
            canvasSize: canvasSize,
            clock: clock,
            scenes: plannedScenes,
            audioVoices: plannedAudioVoices,
            ceilingDB: project.audio.ceilingDB,
            sourceDurations: resolvedDurations
        )
    }

    // MARK: - Regions After Cuts

    /// A region covers one stretch of its recording. Cutting the recording in Video moves that stretch, so scenes can
    /// end up over footage their regions don't cover, which draws nothing. There, use the scene that the footage had
    /// before those cuts. Where that scene left it empty it stays empty: the person may have hidden it on purpose.
    private static func scenesFollowingRegions(
        _ scenes: [CompositePlannedScene],
        in project: CompositeProject,
        clock: MultiSourceTimelineClock,
        totalDuration: CMTime,
        sourceDurations: [String: CMTime],
        sourceEdits: [String: CompositeSourceEditOverrides]
    ) -> [CompositePlannedScene] {
        let sources = Dictionary(project.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        func boundedSources(of scene: CompositePlannedScene) -> [CompositeSource] {
            scene.slots.compactMap { planned in
                guard planned.slot.role != .background, let id = planned.sourceID, let source = sources[id],
                      source.region?.isTimeBounded == true else { return nil }
                return source
            }
        }
        let bounded = scenes.map(boundedSources)
        let regionSources = Dictionary(bounded.joined().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }).values
        guard regionSources.contains(where: { sourceEdits[$0.id]?.timeMap != nil }) else { return scenes }
        let uncutMaps = Dictionary(uniqueKeysWithValues: regionSources.map {
            ($0.id, effectiveTimeMap(for: $0, duration: sourceDurations[$0.id], sourceEdits: [:]))
        })

        func covers(_ candidates: [CompositeSource], at time: CMTime) -> Bool {
            candidates.allSatisfy { source in
                guard let sample = clock.sampleTime(for: SourceSlotID(source.id), at: time) else { return true }
                return sample.isHeld || source.region?.covers(timeSeconds: sample.sourceTime.seconds) == true
            }
        }

        /// The scene that showed this footage before it was cut in Video, if its regions cover the footage.
        func sceneMadeForFootage(under candidates: [CompositeSource], at time: CMTime) -> Int? {
            for source in candidates where sourceEdits[source.id]?.timeMap != nil {
                guard let sample = clock.sampleTime(for: SourceSlotID(source.id), at: time), !sample.isHeld else { continue }
                let played = uncutMaps[source.id].flatMap { $0 }.map { $0.editedTimes(forSourceTime: sample.sourceTime).first }
                    ?? sample.sourceTime
                guard let played else { continue }
                let master = TimelineTimeMath.add(TimelineEdits.roundedTime(source.offsetSeconds), played)
                // Scenes are planned on the shorter, cut video, so the last ones may end early or not play at all.
                guard let index = scenes.lastIndex(where: { $0.startTime <= master }),
                      master < scenes[index].endTime || scenes[index].endTime >= totalDuration,
                      !bounded[index].isEmpty,
                      bounded[index].allSatisfy({ $0.path == source.path }),
                      covers(bounded[index], at: time) else { continue }
                return index
            }
            return nil
        }

        // Every moment where the footage under a scene can change stretch: region edges, cuts, and where each scene
        // started and ended before the cuts.
        var changes: Set<CMTime> = []
        for source in regionSources {
            guard let timeline = clock.source(for: SourceSlotID(source.id)) else { continue }
            let edges = [source.region?.startSeconds, source.region?.endSeconds].compactMap { $0 }
                .flatMap { timeline.timeMap.editedTimes(forSourceTime: TimelineEdits.roundedTime($0)) }
            let offset = TimelineEdits.roundedTime(source.offsetSeconds)
            let sceneEdges = scenes.flatMap { [$0.startTime, $0.endTime] }.filter { $0 >= offset }.flatMap { time in
                let played = time - offset
                let recorded = uncutMaps[source.id].flatMap { $0 }.map { $0.primarySample(atEditedTime: played)?.sourceTime } ?? played
                return recorded.map { timeline.timeMap.editedTimes(forSourceTime: $0) } ?? []
            }
            for edited in edges + sceneEdges + timeline.timeMap.segments.map(\.startTime) {
                changes.insert(TimelineTimeMath.add(timeline.masterOffset, edited))
            }
        }
        let sortedChanges = changes.sorted()

        var result: [CompositePlannedScene] = []
        for (index, scene) in scenes.enumerated() {
            if bounded[index].isEmpty {
                result.append(scene)
                continue
            }
            let sceneEnd = min(scene.endTime, totalDuration)
            let edges = [scene.startTime] + sortedChanges.filter { $0 > scene.startTime && $0 < sceneEnd } + [sceneEnd]
            for (start, end) in zip(edges, edges.dropFirst()) where end > start {
                let middle = CMTimeMultiplyByRatio(start + end, multiplier: 1, divisor: 2)
                let shown = covers(bounded[index], at: middle) ? index
                    : sceneMadeForFootage(under: bounded[index], at: middle) ?? index
                if let last = result.last, last.sceneID == scenes[shown].sceneID, last.endTime == start {
                    result[result.count - 1] = last.timed(from: last.startTime, to: end, transitionIn: last.transitionIn)
                } else {
                    let isFirst = !result.contains { $0.sceneID == scenes[shown].sceneID }
                    result.append(scenes[shown].timed(from: start, to: end,
                                                      transitionIn: isFirst ? scenes[shown].transitionIn : .cut))
                }
            }
        }
        return result.isEmpty ? scenes : result
    }

    // MARK: - Audio Voice & Ducking Planner

    private static func planAudioVoices(
        for project: CompositeProject,
        clock: MultiSourceTimelineClock,
        totalDuration: CMTime,
        sourceEdits: [String: CompositeSourceEditOverrides],
        speechRanges: [String: [SpeechActivityRange]]
    ) -> [CompositePlannedAudioVoice] {
        let primaryVoiceID = resolvePrimaryVoiceID(in: project)

        let duckEnvelope: CompositionGainEnvelope
        let hasActiveDuck: Bool
        if let primaryVoiceID, let editedSpeech = speechRanges[primaryVoiceID] {
            let masterRanges = masterSpeechRanges(
                from: editedSpeech,
                for: primaryVoiceID,
                clock: clock,
                totalDuration: totalDuration
            )
            if !masterRanges.isEmpty, project.audio.musicDuckDB.isFinite, project.audio.musicDuckDB < 0 {
                let speechEnvelope = SpeechDuckingEnvelope(
                    speechRanges: masterRanges,
                    duckDB: project.audio.musicDuckDB,
                    parameters: .default
                )
                duckEnvelope = CompositionGainEnvelope(speechEnvelope)
                hasActiveDuck = !speechEnvelope.isUnity
            } else {
                duckEnvelope = .unity
                hasActiveDuck = false
            }
        } else {
            // Speech ranges are not known yet or could not be measured: keep clip-span ducking.
            let voiceSpans: [(start: Double, end: Double)] = primaryVoiceID.flatMap { voiceID in
                activeMasterAudioSpans(for: voiceID, in: project, clock: clock, totalDuration: totalDuration)
            } ?? []
            duckEnvelope = buildDuckingEnvelope(
                voiceSpans: voiceSpans,
                duckDB: project.audio.musicDuckDB,
                rampSeconds: defaultDuckRampSeconds
            )
            hasActiveDuck = !voiceSpans.isEmpty && project.audio.musicDuckDB < 0
        }

        // Deduplicate audio voices by canonical parent file URL so sibling virtual regions sharing one recording
        // never play double audio even when `audioDuplicateOfSourceID` is omitted.
        let orderedSources: [CompositeSource]
        if let primaryVoiceID,
           let primaryIdx = project.sources.firstIndex(where: { $0.id == primaryVoiceID }) {
            var reordered = project.sources
            let primary = reordered.remove(at: primaryIdx)
            reordered.insert(primary, at: 0)
            orderedSources = reordered
        } else {
            orderedSources = project.sources
        }

        var claimedCanonicalPaths: Set<String> = []
        var voices: [CompositePlannedAudioVoice] = []
        for source in orderedSources {
            let sourceCarriesAudio = source.hasAudio || source.role == .voice || source.role == .music
            guard sourceCarriesAudio, !source.isStillImage else { continue }

            // Duplicate audio suppression: never play a duplicate track alongside its target.
            if let duplicateOf = source.audioDuplicateOfSourceID,
               project.source(forID: duplicateOf) != nil {
                continue
            }

            let explicitMuted = project.audio.sourceMuted[source.id]
            let isMuted = explicitMuted ?? source.audioMuted
            guard !isMuted else { continue }

            let isPrimary = (source.id == primaryVoiceID)
            let isMusic = (source.role == .music)
            let explicitLevel = project.audio.sourceLevels[source.id]

            // Plan 80: primary voice & music are active by default; other source audio is off by default
            // unless explicitly enabled via `sourceLevels[id] > 0` or `sourceMuted[id] == false`.
            let enabled: Bool
            if isPrimary || isMusic {
                enabled = true
            } else if let explicitLevel, explicitLevel > 0 {
                enabled = true
            } else if explicitMuted == false {
                enabled = true
            } else {
                enabled = false
            }
            guard enabled else { continue }

            let canonicalPath = source.resolvedURL().standardizedFileURL.path
            guard claimedCanonicalPaths.insert(canonicalPath).inserted else { continue }

            let baseGain = explicitLevel ?? source.audioGain
            guard baseGain.isFinite, baseGain > 0 else { continue }

            let edits = sourceEdits[source.id]?.audioEdits ?? source.audioEdits ?? AudioEdits()
            guard !edits.silencesTrack else { continue }

            let timeline = clock.source(for: SourceSlotID(source.id))
            let masterOffset = timeline?.masterOffset ?? TimelineEdits.roundedTime(source.offsetSeconds)
            let editedDuration = timeline?.timeMap.editedDuration
                ?? source.durationSeconds.map { TimelineEdits.roundedTime($0) }
                ?? totalDuration
            let hasTrim = source.trimStartSeconds != nil || source.trimEndSeconds != nil
            let timeMap = source.removedRanges.isEmpty
                ? sourceEdits[source.id]?.timeMap ?? (hasTrim ? timeline?.timeMap : nil)
                : timeline?.timeMap

            let shouldDuck = isMusic && hasActiveDuck
            let envelope = shouldDuck ? duckEnvelope : .unity

            voices.append(CompositePlannedAudioVoice(
                sourceID: source.id,
                role: source.role,
                masterOffset: masterOffset,
                editedDuration: editedDuration,
                timeMap: timeMap,
                audioEdits: edits,
                baseGain: baseGain,
                gainEnvelope: envelope,
                fadeInDuration: project.audio.fadeInSeconds,
                fadeOutDuration: project.audio.fadeOutSeconds,
                isPrimaryVoice: isPrimary,
                isDucked: shouldDuck
            ))
        }
        return voices
    }

    package static func resolvePrimaryVoiceID(in project: CompositeProject) -> String? {
        if let explicit = project.audio.primaryVoiceSourceID,
           let source = project.source(forID: explicit),
           !(project.audio.sourceMuted[explicit] ?? source.audioMuted) {
            return explicit
        }
        let nonMutedAudioSources = project.sources.filter { source in
            let carriesAudio = source.hasAudio || source.role == .voice
            let muted = project.audio.sourceMuted[source.id] ?? source.audioMuted
            return carriesAudio && !muted && source.role != .music && source.audioDuplicateOfSourceID == nil
        }
        if let voice = nonMutedAudioSources.first(where: { $0.role == .voice }) {
            return voice.id
        }
        if let camera = nonMutedAudioSources.first(where: { $0.role == .camera }) {
            return camera.id
        }
        return nonMutedAudioSources.first?.id
    }

    /// The voices of `plan` with the music following measured speech, as `plan(_:speechRanges:)` would have made them.
    package static func audioVoices(
        of plan: CompositePlan,
        sourceEdits: [String: CompositeSourceEditOverrides],
        speechRanges: [String: [SpeechActivityRange]]
    ) -> [CompositePlannedAudioVoice] {
        guard !speechRanges.isEmpty else { return plan.audioVoices }
        return planAudioVoices(for: plan.project, clock: plan.clock, totalDuration: plan.duration,
                               sourceEdits: sourceEdits, speechRanges: speechRanges)
    }

    package static func hasDuckableMusic(in project: CompositeProject) -> Bool {
        guard project.audio.musicDuckDB.isFinite, project.audio.musicDuckDB < 0 else { return false }
        return project.sources.contains { source in
            guard source.role == .music, !source.isStillImage else { return false }
            if let duplicateOf = source.audioDuplicateOfSourceID,
               project.source(forID: duplicateOf) != nil {
                return false
            }
            let isMuted = project.audio.sourceMuted[source.id] ?? source.audioMuted
            guard !isMuted else { return false }
            let gain = project.audio.sourceLevels[source.id] ?? source.audioGain
            return gain.isFinite && gain > 0
        }
    }

    package static func effectiveTimeMap(
        for source: CompositeSource,
        duration: CMTime?,
        sourceEdits: [String: CompositeSourceEditOverrides]
    ) -> TimelineTimeMap? {
        let customMap = sourceEdits[source.id]?.timeMap
        if source.removedRanges.isEmpty, let customMap { return customMap }
        guard !source.removedRanges.isEmpty || source.trimStartSeconds != nil || source.trimEndSeconds != nil else {
            return nil
        }
        let dur: CMTime
        if let duration, TimelineTimeMath.isTimelineTime(duration), duration > .zero {
            dur = duration
        } else if let stored = source.durationSeconds, stored.isFinite, stored > 0 {
            dur = TimelineEdits.roundedTime(stored)
        } else if let customMap, TimelineTimeMath.isTimelineTime(customMap.sourceDuration), customMap.sourceDuration > .zero {
            dur = customMap.sourceDuration
        } else {
            return customMap
        }
        if !source.removedRanges.isEmpty {
            // Cuts made in Video replace the project's trim, here as below.
            guard customMap == nil || sourceEdits[source.id]?.timeline != nil else { return customMap }
            return cutTimeMap(for: source, timeline: sourceEdits[source.id]?.timeline ?? TimelineEdits(),
                              trims: customMap == nil, duration: dur)
        }
        let rawDurSeconds = dur.seconds
        let trimStart = min(rawDurSeconds, max(0, source.trimStartSeconds ?? 0))
        let trimEnd = min(rawDurSeconds, source.trimEndSeconds ?? rawDurSeconds)
        guard trimEnd > trimStart + 1e-6 else { return nil }
        let sStart = TimelineEdits.roundedTime(trimStart)
        let sEnd = TimelineEdits.roundedTime(trimEnd)
        let editedDur = TimelineTimeMath.offset(.zero, from: sStart, to: sEnd)
        let segment = TimelineSegment(
            id: deterministicSegmentUUID(forSourceID: source.id),
            kind: .clip,
            startTime: .zero,
            endTime: editedDur,
            sourceStartTime: sStart,
            sourceEndTime: sEnd
        )
        return TimelineTimeMap(segments: [segment], sourceDuration: dur)
    }

    /// `timeline` without the parts of the recording this project leaves out.
    private static func cutTimeMap(for source: CompositeSource, timeline: TimelineEdits, trims: Bool,
                                   duration: CMTime) -> TimelineTimeMap {
        var kept: [Range<CMTime>] = []
        var cursor = trims ? TimelineEdits.roundedTime(max(0, source.trimStartSeconds ?? 0)) : .zero
        let end = trims ? min(duration, source.trimEndSeconds.map { TimelineEdits.roundedTime($0) } ?? duration) : duration
        for removed in source.removedRanges {
            let start = min(end, TimelineEdits.roundedTime(removed.startSeconds))
            if start > cursor { kept.append(cursor..<start) }
            cursor = max(cursor, TimelineEdits.roundedTime(removed.endSeconds))
        }
        if end > cursor { kept.append(cursor..<end) }

        let isShown = timeline.segments(sourceDuration: duration).contains { segment in
            segment.kind == .clip && kept.contains { $0.lowerBound < segment.sourceEndTime && $0.upperBound > segment.sourceStartTime }
        }
        guard isShown else { return TimelineTimeMap(segments: [], sourceDuration: duration) }
        var cut = timeline
        // The same cuts must give an equal plan each time, or the preview would reload its sound.
        var count = 0
        cut.keepOnly(sourceRanges: kept, sourceDuration: duration, keepsGaps: true) {
            count += 1
            return deterministicSegmentUUID(forSourceID: "\(source.id)#cut\(count)")
        }
        return cut.timeMap(sourceDuration: duration)
    }

    private static func masterSpeechRanges(
        from editedRanges: [SpeechActivityRange],
        for sourceID: String,
        clock: MultiSourceTimelineClock,
        totalDuration: CMTime
    ) -> [SpeechActivityRange] {
        let totalSec = max(0, totalDuration.seconds)
        guard totalSec > 0 else { return [] }
        guard let timeline = clock.source(for: SourceSlotID(sourceID)) else { return [] }
        let offsetSec = timeline.masterOffset.seconds
        let editedDur = max(0, timeline.timeMap.editedDuration.seconds)
        guard editedDur > 0 else { return [] }
        let shifted = SpeechActivityRange.clipped(editedRanges, to: 0..<editedDur, shiftBy: offsetSec)
        return SpeechActivityRange.clipped(shifted, to: 0..<totalSec)
    }

    private static func activeMasterAudioSpans(
        for sourceID: String,
        in project: CompositeProject,
        clock: MultiSourceTimelineClock,
        totalDuration: CMTime
    ) -> [(start: Double, end: Double)] {
        let totalSec = max(0, totalDuration.seconds)
        guard totalSec > 0 else { return [] }
        guard let timeline = clock.source(for: SourceSlotID(sourceID)) else { return [] }
        let offsetSec = timeline.masterOffset.seconds
        var spans: [(start: Double, end: Double)] = []
        for segment in timeline.timeMap.segments where segment.kind == .clip {
            let start = max(0, offsetSec + segment.startTime.seconds)
            let end = min(totalSec, offsetSec + segment.endTime.seconds)
            if end > start {
                if let last = spans.last, start <= last.end + 1e-6 {
                    spans[spans.count - 1].end = max(last.end, end)
                } else {
                    spans.append((start, end))
                }
            }
        }
        return spans
    }

    private static func buildDuckingEnvelope(
        voiceSpans: [(start: Double, end: Double)],
        duckDB: Double,
        rampSeconds: Double
    ) -> CompositionGainEnvelope {
        guard !voiceSpans.isEmpty, duckDB.isFinite, duckDB < 0 else {
            return .unity
        }
        let duckGain = pow(10.0, duckDB / 20.0)
        var keyframes: [CompositionGainKeyframe] = []

        for span in voiceSpans {
            let spanLength = span.end - span.start
            guard spanLength > 0 else { continue }
            let ramp = min(rampSeconds, spanLength * 0.25)

            if span.start <= 1e-6 {
                keyframes.append(CompositionGainKeyframe(timeSeconds: 0, gain: duckGain))
            } else {
                let rampStart = max(0, span.start - ramp)
                keyframes.append(CompositionGainKeyframe(timeSeconds: rampStart, gain: 1.0))
                keyframes.append(CompositionGainKeyframe(timeSeconds: span.start, gain: duckGain))
            }

            keyframes.append(CompositionGainKeyframe(timeSeconds: span.end, gain: duckGain))
            keyframes.append(CompositionGainKeyframe(timeSeconds: span.end + ramp, gain: 1.0))
        }

        return CompositionGainEnvelope(keyframes: keyframes)
    }

    private static func deterministicSegmentUUID(forSourceID sourceID: String) -> UUID {
        DeterministicFNV1a.uuid(for: sourceID)
    }
}

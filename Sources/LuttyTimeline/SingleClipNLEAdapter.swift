import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation

/// Input descriptor for a focus-rack keyframe projected onto the NLE timeline keyframes lane.
public struct NLEFocusKeyframeInput: Codable, Equatable, Hashable, Sendable {
    public let sourceTime: Double
    public let editedTime: Double
    public let focusDepth: Double

    public init(sourceTime: Double, editedTime: Double, focusDepth: Double) {
        self.sourceTime = sourceTime.isFinite ? max(0, sourceTime) : 0
        self.editedTime = editedTime.isFinite ? max(0, editedTime) : 0
        self.focusDepth = focusDepth.isFinite ? min(1, max(0, focusDepth)) : 0.25
    }
}

/// Complete, pure input state for projecting a single video clip or still into an `NLETimelineSnapshot`.
public struct SingleClipNLEInput: Sendable {
    public var sourceURL: URL?
    public var isVideo: Bool
    public var grade: Grade
    public var sourceDuration: Double
    public var frameRate: Double
    public var playheadTime: Double
    public var segments: [TimelineSegment]?
    public var selectedSegmentID: UUID?
    public var selectedTransitionSectionID: UUID?
    public var selectedVideoFXID: UUID?
    /// The selected motion or effect keyframe's item identifier.
    public var selectedKeyframeID: String?
    public var moments: [Moment]
    public var selectedMomentID: UUID?
    public var selectedTextOverlayID: UUID?
    public var audioWaveform: StereoWaveform?
    public var audioChannelCount: Int
    public var audioStatusMessage: String?
    public var suggestedCutTimes: [Double]
    public var depthFocusKeyframes: [NLEFocusKeyframeInput]
    public var showShotIndices: Bool
    public var heightClass: NLELane.HeightClass
    public var version: Int

    public init(
        sourceURL: URL? = nil,
        isVideo: Bool,
        grade: Grade,
        sourceDuration: Double,
        frameRate: Double = 30,
        playheadTime: Double = 0,
        segments: [TimelineSegment]? = nil,
        selectedSegmentID: UUID? = nil,
        selectedTransitionSectionID: UUID? = nil,
        selectedVideoFXID: UUID? = nil,
        selectedKeyframeID: String? = nil,
        moments: [Moment] = [],
        selectedMomentID: UUID? = nil,
        selectedTextOverlayID: UUID? = nil,
        audioWaveform: StereoWaveform? = nil,
        audioChannelCount: Int = 0,
        audioStatusMessage: String? = nil,
        suggestedCutTimes: [Double] = [],
        depthFocusKeyframes: [NLEFocusKeyframeInput] = [],
        showShotIndices: Bool = false,
        heightClass: NLELane.HeightClass = .compact,
        version: Int = 1
    ) {
        self.sourceURL = sourceURL
        self.isVideo = isVideo
        self.grade = grade
        self.sourceDuration = sourceDuration
        self.frameRate = frameRate
        self.playheadTime = playheadTime
        self.segments = segments
        self.selectedSegmentID = selectedSegmentID
        self.selectedTransitionSectionID = selectedTransitionSectionID
        self.selectedVideoFXID = selectedVideoFXID
        self.selectedKeyframeID = selectedKeyframeID
        self.moments = moments
        self.selectedMomentID = selectedMomentID
        self.selectedTextOverlayID = selectedTextOverlayID
        self.audioWaveform = audioWaveform
        self.audioChannelCount = audioChannelCount
        self.audioStatusMessage = audioStatusMessage
        self.suggestedCutTimes = suggestedCutTimes
        self.depthFocusKeyframes = depthFocusKeyframes
        self.showShotIndices = showShotIndices
        self.heightClass = heightClass
        self.version = version
    }
}

/// Alias matching Plan 62's adapter naming.
public typealias GradeTimelineAdapter = SingleClipNLEAdapter

/// Pure projection from single-clip `Grade`, segments, moments, text overlays, and audio into `NLETimelineSnapshot`.
public enum SingleClipNLEAdapter {
    public static let defaultStillDuration: Double = 5.0

    public static func project(_ input: SingleClipNLEInput) -> NLETimelineSnapshot {
        let grade = input.grade
        let safeFPS = input.frameRate.isFinite && input.frameRate > 0 ? input.frameRate : 30.0
        let clipTitle = input.sourceURL?.lastPathComponent ?? (input.isVideo ? "Clip" : "Still")

        let capabilities: NLETimelineCapabilities = input.isVideo ? .singleClipVideo : .singleClipStill
        let resolvedSegments: [TimelineSegment]
        let totalDuration: Double
        let videoItems: [NLEVideoItem]
        let transitions: [NLETransitionItem]

        if input.isVideo {
            if let provided = input.segments, !provided.isEmpty {
                resolvedSegments = provided
            } else if input.sourceDuration.isFinite && input.sourceDuration > 0 {
                resolvedSegments = grade.timeline.segments(sourceDuration: input.sourceDuration)
            } else {
                resolvedSegments = []
            }
            let derivedDuration = resolvedSegments.last?.end ?? (input.sourceDuration.isFinite ? max(0, input.sourceDuration) : 0)
            totalDuration = max(0, derivedDuration)

            var items: [NLEVideoItem] = []
            items.reserveCapacity(resolvedSegments.count)
            let shotNumbers = SingleClipShotNaming.shotNumbers(in: resolvedSegments)
            let showNumbers = input.showShotIndices || resolvedSegments.count > 1

            for segment in resolvedSegments {
                let itemKind: NLEVideoItem.Kind
                let title: String
                let shotIndex: Int?
                let speedSummary: NLESpeedSummary?
                let thumbnailRequest: NLEThumbnailRequest?
                let hasPerShotOverride: Bool
                let badges: [NLEEffectBadge]

                let editedRange = NLETimeRange(start: segment.start, end: segment.end)
                let sourceRange = NLETimeRange(start: segment.sourceStart, end: segment.sourceEnd)
                let urlKey = input.sourceURL?.path ?? "memory"
                let replacementTag = grade.pictureReplacements.cacheKeyFragment.isEmpty
                    ? ""
                    : "|rep:\(grade.pictureReplacements.cacheKeyFragment)"

                switch segment.kind {
                case .gap:
                    itemKind = .gap
                    title = SingleClipShotNaming.barLabel(for: segment, in: resolvedSegments)
                    shotIndex = nil
                    speedSummary = nil
                    thumbnailRequest = nil
                    hasPerShotOverride = false
                    badges = []
                case .freeze:
                    itemKind = .freeze
                    title = SingleClipShotNaming.barLabel(for: segment, in: resolvedSegments)
                    shotIndex = nil
                    speedSummary = NLESpeedSummary(
                        kind: .freeze,
                        rate: 0,
                        label: "Freeze · \(SingleClipShotNaming.formatHold(segment.end - segment.start))",
                        isConformed: false,
                        rampPoints: [],
                        audioMode: segment.audioMode.rawValue
                    )
                    thumbnailRequest = NLEThumbnailRequest(
                        sourceURL: input.sourceURL,
                        sourceTimeRange: sourceRange,
                        isStill: false,
                        isFreeze: true,
                        freezeSourceTime: segment.sourceStart,
                        cacheKey: "\(urlKey)|freeze|\(Int((segment.sourceStart * 1000).rounded()))\(replacementTag)",
                        pictureReplacements: grade.pictureReplacements
                    )
                    hasPerShotOverride = grade.shotGrades[segment.sectionID] != nil
                    badges = Self.videoEffectBadges(
                        grade: grade,
                        segment: segment,
                        speedSummary: speedSummary
                    )
                case .clip:
                    itemKind = .clip
                    if showNumbers, let resolvedIndex = shotNumbers[segment.sectionID] {
                        shotIndex = resolvedIndex
                        title = "Shot \(resolvedIndex)"
                    } else {
                        shotIndex = nil
                        title = clipTitle
                    }
                    speedSummary = Self.speedSummary(for: segment)
                    thumbnailRequest = NLEThumbnailRequest(
                        sourceURL: input.sourceURL,
                        sourceTimeRange: sourceRange,
                        isStill: false,
                        isFreeze: false,
                        freezeSourceTime: nil,
                        cacheKey: "\(urlKey)|clip|\(Int((segment.sourceStart * 1000).rounded()))-\(Int((segment.sourceEnd * 1000).rounded()))\(replacementTag)",
                        pictureReplacements: grade.pictureReplacements
                    )
                    hasPerShotOverride = grade.shotGrades[segment.sectionID] != nil
                    badges = Self.videoEffectBadges(
                        grade: grade,
                        segment: segment,
                        speedSummary: speedSummary
                    )
                }

                items.append(
                    NLEVideoItem(
                        id: segment.id.uuidString,
                        segmentUUID: segment.id,
                        sectionUUID: segment.sectionID,
                        title: title,
                        sourceURL: input.sourceURL,
                        timeRange: editedRange,
                        sourceTimeRange: sourceRange,
                        kind: itemKind,
                        thumbnailRequest: thumbnailRequest,
                        effects: badges,
                        speedSummary: speedSummary,
                        isSelected: input.selectedSegmentID == segment.id,
                        isLocked: false,
                        hasWarning: false,
                        hasPerShotOverride: hasPerShotOverride,
                        shotIndex: shotIndex
                    )
                )
            }

            videoItems = items
            let resolvedTransitions = grade.timeline.resolvedTransitions(
                segments: resolvedSegments,
                sourceDuration: CMTime(seconds: max(0, input.sourceDuration), preferredTimescale: TimelineEdits.timeScale)
            )
            transitions = Self.cutTransitions(
                between: items,
                resolvedTransitions: resolvedTransitions,
                selectedTransitionSectionID: input.selectedTransitionSectionID
            )
        } else {
            resolvedSegments = []
            totalDuration = (input.sourceDuration.isFinite && input.sourceDuration > 0)
                ? input.sourceDuration
                : Self.defaultStillDuration
            let stillRange = NLETimeRange(start: 0, end: totalDuration)
            let urlKey = input.sourceURL?.path ?? "still"
            let badges = Self.videoEffectBadges(grade: grade, segment: nil, speedSummary: nil)
            videoItems = [
                NLEVideoItem(
                    id: "still:\(clipTitle)",
                    segmentUUID: nil,
                    sectionUUID: nil,
                    title: clipTitle,
                    sourceURL: input.sourceURL,
                    timeRange: stillRange,
                    sourceTimeRange: stillRange,
                    kind: .still,
                    thumbnailRequest: NLEThumbnailRequest(
                        sourceURL: input.sourceURL,
                        sourceTimeRange: stillRange,
                        isStill: true,
                        isFreeze: false,
                        freezeSourceTime: nil,
                        cacheKey: "\(urlKey)|still"
                    ),
                    effects: badges,
                    speedSummary: nil,
                    isSelected: true,
                    isLocked: false,
                    hasWarning: false,
                    hasPerShotOverride: false,
                    shotIndex: nil
                ),
            ]
            transitions = []
        }

        var lanes: [NLELane] = []

        // 1. Moments lane (video only, omitted when no visible non-dismissed moments exist).
        if input.isVideo {
            let momentItems = Self.projectMoments(
                input.moments,
                segments: resolvedSegments,
                selectedMomentID: input.selectedMomentID,
                totalDuration: totalDuration
            )
            if !momentItems.isEmpty {
                lanes.append(
                    NLELane(
                        id: "lane.moments",
                        kind: .moments,
                        title: "Moments",
                        heightClass: input.heightClass,
                        items: momentItems.map { .overlay($0) },
                        joins: [],
                        isVisible: true
                    )
                )
            }
        }

        // 2. Overlays lane (omitted unless text overlays exist).
        if !grade.textOverlays.isEmpty {
            let overlayItems = Self.projectTextOverlays(
                grade.textOverlays,
                totalDuration: totalDuration,
                selectedTextOverlayID: input.selectedTextOverlayID
            )
            if !overlayItems.isEmpty {
                lanes.append(
                    NLELane(
                        id: "lane.overlays",
                        kind: .overlays,
                        title: "Text",
                        heightClass: input.heightClass,
                        items: overlayItems.map { .overlay($0) },
                        joins: [],
                        isVisible: true
                    )
                )
            }
        }

        // 3. FX & Keyframes lane (emitted when creative Video FX spans, clip motion keyframes,
        //    or depth focus keyframes exist).
        var fxAndKeyframeItems: [NLEOverlayItem] = []
        if input.isVideo && !grade.videoFX.isEmpty {
            fxAndKeyframeItems.append(contentsOf: Self.projectVideoFXSpans(
                grade.videoFX,
                totalDuration: totalDuration,
                selectedVideoFXID: input.selectedVideoFXID
            ))
        }
        if input.isVideo && grade.clipMotion.hasKeyframes {
            fxAndKeyframeItems.append(contentsOf: Self.projectMotionKeyframes(
                grade.clipMotion,
                totalDuration: totalDuration,
                selectedID: input.selectedKeyframeID
            ))
        }
        if !input.depthFocusKeyframes.isEmpty {
            fxAndKeyframeItems.append(contentsOf: Self.projectFocusKeyframes(
                input.depthFocusKeyframes,
                totalDuration: totalDuration
            ))
        }
        if !fxAndKeyframeItems.isEmpty {
            let laneTitle = !grade.videoFX.isEmpty ? "Effects" : (grade.clipMotion.hasKeyframes ? "Motion" : "Focus")
            lanes.append(
                NLELane(
                    id: "lane.keyframes",
                    kind: .keyframes,
                    title: laneTitle,
                    heightClass: input.heightClass,
                    items: fxAndKeyframeItems.map { .overlay($0) },
                    joins: [],
                    isVisible: true
                )
            )
        }

        // 4. Video / Still lane (always present).
        lanes.append(
            NLELane(
                id: "lane.video",
                kind: .video,
                title: input.isVideo ? "Video" : "Still",
                heightClass: input.heightClass,
                items: videoItems.map { .video($0) },
                joins: transitions,
                isVisible: true
            )
        )

        // 5. Audio lane (video only).
        var audioBadges: [NLEEffectBadge] = []
        if input.isVideo {
            audioBadges = Self.audioEffectBadges(audio: grade.audio)
            let channelCount = input.audioWaveform?.channelCount ?? max(0, input.audioChannelCount)
            let shotVolumes = Self.shotVolumeSpans(
                timeline: grade.timeline,
                audio: grade.audio,
                segments: resolvedSegments,
                selectedSegmentID: input.selectedSegmentID,
                hasAudio: channelCount > 0
            )
            let audioItem = NLEAudioItem(
                id: "audio:clip",
                title: "Clip Audio",
                timeRange: NLETimeRange(start: 0, end: totalDuration),
                waveformSamples: input.audioWaveform?.left ?? [],
                secondaryWaveformSamples: input.audioWaveform?.right ?? [],
                channelCount: channelCount,
                // Single-clip lanes draw per-shot volume spans only; Gain stays in the inspector.
                gainEnvelope: [],
                shotVolumes: shotVolumes,
                fadeIn: 0,
                fadeOut: 0,
                ducked: false,
                isMuted: grade.audio.muted || (grade.audio.leftMuted && grade.audio.rightMuted),
                isLeftMuted: grade.audio.leftMuted,
                isRightMuted: grade.audio.rightMuted,
                isRemoved: grade.audio.removed,
                statusMessage: input.audioStatusMessage,
                effects: audioBadges
            )
            lanes.append(
                NLELane(
                    id: "lane.audio",
                    kind: .audio,
                    title: "Audio",
                    heightClass: input.heightClass,
                    items: [.audio(audioItem)],
                    joins: [],
                    isVisible: true
                )
            )
        }

        let summary = Self.deduplicatedEffectSummary(videoItems: videoItems, audioBadges: audioBadges)

        return NLETimelineSnapshot(
            schemaVersion: NLETimelineSnapshot.currentSchemaVersion,
            version: input.version,
            totalDuration: totalDuration,
            playheadTime: input.playheadTime,
            frameRate: safeFPS,
            beatGrid: nil,
            lanes: lanes,
            capabilities: capabilities,
            suggestedCutTimes: input.suggestedCutTimes,
            activeEffectSummary: summary
        )
    }

    // MARK: - Transitions

    private static func cutTransitions(
        between items: [NLEVideoItem],
        resolvedTransitions: [ResolvedTransitionSpan] = [],
        selectedTransitionSectionID: UUID? = nil
    ) -> [NLETransitionItem] {
        guard items.count >= 2 else { return [] }
        let byIncoming = Dictionary(uniqueKeysWithValues: resolvedTransitions.map { ($0.incomingSectionID, $0) })
        var joins: [NLETransitionItem] = []
        joins.reserveCapacity(items.count - 1)
        for index in 0..<(items.count - 1) {
            let left = items[index]
            let right = items[index + 1]
            let incomingID = right.sectionUUID
            let canEdit = left.kind != .gap && right.kind != .gap && incomingID != nil
            if let incomingID, let resolved = byIncoming[incomingID] {
                let mapped = Self.mapTransitionKind(resolved.transition.kind, duration: resolved.effectiveDuration)
                let title: String
                if resolved.effectiveDuration > 0 {
                    title = resolved.transition.kind.displayName
                } else if abs(resolved.effectiveAudioSplitOffset) > 0.001 {
                    title = resolved.effectiveAudioSplitOffset < 0 ? "J-Cut" : "L-Cut"
                } else {
                    title = "Cut"
                }
                joins.append(
                    NLETransitionItem(
                        id: "join:\(left.id):\(right.id)",
                        afterItemID: left.id,
                        beforeItemID: right.id,
                        joinTime: left.timeRange.end,
                        duration: resolved.effectiveDuration,
                        kind: mapped.kind,
                        kindTitle: title,
                        icon: mapped.icon,
                        isEditable: canEdit,
                        isSelected: selectedTransitionSectionID == incomingID,
                        incomingSectionID: incomingID,
                        audioCrossfadeDuration: resolved.effectiveAudioCrossfade,
                        audioSplitOffset: resolved.effectiveAudioSplitOffset,
                        wasClampedByHandles: resolved.wasClampedByHandles,
                        maximumDuration: resolved.maximumDuration
                    )
                )
            } else {
                joins.append(
                    NLETransitionItem(
                        id: "join:\(left.id):\(right.id)",
                        afterItemID: left.id,
                        beforeItemID: right.id,
                        joinTime: left.timeRange.end,
                        duration: 0,
                        kind: .cut,
                        kindTitle: "Cut",
                        icon: "scissors",
                        isEditable: canEdit,
                        isSelected: incomingID != nil && selectedTransitionSectionID == incomingID,
                        incomingSectionID: incomingID
                    )
                )
            }
        }
        return joins
    }

    private static func mapTransitionKind(_ kind: TimelineTransitionKind, duration: Double) -> (kind: NLETransitionItem.Kind, icon: String) {
        guard duration > 0 else { return (.cut, "waveform.path.ecg") }
        switch kind {
        case .dissolve: return (.dissolve, "rectangle.on.rectangle")
        case .dipBlack: return (.dipToBlack, "circle.lefthalf.filled")
        case .dipWhite: return (.dipToWhite, "sun.max")
        case .slide: return (.slide, "arrow.right.square")
        case .wipe: return (.wipe, "rectangle.lefthalf.inset.filled")
        case .whipBlur: return (.whipBlur, "wind")
        case .zoomCut: return (.zoomCut, "plus.magnifyingglass")
        case .flash: return (.flash, "bolt.fill")
        case .filmBurn: return (.filmBurn, "flame.fill")
        }
    }

    // MARK: - Speed Summary

    private static func speedSummary(for segment: TimelineSegment) -> NLESpeedSummary? {
        if segment.isGap { return nil }
        if segment.isFreeze {
            return NLESpeedSummary(
                kind: .freeze,
                rate: 0,
                label: "Freeze",
                isConformed: false,
                rampPoints: [],
                audioMode: segment.audioMode.rawValue
            )
        }
        if let ramp = segment.ramp {
            let avg = ramp.averageRate
            let samples = ramp.points.map {
                NLESpeedRampSample(sourceFraction: $0.sourceFraction, rate: $0.rate)
            }
            return NLESpeedSummary(
                kind: .ramp,
                rate: avg,
                label: "Ramp \(formatRate(avg))",
                isConformed: false,
                rampPoints: samples,
                audioMode: segment.audioMode.rawValue
            )
        }
        if segment.isConformed, let rate = segment.rationalRate {
            return NLESpeedSummary(
                kind: .conformed,
                rate: rate.value,
                label: "\(formatRate(rate.value)) 1:1",
                isConformed: true,
                rampPoints: [],
                audioMode: segment.audioMode.rawValue
            )
        }
        if let rate = segment.rationalRate, !rate.isUnit {
            return NLESpeedSummary(
                kind: .constant,
                rate: rate.value,
                label: formatRate(rate.value),
                isConformed: false,
                rampPoints: [],
                audioMode: segment.audioMode.rawValue
            )
        }
        return nil
    }

    private static func formatRate(_ rate: Double) -> String {
        let posix = Locale(identifier: "en_US_POSIX")
        if abs(rate - rate.rounded()) < 0.005 {
            return String(format: "%.0f×", locale: posix, rate.rounded())
        }
        if abs(rate * 10 - (rate * 10).rounded()) < 0.05 {
            return String(format: "%.1f×", locale: posix, rate)
        }
        return String(format: "%.2f×", locale: posix, rate)
    }

    // MARK: - Effect Badges

    private static func videoEffectBadges(
        grade: Grade,
        segment: TimelineSegment?,
        speedSummary: NLESpeedSummary?
    ) -> [NLEEffectBadge] {
        var badges: [NLEEffectBadge] = []

        // .style — technical LUT (file-wide)
        if let technical = grade.technicalLook {
            badges.append(
                NLEEffectBadge(
                    id: "style.technical",
                    category: .style,
                    label: technical.title,
                    shortCode: "IN",
                    detail: "Technical LUT: \(technical.title)",
                    targetInspectorSection: "styles.source",
                    targetPaletteDestination: "sourceAuto",
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    scope: .file
                )
            )
        }

        // .style — legacy creative look (only when strength > 0 and non-natural, file-wide)
        if let look = grade.look, grade.strength.isFinite, grade.strength > 0, look.stockLook != .natural {
            let pct = Int((min(1, max(0, grade.strength)) * 100).rounded())
            badges.append(
                NLEEffectBadge(
                    id: "style.look",
                    category: .style,
                    label: look.title,
                    shortCode: "LUT",
                    detail: "\(look.title) (\(pct)%)",
                    targetInspectorSection: "styles.layers",
                    targetPaletteDestination: "styleLayers",
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    scope: .file
                )
            )
        }

        // .style — style layers ordered top-first to match Style Layers (`UX-084`, `UX-058`).
        // Mask state is folded into the layer's own badge (Plan 15 C3) instead of separate
        // anonymous mask pills: one badge per layer, dimmed while a brush layer is unpainted.
        for layer in grade.styleLayers.reversed() where layer.hasActiveContent {
            if layer.enabled {
                if layer.isAdjustmentLayer {
                    guard layer.hasEffectiveAdjustments else { continue }
                } else {
                    guard layer.strength.isFinite, layer.strength > 0 else { continue }
                }
            }
            let bypassed = !layer.enabled
            let trimmed = layer.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = trimmed.isEmpty ? (layer.isAdjustmentLayer ? "Adjustment Layer" : "Style Layer") : trimmed
            let pct = Int((PictureAdjustments.clamp(layer.strength, to: 0...1) * 100).rounded())
            let maskPhrase = Self.maskBadgePhrase(for: layer)
            let unpaintedBrush = layer.mask == .brush && layer.strokes.isEmpty
            let detail: String
            if bypassed {
                detail = maskPhrase.map { "\(label) (Bypassed) · \($0)" } ?? "\(label) (Bypassed)"
            } else if let maskPhrase {
                detail = "\(label) (\(pct)%) · \(maskPhrase)"
            } else {
                detail = "\(label) (\(pct)%)"
            }
            badges.append(
                NLEEffectBadge(
                    id: "style.layer.\(layer.id.uuidString)",
                    category: .style,
                    label: label,
                    shortCode: layer.isAdjustmentLayer ? "ADJ" : "STY",
                    detail: detail,
                    targetInspectorSection: "styles.layers",
                    targetPaletteDestination: "styleLayers",
                    isActive: !bypassed && !unpaintedBrush,
                    isBypassed: bypassed,
                    canToggleBypass: true,
                    sourceEntityID: layer.id,
                    scope: .file
                )
            )
        }

        // .style — Auto Adjust (file-wide)
        let explicitAutoOn = grade.autoMode == .auto || grade.autoMode == .color || grade.autoMode == .tone
        let activeAdjustment = grade.autoMode != .off && grade.autoAdjustment != nil && grade.autoAdjustment?.mode != .off
        if explicitAutoOn || activeAdjustment {
            let label = grade.autoMode == .folderDefault ? "Auto Adjust" : grade.autoMode.title
            badges.append(
                NLEEffectBadge(
                    id: "style.auto",
                    category: .style,
                    label: label,
                    shortCode: "AUTO",
                    detail: "Auto Adjust (\(label))",
                    targetInspectorSection: "styles.source",
                    targetPaletteDestination: "sourceAuto",
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    scope: .file
                )
            )
        }

        // .style — Shot Match (per-shot override is `.shot`, clip-level match is `.file`)
        let perShotMatch = segment.flatMap { grade.shotGrades.shotMatch(for: $0.sectionID) }
        if let perShotMatch, let sectionID = segment?.sectionID {
            let bypassed = !perShotMatch.options.enabled
            if bypassed || !perShotMatch.isIdentity {
                badges.append(
                    NLEEffectBadge(
                        id: "style.shotMatch.\(sectionID.uuidString)",
                        category: .style,
                        label: "Shot Match",
                        shortCode: "MTC",
                        detail: perShotMatch.reference.sourceSummary ?? "Per-shot colour match",
                        targetInspectorSection: "styles.controls",
                        targetPaletteDestination: "shotMatch",
                        isActive: !bypassed,
                        isBypassed: bypassed,
                        canToggleBypass: true,
                        sourceEntityID: sectionID,
                        scope: .shot
                    )
                )
            }
        } else if let clipMatch = grade.shotMatch {
            let bypassed = !clipMatch.options.enabled
            if bypassed || !clipMatch.isIdentity {
                badges.append(
                    NLEEffectBadge(
                        id: "style.shotMatch",
                        category: .style,
                        label: "Shot Match",
                        shortCode: "MTC",
                        detail: clipMatch.reference.sourceSummary ?? "Clip colour match",
                        targetInspectorSection: "styles.controls",
                        targetPaletteDestination: "shotMatch",
                        isActive: !bypassed,
                        isBypassed: bypassed,
                        canToggleBypass: true,
                        scope: .file
                    )
                )
            }
        }

        // .colour — clip Picture adjustments (excluding depth, motionBlur & temporalNoiseReduction, file-wide)
        var pictureWithoutDepth = grade.picture.withoutDepth
        let motionBlurActive = PictureAdjustments.clamp(grade.picture.motionBlur, to: 0...1) > 0
        let temporalDenoiseActive = grade.picture.temporalNoiseReduction
            && PictureAdjustments.clamp(grade.picture.noiseReduction, to: 0...1) > 0
        pictureWithoutDepth.motionBlur = 0
        pictureWithoutDepth.temporalNoiseReduction = false
        if pictureWithoutDepth != PictureAdjustments() {
            var withoutRGB = pictureWithoutDepth
            withoutRGB.rgb = TonalRGBAdjustments()
            let hasScalarControls = withoutRGB != PictureAdjustments()
            let hasTonalRGB = !pictureWithoutDepth.rgb.isIdentity

            if hasScalarControls {
                let (dest, detail) = Self.primaryPictureDestination(for: withoutRGB)
                badges.append(
                    NLEEffectBadge(
                        id: "colour.picture",
                        category: .colour,
                        label: "Colour",
                        shortCode: "CLR",
                        detail: detail,
                        targetInspectorSection: "styles.controls",
                        targetPaletteDestination: dest,
                        isActive: true,
                        isBypassed: false,
                        canToggleBypass: false,
                        scope: .file
                    )
                )
            }
            if hasTonalRGB {
                badges.append(
                    NLEEffectBadge(
                        id: "colour.tonalRGB",
                        category: .colour,
                        label: "Tonal RGB",
                        shortCode: "RGB",
                        detail: "Tonal RGB balance",
                        targetInspectorSection: "styles.controls",
                        targetPaletteDestination: "tonalRGB",
                        isActive: true,
                        isBypassed: false,
                        canToggleBypass: false,
                        scope: .file
                    )
                )
            }
        }

        // .colour — per-shot Picture delta override (`.shot`)
        if let segment,
           let delta = grade.shotGrades.pictureDelta(for: segment.sectionID),
           !delta.isEmpty {
            let count = delta.offsets.count
            badges.append(
                NLEEffectBadge(
                    id: "colour.shotGrade.\(segment.sectionID.uuidString)",
                    category: .colour,
                    label: "Shot Grade",
                    shortCode: "SHT",
                    detail: "\(count) per-shot adjustment\(count == 1 ? "" : "s")",
                    targetInspectorSection: "styles.controls",
                    targetPaletteDestination: "exposure",
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    sourceEntityID: segment.sectionID,
                    scope: .shot
                )
            )
        }

        // .retouch (Plan 13 circular spots + Plan 14 continuous strokes/patches)
        let activeSpots = grade.retouch.count { $0.opacity > 0 }
        var untimedRetouch = activeSpots
        var timedRetouch = 0
        for op in grade.retouchOperations where op.visible && op.opacity > 0 {
            if !op.isTimed {
                untimedRetouch += 1
            } else if let segment {
                let opStart = op.start ?? 0
                let opEnd = op.end ?? .infinity
                if opStart.isFinite && opEnd > opStart && opEnd > segment.start && opStart < segment.end {
                    timedRetouch += 1
                }
            }
        }
        let retouchCount = untimedRetouch + timedRetouch
        if retouchCount > 0 {
            let retouchScope: NLEEffectBadge.Scope = (timedRetouch > 0 && untimedRetouch == 0) ? .shot : .file
            badges.append(
                NLEEffectBadge(
                    id: "retouch.spots",
                    category: .retouch,
                    label: retouchCount == 1 ? "Retouch" : "Retouch \(retouchCount)",
                    shortCode: "RTC",
                    detail: "\(retouchCount) retouch edit\(retouchCount == 1 ? "" : "s")",
                    targetInspectorSection: "picture.retouch",
                    targetPaletteDestination: nil,
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    scope: retouchScope
                )
            )
        }

        // .depth (file-wide)
        if let depth = grade.picture.depth {
            if !depth.blur.isIdentity {
                let pct = Int((PictureAdjustments.clamp(depth.blur.amount, to: 0...1) * 100).rounded())
                badges.append(
                    NLEEffectBadge(
                        id: "depth.blur",
                        category: .depth,
                        label: "Background Blur",
                        shortCode: "BLR",
                        detail: "Blur (\(pct)%)",
                        targetInspectorSection: "picture.depth",
                        targetPaletteDestination: nil,
                        isActive: true,
                        isBypassed: false,
                        canToggleBypass: false,
                        scope: .file
                    )
                )
            }
            if !depth.haze.isIdentity {
                let pct = Int((PictureAdjustments.clamp(depth.haze.amount, to: 0...1) * 100).rounded())
                badges.append(
                    NLEEffectBadge(
                        id: "depth.haze",
                        category: .depth,
                        label: "Haze",
                        shortCode: "HAZ",
                        detail: "Haze (\(pct)%)",
                        targetInspectorSection: "picture.depth",
                        targetPaletteDestination: nil,
                        isActive: true,
                        isBypassed: false,
                        canToggleBypass: false,
                        scope: .file
                    )
                )
            }
        }

        // .framing — crop & geometry (file-wide)
        if grade.crop != .original || grade.cropRectangle != nil {
            let label = grade.crop == .original ? "Crop" : "Crop \(grade.cropVariantKey)"
            badges.append(
                NLEEffectBadge(
                    id: "framing.crop",
                    category: .framing,
                    label: label,
                    shortCode: "CRP",
                    detail: "Crop framing (\(grade.cropVariantKey))",
                    targetInspectorSection: "picture.crop",
                    targetPaletteDestination: "cropPresets",
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    scope: .file
                )
            )
        }

        if !grade.geometry.isIdentity {
            let dest: String
            if grade.geometry.straighten != 0 {
                dest = "straighten"
            } else if grade.geometry.hasPerspective {
                dest = "perspective"
            } else if grade.geometry.distortion != 0 || grade.geometry.removeVignetting || grade.geometry.removeFringing || !grade.geometry.rawLensCorrection {
                dest = "lensCorrection"
            } else {
                dest = "straighten"
            }
            badges.append(
                NLEEffectBadge(
                    id: "framing.geometry",
                    category: .framing,
                    label: "Geometry",
                    shortCode: "GEO",
                    detail: "Geometry / lens correction",
                    targetInspectorSection: "picture.geometry",
                    targetPaletteDestination: dest,
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    scope: .file
                )
            )
        }

        // .stabilise (file-wide)
        if grade.stabilisation.enabled {
            let isTripod = grade.stabilisation.mode == .tripod
            let pct = Int((PictureAdjustments.clamp(grade.stabilisation.strength, to: 0...1) * 100).rounded())
            badges.append(
                NLEEffectBadge(
                    id: "stabilise.clip",
                    category: .stabilise,
                    label: isTripod ? "Tripod Lock" : "Stabilised",
                    shortCode: "STB",
                    detail: "\(grade.stabilisation.mode.title) (\(pct)%)",
                    targetInspectorSection: "picture.stabilisation",
                    targetPaletteDestination: "stabilisation",
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: true,
                    scope: .file
                )
            )
        }

        // .motion — Motion Blur, Temporal Denoise, Clip Motion & Video FX (file-wide)
        if motionBlurActive {
            let pct = Int((PictureAdjustments.clamp(grade.picture.motionBlur, to: 0...1) * 100).rounded())
            badges.append(
                NLEEffectBadge(
                    id: "motion.blur",
                    category: .motion,
                    label: "Motion Blur",
                    shortCode: "MBL",
                    detail: "Motion blur (\(pct)%)",
                    targetInspectorSection: "styles.controls.motion",
                    targetPaletteDestination: nil,
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    scope: .file
                )
            )
        }
        if temporalDenoiseActive {
            badges.append(
                NLEEffectBadge(
                    id: "motion.temporalDenoise",
                    category: .motion,
                    label: "Temporal Denoise",
                    shortCode: "TDN",
                    detail: "Multi-frame temporal noise reduction",
                    targetInspectorSection: "video.frameProcessing",
                    targetPaletteDestination: nil,
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    scope: .file
                )
            )
        }
        if !grade.clipMotion.isNeutral {
            let label = grade.clipMotion.preset != .none ? grade.clipMotion.preset.displayName : "Clip Motion"
            badges.append(
                NLEEffectBadge(
                    id: "motion.clipMotion",
                    category: .motion,
                    label: label,
                    shortCode: "MOT",
                    detail: label,
                    targetInspectorSection: "video.motion",
                    targetPaletteDestination: nil,
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    scope: .file
                )
            )
        }
        let activeVideoFX = grade.videoFX.filter(\.enabled)
        if !activeVideoFX.isEmpty {
            let label = activeVideoFX.count == 1 ? activeVideoFX[0].kind.displayName : "\(activeVideoFX.count) Video FX"
            badges.append(
                NLEEffectBadge(
                    id: "motion.videoFX",
                    category: .motion,
                    label: label,
                    shortCode: "VFX",
                    detail: activeVideoFX.map(\.kind.displayName).joined(separator: ", "),
                    targetInspectorSection: "video.fx",
                    targetPaletteDestination: nil,
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    scope: .file
                )
            )
        }

        // .retime (per-shot)
        if let segment, let summary = speedSummary {
            let shortCode: String = switch summary.kind {
            case .freeze: "FRZ"
            case .ramp: "RMP"
            case .conformed: "CNF"
            case .constant: "SPD"
            }
            badges.append(
                NLEEffectBadge(
                    id: "retime.\(segment.id.uuidString)",
                    category: .retime,
                    label: summary.label,
                    shortCode: shortCode,
                    detail: "Shot Speed: \(summary.label)",
                    targetInspectorSection: "timeline.retime",
                    targetPaletteDestination: nil,
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    sourceEntityID: segment.id,
                    scope: .shot
                )
            )
        }

        // .audio — per-shot Silent pitch mode (`UX-084`, `UX-075`)
        if let segment, segment.kind == .clip, segment.audioMode == .mute {
            badges.append(
                NLEEffectBadge(
                    id: "audio.shotSilent.\(segment.id.uuidString)",
                    category: .audio,
                    label: "Silent",
                    shortCode: "SIL",
                    detail: "Silences this shot's audio only",
                    targetInspectorSection: "timeline.retime",
                    targetPaletteDestination: nil,
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    sourceEntityID: segment.id,
                    scope: .shot
                )
            )
        }

        return badges
    }

    /// Mask summary folded into a layer's own timeline badge (`"Subject mask"`, `"Brush, 2 strokes"`,
    /// `"Inverse Brush, fills frame"`); `nil` for whole-frame layers. A filled 0-stroke inverse brush
    /// still covers the frame, while an unpainted 0-stroke brush paints nothing yet (Plan 15 C3).
    private static func maskBadgePhrase(for layer: StyleLayerDecision) -> String? {
        switch layer.mask {
        case .whole:
            return nil
        case .brush:
            let count = layer.strokes.count
            if count == 0 { return "Brush, not painted" }
            return count == 1 ? "Brush, 1 stroke" : "Brush, \(count) strokes"
        case .inverseBrush:
            let count = layer.strokes.count
            if count == 0 { return "Inverse Brush, fills frame" }
            return count == 1 ? "Inverse Brush, 1 stroke" : "Inverse Brush, \(count) strokes"
        case .smart:
            guard let config = layer.smartMask else { return "Smart Mask" }
            var phrase = "\(config.kind.title) mask"
            if config.refinement.invert { phrase += ", inverted" }
            if !layer.strokes.isEmpty {
                phrase += layer.strokes.count == 1
                    ? ", 1 refine stroke"
                    : ", \(layer.strokes.count) refine strokes"
            }
            return phrase
        }
    }

    private static func primaryPictureDestination(for picture: PictureAdjustments) -> (destination: String, detail: String) {
        let checks: [(Double, String, String)] = [
            (picture.exposure, "exposure", "Exposure"),
            (picture.contrast, "contrast", "Contrast"),
            (picture.brilliance, "brilliance", "Brilliance"),
            (picture.highlights, "highlights", "Highlights"),
            (picture.shadows, "shadows", "Shadows"),
            (picture.blackPoint, "blackPoint", "Black Point"),
            (picture.saturation, "saturation", "Saturation"),
            (picture.vibrance, "vibrance", "Vibrance"),
            (picture.warmth, "warmth", "Warmth"),
            (picture.tint, "tint", "Tint"),
            (picture.definition, "definition", "Definition"),
            (picture.noiseReduction, "noiseReduction", "Noise Reduction"),
            (picture.sharpness, "sharpness", "Sharpness"),
            (picture.vignette, "vignette", "Vignette"),
        ]
        let active = checks.filter { $0.0 != 0 }
        var labels = active.map(\.2)
        if !picture.colours.isEmpty {
            labels.append(picture.colours.count == 1 ? "Selective Colour" : "\(picture.colours.count) Selective Colours")
        }
        if picture.hasBrightnessCurve {
            labels.append("Brightness Curve")
        }
        let dest = active.first?.1 ?? (!picture.colours.isEmpty ? "saturation" : "exposure")
        let detail = labels.isEmpty ? "Picture adjustments" : labels.joined(separator: ", ")
        return (dest, detail)
    }

    private static func audioEffectBadges(audio: AudioEdits) -> [NLEEffectBadge] {
        if audio.removed {
            return [
                NLEEffectBadge(
                    id: "audio.removed",
                    category: .audio,
                    label: "Audio Removed",
                    shortCode: "REM",
                    detail: "Clip audio removed",
                    targetInspectorSection: "audio.track",
                    targetPaletteDestination: nil,
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: true,
                    scope: .file
                ),
            ]
        }

        var badges: [NLEEffectBadge] = []
        if audio.muted || (audio.leftMuted && audio.rightMuted) {
            badges.append(
                NLEEffectBadge(
                    id: "audio.muted",
                    category: .audio,
                    label: "Muted",
                    shortCode: "MUT",
                    detail: "Clip audio muted",
                    targetInspectorSection: "audio.track",
                    targetPaletteDestination: nil,
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: true,
                    scope: .file
                )
            )
        } else if audio.leftMuted {
            badges.append(
                NLEEffectBadge(
                    id: "audio.leftMuted",
                    category: .audio,
                    label: "Left Muted",
                    shortCode: "L-M",
                    detail: "Left audio channel muted",
                    targetInspectorSection: "audio.track",
                    targetPaletteDestination: nil,
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: true,
                    scope: .file
                )
            )
        } else if audio.rightMuted {
            badges.append(
                NLEEffectBadge(
                    id: "audio.rightMuted",
                    category: .audio,
                    label: "Right Muted",
                    shortCode: "R-M",
                    detail: "Right audio channel muted",
                    targetInspectorSection: "audio.track",
                    targetPaletteDestination: nil,
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: true,
                    scope: .file
                )
            )
        }
        if audio.voiceMode != .off {
            badges.append(
                NLEEffectBadge(
                    id: "audio.voice",
                    category: .audio,
                    label: audio.voiceMode.title,
                    shortCode: "VOX",
                    detail: audio.voiceMode.title,
                    targetInspectorSection: "audio.cleanup",
                    targetPaletteDestination: "voiceIsolation",
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    scope: .file
                )
            )
        }
        if audio.noiseReduction > 0 {
            let pct = Int((PictureAdjustments.clamp(audio.noiseReduction, to: 0...1) * 100).rounded())
            badges.append(
                NLEEffectBadge(
                    id: "audio.denoise",
                    category: .audio,
                    label: "Denoise",
                    shortCode: "DNR",
                    detail: "Audio denoise (\(pct)%)",
                    targetInspectorSection: "audio.cleanup",
                    targetPaletteDestination: "audioDenoise",
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    scope: .file
                )
            )
        }
        if audio.normalizeLoudness {
            let target = audio.resolvedLoudnessTarget
            badges.append(
                NLEEffectBadge(
                    id: "audio.loudness",
                    category: .audio,
                    label: "Loudness",
                    shortCode: "LUF",
                    detail: "Normalise loudness (\(target.title))",
                    targetInspectorSection: "audio.level",
                    targetPaletteDestination: "normalizeLoudness",
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: true,
                    scope: .file
                )
            )
        }
        if audio.gainDB != 0 {
            let posix = Locale(identifier: "en_US_POSIX")
            let sign = audio.gainDB > 0 ? "+" : ""
            let formatted = String(format: "%@%.1f dB", locale: posix, sign, audio.gainDB)
            badges.append(
                NLEEffectBadge(
                    id: "audio.gain",
                    category: .audio,
                    label: formatted,
                    shortCode: "GAN",
                    detail: "Audio gain \(formatted)",
                    targetInspectorSection: "audio.level",
                    targetPaletteDestination: "audioGain",
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    scope: .file
                )
            )
        }
        let hasEQ = audio.highPassHz != nil || AudioEdits.EQBand.allCases.contains { band in
            AudioEdits.EQChannel.allCases.contains { channel in
                audio.eqGain(for: band, channel: channel) != 0
            }
        }
        if hasEQ {
            badges.append(
                NLEEffectBadge(
                    id: "audio.eq",
                    category: .audio,
                    label: "EQ",
                    shortCode: "EQ",
                    detail: audio.highPassHz != nil ? "Equaliser & high-pass" : "Equaliser",
                    targetInspectorSection: "audio.equalizer",
                    targetPaletteDestination: "audioEqualizer",
                    isActive: true,
                    isBypassed: false,
                    canToggleBypass: false,
                    scope: .file
                )
            )
        }
        return badges
    }

    // MARK: - Moments, Text Overlays, Keyframes & Audio Envelope

    private static func projectMoments(
        _ moments: [Moment],
        segments: [TimelineSegment],
        selectedMomentID: UUID?,
        totalDuration: Double
    ) -> [NLEOverlayItem] {
        guard totalDuration > 0, !segments.isEmpty else { return [] }
        let bounds = NLETimeRange(start: 0, end: totalDuration)
        var items: [NLEOverlayItem] = []

        for moment in moments where moment.state != .dismissed {
            let projection = moment.projection(segments: segments)
            guard !projection.fragments.isEmpty || projection.time != nil else { continue }

            let range: NLETimeRange
            if let first = projection.fragments.first, let last = projection.fragments.last {
                range = NLETimeRange(start: first.lowerBound.seconds, end: last.upperBound.seconds).clamped(to: bounds)
            } else if let point = projection.time {
                let t = min(totalDuration, max(0, point.seconds))
                range = NLETimeRange(start: t, end: t)
            } else {
                continue
            }

            let visible = projection.fragments.reduce(0.0) { $0 + max(0.0, $1.upperBound.seconds - $1.lowerBound.seconds) }
            let sourceDur = max(0.0, (moment.sourceEnd - moment.sourceStart).seconds)
            let isClipped = projection.time == nil || visible + 0.0005 < sourceDur
            let title: String
            if let label = moment.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                title = label
            } else if let reason = moment.reasons.first {
                title = reason.rawValue.capitalized
            } else {
                title = "Moment"
            }
            let detail = moment.reasons.isEmpty ? nil : moment.reasons.map(\.rawValue).joined(separator: ", ")

            items.append(
                NLEOverlayItem(
                    id: "moment:\(moment.id.uuidString)",
                    entityUUID: moment.id,
                    title: title,
                    detail: detail,
                    timeRange: range,
                    anchorTime: projection.time?.seconds,
                    category: .moment,
                    isSelected: selectedMomentID == moment.id,
                    isSuggested: moment.state == .suggested,
                    isClipped: isClipped,
                    isEnabled: true
                )
            )
        }
        return items
    }

    private static func projectTextOverlays(
        _ overlays: [TextOverlay],
        totalDuration: Double,
        selectedTextOverlayID: UUID?
    ) -> [NLEOverlayItem] {
        let bounds = NLETimeRange(start: 0, end: totalDuration)
        return overlays.map { overlay in
            let range: NLETimeRange
            if overlay.start == nil && overlay.end == nil {
                range = bounds
            } else {
                let start = overlay.start ?? 0
                let end = overlay.end ?? totalDuration
                range = NLETimeRange(start: start, end: end).clamped(to: bounds)
            }
            let trimmed = overlay.content.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = trimmed.isEmpty ? overlay.kind.title : trimmed
            return NLEOverlayItem(
                id: "overlay:\(overlay.id.uuidString)",
                entityUUID: overlay.id,
                title: title,
                detail: overlay.kind.title,
                timeRange: range,
                anchorTime: nil,
                category: overlay.kind == .title ? .chapterCard : .textOverlay,
                isSelected: selectedTextOverlayID == overlay.id,
                isSuggested: false,
                isClipped: false,
                isEnabled: overlay.enabled
            )
        }
    }

    private static func projectVideoFXSpans(
        _ spans: [VideoFXSpan],
        totalDuration: Double,
        selectedVideoFXID: UUID?
    ) -> [NLEOverlayItem] {
        let bounds = NLETimeRange(start: 0, end: totalDuration)
        return spans.map { span in
            let range: NLETimeRange
            if span.startTime == nil && span.endTime == nil {
                range = bounds
            } else {
                let start = span.startTime ?? 0
                let end = span.endTime ?? totalDuration
                range = NLETimeRange(start: start, end: end).clamped(to: bounds)
            }
            let pct = Int((min(1, max(0, span.intensity)) * 100).rounded())
            return NLEOverlayItem(
                id: "vfx:\(span.id.uuidString)",
                entityUUID: span.id,
                title: span.kind.displayName,
                detail: "\(pct)%",
                timeRange: range,
                anchorTime: nil,
                category: .fxSpan,
                isSelected: selectedVideoFXID == span.id,
                isSuggested: false,
                isClipped: false,
                isEnabled: span.enabled
            )
        }
    }

    private static func projectMotionKeyframes(
        _ motion: ClipMotion,
        totalDuration: Double,
        selectedID: String?
    ) -> [NLEOverlayItem] {
        let posix = Locale(identifier: "en_US_POSIX")
        return motion.allKeyframeTimes.enumerated().map { index, time in
            let t = min(totalDuration, max(0, time))
            let sample = motion.sample(at: t)
            let detail = String(format: "%.2f×", locale: posix, sample.scale)
            let id = "mkf:\(index):\(Int((t * 1000).rounded()))"
            return NLEOverlayItem(
                id: id,
                entityUUID: nil,
                title: motion.preset != .none ? motion.preset.displayName : "Motion",
                detail: detail,
                timeRange: NLETimeRange(start: t, end: t),
                anchorTime: t,
                category: .motionKeyframe,
                isSelected: id == selectedID,
                isSuggested: false,
                isClipped: false,
                isEnabled: true
            )
        }
    }

    private static func projectFocusKeyframes(
        _ keyframes: [NLEFocusKeyframeInput],
        totalDuration: Double
    ) -> [NLEOverlayItem] {
        let posix = Locale(identifier: "en_US_POSIX")
        let sorted = keyframes.sorted { lhs, rhs in
            if abs(lhs.editedTime - rhs.editedTime) > 1e-9 { return lhs.editedTime < rhs.editedTime }
            return lhs.sourceTime < rhs.sourceTime
        }
        return sorted.enumerated().map { index, kf in
            let t = min(totalDuration, max(0, kf.editedTime))
            let pct = Int((min(1, max(0, kf.focusDepth)) * 100).rounded())
            return NLEOverlayItem(
                id: "kf:\(index):\(Int((kf.sourceTime * 1000).rounded()))",
                entityUUID: nil,
                title: "Focus \(pct)%",
                detail: String(format: "source %.2fs", locale: posix, kf.sourceTime),
                timeRange: NLETimeRange(start: t, end: t),
                anchorTime: t,
                category: .focusKeyframe,
                isSelected: false,
                isSuggested: false,
                isClipped: false,
                isEnabled: true
            )
        }
    }

    private static func shotVolumeSpans(
        timeline: TimelineEdits,
        audio: AudioEdits,
        segments: [TimelineSegment],
        selectedSegmentID: UUID?,
        hasAudio: Bool
    ) -> [NLEShotVolumeSpan] {
        var spans: [NLEShotVolumeSpan] = []
        spans.reserveCapacity(segments.count)
        for segment in segments where segment.kind == .clip {
            // Read from `timeline` because cached snapped segments keep older gains during live drags.
            let gainDB = timeline.shotVolume(segmentID: segment.id) ?? segment.gainDB
            let title = SingleClipShotNaming.shotTitle(for: segment, in: segments)
            let disabledReason: String?
            if !hasAudio {
                disabledReason = SingleClipShotNaming.noAudioShotVolumeDisabledReason
            } else if audio.removed {
                disabledReason = SingleClipShotNaming.removedAudioShotVolumeDisabledReason
            } else if segment.audioMode == .mute {
                disabledReason = SingleClipShotNaming.silentShotVolumeDisabledReason
            } else {
                disabledReason = nil
            }
            spans.append(
                NLEShotVolumeSpan(
                    shotID: segment.id,
                    timeRange: NLETimeRange(start: segment.start, end: segment.end),
                    gainDB: gainDB,
                    disabledReason: disabledReason,
                    shotTitle: title,
                    spokenName: "\(title) volume",
                    isSelected: selectedSegmentID == segment.id
                )
            )
        }
        return spans
    }

    private static func deduplicatedEffectSummary(
        videoItems: [NLEVideoItem],
        audioBadges: [NLEEffectBadge]
    ) -> [NLEEffectBadge] {
        var seen: Set<String> = []
        var result: [NLEEffectBadge] = []
        for item in videoItems {
            for badge in item.effects where seen.insert(badge.id).inserted {
                result.append(badge)
            }
        }
        for badge in audioBadges where seen.insert(badge.id).inserted {
            result.append(badge)
        }
        return result
    }
}

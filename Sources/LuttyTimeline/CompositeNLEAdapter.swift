import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyComposite

/// Pure input state for projecting a `CompositeProject` (and optional compiled `CompositePlan`) into an `NLETimelineSnapshot`.
public struct CompositeNLEInput: Sendable {
    public var project: CompositeProject
    public var plan: CompositePlan?
    public var playheadTime: Double
    public var selectedSceneID: String?
    public var selectedSourceID: String?
    public var sourceDurations: [String: Double]
    public var baseDirectory: URL?
    public var heightClass: NLELane.HeightClass
    public var version: Int

    public init(
        project: CompositeProject,
        plan: CompositePlan? = nil,
        playheadTime: Double = 0,
        selectedSceneID: String? = nil,
        selectedSourceID: String? = nil,
        sourceDurations: [String: Double] = [:],
        baseDirectory: URL? = nil,
        heightClass: NLELane.HeightClass = .compact,
        version: Int = 1
    ) {
        self.project = project
        self.plan = plan
        self.playheadTime = playheadTime
        self.selectedSceneID = selectedSceneID
        self.selectedSourceID = selectedSourceID
        self.sourceDurations = sourceDurations
        self.baseDirectory = baseDirectory
        self.heightClass = heightClass
        self.version = version
    }
}

/// Pure projection from `CompositeProject` / `CompositePlan` into the shared `NLETimelineSnapshot` model.
public enum CompositeNLEAdapter {
    public static func project(_ input: CompositeNLEInput) -> NLETimelineSnapshot {
        let project = input.project
        let plan = input.plan
        let fps = plan?.frameRate.value ?? project.output.frameRate.value
        let safeFPS = fps.isFinite && fps > 0 ? fps : 30.0
        let totalDuration = Self.resolvedTotalDuration(project: project, plan: plan, sourceDurations: input.sourceDurations)

        let (videoItems, transitions) = Self.projectScenes(
            project: project,
            plan: plan,
            totalDuration: totalDuration,
            selectedSceneID: input.selectedSceneID,
            baseDirectory: input.baseDirectory
        )

        var lanes: [NLELane] = []

        // 1. Marks / Moments lane (omitted when no marks exist).
        let markItems = Self.projectMarks(project.marks, totalDuration: totalDuration)
        if !markItems.isEmpty {
            lanes.append(
                NLELane(
                    id: "lane.moments",
                    kind: .moments,
                    title: "Marks",
                    heightClass: input.heightClass,
                    items: markItems.map { .overlay($0) },
                    joins: [],
                    isVisible: true
                )
            )
        }

        // 2. Scenes video lane (always present).
        lanes.append(
            NLELane(
                id: "lane.video",
                kind: .video,
                title: "Scenes",
                heightClass: input.heightClass,
                items: videoItems.map { .video($0) },
                joins: transitions,
                isVisible: true
            )
        )

        // 3. Sources & Audio lane (omitted when the project has no sources).
        let audioItems = Self.projectSources(
            project: project,
            plan: plan,
            totalDuration: totalDuration,
            selectedSourceID: input.selectedSourceID,
            sourceDurations: input.sourceDurations,
            baseDirectory: input.baseDirectory
        )
        if !audioItems.isEmpty {
            lanes.append(
                NLELane(
                    id: "lane.audio",
                    kind: .audio,
                    title: "Audio",
                    heightClass: input.heightClass,
                    items: audioItems.map { .audio($0) },
                    joins: [],
                    isVisible: true
                )
            )
        }

        let summary = Self.deduplicatedEffectSummary(videoItems: videoItems, audioItems: audioItems)

        return NLETimelineSnapshot(
            schemaVersion: NLETimelineSnapshot.currentSchemaVersion,
            version: input.version,
            totalDuration: totalDuration,
            playheadTime: input.playheadTime,
            frameRate: safeFPS,
            beatGrid: nil,
            lanes: lanes,
            capabilities: .compositeProject,
            suggestedCutTimes: [],
            activeEffectSummary: summary
        )
    }

    // MARK: - Duration

    private static func resolvedTotalDuration(
        project: CompositeProject,
        plan: CompositePlan?,
        sourceDurations: [String: Double]
    ) -> Double {
        if let plan, plan.duration.isNumeric, plan.duration.seconds.isFinite, plan.duration.seconds >= 0 {
            return plan.duration.seconds
        }
        var maxEnd: Double = 0
        for source in project.sources {
            let raw = Self.rawDuration(for: source, plan: nil, sourceDurations: sourceDurations, fallbackTotal: 0)
            let edited = Self.editedDuration(for: source, rawDuration: raw)
            let end = source.offsetSeconds + edited
            if end.isFinite, end > maxEnd {
                maxEnd = end
            }
        }
        for scene in project.scenes {
            let start = scene.startSeconds.isFinite ? max(0, scene.startSeconds) : 0
            if let dur = scene.durationSeconds, dur.isFinite, dur > 0 {
                maxEnd = max(maxEnd, start + dur)
            } else if start > maxEnd {
                maxEnd = start
            }
        }
        return max(0, maxEnd)
    }

    private static func rawDuration(
        for source: CompositeSource,
        plan: CompositePlan?,
        sourceDurations: [String: Double],
        fallbackTotal: Double
    ) -> Double {
        if let explicit = sourceDurations[source.id], explicit.isFinite, explicit > 0 {
            return explicit
        }
        if let planned = plan?.sourceDurations[source.id], planned.isNumeric, planned.seconds.isFinite, planned.seconds > 0 {
            return planned.seconds
        }
        if let stored = source.durationSeconds, stored.isFinite, stored > 0 {
            return stored
        }
        return source.isStillImage ? max(0, fallbackTotal) : 0
    }

    private static func editedDuration(for source: CompositeSource, rawDuration: Double) -> Double {
        guard !source.isStillImage, rawDuration > 0 else { return max(0, rawDuration) }
        let trimStart = min(rawDuration, max(0, source.trimStartSeconds ?? 0))
        let trimEnd = min(rawDuration, source.trimEndSeconds ?? rawDuration)
        return trimEnd > trimStart ? (trimEnd - trimStart) : rawDuration
    }

    // MARK: - Scenes & Transitions

    private static func projectScenes(
        project: CompositeProject,
        plan: CompositePlan?,
        totalDuration: Double,
        selectedSceneID: String?,
        baseDirectory: URL?
    ) -> ([NLEVideoItem], [NLETransitionItem]) {
        if let plan, !plan.scenes.isEmpty {
            var items: [NLEVideoItem] = []
            items.reserveCapacity(plan.scenes.count)
            for planned in plan.scenes {
                let start = planned.startTime.isNumeric && planned.startTime.seconds.isFinite ? max(0, planned.startTime.seconds) : 0
                let end = planned.endTime.isNumeric && planned.endTime.seconds.isFinite ? max(start, planned.endTime.seconds) : start
                let range = NLETimeRange(start: start, end: end)
                let isTitleCard = planned.layout.id == "title-card" || planned.titleCard != nil
                let visualSourceID = planned.focusSourceID ?? planned.slot(for: .camera)?.sourceID
                let visualSource = visualSourceID.flatMap { project.source(forID: $0) }
                let sourceURL = isTitleCard ? nil : visualSource?.resolvedURL(relativeTo: baseDirectory)
                let sourceRange: NLETimeRange
                if let visualSource, !isTitleCard {
                    let nativeStart = max(0, CompositeProject.nativeTime(for: visualSource, atMasterSeconds: start))
                    let nativeEnd = max(nativeStart, CompositeProject.nativeTime(for: visualSource, atMasterSeconds: end))
                    sourceRange = NLETimeRange(start: nativeStart, end: nativeEnd)
                } else {
                    sourceRange = range
                }

                let thumbnailRequest: NLEThumbnailRequest? = sourceURL.map { url in
                    NLEThumbnailRequest(
                        sourceURL: url,
                        sourceTimeRange: sourceRange,
                        isStill: visualSource?.isStillImage ?? false,
                        isFreeze: false,
                        freezeSourceTime: nil,
                        cacheKey: "composite|\(planned.sceneID)|\(url.path)|\(Int((sourceRange.start * 1000).rounded()))-\(Int((sourceRange.end * 1000).rounded()))"
                    )
                }

                let trimmedName = planned.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (trimmedName?.isEmpty == false) ? trimmedName! : planned.layout.name
                let badges = Self.sceneBadges(sceneID: planned.sceneID, transitionIn: planned.transitionIn)

                items.append(
                    NLEVideoItem(
                        id: planned.sceneID,
                        title: title,
                        sourceURL: sourceURL,
                        timeRange: range,
                        sourceTimeRange: sourceRange,
                        kind: isTitleCard ? .chapterCard : .scene,
                        thumbnailRequest: thumbnailRequest,
                        effects: badges,
                        isSelected: selectedSceneID == planned.sceneID
                    )
                )
            }
            let transitions = Self.sceneTransitions(
                items: items,
                transitionsIn: plan.scenes.map(\.transitionIn)
            )
            return (items, transitions)
        }

        if !project.scenes.isEmpty {
            let ordered = project.scenes.enumerated()
                .sorted { lhs, rhs in
                    if lhs.element.startSeconds != rhs.element.startSeconds {
                        return lhs.element.startSeconds < rhs.element.startSeconds
                    }
                    return lhs.offset < rhs.offset
                }
                .map(\.element)

            var items: [NLEVideoItem] = []
            items.reserveCapacity(ordered.count)
            for idx in ordered.indices {
                let scene = ordered[idx]
                let start = scene.startSeconds.isFinite ? max(0, scene.startSeconds) : 0
                let nextStart = idx + 1 < ordered.count
                    ? (ordered[idx + 1].startSeconds.isFinite ? max(start, ordered[idx + 1].startSeconds) : totalDuration)
                    : max(start, totalDuration)
                let rawEnd: Double = if let dur = scene.durationSeconds, dur.isFinite, dur > 0 {
                    start + dur
                } else {
                    nextStart
                }
                let end = idx + 1 < ordered.count ? min(rawEnd, nextStart) : max(start, rawEnd)
                let range = NLETimeRange(start: start, end: end)
                let isTitleCard = scene.layoutID == "title-card" || scene.titleCard != nil
                let visualSourceID = scene.focusSourceID ?? scene.cameraSourceID ?? project.defaultFocusSourceID(at: start)
                let visualSource = visualSourceID.flatMap { project.source(forID: $0) }
                let sourceURL = isTitleCard ? nil : visualSource?.resolvedURL(relativeTo: baseDirectory)
                let sourceRange: NLETimeRange
                if let visualSource, !isTitleCard {
                    let nativeStart = max(0, CompositeProject.nativeTime(for: visualSource, atMasterSeconds: start))
                    let nativeEnd = max(nativeStart, CompositeProject.nativeTime(for: visualSource, atMasterSeconds: end))
                    sourceRange = NLETimeRange(start: nativeStart, end: nativeEnd)
                } else {
                    sourceRange = range
                }

                let thumbnailRequest: NLEThumbnailRequest? = sourceURL.map { url in
                    NLEThumbnailRequest(
                        sourceURL: url,
                        sourceTimeRange: sourceRange,
                        isStill: visualSource?.isStillImage ?? false,
                        isFreeze: false,
                        freezeSourceTime: nil,
                        cacheKey: "composite|\(scene.id)|\(url.path)|\(Int((sourceRange.start * 1000).rounded()))-\(Int((sourceRange.end * 1000).rounded()))"
                    )
                }

                let layoutName = scene.customLayout?.name ?? project.layout(forID: scene.layoutID)?.name ?? scene.layoutID
                let trimmedName = scene.name?.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (trimmedName?.isEmpty == false) ? trimmedName! : layoutName
                let badges = Self.sceneBadges(sceneID: scene.id, transitionIn: scene.transitionIn)

                items.append(
                    NLEVideoItem(
                        id: scene.id,
                        title: title,
                        sourceURL: sourceURL,
                        timeRange: range,
                        sourceTimeRange: sourceRange,
                        kind: isTitleCard ? .chapterCard : .scene,
                        thumbnailRequest: thumbnailRequest,
                        effects: badges,
                        isSelected: selectedSceneID == scene.id
                    )
                )
            }
            let transitions = Self.sceneTransitions(
                items: items,
                transitionsIn: ordered.map(\.transitionIn)
            )
            return (items, transitions)
        }

        // Fallback single scene when neither a plan nor explicit scenes exist yet.
        let starterLayoutID = CompositeProject.recommendedStarterLayoutID(for: project.sources)
        let starterName = project.layout(forID: starterLayoutID)?.name ?? "Presenter"
        let visualSource = (project.defaultFocusSourceID(at: 0) ?? project.defaultCameraSourceID(at: 0))
            .flatMap { project.source(forID: $0) }
        let sourceURL = visualSource?.resolvedURL(relativeTo: baseDirectory)
        let range = NLETimeRange(start: 0, end: totalDuration)
        let thumbnailRequest: NLEThumbnailRequest? = sourceURL.map { url in
            NLEThumbnailRequest(
                sourceURL: url,
                sourceTimeRange: range,
                isStill: visualSource?.isStillImage ?? false,
                isFreeze: false,
                freezeSourceTime: nil,
                cacheKey: "composite|scene-1|\(url.path)|0-\(Int((totalDuration * 1000).rounded()))"
            )
        }
        let fallback = NLEVideoItem(
            id: "scene-1",
            title: starterName,
            sourceURL: sourceURL,
            timeRange: range,
            sourceTimeRange: range,
            kind: .scene,
            thumbnailRequest: thumbnailRequest,
            isSelected: selectedSceneID == "scene-1"
        )
        return ([fallback], [])
    }

    private static func sceneBadges(sceneID: String, transitionIn: CompositeTransition) -> [NLEEffectBadge] {
        guard case let .crossfade(duration) = transitionIn, duration.isFinite, duration > 0 else {
            return []
        }
        let detail = String(format: "%.2fs crossfade", locale: Locale(identifier: "en_US_POSIX"), duration)
        return [
            NLEEffectBadge(
                id: "composite.transition.\(sceneID)",
                category: .transition,
                label: "Crossfade",
                shortCode: "XF",
                detail: detail,
                targetInspectorSection: "record.composite.scenes",
                isActive: true,
                isBypassed: false,
                canToggleBypass: false
            ),
        ]
    }

    private static func sceneTransitions(
        items: [NLEVideoItem],
        transitionsIn: [CompositeTransition]
    ) -> [NLETransitionItem] {
        guard items.count >= 2 else { return [] }
        var joins: [NLETransitionItem] = []
        joins.reserveCapacity(items.count - 1)
        for index in 0..<(items.count - 1) {
            let left = items[index]
            let right = items[index + 1]
            let transition = transitionsIn[index + 1]
            switch transition {
            case .cut:
                joins.append(
                    NLETransitionItem(
                        id: "join:\(left.id):\(right.id)",
                        afterItemID: left.id,
                        beforeItemID: right.id,
                        joinTime: right.timeRange.start,
                        duration: 0,
                        kind: .cut,
                        kindTitle: "Cut",
                        icon: "scissors",
                        isEditable: true,
                        isSelected: false
                    )
                )
            case let .crossfade(duration):
                joins.append(
                    NLETransitionItem(
                        id: "join:\(left.id):\(right.id)",
                        afterItemID: left.id,
                        beforeItemID: right.id,
                        joinTime: right.timeRange.start,
                        duration: duration,
                        kind: .crossfade,
                        kindTitle: "Crossfade",
                        icon: "circle.lefthalf.filled",
                        isEditable: true,
                        isSelected: false
                    )
                )
            }
        }
        return joins
    }

    // MARK: - Marks

    private static func projectMarks(_ marks: [CompositeMark], totalDuration: Double) -> [NLEOverlayItem] {
        guard !marks.isEmpty else { return [] }
        let ordered = marks.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.timeSeconds != rhs.element.timeSeconds {
                    return lhs.element.timeSeconds < rhs.element.timeSeconds
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        return ordered.enumerated().map { index, mark in
            let rawTime = mark.timeSeconds.isFinite ? max(0, mark.timeSeconds) : 0
            let clamped = totalDuration > 0 ? min(totalDuration, rawTime) : rawTime
            let trimmed = mark.label?.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = (trimmed?.isEmpty == false) ? trimmed! : "Mark \(index + 1)"
            return NLEOverlayItem(
                id: "mark:\(mark.id)",
                title: title,
                detail: nil,
                timeRange: NLETimeRange(start: clamped, end: clamped),
                anchorTime: clamped,
                category: .moment,
                isSelected: false,
                isSuggested: false,
                isClipped: false,
                isEnabled: true
            )
        }
    }

    // MARK: - Sources & Audio

    private static func projectSources(
        project: CompositeProject,
        plan: CompositePlan?,
        totalDuration: Double,
        selectedSourceID: String?,
        sourceDurations: [String: Double],
        baseDirectory: URL?
    ) -> [NLEAudioItem] {
        guard !project.sources.isEmpty else { return [] }
        let voicesByID: [String: CompositePlannedAudioVoice] = Dictionary(
            (plan?.audioVoices ?? []).map { ($0.sourceID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let primaryVoiceID: String? = plan?.audioVoices.first(where: { $0.isPrimaryVoice })?.sourceID
            ?? project.audio.primaryVoiceSourceID
            ?? project.sources.first(where: { $0.role == .voice && !($0.audioMuted || project.audio.sourceMuted[$0.id] == true) })?.id

        return project.sources.map { source in
            let plannedVoice = voicesByID[source.id]
            let raw = Self.rawDuration(for: source, plan: plan, sourceDurations: sourceDurations, fallbackTotal: totalDuration)
            let edited = Self.editedDuration(for: source, rawDuration: raw)

            let baseStart = max(0, source.offsetSeconds.isFinite ? source.offsetSeconds : 0)
            let rawEnd = max(baseStart, (source.offsetSeconds.isFinite ? source.offsetSeconds : 0) + edited)
            let baseEnd = totalDuration > 0 ? min(totalDuration, rawEnd) : rawEnd

            let startSec: Double = {
                if let rStart = source.region?.startSeconds, rStart.isFinite {
                    let masterStart = CompositeProject.masterTime(for: source, atNativeSeconds: rStart)
                    return max(baseStart, min(baseEnd, masterStart))
                }
                return baseStart
            }()
            let endSec: Double = {
                if let rEnd = source.region?.endSeconds, rEnd.isFinite {
                    let masterEnd = CompositeProject.masterTime(for: source, atNativeSeconds: rEnd)
                    return max(startSec, min(baseEnd, masterEnd))
                }
                return baseEnd
            }()

            let isPrimaryVoice = plannedVoice?.isPrimaryVoice ?? (primaryVoiceID == source.id)
            let isDucked = plannedVoice?.isDucked ?? (source.role == .music && primaryVoiceID != nil)
            let isMuted = project.audio.sourceMuted[source.id] ?? source.audioMuted
            let isSelected = selectedSourceID == source.id

            let trimmedLabel = source.label?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fileName = source.resolvedURL(relativeTo: baseDirectory).lastPathComponent
            let title: String
            if let trimmedLabel, !trimmedLabel.isEmpty {
                title = trimmedLabel
            } else if !fileName.isEmpty {
                title = fileName
            } else {
                title = source.id
            }

            let gain = plannedVoice?.baseGain ?? project.audio.sourceLevels[source.id] ?? source.audioGain
            let envelope: [NLEAudioEnvelopePoint] = [
                NLEAudioEnvelopePoint(time: startSec, gainLinear: gain),
                NLEAudioEnvelopePoint(time: endSec, gainLinear: gain),
            ]

            var badges: [NLEEffectBadge] = []
            if isPrimaryVoice {
                badges.append(
                    NLEEffectBadge(
                        id: "composite.primaryVoice.\(source.id)",
                        category: .audio,
                        label: "Primary Voice",
                        shortCode: "VOX",
                        detail: "Primary voice track",
                        targetInspectorSection: "record.composite.audio",
                        isActive: !isMuted,
                        isBypassed: isMuted,
                        canToggleBypass: false
                    )
                )
            }
            if isDucked {
                badges.append(
                    NLEEffectBadge(
                        id: "composite.ducked.\(source.id)",
                        category: .audio,
                        label: "Ducked",
                        shortCode: "DCK",
                        detail: "Ducked beneath primary voice",
                        targetInspectorSection: "record.composite.audio",
                        isActive: !isMuted,
                        isBypassed: isMuted,
                        canToggleBypass: false
                    )
                )
            }

            let statusParts: [String] = [
                isPrimaryVoice ? "Primary voice" : nil,
                isDucked ? "Ducked" : nil,
                isSelected ? "Selected" : nil,
            ].compactMap { $0 }
            let statusMessage = statusParts.isEmpty ? nil : statusParts.joined(separator: " · ")

            return NLEAudioItem(
                id: "source:\(source.id)",
                title: title,
                timeRange: NLETimeRange(start: startSec, end: endSec),
                waveformSamples: [],
                secondaryWaveformSamples: [],
                channelCount: (source.hasAudio || source.role == .voice || source.role == .music) ? 2 : 0,
                gainEnvelope: envelope,
                fadeIn: plannedVoice?.fadeInDuration ?? project.audio.fadeInSeconds,
                fadeOut: plannedVoice?.fadeOutDuration ?? project.audio.fadeOutSeconds,
                ducked: isDucked,
                isMuted: isMuted,
                isLeftMuted: false,
                isRightMuted: false,
                isRemoved: false,
                statusMessage: statusMessage,
                effects: badges
            )
        }
    }

    private static func deduplicatedEffectSummary(
        videoItems: [NLEVideoItem],
        audioItems: [NLEAudioItem]
    ) -> [NLEEffectBadge] {
        var seen: Set<String> = []
        var summary: [NLEEffectBadge] = []
        for badge in videoItems.flatMap(\.effects) + audioItems.flatMap(\.effects) {
            if seen.insert(badge.id).inserted {
                summary.append(badge)
            }
        }
        return summary
    }
}

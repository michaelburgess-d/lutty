import Foundation
import LuttyCore
import LuttyUnify

/// Pure input state for projecting a planned `UnifyPlan` into an `NLETimelineSnapshot`.
public struct UnifyNLEInput: Sendable {
    public var plan: UnifyPlan
    public var options: UnifyOptions
    public var items: [UnifyItem]
    public var sourceURLs: [URL]
    public var sourceTitles: [URL: String]
    public var soundtrack: UnifySoundtrack?
    public var playheadTime: Double
    public var selectedSegmentIndex: Int?
    public var failedURLs: Set<URL>
    public var heightClass: NLELane.HeightClass
    public var version: Int

    public init(
        plan: UnifyPlan,
        options: UnifyOptions,
        items: [UnifyItem] = [],
        sourceURLs: [URL] = [],
        sourceTitles: [URL: String] = [:],
        soundtrack: UnifySoundtrack? = nil,
        playheadTime: Double = 0,
        selectedSegmentIndex: Int? = nil,
        failedURLs: Set<URL> = [],
        heightClass: NLELane.HeightClass = .standard,
        version: Int = 1
    ) {
        self.plan = plan
        self.options = options
        self.items = items
        self.sourceURLs = sourceURLs
        self.sourceTitles = sourceTitles
        self.soundtrack = soundtrack
        self.playheadTime = playheadTime
        self.selectedSegmentIndex = selectedSegmentIndex
        self.failedURLs = failedURLs
        self.heightClass = heightClass
        self.version = version
    }
}

/// Pure projection from `UnifyPlan` + `UnifyOptions` into the shared `NLETimelineSnapshot` model.
public enum UnifyNLEAdapter {
    /// Extracts the 0-based `UnifyPlan.Segment.index` from a projected video item ID (`"segment:<index>"`).
    public static func segmentIndex(fromItemID id: String) -> Int? {
        guard id.hasPrefix("segment:") else { return nil }
        return Int(id.dropFirst("segment:".count))
    }

    public static func project(_ input: UnifyNLEInput) -> NLETimelineSnapshot {
        let plan = input.plan
        let totalDuration = plan.duration.isFinite ? max(0, plan.duration) : 0
        let fps = Double(max(1, plan.fps))
        let beatGrid = Self.projectBeatGrid(soundtrack: input.soundtrack, duration: totalDuration)

        let (videoItems, joins) = Self.projectVideoSegments(input: input)
        let audioItems = Self.projectClipAudio(input: input, totalDuration: totalDuration)
        let musicItem = Self.projectMusicTrack(input: input, totalDuration: totalDuration, beatGrid: beatGrid)

        var lanes: [NLELane] = [
            NLELane(
                id: "lane.video",
                kind: .video,
                title: "Reel",
                heightClass: input.heightClass,
                items: videoItems.map { .video($0) },
                joins: joins,
                isVisible: true
            ),
            NLELane(
                id: "lane.audio",
                kind: .audio,
                title: "Audio",
                heightClass: input.heightClass,
                items: audioItems.map { .audio($0) },
                joins: [],
                isVisible: true
            ),
        ]

        if let musicItem {
            lanes.append(
                NLELane(
                    id: "lane.music",
                    kind: .music,
                    title: "Music",
                    heightClass: input.heightClass,
                    items: [.audio(musicItem)],
                    joins: [],
                    isVisible: true
                )
            )
        }

        let summary = Self.deduplicatedEffectSummary(
            videoItems: videoItems,
            audioItems: audioItems,
            musicItem: musicItem
        )

        return NLETimelineSnapshot(
            schemaVersion: NLETimelineSnapshot.currentSchemaVersion,
            version: input.version,
            totalDuration: totalDuration,
            playheadTime: input.playheadTime,
            frameRate: fps,
            beatGrid: beatGrid,
            lanes: lanes,
            capabilities: .unifyReel,
            suggestedCutTimes: [],
            activeEffectSummary: summary
        )
    }

    // MARK: - Beat Grid

    private static func projectBeatGrid(soundtrack: UnifySoundtrack?, duration: Double) -> [Double]? {
        guard let soundtrack,
              duration.isFinite, duration > 0,
              soundtrack.duration.isFinite, soundtrack.duration > 1e-6,
              !soundtrack.beats.isEmpty else {
            return nil
        }
        let sortedBeats = soundtrack.beats
            .filter { $0.isFinite && $0 >= 0 && $0 < soundtrack.duration + 1e-9 }
            .sorted()
        guard !sortedBeats.isEmpty else { return nil }

        var grid: [Double] = []
        let loopDuration = soundtrack.duration
        var offset = 0.0
        var loops = 0
        let maxLoops = 2000
        let maxBeats = 10_000
        while offset < duration - 1e-9 && loops < maxLoops && grid.count < maxBeats {
            for beat in sortedBeats {
                let t = offset + beat
                if t <= duration + 1e-9 {
                    if let last = grid.last, abs(t - last) < 1e-4 {
                        continue
                    }
                    grid.append(min(duration, t))
                    if grid.count >= maxBeats { break }
                }
            }
            offset += loopDuration
            loops += 1
        }
        return grid.isEmpty ? nil : grid
    }

    // MARK: - Video Lane & Transitions

    private static func projectVideoSegments(
        input: UnifyNLEInput
    ) -> ([NLEVideoItem], [NLETransitionItem]) {
        let segments = input.plan.segments
        var items: [NLEVideoItem] = []
        items.reserveCapacity(segments.count)

        var runningShotIndex = 0
        for segment in segments {
            let isCard = segment.kind == .title || segment.kind == .end || segment.card != nil
            let shotIndex: Int?
            if isCard {
                shotIndex = nil
            } else {
                runningShotIndex += 1
                shotIndex = runningShotIndex
            }

            let kind: NLEVideoItem.Kind = switch segment.kind {
            case .title, .end: .chapterCard
            case .photo: .still
            case .clip: .clip
            }

            let sourceURL = Self.resolveSourceURL(for: segment, in: input)
            let range = NLETimeRange(start: segment.start, end: segment.start + segment.duration)
            let sourceRange: NLETimeRange = if let sStart = segment.sourceStart, let sDur = segment.sourceDuration {
                NLETimeRange(start: sStart, end: sStart + sDur)
            } else {
                NLETimeRange(start: 0, end: segment.duration)
            }

            let thumbnailRequest: NLEThumbnailRequest? = if !isCard, let url = sourceURL {
                NLEThumbnailRequest(
                    sourceURL: url,
                    sourceTimeRange: sourceRange,
                    isStill: segment.kind == .photo,
                    isFreeze: false,
                    freezeSourceTime: nil,
                    cacheKey: "unify|\(segment.index)|\(url.path)|\(Int((sourceRange.start * 1000).rounded()))-\(Int((sourceRange.end * 1000).rounded()))"
                )
            } else {
                nil
            }

            let title = Self.segmentTitle(for: segment, sourceURL: sourceURL, shotIndex: shotIndex, input: input)
            let badges = Self.segmentBadges(for: segment, isCard: isCard)
            let isLocked = input.options.order != .given || segment.card != nil || isCard
            let hasWarning = sourceURL.map { input.failedURLs.contains($0) } ?? false

            items.append(
                NLEVideoItem(
                    id: "segment:\(segment.index)",
                    title: title,
                    sourceURL: sourceURL,
                    timeRange: range,
                    sourceTimeRange: sourceRange,
                    kind: kind,
                    thumbnailRequest: thumbnailRequest,
                    effects: badges,
                    speedSummary: nil,
                    isSelected: input.selectedSegmentIndex == segment.index,
                    isLocked: isLocked,
                    canTrim: segment.kind != .clip,
                    hasWarning: hasWarning,
                    hasPerShotOverride: segment.kept,
                    shotIndex: shotIndex
                )
            )
        }

        var joins: [NLETransitionItem] = []
        if segments.count > 1 {
            joins.reserveCapacity(segments.count - 1)
            for idx in 1..<segments.count {
                let prev = segments[idx - 1]
                let curr = segments[idx]
                let mapped = Self.transitionKindAndIcon(
                    for: curr.transition,
                    beatSynced: input.plan.beatSynced
                )
                joins.append(
                    NLETransitionItem(
                        id: "join:\(prev.index):\(curr.index)",
                        afterItemID: "segment:\(prev.index)",
                        beforeItemID: "segment:\(curr.index)",
                        joinTime: curr.start,
                        duration: curr.transitionSeconds,
                        kind: mapped.kind,
                        kindTitle: mapped.title,
                        icon: mapped.icon,
                        isEditable: true,
                        isSelected: false
                    )
                )
            }
        }

        return (items, joins)
    }

    private static func resolveSourceURL(for segment: UnifyPlan.Segment, in input: UnifyNLEInput) -> URL? {
        guard segment.kind != .title && segment.kind != .end && segment.card == nil else {
            return nil
        }
        if let itemIdx = segment.item {
            if input.sourceURLs.indices.contains(itemIdx) {
                return input.sourceURLs[itemIdx]
            }
            if input.items.indices.contains(itemIdx) {
                return input.items[itemIdx].url
            }
        }
        if let sourcePath = segment.source, !sourcePath.isEmpty {
            return URL(fileURLWithPath: sourcePath)
        }
        return nil
    }

    private static func segmentTitle(
        for segment: UnifyPlan.Segment,
        sourceURL: URL?,
        shotIndex: Int?,
        input: UnifyNLEInput
    ) -> String {
        if let card = segment.card {
            let trimmed = card.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
            return segment.kind == .title ? "Title Card" : "End Card"
        }
        if let url = sourceURL {
            if let custom = input.sourceTitles[url], !custom.isEmpty {
                return custom
            }
            return url.deletingPathExtension().lastPathComponent
        }
        if let shotIndex {
            return "Shot \(shotIndex)"
        }
        return segment.kind == .title ? "Title Card" : "End Card"
    }

    private static func segmentBadges(for segment: UnifyPlan.Segment, isCard: Bool) -> [NLEEffectBadge] {
        var badges: [NLEEffectBadge] = []
        if !isCard && segment.kept {
            badges.append(
                NLEEffectBadge(
                    id: "unify.kept.\(segment.index)",
                    category: .retime,
                    label: "Kept",
                    shortCode: "PIN",
                    detail: segment.reason.map { "Kept · \($0)" } ?? "Kept across Edit for Me",
                    targetInspectorSection: "unify.reel",
                    scope: .shot
                )
            )
        }
        if !isCard {
            let trimmedLook = segment.lookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedLook.isEmpty && trimmedLook != "No Look" {
                badges.append(
                    NLEEffectBadge(
                        id: "unify.look.\(segment.index)",
                        category: .style,
                        label: trimmedLook,
                        shortCode: "GRD",
                        detail: "Grading: \(trimmedLook)",
                        targetInspectorSection: "unify.look",
                        scope: .shot
                    )
                )
            }
        }
        if let motion = segment.motion, motion.kind != .none {
            badges.append(
                NLEEffectBadge(
                    id: "unify.motion.\(segment.index)",
                    category: .motion,
                    label: motion.kind.title,
                    shortCode: "MOT",
                    detail: "Photo motion: \(motion.kind.title)",
                    targetInspectorSection: "unify.transitions",
                    scope: .shot
                )
            )
        }
        if segment.comparison != nil {
            badges.append(
                NLEEffectBadge(
                    id: "unify.beforeAfter.\(segment.index)",
                    category: .colour,
                    label: "Before / After",
                    shortCode: "B|A",
                    detail: "Before / After grading reveal wipe",
                    targetInspectorSection: "unify.transitions",
                    scope: .shot
                )
            )
        }
        if let beats = segment.beats, beats > 0 {
            badges.append(
                NLEEffectBadge(
                    id: "unify.beats.\(segment.index)",
                    category: .retime,
                    label: beats == 1 ? "1 beat" : "\(beats) beats",
                    shortCode: "BPM",
                    detail: "Synced to \(beats) \(beats == 1 ? "beat" : "beats")",
                    targetInspectorSection: "unify.audio",
                    scope: .shot
                )
            )
        }
        return badges
    }

    private static func transitionKindAndIcon(
        for transition: UnifyTransition,
        beatSynced: Bool
    ) -> (kind: NLETransitionItem.Kind, title: String, icon: String) {
        switch transition {
        case .cut:
            if beatSynced {
                return (.beatCut, "Beat Cut", "metronome")
            }
            return (.cut, transition.title, "scissors")
        case .dissolve:
            return (.dissolve, transition.title, "circle.lefthalf.filled")
        case .fadeBlack:
            return (.dipToBlack, transition.title, "diamond.fill")
        case .slide:
            return (.slide, transition.title, "arrow.left.and.right")
        case .flash:
            return (.wipe, transition.title, "bolt.fill")
        }
    }

    // MARK: - Audio Lane (Clip Audio)

    private static func projectClipAudio(
        input: UnifyNLEInput,
        totalDuration: Double
    ) -> [NLEAudioItem] {
        let recipe = input.options.recipe
        var audioBadges: [NLEEffectBadge] = []
        if input.options.audio.normalize {
            audioBadges.append(
                NLEEffectBadge(
                    id: "unify.audio.normalize",
                    category: .audio,
                    label: "Normalise",
                    shortCode: "NRM",
                    detail: "Normalise loudness across shots",
                    targetInspectorSection: "unify.audio",
                    scope: .file
                )
            )
        }
        if recipe.noiseReduction > 0.005 {
            let pct = Int((recipe.noiseReduction * 100).rounded())
            audioBadges.append(
                NLEEffectBadge(
                    id: "unify.audio.denoise",
                    category: .audio,
                    label: "Denoise \(pct)%",
                    shortCode: "NR",
                    detail: "Background noise reduction at \(pct)%",
                    targetInspectorSection: "unify.audio",
                    scope: .file
                )
            )
        }

        var items: [NLEAudioItem] = []
        for segment in input.plan.segments where segment.playsAudio {
            let range = NLETimeRange(start: segment.start, end: segment.start + segment.duration)
            let url = Self.resolveSourceURL(for: segment, in: input)
            let title = url.map { input.sourceTitles[$0] ?? $0.deletingPathExtension().lastPathComponent } ?? "Clip Audio"

            var samples: [Float] = []
            if let itemIdx = segment.item,
               input.items.indices.contains(itemIdx),
               let activity = input.items[itemIdx].activity {
                samples = Self.sliceWaveform(
                    activity: activity,
                    sourceStart: segment.sourceStart ?? 0,
                    sourceDuration: segment.sourceDuration ?? segment.duration
                )
            }
            if samples.isEmpty {
                // Fallback steady low-level waveform so audible clips without cached activity still show a bar.
                samples = Array(repeating: Float(0.22), count: 16)
            }

            items.append(
                NLEAudioItem(
                    id: "audio:segment:\(segment.index)",
                    title: title,
                    timeRange: range,
                    waveformSamples: samples,
                    channelCount: 1,
                    fadeIn: segment.fadeIn,
                    fadeOut: segment.fadeOut,
                    ducked: false,
                    isMuted: false,
                    effects: audioBadges
                )
            )
        }

        if items.isEmpty && totalDuration > 0 {
            let muted = !recipe.keepsClipAudio
            items.append(
                NLEAudioItem(
                    id: "audio:empty",
                    title: "File Audio",
                    timeRange: NLETimeRange(start: 0, end: totalDuration),
                    waveformSamples: [],
                    channelCount: 0,
                    isMuted: muted,
                    statusMessage: muted ? "File audio muted" : "No file audio"
                )
            )
        }

        return items
    }

    private static func sliceWaveform(
        activity: UnifyActivity,
        sourceStart: Double,
        sourceDuration: Double
    ) -> [Float] {
        guard activity.binSeconds > 0, !activity.levels.isEmpty else { return [] }
        let safeStart = sourceStart.isFinite ? max(0, sourceStart) : 0
        let safeDuration = sourceDuration.isFinite ? max(0, sourceDuration) : 0
        let startBin = min(activity.levels.count - 1, max(0, Int(floor(safeStart / activity.binSeconds))))
        let rawEndBin = Int(ceil((safeStart + safeDuration) / activity.binSeconds))
        let endBin = min(activity.levels.count, max(startBin + 1, rawEndBin))
        guard startBin < endBin else { return [] }
        let slice = Array(activity.levels[startBin..<endBin])
        return Self.downsample(slice, maxBins: 96)
    }

    private static func downsample(_ samples: [Float], maxBins: Int) -> [Float] {
        guard samples.count > maxBins, maxBins > 0 else {
            return samples.map { $0.isFinite ? min(1, max(0, $0)) : 0 }
        }
        var result: [Float] = []
        result.reserveCapacity(maxBins)
        let stride = Double(samples.count) / Double(maxBins)
        for idx in 0..<maxBins {
            let lo = Int(floor(Double(idx) * stride))
            let hi = min(samples.count, max(lo + 1, Int(ceil(Double(idx + 1) * stride))))
            var peak: Float = 0
            for pos in lo..<hi {
                let val = samples[pos]
                if val.isFinite, val > peak { peak = val }
            }
            result.append(min(1, max(0, peak)))
        }
        return result
    }

    // MARK: - Music Lane (Soundtrack)

    private static func projectMusicTrack(
        input: UnifyNLEInput,
        totalDuration: Double,
        beatGrid: [Double]?
    ) -> NLEAudioItem? {
        guard let soundtrackURL = input.options.audio.soundtrack, totalDuration > 0 else {
            return nil
        }
        let audio = input.options.audio
        let baseGain = audio.soundtrackVolume.isFinite ? min(1, max(0, audio.soundtrackVolume)) : 0.8
        let audibleSegments = input.plan.segments.filter(\.playsAudio)
        let speechEnvelope = UnifyPlan.speechDuckEnvelope(for: audibleSegments, ducks: audio.duck)
        let ducked: Bool
        if let speechEnvelope {
            ducked = !speechEnvelope.isUnity
        } else {
            ducked = audio.duck && !audibleSegments.isEmpty
        }
        let fadeOut = audio.fadeOutSeconds.isFinite ? min(totalDuration, max(0, audio.fadeOutSeconds)) : 0

        let envelope = Self.musicGainEnvelope(
            totalDuration: totalDuration,
            baseGain: baseGain,
            audibleSegments: ducked && speechEnvelope == nil ? audibleSegments : [],
            speechEnvelope: speechEnvelope,
            fadeOut: fadeOut
        )

        let waveform = Self.syntheticMusicWaveform(
            totalDuration: totalDuration,
            beatGrid: beatGrid,
            baseGain: baseGain
        )

        var badges: [NLEEffectBadge] = []
        if ducked {
            badges.append(
                NLEEffectBadge(
                    id: "unify.music.duck",
                    category: .audio,
                    label: "Ducking",
                    shortCode: "DCK",
                    detail: "Soundtrack lowers automatically under clip audio",
                    targetInspectorSection: "unify.audio",
                    scope: .file
                )
            )
        }
        if input.plan.beatSynced {
            let bpmLabel = input.plan.tempo.map { String(format: "%.0f BPM", $0) } ?? "Beat Sync"
            badges.append(
                NLEEffectBadge(
                    id: "unify.music.beatSync",
                    category: .retime,
                    label: bpmLabel,
                    shortCode: "BPM",
                    detail: "Cuts snapped to soundtrack beats",
                    targetInspectorSection: "unify.audio",
                    scope: .file
                )
            )
        }

        return NLEAudioItem(
            id: "unify.music",
            title: soundtrackURL.lastPathComponent,
            timeRange: NLETimeRange(start: 0, end: totalDuration),
            waveformSamples: waveform,
            channelCount: 1,
            gainEnvelope: envelope,
            fadeIn: 0,
            fadeOut: fadeOut,
            ducked: ducked,
            isMuted: baseGain <= 0.001,
            statusMessage: soundtrackURL.lastPathComponent,
            effects: badges
        )
    }

    private static func musicGainEnvelope(
        totalDuration: Double,
        baseGain: Double,
        audibleSegments: [UnifyPlan.Segment],
        speechEnvelope: SpeechDuckingEnvelope?,
        fadeOut: Double
    ) -> [NLEAudioEnvelopePoint] {
        guard totalDuration > 0 else { return [] }
        var keyTimes: Set<Double> = [0, totalDuration]
        let fadeStart = max(0, totalDuration - fadeOut)
        if fadeOut > 0.01 {
            keyTimes.insert(fadeStart)
        }
        if let speechEnvelope {
            for knot in speechEnvelope.knots {
                keyTimes.insert(min(totalDuration, max(0, knot.timeSeconds)))
            }
            let sortedTimes = keyTimes.sorted()
            return sortedTimes.map { t in
                var gain = baseGain * speechEnvelope.gain(at: t)
                if fadeOut > 0.01, t >= fadeStart {
                    let progress = min(1, max(0, (t - fadeStart) / fadeOut))
                    gain *= (1 - progress)
                }
                return NLEAudioEnvelopePoint(time: t, gainLinear: gain)
            }
        }
        let duckedGain = baseGain * UnifyPlan.musicDuckGain
        let ramp = 0.25
        for seg in audibleSegments {
            let s = min(totalDuration, max(0, seg.start))
            let e = min(totalDuration, max(s, seg.end))
            keyTimes.insert(max(0, s - ramp))
            keyTimes.insert(s)
            keyTimes.insert(e)
            keyTimes.insert(min(totalDuration, e + ramp))
        }
        let sortedTimes = keyTimes.sorted()
        return sortedTimes.map { t in
            let isUnderClip = audibleSegments.contains { t >= $0.start - 1e-6 && t <= $0.end + 1e-6 }
            var gain = isUnderClip ? duckedGain : baseGain
            if fadeOut > 0.01, t >= fadeStart {
                let progress = min(1, max(0, (t - fadeStart) / fadeOut))
                gain *= (1 - progress)
            }
            return NLEAudioEnvelopePoint(time: t, gainLinear: gain)
        }
    }

    private static func syntheticMusicWaveform(
        totalDuration: Double,
        beatGrid: [Double]?,
        baseGain: Double
    ) -> [Float] {
        let count = 120
        guard totalDuration > 0 else { return [] }
        var bins = [Float](repeating: 0, count: count)
        let scale = Float(max(0.18, min(1.0, baseGain)))
        for idx in 0..<count {
            let phase = Double(idx) / Double(count) * 14.0 * .pi
            let base = 0.28 + 0.14 * abs(sin(phase)) + 0.06 * abs(cos(phase * 2.3))
            bins[idx] = Float(base) * scale
        }
        if let beatGrid, !beatGrid.isEmpty {
            for beat in beatGrid where beat >= 0 && beat <= totalDuration {
                let idx = min(count - 1, max(0, Int((beat / totalDuration) * Double(count))))
                bins[idx] = min(1.0, max(bins[idx], 0.72 * scale))
            }
        }
        return bins
    }

    // MARK: - Effect Summary

    private static func deduplicatedEffectSummary(
        videoItems: [NLEVideoItem],
        audioItems: [NLEAudioItem],
        musicItem: NLEAudioItem?
    ) -> [NLEEffectBadge] {
        var seen: Set<String> = []
        var summary: [NLEEffectBadge] = []
        for item in videoItems {
            for badge in item.effects where seen.insert("\(badge.category.rawValue)|\(badge.label)").inserted {
                summary.append(badge)
            }
        }
        for item in audioItems {
            for badge in item.effects where seen.insert("\(badge.category.rawValue)|\(badge.label)").inserted {
                summary.append(badge)
            }
        }
        if let musicItem {
            for badge in musicItem.effects where seen.insert("\(badge.category.rawValue)|\(badge.label)").inserted {
                summary.append(badge)
            }
        }
        return summary
    }
}

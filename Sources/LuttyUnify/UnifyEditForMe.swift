import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation

/// Per-file metadata already held by the app or CLI workspace, passed to `Unify.gatherEditForMeCandidates`.
public struct UnifyEditEvidenceSource: Equatable, Sendable {
    public var mark: MediaMark
    /// Effective star rating (0...5); nil lets the gatherer read camera stars from the still header when needed.
    public var stars: Int?
    public var committedMoments: ClipMoments
    /// Already-resolved moments (kept + in-memory suggestions) when the caller has them.
    public var resolvedMoments: [Moment]?
    /// In-memory Cull analysis when the caller already has it.
    public var cull: CullAnalysis?

    public init(
        mark: MediaMark = .unmarked,
        stars: Int? = nil,
        committedMoments: ClipMoments = ClipMoments(),
        resolvedMoments: [Moment]? = nil,
        cull: CullAnalysis? = nil
    ) {
        self.mark = mark
        self.stars = stars
        self.committedMoments = committedMoments
        self.resolvedMoments = resolvedMoments
        self.cull = cull
    }
}

/// What Lutty already knows about one candidate file for Edit for Me.
/// Every signal is optional so an unanalysed file still takes part with neutral scores.
public struct UnifyEditCandidate: Equatable, Sendable {
    /// A saved or suggested Moment range projected onto the clip's edited timeline (seconds).
    public struct MomentSpan: Equatable, Sendable {
        public var start: Double
        public var end: Double
        /// True when explicitly kept or added by the user; false for detector suggestions.
        public var isSaved: Bool
        public var score: Double
        public var hasFaces: Bool
        public var hasSpeech: Bool

        public init(
            start: Double,
            end: Double,
            isSaved: Bool = true,
            score: Double = 1.0,
            hasFaces: Bool = false,
            hasSpeech: Bool = false
        ) {
            self.start = start
            self.end = end
            self.isSaved = isSaved
            self.score = score
            self.hasFaces = hasFaces
            self.hasSpeech = hasSpeech
        }
    }

    /// Per-bin clip quality track (seconds per bin, 0...1 values) from cached Moment or Stabilisation analysis.
    public struct ClipQualityTrack: Equatable, Sendable {
        public var binSeconds: Double
        /// Camera shake / instability per bin in 0...1 (higher = shakier).
        public var shake: [Float]
        /// Face presence per bin in 0...1.
        public var faces: [Float]
        /// Subject interest / motion per bin in 0...1.
        public var interest: [Float]

        public init(binSeconds: Double, shake: [Float] = [], faces: [Float] = [], interest: [Float] = []) {
            self.binSeconds = binSeconds
            self.shake = shake
            self.faces = faces
            self.interest = interest
        }
    }

    public var item: UnifyItem
    public var mark: MediaMark
    public var stars: Int
    public var cull: CullAnalysis?
    public var duplicateGroup: String?
    public var moments: [MomentSpan]
    /// Detected internal hard-cut timestamps on the clip's edited timeline (seconds).
    public var shotCuts: [Double]
    public var clipQuality: ClipQualityTrack?
    /// Whole-clip camera shake in 0...1 when known.
    public var shakeScore: Double?

    public init(
        item: UnifyItem,
        mark: MediaMark = .unmarked,
        stars: Int = 0,
        cull: CullAnalysis? = nil,
        duplicateGroup: String? = nil,
        moments: [MomentSpan] = [],
        shotCuts: [Double] = [],
        clipQuality: ClipQualityTrack? = nil,
        shakeScore: Double? = nil
    ) {
        self.item = item
        self.mark = mark
        self.stars = min(5, max(0, mark == .pick ? 5 : stars))
        self.cull = cull
        self.duplicateGroup = duplicateGroup
        self.moments = moments
        self.shotCuts = shotCuts
        self.clipQuality = clipQuality
        self.shakeScore = shakeScore
    }
}

/// A pinned shot whose file, range and relative order among kept shots survive future Edit for Me runs.
public struct UnifyKeptShot: Codable, Equatable, Sendable {
    public var url: URL
    public var sourceStart: Double?
    public var duration: Double
    public var reason: String?

    public init(url: URL, sourceStart: Double? = nil, duration: Double, reason: String? = nil) {
        self.url = URL(fileURLWithPath: url.standardizedFileURL.path)
        self.sourceStart = sourceStart
        self.duration = duration
        self.reason = reason
    }
}

/// Small, self-contained input to `Unify.editForMe(_:)`.
public struct UnifyEditForMeInput: Equatable, Sendable {
    public var candidates: [UnifyEditCandidate]
    public var options: UnifyOptions
    public var soundtrack: UnifySoundtrack?
    /// Pinned shots in their preserved relative order. When empty, kept entries from `options.shots` are used.
    public var kept: [UnifyKeptShot]
    /// Desired total length in seconds. Defaults to `options.recipe.targetSeconds ?? UnifyOptions.shortReelSeconds`.
    public var targetSeconds: Double?

    public init(
        candidates: [UnifyEditCandidate],
        options: UnifyOptions,
        soundtrack: UnifySoundtrack? = nil,
        kept: [UnifyKeptShot] = [],
        targetSeconds: Double? = nil
    ) {
        self.candidates = candidates
        self.options = options
        self.soundtrack = soundtrack
        self.kept = kept
        self.targetSeconds = targetSeconds
    }
}

/// Resulting ordinary Reel commit, ordered items, plan, and any plain-English notice from `Unify.editForMe(_:)`.
public struct UnifyEditForMeResult: Equatable, Sendable {
    public var commit: UnifyCommit
    public var items: [UnifyItem]
    public var plan: UnifyPlan
    public var notice: String?
    public var keptPaths: [String]
}

public extension Unify {
    /// Build a first cut from `input` using only signals Lutty already knows.
    /// Pure and deterministic: the same input always gives the same cut.
    static func editForMe(_ input: UnifyEditForMeInput) throws -> UnifyEditForMeResult {
        try UnifyEditForMeEngine(input: input).run()
    }

    /// Gather already-known signals (marks, stars, Moments, cached Cull/Stabilisation/Shot analyses) for `items`.
    /// Read-only: never downloads models, touches the network, or decodes unanalysed videos.
    static func gatherEditForMeCandidates(
        items: [UnifyItem],
        grades: [Grade],
        evidence: [String: UnifyEditEvidenceSource] = [:]
    ) async throws -> [UnifyEditCandidate] {
        try Task.checkCancellation()
        guard !items.isEmpty else { return [] }

        let urls = items.map(\.url)
        var cullByPath: [String: CullAnalysis] = [:]
        var missingCullURLs: [URL] = []
        var profileByPath: [String: InputProfile] = [:]
        for (index, item) in items.enumerated() {
            let key = item.url.standardizedFileURL.path
            if index < grades.count { profileByPath[key] = grades[index].input }
            if let existing = evidence[key]?.cull, !existing.analysisFailed {
                cullByPath[key] = existing
            } else {
                missingCullURLs.append(item.url)
            }
        }
        if !missingCullURLs.isEmpty {
            let profiles = profileByPath
            let cached = (try? await CullAnalyzer().cachedAnalyses(for: missingCullURLs) { url in
                profiles[url.standardizedFileURL.path]
            }) ?? [:]
            for (url, analysis) in cached where !analysis.analysisFailed {
                cullByPath[url.standardizedFileURL.path] = analysis
            }
        }
        try Task.checkCancellation()

        // Group near duplicates using cached feature prints (pure, deterministic).
        var analysesByURL: [URL: CullAnalysis] = [:]
        for url in urls {
            if let analysis = cullByPath[url.standardizedFileURL.path] {
                analysesByURL[url] = analysis
            }
        }
        let groups = CullGrouper.group(urls: urls, analyses: analysesByURL, sensitivity: .normal)
        var groupByPath: [String: String] = [:]
        for group in groups {
            for member in group.members {
                groupByPath[member.standardizedFileURL.path] = group.id
            }
        }

        var candidates: [UnifyEditCandidate] = []
        candidates.reserveCapacity(items.count)

        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            let key = item.url.standardizedFileURL.path
            let source = evidence[key]
            let grade = index < grades.count ? grades[index] : Grade()

            let cameraStars: Int
            if let supplied = source?.stars {
                cameraStars = supplied
            } else if item.kind == .photo {
                cameraStars = CameraFactsReader.read(item.url)?.stars ?? 0
            } else {
                cameraStars = 0
            }
            let effectiveMark: MediaMark
            if let suppliedMark = source?.mark {
                effectiveMark = suppliedMark == .unmarked && cameraStars >= 5 && source?.stars == nil
                    ? .pick
                    : suppliedMark
            } else {
                effectiveMark = MediaMark(chosen: nil, cameraStars: cameraStars)
            }
            let effectiveStars = source?.stars ?? effectiveMark.stars(camera: cameraStars)

            var momentSpans: [UnifyEditCandidate.MomentSpan] = []
            var shotCuts: [Double] = []
            var clipQuality: UnifyEditCandidate.ClipQualityTrack?
            var shakeScore: Double?

            if item.kind == .clip, let clipDuration = item.duration, clipDuration.isFinite, clipDuration > 0 {
                let committed = source?.committedMoments ?? ClipMoments()
                let cachedMomentResult = MomentAnalyzer.cachedResult(
                    for: item.url,
                    committed: committed,
                    timeline: grade.timeline,
                    inputProfile: grade.input
                )
                let moments: [Moment]
                if let resolved = source?.resolvedMoments {
                    moments = resolved
                } else if let cached = cachedMomentResult {
                    moments = ClipMoments.resolve(committed: committed, suggested: cached.suggested)
                } else {
                    moments = committed.moments
                }
                momentSpans = Self.projectMoments(moments, timeline: grade.timeline, duration: clipDuration)

                var shakeBins: [Float] = []
                var faceBins: [Float] = []
                var interestBins: [Float] = []
                var binDuration = 0.5

                if let visual = cachedMomentResult?.signals.visual, visual.binDuration > 0 {
                    binDuration = visual.binDuration
                    shakeBins = visual.cameraInstability
                    faceBins = visual.facePresence
                    interestBins = zip(visual.subjectMotion, visual.saliency).map { max($0, $1) }
                }

                if let track = await StabilisationAnalyzer.shared.cachedTrack(for: item.url) {
                    let stabShake = Self.stabilisationShakeBins(track: track, duration: clipDuration, binSeconds: binDuration)
                    if shakeBins.isEmpty {
                        shakeBins = stabShake
                    } else if !stabShake.isEmpty {
                        let count = min(shakeBins.count, stabShake.count)
                        for idx in 0..<count {
                            shakeBins[idx] = max(shakeBins[idx], stabShake[idx])
                        }
                    }
                    for cutIndex in track.sceneCuts where track.frameTimestamps.indices.contains(cutIndex) {
                        let t = track.frameTimestamps[cutIndex].seconds
                        if t > 0.25 && t < clipDuration - 0.25 { shotCuts.append(t) }
                    }
                }

                if let detected = ShotDetection.cached(item.url) {
                    for boundary in detected.boundaries {
                        let t = boundary.sourceTime.seconds
                        if t.isFinite && t > 0.25 && t < clipDuration - 0.25 {
                            shotCuts.append(t)
                        }
                    }
                }
                shotCuts = Self.deduplicatedCuts(shotCuts)

                if !shakeBins.isEmpty || !faceBins.isEmpty || !interestBins.isEmpty {
                    clipQuality = UnifyEditCandidate.ClipQualityTrack(
                        binSeconds: binDuration,
                        shake: shakeBins,
                        faces: faceBins,
                        interest: interestBins
                    )
                }
                if !shakeBins.isEmpty {
                    let finite = shakeBins.filter(\.isFinite)
                    if !finite.isEmpty {
                        shakeScore = Double(finite.reduce(0, +)) / Double(finite.count)
                    }
                }
            }

            candidates.append(UnifyEditCandidate(
                item: item,
                mark: effectiveMark,
                stars: effectiveStars,
                cull: cullByPath[key],
                duplicateGroup: groupByPath[key],
                moments: momentSpans,
                shotCuts: shotCuts,
                clipQuality: clipQuality,
                shakeScore: shakeScore
            ))
        }
        return candidates
    }

    private static func projectMoments(_ moments: [Moment], timeline: TimelineEdits, duration: Double)
        -> [UnifyEditCandidate.MomentSpan] {
        let isIdentity = timeline == TimelineEdits()
        let sourceDuration = CMTime(seconds: duration, preferredTimescale: 600)
        var spans: [UnifyEditCandidate.MomentSpan] = []
        for moment in moments where moment.state != .dismissed {
            let isSaved = moment.state == .kept
            let hasFaces = moment.reasons.contains(.faces)
            let hasSpeech = moment.reasons.contains(.speech) || moment.reasons.contains(.laughter)
            if isIdentity {
                let start = max(0, min(duration, moment.sourceStart.seconds))
                let end = max(start, min(duration, moment.sourceEnd.seconds))
                if end - start >= 0.4 {
                    spans.append(.init(start: start, end: end, isSaved: isSaved, score: moment.score,
                                       hasFaces: hasFaces, hasSpeech: hasSpeech))
                }
            } else if let projection = try? moment.projection(timeline: timeline, sourceDuration: sourceDuration) {
                for fragment in projection.fragments {
                    let start = max(0, min(duration, fragment.lowerBound.seconds))
                    let end = max(start, min(duration, fragment.upperBound.seconds))
                    if end - start >= 0.4 {
                        spans.append(.init(start: start, end: end, isSaved: isSaved, score: moment.score,
                                           hasFaces: hasFaces, hasSpeech: hasSpeech))
                    }
                }
            }
        }
        return spans.sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.end < rhs.end
        }
    }

    /// High-frequency camera jitter per bin from a cached `StabilisationMotionTrack`, normalised to `0...1`.
    /// Uses second differences so steady pans do not read as camera shake.
    private static func stabilisationShakeBins(track: StabilisationMotionTrack, duration: Double, binSeconds: Double) -> [Float] {
        guard track.deltas.count >= 3, track.frameTimestamps.count == track.deltas.count,
              duration.isFinite, duration > 0, binSeconds > 0 else { return [] }
        let diagonal = max(1.0, hypot(Double(track.sourceDimensions.width), Double(track.sourceDimensions.height)))
        let binCount = max(1, Int((duration / binSeconds).rounded(.up)))
        var sums = [Double](repeating: 0, count: binCount)
        var counts = [Int](repeating: 0, count: binCount)

        for idx in 1..<track.deltas.count {
            let prev = track.deltas[idx - 1]
            let curr = track.deltas[idx]
            if prev.isSceneCut || curr.isSceneCut { continue }
            let ddx = curr.dx - prev.dx
            let ddy = curr.dy - prev.dy
            let transJitter = hypot(ddx, ddy) / diagonal
            let rotJitter = abs(curr.dAngle - prev.dAngle)
            // ~1.5% diagonal frame-to-frame acceleration or ~1.5° jitter saturates near 1.0.
            let raw = min(1.0, max(0.0, transJitter / 0.015 + rotJitter / 0.026))
            let time = track.frameTimestamps[idx].seconds
            guard time.isFinite, time >= 0 else { continue }
            let bin = min(binCount - 1, Int(time / binSeconds))
            sums[bin] += raw
            counts[bin] += 1
        }
        return zip(sums, counts).map { $1 > 0 ? Float(min(1.0, $0 / Double($1))) : 0 }
    }

    private static func deduplicatedCuts(_ raw: [Double]) -> [Double] {
        var result: [Double] = []
        for time in raw.sorted() {
            if let last = result.last, abs(time - last) < 0.35 { continue }
            result.append(time)
        }
        return result
    }
}

// MARK: - Pure Deterministic Edit for Me Engine

private struct UnifyEditForMeEngine {
    static let severeShakeThreshold = 0.72
    static let steadyShakeThreshold = 0.25
    static let sharpThreshold: Float = 0.60
    static let wideAspectThreshold = 1.20
    static let establishingMaxFaceArea = 0.08
    static let neutralBaseQuality = 0.50

    let input: UnifyEditForMeInput
    let recipe: UnifyRecipe

    init(input: UnifyEditForMeInput) {
        self.input = input
        self.recipe = input.options.recipe
    }

    private enum WindowOrigin {
        case photo
        case savedMoment
        case bestPart
        case fullClip
    }

    private struct EvaluatedCandidate {
        let candidate: UnifyEditCandidate
        let inputIndex: Int
        let path: String
        let effectiveGroup: String?
        let baseRange: ClosedRange<Double>?
        let chosenStart: Double?
        let nominalDuration: Double
        let minDuration: Double
        let maxDuration: Double
        let windowOrigin: WindowOrigin
        let windowShake: Double
        let windowHasFaces: Bool
        let score: Double
        let isEstablishing: Bool
        let isWide: Bool
        let isSharp: Bool
        let isSteady: Bool
        let hasFaces: Bool
        let hasSavedMoment: Bool
        var beatDuplicates: Bool = false
    }

    private struct PlacedShot {
        let item: UnifyItem
        let path: String
        let isKept: Bool
        let evaluated: EvaluatedCandidate?
        let keptShot: UnifyKeptShot?
        var sourceStart: Double?
        var duration: Double
        var minDuration: Double
        var maxDuration: Double
        var nominalDuration: Double
        var roleTag: String?
    }

    func run() throws -> UnifyEditForMeResult {
        try input.options.validate()
        guard !input.candidates.isEmpty else {
            throw LuttyError.message("Add at least one photo or video to make a reel.")
        }

        let target = resolvedTargetSeconds()

        // Deduplicate input candidates by standardized path, preserving first occurrence order.
        var uniqueCandidates: [(index: Int, path: String, candidate: UnifyEditCandidate)] = []
        var candidateByPath: [String: (index: Int, candidate: UnifyEditCandidate)] = [:]
        for (idx, candidate) in input.candidates.enumerated() {
            let path = candidate.item.url.standardizedFileURL.path
            guard candidateByPath[path] == nil else { continue }
            uniqueCandidates.append((idx, path, candidate))
            candidateByPath[path] = (idx, candidate)
        }

        // Resolve kept shots in their preserved relative order.
        let resolvedKept = resolveKeptShots(uniqueCandidates: uniqueCandidates, candidateByPath: candidateByPath)
        let keptPathSet = Set(resolvedKept.map(\.path))

        // Build near-duplicate groups from explicit duplicateGroup labels and cached Cull feature prints.
        let groupByPath = resolveDuplicateGroups(uniqueCandidates: uniqueCandidates)
        let keptDuplicateGroups = Set(keptPathSet.compactMap { groupByPath[$0] })

        // Filter and evaluate non-kept candidates.
        var evaluated: [EvaluatedCandidate] = []
        for entry in uniqueCandidates where !keptPathSet.contains(entry.path) {
            if let group = groupByPath[entry.path], keptDuplicateGroups.contains(group) {
                continue
            }
            if let scored = try evaluate(entry.candidate, inputIndex: entry.index, path: entry.path, group: groupByPath[entry.path]) {
                evaluated.append(scored)
            }
        }

        // Collapse near-duplicate groups to their single highest-scoring member.
        let deduplicated = collapseDuplicates(evaluated)

        guard !resolvedKept.isEmpty || !deduplicated.isEmpty else {
            throw LuttyError.message("None of these files can be used for Edit for Me. Clear rejects or keep a shot to include it.")
        }

        // Check whether kept shots alone already exceed the target length.
        let frameSeconds = 1.0 / Double(max(1, input.options.fps))
        var notice: String?
        var placed: [PlacedShot]

        if !resolvedKept.isEmpty {
            let keptTotal = totalDuration(of: resolvedKept.map(\.duration))
            if keptTotal > target + frameSeconds {
                placed = resolvedKept
                notice = "Kept shots alone are \(UnifyPlanner.seconds(keptTotal)), longer than the \(UnifyPlanner.seconds(target)) target. All kept shots were kept."
            } else {
                placed = selectAndOrder(kept: resolvedKept, pool: deduplicated, target: target)
            }
        } else {
            placed = selectAndOrder(kept: [], pool: deduplicated, target: target)
        }

        // Fit non-kept durations to the target length using UnifyPlanner's exact transition/card accounting.
        if notice == nil {
            notice = fitDurations(&placed, target: target, frameSeconds: frameSeconds)
        }

        // Re-centre non-kept clip windows if fitting changed their duration, keeping them inside baseRange.
        for idx in placed.indices where !placed[idx].isKept && placed[idx].item.kind == .clip {
            guard let ev = placed[idx].evaluated, let range = ev.baseRange else { continue }
            let dur = placed[idx].duration
            let available = range.upperBound - range.lowerBound
            if dur >= available - 1e-9 {
                placed[idx].sourceStart = range.lowerBound
                placed[idx].duration = available
            } else {
                let oldCenter = (ev.chosenStart ?? range.lowerBound) + ev.nominalDuration / 2
                let clampedStart = min(max(range.lowerBound, oldCenter - dur / 2), range.upperBound - dur)
                placed[idx].sourceStart = clampedStart
            }
        }

        // Assign opening / ending roles and concise plain-English reasons.
        assignRoles(&placed)
        var nextOptions = input.options
        nextOptions.order = .given
        nextOptions.draft = false
        var shotsDict: [String: UnifyShotSettings] = [:]
        var chosenItems: [UnifyItem] = []
        var keptPaths: [String] = []

        for shot in placed {
            let reason = buildReason(for: shot)
            let start = shot.item.kind == .clip ? shot.sourceStart : nil
            shotsDict[shot.path] = UnifyShotSettings(
                kept: shot.isKept,
                sourceStart: start,
                duration: shot.duration,
                reason: reason
            )
            chosenItems.append(shot.item)
            if shot.isKept { keptPaths.append(shot.path) }
        }
        nextOptions.shots = shotsDict

        let commit = UnifyCommit(files: chosenItems.map(\.url), options: nextOptions)
        var planOptions = nextOptions
        planOptions.draft = input.options.draft
        var plan = try Unify.plan(items: chosenItems, options: planOptions, soundtrack: input.soundtrack)

        // Update notice with final frame-rounded plan duration when material fell short.
        if let currentNotice = notice, currentNotice.hasPrefix("There isn’t enough material") {
            let exactNotice = "There isn’t enough material to fill \(UnifyPlanner.seconds(target)), so this reel is \(UnifyPlanner.seconds(plan.duration)) long."
            notice = exactNotice
        }
        if let notice {
            plan.warnings.removeAll { $0.hasPrefix("The target length of ") }
            if !plan.warnings.contains(notice) {
                plan.warnings.insert(notice, at: 0)
            }
        }

        return UnifyEditForMeResult(
            commit: commit,
            items: chosenItems,
            plan: plan,
            notice: notice,
            keptPaths: keptPaths
        )
    }

    // MARK: - Target & Kept Resolution

    private func resolvedTargetSeconds() -> Double {
        let raw = input.targetSeconds ?? recipe.targetSeconds ?? UnifyOptions.shortReelSeconds
        let bounds = UnifyOptions.targetSecondsRange
        return raw.isFinite ? min(bounds.upperBound, max(bounds.lowerBound, raw)) : UnifyOptions.shortReelSeconds
    }

    private func resolveKeptShots(
        uniqueCandidates: [(index: Int, path: String, candidate: UnifyEditCandidate)],
        candidateByPath: [String: (index: Int, candidate: UnifyEditCandidate)]
    ) -> [PlacedShot] {
        var specs: [UnifyKeptShot] = input.kept
        if specs.isEmpty {
            // Fall back to kept shots recorded in options.shots, in candidate order.
            for entry in uniqueCandidates {
                guard let shot = input.options.shots[entry.path], shot.kept else { continue }
                let fallbackDuration: Double = if entry.candidate.item.kind == .clip {
                    min(entry.candidate.item.duration ?? recipe.maxClipSeconds, recipe.maxClipSeconds)
                } else {
                    recipe.photoSeconds
                }
                specs.append(UnifyKeptShot(
                    url: entry.candidate.item.url,
                    sourceStart: shot.sourceStart,
                    duration: shot.duration ?? fallbackDuration,
                    reason: shot.reason
                ))
            }
        }

        var seen: Set<String> = []
        var result: [PlacedShot] = []
        for spec in specs {
            let path = spec.url.standardizedFileURL.path
            guard seen.insert(path).inserted, let found = candidateByPath[path] else { continue }
            let item = found.candidate.item
            var start = spec.sourceStart
            var duration = spec.duration.isFinite ? max(0.1, spec.duration) : recipe.photoSeconds
            if item.kind == .clip, let clipDuration = item.duration, clipDuration.isFinite, clipDuration > 0 {
                let clampedStart = min(max(0, start ?? 0), max(0, clipDuration - 0.1))
                start = clampedStart
                duration = min(duration, max(0.1, clipDuration - clampedStart))
            } else {
                start = nil
                duration = min(duration, UnifyOptions.photoSecondsRange.upperBound)
            }
            let clampedSpec = UnifyKeptShot(url: item.url, sourceStart: start, duration: duration, reason: spec.reason)
            result.append(PlacedShot(
                item: item,
                path: path,
                isKept: true,
                evaluated: nil,
                keptShot: clampedSpec,
                sourceStart: start,
                duration: duration,
                minDuration: duration,
                maxDuration: duration,
                nominalDuration: duration,
                roleTag: nil
            ))
        }
        return result
    }

    // MARK: - Duplicate Detection

    private func resolveDuplicateGroups(
        uniqueCandidates: [(index: Int, path: String, candidate: UnifyEditCandidate)]
    ) -> [String: String] {
        var map: [String: String] = [:]
        var ungroupedURLs: [URL] = []
        var analyses: [URL: CullAnalysis] = [:]

        for entry in uniqueCandidates {
            if let explicit = entry.candidate.duplicateGroup, !explicit.isEmpty {
                map[entry.path] = "explicit:\(explicit)"
            } else if let cull = entry.candidate.cull, !cull.analysisFailed, cull.featurePrintData != nil {
                ungroupedURLs.append(entry.candidate.item.url)
                analyses[entry.candidate.item.url] = cull
            }
        }

        if ungroupedURLs.count >= 2 {
            let clusters = CullGrouper.group(urls: ungroupedURLs, analyses: analyses, sensitivity: .normal)
            for cluster in clusters {
                for member in cluster.members {
                    let path = member.standardizedFileURL.path
                    if map[path] == nil {
                        map[path] = "cull:\(cluster.id)"
                    }
                }
            }
        }
        return map
    }

    private func areNearDuplicates(_ a: PlacedShot, _ b: PlacedShot) -> Bool {
        if a.path == b.path { return true }
        let groupA = a.evaluated?.effectiveGroup
        let groupB = b.evaluated?.effectiveGroup
        if let groupA, let groupB, groupA == groupB { return true }

        let cullA = a.evaluated?.candidate.cull
        let cullB = b.evaluated?.candidate.cull
        if let fpA = cullA?.featurePrintData, let fpB = cullB?.featurePrintData,
           cullA?.analysisFailed != true, cullB?.analysisFailed != true,
           let dist = CullGrouper.visionFeatureDistance(fpA, fpB),
           dist <= CullSensitivity.loose.distanceThreshold {
            return true
        }
        return false
    }

    // MARK: - Candidate Filtering, Clip Windowing & Scoring

    private func evaluate(
        _ candidate: UnifyEditCandidate,
        inputIndex: Int,
        path: String,
        group: String?
    ) throws -> EvaluatedCandidate? {
        // Rejects always stay out.
        guard candidate.mark != .reject else { return nil }

        let cull = (candidate.cull?.analysisFailed == false) ? candidate.cull : nil
        // Blurry or utility pictures stay out.
        if let cull, cull.isBlurry || cull.isUtility == true { return nil }

        let item = candidate.item
        let baseRange = try UnifyPlanner.trimmedRange(item, trim: input.options.trim)

        let chosenStart: Double?
        let nominalDuration: Double
        let minDuration: Double
        let maxDuration: Double
        let windowOrigin: WindowOrigin
        let windowShake: Double
        let windowHasFaces: Bool
        let hasSavedMoment: Bool

        if item.kind == .clip, let range = baseRange {
            let available = range.upperBound - range.lowerBound
            guard available >= 0.4 else { return nil }
            let desired = optionsClipCap(available: available)
            let picked = pickBestClipWindow(candidate: candidate, range: range, desired: desired)

            // Leave out clips whose best playable part is severely shaky (unless it is a saved Moment).
            if picked.shake >= Self.severeShakeThreshold && picked.origin != .savedMoment {
                return nil
            }

            chosenStart = picked.start
            nominalDuration = picked.duration
            minDuration = min(available, min(picked.duration, UnifyPlanner.minimumFittedClip))
            let comfortableCap = input.options.fullClips
                ? available
                : min(available, max(picked.duration, recipe.maxClipSeconds * 1.5))
            maxDuration = max(nominalDuration, comfortableCap)
            windowOrigin = picked.origin
            windowShake = picked.shake
            windowHasFaces = picked.hasFaces
            hasSavedMoment = picked.origin == .savedMoment
        } else {
            let base = recipe.photoSeconds
            chosenStart = nil
            nominalDuration = base
            minDuration = min(base, UnifyPlanner.minimumFittedPhoto)
            maxDuration = min(UnifyOptions.photoSecondsRange.upperBound, max(base * 1.5, base + 1.5))
            windowOrigin = .photo
            windowShake = 0
            windowHasFaces = false
            hasSavedMoment = false
        }

        // Compute deterministic quality score (unanalysed files start at neutral 0.50).
        var score: Double
        if let cull {
            score = Double(cull.compositeScore)
            if cull.sharpnessScore >= Self.sharpThreshold { score += 0.08 }
            if cull.isOverexposed || cull.isUnderexposed { score -= 0.12 }
            if cull.eyesClosed { score -= 0.20 }
        } else {
            score = Self.neutralBaseQuality
        }

        // Stars / picks preference.
        switch candidate.stars {
        case 5: score += 0.35
        case 4: score += 0.22
        case 3: score += 0.12
        case 2: score += 0.05
        case 1: score += 0.02
        default: break
        }

        // Saved / suggested Moments preference.
        if hasSavedMoment {
            score += 0.28
        } else if candidate.moments.contains(where: { !$0.isSaved }) {
            score += 0.10
        }

        // Faces preference (with open eyes).
        let cullHasGoodFace = (cull?.faces.isEmpty == false) && (cull?.eyesClosed != true)
        let hasFaces = cullHasGoodFace || windowHasFaces
        if hasFaces { score += 0.14 }

        // Shake penalty for clips.
        score -= 0.30 * min(1.0, max(0.0, windowShake))

        // Small preference for items the person already edited.
        if item.hasEdits { score += 0.05 }

        let aspect = item.height > 0 ? Double(item.width) / Double(item.height) : 1.0
        let isWide = aspect >= Self.wideAspectThreshold
        let maxFaceArea = cull?.faces.map { Double($0.area) }.max() ?? 0
        let isEstablishing = (isWide && maxFaceArea < Self.establishingMaxFaceArea)
            || (!hasFaces && maxFaceArea < 0.04)
        let isSharp = (cull?.sharpnessScore ?? 0) >= Self.sharpThreshold && cull?.isBlurry != true
        let isSteady = item.kind == .clip
            && (candidate.clipQuality?.shake.isEmpty == false || candidate.shakeScore != nil)
            && windowShake < Self.steadyShakeThreshold

        return EvaluatedCandidate(
            candidate: candidate,
            inputIndex: inputIndex,
            path: path,
            effectiveGroup: group,
            baseRange: baseRange,
            chosenStart: chosenStart,
            nominalDuration: nominalDuration,
            minDuration: minDuration,
            maxDuration: maxDuration,
            windowOrigin: windowOrigin,
            windowShake: windowShake,
            windowHasFaces: windowHasFaces,
            score: score,
            isEstablishing: isEstablishing,
            isWide: isWide,
            isSharp: isSharp,
            isSteady: isSteady,
            hasFaces: hasFaces,
            hasSavedMoment: hasSavedMoment
        )
    }

    private func optionsClipCap(available: Double) -> Double {
        input.options.fullClips ? available : min(available, recipe.maxClipSeconds)
    }

    private struct PickedWindow {
        let start: Double
        let duration: Double
        let origin: WindowOrigin
        let shake: Double
        let hasFaces: Bool
    }

    private func pickBestClipWindow(
        candidate: UnifyEditCandidate,
        range: ClosedRange<Double>,
        desired: Double
    ) -> PickedWindow {
        let available = range.upperBound - range.lowerBound
        let track = candidate.clipQuality
        let activity = candidate.item.activity

        func meanBin(_ values: [Float], binSeconds: Double, start: Double, end: Double) -> Double? {
            guard !values.isEmpty, binSeconds > 0, end > start else { return nil }
            let lo = max(0, Int(floor(start / binSeconds)))
            let hi = min(values.count, max(lo + 1, Int(ceil(end / binSeconds))))
            guard lo < hi else { return nil }
            var sum = 0.0
            var count = 0
            for idx in lo..<hi where values[idx].isFinite {
                sum += Double(values[idx])
                count += 1
            }
            return count > 0 ? sum / Double(count) : nil
        }

        func shake(in start: Double, _ end: Double) -> Double {
            if let track, let measured = meanBin(track.shake, binSeconds: track.binSeconds, start: start, end: end) {
                return measured
            }
            return candidate.shakeScore ?? 0.0
        }

        func faces(in start: Double, _ end: Double) -> Double {
            if let track, let measured = meanBin(track.faces, binSeconds: track.binSeconds, start: start, end: end) {
                return measured
            }
            return 0.0
        }

        func interest(in start: Double, _ end: Double) -> Double {
            if let track, let measured = meanBin(track.interest, binSeconds: track.binSeconds, start: start, end: end) {
                return measured
            }
            return 0.0
        }

        func audioLevel(in start: Double, _ end: Double) -> Double {
            guard let activity, activity.binSeconds > 0, !activity.levels.isEmpty else { return 0 }
            let peak = Double(activity.levels.max() ?? 0)
            guard peak > 1e-6 else { return 0 }
            let mean = meanBin(activity.levels, binSeconds: activity.binSeconds, start: start, end: end) ?? 0
            return min(1.0, mean / peak)
        }

        func suggestedOverlap(in start: Double, _ end: Double) -> (overlap: Double, hasFaces: Bool) {
            let length = end - start
            guard length > 0 else { return (0, false) }
            var best = 0.0
            var hasFaces = false
            for moment in candidate.moments where !moment.isSaved {
                let ov = max(0, min(end, moment.end) - max(start, moment.start)) / length
                if ov > best { best = ov }
                if ov > 0.25 && moment.hasFaces { hasFaces = true }
            }
            return (best, hasFaces)
        }

        // 1. Saved Moments win when present inside the trimmed clip range.
        let savedSpans = candidate.moments.filter(\.isSaved).compactMap { span -> (start: Double, end: Double, span: UnifyEditCandidate.MomentSpan)? in
            let lo = max(range.lowerBound, span.start)
            let hi = min(range.upperBound, span.end)
            guard hi - lo >= 0.5 else { return nil }
            return (lo, hi, span)
        }
        if !savedSpans.isEmpty {
            let bestSaved = savedSpans.max { lhs, rhs in
                let scoreL = lhs.span.score + (lhs.span.hasFaces ? 0.15 : 0) + (lhs.span.hasSpeech ? 0.10 : 0) - shake(in: lhs.start, lhs.end) * 0.4
                let scoreR = rhs.span.score + (rhs.span.hasFaces ? 0.15 : 0) + (rhs.span.hasSpeech ? 0.10 : 0) - shake(in: rhs.start, rhs.end) * 0.4
                if abs(scoreL - scoreR) > 1e-9 { return scoreL < scoreR }
                return lhs.start > rhs.start // prefer earlier on ties
            }!
            let spanLen = bestSaved.end - bestSaved.start
            let chosenLen = min(spanLen, desired)
            let start = bestSaved.start + (spanLen - chosenLen) / 2
            let end = start + chosenLen
            let sh = shake(in: start, end)
            let fc = bestSaved.span.hasFaces || faces(in: start, end) >= 0.35
            return PickedWindow(start: start, duration: chosenLen, origin: .savedMoment, shake: sh, hasFaces: fc)
        }

        // 2. Partition into complete shots when internal shot cuts were detected.
        var subSpans: [ClosedRange<Double>] = []
        let validCuts = candidate.shotCuts.filter { $0 > range.lowerBound + 0.5 && $0 < range.upperBound - 0.5 }.sorted()
        if !validCuts.isEmpty {
            var cursor = range.lowerBound
            for cut in validCuts {
                if cut - cursor >= min(1.5, available) { subSpans.append(cursor...cut) }
                cursor = cut
            }
            if range.upperBound - cursor >= min(1.5, available) { subSpans.append(cursor...range.upperBound) }
        }
        if subSpans.isEmpty { subSpans = [range] }

        // 3. Score sliding windows across candidate sub-spans when we have quality/moment/cut signals.
        let hasRichSignals = (track != nil) || !candidate.moments.isEmpty || !validCuts.isEmpty
        if !hasRichSignals {
            let start: Double
            if desired >= available - 1e-9 {
                start = range.lowerBound
            } else if let activity, activity.soundRange != nil {
                start = activity.loudestWindow(length: desired, in: range)
            } else {
                start = range.lowerBound + (available - desired) / 2
            }
            let end = min(range.upperBound, start + desired)
            let origin: WindowOrigin = (end - start) < available - 0.5 ? .bestPart : .fullClip
            return PickedWindow(start: start, duration: end - start, origin: origin,
                                shake: candidate.shakeScore ?? 0, hasFaces: false)
        }

        var bestStart = range.lowerBound
        var bestLength = min(available, desired)
        var bestScore = -Double.infinity
        var bestShake = 0.0
        var bestFaces = false

        let step = 0.25
        for span in subSpans {
            let spanLen = span.upperBound - span.lowerBound
            let winLen = min(spanLen, desired)
            var t = span.lowerBound
            let limit = span.upperBound - winLen
            while t <= limit + 1e-9 {
                let start = min(t, limit)
                let end = start + winLen
                let sh = shake(in: start, end)
                let fc = faces(in: start, end)
                let intr = interest(in: start, end)
                let aud = audioLevel(in: start, end)
                let sug = suggestedOverlap(in: start, end)
                let score = 0.35 * intr + 0.25 * fc + 0.20 * sug.overlap + 0.10 * aud - 0.55 * sh
                if score > bestScore + 1e-9 {
                    bestScore = score
                    bestStart = start
                    bestLength = winLen
                    bestShake = sh
                    bestFaces = fc >= 0.35 || sug.hasFaces
                }
                if limit - start <= 1e-9 { break }
                t += step
            }
        }

        let origin: WindowOrigin = bestLength < available - 0.5 ? .bestPart : .fullClip
        return PickedWindow(start: bestStart, duration: bestLength, origin: origin,
                            shake: bestShake, hasFaces: bestFaces)
    }

    private func collapseDuplicates(_ list: [EvaluatedCandidate]) -> [EvaluatedCandidate] {
        var byGroup: [String: [EvaluatedCandidate]] = [:]
        var ungrouped: [EvaluatedCandidate] = []
        for entry in list {
            if let group = entry.effectiveGroup {
                byGroup[group, default: []].append(entry)
            } else {
                ungrouped.append(entry)
            }
        }
        var winners = ungrouped
        for key in byGroup.keys.sorted() {
            guard let members = byGroup[key], !members.isEmpty else { continue }
            var best = members.sorted(by: ranksBefore)[0]
            if members.count > 1 { best.beatDuplicates = true }
            winners.append(best)
        }
        return winners.sorted(by: ranksBefore)
    }

    private func ranksBefore(_ lhs: EvaluatedCandidate, _ rhs: EvaluatedCandidate) -> Bool {
        if abs(lhs.score - rhs.score) > 1e-9 { return lhs.score > rhs.score }
        if lhs.candidate.stars != rhs.candidate.stars { return lhs.candidate.stars > rhs.candidate.stars }
        switch (lhs.candidate.item.captureDate, rhs.candidate.item.captureDate) {
        case let (a?, b?) where a != b: return a < b
        case (_?, nil): return true
        case (nil, _?): return false
        default: break
        }
        if lhs.inputIndex != rhs.inputIndex { return lhs.inputIndex < rhs.inputIndex }
        return lhs.path < rhs.path
    }

    // MARK: - Subset Selection & Story Ordering

    private func selectAndOrder(kept: [PlacedShot], pool: [EvaluatedCandidate], target: Double) -> [PlacedShot] {
        guard !pool.isEmpty else { return kept }

        // Select the highest-scoring non-duplicate subset that fits the target budget without repeating files.
        var chosen: [EvaluatedCandidate] = []
        var chosenPaths: Set<String> = Set(kept.map(\.path))

        func isNearDupOfChosen(_ candidate: EvaluatedCandidate) -> Bool {
            let probe = makePlaced(candidate)
            for k in kept where areNearDuplicates(probe, k) { return true }
            for c in chosen where areNearDuplicates(probe, makePlaced(c)) { return true }
            return false
        }

        // Reserve a strong establishing opening shot when one exists and room permits.
        let establishingCandidate = pool.first { $0.isEstablishing && !isNearDupOfChosen($0) }
        if let opener = establishingCandidate {
            let test = [opener]
            if minTotal(kept: kept, added: test) <= target + 1e-6 {
                chosen.append(opener)
                chosenPaths.insert(opener.path)
            }
        }

        // Fill remaining budget greedily by descending score.
        for candidate in pool where !chosenPaths.contains(candidate.path) {
            if isNearDupOfChosen(candidate) { continue }
            let currentNominal = nominalTotal(kept: kept, added: chosen)
            let nextAdded = chosen + [candidate]
            let nextMin = minTotal(kept: kept, added: nextAdded)
            if nextMin > target + 1e-6 { continue }
            let nextNominal = nominalTotal(kept: kept, added: nextAdded)
            if currentNominal < target - 1e-6 || abs(nextNominal - target) < abs(currentNominal - target) {
                chosen.append(candidate)
                chosenPaths.insert(candidate.path)
            }
        }

        // Ensure we always include at least one non-kept shot if kept is empty.
        if kept.isEmpty && chosen.isEmpty, let best = pool.first {
            chosen.append(best)
        }

        return arrangeStory(kept: kept, nonKept: chosen)
    }

    private func makePlaced(_ ev: EvaluatedCandidate) -> PlacedShot {
        PlacedShot(
            item: ev.candidate.item,
            path: ev.path,
            isKept: false,
            evaluated: ev,
            keptShot: nil,
            sourceStart: ev.chosenStart,
            duration: ev.nominalDuration,
            minDuration: ev.minDuration,
            maxDuration: ev.maxDuration,
            nominalDuration: ev.nominalDuration,
            roleTag: nil
        )
    }

    /// Arrange into Opening (wide/establishing) -> chronological varied middle -> Ending,
    /// while preserving kept shots' exact relative order and avoiding near-duplicate neighbours.
    private func arrangeStory(kept: [PlacedShot], nonKept: [EvaluatedCandidate]) -> [PlacedShot] {
        guard !nonKept.isEmpty else { return kept }

        var remaining = nonKept

        // 1. Opening: best wide/establishing shot (preferring earlier half when dated).
        var opening: EvaluatedCandidate?
        if remaining.count >= 2 || kept.isEmpty {
            let dated = remaining.compactMap(\.candidate.item.captureDate).sorted()
            let earlyCutoff = dated.count >= 3 ? dated[dated.count / 2] : nil
            let establishing = remaining.filter(\.isEstablishing)
            if !establishing.isEmpty {
                func wideBonus(_ ev: EvaluatedCandidate) -> Double {
                    let h = ev.candidate.item.height
                    let aspect = h > 0 ? Double(ev.candidate.item.width) / Double(h) : 1.0
                    return min(0.16, max(0, (aspect - 1.1) * 0.22))
                }
                opening = establishing.max { lhs, rhs in
                    let bonusL = lhs.score + wideBonus(lhs) + (earlyCutoff.map { (lhs.candidate.item.captureDate ?? .distantFuture) <= $0 ? 0.08 : 0 } ?? 0)
                    let bonusR = rhs.score + wideBonus(rhs) + (earlyCutoff.map { (rhs.candidate.item.captureDate ?? .distantFuture) <= $0 ? 0.08 : 0 } ?? 0)
                    if abs(bonusL - bonusR) > 1e-9 { return bonusL < bonusR }
                    return !ranksBefore(lhs, rhs)
                }
            } else {
                opening = remaining.sorted(by: ranksBefore).first
            }
            if let opener = opening {
                remaining.removeAll { $0.path == opener.path }
            }
        }

        // 2. Ending: strong shot from later part of the shoot (distinct from opening).
        var ending: EvaluatedCandidate?
        if remaining.count >= 2 {
            let dated = remaining.compactMap(\.candidate.item.captureDate).sorted()
            let lateCutoff = dated.count >= 2 ? dated[dated.count / 2] : nil
            ending = remaining.max { lhs, rhs in
                let bonusL = lhs.score + (lhs.hasFaces || lhs.hasSavedMoment ? 0.08 : 0)
                    + (lateCutoff.map { (lhs.candidate.item.captureDate ?? .distantPast) >= $0 ? 0.10 : 0 } ?? 0)
                let bonusR = rhs.score + (rhs.hasFaces || rhs.hasSavedMoment ? 0.08 : 0)
                    + (lateCutoff.map { (rhs.candidate.item.captureDate ?? .distantPast) >= $0 ? 0.10 : 0 } ?? 0)
                if abs(bonusL - bonusR) > 1e-9 { return bonusL < bonusR }
                return !ranksBefore(lhs, rhs)
            }
            if let closer = ending {
                remaining.removeAll { $0.path == closer.path }
            }
        }

        // 3. Middle: chronological order (capture date ascending, undated after dated).
        let middle = remaining.sorted { lhs, rhs in
            switch (lhs.candidate.item.captureDate, rhs.candidate.item.captureDate) {
            case let (a?, b?) where a != b: return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                if lhs.inputIndex != rhs.inputIndex { return lhs.inputIndex < rhs.inputIndex }
                return lhs.path < rhs.path
            }
        }

        var nonKeptOrdered: [PlacedShot] = []
        if let opening { nonKeptOrdered.append(makePlaced(opening)) }
        nonKeptOrdered.append(contentsOf: middle.map(makePlaced))
        if let ending { nonKeptOrdered.append(makePlaced(ending)) }

        // 4. Merge kept shots monotonically (preserving kept[0], kept[1], ... relative order strictly).
        var merged: [PlacedShot]
        if kept.isEmpty {
            merged = nonKeptOrdered
        } else {
            merged = mergeMonotonically(kept: kept, others: nonKeptOrdered)
        }

        // 5. Pass to separate any accidental near-duplicate neighbours without moving kept shots relative to each other.
        separateAdjacentDuplicates(&merged)
        return merged
    }

    private func mergeMonotonically(kept: [PlacedShot], others: [PlacedShot]) -> [PlacedShot] {
        // Assign each kept shot a monotone anchor timestamp (or nil if undated).
        // Non-kept opening stays first unless the first kept shot is strictly earlier;
        // non-kept ending stays last unless the last kept shot is strictly later.
        var result: [PlacedShot] = []
        result.reserveCapacity(kept.count + others.count)

        var kIdx = 0
        var oIdx = 0
        var lastKeptDate: Date? = nil
        let monotoneKeptDates: [Date?] = kept.map { shot in
            if let d = shot.item.captureDate {
                let clamped = lastKeptDate.map { max($0, d) } ?? d
                lastKeptDate = clamped
                return clamped
            }
            return lastKeptDate
        }

        while kIdx < kept.count && oIdx < others.count {
            let kDate = monotoneKeptDates[kIdx]
            let oDate = others[oIdx].item.captureDate
            if oIdx == 0, others.count >= 2 {
                // Prefer opening shot first unless kept[0] has an earlier date.
                if let kd = kDate, let od = oDate, kd < od {
                    result.append(kept[kIdx])
                    kIdx += 1
                } else {
                    result.append(others[oIdx])
                    oIdx += 1
                }
                continue
            }
            if oIdx == others.count - 1, others.count >= 2 {
                // Hold the ending shot for the end unless kept shot is dated strictly after it.
                if let kd = kDate, let od = oDate, kd > od {
                    result.append(others[oIdx])
                    oIdx += 1
                } else {
                    result.append(kept[kIdx])
                    kIdx += 1
                }
                continue
            }
            switch (kDate, oDate) {
            case let (kd?, od?):
                if kd <= od {
                    result.append(kept[kIdx])
                    kIdx += 1
                } else {
                    result.append(others[oIdx])
                    oIdx += 1
                }
            default:
                // Distribute undated kept shots evenly among remaining slots while preserving relative order.
                let remainingKept = kept.count - kIdx
                let remainingOthers = others.count - oIdx
                if remainingKept >= remainingOthers {
                    result.append(kept[kIdx])
                    kIdx += 1
                } else {
                    result.append(others[oIdx])
                    oIdx += 1
                }
            }
        }
        while kIdx < kept.count { result.append(kept[kIdx]); kIdx += 1 }
        while oIdx < others.count { result.append(others[oIdx]); oIdx += 1 }
        return result
    }

    private func separateAdjacentDuplicates(_ sequence: inout [PlacedShot]) {
        guard sequence.count >= 3 else { return }
        for idx in 1..<sequence.count {
            guard areNearDuplicates(sequence[idx - 1], sequence[idx]) else { continue }
            guard !sequence[idx].isKept else { continue }
            // Look for the nearest non-kept shot that separates both neighbours cleanly.
            if let swapIndex = (idx + 1..<sequence.count).first(where: { candidate in
                !sequence[candidate].isKept
                    && !areNearDuplicates(sequence[idx - 1], sequence[candidate])
                    && (idx + 1 >= sequence.count || !areNearDuplicates(sequence[candidate], sequence[idx + 1]))
            }) {
                sequence.swapAt(idx, swapIndex)
            }
        }
    }

    // MARK: - Exact Planner Duration Accounting

    private func totalDuration(of shotDurations: [Double]) -> Double {
        var all: [Double] = []
        if let title = input.options.title { all.append(title.seconds) }
        all.append(contentsOf: shotDurations)
        if let end = input.options.endCard { all.append(end.seconds) }
        return UnifyPlanner.layout(durations: all, recipe: recipe).total
    }

    private func minTotal(kept: [PlacedShot], added: [EvaluatedCandidate]) -> Double {
        totalDuration(of: kept.map(\.duration) + added.map(\.minDuration))
    }

    private func nominalTotal(kept: [PlacedShot], added: [EvaluatedCandidate]) -> Double {
        totalDuration(of: kept.map(\.duration) + added.map(\.nominalDuration))
    }

    /// Fit non-kept shots so `UnifyPlanner.layout` lands within one frame of `target`.
    /// Returns a plain-English notice when material falls short of `target`.
    private func fitDurations(_ placed: inout [PlacedShot], target: Double, frameSeconds: Double) -> String? {
        let scalableIndices = placed.indices.filter { !placed[$0].isKept }
        guard !scalableIndices.isEmpty else { return nil }

        func durations(at t: Double) -> [Double] {
            placed.map { shot in
                guard !shot.isKept else { return shot.duration }
                if t >= 0 {
                    return shot.nominalDuration + t * (shot.maxDuration - shot.nominalDuration)
                } else {
                    return shot.nominalDuration + t * (shot.nominalDuration - shot.minDuration)
                }
            }
        }

        let minReached = totalDuration(of: durations(at: -1))
        let maxReached = totalDuration(of: durations(at: 1))

        if maxReached < target - max(0.5, frameSeconds) {
            // Too little material: use comfortable natural lengths (never repeat files or stretch photos absurdly).
            for idx in scalableIndices {
                let shot = placed[idx]
                if shot.item.kind == .clip {
                    placed[idx].duration = shot.maxDuration
                } else {
                    placed[idx].duration = min(shot.maxDuration, shot.nominalDuration * 1.25)
                }
            }
            let actual = totalDuration(of: placed.map(\.duration))
            return "There isn’t enough material to fill \(UnifyPlanner.seconds(target)), so this reel is \(UnifyPlanner.seconds(actual)) long."
        }

        if minReached > target + frameSeconds {
            for idx in scalableIndices { placed[idx].duration = placed[idx].minDuration }
            return nil
        }

        // Monotonic bisection over t in [-1, 1] using UnifyPlanner's exact overlap/card timing.
        var lo = -1.0
        var hi = 1.0
        for _ in 0..<60 {
            let mid = (lo + hi) / 2
            if totalDuration(of: durations(at: mid)) < target {
                lo = mid
            } else {
                hi = mid
            }
        }
        let fitted = durations(at: (lo + hi) / 2)
        for idx in scalableIndices {
            placed[idx].duration = fitted[idx]
        }
        return nil
    }

    // MARK: - Roles & Plain-English Reasons

    private func assignRoles(_ placed: inout [PlacedShot]) {
        guard !placed.isEmpty else { return }
        if placed.count >= 2, !placed[0].isKept {
            placed[0].roleTag = "Opening"
        }
        if placed.count >= 3, !placed[placed.count - 1].isKept {
            placed[placed.count - 1].roleTag = "Ending"
        }
    }

    private func buildReason(for shot: PlacedShot) -> String {
        if shot.isKept {
            if let existing = shot.keptShot?.reason, !existing.isEmpty {
                return existing
            }
            return "Kept"
        }
        guard let ev = shot.evaluated else { return "Selected" }

        let lead: String
        if let role = shot.roleTag {
            lead = role
        } else {
            switch ev.windowOrigin {
            case .savedMoment: lead = "Saved moment"
            case .bestPart: lead = "Best part"
            case .photo, .fullClip: lead = ev.beatDuplicates ? "Best of burst" : "Selected"
            }
        }

        var traits: [String] = []
        if lead == "Opening" && ev.isWide { traits.append("wide") }
        if lead != "Saved moment" && ev.hasSavedMoment { traits.append("saved moment") }
        if lead != "Best part" && ev.windowOrigin == .bestPart { traits.append("best part") }
        if ev.isSharp { traits.append("sharp") }
        if ev.isSteady { traits.append("steady") }
        if ev.hasFaces { traits.append("faces") }
        if ev.candidate.stars == 5 {
            traits.append("5 stars")
        } else if ev.candidate.stars >= 3 {
            traits.append("\(ev.candidate.stars) stars")
        }
        if traits.isEmpty && ev.candidate.item.hasEdits {
            traits.append("your edits")
        }

        let summary = Array(traits.prefix(3))
        if summary.isEmpty {
            return lead == "Selected" ? "In order" : lead
        }
        return "\(lead) · \(summary.joined(separator: ", "))"
    }
}

@preconcurrency import AVFoundation
import Foundation
import LuttyCore
import LuttyFoundation

// Edit for Me makes a first cut in two steps, which the app and the CLI both use:
// `editForMePool` leaves out the files it can rule out without opening their pictures, and `editForMe` finds missing
// Moments for clips in the pool, then chooses, orders and fits the rest once they are measured.

/// Progress reported while Edit for Me finds Moments for clips that do not have them yet.
public struct UnifyEditProgress: Equatable, Sendable {
    public var completed: Int
    public var total: Int
    public var currentFile: String?

    public init(completed: Int, total: Int, currentFile: String? = nil) {
        self.completed = completed
        self.total = total
        self.currentFile = currentFile
    }
}

/// One replacement choice for a shot in a Reel: another Moment from the same recording, or another file from the pool.
public struct UnifyShotAlternative: Codable, Equatable, Sendable {
    public var file: String
    public var start: Double?
    public var duration: Double
    public var reason: String?

    public init(file: String, start: Double? = nil, duration: Double, reason: String? = nil) {
        self.file = file
        self.start = start
        self.duration = duration
        self.reason = reason
    }
}

/// What a client knows about a file. Nil means nobody has looked, so Edit for Me does.
public struct UnifyEditEvidence: Equatable, Sendable {
    public var mark: MediaMark
    /// The stars Lutty shows, 0 to 5.
    public var stars: Int?
    /// The Moments saved with the project.
    public var moments: ClipMoments

    public init(mark: MediaMark = .unmarked, stars: Int? = nil, moments: ClipMoments = ClipMoments()) {
        self.mark = mark
        self.stars = stars
        self.moments = moments
    }
}

/// The files worth reading, and what is known about each.
public struct UnifyEditPool: Sendable {
    public let sources: [UnifySource]
    fileprivate let known: [String: Known]

    fileprivate struct Known: Sendable {
        var mark: MediaMark
        var stars: Int
        var cull: CullAnalysis?
        var moments: ClipMoments
    }

    fileprivate init(sources: [UnifySource], known: [String: Known]) {
        self.sources = sources
        self.known = known
    }
}

/// One file Edit for Me may use. Times are seconds on the clip's edited timeline, which is what the reel plays.
public struct UnifyEditCandidate: Equatable, Sendable {
    public var item: UnifyItem
    public var mark: MediaMark
    public var stars: Int
    public var cull: CullAnalysis?
    /// The parts someone saved in Moments, and those Lutty suggested.
    public var savedMoments: [ClosedRange<Double>] = []
    public var suggestedMoments: [ClosedRange<Double>] = []
    /// Optional detector scores parallel to `suggestedMoments` (0...1).
    public var suggestedMomentScores: [Double] = []
    /// Where a new shot starts inside the clip.
    public var cuts: [Double] = []
    /// Camera shake and faces for each `binSeconds`, 0 to 1. NaN where nothing was measured.
    public var binSeconds = 0.5
    public var shake: [Float] = []
    public var faces: [Float] = []

    public init(item: UnifyItem, mark: MediaMark = .unmarked, stars: Int = 0, cull: CullAnalysis? = nil) {
        self.item = item
        self.mark = mark
        self.stars = stars
        self.cull = cull
    }

    fileprivate var path: String { item.url.standardizedFileURL.path }
}

/// An ordinary reel, and anything the person should be told about it.
public struct UnifyEditForMeResult: Equatable, Sendable {
    public var commit: UnifyCommit
    public var items: [UnifyItem]
    public var plan: UnifyPlan
    public var notice: String?
    /// Replacement choices for each shot in `items` (same order as `items`).
    public var alternatives: [[UnifyShotAlternative]] = []
}

// MARK: - Gathering

public extension Unify {
    /// Looks up the stars and Cull results of `files` and leaves out rejects and pictures known to be blurry.
    /// The first `reelCount` files are the reel's own, in its order.
    static func editForMePool(_ files: [UnifySource], reelCount: Int, options: UnifyOptions,
                              evidence: [String: UnifyEditEvidence]) async throws -> UnifyEditPool {
        let reelURLs = Array(files.prefix(min(reelCount, files.count))).map(\.url)
        func isKept(_ url: URL) -> Bool { options.hasKeptShot(for: url, in: reelURLs) }
        func evidenceFor(_ url: URL) -> UnifyEditEvidence {
            evidence[url.standardizedFileURL.path] ?? UnifyEditEvidence()
        }
        var ordered = files
        if options.order == .shuffle, reelCount <= files.count {
            // Kept shots stay in the order the timeline shows.
            let dates = [Date?](repeating: nil, count: reelCount)
            let played = UnifyPlanner.playOrder(dates: dates, order: .shuffle, seed: options.seed)
            ordered = played.map { files[$0] } + Array(files.dropFirst(reelCount))
        }
        let sources = ordered.filter { isKept($0.url) || evidenceFor($0.url).mark != .reject }

        let unrated = sources.map(\.url).filter { url in
            let evidence = evidenceFor(url)
            return evidence.mark == .unmarked && evidence.stars == nil
        }
        let facts = CameraFactsReader.read(unrated)
        try Task.checkCancellation()
        let inputs = Dictionary(sources.map { ($0.url, $0.grade.input) }) { first, _ in first }
        let culls = (try? await CullAnalyzer().cachedAnalyses(for: sources.map(\.url)) { inputs[$0] }) ?? [:]
        try Task.checkCancellation()

        var known: [String: UnifyEditPool.Known] = [:]
        var usable: [UnifySource] = []
        for source in sources {
            let evidence = evidenceFor(source.url)
            let camera = facts[source.url]?.stars ?? 0
            let mark = evidence.mark == .unmarked && camera >= 5 ? MediaMark.pick : evidence.mark
            var cull = culls[source.url]
            if cull?.analysisFailed == true { cull = nil }
            guard isKept(source.url) || UnifyFirstCut.isUsable(mark: mark, cull: cull) else { continue }
            known[source.url.standardizedFileURL.path] = UnifyEditPool.Known(
                mark: mark, stars: evidence.stars ?? mark.stars(camera: camera), cull: cull, moments: evidence.moments)
            usable.append(source)
        }
        guard !usable.isEmpty else { throw UnifyFirstCut.nothingUsable }
        return UnifyEditPool(sources: usable, known: known)
    }

    /// Makes the cut from the files of `pool` that could be measured. Others are left out, unless the shot is kept.
    /// Clips in `pool` that have no Moments yet are analysed first off the main actor using `MomentAnalyzer` and its cache.
    static func editForMe(_ pool: UnifyEditPool, items: [UnifyItem], options: UnifyOptions,
                          soundtrack: UnifySoundtrack?,
                          itemIssues: [UnifyPlan.ItemIssue] = [],
                          progress: (@Sendable (UnifyEditProgress) async -> Void)? = nil) async throws -> UnifyEditForMeResult {
        let candidates = try await editForMeCandidates(pool, items: items, options: options,
                                                       findMissingMoments: true, progress: progress)
        return try editForMe(candidates, options: options, soundtrack: soundtrack, itemIssues: itemIssues)
    }

    /// Builds `UnifyEditCandidate`s for `pool`, optionally finding missing Moments off the main actor first.
    package static func editForMeCandidates(
        _ pool: UnifyEditPool,
        items: [UnifyItem],
        options: UnifyOptions,
        findMissingMoments: Bool,
        progress: (@Sendable (UnifyEditProgress) async -> Void)? = nil
    ) async throws -> [UnifyEditCandidate] {
        let measured = Dictionary(items.map { ($0.url.standardizedFileURL.path, $0) }) { first, _ in first }
        let poolURLs = pool.sources.map(\.url)
        var entries: [(source: UnifySource, item: UnifyItem, known: UnifyEditPool.Known, path: String)] = []
        for source in pool.sources {
            try Task.checkCancellation()
            let path = source.url.standardizedFileURL.path
            guard let item = measured[path], let known = pool.known[path] else {
                if options.hasKeptShot(for: source.url, in: poolURLs) {
                    throw LuttyError.message("The kept shot \(source.url.lastPathComponent) can’t be read. Stop keeping it, or relink the file.")
                }
                continue
            }
            entries.append((source: source, item: item, known: known, path: path))
        }

        var analyzedMoments: [String: MomentAnalyzer.Result] = [:]
        if findMissingMoments {
            var seenClipPaths: Set<String> = []
            let clipEntries = entries.filter { entry in
                entry.item.kind == .clip
                    && seenClipPaths.insert(entry.path).inserted
                    && !entry.known.moments.moments.contains(where: { $0.state == .kept })
            }
            if !clipEntries.isEmpty {
                var needsAnalysis: [(source: UnifySource, item: UnifyItem, known: UnifyEditPool.Known, path: String)] = []
                let lookups = clipEntries.map { (url: $0.source.url, inputProfile: $0.source.grade.input) }
                try MomentAnalyzer.visitCachedSignals(for: lookups) { index, signals in
                    if signals == nil { needsAnalysis.append(clipEntries[index]) }
                }
                if !needsAnalysis.isEmpty {
                    let total = needsAnalysis.count
                    for (index, entry) in needsAnalysis.enumerated() {
                        try Task.checkCancellation()
                        await progress?(UnifyEditProgress(
                            completed: index,
                            total: total,
                            currentFile: entry.source.url.lastPathComponent
                        ))
                        do {
                            let result = try await MomentAnalyzer.analyze(
                                url: entry.source.url,
                                committed: entry.known.moments,
                                timeline: entry.source.grade.timeline,
                                inputProfile: entry.source.grade.input,
                                force: false
                            )
                            analyzedMoments[entry.path] = result
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            // A clip whose analysis fails still gets the choice it gets today.
                        }
                        try Task.checkCancellation()
                        await progress?(UnifyEditProgress(completed: index + 1, total: total, currentFile: nil))
                    }
                }
            }
        }

        var resolvedCandidatesByPath: [String: UnifyEditCandidate] = [:]
        var candidates: [UnifyEditCandidate] = []
        for entry in entries {
            try Task.checkCancellation()
            if let existing = resolvedCandidatesByPath[entry.path] {
                candidates.append(existing)
                continue
            }
            var candidate = UnifyEditCandidate(item: entry.item, mark: entry.known.mark,
                                               stars: entry.known.stars, cull: entry.known.cull)
            if entry.item.kind == .clip {
                await candidate.readSignals(grade: entry.source.grade, saved: entry.known.moments,
                                            precomputed: analyzedMoments[entry.path])
            }
            resolvedCandidatesByPath[entry.path] = candidate
            candidates.append(candidate)
        }
        return candidates
    }

    /// Makes the cut. Pure and deterministic: the same input always gives the same cut.
    static func editForMe(_ candidates: [UnifyEditCandidate], options: UnifyOptions, soundtrack: UnifySoundtrack? = nil,
                          itemIssues: [UnifyPlan.ItemIssue] = []) throws -> UnifyEditForMeResult {
        try UnifyFirstCut(options: options).make(from: candidates, soundtrack: soundtrack, itemIssues: itemIssues)
    }

    /// Ordered replacement choices for the shot at `shotIndex` in `reel`, drawing from other Moments on the same
    /// recording and other usable files in `pool`.
    static func swapAlternatives(
        forShotAt shotIndex: Int,
        in reel: [UnifyEditCandidate],
        pool: [UnifyEditCandidate],
        options: UnifyOptions,
        plan: UnifyPlan? = nil
    ) -> [UnifyShotAlternative] {
        UnifyFirstCut(options: options).swapAlternatives(forShotAt: shotIndex, in: reel, pool: pool, plan: plan)
    }

    /// Applies one swap choice at `shotIndex` (0-based among shots in play order) without moving or changing the
    /// length of any other shot, marking the new shot as kept.
    static func applySwap(
        at shotIndex: Int,
        to alternative: UnifyShotAlternative,
        in files: [URL],
        options: UnifyOptions,
        plan: UnifyPlan
    ) -> UnifyCommit {
        let shotSegments = plan.segments.filter { $0.kind == .photo || $0.kind == .clip }
        guard shotSegments.indices.contains(shotIndex) else { return UnifyCommit(files: files, options: options) }
        let sourceIDs = options.resolvedShotIDs(for: files)
        var nextFiles: [URL] = []
        var nextIDs: [String] = []
        for segment in shotSegments {
            if let item = segment.item, files.indices.contains(item) {
                nextFiles.append(files[item])
                nextIDs.append(sourceIDs[item])
            } else if let source = segment.source {
                let url = URL(fileURLWithPath: source).standardizedFileURL
                nextFiles.append(url)
                nextIDs.append(url.path)
            }
        }
        guard nextFiles.count == shotSegments.count else { return UnifyCommit(files: files, options: options) }
        var nextOptions = options
        nextOptions.order = .given
        // Preserve every other shot's current planned range and duration so no other shot moves or changes length.
        for (index, segment) in shotSegments.enumerated() where index != shotIndex {
            let id = nextIDs[index]
            var settings = nextOptions.shotSettings(forID: id) ?? UnifyShotSettings()
            if settings.duration == nil { settings.duration = segment.duration }
            if segment.kind == .clip, settings.sourceStart == nil { settings.sourceStart = segment.sourceStart }
            if settings.reason == nil { settings.reason = segment.reason }
            nextOptions.setShotSettings(settings, forID: id)
        }
        let oldID = nextIDs[shotIndex]
        let replacedURL = nextFiles[shotIndex]
        let replacementURL = URL(fileURLWithPath: alternative.file).standardizedFileURL
        nextFiles[shotIndex] = replacementURL
        let otherIDs = Set(nextIDs.enumerated().filter { $0.offset != shotIndex }.map(\.element))
        let newID: String
        if replacedURL.standardizedFileURL.path == replacementURL.path {
            // Same recording, different Moment: keep this slot's own shot ID.
            newID = oldID
        } else {
            nextOptions.setShotSettings(nil, forID: oldID)
            newID = otherIDs.contains(replacementURL.path)
                ? UnifyOptions.nextShotID(existing: otherIDs)
                : replacementURL.path
        }
        nextIDs[shotIndex] = newID
        let newSettings = UnifyShotSettings(
            kept: true,
            sourceStart: alternative.start,
            duration: alternative.duration,
            reason: alternative.reason
        )
        nextOptions.shotIDs = nextIDs
        nextOptions.setShotSettings(newSettings, forID: newID)
        return UnifyCommit(files: nextFiles, options: nextOptions)
    }

    /// Adds the same recording again immediately after `shotIndex` (0-based among shots in play order), starting with
    /// its next best unused Moment (or the part after this shot when there is no other Moment).
    static func duplicateShot(
        at shotIndex: Int,
        in files: [URL],
        items: [UnifyItem],
        options: UnifyOptions,
        plan: UnifyPlan
    ) -> UnifyCommit {
        let shotSegments = plan.segments.filter { $0.kind == .photo || $0.kind == .clip }
        guard shotSegments.indices.contains(shotIndex) else { return UnifyCommit(files: files, options: options) }
        let sourceIDs = options.resolvedShotIDs(for: files)
        var nextFiles: [URL] = []
        var nextIDs: [String] = []
        var segmentItems: [UnifyItem?] = []
        for segment in shotSegments {
            if let item = segment.item, files.indices.contains(item) {
                nextFiles.append(files[item])
                nextIDs.append(sourceIDs[item])
                segmentItems.append(items.indices.contains(item) ? items[item] : nil)
            } else if let source = segment.source {
                let url = URL(fileURLWithPath: source).standardizedFileURL
                nextFiles.append(url)
                nextIDs.append(url.path)
                segmentItems.append(nil)
            }
        }
        guard nextFiles.count == shotSegments.count else { return UnifyCommit(files: files, options: options) }

        var nextOptions = options
        nextOptions.order = .given
        let segment = shotSegments[shotIndex]
        let sourceURL = nextFiles[shotIndex]
        let sourcePath = sourceURL.standardizedFileURL.path
        let existingID = nextIDs[shotIndex]

        // Preserve the original shot's current range/duration so it keeps its own window after duplication.
        var originalSettings = nextOptions.shotSettings(forID: existingID) ?? UnifyShotSettings()
        if originalSettings.duration == nil { originalSettings.duration = segment.duration }
        if segment.kind == .clip, originalSettings.sourceStart == nil { originalSettings.sourceStart = segment.sourceStart }
        if originalSettings.reason == nil { originalSettings.reason = segment.reason }
        nextOptions.setShotSettings(originalSettings, forID: existingID)

        let newID = UnifyOptions.nextShotID(existing: Set(nextIDs))
        var duplicateSettings = UnifyShotSettings(duration: segment.duration)

        if segment.kind == .clip, let item = segmentItems[shotIndex],
           let fullDuration = item.duration, fullDuration.isFinite, fullDuration > 0 {
            let trimmed = (try? UnifyPlanner.trimmedRange(item, trim: options.trim)) ?? (0...fullDuration)
            var usedRanges: [ClosedRange<Double>] = []
            for seg in shotSegments where seg.kind == .clip && seg.source == sourcePath {
                let start = seg.sourceStart ?? 0
                let dur = seg.sourceDuration ?? seg.duration
                if dur > 0 { usedRanges.append(start...(start + dur)) }
            }
            let target = options.recipe.targetSeconds ?? UnifyOptions.shortReelSeconds
            let nextMoment = item.knownMoments.first { moment in
                guard moment.range.overlaps(trimmed) else { return false }
                let fitted = moment.range.clamped(to: trimmed)
                guard fitted.upperBound - fitted.lowerBound >= 0.4 else { return false }
                return !usedRanges.contains { used in
                    let overlap = min(fitted.upperBound, used.upperBound) - max(fitted.lowerBound, used.lowerBound)
                    let shortest = min(fitted.upperBound - fitted.lowerBound, used.upperBound - used.lowerBound)
                    return shortest > 0 && overlap > shortest * 0.25
                }
            }
            if let moment = nextMoment {
                let fitted = moment.range.clamped(to: trimmed)
                let momentLen = fitted.upperBound - fitted.lowerBound
                duplicateSettings.sourceStart = fitted.lowerBound
                duplicateSettings.duration = momentLen > target ? target : momentLen
                duplicateSettings.reason = moment.isSaved ? "Saved Moment" : "Best part"
            } else {
                let thisStart = segment.sourceStart ?? 0
                let thisDur = segment.sourceDuration ?? segment.duration
                let thisEnd = thisStart + thisDur
                let remaining = max(0, fullDuration - thisEnd)
                if remaining >= 0.4 {
                    duplicateSettings.sourceStart = thisEnd
                    duplicateSettings.duration = min(remaining, max(0.4, segment.duration))
                } else if thisStart >= 0.4 {
                    duplicateSettings.sourceStart = 0
                    duplicateSettings.duration = min(thisStart, max(0.4, segment.duration))
                } else {
                    duplicateSettings.sourceStart = thisStart
                    duplicateSettings.duration = segment.duration
                }
            }
        }

        nextFiles.insert(sourceURL, at: shotIndex + 1)
        nextIDs.insert(newID, at: shotIndex + 1)
        nextOptions.shotIDs = nextIDs
        nextOptions.setShotSettings(duplicateSettings, forID: newID)
        return UnifyCommit(files: nextFiles, options: nextOptions)
    }
}

extension UnifyEditCandidate {
    /// Reads what is cached about a clip (or `precomputed` if just analysed) and moves it from the file's own time
    /// to the edited timeline.
    fileprivate mutating func readSignals(grade: Grade, saved: ClipMoments,
                                          precomputed: MomentAnalyzer.Result? = nil) async {
        guard let duration = item.duration, duration.isFinite, duration > 0,
              let time = await UnifyEditedTime.of(item.url, timeline: grade.timeline, duration: duration) else { return }
        let cached = precomputed ?? MomentAnalyzer.cachedResult(for: item.url, committed: saved,
                                                                timeline: grade.timeline, inputProfile: grade.input)
        let suggested = cached?.suggested ?? ShotMarkMoments.suggestions(for: item.url, timeline: grade.timeline)
        for moment in ClipMoments.resolve(committed: saved, suggested: suggested) {
            let ranges = time.ranges(from: moment.sourceStart, to: moment.sourceEnd)
            let score = moment.score.isFinite ? moment.score : 0.5
            switch moment.state {
            case .kept:
                savedMoments += ranges
            case .suggested:
                for range in ranges {
                    suggestedMoments.append(range)
                    suggestedMomentScores.append(score)
                }
            case .dismissed:
                break
            }
        }
        if let visual = cached?.signals.visual, visual.binDuration > 0 {
            binSeconds = visual.binDuration
            shake = time.bins(visual.cameraInstability, seconds: binSeconds)
            faces = time.bins(visual.facePresence, seconds: binSeconds)
        }
        let track = await StabilisationAnalyzer.shared.cachedTrack(for: item.url)
        if shake.isEmpty, let track {
            shake = time.bins(Self.jitter(in: track, seconds: binSeconds), seconds: binSeconds)
        }
        var changes: [CMTime] = ShotDetection.cached(item.url)?.boundaries.map(\.sourceTime) ?? []
        if changes.isEmpty, let track {
            let frames = track.frameTimestamps
            changes = track.sceneCuts.filter { frames.indices.contains($0) }.map { frames[$0].cmTime }
        }
        cuts = time.times(changes)
    }

    /// How much the camera jitters in each part of a stabilised clip. Steady pans don't count, because only a change
    /// in the movement does.
    private static func jitter(in track: StabilisationMotionTrack, seconds: Double) -> [Float] {
        guard track.deltas.count >= 3, track.frameTimestamps.count == track.deltas.count,
              let last = track.frameTimestamps.last?.seconds, last.isFinite, last > 0 else { return [] }
        let diagonal = max(1, hypot(Double(track.sourceDimensions.width), Double(track.sourceDimensions.height)))
        var sums = [Double](repeating: 0, count: Int(last / seconds) + 1)
        var counts = [Int](repeating: 0, count: sums.count)
        for index in 1..<track.deltas.count {
            let (before, after) = (track.deltas[index - 1], track.deltas[index])
            let bin = Int(max(0, track.frameTimestamps[index].seconds) / seconds)
            guard !before.isSceneCut, !after.isSceneCut, sums.indices.contains(bin) else { continue }
            // A jump of 1.5% of the picture or 1.5° between two frames is as bad as it gets.
            let slide = hypot(after.dx - before.dx, after.dy - before.dy) / diagonal / 0.015
            let turn = abs(after.dAngle - before.dAngle) / 0.026
            guard slide.isFinite, turn.isFinite else { continue }
            sums[bin] += min(1, slide + turn)
            counts[bin] += 1
        }
        return zip(sums, counts).map { $1 > 0 ? Float($0 / Double($1)) : Float.nan }
    }
}

/// Analyses are timed on the file, and a reel plays the clip as it was cut. This is the one place that converts.
struct UnifyEditedTime {
    private let duration: Double
    /// Nil for a clip that plays as it was filmed.
    private var map: TimelineTimeMap?

    init(duration: Double) { self.duration = duration }

    /// Nil when the clip was edited in a way that can't be followed, so that nothing is misread.
    init?(timeline: TimelineEdits, filmed: CMTime, duration: Double) {
        self.duration = duration
        let edited = timeline.timeMap(sourceDuration: filmed)
        guard abs(edited.editedDuration.seconds - duration) < 0.1 else { return nil }
        map = edited
    }

    static func of(_ url: URL, timeline: TimelineEdits, duration: Double) async -> Self? {
        guard timeline.changesPlayback else { return Self(duration: duration) }
        guard let asset = try? await MediaFormats.prepareVideoAsset(url),
              let filmed = try? await asset.load(.duration) else { return nil }
        return Self(timeline: timeline, filmed: filmed, duration: duration)
    }

    func ranges(from start: CMTime, to end: CMTime) -> [ClosedRange<Double>] {
        let filmed = CMTimeRange(start: start, end: end)
        var edited = [filmed]
        if let map { edited = map.visibleEditedRanges(forSourceRange: filmed, includeFreezes: false) }
        return edited.compactMap { range -> ClosedRange<Double>? in
            let (lower, upper) = (max(0, range.start.seconds), min(duration, range.end.seconds))
            return upper > lower ? lower...upper : nil
        }
    }

    func times(_ filmed: [CMTime]) -> [Double] {
        var edited = filmed
        if let map { edited = filmed.flatMap { map.editedTimes(forSourceTime: $0) } }
        return edited.map(\.seconds).filter { $0 > 0 && $0 < duration }.sorted()
    }

    func bins(_ values: [Float], seconds: Double) -> [Float] {
        guard !values.isEmpty, seconds > 0 else { return [] }
        let count = Int((duration / seconds).rounded(.up))
        return (0..<count).map { index -> Float in
            let start = Double(index) * seconds
            var middle = (start + min(duration, start + seconds)) / 2
            if let map {
                let time = CMTime(seconds: middle, preferredTimescale: 90_000)
                guard let sample = map.primarySample(atEditedTime: time), sample.kind == .clip else { return .nan }
                middle = sample.sourceTime.seconds
            }
            guard middle.isFinite, middle >= 0 else { return .nan }
            let bin = Int(middle / seconds)
            return values.indices.contains(bin) ? values[bin] : .nan
        }
    }
}

// MARK: - The cut

private struct UnifyFirstCut {
    static let nothingUsable = LuttyError.message(
        "None of these files can be used. They are rejected, blurry or too shaky. Keep a shot to include it anyway.")
    /// Shake from here up is left out. Below `steadyShake` it can't be seen.
    static let badShake: Float = 0.72
    static let steadyShake: Float = 0.25
    /// The least of a longer clip worth showing.
    static let shortestPart = 1.0

    let options: UnifyOptions
    let recipe: UnifyRecipe
    let target: Double

    init(options: UnifyOptions) {
        self.options = options
        recipe = options.recipe
        target = options.recipe.targetSeconds ?? UnifyOptions.shortReelSeconds
    }

    struct Shot {
        var candidate: UnifyEditCandidate
        var isKept = false
        /// Stable shot ID preserved from existing kept settings, when any.
        var keptShotID: String?
        /// Resolved settings for a kept shot, with explicit duration (and sourceStart for clips).
        var keptSettings: UnifyShotSettings?
        /// The part of a clip the shot stays inside, whatever its length.
        var part: ClosedRange<Double>?
        var isSavedMoment = false
        /// True when `part` is a whole Moment (saved or suggested) and must not be cut to fit `target` unless it alone
        /// exceeds `target`.
        var isWholeMoment = false
        /// Shake, faces or a suggested Moment ruled out the rest of the clip.
        var isMeasuredPart = false
        /// 0 for a recording's primary shot; 1, 2, ... for additional non-overlapping Moments from the same recording.
        var recordingUseIndex = 0
        var score = 0.0
        /// How far the length may go to fit the target. All three are the same for a kept shot or a whole Moment <= target.
        var shortest: Double
        var natural: Double
        var longest: Double

        var date: Date? { candidate.item.captureDate }
    }

    struct MomentOption {
        var range: ClosedRange<Double>
        var isSaved: Bool
        var score: Double
    }

    struct Part {
        var range: ClosedRange<Double>
        var isSavedMoment = false
        var isWholeMoment = false
        var momentScore = 0.0
        var isMeasured = false
    }

    struct Window {
        var range: ClosedRange<Double>
        var rating: Double
        /// Something measured says this is the best place, rather than its position.
        var isMeasured = false
        /// At least one measured signal (suggested moment, face or shake bin) overlapped this window.
        var hasSignal = false
    }

    static func isUsable(mark: MediaMark, cull: CullAnalysis?) -> Bool {
        mark != .reject && cull?.isBlurry != true && cull?.isUtility != true
    }

    func make(from candidates: [UnifyEditCandidate], soundtrack: UnifySoundtrack?,
              itemIssues: [UnifyPlan.ItemIssue]) throws -> UnifyEditForMeResult {
        try options.validate()
        var seen: Set<String> = []
        let files = candidates.filter { seen.insert($0.path).inserted }

        // Resolve kept shots — supporting multiple kept shots from the same recording via `options.shotIDs`.
        var kept: [Shot] = []
        if let explicitIDs = options.shotIDs, !explicitIDs.isEmpty {
            let reelCount = min(explicitIDs.count, candidates.count)
            for index in 0..<reelCount {
                let id = explicitIDs[index]
                guard let saved = options.shots[id], saved.kept else { continue }
                let candidate = candidates[index]
                if let shot = keptShot(candidate, shotID: id, saved: saved) {
                    kept.append(shot)
                }
            }
            // Also pick up any kept entry keyed by path outside `explicitIDs` (e.g., CLI options).
            let accountedIDs = Set(kept.compactMap(\.keptShotID))
            for candidate in files where !accountedIDs.contains(candidate.path) {
                if let saved = options.shots[candidate.path], saved.kept,
                   let shot = keptShot(candidate, shotID: candidate.path, saved: saved) {
                    kept.append(shot)
                }
            }
        } else {
            for candidate in files {
                if let saved = options.shots[candidate.path], saved.kept,
                   let shot = keptShot(candidate, shotID: candidate.path, saved: saved) {
                    kept.append(shot)
                }
            }
        }
        if options.order == .date {
            let played = UnifyPlanner.playOrder(dates: kept.map(\.date), order: .date, seed: 0)
            kept = played.map { kept[$0] }
        }

        // Build primary shots (one per recording not yet in `kept`) and extra non-overlapping Moment shots.
        var keptRangesByPath: [String: [ClosedRange<Double>]] = [:]
        var keptCountByPath: [String: Int] = [:]
        for shot in kept {
            keptCountByPath[shot.candidate.path, default: 0] += 1
            if let range = shot.part {
                keptRangesByPath[shot.candidate.path, default: []].append(range)
            }
        }

        var primary: [Shot] = []
        var extraMoments: [Shot] = []
        for candidate in files {
            guard Self.isUsable(mark: candidate.mark, cull: candidate.cull) else { continue }
            let existingCount = keptCountByPath[candidate.path] ?? 0
            if candidate.item.kind == .clip,
               let trimmed = try? UnifyPlanner.trimmedRange(candidate.item, trim: options.trim) {
                let moments = allMoments(of: candidate, in: trimmed)
                if !moments.isEmpty {
                    let keptRanges = keptRangesByPath[candidate.path] ?? []
                    var pickedRanges: [ClosedRange<Double>] = keptRanges
                    var useIndex = existingCount
                    for moment in moments {
                        let overlapsPicked = pickedRanges.contains { existing in
                            moment.range.overlaps(existing)
                        }
                        if overlapsPicked { continue }
                        var shot = shotForMoment(moment, of: candidate)
                        shot.recordingUseIndex = useIndex
                        if useIndex == 0 {
                            primary.append(shot)
                        } else {
                            extraMoments.append(shot)
                        }
                        pickedRanges.append(moment.range)
                        useIndex += 1
                    }
                    continue
                }
            }
            if existingCount == 0, let shot = newShot(candidate) {
                primary.append(shot)
            }
        }

        let rankedPrimary = primary.sorted { ranksBefore($0, $1) }
        let rankedExtra = extraMoments.sorted { lhs, rhs in
            if lhs.recordingUseIndex != rhs.recordingUseIndex {
                return lhs.recordingUseIndex < rhs.recordingUseIndex
            }
            return ranksBefore(lhs, rhs)
        }
        let chosen = choose(from: rankedPrimary, extras: rankedExtra, beside: kept)
        let shots = insert(kept, into: story(chosen))
        guard !shots.isEmpty else { throw Self.nothingUsable }

        var next = options
        next.order = .given
        next.shots = [:]
        let fitted = fittedLengths(of: shots)
        var usedIDs: Set<String> = []
        var shotIDs: [String] = []
        shotIDs.reserveCapacity(shots.count)
        for shot in shots {
            let path = shot.candidate.path
            let id: String
            if let preferred = shot.keptShotID, !preferred.isEmpty, usedIDs.insert(preferred).inserted {
                id = preferred
            } else if usedIDs.insert(path).inserted {
                id = path
            } else {
                let synthetic = UnifyOptions.nextShotID(existing: usedIDs)
                usedIDs.insert(synthetic)
                id = synthetic
            }
            shotIDs.append(id)
        }
        let hasRepeats = Set(shots.map(\.candidate.path)).count < shots.count
        next.shotIDs = hasRepeats ? shotIDs : nil
        for ((shot, id), length) in zip(zip(shots, shotIDs), fitted) {
            let key = hasRepeats ? id : shot.candidate.path
            next.shots[key] = shot.isKept ? (shot.keptSettings ?? options.shots[id]) : settings(for: shot, length: length)
        }
        let items = shots.map(\.candidate.item)
        let plan = try Unify.plan(items: items, options: next, soundtrack: soundtrack, itemIssues: itemIssues)
        let effectiveIDs = hasRepeats ? shotIDs : shots.map(\.candidate.path)
        let shotAlternatives = shots.indices.map { index in
            alternativesForShot(at: index, in: shots, lengths: fitted, shotIDs: effectiveIDs,
                                savedSettings: next.shots, pool: files)
        }
        return UnifyEditForMeResult(commit: UnifyCommit(files: items.map(\.url), options: next), items: items, plan: plan,
                                    notice: notice(for: shots, reached: plan.duration), alternatives: shotAlternatives)
    }

    func swapAlternatives(
        forShotAt shotIndex: Int,
        in reel: [UnifyEditCandidate],
        pool: [UnifyEditCandidate],
        plan: UnifyPlan?
    ) -> [UnifyShotAlternative] {
        guard reel.indices.contains(shotIndex) else { return [] }
        let shotSegments = plan?.segments.filter { $0.kind == .photo || $0.kind == .clip } ?? []
        var allCandidates: [UnifyEditCandidate] = []
        var seen: Set<String> = []
        for candidate in reel + pool where seen.insert(candidate.path).inserted {
            allCandidates.append(candidate)
        }
        let reelIDs = options.resolvedShotIDs(for: reel.map(\.item.url))
        let shots: [Shot] = reel.enumerated().map { index, candidate in
            let id = reelIDs[index]
            let seg = shotSegments.indices.contains(index) ? shotSegments[index] : nil
            let dur = seg?.duration ?? options.shots[id]?.duration
                ?? (candidate.item.kind == .clip ? min(candidate.item.duration ?? recipe.maxClipSeconds, recipe.maxClipSeconds) : recipe.photoSeconds)
            var shot = Shot(candidate: candidate, isKept: seg?.kept ?? (options.shots[id]?.kept == true),
                            keptShotID: id, shortest: dur, natural: dur, longest: dur)
            if candidate.item.kind == .clip {
                let start = seg?.sourceStart ?? options.shots[id]?.sourceStart ?? 0
                shot.part = start...(start + dur)
            }
            return shot
        }
        var currentSettings: [String: UnifyShotSettings] = options.shots
        for (index, id) in reelIDs.enumerated() where shotSegments.indices.contains(index) {
            let seg = shotSegments[index]
            var entry = currentSettings[id] ?? UnifyShotSettings()
            if entry.duration == nil { entry.duration = seg.duration }
            if seg.kind == .clip, entry.sourceStart == nil { entry.sourceStart = seg.sourceStart }
            currentSettings[id] = entry
        }
        return alternativesForShot(at: shotIndex, in: shots, lengths: shots.map(\.natural), shotIDs: reelIDs,
                                   savedSettings: currentSettings, pool: allCandidates)
    }

    private func alternativesForShot(
        at index: Int,
        in shots: [Shot],
        lengths: [Double],
        shotIDs: [String],
        savedSettings: [String: UnifyShotSettings],
        pool: [UnifyEditCandidate]
    ) -> [UnifyShotAlternative] {
        guard shots.indices.contains(index) else { return [] }
        let current = shots[index]
        let currentPath = current.candidate.path
        let otherShots = shots.enumerated().filter { $0.offset != index }.map(\.element)
        let otherPaths = Set(otherShots.map(\.candidate.path))

        var rankedChoices: [(shot: Shot, alternative: UnifyShotAlternative)] = []

        // 1. Other Moments from the same recording that don't overlap any shot of this recording already in the Reel.
        if current.candidate.item.kind == .clip,
           let trimmed = try? UnifyPlanner.trimmedRange(current.candidate.item, trim: options.trim) {
            var usedRanges: [ClosedRange<Double>] = []
            for (shotIdx, shot) in shots.enumerated() where shot.candidate.path == currentPath {
                let id = shotIDs.indices.contains(shotIdx) ? shotIDs[shotIdx] : currentPath
                let start = savedSettings[id]?.sourceStart ?? shot.part?.lowerBound ?? trimmed.lowerBound
                let len = savedSettings[id]?.duration ?? lengths[shotIdx]
                usedRanges.append(start...(start + max(0, len)))
            }
            let moments = allMoments(of: current.candidate, in: trimmed)
            for moment in moments where !usedRanges.contains(where: { Self.rangesSignificantlyOverlap(moment.range, $0) }) {
                let shot = shotForMoment(moment, of: current.candidate)
                let chosen = settings(for: shot, length: shot.natural)
                let alt = UnifyShotAlternative(
                    file: currentPath,
                    start: chosen.sourceStart,
                    duration: chosen.duration ?? shot.natural,
                    reason: chosen.reason
                )
                rankedChoices.append((shot: shot, alternative: alt))
            }
        }

        // 2. Other usable files from the pool that are not in the rest of the Reel.
        for candidate in pool where candidate.path != currentPath && !otherPaths.contains(candidate.path) {
            guard let shot = newShot(candidate) else { continue }
            if otherShots.contains(where: { isCopy(shot, of: $0) }) { continue }
            let chosen = settings(for: shot, length: shot.natural)
            let alt = UnifyShotAlternative(
                file: candidate.path,
                start: candidate.item.kind == .clip ? chosen.sourceStart : nil,
                duration: chosen.duration ?? shot.natural,
                reason: chosen.reason
            )
            rankedChoices.append((shot: shot, alternative: alt))
        }

        rankedChoices.sort { lhs, rhs in
            if abs(lhs.shot.score - rhs.shot.score) > 1e-6 { return lhs.shot.score > rhs.shot.score }
            if lhs.alternative.file != rhs.alternative.file {
                return playsBefore(lhs.shot, rhs.shot)
            }
            return (lhs.alternative.start ?? 0) < (rhs.alternative.start ?? 0)
        }
        return rankedChoices.map(\.alternative)
    }

    private static func rangesSignificantlyOverlap(_ a: ClosedRange<Double>, _ b: ClosedRange<Double>) -> Bool {
        let overlap = min(a.upperBound, b.upperBound) - max(a.lowerBound, b.lowerBound)
        let shortest = min(length(a), length(b))
        guard shortest > 0 else { return false }
        return overlap > shortest * 0.25
    }

    // MARK: Shots

    private func keptShot(_ candidate: UnifyEditCandidate, shotID: String, saved: UnifyShotSettings) -> Shot? {
        guard saved.kept else { return nil }
        let trimmed = try? UnifyPlanner.trimmedRange(candidate.item, trim: options.trim)
        let clamped = UnifyPlanner.clampedShot(saved, for: candidate.item, trimmedRange: trimmed)
        var resolved = saved
        let length: Double
        var keptPart: ClosedRange<Double>?
        if candidate.item.kind == .clip {
            if let range = clamped.effectiveRange {
                let available = Self.length(range)
                length = clamped.fixedDuration ?? (options.fullClips ? available : min(available, recipe.maxClipSeconds))
                let fullDuration = candidate.item.duration ?? range.upperBound
                let resolvedStart: Double
                if let explicitStart = clamped.explicitStart {
                    resolvedStart = min(max(0, explicitStart), max(0, fullDuration - length))
                } else {
                    resolvedStart = UnifyPlanner.defaultClipWindowStart(length: length, in: range, item: candidate.item)
                }
                resolved.sourceStart = resolvedStart
                resolved.duration = length
                keptPart = resolvedStart...(resolvedStart + length)
            } else {
                length = clamped.fixedDuration ?? recipe.maxClipSeconds
            }
        } else {
            length = clamped.fixedDuration ?? min(UnifyOptions.photoSecondsRange.upperBound, recipe.photoSeconds)
            resolved.duration = length
        }
        return Shot(candidate: candidate, isKept: true, keptShotID: shotID, keptSettings: resolved, part: keptPart,
                    shortest: length, natural: length, longest: length)
    }

    /// Nil when the file shouldn't be in the reel.
    private func newShot(_ candidate: UnifyEditCandidate) -> Shot? {
        guard Self.isUsable(mark: candidate.mark, cull: candidate.cull) else { return nil }
        let photo = recipe.photoSeconds
        var shot = Shot(candidate: candidate, shortest: min(photo, UnifyPlanner.minimumFittedPhoto), natural: photo,
                        longest: min(UnifyOptions.photoSecondsRange.upperBound, max(photo * 1.5, photo + 1.5)))
        var shake = 0.0
        var hasFaces = candidate.cull?.faces.isEmpty == false
        var suggestedMomentBonus = 0.0
        if candidate.item.kind == .clip {
            // A clip without a usable length is left out, and doesn't stop the rest.
            guard let range = try? UnifyPlanner.trimmedRange(candidate.item, trim: options.trim),
                  let part = bestPart(of: candidate, in: range) else { return nil }
            shot.part = part.range
            shot.isSavedMoment = part.isSavedMoment
            shot.isWholeMoment = part.isWholeMoment
            shot.isMeasuredPart = part.isMeasured
            let available = Self.length(part.range)
            if part.isWholeMoment {
                // Whole Moments play from start to end without capping to maxClipSeconds or cutting to fit target.
                // Only a Moment longer than the whole target may be shortened.
                if available <= target + 1e-6 {
                    shot.shortest = available
                    shot.natural = available
                    shot.longest = available
                } else {
                    shot.natural = target
                    shot.longest = target
                    shot.shortest = min(target, UnifyPlanner.minimumFittedClip)
                }
                if !part.isSavedMoment {
                    suggestedMomentBonus = 0.2 * min(1, max(0, part.momentScore))
                }
            } else {
                shot.natural = naturalLength(of: part.range)
                shot.shortest = min(shot.natural, UnifyPlanner.minimumFittedClip)
                shot.longest = options.fullClips ? available : min(available, max(shot.natural, recipe.maxClipSeconds * 1.5))
            }
            let shown = bestWindow(of: shot.natural, in: part.range, of: candidate).range
            shake = Self.mean(candidate.shake, seconds: candidate.binSeconds, over: shown) ?? 0
            hasFaces = Self.showsFaces(candidate, over: shown)
        }
        let quality = Double(candidate.cull?.compositeScore ?? 0.5)
        shot.score = quality.isFinite ? quality : 0.5
        shot.score += 0.07 * Double(candidate.stars) - 0.3 * shake + suggestedMomentBonus
        if shot.isSavedMoment { shot.score += 0.3 }
        if hasFaces { shot.score += 0.15 }
        return shot
    }

    private func shotForMoment(_ moment: MomentOption, of candidate: UnifyEditCandidate) -> Shot {
        let available = Self.length(moment.range)
        let shortest: Double
        let natural: Double
        let longest: Double
        if available <= target + 1e-6 {
            shortest = available
            natural = available
            longest = available
        } else {
            natural = target
            longest = target
            shortest = min(target, UnifyPlanner.minimumFittedClip)
        }
        var shot = Shot(
            candidate: candidate,
            part: moment.range,
            isSavedMoment: moment.isSaved,
            isWholeMoment: true,
            isMeasuredPart: true,
            shortest: shortest,
            natural: natural,
            longest: longest
        )
        let shown = bestWindow(of: shot.natural, in: moment.range, of: candidate).range
        let shake = Self.mean(candidate.shake, seconds: candidate.binSeconds, over: shown) ?? 0
        let hasFaces = Self.showsFaces(candidate, over: shown)
        let quality = Double(candidate.cull?.compositeScore ?? 0.5)
        shot.score = quality.isFinite ? quality : 0.5
        shot.score += 0.07 * Double(candidate.stars) - 0.3 * shake
        if moment.isSaved {
            shot.score += 0.3
        } else {
            shot.score += 0.2 * min(1, max(0, moment.score))
        }
        if hasFaces { shot.score += 0.15 }
        return shot
    }

    /// All distinct Moments (saved first, then suggested ranked best first) clamped to `range`.
    private func allMoments(of candidate: UnifyEditCandidate, in range: ClosedRange<Double>) -> [MomentOption] {
        guard Self.length(range) >= 0.4 else { return [] }
        let minLength = min(0.5, min(Self.shortestPart, Self.length(range)))
        var saved: [MomentOption] = []
        var suggested: [MomentOption] = []
        if candidate.savedMoments.isEmpty && candidate.suggestedMoments.isEmpty && !candidate.item.knownMoments.isEmpty {
            for moment in candidate.item.knownMoments where moment.range.overlaps(range) {
                let clamped = moment.range.clamped(to: range)
                guard Self.length(clamped) >= minLength else { continue }
                if moment.isSaved {
                    saved.append(MomentOption(range: clamped, isSaved: true, score: 1.0))
                } else {
                    suggested.append(MomentOption(range: clamped, isSaved: false, score: min(1, max(0, moment.score))))
                }
            }
        }
        for moment in candidate.savedMoments where moment.overlaps(range) {
            let clamped = moment.clamped(to: range)
            guard Self.length(clamped) >= minLength else { continue }
            saved.append(MomentOption(range: clamped, isSaved: true, score: 1.0))
        }
        saved.sort { lhs, rhs in
            let diff = Self.length(lhs.range) - Self.length(rhs.range)
            if abs(diff) > 1e-6 { return diff > 0 }
            return lhs.range.lowerBound < rhs.range.lowerBound
        }

        let clipShake = Self.clipShakeMean(of: candidate)
        for (index, moment) in candidate.suggestedMoments.enumerated() where moment.overlaps(range) {
            let clamped = moment.clamped(to: range)
            guard Self.length(clamped) >= minLength else { continue }
            let explicitScore: Double? = candidate.suggestedMomentScores.indices.contains(index)
                ? candidate.suggestedMomentScores[index] : nil
            let fallbackScore: Double
            if let explicitScore, explicitScore.isFinite {
                fallbackScore = min(1, max(0, explicitScore))
            } else {
                let signalRating = rate(candidate, over: clamped, fallbackShake: clipShake).rating
                fallbackScore = min(1, max(0, 0.5 + 0.5 * signalRating))
            }
            suggested.append(MomentOption(range: clamped, isSaved: false, score: fallbackScore))
        }
        suggested.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 1e-6 { return lhs.score > rhs.score }
            let diff = Self.length(lhs.range) - Self.length(rhs.range)
            if abs(diff) > 1e-6 { return diff > 0 }
            return lhs.range.lowerBound < rhs.range.lowerBound
        }

        var distinct: [MomentOption] = []
        for option in saved + suggested {
            if !distinct.contains(where: { Self.rangesSignificantlyOverlap($0.range, option.range) }) {
                distinct.append(option)
            }
        }
        return distinct
    }

    private static func length(_ range: ClosedRange<Double>) -> Double { range.upperBound - range.lowerBound }

    private func naturalLength(of part: ClosedRange<Double>) -> Double {
        options.fullClips ? Self.length(part) : min(Self.length(part), recipe.maxClipSeconds)
    }

    /// The part of a clip to show: its best Moment (whole), or the best shot in it that isn't badly shaky.
    private func bestPart(of candidate: UnifyEditCandidate, in range: ClosedRange<Double>) -> Part? {
        guard Self.length(range) >= 0.4 else { return nil }
        let shortest = min(Self.shortestPart, Self.length(range))
        if let bestMoment = allMoments(of: candidate, in: range).first {
            return Part(
                range: bestMoment.range,
                isSavedMoment: bestMoment.isSaved,
                isWholeMoment: true,
                momentScore: bestMoment.score,
                isMeasured: true
            )
        }

        // Split at the cuts, and leave out what is badly shaky.
        var gaps: [(start: Double, end: Double)] = candidate.cuts
            .filter { $0.isFinite && $0 > range.lowerBound && $0 < range.upperBound }
            .map { (start: $0, end: $0) }
        var isShaky = false
        if candidate.binSeconds.isFinite && candidate.binSeconds > 0 {
            for (index, shake) in candidate.shake.enumerated() where shake >= Self.badShake {
                let start = Double(index) * candidate.binSeconds
                let end = start + candidate.binSeconds
                guard end > range.lowerBound, start < range.upperBound else { continue }
                gaps.append((start: start, end: end))
                isShaky = true
            }
        }
        var parts: [ClosedRange<Double>] = []
        var cursor = range.lowerBound
        for gap in gaps.sorted(by: { $0.start < $1.start }) where gap.end >= cursor && gap.start < range.upperBound {
            if gap.start > cursor { parts.append(cursor...gap.start) }
            cursor = max(cursor, gap.end)
        }
        if cursor < range.upperBound { parts.append(cursor...range.upperBound) }
        let worthShowing = parts.filter { Self.length($0) >= shortest - 1e-6 }
        if worthShowing.isEmpty, !isShaky, let longest = parts.max(by: { Self.length($0) < Self.length($1) }) {
            return Part(range: longest)
        }

        guard var best = worthShowing.first else { return nil }
        let windows = worthShowing.map { bestWindow(of: naturalLength(of: $0), in: $0, of: candidate) }
        var bestWindowChoice = windows[0]
        for (part, window) in zip(worthShowing, windows).dropFirst() {
            let isLonger = Self.length(part) > Self.length(best) + 1e-6
            if window.rating > bestWindowChoice.rating + 1e-6
                || (window.rating > bestWindowChoice.rating - 1e-6 && isLonger) {
                (best, bestWindowChoice) = (part, window)
            }
        }
        let worstRating = windows.map(\.rating).min() ?? bestWindowChoice.rating
        return Part(range: best, isMeasured: isShaky || (bestWindowChoice.hasSignal && bestWindowChoice.rating - worstRating > 0.05))
    }

    /// The best `length` seconds of `part`.
    private func bestWindow(of length: Double, in part: ClosedRange<Double>, of candidate: UnifyEditCandidate) -> Window {
        let clipShake = Self.clipShakeMean(of: candidate)
        let latest = part.upperBound - length
        guard latest > part.lowerBound + 1e-6 else {
            let score = rate(candidate, over: part, fallbackShake: clipShake)
            return Window(range: part, rating: score.rating, hasSignal: score.hasSignal)
        }
        func window(from start: Double) -> Window {
            let range = start...min(part.upperBound, start + length)
            let score = rate(candidate, over: range, fallbackShake: clipShake)
            return Window(range: range, rating: score.rating, hasSignal: score.hasSignal)
        }
        var best = window(from: part.lowerBound)
        var worstRating = best.rating
        for start in Array(stride(from: part.lowerBound, to: latest, by: 0.25)) + [latest] {
            let next = window(from: start)
            if next.rating > best.rating + 1e-6 { best = next }
            worstRating = min(worstRating, next.rating)
        }
        if best.hasSignal && best.rating - worstRating > 0.05 {
            best.isMeasured = true
            return best
        }
        guard let activity = candidate.item.activity, activity.soundRange != nil else {
            return window(from: (part.lowerBound + latest) / 2)
        }
        var loudest = window(from: activity.loudestWindow(length: length, in: part))
        let level = Self.mean(activity.levels, seconds: activity.binSeconds, over: loudest.range) ?? 0
        let usual = Self.mean(activity.levels, seconds: activity.binSeconds, over: part) ?? 0
        loudest.isMeasured = usual > 0 && level > 1.2 * usual
        return loudest
    }

    private static func clipShakeMean(of candidate: UnifyEditCandidate) -> Double {
        let measured = candidate.shake.filter(\.isFinite)
        return measured.isEmpty ? 0 : Double(measured.reduce(0, +)) / Double(measured.count)
    }

    private func rate(_ candidate: UnifyEditCandidate, over range: ClosedRange<Double>,
                      fallbackShake: Double) -> (rating: Double, hasSignal: Bool) {
        var suggested = 0.0
        for moment in candidate.suggestedMoments where moment.overlaps(range) {
            suggested = max(suggested, Self.length(moment.clamped(to: range)) / Self.length(range))
        }
        let facesMean = Self.mean(candidate.faces, seconds: candidate.binSeconds, over: range)
        let shakeMean = Self.mean(candidate.shake, seconds: candidate.binSeconds, over: range)
        let hasSignal = suggested > 0 || facesMean != nil || shakeMean != nil
        let faces = facesMean ?? 0
        let shake = shakeMean ?? fallbackShake
        return (0.5 * suggested + 0.3 * faces - 0.6 * shake, hasSignal)
    }

    /// The values `range` touches within the measured bins.
    private static func values(_ bins: [Float], seconds: Double, over range: ClosedRange<Double>) -> ArraySlice<Float> {
        guard seconds.isFinite, seconds > 0, !bins.isEmpty,
              range.lowerBound.isFinite, range.upperBound.isFinite else { return [] }
        let first = max(0, Int((range.lowerBound / seconds + 1e-6).rounded(.down)))
        let end = min(bins.count, Int((range.upperBound / seconds - 1e-6).rounded(.up)))
        return first < end ? bins[first..<end] : []
    }

    private static func mean(_ bins: [Float], seconds: Double, over range: ClosedRange<Double>) -> Double? {
        let measured = values(bins, seconds: seconds, over: range).filter(\.isFinite)
        return measured.isEmpty ? nil : Double(measured.reduce(0, +)) / Double(measured.count)
    }

    private static func showsFaces(_ candidate: UnifyEditCandidate, over range: ClosedRange<Double>) -> Bool {
        (mean(candidate.faces, seconds: candidate.binSeconds, over: range) ?? 0) >= 0.35
    }

    // MARK: Choice and order

    private func ranksBefore(_ left: Shot, _ right: Shot) -> Bool {
        left.score == right.score ? playsBefore(left, right) : left.score > right.score
    }

    private func playsBefore(_ left: Shot, _ right: Shot) -> Bool {
        let (a, b) = (left.date ?? .distantFuture, right.date ?? .distantFuture)
        if a != b { return a < b }
        if left.candidate.path != right.candidate.path { return left.candidate.path < right.candidate.path }
        return (left.part?.lowerBound ?? 0) < (right.part?.lowerBound ?? 0)
    }

    /// Takes the best shots until the reel is long enough, preferring distinct recordings first and then drawing
    /// additional non-overlapping Moments from recordings when more material is needed.
    private func choose(from primary: [Shot], extras: [Shot], beside kept: [Shot]) -> [Shot] {
        var chosen: [Shot] = []
        func consider(_ candidates: [Shot]) {
            for shot in candidates {
                let reel = kept + chosen
                if !reel.isEmpty {
                    if total(reel.map(\.natural)) >= target { break }
                    if total((reel + [shot]).map(\.shortest)) > target { continue }
                    if reel.contains(where: { isCopy(shot, of: $0) }) { continue }
                }
                chosen.append(shot)
            }
        }
        consider(primary)
        consider(extras)
        return chosen
    }

    private func isCopy(_ shot: Shot, of other: Shot) -> Bool {
        guard shot.candidate.path != other.candidate.path else { return false }
        guard let left = shot.candidate.cull?.featurePrintData, let right = other.candidate.cull?.featurePrintData,
              let distance = CullGrouper.visionFeatureDistance(left, right) else { return false }
        return distance <= CullSensitivity.normal.distanceThreshold
    }

    /// Plays shots in the order they were taken, opens on the best wide one of the first half, ends on the best
    /// one of the second, and keeps multiple shots from the same recording in the order they were filmed.
    private func story(_ chosen: [Shot]) -> [Shot] {
        var shots = chosen.sorted { playsBefore($0, $1) }
        if shots.count >= 3 {
            let earlier = 0..<((shots.count + 1) / 2)
            let wide = earlier.filter { isWide(shots[$0]) }
            if let opening = wide.min(by: { ranksBefore(shots[$0], shots[$1]) }) {
                let shot = shots.remove(at: opening)
                shots.insert(shot, at: 0)
            }
            let later = (shots.count / 2)..<shots.count
            if let ending = later.min(by: { ranksBefore(shots[$0], shots[$1]) }) {
                let shot = shots.remove(at: ending)
                shots.append(shot)
            }
        }
        // Shots from the same recording always play in the order they were filmed.
        let indicesByPath = Dictionary(grouping: shots.indices, by: { shots[$0].candidate.path })
        for indices in indicesByPath.values where indices.count > 1 {
            let ordered = indices.map { shots[$0] }.sorted { ($0.part?.lowerBound ?? 0) < ($1.part?.lowerBound ?? 0) }
            for (slot, shot) in zip(indices, ordered) {
                shots[slot] = shot
            }
        }
        return shots
    }

    private func isWide(_ shot: Shot) -> Bool {
        let item = shot.candidate.item
        let largestFace = shot.candidate.cull?.faces.map(\.area).max() ?? 0
        return Double(item.width) >= 1.2 * Double(item.height) && largestFace < 0.08
    }

    /// Kept shots stay in their own order. Each goes before the first shot taken after it, or an even way through the
    /// reel when its date isn't known.
    private func insert(_ kept: [Shot], into others: [Shot]) -> [Shot] {
        var places: [Int] = []
        for (index, shot) in kept.enumerated() {
            var place = (index + 1) * others.count / (kept.count + 1)
            if let date = shot.date {
                place = others.firstIndex(where: { ($0.date ?? .distantFuture) > date }) ?? others.count
            }
            places.append(max(place, places.last ?? 0))
        }
        var result: [Shot] = []
        for index in 0...others.count {
            for (shot, place) in zip(kept, places) where place == index { result.append(shot) }
            if index < others.count { result.append(others[index]) }
        }
        return result
    }

    // MARK: Length

    /// The reel's length with these shots, counted as the planner does, with cards and transitions.
    private func total(_ shots: [Double]) -> Double {
        var durations = shots
        if let title = options.title { durations.insert(title.seconds, at: 0) }
        if let end = options.endCard { durations.append(end.seconds) }
        return UnifyPlanner.layout(durations: durations, recipe: recipe).total
    }

    /// Every length between its shortest (-1), natural (0) and longest (1).
    private func lengths(of shots: [Shot], at fit: Double) -> [Double] {
        shots.map { shot -> Double in
            let room = fit < 0 ? shot.natural - shot.shortest : shot.longest - shot.natural
            return shot.natural + fit * room
        }
    }

    private func fittedLengths(of shots: [Shot]) -> [Double] {
        if total(lengths(of: shots, at: 1)) <= target { return lengths(of: shots, at: 1) }
        if total(lengths(of: shots, at: -1)) >= target { return lengths(of: shots, at: -1) }
        var (low, high) = (-1.0, 1.0)
        for _ in 0..<60 {
            let middle = (low + high) / 2
            if total(lengths(of: shots, at: middle)) < target { low = middle } else { high = middle }
        }
        return lengths(of: shots, at: (low + high) / 2)
    }

    private func notice(for shots: [Shot], reached: Double) -> String? {
        let tolerance = max(0.5, target * 0.02)
        let (wanted, length) = (UnifyPlanner.seconds(target), UnifyPlanner.seconds(reached))
        if total(lengths(of: shots, at: 1)) < target - tolerance {
            return "There isn’t enough material to fill \(wanted), so this reel is \(length) long."
        }
        if total(lengths(of: shots, at: -1)) > target + tolerance {
            return shots.allSatisfy(\.isKept)
                ? "The kept shots don’t fit in \(wanted), so this reel is \(length) long."
                : "These shots don’t fit in \(wanted), so this reel is \(length) long."
        }
        return nil
    }

    // MARK: Reasons

    /// Where a shot starts, how long it lasts, and only those reasons that are true of the part it shows.
    private func settings(for shot: Shot, length: Double) -> UnifyShotSettings {
        let candidate = shot.candidate
        var settings = UnifyShotSettings(duration: length)
        var facts: [String] = []
        if let part = shot.part {
            let shown = bestWindow(of: length, in: part, of: candidate)
            settings.sourceStart = shown.range.lowerBound
            let whole = (try? UnifyPlanner.trimmedRange(candidate.item, trim: options.trim)) ?? part
            if shot.isSavedMoment {
                facts.append("saved Moment")
            } else if Self.length(whole) - length > 0.5, shown.isMeasured || shot.isMeasuredPart {
                facts.append("best part")
            }
            let shake = Self.values(candidate.shake, seconds: candidate.binSeconds, over: shown.range)
            if !shake.isEmpty,
               Double(candidate.shake.count) * candidate.binSeconds >= shown.range.upperBound - 1e-6,
               shake.allSatisfy({ $0.isFinite && $0 <= Self.steadyShake }) {
                facts.append("steady")
            }
            if Self.showsFaces(candidate, over: shown.range) { facts.append("faces") }
        } else if let cull = candidate.cull {
            if cull.sharpnessScore >= 0.6 { facts.append("sharp") }
            if !cull.faces.isEmpty { facts.append("faces") }
        }
        if candidate.stars >= 3 { facts.append("\(candidate.stars) stars") }
        let reason = facts.joined(separator: ", ")
        if !reason.isEmpty { settings.reason = String(reason.prefix(1)).uppercased() + String(reason.dropFirst()) }
        return settings
    }
}

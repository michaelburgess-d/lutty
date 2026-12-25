import CoreMedia
import CryptoKit
import Foundation

// MARK: - Projected Tokens

/// One transcript token projected onto the current edited timeline.
public struct ProjectedTranscriptToken: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let token: TranscriptToken
    public let editedRange: TranscriptTimeRange?
    public let segmentID: UUID?
    public let isFiller: Bool

    public var id: String { token.id }
    public var isVisible: Bool { editedRange != nil }

    public init(
        token: TranscriptToken,
        editedRange: TranscriptTimeRange?,
        segmentID: UUID?,
        isFiller: Bool
    ) {
        self.token = token
        self.editedRange = editedRange
        self.segmentID = segmentID
        self.isFiller = isFiller
    }
}

// MARK: - Filler Detection

public enum TranscriptFillerDetector {
    /// Whole-word English filler tokens matched after casefolding and stripping surrounding punctuation.
    public static let englishFillers: Set<String> = [
        "um", "uh", "erm", "er", "uhm", "umm", "uhh", "mm", "hmm",
    ]

    public static func isSupported(language: String) -> Bool {
        let lower = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "en" || lower.hasPrefix("en-") || lower.hasPrefix("en_")
    }

    public static func normalizedWord(_ text: String) -> String {
        let stripSet = CharacterSet.punctuationCharacters
            .union(.whitespacesAndNewlines)
            .union(.symbols)
        return text
            .trimmingCharacters(in: stripSet)
            .lowercased()
    }

    public static func isFiller(_ text: String, language: String) -> Bool {
        guard isSupported(language: language) else { return false }
        let normalized = normalizedWord(text)
        guard !normalized.isEmpty else { return false }
        return englishFillers.contains(normalized)
    }
}

// MARK: - Review & Cut Proposal Models

public enum TranscriptReviewKind: String, Codable, Equatable, Hashable, Sendable {
    case selection
    case fillers
    case pauses
}

public enum TranscriptProposalKind: String, Codable, Equatable, Hashable, Sendable {
    case selection
    case filler
    case pause
}

/// One proposed cut shown for review before applying to `TimelineEdits`.
public struct TranscriptCutProposal: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let kind: TranscriptProposalKind
    public let label: String
    public let tokenIDs: [String]
    public let sourceRange: TranscriptTimeRange
    public let editedRange: TranscriptTimeRange
    public let frames: Int
    public let durationSeconds: Double
    public let contextBefore: String
    public let contextAfter: String
    public let enabled: Bool
    public let checked: Bool
    public let requiresEstimatedAcknowledgement: Bool
    public let blockedReason: String?

    public init(
        id: String,
        kind: TranscriptProposalKind,
        label: String,
        tokenIDs: [String],
        sourceRange: TranscriptTimeRange,
        editedRange: TranscriptTimeRange,
        frames: Int,
        durationSeconds: Double,
        contextBefore: String,
        contextAfter: String,
        enabled: Bool,
        checked: Bool,
        requiresEstimatedAcknowledgement: Bool,
        blockedReason: String?
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.tokenIDs = tokenIDs
        self.sourceRange = sourceRange
        self.editedRange = editedRange
        self.frames = frames
        self.durationSeconds = durationSeconds
        self.contextBefore = contextBefore
        self.contextAfter = contextAfter
        self.enabled = enabled
        self.checked = checked
        self.requiresEstimatedAcknowledgement = requiresEstimatedAcknowledgement
        self.blockedReason = blockedReason
    }
}

/// Immutable review snapshot generated from a transcript and current timeline state.
public struct TranscriptReview: Codable, Equatable, Sendable {
    public static let defaultMinimumPauseSeconds: Double = 1.0
    public static let minimumPauseRange: ClosedRange<Double> = 0.4...5.0
    public static let retainedPauseEdgeSeconds: Double = 0.15

    public let basis: String
    public let kind: TranscriptReviewKind
    public let language: String
    public let fillerSuggestionsAvailable: Bool
    public let minPause: Double?
    public let fromTokenID: String?
    public let throughTokenID: String?
    public let proposals: [TranscriptCutProposal]

    public init(
        basis: String,
        kind: TranscriptReviewKind,
        language: String,
        fillerSuggestionsAvailable: Bool,
        minPause: Double?,
        fromTokenID: String?,
        throughTokenID: String?,
        proposals: [TranscriptCutProposal]
    ) {
        self.basis = basis
        self.kind = kind
        self.language = language
        self.fillerSuggestionsAvailable = fillerSuggestionsAvailable
        self.minPause = minPause
        self.fromTokenID = fromTokenID
        self.throughTokenID = throughTokenID
        self.proposals = proposals
    }

    public static func clampMinimumPause(_ value: Double) -> Double {
        guard value.isFinite else { return defaultMinimumPauseSeconds }
        let clamped = min(minimumPauseRange.upperBound, max(minimumPauseRange.lowerBound, value))
        return (clamped * 10.0).rounded() / 10.0
    }
}

/// Result of committing reviewed transcript cuts to `TimelineEdits`.
public struct TranscriptApplyResult: Sendable {
    public let timeline: TimelineEdits
    public let committedSourceRanges: [TranscriptTimeRange]
    public let editedDuration: Double
    public let firstJoinEditedTime: Double
    public let historyLabel: String
    public let appliedProposalIDs: [String]

    public init(
        timeline: TimelineEdits,
        committedSourceRanges: [TranscriptTimeRange],
        editedDuration: Double,
        firstJoinEditedTime: Double,
        historyLabel: String,
        appliedProposalIDs: [String]
    ) {
        self.timeline = timeline
        self.committedSourceRanges = committedSourceRanges
        self.editedDuration = editedDuration
        self.firstJoinEditedTime = firstJoinEditedTime
        self.historyLabel = historyLabel
        self.appliedProposalIDs = appliedProposalIDs
    }
}

// MARK: - Frame Grid Abstraction

/// Frame-boundary snapper abstracting `VideoFrameTimeline` for exact snapping in unit tests.
public struct TranscriptFrameSnapper: Sendable {
    public let snapBoundary: @Sendable (CMTime, Bool) throws -> CMTime
    public let countFrames: @Sendable (Range<CMTime>) -> Int

    public init(
        snapBoundary: @escaping @Sendable (CMTime, Bool) throws -> CMTime,
        countFrames: @escaping @Sendable (Range<CMTime>) -> Int
    ) {
        self.snapBoundary = snapBoundary
        self.countFrames = countFrames
    }

    /// Creates a snapper backed by a constant frame duration (used by pure-CPU unit tests).
    public static func constantFrameRate(fps: Double, sourceDuration: CMTime) -> TranscriptFrameSnapper {
        let safeFPS = fps.isFinite && fps > 0 ? fps : 30.0
        let frameSeconds = 1.0 / safeFPS
        return TranscriptFrameSnapper(
            snapBoundary: { time, roundingUp in
                if time <= .zero { return .zero }
                if time >= sourceDuration { return sourceDuration }
                let idx = roundingUp
                    ? ceil(time.seconds / frameSeconds - 1e-9)
                    : floor(time.seconds / frameSeconds + 1e-9)
                let candidate = TimelineEdits.roundedTime(idx * frameSeconds)
                return min(max(.zero, candidate), sourceDuration)
            },
            countFrames: { range in
                let span = (range.upperBound - range.lowerBound).seconds
                guard span.isFinite, span > 0 else { return 0 }
                return max(1, Int((span / frameSeconds).rounded()))
            }
        )
    }
}

// MARK: - Projection, Review Generation & Cut Application

public enum TranscriptEditor {
    /// Computes the deterministic SHA-256 basis digest tying a review to the transcript and current timeline.
    public static func basisDigest(
        document: TranscriptDocument,
        timeline: TimelineEdits,
        sourceDuration: CMTime
    ) -> String {
        basisDigest(transcriptDigest: document.contentDigest, timeline: timeline, sourceDuration: sourceDuration)
    }

    /// Overload accepting a precomputed `document.contentDigest` to avoid re-hashing every token repeatedly.
    package static func basisDigest(
        transcriptDigest: String,
        timeline: TimelineEdits,
        sourceDuration: CMTime
    ) -> String {
        struct BasisInput: Encodable {
            let transcriptDigest: String
            let sourceDuration: RationalTimestamp
            let sections: [TimelineEdits.CanonicalCacheSection]
            let transitions: [TimelineTransition]
            let conformedRate: FrameRate?
        }
        let payload = BasisInput(
            transcriptDigest: transcriptDigest,
            sourceDuration: RationalTimestamp(sourceDuration),
            sections: timeline.canonicalCacheProjection,
            transitions: timeline.transitions,
            conformedRate: timeline.conformedFrameRate
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = (try? encoder.encode(payload)) ?? Data()
        return "sha256:" + TranscriptAnalyzer.sha256Hex(SHA256.hash(data: data))
    }

    /// Projects every token in `document` onto the visible `.clip` segments of `segments`.
    public static func projectTokens(
        document: TranscriptDocument,
        segments: [TimelineSegment]
    ) -> [ProjectedTranscriptToken] {
        let clips = segments.filter { $0.kind == .clip }
        return document.tokens.map { token in
            let range = token.sourceRange.cmTimeRange
            let isFiller = TranscriptFillerDetector.isFiller(token.text, language: document.language)
            guard range.lowerBound < range.upperBound else {
                return ProjectedTranscriptToken(token: token, editedRange: nil, segmentID: nil, isFiller: isFiller)
            }
            var bestClip: TimelineSegment?
            var bestOverlap: Double = 0
            var bestStart = CMTime.zero
            var bestEnd = CMTime.zero
            for clip in clips {
                let s = max(range.lowerBound, clip.sourceStartTime)
                let e = min(range.upperBound, clip.sourceEndTime)
                guard e > s else { continue }
                let overlap = (e - s).seconds
                if overlap > bestOverlap {
                    bestOverlap = overlap
                    bestClip = clip
                    bestStart = s
                    bestEnd = e
                }
            }
            guard let clip = bestClip else {
                return ProjectedTranscriptToken(token: token, editedRange: nil, segmentID: nil, isFiller: isFiller)
            }
            let edStart = clip.editedTime(forSourceTime: bestStart)
            let edEnd = max(edStart, clip.editedTime(forSourceTime: bestEnd))
            return ProjectedTranscriptToken(
                token: token,
                editedRange: TranscriptTimeRange(start: RationalTimestamp(edStart), end: RationalTimestamp(edEnd)),
                segmentID: clip.id,
                isFiller: isFiller
            )
        }
    }

    /// O(log N) binary search for the visible spoken token active at `editedSeconds`.
    public static func activeTokenID(at editedSeconds: Double, in visibleTokens: [ProjectedTranscriptToken]) -> String? {
        guard editedSeconds.isFinite, !visibleTokens.isEmpty else { return nil }
        let tolerance = 0.02
        var low = 0
        var high = visibleTokens.count
        while low < high {
            let mid = low + (high - low) / 2
            let end = visibleTokens[mid].editedRange?.end.seconds ?? -Double.infinity
            if end + tolerance <= editedSeconds {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low < visibleTokens.count, let range = visibleTokens[low].editedRange else { return nil }
        if editedSeconds >= range.start.seconds - tolerance && editedSeconds < range.end.seconds + tolerance {
            return visibleTokens[low].id
        }
        return nil
    }

    /// Refuses one file of a take recorded as separate files, such as a camera and a screen. A cut in one of them would
    /// put it out of step with the rest, and nothing cuts them all yet.
    package static func requireWholeTake(_ video: URL) throws {
        struct Stream: Decodable { let fileName: String? }
        struct Take: Decodable { let streams: [String: Stream] }
        let file = video.mediaFile.resolvingSymlinksInPath()
        let folder = file.deletingLastPathComponent()
        guard let data = try? Data(contentsOf: folder.appending(path: RecordSession.manifestFileName)),
              let take = try? JSONDecoder().decode(Take.self, from: data) else { return }
        let names = take.streams.values.compactMap(\.fileName)
        let isThis = { (name: String) in name.compare(file.lastPathComponent, options: .caseInsensitive) == .orderedSame }
        guard names.contains(where: isThis),
              let other = names.sorted().first(where: {
                  !isThis($0) && FileManager.default.fileExists(atPath: folder.appending(path: $0).path)
              }) else { return }
        throw LuttyError.message("This video was recorded together with \(other). Cutting only one of them would put picture and sound out of step, so transcript cuts aren’t available for this take yet.")
    }

    /// Async wrapper using exact `VideoFrameTimeline` presentation sample boundaries for real media clips.
    package static func buildReview(
        kind: TranscriptReviewKind,
        document: TranscriptDocument,
        timeline: TimelineEdits,
        frames: VideoFrameTimeline,
        minPause: Double = TranscriptReview.defaultMinimumPauseSeconds,
        fromTokenID: String? = nil,
        throughTokenID: String? = nil
    ) async throws -> TranscriptReview {
        let sourceDuration = frames.durationTime
        let segments: [TimelineSegment]
        if timeline.hasRetimeEdits {
            segments = try await frames.retimedSegments(for: timeline)
        } else if let snapped = try? await frames.snappedSegments(for: timeline), !snapped.isEmpty {
            segments = snapped
        } else {
            segments = timeline.segments(sourceDuration: sourceDuration)
        }
        let transitions = timeline.resolvedTransitions(segments: segments, sourceDuration: sourceDuration)
        let rawSectionBounds = rawClipBoundsBySectionID(timeline: timeline, sourceDuration: sourceDuration)

        let candidates = try rawCandidateRanges(
            kind: kind,
            document: document,
            segments: segments,
            minPause: minPause,
            fromTokenID: fromTokenID,
            throughTokenID: throughTokenID
        )
        var snappedByIndex: [(start: CMTime, end: CMTime, frameCount: Int)] = []
        snappedByIndex.reserveCapacity(candidates.count)
        for candidate in candidates {
            let snappedStart = try await frames.frameBoundary(at: candidate.rawStart, roundingUp: candidate.snapInward)
            let snappedEnd = try await frames.frameBoundary(at: candidate.rawEnd, roundingUp: !candidate.snapInward)
            let (boundStart, boundEnd) = clampedSectionBounds(for: candidate.segment, rawBounds: rawSectionBounds)
            let clampedStart = min(max(boundStart, snappedStart), boundEnd)
            let clampedEnd = min(max(clampedStart, snappedEnd), boundEnd)
            let count = clampedEnd > clampedStart ? await frames.frameCount(in: clampedStart..<clampedEnd) : 0
            snappedByIndex.append((clampedStart, clampedEnd, count))
        }
        return assembleReview(
            kind: kind,
            document: document,
            timeline: timeline,
            sourceDuration: sourceDuration,
            segments: segments,
            transitions: transitions,
            minPause: minPause,
            fromTokenID: fromTokenID,
            throughTokenID: throughTokenID,
            candidates: candidates,
            snapped: snappedByIndex
        )
    }

    /// Synchronous review builder for pure-CPU unit tests with an explicit `TranscriptFrameSnapper`.
    public static func buildReview(
        kind: TranscriptReviewKind,
        document: TranscriptDocument,
        timeline: TimelineEdits,
        sourceDuration: CMTime,
        snapper: TranscriptFrameSnapper,
        minPause: Double = TranscriptReview.defaultMinimumPauseSeconds,
        fromTokenID: String? = nil,
        throughTokenID: String? = nil
    ) throws -> TranscriptReview {
        let segments = timeline.segments(sourceDuration: sourceDuration)
        let transitions = timeline.resolvedTransitions(segments: segments, sourceDuration: sourceDuration)
        let rawSectionBounds = rawClipBoundsBySectionID(timeline: timeline, sourceDuration: sourceDuration)
        let candidates = try rawCandidateRanges(
            kind: kind,
            document: document,
            segments: segments,
            minPause: minPause,
            fromTokenID: fromTokenID,
            throughTokenID: throughTokenID
        )
        var snapped: [(start: CMTime, end: CMTime, frameCount: Int)] = []
        snapped.reserveCapacity(candidates.count)
        for candidate in candidates {
            let s = try snapper.snapBoundary(candidate.rawStart, candidate.snapInward)
            let e = try snapper.snapBoundary(candidate.rawEnd, !candidate.snapInward)
            let (boundStart, boundEnd) = clampedSectionBounds(for: candidate.segment, rawBounds: rawSectionBounds)
            let clampedStart = min(max(boundStart, s), boundEnd)
            let clampedEnd = min(max(clampedStart, e), boundEnd)
            let count = clampedEnd > clampedStart ? snapper.countFrames(clampedStart..<clampedEnd) : 0
            snapped.append((clampedStart, clampedEnd, count))
        }
        return assembleReview(
            kind: kind,
            document: document,
            timeline: timeline,
            sourceDuration: sourceDuration,
            segments: segments,
            transitions: transitions,
            minPause: minPause,
            fromTokenID: fromTokenID,
            throughTokenID: throughTokenID,
            candidates: candidates,
            snapped: snapped
        )
    }

    /// Applies selected proposal IDs from `review` to `timeline` as one atomic ripple cut.
    public static func apply(
        review: TranscriptReview,
        proposalIDs: [String],
        acceptEstimated: Bool,
        document: TranscriptDocument,
        timeline: TimelineEdits,
        sourceDuration: CMTime
    ) throws -> TranscriptApplyResult {
        let currentBasis = basisDigest(document: document, timeline: timeline, sourceDuration: sourceDuration)
        guard review.basis == currentBasis else {
            throw LuttyError.message("These suggestions are out of date because the timeline changed. Refresh suggestions and try again.")
        }
        guard !proposalIDs.isEmpty else {
            throw LuttyError.message("Select at least one cut to apply.")
        }

        let byID = Dictionary(uniqueKeysWithValues: review.proposals.map { ($0.id, $0) })
        var seen: Set<String> = []
        var chosen: [TranscriptCutProposal] = []
        for rawID in proposalIDs {
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id).inserted else { continue }
            guard let proposal = byID[id] else {
                throw LuttyError.message("Proposal '\(id)' was not found in this review.")
            }
            guard proposal.enabled else {
                throw LuttyError.message(proposal.blockedReason ?? "Proposal '\(id)' cannot be applied.")
            }
            if proposal.requiresEstimatedAcknowledgement && !acceptEstimated {
                throw LuttyError.message("Proposal '\(id)' has estimated boundaries or touches neighbouring speech. Confirm estimated boundaries before applying.")
            }
            chosen.append(proposal)
        }
        guard !chosen.isEmpty else {
            throw LuttyError.message("Select at least one cut to apply.")
        }

        let mergedRanges = mergeRanges(chosen.map(\.sourceRange.cmTimeRange))
        var updated = timeline
        guard updated.remove(sourceRanges: mergedRanges, sourceDuration: sourceDuration) else {
            throw LuttyError.message("Cannot apply these cuts because no playable frames would remain.")
        }

        let newSegments = updated.segments(sourceDuration: sourceDuration)
        let newDuration = newSegments.last?.end ?? 0
        let firstJoin = resolveFirstJoinTime(removedRanges: mergedRanges, in: newSegments, fallbackDuration: newDuration)
        let label = historyLabel(for: chosen)

        return TranscriptApplyResult(
            timeline: updated,
            committedSourceRanges: mergedRanges.map(TranscriptTimeRange.init),
            editedDuration: newDuration,
            firstJoinEditedTime: firstJoin,
            historyLabel: label,
            appliedProposalIDs: chosen.map(\.id)
        )
    }

    // MARK: - Internal Candidate Generation

    private struct RawCandidate {
        let proposalKind: TranscriptProposalKind
        let label: String
        let tokenIDs: [String]
        let segment: TimelineSegment
        let rawStart: CMTime
        let rawEnd: CMTime
        let snapInward: Bool
        let contextBefore: String
        let contextAfter: String
        let edgeUncertain: Bool
        let defaultChecked: Bool
    }

    private static func rawClipBoundsBySectionID(
        timeline: TimelineEdits,
        sourceDuration: CMTime
    ) -> [UUID: (start: CMTime, end: CMTime)] {
        var bounds: [UUID: (start: CMTime, end: CMTime)] = [:]
        for seg in timeline.segments(sourceDuration: sourceDuration) where seg.kind == .clip {
            bounds[seg.sectionID] = (seg.sourceStartTime, seg.sourceEndTime)
        }
        return bounds
    }

    private static func clampedSectionBounds(
        for segment: TimelineSegment,
        rawBounds: [UUID: (start: CMTime, end: CMTime)]
    ) -> (CMTime, CMTime) {
        guard let raw = rawBounds[segment.sectionID] else {
            return (segment.sourceStartTime, segment.sourceEndTime)
        }
        let lower = max(segment.sourceStartTime, raw.start)
        let upper = max(lower, min(segment.sourceEndTime, raw.end))
        return (lower, upper)
    }

    private static func rawCandidateRanges(
        kind: TranscriptReviewKind,
        document: TranscriptDocument,
        segments: [TimelineSegment],
        minPause: Double,
        fromTokenID: String?,
        throughTokenID: String?
    ) throws -> [RawCandidate] {
        let clips = segments.filter { $0.kind == .clip }
        let projected = projectTokens(document: document, segments: segments)
        let visibleTokens = projected.filter(\.isVisible)
        let visibleIndexByID = Dictionary(uniqueKeysWithValues: visibleTokens.enumerated().map { ($0.element.id, $0.offset) })

        func contextAround(firstID: String?, lastID: String?) -> (String, String) {
            let beforeText: String
            if let firstID, let idx = visibleIndexByID[firstID], idx > 0 {
                beforeText = visibleTokens[max(0, idx - 3)..<idx].map(\.token.text).joined(separator: " ")
            } else {
                beforeText = ""
            }
            let afterText: String
            if let lastID, let idx = visibleIndexByID[lastID], idx + 1 < visibleTokens.count {
                afterText = visibleTokens[(idx + 1)..<min(visibleTokens.count, idx + 4)].map(\.token.text).joined(separator: " ")
            } else {
                afterText = ""
            }
            return (beforeText, afterText)
        }

        switch kind {
        case .selection:
            guard let fromID = fromTokenID, let throughID = throughTokenID else {
                throw LuttyError.message("Select a start and end word for transcript selection review.")
            }
            guard let i0 = document.tokens.firstIndex(where: { $0.id == fromID }),
                  let i1 = document.tokens.firstIndex(where: { $0.id == throughID }) else {
                throw LuttyError.message("One or both selected words were not found in the transcript.")
            }
            let lo = min(i0, i1)
            let hi = max(i0, i1)
            let selectedTokens = Array(document.tokens[lo...hi])
            var result: [RawCandidate] = []

            // Intersect the selected tokens with every overlapping clip segment so words straddling
            // an existing split are cut cleanly on both sides rather than leaving a fragment behind.
            for segment in clips {
                let overlapping = selectedTokens.filter { token in
                    let r = token.sourceRange.cmTimeRange
                    return max(r.lowerBound, segment.sourceStartTime) < min(r.upperBound, segment.sourceEndTime)
                }
                guard let first = overlapping.first, let last = overlapping.last else { continue }
                let rawStart = max(segment.sourceStartTime, first.sourceRange.start.cmTime)
                let rawEnd = min(segment.sourceEndTime, last.sourceRange.end.cmTime)
                guard rawEnd > rawStart else { continue }
                let words = overlapping.map(\.text)
                let label = words.count <= 4
                    ? "“\(words.joined(separator: " "))”"
                    : "“\(words.prefix(2).joined(separator: " ")) … \(words.suffix(2).joined(separator: " "))”"
                let (before, after) = contextAround(firstID: first.id, lastID: last.id)
                let edgeUncertain = isUncertainToken(first) || isUncertainToken(last)
                result.append(RawCandidate(
                    proposalKind: .selection,
                    label: label,
                    tokenIDs: overlapping.map(\.id),
                    segment: segment,
                    rawStart: rawStart,
                    rawEnd: rawEnd,
                    snapInward: false,
                    contextBefore: before,
                    contextAfter: after,
                    edgeUncertain: edgeUncertain,
                    defaultChecked: true
                ))
            }
            guard !result.isEmpty else {
                throw LuttyError.message("None of the selected words are visible in the current timeline.")
            }
            return result

        case .fillers:
            guard TranscriptFillerDetector.isSupported(language: document.language) else {
                return []
            }
            var result: [RawCandidate] = []
            for token in document.tokens where TranscriptFillerDetector.isFiller(token.text, language: document.language) {
                let range = token.sourceRange.cmTimeRange
                guard range.lowerBound < range.upperBound else { continue }
                let (before, after) = contextAround(firstID: token.id, lastID: token.id)
                for segment in clips {
                    let rawStart = max(segment.sourceStartTime, range.lowerBound)
                    let rawEnd = min(segment.sourceEndTime, range.upperBound)
                    guard rawEnd > rawStart else { continue }
                    result.append(RawCandidate(
                        proposalKind: .filler,
                        label: "“\(token.text)”",
                        tokenIDs: [token.id],
                        segment: segment,
                        rawStart: rawStart,
                        rawEnd: rawEnd,
                        snapInward: false,
                        contextBefore: before,
                        contextAfter: after,
                        edgeUncertain: isUncertainToken(token),
                        defaultChecked: false
                    ))
                }
            }
            return result

        case .pauses:
            guard let activity = document.audioActivity else { return [] }
            let clampedMin = TranscriptReview.clampMinimumPause(minPause)
            let edgePad = TimelineEdits.roundedTime(TranscriptReview.retainedPauseEdgeSeconds)
            var result: [RawCandidate] = []

            for segment in clips {
                let segTokens = document.tokens
                    .filter { token in
                        let r = token.sourceRange.cmTimeRange
                        return max(r.lowerBound, segment.sourceStartTime) < min(r.upperBound, segment.sourceEndTime)
                    }
                    .sorted { $0.sourceRange.start < $1.sourceRange.start }

                if segTokens.count >= 2 {
                    var maxEnd = min(segment.sourceEndTime, segTokens[0].sourceRange.end.cmTime)
                    var lastLeadingToken = segTokens[0]
                    for idx in 1..<segTokens.count {
                        let next = segTokens[idx]
                        let nextStart = max(segment.sourceStartTime, next.sourceRange.start.cmTime)
                        let nextEnd = min(segment.sourceEndTime, next.sourceRange.end.cmTime)
                        if nextStart > maxEnd {
                            let gapStart = max(segment.sourceStartTime, maxEnd)
                            let gapEnd = min(segment.sourceEndTime, nextStart)
                            let gapEditedStart = segment.editedTime(forSourceTime: gapStart)
                            let gapEditedEnd = segment.editedTime(forSourceTime: gapEnd)
                            if (gapEditedEnd - gapEditedStart).seconds >= clampedMin {
                                let cutEditedStart = gapEditedStart + edgePad
                                let cutEditedEnd = gapEditedEnd - edgePad
                                if cutEditedEnd > cutEditedStart {
                                    let cutStart = max(gapStart, segment.sourceTime(at: cutEditedStart))
                                    let cutEnd = min(gapEnd, segment.sourceTime(at: cutEditedEnd))
                                    if cutEnd > cutStart,
                                       activity.isQuiet(from: cutStart.seconds, to: cutEnd.seconds),
                                       !overlapsAnyToken(start: cutStart, end: cutEnd, in: segTokens) {
                                        let before = visibleIndexByID[lastLeadingToken.id].map { i in
                                            visibleTokens[max(0, i - 2)...i].map(\.token.text).joined(separator: " ")
                                        } ?? lastLeadingToken.text
                                        let after = visibleIndexByID[next.id].map { i in
                                            visibleTokens[i..<min(visibleTokens.count, i + 3)].map(\.token.text).joined(separator: " ")
                                        } ?? next.text
                                        result.append(RawCandidate(
                                            proposalKind: .pause,
                                            label: "Pause",
                                            tokenIDs: [],
                                            segment: segment,
                                            rawStart: cutStart,
                                            rawEnd: cutEnd,
                                            snapInward: true,
                                            contextBefore: before,
                                            contextAfter: after,
                                            edgeUncertain: false,
                                            defaultChecked: true
                                        ))
                                    }
                                }
                            }
                        }
                        if nextEnd >= maxEnd {
                            maxEnd = nextEnd
                            lastLeadingToken = next
                        }
                    }
                } else if document.tokens.isEmpty {
                    let interior = interiorQuietSpans(in: segment, activity: activity, minEditedPauseSeconds: clampedMin)
                    for span in interior {
                        let gapEditedStart = segment.editedTime(forSourceTime: span.lowerBound)
                        let gapEditedEnd = segment.editedTime(forSourceTime: span.upperBound)
                        let cutEditedStart = gapEditedStart + edgePad
                        let cutEditedEnd = gapEditedEnd - edgePad
                        guard cutEditedEnd > cutEditedStart else { continue }
                        let cutStart = max(span.lowerBound, segment.sourceTime(at: cutEditedStart))
                        let cutEnd = min(span.upperBound, segment.sourceTime(at: cutEditedEnd))
                        guard cutEnd > cutStart, activity.isQuiet(from: cutStart.seconds, to: cutEnd.seconds) else { continue }
                        result.append(RawCandidate(
                            proposalKind: .pause,
                            label: "Pause",
                            tokenIDs: [],
                            segment: segment,
                            rawStart: cutStart,
                            rawEnd: cutEnd,
                            snapInward: true,
                            contextBefore: "",
                            contextAfter: "",
                            edgeUncertain: false,
                            defaultChecked: true
                        ))
                    }
                }
            }
            return result
        }
    }

    private static func assembleReview(
        kind: TranscriptReviewKind,
        document: TranscriptDocument,
        timeline: TimelineEdits,
        sourceDuration: CMTime,
        segments: [TimelineSegment],
        transitions: [ResolvedTransitionSpan],
        minPause: Double,
        fromTokenID: String?,
        throughTokenID: String?,
        candidates: [RawCandidate],
        snapped: [(start: CMTime, end: CMTime, frameCount: Int)]
    ) -> TranscriptReview {
        let basis = basisDigest(document: document, timeline: timeline, sourceDuration: sourceDuration)
        let activeTransitions = transitions.filter { $0.transition.isActive }
        let baselineRawTransitions = timeline.resolvedTransitions(sourceDuration: sourceDuration).filter { $0.transition.isActive }
        let freezes = segments.filter(\.isFreeze)

        var proposals: [TranscriptCutProposal] = []
        proposals.reserveCapacity(candidates.count)
        let prefix: String = switch kind {
        case .selection: "s"
        case .fillers: "f"
        case .pauses: "p"
        }

        var serial = 0
        for (candidate, snap) in zip(candidates, snapped) {
            if candidate.proposalKind == .pause, (snap.end <= snap.start || snap.frameCount <= 0) {
                continue
            }
            serial += 1
            let id = String(format: "%@%04d", prefix, serial)
            let sourceStart = snap.start
            let sourceEnd = snap.end
            let editedStart = candidate.segment.editedTime(forSourceTime: sourceStart)
            let editedEnd = max(editedStart, candidate.segment.editedTime(forSourceTime: sourceEnd))
            let durationSeconds = max(0, (editedEnd - editedStart).seconds)

            var blockedReason: String?
            if sourceEnd <= sourceStart || snap.frameCount <= 0 {
                blockedReason = "Too short after snapping to video frames."
            } else if let transitionReason = transitionBlockReason(
                editedStart: editedStart.seconds,
                editedEnd: editedEnd.seconds,
                transitions: activeTransitions
            ) {
                blockedReason = transitionReason
            } else if touchesFreeze(segment: candidate.segment, sourceStart: sourceStart, sourceEnd: sourceEnd, freezes: freezes) {
                blockedReason = "Touches a freeze frame."
            } else {
                var probe = timeline
                if !probe.remove(sourceRanges: [sourceStart..<sourceEnd], sourceDuration: sourceDuration) {
                    blockedReason = "Would remove the last playable frame."
                } else if let impactReason = transitionImpactReason(
                    before: baselineRawTransitions,
                    after: probe.resolvedTransitions(sourceDuration: sourceDuration).filter { $0.transition.isActive }
                ) {
                    blockedReason = impactReason
                }
            }

            let selectedSet = Set(candidate.tokenIDs)
            let touchesNeighbourWord: Bool
            if candidate.proposalKind == .pause {
                touchesNeighbourWord = false
            } else {
                touchesNeighbourWord = document.tokens.contains { other in
                    guard !selectedSet.contains(other.id) else { return false }
                    let r = other.sourceRange.cmTimeRange
                    // Only consider tokens present in this segment.
                    let inSegStart = max(r.lowerBound, candidate.segment.sourceStartTime)
                    let inSegEnd = min(r.upperBound, candidate.segment.sourceEndTime)
                    guard inSegEnd > inSegStart else { return false }
                    return max(sourceStart, inSegStart) < min(sourceEnd, inSegEnd)
                }
            }

            // Speech before the first picture or after the last has no frame to cut at, so the cut can take in much more
            // than the words, or leave some of them.
            let missesWord = candidate.proposalKind != .pause
                && max(abs((sourceStart - candidate.rawStart).seconds), abs((sourceEnd - candidate.rawEnd).seconds)) > 0.1

            let enabled = blockedReason == nil
            let checked = enabled ? candidate.defaultChecked : false
            proposals.append(TranscriptCutProposal(
                id: id,
                kind: candidate.proposalKind,
                label: candidate.label,
                tokenIDs: candidate.tokenIDs,
                sourceRange: TranscriptTimeRange(start: RationalTimestamp(sourceStart), end: RationalTimestamp(sourceEnd)),
                editedRange: TranscriptTimeRange(start: RationalTimestamp(editedStart), end: RationalTimestamp(editedEnd)),
                frames: snap.frameCount,
                durationSeconds: durationSeconds,
                contextBefore: candidate.contextBefore,
                contextAfter: candidate.contextAfter,
                enabled: enabled,
                checked: checked,
                requiresEstimatedAcknowledgement: candidate.edgeUncertain || touchesNeighbourWord || missesWord,
                blockedReason: blockedReason
            ))
        }

        return TranscriptReview(
            basis: basis,
            kind: kind,
            language: document.language,
            fillerSuggestionsAvailable: TranscriptFillerDetector.isSupported(language: document.language),
            minPause: kind == .pauses ? TranscriptReview.clampMinimumPause(minPause) : nil,
            fromTokenID: kind == .selection ? fromTokenID : nil,
            throughTokenID: kind == .selection ? throughTokenID : nil,
            proposals: proposals
        )
    }

    private static func isUncertainToken(_ token: TranscriptToken) -> Bool {
        if token.precision != .word { return true }
        guard let confidence = token.confidence else { return true }
        return confidence < TranscriptAnalyzer.directCutConfidenceThreshold
    }

    private static func overlapsAnyToken(start: CMTime, end: CMTime, in tokens: [TranscriptToken]) -> Bool {
        tokens.contains { token in
            let r = token.sourceRange.cmTimeRange
            return max(start, r.lowerBound) < min(end, r.upperBound)
        }
    }

    /// Protects the full union of each transition's video window, J/L audio split span, and audio crossfade window.
    private static func transitionBlockReason(
        editedStart: Double,
        editedEnd: Double,
        transitions: [ResolvedTransitionSpan]
    ) -> String? {
        let eps = 1e-4
        for span in transitions {
            let join = span.joinEditedTime
            let videoStart = join - span.effectiveDuration * 0.5
            let videoEnd = join + span.effectiveDuration * 0.5
            let audioJoin = join + span.effectiveAudioSplitOffset
            let splitStart = min(join, audioJoin)
            let splitEnd = max(join, audioJoin)
            let audioStart = audioJoin - span.effectiveAudioCrossfade * 0.5
            let audioEnd = audioJoin + span.effectiveAudioCrossfade * 0.5

            let unionStart = min(videoStart, splitStart, audioStart) - eps
            let unionEnd = max(videoEnd, splitEnd, audioEnd) + eps
            guard max(editedStart, unionStart) < min(editedEnd, unionEnd) else { continue }
            if span.effectiveDuration > 0, max(editedStart, videoStart - eps) < min(editedEnd, videoEnd + eps) {
                return "Touches a transition."
            }
            return "Touches a transition’s sound."
        }
        return nil
    }

    /// Detects if a proposed cut would drop or clamp an active transition's handles or sound.
    private static func transitionImpactReason(
        before: [ResolvedTransitionSpan],
        after: [ResolvedTransitionSpan]
    ) -> String? {
        guard !before.isEmpty else { return nil }
        let afterByID = Dictionary(uniqueKeysWithValues: after.map { ($0.incomingSectionID, $0) })
        let eps = 1e-4
        for span in before {
            guard let next = afterByID[span.incomingSectionID] else {
                return span.effectiveDuration > 0 ? "Touches a transition." : "Touches a transition’s sound."
            }
            if next.effectiveDuration + eps < span.effectiveDuration {
                return "Touches a transition."
            }
            if next.effectiveAudioCrossfade + eps < span.effectiveAudioCrossfade
                || abs(next.effectiveAudioSplitOffset - span.effectiveAudioSplitOffset) > eps {
                return "Touches a transition’s sound."
            }
        }
        return nil
    }

    private static func touchesFreeze(
        segment: TimelineSegment,
        sourceStart: CMTime,
        sourceEnd: CMTime,
        freezes: [TimelineSegment]
    ) -> Bool {
        guard !freezes.isEmpty else { return false }
        let eps = 1e-4
        return freezes.contains { freeze in
            guard freeze.sectionID == segment.sectionID else { return false }
            let freezeSource = freeze.sourceStartTime.seconds
            return freezeSource >= sourceStart.seconds - eps && freezeSource <= sourceEnd.seconds + eps
        }
    }

    private static func interiorQuietSpans(
        in segment: TimelineSegment,
        activity: TranscriptAudioActivity,
        minEditedPauseSeconds: Double
    ) -> [Range<CMTime>] {
        let range = activity.binIndices(from: segment.sourceStartTime.seconds, to: segment.sourceEndTime.seconds)
        guard !range.isEmpty else { return [] }
        let threshold: Int16 = -450
        let firstVoiced = range.first { activity.rmsDeciDBFS[$0] >= threshold }
        let lastVoiced = range.last { activity.rmsDeciDBFS[$0] >= threshold }
        guard let firstVoiced, let lastVoiced, lastVoiced > firstVoiced else { return [] }

        var spans: [Range<CMTime>] = []
        var runStart: Int?
        func appendIfLongEnough(startBin: Int, endBin: Int) {
            let s = max(segment.sourceStartTime, TimelineEdits.roundedTime(activity.startOffsetSeconds + Double(startBin) * activity.binDurationSeconds))
            let e = min(segment.sourceEndTime, TimelineEdits.roundedTime(activity.startOffsetSeconds + Double(endBin) * activity.binDurationSeconds))
            guard e > s else { return }
            let editedSpan = (segment.editedTime(forSourceTime: e) - segment.editedTime(forSourceTime: s)).seconds
            if editedSpan >= minEditedPauseSeconds {
                spans.append(s..<e)
            }
        }

        for idx in (firstVoiced + 1)..<lastVoiced {
            if activity.rmsDeciDBFS[idx] < threshold {
                if runStart == nil { runStart = idx }
            } else if let start = runStart {
                appendIfLongEnough(startBin: start, endBin: idx)
                runStart = nil
            }
        }
        if let start = runStart {
            appendIfLongEnough(startBin: start, endBin: lastVoiced)
        }
        return spans
    }

    private static func mergeRanges(_ ranges: [Range<CMTime>]) -> [Range<CMTime>] {
        let sorted = ranges
            .filter { $0.lowerBound < $0.upperBound }
            .sorted { lhs, rhs in
                lhs.lowerBound == rhs.lowerBound ? lhs.upperBound < rhs.upperBound : lhs.lowerBound < rhs.lowerBound
            }
        var merged: [Range<CMTime>] = []
        for range in sorted {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    private static func resolveFirstJoinTime(
        removedRanges: [Range<CMTime>],
        in newSegments: [TimelineSegment],
        fallbackDuration: Double
    ) -> Double {
        guard let first = removedRanges.first else { return 0 }
        if let before = newSegments.last(where: { $0.kind == .clip && $0.sourceEndTime <= first.lowerBound }) {
            return min(fallbackDuration, max(0, before.end))
        }
        if let after = newSegments.first(where: { $0.kind == .clip && $0.sourceStartTime >= first.upperBound }) {
            return min(fallbackDuration, max(0, after.start))
        }
        return 0
    }

    private static func historyLabel(for proposals: [TranscriptCutProposal]) -> String {
        let kinds = Set(proposals.map(\.kind))
        if kinds == [.selection] { return "Delete Spoken Selection" }
        if kinds == [.filler] { return "Remove Filler Words" }
        if kinds == [.pause] { return "Remove Long Pauses" }
        return "Clean Up Transcript"
    }
}

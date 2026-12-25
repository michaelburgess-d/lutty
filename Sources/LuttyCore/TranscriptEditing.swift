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

/// Frame-boundary snapper abstracting `VideoFrameTimeline` for exact snapping in app, CLI, and unit tests.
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
        struct BasisInput: Encodable {
            let transcriptDigest: String
            let sourceDuration: RationalTimestamp
            let sections: [TimelineEdits.CanonicalCacheSection]
            let transitions: [TimelineTransition]
            let conformedRate: FrameRate?
        }
        let payload = BasisInput(
            transcriptDigest: document.contentDigest,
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
        let sourceDuration = await frames.durationTime
        let segments: [TimelineSegment]
        if timeline.hasRetimeEdits {
            segments = try await frames.retimedSegments(for: timeline)
        } else if let snapped = try? await frames.snappedSegments(for: timeline), !snapped.isEmpty {
            segments = snapped
        } else {
            segments = timeline.segments(sourceDuration: sourceDuration)
        }
        let transitions = timeline.resolvedTransitions(segments: segments, sourceDuration: sourceDuration)

        // Pre-snap boundaries through the actor so synchronous review logic stays exact.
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
            let clampedStart = min(max(candidate.segment.sourceStartTime, snappedStart), candidate.segment.sourceEndTime)
            let clampedEnd = min(max(clampedStart, snappedEnd), candidate.segment.sourceEndTime)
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
            let clampedStart = min(max(candidate.segment.sourceStartTime, s), candidate.segment.sourceEndTime)
            let clampedEnd = min(max(clampedStart, e), candidate.segment.sourceEndTime)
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

        let sourceRanges = chosen.map(\.sourceRange.cmTimeRange)
        let mergedRanges = mergeRanges(sourceRanges)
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

    private static func rawCandidateRanges(
        kind: TranscriptReviewKind,
        document: TranscriptDocument,
        segments: [TimelineSegment],
        minPause: Double,
        fromTokenID: String?,
        throughTokenID: String?
    ) throws -> [RawCandidate] {
        let projected = projectTokens(document: document, segments: segments)
        let visibleBySegment = Dictionary(grouping: projected.filter(\.isVisible)) { $0.segmentID! }
        let visibleTokens = projected.filter(\.isVisible)
        let visibleIndexByID = Dictionary(uniqueKeysWithValues: visibleTokens.enumerated().map { ($0.element.id, $0.offset) })
        let clipsByID = Dictionary(uniqueKeysWithValues: segments.filter { $0.kind == .clip }.map { ($0.id, $0) })

        func contextAround(firstID: String?, lastID: String?) -> (String, String) {
            let beforeText: String
            if let firstID, let idx = visibleIndexByID[firstID], idx > 0 {
                let start = max(0, idx - 3)
                beforeText = visibleTokens[start..<idx].map(\.token.text).joined(separator: " ")
            } else {
                beforeText = ""
            }
            let afterText: String
            if let lastID, let idx = visibleIndexByID[lastID], idx + 1 < visibleTokens.count {
                let end = min(visibleTokens.count, idx + 4)
                afterText = visibleTokens[(idx + 1)..<end].map(\.token.text).joined(separator: " ")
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
            let slice = projected[lo...hi].filter(\.isVisible)
            guard !slice.isEmpty else {
                throw LuttyError.message("None of the selected words are visible in the current timeline.")
            }

            // Split selection by segment so a retained gap or retime seam divides cleanly.
            var groups: [[ProjectedTranscriptToken]] = []
            for item in slice {
                if let lastSeg = groups.last?.first?.segmentID, lastSeg == item.segmentID {
                    groups[groups.count - 1].append(item)
                } else {
                    groups.append([item])
                }
            }

            return groups.compactMap { group -> RawCandidate? in
                guard let first = group.first, let last = group.last,
                      let segID = first.segmentID, let segment = clipsByID[segID] else { return nil }
                let rawStart = max(segment.sourceStartTime, first.token.sourceRange.start.cmTime)
                let rawEnd = min(segment.sourceEndTime, last.token.sourceRange.end.cmTime)
                guard rawEnd > rawStart else { return nil }
                let words = group.map(\.token.text)
                let label: String
                if words.count <= 4 {
                    label = "“\(words.joined(separator: " "))”"
                } else {
                    label = "“\(words.prefix(2).joined(separator: " ")) … \(words.suffix(2).joined(separator: " "))”"
                }
                let (before, after) = contextAround(firstID: first.id, lastID: last.id)
                let edgeUncertain = isUncertainToken(first.token) || isUncertainToken(last.token)
                return RawCandidate(
                    proposalKind: .selection,
                    label: label,
                    tokenIDs: group.map(\.id),
                    segment: segment,
                    rawStart: rawStart,
                    rawEnd: rawEnd,
                    snapInward: false,
                    contextBefore: before,
                    contextAfter: after,
                    edgeUncertain: edgeUncertain,
                    defaultChecked: true
                )
            }

        case .fillers:
            guard TranscriptFillerDetector.isSupported(language: document.language) else {
                return []
            }
            var result: [RawCandidate] = []
            for item in visibleTokens where item.isFiller {
                guard let segID = item.segmentID, let segment = clipsByID[segID] else { continue }
                let rawStart = max(segment.sourceStartTime, item.token.sourceRange.start.cmTime)
                let rawEnd = min(segment.sourceEndTime, item.token.sourceRange.end.cmTime)
                guard rawEnd > rawStart else { continue }
                let (before, after) = contextAround(firstID: item.id, lastID: item.id)
                result.append(RawCandidate(
                    proposalKind: .filler,
                    label: "“\(item.token.text)”",
                    tokenIDs: [item.id],
                    segment: segment,
                    rawStart: rawStart,
                    rawEnd: rawEnd,
                    snapInward: false,
                    contextBefore: before,
                    contextAfter: after,
                    edgeUncertain: isUncertainToken(item.token),
                    defaultChecked: false
                ))
            }
            return result

        case .pauses:
            let clampedMin = TranscriptReview.clampMinimumPause(minPause)
            let edgePad = TimelineEdits.roundedTime(TranscriptReview.retainedPauseEdgeSeconds)
            var result: [RawCandidate] = []
            for segment in segments where segment.kind == .clip {
                let segTokens = (visibleBySegment[segment.id] ?? [])
                    .sorted { $0.token.sourceRange.start < $1.token.sourceRange.start }
                if segTokens.count >= 2 {
                    for idx in 0..<(segTokens.count - 1) {
                        let prev = segTokens[idx]
                        let next = segTokens[idx + 1]
                        let gapStart = max(segment.sourceStartTime, prev.token.sourceRange.end.cmTime)
                        let gapEnd = min(segment.sourceEndTime, next.token.sourceRange.start.cmTime)
                        let gapSeconds = (gapEnd - gapStart).seconds
                        guard gapSeconds >= clampedMin else { continue }
                        let cutStart = gapStart + edgePad
                        let cutEnd = gapEnd - edgePad
                        guard cutEnd > cutStart else { continue }
                        if let activity = document.audioActivity {
                            guard activity.isQuiet(from: cutStart.seconds, to: cutEnd.seconds) else { continue }
                        }
                        let before = visibleIndexByID[prev.id].map { i in
                            visibleTokens[max(0, i - 2)...i].map(\.token.text).joined(separator: " ")
                        } ?? prev.token.text
                        let after = visibleIndexByID[next.id].map { i in
                            visibleTokens[i..<min(visibleTokens.count, i + 3)].map(\.token.text).joined(separator: " ")
                        } ?? next.token.text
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
                } else if let activity = document.audioActivity, document.tokens.isEmpty {
                    // When no speech tokens were recognized, detect strictly interior quiet spans bounded by audio activity.
                    let interior = interiorQuietSpans(in: segment, activity: activity, minPauseSeconds: clampedMin)
                    for span in interior {
                        let cutStart = span.lowerBound + edgePad
                        let cutEnd = span.upperBound - edgePad
                        guard cutEnd > cutStart else { continue }
                        guard activity.isQuiet(from: cutStart.seconds, to: cutEnd.seconds) else { continue }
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
        let projected = projectTokens(document: document, segments: segments)
        let visibleBySegment = Dictionary(grouping: projected.filter(\.isVisible)) { $0.segmentID! }
        let activeTransitions = transitions.filter { $0.transition.isActive }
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
            // Drop sub-frame pauses entirely per Plan 20.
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
            } else if touchesTransition(editedStart: editedStart.seconds, editedEnd: editedEnd.seconds, transitions: activeTransitions) {
                blockedReason = "Touches a transition."
            } else if touchesFreeze(segment: candidate.segment, sourceStart: sourceStart, sourceEnd: sourceEnd, freezes: freezes) {
                blockedReason = "Touches a freeze frame."
            } else {
                var probe = timeline
                if !probe.remove(sourceRanges: [sourceStart..<sourceEnd], sourceDuration: sourceDuration) {
                    blockedReason = "Would remove the last playable frame."
                }
            }

            let selectedSet = Set(candidate.tokenIDs)
            let touchesNeighbourWord: Bool
            if candidate.proposalKind == .pause {
                touchesNeighbourWord = false
            } else {
                let segTokens = visibleBySegment[candidate.segment.id] ?? []
                touchesNeighbourWord = segTokens.contains { other in
                    guard !selectedSet.contains(other.id) else { return false }
                    let r = other.token.sourceRange.cmTimeRange
                    return max(sourceStart, r.lowerBound) < min(sourceEnd, r.upperBound)
                }
            }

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
                requiresEstimatedAcknowledgement: candidate.edgeUncertain || touchesNeighbourWord,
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
        if let confidence = token.confidence, confidence < TranscriptAnalyzer.directCutConfidenceThreshold {
            return true
        }
        return false
    }

    private static func touchesTransition(
        editedStart: Double,
        editedEnd: Double,
        transitions: [ResolvedTransitionSpan]
    ) -> Bool {
        let eps = 1e-4
        return transitions.contains { span in
            let w0 = span.windowStartEditedTime - eps
            let w1 = span.windowEndEditedTime + eps
            return max(editedStart, w0) < min(editedEnd, w1)
        }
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
        minPauseSeconds: Double
    ) -> [Range<CMTime>] {
        let range = activity.binIndices(from: segment.sourceStartTime.seconds, to: segment.sourceEndTime.seconds)
        guard !range.isEmpty else { return [] }
        let threshold: Int16 = -450
        let firstVoiced = range.first { activity.rmsDeciDBFS[$0] >= threshold }
        let lastVoiced = range.last { activity.rmsDeciDBFS[$0] >= threshold }
        guard let firstVoiced, let lastVoiced, lastVoiced > firstVoiced else { return [] }

        let minBins = max(1, Int(ceil(minPauseSeconds / activity.binDurationSeconds)))
        var spans: [Range<CMTime>] = []
        var runStart: Int?
        for idx in (firstVoiced + 1)..<lastVoiced {
            if activity.rmsDeciDBFS[idx] < threshold {
                if runStart == nil { runStart = idx }
            } else if let start = runStart {
                if idx - start >= minBins {
                    let s = max(segment.sourceStartTime, TimelineEdits.roundedTime(activity.startOffsetSeconds + Double(start) * activity.binDurationSeconds))
                    let e = min(segment.sourceEndTime, TimelineEdits.roundedTime(activity.startOffsetSeconds + Double(idx) * activity.binDurationSeconds))
                    if e > s { spans.append(s..<e) }
                }
                runStart = nil
            }
        }
        if let start = runStart, lastVoiced - start >= minBins {
            let s = max(segment.sourceStartTime, TimelineEdits.roundedTime(activity.startOffsetSeconds + Double(start) * activity.binDurationSeconds))
            let e = min(segment.sourceEndTime, TimelineEdits.roundedTime(activity.startOffsetSeconds + Double(lastVoiced) * activity.binDurationSeconds))
            if e > s { spans.append(s..<e) }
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

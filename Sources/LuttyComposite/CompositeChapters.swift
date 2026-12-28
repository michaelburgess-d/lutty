import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation

/// One resolved chapter in exported video time derived from a `CompositeProject`'s marks.
public struct CompositePlannedChapter: Equatable, Hashable, Identifiable, Sendable {
    /// Source `CompositeMark.id`, or `nil` for the synthetic `"Opening"` chapter added at `0:00`.
    public var markID: String?
    /// Position in exported video seconds.
    public var seconds: Double
    /// Formatted `m:ss` or `h:mm:ss` timestamp (whole seconds rounded down).
    public var timestamp: String
    /// Resolved single-line title (trimmed custom name, `"Chapter N"` when unnamed, or `"Opening"`).
    public var title: String
    /// True when this chapter comes from an unnamed mark and received an automatic `"Chapter N"` name.
    public var isUnnamed: Bool
    /// True for the synthetic `"Opening"` chapter added at `0` when the first chapter starts after second `0`.
    public var isSyntheticOpening: Bool

    public init(
        markID: String?,
        seconds: Double,
        timestamp: String,
        title: String,
        isUnnamed: Bool = false,
        isSyntheticOpening: Bool = false
    ) {
        self.markID = markID
        self.seconds = seconds
        self.timestamp = timestamp
        self.title = title
        self.isUnnamed = isUnnamed
        self.isSyntheticOpening = isSyntheticOpening
    }

    public var id: String {
        markID ?? "__opening__"
    }

    public var exportChapter: ExportChapter {
        ExportChapter(seconds: seconds, title: title)
    }
}

public extension CompositeProject {
    /// Resolves the project's chapters in exported time from `marks`, using the planner's duration and time mapping.
    ///
    /// Rules:
    /// - Returns `[]` when the project has no marks or none fall inside `[0, duration)`.
    /// - Marks are sorted in ascending exported time, with trimmed single-line titles.
    /// - Two marks in the same whole second collapse to one chapter, keeping a named mark over an unnamed one
    ///   (and the earlier mark on a tie).
    /// - Prepends `"Opening"` at `0` when the first surviving chapter starts at or after 1.0 s (whole second > 0).
    ///   When the first surviving chapter falls in second `0`, its chapter start aligns to `0.0` so chapters cover
    ///   the exported file from the start with no gap.
    /// - Unnamed marks receive a plain 1-based name (`"Chapter 3"`) matching their position in the chapter list.
    func plannedChapters(for plan: CompositePlan? = nil) -> [CompositePlannedChapter] {
        guard !marks.isEmpty else { return [] }
        let resolvedPlan: CompositePlan?
        if let plan {
            resolvedPlan = plan
        } else {
            resolvedPlan = try? CompositePlanner.plan(self)
        }
        guard let durationTime = resolvedPlan?.duration,
              TimelineTimeMath.isTimelineTime(durationTime),
              durationTime > .zero else {
            return []
        }
        return Self.resolvePlannedChapters(marks: marks, exportedDurationSeconds: durationTime.seconds)
    }

    /// Resolves the project's `[ExportChapter]` list in exported time from `marks`.
    func exportChapters(for plan: CompositePlan? = nil) -> [ExportChapter] {
        plannedChapters(for: plan).map(\.exportChapter)
    }

    /// Pure chapter resolution from `marks` against the planner's resolved `exportedDurationSeconds`.
    package static func resolvePlannedChapters(
        marks: [CompositeMark],
        exportedDurationSeconds: Double
    ) -> [CompositePlannedChapter] {
        guard !marks.isEmpty,
              exportedDurationSeconds.isFinite,
              exportedDurationSeconds > 0 else {
            return []
        }

        let epsilon = 1e-9
        struct Candidate {
            let markID: String
            var seconds: Double
            let wholeSeconds: Int
            let customTitle: String?
            let order: Int
        }

        var candidates: [Candidate] = []
        candidates.reserveCapacity(marks.count)
        for (order, mark) in marks.enumerated() {
            guard mark.timeSeconds.isFinite,
                  mark.timeSeconds >= -epsilon,
                  mark.timeSeconds < exportedDurationSeconds - epsilon else {
                continue
            }
            let clamped = max(0, mark.timeSeconds)
            candidates.append(Candidate(
                markID: mark.id,
                seconds: clamped,
                wholeSeconds: ExportChapter.wholeSeconds(clamped),
                customTitle: ExportChapter.cleanedTitle(mark.label),
                order: order
            ))
        }

        guard !candidates.isEmpty else { return [] }

        candidates.sort { lhs, rhs in
            if lhs.seconds != rhs.seconds { return lhs.seconds < rhs.seconds }
            return lhs.order < rhs.order
        }

        // Collapse marks falling in the same whole second: keep a named mark over an unnamed one.
        var deduped: [Candidate] = []
        deduped.reserveCapacity(candidates.count)
        for candidate in candidates {
            if let last = deduped.last, last.wholeSeconds == candidate.wholeSeconds {
                if last.customTitle == nil, candidate.customTitle != nil {
                    deduped[deduped.count - 1] = candidate
                }
            } else {
                deduped.append(candidate)
            }
        }

        var result: [CompositePlannedChapter] = []
        result.reserveCapacity(deduped.count + 1)

        if deduped[0].wholeSeconds > 0 {
            result.append(CompositePlannedChapter(
                markID: nil,
                seconds: 0,
                timestamp: ExportChapter.formatTime(0),
                title: "Opening",
                isUnnamed: false,
                isSyntheticOpening: true
            ))
        } else {
            // A mark in second 0 owns the opening chapter from 0:00 so the chapter track has no leading gap.
            deduped[0].seconds = 0
        }

        for entry in deduped {
            let chapterNumber = result.count + 1
            let title = entry.customTitle ?? "Chapter \(chapterNumber)"
            result.append(CompositePlannedChapter(
                markID: entry.markID,
                seconds: entry.seconds,
                timestamp: ExportChapter.formatTimestamp(entry.seconds),
                title: title,
                isUnnamed: entry.customTitle == nil,
                isSyntheticOpening: false
            ))
        }

        return result
    }

    // MARK: - Mark Lookup & Pure Mutations

    /// Looks up one chapter mark by identifier.
    func mark(forID id: String) -> CompositeMark? {
        marks.first { $0.id == id }
    }

    /// Generates a deterministic unique mark identifier (`mark-1`, `mark-2`, ...).
    func nextMarkID() -> String {
        let existing = Set(marks.map(\.id))
        var counter = 1
        while existing.contains("mark-\(counter)") {
            counter += 1
        }
        return "mark-\(counter)"
    }

    /// Returns a copy with `mark` added (or replaced by id), keeping marks sorted by time.
    func addingMark(_ mark: CompositeMark) -> CompositeProject {
        var copy = self
        var normalized = mark
        normalized.timeSeconds = mark.timeSeconds.isFinite ? max(0, mark.timeSeconds) : 0
        if let idx = copy.marks.firstIndex(where: { $0.id == normalized.id }) {
            copy.marks[idx] = normalized
        } else {
            copy.marks.append(normalized)
        }
        copy.marks = Self.sortedMarks(copy.marks)
        return copy
    }

    /// Returns a copy with mark `id`'s label updated.
    func renamingMark(id: String, label: String?) -> CompositeProject {
        guard let idx = marks.firstIndex(where: { $0.id == id }) else { return self }
        var copy = self
        copy.marks[idx].label = label
        return copy
    }

    /// Returns a copy with mark `id` removed.
    func removingMark(id: String) -> CompositeProject {
        guard marks.contains(where: { $0.id == id }) else { return self }
        var copy = self
        copy.marks.removeAll { $0.id == id }
        return copy
    }

    /// Keeps the marks of `existing`, an edited project from the same session, when that session is built again.
    /// They are the person's: names, added marks and deleted ones all stay as they were. Each mark goes back to where
    /// it was in the recording, because the rebuilt project has none of the trims, cuts or opening cards that moved it.
    func preservingMarks(from existing: CompositeProject) -> CompositeProject {
        func folder(_ project: CompositeProject) -> String? {
            project.sourceSessionDirectory.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL.path }
        }
        guard folder(self) == folder(existing) else { return self }
        let pair = sources.lazy.filter { !$0.isStillImage }.compactMap { rebuilt in
            existing.sources.first { $0.id == rebuilt.id && $0.path == rebuilt.path }.map { (rebuilt: rebuilt, edited: $0) }
        }.first
        guard let pair else { return self }
        let trim = pair.edited.trimStartSeconds ?? 0
        var copy = self
        copy.marks = Self.sortedMarks(existing.marks.compactMap { mark in
            var recorded = mark.timeSeconds - pair.edited.offsetSeconds + trim
            for cut in pair.edited.removedRanges.sorted(by: { $0.startSeconds < $1.startSeconds }) where cut.endSeconds > trim {
                let start = max(trim, cut.startSeconds)
                if recorded >= start - 1e-6 { recorded += cut.endSeconds - start }
            }
            var moved = mark
            moved.timeSeconds = recorded + pair.rebuilt.offsetSeconds - (pair.rebuilt.trimStartSeconds ?? 0)
            // A mark on an opening card has no place in the recording.
            guard moved.timeSeconds >= -1e-6 else { return nil }
            moved.timeSeconds = max(0, moved.timeSeconds)
            return moved
        })
        return copy
    }

    /// Validates `marks` invariants; invoked by `CompositeProject.validate()` and `AutomationCompositeStep.validate()`.
    package static func validateMarks(_ marks: [CompositeMark]) throws {
        var markIDs: Set<String> = []
        for mark in marks {
            guard !mark.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CompositeProjectError.validationFailed("CompositeMark id must not be empty.")
            }
            guard markIDs.insert(mark.id).inserted else {
                throw CompositeProjectError.validationFailed("Duplicate CompositeMark id '\(mark.id)'.")
            }
            guard mark.timeSeconds.isFinite, mark.timeSeconds >= 0 else {
                throw CompositeProjectError.validationFailed("CompositeMark '\(mark.id)' timeSeconds must be finite and non-negative.")
            }
        }
    }

    private static func sortedMarks(_ marks: [CompositeMark]) -> [CompositeMark] {
        marks.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.timeSeconds != rhs.element.timeSeconds {
                    return lhs.element.timeSeconds < rhs.element.timeSeconds
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

/// A proposal only. Accepting it uses the ordinary Add or Rename Chapter edit.
public struct CompositeChapterSuggestion: Encodable, Identifiable, Sendable {
    public let seconds: Double
    public let title: String
    public let markID: String?
    public var id: String { markID.map { "mark-\($0)" } ?? "speech-\(seconds)" }
}

public extension CompositePlan {
    func suggestedChapters(baseDirectory: URL?, allowAuthorizationPrompt: Bool) async throws -> [CompositeChapterSuggestion] {
        let (document, sourceID) = try await primaryTranscript(baseDirectory, prompt: allowAuthorizationPrompt)
        return suggestedChapters(document: document, sourceID: sourceID)
    }

    func lessonCaptions(baseDirectory: URL?, allowAuthorizationPrompt: Bool) async throws -> String {
        let (document, sourceID) = try await primaryTranscript(baseDirectory, prompt: allowAuthorizationPrompt)
        return try lessonCaptions(document: document, sourceID: sourceID)
    }

    func lessonCaptions(document: TranscriptDocument, sourceID: String) throws -> String {
        guard let timeline = clock.source(for: SourceSlotID(sourceID)) else {
            throw LuttyError.message("The recording is missing from the lesson timeline.")
        }
        return try TranscriptFile.lessonCaptions(document, map: timeline.timeMap,
                                                 offset: timeline.masterOffset, duration: duration)
    }

    private func primaryTranscript(_ baseDirectory: URL?, prompt: Bool) async throws -> (TranscriptDocument, String) {
        guard let voice = audioVoices.first(where: { $0.isPrimaryVoice && $0.baseGain > 0 }),
              let source = project.source(forID: voice.sourceID) else {
            throw LuttyError.message("Select an audible primary voice first.")
        }
        try TranscriptFile.requireSound(voice.audioEdits)
        guard voice.audioEdits.voiceReplacements.isEmpty, !voice.audioEdits.leftMuted, !voice.audioEdits.rightMuted,
              !voice.gainEnvelope.keyframes.contains(where: { $0.gain == 0 }) else {
            throw LuttyError.message("The voice has been replaced or muted in part. Transcribe the exported lesson to use the finished sound.")
        }
        let url = source.resolvedURL(relativeTo: baseDirectory)
        let document: TranscriptDocument
        if let cached = TranscriptAnalyzer.cachedDocument(for: url) {
            document = cached
        } else {
            document = try await TranscriptAnalyzer.analyze(
                url: url, allowAuthorizationPrompt: prompt,
                allowVoiceRecording: true, onProgress: nil
            ).document
        }
        try Task.checkCancellation()
        try TranscriptFile.requireCurrent(document, for: url)
        return (document, source.id)
    }

    func suggestedChapters(document: TranscriptDocument, sourceID: String) -> [CompositeChapterSuggestion] {
        guard let timeline = clock.source(for: SourceSlotID(sourceID)) else { return [] }
        struct Word {
            let start: Double
            let end: Double
            let text: String
            var endsSentence: Bool { text.last.map { ".!?。？！".contains($0) } ?? false }
        }
        let words = TranscriptEditor.projectTokens(document: document, segments: timeline.timeMap.segments)
            .compactMap { token -> Word? in
                guard let range = token.editedRange, !token.isFiller, token.token.precision != .unresolved,
                      let text = ExportChapter.cleanedTitle(token.token.text) else { return nil }
                let start = (timeline.masterOffset + range.start.cmTime).seconds
                let end = (timeline.masterOffset + range.end.cmTime).seconds
                guard start >= 0, start < duration.seconds, end > start else { return nil }
                return Word(start: start, end: end, text: text)
            }.sorted { $0.start < $1.start }
        var proposals: [CompositeChapterSuggestion] = []
        func propose(at index: Int, mark: CompositePlannedChapter? = nil) {
            var phrase = [String]()
            for i in index..<min(words.count, index + 9) {
                if i > index && words[i].start - words[i - 1].end >= 1.5 { break }
                phrase.append(words[i].text)
                if words[i].endsSentence { break }
            }
            let title = String(phrase.joined(separator: " ").prefix(72))
                .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,:;")))
            guard !title.isEmpty else { return }
            proposals.append(.init(seconds: mark?.seconds ?? words[index].start, title: title, markID: mark?.markID))
        }

        let marks = chapters.filter { !$0.isSyntheticOpening }
        var cursor = 0
        for mark in marks where mark.isUnnamed {
            while cursor < words.count && words[cursor].end <= mark.seconds { cursor += 1 }
            if cursor < words.count && words[cursor].start < mark.seconds + 10 {
                propose(at: cursor, mark: mark)
            }
        }
        var last = -Double.infinity
        for i in words.indices {
            let time = words[i].start
            let elapsed = time - last
            guard elapsed >= 15, !marks.contains(where: { abs($0.seconds - time) < 10 }) else { continue }
            if i > 0 {
                let pause = time - words[i - 1].end
                guard pause >= 2 || (words[i - 1].endsSentence && (pause >= 0.8 || elapsed >= 120)) else { continue }
            }
            propose(at: i)
            last = time
        }
        return proposals.sorted { $0.seconds < $1.seconds }
    }
}

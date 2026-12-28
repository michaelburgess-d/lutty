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

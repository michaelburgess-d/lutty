import AVFoundation
import Foundation

public struct TimelineSegment: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let start: Double
    public let end: Double
    public let sourceStart: Double
    public let sourceEnd: Double
    public let isGap: Bool

    /// Looks up an edited time in the ordered segments returned by TimelineEdits.
    public static func containing(_ time: Double, in segments: [Self]) -> Self? {
        guard time.isFinite, let last = segments.last else { return nil }
        if time == last.end { return last }
        var lower = segments.startIndex
        var upper = segments.endIndex
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if segments[middle].end <= time { lower = middle + 1 }
            else { upper = middle }
        }
        guard lower < segments.endIndex, segments[lower].start <= time else { return nil }
        return segments[lower]
    }
}

/// An edit list in source coordinates. Removing an earlier section never shifts the stored cuts.
public struct TimelineEdits: Codable, Equatable, Sendable {
    fileprivate enum Disposition: String, Codable, Sendable {
        case keep, gap, remove
    }

    private struct Section: Codable, Equatable, Sendable {
        let id: UUID
        let start: Double
        var disposition: Disposition
    }

    private static let firstSectionID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    private static let timeScale: CMTimeScale = 60_000

    private var sections = [Section(id: firstSectionID, start: 0, disposition: .keep)]
    public var rippleDelete = true

    public init() {}

    public var hasEdits: Bool { sections.count > 1 }

    public var changesPlayback: Bool { sections.contains { $0.disposition != .keep } }

    public func segments(sourceDuration: Double) -> [TimelineSegment] {
        guard sourceDuration.isFinite, sourceDuration > 0 else { return [] }
        var result: [TimelineSegment] = []
        var editedStart = 0.0
        for (index, section) in sections.enumerated() {
            let next = index + 1
            let sourceEnd = next < sections.count ? min(sections[next].start, sourceDuration) : sourceDuration
            guard section.disposition != .remove, section.start < sourceEnd else { continue }
            let editedEnd = editedStart + (sourceEnd - section.start)
            result.append(TimelineSegment(id: section.id, start: editedStart, end: editedEnd,
                                          sourceStart: section.start, sourceEnd: sourceEnd,
                                          isGap: section.disposition == .gap))
            editedStart = editedEnd
        }
        return result
    }

    public func duration(sourceDuration: Double) -> Double {
        segments(sourceDuration: sourceDuration).last?.end ?? 0
    }

    public func sourceTime(at editedTime: Double, sourceDuration: Double) -> Double? {
        guard let segment = TimelineSegment.containing(editedTime, in: segments(sourceDuration: sourceDuration)),
              !segment.isGap else { return nil }
        if editedTime == segment.end { return segment.sourceEnd }
        return segment.sourceStart + (editedTime - segment.start)
    }

    public func editedTime(forSourceTime sourceTime: Double, sourceDuration: Double) -> Double? {
        let segments = segments(sourceDuration: sourceDuration)
        if let segment = segments.first(where: { sourceTime >= $0.sourceStart && sourceTime < $0.sourceEnd }) {
            return segment.isGap ? nil : segment.start + (sourceTime - segment.sourceStart)
        }
        guard let last = segments.last, !last.isGap, sourceTime == last.sourceEnd else { return nil }
        return last.end
    }

    public func isGap(at editedTime: Double, sourceDuration: Double) -> Bool {
        guard editedTime.isFinite, sections.contains(where: { $0.disposition == .gap }) else { return false }
        return TimelineSegment.containing(editedTime, in: segments(sourceDuration: sourceDuration))?.isGap == true
    }

    /// Split a playable section at an edited time. The new right-hand section gets a distinct ID.
    @discardableResult
    public mutating func split(at editedTime: Double, sourceDuration: Double) -> UUID? {
        let minimum = 1 / Double(Self.timeScale)
        guard let segment = segments(sourceDuration: sourceDuration).first(where: {
            !$0.isGap && editedTime - $0.start >= minimum && $0.end - editedTime >= minimum
        }), let index = sections.firstIndex(where: { $0.id == segment.id }) else { return nil }
        let id = UUID()
        let sourceTime = segment.sourceStart + (editedTime - segment.start)
        sections.insert(Section(id: id, start: sourceTime, disposition: .keep), at: index + 1)
        return id
    }

    /// Delete a section, or close an existing gap with ripple deletion. Keep one playable section.
    @discardableResult
    public mutating func delete(segmentID: UUID, sourceDuration: Double) -> Bool {
        let visible = segments(sourceDuration: sourceDuration)
        guard let segment = visible.first(where: { $0.id == segmentID }),
              let index = sections.firstIndex(where: { $0.id == segmentID }) else { return false }
        if segment.isGap {
            guard rippleDelete else { return false }
        } else {
            guard visible.filter({ !$0.isGap }).count > 1 else { return false }
        }
        sections[index].disposition = rippleDelete ? .remove : .gap
        return true
    }

    public mutating func reset() {
        sections = [Section(id: Self.firstSectionID, start: 0, disposition: .keep)]
    }

    // Scrub positions use edited time. Recorded cuts are stored in source time so earlier
    // deletions do not change the location of a later cut during replay.
    struct AutomationChange: Codable, Sendable {
        fileprivate struct DispositionChange: Codable, Sendable {
            let start: Double
            let end: Double?
            let before: Disposition
            let after: Disposition
        }

        fileprivate let reset: Bool
        fileprivate let rippleDelete: Bool?
        fileprivate let addedBoundaries: [Double]
        fileprivate let removedBoundaries: [Double]
        fileprivate let dispositions: [DispositionChange]

        var requiresSourceDuration: Bool {
            !addedBoundaries.isEmpty || !removedBoundaries.isEmpty || !dispositions.isEmpty
        }

        fileprivate var isEmpty: Bool { !reset && rippleDelete == nil && !requiresSourceDuration }

        func validate() throws {
            let boundaries = addedBoundaries + removedBoundaries + dispositions.map(\.start)
            guard boundaries.count <= 4_096,
                  boundaries.allSatisfy({ $0.isFinite && $0 >= 0 }),
                  addedBoundaries.allSatisfy({ $0 > 0 }), removedBoundaries.allSatisfy({ $0 > 0 }),
                  dispositions.allSatisfy({ change in change.end.map { $0.isFinite && $0 > change.start } ?? true }),
                  Set(addedBoundaries).count == addedBoundaries.count,
                  Set(removedBoundaries).count == removedBoundaries.count,
                  Set(dispositions.map(\.start)).count == dispositions.count, !isEmpty else {
                throw LuttyError.message("Invalid timeline change in the workflow.")
            }
        }
    }

    func automationChange(from original: Self, resetCuts: Bool) -> AutomationChange? {
        let resetsCuts = resetCuts && !hasEdits && original.hasEdits
        let startingSections = resetsCuts ? Self().sections : original.sections
        let earlier = Dictionary(startingSections.map { ($0.start, $0.disposition) }, uniquingKeysWith: { left, _ in left })
        let later = Set(sections.map(\.start))
        let patch = AutomationChange(
            reset: resetsCuts, rippleDelete: original.rippleDelete != rippleDelete ? rippleDelete : nil,
            addedBoundaries: sections.compactMap { earlier[$0.start] == nil ? $0.start : nil },
            removedBoundaries: startingSections.compactMap { later.contains($0.start) ? nil : $0.start },
            dispositions: sections.enumerated().compactMap { index, section in
                let previous = earlier[section.start] ?? .keep
                let next = index + 1
                let end = sections.indices.contains(next) ? sections[next].start : nil
                return previous == section.disposition ? nil
                    : .init(start: section.start, end: end, before: previous, after: section.disposition)
            }
        )
        return patch.isEmpty ? nil : patch
    }

    mutating func applyAutomationChange(_ change: AutomationChange, sourceDuration: Double?) throws {
        var next = self
        if change.reset { next.reset() }
        if let ripple = change.rippleDelete { next.rippleDelete = ripple }
        if change.requiresSourceDuration {
            guard let sourceDuration, sourceDuration.isFinite, sourceDuration > 0 else {
                throw LuttyError.message("The clip's duration is needed to replay its timeline edits.")
            }
            let epsilon = 1 / Double(Self.timeScale)
            func index(near time: Double, in sections: [Section]) -> Int? {
                sections.firstIndex { abs($0.start - time) < epsilon }
            }
            for time in change.addedBoundaries {
                try Task.checkCancellation()
                if index(near: time, in: next.sections) != nil { continue }
                guard time >= epsilon, time <= sourceDuration - epsilon,
                      let previous = next.sections.lastIndex(where: { $0.start < time }),
                      next.sections[previous].disposition == .keep else {
                    throw LuttyError.message("The recorded cut at \(time) s is outside a playable section.")
                }
                next.sections.insert(Section(id: UUID(), start: time, disposition: .keep), at: previous + 1)
            }
            for change in change.dispositions {
                try Task.checkCancellation()
                guard change.start < sourceDuration, let match = index(near: change.start, in: next.sections) else {
                    throw LuttyError.message("The recorded section at \(change.start) s is missing. Check the step order and the clip length.")
                }
                let following = match + 1
                let actualEnd = next.sections.indices.contains(following) ? next.sections[following].start : nil
                guard let actual = actualEnd ?? (change.end == nil ? sourceDuration : nil),
                      abs(actual - (change.end ?? sourceDuration)) < epsilon else {
                    throw LuttyError.message("The recorded section at \(change.start) s has a different end on this clip.")
                }
                let current = next.sections[match].disposition
                guard current == change.before || current == change.after else {
                    throw LuttyError.message("The section at \(change.start) s has a conflicting edit.")
                }
                next.sections[match].disposition = change.after
            }
            for time in change.removedBoundaries {
                try Task.checkCancellation()
                guard let cut = index(near: time, in: next.sections) else { continue }
                guard cut > 0, next.sections[cut].disposition == next.sections[cut - 1].disposition else {
                    throw LuttyError.message("The recorded merge at \(time) s would discard a section edit.")
                }
                next.sections.remove(at: cut)
            }
            guard next.segments(sourceDuration: sourceDuration).contains(where: { !$0.isGap }) else {
                throw LuttyError.message("The workflow must leave at least one playable section.")
            }
        }
        self = next
    }

    public func asset(from url: URL) async throws -> AVAsset {
        try await asset(from: AVURLAsset(url: MediaFormats.prepareVideo(url)))
    }

    func asset(from original: AVURLAsset) async throws -> AVAsset {
        guard changesPlayback else { return original }
        let sourceDuration = try await original.load(.duration)
        let segments = segments(sourceDuration: sourceDuration.seconds)
        let video = try await original.loadTracks(withMediaType: .video).prefix(1)
        guard !video.isEmpty else { throw LuttyError.message("This file has no video track.") }
        let audio = try await original.loadTracks(withMediaType: .audio)
        let composition = AVMutableComposition()
        for sourceTrack in Array(video) + audio {
            let type = sourceTrack.mediaType
            guard let track = composition.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw LuttyError.message("Could not create an edited video track.")
            }
            let (timeRange, scale, enabled, language, extendedLanguage) = try await sourceTrack.load(
                .timeRange, .naturalTimeScale, .isEnabled, .languageCode, .extendedLanguageTag)
            track.naturalTimeScale = scale
            track.isEnabled = enabled
            track.languageCode = language
            track.extendedLanguageTag = extendedLanguage
            if type == .video { track.preferredTransform = try await sourceTrack.load(.preferredTransform) }

            var trackSegments: [AVCompositionTrackSegment] = []
            for (index, segment) in segments.enumerated() {
                let targetStart = Self.time(segment.start)
                let targetEnd = Self.time(segment.end)
                let sourceStart = Self.time(segment.sourceStart)
                let sourceEnd = segment.sourceEnd == sourceDuration.seconds ? sourceDuration : Self.time(segment.sourceEnd)
                let available = CMTimeRange(start: sourceStart, end: sourceEnd).intersection(timeRange)
                if !segment.isGap, available.isValid, available.duration > .zero {
                    let insertion = targetStart + (available.start - sourceStart)
                    let contentStart = min(insertion, targetEnd)
                    Self.appendEmpty(to: &trackSegments, from: targetStart, to: contentStart)
                    // Match the target endpoint after rounding each side of the cut to the edit timescale.
                    let inserted = min(available.duration, targetEnd - contentStart)
                    if inserted > .zero {
                        trackSegments.append(AVCompositionTrackSegment(url: original.url, trackID: sourceTrack.trackID,
                            sourceTimeRange: CMTimeRange(start: available.start, duration: inserted),
                            targetTimeRange: CMTimeRange(start: contentStart, duration: inserted)))
                        Self.appendEmpty(to: &trackSegments, from: contentStart + inserted, to: targetEnd)
                    }
                } else if segment.isGap, type == .video, index == segments.count - 1 {
                    // AVFoundation ends a composition at its last non-empty edit. The app and export
                    // paint the entire gap black. A short picture-only edit keeps its unsounded tail playable.
                    let anchorDuration = min(CMTime(value: 1, timescale: 30), min(targetEnd - targetStart, timeRange.duration))
                    let anchorStart = targetEnd - anchorDuration
                    Self.appendEmpty(to: &trackSegments, from: targetStart, to: anchorStart)
                    trackSegments.append(AVCompositionTrackSegment(url: original.url, trackID: sourceTrack.trackID,
                        sourceTimeRange: CMTimeRange(start: timeRange.end - anchorDuration, duration: anchorDuration),
                        targetTimeRange: CMTimeRange(start: anchorStart, duration: anchorDuration)))
                } else {
                    Self.appendEmpty(to: &trackSegments, from: targetStart, to: targetEnd)
                }
            }
            try track.validateSegments(trackSegments)
            track.segments = trackSegments
        }
        return composition
    }

    func gapRanges(sourceDuration: CMTime) -> [CMTimeRange] {
        segments(sourceDuration: sourceDuration.seconds).filter(\.isGap).map {
            CMTimeRange(start: Self.time($0.start), end: Self.time($0.end))
        }
    }

    private static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: timeScale)
    }

    private static func appendEmpty(to trackSegments: inout [AVCompositionTrackSegment], from start: CMTime, to end: CMTime) {
        guard end > start else { return }
        trackSegments.append(AVCompositionTrackSegment(timeRange: CMTimeRange(start: start, end: end)))
    }
}

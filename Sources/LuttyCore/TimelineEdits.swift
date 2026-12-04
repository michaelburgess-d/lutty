import AVFoundation
import Foundation

public struct TimelineSegment: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let start: Double
    public let end: Double
    public let sourceStart: Double
    public let sourceEnd: Double
    public let startTime: CMTime
    public let endTime: CMTime
    public let sourceStartTime: CMTime
    public let sourceEndTime: CMTime
    public let isGap: Bool

    init(id: UUID, start: Double, end: Double, sourceStart: Double, sourceEnd: Double,
         startTime: CMTime, endTime: CMTime, sourceStartTime: CMTime, sourceEndTime: CMTime, isGap: Bool) {
        self.id = id
        self.start = start
        self.end = end
        self.sourceStart = sourceStart
        self.sourceEnd = sourceEnd
        self.startTime = startTime
        self.endTime = endTime
        self.sourceStartTime = sourceStartTime
        self.sourceEndTime = sourceEndTime
        self.isGap = isGap
    }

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

    /// Looks up an edited CMTime in the ordered segments returned by TimelineEdits.
    public static func containing(_ time: CMTime, in segments: [Self]) -> Self? {
        guard time.isNumeric, let last = segments.last else { return nil }
        if time == last.endTime { return last }
        var lower = segments.startIndex
        var upper = segments.endIndex
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if segments[middle].endTime <= time { lower = middle + 1 }
            else { upper = middle }
        }
        guard lower < segments.endIndex, segments[lower].startTime <= time else { return nil }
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
        let startValue: Int64?
        let startTimeScale: Int32?
        var disposition: Disposition

        init(id: UUID, start: Double, startTime: CMTime? = nil, disposition: Disposition) {
            self.id = id
            if let startTime, startTime.isNumeric, startTime.timescale > 0 {
                self.start = startTime.seconds
                self.startValue = startTime.value
                self.startTimeScale = startTime.timescale
            } else {
                self.start = start
                self.startValue = nil
                self.startTimeScale = nil
            }
            self.disposition = disposition
        }

        func time(scale: CMTimeScale = TimelineEdits.timeScale) -> CMTime {
            if let startValue, let startTimeScale, startTimeScale > 0 {
                return CMTime(value: startValue, timescale: startTimeScale)
            }
            return TimelineEdits.roundedTime(start, scale: scale)
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id && lhs.disposition == rhs.disposition && lhs.time() == rhs.time()
        }
    }

    private static let firstSectionID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
    /// Divisible by 24000, 30000, 60000, 120000 and standard integer rates (24, 25, 30, 48, 50, 60, 100, 120).
    public static let timeScale: CMTimeScale = 120_000

    private var sections = [Section(id: firstSectionID, start: 0, disposition: .keep)]
    public var rippleDelete = true

    public init() {}

    public var hasEdits: Bool { sections.count > 1 }

    public var changesPlayback: Bool { sections.contains { $0.disposition != .keep } }

    /// Converts seconds to CMTime by rounding to the nearest tick rather than truncating toward zero.
    public static func roundedTime(_ seconds: Double, scale: CMTimeScale = timeScale) -> CMTime {
        guard seconds.isFinite else { return .zero }
        let safeScale = max(1, scale)
        let ticks = (seconds * Double(safeScale)).rounded()
        guard let value = CMTimeValue(exactly: ticks) else { return .invalid }
        return CMTime(value: value, timescale: safeScale)
    }

    public func segments(sourceDuration: Double) -> [TimelineSegment] {
        guard sourceDuration.isFinite, sourceDuration > 0 else { return [] }
        let durationTime = Self.roundedTime(sourceDuration)
        var result: [TimelineSegment] = []
        var editedStart = 0.0
        var editedStartTime = CMTime.zero
        for (index, section) in sections.enumerated() {
            let next = index + 1
            let sourceStartTime = section.time()
            let sourceEnd = next < sections.count ? min(sections[next].start, sourceDuration) : sourceDuration
            let sourceEndTime = next < sections.count ? min(sections[next].time(), durationTime) : durationTime
            guard section.disposition != .remove, section.start < sourceEnd else { continue }
            let editedEnd = editedStart + (sourceEnd - section.start)
            let editedEndTime = editedStartTime + max(.zero, sourceEndTime - sourceStartTime)
            result.append(TimelineSegment(id: section.id, start: editedStart, end: editedEnd,
                                          sourceStart: section.start, sourceEnd: sourceEnd,
                                          startTime: editedStartTime, endTime: editedEndTime,
                                          sourceStartTime: sourceStartTime, sourceEndTime: sourceEndTime,
                                          isGap: section.disposition == .gap))
            editedStart = editedEnd
            editedStartTime = editedEndTime
        }
        return result
    }

    public func segments(sourceDuration: CMTime) -> [TimelineSegment] {
        guard sourceDuration.isNumeric, sourceDuration > .zero else { return [] }
        let scale = sourceDuration.timescale > 0 ? sourceDuration.timescale : Self.timeScale
        return segments(sourceDuration: sourceDuration, snappedBoundaries: sections.enumerated().map { index, section in
            index == 0 ? .zero : min(section.time(scale: scale), sourceDuration)
        })
    }

    private func segments(sourceDuration: CMTime, snappedBoundaries: [CMTime]) -> [TimelineSegment] {
        guard sourceDuration.isNumeric, sourceDuration > .zero else { return [] }
        var result: [TimelineSegment] = []
        var editedStartTime = CMTime.zero
        for (index, section) in sections.enumerated() {
            let next = index + 1
            let sourceStartTime = min(snappedBoundaries[index], sourceDuration)
            let sourceEndTime = next < sections.count ? min(snappedBoundaries[next], sourceDuration) : sourceDuration
            guard section.disposition != .remove, sourceStartTime < sourceEndTime else { continue }
            let editedEndTime = editedStartTime + (sourceEndTime - sourceStartTime)
            result.append(TimelineSegment(id: section.id, start: editedStartTime.seconds, end: editedEndTime.seconds,
                                          sourceStart: sourceStartTime.seconds, sourceEnd: sourceEndTime.seconds,
                                          startTime: editedStartTime, endTime: editedEndTime,
                                          sourceStartTime: sourceStartTime, sourceEndTime: sourceEndTime,
                                          isGap: section.disposition == .gap))
            editedStartTime = editedEndTime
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

    public func sourceTime(at editedTime: CMTime, sourceDuration: CMTime) -> CMTime? {
        guard let segment = TimelineSegment.containing(editedTime, in: segments(sourceDuration: sourceDuration)),
              !segment.isGap else { return nil }
        if editedTime == segment.endTime { return segment.sourceEndTime }
        return segment.sourceStartTime + (editedTime - segment.startTime)
    }

    public func editedTime(forSourceTime sourceTime: Double, sourceDuration: Double) -> Double? {
        let segments = segments(sourceDuration: sourceDuration)
        if let segment = segments.first(where: { sourceTime >= $0.sourceStart && sourceTime < $0.sourceEnd }) {
            return segment.isGap ? nil : segment.start + (sourceTime - segment.sourceStart)
        }
        guard let last = segments.last, !last.isGap, sourceTime == last.sourceEnd else { return nil }
        return last.end
    }

    public func editedTime(forSourceTime sourceTime: CMTime, sourceDuration: CMTime) -> CMTime? {
        let segments = segments(sourceDuration: sourceDuration)
        if let segment = segments.first(where: { sourceTime >= $0.sourceStartTime && sourceTime < $0.sourceEndTime }) {
            return segment.isGap ? nil : segment.startTime + (sourceTime - segment.sourceStartTime)
        }
        guard let last = segments.last, !last.isGap, sourceTime == last.sourceEndTime else { return nil }
        return last.endTime
    }

    public func isGap(at editedTime: Double, sourceDuration: Double) -> Bool {
        guard editedTime.isFinite, sections.contains(where: { $0.disposition == .gap }) else { return false }
        return TimelineSegment.containing(editedTime, in: segments(sourceDuration: sourceDuration))?.isGap == true
    }

    /// Split a playable section at an edited time. Pass a frameRate to snap the cut to a frame boundary.
    @discardableResult
    public mutating func split(at editedTime: Double, sourceDuration: Double,
                               frameRate: FrameRate? = nil) -> UUID? {
        guard editedTime.isFinite, sourceDuration.isFinite, sourceDuration > 0 else { return nil }
        guard let segment = TimelineSegment.containing(editedTime, in: segments(sourceDuration: sourceDuration)),
              !segment.isGap else { return nil }
        let sourceSeconds = segment.sourceStart + (editedTime - segment.start)
        let sourceTime = frameRate.map { Self.frameTime(near: sourceSeconds, rate: $0) }
            ?? Self.roundedTime(sourceSeconds)
        return insertCut(at: sourceTime, in: segment)
    }

    /// Split a playable section at an exact rational edited time already on a frame boundary.
    @discardableResult
    public mutating func split(at editedTime: CMTime, sourceDuration: CMTime) -> UUID? {
        guard editedTime.isNumeric,
              let segment = TimelineSegment.containing(editedTime, in: segments(sourceDuration: sourceDuration)),
              !segment.isGap else { return nil }
        let sourceTime = segment.sourceStartTime + (editedTime - segment.startTime)
        return insertCut(at: sourceTime, in: segment)
    }

    /// Split a playable section, snapping the cut to the video track's nearest sample timestamp.
    @discardableResult
    public mutating func split(at editedTime: Double, using frames: VideoFrameTimeline) async throws -> (id: UUID, time: CMTime)? {
        let sourceDuration = Self.roundedTime(frames.duration)
        let boundaries = try await snappedSectionBoundaries(using: frames, sourceDuration: sourceDuration)
        let current = segments(sourceDuration: sourceDuration, snappedBoundaries: boundaries)
        guard let segment = TimelineSegment.containing(editedTime, in: current), !segment.isGap else { return nil }
        let rawSource = segment.sourceStart + (editedTime - segment.start)
        let snapped = try await Self.nearestSampleTime(to: rawSource, in: frames)
        guard let id = insertCut(at: snapped, in: segment) else { return nil }
        return (id, segment.startTime + (snapped - segment.sourceStartTime))
    }

    private mutating func insertCut(at sourceTime: CMTime, in segment: TimelineSegment) -> UUID? {
        guard sourceTime.isNumeric, sourceTime > segment.sourceStartTime, sourceTime < segment.sourceEndTime,
              let index = sections.firstIndex(where: { $0.id == segment.id }) else { return nil }
        let id = UUID()
        sections.insert(Section(id: id, start: sourceTime.seconds, startTime: sourceTime, disposition: .keep), at: index + 1)
        return id
    }

    /// Steps across the edited timeline by an exact number of frames, hopping over removed sections.
    public func steppedEditedTime(from editedTime: CMTime, by frames: Int,
                                  using timeline: VideoFrameTimeline) async throws -> CMTime? {
        let sourceDuration = Self.roundedTime(timeline.duration)
        guard sourceDuration > .zero else { return nil }
        let snappedBoundaries = try await snappedSectionBoundaries(using: timeline, sourceDuration: sourceDuration)
        let segments = segments(sourceDuration: sourceDuration, snappedBoundaries: snappedBoundaries)
        guard let firstSegment = segments.first, let lastSegment = segments.last else { return nil }

        let gapStep = FrameRate.matching(timeline.fps).frameDuration
        var cursor = min(max(editedTime, firstSegment.startTime), lastSegment.endTime)

        func segmentIndex(for time: CMTime) -> Int {
            if time <= firstSegment.startTime { return 0 }
            if time >= lastSegment.endTime { return segments.count - 1 }
            return segments.firstIndex { $0.startTime <= time && time < $0.endTime } ?? (segments.count - 1)
        }

        func firstSample(in segment: TimelineSegment) async throws -> CMTime {
            var sample = try await timeline.steppedTimestamp(from: Self.sampleProbe(segment.sourceStartTime), by: 0)
            if sample < segment.sourceStartTime {
                let next = try await timeline.steppedTimestamp(from: Self.sampleProbe(sample), by: 1)
                if next < segment.sourceEndTime { sample = next }
            }
            return sample
        }

        func lastSample(in segment: TimelineSegment) async throws -> CMTime {
            var sample = try await timeline.steppedTimestamp(from: Self.sampleProbe(segment.sourceEndTime), by: 0)
            if sample >= segment.sourceEndTime {
                let previous = try await timeline.steppedTimestamp(from: Self.sampleProbe(sample), by: -1)
                if previous >= segment.sourceStartTime { sample = previous }
            }
            return sample
        }

        func currentSample(at time: CMTime, in segment: TimelineSegment) async throws -> CMTime {
            let sourcePos = segment.sourceStartTime + (time - segment.startTime)
            var sample = try await timeline.steppedTimestamp(from: Self.sampleProbe(sourcePos), by: 0)
            if sample >= segment.sourceEndTime {
                let previous = try await timeline.steppedTimestamp(from: Self.sampleProbe(sample), by: -1)
                if previous >= segment.sourceStartTime { sample = previous }
            } else if sample < segment.sourceStartTime {
                let next = try await timeline.steppedTimestamp(from: Self.sampleProbe(sample), by: 1)
                if next < segment.sourceEndTime { sample = next }
            }
            return sample
        }

        if frames == 0 {
            let index = segmentIndex(for: cursor)
            let segment = segments[index]
            guard !segment.isGap else { return cursor }
            let sample = try await currentSample(at: cursor, in: segment)
            return segment.startTime + (sample - segment.sourceStartTime)
        }

        let direction = frames > 0 ? 1 : -1
        for _ in 0..<frames.magnitude {
            let index = segmentIndex(for: cursor)
            let segment = segments[index]
            if segment.isGap {
                if direction > 0 {
                    let next = cursor + gapStep
                    if next < segment.endTime {
                        cursor = next
                    } else if index + 1 < segments.count {
                        let following = segments[index + 1]
                        if following.isGap {
                            cursor = following.startTime
                        } else {
                            let sample = try await firstSample(in: following)
                            cursor = following.startTime + (sample - following.sourceStartTime)
                        }
                    } else {
                        cursor = max(segment.startTime, segment.endTime - gapStep)
                        break
                    }
                } else {
                    let previous = cursor - gapStep
                    if previous >= segment.startTime {
                        cursor = previous
                    } else if index > 0 {
                        let preceding = segments[index - 1]
                        if preceding.isGap {
                            cursor = max(preceding.startTime, preceding.endTime - gapStep)
                        } else {
                            let sample = try await lastSample(in: preceding)
                            cursor = preceding.startTime + (sample - preceding.sourceStartTime)
                        }
                    } else {
                        cursor = segment.startTime
                        break
                    }
                }
                continue
            }

            let sample = try await currentSample(at: cursor, in: segment)
            let stepped = try await timeline.steppedTimestamp(from: Self.sampleProbe(sample), by: direction)
            if direction > 0 {
                if stepped > sample, stepped < segment.sourceEndTime {
                    cursor = segment.startTime + (stepped - segment.sourceStartTime)
                } else if index + 1 < segments.count {
                    let following = segments[index + 1]
                    if following.isGap {
                        cursor = following.startTime
                    } else {
                        let nextFirst = try await firstSample(in: following)
                        cursor = following.startTime + (nextFirst - following.sourceStartTime)
                    }
                } else {
                    cursor = segment.startTime + (sample - segment.sourceStartTime)
                    break
                }
            } else {
                if stepped < sample, stepped >= segment.sourceStartTime {
                    cursor = segment.startTime + (stepped - segment.sourceStartTime)
                } else if index > 0 {
                    let preceding = segments[index - 1]
                    if preceding.isGap {
                        cursor = max(preceding.startTime, preceding.endTime - gapStep)
                    } else {
                        let prevLast = try await lastSample(in: preceding)
                        cursor = preceding.startTime + (prevLast - preceding.sourceStartTime)
                    }
                } else {
                    cursor = segment.startTime + (sample - segment.sourceStartTime)
                    break
                }
            }
        }
        return cursor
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
                let snapped = Self.roundedTime(time)
                next.sections.insert(Section(id: UUID(), start: snapped.seconds, startTime: snapped, disposition: .keep),
                                     at: previous + 1)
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
        try await asset(from: MediaFormats.prepareVideoAsset(url))
    }

    package func asset(from original: AVURLAsset) async throws -> AVAsset {
        guard changesPlayback else { return original }
        let sourceDuration = try await original.load(.duration)
        let videoTracks = try await original.loadTracks(withMediaType: .video)
        guard let primaryVideo = videoTracks.first else { throw LuttyError.message("This file has no video track.") }
        let (videoScale, nominalRate, videoSegments) = try await primaryVideo.load(
            .naturalTimeScale, .nominalFrameRate, .segments)
        let videoEdits = videoSegments.filter { !$0.isEmpty }.map(\.timeMapping)
        let snappedBoundaries: [CMTime] = sections.enumerated().map { index, section in
            if index == 0 { return .zero }
            let raw = section.time(scale: max(videoScale, Self.timeScale))
            let snapped = Self.snapToVideoSample(raw, track: primaryVideo, edits: videoEdits,
                                                 nominalFrameRate: nominalRate, sourceDuration: sourceDuration)
            return min(max(.zero, snapped), sourceDuration)
        }
        let segments = segments(sourceDuration: sourceDuration, snappedBoundaries: snappedBoundaries)
        let audio = try await original.loadTracks(withMediaType: .audio)
        let composition = AVMutableComposition()
        for sourceTrack in [primaryVideo] + audio {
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
                let targetStart = segment.startTime
                let targetEnd = segment.endTime
                let sourceStart = segment.sourceStartTime
                let sourceEnd = segment.sourceEndTime
                let available = CMTimeRange(start: sourceStart, end: sourceEnd).intersection(timeRange)
                if !segment.isGap, available.isValid, available.duration > .zero {
                    let insertion = targetStart + (available.start - sourceStart)
                    let contentStart = min(insertion, targetEnd)
                    Self.appendEmpty(to: &trackSegments, from: targetStart, to: contentStart)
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
        MediaFormats.retainVideoLease(from: original, in: composition)
        return composition
    }

    func gapRanges(sourceDuration: CMTime) -> [CMTimeRange] {
        segments(sourceDuration: sourceDuration).filter(\.isGap).map {
            CMTimeRange(start: $0.startTime, end: $0.endTime)
        }
    }

    private func snappedSectionBoundaries(using timeline: VideoFrameTimeline,
                                          sourceDuration: CMTime) async throws -> [CMTime] {
        var boundaries: [CMTime] = []
        boundaries.reserveCapacity(sections.count)
        for (index, section) in sections.enumerated() {
            if index == 0 {
                boundaries.append(.zero)
                continue
            }
            let raw = section.time()
            let snapped = try await Self.nearestSampleTime(to: raw.seconds, in: timeline)
            boundaries.append(min(max(.zero, snapped), sourceDuration))
        }
        return boundaries
    }

    // The playback API accepts seconds and probes at nanosecond precision. Bias an exact
    // sample time by one tick so its Double representation cannot select the preceding sample.
    private static func sampleProbe(_ time: CMTime) -> Double {
        (time.seconds + 1e-9).nextUp
    }

    private static func nearestSampleTime(to sourceSeconds: Double, in timeline: VideoFrameTimeline) async throws -> CMTime {
        let earlier = try await timeline.steppedTimestamp(from: sourceSeconds, by: 0)
        let later = try await timeline.steppedTimestamp(from: Self.sampleProbe(earlier), by: 1)
        return abs(earlier.seconds - sourceSeconds) <= abs(later.seconds - sourceSeconds) ? earlier : later
    }

    private static func snapToVideoSample(_ time: CMTime, track: AVAssetTrack, edits: [CMTimeMapping],
                                          nominalFrameRate: Float, sourceDuration: CMTime) -> CMTime {
        if !edits.isEmpty {
            let probe = time + CMTime(value: 1, timescale: 1_000_000_000)
            let editIndex = edits.lastIndex { $0.target.start <= probe } ?? 0
            let edit = edits[editIndex]
            let clamped = min(max(probe, edit.target.start), edit.target.end)
            let mediaTime = CMTimeMapTimeFromRangeToRange(clamped, fromRange: edit.target, toRange: edit.source)
            if let cursor = track.makeSampleCursor(presentationTimeStamp: mediaTime) {
                if cursor.presentationTimeStamp < edit.source.start {
                    _ = cursor.stepInPresentationOrder(byCount: 1)
                } else if cursor.presentationTimeStamp >= edit.source.end {
                    _ = cursor.stepInPresentationOrder(byCount: -1)
                }
                if edit.source.containsTime(cursor.presentationTimeStamp) {
                    let earlier = CMTimeMapTimeFromRangeToRange(cursor.presentationTimeStamp,
                                                                fromRange: edit.source, toRange: edit.target)
                    var later = earlier
                    if cursor.stepInPresentationOrder(byCount: 1) != 0,
                       edit.source.containsTime(cursor.presentationTimeStamp) {
                        later = CMTimeMapTimeFromRangeToRange(cursor.presentationTimeStamp,
                                                              fromRange: edit.source, toRange: edit.target)
                    } else if editIndex + 1 < edits.count {
                        let nextEdit = edits[editIndex + 1]
                        if let nextCursor = track.makeSampleCursor(presentationTimeStamp: nextEdit.source.start),
                           nextEdit.source.containsTime(nextCursor.presentationTimeStamp) {
                            later = CMTimeMapTimeFromRangeToRange(nextCursor.presentationTimeStamp,
                                                                  fromRange: nextEdit.source, toRange: nextEdit.target)
                        }
                    } else {
                        later = sourceDuration
                    }
                    let earlierDiff = abs((earlier - time).seconds)
                    let laterDiff = abs((later - time).seconds)
                    return earlierDiff <= laterDiff ? earlier : later
                }
            }
        }
        guard nominalFrameRate.isFinite, nominalFrameRate > 0 else { return time }
        let rate = FrameRate.matching(Double(nominalFrameRate))
        return frameTime(near: time.seconds, rate: rate)
    }

    private static func frameTime(near seconds: Double, rate: FrameRate) -> CMTime {
        let ticks = (seconds * rate.value).rounded() * Double(rate.denominator)
        guard let value = CMTimeValue(exactly: ticks), let scale = CMTimeScale(exactly: rate.numerator) else { return .invalid }
        return CMTime(value: value, timescale: scale)
    }

    private static func appendEmpty(to trackSegments: inout [AVCompositionTrackSegment], from start: CMTime, to end: CMTime) {
        guard end > start else { return }
        trackSegments.append(AVCompositionTrackSegment(timeRange: CMTimeRange(start: start, end: end)))
    }
}

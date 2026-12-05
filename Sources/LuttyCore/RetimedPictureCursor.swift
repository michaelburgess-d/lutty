import CoreMedia
import CoreVideo
import Foundation

/// Walks a snapped, contiguous edited timeline from zero on one exact frame grid.
/// Use on the decoder's serial queue. A thrown error ends the cursor's use.
final class RetimedPictureCursor {
    struct Sample {
        let time: CMTime
        let pixels: CVPixelBuffer
    }

    struct Frame {
        let editedTime: CMTime
        /// The time requested from the original asset. Nil in a gap.
        let sourceTime: CMTime?
        /// The selected original picture. Nil means black.
        let sample: Sample?
        let sectionID: UUID
        /// Owning source section for the displayed picture, or nil when no picture is shown.
        var pictureOwner: UUID? { sample == nil ? nil : sectionID }
    }

    private let segments: [TimelineSegment]
    private let sourceGaps: [CMTimeRange]
    private let frameDuration: CMTime
    private let end: CMTime
    private let isAborted: () -> Bool
    private let readSample: () throws -> Sample?

    private var segmentIndex = 0
    private var sourceGapIndex = 0
    private var precedingGapEnd = CMTime.zero
    private var nextEditedTime = CMTime.zero
    private var lastRequestedTime: CMTime?
    private var previous: Sample?
    private var following: Sample?
    private var sourceEnded = false

    /// The feed returns decoded pictures in strictly increasing presentation order, in the
    /// original asset's timeline coordinates. Preserve the video track's leading offset and
    /// supply only pictures from its available media. Nil is end of stream. Throw on reader failure.
    /// The last eligible sample holds through a section if the feed runs out.
    init(segments: [TimelineSegment], frameDuration: CMTime, sourceGaps: [CMTimeRange] = [],
         truncateAt: CMTime? = nil,
         isAborted: @escaping () -> Bool = { false }, readSample: @escaping () throws -> Sample?) throws {
        guard Self.isExactTime(frameDuration), frameDuration > .zero else {
            throw LuttyError.message("Retimed picture requires a positive, exact output frame duration.")
        }
        if let truncateAt, !Self.isExactTime(truncateAt) || truncateAt < .zero {
            throw LuttyError.message("Retimed picture requires an exact, nonnegative truncation time.")
        }

        var editedEnd = CMTime.zero
        var sourceEnd = CMTime.zero
        for segment in segments {
            guard Self.isExactTime(segment.startTime), Self.isExactTime(segment.endTime),
                  Self.isExactTime(segment.sourceStartTime), Self.isExactTime(segment.sourceEndTime),
                  segment.startTime == editedEnd, segment.endTime > editedEnd,
                  segment.sourceStartTime >= sourceEnd else {
                throw LuttyError.message("Retimed picture segments must be contiguous in edited time and ordered in source time.")
            }
            let validSourceSpan = segment.kind == .freeze ? segment.sourceEndTime == segment.sourceStartTime
                : segment.sourceEndTime > segment.sourceStartTime
            guard validSourceSpan else {
                throw LuttyError.message("Retimed picture segment has an invalid source span.")
            }
            editedEnd = segment.endTime
            sourceEnd = segment.sourceEndTime
        }

        guard sourceGaps.allSatisfy({ $0.isValid && !$0.isEmpty && Self.isExactTime($0.start) && Self.isExactTime($0.end) }) else {
            throw LuttyError.message("Retimed picture source gaps need exact start and end times.")
        }
        self.segments = segments
        self.sourceGaps = sourceGaps.sorted { $0.start < $1.start }
        self.frameDuration = frameDuration
        end = min(editedEnd, truncateAt ?? editedEnd)
        self.isAborted = isAborted
        self.readSample = readSample
    }

    func next() throws -> Frame? {
        let editedTime = nextEditedTime
        guard Self.isExactTime(editedTime) else {
            throw LuttyError.message("Retimed picture output time could not be represented exactly.")
        }
        guard editedTime < end else { return nil }
        try checkCancellation()

        while segments[segmentIndex].endTime <= editedTime {
            try checkCancellation()
            segmentIndex += 1
        }
        let segment = segments[segmentIndex]
        let frame: Frame
        if segment.kind == .gap {
            frame = Frame(editedTime: editedTime, sourceTime: nil, sample: nil, sectionID: segment.sectionID)
        } else {
            let requested = segment.sourceTime(at: editedTime)
            guard Self.isExactTime(requested), requested >= segment.sourceStartTime,
                  segment.kind == .freeze ? requested == segment.sourceStartTime : requested < segment.sourceEndTime,
                  requested >= (lastRequestedTime ?? .zero) else {
                throw LuttyError.message("Retimed picture source time is invalid or moved backward.")
            }
            while sourceGapIndex < sourceGaps.count, sourceGaps[sourceGapIndex].end <= requested {
                precedingGapEnd = max(precedingGapEnd, sourceGaps[sourceGapIndex].end)
                sourceGapIndex += 1
            }
            let sample = if sourceGapIndex < sourceGaps.count, sourceGaps[sourceGapIndex].containsTime(requested) {
                Optional<Sample>.none
            } else {
                try selectSample(at: requested, sectionStart: max(segment.sourceStartTime, precedingGapEnd))
            }
            lastRequestedTime = requested
            frame = Frame(editedTime: editedTime, sourceTime: requested, sample: sample, sectionID: segment.sectionID)
        }

        // Exact addition keeps every tick on the grid anchored at zero, including after joins.
        nextEditedTime = TimelineTimeMath.add(editedTime, frameDuration)
        return frame
    }

    private func selectSample(at requested: CMTime, sectionStart: CMTime) throws -> Sample? {
        // An exact hit needs no lookahead. Repeated requests in a freeze reuse this buffer.
        while previous?.time != requested {
            if following == nil && !sourceEnded {
                try checkCancellation()
                let sample = try readSample()
                try checkCancellation()
                if let sample {
                    guard TimelineTimeMath.isTimelineTime(sample.time),
                          previous.map({ sample.time > $0.time }) ?? true else {
                        throw LuttyError.message("Retimed picture decoder must provide increasing original presentation timestamps.")
                    }
                    following = sample
                } else {
                    sourceEnded = true
                }
            }
            guard let following, following.time <= requested else { break }
            previous = following
            self.following = nil
        }
        // A decoded picture before the cut, or a future picture after a track lead, cannot fill this tick.
        guard let previous, previous.time >= sectionStart else { return nil }
        return previous
    }

    private static func isExactTime(_ time: CMTime) -> Bool {
        TimelineTimeMath.isTimelineTime(time) && !time.hasBeenRounded
    }

    private func checkCancellation() throws {
        if isAborted() { throw CancellationError() }
    }
}

import AVFoundation
import CoreAudio
import Foundation
import LuttyAudio
import os

/// The volume of each shot over the edited timeline, as linear gain.
///
/// It scales the decoded audio at the same point as the cut fades, before any processing, in every path: preview,
/// export, loudness, Match Audio, Reel and Composite. `isActive` is false when every shot with sound is at 0 dB, and
/// then no path touches a sample.
package struct ShotLevels: Equatable, Sendable {
    /// Half the ramp at a straight split. Every other cut already fades through zero or overlaps.
    static let rampHalfSeconds = 0.010

    private struct Shot: Equatable, Sendable {
        let start: CMTime
        let gain: Float
        /// Half the length of the ramp centred on `start`, in seconds. Zero for a step.
        let rampHalf: Double
    }

    private var shots: [Shot] = []

    /// Every shot at 0 dB.
    package static let none = ShotLevels()

    package var isActive: Bool { !shots.isEmpty }

    private init() {}

    /// `timeline` supplies the volumes when the segments are cached and may hold earlier ones.
    package init(segments: [TimelineSegment], timeline: TimelineEdits? = nil) {
        func isHeard(_ segment: TimelineSegment) -> Bool { segment.kind == .clip && segment.audioMode != .mute }
        var shots: [Shot] = []
        var previous: TimelineSegment?
        for segment in segments {
            let volume = timeline.map { $0.shotVolume(segmentID: segment.sectionID) ?? 0 } ?? segment.gainDB
            let gain: Float = isHeard(segment) && volume != 0 ? Float(pow(10, volume / 20)) : 1
            var rampHalf = 0.0
            if let previous, let last = shots.last, last.gain != gain, isHeard(previous), isHeard(segment),
               Self.playsThrough(previous, segment) {
                rampHalf = min(Self.rampHalfSeconds, (previous.endTime - previous.startTime).seconds / 2,
                               (segment.endTime - segment.startTime).seconds / 2)
            }
            shots.append(Shot(start: segment.startTime, gain: gain, rampHalf: max(0, rampHalf)))
            previous = segment
        }
        if shots.contains(where: { $0.gain != 1 }) { self.shots = shots }
    }

    /// Whether two shots meet at a split that leaves the sound running, with no fade. `RetimedAudioPlan` merges the
    /// same pairs, and `AudioEditing.boundaryJoins` leaves them out.
    private static func playsThrough(_ left: TimelineSegment, _ right: TimelineSegment) -> Bool {
        func rate(_ segment: TimelineSegment) -> RationalRate? { segment.rationalRate.flatMap { $0.isUnit ? nil : $0 } }
        return left.ramp == nil && right.ramp == nil && rate(left) == rate(right) && left.audioMode == right.audioMode
            && abs((right.sourceStartTime - left.sourceEndTime).seconds) < 1e-6
    }

    /// The levels on one sample grid.
    struct Envelope: Equatable, Sendable {
        fileprivate struct Point: Equatable, Sendable {
            let frame: Int64
            let gain: Float
            let rampHalf: Int64
        }

        fileprivate var points: [Point] = []

        var isActive: Bool { !points.isEmpty }

        /// The shot at `frame`. Frames outside the timeline belong to its first or last shot.
        private func index(at frame: Int64) -> Int {
            var lower = 0
            var upper = points.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if points[middle].frame <= frame { lower = middle + 1 } else { upper = middle }
            }
            return max(0, lower - 1)
        }

        func gain(at frame: Int64) -> Float {
            guard isActive else { return 1 }
            let index = index(at: frame)
            for join in [index, index + 1] where points.indices.contains(join) && join > 0 {
                let point = points[join]
                guard point.rampHalf > 0, frame >= point.frame - point.rampHalf,
                      frame < point.frame + point.rampHalf else { continue }
                let progress = (Double(frame - (point.frame - point.rampHalf)) + 0.5) / Double(2 * point.rampHalf)
                return points[join - 1].gain + (point.gain - points[join - 1].gain) * Float(progress)
            }
            return points[index].gain
        }

        /// The gain that holds from `frame`, and the first frame it may not cover. Nil inside a ramp.
        func steadyGain(at frame: Int64) -> (gain: Float, end: Int64)? {
            guard isActive else { return (1, .max) }
            let index = index(at: frame)
            let point = points[index]
            if index > 0, frame < point.frame + point.rampHalf { return nil }
            guard points.indices.contains(index + 1) else { return (point.gain, .max) }
            let end = points[index + 1].frame - points[index + 1].rampHalf
            return frame < end ? (point.gain, end) : nil
        }

        /// The whole-shot gains on both sides of a join. A join can be placed a frame from the shot's own start.
        func gains(aroundJoin frame: Int64) -> (before: Float, after: Float) {
            guard isActive else { return (1, 1) }
            let index = index(at: frame + 2)
            guard index > 0, abs(points[index].frame - frame) <= 2 else { return (points[index].gain, points[index].gain) }
            return (points[index - 1].gain, points[index].gain)
        }
    }

    func envelope(rate: Double) -> Envelope {
        guard isActive else { return Envelope() }
        return Envelope(points: shots.map {
            .init(frame: AudioExportRenderer.frameIndex(of: $0.start, rate: rate) ?? 0, gain: $0.gain,
                  rampHalf: Int64(($0.rampHalf * rate).rounded(.down)))
        })
    }
}

/// The shot volumes a playing preview uses. The app changes them while readers run on other threads.
package final class LiveShotLevels: Sendable {
    private let state: OSAllocatedUnfairLock<(levels: ShotLevels, version: UInt64)>

    init(_ levels: ShotLevels) { state = OSAllocatedUnfairLock(initialState: (levels, 1)) }

    var levels: ShotLevels { state.withLock { $0.levels } }
    fileprivate var latest: (levels: ShotLevels, version: UInt64) { state.withLock { $0 } }

    /// Returns whether the levels changed.
    @discardableResult
    func update(_ levels: ShotLevels) -> Bool {
        state.withLock { state in
            guard state.levels != levels else { return false }
            state = (levels, state.version &+ 1)
            return true
        }
    }
}

/// Applies shot volumes to one stream of audio. A change made during playback moves to its new value over 10 ms.
package struct ShotLevelGain {
    private static let changeSeconds = 0.010

    private let rate: Double
    /// The edited frames of the shots this stream plays. A stream that runs past its cut keeps its own shot's volume.
    private let bounds: Range<Int64>?
    private let live: LiveShotLevels?
    private var version: UInt64 = 0
    private var current: ShotLevels.Envelope
    private var previous: ShotLevels.Envelope?
    private var changeStart: Int64 = 0
    private let changeFrames: Int64

    package init(_ levels: ShotLevels, live: LiveShotLevels? = nil, rate: Double, bounds: Range<Int64>? = nil) {
        self.rate = rate
        self.bounds = bounds
        self.live = live
        changeFrames = max(1, Int64((Self.changeSeconds * rate).rounded()))
        if let live {
            let latest = live.latest
            version = latest.version
            current = latest.levels.envelope(rate: rate)
        } else {
            current = levels.envelope(rate: rate)
        }
    }

    package var isActive: Bool { current.isActive || previous != nil }

    /// Takes a change made since the last block. Call it once per block, with the block's first frame.
    mutating func refresh(at frame: Int64) {
        if previous != nil, frame < changeStart || frame >= changeStart + changeFrames { previous = nil }
        guard let live, previous == nil else { return }
        let latest = live.latest
        guard latest.version != version else { return }
        version = latest.version
        previous = current
        current = latest.levels.envelope(rate: rate)
        changeStart = frame
    }

    private func progress(at frame: Int64) -> Float {
        min(1, max(0, (Float(frame - changeStart) + 0.5) / Float(changeFrames)))
    }

    private func inBounds(_ frame: Int64) -> Int64 {
        guard let bounds, !bounds.isEmpty else { return frame }
        return min(max(frame, bounds.lowerBound), bounds.upperBound - 1)
    }

    private func gain(at frame: Int64) -> Float {
        let held = inBounds(frame)
        let gain = current.gain(at: held)
        guard let previous else { return gain }
        let old = previous.gain(at: held)
        return old + (gain - old) * progress(at: frame)
    }

    /// The whole-shot gains on both sides of a join, as heard at `frame`.
    func gains(aroundJoin join: Int64, at frame: Int64) -> (before: Float, after: Float) {
        let new = current.gains(aroundJoin: join)
        guard let previous else { return new }
        let old = previous.gains(aroundJoin: join)
        let progress = progress(at: frame)
        return (old.before + (new.before - old.before) * progress, old.after + (new.after - old.after) * progress)
    }

    /// Calls `scale` with each range of block frames that isn't at unity, and its gain.
    private func forEachGain(frames: Int, start: Int64, _ scale: (Range<Int>, Float) -> Void) {
        var offset = 0
        while offset < frames {
            let frame = start + Int64(offset)
            let changes = previous != nil && frame < changeStart + changeFrames
            let held = inBounds(frame)
            if !changes, let steady = current.steadyGain(at: held) {
                // Outside the bounds the held frame doesn't move, so step to the bounds' edge.
                let end = bounds.map { frame < $0.lowerBound ? $0.lowerBound
                    : frame >= $0.upperBound ? Int64.max : steady.end } ?? steady.end
                // The last shot has no end, and a decoder's priming can start before zero.
                let left = Int64(frames - offset)
                let count = Int(end == .max ? left : min(left, end - frame))
                if steady.gain != 1 { scale(offset..<(offset + count), steady.gain) }
                offset += count
            } else {
                scale(offset..<(offset + 1), gain(at: frame))
                offset += 1
            }
        }
    }

    /// Scales interleaved frames that start at edited frame `start`.
    package func apply(to samples: UnsafeMutablePointer<Float>, channels: Int, frames: Int, start: Int64) {
        guard isActive, channels > 0 else { return }
        forEachGain(frames: frames, start: start) { range, gain in
            for sample in (range.lowerBound * channels)..<(range.upperBound * channels) { samples[sample] *= gain }
        }
    }

    func apply(to buffers: UnsafeMutableAudioBufferListPointer, frames: Int, start: Int64) {
        guard isActive else { return }
        for buffer in buffers {
            let channels = Int(buffer.mNumberChannels)
            guard channels > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            apply(to: data, channels: channels,
                  frames: min(frames, Int(buffer.mDataByteSize) / (channels * MemoryLayout<Float>.size)), start: start)
        }
    }
}

/// A preview feed whose audio needs only the shot volumes. Its samples pass through untouched while every shot is
/// at 0 dB.
final class ShotLevelFeed: AudioPreviewFeed {
    private let base: AudioPreviewFeed
    private let live: LiveShotLevels
    private let rate: Double
    private let channels: Int

    init(_ base: AudioPreviewFeed, live: LiveShotLevels, rate: Double, channels: Int) {
        self.base = base
        self.live = live
        self.rate = rate
        self.channels = channels
    }

    func start(at frame: Int64) throws -> AudioPreviewFeedReader {
        Reader(try base.start(at: frame), levels: ShotLevelGain(.none, live: live, rate: rate), channels: channels)
    }

    private final class Reader: AudioPreviewFeedReader {
        private let base: AudioPreviewFeedReader
        private var levels: ShotLevelGain
        private let channels: Int
        private var scratch: [Float] = []

        init(_ base: AudioPreviewFeedReader, levels: ShotLevelGain, channels: Int) {
            self.base = base
            self.levels = levels
            self.channels = channels
        }

        func next(_ body: (UnsafeBufferPointer<Float>, Int64) throws -> Void) throws -> Bool {
            try base.next { samples, start in
                levels.refresh(at: start)
                guard levels.isActive, let source = samples.baseAddress else { return try body(samples, start) }
                if scratch.count < samples.count { scratch = [Float](repeating: 0, count: samples.count) }
                try scratch.withUnsafeMutableBufferPointer { buffer in
                    let data = buffer.baseAddress!
                    data.update(from: source, count: samples.count)
                    levels.apply(to: data, channels: channels, frames: samples.count / channels, start: start)
                    try body(UnsafeBufferPointer(start: data, count: samples.count), start)
                }
            }
        }

        func prepareToRetire() { base.prepareToRetire() }
        func cancel() { base.cancel() }
    }
}

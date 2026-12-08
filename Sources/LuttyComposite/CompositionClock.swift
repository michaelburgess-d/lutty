import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Identifier of one logical source slot in a multi-source composition
/// (for example `"camera"`, `"focus"`, `"secondary"`, `"background"`, or a custom source ID).
public struct SourceSlotID: RawRepresentable, Hashable, Codable, Sendable,
                            ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }

    public var description: String { rawValue }
}

/// Behaviour of a source slot once the master timeline reaches or passes the end of its edited duration.
public enum SourceEndPolicy: String, Codable, Equatable, Hashable, Sendable {
    /// Keep displaying the source's final playable frame past its edited end.
    case holdLastFrame
    /// Drop the slot from active sources so the underlying canvas or background shows through.
    case showBackground
}

/// Resolved source-timeline sample position for one active slot at a master timestamp.
public struct SourceSampleTime: Equatable, Sendable {
    /// Timestamp in the source asset's native timeline.
    public let sourceTime: CMTime
    /// Timestamp in the source's local edited timeline (`masterTime - masterOffset`, clamped when holding).
    public let localEditedTime: CMTime
    /// Active segment identifier within the source's `TimelineTimeMap`, when available.
    public let segmentID: UUID?
    /// Instantaneous playback rate (`0` for freeze frames and held terminal frames; `> 0` for playing clips).
    public let instantaneousRate: Double
    /// True when the master clock is at or past the source's edited end and `.holdLastFrame` is active.
    public let isHeld: Bool
    /// True when the active sample originates from a `.freeze` segment in the source's `TimelineTimeMap`.
    public let isFrozen: Bool

    public init(
        sourceTime: CMTime,
        localEditedTime: CMTime,
        segmentID: UUID? = nil,
        instantaneousRate: Double = 1,
        isHeld: Bool = false,
        isFrozen: Bool = false
    ) {
        self.sourceTime = sourceTime
        self.localEditedTime = localEditedTime
        self.segmentID = segmentID
        self.instantaneousRate = instantaneousRate
        self.isHeld = isHeld
        self.isFrozen = isFrozen
    }
}

/// Placement and timing rules for a single source slot on a shared master composition clock.
public struct CompositionSourceTimeline: Equatable, Sendable {
    public let slotID: SourceSlotID
    public let timeMap: TimelineTimeMap
    /// Master timeline timestamp where this source's edited time `0` begins.
    /// Positive offsets delay entry; negative offsets pre-roll the source before master `0`.
    public let masterOffset: CMTime
    /// Policy applied at and beyond `masterOffset + timeMap.editedDuration`.
    public let endPolicy: SourceEndPolicy

    public init(
        slotID: SourceSlotID,
        timeMap: TimelineTimeMap,
        masterOffset: CMTime = .zero,
        endPolicy: SourceEndPolicy = .showBackground
    ) {
        self.slotID = slotID
        self.timeMap = timeMap
        self.masterOffset = masterOffset
        self.endPolicy = endPolicy
    }

    /// Convenience initializer for a single unedited linear source of `sourceDuration`.
    public init(
        slotID: SourceSlotID,
        sourceDuration: CMTime,
        masterOffset: CMTime = .zero,
        endPolicy: SourceEndPolicy = .showBackground,
        conformedFrameRate: FrameRate? = nil
    ) {
        let segments: [TimelineSegment]
        if TimelineTimeMath.isTimelineTime(sourceDuration), sourceDuration > .zero {
            segments = [
                TimelineSegment(
                    kind: .clip,
                    startTime: .zero,
                    endTime: sourceDuration,
                    sourceStartTime: .zero,
                    sourceEndTime: sourceDuration
                ),
            ]
        } else {
            segments = []
        }
        let map = TimelineTimeMap(
            segments: segments,
            sourceDuration: max(.zero, sourceDuration),
            conformedFrameRate: conformedFrameRate
        )
        self.init(slotID: slotID, timeMap: map, masterOffset: masterOffset, endPolicy: endPolicy)
    }

    /// Exclusive master end timestamp (`masterOffset + timeMap.editedDuration`), or `.invalid` if not numeric.
    public var masterEnd: CMTime {
        guard TimelineTimeMath.isTimelineTime(masterOffset),
              TimelineTimeMath.isTimelineTime(timeMap.editedDuration) else {
            return .invalid
        }
        return TimelineTimeMath.add(masterOffset, timeMap.editedDuration)
    }

    /// Resolves this source at `masterTime`, returning `nil` before entry, inside a `.gap`,
    /// or after the edited duration when `endPolicy == .showBackground`.
    public func sampleTime(at masterTime: CMTime) -> SourceSampleTime? {
        guard TimelineTimeMath.isTimelineTime(masterTime),
              TimelineTimeMath.isTimelineTime(masterOffset),
              TimelineTimeMath.isTimelineTime(timeMap.editedDuration),
              timeMap.editedDuration > .zero else {
            return nil
        }

        let localTime = TimelineTimeMath.offset(.zero, from: masterOffset, to: masterTime)
        guard TimelineTimeMath.isTimelineTime(localTime), localTime >= .zero else {
            return nil
        }

        if localTime < timeMap.editedDuration {
            guard let sample = timeMap.primarySample(atEditedTime: localTime),
                  sample.kind != .gap,
                  TimelineTimeMath.isTimelineTime(sample.sourceTime) else {
                return nil
            }
            return SourceSampleTime(
                sourceTime: sample.sourceTime,
                localEditedTime: localTime,
                segmentID: sample.segmentID,
                instantaneousRate: sample.instantaneousRate,
                isHeld: false,
                isFrozen: sample.kind == .freeze
            )
        }

        switch endPolicy {
        case .showBackground:
            return nil
        case .holdLastFrame:
            guard let lastPlayable = timeMap.segments.last(where: { $0.kind != .gap }) else {
                return nil
            }
            let terminalSource = lastPlayable.kind == .freeze
                ? lastPlayable.sourceStartTime
                : lastPlayable.sourceEndTime
            guard TimelineTimeMath.isTimelineTime(terminalSource) else {
                return nil
            }
            return SourceSampleTime(
                sourceTime: terminalSource,
                localEditedTime: lastPlayable.endTime,
                segmentID: lastPlayable.id,
                instantaneousRate: 0,
                isHeld: true,
                isFrozen: lastPlayable.kind == .freeze
            )
        }
    }
}

/// Pure, `Sendable` multi-source master clock mapping master `CMTime` values to active source slots.
///
/// Each source evaluates through its own `TimelineTimeMap` (honouring trims, cuts, freezes, gaps,
/// and rational retime edits) offset by `masterOffset` and governed by `endPolicy`.
public struct MultiSourceTimelineClock: Equatable, Sendable {
    public let sources: [CompositionSourceTimeline]
    private let sourcesByID: [SourceSlotID: CompositionSourceTimeline]

    /// Longest master extent (`max(0, masterOffset + editedDuration)`) across all registered sources.
    public let naturalDuration: CMTime

    public init(sources: [CompositionSourceTimeline]) {
        self.sources = sources
        var lookup: [SourceSlotID: CompositionSourceTimeline] = [:]
        lookup.reserveCapacity(sources.count)
        var maxEnd = CMTime.zero
        for source in sources {
            lookup[source.slotID] = source
            let end = source.masterEnd
            if TimelineTimeMath.isTimelineTime(end), end > maxEnd {
                maxEnd = end
            }
        }
        self.sourcesByID = lookup
        self.naturalDuration = maxEnd
    }

    /// Returns the registered timeline for `slotID`, if present.
    public func source(for slotID: SourceSlotID) -> CompositionSourceTimeline? {
        sourcesByID[slotID]
    }

    /// Resolves all active source slots at `masterTime`.
    /// Inactive slots (before entry, inside a gap, or ended with `.showBackground`) are omitted.
    public func activeSources(at masterTime: CMTime) -> [SourceSlotID: SourceSampleTime] {
        guard TimelineTimeMath.isTimelineTime(masterTime), masterTime >= .zero else {
            return [:]
        }
        var active: [SourceSlotID: SourceSampleTime] = [:]
        active.reserveCapacity(sourcesByID.count)
        for source in sources {
            if let resolved = source.sampleTime(at: masterTime) {
                active[source.slotID] = resolved
            } else {
                active.removeValue(forKey: source.slotID)
            }
        }
        return active
    }

    /// Resolves a single source slot at `masterTime`, or `nil` when inactive.
    public func sampleTime(for slotID: SourceSlotID, at masterTime: CMTime) -> SourceSampleTime? {
        guard TimelineTimeMath.isTimelineTime(masterTime), masterTime >= .zero,
              let source = sourcesByID[slotID] else {
            return nil
        }
        return source.sampleTime(at: masterTime)
    }

    /// Exact rational master timestamp for a 0-based output frame index on `frameRate`.
    public static func masterTime(forFrameIndex frameIndex: Int, frameRate: FrameRate) -> CMTime {
        guard frameIndex >= 0 else { return .invalid }
        let (ticks, overflow) = Int64(frameIndex).multipliedReportingOverflow(by: Int64(frameRate.denominator))
        guard !overflow else { return .invalid }
        return CMTime(value: ticks, timescale: CMTimeScale(frameRate.numerator))
    }

    /// Exact count of output frames covering `[0, duration)` on `frameRate` (at least 1 for positive durations).
    public static func frameCount(for duration: CMTime, frameRate: FrameRate) -> Int {
        guard TimelineTimeMath.isTimelineTime(duration), duration > .zero else { return 0 }
        let numerator = UInt64(duration.value).multipliedFullWidth(by: UInt64(frameRate.numerator))
        let divisor = UInt64(duration.timescale) * UInt64(frameRate.denominator)
        guard divisor > 0, numerator.high < divisor else {
            return max(1, Int((duration.seconds * frameRate.value).rounded(.up)))
        }
        let (quotient, remainder) = divisor.dividingFullWidth(numerator)
        let total = remainder > 0 ? quotient + 1 : quotient
        return max(1, Int(exactly: total) ?? Int.max)
    }
}

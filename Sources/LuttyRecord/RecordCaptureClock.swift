import AVFoundation
import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation

/// Host monotonic clock seam for Capture origin, stop, and fault timestamps.
public protocol RecordCaptureHostClock: Sendable {
    func now() -> CMTime
}

/// Live system host monotonic clock backed by `CMClockGetHostTimeClock()`.
public struct SystemRecordCaptureHostClock: RecordCaptureHostClock {
    public init() {}

    public func now() -> CMTime {
        CMClockGetTime(CMClockGetHostTimeClock())
    }
}

/// Maps source-clock sample timestamps onto the shared monotonic host clock domain.
public protocol RecordCaptureClockMapping: Sendable {
    func convertToHostTime(_ sourceTime: CMTime) throws -> CMTime
}

public extension RecordCaptureClockMapping {
    func convertToHostNanoseconds(_ sourceTime: CMTime) throws -> Int64 {
        try RecordClock.normalizeHostTimestamp(try convertToHostTime(sourceTime))
    }
}

/// Identity clock mapper for timestamps already expressed on the host clock.
public struct RecordCaptureIdentityClockMapper: RecordCaptureClockMapping {
    public init() {}

    public func convertToHostTime(_ sourceTime: CMTime) throws -> CMTime {
        try RecordCaptureClockMath.validateNonNegativeHostTime(sourceTime, label: "Source timestamp")
        return sourceTime
    }
}

/// Live Core Media clock mapper converting timestamps between two `CMClock` domains via `CMSyncConvertTime`.
public struct RecordCaptureCMClockMapper: RecordCaptureClockMapping, @unchecked Sendable {
    public let sourceClock: CMClock
    public let targetClock: CMClock

    public init(sourceClock: CMClock, targetClock: CMClock = CMClockGetHostTimeClock()) {
        self.sourceClock = sourceClock
        self.targetClock = targetClock
    }

    public func convertToHostTime(_ sourceTime: CMTime) throws -> CMTime {
        guard TimelineTimeMath.isTimelineTime(sourceTime), sourceTime.value >= 0 else {
            throw RecordCaptureAdapterError.invalidTimestamp(
                "Source timestamp must be a non-negative finite numeric CMTime with a positive timescale and epoch 0."
            )
        }
        let converted = CMSyncConvertTime(sourceTime, from: sourceClock, to: targetClock)
        guard TimelineTimeMath.isTimelineTime(converted) else {
            throw RecordCaptureAdapterError.clockConversionFailed(
                stream: nil,
                detail: "CMSyncConvertTime produced a non-timeline CMTime."
            )
        }
        guard converted.value >= 0 else {
            throw RecordCaptureAdapterError.clockConversionFailed(
                stream: nil,
                detail: "CMSyncConvertTime produced a negative host timestamp."
            )
        }
        do {
            _ = try RecordClock.normalizeHostTimestamp(converted)
        } catch {
            throw RecordCaptureAdapterError.clockConversionFailed(
                stream: nil,
                detail: error.localizedDescription
            )
        }
        return converted
    }
}

/// Validated correspondence between a source-clock timestamp and a monotonic host-clock timestamp.
public struct RecordCaptureClockAnchor: Equatable, Sendable {
    public let sourceTime: CMTime
    public let hostTime: CMTime

    public init(sourceTime: CMTime, hostTime: CMTime) throws {
        try RecordCaptureClockMath.validateNonNegativeHostTime(sourceTime, label: "Anchor source timestamp")
        try RecordCaptureClockMath.validateNonNegativeHostTime(hostTime, label: "Anchor host timestamp")
        self.sourceTime = sourceTime
        self.hostTime = hostTime
    }
}

/// Exact affine or piecewise-linear clock mapper supporting offset, rational rate scaling, PPM drift,
/// and multi-anchor piecewise clock trajectories without `Int128` or floating-point drift.
public struct RecordCaptureAffineClockMapper: RecordCaptureClockMapping, Equatable, Sendable {
    private enum Mapping: Equatable, Sendable {
        case singleAnchor(
            sourceAnchor: CMTime,
            hostAnchor: CMTime,
            rateNumerator: Int64,
            rateDenominator: Int64
        )
        case piecewise(anchors: [RecordCaptureClockAnchor])
    }

    private let mapping: Mapping

    public init(
        sourceAnchor: CMTime = .zero,
        hostAnchor: CMTime,
        rateNumerator: Int64 = 1,
        rateDenominator: Int64 = 1
    ) throws {
        _ = try RecordCaptureClockAnchor(sourceTime: sourceAnchor, hostTime: hostAnchor)
        guard rateNumerator > 0, rateDenominator > 0 else {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "Affine clock rate numerator and denominator must both be positive."
            )
        }
        let divisor = RecordCaptureClockMath.gcd(UInt64(rateNumerator), UInt64(rateDenominator))
        let reducedNumerator = Int64(UInt64(rateNumerator) / divisor)
        let reducedDenominator = Int64(UInt64(rateDenominator) / divisor)
        self.mapping = .singleAnchor(
            sourceAnchor: sourceAnchor,
            hostAnchor: hostAnchor,
            rateNumerator: reducedNumerator,
            rateDenominator: reducedDenominator
        )
    }

    public init(
        sourceAnchor: CMTime = .zero,
        hostAnchor: CMTime,
        driftPPM: Int64
    ) throws {
        let (numerator, overflow) = Int64(1_000_000).addingReportingOverflow(driftPPM)
        guard !overflow, numerator > 0 else {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "Affine clock driftPPM (\(driftPPM)) must produce a positive rate (1_000_000 + driftPPM > 0)."
            )
        }
        try self.init(
            sourceAnchor: sourceAnchor,
            hostAnchor: hostAnchor,
            rateNumerator: numerator,
            rateDenominator: 1_000_000
        )
    }

    public init(anchors: [RecordCaptureClockAnchor]) throws {
        guard anchors.count >= 2 else {
            throw RecordCaptureAdapterError.invalidConfiguration(
                "Piecewise affine clock mapper requires at least two anchors."
            )
        }
        for index in 1..<anchors.count {
            let previous = anchors[index - 1]
            let current = anchors[index]
            guard RecordCaptureClockMath.isStrictlyLess(previous.sourceTime, current.sourceTime) else {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "Piecewise clock anchors must have strictly increasing source timestamps."
                )
            }
            guard RecordCaptureClockMath.isStrictlyLess(previous.hostTime, current.hostTime) else {
                throw RecordCaptureAdapterError.invalidConfiguration(
                    "Piecewise clock anchors must have strictly increasing host timestamps."
                )
            }
        }
        self.mapping = .piecewise(anchors: anchors)
    }

    public func convertToHostTime(_ sourceTime: CMTime) throws -> CMTime {
        guard TimelineTimeMath.isTimelineTime(sourceTime), sourceTime.value >= 0 else {
            throw RecordCaptureAdapterError.invalidTimestamp(
                "Source timestamp must be a non-negative finite numeric CMTime with a positive timescale and epoch 0."
            )
        }

        switch mapping {
        case let .singleAnchor(sourceAnchor, hostAnchor, rateNumerator, rateDenominator):
            if let mult = Int32(exactly: rateNumerator), let div = Int32(exactly: rateDenominator) {
                let exact = TimelineTimeMath.offset(
                    hostAnchor,
                    from: sourceAnchor,
                    to: sourceTime,
                    multiplier: mult,
                    divisor: div
                )
                if TimelineTimeMath.isExactTime(exact),
                   exact.value >= 0,
                   (try? RecordClock.normalizeHostTimestamp(exact)) != nil {
                    return exact
                }
            }
            let hostNS = try RecordCaptureClockMath.evaluateSingleAnchorNanoseconds(
                sourceTime: sourceTime,
                sourceAnchor: sourceAnchor,
                hostAnchor: hostAnchor,
                rateNumerator: UInt64(rateNumerator),
                rateDenominator: UInt64(rateDenominator)
            )
            return CMTime(value: hostNS, timescale: CMTimeScale(RecordClock.nanosecondsPerSecond))

        case let .piecewise(anchors):
            let segmentIndex = Self.segmentIndex(for: sourceTime, in: anchors)
            let startAnchor = anchors[segmentIndex]
            let endAnchor = anchors[segmentIndex + 1]
            let hostNS = try RecordCaptureClockMath.evaluatePiecewiseSegmentNanoseconds(
                sourceTime: sourceTime,
                startAnchor: startAnchor,
                endAnchor: endAnchor
            )
            return CMTime(value: hostNS, timescale: CMTimeScale(RecordClock.nanosecondsPerSecond))
        }
    }

    private static func segmentIndex(for sourceTime: CMTime, in anchors: [RecordCaptureClockAnchor]) -> Int {
        if RecordCaptureClockMath.isStrictlyLess(sourceTime, anchors[0].sourceTime) {
            return 0
        }
        let lastSegment = anchors.count - 2
        for index in 0..<lastSegment {
            if !RecordCaptureClockMath.isStrictlyLess(anchors[index + 1].sourceTime, sourceTime) {
                return index
            }
        }
        return lastSegment
    }
}

/// Measured drift between a source clock and the monotonic host clock over an anchor interval.
public struct RecordCaptureClockDriftObservation: Equatable, Sendable {
    public let sourceElapsedNanoseconds: Int64
    public let hostElapsedNanoseconds: Int64
    public let driftNanoseconds: Int64
    public let driftPPM: Double
    public let rateRatio: Double

    public init(
        sourceElapsedNanoseconds: Int64,
        hostElapsedNanoseconds: Int64,
        driftNanoseconds: Int64,
        driftPPM: Double,
        rateRatio: Double
    ) {
        self.sourceElapsedNanoseconds = sourceElapsedNanoseconds
        self.hostElapsedNanoseconds = hostElapsedNanoseconds
        self.driftNanoseconds = driftNanoseconds
        self.driftPPM = driftPPM
        self.rateRatio = rateRatio
    }

    public static func measure(
        from initial: RecordCaptureClockAnchor,
        to current: RecordCaptureClockAnchor
    ) throws -> RecordCaptureClockDriftObservation {
        let initialSourceNS = try RecordCaptureClockMath.validateNonNegativeHostTime(
            initial.sourceTime,
            label: "Initial anchor source timestamp"
        )
        let currentSourceNS = try RecordCaptureClockMath.validateNonNegativeHostTime(
            current.sourceTime,
            label: "Current anchor source timestamp"
        )
        let initialHostNS = try RecordCaptureClockMath.validateNonNegativeHostTime(
            initial.hostTime,
            label: "Initial anchor host timestamp"
        )
        let currentHostNS = try RecordCaptureClockMath.validateNonNegativeHostTime(
            current.hostTime,
            label: "Current anchor host timestamp"
        )

        let sourceElapsed: Int64
        let hostElapsed: Int64
        let driftNS: Int64
        do {
            sourceElapsed = try RecordClock.offsetNanoseconds(from: initialSourceNS, to: currentSourceNS)
            hostElapsed = try RecordClock.offsetNanoseconds(from: initialHostNS, to: currentHostNS)
            guard sourceElapsed > 0, hostElapsed > 0 else {
                throw RecordCaptureAdapterError.invalidTimestamp(
                    "Clock drift measurement requires strictly advancing source and host timestamps."
                )
            }
            driftNS = try RecordClock.offsetNanoseconds(from: sourceElapsed, to: hostElapsed)
        } catch let error as RecordCaptureAdapterError {
            throw error
        } catch {
            throw RecordCaptureAdapterError.invalidTimestamp(error.localizedDescription)
        }

        let rateRatio = Double(hostElapsed) / Double(sourceElapsed)
        let driftPPM = (Double(driftNS) / Double(sourceElapsed)) * 1_000_000.0
        return RecordCaptureClockDriftObservation(
            sourceElapsedNanoseconds: sourceElapsed,
            hostElapsedNanoseconds: hostElapsed,
            driftNanoseconds: driftNS,
            driftPPM: driftPPM,
            rateRatio: rateRatio
        )
    }
}

/// Stateful helper tracking cumulative source-vs-host clock drift across observed anchor pairs.
public struct RecordCaptureClockDriftTracker: Equatable, Sendable {
    public private(set) var initialAnchor: RecordCaptureClockAnchor?
    public private(set) var latestAnchor: RecordCaptureClockAnchor?

    public init() {}

    public mutating func observe(sourceTime: CMTime, hostTime: CMTime) throws -> RecordCaptureClockDriftObservation? {
        let anchor = try RecordCaptureClockAnchor(sourceTime: sourceTime, hostTime: hostTime)
        guard let initial = initialAnchor else {
            initialAnchor = anchor
            latestAnchor = anchor
            return nil
        }
        if let latest = latestAnchor {
            _ = try RecordCaptureClockDriftObservation.measure(from: latest, to: anchor)
        }
        let observation = try RecordCaptureClockDriftObservation.measure(from: initial, to: anchor)
        latestAnchor = anchor
        return observation
    }
}

/// Peak and RMS audio meter reading anchored to a monotonic host-clock timestamp in nanoseconds.
public struct RecordAudioMeterReading: Equatable, Sendable {
    public static let silenceFloorDBFS: Float = -96.0

    public let peakLinear: Float
    public let rmsLinear: Float
    public let peakDBFS: Float
    public let rmsDBFS: Float
    public let hostNanoseconds: Int64
    /// Optional per-channel L/R levels for stereo meters (UX-290 / UX-291).
    public let leftPeakDBFS: Float?
    public let leftRMSDBFS: Float?
    public let rightPeakDBFS: Float?
    public let rightRMSDBFS: Float?
    public let channelCount: Int

    public var isClipping: Bool { peakLinear >= 1.0 }

    public init(
        peakLinear: Float,
        rmsLinear: Float,
        peakDBFS: Float,
        rmsDBFS: Float,
        hostNanoseconds: Int64,
        leftPeakDBFS: Float? = nil,
        leftRMSDBFS: Float? = nil,
        rightPeakDBFS: Float? = nil,
        rightRMSDBFS: Float? = nil,
        channelCount: Int = 1
    ) {
        self.peakLinear = peakLinear
        self.rmsLinear = rmsLinear
        self.peakDBFS = peakDBFS
        self.rmsDBFS = rmsDBFS
        self.hostNanoseconds = hostNanoseconds
        self.leftPeakDBFS = leftPeakDBFS
        self.leftRMSDBFS = leftRMSDBFS
        self.rightPeakDBFS = rightPeakDBFS
        self.rightRMSDBFS = rightRMSDBFS
        self.channelCount = max(1, channelCount)
    }
}

/// Pure ballistics, peak-hold, and clip-latch processor for honest audio meters (UX-291):
/// - Fast attack (instant rise) with ~300 ms release decay
/// - Peak-hold tick held for 1.5 s before smooth release
/// - Clickable red clip latch recording the timestamp of first clip until cleared
public struct RecordAudioMeterBallistics: Equatable, Sendable {
    public static let displayFloorDBFS: Float = -60.0
    public static let releaseTimeConstantSeconds: Double = 0.30
    public static let peakHoldDurationSeconds: Double = 1.50

    public struct ChannelState: Equatable, Sendable {
        public var displayRMSFraction: Double = 0
        public var peakHoldFraction: Double = 0
        public var peakHoldAgeSeconds: Double = 0
        public var isClipped: Bool = false

        public init(
            displayRMSFraction: Double = 0,
            peakHoldFraction: Double = 0,
            peakHoldAgeSeconds: Double = 0,
            isClipped: Bool = false
        ) {
            self.displayRMSFraction = displayRMSFraction
            self.peakHoldFraction = peakHoldFraction
            self.peakHoldAgeSeconds = peakHoldAgeSeconds
            self.isClipped = isClipped
        }
    }

    public var primary = ChannelState()
    public var left = ChannelState()
    public var right = ChannelState()
    public var isClipped: Bool = false
    public var clippedAtElapsedSeconds: TimeInterval? = nil
    private var lastUpdateHostNS: Int64?

    public init() {}

    public static func fraction(forDBFS dbfs: Float?, floorDBFS: Float = displayFloorDBFS) -> Double {
        guard let dbfs, dbfs.isFinite else { return 0 }
        return Double(min(1, max(0, (dbfs - floorDBFS) / -floorDBFS)))
    }

    public mutating func ingest(
        _ reading: RecordAudioMeterReading?,
        elapsedSeconds: TimeInterval? = nil
    ) {
        guard let reading else {
            primary.displayRMSFraction = 0
            left.displayRMSFraction = 0
            right.displayRMSFraction = 0
            lastUpdateHostNS = nil
            return
        }

        let dt: Double
        if let prev = lastUpdateHostNS, reading.hostNanoseconds >= prev {
            dt = min(0.5, Double(reading.hostNanoseconds - prev) / Double(RecordClock.nanosecondsPerSecond))
        } else {
            dt = 0.05
        }
        lastUpdateHostNS = reading.hostNanoseconds

        let primaryRMS = Self.fraction(forDBFS: reading.rmsDBFS)
        let primaryPeak = Self.fraction(forDBFS: reading.peakDBFS)
        Self.updateChannel(&primary, rms: primaryRMS, peak: primaryPeak, clipping: reading.isClipping, dt: dt)

        let leftRMS = Self.fraction(forDBFS: reading.leftRMSDBFS ?? reading.rmsDBFS)
        let leftPeak = Self.fraction(forDBFS: reading.leftPeakDBFS ?? reading.peakDBFS)
        let leftClipping = (reading.leftPeakDBFS ?? reading.peakDBFS) >= -0.01 || reading.isClipping
        Self.updateChannel(&left, rms: leftRMS, peak: leftPeak, clipping: leftClipping, dt: dt)

        let rightRMS = Self.fraction(forDBFS: reading.rightRMSDBFS ?? reading.rmsDBFS)
        let rightPeak = Self.fraction(forDBFS: reading.rightPeakDBFS ?? reading.peakDBFS)
        let rightClipping = (reading.rightPeakDBFS ?? reading.peakDBFS) >= -0.01 || reading.isClipping
        Self.updateChannel(&right, rms: rightRMS, peak: rightPeak, clipping: rightClipping, dt: dt)

        if reading.isClipping {
            if !isClipped {
                isClipped = true
                clippedAtElapsedSeconds = elapsedSeconds
            }
        }
    }

    public mutating func clearClip() {
        isClipped = false
        clippedAtElapsedSeconds = nil
        primary.isClipped = false
        left.isClipped = false
        right.isClipped = false
    }

    public mutating func reset() {
        self = RecordAudioMeterBallistics()
    }

    /// Tooltip for the clickable red clip latch (UX-291).
    public var clipTooltipText: String {
        guard isClipped else { return "No clipping detected." }
        if let elapsed = clippedAtElapsedSeconds, elapsed.isFinite, elapsed >= 0 {
            let total = Int(elapsed)
            let minutes = total / 60
            let secs = total % 60
            return String(format: "Clipped at %d:%02d — lower the input level.", minutes, secs)
        }
        return "Clipped — lower the input level."
    }

    private static func updateChannel(
        _ channel: inout ChannelState,
        rms: Double,
        peak: Double,
        clipping: Bool,
        dt: Double
    ) {
        let decay = dt > 0 ? exp(-dt / releaseTimeConstantSeconds) : 1.0
        if rms >= channel.displayRMSFraction {
            channel.displayRMSFraction = rms
        } else {
            channel.displayRMSFraction = max(rms, channel.displayRMSFraction * decay)
            if channel.displayRMSFraction < 0.002 { channel.displayRMSFraction = 0 }
        }

        if peak >= channel.peakHoldFraction {
            channel.peakHoldFraction = peak
            channel.peakHoldAgeSeconds = 0
        } else {
            channel.peakHoldAgeSeconds += dt
            if channel.peakHoldAgeSeconds > peakHoldDurationSeconds {
                channel.peakHoldFraction = max(peak, channel.peakHoldFraction * decay)
                if channel.peakHoldFraction < 0.002 { channel.peakHoldFraction = 0 }
            }
        }

        if clipping {
            channel.isClipped = true
        }
    }
}

/// Zero-allocation linear PCM peak/RMS audio level meter supporting Float32, Int16, and Int32
/// in both interleaved and non-interleaved buffer layouts.
public enum RecordAudioLevelMeter {
    public static let silenceFloorDBFS: Float = RecordAudioMeterReading.silenceFloorDBFS

    public static func linearToDBFS(_ linear: Float, floorDBFS: Float = silenceFloorDBFS) -> Float {
        guard linear.isFinite, linear > 0 else {
            return floorDBFS
        }
        let db = 20.0 * log10f(linear)
        guard db.isFinite else {
            return floorDBFS
        }
        return min(0.0, max(floorDBFS, db))
    }

    public static func measure(_ buffer: AVAudioPCMBuffer, at hostNanoseconds: Int64) -> RecordAudioMeterReading {
        let frameLength = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frameLength > 0, channelCount > 0 else {
            return RecordAudioMeterReading(
                peakLinear: 0,
                rmsLinear: 0,
                peakDBFS: silenceFloorDBFS,
                rmsDBFS: silenceFloorDBFS,
                hostNanoseconds: hostNanoseconds
            )
        }

        var peak: Double = 0
        var sumSquares: Double = 0
        var sampleCount = 0
        var leftPeak: Double = 0
        var leftSumSquares: Double = 0
        var leftCount = 0
        var rightPeak: Double = 0
        var rightSumSquares: Double = 0
        var rightCount = 0

        @inline(__always)
        func accumulate(_ normalized: Double, channel: Int) {
            let magnitude = abs(normalized)
            let sq = normalized * normalized
            if magnitude > peak { peak = magnitude }
            sumSquares += sq
            sampleCount += 1
            if channel == 0 {
                if magnitude > leftPeak { leftPeak = magnitude }
                leftSumSquares += sq
                leftCount += 1
            } else if channel == 1 {
                if magnitude > rightPeak { rightPeak = magnitude }
                rightSumSquares += sq
                rightCount += 1
            }
        }

        if !buffer.format.isInterleaved {
            switch buffer.format.commonFormat {
            case .pcmFormatFloat32:
                if let channelData = buffer.floatChannelData {
                    for channel in 0..<channelCount {
                        let samples = channelData[channel]
                        for frame in 0..<frameLength {
                            let sample = samples[frame]
                            guard sample.isFinite else { continue }
                            accumulate(Double(sample), channel: channel)
                        }
                    }
                }
            case .pcmFormatInt16:
                if let channelData = buffer.int16ChannelData {
                    for channel in 0..<channelCount {
                        let samples = channelData[channel]
                        for frame in 0..<frameLength {
                            accumulate(Double(samples[frame]) / 32768.0, channel: channel)
                        }
                    }
                }
            case .pcmFormatInt32:
                if let channelData = buffer.int32ChannelData {
                    for channel in 0..<channelCount {
                        let samples = channelData[channel]
                        for frame in 0..<frameLength {
                            accumulate(Double(samples[frame]) / 2_147_483_648.0, channel: channel)
                        }
                    }
                }
            default:
                break
            }
        } else {
            let bufferList = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            let expectedTotalSamples = frameLength * channelCount
            switch buffer.format.commonFormat {
            case .pcmFormatFloat32:
                let stride = MemoryLayout<Float>.stride
                for audioBuffer in bufferList {
                    guard let data = audioBuffer.mData, audioBuffer.mDataByteSize > 0 else { continue }
                    let raw = UnsafeRawBufferPointer(start: data, count: Int(audioBuffer.mDataByteSize))
                    let count = min(expectedTotalSamples, raw.count / stride)
                    for index in 0..<count {
                        let sample = raw.loadUnaligned(fromByteOffset: index * stride, as: Float.self)
                        guard sample.isFinite else { continue }
                        accumulate(Double(sample), channel: index % channelCount)
                    }
                }
            case .pcmFormatInt16:
                let stride = MemoryLayout<Int16>.stride
                for audioBuffer in bufferList {
                    guard let data = audioBuffer.mData, audioBuffer.mDataByteSize > 0 else { continue }
                    let raw = UnsafeRawBufferPointer(start: data, count: Int(audioBuffer.mDataByteSize))
                    let count = min(expectedTotalSamples, raw.count / stride)
                    for index in 0..<count {
                        let sample = raw.loadUnaligned(fromByteOffset: index * stride, as: Int16.self)
                        accumulate(Double(sample) / 32768.0, channel: index % channelCount)
                    }
                }
            case .pcmFormatInt32:
                let stride = MemoryLayout<Int32>.stride
                for audioBuffer in bufferList {
                    guard let data = audioBuffer.mData, audioBuffer.mDataByteSize > 0 else { continue }
                    let raw = UnsafeRawBufferPointer(start: data, count: Int(audioBuffer.mDataByteSize))
                    let count = min(expectedTotalSamples, raw.count / stride)
                    for index in 0..<count {
                        let sample = raw.loadUnaligned(fromByteOffset: index * stride, as: Int32.self)
                        accumulate(Double(sample) / 2_147_483_648.0, channel: index % channelCount)
                    }
                }
            default:
                break
            }
        }

        guard sampleCount > 0 else {
            return RecordAudioMeterReading(
                peakLinear: 0,
                rmsLinear: 0,
                peakDBFS: silenceFloorDBFS,
                rmsDBFS: silenceFloorDBFS,
                hostNanoseconds: hostNanoseconds,
                channelCount: channelCount
            )
        }

        let peakLinear = Float(peak)
        let rmsLinear = Float(sqrt(sumSquares / Double(sampleCount)))
        let leftPeakDB: Float? = (channelCount >= 2 && leftCount > 0) ? linearToDBFS(Float(leftPeak)) : nil
        let leftRMSDB: Float? = (channelCount >= 2 && leftCount > 0) ? linearToDBFS(Float(sqrt(leftSumSquares / Double(leftCount)))) : nil
        let rightPeakDB: Float? = (channelCount >= 2 && rightCount > 0) ? linearToDBFS(Float(rightPeak)) : nil
        let rightRMSDB: Float? = (channelCount >= 2 && rightCount > 0) ? linearToDBFS(Float(sqrt(rightSumSquares / Double(rightCount)))) : nil
        return RecordAudioMeterReading(
            peakLinear: peakLinear,
            rmsLinear: rmsLinear,
            peakDBFS: linearToDBFS(peakLinear),
            rmsDBFS: linearToDBFS(rmsLinear),
            hostNanoseconds: hostNanoseconds,
            leftPeakDBFS: leftPeakDB,
            leftRMSDBFS: leftRMSDB,
            rightPeakDBFS: rightPeakDB,
            rightRMSDBFS: rightRMSDB,
            channelCount: channelCount
        )
    }

    public static func measure(_ buffer: AVAudioPCMBuffer, at hostTime: CMTime) throws -> RecordAudioMeterReading {
        let hostNS = try RecordCaptureClockMath.validateNonNegativeHostTime(hostTime, label: "Audio meter host timestamp")
        return measure(buffer, at: hostNS)
    }
}

// MARK: - Exact Multi-Limb Rational Clock Math (macOS 14 compatible, zero Int128)

private enum RecordCaptureClockMath {
    private static let nanosecondsPerSecond = UInt64(RecordClock.nanosecondsPerSecond)

    @discardableResult
    static func validateNonNegativeHostTime(_ time: CMTime, label: String) throws -> Int64 {
        guard TimelineTimeMath.isTimelineTime(time) else {
            throw RecordCaptureAdapterError.invalidTimestamp(
                "\(label) must be a finite numeric CMTime with a positive timescale and epoch 0."
            )
        }
        guard time.value >= 0 else {
            throw RecordCaptureAdapterError.invalidTimestamp("\(label) must be non-negative.")
        }
        do {
            return try RecordClock.normalizeHostTimestamp(time)
        } catch {
            throw RecordCaptureAdapterError.invalidTimestamp(error.localizedDescription)
        }
    }

    static func gcd(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        var a = lhs
        var b = rhs
        while b != 0 {
            (a, b) = (b, a % b)
        }
        return a
    }

    /// Exact rational comparison for non-negative timeline `CMTime` values via 128-bit cross-multiplication.
    static func isStrictlyLess(_ lhs: CMTime, _ rhs: CMTime) -> Bool {
        let left = UInt64(lhs.value).multipliedFullWidth(by: UInt64(rhs.timescale))
        let right = UInt64(rhs.value).multipliedFullWidth(by: UInt64(lhs.timescale))
        return (left.high, left.low) < (right.high, right.low)
    }

    /// Evaluates `(hostAnchor + (sourceTime - sourceAnchor) * rateNumerator / rateDenominator) * 10^9`
    /// using exact 320-bit unsigned arithmetic with sign check prior to half-to-even rounding.
    static func evaluateSingleAnchorNanoseconds(
        sourceTime: CMTime,
        sourceAnchor: CMTime,
        hostAnchor: CMTime,
        rateNumerator: UInt64,
        rateDenominator: UInt64
    ) throws -> Int64 {
        let hVal = UInt64(hostAnchor.value)
        let hScale = UInt64(hostAnchor.timescale)
        let s0Val = UInt64(sourceAnchor.value)
        let s0Scale = UInt64(sourceAnchor.timescale)
        let sVal = UInt64(sourceTime.value)
        let sScale = UInt64(sourceTime.timescale)

        // Common denominator D = hScale * s0Scale * sScale * rateDenominator (<= 156 bits)
        var denominator = BigUInt320(hScale)
        denominator.multiply(by: s0Scale)
        denominator.multiply(by: sScale)
        denominator.multiply(by: rateDenominator)

        // Positive terms: hVal * s0Scale * sScale * rateDenominator + sVal * hScale * s0Scale * rateNumerator
        var termH = BigUInt320(hVal)
        termH.multiply(by: s0Scale)
        termH.multiply(by: sScale)
        termH.multiply(by: rateDenominator)

        var termS = BigUInt320(sVal)
        termS.multiply(by: hScale)
        termS.multiply(by: s0Scale)
        termS.multiply(by: rateNumerator)

        var positive = termH
        positive.add(termS)

        // Negative term: s0Val * hScale * sScale * rateNumerator
        var negative = BigUInt320(s0Val)
        negative.multiply(by: hScale)
        negative.multiply(by: sScale)
        negative.multiply(by: rateNumerator)

        // Exact sign check BEFORE rounding so negative values never silently round to 0.
        guard positive >= negative else {
            throw RecordCaptureAdapterError.invalidTimestamp(
                "Converted host timestamp precedes zero on the monotonic host clock."
            )
        }

        var numerator = positive
        numerator.subtract(negative)
        numerator.multiply(by: nanosecondsPerSecond)

        return try divideRoundHalfToEvenInt64(numerator: numerator, denominator: denominator)
    }

    /// Evaluates `(h0 + (s - s0) * (h1 - h0) / (s1 - s0)) * 10^9` using exact 320-bit unsigned arithmetic
    /// with sign check prior to half-to-even rounding.
    static func evaluatePiecewiseSegmentNanoseconds(
        sourceTime: CMTime,
        startAnchor: RecordCaptureClockAnchor,
        endAnchor: RecordCaptureClockAnchor
    ) throws -> Int64 {
        let s0 = startAnchor.sourceTime
        let s1 = endAnchor.sourceTime
        let h0 = startAnchor.hostTime
        let h1 = endAnchor.hostTime

        let s0Val = UInt64(s0.value)
        let s0Scale = UInt64(s0.timescale)
        let s1Val = UInt64(s1.value)
        let s1Scale = UInt64(s1.timescale)
        let h0Val = UInt64(h0.value)
        let h0Scale = UInt64(h0.timescale)
        let h1Val = UInt64(h1.value)
        let h1Scale = UInt64(h1.timescale)
        let sVal = UInt64(sourceTime.value)
        let sScale = UInt64(sourceTime.timescale)

        // dH = h1.val * h0.ts - h0.val * h1.ts > 0 (<= 94 bits)
        var dH = BigUInt320(h1Val)
        dH.multiply(by: h0Scale)
        var h0Cross = BigUInt320(h0Val)
        h0Cross.multiply(by: h1Scale)
        dH.subtract(h0Cross)

        // dS = s1.val * s0.ts - s0.val * s1.ts > 0 (<= 94 bits)
        var dS = BigUInt320(s1Val)
        dS.multiply(by: s0Scale)
        var s0Cross = BigUInt320(s0Val)
        s0Cross.multiply(by: s1Scale)
        dS.subtract(s0Cross)

        // Common denominator D = h0Scale * h1Scale * sScale * dS (<= 187 bits)
        var denominator = dS
        denominator.multiply(by: h0Scale)
        denominator.multiply(by: h1Scale)
        denominator.multiply(by: sScale)

        // h0Term = h0Val * h1Scale * sScale * dS (<= 219 bits)
        var h0Term = dS
        h0Term.multiply(by: h0Val)
        h0Term.multiply(by: h1Scale)
        h0Term.multiply(by: sScale)

        // s - s0 numerator on sScale * s0Scale: sVal * s0Scale - s0Val * sScale
        var sCross = BigUInt320(sVal)
        sCross.multiply(by: s0Scale)
        var anchorCross = BigUInt320(s0Val)
        anchorCross.multiply(by: sScale)

        var numerator: BigUInt320
        if sCross >= anchorCross {
            var deltaS = sCross
            deltaS.subtract(anchorCross)
            // deltaTerm = deltaS * dH * s1Scale (<= 219 bits)
            var deltaTerm = deltaS.multiplied(by: dH)
            deltaTerm.multiply(by: s1Scale)
            numerator = h0Term
            numerator.add(deltaTerm)
        } else {
            var deltaS = anchorCross
            deltaS.subtract(sCross)
            var deltaTerm = deltaS.multiplied(by: dH)
            deltaTerm.multiply(by: s1Scale)
            // Exact sign check BEFORE rounding so negative values never silently round to 0.
            guard h0Term >= deltaTerm else {
                throw RecordCaptureAdapterError.invalidTimestamp(
                    "Converted host timestamp precedes zero on the monotonic host clock."
                )
            }
            numerator = h0Term
            numerator.subtract(deltaTerm)
        }

        // Scale to nanoseconds (<= 250 bits, well within 320-bit headroom)
        numerator.multiply(by: nanosecondsPerSecond)
        return try divideRoundHalfToEvenInt64(numerator: numerator, denominator: denominator)
    }

    private static func divideRoundHalfToEvenInt64(
        numerator: BigUInt320,
        denominator: BigUInt320
    ) throws -> Int64 {
        guard !denominator.isZero else {
            throw RecordCaptureAdapterError.invalidTimestamp("Clock conversion encountered a zero denominator.")
        }
        var (quotient, remainder) = numerator.quotientAndRemainder(dividingBy: denominator)
        let twiceRemainder = remainder.shiftedLeft(by: 1)
        let roundUp: Bool
        if twiceRemainder > denominator {
            roundUp = true
        } else if twiceRemainder < denominator {
            roundUp = false
        } else {
            roundUp = (quotient.lowWord & 1) == 1
        }
        if roundUp {
            quotient.add(BigUInt320(1))
        }
        guard let result = quotient.exactNonNegativeInt64 else {
            throw RecordCaptureAdapterError.invalidTimestamp(
                "Converted host timestamp overflows Int64 nanoseconds."
            )
        }
        return result
    }
}

/// Fixed-width 320-bit unsigned integer (5 `UInt64` limbs, little-endian) stored inline on the stack.
private struct BigUInt320: Equatable, Comparable {
    private var l0: UInt64
    private var l1: UInt64
    private var l2: UInt64
    private var l3: UInt64
    private var l4: UInt64

    static let zero = BigUInt320(0)

    init(_ value: UInt64) {
        self.l0 = value
        self.l1 = 0
        self.l2 = 0
        self.l3 = 0
        self.l4 = 0
    }

    private init(_ l0: UInt64, _ l1: UInt64, _ l2: UInt64, _ l3: UInt64, _ l4: UInt64) {
        self.l0 = l0
        self.l1 = l1
        self.l2 = l2
        self.l3 = l3
        self.l4 = l4
    }

    var isZero: Bool {
        l0 == 0 && l1 == 0 && l2 == 0 && l3 == 0 && l4 == 0
    }

    var lowWord: UInt64 { l0 }

    var exactNonNegativeInt64: Int64? {
        guard l1 == 0, l2 == 0, l3 == 0, l4 == 0, l0 <= UInt64(Int64.max) else {
            return nil
        }
        return Int64(l0)
    }

    var bitLength: Int {
        if l4 != 0 { return 256 + (64 - l4.leadingZeroBitCount) }
        if l3 != 0 { return 192 + (64 - l3.leadingZeroBitCount) }
        if l2 != 0 { return 128 + (64 - l2.leadingZeroBitCount) }
        if l1 != 0 { return 64 + (64 - l1.leadingZeroBitCount) }
        if l0 != 0 { return 64 - l0.leadingZeroBitCount }
        return 0
    }

    private subscript(index: Int) -> UInt64 {
        get {
            switch index {
            case 0: return l0
            case 1: return l1
            case 2: return l2
            case 3: return l3
            case 4: return l4
            default: return 0
            }
        }
        set {
            switch index {
            case 0: l0 = newValue
            case 1: l1 = newValue
            case 2: l2 = newValue
            case 3: l3 = newValue
            case 4: l4 = newValue
            default: break
            }
        }
    }

    static func < (lhs: BigUInt320, rhs: BigUInt320) -> Bool {
        if lhs.l4 != rhs.l4 { return lhs.l4 < rhs.l4 }
        if lhs.l3 != rhs.l3 { return lhs.l3 < rhs.l3 }
        if lhs.l2 != rhs.l2 { return lhs.l2 < rhs.l2 }
        if lhs.l1 != rhs.l1 { return lhs.l1 < rhs.l1 }
        return lhs.l0 < rhs.l0
    }

    mutating func add(_ other: BigUInt320) {
        var carry: UInt64 = 0
        for index in 0..<5 {
            let (sum1, o1) = self[index].addingReportingOverflow(other[index])
            let (sum2, o2) = sum1.addingReportingOverflow(carry)
            self[index] = sum2
            carry = (o1 || o2) ? 1 : 0
        }
    }

    mutating func subtract(_ other: BigUInt320) {
        var borrow: UInt64 = 0
        for index in 0..<5 {
            let (diff1, b1) = self[index].subtractingReportingOverflow(other[index])
            let (diff2, b2) = diff1.subtractingReportingOverflow(borrow)
            self[index] = diff2
            borrow = (b1 || b2) ? 1 : 0
        }
    }

    mutating func multiply(by factor: UInt64) {
        var carry: UInt64 = 0
        for index in 0..<5 {
            let product = self[index].multipliedFullWidth(by: factor)
            let (low, overflow) = product.low.addingReportingOverflow(carry)
            self[index] = low
            carry = product.high &+ (overflow ? 1 : 0)
        }
    }

    func multiplied(by other: BigUInt320) -> BigUInt320 {
        var result = BigUInt320.zero
        for i in 0..<5 {
            let a = self[i]
            if a == 0 { continue }
            var carry: UInt64 = 0
            for j in 0..<(5 - i) {
                let k = i + j
                let prod = a.multipliedFullWidth(by: other[j])
                let (s1, c1) = result[k].addingReportingOverflow(prod.low)
                let (s2, c2) = s1.addingReportingOverflow(carry)
                result[k] = s2
                carry = prod.high &+ (c1 ? 1 : 0) &+ (c2 ? 1 : 0)
            }
        }
        return result
    }

    func shiftedLeft(by bits: Int) -> BigUInt320 {
        guard bits > 0 else { return self }
        if bits >= 320 { return .zero }
        let wordShift = bits / 64
        let bitShift = bits % 64
        var result = BigUInt320.zero
        for index in 0..<5 {
            let src = index - wordShift
            guard src >= 0 else { continue }
            var value = self[src] << bitShift
            if bitShift > 0, src - 1 >= 0 {
                value |= self[src - 1] >> (64 - bitShift)
            }
            result[index] = value
        }
        return result
    }

    mutating func shiftRightByOne() {
        l0 = (l0 >> 1) | (l1 << 63)
        l1 = (l1 >> 1) | (l2 << 63)
        l2 = (l2 >> 1) | (l3 << 63)
        l3 = (l3 >> 1) | (l4 << 63)
        l4 >>= 1
    }

    mutating func setBit(_ bit: Int) {
        guard bit >= 0, bit < 320 else { return }
        let word = bit / 64
        let offset = bit % 64
        self[word] |= (UInt64(1) << offset)
    }

    func quotientAndRemainder(dividingBy divisor: BigUInt320) -> (quotient: BigUInt320, remainder: BigUInt320) {
        precondition(!divisor.isZero, "Division by zero")
        if self < divisor {
            return (.zero, self)
        }
        let shift = self.bitLength - divisor.bitLength
        var remainder = self
        var quotient = BigUInt320.zero
        var shiftedDivisor = divisor.shiftedLeft(by: shift)
        for bit in stride(from: shift, through: 0, by: -1) {
            if remainder >= shiftedDivisor {
                remainder.subtract(shiftedDivisor)
                quotient.setBit(bit)
            }
            if bit > 0 {
                shiftedDivisor.shiftRightByOne()
            }
        }
        return (quotient, remainder)
    }
}

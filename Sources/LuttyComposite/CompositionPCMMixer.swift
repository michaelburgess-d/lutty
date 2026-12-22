@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import os
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// One piecewise-linear gain keyframe on the master composition timeline.
public struct CompositionGainKeyframe: Equatable, Hashable, Codable, Sendable {
    /// Timestamp on the master timeline in seconds.
    public let timeSeconds: Double
    /// Linear gain multiplier (`>= 0`, where `1.0` is unity and `0.0` is silence).
    public let gain: Double

    public init(timeSeconds: Double, gain: Double) {
        self.timeSeconds = timeSeconds.isFinite ? timeSeconds : 0
        self.gain = gain.isFinite ? max(0, gain) : 0
    }

    /// Creates a gain keyframe specified in decibels relative to unity (`0 dB = 1.0`).
    public static func decibels(_ dB: Double, at timeSeconds: Double) -> Self {
        let linear = dB.isFinite ? pow(10.0, dB / 20.0) : 0
        return Self(timeSeconds: timeSeconds, gain: linear)
    }
}

/// Piecewise-linear gain / ducking envelope evaluated in master timeline seconds.
public struct CompositionGainEnvelope: Equatable, Hashable, Codable, Sendable {
    public static let unity = CompositionGainEnvelope(keyframes: [])

    /// Keyframes sorted in non-decreasing order of `timeSeconds`.
    public let keyframes: [CompositionGainKeyframe]

    public init(keyframes: [CompositionGainKeyframe] = []) {
        self.keyframes = keyframes.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.timeSeconds != rhs.element.timeSeconds {
                    return lhs.element.timeSeconds < rhs.element.timeSeconds
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// Evaluates the linear gain at `masterTimeSeconds`.
    /// Empty envelopes return `1.0`; times outside the keyframe span hold the nearest endpoint.
    public func gain(at masterTimeSeconds: Double) -> Double {
        guard masterTimeSeconds.isFinite, let first = keyframes.first else {
            return 1.0
        }
        if masterTimeSeconds <= first.timeSeconds {
            return first.gain
        }
        guard let last = keyframes.last else { return first.gain }
        if masterTimeSeconds >= last.timeSeconds {
            return last.gain
        }

        // Binary search for the first keyframe strictly after `masterTimeSeconds`.
        var lower = 0
        var upper = keyframes.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if keyframes[mid].timeSeconds <= masterTimeSeconds {
                lower = mid + 1
            } else {
                upper = mid
            }
        }
        guard lower > 0, lower < keyframes.count else {
            return last.gain
        }
        let left = keyframes[lower - 1]
        let right = keyframes[lower]
        let span = right.timeSeconds - left.timeSeconds
        guard span > 0 else { return right.gain }
        let t = min(1, max(0, (masterTimeSeconds - left.timeSeconds) / span))
        return left.gain + (right.gain - left.gain) * t
    }
}

/// File-backed audio voice mixed by `CompositionAudioMixer`.
public struct CompositionAudioVoice: Equatable, Sendable {
    public let id: SourceSlotID
    public let url: URL
    /// Optional explicit track ID forwarded to `AudioTrackSelection.select`.
    public let preferredTrackID: CMPersistentTrackID?
    /// Per-voice edited timeline (trimmed, cut, frozen, gap, retimed). `nil` plays the full asset linearly.
    public let timeMap: TimelineTimeMap?
    /// Master timeline timestamp where this voice's edited time `0` begins.
    public let masterOffset: CMTime
    /// Per-voice Lutty audio processing chain (EQ, noise reduction, voice mode, mute, gain).
    public let audioEdits: AudioEdits
    /// Master-timed gain / ducking envelope.
    public let gainEnvelope: CompositionGainEnvelope
    /// Constant linear trim multiplied with `gainEnvelope` and fades (default `1.0`).
    public let baseGain: Double
    /// Pre-measured loudness normalization linear gain passed to `AudioExportRenderer` (default `1.0`).
    public let normalizedGain: Double
    /// Linear fade-in duration in seconds from the start of the voice's master span.
    public let fadeInDuration: Double
    /// Linear fade-out duration in seconds at the end of the voice's master span.
    public let fadeOutDuration: Double

    public init(
        id: SourceSlotID,
        url: URL,
        preferredTrackID: CMPersistentTrackID? = nil,
        timeMap: TimelineTimeMap? = nil,
        masterOffset: CMTime = .zero,
        audioEdits: AudioEdits = AudioEdits(),
        gainEnvelope: CompositionGainEnvelope = .unity,
        baseGain: Double = 1.0,
        normalizedGain: Double = 1.0,
        fadeInDuration: Double = 0,
        fadeOutDuration: Double = 0
    ) {
        self.id = id
        self.url = url
        self.preferredTrackID = preferredTrackID
        self.timeMap = timeMap
        self.masterOffset = masterOffset
        self.audioEdits = audioEdits
        self.gainEnvelope = gainEnvelope
        self.baseGain = baseGain.isFinite ? max(0, baseGain) : 0
        self.normalizedGain = normalizedGain.isFinite ? max(0, normalizedGain) : 1
        self.fadeInDuration = fadeInDuration.isFinite ? max(0, fadeInDuration) : 0
        self.fadeOutDuration = fadeOutDuration.isFinite ? max(0, fadeOutDuration) : 0
    }

    /// Evaluates the combined linear multiplier (`baseGain × gainEnvelope × fadeIn × fadeOut`)
    /// at `masterTimeSeconds` for a voice whose edited duration is `editedDurationSeconds`.
    public func effectiveGain(atMasterTime masterTimeSeconds: Double, editedDurationSeconds: Double) -> Double {
        Self.evaluateEffectiveGain(
            atMasterTime: masterTimeSeconds,
            voiceStartSeconds: masterOffset.seconds,
            editedDurationSeconds: editedDurationSeconds,
            baseGain: baseGain,
            gainEnvelope: gainEnvelope,
            fadeInDuration: fadeInDuration,
            fadeOutDuration: fadeOutDuration
        )
    }

    public static func evaluateEffectiveGain(
        atMasterTime masterTimeSeconds: Double,
        voiceStartSeconds: Double,
        editedDurationSeconds: Double,
        baseGain: Double,
        gainEnvelope: CompositionGainEnvelope,
        fadeInDuration: Double,
        fadeOutDuration: Double
    ) -> Double {
        guard masterTimeSeconds.isFinite, voiceStartSeconds.isFinite,
              editedDurationSeconds.isFinite, editedDurationSeconds > 0 else {
            return 0
        }
        let voiceEndSeconds = voiceStartSeconds + editedDurationSeconds
        let elapsed = masterTimeSeconds - voiceStartSeconds
        let remaining = voiceEndSeconds - masterTimeSeconds
        if elapsed < 0 || remaining <= 0 {
            return 0
        }

        let fadeIn: Double = if fadeInDuration > 0, elapsed < fadeInDuration {
            min(1, max(0, elapsed / fadeInDuration))
        } else {
            1.0
        }

        let fadeOut: Double = if fadeOutDuration > 0, remaining < fadeOutDuration {
            min(1, max(0, remaining / fadeOutDuration))
        } else {
            1.0
        }

        return max(0, baseGain) * gainEnvelope.gain(at: masterTimeSeconds) * fadeIn * fadeOut
    }
}

/// Programmatic stereo/mono PCM voice for pure-CPU mixing tests and synthetic audio generators.
public struct CompositionSyntheticVoice: Sendable {
    public let id: SourceSlotID
    public let duration: CMTime
    public let masterOffset: CMTime
    public let gainEnvelope: CompositionGainEnvelope
    public let baseGain: Double
    public let fadeInDuration: Double
    public let fadeOutDuration: Double
    /// Returns `(left, right)` Float32 samples for local voice frame index `frame` at `sampleRate`.
    public let renderSample: @Sendable (_ frame: Int64, _ sampleRate: Double) -> (Float, Float)

    public init(
        id: SourceSlotID,
        duration: CMTime,
        masterOffset: CMTime = .zero,
        gainEnvelope: CompositionGainEnvelope = .unity,
        baseGain: Double = 1.0,
        fadeInDuration: Double = 0,
        fadeOutDuration: Double = 0,
        renderSample: @escaping @Sendable (_ frame: Int64, _ sampleRate: Double) -> (Float, Float)
    ) {
        self.id = id
        self.duration = duration
        self.masterOffset = masterOffset
        self.gainEnvelope = gainEnvelope
        self.baseGain = baseGain.isFinite ? max(0, baseGain) : 0
        self.fadeInDuration = fadeInDuration.isFinite ? max(0, fadeInDuration) : 0
        self.fadeOutDuration = fadeOutDuration.isFinite ? max(0, fadeOutDuration) : 0
        self.renderSample = renderSample
    }
}

/// Streaming 48 kHz Float32 stereo PCM mixer composing multiple `CompositionAudioVoice` inputs.
///
/// Reuses `AudioTrackSelection` for deterministic primary audio track selection, `AudioDeliveryFormat`
/// + `AudioExportRenderer` for per-voice DSP (`AudioEdits`) and channel upmix/downmix, and
/// `LookAheadLimiter` on the master bus with exact latency compensation so true peaks stay within
/// the configured ceiling.
public final class CompositionAudioMixer: CompositionAudioProvider, @unchecked Sendable {
    public static let defaultSampleRate: Double = 48_000
    public static let outputChannelCount: Int = 2

    private protocol VoiceStream: AnyObject {
        var masterStartFrame: Int64 { get }
        var masterEndFrame: Int64 { get }
        var voiceStartSeconds: Double { get }
        var editedDurationSeconds: Double { get }
        var baseGain: Double { get }
        var gainEnvelope: CompositionGainEnvelope { get }
        var fadeInDuration: Double { get }
        var fadeOutDuration: Double { get }

        /// Accumulates frames for `[chunkStartFrame, chunkStartFrame + frameCount)` into interleaved
        /// stereo `destination` (`frameCount * 2` floats), applying envelope and fade gains.
        func mix(
            masterStart: Int64,
            frameCount: Int,
            sampleRate: Double,
            into destination: inout [Float],
            isCancelled: () -> Bool
        ) throws

        func close()
    }

    private final class FileVoiceStream: VoiceStream {
        let masterStartFrame: Int64
        let masterEndFrame: Int64
        let voiceStartSeconds: Double
        let editedDurationSeconds: Double
        let baseGain: Double
        let gainEnvelope: CompositionGainEnvelope
        let fadeInDuration: Double
        let fadeOutDuration: Double

        private var prepared: MediaFormats.PreparedVideo?
        private var source: AudioSampleSource?
        private var renderer: AudioExportRenderer?
        private var started = false
        private var eof = false

        /// Interleaved stereo floats produced by `AudioExportRenderer`, starting at `bufferStartFrame`.
        private var pendingInterleaved: [Float] = []
        private var pendingStartFrame: Int64 = 0
        private var pendingReadOffsetFrames: Int = 0

        init(
            voice: CompositionAudioVoice,
            editedDurationSeconds: Double,
            sampleRate: Double,
            prepared: MediaFormats.PreparedVideo?,
            source: AudioSampleSource,
            renderer: AudioExportRenderer
        ) {
            self.voiceStartSeconds = voice.masterOffset.seconds
            self.editedDurationSeconds = editedDurationSeconds
            self.masterStartFrame = Int64((voice.masterOffset.seconds * sampleRate).rounded())
            let localFrames = Int64((editedDurationSeconds * sampleRate).rounded())
            self.masterEndFrame = self.masterStartFrame + max(0, localFrames)
            self.baseGain = voice.baseGain
            self.gainEnvelope = voice.gainEnvelope
            self.fadeInDuration = voice.fadeInDuration
            self.fadeOutDuration = voice.fadeOutDuration
            self.prepared = prepared
            self.source = source
            self.renderer = renderer
        }

        func mix(
            masterStart: Int64,
            frameCount: Int,
            sampleRate: Double,
            into destination: inout [Float],
            isCancelled: () -> Bool
        ) throws {
            let masterEnd = masterStart + Int64(frameCount)
            let overlapStart = max(masterStart, masterStartFrame)
            let overlapEnd = min(masterEnd, masterEndFrame)
            guard overlapStart < overlapEnd else { return }

            let neededLocalStart = overlapStart - masterStartFrame
            let neededLocalEnd = overlapEnd - masterStartFrame

            var currentMaster = overlapStart
            var currentLocal = neededLocalStart

            while currentLocal < neededLocalEnd {
                if isCancelled() { throw CancellationError() }
                try ensureSamplesCovering(localFrame: currentLocal, isCancelled: isCancelled)

                let bufferedCount = (pendingInterleaved.count / 2) - pendingReadOffsetFrames
                if bufferedCount <= 0 {
                    // Voice reached EOF early; remaining frames are silence.
                    break
                }

                let bufferFirstLocal = pendingStartFrame + Int64(pendingReadOffsetFrames)
                let bufferLastLocal = bufferFirstLocal + Int64(bufferedCount)

                if currentLocal < bufferFirstLocal {
                    // Gap/lead before decoded audio begins: skip silent frames.
                    let skip = min(neededLocalEnd, bufferFirstLocal) - currentLocal
                    currentLocal += skip
                    currentMaster += skip
                    continue
                }

                if currentLocal >= bufferLastLocal {
                    // Discard already-passed frames and pull more.
                    pendingInterleaved.removeAll(keepingCapacity: true)
                    pendingReadOffsetFrames = 0
                    pendingStartFrame = bufferLastLocal
                    continue
                }

                // Advance read offset to `currentLocal`.
                let advance = Int(currentLocal - bufferFirstLocal)
                pendingReadOffsetFrames += advance
                let availableNow = Int(min(neededLocalEnd, bufferLastLocal) - currentLocal)

                for i in 0..<availableNow {
                    let mFrame = currentMaster + Int64(i)
                    let mSeconds = Double(mFrame) / sampleRate
                    let gain = Float(CompositionAudioVoice.evaluateEffectiveGain(
                        atMasterTime: mSeconds,
                        voiceStartSeconds: voiceStartSeconds,
                        editedDurationSeconds: editedDurationSeconds,
                        baseGain: baseGain,
                        gainEnvelope: gainEnvelope,
                        fadeInDuration: fadeInDuration,
                        fadeOutDuration: fadeOutDuration
                    ))
                    let srcIdx = (pendingReadOffsetFrames + i) * 2
                    let dstIdx = Int(mFrame - masterStart) * 2
                    destination[dstIdx + 0] += pendingInterleaved[srcIdx + 0] * gain
                    destination[dstIdx + 1] += pendingInterleaved[srcIdx + 1] * gain
                }

                pendingReadOffsetFrames += availableNow
                currentLocal += Int64(availableNow)
                currentMaster += Int64(availableNow)
                compactPendingIfNeeded()
            }
        }

        private func ensureSamplesCovering(localFrame: Int64, isCancelled: () -> Bool) throws {
            while !eof {
                let bufferedCount = (pendingInterleaved.count / 2) - pendingReadOffsetFrames
                let bufferEndLocal = pendingStartFrame + Int64(pendingReadOffsetFrames + bufferedCount)
                if bufferedCount > 0, localFrame < bufferEndLocal {
                    return
                }
                if isCancelled() { throw CancellationError() }
                // Discard consumed buffer before pulling next decoded chunk.
                pendingInterleaved.removeAll(keepingCapacity: true)
                pendingReadOffsetFrames = 0

                guard let source, let renderer else {
                    eof = true
                    return
                }
                if !started {
                    try source.start()
                    started = true
                }

                var received = false
                while !received {
                    if isCancelled() { throw CancellationError() }
                    let nextSample: CMSampleBuffer? = autoreleasepool { source.next() }
                    if let sample = nextSample {
                        guard sample.numSamples > 0 else { continue }
                        try renderer.render(sample) { [weak self] samples, start in
                            guard let self else { return }
                            self.appendRendered(samples, at: start)
                            received = true
                        }
                    } else {
                        if let error = source.error {
                            close()
                            throw error
                        }
                        try renderer.finish { [weak self] samples, start in
                            guard let self else { return }
                            self.appendRendered(samples, at: start)
                            received = true
                        }
                        eof = true
                        releaseDecoder()
                        break
                    }
                }
            }
        }

        private func appendRendered(_ samples: UnsafeBufferPointer<Float>, at start: Int64) {
            guard !samples.isEmpty else { return }
            let existingFrames = (pendingInterleaved.count / 2) - pendingReadOffsetFrames
            if existingFrames <= 0 {
                pendingInterleaved.removeAll(keepingCapacity: true)
                pendingReadOffsetFrames = 0
                pendingStartFrame = start
                pendingInterleaved.append(contentsOf: samples)
            } else {
                let expectedNext = pendingStartFrame + Int64(pendingReadOffsetFrames + existingFrames)
                if start > expectedNext {
                    let gapFrames = Int(start - expectedNext)
                    pendingInterleaved.append(contentsOf: repeatElement(Float(0), count: gapFrames * 2))
                }
                pendingInterleaved.append(contentsOf: samples)
            }
        }

        private func compactPendingIfNeeded() {
            let totalFrames = pendingInterleaved.count / 2
            if pendingReadOffsetFrames >= totalFrames {
                pendingStartFrame += Int64(totalFrames)
                pendingInterleaved.removeAll(keepingCapacity: true)
                pendingReadOffsetFrames = 0
            } else if pendingReadOffsetFrames >= 4_096 {
                pendingInterleaved.removeFirst(pendingReadOffsetFrames * 2)
                pendingStartFrame += Int64(pendingReadOffsetFrames)
                pendingReadOffsetFrames = 0
            }
        }

        private func releaseDecoder() {
            source?.cancel()
            source = nil
            renderer = nil
            prepared = nil
        }

        func close() {
            eof = true
            releaseDecoder()
            pendingInterleaved.removeAll()
            pendingReadOffsetFrames = 0
        }
    }

    private final class SyntheticVoiceStream: VoiceStream {
        let masterStartFrame: Int64
        let masterEndFrame: Int64
        let voiceStartSeconds: Double
        let editedDurationSeconds: Double
        let baseGain: Double
        let gainEnvelope: CompositionGainEnvelope
        let fadeInDuration: Double
        let fadeOutDuration: Double
        private let renderSample: @Sendable (Int64, Double) -> (Float, Float)

        init(voice: CompositionSyntheticVoice, sampleRate: Double) {
            self.voiceStartSeconds = voice.masterOffset.seconds
            self.editedDurationSeconds = max(0, voice.duration.seconds)
            self.masterStartFrame = Int64((voice.masterOffset.seconds * sampleRate).rounded())
            let localFrames = Int64((self.editedDurationSeconds * sampleRate).rounded())
            self.masterEndFrame = self.masterStartFrame + max(0, localFrames)
            self.baseGain = voice.baseGain
            self.gainEnvelope = voice.gainEnvelope
            self.fadeInDuration = voice.fadeInDuration
            self.fadeOutDuration = voice.fadeOutDuration
            self.renderSample = voice.renderSample
        }

        func mix(
            masterStart: Int64,
            frameCount: Int,
            sampleRate: Double,
            into destination: inout [Float],
            isCancelled: () -> Bool
        ) throws {
            let masterEnd = masterStart + Int64(frameCount)
            let overlapStart = max(masterStart, masterStartFrame)
            let overlapEnd = min(masterEnd, masterEndFrame)
            guard overlapStart < overlapEnd else { return }

            for mFrame in overlapStart..<overlapEnd {
                if isCancelled() { throw CancellationError() }
                let localFrame = mFrame - masterStartFrame
                let (l, r) = renderSample(localFrame, sampleRate)
                let mSeconds = Double(mFrame) / sampleRate
                let gain = Float(CompositionAudioVoice.evaluateEffectiveGain(
                    atMasterTime: mSeconds,
                    voiceStartSeconds: voiceStartSeconds,
                    editedDurationSeconds: editedDurationSeconds,
                    baseGain: baseGain,
                    gainEnvelope: gainEnvelope,
                    fadeInDuration: fadeInDuration,
                    fadeOutDuration: fadeOutDuration
                ))
                let dstIdx = Int(mFrame - masterStart) * 2
                destination[dstIdx + 0] += l * gain
                destination[dstIdx + 1] += r * gain
            }
        }

        func close() {}
    }

    public let sampleRate: Double
    public let duration: CMTime
    public let totalFrames: Int64
    public let ceilingDB: Double
    public let outputFormat: AVAudioFormat

    private let voices: [VoiceStream]
    private var limiter: LookAheadLimiter
    private var limiterFrameScratch: [Double] = [0, 0]
    private var mixScratch: [Float] = []
    private var inputFrameCursor: Int64 = 0
    private var flushFramesFed: Int = 0
    private var framesToDrop: Int
    private var emittedFrames: Int64 = 0

    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    private let stateLock = NSLock()
    private var isClosed = false

    private init(
        voices: [VoiceStream],
        duration: CMTime,
        sampleRate: Double,
        ceilingDB: Double
    ) throws {
        guard sampleRate.isFinite, sampleRate >= 1, sampleRate <= Double(Int32.max) else {
            throw LuttyError.message("Composition audio mixer sample rate is out of range.")
        }
        guard TimelineTimeMath.isTimelineTime(duration), duration >= .zero else {
            throw LuttyError.message("Composition audio mixer duration is invalid.")
        }
        guard let format = AVAudioFormat(
            standardFormatWithSampleRate: sampleRate,
            channels: AVAudioChannelCount(Self.outputChannelCount)
        ) else {
            throw LuttyError.message("Could not construct stereo Float32 audio format.")
        }
        self.sampleRate = sampleRate
        self.duration = duration
        self.totalFrames = Int64((duration.seconds * sampleRate).rounded())
        self.ceilingDB = ceilingDB
        self.outputFormat = format
        self.voices = voices
        let masterLimiter = LookAheadLimiter(
            rate: sampleRate,
            channels: Self.outputChannelCount,
            ceilingDB: ceilingDB
        )
        self.limiter = masterLimiter
        self.framesToDrop = masterLimiter.delayLength
    }

    deinit {
        close()
    }

    /// Creates a pure-CPU streaming mixer backed by synthetic PCM voices.
    public convenience init(
        syntheticVoices: [CompositionSyntheticVoice],
        duration: CMTime,
        sampleRate: Double = CompositionAudioMixer.defaultSampleRate,
        ceilingDB: Double = AudioTruePeak.defaultCeilingDB
    ) throws {
        let streams: [VoiceStream] = syntheticVoices.map {
            SyntheticVoiceStream(voice: $0, sampleRate: sampleRate)
        }
        try self.init(voices: streams, duration: duration, sampleRate: sampleRate, ceilingDB: ceilingDB)
    }

    /// Opens and prepares all file-backed `CompositionAudioVoice` inputs using `AudioTrackSelection`,
    /// `AudioDeliveryFormat`, and `AudioExportRenderer`.
    public static func open(
        voices: [CompositionAudioVoice],
        duration: CMTime,
        sampleRate: Double = CompositionAudioMixer.defaultSampleRate,
        ceilingDB: Double = AudioTruePeak.defaultCeilingDB
    ) async throws -> CompositionAudioMixer {
        var streams: [VoiceStream] = []
        streams.reserveCapacity(voices.count)

        for voice in voices {
            try Task.checkCancellation()
            if voice.audioEdits.silencesTrack { continue }

            let prepared: MediaFormats.PreparedVideo?
            let asset: AVURLAsset
            if MediaFormats.isVideo(voice.url) {
                let prep = try await MediaFormats.prepareVideoWithWarnings(voice.url)
                prepared = prep
                asset = prep.makeAsset(preciseTiming: true)
            } else {
                prepared = nil
                asset = AVURLAsset(url: voice.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            }

            let selection = try await AudioTrackSelection.select(
                in: asset,
                preferredTrackID: voice.preferredTrackID
            )
            let track: AVAssetTrack
            switch selection.decision {
            case .noAudio:
                continue
            case let .ambiguous(candidates, _):
                throw AudioTrackSelection.SelectionError.ambiguous(url: voice.url, candidates: candidates)
            case let .invalidPreferredTrack(requested, available):
                throw AudioTrackSelection.SelectionError.invalidPreferredTrack(
                    url: voice.url,
                    trackID: requested,
                    available: available
                )
            case .selected:
                guard let resolved = selection.track else { continue }
                track = resolved
            }

            let (formatDescriptions, trackRange) = try await track.load(.formatDescriptions, .timeRange)
            guard let description = formatDescriptions.first,
                  let asbd = AudioExportConfig.decodedFormat(of: description),
                  asbd.mSampleRate > 0, asbd.mChannelsPerFrame > 0 else {
                throw LuttyError.message("Audio format is unavailable for voice '\(voice.id.rawValue)'.")
            }

            let sourceChannels = Int(asbd.mChannelsPerFrame)
            let sourceLayout = AudioDeliveryFormat.layoutData(of: description)
            let delivery = AudioDeliveryFormat(
                sampleRate: sampleRate,
                sourceChannels: sourceChannels,
                outputChannels: Self.outputChannelCount,
                ceilingDB: ceilingDB,
                sourceLayout: sourceLayout,
                aac: nil
            )
            let channelLabels = AudioDownmixer.channelLabels(
                sourceChannels: sourceChannels,
                layoutData: sourceLayout
            )
            // Per-voice DSP & channel upmix/downmix via `AudioExportRenderer`;
            // master true-peak limiting runs once on the final summed stereo bus.
            let renderer = try AudioExportRenderer(
                edits: voice.audioEdits,
                gain: voice.normalizedGain,
                delivery: delivery,
                channelLabels: channelLabels,
                limits: false,
                limitsAlways: false
            )

            let assetDuration = try await asset.load(.duration)
            let sampleSource: AudioSampleSource
            let editedDurationSeconds: Double

            if let timeMap = voice.timeMap {
                guard !timeMap.segments.isEmpty, timeMap.editedDuration > .zero else {
                    continue
                }
                let plan = try RetimedAudioPlan(
                    segments: timeMap.segments,
                    trackRange: trackRange,
                    sampleRate: sampleRate,
                    transitions: timeMap.transitions
                )
                guard plan.runs.contains(where: { $0.sourceFrames != nil }) else {
                    continue
                }
                sampleSource = try RetimedAudioSampleSource(
                    asset: asset,
                    track: track,
                    plan: plan,
                    delivery: delivery
                )
                editedDurationSeconds = timeMap.editedDuration.seconds
            } else {
                guard assetDuration.isNumeric, assetDuration > .zero else { continue }
                let reader = try AVAssetReader(asset: asset)
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: delivery.decodeSettings)
                output.alwaysCopiesSampleData = false
                guard reader.canAdd(output) else {
                    throw LuttyError.message("Could not set up audio decoding for voice '\(voice.id.rawValue)'.")
                }
                reader.add(output)
                sampleSource = AssetReaderAudioSource(reader: reader, output: output)
                editedDurationSeconds = assetDuration.seconds
            }

            streams.append(FileVoiceStream(
                voice: voice,
                editedDurationSeconds: editedDurationSeconds,
                sampleRate: sampleRate,
                prepared: prepared,
                source: sampleSource,
                renderer: renderer
            ))
        }

        return try CompositionAudioMixer(
            voices: streams,
            duration: duration,
            sampleRate: sampleRate,
            ceilingDB: ceilingDB
        )
    }

    /// Signals cancellation from any thread without blocking active reads.
    public func cancel() {
        cancelled.withLock { $0 = true }
    }

    /// Cancels all underlying voice readers and releases resources. Safe to call multiple times.
    public func close() {
        cancelled.withLock { $0 = true }
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isClosed else { return }
        isClosed = true
        for voice in voices {
            voice.close()
        }
    }

    /// Streams the next chunk of up to `maxFrames` 48 kHz Float32 stereo PCM frames,
    /// returning `nil` after all `totalFrames` have been delivered.
    public func nextPCMChunk(maxFrames: Int) throws -> AVAudioPCMBuffer? {
        guard maxFrames > 0 else { return nil }
        if cancelled.withLock({ $0 }) {
            throw CancellationError()
        }

        stateLock.lock()
        defer { stateLock.unlock() }
        guard !isClosed else { return nil }

        let remainingToEmit = totalFrames - emittedFrames
        guard remainingToEmit > 0 else { return nil }

        let targetFrames = Int(min(Int64(maxFrames), remainingToEmit))
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: outputFormat,
            frameCapacity: AVAudioFrameCount(targetFrames)
        ), let channelData = outputBuffer.floatChannelData else {
            throw LuttyError.message("Could not allocate stereo PCM mix buffer.")
        }

        let leftOut = channelData[0]
        let rightOut = channelData[1]
        var produced = 0
        let delayLength = limiter.delayLength

        while produced < targetFrames {
            if cancelled.withLock({ $0 }) {
                throw CancellationError()
            }

            let needToPush = (targetFrames - produced) + framesToDrop
            let remainingInput = totalFrames - inputFrameCursor
            let remainingFlush = Int64(delayLength - flushFramesFed)
            let totalRemainingToPush = remainingInput + remainingFlush
            guard totalRemainingToPush > 0 else { break }

            let stepFrames = Int(min(Int64(min(needToPush, 4_096)), totalRemainingToPush))
            let realCount = Int(min(Int64(stepFrames), remainingInput))
            let flushCount = stepFrames - realCount

            if mixScratch.count < stepFrames * 2 {
                mixScratch = [Float](repeating: 0, count: stepFrames * 2)
            } else {
                for i in 0..<(stepFrames * 2) {
                    mixScratch[i] = 0
                }
            }

            if realCount > 0 {
                let chunkMasterStart = inputFrameCursor
                for voice in voices {
                    try voice.mix(
                        masterStart: chunkMasterStart,
                        frameCount: realCount,
                        sampleRate: sampleRate,
                        into: &mixScratch,
                        isCancelled: { [cancelled] in cancelled.withLock { $0 } }
                    )
                }
                inputFrameCursor += Int64(realCount)
            }
            flushFramesFed += flushCount

            limiter.beginBlock()
            for i in 0..<stepFrames {
                limiterFrameScratch[0] = Double(mixScratch[i * 2 + 0])
                limiterFrameScratch[1] = Double(mixScratch[i * 2 + 1])
                limiter.processFrame(&limiterFrameScratch, channelCount: 2, engaged: true)

                if framesToDrop > 0 {
                    framesToDrop -= 1
                    continue
                }
                if produced < targetFrames {
                    leftOut[produced] = Float(limiterFrameScratch[0])
                    rightOut[produced] = Float(limiterFrameScratch[1])
                    produced += 1
                    emittedFrames += 1
                }
            }
        }

        outputBuffer.frameLength = AVAudioFrameCount(produced)
        return produced > 0 ? outputBuffer : nil
    }
}

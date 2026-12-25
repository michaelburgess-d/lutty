import AVFoundation
import CoreAudio
import CoreMedia
import Foundation

/// Offline manual-rendering audio processor for continuous speed-ramp segments,
/// with persistent Wave 1D `AnalysisCache` (`audio.retime`) caching.
enum RampAudioRenderer {
    static let cacheFeatureID = "audio.retime"
    static let cacheModelID = "ramp-audio-v1"
    static let cacheModelVersion = "1"
    static let cacheSchemaVersion = 1

    private static let blockFrames = 512

    struct CacheIdentity: Sendable {
        let sourceURL: URL
        let trackID: CMPersistentTrackID
        let sourceStart: Int64
        let sourceEnd: Int64
    }

    struct RenderResult: Sendable {
        let samples: [Float]
        let cacheHit: Bool
    }

    private struct CacheParameters: Encodable {
        let trackID: Int32
        let sampleRate: Int32
        let channels: Int
        let sourceStart: Int64
        let sourceEnd: Int64
        let editedFrames: Int64
        let rampHash: String
        let rampEditedStart: Double
        let rampEditedEnd: Double
        let audioMode: String
    }

    static func cacheKey(
        identity: CacheIdentity,
        sampleRate: Int32,
        channels: Int,
        editedFrames: Int64,
        ramp: SpeedRamp,
        rampEditedFractionRange: ClosedRange<Double> = 0.0...1.0,
        audioMode: SegmentAudioSpeedMode
    ) -> AnalysisCacheKey? {
        guard let fingerprint = SourceFingerprint(identity.sourceURL) else { return nil }
        let params = CacheParameters(
            trackID: identity.trackID,
            sampleRate: sampleRate,
            channels: channels,
            sourceStart: identity.sourceStart,
            sourceEnd: identity.sourceEnd,
            editedFrames: editedFrames,
            rampHash: ramp.contentHash,
            rampEditedStart: rampEditedFractionRange.lowerBound,
            rampEditedEnd: rampEditedFractionRange.upperBound,
            audioMode: audioMode.rawValue
        )
        return try? AnalysisCacheKey(
            source: fingerprint,
            featureID: cacheFeatureID,
            modelID: cacheModelID,
            modelVersion: cacheModelVersion,
            parameters: params,
            schemaVersion: cacheSchemaVersion
        )
    }

    /// Renders `editedFrameCount` interleaved Float32 samples for one speed-ramp run.
    static func render(
        ramp: SpeedRamp,
        rampEditedFractionRange: ClosedRange<Double> = 0.0...1.0,
        audioMode: SegmentAudioSpeedMode,
        sampleRate: Int32,
        channels: Int,
        layout: Data?,
        sourceFrameCount: Int64,
        editedFrameCount: Int64,
        pull: @escaping IsolatedTimePitch.Pull,
        cacheIdentity: CacheIdentity? = nil,
        cache: AnalysisCache? = AnalysisCache.shared
    ) throws -> RenderResult {
        guard editedFrameCount > 0, channels > 0 else {
            return RenderResult(samples: [], cacheHit: false)
        }
        let (totalSamples64, sampleOverflow) = editedFrameCount.multipliedReportingOverflow(by: Int64(channels))
        guard !sampleOverflow, let totalSamples = Int(exactly: totalSamples64) else {
            throw LuttyError.message("Speed ramp audio segment exceeds addressable sample capacity.")
        }
        let (expectedBytes, byteOverflow) = totalSamples.multipliedReportingOverflow(by: MemoryLayout<Float>.stride)
        guard !byteOverflow else {
            throw LuttyError.message("Speed ramp audio segment exceeds addressable byte capacity.")
        }
        if audioMode == .mute {
            return RenderResult(samples: [Float](repeating: 0, count: totalSamples), cacheHit: false)
        }

        let key: AnalysisCacheKey? = if cache != nil, let cacheIdentity {
            cacheKey(
                identity: cacheIdentity,
                sampleRate: sampleRate,
                channels: channels,
                editedFrames: editedFrameCount,
                ramp: ramp,
                rampEditedFractionRange: rampEditedFractionRange,
                audioMode: audioMode
            )
        } else {
            nil
        }

        if let cache, let key, let lease = try? cache.openArtifact(for: key) {
            defer { lease.release() }
            if let mapped = try? lease.mappedData(), mapped.count == expectedBytes {
                var samples = [Float](repeating: 0, count: totalSamples)
                _ = samples.withUnsafeMutableBytes { dest in
                    mapped.copyBytes(to: dest)
                }
                return RenderResult(samples: samples, cacheHit: true)
            }
        }

        let samples = try renderOffline(
            ramp: ramp,
            rampEditedFractionRange: rampEditedFractionRange,
            audioMode: audioMode,
            sampleRate: sampleRate,
            channels: channels,
            layout: layout,
            sourceFrameCount: sourceFrameCount,
            editedFrameCount: editedFrameCount,
            pull: pull
        )

        try Task.checkCancellation()

        // Cache only after complete, error-free, uncancelled render (zero-copy view into `samples`).
        if let cache, let key {
            let tempURL = FileManager.default.temporaryDirectory
                .appending(path: "lutty-ramp-audio-\(UUID().uuidString).pcm")
            defer { try? FileManager.default.removeItem(at: tempURL) }
            let wrote: Bool = samples.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return false }
                let view = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base),
                                count: raw.count, deallocator: .none)
                return (try? view.write(to: tempURL, options: .atomic)) != nil
            }
            if wrote, let lease = try? cache.putArtifact(fromFile: tempURL, for: key) {
                lease.release()
            }
        }

        return RenderResult(samples: samples, cacheHit: false)
    }

    private static func renderOffline(
        ramp: SpeedRamp,
        rampEditedFractionRange: ClosedRange<Double>,
        audioMode: SegmentAudioSpeedMode,
        sampleRate: Int32,
        channels: Int,
        layout: Data?,
        sourceFrameCount: Int64,
        editedFrameCount: Int64,
        pull: @escaping IsolatedTimePitch.Pull
    ) throws -> [Float] {
        let format = try makeFormat(sampleRate: sampleRate, channels: channels, layout: layout)
        let engine = AVAudioEngine()
        let maxFrames = AVAudioFrameCount(blockFrames)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: maxFrames)

        let sourceInput = RampSourceInput(channels: channels, sourceFrameCount: sourceFrameCount, pull: pull)
        let sourceNode = AVAudioSourceNode(format: format) { _, _, frames, buffers in
            sourceInput.render(frames: Int(frames), buffers: UnsafeMutableAudioBufferListPointer(buffers))
        }

        let eStart = rampEditedFractionRange.lowerBound
        let eEnd = rampEditedFractionRange.upperBound
        let initialRate = Float(min(16.0, max(0.1, ramp.sourceFractionAndRate(atEditedFraction: eStart).rate)))
        let effectNode: AVAudioUnitTimeEffect
        let setRate: (Float) -> Void
        switch audioMode {
        case .keepPitch:
            let unit = AVAudioUnitTimePitch()
            unit.overlap = 16.0
            unit.pitch = 0.0
            unit.rate = initialRate
            effectNode = unit
            setRate = { unit.rate = $0 }
        case .varispeed:
            let unit = AVAudioUnitVarispeed()
            unit.rate = initialRate
            effectNode = unit
            setRate = { unit.rate = $0 }
        case .mute:
            return [Float](repeating: 0, count: Int(editedFrameCount) * channels)
        }

        try effectNode.auAudioUnit.inputBusses[0].setFormat(format)
        try effectNode.auAudioUnit.outputBusses[0].setFormat(format)

        engine.attach(sourceNode)
        engine.attach(effectNode)
        engine.connect(sourceNode, to: effectNode, format: format)
        engine.connect(effectNode, to: engine.outputNode, format: format)

        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: maxFrames) else {
            throw LuttyError.message("Could not allocate ramp audio output buffer.")
        }

        do {
            try engine.start()
        } catch {
            throw sourceInput.failure ?? error
        }
        defer { engine.stop() }
        if let failure = sourceInput.failure { throw failure }

        var interleaved = [Float](repeating: 0, count: Int(editedFrameCount) * channels)
        var written: Int64 = 0
        let totalDouble = Double(editedFrameCount)

        while written < editedFrameCount {
            try Task.checkCancellation()
            let count = Int(min(Int64(blockFrames), editedFrameCount - written))
            let f = (Double(written) + Double(count) * 0.5) / totalDouble
            let midFraction = eStart + f * (eEnd - eStart)
            let instantaneousRate = ramp.sourceFractionAndRate(atEditedFraction: midFraction).rate
            setRate(Float(min(16.0, max(0.1, instantaneousRate))))

            var rendered = false
            for _ in 0..<4 {
                outputBuffer.frameLength = 0
                let status = try engine.renderOffline(AVAudioFrameCount(count), to: outputBuffer)
                if let failure = sourceInput.failure { throw failure }
                if status == .success {
                    guard outputBuffer.frameLength == AVAudioFrameCount(count),
                          let planes = outputBuffer.floatChannelData else {
                        throw LuttyError.message("Speed ramp audio engine returned incomplete output.")
                    }
                    let baseFrame = Int(written)
                    for ch in 0..<channels {
                        let plane = planes[ch]
                        for frame in 0..<count {
                            interleaved[(baseFrame + frame) * channels + ch] = plane[frame]
                        }
                    }
                    rendered = true
                    break
                }
                guard status == .cannotDoInCurrentContext, outputBuffer.frameLength == 0 else {
                    throw LuttyError.message("Speed ramp audio rendering failed with status \(status.rawValue).")
                }
            }
            guard rendered else {
                throw LuttyError.message("Speed ramp audio rendering stalled.")
            }
            written += Int64(count)
        }
        return interleaved
    }

    private static func makeFormat(sampleRate: Int32, channels: Int, layout: Data?) throws -> AVAudioFormat {
        let defaultTag: AudioChannelLayoutTag
        switch channels {
        case 1: defaultTag = kAudioChannelLayoutTag_Mono
        case 2: defaultTag = kAudioChannelLayoutTag_Stereo
        case 4: defaultTag = kAudioChannelLayoutTag_Quadraphonic
        case 6: defaultTag = kAudioChannelLayoutTag_MPEG_5_1_A
        default: throw LuttyError.message("Unsupported channel count for speed ramp audio.")
        }
        guard (7_350...768_000).contains(sampleRate) else {
            throw LuttyError.message("Unsupported sample rate for speed ramp audio.")
        }
        let channelLayout = if let layout {
            IsolatedTimePitch.decodeLayout(layout, channels: channels)
        } else {
            AVAudioChannelLayout(layoutTag: defaultTag)
        }
        var stream = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: AVAudioChannelCount(channels), mBitsPerChannel: 32, mReserved: 0
        )
        guard let channelLayout, Int(channelLayout.channelCount) == channels,
              let format = AVAudioFormat(streamDescription: &stream, channelLayout: channelLayout) else {
            throw LuttyError.message("Could not construct audio format for speed ramp rendering.")
        }
        return format
    }

    private final class RampSourceInput {
        private let channels: Int
        private let sourceFrameCount: Int64
        private let pull: IsolatedTimePitch.Pull
        private var scratch: [Float]
        private(set) var position: Int64 = 0
        private(set) var failure: (any Error)?

        init(channels: Int, sourceFrameCount: Int64, pull: @escaping IsolatedTimePitch.Pull) {
            self.channels = channels
            self.sourceFrameCount = sourceFrameCount
            self.pull = pull
            self.scratch = [Float](repeating: 0, count: RampAudioRenderer.blockFrames * channels)
        }

        func render(frames: Int, buffers: UnsafeMutableAudioBufferListPointer) -> OSStatus {
            guard failure == nil else { return kAudioUnitErr_InvalidParameter }
            guard frames > 0 else { return noErr }
            guard frames <= 4_096, buffers.count == channels else {
                failure = LuttyError.message("Invalid source buffer requested during speed ramp audio rendering.")
                return kAudioUnitErr_InvalidParameter
            }
            let requiredBytes = frames * MemoryLayout<Float>.stride
            for ch in 0..<channels {
                let buf = buffers[ch]
                guard buf.mNumberChannels == 1, buf.mData != nil, Int(buf.mDataByteSize) >= requiredBytes else {
                    failure = LuttyError.message("Invalid audio plane buffer during speed ramp audio rendering.")
                    return kAudioUnitErr_InvalidParameter
                }
            }
            do {
                var written = 0
                while written < frames {
                    let count = min(RampAudioRenderer.blockFrames, frames - written)
                    try scratch.withUnsafeMutableBufferPointer { storage in
                        guard let baseAddress = storage.baseAddress else {
                            throw LuttyError.message("Scratch buffer unavailable during speed ramp audio rendering.")
                        }
                        let samples = UnsafeMutableBufferPointer(start: baseAddress, count: count * channels)
                        baseAddress.update(repeating: 0, count: samples.count)
                        if position < sourceFrameCount {
                            try pull(samples, position)
                        }
                        for ch in 0..<channels {
                            guard let rawData = buffers[ch].mData else {
                                throw LuttyError.message("Audio plane buffer missing during speed ramp audio rendering.")
                            }
                            let plane = rawData.assumingMemoryBound(to: Float.self)
                            for frame in 0..<count {
                                plane[written + frame] = samples[frame * channels + ch]
                            }
                        }
                    }
                    position += Int64(count)
                    written += count
                }
                return noErr
            } catch {
                failure = error
                return kAudioUnitErr_InvalidParameter
            }
        }
    }
}

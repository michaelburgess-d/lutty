@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import LuttyAudio
import LuttyFoundation

/// Errors raised when a replacement voice file is missing, unreadable, or invalid.
public enum VoiceReplacementError: LocalizedError, Equatable, Sendable {
    case missingSource(path: String, fileName: String)
    case unreadableSource(path: String, fileName: String, detail: String)
    case invalidReplacement(String)

    public var errorDescription: String? {
        switch self {
        case .missingSource(_, let fileName):
            return "The replacement voice file \(fileName) is missing. Relink or remove it in Audio before exporting."
        case .unreadableSource(_, let fileName, let detail):
            return "Could not read the replacement voice file \(fileName): \(detail)"
        case .invalidReplacement(let reason):
            return reason
        }
    }
}

/// Decodes and mixes voice replacement passages into a decoded timeline PCM stream.
///
/// Both live preview (`VoiceReplacementPreviewFeed`) and export/loudness (`VoiceReplacementSampleSource`)
/// mix through this single implementation so preview and export produce identical samples.
public struct VoiceReplacementMixer: Sendable {
    /// Pre-validated asset and audio track for one replacement, loaded asynchronously before synchronous PCM decoding.
    package struct LoadedSource: @unchecked Sendable {
        let replacement: VoiceReplacement
        let asset: AVAsset
        let track: AVAssetTrack
        let sourceSampleRate: Double
        let sourceChannels: Int
        let durationSeconds: Double
    }

    private struct Segment: Sendable {
        let startFrame: Int64
        let endFrame: Int64
        let rangeFrames: Int
        let joinFadeFrames: Int
        /// Interleaved Float32 PCM at the target rate and channel count, length `rangeFrames * channels`.
        /// Shorter takes are faded out cleanly at their end and zero-padded to `rangeFrames`.
        let samples: [Float]
    }

    private let rate: Double
    private let channels: Int
    private let segments: [Segment]

    public var isEmpty: Bool { segments.isEmpty }

    // MARK: - Validation & Probing

    /// Returns any replacements whose source audio file is missing or unreadable on disk.
    public static func missingFiles(in replacements: [VoiceReplacement]) -> [VoiceReplacement] {
        let fm = FileManager.default
        return replacements.filter { replacement in
            var isDirectory: ObjCBool = false
            let exists = fm.fileExists(atPath: replacement.sourcePath, isDirectory: &isDirectory)
            return !exists || isDirectory.boolValue || !fm.isReadableFile(atPath: replacement.sourcePath)
        }
    }

    /// Validates timing, gain, and source file presence for every replacement.
    public static func validate(_ replacements: [VoiceReplacement]) throws {
        let fm = FileManager.default
        for replacement in replacements {
            guard replacement.isValid else {
                throw VoiceReplacementError.invalidReplacement("A voice replacement has an invalid range or gain.")
            }
            var isDirectory: ObjCBool = false
            let exists = fm.fileExists(atPath: replacement.sourcePath, isDirectory: &isDirectory)
            guard exists, !isDirectory.boolValue, fm.isReadableFile(atPath: replacement.sourcePath) else {
                throw VoiceReplacementError.missingSource(path: replacement.sourcePath, fileName: replacement.sourceFileName)
            }
        }
    }

    /// Probes the playable audio duration of `url` in seconds. Throws if the file cannot be read or has no audio track.
    public static func probeAudioDuration(of url: URL) async throws -> Double {
        let mediaURL = url.mediaFile
        let path = mediaURL.path
        let fileName = url.lastPathComponent
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        guard exists, !isDirectory.boolValue, FileManager.default.isReadableFile(atPath: path) else {
            throw VoiceReplacementError.missingSource(path: path, fileName: fileName)
        }
        let asset = AVURLAsset(url: mediaURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else {
            throw VoiceReplacementError.unreadableSource(path: path, fileName: fileName, detail: "This file has no audio track.")
        }
        let trackDuration = (try? await track.load(.timeRange).duration.seconds) ?? 0
        let assetDuration = (try? await asset.load(.duration).seconds) ?? 0
        let duration = (trackDuration.isFinite && trackDuration > 0) ? trackDuration : assetDuration
        guard duration.isFinite, duration > 0 else {
            throw VoiceReplacementError.unreadableSource(path: path, fileName: fileName, detail: "The audio track is empty.")
        }
        return duration
    }

    /// Asynchronously validates and loads audio tracks for `replacements`.
    package static func load(_ replacements: [VoiceReplacement]) async throws -> [LoadedSource] {
        guard !replacements.isEmpty else { return [] }
        try validate(replacements)
        let ordered = replacements.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        var loaded: [LoadedSource] = []
        loaded.reserveCapacity(ordered.count)
        for replacement in ordered {
            try Task.checkCancellation()
            let mediaURL = replacement.sourceURL.mediaFile
            let asset = AVURLAsset(url: mediaURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard let track = tracks.first else {
                throw VoiceReplacementError.unreadableSource(
                    path: replacement.sourcePath,
                    fileName: replacement.sourceFileName,
                    detail: "This file has no audio track."
                )
            }
            let (timeRange, formats) = try await track.load(.timeRange, .formatDescriptions)
            guard let stream = formats.first.flatMap({ CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }),
                  stream.mSampleRate.isFinite, stream.mSampleRate > 0, stream.mChannelsPerFrame > 0 else {
                throw VoiceReplacementError.unreadableSource(
                    path: replacement.sourcePath,
                    fileName: replacement.sourceFileName,
                    detail: "Audio format is unavailable."
                )
            }
            let trackDuration = timeRange.duration.seconds
            let assetDuration = (try? await asset.load(.duration).seconds) ?? 0
            let duration = (trackDuration.isFinite && trackDuration > 0)
                ? trackDuration
                : ((assetDuration.isFinite && assetDuration > 0) ? assetDuration : 0)
            loaded.append(LoadedSource(
                replacement: replacement,
                asset: asset,
                track: track,
                sourceSampleRate: stream.mSampleRate,
                sourceChannels: Int(stream.mChannelsPerFrame),
                durationSeconds: duration
            ))
        }
        return loaded
    }

    /// Convenience async preparation for callers that do not separate load from decode.
    public static func prepare(_ replacements: [VoiceReplacement], rate: Double, channels: Int) async throws -> Self {
        let sources = try await load(replacements)
        return try prepare(sources, rate: rate, channels: channels)
    }

    /// Synchronously decodes pre-loaded sources into interleaved Float32 PCM at `(rate, channels)`.
    package static func prepare(_ sources: [LoadedSource], rate: Double, channels: Int) throws -> Self {
        guard rate.isFinite, rate > 0, channels > 0 else {
            throw VoiceReplacementError.invalidReplacement("Audio format is invalid for voice replacement.")
        }
        var segments: [Segment] = []
        segments.reserveCapacity(sources.count)
        for source in sources {
            let replacement = source.replacement
            let startFrame = Int64((replacement.start * rate).rounded())
            let endFrame = Int64((replacement.end * rate).rounded())
            let rangeFrames = Int(max(0, endFrame - startFrame))
            guard rangeFrames > 0 else { continue }
            let joinFadeFrames = min(max(1, Int((VoiceReplacement.joinFadeSeconds * rate).rounded())), rangeFrames / 2)
            let linearGain = Float(pow(10.0, replacement.gainDB / 20.0))
            let samples = try decodeSlice(
                from: source,
                rangeFrames: rangeFrames,
                joinFadeFrames: joinFadeFrames,
                linearGain: linearGain,
                rate: rate,
                channels: channels
            )
            segments.append(Segment(
                startFrame: startFrame,
                endFrame: endFrame,
                rangeFrames: rangeFrames,
                joinFadeFrames: joinFadeFrames,
                samples: samples
            ))
        }
        segments.sort { $0.startFrame < $1.startFrame }
        return Self(rate: rate, channels: channels, segments: segments)
    }

    private static func decodeSlice(
        from source: LoadedSource,
        rangeFrames: Int,
        joinFadeFrames: Int,
        linearGain: Float,
        rate: Double,
        channels: Int
    ) throws -> [Float] {
        let replacement = source.replacement
        var samples = [Float](repeating: 0, count: rangeFrames * channels)
        let targetSourceStart = Int64((replacement.sourceStart * rate).rounded())
        let readMargin = CMTime(seconds: 0.1, preferredTimescale: 60_000)
        let readStart = max(.zero, CMTime(seconds: replacement.sourceStart, preferredTimescale: 60_000) - readMargin)
        let readEnd = CMTime(seconds: replacement.sourceStart + replacement.duration + 0.15, preferredTimescale: 60_000)

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: source.asset)
        } catch {
            throw VoiceReplacementError.unreadableSource(
                path: replacement.sourcePath,
                fileName: replacement.sourceFileName,
                detail: error.localizedDescription
            )
        }
        reader.timeRange = CMTimeRange(start: readStart, end: readEnd)
        let outputSettings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: rate,
        ]
        let output = AVAssetReaderTrackOutput(track: source.track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw VoiceReplacementError.unreadableSource(
                path: replacement.sourcePath,
                fileName: replacement.sourceFileName,
                detail: "Could not decode this audio format."
            )
        }
        reader.add(output)
        guard reader.startReading() else {
            throw VoiceReplacementError.unreadableSource(
                path: replacement.sourcePath,
                fileName: replacement.sourceFileName,
                detail: reader.error?.localizedDescription ?? "Could not start reading this file."
            )
        }
        defer { if reader.status == .reading { reader.cancelReading() } }

        var decodedEndFrame = 0
        var fallbackPosition: Int64?
        while let sample = output.copyNextSampleBuffer() {
            let count = sample.numSamples
            guard count > 0 else { continue }
            let position = AudioExportRenderer.frameIndex(of: sample.presentationTimeStamp, rate: rate) ?? fallbackPosition ?? 0
            fallbackPosition = position + Int64(count)
            let first = Int(position - targetSourceStart)
            if first >= rangeFrames { break }
            let lower = max(0, -first)
            if lower >= count { continue }

            try sample.withAudioBufferList { buffers, _ in
                guard let buffer = buffers.first,
                      let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
                let decodedChannels = max(1, Int(buffer.mNumberChannels))
                let availableFrames = min(count, Int(buffer.mDataByteSize) / (decodedChannels * MemoryLayout<Float>.size))
                guard lower < availableFrames else { return }
                for frame in lower..<availableFrames {
                    let dstFrame = first + frame
                    guard dstFrame < rangeFrames else { break }
                    let srcBase = frame * decodedChannels
                    let dstBase = dstFrame * channels
                    if decodedChannels == channels {
                        for ch in 0..<channels {
                            let value = data[srcBase + ch]
                            samples[dstBase + ch] = value.isFinite ? value * linearGain : 0
                        }
                    } else if decodedChannels == 1 {
                        let raw = data[srcBase]
                        let scaled = raw.isFinite ? raw * linearGain : 0
                        for ch in 0..<channels {
                            samples[dstBase + ch] = scaled
                        }
                    } else if channels == 1 {
                        var sum: Float = 0
                        for ch in 0..<decodedChannels {
                            let value = data[srcBase + ch]
                            if value.isFinite { sum += value }
                        }
                        samples[dstBase] = (sum / Float(decodedChannels)) * linearGain
                    } else {
                        for ch in 0..<channels {
                            let srcChannel = min(ch, decodedChannels - 1)
                            let value = data[srcBase + srcChannel]
                            samples[dstBase + ch] = value.isFinite ? value * linearGain : 0
                        }
                    }
                    if dstFrame + 1 > decodedEndFrame { decodedEndFrame = dstFrame + 1 }
                }
            }
        }
        if reader.status == .failed {
            throw VoiceReplacementError.unreadableSource(
                path: replacement.sourcePath,
                fileName: replacement.sourceFileName,
                detail: reader.error?.localizedDescription ?? "Audio decoding failed."
            )
        }
        // Smoothly fade out the end of a shorter take so the transition into the remaining silence has no click.
        if decodedEndFrame > 0 && decodedEndFrame < rangeFrames {
            let tailFade = min(joinFadeFrames, decodedEndFrame)
            let fadeStart = decodedEndFrame - tailFade
            for index in 0..<tailFade {
                let progress = (Double(index) + 0.5) / Double(tailFade)
                let gain = Float(cos(progress * .pi / 2))
                let base = (fadeStart + index) * channels
                for ch in 0..<channels { samples[base + ch] *= gain }
            }
        }
        return samples
    }

    // MARK: - Mixing

    /// Returns whether any replacement overlaps `[startFrame, startFrame + frames)`.
    public func overlaps(startFrame: Int64, frames: Int) -> Bool {
        guard !segments.isEmpty, frames > 0 else { return false }
        let endFrame = startFrame + Int64(frames)
        for segment in segments {
            if segment.startFrame >= endFrame { return false }
            if segment.endFrame > startFrame { return true }
        }
        return false
    }

    /// Mixes matching replacements in place into `frames` interleaved Float32 frames starting at `startFrame`.
    public func apply(to samples: UnsafeMutablePointer<Float>, frames: Int, startFrame: Int64) {
        guard !segments.isEmpty, frames > 0 else { return }
        let sliceEnd = startFrame + Int64(frames)
        for segment in segments {
            if segment.startFrame >= sliceEnd { break }
            if segment.endFrame <= startFrame { continue }
            let first = max(0, Int(segment.startFrame - startFrame))
            let last = min(frames, Int(segment.endFrame - startFrame))
            guard first < last else { continue }
            let fade = segment.joinFadeFrames
            let rangeFrames = segment.rangeFrames
            let startsAtZero = segment.startFrame <= 0
            segment.samples.withUnsafeBufferPointer { take in
                guard let takeBase = take.baseAddress else { return }
                for frame in first..<last {
                    let local = Int((startFrame + Int64(frame)) - segment.startFrame)
                    let dstBase = frame * channels
                    let srcBase = local * channels
                    if fade > 0 && local < fade {
                        let progress = (Double(local) + 0.5) / Double(fade)
                        let origGain: Float = startsAtZero ? 0 : Float(cos(progress * .pi / 2))
                        let takeGain = Float(sin(progress * .pi / 2))
                        for ch in 0..<channels {
                            samples[dstBase + ch] = samples[dstBase + ch] * origGain + takeBase[srcBase + ch] * takeGain
                        }
                    } else if fade > 0 && local >= rangeFrames - fade {
                        let tailIndex = local - (rangeFrames - fade)
                        let progress = (Double(tailIndex) + 0.5) / Double(fade)
                        let takeGain = Float(cos(progress * .pi / 2))
                        let origGain = Float(sin(progress * .pi / 2))
                        for ch in 0..<channels {
                            samples[dstBase + ch] = samples[dstBase + ch] * origGain + takeBase[srcBase + ch] * takeGain
                        }
                    } else {
                        for ch in 0..<channels {
                            samples[dstBase + ch] = takeBase[srcBase + ch]
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Preview Feed & Export Sample Source

/// Wraps an `AudioPreviewFeed` to mix voice replacements into preview PCM on the edited timeline.
package final class VoiceReplacementPreviewFeed: AudioPreviewFeed {
    private let inner: AudioPreviewFeed
    private let mixer: VoiceReplacementMixer
    private let channels: Int

    package init(_ inner: AudioPreviewFeed, mixer: VoiceReplacementMixer, channels: Int) {
        self.inner = inner
        self.mixer = mixer
        self.channels = channels
    }

    package func start(at frame: Int64) throws -> AudioPreviewFeedReader {
        Reader(inner: try inner.start(at: frame), mixer: mixer, channels: channels)
    }

    private final class Reader: AudioPreviewFeedReader {
        private let inner: AudioPreviewFeedReader
        private let mixer: VoiceReplacementMixer
        private let channels: Int
        private var scratch: [Float] = []

        init(inner: AudioPreviewFeedReader, mixer: VoiceReplacementMixer, channels: Int) {
            self.inner = inner
            self.mixer = mixer
            self.channels = channels
        }

        func next(_ body: (UnsafeBufferPointer<Float>, Int64) throws -> Void) throws -> Bool {
            try inner.next { samples, start in
                let frames = samples.count / channels
                guard mixer.overlaps(startFrame: start, frames: frames) else {
                    try body(samples, start)
                    return
                }
                if scratch.count < samples.count { scratch = [Float](repeating: 0, count: samples.count) }
                scratch.withUnsafeMutableBufferPointer { dst in
                    dst.baseAddress!.update(from: samples.baseAddress!, count: samples.count)
                    mixer.apply(to: dst.baseAddress!, frames: frames, startFrame: start)
                }
                try scratch.withUnsafeBufferPointer { buffer in
                    try body(UnsafeBufferPointer(rebasing: buffer[0..<samples.count]), start)
                }
            }
        }

        func prepareToRetire() { inner.prepareToRetire() }
        func cancel() { inner.cancel() }
    }
}

/// Wraps an `AudioSampleSource` to mix voice replacements into export and loudness-analysis PCM.
package final class VoiceReplacementSampleSource: AudioSampleSource {
    private let inner: AudioSampleSource
    private let mixer: VoiceReplacementMixer
    private let rate: Double
    private let channels: Int
    private let fallbackFormatDescription: CMAudioFormatDescription
    private var scratch: [Float] = []
    private var nextFrame: Int64?
    private var mixError: Error?

    package init(inner: AudioSampleSource, mixer: VoiceReplacementMixer, delivery: AudioDeliveryFormat) throws {
        self.inner = inner
        self.mixer = mixer
        self.rate = delivery.sampleRate
        self.channels = delivery.sourceChannels
        var stream = AudioStreamBasicDescription(
            mSampleRate: delivery.sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: UInt32(delivery.sourceChannels * MemoryLayout<Float>.size),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(delivery.sourceChannels * MemoryLayout<Float>.size),
            mChannelsPerFrame: UInt32(delivery.sourceChannels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var description: CMAudioFormatDescription?
        let status: OSStatus = if let layout = delivery.sourceLayout, !layout.isEmpty {
            layout.withUnsafeBytes { bytes in
                CMAudioFormatDescriptionCreate(
                    allocator: kCFAllocatorDefault,
                    asbd: &stream,
                    layoutSize: bytes.count,
                    layout: bytes.baseAddress?.assumingMemoryBound(to: AudioChannelLayout.self),
                    magicCookieSize: 0,
                    magicCookie: nil,
                    extensions: nil,
                    formatDescriptionOut: &description
                )
            }
        } else {
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &stream,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: 0,
                magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &description
            )
        }
        guard status == noErr, let description else {
            throw LuttyError.message("Could not describe voice replacement audio.")
        }
        fallbackFormatDescription = description
    }

    package func start() throws {
        try inner.start()
    }

    package func next() -> CMSampleBuffer? {
        guard mixError == nil else { return nil }
        guard let sample = inner.next() else { return nil }
        let frames = sample.numSamples
        guard frames > 0 else { return sample }
        let start = AudioExportRenderer.frameIndex(of: sample.presentationTimeStamp, rate: rate) ?? nextFrame ?? 0
        nextFrame = start + Int64(frames)
        guard mixer.overlaps(startFrame: start, frames: frames) else { return sample }
        do {
            return try mixed(sample, frames: frames, start: start)
        } catch {
            mixError = error
            return nil
        }
    }

    package var completed: Bool { mixError == nil && inner.completed }
    package var error: Error? { mixError ?? inner.error }
    package func cancel() { inner.cancel() }

    private func mixed(_ sample: CMSampleBuffer, frames: Int, start: Int64) throws -> CMSampleBuffer {
        let sampleCount = frames * channels
        if scratch.count < sampleCount { scratch = [Float](repeating: 0, count: sampleCount) }
        var isInterleaved = false
        try sample.withAudioBufferList { buffers, _ in
            guard let first = buffers.first else {
                throw LuttyError.message("Decoded audio has no sample data.")
            }
            if buffers.count == 1, Int(first.mNumberChannels) == channels,
               let data = first.mData?.assumingMemoryBound(to: Float.self),
               Int(first.mDataByteSize) >= sampleCount * MemoryLayout<Float>.size {
                isInterleaved = true
                scratch.withUnsafeMutableBufferPointer { dst in
                    dst.baseAddress!.update(from: data, count: sampleCount)
                }
            } else if buffers.count >= channels {
                for ch in 0..<channels {
                    guard let data = buffers[ch].mData?.assumingMemoryBound(to: Float.self),
                          Int(buffers[ch].mDataByteSize) >= frames * MemoryLayout<Float>.size else {
                        throw LuttyError.message("Decoded audio does not match its channel layout.")
                    }
                    for frame in 0..<frames {
                        scratch[frame * channels + ch] = data[frame]
                    }
                }
            } else {
                throw LuttyError.message("Decoded audio does not match its channel layout.")
            }
        }
        scratch.withUnsafeMutableBufferPointer { dst in
            mixer.apply(to: dst.baseAddress!, frames: frames, startFrame: start)
        }
        let byteCount = sampleCount * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else {
            throw LuttyError.message("Could not allocate voice replacement audio.")
        }
        let replaceStatus = scratch.withUnsafeBufferPointer { buffer in
            CMBlockBufferReplaceDataBytes(
                with: buffer.baseAddress!,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        guard replaceStatus == kCMBlockBufferNoErr else {
            throw LuttyError.message("Could not write voice replacement audio.")
        }
        let formatDescription = (isInterleaved ? sample.formatDescription : nil) ?? fallbackFormatDescription
        var out: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: formatDescription,
            sampleCount: frames,
            presentationTimeStamp: sample.presentationTimeStamp,
            packetDescriptions: nil,
            sampleBufferOut: &out
        ) == noErr, let out else {
            throw LuttyError.message("Could not package voice replacement audio.")
        }
        return out
    }
}

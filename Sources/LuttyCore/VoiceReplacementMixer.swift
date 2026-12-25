@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import LuttyAudio
import LuttyFoundation

/// Errors raised when a replacement voice file is missing, unreadable, or unsupported.
public enum VoiceReplacementError: LocalizedError, Equatable, Sendable {
    case missingSource(path: String, fileName: String)
    case unreadableSource(path: String, fileName: String, detail: String)
    case invalidReplacement(String)

    public var errorDescription: String? {
        switch self {
        case .missingSource(_, let fileName):
            "The replacement voice file “\(fileName)” is missing. Relink or remove it in Audio before exporting."
        case .unreadableSource(_, let fileName, let detail):
            "Could not read the replacement voice file “\(fileName)”: \(detail)"
        case .invalidReplacement(let reason):
            reason
        }
    }
}

/// Decodes and mixes voice replacement passages into a decoded timeline PCM stream.
///
/// Both live preview (`VoiceReplacementPreviewFeed`) and export/loudness (`VoiceReplacementSampleSource`)
/// mix through this single implementation so preview and export produce identical samples.
public struct VoiceReplacementMixer: Sendable {
    /// Pre-validated asset and audio track for one replacement, loaded asynchronously before synchronous PCM decoding.
    /// When `isSilentPlaceholder` is true (preview only), the range plays silence instead of the old words.
    package struct LoadedSource: @unchecked Sendable {
        let replacement: VoiceReplacement
        let asset: AVAsset?
        let track: AVAssetTrack?
        let trackStartTime: CMTime
        let sourceSampleRate: Double
        let sourceChannels: Int
        let durationSeconds: Double
        let isSilentPlaceholder: Bool
    }

    private struct Segment: Sendable {
        let startFrame: Int64
        let endFrame: Int64
        let rangeFrames: Int
        let joinFadeFrames: Int
        let suppressLeadingOrig: Bool
        let suppressTrailingOrig: Bool
        /// Interleaved Float32 PCM at the target rate and channel count, length `rangeFrames * channels`.
        /// Shorter takes are faded out cleanly at their end and zero-padded to `rangeFrames`.
        let samples: [Float]
    }

    private let rate: Double
    private let channels: Int
    private let segments: [Segment]

    public var isEmpty: Bool { segments.isEmpty }

    // MARK: - Helpers

    /// Turns any AVFoundation / system error into plain words so the file name always survives `FailureText`.
    private static func plainDetail(for error: any Error, fallback: String) -> String {
        if let reason = FailureText.reason(for: error), !FailureText.readsAsTechnical(reason) {
            return reason
        }
        return fallback
    }

    private static func isReadableRegularFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        return exists && !isDirectory.boolValue && FileManager.default.isReadableFile(atPath: path)
    }

    /// Returns any replacements whose source audio file is missing or unreadable on disk.
    public static func missingFiles(in replacements: [VoiceReplacement]) -> [VoiceReplacement] {
        replacements.filter { !isReadableRegularFile($0.sourcePath) }
    }

    /// Copies a kept external audio file into `<packageURL>/takes/voice/` with a collision-safe name.
    /// Leaves a file already inside `packageURL` in place.
    public static func copyIntoProject(_ sourceURL: URL, packageURL: URL) throws -> URL {
        let src = sourceURL.standardizedFileURL
        let pkg = packageURL.standardizedFileURL
        let pkgPrefix = pkg.path.hasSuffix("/") ? pkg.path : pkg.path + "/"
        if src.path.hasPrefix(pkgPrefix) { return src }

        let takesDir = pkg
            .appending(path: "takes", directoryHint: .isDirectory)
            .appending(path: "voice", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: takesDir, withIntermediateDirectories: true)

        let stem = src.deletingPathExtension().lastPathComponent
        let ext = src.pathExtension
        var candidate = takesDir.appending(path: src.lastPathComponent)
        if FileManager.default.fileExists(atPath: candidate.path) {
            let suffix = String(UUID().uuidString.prefix(8)).lowercased()
            let fileName = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
            candidate = takesDir.appending(path: fileName)
        }
        try FileManager.default.copyItem(at: src, to: candidate)
        return candidate.standardizedFileURL
    }

    // MARK: - Validation & Loading

    /// Refuses Reel and Composite exports when a clip has a replaced voice.
    public static func refuseUnsupportedExport(clipName: String, audio: AudioEdits, exportKind: String) throws {
        guard !audio.removed, !audio.voiceReplacements.isEmpty else { return }
        throw VoiceReplacementError.invalidReplacement(
            "“\(clipName)” has a replaced voice, which \(exportKind) exports do not apply. Export the clip first and use that exported file instead."
        )
    }

    /// Single shared validation used when setting a take (app and CLI), in export preflight, and before every export.
    /// Checks even if the clip is muted, but skips when the clip's sound is removed.
    /// Returns a map from each replacement's ID to its take duration in seconds.
    @discardableResult
    public static func validate(
        _ replacements: [VoiceReplacement],
        forClip clipURL: URL,
        timeline: TimelineEdits,
        audioRemoved: Bool = false,
        startsInSource: Bool = false
    ) async throws -> [UUID: Double] {
        guard !replacements.isEmpty, !audioRemoved else { return [:] }

        let clipMedia = clipURL.mediaFile
        let clipName = clipURL.lastPathComponent
        let clipAsset = AVURLAsset(url: clipMedia, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])

        let clipAudioTracks: [AVAssetTrack]
        let clipDuration: CMTime
        do {
            clipAudioTracks = try await clipAsset.loadTracks(withMediaType: .audio)
            clipDuration = try await clipAsset.load(.duration)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw VoiceReplacementError.invalidReplacement(
                "Could not read the sound of “\(clipName)”: \(plainDetail(for: error, fallback: "The clip could not be decoded."))"
            )
        }

        guard let clipTrack = clipAudioTracks.first else {
            throw VoiceReplacementError.invalidReplacement("“\(clipName)” has no sound track to replace.")
        }
        guard clipAudioTracks.count == 1 else {
            throw VoiceReplacementError.invalidReplacement(
                "Replace Voice works only with clips that have a single sound track: “\(clipName)” has \(clipAudioTracks.count)."
            )
        }
        let clipFormats: [CMFormatDescription]
        do {
            clipFormats = try await clipTrack.load(.formatDescriptions)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw VoiceReplacementError.invalidReplacement(
                "Could not read the sound format of “\(clipName)”: \(plainDetail(for: error, fallback: "The audio format is unavailable."))"
            )
        }
        if let desc = clipFormats.first.flatMap({ CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }),
           Int(desc.mChannelsPerFrame) > 2 {
            throw VoiceReplacementError.invalidReplacement(
                "Replace Voice works only with mono or stereo audio: “\(clipName)” has \(desc.mChannelsPerFrame) channels."
            )
        }

        // Check whether any replacement touches a transition, J/L cut, gap, frozen frame, or changed speed.
        let segments = timeline.segments(sourceDuration: clipDuration)
        let transitions = timeline.resolvedTransitions(segments: segments, sourceDuration: clipDuration)
        let edgeTol = 1e-4

        for replacement in replacements {
            guard replacement.isValid else {
                throw VoiceReplacementError.invalidReplacement(
                    "The replacement voice “\(replacement.sourceFileName)” has an invalid range or gain."
                )
            }
            if timeline.conformedFrameRate != nil {
                throw VoiceReplacementError.invalidReplacement(
                    "“\(replacement.sourceFileName)” cannot be used while “\(clipName)” has a changed frame rate. Undo that edit or remove the replacement take."
                )
            }
            for seg in segments {
                guard replacement.start < seg.end - edgeTol && seg.start < replacement.end - edgeTol else { continue }
                if seg.isGap {
                    throw VoiceReplacementError.invalidReplacement(
                        "The replacement voice “\(replacement.sourceFileName)” overlaps a gap in “\(clipName)”. Undo that edit or remove the replacement take."
                    )
                }
                if seg.isFreeze {
                    throw VoiceReplacementError.invalidReplacement(
                        "The replacement voice “\(replacement.sourceFileName)” overlaps a frozen frame in “\(clipName)”. Undo that edit or remove the replacement take."
                    )
                }
                if seg.ramp != nil || seg.isConformed || (seg.rationalRate.map { abs($0.value - 1.0) > 1e-4 } ?? false) {
                    throw VoiceReplacementError.invalidReplacement(
                        "The replacement voice “\(replacement.sourceFileName)” overlaps a changed speed in “\(clipName)”. Undo that edit or remove the replacement take."
                    )
                }
            }
            for span in transitions {
                let audioJoin = span.joinEditedTime + span.effectiveAudioSplitOffset
                let audioHalf = span.effectiveAudioCrossfade * 0.5
                let lo = min(span.windowStartEditedTime, min(span.joinEditedTime, audioJoin) - audioHalf)
                let hi = max(span.windowEndEditedTime, max(span.joinEditedTime, audioJoin) + audioHalf)
                if replacement.start < hi + edgeTol && lo - edgeTol < replacement.end {
                    let kind = abs(span.effectiveAudioSplitOffset) > TimelineTransition.activeSplitThreshold
                        ? "a J or L cut" : "a transition"
                    throw VoiceReplacementError.invalidReplacement(
                        "The replacement voice “\(replacement.sourceFileName)” touches \(kind) in “\(clipName)”. Undo that edit or remove the replacement take."
                    )
                }
            }
        }

        // Validate every take file and prove it decodes real audio at sourceStart.
        var durations: [UUID: Double] = [:]
        for replacement in replacements {
            try Task.checkCancellation()
            let loaded = try await loadSingle(replacement)
            guard !startsInSource || replacement.sourceStart < loaded.durationSeconds else {
                throw VoiceReplacementError.invalidReplacement(
                    "The start offset for “\(replacement.sourceFileName)” is past the end of the sound file (\(VoiceReplacement.Fit.formatSeconds(loaded.durationSeconds)))."
                )
            }
            try verifyDecodesAudio(loaded)
            durations[replacement.id] = loaded.durationSeconds
        }
        return durations
    }

    /// Probes and verifies a single audio file can be decoded, returning its duration in seconds.
    public static func probeAudioDuration(of url: URL) async throws -> Double {
        let probe = VoiceReplacement(start: 0, end: VoiceReplacement.minimumDurationSeconds, sourcePath: url.mediaFile.path)
        let loaded = try await loadSingle(probe)
        try verifyDecodesAudio(loaded)
        return loaded.durationSeconds
    }

    /// Loads replacements for export or loudness analysis (throwing on any unreadable take).
    package static func load(_ replacements: [VoiceReplacement]) async throws -> [LoadedSource] {
        guard !replacements.isEmpty else { return [] }
        let ordered = replacements.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        var loaded: [LoadedSource] = []
        loaded.reserveCapacity(ordered.count)
        for replacement in ordered {
            try Task.checkCancellation()
            loaded.append(try await loadSingle(replacement))
        }
        return loaded
    }

    /// Loads replacements for live preview. A missing or damaged take becomes a silent placeholder
    /// so playback inside that range is silent rather than leaking the old words.
    package static func loadForPreview(_ replacements: [VoiceReplacement]) async -> (sources: [LoadedSource], failures: [VoiceReplacementError]) {
        guard !replacements.isEmpty else { return ([], []) }
        let ordered = replacements.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        var sources: [LoadedSource] = []
        var failures: [VoiceReplacementError] = []
        sources.reserveCapacity(ordered.count)
        for replacement in ordered {
            do {
                let loaded = try await loadSingle(replacement)
                try verifyDecodesAudio(loaded)
                sources.append(loaded)
            } catch let error as VoiceReplacementError {
                failures.append(error)
                sources.append(LoadedSource(
                    replacement: replacement, asset: nil, track: nil, trackStartTime: .zero,
                    sourceSampleRate: 48_000, sourceChannels: 1, durationSeconds: 0, isSilentPlaceholder: true
                ))
            } catch {
                failures.append(.unreadableSource(
                    path: replacement.sourcePath, fileName: replacement.sourceFileName,
                    detail: plainDetail(for: error, fallback: "The file could not be decoded.")
                ))
                sources.append(LoadedSource(
                    replacement: replacement, asset: nil, track: nil, trackStartTime: .zero,
                    sourceSampleRate: 48_000, sourceChannels: 1, durationSeconds: 0, isSilentPlaceholder: true
                ))
            }
        }
        return (sources, failures)
    }

    private static func loadSingle(_ replacement: VoiceReplacement) async throws -> LoadedSource {
        guard replacement.isValid else {
            throw VoiceReplacementError.invalidReplacement(
                "The replacement voice “\(replacement.sourceFileName)” has an invalid range or gain."
            )
        }
        let mediaURL = replacement.sourceURL.mediaFile
        let fileName = replacement.sourceFileName
        guard isReadableRegularFile(mediaURL.path) else {
            throw VoiceReplacementError.missingSource(path: replacement.sourcePath, fileName: fileName)
        }
        let asset = AVURLAsset(url: mediaURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        do {
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard let track = tracks.first else {
                throw VoiceReplacementError.unreadableSource(path: replacement.sourcePath, fileName: fileName,
                                                             detail: "This file has no audio track.")
            }
            let (timeRange, formats, segments) = try await track.load(.timeRange, .formatDescriptions, .segments)
            guard let stream = formats.first.flatMap({ CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }),
                  stream.mSampleRate.isFinite, stream.mSampleRate > 0, stream.mChannelsPerFrame > 0 else {
                throw VoiceReplacementError.unreadableSource(path: replacement.sourcePath, fileName: fileName,
                                                             detail: "The audio format is unavailable.")
            }
            let channelCount = Int(stream.mChannelsPerFrame)
            guard channelCount <= 2 else {
                throw VoiceReplacementError.invalidReplacement(
                    "Replace Voice works only with mono or stereo audio: “\(fileName)” has \(channelCount) channels."
                )
            }
            let nonEmpty = segments.filter { !$0.isEmpty && $0.timeMapping.target.start.isNumeric && $0.timeMapping.target.end.isNumeric }
            let trackStart = nonEmpty.first?.timeMapping.target.start ?? (timeRange.start.isNumeric ? timeRange.start : .zero)
            let trackDuration = timeRange.duration.seconds
            let assetDuration = (try? await asset.load(.duration).seconds) ?? 0
            let spanEnd = nonEmpty.last.map(\.timeMapping.target.end.seconds).flatMap { $0.isFinite && $0 > trackStart.seconds ? $0 : nil }
            let duration: Double
            if let spanEnd {
                duration = spanEnd - trackStart.seconds
            } else if trackDuration.isFinite && trackDuration > 0 {
                duration = trackDuration
            } else {
                duration = assetDuration.isFinite && assetDuration > 0 ? assetDuration : 0
            }
            guard duration.isFinite, duration > 0 else {
                throw VoiceReplacementError.unreadableSource(path: replacement.sourcePath, fileName: fileName,
                                                             detail: "The audio track is empty.")
            }
            return LoadedSource(
                replacement: replacement,
                asset: asset,
                track: track,
                trackStartTime: trackStart,
                sourceSampleRate: stream.mSampleRate,
                sourceChannels: channelCount,
                durationSeconds: duration,
                isSilentPlaceholder: false
            )
        } catch let error as VoiceReplacementError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw VoiceReplacementError.unreadableSource(
                path: replacement.sourcePath,
                fileName: fileName,
                detail: plainDetail(for: error, fallback: "The file could not be decoded.")
            )
        }
    }

    /// Decodes a small window at `sourceStart` to prove the take is readable and produces audio frames.
    private static func verifyDecodesAudio(_ source: LoadedSource) throws {
        guard let asset = source.asset, let track = source.track else {
            throw VoiceReplacementError.unreadableSource(
                path: source.replacement.sourcePath,
                fileName: source.replacement.sourceFileName,
                detail: "The file could not be decoded."
            )
        }
        let replacement = source.replacement
        let fileName = replacement.sourceFileName
        // A range trimmed into its silent end starts after the take. The take must still be readable.
        let sourceStart = min(replacement.sourceStart, max(0, source.durationSeconds - 0.25))
        let baseSeconds = source.trackStartTime.isNumeric ? max(0, source.trackStartTime.seconds) : 0
        let readStart = max(
            source.trackStartTime.isNumeric ? source.trackStartTime : .zero,
            CMTime(seconds: baseSeconds + sourceStart, preferredTimescale: TimelineEdits.timeScale)
                - CMTime(seconds: 0.05, preferredTimescale: TimelineEdits.timeScale)
        )
        let readEnd = CMTime(
            seconds: baseSeconds + min(source.durationSeconds, sourceStart + 0.25) + 0.05,
            preferredTimescale: TimelineEdits.timeScale
        )
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw VoiceReplacementError.unreadableSource(
                path: replacement.sourcePath, fileName: fileName,
                detail: plainDetail(for: error, fallback: "The file could not be opened.")
            )
        }
        reader.timeRange = CMTimeRange(start: readStart, end: readEnd)
        let outputSettings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw VoiceReplacementError.unreadableSource(path: replacement.sourcePath, fileName: fileName,
                                                         detail: "Could not decode this audio format.")
        }
        reader.add(output)
        guard reader.startReading() else {
            let detail = reader.error.map { plainDetail(for: $0, fallback: "Could not start decoding this audio file.") }
                ?? "Could not start decoding this audio file."
            throw VoiceReplacementError.unreadableSource(path: replacement.sourcePath, fileName: fileName, detail: detail)
        }
        defer { if reader.status == .reading { reader.cancelReading() } }

        var decodedFrames = 0
        while let sample = output.copyNextSampleBuffer() {
            if sample.numSamples > 0 {
                decodedFrames += sample.numSamples
                break
            }
        }
        if reader.status == .failed {
            let detail = reader.error.map { plainDetail(for: $0, fallback: "Audio decoding failed.") }
                ?? "Audio decoding failed."
            throw VoiceReplacementError.unreadableSource(path: replacement.sourcePath, fileName: fileName, detail: detail)
        }
        guard decodedFrames > 0 else {
            throw VoiceReplacementError.unreadableSource(path: replacement.sourcePath, fileName: fileName,
                                                         detail: "The file contains no decodable sound.")
        }
    }

    // MARK: - Preparation

    /// Synchronously decodes pre-loaded sources into interleaved Float32 PCM at `(rate, channels)`.
    package static func prepare(
        _ sources: [LoadedSource],
        rate: Double,
        channels: Int,
        clipEndFrame: Int64? = nil
    ) throws -> Self {
        guard rate.isFinite, rate > 0, channels > 0 else {
            throw VoiceReplacementError.invalidReplacement("Audio format is invalid for voice replacement.")
        }
        let ordered = sources.sorted { ($0.replacement.start, $0.replacement.end) < ($1.replacement.start, $1.replacement.end) }
        struct RawSeg {
            let startFrame: Int64
            let endFrame: Int64
            let rangeFrames: Int
            let joinFadeFrames: Int
            let samples: [Float]
        }
        var rawSegments: [RawSeg] = []
        rawSegments.reserveCapacity(ordered.count)
        for source in ordered {
            let replacement = source.replacement
            let startFrame = Int64((replacement.start * rate).rounded())
            let endFrame = Int64((replacement.end * rate).rounded())
            let rangeFrames = Int(max(0, endFrame - startFrame))
            guard rangeFrames > 0 else { continue }
            let joinFadeFrames = min(max(1, Int((VoiceReplacement.joinFadeSeconds * rate).rounded())), rangeFrames / 2)
            let samples: [Float]
            if source.isSilentPlaceholder {
                samples = [Float](repeating: 0, count: rangeFrames * channels)
            } else {
                let linearGain = Float(pow(10.0, replacement.gainDB / 20.0))
                samples = try decodeSlice(
                    from: source,
                    rangeFrames: rangeFrames,
                    joinFadeFrames: joinFadeFrames,
                    linearGain: linearGain,
                    rate: rate,
                    channels: channels
                )
            }
            rawSegments.append(RawSeg(
                startFrame: startFrame, endFrame: endFrame,
                rangeFrames: rangeFrames, joinFadeFrames: joinFadeFrames,
                samples: samples
            ))
        }

        // Suppress original-voice fade-in at the very start/end of the clip and between touching takes.
        let endSlop = Int64(max(2, Int((0.005 * rate).rounded())))
        var segments: [Segment] = []
        segments.reserveCapacity(rawSegments.count)
        for index in rawSegments.indices {
            let cur = rawSegments[index]
            let touchesPrev = index > 0 && cur.startFrame <= rawSegments[index - 1].endFrame + 1
            let touchesNext = index + 1 < rawSegments.count && rawSegments[index + 1].startFrame <= cur.endFrame + 1
            let atClipEnd = clipEndFrame.map { cur.endFrame >= $0 - endSlop } ?? false
            segments.append(Segment(
                startFrame: cur.startFrame,
                endFrame: cur.endFrame,
                rangeFrames: cur.rangeFrames,
                joinFadeFrames: cur.joinFadeFrames,
                suppressLeadingOrig: cur.startFrame <= 0 || touchesPrev,
                suppressTrailingOrig: atClipEnd || touchesNext,
                samples: cur.samples
            ))
        }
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
        guard let asset = source.asset, let track = source.track else {
            return [Float](repeating: 0, count: rangeFrames * channels)
        }
        let replacement = source.replacement
        let fileName = replacement.sourceFileName
        var samples = [Float](repeating: 0, count: rangeFrames * channels)
        guard replacement.sourceStart < source.durationSeconds else { return samples }

        let baseSeconds = source.trackStartTime.isNumeric ? max(0, source.trackStartTime.seconds) : 0
        let targetSourceStart = Int64(((baseSeconds + replacement.sourceStart) * rate).rounded())
        let readMargin = CMTime(seconds: 0.1, preferredTimescale: TimelineEdits.timeScale)
        let trackStart = source.trackStartTime.isNumeric ? source.trackStartTime : .zero
        let readStart = max(trackStart, CMTime(seconds: baseSeconds + replacement.sourceStart, preferredTimescale: TimelineEdits.timeScale) - readMargin)
        let readEnd = CMTime(seconds: baseSeconds + replacement.sourceStart + replacement.duration + 0.15, preferredTimescale: TimelineEdits.timeScale)

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw VoiceReplacementError.unreadableSource(
                path: replacement.sourcePath, fileName: fileName,
                detail: plainDetail(for: error, fallback: "Could not open this audio file.")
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
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw VoiceReplacementError.unreadableSource(path: replacement.sourcePath, fileName: fileName,
                                                         detail: "Could not decode this audio format.")
        }
        reader.add(output)
        guard reader.startReading() else {
            let detail = reader.error.map { plainDetail(for: $0, fallback: "Could not start reading this file.") }
                ?? "Could not start reading this file."
            throw VoiceReplacementError.unreadableSource(path: replacement.sourcePath, fileName: fileName, detail: detail)
        }
        defer { if reader.status == .reading { reader.cancelReading() } }

        var decodedEndFrame = 0
        var continuousPosition: Int64?
        var maxPeak: Float = 0
        while let sample = output.copyNextSampleBuffer() {
            let count = sample.numSamples
            guard count > 0 else { continue }
            // Anchor once from the first buffer's PTS, then count output frames continuously so resampling
            // across different sample rates never drifts or drops frames between buffers.
            let position: Int64
            if let nextPos = continuousPosition {
                position = nextPos
            } else {
                position = AudioExportRenderer.frameIndex(of: sample.presentationTimeStamp, rate: rate)
                    ?? Int64((readStart.seconds * rate).rounded())
            }
            continuousPosition = position + Int64(count)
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
                            let scaled = value.isFinite ? value * linearGain : 0
                            samples[dstBase + ch] = scaled
                            maxPeak = max(maxPeak, abs(scaled))
                        }
                    } else if decodedChannels == 1 {
                        let raw = data[srcBase]
                        let scaled = raw.isFinite ? raw * linearGain : 0
                        maxPeak = max(maxPeak, abs(scaled))
                        for ch in 0..<channels { samples[dstBase + ch] = scaled }
                    } else if channels == 1 {
                        var sum: Float = 0
                        for ch in 0..<decodedChannels {
                            let value = data[srcBase + ch]
                            if value.isFinite { sum += value }
                        }
                        let scaled = (sum / Float(decodedChannels)) * linearGain
                        samples[dstBase] = scaled
                        maxPeak = max(maxPeak, abs(scaled))
                    } else {
                        for ch in 0..<channels {
                            let srcChannel = min(ch, decodedChannels - 1)
                            let value = data[srcBase + srcChannel]
                            let scaled = value.isFinite ? value * linearGain : 0
                            samples[dstBase + ch] = scaled
                            maxPeak = max(maxPeak, abs(scaled))
                        }
                    }
                    if dstFrame + 1 > decodedEndFrame { decodedEndFrame = dstFrame + 1 }
                }
            }
        }
        if reader.status == .failed {
            let detail = reader.error.map { plainDetail(for: $0, fallback: "Audio decoding failed.") }
                ?? "Audio decoding failed."
            throw VoiceReplacementError.unreadableSource(path: replacement.sourcePath, fileName: fileName, detail: detail)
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

        // Limit only the take itself when it exceeds the true-peak ceiling, leaving the rest of the clip untouched.
        var limiter = LookAheadLimiter(rate: rate, channels: channels, ceilingDB: AudioTruePeak.defaultCeilingDB)
        if Double(maxPeak) > limiter.ceiling {
            let delay = limiter.delayLength
            let totalFrames = rangeFrames + delay
            var work = [Double](repeating: 0, count: totalFrames * channels)
            for i in 0..<(rangeFrames * channels) { work[i] = Double(samples[i]) }
            work.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                limiter.beginBlock()
                limiter.process(base, frames: totalFrames, frameStride: channels, channelStride: 1,
                                channelCount: channels, engaged: true)
            }
            let offset = delay * channels
            for i in 0..<(rangeFrames * channels) { samples[i] = Float(work[offset + i]) }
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
    /// `levels` are the shot volumes, which `samples` already carry and the replacements don't.
    func apply(to samples: UnsafeMutablePointer<Float>, frames: Int, startFrame: Int64, levels: ShotLevelGain) {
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
            let firstLocal = Int(startFrame + Int64(first) - segment.startFrame)
            var take = Array(segment.samples[(firstLocal * channels)..<((firstLocal + last - first) * channels)])
            take.withUnsafeMutableBufferPointer { take in
                guard let takeBase = take.baseAddress else { return }
                levels.apply(to: takeBase, channels: channels, frames: last - first, start: startFrame + Int64(first))
                for frame in first..<last {
                    let local = firstLocal + frame - first
                    let dstBase = frame * channels
                    let srcBase = (frame - first) * channels
                    if fade > 0 && local < fade {
                        let progress = (Double(local) + 0.5) / Double(fade)
                        let origGain: Float = segment.suppressLeadingOrig ? 0 : Float(cos(progress * .pi / 2))
                        let takeGain = Float(sin(progress * .pi / 2))
                        for ch in 0..<channels {
                            samples[dstBase + ch] = samples[dstBase + ch] * origGain + takeBase[srcBase + ch] * takeGain
                        }
                    } else if fade > 0 && local >= rangeFrames - fade {
                        let tailIndex = local - (rangeFrames - fade)
                        let progress = (Double(tailIndex) + 0.5) / Double(fade)
                        let takeGain = Float(cos(progress * .pi / 2))
                        let origGain: Float = segment.suppressTrailingOrig ? 0 : Float(sin(progress * .pi / 2))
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
    private let levels: ShotLevelGain
    private let channels: Int

    package init(_ inner: AudioPreviewFeed, mixer: VoiceReplacementMixer, levels: ShotLevelGain, channels: Int) {
        self.inner = inner
        self.mixer = mixer
        self.levels = levels
        self.channels = channels
    }

    package func start(at frame: Int64) throws -> AudioPreviewFeedReader {
        Reader(inner: try inner.start(at: frame), mixer: mixer, levels: levels, channels: channels)
    }

    private final class Reader: AudioPreviewFeedReader {
        private let inner: AudioPreviewFeedReader
        private let mixer: VoiceReplacementMixer
        private var levels: ShotLevelGain
        private let channels: Int
        private var scratch: [Float] = []

        init(inner: AudioPreviewFeedReader, mixer: VoiceReplacementMixer, levels: ShotLevelGain, channels: Int) {
            self.inner = inner
            self.mixer = mixer
            self.levels = levels
            self.channels = channels
        }

        func next(_ body: (UnsafeBufferPointer<Float>, Int64) throws -> Void) throws -> Bool {
            try inner.next { samples, start in
                let frames = samples.count / channels
                levels.refresh(at: start)
                guard mixer.overlaps(startFrame: start, frames: frames) else {
                    try body(samples, start)
                    return
                }
                if scratch.count < samples.count { scratch = [Float](repeating: 0, count: samples.count) }
                scratch.withUnsafeMutableBufferPointer { dst in
                    dst.baseAddress!.update(from: samples.baseAddress!, count: samples.count)
                    mixer.apply(to: dst.baseAddress!, frames: frames, startFrame: start, levels: levels)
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
    private let levels: ShotLevelGain
    private let rate: Double
    private let channels: Int
    private let fallbackFormatDescription: CMAudioFormatDescription
    private var scratch: [Float] = []
    private var nextFrame: Int64?
    private var mixError: Error?

    package init(inner: AudioSampleSource, mixer: VoiceReplacementMixer, levels: ShotLevels,
                 delivery: AudioDeliveryFormat) throws {
        self.inner = inner
        self.mixer = mixer
        self.levels = ShotLevelGain(levels, rate: delivery.sampleRate)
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
                    allocator: kCFAllocatorDefault, asbd: &stream,
                    layoutSize: bytes.count, layout: bytes.baseAddress?.assumingMemoryBound(to: AudioChannelLayout.self),
                    magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description
                )
            }
        } else {
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, asbd: &stream,
                layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                extensions: nil, formatDescriptionOut: &description
            )
        }
        guard status == noErr, let description else {
            throw LuttyError.message("Could not describe voice replacement audio.")
        }
        fallbackFormatDescription = description
    }

    package func start() throws { try inner.start() }

    package func next() -> CMSampleBuffer? {
        guard mixError == nil else { return nil }
        guard let sample = inner.next() else { return nil }
        let frames = sample.numSamples
        guard frames > 0 else { return sample }
        // Count output frames continuously after anchoring on the first buffer so resampling never drifts.
        let start = nextFrame ?? AudioExportRenderer.frameIndex(of: sample.presentationTimeStamp, rate: rate) ?? 0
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
                    for frame in 0..<frames { scratch[frame * channels + ch] = data[frame] }
                }
            } else {
                throw LuttyError.message("Decoded audio does not match its channel layout.")
            }
        }
        scratch.withUnsafeMutableBufferPointer { dst in
            mixer.apply(to: dst.baseAddress!, frames: frames, startFrame: start, levels: levels)
        }
        let formatDescription = (isInterleaved ? sample.formatDescription : nil) ?? fallbackFormatDescription
        return try scratch.withUnsafeBufferPointer { buffer in
            try AudioExportRenderer.packagePCM(
                UnsafeBufferPointer(rebasing: buffer[0..<sampleCount]),
                formatDescription: formatDescription,
                channels: channels,
                presentationTimeStamp: sample.presentationTimeStamp
            )
        }
    }
}

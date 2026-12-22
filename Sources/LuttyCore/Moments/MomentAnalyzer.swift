import Accelerate
@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import os
import SoundAnalysis
import Vision

/// Extracts audio (SoundAnalysis + 50 ms RMS novelty) and visual (camera steadiness,
/// shift-compensated subject motion, face presence, saliency) signals for automatic moment
/// detection, caching both tracks through `AnalysisCache` / `AnalysisArtifactStore`.
public enum MomentAnalyzer {
    public struct Result: Sendable {
        public let signals: MomentSignalBundle
        public let suggested: [Moment]
        public let interest: ClipInterest
        public let usedAudioCache: Bool
        public let usedVisualCache: Bool

        public init(
            signals: MomentSignalBundle,
            suggested: [Moment],
            interest: ClipInterest,
            usedAudioCache: Bool,
            usedVisualCache: Bool
        ) {
            self.signals = signals
            self.suggested = suggested
            self.interest = interest
            self.usedAudioCache = usedAudioCache
            self.usedVisualCache = usedVisualCache
        }
    }

    public static let audioFeatureID = "moments.signals.audio"
    public static let audioModelID = "soundanalysis-rms-v1"
    public static let audioModelVersion = "1"
    public static let audioSchemaVersion = 1

    public static let visualFeatureID = "moments.signals.visual"
    public static let visualModelID = "vision-motion-saliency-v1"
    public static let visualModelVersion = "1"
    public static let visualSchemaVersion = 2

    private static let binDuration: Double = 0.5
    private static let audioSampleRate: Double = 16_000
    private static let rmsFrameDuration: Double = 0.05
    private static let maxVisualFrames = 2_400
    private static let visualLongEdge = 256
    private static let lumaGridWidth = 64
    private static let lumaGridHeight = 36

    private struct AudioCacheParameters: Encodable {
        let binDuration: Double
        let sampleRate: Double
        let rmsFrameDuration: Double
    }

    private struct VisualCacheParameters: Encodable {
        let binDuration: Double
        let longEdge: Int
        let inputProfile: String
    }

    /// Fast read-only cache lookup with zero media decoding.
    /// Returns `nil` unless both audio and visual signals are cached for `url`.
    package static func cachedResult(
        for url: URL,
        committed: ClipMoments = ClipMoments(),
        timeline: TimelineEdits = TimelineEdits(),
        inputProfile: InputProfile? = nil,
        parameters: MomentDetector.Parameters = .init(),
        cache: AnalysisCache? = .shared
    ) -> Result? {
        cachedSignals(for: url, inputProfile: inputProfile, cache: cache).map {
            cachedResult(signals: $0, for: url, committed: committed, timeline: timeline, parameters: parameters)
        }
    }

    /// The result `cachedResult(for:)` gives for a clip whose cached signals are already loaded.
    package static func cachedResult(
        signals bundle: MomentSignalBundle,
        for url: URL,
        committed: ClipMoments = ClipMoments(),
        timeline: TimelineEdits = TimelineEdits(),
        parameters: MomentDetector.Parameters = .init()
    ) -> Result {
        let detected = MomentDetector.detect(
            signals: bundle,
            committed: committed,
            timeline: timeline,
            parameters: parameters
        )
        return ShotMarkMoments.adding(to: Result(
            signals: bundle,
            suggested: detected.suggested,
            interest: detected.interest,
            usedAudioCache: true,
            usedVisualCache: true
        ), for: url, committed: committed, timeline: timeline)
    }

    /// Both cached signal tracks, or nil unless both are cached. This answers whether `cachedResult` would find a
    /// result, without scoring the moments.
    package static func cachedSignals(
        for url: URL,
        inputProfile: InputProfile? = nil,
        cache: AnalysisCache? = .shared
    ) -> MomentSignalBundle? {
        guard let cache, let keys = cacheKeys(for: url, inputProfile: inputProfile) else { return nil }
        return signals(
            audio: loadArtifact(MomentAudioSignals.self, for: keys.audio, from: cache),
            visual: loadArtifact(MomentVisualSignals.self, for: keys.visual, from: cache)
        )
    }

    /// `cachedSignals(for:)` for several clips, in order, with one cache connection per 32 clips. `visit` gets the
    /// clip's index. Throws only when the task is cancelled.
    package static func visitCachedSignals(
        for clips: [(url: URL, inputProfile: InputProfile?)],
        cache: AnalysisCache? = .shared,
        _ visit: (Int, MomentSignalBundle?) -> Void
    ) throws {
        for start in stride(from: 0, to: clips.count, by: 32) {
            try Task.checkCancellation()
            let chunk = start..<min(start + 32, clips.count)
            let keys = chunk.map { cacheKeys(for: clips[$0].url, inputProfile: clips[$0].inputProfile) }
            guard let leases = try? cache?.openArtifacts(
                for: keys.compactMap(\.self).flatMap { [$0.audio, $0.visual] }, touchLRU: false
            ) else {
                // One unreadable artifact fails the batch, but must not hide the other clips.
                for index in chunk {
                    try Task.checkCancellation()
                    visit(index, cachedSignals(for: clips[index].url, inputProfile: clips[index].inputProfile, cache: cache))
                }
                continue
            }
            defer { leases.values.forEach { $0.release() } }
            for (index, keys) in zip(chunk, keys) {
                try Task.checkCancellation()
                visit(index, keys.flatMap { keys in
                    signals(
                        audio: leases[keys.audio].flatMap { decodeArtifact(MomentAudioSignals.self, from: $0) },
                        visual: leases[keys.visual].flatMap { decodeArtifact(MomentVisualSignals.self, from: $0) }
                    )
                })
            }
        }
    }

    private static func cacheKeys(
        for url: URL, inputProfile: InputProfile?
    ) -> (audio: AnalysisCacheKey, visual: AnalysisCacheKey)? {
        guard let fingerprint = SourceFingerprint(url) else { return nil }
        let effectiveInput = inputProfile ?? PreviewMedia.defaultInput(for: url, inherited: nil)
        guard let audio = try? makeAudioCacheKey(source: fingerprint),
              let visual = try? makeVisualCacheKey(source: fingerprint, inputProfile: effectiveInput) else { return nil }
        return (audio, visual)
    }

    private static func signals(audio: MomentAudioSignals?, visual: MomentVisualSignals?) -> MomentSignalBundle? {
        guard let audio, let visual else { return nil }
        let duration = max(audio.duration, visual.duration)
        guard duration.isFinite, duration > 0 else { return nil }
        return MomentSignalBundle(
            duration: duration, binDuration: audio.binDuration, audio: audio, visual: visual
        )
    }

    /// Public cache lookup helper using the shared `AnalysisCache`.
    public static func cachedResult(
        for url: URL,
        committed: ClipMoments = ClipMoments(),
        timeline: TimelineEdits = TimelineEdits(),
        inputProfile: InputProfile? = nil,
        parameters: MomentDetector.Parameters = .init()
    ) -> Result? {
        cachedResult(
            for: url,
            committed: committed,
            timeline: timeline,
            inputProfile: inputProfile,
            parameters: parameters,
            cache: .shared
        )
    }

    /// Runs automatic moment analysis for `url` using the shared `AnalysisCache`.
    public static func analyze(
        url: URL,
        committed: ClipMoments = ClipMoments(),
        timeline: TimelineEdits = TimelineEdits(),
        inputProfile: InputProfile? = nil,
        force: Bool = false,
        parameters: MomentDetector.Parameters = .init()
    ) async throws -> Result {
        try await analyze(
            url: url,
            committed: committed,
            timeline: timeline,
            inputProfile: inputProfile,
            force: force,
            parameters: parameters,
            cache: .shared,
            context: nil
        )
    }

    /// Runs automatic moment analysis with explicit cache and optional scheduler context.
    package static func analyze(
        url: URL,
        committed: ClipMoments = ClipMoments(),
        timeline: TimelineEdits = TimelineEdits(),
        inputProfile: InputProfile? = nil,
        force: Bool = false,
        parameters: MomentDetector.Parameters = .init(),
        cache: AnalysisCache? = .shared,
        context: AnalysisJobContext? = nil
    ) async throws -> Result {
        try Task.checkCancellation()
        guard GradeEngine.isVideo(url) else {
            throw LuttyError.message("Moment analysis requires a video file.")
        }

        if inputProfile == nil {
            await PreviewMedia.CameraLogTags.shared.inspect(url)
        }
        try Task.checkCancellation()
        let effectiveInput = inputProfile ?? PreviewMedia.defaultInput(for: url, inherited: nil)

        let fingerprint = SourceFingerprint(url)
        let audioKey = fingerprint.flatMap { try? makeAudioCacheKey(source: $0) }
        let visualKey = fingerprint.flatMap { try? makeVisualCacheKey(source: $0, inputProfile: effectiveInput) }

        var audioSignals: MomentAudioSignals?
        var visualSignals: MomentVisualSignals?
        var usedAudioCache = false
        var usedVisualCache = false

        if !force, let cache {
            if let audioKey, let cached = loadArtifact(MomentAudioSignals.self, for: audioKey, from: cache) {
                audioSignals = cached
                usedAudioCache = true
            }
            if let visualKey, let cached = loadArtifact(MomentVisualSignals.self, for: visualKey, from: cache) {
                visualSignals = cached
                usedVisualCache = true
            }
        }

        if audioSignals == nil || visualSignals == nil {
            try await context?.checkpoint()
            try Task.checkCancellation()

            let asset = try await MediaFormats.prepareVideoAsset(url)
            let durationCM = try await withTaskCancellationHandler {
                try await asset.load(.duration)
            } onCancel: {
                asset.cancelLoading()
            }
            let duration = durationCM.seconds
            guard duration.isFinite, duration > 0 else {
                throw LuttyError.message("Video duration is unavailable for \(url.lastPathComponent).")
            }

            let needsAudio = audioSignals == nil
            let needsVisuals = visualSignals == nil
            if needsAudio {
                context?.reportProgress(AnalysisProgress(fraction: 0.05, stage: "Analysing audio", detail: url.lastPathComponent))
            }
            // The passes read the file separately and share no state. The audio result is handled first, so its
            // error wins, and leaving early cancels the visual pass.
            async let audioPass = needsAudio
                ? analyzeAudio(asset: asset, duration: duration, context: context) : nil
            async let visualPass = needsVisuals
                ? analyzeVisuals(
                    url: url,
                    asset: asset,
                    duration: duration,
                    inputProfile: effectiveInput,
                    context: context
                ) : nil

            if let computedAudio = try await audioPass {
                try Task.checkCancellation()
                audioSignals = computedAudio
                if let cache, let audioKey {
                    storeArtifact(computedAudio, for: audioKey, into: cache)
                }
            }
            if let computedVisual = try await visualPass {
                try Task.checkCancellation()
                visualSignals = computedVisual
                if let cache, let visualKey {
                    storeArtifact(computedVisual, for: visualKey, into: cache)
                }
            }
        }

        context?.reportProgress(AnalysisProgress(fraction: 0.95, stage: "Scoring moments", detail: url.lastPathComponent))
        let totalDuration = max(audioSignals?.duration ?? 0, visualSignals?.duration ?? 0)
        let bundle = MomentSignalBundle(
            duration: totalDuration,
            binDuration: binDuration,
            audio: audioSignals,
            visual: visualSignals
        )
        let detected = MomentDetector.detect(
            signals: bundle,
            committed: committed,
            timeline: timeline,
            parameters: parameters
        )
        context?.reportProgress(AnalysisProgress(fraction: 1.0, stage: "Finished", detail: url.lastPathComponent))
        return ShotMarkMoments.adding(to: Result(
            signals: bundle,
            suggested: detected.suggested,
            interest: detected.interest,
            usedAudioCache: usedAudioCache,
            usedVisualCache: usedVisualCache
        ), for: url, committed: committed, timeline: timeline)
    }

    // MARK: - Cache Helpers

    package static func seedCache(
        for url: URL,
        audio: MomentAudioSignals? = nil,
        visual: MomentVisualSignals? = nil,
        inputProfile: InputProfile = .display,
        into cache: AnalysisCache
    ) throws {
        guard let fingerprint = SourceFingerprint(url) else {
            throw LuttyError.message("Could not fingerprint \(url.lastPathComponent).")
        }
        if let audio {
            let key = try makeAudioCacheKey(source: fingerprint)
            storeArtifact(audio, for: key, into: cache)
        }
        if let visual {
            let key = try makeVisualCacheKey(source: fingerprint, inputProfile: inputProfile)
            storeArtifact(visual, for: key, into: cache)
        }
    }

    private static func makeAudioCacheKey(source: SourceFingerprint) throws -> AnalysisCacheKey {
        try AnalysisCacheKey(
            source: source,
            featureID: audioFeatureID,
            modelID: audioModelID,
            modelVersion: audioModelVersion,
            parameters: AudioCacheParameters(
                binDuration: binDuration,
                sampleRate: audioSampleRate,
                rmsFrameDuration: rmsFrameDuration
            ),
            schemaVersion: audioSchemaVersion
        )
    }

    private static func makeVisualCacheKey(source: SourceFingerprint, inputProfile: InputProfile) throws -> AnalysisCacheKey {
        try AnalysisCacheKey(
            source: source,
            featureID: visualFeatureID,
            modelID: visualModelID,
            modelVersion: visualModelVersion,
            parameters: VisualCacheParameters(
                binDuration: binDuration,
                longEdge: visualLongEdge,
                inputProfile: inputProfile.rawValue
            ),
            schemaVersion: visualSchemaVersion
        )
    }

    private static func loadArtifact<T: Decodable>(
        _ type: T.Type,
        for key: AnalysisCacheKey,
        from cache: AnalysisCache
    ) -> T? {
        guard let lease = try? cache.openArtifact(for: key, touchLRU: false) else { return nil }
        defer { lease.release() }
        return decodeArtifact(type, from: lease)
    }

    private static func decodeArtifact<T: Decodable>(_ type: T.Type, from lease: ArtifactLease) -> T? {
        guard let data = try? lease.mappedData() else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func storeArtifact<T: Encodable>(
        _ value: T,
        for key: AnalysisCacheKey,
        into cache: AnalysisCache
    ) {
        guard !Task.isCancelled else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "lutty-moment-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        guard (try? data.write(to: tempURL, options: .atomic)) != nil else { return }
        guard let lease = try? cache.putArtifact(fromFile: tempURL, for: key) else { return }
        lease.release()
    }

    // MARK: - Audio Pass

    private static let speechCandidates: Set<String> = [
        "speech", "conversation", "narration_monologue", "babbling", "whispering", "singing", "chatter",
    ]
    private static let laughterCandidates: Set<String> = [
        "laughter", "belly_laugh", "giggle", "chuckle_chortle", "snicker",
    ]
    private static let shoutCandidates: Set<String> = [
        "shout", "yell", "screaming", "children_shouting", "cheering", "applause",
    ]
    private static let noiseCandidates: Set<String> = [
        "engine", "engine_idling", "engine_accelerating_revving", "motorboat_speedboat",
        "wind", "wind_noise_microphone", "white_noise", "static", "hum",
    ]

    private struct ClassifiedWindow: Sendable {
        let start: Double
        let duration: Double
        let speech: Float
        let laughter: Float
        let shout: Float
        let noise: Float
    }

    private final class SoundCollector: NSObject, SNResultsObserving, @unchecked Sendable {
        private let speechLabels: Set<String>
        private let laughterLabels: Set<String>
        private let shoutLabels: Set<String>
        private let noiseLabels: Set<String>
        private let lock = OSAllocatedUnfairLock<([ClassifiedWindow], (any Error)?)>(initialState: ([], nil))

        init(knownLabels: Set<String>) {
            self.speechLabels = knownLabels.intersection(MomentAnalyzer.speechCandidates)
            self.laughterLabels = knownLabels.intersection(MomentAnalyzer.laughterCandidates)
            self.shoutLabels = knownLabels.intersection(MomentAnalyzer.shoutCandidates)
            self.noiseLabels = knownLabels.intersection(MomentAnalyzer.noiseCandidates)
        }

        var hasAnyLabels: Bool {
            !speechLabels.isEmpty || !laughterLabels.isEmpty || !shoutLabels.isEmpty || !noiseLabels.isEmpty
        }

        func request(_ request: any SNRequest, didProduce result: any SNResult) {
            guard let classification = result as? SNClassificationResult else { return }
            var speech: Float = 0
            var laughter: Float = 0
            var shout: Float = 0
            var noise: Float = 0
            for item in classification.classifications {
                let confidence = Float(item.confidence)
                guard confidence.isFinite, confidence > 0 else { continue }
                let id = item.identifier
                if speechLabels.contains(id) { speech = max(speech, confidence) }
                if laughterLabels.contains(id) { laughter = max(laughter, confidence) }
                if shoutLabels.contains(id) { shout = max(shout, confidence) }
                if noiseLabels.contains(id) { noise = max(noise, confidence) }
            }
            let start = classification.timeRange.start.seconds
            let duration = classification.timeRange.duration.seconds
            guard start.isFinite, duration.isFinite, duration > 0 else { return }
            let window = ClassifiedWindow(
                start: start,
                duration: duration,
                speech: min(1, max(0, speech)),
                laughter: min(1, max(0, laughter)),
                shout: min(1, max(0, shout)),
                noise: min(1, max(0, noise))
            )
            lock.withLock { state in
                state.0.append(window)
            }
        }

        func request(_ request: any SNRequest, didFailWithError error: any Error) {
            lock.withLock { state in
                if state.1 == nil { state.1 = error }
            }
        }

        func requestDidComplete(_ request: any SNRequest) {}

        func snapshot() -> [ClassifiedWindow] {
            lock.withLock { $0.0 }
        }
    }

    private static func selectPrimaryAudioTrack(in asset: AVAsset) async throws -> AVAssetTrack? {
        let inspected = try await AudioTrackSelection.inspect(asset: asset)
        let decision = AudioTrackSelection.select(from: inspected.map(\.info))
        switch decision {
        case .noAudio, .invalidPreferredTrack:
            return nil
        case .selected(let info):
            return inspected.first(where: { $0.info.trackID == info.trackID })?.track
        case .ambiguous(let candidates, _):
            let candidateIDs = Set(candidates.map(\.trackID))
            if let enabledMonoStereo = inspected.first(where: {
                candidateIDs.contains($0.info.trackID) && $0.info.isEnabled && $0.info.isNonSpatialMonoOrStereo
            }) {
                return enabledMonoStereo.track
            }
            if let firstCandidate = inspected.first(where: { candidateIDs.contains($0.info.trackID) }) {
                return firstCandidate.track
            }
            return inspected.first?.track
        }
    }

    private static func analyzeAudio(
        asset: AVAsset,
        duration: Double,
        context: AnalysisJobContext?
    ) async throws -> MomentAudioSignals {
        try Task.checkCancellation()
        guard let track = try await selectPrimaryAudioTrack(in: asset) else {
            return MomentAudioSignals.silent(duration: duration, binDuration: binDuration)
        }

        let trackTimeRange = (try? await track.load(.timeRange)) ?? CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600))
        let audioStartOffset = trackTimeRange.start.isNumeric && trackTimeRange.start.seconds.isFinite
            ? max(0, trackTimeRange.start.seconds) : 0

        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: audioSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw reader.error ?? LuttyError.message("Could not configure audio reader for moment analysis.")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? LuttyError.message("Could not start reading audio for moment analysis.")
        }
        defer {
            if reader.status == .reading { reader.cancelReading() }
        }

        // Prepare SoundAnalysis stream analyzer with graceful fallback to loudness-only if unavailable.
        let pcmFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: audioSampleRate,
            channels: 1,
            interleaved: false
        )
        var streamAnalyzer: SNAudioStreamAnalyzer?
        var collector: SoundCollector?
        if let pcmFormat, let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) {
            let known = Set(request.knownClassifications)
            let soundCollector = SoundCollector(knownLabels: known)
            if soundCollector.hasAnyLabels {
                request.windowDuration = CMTime(seconds: 1.0, preferredTimescale: 1000)
                request.overlapFactor = 0.5
                let analyzer = SNAudioStreamAnalyzer(format: pcmFormat)
                if (try? analyzer.add(request, withObserver: soundCollector)) != nil {
                    streamAnalyzer = analyzer
                    collector = soundCollector
                }
            }
        }

        let samplesPerRMSFrame = max(1, Int((audioSampleRate * rmsFrameDuration).rounded()))
        var rmsLevelsDB: [Double] = []
        rmsLevelsDB.reserveCapacity(Int(ceil(duration / rmsFrameDuration)) + 4)

        var currentSumSq = 0.0
        var currentCount = 0
        var totalFramesRead: AVAudioFramePosition = 0
        var scratch: [Float] = []
        var buffersRead = 0

        func consumeSamples(_ ptr: UnsafePointer<Float>, count: Int) {
            var idx = 0
            while idx < count {
                let sample = Double(ptr[idx])
                if sample.isFinite {
                    currentSumSq += sample * sample
                }
                currentCount += 1
                if currentCount == samplesPerRMSFrame {
                    let rms = sqrt(max(0, currentSumSq / Double(currentCount)))
                    rmsLevelsDB.append(20.0 * log10(max(rms, 1e-4)))
                    currentSumSq = 0
                    currentCount = 0
                }
                idx += 1
            }

            if let streamAnalyzer, let pcmFormat, count > 0 {
                // Feed AVAudioPCMBuffer chunks to SNAudioStreamAnalyzer.
                let chunkLimit = 16_384
                var offset = 0
                while offset < count {
                    let step = min(chunkLimit, count - offset)
                    if let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(step)),
                       let dest = buffer.floatChannelData?[0] {
                        buffer.frameLength = AVAudioFrameCount(step)
                        dest.update(from: ptr.advanced(by: offset), count: step)
                        streamAnalyzer.analyze(buffer, atAudioFramePosition: totalFramesRead + AVAudioFramePosition(offset))
                    }
                    offset += step
                }
            }
            totalFramesRead += AVAudioFramePosition(count)
        }

        while reader.status == .reading {
            try Task.checkCancellation()
            if buffersRead % 32 == 0 {
                try await context?.checkpoint()
            }
            guard let sampleBuffer = output.copyNextSampleBuffer() else { break }
            defer { CMSampleBufferInvalidate(sampleBuffer) }
            buffersRead += 1

            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            var lengthAtOffset = 0
            var totalLength = 0
            var pointer: UnsafeMutablePointer<Int8>?
            guard CMBlockBufferGetDataPointer(
                block,
                atOffset: 0,
                lengthAtOffsetOut: &lengthAtOffset,
                totalLengthOut: &totalLength,
                dataPointerOut: &pointer
            ) == kCMBlockBufferNoErr, totalLength >= MemoryLayout<Float>.size else { continue }

            let floatCount = totalLength / MemoryLayout<Float>.size
            if let pointer,
               lengthAtOffset == totalLength,
               UInt(bitPattern: pointer) % UInt(MemoryLayout<Float>.alignment) == 0 {
                pointer.withMemoryRebound(to: Float.self, capacity: floatCount) { floats in
                    consumeSamples(floats, count: floatCount)
                }
            } else {
                let requiredFloats = (totalLength + MemoryLayout<Float>.size - 1) / MemoryLayout<Float>.size
                if scratch.count < requiredFloats {
                    scratch = [Float](repeating: 0, count: requiredFloats)
                }
                let status = scratch.withUnsafeMutableBytes { raw -> OSStatus in
                    guard let base = raw.baseAddress else { return kCMBlockBufferBadPointerParameterErr }
                    return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: totalLength, destination: base)
                }
                guard status == kCMBlockBufferNoErr else { continue }
                scratch.withUnsafeBufferPointer { buf in
                    guard let base = buf.baseAddress else { return }
                    consumeSamples(base, count: floatCount)
                }
            }
        }

        try Task.checkCancellation()
        if reader.status == .failed {
            throw reader.error ?? LuttyError.message("Audio decoding failed during moment analysis.")
        }

        if currentCount >= samplesPerRMSFrame / 2 {
            let rms = sqrt(max(0, currentSumSq / Double(currentCount)))
            rmsLevelsDB.append(20.0 * log10(max(rms, 1e-4)))
        }

        streamAnalyzer?.completeAnalysis()
        try Task.checkCancellation()

        let binCount = max(1, Int(ceil(duration / binDuration)))
        guard !rmsLevelsDB.isEmpty else {
            return MomentAudioSignals.silent(duration: duration, binDuration: binDuration)
        }

        // Compute rolling 20 s median floor (±200 frames of 50 ms) and 0.5 s loudness novelty bins.
        let framesPerBin = max(1, Int((binDuration / rmsFrameDuration).rounded()))
        let rollingHalfWindow = Int((10.0 / rmsFrameDuration).rounded()) // 200 frames = 10 s each side -> 20 s total
        let localHalfWindow = max(1, framesPerBin / 2)

        var loudnessNovelty = [Float](repeating: 0, count: binCount)
        var noveltyFloor = SlidingMedian(rmsLevelsDB)
        for bin in 0..<binCount {
            let sourceCenter = (Double(bin) + 0.5) * binDuration
            let audioTime = sourceCenter - audioStartOffset
            guard audioTime >= 0 else { continue }
            let frameIdx = Int((audioTime / rmsFrameDuration).rounded())
            guard frameIdx >= 0, frameIdx < rmsLevelsDB.count else { continue }

            let localStart = max(0, frameIdx - localHalfWindow)
            let localEnd = min(rmsLevelsDB.count, frameIdx + localHalfWindow + 1)
            let localLevel = median(of: rmsLevelsDB[localStart..<localEnd])

            let floorStart = max(0, frameIdx - rollingHalfWindow)
            let floorEnd = min(rmsLevelsDB.count, frameIdx + rollingHalfWindow + 1)
            let floorLevel = noveltyFloor.median(of: floorStart..<floorEnd)

            let novelty = max(0.0, min(1.0, (localLevel - floorLevel) / 12.0))
            loudnessNovelty[bin] = Float(novelty)
        }

        // Speech gap timestamps: local quiet minima below rolling median floor - 3 dB (or <= -45 dBFS).
        var speechGapTimes: [Double] = []
        let minGapSpacingFrames = max(1, Int((0.25 / rmsFrameDuration).rounded()))
        var lastGapFrame = -minGapSpacingFrames
        if rmsLevelsDB.count >= 3 {
            var gapFloor = SlidingMedian(rmsLevelsDB)
            for idx in 1..<(rmsLevelsDB.count - 1) {
                guard idx - lastGapFrame >= minGapSpacingFrames else { continue }
                let level = rmsLevelsDB[idx]
                guard level <= rmsLevelsDB[idx - 1] && level <= rmsLevelsDB[idx + 1] else { continue }
                let floorStart = max(0, idx - rollingHalfWindow)
                let floorEnd = min(rmsLevelsDB.count, idx + rollingHalfWindow + 1)
                let floorLevel = gapFloor.median(of: floorStart..<floorEnd)
                if level <= floorLevel - 3.0 || level <= -45.0 {
                    let timestamp = audioStartOffset + (Double(idx) + 0.5) * rmsFrameDuration
                    if timestamp >= 0 && timestamp <= duration {
                        speechGapTimes.append(timestamp)
                        lastGapFrame = idx
                    }
                }
            }
        }

        var speechBins = [Float](repeating: 0, count: binCount)
        var laughterBins = [Float](repeating: 0, count: binCount)
        var shoutBins = [Float](repeating: 0, count: binCount)
        var noiseBins = [Float](repeating: 0, count: binCount)

        if let windows = collector?.snapshot() {
            for window in windows {
                let winStart = audioStartOffset + window.start
                let winEnd = winStart + window.duration
                let firstBin = max(0, Int(floor(winStart / binDuration)))
                let lastBin = min(binCount - 1, Int(floor(max(winStart, winEnd - 1e-6) / binDuration)))
                guard firstBin <= lastBin else { continue }
                for bin in firstBin...lastBin {
                    speechBins[bin] = max(speechBins[bin], window.speech)
                    laughterBins[bin] = max(laughterBins[bin], window.laughter)
                    shoutBins[bin] = max(shoutBins[bin], window.shout)
                    noiseBins[bin] = max(noiseBins[bin], window.noise)
                }
            }
        }

        return MomentAudioSignals(
            duration: duration,
            binDuration: binDuration,
            loudnessNovelty: loudnessNovelty,
            speech: speechBins,
            laughter: laughterBins,
            shout: shoutBins,
            noisePenalty: noiseBins,
            speechGapTimes: speechGapTimes
        )
    }

    private static func median(of slice: ArraySlice<Double>) -> Double {
        median(ofSorted: slice.sorted())
    }

    private static func median(ofSorted sorted: [Double]) -> Double {
        guard !sorted.isEmpty else { return -80 }
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return 0.5 * (sorted[mid - 1] + sorted[mid])
    }

    /// Medians of finite values over windows whose two ends only move forward. It keeps the window sorted, so each
    /// value enters and leaves once instead of every window being sorted again.
    package struct SlidingMedian {
        private let values: [Double]
        private var sorted: [Double] = []
        private var window = 0..<0

        package init(_ values: [Double]) {
            self.values = values
        }

        package mutating func median(of next: Range<Int>) -> Double {
            precondition(next.lowerBound >= window.lowerBound && next.upperBound >= window.upperBound)
            for index in window.lowerBound..<min(next.lowerBound, window.upperBound) {
                sorted.remove(at: position(of: values[index]))
            }
            for index in max(window.upperBound, next.lowerBound)..<next.upperBound {
                sorted.insert(values[index], at: position(of: values[index]))
            }
            window = next
            return MomentAnalyzer.median(ofSorted: sorted)
        }

        /// The first position whose value isn't less than `value`.
        private func position(of value: Double) -> Int {
            var low = 0
            var high = sorted.count
            while low < high {
                let middle = (low + high) / 2
                if sorted[middle] < value { low = middle + 1 } else { high = middle }
            }
            return low
        }
    }

    // MARK: - Visual Pass

    private static func analyzeVisuals(
        url: URL,
        asset: AVAsset,
        duration: Double,
        inputProfile: InputProfile,
        context: AnalysisJobContext?
    ) async throws -> MomentVisualSignals {
        try Task.checkCancellation()
        context?.reportProgress(AnalysisProgress(fraction: 0.45, stage: "Analysing visuals", detail: url.lastPathComponent))
        let binCount = max(1, Int(ceil(duration / binDuration)))

        // Gently adapt sampling step on very long (> 20 min) clips to stay within maxVisualFrames.
        let sampleStep = max(binDuration, duration / Double(maxVisualFrames))
        let sampleCount = max(1, min(maxVisualFrames, Int(ceil(duration / sampleStep))))

        let isHDR: Bool
        if let videoTrack = try? await asset.loadTracks(withMediaType: .video).first,
           let descriptions = try? await videoTrack.load(.formatDescriptions) {
            isHDR = VideoTransfer.of(descriptions).isHDR
        } else {
            isHDR = false
        }
        try Task.checkCancellation()
        let usesNeutralPipeline = inputProfile != .display || isHDR || MediaFormats.isMatroska(url)
        let scrubber: VideoScrubber? = usesNeutralPipeline
            ? VideoScrubber(source: url, longEdge: visualLongEdge, input: inputProfile)
            : nil
        let engine: GradeEngine? = usesNeutralPipeline ? GradeEngine() : nil
        var neutralGrade = Grade()
        neutralGrade.input = inputProfile
        neutralGrade.rendering = .neutral

        let generator: AVAssetImageGenerator?
        if !usesNeutralPipeline {
            let imageGen = AVAssetImageGenerator(asset: asset)
            imageGen.appliesPreferredTrackTransform = true
            imageGen.maximumSize = CGSize(width: visualLongEdge, height: visualLongEdge)
            let tolerance = CMTime(seconds: min(0.15, sampleStep * 0.35), preferredTimescale: 600)
            imageGen.requestedTimeToleranceBefore = tolerance
            imageGen.requestedTimeToleranceAfter = tolerance
            generator = imageGen
        } else {
            generator = nil
        }

        var instabilityBins = [Float](repeating: 0, count: binCount)
        var motionBins = [Float](repeating: 0, count: binCount)
        var faceBins = [Float](repeating: 0, count: binCount)
        var saliencyBins = [Float](repeating: 0, count: binCount)

        var decodedFrames = 0
        let samples = VisualSampleReader(
            generator: generator, scrubber: scrubber, engine: engine, neutralGrade: neutralGrade,
            duration: duration, sampleStep: sampleStep, sampleCount: sampleCount, context: context
        )
        // Samples decode in order. Vision looks at each sample alone or with the one before it, so those overlap.
        try await withOrderedAnalysis(limit: 4) {
            try await samples.next()
        } analyse: { (sample: VisualSample) -> VisualMetrics in
            measure(sample)
        } consume: { metrics in
            try Task.checkCancellation()
            let sampleIndex = metrics.sampleIndex
            decodedFrames += 1

            // Map sample onto overlapping 0.5 s bins.
            let spanStart = Double(sampleIndex) * sampleStep
            let spanEnd = min(duration, Double(sampleIndex + 1) * sampleStep)
            let firstBin = max(0, Int(floor(spanStart / binDuration)))
            let lastBin = min(binCount - 1, Int(floor(max(spanStart, spanEnd - 1e-6) / binDuration)))
            if firstBin <= lastBin {
                for bin in firstBin...lastBin {
                    instabilityBins[bin] = max(instabilityBins[bin], metrics.instability)
                    motionBins[bin] = max(motionBins[bin], metrics.motion)
                    faceBins[bin] = max(faceBins[bin], metrics.faces)
                    saliencyBins[bin] = max(saliencyBins[bin], metrics.saliency)
                }
            }

            if sampleIndex % 4 == 0 || sampleIndex + 1 == sampleCount {
                let frac = 0.45 + 0.50 * (Double(sampleIndex + 1) / Double(sampleCount))
                context?.reportProgress(AnalysisProgress(fraction: frac, stage: "Analysing visuals", detail: url.lastPathComponent))
            }
            return true
        }

        try Task.checkCancellation()
        guard decodedFrames > 0 else {
            throw LuttyError.message("Could not decode video frames for \(url.lastPathComponent).")
        }

        return MomentVisualSignals(
            duration: duration,
            binDuration: binDuration,
            cameraInstability: instabilityBins,
            subjectMotion: motionBins,
            facePresence: faceBins,
            saliency: saliencyBins
        )
    }

    private struct DecodedSample: Sendable {
        let image: CGImage
        let luma: [Float]?
    }

    private struct VisualSample: Sendable {
        let index: Int
        let current: DecodedSample
        /// The last sample that decoded before this one.
        let previous: DecodedSample?
    }

    private struct VisualMetrics: Sendable {
        let sampleIndex: Int
        let instability: Float
        let motion: Float
        let faces: Float
        let saliency: Float
    }

    /// Decodes the samples in order and skips those that fail. Calls to `next` must not overlap.
    private final class VisualSampleReader: @unchecked Sendable {
        private let generator: AVAssetImageGenerator?
        private let scrubber: VideoScrubber?
        private let engine: GradeEngine?
        private let neutralGrade: Grade
        private let duration: Double
        private let sampleStep: Double
        private let sampleCount: Int
        private let context: AnalysisJobContext?
        private var nextIndex = 0
        private var previous: DecodedSample?

        init(
            generator: AVAssetImageGenerator?, scrubber: VideoScrubber?, engine: GradeEngine?, neutralGrade: Grade,
            duration: Double, sampleStep: Double, sampleCount: Int, context: AnalysisJobContext?
        ) {
            self.generator = generator
            self.scrubber = scrubber
            self.engine = engine
            self.neutralGrade = neutralGrade
            self.duration = duration
            self.sampleStep = sampleStep
            self.sampleCount = sampleCount
            self.context = context
        }

        func next() async throws -> VisualSample? {
            while nextIndex < sampleCount {
                try Task.checkCancellation()
                try await context?.checkpoint()
                let index = nextIndex
                nextIndex += 1
                let image = await decode(at: min(max(0, duration - 0.01), (Double(index) + 0.5) * sampleStep))
                try Task.checkCancellation()
                guard let image else { continue }
                let current = DecodedSample(image: image, luma: MomentAnalyzer.extractGrayscale64x36(from: image))
                defer { previous = current }
                return VisualSample(index: index, current: current, previous: previous)
            }
            return nil
        }

        private func decode(at timestamp: Double) async -> CGImage? {
            if let scrubber, let engine {
                guard let frame = try? await scrubber.frame(at: timestamp, precision: .fast) else { return nil }
                let rendered = engine.render(frame.image, with: neutralGrade, at: frame.time, includeText: false)
                let extent = rendered.extent.integral
                guard !extent.isEmpty, !extent.isInfinite else { return nil }
                return engine.context.createCGImage(rendered, from: extent)
            }
            guard let generator else { return nil }
            return try? await generator.image(at: CMTime(seconds: timestamp, preferredTimescale: 600)).image
        }
    }

    private static func measure(_ sample: VisualSample) -> VisualMetrics {
        autoreleasepool {
            let cgImage = sample.current.image
            var instability: Float = 0
            var motion: Float = 0

            if let previous = sample.previous, let prevLuma = previous.luma, let curLuma = sample.current.luma {
                var shiftX: CGFloat = 0
                var shiftY: CGFloat = 0
                let regRequest = VNTranslationalImageRegistrationRequest(targetedCGImage: previous.image)
                let regHandler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                if (try? regHandler.perform([regRequest])) != nil,
                   let observation = regRequest.results?.first as? VNImageTranslationAlignmentObservation {
                    shiftX = observation.alignmentTransform.tx
                    shiftY = observation.alignmentTransform.ty
                }
                let normX = Double(shiftX) / Double(max(1, cgImage.width))
                let normY = Double(shiftY) / Double(max(1, cgImage.height))
                let shiftMag = hypot(normX, normY)
                instability = Float(min(1.0, max(0.0, shiftMag / 0.12)))

                // Vision returns bottom-left shifts aligning prev -> cur: x_cur = x_prev + tx, y_cur_bl = y_prev_bl + ty.
                // Top-down luma rows flip Y (y_prev_td = y_cur_td + ty), while X stays left-to-right (x_prev = x_cur - tx).
                let dx = Int((-normX * Double(lumaGridWidth)).rounded())
                let dy = Int((normY * Double(lumaGridHeight)).rounded())
                let mad = shiftCompensatedMAD(current: curLuma, previous: prevLuma, dx: dx, dy: dy)
                motion = Float(min(1.0, max(0.0, mad / 0.18)))
            }

            let faceRequest = VNDetectFaceRectanglesRequest()
            faceRequest.revision = VNDetectFaceRectanglesRequestRevision3
            let saliencyRequest = VNGenerateAttentionBasedSaliencyImageRequest()
            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            var faceScore: Float = 0
            var saliencyScore: Float = 0
            if (try? handler.perform([faceRequest, saliencyRequest])) != nil {
                if let faces = faceRequest.results, !faces.isEmpty {
                    for face in faces {
                        let area = Float(face.boundingBox.width * face.boundingBox.height)
                        let sizeFactor = min(1.0, sqrt(max(0, area)) * 3.5)
                        let candidate = min(1.0, max(0.0, face.confidence * (0.55 + 0.45 * sizeFactor)))
                        faceScore = max(faceScore, candidate)
                    }
                }
                if let salObs = saliencyRequest.results?.first as? VNSaliencyImageObservation {
                    saliencyScore = computeSaliencyScore(from: salObs)
                }
            }
            return VisualMetrics(
                sampleIndex: sample.index, instability: instability, motion: motion,
                faces: faceScore, saliency: saliencyScore
            )
        }
    }

    private static func extractGrayscale64x36(from image: CGImage) -> [Float]? {
        let width = lumaGridWidth
        let height = lumaGridHeight
        var bytes = [UInt8](repeating: 0, count: width * height)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var floats = [Float](repeating: 0, count: width * height)
        vDSP_vfltu8(bytes, 1, &floats, 1, vDSP_Length(bytes.count))
        var scale: Float = 1.0 / 255.0
        vDSP_vsmul(floats, 1, &scale, &floats, 1, vDSP_Length(floats.count))
        return floats
    }

    private static func shiftCompensatedMAD(current: [Float], previous: [Float], dx: Int, dy: Int) -> Double {
        let width = lumaGridWidth
        let height = lumaGridHeight
        guard current.count == width * height, previous.count == width * height else { return 0 }
        let clampedDX = max(-width / 2, min(width / 2, dx))
        let clampedDY = max(-height / 2, min(height / 2, dy))

        let yStart = max(0, -clampedDY)
        let yEnd = min(height, height - clampedDY)
        let xStart = max(0, -clampedDX)
        let xEnd = min(width, width - clampedDX)
        guard xStart < xEnd, yStart < yEnd else { return 0 }

        var sum: Double = 0
        var count = 0
        for y in yStart..<yEnd {
            let curRow = y * width
            let prevRow = (y + clampedDY) * width
            for x in xStart..<xEnd {
                let diff = abs(Double(current[curRow + x]) - Double(previous[prevRow + x + clampedDX]))
                sum += diff
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 0
    }

    private static func computeSaliencyScore(from observation: VNSaliencyImageObservation) -> Float {
        var objectScore: Float = 0
        if let objects = observation.salientObjects, !objects.isEmpty {
            let maxArea = objects.map { Float($0.boundingBox.width * $0.boundingBox.height) }.max() ?? 0
            // Well-framed salient subject typically occupies 4%–45% of frame.
            let areaFactor = min(1.0, sqrt(max(0, maxArea)) * 2.2)
            let maxConf = objects.map(\.confidence).max() ?? 0.5
            objectScore = min(1.0, max(0.0, areaFactor * maxConf))
        }

        let buffer = observation.pixelBuffer
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent32Float else {
            return objectScore
        }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return objectScore }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0, bytesPerRow >= width * MemoryLayout<Float>.size else { return objectScore }

        var peak: Float = 0
        var sum: Float = 0
        let total = width * height
        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float.self)
            for x in 0..<width {
                let v = row[x]
                if v.isFinite {
                    if v > peak { peak = v }
                    sum += v
                }
            }
        }
        let mean = total > 0 ? sum / Float(total) : 0
        // Contrast of attention peak over background measures focused subject presence.
        let heatmapScore = min(1.0, max(0.0, (peak - mean) * 1.4))
        return max(objectScore, heatmapScore)
    }
}

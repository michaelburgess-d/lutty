@preconcurrency import AVFoundation
import Foundation
import os

/// How one audio track is exported, resolved once and shared by loudness analysis, the codec
/// ceiling check and the writer.
///
/// Delivery policy:
/// - Passthrough copies an untouched AAC or QuickTime PCM bitstream. Nothing is decoded, limited or measured.
/// - A PCM master with neutral edits, no cuts and an unchanged layout is decoded to 24-bit PCM unprocessed.
/// - Everything else, including a neutral AAC transcode, runs the audio chain at the delivered rate
///   and channel count. Its limiter holds the delivery's true-peak ceiling; for AAC that ceiling
///   is verified on the decoded encoder output.
struct AudioTrackPlan {
    let format: CMAudioFormatDescription
    let isEnabled: Bool
    let languageCode: String?
    let extendedLanguageTag: String?
    /// Whether the source bitstream may be copied as it is.
    let passthrough: Bool
    /// Whether a decoded track runs the audio chain.
    let processes: Bool
    var delivery: AudioDeliveryFormat
    let writerSettings: [String: Any]
    let hasBoundaryFades: Bool

    /// The delivered format the chain renders, or nil when the track is copied or decoded unprocessed.
    var processedDelivery: AudioDeliveryFormat? { passthrough || !processes ? nil : delivery }

    static func resolve(track: AVAssetTrack, bitrate: Int?, requestedChannels: Int?, container: String,
                        edits: AudioEdits, timelineChangesPlayback: Bool, truncated: Bool) async throws -> Self {
        let formats = try await track.load(.formatDescriptions)
        guard let format = formats.first, let stream = AudioExportConfig.decodedFormat(of: format),
              stream.mSampleRate > 0, stream.mChannelsPerFrame > 0 else {
            throw LuttyError.message("Audio track format is unavailable.")
        }
        let sourceChannels = Int(stream.mChannelsPerFrame)
        let isEnabled = try await track.load(.isEnabled)
        let languageCode = try await track.load(.languageCode)
        let extendedLanguageTag = try await track.load(.extendedLanguageTag)
        let estimatedDataRate = (try? await track.load(.estimatedDataRate)) ?? 0
        let hasBoundaryFades = AudioEditing.hasBoundaryFades(for: track)
        let passthrough = AudioExportConfig.canPassthroughAudio(
            formatID: stream.mFormatID, estimatedBitrate: estimatedDataRate, targetBitrate: bitrate,
            requestedChannels: requestedChannels, container: container, edits: edits,
            timelineChangesPlayback: timelineChangesPlayback || hasBoundaryFades, truncated: truncated)
        let sourceLayout = AudioDeliveryFormat.layoutData(of: format)

        let delivery: AudioDeliveryFormat
        var settings: [String: Any]
        if let bitrate {
            let aac = try AudioExportConfig.validateAndResolveAAC(
                requestedBitrate: bitrate, requestedChannels: requestedChannels,
                sourceChannels: sourceChannels, sourceSampleRate: stream.mSampleRate)
            delivery = AudioDeliveryFormat(sampleRate: aac.sampleRate, sourceChannels: sourceChannels,
                                           outputChannels: aac.channels,
                                           ceilingDB: AudioTruePeak.ceilingDB(aacBitrate: aac.bitrate, channels: aac.channels),
                                           sourceLayout: sourceLayout, aac: aac)
            settings = AudioExportConfig.aacOutputSettings(for: aac)
        } else {
            delivery = AudioDeliveryFormat(sampleRate: stream.mSampleRate, sourceChannels: sourceChannels,
                                           outputChannels: requestedChannels ?? sourceChannels,
                                           ceilingDB: AudioTruePeak.defaultCeilingDB, sourceLayout: sourceLayout, aac: nil)
            settings = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
                AVSampleRateKey: delivery.sampleRate, AVNumberOfChannelsKey: delivery.outputChannels,
            ]
        }
        if let layout = delivery.outputLayout { settings[AVChannelLayoutKey] = layout }
        let processes = bitrate != nil || !edits.isNeutral || timelineChangesPlayback || hasBoundaryFades
            || truncated || delivery.outputChannels != sourceChannels
        return Self(format: format, isEnabled: isEnabled, languageCode: languageCode,
                    extendedLanguageTag: extendedLanguageTag, passthrough: passthrough, processes: processes,
                    delivery: delivery, writerSettings: settings, hasBoundaryFades: hasBoundaryFades)
    }
}

/// Decoded sample buffers for one audio track.
protocol AudioSampleSource: AnyObject {
    func start() throws
    /// The next buffer, or nil at the end, on failure or after cancellation.
    func next() -> CMSampleBuffer?
    /// Whether the source reached its end without an error or cancellation.
    var completed: Bool { get }
    var error: Error? { get }
    /// Stops reading. Called only from the reading thread, never while `next()` is running.
    func cancel()
}

final class AssetReaderAudioSource: AudioSampleSource {
    private let reader: AVAssetReader
    private let output: AVAssetReaderOutput

    init(reader: AVAssetReader, output: AVAssetReaderOutput) {
        self.reader = reader
        self.output = output
    }

    func start() throws {
        guard reader.startReading() else { throw reader.error ?? LuttyError.message("Could not start audio decoding.") }
    }

    func next() -> CMSampleBuffer? { output.copyNextSampleBuffer() }
    var completed: Bool { reader.status == .completed }
    var error: Error? { reader.error }
    func cancel() { if reader.status == .reading { reader.cancelReading() } }
}

/// Pulls a track's audio for the writer, through the renderer when the track is processed.
///
/// `cancel()` may come from any thread. AVAssetReader can crash when cancelled during a read, so the
/// stream stops at the next check between reads, then cancels the reader and releases it and the
/// chain on the reading thread. The chain's tail is flushed only after a clean end of the source.
final class ProcessedAudioStream {
    private var source: AudioSampleSource?
    private var renderer: AudioExportRenderer?
    private let monitor: AudioEditing.BoundaryTapMonitor?
    private let aborted = OSAllocatedUnfairLock(initialState: false)
    private var started = false
    private var finished = false
    private var pending: [CMSampleBuffer] = []

    init(source: AudioSampleSource, renderer: AudioExportRenderer?, monitor: AudioEditing.BoundaryTapMonitor? = nil) {
        self.source = source
        self.renderer = renderer
        self.monitor = monitor
    }

    var isAborted: Bool { aborted.withLock { $0 } }

    func cancel() { aborted.withLock { $0 = true } }

    func next() throws -> CMSampleBuffer? {
        if !pending.isEmpty { return pending.removeFirst() }
        guard !finished, let source else { return nil }
        guard !isAborted else {
            release()
            return nil
        }
        if !started {
            try source.start()
            started = true
        }
        while !isAborted, let sample = source.next() {
            guard !isAborted else { break }
            guard sample.numSamples > 0 else { continue }
            guard let renderer else { return sample }
            // The chain's latency withholds the first buffers; keep reading until audio emerges.
            pending = try renderer.render(sample)
            if !pending.isEmpty { return pending.removeFirst() }
        }
        if isAborted {
            release()
            return nil
        }
        if let error = source.error {
            release()
            throw error
        }
        guard source.completed else {
            release()
            throw LuttyError.message("Audio decoding stopped before the end of the track.")
        }
        try monitor?.check()
        let tail = try renderer?.finish() ?? []
        release()
        pending = tail
        return pending.isEmpty ? nil : pending.removeFirst()
    }

    private func release() {
        finished = true
        source?.cancel()
        source = nil
        renderer = nil
    }
}

/// One audio track of an export: its writer input and the stream that feeds it.
final class AudioPipe {
    let input: AVAssetWriterInput
    let plan: AudioTrackPlan
    private let stream: ProcessedAudioStream

    init(track: AVAssetTrack, plan: AudioTrackPlan, edits: AudioEdits, gain: Double,
         reader: AVAssetReader, writer: AVAssetWriter) async throws {
        self.plan = plan
        if plan.passthrough {
            let passOutput = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            passOutput.alwaysCopiesSampleData = false
            let passInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: plan.format)
            Self.label(passInput, plan)
            if reader.canAdd(passOutput), writer.canAdd(passInput) {
                reader.add(passOutput)
                writer.add(passInput)
                input = passInput
                stream = ProcessedAudioStream(source: AssetReaderAudioSource(reader: reader, output: passOutput),
                                              renderer: nil)
                return
            }
        }

        let delivery = plan.delivery
        let output: AVAssetReaderOutput
        let renderer: AudioExportRenderer?
        var monitor: AudioEditing.BoundaryTapMonitor?
        if plan.processes || plan.passthrough {
            // The reader converts the rate and applies the timeline's fades and crossfades; the
            // renderer applies the edits, the limiter and the channel mapping at the delivered rate.
            let edited = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: delivery.decodeSettings)
            let boundaries = try await AudioEditing.boundaryPlan(for: track)
            if let mix = try AudioEditing.boundaryMix(for: track, plan: boundaries) {
                edited.audioMix = mix.mix
                monitor = mix.monitor
            }
            output = edited
            renderer = try AudioExportRenderer(edits: edits, gain: gain, delivery: delivery,
                                               channelLabels: AudioEditing.channelLabels(for: plan.format))
        } else {
            var decode = plan.writerSettings
            decode[AVSampleRateKey] = nil
            decode[AVNumberOfChannelsKey] = nil
            decode[AVChannelLayoutKey] = nil
            output = AVAssetReaderTrackOutput(track: track, outputSettings: decode)
            renderer = nil
        }
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output), writer.canApply(outputSettings: plan.writerSettings, forMediaType: .audio) else {
            throw LuttyError.message("Could not set up audio export.")
        }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: plan.writerSettings)
        Self.label(input, plan)
        guard writer.canAdd(input) else { throw LuttyError.message("Could not add audio to the export.") }
        reader.add(output)
        writer.add(input)
        self.input = input
        stream = ProcessedAudioStream(source: AssetReaderAudioSource(reader: reader, output: output),
                                      renderer: renderer, monitor: monitor)
    }

    private static func label(_ input: AVAssetWriterInput, _ plan: AudioTrackPlan) {
        input.marksOutputTrackAsEnabled = plan.isEnabled
        input.languageCode = plan.languageCode
        input.extendedLanguageTag = plan.extendedLanguageTag
    }

    func readNextSample() throws -> CMSampleBuffer? { try stream.next() }

    /// Stops the pipe at its next read. Safe from any thread.
    func cancel() { stream.cancel() }
}

/// Holds AAC deliveries to their decoded true-peak ceiling.
///
/// The encoder can overshoot the limiter's ceiling, and its overshoot changes with level in ways that
/// differ by codec and rate. Before the export writes the file, each AAC track's processed audio is
/// encoded alone with the delivery's settings and decoded again, up to `attempts` times:
/// - The limiter's ceiling is lowered. This shapes only peaks and keeps the loudness target. Each step
///   is the excess plus `margin`, divided by how far the decoded peak followed the previous step. Codec
///   noise can make that response small or even negative, so it counts as at least `minimumSlope`.
/// - Only once the limiter has been lowered by `maximumCorrectionDB` is the programme gain trimmed.
///   The ceiling then wins over the loudness target, by at most `maximumTrimDB`.
/// - With Normalize Loudness, the decoded file is metered too. Low-rate encoders remove high-frequency
///   energy that K-weighting counts, so a delivery more than `loudnessTolerance` from its reference has
///   its gain corrected by up to `maximumLoudnessCorrectionDB` and is checked against the ceiling again.
///   The reference is the PCM output stage's loudness with the manual trim applied, so the correction
///   never undoes the trim.
/// - Every encode that met the ceiling is a verified candidate. When the attempts run out, or no further
///   correction can help, the verified candidate closest to the loudness reference is used. Only when no
///   attempt met the ceiling does calibration fail.
/// The written file is decoded and checked again.
enum AudioCodecCeiling {
    static let margin = 0.05
    /// Apple's HE-AAC encoder was measured adding 9.8 dB after a 12 kHz burst in its SBR band.
    static let maximumCorrectionDB = 12.0
    static let maximumTrimDB = 6.0
    static let attempts = 8
    /// The decoded peak of 48 kbps mono AAC moved between −0.2 and +0.2 dB per decibel of limiter
    /// on small steps, then followed larger ones.
    static let minimumSlope = 0.2
    static let loudnessTolerance = 0.2
    static let maximumLoudnessCorrectionDB = 1.0

    /// Returns `plan` with its limiter ceiling lowered, and `gain` trimmed if needed, so the encoded
    /// audio meets the delivery's ceiling.
    static func calibrate(_ plan: AudioTrackPlan, track: AVAssetTrack, asset: AVAsset, edits: AudioEdits,
                          gain: Double, timeRange: CMTimeRange?) async throws -> (plan: AudioTrackPlan, gain: Double) {
        guard plan.delivery.aac != nil, plan.processedDelivery != nil else { return (plan, gain) }
        let reference = try await loudnessReference(plan, track: track, asset: asset, edits: edits, gain: gain,
                                                    timeRange: timeRange)
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "lutty-audio-ceiling-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let chosen = try await selectCandidate(delivery: plan.delivery, gain: gain,
                                               referenceLUFS: reference) { candidate, attempt in
            let url = directory.appending(path: "\(attempt).m4a")
            try await encode(candidate.applied(to: plan).plan, track: track, asset: asset, edits: edits,
                             gain: candidate.gain, timeRange: timeRange, to: url)
            let encoded = AVURLAsset(url: url)
            return try await decodedLevels(of: encoded, track: await requireTrack(encoded))
        }
        guard let chosen else {
            throw LuttyError.message("The AAC encoder kept this audio above its \(plan.delivery.ceilingDB.formatted()) dBTP ceiling.")
        }
        return chosen.applied(to: plan)
    }

    /// Measures up to `attempts` candidates with `measure` and returns the chosen verified one, or nil
    /// when none met the ceiling.
    static func selectCandidate(
        delivery: AudioDeliveryFormat, gain: Double, referenceLUFS: Double?,
        measure: (Candidate, Int) async throws -> (truePeakDB: Double, integratedLUFS: Double?)
    ) async throws -> Candidate? {
        var search = Search(delivery: delivery, gain: gain, referenceLUFS: referenceLUFS)
        for attempt in 0..<attempts {
            try Task.checkCancellation()
            let levels = try await measure(search.current, attempt)
            switch search.record(truePeakDB: levels.truePeakDB, integratedLUFS: levels.integratedLUFS) {
            case .accept(let chosen): return chosen
            case .retry: continue
            case .exhausted: return search.best
            }
        }
        return search.best
    }

    /// The loudness the decoded AAC should match: the PCM output stage's, manual trim included. Nil when
    /// the track is not normalized. Normalization measured the untrimmed chain at this delivery, so
    /// without a trim the target is the reference. A trim can move the programme into or out of the
    /// limiter, so the trimmed PCM is metered over the same full-length analysis; a truncated export,
    /// whose normalization also used the full length, compares against the target plus the trim.
    static func loudnessReference(_ plan: AudioTrackPlan, track: AVAssetTrack, asset: AVAsset, edits: AudioEdits,
                                  gain: Double, timeRange: CMTimeRange?) async throws -> Double? {
        guard edits.normalizeLoudness, !edits.silencesTrack else { return nil }
        let target = edits.resolvedLoudnessTarget.lufs
        guard edits.gainDB != 0 else { return target }
        guard timeRange == nil else { return target + edits.gainDB }
        var pcm = plan.delivery
        pcm.limiterCeilingDB = pcm.ceilingDB
        return try await AudioEditing.deliveredLoudnessLUFS(of: track, asset: asset, edits: edits, gain: gain,
                                                            delivery: pcm)
    }

    /// Settings for one calibration encode.
    struct Candidate: Equatable {
        var limiterCeilingDB: Double
        var gain: Double

        func applied(to plan: AudioTrackPlan) -> (plan: AudioTrackPlan, gain: Double) {
            var plan = plan
            plan.delivery.limiterCeilingDB = limiterCeilingDB
            return (plan, gain)
        }
    }

    /// Chooses each next candidate from the previous one's decoded levels and keeps the verified
    /// candidates: those whose decoded true peak met the ceiling.
    struct Search {
        enum Decision: Equatable {
            /// Use these verified settings.
            case accept(Candidate)
            /// Encode `current` next.
            case retry
            /// No further step is possible. Use `best` if there is one.
            case exhausted
        }

        let ceilingDB: Double
        let referenceLUFS: Double?
        private(set) var current: Candidate
        /// The verified candidate closest to the loudness reference; the earliest wins a tie.
        private(set) var best: Candidate?
        private var bestErrorDB = Double.infinity
        private var trimDB = 0.0
        private var loudnessCorrectionDB = 0.0
        /// The size of the last limiter step and the decoded peak before it.
        private var last: (stepDB: Double, peakDB: Double)?

        init(delivery: AudioDeliveryFormat, gain: Double, referenceLUFS: Double?) {
            ceilingDB = delivery.ceilingDB
            self.referenceLUFS = referenceLUFS
            current = Candidate(limiterCeilingDB: delivery.limiterCeilingDB, gain: gain)
        }

        /// Records the decoded levels of `current` and decides what happens next.
        mutating func record(truePeakDB peak: Double, integratedLUFS lufs: Double?) -> Decision {
            let excess = peak - ceilingDB
            if excess <= 0 {
                let error = referenceLUFS.flatMap { reference in lufs.map { reference - $0 } }
                if abs(error ?? 0) < bestErrorDB {
                    best = current
                    bestErrorDB = abs(error ?? 0)
                }
                let chosen = best ?? current
                // Correct the delivered loudness once the ceiling holds, unless the ceiling already cost loudness.
                guard trimDB == 0, let error, abs(error) > AudioCodecCeiling.loudnessTolerance else {
                    return .accept(chosen)
                }
                let limit = AudioCodecCeiling.maximumLoudnessCorrectionDB
                let wanted = max(-limit, min(limit, error))
                let change = max(-limit - loudnessCorrectionDB, min(limit - loudnessCorrectionDB, wanted))
                guard abs(change) > 0.01 else { return .accept(chosen) }
                loudnessCorrectionDB += change
                current.gain *= pow(10, change / 20)
                last = nil
                return .retry
            }
            let slope = last.map { ($0.peakDB - peak) / $0.stepDB } ?? 1
            let step = (excess + AudioCodecCeiling.margin) / min(1, max(AudioCodecCeiling.minimumSlope, slope))
            let room = AudioCodecCeiling.maximumCorrectionDB - (ceilingDB - current.limiterCeilingDB)
            if room > 0 {
                let applied = min(step, room)
                current.limiterCeilingDB -= applied
                last = (applied, peak)
            } else {
                let trim = min(excess + AudioCodecCeiling.margin, AudioCodecCeiling.maximumTrimDB - trimDB)
                guard trim > 0 else { return .exhausted }
                trimDB += trim
                current.gain *= pow(10, -trim / 20)
                last = nil
            }
            return .retry
        }
    }

    /// Encodes the track's processed audio alone, as the export would.
    static func encode(_ plan: AudioTrackPlan, track: AVAssetTrack, asset: AVAsset, edits: AudioEdits,
                       gain: Double, timeRange: CMTimeRange?, to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
        let reader = try AVAssetReader(asset: asset)
        if let timeRange { reader.timeRange = timeRange }
        let pipe = try await AudioPipe(track: track, plan: plan, edits: edits, gain: gain, reader: reader, writer: writer)
        guard writer.startWriting() else { throw writer.error ?? LuttyError.message("Could not start audio encoding.") }
        writer.startSession(atSourceTime: .zero)
        let job = EncodeJob(pipe: pipe, writer: writer)
        try await withTaskCancellationHandler {
            try await job.run()
        } onCancel: {
            job.pipe.cancel()
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? LuttyError.message("Audio encoding did not finish.")
        }
    }

    /// Feeds one pipe to its writer input on a private queue until the pipe ends.
    private final class EncodeJob: @unchecked Sendable {
        let pipe: AudioPipe
        private let writer: AVAssetWriter
        private let queue = DispatchQueue(label: "lutty.export.audio.ceiling", qos: .userInitiated)
        // Accessed only on `queue`.
        private var continuation: CheckedContinuation<Void, Error>?

        init(pipe: AudioPipe, writer: AVAssetWriter) {
            self.pipe = pipe
            self.writer = writer
        }

        func run() async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                queue.async {
                    self.continuation = continuation
                    self.pipe.input.requestMediaDataWhenReady(on: self.queue) { self.drain() }
                }
            }
        }

        private func drain() {
            guard let continuation else { return }
            do {
                while pipe.input.isReadyForMoreMediaData {
                    guard let sample = try pipe.readNextSample() else {
                        pipe.input.markAsFinished()
                        self.continuation = nil
                        continuation.resume()
                        return
                    }
                    guard pipe.input.append(sample) else {
                        throw writer.error ?? LuttyError.message("Could not encode the audio track.")
                    }
                }
            } catch {
                pipe.cancel()
                self.continuation = nil
                continuation.resume(throwing: error)
            }
        }
    }

    /// Decodes every audio track of `asset` and returns the largest true peak, in dBTP.
    static func decodedTruePeakDB(of asset: AVAsset) async throws -> Double {
        var peak = -Double.infinity
        for track in try await asset.loadTracks(withMediaType: .audio) {
            peak = max(peak, try await decodedTruePeakDB(of: asset, track: track))
        }
        return peak
    }

    /// Decodes one track, including its final samples, and returns its true peak in dBTP.
    static func decodedTruePeakDB(of asset: AVAsset, track: AVAssetTrack) async throws -> Double {
        try await decodedLevels(of: asset, track: track).truePeakDB
    }

    /// The true peak and BS.1770 integrated loudness of one decoded track.
    static func decodedLevels(of asset: AVAsset, track: AVAssetTrack) async throws -> (truePeakDB: Double, integratedLUFS: Double?) {
        try await decodedLevels(of: asset, track: track, on: MediaReaderQueue("audio.ceiling.decode"))
    }

    private static func requireTrack(_ asset: AVAsset) async throws -> AVAssetTrack {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw LuttyError.message("The encoded audio has no track.")
        }
        return track
    }

    private static func decodedLevels(of asset: AVAsset, track: AVAssetTrack,
                                      on queue: isolated MediaReaderQueue) throws -> (truePeakDB: Double, integratedLUFS: Double?) {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: AudioEditing.floatPCM)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LuttyError.message("Could not decode the encoded audio.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? LuttyError.message("Could not decode the encoded audio.") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var peakMeter: TruePeakMeter?
        var loudness: AudioLoudnessMeter?
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let rate = sample.formatDescription.flatMap {
                CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mSampleRate
            } ?? 48_000
            try sample.withAudioBufferList { buffers, _ in
                guard let first = buffers.first, let data = first.mData?.assumingMemoryBound(to: Float.self) else { return }
                let channels = max(1, Int(first.mNumberChannels))
                let frames = min(sample.numSamples, Int(first.mDataByteSize) / (channels * MemoryLayout<Float>.size))
                if peakMeter == nil {
                    peakMeter = TruePeakMeter(channels: channels)
                    loudness = AudioLoudnessMeter(rate: rate, channels: channels)
                }
                peakMeter?.append(UnsafeBufferPointer(start: data, count: frames * channels))
                loudness?.append(data, frames: frames, channels: channels)
            }
        }
        if let error = reader.error { throw error }
        return (peakMeter?.finish() ?? -.infinity, loudness?.integratedLUFS)
    }
}

/// Streams interleaved PCM through the BS.1770-4 Annex 2 true-peak estimator.
struct TruePeakMeter {
    private let channels: Int
    private var detector: TruePeakDetector
    private var frame: [Double]
    private(set) var peak = 0.0

    init(channels: Int) {
        self.channels = max(1, channels)
        detector = TruePeakDetector(channels: self.channels)
        frame = [Double](repeating: 0, count: self.channels)
    }

    mutating func append(_ samples: UnsafeBufferPointer<Float>) {
        let frames = samples.count / channels
        for index in 0..<frames {
            for channel in 0..<channels {
                let value = Double(samples[index * channels + channel])
                frame[channel] = value.isFinite ? value : 0
            }
            peak = max(peak, detector.push(frame, count: channels, measure: true))
        }
    }

    /// Flushes the interpolator so a peak in the final samples is evaluated, and returns dBTP.
    mutating func finish() -> Double {
        for channel in 0..<channels { frame[channel] = 0 }
        for _ in 0..<TruePeakDetector.taps { peak = max(peak, detector.push(frame, count: channels, measure: true)) }
        return peak > 0 ? 20 * log10(peak) : -.infinity
    }
}

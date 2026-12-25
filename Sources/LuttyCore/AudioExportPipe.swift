@preconcurrency import AVFoundation
import Darwin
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
    /// Whether the chain limits peaks. A replaced voice limits itself, so on its own it leaves the clip's sound alone.
    let limits: Bool

    var verifiesAAC: Bool { processedDelivery?.aac != nil }

    /// The format expected in the written track, including a copied track in a mixed-route export.
    var writtenFormat: AudioWrittenTrack.Format {
        if passthrough, let source = AudioExportConfig.decodedFormat(of: format) {
            return .init(codec: source.mFormatID, rate: source.mSampleRate, channels: Int(source.mChannelsPerFrame))
        }
        return .init(codec: delivery.aac?.formatID ?? kAudioFormatLinearPCM,
                     rate: delivery.sampleRate, channels: delivery.outputChannels)
    }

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
        let limits = bitrate != nil || edits.hasProcessorEdits || timelineChangesPlayback || hasBoundaryFades
            || truncated || delivery.outputChannels != sourceChannels
        return Self(format: format, isEnabled: isEnabled, languageCode: languageCode,
                    extendedLanguageTag: extendedLanguageTag, passthrough: passthrough,
                    processes: limits || !edits.isNeutral, delivery: delivery, writerSettings: settings, limits: limits)
    }
}

/// Decoded sample buffers for one audio track.
package protocol AudioSampleSource: AnyObject {
    func start() throws
    /// The next buffer, or nil at the end, on failure or after cancellation.
    func next() -> CMSampleBuffer?
    /// Whether the source reached its end without an error or cancellation.
    var completed: Bool { get }
    var error: Error? { get }
    /// Stops reading. Called only from the reading thread, never while `next()` is running.
    func cancel()
}

package final class AssetReaderAudioSource: AudioSampleSource {
    private let reader: AVAssetReader
    private let output: AVAssetReaderOutput

    package init(reader: AVAssetReader, output: AVAssetReaderOutput) {
        self.reader = reader
        self.output = output
    }

    package func start() throws {
        guard reader.startReading() else { throw reader.error ?? LuttyError.message("Could not start audio decoding.") }
    }

    package func next() -> CMSampleBuffer? { output.copyNextSampleBuffer() }
    package var completed: Bool { reader.status == .completed }
    package var error: Error? { reader.error }
    package func cancel() { if reader.status == .reading { reader.cancelReading() } }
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

    func next(isCancelled: () -> Bool = { false }) throws -> CMSampleBuffer? {
        guard !isAborted, !isCancelled() else {
            release()
            pending.removeAll()
            return nil
        }
        if !pending.isEmpty { return pending.removeFirst() }
        guard !finished, let source else { return nil }
        do {
            if let renderer, renderer.isReplaying { return try replay(renderer, isCancelled: isCancelled) }
            return try read(from: source, isCancelled: isCancelled)
        } catch {
            release()
            throw error
        }
    }

    private func read(from source: AudioSampleSource, isCancelled: () -> Bool) throws -> CMSampleBuffer? {
        if !started {
            try source.start()
            started = true
        }
        while !isAborted, !isCancelled(), let sample = source.next() {
            guard !isAborted, !isCancelled() else { break }
            guard sample.numSamples > 0 else { continue }
            guard let renderer else { return sample }
            // The chain's latency withholds the first buffers; keep reading until audio emerges.
            pending = try renderer.render(sample)
            if !pending.isEmpty { return pending.removeFirst() }
        }
        if isAborted || isCancelled() {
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
        renderer?.commitRecording()
        release()
        pending = tail
        return pending.isEmpty ? nil : pending.removeFirst()
    }

    /// The source stays unread: the renderer holds what it would deliver.
    private func replay(_ renderer: AudioExportRenderer, isCancelled: () -> Bool) throws -> CMSampleBuffer? {
        while !isAborted, !isCancelled(), let samples = try renderer.replayNext() {
            pending = samples
            if !pending.isEmpty { return pending.removeFirst() }
        }
        release()
        return nil
    }

    func stopReading() {
        release()
        pending.removeAll()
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

    /// A sample source and writer input prepared before calibration.
    struct Setup {
        let input: AVAssetWriterInput
        let plan: AudioTrackPlan
        let source: AudioSampleSource
        let monitor: AudioEditing.BoundaryTapMonitor?
        /// What `source` reads, for a processed track.
        let content: (track: AVAssetTrack, edit: AudioStageTape.Key.Edit)?
    }

    static func setup(track: AVAssetTrack, plan: AudioTrackPlan, boundaries: AudioEditing.BoundaryPlan,
                      reader: AVAssetReader, writer: AVAssetWriter,
                      voiceReplacements: [VoiceReplacementMixer.LoadedSource] = [],
                      clipDuration: CMTime? = nil) throws -> Setup {
        if plan.passthrough {
            let passOutput = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            passOutput.alwaysCopiesSampleData = false
            let passInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: plan.format)
            Self.label(passInput, plan)
            try Self.requirePassthrough(readerAccepts: reader.canAdd(passOutput), writerAccepts: writer.canAdd(passInput))
            reader.add(passOutput)
            writer.add(passInput)
            return Setup(input: passInput, plan: plan, source: AssetReaderAudioSource(reader: reader, output: passOutput),
                         monitor: nil, content: nil)
        }

        let delivery = plan.delivery
        let output: AVAssetReaderOutput
        var monitor: AudioEditing.BoundaryTapMonitor?
        if plan.processes {
            // The reader converts the rate and applies the timeline's fades and crossfades.
            let edited = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: delivery.decodeSettings)
            if let mix = try AudioEditing.boundaryMix(for: track, plan: boundaries) {
                edited.audioMix = mix.mix
                monitor = mix.monitor
            }
            output = edited
        } else {
            var decode = plan.writerSettings
            decode[AVSampleRateKey] = nil
            decode[AVNumberOfChannelsKey] = nil
            decode[AVChannelLayoutKey] = nil
            output = AVAssetReaderTrackOutput(track: track, outputSettings: decode)
        }
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LuttyError.message("Could not set up audio export.") }
        let input = try encodingInput(for: plan, writer: writer)
        reader.add(output)
        writer.add(input)
        let range = reader.timeRange
        let readsAll = range.start == .zero && range.duration == .positiveInfinity
        var source: AudioSampleSource = AssetReaderAudioSource(reader: reader, output: output)
        if plan.processes, !voiceReplacements.isEmpty {
            let endTime = clipDuration ?? (range.duration.isNumeric && range.duration != .positiveInfinity ? range.end : nil)
            let endFrame = endTime.flatMap { AudioExportRenderer.frameIndex(of: $0, rate: delivery.sampleRate) }
            let mixer = try VoiceReplacementMixer.prepare(voiceReplacements, rate: delivery.sampleRate,
                                                          channels: delivery.sourceChannels,
                                                          clipEndFrame: endFrame)
            source = try VoiceReplacementSampleSource(inner: source, mixer: mixer, levels: boundaries.levels,
                                                      delivery: delivery)
        }
        return Setup(input: input, plan: plan, source: source,
                     monitor: monitor,
                     content: (track: track, edit: AudioStageTape.Key.Edit.track(range: readsAll ? nil : range,
                                                                                 boundaries: boundaries)))
    }

    static func setup(retimed: RetimedAudioExportInput, plan: AudioTrackPlan, writer: AVAssetWriter,
                      timeRange: CMTimeRange? = nil,
                      voiceReplacements: [VoiceReplacementMixer.LoadedSource] = []) throws -> Setup {
        try retimed.requireFullRange(timeRange)
        guard let delivery = plan.processedDelivery else {
            throw LuttyError.message("Retimed audio export requires a processed delivery.")
        }
        var source: AudioSampleSource = try retimed.makeSource(delivery: delivery)
        if !voiceReplacements.isEmpty {
            let mixer = try VoiceReplacementMixer.prepare(voiceReplacements, rate: delivery.sampleRate,
                                                          channels: delivery.sourceChannels,
                                                          clipEndFrame: retimed.plan.totalFrames)
            source = try VoiceReplacementSampleSource(inner: source, mixer: mixer, levels: retimed.plan.levels,
                                                      delivery: delivery)
        }
        let input = try encodingInput(for: plan, writer: writer)
        writer.add(input)
        return Setup(input: input, plan: plan, source: source, monitor: nil,
                     content: (track: retimed.track, edit: AudioStageTape.Key.Edit(retimed)))
    }

    private static func encodingInput(for plan: AudioTrackPlan, writer: AVAssetWriter) throws -> AVAssetWriterInput {
        guard writer.canApply(outputSettings: plan.writerSettings, forMediaType: .audio) else {
            throw LuttyError.message("Could not set up audio export.")
        }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: plan.writerSettings)
        Self.label(input, plan)
        guard writer.canAdd(input) else { throw LuttyError.message("Could not add audio to the export.") }
        return input
    }

    /// With `tapes`, a track one of them holds is not decoded again. `recordsTape` adds this track's to them.
    init(_ setup: Setup, edits: AudioEdits, gain: Double, limiterCeilingDB: Double, tapes: AudioStageTapes? = nil,
         recordsTape: Bool = false) throws {
        input = setup.input
        var plan = setup.plan
        plan.delivery.limiterCeilingDB = limiterCeilingDB
        self.plan = plan
        let renderer: AudioExportRenderer? = if let delivery = plan.processedDelivery {
            try AudioEditing.passRenderer(
                edits: edits, gain: gain, delivery: delivery, channelLabels: AudioEditing.channelLabels(for: plan.format),
                limits: plan.limits || gain != 1,
                key: setup.content.map { AudioStageTape.Key(track: $0.track, edit: $0.edit, edits: edits, delivery: delivery) },
                tapes: tapes, records: recordsTape)
        } else { nil }
        stream = ProcessedAudioStream(source: setup.source, renderer: renderer, monitor: setup.monitor)
    }

    static func requirePassthrough(readerAccepts: Bool, writerAccepts: @autoclosure () -> Bool) throws {
        guard readerAccepts else {
            throw LuttyError.message("The export reader refused audio passthrough.")
        }
        guard writerAccepts() else {
            throw LuttyError.message("The export writer refused audio passthrough.")
        }
    }

    private static func label(_ input: AVAssetWriterInput, _ plan: AudioTrackPlan) {
        input.marksOutputTrackAsEnabled = plan.isEnabled
        input.languageCode = plan.languageCode
        input.extendedLanguageTag = plan.extendedLanguageTag
    }

    func readNextSample(isCancelled: () -> Bool = { false }) throws -> CMSampleBuffer? {
        try stream.next(isCancelled: isCancelled)
    }

    /// Releases reader resources on their owning worker after any in-flight read has returned.
    func stopReading() { stream.stopReading() }

    /// Stops the pipe at its next read. Safe from any thread.
    func cancel() { stream.cancel() }
}

/// A single export job reuses immutable handles and measured settings across video budget retries.
struct AudioCalibrationCache {
    struct Key: Equatable {
        let delivery: AudioDeliveryFormat
        let edits: AudioEdits
        let gain: Double
        let range: CMTimeRange?
    }

    struct Result {
        let plan: AudioTrackPlan
        let gain: Double
        let loudnessShortfallLU: Double?
    }

    private(set) var boundaryPlans: [CMPersistentTrackID: AudioEditing.BoundaryPlan] = [:]
    private var boundaryTransitions: [CMPersistentTrackID: [ResolvedTransitionSpan]] = [:]
    private var calibrated: [CMPersistentTrackID: (key: Key, result: Result)] = [:]
    /// The decoded and denoised audio its loudness passes, calibration encodes and final write share.
    let tapes = AudioStageTapes()

    mutating func boundaries(
        for track: AVAssetTrack,
        transitions: [ResolvedTransitionSpan],
        levels: ShotLevels,
        stallTimeout: Duration = .seconds(45),
        recordProgress: @escaping @Sendable () -> Void = {}
    ) async throws -> AudioEditing.BoundaryPlan {
        // Transitions shape the fades and levels scale them, so a plan made without either can't stand in for one
        // made with it.
        if let existing = boundaryPlans[track.trackID], existing.levels == levels,
           boundaryTransitions[track.trackID] == transitions {
            return existing
        }
        let source = UncheckedBox(track)
        let plan = try await AudioReadback.run(timeout: stallTimeout, phase: "preparing audio",
                                               onProgress: recordProgress) { state in
            try await AudioEditing.boundaryPlan(for: source.value, transitions: transitions, levels: levels,
                                                recordProgress: { state.recordProgress() })
        }
        boundaryPlans[track.trackID] = plan
        boundaryTransitions[track.trackID] = transitions
        return plan
    }

    mutating func resolve(trackID: CMPersistentTrackID, key: Key,
                          measure: () async throws -> Result) async throws -> Result {
        try Task.checkCancellation()
        if let cached = calibrated[trackID], cached.key == key { return cached.result }
        let result = try await measure()
        try Task.checkCancellation()
        calibrated[trackID] = (key, result)
        return result
    }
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
///   its gain corrected by up to `maximumLoudnessCorrectionDB` in total and is checked against the ceiling
///   again. After the first correction each step divides the remaining error by the decoded loudness
///   change per decibel measured between the last two verified encodes. Measured shortfalls reached
///   2 LU for broadband noise in 96 kbps AAC and 1.4 LU for speech in 32 kbps mono HE-AAC.
///   The reference is the PCM output stage's loudness with the manual trim applied, so the correction
///   never undoes the trim.
/// - Every encode that met the ceiling is a verified candidate. When the attempts run out, or no further
///   correction can help, the verified candidate closest to the loudness reference is used. Only when no
///   attempt met the ceiling does calibration fail. A chosen candidate more than `loudnessReachedLU` from
///   its reference is returned with that shortfall, so the export can say the target was not reached:
///   SBR overshoot after a strong high-frequency burst can hold the limiter about 11 dB down, and the
///   ceiling then wins by several LU.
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
    static let maximumLoudnessCorrectionDB = 6.0
    /// The largest difference from the loudness reference that still counts as reaching the target.
    static let loudnessReachedLU = 0.5
    /// Bounds on the measured decoded-loudness response per decibel of gain.
    static let loudnessSlopeRange = 0.5...1.5

    private enum Source: @unchecked Sendable {
        case track(asset: AVAsset, track: AVAssetTrack, timeRange: CMTimeRange?, boundaries: AudioEditing.BoundaryPlan,
                   voiceReplacements: [VoiceReplacementMixer.LoadedSource])
        case retimed(RetimedAudioExportInput, voiceReplacements: [VoiceReplacementMixer.LoadedSource])
    }

    /// Returns `plan` with its limiter ceiling lowered, and `gain` trimmed if needed, so the encoded
    /// audio meets the delivery's ceiling.
    /// `loudnessShortfallLU` is how far the decoded loudness stays from its reference when that is more
    /// than `loudnessReachedLU`, positive when quieter.
    static func calibrate(_ plan: AudioTrackPlan, track: AVAssetTrack, asset: AVAsset, edits: AudioEdits,
                          gain: Double, timeRange: CMTimeRange?, boundaries: AudioEditing.BoundaryPlan,
                          in staging: ExportStaging, stallTimeout: Duration,
                          tapes: AudioStageTapes? = nil,
                          preserveLoudnessGain: Bool = false,
                          voiceReplacements: [VoiceReplacementMixer.LoadedSource]? = nil,
                          onProgress: (@Sendable () -> Void)? = nil) async throws
        -> (plan: AudioTrackPlan, gain: Double, loudnessShortfallLU: Double?) {
        let replacements = if let voiceReplacements { voiceReplacements }
            else if !edits.voiceReplacements.isEmpty && !edits.silencesTrack { try await VoiceReplacementMixer.load(edits.voiceReplacements) }
            else { [VoiceReplacementMixer.LoadedSource]() }
        return try await calibrate(
            plan,
            source: .track(asset: asset, track: track, timeRange: timeRange, boundaries: boundaries,
                           voiceReplacements: replacements),
            edits: edits, gain: gain, in: staging, stallTimeout: stallTimeout,
            tapes: tapes ?? AudioStageTapes(),
            preserveLoudnessGain: preserveLoudnessGain, onProgress: onProgress)
    }

    static func calibrate(_ plan: AudioTrackPlan, retimed: RetimedAudioExportInput, edits: AudioEdits,
                          gain: Double, timeRange: CMTimeRange? = nil, in staging: ExportStaging,
                          stallTimeout: Duration, tapes: AudioStageTapes? = nil,
                          preserveLoudnessGain: Bool = false,
                          voiceReplacements: [VoiceReplacementMixer.LoadedSource]? = nil,
                          onProgress: (@Sendable () -> Void)? = nil) async throws
        -> (plan: AudioTrackPlan, gain: Double, loudnessShortfallLU: Double?) {
        try retimed.requireFullRange(timeRange)
        guard plan.processedDelivery != nil else {
            throw LuttyError.message("Retimed audio export requires a processed delivery.")
        }
        let replacements = if let voiceReplacements { voiceReplacements }
            else if !edits.voiceReplacements.isEmpty && !edits.silencesTrack { try await VoiceReplacementMixer.load(edits.voiceReplacements) }
            else { [VoiceReplacementMixer.LoadedSource]() }
        return try await calibrate(plan, source: .retimed(retimed, voiceReplacements: replacements),
                                   edits: edits, gain: gain, in: staging,
                                   stallTimeout: stallTimeout, tapes: tapes ?? AudioStageTapes(),
                                   preserveLoudnessGain: preserveLoudnessGain, onProgress: onProgress)
    }

    private static func calibrate(_ plan: AudioTrackPlan, source: Source, edits: AudioEdits, gain: Double,
                                  in staging: ExportStaging, stallTimeout: Duration, tapes: AudioStageTapes,
                                  preserveLoudnessGain: Bool,
                                  onProgress: (@Sendable () -> Void)? = nil) async throws
        -> (plan: AudioTrackPlan, gain: Double, loudnessShortfallLU: Double?) {
        guard plan.verifiesAAC else { return (plan, gain, nil) }
        let reference: Double? = if preserveLoudnessGain {
            nil
        } else {
            try await loudnessReference(plan, source: source, edits: edits, gain: gain,
                                        stallTimeout: stallTimeout, tapes: tapes, onProgress: onProgress)
        }
        var shortfall: Double?
        let chosen = try await selectCandidate(delivery: plan.delivery, gain: gain, referenceLUFS: reference,
                                               loudnessShortfall: { shortfall = $0 }) { candidate, _ in
            try await measureCandidate(candidate.applied(to: plan).plan, source: source,
                                       edits: edits, gain: candidate.gain, in: staging, stallTimeout: stallTimeout,
                                       tapes: tapes, onProgress: onProgress)
        }
        guard let chosen else {
            throw LuttyError.message("The AAC encoder kept this audio above its \(plan.delivery.ceilingDB.formatted()) dBTP ceiling.")
        }
        let applied = chosen.applied(to: plan)
        return (applied.plan, applied.gain, shortfall)
    }

    /// Measures up to `attempts` candidates with `measure` and returns the chosen verified one, or nil
    /// when none met the ceiling.
    /// `loudnessShortfall` receives the chosen candidate's distance from the reference when it is more
    /// than `loudnessReachedLU`.
    static func selectCandidate(
        delivery: AudioDeliveryFormat, gain: Double, referenceLUFS: Double?,
        loudnessShortfall: (Double) -> Void = { _ in },
        measure: (Candidate, Int) async throws -> (truePeakDB: Double, integratedLUFS: Double?)
    ) async throws -> Candidate? {
        var search = Search(delivery: delivery, gain: gain, referenceLUFS: referenceLUFS)
        var chosen: Candidate?
        selection: for attempt in 0..<attempts {
            try Task.checkCancellation()
            let levels = try await measure(search.current, attempt)
            switch search.record(truePeakDB: levels.truePeakDB, integratedLUFS: levels.integratedLUFS) {
            case .accept(let accepted):
                chosen = accepted
                break selection
            case .retry: continue
            case .exhausted: break selection
            }
        }
        chosen = chosen ?? search.best
        if chosen != nil, let miss = search.bestShortfallLU, abs(miss) > loudnessReachedLU { loudnessShortfall(miss) }
        return chosen
    }

    /// The loudness the decoded AAC should match: the PCM output stage's, manual trim included. Nil when
    /// the track is not normalized. Normalization measured the untrimmed chain at this delivery, so
    /// without a trim the target is the reference. A trim can move the programme into or out of the
    /// limiter, so the trimmed PCM is metered over the same full-length analysis; a truncated export,
    /// whose normalization also used the full length, compares against the target plus the trim.
    private static func loudnessReference(_ plan: AudioTrackPlan, source: Source, edits: AudioEdits,
                                          gain: Double, stallTimeout: Duration,
                                          tapes: AudioStageTapes,
                                          onProgress: (@Sendable () -> Void)? = nil) async throws -> Double? {
        guard edits.normalizeLoudness, !edits.silencesTrack else { return nil }
        let target = edits.resolvedLoudnessTarget.lufs
        guard edits.gainDB != 0 else { return target }
        if case let .track(_, _, timeRange, _, _) = source, timeRange != nil { return target + edits.gainDB }
        var delivery = plan.delivery
        delivery.limiterCeilingDB = delivery.ceilingDB
        let pcm = delivery
        return try await AudioReadback.run(timeout: stallTimeout, phase: "measuring the AAC loudness reference",
                                           onProgress: onProgress) { state in
            switch source {
            case let .track(asset, track, _, boundaries, voiceReplacements):
                return try await AudioEditing.deliveredLoudnessLUFS(
                    of: track, asset: asset, edits: edits, gain: gain, delivery: pcm, boundaries: boundaries,
                    tapes: tapes, voiceReplacements: voiceReplacements, recordProgress: { state.recordProgress() })
            case let .retimed(input, voiceReplacements):
                return try await AudioEditing.deliveredLoudnessLUFS(
                    of: input, edits: edits, gain: gain, delivery: pcm, tapes: tapes,
                    voiceReplacements: voiceReplacements, recordProgress: { state.recordProgress() })
            }
        }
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
        /// The signed reference minus decoded loudness of `best`, positive when quieter.
        private(set) var bestShortfallLU: Double?
        private var trimDB = 0.0
        private var loudnessCorrectionDB = 0.0
        /// The gain and decoded loudness of the last verified encode, for the loudness response.
        private var lastLoudness: (gainDB: Double, lufs: Double)?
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
                    bestShortfallLU = error
                }
                let chosen = best ?? current
                // Correct the delivered loudness once the ceiling holds, unless the ceiling already cost loudness.
                guard trimDB == 0, let error, let lufs, abs(error) > AudioCodecCeiling.loudnessTolerance else {
                    return .accept(chosen)
                }
                let limit = AudioCodecCeiling.maximumLoudnessCorrectionDB
                let gainDB = 20 * log10(current.gain)
                var response = 1.0
                if let previous = lastLoudness, abs(gainDB - previous.gainDB) > 0.05 {
                    let range = AudioCodecCeiling.loudnessSlopeRange
                    response = min(range.upperBound, max(range.lowerBound, (lufs - previous.lufs) / (gainDB - previous.gainDB)))
                }
                lastLoudness = (gainDB, lufs)
                let wanted = max(-limit, min(limit, error / response))
                let change = max(-limit - loudnessCorrectionDB, min(limit - loudnessCorrectionDB, wanted))
                guard abs(change) > 0.01 else { return .accept(chosen) }
                loudnessCorrectionDB += change
                current.gain *= pow(10, change / 20)
                last = nil
                return .retry
            }
            // Peak shaping or a trim changes the loudness response; measure it afresh.
            lastLoudness = nil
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

    /// Encodes one candidate, measures it, and discards it before another candidate can start.
    private static func measureCandidate(_ plan: AudioTrackPlan, source: Source, edits: AudioEdits, gain: Double,
                                         in staging: ExportStaging, stallTimeout: Duration,
                                         tapes: AudioStageTapes,
                                         onProgress: (@Sendable () -> Void)? = nil) async throws -> (truePeakDB: Double, integratedLUFS: Double?) {
        let scratch = try AudioCalibrationScratch(in: staging)
        let trackClipDuration: CMTime?
        if case let .track(asset, _, timeRange, _, _) = source {
            trackClipDuration = if let timeRange, timeRange.duration.isNumeric && timeRange.duration != .positiveInfinity {
                timeRange.end
            } else {
                try? await asset.load(.duration)
            }
        } else {
            trackClipDuration = nil
        }
        // AVFoundation objects and the immutable plan cross to this worker as a unit.
        let setup = UncheckedBox {
            let writer = try AVAssetWriter(outputURL: scratch.file, fileType: .m4a)
            writer.directoryForTemporaryFiles = scratch.directory
            let route: AudioPipe.Setup
            let editedEnd: CMTime?
            switch source {
            case let .track(asset, track, timeRange, boundaries, voiceReplacements):
                let reader = try AVAssetReader(asset: asset)
                if let timeRange { reader.timeRange = timeRange }
                route = try AudioPipe.setup(track: track, plan: plan, boundaries: boundaries, reader: reader,
                                            writer: writer, voiceReplacements: voiceReplacements,
                                            clipDuration: trackClipDuration)
                editedEnd = nil
            case let .retimed(input, voiceReplacements):
                route = try AudioPipe.setup(retimed: input, plan: plan, writer: writer,
                                            voiceReplacements: voiceReplacements)
                editedEnd = input.duration
            }
            let pipe = try AudioPipe(route, edits: edits, gain: gain, limiterCeilingDB: plan.delivery.limiterCeilingDB,
                                     tapes: tapes, recordsTape: true)
            guard writer.startWriting() else {
                throw writer.error ?? LuttyError.message("Could not start audio encoding.")
            }
            writer.startSession(atSourceTime: .zero)
            return OfflineAudioEncode.IO(
                request: { queue, drain in pipe.input.requestMediaDataWhenReady(on: queue, using: drain) },
                isReady: { pipe.input.isReadyForMoreMediaData },
                read: { state in try pipe.readNextSample(isCancelled: { state.isAborted }) },
                append: { sample in
                    guard pipe.input.append(sample) else {
                        throw writer.error ?? LuttyError.message("Could not encode processed audio.")
                    }
                },
                finish: { completion in
                    pipe.input.markAsFinished()
                    if let editedEnd { writer.endSession(atSourceTime: editedEnd) }
                    writer.finishWriting(completionHandler: completion)
                },
                checkFinished: {
                    guard writer.status == .completed else {
                        throw writer.error ?? LuttyError.message("Audio encoding did not finish.")
                    }
                },
                abort: {
                    // Both calls run behind any in-flight read, append or finalization call.
                    defer { withExtendedLifetime(scratch) {} }
                    pipe.stopReading()
                    if writer.status == .writing { writer.cancelWriting() }
                }
            )
        }
        try await OfflineAudioEncode.run(timeout: stallTimeout, onProgress: onProgress, setup: { try setup.value() })
        let expected = AudioWrittenTrack(id: 1, format: plan.writtenFormat, ceilingDB: plan.delivery.ceilingDB)
        let levels = try await readback(of: scratch.file, expected: [expected], meterLoudness: true,
                                        timeout: stallTimeout, keeping: scratch, onProgress: onProgress)
        guard let measured = levels.first?.levels else {
            throw LuttyError.message("The encoded AAC candidate could not be measured.")
        }
        try scratch.discard()
        return measured
    }

    static func verify(of file: URL, expected: [AudioWrittenTrack], timeout: Duration,
                       keeping lease: ExportStaging.ReadLease,
                       onProgress: (@Sendable () -> Void)? = nil) async throws {
        let measurements = try await readback(of: file, expected: expected, meterLoudness: false,
                                              timeout: timeout, keeping: lease, onProgress: onProgress)
        for measurement in measurements {
            let peak = measurement.levels.truePeakDB
            let ceiling = measurement.ceilingDB
            guard peak <= ceiling + margin else {
                throw LuttyError.message("Encoded audio peaks at \(peak.formatted(.number.precision(.fractionLength(2)))) dBTP, above its \(ceiling.formatted()) dBTP ceiling.")
            }
        }
    }

    private static func readback(of file: URL, expected: [AudioWrittenTrack], meterLoudness: Bool,
                                 timeout: Duration, keeping owner: any Sendable,
                                 onProgress: (@Sendable () -> Void)? = nil) async throws
        -> [(levels: (truePeakDB: Double, integratedLUFS: Double?), ceilingDB: Double)] {
        try await AudioReadback.run(timeout: timeout, onProgress: onProgress) { state in
            defer { withExtendedLifetime(owner) {} }
            let asset = AVURLAsset(url: file)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            state.recordProgress()
            var actual: [AudioWrittenTrack] = []
            for track in tracks {
                try Task.checkCancellation()
                let formats = try await track.load(.formatDescriptions)
                guard let format = formats.first.flatMap(AudioExportConfig.decodedFormat) else {
                    throw LuttyError.message("A written audio track has no format.")
                }
                actual.append(.init(id: track.trackID, format: .init(codec: format.mFormatID,
                                   rate: format.mSampleRate, channels: Int(format.mChannelsPerFrame)), ceilingDB: nil))
                state.recordProgress()
            }
            let mapping = try AudioWrittenTrack.match(expected: expected, actual: actual)
            var measured: [(levels: (truePeakDB: Double, integratedLUFS: Double?), ceilingDB: Double)] = []
            for (entry, index) in zip(expected, mapping) {
                guard let ceiling = entry.ceilingDB else { continue }
                let levels = try await decodedLevels(of: asset, track: tracks[index],
                                                     expectedChannels: entry.format.channels,
                                                     meterLoudness: meterLoudness, state: state,
                                                     on: MediaReaderQueue("audio.ceiling.decode"))
                measured.append((levels, ceiling))
            }
            return measured
        }
    }

    private static func decodedLevels(of asset: AVAsset, track: AVAssetTrack, expectedChannels: Int,
                                      meterLoudness: Bool, state: ExportPumpState,
                                      on queue: isolated MediaReaderQueue) throws
        -> (truePeakDB: Double, integratedLUFS: Double?) {
        try Task.checkCancellation()
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: AudioEditing.floatPCM)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LuttyError.message("Could not decode the encoded audio.") }
        reader.add(output)
        return try measureDecodedPCM(AssetReaderAudioSource(reader: reader, output: output),
                                     expectedChannels: expectedChannels, meterLoudness: meterLoudness, state: state)
    }

    /// Measures a decoded stream and requires both real PCM frames and a clean terminal status.
    static func measureDecodedPCM(_ source: AudioSampleSource, expectedChannels: Int,
                                  meterLoudness: Bool, state: ExportPumpState) throws
        -> (truePeakDB: Double, integratedLUFS: Double?) {
        try Task.checkCancellation()
        defer { source.cancel() }
        try source.start()
        var peakMeter: TruePeakMeter?
        var loudness: AudioLoudnessMeter?
        var decodedFormat: AudioWrittenTrack.Format?
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let sample = source.next() else { return false }
            try Task.checkCancellation()
            let frames = sample.numSamples
            guard frames > 0 else { return true }
            guard let description = sample.formatDescription,
                  let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
                  stream.mFormatID == kAudioFormatLinearPCM,
                  stream.mFormatFlags & kLinearPCMFormatFlagIsFloat != 0, stream.mBitsPerChannel == 32,
                  stream.mSampleRate.isFinite, stream.mSampleRate >= 1, stream.mSampleRate <= Double(Int32.max) else {
                throw LuttyError.message("Encoded audio did not decode to Float32 PCM.")
            }
            let channels = Int(stream.mChannelsPerFrame)
            let format = AudioWrittenTrack.Format(codec: stream.mFormatID, rate: stream.mSampleRate, channels: channels)
            guard channels > 0, expectedChannels == channels,
                  decodedFormat.map({ $0 == format }) ?? true else {
                throw LuttyError.message("Encoded audio decoded with an unexpected channel count or sample rate.")
            }
            try sample.withAudioBufferList { buffers, _ in
                let (sampleCount, countOverflow) = frames.multipliedReportingOverflow(by: channels)
                let (byteCount, byteOverflow) = sampleCount.multipliedReportingOverflow(by: MemoryLayout<Float>.size)
                guard !countOverflow, !byteOverflow, buffers.count == 1, let first = buffers.first,
                      first.mNumberChannels == channels, Int(first.mDataByteSize) >= byteCount,
                      let data = first.mData?.assumingMemoryBound(to: Float.self) else {
                    throw LuttyError.message("The encoded audio decoder returned an incomplete PCM buffer.")
                }
                if peakMeter == nil {
                    decodedFormat = format
                    peakMeter = TruePeakMeter(channels: channels)
                    if meterLoudness { loudness = AudioLoudnessMeter(rate: format.rate, channels: channels) }
                }
                for offset in stride(from: 0, to: frames, by: 2048) {
                    try Task.checkCancellation()
                    let count = min(2048, frames - offset)
                    let start = data.advanced(by: offset * channels)
                    let samples = UnsafeBufferPointer(start: start, count: count * channels)
                    guard samples.allSatisfy(\.isFinite) else {
                        throw LuttyError.message("The encoded audio decoder returned non-finite PCM samples.")
                    }
                    peakMeter?.append(samples)
                    loudness?.append(start, frames: count, channels: channels)
                    state.recordProgress()
                }
            }
            return true
        }) {}
        try Task.checkCancellation()
        guard source.completed else {
            throw source.error ?? LuttyError.message("Encoded audio decoding did not finish.")
        }
        guard var peakMeter else {
            throw LuttyError.message("The encoded audio track decoded no PCM frames.")
        }
        return (peakMeter.finish(), loudness?.integratedLUFS)
    }
}

/// The writer assigns sequential movie track IDs in input insertion order. Validate the complete
/// audio ID set and each stream format before using a measured track to discharge an input's ceiling.
struct AudioWrittenTrack: Sendable {
    struct Format: Equatable, Sendable {
        let codec: AudioFormatID
        let rate: Double
        let channels: Int
    }

    let id: CMPersistentTrackID
    let format: Format
    let ceilingDB: Double?

    static func match(expected: [Self], actual: [Self]) throws -> [Int] {
        guard actual.count == expected.count, Set(actual.map(\.id)).count == actual.count,
              Set(expected.map(\.id)).count == expected.count else {
            throw LuttyError.message("The written audio track count or IDs do not match the export.")
        }
        let indexByID = Dictionary(uniqueKeysWithValues: actual.enumerated().map { ($0.element.id, $0.offset) })
        return try expected.map { input in
            guard let index = indexByID[input.id], actual[index].format == input.format else {
                throw LuttyError.message("Written audio track \(input.id) does not match its export input.")
            }
            return index
        }
    }
}

private final class AudioCalibrationScratch: Sendable {
    let directory: URL
    private let stagingLease: ExportStaging.ReadLease
    private let discarded = OSAllocatedUnfairLock(initialState: false)
    var file: URL { directory.appending(path: "candidate.m4a") }

    init(in staging: ExportStaging) throws {
        // A stalled writer can outlive the export. Keep its parent until this scratch is removed.
        stagingLease = staging.holdForReadback()
        directory = staging.url.appending(path: "lutty-audio-ceiling-\(UUID().uuidString)", directoryHint: .isDirectory)
        guard mkdir(directory.path, 0o700) == 0 else {
            throw ExportPublication.error(errno, at: directory)
        }
    }

    func discard() throws {
        try discarded.withLock { removed in
            guard !removed else { return }
            try FileManager.default.removeItem(at: directory)
            removed = true
        }
    }

    deinit { try? discard() }
}

/// Wait independently of AVFoundation. On abort the worker retains its asset/file lease until
/// it has returned from any synchronous read and cancelled its reader on the same executor.
enum AudioReadback {
    static func run<Value: Sendable>(timeout: Duration, phase: String = "verifying encoded audio",
                                     onProgress: (@Sendable () -> Void)? = nil,
                                     operation: @escaping @Sendable (ExportPumpState) async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let state = ExportPumpState(trackCount: 1, onProgress: onProgress, onAbort: {})
        let result = OSAllocatedUnfairLock<Value?>(initialState: nil)
        let worker = Task.detached {
            do {
                let value = try await operation(state)
                result.withLock { $0 = value }
                state.trackDidFinish()
            } catch {
                state.fail(error)
            }
        }
        defer { worker.cancel() }
        try await state.wait(timeout: timeout, phase: phase)
        try Task.checkCancellation()
        guard let value = result.withLock({ $0 }) else {
            throw LuttyError.message("Encoded audio verification returned no result.")
        }
        return value
    }
}

/// Drives a single offline audio writer on a private queue. Its callbacks can arrive late or
/// never arrive. Waiting and aborting do not depend on a callback or the queue becoming free.
final class OfflineAudioEncode: @unchecked Sendable {
    struct IO {
        let request: (DispatchQueue, @escaping @Sendable () -> Void) -> Void
        let isReady: () -> Bool
        let read: (ExportPumpState) throws -> CMSampleBuffer?
        let append: (CMSampleBuffer) throws -> Void
        let finish: (@escaping @Sendable () -> Void) -> Void
        let checkFinished: () throws -> Void
        let abort: () -> Void
    }

    private let state: ExportPumpState
    private let queue = DispatchQueue(label: "lutty.export.audio.ceiling", qos: .userInitiated)
    // Accessed only on queue.
    private var io: IO?
    private var wroteAudio = false
    private var finalizing = false

    private init(onProgress: (@Sendable () -> Void)? = nil) {
        state = ExportPumpState(trackCount: 1, onProgress: onProgress, onAbort: {})
    }

    static func run(timeout: Duration, onProgress: (@Sendable () -> Void)? = nil,
                    setup: @escaping @Sendable () throws -> IO) async throws {
        try Task.checkCancellation()
        let job = OfflineAudioEncode(onProgress: onProgress)
        job.queue.async { [job] in
            guard !job.state.isAborted else { return }
            do {
                let io = try setup()
                job.io = io
                guard !job.state.isAborted else { return }
                job.state.recordProgress()
                io.request(job.queue) { [weak job] in job?.drain() }
            } catch {
                job.state.fail(error)
            }
        }
        do {
            try await job.state.wait(timeout: timeout, phase: "calibrating encoded audio")
            try Task.checkCancellation()
        } catch {
            job.queue.async {
                job.io?.abort()
                job.io = nil
            }
            throw error
        }
    }

    private func drain() {
        guard let io, !finalizing, !state.isAborted else { return }
        do {
            while !state.isAborted, io.isReady() {
                let wrote = try autoreleasepool {
                    let sample = try io.read(state)
                    guard !state.isAborted, let sample else { return false }
                    try io.append(sample)
                    return true
                }
                guard !state.isAborted else { return }
                guard wrote else {
                    guard wroteAudio else { throw LuttyError.message("No audio was decoded for AAC calibration.") }
                    finalizing = true
                    state.recordProgress()
                    io.finish { [weak self] in
                        guard let self else { return }
                        self.queue.async { self.didFinish() }
                    }
                    return
                }
                wroteAudio = true
                state.recordProgress()
            }
        } catch {
            state.fail(error)
        }
    }

    private func didFinish() {
        guard let io, !state.isAborted else { return }
        do {
            try io.checkFinished()
            self.io = nil
            state.trackDidFinish()
        } catch {
            state.fail(error)
        }
    }
}

/// Streams interleaved PCM through the BS.1770-4 Annex 2 true-peak estimator.
struct TruePeakMeter {
    private let channels: Int
    private var detector: TruePeakDetector
    private(set) var peak = 0.0

    init(channels: Int) {
        self.channels = max(1, channels)
        detector = TruePeakDetector(channels: self.channels)
    }

    mutating func append(_ samples: UnsafeBufferPointer<Float>) {
        guard let base = samples.baseAddress else { return }
        detector.raise(&peak, interleaved: base, frames: samples.count / channels, silencingNonFinite: true)
    }

    /// Flushes the interpolator so a peak in the final samples is evaluated, and returns dBTP.
    mutating func finish() -> Double {
        detector.raiseFlushing(&peak)
        return peak > 0 ? 20 * log10(peak) : -.infinity
    }
}

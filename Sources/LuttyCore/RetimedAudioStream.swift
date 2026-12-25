import AVFoundation
import Foundation

/// Creates a fresh decoder for a finite range in the original track's PCM frame grid.
package typealias RetimedAudioReaderFactory = (Range<Int64>) throws -> AudioSampleSource

/// Original-track audio and the full snapped timeline on one delivery's sample grid.
struct RetimedAudioExportInput: @unchecked Sendable {
    // The asset and track are read-only snapshots. Each pass owns its decoder and pitch state.
    private let asset: AVAsset
    let track: AVAssetTrack
    let plan: RetimedAudioPlan
    /// The rational timeline end for the writer. The PCM plan quantizes it to whole sample frames.
    let duration: CMTime

    init(asset: AVAsset, track: AVAssetTrack, segments: [TimelineSegment],
         trackRange: CMTimeRange, sampleRate: Double, transitions: [ResolvedTransitionSpan] = [],
         levels: ShotLevels? = nil) throws {
        self.asset = asset
        self.track = track
        plan = try RetimedAudioPlan(segments: segments, trackRange: trackRange, sampleRate: sampleRate,
                                    transitions: transitions, levels: levels)
        duration = segments.last?.endTime ?? .zero
    }

    func makeSource(delivery: AudioDeliveryFormat) throws -> RetimedAudioSampleSource {
        try RetimedAudioSampleSource(asset: asset, track: track, plan: plan, delivery: delivery)
    }

    /// `liveLevels` replaces the plan's shot volumes, and can change while the feed plays.
    func makePlaybackFeed(delivery: AudioDeliveryFormat,
                          liveLevels: LiveShotLevels? = nil) throws -> RetimedAudioPreviewFeed {
        try RetimedAudioPreviewFeed(asset: asset, track: track, plan: plan, delivery: delivery,
                                    sourceSampleRate: delivery.sampleRate, liveLevels: liveLevels)
    }

    func requireFullRange(_ timeRange: CMTimeRange?) throws {
        guard timeRange == nil else {
            throw LuttyError.message("A time range is not supported for retimed audio export.")
        }
    }
}

/// Edited PCM for the export chain. Its format is the delivery's decode format, before channel mapping.
package final class RetimedAudioSampleSource: AudioSampleSource {
    private let cursor: RetimedCursor
    private let format: CMAudioFormatDescription
    private var started = false
    private var cancelled = false
    package private(set) var error: Error?

    package var completed: Bool { started && !cancelled && error == nil && cursor.isAtEnd }

    package convenience init(asset: AVAsset, track: AVAssetTrack, plan: RetimedAudioPlan,
                             delivery: AudioDeliveryFormat) throws {
        try self.init(plan: plan, delivery: delivery,
                      sourceURL: (asset as? AVURLAsset)?.url, trackID: track.trackID,
                      makeReader: RetimedPCMConfiguration.assetReader(asset: asset, track: track, delivery: delivery))
    }

    package init(plan: RetimedAudioPlan, delivery: AudioDeliveryFormat,
                 sourceURL: URL? = nil, trackID: CMPersistentTrackID? = nil,
                 makeReader: @escaping RetimedAudioReaderFactory) throws {
        let configuration = try RetimedPCMConfiguration(plan: plan, delivery: delivery,
                                                        sourceURL: sourceURL, trackID: trackID,
                                                        makeReader: makeReader)
        cursor = configuration.cursor(at: 0)
        format = try configuration.formatDescription()
    }

    package func start() throws { started = true }

    package func next() -> CMSampleBuffer? {
        guard started, !cancelled, error == nil else { return nil }
        do {
            var sample: CMSampleBuffer?
            _ = try cursor.next { samples, start in
                sample = try package(samples, at: start)
            }
            return sample
        } catch {
            self.error = error
            cursor.cancel()
            return nil
        }
    }

    package func cancel() {
        if !completed { cancelled = true }
        cursor.cancel()
    }

    private func package(_ samples: UnsafeBufferPointer<Float>, at start: Int64) throws -> CMSampleBuffer {
        let bytes = samples.count * MemoryLayout<Float>.stride
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: bytes,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
            dataLength: bytes, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block,
              CMBlockBufferReplaceDataBytes(with: samples.baseAddress!, blockBuffer: block,
                                            offsetIntoDestination: 0, dataLength: bytes) == kCMBlockBufferNoErr else {
            throw LuttyError.message("Could not allocate retimed audio samples.")
        }
        var sample: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
            sampleCount: samples.count / cursor.configuration.channels,
            presentationTimeStamp: AudioEditing.time(ofFrame: start, rate: Double(cursor.configuration.plan.sampleRate)),
            packetDescriptions: nil, sampleBufferOut: &sample
        ) == noErr, let sample else {
            throw LuttyError.message("Could not package retimed audio.")
        }
        return sample
    }
}

/// Edited PCM for the preview chain. Each seek gets independent decoder and pitch state.
final class RetimedAudioPreviewFeed: AudioPreviewFeed {
    private let configuration: RetimedPCMConfiguration

    convenience init(asset: AVAsset, track: AVAssetTrack, plan: RetimedAudioPlan,
                     delivery: AudioDeliveryFormat, sourceSampleRate: Double,
                     liveLevels: LiveShotLevels? = nil) throws {
        try self.init(plan: plan, delivery: delivery, sourceSampleRate: sourceSampleRate, liveLevels: liveLevels,
                      sourceURL: (asset as? AVURLAsset)?.url, trackID: track.trackID,
                      makeReader: RetimedPCMConfiguration.assetReader(asset: asset, track: track, delivery: delivery))
    }

    init(plan: RetimedAudioPlan, delivery: AudioDeliveryFormat, sourceSampleRate: Double? = nil,
         liveLevels: LiveShotLevels? = nil, sourceURL: URL? = nil, trackID: CMPersistentTrackID? = nil,
         makeReader: @escaping RetimedAudioReaderFactory) throws {
        configuration = try RetimedPCMConfiguration(plan: plan, delivery: delivery, sourceSampleRate: sourceSampleRate,
                                                    liveLevels: liveLevels, sourceURL: sourceURL, trackID: trackID,
                                                    makeReader: makeReader)
    }

    func start(at frame: Int64) throws -> AudioPreviewFeedReader {
        guard frame >= 0, frame <= configuration.plan.totalFrames else { throw AudioPreviewFeedError.pastEnd }
        return configuration.cursor(at: frame)
    }
}

private protocol RetimedCursor: AudioPreviewFeedReader {
    var configuration: RetimedPCMConfiguration { get }
    var isAtEnd: Bool { get }
}

private struct RetimedPCMConfiguration {
    static let blockFrames = 4_096

    let plan: RetimedAudioPlan
    let channels: Int
    let layout: Data?
    let sourceURL: URL?
    let trackID: CMPersistentTrackID?
    let makeReader: RetimedAudioReaderFactory
    let liveLevels: LiveShotLevels?
    private let resamplePeriod: Int64

    init(plan: RetimedAudioPlan, delivery: AudioDeliveryFormat, sourceSampleRate: Double? = nil,
         liveLevels: LiveShotLevels? = nil, sourceURL: URL? = nil, trackID: CMPersistentTrackID? = nil,
         makeReader: @escaping RetimedAudioReaderFactory) throws {
        guard plan.sampleRate > 0, delivery.sampleRate == Double(plan.sampleRate),
              delivery.sourceChannels <= Int(UInt32.max) / (Self.blockFrames * MemoryLayout<Float>.stride) else {
            throw AudioPreviewFeedError.unexpectedLayout
        }
        self.plan = plan
        channels = delivery.sourceChannels
        layout = delivery.sourceLayout
        self.sourceURL = sourceURL
        self.trackID = trackID
        self.liveLevels = liveLevels
        self.makeReader = makeReader
        guard let sourceRate = Int32(exactly: sourceSampleRate ?? delivery.sampleRate), sourceRate > 0 else {
            throw AudioPreviewFeedError.unexpectedLayout
        }
        if sourceRate == plan.sampleRate {
            resamplePeriod = 0
        } else {
            var a = plan.sampleRate
            var b = sourceRate
            while b != 0 { (a, b) = (b, a % b) }
            resamplePeriod = Int64(plan.sampleRate / a)
        }
    }

    /// One forward traversal of the timeline from `frame`.
    func cursor(at frame: Int64) -> RetimedCursor {
        if let voices = plan.voices { return RetimedVoiceCursor(self, voices: voices, at: frame) }
        return RetimedPCMCursor(self, runs: plan.runs, at: frame, end: plan.totalFrames, levels: levels())
    }

    /// The shot volumes for one stream, held inside `bounds`.
    func levels(in bounds: Range<Int64>? = nil) -> ShotLevelGain {
        ShotLevelGain(plan.levels, live: liveLevels, rate: Double(plan.sampleRate), bounds: bounds)
    }

    func decodeStart(for frame: Int64, runStart: Int64) -> Int64 {
        guard resamplePeriod > 0 else { return frame }
        // Warm the converter from the same phase as a sequential read. Only frames from
        // the mapped start onward are delivered to the renderer or the pitch graph.
        let distance = max(0, frame - runStart - 512)
        return runStart + (distance / resamplePeriod) * resamplePeriod
    }

    static func assetReader(asset: AVAsset, track: AVAssetTrack,
                            delivery: AudioDeliveryFormat) -> RetimedAudioReaderFactory {
        { frames in
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = CMTimeRange(
                start: AudioEditing.time(ofFrame: frames.lowerBound, rate: delivery.sampleRate),
                duration: AudioEditing.time(ofFrame: frames.upperBound - frames.lowerBound, rate: delivery.sampleRate))
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: delivery.decodeSettings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw AudioPreviewFeedError.cannotDecode }
            reader.add(output)
            return AssetReaderAudioSource(reader: reader, output: output)
        }
    }

    func formatDescription() throws -> CMAudioFormatDescription {
        let frameBytes = UInt32(channels * MemoryLayout<Float>.stride)
        var stream = AudioStreamBasicDescription(
            mSampleRate: Double(plan.sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: frameBytes, mFramesPerPacket: 1, mBytesPerFrame: frameBytes,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
        var description: CMAudioFormatDescription?
        let status = (layout ?? Data()).withUnsafeBytes { bytes in
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, asbd: &stream, layoutSize: bytes.count,
                layout: bytes.isEmpty ? nil : bytes.baseAddress?.assumingMemoryBound(to: AudioChannelLayout.self),
                magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &description)
        }
        guard status == noErr, let description else { throw AudioPreviewFeedError.unexpectedLayout }
        return description
    }
}

/// Mixes runs that overlap where a transition crosses their join. Each has its own decoder and pitch state, so a
/// shot's sound continues past its cut without a seam.
private final class RetimedVoiceCursor: RetimedCursor {
    let configuration: RetimedPCMConfiguration
    private let voices: [RetimedAudioPlan.Voice]
    private var frame: Int64
    /// The first voice that has not finished.
    private var first = 0
    private var active: [Int: Active] = [:]
    private var mix: [Float]
    private var stopped = false

    /// A voice being read, and what is left of its last block.
    private final class Active {
        let cursor: RetimedPCMCursor
        var samples: [Float] = []
        var start: Int64 = 0

        init(_ cursor: RetimedPCMCursor) { self.cursor = cursor }
    }

    var isAtEnd: Bool { frame == configuration.plan.totalFrames }

    init(_ configuration: RetimedPCMConfiguration, voices: [RetimedAudioPlan.Voice], at frame: Int64) {
        self.configuration = configuration
        self.voices = voices
        self.frame = frame
        mix = [Float](repeating: 0, count: RetimedPCMConfiguration.blockFrames * configuration.channels)
    }

    func next(_ body: (UnsafeBufferPointer<Float>, Int64) throws -> Void) throws -> Bool {
        guard !stopped, !isAtEnd else { return false }
        do {
            let channels = configuration.channels
            let start = frame
            let end = min(start + Int64(RetimedPCMConfiguration.blockFrames), configuration.plan.totalFrames)
            mix.withUnsafeMutableBufferPointer { $0.update(repeating: 0) }
            while first < voices.count, voices[first].run.editedFrames.upperBound <= start {
                retire(first)
                first += 1
            }
            // Voices start in order, but one can end before the one ahead of it.
            var index = first
            while index < voices.count, voices[index].run.editedFrames.lowerBound < end {
                defer { index += 1 }
                let voice = voices[index]
                guard voice.run.editedFrames.upperBound > start else {
                    retire(index)
                    continue
                }
                try add(voice, at: index, from: max(start, voice.run.editedFrames.lowerBound),
                        to: min(end, voice.run.editedFrames.upperBound), blockStart: start)
            }
            frame = end
            try mix.withUnsafeBufferPointer {
                try body(UnsafeBufferPointer(rebasing: $0[..<(Int(end - start) * channels)]), start)
            }
            return true
        } catch {
            cancel()
            throw error
        }
    }

    private func add(_ voice: RetimedAudioPlan.Voice, at index: Int, from start: Int64, to end: Int64,
                     blockStart: Int64) throws {
        let reading: Active
        if let current = active[index] {
            reading = current
        } else {
            reading = Active(RetimedPCMCursor(configuration, runs: [voice.run], at: start,
                                              end: voice.run.editedFrames.upperBound,
                                              levels: configuration.levels(in: voice.levelRange)))
            active[index] = reading
        }
        let channels = configuration.channels
        var position = start
        while position < end {
            let held = reading.start + Int64(reading.samples.count / channels)
            guard position < held else {
                guard try reading.cursor.next({ samples, start in
                    reading.samples = Array(samples)
                    reading.start = start
                }) else { return }
                continue
            }
            let count = Int(min(end, held) - position)
            let source = Int(position - reading.start) * channels
            let target = Int(position - blockStart) * channels
            for offset in 0..<count {
                let gain = voice.gain(at: position + Int64(offset))
                for sample in (offset * channels)..<((offset + 1) * channels) {
                    mix[target + sample] += reading.samples[source + sample] * gain
                }
            }
            position += Int64(count)
        }
    }

    private func retire(_ index: Int) {
        active.removeValue(forKey: index)?.cursor.cancel()
    }

    func prepareToRetire() {
        for voice in active.values { voice.cursor.prepareToRetire() }
    }

    func cancel() {
        stopped = true
        for voice in active.values { voice.cursor.cancel() }
        active.removeAll()
    }
}

/// One forward traversal of `runs`, which follow one another on the edited frame grid. Owners cancel only after the
/// last read returns.
private final class RetimedPCMCursor: RetimedCursor {
    let configuration: RetimedPCMConfiguration
    private let runs: [RetimedAudioPlan.Run]
    private let end: Int64
    private var frame: Int64
    private var runIndex: Int
    private var runOutputAnchor: Int64 = 0
    private var input: RetimedPCMInput?
    private var pitch: IsolatedTimePitch?
    private var rampSamples: [Float]?
    private var rampRunStart: Int64 = 0
    private var scratch: [Float]
    private var levels: ShotLevelGain
    private var stopped = false

    private var channels: Int { configuration.channels }
    var isAtEnd: Bool { frame == end }

    init(_ configuration: RetimedPCMConfiguration, runs: [RetimedAudioPlan.Run], at frame: Int64, end: Int64,
         levels: ShotLevelGain) {
        self.configuration = configuration
        self.levels = levels
        self.runs = runs
        self.end = end
        self.frame = frame
        var lower = 0
        var upper = runs.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if runs[middle].editedFrames.upperBound <= frame { lower = middle + 1 } else { upper = middle }
        }
        runIndex = lower
        scratch = [Float](repeating: 0, count: RetimedPCMConfiguration.blockFrames * configuration.channels)
    }

    func next(_ body: (UnsafeBufferPointer<Float>, Int64) throws -> Void) throws -> Bool {
        guard !stopped, !isAtEnd else { return false }
        do {
            let run = runs[runIndex]
            if input == nil && rampSamples == nil, let source = run.sourceFrames {
                try begin(run: run, source: source)
            }
            let count = Int(min(Int64(RetimedPCMConfiguration.blockFrames), run.editedFrames.upperBound - frame))
            let start = frame
            try render(frames: count, at: start)
            applyFades(run: run, frames: count, at: start)
            levels.refresh(at: start)
            scratch.withUnsafeMutableBufferPointer {
                levels.apply(to: $0.baseAddress!, channels: channels, frames: count, start: start)
            }
            frame += Int64(count)
            if frame == run.editedFrames.upperBound {
                retireRun()
                runIndex += 1
            }
            try scratch.withUnsafeBufferPointer {
                try body(UnsafeBufferPointer(rebasing: $0[..<(count * channels)]), start)
            }
            return true
        } catch {
            cancel()
            throw error
        }
    }

    package func cancel() {
        stopped = true
        retireRun()
    }

    func prepareToRetire() {
        pitch = nil
    }

    private func retireRun() {
        prepareToRetire()
        input?.cancel()
        input = nil
        rampSamples = nil
    }

    private func begin(run: RetimedAudioPlan.Run, source: Range<Int64>) throws {
        if let ramp = run.ramp {
            let editedCount = run.editedFrames.upperBound - run.editedFrames.lowerBound
            let sourceCount = source.upperBound - source.lowerBound
            let decodeStart = configuration.decodeStart(for: source.lowerBound, runStart: source.lowerBound)
            let rampInput = RetimedPCMInput(configuration, frames: source, decodeStart: decodeStart)
            defer { rampInput.cancel() }
            let identity: RampAudioRenderer.CacheIdentity? = if let url = configuration.sourceURL,
                                                                let trackID = configuration.trackID {
                RampAudioRenderer.CacheIdentity(
                    sourceURL: url,
                    trackID: trackID,
                    sourceStart: source.lowerBound,
                    sourceEnd: source.upperBound
                )
            } else {
                nil
            }
            let rendered = try RampAudioRenderer.render(
                ramp: ramp,
                rampEditedFractionRange: run.rampEditedFractionRange,
                audioMode: run.audioMode,
                sampleRate: configuration.plan.sampleRate,
                channels: channels,
                layout: configuration.layout,
                sourceFrameCount: sourceCount,
                editedFrameCount: editedCount,
                pull: rampInput.pull,
                cacheIdentity: identity
            )
            rampSamples = rendered.samples
            rampRunStart = run.editedFrames.lowerBound
            return
        }
        let runStart = run.editedFrames.lowerBound
        let elapsed = frame - runStart
        let stretch: RationalRate? = run.rate.flatMap { $0.isUnit ? nil : $0 }
        // Reconstruct at most 200 ms of output history inside this run. A new time-pitch
        // graph cannot reproduce arbitrary prior DSP state, and the probe showed rate-dependent
        // startup delay. Keep the rational source anchor and leave latency qualification to wiring.
        let preroll = stretch == nil ? 0 : min(elapsed, Int64(configuration.plan.sampleRate) / 5)
        runOutputAnchor = frame - preroll
        let sourceStart = try run.sourceFrame(at: runOutputAnchor, sampleRate: configuration.plan.sampleRate, in: source)
        let decodeStart = configuration.decodeStart(for: sourceStart, runStart: source.lowerBound)
        let input = RetimedPCMInput(configuration, frames: sourceStart..<source.upperBound, decodeStart: decodeStart)
        self.input = input
        guard let stretch else { return }
        let pitch = try IsolatedTimePitch(sampleRate: configuration.plan.sampleRate, channels: channels,
                                          layout: configuration.layout)
        try pitch.begin(rate: stretch, mode: run.audioMode, pull: input.pull)
        self.pitch = pitch
        var discarded: Int64 = 0
        while discarded < preroll {
            let count = Int(min(Int64(RetimedPCMConfiguration.blockFrames), preroll - discarded))
            try render(frames: count, at: runOutputAnchor + discarded)
            discarded += Int64(count)
        }
    }

    private func render(frames: Int, at start: Int64) throws {
        let samples = frames * channels
        try scratch.withUnsafeMutableBufferPointer {
            let buffer = UnsafeMutableBufferPointer(rebasing: $0[..<samples])
            if let rampSamples {
                buffer.baseAddress!.update(repeating: 0, count: samples)
                let frameOffset = Int(start - rampRunStart)
                if frameOffset >= 0 {
                    let sampleOffset = frameOffset * channels
                    let available = max(0, rampSamples.count - sampleOffset)
                    let copyCount = min(samples, available)
                    if copyCount > 0 {
                        rampSamples.withUnsafeBufferPointer { src in
                            buffer.baseAddress!.update(from: src.baseAddress!.advanced(by: sampleOffset), count: copyCount)
                        }
                    }
                }
            } else if let pitch {
                try pitch.render(frames: frames, into: buffer)
            } else if let input {
                try input.pull(buffer, start - runOutputAnchor)
            } else {
                buffer.baseAddress!.update(repeating: 0, count: samples)
            }
        }
    }

    private func applyFades(run: RetimedAudioPlan.Run, frames: Int, at start: Int64) {
        // Evaluate the same equal-power dip as AudioEditing on exact edited frame indices.
        let end = start + Int64(frames)
        let fadeInEnd = run.editedFrames.lowerBound + Int64(run.fadeInFrames)
        let fadeOutStart = run.editedFrames.upperBound - Int64(run.fadeOutFrames)
        for frame in start..<max(start, min(end, fadeInEnd)) {
            let progress = Double(frame - run.editedFrames.lowerBound) / Double(run.fadeInFrames)
            applyGain(Float(sin(progress * .pi / 2)), at: Int(frame - start))
        }
        for frame in min(end, max(start, fadeOutStart))..<end {
            let progress = Double(frame - fadeOutStart) / Double(run.fadeOutFrames)
            applyGain(Float(cos(progress * .pi / 2)), at: Int(frame - start))
        }
    }

    private func applyGain(_ gain: Float, at frame: Int) {
        let start = frame * channels
        for sample in start..<(start + channels) { scratch[sample] *= gain }
    }
}

/// Sparse PCM on one finite source interval. The first decoded buffer covering a frame owns
/// that frame. Reads keep only the current buffer and leave holes and out-of-range pulls at zero.
private final class RetimedPCMInput {
    private struct Span {
        let sample: CMSampleBuffer
        let frames: Range<Int64>
    }

    private let configuration: RetimedPCMConfiguration
    private let frames: Range<Int64>
    private let decodeStart: Int64
    private var reader: AudioSampleSource?
    private var span: Span?
    private var nextOffset: Int64 = 0
    private var reachedEnd = false

    init(_ configuration: RetimedPCMConfiguration, frames: Range<Int64>, decodeStart: Int64) {
        self.configuration = configuration
        self.frames = frames
        self.decodeStart = decodeStart
    }

    deinit { cancel() }

    package func cancel() {
        reader?.cancel()
        reader = nil
        span = nil
    }

    func pull(_ buffer: UnsafeMutableBufferPointer<Float>, _ offset: Int64) throws {
        let channels = configuration.channels
        guard buffer.count % channels == 0 else { throw AudioPreviewFeedError.unexpectedLayout }
        guard let output = buffer.baseAddress, !buffer.isEmpty else { return }
        output.update(repeating: 0, count: buffer.count)
        let requested = Int64(buffer.count / channels)
        let leading = -min(0, max(offset, -requested))
        let first = max(0, offset)
        let available = frames.upperBound - frames.lowerBound
        guard leading < requested, first < available else { return }

        // Pitch requests are absolute and may revisit an earlier position. Restart from the
        // same finite range so that buffer-overlap precedence remains the same.
        if first < nextOffset {
            cancel()
            reachedEnd = false
        }
        let count = min(requested - leading, available - first)
        nextOffset = first + count
        let start = frames.lowerBound + first
        let stop = start + count
        var position = start
        while position < stop {
            guard let current = try span(at: position) else { break }
            if position < current.frames.lowerBound {
                position = min(stop, current.frames.lowerBound)
                continue
            }
            let end = min(stop, current.frames.upperBound)
            let samples = Int(end - position) * channels
            try current.sample.withAudioBufferList { buffers, _ in
                guard buffers.count == 1, let buffer = buffers.first, Int(buffer.mNumberChannels) == channels,
                      let data = buffer.mData?.assumingMemoryBound(to: Float.self),
                      end - current.frames.lowerBound <= Int(buffer.mDataByteSize) / (channels * MemoryLayout<Float>.stride) else {
                    throw AudioPreviewFeedError.unexpectedLayout
                }
                let skip = Int(position - current.frames.lowerBound) * channels
                output.advanced(by: Int(leading + (position - start)) * channels)
                    .update(from: data.advanced(by: skip), count: samples)
            }
            position = end
        }
    }

    private func span(at frame: Int64) throws -> Span? {
        if let span, frame < span.frames.upperBound { return span }
        guard !reachedEnd else { return nil }
        if reader == nil {
            reader = try configuration.makeReader(decodeStart..<frames.upperBound)
            try reader?.start()
        }
        guard let reader else { return nil }
        while let decoded = autoreleasepool(invoking: { reader.next() }) {
            guard decoded.numSamples > 0 else { continue }
            let pts = decoded.presentationTimeStamp
            guard TimelineTimeMath.isTimelineTime(pts) else { throw AudioPreviewFeedError.cannotDecode }
            let timestamp = CMTimeConvertScale(pts, timescale: configuration.plan.sampleRate, method: .roundHalfAwayFromZero)
            let start = timestamp.value
            let (end, overflow) = start.addingReportingOverflow(Int64(decoded.numSamples))
            guard timestamp.isNumeric, !overflow else { throw AudioPreviewFeedError.cannotDecode }
            guard end > frame else { continue }
            // A decoder can return a leading or trailing buffer crossing the requested range.
            // The pull's intersected range controls which frames from that buffer can be read.
            if start >= frames.upperBound {
                if let error = reader.error { throw error }
                reachedEnd = true
                cancel()
                return nil
            }
            guard let format = decoded.formatDescription,
                  let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
                  stream.mSampleRate == Double(configuration.plan.sampleRate),
                  stream.mFormatID == kAudioFormatLinearPCM, stream.mBitsPerChannel == 32,
                  stream.mFormatFlags & kLinearPCMFormatFlagIsFloat != 0,
                  stream.mFormatFlags & kLinearPCMFormatFlagIsBigEndian == 0,
                  configuration.channels == 1 || stream.mFormatFlags & kLinearPCMFormatFlagIsNonInterleaved == 0,
                  stream.mBytesPerFrame == UInt32(configuration.channels * MemoryLayout<Float>.stride),
                  stream.mChannelsPerFrame == UInt32(configuration.channels) else {
                throw AudioPreviewFeedError.unexpectedLayout
            }
            let current = Span(sample: decoded, frames: start..<end)
            span = current
            return current
        }
        if let error = reader.error { throw error }
        guard reader.completed else { throw AudioPreviewFeedError.cannotDecode }
        reachedEnd = true
        cancel()
        return nil
    }
}

@preconcurrency import AVFoundation
import Foundation

/// Mixes clip audio and the soundtrack into consecutive float32 stereo 48 kHz chunks covering the whole plan.
final class UnifyAudioMixer {
    static let rate = 48_000.0
    static let chunkFrames = 4_096
    static let duckGain = pow(10, -9.5 / 20)

    let totalFrames: Int
    private(set) var position = 0
    private let plan: UnifyPlan
    private let clips: [ClipVoice]
    private var active: [Int: ClipStream] = [:]
    private var music: LoopingStream?
    private let musicVolume: Double
    private let musicFadeIn: Double
    private let musicFadeOut: Double
    private let ducks: Bool
    private var duck = 1.0
    private var duckTarget = 1.0
    /// The shared look-ahead limiter on the mix bus. Mixing runs `delayLength` frames ahead of `position`
    /// so the limiter's delay never shifts audio against the picture.
    private var bus = LookAheadLimiter(rate: UnifyAudioMixer.rate, channels: 2)
    private var mixed = 0

    /// A clip segment that contributes sound, with its combined edits and loudness gain.
    private struct ClipVoice {
        let segment: UnifyPlan.Segment
        let clip: UnifyClip
        let edits: AudioEdits
        let gain: Double
        let fadeIn: Double
        let fadeOut: Double
    }

    init(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions,
         isolation: isolated (any Actor)? = #isolation,
         progress: (@Sendable (Double) async -> Void)?) async throws {
        self.plan = plan
        guard let totalFrames = Int(exactly: (plan.duration * Self.rate).rounded()) else {
            throw LuttyError.message("The Unify plan has invalid audio timing. Plan the video again.")
        }
        self.totalFrames = totalFrames
        let playing = plan.segments.filter { $0.playsAudio && $0.item.map(sources.indices.contains) == true }
        var voices: [ClipVoice] = []
        for (count, segment) in playing.enumerated() {
            try Task.checkCancellation()
            guard let item = segment.item else { continue }
            let source = sources[item]
            let edits = Self.combined(source.grade.audio, segment.audio ?? AudioEdits())
            let clip = try await UnifyClip(source.url, timeline: source.grade.timeline)
            guard !clip.audio.isEmpty else { continue }
            let normalizes = segment.audio?.normalizeLoudness ?? options.audio.normalize
            let gain = normalizes ? try Self.loudnessGain(clip: clip, segment: segment, edits: edits) : 1
            let next = plan.segments.indices.contains(segment.index + 1) ? plan.segments[segment.index + 1] : nil
            let fadeIn = segment.overlapIn > 0 ? segment.overlapIn : max(0.03, segment.fadeIn)
            let fadeOut = (next?.overlapIn ?? 0) > 0 ? next?.overlapIn ?? 0 : max(0.03, segment.fadeOut)
            voices.append(ClipVoice(segment: segment, clip: clip, edits: edits, gain: gain,
                                    fadeIn: min(fadeIn, segment.duration / 2), fadeOut: min(fadeOut, segment.duration / 2)))
            await progress?(Double(count + 1) / Double(playing.count + 1))
        }
        clips = voices
        if let url = options.audio.soundtrack {
            music = try await LoopingStream(url, isolation: isolation)
        }
        musicVolume = options.audio.soundtrackVolume
        musicFadeIn = min(plan.duration / 2, max(0.3, plan.segments.first?.fadeIn ?? 0))
        musicFadeOut = min(plan.duration / 2, options.audio.fadeOutSeconds)
        ducks = options.audio.duck
    }

    /// The base grade's edits with the vibe's EQ and noise reduction layered on top. The vibe's EQ
    /// shifts every band on both channels, including any left or right overrides the user set.
    static func combined(_ base: AudioEdits, _ vibe: AudioEdits) -> AudioEdits {
        var edits = base
        edits.normalizeLoudness = false
        let range = AudioEdits.eqRange
        func clamped(_ value: Double) -> Double { min(range.upperBound, max(range.lowerBound, value)) }
        for band in AudioEdits.EQBand.allCases {
            let delta = vibe.eqGain(for: band, channel: .both)
            guard delta != 0 else { continue }
            edits.setEQGain(clamped(base.eqGain(for: band, channel: .both) + delta), for: band, channel: .both)
            for channel in [AudioEdits.EQChannel.left, .right] {
                edits.setEQGain(clamped(base.eqGain(for: band, channel: channel) + delta), for: band, channel: channel)
            }
        }
        edits.noiseReduction = max(base.noiseReduction, vibe.noiseReduction)
        return edits
    }

    /// Loudness gain for the clip's used range, measured after the processing chain the way production
    /// export does: the user's gain and mutes stay on top of the normalized level, and the clip's
    /// limiter acts after this gain.
    static func loudnessGain(clip: UnifyClip, segment: UnifyPlan.Segment, edits: AudioEdits) throws -> Double {
        let source = edits.loudnessSource
        let frames = Int((min(segment.duration, segment.sourceDuration ?? segment.duration) * rate).rounded())
        func measure(_ edits: AudioEdits, gain: Double?) throws -> AudioLoudnessMeter {
            let stream = try ClipStream(clip: clip, segment: segment, edits: edits, normalizedGain: gain ?? 1,
                                        limits: gain != nil)
            var meter = AudioLoudnessMeter(rate: rate, channels: 2)
            var done = 0
            while done < frames {
                try Task.checkCancellation()
                let count = min(chunkFrames * 4, frames - done)
                let block = try autoreleasepool { try stream.read(count) }
                block.withUnsafeBufferPointer { meter.append($0.baseAddress, frames: count, channels: 2) }
                done += count
            }
            return meter
        }
        var reference = try measure(source, gain: nil)
        // A quiet clip can fall below the absolute gate once the expander runs; estimate without it first.
        if reference.integratedLUFS == nil, source.noiseReduction > 0 {
            var unexpanded = source
            unexpanded.noiseReduction = 0
            reference = try measure(unexpanded, gain: nil)
        }
        guard reference.integratedLUFS != nil else { return 1 }
        var gain = reference.gain
        guard source.noiseReduction > 0 || reference.peak * gain > AudioLoudnessMeter.limiterCeilingLinear * 0.8 else {
            return gain
        }
        // Denoise and limiting change the level, so refine against the processed output. Two passes within
        // 0.2 LU keep clips matched while bounding the cost of re-reading each one.
        var best = (gain: gain, error: Double.infinity)
        for _ in 0..<2 {
            guard let level = try measure(source, gain: gain).integratedLUFS else { break }
            let error = AudioLoudnessMeter.defaultTargetLUFS - level
            if abs(error) < best.error { best = (gain, abs(error)) }
            if abs(error) < 0.2 { break }
            gain *= pow(10, min(12, max(-12, error)) / 20)
        }
        return best.gain
    }

    /// The next interleaved stereo chunk, or nil once the whole timeline has been produced.
    func next() throws -> [Float]? {
        try Task.checkCancellation()
        guard position < totalFrames else {
            active.removeAll()
            music = nil
            return nil
        }
        let count = min(Self.chunkFrames, totalFrames - position)
        if mixed == 0 { _ = limit(try mix(bus.delayLength)) }
        let output = limit(try mix(count))
        position += count
        return output
    }

    /// Mix `count` frames of the timeline from `mixed` onwards, before the bus limiter.
    private func mix(_ count: Int) throws -> [Float] {
        let start = Double(mixed) / Self.rate
        let end = Double(mixed + count) / Self.rate
        defer { mixed += count }
        var clipBus = [Float](repeating: 0, count: count * 2)
        for voice in clips {
            let segment = voice.segment
            if segment.end <= start || segment.start >= end {
                if segment.end <= start { active[segment.index] = nil }
                continue
            }
            if active[segment.index] == nil {
                active[segment.index] = try ClipStream(clip: voice.clip, segment: segment, edits: voice.edits,
                                                       normalizedGain: voice.gain, limits: true)
            }
            guard let stream = active[segment.index] else { continue }
            let first = max(0, Int(((segment.start - start) * Self.rate).rounded(.up)))
            let last = min(count, Int(((segment.end - start) * Self.rate).rounded()))
            guard last > first else { continue }
            let block = try stream.read(last - first)
            for frame in first..<last {
                let local = Double(mixed + frame) / Self.rate - segment.start
                let level = Self.ramp(local / voice.fadeIn) * Self.ramp((segment.duration - local) / voice.fadeOut)
                let source = (frame - first) * 2
                clipBus[frame * 2] += Float(level) * block[source]
                clipBus[frame * 2 + 1] += Float(level) * block[source + 1]
            }
        }
        var mix = clipBus
        if let music {
            let block = try music.read(count)
            let attack = exp(-1 / (0.12 * Self.rate))
            let release = exp(-1 / (0.6 * Self.rate))
            for frame in 0..<count {
                let time = Double(mixed + frame) / Self.rate
                if frame % 480 == 0 {
                    duckTarget = ducks && clips.contains { $0.segment.start <= time + 0.25 && time < $0.segment.end - 0.1 }
                        ? Self.duckGain : 1
                }
                let coefficient = duckTarget < duck ? attack : release
                duck = duckTarget + (duck - duckTarget) * coefficient
                var level = musicVolume * duck
                if musicFadeIn > 0 { level *= min(1, time / musicFadeIn) }
                if musicFadeOut > 0 { level *= min(1, max(0, (plan.duration - time) / musicFadeOut)) }
                if time >= plan.duration { level = 0 }
                mix[frame * 2] += Float(level) * block[frame * 2]
                mix[frame * 2 + 1] += Float(level) * block[frame * 2 + 1]
            }
        }
        return mix
    }

    /// The shared look-ahead true-peak limiter (−1 dBFS), delayed by its look-ahead.
    private func limit(_ samples: [Float]) -> [Float] {
        var output = samples
        var frame = [0.0, 0.0]
        bus.beginBlock()
        for index in 0..<(samples.count / 2) {
            frame[0] = Double(samples[index * 2])
            frame[1] = Double(samples[index * 2 + 1])
            bus.processFrame(&frame, channelCount: 2, engaged: true)
            output[index * 2] = Float(frame[0])
            output[index * 2 + 1] = Float(frame[1])
        }
        return output
    }

    /// Equal-power fade curve.
    private static func ramp(_ fraction: Double) -> Double {
        fraction >= 1 ? 1 : sin(.pi / 2 * max(0, fraction))
    }
}

/// Clip audio for one segment's source range, processed with its edits, positioned by presentation time.
private final class ClipStream {
    private let reader: UnifyPCMStream
    /// nil for a neutral measuring pass, which needs the decoded samples only.
    private var processor: AudioProcessor?
    /// Output frames still owed to the limiter's look-ahead before the first source frame emerges.
    private var latency: Int
    private var pending: [Float] = []
    private var pendingOffset = 0
    private var pendingFrame = 0
    private var cursor: Int
    private let endFrame: Int
    private var finished = false
    private let fades: [AudioEditing.BoundaryFade]

    /// `normalizedGain` applies inside the chain, ahead of denoise and the limiter, as in production export.
    init(clip: UnifyClip, segment: UnifyPlan.Segment, edits: AudioEdits, normalizedGain: Double = 1,
         limits: Bool = true) throws {
        let start = segment.sourceStart ?? 0
        let length = segment.sourceDuration ?? segment.duration
        let rate = UnifyAudioMixer.rate
        guard start >= 0, length > 0,
              let first = Int(exactly: (start * rate).rounded()),
              let count = Int(exactly: (length * rate).rounded()), first <= Int.max - count else {
            throw LuttyError.message("A Unify segment has invalid source timing. Plan the video again.")
        }
        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 48_000),
                                duration: CMTime(seconds: length + 0.05, preferredTimescale: 48_000))
        reader = try UnifyPCMStream(asset: clip.asset, tracks: clip.audio, rate: UnifyAudioMixer.rate, channels: 2,
                                    timeRange: range)
        processor = edits.isNeutral && normalizedGain == 1 && !limits ? nil
            : AudioProcessor(edits: edits, rate: UnifyAudioMixer.rate, channels: 2,
                             normalizedGain: normalizedGain, applyLimiter: limits)
        latency = processor?.latencyFrames ?? 0
        fades = clip.audioFades
        cursor = first
        endFrame = first + count
    }

    /// The next `count` frames of processed stereo audio; silence where the source has none. The limiter's
    /// look-ahead is pre-rolled and dropped, so the first frame returned is the first source frame.
    func read(_ count: Int) throws -> [Float] {
        if latency > 0 {
            _ = try pull(latency)
            latency = 0
        }
        return try pull(count)
    }

    private func pull(_ count: Int) throws -> [Float] {
        var output = [Float](repeating: 0, count: count * 2)
        var filled = 0
        while filled < count, cursor < endFrame {
            if pendingOffset >= pending.count {
                guard !finished, let chunk = try reader.next() else {
                    finished = true
                    break
                }
                pending = chunk.samples
                pendingOffset = 0
                pendingFrame = Int((chunk.start * UnifyAudioMixer.rate).rounded())
                fadeJoins()
            }
            let available = (pending.count - pendingOffset) / 2
            if pendingFrame < cursor {
                let skip = min(available, cursor - pendingFrame)
                pendingOffset += skip * 2
                pendingFrame += skip
                continue
            }
            if pendingFrame > cursor {
                let gap = min(count - filled, pendingFrame - cursor)
                filled += gap
                cursor += gap
                continue
            }
            let copy = min(available, count - filled, endFrame - cursor)
            for index in 0..<(copy * 2) { output[filled * 2 + index] = pending[pendingOffset + index] }
            pendingOffset += copy * 2
            pendingFrame += copy
            filled += copy
            cursor += copy
        }
        guard processor != nil else { return output }
        output.withUnsafeMutableBytes { data in
            var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(data.count), mData: data.baseAddress))
            withUnsafeMutablePointer(to: &buffers) {
                processor?.process(UnsafeMutableAudioBufferListPointer($0), frames: count)
            }
        }
        return output
    }

    /// Ramp the decoded audio at the edited timeline's cuts so joins never click.
    private func fadeJoins() {
        guard !fades.isEmpty else { return }
        let frames = pending.count / 2
        let start = CMTime(value: CMTimeValue(pendingFrame), timescale: CMTimeScale(UnifyAudioMixer.rate))
        let fades = fades
        pending.withUnsafeMutableBytes { data in
            var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(data.count), mData: data.baseAddress))
            withUnsafeMutablePointer(to: &buffers) {
                AudioEditing.applyBoundaryFades(fades, to: UnsafeMutableAudioBufferListPointer($0), frames: frames,
                                                start: start, rate: UnifyAudioMixer.rate)
            }
        }
    }
}

/// The soundtrack decoded to 48 kHz stereo, restarting from the top whenever it ends.
private final class LoopingStream {
    private let asset: AVAsset
    private let tracks: [AVAssetTrack]
    private var reader: UnifyPCMStream
    private var pending: [Float] = []
    private var offset = 0
    /// Short equal-power ramps at each loop join so the restart never clicks.
    private static let seam = 0.01
    private let length: Double
    private let range: CMTimeRange
    private var pass = 0
    private var pendingStart = 0.0

    init(_ url: URL, isolation: isolated (any Actor)? = #isolation) async throws {
        let asset = try await AVURLAsset(url: MediaFormats.prepareVideo(url))
        let tracks: [AVAssetTrack]
        do {
            tracks = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            try Task.checkCancellation()
            throw LuttyError.message("Could not read the soundtrack \(url.lastPathComponent).")
        }
        guard !tracks.isEmpty else {
            throw LuttyError.message("The soundtrack \(url.lastPathComponent) has no audio.")
        }
        self.asset = asset
        self.tracks = tracks
        let duration = try await asset.load(.duration)
        let knownDuration = duration.isNumeric && duration > .zero
        length = knownDuration ? duration.seconds : .infinity
        range = try await UnifyPCMStream.fullRange(tracks: tracks, fallback: knownDuration ? duration : .positiveInfinity)
        reader = try UnifyPCMStream(asset: asset, tracks: tracks, rate: UnifyAudioMixer.rate, channels: 2,
                                    timeRange: range)
    }

    func read(_ count: Int) throws -> [Float] {
        var output = [Float](repeating: 0, count: count * 2)
        var filled = 0
        var restarts = 0
        while filled < count {
            if offset >= pending.count {
                if let chunk = try reader.next() {
                    pending = chunk.samples
                    pendingStart = chunk.start
                    offset = 0
                    continue
                }
                restarts += 1
                // A track that yields nothing twice in a row is silent; stop rather than spin.
                guard restarts <= 2 else { break }
                reader = try UnifyPCMStream(asset: asset, tracks: tracks, rate: UnifyAudioMixer.rate, channels: 2,
                                            timeRange: range)
                pass += 1
                continue
            }
            restarts = 0
            let copy = min((pending.count - offset) / 2, count - filled)
            for frame in 0..<copy {
                let time = pendingStart + Double(offset / 2 + frame) / UnifyAudioMixer.rate
                var gain = 1.0
                if pass > 0, time < Self.seam { gain = sin(.pi / 2 * time / Self.seam) }
                if length - time < Self.seam { gain = min(gain, sin(.pi / 2 * max(0, length - time) / Self.seam)) }
                output[(filled + frame) * 2] = pending[offset + frame * 2] * Float(gain)
                output[(filled + frame) * 2 + 1] = pending[offset + frame * 2 + 1] * Float(gain)
            }
            offset += copy * 2
            filled += copy
        }
        return output
    }
}

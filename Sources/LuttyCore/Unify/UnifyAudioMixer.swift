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
    private var limiter = 1.0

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
            var gain = 1.0
            if segment.audio?.normalizeLoudness ?? options.audio.normalize {
                let stream = try ClipStream(clip: clip, segment: segment, edits: edits)
                var meter = AudioLoudnessMeter(rate: Self.rate, channels: 2)
                let frames = Int((min(segment.duration, segment.sourceDuration ?? segment.duration) * Self.rate).rounded())
                var done = 0
                while done < frames {
                    try Task.checkCancellation()
                    let count = min(Self.chunkFrames * 4, frames - done)
                    let block = try autoreleasepool { try stream.read(count) }
                    block.withUnsafeBufferPointer { meter.append($0.baseAddress!, frames: count, channels: 2) }
                    done += count
                }
                gain = meter.gain
            }
            let next = plan.segments.indices.contains(segment.index + 1) ? plan.segments[segment.index + 1] : nil
            let fadeIn = segment.overlapIn > 0 ? segment.overlapIn : max(0.03, segment.fadeIn)
            let fadeOut = (next?.overlapIn ?? 0) > 0 ? next?.overlapIn ?? 0 : max(0.03, segment.fadeOut)
            voices.append(ClipVoice(segment: segment, clip: clip, edits: edits, gain: gain,
                                    fadeIn: min(fadeIn, segment.duration / 2), fadeOut: min(fadeOut, segment.duration / 2)))
            await progress?(Double(count + 1) / Double(playing.count + 1))
        }
        clips = voices
        if let url = options.audio.soundtrack {
            music = try await LoopingStream(url)
        }
        musicVolume = options.audio.soundtrackVolume
        musicFadeIn = min(plan.duration / 2, max(0.3, plan.segments.first?.fadeIn ?? 0))
        musicFadeOut = min(plan.duration / 2, options.audio.fadeOutSeconds)
        ducks = options.audio.duck
    }

    /// The base grade's edits with the vibe's EQ and noise reduction layered on top.
    static func combined(_ base: AudioEdits, _ vibe: AudioEdits) -> AudioEdits {
        var edits = base
        edits.normalizeLoudness = false
        let range = AudioEdits.eqRange
        edits.bassDB = min(range.upperBound, max(range.lowerBound, base.bassDB + vibe.bassDB))
        edits.trebleDB = min(range.upperBound, max(range.lowerBound, base.trebleDB + vibe.trebleDB))
        edits.noiseReduction = max(base.noiseReduction, vibe.noiseReduction)
        return edits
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
        let start = Double(position) / Self.rate
        let end = Double(position + count) / Self.rate
        var clipBus = [Float](repeating: 0, count: count * 2)
        for voice in clips {
            let segment = voice.segment
            if segment.end <= start || segment.start >= end {
                if segment.end <= start { active[segment.index] = nil }
                continue
            }
            if active[segment.index] == nil {
                active[segment.index] = try ClipStream(clip: voice.clip, segment: segment, edits: voice.edits)
            }
            guard let stream = active[segment.index] else { continue }
            let first = max(0, Int(((segment.start - start) * Self.rate).rounded(.up)))
            let last = min(count, Int(((segment.end - start) * Self.rate).rounded()))
            guard last > first else { continue }
            let block = try stream.read(last - first)
            for frame in first..<last {
                let local = Double(position + frame) / Self.rate - segment.start
                let level = voice.gain * Self.ramp(local / voice.fadeIn) * Self.ramp((segment.duration - local) / voice.fadeOut)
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
                let time = Double(position + frame) / Self.rate
                if frame % 480 == 0 {
                    duckTarget = ducks && clips.contains { $0.segment.start <= time + 0.25 && time < $0.segment.end - 0.1 }
                        ? Self.duckGain : 1
                }
                let coefficient = duckTarget < duck ? attack : release
                duck = duckTarget + (duck - duckTarget) * coefficient
                var level = musicVolume * duck
                if musicFadeIn > 0 { level *= min(1, time / musicFadeIn) }
                if musicFadeOut > 0 { level *= min(1, max(0, (plan.duration - time) / musicFadeOut)) }
                mix[frame * 2] += Float(level) * block[frame * 2]
                mix[frame * 2 + 1] += Float(level) * block[frame * 2 + 1]
            }
        }
        limit(&mix)
        position += count
        return mix
    }

    /// Fast-attack peak limiter with a smooth release and a soft ceiling, so the mix never clips.
    private func limit(_ samples: inout [Float]) {
        let ceiling = 0.89
        let release = 1 - exp(-1 / (0.15 * Self.rate))
        for frame in 0..<(samples.count / 2) {
            let peak = Double(max(abs(samples[frame * 2]), abs(samples[frame * 2 + 1])))
            let target = peak > ceiling ? ceiling / peak : 1
            limiter = target < limiter ? target : limiter + (target - limiter) * release
            for channel in 0..<2 {
                let value = Double(samples[frame * 2 + channel]) * limiter
                let magnitude = abs(value)
                let soft = magnitude > 0.9 ? 0.9 + 0.1 * tanh((magnitude - 0.9) / 0.1) : magnitude
                samples[frame * 2 + channel] = Float(value < 0 ? -soft : soft)
            }
        }
    }

    /// Equal-power fade curve.
    private static func ramp(_ fraction: Double) -> Double {
        fraction >= 1 ? 1 : sin(.pi / 2 * max(0, fraction))
    }
}

/// Clip audio for one segment's source range, processed with its edits, positioned by presentation time.
private final class ClipStream {
    private let reader: UnifyPCMReader
    private var processor: AudioProcessor
    private var pending: [Float] = []
    private var pendingOffset = 0
    private var pendingFrame = 0
    private var cursor: Int
    private let endFrame: Int
    private var finished = false

    init(clip: UnifyClip, segment: UnifyPlan.Segment, edits: AudioEdits) throws {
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
        reader = try UnifyPCMReader(asset: clip.asset, tracks: clip.audio, rate: UnifyAudioMixer.rate, channels: 2,
                                    timeRange: range)
        processor = AudioProcessor(edits: edits, rate: UnifyAudioMixer.rate, channels: 2)
        cursor = first
        endFrame = first + count
    }

    /// The next `count` frames of processed stereo audio; silence where the source has none.
    func read(_ count: Int) throws -> [Float] {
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
        output.withUnsafeMutableBytes { data in
            var buffers = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(data.count), mData: data.baseAddress))
            withUnsafeMutablePointer(to: &buffers) {
                processor.process(UnsafeMutableAudioBufferListPointer($0), frames: count)
            }
        }
        return output
    }
}

/// The soundtrack decoded to 48 kHz stereo, restarting from the top whenever it ends.
private final class LoopingStream {
    private let asset: AVAsset
    private let tracks: [AVAssetTrack]
    private var reader: UnifyPCMReader
    private var pending: [Float] = []
    private var offset = 0

    init(_ url: URL) async throws {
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
        reader = try UnifyPCMReader(asset: asset, tracks: tracks, rate: UnifyAudioMixer.rate, channels: 2)
    }

    func read(_ count: Int) throws -> [Float] {
        var output = [Float](repeating: 0, count: count * 2)
        var filled = 0
        var restarts = 0
        while filled < count {
            if offset >= pending.count {
                if let chunk = try reader.next() {
                    pending = chunk.samples
                    offset = 0
                    continue
                }
                restarts += 1
                // A track that yields nothing twice in a row is silent; stop rather than spin.
                guard restarts <= 2 else { break }
                reader = try UnifyPCMReader(asset: asset, tracks: tracks, rate: UnifyAudioMixer.rate, channels: 2)
                continue
            }
            restarts = 0
            let copy = min((pending.count - offset) / 2, count - filled)
            for index in 0..<(copy * 2) { output[filled * 2 + index] = pending[offset + index] }
            offset += copy * 2
            filled += copy
        }
        return output
    }
}

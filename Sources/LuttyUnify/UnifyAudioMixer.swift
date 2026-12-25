@preconcurrency import AVFoundation
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime
import os

/// Mixes clip audio and the soundtrack into consecutive float32 stereo 48 kHz chunks covering the whole plan.
final class UnifyAudioMixer {
    static let rate = 48_000.0
    static let chunkFrames = 4_096
    static let duckGain = UnifyPlan.musicDuckGain

    let totalFrames: Int
    private(set) var position = 0
    private let plan: UnifyPlan
    private var clips: [ClipVoice]
    private var started = UnifyTimelineBoundary()
    private var ended = UnifyTimelineBoundary()
    private var duckStarted = UnifyTimelineBoundary()
    private var duckEnded = UnifyTimelineBoundary()
    private var active: [Int: ClipStream] = [:]
    private var music: LoopingStream?
    private let musicVolume: Double
    private let musicFadeIn: Double
    private let musicFadeOut: Double
    private let ducks: Bool
    /// Stateless speech-driven ducking curve when speech ranges are known; nil falls back to clip-presence ducking.
    private let duckEnvelope: SpeechDuckingEnvelope?
    private var duck = 1.0
    private var duckTarget = 1.0
    /// The shared look-ahead limiter on the mix bus. Mixing runs `delayLength` frames ahead of `position`
    /// so the limiter's delay never shifts audio against the picture.
    private var bus = LookAheadLimiter(rate: UnifyAudioMixer.rate, channels: 2)
    private var mixed = 0

    /// A clip segment that contributes sound, with its combined edits and loudness gain.
    private struct ClipVoice {
        let segment: UnifyPlan.Segment
        /// nil while a live mix hasn't opened the clip yet, and for a clip without sound.
        var clip: UnifyClip?
        let edits: AudioEdits
        var gain: Double
        let fadeIn: Double
        let fadeOut: Double
        var isOpen = true
    }

    init(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions,
         isolation: isolated (any Actor)? = #isolation,
         progress: (@Sendable (Double) async -> Void)?) async throws {
        self.plan = plan
        guard let totalFrames = Int(exactly: (plan.duration * Self.rate).rounded()) else {
            throw LuttyError.message("The reel plan has invalid audio timing. Plan the reel again.")
        }
        self.totalFrames = totalFrames
        let playing = plan.segments.filter { $0.playsAudio && $0.item.map(sources.indices.contains) == true }
        var voices: [ClipVoice] = []
        var count = 0
        let upcoming = OSAllocatedUnfairLock(initialState: playing[...])
        let normalizesByDefault = options.audio.normalize
        // Three at a time, because each pass may hold a minute of decoded audio.
        try await withOrderedAnalysis(limit: 3, isolation: isolation, read: {
            upcoming.withLock { $0.popFirst() }
        }, analyse: { segment -> MeasuredClip? in
            guard let item = segment.item else { return nil }
            return try await UnifyAudioMixer.measuredClip(segment, of: sources[item],
                                                          normalizes: segment.audio?.normalizeLoudness ?? normalizesByDefault,
                                                          on: MediaReaderQueue("unify.loudness"))
        }, consume: { measured in
            _ = isolation // Capturing it keeps this closure on the caller's actor.
            try Task.checkCancellation()
            defer { count += 1 }
            guard let measured else { return true }
            let segment = playing[count]
            let fades = Self.fades(of: segment, in: plan)
            voices.append(ClipVoice(segment: segment, clip: measured.clip.value, edits: measured.edits,
                                    gain: measured.gain,
                                    fadeIn: fades.fadeIn, fadeOut: fades.fadeOut))
            await progress?(Double(count + 1) / Double(playing.count + 1))
            return true
        })
        try Task.checkCancellation()
        clips = voices
        if let url = options.audio.soundtrack {
            music = try await LoopingStream(url, isolation: isolation)
        }
        musicVolume = options.audio.soundtrackVolume
        musicFadeIn = min(plan.duration / 2, max(0.3, plan.segments.first?.fadeIn ?? 0))
        musicFadeOut = min(plan.duration / 2, options.audio.fadeOutSeconds)
        ducks = options.audio.duck
        duckEnvelope = Self.makeDuckEnvelope(for: clips, ducks: ducks)
    }

    private struct MeasuredClip: Sendable {
        let clip: UncheckedBox<UnifyClip>
        let edits: AudioEdits
        let gain: Double
    }

    /// Opens a segment's clip and finds its loudness gain, or nil when the clip has no audio.
    private static func measuredClip(_ segment: UnifyPlan.Segment, of source: UnifySource, normalizes: Bool,
                                     on queue: isolated MediaReaderQueue) async throws -> MeasuredClip? {
        try Task.checkCancellation()
        let edits = combined(source.grade.audio, segment.audio ?? AudioEdits())
        let file = UnifyFileFingerprint.resolved(source.url)
        let clip = try await UnifyClip(source.url, timeline: source.grade.timeline)
        guard !clip.audio.isEmpty else { return nil }
        var gain = 1.0
        if normalizes {
            let key = file.map {
                UnifyLoudnessCache.Key(file: $0, timeline: source.grade.timeline, sourceStart: segment.sourceStart,
                                       sourceDuration: segment.sourceDuration, duration: segment.duration,
                                       edits: edits.loudnessSource)
            }
            // The file must have stayed the same while it was opened, and again while it was measured.
            func isCurrent() -> Bool { file != nil && UnifyFileFingerprint.resolved(source.url) == file }
            if let key, isCurrent(), let known = UnifyLoudnessCache.shared.gain(for: key) {
                gain = known
            } else {
                gain = try loudnessGain(clip: clip, segment: segment, edits: edits)
                if let key, isCurrent() { UnifyLoudnessCache.shared.insert(gain, for: key) }
            }
        }
        return MeasuredClip(clip: UncheckedBox(clip), edits: edits, gain: gain)
    }

    /// A mix that starts partway, for live playback. Clips open as `unopenedVoices(before:)` reaches them, so sound can
    /// start before the whole reel has been measured. From `prerollFrames` after it starts, the result matches the
    /// export's mix to within what the limiter and filters remember of the sound before that.
    init(live sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, from seconds: Double,
         isolation: isolated (any Actor)? = #isolation) async throws {
        self.plan = plan
        guard let totalFrames = Int(exactly: (plan.duration * Self.rate).rounded()) else {
            throw LuttyError.message("The reel plan has invalid audio timing. Plan the reel again.")
        }
        self.totalFrames = totalFrames
        clips = plan.segments.compactMap { segment in
            guard segment.playsAudio, let item = segment.item, sources.indices.contains(item) else { return nil }
            let fades = Self.fades(of: segment, in: plan)
            return ClipVoice(segment: segment, clip: nil,
                             edits: Self.combined(sources[item].grade.audio, segment.audio ?? AudioEdits()), gain: 1,
                             fadeIn: fades.fadeIn, fadeOut: fades.fadeOut, isOpen: false)
        }
        if let url = options.audio.soundtrack {
            music = try await LoopingStream(url, isolation: isolation)
        }
        musicVolume = options.audio.soundtrackVolume
        musicFadeIn = min(plan.duration / 2, max(0.3, plan.segments.first?.fadeIn ?? 0))
        musicFadeOut = min(plan.duration / 2, options.audio.fadeOutSeconds)
        ducks = options.audio.duck
        duckEnvelope = Self.makeDuckEnvelope(for: clips, ducks: ducks)
        // Start on one of the export's own chunks, so ducking is decided at the same moments.
        let wanted = min(max(0, Int(seconds * Self.rate)), max(0, totalFrames - 1))
        position = max(0, wanted / Self.chunkFrames * Self.chunkFrames - Self.prerollFrames)
        mixed = position
        if position > 0 {
            if duckEnvelope == nil { settleDuck() }
            try music?.skip(to: position)
        }
    }

    /// About a second, in whole chunks, for the limiter and filters to settle.
    static let prerollFrames = 12 * chunkFrames

    /// The clips a live mix must open before it reaches `frame`, in playing order.
    func unopenedVoices(before frame: Int) -> [UnifyPlan.Segment] {
        let start = Double(mixed) / Self.rate
        // The limiter reads ahead of the frame it returns.
        let end = Double(frame + bus.delayLength) / Self.rate
        return clips.compactMap { !$0.isOpen && $0.segment.end > start && $0.segment.start < end ? $0.segment : nil }
    }

    /// Give a live mix a clip, or nil when the clip turns out to have no sound.
    func openVoice(_ segment: UnifyPlan.Segment, clip: UnifyClip?, gain: Double) {
        guard let index = clips.firstIndex(where: { $0.segment.index == segment.index }) else { return }
        clips[index].clip = clip
        clips[index].gain = gain
        clips[index].isOpen = true
    }

    /// The export's fades at a shot's joins.
    private static func fades(of segment: UnifyPlan.Segment, in plan: UnifyPlan) -> (fadeIn: Double, fadeOut: Double) {
        let next = plan.segments.indices.contains(segment.index + 1) ? plan.segments[segment.index + 1] : nil
        let fadeIn = segment.overlapIn > 0 ? segment.overlapIn : max(0.03, segment.fadeIn)
        let fadeOut = (next?.overlapIn ?? 0) > 0 ? next?.overlapIn ?? 0 : max(0.03, segment.fadeOut)
        return (min(fadeIn, segment.duration / 2), min(fadeOut, segment.duration / 2))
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
        // Keep up to a minute or so of decoded audio, so later passes over a clip don't decode it again.
        let kept = frames + LookAheadLimiter.delayLength(rate: rate)
        let recording = try kept <= (24 << 20) / (2 * MemoryLayout<Float>.size)
            ? ClipRecording(ClipDecoder(clip: clip, segment: segment), frames: kept) : nil
        func measure(_ edits: AudioEdits, gain: Double?) throws -> AudioLoudnessMeter {
            let stream = try ClipStream(clip: clip, segment: segment, edits: edits, normalizedGain: gain ?? 1,
                                        limits: gain != nil, recording: recording)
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
    func next(maxFrames: Int = UnifyAudioMixer.chunkFrames) throws -> [Float]? {
        try Task.checkCancellation()
        guard position < totalFrames else {
            active.removeAll()
            music = nil
            return nil
        }
        let count = min(max(1, maxFrames), totalFrames - position)
        if mixed == position { _ = limit(try mix(bus.delayLength)) }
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
        let candidates: Range<Int>
        if plan.hasOrderedBoundaries {
            started.advance(upTo: clips.count) { clips[$0].segment.start < end }
            let previous = ended.index
            ended.advance(upTo: started.index) { clips[$0].segment.end <= start }
            for index in previous..<ended.index { active[clips[index].segment.index] = nil }
            candidates = ended.index..<started.index
        } else {
            candidates = clips.indices
        }
        for index in candidates {
            let voice = clips[index]
            let segment = voice.segment
            if segment.end <= start || segment.start >= end {
                if segment.end <= start { active[segment.index] = nil }
                continue
            }
            guard let clip = voice.clip else { continue }
            let entry = Int(((segment.start - start) * Self.rate).rounded(.up))
            let first = max(0, entry)
            let last = min(count, Int(((segment.end - start) * Self.rate).rounded()))
            if active[segment.index] == nil {
                // Only a live mix that starts partway through a shot has frames to skip.
                guard let remaining = Self.remainder(of: segment, skipping: max(0, -entry)) else { continue }
                active[segment.index] = try ClipStream(clip: clip, segment: remaining, edits: voice.edits,
                                                       normalizedGain: voice.gain, limits: true)
            }
            guard let stream = active[segment.index] else { continue }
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
            if let duckEnvelope {
                for frame in 0..<count {
                    let time = Double(mixed + frame) / Self.rate
                    var level = musicVolume * duckEnvelope.gain(at: time)
                    if musicFadeIn > 0 { level *= min(1, time / musicFadeIn) }
                    if musicFadeOut > 0 { level *= min(1, max(0, (plan.duration - time) / musicFadeOut)) }
                    if time >= plan.duration { level = 0 }
                    mix[frame * 2] += Float(level) * block[frame * 2]
                    mix[frame * 2 + 1] += Float(level) * block[frame * 2 + 1]
                }
            } else {
                let attack = exp(-1 / (0.12 * Self.rate))
                let release = exp(-1 / (0.6 * Self.rate))
                for frame in 0..<count {
                    let time = Double(mixed + frame) / Self.rate
                    if frame % Self.duckStep == 0 {
                        duckTarget = ducks && shouldDuck(at: time) ? Self.duckGain : 1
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
        }
        return mix
    }

    /// Builds a stateless speech-driven ducking envelope when at least one playing clip carries
    /// measured speech ranges; returns nil when ducking is off or speech ranges are unavailable.
    private static func makeDuckEnvelope(for clips: [ClipVoice], ducks: Bool) -> SpeechDuckingEnvelope? {
        UnifyPlan.speechDuckEnvelope(for: clips.map(\.segment), ducks: ducks)
    }

    /// Frames between decisions to duck the music.
    private static let duckStep = 480

    /// Bring the ducking of a mix that starts partway to where the export's would be. It follows the export's
    /// chunks, the first of which is the limiter's look-ahead.
    private func settleDuck() {
        guard ducks else { return }
        let attack = exp(-1 / (0.12 * Self.rate))
        let release = exp(-1 / (0.6 * Self.rate))
        var start = 0
        var count = min(bus.delayLength, mixed)
        while start < mixed {
            var frame = 0
            while frame < count {
                let length = min(Self.duckStep, count - frame)
                duckTarget = shouldDuck(at: Double(start + frame) / Self.rate) ? Self.duckGain : 1
                duck = duckTarget + (duck - duckTarget) * pow(duckTarget < duck ? attack : release, Double(length))
                frame += length
            }
            start += count
            count = min(Self.chunkFrames, mixed - start)
        }
    }

    /// What is left of a shot after its first `frames`, or nil when nothing is.
    private static func remainder(of segment: UnifyPlan.Segment, skipping frames: Int) -> UnifyPlan.Segment? {
        guard frames > 0 else { return segment }
        let seconds = Double(frames) / rate
        let length = (segment.sourceDuration ?? segment.duration) - seconds
        guard length * rate >= 1 else { return nil }
        var remaining = segment
        remaining.sourceStart = (segment.sourceStart ?? 0) + seconds
        remaining.sourceDuration = length
        return remaining
    }

    private func shouldDuck(at time: Double) -> Bool {
        guard plan.hasOrderedBoundaries else {
            return clips.contains { $0.segment.start <= time + 0.25 && time < $0.segment.end - 0.1 }
        }
        duckStarted.advance(upTo: clips.count) { clips[$0].segment.start <= time + 0.25 }
        duckEnded.advance(upTo: duckStarted.index) { clips[$0].segment.end - 0.1 <= time }
        return duckEnded.index < duckStarted.index
    }

    /// The shared look-ahead true-peak limiter (−1 dBFS), delayed by its look-ahead.
    private func limit(_ samples: [Float]) -> [Float] {
        var frames = samples.map(Double.init)
        bus.beginBlock()
        frames.withUnsafeMutableBufferPointer { frames in
            guard let data = frames.baseAddress else { return }
            bus.process(data, frames: frames.count / 2, frameStride: 2, channelStride: 1, channelCount: 2, engaged: true)
        }
        return frames.map { Float($0) }
    }

    /// Equal-power fade curve.
    private static func ramp(_ fraction: Double) -> Double {
        fraction >= 1 ? 1 : sin(.pi / 2 * max(0, fraction))
    }
}

/// Mixes a few chunks ahead of the encoder on its own queue. Use from one task at a time, and call `stop()` when done.
final class UnifyMixAhead {
    enum Next: Sendable {
        case chunk(samples: [Float], start: Int)
        case mixing
        case finished
    }

    private struct State: Sendable {
        /// Mixed chunks, then `.finished` or an error once the mix has ended.
        var ready: [Result<Next, any Error>] = []
        var isMixing = false
        var hasEnded = false
    }

    private static let depth = 8
    private let mixer: UncheckedBox<UnifyAudioMixer>
    private let queue = MediaReaderQueue("unify.mix")
    private let state = OSAllocatedUnfairLock(initialState: State())
    private var task: Task<Void, Never>?

    /// The mixer must not be used by anyone else from here on.
    init(_ mixer: UnifyAudioMixer) {
        self.mixer = UncheckedBox(mixer)
    }

    /// The next chunk, without waiting for it: `.mixing` means it is not ready yet.
    func next() throws -> Next {
        let (result, resumes) = state.withLock { state -> (Result<Next, any Error>, Bool) in
            let result: Result<Next, any Error> = state.ready.isEmpty ? .success(.mixing) : state.ready.removeFirst()
            guard !state.isMixing, !state.hasEnded, state.ready.count <= Self.depth / 2 else { return (result, false) }
            state.isMixing = true
            return (result, true)
        }
        if resumes {
            // The previous task no longer touches the mixer once `isMixing` is false.
            task = Task { [mixer, queue, state] in await Self.fill(state, from: mixer, on: queue) }
        }
        return try result.get()
    }

    /// Stop mixing, and wait until nothing of it is running.
    func stop(isolation: isolated (any Actor)? = #isolation) async {
        task?.cancel()
        _ = await task?.value
    }

    private static func fill(_ state: OSAllocatedUnfairLock<State>, from mixer: UncheckedBox<UnifyAudioMixer>,
                             on queue: isolated MediaReaderQueue) {
        var continues = true
        while continues {
            let result = Result { () throws -> Next in
                try autoreleasepool { () throws -> Next in
                    let start = mixer.value.position
                    guard let samples = try mixer.value.next() else { return .finished }
                    return .chunk(samples: samples, start: start)
                }
            }
            continues = state.withLock { state in
                state.ready.append(result)
                if case .success(.chunk) = result {} else { state.hasEnded = true }
                state.isMixing = !state.hasEnded && state.ready.count < Self.depth
                return state.isMixing
            }
        }
    }
}

/// Loudness gains of recently measured clip segments, so a draft and its export measure each clip once.
final class UnifyLoudnessCache: Sendable {
    /// Everything the gain depends on.
    struct Key: Equatable, Sendable {
        let file: UnifyFileFingerprint
        let timeline: TimelineEdits
        let sourceStart: Double?
        let sourceDuration: Double?
        let duration: Double
        let edits: AudioEdits
    }

    static let shared = UnifyLoudnessCache(limit: 256)

    private let limit: Int
    /// Least recently used first.
    private let entries = OSAllocatedUnfairLock(initialState: [(key: Key, gain: Double)]())

    init(limit: Int) {
        self.limit = limit
    }

    func gain(for key: Key) -> Double? {
        entries.withLock { entries in
            guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
            let entry = entries.remove(at: index)
            entries.append(entry)
            return entry.gain
        }
    }

    func insert(_ gain: Double, for key: Key) {
        entries.withLock { entries in
            entries.removeAll { $0.key == key }
            entries.append((key, gain))
            if entries.count > limit { entries.removeFirst() }
        }
    }
}

/// A clip's decoded audio from the start of a segment's source range, positioned by presentation time.
private final class ClipDecoder {
    private let reader: UnifyPCMStream
    private var pending: [Float] = []
    private var pendingOffset = 0
    private var pendingFrame = 0
    private var cursor: Int
    private let endFrame: Int
    private var finished = false

    init(clip: UnifyClip, segment: UnifyPlan.Segment) throws {
        let start = segment.sourceStart ?? 0
        let length = segment.sourceDuration ?? segment.duration
        let rate = UnifyAudioMixer.rate
        guard start >= 0, length > 0,
              let first = Int(exactly: (start * rate).rounded()),
              let count = Int(exactly: (length * rate).rounded()), first <= Int.max - count else {
            throw LuttyError.message("A shot in the reel has invalid timing. Plan the reel again.")
        }
        let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 48_000),
                                duration: CMTime(seconds: length + 0.05, preferredTimescale: 48_000))
        // Each track is ramped at its own cuts before the tracks are summed.
        reader = try UnifyPCMStream(asset: clip.asset, tracks: clip.audio, rate: UnifyAudioMixer.rate, channels: 2,
                                    timeRange: range, fades: clip.audioFades, levels: clip.shotLevels)
        cursor = first
        endFrame = first + count
    }

    /// The next `count` frames of stereo audio; silence where the source has none. The frames don't depend on how
    /// earlier calls divided them.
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
        return output
    }
}

/// Decoded audio kept for passes that start again from the first frame.
private final class ClipRecording {
    private let decoder: ClipDecoder
    private var samples: [Float] = []

    init(_ decoder: ClipDecoder, frames: Int) {
        self.decoder = decoder
        samples.reserveCapacity(frames * 2)
    }

    func read(_ count: Int, from frame: Int) throws -> [Float] {
        let missing = frame + count - samples.count / 2
        if missing > 0 { samples += try decoder.read(missing) }
        return Array(samples[(frame * 2)..<((frame + count) * 2)])
    }
}

/// Clip audio for one segment's source range, processed with its edits.
private final class ClipStream {
    private enum Source {
        case decoder(ClipDecoder)
        case recording(ClipRecording)
    }

    private let source: Source
    private var frame = 0
    /// nil for a neutral measuring pass, which needs the decoded samples only.
    private var processor: AudioProcessor?
    /// Output frames still owed to the limiter's look-ahead before the first source frame emerges.
    private var latency: Int

    /// `normalizedGain` applies inside the chain, ahead of denoise and the limiter, as in production export.
    /// `recording` must be of the same clip and segment.
    init(clip: UnifyClip, segment: UnifyPlan.Segment, edits: AudioEdits, normalizedGain: Double = 1,
         limits: Bool = true, recording: ClipRecording? = nil) throws {
        if let recording {
            source = .recording(recording)
        } else {
            source = .decoder(try ClipDecoder(clip: clip, segment: segment))
        }
        processor = edits.isNeutral && normalizedGain == 1 && !limits ? nil
            : AudioProcessor(edits: edits, rate: UnifyAudioMixer.rate, channels: 2,
                             normalizedGain: normalizedGain, applyLimiter: limits,
                             limitsAlways: clip.shotLevels.isActive)
        latency = processor?.latencyFrames ?? 0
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
        var output = switch source {
        case .decoder(let decoder): try decoder.read(count)
        case .recording(let recording): try recording.read(count, from: frame)
        }
        frame += count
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
}

/// The soundtrack decoded to 48 kHz stereo and repeated on its shared loop period (`UnifySoundtrackLoop`).
///
/// Each pass lasts exactly as long as the period the beat grid was planned on, whatever the decoder delivers:
/// audio that ends early is padded with silence and anything past the period is dropped. Passes start on the
/// exact multiple of the period, so later loops stay on the planned grid. Every join gets short equal-power
/// ramps on both sides, including the end of the first pass.
private final class LoopingStream {
    private let asset: AVAsset
    private let tracks: [AVAssetTrack]
    private let loop: UnifySoundtrackLoop
    private var reader: UnifyPCMStream
    private var pending: [Float] = []
    private var pendingOffset = 0
    /// Pass-relative output frame of `pending[pendingOffset]`.
    private var pendingFrame = 0
    private var finished = false
    private var pass = 0
    /// Output frames from the start of the timeline: where this pass began, where the next begins, and produced so far.
    private var passStart = 0
    private var passEnd: Int
    private var produced = 0
    /// Short equal-power ramps at each loop join so the restart never clicks.
    static let seamFrames = Int(0.01 * UnifyAudioMixer.rate)
    private static let outputRate = Int32(UnifyAudioMixer.rate)

    init(_ url: URL, isolation: isolated (any Actor)? = #isolation) async throws {
        let asset = try await MediaFormats.prepareVideoAsset(url)
        let tracks: [AVAssetTrack]
        let duration: CMTime
        do {
            tracks = try await UnifySoundTracks.played(in: asset)
            duration = try await asset.load(.duration)
        } catch {
            try Task.checkCancellation()
            throw LuttyError.message("Could not read the soundtrack \(url.lastPathComponent).")
        }
        guard !tracks.isEmpty else {
            throw LuttyError.message("The soundtrack \(url.lastPathComponent) has no audio.")
        }
        let loop: UnifySoundtrackLoop
        do {
            loop = try await UnifySoundtrackLoop(tracks: tracks, container: duration)
        } catch {
            try Task.checkCancellation()
            throw LuttyError.message("Could not read the soundtrack \(url.lastPathComponent).")
        }
        let passEnd = loop.startFrame(ofPass: 1, rate: Self.outputRate)
        guard passEnd > 0 else {
            throw LuttyError.message("The soundtrack \(url.lastPathComponent) is too short to loop.")
        }
        self.asset = asset
        self.tracks = tracks
        self.loop = loop
        self.passEnd = passEnd
        reader = try UnifyPCMStream(asset: asset, tracks: tracks, rate: UnifyAudioMixer.rate, channels: 2,
                                    timeRange: loop.range)
    }

    func read(_ count: Int) throws -> [Float] {
        var output = [Float](repeating: 0, count: count * 2)
        var filled = 0
        while filled < count {
            if produced >= passEnd { try restart() }
            let local = produced - passStart
            let room = min(count - filled, passEnd - produced)
            if pendingOffset >= pending.count {
                if !finished, let chunk = try reader.next() {
                    pending = chunk.samples
                    pendingOffset = 0
                    pendingFrame = Int((chunk.start * UnifyAudioMixer.rate).rounded())
                    continue
                }
                // The decoded audio ended before the period: silence until the next pass.
                finished = true
                filled += room
                produced += room
                continue
            }
            let available = (pending.count - pendingOffset) / 2
            if pendingFrame < local {
                let skip = min(available, local - pendingFrame)
                pendingOffset += skip * 2
                pendingFrame += skip
                continue
            }
            if pendingFrame > local {
                let gap = min(room, pendingFrame - local)
                filled += gap
                produced += gap
                continue
            }
            let copy = min(available, room)
            let length = passEnd - passStart
            for frame in 0..<copy {
                let gain = Float(Self.seamGain(at: local + frame, of: length, fadesIn: pass > 0))
                output[(filled + frame) * 2] = pending[pendingOffset + frame * 2] * gain
                output[(filled + frame) * 2 + 1] = pending[pendingOffset + frame * 2 + 1] * gain
            }
            pendingOffset += copy * 2
            pendingFrame += copy
            filled += copy
            produced += copy
        }
        return output
    }

    /// Gain of pass-relative frame `frame` in a pass of `length` frames: up from silence after a join, down to
    /// silence before the next.
    static func seamGain(at frame: Int, of length: Int, fadesIn: Bool) -> Double {
        let seam = Double(seamFrames)
        var gain = 1.0
        if fadesIn, frame < seamFrames { gain = sin(.pi / 2 * Double(frame) / seam) }
        let remaining = length - frame
        if remaining < seamFrames { gain = min(gain, sin(.pi / 2 * Double(max(0, remaining)) / seam)) }
        return gain
    }

    /// Continue from output frame `frame`, before anything has been read.
    func skip(to frame: Int) throws {
        while frame >= passEnd {
            pass += 1
            passStart = passEnd
            passEnd = max(passStart + 1, loop.startFrame(ofPass: pass + 1, rate: Self.outputRate))
        }
        produced = frame
        let start = CMTime(value: CMTimeValue(frame - passStart), timescale: Self.outputRate)
        let left = loop.range.end - start
        guard left > .zero else {
            finished = true
            return
        }
        reader = try UnifyPCMStream(asset: asset, tracks: tracks, rate: UnifyAudioMixer.rate, channels: 2,
                                    timeRange: CMTimeRange(start: start, duration: left))
    }

    private func restart() throws {
        pass += 1
        passStart = passEnd
        passEnd = max(passStart, loop.startFrame(ofPass: pass + 1, rate: Self.outputRate))
        reader = try UnifyPCMStream(asset: asset, tracks: tracks, rate: UnifyAudioMixer.rate, channels: 2,
                                    timeRange: loop.range)
        pending = []
        pendingOffset = 0
        pendingFrame = 0
        finished = false
    }
}

public extension UnifyPlan {
    /// Linear soundtrack attenuation applied while speech or clip audio ducks the music (−9.5 dB).
    static let musicDuckGain: Double = pow(10, -9.5 / 20)

    /// Builds a stateless speech-driven soundtrack ducking envelope when `ducks` is on and at least one
    /// audible segment carries measured speech ranges; returns `nil` when ducking is off or no speech
    /// ranges were measured (in which case playback falls back to clip-presence ducking).
    static func speechDuckEnvelope(for audibleSegments: [Segment], ducks: Bool) -> SpeechDuckingEnvelope? {
        guard ducks, audibleSegments.contains(where: { $0.speechRanges != nil }) else { return nil }
        var ranges: [SpeechActivityRange] = []
        for segment in audibleSegments {
            if let localRanges = segment.speechRanges {
                for range in localRanges {
                    let start = max(segment.start, segment.start + range.start)
                    let end = min(segment.end, segment.start + range.end)
                    if end > start {
                        ranges.append(SpeechActivityRange(start: start, end: end))
                    }
                }
            } else if segment.end > segment.start {
                ranges.append(SpeechActivityRange(start: segment.start, end: segment.end))
            }
        }
        return SpeechDuckingEnvelope(
            speechRanges: ranges,
            duckGain: Self.musicDuckGain,
            parameters: .default
        )
    }
}

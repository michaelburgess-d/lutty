import AVFoundation
import Foundation

/// One track's audio as it entered the per-frame chain: decoded, faded, and past the denoiser and voice unit.
///
/// An export runs the same audio through the chain many times, to measure loudness, to calibrate the encoder and to
/// write the file. The passes differ in gain, ceiling and other later settings, which nothing recorded here depends
/// on. Replaying a tape therefore gives the same samples as decoding and denoising again, bit for bit.
///
/// A tape keeps the renderer's own steps, so a replay also delivers buffers of the same sizes at the same times.
final class AudioStageTape: Sendable {
    enum Step: Sendable {
        /// Starts a run at this delivered frame.
        case start(Int64)
        /// One block of interleaved frames.
        case frames([Float])
        /// The silence that pushes out the end of a run, long enough for any chain with these stages.
        case drain([Float])
    }

    /// Everything the recorded samples depend on.
    struct Key: Equatable {
        /// Compared by identity. The key keeps the track alive, so its address cannot be reused.
        let track: AVAssetTrack
        let edit: Edit
        let sampleRate: Double
        let sourceChannels: Int
        let sourceLayout: Data?
        let topology: AudioProcessor.Topology
        /// The settings of the stages the topology has, and nil for the others.
        let noiseReduction: Double?
        let voiceMode: AudioEdits.VoiceMode?
        let voiceReplacements: [VoiceReplacement]

        enum Edit: Equatable {
            /// The track as its composition plays it. A nil range reads all of it.
            case track(range: CMTimeRange?, boundaries: AudioEditing.BoundaryPlan)
            case retimed(sampleRate: Int32, totalFrames: Int64, runs: [RetimedAudioPlan.Run],
                         voices: [RetimedAudioPlan.Voice]?, levels: ShotLevels)

            init(_ input: RetimedAudioExportInput) {
                self = .retimed(sampleRate: input.plan.sampleRate, totalFrames: input.plan.totalFrames, runs: input.plan.runs,
                                 voices: input.plan.voices, levels: input.plan.levels)
            }
        }

        init(track: AVAssetTrack, edit: Edit, edits: AudioEdits, delivery: AudioDeliveryFormat,
             engines: AudioProcessor.Engines = .automatic) {
            self.track = track
            self.edit = edit
            sampleRate = delivery.sampleRate
            sourceChannels = delivery.sourceChannels
            sourceLayout = delivery.sourceLayout
            topology = engines.topology(for: edits, channels: delivery.sourceChannels)
            noiseReduction = topology.neuralDenoise ? edits.noiseReduction : nil
            voiceMode = topology.voiceIsolation ? edits.voiceMode : nil
            voiceReplacements = edits.voiceReplacements
        }

        static func == (a: Self, b: Self) -> Bool {
            a.track === b.track && a.edit == b.edit && a.sampleRate == b.sampleRate
                && a.sourceChannels == b.sourceChannels && a.sourceLayout == b.sourceLayout && a.topology == b.topology
                && a.noiseReduction == b.noiseReduction && a.voiceMode == b.voiceMode
                && a.voiceReplacements == b.voiceReplacements
        }
    }

    let steps: [Step]
    let stages: AudioProcessorStages.Recorded
    /// Frames in every `drain`.
    let drainFrames: Int
    /// Whether a chain with a shorter latency may use the first part of a `drain`.
    let ignoresBlockDivision: Bool
    let maximumSilenceFill: Int

    fileprivate init(steps: [Step], stages: AudioProcessorStages.Recorded, drainFrames: Int, ignoresBlockDivision: Bool,
                     maximumSilenceFill: Int) {
        self.steps = steps
        self.stages = stages
        self.drainFrames = drainFrames
        self.ignoresBlockDivision = ignoresBlockDivision
        self.maximumSilenceFill = maximumSilenceFill
    }

    /// Collects a tape while a renderer processes the track. The renderer's thread is the only one that uses it.
    final class Recorder {
        private let tapes: AudioStageTapes
        private let key: Key
        private var steps: [Step] = []
        private var current: [Float] = []
        private var isDraining = false
        /// Bytes taken from the store's budget. Nil once the tape is dropped or handed over.
        private var reserved: Int? = 0

        fileprivate init(tapes: AudioStageTapes, key: Key) {
            self.tapes = tapes
            self.key = key
        }

        deinit { drop() }

        /// Gives up on the tape. The pass itself goes on.
        private func drop() {
            guard let bytes = reserved else { return }
            reserved = nil
            steps = []
            current = []
            tapes.release(bytes)
        }

        private func reserve(_ samples: Int) -> Bool {
            guard let bytes = reserved else { return false }
            let added = samples * MemoryLayout<Float>.stride
            guard tapes.reserve(added) else {
                drop()
                tapes.markTooLong(key)
                return false
            }
            reserved = bytes + added
            return true
        }

        func start(at frame: Int64) {
            if reserved != nil { steps.append(.start(frame)) }
        }

        func append(interleaved samples: UnsafeBufferPointer<Float>) {
            if reserve(samples.count) { current.append(contentsOf: samples) }
        }

        func append(planar samples: UnsafePointer<Float>, stride: Int, frames: Int, channels: Int) {
            guard reserve(frames * channels) else { return }
            current.reserveCapacity(current.count + frames * channels)
            for frame in 0..<frames {
                for channel in 0..<channels { current.append(samples[channel * stride + frame]) }
            }
        }

        func appendSilence(samples: Int) {
            if reserve(samples) { current.append(contentsOf: repeatElement(0, count: samples)) }
        }

        /// Ends one block. The blocks of a drain are kept as one.
        func endBlock() {
            guard !isDraining, reserved != nil else { return }
            steps.append(.frames(current))
            current = []
        }

        func beginDrain() { isDraining = true }

        func endDrain() {
            isDraining = false
            guard reserved != nil else { return }
            steps.append(.drain(current))
            current = []
        }

        /// Keeps the tape. Call it only after the whole track was read and rendered without an error.
        func commit(stages: AudioProcessorStages.Recorded, drainFrames: Int, ignoresBlockDivision: Bool,
                    maximumSilenceFill: Int) {
            guard let bytes = reserved else { return }
            reserved = nil
            let tape = AudioStageTape(steps: steps, stages: stages, drainFrames: drainFrames,
                                      ignoresBlockDivision: ignoresBlockDivision, maximumSilenceFill: maximumSilenceFill)
            tapes.store(tape, for: key, bytes: bytes)
        }
    }
}

/// The tapes of one export or one loudness measurement, at most one per track, within a shared byte budget.
/// Audio that does not fit is decoded for every pass instead.
final class AudioStageTapes: @unchecked Sendable {
    /// Nearly three minutes of 48 kHz stereo.
    static let defaultByteLimit = 64 * 1_024 * 1_024

    private struct State {
        var used = 0
        var tapes: [(key: AudioStageTape.Key, tape: AudioStageTape, bytes: Int)] = []
        var tooLong: [AudioStageTape.Key] = []
    }

    private let byteLimit: Int
    private let lock = NSLock()
    // Guarded by `lock`.
    private var state = State()

    init(byteLimit: Int = AudioStageTapes.defaultByteLimit) { self.byteLimit = byteLimit }

    func tape(for key: AudioStageTape.Key) -> AudioStageTape? {
        lock.withLock { state.tapes.first { $0.key == key }?.tape }
    }

    /// A recorder for `key`, or nil when this audio did not fit before. It frees the track's previous tape.
    func recorder(for key: AudioStageTape.Key) -> AudioStageTape.Recorder? {
        let isTooLong = lock.withLock {
            if let index = state.tapes.firstIndex(where: { $0.key.track === key.track }) {
                state.used -= state.tapes.remove(at: index).bytes
            }
            return state.tooLong.contains(key)
        }
        return isTooLong ? nil : AudioStageTape.Recorder(tapes: self, key: key)
    }

    fileprivate func reserve(_ bytes: Int) -> Bool {
        lock.withLock {
            guard state.used + bytes <= byteLimit else { return false }
            state.used += bytes
            return true
        }
    }

    fileprivate func release(_ bytes: Int) {
        lock.withLock { state.used -= bytes }
    }

    fileprivate func markTooLong(_ key: AudioStageTape.Key) {
        lock.withLock { state.tooLong.append(key) }
    }

    fileprivate func store(_ tape: AudioStageTape, for key: AudioStageTape.Key, bytes: Int) {
        lock.withLock { state.tapes.append((key, tape, bytes)) }
    }
}

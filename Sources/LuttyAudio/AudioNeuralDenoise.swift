import Accelerate
import AudioToolbox
import CRNNoise
import CoreAudio
import Foundation

/// Stateful, per-channel neural audio denoiser powered by vendored Xiph RNNoise.
///
/// Accepts Float PCM at any sample rate and channel count, resamples each channel
/// to 48 kHz mono 480-sample frames via a linear-phase polyphase Kaiser-windowed
/// sinc resampler (bypassed at 48 kHz), runs `rnnoise_process_frame`, optionally
/// applies a channel-linked VAD-probability gate, resamples back to the input rate,
/// and blends with a latency-aligned dry path.
/// Process consecutive buffers serially on the same instance.
public final class AudioNeuralDenoiser {
    /// Configuration for an optional channel-linked VAD-probability-based gate
    /// applied to the denoised (wet) signal.
    public struct VADGate: Equatable, Sendable {
        /// Minimum RNNoise voice-activity probability (`0...1`) required to keep the gate open.
        public var threshold: Float
        /// Linear gain applied when the gate is closed (`0` = full mute, e.g. `0.05` ≈ −26 dB).
        public var floorGain: Float
        /// Attack time constant in seconds when speech resumes.
        public var attackSeconds: Double
        /// Hold duration in seconds after speech drops below `threshold` before release starts.
        public var holdSeconds: Double
        /// Release time constant in seconds when closing the gate.
        public var releaseSeconds: Double

        public init(
            threshold: Float = 0.5,
            floorGain: Float = 0.0,
            attackSeconds: Double = 0.005,
            holdSeconds: Double = 0.08,
            releaseSeconds: Double = 0.12
        ) {
            self.threshold = min(max(threshold, 0), 1)
            self.floorGain = min(max(floorGain, 0), 1)
            self.attackSeconds = max(0, attackSeconds)
            self.holdSeconds = max(0, holdSeconds)
            self.releaseSeconds = max(0, releaseSeconds)
        }
    }

    /// Whether the packaged RNNoise model loads and validates. Without it every instance passes
    /// the input through, delayed by `latencyFrames`, and callers should use another denoiser.
    public static let isModelAvailable: Bool = {
        guard let state = rnnoise_create(nil) else { return false }
        rnnoise_destroy(state)
        return true
    }()

    public static let rnnoiseSampleRate: Double = 48_000
    public static let rnnoiseFrameSize: Int = Int(rnnoise_get_frame_size())
    /// RNNoise internal delay (1 frame lookahead `delayed_X` + 1 frame overlap-add)
    /// plus 1 frame of streaming FIFO buffering for arbitrary chunk sizes.
    private static let rnnoisePipelineLatencyFrames: Int = 3 * rnnoiseFrameSize
    private static let int16Scale: Float = 32_768.0

    public let sampleRate: Double
    public let channelCount: Int

    /// Wet/dry mix in `0...1`. At `0`, output is bit-identical to the input delayed by `latencyFrames`.
    public var amount: Float {
        didSet {
            let clamped = Self.clampUnit(amount)
            if clamped != amount { amount = clamped }
        }
    }

    /// Optional channel-linked VAD gate applied to the wet signal before wet/dry mixing.
    public var vadGate: VADGate?

    /// Exact processing latency in input-rate frames (`sampleRate`).
    public let latencyFrames: Int

    /// Exact processing latency in seconds.
    public var latencySeconds: Double { Double(latencyFrames) / sampleRate }

    /// Most recent per-channel RNNoise VAD probability (`0...1`).
    public private(set) var lastVADProbabilities: [Float]

    /// Whether this instance runs the model. False when the model failed to load.
    public var usesModel: Bool { hasModel }

    /// Maximum of `lastVADProbabilities` across all channels.
    public var lastVADProbability: Float { lastVADProbabilities.max() ?? 0 }

    private let blockSize: Int
    private let forward: PolyphaseKernel?
    private let reverse: PolyphaseKernel?
    private let channels: [ChannelState]
    private let hasModel: Bool

    private var inputFrames: Int64 = 0
    private var middleFrames: Int64 = 0
    // All channels fill the same position in their model input frames.
    private var frameIndex = 0
    private var gateGain: Float = 1
    private var gateHoldSamplesRemaining: Int = 0
    private var wasBypassed = false
    private var primingFrames = 0

    public convenience init(
        sampleRate: Double,
        channelCount: Int,
        amount: Float = 1,
        vadGate: VADGate? = nil
    ) {
        self.init(sampleRate: sampleRate, channelCount: channelCount, amount: amount, vadGate: vadGate,
                  makeModel: { _ in rnnoise_create(nil) })
    }

    /// Bundled RNNoise weights resource URL (owned by `CRNNoise` via `LuttyAudio`).
    package static var bundledWeightsURL: URL? { lutty_rnnoise_copy_weights_url().map { $0 as URL } }
    /// Bundled RNNoise licence notice resource URL (owned by `CRNNoise` via `LuttyAudio`).
    package static var bundledNoticeURL: URL? { lutty_rnnoise_copy_notice_url().map { $0 as URL } }

    /// A model state as the public initializer allocates it, for tests that inject allocation failures.
    package static func makeModel() -> OpaquePointer? { rnnoise_create(nil) }

    /// `makeModel` allocates the model state for one channel. The instance uses the model only
    /// when every channel's allocation succeeds.
    package init(sampleRate: Double, channelCount: Int, amount: Float, vadGate: VADGate?,
         makeModel: (Int) -> OpaquePointer?) {
        let rate = (1...Double(UInt32.max)).contains(sampleRate) ? sampleRate : Self.rnnoiseSampleRate
        self.sampleRate = rate
        self.channelCount = max(1, channelCount)
        self.amount = Self.clampUnit(amount)
        self.vadGate = vadGate
        lastVADProbabilities = Array(repeating: 0, count: self.channelCount)

        if rate == Self.rnnoiseSampleRate {
            forward = nil
            reverse = nil
            latencyFrames = Self.rnnoisePipelineLatencyFrames
        } else {
            let fwd = PolyphaseKernel(inRate: rate, outRate: Self.rnnoiseSampleRate)
            let rev = PolyphaseKernel(
                inRate: Self.rnnoiseSampleRate, outRate: rate,
                offset: Self.rnnoisePipelineLatencyFrames
            )
            forward = fwd
            reverse = rev
            // Leave enough input for both filters' right-hand taps. Evaluate the
            // reverse filter at this exact integer delay to align the dry path.
            let modelAndReverseDelay = Self.rnnoisePipelineLatencyFrames + rev.halfWidth + 1
            let delay = Double(fwd.halfWidth) + Double(modelAndReverseDelay) * rate / Self.rnnoiseSampleRate
            latencyFrames = Int(ceil(delay)) + 1
        }

        blockSize = Int(max(1, min(1024, 2048 * rate / Self.rnnoiseSampleRate)))
        let fwdHalf = forward?.halfWidth ?? 0
        let revHalf = reverse?.halfWidth ?? 0
        let middleBlockSize = reverse == nil ? 0 : Int(ceil(Double(blockSize) * Self.rnnoiseSampleRate / rate)) + 1
        let latency = latencyFrames
        let inputBlockSize = blockSize
        let channelStates = (0..<self.channelCount).map { channel in
            ChannelState(
                model: makeModel(channel),
                latency: latency,
                inputCapacity: fwdHalf == 0 ? 0 : 2 * fwdHalf + inputBlockSize,
                middleCapacity: revHalf == 0 ? 0 : 2 * revHalf + middleBlockSize + 4,
                middleBlockSize: middleBlockSize,
                outputBlockSize: revHalf == 0 ? 0 : inputBlockSize
            )
        }
        channels = channelStates
        hasModel = channelStates.allSatisfy { $0.model != nil }
    }

    /// Clears model history, resampling state, the dry delay and the VAD envelope.
    public func reset() {
        resetWet()
        wasBypassed = false
        primingFrames = 0
        for channel in channels { channel.dryDelay.reset() }
    }

    /// Processes planar Float PCM buffers in place.
    public func processPlanar(_ pointers: [UnsafeMutablePointer<Float>], frames: Int) {
        guard pointers.count >= channelCount else { return }
        processPCM(.planar(pointers), frames: frames)
    }

    /// Processes interleaved Float PCM in place (`frames * channelCount` samples).
    public func processInterleaved(_ data: UnsafeMutablePointer<Float>, frames: Int) {
        processPCM(.interleaved(data, stride: channelCount), frames: frames)
    }

    /// Processes a planar or interleaved Float PCM buffer list in place.
    public func process(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
        guard frames > 0, let first = buffers.first else { return }
        let stride = Int(first.mNumberChannels)
        if stride == 1 && buffers.count >= channelCount {
            for channel in 0..<channelCount {
                let buffer = buffers[channel]
                guard buffer.mNumberChannels == 1, buffer.mData != nil,
                      frames <= Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride
                else { return }
            }
            processPCM(.bufferList(buffers), frames: frames)
        } else if stride >= channelCount,
                  let data = first.mData?.assumingMemoryBound(to: Float.self),
                  frames <= Int(first.mDataByteSize) / MemoryLayout<Float>.stride / stride {
            processPCM(.interleaved(data, stride: stride), frames: frames)
        }
    }

    /// Returns a denoised copy of planar `[channel][frame]` Float PCM.
    public func processPlanar(_ input: [[Float]]) -> [[Float]] {
        guard input.count >= channelCount,
              let frames = input.prefix(channelCount).map(\.count).min(), frames > 0
        else { return input }
        var output = input
        var scratch = [Float](repeating: 0, count: min(blockSize, frames) * channelCount)
        for offset in stride(from: 0, to: frames, by: blockSize) {
            let count = min(blockSize, frames - offset)
            for channel in 0..<channelCount {
                for i in 0..<count {
                    scratch[i * channelCount + channel] = input[channel][offset + i]
                }
            }
            scratch.withUnsafeMutableBufferPointer {
                processInterleaved($0.baseAddress!, frames: count)
            }
            for channel in 0..<channelCount {
                for i in 0..<count {
                    output[channel][offset + i] = scratch[i * channelCount + channel]
                }
            }
        }
        return output
    }

    /// Returns a denoised copy of interleaved Float PCM.
    public func processInterleaved(_ input: [Float]) -> [Float] {
        let frames = input.count / channelCount
        guard frames > 0 else { return input }
        var output = input
        output.withUnsafeMutableBufferPointer {
            processInterleaved($0.baseAddress!, frames: frames)
        }
        return output
    }

    private enum PCM {
        case planar([UnsafeMutablePointer<Float>])
        case interleaved(UnsafeMutablePointer<Float>, stride: Int)
        case bufferList(UnsafeMutableAudioBufferListPointer)

        // The public entry points validate the layout before touching processor state.
        func channel(_ index: Int, offset: Int) -> (samples: UnsafeMutablePointer<Float>, stride: Int) {
            switch self {
            case .planar(let pointers):
                return (pointers[index].advanced(by: offset), 1)
            case .interleaved(let data, let stride):
                return (data.advanced(by: offset * stride + index), stride)
            case .bufferList(let buffers):
                return (buffers[index].mData!.assumingMemoryBound(to: Float.self).advanced(by: offset), 1)
            }
        }
    }

    private func processPCM(_ pcm: PCM, frames: Int) {
        guard frames > 0 else { return }
        if amount == 0 || !hasModel {
            if !wasBypassed {
                for index in channels.indices { lastVADProbabilities[index] = 0 }
                wasBypassed = true
            }
            for (index, channel) in channels.enumerated() {
                let (samples, stride) = pcm.channel(index, offset: 0)
                for i in 0..<frames {
                    let delayed = channel.dryDelay.pushPop(samples[i * stride])
                    samples[i * stride] = amount == 0 || delayed.isFinite ? delayed : 0
                }
            }
            return
        }

        if wasBypassed {
            resetWet()
            // The dry delay is already live. Use it while the wet path refills.
            primingFrames = latencyFrames
            wasBypassed = false
        }
        var offset = 0
        while offset < frames {
            let count = min(blockSize, frames - offset)
            if let forward, let reverse {
                processResampled(pcm, offset: offset, count: count, forward: forward, reverse: reverse)
            } else {
                processNative(pcm, offset: offset, count: count)
            }
            offset += count
        }
    }

    private func resetWet() {
        inputFrames = 0
        middleFrames = 0
        frameIndex = 0
        gateGain = 1
        gateHoldSamplesRemaining = 0
        for (index, channel) in channels.enumerated() {
            lastVADProbabilities[index] = 0
            if let model = channel.model {
                _ = rnnoise_init(model, nil)
            }
            for i in channel.output.indices { channel.output[i] = 0 }
            channel.forward.reset()
            channel.reverse.reset()
        }
    }

    private func processNative(_ pcm: PCM, offset: Int, count: Int) {
        var cursor = 0
        while cursor < count {
            let step = min(count - cursor, Self.rnnoiseFrameSize - frameIndex)
            let dryPrefix = min(step, primingFrames)
            for (index, channel) in channels.enumerated() {
                let (samples, stride) = pcm.channel(index, offset: offset + cursor)
                for i in 0..<step {
                    let sample = samples[i * stride]
                    let dry = channel.dryDelay.pushPop(sample)
                    channel.input[frameIndex + i] = Self.modelInput(sample)
                    samples[i * stride] = i < dryPrefix ? Self.finite(dry)
                        : blend(dry: dry, wet: channel.output[frameIndex + i])
                }
            }
            primingFrames -= dryPrefix
            advanceModel(by: step)
            cursor += step
        }
    }

    private func processResampled(
        _ pcm: PCM, offset: Int, count: Int, forward: PolyphaseKernel, reverse: PolyphaseKernel
    ) {
        let inputEnd = inputFrames + Int64(count)
        var middleEnd = middleFrames
        while forward.isAvailable(middleEnd, inputEnd: inputEnd) { middleEnd += 1 }
        let produced = Int(middleEnd - middleFrames)

        for (index, channel) in channels.enumerated() {
            let (samples, stride) = pcm.channel(index, offset: offset)
            channel.forward.reserve(count)
            for i in 0..<count {
                channel.forward.append(Self.finite(samples[i * stride]))
            }
            forward.evaluate(
                channel.forward, from: middleFrames, count: produced, into: &channel.middleScratch
            )
            channel.forward.discard(before: forward.firstTap(middleEnd))
            channel.reverse.reserve(produced)
        }

        var cursor = 0
        while cursor < produced {
            let step = min(produced - cursor, Self.rnnoiseFrameSize - frameIndex)
            for channel in channels {
                for i in 0..<step {
                    channel.reverse.append(channel.output[frameIndex + i])
                    channel.input[frameIndex + i] = Self.modelInput(channel.middleScratch[cursor + i])
                }
            }
            advanceModel(by: step)
            cursor += step
        }

        let reverseStart = inputFrames - Int64(latencyFrames)
        let dryPrefix = min(count, primingFrames)
        for (index, channel) in channels.enumerated() {
            reverse.evaluate(channel.reverse, from: reverseStart, count: count, into: &channel.wetScratch)
            let (samples, stride) = pcm.channel(index, offset: offset)
            for i in 0..<count {
                let dry = channel.dryDelay.pushPop(samples[i * stride])
                samples[i * stride] = i < dryPrefix ? Self.finite(dry)
                    : blend(dry: dry, wet: channel.wetScratch[i])
            }
            channel.reverse.discard(before: reverse.firstTap(reverseStart + Int64(count)))
        }
        primingFrames -= dryPrefix
        inputFrames = inputEnd
        middleFrames = middleEnd
    }

    private func advanceModel(by count: Int) {
        frameIndex += count
        guard frameIndex == Self.rnnoiseFrameSize else { return }
        frameIndex = 0
        var maxVAD: Float = 0
        for (index, channel) in channels.enumerated() {
            let probability = Self.clampUnit(channel.runModel())
            lastVADProbabilities[index] = probability
            maxVAD = max(maxVAD, probability)
        }
        applyGate(probability: maxVAD)
    }

    private func applyGate(probability: Float) {
        guard let gate = vadGate, gate.threshold.isFinite, gate.threshold > 0 else {
            gateGain = 1
            gateHoldSamplesRemaining = 0
            return
        }

        let attack = Self.gateCoefficient(seconds: gate.attackSeconds)
        let release = Self.gateCoefficient(seconds: gate.releaseSeconds)
        let floorGain = Self.clampUnit(gate.floorGain)
        let speechActive = probability >= min(1, gate.threshold)
        if speechActive {
            let holdSamples = (max(0, gate.holdSeconds) * Self.rnnoiseSampleRate).rounded()
            gateHoldSamplesRemaining = Int(exactly: holdSamples) ?? 0
        }

        for i in 0..<Self.rnnoiseFrameSize {
            let open = speechActive || gateHoldSamplesRemaining > 0
            if !speechActive && open { gateHoldSamplesRemaining -= 1 }
            let target: Float = open ? 1 : floorGain
            let coefficient = target > gateGain ? attack : release
            gateGain = target + coefficient * (gateGain - target)
            for channel in channels { channel.output[i] *= gateGain }
        }
    }

    @inline(__always)
    private func blend(dry: Float, wet: Float) -> Float {
        let wet = Self.finite(wet)
        if amount == 1 { return wet }
        return (1 - amount) * Self.finite(dry) + amount * wet
    }

    @inline(__always)
    private static func modelInput(_ sample: Float) -> Float {
        min(max(finite(sample), -1), 32767 / int16Scale) * int16Scale
    }

    @inline(__always)
    private static func finite(_ value: Float) -> Float {
        value.isFinite ? value : 0
    }

    private static func clampUnit(_ value: Float) -> Float {
        min(max(finite(value), 0), 1)
    }

    private static func gateCoefficient(seconds: Double) -> Float {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Float(exp(-1 / (seconds * rnnoiseSampleRate)))
    }
}

private final class ChannelState {
    let model: OpaquePointer?
    var input = [Float](repeating: 0, count: AudioNeuralDenoiser.rnnoiseFrameSize)
    // The previous model output serves as a FIFO until the next frame is ready.
    var output = [Float](repeating: 0, count: AudioNeuralDenoiser.rnnoiseFrameSize)
    var dryDelay: DelayLine
    var forward: SlidingBuffer
    var reverse: SlidingBuffer
    var middleScratch: [Float]
    var wetScratch: [Float]

    init(model: OpaquePointer?, latency: Int, inputCapacity: Int, middleCapacity: Int, middleBlockSize: Int,
         outputBlockSize: Int) {
        self.model = model
        dryDelay = DelayLine(length: latency)
        forward = SlidingBuffer(capacity: inputCapacity)
        reverse = SlidingBuffer(capacity: middleCapacity)
        middleScratch = [Float](repeating: 0, count: middleBlockSize)
        wetScratch = [Float](repeating: 0, count: outputBlockSize)
    }

    deinit { if let model { rnnoise_destroy(model) } }

    func runModel() -> Float {
        guard let model else { return 0 }
        let probability = input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                rnnoise_process_frame(model, destination.baseAddress, source.baseAddress)
            }
        }
        for i in output.indices {
            let sample = output[i] * (1.0 / 32768.0)
            output[i] = sample.isFinite ? sample : 0
        }
        return probability
    }
}

private struct DelayLine {
    private var buffer: [Float]
    private var index: Int = 0

    init(length: Int) {
        self.buffer = Array(repeating: 0, count: max(1, length))
    }

    mutating func reset() {
        for i in buffer.indices { buffer[i] = 0 }
        index = 0
    }

    @inline(__always)
    mutating func pushPop(_ input: Float) -> Float {
        let delayed = buffer[index]
        buffer[index] = input
        index += 1
        if index == buffer.count { index = 0 }
        return delayed
    }
}

// MARK: - Linear-phase polyphase Kaiser-windowed sinc resampler

private struct SlidingBuffer {
    private(set) var storage: [Float]
    private(set) var baseIndex: Int64 = 0
    private(set) var count = 0

    init(capacity: Int) {
        storage = [Float](repeating: 0, count: capacity)
    }

    mutating func reset() {
        baseIndex = 0
        count = 0
    }

    mutating func reserve(_ additional: Int) {
        let required = count + additional
        if required > storage.count {
            storage.append(contentsOf: repeatElement(0, count: required - storage.count))
        }
    }

    @inline(__always)
    mutating func append(_ sample: Float) {
        storage[count] = sample
        count += 1
    }

    mutating func discard(before index: Int64) {
        let drop = min(count, max(0, Int(index - baseIndex)))
        guard drop > 0 else { return }
        count -= drop
        baseIndex += Int64(drop)
        if count > 0 {
            let remaining = count
            storage.withUnsafeMutableBufferPointer { buffer in
                let base = buffer.baseAddress!
                memmove(base, base.advanced(by: drop), remaining * MemoryLayout<Float>.stride)
            }
        }
    }
}

private struct PolyphaseKernel {
    private static let phases = 256
    private static let baseHalfWidth = 32
    private static let kaiserBeta = 8.5

    let halfWidth: Int
    let tapCount: Int
    private let table: [Float]
    private let inRate: Double
    private let outRate: Double
    private let offset: Double

    init(inRate: Double, outRate: Double, offset: Int = 0) {
        self.inRate = inRate
        self.outRate = outRate
        self.offset = Double(offset)
        let ratio = outRate / inRate
        let rawHalf = Int(min(256, ceil(Double(Self.baseHalfWidth) / min(1, ratio))))
        // Round up to an even width to keep the reported delay stable.
        let half = (rawHalf + 1) & ~1
        self.halfWidth = half
        let taps = 2 * half
        self.tapCount = taps

        let cutoff = 0.455 * min(1.0, ratio)
        let invI0Beta = 1.0 / Self.besselI0(Self.kaiserBeta)
        var coeffs = Array(repeating: Float(0), count: (Self.phases + 1) * taps)

        for p in 0...Self.phases {
            let alpha = Double(p) / Double(Self.phases)
            var sum = 0.0
            let rowStart = p * taps
            for i in 0..<taps {
                let j = i - half + 1
                let d = alpha - Double(j)
                let u = d / Double(half)
                let value: Double
                if abs(u) >= 1.0 {
                    value = 0.0
                } else {
                    let window = Self.besselI0(Self.kaiserBeta * sqrt(1.0 - u * u)) * invI0Beta
                    let arg = 2.0 * cutoff * d
                    let sinc = abs(arg) < 1e-12 ? 1.0 : sin(.pi * arg) / (.pi * arg)
                    value = 2.0 * cutoff * sinc * window
                }
                coeffs[rowStart + i] = Float(value)
                sum += value
            }
            if abs(sum) > 1e-12 {
                let invSum = Float(1.0 / sum)
                for i in 0..<taps {
                    coeffs[rowStart + i] *= invSum
                }
            }
        }
        self.table = coeffs
    }

    private func coordinate(_ index: Int64) -> Double {
        Double(index) * inRate / outRate + offset
    }

    func firstTap(_ index: Int64) -> Int64 {
        Int64(floor(coordinate(index))) - Int64(halfWidth) + 1
    }

    func isAvailable(_ index: Int64, inputEnd: Int64) -> Bool {
        firstTap(index) + Int64(tapCount - 1) < inputEnd
    }

    /// Evaluates the window at adjacent fractional phases and interpolates.
    func evaluate(_ buffer: SlidingBuffer, from startIndex: Int64, count: Int, into output: inout [Float]) {
        buffer.storage.withUnsafeBufferPointer { samples in
            table.withUnsafeBufferPointer { coefficients in
                for i in 0..<count {
                    let position = coordinate(startIndex + Int64(i))
                    let center = floor(position)
                    let start = Int(Int64(center) - buffer.baseIndex) - halfWidth + 1
                    // Clip the window to buffered samples, treating the rest as zero.
                    let first = max(0, start)
                    let end = min(buffer.count, start + tapCount)
                    guard end > first else {
                        output[i] = 0
                        continue
                    }

                    let phase = (position - center) * Double(Self.phases)
                    let lower = min(Int(phase), Self.phases - 1)
                    let fraction = Float(phase - Double(lower))
                    let signal = samples.baseAddress! + first
                    let weights = coefficients.baseAddress! + (lower * tapCount + first - start)
                    let length = vDSP_Length(end - first)
                    var a: Float = 0
                    var b: Float = 0
                    vDSP_dotpr(signal, 1, weights, 1, &a, length)
                    vDSP_dotpr(signal, 1, weights + tapCount, 1, &b, length)
                    output[i] = a + fraction * (b - a)
                }
            }
        }
    }

    private static func besselI0(_ x: Double) -> Double {
        let halfX = 0.5 * x
        let quarterX2 = halfX * halfX
        var sum = 1.0
        var term = 1.0
        var k = 1.0
        while true {
            term *= quarterX2 / (k * k)
            sum += term
            if term <= sum * 1e-15 { break }
            k += 1
        }
        return sum
    }
}

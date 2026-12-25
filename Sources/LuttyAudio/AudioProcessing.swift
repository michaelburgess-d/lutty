import AudioToolbox
import CoreAudio
import Foundation

package struct AudioBiquad {
    package enum Shape { case highPass, lowPass, lowShelf, peak, highShelf, allPass }

    package struct Coefficients: Equatable {
        package var b0, b1, b2, a1, a2: Double

        package init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
            self.b0 = b0
            self.b1 = b1
            self.b2 = b2
            self.a1 = a1
            self.a2 = a2
        }

        package static let identity = Coefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)
        package static let zero = Coefficients(b0: 0, b1: 0, b2: 0, a1: 0, a2: 0)

        package static func make(_ shape: Shape, frequency: Double, sampleRate: Double,
                         q: Double = 0.7071067811865476, gainDB: Double = 0) -> Coefficients {
            if (shape == .peak || shape == .lowShelf || shape == .highShelf), gainDB == 0 {
                return .identity
            }
            let omega = 2 * .pi * min(frequency, sampleRate * 0.45) / sampleRate
            let c = cos(omega)
            let s = sin(omega)
            let alpha = s / (2 * q)
            let a = pow(10, gainDB / 40)
            let numerator: (Double, Double, Double)
            let denominator: (Double, Double, Double)
            switch shape {
            case .highPass:
                numerator = ((1 + c) / 2, -(1 + c), (1 + c) / 2)
                denominator = (1 + alpha, -2 * c, 1 - alpha)
            case .lowPass:
                numerator = ((1 - c) / 2, 1 - c, (1 - c) / 2)
                denominator = (1 + alpha, -2 * c, 1 - alpha)
            case .peak:
                numerator = (1 + alpha * a, -2 * c, 1 - alpha * a)
                denominator = (1 + alpha / a, -2 * c, 1 - alpha / a)
            case .lowShelf:
                let beta = 2 * alpha * sqrt(a)
                numerator = (a * ((a + 1) - (a - 1) * c + beta), 2 * a * ((a - 1) - (a + 1) * c),
                             a * ((a + 1) - (a - 1) * c - beta))
                denominator = ((a + 1) + (a - 1) * c + beta, -2 * ((a - 1) + (a + 1) * c),
                               (a + 1) + (a - 1) * c - beta)
            case .highShelf:
                let beta = 2 * alpha * sqrt(a)
                numerator = (a * ((a + 1) + (a - 1) * c + beta), -2 * a * ((a - 1) + (a + 1) * c),
                             a * ((a + 1) + (a - 1) * c - beta))
                denominator = ((a + 1) - (a - 1) * c + beta, 2 * ((a - 1) - (a + 1) * c),
                               (a + 1) - (a - 1) * c - beta)
            case .allPass:
                numerator = (1 - alpha, -2 * c, 1 + alpha)
                denominator = (1 + alpha, -2 * c, 1 - alpha)
            }
            return Coefficients(
                b0: numerator.0 / denominator.0,
                b1: numerator.1 / denominator.0,
                b2: numerator.2 / denominator.0,
                a1: denominator.1 / denominator.0,
                a2: denominator.2 / denominator.0
            )
        }
    }

    private var current: Coefficients
    private var target: Coefficients
    private var step: Coefficients = .zero
    private var rampRemaining = 0
    private var z1 = 0.0
    private var z2 = 0.0

    package init(_ shape: Shape, frequency: Double, sampleRate: Double, q: Double = 0.7071067811865476, gainDB: Double = 0) {
        let coeffs = Coefficients.make(shape, frequency: frequency, sampleRate: sampleRate, q: q, gainDB: gainDB)
        current = coeffs
        target = coeffs
    }

    package init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        let coeffs = Coefficients(b0: b0, b1: b1, b2: b2, a1: a1, a2: a2)
        current = coeffs
        target = coeffs
    }

    package init(coefficients: Coefficients) {
        current = coefficients
        target = coefficients
    }

    /// The coefficients in effect now.
    package var coefficients: Coefficients { current }

    package var isBypassed: Bool {
        rampRemaining == 0 && current == .identity && z1 == 0 && z2 == 0
    }

    package mutating func setTarget(_ next: Coefficients, rampFrames: Int) {
        guard next != target else { return }
        target = next
        guard rampFrames > 1 else {
            current = next
            rampRemaining = 0
            return
        }
        let inv = 1.0 / Double(rampFrames)
        step = Coefficients(
            b0: (next.b0 - current.b0) * inv,
            b1: (next.b1 - current.b1) * inv,
            b2: (next.b2 - current.b2) * inv,
            a1: (next.a1 - current.a1) * inv,
            a2: (next.a2 - current.a2) * inv
        )
        rampRemaining = rampFrames
    }

    package mutating func reset() {
        z1 = 0
        z2 = 0
        current = target
        rampRemaining = 0
    }

    package mutating func next(_ sample: Double) -> Double {
        if rampRemaining > 0 {
            current.b0 += step.b0
            current.b1 += step.b1
            current.b2 += step.b2
            current.a1 += step.a1
            current.a2 += step.a2
            rampRemaining -= 1
            if rampRemaining == 0 { current = target }
        }
        let output = current.b0 * sample + z1
        z1 = current.b1 * sample - current.a1 * output + z2
        z2 = current.b2 * sample - current.a2 * output
        return output
    }

    /// Filters `frames` consecutive samples in place, as `next` would one at a time.
    package mutating func process(_ samples: UnsafeMutablePointer<Double>, frames: Int) {
        var index = 0
        while index < frames, rampRemaining > 0 {
            samples[index] = next(samples[index])
            index += 1
        }
        let c = current
        var z1 = self.z1
        var z2 = self.z2
        while index < frames {
            let sample = samples[index]
            let output = c.b0 * sample + z1
            z1 = c.b1 * sample - c.a1 * output + z2
            z2 = c.b2 * sample - c.a2 * output
            samples[index] = output
            index += 1
        }
        self.z1 = z1
        self.z2 = z2
    }

    /// Complex magnitude response |H(e^(j*omega))| at the given frequency in Hz.
    package func magnitudeResponse(at frequency: Double, sampleRate: Double) -> Double {
        let omega = 2.0 * .pi * frequency / sampleRate
        let c1 = cos(omega)
        let s1 = -sin(omega)
        let c2 = cos(2.0 * omega)
        let s2 = -sin(2.0 * omega)
        let numRe = current.b0 + current.b1 * c1 + current.b2 * c2
        let numIm = current.b1 * s1 + current.b2 * s2
        let denRe = 1.0 + current.a1 * c1 + current.a2 * c2
        let denIm = current.a1 * s1 + current.a2 * s2
        let numSq = numRe * numRe + numIm * numIm
        let denSq = denRe * denRe + denIm * denIm
        return denSq > 0 ? sqrt(numSq / denSq) : 0
    }
}

/// Phase-coherent 3-band Linkwitz-Riley 4th-order (LR4) crossover for mid/center vocal shaping.
/// Splits at 200 Hz (low/voice) and 4.5 kHz (voice/high) with an all-pass phase-aligned low band
/// so unity band gains reconstruct an exact flat 0 dB response across the full spectrum.
private struct VoiceBandSplitter {
    private static let butterworthQ = 0.7071067811865476
    static let lowCutoffHz = 200.0
    static let highCutoffHz = 4_500.0

    private var lowLP1: AudioBiquad
    private var lowLP2: AudioBiquad
    private var lowHP1: AudioBiquad
    private var lowHP2: AudioBiquad
    private var lowPhaseAlign: AudioBiquad
    private var highLP1: AudioBiquad
    private var highLP2: AudioBiquad
    private var highHP1: AudioBiquad
    private var highHP2: AudioBiquad

    init(rate: Double) {
        let q = Self.butterworthQ
        lowLP1 = .init(.lowPass, frequency: Self.lowCutoffHz, sampleRate: rate, q: q)
        lowLP2 = .init(.lowPass, frequency: Self.lowCutoffHz, sampleRate: rate, q: q)
        lowHP1 = .init(.highPass, frequency: Self.lowCutoffHz, sampleRate: rate, q: q)
        lowHP2 = .init(.highPass, frequency: Self.lowCutoffHz, sampleRate: rate, q: q)
        lowPhaseAlign = .init(.allPass, frequency: Self.highCutoffHz, sampleRate: rate, q: q)
        highLP1 = .init(.lowPass, frequency: Self.highCutoffHz, sampleRate: rate, q: q)
        highLP2 = .init(.lowPass, frequency: Self.highCutoffHz, sampleRate: rate, q: q)
        highHP1 = .init(.highPass, frequency: Self.highCutoffHz, sampleRate: rate, q: q)
        highHP2 = .init(.highPass, frequency: Self.highCutoffHz, sampleRate: rate, q: q)
    }

    mutating func reset() {
        lowLP1.reset()
        lowLP2.reset()
        lowHP1.reset()
        lowHP2.reset()
        lowPhaseAlign.reset()
        highLP1.reset()
        highLP2.reset()
        highHP1.reset()
        highHP2.reset()
    }

    mutating func next(_ sample: Double, lowGain: Double, voiceGain: Double, highGain: Double, wet: Double) -> Double {
        guard wet > 1e-6 else { return sample }
        let low = lowPhaseAlign.next(lowLP2.next(lowLP1.next(sample)))
        let aboveLow = lowHP2.next(lowHP1.next(sample))
        let voice = highLP2.next(highLP1.next(aboveLow))
        let high = highHP2.next(highHP1.next(aboveLow))
        let shaped = low * lowGain + voice * voiceGain + high * highGain
        return wet >= 1.0 - 1e-6 ? shaped : sample + wet * (shaped - sample)
    }
}

/// Multi-channel linked, smoothed, adaptive-floor downward expander placed post-gain.
private struct NoiseExpander {
    private static let minFloor = pow(10.0, -72.0 / 20.0)
    private static let initFloor = pow(10.0, -60.0 / 20.0)
    private static let maxFloor = pow(10.0, -48.0 / 20.0)
    private static let maxThresholdDB = -39.0
    private static let kneeDB = 6.0

    private var rumbleHPF: [AudioBiquad]
    private let rmsCoeff: Double
    private let floorDownCoeff: Double
    private let floorUpCoeff: Double
    private let attackCoeff: Double
    private let releaseCoeff: Double
    private var rmsEnergy = 0.0
    private var noiseFloor = NoiseExpander.initFloor
    private var gain = 1.0

    init(rate: Double, channels: Int) {
        rumbleHPF = (0..<channels).map { _ in
            AudioBiquad(.highPass, frequency: 50.0, sampleRate: rate, q: 0.7071067811865476)
        }
        rmsCoeff = exp(-1.0 / (0.015 * rate))
        floorDownCoeff = exp(-1.0 / (0.050 * rate))
        floorUpCoeff = exp(-1.0 / (0.400 * rate))
        attackCoeff = exp(-1.0 / (0.005 * rate))
        releaseCoeff = exp(-1.0 / (0.150 * rate))
    }

    mutating func reset() {
        for index in rumbleHPF.indices { rumbleHPF[index].reset() }
        rmsEnergy = 0
        noiseFloor = Self.initFloor
        gain = 1
    }

    /// Processes one frame whose channels are `stride` apart.
    mutating func processFrame(_ samples: UnsafeMutablePointer<Double>, stride: Int, channelCount: Int, amount: Double) {
        guard amount > 1e-6 else {
            gain = 1.0
            return
        }
        var maxPower = 0.0
        for channel in 0..<channelCount {
            let dry = samples[channel * stride]
            let filtered = rumbleHPF[channel].next(dry)
            let value = dry + amount * (filtered - dry)
            samples[channel * stride] = value
            let p = value * value
            if p > maxPower { maxPower = p }
        }
        rmsEnergy = rmsCoeff * rmsEnergy + (1.0 - rmsCoeff) * maxPower
        let level = sqrt(rmsEnergy)

        if level < noiseFloor {
            noiseFloor = floorDownCoeff * noiseFloor + (1.0 - floorDownCoeff) * max(level, Self.minFloor)
        } else if level < Self.maxFloor {
            noiseFloor = floorUpCoeff * noiseFloor + (1.0 - floorUpCoeff) * level
        }

        let levelDB = 20.0 * log10(max(level, 1e-7))
        let floorDB = 20.0 * log10(max(noiseFloor, Self.minFloor))
        let thresholdDB = min(Self.maxThresholdDB, floorDB + 3.0 + 7.0 * amount)
        let ratio = 1.0 + 2.0 * amount
        let maxReductionDB = 18.0 * amount

        let targetGainDB: Double
        if levelDB >= thresholdDB + Self.kneeDB * 0.5 {
            targetGainDB = 0.0
        } else if levelDB <= thresholdDB - Self.kneeDB * 0.5 {
            targetGainDB = max(-maxReductionDB, (levelDB - thresholdDB) * (ratio - 1.0))
        } else {
            let below = (thresholdDB + Self.kneeDB * 0.5) - levelDB
            let raw = -(ratio - 1.0) * (below * below) / (2.0 * Self.kneeDB)
            targetGainDB = max(-maxReductionDB, raw)
        }
        let targetGain = targetGainDB == 0 ? 1 : pow(10.0, targetGainDB / 20.0)
        let coeff = targetGain > gain ? attackCoeff : releaseCoeff
        gain = coeff * gain + (1.0 - coeff) * targetGain

        for channel in 0..<channelCount {
            samples[channel * stride] *= gain
        }
    }
}

/// Stereo/multi-channel linked look-ahead true-peak limiter. Peaks are estimated with the
/// ITU-R BS.1770-4 Annex 2 4× interpolator, attack is instantaneous over a sliding window,
/// followed by a 10 ms hold, an 80 ms release and a moving-average smoother. The audio is
/// delayed by `delayLength` frames so the gain reaches its value before the peak arrives.
/// Transparent (exact 1.0 gain) whenever the signal stays below the ceiling.
///
/// The gain acts `headroomDB` below the requested ceiling. A gain ramp scales neighbouring samples
/// differently, so the interpolated peaks of the output can exceed the gain-scaled detected peak.
/// Measured on 48 kHz sines from 1 kHz to fs/4 and on full-scale noise bursts driven 6–24 dB over,
/// that excess stayed within 0.06 dB.
package struct LookAheadLimiter {
    package static let headroomDB = 0.1

    /// Linear level the gain holds detected peaks to, `headroomDB` below the requested ceiling.
    package let ceiling: Double
    package let delayLength: Int
    private let channels: Int
    private let smoothLength: Int
    private let maxWindow: Int
    private let holdSamples: Int
    private let releaseCoeff: Double

    // Delay line stored channel-interleaved: delayBuffer[slot * channels + ch]
    private var delayBuffer: [Double]
    private var delayIndex = 0

    private var detector: TruePeakDetector

    // Fixed-capacity monotonic deque for O(1) sliding window maximum (zero heap allocations)
    private let dequeCapacity: Int
    private var dequeIndices: [Int]
    private var dequeValues: [Double]
    private var dequeHead = 0
    private var dequeTail = 0
    private var sampleCounter = 0

    // Gain envelope & moving average smoother
    private var envGain = 1.0
    private var holdCounter = 0
    private var gainRing: [Double]
    private var gainIndex = 0
    private var gainSum: Double
    /// Unity gains written to `gainRing` in a row, up to `smoothLength`.
    private var unityRun: Int

    package private(set) var limitingInBlock = false

    package init(rate: Double, channels: Int, ceilingDB: Double = AudioTruePeak.defaultCeilingDB,
         lookAheadSeconds: Double = 0.0015, releaseSeconds: Double = 0.080, holdSeconds: Double = 0.010) {
        self.channels = max(1, channels)
        ceiling = pow(10.0, (ceilingDB - Self.headroomDB) / 20.0)
        smoothLength = max(1, Int((lookAheadSeconds * rate).rounded()))
        // A peak at output frame m is detected between input frames m and m + detectionDelay.
        // Every window that feeds the smoother for frame m must contain all of those detections.
        delayLength = smoothLength + TruePeakDetector.detectionDelay + 2
        maxWindow = delayLength + 1
        holdSamples = max(1, Int((holdSeconds * rate).rounded()))
        releaseCoeff = exp(-1.0 / (releaseSeconds * rate))

        delayBuffer = [Double](repeating: 0, count: delayLength * self.channels)
        detector = TruePeakDetector(channels: self.channels)

        dequeCapacity = maxWindow + 2
        dequeIndices = [Int](repeating: 0, count: dequeCapacity)
        dequeValues = [Double](repeating: 0, count: dequeCapacity)

        gainRing = [Double](repeating: 1.0, count: smoothLength)
        gainSum = Double(smoothLength)
        unityRun = smoothLength
    }

    /// The delay of any limiter at `rate` with the default look-ahead, whatever its ceiling and channels.
    package static func delayLength(rate: Double) -> Int { LookAheadLimiter(rate: rate, channels: 1).delayLength }

    package mutating func reset() {
        for i in delayBuffer.indices { delayBuffer[i] = 0 }
        delayIndex = 0
        detector.reset()
        dequeHead = 0
        dequeTail = 0
        sampleCounter = 0
        envGain = 1.0
        holdCounter = 0
        for i in gainRing.indices { gainRing[i] = 1.0 }
        gainIndex = 0
        gainSum = Double(smoothLength)
        unityRun = smoothLength
        limitingInBlock = false
    }

    package mutating func beginBlock() {
        limitingInBlock = false
    }

    package mutating func processFrame(_ samples: inout [Double], channelCount: Int, engaged: Bool) {
        samples.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            process(base, frames: 1, frameStride: 1, channelStride: 1, channelCount: channelCount, engaged: engaged)
        }
    }

    /// Limits `frames` frames in place. Sample `ch` of frame `i` is `data[i * frameStride + ch * channelStride]`.
    package mutating func process(_ data: UnsafeMutablePointer<Double>, frames: Int, frameStride: Int,
                                  channelStride: Int, channelCount: Int, engaged: Bool) {
        let count = min(channelCount, channels)
        let unitySum = Double(smoothLength)
        // Moved out for the block, so the loop checks uniqueness once rather than once per sample.
        var delay = delayBuffer
        delayBuffer = []
        defer { delayBuffer = delay }
        delay.withUnsafeMutableBufferPointer { delay in
            for index in 0..<frames {
                let samples = data + index * frameStride

                // 1. Detect the linked true peak and push the frame through the delay line. Only peaks above the
                // ceiling change the gain, so the detector may report any other as merely below it.
                let linkedPeak = detector.push(samples, stride: channelStride, count: count, measure: engaged,
                                               threshold: ceiling)
                let base = delayIndex * channels
                for ch in 0..<count {
                    let delayed = delay[base + ch]
                    delay[base + ch] = samples[ch * channelStride]
                    samples[ch * channelStride] = delayed
                }
                delayIndex += 1
                if delayIndex == delayLength { delayIndex = 0 }

                // With no peak in the window and a smoother full of exact ones, steps 2 to 4 leave the gain at 1
                // and only move their cursors.
                let isOver = linkedPeak > ceiling
                if !isOver, dequeHead == dequeTail, unityRun == smoothLength, gainSum == unitySum {
                    sampleCounter &+= 1
                    holdCounter = holdSamples
                    gainIndex += 1
                    if gainIndex == smoothLength { gainIndex = 0 }
                    continue
                }

                let smoothGain = advanceGain(linkedPeak: linkedPeak, isOver: isOver, engaged: engaged)
                if smoothGain < 0.999 { limitingInBlock = true }
                if smoothGain < 1.0 {
                    for ch in 0..<count {
                        samples[ch * channelStride] *= smoothGain
                    }
                }
            }
        }
    }

    private mutating func advanceGain(linkedPeak: Double, isOver: Bool, engaged: Bool) -> Double {
        // 2. Sliding-window maximum over `maxWindow` samples via monotonic deque. Peaks at or below the ceiling
        // never set the gain or displace a larger one, so they are not stored.
        let currentIndex = sampleCounter
        sampleCounter &+= 1
        if isOver {
            while dequeHead != dequeTail {
                let prev = (dequeTail == 0 ? dequeCapacity : dequeTail) - 1
                if dequeValues[prev] <= linkedPeak {
                    dequeTail = prev
                } else {
                    break
                }
            }
            dequeIndices[dequeTail] = currentIndex
            dequeValues[dequeTail] = linkedPeak
            dequeTail += 1
            if dequeTail == dequeCapacity { dequeTail = 0 }
        }

        let expiry = currentIndex &- maxWindow
        while dequeHead != dequeTail, (dequeIndices[dequeHead] &- expiry) <= 0 {
            dequeHead += 1
            if dequeHead == dequeCapacity { dequeHead = 0 }
        }
        let windowPeak = dequeHead != dequeTail ? dequeValues[dequeHead] : 0.0

        // 3. Instantaneous attack into hold + smooth exponential release.
        let windowGain = (engaged && windowPeak > ceiling) ? (ceiling / windowPeak) : 1.0
        if windowGain <= envGain {
            envGain = windowGain
            holdCounter = holdSamples
        } else if holdCounter > 0 {
            holdCounter -= 1
        } else {
            envGain = releaseCoeff * envGain + (1.0 - releaseCoeff) * windowGain
            if envGain > 0.9999999, windowGain == 1.0 { envGain = 1.0 }
        }

        // 4. Moving-average smoothing over `smoothLength` samples (smooth ramp, no overshoot).
        gainSum += envGain - gainRing[gainIndex]
        gainRing[gainIndex] = envGain
        unityRun = envGain == 1.0 ? min(unityRun + 1, smoothLength) : 0
        gainIndex += 1
        if gainIndex == smoothLength {
            gainIndex = 0
            var exact = 0.0
            for v in gainRing { exact += v }
            gainSum = exact
        }
        let smoothGain = gainSum / Double(smoothLength)
        return envGain == 1.0 && smoothGain > 0.9999999 ? 1.0 : smoothGain
    }
}

/// Snapshot of processed output levels captured after the full DSP chain (including limiter).
public struct AudioMeterReading: Equatable, Sendable {
    public var leftPeak: Float
    public var rightPeak: Float
    public var leftRMS: Float
    public var rightRMS: Float
    public var clipped: Bool
    public var limiting: Bool
    public var channelCount: Int
    public var timestamp: Double

    public init(leftPeak: Float = 0, rightPeak: Float = 0, leftRMS: Float = 0, rightRMS: Float = 0,
                clipped: Bool = false, limiting: Bool = false, channelCount: Int = 0, timestamp: Double = 0) {
        self.leftPeak = leftPeak
        self.rightPeak = rightPeak
        self.leftRMS = leftRMS
        self.rightRMS = rightRMS
        self.clipped = clipped
        self.limiting = limiting
        self.channelCount = channelCount
        self.timestamp = timestamp
    }
}

/// The engines behind Denoise and Voice on this Mac, for display.
public struct AudioCleanupEngines: Equatable, Sendable {
    /// RNNoise when its packaged model loads, otherwise the adaptive expander.
    public let neuralDenoise: Bool
    /// Apple Sound Isolation for mono and stereo tracks, otherwise the crossover filter.
    public let voiceIsolation: Bool

    public init(neuralDenoise: Bool, voiceIsolation: Bool) {
        self.neuralDenoise = neuralDenoise
        self.voiceIsolation = voiceIsolation
    }

    /// Probes the model and the Audio Unit. The first call loads RNNoise, so call it off the main thread.
    public static func available(channels: Int) -> Self {
        Self(neuralDenoise: AudioNeuralDenoiser.isModelAvailable,
             voiceIsolation: VoiceIsolationUnit.isAvailable(channels: channels))
    }

    public var denoiseTitle: String { neuralDenoise ? "RNNoise" : "Expander" }
    public var voiceTitle: String { voiceIsolation ? "Apple Sound Isolation" : "Voice filter" }
}

/// The voice stage's rendering contract, so tests can count renders and inject failures.
package protocol VoiceRendering: AnyObject {
    var channels: Int { get }
    var latencyFrames: Int { get }
    func reset()
    /// Renders planar `frames` from `input` into `destination`; false leaves `destination` undefined.
    func render(_ input: UnsafePointer<Float>, into destination: UnsafeMutablePointer<Float>,
                stride: Int, frames: Int) -> Bool
}

extension VoiceIsolationUnit: VoiceRendering {}

/// Latency-bearing stages and the block scratch memory of one processor. The stage set is fixed
/// when it is built, so the processor's latency never changes while it runs.
package final class AudioProcessorStages {
    package static let blockFrames = 512

    package let topology: AudioProcessor.Topology
    package let channels: Int
    package let sampleRate: Double
    package let denoiser: AudioNeuralDenoiser?
    package let voice: VoiceRendering?
    package let hasNeuralDenoise: Bool
    package let hasVoiceIsolation: Bool
    /// Frames added by the denoiser and voice unit, excluding the limiter.
    package let latencyFrames: Int
    /// Blocks the voice unit failed to render. Each one played the aligned dry signal instead.
    package private(set) var voiceFailures = 0

    /// Planar block scratch, `channels × blockFrames`.
    package let block: UnsafeMutablePointer<Float>
    /// The per-frame chain's planar scratch, laid out like `block`. It holds nothing between blocks.
    fileprivate let work: UnsafeMutablePointer<Double>
    private let isolated: UnsafeMutablePointer<Float>
    private let blockList: UnsafeMutableAudioBufferListPointer
    /// Dry path aligned with the voice unit, `channels × voiceDelayLength`.
    private let voiceDelay: UnsafeMutablePointer<Float>?
    private let voiceDelayLength: Int
    private var voiceDelayIndex = 0
    private var dryWeight: Float
    private var isolatedWeight: Float
    /// Whether the unit has been fed every frame since its last reset. Voice Off stops rendering
    /// once the ramp to dry has settled; only the dry delay keeps running.
    private var voiceRunning: Bool
    /// Frames the restarted unit still needs before its output is aligned with the dry path.
    private var voiceWarmup = 0

    package convenience init(topology: AudioProcessor.Topology, sampleRate: Double, channels: Int,
                     voiceMode: AudioEdits.VoiceMode = .off) {
        self.init(topology: topology, sampleRate: sampleRate, channels: channels, voiceMode: voiceMode,
                  makeDenoiser: { AudioNeuralDenoiser(sampleRate: $0, channelCount: $1, amount: 0) },
                  makeVoice: { VoiceIsolationUnit(sampleRate: $0, channels: $1) })
    }

    /// A denoiser joins the chain only when it runs the model on every channel; otherwise the
    /// expander stays in use and the chain has no denoiser latency.
    package init(topology: AudioProcessor.Topology, sampleRate: Double, channels: Int, voiceMode: AudioEdits.VoiceMode,
         makeDenoiser: (Double, Int) -> AudioNeuralDenoiser?, makeVoice: (Double, Int) -> VoiceRendering?) {
        self.topology = topology
        let count = max(1, channels)
        self.channels = count
        self.sampleRate = sampleRate
        denoiser = topology.neuralDenoise ? makeDenoiser(sampleRate, count).flatMap { $0.usesModel ? $0 : nil } : nil
        voice = topology.voiceIsolation ? makeVoice(sampleRate, count).flatMap { $0.channels == count ? $0 : nil } : nil
        hasNeuralDenoise = denoiser != nil
        hasVoiceIsolation = voice != nil
        let voiceLatency = voice?.latencyFrames ?? 0
        latencyFrames = (denoiser?.latencyFrames ?? 0) + voiceLatency

        let size = count * Self.blockFrames
        block = .allocate(capacity: size)
        block.initialize(repeating: 0, count: size)
        work = .allocate(capacity: size)
        work.initialize(repeating: 0, count: size)
        isolated = .allocate(capacity: size)
        isolated.initialize(repeating: 0, count: size)
        blockList = AudioBufferList.allocate(maximumBuffers: count)
        for channel in 0..<count {
            blockList[channel] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(Self.blockFrames * 4),
                                             mData: UnsafeMutableRawPointer(block + channel * Self.blockFrames))
        }
        voiceDelayLength = max(1, voiceLatency)
        if voice != nil {
            let delay = UnsafeMutablePointer<Float>.allocate(capacity: count * voiceDelayLength)
            delay.initialize(repeating: 0, count: count * voiceDelayLength)
            voiceDelay = delay
        } else {
            voiceDelay = nil
        }
        let weights = Self.voiceWeights(voiceMode)
        dryWeight = weights.dry
        isolatedWeight = weights.isolated
        voiceRunning = voiceMode != .off
    }

    /// The stages of `recorded` for a chain fed their recorded output: same latency and roles, no engines.
    package init(replaying recorded: Recorded) {
        topology = recorded.topology
        channels = recorded.channels
        sampleRate = recorded.sampleRate
        denoiser = nil
        voice = nil
        hasNeuralDenoise = recorded.hasNeuralDenoise
        hasVoiceIsolation = recorded.hasVoiceIsolation
        latencyFrames = recorded.latencyFrames
        let size = recorded.channels * Self.blockFrames
        block = .allocate(capacity: size)
        block.initialize(repeating: 0, count: size)
        work = .allocate(capacity: size)
        work.initialize(repeating: 0, count: size)
        isolated = .allocate(capacity: size)
        isolated.initialize(repeating: 0, count: size)
        blockList = AudioBufferList.allocate(maximumBuffers: recorded.channels)
        voiceDelayLength = 1
        voiceDelay = nil
        dryWeight = 1
        isolatedWeight = 0
        voiceRunning = false
    }

    /// What a chain must know about stages it does not run.
    package struct Recorded: Sendable {
        package let topology: AudioProcessor.Topology
        package let channels: Int
        package let sampleRate: Double
        package let hasNeuralDenoise: Bool
        package let hasVoiceIsolation: Bool
        package let latencyFrames: Int
    }

    package var recorded: Recorded {
        Recorded(topology: topology, channels: channels, sampleRate: sampleRate, hasNeuralDenoise: hasNeuralDenoise,
                 hasVoiceIsolation: hasVoiceIsolation, latencyFrames: latencyFrames)
    }

    deinit {
        let size = channels * Self.blockFrames
        block.deinitialize(count: size)
        block.deallocate()
        work.deinitialize(count: size)
        work.deallocate()
        isolated.deinitialize(count: size)
        isolated.deallocate()
        free(blockList.unsafeMutablePointer)
        if let voiceDelay {
            voiceDelay.deinitialize(count: channels * voiceDelayLength)
            voiceDelay.deallocate()
        }
    }

    /// Whether the stages change the signal. False for the basic chain, and for one that replays recorded output.
    package var isRendering: Bool { denoiser != nil || voice != nil }
    /// Whether the output is the same however the input is divided into calls. RNNoise at its own rate works sample
    /// by sample between whole model frames. Its resampler and the voice unit are not relied on for this.
    package var ignoresBlockDivision: Bool {
        voice == nil && (denoiser == nil || sampleRate == AudioNeuralDenoiser.rnnoiseSampleRate)
    }
    /// Whether the voice unit is currently rendering.
    package var isVoiceRunning: Bool { voice != nil && voiceRunning }

    package func reset(voiceMode: AudioEdits.VoiceMode) {
        denoiser?.reset()
        voice?.reset()
        if let voiceDelay { voiceDelay.update(repeating: 0, count: channels * voiceDelayLength) }
        voiceDelayIndex = 0
        let weights = Self.voiceWeights(voiceMode)
        dryWeight = weights.dry
        isolatedWeight = weights.isolated
        // Both paths start from silence, so a reset unit is aligned without warming up.
        voiceRunning = voiceMode != .off
        voiceWarmup = 0
    }

    /// Off passes the aligned dry signal, Isolate the unit's voice, Reduce the dry signal minus that voice.
    package static func voiceWeights(_ mode: AudioEdits.VoiceMode) -> (dry: Float, isolated: Float) {
        switch mode {
        case .off: (1, 0)
        case .isolate: (0, 1)
        case .reduce: (1, -1)
        }
    }

    /// Runs the denoiser and voice unit over the first `frames` of `block`, in place.
    package func process(frames: Int, denoise: Double, voiceMode: AudioEdits.VoiceMode, smoothing: Float) {
        guard frames > 0 else { return }
        if let denoiser {
            denoiser.amount = Float(denoise)
            for channel in 0..<channels {
                blockList[channel].mDataByteSize = UInt32(frames * MemoryLayout<Float>.size)
            }
            denoiser.process(blockList, frames: frames)
        }
        guard let voice, let voiceDelay else { return }
        let (dryTarget, isolatedTarget) = Self.voiceWeights(voiceMode)
        let settledDry = dryWeight == 1 && isolatedWeight == 0
        if voiceMode == .off, settledDry {
            voiceRunning = false
        } else if !voiceRunning {
            // Restart from silence. Its output lags the dry delay until it has seen a full latency.
            voice.reset()
            voiceRunning = true
            voiceWarmup = voice.latencyFrames
        }
        var rendered = false
        if voiceRunning {
            rendered = voice.render(block, into: isolated, stride: Self.blockFrames, frames: frames)
            if !rendered {
                // Play the aligned dry path for this block, then restart and ramp back in.
                voiceFailures += 1
                voiceRunning = false
                dryWeight = 1
                isolatedWeight = 0
            }
        }
        var dry = dryWeight
        var wet = isolatedWeight
        var index = voiceDelayIndex
        let ramps = rendered && voiceWarmup == 0
        for frame in 0..<frames {
            if ramps {
                dry += (dryTarget - dry) * smoothing
                wet += (isolatedTarget - wet) * smoothing
            }
            for channel in 0..<channels {
                let slot = channel * voiceDelayLength + index
                let delayed = voiceDelay[slot]
                let offset = channel * Self.blockFrames + frame
                voiceDelay[slot] = block[offset]
                block[offset] = rendered ? dry * delayed + wet * isolated[offset] : delayed
            }
            index += 1
            if index == voiceDelayLength { index = 0 }
        }
        voiceDelayIndex = index
        if rendered, voiceWarmup > 0 { voiceWarmup = max(0, voiceWarmup - frames) }
        // Float32 steps stall about 4e-5 short of 1, so settle within 1e-4 (−80 dB).
        dryWeight = abs(dry - dryTarget) < 1e-4 ? dryTarget : dry
        isolatedWeight = abs(wet - isolatedTarget) < 1e-4 ? isolatedTarget : wet
    }
}

/// A streaming processor shared by the player tap, loudness analysis and export.
/// Signal chain: neural Denoise (RNNoise), Voice Isolate/Reduce (Apple Sound Isolation) or the
/// mid/side voice filter, optional per-channel rumble high-pass, 5-band EQ, channel mutes, gain,
/// the expander when RNNoise is unavailable, and the look-ahead true-peak limiter.
/// All channels share one latency, reported by `latencyFrames`.
package struct AudioProcessor {
    /// Which latency-bearing stages a processor has. A playback session rebuilds when an edit
    /// needs a stage its processor lacks.
    package struct Topology: Equatable, Sendable {
        package var neuralDenoise = false
        package var voiceIsolation = false

        package init(neuralDenoise: Bool = false, voiceIsolation: Bool = false) {
            self.neuralDenoise = neuralDenoise
            self.voiceIsolation = voiceIsolation
        }

        /// Expander Denoise and filter Voice, with only the limiter's latency.
        package static let basic = Topology()

        /// The stages `edits` use on this Mac for a track with `channels`.
        package static func preferred(for edits: AudioEdits, channels: Int) -> Topology {
            Topology(neuralDenoise: edits.noiseReduction > 0 && AudioNeuralDenoiser.isModelAvailable,
                     voiceIsolation: edits.voiceMode != .off && VoiceIsolationUnit.isAvailable(channels: channels))
        }

        package func accommodates(_ edits: AudioEdits, channels: Int) -> Bool {
            let needed = Self.preferred(for: edits, channels: channels)
            return (neuralDenoise || !needed.neuralDenoise) && (voiceIsolation || !needed.voiceIsolation)
        }
    }

    /// Whether callers may use the neural stages. Tests that pin a fallback's behaviour use `.basic`.
    package enum Engines: Sendable {
        case automatic, basic

        package func topology(for edits: AudioEdits, channels: Int) -> Topology {
            self == .automatic ? .preferred(for: edits, channels: channels) : .basic
        }
    }

    private struct ChannelEQState {
        var highPass: AudioBiquad
        var bands: [AudioBiquad]

        init(edits: AudioEdits, channel: AudioEdits.EQChannel, rate: Double) {
            if let highPassHz = AudioProcessor.activeHighPassHz(in: edits) {
                highPass = AudioBiquad(coefficients: Self.highPassCoefficients(for: highPassHz, rate: rate))
            } else {
                highPass = AudioBiquad(coefficients: .identity)
            }
            bands = AudioEdits.EQBand.allCases.map { band in
                AudioBiquad(coefficients: Self.coefficients(for: band, edits: edits, channel: channel, rate: rate))
            }
        }

        mutating func update(edits: AudioEdits, channel: AudioEdits.EQChannel, rate: Double,
                             rampFrames: Int, highPassWasInactive: Bool) {
            if let highPassHz = AudioProcessor.activeHighPassHz(in: edits) {
                let next = Self.highPassCoefficients(for: highPassHz, rate: rate)
                if highPassWasInactive {
                    // Start from a clean state at the new cutoff while `currentHighPassWet` ramps 0 -> 1.
                    highPass = AudioBiquad(coefficients: next)
                } else {
                    highPass.setTarget(next, rampFrames: rampFrames)
                }
            }
            for (index, band) in AudioEdits.EQBand.allCases.enumerated() {
                let next = Self.coefficients(for: band, edits: edits, channel: channel, rate: rate)
                bands[index].setTarget(next, rampFrames: rampFrames)
            }
        }

        mutating func reset(highPassActive: Bool) {
            if highPassActive {
                highPass.reset()
            } else {
                highPass = AudioBiquad(coefficients: .identity)
            }
            for index in bands.indices { bands[index].reset() }
        }

        mutating func next(_ sample: Double, highPassWet: Double) -> Double {
            var value = sample
            if highPassWet > 1e-6 {
                let filtered = highPass.next(value)
                value = highPassWet >= 1.0 - 1e-6 ? filtered : value + highPassWet * (filtered - value)
            }
            for index in bands.indices where !bands[index].isBypassed {
                value = bands[index].next(value)
            }
            return value
        }

        /// `next` over a column, for a block whose `highPassWet` has settled at 0 or 1.
        mutating func process(_ samples: UnsafeMutablePointer<Double>, frames: Int, highPassWet: Double) {
            if highPassWet > 1e-6 { highPass.process(samples, frames: frames) }
            // A bypassed band stays bypassed until its target changes, which only happens between blocks.
            guard bands.contains(where: { !$0.isBypassed }) else { return }
            bands.withUnsafeMutableBufferPointer { bands in
                for frame in 0..<frames {
                    var value = samples[frame]
                    for index in bands.indices where !bands[index].isBypassed {
                        value = bands[index].next(value)
                    }
                    samples[frame] = value
                }
            }
        }

        private static func highPassCoefficients(for frequencyHz: Double, rate: Double) -> AudioBiquad.Coefficients {
            AudioBiquad.Coefficients.make(.highPass, frequency: frequencyHz, sampleRate: rate)
        }

        private static func coefficients(for band: AudioEdits.EQBand, edits: AudioEdits,
                                         channel: AudioEdits.EQChannel, rate: Double) -> AudioBiquad.Coefficients {
            let gain = edits.eqGain(for: band, channel: channel)
            guard gain != 0 else { return .identity }
            let shape: AudioBiquad.Shape = switch band {
            case .bass: .lowShelf
            case .treble: .highShelf
            case .lowMid, .mid, .highMid: .peak
            }
            return AudioBiquad.Coefficients.make(shape, frequency: band.frequencyHz, sampleRate: rate, gainDB: gain)
        }
    }

    private struct VoiceGains: Equatable {
        var low: Double
        var voice: Double
        var high: Double
        var side: Double
        var wet: Double

        static func forMode(_ mode: AudioEdits.VoiceMode) -> VoiceGains {
            switch mode {
            case .off:
                VoiceGains(low: 1.0, voice: 1.0, high: 1.0, side: 1.0, wet: 0.0)
            case .isolate:
                VoiceGains(low: 0.35, voice: 1.35, high: 0.65, side: 0.22, wet: 1.0)
            case .reduce:
                VoiceGains(low: 1.0, voice: 0.25, high: 0.95, side: 1.12, wet: 1.0)
            }
        }
    }

    private let rate: Double
    private let channelCount: Int
    private let leftIndex: Int?
    private let rightIndex: Int?
    private let centerIndex: Int?
    private let paramSmoothCoeff: Double
    private let muteSmoothCoeff: Double
    private let eqRampFrames: Int
    private let stages: AudioProcessorStages

    private var edits: AudioEdits
    private var normalizedGain: Double
    private var limiterTransitionFrames = 0
    /// Holds every frame to the ceiling, for final output whose timeline can raise peaks on its own,
    /// such as an equal-power crossfade. Otherwise the limiter engages only while edits change the level.
    private var limitsAlways: Bool

    // Smoothed linear parameters
    private var currentGain: Double
    private var targetGain: Double
    private var currentNoise: Double
    private var targetNoise: Double
    private var currentVoice: VoiceGains
    private var targetVoice: VoiceGains
    private var currentHighPassWet: Double
    private var targetHighPassWet: Double
    private var currentMutes: [Double]
    private var targetMutes: [Double]

    private var channels: [ChannelEQState]
    private var sideLowPhase: AudioBiquad
    private var sideHighPhase: AudioBiquad
    private var midVoice: VoiceBandSplitter
    private var centerVoice: VoiceBandSplitter?
    private var denoiser: NoiseExpander
    private var limiter: LookAheadLimiter?

    package var isLimiting: Bool { limiter?.limitingInBlock ?? false }
    /// Total delay of the chain: denoiser, voice unit and limiter look-ahead.
    package var latencyFrames: Int { stages.latencyFrames + (limiter?.delayLength ?? 0) }
    package var topology: Topology { stages.topology }
    package var outputChannelCount: Int { channelCount }
    package var usesNeuralDenoise: Bool { stages.hasNeuralDenoise }
    package var usesVoiceIsolation: Bool { stages.hasVoiceIsolation }
    /// Whether Apple Sound Isolation is rendering. It stops once Voice Off has ramped to the dry path.
    package var isVoiceRendering: Bool { stages.isVoiceRunning }
    /// Blocks where the voice unit failed and the aligned dry signal played instead.
    package var voiceFailures: Int { stages.voiceFailures }

    /// `stages` defaults to the basic chain. Pass stages built for the same rate and channel count
    /// to use RNNoise and Apple Sound Isolation.
    package init(edits: AudioEdits, rate: Double, channels: Int, normalizedGain: Double = 1,
         applyLimiter: Bool = true, limitsAlways: Bool = false, channelLabels: [AudioChannelLabel]? = nil,
         ceilingDB: Double = AudioTruePeak.defaultCeilingDB, stages: AudioProcessorStages? = nil) {
        self.rate = rate
        self.limitsAlways = applyLimiter && limitsAlways
        let count = max(1, channels)
        self.channelCount = count
        let labels = channelLabels.flatMap { $0.count == count ? $0 : nil }
        let assumesStereoOrder = count == 2 || (count > 2 && labels == nil)
        let left = count == 1 ? nil
            : labels?.firstIndex(of: kAudioChannelLabel_Left) ?? (assumesStereoOrder ? 0 : nil)
        let right = count == 1 ? nil
            : labels?.firstIndex(of: kAudioChannelLabel_Right) ?? (assumesStereoOrder ? 1 : nil)
        let center = labels == nil ? ([3, 5, 6].contains(count) ? 2 : nil)
            : labels?.firstIndex(of: kAudioChannelLabel_Center)
        leftIndex = left
        rightIndex = right
        centerIndex = center
        self.edits = edits
        self.normalizedGain = normalizedGain
        let matching = stages.flatMap { $0.channels == count && $0.sampleRate == rate ? $0 : nil }
        self.stages = matching ?? AudioProcessorStages(topology: .basic, sampleRate: rate, channels: count)

        paramSmoothCoeff = exp(-1.0 / (0.025 * rate))
        muteSmoothCoeff = exp(-1.0 / (0.015 * rate))
        eqRampFrames = max(1, Int((0.025 * rate).rounded()))

        let initialGain = pow(10.0, edits.gainDB / 20.0) * normalizedGain
        currentGain = initialGain
        targetGain = initialGain
        currentNoise = edits.noiseReduction
        targetNoise = edits.noiseReduction
        // With the voice unit, the filter path stays neutral.
        let initialVoice = VoiceGains.forMode(self.stages.hasVoiceIsolation ? .off : edits.voiceMode)
        currentVoice = initialVoice
        targetVoice = initialVoice
        let initialHighPassWet = Self.activeHighPassHz(in: edits) != nil ? 1.0 : 0.0
        currentHighPassWet = initialHighPassWet
        targetHighPassWet = initialHighPassWet

        currentMutes = (0..<count).map { index in
            Self.muteTarget(edits: edits, channel: Self.eqChannel(for: index, left: left, right: right, mono: count == 1),
                            mono: count == 1)
        }
        targetMutes = currentMutes.map { $0 }

        self.channels = (0..<count).map { index in
            ChannelEQState(edits: edits, channel: Self.eqChannel(for: index, left: left, right: right, mono: count == 1),
                           rate: rate)
        }
        sideLowPhase = AudioBiquad(.allPass, frequency: VoiceBandSplitter.lowCutoffHz, sampleRate: rate)
        sideHighPhase = AudioBiquad(.allPass, frequency: VoiceBandSplitter.highCutoffHz, sampleRate: rate)
        midVoice = VoiceBandSplitter(rate: rate)
        centerVoice = count > 1 && center != nil ? VoiceBandSplitter(rate: rate) : nil
        denoiser = NoiseExpander(rate: rate, channels: count)
        limiter = applyLimiter ? LookAheadLimiter(rate: rate, channels: count, ceilingDB: ceilingDB) : nil
        self.stages.reset(voiceMode: edits.voiceMode)
    }

    /// Builds the stages `engines` allow for `edits`.
    package init(edits: AudioEdits, rate: Double, channels: Int, normalizedGain: Double = 1,
         applyLimiter: Bool = true, limitsAlways: Bool = false, channelLabels: [AudioChannelLabel]? = nil,
         ceilingDB: Double = AudioTruePeak.defaultCeilingDB, engines: Engines) {
        let count = max(1, channels)
        let stages = AudioProcessorStages(topology: engines.topology(for: edits, channels: count),
                                          sampleRate: rate, channels: count, voiceMode: edits.voiceMode)
        self.init(edits: edits, rate: rate, channels: count, normalizedGain: normalizedGain,
                  applyLimiter: applyLimiter, limitsAlways: limitsAlways, channelLabels: channelLabels,
                  ceilingDB: ceilingDB, stages: stages)
    }

    /// Smoothly updates parameters on the existing processor without resetting filter or envelope state.
    package mutating func update(edits newEdits: AudioEdits, normalizedGain newNormalizedGain: Double = 1,
                                 limitsAlways newLimitsAlways: Bool? = nil) {
        let newLimitsAlways = newLimitsAlways.map { $0 && limiter != nil } ?? limitsAlways
        if edits.hasProcessorEdits || normalizedGain != 1 || (limitsAlways && !newLimitsAlways) {
            // Keep detecting peaks while the filters and gains ramp back to neutral.
            limiterTransitionFrames = Int((0.4 * rate).rounded())
        }
        limitsAlways = newLimitsAlways
        edits = newEdits
        normalizedGain = newNormalizedGain
        targetGain = pow(10.0, newEdits.gainDB / 20.0) * newNormalizedGain
        targetNoise = newEdits.noiseReduction
        targetVoice = VoiceGains.forMode(stages.hasVoiceIsolation ? .off : newEdits.voiceMode)
        let highPassWasInactive = currentHighPassWet <= 1e-6
        targetHighPassWet = Self.activeHighPassHz(in: newEdits) != nil ? 1.0 : 0.0
        for index in 0..<channelCount {
            let channel = Self.eqChannel(for: index, left: leftIndex, right: rightIndex, mono: channelCount == 1)
            targetMutes[index] = Self.muteTarget(edits: newEdits, channel: channel, mono: channelCount == 1)
            channels[index].update(edits: newEdits, channel: channel, rate: rate,
                                   rampFrames: eqRampFrames, highPassWasInactive: highPassWasInactive)
        }
    }

    package mutating func reset() {
        let highPassActive = targetHighPassWet > 0
        for index in channels.indices { channels[index].reset(highPassActive: highPassActive) }
        sideLowPhase.reset()
        sideHighPhase.reset()
        midVoice.reset()
        centerVoice?.reset()
        denoiser.reset()
        limiter?.reset()
        stages.reset(voiceMode: edits.voiceMode)
        limiterTransitionFrames = 0
        currentGain = targetGain
        currentNoise = targetNoise
        currentVoice = targetVoice
        currentHighPassWet = targetHighPassWet
        for index in currentMutes.indices { currentMutes[index] = targetMutes[index] }
    }

    package mutating func process(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
        _ = processAndMeasure(buffers, frames: frames, measure: false)
    }

    /// The planar output of the block stages, `AudioProcessorStages.blockFrames` apart per channel, and its frames.
    package typealias StageTap = (UnsafePointer<Float>, Int) -> Void

    /// The stages this chain runs, for a later chain that replays what `tap` received.
    package var recordedStages: AudioProcessorStages.Recorded { stages.recorded }
    package var ignoresBlockDivision: Bool { stages.ignoresBlockDivision }
    package var rendersStages: Bool { stages.isRendering }

    /// `process`, handing the block stages' output to `tap` before the rest of the chain. A chain that renders no
    /// stages never calls it.
    package mutating func process(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int, tap: @escaping StageTap) {
        _ = processAndMeasure(buffers, frames: frames, measure: false, tap: tap)
    }

    /// Feeds silence to the block stages alone. Nothing reaches the rest of the chain, so only a chain that is about
    /// to reset or end may call it.
    package mutating func flushStages(frames: Int, tap: StageTap) {
        guard stages.isRendering else { return }
        var remaining = frames
        while remaining > 0 {
            let count = min(AudioProcessorStages.blockFrames, remaining)
            for channel in 0..<channelCount {
                (stages.block + channel * AudioProcessorStages.blockFrames).update(repeating: 0, count: count)
            }
            stages.process(frames: count, denoise: currentNoise, voiceMode: edits.voiceMode,
                           smoothing: Float(1 - paramSmoothCoeff))
            tap(stages.block, count)
            remaining -= count
        }
    }

    package mutating func processWithMeter(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int,
                                   timestamp: Double) -> AudioMeterReading {
        var reading = processAndMeasure(buffers, frames: frames, measure: true)
        reading.timestamp = timestamp
        return reading
    }

    private mutating func processAndMeasure(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int,
                                            measure: Bool, tap: StageTap? = nil) -> AudioMeterReading {
        guard frames > 0, let first = buffers.first,
              let firstData = first.mData?.assumingMemoryBound(to: Float.self) else {
            return AudioMeterReading(channelCount: channelCount)
        }
        let stride = Int(first.mNumberChannels)
        guard stride > 0, frames <= Int(first.mDataByteSize) / (stride * MemoryLayout<Float>.size) else {
            return AudioMeterReading(channelCount: channelCount)
        }

        limiter?.beginBlock()
        let limiterEngaged = limitsAlways || edits.hasProcessorEdits || normalizedGain != 1 || limiterTransitionFrames > 0
        limiterTransitionFrames = max(0, limiterTransitionFrames - frames)

        var leftPeak: Float = 0
        var rightPeak: Float = 0
        var leftSumSq = 0.0
        var rightSumSq = 0.0
        var clipped = false

        // Non-interleaved (planar) layout uses one Float buffer per channel; otherwise buffers[0] is interleaved.
        let planar = stride == 1 && buffers.count >= 2
        let activeChannels = min(channelCount, planar ? buffers.count : stride)
        let blockFrames = AudioProcessorStages.blockFrames
        let block = stages.block
        let work = stages.work
        let runsStages = stages.isRendering
        let stageSmoothing = Float(1 - paramSmoothCoeff)

        var offset = 0
        while offset < frames {
            let count = min(blockFrames, frames - offset)
            // 1. Gather the block into planar scratch; missing or non-finite samples become silence.
            for ch in 0..<channelCount {
                if runsStages {
                    Self.gather(buffers, planar: planar, interleaved: firstData, stride: stride, offset: offset,
                                frames: count, channel: ch < activeChannels ? ch : nil, into: block + ch * blockFrames)
                } else {
                    Self.gather(buffers, planar: planar, interleaved: firstData, stride: stride, offset: offset,
                                frames: count, channel: ch < activeChannels ? ch : nil, into: work + ch * blockFrames)
                }
            }
            if runsStages {
                // 2. Block stages: RNNoise, then Apple Sound Isolation. Both keep a fixed latency.
                stages.process(frames: count, denoise: currentNoise, voiceMode: edits.voiceMode,
                               smoothing: stageSmoothing)
                tap?(block, count)
                for ch in 0..<channelCount {
                    let source = block + ch * blockFrames
                    let destination = work + ch * blockFrames
                    for i in 0..<count { destination[i] = Double(source[i]) }
                }
            }

            // 3. Per-frame chain and output.
            processChain(work, frames: count, activeChannels: activeChannels, limiterEngaged: limiterEngaged)
            for ch in 0..<activeChannels {
                let source = work + ch * blockFrames
                if planar {
                    guard let pointer = buffers[ch].mData?.assumingMemoryBound(to: Float.self) else { continue }
                    let end = min(offset + count, Int(buffers[ch].mDataByteSize) / MemoryLayout<Float>.size)
                    for frame in offset..<max(offset, end) { pointer[frame] = Float(source[frame - offset]) }
                } else {
                    var destination = firstData + offset * stride + ch
                    for i in 0..<count {
                        destination.pointee = Float(source[i])
                        destination += stride
                    }
                }
            }
            if measure {
                for i in 0..<count {
                    accumulateMeter(work + i, activeChannels: activeChannels, leftPeak: &leftPeak, rightPeak: &rightPeak,
                                    leftSumSq: &leftSumSq, rightSumSq: &rightSumSq, clipped: &clipped)
                }
            }
            offset += count
        }

        let invFrames = 1.0 / Double(frames)
        return AudioMeterReading(
            leftPeak: leftPeak,
            rightPeak: channelCount == 1 ? leftPeak : rightPeak,
            leftRMS: Float(sqrt(leftSumSq * invFrames)),
            rightRMS: Float(sqrt((channelCount == 1 ? leftSumSq : rightSumSq) * invFrames)),
            clipped: clipped,
            limiting: isLimiting,
            channelCount: channelCount
        )
    }

    /// Runs the double-precision chain over a planar block, `AudioProcessorStages.blockFrames` apart per channel.
    private mutating func processChain(_ work: UnsafeMutablePointer<Double>, frames: Int, activeChannels: Int,
                                       limiterEngaged: Bool) {
        let stride = AudioProcessorStages.blockFrames
        // 4. Post-gain linked adaptive-floor downward expander, the Denoise fallback without RNNoise.
        let runsExpander = !stages.hasNeuralDenoise
        if isSettled(activeChannels: activeChannels) {
            // Every parameter holds its target for the whole block, so each stage can run over it in turn.
            for i in 0..<frames { shapeVoice(work + i, activeChannels: activeChannels) }
            for ch in 0..<activeChannels {
                let column = work + ch * stride
                channels[ch].process(column, frames: frames, highPassWet: currentHighPassWet)
                let mute = currentMutes[ch]
                let gain = currentGain
                for i in 0..<frames { column[i] = column[i] * mute * gain }
            }
            if runsExpander, currentNoise > 1e-6 {
                for i in 0..<frames {
                    denoiser.processFrame(work + i, stride: stride, channelCount: activeChannels, amount: currentNoise)
                }
            }
        } else {
            for i in 0..<frames {
                let frame = work + i
                advanceParameters(activeChannels: activeChannels)
                shapeVoice(frame, activeChannels: activeChannels)
                for ch in 0..<activeChannels {
                    frame[ch * stride] = channels[ch].next(frame[ch * stride], highPassWet: currentHighPassWet)
                        * currentMutes[ch] * currentGain
                }
                if runsExpander, currentNoise > 1e-6 {
                    denoiser.processFrame(frame, stride: stride, channelCount: activeChannels, amount: currentNoise)
                }
            }
        }

        // 5. Look-ahead true-peak limiter.
        limiter?.process(work, frames: frames, frameStride: 1, channelStride: stride, channelCount: activeChannels,
                         engaged: limiterEngaged)
    }

    private func isSettled(activeChannels: Int) -> Bool {
        currentGain == targetGain && currentNoise == targetNoise && currentVoice == targetVoice
            && currentHighPassWet == targetHighPassWet
            && (0..<activeChannels).allSatisfy { currentMutes[$0] == targetMutes[$0] }
    }

    /// 1. Advance smooth scalar ramps.
    private mutating func advanceParameters(activeChannels: Int) {
        currentGain = smooth(currentGain, toward: targetGain, coeff: paramSmoothCoeff)
        currentNoise = smooth(currentNoise, toward: targetNoise, coeff: paramSmoothCoeff)
        currentVoice.low = smooth(currentVoice.low, toward: targetVoice.low, coeff: paramSmoothCoeff)
        currentVoice.voice = smooth(currentVoice.voice, toward: targetVoice.voice, coeff: paramSmoothCoeff)
        currentVoice.high = smooth(currentVoice.high, toward: targetVoice.high, coeff: paramSmoothCoeff)
        currentVoice.side = smooth(currentVoice.side, toward: targetVoice.side, coeff: paramSmoothCoeff)
        currentVoice.wet = smooth(currentVoice.wet, toward: targetVoice.wet, coeff: paramSmoothCoeff)
        currentHighPassWet = smooth(currentHighPassWet, toward: targetHighPassWet, coeff: paramSmoothCoeff)
        for ch in 0..<activeChannels {
            currentMutes[ch] = smooth(currentMutes[ch], toward: targetMutes[ch], coeff: muteSmoothCoeff)
        }
    }

    /// 2. Mid/Side phase-coherent voice filter, used when Apple Sound Isolation is not in the chain.
    private mutating func shapeVoice(_ frame: UnsafeMutablePointer<Double>, activeChannels: Int) {
        let stride = AudioProcessorStages.blockFrames
        if let leftIndex, let rightIndex, leftIndex < activeChannels, rightIndex < activeChannels {
            let l = frame[leftIndex * stride]
            let r = frame[rightIndex * stride]
            let mid = (l + r) * 0.5
            let side = (l - r) * 0.5
            let shapedMid = midVoice.next(mid, lowGain: currentVoice.low, voiceGain: currentVoice.voice,
                                          highGain: currentVoice.high, wet: currentVoice.wet)
            var shapedSide = side
            if currentVoice.wet > 1e-6 {
                let aligned = sideHighPhase.next(sideLowPhase.next(side))
                shapedSide = side + currentVoice.wet * (aligned - side)
            }
            shapedSide *= currentVoice.side
            frame[leftIndex * stride] = shapedMid + shapedSide
            frame[rightIndex * stride] = shapedMid - shapedSide
        }
        if let centerIndex, centerIndex < activeChannels, let center = centerVoice?.next(
            frame[centerIndex * stride], lowGain: currentVoice.low, voiceGain: currentVoice.voice,
            highGain: currentVoice.high, wet: currentVoice.wet
        ) {
            frame[centerIndex * stride] = center
        } else if channelCount == 1 {
            frame[0] = midVoice.next(frame[0], lowGain: currentVoice.low, voiceGain: currentVoice.voice,
                                     highGain: currentVoice.high, wet: currentVoice.wet)
        }
    }

    private func accumulateMeter(_ frame: UnsafePointer<Double>, activeChannels: Int, leftPeak: inout Float, rightPeak: inout Float,
                                 leftSumSq: inout Double, rightSumSq: inout Double, clipped: inout Bool) {
        let left = leftIndex ?? 0
        let stride = AudioProcessorStages.blockFrames
        let l = left < activeChannels ? frame[left * stride] : 0
        let al = Float(abs(l))
        if al > leftPeak { leftPeak = al }
        leftSumSq += l * l
        if al >= 0.999 { clipped = true }
        let right = rightIndex ?? 1
        if right < activeChannels {
            let r = frame[right * stride]
            let ar = Float(abs(r))
            if ar > rightPeak { rightPeak = ar }
            rightSumSq += r * r
        }
        if !clipped {
            clipped = (0..<activeChannels).contains { abs(frame[$0 * stride]) >= 1 }
        }
    }

    /// Copies `frames` samples of one channel; missing or non-finite samples read as silence, and so does a nil channel.
    @inline(__always)
    private static func gather<Sample: BinaryFloatingPoint>(
        _ buffers: UnsafeMutableAudioBufferListPointer, planar: Bool, interleaved: UnsafeMutablePointer<Float>,
        stride: Int, offset: Int, frames: Int, channel: Int?, into destination: UnsafeMutablePointer<Sample>
    ) {
        var source: UnsafeMutablePointer<Float>?
        var step = 1
        var available = frames
        if let channel {
            if planar {
                source = buffers[channel].mData?.assumingMemoryBound(to: Float.self)
                available = min(frames, max(0, Int(buffers[channel].mDataByteSize) / MemoryLayout<Float>.size - offset))
            } else {
                source = interleaved + channel
                step = stride
            }
        }
        guard let source else {
            destination.update(repeating: 0, count: frames)
            return
        }
        let first = source + offset * step
        for i in 0..<available {
            let value = first[i * step]
            destination[i] = value.isFinite ? Sample(value) : 0
        }
        for i in available..<frames { destination[i] = 0 }
    }

    private func smooth(_ current: Double, toward target: Double, coeff: Double) -> Double {
        if current == target { return target }
        let next = coeff * current + (1.0 - coeff) * target
        return abs(next - target) < 1e-7 ? target : next
    }

    /// Clamps a positive finite `highPassHz` to `AudioEdits.highPassRangeHz`; non-positive or non-finite
    /// values behave as inactive so invalid edits cannot destabilise the biquad.
    private static func activeHighPassHz(in edits: AudioEdits) -> Double? {
        guard let hz = edits.highPassHz, hz.isFinite, hz > 0 else { return nil }
        return min(AudioEdits.highPassRangeHz.upperBound, max(AudioEdits.highPassRangeHz.lowerBound, hz))
    }

    /// The EQ settings a channel follows. A mono track follows Left, as the inspector edits it: Left
    /// inherits every shared band and adds the inspector's own overrides. Mutes treat mono separately.
    private static func eqChannel(for index: Int, left: Int?, right: Int?, mono: Bool) -> AudioEdits.EQChannel {
        if mono { return .left }
        if index == left { return .left }
        if index == right { return .right }
        return .both
    }

    private static func muteTarget(edits: AudioEdits, channel: AudioEdits.EQChannel, mono: Bool) -> Double {
        if edits.silencesTrack { return 0 }
        if mono { return edits.leftMuted || edits.rightMuted ? 0 : 1 }
        if channel == .left, edits.leftMuted { return 0 }
        if channel == .right, edits.rightMuted { return 0 }
        return 1
    }
}

import AudioToolbox
import Foundation
@testable import LuttyAudio

/// The audio chain as it was before its block versions: one frame at a time, with the full true-peak filter on every
/// frame. Kept as the reference its replacements must match bit for bit. Do not optimise it.
enum AudioKernelReference {
    struct TruePeakDetector {
        static let taps = 12
        static let detectionDelay = 6

        private static let coefficients: [Double] = [
            0.0017089843750, 0.0109863281250, -0.0196533203125, 0.0332031250000, -0.0594482421875, 0.1373291015625,
            0.9721679687500, -0.1022949218750, 0.0476074218750, -0.0266113281250, 0.0148925781250, -0.0083007812500,
            -0.0291748046875, 0.0292968750000, -0.0517578125000, 0.0891113281250, -0.1665039062500, 0.4650878906250,
            0.7797851562500, -0.2003173828125, 0.1015625000000, -0.0582275390625, 0.0330810546875, -0.0189208984375,
            -0.0189208984375, 0.0330810546875, -0.0582275390625, 0.1015625000000, -0.2003173828125, 0.7797851562500,
            0.4650878906250, -0.1665039062500, 0.0891113281250, -0.0517578125000, 0.0292968750000, -0.0291748046875,
            -0.0083007812500, 0.0148925781250, -0.0266113281250, 0.0476074218750, -0.1022949218750, 0.9721679687500,
            0.1373291015625, -0.0594482421875, 0.0332031250000, -0.0196533203125, 0.0109863281250, 0.0017089843750,
        ]

        private let channels: Int
        private var history: [Double]
        private var position = 0

        init(channels: Int) {
            self.channels = max(1, channels)
            history = [Double](repeating: 0, count: self.channels * Self.taps * 2)
        }

        mutating func reset() {
            for index in history.indices { history[index] = 0 }
            position = 0
        }

        mutating func push(_ frame: [Double], count: Int, measure: Bool) -> Double {
            let active = min(count, channels, frame.count)
            let taps = Self.taps
            for channel in 0..<channels {
                let value = channel < active ? frame[channel] : 0
                let base = channel * taps * 2
                history[base + position] = value
                history[base + position + taps] = value
            }
            var peak = 0.0
            if measure {
                history.withUnsafeBufferPointer { samples in
                    Self.coefficients.withUnsafeBufferPointer { h in
                        for channel in 0..<active {
                            let window = channel * taps * 2 + position + 1
                            let newest = window + taps - 1
                            peak = max(peak, abs(samples[newest]))
                            for phase in 0..<4 {
                                var sum = 0.0
                                let row = phase * taps
                                for tap in 0..<taps { sum += h[row + tap] * samples[newest - tap] }
                                peak = max(peak, abs(sum))
                            }
                        }
                    }
                }
            }
            position += 1
            if position == taps { position = 0 }
            return peak
        }
    }

    struct VoiceBandSplitter {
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

    struct NoiseExpander {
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

        mutating func processFrame(_ samples: inout [Double], channelCount: Int, amount: Double) {
            guard amount > 1e-6 else {
                gain = 1.0
                return
            }
            var maxPower = 0.0
            for channel in 0..<channelCount {
                let dry = samples[channel]
                let filtered = rumbleHPF[channel].next(dry)
                let value = dry + amount * (filtered - dry)
                samples[channel] = value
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
            let targetGain = pow(10.0, targetGainDB / 20.0)
            let coeff = targetGain > gain ? attackCoeff : releaseCoeff
            gain = coeff * gain + (1.0 - coeff) * targetGain

            for channel in 0..<channelCount {
                samples[channel] *= gain
            }
        }
    }

    struct LookAheadLimiter {
        static let headroomDB = 0.1

        let ceiling: Double
        let delayLength: Int
        private let channels: Int
        private let smoothLength: Int
        private let maxWindow: Int
        private let holdSamples: Int
        private let releaseCoeff: Double

        private var delayBuffer: [Double]
        private var delayIndex = 0

        private var detector: TruePeakDetector

        private let dequeCapacity: Int
        private var dequeIndices: [Int]
        private var dequeValues: [Double]
        private var dequeHead = 0
        private var dequeTail = 0
        private var sampleCounter = 0

        private var envGain = 1.0
        private var holdCounter = 0
        private var gainRing: [Double]
        private var gainIndex = 0
        private var gainSum: Double

        var limitingInBlock = false

        init(rate: Double, channels: Int, ceilingDB: Double = AudioTruePeak.defaultCeilingDB,
             lookAheadSeconds: Double = 0.0015, releaseSeconds: Double = 0.080, holdSeconds: Double = 0.010) {
            self.channels = max(1, channels)
            ceiling = pow(10.0, (ceilingDB - Self.headroomDB) / 20.0)
            smoothLength = max(1, Int((lookAheadSeconds * rate).rounded()))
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
        }

        mutating func reset() {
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
            limitingInBlock = false
        }

        mutating func beginBlock() {
            limitingInBlock = false
        }

        mutating func processFrame(_ samples: inout [Double], channelCount: Int, engaged: Bool) {
            let count = min(channelCount, channels)

            let linkedPeak = detector.push(samples, count: count, measure: engaged)
            let base = delayIndex * channels
            for ch in 0..<count {
                let delayed = delayBuffer[base + ch]
                delayBuffer[base + ch] = samples[ch]
                samples[ch] = delayed
            }
            delayIndex += 1
            if delayIndex == delayLength { delayIndex = 0 }

            let currentIndex = sampleCounter
            sampleCounter &+= 1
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

            let expiry = currentIndex &- maxWindow
            while dequeHead != dequeTail, (dequeIndices[dequeHead] &- expiry) <= 0 {
                dequeHead += 1
                if dequeHead == dequeCapacity { dequeHead = 0 }
            }
            let windowPeak = dequeHead != dequeTail ? dequeValues[dequeHead] : 0.0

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

            gainSum += envGain - gainRing[gainIndex]
            gainRing[gainIndex] = envGain
            gainIndex += 1
            if gainIndex == smoothLength {
                gainIndex = 0
                var exact = 0.0
                for v in gainRing { exact += v }
                gainSum = exact
            }
            var smoothGain = gainSum / Double(smoothLength)
            if envGain == 1.0, smoothGain > 0.9999999 { smoothGain = 1.0 }

            if smoothGain < 0.999 { limitingInBlock = true }

            if smoothGain < 1.0 {
                for ch in 0..<count {
                    samples[ch] *= smoothGain
                }
            }
        }
    }

    struct AudioProcessor {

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

        private struct VoiceGains {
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
        private let limitsAlways: Bool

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
        private var work: [Double]

        var isLimiting: Bool { limiter?.limitingInBlock ?? false }
        var latencyFrames: Int { stages.latencyFrames + (limiter?.delayLength ?? 0) }
        init(edits: AudioEdits, rate: Double, channels: Int, normalizedGain: Double = 1,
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
            work = [Double](repeating: 0, count: count)
            self.stages.reset(voiceMode: edits.voiceMode)
        }

        mutating func update(edits newEdits: AudioEdits, normalizedGain newNormalizedGain: Double = 1) {
            if !edits.isNeutral || normalizedGain != 1 {
                limiterTransitionFrames = Int((0.4 * rate).rounded())
            }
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

        mutating func reset() {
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

        mutating func process(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
            _ = processAndMeasure(buffers, frames: frames, measure: false)
        }

        mutating func processWithMeter(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int,
                                       timestamp: Double) -> AudioMeterReading {
            var reading = processAndMeasure(buffers, frames: frames, measure: true)
            reading.timestamp = timestamp
            return reading
        }

        private mutating func processAndMeasure(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int,
                                                measure: Bool) -> AudioMeterReading {
            guard frames > 0, let first = buffers.first,
                  let firstData = first.mData?.assumingMemoryBound(to: Float.self) else {
                return AudioMeterReading(channelCount: channelCount)
            }
            let stride = Int(first.mNumberChannels)
            guard stride > 0, frames <= Int(first.mDataByteSize) / (stride * MemoryLayout<Float>.size) else {
                return AudioMeterReading(channelCount: channelCount)
            }

            limiter?.beginBlock()
            let limiterEngaged = limitsAlways || !edits.isNeutral || normalizedGain != 1 || limiterTransitionFrames > 0
            limiterTransitionFrames = max(0, limiterTransitionFrames - frames)

            var leftPeak: Float = 0
            var rightPeak: Float = 0
            var leftSumSq = 0.0
            var rightSumSq = 0.0
            var clipped = false

            let planar = stride == 1 && buffers.count >= 2
            let activeChannels = min(channelCount, planar ? buffers.count : stride)
            let blockFrames = AudioProcessorStages.blockFrames
            let block = stages.block
            let runsStages = stages.hasNeuralDenoise || stages.hasVoiceIsolation
            let stageSmoothing = Float(1 - paramSmoothCoeff)

            var offset = 0
            while offset < frames {
                let count = runsStages ? min(blockFrames, frames - offset) : frames - offset
                if runsStages {
                    for ch in 0..<channelCount {
                        let destination = block + ch * blockFrames
                        for i in 0..<count {
                            destination[i] = ch < activeChannels
                                ? Self.sample(buffers, planar: planar, interleaved: firstData, stride: stride,
                                              frame: offset + i, channel: ch)
                                : 0
                        }
                    }
                    stages.process(frames: count, denoise: currentNoise, voiceMode: edits.voiceMode,
                                   smoothing: stageSmoothing)
                }

                for i in 0..<count {
                    let frame = offset + i
                    for ch in 0..<channelCount {
                        if runsStages {
                            work[ch] = Double(block[ch * blockFrames + i])
                        } else {
                            work[ch] = ch < activeChannels
                                ? Double(Self.sample(buffers, planar: planar, interleaved: firstData, stride: stride,
                                                     frame: frame, channel: ch))
                                : 0
                        }
                    }
                    processFrame(activeChannels: activeChannels, limiterEngaged: limiterEngaged)
                    for ch in 0..<activeChannels {
                        if planar {
                            if let pointer = buffers[ch].mData?.assumingMemoryBound(to: Float.self),
                               frame < Int(buffers[ch].mDataByteSize) / MemoryLayout<Float>.size {
                                pointer[frame] = Float(work[ch])
                            }
                        } else {
                            firstData[frame * stride + ch] = Float(work[ch])
                        }
                    }
                    if measure {
                        accumulateMeter(activeChannels: activeChannels, leftPeak: &leftPeak, rightPeak: &rightPeak,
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

        private mutating func processFrame(activeChannels: Int, limiterEngaged: Bool) {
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

            if let leftIndex, let rightIndex, leftIndex < activeChannels, rightIndex < activeChannels {
                let l = work[leftIndex]
                let r = work[rightIndex]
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
                work[leftIndex] = shapedMid + shapedSide
                work[rightIndex] = shapedMid - shapedSide
            }
            if let centerIndex, centerIndex < activeChannels, let center = centerVoice?.next(
                work[centerIndex], lowGain: currentVoice.low, voiceGain: currentVoice.voice,
                highGain: currentVoice.high, wet: currentVoice.wet
            ) {
                work[centerIndex] = center
            } else if channelCount == 1 {
                work[0] = midVoice.next(work[0], lowGain: currentVoice.low, voiceGain: currentVoice.voice,
                                        highGain: currentVoice.high, wet: currentVoice.wet)
            }

            for ch in 0..<activeChannels {
                work[ch] = channels[ch].next(work[ch], highPassWet: currentHighPassWet) * currentMutes[ch] * currentGain
            }

            if !stages.hasNeuralDenoise, currentNoise > 1e-6 {
                denoiser.processFrame(&work, channelCount: activeChannels, amount: currentNoise)
            }

            limiter?.processFrame(&work, channelCount: activeChannels, engaged: limiterEngaged)
        }

        private func accumulateMeter(activeChannels: Int, leftPeak: inout Float, rightPeak: inout Float,
                                     leftSumSq: inout Double, rightSumSq: inout Double, clipped: inout Bool) {
            let left = leftIndex ?? 0
            let l = left < activeChannels ? work[left] : 0
            let al = Float(abs(l))
            if al > leftPeak { leftPeak = al }
            leftSumSq += l * l
            if al >= 0.999 { clipped = true }
            let right = rightIndex ?? 1
            if right < activeChannels {
                let r = work[right]
                let ar = Float(abs(r))
                if ar > rightPeak { rightPeak = ar }
                rightSumSq += r * r
            }
            if !clipped {
                clipped = work[..<activeChannels].contains { abs($0) >= 1 }
            }
        }

        private static func sample(_ buffers: UnsafeMutableAudioBufferListPointer, planar: Bool,
                                   interleaved: UnsafeMutablePointer<Float>, stride: Int,
                                   frame: Int, channel: Int) -> Float {
            var value: Float = 0
            if planar {
                if let pointer = buffers[channel].mData?.assumingMemoryBound(to: Float.self),
                   frame < Int(buffers[channel].mDataByteSize) / MemoryLayout<Float>.size {
                    value = pointer[frame]
                }
            } else {
                value = interleaved[frame * stride + channel]
            }
            return value.isFinite ? value : 0
        }

        private func smooth(_ current: Double, toward target: Double, coeff: Double) -> Double {
            if current == target { return target }
            let next = coeff * current + (1.0 - coeff) * target
            return abs(next - target) < 1e-7 ? target : next
        }

        private static func activeHighPassHz(in edits: AudioEdits) -> Double? {
            guard let hz = edits.highPassHz, hz.isFinite, hz > 0 else { return nil }
            return min(AudioEdits.highPassRangeHz.upperBound, max(AudioEdits.highPassRangeHz.lowerBound, hz))
        }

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

    struct ChannelContribution {
        let total: Double
        let kWeighted: Double
        let rumble: Double
        let voice: Double
        let bass: Double
        let lowMid: Double
        let mid: Double
        let highMid: Double
        let treble: Double
    }

    struct ChannelAnalyzer {
        let weight: Double
        var kShelf: AudioBiquad
        var kHighPass: AudioBiquad
        var rumbleLP1: AudioBiquad
        var rumbleLP2: AudioBiquad
        var voiceHP1: AudioBiquad
        var voiceHP2: AudioBiquad
        var voiceLP1: AudioBiquad
        var voiceLP2: AudioBiquad
        var bassLP: AudioBiquad
        var lowMidHP: AudioBiquad
        var lowMidLP: AudioBiquad
        var midHP: AudioBiquad
        var midLP: AudioBiquad
        var highMidHP: AudioBiquad
        var highMidLP: AudioBiquad
        var trebleHP: AudioBiquad

        init(sampleRate: Double, weight: Double) {
            self.weight = weight
            let q = AudioMatchProfile.butterworthQ
            let cuts = AudioMatchProfile.bandCrossoverHz
            kShelf = AudioLoudnessMeter.bs1770Shelf(sampleRate: sampleRate)
            kHighPass = AudioLoudnessMeter.bs1770HighPass(sampleRate: sampleRate)
            rumbleLP1 = AudioBiquad(.lowPass, frequency: AudioMatchProfile.rumbleCutoffHz, sampleRate: sampleRate, q: q)
            rumbleLP2 = AudioBiquad(.lowPass, frequency: AudioMatchProfile.rumbleCutoffHz, sampleRate: sampleRate, q: q)
            voiceHP1 = AudioBiquad(.highPass, frequency: AudioMatchProfile.voiceLowCutoffHz, sampleRate: sampleRate, q: q)
            voiceHP2 = AudioBiquad(.highPass, frequency: AudioMatchProfile.voiceLowCutoffHz, sampleRate: sampleRate, q: q)
            voiceLP1 = AudioBiquad(.lowPass, frequency: AudioMatchProfile.voiceHighCutoffHz, sampleRate: sampleRate, q: q)
            voiceLP2 = AudioBiquad(.lowPass, frequency: AudioMatchProfile.voiceHighCutoffHz, sampleRate: sampleRate, q: q)
            bassLP = AudioBiquad(.lowPass, frequency: cuts[0], sampleRate: sampleRate, q: q)
            lowMidHP = AudioBiquad(.highPass, frequency: cuts[0], sampleRate: sampleRate, q: q)
            lowMidLP = AudioBiquad(.lowPass, frequency: cuts[1], sampleRate: sampleRate, q: q)
            midHP = AudioBiquad(.highPass, frequency: cuts[1], sampleRate: sampleRate, q: q)
            midLP = AudioBiquad(.lowPass, frequency: cuts[2], sampleRate: sampleRate, q: q)
            highMidHP = AudioBiquad(.highPass, frequency: cuts[2], sampleRate: sampleRate, q: q)
            highMidLP = AudioBiquad(.lowPass, frequency: cuts[3], sampleRate: sampleRate, q: q)
            trebleHP = AudioBiquad(.highPass, frequency: cuts[3], sampleRate: sampleRate, q: q)
        }

        mutating func process(_ sample: Double) -> ChannelContribution {
            guard weight > 0 else {
                return ChannelContribution(
                    total: 0, kWeighted: 0, rumble: 0, voice: 0,
                    bass: 0, lowMid: 0, mid: 0, highMid: 0, treble: 0
                )
            }
            let kSample = kHighPass.next(kShelf.next(sample))
            let rSample = rumbleLP2.next(rumbleLP1.next(sample))
            let vSample = voiceLP2.next(voiceLP1.next(voiceHP2.next(voiceHP1.next(sample))))
            let b0 = bassLP.next(sample)
            let b1 = lowMidLP.next(lowMidHP.next(sample))
            let b2 = midLP.next(midHP.next(sample))
            let b3 = highMidLP.next(highMidHP.next(sample))
            let b4 = trebleHP.next(sample)

            return ChannelContribution(
                total: weight * sample * sample,
                kWeighted: weight * kSample * kSample,
                rumble: weight * rSample * rSample,
                voice: weight * vSample * vSample,
                bass: weight * b0 * b0,
                lowMid: weight * b1 * b1,
                mid: weight * b2 * b2,
                highMid: weight * b3 * b3,
                treble: weight * b4 * b4
            )
        }

        mutating func reset() {
            kShelf.reset()
            kHighPass.reset()
            rumbleLP1.reset()
            rumbleLP2.reset()
            voiceHP1.reset()
            voiceHP2.reset()
            voiceLP1.reset()
            voiceLP2.reset()
            bassLP.reset()
            lowMidHP.reset()
            lowMidLP.reset()
            midHP.reset()
            midLP.reset()
            highMidHP.reset()
            highMidLP.reset()
            trebleHP.reset()
        }
    }
}

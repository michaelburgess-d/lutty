import AudioToolbox
import Foundation

struct AudioBiquad {
    enum Shape { case highPass, lowPass, lowShelf, peak, highShelf }

    private let b0, b1, b2, a1, a2: Double
    private var z1 = 0.0
    private var z2 = 0.0

    init(_ shape: Shape, frequency: Double, sampleRate: Double, q: Double = 0.707, gainDB: Double = 0) {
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
        }
        b0 = numerator.0 / denominator.0
        b1 = numerator.1 / denominator.0
        b2 = numerator.2 / denominator.0
        a1 = denominator.1 / denominator.0
        a2 = denominator.2 / denominator.0
    }

    mutating func reset() {
        z1 = 0
        z2 = 0
    }

    mutating func next(_ sample: Double) -> Double {
        let output = b0 * sample + z1
        z1 = b1 * sample - a1 * output + z2
        z2 = b2 * sample - a2 * output
        return output
    }
}

/// A streaming processor shared by the player tap, loudness analysis and export.
struct AudioProcessor {
    private struct Channel {
        var equalizer: [AudioBiquad]
        var noiseHighPass: AudioBiquad?
        var envelope = 0.0

        init(edits: AudioEdits, channel: AudioEdits.EQChannel, rate: Double, noise: Double) {
            equalizer = AudioEdits.EQBand.allCases.compactMap { band in
                let gain = edits.eqGain(for: band, channel: channel)
                guard gain != 0 else { return nil }
                let shape: AudioBiquad.Shape = switch band {
                case .bass: .lowShelf
                case .treble: .highShelf
                case .lowMid, .mid, .highMid: .peak
                }
                return AudioBiquad(shape, frequency: band.frequencyHz, sampleRate: rate, gainDB: gain)
            }
            if noise > 0 { noiseHighPass = .init(.highPass, frequency: 40 + 45 * noise, sampleRate: rate) }
        }

        mutating func reset() {
            for index in equalizer.indices { equalizer[index].reset() }
            noiseHighPass?.reset()
            envelope = 0
        }

        mutating func next(_ sample: Double, noise: Double, release: Double) -> Double {
            var value = noiseHighPass?.next(sample) ?? sample
            if noise > 0 {
                envelope = max(abs(value), envelope * release)
                let quiet = max(0, 1 - envelope / (0.007 + 0.018 * noise))
                value *= 1 - (0.88 * noise * quiet * quiet)
            }
            for index in equalizer.indices { value = equalizer[index].next(value) }
            return value
        }
    }

    private let edits: AudioEdits
    private let gain: Double
    private let noise: Double
    private let release: Double
    private var channels: [Channel]
    private var voiceHighPass: AudioBiquad
    private var voiceLowPass: AudioBiquad

    init(edits: AudioEdits, rate: Double, channels: Int, normalizedGain: Double = 1) {
        self.edits = edits
        gain = pow(10, edits.gainDB / 20) * normalizedGain
        let noise = max(edits.noiseReduction, edits.voiceMode == .off ? 0 : 0.28)
        self.noise = noise
        release = exp(-1 / (0.09 * rate))
        self.channels = (0..<channels).map { index in
            let channel: AudioEdits.EQChannel = switch index {
            case 0: .left
            case 1: .right
            default: .both
            }
            return Channel(edits: edits, channel: channel, rate: rate, noise: noise)
        }
        voiceHighPass = .init(.highPass, frequency: 115, sampleRate: rate)
        voiceLowPass = .init(.lowPass, frequency: 4_500, sampleRate: rate)
    }

    mutating func reset() {
        for channel in channels.indices { channels[channel].reset() }
        voiceHighPass.reset()
        voiceLowPass.reset()
    }

    mutating func process(_ buffers: UnsafeMutableAudioBufferListPointer, frames: Int) {
        guard frames > 0, let first = buffers.first, let data = first.mData?.assumingMemoryBound(to: Float.self) else { return }
        if edits.silencesTrack {
            for buffer in buffers { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
            return
        }
        // AudioToolbox normally provides one interleaved buffer or one mono buffer per channel.
        let stride = Int(first.mNumberChannels)
        guard stride > 0, frames <= Int(first.mDataByteSize) / (stride * MemoryLayout<Float>.size) else { return }
        if stride == 1, channels.count >= 2, buffers.count >= 2, buffers[1].mNumberChannels == 1,
           let right = buffers[1].mData?.assumingMemoryBound(to: Float.self),
           frames <= Int(buffers[1].mDataByteSize) / MemoryLayout<Float>.size {
            for index in 0..<frames {
                (data[index], right[index]) = stereo(data[index], right[index])
            }
            for channel in 2..<min(channels.count, buffers.count) {
                processChannel(buffers[channel], frames: frames, channel: channel)
            }
        } else if stride >= 2, channels.count >= stride {
            for frame in 0..<frames {
                let index = frame * stride
                (data[index], data[index + 1]) = stereo(data[index], data[index + 1])
                for channel in 2..<stride { data[index + channel] = channelSample(Double(data[index + channel]), channel) }
            }
        } else if stride == 1 {
            for index in 0..<frames {
                data[index] = edits.leftMuted ? 0 : channelSample(voice(Double(data[index])), 0)
            }
        }
    }

    private mutating func processChannel(_ buffer: AudioBuffer, frames: Int, channel: Int) {
        guard buffer.mNumberChannels == 1, let data = buffer.mData?.assumingMemoryBound(to: Float.self),
              frames <= Int(buffer.mDataByteSize) / MemoryLayout<Float>.size else { return }
        for index in 0..<frames { data[index] = channelSample(Double(data[index]), channel) }
    }

    private mutating func stereo(_ left: Float, _ right: Float) -> (Float, Float) {
        let l = Double(left)
        let r = Double(right)
        let center = (l + r) * 0.5
        let adjusted = voice(center)
        let sideGain: Double = switch edits.voiceMode {
        case .off: 1
        case .isolate: 0.22
        case .reduce: 1.12
        }
        let leftOutput = edits.leftMuted ? 0 : channelSample(adjusted + (l - center) * sideGain, 0)
        let rightOutput = edits.rightMuted ? 0 : channelSample(adjusted + (r - center) * sideGain, 1)
        return (leftOutput, rightOutput)
    }

    private mutating func voice(_ sample: Double) -> Double {
        guard edits.voiceMode != .off else { return sample }
        let band = voiceLowPass.next(voiceHighPass.next(sample))
        switch edits.voiceMode {
        case .off: return sample
        case .isolate: return 0.16 * sample + 1.02 * band
        case .reduce: return sample - 0.90 * band
        }
    }

    private mutating func channelSample(_ sample: Double, _ channel: Int) -> Float {
        let value = channels[channel].next(sample.isFinite ? sample : 0, noise: noise, release: release) * gain
        // Keep transients smooth when gain and EQ introduce sample peaks above full scale.
        let magnitude = abs(value)
        let limited = magnitude > 0.90 ? 0.90 + 0.10 * tanh((magnitude - 0.90) / 0.10) : magnitude
        return Float(value.sign == .minus ? -limited : limited)
    }
}

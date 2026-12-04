import AudioToolbox
import Foundation

/// ITU-R BS.1770-4 K-weighted, gated integrated loudness meter.
struct AudioLoudnessMeter {
    private struct Channel {
        var shelf: AudioBiquad
        var highPass: AudioBiquad
        let weight: Double

        mutating func energy(_ raw: Double) -> Double {
            let filtered = highPass.next(shelf.next(raw))
            return weight * filtered * filtered
        }
    }

    static let defaultTargetLUFS = AudioEdits.LoudnessTarget.podcast.lufs
    static let limiterCeilingLinear = pow(10.0, AudioTruePeak.defaultCeilingDB / 20.0)

    private var channels: [Channel]
    private let windowFrames: Int
    private var windows = [0.0, 0, 0, 0]
    private var windowCount = 0
    private var accumulatedEnergy = 0.0
    private var accumulatedFrames = 0
    private(set) var peak = 0.0
    private var blocks: [Double] = []

    init(rate: Double, channels: Int, channelWeights: [Double]? = nil) {
        windowFrames = max(1, Int((rate * 0.1).rounded()))
        let weights = channelWeights ?? Self.defaultWeights(for: channels)
        self.channels = (0..<channels).map { index in
            let weight = index < weights.count ? weights[index] : 1.0
            return Channel(shelf: Self.bs1770Shelf(sampleRate: rate),
                           highPass: Self.bs1770HighPass(sampleRate: rate),
                           weight: weight)
        }
    }

    /// Exact ITU-R BS.1770-4 stage-1 pre-filter (high shelf) derived via bilinear transform from the analog prototype.
    static func bs1770Shelf(sampleRate: Double) -> AudioBiquad {
        let f0 = min(1_681.974450955533, sampleRate * 0.45)
        let gainDB = 3.999843853973347
        let q = 0.7071752369554196
        let k = tan(.pi * f0 / sampleRate)
        let vh = pow(10.0, gainDB / 20.0)
        let vb = pow(vh, 0.4996667741545416)
        let a0 = 1.0 + k / q + k * k
        return AudioBiquad(
            b0: (vh + vb * k / q + k * k) / a0,
            b1: 2.0 * (k * k - vh) / a0,
            b2: (vh - vb * k / q + k * k) / a0,
            a1: 2.0 * (k * k - 1.0) / a0,
            a2: (1.0 - k / q + k * k) / a0
        )
    }

    /// Exact ITU-R BS.1770-4 stage-2 RLB high-pass filter derived via bilinear transform from the analog prototype.
    static func bs1770HighPass(sampleRate: Double) -> AudioBiquad {
        let f0 = min(38.13547087602444, sampleRate * 0.45)
        let q = 0.5003270373238773
        let k = tan(.pi * f0 / sampleRate)
        let a0 = 1.0 + k / q + k * k
        return AudioBiquad(
            b0: 1.0,
            b1: -2.0,
            b2: 1.0,
            a1: 2.0 * (k * k - 1.0) / a0,
            a2: (1.0 - k / q + k * k) / a0
        )
    }

    /// BS.1770-4 channel gain weights (1.0 front/mono/stereo, 0.0 LFE, 1.41 surrounds).
    static func defaultWeights(for channelCount: Int) -> [Double] {
        switch channelCount {
        case ...0: return []
        case 1, 2, 3: return Array(repeating: 1.0, count: channelCount)
        case 4: return [1.0, 1.0, 1.41, 1.41]
        case 5: return [1.0, 1.0, 1.0, 1.41, 1.41]
        case 6: return [1.0, 1.0, 1.0, 0.0, 1.41, 1.41]
        default: return Array(repeating: 1.0, count: channelCount)
        }
    }

    static func weights(for layout: UnsafePointer<AudioChannelLayout>?, channelCount: Int) -> [Double] {
        labels(for: layout, channelCount: channelCount)?.map { weight(for: $0) }
            ?? defaultWeights(for: channelCount)
    }

    static func labels(for layout: UnsafePointer<AudioChannelLayout>?, channelCount: Int) -> [AudioChannelLabel]? {
        guard let layout else { return nil }
        let tag = layout.pointee.mChannelLayoutTag
        if tag == kAudioChannelLayoutTag_UseChannelDescriptions {
            return channelLabels(layout, channelCount: channelCount)
        }

        let usesBitmap = tag == kAudioChannelLayoutTag_UseChannelBitmap
        let property = usesBitmap ? kAudioFormatProperty_ChannelLayoutForBitmap : kAudioFormatProperty_ChannelLayoutForTag
        var specifier = usesBitmap ? layout.pointee.mChannelBitmap.rawValue : tag
        let specifierSize = UInt32(MemoryLayout.size(ofValue: specifier))
        var size: UInt32 = 0
        guard AudioFormatGetPropertyInfo(property, specifierSize, &specifier, &size) == noErr,
              size >= MemoryLayout<AudioChannelLayout>.size else { return nil }
        let expanded = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioChannelLayout>.alignment)
        defer { expanded.deallocate() }
        guard AudioFormatGetProperty(property, specifierSize, &specifier, &size, expanded) == noErr else {
            return nil
        }
        return channelLabels(expanded.assumingMemoryBound(to: AudioChannelLayout.self), channelCount: channelCount)
    }

    private static func channelLabels(_ layout: UnsafePointer<AudioChannelLayout>, channelCount: Int) -> [AudioChannelLabel]? {
        // Core Audio preserves the original tag when it expands a layout into descriptions.
        guard layout.pointee.mNumberChannelDescriptions == channelCount else { return nil }
        let offset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions)!
        let descriptions = UnsafeBufferPointer(
            start: UnsafeRawPointer(layout).advanced(by: offset).assumingMemoryBound(to: AudioChannelDescription.self),
            count: channelCount
        )
        return descriptions.map(\.mChannelLabel)
    }

    private static func weight(for label: AudioChannelLabel) -> Double {
        switch label {
        case kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LFE2:
            return 0.0
        case kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround,
             kAudioChannelLabel_LeftSurroundDirect, kAudioChannelLabel_RightSurroundDirect,
             kAudioChannelLabel_RearSurroundLeft, kAudioChannelLabel_RearSurroundRight,
             kAudioChannelLabel_LeftSideSurround, kAudioChannelLabel_RightSideSurround,
             kAudioChannelLabel_LeftBackSurround, kAudioChannelLabel_RightBackSurround:
            return 1.41
        default:
            return 1.0
        }
    }

    mutating func append(_ data: UnsafePointer<Float>?, frames: Int, channels: Int) {
        guard channels == self.channels.count else { return }
        for frame in 0..<frames {
            for channel in 0..<channels {
                let raw = Double(data?[frame * channels + channel] ?? 0)
                let sample = raw.isFinite ? raw : 0
                peak = max(peak, abs(sample))
                accumulatedEnergy += self.channels[channel].energy(sample)
            }
            accumulatedFrames += 1
            if accumulatedFrames == windowFrames {
                let slot = windowCount % windows.count
                windows[slot] = accumulatedEnergy
                windowCount += 1
                if windowCount >= windows.count {
                    blocks.append(windows.reduce(0, +) / Double(windowFrames * windows.count))
                }
                accumulatedEnergy = 0
                accumulatedFrames = 0
            }
        }
    }

    /// Gated integrated loudness in LUFS per ITU-R BS.1770-4, or `nil` for silence below the −70 LUFS gate.
    var integratedLUFS: Double? {
        Self.gatedLoudness(blockEnergies)
    }

    /// Initial linear correction to the default −16 LUFS target.
    var gain: Double { normalizationGain(targetLUFS: Self.defaultTargetLUFS) }

    /// Initial linear correction to `targetLUFS`. Recompute both gates at the corrected level because a
    /// change in level can move blocks across the absolute gate.
    func normalizationGain(targetLUFS target: Double) -> Double {
        let energies = blockEnergies
        guard let level = Self.gatedLoudness(energies) else { return 1 }
        var adjustment = target - level
        for _ in 0..<4 {
            let scale = pow(10.0, adjustment / 10.0)
            guard let corrected = Self.gatedLoudness(energies, scale: scale) else { break }
            let error = target - corrected
            if abs(error) < 0.01 { break }
            adjustment += error
        }
        return pow(10.0, adjustment / 20.0)
    }

    private var blockEnergies: [Double] {
        // Use the shorter available window for clips under 400 ms.
        let frames = windowCount * windowFrames + accumulatedFrames
        if blocks.isEmpty, frames > 0 {
            return [(windows.reduce(0, +) + accumulatedEnergy) / Double(frames)]
        }
        return blocks
    }

    private static func gatedLoudness(_ energies: [Double], scale: Double = 1) -> Double? {
        guard !energies.isEmpty else { return nil }
        let absoluteGate = pow(10.0, (-70.0 + 0.691) / 10.0) / scale
        guard let absoluteMean = mean(energies, gate: absoluteGate),
              let relativeMean = mean(energies, gate: max(absoluteGate, absoluteMean * 0.1)),
              relativeMean > 0 else { return nil }
        return -0.691 + 10.0 * log10(relativeMean * scale)
    }

    private static func mean(_ energies: [Double], gate: Double) -> Double? {
        var count = 0
        var sum = 0.0
        for energy in energies where energy > gate {
            sum += energy
            count += 1
        }
        return count == 0 ? nil : sum / Double(count)
    }
}

import AudioToolbox
import Foundation

/// ITU-R BS.1770-4 K-weighted, gated integrated loudness meter.
package struct AudioLoudnessMeter {
    private struct Channel {
        var shelf: AudioBiquad
        var highPass: AudioBiquad
        let weight: Double

        mutating func energy(_ raw: Double) -> Double {
            let filtered = highPass.next(shelf.next(raw))
            return weight * filtered * filtered
        }
    }

    package static let defaultTargetLUFS = AudioEdits.LoudnessTarget.podcast.lufs
    package static let limiterCeilingLinear = pow(10.0, AudioTruePeak.defaultCeilingDB / 20.0)

    private var channels: [Channel]
    private let windowFrames: Int
    private var windows = [0.0, 0, 0, 0]
    private var windowCount = 0
    private var accumulatedEnergy = 0.0
    private var accumulatedFrames = 0
    package private(set) var peak = 0.0
    private var blocks: [Double] = []

    package init(rate: Double, channels: Int, channelWeights: [Double]? = nil) {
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
    package static func bs1770Shelf(sampleRate: Double) -> AudioBiquad {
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
    package static func bs1770HighPass(sampleRate: Double) -> AudioBiquad {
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
    package static func defaultWeights(for channelCount: Int) -> [Double] {
        switch channelCount {
        case ...0: return []
        case 1, 2, 3: return Array(repeating: 1.0, count: channelCount)
        case 4: return [1.0, 1.0, 1.41, 1.41]
        case 5: return [1.0, 1.0, 1.0, 1.41, 1.41]
        case 6: return [1.0, 1.0, 1.0, 0.0, 1.41, 1.41]
        default: return Array(repeating: 1.0, count: channelCount)
        }
    }

    package static func weights(for layout: UnsafePointer<AudioChannelLayout>?, channelCount: Int) -> [Double] {
        labels(for: layout, channelCount: channelCount)?.map { weight(for: $0) }
            ?? defaultWeights(for: channelCount)
    }

    /// BS.1770 weights for a serialized layout whose size is known.
    package static func weights(layout: UnsafeRawBufferPointer, channelCount: Int) -> [Double] {
        AudioChannelLayoutLabels.labels(in: layout, channelCount: channelCount)?.map { weight(for: $0) }
            ?? defaultWeights(for: channelCount)
    }

    /// Labels of a layout whose size is unknown: the header's own description count bounds the read.
    /// Callers that know the layout's size use `AudioChannelLayoutLabels.labels(in:channelCount:)`.
    package static func labels(for layout: UnsafePointer<AudioChannelLayout>?, channelCount: Int) -> [AudioChannelLabel]? {
        guard let layout else { return nil }
        let size = AudioChannelLayoutLabels.byteCount(descriptions: Int(layout.pointee.mNumberChannelDescriptions))
        return AudioChannelLayoutLabels.labels(in: UnsafeRawBufferPointer(start: layout, count: size),
                                               channelCount: channelCount)
    }

    private static func weight(for label: AudioChannelLabel) -> Double {
        switch label {
        case kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LFE2, kAudioChannelLabel_LFE3:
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

    /// Advances a sparse gap on the same 100 ms grid as explicit PCM. One second of silence
    /// lets the fixed K-weighting filters decay before dropping numerically negligible state.
    /// Whole zero-energy blocks never pass either loudness gate and need no stored entry.
    package mutating func appendSilence(frames: Int, checkCancellation: () throws -> Void = { try Task.checkCancellation() }) throws {
        let tailFrames = min(frames, 10 * windowFrames)
        for offset in stride(from: 0, to: tailFrames, by: 2048) {
            try checkCancellation()
            append(nil, frames: min(2048, tailFrames - offset), channels: channels.count)
        }
        var remaining = frames - tailFrames
        guard remaining > 0 else { return }
        try checkCancellation()
        for index in channels.indices {
            channels[index].shelf.reset()
            channels[index].highPass.reset()
        }

        // Finish the partial window and rotate away any old energies that still span the gap.
        for _ in 0...windows.count where remaining > 0 {
            let count = min(remaining, windowFrames - accumulatedFrames)
            accumulatedFrames += count
            remaining -= count
            if accumulatedFrames == windowFrames { finishWindow() }
        }
        if remaining > 0 {
            windowCount += remaining / windowFrames
            accumulatedFrames = remaining % windowFrames
        }
    }

    package mutating func append(_ data: UnsafePointer<Float>?, frames: Int, channels: Int) {
        guard channels == self.channels.count else { return }
        // Moved out for the call, so the loop checks uniqueness once rather than once per sample.
        var states = self.channels
        self.channels = []
        defer { self.channels = states }
        var peak = self.peak
        var energy = accumulatedEnergy
        states.withUnsafeMutableBufferPointer { states in
            var frame = 0
            while frame < frames {
                let end = min(frames, frame + windowFrames - accumulatedFrames)
                accumulatedFrames += end - frame
                while frame < end {
                    for channel in 0..<channels {
                        let raw = data.map { Double($0[frame * channels + channel]) } ?? 0
                        let sample = raw.isFinite ? raw : 0
                        peak = max(peak, abs(sample))
                        energy += states[channel].energy(sample)
                    }
                    frame += 1
                }
                if accumulatedFrames == windowFrames {
                    accumulatedEnergy = energy
                    finishWindow()
                    energy = 0
                }
            }
        }
        accumulatedEnergy = energy
        self.peak = peak
    }

    private mutating func finishWindow() {
        let slot = windowCount % windows.count
        windows[slot] = accumulatedEnergy
        windowCount += 1
        if windowCount >= windows.count {
            let energy = windows.reduce(0, +)
            if energy > 0 { blocks.append(energy / Double(windowFrames * windows.count)) }
        }
        accumulatedEnergy = 0
        accumulatedFrames = 0
    }

    /// Gated integrated loudness in LUFS per ITU-R BS.1770-4, or `nil` for silence below the −70 LUFS gate.
    package var integratedLUFS: Double? {
        Self.gatedLoudness(blockEnergies)
    }

    /// Initial linear correction to the default −16 LUFS target.
    package var gain: Double { normalizationGain(targetLUFS: Self.defaultTargetLUFS) }

    /// Initial linear correction to `targetLUFS`. Recompute both gates at the corrected level because a
    /// change in level can move blocks across the absolute gate.
    package func normalizationGain(targetLUFS target: Double) -> Double {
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
        if windowCount < windows.count {
            let frames = windowCount * windowFrames + accumulatedFrames
            if frames > 0 {
                return [(windows.reduce(0, +) + accumulatedEnergy) / Double(frames)]
            }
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

/// Reads the speaker label of each channel from a serialized `AudioChannelLayout`. Shared by loudness
/// weighting, the audio chain's channel roles and the downmix matrix, so all three agree.
///
/// Every read is checked against the byte count. A layout that carries descriptions is read directly.
/// A named or bitmap layout is expanded by Core Audio, which keeps the original tag (for example
/// `AAC_5_1`) while filling the descriptions, so the expanded descriptions are read whatever tag they carry.
package enum AudioChannelLayoutLabels {
    private static let countOffset = MemoryLayout<AudioChannelLayout>.offset(of: \.mNumberChannelDescriptions)!
    private static let descriptionsOffset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions)!
    private static let descriptionStride = MemoryLayout<AudioChannelDescription>.stride
    private static let labelOffset = MemoryLayout<AudioChannelDescription>.offset(of: \.mChannelLabel)!

    /// The size of a layout holding `descriptions` channel descriptions, and at least the C struct's size.
    package static func byteCount(descriptions: Int) -> Int {
        max(MemoryLayout<AudioChannelLayout>.size, descriptionsOffset + max(0, descriptions) * descriptionStride)
    }

    package static func labels(in data: Data?, channelCount: Int) -> [AudioChannelLabel]? {
        guard let data, !data.isEmpty else { return nil }
        return data.withUnsafeBytes { labels(in: $0, channelCount: channelCount) }
    }

    /// One label per channel, or nil when the layout is unreadable or names a different channel count.
    package static func labels(in bytes: UnsafeRawBufferPointer, channelCount: Int) -> [AudioChannelLabel]? {
        guard channelCount > 0, bytes.count >= descriptionsOffset else { return nil }
        let tag = bytes.loadUnaligned(as: AudioChannelLayoutTag.self)
        if tag == kAudioChannelLayoutTag_UseChannelDescriptions {
            return descriptions(in: bytes, channelCount: channelCount)
        }
        let usesBitmap = tag == kAudioChannelLayoutTag_UseChannelBitmap
        let property = usesBitmap ? kAudioFormatProperty_ChannelLayoutForBitmap : kAudioFormatProperty_ChannelLayoutForTag
        var specifier: UInt32 = usesBitmap ? bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self) : tag
        let specifierSize = UInt32(MemoryLayout<UInt32>.size)
        var size: UInt32 = 0
        guard AudioFormatGetPropertyInfo(property, specifierSize, &specifier, &size) == noErr,
              Int(size) >= descriptionsOffset else { return nil }
        let expanded = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(size),
                                                              alignment: MemoryLayout<AudioChannelLayout>.alignment)
        defer { expanded.deallocate() }
        var written = size
        guard AudioFormatGetProperty(property, specifierSize, &specifier, &written, expanded.baseAddress!) == noErr else {
            return nil
        }
        let valid = min(Int(written), expanded.count)
        return descriptions(in: UnsafeRawBufferPointer(rebasing: expanded[0..<valid]), channelCount: channelCount)
    }

    private static func descriptions(in bytes: UnsafeRawBufferPointer, channelCount: Int) -> [AudioChannelLabel]? {
        guard bytes.count >= descriptionsOffset,
              Int(bytes.loadUnaligned(fromByteOffset: countOffset, as: UInt32.self)) == channelCount,
              bytes.count >= descriptionsOffset + channelCount * descriptionStride else { return nil }
        return (0..<channelCount).map {
            bytes.loadUnaligned(fromByteOffset: descriptionsOffset + $0 * descriptionStride + labelOffset,
                                as: AudioChannelLabel.self)
        }
    }
}

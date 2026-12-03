import Foundation

/// K-weighted, gated integrated loudness with a peak headroom constraint for stereo delivery.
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

    private var channels: [Channel]
    private let windowFrames: Int
    private var windows = [0.0, 0, 0, 0]
    private var windowCount = 0
    private var accumulatedEnergy = 0.0
    private var accumulatedFrames = 0
    private var peak = 0.0
    private var blocks: [Double] = []

    init(rate: Double, channels: Int) {
        windowFrames = max(1, Int((rate * 0.1).rounded()))
        self.channels = (0..<channels).map { channel in
            let weight = channels >= 6 && channel == 3 ? 0 : (channel >= 4 ? 1.41 : 1)
            return Channel(shelf: .init(.highShelf, frequency: 1_682, sampleRate: rate, q: 0.707, gainDB: 4),
                           highPass: .init(.highPass, frequency: 38, sampleRate: rate, q: 0.5), weight: weight)
        }
    }

    mutating func append(_ data: UnsafePointer<Float>, frames: Int, channels: Int) {
        guard channels == self.channels.count else { return }
        for frame in 0..<frames {
            for channel in 0..<channels {
                let raw = Double(data[frame * channels + channel])
                guard raw.isFinite else { continue }
                peak = max(peak, abs(raw))
                accumulatedEnergy += self.channels[channel].energy(raw)
            }
            accumulatedFrames += 1
            if accumulatedFrames == windowFrames {
                windows[windowCount % windows.count] = accumulatedEnergy
                windowCount += 1
                if windowCount >= windows.count {
                    blocks.append(windows.reduce(0, +) / Double(windowFrames * windows.count))
                }
                accumulatedEnergy = 0
                accumulatedFrames = 0
            }
        }
    }

    var gain: Double {
        guard peak > 0 else { return 1 }
        // Use the shorter available window for clips under 400 ms.
        let frames = windowCount * windowFrames + accumulatedFrames
        let energies = blocks.isEmpty && frames > 0
            ? [(windows.reduce(0, +) + accumulatedEnergy) / Double(frames)] : blocks
        let absoluteGate = pow(10, (-70 + 0.691) / 10)
        guard let absoluteMean = mean(energies, gate: absoluteGate),
              let relativeMean = mean(energies, gate: max(absoluteGate, absoluteMean * 0.1)) else { return 1 }
        let loudness = -0.691 + 10 * log10(relativeMean)
        let adjustment = max(-18, min(18, -16 - loudness))
        return min(pow(10, adjustment / 20), pow(10, -1 / 20) / peak)
    }

    private func mean(_ energies: [Double], gate: Double) -> Double? {
        var count = 0
        var sum = 0.0
        for energy in energies where energy >= gate {
            sum += energy
            count += 1
        }
        return count == 0 ? nil : sum / Double(count)
    }
}

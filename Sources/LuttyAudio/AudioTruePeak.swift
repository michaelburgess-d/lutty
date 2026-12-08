import Foundation

/// True-peak ceilings and measurement shared by the limiter, loudness normalisation and export.
public enum AudioTruePeak {
    /// The limiter ceiling for preview, PCM export and AAC above the low-rate threshold.
    public static let defaultCeilingDB = -1.0
    /// AAC at low rates overshoots more after decoding, so leave an extra decibel of headroom.
    public static let lowRateAACCeilingDB = -2.0
    /// AAC at or below this rate per channel (96 kbps stereo, 48 kbps mono) uses the low-rate ceiling.
    public static let lowRateAACBitsPerChannel = 48_000

    /// The ceiling for a delivery. `aacBitrate` is nil for PCM or untouched passthrough.
    public static func ceilingDB(aacBitrate: Int?, channels: Int) -> Double {
        guard let aacBitrate, aacBitrate > 0 else { return defaultCeilingDB }
        return aacBitrate <= lowRateAACBitsPerChannel * max(1, channels) ? lowRateAACCeilingDB : defaultCeilingDB
    }

    /// Maximum true-peak level of interleaved Float PCM in dBTP, using the ITU-R BS.1770-4 Annex 2
    /// 4× interpolator. Returns −infinity for digital silence.
    public static func measureDBTP(interleaved samples: [Float], channels: Int) -> Double {
        let count = max(1, channels)
        var detector = TruePeakDetector(channels: count)
        var frame = [Double](repeating: 0, count: count)
        var peak = 0.0
        let frames = samples.count / count
        for index in 0..<frames {
            for channel in 0..<count { frame[channel] = Double(samples[index * count + channel]) }
            peak = max(peak, detector.push(frame, count: count, measure: true))
        }
        // Flush the interpolator so a peak in the final samples is still evaluated.
        for channel in 0..<count { frame[channel] = 0 }
        for _ in 0..<TruePeakDetector.taps {
            peak = max(peak, detector.push(frame, count: count, measure: true))
        }
        return peak > 0 ? 20 * log10(peak) : -.infinity
    }
}

/// ITU-R BS.1770-4 Annex 2 true-peak estimator: a 48-tap, 4-phase polyphase FIR that interpolates
/// each channel to four times the sample rate. An intersample peak between x[m] and x[m+1]
/// is reported when x[m + `detectionDelay`] is pushed. The current raw sample is always included.
package struct TruePeakDetector {
    package static let taps = 12
    package static let detectionDelay = 6

    /// Phase-major coefficients from BS.1770-4 Annex 2, Table 1, applied to x[n], x[n−1], … x[n−11].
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
    /// Twice the taps per channel so the newest `taps` samples are always contiguous.
    private var history: [Double]
    private var position = 0

    package init(channels: Int) {
        self.channels = max(1, channels)
        history = [Double](repeating: 0, count: self.channels * Self.taps * 2)
    }

    package mutating func reset() {
        for index in history.indices { history[index] = 0 }
        position = 0
    }

    /// Pushes one frame. With `measure`, returns the largest absolute raw or interpolated value
    /// across the first `count` channels; otherwise only updates the history and returns 0.
    package mutating func push(_ frame: [Double], count: Int, measure: Bool) -> Double {
        let active = min(count, channels, frame.count)
        let taps = Self.taps
        // Store each sample twice, `taps` apart, so a window starting at `position` never wraps.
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
                        // newest = samples[window + taps - 1 - 0] ... oldest = samples[window]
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

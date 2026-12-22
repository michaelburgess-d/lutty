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
        var peak = 0.0
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            detector.raise(&peak, interleaved: base, frames: buffer.count / count, silencingNonFinite: false)
        }
        // Flush the interpolator so a peak in the final samples is still evaluated.
        detector.raiseFlushing(&peak)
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

    /// The same table by tap: `phases[tap][phase]`, so the four phases advance together.
    private static let phases: [SIMD4<Double>] = (0..<taps).map { tap in
        SIMD4(coefficients[tap], coefficients[taps + tap], coefficients[2 * taps + tap], coefficients[3 * taps + tap])
    }

    /// Upper bound on |output| / max |input| for every phase, and for the raw sample.
    ///
    /// An interpolated value is Σ h[k]·x[n−k], so it cannot exceed Σ|h[k]| · max|x[n−k]|, the phase's absolute
    /// coefficient sum times the largest sample in its 12-sample window. The largest such sum here is about 2.02.
    /// Rounding can push the computed sum past the exact one by at most about 13 units in the last place
    /// (relative 2e-15), which the 1e-9 margin covers many times over.
    package static let peakBound: Double = {
        let sums = (0..<4).map { phase in
            coefficients[phase * taps..<(phase + 1) * taps].reduce(0) { $0 + abs($1) }
        }
        return max(1, sums.max() ?? 1) * (1 + 1e-9)
    }()
    /// Below this the relative rounding argument above no longer holds (subnormal products), so never skip.
    private static let smallestThreshold = 1e-290

    private let channels: Int
    private let phases = TruePeakDetector.phases
    private let peakBound = TruePeakDetector.peakBound
    /// Twice the taps per channel so the newest `taps` samples are always contiguous.
    private var history: [Double]
    private var position = 0
    /// Pushes, this one included, whose window still holds a sample that could interpolate past the threshold.
    private var loudFrames = 0

    package init(channels: Int) {
        self.channels = max(1, channels)
        history = [Double](repeating: 0, count: self.channels * Self.taps * 2)
    }

    package mutating func reset() {
        for index in history.indices { history[index] = 0 }
        position = 0
        loudFrames = 0
    }

    /// Pushes one frame. With `measure`, returns the largest absolute raw or interpolated value
    /// across the first `count` channels; otherwise only updates the history and returns 0.
    package mutating func push(_ frame: [Double], count: Int, measure: Bool) -> Double {
        let active = min(count, channels, frame.count)
        return frame.withUnsafeBufferPointer { samples in
            guard let base = samples.baseAddress else { return push(silence: measure) }
            return push(base, stride: 1, count: active, measure: measure, threshold: -.infinity)
        }
    }

    private mutating func push(silence measure: Bool) -> Double {
        var zero = 0.0
        return push(&zero, stride: 1, count: 0, measure: measure, threshold: -.infinity)
    }

    /// Pushes one frame whose channels are `stride` apart, for a caller that only acts on peaks above `threshold`.
    ///
    /// The result is the exact peak whenever that peak exceeds `threshold`. Otherwise it is some value no greater
    /// than `threshold`: when every sample in the window satisfies |x| · `peakBound` ≤ `threshold`, no phase can pass
    /// it, so the filter is skipped and the raw peak returned. `threshold` must not fall between resets, because
    /// earlier samples were judged against the earlier value. NaN never counts as quiet.
    @inline(__always)
    package mutating func push(_ frame: UnsafePointer<Double>, stride: Int, count: Int, measure: Bool,
                               threshold: Double) -> Double {
        let taps = Self.taps
        let channels = self.channels
        let active = min(count, channels)
        let position = self.position
        let bound = peakBound
        let limit = threshold >= Self.smallestThreshold ? threshold : -.infinity
        var peak = 0.0
        var isLoud = false
        history.withUnsafeMutableBufferPointer { samples in
            // Store each sample twice, `taps` apart, so a window starting at `position` never wraps.
            for channel in 0..<channels {
                let value = channel < active ? frame[channel * stride] : 0
                let base = channel * taps * 2
                samples[base + position] = value
                samples[base + position + taps] = value
                let level = abs(value)
                peak = max(peak, level)
                if !(level * bound <= limit) { isLoud = true }
            }
        }
        if isLoud { loudFrames = taps }
        if measure, loudFrames > 0 {
            history.withUnsafeBufferPointer { samples in
                phases.withUnsafeBufferPointer { h in
                    for channel in 0..<active {
                        let newest = channel * taps * 2 + position + taps
                        var sum = SIMD4<Double>.zero
                        for tap in 0..<taps { sum += h[tap] * samples[newest - tap] }
                        peak = max(peak, abs(sum[0]))
                        peak = max(peak, abs(sum[1]))
                        peak = max(peak, abs(sum[2]))
                        peak = max(peak, abs(sum[3]))
                    }
                }
            }
        }
        if loudFrames > 0 { loudFrames -= 1 }
        self.position = position + 1 == taps ? 0 : position + 1
        return measure ? peak : 0
    }

    /// Raises `peak` to the largest value in `frames` interleaved frames. `peak` must be the detector's own running
    /// maximum since its last reset: it is what decides which windows cannot matter.
    package mutating func raise(_ peak: inout Double, interleaved samples: UnsafePointer<Float>, frames: Int,
                                silencingNonFinite: Bool) {
        withUnsafeTemporaryAllocation(of: Double.self, capacity: channels) { frame in
            guard let base = frame.baseAddress else { return }
            let channels = self.channels
            var running = peak
            for index in 0..<frames {
                for channel in 0..<channels {
                    let value = Double(samples[index * channels + channel])
                    base.advanced(by: channel).initialize(to: silencingNonFinite && !value.isFinite ? 0 : value)
                }
                running = max(running, push(base, stride: 1, count: channels, measure: true, threshold: running))
            }
            peak = running
        }
    }

    /// Pushes silent frames. The default is enough for a peak in the final samples to be evaluated.
    package mutating func raiseFlushing(_ peak: inout Double, frames: Int = TruePeakDetector.taps) {
        var zero = 0.0
        for _ in 0..<frames {
            peak = max(peak, push(&zero, stride: 0, count: channels, measure: true, threshold: peak))
        }
    }
}

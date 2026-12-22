import Accelerate
@preconcurrency import AVFoundation
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

public extension Unify {
    /// Estimate the tempo and beat times of a soundtrack. A file without audio or without a steady
    /// pulse returns an empty beat list rather than throwing.
    static func analyzeSoundtrack(_ url: URL) async throws -> UnifySoundtrack {
        try Task.checkCancellation()
        let asset = try await MediaFormats.prepareVideoAsset(url)
        let duration: CMTime
        let tracks: [AVAssetTrack]
        do {
            duration = try await asset.load(.duration)
            tracks = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            try Task.checkCancellation()
            throw LuttyError.message("Could not read the soundtrack \(url.lastPathComponent).")
        }
        guard duration.isNumeric, duration > .zero else {
            throw LuttyError.message("Could not read the soundtrack \(url.lastPathComponent).")
        }
        try Task.checkCancellation()
        guard !tracks.isEmpty else { return UnifySoundtrack(duration: duration.seconds) }
        // The returned duration is the loop period the mixer restarts on, not the container's duration: a movie's
        // picture can outlast its sound, and the beat grid must repeat where the soundtrack actually repeats.
        let loop = try await UnifySoundtrackLoop(tracks: tracks, container: duration)
        let length = loop.period.seconds
        let onset = try await UnifyBeatTracker.onsetEnvelope(asset: asset, tracks: tracks, duration: loop.period,
                                                             on: MediaReaderQueue("unify.beats"))
        guard let (period, beats) = try UnifyBeatTracker.track(onset) else {
            return UnifySoundtrack(duration: length)
        }
        var times = beats.map { UnifyBeatTracker.time(ofFrame: $0) }.filter { $0 < length }
        // Long tracks are analyzed up to a limit; continue the grid at the found tempo.
        let step = period * UnifyBeatTracker.hopSeconds
        while let last = times.last, last + step < length, times.count < 100_000 { times.append(last + step) }
        try Task.checkCancellation()
        return UnifySoundtrack(duration: length, tempo: 60 / step, beats: times)
    }
}

/// The one loop period that soundtrack validation, beat analysis, Beat Sync planning and the mixer share.
///
/// It runs from time zero, so a track that starts late keeps its leading silence, to the latest end of any audio
/// track, as an exact rational time. The container's duration is only a fallback for tracks without timing: a
/// movie's picture can outlast its sound, and looping at the picture's end would put the planned grid out of step
/// with the restarted audio. Each pass starts at the exact multiple of the period rounded once to an output frame,
/// so the loop never drifts against the planner's `beat + pass × period` grid.
struct UnifySoundtrackLoop {
    let period: CMTime

    init(tracks: [AVAssetTrack], container: CMTime, isolation: isolated (any Actor)? = #isolation) async throws {
        let known = container.isNumeric && container > .zero
        let range = try await UnifyPCMStream.fullRange(tracks: tracks, fallback: known ? container : .positiveInfinity)
        try self.init(period: range.duration)
    }

    init(period: CMTime) throws {
        guard period.isNumeric, period > .zero, period.seconds.isFinite else {
            throw LuttyError.message("The soundtrack has no usable duration.")
        }
        self.period = period
    }

    /// The span one pass decodes.
    var range: CMTimeRange { CMTimeRange(start: .zero, duration: period) }

    /// The output frame at which pass `pass` (0-based) starts.
    func startFrame(ofPass pass: Int, rate: Int32) -> Int {
        if let multiplier = Int32(exactly: pass) {
            let exact = CMTimeConvertScale(CMTimeMultiply(period, multiplier: multiplier), timescale: rate,
                                           method: .roundHalfAwayFromZero)
            if exact.isNumeric, exact.timescale == rate, let frame = Int(exactly: exact.value) { return frame }
        }
        return Int((Double(pass) * period.seconds * Double(rate)).rounded())
    }
}

/// The power spectrum of one real frame. vDSP's FFT rounds differently unless its split buffers are 64-byte aligned,
/// and Swift arrays only promise 16, so array-backed buffers made the result depend on where the heap placed them.
final class UnifySpectrum {
    static let alignment = 64
    let size: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let storage: UnsafeMutableRawPointer
    let real: UnsafeMutablePointer<Float>
    let imaginary: UnsafeMutablePointer<Float>

    /// `size` must be a power of two.
    init?(size: Int) {
        guard size >= 2, size & (size - 1) == 0 else { return nil }
        let log2n = vDSP_Length(size.trailingZeroBitCount)
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        let half = size / 2
        // Pad the real half so the imaginary half starts on the same alignment.
        let stride = (half * MemoryLayout<Float>.size + Self.alignment - 1) / Self.alignment * Self.alignment
        storage = .allocate(byteCount: 2 * stride, alignment: Self.alignment)
        storage.initializeMemory(as: UInt8.self, repeating: 0, count: 2 * stride)
        real = storage.bindMemory(to: Float.self, capacity: half)
        imaginary = (storage + stride).bindMemory(to: Float.self, capacity: half)
        self.size = size
        self.log2n = log2n
        self.setup = setup
    }

    deinit {
        vDSP_destroy_fftsetup(setup)
        storage.deallocate()
    }

    /// Squared magnitudes of bins 0..<size/2 (bin 0 holds DC and Nyquist packed together, as vDSP returns them).
    func power(of frame: [Float], into power: inout [Float]) {
        precondition(frame.count == size && power.count == size / 2)
        let half = vDSP_Length(size / 2)
        var split = DSPSplitComplex(realp: real, imagp: imaginary)
        frame.withUnsafeBytes { bytes in
            vDSP_ctoz(bytes.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, half)
        }
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
        vDSP_zvmags(&split, 1, &power, 1, half)
    }
}

enum UnifyBeatTracker {
    static let rate = 11_025.0
    static let hop = 110
    static let window = 512
    static var hopSeconds: Double { Double(hop) / rate }
    static let analysisLimit = 600.0

    static func time(ofFrame frame: Double) -> Double {
        (frame * Double(hop) + Double(window) / 2) / rate
    }

    /// Log-magnitude spectral flux at ~10 ms hops, streamed so memory stays bounded.
    static func onsetEnvelope(asset: AVAsset, tracks: [AVAssetTrack], duration: CMTime,
                              on queue: isolated MediaReaderQueue) throws -> [Float] {
        let limit = min(duration, CMTime(seconds: analysisLimit, preferredTimescale: 600))
        let range = CMTimeRange(start: .zero, duration: limit)
        let reader = try UnifyPCMStream(asset: asset, tracks: tracks, rate: rate, channels: 1, timeRange: range)
        guard let spectrum = UnifySpectrum(size: window) else { return [] }
        let half = window / 2
        var hann = [Float](repeating: 0, count: window)
        vDSP_hann_window(&hann, vDSP_Length(window), Int32(vDSP_HANN_NORM))
        var pending: [Float] = []
        var offset = 0
        var previous = [Float](repeating: 0, count: half)
        var frame = [Float](repeating: 0, count: window)
        var power = [Float](repeating: 0, count: half)
        var envelope: [Float] = []
        var first = true
        while let chunk = try reader.next() {
            try Task.checkCancellation()
            pending.append(contentsOf: chunk.samples)
            while pending.count - offset >= window {
                pending.withUnsafeBufferPointer { samples in
                    vDSP_vmul(samples.baseAddress! + offset, 1, hann, 1, &frame, 1, vDSP_Length(window))
                }
                spectrum.power(of: frame, into: &power)
                power[0] = 0
                var flux: Float = 0
                for bin in 1..<half {
                    let value = log1pf(sqrtf(power[bin]) * 20)
                    if !first { flux += max(0, value - previous[bin]) }
                    previous[bin] = value
                }
                first = false
                envelope.append(flux.isFinite ? flux : 0)
                offset += hop
            }
            if offset > 16_384 {
                pending.removeFirst(offset)
                offset = 0
            }
        }
        return envelope
    }

    /// Tempo by autocorrelation (60–180 BPM, mild 120 BPM prior), then a dynamic-programming beat
    /// sequence that balances onset strength against steady spacing. Returns the period in frames and beat frames.
    static func track(_ raw: [Float]) throws -> (period: Double, beats: [Double])? {
        try Task.checkCancellation()
        let count = raw.count
        let frameRate = 1 / hopSeconds
        let minimumLag = Int((60 / 180 * frameRate).rounded(.down))
        let maximumLag = Int((60 / 60 * frameRate).rounded(.up))
        guard count > maximumLag * 3 else { return nil }

        // Subtract a moving average so sustained loudness does not count as onsets.
        let radius = Int(frameRate * 0.2)
        var prefix = [Double](repeating: 0, count: count + 1)
        for index in 0..<count { prefix[index + 1] = prefix[index] + Double(raw[index]) }
        var onset = [Double](repeating: 0, count: count)
        for index in 0..<count {
            let lower = max(0, index - radius)
            let upper = min(count, index + radius + 1)
            onset[index] = max(0, Double(raw[index]) - (prefix[upper] - prefix[lower]) / Double(upper - lower))
        }
        let mean = onset.reduce(0, +) / Double(count)
        let variance = onset.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(count)
        guard variance > 1e-10 else { return nil }
        let deviation = sqrt(variance)
        for index in onset.indices { onset[index] /= deviation }

        func correlation(_ lag: Int) -> Double {
            var sum = 0.0
            onset.withUnsafeBufferPointer { values in
                for index in 0..<(count - lag) { sum += values[index] * values[index + lag] }
            }
            return sum / Double(count - lag)
        }
        let zero = correlation(0)
        var scores: [Int: Double] = [:]
        var best = minimumLag
        var bestScore = -Double.infinity
        for lag in max(1, minimumLag - 1)...(maximumLag + 1) {
            try Task.checkCancellation()
            let value = correlation(lag)
            scores[lag] = value
            guard lag >= minimumLag, lag <= maximumLag else { continue }
            let bpm = 60 * frameRate / Double(lag)
            let prior = exp(-0.5 * pow(log2(bpm / 120) / 0.9, 2))
            if value * prior > bestScore {
                bestScore = value * prior
                best = lag
            }
        }
        guard zero > 0, let peak = scores[best], peak / zero > 0.12 else { return nil }
        var period = Double(best)
        if let left = scores[best - 1], let right = scores[best + 1] {
            let curvature = left - 2 * peak + right
            if curvature < 0 { period += min(0.5, max(-0.5, 0.5 * (left - right) / curvature)) }
        }

        // Ellis-style dynamic programming: each beat links back to the best predecessor 0.5–2 periods earlier.
        let tightness = 100.0
        var score = onset
        var backlink = [Int](repeating: -1, count: count)
        let low = Int((period / 2).rounded())
        let high = Int((period * 2).rounded())
        let costs = (low...high).map { lag in
            let penalty = log(Double(lag) / period)
            return tightness * penalty * penalty
        }
        for index in 0..<count {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            var bestPrevious = -1
            var bestValue = 0.0
            let lower = max(0, index - high)
            let upper = index - low
            if upper >= lower {
                for previous in lower...upper {
                    let value = score[previous] - costs[index - previous - low]
                    if value > bestValue {
                        bestValue = value
                        bestPrevious = previous
                    }
                }
            }
            score[index] = onset[index] + bestValue
            backlink[index] = bestPrevious
        }
        let tailStart = max(0, count - Int(period.rounded(.up)))
        guard var cursor = (tailStart..<count).max(by: { score[$0] < score[$1] }) else { return nil }
        var beats: [Int] = []
        while cursor >= 0 {
            beats.append(cursor)
            cursor = backlink[cursor]
        }
        beats.reverse()
        guard beats.count >= 2 else { return nil }
        // Refine each beat to the onset-weighted centre of its neighbourhood for sub-hop precision.
        let refined = beats.map { beat -> Double in
            var weight = 0.0
            var sum = 0.0
            for index in max(0, beat - 1)...min(count - 1, beat + 1) {
                weight += onset[index]
                sum += onset[index] * Double(index)
            }
            return weight > 0 ? sum / weight : Double(beat)
        }
        try Task.checkCancellation()
        return (period, refined)
    }
}

import CoreMedia
import Foundation

package enum ShotDetection {
    package enum Sensitivity: String, Sendable {
        case low, balanced, high

        // Provisional floors pending calibration on labelled footage.
        fileprivate var floors: (score: Double, blocks: Double) {
            switch self {
            case .low: (0.32, 0.18)
            case .balanced: (0.23, 0.13)
            case .high: (0.17, 0.09)
            }
        }
    }

    package struct Boundary: Sendable {
        package let sourceTime: CMTime
        package let score: Double
    }

    package struct Result: Sendable {
        package let sourceDuration: CMTime
        package let boundaries: [Boundary]
    }

    private static let cacheCandidateLimit = 16_384
    private static let cacheVersion: String = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS-\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)-1"
    }()

    private static func cacheKey(for fingerprint: SourceFingerprint) -> AnalysisCacheKey? {
        try? AnalysisCacheKey(source: fingerprint, featureID: "shots.heuristic", modelID: "native",
                              modelVersion: cacheVersion, parameters: [
                                "cadence": "all-source-frames",
                                "proxy": "\(SourceFrameReader.width)x\(SourceFrameReader.height)-neutral",
                              ], schemaVersion: 1)
    }

    /// Read-only lookup for already-detected shot boundaries in `AnalysisCache`, with zero video decoding.
    package static func cached(_ source: URL, sensitivity: Sensitivity = .balanced,
                               minimumShotDuration: Double = 0.5, cache: AnalysisCache? = .shared) -> Result? {
        guard minimumShotDuration.isFinite, minimumShotDuration >= 0,
              !MediaFormats.isMatroska(source),
              let cache,
              let fingerprint = SourceFingerprint(source),
              let key = cacheKey(for: fingerprint),
              let snapshot = try? cache.get([key], touchLRU: false),
              let data = snapshot.hits[key],
              let scores = try? JSONDecoder().decode(Scores.self, from: data),
              scores.isValid else {
            return nil
        }
        return scores.project(sensitivity, minimum: minimumShotDuration)
    }

    package static func detect(_ source: URL, sensitivity: Sensitivity = .balanced,
                               minimumShotDuration: Double = 0.5, cache: AnalysisCache? = .shared) async throws -> Result {
        try Task.checkCancellation()
        guard minimumShotDuration.isFinite, minimumShotDuration >= 0 else {
            throw LuttyError.message("Minimum shot duration must be a finite, nonnegative number of seconds.")
        }
        guard !MediaFormats.isMatroska(source) else {
            throw LuttyError.message("Shot detection requires a native video file. MKV is unsupported.")
        }
        // Time asleep doesn't count, or a scan would fail when the Mac wakes.
        let deadline = SuspendingClock.now + .seconds(120)
        let fingerprint = SourceFingerprint(source)
        let key = fingerprint.flatMap(cacheKey(for:))
        // Keep the generation from this pre-decode lookup even if a later clear invalidates it.
        let snapshot = key.flatMap { key in try? cache?.get([key]) }
        if let key, let data = snapshot?.hits[key],
           let scores = try? JSONDecoder().decode(Scores.self, from: data), scores.isValid {
            let result = scores.project(sensitivity, minimum: minimumShotDuration)
            try verifySource(source, fingerprint: fingerprint, deadline: deadline)
            return result
        }

        let scores = try await scan(source, deadline: deadline, on: MediaReaderQueue("shots.heuristic"))
        let result = scores.project(sensitivity, minimum: minimumShotDuration)
        // Skip oversized entries while retaining every detected candidate in the live result.
        let payload = scores.candidates.count <= cacheCandidateLimit && snapshot != nil
            ? try? JSONEncoder().encode(scores) : nil
        try verifySource(source, fingerprint: fingerprint, deadline: deadline)
        if let cache, let key, let payload, let snapshot {
            try? cache.put([(key, payload)], generation: snapshot.generation,
                           deadline: ContinuousClock.now + SuspendingClock.now.duration(to: deadline))
            try SourceFrameReader.checkActive(until: deadline)
        }
        return result
    }

    private static func verifySource(_ source: URL, fingerprint: SourceFingerprint?,
                                     deadline: SuspendingClock.Instant) throws {
        try SourceFrameReader.checkActive(until: deadline)
        guard SourceFingerprint(source) == fingerprint else {
            throw LuttyError.message("The video source changed during shot detection.")
        }
        try SourceFrameReader.checkActive(until: deadline)
    }

    private static func scan(_ source: URL, deadline: SuspendingClock.Instant,
                             on queue: isolated MediaReaderQueue) async throws -> Scores {
        var detector = Detector()
        let duration = try await SourceFrameReader.read(source, deadline: deadline, on: queue) { time, proxy in
            detector.append(time: time, proxy: proxy)
        }
        return Scores(duration: Timestamp(duration), candidates: detector.finish())
    }

    private struct Timestamp: Codable {
        let value: Int64
        let scale: Int32
        let flags: UInt32

        init(_ time: CMTime) {
            value = time.value
            scale = time.timescale
            flags = time.flags.rawValue
        }

        var time: CMTime { CMTime(value: value, timescale: scale, flags: CMTimeFlags(rawValue: flags), epoch: 0) }
    }

    private struct Candidate: Codable {
        let timestamp: Timestamp
        let score: Double
        let blocks: Double
    }

    private struct Scores: Codable {
        let duration: Timestamp
        let candidates: [Candidate]

        var isValid: Bool {
            let end = duration.time
            guard duration.scale > 0, end.isNumeric, end > .zero,
                  candidates.count <= ShotDetection.cacheCandidateLimit else { return false }
            var previous = CMTime.zero
            for candidate in candidates {
                let time = candidate.timestamp.time
                guard candidate.timestamp.scale > 0, time.isNumeric, time > previous, time < end,
                      (0...1).contains(candidate.score), (0...1).contains(candidate.blocks) else { return false }
                previous = time
            }
            return true
        }

        func project(_ sensitivity: Sensitivity, minimum: Double) -> Result {
            let end = duration.time
            let floors = sensitivity.floors
            var boundaries: [Boundary] = []
            for candidate in candidates where candidate.score >= floors.score && candidate.blocks >= floors.blocks {
                let time = candidate.timestamp.time
                guard time.seconds >= minimum, (end - time).seconds >= minimum else { continue }
                let boundary = Boundary(sourceTime: time, score: candidate.score)
                if let last = boundaries.last, (time - last.sourceTime).seconds < minimum {
                    // Keep the stronger nearby cut. Ties preserve the earlier source frame.
                    if boundary.score > last.score { boundaries[boundaries.count - 1] = boundary }
                } else {
                    boundaries.append(boundary)
                }
            }
            return Result(sourceDuration: end, boundaries: boundaries)
        }
    }

    private struct Features {
        // 8 columns × 6 rows of RGB means, and a coarse joint luma/chroma histogram.
        let blocks: [SIMD3<Int32>]
        let histogram: [Int]

        init(_ proxy: [UInt8]) {
            let width = SourceFrameReader.width
            let height = SourceFrameReader.height
            var blocks = [SIMD3<Int32>](repeating: .zero, count: 48)
            var histogram = [Int](repeating: 0, count: 128)
            for y in 0..<height {
                for x in 0..<width {
                    let offset = (y * width + x) * 4
                    let r = Int32(proxy[offset])
                    let g = Int32(proxy[offset + 1])
                    let b = Int32(proxy[offset + 2])
                    blocks[(y / 6) * 8 + x / 8] &+= SIMD3(r, g, b)
                    let luma = (54 * r + 183 * g + 19 * b) >> 8
                    let blueChroma = (b - luma + 256) >> 7
                    let redChroma = (r - luma + 256) >> 7
                    histogram[Int((luma >> 5) * 16 + blueChroma * 4 + redChroma)] += 1
                }
            }
            self.blocks = blocks
            self.histogram = histogram
        }

        func difference(from other: Features) -> Difference {
            var blockDelta = 0
            for (a, b) in zip(blocks, other.blocks) {
                let delta = a &- b
                blockDelta += Int(abs(delta.x) + abs(delta.y) + abs(delta.z))
            }
            let pixelCount = SourceFrameReader.width * SourceFrameReader.height
            let spatial = Double(blockDelta) / Double(pixelCount * 3 * 255)
            let histogramDelta = zip(histogram, other.histogram).reduce(0) { $0 + abs($1.0 - $1.1) }
            let distribution = Double(histogramDelta) / Double(pixelCount * 2)
            return Difference(score: 0.7 * spatial + 0.3 * distribution, blocks: spatial)
        }
    }

    private struct Difference {
        let score: Double
        let blocks: Double
    }

    private struct Observation {
        let time: CMTime
        let features: Features
        let difference: Difference?
        var bridged = false
    }

    private struct Detector {
        private static let radius = 15
        private static let flashLimit = CMTime(value: 3, timescale: 20)
        private var window: [Observation] = []
        private var pending = 0
        private var candidates: [Candidate] = []

        mutating func append(time: CMTime, proxy: [UInt8]) {
            let features = Features(proxy)
            let difference = window.last.map { features.difference(from: $0.features) }
            window.append(Observation(time: time, features: features, difference: difference))
            bridgeFlash()
            if window.count - pending > Self.radius {
                assessPending()
                if pending > Self.radius {
                    window.removeFirst()
                    pending -= 1
                }
            }
        }

        mutating func finish() -> [Candidate] {
            while pending < window.count { assessPending() }
            return candidates
        }

        private mutating func bridgeFlash() {
            let end = window.count - 1
            let floors = Sensitivity.high.floors
            guard end >= 2, let exit = window[end].difference,
                  exit.score >= floors.score, exit.blocks >= floors.blocks else { return }

            // Compare the returning frame with the one just before an excursion of up to three frames.
            for entry in max(1, end - 3)..<end {
                guard window[end].time - window[entry].time <= Self.flashLimit,
                      let enter = window[entry].difference,
                      enter.score >= floors.score, enter.blocks >= floors.blocks else { continue }
                let bridge = window[end].features.difference(from: window[entry - 1].features)
                if bridge.score <= 0.45 * min(enter.score, exit.score),
                   bridge.blocks <= 0.40 * min(enter.blocks, exit.blocks) {
                    for index in entry...end { window[index].bridged = true }
                    break
                }
            }
        }

        private mutating func assessPending() {
            let index = pending
            pending += 1
            let sample = window[index]
            let floors = Sensitivity.high.floors
            guard !sample.bridged, let difference = sample.difference,
                  difference.score >= floors.score, difference.blocks >= floors.blocks else { return }

            let local = max(0, index - Self.radius)...min(window.count - 1, index + Self.radius)
            let neighbours = local.compactMap { offset -> Double? in
                guard offset != index, !window[offset].bridged else { return nil }
                return window[offset].difference?.score
            }
            let baseline = median(neighbours)
            let mad = median(neighbours.map { abs($0 - baseline) })
            guard difference.score - baseline >= max(0.07, 3.5 * 1.4826 * mad) else { return }
            candidates.append(Candidate(timestamp: Timestamp(sample.time), score: difference.score,
                                        blocks: difference.blocks))
        }

        private func median(_ values: [Double]) -> Double {
            guard !values.isEmpty else { return 0 }
            let sorted = values.sorted()
            return (sorted[sorted.count / 2] + sorted[(sorted.count - 1) / 2]) / 2
        }
    }
}

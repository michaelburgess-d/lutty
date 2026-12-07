import Foundation

/// Interpolation curve between a keyframe and the next keyframe on a `KeyframedTrack`.
public enum KeyframeEasing: String, Codable, CaseIterable, Hashable, Sendable {
    case linear
    case easeIn
    case easeOut
    case easeInOut
    /// Monotonic Fritsch–Carlson cubic Hermite spline (C1 continuous, zero overshoot).
    case smooth
    /// Step hold: retains the starting keyframe's value until the next keyframe time.
    case hold

    public var displayName: String {
        switch self {
        case .linear: "Linear"
        case .easeIn: "Ease In"
        case .easeOut: "Ease Out"
        case .easeInOut: "Ease In & Out"
        case .smooth: "Smooth"
        case .hold: "Hold"
        }
    }
}

/// A single time-stamped scalar control point on a `KeyframedTrack`.
public struct Keyframe: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var time: Double
    public var value: Double
    public var easing: KeyframeEasing

    public init(
        id: UUID = UUID(),
        time: Double,
        value: Double,
        easing: KeyframeEasing = .smooth
    ) {
        self.id = id
        self.time = time
        self.value = value
        self.easing = easing
    }

    private enum CodingKeys: String, CodingKey {
        case id, time, value, easing
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        time = try container.decode(Double.self, forKey: .time)
        value = try container.decode(Double.self, forKey: .value)
        easing = try container.decodeIfPresent(KeyframeEasing.self, forKey: .easing) ?? .smooth
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(time, forKey: .time)
        try container.encode(value, forKey: .value)
        if easing != .smooth {
            try container.encode(easing, forKey: .easing)
        }
    }
}

/// Ordered sequence of scalar keyframes with deterministic evaluation and time-remapping.
public struct KeyframedTrack: Codable, Equatable, Hashable, Sendable {
    public var keyframes: [Keyframe]

    public init(keyframes: [Keyframe] = []) {
        self.keyframes = Self.normalized(keyframes)
    }

    private enum CodingKeys: String, CodingKey {
        case keyframes
    }

    public init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self) {
            let raw = try container.decodeIfPresent([Keyframe].self, forKey: .keyframes) ?? []
            keyframes = Self.normalized(raw)
        } else {
            let single = try decoder.singleValueContainer()
            let raw = try single.decode([Keyframe].self)
            keyframes = Self.normalized(raw)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(keyframes, forKey: .keyframes)
    }

    public var isEmpty: Bool { keyframes.isEmpty }

    public var times: [Double] { keyframes.map(\.time) }

    /// Evaluates the track at `time` (in seconds), returning `defaultValue` when the track is empty
    /// or `time` is non-finite. Holds endpoint values before the first and after the last keyframe.
    public func evaluate(at time: Double, defaultValue: Double) -> Double {
        guard !keyframes.isEmpty, time.isFinite else { return defaultValue }
        let ordered = isSorted ? keyframes : Self.normalized(keyframes)
        guard let first = ordered.first, let last = ordered.last else { return defaultValue }
        if ordered.count == 1 || time <= first.time {
            return first.value
        }
        if time >= last.time {
            return last.value
        }

        // Binary search for segment [lo, lo + 1] such that ordered[lo].time <= time < ordered[lo + 1].time.
        var lo = 0
        var hi = ordered.count - 1
        while lo + 1 < hi {
            let mid = (lo + hi) >> 1
            if ordered[mid].time <= time {
                lo = mid
            } else {
                hi = mid
            }
        }

        let k0 = ordered[lo]
        let k1 = ordered[lo + 1]
        let dt = k1.time - k0.time
        guard dt > 1e-12 else {
            return k0.easing == .hold ? k0.value : k1.value
        }

        let u = min(1.0, max(0.0, (time - k0.time) / dt))
        switch k0.easing {
        case .hold:
            return k0.value
        case .linear:
            return k0.value + (k1.value - k0.value) * u
        case .easeIn:
            let t = u * u * u
            return k0.value + (k1.value - k0.value) * t
        case .easeOut:
            let inv = 1.0 - u
            let t = 1.0 - inv * inv * inv
            return k0.value + (k1.value - k0.value) * t
        case .easeInOut:
            let t = u * u * (3.0 - 2.0 * u)
            return k0.value + (k1.value - k0.value) * t
        case .smooth:
            return Self.evaluateSmoothSegment(in: ordered, index: lo, u: u, dt: dt)
        }
    }

    /// Inserts or updates a keyframe at `time`. If an existing keyframe lies within `tolerance` seconds,
    /// that nearest keyframe is updated in place (preserving its `id`).
    public mutating func setKeyframe(
        at time: Double,
        value: Double,
        easing: KeyframeEasing = .smooth,
        tolerance: Double = 0.02
    ) {
        guard time.isFinite, value.isFinite else { return }
        let tol = tolerance.isFinite ? max(0.0, tolerance) : 0.02
        if let existingIndex = nearestIndex(to: time, tolerance: tol) {
            keyframes[existingIndex].time = time
            keyframes[existingIndex].value = value
            keyframes[existingIndex].easing = easing
        } else {
            keyframes.append(Keyframe(time: time, value: value, easing: easing))
        }
        keyframes.sort { $0.time < $1.time }
    }

    /// Removes the keyframe with the specified identifier.
    public mutating func removeKeyframe(id: UUID) {
        keyframes.removeAll { $0.id == id }
    }

    /// Removes the nearest keyframe within `tolerance` seconds of `time`, if any.
    public mutating func removeKeyframe(near time: Double, tolerance: Double = 0.02) {
        guard time.isFinite else { return }
        let tol = tolerance.isFinite ? max(0.0, tolerance) : 0.02
        if let index = nearestIndex(to: time, tolerance: tol) {
            keyframes.remove(at: index)
        }
    }

    /// Remaps all keyframe timestamps through `map` (used for timeline cuts, trims, and speed changes).
    /// Keyframes for which `map` returns `nil` or a non-finite time are removed.
    public mutating func retime(using map: (Double) -> Double?) {
        var remapped: [Keyframe] = []
        remapped.reserveCapacity(keyframes.count)
        for var kf in keyframes {
            guard let mapped = map(kf.time), mapped.isFinite else { continue }
            kf.time = mapped
            remapped.append(kf)
        }
        keyframes = Self.normalized(remapped)
    }

    /// Removes all keyframes from the track.
    public mutating func clear() {
        keyframes.removeAll()
    }

    // MARK: - Internals

    private var isSorted: Bool {
        guard keyframes.count > 1 else { return true }
        for index in 1..<keyframes.count {
            if keyframes[index].time < keyframes[index - 1].time {
                return false
            }
        }
        return true
    }

    private func nearestIndex(to time: Double, tolerance: Double) -> Int? {
        var bestIndex: Int?
        var bestDistance = tolerance
        for (index, kf) in keyframes.enumerated() {
            let d = abs(kf.time - time)
            if d <= bestDistance {
                bestDistance = d
                bestIndex = index
            }
        }
        return bestIndex
    }

    private static func normalized(_ input: [Keyframe]) -> [Keyframe] {
        let valid = input.filter { $0.time.isFinite && $0.value.isFinite }
            .sorted { $0.time < $1.time }
        guard valid.count > 1 else { return valid }
        var deduped: [Keyframe] = []
        deduped.reserveCapacity(valid.count)
        for kf in valid {
            if let last = deduped.last, abs(kf.time - last.time) <= 1e-6 {
                deduped[deduped.count - 1] = kf
            } else {
                deduped.append(kf)
            }
        }
        return deduped
    }

    /// Monotonic Fritsch–Carlson cubic Hermite evaluation on segment `[index, index + 1]`.
    /// Clamped zero-slope endpoints keep 2-keyframe tracks smoothly eased with zero overshoot,
    /// while interior points use Brodlie weighted harmonic tangents clamped to the Fritsch–Carlson
    /// monotonicity circle (`alpha^2 + beta^2 <= 9`), guaranteeing no overshoot on any interval.
    private static func evaluateSmoothSegment(
        in points: [Keyframe],
        index: Int,
        u: Double,
        dt: Double
    ) -> Double {
        let count = points.count
        guard count >= 2, index >= 0, index + 1 < count else {
            return points[min(max(0, index), max(0, count - 1))].value
        }

        let segmentCount = count - 1
        var h = [Double](repeating: 0, count: segmentCount)
        var delta = [Double](repeating: 0, count: segmentCount)
        for k in 0..<segmentCount {
            let span = points[k + 1].time - points[k].time
            h[k] = span
            delta[k] = span > 1e-12 ? (points[k + 1].value - points[k].value) / span : 0
        }

        // Initial tangents: zero-slope endpoints for gentle ease-in/out; weighted harmonic interior tangents.
        var m = [Double](repeating: 0, count: count)
        if count > 2 {
            for k in 1..<(count - 1) {
                if points[k - 1].easing == .hold {
                    m[k] = 0
                    continue
                }
                let d0 = delta[k - 1]
                let d1 = delta[k]
                if d0 * d1 <= 0 {
                    m[k] = 0
                } else {
                    let w1 = 2.0 * h[k] + h[k - 1]
                    let w2 = h[k] + 2.0 * h[k - 1]
                    m[k] = (w1 + w2) / (w1 / d0 + w2 / d1)
                }
            }
        }

        // Fritsch–Carlson monotonicity enforcement across all segments.
        for k in 0..<segmentCount {
            let dk = delta[k]
            if abs(dk) <= 1e-12 {
                m[k] = 0
                m[k + 1] = 0
            } else {
                var alpha = m[k] / dk
                var beta = m[k + 1] / dk
                if alpha < 0 {
                    m[k] = 0
                    alpha = 0
                }
                if beta < 0 {
                    m[k + 1] = 0
                    beta = 0
                }
                let r2 = alpha * alpha + beta * beta
                if r2 > 9.0 {
                    let tau = 3.0 / r2.squareRoot()
                    m[k] = tau * alpha * dk
                    m[k + 1] = tau * beta * dk
                }
            }
        }

        let u2 = u * u
        let u3 = u2 * u
        let h00 = 2.0 * u3 - 3.0 * u2 + 1.0
        let h10 = u3 - 2.0 * u2 + u
        let h01 = -2.0 * u3 + 3.0 * u2
        let h11 = u3 - u2

        let y0 = points[index].value
        let y1 = points[index + 1].value
        let result = h00 * y0 + h10 * dt * m[index] + h01 * y1 + h11 * dt * m[index + 1]
        let lower = min(y0, y1)
        let upper = max(y0, y1)
        return min(upper, max(lower, result))
    }
}

import CoreGraphics
import Foundation

/// Curated 1-click clip motion presets. Applying a preset populates editable keyframes on `ClipMotion`.
public enum ClipMotionPreset: String, Codable, CaseIterable, Hashable, Sendable {
    case none
    case kenBurnsIn
    case kenBurnsOut
    case driftLeft
    case driftRight
    case punchIn
    case dynamicZoom
    case followSubject

    public var displayName: String {
        switch self {
        case .none: "None"
        case .kenBurnsIn: "Ken Burns In"
        case .kenBurnsOut: "Ken Burns Out"
        case .driftLeft: "Drift Left"
        case .driftRight: "Drift Right"
        case .punchIn: "Punch In"
        case .dynamicZoom: "Dynamic Zoom"
        case .followSubject: "Follow Subject"
        }
    }
}

/// Evaluated per-frame clip transform sample folded into `FrameTransformStack`.
/// Pan coordinates are normalized fractions of the cropped output frame in Core Image y-up space
/// (`+panX` shifts the image right; `+panY` shifts the image up).
public struct ClipMotionSample: Equatable, Hashable, Sendable {
    public static let identity = ClipMotionSample()

    public var scale: Double
    public var panX: Double
    public var panY: Double
    public var rotationDegrees: Double
    public var opacity: Double
    public var autoEdgeClamp: Bool

    public init(
        scale: Double = 1.0,
        panX: Double = 0.0,
        panY: Double = 0.0,
        rotationDegrees: Double = 0.0,
        opacity: Double = 1.0,
        autoEdgeClamp: Bool = true
    ) {
        self.scale = scale
        self.panX = panX
        self.panY = panY
        self.rotationDegrees = rotationDegrees
        self.opacity = opacity
        self.autoEdgeClamp = autoEdgeClamp
    }

    public var isIdentity: Bool {
        abs(scale - 1.0) <= 1e-6 &&
            abs(panX) <= 1e-6 &&
            abs(panY) <= 1e-6 &&
            abs(rotationDegrees) <= 1e-6 &&
            abs(opacity - 1.0) <= 1e-6
    }

    /// True when spatial transform (scale, pan, rotation) is identity, ignoring opacity.
    public var isSpatialIdentity: Bool {
        abs(scale - 1.0) <= 1e-6 &&
            abs(panX) <= 1e-6 &&
            abs(panY) <= 1e-6 &&
            abs(rotationDegrees) <= 1e-6
    }

    /// Composes another transform sample (such as procedural Camera Shake or Zoom Pulse offsets)
    /// onto this sample for single-pass evaluation inside `FrameTransformStack`.
    public func combining(_ other: ClipMotionSample) -> ClipMotionSample {
        if other.isIdentity { return self }
        if isIdentity { return other }
        return ClipMotionSample(
            scale: ClipMotion.clamp(scale * other.scale, to: ClipMotion.scaleRange, default: 1.0),
            panX: ClipMotion.clamp(panX + other.panX, to: ClipMotion.panRange, default: 0.0),
            panY: ClipMotion.clamp(panY + other.panY, to: ClipMotion.panRange, default: 0.0),
            rotationDegrees: ClipMotion.clamp(rotationDegrees + other.rotationDegrees, to: ClipMotion.rotationRange, default: 0.0),
            opacity: ClipMotion.clamp(opacity * other.opacity, to: ClipMotion.opacityRange, default: 1.0),
            autoEdgeClamp: autoEdgeClamp || other.autoEdgeClamp
        )
    }
}

/// Keyframed per-clip transform motion (scale, pan, rotation, opacity) plus edge-clamp safety.
public struct ClipMotion: Codable, Equatable, Hashable, Sendable {
    public static let scaleRange: ClosedRange<Double> = 0.25...4.0
    public static let panRange: ClosedRange<Double> = -1.0...1.0
    public static let rotationRange: ClosedRange<Double> = -180.0...180.0
    public static let opacityRange: ClosedRange<Double> = 0.0...1.0

    public var preset: ClipMotionPreset
    public var scale: KeyframedTrack
    public var panX: KeyframedTrack
    public var panY: KeyframedTrack
    public var rotationDegrees: KeyframedTrack
    public var opacity: KeyframedTrack
    public var autoEdgeClamp: Bool

    public init(
        preset: ClipMotionPreset = .none,
        scale: KeyframedTrack = .init(),
        panX: KeyframedTrack = .init(),
        panY: KeyframedTrack = .init(),
        rotationDegrees: KeyframedTrack = .init(),
        opacity: KeyframedTrack = .init(),
        autoEdgeClamp: Bool = true
    ) {
        self.preset = preset
        self.scale = scale
        self.panX = panX
        self.panY = panY
        self.rotationDegrees = rotationDegrees
        self.opacity = opacity
        self.autoEdgeClamp = autoEdgeClamp
    }

    private enum CodingKeys: String, CodingKey {
        case preset, scale, panX, panY, rotationDegrees, opacity, autoEdgeClamp
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        preset = try container.decodeIfPresent(ClipMotionPreset.self, forKey: .preset) ?? .none
        scale = try container.decodeIfPresent(KeyframedTrack.self, forKey: .scale) ?? .init()
        panX = try container.decodeIfPresent(KeyframedTrack.self, forKey: .panX) ?? .init()
        panY = try container.decodeIfPresent(KeyframedTrack.self, forKey: .panY) ?? .init()
        rotationDegrees = try container.decodeIfPresent(KeyframedTrack.self, forKey: .rotationDegrees) ?? .init()
        opacity = try container.decodeIfPresent(KeyframedTrack.self, forKey: .opacity) ?? .init()
        autoEdgeClamp = try container.decodeIfPresent(Bool.self, forKey: .autoEdgeClamp) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if preset != .none { try container.encode(preset, forKey: .preset) }
        if !scale.isEmpty { try container.encode(scale, forKey: .scale) }
        if !panX.isEmpty { try container.encode(panX, forKey: .panX) }
        if !panY.isEmpty { try container.encode(panY, forKey: .panY) }
        if !rotationDegrees.isEmpty { try container.encode(rotationDegrees, forKey: .rotationDegrees) }
        if !opacity.isEmpty { try container.encode(opacity, forKey: .opacity) }
        if !autoEdgeClamp { try container.encode(false, forKey: .autoEdgeClamp) }
    }

    public var hasKeyframes: Bool {
        !scale.isEmpty || !panX.isEmpty || !panY.isEmpty || !rotationDegrees.isEmpty || !opacity.isEmpty
    }

    public var isNeutral: Bool {
        preset == .none && !hasKeyframes
    }

    /// Sorted, deduplicated list of all keyframe timestamps across all motion tracks.
    public var allKeyframeTimes: [Double] {
        let combined = (scale.times + panX.times + panY.times + rotationDegrees.times + opacity.times)
            .filter(\.isFinite)
            .sorted()
        guard !combined.isEmpty else { return [] }
        var unique: [Double] = [combined[0]]
        for t in combined.dropFirst() {
            if let last = unique.last, abs(t - last) > 1e-4 {
                unique.append(t)
            }
        }
        return unique
    }

    /// Evaluates all tracks at `time` (in seconds), clamping every channel to its documented range.
    public func sample(at time: Double) -> ClipMotionSample {
        guard hasKeyframes else {
            return ClipMotionSample(autoEdgeClamp: autoEdgeClamp)
        }
        return ClipMotionSample(
            scale: Self.clamp(scale.evaluate(at: time, defaultValue: 1.0), to: Self.scaleRange, default: 1.0),
            panX: Self.clamp(panX.evaluate(at: time, defaultValue: 0.0), to: Self.panRange, default: 0.0),
            panY: Self.clamp(panY.evaluate(at: time, defaultValue: 0.0), to: Self.panRange, default: 0.0),
            rotationDegrees: Self.clamp(rotationDegrees.evaluate(at: time, defaultValue: 0.0), to: Self.rotationRange, default: 0.0),
            opacity: Self.clamp(opacity.evaluate(at: time, defaultValue: 1.0), to: Self.opacityRange, default: 1.0),
            autoEdgeClamp: autoEdgeClamp
        )
    }

    /// Remaps all keyframe timestamps across every track through `map`.
    public mutating func retime(using map: (Double) -> Double?) {
        scale.retime(using: map)
        panX.retime(using: map)
        panY.retime(using: map)
        rotationDegrees.retime(using: map)
        opacity.retime(using: map)
    }

    /// Builds an editable keyframed `ClipMotion` for a 1-click preset.
    public static func makePreset(
        _ preset: ClipMotionPreset,
        duration: Double,
        playhead: Double = 0
    ) -> ClipMotion {
        let safeDuration = (duration.isFinite && duration > 0.05) ? duration : 3.0
        let safePlayhead = playhead.isFinite ? min(max(0.0, playhead), safeDuration) : 0.0

        var motion = ClipMotion(preset: preset, autoEdgeClamp: true)
        switch preset {
        case .none:
            return ClipMotion()
        case .kenBurnsIn:
            motion.scale.setKeyframe(at: 0, value: 1.0, easing: .smooth)
            motion.scale.setKeyframe(at: safeDuration, value: 1.15, easing: .smooth)
        case .kenBurnsOut:
            motion.scale.setKeyframe(at: 0, value: 1.15, easing: .smooth)
            motion.scale.setKeyframe(at: safeDuration, value: 1.0, easing: .smooth)
        case .driftLeft:
            motion.scale.setKeyframe(at: 0, value: 1.12, easing: .linear)
            motion.scale.setKeyframe(at: safeDuration, value: 1.12, easing: .linear)
            motion.panX.setKeyframe(at: 0, value: 0.05, easing: .smooth)
            motion.panX.setKeyframe(at: safeDuration, value: -0.05, easing: .smooth)
        case .driftRight:
            motion.scale.setKeyframe(at: 0, value: 1.12, easing: .linear)
            motion.scale.setKeyframe(at: safeDuration, value: 1.12, easing: .linear)
            motion.panX.setKeyframe(at: 0, value: -0.05, easing: .smooth)
            motion.panX.setKeyframe(at: safeDuration, value: 0.05, easing: .smooth)
        case .punchIn:
            let ramp = min(0.15, safeDuration * 0.5)
            let t0 = min(safePlayhead, max(0.0, safeDuration - ramp))
            let t1 = min(safeDuration, t0 + ramp)
            motion.scale.setKeyframe(at: t0, value: 1.0, easing: .easeOut)
            motion.scale.setKeyframe(at: t1, value: 1.24, easing: .hold)
        case .dynamicZoom:
            motion.scale.setKeyframe(at: 0, value: 1.05, easing: .smooth)
            motion.scale.setKeyframe(at: safeDuration, value: 1.22, easing: .smooth)
            motion.panX.setKeyframe(at: 0, value: -0.03, easing: .smooth)
            motion.panX.setKeyframe(at: safeDuration, value: 0.03, easing: .smooth)
            motion.panY.setKeyframe(at: 0, value: -0.02, easing: .smooth)
            motion.panY.setKeyframe(at: safeDuration, value: 0.02, easing: .smooth)
        case .followSubject:
            break
        }
        return motion
    }

    /// Builds a `.dynamicZoom` motion animating smoothly from `startRect` to `endRect`
    /// (normalized framing rectangles in `[0, 1]^2`, lower-left y-up coordinates).
    public static func makeDynamicZoom(
        startRect: CGRect,
        endRect: CGRect,
        duration: Double
    ) -> ClipMotion {
        let safeDuration = (duration.isFinite && duration > 0.05) ? duration : 3.0
        func params(for rect: CGRect) -> (scale: Double, panX: Double, panY: Double) {
            let w = rect.width.isFinite && rect.width > 1e-4 ? Double(rect.width) : 1.0
            let h = rect.height.isFinite && rect.height > 1e-4 ? Double(rect.height) : 1.0
            let s = clamp(1.0 / max(w, h), to: scaleRange, default: 1.0)
            let cx = rect.midX.isFinite ? Double(rect.midX) : 0.5
            let cy = rect.midY.isFinite ? Double(rect.midY) : 0.5
            let px = clamp(-(cx - 0.5) * s, to: panRange, default: 0.0)
            let py = clamp(-(cy - 0.5) * s, to: panRange, default: 0.0)
            return (s, px, py)
        }
        let a = params(for: startRect)
        let b = params(for: endRect)
        var motion = ClipMotion(preset: .dynamicZoom, autoEdgeClamp: true)
        motion.scale.setKeyframe(at: 0, value: a.scale, easing: .smooth)
        motion.scale.setKeyframe(at: safeDuration, value: b.scale, easing: .smooth)
        motion.panX.setKeyframe(at: 0, value: a.panX, easing: .smooth)
        motion.panX.setKeyframe(at: safeDuration, value: b.panX, easing: .smooth)
        motion.panY.setKeyframe(at: 0, value: a.panY, easing: .smooth)
        motion.panY.setKeyframe(at: safeDuration, value: b.panY, easing: .smooth)
        return motion
    }

    static func clamp(_ value: Double, to range: ClosedRange<Double>, default fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(range.upperBound, max(range.lowerBound, value))
    }
}

/// Time-stamped normalized subject observation consumed by `SubjectFollowSolver`.
/// `box` follows `ObjectBox` convention: normalized `[0, 1]^2` with top-left origin.
public struct SubjectTrackSample: Codable, Equatable, Hashable, Sendable {
    public var time: Double
    public var box: ObjectBox
    public var confidence: Double

    public init(time: Double, box: ObjectBox, confidence: Double = 1.0) {
        self.time = time
        self.box = box
        self.confidence = confidence
    }

    public init(time: Double, rect: CGRect, confidence: Double = 1.0) {
        self.init(time: time, box: ObjectBox(rect), confidence: confidence)
    }
}

/// Solves a smooth, critically damped, decimated `ClipMotion` (`preset = .followSubject`)
/// from an `ObjectTrackRef` or dense `[SubjectTrackSample]` series so a moving subject
/// stays comfortably centred without jitter or exposed frame edges.
public enum SubjectFollowSolver {
    public struct Options: Equatable, Hashable, Sendable {
        /// Source frame width/height aspect ratio (default 16:9).
        public var sourceAspectRatio: Double
        /// Optional target delivery aspect ratio (e.g. `9.0 / 16.0` for vertical reframing).
        public var targetAspectRatio: Double?
        /// Minimum scale floor providing pan headroom around the subject.
        public var baseScale: Double
        /// Maximum scale ceiling when auto-zooming on small subjects.
        public var maxScale: Double
        /// Desired fraction of frame height/width the subject should comfortably occupy when `autoZoomToSubject` is enabled.
        public var targetFillFraction: Double
        /// Gently adapts zoom so smaller subjects remain prominent without pumping.
        public var autoZoomToSubject: Bool
        /// Critically damped spring smoothing time constant in seconds (higher = smoother, heavier camera).
        public var dampingTime: Double
        /// Internal uniform solver sample rate in Hz.
        public var sampleRate: Double
        /// Ramer–Douglas–Peucker decimation tolerance for emitted keyframes.
        public var decimationTolerance: Double
        /// Keeps `autoEdgeClamp` active on the produced `ClipMotion`.
        public var autoEdgeClamp: Bool

        public init(
            sourceAspectRatio: Double = 16.0 / 9.0,
            targetAspectRatio: Double? = nil,
            baseScale: Double = 1.25,
            maxScale: Double = 2.0,
            targetFillFraction: Double = 0.45,
            autoZoomToSubject: Bool = true,
            dampingTime: Double = 0.35,
            sampleRate: Double = 30.0,
            decimationTolerance: Double = 0.004,
            autoEdgeClamp: Bool = true
        ) {
            self.sourceAspectRatio = sourceAspectRatio
            self.targetAspectRatio = targetAspectRatio
            self.baseScale = baseScale
            self.maxScale = maxScale
            self.targetFillFraction = targetFillFraction
            self.autoZoomToSubject = autoZoomToSubject
            self.dampingTime = dampingTime
            self.sampleRate = sampleRate
            self.decimationTolerance = decimationTolerance
            self.autoEdgeClamp = autoEdgeClamp
        }
    }

    /// Solves follow-subject motion directly from Lutty's persisted `ObjectTrackRef`.
    public static func solve(
        track: ObjectTrackRef,
        options: Options = .init()
    ) -> ClipMotion {
        let samples = track.keyframes.map { keyframe in
            SubjectTrackSample(time: keyframe.sourceTime, box: keyframe.bounds, confidence: 1.0)
        }
        return solve(samples: samples, options: options)
    }

    /// Solves follow-subject motion from arbitrary time-stamped subject bounding boxes.
    public static func solve(
        samples: [SubjectTrackSample],
        options: Options = .init()
    ) -> ClipMotion {
        let valid = samples
            .filter { $0.time.isFinite && $0.box.isValid && (!$0.confidence.isFinite || $0.confidence > 0.05) }
            .sorted { $0.time < $1.time }

        var motion = ClipMotion(preset: .followSubject, autoEdgeClamp: options.autoEdgeClamp)
        guard let first = valid.first, let last = valid.last else {
            return motion
        }

        let srcAspect = (options.sourceAspectRatio.isFinite && options.sourceAspectRatio > 0.1)
            ? options.sourceAspectRatio : (16.0 / 9.0)

        // Aspect ratio crop mismatch gives extra horizontal (e.g. 16:9 -> 9:16) or vertical headroom,
        // or requires slightly higher scale when zooming within a fixed canvas.
        let aspectScaleBoost: Double
        if let target = options.targetAspectRatio, target.isFinite, target > 0.1 {
            let ratio = max(srcAspect / target, target / srcAspect)
            aspectScaleBoost = min(1.5, 1.0 + max(0.0, ratio - 1.0) * 0.18)
        } else {
            aspectScaleBoost = 1.0
        }

        let minScale = ClipMotion.clamp(max(1.0, options.baseScale * aspectScaleBoost), to: ClipMotion.scaleRange, default: 1.25)
        let maxScale = ClipMotion.clamp(max(minScale, options.maxScale), to: ClipMotion.scaleRange, default: 2.0)
        let fillTarget = min(0.85, max(0.15, options.targetFillFraction.isFinite ? options.targetFillFraction : 0.45))

        func targetState(for box: ObjectBox) -> (panX: Double, panY: Double, scale: Double) {
            // ObjectBox uses top-left origin; ClipMotion uses lower-left (y-up) origin.
            let cx = min(1.0, max(0.0, box.x + box.width * 0.5))
            let cyYUp = min(1.0, max(0.0, 1.0 - (box.y + box.height * 0.5)))

            var desiredScale = minScale
            if options.autoZoomToSubject {
                let subjectExtent = max(box.width, box.height)
                if subjectExtent > 0.02 {
                    let ideal = fillTarget / subjectExtent
                    // Blend gently so minor box-size noise never causes zoom pumping.
                    desiredScale = min(maxScale, max(minScale, minScale + (ideal - minScale) * 0.45))
                }
            }

            // To bring source point (cx, cyYUp) to output centre (0.5, 0.5):
            // pan = -(c - 0.5) * scale, clamped to safe edge margin ±(scale - 1) / 2 when autoEdgeClamp is on.
            let rawPanX = -(cx - 0.5) * desiredScale
            let rawPanY = -(cyYUp - 0.5) * desiredScale
            let maxSafePan = options.autoEdgeClamp ? max(0.0, (desiredScale - 1.0) * 0.5) : 1.0
            let panX = ClipMotion.clamp(rawPanX, to: -maxSafePan...maxSafePan, default: 0.0)
            let panY = ClipMotion.clamp(rawPanY, to: -maxSafePan...maxSafePan, default: 0.0)
            return (panX, panY, desiredScale)
        }

        if valid.count == 1 || last.time - first.time <= 1e-4 {
            let state = targetState(for: first.box)
            motion.scale.setKeyframe(at: first.time, value: state.scale, easing: .smooth)
            motion.panX.setKeyframe(at: first.time, value: state.panX, easing: .smooth)
            motion.panY.setKeyframe(at: first.time, value: state.panY, easing: .smooth)
            return motion
        }

        // Uniformly resample raw observations and pass through an exact critically damped spring.
        let hz = min(120.0, max(5.0, options.sampleRate.isFinite ? options.sampleRate : 30.0))
        let dt = 1.0 / hz
        let duration = last.time - first.time
        let stepCount = max(2, min(18_000, Int(ceil(duration * hz)) + 1))

        let damping = max(0.05, options.dampingTime.isFinite ? options.dampingTime : 0.35)
        let omega = 2.0 / damping
        let scaleOmega = 2.0 / max(damping * 1.6, 0.25) // Slower damping on scale avoids zoom breathing.

        let initial = targetState(for: first.box)
        var curPanX = initial.panX, velPanX = 0.0
        var curPanY = initial.panY, velPanY = 0.0
        var curScale = initial.scale, velScale = 0.0

        var panXSeries: [(Double, Double)] = []
        var panYSeries: [(Double, Double)] = []
        var scaleSeries: [(Double, Double)] = []
        panXSeries.reserveCapacity(stepCount)
        panYSeries.reserveCapacity(stepCount)
        scaleSeries.reserveCapacity(stepCount)

        var cursor = 0
        for step in 0..<stepCount {
            let t = step == stepCount - 1 ? last.time : min(last.time, first.time + Double(step) * dt)
            while cursor + 1 < valid.count - 1 && valid[cursor + 1].time < t {
                cursor += 1
            }
            let rawBox = interpolatedBox(in: valid, cursor: cursor, at: t)
            let target = targetState(for: rawBox)

            if step > 0 {
                let stepDT = max(1e-6, t - panXSeries[step - 1].0)
                (curPanX, velPanX) = stepCriticallyDamped(current: curPanX, velocity: velPanX, target: target.panX, omega: omega, dt: stepDT)
                (curPanY, velPanY) = stepCriticallyDamped(current: curPanY, velocity: velPanY, target: target.panY, omega: omega, dt: stepDT)
                (curScale, velScale) = stepCriticallyDamped(current: curScale, velocity: velScale, target: target.scale, omega: scaleOmega, dt: stepDT)
            }

            let clampedScale = ClipMotion.clamp(curScale, to: minScale...maxScale, default: minScale)
            let maxSafePan = options.autoEdgeClamp ? max(0.0, (clampedScale - 1.0) * 0.5) : 1.0
            let clampedPanX = ClipMotion.clamp(curPanX, to: -maxSafePan...maxSafePan, default: 0.0)
            let clampedPanY = ClipMotion.clamp(curPanY, to: -maxSafePan...maxSafePan, default: 0.0)

            panXSeries.append((t, clampedPanX))
            panYSeries.append((t, clampedPanY))
            scaleSeries.append((t, clampedScale))
        }

        let tol = max(1e-4, options.decimationTolerance.isFinite ? options.decimationTolerance : 0.004)
        for (t, v) in decimate(panXSeries, tolerance: tol) {
            motion.panX.setKeyframe(at: t, value: v, easing: .smooth, tolerance: 1e-4)
        }
        for (t, v) in decimate(panYSeries, tolerance: tol) {
            motion.panY.setKeyframe(at: t, value: v, easing: .smooth, tolerance: 1e-4)
        }
        for (t, v) in decimate(scaleSeries, tolerance: tol * 2.0) {
            motion.scale.setKeyframe(at: t, value: v, easing: .smooth, tolerance: 1e-4)
        }
        return motion
    }

    private static func interpolatedBox(
        in sorted: [SubjectTrackSample],
        cursor: Int,
        at time: Double
    ) -> ObjectBox {
        let a = sorted[cursor]
        guard cursor + 1 < sorted.count else { return a.box }
        let b = sorted[cursor + 1]
        let span = b.time - a.time
        guard span > 1e-9 else { return a.box }
        let u = min(1.0, max(0.0, (time - a.time) / span))
        return ObjectBox(
            x: a.box.x + (b.box.x - a.box.x) * u,
            y: a.box.y + (b.box.y - a.box.y) * u,
            width: a.box.width + (b.box.width - a.box.width) * u,
            height: a.box.height + (b.box.height - a.box.height) * u
        )
    }

    /// Exact analytical critically damped spring integration (unconditionally stable, zero overshoot).
    private static func stepCriticallyDamped(
        current: Double,
        velocity: Double,
        target: Double,
        omega: Double,
        dt: Double
    ) -> (value: Double, velocity: Double) {
        let x = current - target
        let expTerm = exp(-omega * dt)
        let temp = (velocity + omega * x) * dt
        let nextX = (x + temp) * expTerm
        let nextV = (velocity - omega * temp) * expTerm
        return (target + nextX, nextV)
    }

    /// Ramer–Douglas–Peucker decimation preserving endpoints and peak value deviations.
    private static func decimate(
        _ points: [(Double, Double)],
        tolerance: Double
    ) -> [(Double, Double)] {
        guard points.count > 2 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true

        var stack: [(Int, Int)] = [(0, points.count - 1)]
        while let (start, end) = stack.popLast() {
            guard end - start > 1 else { continue }
            let t0 = points[start].0, v0 = points[start].1
            let t1 = points[end].0, v1 = points[end].1
            let span = t1 - t0

            var maxErr = 0.0
            var splitIndex = start
            for idx in (start + 1)..<end {
                let u = span > 1e-12 ? (points[idx].0 - t0) / span : 0.0
                let interp = v0 + (v1 - v0) * u
                let err = abs(points[idx].1 - interp)
                if err > maxErr {
                    maxErr = err
                    splitIndex = idx
                }
            }

            if maxErr > tolerance, splitIndex > start, splitIndex < end {
                keep[splitIndex] = true
                stack.append((start, splitIndex))
                stack.append((splitIndex, end))
            }
        }

        var result: [(Double, Double)] = []
        result.reserveCapacity(points.count)
        for (idx, point) in points.enumerated() where keep[idx] {
            result.append(point)
        }
        return result
    }
}

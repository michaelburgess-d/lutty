import Foundation

/// Blur kernel style for `.blur` creative Video FX spans.
public enum VideoBlurStyle: String, Codable, CaseIterable, Hashable, Sendable {
    case gaussian
    case directional
    case radial

    public var displayName: String {
        switch self {
        case .gaussian: "Gaussian"
        case .directional: "Directional"
        case .radial: "Radial"
        }
    }
}

/// Curated 9-effect creative Video FX library.
/// Transform-based effects (`cameraShake`, `zoomPulse`, and the initial pop of `freezePop`) fold directly
/// into `FrameTransformStack` for single-pass resampling; pixel-based effects run in linear-light Core Image.
public enum VideoFXKind: String, Codable, CaseIterable, Hashable, Sendable {
    case cameraShake
    case zoomPulse
    case lightLeak
    case prismSplit
    case blur
    case vhsRetro
    case glitch
    case glowPulse
    case freezePop

    public var displayName: String {
        switch self {
        case .cameraShake: "Camera Shake"
        case .zoomPulse: "Zoom Pulse"
        case .lightLeak: "Light Leak"
        case .prismSplit: "Prism Split"
        case .blur: "Blur"
        case .vhsRetro: "VHS Retro"
        case .glitch: "Glitch"
        case .glowPulse: "Glow Pulse"
        case .freezePop: "Freeze Pop"
        }
    }

    /// True when this effect produces spatial transform offsets folded into `FrameTransformStack`.
    public var isTransformFX: Bool {
        switch self {
        case .cameraShake, .zoomPulse, .freezePop:
            true
        case .lightLeak, .prismSplit, .blur, .vhsRetro, .glitch, .glowPulse:
            false
        }
    }

    /// True when this effect applies a pixel-space shader in `VideoFXRenderer`.
    public var hasPixelFX: Bool {
        switch self {
        case .cameraShake, .zoomPulse:
            false
        case .lightLeak, .prismSplit, .blur, .vhsRetro, .glitch, .glowPulse, .freezePop:
            true
        }
    }
}

/// Time-ranged creative Video FX instance with smooth fade-in/fade-out envelopes and optional keyframed intensity.
public struct VideoFXSpan: Codable, Equatable, Hashable, Sendable, Identifiable {
    public static let intensityRange: ClosedRange<Double> = 0.0...1.0
    public static let rateRange: ClosedRange<Double> = 0.1...5.0

    public var id: UUID
    public var kind: VideoFXKind
    public var enabled: Bool
    /// Scalar intensity in `0...1` (used when `intensityTrack` is empty, or as fallback).
    public var intensity: Double
    /// Optional keyframed intensity track overriding `intensity` over time.
    public var intensityTrack: KeyframedTrack
    /// Frequency / animation speed multiplier in `0.1...5.0`.
    public var rate: Double
    /// Deterministic PRNG seed for procedural shake, glitch, leak, and VHS variation.
    public var seed: UInt32
    /// Optional start time in seconds (`nil` applies from clip start with no left fade-in gate).
    public var startTime: Double?
    /// Optional end time in seconds (`nil` applies to clip end with no right fade-out gate).
    public var endTime: Double?
    /// Smoothstep fade-in duration in seconds when `startTime` is set.
    public var fadeIn: Double
    /// Smoothstep fade-out duration in seconds when `endTime` is set.
    public var fadeOut: Double
    /// Blur style used when `kind == .blur`.
    public var blurStyle: VideoBlurStyle

    /// Whether a timeline edit moves it: it has times of its own, or keyframes, even if it runs for the whole clip.
    public var movesWithFootage: Bool { startTime != nil || endTime != nil || !intensityTrack.isEmpty }

    public init(
        id: UUID = UUID(),
        kind: VideoFXKind,
        enabled: Bool = true,
        intensity: Double = 0.6,
        intensityTrack: KeyframedTrack = .init(),
        rate: Double = 1.0,
        seed: UInt32 = 1,
        startTime: Double? = nil,
        endTime: Double? = nil,
        fadeIn: Double = 0.25,
        fadeOut: Double = 0.25,
        blurStyle: VideoBlurStyle = .gaussian
    ) {
        self.id = id
        self.kind = kind
        self.enabled = enabled
        self.intensity = intensity
        self.intensityTrack = intensityTrack
        self.rate = rate
        self.seed = seed
        self.startTime = startTime
        self.endTime = endTime
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.blurStyle = blurStyle
    }

    private enum CodingKeys: String, CodingKey {
        case id, kind, enabled, intensity, intensityTrack, rate, seed
        case startTime, endTime, fadeIn, fadeOut, blurStyle
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try container.decode(VideoFXKind.self, forKey: .kind)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        intensity = try container.decodeIfPresent(Double.self, forKey: .intensity) ?? 0.6
        intensityTrack = try container.decodeIfPresent(KeyframedTrack.self, forKey: .intensityTrack) ?? .init()
        rate = try container.decodeIfPresent(Double.self, forKey: .rate) ?? 1.0
        seed = try container.decodeIfPresent(UInt32.self, forKey: .seed) ?? 1
        startTime = try container.decodeIfPresent(Double.self, forKey: .startTime)
        endTime = try container.decodeIfPresent(Double.self, forKey: .endTime)
        fadeIn = try container.decodeIfPresent(Double.self, forKey: .fadeIn) ?? 0.25
        fadeOut = try container.decodeIfPresent(Double.self, forKey: .fadeOut) ?? 0.25
        blurStyle = try container.decodeIfPresent(VideoBlurStyle.self, forKey: .blurStyle) ?? .gaussian
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        if !enabled { try container.encode(false, forKey: .enabled) }
        try container.encode(intensity, forKey: .intensity)
        if !intensityTrack.isEmpty { try container.encode(intensityTrack, forKey: .intensityTrack) }
        if rate != 1.0 { try container.encode(rate, forKey: .rate) }
        if seed != 1 { try container.encode(seed, forKey: .seed) }
        try container.encodeIfPresent(startTime, forKey: .startTime)
        try container.encodeIfPresent(endTime, forKey: .endTime)
        if fadeIn != 0.25 { try container.encode(fadeIn, forKey: .fadeIn) }
        if fadeOut != 0.25 { try container.encode(fadeOut, forKey: .fadeOut) }
        if blurStyle != .gaussian { try container.encode(blurStyle, forKey: .blurStyle) }
    }

    /// Clamped animation rate in `0.1...5.0`.
    public var clampedRate: Double {
        guard rate.isFinite else { return 1.0 }
        return min(Self.rateRange.upperBound, max(Self.rateRange.lowerBound, rate))
    }

    /// Evaluates `[startTime, endTime)` + smoothstep `fadeIn`/`fadeOut` envelope multiplied by
    /// the span's keyframed (or scalar) intensity at `time`.
    public func effectiveIntensity(at time: Double, clipDuration: Double? = nil) -> Double {
        guard enabled, time.isFinite else { return 0.0 }
        let start = startTime.flatMap { $0.isFinite ? $0 : nil }
        let end = endTime.flatMap { $0.isFinite ? $0 : nil }

        if let start, time < start { return 0.0 }
        if let end, time >= end { return 0.0 }
        if let start, let end, end <= start { return 0.0 }

        var effectiveFadeIn = (start != nil && fadeIn.isFinite) ? max(0.0, fadeIn) : 0.0
        var effectiveFadeOut = (end != nil && fadeOut.isFinite) ? max(0.0, fadeOut) : 0.0

        if let start, let end {
            let span = end - start
            let totalFade = effectiveFadeIn + effectiveFadeOut
            if totalFade > span && totalFade > 1e-9 {
                let ratio = span / totalFade
                effectiveFadeIn *= ratio
                effectiveFadeOut *= ratio
            }
        } else if let start, let clipDuration, clipDuration.isFinite, clipDuration > start {
            effectiveFadeIn = min(effectiveFadeIn, clipDuration - start)
        } else if let end, end > 0 {
            effectiveFadeOut = min(effectiveFadeOut, end)
        }

        var envelope = 1.0
        if let start, effectiveFadeIn > 1e-9 {
            let u = min(1.0, max(0.0, (time - start) / effectiveFadeIn))
            envelope *= u * u * (3.0 - 2.0 * u)
        }
        if let end, effectiveFadeOut > 1e-9 {
            let u = min(1.0, max(0.0, (end - time) / effectiveFadeOut))
            envelope *= u * u * (3.0 - 2.0 * u)
        }

        let scalar = intensity.isFinite ? min(1.0, max(0.0, intensity)) : 0.0
        let raw = intensityTrack.isEmpty ? scalar : intensityTrack.evaluate(at: time, defaultValue: scalar)
        let base = raw.isFinite ? min(1.0, max(0.0, raw)) : 0.0
        return base * envelope
    }

    /// Computes combined deterministic spatial transform offsets from active transform FX spans
    /// (`cameraShake`, `zoomPulse`, `freezePop`) so they fold into `FrameTransformStack` in a single pass.
    public static func combinedTransformOffset(
        spans: [VideoFXSpan],
        at time: Double,
        clipDuration: Double? = nil
    ) -> ClipMotionSample {
        guard time.isFinite else { return .identity }
        var scale = 1.0
        var panX = 0.0
        var panY = 0.0
        var rotationDegrees = 0.0
        var hasTransform = false

        for span in spans where span.kind.isTransformFX {
            let eff = span.effectiveIntensity(at: time, clipDuration: clipDuration)
            guard eff > 1e-6 else { continue }
            hasTransform = true
            let rate = span.clampedRate
            let localT = max(0.0, time - (span.startTime ?? 0.0))

            switch span.kind {
            case .cameraShake:
                let t = time * rate
                let p0 = seedPhase(span.seed, salt: 0x9e37_79b9)
                let p1 = seedPhase(span.seed, salt: 0x85eb_ca6b)
                let p2 = seedPhase(span.seed, salt: 0xc2b2_ae35)

                let sx = 0.58 * sin(2.0 * .pi * 1.13 * t + p0)
                    + 0.29 * sin(2.0 * .pi * 2.71 * t + p1 * 1.7)
                    + 0.13 * sin(2.0 * .pi * 5.47 * t + p2 * 2.3)
                let sy = 0.58 * sin(2.0 * .pi * 1.29 * t + p1)
                    + 0.29 * sin(2.0 * .pi * 3.07 * t + p2 * 1.3)
                    + 0.13 * sin(2.0 * .pi * 6.13 * t + p0 * 2.9)
                let sr = 0.62 * sin(2.0 * .pi * 0.89 * t + p2)
                    + 0.26 * sin(2.0 * .pi * 2.19 * t + p0 * 1.9)
                    + 0.12 * sin(2.0 * .pi * 4.63 * t + p1 * 2.7)

                panX += eff * 0.035 * sx
                panY += eff * 0.035 * sy
                rotationDegrees += eff * 2.8 * sr

            case .zoomPulse:
                let cycle = localT * rate
                let frac = cycle - floor(cycle)
                // Punchy attack peaking near frac = 0.15 with smooth exponential decay.
                let attackU = min(1.0, frac / 0.15)
                let attack = attackU * attackU * (3.0 - 2.0 * attackU)
                let decay = exp(-max(0.0, frac - 0.15) * 4.2)
                let pulse = attack * decay
                scale *= (1.0 + eff * 0.18 * pulse)

            case .freezePop:
                let popEnv = exp(-localT * 6.0 * rate)
                scale *= (1.0 + eff * 0.12 * popEnv)

            default:
                break
            }
        }

        guard hasTransform else { return .identity }
        return ClipMotionSample(
            scale: ClipMotion.clamp(scale, to: ClipMotion.scaleRange, default: 1.0),
            panX: ClipMotion.clamp(panX, to: ClipMotion.panRange, default: 0.0),
            panY: ClipMotion.clamp(panY, to: ClipMotion.panRange, default: 0.0),
            rotationDegrees: ClipMotion.clamp(rotationDegrees, to: ClipMotion.rotationRange, default: 0.0),
            opacity: 1.0,
            autoEdgeClamp: true
        )
    }

    static func seedPhase(_ seed: UInt32, salt: UInt32) -> Double {
        var z = UInt64(seed ^ salt) &+ 0x9e37_79b9_7f4a_7c15
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        z ^= (z >> 31)
        return (Double(z & 0xFFFF_FFFF) / Double(UInt32.max)) * 2.0 * .pi
    }
}

import CoreGraphics
import Foundation

public enum EnhanceStep: String, CaseIterable, Codable, Sendable {
    case tone
    case whiteBalance
    case vibrance
    case denoise
    case clarity
    case level
    case perspective
    case audio
    case audioClean
    case stabilise

    /// Compatibility alias for legacy `.frame` callers; Enhance never performs compositional auto-framing.
    public static let frame: EnhanceStep = .level

    /// Default Enhance steps for photos.
    public static let defaultStillSteps: [EnhanceStep] = [.tone, .whiteBalance, .vibrance]

    /// Default Enhance steps for videos.
    public static let defaultVideoSteps: [EnhanceStep] = [.tone, .whiteBalance, .vibrance, .audio]

    /// What Enhance runs until the user chooses otherwise, in the app's Settings › Editing › Enhance or with the
    /// CLI's `--steps`. Horizon levelling, clarity, audio clean-up and stabilisation are opt-in.
    public static let defaultSteps: [EnhanceStep] = [.tone, .whiteBalance, .vibrance, .audio]

    /// True when this step only applies to video clips.
    public var isVideoOnly: Bool {
        switch self {
        case .audio, .audioClean, .stabilise: true
        case .tone, .whiteBalance, .vibrance, .denoise, .clarity, .level, .perspective: false
        }
    }

    /// True when this step reads from the shared `StyleAutoEstimate` pass.
    public var usesStyleAutoEstimate: Bool {
        switch self {
        case .tone, .whiteBalance, .vibrance, .clarity: true
        case .denoise, .level, .perspective, .audio, .audioClean, .stabilise: false
        }
    }

    /// Steps applicable to the given media kind, in canonical execution order.
    public static func offered(forVideo video: Bool) -> [EnhanceStep] {
        allCases.filter { video ? $0 != .denoise && $0 != .perspective : !$0.isVideoOnly }
    }

    /// Canonical British English step title.
    public var title: String {
        switch self {
        case .tone: "Tone & Exposure"
        case .whiteBalance: "White Balance"
        case .vibrance: "Vibrance"
        case .denoise: "Photo Noise Reduction"
        case .clarity: "Clarity & Detail"
        case .level: "Level Horizon"
        case .perspective: "Vertical Perspective"
        case .audio: "Loudness"
        case .audioClean: "Audio Clean-Up"
        case .stabilise: "Stabilise Video"
        }
    }

    /// Unified en-GB step title across Enhance popover, chips, Settings, Batch, History, and CLI (`O-6`, `O-12`).
    public var displayName: String { title }

    /// Strictly disjoint `Grade` field names owned by this step.
    public var ownedFieldNames: [String] {
        switch self {
        case .tone:
            ["picture.exposure", "picture.brilliance", "picture.contrast",
             "picture.highlights", "picture.shadows", "picture.blackPoint"]
        case .whiteBalance:
            ["picture.warmth", "picture.tint"]
        case .vibrance:
            ["picture.vibrance"]
        case .denoise:
            ["picture.noiseReduction"]
        case .clarity:
            ["picture.definition", "picture.sharpness"]
        case .level:
            ["geometry.straighten", "cropRectangle"]
        case .perspective:
            ["geometry.vertical", "geometry.focalLength35"]
        case .audio:
            ["audio.normalizeLoudness"]
        case .audioClean:
            ["audio.noiseReduction", "audio.highPassHz"]
        case .stabilise:
            ["stabilisation.enabled", "stabilisation.mode", "stabilisation.strength"]
        }
    }

    /// Expands a canonical step rawValue or legacy alias (`colour`/`color`, `frame`) into disjoint `EnhanceStep` values.
    public static func expandToken(_ raw: String) -> [EnhanceStep]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let direct = Self(rawValue: trimmed) {
            return [direct]
        }
        switch trimmed.lowercased() {
        case "tone": return [.tone]
        case "whitebalance", "white-balance", "wb": return [.whiteBalance]
        case "vibrance": return [.vibrance]
        case "denoise": return [.denoise]
        case "clarity": return [.clarity]
        case "perspective": return [.perspective]
        case "level", "horizon": return [.level]
        case "audio", "loudness": return [.audio]
        case "audioclean", "audio-clean": return [.audioClean]
        case "stabilise", "stabilize": return [.stabilise]
        case "colour", "color": return [.tone, .whiteBalance, .vibrance]
        case "frame": return [.level]
        default: return nil
        }
    }
}

/// Which side of the window holds the Inspector and outer navigation rail (`UX-134`).
///
/// - `.left` (default): `[ Rail ] | [ Inspector ] | [ Preview + Tray ]`
/// - `.right`: `[ Preview + Tray ] | [ Inspector ] | [ Rail ]`
public enum LayoutSide: String, Codable, CaseIterable, Sendable {
    case left, right
}

/// The nine points a preview overlay snaps to.
public enum OverlayAnchor: String, Codable, CaseIterable, Sendable {
    case topLeading, top, topTrailing
    case leading, center, trailing
    case bottomLeading, bottom, bottomTrailing

    /// The anchor as a unit point with the origin at the top left and Y pointing down (SwiftUI's `UnitPoint`).
    public var unitPoint: CGPoint {
        let index = Self.allCases.firstIndex(of: self)!
        return CGPoint(x: CGFloat(index % 3) / 2, y: CGFloat(index / 3) / 2)
    }

    /// The anchor's position in an area of `size`, from its top-left corner.
    public func point(in size: CGSize) -> CGPoint {
        CGPoint(x: unitPoint.x * size.width, y: unitPoint.y * size.height)
    }
}

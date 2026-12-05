import CoreImage
import Foundation
import simd

public enum TonalRGBRange: String, CaseIterable, Codable, Identifiable, Sendable {
    case all
    case shadows
    case midtones
    case highlights

    public var id: Self { self }

    public var title: String {
        switch self {
        case .all: "All"
        case .shadows: "Shadows"
        case .midtones: "Midtones"
        case .highlights: "Highlights"
        }
    }

    public var symbol: String {
        switch self {
        case .all: "slider.horizontal.3"
        case .shadows: "moon"
        case .midtones: "circle.lefthalf.filled"
        case .highlights: "sun.max"
        }
    }
}

public enum TonalRGBChannel: String, CaseIterable, Codable, Identifiable, Sendable {
    case red
    case green
    case blue

    public var id: Self { self }

    public var title: String {
        switch self {
        case .red: "Red"
        case .green: "Green"
        case .blue: "Blue"
        }
    }
}

public struct TonalRGBChannelOffsets: Codable, Equatable, Hashable, Sendable {
    public var red: Double = 0
    public var green: Double = 0
    public var blue: Double = 0

    public init(red: Double = 0, green: Double = 0, blue: Double = 0) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    private enum CodingKeys: String, CodingKey {
        case red, green, blue
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        red = try values.decodeIfPresent(Double.self, forKey: .red) ?? 0
        green = try values.decodeIfPresent(Double.self, forKey: .green) ?? 0
        blue = try values.decodeIfPresent(Double.self, forKey: .blue) ?? 0
    }

    public var isIdentity: Bool {
        red == 0 && green == 0 && blue == 0
    }

    public var isValid: Bool {
        red.isFinite && (-1...1).contains(red)
            && green.isFinite && (-1...1).contains(green)
            && blue.isFinite && (-1...1).contains(blue)
    }

    public subscript(channel: TonalRGBChannel) -> Double {
        get {
            switch channel {
            case .red: red
            case .green: green
            case .blue: blue
            }
        }
        set {
            switch channel {
            case .red: red = newValue
            case .green: green = newValue
            case .blue: blue = newValue
            }
        }
    }

    var clampedVector: SIMD3<Float> {
        SIMD3(
            Float(PictureAdjustments.clamp(red, to: -1...1)),
            Float(PictureAdjustments.clamp(green, to: -1...1)),
            Float(PictureAdjustments.clamp(blue, to: -1...1))
        )
    }
}

public struct TonalRGBAdjustments: Codable, Equatable, Hashable, Sendable {
    public var all = TonalRGBChannelOffsets()
    public var shadows = TonalRGBChannelOffsets()
    public var midtones = TonalRGBChannelOffsets()
    public var highlights = TonalRGBChannelOffsets()

    public init(
        all: TonalRGBChannelOffsets = TonalRGBChannelOffsets(),
        shadows: TonalRGBChannelOffsets = TonalRGBChannelOffsets(),
        midtones: TonalRGBChannelOffsets = TonalRGBChannelOffsets(),
        highlights: TonalRGBChannelOffsets = TonalRGBChannelOffsets()
    ) {
        self.all = all
        self.shadows = shadows
        self.midtones = midtones
        self.highlights = highlights
    }

    private enum CodingKeys: String, CodingKey {
        case all, shadows, midtones, highlights
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        all = try values.decodeIfPresent(TonalRGBChannelOffsets.self, forKey: .all) ?? TonalRGBChannelOffsets()
        shadows = try values.decodeIfPresent(TonalRGBChannelOffsets.self, forKey: .shadows) ?? TonalRGBChannelOffsets()
        midtones = try values.decodeIfPresent(TonalRGBChannelOffsets.self, forKey: .midtones) ?? TonalRGBChannelOffsets()
        highlights = try values.decodeIfPresent(TonalRGBChannelOffsets.self, forKey: .highlights) ?? TonalRGBChannelOffsets()
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        if !all.isIdentity { try values.encode(all, forKey: .all) }
        if !shadows.isIdentity { try values.encode(shadows, forKey: .shadows) }
        if !midtones.isIdentity { try values.encode(midtones, forKey: .midtones) }
        if !highlights.isIdentity { try values.encode(highlights, forKey: .highlights) }
    }

    public var isIdentity: Bool {
        all.isIdentity && shadows.isIdentity && midtones.isIdentity && highlights.isIdentity
    }

    public var isValid: Bool {
        all.isValid && shadows.isValid && midtones.isValid && highlights.isValid
    }

    public func hasAdjustments(in range: TonalRGBRange) -> Bool {
        !self[range].isIdentity
    }

    public subscript(range: TonalRGBRange) -> TonalRGBChannelOffsets {
        get {
            switch range {
            case .all: all
            case .shadows: shadows
            case .midtones: midtones
            case .highlights: highlights
            }
        }
        set {
            switch range {
            case .all: all = newValue
            case .shadows: shadows = newValue
            case .midtones: midtones = newValue
            case .highlights: highlights = newValue
            }
        }
    }

    public subscript(range: TonalRGBRange, channel: TonalRGBChannel) -> Double {
        get { self[range][channel] }
        set { self[range][channel] = newValue }
    }

    public mutating func reset(_ range: TonalRGBRange) {
        self[range] = TonalRGBChannelOffsets()
    }

    public mutating func resetAll() {
        self = TonalRGBAdjustments()
    }

    /// Smooth partition-of-unity luminance weights for shadows, midtones and highlights.
    public static func weights(forLuminance y: Float) -> (shadows: Float, midtones: Float, highlights: Float) {
        let t = min(1, max(0, y))
        let wS = 1 - ColourReference.smoothstep(0, 0.60, t)
        let wH = ColourReference.smoothstep(0.40, 1, t)
        let wM = 1 - wS - wH
        return (wS, wM, wH)
    }
}

extension GradeEngine {
    /// Applies tonal-range RGB offsets (All / Shadows / Midtones / Highlights × Red / Green / Blue)
    /// after tone rendering. Mirrored step-for-step by `ColourReference.tonalRGB`.
    public func applyTonalRGB(_ source: CIImage, with rgb: TonalRGBAdjustments) -> CIImage {
        guard !rgb.isIdentity, let kernel = Self.tonalRGBKernel else { return source }
        let all = rgb.all.clampedVector
        let shadows = rgb.shadows.clampedVector
        let midtones = rgb.midtones.clampedVector
        let highlights = rgb.highlights.clampedVector
        guard all != .zero || shadows != .zero || midtones != .zero || highlights != .zero else {
            return source
        }
        return StyleKernels.apply(kernel, to: source, arguments: [
            StyleKernels.vector(all),
            StyleKernels.vector(shadows),
            StyleKernels.vector(midtones),
            StyleKernels.vector(highlights),
        ])
    }

    private static let tonalRGBKernel = CIColorKernel(source: StyleKernels.rec709 + """
        float applyTonalChannel(float c, float d) {
            if (d == 0.0) { return c; }
            float k = clamp(d, -1.5, 1.5);
            if (c < 0.0) {
                return c + 0.05 * k;
            }
            if (k < 0.0) {
                return c * exp2(0.55 * k);
            }
            float g = exp2(0.45 * k) - 1.0;
            float toe = 0.05 * k;
            return c + (c * g) / (1.0 + 1.8 * c * c) + toe / (1.0 + 3.5 * c);
        }

        kernel vec4 tonalRGB(__sample pixel, vec3 allOffset, vec3 shadowOffset,
                             vec3 midtoneOffset, vec3 highlightOffset) {
            vec4 p = unpremultiply(pixel);
            float y = luma(p.rgb);
            float t = clamp(y, 0.0, 1.0);
            float wS = 1.0 - smoothstep(0.0, 0.60, t);
            float wH = smoothstep(0.40, 1.0, t);
            float wM = 1.0 - wS - wH;
            vec3 d = allOffset + wS * shadowOffset + wM * midtoneOffset + wH * highlightOffset;
            vec3 rgb = vec3(
                applyTonalChannel(p.r, d.r),
                applyTonalChannel(p.g, d.g),
                applyTonalChannel(p.b, d.b)
            );
            return premultiply(vec4(rgb, p.a));
        }
        """)
}

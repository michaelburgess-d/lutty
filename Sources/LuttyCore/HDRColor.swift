import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import LuttyFoundation
import simd

// HDR input and output transforms, the Apple Log input adapter and the viewing transform.
//
// Conventions (see DESIGN.md "Colour management"):
// - The working image is display-referred Rec.709. For HDR sources its values are SDR-referred:
//   linear display light `y = V^2.4` (BT.1886 with zero black), where 1.0 is SDR white.
// - HDR light is measured relative to the BT.2408 reference white, 203 cd/m²: `Lw = nits / 203`.
// - BT.2020 colour outside Rec.709 is projected onto the Rec.709 boundary along its hue line;
//   colour inside Rec.709 is untouched.
// - HDR → SDR keeps light below `knee` untouched and rolls the rest into an extended-Reinhard
//   shoulder that passes through 0.8 at reference white (BT.2408) and reaches 1.0 exactly at the
//   1000 cd/m² peak. The knee (about 0.5965) is derived from those two anchors, so the curve is C1
//   at the knee. The shoulder is invertible, so an HLG export of an HDR source restores the highlights. SDR sources place SDR white at 203 cd/m²
//   (75% HLG signal), as BT.2408 recommends.

/// The transfer characteristic of a decoded video source.
public enum VideoTransfer: String, Codable, Sendable {
    /// BT.709, BT.601, xvYCC, BT.2020-10/12 and untagged sources: 709-encoded.
    case sdr
    case hlg
    case pq
    /// sRGB and linear tags, which Core Image colour matches.
    case colorMatched

    public var isHDR: Bool { self == .hlg || self == .pq }

    public init(transferFunction: String?) {
        let tag = transferFunction ?? ""
        if tag == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) {
            self = .hlg
        } else if tag == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String) {
            self = .pq
        } else if tag == (kCVImageBufferTransferFunction_sRGB as String)
                    || tag == (kCVImageBufferTransferFunction_Linear as String) {
            self = .colorMatched
        } else {
            self = .sdr
        }
    }

    public static func of(_ pixels: CVPixelBuffer) -> VideoTransfer {
        VideoTransfer(transferFunction: CVBufferCopyAttachment(pixels, kCVImageBufferTransferFunctionKey, nil) as? String)
    }

    /// CoreMedia's transfer-function extension uses the same strings as the CoreVideo attachment.
    public static func of(_ descriptions: [CMFormatDescription]) -> VideoTransfer {
        for format in descriptions {
            let tag = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            let transfer = VideoTransfer(transferFunction: tag)
            if transfer != .sdr { return transfer }
        }
        return .sdr
    }

    public static func of(_ track: AVAssetTrack) async throws -> VideoTransfer {
        of(try await track.load(.formatDescriptions))
    }
}

public extension InputProfile {
    package var hdrTransferOverride: VideoTransfer? {
        switch self {
        case .hlg: .hlg
        case .pq: .pq
        default: nil
        }
    }

    /// Sony profiles decode raw camera code (`code / 1023`). Apple Log is defined on the
    /// normalized video signal, so its decode skips the video-range affine.
    var usesSonyCodeValues: Bool { self == .slog3Cine || self == .slog3Gamut3 }

    /// The profile whose gamut matrix the scene kernel uses. Apple Log reaches the
    /// kernel re-encoded as S-Log3 / S-Gamut3 by `CameraLog.sonyCodeImage`.
    var sonyKernelProfile: InputProfile { self == .appleLog ? .slog3Gamut3 : self }

    /// The CLI and automation spelling, for example `slog3-cine`.
    var cliName: String {
        switch self {
        case .display: "display"
        case .hlg: "hlg"
        case .pq: "pq"
        case .slog3Cine: "slog3-cine"
        case .slog3Gamut3: "slog3-gamut3"
        case .appleLog: "apple-log"
        case .cameraRaw: "camera-raw"
        }
    }

    /// Accepts the CLI spelling or the stored raw value.
    init?(cliName: String) {
        if let profile = InputProfile(rawValue: cliName) { self = profile; return }
        guard let profile = InputProfile.allCases.first(where: { $0.cliName == cliName.lowercased() }) else { return nil }
        self = profile
    }
}

public extension GradeEngine {
    /// The log profile a camera recorded in its format description, if any. Apple Log is tagged by
    /// iPhone 15 Pro and later; Sony S-Log3 is not tagged in the file.
    static func detectedLogProfile(_ track: AVAssetTrack) async throws -> InputProfile? {
        detectedLogProfile(in: try await track.load(.formatDescriptions))
    }

    /// The tagged log profile in already loaded format descriptions.
    static func detectedLogProfile(in descriptions: [CMFormatDescription]) -> InputProfile? {
        guard #available(macOS 14.2, *) else { return nil }
        for format in descriptions {
            let log = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_LogTransferFunction) as? String
            if log == (kCMFormatDescriptionLogTransferFunction_AppleLog as String) { return .appleLog }
        }
        return nil
    }

    static func detectedLogProfile(for url: URL) async -> InputProfile? {
        // Matroska is remuxed before decoding and carries no Apple Log tag, so it is not inspected.
        guard isVideo(url), !MediaFormats.isMatroska(url),
              let track = try? await AVURLAsset(url: url.mediaFile).loadTracks(withMediaType: .video).first else { return nil }
        return try? await detectedLogProfile(track)
    }
}

/// Reference maths for the HDR and camera-log transforms. The Core Image kernels below mirror it.
enum HDRMath {
    // BT.2100 HLG.
    static let hlgA: Float = 0.17883277
    static let hlgB: Float = 0.28466892
    static let hlgC: Float = 0.55991073
    static let hlgSystemGamma: Float = 1.2
    static let hlgPeakNits: Float = 1000

    // SMPTE ST 2084 PQ.
    static let pqM1: Float = 2610.0 / 16384.0
    static let pqM2: Float = 2523.0 / 4096.0 * 128.0
    static let pqC1: Float = 3424.0 / 4096.0
    static let pqC2: Float = 2413.0 / 4096.0 * 32.0
    static let pqC3: Float = 2392.0 / 4096.0 * 32.0

    static let rec2020Luma = SIMD3<Float>(0.2627, 0.6780, 0.0593)

    // Linear-light matrices from the published primaries, D65.
    static let rec2020ToRec709 = (SIMD3<Float>(1.6604910, -0.5876411, -0.0728499),
                                  SIMD3<Float>(-0.1245505, 1.1328999, -0.0083494),
                                  SIMD3<Float>(-0.0181508, -0.1005789, 1.1187297))
    static let rec709ToRec2020 = (SIMD3<Float>(0.6274039, 0.3292830, 0.0433131),
                                  SIMD3<Float>(0.0690973, 0.9195404, 0.0113623),
                                  SIMD3<Float>(0.0163914, 0.0880133, 0.8955953))
    static let rec2020ToSGamut3 = (SIMD3<Float>(0.8955730, 0.0465110, 0.0579161),
                                   SIMD3<Float>(0.0260207, 0.8475529, 0.1264264),
                                   SIMD3<Float>(0.0078121, 0.0225055, 0.9696824))

    static func multiply(_ rows: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), _ rgb: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(dot(rows.0, rgb), dot(rows.1, rgb), dot(rows.2, rgb))
    }

    static func hlgInverseOETF(_ signal: Float) -> Float {
        let e = max(0, signal)
        return e <= 0.5 ? e * e / 3 : (exp((e - hlgC) / hlgA) + hlgB) / 12
    }

    static func hlgOETF(_ scene: Float) -> Float {
        let e = max(0, scene)
        return e <= 1.0 / 12.0 ? sqrt(3 * e) : hlgA * log(12 * e - hlgB) + hlgC
    }

    /// Display light in cd/m² for an HLG signal on the nominal 1000 cd/m² display (system gamma 1.2).
    static func hlgDisplayNits(_ signal: SIMD3<Float>) -> SIMD3<Float> {
        let scene = SIMD3(hlgInverseOETF(signal.x), hlgInverseOETF(signal.y), hlgInverseOETF(signal.z))
        let ys = max(0, dot(scene, rec2020Luma))
        return scene * hlgPeakNits * pow(ys, hlgSystemGamma - 1)
    }

    /// The HLG signal for display light in cd/m² (inverse OOTF, then OETF).
    static func hlgSignal(displayNits nits: SIMD3<Float>) -> SIMD3<Float> {
        let fd = simd_clamp(nits / hlgPeakNits, .zero, .one)
        let yd = max(0.000001, dot(fd, rec2020Luma))
        let ys = pow(yd, 1 / hlgSystemGamma)
        let scene = simd_clamp(fd / pow(ys, hlgSystemGamma - 1), .zero, .one)
        return SIMD3(hlgOETF(scene.x), hlgOETF(scene.y), hlgOETF(scene.z))
    }

    static func pqNits(_ signal: Float) -> Float {
        let p = pow(min(1, max(0, signal)), 1 / pqM2)
        return 10_000 * pow(max(0, p - pqC1) / (pqC2 - pqC3 * p), 1 / pqM1)
    }

    static func pqSignal(nits: Float) -> Float {
        let y = pow(min(1, max(0, nits / 10_000)), pqM1)
        return pow((pqC1 + pqC2 * y) / (1 + pqC3 * y), pqM2)
    }

    // Apple Log Profile white paper (2023).
    static let appleLogR0: Float = -0.05641088
    static let appleLogRt: Float = 0.01
    static let appleLogC: Float = 47.28711236
    static let appleLogBeta: Float = 0.00964052
    static let appleLogGamma: Float = 0.08550479
    static let appleLogDelta: Float = 0.69336945
    static var appleLogPt: Float { appleLogC * (appleLogRt - appleLogR0) * (appleLogRt - appleLogR0) }

    static func appleLogDecode(_ signal: Float) -> Float {
        let p = max(0, signal)
        if p < appleLogPt { return sqrt(p / appleLogC) + appleLogR0 }
        return pow(2, (p - appleLogDelta) / appleLogGamma) - appleLogBeta
    }

    static func appleLogEncode(_ scene: Float) -> Float {
        if scene < appleLogR0 { return 0 }
        if scene < appleLogRt { return appleLogC * (scene - appleLogR0) * (scene - appleLogR0) }
        return appleLogGamma * log2(scene + appleLogBeta) + appleLogDelta
    }

    /// Normalized S-Log3 code (`code / 1023`) for scene-linear S-Gamut3 light. Inverse of `SonyColor.decode`.
    static func slog3Encode(_ scene: Float) -> Float {
        let code = scene >= 0.01125
            ? 420 + log10((scene + 0.01) / 0.19) * 261.5
            : scene * (171.2102946929 - 95) / 0.01125 + 95
        return code / 1023
    }
}

/// The SDR rendition of HDR light, and its inverse for HLG delivery.
public enum HDRToneMapping {
    public static let referenceWhiteNits: Float = 203
    public static let peakNits: Float = 1000
    /// SDR linear light for HDR reference white: BT.2408 places 203 cd/m² at 80% of SDR linear light.
    public static let referenceWhiteSDR: Float = 0.8
    /// SDR-referred linear light below this level passes through unchanged. Derived so that
    /// `toSDR(1) == referenceWhiteSDR` and `toSDR(peakNits / referenceWhiteNits) == 1` both hold exactly.
    public static let knee: Float = solveKnee()
    /// BT.1886 display gamma (zero black) for the working encoding of HDR sources.
    public static let displayGamma: Float = 2.4

    /// The shoulder parameter at which the 1000 cd/m² peak reaches SDR 1.0.
    static var whiteT: Float { (peakNits / referenceWhiteNits - knee) / (1 - knee) }

    /// The knee at which reference white (light 1.0) lands on `referenceWhiteSDR`. With the light
    /// relative to reference white, reference white always sits at shoulder parameter t = 1, where the
    /// shoulder is (1 + 1/w²) / 2, so `toSDR(1)` rises monotonically with the knee. Bisection in Double.
    static func solveKnee() -> Float {
        let peak = Double(peakNits / referenceWhiteNits)
        let target = Double(referenceWhiteSDR)
        func referenceWhite(knee k: Double) -> Double {
            let w = (peak - k) / (1 - k)
            return k + (1 - k) * (1 + 1 / (w * w)) / 2
        }
        var low = 0.0
        var high = target
        for _ in 0..<64 {
            let middle = (low + high) / 2
            if referenceWhite(knee: middle) > target { high = middle } else { low = middle }
        }
        return Float((low + high) / 2)
    }

    /// SDR linear light for HDR light relative to reference white.
    public static func toSDR(_ light: Float) -> Float {
        guard light > knee else { return max(0, light) }
        let t = (light - knee) / (1 - knee)
        let w = whiteT
        let s = min(1, t * (1 + t / (w * w)) / (1 + t))
        return knee + (1 - knee) * s
    }

    /// HDR light relative to reference white for SDR linear light. Inverse of `toSDR`.
    public static func fromSDR(_ sdr: Float) -> Float {
        guard sdr > knee else { return max(0, sdr) }
        let s = min(1, (sdr - knee) / (1 - knee))
        let w2 = whiteT * whiteT
        let t = (-(1 - s) + sqrt((1 - s) * (1 - s) + 4 * s / w2)) * w2 / 2
        return knee + (1 - knee) * t
    }

    /// Working Rec.709 values for an HLG or PQ signal in `primaries` (CPU reference of the input kernel).
    static func workingValue(signal: SIMD3<Float>, transfer: VideoTransfer,
                             primaries: HDRPrimaries = .rec2020) -> SIMD3<Float> {
        let nits: SIMD3<Float> = transfer == .pq
            ? SIMD3(HDRMath.pqNits(signal.x), HDRMath.pqNits(signal.y), HDRMath.pqNits(signal.z))
            : HDRMath.hlgDisplayNits(simd_clamp(signal, .zero, SIMD3(repeating: 1.1)))
        var rgb = GamutProjection.apply(HDRMath.multiply(primaries.toRec709, nits / referenceWhiteNits))
        let peak = rgb.max()
        if peak > knee { rgb *= toSDR(peak) / peak }
        let encoded = simd_max(rgb, .zero)
        return SIMD3(pow(encoded.x, 1 / displayGamma), pow(encoded.y, 1 / displayGamma), pow(encoded.z, 1 / displayGamma))
    }

    /// The HLG signal in BT.2020 for a working Rec.709 value (CPU reference of the HLG output kernel).
    static func hlgSignal(working: SIMD3<Float>, sourceIsHDR: Bool) -> SIMD3<Float> {
        var light = extendedLinear(working: working, sourceIsHDR: sourceIsHDR)
        light = HDRMath.multiply(HDRMath.rec709ToRec2020, light)
        return HDRMath.hlgSignal(displayNits: light * referenceWhiteNits)
    }

    /// Linear Rec.709 light with 1.0 at reference white, highlights restored for HDR sources.
    static func extendedLinear(working: SIMD3<Float>, sourceIsHDR: Bool) -> SIMD3<Float> {
        let v = simd_max(working, .zero)
        var light = SIMD3(pow(v.x, displayGamma), pow(v.y, displayGamma), pow(v.z, displayGamma))
        let peak = light.max()
        if sourceIsHDR, peak > knee { light *= fromSDR(min(1, peak)) / peak }
        return light
    }
}

/// The RGB primaries of an HLG or PQ signal. BT.2100 specifies BT.2020, and an untagged or unrecognised
/// HDR signal is read as BT.2020. A file can tag other primaries, for example Display P3 for PQ mastered on
/// a P3 display, and each is converted to Rec.709 with its own matrix rather than as BT.2020.
public enum HDRPrimaries: Sendable, Equatable, CaseIterable {
    case rec2020
    case displayP3
    /// DCI-P3 primaries with the DCI white point, adapted to D65 (Bradford).
    case dciP3
    case rec709
    case ebu3213
    case smpteC

    /// The primaries a CoreVideo or CoreMedia colour-primaries attachment names.
    public init(attachment: String?) {
        let tagged: [(CFString, HDRPrimaries)] = [
            (kCVImageBufferColorPrimaries_P3_D65, .displayP3), (kCVImageBufferColorPrimaries_DCI_P3, .dciP3),
            (kCVImageBufferColorPrimaries_ITU_R_709_2, .rec709), (kCVImageBufferColorPrimaries_EBU_3213, .ebu3213),
            (kCVImageBufferColorPrimaries_SMPTE_C, .smpteC),
        ]
        self = tagged.first { attachment == ($0.0 as String) }?.1 ?? .rec2020
    }

    /// Linear-light rows from these primaries to Rec.709, both relative to D65.
    var toRec709: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        switch self {
        case .rec2020: HDRMath.rec2020ToRec709
        case .displayP3: Self.matrices.displayP3
        case .dciP3: Self.matrices.dciP3
        case .rec709: Self.matrices.rec709
        case .ebu3213: Self.matrices.ebu3213
        case .smpteC: Self.matrices.smpteC
        }
    }

    private typealias Rows = (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)
    private static let d65 = SIMD2<Double>(0.3127, 0.3290)
    private static let matrices: (displayP3: Rows, dciP3: Rows, rec709: Rows, ebu3213: Rows, smpteC: Rows) = {
        let rec709 = [SIMD2(0.640, 0.330), SIMD2(0.300, 0.600), SIMD2(0.150, 0.060)]
        let p3 = [SIMD2(0.680, 0.320), SIMD2(0.265, 0.690), SIMD2(0.150, 0.060)]
        let toXYZ709 = rgbToXYZ(rec709, white: d65)
        func rows(_ primaries: [SIMD2<Double>], white: SIMD2<Double> = d65) -> Rows {
            let matrix = toXYZ709.inverse * bradford(from: white, to: d65) * rgbToXYZ(primaries, white: white)
            // simd matrices are column-major: row i is (columns.0[i], columns.1[i], columns.2[i]).
            func row(_ index: Int) -> SIMD3<Float> {
                SIMD3(Float(matrix.columns.0[index]), Float(matrix.columns.1[index]), Float(matrix.columns.2[index]))
            }
            return (row(0), row(1), row(2))
        }
        return (rows(p3), rows(p3, white: SIMD2(0.314, 0.351)), rows(rec709),
                rows([SIMD2(0.640, 0.330), SIMD2(0.290, 0.600), SIMD2(0.150, 0.060)]),
                rows([SIMD2(0.630, 0.340), SIMD2(0.310, 0.595), SIMD2(0.155, 0.070)]))
    }()

    private static func xyz(_ xy: SIMD2<Double>) -> SIMD3<Double> {
        SIMD3(xy.x / xy.y, 1, (1 - xy.x - xy.y) / xy.y)
    }

    private static func rgbToXYZ(_ primaries: [SIMD2<Double>], white: SIMD2<Double>) -> simd_double3x3 {
        let columns = simd_double3x3(xyz(primaries[0]), xyz(primaries[1]), xyz(primaries[2]))
        let scale = columns.inverse * xyz(white)
        return simd_double3x3(columns.columns.0 * scale.x, columns.columns.1 * scale.y, columns.columns.2 * scale.z)
    }

    private static func bradford(from source: SIMD2<Double>, to target: SIMD2<Double>) -> simd_double3x3 {
        guard source != target else { return matrix_identity_double3x3 }
        let cone = simd_double3x3(rows: [SIMD3(0.8951, 0.2664, -0.1614), SIMD3(-0.7502, 1.7135, 0.0367),
                                         SIMD3(0.0389, -0.0685, 1.0296)])
        let gain = (cone * xyz(target)) / (cone * xyz(source))
        return cone.inverse * simd_double3x3(diagonal: gain) * cone
    }
}

/// Brings a colour with a negative channel onto the gamut boundary along its hue line: the colour
/// moves toward neutral at constant peak until its lowest channel reaches zero. Colours already in
/// gamut are untouched, so Rec.709 content inside a BT.2020 signal round-trips exactly.
enum GamutProjection {
    static func apply(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        let low = rgb.min()
        guard low < 0 else { return rgb }
        let peak = rgb.max()
        guard peak > 0 else { return .zero }
        return SIMD3(repeating: peak) - (SIMD3(repeating: peak) - rgb) * (peak / (peak - low))
    }

    static let kernelSource = """
        vec3 projectGamut(vec3 rgb) {
            float low = min(rgb.r, min(rgb.g, rgb.b));
            if (low >= 0.0) { return rgb; }
            float peak = max(rgb.r, max(rgb.g, rgb.b));
            if (peak <= 0.0) { return vec3(0.0); }
            return max(vec3(0.0), vec3(peak) - (vec3(peak) - rgb) * (peak / (peak - low)));
        }
        """
}

/// Core Image stages for HDR input, HLG output and the extended-range viewer interface.
public enum HDRTransform {
    /// Maps decoded HLG or PQ R'G'B' (normalized signal in `primaries`, BT.2020 unless the source tags
    /// other primaries) into the Rec.709 working space.
    static func working(fromSignal image: CIImage, transfer: VideoTransfer,
                        primaries: HDRPrimaries = .rec2020) -> CIImage {
        guard transfer.isHDR else { return image }
        let m = primaries.toRec709
        return HDRKernels.input.apply(extent: image.extent, arguments: [
            image, NSNumber(value: transfer == .pq ? 1 : 0),
            vector(m.0), vector(m.1), vector(m.2), toneVector,
        ]) ?? image
    }

    /// HLG R'G'B' in BT.2020 for a working image. Render it with the working colour space into a
    /// buffer tagged 2020/HLG/2020 so Core Image applies no further colour matching.
    public static func hlgSignal(_ working: CIImage, sourceIsHDR: Bool) -> CIImage {
        let m = HDRMath.rec709ToRec2020
        return HDRKernels.hlgOutput.apply(extent: working.extent, arguments: [
            working, vector(m.0), vector(m.1), vector(m.2), toneVector, NSNumber(value: sourceIsHDR ? 1 : 0),
        ]) ?? working
    }

    /// Viewer interface for an EDR surface: linear Rec.709 light where 1.0 is SDR / reference white
    /// and HDR highlights rise to `peakNits / referenceWhiteNits`. Render with the working colour
    /// space into an `rgba16Float` drawable tagged `extendedLinearSRGB` and multiply by the screen's
    /// reference-white EDR scale. SDR surfaces keep using the working image unchanged.
    public static func extendedLinear(_ working: CIImage, sourceIsHDR: Bool) -> CIImage {
        HDRKernels.extendedLinear.apply(extent: working.extent, arguments: [
            working, toneVector, NSNumber(value: sourceIsHDR ? 1 : 0),
        ]) ?? working
    }

    private static func vector(_ value: SIMD3<Float>) -> CIVector {
        CIVector(x: CGFloat(value.x), y: CGFloat(value.y), z: CGFloat(value.z))
    }

    /// (knee, shoulder white, display gamma, reference white / 1000 cd/m²).
    private static var toneVector: CIVector {
        CIVector(x: CGFloat(HDRToneMapping.knee), y: CGFloat(HDRToneMapping.whiteT),
                 z: CGFloat(HDRToneMapping.displayGamma),
                 w: CGFloat(HDRToneMapping.referenceWhiteNits / HDRMath.hlgPeakNits))
    }
}

/// Re-expresses Apple Log as S-Log3 / S-Gamut3 code so the built-in scene kernel develops it.
public enum CameraLog {
    /// Returns `image` unchanged for profiles the scene kernel decodes natively.
    public static func sonyCodeImage(_ image: CIImage, input: InputProfile) -> CIImage {
        guard input == .appleLog else { return image }
        let m = HDRMath.rec2020ToSGamut3
        return HDRKernels.appleLog.apply(extent: image.extent, arguments: [
            image,
            CIVector(x: CGFloat(m.0.x), y: CGFloat(m.0.y), z: CGFloat(m.0.z)),
            CIVector(x: CGFloat(m.1.x), y: CGFloat(m.1.y), z: CGFloat(m.1.z)),
            CIVector(x: CGFloat(m.2.x), y: CGFloat(m.2.y), z: CGFloat(m.2.z)),
        ]) ?? image
    }

    /// CPU reference: S-Log3 code (`code / 1023`, S-Gamut3) for an Apple Log signal.
    static func sonyCode(appleLog signal: SIMD3<Float>) -> SIMD3<Float> {
        let linear = SIMD3(HDRMath.appleLogDecode(signal.x), HDRMath.appleLogDecode(signal.y),
                           HDRMath.appleLogDecode(signal.z))
        let gamut = HDRMath.multiply(HDRMath.rec2020ToSGamut3, linear)
        return SIMD3(HDRMath.slog3Encode(gamut.x), HDRMath.slog3Encode(gamut.y), HDRMath.slog3Encode(gamut.z))
    }
}

/// How working Rec.709 values are shown on an sRGB or Display P3 screen and in stills.
public enum ViewingTransform: String, CaseIterable, Codable, Identifiable, Sendable {
    /// The CoreMedia709 profile AVFoundation and QuickTime use (about gamma 1.96).
    case standard
    /// BT.1886 with zero black (pure gamma 2.4): a dim-surround reference monitor.
    case bt1886

    public var id: Self { self }
    public var title: String {
        switch self {
        case .standard: "Standard (QuickTime)"
        case .bt1886: "BT.1886 (reference monitor)"
        }
    }

    /// Rec.709 primaries with a pure 2.4 power transfer.
    public static let bt1886Space: CGColorSpace = {
        // Columns of the linear Rec.709 → XYZ matrix (D65).
        let matrix: [CGFloat] = [0.4123908, 0.2126390, 0.0193308,
                                 0.3575843, 0.7151687, 0.1191948,
                                 0.1804808, 0.0721923, 0.9505322]
        return CGColorSpace(calibratedRGBWhitePoint: [0.9504559, 1, 1.0890578], blackPoint: [0, 0, 0],
                            gamma: [2.4, 2.4, 2.4], matrix: matrix) ?? GradeEngine.rec709
    }()

    /// Reinterprets working values for display. Apply after grading, before output colour matching.
    public func apply(to image: CIImage) -> CIImage {
        guard self == .bt1886 else { return image }
        return image.matchedToWorkingSpace(from: Self.bt1886Space) ?? image
    }
}

enum HDRKernels {
    private static let shared = """
        float hlgInverse(float e) {
            e = max(e, 0.0);
            return e <= 0.5 ? e * e / 3.0 : (exp((e - 0.55991073) / 0.17883277) + 0.28466892) / 12.0;
        }
        float hlgForward(float e) {
            e = max(e, 0.0);
            return e <= 1.0 / 12.0 ? sqrt(3.0 * e) : 0.17883277 * log(12.0 * e - 0.28466892) + 0.55991073;
        }
        float pqNits(float e) {
            float p = pow(clamp(e, 0.0, 1.0), 1.0 / 78.84375);
            return 10000.0 * pow(max(p - 0.8359375, 0.0) / (18.8515625 - 18.6875 * p), 1.0 / 0.1593017578125);
        }
        // tone holds (knee, shoulder white, display gamma, reference white / 1000 cd/m²).
        float toSDR(float light, vec4 tone) {
            if (light <= tone.x) { return max(light, 0.0); }
            float t = (light - tone.x) / (1.0 - tone.x);
            float s = min(1.0, t * (1.0 + t / (tone.y * tone.y)) / (1.0 + t));
            return tone.x + (1.0 - tone.x) * s;
        }
        float fromSDR(float sdr, vec4 tone) {
            if (sdr <= tone.x) { return max(sdr, 0.0); }
            float s = min(1.0, (sdr - tone.x) / (1.0 - tone.x));
            float w2 = tone.y * tone.y;
            float t = (-(1.0 - s) + sqrt((1.0 - s) * (1.0 - s) + 4.0 * s / w2)) * w2 * 0.5;
            return tone.x + (1.0 - tone.x) * t;
        }
        """ + GamutProjection.kernelSource

    static let input = CIColorKernel(source: shared + """
        kernel vec4 hdrToWorking(__sample pixel, float pq, vec3 r, vec3 g, vec3 b, vec4 tone) {
            vec4 p = unpremultiply(pixel);
            vec3 nits;
            if (pq > 0.5) {
                nits = vec3(pqNits(p.r), pqNits(p.g), pqNits(p.b));
            } else {
                vec3 e = clamp(p.rgb, 0.0, 1.1);
                vec3 scene = vec3(hlgInverse(e.r), hlgInverse(e.g), hlgInverse(e.b));
                float ys = max(dot(scene, vec3(0.2627, 0.6780, 0.0593)), 0.0);
                nits = scene * 1000.0 * pow(ys, 0.2);
            }
            vec3 light = nits / 203.0;
            vec3 rgb = projectGamut(vec3(dot(r, light), dot(g, light), dot(b, light)));
            float peak = max(rgb.r, max(rgb.g, rgb.b));
            if (peak > tone.x) { rgb *= toSDR(peak, tone) / peak; }
            rgb = pow(max(rgb, vec3(0.0)), vec3(1.0 / tone.z));
            return premultiply(vec4(rgb, p.a));
        }
        """)!

    static let hlgOutput = CIColorKernel(source: shared + """
        kernel vec4 workingToHLG(__sample pixel, vec3 r, vec3 g, vec3 b, vec4 tone, float expand) {
            vec4 p = unpremultiply(pixel);
            vec3 light = pow(max(p.rgb, vec3(0.0)), vec3(tone.z));
            float peak = max(light.r, max(light.g, light.b));
            if (expand > 0.5 && peak > tone.x) { light *= fromSDR(min(peak, 1.0), tone) / peak; }
            vec3 wide = vec3(dot(r, light), dot(g, light), dot(b, light));
            vec3 fd = clamp(wide * tone.w, 0.0, 1.0);
            float yd = max(dot(fd, vec3(0.2627, 0.6780, 0.0593)), 0.000001);
            float ys = pow(yd, 1.0 / 1.2);
            vec3 scene = clamp(fd / pow(ys, 0.2), 0.0, 1.0);
            return vec4(hlgForward(scene.r), hlgForward(scene.g), hlgForward(scene.b), 1.0);
        }
        """)!

    static let extendedLinear = CIColorKernel(source: shared + """
        kernel vec4 workingToExtendedLinear(__sample pixel, vec4 tone, float expand) {
            vec4 p = unpremultiply(pixel);
            vec3 light = pow(max(p.rgb, vec3(0.0)), vec3(tone.z));
            float peak = max(light.r, max(light.g, light.b));
            if (expand > 0.5 && peak > tone.x) { light *= fromSDR(min(peak, 1.0), tone) / peak; }
            return premultiply(vec4(light, p.a));
        }
        """)!

    static let appleLog = CIColorKernel(source: """
        float appleLogDecode(float p) {
            p = max(p, 0.0);
            return p < 0.2085553160
                ? sqrt(p / 47.28711236) - 0.05641088
                : pow(2.0, (p - 0.69336945) / 0.08550479) - 0.00964052;
        }
        float slog3Encode(float x) {
            float code = x >= 0.01125
                ? 420.0 + log((x + 0.01) / 0.19) * 0.4342944819 * 261.5
                : x * (171.2102946929 - 95.0) / 0.01125 + 95.0;
            return code / 1023.0;
        }
        kernel vec4 appleLogToSLog3(__sample pixel, vec3 r, vec3 g, vec3 b) {
            vec4 p = unpremultiply(pixel);
            vec3 linear = vec3(appleLogDecode(p.r), appleLogDecode(p.g), appleLogDecode(p.b));
            vec3 gamut = vec3(dot(r, linear), dot(g, linear), dot(b, linear));
            return premultiply(vec4(slog3Encode(gamut.r), slog3Encode(gamut.g), slog3Encode(gamut.b), p.a));
        }
        """)!
}

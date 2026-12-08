import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import simd

/// Video dynamic range for a delivery.
public enum DynamicRange: String, CaseIterable, Codable, Identifiable, Sendable {
    /// Rec.709 SDR, tagged 1-1-1.
    case sdr
    /// BT.2100 HLG in BT.2020, tagged 9-18-9. Requires a 10-bit codec.
    case hlg

    public var id: Self { self }
    public var title: String {
        switch self {
        case .sdr: "SDR (Rec.709)"
        case .hlg: "HDR (HLG)"
        }
    }

    init(setting: String?) throws {
        guard let setting else { self = .sdr; return }
        guard let range = DynamicRange(rawValue: setting.lowercased()) else {
            throw LuttyError.message("Dynamic range must be sdr or hlg.")
        }
        self = range
    }

    /// AVAssetWriter colour properties for the delivery.
    package var videoColorProperties: [String: String] {
        switch self {
        case .sdr: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        case .hlg: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
        }
    }

    /// Tags each rendered frame so Core Image converts RGB to YCbCr with the delivery matrix.
    package func tag(_ buffer: CVPixelBuffer) {
        switch self {
        case .sdr:
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        case .hlg:
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020, .shouldPropagate)
        }
    }
}

/// The colour space of an exported still.
public enum StillColorSpace: String, CaseIterable, Codable, Identifiable, Sendable {
    case sRGB = "srgb"
    case displayP3 = "display-p3"
    case adobeRGB = "adobe-rgb"
    case proPhotoRGB = "prophoto-rgb"

    public var id: Self { self }
    public var title: String {
        switch self {
        case .sRGB: "sRGB"
        case .displayP3: "Display P3"
        case .adobeRGB: "Adobe RGB"
        case .proPhotoRGB: "ProPhoto RGB"
        }
    }

    public init(setting: String?) throws {
        guard let setting else { self = .sRGB; return }
        switch setting.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "srgb": self = .sRGB
        case "display-p3": self = .displayP3
        case "adobe-rgb", "adobergb": self = .adobeRGB
        case "prophoto-rgb", "prophoto", "romm-rgb": self = .proPhotoRGB
        default:
            throw LuttyError.message("Still colour space must be srgb, display-p3, adobe-rgb, or prophoto-rgb.")
        }
    }

    public var cgColorSpace: CGColorSpace {
        switch self {
        case .sRGB: GradeEngine.sRGB
        case .displayP3: CGColorSpace(name: CGColorSpace.displayP3)!
        case .adobeRGB: CGColorSpace(name: CGColorSpace.adobeRGB1998)!
        case .proPhotoRGB: CGColorSpace(name: CGColorSpace.rommrgb)!
        }
    }

    var extendedLinearSpace: CGColorSpace? {
        switch self {
        case .sRGB: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        case .displayP3: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        case .adobeRGB, .proPhotoRGB: nil
        }
    }
}

/// Maps colour outside a still's output gamut onto its boundary along the hue line, instead of letting
/// the encoder clip the negative channels (which shifts hue). In-gamut colour is untouched and values
/// above white clip per channel as before, so SDR deliveries are unchanged.
public enum StillGamutMapping {
    public static func apply(_ image: CIImage, to space: StillColorSpace) -> CIImage {
        applyInternal(image, to: space, clampUpper: true)
    }

    /// Projects negative channels onto the output gamut boundary without clamping HDR highlights above 1.0.
    public static func applyHDR(_ image: CIImage, to space: StillColorSpace) -> CIImage {
        applyInternal(image, to: space, clampUpper: false)
    }

    private static func applyInternal(_ image: CIImage, to space: StillColorSpace, clampUpper: Bool) -> CIImage {
        guard !image.extent.isEmpty else { return image }
        if let linearSpace = space.extendedLinearSpace {
            let activeKernel = clampUpper ? kernel : hdrKernel
            guard let linear = image.matchedFromWorkingSpace(to: linearSpace),
                  let mapped = activeKernel.apply(extent: image.extent, arguments: [linear]),
                  let working = mapped.matchedToWorkingSpace(from: linearSpace) else { return image }
            return working
        }
        // CoreGraphics has no extendedLinearAdobeRGB or extendedLinearROMMRGB; convert through
        // extendedLinearSRGB (linear Rec.709 D65) with exact 3x3 forward/inverse matrices.
        let linearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let (forward, inverse) = matrices(for: space)
        guard let linear = image.matchedFromWorkingSpace(to: linearSRGB),
              let mapped = matrixKernel.apply(extent: image.extent, arguments: [
                  linear,
                  vector(forward.0), vector(forward.1), vector(forward.2),
                  vector(inverse.0), vector(inverse.1), vector(inverse.2),
                  NSNumber(value: clampUpper ? 1.0 : 0.0),
              ]),
              let working = mapped.matchedToWorkingSpace(from: linearSRGB) else { return image }
        return working
    }

    /// CPU reference for linear RGB in the output space.
    static func map(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        simd_clamp(GamutProjection.apply(rgb), .zero, .one)
    }

    /// CPU reference for linear RGB in the output space without upper highlight clipping.
    static func mapHDR(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        GamutProjection.apply(rgb)
    }

    private typealias Matrix3x3 = (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)

    // Linear Rec.709 (D65) -> Linear Adobe RGB (1998, D65) and its exact inverse.
    private static let rec709ToAdobeRGB: Matrix3x3 = (
        SIMD3(0.71512561, 0.28487439, 0.0),
        SIMD3(0.0, 1.0, 0.0),
        SIMD3(0.0, 0.04116195, 0.95883805)
    )
    private static let adobeRGBToRec709: Matrix3x3 = (
        SIMD3(1.39835574, -0.39835574, 0.0),
        SIMD3(0.0, 1.0, 0.0),
        SIMD3(0.0, -0.04292899, 1.04292899)
    )

    // Linear Rec.709 (D65) -> Bradford D65-to-D50 -> Linear ProPhoto RGB (ROMM RGB, D50) and exact inverse.
    private static let rec709ToProPhotoRGB: Matrix3x3 = (
        SIMD3(0.52929005, 0.33011717, 0.14059279),
        SIMD3(0.09836042, 0.87346942, 0.02817016),
        SIMD3(0.01687617, 0.11765753, 0.86546630)
    )
    private static let proPhotoRGBToRec709: Matrix3x3 = (
        SIMD3(2.03430258, -0.72751530, -0.30678727),
        SIMD3(-0.22880440, 1.23172735, -0.00292294),
        SIMD3(-0.00856263, -0.15326342, 1.16182605)
    )

    private static func matrices(for space: StillColorSpace) -> (forward: Matrix3x3, inverse: Matrix3x3) {
        switch space {
        case .adobeRGB: (rec709ToAdobeRGB, adobeRGBToRec709)
        case .proPhotoRGB: (rec709ToProPhotoRGB, proPhotoRGBToRec709)
        case .sRGB, .displayP3:
            (
                (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)),
                (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1))
            )
        }
    }

    private static func vector(_ row: SIMD3<Float>) -> CIVector {
        CIVector(x: CGFloat(row.x), y: CGFloat(row.y), z: CGFloat(row.z))
    }

    private static let kernel = CIColorKernel(source: GamutProjection.kernelSource + """
        kernel vec4 mapStillGamut(__sample pixel) {
            vec4 p = unpremultiply(pixel);
            return premultiply(vec4(clamp(projectGamut(p.rgb), 0.0, 1.0), p.a));
        }
        """)!

    private static let hdrKernel = CIColorKernel(source: GamutProjection.kernelSource + """
        kernel vec4 mapStillGamutHDR(__sample pixel) {
            vec4 p = unpremultiply(pixel);
            return premultiply(vec4(projectGamut(p.rgb), p.a));
        }
        """)!

    private static let matrixKernel = CIColorKernel(source: GamutProjection.kernelSource + """
        kernel vec4 mapStillGamutMatrix(__sample pixel, vec3 f0, vec3 f1, vec3 f2,
                                        vec3 i0, vec3 i1, vec3 i2, float clampUpper) {
            vec4 p = unpremultiply(pixel);
            vec3 target = vec3(dot(f0, p.rgb), dot(f1, p.rgb), dot(f2, p.rgb));
            vec3 projected = projectGamut(target);
            if (clampUpper > 0.5) {
                projected = clamp(projected, 0.0, 1.0);
            }
            vec3 linear709 = vec3(dot(i0, projected), dot(i1, projected), dot(i2, projected));
            return premultiply(vec4(linear709, p.a));
        }
        """)!
}

extension ProductionExport {
    /// Resamples `image` onto `(0, 0, size)`. Shrinking uses Lanczos with clamped edges, as the still
    /// and fit paths do, so video and still downscaling render the same pixels.
    package static func resample(_ image: CIImage, to size: CGSize) -> CIImage {
        let extent = image.extent
        let bounds = CGRect(origin: .zero, size: size)
        guard !extent.isInfinite, extent.width > 0, extent.height > 0, size.width > 0, size.height > 0 else {
            return image
        }
        if extent.size == size {
            return extent.origin == .zero ? image
                : image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        }
        let scaleX = size.width / extent.width
        let scaleY = size.height / extent.height
        let aligned = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .clampedToExtent()
        let scaled = min(scaleX, scaleY) < 1
            ? aligned.applyingFilter("CILanczosScaleTransform", parameters: [
                "inputScale": Double(scaleY),
                "inputAspectRatio": Double(scaleX / scaleY),
            ])
            : aligned.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        return scaled.cropped(to: bounds)
    }
}

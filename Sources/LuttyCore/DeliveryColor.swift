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
    var videoColorProperties: [String: String] {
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
    func tag(_ buffer: CVPixelBuffer) {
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

    public var id: Self { self }
    public var title: String {
        switch self {
        case .sRGB: "sRGB"
        case .displayP3: "Display P3"
        }
    }

    init(setting: String?) throws {
        guard let setting else { self = .sRGB; return }
        guard let space = StillColorSpace(rawValue: setting.lowercased()) else {
            throw LuttyError.message("Still color space must be srgb or display-p3.")
        }
        self = space
    }

    public var cgColorSpace: CGColorSpace {
        switch self {
        case .sRGB: GradeEngine.sRGB
        case .displayP3: CGColorSpace(name: CGColorSpace.displayP3)!
        }
    }

    var extendedLinearSpace: CGColorSpace {
        switch self {
        case .sRGB: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        case .displayP3: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        }
    }
}

/// Maps colour outside a still's output gamut onto its boundary along the hue line, instead of letting
/// the encoder clip the negative channels (which shifts hue). In-gamut colour is untouched and values
/// above white clip per channel as before, so SDR deliveries are unchanged.
public enum StillGamutMapping {
    public static func apply(_ image: CIImage, to space: StillColorSpace) -> CIImage {
        let linearSpace = space.extendedLinearSpace
        guard !image.extent.isEmpty,
              let linear = image.matchedFromWorkingSpace(to: linearSpace),
              let mapped = kernel.apply(extent: image.extent, arguments: [linear]),
              let working = mapped.matchedToWorkingSpace(from: linearSpace) else { return image }
        return working
    }

    /// CPU reference for linear RGB in the output space.
    static func map(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        simd_clamp(GamutProjection.apply(rgb), .zero, .one)
    }

    private static let kernel = CIColorKernel(source: GamutProjection.kernelSource + """
        kernel vec4 mapStillGamut(__sample pixel) {
            vec4 p = unpremultiply(pixel);
            return premultiply(vec4(clamp(projectGamut(p.rgb), 0.0, 1.0), p.a));
        }
        """)!
}

extension ProductionExport {
    /// Resamples `image` onto `(0, 0, size)`. Shrinking uses Lanczos with clamped edges, as the still
    /// and fit paths do, so video and still downscaling render the same pixels.
    static func resample(_ image: CIImage, to size: CGSize) -> CIImage {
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

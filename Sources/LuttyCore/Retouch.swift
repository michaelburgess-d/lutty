import CoreImage
import Foundation

/// A circular correction on the oriented source, before picture geometry.
/// The centre and donor offset are fractions of width and height from the lower left.
/// The radius is a fraction of the long edge.
public struct RetouchSpot: Equatable, Codable, Identifiable, Sendable {
    public enum Mode: String, Codable, Sendable {
        case heal, clone
    }

    public static let radiusRange: ClosedRange<Double> = 0.0015...0.075
    public static let maximumCount = 64

    public let id: UUID
    public var mode: Mode
    public var center: CGPoint
    public var radius: Double
    public var feather: Double
    public var opacity: Double
    public var sourceOffset: CGPoint

    public init(id: UUID = UUID(), mode: Mode = .heal, center: CGPoint, radius: Double,
                feather: Double = 0.4, opacity: Double = 1, sourceOffset: CGPoint) throws {
        self.id = id
        self.mode = mode
        self.center = center
        self.radius = radius
        self.feather = feather
        self.opacity = opacity
        self.sourceOffset = sourceOffset
        try validate()
    }

    /// Validate a new, edited or decoded record independently of the image.
    public func validate() throws {
        try Self.validatePlacement(center: center, radius: radius)
        guard (0...1).contains(feather), (0...1).contains(opacity) else {
            throw LuttyError.message("Retouch feather and opacity must be in 0...1.")
        }
        guard sourceOffset != .zero, Self.isInFrame(CGPoint(x: center.x + sourceOffset.x,
                                                             y: center.y + sourceOffset.y)) else {
            throw LuttyError.message("The retouch source centre must be inside the picture and distinct from the target.")
        }
    }

    static func validatePlacement(center: CGPoint, radius: Double) throws {
        guard isInFrame(center) else {
            throw LuttyError.message("The retouch target centre must be inside the picture.")
        }
        guard radiusRange.contains(radius) else {
            throw LuttyError.message("Retouch radius must be in 0.0015...0.075 of the picture's long edge.")
        }
    }

    private static func isInFrame(_ point: CGPoint) -> Bool {
        (0...1).contains(point.x) && (0...1).contains(point.y)
    }
}

public extension GradeEngine {
    /// Check the record and the donor footprint at this image's resolution.
    /// Call when committing a manual donor or an offset suggested by the search.
    func validateRetouchDonor(_ spot: RetouchSpot, in image: CIImage) throws {
        try spot.validate()
        guard let region = RetouchRegion(spot: spot, extent: image.extent) else {
            throw LuttyError.message("The retouch source must fit inside the picture and cover at least a pixel.")
        }
        if image.isOpaque { return }
        guard let check = RetouchKernels.donorOpacity(in: image, region: region) else {
            throw LuttyError.message("Could not check the retouch source.")
        }
        var pixel = SIMD4<Float>.zero
        withUnsafeMutableBytes(of: &pixel) { buffer in
            context.render(check, toBitmap: buffer.baseAddress!, rowBytes: buffer.count,
                           bounds: check.extent, format: .RGBAf, colorSpace: nil)
        }
        guard pixel.x == 1 else {
            throw LuttyError.message("The retouch source contains transparent pixels.")
        }
    }

    /// Fill spots in array order. All donor pixels and ring tones come from the original source.
    func retouched(_ image: CIImage, spots: [RetouchSpot]) -> CIImage {
        var result = image
        var applied = false
        for spot in spots.prefix(RetouchSpot.maximumCount) where spot.opacity > 0 {
            guard let region = RetouchRegion(spot: spot, extent: image.extent),
                  let patch = RetouchKernels.patch(in: image, spot: spot, region: region) else { continue }
            result = patch.composited(over: result)
            applied = true
        }
        if !applied { return image }
        if image.isOpaque { return result.cropped(to: image.extent) }
        return RetouchKernels.restoreAlpha?.apply(extent: image.extent, arguments: [result, image]) ?? image
    }
}

struct RetouchRegion {
    let center: CGPoint
    let radius: CGFloat
    let offset: CGPoint
    let donor: CGPoint
    let donorRadius: CGFloat
    let donorBounds: CGRect
    let patchBounds: CGRect

    var ringRadius: CGFloat { Self.ringRadius(for: radius) }

    init?(spot: RetouchSpot, extent: CGRect) {
        guard Self.supports(extent), (try? spot.validate()) != nil else { return nil }
        let center = Self.pixelPoint(spot.center, in: extent)
        let radius = spot.radius * max(extent.width, extent.height)
        let offset = CGPoint(x: (spot.sourceOffset.x * extent.width).rounded(),
                             y: (spot.sourceOffset.y * extent.height).rounded())
        guard radius >= 1, offset != .zero else { return nil }
        let donor = CGPoint(x: center.x + offset.x, y: center.y + offset.y)
        let donorRadius = Self.donorRadius(for: radius, mode: spot.mode)
        let donorBounds = Self.pixelBounds(around: donor, radius: donorRadius)
        let patchBounds = Self.pixelBounds(around: center, radius: radius).intersection(extent)
        guard extent.contains(donorBounds), !patchBounds.isEmpty else { return nil }
        self.center = center
        self.radius = radius
        self.offset = offset
        self.donor = donor
        self.donorRadius = donorRadius
        self.donorBounds = donorBounds
        self.patchBounds = patchBounds
    }

    static func supports(_ extent: CGRect) -> Bool {
        !extent.isEmpty && !extent.isInfinite && extent.minX.isFinite && extent.maxX.isFinite
            && extent.minY.isFinite && extent.maxY.isFinite
    }

    static func pixelPoint(_ fraction: CGPoint, in extent: CGRect) -> CGPoint {
        CGPoint(x: extent.minX + fraction.x * extent.width, y: extent.minY + fraction.y * extent.height)
    }

    static func ringRadius(for radius: CGFloat) -> CGFloat {
        radius + max(1, radius * 0.15)
    }

    static func donorRadius(for radius: CGFloat, mode: RetouchSpot.Mode) -> CGFloat {
        // A nearest-pixel ring tap can move by half a pixel along each axis.
        mode == .heal ? ringRadius(for: radius) + hypot(0.5, 0.5) : radius
    }

    /// Pixel cells whose centres are within the circle's bounding square.
    static func pixelBounds(around point: CGPoint, radius: CGFloat) -> CGRect {
        let x = ceil(point.x - radius - 0.5)
        let y = ceil(point.y - radius - 0.5)
        return CGRect(x: x, y: y, width: floor(point.x + radius - 0.5) + 1 - x,
                      height: floor(point.y + radius - 0.5) + 1 - y)
    }
}

private enum RetouchKernels {
    private static let unitBounds = CGRect(x: 0, y: 0, width: 1, height: 1)
    private static let valid = CIImage(color: .white).cropped(to: unitBounds)
    private static let zeroShift = CIImage(color: .black).cropped(to: unitBounds)

    static func donorOpacity(in source: CIImage, region: RetouchRegion) -> CIImage? {
        guard let mask = opaqueDonorMask?.apply(extent: region.donorBounds, arguments: [
            source.samplingNearest(), CIVector(cgPoint: region.donor), region.donorRadius,
        ]) else { return nil }
        return mask.applyingFilter("CIAreaMinimum", parameters: [
            kCIInputExtentKey: CIVector(cgRect: region.donorBounds),
        ])
    }

    static func patch(in source: CIImage, spot: RetouchSpot, region: RetouchRegion) -> CIImage? {
        let nearest = source.samplingNearest()
        guard let opacity = source.isOpaque ? valid : donorOpacity(in: source, region: region) else { return nil }
        var tone = zeroShift
        if spot.mode == .heal {
            let targetRing = RetouchRegion.pixelBounds(around: region.center, radius: region.donorRadius)
                .intersection(source.extent)
            guard let measured = ringShift?.apply(extent: unitBounds, roiCallback: { index, _ in
                index == 0 ? targetRing : region.donorBounds
            }, arguments: [
                nearest, nearest, CIVector(cgPoint: region.center), CIVector(cgPoint: region.offset),
                region.ringRadius, CIVector(x: source.extent.minX, y: source.extent.minY,
                                            z: source.extent.maxX, w: source.extent.maxY),
            ]) else { return nil }
            tone = measured
        }

        let toneBounds = tone.extent
        let opacityBounds = opacity.extent
        let extent = source.extent
        return fill?.apply(extent: region.patchBounds, roiCallback: { index, rect in
            switch index {
            case 0: return rect.intersection(extent)
            case 1: return rect.offsetBy(dx: region.offset.x, dy: region.offset.y).intersection(region.donorBounds)
            case 2: return toneBounds
            default: return opacityBounds
            }
        }, arguments: [
            source, nearest, tone, opacity, CIVector(cgPoint: region.center), CIVector(cgPoint: region.offset),
            CIVector(x: region.radius, y: spot.feather, z: spot.opacity),
            CIVector(x: toneBounds.midX, y: toneBounds.midY, z: opacityBounds.midX, w: opacityBounds.midY),
        ])
    }

    // A single transparent pixel in the donor footprint invalidates the spot.
    // Setting alpha to 1 keeps the mask's values independent of the source premultiplication.
    private static let opaqueDonorMask = CIColorKernel(source: """
        kernel vec4 opaqueRetouchDonor(__sample p, vec2 center, float radius) {
            float valid = (distance(destCoord(), center) > radius || p.a == 1.0) ? 1.0 : 0.0;
            return vec4(valid, valid, valid, 1.0);
        }
        """)

    // Shift the donor by the mean of paired ring differences. At a clipped or translucent
    // target edge, only use pairs with usable target pixels.
    private static let ringShift = CIKernel(source: """
        kernel vec4 retouchRingShift(sampler target, sampler donor, vec2 center, vec2 offset,
                                    float radius, vec4 bounds) {
            vec3 delta = vec3(0.0);
            float count = 0.0;
            for (int i = 0; i < 16; i++) {
                float angle = float(i) * 0.3926990817;
                vec2 at = floor(center + radius * vec2(cos(angle), sin(angle))) + vec2(0.5);
                if (at.x >= bounds.x && at.y >= bounds.y && at.x < bounds.z && at.y < bounds.w) {
                    vec4 p = sample(target, samplerTransform(target, at));
                    if (p.a >= 0.01) {
                        vec4 q = sample(donor, samplerTransform(donor, at + offset));
                        delta += unpremultiply(p).rgb - unpremultiply(q).rgb;
                        count += 1.0;
                    }
                }
            }
            if (count < 3.0) { return vec4(0.0); }
            return vec4(delta / count, 1.0);
        }
        """)

    // Patch alpha is brush coverage for source-over stacking. The RGB channels are already
    // weighted by the destination alpha as well as coverage. Restore source alpha after stacking.
    private static let fill = CIKernel(source: """
        kernel vec4 fillRetouchSpot(sampler target, sampler donor, sampler tone, sampler opacity,
                                    vec2 center, vec2 offset, vec3 brush, vec4 checks) {
            vec2 at = destCoord();
            float d = distance(at, center);
            if (d >= brush.x) { return vec4(0.0); }
            if (sample(opacity, samplerTransform(opacity, checks.zw)).r != 1.0) { return vec4(0.0); }
            vec4 shift = sample(tone, samplerTransform(tone, checks.xy));
            if (shift.a < 0.5) { return vec4(0.0); }
            float coverage = brush.z;
            if (brush.y > 0.0) {
                coverage *= 1.0 - smoothstep(brush.x * (1.0 - brush.y), brush.x, d);
            }
            vec4 p = sample(target, samplerTransform(target, at));
            vec4 q = sample(donor, samplerTransform(donor, at + offset));
            return vec4((q.rgb + shift.rgb) * p.a * coverage, coverage);
        }
        """)

    static let restoreAlpha = CIColorKernel(source: """
        kernel vec4 restoreRetouchAlpha(__sample result, __sample source) {
            return vec4(result.rgb, source.a);
        }
        """)
}

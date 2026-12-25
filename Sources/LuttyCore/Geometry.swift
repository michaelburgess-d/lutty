import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import LuttyFoundation
import ImageIO
import os
import simd

/// Rotation, mirroring, perspective, stretch and lens corrections applied before the crop.
/// Fields compose in this order: lens distortion, stretch on the source's horizontal axis,
/// quarter turns, flips, perspective, then the straighten rotation.
public struct PictureGeometry: Codable, Equatable, Hashable, Sendable {
    public static let straightenRange = -45.0...45.0
    public static let perspectiveRange = -30.0...30.0
    public static let stretchRange = 0.5...2.0
    public static let distortionRange = -1.0...1.0
    public static let focalLengthRange = 12.0...600.0
    public static let defaultFocalLength35 = 28.0

    /// Clockwise 90° turns, 0...3.
    public var quarterTurns = 0
    public var flipHorizontal = false
    public var flipVertical = false
    /// Width multiplier applied to the source pixels.
    public var stretch = 1.0
    /// Degrees of virtual camera tilt. Positive widens the top of the picture.
    public var vertical = 0.0
    /// Degrees of virtual camera pan. Positive makes the right edge taller.
    public var horizontal = 0.0
    /// 35 mm-equivalent focal length used by the perspective fields.
    public var focalLength35: Double?
    /// Degrees of in-plane rotation. Positive turns the picture counter-clockwise.
    public var straighten = 0.0
    /// Radial lens distortion correction, -1...1. Positive corrects barrel distortion; negative corrects pincushion.
    public var distortion = 0.0
    /// Brighten corners darkened by the lens, as a linear-light gain following the cos⁴ falloff law.
    public var removeVignetting = false
    /// Pull thin coloured outlines at contrast edges back to the colour around them.
    public var removeFringing = false
    /// Apply the lens profile embedded in a RAW file. Core Image applies it by default, so this defaults to on
    /// and existing edits keep rendering as they did. Turn it off to see the uncorrected sensor image.
    public var rawLensCorrection = true

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case quarterTurns, flipHorizontal, flipVertical, stretch, vertical, horizontal, focalLength35, straighten
        case distortion, removeVignetting, removeFringing, rawLensCorrection
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        quarterTurns = try values.decodeIfPresent(Int.self, forKey: .quarterTurns) ?? 0
        flipHorizontal = try values.decodeIfPresent(Bool.self, forKey: .flipHorizontal) ?? false
        flipVertical = try values.decodeIfPresent(Bool.self, forKey: .flipVertical) ?? false
        stretch = try values.decodeIfPresent(Double.self, forKey: .stretch) ?? 1
        vertical = try values.decodeIfPresent(Double.self, forKey: .vertical) ?? 0
        horizontal = try values.decodeIfPresent(Double.self, forKey: .horizontal) ?? 0
        focalLength35 = try values.decodeIfPresent(Double.self, forKey: .focalLength35)
        straighten = try values.decodeIfPresent(Double.self, forKey: .straighten) ?? 0
        distortion = try values.decodeIfPresent(Double.self, forKey: .distortion) ?? 0
        removeVignetting = try values.decodeIfPresent(Bool.self, forKey: .removeVignetting) ?? false
        removeFringing = try values.decodeIfPresent(Bool.self, forKey: .removeFringing) ?? false
        rawLensCorrection = try values.decodeIfPresent(Bool.self, forKey: .rawLensCorrection) ?? true
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        if quarterTurns != 0 { try values.encode(quarterTurns, forKey: .quarterTurns) }
        if flipHorizontal { try values.encode(true, forKey: .flipHorizontal) }
        if flipVertical { try values.encode(true, forKey: .flipVertical) }
        if stretch != 1 { try values.encode(stretch, forKey: .stretch) }
        if vertical != 0 { try values.encode(vertical, forKey: .vertical) }
        if horizontal != 0 { try values.encode(horizontal, forKey: .horizontal) }
        if hasPerspective, let focalLength35 { try values.encode(focalLength35, forKey: .focalLength35) }
        if straighten != 0 { try values.encode(straighten, forKey: .straighten) }
        if distortion != 0 { try values.encode(distortion, forKey: .distortion) }
        if removeVignetting { try values.encode(true, forKey: .removeVignetting) }
        if removeFringing { try values.encode(true, forKey: .removeFringing) }
        if !rawLensCorrection { try values.encode(false, forKey: .rawLensCorrection) }
    }

    public var hasPerspective: Bool { vertical != 0 || horizontal != 0 }

    /// True when any Perspective & Lens field differs from factory defaults.
    public var hasPerspectiveOrLensAdjustments: Bool {
        let value = normalized
        return value.hasPerspective || value.distortion != 0 || value.stretch != 1 ||
            value.removeVignetting || value.removeFringing || !value.rawLensCorrection
    }

    /// Resets Perspective & Lens fields while preserving orientation (`quarterTurns`, flips) and `straighten`.
    public mutating func resetPerspectiveAndLens() {
        vertical = 0
        horizontal = 0
        focalLength35 = nil
        distortion = 0
        stretch = 1
        removeVignetting = false
        removeFringing = false
        rawLensCorrection = true
    }

    /// True when the picture is rendered with identical pixels to the source.
    public var isIdentity: Bool {
        let value = normalized
        return value.quarterTurns == 0 && !value.flipHorizontal && !value.flipVertical && value.stretch == 1 &&
            !value.hasPerspective && value.straighten == 0 && value.distortion == 0 &&
            !value.removeVignetting && !value.removeFringing && value.rawLensCorrection
    }

    /// True when no spatial warp or turn/flip/stretch changes pixel coordinates.
    public var isSpatialIdentity: Bool {
        let value = normalized
        return value.quarterTurns == 0 && !value.flipHorizontal && !value.flipVertical && value.stretch == 1 &&
            !value.hasPerspective && value.straighten == 0 && value.distortion == 0
    }

    /// True when every field is finite and inside its documented range.
    public var isValid: Bool {
        (0...3).contains(quarterTurns) && [stretch, vertical, horizontal, straighten, distortion].allSatisfy(\.isFinite) &&
            Self.stretchRange.contains(stretch) && Self.perspectiveRange.contains(vertical) &&
            Self.perspectiveRange.contains(horizontal) && Self.straightenRange.contains(straighten) &&
            Self.distortionRange.contains(distortion) &&
            (focalLength35.map { $0.isFinite && Self.focalLengthRange.contains($0) } ?? true)
    }

    /// The nearest valid geometry. Used before rendering so stray values cannot produce an empty frame.
    public var normalized: PictureGeometry {
        func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
        }
        var value = self
        value.quarterTurns = ((quarterTurns % 4) + 4) % 4
        value.stretch = clamp(stretch, Self.stretchRange, 1)
        value.vertical = clamp(vertical, Self.perspectiveRange, 0)
        value.horizontal = clamp(horizontal, Self.perspectiveRange, 0)
        value.straighten = clamp(straighten, Self.straightenRange, 0)
        value.distortion = clamp(distortion, Self.distortionRange, 0)
        value.focalLength35 = value.hasPerspective
            ? clamp(focalLength35 ?? Self.defaultFocalLength35, Self.focalLengthRange, Self.defaultFocalLength35) : nil
        return value
    }

    /// Turn the rendered picture by 90°. The corrections turn with it so the result is the previous output, rotated.
    public mutating func turn(clockwise: Bool) {
        quarterTurns = (((quarterTurns + (clockwise ? 1 : 3)) % 4) + 4) % 4
        swap(&flipHorizontal, &flipVertical)
        (vertical, horizontal) = clockwise ? (-horizontal, vertical) : (horizontal, -vertical)
    }

    /// Mirror the rendered picture. Straighten and the matching perspective field change sign so the output is an exact mirror.
    public mutating func flip(horizontal mirrorsHorizontally: Bool) {
        straighten = -straighten
        if mirrorsHorizontally {
            flipHorizontal.toggle()
            horizontal = -horizontal
        } else {
            flipVertical.toggle()
            vertical = -vertical
        }
    }
}

/// The transform from a source frame to its canvas, and the region of the canvas that holds picture.
/// Crop rectangles are normalized to the canvas from its lower-left corner.
public typealias PictureTransform = PictureFraming

public struct PictureFraming: Sendable {
    public let source: CGRect
    /// Bounding box of the transformed frame. Its origin matches the source origin.
    public let canvas: CGRect
    /// Images of the source's bottom-left, bottom-right, top-right and top-left corners in canvas pixels.
    public let quad: [CGPoint]
    /// Width over height of the frame after stretch and quarter turns.
    public let baseAspect: Double
    /// True when the picture fills the canvas, so any rectangle inside the canvas is a valid crop.
    public let isRectilinear: Bool
    private let matrix: simd_double3x3
    private let inverse: simd_double3x3
    /// True when the picture is resampled through the warp kernel. Turns, flips and stretch alone are exact.
    private let warps: Bool
    /// Radial distortion strength `k = 0.30 * distortion`: a canvas point at radius `r` (in half-diagonals of the
    /// source) samples the source at `r · (1 − k · r²)`. This is the first radial term of the Brown–Conrady
    /// model with `k₁ = −k`. Zero when unused.
    private let distortionK: Double
    private let sourceRadius: Double
    /// Horizontal scale applied with a Lanczos filter ahead of the transform. Below 1 when Stretch narrows the picture.
    private let prescale: Double
    private let edges: [(normal: SIMD2<Double>, offset: Double)]

    public init(source: CGRect, geometry: PictureGeometry) {
        let geometry = geometry.normalized
        self.source = source
        let halfDiag = max(1e-6, hypot(source.width, source.height) / 2)
        sourceRadius = halfDiag
        distortionK = geometry.distortion * 0.30
        guard source.width > 0, source.height > 0, !source.isInfinite, !geometry.isSpatialIdentity else {
            canvas = source
            quad = Self.corners(of: source)
            baseAspect = source.height > 0 ? source.width / source.height : 1
            isRectilinear = true
            matrix = matrix_identity_double3x3
            inverse = matrix_identity_double3x3
            warps = false
            prescale = 1
            edges = []
            return
        }
        var transform = Self.translation(-source.midX, -source.midY)
        let stretchedWidth = geometry.stretch == 1 ? source.width : max(1, (source.width * geometry.stretch).rounded())
        prescale = stretchedWidth < source.width ? stretchedWidth / source.width : 1
        transform = Self.rows(stretchedWidth / source.width, 0, 0, 0, 1, 0) * transform
        var frame = CGSize(width: stretchedWidth, height: source.height)
        for _ in 0..<geometry.quarterTurns {
            transform = Self.rows(0, 1, 0, -1, 0, 0) * transform
            frame = CGSize(width: frame.height, height: frame.width)
        }
        if geometry.flipHorizontal { transform = Self.rows(-1, 0, 0, 0, 1, 0) * transform }
        if geometry.flipVertical { transform = Self.rows(1, 0, 0, 0, -1, 0) * transform }
        baseAspect = frame.width / frame.height

        let halfWidth = Double(frame.width) / 2, halfHeight = Double(frame.height) / 2
        let frameCorners: [SIMD2<Double>] = [SIMD2(-halfWidth, -halfHeight), SIMD2(halfWidth, -halfHeight),
                                             SIMD2(halfWidth, halfHeight), SIMD2(-halfWidth, halfHeight)]
        var perspective = false
        if geometry.hasPerspective {
            let focal = (geometry.focalLength35 ?? PictureGeometry.defaultFocalLength35) / 43.2666
                * hypot(frame.width, frame.height)
            var amount = 1.0
            var camera = matrix_identity_double3x3
            for _ in 0..<60 {
                camera = Self.camera(vertical: geometry.vertical * amount, horizontal: geometry.horizontal * amount,
                                     focal: focal)
                // Keep every corner well in front of the virtual camera.
                let depth = frameCorners.map { (camera * SIMD3($0.x, $0.y, 1)).z }.min() ?? 1
                if depth >= 0.15 { break }
                amount *= 0.9
            }
            transform = camera * transform
            perspective = true
        }
        if geometry.straighten != 0 {
            let angle = geometry.straighten * .pi / 180
            transform = Self.rows(cos(angle), -sin(angle), 0, sin(angle), cos(angle), 0) * transform
        }
        // Correcting barrel distortion pushes the corners outward, so the picture still covers the whole canvas.
        isRectilinear = !perspective && geometry.straighten == 0 && distortionK >= 0
        warps = perspective || geometry.straighten != 0 || distortionK != 0

        let projected = Self.corners(of: source).map { Self.project(transform, $0) }
        var minX = projected.map(\.x).min() ?? 0, maxX = projected.map(\.x).max() ?? 1
        var minY = projected.map(\.y).min() ?? 0, maxY = projected.map(\.y).max() ?? 1
        if !isRectilinear {
            minX = (minX + 1e-6).rounded(.down)
            minY = (minY + 1e-6).rounded(.down)
            maxX = (maxX - 1e-6).rounded(.up)
            maxY = (maxY - 1e-6).rounded(.up)
        }
        transform = Self.translation(source.minX - minX, source.minY - minY) * transform
        canvas = CGRect(x: source.minX, y: source.minY, width: maxX - minX, height: maxY - minY)
        matrix = transform
        inverse = transform.inverse
        let quad = Self.corners(of: source).map { Self.project(transform, $0) }
        self.quad = quad
        let centre = quad.reduce(SIMD2<Double>.zero) { $0 + Self.vector($1) } / 4
        edges = quad.indices.map { index in
            let start = Self.vector(quad[index])
            let end = Self.vector(quad[(index + 1) % 4])
            var normal = simd_normalize(SIMD2(-(end.y - start.y), end.x - start.x))
            if simd_dot(normal, centre - start) < 0 { normal = -normal }
            return (normal, simd_dot(normal, start))
        }
    }

    // MARK: Points

    /// Map a source pixel position to canvas pixels.
    public func point(_ sourcePoint: CGPoint) -> CGPoint {
        var undistorted = sourcePoint
        if distortionK != 0 {
            let dx = (sourcePoint.x - source.midX) / sourceRadius
            let dy = (sourcePoint.y - source.midY) / sourceRadius
            let rs = hypot(dx, dy)
            if rs > 1e-9 {
                // Invert rs = ru * (1 - k * ru^2) with Newton's method. With k > 0 the curve peaks at
                // ru = 1 / sqrt(3k); source pixels past that peak are never shown and map to it.
                let peak = distortionK > 0 ? 1 / (3 * distortionK).squareRoot() : Double.infinity
                var ru = min(rs, peak)
                if distortionK > 0, rs >= peak * 2 / 3 {
                    ru = peak
                } else {
                    for _ in 0..<12 {
                        let f = ru * (1 - distortionK * ru * ru) - rs
                        let df = 1 - 3 * distortionK * ru * ru
                        guard df > 1e-6 else { break }
                        ru = min(peak, max(0, ru - f / df))
                    }
                }
                let scale = ru / rs
                undistorted = CGPoint(x: source.midX + (sourcePoint.x - source.midX) * scale,
                                      y: source.midY + (sourcePoint.y - source.midY) * scale)
            }
        }
        return Self.project(matrix, undistorted)
    }

    /// Map a canvas pixel position back to source pixels.
    public func sourcePoint(_ canvasPoint: CGPoint) -> CGPoint {
        let undistorted = Self.project(inverse, canvasPoint)
        guard distortionK != 0 else { return undistorted }
        let dx = (undistorted.x - source.midX) / sourceRadius
        let dy = (undistorted.y - source.midY) / sourceRadius
        let r2 = dx * dx + dy * dy
        let scale = 1 - distortionK * r2
        return CGPoint(x: source.midX + (undistorted.x - source.midX) * scale,
                       y: source.midY + (undistorted.y - source.midY) * scale)
    }

    /// Normalized canvas position of a normalized source position.
    public func normalizedPoint(forSource point: CGPoint) -> CGPoint {
        let pixel = self.point(CGPoint(x: source.minX + point.x * source.width, y: source.minY + point.y * source.height))
        return CGPoint(x: (pixel.x - canvas.minX) / canvas.width, y: (pixel.y - canvas.minY) / canvas.height)
    }

    /// Normalized source position of a normalized canvas position, or nil where the canvas shows no picture:
    /// outside the picture's outline, behind the virtual camera, or past the fold of a strong barrel correction.
    public func visibleSourcePoint(for point: CGPoint) -> CGPoint? {
        guard point.x.isFinite, point.y.isFinite, source.width > 0, source.height > 0 else { return nil }
        let pixel = CGPoint(x: canvas.minX + point.x * canvas.width, y: canvas.minY + point.y * canvas.height)
        let value = inverse * SIMD3(Double(pixel.x), Double(pixel.y), 1)
        guard value.z > 1e-4 else { return nil }
        let flat = SIMD2(value.x / value.z - source.midX, value.y / value.z - source.midY)
        let bend = distortionK * simd_length_squared(flat) / (sourceRadius * sourceRadius)
        guard 3 * bend < 0.999 else { return nil }
        let mapped = flat * (1 - bend)
        let x = (mapped.x + source.midX - source.minX) / source.width, y = (mapped.y + source.midY - source.minY) / source.height
        let slack = 1e-9
        guard x >= -slack, x <= 1 + slack, y >= -slack, y <= 1 + slack else { return nil }
        return CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }

    /// Map a canvas pixel position back to source pixels, returning nil when the point is behind the virtual camera,
    /// past the fold of a strong barrel correction, or outside `source` when `requireInsideSource` is true.
    public func checkedSourcePoint(_ canvasPoint: CGPoint, requireInsideSource: Bool = true) -> CGPoint? {
        guard canvasPoint.x.isFinite, canvasPoint.y.isFinite, source.width > 0, source.height > 0 else { return nil }
        let value = inverse * SIMD3(Double(canvasPoint.x), Double(canvasPoint.y), 1)
        guard value.z > 1e-4 else { return nil }
        let flat = SIMD2(value.x / value.z - source.midX, value.y / value.z - source.midY)
        let bend = distortionK * simd_length_squared(flat) / (sourceRadius * sourceRadius)
        guard 3 * bend < 0.999 else { return nil }
        let mapped = flat * (1 - bend)
        let px = mapped.x + source.midX
        let py = mapped.y + source.midY
        guard px.isFinite, py.isFinite else { return nil }
        if requireInsideSource {
            let slackX = 1e-6 * max(1, source.width)
            let slackY = 1e-6 * max(1, source.height)
            guard px >= source.minX - slackX, px <= source.maxX + slackX,
                  py >= source.minY - slackY, py <= source.maxY + slackY else { return nil }
            return CGPoint(x: min(source.maxX, max(source.minX, px)),
                           y: min(source.maxY, max(source.minY, py)))
        }
        return CGPoint(x: px, y: py)
    }

    /// Splits a brush drag drawn on the canvas, in normalized canvas points, into strokes on the source picture.
    /// Points over empty canvas are dropped, and a stroke that leaves the picture ends where it crosses the
    /// picture's edge, so painting beside the picture never lays paint along its edge.
    public func sourceStrokes(forCanvas points: [CGPoint]) -> [[CGPoint]] {
        var strokes: [[CGPoint]] = []
        var current: [CGPoint] = []
        var previous: (canvas: CGPoint, source: CGPoint?)?
        /// The last visible point on the segment from a visible canvas point toward one that is not.
        func edge(from inside: CGPoint, toward outside: CGPoint) -> CGPoint? {
            var low = 0.0, high = 1.0
            for _ in 0..<20 {
                let middle = (low + high) / 2
                let point = CGPoint(x: inside.x + (outside.x - inside.x) * middle, y: inside.y + (outside.y - inside.y) * middle)
                if visibleSourcePoint(for: point) != nil { low = middle } else { high = middle }
            }
            return visibleSourcePoint(for: CGPoint(x: inside.x + (outside.x - inside.x) * low,
                                                   y: inside.y + (outside.y - inside.y) * low))
        }
        for point in points {
            let mapped = visibleSourcePoint(for: point)
            switch (previous?.source, mapped) {
            case (.some, .some(let here)):
                current.append(here)
            case (.some, .none):
                if let previous, let crossing = edge(from: previous.canvas, toward: point) { current.append(crossing) }
                if !current.isEmpty { strokes.append(current) }
                current = []
            case (.none, .some(let here)):
                if let previous, let crossing = edge(from: point, toward: previous.canvas), crossing != here { current.append(crossing) }
                current.append(here)
            case (.none, .none):
                break
            }
            previous = (point, mapped)
        }
        if !current.isEmpty { strokes.append(current) }
        return strokes
    }

    /// Normalized source position of a normalized canvas position.
    public func normalizedSourcePoint(for point: CGPoint) -> CGPoint {
        let pixel = sourcePoint(CGPoint(x: canvas.minX + point.x * canvas.width, y: canvas.minY + point.y * canvas.height))
        return CGPoint(x: (pixel.x - source.minX) / source.width, y: (pixel.y - source.minY) / source.height)
    }

    /// The picture quad normalized to the canvas.
    public var normalizedQuad: [CGPoint] {
        quad.map { CGPoint(x: ($0.x - canvas.minX) / canvas.width, y: ($0.y - canvas.minY) / canvas.height) }
    }

    /// Normalized canvas position of the source's centre. Always inside the picture.
    public var centre: CGPoint { normalizedPoint(forSource: CGPoint(x: 0.5, y: 0.5)) }

    // MARK: Rendering

    /// Optional corrections for optical vignetting and colour fringing, in source coordinates.
    /// They belong ahead of the colour edits, on the normalized picture. `sourceScale` is the size of `image`
    /// relative to the source it was reduced from: 1 at full resolution, 0.25 for a quarter-size preview.
    public func applyLensCorrections(to image: CIImage, removeVignetting: Bool, removeFringing: Bool,
                                     sourceScale: CGFloat = 1) -> CIImage {
        var result = image
        let extent = image.extent
        guard !extent.isInfinite, !extent.isEmpty else { return result }
        if removeFringing, let kernel = Self.fringingRemovalKernel {
            let scale = Self.fringeScale(diagonal: hypot(extent.width, extent.height), sourceScale: sourceScale)
            let reach = 4 * scale
            let soft = result.clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: scale]).cropped(to: extent)
            result = kernel.apply(extent: extent, roiCallback: { index, rect in
                index == 0 ? rect : rect.insetBy(dx: -reach - 2, dy: -reach - 2)
            }, arguments: [result, soft.clampedToExtent(), NSNumber(value: scale), NSNumber(value: reach)]) ?? result
        }
        if removeVignetting, let kernel = Self.vignettingRemovalKernel {
            result = kernel.apply(extent: extent, arguments: [
                result, CIVector(x: extent.midX, y: extent.midY), NSNumber(value: hypot(extent.width, extent.height) / 2),
            ]) ?? result
        }
        return result
    }

    /// The blur radius, in pixels of the picture being graded, at which fringing removal judges a fringe: 0.06% of
    /// the source's diagonal and at least 1.5 source pixels, shrunk with the picture, and never under half a pixel.
    /// At full resolution this is max(1.5, 0.0006 x diagonal), unchanged. A reduced preview therefore removes the
    /// same share of a fringe as the export does before it is shrunk. A floor in preview pixels over-corrected:
    /// on a 4800 x 3200 board with 0.15% lateral CA, a quarter-size preview left 0.16 of the fringe colour where
    /// the shrunk export left 0.53; judged in source pixels it leaves 0.50. Below about 0.5 px the kernel's
    /// one-pixel slope cannot see an edge, so a 260 px card would remove nothing.
    static func fringeScale(diagonal: CGFloat, sourceScale: CGFloat) -> CGFloat {
        let ratio = sourceScale.isFinite && sourceScale > 0 ? min(1, sourceScale) : 1
        return max(0.5, max(1.5, diagonal / ratio * 0.0006) * ratio)
    }

    /// Transform an image whose extent is `source` onto the canvas. Pixels outside the picture are transparent.
    /// Turns and flips copy pixels exactly. Everything else is resampled once, with a bicubic filter.
    public func apply(to image: CIImage) -> CIImage {
        if matrix == matrix_identity_double3x3 && distortionK == 0 { return image }
        let input = narrowed(image)
        guard warps else { return affine(input) }
        guard let kernel = Self.resampleKernel else { return fallbackWarp(input) }
        // Work relative to the two centres so 32-bit shader arithmetic keeps sub-pixel precision on large frames.
        let centred = Self.translation(-source.midX, -source.midY) * inverse * Self.translation(canvas.midX, canvas.midY)
        let c0 = centred.columns.0, c1 = centred.columns.1, c2 = centred.columns.2
        let warped = kernel.apply(extent: canvas, roiCallback: { _, rect in resampleRegion(for: rect) }, arguments: [
            input.clampedToExtent(),
            CIVector(x: c0.x, y: c1.x, z: c2.x), CIVector(x: c0.y, y: c1.y, z: c2.y), CIVector(x: c0.z, y: c1.z, z: c2.z),
            CIVector(x: canvas.midX, y: canvas.midY, z: source.midX, w: source.midY),
            CIVector(x: sourceRadius, y: distortionK),
            CIVector(x: source.minX, y: source.minY, z: source.maxX, w: source.maxY),
            CIVector(x: prescale, y: source.minX * (1 - prescale)),
        ])
        // Returning the unwarped picture here would misregister it against crops and masks, which use the full model.
        return warped ?? fallbackWarp(input)
    }

    /// True when the single-pass resampling kernel compiled. Without it, warps fall back to `fallbackWarp`.
    public static var resamplesWithKernel: Bool { resampleKernel != nil }

    /// The source narrowed by a filtered horizontal scale when Stretch makes it narrower; otherwise the source.
    private func narrowed(_ image: CIImage) -> CIImage {
        guard prescale < 1 else { return image }
        // Narrowing by interpolation alone would alias fine detail, so filter that step first.
        let size = CGSize(width: (source.width * prescale).rounded(), height: source.height)
        return PreviewMedia.downscale(image, scaleX: prescale, scaleY: 1, targetSize: size)
            .transformed(by: CGAffineTransform(translationX: source.minX, y: source.minY))
    }

    /// Turns, flips and stretch: an exact affine copy of the (possibly narrowed) input.
    private func affine(_ input: CIImage) -> CIImage {
        let unscale = Self.rows(1 / prescale, 0, source.minX * (1 - 1 / prescale), 0, 1, 0)
        let affine = matrix * unscale
        return input.transformed(by: CGAffineTransform(
            a: affine.columns.0.x, b: affine.columns.0.y, c: affine.columns.1.x, d: affine.columns.1.y,
            tx: affine.columns.2.x, ty: affine.columns.2.y))
    }

    /// The warp drawn with Core Image's built-in perspective filter, for when the resampling kernel is unavailable
    /// or fails. Straighten and perspective are one homography, which the filter reproduces exactly from the
    /// picture's corners, so the picture stays registered with crops and brush masks. The filter cannot bend
    /// lines, so a lens distortion correction is left out and reported once.
    func fallbackWarp(_ input: CIImage) -> CIImage {
        if distortionK != 0 { Self.reportDroppedDistortion() }
        let extent = CGRect(x: source.minX, y: source.minY, width: source.width * prescale, height: source.height)
        guard let filter = CIFilter(name: "CIPerspectiveTransformWithExtent") else {
            return CIImage(color: .clear).cropped(to: canvas)
        }
        filter.setValue(input.cropped(to: extent), forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: extent), forKey: kCIInputExtentKey)
        // `quad` holds the images of the source's bottom-left, bottom-right, top-right and top-left corners.
        filter.setValue(CIVector(cgPoint: quad[3]), forKey: "inputTopLeft")
        filter.setValue(CIVector(cgPoint: quad[2]), forKey: "inputTopRight")
        filter.setValue(CIVector(cgPoint: quad[1]), forKey: "inputBottomRight")
        filter.setValue(CIVector(cgPoint: quad[0]), forKey: "inputBottomLeft")
        let warped = filter.outputImage ?? CIImage(color: .clear)
        return warped.composited(over: CIImage(color: .clear)).cropped(to: canvas)
    }

    private static let droppedDistortion = OSAllocatedUnfairLock(initialState: false)

    private static func reportDroppedDistortion() {
        let first = droppedDistortion.withLock { reported in
            defer { reported = true }
            return !reported
        }
        if first {
            FileHandle.standardError.write(Data("Lutty: the picture resampling kernel is unavailable, so lens distortion correction is not drawn.\n".utf8))
        }
    }

    /// Where the resampling kernel reads for a canvas point, in the coordinates of its (possibly narrowed) input.
    /// Nil where the picture cannot be seen: behind the virtual camera, or past the fold of a strong barrel correction.
    private func resampleSource(_ canvasPoint: CGPoint) -> SIMD2<Double>? {
        let value = inverse * SIMD3(Double(canvasPoint.x), Double(canvasPoint.y), 1)
        guard value.z > 1e-4 else { return nil }
        let flat = SIMD2(value.x / value.z - source.midX, value.y / value.z - source.midY)
        let bend = distortionK * simd_length_squared(flat) / (sourceRadius * sourceRadius)
        guard 3 * bend < 0.999 else { return nil }
        let point = flat * (1 - bend)
        return SIMD2((source.midX + point.x - source.minX) * prescale + source.minX, source.midY + point.y)
    }

    /// The part of the kernel's input needed to draw a canvas rectangle, so large renders can be tiled.
    private func resampleRegion(for rect: CGRect) -> CGRect {
        let full = CGRect(x: source.minX, y: source.minY, width: source.width * prescale, height: source.height)
            .insetBy(dx: -3, dy: -3)
        guard !rect.isInfinite, !rect.isNull, rect.width > 0, rect.height > 0 else { return full }
        // A homography maps the rectangle to a quadrilateral, so its corners bound it. Lens distortion bends
        // the sides, so sample along them and allow for the bulge between samples.
        let steps = distortionK == 0 ? 1 : 8
        var low = SIMD2(Double.infinity, Double.infinity), high = -low
        for step in 0...steps {
            let along = Double(step) / Double(steps)
            let x = rect.minX + rect.width * along, y = rect.minY + rect.height * along
            for point in [CGPoint(x: x, y: rect.minY), CGPoint(x: x, y: rect.maxY),
                          CGPoint(x: rect.minX, y: y), CGPoint(x: rect.maxX, y: y)] {
                guard let mapped = resampleSource(point) else { return full }
                low = simd_min(low, mapped)
                high = simd_max(high, mapped)
            }
        }
        let pad = 3 + (distortionK == 0 ? 0 : 0.01 * max(high.x - low.x, high.y - low.y))
        let region = CGRect(x: low.x - pad, y: low.y - pad, width: high.x - low.x + 2 * pad, height: high.y - low.y + 2 * pad)
            .intersection(full)
        return region.isNull || region.isEmpty ? CGRect(x: full.minX, y: full.minY, width: 1, height: 1) : region
    }

    // MARK: Crops, normalized to the canvas

    public func pixels(_ rect: CGRect) -> CGRect { CropGeometry.pixels(rect, in: canvas) }

    /// True when every corner of the rectangle lies on picture.
    public func contains(_ rect: CGRect, tolerance: Double = 0.75) -> Bool {
        guard CropGeometry.isValid(rect) else { return false }
        if isRectilinear { return true }
        return margin(of: rect) >= -tolerance
    }

    /// Names the side (`left`, `right`, `bottom`, `top`) that first leaves the picture quad, or nil when valid.
    public func limitingSide(for rect: CGRect, tolerance: Double = 0.75) -> String? {
        if !CropGeometry.isValid(rect) {
            if rect.minX < 0 { return "left" }
            if rect.maxX > 1 { return "right" }
            if rect.minY < 0 { return "bottom" }
            if rect.maxY > 1 { return "top" }
            return "left"
        }
        if isRectilinear || margin(of: rect) >= -tolerance { return nil }
        let sideChecks: [(String, [CGPoint])] = [
            ("left", [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.minX, y: rect.midY), CGPoint(x: rect.minX, y: rect.maxY)]),
            ("right", [CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.midY), CGPoint(x: rect.maxX, y: rect.maxY)]),
            ("bottom", [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY)]),
            ("top", [CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.midX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]),
        ]
        return sideChecks.min { sideMargin($0.1) < sideMargin($1.1) }?.0 ?? "left"
    }

    /// Shrink a rectangle about its centre, keeping its aspect, until it lies on picture.
    public func fit(_ rect: CGRect) -> CGRect {
        guard [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite), rect.width > 0, rect.height > 0 else {
            return largest(aspect: baseAspect)
        }
        if CropGeometry.isValid(rect), isRectilinear || margin(of: rect) >= Self.inset - 0.001 { return rect }
        let anchor = centre
        let start = CGPoint(x: min(1, max(0, rect.midX)), y: min(1, max(0, rect.midY)))
        let half = SIMD2<Double>(rect.width * canvas.width / 2, rect.height * canvas.height / 2)
        var best = Self.vector(anchor)
        var scale = 0.0
        // Pull the centre toward the middle of the picture only as far as needed to keep half the crop's size.
        // A crop that hangs over the edge shrinks in place; one that has drifted off the picture moves back
        // instead of collapsing to a sliver.
        for step in 0...32 {
            let blend = Double(step) / 32
            let candidate = SIMD2<Double>(start.x + (anchor.x - start.x) * blend, start.y + (anchor.y - start.y) * blend)
            let room = limit(centre: candidate, half: half)
            if room > scale {
                best = candidate
                scale = room
            }
            if room >= 0.5 { break }
        }
        return rectangle(centre: best, half: half * min(1, max(scale, 0)))
    }

    /// The largest rectangle of a pixel aspect ratio centred on a normalized canvas point.
    public func largest(aspect: Double, centre: CGPoint? = nil) -> CGRect {
        let aspect = aspect.isFinite && aspect > 0 ? aspect : baseAspect
        if isRectilinear && centre == nil {
            let width = min(canvas.width, canvas.height * aspect)
            let height = min(canvas.height, canvas.width / aspect)
            return CGRect(x: (canvas.width - width) / 2 / canvas.width, y: (canvas.height - height) / 2 / canvas.height,
                          width: width / canvas.width, height: height / canvas.height)
        }
        let middle = centre ?? self.centre
        let half = SIMD2<Double>(aspect, 1)
        return rectangle(centre: Self.vector(middle), half: half * max(0, limit(centre: Self.vector(middle), half: half)))
    }

    /// The furthest point between two rectangles that still lies on picture. `start` must be valid.
    public func constrain(from start: CGRect, to target: CGRect) -> CGRect {
        if isRectilinear || margin(of: target) >= Self.inset - 0.001 { return target }
        guard margin(of: start) >= -0.75 else { return fit(target) }
        var reached = furthest(from: start, to: target)
        // A resize that keeps its shape has one direction to travel, so it stops where it first touches the edge.
        // Moves and free resizes carry on along whichever axis is still clear, so the crop slides along the edge.
        let resized = abs(target.width - start.width) > 1e-12 || abs(target.height - start.height) > 1e-12
        let keepsShape = abs(start.width * target.height - target.width * start.height) <= 1e-9
        if !resized || !keepsShape {
            reached = furthest(from: reached, to: CGRect(x: target.minX, y: reached.minY,
                                                         width: target.width, height: reached.height))
            reached = furthest(from: reached, to: CGRect(x: reached.minX, y: target.minY,
                                                         width: reached.width, height: target.height))
        }
        return reached
    }

    /// The last valid rectangle on the straight path from a valid rectangle toward another.
    private func furthest(from start: CGRect, to target: CGRect) -> CGRect {
        if start == target || margin(of: target) >= Self.inset - 0.001 { return target }
        func blend(_ amount: Double) -> CGRect {
            CGRect(x: start.minX + (target.minX - start.minX) * amount, y: start.minY + (target.minY - start.minY) * amount,
                   width: start.width + (target.width - start.width) * amount,
                   height: start.height + (target.height - start.height) * amount)
        }
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if margin(of: blend(middle)) >= Self.inset - 0.001 { low = middle } else { high = middle }
        }
        return low == 0 ? start : blend(low)
    }

    /// Carry a crop made under another framing of the same source onto this one. The crop stays centred on the
    /// same source pixel and spans the same stretch of picture, then shrinks about that centre until it fits.
    /// Carrying from one fixed reference makes a slider reversible: back at the reference value, the crop is too.
    public func carry(_ rect: CGRect, from old: PictureFraming, keepingAspect: Bool = true) -> CGRect {
        guard CropGeometry.isValid(rect), old.canvas.width > 0, old.canvas.height > 0 else { return fit(rect) }
        if old.matrix == matrix, old.distortionK == distortionK, old.source == source, old.canvas == canvas {
            return fit(rect)
        }
        func moved(_ x: Double, _ y: Double) -> SIMD2<Double> {
            let target = normalizedPoint(forSource: old.normalizedSourcePoint(for: CGPoint(x: x, y: y)))
            return SIMD2(Double(target.x) * canvas.width, Double(target.y) * canvas.height)
        }
        let centre = moved(rect.midX, rect.midY)
        let across = moved(rect.maxX, rect.midY) - moved(rect.minX, rect.midY)
        let up = moved(rect.midX, rect.maxY) - moved(rect.midX, rect.minY)
        var was = SIMD2<Double>(rect.width * old.canvas.width, rect.height * old.canvas.height) / 2
        var half = SIMD2(simd_length(across), simd_length(up)) / 2
        // A quarter turn between the two framings exchanges the crop's sides.
        if abs(across.y) > abs(across.x) * 1.0001 {
            half = SIMD2(half.y, half.x)
            was = SIMD2(was.y, was.x)
        }
        guard [centre.x, centre.y, half.x, half.y].allSatisfy(\.isFinite), half.x > 0, half.y > 0 else { return fit(rect) }
        if keepingAspect, was.x > 0, was.y > 0 {
            half = was * ((half.x * half.y) / (was.x * was.y)).squareRoot()
        }
        let middle = SIMD2(centre.x / canvas.width, centre.y / canvas.height)
        let room = limit(centre: middle, half: half)
        guard room > 0 else { return fit(rectangle(centre: middle, half: half)) }
        return rectangle(centre: middle, half: half * min(1, room))
    }

    /// A rectangle of a normalized size, placed as near the requested centre as the picture allows.
    public func place(size: CGSize, near centre: CGPoint) -> CGRect {
        let width = min(1, max(0, size.width)), height = min(1, max(0, size.height))
        func rect(_ middle: CGPoint) -> CGRect {
            CGRect(x: min(max(0, middle.x - width / 2), 1 - width), y: min(max(0, middle.y - height / 2), 1 - height),
                   width: width, height: height)
        }
        if isRectilinear || margin(of: rect(centre)) >= Self.inset - 0.001 { return rect(centre) }
        let anchor = self.centre
        func blend(_ amount: Double) -> CGRect {
            rect(CGPoint(x: centre.x + (anchor.x - centre.x) * amount, y: centre.y + (anchor.y - centre.y) * amount))
        }
        guard margin(of: blend(1)) >= Self.inset - 0.001 else { return fit(blend(1)) }
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if margin(of: blend(middle)) >= Self.inset - 0.001 { high = middle } else { low = middle }
        }
        return blend(high)
    }

    // MARK: Internals

    /// Crops made by this type stay this many pixels inside the picture, so pixel rounding cannot reach its edge.
    private static let inset = 1.0

    private func pointMargin(_ normalizedPoint: CGPoint) -> Double {
        let pixel = CGPoint(x: canvas.minX + normalizedPoint.x * canvas.width,
                            y: canvas.minY + normalizedPoint.y * canvas.height)
        var result = Double.infinity
        if distortionK < 0 {
            let src = sourcePoint(pixel)
            result = min(src.x - source.minX, source.maxX - src.x, src.y - source.minY, source.maxY - src.y)
        }
        if !edges.isEmpty {
            let vec = Self.vector(pixel)
            for edge in edges { result = min(result, simd_dot(edge.normal, vec) - edge.offset) }
        }
        return result
    }

    private func sideMargin(_ points: [CGPoint]) -> Double {
        points.map(pointMargin).min() ?? -.infinity
    }

    /// Signed distance in pixels from the rectangle's nearest boundary sample to the picture's edge. Negative when outside.
    private func margin(of rect: CGRect) -> Double {
        var points = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                      CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
        if distortionK < 0 {
            points.append(contentsOf: [
                CGPoint(x: rect.midX, y: rect.minY), CGPoint(x: rect.midX, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.midY), CGPoint(x: rect.maxX, y: rect.midY),
            ])
        }
        return sideMargin(points)
    }

    /// The scale at which a half-extent, in pixels, centred on a normalized point first touches the inset picture edge.
    private func limit(centre: SIMD2<Double>, half: SIMD2<Double>) -> Double {
        let pixel = SIMD2<Double>(canvas.minX + centre.x * canvas.width, canvas.minY + centre.y * canvas.height)
        var result = min((pixel.x - canvas.minX) / half.x, (canvas.maxX - pixel.x) / half.x,
                         (pixel.y - canvas.minY) / half.y, (canvas.maxY - pixel.y) / half.y)
        if isRectilinear { return result }
        for edge in edges {
            let room = simd_dot(edge.normal, pixel) - edge.offset - Self.inset
            let reach = abs(edge.normal.x) * half.x + abs(edge.normal.y) * half.y
            if reach > 0 { result = min(result, room / reach) }
        }
        if distortionK < 0 && result > 0 {
            // Under pincushion correction, corners pull outside the source; refine scale with binary search.
            var low = 0.0, high = result
            for _ in 0..<24 {
                let mid = (low + high) / 2
                let candidate = rectangle(centre: centre, half: half * mid)
                if margin(of: candidate) >= Self.inset - 0.001 { low = mid } else { high = mid }
            }
            result = low
        }
        return result
    }

    private func rectangle(centre: SIMD2<Double>, half: SIMD2<Double>) -> CGRect {
        let width = max(1, half.x * 2) / canvas.width, height = max(1, half.y * 2) / canvas.height
        return CGRect(x: min(max(0, centre.x - width / 2), 1 - min(1, width)),
                      y: min(max(0, centre.y - height / 2), 1 - min(1, height)),
                      width: min(1, width), height: min(1, height))
    }

    private static func vector(_ point: CGPoint) -> SIMD2<Double> { SIMD2(Double(point.x), Double(point.y)) }

    private static func corners(of rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
    }

    private static func project(_ matrix: simd_double3x3, _ point: CGPoint) -> CGPoint {
        let value = matrix * SIMD3(point.x, point.y, 1)
        return CGPoint(x: value.x / value.z, y: value.y / value.z)
    }

    private static func rows(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ e: Double, _ f: Double) -> simd_double3x3 {
        simd_double3x3(rows: [SIMD3(a, b, c), SIMD3(d, e, f), SIMD3(0, 0, 1)])
    }

    private static func translation(_ x: Double, _ y: Double) -> simd_double3x3 { rows(1, 0, x, 0, 1, y) }

    /// `K · Ry(pan) · Rx(tilt) · K⁻¹` for a camera whose principal point is the frame centre.
    private static func camera(vertical: Double, horizontal: Double, focal: Double) -> simd_double3x3 {
        let tilt = -vertical * .pi / 180, pan = horizontal * .pi / 180
        let aboutX = simd_double3x3(rows: [SIMD3(1, 0, 0), SIMD3(0, cos(tilt), -sin(tilt)), SIMD3(0, sin(tilt), cos(tilt))])
        let aboutY = simd_double3x3(rows: [SIMD3(cos(pan), 0, sin(pan)), SIMD3(0, 1, 0), SIMD3(-sin(pan), 0, cos(pan))])
        let intrinsics = simd_double3x3(diagonal: SIMD3(focal, focal, 1))
        return intrinsics * aboutY * aboutX * intrinsics.inverse
    }

    /// One resample for the whole geometry: inverse homography, radial lens term, then a Catmull-Rom filter.
    /// The input is edge-clamped and the picture's own outline is applied as coverage, so edges are
    /// antialiased without darkening the pixels just inside them.
    private static let resampleKernel = CIKernel(source: ResampleKernels.catmullRom16Tap + """
        kernel vec4 resamplePicture(sampler image, vec3 row0, vec3 row1, vec3 row2, vec4 centres, vec2 lens,
                                    vec4 bounds, vec2 post) {
            vec2 d = destCoord() - centres.xy;
            vec3 p = vec3(d.x, d.y, 1.0);
            float w = dot(row2, p);
            vec2 plane = vec2(dot(row0, p), dot(row1, p)) / max(w, 0.0001);
            float bend = lens.y * dot(plane, plane) / (lens.x * lens.x);
            vec2 src = centres.zw + plane * (1.0 - bend);
            float inside = min(min(src.x - bounds.x, bounds.z - src.x), min(src.y - bounds.y, bounds.w - src.y));
            float cover = clamp(inside + 0.5, 0.0, 1.0) * step(0.0001, w) * step(3.0 * bend, 0.999);
            vec2 q = vec2(src.x * post.x + post.y, src.y);
            return sampleCatmullRom16Tap(image, q) * cover;
        }
        """)

    /// Natural vignetting follows the cos⁴ law: a point at field angle θ receives cos⁴θ of the axial light.
    /// With radius `r` in half-diagonals and tan²θ = 0.414 at the corner, the gain `(1 + 0.414 r²)²` restores
    /// one stop there. It is applied to linear light, and held back where it would push a channel past white,
    /// so highlights keep their hue instead of clipping.
    private static let vignettingRemovalKernel = CIColorKernel(source: StyleKernels.rec709 + """
        kernel vec4 removeVignetting(__sample pixel, vec2 centre, float radius) {
            vec2 delta = (destCoord() - centre) / max(radius, 1.0);
            float falloff = 1.0 + 0.414 * min(dot(delta, delta), 1.0);
            vec4 p = unpremultiply(pixel);
            vec3 light = linearRGB(p.rgb);
            float peak = max(light.r, max(light.g, light.b));
            float gain = max(1.0, min(falloff * falloff, 1.0 / max(peak, 0.0001)));
            vec3 corrected = gain > 1.0 ? displayRGB(light * gain) : p.rgb;
            return premultiply(vec4(corrected, p.a));
        }
        """)

    /// Defringing by the rule that a pixel beside a brightness edge is some mixture of the colours on either
    /// side of that edge. In chromaticity (colour divided by brightness) every such mixture lies on the line
    /// between the two sides, so a pixel off that line, whose colour is also too thin to register once the
    /// picture is blurred, is a fringe and is moved onto the line with its brightness kept. This needs no
    /// lens data, treats either direction of chromatic aberration and purple fringing alike, and leaves clean
    /// edges, flat colour and coloured objects as they are. `scale` is the blur radius of `soft`; `reach` is
    /// how far across the edge the side colours are read.
    private static let fringingRemovalKernel = CIKernel(source: StyleKernels.rec709 + """
        kernel vec4 removeFringing(sampler image, sampler soft, float scale, float reach) {
            vec2 at = destCoord();
            vec4 p = unpremultiply(sample(image, samplerCoord(image)));
            vec3 here = sample(soft, samplerTransform(soft, at)).rgb;
            vec2 slope = vec2(
                luma(sample(soft, samplerTransform(soft, at + vec2(1.0, 0.0))).rgb)
                    - luma(sample(soft, samplerTransform(soft, at - vec2(1.0, 0.0))).rgb),
                luma(sample(soft, samplerTransform(soft, at + vec2(0.0, 1.0))).rgb)
                    - luma(sample(soft, samplerTransform(soft, at - vec2(0.0, 1.0))).rgb));
            float edge = length(slope);
            vec2 across = slope / max(edge, 0.00001) * reach;
            vec3 sideA = sample(soft, samplerTransform(soft, at + across)).rgb;
            vec3 sideB = sample(soft, samplerTransform(soft, at - across)).rgb;
            float y = max(luma(p.rgb), 0.02);
            vec3 c = p.rgb / y;
            vec3 ca = sideA / max(luma(sideA), 0.02);
            vec3 cb = sideB / max(luma(sideB), 0.02);
            vec3 cs = here / max(luma(here), 0.02);
            vec3 span = cb - ca;
            vec3 onLine = ca + span * clamp(dot(c - ca, span) / max(dot(span, span), 0.000001), 0.0, 1.0);
            float stray = length(c - onLine);
            float thin = length(c - cs) / max(stray, 0.0001);
            float amount = smoothstep(0.04, 0.12, edge * scale) * smoothstep(0.06, 0.18, stray) * smoothstep(0.25, 0.5, thin);
            vec3 corrected = amount > 0.0 ? y * mix(c, onLine, amount) : p.rgb;
            return premultiply(vec4(corrected, p.a));
        }
        """)
}

public extension Grade {
    /// The transform and canvas for a source frame under this edit's geometry.
    func framing(in source: CGRect) -> PictureFraming {
        PictureFraming(source: source, geometry: geometry)
    }

    /// The crop normalized to a framing's canvas. A stored rectangle is pulled onto picture if it strays off it.
    func normalizedCrop(in framing: PictureFraming) -> CGRect {
        if let cropRectangle, CropGeometry.isValid(cropRectangle) { return framing.fit(cropRectangle) }
        let canvas = framing.canvas
        guard canvas.width > 0, canvas.height > 0 else { return CropGeometry.full }
        if framing.isRectilinear {
            let bounds = crop.rectangle(in: CGRect(origin: .zero, size: canvas.size), customRatio: effectiveCropRatio)
            return CGRect(x: bounds.minX / canvas.width, y: bounds.minY / canvas.height,
                          width: bounds.width / canvas.width, height: bounds.height / canvas.height)
        }
        return framing.largest(aspect: effectiveCropRatio ?? framing.baseAspect)
    }
}

public extension FrameCrop {
    /// The tile with the same shape after a quarter turn, when there is a named counterpart.
    var turned: FrameCrop? {
        switch self {
        case .original: .original
        case .square: .square
        case .portrait: .landscape5x4
        case .landscape5x4: .portrait
        case .classicPortrait: .classic
        case .classic: .classicPortrait
        case .photoPortrait: .photo
        case .photo: .photoPortrait
        case .vertical: .wide
        case .wide: .vertical
        case .portrait5x7, .panorama, .cinema, .custom: nil
        }
    }

    /// The named tile whose ratio is within half a percent of a value.
    static func named(_ ratio: Double) -> FrameCrop? {
        guard ratio.isFinite, ratio > 0 else { return nil }
        return allCases.first { tile in tile.ratio.map { abs($0 - ratio) <= 0.005 * max($0, ratio) } ?? false }
    }
}

public extension Grade {
    /// Turn the framed picture by 90°, carrying the crop and the saved crops with it.
    /// A tile without a named counterpart becomes the named tile of the inverted ratio when there is one,
    /// and `.custom` otherwise, so every tile turns cleanly and four turns return the original.
    mutating func turnPicture(clockwise: Bool, sourceSize: CGSize) {
        var rectangle = cropRectangle
        let inverted = crop.turned == nil ? effectiveCropRatio.map { 1 / $0 } : nil
        if rectangle == nil, crop.turned == nil || !geometry.isIdentity && crop != .original {
            rectangle = normalizedCrop(for: sourceSize)
        }
        geometry.turn(clockwise: clockwise)
        geometry = geometry.normalized
        cropRectangle = rectangle.map { Self.turned($0, clockwise: clockwise) }
        if let turned = crop.turned {
            crop = turned
            customCropRatio = nil
        } else if let inverted, let named = FrameCrop.named(inverted) {
            crop = named
            customCropRatio = nil
        } else if let inverted, FrameCrop.customRatioRange.contains(inverted) {
            crop = .custom
            customCropRatio = inverted
        } else {
            crop = .original
            customCropRatio = nil
        }
        // A crop saved for 16:9 covers a 9:16 shape once the picture is on its side.
        var variants: [String: CGRect] = [:]
        for key in cropVariants.keys.sorted() {
            guard let rect = cropVariants[key] else { continue }
            var name = key
            if let tile = FrameCrop(rawValue: key), let counterpart = tile.turned {
                name = counterpart.rawValue
            } else if let ratio = FrameCrop(rawValue: key)?.ratio ?? FrameCrop.parseRatio(key) {
                name = FrameCrop.named(1 / ratio)?.rawValue ?? FrameCrop.formatRatio(1 / ratio)
            }
            if variants[name] == nil { variants[name] = Self.turned(rect, clockwise: clockwise) }
        }
        cropVariants = variants
    }

    /// Mirror the framed picture, carrying the crop and the saved crops with it.
    mutating func flipPicture(horizontal: Bool) {
        geometry.flip(horizontal: horizontal)
        geometry = geometry.normalized
        cropRectangle = cropRectangle.map { Self.flipped($0, horizontal: horizontal) }
        cropVariants = cropVariants.mapValues { Self.flipped($0, horizontal: horizontal) }
    }

    /// Exchange portrait and landscape orientation of the crop about its centre.
    /// The crop keeps its share of the largest crop that fits at that centre, so a full-frame crop stays as large
    /// as the picture allows and swapping twice returns the same rectangle.
    mutating func swapCropOrientation(sourceSize: CGSize) {
        guard sourceSize.width > 0, sourceSize.height > 0, crop != .square else { return }
        let framing = framing(in: CGRect(origin: .zero, size: sourceSize))
        let current = normalizedCrop(in: framing)
        let width = current.width * framing.canvas.width, height = current.height * framing.canvas.height
        guard width > 0, height > 0 else { return }
        let currentAspect = width / height
        let targetAspect: Double
        if let turned = crop.turned, turned != .original, let ratio = turned.ratio {
            crop = turned
            customCropRatio = nil
            targetAspect = ratio
        } else if let ratio = effectiveCropRatio {
            targetAspect = 1 / ratio
            if let named = FrameCrop.named(targetAspect) {
                crop = named
                customCropRatio = nil
            } else {
                crop = .custom
                customCropRatio = min(FrameCrop.customRatioRange.upperBound,
                                      max(FrameCrop.customRatioRange.lowerBound, targetAspect))
            }
        } else {
            targetAspect = 1 / max(0.2, min(5.0, currentAspect))
        }
        let centre = CGPoint(x: current.midX, y: current.midY)
        let before = framing.largest(aspect: currentAspect, centre: centre)
        let after = framing.largest(aspect: targetAspect, centre: centre)
        let share = before.width > 0 ? min(1, current.width / before.width) : 1
        cropRectangle = framing.fit(CGRect(x: centre.x - after.width * share / 2, y: centre.y - after.height * share / 2,
                                           width: after.width * share, height: after.height * share))
    }

    static func turned(_ rect: CGRect, clockwise: Bool) -> CGRect {
        clockwise ? CGRect(x: rect.minY, y: 1 - rect.maxX, width: rect.height, height: rect.width)
            : CGRect(x: 1 - rect.maxY, y: rect.minX, width: rect.height, height: rect.width)
    }

    static func flipped(_ rect: CGRect, horizontal: Bool) -> CGRect {
        horizontal ? CGRect(x: 1 - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
            : CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// Source camera and pixel geometry metadata helpers.
public enum PictureMetadata {
    /// Read 35 mm-equivalent focal length from EXIF metadata when available.
    public static func focalLength35(for url: URL) -> Double? {
        stillProperties(for: url).focalLength35
    }

    /// Read the upright dimensions and focal length together when loading a still.
    public static func stillProperties(for url: URL) -> (size: CGSize?, focalLength35: Double?) {
        guard !GradeEngine.isVideo(url),
              let source = CGImageSourceCreateWithURL(url.mediaFile as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), nil)
                as? [CFString: Any] else { return (nil, nil) }
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
        let turn = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let size = turn > 4 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let focal = (exif?[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.doubleValue
        return (width > 0 && height > 0 ? size : nil, focal.flatMap { PictureGeometry.focalLengthRange.contains($0) ? $0 : nil })
    }

    /// Detect non-square pixel aspect ratio (SAR) declared by a video container when decoded frames do not already apply it.
    /// Returns nil when pixels are square (within 1%) or already corrected by AVFoundation.
    public static func pixelAspectRatio(for url: URL) async -> Double? {
        guard GradeEngine.isVideo(url) else { return nil }
        let ext = url.pathExtension.lowercased()
        if ext == "mkv" {
            return await ffprobeSampleAspectRatio(for: url)
        }
        let asset = AVURLAsset(url: url.mediaFile)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let descriptions = try? await track.load(.formatDescriptions),
              let format = descriptions.first else { return nil }
        let extensions = CMFormatDescriptionGetExtensions(format) as? [CFString: Any]
        guard let pasp = extensions?[kCMFormatDescriptionExtension_PixelAspectRatio] as? [CFString: Any],
              let h = (pasp[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing] as? NSNumber)?.doubleValue,
              let v = (pasp[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing] as? NSNumber)?.doubleValue,
              h > 0, v > 0 else { return nil }
        let ratio = h / v
        guard abs(ratio - 1) > 0.01, PictureGeometry.stretchRange.contains(ratio) else { return nil }
        // Check if AVFoundation's naturalSize already incorporates the pixel aspect ratio vs encoded dimensions.
        let encoded = CMVideoFormatDescriptionGetDimensions(format)
        let natural = (try? await track.load(.naturalSize)) ?? .zero
        if encoded.width > 0, encoded.height > 0, natural.width > 0, natural.height > 0 {
            let naturalRatio = (natural.width / natural.height) / (Double(encoded.width) / Double(encoded.height))
            if abs(naturalRatio - ratio) < 0.02 {
                // AVFoundation already scales naturalSize; decoded CVPixelBuffers are still encoded pixels,
                // so Lutty's video frame (which uses CVPixelBuffer directly without scaling to naturalSize) needs `ratio`.
                return ratio
            }
        }
        return ratio
    }

    private static func ffprobeSampleAspectRatio(for url: URL) async -> Double? {
        guard let tools = try? FFmpegTools(),
              let data = try? await FFmpegCall.run(tools.ffprobe, arguments: [
                  "-v", "error", "-select_streams", "v:0",
                  "-show_entries", "stream=sample_aspect_ratio",
                  "-of", "default=noprint_wrappers=1:nokey=1", url.mediaFile.path,
              ], title: "inspect sample aspect ratio") else { return nil }
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ratio = FrameCrop.parseRatio(output),
              abs(ratio - 1) > 0.01, PictureGeometry.stretchRange.contains(ratio) else { return nil }
        return ratio
    }
}

/// Shared resampling CIKL helpers used by geometry and stabilisation kernels.
internal enum ResampleKernels {
    /// 16-tap Catmull-Rom bicubic sampler preserving pixel-center coordinates and clamped alpha.
    static let catmullRom16Tap = """
        vec4 sampleCatmullRom16Tap(sampler image, vec2 coord) {
            vec2 base = floor(coord - 0.5) + 0.5;
            vec2 t = coord - base;
            vec4 wx = vec4(((-0.5 * t.x + 1.0) * t.x - 0.5) * t.x, (1.5 * t.x - 2.5) * t.x * t.x + 1.0,
                           ((-1.5 * t.x + 2.0) * t.x + 0.5) * t.x, (0.5 * t.x - 0.5) * t.x * t.x);
            vec4 wy = vec4(((-0.5 * t.y + 1.0) * t.y - 0.5) * t.y, (1.5 * t.y - 2.5) * t.y * t.y + 1.0,
                           ((-1.5 * t.y + 2.0) * t.y + 0.5) * t.y, (0.5 * t.y - 0.5) * t.y * t.y);
            vec4 r0 = sample(image, samplerTransform(image, base + vec2(-1.0, -1.0))) * wx.x
                + sample(image, samplerTransform(image, base + vec2(0.0, -1.0))) * wx.y
                + sample(image, samplerTransform(image, base + vec2(1.0, -1.0))) * wx.z
                + sample(image, samplerTransform(image, base + vec2(2.0, -1.0))) * wx.w;
            vec4 r1 = sample(image, samplerTransform(image, base + vec2(-1.0, 0.0))) * wx.x
                + sample(image, samplerTransform(image, base)) * wx.y
                + sample(image, samplerTransform(image, base + vec2(1.0, 0.0))) * wx.z
                + sample(image, samplerTransform(image, base + vec2(2.0, 0.0))) * wx.w;
            vec4 r2 = sample(image, samplerTransform(image, base + vec2(-1.0, 1.0))) * wx.x
                + sample(image, samplerTransform(image, base + vec2(0.0, 1.0))) * wx.y
                + sample(image, samplerTransform(image, base + vec2(1.0, 1.0))) * wx.z
                + sample(image, samplerTransform(image, base + vec2(2.0, 1.0))) * wx.w;
            vec4 r3 = sample(image, samplerTransform(image, base + vec2(-1.0, 2.0))) * wx.x
                + sample(image, samplerTransform(image, base + vec2(0.0, 2.0))) * wx.y
                + sample(image, samplerTransform(image, base + vec2(1.0, 2.0))) * wx.z
                + sample(image, samplerTransform(image, base + vec2(2.0, 2.0))) * wx.w;
            vec4 value = r0 * wy.x + r1 * wy.y + r2 * wy.z + r3 * wy.w;
            value.a = clamp(value.a, 0.0, 1.0);
            return value;
        }

        """
}

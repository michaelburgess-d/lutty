import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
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
    /// Remove optical corner darkening before geometry.
    public var removeVignetting = false
    /// Reduce lateral chromatic aberration near edges.
    public var removeFringing = false
    /// Enable Apple's RAW lens profile correction when decoding supported ARW files.
    public var rawLensCorrection = false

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
        rawLensCorrection = try values.decodeIfPresent(Bool.self, forKey: .rawLensCorrection) ?? false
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
        if rawLensCorrection { try values.encode(true, forKey: .rawLensCorrection) }
    }

    public var hasPerspective: Bool { vertical != 0 || horizontal != 0 }

    /// True when the picture is rendered with identical pixels to the source.
    public var isIdentity: Bool {
        let value = normalized
        return value.quarterTurns == 0 && !value.flipHorizontal && !value.flipVertical && value.stretch == 1 &&
            !value.hasPerspective && value.straighten == 0 && value.distortion == 0 &&
            !value.removeVignetting && !value.removeFringing && !value.rawLensCorrection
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
    private let usesPerspective: Bool
    /// Radial distortion strength `k = 0.30 * distortion`. Zero when unused.
    private let distortionK: Double
    private let sourceRadius: Double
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
            usesPerspective = false
            edges = []
            return
        }
        var transform = Self.translation(-source.midX, -source.midY)
        let stretchedWidth = geometry.stretch == 1 ? source.width : max(1, (source.width * geometry.stretch).rounded())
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
        isRectilinear = !perspective && geometry.straighten == 0 && distortionK == 0
        usesPerspective = perspective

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
                // Invert rs = ru * (1 - k * ru^2) via Newton's method.
                var ru = rs
                for _ in 0..<8 {
                    let f = ru * (1 - distortionK * ru * ru) - rs
                    let df = 1 - 3 * distortionK * ru * ru
                    guard abs(df) > 1e-6 else { break }
                    ru -= f / df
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

    /// Optional optical vignetting and lateral chromatic aberration removal in source coordinates.
    public func applyLensCorrections(to image: CIImage, removeVignetting: Bool, removeFringing: Bool) -> CIImage {
        var result = image
        let extent = image.extent
        guard !extent.isInfinite, !extent.isEmpty else { return result }
        if removeVignetting, let kernel = Self.vignettingRemovalKernel {
            result = kernel.apply(extent: extent, arguments: [
                result, CIVector(x: extent.midX, y: extent.midY), NSNumber(value: hypot(extent.width, extent.height) / 2),
            ]) ?? result
        }
        if removeFringing, let kernel = Self.fringingRemovalKernel {
            result = kernel.apply(extent: extent, roiCallback: { _, rect in rect.insetBy(dx: -4, dy: -4) },
                                  arguments: [result, CIVector(x: extent.midX, y: extent.midY),
                                              NSNumber(value: hypot(extent.width, extent.height) / 2)]) ?? result
        }
        return result
    }

    /// Transform an image whose extent is `source` onto the canvas. Pixels outside the picture are transparent.
    public func apply(to image: CIImage) -> CIImage {
        if matrix == matrix_identity_double3x3 && distortionK == 0 { return image }
        if distortionK != 0, let kernel = Self.combinedWarpKernel {
            // Single-pass combined inverse homography + radial lens warp.
            let c0 = inverse.columns.0, c1 = inverse.columns.1, c2 = inverse.columns.2
            let row0 = CIVector(x: c0.x, y: c1.x, z: c2.x)
            let row1 = CIVector(x: c0.y, y: c1.y, z: c2.y)
            let row2 = CIVector(x: c0.z, y: c1.z, z: c2.z)
            let params = CIVector(x: source.midX, y: source.midY, z: sourceRadius, w: distortionK)
            return kernel.apply(extent: canvas, roiCallback: { _, _ in source }, image: image,
                                arguments: [row0, row1, row2, params]) ?? image
        }
        guard usesPerspective else {
            return image.transformed(by: CGAffineTransform(
                a: matrix.columns.0.x, b: matrix.columns.0.y, c: matrix.columns.1.x, d: matrix.columns.1.y,
                tx: matrix.columns.2.x, ty: matrix.columns.2.y))
        }
        return image.applyingFilter("CIPerspectiveTransform", parameters: [
            "inputBottomLeft": CIVector(cgPoint: quad[0]), "inputBottomRight": CIVector(cgPoint: quad[1]),
            "inputTopRight": CIVector(cgPoint: quad[2]), "inputTopLeft": CIVector(cgPoint: quad[3]),
        ])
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
        // Pull the centre toward the middle of the picture only as far as needed to leave room.
        for step in 0...32 {
            let blend = Double(step) / 32
            let candidate = SIMD2<Double>(start.x + (anchor.x - start.x) * blend, start.y + (anchor.y - start.y) * blend)
            let room = limit(centre: candidate, half: half)
            if room > scale {
                best = candidate
                scale = room
            }
            if room >= 0.02 { break }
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
        if distortionK != 0 {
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
        if distortionK != 0 {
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

    private static let combinedWarpKernel = CIWarpKernel(source: """
        kernel vec2 homographyAndRadial(vec3 row0, vec3 row1, vec3 row2, vec4 params) {
            vec2 dest = destCoord();
            vec3 p = vec3(dest.x, dest.y, 1.0);
            float w = dot(row2, p);
            vec2 undistorted = vec2(dot(row0, p) / w, dot(row1, p) / w);
            vec2 delta = undistorted - params.xy;
            vec2 norm = delta / params.z;
            float r2 = dot(norm, norm);
            float scale = 1.0 - params.w * r2;
            return params.xy + delta * scale;
        }
        """)

    private static let vignettingRemovalKernel = CIColorKernel(source: """
        kernel vec4 removeVignetting(__sample pixel, vec2 centre, float radius) {
            vec2 delta = (destCoord() - centre) / max(radius, 1.0);
            float r2 = clamp(dot(delta, delta), 0.0, 1.5);
            float gain = 1.0 + 0.28 * r2 + 0.14 * r2 * r2;
            vec4 p = unpremultiply(pixel);
            return premultiply(vec4(min(vec3(1.0), p.rgb * gain), p.a));
        }
        """)

    private static let fringingRemovalKernel = CIKernel(source: """
        kernel vec4 removeFringing(sampler image, vec2 centre, float radius) {
            vec2 pos = destCoord();
            vec2 delta = pos - centre;
            float r2 = dot(delta, delta) / max(radius * radius, 1.0);
            vec2 shift = delta * (0.0022 * r2);
            vec4 rSample = sample(image, samplerTransform(image, pos - shift));
            vec4 gSample = sample(image, samplerTransform(image, pos));
            vec4 bSample = sample(image, samplerTransform(image, pos + shift));
            return vec4(rSample.r, gSample.g, bSample.b, gSample.a);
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
}

public extension Grade {
    /// Turn the framed picture by 90°, carrying the crop with it.
    /// Aspect tiles without a named counterpart become `.custom` with the inverted ratio so every tile turns cleanly.
    mutating func turnPicture(clockwise: Bool, sourceSize: CGSize) {
        var rectangle = cropRectangle
        let invertedCustom: Double? = {
            if let turned = crop.turned { return turned == .custom ? customCropRatio.map { 1 / $0 } : nil }
            return effectiveCropRatio.map { 1 / $0 }
        }()
        if rectangle == nil, crop.turned == nil || !geometry.isIdentity && crop != .original {
            rectangle = normalizedCrop(for: sourceSize)
        }
        geometry.turn(clockwise: clockwise)
        geometry = geometry.normalized
        cropRectangle = rectangle.map { Self.turned($0, clockwise: clockwise) }
        if let turned = crop.turned {
            crop = turned
            if turned != .custom { customCropRatio = nil }
        } else if let invertedCustom, FrameCrop.customRatioRange.contains(invertedCustom) {
            crop = .custom
            customCropRatio = invertedCustom
        } else {
            crop = .original
            customCropRatio = nil
        }
    }

    /// Mirror the framed picture, carrying the crop with it.
    mutating func flipPicture(horizontal: Bool) {
        geometry.flip(horizontal: horizontal)
        geometry = geometry.normalized
        cropRectangle = cropRectangle.map { Self.flipped($0, horizontal: horizontal) }
    }

    /// Exchange portrait and landscape orientation of the crop about its centre and re-fit inside the picture quad.
    mutating func swapCropOrientation(sourceSize: CGSize) {
        guard sourceSize.width > 0, sourceSize.height > 0 else { return }
        let framing = framing(in: CGRect(origin: .zero, size: sourceSize))
        let current = normalizedCrop(in: framing)
        let currentPixelRect = framing.pixels(current)
        let currentAspect = currentPixelRect.height > 0 ? currentPixelRect.width / currentPixelRect.height : framing.baseAspect
        let targetAspect: Double
        if let turned = crop.turned, turned != .original, turned != .square, let ratio = turned.ratio {
            crop = turned
            customCropRatio = nil
            targetAspect = ratio
        } else if crop == .square {
            return
        } else if let ratio = effectiveCropRatio {
            let swapped = 1 / ratio
            if let matching = FrameCrop.allCases.first(where: { $0.ratio.map { abs($0 - swapped) < 0.002 } ?? false }) {
                crop = matching
                customCropRatio = nil
            } else if FrameCrop.customRatioRange.contains(swapped) {
                crop = .custom
                customCropRatio = swapped
            }
            targetAspect = swapped
        } else {
            targetAspect = 1 / max(0.2, min(5.0, currentAspect))
        }
        // Keep the same area as closely as possible about the current centre, then fit inside the quad.
        let area = currentPixelRect.width * currentPixelRect.height
        let newWidth = sqrt(area * targetAspect) / framing.canvas.width
        let newHeight = sqrt(area / targetAspect) / framing.canvas.height
        let candidate = CGRect(x: current.midX - newWidth / 2, y: current.midY - newHeight / 2,
                               width: newWidth, height: newHeight)
        cropRectangle = framing.fit(candidate)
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
        guard !GradeEngine.isVideo(url),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] else { return nil }
        if let value = (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.doubleValue,
           value.isFinite, PictureGeometry.focalLengthRange.contains(value) {
            return value
        }
        return nil
    }

    /// Detect non-square pixel aspect ratio (SAR) declared by a video container when decoded frames do not already apply it.
    /// Returns nil when pixels are square (within 1%) or already corrected by AVFoundation.
    public static func pixelAspectRatio(for url: URL) async -> Double? {
        guard GradeEngine.isVideo(url) else { return nil }
        let ext = url.pathExtension.lowercased()
        if ext == "mkv" {
            return await ffprobeSampleAspectRatio(for: url)
        }
        let asset = AVURLAsset(url: url)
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
                  "-of", "default=noprint_wrappers=1:nokey=1", url.path,
              ], title: "inspect sample aspect ratio") else { return nil }
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ratio = FrameCrop.parseRatio(output),
              abs(ratio - 1) > 0.01, PictureGeometry.stretchRange.contains(ratio) else { return nil }
        return ratio
    }
}

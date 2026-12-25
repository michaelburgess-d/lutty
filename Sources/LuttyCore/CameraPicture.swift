import CoreImage
import Foundation
import LuttyFoundation
import ImageIO
import os
import simd

/// The screen-sized picture a camera puts inside a photo. It decodes in a few milliseconds, so the viewer shows it while
/// the exact preview is made. It is never used for anything but showing.
struct CameraPicture {
    /// Smaller ones, such as the 160-pixel Exif thumbnail, would look blurred.
    private static let minimumLongEdge = 1000
    private static let maximumBytes = 16 << 20

    let image: CGImage
    /// Exif orientation of `image`.
    let orientation: Int
    /// Photos with the same value were drawn the same way by the same camera. Nil unless the file is a RAW, whose
    /// exact preview macOS draws in its own colours.
    let rendering: String?

    /// Nil when the photo has none that is large enough.
    static func read(_ url: URL) -> CameraPicture? {
        switch url.pathExtension.lowercased() {
        case "arw": raw(url)
        case "jpg", "jpeg": jpeg(url)
        case "heic", "heif", "hif": heif(url)
        default: nil
        }
    }

    private static func raw(_ url: URL) -> CameraPicture? {
        guard let source = try? SonyByteSource.open(url, limit: maximumBytes), let raw = try? SonyRawFile(source),
              let range = raw.screenJPEG, let image = decode(range, of: source) else { return nil }
        return CameraPicture(image: image.picture, orientation: raw.orientation, rendering: rendering(of: raw))
    }

    private static func rendering(of raw: SonyRawFile) -> String { "\(raw.model ?? "")|\(raw.creativeLook ?? "")" }

    /// `rendering` without decoding the picture.
    static func rendering(ofRaw url: URL) -> String? {
        (try? SonyByteSource.open(url, limit: maximumBytes)).flatMap { try? SonyRawFile($0) }.map(rendering)
    }

    /// Cameras list extra pictures of a JPEG in its multi-picture segment (CIPA DC-007).
    private static func jpeg(_ url: URL) -> CameraPicture? {
        guard let source = try? SonyByteSource.open(url, limit: maximumBytes), let range = previewRange(inJPEG: source),
              let preview = decode(range, of: source),
              let main = CGImageSourceCreateWithURL(url.mediaFile as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(main, 0, nil) as? [CFString: Any] else { return nil }
        var image = preview.picture
        // The preview may not repeat that the photo is Adobe RGB. Making the image decodes nothing.
        if !preview.hasProfile, let space = CGImageSourceCreateImageAtIndex(main, 0, nil)?.colorSpace,
           let tagged = image.copy(colorSpace: space) {
            image = tagged
        }
        let turn = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return CameraPicture(image: image, orientation: (1...8).contains(turn) ? turn : 1, rendering: nil)
    }

    private static func heif(_ url: URL) -> CameraPicture? {
        guard let source = CGImageSourceCreateWithURL(url.mediaFile as CFURL, nil) else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        let edges = (properties?[kCGImagePropertyThumbnailImages] as? [[CFString: Any]] ?? []).map {
            max(($0[kCGImagePropertyWidth] as? NSNumber)?.intValue ?? 0, ($0[kCGImagePropertyHeight] as? NSNumber)?.intValue ?? 0)
        }
        guard let edge = edges.max(), edge >= minimumLongEdge,
              let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
                  kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: edge,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as [CFString: Any] as CFDictionary) else { return nil }
        return CameraPicture(image: image, orientation: 1, rendering: nil)
    }

    private static func decode(_ range: Range<Int64>, of source: SonyByteSource) -> (picture: CGImage, hasProfile: Bool)? {
        guard range.count <= maximumBytes, let bytes = try? source.read(at: range.lowerBound, count: Int(range.count)),
              let data = CGImageSourceCreateWithData(Data(bytes) as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(data, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              max(image.width, image.height) >= minimumLongEdge else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(data, 0, nil) as? [CFString: Any]
        return (image, properties?[kCGImagePropertyProfileName] != nil)
    }

    /// Where the largest preview is that a JPEG's list of pictures names.
    static func previewRange(inJPEG source: SonyByteSource) -> Range<Int64>? {
        guard (try? source.read(at: 0, count: 2)) == [0xFF, 0xD8] else { return nil }
        var position: Int64 = 2
        for _ in 0..<32 {
            guard let header = try? source.read(at: position, count: 4), header[0] == 0xFF, header[1] != 0xDA,
                  let length = header.sonyInteger(at: 2, bytes: 2).map(Int64.init), length >= 2 else { return nil }
            defer { position += 2 + length }
            guard header[1] == 0xE2, let list = try? source.read(at: position + 4, count: Int(length) - 2),
                  list.starts(with: [0x4D, 0x50, 0x46, 0]) else { continue }
            return largestPreview(in: Array(list.dropFirst(4)), base: position + 8, size: source.size)
        }
        return nil
    }

    private static func largestPreview(in tiff: [UInt8], base: Int64, size: Int64) -> Range<Int64>? {
        let little = tiff.starts(with: [0x49, 0x49])
        func number(_ offset: Int, _ bytes: Int) -> Int? {
            tiff.sonyInteger(at: offset, bytes: bytes, littleEndian: little).map { Int($0) }
        }
        guard little || tiff.starts(with: [0x4D, 0x4D]), let directory = number(4, 4), let count = number(directory, 2) else { return nil }
        for index in 0..<min(count, 32) {
            let entry = directory + 2 + index * 12
            guard number(entry, 2) == 0xB002, let bytes = number(entry + 4, 4), let first = number(entry + 8, 4) else { continue }
            var best: Range<Int64>?
            for picture in 0..<min(bytes / 16, 16) {
                let at = first + picture * 16
                guard let kind = number(at, 4), let length = number(at + 4, 4), let offset = number(at + 8, 4),
                      // Large thumbnails only: the list also holds depth and gain maps, and the photo itself.
                      kind & 0xFFFF00 == 0x010000, offset > 0, length > (best?.count ?? 0),
                      base + Int64(offset) + Int64(length) <= size else { continue }
                best = base + Int64(offset)..<base + Int64(offset) + Int64(length)
            }
            return best
        }
        return nil
    }

    /// The picture upright and exactly where a preview of `size` will be. Nil when it shows a different part of the
    /// scene, such as one with black bars.
    func placed(at size: CGSize) -> CIImage? {
        let upright = CIImage(cgImage: image).oriented(forExifOrientation: Int32(orientation))
        let extent = upright.extent
        guard extent.width > 0, extent.height > 0, size.width > 0, size.height > 0,
              abs(extent.width / extent.height / (size.width / size.height) - 1) < 0.01, !hasBars else { return nil }
        return upright.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: size.width / extent.width, y: size.height / extent.height))
            .cropped(to: CGRect(origin: .zero, size: size))
    }

    /// What this picture takes in memory.
    var bytes: Int { image.bytesPerRow * image.height }

    /// Black along two opposite edges.
    private var hasBars: Bool {
        let side = 24
        var levels = [UInt8](repeating: 0, count: side * side)
        guard let context = CGContext(data: &levels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        func isBlack(_ line: (Int) -> Int) -> Bool { (0..<side).allSatisfy { levels[line($0)] < 6 } }
        return isBlack { $0 } && isBlack { (side - 1) * side + $0 } || isBlack { $0 * side } && isBlack { $0 * side + side - 1 }
    }
}

/// The `CameraColourMatch` of every way of drawing seen so far. The viewer and the finishing screen share what either has
/// learnt, so photos that were stepped through need not be measured again.
final class CameraColours: Sendable {
    static let shared = CameraColours()

    private struct Key: Hashable {
        let rendering: String
        let input: InputProfile
    }

    private struct State {
        var matches: [Key: CameraColourMatch] = [:]
        var isMeasuring = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func match(for rendering: String, input: InputProfile) -> CameraColourMatch? {
        state.withLock { $0.matches[Key(rendering: rendering, input: input)] }
    }

    /// Whether any camera has been measured for `input`. Without one there is no need to read a file.
    func knowsAny(for input: InputProfile) -> Bool { state.withLock { $0.matches.keys.contains { $0.input == input } } }

    /// Whether the colours of this RAW are known.
    func knows(_ photo: URL, input: InputProfile) -> Bool {
        CameraPicture.rendering(ofRaw: photo).map { match(for: $0, input: input) != nil } ?? false
    }

    /// Measures the camera's colours in a RAW against `exact`, its own development with the lens corrected. One at a time:
    /// when photos arrive faster than that, the newest one measured is near enough.
    func learn(from photo: URL, input: InputProfile, exact: CIImage, using engine: GradeEngine) {
        guard state.withLock({ state -> Bool in
            guard !state.isMeasuring else { return false }
            state.isMeasuring = true
            return true
        }) else { return }
        defer { state.withLock { $0.isMeasuring = false } }
        let extent = exact.extent
        // One that could not be measured, such as a black frame, says nothing about the next.
        guard let picture = CameraPicture.read(photo), let rendering = picture.rendering, let placed = picture.placed(at: extent.size),
              let match = CameraColourMatch(
                  camera: placed, exact: exact.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)),
                  using: engine
              ) else { return }
        state.withLock { $0.matches[Key(rendering: rendering, input: input)] = match }
    }
}

/// Turns the camera's own colours into the ones macOS develops from the same RAW, so nothing changes colour when the
/// exact preview replaces the camera's picture.
///
/// The two differ by the camera's look and tone curve, which stay the same through a shoot. They are measured on a photo
/// that has both, and used for the next ones. On an a7 IV photo the difference falls from 6 levels in 255 to 2, and for
/// linear scene light, which looks nothing like the camera's picture, from 22 to 4.
struct CameraColourMatch: Sendable {
    private static let terms = 13
    private static let grid = CGSize(width: 96, height: 64)
    /// A worse mean difference than this means the two pictures do not correspond.
    private static let largestError: Float = 0.05

    /// One colour for each term: 1, the three channels, their squares, their products and their cubes.
    private let weights: [SIMD3<Float>]

    private static func terms(_ c: SIMD3<Double>) -> [Double] {
        [1, c.x, c.y, c.z, c.x * c.x, c.y * c.y, c.z * c.z, c.x * c.y, c.y * c.z, c.z * c.x,
         c.x * c.x * c.x, c.y * c.y * c.y, c.z * c.z * c.z]
    }

    /// Compares the camera's picture with the exact preview of the same photo, both with the same extent.
    init?(camera: CIImage, exact: CIImage, using engine: GradeEngine) {
        let from = Self.colours(of: camera, using: engine), to = Self.colours(of: exact, using: engine)
        guard from.count == to.count, !from.isEmpty else { return nil }
        var matrix = [[Double]](repeating: [Double](repeating: 0, count: Self.terms), count: Self.terms)
        var result = [SIMD3<Double>](repeating: .zero, count: Self.terms)
        func add(_ input: SIMD3<Double>, _ output: SIMD3<Double>, weight: Double) {
            let terms = Self.terms(input)
            for row in terms.indices {
                for column in terms.indices { matrix[row][column] += weight * terms[row] * terms[column] }
                result[row] += weight * terms[row] * output
            }
        }
        for (input, output) in zip(from, to) { add(input, output, weight: 1 / Double(from.count)) }
        // Colours this photo does not have must stay sensible in the next one, so the whole cube weakly follows the tone
        // of the greys it does have.
        let tone = Self.tone(from, to)
        for index in 0..<125 {
            let input = SIMD3(Double(index % 5), Double(index / 5 % 5), Double(index / 25)) / 4
            add(input, SIMD3(tone(input.x), tone(input.y), tone(input.z)), weight: 0.003 / 125)
        }
        guard let solved = Self.solve(matrix, result) else { return nil }
        weights = solved.map { SIMD3<Float>($0) }
        var error = 0.0
        for (input, output) in zip(from, to) {
            let matched = zip(Self.terms(input), solved).reduce(SIMD3<Double>.zero) { $0 + $1.0 * $1.1 }
            error += simd_reduce_add(abs(matched - output)) / 3
        }
        guard Float(error / Double(from.count)) < Self.largestError else { return nil }
    }

    func apply(to image: CIImage) -> CIImage? {
        let arguments: [Any] = [image] + weights.map { CIVector(x: CGFloat($0.x), y: CGFloat($0.y), z: CGFloat($0.z)) }
        return Self.kernel?.apply(extent: image.extent, arguments: arguments)
    }

    private static let kernel = CIColorKernel(source: """
        kernel vec4 cameraColourMatch(__sample s, vec3 w0, vec3 w1, vec3 w2, vec3 w3, vec3 w4, vec3 w5, vec3 w6,
                                      vec3 w7, vec3 w8, vec3 w9, vec3 w10, vec3 w11, vec3 w12) {
            vec3 c = clamp(s.rgb, 0.0, 1.0);
            vec3 result = w0 + w1 * c.r + w2 * c.g + w3 * c.b + w4 * (c.r * c.r) + w5 * (c.g * c.g) + w6 * (c.b * c.b)
                + w7 * (c.r * c.g) + w8 * (c.g * c.b) + w9 * (c.b * c.r)
                + w10 * (c.r * c.r * c.r) + w11 * (c.g * c.g * c.g) + w12 * (c.b * c.b * c.b);
            return vec4(max(result, vec3(0.0)), 1.0);
        }
        """)

    /// A small grid of `image` in the context's working space, which is what `kernel` reads and writes.
    private static func colours(of image: CIImage, using engine: GradeEngine) -> [SIMD3<Double>] {
        guard !image.extent.isEmpty, !image.extent.isInfinite else { return [] }
        let small = PreviewMedia.downscale(image, scaleX: grid.width / image.extent.width,
                                           scaleY: grid.height / image.extent.height, targetSize: grid)
        var pixels = [SIMD4<Float>](repeating: .zero, count: Int(grid.width * grid.height))
        engine.context.render(small, toBitmap: &pixels, rowBytes: Int(grid.width) * MemoryLayout<SIMD4<Float>>.stride,
                              bounds: CGRect(origin: .zero, size: grid), format: .RGBAf, colorSpace: GradeEngine.rec709)
        return pixels.map { SIMD3(Double($0.x), Double($0.y), Double($0.z)).clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 8)) }
    }

    /// One curve through all three channels, from black to black.
    private static func tone(_ from: [SIMD3<Double>], _ to: [SIMD3<Double>]) -> (Double) -> Double {
        var matrix = [[Double]](repeating: [0, 0, 0], count: 3), result = [SIMD3<Double>](repeating: .zero, count: 3)
        for (input, output) in zip(from, to) {
            for channel in 0..<3 {
                let value = input[channel], terms = [value, value * value, value * value * value]
                for row in 0..<3 {
                    for column in 0..<3 { matrix[row][column] += terms[row] * terms[column] }
                    result[row].x += terms[row] * output[channel]
                }
            }
        }
        guard let curve = solve(matrix, result) else { return { $0 } }
        return { max(0, $0 * (curve[0].x + $0 * (curve[1].x + $0 * curve[2].x))) }
    }

    /// Gauss-Jordan elimination, with a trace of damping for photos of a single colour.
    private static func solve(_ matrix: [[Double]], _ result: [SIMD3<Double>]) -> [SIMD3<Double>]? {
        var matrix = matrix, result = result
        for index in matrix.indices { matrix[index][index] += 1e-9 }
        for index in matrix.indices {
            let pivot = matrix.indices.suffix(from: index).max { abs(matrix[$0][index]) < abs(matrix[$1][index]) } ?? index
            matrix.swapAt(index, pivot)
            result.swapAt(index, pivot)
            guard abs(matrix[index][index]) > 1e-15 else { return nil }
            for row in matrix.indices where row != index {
                let factor = matrix[row][index] / matrix[index][index]
                for column in index..<matrix.count { matrix[row][column] -= factor * matrix[index][column] }
                result[row] -= factor * result[index]
            }
        }
        let solved = matrix.indices.map { result[$0] / matrix[$0][$0] }
        return solved.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite } ? solved : nil
    }
}

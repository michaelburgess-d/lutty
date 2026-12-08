import CoreImage
import Foundation
import LuttyCore
import LuttyDesignSystem

/// Renders style cards on demand, one at a time, independently of the editor preview.
package actor StyleThumbnailRenderer {
    package struct Photo: Sendable {
        package let revision: Int
        package let image: CIImage
        /// How the photo or clip was developed: a RAW developed as scene light or log video needs scene rendering.
        package var input: InputProfile = .display
        package var rendering: LogRendering = .standard
        package var technicalLook: Cube? = nil

        package init(
            revision: Int,
            image: CIImage,
            input: InputProfile = .display,
            rendering: LogRendering = .standard,
            technicalLook: Cube? = nil
        ) {
            self.revision = revision
            self.image = image
            self.input = input
            self.rendering = rendering
            self.technicalLook = technicalLook
        }
    }

    private lazy var engine = GradeEngine()
    private lazy var reference = Self.makeReference()
    private let images = NSCache<NSString, CGImage>()
    private var currentPhoto: Photo?
    /// The size of `currentPhoto` relative to the photo it was reduced from.
    private var currentPhotoScale: CGFloat = 1
    private var cacheGeneration = 0

    package init() {
        images.totalCostLimit = 8 * 1024 * 1024
    }

    package func reset(to generation: Int) {
        guard generation > cacheGeneration else { return }
        cacheGeneration = generation
        images.removeAllObjects()
        currentPhoto = nil
    }

    package func image(for look: Cube?, generation: Int, photo: Photo? = nil) -> CGImage? {
        guard !Task.isCancelled, generation >= cacheGeneration else { return nil }
        reset(to: generation)
        let sourceKey: String = if let photo {
            "\(photo.revision)|\(photo.input.rawValue)|\(photo.rendering.rawValue)|\(photo.technicalLook?.id.uuidString ?? "none")"
        } else {
            "sample"
        }
        let key = "\(sourceKey)/\(look?.id.uuidString ?? "original")" as NSString
        if let cached = images.object(forKey: key) { return cached }
        let profile = LuttyProfiler.active
        let started = profile.map { _ in DispatchTime.now().uptimeNanoseconds }
        defer { profile?.record("styles.thumbnail", since: started, page: "looks") }
        guard let source = photo.flatMap({ photoReference($0) }) ?? reference.map({ (image: $0, scale: CGFloat(1)) })
        else { return nil }
        var grade = Grade()
        grade.autoMode = .off
        grade.look = look
        grade.strength = 1
        if let photo {
            grade.input = photo.input
            grade.rendering = photo.rendering
            grade.technicalLook = photo.technicalLook
        }
        // The card is graded at its own small size, so lens corrections judge detail in the photo's pixels, as an
        // export of the photo shrunk to the card would.
        let graded = engine.render(source.image, with: grade, sourceScale: source.scale)
        guard let image = engine.context.createCGImage(graded, from: graded.extent,
                                                       format: .RGBA8, colorSpace: GradeEngine.sRGB) else { return nil }
        images.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    /// Returns a cached sample-scene render immediately when available, for use as a loading fallback
    /// while a current-picture thumbnail is still rendering (`UX-051`, `O-13`).
    package func cachedSampleImage(for look: Cube?) -> CGImage? {
        let key = "sample/\(look?.id.uuidString ?? "original")" as NSString
        return images.object(forKey: key)
    }

    private func photoReference(_ photo: Photo) -> (image: CIImage, scale: CGFloat)? {
        if let currentPhoto, currentPhoto.revision == photo.revision, currentPhoto.input == photo.input {
            return (currentPhoto.image, currentPhotoScale)
        }
        let size = photo.image.extent.size
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else { return nil }
        let resized = PreviewMedia.scaled(photo.image, longEdge: 260)
        guard let bitmap = engine.context.createCGImage(resized, from: resized.extent,
                                                        format: .RGBA8, colorSpace: GradeEngine.sRGB) else { return nil }
        let image = CIImage(cgImage: bitmap)
        currentPhoto = Photo(revision: photo.revision, image: image, input: photo.input)
        currentPhotoScale = min(1, max(image.extent.width / size.width, image.extent.height / size.height))
        return (image, currentPhotoScale)
    }

    /// An original canyon scene with warm peach tones, cool shadows, saturated
    /// accents and neutral highlights. Every style receives the same tagged sRGB pixels.
    private static func makeReference() -> CIImage? {
        let size = CGSize(width: 232, height: 116)
        let space = GradeEngine.sRGB
        guard let canvas = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }

        func color(_ hex: UInt32) -> CGColor {
            CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                    green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }

        func wash(from low: UInt32, to high: UInt32, bottom: CGFloat, top: CGFloat) {
            guard let gradient = CGGradient(colorsSpace: space, colors: [color(low), color(high)] as CFArray,
                                            locations: nil) else { return }
            canvas.drawLinearGradient(gradient, start: CGPoint(x: 0, y: bottom), end: CGPoint(x: 0, y: top),
                                      options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }

        func land(_ hex: UInt32, _ points: [(CGFloat, CGFloat)], highlight: UInt32? = nil) {
            guard let first = points.first else { return }
            let path = CGMutablePath()
            path.move(to: CGPoint(x: first.0, y: first.1))
            for (x, y) in points.dropFirst() { path.addLine(to: CGPoint(x: x, y: y)) }
            path.closeSubpath()
            canvas.addPath(path)
            if let highlight {
                canvas.saveGState()
                canvas.clip()
                wash(from: hex, to: highlight, bottom: path.boundingBox.minY, top: path.boundingBox.maxY)
                canvas.restoreGState()
            } else {
                canvas.setFillColor(color(hex))
                canvas.fillPath()
            }
        }

        wash(from: 0xF3D6B0, to: 0x619CC1, bottom: 58, top: 116)
        canvas.setFillColor(color(0xFFF6DD))
        canvas.fillEllipse(in: CGRect(x: 160, y: 75, width: 25, height: 25))

        land(0x626989, [(0, 26), (0, 72), (29, 79), (52, 69), (72, 72), (89, 61),
                        (113, 68), (138, 49), (179, 58), (196, 51), (232, 59), (232, 26)], highlight: 0xA495A6)
        land(0x633A56, [(0, 28), (0, 80), (18, 82), (29, 84), (41, 79), (47, 64), (64, 61),
                        (72, 48), (112, 40), (141, 42), (159, 53), (187, 63), (204, 78), (232, 82), (232, 24)],
             highlight: 0xDE8467)
        land(0x382F50, [(0, 24), (0, 80), (19, 79), (28, 70), (34, 56), (56, 50), (63, 40), (122, 24)],
             highlight: 0x88566B)
        land(0xA65049, [(232, 82), (203, 75), (190, 61), (161, 51), (142, 40), (113, 27), (232, 36)],
             highlight: 0xF3B68C)

        land(0x246973, [(0, 0), (0, 22), (45, 30), (106, 43), (143, 45), (162, 40),
                        (139, 32), (108, 26), (103, 19), (131, 8), (155, 0)], highlight: 0xA8CDBB)
        land(0xEBDFC8, [(20, 17), (64, 28), (104, 33), (143, 43), (150, 42), (102, 31), (62, 26)])
        land(0x292947, [(0, 0), (0, 32), (19, 35), (46, 29), (58, 22), (41, 10), (42, 0)], highlight: 0x63526F)
        land(0x73534C, [(135, 0), (125, 10), (142, 21), (177, 29), (202, 40), (232, 42), (232, 0)],
             highlight: 0xCB9C70)
        land(0x41313F, [(166, 0), (184, 10), (207, 16), (219, 25), (232, 28), (232, 0)], highlight: 0x86525A)

        return canvas.makeImage().map { CIImage(cgImage: $0) }
    }
}

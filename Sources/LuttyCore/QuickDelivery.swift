import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Turns one photo into a finished, private file for a chat, a post or the photo library.
public enum QuickDelivery {
    public enum Target: String, CaseIterable, Codable, Sendable {
        /// 1600 px, the size WhatsApp would reduce it to anyway.
        case whatsApp = "whatsapp"
        case whatsAppHD = "whatsapp-hd"
        case instagramFeed = "instagram-feed"
        case instagramStory = "instagram-story"
        case fullSize = "full-size"

        /// The frame a post must fill, in pixels.
        var frame: CGSize? {
            switch self {
            case .instagramFeed: CGSize(width: 1080, height: 1350)
            case .instagramStory: CGSize(width: 1080, height: 1920)
            default: nil
            }
        }

        var longEdge: CGFloat? {
            switch self {
            case .whatsApp: 1600
            case .whatsAppHD: 4096
            default: nil
            }
        }

        var quality: Double {
            switch self {
            case .whatsApp: 0.82
            case .fullSize: 0.92
            default: 0.86
            }
        }
    }

    /// Renders `source` with `grade` and writes a new sRGB JPEG into `folder`. The file keeps the capture time
    /// and holds no location, serial number, owner name or maker note. A crop in `grade` wins over the target's.
    ///
    /// The file is named after the photo and the target. An existing file is never replaced. A photo that is
    /// smaller than the target is not enlarged.
    public static func write(_ source: URL, grade: Grade, target: Target, into folder: URL,
                             engine: GradeEngine) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let photo = try await open(source, grade: grade, engine: engine)
        let picture = try autoreleasepool { try render(photo, target: target, engine: engine) }
        try Task.checkCancellation()

        let stem = "\(source.deletingPathExtension().lastPathComponent)-\(target.rawValue)"
        let staging = try ExportStaging(beside: folder.appending(path: "\(stem).jpg"))
        defer { staging.finish() }
        let staged = staging.url.appending(path: "picture.jpg")
        try staging.requireUnused(staged)
        try encode(picture, tags: tags(of: source), quality: target.quality, to: staged)
        try staging.recordWritten(staged)
        for number in 1...9_999 {
            let file = folder.appending(path: number == 1 ? "\(stem).jpg" : "\(stem) (\(number)).jpg")
            if case .present = UnifyPathState.at(file) { continue }
            do {
                try staging.publish(staged, to: file)
                return file
            } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
                continue // Another program took the name in this moment.
            }
        }
        throw LuttyError.message("\(folder.lastPathComponent) already holds too many copies of \(stem).")
    }

    /// The part of the picture `target` will show, from 0 to 1 with the origin at the lower left of the straightened
    /// picture. Put it into `grade.cropRectangle`, changed or not, and `write` uses exactly that.
    public static func crop(for source: URL, grade: Grade, target: Target, engine: GradeEngine) async throws -> CGRect {
        let photo = try await open(source, grade: grade, engine: engine)
        return autoreleasepool { crop(photo, target: target, engine: engine) }
    }

    // MARK: Picture

    struct Photo {
        var image: CIImage
        var grade: Grade
        /// The picture after straightening. A crop is a part of this.
        var canvas: CGRect { grade.geometry.isIdentity ? image.extent : grade.framing(in: image.extent).canvas }
    }

    static func open(_ source: URL, grade: Grade, engine: GradeEngine) async throws -> Photo {
        guard GradeEngine.isStill(source) || source.pathExtension.lowercased() == "hif" else {
            throw LuttyError.message("\(source.lastPathComponent) is not a photo.")
        }
        let grade = try await engine.preparedGrade(for: source, with: grade)
        try Task.checkCancellation()
        return Photo(image: try engine.openStill(source, lensCorrection: grade.geometry.rawLensCorrection, input: grade.input),
                     grade: grade)
    }

    /// The same renderer and the same kind of plan as an ordinary export, so the pixels are the same.
    static func render(_ photo: Photo, target: Target, engine: GradeEngine) throws -> CGImage {
        let canvas = photo.canvas, part = crop(photo, target: target, engine: engine)
        let crop = CropGeometry.pixels(part, in: canvas)
        let size = size(of: crop.size, target: target)
        let fillsFrame = size == target.frame
        let plan = ProductionExport.Plan(
            width: Int(size.width), height: Int(size.height), crop: crop,
            normalizedCrop: CarouselSplitPlan.clampedUnitRect(x: (crop.minX - canvas.minX) / canvas.width,
                                                              y: (crop.minY - canvas.minY) / canvas.height,
                                                              width: crop.width / canvas.width, height: crop.height / canvas.height),
            // Any other name than `imageio` lets a crop that is a pixel off cover its frame instead of leaving a line.
            codec: "jpeg", container: "jpeg", backend: fillsFrame ? "quick-delivery" : "imageio", preservesAlpha: false,
            jpegBackground: nil, framesPerSecond: nil, frameRate: nil, regridsFrameRate: false, duration: nil, videoBitrate: nil,
            audioBitrate: nil, audioMode: .none, jpegQuality: target.quality, estimatedBytes: nil, targetBytes: nil,
            compressionRatio: nil, qualityLoss: nil, warnings: [], stillBitDepth: 8)
        return try ProductionExport.renderQuantizedStill(photo.image, plan: plan, grade: photo.grade, engine: engine)
    }

    static func size(of crop: CGSize, target: Target) -> CGSize {
        var scale = 1.0
        if let frame = target.frame {
            scale = min(1, frame.width / crop.width, frame.height / crop.height)
            // Crops land on whole pixels, so a crop made for this frame can miss its shape by a pixel.
            let error = abs(crop.width / crop.height / (frame.width / frame.height) - 1)
            if scale < 1 || crop == frame, error < 0.01 { return frame }
        } else if let longEdge = target.longEdge {
            scale = min(1, longEdge / max(crop.width, crop.height))
        }
        return CGSize(width: max(1, (crop.width * scale).rounded()), height: max(1, (crop.height * scale).rounded()))
    }

    // MARK: Crop

    static func crop(_ photo: Photo, target: Target, engine: GradeEngine) -> CGRect {
        let grade = photo.grade, size = photo.image.extent.size
        let current = grade.normalizedCrop(for: size)
        let isCropped = grade.crop != .original || grade.cropRectangle.map { CropGeometry.isValid($0) && $0 != CropGeometry.full } == true
        guard !isCropped, let frame = target.frame else { return current }
        let aspect = frame.width / frame.height
        if let saved = grade.cropVariant(matchingAspect: aspect) {
            return grade.geometry.isIdentity ? saved : grade.framing(in: photo.image.extent).fit(saved)
        }
        // Detection needs only the shapes, so it sees a small copy without the look.
        var plain = Grade()
        plain.input = grade.input
        plain.autoMode = .off
        plain.geometry = grade.geometry
        let shown = engine.render(photo.image, with: plain, includeText: false)
        let scale = min(1, 1024 / max(shown.extent.width, shown.extent.height))
        let small = shown.transformed(by: CGAffineTransform(translationX: -shown.extent.minX, y: -shown.extent.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale)))
        let cues = FrameCues.detect(in: small, mode: .compose, context: engine.context)
        return crop(aspect: aspect, in: current, canvas: photo.canvas.size, around: subject(cues))
    }

    /// The largest part of `area` with this shape, as near to `point` as the edges allow. `point` counts within `area`.
    static func crop(aspect: Double, in area: CGRect, canvas: CGSize, around point: CGPoint) -> CGRect {
        let whole = CGSize(width: area.width * canvas.width, height: area.height * canvas.height)
        guard whole.width > 0, whole.height > 0 else { return area }
        let width = min(whole.width, whole.height * aspect) / whole.width
        let height = min(whole.height, whole.width / aspect) / whole.height
        let x = min(max(0, point.x - width / 2), 1 - width), y = min(max(0, point.y - height / 2), 1 - height)
        return CarouselSplitPlan.clampedUnitRect(x: area.minX + x * area.width, y: area.minY + y * area.height,
                                                 width: width * area.width, height: height * area.height)
    }

    /// Where the picture's subject is: faces, else people, else what draws the eye, else the middle.
    static func subject(_ cues: FrameCues) -> CGPoint {
        for found in [cues.faces, cues.people] {
            // Small faces in the background do not pull the crop away from the main ones.
            guard let largest = found.map(\.height).max(), largest > 0 else { continue }
            let main = found.filter { $0.height >= largest / 2 }
            let all = main.dropFirst().reduce(main[0]) { $0.union($1) }
            return CGPoint(x: all.midX, y: all.midY)
        }
        guard cues.saliencyWidth > 0, cues.saliency.count == cues.saliencyWidth * cues.saliencyHeight,
              let peak = cues.saliency.max(), peak > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        var sum = 0.0, x = 0.0, y = 0.0
        for (index, value) in cues.saliency.enumerated() where value >= peak / 2 {
            sum += Double(value)
            x += Double(value) * (Double(index % cues.saliencyWidth) + 0.5)
            y += Double(value) * (Double(index / cues.saliencyWidth) + 0.5)
        }
        return CGPoint(x: x / sum / Double(cues.saliencyWidth), y: y / sum / Double(cues.saliencyHeight))
    }

    // MARK: File

    /// Only the tags named here reach the file. A new kind of private tag therefore stays out by itself.
    private static func tags(of source: URL) -> [CFString: Any] {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let input = CGImageSourceCreateWithURL(source as CFURL, options),
              let all = CGImageSourceCopyPropertiesAtIndex(input, CGImageSourceGetPrimaryImageIndex(input), options) as? [CFString: Any]
        else { return [:] }
        func keep(_ dictionary: CFString, _ keys: [CFString]) -> [CFString: Any] {
            (all[dictionary] as? [CFString: Any] ?? [:]).filter { keys.contains($0.key) }
        }
        return [
            kCGImagePropertyExifDictionary: keep(kCGImagePropertyExifDictionary, [
                kCGImagePropertyExifDateTimeOriginal, kCGImagePropertyExifDateTimeDigitized,
                kCGImagePropertyExifSubsecTimeOriginal, kCGImagePropertyExifSubsecTimeDigitized,
                kCGImagePropertyExifOffsetTimeOriginal, kCGImagePropertyExifOffsetTimeDigitized,
                kCGImagePropertyExifExposureTime, kCGImagePropertyExifFNumber, kCGImagePropertyExifISOSpeedRatings,
                kCGImagePropertyExifExposureBiasValue, kCGImagePropertyExifFocalLength,
                kCGImagePropertyExifFocalLenIn35mmFilm, kCGImagePropertyExifLensModel,
            ]),
            kCGImagePropertyTIFFDictionary: keep(kCGImagePropertyTIFFDictionary, [
                kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime,
            ]),
        ]
    }

    private static func encode(_ picture: CGImage, tags: [CFString: Any], quality: Double, to file: URL) throws {
        var properties = tags
        var exif = tags[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        exif[kCGImagePropertyExifColorSpace] = 1
        properties[kCGImagePropertyExifDictionary] = exif
        // The rendered picture is upright.
        properties[kCGImagePropertyOrientation] = 1
        properties[kCGImageDestinationLossyCompressionQuality] = quality
        guard let writer = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Could not create the picture.")
        }
        CGImageDestinationAddImage(writer, picture, properties as CFDictionary)
        guard CGImageDestinationFinalize(writer) else {
            throw LuttyError.message("Could not write the picture. Check the free space in \(file.deletingLastPathComponent().lastPathComponent).")
        }
    }
}

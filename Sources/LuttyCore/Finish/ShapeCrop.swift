import CoreImage
import Foundation
import LuttyFoundation
import ImageIO

/// What a crop must keep in one picture. It is found once, and then the crop of any shape costs nothing.
///
/// Auto Frame's other modes recompose, level or trim. This one only takes the largest part of the asked shape, placed so
/// that faces and people stay whole.
public struct CropSubjects: Equatable, Sendable {
    /// How the picture was turned and straightened when it was looked at.
    public let geometry: PictureGeometry
    /// The picture before it is turned. Only its proportions matter.
    let size: CGSize
    /// Whole heads, and the faces in them, from 0 to 1 with the origin at the lower left of the turned picture.
    let heads: [CGRect]
    let faces: [CGRect]
    /// Where the eye goes: faces, else people, else what draws attention, else the middle.
    let focus: CGPoint

    init(_ cues: FrameCues, geometry: PictureGeometry, size: CGSize) {
        self.geometry = geometry
        self.size = size
        heads = Self.main(cues.heads)
        faces = Self.main(cues.faces)
        focus = QuickDelivery.subject(cues)
    }

    /// Small faces in the background decide nothing.
    private static func main(_ found: [CGRect]) -> [CGRect] {
        let largest = found.map(\.height).max() ?? 0
        return found.filter { $0.height >= largest / 2 && !$0.isEmpty }
    }

    /// The largest crop with this shape. It keeps every main head it can. When they do not all fit it keeps the most of
    /// them whole, rather than cut one in half.
    public func crop(aspect: Double) -> CGRect {
        let framing = PictureFraming(source: CGRect(origin: .zero, size: size), geometry: geometry)
        let largest = framing.largest(aspect: aspect)
        guard largest.width > 0, largest.height > 0 else { return CropGeometry.full }
        // Eyes sit best a little above the middle.
        let height = faces.isEmpty ? 0.5 : 0.58
        let xs = starts(largest.width, around: focus.x - largest.width / 2, sides: heads.map { ($0.minX, $0.maxX) })
        let ys = starts(largest.height, around: focus.y - largest.height * height, sides: heads.map { ($0.minY, $0.maxY) })
        var best = largest, bestScore = framing.contains(largest, tolerance: -1) ? score(largest, height: height) : -.infinity
        for x in xs {
            for y in ys {
                let rect = CGRect(x: x, y: y, width: largest.width, height: largest.height)
                guard framing.isRectilinear || framing.contains(rect, tolerance: -1) else { continue }
                let value = score(rect, height: height)
                if value > bestScore { (best, bestScore) = (rect, value) }
            }
        }
        return best.intersection(CropGeometry.full)
    }

    /// Whether `crop` cuts through or leaves out one of the main faces.
    public func cutsFace(in crop: CGRect) -> Bool {
        // Vision's box is a little wider than the face.
        !faces.allSatisfy { crop.insetBy(dx: -1e-6, dy: -1e-6).contains($0.insetBy(dx: $0.width * 0.08, dy: $0.height * 0.08)) }
    }

    /// Where the crop may begin along one side: beside each head, around the focus, and a row of places between.
    private func starts(_ length: Double, around ideal: Double, sides: [(Double, Double)]) -> [Double] {
        let room = 1 - length
        guard room > 1e-6 else { return [0] }
        let places = [ideal] + sides.flatMap { [$0.0, $0.1 - length] } + (0...24).map { room * Double($0) / 24 }
        return places.map { min(room, max(0, $0)) }
    }

    private func score(_ rect: CGRect, height: Double) -> Double {
        let room = rect.insetBy(dx: -1e-6, dy: -1e-6)
        var kept = 0.0, all = 0.0
        for head in heads {
            let area = head.width * head.height
            all += area
            // Half a head is worse than none.
            if room.contains(head) { kept += area } else if rect.intersects(head) { kept -= area / 2 }
        }
        let distance = abs(rect.midX - focus.x) + abs(rect.minY + rect.height * height - focus.y)
        return (all > 0 ? 100 * kept / all : 0) - distance
    }
}

public extension GradeEngine {
    /// Looks for faces, people and what draws the eye in `image`, turned as `geometry` turns it.
    func cropSubjects(in image: CIImage, geometry: PictureGeometry) -> CropSubjects {
        cropSubjects(in: image, geometry: geometry, cues: nil)
    }

    internal func cropSubjects(in image: CIImage, geometry: PictureGeometry, cues supplied: FrameCues?,
                               onCues: (FrameCues) -> Void = { _ in }) -> CropSubjects {
        let source = PreviewMedia.scaled(image, longEdge: Self.subjectLongEdge)
        let geometry = geometry.normalized
        let framing = PictureFraming(source: source.extent, geometry: geometry)
        let canvas = geometry.isSpatialIdentity ? source
            : framing.apply(to: source).cropped(to: framing.canvas).composited(over: CIImage(color: .clear).cropped(to: framing.canvas))
        let cues = supplied ?? FrameCues.detect(in: canvas, mode: .shape, context: context)
        onCues(cues)
        return CropSubjects(cues, geometry: geometry, size: source.extent.size)
    }

    /// The same for a photo's file. It is read from the camera's own small picture, which is as good for finding people
    /// and much faster than developing a RAW.
    func cropSubjects(for photo: URL, geometry: PictureGeometry) throws -> CropSubjects {
        cropSubjects(in: try smallPicture(of: photo, longEdge: Self.subjectLongEdge), geometry: geometry)
    }

    /// The largest crop with the shape `grade` asks for, around the people in the picture. Unchanged without a shape.
    internal func shapeAdvice(for image: CIImage, grade: Grade, cues: FrameCues?, onCues: (FrameCues) -> Void) -> FrameAdvice {
        var advice = FrameAdvice(suggestion: nil, summary: "Choose a shape first, such as 4:5.", sourceSize: image.extent.size)
        guard let aspect = grade.effectiveCropRatio else { return advice }
        let subjects = cropSubjects(in: image, geometry: grade.geometry, cues: cues, onCues: onCues)
        guard !Task.isCancelled else { return advice }
        let crop = subjects.crop(aspect: aspect)
        let isCut = subjects.cutsFace(in: crop)
        let reason = isCut ? "Cropped to \(grade.cropVariantKey), which is too narrow for every face"
            : subjects.heads.isEmpty ? "Cropped to \(grade.cropVariantKey)" : "Cropped to \(grade.cropVariantKey) around the people"
        advice.suggestion = FrameSuggestion(geometry: grade.geometry, rectangle: crop, reason: reason, steps: [.compose])
        advice.summary = reason + "."
        return advice
    }

    /// How large a picture is when people are looked for in it. Faces in a group stay large enough to find.
    internal static var subjectLongEdge: Int { 1024 }

    /// A small upright picture of a photo as fast as it can be had: the one the camera put in a RAW, or a reduced
    /// decode. It has no edits, and a RAW's has the camera's colours, so it is for looking and never for measuring.
    func smallPicture(of photo: URL, longEdge: Int) throws -> CIImage {
        try decodedSmallPicture(of: photo, longEdge: longEdge)?.image
            ?? PreviewMedia.scaled(try openStill(photo, preview: true), longEdge: longEdge)
    }

    /// `smallPicture` without developing, and the upright size of the whole photo. Nil for a RAW whose built-in picture is
    /// too small or shows only a part.
    func decodedSmallPicture(of photo: URL, longEdge: Int) -> (image: CIImage, fullSize: CGSize)? {
        let isRaw = photo.pathExtension.lowercased() == "arw"
        if let source = CGImageSourceCreateWithURL(photo.mediaFile as CFURL, nil) {
            let index = CGImageSourceGetPrimaryImageIndex(source)
            // Only a RAW's built-in picture is large enough. Others may hold a 160 pixel one with black bars.
            let picture = CGImageSourceCreateThumbnailAtIndex(source, index, [
                isRaw ? kCGImageSourceCreateThumbnailFromImageIfAbsent : kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: longEdge,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
            if let picture, max(picture.width, picture.height) >= min(longEdge, 480) || !isRaw,
               let full = Self.uprightSize(of: source, index), !isRaw || Self.hasShape(picture, of: full) {
                return (CIImage(cgImage: picture), full)
            }
        }
        return nil
    }

    private static func uprightSize(of source: CGImageSource, _ index: Int) -> CGSize? {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        func number(_ key: CFString) -> Double { (properties?[key] as? NSNumber)?.doubleValue ?? 0 }
        let size = CGSize(width: number(kCGImagePropertyPixelWidth), height: number(kCGImagePropertyPixelHeight))
        guard size.width > 0, size.height > 0 else { return nil }
        return number(kCGImagePropertyOrientation) > 4 ? CGSize(width: size.height, height: size.width) : size
    }

    /// A camera set to 16:9 shows its picture with bars or cut, while the RAW holds all of it.
    private static func hasShape(_ picture: CGImage, of full: CGSize) -> Bool {
        let shape = max(full.width, full.height) / min(full.width, full.height)
        return abs(CGFloat(max(picture.width, picture.height)) / CGFloat(min(picture.width, picture.height)) / shape - 1) < 0.015
    }
}

/// Caches detected `CropSubjects` per photo file and normalized `PictureGeometry` off the main actor, so export
/// preview redraws, preset switches, and the export itself detect people once per photo and geometry.
internal actor ExportSubjectsCache {
    static let shared = ExportSubjectsCache()

    private struct Key: Hashable, Sendable {
        let path: String
        let fileSize: Int64?
        let modified: TimeInterval?
        let geometry: PictureGeometry
    }

    private var entries: [Key: CropSubjects] = [:]
    private var order: [Key] = []
    private var inFlight: [Key: Task<CropSubjects?, Never>] = [:]
    private static let limit = 64

    func subjects(for source: URL, geometry: PictureGeometry) async -> CropSubjects? {
        let normalized = geometry.normalized
        let key = Self.key(for: source, geometry: normalized)
        if let cached = entries[key] { return cached }
        if let existing = inFlight[key] { return await existing.value }
        let task = Task.detached(priority: .userInitiated) { () -> CropSubjects? in
            let engine = GradeEngine(context: SharedCIContexts.working)
            return try? engine.cropSubjects(for: source, geometry: normalized)
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        if let result {
            entries[key] = result
            order.removeAll { $0 == key }
            order.append(key)
            while order.count > Self.limit, let oldest = order.first {
                order.removeFirst()
                entries.removeValue(forKey: oldest)
            }
        }
        return result
    }

    private static func key(for source: URL, geometry: PictureGeometry) -> Key {
        let resolved = source.resolvingSymlinksInPath().standardizedFileURL
        let values = try? resolved.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return Key(
            path: resolved.path,
            fileSize: values?.fileSize.map(Int64.init),
            modified: values?.contentModificationDate?.timeIntervalSinceReferenceDate,
            geometry: geometry
        )
    }
}

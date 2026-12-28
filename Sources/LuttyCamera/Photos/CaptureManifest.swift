import Foundation
import ImageIO

/// Local import hand-off. Original files retain their own calibration and timed tracks.
/// Do not copy this manifest or private sensor data to rendered deliveries.
public struct CaptureManifest: Codable, Sendable {
    public struct Viewpoint: Codable, Sendable {
        public let id: String
        public let model: String?
        public let lens: String?
        public let sequence: SonySequence?
        public let frames: [Frame]
        public let missing: [String]
    }

    public struct Frame: Codable, Sendable {
        public let id: String
        public let utcMilliseconds: Int64?
        public let files: [String]
        public let stops: Double?
        public let motion: Motion?
    }

    public struct Motion: Codable, Sendable {
        public let file: String
        public let start: Int64
        public let startScale: Int32
        public let duration: Int64
        public let durationScale: Int32
        public let audio: Bool
    }

    public let id: UUID
    public let viewpoints: [Viewpoint]

    public init(id: UUID = UUID(), viewpoints: [Viewpoint]) {
        self.id = id
        self.viewpoints = viewpoints
    }

    public func save(in folder: URL) throws -> URL {
        let url = folder.appending(path: "\(id).capture.json")
        try JSONEncoder().encode(self).write(to: url, options: .withoutOverwriting)
        return url
    }

    /// Only read the two descriptive fields. Never serialize the EXIF dictionary, GPS or device identifiers.
    public static func imported(_ item: RollItem, files: [URL]) async throws -> Viewpoint {
        guard let first = files.first else { throw PhotosError.missing(item.name) }
        var model: String?, lens: String?
        if item.kind == .photo, let image = CGImageSourceCreateWithURL(first as CFURL, nil),
           let info = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any] {
            model = (info[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] as? String
            lens = (info[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifLensModel] as? String
        }
        var missing = ["tracking", "calibration"]
        if model == nil { missing.append("model") }
        if lens == nil { missing.append("lens") }
        var motion: Motion?
        if let url = files.first(where: { CardFile.Kind(fileExtension: $0.pathExtension) == .movie }),
           let clip = try? await MovingPhoto(movie: url) {
            motion = Motion(file: url.lastPathComponent, start: clip.start.value, startScale: clip.start.timescale,
                            duration: clip.duration.value, durationScale: clip.duration.timescale, audio: clip.hasAudio)
        } else { missing.append("motion") }
        try Task.checkCancellation()
        let time = item.createdAt.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
        if time == nil { missing.append("utcMilliseconds") }
        let frame = Frame(id: item.id, utcMilliseconds: time, files: files.map(\.lastPathComponent), stops: nil, motion: motion)
        return Viewpoint(id: item.id, model: model, lens: lens, sequence: nil, frames: [frame], missing: missing)
    }
}

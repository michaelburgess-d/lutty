import Foundation

/// How light it was where a file was taken, as far as its camera says.
///
/// Matching a room to a sunset ruins it, so only files in the same light are matched, unless the person selects them.
public struct FinishScene: Equatable, Sendable {
    public var date: Date?
    /// The scene's brightness in stops, from the aperture, the shutter and the ISO.
    public var brightness: Double?
    public var camera: String?

    public init(date: Date? = nil, brightness: Double? = nil, camera: String? = nil) {
        self.date = date
        self.brightness = brightness
        self.camera = camera
    }

    public init(_ metadata: MediaMetadata, cameraClocks: CameraClocks = CameraClocks()) {
        self.init(date: cameraClocks.correctedCaptureDate(for: metadata), camera: metadata.model)
        if let aperture = metadata.aperture, let shutter = metadata.shutterSeconds, let iso = metadata.iso,
           aperture > 0, shutter > 0, iso > 0 {
            let stops = log2(aperture * aperture / shutter) - log2(iso / 100)
            if stops.isFinite { brightness = stops }
        }
    }

    /// What the cameras wrote in `files`. One that can't be read is left out, and doesn't hold up the others.
    public static func read(_ files: [URL], cameraClocks: CameraClocks = CameraClocks()) async -> [URL: FinishScene] {
        var scenes: [URL: FinishScene] = [:]
        for start in stride(from: 0, to: files.count, by: 50) {
            guard !Task.isCancelled else { break }
            let read = try? await MediaMetadataReader.readCatalog(Array(files[start..<min(files.count, start + 50)])) {
                (try? await MediaMetadataReader.read($0)) ?? MediaMetadata()
            }
            scenes.merge((read ?? [:]).mapValues { FinishScene($0, cameraClocks: cameraClocks) }) { $1 }
        }
        return scenes
    }

    /// Two stops is a cloud over the sun. From a room to the street is five or more.
    static let stops = 2.0
    /// Light changes in the course of an afternoon.
    static let time: TimeInterval = 90 * 60
    /// The clocks of two cameras are often hours apart, so for those only the day counts.
    static let otherCameraTime: TimeInterval = 12 * 3600

    /// False when too little is known, so that nothing is matched on a guess.
    public func isSameLight(as other: FinishScene) -> Bool {
        guard let brightness, let theirs = other.brightness else { return isSameTime(as: other) == true && isSameCamera(as: other) }
        return abs(brightness - theirs) <= Self.stops && isSameTime(as: other) != false
    }

    private func isSameCamera(as other: FinishScene) -> Bool { camera != nil && camera == other.camera }

    private func isSameTime(as other: FinishScene) -> Bool? {
        guard let date, let theirs = other.date else { return nil }
        return abs(date.timeIntervalSince(theirs)) <= (isSameCamera(as: other) ? Self.time : Self.otherCameraTime)
    }
}

public extension Grade {
    /// The picture before its looks, with its own light and colour. Two photos with one look are compared like this, or the
    /// look would be matched too and then put on twice.
    var withoutLook: Grade {
        var grade = self
        grade.look = nil
        grade.unresolvedCreativeStyle = nil
        grade.strength = 1
        grade.styleLayers = []
        return grade
    }
}

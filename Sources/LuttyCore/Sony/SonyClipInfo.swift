import CoreMedia
import Foundation
import LuttyFoundation

/// A mark made with the camera's Shot Mark button while recording.
public struct SonyShotMark: Codable, Equatable, Sendable {
    /// 1 or 2, for the two marks the camera offers.
    public let number: Int
    /// Position in the clip, in recorded frames.
    public let frame: Int
    /// Position in source time, in seconds.
    public let time: Double
}

/// What a Sony clip says about itself: the XML embedded in the file, the first frame of its `rtmd` track, and the
/// sidecar XML when the clip has lost its own. AVFoundation shows none of this. Holds no serial number or UMID.
public struct SonyClipInfo: Codable, Equatable, Sendable {
    /// Raise this when detection changes, so results saved by an older version are read again.
    public static let currentDetectorVersion = 1

    /// Where the capture curve and primaries were found, in the order they are looked for.
    public enum ColourSource: String, Codable, Sendable {
        case embeddedXML, firstFrame, sidecar
    }

    public private(set) var detectorVersion = currentDetectorVersion
    /// Sony's names, such as `s-log3-cine` and `s-gamut3-cine`, or the raw label when it is not a known one.
    public private(set) var gamma: String?
    public private(set) var gamut: String?
    public private(set) var colourSource: ColourSource?
    /// The input profile for this curve and gamut. Nil for Rec.709 and for any pair Lutty has no exact profile for.
    public private(set) var logProfile: InputProfile?
    /// The first frame names a different curve or gamut from the XML.
    public private(set) var hasConflictingColour = false
    /// The curve and gamut for display, such as `S-Log3 / S-Gamut3.Cine` or `Rec.709`.
    public private(set) var pictureProfile: String?

    public private(set) var manufacturer: String?
    public private(set) var model: String?
    public private(set) var lens: String?
    public private(set) var iso: Int?
    public private(set) var shutterSeconds: Double?
    public private(set) var aperture: Double?
    public private(set) var focalLengthMillimetres: Double?
    /// 35 mm-equivalent focal length for the recorded crop.
    public private(set) var equivalentFocalLengthMillimetres: Double?
    /// Present when the camera recorded it. The A7C II does so for log clips and not for Rec.709 ones.
    public private(set) var whiteBalanceKelvin: Int?

    /// Frames recorded per second of real time, and frames per second of the file. They differ in S&Q clips.
    public private(set) var captureFrameRate: Double?
    public private(set) var formatFrameRate: Double?
    public private(set) var frameCount: Int?
    public private(set) var recordingMode: String?
    public private(set) var shotMarks: [SonyShotMark] = []
    public private(set) var hasGyro = false

    /// The monitoring look's file name, without a path.
    public private(set) var lookFile: String?
    /// The clip holds that look's table (`SonyEmbeddedLook.read`).
    public private(set) var hasEmbeddedLook = false

    /// Playback speed of an S&Q clip relative to real time: 0.25 for 100 frames a second played at 25.
    public var recordedSpeed: Double? {
        guard let captureFrameRate, let formatFrameRate, captureFrameRate > 0 else { return nil }
        return formatFrameRate / captureFrameRate
    }

    /// True for a full-range clip with no colour tags whose curve could not be found, as an S-Log3 clip stripped of its
    /// metadata looks. A hint to show the user. It does not say which gamut, so it must never set the input.
    public func looksLikeUntaggedLog(_ descriptions: [CMFormatDescription]) -> Bool {
        guard gamma == nil, let format = descriptions.first else { return false }
        func value(_ key: CFString) -> CFPropertyList? { CMFormatDescriptionGetExtension(format, extensionKey: key) }
        return (value(kCMFormatDescriptionExtension_FullRangeVideo) as? NSNumber)?.boolValue == true
            && value(kCMFormatDescriptionExtension_TransferFunction) == nil
            && value(kCMFormatDescriptionExtension_ColorPrimaries) == nil
    }

    /// Reads the clip at `url`, or returns nil when it is not from a Sony camera or is damaged. Takes a few kilobytes
    /// from the file whatever its length, on a reader queue rather than the caller's actor.
    public static func read(_ url: URL) async throws -> SonyClipInfo? {
        try await read(url, on: MediaReaderQueue("sony.clip"))?.info
    }

    /// `read`, and how much of the file it took.
    package static func readMeasured(_ url: URL) async throws -> (info: SonyClipInfo, bytes: Int, reads: Int)? {
        try await read(url, on: MediaReaderQueue("sony.clip"))
    }

    /// Sample tables grow with the clip: about 1 MB for two hours at 50 frames a second.
    static let readLimit = 24 << 20

    private static func read(_ url: URL, on queue: isolated MediaReaderQueue) throws
        -> (info: SonyClipInfo, bytes: Int, reads: Int)? {
        guard let source = try SonyByteSource.open(url, limit: readLimit), let movie = try SonyMP4(source) else { return nil }
        let embedded = try movie.xml().flatMap(SonyClipXML.init)
        let frame = try movie.firstFrame()
        let sidecar = embedded == nil ? try SonySidecar.find(for: url)?.read(matching: movie) : nil
        guard embedded != nil || frame != nil || sidecar != nil || movie.isXAVC else { return nil }
        var info = SonyClipInfo(xml: embedded ?? sidecar, frame: frame, xmlSource: embedded != nil ? .embeddedXML : .sidecar)
        info.hasEmbeddedLook = try movie.hasItem(named: SonyEmbeddedLook.itemName)
        return (info, source.bytesRead, source.readCount)
    }

    init(xml: SonyClipXML?, frame: SonyFrameMetadata?, xmlSource: ColourSource) {
        // The clip's own XML, then its first frame, then the sidecar.
        let fromXML = xml?.colour.map { ($0, xmlSource) }
        let fromFrame = frame?.colour.map { ($0, ColourSource.firstFrame) }
        let found = xmlSource == .embeddedXML ? fromXML ?? fromFrame : fromFrame ?? fromXML
        gamma = found?.0.gamma
        gamut = found?.0.gamut
        colourSource = found?.1
        logProfile = found?.0.logProfile
        pictureProfile = found?.0.title
        if let left = fromXML?.0, let right = fromFrame?.0 { hasConflictingColour = left.logProfile != right.logProfile }

        manufacturer = xml?.manufacturer
        model = xml?.model
        lens = xml?.lens
        iso = frame?.iso
        shutterSeconds = frame?.shutterSeconds
        aperture = frame?.aperture
        focalLengthMillimetres = frame?.focalLengthMillimetres
        equivalentFocalLengthMillimetres = frame?.equivalentFocalLengthMillimetres
        whiteBalanceKelvin = frame?.whiteBalanceKelvin
        captureFrameRate = xml?.captureRate ?? frame?.captureRate
        formatFrameRate = xml?.formatRate
        frameCount = xml?.frames
        recordingMode = xml?.recordingMode
        // Every captured frame becomes one frame of the file, so S&Q marks are placed at the file's rate.
        if let xml, let rate = xml.formatRate {
            shotMarks = xml.marks.compactMap { mark in
                guard mark.text.hasPrefix("_ShotMark"), let number = Int(mark.text.dropFirst("_ShotMark".count)), number > 0,
                      mark.frame < xml.frames ?? .max else { return nil }
                return SonyShotMark(number: number, frame: mark.frame, time: Double(mark.frame) / rate)
            }.sorted { ($0.frame, $0.number) < ($1.frame, $1.number) }
        }
        hasGyro = frame?.hasGyro == true && xml?.recorded["Gyroscope"] != false
        lookFile = (xml?.lookFile ?? frame?.lookFile).flatMap(SonyEmbeddedLook.fileName)
    }
}

/// The log profile of a clip, for `PreviewMedia.CameraLogTags`. Reads less than `SonyClipInfo` does.
struct SonyLogTag: Sendable {
    /// Nil when nothing names a curve and gamut Lutty has a profile for.
    var profile: InputProfile?
    /// The clip names no curve itself, so the answer depends on its sidecar, or on there being none.
    var usesSidecar = false
    var sidecar: UnifyFileFingerprint?

    static func read(_ url: URL) async throws -> SonyLogTag {
        try await read(url, on: MediaReaderQueue("sony.log"))
    }

    private static func read(_ url: URL, on queue: isolated MediaReaderQueue) throws -> SonyLogTag {
        guard let source = try SonyByteSource.open(url, limit: SonyClipInfo.readLimit), let movie = try SonyMP4(source)
        else { return SonyLogTag() }
        // Stop at the first source that names a curve and gamut, even when they are not log.
        if let colour = try movie.xml().flatMap(SonyClipXML.init)?.colour { return SonyLogTag(profile: colour.logProfile) }
        if let colour = try movie.firstFrame(prefix: 1024)?.colour { return SonyLogTag(profile: colour.logProfile) }
        guard let sidecar = SonySidecar.find(for: url) else { return SonyLogTag(usesSidecar: true) }
        return SonyLogTag(profile: try sidecar.read(matching: movie)?.colour?.logProfile, usesSidecar: true,
                          sidecar: sidecar.revision)
    }
}

/// `C0001M01.XML` beside `C0001.MP4`. Names repeat from card to card, so it counts only when its length and frame rate
/// are those of the movie.
struct SonySidecar {
    let url: URL
    let revision: UnifyFileFingerprint

    static func find(for clip: URL) -> SonySidecar? {
        let stem = clip.mediaFile.deletingPathExtension()
        for suffix in ["M01.XML", "M01.xml"] {
            let url = stem.deletingLastPathComponent().appending(path: stem.lastPathComponent + suffix)
            if let revision = UnifyFileFingerprint.resolved(url) { return SonySidecar(url: url, revision: revision) }
        }
        return nil
    }

    func read(matching movie: SonyMP4) throws -> SonyClipXML? {
        guard let source = try SonyByteSource.open(url, limit: SonyClipXML.maximumLength), source.size < SonyClipXML.maximumLength,
              let xml = try source.read(at: 0, count: Int(source.size)).flatMap(SonyClipXML.init),
              let frames = xml.frames, let rate = xml.formatRate, let timing = try movie.videoTiming(),
              abs(frames - timing.frames) <= 1, abs(rate - timing.rate) <= rate * 0.005 else { return nil }
        return xml
    }
}

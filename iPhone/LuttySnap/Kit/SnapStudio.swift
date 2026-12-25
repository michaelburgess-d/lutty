import AVFoundation
import CoreGraphics
import Foundation
import LuttyCore

/// A photo or clip that is ready to be looked at and finished.
struct SnapSource: Sendable {
    let file: URL
    let subjects: CropSubjects
    /// Nil for a photo.
    let duration: CMTime?

    var isVideo: Bool { duration != nil }
}

/// Draws and finishes with Lutty's own renderer, so the phone and the Mac make the same picture.
final class SnapStudio: Sendable {
    enum Use: Sendable {
        /// Small enough to send.
        case share
        /// Every pixel the crop leaves.
        case save
    }

    private let engine: GradeEngine
    private let pictures: FinishPictures

    init() {
        engine = GradeEngine()
        pictures = FinishPictures(engine: engine)
    }

    func open(_ file: URL) async throws -> SnapSource {
        let isVideo = GradeEngine.isVideo(file)
        guard isVideo || GradeEngine.isStill(file) else {
            throw LuttyError.message("Snap can't open this kind of file.")
        }
        let quick = try await pictures.quick(file, grade: Grade())
        guard isVideo else { return SnapSource(file: file, subjects: quick.subjects, duration: nil) }
        let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        return SnapSource(file: file, subjects: quick.subjects, duration: try await asset.load(.duration))
    }

    /// The finished photo, or the middle of the finished clip, as large as the screen needs.
    func picture(_ source: SnapSource, _ edit: SnapEdit) async throws -> CGImage {
        try await pictures.drawLarge(source.file, with: edit.grade(for: source))
    }

    /// One moment of a clip, in seconds of the original, with its edits.
    func frame(_ source: SnapSource, _ edit: SnapEdit, at seconds: Double) async throws -> CGImage {
        try await pictures.drawFrame(source.file, with: edit.grade(for: source, trims: false), at: seconds)
    }

    /// The same picture, small.
    func tile(_ source: SnapSource, _ edit: SnapEdit) async throws -> CGImage {
        try await pictures.draw(source.file, with: edit.grade(for: source, trims: false))
    }

    /// Writes the finished file into `folder`. No location, serial number or owner name goes in.
    func make(_ source: SnapSource, _ edit: SnapEdit, for use: Use, into folder: URL,
              progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        var grade = edit.grade(for: source)
        grade.autoAdjustment = pictures.autoAdjustment(for: source.file, with: grade)
        guard source.isVideo else {
            return try await QuickDelivery.write(source.file, grade: grade, target: Self.target(edit.shape, use),
                                                 into: folder, engine: engine)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let preset = Self.preset(edit.shape, use)
        let file = folder.appending(path: source.file.deletingPathExtension().lastPathComponent + ".mp4")
        try await ProductionExport.run(source: source.file, grade: grade, destination: file, preset: preset.id,
                                       aspect: preset.fills ? "set" : "keep", includeLocation: false,
                                       settings: preset.settings) { if case let .encoding(value) = $0 { progress?(value) } }
        return file
    }

    private static func target(_ shape: SnapEdit.Shape, _ use: Use) -> QuickDelivery.Target {
        switch (use, shape) {
        case (.save, _): .fullSize
        case (.share, .original): .whatsApp
        case (.share, .portrait): .instagramFeed
        case (.share, .story): .instagramStory
        }
    }

    private static func preset(_ shape: SnapEdit.Shape, _ use: Use) -> FinishDestination.Preset {
        switch (use, shape) {
        case (.save, _): FinishDestination.fullSize.preset(for: shape.crop, isVideo: true)
        case (.share, .original): .init(id: "whatsapp")
        case (.share, _): FinishDestination.instagram.preset(for: shape.crop, isVideo: true)
        }
    }
}

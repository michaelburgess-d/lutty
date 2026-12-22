import CoreImage
import Foundation
import ImageIO
import LuttyAppServices
import LuttyCamera
import LuttyCore

/// A look that can go on a photo. Without a cube it is the picture as shot.
struct DeskLook: Identifiable, Sendable {
    static let none = DeskLook(id: "none", title: "As Shot", cube: nil)

    /// The same token a project saves for a style: a stock name or a file path.
    let id: String
    let title: String
    let cube: Cube?
}

/// What the desk does to a picture. The preview and the delivered file are both rendered from this.
struct DeskRecipe: Sendable {
    var look = DeskLook.none
    var auto = false
    var crop = DeskCrop.none
    /// Where the crop sits, once the picture has been looked at. In the middle until then.
    var cropArea: CGRect?

    func grade(input: InputProfile) -> Grade {
        var grade = Grade()
        grade.input = input
        grade.look = look.cube
        grade.autoMode = auto ? .auto : .off
        grade.crop = switch crop {
        case .none: .original
        case .portrait: .portrait
        case .story: .vertical
        }
        grade.cropRectangle = cropArea
        return grade
    }

    /// The same recipe with the crop placed around the subject of `file`, as quick delivery places it.
    func placed(on file: URL, engine: GradeEngine) async throws -> DeskRecipe {
        guard crop != .none, cropArea == nil, GradeEngine.isStill(file) else { return self }
        var plain = Grade()
        plain.input = await DeskPictures.input(for: file)
        plain.autoMode = .off
        var placed = self
        placed.cropArea = try await QuickDelivery.crop(for: file, grade: plain, target: crop == .portrait ? .instagramFeed : .instagramStory,
                                                       engine: engine)
        return placed
    }
}

/// Decodes and renders the picture in view, away from the main actor.
///
/// Camera JPEGs and proofs are display pictures and stay so. Only a file that says it is log or RAW gets its own input.
actor DeskPictures {
    /// Enough for the desk on a Retina screen without keeping 33 megapixels in memory.
    private static let longEdge = 2400

    private struct Base {
        var key: String
        var image: CIImage
        var scale: CGFloat
        var input: InputProfile
        /// Set once the picture comes from the file that will be delivered.
        var file: URL?
        var auto: AutoAdjustment?
        var cropAreas: [DeskCrop: CGRect] = [:]
        var revision: Int
    }

    private let engine = GradeEngine()
    private var base: Base?
    private var revision = 0

    /// Opens an encoded preview from the camera, upright.
    func open(_ data: Data, key: String) throws {
        let image = try Self.decode(data)
        try set(image, key: key, input: .display, file: nil)
    }

    /// Opens the file that will be delivered, through the same path a project uses. Returns a clip's length.
    func open(_ file: URL, key: String) async throws -> Double? {
        let input = await Self.input(for: file)
        if GradeEngine.isVideo(file) {
            let info = try await GradeEngine.videoInfo(file)
            let frame = try await engine.videoFrameWithHDR(from: file, at: min(1, info.duration / 2), input: input)
            try Task.checkCancellation()
            try set(frame.image, key: key, input: input, file: file)
            return info.duration
        }
        let image = try engine.openStill(file, preview: true, input: input)
        try set(image, key: key, input: input, file: file)
        return nil
    }

    /// Nil when another picture was opened meanwhile.
    func render(_ key: String, _ recipe: DeskRecipe) async throws -> CGImage? {
        guard let base, base.key == key else { return nil }
        var recipe = recipe
        if let file = base.file {
            recipe.cropArea = base.cropAreas[recipe.crop]
            recipe = try await recipe.placed(on: file, engine: engine)
            guard self.base?.revision == base.revision else { return nil }
            self.base?.cropAreas[recipe.crop] = recipe.cropArea
        }
        var grade = recipe.grade(input: base.input)
        if recipe.auto, let file = base.file {
            grade.autoAdjustment = base.auto
            grade = try await engine.preparedGrade(for: file, with: grade)
            guard self.base?.revision == base.revision else { return nil }
            self.base?.auto = grade.autoAdjustment
        } else {
            grade.autoMode = .off
        }
        try Task.checkCancellation()
        return try draw(engine.render(base.image, with: grade, sourceScale: base.scale))
    }

    /// A finished picture from a proof, without disturbing the picture in view.
    func finish(_ data: Data, _ recipe: DeskRecipe) async throws -> CGImage {
        var grade = recipe.grade(input: .display)
        if recipe.crop != .none || recipe.auto {
            // Both look at a file, as they do for the picture that is delivered.
            let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).jpg")
            try data.write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            grade = try await engine.preparedGrade(for: file, with: recipe.placed(on: file, engine: engine).grade(input: .display))
        }
        return try draw(engine.render(try Self.decode(data), with: grade))
    }

    /// The picture in view for the look tiles.
    func tilePhoto() -> StyleThumbnailRenderer.Photo? {
        base.map { .init(revision: $0.revision, image: $0.image, input: $0.input) }
    }

    func close() { base = nil }

    /// Lutty's usual input for this file, after reading a log tag nobody has read yet.
    static func input(for file: URL) async -> InputProfile {
        if GradeEngine.isVideo(file) { _ = await PreviewMedia.CameraLogTags.shared.inspect(file) }
        return PreviewMedia.defaultInput(for: file, inherited: nil)
    }

    /// A small upright picture for the filmstrip.
    static func tile(_ data: Data, longEdge: Int = 240) -> CGImage? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: longEdge] as CFDictionary
        return CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) }
    }

    private static func decode(_ data: Data) throws -> CIImage {
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]), !image.extent.isEmpty else {
            throw LuttyError.message("This picture cannot be read.")
        }
        return image
    }

    private func set(_ image: CIImage, key: String, input: InputProfile, file: URL?) throws {
        let size = image.extent.size
        let reduced = PreviewMedia.scaled(image, longEdge: Self.longEdge)
        let kept: CIImage
        if input == .display, file?.pathExtension.lowercased() != "arw" {
            // Decoded once, so that stepping through looks only costs the look.
            kept = CIImage(cgImage: try draw(reduced))
        } else {
            // Log and RAW hold light an 8-bit copy would cut off.
            kept = reduced.insertingIntermediate(cache: true)
        }
        revision += 1
        base = Base(key: key, image: kept, scale: min(1, kept.extent.width / max(1, size.width)), input: input, file: file,
                    revision: revision)
    }

    private func draw(_ image: CIImage) throws -> CGImage {
        guard let drawn = engine.context.createCGImage(image, from: image.extent.integral, format: .RGBA8,
                                                       colorSpace: GradeEngine.sRGB) else {
            throw LuttyError.message("This picture cannot be shown.")
        }
        return drawn
    }
}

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
    /// Tells apart what two recipes make of one picture.
    var key: String { "\(look.id)|\(auto)|\(crop.rawValue)" }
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

/// Pictures that are drawn and ready to show at once, for the one in view and its neighbours.
@MainActor
final class DeskReadyPictures {
    struct Picture {
        var image: CGImage
        /// `DeskRecipe.key`
        var recipe: String
        /// From the file that will be delivered, not from the camera's small picture.
        var isFull = false
        var seconds: Double?
    }

    private static let limit = 160 << 20
    private var pictures: [RollItem.ID: Picture] = [:]
    /// Used longest ago first.
    private var order: [RollItem.ID] = []

    subscript(_ id: RollItem.ID, _ recipe: DeskRecipe) -> Picture? {
        guard let picture = pictures[id], picture.recipe == recipe.key else { return nil }
        touch(id)
        return picture
    }

    func keep(_ picture: Picture, for id: RollItem.ID) {
        pictures[id] = picture
        touch(id)
        var bytes = pictures.values.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }
        while bytes > Self.limit, order.count > 1 {
            guard let old = pictures.removeValue(forKey: order.removeFirst()) else { continue }
            bytes -= old.image.bytesPerRow * old.image.height
        }
    }

    func clear() {
        pictures = [:]
        order = []
    }

    private func touch(_ id: RollItem.ID) {
        order.removeAll { $0 == id }
        order.append(id)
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

    /// A quarter of the width and height of a picture, around `point`, as sharp as the source has it. Neither Auto nor the
    /// crop is on, because this is for judging focus.
    func closeUp(_ data: Data, look: DeskLook, at point: CGPoint) throws -> CGImage {
        try closeUp(try Self.decode(data), look: look, at: point)
    }

    func closeUp(_ file: URL, look: DeskLook, at point: CGPoint) async throws -> CGImage {
        var image: CIImage?
        if file.pathExtension.lowercased() == "arw", let data = try await SonyRawFile.fullSizeJPEG(of: file) {
            // The camera's own full-size picture, which decodes several times faster than the RAW.
            let orientation = try await SonyRawFile.read(file)?.orientation ?? 1
            image = CIImage(data: data)?.oriented(forExifOrientation: Int32(orientation))
        }
        try Task.checkCancellation()
        return try closeUp(try image ?? engine.openStill(file), look: look, at: point)
    }

    private func closeUp(_ image: CIImage, look: DeskLook, at point: CGPoint) throws -> CGImage {
        let all = image.extent, size = CGSize(width: all.width / 4, height: all.height / 4)
        let part = CGRect(x: min(all.maxX - size.width, max(all.minX, all.minX + point.x * all.width - size.width / 2)),
                          y: min(all.maxY - size.height, max(all.minY, all.minY + point.y * all.height - size.height / 2)),
                          width: size.width, height: size.height)
        return try draw(engine.render(image, with: DeskRecipe(look: look).grade(input: .display)).cropped(to: part))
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

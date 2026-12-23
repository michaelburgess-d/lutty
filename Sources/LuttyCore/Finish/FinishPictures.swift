import CoreImage
import Foundation
import os

/// Draws the photos of the finishing screen with their real edits: small for the grid and large for a closer look.
///
/// Each photo is developed once, as an export develops it, and kept small. A new look or crop then only costs the look.
/// Everything here may be called from any thread.
public final class FinishPictures: Sendable {
    /// A picture for the grid. At the most this many pixels along its longest side before the crop.
    public static let tileLongEdge = 512
    /// As the viewer draws an ordinary preview.
    private static let largeLongEdge = Int(GradeEngine.rawPreviewLongEdge)
    /// Enough to tell a bright sky from a blown one, and small enough to keep for every photo.
    private static let checkLongEdge = 96

    /// What decides how a photo is developed.
    private struct Key: Hashable {
        let photo: URL
        let lensCorrection: Bool
        let isScene: Bool

        init(_ photo: URL, _ grade: Grade) {
            self.photo = photo
            lensCorrection = grade.geometry.rawLensCorrection
            isScene = grade.input.supported(for: photo) == .cameraRaw
        }
    }

    private struct Developed {
        var image: CIImage
        /// The size of `image` relative to the photo.
        var scale: CGFloat
    }

    /// Auto's measurement, and the edits it was measured with.
    private struct Measured {
        var adjustment: AutoAdjustment
        var grade: Grade

        func suits(_ other: Grade) -> Bool {
            adjustment.mode == other.autoMode && grade.input == other.input && grade.rendering == other.rendering
                && grade.retouch == other.retouch && grade.retouchOperations == other.retouchOperations
        }
    }

    private struct Store {
        var tiles: [(key: Key, picture: Developed)] = []
        var large: [(key: Key, picture: Developed)] = []
        var small: [Key: Developed] = [:]
        var measured: [Key: Measured] = [:]
    }

    private let engine: GradeEngine
    private let limit: Int
    private let store = OSAllocatedUnfairLock(uncheckedState: Store())
    private let colours = CameraColours.shared

    public init(engine: GradeEngine = GradeEngine()) {
        self.engine = engine
        let megabytes = ProcessInfo.processInfo.physicalMemory <= 8 << 30 ? 96 : 192
        limit = max(24, megabytes << 20 / (Self.tileLongEdge * Self.tileLongEdge * 2 / 3 * 8))
    }

    // MARK: First, from the camera's picture

    public struct Quick: @unchecked Sendable {
        /// What is in the photo, for its crop.
        public let subjects: CropSubjects
        fileprivate let photo: URL
        /// In the camera's colours. Nil for a RAW without one that shows all of it.
        fileprivate let picture: CIImage?
        /// The size of `picture` relative to the photo.
        fileprivate let scale: CGFloat
        /// How the camera drew a RAW, for `CameraColours`.
        fileprivate let rendering: String?
    }

    /// The camera's own small picture, and who is in it.
    public func quick(_ photo: URL, geometry: PictureGeometry) throws -> Quick {
        let decoded = engine.decodedSmallPicture(of: photo, longEdge: GradeEngine.subjectLongEdge)
        let picture = try decoded?.image ?? engine.openStill(photo, preview: true)
        try Task.checkCancellation()
        let subjects = engine.cropSubjects(in: picture, geometry: geometry)
        try Task.checkCancellation()
        guard let full = decoded?.fullSize else {
            return Quick(subjects: subjects, photo: photo, picture: nil, scale: 1, rendering: nil)
        }
        // Exactly as large as the photo's own tile will be.
        let size = Self.fitted(Self.fitted(full, to: Self.largeLongEdge), to: Self.tileLongEdge)
        let small = PreviewMedia.downscale(picture, scaleX: size.width / picture.extent.width,
                                           scaleY: size.height / picture.extent.height, targetSize: size)
        // Drawn once, so that the file and the larger decode can go.
        return Quick(subjects: subjects, photo: photo, picture: CIImage(cgImage: try draw(small)),
                     scale: min(1, max(size.width, size.height) / max(full.width, full.height)),
                     rendering: StillPreview.isRaw(photo) ? CameraPicture.rendering(ofRaw: photo) : nil)
    }

    /// As `PreviewMedia.scaled` rounds it.
    private static func fitted(_ size: CGSize, to longEdge: Int) -> CGSize {
        let scale = min(1, CGFloat(longEdge) / max(1, max(size.width, size.height)))
        return CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
    }

    /// Whether `draw(_:with:)` can show the camera's picture without a change of colour afterwards. macOS develops a RAW
    /// in other colours than the camera, so this is false until a photo drawn the same way has been developed, and when the
    /// lens is not corrected, which the camera always does.
    public func canDraw(_ quick: Quick, with grade: Grade) -> Bool {
        guard quick.picture != nil else { return false }
        guard StillPreview.isRaw(quick.photo) else { return true }
        return grade.geometry.rawLensCorrection && match(quick, grade) != nil
    }

    private func match(_ quick: Quick, _ grade: Grade) -> CameraColourMatch? {
        quick.rendering.flatMap { colours.match(for: $0, input: grade.input.supported(for: quick.photo)) }
    }

    /// The camera's picture in the colours of the developed photo, with Auto, the look and the crop, until the photo is
    /// developed. Masks are left out, because finding them is slow. Nil when `canDraw(_:with:)` is false.
    public func draw(_ quick: Quick, with grade: Grade) throws -> CGImage? {
        guard canDraw(quick, with: grade), var picture = quick.picture else { return nil }
        if let match = match(quick, grade) { picture = match.apply(to: picture) ?? picture }
        var plain = Self.resolved(grade, quick.photo)
        plain.autoAdjustment = plain.autoMode == .off ? nil : autoAdjustment(for: quick.photo, with: grade)
            ?? engine.measureAuto(picture, with: plain, mode: plain.autoMode, scope: .still)
        plain.styleLayers.removeAll(where: \.isLocalMask)
        plain.picture.depth = nil
        return try draw(engine.render(picture, with: plain, sourceScale: quick.scale))
    }

    /// The camera's picture, for showing what the looks do.
    public func sample(_ photo: URL) throws -> CIImage {
        CIImage(cgImage: try draw(engine.smallPicture(of: photo, longEdge: 320)))
    }

    // MARK: Then the photo itself

    /// Whether `draw(_:with:)` only has to put the edits on.
    public func isReady(_ photo: URL, with grade: Grade) -> Bool {
        let key = Key(photo, grade)
        return store.withLockUnchecked { store in
            store.tiles.contains { $0.key == key } && (Self.mode(grade, photo) == .off || store.measured[key]?.suits(grade) == true)
        }
    }

    /// The photo as it will be exported, small.
    public func draw(_ photo: URL, with grade: Grade) async throws -> CGImage {
        let developed = try tile(photo, grade)
        let prepared = try await prepare(photo, grade)
        try Task.checkCancellation()
        return try draw(engine.render(developed.image, with: prepared, sourceScale: developed.scale))
    }

    /// The photo as it will be exported, as large as the viewer draws it.
    public func drawLarge(_ photo: URL, with grade: Grade) async throws -> CGImage {
        let developed = try large(photo, grade)
        try Task.checkCancellation()
        let prepared = try await prepare(photo, grade)
        try Task.checkCancellation()
        return try draw(engine.render(developed.image, with: prepared, sourceScale: developed.scale))
    }

    /// Gets a photo ready for `drawLarge`.
    public func prepareLarge(_ photo: URL, with grade: Grade) throws { _ = try large(photo, grade) }

    /// How light the finished picture is, and how light it was before the look and Auto.
    public func light(_ photo: URL, with grade: Grade) async throws -> FinishLight.Change {
        let key = Key(photo, grade)
        if store.withLockUnchecked({ $0.small[key] }) == nil { _ = try tile(photo, grade) }
        guard let small = store.withLockUnchecked({ $0.small[key] }) else { throw CancellationError() }
        let prepared = try await prepare(photo, grade)
        try Task.checkCancellation()
        var plain = Grade()
        plain.input = prepared.input
        plain.rendering = prepared.rendering
        plain.autoMode = .off
        plain.geometry = prepared.geometry
        plain.crop = prepared.crop
        plain.customCropRatio = prepared.customCropRatio
        plain.cropRectangle = prepared.cropRectangle
        return .init(before: measure(engine.render(small.image, with: plain, includeText: false, sourceScale: small.scale)),
                     after: measure(engine.render(small.image, with: prepared, includeText: false, sourceScale: small.scale)))
    }

    /// Auto's measurement when it is known for these edits, so that an export need not repeat it.
    public func autoAdjustment(for photo: URL, with grade: Grade) -> AutoAdjustment? {
        guard Self.mode(grade, photo) != .off else { return nil }
        return store.withLockUnchecked { $0.measured[Key(photo, grade)] }.flatMap { $0.suits(Self.resolved(grade, photo)) ? $0.adjustment : nil }
    }

    // MARK: Developing

    private func tile(_ photo: URL, _ grade: Grade) throws -> Developed {
        let key = Key(photo, grade)
        let known = store.withLockUnchecked { store -> Developed? in
            guard let index = store.tiles.firstIndex(where: { $0.key == key }) else { return nil }
            let entry = store.tiles.remove(at: index)
            store.tiles.append(entry)
            return entry.picture
        }
        if let known {
            measure(photo, grade, from: known)
            return known
        }
        // At the size Auto measures it, so that the measurement is the export's.
        let preview = try develop(photo, grade, longEdge: CGFloat(Self.largeLongEdge), oversampling: 1)
        try Task.checkCancellation()
        measure(photo, grade, from: preview)
        learnColours(of: key, from: preview)
        func reduced(_ picture: Developed, to longEdge: Int) throws -> Developed {
            let image = PreviewMedia.scaled(picture.image, longEdge: longEdge)
            let share = max(image.extent.width, image.extent.height) / max(1, max(picture.image.extent.width, picture.image.extent.height))
            return Developed(image: try engine.hold(image), scale: picture.scale * share)
        }
        let picture = try reduced(preview, to: Self.tileLongEdge), small = try reduced(picture, to: Self.checkLongEdge)
        store.withLockUnchecked { store in
            store.small[key] = small
            guard !store.tiles.contains(where: { $0.key == key }) else { return }
            store.tiles.append((key, picture))
            if store.tiles.count > limit { store.tiles.removeFirst(store.tiles.count - limit) }
        }
        return picture
    }

    /// The first development teaches the camera's colours, so that the other photos can show at once.
    private func learnColours(of key: Key, from picture: Developed) {
        let input: InputProfile = key.isScene ? .cameraRaw : .display
        guard StillPreview.isRaw(key.photo), key.lensCorrection, !colours.knows(key.photo, input: input) else { return }
        colours.learn(from: key.photo, input: input, exact: picture.image, using: engine)
    }

    private func large(_ photo: URL, _ grade: Grade) throws -> Developed {
        let key = Key(photo, grade)
        if let known = store.withLockUnchecked({ $0.large.first { $0.key == key }?.picture }) { return known }
        // Twice the size and then reduced as an export reduces it, which keeps fine detail as sharp.
        let picture = try develop(photo, grade, longEdge: CGFloat(Self.largeLongEdge), oversampling: 2)
        store.withLockUnchecked { store in
            store.large.removeAll { $0.key == key }
            store.large.append((key, picture))
            if store.large.count > 3 { store.large.removeFirst() }
        }
        return picture
    }

    private func develop(_ photo: URL, _ grade: Grade, longEdge: CGFloat, oversampling: CGFloat) throws -> Developed {
        let opened = try engine.openStill(photo, developingLongEdge: longEdge * oversampling,
                                          lensCorrection: grade.geometry.rawLensCorrection, input: grade.input.supported(for: photo))
        guard !opened.extent.isInfinite, !opened.extent.isEmpty else { throw LuttyError.message("This photo is empty.") }
        try Task.checkCancellation()
        let image = try engine.hold(PreviewMedia.scaled(opened, longEdge: Int(longEdge)))
        let shown = max(image.extent.width, image.extent.height)
        let full = PictureMetadata.stillProperties(for: photo).size.map { max($0.width, $0.height) } ?? shown
        return Developed(image: image, scale: min(1, shown / max(shown, full)))
    }

    // MARK: Auto

    private static func resolved(_ grade: Grade, _ photo: URL) -> Grade {
        var grade = grade
        grade.input = grade.input.supported(for: photo)
        grade.autoMode = mode(grade, photo)
        grade.technicalLook = nil
        return grade
    }

    private static func mode(_ grade: Grade, _ photo: URL) -> AutoMode {
        grade.autoMode.resolved(for: photo, input: grade.input.supported(for: photo))
    }

    private func measure(_ photo: URL, _ grade: Grade, from picture: Developed) {
        var grade = Self.resolved(grade, photo)
        // Measured while the photo is at hand, so that switching Auto on later costs nothing.
        if grade.autoMode == .off { grade.autoMode = .auto }
        let key = Key(photo, grade)
        guard store.withLockUnchecked({ $0.measured[key]?.suits(grade) }) != true else { return }
        let adjustment = engine.measureAuto(picture.image, with: grade, mode: grade.autoMode, scope: .still)
        store.withLockUnchecked { $0.measured[key] = Measured(adjustment: adjustment, grade: grade) }
    }

    private func prepare(_ photo: URL, _ grade: Grade) async throws -> Grade {
        var grade = grade
        grade.autoAdjustment = autoAdjustment(for: photo, with: grade)
        return try await engine.preparedGrade(for: photo, with: grade)
    }

    // MARK: Pixels

    private func draw(_ image: CIImage) throws -> CGImage {
        guard let drawn = engine.context.createCGImage(image, from: image.extent.integral, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        else { throw LuttyError.message("This photo cannot be drawn.") }
        return drawn
    }

    private func measure(_ image: CIImage) -> FinishLight {
        let extent = image.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        guard width > 0, height > 0 else { return FinishLight(pixels: []) }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes {
            engine.context.render(image, toBitmap: $0.baseAddress!, rowBytes: width * 4, bounds: extent, format: .RGBA8,
                                  colorSpace: GradeEngine.sRGB)
        }
        return FinishLight(pixels: pixels)
    }
}

/// How light a finished picture is.
public struct FinishLight: Equatable, Sendable {
    /// The share of the picture that is white, with nothing left in it.
    public var white: Double
    /// How bright all but the brightest tenth is, from 0 to 1 as shown.
    public var bright: Double

    public init(white: Double, bright: Double) {
        self.white = white
        self.bright = bright
    }

    /// `pixels` are RGBA bytes.
    init(pixels: [UInt8]) {
        var levels = [Int](repeating: 0, count: 256), white = 0
        for index in stride(from: 0, to: pixels.count - 3, by: 4) {
            let (red, green, blue) = (Int(pixels[index]), Int(pixels[index + 1]), Int(pixels[index + 2]))
            levels[(red * 54 + green * 183 + blue * 19) >> 8] += 1
            if min(red, green, blue) >= 253 { white += 1 }
        }
        let count = max(1, pixels.count / 4)
        var left = count / 10, level = 255
        while level > 0, left >= levels[level] {
            left -= levels[level]
            level -= 1
        }
        self.init(white: Double(white) / Double(count), bright: Double(level) / 255)
    }

    /// The light before and after the look and Auto. A picture that was meant to be white or dark is no problem.
    public struct Change: Equatable, Sendable {
        public var before: FinishLight
        public var after: FinishLight

        public init(before: FinishLight, after: FinishLight) {
            self.before = before
            self.after = after
        }

        public var problem: FinishProblem? {
            if after.white > 0.08, after.white > before.white + 0.05 { return .blownHighlights }
            if after.bright < 0.25, after.bright < before.bright - 0.1 { return .tooDark }
            return nil
        }
    }
}

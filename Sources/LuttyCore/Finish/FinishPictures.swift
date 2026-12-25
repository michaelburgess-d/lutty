import CoreImage
import CoreMedia
import Foundation
import os

/// Draws the photos and videos of the finishing screen with their real edits: small for the grid and large for a closer look.
///
/// Each still or representative video frame is developed once, as an export develops it, and kept small. A new look or crop then
/// only costs the look. Everything here may be called from any thread.
public final class FinishPictures: Sendable {
    /// A picture for the grid. At the most this many pixels along its longest side before the crop.
    public static let tileLongEdge = 512
    /// As the viewer draws an ordinary preview.
    private static let largeLongEdge = Int(GradeEngine.rawPreviewLongEdge)
    /// Enough to tell a bright sky from a blown one, and small enough to keep for every photo.
    private static let checkLongEdge = 96

    /// What decides how a photo or video frame is developed.
    private struct Key: Hashable, Sendable {
        let photo: URL
        let lensCorrection: Bool
        let input: InputProfile
        let timeline: TimelineEdits?

        init(_ photo: URL, _ grade: Grade) {
            self.photo = photo
            let isVideo = GradeEngine.isVideo(photo)
            lensCorrection = isVideo ? false : grade.geometry.rawLensCorrection
            input = grade.input.supported(for: photo)
            timeline = isVideo ? grade.timeline : nil
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(photo)
            hasher.combine(lensCorrection)
            hasher.combine(input)
        }
    }

    /// Timing and HDR state of a clip's representative frame, for timed edits and shot grades.
    private struct VideoFrame: Sendable {
        var time: Double
        var sourceTime: CMTime
        var owner: UUID?
        var sourceIsHDR: Bool
        var duration: Double
    }

    private struct Developed: @unchecked Sendable {
        var image: CIImage
        /// The size of `image` relative to the full picture or frame.
        var scale: CGFloat
        var video: VideoFrame? = nil
    }

    private struct DecodedVideo: @unchecked Sendable {
        var image: CIImage
        var fullEdge: CGFloat
        var video: VideoFrame
    }

    /// Auto's measurement, and the edits it was measured with.
    private struct Measured {
        var adjustment: AutoAdjustment
        var grade: Grade

        func suits(_ other: Grade) -> Bool {
            adjustment.mode == other.autoMode && grade.input == other.input && grade.rendering == other.rendering
                && grade.technicalLook?.id == other.technicalLook?.id
                && grade.technicalLook?.contentFingerprint == other.technicalLook?.contentFingerprint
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
        /// What is in the picture, for its crop.
        public let subjects: CropSubjects
        /// Seconds that play after the saved timeline edits; nil for a still.
        public let duration: Double?
        fileprivate let photo: URL
        /// In the camera's colours. Nil for a video, or a RAW without one that shows all of it.
        fileprivate let picture: CIImage?
        /// The size of `picture` relative to the photo.
        fileprivate let scale: CGFloat
        /// How the camera drew a RAW, for `CameraColours`.
        fileprivate let rendering: String?
    }

    /// The camera's own small picture (for a still), the clip's playable duration (for a video), and who is in it.
    public func quick(_ photo: URL, grade: Grade) async throws -> Quick {
        if GradeEngine.isVideo(photo) { return try await quickVideo(photo, grade) }
        let decoded = engine.decodedSmallPicture(of: photo, longEdge: GradeEngine.subjectLongEdge)
        let picture = try decoded?.image ?? engine.openStill(photo, preview: true)
        try Task.checkCancellation()
        let subjects = engine.cropSubjects(in: picture, geometry: grade.geometry)
        try Task.checkCancellation()
        guard let full = decoded?.fullSize else {
            return Quick(subjects: subjects, duration: nil, photo: photo, picture: nil, scale: 1, rendering: nil)
        }
        // Exactly as large as the photo's own tile will be.
        let size = Self.fitted(Self.fitted(full, to: Self.largeLongEdge), to: Self.tileLongEdge)
        let small = PreviewMedia.downscale(picture, scaleX: size.width / picture.extent.width,
                                           scaleY: size.height / picture.extent.height, targetSize: size)
        // Drawn once, so that the file and the larger decode can go.
        return Quick(subjects: subjects, duration: nil, photo: photo, picture: CIImage(cgImage: try draw(small)),
                     scale: min(1, max(size.width, size.height) / max(full.width, full.height)),
                     rendering: StillPreview.isRaw(photo) ? CameraPicture.rendering(ofRaw: photo) : nil)
    }

    private func quickVideo(_ photo: URL, _ grade: Grade) async throws -> Quick {
        let key = Key(photo, grade)
        let resolved = Self.resolved(grade, photo)
        if let known = cachedTile(for: key), let video = known.video {
            let guide = engine.maskGuideImage(known.image, with: resolved)
            let subjects = engine.cropSubjects(in: guide, geometry: grade.geometry)
            try Task.checkCancellation()
            return Quick(subjects: subjects, duration: video.duration, photo: photo, picture: nil, scale: 1, rendering: nil)
        }
        let opened = try await decodeVideoFrame(photo, grade)
        try Task.checkCancellation()
        let guide = engine.maskGuideImage(PreviewMedia.scaled(opened.image, longEdge: GradeEngine.subjectLongEdge), with: resolved)
        let subjects = engine.cropSubjects(in: guide, geometry: grade.geometry)
        try Task.checkCancellation()
        // Keep the reduced frame for the grid and brightness check so drawing the tile does not decode again.
        let picture = try holdVideo(opened, longEdge: Self.tileLongEdge)
        let small = try reduced(picture, to: Self.checkLongEdge)
        storeTile(picture, small: small, for: key)
        return Quick(subjects: subjects, duration: opened.video.duration, photo: photo, picture: nil, scale: 1, rendering: nil)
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

    /// A small display-ready picture for showing what the looks do.
    public func sample(_ photo: URL, with grade: Grade) async throws -> CIImage {
        guard GradeEngine.isVideo(photo) else {
            return CIImage(cgImage: try draw(engine.smallPicture(of: photo, longEdge: 320)))
        }
        let developed = try await tile(photo, grade)
        try Task.checkCancellation()
        var plain = Grade()
        plain.input = grade.input.supported(for: photo)
        plain.rendering = grade.rendering
        plain.technicalLook = grade.technicalLook
        plain.autoMode = .off
        if !grade.pictureReplacements.isEmpty {
            // The looks are never shown on a screen that was replaced to hide it.
            let session = PictureReplacementSession(mode: .preview)
            await session.preloadAvailable(grade.pictureReplacements)
            plain.pictureReplacements = grade.pictureReplacements
            plain.pictureReplacementSession = session
        }
        let scaled = PreviewMedia.scaled(developed.image, longEdge: 320)
        let share = max(scaled.extent.width, scaled.extent.height) / max(1, max(developed.image.extent.width, developed.image.extent.height))
        let image = engine.render(scaled, with: plain, at: developed.video?.time, includeText: false,
                                  sourceScale: developed.scale * share, pictureOwner: developed.video?.owner,
                                  sourceTime: developed.video?.sourceTime, sourceIsHDR: developed.video?.sourceIsHDR ?? false,
                                  clipDuration: developed.video?.duration)
        return CIImage(cgImage: try draw(image))
    }

    // MARK: Then the photo or frame itself

    /// Whether `draw(_:with:)` only has to put the edits on.
    public func isReady(_ photo: URL, with grade: Grade) -> Bool {
        let key = Key(photo, grade)
        return store.withLockUnchecked { store in
            store.tiles.contains { $0.key == key }
                && (Self.mode(grade, photo) == .off || store.measured[key]?.suits(Self.resolved(grade, photo)) == true)
        }
    }

    /// The photo or video frame as it will be exported, small.
    public func draw(_ photo: URL, with grade: Grade) async throws -> CGImage {
        let developed = try await tile(photo, grade)
        let prepared = try await prepare(photo, grade)
        try Task.checkCancellation()
        return try draw(render(developed, with: prepared))
    }

    /// The photo or video frame as it will be exported, as large as the viewer draws it.
    public func drawLarge(_ photo: URL, with grade: Grade) async throws -> CGImage {
        let developed = try await large(photo, grade)
        try Task.checkCancellation()
        let prepared = try await prepare(photo, grade)
        try Task.checkCancellation()
        return try draw(render(developed, with: prepared))
    }

    /// One moment of a clip as it will be exported, in seconds of the original. It shows where a trim starts or ends.
    public func drawFrame(_ clip: URL, with grade: Grade, at sourceSeconds: Double) async throws -> CGImage {
        let decoded = try await decodeVideoFrame(clip, grade, at: sourceSeconds)
        try Task.checkCancellation()
        let prepared = try await prepare(clip, grade)
        try Task.checkCancellation()
        return try draw(render(try holdVideo(decoded, longEdge: Self.largeLongEdge), with: prepared))
    }

    /// The photo or video frame as its slide of a carousel, drawn by the export itself.
    public func drawSlide(_ photo: URL, with grade: Grade, frame: CarouselFrame) async throws -> CGImage {
        let developed = try await large(photo, grade)
        try Task.checkCancellation()
        var prepared = try await prepare(photo, grade)
        let slide = CarouselBatchOptions.finishSlide(photo, prepared, frame: frame)
        if slide.fills { prepared.cropVariants = [:] }
        // Nothing is written. The name only says what kind of file it would be.
        let format = try ProductionExport.outputExtensions(source: photo, preset: slide.preset, settings: slide.settings).first ?? "jpg"
        let plan = try await ProductionExport.plan(source: photo, grade: prepared,
                                                   destination: FileManager.default.temporaryDirectory.appending(path: "slide.\(format)"),
                                                   preset: slide.preset, aspect: slide.fills ? "set" : "keep", settings: slide.settings)
        try Task.checkCancellation()
        return try draw(ProductionExport.render(
            developed.image, plan: plan, grade: prepared, engine: engine, opaque: true,
            time: developed.video?.time, sourceScale: developed.scale, pictureOwner: developed.video?.owner,
            sourceTime: developed.video?.sourceTime, sourceIsHDR: developed.video?.sourceIsHDR ?? false,
            clipDuration: developed.video?.duration))
    }

    /// Gets a photo or video frame ready for `drawLarge`.
    public func prepareLarge(_ photo: URL, with grade: Grade) async throws { _ = try await large(photo, grade) }

    /// How light the finished picture is, and how light it was before the look and Auto.
    public func light(_ photo: URL, with grade: Grade) async throws -> FinishLight.Change {
        let key = Key(photo, grade)
        if store.withLockUnchecked({ $0.small[key] }) == nil { _ = try await tile(photo, grade) }
        guard let small = store.withLockUnchecked({ $0.small[key] }) else { throw CancellationError() }
        let prepared = try await prepare(photo, grade)
        try Task.checkCancellation()
        var plain = Grade()
        plain.input = prepared.input
        plain.rendering = prepared.rendering
        plain.technicalLook = prepared.technicalLook
        plain.autoMode = .off
        plain.geometry = prepared.geometry
        plain.crop = prepared.crop
        plain.customCropRatio = prepared.customCropRatio
        plain.cropRectangle = prepared.cropRectangle
        return .init(before: measure(render(small, with: plain, includeText: false)),
                     after: measure(render(small, with: prepared, includeText: false)))
    }

    /// Auto's measurement when it is known for these edits, so that an export need not repeat it.
    public func autoAdjustment(for photo: URL, with grade: Grade) -> AutoAdjustment? {
        guard Self.mode(grade, photo) != .off else { return nil }
        return store.withLockUnchecked { $0.measured[Key(photo, grade)] }.flatMap { $0.suits(Self.resolved(grade, photo)) ? $0.adjustment : nil }
    }

    // MARK: Developing

    private func cachedTile(for key: Key) -> Developed? {
        store.withLockUnchecked { store -> Developed? in
            guard let index = store.tiles.firstIndex(where: { $0.key == key }) else { return nil }
            let entry = store.tiles.remove(at: index)
            store.tiles.append(entry)
            return entry.picture
        }
    }

    private func storeTile(_ picture: Developed, small: Developed, for key: Key) {
        store.withLockUnchecked { store in
            store.small[key] = small
            guard !store.tiles.contains(where: { $0.key == key }) else { return }
            store.tiles.append((key, picture))
            if store.tiles.count > limit { store.tiles.removeFirst(store.tiles.count - limit) }
        }
    }

    private func reduced(_ picture: Developed, to longEdge: Int) throws -> Developed {
        let image = PreviewMedia.scaled(picture.image, longEdge: longEdge)
        let share = max(image.extent.width, image.extent.height) / max(1, max(picture.image.extent.width, picture.image.extent.height))
        return Developed(image: try engine.hold(image), scale: picture.scale * share, video: picture.video)
    }

    private func tile(_ photo: URL, _ grade: Grade) async throws -> Developed {
        let key = Key(photo, grade)
        if let known = cachedTile(for: key) {
            if !GradeEngine.isVideo(photo) { measure(photo, grade, from: known) }
            return known
        }
        if GradeEngine.isVideo(photo) {
            let opened = try await decodeVideoFrame(photo, grade)
            try Task.checkCancellation()
            let picture = try holdVideo(opened, longEdge: Self.tileLongEdge)
            let small = try reduced(picture, to: Self.checkLongEdge)
            storeTile(picture, small: small, for: key)
            return picture
        }
        // At the size Auto measures it, so that the measurement is the export's.
        let preview = try developStill(photo, grade, longEdge: CGFloat(Self.largeLongEdge), oversampling: 1)
        try Task.checkCancellation()
        measure(photo, grade, from: preview)
        learnColours(of: key, from: preview)
        let picture = try reduced(preview, to: Self.tileLongEdge), small = try reduced(picture, to: Self.checkLongEdge)
        storeTile(picture, small: small, for: key)
        return picture
    }

    /// The first development teaches the camera's colours, so that the other photos can show at once.
    private func learnColours(of key: Key, from picture: Developed) {
        guard StillPreview.isRaw(key.photo), key.lensCorrection, !colours.knows(key.photo, input: key.input) else { return }
        colours.learn(from: key.photo, input: key.input, exact: picture.image, using: engine)
    }

    private func large(_ photo: URL, _ grade: Grade) async throws -> Developed {
        let key = Key(photo, grade)
        if let known = store.withLockUnchecked({ $0.large.first { $0.key == key }?.picture }) { return known }
        let picture: Developed
        if GradeEngine.isVideo(photo) {
            let opened = try await decodeVideoFrame(photo, grade)
            try Task.checkCancellation()
            picture = try holdVideo(opened, longEdge: Self.largeLongEdge)
        } else {
            // Twice the size and then reduced as an export reduces it, which keeps fine detail as sharp.
            picture = try developStill(photo, grade, longEdge: CGFloat(Self.largeLongEdge), oversampling: 2)
        }
        store.withLockUnchecked { store in
            store.large.removeAll { $0.key == key }
            store.large.append((key, picture))
            if store.large.count > 3 { store.large.removeFirst() }
        }
        return picture
    }

    private func developStill(_ photo: URL, _ grade: Grade, longEdge: CGFloat, oversampling: CGFloat) throws -> Developed {
        let opened = try engine.openStill(photo, developingLongEdge: longEdge * oversampling,
                                          lensCorrection: grade.geometry.rawLensCorrection, input: grade.input.supported(for: photo))
        guard !opened.extent.isInfinite, !opened.extent.isEmpty else { throw LuttyError.message("This photo is empty.") }
        try Task.checkCancellation()
        let image = try engine.hold(PreviewMedia.scaled(opened, longEdge: Int(longEdge)))
        let shown = max(image.extent.width, image.extent.height)
        let full = PictureMetadata.stillProperties(for: photo).size.map { max($0.width, $0.height) } ?? shown
        return Developed(image: image, scale: min(1, shown / max(shown, full)))
    }

    /// Decodes the middle playable frame of a clip after `grade.timeline` edits through the same input path as the viewer and export.
    /// `sourceSeconds` asks for another moment.
    private func decodeVideoFrame(_ photo: URL, _ grade: Grade, at sourceSeconds: Double? = nil) async throws -> DecodedVideo {
        let input = grade.input.supported(for: photo)
        let asset = try await MediaFormats.prepareVideoAsset(photo)
        try Task.checkCancellation()
        let info = try await GradeEngine.videoInfo(asset)
        try Task.checkCancellation()
        var point = Self.representativePoint(in: grade.timeline, sourceDuration: info.duration)
        if let sourceSeconds, sourceSeconds.isFinite {
            let time = min(max(0, sourceSeconds), info.duration)
            // Timed edits use the edited clip's time. A moment that was cut out has none.
            let edited = grade.timeline.changesPlayback
                ? grade.timeline.timeMap(sourceDuration: TimelineEdits.roundedTime(info.duration))
                    .editedTimes(forSourceTime: TimelineEdits.roundedTime(time)).first?.seconds ?? -1
                : time
            point = (edited, time, max(0, time - 0.1), info.duration, nil)
        }
        let frame: (image: CIImage, time: Double, hasHDRTransfer: Bool)
        do {
            frame = try await engine.videoFrameWithHDR(from: asset, at: point.sourceTime, input: input)
        } catch {
            try Task.checkCancellation()
            guard point.sourceTime > 0 else { throw error }
            let fallback = point.fallbackSourceTime < point.sourceTime ? point.fallbackSourceTime : 0
            do {
                frame = try await engine.videoFrameWithHDR(from: asset, at: fallback, input: input)
            } catch {
                try Task.checkCancellation()
                guard fallback > 0 else { throw error }
                frame = try await engine.videoFrameWithHDR(from: asset, at: 0, input: input)
            }
        }
        guard !frame.image.extent.isInfinite, !frame.image.extent.isEmpty else { throw LuttyError.message("This video is empty.") }
        let fullEdge = max(frame.image.extent.width, frame.image.extent.height)
        let video = VideoFrame(
            time: point.editedTime,
            sourceTime: TimelineEdits.roundedTime(frame.time),
            owner: point.owner,
            sourceIsHDR: ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: frame.hasHDRTransfer, input: input),
            duration: point.duration
        )
        return DecodedVideo(image: frame.image, fullEdge: fullEdge, video: video)
    }

    private func holdVideo(_ decoded: DecodedVideo, longEdge: Int) throws -> Developed {
        let image = try engine.hold(PreviewMedia.scaled(decoded.image, longEdge: longEdge))
        let shown = max(image.extent.width, image.extent.height)
        return Developed(image: image, scale: min(1, shown / max(shown, decoded.fullEdge)), video: decoded.video)
    }

    /// Maps the middle of the edited clip to source time. If the exact middle falls in a gap, uses the nearest playable segment.
    private static func representativePoint(in timeline: TimelineEdits, sourceDuration: Double)
        -> (editedTime: Double, sourceTime: Double, fallbackSourceTime: Double, duration: Double, owner: UUID?) {
        let segments = timeline.segments(sourceDuration: sourceDuration)
        let duration = segments.last?.end ?? 0
        guard duration > 0 else { return (0, 0, 0, 0, nil) }
        let target = duration * 0.5
        if let segment = TimelineSegment.containing(target, in: segments), !segment.isGap {
            let source = target == segment.end ? segment.sourceEnd : segment.sourceTime(at: target)
            return (target, source, segment.sourceStart, duration,
                    ShotFrameOwner.sectionID(at: target, in: segments, mode: .point))
        }
        if let nearest = segments.filter({ !$0.isGap }).min(by: { lhs, rhs in
            let leftDistance = target < lhs.start ? lhs.start - target : max(0, target - lhs.end)
            let rightDistance = target < rhs.start ? rhs.start - target : max(0, target - rhs.end)
            return leftDistance < rightDistance
        }) {
            let middle = (nearest.start + nearest.end) * 0.5
            return (middle, nearest.sourceTime(at: middle), nearest.sourceStart, duration, nearest.sectionID)
        }
        return (0, 0, 0, duration, nil)
    }

    private func render(_ developed: Developed, with grade: Grade, includeText: Bool = true) -> CIImage {
        engine.render(
            developed.image,
            with: grade,
            at: developed.video?.time,
            includeText: includeText,
            sourceScale: developed.scale,
            pictureOwner: developed.video?.owner,
            sourceTime: developed.video?.sourceTime,
            sourceIsHDR: developed.video?.sourceIsHDR ?? false,
            clipDuration: developed.video?.duration
        )
    }

    // MARK: Auto

    private static func resolved(_ grade: Grade, _ photo: URL) -> Grade {
        var grade = grade
        grade.input = grade.input.supported(for: photo)
        grade.autoMode = mode(grade, photo)
        if !GradeEngine.isVideo(photo) { grade.technicalLook = nil }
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
        let prepared = try await engine.preparedGrade(for: photo, with: grade)
        // Cache the export's own clip/still analysis so redraws and exports reuse it without repeating it.
        if let adjustment = prepared.autoAdjustment, prepared.autoMode != .off {
            let resolved = Self.resolved(grade, photo)
            let key = Key(photo, grade)
            store.withLockUnchecked { $0.measured[key] = Measured(adjustment: adjustment, grade: resolved) }
        }
        return prepared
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

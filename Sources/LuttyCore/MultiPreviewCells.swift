import CoreGraphics
import CoreImage
import Foundation

/// The Multi preview's cells (plan 56): the render recipe they share with the viewer, and the small rules for
/// transport time, audio routing and frame caching that the app's cell players follow.
///
/// A cell renders a file's committed grade through `ViewerRenderFrame`, the viewer's own recipe at zoom 1, which
/// the parity tests compare with `ProductionExport.render`. Its picture then goes through the viewer's SDR output
/// (`ViewerSurface.legacy.output`) into an 8-bit sRGB image, so a cell shows what the Single viewer shows on an
/// SDR surface, at the cell's size.
public enum MultiPreviewCell {
    /// How far before its end a clip holds when the transport passes it, as the viewer's own seeks do.
    public static let holdMargin = 0.005
    /// While a cell plays, a larger source is reduced to at least this long edge before grading.
    public static let playbackMinimumLongEdge: CGFloat = 960

    /// The time a cell shows for a transport time: the same time from its start. A clip shorter than the
    /// transport holds its last frame.
    public static func time(forTransport seconds: Double, duration: Double) -> Double {
        guard duration.isFinite, duration > 0 else { return 0 }
        let value = seconds.isFinite ? seconds : 0
        return min(max(0, value), max(0, duration - holdMargin))
    }

    /// Whether a cell has anything left to play forward from a transport time. A clip the transport has passed
    /// holds its last frame instead.
    public static func playsForward(fromTransport seconds: Double, duration: Double) -> Bool {
        guard duration.isFinite, duration > 0, seconds.isFinite else { return false }
        return seconds < duration - holdMargin
    }

    /// How a cell follows the tray's transport.
    public enum Transport: Equatable, Sendable {
        case paused
        /// The cell's own player plays at this rate.
        case native(Float)
        /// The cell stays paused and seeks to the transport's time as it moves: reverse play, and fast rates the
        /// clip cannot play natively. Keeps clips of different lengths in step, holding each one's last frame.
        case follow
    }

    public static func transport(playing: Bool, rate: Double,
                                 capabilities: PlaybackTransport.Capabilities) -> Transport {
        guard playing, rate.isFinite, rate != 0 else { return .paused }
        if case .native(let native) = PlaybackTransport.choose(rate: rate, capabilities: capabilities), native > 0 {
            return .native(native)
        }
        return .follow
    }

    /// The pixel size a cell renders at: its size in points times the backing scale, snapped down to whole steps
    /// so small layout changes reuse rendered frames, and limited to `maxLongEdge`.
    public static func renderSize(points: CGSize, scale: CGFloat, step: CGFloat = 8,
                                  maxLongEdge: CGFloat = 2048) -> CGSize {
        let scale = scale.isFinite && scale > 0 ? scale : 1
        var width = points.width.isFinite ? max(0, points.width * scale) : 0
        var height = points.height.isFinite ? max(0, points.height * scale) : 0
        let longEdge = max(width, height)
        if longEdge > maxLongEdge {
            width *= maxLongEdge / longEdge
            height *= maxLongEdge / longEdge
        }
        let step = max(1, step)
        func snap(_ value: CGFloat) -> CGFloat { value < step ? value.rounded(.down) : (value / step).rounded(.down) * step }
        return CGSize(width: snap(width), height: snap(height))
    }

    /// The grade the viewer uses inside a removed timeline section: black, with the framing and text kept.
    public static func gapGrade(_ grade: Grade) -> Grade {
        var result = Grade()
        result.crop = grade.crop
        result.cropRectangle = grade.cropRectangle
        result.customCropRatio = grade.customCropRatio
        result.geometry = grade.geometry
        result.textOverlays = grade.textOverlays
        result.textTokenContext = grade.textTokenContext
        return result
    }

    /// A playing cell grades a reduced copy of a large source, as the viewer does with a RAW preview: the copy
    /// keeps at least twice the cell's long edge (and `playbackMinimumLongEdge`), and `sourceScale` tells the
    /// engine how far it was reduced. A paused cell always grades the full decoded frame.
    public static func playbackSource(_ image: CIImage, renderSize: CGSize,
                                      sourceScale: CGFloat = 1) -> (image: CIImage, sourceScale: CGFloat) {
        let extent = image.extent
        let longEdge = max(extent.width, extent.height)
        guard !extent.isInfinite, !extent.isEmpty, longEdge.isFinite else { return (image, sourceScale) }
        let target = max(playbackMinimumLongEdge, 2 * max(renderSize.width, renderSize.height))
        guard longEdge > target * 1.05 else { return (image, sourceScale) }
        let scale = target / longEdge
        let size = CGSize(width: max(1, (extent.width * scale).rounded()), height: max(1, (extent.height * scale).rounded()))
        let scaleX = size.width / extent.width
        let scaleY = size.height / extent.height
        let reduced = PreviewMedia.downscale(image, scaleX: scaleX, scaleY: scaleY, targetSize: size)
            .transformed(by: CGAffineTransform(translationX: (extent.minX * scaleX).rounded(),
                                               y: (extent.minY * scaleY).rounded()))
        return (reduced, sourceScale * scale)
    }

    /// One cell frame to render.
    public struct Request: Sendable {
        /// The decoded frame: a video frame placed by `VideoFrameGeometry`, or a still as the viewer decodes it.
        public var source: CIImage
        /// The prepared committed grade (`GradeEngine.preparedGrade`). For a still, its input is the one the
        /// still was developed for and it has no technical look, as in the viewer.
        public var grade: Grade
        /// Edited timeline time for a video frame; nil for a still.
        public var time: Double?
        /// The cell in pixels.
        public var size: CGSize
        /// The source's size relative to the full-resolution file.
        public var sourceScale: CGFloat
        /// The frame is inside a removed section: black with the framing and text kept.
        public var isGap: Bool
        /// Paused frames grade the whole source and reduce it with Lanczos, exactly as the paused viewer does.
        /// Playing frames grade a reduced source (`playbackSource`).
        public var highQuality: Bool
        public var viewing: ViewingTransform
        /// When set (Profile Grid mode), crops and fills the cell to this aspect instead of letterboxing.
        public var profileGridAspect: ProfileGridAspect?
        /// Profile Grid crop offset (`-1...1`, `0` = centred) applied when `profileGridAspect` is set.
        public var profileGridOffset: Double
        /// True when the decoded video frame carries HDR highlights (`HDRTransform.working`).
        public var sourceIsHDR: Bool

        public init(source: CIImage, grade: Grade, time: Double?, size: CGSize, sourceScale: CGFloat = 1,
                    isGap: Bool = false, highQuality: Bool = true, viewing: ViewingTransform = .standard,
                    profileGridAspect: ProfileGridAspect? = nil, profileGridOffset: Double = 0,
                    sourceIsHDR: Bool = false) {
            self.source = source
            self.grade = grade
            self.time = time
            self.size = size
            self.sourceScale = sourceScale
            self.isGap = isGap
            self.highQuality = highQuality
            self.viewing = viewing
            self.profileGridAspect = profileGridAspect
            self.profileGridOffset = profileGridOffset
            self.sourceIsHDR = sourceIsHDR
        }
    }

    /// The cell's picture in the working space, fitted into `request.size` with a black letterbox and ready for
    /// an sRGB destination.
    public static func image(for request: Request, using engine: GradeEngine) -> CIImage {
        var grade = request.isGap ? gapGrade(request.grade) : request.grade
        grade.textOverlays = grade.textOverlays.filter { $0.isVisible(at: request.time) }
        var source = request.source
        var sourceScale = request.sourceScale
        if !request.highQuality, !request.isGap {
            (source, sourceScale) = playbackSource(source, renderSize: request.size, sourceScale: sourceScale)
        }
        let sourceIsHDR = !request.isGap && request.sourceIsHDR
        let display: CIImage
        if let gridAspect = request.profileGridAspect {
            let graded = engine.render(source, with: grade, at: request.time, sourceScale: sourceScale,
                                       sourceIsHDR: sourceIsHDR)
            let extent = graded.extent
            let bounds = CGRect(origin: .zero, size: request.size)
            if !extent.isInfinite, extent.width > 0, extent.height > 0,
               bounds.width >= 1, bounds.height >= 1 {
                let norm = ReelCover.gridCropRect(in: extent.size, aspect: gridAspect, offset: request.profileGridOffset)
                let cropRect = CGRect(
                    x: extent.minX + norm.minX * extent.width,
                    y: extent.minY + norm.minY * extent.height,
                    width: max(1, norm.width * extent.width),
                    height: max(1, norm.height * extent.height)
                )
                let cropped = graded.cropped(to: cropRect)
                    .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))
                let scaleX = bounds.width / cropped.extent.width
                let scaleY = bounds.height / cropped.extent.height
                let scale = max(scaleX, scaleY)
                let tx = (bounds.width - cropped.extent.width * scale) / 2
                let ty = (bounds.height - cropped.extent.height * scale) / 2
                let clamped = cropped.clampedToExtent()
                let scaled: CIImage
                if scale < 1 && request.highQuality {
                    scaled = clamped.applyingFilter("CILanczosScaleTransform", parameters: [
                        "inputScale": Double(scale),
                        "inputAspectRatio": 1.0,
                    ]).transformed(by: CGAffineTransform(translationX: tx, y: ty))
                } else {
                    scaled = clamped.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty))
                }
                display = scaled.cropped(to: bounds)
            } else {
                display = CIImage(color: .black).cropped(to: bounds)
            }
        } else {
            let frame = ViewerRenderFrame(source: source, grade: grade, time: request.time,
                                          bounds: CGRect(origin: .zero, size: request.size), zoom: 1, pan: .zero,
                                          usesLanczos: request.highQuality, exportPlan: nil, sourceScale: sourceScale,
                                          sourceIsHDR: sourceIsHDR)
            display = frame.image(using: engine)
        }
        return ViewerSurface.legacy.output(display, sourceIsHDR: sourceIsHDR, exportPlan: nil, headroom: 1,
                                           viewing: request.viewing).image
    }

    /// Renders the cell's picture to an 8-bit sRGB image, or nil for an empty size.
    public static func cgImage(for request: Request, using engine: GradeEngine) -> CGImage? {
        guard request.size.width >= 1, request.size.height >= 1 else { return nil }
        return engine.context.createCGImage(image(for: request, using: engine),
                                            from: CGRect(origin: .zero, size: request.size),
                                            format: .RGBA8, colorSpace: ViewerSurface.legacy.colorSpace)
    }
}

/// Identifies one rendered cell frame: the file, its grade's fingerprint, the frame time and the cell size.
public struct MultiPreviewFrameKey: Hashable, Sendable {
    public let file: URL
    public let fingerprint: Data
    /// The frame time in 1/10,000 s, or nil for a still.
    public let time: Int64?
    public let width: Int
    public let height: Int

    public init(file: URL, fingerprint: Data, time: Double?, size: CGSize) {
        self.file = file
        self.fingerprint = fingerprint
        self.time = time.flatMap { $0.isFinite ? Int64(($0 * 10_000).rounded()) : nil }
        width = Int(size.width.rounded())
        height = Int(size.height.rounded())
    }
}

/// A small least-recently-used cache of rendered cell frames.
public struct MultiPreviewFrameCache<Value> {
    public let capacity: Int
    private var entries: [MultiPreviewFrameKey: Value] = [:]
    private var order: [MultiPreviewFrameKey] = []

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { entries.count }

    /// The cached frame, which becomes the most recently used.
    public mutating func value(for key: MultiPreviewFrameKey) -> Value? {
        guard let value = entries[key] else { return nil }
        if let index = order.firstIndex(of: key) { order.remove(at: index) }
        order.append(key)
        return value
    }

    public mutating func insert(_ value: Value, for key: MultiPreviewFrameKey) {
        if entries.updateValue(value, forKey: key) != nil, let index = order.firstIndex(of: key) {
            order.remove(at: index)
        }
        order.append(key)
        while order.count > capacity {
            entries[order.removeFirst()] = nil
        }
    }

    public mutating func removeAll() {
        entries.removeAll()
        order.removeAll()
    }
}

extension MultiPreviewFrameCache: Sendable where Value: Sendable {}

/// Which cells the Multi preview plays aloud. By default audio follows the current file. A cell's speaker solos
/// it; Option-click mixes it in or out. This is view state for the session, never saved or recorded.
public struct MultiPreviewAudio: Equatable, Sendable {
    public enum Routing: Equatable, Sendable {
        case followsCurrent
        /// These files, which may be none.
        case files(Set<URL>)
    }

    public private(set) var routing: Routing = .followsCurrent

    public init() {}

    public var followsCurrent: Bool { routing == .followsCurrent }

    /// The files heard now.
    public func audible(current: URL?) -> Set<URL> {
        switch routing {
        case .followsCurrent: current.map { [$0] } ?? []
        case .files(let files): files
        }
    }

    /// True when the user chose this cell's audio, rather than it following the current file.
    public func isChosen(_ file: URL) -> Bool {
        if case .files(let files) = routing { return files.contains(file) }
        return false
    }

    /// Click: hear only this file. Clicking the file already soloed returns to following the current file.
    public mutating func solo(_ file: URL) {
        routing = routing == .files([file]) ? .followsCurrent : .files([file])
    }

    /// Option-click: add this file to what is heard, or take it out.
    public mutating func mix(_ file: URL, current: URL?) {
        var files = audible(current: current)
        if files.contains(file) { files.remove(file) } else { files.insert(file) }
        routing = .files(files)
    }

    /// Forgets files that left the page. When none of the chosen files remain, audio follows the current file.
    public mutating func keep(_ shown: Set<URL>) {
        guard case .files(let files) = routing, !files.isEmpty else { return }
        let kept = files.intersection(shown)
        routing = kept.isEmpty ? .followsCurrent : .files(kept)
    }

    /// Whether the workspace's own player, which plays the current file with its audio edits, is heard.
    public func currentIsAudible(current: URL?) -> Bool {
        guard let current else { return false }
        return audible(current: current).contains(current)
    }

    /// Whether a cell's own player is heard. The current file is heard through the workspace's player while the
    /// tray's transport plays it, so its cell stays muted then. Like the viewer, audio plays only at forward rates
    /// up to 3×, and never for a file whose audio is muted or removed.
    public func cellIsAudible(_ file: URL, current: URL?, transportPlaysCurrent: Bool, rate: Double,
                              mutedByEdits: Bool) -> Bool {
        guard !mutedByEdits, rate > 0, rate <= 3, audible(current: current).contains(file) else { return false }
        return !(file == current && transportPlaysCurrent)
    }
}

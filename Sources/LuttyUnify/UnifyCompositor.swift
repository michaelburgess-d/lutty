@preconcurrency import AVFoundation
import CoreImage
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Validates one storyboard's sources and options for a sequence of independently seekable posters.
package struct UnifyPosterRenderer: Sendable {
    private let configuration: UnifyCompositor.Configuration
    private let queue: MediaReaderQueue

    package init(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, engine: GradeEngine) async throws {
        let queue = MediaReaderQueue("unify.poster")
        configuration = try await Self.validate(sources: sources, plan: plan, options: options, engine: engine, on: queue)
        self.queue = queue
    }

    private static func validate(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, engine: GradeEngine,
                                 on queue: isolated MediaReaderQueue) throws -> UnifyCompositor.Configuration {
        try Task.checkCancellation()
        return try .init(sources: sources, plan: plan, options: options, engine: engine)
    }

    package func poster(at seconds: Double, longEdge: CGFloat = 320) async throws -> CGImage? {
        try await poster(at: seconds, longEdge: longEdge, on: queue)
    }

    private func poster(at seconds: Double, longEdge: CGFloat, on queue: isolated MediaReaderQueue) async throws -> CGImage? {
        // Start the decoder at this seek, just as a standalone frame does, even if the preceding request
        // used the same clip. Only validation is shared, so a failed read cannot taint the next poster.
        let compositor = UnifyCompositor(configuration: configuration)
        let image = try await compositor.frame(at: seconds, on: queue)
        return Self.rasterize(image, longEdge: longEdge, engine: configuration.engine)
    }

    /// Cache keys use the same visual options and source revision data as the workspace's cached posters.
    package static func cacheKeys(plan: UnifyPlan, options: UnifyOptions, sourceFingerprints: [Data]) -> [Data] {
        var options = options
        options.title = nil
        options.endCard = nil
        options.audio = .init()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let shared = (try? encoder.encode(options)) ?? Data()
        return plan.segments.map { segment -> Data in
            var normalized = segment
            normalized.index = 0
            normalized.start = 0
            normalized.item = nil
            normalized.shotID = nil
            normalized.backdropItem = nil
            normalized.audio = nil
            var key = (try? encoder.encode(normalized)) ?? Data()
            key += shared
            for item in [segment.item, segment.backdropItem].compactMap({ $0 }) where sourceFingerprints.indices.contains(item) {
                key += sourceFingerprints[item]
            }
            return key
        }
    }

    package static func rasterize(_ image: CIImage, longEdge: CGFloat, engine: GradeEngine) -> CGImage? {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = min(1, longEdge / max(extent.width, extent.height))
        let scaled = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale)))
        let bounds = CGRect(x: 0, y: 0, width: (extent.width * scale).rounded(), height: (extent.height * scale).rounded())
        return engine.context.createCGImage(scaled, from: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }
}

/// Builds canvas frames for a plan. Layers open lazily as segments become visible and are
/// released when they end, so memory stays flat across long reels. Use from one task at a time.
final class UnifyCompositor {
    static let maximumZoom = 1.2

    let plan: UnifyPlan
    let options: UnifyOptions
    let sources: [UnifySource]
    let engine: GradeEngine
    let pictureReplacementSessions: [Int: PictureReplacementSession]
    let canvas: CGRect
    private let recipe: UnifyRecipe
    private var boundary = UnifyTimelineBoundary()
    private var previousTime: Double?
    private var active: [UnifyPlan.Segment] = []
    private var layers: [Int: UnifyLayer] = [:]
    /// The next segment's layer, opening on its own queue while the current one renders.
    private var upcoming: UpcomingLayer?

    private struct UpcomingLayer {
        let index: Int
        let local: Double
        let task: Task<UncheckedBox<any UnifyLayer>, any Error>
    }

    /// Graded photos kept between live runs. nil for exports, posters and stills, which grade every photo afresh.
    var photos: UnifyPhotoCache?

    /// The validated inputs are immutable and can be used by independent frame decoders.
    struct Configuration: Sendable {
        let plan: UnifyPlan
        let options: UnifyOptions
        let sources: [UnifySource]
        let engine: GradeEngine

        init(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, engine: GradeEngine) throws {
            guard plan.width > 0, plan.height > 0, plan.frameCount > 0, !plan.segments.isEmpty else {
                throw LuttyError.message("The reel plan is empty.")
            }
            guard UnifyOptions.frameRates.contains(plan.fps), plan.duration.isFinite,
                  abs(plan.duration - Double(plan.frameCount) / Double(plan.fps)) < 1e-6 else {
                throw LuttyError.message("The reel plan has invalid timing. Plan the reel again.")
            }
            let observe = UnifyTimelineWork.observe
            observe?(.validation)
            for (index, segment) in plan.segments.enumerated() {
                observe?(.validatedSegment)
                guard segment.index == index, segment.start.isFinite, segment.start >= 0,
                      segment.duration.isFinite, segment.duration > 0, segment.end.isFinite,
                      // The audio mixer converts these times and differences to sample positions.
                      segment.end < Double(Int.max) / (UnifyAudioMixer.rate * 2),
                      [segment.sourceStart, segment.sourceDuration].compactMap({ $0 }).allSatisfy({
                          $0.isFinite && $0 >= 0 && $0 < Double(Int.max) / (UnifyAudioMixer.rate * 2)
                      }) else {
                    throw LuttyError.message("The reel plan has an invalid segment. Plan the reel again.")
                }
                if let item = segment.item {
                    guard sources.indices.contains(item), segment.source.map({ $0 == sources[item].url.path }) ?? true else {
                        throw LuttyError.message("The reel plan does not match the sources. Plan the reel again.")
                    }
                } else if segment.kind == .photo || segment.kind == .clip {
                    throw LuttyError.message("The reel plan does not match the sources. Plan the reel again.")
                }
                if let item = segment.backdropItem, !sources.indices.contains(item) {
                    throw LuttyError.message("The reel plan does not match the sources. Plan the reel again.")
                }
            }
            self.plan = plan
            self.options = options
            self.sources = sources
            self.engine = engine
        }
    }

    convenience init(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, engine: GradeEngine,
                     pictureReplacementSessions: [Int: PictureReplacementSession] = [:]) throws {
        try self.init(configuration: Configuration(sources: sources, plan: plan, options: options, engine: engine),
                      pictureReplacementSessions: pictureReplacementSessions)
    }

    init(configuration: Configuration, pictureReplacementSessions: [Int: PictureReplacementSession] = [:]) {
        plan = configuration.plan
        options = configuration.options
        sources = configuration.sources
        engine = configuration.engine
        self.pictureReplacementSessions = pictureReplacementSessions
        canvas = CGRect(x: 0, y: 0, width: plan.width, height: plan.height)
        recipe = options.recipe
    }

    static func openPictureReplacementSessions(for sources: [UnifySource]) async throws -> [Int: PictureReplacementSession] {
        var sessions: [Int: PictureReplacementSession] = [:], ok = false
        defer { if !ok { sessions.values.forEach { $0.close() } } }
        for (i, s) in sources.enumerated() where GradeEngine.isVideo(s.url) {
            if let session = try await PictureReplacementRenderer.openForExport(of: s.grade, clipURL: s.url) { sessions[i] = session }
        }
        ok = true; return sessions
    }

    /// Compose a single seek using a fresh compositor, with the same clamping as the preview still.
    func frame(at seconds: Double, on queue: isolated MediaReaderQueue) async throws -> CIImage {
        try Task.checkCancellation()
        let time = min(max(0, seconds), max(0, plan.duration - 1 / Double(plan.fps)))
        try await prepare(at: time, on: queue)
        try Task.checkCancellation()
        let image = try image(at: time)
        try Task.checkCancellation()
        return image
    }

    /// Open the layers visible at `time` and release the others.
    func prepare(at time: Double, on queue: isolated MediaReaderQueue) async throws {
        active = plan.activeSegments(at: time, cursor: &boundary, previousTime: previousTime)
        previousTime = max(0, time)
        let visible = Set(active.map(\.index))
        layers = layers.filter { visible.contains($0.key) }
        for segment in active where layers[segment.index] == nil {
            try Task.checkCancellation()
            let local = max(0, time - segment.start)
            if let upcoming, upcoming.index == segment.index, upcoming.local == local {
                let task = upcoming.task
                layers[segment.index] = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }.value
                self.upcoming = nil
            } else {
                layers[segment.index] = try await makeLayer(segment, local: local, on: queue)
            }
        }
    }

    /// Start opening the segment after the visible one, for a render that calls `prepare` for every frame in order.
    /// `prepare` takes the layer, or throws the error from opening it, at that segment's first frame. Call
    /// `stopOpening(on:)` before letting go of the compositor.
    func openNextLayer(on queue: isolated MediaReaderQueue) async {
        guard active.count == 1, let current = active.first, plan.hasOrderedBoundaries else { return }
        let index = current.index + 1
        if let upcoming {
            guard upcoming.index < index else { return }
            await stopOpening(on: queue)
        }
        guard plan.segments.indices.contains(index), let local = firstLocalTime(of: plan.segments[index]) else { return }
        let segment = plan.segments[index]
        let compositor = UncheckedBox(self)
        upcoming = UpcomingLayer(index: index, local: local, task: Task {
            try await Self.openLayer(segment, local: local, of: compositor, on: MediaReaderQueue("unify.layer"))
        })
    }

    /// Cancel a layer still being opened, and wait until nothing of it is running.
    func stopOpening(on queue: isolated MediaReaderQueue) async {
        guard let task = upcoming?.task else { return }
        upcoming = nil
        task.cancel()
        _ = await task.result
    }

    /// Opening a layer only reads the compositor's constants, so it can run beside a render.
    private static func openLayer(_ segment: UnifyPlan.Segment, local: Double, of compositor: UncheckedBox<UnifyCompositor>,
                                  on queue: isolated MediaReaderQueue) async throws -> UncheckedBox<any UnifyLayer> {
        UncheckedBox(try await compositor.value.makeLayer(segment, local: local, on: queue))
    }

    /// Seconds into the segment at the first frame that shows it, or nil if none does. The comparison matches
    /// `UnifyPlan.activeSegments`.
    private func firstLocalTime(of segment: UnifyPlan.Segment) -> Double? {
        let fps = Double(plan.fps)
        var frame = max(0, Int(segment.start * fps) - 1)
        while Double(frame) / fps + 1e-9 < segment.start { frame += 1 }
        return frame < plan.frameCount ? max(0, Double(frame) / fps - segment.start) : nil
    }

    /// Grade a photo into `photos` ahead of the live run that will show it.
    func warmPhoto(_ segment: UnifyPlan.Segment, on queue: isolated MediaReaderQueue) async throws {
        _ = try await PhotoLayer(segment, compositor: self, on: queue)
    }

    func removeLayers() {
        layers.removeAll()
    }

    /// The finished canvas at `time`. Call `prepare(at:)` first.
    func image(at time: Double) throws -> CIImage {
        let black = CIImage(color: .black).cropped(to: canvas)
        guard let incoming = active.last else { return black }
        var frame: CIImage
        if active.count == 2, incoming.transition.overlaps, incoming.transitionSeconds > 0 {
            let outgoing = try segmentImage(active[0], at: time)
            let arriving = try segmentImage(incoming, at: time)
            let progress = min(1, max(0, (time - incoming.start) / incoming.transitionSeconds))
            if incoming.transition == .slide {
                let eased = progress * progress * (3 - 2 * progress)
                frame = arriving.transformed(by: CGAffineTransform(translationX: (1 - eased) * canvas.width, y: 0))
                    .composited(over: outgoing.transformed(by: CGAffineTransform(translationX: -eased * canvas.width, y: 0)))
            } else {
                frame = Self.faded(arriving, alpha: progress).composited(over: outgoing)
            }
        } else {
            frame = try segmentImage(incoming, at: time)
        }
        let local = time - incoming.start
        if incoming.transition == .flash, incoming.index > 0, incoming.transitionSeconds > 0,
           local < incoming.transitionSeconds {
            let decay = 1 - local / incoming.transitionSeconds
            frame = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.85 * decay * decay)).cropped(to: canvas)
                .composited(over: frame)
        }
        if plan.letterbox {
            let bar = max(0, ((canvas.height - canvas.width / 2.39) / 2).rounded())
            if bar > 0 {
                let bars = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: canvas.width, height: bar))
                    .composited(over: CIImage(color: .black)
                        .cropped(to: CGRect(x: 0, y: canvas.height - bar, width: canvas.width, height: bar)))
                frame = bars.composited(over: frame)
            }
        }
        return frame.composited(over: black).cropped(to: canvas)
    }

    private func segmentImage(_ segment: UnifyPlan.Segment, at time: Double) throws -> CIImage {
        guard let layer = layers[segment.index] else { return CIImage(color: .black).cropped(to: canvas) }
        let local = min(max(0, time - segment.start), segment.duration)
        var level = 1.0
        if segment.fadeIn > 0 { level = min(level, local / segment.fadeIn) }
        if segment.fadeOut > 0 { level = min(level, (segment.duration - local) / segment.fadeOut) }
        let image = try layer.image(at: local).composited(over: CIImage(color: .black)).cropped(to: canvas)
        return level >= 1 ? image : Self.darkened(image, by: max(0, level))
    }

    // MARK: Layers

    private func makeLayer(_ segment: UnifyPlan.Segment, local: Double, on queue: isolated MediaReaderQueue)
        async throws -> UnifyLayer {
        switch segment.kind {
        case .title, .end:
            return try await CardLayer(segment, compositor: self, on: queue)
        case .photo:
            return try await PhotoLayer(segment, compositor: self, on: queue)
        case .clip:
            return try await ClipLayer(segment, local: local, compositor: self, on: queue)
        }
    }

    func grades(for segment: UnifyPlan.Segment, on queue: isolated MediaReaderQueue)
        async throws -> (after: Grade, before: Grade?) {
        guard let index = segment.item else { return (Grade(), nil) }
        let source = sources[index]
        var after = try await engine.preparedGrade(for: source.url, with: source.grade.unify(segment))
        if let session = pictureReplacementSessions[index] { after.pictureReplacementSession = session }
        let before = segment.comparison == nil ? nil
            : try await engine.preparedGrade(for: source.url, with: source.grade.unifyBefore)
        return (after, before)
    }

    // MARK: Geometry

    /// Destination rectangle on the canvas and the base source region shown at zoom 1.
    func layout(for size: CGSize) -> (destination: CGRect, region: CGRect) {
        let picture = CGRect(origin: .zero, size: size)
        guard size.width > 0, size.height > 0 else { return (canvas, picture) }
        if options.framing == .fill {
            let aspect = canvas.width / canvas.height
            let width = min(size.width, size.height * aspect)
            let height = width / aspect
            return (canvas, CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height))
        }
        let scale = min(canvas.width / size.width, canvas.height / size.height)
        let width = (size.width * scale).rounded()
        let height = (size.height * scale).rounded()
        return (CGRect(x: ((canvas.width - width) / 2).rounded(), y: ((canvas.height - height) / 2).rounded(),
                       width: width, height: height), picture)
    }

    /// Place a picture (origin at zero) on the canvas with optional zoom and pan, never revealing its edges.
    func place(_ picture: CIImage, zoom: Double = 1, x: Double = 0, y: Double = 0) -> CIImage {
        let extent = picture.extent
        let (destination, region) = layout(for: extent.size)
        let zoom = max(1, zoom)
        let window = CGSize(width: region.width / zoom, height: region.height / zoom)
        let slackX = (region.width - window.width) / 2
        let slackY = (region.height - window.height) / 2
        let centerX = min(max(region.midX + x * slackX, window.width / 2), extent.width - window.width / 2)
        let centerY = min(max(region.midY + y * slackY, window.height / 2), extent.height - window.height / 2)
        let scale = destination.width / window.width
        let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: destination.height / window.height,
                                          tx: destination.minX - (centerX - window.width / 2) * scale,
                                          ty: destination.minY - (centerY - window.height / 2) * (destination.height / window.height))
        // Clamp first so resampling at the picture's border never blends in transparent pixels.
        return picture.clampedToExtent().transformed(by: transform).cropped(to: destination)
    }

    /// A small, blurred, darkened copy that covers the canvas once scaled by `backdropScale`.
    func backdropSource(_ picture: CIImage, dim: Double = 0.5) -> CIImage {
        let small = CGRect(x: 0, y: 0, width: (canvas.width / backdropScale).rounded(.up),
                           height: (canvas.height / backdropScale).rounded(.up))
        let extent = picture.extent
        guard extent.width > 0, extent.height > 0 else { return CIImage(color: .black).cropped(to: small) }
        let scale = max(small.width / extent.width, small.height / extent.height)
        let covered = picture.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: (small.width - extent.width * scale) / 2,
                                             y: (small.height - extent.height * scale) / 2)))
        let blurred = covered.clampedToExtent()
            .applyingGaussianBlur(sigma: Double(small.width) * 0.035).cropped(to: small)
        return Self.darkened(blurred, by: dim)
    }

    var backdropScale: CGFloat { 8 }

    func backdrop(from small: CIImage) -> CIImage {
        small.clampedToExtent().transformed(by: CGAffineTransform(scaleX: backdropScale, y: backdropScale)).cropped(to: canvas)
    }

    /// Frame a graded picture per the framing option, including the blurred fill.
    func framed(_ picture: CIImage, backdrop: CIImage?, zoom: Double = 1, x: Double = 0, y: Double = 0) -> CIImage {
        let placed = place(picture, zoom: zoom, x: x, y: y)
        guard options.framing == .blurFill else { return placed }
        let fill = backdrop ?? self.backdrop(from: backdropSource(picture))
        return placed.composited(over: fill)
    }

    /// Subtle dark rounded scrim opacity behind Before / After labels (UX-292).
    static let labelScrimAlpha: CGFloat = 0.55

    /// Ensures short shots still hold the original "Before" state for at least `UnifyPlan.Comparison.shortBeforeHold`
    /// after the incoming transition finishes whenever the segment has room (clamped cleanly below 0.8 s).
    func effectiveComparison(for segment: UnifyPlan.Segment) -> UnifyPlan.Comparison? {
        guard var comparison = segment.comparison else { return nil }
        let span = plan.clearSpan(of: segment.index)
        let visible = span.upperBound - span.lowerBound
        guard visible > 0 else { return comparison }
        let maxReveal = visible * 0.7
        let minimumHold = segment.duration >= UnifyPlan.Comparison.shortShotThreshold
            && maxReveal > UnifyPlan.Comparison.shortBeforeHold + 1e-3
            ? UnifyPlan.Comparison.shortBeforeHold
            : min(UnifyPlan.Comparison.shortBeforeHold, visible * 0.4)
        let floorEnd = span.lowerBound + minimumHold
        if comparison.beforeEnd < floorEnd {
            comparison.beforeEnd = floorEnd
            let maxWipeEnd = span.lowerBound + maxReveal
            if comparison.wipeEnd <= comparison.beforeEnd {
                comparison.wipeEnd = max(comparison.beforeEnd, maxWipeEnd)
            } else {
                comparison.wipeEnd = min(comparison.wipeEnd, maxWipeEnd)
            }
        }
        return comparison
    }

    /// Wipe from "before" (right) to "after" (left) with a light divider at the edge.
    func comparison(before: CIImage, after: CIImage, segment: UnifyPlan.Segment, local: Double) -> CIImage {
        guard let comparison = effectiveComparison(for: segment) else { return after }
        let progress = comparison.wipe(at: local)
        let after = labels.after.composited(over: after)
        let before = labels.before.composited(over: before)
        if progress <= 0 { return before.cropped(to: canvas) }
        if progress >= 1 { return after.cropped(to: canvas) }
        let edge = (canvas.width * progress).rounded()
        var result = after.cropped(to: CGRect(x: 0, y: 0, width: edge, height: canvas.height))
            .composited(over: before.cropped(to: canvas))
        let line = max(2, (canvas.width / 640).rounded())
        result = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.85))
            .cropped(to: CGRect(x: edge - line / 2, y: 0, width: line, height: canvas.height))
            .composited(over: result)
        return result.cropped(to: canvas)
    }

    private lazy var labels: (before: CIImage, after: CIImage) = {
        func label(_ text: String, left: Bool) -> CIImage {
            let overlay = comparisonLabel(text, left: left)
            let rendered = textLayer([overlay])
            guard let backing = labelBacking(for: overlay) else { return rendered }
            return rendered.composited(over: backing)
        }
        return (label("BEFORE", left: false), label("AFTER", left: true))
    }()

    /// The Before / After label text: white, medium weight, about 3.4% of the short edge, near the top corner on its
    /// side. "After" sits on the left, where the wipe reveals the finished grade first.
    func comparisonLabel(_ text: String, left: Bool) -> TextOverlay {
        var overlay = TextOverlay(kind: .text)
        overlay.content = text
        overlay.fontName = "HelveticaNeue-Medium"
        overlay.fontScale = 0.034
        overlay.position = CGPoint(x: 0.5, y: plan.letterbox ? 0.83 : 0.92)
        return anchored(overlay, left: left, margin: 0.035)
    }

    /// The canvas rectangle behind a comparison label: its text box padded by 45% of the text height across and 25%
    /// down, kept inside the canvas.
    func labelRect(for overlay: TextOverlay) -> CGRect? {
        guard let text = overlay.layout(in: canvas)?.rect, text.width > 0, text.height > 0 else { return nil }
        let rect = text.insetBy(dx: -text.height * 0.45, dy: -text.height * 0.25).integral
        let fitted = rect.intersection(canvas)
        return fitted.isEmpty ? nil : fitted
    }

    /// A rounded, translucent dark scrim (`rgba(0, 0, 0, 0.55)`) that keeps a white label legible over bright highlights.
    private func labelBacking(for overlay: TextOverlay) -> CIImage? {
        guard let rect = labelRect(for: overlay),
              let plate = CIFilter(name: "CIRoundedRectangleGenerator", parameters: [
                  "inputExtent": CIVector(cgRect: rect), "inputRadius": rect.height * 0.3,
                  "inputColor": CIColor(red: 0, green: 0, blue: 0, alpha: Self.labelScrimAlpha),
              ])?.outputImage else { return nil }
        return plate.cropped(to: rect)
    }

    // MARK: Text

    func textLayer(_ overlays: [TextOverlay]) -> CIImage {
        engine.compositeText(over: CIImage(color: .clear).cropped(to: canvas), overlays: overlays, layoutSize: canvas.size)
    }

    /// Move an overlay so its text box sits `margin` (fraction of the width) from the left or right edge.
    func anchored(_ overlay: TextOverlay, left: Bool, margin: Double) -> TextOverlay {
        guard let rect = overlay.layout(in: canvas)?.rect else { return overlay }
        var moved = overlay
        let target = left ? canvas.width * margin + rect.width / 2 : canvas.width * (1 - margin) - rect.width / 2
        moved.position.x = target / canvas.width
        return moved
    }

    func caption(for segment: UnifyPlan.Segment) -> CIImage? {
        guard let text = segment.caption, !text.isEmpty else { return nil }
        var overlay = TextOverlay(kind: .text)
        overlay.content = text
        overlay.fontName = recipe.subtitleFont
        overlay.fontScale = 0.03
        overlay.opacity = 0.85
        overlay.position = CGPoint(x: 0.5, y: plan.letterbox ? 0.17 : 0.07)
        return textLayer([anchored(overlay, left: true, margin: 0.04)])
    }

    func cardText(_ card: UnifyCard) -> CIImage {
        var title = TextOverlay(kind: .text)
        title.content = card.title
        title.fontName = recipe.titleFont
        title.fontScale = 0.085
        let subtitleText = card.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        title.position = CGPoint(x: 0.5, y: subtitleText.isEmpty ? 0.5 : 0.54)
        var overlays = [title]
        if !subtitleText.isEmpty {
            var subtitle = TextOverlay(kind: .text)
            subtitle.content = subtitleText
            subtitle.fontName = recipe.subtitleFont
            subtitle.fontScale = 0.038
            subtitle.opacity = 0.85
            subtitle.position = CGPoint(x: 0.5, y: 0.41)
            overlays.append(subtitle)
        }
        return textLayer(overlays)
    }

    // MARK: Pixels

    static func faded(_ image: CIImage, alpha: Double) -> CIImage {
        let value = CGFloat(min(1, max(0, alpha)))
        guard value < 1 else { return image }
        // Core Image applies the matrix to unpremultiplied colour, so only alpha is scaled.
        return image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: value)])
    }

    static func darkened(_ image: CIImage, by level: Double) -> CIImage {
        let value = CGFloat(min(1, max(0, level)))
        return image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: value, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: value, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: value, w: 0),
        ])
    }

    /// Open a still the way the editor and exporter do, honouring the grade's RAW lens correction.
    func openStill(_ source: UnifySource, preview: Bool = false) throws -> CIImage {
        // A RAW set to Lutty's scene rendering develops as linear light, which the grade's scene curve expects.
        try engine.openStill(source.url, preview: preview, lensCorrection: source.grade.geometry.rawLensCorrection,
                             input: source.grade.input.supported(for: source.url))
    }

    /// Render once to a bitmap so per-frame work is only a transform and a composite.
    func rasterize(_ image: CIImage) throws -> CIImage {
        let extent = image.extent.integral
        guard extent.width > 0, extent.height > 0, !extent.isInfinite,
              let raster = engine.context.createCGImage(image, from: extent, format: .RGBA8, colorSpace: GradeEngine.rec709) else {
            throw LuttyError.message("Could not prepare a picture for the video.")
        }
        return CIImage(cgImage: raster, options: [.colorSpace: GradeEngine.rec709])
    }

    /// Downscale a graded picture to the resolution its largest on-canvas size needs.
    func scaledForCanvas(_ image: CIImage) -> CIImage {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return image }
        let fit = options.framing == .fill
            ? max(canvas.width / extent.width, canvas.height / extent.height)
            : min(canvas.width / extent.width, canvas.height / extent.height)
        let longEdge = max(canvas.width, canvas.height) * 2
        let scale = min(1, fit * Self.maximumZoom, longEdge / max(extent.width, extent.height))
        let origin = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        guard scale < 0.999 else { return origin }
        // Lanczos reads past the border; clamp so the edge rows keep full opacity, as production export does.
        let size = CGRect(x: 0, y: 0, width: (extent.width * scale).rounded(.down), height: (extent.height * scale).rounded(.down))
        return origin.clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
            .cropped(to: size)
    }

    func neededLongEdge(for size: CGSize) -> CGFloat {
        let fit = options.framing == .fill
            ? max(canvas.width / size.width, canvas.height / size.height)
            : min(canvas.width / size.width, canvas.height / size.height)
        return max(size.width, size.height) * min(1, fit * Self.maximumZoom)
    }
}

protocol UnifyLayer: AnyObject {
    /// Canvas-sized picture at `local` seconds into the segment.
    func image(at local: Double) throws -> CIImage
}

private final class PhotoLayer: UnifyLayer {
    private let segment: UnifyPlan.Segment
    private unowned let compositor: UnifyCompositor
    private let after: CIImage
    private let before: CIImage?
    private let afterFill: CIImage?
    private let beforeFill: CIImage?
    private let caption: CIImage?

    init(_ segment: UnifyPlan.Segment, compositor: UnifyCompositor, on queue: isolated MediaReaderQueue) async throws {
        guard let index = segment.item else { throw LuttyError.message("A photo segment has no source.") }
        self.segment = segment
        self.compositor = compositor
        caption = compositor.caption(for: segment)
        let key = compositor.photos?.key(for: segment, item: index, in: compositor)
        if let key, let known = compositor.photos?.picture(for: key) {
            (after, afterFill) = (known.after, known.afterFill)
            (before, beforeFill) = (known.before, known.beforeFill)
            return
        }
        let source = compositor.sources[index]
        let (afterGrade, beforeGrade) = try await compositor.grades(for: segment, on: queue)
        let engine = compositor.engine
        let full: CIImage
        if source.url.pathExtension.lowercased() == "arw" {
            // The developed RAW preview is enough unless the canvas needs more than its long edge.
            let preview = try compositor.openStill(source, preview: true)
            full = compositor.neededLongEdge(for: preview.extent.size) >= GradeEngine.rawPreviewLongEdge - 1
                ? try compositor.openStill(source) : preview
        } else {
            full = try compositor.openStill(source)
        }
        func prepare(_ grade: Grade) throws -> (CIImage, CIImage?) {
            try autoreleasepool {
                let raster = try compositor.rasterize(compositor.scaledForCanvas(engine.render(full, with: grade)))
                let fill = compositor.options.framing == .blurFill
                    ? try compositor.rasterize(compositor.backdropSource(raster)) : nil
                return (raster, fill)
            }
        }
        (after, afterFill) = try prepare(afterGrade)
        if let beforeGrade { (before, beforeFill) = try prepare(beforeGrade) } else { (before, beforeFill) = (nil, nil) }
        if let key {
            compositor.photos?.insert(.init(after: after, afterFill: afterFill, before: before, beforeFill: beforeFill), for: key)
        }
    }

    func image(at local: Double) throws -> CIImage {
        let state = segment.motion?.state(at: local, duration: segment.duration) ?? (zoom: 1, x: 0, y: 0)
        func frame(_ picture: CIImage, _ fill: CIImage?) -> CIImage {
            compositor.framed(picture, backdrop: fill.map(compositor.backdrop(from:)), zoom: state.zoom, x: state.x, y: state.y)
        }
        var result = frame(after, afterFill)
        if let before {
            result = compositor.comparison(before: frame(before, beforeFill), after: result, segment: segment, local: local)
        }
        return caption.map { $0.composited(over: result) } ?? result
    }
}

private final class ClipLayer: UnifyLayer {
    private let segment: UnifyPlan.Segment
    private unowned let compositor: UnifyCompositor
    private let clip: UnifyClip
    private let after: Grade
    private let before: Grade?
    private var reader: UnifyPictureReader?
    private let caption: CIImage?
    private let sourceStart: Double
    private var current: CMSampleBuffer?
    private var following: CMSampleBuffer?

    init(_ segment: UnifyPlan.Segment, local: Double, compositor: UnifyCompositor,
         on queue: isolated MediaReaderQueue) async throws {
        guard let index = segment.item else { throw LuttyError.message("A clip segment has no source.") }
        let source = compositor.sources[index]
        clip = try await UnifyClip(source.url, timeline: source.grade.timeline)
        (after, before) = try await compositor.grades(for: segment, on: queue)
        sourceStart = segment.sourceStart ?? 0
        let sourceEnd = sourceStart + (segment.sourceDuration ?? segment.duration)
        let begin = min(sourceStart + local, max(sourceStart, sourceEnd - 0.05))
        reader = try clip.pictureReader(from: begin, duration: sourceEnd - begin + 0.1, on: queue)
        self.segment = segment
        self.compositor = compositor
        caption = compositor.caption(for: segment)
    }

    private func readPicture() throws -> CMSampleBuffer? {
        let sample = try reader?.next()
        if sample == nil { reader = nil }
        return sample
    }

    func image(at local: Double) throws -> CIImage {
        let time = sourceStart + local
        if current == nil && following == nil { following = try readPicture() }
        // Hold the latest source frame at or before the output time.
        while let next = following, next.presentationTimeStamp.seconds <= time + 1e-6 {
            current = next
            following = try readPicture()
        }
        guard let pixels = (current ?? following)?.imageBuffer else {
            return CIImage(color: .black).cropped(to: compositor.canvas)
        }
        let engine = compositor.engine
        let source = clip.image(pixels, input: after.input, engine: engine)
        let graded = engine.render(source, with: after, at: time)
        try after.pictureReplacementSession?.checkFailure()
        var result = compositor.framed(graded, backdrop: nil)
        if let before {
            let original = compositor.framed(engine.render(source, with: before, at: time, includeText: false), backdrop: nil)
            result = compositor.comparison(before: original, after: result, segment: segment, local: local)
        }
        return caption.map { $0.composited(over: result) } ?? result
    }
}

private final class CardLayer: UnifyLayer {
    private let background: CIImage
    private let text: CIImage

    init(_ segment: UnifyPlan.Segment, compositor: UnifyCompositor, on queue: isolated MediaReaderQueue) async throws {
        let canvas = compositor.canvas
        text = segment.card.map(compositor.cardText) ?? CIImage(color: .clear).cropped(to: canvas)
        var background = CIImage(color: .black).cropped(to: canvas)
        if let item = segment.backdropItem,
           let itemSegment = compositor.plan.segments.first(where: { $0.item == item }) {
            let source = compositor.sources[item]
            let grade = try await compositor.grades(for: itemSegment, on: queue).after
            let engine = compositor.engine
            var picture: CIImage?
            if itemSegment.kind == .clip {
                let clip = try await UnifyClip(source.url, timeline: source.grade.timeline)
                let start = itemSegment.sourceStart ?? 0
                let time = segment.kind == .title ? start : start + (itemSegment.sourceDuration ?? 0) - 0.1
                picture = try clip.frame(at: max(0, time), input: grade.input, engine: engine, on: queue)
                    .map { engine.render($0, with: grade, at: time) }
                try grade.pictureReplacementSession?.checkFailure()
            } else {
                picture = engine.render(try compositor.openStill(source, preview: true), with: grade)
            }
            if let picture {
                background = compositor.backdrop(from: try compositor.rasterize(compositor.backdropSource(picture, dim: 0.42)))
            }
        }
        self.background = background
    }

    func image(at local: Double) throws -> CIImage {
        let reveal = min(1, max(0, (local - 0.15) / 0.8))
        return UnifyCompositor.faded(text, alpha: reveal * reveal * (3 - 2 * reveal)).composited(over: background)
    }
}

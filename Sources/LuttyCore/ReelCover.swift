import CoreGraphics
import CoreImage
import CoreMedia
import Foundation

/// Per-clip Instagram Reel Cover selection and profile-grid crop offset (plan 86).
public struct ReelCover: Equatable, Codable, Sendable {
    /// Edited timeline position in seconds (`>= 0`, finite).
    public var timeSeconds: Double
    /// Optional source timestamp in seconds so upstream timeline cuts keep the chosen frame.
    public var sourceTimeSeconds: Double?
    /// Shift of the profile-grid crop window inside the delivered frame (`-1...1`, `0` = centred).
    public var gridOffset: Double

    public init(timeSeconds: Double, sourceTimeSeconds: Double? = nil, gridOffset: Double = 0) {
        self.timeSeconds = timeSeconds.isFinite ? max(0, timeSeconds) : 0
        self.sourceTimeSeconds = sourceTimeSeconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        self.gridOffset = gridOffset.isFinite ? min(1, max(-1, gridOffset)) : 0
    }

    private enum CodingKeys: String, CodingKey {
        case timeSeconds, sourceTimeSeconds, gridOffset
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawTime = try container.decodeIfPresent(Double.self, forKey: .timeSeconds) ?? 0
        let rawSource = try container.decodeIfPresent(Double.self, forKey: .sourceTimeSeconds)
        let rawOffset = try container.decodeIfPresent(Double.self, forKey: .gridOffset) ?? 0
        self.init(timeSeconds: rawTime, sourceTimeSeconds: rawSource, gridOffset: rawOffset)
    }

    public struct ResolvedTime: Equatable, Sendable {
        public let editedSeconds: Double
        public let sourceSegmentDeleted: Bool
        public let warning: String?

        public init(editedSeconds: Double, sourceSegmentDeleted: Bool, warning: String?) {
            self.editedSeconds = editedSeconds
            self.sourceSegmentDeleted = sourceSegmentDeleted
            self.warning = warning
        }
    }

    private static let deletedSegmentWarning =
        "Reel cover frame fell in a deleted shot; clamped to nearest surviving frame."

    /// Maps the cover frame through `timeline` into a valid edited timestamp.
    public func resolvedTime(in timeline: TimelineEdits, sourceDuration: Double) -> ResolvedTime {
        guard sourceDuration.isFinite, sourceDuration > 0 else {
            return ResolvedTime(editedSeconds: max(0, timeSeconds), sourceSegmentDeleted: false, warning: nil)
        }

        let segments = timeline.segments(sourceDuration: sourceDuration)
        let nonGapSegments = segments.filter { !$0.isGap }
        let editedDuration = segments.last?.end ?? 0
        let safeDuration = editedDuration.isFinite ? max(0, editedDuration) : 0
        let maxSeek = safeDuration > MultiPreviewCell.holdMargin
            ? safeDuration - MultiPreviewCell.holdMargin
            : safeDuration

        func clampToSeek(_ candidate: Double, inside segment: TimelineSegment) -> Double {
            let upper = segment.start <= maxSeek ? maxSeek : segment.end
            return min(max(0, candidate), upper)
        }

        if let src = sourceTimeSeconds {
            if let containing = TimelineSegment.containing(timeSeconds, in: segments),
               containing.isFreeze,
               abs(containing.sourceStart - src) <= 1e-4 {
                let clamped = clampToSeek(timeSeconds, inside: containing)
                return ResolvedTime(editedSeconds: clamped, sourceSegmentDeleted: false, warning: nil)
            }
            if let mapped = timeline.editedTime(forSourceTime: src, sourceDuration: sourceDuration), mapped.isFinite {
                let clamped = min(max(0, mapped), maxSeek)
                if let containing = TimelineSegment.containing(clamped, in: segments), !containing.isGap {
                    return ResolvedTime(editedSeconds: clamped, sourceSegmentDeleted: false, warning: nil)
                }
                if let containing = TimelineSegment.containing(mapped, in: segments), !containing.isGap {
                    let safeMapped = clampToSeek(mapped, inside: containing)
                    return ResolvedTime(editedSeconds: safeMapped, sourceSegmentDeleted: false, warning: nil)
                }
            }
            if let nearest = nonGapSegments.min(by: { lhs, rhs in
                let lhsDist = src < lhs.sourceStart ? lhs.sourceStart - src
                    : (src > lhs.sourceEnd ? src - lhs.sourceEnd : 0)
                let rhsDist = src < rhs.sourceStart ? rhs.sourceStart - src
                    : (src > rhs.sourceEnd ? src - rhs.sourceEnd : 0)
                if lhsDist != rhsDist { return lhsDist < rhsDist }
                return lhs.start < rhs.start
            }) {
                let boundary = src <= nearest.sourceStart
                    ? nearest.start
                    : max(nearest.start, nearest.end - MultiPreviewCell.holdMargin)
                let clamped = clampToSeek(boundary, inside: nearest)
                return ResolvedTime(
                    editedSeconds: clamped,
                    sourceSegmentDeleted: true,
                    warning: Self.deletedSegmentWarning
                )
            }
            let clamped = min(max(0, timeSeconds), maxSeek)
            return ResolvedTime(
                editedSeconds: clamped,
                sourceSegmentDeleted: true,
                warning: Self.deletedSegmentWarning
            )
        }

        let clamped = min(max(0, timeSeconds), maxSeek)
        if let containing = TimelineSegment.containing(clamped, in: segments), containing.isGap {
            if let nearest = nonGapSegments.min(by: { lhs, rhs in
                let lhsDist = clamped < lhs.start ? lhs.start - clamped
                    : (clamped > lhs.end ? clamped - lhs.end : 0)
                let rhsDist = clamped < rhs.start ? rhs.start - clamped
                    : (clamped > rhs.end ? clamped - rhs.end : 0)
                if lhsDist != rhsDist { return lhsDist < rhsDist }
                return lhs.start < rhs.start
            }) {
                let boundary = clamped <= nearest.start
                    ? nearest.start
                    : max(nearest.start, nearest.end - MultiPreviewCell.holdMargin)
                let snapped = clampToSeek(boundary, inside: nearest)
                return ResolvedTime(
                    editedSeconds: snapped,
                    sourceSegmentDeleted: true,
                    warning: Self.deletedSegmentWarning
                )
            }
            return ResolvedTime(
                editedSeconds: clamped,
                sourceSegmentDeleted: true,
                warning: Self.deletedSegmentWarning
            )
        }
        return ResolvedTime(editedSeconds: clamped, sourceSegmentDeleted: false, warning: nil)
    }

    /// Returns a normalized `[0, 1]^2` crop rectangle in bottom-left y-up coordinates for fitting a frame of `size`
    /// into `aspect` at `offset` (`-1...1`). Guaranteed to remain strictly within `[0, 1]^2`.
    public static func gridCropRect(
        in size: CGSize,
        aspect: ProfileGridAspect = .threeByFour,
        offset: Double = 0
    ) -> CGRect {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        let safeOffset = offset.isFinite ? min(1, max(-1, offset)) : 0
        let sourceAspect = Double(size.width) / Double(size.height)
        let targetAspect = aspect.ratio
        if abs(sourceAspect - targetAspect) / max(sourceAspect, targetAspect) <= 1e-6 {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        if sourceAspect > targetAspect {
            // Horizontal overflow (e.g., 16:9 in 3:4): -1 left, 0 centre, +1 right.
            let normWidth = targetAspect / sourceAspect
            let slack = max(0, 1.0 - normWidth)
            let originX = slack * ((safeOffset + 1.0) / 2.0)
            return CarouselSplitPlan.clampedUnitRect(
                x: CGFloat(originX),
                y: 0,
                width: CGFloat(normWidth),
                height: 1
            )
        } else {
            // Vertical overflow (e.g., 9:16 in 3:4 / 4:5 / 1:1): -1 bottom, 0 centre, +1 top (y-up).
            let normHeight = sourceAspect / targetAspect
            let slack = max(0, 1.0 - normHeight)
            let originY = slack * ((safeOffset + 1.0) / 2.0)
            return CarouselSplitPlan.clampedUnitRect(
                x: 0,
                y: CGFloat(originY),
                width: 1,
                height: CGFloat(normHeight)
            )
        }
    }

    /// Allocates a collision-safe `<video-stem>__cover.jpg` beside `videoDestination`.
    public static func coverDestination(for videoDestination: URL, reserving existing: [URL] = []) -> URL {
        var names = ExportNames(reserving: existing)
        let stem = videoDestination.deletingPathExtension().lastPathComponent
        let directory = videoDestination.deletingLastPathComponent()
        return names.allocate(directory.appending(path: "\(stem)__cover.jpg"))
    }

    public struct ExportedCover: Sendable {
        public let destination: URL
        public let width: Int
        public let height: Int
        public let bytes: Int64
        public let resolvedTime: ResolvedTime
        public let warnings: [String]
        public let delivery: DeliveryRecord?

        public init(
            destination: URL,
            width: Int,
            height: Int,
            bytes: Int64,
            resolvedTime: ResolvedTime,
            warnings: [String],
            delivery: DeliveryRecord? = nil
        ) {
            self.destination = destination
            self.width = width
            self.height = height
            self.bytes = bytes
            self.resolvedTime = resolvedTime
            self.warnings = warnings
            self.delivery = delivery
        }
    }

    /// Exports the clip's Reel Cover frame as a JPEG matching the video's planned delivery frame size and grade.
    public static func exportCover(
        from video: URL,
        grade: Grade,
        to destination: URL,
        preset: String = "instagram-reel",
        aspect: String = "set",
        includeLocation: Bool = false,
        settings: [String: String] = [:]
    ) async throws -> ExportedCover {
        guard GradeEngine.isVideo(video) else {
            throw LuttyError.message("Reel cover export requires a video source.")
        }
        guard ["keep", "set"].contains(aspect) else {
            throw LuttyError.message("Export aspect must be keep or set.")
        }
        switch UnifyPathState.at(destination) {
        case .missing: break
        case .present: throw LuttyError.message("Output already exists at \(destination.path).")
        case let .unreadable(code): throw ExportPublication.error(code, at: destination)
        }

        try Task.checkCancellation()
        let info = try await GradeEngine.videoInfo(video)
        let cover = grade.reelCover ?? ReelCover(timeSeconds: 0)
        let resolved = cover.resolvedTime(in: grade.timeline, sourceDuration: info.duration)
        var warnings: [String] = []
        if let warning = resolved.warning {
            warnings.append(warning)
        }

        let engine = GradeEngine()
        let coverConfig = try ProductionExport.Configuration(source: video, preset: preset, settings: settings)
        let videoExt = coverConfig.extensions.first ?? "mp4"
        let plan = try await ProductionExport.plan(
            source: video,
            grade: grade,
            destination: destination.deletingPathExtension().appendingPathExtension(videoExt),
            preset: preset,
            aspect: aspect,
            settings: settings
        )

        try Task.checkCancellation()
        let replacementSession = try await PictureReplacementRenderer.openForExport(of: grade, clipURL: video)
        defer { replacementSession?.close() }

        let rawFrame = try await engine.editedVideoFrameWithSourceTime(from: video, at: resolved.editedSeconds, with: grade)
        var decision: Grade
        if rawFrame.isGap {
            decision = MultiPreviewCell.gapGrade(grade)
        } else {
            decision = try await engine.preparedGrade(for: video, with: grade)
            decision.pictureReplacementSession = replacementSession
        }
        if decision.textTokenContext == nil,
           decision.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
            let metadata = try? await MediaMetadataReader.read(video)
            try Task.checkCancellation()
            decision.textTokenContext = TextTokenContext(source: video, metadata: metadata)
        }

        let rendered = ProductionExport.render(
            rawFrame.image,
            plan: plan,
            grade: decision,
            engine: engine,
            opaque: true,
            time: rawFrame.time,
            pictureUnavailable: rawFrame.isGap,
            pictureOwner: rawFrame.isGap ? nil : rawFrame.pictureOwner,
            sourceTime: rawFrame.isGap ? .invalid : rawFrame.sourceTime
        )
        try replacementSession?.checkFailure()
        let mapped = StillGamutMapping.apply(plan.viewingTransform.apply(to: rendered), to: .sRGB)
        let quantized = ExportDither.apply8Bit(mapped, in: StillColorSpace.sRGB.cgColorSpace, seed: 0)
        let targetBounds = CGRect(x: 0, y: 0, width: plan.width, height: plan.height)
        guard let picture = engine.context.createCGImage(
            quantized,
            from: targetBounds,
            format: .RGBA8,
            colorSpace: StillColorSpace.sRGB.cgColorSpace
        ) else {
            throw LuttyError.message("Could not create the Reel cover image.")
        }

        let parentDir = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let staging = try ExportStaging(beside: destination, prefix: ".lutty-cover-")
        defer { staging.finish() }
        let staged = staging.url.appending(path: "cover.jpg")
        try staging.requireUnused(staged)
        try ProductionExport.encodeStillImage(
            picture,
            from: video,
            to: staged,
            width: plan.width,
            height: plan.height,
            format: .jpeg,
            colorSpace: .sRGB,
            jpegQuality: 0.85,
            grade: decision,
            includeLocation: includeLocation,
            dpi: plan.dpi ?? coverConfig.dpi,
            includeMetadata: coverConfig.includeMetadata,
            stripGPS: plan.stripGPS
        )
        try staging.recordWritten(staged)
        let verified = try staging.verifiedFile(staged)
        try Task.checkCancellation()
        let delivery = try await DeliveryRecord.beforeDelivery(
            of: staged,
            expecting: DeliveryExpectation(
                kind: .still,
                width: plan.width,
                height: plan.height,
                container: "jpeg",
                stillColorSpace: .sRGB
            )
        )
        try staging.publish(staged, to: destination)

        return ExportedCover(
            destination: destination,
            width: plan.width,
            height: plan.height,
            bytes: verified.size,
            resolvedTime: resolved,
            warnings: warnings,
            delivery: delivery.published(at: destination)
        )
    }
}

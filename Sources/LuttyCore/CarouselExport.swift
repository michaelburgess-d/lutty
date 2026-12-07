import CoreGraphics
import Foundation

/// Shared carousel output frame aspect and target dimensions.
public enum CarouselFrame: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
    case feed4x5 = "4:5"
    case portrait3x4 = "3:4"
    case square1x1 = "1:1"

    public var id: Self { self }

    public var width: Int { 1080 }

    public var height: Int {
        switch self {
        case .feed4x5: 1350
        case .portrait3x4: 1440
        case .square1x1: 1080
        }
    }

    public var presetID: String {
        switch self {
        case .feed4x5: "instagram-feed"
        case .portrait3x4: "instagram-portrait"
        case .square1x1: "custom"
        }
    }

    public var title: String {
        switch self {
        case .feed4x5: "4:5 Feed (1080 × 1350)"
        case .portrait3x4: "3:4 Portrait (1080 × 1440)"
        case .square1x1: "1:1 Square (1080 × 1080)"
        }
    }

    public var supportsVideo: Bool {
        switch self {
        case .feed4x5, .square1x1: true
        case .portrait3x4: false
        }
    }

    public init?(presetOrFrame: String) {
        switch presetOrFrame.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "4:5", "instagram-feed":
            self = .feed4x5
        case "3:4", "instagram-portrait":
            self = .portrait3x4
        case "1:1", "square", "instagram-square":
            self = .square1x1
        default:
            return nil
        }
    }
}

/// Geometry and tile layout for splitting one wide still into `2...5` seamless Instagram carousel slides.
public struct CarouselSplitPlan: Equatable, Codable, Sendable {
    public enum OverflowAxis: String, Codable, Equatable, Sendable {
        case none
        case horizontal
        case vertical
    }

    public static let slideRange = 2...5
    public static let minimumSourceWidthFraction = 0.85

    public let slideCount: Int
    public let slideWidth: Int
    public let slideHeight: Int
    public var stripWidth: Int { slideCount * slideWidth }
    public var stripHeight: Int { slideHeight }
    /// Sub-rectangle in cropped source pixel coordinates (bottom-left origin, y up).
    public let stripRect: CGRect
    /// Normalized sub-rectangle in `[0, 1]^2` of the cropped source (bottom-left origin, y up).
    public let normalizedStripRect: CGRect
    /// Contiguous, gap-free integer pixel rectangles in the rendered `(N * slideWidth) × slideHeight` strip.
    public let tileRects: [CGRect]
    /// Shift along the overflow axis (`-1...1`, `0` centred).
    public let alignment: Double
    public let overflowAxis: OverflowAxis
    public let warnings: [String]

    public init(
        slideCount: Int,
        slideWidth: Int,
        slideHeight: Int,
        stripRect: CGRect,
        normalizedStripRect: CGRect,
        tileRects: [CGRect],
        alignment: Double,
        overflowAxis: OverflowAxis,
        warnings: [String]
    ) {
        self.slideCount = slideCount
        self.slideWidth = slideWidth
        self.slideHeight = slideHeight
        self.stripRect = stripRect
        self.normalizedStripRect = normalizedStripRect
        self.tileRects = tileRects
        self.alignment = alignment
        self.overflowAxis = overflowAxis
        self.warnings = warnings
    }

    public static func resolve(
        croppedSize: CGSize,
        slideCount: Int,
        slideWidth: Int,
        slideHeight: Int,
        alignment: Double = 0
    ) throws -> CarouselSplitPlan {
        guard slideRange.contains(slideCount) else {
            throw LuttyError.message("Carousel split slides must be between \(slideRange.lowerBound) and \(slideRange.upperBound).")
        }
        guard croppedSize.width.isFinite, croppedSize.height.isFinite,
              croppedSize.width > 0, croppedSize.height > 0 else {
            throw LuttyError.message("Carousel split source crop is empty.")
        }
        guard slideWidth > 0, slideHeight > 0 else {
            throw LuttyError.message("Carousel split slide dimensions must be positive.")
        }
        guard alignment.isFinite, (-1.0...1.0).contains(alignment) else {
            throw LuttyError.message("Carousel alignment must be between -1 and 1.")
        }

        let stripWidth = slideCount * slideWidth
        let stripAspect = Double(stripWidth) / Double(slideHeight)
        let sourceWidth = Double(croppedSize.width)
        let sourceHeight = Double(croppedSize.height)
        let sourceAspect = sourceWidth / sourceHeight

        let overflowAxis: OverflowAxis
        let rectWidth: Double
        let rectHeight: Double
        let originX: Double
        let originY: Double

        if abs(sourceAspect - stripAspect) / max(sourceAspect, stripAspect) <= 1e-6 {
            overflowAxis = .none
            rectWidth = sourceWidth
            rectHeight = sourceHeight
            originX = 0
            originY = 0
        } else if sourceAspect > stripAspect {
            overflowAxis = .horizontal
            rectHeight = sourceHeight
            rectWidth = min(sourceWidth, rectHeight * stripAspect)
            let slack = max(0, sourceWidth - rectWidth)
            originX = slack * ((alignment + 1) / 2)
            originY = 0
        } else {
            overflowAxis = .vertical
            rectWidth = sourceWidth
            rectHeight = min(sourceHeight, rectWidth / stripAspect)
            let slack = max(0, sourceHeight - rectHeight)
            originX = 0
            originY = slack * ((alignment + 1) / 2)
        }

        let stripRect = CGRect(x: originX, y: originY, width: rectWidth, height: rectHeight)
        let normalizedStripRect = Self.clampedUnitRect(
            x: CGFloat(originX / sourceWidth),
            y: CGFloat(originY / sourceHeight),
            width: CGFloat(rectWidth / sourceWidth),
            height: CGFloat(rectHeight / sourceHeight)
        )
        let tileRects = (0..<slideCount).map { index in
            CGRect(x: index * slideWidth, y: 0, width: slideWidth, height: slideHeight)
        }

        var warnings: [String] = []
        if stripRect.width < Double(stripWidth) * minimumSourceWidthFraction {
            warnings.append(
                "Source crop supplies \(Int(stripRect.width.rounded())) px across for a \(slideCount)-slide \(stripWidth) × \(slideHeight) carousel strip and will upscale."
            )
        }

        return CarouselSplitPlan(
            slideCount: slideCount,
            slideWidth: slideWidth,
            slideHeight: slideHeight,
            stripRect: stripRect,
            normalizedStripRect: normalizedStripRect,
            tileRects: tileRects,
            alignment: alignment,
            overflowAxis: overflowAxis,
            warnings: warnings
        )
    }

    /// Suggests the slide count in `2...5` whose strip aspect best matches `croppedSize`.
    public static func recommendedSlideCount(for croppedSize: CGSize, slideWidth: Int, slideHeight: Int) -> Int {
        guard croppedSize.width.isFinite, croppedSize.height.isFinite,
              croppedSize.width > 0, croppedSize.height > 0,
              slideWidth > 0, slideHeight > 0 else {
            return slideRange.lowerBound
        }
        let sourceAspect = Double(croppedSize.width) / Double(croppedSize.height)
        var bestCount = slideRange.lowerBound
        var bestError = Double.infinity
        for count in slideRange {
            let stripAspect = Double(count * slideWidth) / Double(slideHeight)
            let error = abs(log(sourceAspect / stripAspect))
            if error < bestError - 1e-12 {
                bestError = error
                bestCount = count
            }
        }
        return bestCount
    }

    /// Clamps a normalized rectangle strictly within `[0, 1]^2` without IEEE-754 `origin + size > 1` overshoot.
    package static func clampedUnitRect(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        let cx = min(max(0, x), 1)
        let cy = min(max(0, y), 1)
        var cw = min(max(0, width), 1 - cx)
        while cx + cw > 1 { cw = cw.nextDown }
        var ch = min(max(0, height), 1 - cy)
        while cy + ch > 1 { ch = ch.nextDown }
        return CGRect(x: cx, y: cy, width: cw, height: ch)
    }
}

/// Export-time delivery options for multi-item Batch Carousel exports. Never mutates library items.
public struct CarouselBatchOptions: Equatable, Codable, Sendable {
    public var frame: CarouselFrame = .feed4x5
    /// `"keep"` or `"set"`.
    public var aspect: String = "keep"
    public var fill: ProductionExport.FillMode = .matte
    public var matteWidth: Double = ProductionExport.defaultMatteWidth
    public var matteColor: String = ProductionExport.defaultMatteColor
    public var fillColor: String = "000000"
    public var numberPrefix: Bool = true
    public var autoFit8MB: Bool = false
    public var includeLocation: Bool = false

    public init(
        frame: CarouselFrame = .feed4x5,
        aspect: String = "keep",
        fill: ProductionExport.FillMode = .matte,
        matteWidth: Double = ProductionExport.defaultMatteWidth,
        matteColor: String = ProductionExport.defaultMatteColor,
        fillColor: String = "000000",
        numberPrefix: Bool = true,
        autoFit8MB: Bool = false,
        includeLocation: Bool = false
    ) {
        self.frame = frame
        self.aspect = aspect
        self.fill = fill
        self.matteWidth = matteWidth
        self.matteColor = matteColor
        self.fillColor = fillColor
        self.numberPrefix = numberPrefix
        self.autoFit8MB = autoFit8MB
        self.includeLocation = includeLocation
    }

    public func presetAndSettings(
        for source: URL,
        extraSettings: [String: String] = [:]
    ) -> (preset: String, settings: [String: String]) {
        let isVideo = GradeEngine.isVideo(source)
        let preset = frame.presetID
        var settings = extraSettings
        settings.removeValue(forKey: "autoFit8MB")

        if frame == .square1x1 {
            settings["aspect"] = "1:1"
            settings["longEdge"] = "1080"
            if isVideo {
                if settings["container"] == nil { settings["container"] = "mp4" }
                if settings["codec"] == nil { settings["codec"] = "h264" }
                if settings["bitrate"] == nil && settings["bitrateKbps"] == nil {
                    settings["bitrate"] = "8000000"
                }
            } else {
                if settings["format"] == nil { settings["format"] = "jpeg" }
                if settings["quality"] == nil && settings["jpegQuality"] == nil {
                    settings["quality"] = "0.85"
                }
                if settings["colorSpace"] == nil { settings["colorSpace"] = "srgb" }
            }
        }

        if aspect == "keep" {
            settings.removeValue(forKey: "fill")
            settings.removeValue(forKey: "matteWidth")
            settings.removeValue(forKey: "matteColor")
            settings.removeValue(forKey: "fillColor")
            if fill != .color {
                settings["fill"] = fill.rawValue
                if fill == .matte {
                    settings["matteWidth"] = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), matteWidth)
                    settings["matteColor"] = matteColor
                }
            } else if fillColor != "000000" {
                settings["fillColor"] = fillColor
            }
        }

        if autoFit8MB, !isVideo, settings["targetBytes"] == nil {
            if frame == .square1x1 {
                settings["targetBytes"] = String(InstagramPreflight.stillAutoFitTargetBytes)
            } else {
                settings["autoFit8MB"] = "on"
            }
        }

        return (preset, settings)
    }
}

/// Ordered delivery plan for a multi-item Batch Carousel export.
public struct CarouselBatchPlan: Equatable, Sendable {
    public static let minimumSlideCount = 2
    public static let maximumSlideCount = 20

    public struct Slide: Equatable, Sendable {
        public let index: Int
        public let source: URL
        public let destination: URL
        public let preset: String
        public let aspect: String
        public let settings: [String: String]
        public let extensionName: String

        public init(
            index: Int,
            source: URL,
            destination: URL,
            preset: String,
            aspect: String,
            settings: [String: String],
            extensionName: String
        ) {
            self.index = index
            self.source = source
            self.destination = destination
            self.preset = preset
            self.aspect = aspect
            self.settings = settings
            self.extensionName = extensionName
        }
    }

    public struct SkippedItem: Equatable, Sendable {
        public let source: URL
        public let reason: String

        public init(source: URL, reason: String) {
            self.source = source
            self.reason = reason
        }
    }

    public let directory: URL
    public let options: CarouselBatchOptions
    public let slides: [Slide]
    public let skipped: [SkippedItem]
    public let warnings: [String]
    public let preflight: [PreflightNotice]

    /// Resolves the carousel output directory from `ProjectExportConfiguration` (Plan 114 §2.5).
    public static func destinationDirectory(
        configuration: ProjectExportConfiguration,
        projectName: String,
        packageURL: URL?,
        isScratch: Bool,
        firstSourceURL: URL?,
        isBundledExample: Bool = false
    ) -> URL {
        ProjectExportPlan.resolveCarouselDestinationURL(
            configuration: configuration,
            projectName: projectName,
            packageURL: packageURL,
            isScratch: isScratch,
            firstSourceURL: firstSourceURL,
            isBundledExample: isBundledExample
        )
    }

    public static func resolve(
        sources: [URL],
        directory: URL,
        options: CarouselBatchOptions,
        reserving existingOutputs: [URL] = [],
        extraSettings: [String: String] = [:]
    ) -> CarouselBatchPlan {
        let aspect = options.aspect == "set" ? "set" : "keep"
        var eligible: [(source: URL, preset: String, settings: [String: String], ext: String)] = []
        var skipped: [SkippedItem] = []

        for source in sources {
            let isVideo = GradeEngine.isVideo(source)
            let isStill = GradeEngine.isStill(source)
            guard isVideo || isStill else {
                skipped.append(SkippedItem(source: source, reason: "Unsupported export source format."))
                continue
            }
            if isVideo && !options.frame.supportsVideo {
                skipped.append(SkippedItem(
                    source: source,
                    reason: "\(options.frame.title) exports photos only. Choose 4:5 Feed or 1:1 Square for video."
                ))
                continue
            }
            let (preset, settings) = options.presetAndSettings(for: source, extraSettings: extraSettings)
            do {
                let formats = try ProductionExport.outputExtensions(source: source, preset: preset, settings: settings)
                guard let ext = formats.first else {
                    skipped.append(SkippedItem(source: source, reason: "Incompatible with \(options.frame.title)."))
                    continue
                }
                eligible.append((source: source, preset: preset, settings: settings, ext: ext))
            } catch {
                skipped.append(SkippedItem(source: source, reason: error.localizedDescription))
            }
        }

        var names = ExportNames(reserving: existingOutputs)
        let total = eligible.count
        var slides: [Slide] = []
        slides.reserveCapacity(total)
        for (offset, item) in eligible.enumerated() {
            let index = offset + 1
            let stem = item.source.deletingPathExtension().lastPathComponent
            let destination = options.numberPrefix
                ? names.allocateNumbered(in: directory, index: index, total: total, stem: stem, ext: item.ext)
                : names.allocate(directory.appending(path: "\(stem).\(item.ext)"))
            slides.append(Slide(
                index: index,
                source: item.source,
                destination: destination,
                preset: item.preset,
                aspect: aspect,
                settings: item.settings,
                extensionName: item.ext
            ))
        }

        var warnings: [String] = []
        var preflight: [PreflightNotice] = []
        if slides.count == 1 {
            let message = "Carousels need at least 2 items."
            warnings.append(message)
            preflight.append(PreflightNotice(code: "carousel-too-few", severity: .warning, message: message))
        } else if slides.count > maximumSlideCount {
            let message = "Selection has \(slides.count) items; Instagram carousels support up to \(maximumSlideCount) per post. All \(slides.count) will export."
            warnings.append(message)
            preflight.append(PreflightNotice(code: "carousel-too-many", severity: .warning, message: message))
        }

        return CarouselBatchPlan(
            directory: directory,
            options: options,
            slides: slides,
            skipped: skipped,
            warnings: warnings,
            preflight: preflight
        )
    }
}

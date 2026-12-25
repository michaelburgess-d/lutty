import CoreImage
import CoreMedia
import Darwin
import Foundation
import LuttyFoundation
import ImageIO
import UniformTypeIdentifiers

extension ProductionExport {
    package struct StagedCarouselSlide: Sendable {
        package let stagedURL: URL
        package let identity: UnifyFileIdentity
        package let bytes: Int64
        package let delivery: DeliveryRecord
    }

    package struct StagedCarouselSplit: Sendable {
        package let slides: [StagedCarouselSlide]
        package let split: CarouselSplitPlan
        package let warnings: [String]
        package var totalBytes: Int64 { slides.reduce(Int64(0)) { $0 + $1.bytes } }
        package var primaryIdentity: UnifyFileIdentity { slides[0].identity }
    }

    package struct PublishedCarouselSlide: Sendable {
        package let destination: URL
        package let identity: UnifyFileIdentity
        package let bytes: Int64
        package let delivery: DeliveryRecord
    }

    package struct PublishedCarouselSplit: Sendable {
        package let slides: [PublishedCarouselSlide]
        package let split: CarouselSplitPlan
        package let warnings: [String]
    }

    /// Renders a still through `renderPreview`, applies the viewing transform, gamut mapping, and 8-bit TPDF
    /// dithering once across the full frame, and materializes a `CGImage`.
    package static func renderQuantizedStill(_ image: CIImage, plan: Plan, grade: Grade,
                                             engine: GradeEngine, time: Double? = nil,
                                             pictureUnavailable: Bool = false,
                                             pictureOwner: UUID? = nil,
                                             sourceTime: CMTime? = nil,
                                             sourceIsHDR: Bool = false) throws -> CGImage {
        guard let format = MediaFormats.StillFormat(rawValue: plan.codec) else {
            throw LuttyError.message("This still format is unavailable.")
        }
        let rendered = render(image, plan: plan, grade: grade, engine: engine,
                              opaque: !plan.preservesAlpha, time: time,
                              pictureUnavailable: pictureUnavailable, pictureOwner: pictureOwner,
                              sourceTime: sourceTime, sourceIsHDR: sourceIsHDR)
        try grade.pictureReplacementSession?.checkFailure()
        let space = plan.stillColorSpace
        let viewed = plan.viewingTransform.apply(to: rendered)
        if format == .heif, plan.stillHDR {
            let mapped = StillGamutMapping.applyHDR(viewed, to: .displayP3)
            guard let outputSpace = CGColorSpace(name: CGColorSpace.displayP3_HLG) else {
                throw LuttyError.message("HDR HEIF colour space is unavailable.")
            }
            guard let picture = engine.context.createCGImage(mapped, from: mapped.extent,
                                                             format: .RGBA16,
                                                             colorSpace: outputSpace) else {
                throw LuttyError.message("Could not create the export image.")
            }
            return picture
        }
        // Viewing transform, then gamut mapping into the output space, then dither for 8-bit output.
        let mapped = StillGamutMapping.apply(viewed, to: space)
        let highBitDepth: Bool = switch format {
        case .tiff: (plan.stillBitDepth ?? 16) == 16
        case .png: plan.stillBitDepth == 16
        case .heif: plan.stillBitDepth == 10
        case .jpeg: false
        }
        let quantized = highBitDepth ? mapped : ExportDither.apply8Bit(mapped, in: space.cgColorSpace, seed: 0)
        guard let picture = engine.context.createCGImage(quantized, from: quantized.extent,
                                                         format: highBitDepth ? .RGBA16 : .RGBA8,
                                                         colorSpace: space.cgColorSpace) else {
            throw LuttyError.message("Could not create the export image.")
        }
        return picture
    }

    /// The source metadata a still export keeps, or nothing when it keeps none.
    private static func stillProperties(of source: URL, includeMetadata: Bool) -> [String: Any] {
        guard includeMetadata, !GradeEngine.isVideo(source),
              let input = CGImageSourceCreateWithURL(source.mediaFile as CFURL, nil) else { return [:] }
        return CGImageSourceCopyPropertiesAtIndex(input, CGImageSourceGetPrimaryImageIndex(input), nil) as? [String: Any] ?? [:]
    }

    static func encodeStillImage(_ picture: CGImage, from source: URL, to destination: URL,
                                 width: Int, height: Int, format: MediaFormats.StillFormat,
                                 colorSpace: StillColorSpace, jpegQuality: Double?,
                                 grade: Grade, includeLocation: Bool,
                                 dpi: Int? = nil, includeMetadata: Bool = true,
                                 stripGPS: Bool = false, tiffCompression: Int? = nil,
                                 stillHDR: Bool = false, sourceProperties: [String: Any]? = nil) throws {
        guard let encoder = CGImageDestinationCreateWithURL(destination as CFURL,
                                                            format.type.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Could not create the export image.")
        }

        let effectiveLocation = includeLocation && !stripGPS
        let input = sourceProperties ?? stillProperties(of: source, includeMetadata: includeMetadata)
        var metadata: [String: Any] = [kCGImagePropertyOrientation as String: 1]
        let tiffKey = kCGImagePropertyTIFFDictionary as String
        var tiffProperties: [String: Any] = [:]

        if includeMetadata {
            let exifKey = kCGImagePropertyExifDictionary as String
            if var exif = input[exifKey] as? [String: Any] {
                exif[kCGImagePropertyExifPixelXDimension as String] = width
                exif[kCGImagePropertyExifPixelYDimension as String] = height
                exif[kCGImagePropertyExifMakerNote as String] = nil
                // These name the owner or their equipment, and no reader of the picture needs them.
                for tag in [kCGImagePropertyExifBodySerialNumber, kCGImagePropertyExifLensSerialNumber,
                            kCGImagePropertyExifCameraOwnerName] {
                    exif[tag as String] = nil
                }
                // EXIF 1 is sRGB; 0xFFFF (uncalibrated) defers to the embedded wide-gamut / HDR ICC profile.
                exif[kCGImagePropertyExifColorSpace as String] = (!stillHDR && colorSpace == .sRGB) ? 1 : 0xFFFF
                metadata[exifKey] = exif
            }
            if effectiveLocation {
                let gps = kCGImagePropertyGPSDictionary as String
                metadata[gps] = input[gps]
            }
            let sourceTIFF = input[tiffKey] as? [String: Any] ?? [:]
            let cameraTags = [kCGImagePropertyTIFFMake, kCGImagePropertyTIFFModel, kCGImagePropertyTIFFDateTime,
                              kCGImagePropertyTIFFArtist, kCGImagePropertyTIFFCopyright].map { $0 as String }
            tiffProperties = sourceTIFF.filter { cameraTags.contains($0.key) }

            let iptcKey = kCGImagePropertyIPTCDictionary as String
            let keywordsKey = kCGImagePropertyIPTCKeywords as String
            let iptc = input[iptcKey] as? [String: Any]
            let keywords = iptc?[keywordsKey] as? [String] ?? []
            metadata[iptcKey] = [keywordsKey: keywords + [gradeKeyword(grade)]]
        }

        if format == .tiff {
            tiffProperties[kCGImagePropertyTIFFCompression as String] = tiffCompression ?? 8
        } else if format == .jpeg || format == .heif {
            metadata[kCGImageDestinationLossyCompressionQuality as String] = jpegQuality
        }

        if let dpi, dpi > 0 {
            metadata[kCGImagePropertyDPIWidth as String] = dpi
            metadata[kCGImagePropertyDPIHeight as String] = dpi
            switch format {
            case .jpeg:
                metadata[kCGImagePropertyJFIFDictionary as String] = [
                    kCGImagePropertyJFIFDensityUnit as String: 1,
                    kCGImagePropertyJFIFXDensity as String: dpi,
                    kCGImagePropertyJFIFYDensity as String: dpi,
                ]
                tiffProperties[kCGImagePropertyTIFFXResolution as String] = dpi
                tiffProperties[kCGImagePropertyTIFFYResolution as String] = dpi
                tiffProperties[kCGImagePropertyTIFFResolutionUnit as String] = 2
            case .tiff, .heif:
                tiffProperties[kCGImagePropertyTIFFXResolution as String] = dpi
                tiffProperties[kCGImagePropertyTIFFYResolution as String] = dpi
                tiffProperties[kCGImagePropertyTIFFResolutionUnit as String] = 2
            case .png:
                let pixelsPerMeter = Int((Double(dpi) / 0.0254).rounded())
                metadata[kCGImagePropertyPNGDictionary as String] = [
                    kCGImagePropertyPNGXPixelsPerMeter as String: pixelsPerMeter,
                    kCGImagePropertyPNGYPixelsPerMeter as String: pixelsPerMeter,
                ]
            }
        }

        if !tiffProperties.isEmpty {
            metadata[tiffKey] = tiffProperties
        }

        CGImageDestinationAddImage(encoder, picture, metadata as CFDictionary)
        errno = 0
        guard !CGImageDestinationFinalize(encoder) else { return }
        let failure = errno
        let directory = destination.deletingLastPathComponent()
        let capacity = VolumeSpace.availableBytes(for: directory, includePurgeable: false)
        if failure == ENOSPC || failure == EDQUOT || capacity.map({ $0 < 1_048_576 }) == true {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError,
                          userInfo: [NSFilePathErrorKey: destination.path])
        }
        throw LuttyError.message("Could not write the export image.")
    }

    /// A still already drawn for one target-size attempt.
    struct DrawnStill {
        let picture: CGImage
        let plan: Plan
    }

    static func writeStill(_ image: CIImage, from source: URL, to destination: URL, plan: Plan,
                           grade: Grade, engine: GradeEngine, includeLocation: Bool,
                           time: Double? = nil, pictureUnavailable: Bool = false,
                           pictureOwner: UUID? = nil, sourceTime: CMTime? = nil,
                           sourceIsHDR: Bool = false) throws {
        var drawn: DrawnStill?
        try writeStill(image, from: source, to: destination, plan: plan, grade: grade, engine: engine,
                       includeLocation: includeLocation, time: time, pictureUnavailable: pictureUnavailable,
                       pictureOwner: pictureOwner, sourceTime: sourceTime, sourceIsHDR: sourceIsHDR, reusing: &drawn)
    }

    /// Writes the still, drawing it only if `drawn` doesn't hold the same pixels. The attempts that share `drawn` must
    /// differ only in image scale and quality: the scale shows in the plan's size, and drawing never reads the quality.
    static func writeStill(_ image: CIImage, from source: URL, to destination: URL, plan: Plan,
                           grade: Grade, engine: GradeEngine, includeLocation: Bool,
                           time: Double? = nil, pictureUnavailable: Bool = false,
                           pictureOwner: UUID? = nil, sourceTime: CMTime? = nil,
                           sourceIsHDR: Bool = false, reusing drawn: inout DrawnStill?) throws {
        guard let format = MediaFormats.StillFormat(rawValue: plan.codec) else {
            throw LuttyError.message("This still format is unavailable.")
        }
        let picture: CGImage
        if let last = drawn, last.plan.width == plan.width, last.plan.height == plan.height,
           last.plan.crop == plan.crop, last.plan.normalizedCrop == plan.normalizedCrop {
            picture = last.picture
        } else {
            drawn = nil
            picture = try renderQuantizedStill(image, plan: plan, grade: grade, engine: engine,
                                               time: time, pictureUnavailable: pictureUnavailable,
                                               pictureOwner: pictureOwner, sourceTime: sourceTime,
                                               sourceIsHDR: sourceIsHDR)
            drawn = DrawnStill(picture: picture, plan: plan)
        }
        try encodeStillImage(picture, from: source, to: destination, width: plan.width, height: plan.height,
                             format: format, colorSpace: plan.stillColorSpace, jpegQuality: plan.jpegQuality,
                             grade: grade, includeLocation: includeLocation,
                             dpi: plan.dpi, includeMetadata: plan.includeMetadata,
                             stripGPS: plan.stripGPS, tiffCompression: plan.tiffCompression,
                             stillHDR: plan.stillHDR)
    }

    /// Renders a unified `(N * slideWidth) × slideHeight` strip once (applying styles, vignette, glow, grain,
    /// text overlays, gamut mapping, and 8-bit TPDF dithering across the whole strip), then slices contiguous
    /// tiles and encodes each destination JPEG.
    public static func writeCarouselSplit(_ image: CIImage, from source: URL, toDestinations destinations: [URL],
                                          split: CarouselSplitPlan, plan: Plan, grade: Grade, engine: GradeEngine,
                                          includeLocation: Bool) throws {
        guard destinations.count == split.slideCount, split.tileRects.count == split.slideCount else {
            throw LuttyError.message("Carousel split destination count (\(destinations.count)) does not match slide count (\(split.slideCount)).")
        }
        guard let format = MediaFormats.StillFormat(rawValue: plan.codec) else {
            throw LuttyError.message("This still format is unavailable.")
        }
        let strip = try renderQuantizedStill(image, plan: plan, grade: grade, engine: engine)
        guard strip.width == split.stripWidth && strip.height == split.stripHeight else {
            throw LuttyError.message("Rendered carousel strip dimensions (\(strip.width)×\(strip.height)) do not match expected \(split.stripWidth)×\(split.stripHeight).")
        }
        let properties = stillProperties(of: source, includeMetadata: plan.includeMetadata)
        for (tileRect, destination) in zip(split.tileRects, destinations) {
            guard let tile = strip.cropping(to: tileRect),
                  tile.width == split.slideWidth && tile.height == split.slideHeight else {
                throw LuttyError.message("Could not slice \(split.slideWidth)×\(split.slideHeight) carousel slide from rendered strip.")
            }
            try encodeStillImage(tile, from: source, to: destination, width: split.slideWidth, height: split.slideHeight,
                                 format: format, colorSpace: plan.stillColorSpace, jpegQuality: plan.jpegQuality,
                                 grade: grade, includeLocation: includeLocation,
                                 dpi: plan.dpi, includeMetadata: plan.includeMetadata,
                                 stripGPS: plan.stripGPS, tiffCompression: plan.tiffCompression,
                                 stillHDR: plan.stillHDR, sourceProperties: properties)
        }
    }

    private static func validateCarouselSplitRequest(
        source: URL,
        grade: Grade,
        destinations: [URL],
        preset: String,
        aspect: String,
        settings: [String: String]
    ) throws -> (configuration: Configuration, slideCount: Int, ext: String) {
        let configuration = try Configuration(source: source, preset: preset, settings: settings)
        guard !configuration.isVideoSource, let slideCount = configuration.carouselSlides else {
            throw LuttyError.message("Carousel split export requires a still image and carouselSlides between 2 and 5.")
        }
        guard destinations.count == slideCount else {
            throw LuttyError.message("Carousel split requires \(slideCount) output destinations.")
        }
        guard Set(destinations.map { $0.standardizedFileURL.path }).count == destinations.count else {
            throw LuttyError.message("Carousel split destinations must be distinct.")
        }
        guard ["keep", "set"].contains(aspect) else {
            throw LuttyError.message("Export aspect must be keep or set.")
        }
        guard grade.audio.isValid else {
            throw LuttyError.message("Audio adjustments are out of range.")
        }
        var ext = "jpg"
        for destination in destinations {
            ext = try configuration.checkDestination(destination)
            switch UnifyPathState.at(destination) {
            case .missing: break
            case .present: throw LuttyError.message("Output already exists at \(destination.path).")
            case let .unreadable(code): throw ExportPublication.error(code, at: destination)
            }
        }
        return (configuration, slideCount, ext)
    }

    /// Renders and stages all `N` slides of a panoramic carousel split into a caller-owned `ExportStaging` folder
    /// without publishing any file to its final destination.
    package static func stageCarouselSplit(
        source: URL,
        grade: Grade,
        destinations: [URL],
        in folder: ExportStaging,
        preset: String,
        aspect: String,
        includeLocation: Bool,
        settings: [String: String],
        progress: (@Sendable (Progress) async -> Void)? = nil,
        onActivity: (@Sendable (String) -> Void)? = nil
    ) async throws -> StagedCarouselSplit {
        onActivity?("preparing")
        let (configuration, slideCount, ext) = try validateCarouselSplitRequest(
            source: source, grade: grade, destinations: destinations,
            preset: preset, aspect: aspect, settings: settings
        )
        try Task.checkCancellation()
        let engine = GradeEngine(context: SharedCIContexts.working)
        let preparedGrade = resolvingLoudness(try await engine.preparedGrade(for: source, with: grade), preset: preset)
        let smartMaskWarnings: [String] = preparedGrade.styleLayers.enumerated().compactMap { index, layer in
            guard layer.enabled, layer.mask == .smart, layer.hasActiveContent,
                  PictureAdjustments.clamp(layer.strength, to: 0...1) > 0,
                  let config = layer.smartMask else { return nil }
            if !config.kind.isSupported {
                return "Layer \(index + 1) \(config.kind.title) mask is not supported by this version of Lutty; the layer is not applied."
            }
            let matte = preparedGrade.smartMattes.matte(for: config)
            guard matte == nil || (matte?.isEmpty == true && !layer.strokesFillEmptyMask) else { return nil }
            return MaskCoverage.emptyWarning(layer: index + 1, kind: config.kind)
        }
        let image = try engine.openStill(source, lensCorrection: preparedGrade.geometry.rawLensCorrection,
                                         input: preparedGrade.input)
        let initialPlan = try configuration.resolve(bounds: image.extent, grade: preparedGrade, aspect: aspect, ext: ext)
        guard let split = initialPlan.carouselSplit else {
            throw LuttyError.message("Could not resolve carousel split geometry.")
        }
        guard let format = MediaFormats.StillFormat(rawValue: initialPlan.codec) else {
            throw LuttyError.message("This still format is unavailable.")
        }
        try Task.checkCancellation()
        let tiles: [CGImage] = try autoreleasepool {
            let strip = try renderQuantizedStill(image, plan: initialPlan, grade: preparedGrade, engine: engine)
            guard strip.width == split.stripWidth && strip.height == split.stripHeight else {
                throw LuttyError.message("Rendered carousel strip dimensions (\(strip.width)×\(strip.height)) do not match expected \(split.stripWidth)×\(split.stripHeight).")
            }
            return try split.tileRects.map { rect in
                guard let tile = strip.cropping(to: rect),
                      tile.width == split.slideWidth && tile.height == split.slideHeight else {
                    throw LuttyError.message("Could not slice \(split.slideWidth)×\(split.slideHeight) carousel slide from rendered strip.")
                }
                return tile
            }
        }
        let stagedFiles = (0..<slideCount).map { index in
            folder.url.appending(path: "slide-\(index + 1).\(ext)")
        }
        let inputs = UncheckedBox((
            tiles: tiles, properties: stillProperties(of: source, includeMetadata: initialPlan.includeMetadata)
        ))
        var quality = initialPlan.jpegQuality ?? 0.85
        for attempt in 0..<6 {
            try Task.checkCancellation()
            onActivity?("image encoding")
            for staged in stagedFiles { try folder.requireUnused(staged) }
            let attemptQuality = quality
            typealias SlideResult = (index: Int, failure: (any Error)?)
            var failures = [(any Error)?](repeating: nil, count: slideCount)
            await withTaskGroup(of: SlideResult.self) { group in
                for index in 0..<slideCount {
                    if index >= 4, let result = await group.next() { failures[result.index] = result.failure }
                    group.addTask {
                        do {
                            try autoreleasepool {
                                try encodeStillImage(
                                    inputs.value.tiles[index], from: source, to: stagedFiles[index],
                                    width: split.slideWidth, height: split.slideHeight,
                                    format: format, colorSpace: initialPlan.stillColorSpace, jpegQuality: attemptQuality,
                                    grade: preparedGrade, includeLocation: includeLocation,
                                    dpi: initialPlan.dpi, includeMetadata: initialPlan.includeMetadata,
                                    stripGPS: initialPlan.stripGPS, tiffCompression: initialPlan.tiffCompression,
                                    stillHDR: initialPlan.stillHDR, sourceProperties: inputs.value.properties)
                            }
                            onActivity?("image encoding")
                            return (index, nil)
                        } catch {
                            return (index, error)
                        }
                    }
                }
                for await result in group { failures[result.index] = result.failure }
            }
            // Record every finished slide, so a failure leaves none behind, then report the first slide's error.
            for index in 0..<slideCount where failures[index] == nil {
                do { try folder.recordWritten(stagedFiles[index]) } catch { failures[index] = error }
            }
            if let failure = failures.lazy.compactMap({ $0 }).first { throw failure }
            guard let target = initialPlan.targetBytes else { break }
            var maxActual: Int64 = 0
            for staged in stagedFiles {
                maxActual = max(maxActual, try folder.verifiedFile(staged).size)
            }
            guard maxActual > target else { break }
            let nextQuality = max(0.35, quality - 0.09)
            guard attempt < 5, nextQuality < quality else {
                throw LuttyError.message("JPEG data and source metadata could not fit into the target size.")
            }
            quality = nextQuality
            for staged in stagedFiles {
                try folder.discard(staged)
            }
            onActivity?("retrying")
            await progress?(.retrying)
        }
        let verified = try stagedFiles.map { try folder.verifiedFile($0) }
        try Task.checkCancellation()
        var expectation = DeliveryExpectation.plan(initialPlan, isVideo: false)
        expectation.width = split.slideWidth
        expectation.height = split.slideHeight
        var slides: [StagedCarouselSlide] = []
        onActivity?("file verification")
        for (url, file) in zip(stagedFiles, verified) {
            let delivery = try await DeliveryRecord.beforeDelivery(of: url, expecting: expectation,
                                                                   onProgress: { onActivity?("file verification") })
            slides.append(StagedCarouselSlide(stagedURL: url, identity: file.identity, bytes: file.size, delivery: delivery))
        }
        return StagedCarouselSplit(slides: slides, split: split, warnings: smartMaskWarnings + initialPlan.warnings)
    }

    /// Publishes staged carousel split slides to `destinations`, rolling back any earlier slides if a later
    /// publication fails.
    package static func publishCarouselSplit(
        staged: StagedCarouselSplit,
        to destinations: [URL]
    ) throws -> PublishedCarouselSplit {
        guard staged.slides.count == destinations.count, !destinations.isEmpty else {
            throw LuttyError.message("Carousel split destination count (\(destinations.count)) does not match staged slide count (\(staged.slides.count)).")
        }
        var published: [PublishedCarouselSlide] = []
        published.reserveCapacity(destinations.count)
        for index in 0..<destinations.count {
            let slide = staged.slides[index]
            let destination = destinations[index]
            do {
                let identity = try ExportPublication.publish(slide.stagedURL, expected: slide.identity, to: destination)
                published.append(PublishedCarouselSlide(destination: destination, identity: identity, bytes: slide.bytes,
                                                        delivery: slide.delivery.published(at: destination)))
            } catch let publishError {
                var remainingPaths: [String] = []
                for earlier in published {
                    if let observed = UnifyObservedFile.regularFile(at: earlier.destination),
                       observed.identity == earlier.identity {
                        if Darwin.unlink(earlier.destination.path) != 0 && errno != ENOENT {
                            remainingPaths.append(earlier.destination.path)
                        }
                    }
                }
                if !remainingPaths.isEmpty {
                    throw LuttyError.message(
                        "Carousel split publication failed (\(publishError.localizedDescription)) and could not roll back: \(remainingPaths.joined(separator: ", "))."
                    )
                }
                throw publishError
            }
        }
        return PublishedCarouselSplit(slides: published, split: staged.split, warnings: staged.warnings)
    }

    /// Renders, stages, verifies, and publishes all `N` slides of a panoramic carousel split atomically.
    package static func runCarouselSplitVerified(
        source: URL,
        grade: Grade,
        destinations: [URL],
        preset: String,
        aspect: String,
        includeLocation: Bool,
        settings: [String: String],
        progress: (@Sendable (Progress) async -> Void)? = nil
    ) async throws -> PublishedCarouselSplit {
        try checkSource(source)
        _ = try validateCarouselSplitRequest(
            source: source, grade: grade, destinations: destinations,
            preset: preset, aspect: aspect, settings: settings
        )
        try Task.checkCancellation()
        let folder = try ExportStaging(beside: destinations[0])
        defer { folder.finish() }
        let staged = try await stageCarouselSplit(
            source: source,
            grade: grade,
            destinations: destinations,
            in: folder,
            preset: preset,
            aspect: aspect,
            includeLocation: includeLocation,
            settings: settings,
            progress: progress
        )
        try Task.checkCancellation()
        return try publishCarouselSplit(staged: staged, to: destinations)
    }
}

/// Deterministic triangular-PDF (±1 LSB at 8-bit) dithering applied right before 8-bit quantization.
package enum ExportDither {
    package static func apply8Bit(_ image: CIImage, in colorSpace: CGColorSpace = GradeEngine.sRGB,
                                  seed: Int = 0) -> CIImage {
        let frameSeed = Float(seed & 4095)
        guard !image.extent.isEmpty,
              let encoded = image.matchedFromWorkingSpace(to: colorSpace),
              let dithered = kernel?.apply(extent: image.extent, arguments: [encoded, frameSeed]) else { return image }
        return dithered.matchedToWorkingSpace(from: colorSpace) ?? image
    }

    private static let kernel = CIColorKernel(source: """
        float ditherHash(vec3 p) {
            p = fract(p * 0.1031);
            p += dot(p, p.zyx + 33.33);
            return fract((p.x + p.y) * p.z);
        }
        kernel vec4 tpdfDither8(__sample pixel, float seed) {
            vec4 p = unpremultiply(pixel);
            if (p.a <= 0.0) { return vec4(0.0); }
            vec2 pos = floor(destCoord());
            float s = seed * 6.0;
            vec3 u1 = vec3(
                ditherHash(vec3(pos, s + 0.17)),
                ditherHash(vec3(pos, s + 2.47)),
                ditherHash(vec3(pos, s + 4.79))
            );
            vec3 u2 = vec3(
                ditherHash(vec3(pos + vec2(37.0, 17.0), s + 1.31)),
                ditherHash(vec3(pos + vec2(59.0, 29.0), s + 3.63)),
                ditherHash(vec3(pos + vec2(83.0, 43.0), s + 5.91))
            );
            vec3 noise = (u1 - u2) * (1.0 / 255.0);
            vec3 rgb = clamp(p.rgb + noise, 0.0, 1.0);
            return premultiply(vec4(rgb, p.a));
        }
        """)
}

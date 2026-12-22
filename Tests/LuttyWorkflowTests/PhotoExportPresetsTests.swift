import AVFoundation
import CoreImage
import Darwin
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.serialized, .timeLimit(.minutes(2)))
struct PhotoExportPresetsTests {
    private static let syntheticPhoto = URL(fileURLWithPath: "/synthetic-photo.jpg")
    private static let syntheticVideo = URL(fileURLWithPath: "/synthetic-video.mov")

    private func makeScratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-photo-presets-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeTaggedStill(
        to url: URL,
        width: Int = 64,
        height: Int = 48,
        includeAlpha: Bool = false,
        highEntropyNoise: Bool = false,
        includeEXIFAndGPS: Bool = true
    ) throws {
        let engine = GradeEngine()
        let cgImage: CGImage
        if highEntropyNoise {
            // Deterministic pseudo-random RGBA noise so JPEG encoder is stressed realistically.
            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            var state: UInt64 = 0x9E37_79B9_7F4A_7C15
            for i in 0..<(width * height) {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                bytes[i * 4 + 0] = UInt8((state >> 56) & 0xFF)
                bytes[i * 4 + 1] = UInt8((state >> 48) & 0xFF)
                bytes[i * 4 + 2] = UInt8((state >> 40) & 0xFF)
                bytes[i * 4 + 3] = 255
            }
            let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
            cgImage = try #require(CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: GradeEngine.sRGB,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            ))
        } else if includeAlpha {
            // Left half fully transparent, right half semi-transparent red.
            let half = CGFloat(width / 2)
            let right = CIImage(color: CIColor(red: 0.85, green: 0.2, blue: 0.15, alpha: 0.5))
                .cropped(to: CGRect(x: half, y: 0, width: CGFloat(width) - half, height: CGFloat(height)))
            let clear = CIImage(color: .clear)
                .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
            let combined = right.composited(over: clear).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
            cgImage = try #require(engine.context.createCGImage(
                combined,
                from: combined.extent,
                format: .RGBA8,
                colorSpace: GradeEngine.sRGB
            ))
        } else {
            let color = CIImage(color: CIColor(red: 0.75, green: 0.35, blue: 0.2))
                .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
            cgImage = try #require(engine.context.createCGImage(
                color,
                from: color.extent,
                format: .RGBA8,
                colorSpace: GradeEngine.sRGB
            ))
        }

        let utType: UTType = switch url.pathExtension.lowercased() {
        case "png": .png
        case "tiff", "tif": .tiff
        default: .jpeg
        }
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, utType.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [:]
        if includeEXIFAndGPS {
            properties[kCGImagePropertyExifDictionary] = [
                kCGImagePropertyExifDateTimeOriginal: "2026:05:12 10:30:00",
            ]
            properties[kCGImagePropertyTIFFDictionary] = [
                kCGImagePropertyTIFFMake: "LuttyCam",
                kCGImagePropertyTIFFModel: "Lutty M1",
            ]
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 37.7749,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 122.4194,
                kCGImagePropertyGPSLongitudeRef: "W",
            ]
        }
        CGImageDestinationAddImage(writer, cgImage, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(writer))
    }

    private func readProperties(_ url: URL) throws -> [String: Any] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
    }

    private func writeSyntheticVideo(to url: URL, width: Int = 64, height: Int = 114, fps: Int32 = 30) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let pool = try #require(adaptor.pixelBufferPool)
        for frameIndex in 0..<Int(fps) {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var buffer: CVPixelBuffer?
            try #require(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess)
            let pixelBuffer = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
                memset(base, Int32(80 + (frameIndex * 4) % 120), CVPixelBufferGetBytesPerRow(pixelBuffer) * height)
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            try #require(adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frameIndex), timescale: fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed)
    }

    // MARK: - Catalog & Preset Coverage

    @Test(.fastTest) func catalogLists19PhotoAnd12VideoPresetsAndPreservesLegacyAliases() throws {
        let photoPresets = ExportPresetCatalog.presets(for: .photo)
        let videoPresets = ExportPresetCatalog.presets(for: .video)

        #expect(photoPresets.count == 19)
        #expect(videoPresets.count == 12)
        #expect(Set(ExportPresetCatalog.all.map(\.id)).count == ExportPresetCatalog.all.count)

        let expectedPhotoIDs = [
            "original", "instagram-feed", "instagram-portrait", "instagram-square", "instagram-story",
            "whatsapp", "social-wide", "web-2048", "web-email", "portfolio-4k", "png-alpha",
            "print-4x6", "print-5x7", "print-8x10", "print-a4",
            "high-def-image", "archival-tiff", "hdr-heif", "custom-photo",
        ]
        #expect(photoPresets.map(\.id) == expectedPhotoIDs)

        let expectedVideoIDs = [
            "original", "instagram-reel", "instagram-story", "instagram-feed", "vertical-hd",
            "youtube-1080p", "youtube-4k", "whatsapp", "whatsapp-480p",
            "high-def-video", "poster-frame", "custom-video",
        ]
        #expect(videoPresets.map(\.id) == expectedVideoIDs)

        // Legacy custom alias and utility prototype are excluded from UI grids.
        #expect(!photoPresets.contains { $0.id == "custom" || $0.id == "prototype" })
        #expect(!videoPresets.contains { $0.id == "custom" || $0.id == "prototype" })
        #expect(ExportPresetCatalog.definition(for: "custom")?.isLegacyAlias == true)
        #expect(ExportPresetCatalog.definition(for: "prototype")?.category == .utility)

        // Canonical ID mapping for legacy custom.
        #expect(ExportPresetCatalog.canonicalID(for: "custom", isVideo: false) == "custom-photo")
        #expect(ExportPresetCatalog.canonicalID(for: "custom", isVideo: true) == "custom-video")
        #expect(ExportPresetCatalog.canonicalID(for: "print-4x6", isVideo: false) == "print-4x6")

        // Every catalog preset resolves cleanly in ProductionExport.
        for definition in ExportPresetCatalog.all {
            if definition.supportsPhoto {
                let exts = try ProductionExport.outputExtensions(source: Self.syntheticPhoto, preset: definition.id)
                #expect(!exts.isEmpty, "Photo preset \(definition.id) should emit photo extensions")
                #expect(ExportPresetCatalog.supports(presetID: definition.id, isVideo: false))
            } else {
                let exts = try ProductionExport.outputExtensions(source: Self.syntheticPhoto, preset: definition.id)
                #expect(exts.isEmpty, "Video-only preset \(definition.id) should emit no photo extensions")
                #expect(!ExportPresetCatalog.supports(presetID: definition.id, isVideo: false))
            }
            if definition.supportsVideo {
                let exts = try ProductionExport.outputExtensions(source: Self.syntheticVideo, preset: definition.id)
                #expect(!exts.isEmpty, "Video preset \(definition.id) should emit video extensions")
                #expect(ExportPresetCatalog.supports(presetID: definition.id, isVideo: true))
            } else {
                let exts = try ProductionExport.outputExtensions(source: Self.syntheticVideo, preset: definition.id)
                #expect(exts.isEmpty, "Photo-only preset \(definition.id) should emit no video extensions")
                #expect(!ExportPresetCatalog.supports(presetID: definition.id, isVideo: true))
            }
        }

        // ExportSets & InstagramPreflight integration.
        #expect(InstagramPreflight.isInstagramPreset("instagram-square"))
        #expect(ExportSet.validPresetIDs.contains("print-8x10"))
        #expect(ExportSet.validPresetIDs.contains("vertical-hd"))
        #expect(ExportSet.validPresetIDs.contains("hdr-heif"))
        #expect(ExportSet.validPresetIDs.contains("custom-photo"))
        #expect(ExportSet.validPresetIDs.contains("custom-video"))
        #expect(!ExportSet.validPresetIDs.contains("prototype"))
        #expect(ExportSet.presetTitle(for: "print-8x10") == "Print 8×10 in")
        #expect(ExportSet.presetTitle(for: "vertical-hd") == "Shorts / TikTok 9:16")
        // Location is left out of every built-in preset until a person asks for it.
        #expect(ExportPresetCatalog.all.allSatisfy { !ExportSetMember.defaultLocation(forPreset: $0.id, following: .omit) })

        // Section titles and QuickExportValidation dpi integer typing.
        #expect(ExportPresetCategory.web.sectionTitle(for: .photo) == "Web & Portfolio")
        #expect(ExportPresetCategory.web.sectionTitle(for: .video) == "YouTube & Web")
        #expect(ExportPresetCategory.print.sectionTitle(for: .photo) == "Print (300 DPI)")
        let typed = QuickExportValidation.typedSettings(from: ["dpi": "300", "longEdge": "2048"])
        #expect(typed["dpi"] == .int(300))
        #expect(typed["longEdge"] == .int(2048))
    }

    /// New projects export with this preset, so it must never pad, crop or shrink.
    @Test(.fastTest) func originalPresetKeepsShapeAndSize() throws {
        let grade = Grade()
        let photo = try ProductionExport.Configuration(source: Self.syntheticPhoto, preset: "original", settings: [:])
        #expect(photo.extensions == ["jpg"])
        for size in [CGSize(width: 6000, height: 4000), CGSize(width: 48, height: 64)] {
            let plan = try photo.resolve(bounds: CGRect(origin: .zero, size: size), grade: grade, aspect: "keep", ext: "jpg")
            #expect(plan.width == Int(size.width) && plan.height == Int(size.height))
        }

        let video = try ProductionExport.Configuration(source: Self.syntheticVideo, preset: "original", settings: [:])
        #expect(video.extensions == ["mp4"])
        func videoPlan(_ width: Int, _ height: Int) throws -> ProductionExport.Plan {
            try video.resolve(bounds: CGRect(x: 0, y: 0, width: width, height: height), grade: grade,
                              aspect: "keep", ext: "mp4", duration: 10, fps: 30)
        }
        let hd = try videoPlan(1920, 1080)
        #expect(hd.width == 1920 && hd.height == 1080 && hd.codec == "h264" && hd.videoBitrate == 9_331_200)
        let vertical = try videoPlan(2160, 3840)
        #expect(vertical.width == 2160 && vertical.height == 3840 && vertical.codec == "h264")
        // H.264 stops at 4096 pixels a side.
        let large = try videoPlan(5760, 3240)
        #expect(large.width == 5760 && large.height == 3240 && large.codec == "hevc")
    }

    // MARK: - Auto-Orientation & Sizing

    @Test(.fastTest) func printPresetsAutoOrientAndHonorOrientationOverrides() throws {
        let landscapeBounds = CGRect(x: 0, y: 0, width: 64, height: 48)
        let portraitBounds = CGRect(x: 0, y: 0, width: 48, height: 64)
        let grade = Grade()

        let autoConfig = try ProductionExport.Configuration(source: Self.syntheticPhoto, preset: "print-4x6", settings: [:])
        let landscapePlan = try autoConfig.resolve(bounds: landscapeBounds, grade: grade, aspect: "set", ext: "jpg")
        #expect(landscapePlan.width == 1800 && landscapePlan.height == 1200)
        #expect(landscapePlan.dpi == 300)
        #expect(landscapePlan.crop.width > landscapePlan.crop.height)

        let portraitPlan = try autoConfig.resolve(bounds: portraitBounds, grade: grade, aspect: "set", ext: "jpg")
        #expect(portraitPlan.width == 1200 && portraitPlan.height == 1800)
        #expect(portraitPlan.crop.height > portraitPlan.crop.width)

        let forcePortrait = try ProductionExport.Configuration(
            source: Self.syntheticPhoto, preset: "print-4x6", settings: ["orientation": "portrait"]
        )
        let forcedPortraitPlan = try forcePortrait.resolve(bounds: landscapeBounds, grade: grade, aspect: "keep", ext: "jpg")
        #expect(forcedPortraitPlan.width == 1200 && forcedPortraitPlan.height == 1800)

        let forceLandscape = try ProductionExport.Configuration(
            source: Self.syntheticPhoto, preset: "print-4x6", settings: ["orientation": "landscape"]
        )
        let forcedLandscapePlan = try forceLandscape.resolve(bounds: portraitBounds, grade: grade, aspect: "keep", ext: "jpg")
        #expect(forcedLandscapePlan.width == 1800 && forcedLandscapePlan.height == 1200)

        // Check print-5x7, print-8x10, print-a4 default sizes & formats.
        let p57 = try ProductionExport.Configuration(source: Self.syntheticPhoto, preset: "print-5x7", settings: [:])
        #expect(p57.extensions == ["jpg"])
        let p57Plan = try p57.resolve(bounds: portraitBounds, grade: grade, aspect: "keep", ext: "jpg")
        #expect(p57Plan.width == 1500 && p57Plan.height == 2100 && p57Plan.dpi == 300)

        let p810 = try ProductionExport.Configuration(source: Self.syntheticPhoto, preset: "print-8x10", settings: [:])
        #expect(p810.extensions == ["tiff"])
        let p810Plan = try p810.resolve(bounds: landscapeBounds, grade: grade, aspect: "keep", ext: "tiff")
        #expect(p810Plan.width == 3000 && p810Plan.height == 2400 && p810Plan.stillBitDepth == 16)

        let pA4 = try ProductionExport.Configuration(source: Self.syntheticPhoto, preset: "print-a4", settings: [:])
        #expect(pA4.extensions == ["tiff"])
        let pA4Plan = try pA4.resolve(bounds: portraitBounds, grade: grade, aspect: "keep", ext: "tiff")
        #expect(pA4Plan.width == 2480 && pA4Plan.height == 3508 && pA4Plan.dpi == 300)
    }

    @Test(.fastTest) func maxLongEdgeCapsLargePhotosWithoutUpscalingSmallPhotos() throws {
        let small = CGRect(x: 0, y: 0, width: 800, height: 600)
        let large = CGRect(x: 0, y: 0, width: 6000, height: 4000)
        let grade = Grade()

        for (preset, cap) in [
            ("whatsapp", 1600),
            ("social-wide", 2048),
            ("web-2048", 2048),
            ("portfolio-4k", 3840),
        ] {
            let config = try ProductionExport.Configuration(source: Self.syntheticPhoto, preset: preset, settings: [:])
            let smallPlan = try config.resolve(bounds: small, grade: grade, aspect: "keep", ext: "jpg")
            #expect(smallPlan.width == 800 && smallPlan.height == 600, "\(preset) should not upscale small still")
            let largePlan = try config.resolve(bounds: large, grade: grade, aspect: "keep", ext: "jpg")
            #expect(max(largePlan.width, largePlan.height) == cap, "\(preset) should cap long edge to \(cap)")
        }

        // WhatsApp video keeps its original 1280 px behavior untouched.
        let waVideo = try ProductionExport.Configuration(source: Self.syntheticVideo, preset: "whatsapp", settings: [:])
        let waVideoPlan = try waVideo.resolve(bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                              grade: grade, aspect: "keep", ext: "mp4", duration: 10, fps: 30)
        #expect(waVideoPlan.width == 1280 && waVideoPlan.height == 720 && waVideoPlan.videoBitrate == 2_500_000)
    }

    // MARK: - Real ImageIO Properties: DPI, HEIF 10-bit HDR, Privacy, Alpha, Color Spaces

    @Test(.fastTest) func exportedFilesWriteExactDPIAnd10BitHDRHEIFProperties() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = dir.appending(path: "source.jpg")
        try writeTaggedStill(to: source, width: 64, height: 48)
        let grade = Grade()

        // 1. print-8x10 TIFF at 300 DPI (override small size via custom-photo? No, test real print-8x10 or tiny source!)
        // Even with 64x48 source, print-8x10 outputs 3000x2400; test print-4x6 JPEG 300 DPI and print-8x10 TIFF 300 DPI.
        let tiffOut = dir.appending(path: "print-8x10.tiff")
        try await ProductionExport.run(source: source, grade: grade, destination: tiffOut,
                                       preset: "print-8x10", aspect: "keep", includeLocation: false, settings: [:])
        let tiffProps = try readProperties(tiffOut)
        #expect((tiffProps[kCGImagePropertyDPIWidth as String] as? NSNumber)?.intValue == 300)
        #expect((tiffProps[kCGImagePropertyDPIHeight as String] as? NSNumber)?.intValue == 300)
        #expect((tiffProps[kCGImagePropertyDepth as String] as? NSNumber)?.intValue == 16)
        let tiffDict = try #require(tiffProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        #expect((tiffDict[kCGImagePropertyTIFFXResolution as String] as? NSNumber)?.intValue == 300)
        #expect((tiffDict[kCGImagePropertyTIFFYResolution as String] as? NSNumber)?.intValue == 300)
        #expect((tiffDict[kCGImagePropertyTIFFResolutionUnit as String] as? NSNumber)?.intValue == 2)

        // 2. print-4x6 JPEG at 300 DPI
        let jpgOut = dir.appending(path: "print-4x6.jpg")
        try await ProductionExport.run(source: source, grade: grade, destination: jpgOut,
                                       preset: "print-4x6", aspect: "keep", includeLocation: false, settings: [:])
        let jpgProps = try readProperties(jpgOut)
        #expect((jpgProps[kCGImagePropertyDPIWidth as String] as? NSNumber)?.intValue == 300)
        #expect((jpgProps[kCGImagePropertyDPIHeight as String] as? NSNumber)?.intValue == 300)
        let jfifDict = try #require(jpgProps[kCGImagePropertyJFIFDictionary as String] as? [String: Any])
        #expect((jfifDict[kCGImagePropertyJFIFXDensity as String] as? NSNumber)?.intValue == 300)
        #expect((jfifDict[kCGImagePropertyJFIFYDensity as String] as? NSNumber)?.intValue == 300)
        let jpgTiff = try #require(jpgProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        #expect((jpgTiff[kCGImagePropertyTIFFXResolution as String] as? NSNumber)?.intValue == 300)

        // 3. png-alpha PNG at 150 DPI
        let pngOut = dir.appending(path: "alpha-150.png")
        try await ProductionExport.run(source: source, grade: grade, destination: pngOut,
                                       preset: "png-alpha", aspect: "keep", includeLocation: false, settings: ["dpi": "150"])
        let pngProps = try readProperties(pngOut)
        #expect((pngProps[kCGImagePropertyDPIWidth as String] as? NSNumber)?.intValue == 150)
        #expect((pngProps[kCGImagePropertyDPIHeight as String] as? NSNumber)?.intValue == 150)
        let pngDict = try #require(pngProps[kCGImagePropertyPNGDictionary as String] as? [String: Any])
        let expectedPPM = Int((150.0 / 0.0254).rounded())
        #expect((pngDict[kCGImagePropertyPNGXPixelsPerMeter as String] as? NSNumber)?.intValue == expectedPPM)
        #expect((pngDict[kCGImagePropertyPNGYPixelsPerMeter as String] as? NSNumber)?.intValue == expectedPPM)

        // 4. hdr-heif HEIC at 600 DPI (10-bit)
        if MediaFormats.capabilities.stillFormats.contains(.heif) {
            let heicOut = dir.appending(path: "hdr-600.heic")
            let heicPlan = try await ProductionExport.plan(source: source, grade: grade, destination: heicOut,
                                                           preset: "hdr-heif", aspect: "keep", settings: ["dpi": "600"])
            #expect(heicPlan.codec == "heif" && heicPlan.stillBitDepth == 10 && heicPlan.stillHDR && heicPlan.dpi == 600)
            try await ProductionExport.run(source: source, grade: grade, destination: heicOut,
                                           preset: "hdr-heif", aspect: "keep", includeLocation: true, settings: ["dpi": "600"])
            let heicProps = try readProperties(heicOut)
            #expect((heicProps[kCGImagePropertyDPIWidth as String] as? NSNumber)?.intValue == 600)
            #expect((heicProps[kCGImagePropertyDPIHeight as String] as? NSNumber)?.intValue == 600)
            #expect((heicProps[kCGImagePropertyDepth as String] as? NSNumber)?.intValue == 10)
            let probed = try await MediaFormats.probe(heicOut)
            #expect(probed.container == "heif" && probed.decoderAvailable)
        }
    }

    @Test(.fastTest) func metadataPrivacyStripGPSAndIncludeMetadataOffAndArchivalTIFF() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = dir.appending(path: "tagged.jpg")
        try writeTaggedStill(to: source, width: 64, height: 48, includeEXIFAndGPS: true)
        let grade = Grade()

        // 1. stripGPS=on keeps EXIF DateTimeOriginal and TIFF Model while removing GPS even if includeLocation=true.
        let strippedGPS = dir.appending(path: "stripped-gps.jpg")
        try await ProductionExport.run(source: source, grade: grade, destination: strippedGPS,
                                       preset: "web-2048", aspect: "keep", includeLocation: true,
                                       settings: ["stripGPS": "on"])
        let gpsProps = try readProperties(strippedGPS)
        #expect(gpsProps[kCGImagePropertyGPSDictionary as String] == nil)
        let gpsExif = try #require(gpsProps[kCGImagePropertyExifDictionary as String] as? [String: Any])
        #expect(gpsExif[kCGImagePropertyExifDateTimeOriginal as String] as? String == "2026:05:12 10:30:00")
        let gpsTiff = try #require(gpsProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        #expect(gpsTiff[kCGImagePropertyTIFFModel as String] as? String == "Lutty M1")

        // 2. includeMetadata=off strips EXIF, camera tags, IPTC, and GPS while keeping DPI.
        let noMeta = dir.appending(path: "no-meta.jpg")
        try await ProductionExport.run(source: source, grade: grade, destination: noMeta,
                                       preset: "custom-photo", aspect: "keep", includeLocation: true,
                                       settings: ["includeMetadata": "off", "dpi": "300"])
        let noMetaProps = try readProperties(noMeta)
        #expect(noMetaProps[kCGImagePropertyGPSDictionary as String] == nil)
        #expect(noMetaProps[kCGImagePropertyIPTCDictionary as String] == nil)
        let noMetaExif = noMetaProps[kCGImagePropertyExifDictionary as String] as? [String: Any]
        #expect(noMetaExif?[kCGImagePropertyExifDateTimeOriginal as String] == nil)
        let noMetaTiff = noMetaProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        #expect(noMetaTiff?[kCGImagePropertyTIFFModel as String] == nil)
        #expect(noMetaTiff?[kCGImagePropertyTIFFMake as String] == nil)
        #expect((noMetaProps[kCGImagePropertyDPIWidth as String] as? NSNumber)?.intValue == 300)
        #expect((noMetaProps[kCGImagePropertyDPIHeight as String] as? NSNumber)?.intValue == 300)

        // 3. archival-tiff keeps EXIF/GPS, LZW default (5), uncompressed (1), ProPhoto RGB & Adobe RGB profiles.
        let archivalLZW = dir.appending(path: "archival-lzw.tiff")
        try await ProductionExport.run(source: source, grade: grade, destination: archivalLZW,
                                       preset: "archival-tiff", aspect: "keep", includeLocation: true,
                                       settings: ["colorSpace": "prophoto-rgb"])
        let lzwProps = try readProperties(archivalLZW)
        #expect((lzwProps[kCGImagePropertyDepth as String] as? NSNumber)?.intValue == 16)
        #expect(lzwProps[kCGImagePropertyGPSDictionary as String] != nil)
        let lzwTiff = try #require(lzwProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        #expect((lzwTiff[kCGImagePropertyTIFFCompression as String] as? NSNumber)?.intValue == 5)
        let lzwProfile = (lzwProps[kCGImagePropertyProfileName as String] as? String) ?? ""
        #expect(lzwProfile.contains("ROMM") || lzwProfile.contains("ProPhoto"))

        let archivalNone = dir.appending(path: "archival-none.tiff")
        try await ProductionExport.run(source: source, grade: grade, destination: archivalNone,
                                       preset: "archival-tiff", aspect: "keep", includeLocation: false,
                                       settings: ["compression": "none", "bitDepth": "8", "colorSpace": "adobe-rgb"])
        let noneProps = try readProperties(archivalNone)
        #expect((noneProps[kCGImagePropertyDepth as String] as? NSNumber)?.intValue == 8)
        let noneTiff = try #require(noneProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
        #expect((noneTiff[kCGImagePropertyTIFFCompression as String] as? NSNumber)?.intValue == 1)
        let adobeProfile = (noneProps[kCGImagePropertyProfileName as String] as? String) ?? ""
        #expect(adobeProfile.contains("Adobe RGB"))
    }

    @Test(.fastTest) func pngAlphaPreservesTransparencyAndWebEmailFitsUnder500KB() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }

        let alphaSource = dir.appending(path: "alpha-src.png")
        try writeTaggedStill(to: alphaSource, width: 64, height: 48, includeAlpha: true, includeEXIFAndGPS: false)

        let alphaOut = dir.appending(path: "alpha-out.png")
        var grade = Grade()
        grade.autoMode = .off
        let alphaPlan = try await ProductionExport.plan(source: alphaSource, grade: grade, destination: alphaOut,
                                                        preset: "png-alpha", aspect: "keep")
        #expect(alphaPlan.preservesAlpha && alphaPlan.stillColorSpace == .displayP3 && alphaPlan.stillBitDepth == 8)
        try await ProductionExport.run(source: alphaSource, grade: grade, destination: alphaOut,
                                       preset: "png-alpha", aspect: "keep", includeLocation: false, settings: [:])
        let engine = GradeEngine()
        let rendered = try engine.openStill(alphaOut)
        var leftPx = [UInt8](repeating: 0, count: 4)
        var rightPx = [UInt8](repeating: 0, count: 4)
        leftPx.withUnsafeMutableBytes { buf in
            engine.context.render(rendered, toBitmap: buf.baseAddress!, rowBytes: 4,
                                  bounds: CGRect(x: 8, y: 24, width: 1, height: 1),
                                  format: .RGBA8, colorSpace: GradeEngine.sRGB)
        }
        rightPx.withUnsafeMutableBytes { buf in
            engine.context.render(rendered, toBitmap: buf.baseAddress!, rowBytes: 4,
                                  bounds: CGRect(x: 48, y: 24, width: 1, height: 1),
                                  format: .RGBA8, colorSpace: GradeEngine.sRGB)
        }
        #expect(leftPx[3] == 0)
        #expect(abs(Int(rightPx[3]) - 128) <= 2)

        // png-alpha rejects targetBytes.
        #expect(throws: LuttyError.self) {
            _ = try ProductionExport.outputExtensions(source: alphaSource, preset: "png-alpha",
                                                      settings: ["targetBytes": "200000"])
        }

        // web-email stays <= 500_000 bytes on a noisy high-entropy 800x600 image.
        let noisySource = dir.appending(path: "noisy.png")
        try writeTaggedStill(to: noisySource, width: 800, height: 600, highEntropyNoise: true, includeEXIFAndGPS: false)
        let emailOut = dir.appending(path: "email.jpg")
        let emailPlan = try await ProductionExport.plan(source: noisySource, grade: grade, destination: emailOut,
                                                        preset: "web-email", aspect: "keep")
        #expect(emailPlan.targetBytes == 500_000 && emailPlan.dpi == 72)
        try await ProductionExport.run(source: noisySource, grade: grade, destination: emailOut,
                                       preset: "web-email", aspect: "keep", includeLocation: false, settings: [:])
        let emailSize = try #require(emailOut.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(emailSize > 0 && emailSize <= 500_000)
    }

    @Test(.fastTest) func stillColorSpacesAndHDRGamutMapping() throws {
        // Parse all 4 StillColorSpace settings & aliases.
        #expect(try StillColorSpace(setting: "srgb") == .sRGB)
        #expect(try StillColorSpace(setting: "display-p3") == .displayP3)
        #expect(try StillColorSpace(setting: "adobe-rgb") == .adobeRGB)
        #expect(try StillColorSpace(setting: "adobergb") == .adobeRGB)
        #expect(try StillColorSpace(setting: "prophoto-rgb") == .proPhotoRGB)
        #expect(try StillColorSpace(setting: "prophoto") == .proPhotoRGB)
        #expect(try StillColorSpace(setting: "romm-rgb") == .proPhotoRGB)
        #expect(throws: LuttyError.self) { _ = try StillColorSpace(setting: "cmyk") }

        let engine = GradeEngine()
        let linearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!

        // In-gamut mid-tone round-trips accurately through Adobe RGB and ProPhoto RGB gamut mapping.
        let inGamut = CIImage(color: CIColor(red: 0.4, green: 0.55, blue: 0.25, colorSpace: linearSRGB)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
        for space in StillColorSpace.allCases {
            let mapped = StillGamutMapping.apply(inGamut, to: space)
            var px = [Float](repeating: 0, count: 4)
            engine.context.render(mapped, toBitmap: &px, rowBytes: 16,
                                  bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                                  format: .RGBAf, colorSpace: linearSRGB)
            #expect(abs(px[0] - 0.4) < 0.01 && abs(px[1] - 0.55) < 0.01 && abs(px[2] - 0.25) < 0.01)
        }

        // applyHDR preserves HDR highlight > 1.0 while projecting negative channels to >= 0.
        // Use bitmapData because CIColor constants are clamped to [0, 1] by Core Image.
        var hdrFloats = [Float](repeating: 0, count: 4 * 4 * 4)
        for i in 0..<16 {
            hdrFloats[i * 4 + 0] = 2.0
            hdrFloats[i * 4 + 1] = -0.2
            hdrFloats[i * 4 + 2] = 0.4
            hdrFloats[i * 4 + 3] = 1.0
        }
        let hdrData = hdrFloats.withUnsafeBytes { Data($0) }
        let hdrOutOfGamut = CIImage(bitmapData: hdrData, bytesPerRow: 4 * 16, size: CGSize(width: 4, height: 4),
                                    format: .RGBAf, colorSpace: linearP3)
        let hdrMapped = StillGamutMapping.applyHDR(hdrOutOfGamut, to: .displayP3)
        var hdrPx = [Float](repeating: 0, count: 4)
        engine.context.render(hdrMapped, toBitmap: &hdrPx, rowBytes: 16,
                              bounds: CGRect(x: 1, y: 1, width: 1, height: 1),
                              format: .RGBAf, colorSpace: linearP3)
        #expect(hdrPx[0] > 1.9, "HDR highlight should not clamp to 1.0")
        #expect(hdrPx[1] >= -0.005, "Negative channel should project onto gamut boundary")

        // Plan Codable backwards compatibility for new fields.
        let config = try ProductionExport.Configuration(source: Self.syntheticPhoto, preset: "print-4x6", settings: ["stripGPS": "on"])
        let plan = try config.resolve(bounds: CGRect(x: 0, y: 0, width: 64, height: 48), grade: Grade(), aspect: "keep", ext: "jpg")
        let encoded = try JSONEncoder().encode(plan)
        let roundTrip = try JSONDecoder().decode(ProductionExport.Plan.self, from: encoded)
        #expect(roundTrip.dpi == 300 && roundTrip.stripGPS && roundTrip.includeMetadata && !roundTrip.stillHDR)

        var legacyObj = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for key in ["dpi", "includeMetadata", "stripGPS", "tiffCompression", "stillHDR"] {
            legacyObj.removeValue(forKey: key)
        }
        let legacyDecoded = try JSONDecoder().decode(ProductionExport.Plan.self, from: JSONSerialization.data(withJSONObject: legacyObj))
        #expect(legacyDecoded.dpi == nil && legacyDecoded.includeMetadata && !legacyDecoded.stripGPS && !legacyDecoded.stillHDR)
    }

    // MARK: - Vertical HD Video Preset (Plan & Media Encode)

    @Test(.fastTest) func verticalHDPresetPlanAndValidation() throws {
        #expect(try ProductionExport.outputExtensions(source: Self.syntheticPhoto, preset: "vertical-hd").isEmpty)
        #expect(try ProductionExport.outputExtensions(source: Self.syntheticVideo, preset: "vertical-hd") == ["mp4"])
        #expect(ProductionExport.defaultLoudnessTarget(forPreset: "vertical-hd") == .social)

        let sdrConfig = try ProductionExport.Configuration(source: Self.syntheticVideo, preset: "vertical-hd", settings: [:])
        let sdrPlan = try sdrConfig.resolve(bounds: CGRect(x: 0, y: 0, width: 1080, height: 1920),
                                            grade: Grade(), aspect: "keep", ext: "mp4", duration: 15, fps: 60,
                                            audioTrackCount: 1)
        #expect(sdrPlan.width == 1080 && sdrPlan.height == 1920)
        #expect(sdrPlan.codec == "h264" && sdrPlan.videoBitrate == 12_000_000 && sdrPlan.audioBitrate == 160_000)
        #expect(sdrPlan.framesPerSecond == 60 && sdrPlan.dynamicRange == .sdr)

        let hlgConfig = try ProductionExport.Configuration(
            source: Self.syntheticVideo, preset: "vertical-hd", settings: ["dynamicRange": "hlg"]
        )
        let hlgPlan = try hlgConfig.resolve(bounds: CGRect(x: 0, y: 0, width: 1080, height: 1920),
                                            grade: Grade(), aspect: "keep", ext: "mp4", duration: 15, fps: 60)
        #expect(hlgPlan.codec == "hevc-10bit" && hlgPlan.videoBitrate == 16_000_000 && hlgPlan.dynamicRange == .hlg)

        #expect(throws: LuttyError.self) {
            _ = try ProductionExport.Configuration(
                source: Self.syntheticVideo, preset: "vertical-hd",
                settings: ["dynamicRange": "hlg", "codec": "h264"]
            )
        }
    }

    @Test(.tags(.media), .mediaTest) func verticalHDEncodesOneSecondSyntheticClip() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = dir.appending(path: "clip.mov")
        try await writeSyntheticVideo(to: source, width: 64, height: 114, fps: 30)
        let output = dir.appending(path: "vertical.mp4")

        let plan = try await ProductionExport.plan(source: source, grade: Grade(), destination: output,
                                                   preset: "vertical-hd", aspect: "keep")
        #expect(plan.width == 1080 && plan.height == 1920 && plan.codec == "h264")
        try await ProductionExport.run(source: source, grade: Grade(), destination: output,
                                       preset: "vertical-hd", aspect: "keep", includeLocation: false, settings: [:])
        let probe = try await MediaFormats.probe(output)
        #expect(probe.container == "mp4" && probe.width == 1080 && probe.height == 1920)
        #expect(probe.videoTracks.first?.codec == "h264")
    }

    // MARK: - UserExportPresetStore & Integration

    @Test(.fastTest) func userExportPresetStoreLifecycleForwardCompatAndExportIntegration() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }

        let storePath = dir.appending(path: "ExportPresets.json")
        let previousEnv = ProcessInfo.processInfo.environment["LUTTY_EXPORT_PRESETS_PATH"]
        setenv("LUTTY_EXPORT_PRESETS_PATH", storePath.path, 1)
        defer {
            if let previousEnv {
                setenv("LUTTY_EXPORT_PRESETS_PATH", previousEnv, 1)
            } else {
                unsetenv("LUTTY_EXPORT_PRESETS_PATH")
            }
        }

        let store = UserExportPresetStore.shared
        #expect(store.fileURL == storePath.standardizedFileURL)
        #expect(store.loadError == nil)

        // Save, slug dedup, reload, rename, remove.
        let saved1 = try store.save(UserExportPreset(
            name: "Client Web 150 DPI",
            mediaKind: .photo,
            basePreset: "web-2048",
            aspect: "keep",
            includeLocation: false,
            includeMetadata: true,
            settings: ["dpi": "150", "quality": "0.9"]
        ))
        #expect(saved1.id == "user:client-web-150-dpi")
        #expect(ExportPresetCatalog.supports(presetID: saved1.id, isVideo: false))
        #expect(!ExportPresetCatalog.supports(presetID: saved1.id, isVideo: true))
        #expect(ExportSet.presetTitle(for: saved1.id) == "Client Web 150 DPI")
        // A saved preset's own choice wins over the setting.
        #expect(!ExportSetMember.defaultLocation(forPreset: saved1.id, following: .include))

        // Slug deduplication when two distinct names slugify identically.
        let dup1 = try store.save(UserExportPreset(
            name: "My Print!",
            mediaKind: .photo,
            basePreset: "print-4x6",
            settings: ["colorSpace": "adobe-rgb"]
        ))
        let dup2 = try store.save(UserExportPreset(
            name: "My Print?",
            mediaKind: .photo,
            basePreset: "print-4x6",
            settings: ["colorSpace": "prophoto-rgb"]
        ))
        #expect(dup1.id == "user:my-print")
        #expect(dup2.id == "user:my-print-2")

        // Rename keeps ID stable.
        let renamed = try store.rename(id: saved1.id, to: "Gallery Web 150")
        #expect(renamed.id == saved1.id && renamed.name == "Gallery Web 150")
        #expect(store.preset(idOrName: "gallery web 150")?.id == saved1.id)

        // Reload from disk into a fresh store instance.
        let reloadedStore = UserExportPresetStore(fileURL: storePath)
        #expect(reloadedStore.allPresets(kind: .photo).count == 3)
        #expect(reloadedStore.preset(id: saved1.id)?.name == "Gallery Web 150")

        // Execute ProductionExport.plan and ProductionExport.run using user:<slug> preset.
        let source = dir.appending(path: "user-src.jpg")
        try writeTaggedStill(to: source, width: 64, height: 48, includeEXIFAndGPS: true)
        let out = dir.appending(path: "user-out.jpg")
        let plan = try await ProductionExport.plan(source: source, grade: Grade(), destination: out,
                                                   preset: saved1.id, aspect: "keep")
        #expect(plan.dpi == 150 && plan.stripGPS && plan.includeMetadata && plan.jpegQuality == 0.9)
        // Media kind enforcement rejects video for photo user preset.
        #expect(try ProductionExport.outputExtensions(source: Self.syntheticVideo, preset: saved1.id).isEmpty)

        // Caller override beats saved settings (`stripGPS: off` allows GPS when includeLocation=true).
        let overridePlan = try await ProductionExport.plan(source: source, grade: Grade(), destination: out,
                                                           preset: saved1.id, aspect: "keep",
                                                           settings: ["dpi": "240", "stripGPS": "off"])
        #expect(overridePlan.dpi == 240 && !overridePlan.stripGPS)

        try await ProductionExport.run(source: source, grade: Grade(), destination: out,
                                       preset: saved1.id, aspect: "keep", includeLocation: true, settings: [:])
        let props = try readProperties(out)
        #expect((props[kCGImagePropertyDPIWidth as String] as? NSNumber)?.intValue == 150)
        #expect(props[kCGImagePropertyGPSDictionary as String] == nil, "includeLocation: false on saved preset strips GPS")

        // Video user preset delegates loudness target to basePreset.
        let videoPreset = try store.save(UserExportPreset(
            name: "Reels HLG",
            mediaKind: .video,
            basePreset: "vertical-hd",
            settings: ["dynamicRange": "hlg", "codec": "hevc-10bit"]
        ))
        #expect(ProductionExport.defaultLoudnessTarget(forPreset: videoPreset.id) == .social)

        // Remove by idOrName.
        let removed = try store.remove(idOrName: "My Print?")
        #expect(removed?.id == dup2.id)
        #expect(store.preset(id: dup2.id) == nil)

        // QuickExportConfiguration, AutomationWorkflow & PortableEditRecipe compatibility.
        let quick = QuickExportConfiguration(preset: saved1.id, aspect: "keep", location: false, settings: ["dpi": "150"])
        #expect(quick.displayTitle == "Gallery Web 150")
        let quickDecoded = try JSONDecoder().decode(QuickExportConfiguration.self, from: JSONEncoder().encode(quick))
        #expect(quickDecoded == quick)

        let recipe = try PortableEditRecipe(name: "Export Smoke", grade: Grade(), groups: [.picture])
        let recipeDecoded = try JSONDecoder().decode(PortableEditRecipe.self, from: JSONEncoder().encode(recipe))
        #expect(recipeDecoded.name == "Export Smoke")

        let workflow = AutomationWorkflow(name: "Export Workflow", steps: [])
        let workflowDecoded = try JSONDecoder().decode(AutomationWorkflow.self, from: JSONEncoder().encode(workflow))
        #expect(workflowDecoded.name == "Export Workflow")

        // Forward-compat: version > currentVersion refuses writes without touching disk.
        let futureURL = dir.appending(path: "future-v2.json")
        let futureData = Data(#"{"version":2,"presets":[{"id":"user:v2","name":"V2","mediaKind":"photo","basePreset":"web-2048"}]}"#.utf8)
        try futureData.write(to: futureURL)
        let futureStore = UserExportPresetStore(fileURL: futureURL)
        #expect(futureStore.loadError != nil)
        #expect(throws: LuttyError.self) { try futureStore.checkReadable() }
        #expect(throws: LuttyError.self) {
            try futureStore.save(UserExportPreset(name: "Safe", mediaKind: .photo, basePreset: "web-2048"))
        }
        #expect(try Data(contentsOf: futureURL) == futureData)

        // Unknown base preset in v1 is preserved losslessly across saves/removals.
        let unknownBaseURL = dir.appending(path: "unknown-base.json")
        let unknownPayload = """
        {
          "version": 1,
          "presets": [
            {
              "id": "user:known",
              "name": "Known Photo",
              "mediaKind": "photo",
              "basePreset": "web-2048",
              "aspect": "keep",
              "includeLocation": false,
              "includeMetadata": true,
              "settings": {"dpi": "72"}
            },
            {
              "id": "user:future-8k",
              "name": "Future 8K Still",
              "mediaKind": "photo",
              "basePreset": "future-8k-raw",
              "aspect": "set",
              "includeLocation": true,
              "includeMetadata": true,
              "extraFutureKey": {"nested": [7, 8]},
              "settings": {"codec": "jxl"}
            }
          ]
        }
        """
        try Data(unknownPayload.utf8).write(to: unknownBaseURL)
        let compatStore = UserExportPresetStore(fileURL: unknownBaseURL)
        #expect(compatStore.loadError == nil)
        #expect(compatStore.allPresets().map(\.id) == ["user:known"])
        #expect(throws: LuttyError.self) {
            try compatStore.save(UserExportPreset(name: "Future 8K Still", mediaKind: .photo, basePreset: "web-2048"))
        }
        _ = try compatStore.save(UserExportPreset(name: "Another Photo", mediaKind: .photo, basePreset: "web-2048"))
        _ = try compatStore.remove(id: "user:known")
        let rawObj = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: unknownBaseURL)) as? [String: Any])
        let rawPresets = try #require(rawObj["presets"] as? [[String: Any]])
        let preserved = try #require(rawPresets.first { ($0["id"] as? String) == "user:future-8k" })
        let nested = try #require((preserved["extraFutureKey"] as? [String: Any])?["nested"] as? [Int])
        #expect(nested == [7, 8])
    }

    // MARK: - Stage 5 Coverage Gaps (1-6)

    private func writeSyntheticVideoWithGPS(to url: URL, width: Int = 64, height: Int = 36, fps: Int32 = 15) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let isoLocation = AVMutableMetadataItem()
        isoLocation.identifier = .quickTimeMetadataLocationISO6709
        isoLocation.value = "+37.7749-122.4194/" as NSString
        isoLocation.dataType = kCMMetadataBaseDataType_UTF8 as String
        writer.metadata = [isoLocation]

        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let pool = try #require(adaptor.pixelBufferPool)
        for frameIndex in 0..<Int(fps) {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var buffer: CVPixelBuffer?
            try #require(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess)
            let pixelBuffer = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let base = CVPixelBufferGetBaseAddress(pixelBuffer) {
                memset(base, Int32(90 + (frameIndex * 5) % 100), CVPixelBufferGetBytesPerRow(pixelBuffer) * height)
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])
            try #require(adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: CMTimeValue(frameIndex), timescale: fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed)
    }

    private func videoHasLocationMetadata(_ url: URL) async throws -> Bool {
        let asset = AVURLAsset(url: url)
        let items = try await asset.load(.metadata)
        for item in items {
            if item.commonKey == .commonKeyLocation
                || item.identifier == .commonIdentifierLocation
                || item.identifier == .quickTimeMetadataLocationISO6709
                || item.identifier == .quickTimeUserDataLocationISO6709 {
                return true
            }
        }
        return false
    }

    @Test(.tags(.media), .mediaTest) func videoGPSPrivacyStripGPSUserPresetPosterFrameAndReelCover() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }

        let storePath = dir.appending(path: "ExportPresets.json")
        let previousEnv = ProcessInfo.processInfo.environment["LUTTY_EXPORT_PRESETS_PATH"]
        setenv("LUTTY_EXPORT_PRESETS_PATH", storePath.path, 1)
        defer {
            if let previousEnv {
                setenv("LUTTY_EXPORT_PRESETS_PATH", previousEnv, 1)
            } else {
                unsetenv("LUTTY_EXPORT_PRESETS_PATH")
            }
        }

        let source = dir.appending(path: "gps-clip.mov")
        try await writeSyntheticVideoWithGPS(to: source)
        #expect(try await videoHasLocationMetadata(source))

        // 1. includeLocation=true without stripGPS preserves GPS metadata.
        let keptOut = dir.appending(path: "kept.mov")
        try await ProductionExport.run(
            source: source, grade: Grade(), destination: keptOut,
            preset: "custom-video", aspect: "keep", includeLocation: true,
            settings: ["container": "mov", "codec": "h264"]
        )
        #expect(try await videoHasLocationMetadata(keptOut))

        // 2. stripGPS=on strips GPS metadata even when includeLocation=true.
        let strippedOut = dir.appending(path: "stripped.mov")
        try await ProductionExport.run(
            source: source, grade: Grade(), destination: strippedOut,
            preset: "custom-video", aspect: "keep", includeLocation: true,
            settings: ["container": "mov", "codec": "h264", "stripGPS": "on"]
        )
        #expect(!(try await videoHasLocationMetadata(strippedOut)))

        // 3. Saved video UserExportPreset with includeLocation=false strips GPS even when caller passes includeLocation=true.
        let store = UserExportPresetStore.shared
        let noGPSPreset = try store.save(UserExportPreset(
            name: "Private Clip MOV",
            mediaKind: .video,
            basePreset: "custom-video",
            aspect: "keep",
            includeLocation: false,
            includeMetadata: true,
            settings: ["container": "mov", "codec": "h264"]
        ))
        let userOut = dir.appending(path: "user-stripped.mov")
        try await ProductionExport.run(
            source: source, grade: Grade(), destination: userOut,
            preset: noGPSPreset.id, aspect: "keep", includeLocation: true, settings: [:]
        )
        #expect(!(try await videoHasLocationMetadata(userOut)))

        // 4. Video poster-frame honors DPI, stripGPS, and includeMetadata=off.
        let posterOut = dir.appending(path: "poster.jpg")
        try await ProductionExport.run(
            source: source, grade: Grade(), destination: posterOut,
            preset: "poster-frame", aspect: "keep", includeLocation: true,
            settings: ["dpi": "150", "stripGPS": "on", "includeMetadata": "off"]
        )
        let posterProps = try readProperties(posterOut)
        #expect((posterProps[kCGImagePropertyDPIWidth as String] as? NSNumber)?.intValue == 150)
        #expect(posterProps[kCGImagePropertyGPSDictionary as String] == nil)
        #expect(posterProps[kCGImagePropertyIPTCDictionary as String] == nil)

        // 5. ReelCover.exportCover forwards DPI and privacy settings.
        let coverOut = dir.appending(path: "reel-cover.jpg")
        _ = try await ReelCover.exportCover(
            from: source, grade: Grade(), to: coverOut,
            preset: "instagram-reel", aspect: "set", includeLocation: true,
            settings: ["dpi": "150", "includeMetadata": "off", "stripGPS": "on"]
        )
        let coverProps = try readProperties(coverOut)
        #expect((coverProps[kCGImagePropertyDPIWidth as String] as? NSNumber)?.intValue == 150)
        #expect(coverProps[kCGImagePropertyGPSDictionary as String] == nil)
        #expect(coverProps[kCGImagePropertyIPTCDictionary as String] == nil)
    }

    @Test(.fastTest) func hdrHEIFPixelFidelityColorSpaceEnforcementAnd10BitSDRHEIF() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. HDR HEIF rejects non-Display-P3 color spaces across both hdr-heif and custom-photo.
        for badSpace in ["srgb", "adobe-rgb", "prophoto-rgb"] {
            #expect(throws: LuttyError.self) {
                _ = try ProductionExport.Configuration(
                    source: Self.syntheticPhoto, preset: "hdr-heif", settings: ["colorSpace": badSpace]
                )
            }
            #expect(throws: LuttyError.self) {
                _ = try ProductionExport.Configuration(
                    source: Self.syntheticPhoto, preset: "custom-photo",
                    settings: ["format": "heif", "hdr": "on", "colorSpace": badSpace]
                )
            }
        }
        // Print 4x6 (default JPEG) rejects bitDepth=16 without explicit format=tiff.
        #expect(throws: LuttyError.self) {
            _ = try ProductionExport.Configuration(
                source: Self.syntheticPhoto, preset: "print-4x6", settings: ["bitDepth": "16"]
            )
        }
        let print4x6TIFF16 = try ProductionExport.Configuration(
            source: Self.syntheticPhoto, preset: "print-4x6", settings: ["format": "tiff", "bitDepth": "16"]
        )
        #expect(print4x6TIFF16.extensions == ["tiff"] && print4x6TIFF16.tiffBitDepth == 16)

        guard MediaFormats.capabilities.stillFormats.contains(.heif) else { return }

        // 2. Encode an actual HDR (> 1.0 linear) still through hdr-heif (Display P3 HLG) and decode back > 1.0 + EXIF 0xFFFF.
        let taggedSource = dir.appending(path: "tagged.jpg")
        try writeTaggedStill(to: taggedSource, width: 32, height: 32, includeEXIFAndGPS: true)
        let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        let w = 16, h = 16
        var hdrFloats = [Float](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            hdrFloats[i * 4 + 0] = 2.4
            hdrFloats[i * 4 + 1] = 1.6
            hdrFloats[i * 4 + 2] = 0.5
            hdrFloats[i * 4 + 3] = 1.0
        }
        let hdrImage = CIImage(
            bitmapData: hdrFloats.withUnsafeBytes { Data($0) },
            bytesPerRow: w * 16,
            size: CGSize(width: w, height: h),
            format: .RGBAf,
            colorSpace: linearP3
        )
        var grade = Grade()
        grade.autoMode = .off
        let hdrConfig = try ProductionExport.Configuration(source: Self.syntheticPhoto, preset: "hdr-heif", settings: [:])
        let hdrPlan = try hdrConfig.resolve(bounds: hdrImage.extent, grade: grade, aspect: "keep", ext: "heic")
        #expect(hdrPlan.stillHDR && hdrPlan.stillBitDepth == 10 && hdrPlan.stillColorSpace == .displayP3)

        let engine = GradeEngine()
        let cgHDR = try ProductionExport.renderQuantizedStill(hdrImage, plan: hdrPlan, grade: grade, engine: engine)
        let hdrOut = dir.appending(path: "hdr-roundtrip.heic")
        try ProductionExport.encodeStillImage(
            cgHDR, from: taggedSource, to: hdrOut, width: hdrPlan.width, height: hdrPlan.height,
            format: .heif, colorSpace: hdrPlan.stillColorSpace, jpegQuality: hdrPlan.jpegQuality,
            grade: grade, includeLocation: false, dpi: 300, includeMetadata: true, stripGPS: true, stillHDR: true
        )
        let hdrProps = try readProperties(hdrOut)
        #expect((hdrProps[kCGImagePropertyDepth as String] as? NSNumber)?.intValue == 10)
        let hdrExif = try #require(hdrProps[kCGImagePropertyExifDictionary as String] as? [String: Any])
        #expect((hdrExif[kCGImagePropertyExifColorSpace as String] as? NSNumber)?.intValue == 0xFFFF)

        let decodedCI = try #require(CIImage(contentsOf: hdrOut, options: [.expandToHDR: true]))
        var decodedPx = [Float](repeating: 0, count: 4)
        engine.context.render(
            decodedCI, toBitmap: &decodedPx, rowBytes: 16,
            bounds: CGRect(x: 8, y: 8, width: 1, height: 1),
            format: .RGBAf, colorSpace: linearP3
        )
        #expect(decodedPx[0] > 1.2, "HDR HEIF highlight should decode above SDR white 1.0, got \(decodedPx[0])")

        // 3. SDR 10-bit HEIF (format=heif, bitDepth=10, hdr=off).
        let sdr10Out = dir.appending(path: "sdr-10bit.heic")
        let sdr10Plan = try await ProductionExport.plan(
            source: taggedSource, grade: grade, destination: sdr10Out,
            preset: "custom-photo", aspect: "keep",
            settings: ["format": "heif", "bitDepth": "10", "hdr": "off", "colorSpace": "display-p3"]
        )
        #expect(sdr10Plan.codec == "heif" && sdr10Plan.stillBitDepth == 10 && !sdr10Plan.stillHDR)
        try await ProductionExport.run(
            source: taggedSource, grade: grade, destination: sdr10Out,
            preset: "custom-photo", aspect: "keep", includeLocation: false,
            settings: ["format": "heif", "bitDepth": "10", "hdr": "off", "colorSpace": "display-p3"]
        )
        let sdr10Props = try readProperties(sdr10Out)
        #expect((sdr10Props[kCGImagePropertyDepth as String] as? NSNumber)?.intValue == 10)
    }

    @Test(.fastTest) func dpiAndPrivacySurviveDeliveryBudgetRetriesAndAllStillFormats() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Create a noisy 800x600 JPEG with EXIF, GPS, and explicit 72 DPI source metadata.
        let noisyTagged = dir.appending(path: "noisy-gps-72dpi.jpg")
        try writeTaggedStill(to: noisyTagged, width: 800, height: 600, highEntropyNoise: true, includeEXIFAndGPS: true)
        var grade = Grade()
        grade.autoMode = .off

        // 1. web-email (72 DPI, 500 KB budget) strips GPS and keeps 72 DPI + EXIF.
        let emailOut = dir.appending(path: "email-retry.jpg")
        try await ProductionExport.run(
            source: noisyTagged, grade: grade, destination: emailOut,
            preset: "web-email", aspect: "keep", includeLocation: true,
            settings: ["stripGPS": "on"]
        )
        let emailSize = try #require(emailOut.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(emailSize > 0 && emailSize <= 500_000)
        let emailProps = try readProperties(emailOut)
        #expect((emailProps[kCGImagePropertyDPIWidth as String] as? NSNumber)?.intValue == 72)
        #expect(emailProps[kCGImagePropertyGPSDictionary as String] == nil)
        #expect((emailProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any])?[kCGImagePropertyTIFFModel as String] as? String == "Lutty M1")

        // 2. instagram-feed with tight DeliveryBudget targetBytes forcing retries preserves DPI & strips GPS.
        let igRetryOut = dir.appending(path: "ig-retry.jpg")
        try await ProductionExport.run(
            source: noisyTagged, grade: grade, destination: igRetryOut,
            preset: "instagram-feed", aspect: "set", includeLocation: true,
            settings: ["targetBytes": "120000", "dpi": "150", "stripGPS": "on"]
        )
        let igSize = try #require(igRetryOut.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(igSize > 0 && igSize <= 120_000)
        let igProps = try readProperties(igRetryOut)
        #expect((igProps[kCGImagePropertyDPIWidth as String] as? NSNumber)?.intValue == 150)
        #expect(igProps[kCGImagePropertyGPSDictionary as String] == nil)
        #expect((igProps[kCGImagePropertyExifDictionary as String] as? [String: Any])?[kCGImagePropertyExifDateTimeOriginal as String] as? String == "2026:05:12 10:30:00")

        // 3. Overriding 72 DPI source metadata to 300 DPI on print-4x6.
        let printOut = dir.appending(path: "print-300.jpg")
        try await ProductionExport.run(
            source: noisyTagged, grade: grade, destination: printOut,
            preset: "print-4x6", aspect: "keep", includeLocation: false, settings: [:]
        )
        let printProps = try readProperties(printOut)
        #expect((printProps[kCGImagePropertyDPIWidth as String] as? NSNumber)?.intValue == 300)
        #expect((printProps[kCGImagePropertyDPIHeight as String] as? NSNumber)?.intValue == 300)

        // 4. stripGPS and includeMetadata=off on PNG, TIFF, and HEIF.
        let smallTagged = dir.appending(path: "small-tagged.jpg")
        try writeTaggedStill(to: smallTagged, width: 48, height: 32, includeEXIFAndGPS: true)

        let pngNoMeta = dir.appending(path: "no-meta.png")
        try await ProductionExport.run(
            source: smallTagged, grade: grade, destination: pngNoMeta,
            preset: "png-alpha", aspect: "keep", includeLocation: true,
            settings: ["includeMetadata": "off", "stripGPS": "on", "dpi": "150"]
        )
        let pngProps = try readProperties(pngNoMeta)
        #expect(pngProps[kCGImagePropertyGPSDictionary as String] == nil)
        #expect(pngProps[kCGImagePropertyIPTCDictionary as String] == nil)
        #expect((pngProps[kCGImagePropertyDPIWidth as String] as? NSNumber)?.intValue == 150)

        let tiffNoMeta = dir.appending(path: "no-meta.tiff")
        try await ProductionExport.run(
            source: smallTagged, grade: grade, destination: tiffNoMeta,
            preset: "archival-tiff", aspect: "keep", includeLocation: true,
            settings: ["includeMetadata": "off", "stripGPS": "on"]
        )
        let tiffProps = try readProperties(tiffNoMeta)
        #expect(tiffProps[kCGImagePropertyGPSDictionary as String] == nil)
        #expect(tiffProps[kCGImagePropertyIPTCDictionary as String] == nil)
        #expect((tiffProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any])?[kCGImagePropertyTIFFModel as String] == nil)

        if MediaFormats.capabilities.stillFormats.contains(.heif) {
            let heifNoMeta = dir.appending(path: "no-meta.heic")
            try await ProductionExport.run(
                source: smallTagged, grade: grade, destination: heifNoMeta,
                preset: "custom-photo", aspect: "keep", includeLocation: true,
                settings: ["format": "heif", "includeMetadata": "off", "stripGPS": "on"]
            )
            let heifProps = try readProperties(heifNoMeta)
            #expect(heifProps[kCGImagePropertyGPSDictionary as String] == nil)
            #expect(heifProps[kCGImagePropertyIPTCDictionary as String] == nil)
            #expect((heifProps[kCGImagePropertyTIFFDictionary as String] as? [String: Any])?[kCGImagePropertyTIFFModel as String] == nil)
        }
    }

    @Test(.fastTest) func printAutoOrientationGeometryCropsAndPreviewExportPixelParity() throws {
        let landscape = CGRect(x: 0, y: 0, width: 64, height: 48)
        let square = CGRect(x: 0, y: 0, width: 64, height: 64)

        // 1. quarterTurns = 1 rotates 64x48 to portrait -> print-4x6 auto-orients to 1200x1800.
        var rotatedGrade = Grade()
        rotatedGrade.geometry.quarterTurns = 1
        let config = try ProductionExport.Configuration(source: Self.syntheticPhoto, preset: "print-4x6", settings: [:])
        let rotatedPlan = try config.resolve(bounds: landscape, grade: rotatedGrade, aspect: "set", ext: "jpg")
        #expect(rotatedPlan.width == 1200 && rotatedPlan.height == 1800)

        // 2. Portrait user crop on landscape input -> print-4x6 auto-orients to 1200x1800.
        var portraitCropGrade = Grade()
        portraitCropGrade.crop = .portrait
        let cropPlan = try config.resolve(bounds: landscape, grade: portraitCropGrade, aspect: "set", ext: "jpg")
        #expect(cropPlan.width == 1200 && cropPlan.height == 1800)

        // 3. Saved cropVariant for portrait 2:3 vs forced Print orientation=portrait.
        var variantGrade = Grade()
        let portraitVariant = CGRect(x: 0.1, y: 0.0, width: 0.5, height: 1.0) // 32x48 = 2:3 on 64x48
        variantGrade.cropVariants = ["2:3": portraitVariant]
        let forcedPortrait = try ProductionExport.Configuration(
            source: Self.syntheticPhoto, preset: "print-4x6", settings: ["orientation": "portrait"]
        )
        let variantPlan = try forcedPortrait.resolve(bounds: landscape, grade: variantGrade, aspect: "set", ext: "jpg")
        #expect(variantPlan.width == 1200 && variantPlan.height == 1800)
        #expect(abs(variantPlan.crop.minX - 6.4) < 2.0 && abs(variantPlan.crop.width - 32.0) < 2.0)

        // 4. Square 1:1 tie-break defaults to landscape 1800x1200.
        let squarePlan = try config.resolve(bounds: square, grade: Grade(), aspect: "set", ext: "jpg")
        #expect(squarePlan.width == 1800 && squarePlan.height == 1200)

        // 5. Preview-vs-export pixel parity for Print orientation, Matte fill, and png-alpha.
        let engine = GradeEngine()
        var grade = Grade()
        grade.autoMode = .off

        func comparePreviewAndExport(image: CIImage, plan: ProductionExport.Plan, checkAlpha: Bool = false) throws {
            let preview = ProductionExport.renderPreview(image, plan: plan, grade: grade, engine: engine)
            let exported = try ProductionExport.renderQuantizedStill(image, plan: plan, grade: grade, engine: engine)
            #expect(Int(preview.extent.width) == exported.width && Int(preview.extent.height) == exported.height)
            let sampleW = min(exported.width, 32)
            let sampleH = min(exported.height, 32)
            let stepX = max(1, exported.width / sampleW)
            let stepY = max(1, exported.height / sampleH)
            let space = plan.stillColorSpace.cgColorSpace
            let viewedPreview = StillGamutMapping.apply(plan.viewingTransform.apply(to: preview), to: plan.stillColorSpace)
            var previewRGBA = [UInt8](repeating: 0, count: exported.width * exported.height * 4)
            var exportRGBA = [UInt8](repeating: 0, count: exported.width * exported.height * 4)
            engine.context.render(
                viewedPreview, toBitmap: &previewRGBA, rowBytes: exported.width * 4,
                bounds: CGRect(x: 0, y: 0, width: exported.width, height: exported.height),
                format: .RGBA8, colorSpace: space
            )
            let exportCI = CIImage(cgImage: exported)
            engine.context.render(
                exportCI, toBitmap: &exportRGBA, rowBytes: exported.width * 4,
                bounds: CGRect(x: 0, y: 0, width: exported.width, height: exported.height),
                format: .RGBA8, colorSpace: space
            )
            var maxDiff = 0
            for y in stride(from: 0, to: exported.height, by: stepY) {
                for x in stride(from: 0, to: exported.width, by: stepX) {
                    let idx = (y * exported.width + x) * 4
                    let channels = checkAlpha ? 4 : 3
                    for c in 0..<channels {
                        maxDiff = max(maxDiff, abs(Int(previewRGBA[idx + c]) - Int(exportRGBA[idx + c])))
                    }
                }
            }
            #expect(maxDiff <= 3, "Preview and export pixels diverged by \(maxDiff)")
        }

        let solidImage = CIImage(color: CIColor(red: 0.65, green: 0.35, blue: 0.2, alpha: 1))
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 48))

        let matteConfig = try ProductionExport.Configuration(
            source: Self.syntheticPhoto, preset: "custom-photo",
            settings: ["longEdge": "96", "aspect": "4:5", "fill": "matte", "matteWidth": "0.08", "matteColor": "f0e8dc"]
        )
        let mattePlan = try matteConfig.resolve(bounds: solidImage.extent, grade: grade, aspect: "keep", ext: "jpg")
        try comparePreviewAndExport(image: solidImage, plan: mattePlan)

        let printParityConfig = try ProductionExport.Configuration(
            source: Self.syntheticPhoto, preset: "custom-photo",
            settings: ["longEdge": "96", "aspect": "2:3"]
        )
        let printParityPlan = try printParityConfig.resolve(bounds: solidImage.extent, grade: grade, aspect: "set", ext: "jpg")
        try comparePreviewAndExport(image: solidImage, plan: printParityPlan)

        let clearLeft = CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: 48, height: 32))
        let halfRight = CIImage(color: CIColor(red: 0.2, green: 0.7, blue: 0.4, alpha: 0.5))
            .cropped(to: CGRect(x: 24, y: 0, width: 24, height: 32))
        let alphaImage = halfRight.composited(over: clearLeft).cropped(to: CGRect(x: 0, y: 0, width: 48, height: 32))
        let alphaConfig = try ProductionExport.Configuration(source: Self.syntheticPhoto, preset: "png-alpha", settings: [:])
        let alphaPlan = try alphaConfig.resolve(bounds: alphaImage.extent, grade: grade, aspect: "keep", ext: "png")
        try comparePreviewAndExport(image: alphaImage, plan: alphaPlan, checkAlpha: true)
    }

    @Test(.fastTest) func userExportPresetStoreHardeningConcurrencyAndExportSetSupport() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Strict 0o700 directory and 0o600 file permissions.
        let nestedDir = dir.appending(path: "private-store", directoryHint: .isDirectory)
        let storeURL = nestedDir.appending(path: "ExportPresets.json")
        let store = UserExportPresetStore(fileURL: storeURL)
        _ = try store.save(UserExportPreset(name: "Photo Base", mediaKind: .photo, basePreset: "web-2048"))

        var dirStat = stat()
        try #require(lstat(nestedDir.path, &dirStat) == 0)
        #expect((dirStat.st_mode & 0o777) == 0o700)
        var fileStat = stat()
        try #require(lstat(storeURL.path, &fileStat) == 0)
        #expect((fileStat.st_mode & 0o777) == 0o600)

        // 2. Cross-kind display-name collision throws without overwriting existing preset.
        #expect(throws: LuttyError.self) {
            _ = try store.save(UserExportPreset(name: "Photo Base", mediaKind: .video, basePreset: "youtube-1080p"))
        }
        #expect(store.preset(named: "Photo Base")?.mediaKind == .photo)

        // 3. Validation rejections: prototype base, chaining, 80-char limits, corrupt JSON.
        #expect(throws: LuttyError.self) {
            _ = try store.save(UserExportPreset(name: "Proto", mediaKind: .photo, basePreset: "prototype"))
        }
        #expect(throws: LuttyError.self) {
            _ = try store.save(UserExportPreset(name: "Chain", mediaKind: .photo, basePreset: "user:photo-base"))
        }
        #expect(throws: LuttyError.self) {
            _ = try store.save(UserExportPreset(name: String(repeating: "a", count: 81), mediaKind: .photo, basePreset: "web-2048"))
        }
        #expect(!UserExportPreset.isValidID("user:" + String(repeating: "a", count: 76)))

        let corruptURL = dir.appending(path: "corrupt.json")
        let corruptPayload = Data("{not valid json".utf8)
        try corruptPayload.write(to: corruptURL)
        let corruptStore = UserExportPresetStore(fileURL: corruptURL)
        #expect(corruptStore.loadError != nil)
        #expect(throws: LuttyError.self) {
            _ = try corruptStore.save(UserExportPreset(name: "Nope", mediaKind: .photo, basePreset: "web-2048"))
        }
        #expect(try Data(contentsOf: corruptURL) == corruptPayload)

        // 4. > 1 MiB rejection on read AND write.
        let oversizedReadURL = dir.appending(path: "oversized-read.json")
        let bigData = Data(repeating: 0x20, count: UserExportPresetStore.maximumFileBytes + 16)
        try bigData.write(to: oversizedReadURL)
        let oversizedReadStore = UserExportPresetStore(fileURL: oversizedReadURL)
        #expect(oversizedReadStore.loadError != nil)

        // Write > 1 MiB guard: create a store pre-seeded with a large preserved unknown entry right under 1 MiB,
        // then attempt to save another preset so the serialized payload crosses 1 MiB.
        let oversizedWriteURL = dir.appending(path: "oversized-write.json")
        let hugePad = String(repeating: "x", count: UserExportPresetStore.maximumFileBytes - 300)
        let nearLimitJSON = """
        {"version":1,"presets":[{"id":"user:future-pad","name":"Future Pad","mediaKind":"photo","basePreset":"future-pad-base","aspect":"keep","includeLocation":false,"includeMetadata":true,"settings":{},"pad":"\(hugePad)"}]}
        """
        try Data(nearLimitJSON.utf8).write(to: oversizedWriteURL)
        let nearLimitStore = UserExportPresetStore(fileURL: oversizedWriteURL)
        #expect(nearLimitStore.loadError == nil)
        #expect(throws: LuttyError.self) {
            _ = try nearLimitStore.save(UserExportPreset(
                name: "Pushes Over One MiB Limit Preset",
                mediaKind: .photo,
                basePreset: "web-2048",
                settings: ["quality": "0.9", "dpi": "300"]
            ))
        }
        #expect(try Data(contentsOf: oversizedWriteURL) == Data(nearLimitJSON.utf8))

        // 5. Symlink and directory rejection.
        let symlinkTarget = dir.appending(path: "target.json")
        try Data(#"{"version":1,"presets":[]}"#.utf8).write(to: symlinkTarget)
        let symlinkURL = dir.appending(path: "link.json")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: symlinkTarget)
        let symlinkStore = UserExportPresetStore(fileURL: symlinkURL)
        #expect(symlinkStore.loadError != nil)
        #expect(throws: LuttyError.self) {
            _ = try symlinkStore.save(UserExportPreset(name: "Blocked", mediaKind: .photo, basePreset: "web-2048"))
        }

        let dirAsFileURL = dir.appending(path: "actually-a-dir")
        try FileManager.default.createDirectory(at: dirAsFileURL, withIntermediateDirectories: true)
        let dirStore = UserExportPresetStore(fileURL: dirAsFileURL)
        #expect(dirStore.loadError != nil)

        // 6. Concurrent multi-task save / rename / remove / allPresets safety.
        let concurrentURL = dir.appending(path: "concurrent.json")
        let concurrentStore = UserExportPresetStore(fileURL: concurrentURL)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<12 {
                group.addTask {
                    let saved = try concurrentStore.save(UserExportPreset(
                        name: "Concurrent Preset \(i)",
                        mediaKind: i.isMultiple(of: 2) ? .photo : .video,
                        basePreset: i.isMultiple(of: 2) ? "web-2048" : "youtube-1080p"
                    ))
                    _ = concurrentStore.allPresets()
                    let renamed = try concurrentStore.rename(id: saved.id, to: "Renamed Preset \(i)")
                    if i.isMultiple(of: 3) {
                        _ = try concurrentStore.remove(id: renamed.id)
                    }
                }
            }
            try await group.waitForAll()
        }
        let verifiedConcurrent = UserExportPresetStore(fileURL: concurrentURL)
        #expect(verifiedConcurrent.loadError == nil)
        #expect(verifiedConcurrent.allPresets().count == 8)

        // 7. ExportSet and QuickExportValidation support for user: presets.
        let previousEnv = ProcessInfo.processInfo.environment["LUTTY_EXPORT_PRESETS_PATH"]
        setenv("LUTTY_EXPORT_PRESETS_PATH", storeURL.path, 1)
        defer {
            if let previousEnv {
                setenv("LUTTY_EXPORT_PRESETS_PATH", previousEnv, 1)
            } else {
                unsetenv("LUTTY_EXPORT_PRESETS_PATH")
            }
        }
        let sharedStore = UserExportPresetStore.shared
        let sharedPhoto = try sharedStore.save(UserExportPreset(
            name: "Set Photo Member",
            mediaKind: .photo,
            basePreset: "web-2048",
            settings: ["dpi": "150"]
        ))
        #expect(ExportSet.isSupportedPresetID(sharedPhoto.id, store: sharedStore))
        #expect(!ExportSet.isSupportedPresetID("prototype", store: sharedStore))
        #expect(!ExportSet.isSupportedPresetID("user:does-not-exist", store: sharedStore))

        let setStore = ExportSetStore(directory: dir.appending(path: "sets", directoryHint: .isDirectory))
        let savedSet = try setStore.save(ExportSet(
            name: "With User Preset",
            members: [
                ExportSetMember(preset: sharedPhoto.id, aspect: "keep"),
                ExportSetMember(preset: "instagram-feed", aspect: "set"),
            ]
        ))
        let reloadedSets = ExportSetStore(directory: dir.appending(path: "sets", directoryHint: .isDirectory))
        #expect(reloadedSets.set(id: savedSet.id)?.members.map(\.preset) == [sharedPhoto.id, "instagram-feed"])

        let quickCfg = QuickExportConfiguration(
            preset: sharedPhoto.id,
            aspect: "keep",
            location: false,
            settings: [:],
            exportSetName: "With User Preset",
            exportSetMembers: savedSet.members
        )
        _ = try QuickExportValidation.validate(quickCfg)
    }

    @Test(.fastTest) func canonicalParsersAndSafeZoneCarouselHelpers() throws {
        // StillColorSpace(setting:)
        #expect(try StillColorSpace(setting: " sRGB ") == .sRGB)
        #expect(try StillColorSpace(setting: "display-p3") == .displayP3)
        #expect(try StillColorSpace(setting: "adobergb") == .adobeRGB)
        #expect(try StillColorSpace(setting: "romm-rgb") == .proPhotoRGB)

        // MediaFormats.VideoCodec(setting:)
        #expect(MediaFormats.VideoCodec(setting: "h264") == .h264)
        #expect(MediaFormats.VideoCodec(setting: "hevc") == .hevc)
        #expect(MediaFormats.VideoCodec(setting: "h265") == .hevc)
        #expect(MediaFormats.VideoCodec(setting: "hevc-10bit") == .hevc10)
        #expect(MediaFormats.VideoCodec(setting: "h265-10bit") == .hevc10)
        #expect(MediaFormats.VideoCodec(setting: "prores") == .proRes)
        #expect(MediaFormats.VideoCodec(setting: "prores-422") == .proRes)
        #expect(MediaFormats.VideoCodec(setting: "prores422") == .proRes)
        #expect(MediaFormats.VideoCodec(setting: "prores-422-hq") == .proResHQ)
        #expect(MediaFormats.VideoCodec(setting: "prores422hq") == .proResHQ)
        #expect(MediaFormats.VideoCodec(setting: "vp9") == nil)

        // ProductionExport.parseBoolSetting
        for truthy in ["true", "TRUE", " on ", "Yes", "1"] {
            #expect(ProductionExport.parseBoolSetting(truthy) == true)
        }
        for falsy in ["false", "OFF", " no ", "0"] {
            #expect(ProductionExport.parseBoolSetting(falsy) == false)
        }
        #expect(ProductionExport.parseBoolSetting("maybe") == nil)

        // ProductionExport.formatPOSIXDecimal
        #expect(ProductionExport.formatPOSIXDecimal(1500.0) == "1500")
        #expect(ProductionExport.formatPOSIXDecimal(7.8) == "7.8")
        #expect(ProductionExport.formatPOSIXDecimal(12.346, maxFractionDigits: 2) == "12.35")

        // SafeZoneGuide.resolved(forExportPreset:store:) unwraps user: presets
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = UserExportPresetStore(fileURL: dir.appending(path: "ExportPresets.json"))
        let userReel = try store.save(UserExportPreset(name: "My Reel", mediaKind: .video, basePreset: "instagram-reel"))
        let userStory = try store.save(UserExportPreset(name: "My Story", mediaKind: .photo, basePreset: "instagram-story"))
        let userFeed = try store.save(UserExportPreset(name: "My Feed", mediaKind: .photo, basePreset: "instagram-feed"))
        let userWeb = try store.save(UserExportPreset(name: "My Web", mediaKind: .photo, basePreset: "web-2048"))
        #expect(SafeZoneGuide.followExportPreset.resolved(forExportPreset: userReel.id, store: store) == .instagramReel)
        #expect(SafeZoneGuide.followExportPreset.resolved(forExportPreset: userStory.id, store: store) == .instagramStory)
        #expect(SafeZoneGuide.followExportPreset.resolved(forExportPreset: userFeed.id, store: store) == .instagramGridCrop)
        #expect(SafeZoneGuide.followExportPreset.resolved(forExportPreset: userWeb.id, store: store) == .off)

        // CarouselFrame(presetOrFrame: "instagram-square")
        #expect(CarouselFrame(presetOrFrame: "instagram-square") == .square1x1)
    }

    @Test(.fastTest) func plan74DecidingSubtitlesAndCompactPrintSizeMapping() throws {
        // UX-099: deciding-attribute subtitles distinguish Reel, Story, and Shorts / TikTok without hovering.
        let reel = try #require(ExportPresetCatalog.definition(for: "instagram-reel"))
        let story = try #require(ExportPresetCatalog.definition(for: "instagram-story"))
        let shorts = try #require(ExportPresetCatalog.definition(for: "vertical-hd"))
        let whatsapp480 = try #require(ExportPresetCatalog.definition(for: "whatsapp-480p"))
        let webEmail = try #require(ExportPresetCatalog.definition(for: "web-email"))
        let poster = try #require(ExportPresetCatalog.definition(for: "poster-frame"))

        #expect(reel.tileSubtitle(for: .video) == "9:16 · up to 60 fps · HDR option")
        #expect(story.tileSubtitle(for: .video) == "9:16 · 30 fps · photo or video")
        #expect(shorts.tileSubtitle(for: .video) == "9:16 · high bitrate")
        #expect(reel.tileSubtitle(for: .video) != shorts.tileSubtitle(for: .video))
        #expect(reel.tileSubtitle(for: .video) != story.tileSubtitle(for: .video))
        #expect(whatsapp480.tileSubtitle(for: .video) == "480p · longer clips · ≤16 MB")
        #expect(webEmail.tileSubtitle(for: .photo) == "≤500 KB")
        #expect(poster.tileSubtitle(for: .video) == "JPEG / PNG still")

        // UX-099: ExportPrintSize maps 1:1 to existing print-* preset IDs.
        let expectedPrintIDs = ["print-4x6", "print-5x7", "print-8x10", "print-a4"]
        #expect(ExportPrintSize.allCases.map(\.presetID) == expectedPrintIDs)
        for size in ExportPrintSize.allCases {
            let def = try #require(ExportPresetCatalog.definition(for: size.presetID))
            #expect(def.isPrintPreset)
            #expect(def.tileSubtitle(for: .photo) == "300 DPI · auto orientation")
            #expect(ExportPrintSize(presetID: def.id) == size)
        }

        // UX-100 & UX-105 helpers: dual-media and social flags.
        #expect(story.isDualMedia)
        #expect(story.isSocialPreset)
        #expect(!webEmail.isSocialPreset)
        #expect(!reel.isDualMedia)
    }
}

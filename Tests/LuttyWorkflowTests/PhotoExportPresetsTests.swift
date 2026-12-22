import CoreImage
import Darwin
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.serialized, .timeLimit(.minutes(2)))
struct PhotoExportPresetsTests {
    private static let photo = URL(fileURLWithPath: "/synthetic-photo.jpg")
    private static let video = URL(fileURLWithPath: "/synthetic-video.mov")

    /// The shared preset store for this process, away from the real one. It is set once and never put back, so a
    /// suite running alongside can't see it change.
    private static let sharedPresets: UserExportPresetStore = {
        let file = FileManager.default.temporaryDirectory
            .appending(path: "lutty-user-presets-\(UUID().uuidString)/ExportPresets.json")
        setenv("LUTTY_EXPORT_PRESETS_PATH", file.path, 1)
        return UserExportPresetStore.shared
    }()

    private func makeScratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-photo-presets-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A camera photo that says it is 72 DPI. Noise makes it hard to fit in a size limit.
    private func writePhoto(to url: URL, width: Int, height: Int, noisy: Bool = false) throws {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        let picture = try makePicture(width: width, height: height) { _, _ in
            guard noisy else { return (191, 89, 51) }
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return (UInt8(state >> 56), UInt8((state >> 48) & 0xFF), UInt8((state >> 40) & 0xFF))
        }
        var tags = cameraTags()
        tags[kCGImagePropertyDPIWidth] = 72
        tags[kCGImagePropertyDPIHeight] = 72
        try writePicture(picture, to: url, properties: tags)
    }

    private func number(_ key: CFString, in properties: [String: Any]?) -> Int? {
        (properties?[key as String] as? NSNumber)?.intValue
    }

    private func tags(_ key: CFString, in properties: [String: Any]) -> [String: Any]? {
        properties[key as String] as? [String: Any]
    }

    // MARK: Size and shape

    /// New projects export with "original", so it must never pad, crop or shrink.
    @Test(.fastTest) func originalKeepsShapeAndSizeAndCappedPresetsNeverEnlarge() throws {
        let grade = Grade()
        let photo = try ProductionExport.Configuration(source: Self.photo, preset: "original", settings: [:])
        #expect(photo.extensions == ["jpg"])
        for size in [CGSize(width: 6000, height: 4000), CGSize(width: 48, height: 64)] {
            let plan = try photo.resolve(bounds: CGRect(origin: .zero, size: size), grade: grade, aspect: "keep", ext: "jpg")
            #expect(plan.width == Int(size.width) && plan.height == Int(size.height))
        }

        func videoPlan(_ preset: String, _ width: Int, _ height: Int) throws -> ProductionExport.Plan {
            let video = try ProductionExport.Configuration(source: Self.video, preset: preset, settings: [:])
            #expect(video.extensions == ["mp4"])
            return try video.resolve(bounds: CGRect(x: 0, y: 0, width: width, height: height), grade: grade,
                                     aspect: "keep", ext: "mp4", duration: 10, fps: 30)
        }
        let hd = try videoPlan("original", 1920, 1080)
        #expect(hd.width == 1920 && hd.height == 1080 && hd.codec == "h264" && hd.videoBitrate == 9_331_200)
        let vertical = try videoPlan("original", 2160, 3840)
        #expect(vertical.width == 2160 && vertical.height == 3840 && vertical.codec == "h264")
        // H.264 stops at 4096 pixels a side.
        let large = try videoPlan("original", 5760, 3240)
        #expect(large.width == 5760 && large.height == 3240 && large.codec == "hevc")

        for (preset, cap) in [("whatsapp", 1600), ("social-wide", 2048), ("web-2048", 2048), ("portfolio-4k", 3840)] {
            let config = try ProductionExport.Configuration(source: Self.photo, preset: preset, settings: [:])
            let small = try config.resolve(bounds: CGRect(x: 0, y: 0, width: 800, height: 600), grade: grade, aspect: "keep", ext: "jpg")
            #expect(small.width == 800 && small.height == 600, "\(preset) enlarged a small photo")
            let capped = try config.resolve(bounds: CGRect(x: 0, y: 0, width: 6000, height: 4000), grade: grade, aspect: "keep", ext: "jpg")
            #expect(max(capped.width, capped.height) == cap, "\(preset)")
        }
        let whatsApp = try videoPlan("whatsapp", 1920, 1080)
        #expect(whatsApp.width == 1280 && whatsApp.height == 720 && whatsApp.videoBitrate == 2_500_000)
    }

    @Test(.fastTest) func printsTurnWithThePictureAndMatchThePreview() throws {
        let landscape = CGRect(x: 0, y: 0, width: 64, height: 48), portrait = CGRect(x: 0, y: 0, width: 48, height: 64)
        func plan(_ preset: String, _ bounds: CGRect, orientation: String? = nil, grade: Grade = Grade(),
                  aspect: String = "set", ext: String = "jpg") throws -> ProductionExport.Plan {
            let config = try ProductionExport.Configuration(source: Self.photo, preset: preset,
                                                            settings: orientation.map { ["orientation": $0] } ?? [:])
            #expect(config.extensions == [ext], "\(preset)")
            return try config.resolve(bounds: bounds, grade: grade, aspect: aspect, ext: ext)
        }

        var turned = Grade()
        turned.geometry.quarterTurns = 1
        var croppedUpright = Grade()
        croppedUpright.crop = .portrait
        // The paper follows the edited picture's shape. A square picture gets landscape paper, and a chosen
        // orientation always wins.
        for (name, bounds, orientation, grade, width, height): (String, CGRect, String?, Grade, Int, Int) in [
            ("landscape", landscape, nil, Grade(), 1800, 1200),
            ("portrait", portrait, nil, Grade(), 1200, 1800),
            ("turned", landscape, nil, turned, 1200, 1800),
            ("portrait crop", landscape, nil, croppedUpright, 1200, 1800),
            ("square", CGRect(x: 0, y: 0, width: 64, height: 64), nil, Grade(), 1800, 1200),
            ("portrait chosen", landscape, "portrait", Grade(), 1200, 1800),
            ("landscape chosen", portrait, "landscape", Grade(), 1800, 1200),
        ] {
            let print = try plan("print-4x6", bounds, orientation: orientation, grade: grade)
            #expect(print.width == width && print.height == height && print.dpi == 300, "\(name)")
            #expect((print.crop.width > print.crop.height) == (width > height), "\(name): \(print.crop)")
        }
        for (preset, bounds, ext, width, height, depth) in [
            ("print-5x7", portrait, "jpg", 1500, 2100, 8),
            ("print-8x10", landscape, "tiff", 3000, 2400, 16),
            ("print-a4", portrait, "tiff", 2480, 3508, 16),
        ] {
            let print = try plan(preset, bounds, aspect: "keep", ext: ext)
            #expect(print.width == width && print.height == height && print.dpi == 300 && print.stillBitDepth == depth, "\(preset)")
        }

        // A crop saved for the paper's shape is used: 32 by 48 of a 64 by 48 picture.
        var saved = Grade()
        saved.cropVariants = ["2:3": CGRect(x: 0.1, y: 0, width: 0.5, height: 1)]
        let variant = try plan("print-4x6", landscape, orientation: "portrait", grade: saved)
        #expect(variant.width == 1200 && variant.height == 1800)
        #expect(abs(variant.crop.minX - 6.4) < 2 && abs(variant.crop.width - 32) < 2)

        // The preview and the export draw the same pixels, on a picture where every place looks different.
        let engine = GradeEngine()
        let picture = CIImage(cgImage: try makePicture(width: 64, height: 48) { x, y in (UInt8(40 + x * 3), UInt8(30 + y * 4), 90) })
        let clear = CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: 48, height: 32))
        let halfClear = CIImage(color: CIColor(red: 0.2, green: 0.7, blue: 0.4, alpha: 0.5))
            .cropped(to: CGRect(x: 24, y: 0, width: 24, height: 32)).composited(over: clear).cropped(to: clear.extent)
        for (name, image, preset, settings, aspect, ext, isTurned): (String, CIImage, String, [String: String], String, String, Bool) in [
            ("matte", picture, "custom-photo",
             ["longEdge": "96", "aspect": "4:5", "fill": "matte", "matteWidth": "0.08", "matteColor": "f0e8dc"], "keep", "jpg", false),
            ("cropped", picture, "custom-photo", ["longEdge": "96", "aspect": "2:3"], "set", "jpg", false),
            ("turned and cropped", picture, "custom-photo", ["longEdge": "96", "aspect": "2:3"], "set", "jpg", true),
            ("transparent", halfClear, "png-alpha", [:], "keep", "png", false),
        ] {
            var grade = isTurned ? turned : Grade()
            grade.autoMode = .off
            let plan = try ProductionExport.Configuration(source: Self.photo, preset: preset, settings: settings)
                .resolve(bounds: image.extent, grade: grade, aspect: aspect, ext: ext)
            let preview = ProductionExport.renderPreview(image, plan: plan, grade: grade, engine: engine)
            let exported = try ProductionExport.renderQuantizedStill(image, plan: plan, grade: grade, engine: engine)
            #expect(Int(preview.extent.width) == exported.width && Int(preview.extent.height) == exported.height, "\(name)")
            func pixels(_ image: CIImage) -> [UInt8] {
                var bytes = [UInt8](repeating: 0, count: exported.width * exported.height * 4)
                engine.context.render(image, toBitmap: &bytes, rowBytes: exported.width * 4,
                                      bounds: CGRect(x: 0, y: 0, width: exported.width, height: exported.height),
                                      format: .RGBA8, colorSpace: plan.stillColorSpace.cgColorSpace)
                return bytes
            }
            let shown = pixels(StillGamutMapping.apply(plan.viewingTransform.apply(to: preview), to: plan.stillColorSpace))
            let written = pixels(CIImage(cgImage: exported))
            let difference = zip(shown, written).map { abs(Int($0) - Int($1)) }.max() ?? 255
            #expect(difference <= 3, "\(name): the preview and the export differ by \(difference)")
        }
    }

    // MARK: What the file says about the picture

    struct Delivery: CustomTestStringConvertible, Sendable {
        let testDescription: String
        let preset: String
        let ext: String
        var settings: [String: String] = [:]
        let dpi: Int
        /// The file must fit in this many bytes, which takes several attempts.
        var maximumBytes: Int?

        static let all = [
            Delivery(testDescription: "JPEG", preset: "print-4x6", ext: "jpg", dpi: 300),
            Delivery(testDescription: "PNG", preset: "png-alpha", ext: "png", settings: ["dpi": "150"], dpi: 150),
            Delivery(testDescription: "TIFF", preset: "archival-tiff", ext: "tiff", settings: ["dpi": "240"], dpi: 240),
            Delivery(testDescription: "HEIF", preset: "hdr-heif", ext: "heic", settings: ["dpi": "600"], dpi: 600),
            Delivery(testDescription: "email", preset: "web-email", ext: "jpg", dpi: 72, maximumBytes: 500_000),
            Delivery(testDescription: "JPEG made to fit", preset: "instagram-feed", ext: "jpg",
                     settings: ["targetBytes": "120000", "dpi": "150"], dpi: 150, maximumBytes: 120_000),
        ]
    }

    @Test(.fastTest, arguments: Delivery.all)
    func locationAndCameraDetailsAreLeftOutWhenAsked(_ delivery: Delivery) async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        if delivery.ext == "heic" { try #require(MediaFormats.capabilities.stillFormats.contains(.heif)) }
        let source = dir.appending(path: "tagged.jpg")
        try writePhoto(to: source, width: delivery.maximumBytes == nil ? 48 : 800, height: delivery.maximumBytes == nil ? 32 : 600,
                       noisy: delivery.maximumBytes != nil)
        var grade = Grade()
        grade.autoMode = .off

        for (name, includeLocation, extra, hasLocation, hasCamera): (String, Bool, [String: String], Bool, Bool) in [
            ("location asked for", true, [:], true, true),
            ("location not asked for", false, [:], false, true),
            ("location stripped", true, ["stripGPS": "on"], false, true),
            ("no details", true, ["includeMetadata": "off"], false, false),
        ] {
            let output = dir.appending(path: "\(name).\(delivery.ext)")
            try await ProductionExport.run(source: source, grade: grade, destination: output, preset: delivery.preset, aspect: "keep",
                                           includeLocation: includeLocation, settings: delivery.settings.merging(extra) { $1 })
            let properties = try imageProperties(of: output)
            let exif = tags(kCGImagePropertyExifDictionary, in: properties), camera = tags(kCGImagePropertyTIFFDictionary, in: properties)
            #expect((tags(kCGImagePropertyGPSDictionary, in: properties) != nil) == hasLocation, "\(name)")
            #expect(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String == (hasCamera ? "2026:05:12 10:30:00" : nil), "\(name)")
            #expect(camera?[kCGImagePropertyTIFFModel as String] as? String == (hasCamera ? "Lutty M1" : nil), "\(name)")
            #expect(camera?[kCGImagePropertyTIFFMake as String] as? String == (hasCamera ? "LuttyCam" : nil), "\(name)")
            #expect((tags(kCGImagePropertyIPTCDictionary, in: properties) != nil) == hasCamera, "\(name)")

            // The print size replaces the photo's own 72 DPI, and is written even when everything else is left out.
            #expect(number(kCGImagePropertyDPIWidth, in: properties) == delivery.dpi, "\(name)")
            #expect(number(kCGImagePropertyDPIHeight, in: properties) == delivery.dpi, "\(name)")
            if delivery.ext == "jpg" {
                // Readers take it from either of two places.
                let jfif = tags(kCGImagePropertyJFIFDictionary, in: properties)
                #expect(number(kCGImagePropertyJFIFXDensity, in: jfif) == delivery.dpi, "\(name)")
                #expect(number(kCGImagePropertyTIFFXResolution, in: camera) == delivery.dpi, "\(name)")
            }
            if let limit = delivery.maximumBytes {
                let size = try Data(contentsOf: output).count
                #expect(size > 0 && size <= limit, "\(name): \(size) bytes")
            }
        }
    }

    @Test(.tags(.media), .mediaTest) func videosPostersAndCoversLeaveOutLocationWhenAsked() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.appending(path: "plain.mp4"), source = dir.appending(path: "gps-clip.mov")
        try await writeTestVideo(to: plain, frameCount: 10)
        try await copyMovie(plain, to: source, addingLocation: "+37.7749-122.4194/")
        #expect(try await movieHasLocation(source))

        // A saved preset that leaves location out wins over the caller asking for it.
        let quicktime = ["container": "mov", "codec": "h264"]
        let privatePreset = try Self.sharedPresets.save(UserExportPreset(
            name: "Private Clip MOV", mediaKind: .video, basePreset: "custom-video", aspect: "keep",
            includeLocation: false, includeMetadata: true, settings: quicktime))
        for (name, preset, includeLocation, settings, isKept): (String, String, Bool, [String: String], Bool) in [
            ("asked for", "custom-video", true, quicktime, true),
            ("not asked for", "custom-video", false, quicktime, false),
            ("stripped", "custom-video", true, quicktime.merging(["stripGPS": "on"]) { $1 }, false),
            ("private preset", privatePreset.id, true, [:], false),
        ] {
            let output = dir.appending(path: "\(name).mov")
            try await ProductionExport.run(source: source, grade: Grade(), destination: output, preset: preset, aspect: "keep",
                                           includeLocation: includeLocation, settings: settings)
            #expect(try await movieHasLocation(output) == isKept, "\(name)")
        }

        let still = ["dpi": "150", "stripGPS": "on", "includeMetadata": "off"]
        let poster = dir.appending(path: "poster.jpg"), cover = dir.appending(path: "reel-cover.jpg")
        try await ProductionExport.run(source: source, grade: Grade(), destination: poster, preset: "poster-frame", aspect: "keep",
                                       includeLocation: true, settings: still)
        _ = try await ReelCover.exportCover(from: source, grade: Grade(), to: cover, preset: "instagram-reel", aspect: "set",
                                            includeLocation: true, settings: still)
        for file in [poster, cover] {
            let properties = try imageProperties(of: file)
            #expect(number(kCGImagePropertyDPIWidth, in: properties) == 150, "\(file.lastPathComponent)")
            #expect(properties[kCGImagePropertyGPSDictionary as String] == nil, "\(file.lastPathComponent)")
            #expect(properties[kCGImagePropertyIPTCDictionary as String] == nil, "\(file.lastPathComponent)")
        }
    }

    // MARK: Colour

    @Test(.fastTest) func stillsKeepTheirColourProfileBitDepthAndHighlights() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "tagged.jpg")
        try writePhoto(to: source, width: 32, height: 32)
        var grade = Grade()
        grade.autoMode = .off
        let engine = GradeEngine()
        let linearSRGB = try #require(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        let linearP3 = try #require(CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3))
        /// A flat picture. Core Image clamps `CIColor` constants, so bright and negative values need a bitmap.
        func flat(_ red: Float, _ green: Float, _ blue: Float, in space: CGColorSpace) -> CIImage {
            let floats = [[Float]](repeating: [red, green, blue, 1], count: 256).flatMap { $0 }
            return CIImage(bitmapData: floats.withUnsafeBytes { Data($0) }, bytesPerRow: 256, size: CGSize(width: 16, height: 16),
                           format: .RGBAf, colorSpace: space)
        }
        func centre(_ image: CIImage, in space: CGColorSpace) -> [Float] {
            var pixel = [Float](repeating: 0, count: 4)
            engine.context.render(image, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: 8, y: 8, width: 1, height: 1),
                                  format: .RGBAf, colorSpace: space)
            return pixel
        }

        // An ordinary colour passes through every delivery colour space unchanged.
        for space in StillColorSpace.allCases {
            let mapped = centre(StillGamutMapping.apply(flat(0.4, 0.55, 0.25, in: linearSRGB), to: space), in: linearSRGB)
            #expect(zip(mapped, [0.4, 0.55, 0.25]).allSatisfy { abs($0 - $1) < 0.01 }, "\(space): \(mapped)")
        }
        // HDR mapping brings a negative channel into range and leaves the highlight above white.
        let bright = centre(StillGamutMapping.applyHDR(flat(2, -0.2, 0.4, in: linearP3), to: .displayP3), in: linearP3)
        #expect(bright[0] > 1.9 && bright[1] >= -0.005, "\(bright)")

        for (settings, profiles, depth, compression) in [
            (["colorSpace": "prophoto-rgb"], ["ROMM", "ProPhoto"], 16, 5),
            (["colorSpace": "adobe-rgb", "compression": "none", "bitDepth": "8"], ["Adobe RGB"], 8, 1),
        ] {
            let output = dir.appending(path: "archival-\(depth).tiff")
            try await ProductionExport.run(source: source, grade: grade, destination: output, preset: "archival-tiff", aspect: "keep",
                                           includeLocation: false, settings: settings)
            let properties = try imageProperties(of: output)
            let profile = properties[kCGImagePropertyProfileName as String] as? String ?? ""
            #expect(profiles.contains { profile.contains($0) }, "\(profile)")
            #expect(number(kCGImagePropertyDepth, in: properties) == depth)
            #expect(number(kCGImagePropertyTIFFCompression, in: tags(kCGImagePropertyTIFFDictionary, in: properties)) == compression)
        }

        // HDR HEIF is Display P3 only, and a JPEG print can't be 16-bit.
        for space in ["srgb", "adobe-rgb", "prophoto-rgb"] {
            for (preset, settings) in [("hdr-heif", [:]), ("custom-photo", ["format": "heif", "hdr": "on"])] {
                #expect(throws: LuttyError.self, "\(preset) in \(space)") {
                    try ProductionExport.Configuration(source: Self.photo, preset: preset, settings: settings.merging(["colorSpace": space]) { $1 })
                }
            }
        }
        #expect(throws: LuttyError.self) {
            try ProductionExport.Configuration(source: Self.photo, preset: "print-4x6", settings: ["bitDepth": "16"])
        }
        let print = try ProductionExport.Configuration(source: Self.photo, preset: "print-4x6", settings: ["format": "tiff", "bitDepth": "16"])
        #expect(print.extensions == ["tiff"] && print.tiffBitDepth == 16)

        // A highlight brighter than white is still brighter than white in the written file.
        try #require(MediaFormats.capabilities.stillFormats.contains(.heif))
        let highlight = flat(2.4, 1.6, 0.5, in: linearP3)
        let plan = try ProductionExport.Configuration(source: Self.photo, preset: "hdr-heif", settings: [:])
            .resolve(bounds: highlight.extent, grade: grade, aspect: "keep", ext: "heic")
        #expect(plan.stillHDR && plan.stillBitDepth == 10 && plan.stillColorSpace == .displayP3)
        let hdr = dir.appending(path: "hdr.heic")
        try ProductionExport.encodeStillImage(
            ProductionExport.renderQuantizedStill(highlight, plan: plan, grade: grade, engine: engine), from: source, to: hdr,
            width: plan.width, height: plan.height, format: .heif, colorSpace: plan.stillColorSpace, jpegQuality: plan.jpegQuality,
            grade: grade, includeLocation: false, stillHDR: true)
        let properties = try imageProperties(of: hdr)
        #expect(number(kCGImagePropertyDepth, in: properties) == 10)
        // 0xFFFF sends readers to the embedded profile instead of assuming sRGB.
        #expect(number(kCGImagePropertyExifColorSpace, in: tags(kCGImagePropertyExifDictionary, in: properties)) == 0xFFFF)
        let decoded = centre(try #require(CIImage(contentsOf: hdr, options: [.expandToHDR: true])), in: linearP3)
        #expect(decoded[0] > 1.2, "\(decoded)")

        // Ten bits without HDR.
        let settings = ["format": "heif", "bitDepth": "10", "hdr": "off", "colorSpace": "display-p3"]
        let sdr = dir.appending(path: "sdr.heic")
        let sdrPlan = try await ProductionExport.plan(source: source, grade: grade, destination: sdr, preset: "custom-photo",
                                                      aspect: "keep", settings: settings)
        #expect(sdrPlan.codec == "heif" && sdrPlan.stillBitDepth == 10 && !sdrPlan.stillHDR)
        try await ProductionExport.run(source: source, grade: grade, destination: sdr, preset: "custom-photo", aspect: "keep",
                                       includeLocation: false, settings: settings)
        #expect(number(kCGImagePropertyDepth, in: try imageProperties(of: sdr)) == 10)
    }

    // MARK: Saved presets

    @Test(.fastTest) func savedPresetsSurviveAndApplyTheirPrivacyChoice() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = Self.sharedPresets
        #expect(store.loadError == nil)
        #expect(store.fileURL.path.contains("lutty-user-presets-"))

        // Saving gives each name its own ID, which a rename keeps.
        let web = try store.save(UserExportPreset(
            name: "Client Web 150 DPI", mediaKind: .photo, basePreset: "web-2048", aspect: "keep",
            includeLocation: false, includeMetadata: true, settings: ["dpi": "150", "quality": "0.9"]))
        #expect(web.id == "user:client-web-150-dpi")
        let first = try store.save(UserExportPreset(name: "My Print!", mediaKind: .photo, basePreset: "print-4x6"))
        let second = try store.save(UserExportPreset(name: "My Print?", mediaKind: .photo, basePreset: "print-4x6"))
        #expect(first.id == "user:my-print" && second.id == "user:my-print-2")
        #expect(try store.rename(id: web.id, to: "Gallery Web 150").id == web.id)
        #expect(store.preset(idOrName: "gallery web 150")?.id == web.id)
        #expect(ExportSet.presetTitle(for: web.id) == "Gallery Web 150")
        #expect(try store.remove(idOrName: "My Print?")?.id == second.id)
        let reloaded = UserExportPresetStore(fileURL: store.fileURL)
        #expect(reloaded.preset(id: web.id)?.name == "Gallery Web 150")
        #expect(reloaded.preset(id: first.id) != nil && reloaded.preset(id: second.id) == nil)

        // A preset is for photos or for videos, and a video one keeps its base preset's loudness.
        #expect(ExportPresetCatalog.supports(presetID: web.id, isVideo: false))
        #expect(!ExportPresetCatalog.supports(presetID: web.id, isVideo: true))
        #expect(try ProductionExport.outputExtensions(source: Self.video, preset: web.id).isEmpty)
        let reels = try store.save(UserExportPreset(name: "Reels HLG", mediaKind: .video, basePreset: "vertical-hd",
                                                    settings: ["dynamicRange": "hlg", "codec": "hevc-10bit"]))
        #expect(ProductionExport.defaultLoudnessTarget(forPreset: reels.id) == .social)

        // Its own privacy choice wins over the app setting and over the caller, unless the caller overrides the preset itself.
        #expect(!ExportSetMember.defaultLocation(forPreset: web.id, following: .include))
        let source = dir.appending(path: "photo.jpg"), output = dir.appending(path: "out.jpg")
        try writePhoto(to: source, width: 64, height: 48)
        let plan = try await ProductionExport.plan(source: source, grade: Grade(), destination: output, preset: web.id, aspect: "keep")
        #expect(plan.dpi == 150 && plan.stripGPS && plan.includeMetadata && plan.jpegQuality == 0.9)
        let overridden = try await ProductionExport.plan(source: source, grade: Grade(), destination: output, preset: web.id,
                                                         aspect: "keep", settings: ["dpi": "240", "stripGPS": "off"])
        #expect(overridden.dpi == 240 && !overridden.stripGPS)
        try await ProductionExport.run(source: source, grade: Grade(), destination: output, preset: web.id, aspect: "keep",
                                       includeLocation: true, settings: [:])
        let properties = try imageProperties(of: output)
        #expect(number(kCGImagePropertyDPIWidth, in: properties) == 150)
        #expect(properties[kCGImagePropertyGPSDictionary as String] == nil)

        // An export keeps a whole copy of the preset, so later changes to the preset can't alter it.
        let bare = UserExportPreset(id: "user:web", name: "Web", mediaKind: .photo, basePreset: "custom-photo",
                                    includeLocation: false, includeMetadata: false, settings: ["format": "png", "longEdge": "64"])
        let captured = bare.capturedSettings(overriding: ["longEdge": "32", "stripGPS": "false"])
        #expect(captured == ["format": "png", "longEdge": "32", "includeMetadata": "false", "stripGPS": "false"])
        #expect(try ProductionExport.outputExtensions(source: Self.photo, preset: bare.basePreset, settings: captured) == ["png"])

        // Export sets and Quick Export accept it, but not a preset that is gone.
        #expect(ExportSet.isSupportedPresetID(web.id, store: store))
        #expect(!ExportSet.isSupportedPresetID("prototype", store: store))
        #expect(!ExportSet.isSupportedPresetID("user:does-not-exist", store: store))
        let sets = dir.appending(path: "sets", directoryHint: .isDirectory)
        let set = try ExportSetStore(directory: sets).save(ExportSet(name: "With User Preset", members: [
            ExportSetMember(preset: web.id, aspect: "keep"), ExportSetMember(preset: "instagram-feed", aspect: "set"),
        ]))
        #expect(ExportSetStore(directory: sets).set(id: set.id)?.members.map(\.preset) == [web.id, "instagram-feed"])
        let quick = QuickExportConfiguration(preset: web.id, aspect: "keep", location: false, settings: [:],
                                             exportSetName: set.name, exportSetMembers: set.members)
        _ = try QuickExportValidation.validate(quick)

        try rejectsUnsafeSaves(in: dir)
        try keepsPresetsFromANewerLutty(in: dir)
        try await staysWholeWhenManySaveAtOnce(in: dir)
    }

    private func rejectsUnsafeSaves(in dir: URL) throws {
        func webPreset(_ name: String, settings: [String: String] = [:]) -> UserExportPreset {
            UserExportPreset(name: name, mediaKind: .photo, basePreset: "web-2048", settings: settings)
        }
        // Only the owner can read the file and its folder.
        let folder = dir.appending(path: "private-store", directoryHint: .isDirectory)
        let file = folder.appending(path: "ExportPresets.json")
        let store = UserExportPresetStore(fileURL: file)
        _ = try store.save(webPreset("Photo Base"))
        for (path, mode) in [(folder.path, 0o700), (file.path, 0o600)] {
            let permissions = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
            #expect(permissions == mode, "\(path)")
        }

        for (reason, preset) in [
            ("a video preset would replace a photo one", UserExportPreset(name: "Photo Base", mediaKind: .video, basePreset: "youtube-1080p")),
            ("an internal base", UserExportPreset(name: "Proto", mediaKind: .photo, basePreset: "prototype")),
            ("a saved preset as base", UserExportPreset(name: "Chain", mediaKind: .photo, basePreset: "user:photo-base")),
            ("a long name", webPreset(String(repeating: "a", count: 81))),
        ] {
            #expect(throws: LuttyError.self, "\(reason)") { try store.save(preset) }
        }
        #expect(store.allPresets().map(\.name) == ["Photo Base"] && store.preset(named: "Photo Base")?.mediaKind == .photo)

        // A save that would make the file too large to read back is refused.
        let nearLimit = dir.appending(path: "near-limit.json")
        let padding = String(repeating: "x", count: UserExportPresetStore.maximumFileBytes - 300)
        let nearLimitData = Data("""
        {"version":1,"presets":[{"id":"user:future-pad","name":"Future Pad","mediaKind":"photo","basePreset":"future-pad-base","aspect":"keep","includeLocation":false,"includeMetadata":true,"settings":{},"pad":"\(padding)"}]}
        """.utf8)
        try nearLimitData.write(to: nearLimit)
        let nearLimitStore = UserExportPresetStore(fileURL: nearLimit)
        #expect(nearLimitStore.loadError == nil)
        #expect(throws: LuttyError.self) {
            try nearLimitStore.save(webPreset("Pushes Over One MiB Limit Preset", settings: ["quality": "0.9", "dpi": "300"]))
        }
        #expect(try Data(contentsOf: nearLimit) == nearLimitData)

        // A link is not followed, and a folder is not a preset file.
        let target = dir.appending(path: "target.json"), link = dir.appending(path: "link.json")
        let empty = Data(#"{"version":1,"presets":[]}"#.utf8)
        try empty.write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        for unsafe in [link, folder] {
            let store = UserExportPresetStore(fileURL: unsafe)
            #expect(store.loadError != nil, "\(unsafe.lastPathComponent)")
            #expect(throws: LuttyError.self, "\(unsafe.lastPathComponent)") { try store.save(webPreset("Blocked")) }
        }
        #expect(try Data(contentsOf: target) == empty)
    }

    /// A preset built on one this version doesn't have is hidden, but stays in the file with everything it says.
    private func keepsPresetsFromANewerLutty(in dir: URL) throws {
        let file = dir.appending(path: "unknown-base.json")
        try Data("""
        {"version": 1, "presets": [
          {"id": "user:known", "name": "Known Photo", "mediaKind": "photo", "basePreset": "web-2048", "aspect": "keep",
           "includeLocation": false, "includeMetadata": true, "settings": {"dpi": "72"}},
          {"id": "user:future-8k", "name": "Future 8K Still", "mediaKind": "photo", "basePreset": "future-8k-raw", "aspect": "set",
           "includeLocation": true, "includeMetadata": true, "extraFutureKey": {"nested": [7, 8]}, "settings": {"codec": "jxl"}}
        ]}
        """.utf8).write(to: file)
        let store = UserExportPresetStore(fileURL: file)
        #expect(store.loadError == nil)
        #expect(store.allPresets().map(\.id) == ["user:known"])
        #expect(throws: LuttyError.self) {
            try store.save(UserExportPreset(name: "Future 8K Still", mediaKind: .photo, basePreset: "web-2048"))
        }
        _ = try store.save(UserExportPreset(name: "Another Photo", mediaKind: .photo, basePreset: "web-2048"))
        _ = try store.remove(id: "user:known")
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let presets = try #require(root["presets"] as? [[String: Any]])
        let kept = try #require(presets.first { $0["id"] as? String == "user:future-8k" })
        #expect((kept["extraFutureKey"] as? [String: Any])?["nested"] as? [Int] == [7, 8])
        #expect((kept["settings"] as? [String: String]) == ["codec": "jxl"])
    }

    private func staysWholeWhenManySaveAtOnce(in dir: URL) async throws {
        let file = dir.appending(path: "concurrent.json")
        let store = UserExportPresetStore(fileURL: file)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<12 {
                group.addTask {
                    let isPhoto = index.isMultiple(of: 2)
                    let saved = try store.save(UserExportPreset(name: "Concurrent Preset \(index)", mediaKind: isPhoto ? .photo : .video,
                                                                basePreset: isPhoto ? "web-2048" : "youtube-1080p"))
                    _ = store.allPresets()
                    let renamed = try store.rename(id: saved.id, to: "Renamed Preset \(index)")
                    if index.isMultiple(of: 3) { _ = try store.remove(id: renamed.id) }
                }
            }
            try await group.waitForAll()
        }
        let reloaded = UserExportPresetStore(fileURL: file)
        #expect(reloaded.loadError == nil)
        #expect(Set(reloaded.allPresets().map(\.name)) == Set([1, 2, 4, 5, 7, 8, 10, 11].map { "Renamed Preset \($0)" }))
    }
}

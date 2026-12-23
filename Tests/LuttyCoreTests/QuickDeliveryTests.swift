import CoreImage
import Foundation
import ImageIO
@testable import LuttyCore
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1)))
struct QuickDeliveryTests {
    private static let secrets = ["SECRETBODY", "SECRETLENS", "SECRETOWNER", "SECRETARTIST", "SECRETRIGHTS", "SECRETNOTE", "SECRETID", "SECRETWORD"]

    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "lutty-quick-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    /// A picture whose colour tells the position, with every private tag a camera or program might add.
    private func photo(_ name: String, in folder: URL, width: Int, height: Int, orientation: Int = 1,
                       type: UTType = .jpeg) throws -> URL {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for x in 0..<32 {
            for y in 0..<32 {
                context.setFillColor(red: Double(x) / 31, green: Double(y) / 31, blue: 0.4, alpha: 1)
                context.fill(CGRect(x: x * width / 32, y: y * height / 32, width: width / 32 + 1, height: height / 32 + 1))
            }
        }
        let url = folder.appending(path: name)
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try #require(context.makeImage()), [
            kCGImagePropertyOrientation: orientation,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:12:22 10:43:37", kCGImagePropertyExifSubsecTimeOriginal: "916",
                kCGImagePropertyExifOffsetTimeOriginal: "+01:00", kCGImagePropertyExifFNumber: 1.8, kCGImagePropertyExifLensModel: "FE 85mm F1.8",
                kCGImagePropertyExifBodySerialNumber: "SECRETBODY", kCGImagePropertyExifLensSerialNumber: "SECRETLENS",
                kCGImagePropertyExifCameraOwnerName: "SECRETOWNER", kCGImagePropertyExifImageUniqueID: "SECRETID",
                kCGImagePropertyExifUserComment: "SECRETNOTE",
            ],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "SONY", kCGImagePropertyTIFFModel: "ILCE-7CM2",
                                             kCGImagePropertyTIFFArtist: "SECRETARTIST", kCGImagePropertyTIFFCopyright: "SECRETRIGHTS"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 52.1, kCGImagePropertyGPSLatitudeRef: "N",
                                            kCGImagePropertyGPSLongitude: 4.2, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCKeywords: ["SECRETWORD"]],
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(writer))
        return url
    }

    private func tags(_ url: URL) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    private func size(_ url: URL) throws -> [Int] {
        let tags = try tags(url)
        return [tags[kCGImagePropertyPixelWidth] as? Int ?? 0, tags[kCGImagePropertyPixelHeight] as? Int ?? 0]
    }

    /// The mean difference of two pictures of one size, in levels of 255.
    private func difference(_ one: CGImage, _ other: CGImage) throws -> Double {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let pixels = try [one, other].map { image -> [UInt8] in
            let context = try #require(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                                 bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return Array(UnsafeRawBufferPointer(start: context.data, count: image.width * image.height * 4))
        }
        return zip(pixels[0], pixels[1]).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(pixels[0].count)
    }

    private func bytes(_ image: CGImage) throws -> Data { try #require(image.dataProvider?.data) as Data }

    private var look: Grade {
        var grade = Grade()
        grade.autoMode = .off
        grade.picture.warmth = 0.3
        grade.picture.contrast = 0.2
        return grade
    }

    @Test("The pixels are those of an ordinary export with the same edit, at the target's size and never enlarged")
    func parity() async throws {
        try await withFolder { folder in
            let engine = GradeEngine(), out = folder.appending(path: "out")
            let large = try photo("large.jpg", in: folder, width: 2100, height: 1400), small = try photo("small.jpg", in: folder, width: 300, height: 200)
            for source in [large, small] {
                var cropped = look
                cropped.crop = .square
                for grade in [look, cropped] {
                    let photo = try await QuickDelivery.open(source, grade: grade, engine: engine)
                    let quick = try QuickDelivery.render(photo, target: .whatsApp, engine: engine)
                    let plan = try ProductionExport.Configuration(source: source, preset: "whatsapp", settings: [:])
                        .resolve(bounds: photo.image.extent, grade: photo.grade, aspect: "keep", ext: "jpg")
                    let ordinary = try ProductionExport.renderQuantizedStill(photo.image, plan: plan, grade: photo.grade, engine: engine)
                    #expect(quick.width == ordinary.width && quick.height == ordinary.height)
                    #expect(try bytes(quick) == bytes(ordinary))
                }
            }
            // The photos of Style & Send look as their export will. Auto on, because its measurement is handed on too.
            var styled = look
            styled.crop = .square
            styled.autoMode = .auto
            let pictures = FinishPictures(engine: engine), exported = try await QuickDelivery.open(large, grade: styled, engine: engine)
            for shown in [try await pictures.draw(large, with: styled), try await pictures.drawLarge(large, with: styled)] {
                let plan = try ProductionExport.Configuration(source: large, preset: "custom-photo", settings: ["longEdge": "\(shown.width)"])
                    .resolve(bounds: exported.image.extent, grade: exported.grade, aspect: "keep", ext: "jpg")
                let ordinary = try ProductionExport.renderQuantizedStill(exported.image, plan: plan, grade: exported.grade, engine: engine)
                #expect(shown.width == ordinary.width && shown.height == ordinary.height)
                #expect(try difference(shown, ordinary) < 2)
            }
            // The camera's picture comes first, with the same edits, so that nothing jumps when the exact one replaces it.
            let quick = try pictures.quick(large, geometry: styled.geometry)
            let first = try #require(try FinishPictures(engine: engine).draw(quick, with: styled)), tile = try await pictures.draw(large, with: styled)
            #expect(first.width == tile.width && first.height == tile.height)
            #expect(try difference(first, tile) < 2)
            let auto = try #require(pictures.autoAdjustment(for: large, with: styled)), measured = try #require(exported.grade.autoAdjustment)
            #expect(abs(auto.exposureStops - measured.exposureStops) < 0.02)
            // A look that empties the picture is worth a second look, and a picture that was white before is not.
            styled.picture.exposure = 4
            #expect(try await pictures.light(large, with: styled).problem == .blownHighlights)
            #expect(FinishLight.Change(before: .init(white: 0.6, bright: 1), after: .init(white: 0.62, bright: 1)).problem == nil)

            let expected: [(QuickDelivery.Target, [Int], [Int])] = [
                (.whatsApp, [1600, 1067], [300, 200]), (.whatsAppHD, [2100, 1400], [300, 200]),
                (.instagramFeed, [1080, 1350], [160, 200]), (.instagramStory, [788, 1400], [113, 200]), (.fullSize, [2100, 1400], [300, 200]),
            ]
            for (target, wanted, unscaled) in expected {
                let file = try await QuickDelivery.write(large, grade: look, target: target, into: out, engine: engine)
                #expect(file.lastPathComponent == "large-\(target.rawValue).jpg")
                let tiny = try await QuickDelivery.write(small, grade: look, target: target, into: out, engine: engine)
                // An unscaled 9:16 crop is 787.5 pixels wide here, so its place decides which way it rounds.
                let spare = target == .instagramStory ? 1 : 0
                for (got, wanted) in [(try size(file), wanted), (try size(tiny), unscaled)] {
                    #expect(abs(got[0] - wanted[0]) <= spare && got[1] == wanted[1], "\(target) gave \(got)")
                }
            }
            #expect(QuickDelivery.size(of: CGSize(width: 7008, height: 4672), target: .whatsAppHD) == CGSize(width: 4096, height: 2731))
            #expect(QuickDelivery.size(of: CGSize(width: 2628, height: 4671), target: .instagramStory) == CGSize(width: 1080, height: 1920))
            // Nothing is replaced, and nothing hidden stays behind.
            let again = try await QuickDelivery.write(small, grade: look, target: .whatsApp, into: out, engine: engine)
            #expect(again.lastPathComponent == "small-whatsapp (2).jpg")
            #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).count == 11)
        }
    }

    @Test("Time and exposure stay. Location, serial numbers, names and notes do not")
    func privacy() async throws {
        try await withFolder { folder in
            let engine = GradeEngine()
            for type in [UTType.jpeg, .heic] {
                let source = try photo(type == .jpeg ? "a.jpg" : "b.HIF", in: folder, width: 320, height: 200, orientation: 6, type: type)
                // Sony names HEIF photos .HIF. They open as any still does.
                #expect(MediaFormats.isStill(source) && MediaFiles.isMedia(source))
                #expect(PreviewMedia.defaultInput(for: source, inherited: nil) == .display)
                #expect(try engine.openStill(source).extent.size == CGSize(width: 200, height: 320))
                let before = try Data(contentsOf: source)
                #expect(before.range(of: Data("SECRETBODY".utf8)) != nil, "The fixture must hold what is removed")
                let file = try await QuickDelivery.write(source, grade: look, target: .whatsApp, into: folder, engine: engine)
                #expect(file.pathExtension == "jpg")
                let after = try Data(contentsOf: file)
                for secret in Self.secrets + ["ns.adobe.com", "Photoshop"] { #expect(after.range(of: Data(secret.utf8)) == nil, "\(secret)") }
                let tags = try tags(file)
                #expect(tags[kCGImagePropertyGPSDictionary] == nil && tags[kCGImagePropertyIPTCDictionary] == nil)
                let exif = try #require(tags[kCGImagePropertyExifDictionary] as? [CFString: Any])
                #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:12:22 10:43:37")
                #expect(exif[kCGImagePropertyExifOffsetTimeOriginal] as? String == "+01:00")
                #expect(exif[kCGImagePropertyExifFNumber] as? Double == 1.8)
                #expect(tags[kCGImagePropertyProfileName] as? String == "sRGB IEC61966-2.1")
                // The turn is in the pixels now.
                #expect(try size(file) == [200, 320] && tags[kCGImagePropertyOrientation] as? Int ?? 1 == 1)
            }
            // A HEIF export gets a name other programs know.
            #expect(try !ProductionExport.outputExtensions(source: folder.appending(path: "b.HIF"), preset: "custom",
                                                           settings: ["format": "heif"]).contains("hif"))
        }
    }

    @Test("Ordinary exports keep their tags but no serial number or owner name")
    func ordinaryExport() async throws {
        try await withFolder { folder in
            let source = try photo("a.jpg", in: folder, width: 320, height: 200)
            for preset in ["whatsapp", "instagram-feed"] {
                let output = folder.appending(path: "\(preset).jpg")
                _ = try await ProductionExport.run(source: source, grade: look, destination: output, preset: preset, aspect: "keep",
                                               includeLocation: true, settings: [:])
                let data = try Data(contentsOf: output)
                for secret in ["SECRETBODY", "SECRETLENS", "SECRETOWNER"] { #expect(data.range(of: Data(secret.utf8)) == nil, "\(preset) \(secret)") }
                let exif = try #require(try tags(output)[kCGImagePropertyExifDictionary] as? [CFString: Any])
                #expect(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:12:22 10:43:37")
            }
        }
    }

    @Test("The person's own crop wins, then a saved one, and a shown crop is used as it is")
    func ownCrop() async throws {
        try await withFolder { folder in
            let engine = GradeEngine()
            let source = try photo("a.jpg", in: folder, width: 1500, height: 1000)
            var grade = look
            grade.cropVariants = ["4:5": CGRect(x: 0, y: 0, width: 0.5, height: 0.9375)]
            #expect(try await QuickDelivery.crop(for: source, grade: grade, target: .instagramFeed, engine: engine) == grade.cropVariants["4:5"])
            grade.cropRectangle = CGRect(x: 0.2, y: 0, width: 0.6, height: 0.9)
            #expect(try await QuickDelivery.crop(for: source, grade: grade, target: .instagramFeed, engine: engine) == grade.cropRectangle)
            #expect(try size(await QuickDelivery.write(source, grade: grade, target: .instagramFeed, into: folder, engine: engine)) == [900, 900])

            let shown = try await QuickDelivery.crop(for: source, grade: look, target: .instagramFeed, engine: engine)
            #expect(abs(shown.width * 1500 - 800) < 0.01 && shown.height == 1)
            var chosen = look
            chosen.cropRectangle = shown
            let photo = try await QuickDelivery.open(source, grade: look, engine: engine)
            let cropped = try await QuickDelivery.open(source, grade: chosen, engine: engine)
            #expect(try bytes(QuickDelivery.render(photo, target: .instagramFeed, engine: engine))
                == bytes(QuickDelivery.render(cropped, target: .instagramFeed, engine: engine)))

            // A straightened picture is cropped inside its own edges.
            var tilted = look
            tilted.geometry.straighten = 5
            let inside = try await QuickDelivery.crop(for: source, grade: tilted, target: .instagramStory, engine: engine)
            #expect(CropGeometry.isValid(inside) && inside.height < 1)
        }
    }
}

import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import Testing
@testable import LuttyCore

// Viewer and export must render the same pixels. These tests render one frame through the viewer
// recipe (`ViewerRenderFrame`, `VideoFrameGeometry`) and the export recipe (`ProductionExport.render`,
// `ExportVideoSource`) and diff them. Every fixture here is generated in code, so nothing needs
// licence clearance. Real-camera references are opt-in; see `referenceFixturesMatchViewerAndExport`.

@Suite(.timeLimit(.minutes(2)))
struct ViewerParityTests {
    // MARK: Stills

    @Test(.fastTest) func viewerAndExportRenderTheSameStillAtOutputSize() {
        let engine = GradeEngine()
        let source = Self.chart()
        var picture = Grade()
        picture.picture.exposure = 0.4
        picture.picture.contrast = 0.3
        picture.picture.saturation = 0.25
        picture.picture.sharpness = 0.5
        picture.picture.vignette = 0.3
        var cropped = picture
        cropped.cropRectangle = CGRect(x: 0.25, y: 0, width: 0.5, height: 1)

        for (label, grade) in [("neutral", Grade()), ("picture", picture), ("crop", cropped)] {
            let canvas = grade.cropBounds(in: source.extent)
            let plan = Self.plan(width: Int(canvas.width), height: Int(canvas.height),
                                 normalizedCrop: grade.normalizedCrop(for: source.extent.size))
            let bounds = CGRect(origin: .zero, size: canvas.size)
            let viewer = ViewerRenderFrame(source: source, grade: grade, time: nil, bounds: bounds, zoom: 1, pan: .zero,
                                           usesLanczos: true, exportPlan: nil).image(using: engine)
            let export = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true)
            #expect(export.extent == bounds, "\(label)")
            let difference = Self.maximumDifference(viewer, export, in: bounds, engine: engine)
            #expect(difference <= 0.002, "\(label): viewer and export differ by \(difference)")
        }
    }

    @Test(.fastTest) func viewerAndExportDownscaleAStillAlike() {
        let engine = GradeEngine()
        let source = Self.chart()
        var grade = Grade()
        grade.picture.contrast = 0.2
        let bounds = CGRect(x: 0, y: 0, width: 32, height: 18)
        let plan = Self.plan(width: 32, height: 18, normalizedCrop: CropGeometry.full)
        let viewer = ViewerRenderFrame(source: source, grade: grade, time: nil, bounds: bounds, zoom: 1, pan: .zero,
                                       usesLanczos: true, exportPlan: nil).image(using: engine)
        let export = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true)
        let difference = Self.maximumDifference(viewer, export, in: bounds, engine: engine)
        #expect(difference <= 0.004, "downscaled viewer and export differ by \(difference)")
    }

    // MARK: Video geometry

    @Test(.fastTest) func viewerPlacesCleanApertureAndNaturalSizeLikeExport() {
        // A 64x36 decoded buffer with a centred 60x32 clean aperture and a red 2-pixel border outside it.
        let decoded = CGRect(x: 0, y: 0, width: 64, height: 36)
        let aperture = CGRect(x: 2, y: 2, width: 60, height: 32)
        let picture = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5)).cropped(to: aperture)
            .composited(over: CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: decoded))
        let engine = GradeEngine()

        // Landscape at natural size.
        let landscape = VideoFrameGeometry(naturalSize: CGSize(width: 60, height: 32), orientation: .identity)
        let placed = landscape.present(picture, cleanRect: aperture)
        #expect(placed.extent == CGRect(x: 0, y: 0, width: 60, height: 32))
        #expect(Self.reddest(placed, engine: engine) < 0.05, "the clean aperture border is visible")

        // Rotated a quarter turn, as a portrait phone clip's preferred transform does.
        let quarterTurn = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 32, ty: 0)
        let portrait = VideoFrameGeometry(naturalSize: CGSize(width: 60, height: 32), orientation: quarterTurn)
        #expect(portrait.bounds == CGRect(x: 0, y: 0, width: 32, height: 60))
        let turned = portrait.present(picture, cleanRect: aperture)
        #expect(turned.extent == portrait.bounds)
        #expect(Self.reddest(turned, engine: engine) < 0.05)

        // Anamorphic: natural size wider than the aperture, so the picture is stretched, not letterboxed.
        let anamorphic = VideoFrameGeometry(naturalSize: CGSize(width: 80, height: 32), orientation: .identity)
        let stretched = anamorphic.present(picture, cleanRect: aperture)
        #expect(stretched.extent == CGRect(x: 0, y: 0, width: 80, height: 32))
        #expect(Self.reddest(stretched, engine: engine) < 0.05)

        // The previous viewer path oriented the whole buffer and showed the border.
        let previous = picture.transformed(by: .identity)
        #expect(previous.extent.size != placed.extent.size)
    }

    @Test(.fastTest) func viewerGeometryReadsTheBufferCleanAperture() throws {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        #expect(CVPixelBufferCreate(nil, 64, 36, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess)
        let pixels = try #require(buffer)
        let aperture: [CFString: Any] = [
            kCVImageBufferCleanApertureWidthKey: 60, kCVImageBufferCleanApertureHeightKey: 32,
            kCVImageBufferCleanApertureHorizontalOffsetKey: 0, kCVImageBufferCleanApertureVerticalOffsetKey: 0,
        ]
        CVBufferSetAttachment(pixels, kCVImageBufferCleanApertureKey, aperture as CFDictionary, .shouldPropagate)
        #expect(CVImageBufferGetCleanRect(pixels) == CGRect(x: 2, y: 2, width: 60, height: 32))
        let geometry = VideoFrameGeometry(naturalSize: CGSize(width: 60, height: 32), orientation: .identity)
        let placed = geometry.present(pixels, using: GradeEngine(), input: .display)
        #expect(placed.extent == geometry.bounds)
    }

    @Test(.tags(.media), .mediaTest) func viewerAndExportAgreeOnAGeneratedCleanApertureClip() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyViewerParity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = directory.appending(path: "aperture.mov")
        try await Self.writeApertureClip(to: clip)

        let asset = AVURLAsset(url: clip)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track,
                                              outputSettings: try await GradeEngine.videoPixelSettings(for: track))
        reader.add(output)
        #expect(reader.startReading())
        defer { reader.cancelReading() }
        let sample = try #require(output.copyNextSampleBuffer())
        let pixels = try #require(sample.imageBuffer)
        #expect(CVImageBufferGetCleanRect(pixels).size == CGSize(width: 60, height: 32),
                "the decoder dropped the clean aperture; the fixture no longer exercises it")

        let engine = GradeEngine()
        let viewer = VideoFrameGeometry(naturalSize: natural, orientation: transform)
            .present(pixels, using: engine, input: .display)
        let export = try await ExportVideoSource(clip)
        #expect(viewer.extent == export.bounds)
        #expect(Self.reddest(viewer, engine: engine) < 0.12, "the viewer shows pixels outside the clean aperture")
    }

    // MARK: Real-camera references (opt-in)

    /// Set `LUTTY_REFERENCE_FIXTURES` to a folder holding `manifest.json`:
    /// `{"fixtures": [{"file": "a7iv-tv-range.mp4", "licence": "…", "source": "…", "time": 0.5}]}`.
    /// Entries without a licence are refused, so only source-cleared camera originals are used.
    @Test(.tags(.media), .mediaTest,
          .enabled(if: ProcessInfo.processInfo.environment["LUTTY_REFERENCE_FIXTURES"] != nil))
    func referenceFixturesMatchViewerAndExport() async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LUTTY_REFERENCE_FIXTURES"]))
        let manifest = try JSONDecoder().decode(ReferenceManifest.self,
                                                from: Data(contentsOf: folder.appending(path: "manifest.json")))
        #expect(!manifest.fixtures.isEmpty)
        let engine = GradeEngine()
        for fixture in manifest.fixtures {
            let licence = fixture.licence?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            #expect(!licence.isEmpty, "\(fixture.file) has no licence and is not used")
            guard !licence.isEmpty else { continue }
            let url = folder.appending(path: fixture.file)
            var grade = Grade()
            grade.input = PreviewMedia.defaultInput(for: url, inherited: nil)
            grade.picture.contrast = 0.2
            let source: CIImage
            if GradeEngine.isVideo(url) {
                let export = try await ExportVideoSource(url)
                let asset = AVURLAsset(url: url)
                let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
                let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
                let reader = try AVAssetReader(asset: asset)
                let output = AVAssetReaderTrackOutput(track: track,
                                                      outputSettings: try await GradeEngine.videoPixelSettings(for: track))
                reader.add(output)
                reader.timeRange = CMTimeRange(start: CMTime(seconds: fixture.time ?? 0, preferredTimescale: 600),
                                               duration: .positiveInfinity)
                #expect(reader.startReading())
                let pixels = try #require(output.copyNextSampleBuffer()?.imageBuffer)
                reader.cancelReading()
                source = VideoFrameGeometry(naturalSize: natural, orientation: transform)
                    .present(pixels, using: engine, input: grade.input)
                #expect(source.extent == export.bounds, "\(fixture.file)")
            } else {
                // Stills: the viewer's reduced preview against the full-resolution export, at preview size.
                let preview = try PreviewMedia.RawPreviewCache().openStill(url, using: engine)
                let full = try engine.openStill(url)
                let viewer = ViewerRenderFrame(source: preview, grade: grade, time: nil,
                                               bounds: CGRect(origin: .zero, size: preview.extent.size),
                                               zoom: 1, pan: .zero, usesLanczos: true, exportPlan: nil).image(using: engine)
                let plan = Self.plan(width: Int(preview.extent.width), height: Int(preview.extent.height),
                                     normalizedCrop: CropGeometry.full)
                let export = ProductionExport.render(full, plan: plan, grade: grade, engine: engine, opaque: true)
                let mean = Self.meanDifference(viewer, export, in: CGRect(origin: .zero, size: preview.extent.size),
                                               engine: engine)
                print("viewer-parity \(fixture.file) mean=\(mean)")
                #expect(mean <= 0.02, "\(fixture.file): preview and export differ by \(mean) on average")
                continue
            }
            let canvas = CGRect(origin: .zero, size: source.extent.size)
            let plan = Self.plan(width: Int(canvas.width), height: Int(canvas.height), normalizedCrop: CropGeometry.full)
            let viewer = ViewerRenderFrame(source: source, grade: grade, time: fixture.time, bounds: canvas, zoom: 1,
                                           pan: .zero, usesLanczos: true, exportPlan: nil).image(using: engine)
            let export = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true,
                                                 time: fixture.time)
            let difference = Self.maximumDifference(viewer, export, in: canvas, engine: engine)
            print("viewer-parity \(fixture.file) max=\(difference)")
            #expect(difference <= 0.002, "\(fixture.file): viewer and export differ by \(difference)")
        }
    }

    private struct ReferenceManifest: Decodable {
        struct Fixture: Decodable {
            let file: String
            let licence: String?
            let source: String?
            let time: Double?
        }
        let fixtures: [Fixture]
    }

    // MARK: Fixtures

    /// Six colour patches over a horizontal ramp, with one-pixel stripes on the right.
    static func chart(width: Int = 64, height: Int = 36) -> CIImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for x in 0..<width {
            let level = CGFloat(x) / CGFloat(width - 1)
            context.setFillColor(red: level, green: level, blue: level, alpha: 1)
            context.fill(CGRect(x: x, y: 0, width: 1, height: height / 2))
        }
        let patches: [(CGFloat, CGFloat, CGFloat)] = [(0.8, 0.2, 0.2), (0.2, 0.7, 0.3), (0.2, 0.3, 0.8),
                                                      (0.9, 0.8, 0.2), (0.6, 0.3, 0.7), (0.45, 0.45, 0.45)]
        let patchWidth = (width - 8) / patches.count
        for (index, patch) in patches.enumerated() {
            context.setFillColor(red: patch.0, green: patch.1, blue: patch.2, alpha: 1)
            context.fill(CGRect(x: index * patchWidth, y: height / 2, width: patchWidth, height: height - height / 2))
        }
        for x in stride(from: width - 8, to: width, by: 2) {
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(CGRect(x: x, y: height / 2, width: 1, height: height - height / 2))
        }
        return CIImage(cgImage: context.makeImage()!)
    }

    static func plan(width: Int, height: Int, normalizedCrop: CGRect) -> ProductionExport.Plan {
        ProductionExport.Plan(
            width: width, height: height, crop: CGRect(x: 0, y: 0, width: width, height: height),
            normalizedCrop: normalizedCrop, codec: "jpeg", container: "jpg", backend: "coreimage",
            preservesAlpha: false, jpegBackground: nil, framesPerSecond: nil, frameRate: nil,
            regridsFrameRate: false, duration: nil, videoBitrate: nil, audioBitrate: nil, audioMode: .none,
            jpegQuality: nil, estimatedBytes: nil, targetBytes: nil, compressionRatio: nil, qualityLoss: nil, warnings: []
        )
    }

    static func pixels(_ image: CIImage, in rect: CGRect, engine: GradeEngine) -> [SIMD4<Float>] {
        let width = max(1, Int(rect.width))
        let height = max(1, Int(rect.height))
        var output = [SIMD4<Float>](repeating: .zero, count: width * height)
        engine.context.render(image, toBitmap: &output, rowBytes: width * MemoryLayout<SIMD4<Float>>.stride,
                              bounds: rect, format: .RGBAf, colorSpace: GradeEngine.rec709)
        return output
    }

    static func maximumDifference(_ a: CIImage, _ b: CIImage, in rect: CGRect, engine: GradeEngine) -> Float {
        zip(pixels(a, in: rect, engine: engine), pixels(b, in: rect, engine: engine)).reduce(0) { result, pair in
            let delta = abs(pair.0 - pair.1)
            return max(result, max(delta.x, max(delta.y, delta.z)))
        }
    }

    static func meanDifference(_ a: CIImage, _ b: CIImage, in rect: CGRect, engine: GradeEngine) -> Float {
        let pairs = zip(pixels(a, in: rect, engine: engine), pixels(b, in: rect, engine: engine))
        var total: Float = 0
        var count: Float = 0
        for (x, y) in pairs {
            let delta = abs(x - y)
            total += (delta.x + delta.y + delta.z) / 3
            count += 1
        }
        return count > 0 ? total / count : 0
    }

    /// The largest amount by which red exceeds green anywhere in the image.
    static func reddest(_ image: CIImage, engine: GradeEngine) -> Float {
        pixels(image, in: image.extent, engine: engine).reduce(0) { max($0, $1.x - $1.y) }
    }

    /// A one-second 64x36 clip with a 60x32 clean aperture and a red border outside it.
    static func writeApertureClip(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 36,
            AVVideoCleanApertureKey: [
                AVVideoCleanApertureWidthKey: 60, AVVideoCleanApertureHeightKey: 32,
                AVVideoCleanApertureHorizontalOffsetKey: 0, AVVideoCleanApertureVerticalOffsetKey: 0,
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64,
            kCVPixelBufferHeightKey as String: 36,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? LuttyError.message("Writer did not start.") }
        writer.startSession(atSourceTime: .zero)
        for index in 0..<30 {
            let deadline = ContinuousClock.now + .seconds(5)
            while !input.isReadyForMoreMediaData {
                guard ContinuousClock.now < deadline else { throw LuttyError.message("Writer stalled.") }
                try await Task.sleep(for: .milliseconds(2))
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 64, 36, kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { throw LuttyError.message("Could not allocate a frame.") }
            CVPixelBufferLockBaseAddress(buffer, [])
            let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
            for y in 0..<36 {
                for x in 0..<64 {
                    let inside = x >= 2 && x < 62 && y >= 2 && y < 34
                    let pixel = base.advanced(by: y * rowBytes + x * 4)
                    pixel[0] = inside ? 128 : 0
                    pixel[1] = inside ? 128 : 0
                    pixel[2] = inside ? 128 : 255
                    pixel[3] = 255
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30)) else {
                throw writer.error ?? LuttyError.message("Could not append a frame.")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? LuttyError.message("Writer did not finish.") }
    }
}

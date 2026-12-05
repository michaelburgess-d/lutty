import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct ShotGradingMediaParityTests {
    /// Generates a tiny 64×36 @ 30fps split-only clip (`changesPlayback == false`) where:
    /// - Left half (`x < 32`) is uniform neutral mid-grey `(128, 128, 128)` so shot deltas produce clean,
    ///   comparable RGB values across preview, FrameCapture and ProductionExport.
    /// - Right half (`x >= 32`) carries a 4-bit spatial frame-index barcode (four 16×18 blocks encoding
    ///   frame indices `0..<12`), catching any 1-frame drift across all three pipelines.
    @Test func splitOnlyMediaParityAcrossPreviewCaptureAndProductionExport() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "lutty-shot-grading-parity-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let width = 64
        let height = 36
        let frameCount = 12
        let cutFrame = 6
        let source = directory.appending(path: "source.mov")
        try await writeTestVideo(
            to: source,
            width: width,
            height: height,
            frameRate: .rate30,
            frameCount: frameCount,
            colorForPixel: { frameIndex, x, y in
                if x < width / 2 {
                    return (128, 128, 128)
                }
                let bitCol = (x - width / 2) / 16   // 0 or 1
                let bitRow = y / 18                  // 0 or 1
                let bitIndex = bitRow * 2 + bitCol   // 0...3
                let isSet = ((frameIndex >> bitIndex) & 1) == 1
                let v: UInt8 = isSet ? 236 : 20
                return (v, v, v)
            }
        )

        // Build a split-only timeline (`changesPlayback == false`) cut cleanly at frame 6 (6/30s).
        let frames = try await VideoFrameTimeline.load(from: source)
        let cutTime = CMTime(value: Int64(cutFrame), timescale: 30)
        var grade = Grade()
        grade.picture.contrast = 0.15
        let splitResult = try await grade.splitTimeline(at: cutTime.seconds, using: frames)
        let split = try #require(splitResult)
        #expect(!grade.timeline.changesPlayback)
        #expect(grade.timeline.hasEdits)

        let segments = try await frames.snappedSegments(for: grade.timeline)
        #expect(segments.count == 2)
        let shot1ID = segments[0].sectionID
        let shot2ID = segments[1].sectionID
        #expect(shot2ID == split.id)
        #expect(segments[1].startTime == cutTime)

        // Apply distinct manual Picture deltas to Shot 1 (darker & cooler) and Shot 2 (brighter & warmer).
        let shot1Delta = try ShotPictureDelta(offsets: [.exposure: -0.9, .warmth: -0.6])
        let shot2Delta = try ShotPictureDelta(offsets: [.exposure: 0.9, .warmth: 0.6])
        try grade.shotGrades.setPictureDelta(shot1Delta, for: shot1ID)
        try grade.shotGrades.setPictureDelta(shot2Delta, for: shot2ID)

        // Run ProductionExport (native-size ProRes 422 MOV keeps 64×36 without scaling).
        let exported = directory.appending(path: "exported.mov")
        let plan = try await ProductionExport.plan(source: source, grade: grade, destination: exported,
                                                   preset: "high-def-video", aspect: "keep", settings: [:])
        try await ProductionExport.run(source: source, grade: grade, destination: exported,
                                       preset: "high-def-video", aspect: "keep",
                                       includeLocation: false, settings: [:])

        let exportedFrames = try await Self.decodeAllFrames(from: exported)
        #expect(exportedFrames.count == frameCount)

        // Check both sides of the cut and the exact cut frame:
        // frame 5 (last frame of Shot 1), frame 6 (exact cut -> incoming Shot 2), frame 7 (interior of Shot 2).
        let engine = GradeEngine()
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        for index in [cutFrame - 1, cutFrame, cutFrame + 1] {
            let expectedOwner = index < cutFrame ? shot1ID : shot2ID
            let frameTime = CMTime(value: Int64(index), timescale: 30)

            // 1. Preview path: exact timestamp decode + ShotFrameOwner + ViewerRenderFrame (normal & export preview).
            let decoded = try await frames.frameWithTimestamp(at: frameTime.seconds, input: grade.input)
            #expect(decoded.time == frameTime)
            let previewOwner = ShotFrameOwner.sectionID(at: decoded.time, in: segments, mode: .point)
            #expect(previewOwner == expectedOwner)
            let previewImage = ViewerRenderFrame(
                source: decoded.image,
                grade: grade,
                time: decoded.time.seconds,
                bounds: bounds,
                zoom: 1,
                pan: .zero,
                usesLanczos: false,
                exportPlan: nil,
                pictureOwner: previewOwner
            ).image(using: engine)
            let exportPreviewImage = ViewerRenderFrame(
                source: decoded.image,
                grade: grade,
                time: decoded.time.seconds,
                bounds: bounds,
                zoom: 1,
                pan: .zero,
                usesLanczos: false,
                exportPlan: plan,
                pictureOwner: previewOwner
            ).image(using: engine)

            // 2. FrameCapture path.
            let captured = try await engine.captureVideoFrame(from: source, at: frameTime.seconds, with: grade)

            // 3. ProductionExport decoded frame at `index`.
            let exportedFrame = exportedFrames[index]
            #expect(abs(exportedFrame.pts.seconds - frameTime.seconds) < 0.002)

            // Verify 4-bit source frame identity barcode on the right half (catches any 1-frame drift!).
            let previewID = Self.readFrameBarcode(previewImage, width: width, height: height, context: engine.context)
            let captureID = Self.readFrameBarcode(captured.image, width: width, height: height, context: engine.context)
            let exportID = Self.readFrameBarcode(exportedFrame.image, width: width, height: height, context: engine.context)
            #expect(previewID == index)
            #expect(captureID == index)
            #expect(exportID == index)

            // Verify graded mid-grey patch parity on the left half across all pipelines.
            let previewRGB = Self.samplePatchRGB(previewImage, x: 12, y: 18, context: engine.context)
            let exportPreviewRGB = Self.samplePatchRGB(exportPreviewImage, x: 12, y: 18, context: engine.context)
            let captureRGB = Self.samplePatchRGB(captured.image, x: 12, y: 18, context: engine.context)
            let exportRGB = Self.samplePatchRGB(exportedFrame.image, x: 12, y: 18, context: engine.context)

            // Preview, export-preview, and FrameCapture share the exact same CI render path.
            #expect(Self.maxChannelDiff(previewRGB, captureRGB) <= 2)
            #expect(Self.maxChannelDiff(previewRGB, exportPreviewRGB) <= 2)
            // ProductionExport encodes to ProRes 422 YCbCr and decodes back to sRGB; keep tight tolerance.
            #expect(Self.maxChannelDiff(previewRGB, exportRGB) <= 10)

            // Confirm each side of the cut genuinely carries its shot's direction (Shot 1 dark+cool, Shot 2 bright+warm).
            if index < cutFrame {
                #expect(exportRGB.b > exportRGB.r + 12)
                #expect(exportRGB.g < 120)
            } else {
                #expect(exportRGB.r > exportRGB.b + 12)
                #expect(exportRGB.g > 145)
            }
        }
    }

    // MARK: - Helpers

    private static func decodeAllFrames(from url: URL) async throws -> [(pts: CMTime, image: CIImage)] {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("Exported file has no video track.")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        )
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? LuttyError.message("Could not read exported video.")
        }
        var results: [(CMTime, CIImage)] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            results.append((pts, CIImage(cvPixelBuffer: buffer)))
        }
        guard reader.status == .completed else {
            throw reader.error ?? LuttyError.message("Reading exported video did not complete.")
        }
        return results
    }

    /// Reads the 4-bit frame index encoded on the right half (`x >= width/2`) of the synthetic clip.
    /// Core Image's y-axis is bottom-up whereas CVPixelBuffer rows in `writeTestVideo` are top-down,
    /// so row 0 of the pixel buffer sits at `y = height - 1 - bufferY`.
    private static func readFrameBarcode(_ image: CIImage, width: Int, height: Int, context: CIContext) -> Int {
        var decoded = 0
        for bitRow in 0..<2 {
            let bufferY = bitRow * 18 + 9
            let ciY = Int(image.extent.minY) + (height - 1 - bufferY)
            for bitCol in 0..<2 {
                let ciX = Int(image.extent.minX) + (width / 2) + bitCol * 16 + 8
                let rgb = samplePatchRGB(image, x: ciX, y: ciY, context: context)
                let luma = (rgb.r + rgb.g + rgb.b) / 3
                if luma >= 128 {
                    decoded |= (1 << (bitRow * 2 + bitCol))
                }
            }
        }
        return decoded
    }

    private static func samplePatchRGB(_ image: CIImage, x: Int, y: Int, context: CIContext) -> (r: Int, g: Int, b: Int) {
        var pixel = [UInt8](repeating: 0, count: 4)
        let rect = CGRect(x: x, y: y, width: 1, height: 1)
        context.render(image, toBitmap: &pixel, rowBytes: 4, bounds: rect, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    private static func maxChannelDiff(_ lhs: (r: Int, g: Int, b: Int), _ rhs: (r: Int, g: Int, b: Int)) -> Int {
        max(abs(lhs.r - rhs.r), max(abs(lhs.g - rhs.g), abs(lhs.b - rhs.b)))
    }
}

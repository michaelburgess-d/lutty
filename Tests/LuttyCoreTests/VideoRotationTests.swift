import AVFoundation
import CoreImage
import Foundation
import LuttyTestSupport
import os
import Testing
@testable import LuttyCore

/// A track's rotation is written for pictures whose rows run down, and Core Image rows run up. Every reader must
/// show the picture AVFoundation shows, so each corner carries its own colour and no turn, flip or mirror can pass.
@Suite(.timeLimit(.minutes(1)))
struct VideoRotationTests {
    private enum Corner: Equatable { case red, green, blue, yellow, unknown }

    /// The displayed corners, read left to right and top to bottom.
    private struct Layout {
        let label: String
        let transform: CGAffineTransform
        let corners: [Corner]
    }

    private static let width = 64
    private static let height = 36

    /// The encoded picture is red, green over blue, yellow. Transforms are as a camera writes them.
    private static let rotations = [
        Layout(label: "0", transform: .identity, corners: [.red, .green, .blue, .yellow]),
        Layout(label: "90", transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 36, ty: 0),
               corners: [.blue, .red, .yellow, .green]),
        Layout(label: "180", transform: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 64, ty: 36),
               corners: [.yellow, .blue, .green, .red]),
        Layout(label: "270", transform: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 64),
               corners: [.green, .yellow, .red, .blue]),
    ]

    @Test(.fastTest) func geometryTurnsPicturesTheWayTheTrackAsks() {
        let engine = GradeEngine()
        let source = CGRect(x: 0, y: 0, width: Self.width, height: Self.height)
        func quadrant(_ color: CIColor, _ x: CGFloat, _ y: CGFloat) -> CIImage {
            CIImage(color: color).cropped(to: CGRect(x: x, y: y, width: 32, height: 18))
        }
        let picture = quadrant(CIColor(red: 0.9, green: 0.1, blue: 0.1), 0, 18)
            .composited(over: quadrant(CIColor(red: 0.1, green: 0.8, blue: 0.1), 32, 18))
            .composited(over: quadrant(CIColor(red: 0.1, green: 0.1, blue: 0.9), 0, 0))
            .composited(over: quadrant(CIColor(red: 0.8, green: 0.8, blue: 0.1), 32, 0))
        let layouts = Self.rotations + [
            // Lutty Record writes a turn without the offset that brings it back to the origin.
            Layout(label: "90 off the origin", transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0),
                   corners: [.blue, .red, .yellow, .green]),
            Layout(label: "mirrored", transform: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 64, ty: 0),
                   corners: [.green, .red, .yellow, .blue]),
            Layout(label: "90 mirrored", transform: CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0),
                   corners: [.red, .blue, .green, .yellow]),
        ]
        for layout in layouts {
            let geometry = VideoFrameGeometry(naturalSize: source.size, orientation: layout.transform)
            #expect(geometry.bounds == source.applying(layout.transform), "\(layout.label)")
            let placed = geometry.present(picture, cleanRect: source)
            #expect(placed.extent == geometry.bounds, "\(layout.label)")
            #expect(Self.corners(of: placed, engine: engine) == layout.corners, "\(layout.label)")
        }
    }

    @Test(.tags(.media), .mediaTest) func viewerFrameReadersAndExportsShowEveryRotationUpright() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyRotation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = GradeEngine()

        for layout in Self.rotations {
            let clip = directory.appending(path: "r\(layout.label).mov")
            try await writeTestVideo(to: clip, width: Self.width, height: Self.height, frameCount: 10,
                                     transform: layout.transform, colorForPixel: { _, x, y in Self.color(x, y) })

            // AVFoundation is the reference for what the rotation means.
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: clip))
            generator.appliesPreferredTrackTransform = true
            let reference = CIImage(cgImage: try await generator.image(at: .zero).image)
            #expect(Self.corners(of: reference, engine: engine) == layout.corners, "\(layout.label): reference")

            // The viewer: a decoded frame placed by the shared geometry and drawn by the viewer's recipe.
            let track = try #require(try await AVURLAsset(url: clip).loadTracks(withMediaType: .video).first)
            let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
            #expect(transform == layout.transform, "\(layout.label): the fixture lost its rotation")
            let geometry = VideoFrameGeometry(naturalSize: natural, orientation: transform)
            let timeline = try await VideoFrameTimeline.load(from: clip).frame(at: 0.1, input: .display).image
            #expect(timeline.extent == geometry.bounds)
            let viewer = ViewerRenderFrame(source: timeline, grade: Grade(), time: 0.1, bounds: geometry.bounds, zoom: 1,
                                           pan: .zero, usesLanczos: true, exportPlan: nil).image(using: engine)

            let extract = try await engine.videoFrame(from: clip, at: 0.1, input: .display).image
            let captured = try await engine.captureVideoFrame(from: clip, at: 0.1, with: Grade()).image

            let output = directory.appending(path: "export-\(layout.label).mov")
            try await ProductionExport.run(source: clip, grade: Grade(), destination: output, preset: "high-def-video",
                                           aspect: "keep", includeLocation: false, settings: [:])
            let exported = try await VideoFrameTimeline.load(from: output).frame(at: 0.1, input: .display).image
            let direct = directory.appending(path: "direct-\(layout.label).mp4")
            try await engine.exportVideo(from: clip, with: Grade(), to: direct, maximumDuration: 1)
            let directFrame = try await VideoFrameTimeline.load(from: direct).frame(at: 0.1, input: .display).image

            for (label, image) in [("viewer", viewer), ("frame extract", extract), ("capture", captured),
                                   ("export", exported), ("direct export", directFrame)] {
                #expect(image.extent.size == reference.extent.size, "\(layout.label): \(label)")
                #expect(Self.corners(of: image, engine: engine) == layout.corners, "\(layout.label): \(label)")
            }
        }
    }

    /// The backend sees the frames the depth map is made from, so no model is needed.
    @Test(.tags(.media), .mediaTest) func depthReadsAQuarterTurnUpright() async throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (clip, layout) = try await Self.writeQuarterTurn(in: directory)
        let backend = RecordingDepthBackend()
        _ = try await DepthStabilizer.stabilizeVideo(
            source: clip, grade: Grade(), scope: .clip, anchorSourceTime: nil, maximumSourceSeconds: 0.1,
            cache: AnalysisCache(directory: directory.appending(path: "cache")), depthEngine: DepthEngine(backend: backend)
        )
        let engine = GradeEngine()
        let frames = backend.frames
        #expect(frames.count >= 3)
        for frame in frames {
            #expect(frame.width == Self.height && frame.height == Self.width)
            #expect(Self.corners(of: CIImage(cgImage: frame), engine: engine) == layout.corners)
        }
    }

    @Test(.tags(.media), .mediaTest) func complexityProbeEncodesAQuarterTurnUpright() async throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (clip, layout) = try await Self.writeQuarterTurn(in: directory)
        let probe = directory.appending(path: "probe.mp4")
        _ = try #require(try await ContentComplexity.measure(AVURLAsset(url: clip), efficientCodec: false, output: probe),
                         "This Mac can't run the constant-quality probe")
        let frame = try await VideoFrameTimeline.load(from: probe).frame(at: 0, input: .display).image
        #expect(frame.extent.size == CGSize(width: Self.height, height: Self.width))
        #expect(Self.corners(of: frame, engine: GradeEngine()) == layout.corners)
    }

    /// A checked patch moves right across the encoded picture, which is down the displayed one.
    @Test(.tags(.media), .mediaTest) func brushTrackFollowsAQuarterTurnTheWayItIsShown() async throws {
        let directory = try Self.makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (clip, _) = try await Self.writeQuarterTurn(in: directory, patch: true)
        // The patch starts 14 pixels from the encoded left and 10 from its top: 10 from the displayed right, 14 down.
        let start = StyleMaskPoint(x: 26.0 / 36, y: 1 - 14.0 / 64)
        let track = try await BrushMotionTracker.trackBrush(
            strokes: [StyleBrushStroke(points: [start], radius: 0.12, hardness: 0.9)],
            anchorTime: 0, source: clip, timeline: TimelineEdits(), scope: .clip
        )
        let last = try #require(track.keyframes.last)
        #expect(last.sourceTime > 0.7 && last.visible)
        #expect(abs(last.tx) < 0.06 && abs(last.ty + 23.0 / 64) < 0.06, "moved by \(last.tx), \(last.ty)")
    }

    private static func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyRotation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// A 90 degree clip with its own colour in each corner and, if asked, a patch that moves a pixel each frame.
    private static func writeQuarterTurn(in directory: URL, patch: Bool = false) async throws -> (URL, Layout) {
        let layout = rotations[1]
        let clip = directory.appending(path: "r90.mov")
        try await writeTestVideo(to: clip, width: width, height: height, frameCount: 24,
                                 transform: layout.transform, colorForPixel: { frame, x, y in
            let column = x - 8 - frame
            let row = y - 4
            if patch, (0..<12).contains(column), (0..<12).contains(row) {
                return (column / 3 + row / 3).isMultiple(of: 2) ? (245, 245, 245) : (10, 10, 10)
            }
            return color(x, y)
        })
        return (clip, layout)
    }

    private static func color(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
        switch (x < 32, y < 18) {
        case (true, true): (230, 26, 26)
        case (false, true): (26, 204, 26)
        case (true, false): (26, 26, 230)
        case (false, false): (204, 204, 26)
        }
    }

    /// Keeps the frames it is given and returns a flat depth map.
    private final class RecordingDepthBackend: DepthInferenceBackend, @unchecked Sendable {
        let modelID = "test.recording-depth"
        private let seen = OSAllocatedUnfairLock<[CGImage]>(uncheckedState: [])

        var frames: [CGImage] { seen.withLockUnchecked { $0 } }

        func currentModelVersion() async -> String { "1" }

        func estimateDepth(_ image: CGImage) async throws -> DepthInferenceResult {
            seen.withLockUnchecked { $0.append(image) }
            return DepthInferenceResult(rawInverseDepth: [Float](repeating: 0.5, count: image.width * image.height),
                                        width: image.width, height: image.height, modelID: modelID)
        }
    }

    /// Names the colour at the middle of each quadrant, left to right and top to bottom.
    private static func corners(of image: CIImage, engine: GradeEngine) -> [Corner] {
        let extent = image.extent
        return [(0.25, 0.75), (0.75, 0.75), (0.25, 0.25), (0.75, 0.25)].map { x, y in
            var pixel = [UInt8](repeating: 0, count: 4)
            engine.context.render(image, toBitmap: &pixel, rowBytes: 4,
                                  bounds: CGRect(x: (extent.minX + extent.width * x).rounded(.down),
                                                 y: (extent.minY + extent.height * y).rounded(.down), width: 1, height: 1),
                                  format: .RGBA8, colorSpace: GradeEngine.sRGB)
            switch (pixel[0] > 128, pixel[1] > 128, pixel[2] > 128) {
            case (true, false, false): return .red
            case (false, true, false): return .green
            case (false, false, true): return .blue
            case (true, true, false): return .yellow
            default: return .unknown
            }
        }
    }
}

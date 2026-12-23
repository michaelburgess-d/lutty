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

            var pictures = [("viewer", viewer), ("frame extract", extract), ("capture", captured)]
            // An export draws the frames read above, so one turn shows that it writes them upright.
            if layout.label == "90" {
                let output = directory.appending(path: "export.mov"), direct = directory.appending(path: "direct.mp4")
                try await ProductionExport.run(source: clip, grade: Grade(), destination: output, preset: "high-def-video",
                                               aspect: "keep", includeLocation: false, settings: [:])
                try await engine.exportVideo(from: clip, with: Grade(), to: direct, maximumDuration: 1)
                for (label, file) in [("export", output), ("direct export", direct)] {
                    pictures.append((label, try await VideoFrameTimeline.load(from: file).frame(at: 0.1, input: .display).image))
                }
            }
            for (label, image) in pictures {
                #expect(image.extent.size == reference.extent.size, "\(layout.label): \(label)")
                #expect(Self.corners(of: image, engine: engine) == layout.corners, "\(layout.label): \(label)")
            }
        }
    }

    private static func color(_ x: Int, _ y: Int) -> (UInt8, UInt8, UInt8) {
        switch (x < 32, y < 18) {
        case (true, true): (230, 26, 26)
        case (false, true): (26, 204, 26)
        case (true, false): (26, 26, 230)
        case (false, false): (204, 204, 26)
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

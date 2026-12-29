#if os(macOS)
import AppKit
@preconcurrency import AVFoundation
import CoreImage
import LuttyFoundation
import SceneKit

extension GalleryExport {
    /// One camera rig for the transparent still and the first frame of the orbit.
    public static func render(model: URL, to output: URL, movie: Bool) async throws {
        guard model.isFileURL, model.pathExtension.lowercased() == "usdz",
              output.pathExtension.lowercased() == (movie ? "mov" : "png") else {
            throw LuttyError.message("Choose a local USDZ model and the appropriate .png or .mov destination.")
        }
        try await stage(to: output) { temp in
            let scene = try SCNScene(url: model, options: nil)
            let (center, radius) = scene.rootNode.boundingSphere
            let r = CGFloat(radius)
            guard r.isFinite, r > 0 else { throw LuttyError.message("The model has no usable bounds.") }
            let camera = SCNNode()
            camera.camera = SCNCamera()
            camera.camera?.fieldOfView = 45
            camera.camera?.zNear = Double(r) / 1000
            camera.camera?.zFar = Double(r) * 100
            scene.rootNode.addChildNode(camera)
            scene.background.contents = movie ? NSColor.black : NSColor.clear
            let renderer = SCNRenderer(device: nil, options: nil)
            renderer.autoenablesDefaultLighting = true
            renderer.scene = scene
            renderer.pointOfView = camera
            let side = movie ? 1080 : 2048
            let failure = LuttyError.message("Could not render the USDZ model.")
            func frame(_ angle: CGFloat) throws -> CGImage {
                var eye = center
                eye.x += sin(angle) * r * 3
                eye.y += r * 0.7
                eye.z += cos(angle) * r * 3
                camera.position = eye
                camera.look(at: center)
                let image = renderer.snapshot(atTime: 0, with: CGSize(width: side, height: side),
                                              antialiasingMode: .multisampling4X)
                guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      cg.width == side, cg.height == side else { throw failure }
                return cg
            }
            let file = temp.appending(path: movie ? "orbit.mov" : "still.png")
            if movie {
                try await orbit(to: file, side: side, frame: frame)
            } else {
                let bitmap = NSBitmapImageRep(cgImage: try frame(0))
                guard let png = bitmap.representation(using: .png, properties: [:]) else { throw failure }
                try png.write(to: file)
            }
            return file
        }
    }

    private static func orbit(to file: URL, side: Int, frame: (CGFloat) throws -> CGImage) async throws {
        let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: side, AVVideoHeightKey: side
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: side, kCVPixelBufferHeightKey as String: side,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ])
        let failure = LuttyError.message("Could not encode the turntable movie.")
        guard writer.canAdd(input) else { throw failure }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? failure }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw failure }
        let context = CIContext()
        let frames = 240
        for index in 0..<frames {
            try Task.checkCancellation()
            let deadline = ContinuousClock.now + .seconds(30)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else { throw writer.error ?? failure }
                try await Task.sleep(for: .milliseconds(5))
            }
            try autoreleasepool {
                var buffer: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                      let buffer else { throw failure }
                let image = try frame(2 * .pi * CGFloat(index) / CGFloat(frames))
                context.render(CIImage(cgImage: image), to: buffer)
                let time = CMTime(value: Int64(index), timescale: 30)
                guard adaptor.append(buffer, withPresentationTime: time) else { throw writer.error ?? failure }
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: 30))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? failure }
    }
}
#endif

import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore
@testable import LuttyUnify

struct UnifyReleaseWriterTests {
    @Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
    func stalledRenderRemovesItsStagingMovie() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "source.png")
        let context = try #require(CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let writer = try #require(CGImageDestinationCreateWithURL(source as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        try #require(CGImageDestinationFinalize(writer))
        var options = UnifyOptions(style: .slideshow)
        options.draft = true
        options.photoSeconds = 1
        let item = UnifyItem(url: source, kind: .photo, width: 64, height: 36)
        var plan = try Unify.plan(items: [item], options: options)
        plan.width = 64
        plan.height = 36
        let destination = folder.appending(path: "stall.mp4")
        do {
            _ = try await Unify.renderVerified(sources: [UnifySource(url: source)], plan: plan, options: options,
                                               to: destination, pump: UnifyWriterPump(timeout: .milliseconds(10),
                                                                                      permitsInput: false))
            Issue.record("The unready writer should time out")
        } catch {
            #expect(error.localizedDescription.contains("encoder stalled"))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [source.lastPathComponent])
    }
}

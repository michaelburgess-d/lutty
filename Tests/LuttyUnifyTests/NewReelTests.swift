import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import LuttyCore
import LuttyUnify

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct NewReelTests {
    private func item(_ name: String, _ width: Int, _ height: Int) -> UnifyItem {
        UnifyItem(url: URL(fileURLWithPath: "/media/\(name).jpg"), kind: .photo, width: width, height: height)
    }

    @Test func aNewReelTakesTheShapeOfMostOfItsMedia() {
        let upright = item("a", 1080, 1920), wide = item("b", 1920, 1080), square = item("c", 1000, 1000)
        #expect(UnifyPlan.canvasFollowing([upright]) == .portrait1080)
        #expect(UnifyPlan.canvasFollowing([upright, upright, wide]) == .portrait1080)
        #expect(UnifyPlan.canvasFollowing([wide, wide, upright]) == .landscape1080)
        #expect(UnifyPlan.canvasFollowing([wide, upright]) == nil)
        #expect(UnifyPlan.canvasFollowing([square]) == nil)
        #expect(UnifyPlan.canvasFollowing([]) == nil)
        #expect(UnifyPlan.canvasFollowing([item("unread", 0, 0)]) == nil)
    }

    @Test func onlyNewProjectsStartUpright() throws {
        #expect(UnifyCanvas.newProject == .portrait1080)
        #expect(UnifyCanvas.newProjectChoices == [.portrait1080, .square1080, .landscape1080])
        // A saved reel, workflow or CLI options file without a canvas still means 16:9.
        #expect(UnifyOptions().canvas == .landscape1080)
        #expect(try JSONDecoder().decode(UnifyOptions.self, from: Data("{}".utf8)).canvas == .landscape1080)
    }

    private func still(_ width: Int, _ height: Int, in folder: URL) throws -> UnifySource {
        let url = folder.appending(path: "\(UUID().uuidString).png")
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        let written = CGImageDestinationFinalize(destination)
        try #require(written)
        return UnifySource(url: url)
    }

    @Test func aReelMadeFromFilesTakesTheirShape() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "lutty-new-reel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let wide = try still(64, 36, in: folder), upright = try still(36, 64, in: folder)
        let missing = UnifySource(url: folder.appending(path: "missing.png"))

        var options = await UnifyOptions.newReel(of: [wide, missing])
        #expect(options.canvas == .landscape1080)
        options = await UnifyOptions.newReel(of: [upright, upright, wide])
        #expect(options.canvas == .portrait1080)
        // No majority and no media: the shape a new project starts with.
        options = await UnifyOptions.newReel(of: [upright, wide])
        #expect(options.canvas == .newProject)
        options = await UnifyOptions.newReel(of: [])
        #expect(options.canvas == .newProject)
        // A crop decides, as it does for the reel itself.
        var cropped = wide
        cropped.grade.cropRectangle = CGRect(x: 0.4, y: 0, width: 0.2, height: 1)
        options = await UnifyOptions.newReel(of: [cropped])
        #expect(options.canvas == .portrait1080)
    }

    @Test func idlePreviewsWaitForAQuietCoolMac() {
        let quiet = UnifyIdlePreview(isOn: true, reelIsVisible: true, lowPowerMode: false, thermalState: .nominal,
                                     isExporting: false)
        #expect(quiet.isAllowed)
        func with(_ change: (inout UnifyIdlePreview) -> Void) -> Bool {
            var next = quiet
            change(&next)
            return next.isAllowed
        }
        #expect(with { $0.thermalState = .fair })
        #expect(!with { $0.isOn = false })
        #expect(!with { $0.reelIsVisible = false })
        #expect(!with { $0.lowPowerMode = true })
        #expect(!with { $0.thermalState = .serious })
        #expect(!with { $0.thermalState = .critical })
        #expect(!with { $0.isExporting = true })
    }
}

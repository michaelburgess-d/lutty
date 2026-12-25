import CoreGraphics
import Foundation
@testable import LuttyCore
import LuttyTestSupport
import Testing

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct ClipCardPreviewTests {
    /// The title card preview must show the picture that the exported clip will have behind its title.
    @Test func cardPreviewShowsTheReplacedScreen() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "lutty-card-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let film = folder.appending(path: "film.mov"), screen = folder.appending(path: "screen.mov")
        try await writeTestVideo(to: film, frameCount: 60, colorForFrame: { _ in (220, 20, 20) })
        try await writeTestVideo(to: screen, frameCount: 45, colorForFrame: { _ in (20, 20, 220) })

        let clip = SequenceClip(start: 0.5, end: 2, title: "A")
        let sequence = ClipSequence(path: film.path, titleCard: true, clips: [clip])
        var grade = Grade()
        let options = ClipExportOptions(preset: "original")

        /// Red, green and blue in the corner, clear of the title.
        func corner(_ grade: Grade) async throws -> [UInt8] {
            let previews = try await ClipExport.cardPreviews(sequence, clip: clip.id, grade: grade, options: options)
            let image = try #require(previews.first).image
            var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
            try pixels.withUnsafeMutableBytes { bytes in
                let context = try #require(CGContext(
                    data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                    bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ))
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return Array(pixels[0..<3])
        }

        let plain = try await corner(grade)
        #expect(plain[0] > 150 && plain[2] < 80, "\(plain)")
        grade.pictureReplacements = [PictureReplacement(start: 0.5, end: 2, sourcePath: screen.path)]
        let replaced = try await corner(grade)
        #expect(replaced[2] > 150 && replaced[0] < 80, "\(replaced)")
    }
}

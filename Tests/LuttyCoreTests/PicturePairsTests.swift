import CoreGraphics
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.timeLimit(.minutes(1)), .fastTest)
struct PicturePairsTests {
    /// Lost work if this goes wrong: a file that vanishes from the project's lists, or a mark that comes back or is replaced.
    @Test func cameraStarsBecomePicksOnceAndRAWWithJPEGIsOnePicture() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-pairs") { folder in
            func write(_ name: String, stars: Int?, at time: String) throws -> URL {
                let url = folder.appending(path: name)
                let type = name.hasSuffix("ARW") ? "public.tiff" : "public.jpeg"
                let context = try #require(CGContext(data: nil, width: 8, height: 6, bitsPerComponent: 8, bytesPerRow: 0,
                                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                let image = try #require(context.makeImage())
                let output = try #require(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil))
                let tags = CGImageMetadataCreateMutable()
                if let stars { #expect(CGImageMetadataSetValueWithPath(tags, nil, "xmp:Rating" as CFString, "\(stars)" as CFString)) }
                let exif = [kCGImagePropertyExifDateTimeOriginal: "2026:05:02 \(time)", kCGImagePropertyExifSubsecTimeOriginal: "25"]
                CGImageDestinationAddImageAndMetadata(output, image, tags, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
                #expect(CGImageDestinationFinalize(output))
                return url
            }
            // Sony writes the rating to both files, but only one of them may have it.
            let raw = try write("DSC1.ARW", stars: nil, at: "10:00:00"), jpeg = try write("DSC1.JPG", stars: 5, at: "10:00:01")
            let three = try write("DSC2.ARW", stars: 3, at: "10:00:05"), alone = try write("DSC3.JPG", stars: 5, at: "10:00:06")
            // Another camera's picture that happens to have the same name.
            let other = try write("dsc2.jpg", stars: nil, at: "17:30:00")
            let files = [raw, jpeg, three, other, alone]
            var facts = CameraFactsReader.read(files)
            #expect(files.map { facts[$0]?.stars } == [0, 5, 3, 0, 5])
            let first = try #require(facts[raw]?.captured), second = try #require(facts[jpeg]?.captured)
            #expect(second - first == 1)

            func pairs(edited: Set<URL> = []) -> PicturePairs { PicturePairs(files, facts: { facts[$0] }, isEdited: edited.contains) }
            #expect(pairs().pictures(files) == [raw, three, other, alone])
            #expect(pairs().shown(jpeg) == raw && pairs().covering([raw]) == [raw, jpeg])
            // A JPEG with edits of its own stays in view.
            #expect(pairs(edited: [jpeg]).pictures(files) == files)

            // Five stars are a pick for both files, once. Marks the person made stay, and so does a mark they cleared.
            func seeded(_ new: Set<URL>, _ marks: [URL: MediaMark] = [:]) -> [URL: MediaMark] {
                pairs().marks(for: new, facts: { facts[$0] }, mark: { marks[$0] ?? .unmarked })
            }
            #expect(seeded(Set(files)) == [raw: .pick, jpeg: .pick, alone: .pick])
            #expect(seeded(Set(files), [alone: .reject]) == [raw: .pick, jpeg: .pick])
            #expect(seeded([raw]).isEmpty)
            #expect(seeded([jpeg], [raw: .reject]) == [jpeg: .reject])

            // Show Both Files.
            facts[jpeg]?.showsBoth = true
            #expect(pairs().pictures(files) == files && pairs().mate(of: raw) == nil && pairs().companion(of: raw) == jpeg)
        }
    }
}

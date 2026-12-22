import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct PostNotesTests {
    @Test func sidecarFormattingEmptySkipCarouselAndCollisionSafety() throws {
        // Formatting variants
        #expect(PostNotes().sidecarText() == nil)
        #expect(PostNotes(caption: "   \n  ", altText: "  ").sidecarText() == nil)
        #expect(PostNotes(caption: "Golden hour").sidecarText() == "Golden hour\n")
        #expect(PostNotes(altText: "Portrait in warm light").sidecarText() == "Alt text: Portrait in warm light\n")
        #expect(
            PostNotes(caption: "Golden hour", altText: "Portrait in warm light").sidecarText()
                == "Golden hour\n\nAlt text: Portrait in warm light\n"
        )

        // Carousel combined sidecar
        let carouselText = PostNotes.carouselSidecarText(
            caption: "Weekend set #film",
            slideAltTexts: [(1, "First frame"), (2, ""), (3, "Third frame")]
        )
        #expect(carouselText == "Weekend set #film\n\nSlide 1: First frame\nSlide 3: Third frame\n")
        #expect(PostNotes.carouselSidecarText(caption: "  ", slideAltTexts: [(1, "  ")]) == nil)

        // Disk writes: empty writes nothing; non-empty writes collision-safe .txt
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-post-notes") { dir in
            let mediaDest = dir.appending(path: "IMG_0001__instagram-feed.jpg")
            let emptyWrite = try PostNotes.writeSidecar(PostNotes(), beside: mediaDest)
            #expect(emptyWrite == nil)
            #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "IMG_0001__instagram-feed.txt").path))

            let firstNotes = PostNotes(caption: "First caption", altText: "First alt")
            let firstSidecar = try #require(try PostNotes.writeSidecar(firstNotes, beside: mediaDest))
            #expect(firstSidecar.lastPathComponent == "IMG_0001__instagram-feed.txt")
            #expect(try String(contentsOf: firstSidecar, encoding: .utf8) == "First caption\n\nAlt text: First alt\n")

            // Second write beside the same stem allocates a collision-safe numbered filename
            let secondNotes = PostNotes(caption: "Second caption")
            let secondSidecar = try #require(try PostNotes.writeSidecar(secondNotes, beside: mediaDest))
            #expect(secondSidecar != firstSidecar)
            #expect(secondSidecar.pathExtension == "txt")
            #expect(try String(contentsOf: secondSidecar, encoding: .utf8) == "Second caption\n")

            // Direct .txt path collision handling in writeSidecar(text:beside:)
            let directTxt = dir.appending(path: "caption.txt")
            let directFirst = try #require(try PostNotes.writeSidecar(text: "Slide caption 1\n", beside: directTxt))
            #expect(directFirst == directTxt)
            let directSecond = try #require(try PostNotes.writeSidecar(text: "Slide caption 2\n", beside: directTxt))
            #expect(directSecond != directFirst)
            #expect(directSecond.pathExtension == "txt")
            #expect(try String(contentsOf: directFirst, encoding: .utf8) == "Slide caption 1\n")
            #expect(try String(contentsOf: directSecond, encoding: .utf8) == "Slide caption 2\n")
        }
    }

    @Test func privacyRedactionInLogsAndDescriptions() {
        let secretCaption = "PRIVATE_CAPTION_TOKEN_98765"
        let secretAlt = "PRIVATE_ALTTEXT_TOKEN_54321"
        let notes = PostNotes(caption: secretCaption, altText: secretAlt)

        let described = String(describing: notes)
        let reflected = String(reflecting: notes)
        #expect(!described.contains(secretCaption))
        #expect(!described.contains(secretAlt))
        #expect(!reflected.contains(secretCaption))
        #expect(!reflected.contains(secretAlt))
        #expect(described.contains("\(secretCaption.count)"))
        #expect(described.contains("\(secretAlt.count)"))
    }
}

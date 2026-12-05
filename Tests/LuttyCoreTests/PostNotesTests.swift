import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct PostNotesTests {
    @Test func captionMetricsGraphemeCountsFoldHashtagsAndAltText() {
        // Multi-scalar emoji counts as 1 grapheme cluster
        let familyEmoji = "👨‍👩‍👧‍👦"
        let flagEmoji = "🇯🇵"
        let notes = PostNotes(caption: "Hello \(familyEmoji)\(flagEmoji)", altText: "Sunset over Tokyo")
        #expect(notes.metrics.characterCount == 8)
        #expect(notes.metrics.remainingCharacters == InstagramCaptionMetrics.captionLimit - 8)
        #expect(!notes.metrics.exceedsCaptionLimit)
        #expect(!notes.metrics.foldsBeforeEnd)

        // Fold triggers on > 125 chars OR newline in first 125 chars
        let longLine = PostNotes(caption: String(repeating: "a", count: 126))
        #expect(longLine.metrics.foldsBeforeEnd)
        let exact125 = PostNotes(caption: String(repeating: "a", count: 125))
        #expect(!exact125.metrics.foldsBeforeEnd)
        let earlyNewline = PostNotes(caption: "Hook line\nSecond line")
        #expect(earlyNewline.metrics.foldsBeforeEnd)

        // Caption limit > 2200
        let overLimit = PostNotes(caption: String(repeating: "x", count: 2201))
        #expect(overLimit.metrics.exceedsCaptionLimit)
        #expect(overLimit.metrics.remainingCharacters == -1)

        // Unicode hashtag extraction & thresholds (> 5 recommended, > 30 hard)
        let tagSample = "Start #café (#東京_2026) not#joined #solo! # #123 #a #b #c"
        let tagNotes = PostNotes(caption: tagSample)
        // Valid tags: #café, #東京_2026, #solo, #123, #a, #b, #c => 7
        #expect(tagNotes.metrics.hashtagCount == 7)
        #expect(tagNotes.metrics.exceedsRecommendedHashtags)
        #expect(!tagNotes.metrics.exceedsHashtagGuidance)

        let thirtyOneTags = (1...31).map { "#tag\($0)" }.joined(separator: " ")
        let hardTagNotes = PostNotes(caption: thirtyOneTags)
        #expect(hardTagNotes.metrics.hashtagCount == 31)
        #expect(hardTagNotes.metrics.exceedsHashtagGuidance)

        // Double-hash and emoji-preceded hashtags (#14)
        #expect(InstagramCaptionMetrics.countHashtags(in: "#foo##bar") == 1)
        #expect(InstagramCaptionMetrics.countHashtags(in: "🌅#sunset") == 1)
        #expect(InstagramCaptionMetrics.countHashtags(in: "🌅#sunset #foo##bar") == 2)

        // Alt text limits (100 recommended, 1000 hard)
        let alt100 = PostNotes(altText: String(repeating: "a", count: 100))
        #expect(!alt100.metrics.exceedsRecommendedAltText)
        let alt101 = PostNotes(altText: String(repeating: "a", count: 101))
        #expect(alt101.metrics.exceedsRecommendedAltText)
        #expect(!alt101.metrics.exceedsAltTextLimit)
        let alt1001 = PostNotes(altText: String(repeating: "a", count: 1001))
        #expect(alt1001.metrics.exceedsAltTextLimit)
    }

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
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-post-notes-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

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

    @Test func jsonRoundTripAndWhitespaceOnlyUndoRedo() throws {
        // JSON round-trip preserves unicode, newlines, and leading/trailing spaces
        let original = PostNotes(caption: "  Leading line\n🌅#sunset  ", altText: "  Alt detail  ")
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(PostNotes.self, from: encoded)
        #expect(decoded == original)

        // Minimal/empty JSON defaults missing keys to empty strings
        let partial = try JSONDecoder().decode(PostNotes.self, from: Data(#"{"caption":"Only caption"}"#.utf8))
        #expect(partial == PostNotes(caption: "Only caption", altText: ""))
        let empty = try JSONDecoder().decode(PostNotes.self, from: Data("{}".utf8))
        #expect(empty == PostNotes())

        // Whitespace-only edits record, undo, and redo cleanly without wedging EditHistory
        let photoURL = URL(fileURLWithPath: "/tmp/whitespace-notes.jpg")
        let ws = PostNotes(caption: "   \n")
        #expect(ws.isEmpty)
        #expect(ws.sidecarText() == nil)
        #expect(!ws.caption.isEmpty)

        var history = EditHistory()
        var stored: [URL: PostNotes] = [:]
        let c1 = EditHistoryNoteChange(media: photoURL, before: PostNotes(), after: ws)
        let recorded = history.record([c1], label: "Edit Post Notes", scope: .media)
        #expect(recorded)
        stored[photoURL] = ws

        let undoRaw = history.perform(
            .undo,
            current: { _ in nil },
            currentMark: { _ in .unmarked },
            currentNotes: { stored[$0] ?? PostNotes() }
        )
        let undo = try #require(undoRaw)
        #expect(undo.notes[photoURL] == PostNotes())
        stored.removeValue(forKey: photoURL)

        let redoRaw = history.perform(
            .redo,
            current: { _ in nil },
            currentMark: { _ in .unmarked },
            currentNotes: { stored[$0] ?? PostNotes() }
        )
        let redo = try #require(redoRaw)
        #expect(redo.notes[photoURL] == ws)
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

    @Test func editHistoryNoteUndoRedoCoalescingAndResetEditsPreservation() throws {
        let photoURL = URL(fileURLWithPath: "/tmp/post-notes-photo.jpg")
        var history = EditHistory()
        let start = ContinuousClock.now

        // Coalescing two rapid typing updates collapses into one history entry
        let n0 = PostNotes()
        let n1 = PostNotes(caption: "Hello")
        let n2 = PostNotes(caption: "Hello world", altText: "Portrait")
        let c1 = EditHistoryNoteChange(media: photoURL, before: n0, after: n1)
        let c2 = EditHistoryNoteChange(media: photoURL, before: n1, after: n2)
        let rec1 = history.record([c1], label: "Edit Post Notes", scope: .media, coalescingKey: "postNotes.caption:\(photoURL.path)", at: start)
        let rec2 = history.record([c2], label: "Edit Post Notes", scope: .media, coalescingKey: "postNotes.caption:\(photoURL.path)", at: start.advanced(by: .milliseconds(120)))
        #expect(rec1 && rec2)
        #expect(history.entries.count == 1)

        // Independent visual Reset Edits does NOT touch or conflict with PostNotes
        var grades: [URL: Grade] = [photoURL: Grade()]
        var notesMap: [URL: PostNotes] = [photoURL: n2]
        var graded = Grade()
        graded.picture.exposure = 0.5
        let recExp = history.record([EditHistoryChange(media: photoURL, before: Grade(), after: graded)], label: "Exposure", scope: .styles)
        #expect(recExp)
        grades[photoURL] = graded
        let recReset = history.record([EditHistoryChange(media: photoURL, before: graded, after: Grade())], label: "Reset Edits", scope: .media)
        #expect(recReset)
        grades[photoURL] = Grade()

        // Notes remain intact after visual reset and can be undone independently
        #expect(notesMap[photoURL] == n2)
        let noteEntryID = try #require(history.entries.first?.id)
        let noteUndoRaw = history.perform(
            .undo,
            through: noteEntryID,
            current: { grades[$0] },
            currentMark: { _ in .unmarked },
            currentNotes: { notesMap[$0] }
        )
        let noteUndo = try #require(noteUndoRaw)
        #expect(noteUndo.notes[photoURL] == n0)
        notesMap[photoURL] = noteUndo.notes[photoURL]
        if let g = noteUndo.grades[photoURL] { grades[photoURL] = g }

        // Redo back through the coalesced note edit restores the final note text
        let redoID = try #require(history.choices(.redo).last?.id)
        let noteRedoRaw = history.perform(
            .redo,
            through: redoID,
            current: { grades[$0] },
            currentMark: { _ in .unmarked },
            currentNotes: { notesMap[$0] }
        )
        let noteRedo = try #require(noteRedoRaw)
        #expect(noteRedo.notes[photoURL] == n2)
    }
}

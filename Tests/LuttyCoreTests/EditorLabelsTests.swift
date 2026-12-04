import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EditorLabelsTests {
    @Test func duplicateNamesAreNumberedInOrder() {
        #expect(EditorLabels.numbered(["Name", "Logo", "name ", "Name"]) == ["Name 1", "Logo", "name  2", "Name 3"])
        #expect(EditorLabels.numbered(["Title", "Caption"]) == ["Title", "Caption"])
        #expect(EditorLabels.numbered([]) == [])
        // Every label in a list with repeats is unique.
        let labels = EditorLabels.numbered(["A", "A", "B", "A"])
        #expect(Set(labels).count == labels.count)
    }

    @Test func similarMediaNamesGetDistinctOrigins() {
        let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
        let example = URL(filePath: "/Applications/Lutty.app/Contents/Resources/Examples/Lavender-Stereo-Demo.mov")
        let opened = URL(filePath: "/Users/someone/Movies/Lavender-Stereo-Demo.mov")
        let other = URL(filePath: "/Volumes/Card/Lavender-Stereo-Demo.mov")
        let origins = [
            EditorLabels.mediaOrigin(example, isExample: true, home: home),
            EditorLabels.mediaOrigin(opened, isExample: false, home: home),
            EditorLabels.mediaOrigin(other, isExample: false, home: home),
        ]
        #expect(origins == [
            "Lavender-Stereo-Demo.mov · Lutty example",
            "Lavender-Stereo-Demo.mov · ~/Movies",
            "Lavender-Stereo-Demo.mov · /Volumes/Card",
        ])
        #expect(Set(origins).count == origins.count)
        #expect(EditorLabels.mediaOrigin(URL(filePath: "/Users/someone/a.jpg"), isExample: false, home: home) == "a.jpg · ~")
        // A sibling folder whose name starts with the home folder's name is not shortened.
        #expect(EditorLabels.mediaOrigin(URL(filePath: "/Users/someone2/a.jpg"), isExample: false, home: home)
            == "a.jpg · /Users/someone2")
    }

    @Test func repeatedTitlesIgnoreCase() {
        #expect(EditorLabels.repeatedTitles(["Cool", "Warm", "cool", "Mono", "WARM"]) == ["cool", "warm"])
        #expect(EditorLabels.repeatedTitles(["Cool", "Warm"]).isEmpty)
    }

    @Test func reviewBlockerExplainsEachDisabledState() {
        func blocker(credential: Bool = true, working: Bool = false, model: Bool = true, prompt: String = "A fox",
                     references: Int = 0, limit: Int? = 2, cleanup: Bool = false) -> GenerationReviewBlocker? {
            GenerationReviewBlocker.first(hasCredential: credential, working: working, hasModel: model, prompt: prompt,
                                          referenceCount: references, referenceLimit: limit, cleanup: cleanup)
        }
        #expect(blocker() == nil)
        #expect(blocker(credential: false, model: false, prompt: "") == .disconnected)
        #expect(blocker(working: true) == .busy)
        #expect(blocker(model: false) == .noModel)
        #expect(blocker(prompt: "  \n") == .noPrompt)
        #expect(blocker(references: 3) == .tooManyReferences(limit: 2))
        #expect(blocker(references: 0, cleanup: true) == .needsOneSource)
        #expect(blocker(references: 1, cleanup: true) == nil)
        #expect(blocker(model: false, limit: nil) == .noModel)

        #expect(GenerationReviewBlocker.noModel.message(output: "SVG", cleanup: false) == "Choose a model in the SVG row.")
        #expect(GenerationReviewBlocker.noModel.message(output: "Video", cleanup: true) == "Choose an editing model.")
        #expect(GenerationReviewBlocker.disconnected.message(output: "Image", cleanup: false).contains("OpenRouter"))
    }
}

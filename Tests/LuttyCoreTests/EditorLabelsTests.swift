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
        #expect(GenerationReviewBlocker.noModel.message(output: "Video", cleanup: true) == "Choose a Cloud Edit model.")
        #expect(GenerationReviewBlocker.needsOneSource.message(output: "Image", cleanup: true).contains("Cloud Edit"))
        #expect(GenerationReviewBlocker.disconnected.message(output: "Image", cleanup: false).contains("OpenRouter"))
    }

    @Test func reviewSheetDestinationKeepsTheFolderNameReadable() {
        let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
        let deep = URL(filePath: "/Users/someone/Pictures/Client Work/2026/December Shoot/generated",
                       directoryHint: .isDirectory)
        let destination = EditorLabels.outputDestination(deep, home: home)
        #expect(destination.folder == "generated")
        #expect(destination.location == "in ~/Pictures/Client Work/2026/December Shoot")
        let volume = EditorLabels.outputDestination(URL(filePath: "/Volumes/Card/out", directoryHint: .isDirectory),
                                                    home: home)
        #expect(volume.folder == "out" && volume.location == "in /Volumes/Card")
        #expect(EditorLabels.outputDestination(URL(filePath: "/Users/someone/out"), home: home).location == "in ~")
    }

    @Test func useSelectedMediaSaysWhyItIsUnavailable() {
        func reason(_ name: String?, still: Bool, count: Int = 0, limit: Int = 2) -> String? {
            EditorLabels.selectedReferenceBlocker(selection: name, isStill: still, count: count, limit: limit,
                                                  output: "Video")
        }
        #expect(reason("bright.png", still: true) == nil)
        #expect(reason("clip.mp4", still: false) == "clip.mp4 is a video. Video references are photos; select one to add it.")
        #expect(reason(nil, still: false) == "Select a photo in the tray to add it.")
        // A full strip wins over the selection, since adding any file would exceed the limit.
        #expect(reason("clip.mp4", still: false, count: 2) == "This model takes up to 2 reference files.")
        #expect(reason("bright.png", still: true, count: 1, limit: 1) == "This model takes up to 1 reference file.")
        #expect(reason("bright.png", still: true, limit: 0) == "This model takes no reference files.")
    }
}

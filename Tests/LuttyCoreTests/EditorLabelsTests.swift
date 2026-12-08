import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EditorLabelsTests {
    @Test func duplicateNamesAreNumberedAndRepeatedTitlesIgnoreCase() {
        #expect(EditorLabels.numbered(["Name", "Logo", "name ", "Name"]) == ["Name 1", "Logo", "name  2", "Name 3"])
        #expect(EditorLabels.numbered(["Title", "Caption"]) == ["Title", "Caption"])
        #expect(EditorLabels.numbered([]) == [])
        let labels = EditorLabels.numbered(["A", "A", "B", "A"])
        #expect(Set(labels).count == labels.count)

        #expect(EditorLabels.repeatedTitles(["Cool", "Warm", "cool", "Mono", "WARM"]) == ["cool", "warm"])
        #expect(EditorLabels.repeatedTitles(["Cool", "Warm"]).isEmpty)
    }

    @Test func mediaOriginAndOutputDestinationShortenHomeWithoutMatchingSiblingPrefix() {
        let home = URL(filePath: "/Users/someone", directoryHint: .isDirectory)
        let example = URL(filePath: "/Applications/Lutty.app/Contents/Resources/Examples/Lavender-Stereo-Demo.mov")
        let opened = URL(filePath: "/Users/someone/Movies/Lavender-Stereo-Demo.mov")
        let other = URL(filePath: "/Volumes/Card/Lavender-Stereo-Demo.mov")
        let origins = [
            EditorLabels.mediaOrigin(example, isExample: true, home: home),
            EditorLabels.mediaOrigin(opened, isExample: false, home: home),
            EditorLabels.mediaOrigin(other, isExample: false, home: home),
        ]
        #expect(Set(origins).count == origins.count)
        #expect(origins[1] == "Lavender-Stereo-Demo.mov · ~/Movies")
        #expect(origins[2] == "Lavender-Stereo-Demo.mov · /Volumes/Card")
        #expect(EditorLabels.mediaOrigin(URL(filePath: "/Users/someone/a.jpg"), isExample: false, home: home) == "a.jpg · ~")
        // A sibling folder whose name starts with the home folder's name is not shortened.
        #expect(EditorLabels.mediaOrigin(URL(filePath: "/Users/someone2/a.jpg"), isExample: false, home: home)
            == "a.jpg · /Users/someone2")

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

    @Test func reviewAndSelectedReferenceBlockersEnforcePrecedenceAndPluralisation() {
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

        #expect(GenerationReviewBlocker.noModel.message(output: "SVG", cleanup: false).contains("SVG"))
        #expect(GenerationReviewBlocker.noModel.message(output: "Video", cleanup: true).contains("Cloud Edit"))
        #expect(GenerationReviewBlocker.needsOneSource.message(output: "Image", cleanup: true).contains("Cloud Edit"))
        #expect(GenerationReviewBlocker.disconnected.message(output: "Image", cleanup: false).contains("OpenRouter"))

        func reason(_ name: String?, still: Bool, count: Int = 0, limit: Int = 2) -> String? {
            EditorLabels.selectedReferenceBlocker(selection: name, isStill: still, count: count, limit: limit,
                                                  output: "Video")
        }
        #expect(reason("bright.png", still: true) == nil)
        #expect(reason("clip.mp4", still: false)?.contains("clip.mp4") == true)
        #expect(reason(nil, still: false) != nil)
        // A full strip wins over an incompatible video selection, with singular/plural/zero grammar.
        let twoLimit = reason("clip.mp4", still: false, count: 2, limit: 2) ?? ""
        #expect(twoLimit.contains("2") && twoLimit.contains("files") && !twoLimit.contains("clip.mp4"))
        let oneLimit = reason("bright.png", still: true, count: 1, limit: 1) ?? ""
        #expect(oneLimit.contains("1") && oneLimit.contains("file") && !oneLimit.contains("files"))
        let zeroLimit = reason("bright.png", still: true, limit: 0) ?? ""
        #expect(zeroLimit.localizedCaseInsensitiveContains("no reference"))
    }
}

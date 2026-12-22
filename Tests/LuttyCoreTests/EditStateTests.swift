import CoreGraphics
import Foundation
import LuttyCore
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EditStateTests {
    private let photo = URL(fileURLWithPath: "/media/photo.jpg")
    private let clip = URL(fileURLWithPath: "/media/clip.mov")

    private func untouched(_ input: InputProfile = .display, auto: AutoMode = .folderDefault,
                           source: URL? = nil) -> EditState.SourceDefault {
        EditState.SourceDefault(input: input, autoMode: auto, source: source ?? photo)
    }

    // MARK: - An untouched file

    @Test func anUntouchedFileHasNoEditsWhateverItsDefaults() {
        for auto in AutoMode.allCases {
            for input in [InputProfile.display, .slog3Cine] {
                var grade = Grade()
                grade.input = input
                grade.autoMode = auto
                let expected = untouched(input, auto: auto, source: clip)
                #expect(!EditState.isEdited(grade, default: expected), "\(input) \(auto)")
                #expect(!EditState.hasSourceEdits(grade, default: expected), "\(input) \(auto)")
            }
        }
        #expect(!EditState.hasCropOrFramingEdits(Grade()))
    }

    @Test func aMeasuredCorrectionTheDefaultAskedForIsNotAnEdit() {
        // The analysis result arrives by itself after opening a log clip, so it can't mark the file as edited.
        #expect(untouched(.slog3Cine, source: clip).matches(.auto, input: .slog3Cine))
        #expect(!untouched(.slog3Cine, source: clip).matches(.off, input: .slog3Cine))
    }

    @Test func offOnAnOrdinaryPhotoStillMeansUntouched() {
        // Older versions of Revert Edits stored Off. Folder Default does the same thing on these files.
        var grade = Grade()
        grade.autoMode = .off
        #expect(!EditState.isEdited(grade, default: untouched()))
        // With a folder that normalises, Off is a real choice.
        #expect(EditState.isEdited(grade, default: untouched(auto: .auto)))
        // Without knowing the file, only the exact default counts as untouched.
        #expect(EditState.hasSourceEdits(grade, default: EditState.SourceDefault()))
    }

    // MARK: - What counts

    @Test func everyKindOfEditCounts() throws {
        let stroke = try RetouchOperation.spot(.init(center: CGPoint(x: 0.5, y: 0.5), radius: 0.02,
                                                 sourceOffset: CGPoint(x: 0.1, y: 0)))
        let edits: [(String, (inout Grade) -> Void)] = [
            ("brushed retouch", { $0.retouchOperations = [stroke] }),
            ("adjustment", { $0.picture.exposure = 0.1 }),
            ("straighten", { $0.geometry.straighten = 1 }),
            ("lens", { $0.geometry.rawLensCorrection = false }),
            ("input", { $0.input = .slog3Cine }),
            ("base contrast", { $0.rendering = .punchy }),
            ("missing style", { $0.unresolvedCreativeStyle = "gone.cube" }),
            ("missing technical style", { $0.unresolvedTechnicalStyle = "gone.cube" }),
            ("video effect", { $0.videoFX = [VideoFXSpan(kind: .lightLeak)] }),
            ("text", { $0.textOverlays = [TextOverlay(kind: .title)] }),
            ("sound", { $0.audio.muted = true }),
        ]
        for (name, apply) in edits {
            var grade = Grade()
            apply(&grade)
            #expect(EditState.isEdited(grade, default: untouched()), "\(name)")
        }
    }

    // MARK: - Resets restore the default

    @Test func resettingTheSourceRestoresTheFilesDefaultAndKeepsOtherEdits() {
        let expected = untouched(.slog3Cine, auto: .color, source: clip)
        var grade = Grade()
        grade.input = .display
        grade.rendering = .punchy
        grade.autoMode = .off
        grade.unresolvedTechnicalStyle = "gone.cube"
        grade.picture.exposure = 0.4
        let reset = EditState.resettingSource(grade, to: expected)
        #expect(reset.input == .slog3Cine)
        #expect(reset.autoMode == .color)
        #expect(reset.picture.exposure == 0.4)
        #expect(!EditState.hasSourceEdits(reset, default: expected))
        #expect(EditState.isEdited(reset, default: expected))
    }

    @Test func resettingCropClearsEverythingItsMarkerCounts() {
        var grade = Grade()
        grade.crop = .portrait
        grade.cropRectangle = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        grade.cropVariants = ["1:1": CGRect(x: 0, y: 0, width: 0.5, height: 0.5)]
        grade.geometry.straighten = 2
        grade.geometry.distortion = 0.2
        grade.geometry.turn(clockwise: true)
        grade.geometry.flip(horizontal: true)
        let reset = EditState.resettingCropAndFraming(grade)
        #expect(!EditState.hasCropOrFramingEdits(reset))
        #expect(reset.geometry.distortion == 0.2)
        #expect(reset.cropVariants == grade.cropVariants)
    }

    @Test func eachFramingChangeAloneOffersTheReset() {
        let changes: [(inout Grade) -> Void] = [
            { $0.crop = .square }, { $0.geometry.quarterTurns = 1 }, { $0.geometry.flipVertical = true },
            { $0.geometry.straighten = -0.5 }, { $0.customCropRatio = 1.6 },
        ]
        for change in changes {
            var grade = Grade()
            change(&grade)
            #expect(EditState.hasCropOrFramingEdits(grade))
            #expect(!EditState.hasCropOrFramingEdits(EditState.resettingCropAndFraming(grade)))
        }
        // Perspective belongs to its own section.
        var perspective = Grade()
        perspective.geometry.vertical = 4
        #expect(!EditState.hasCropOrFramingEdits(perspective))
    }

    @Test func undoingATurnCarriesThePerspectiveBackWithIt() {
        var original = PictureGeometry()
        original.vertical = 5
        original.horizontal = -3
        var grade = Grade()
        grade.geometry = original
        grade.geometry.turn(clockwise: true)
        grade.geometry.flip(horizontal: false)
        grade.geometry.turn(clockwise: true)
        #expect(EditState.resettingCropAndFraming(grade).geometry.normalized == original.normalized)
    }

    // MARK: - The summary agrees

    @Test func theSummaryAndTheEditedMarkAgreeOnALogClip() {
        var grade = Grade()
        grade.input = .slog3Cine
        let expected = untouched(.slog3Cine, source: clip)
        #expect(!EditSummaryGenerator.isEdited(EditSummaryInput(grade: grade, sourceDefault: expected)))
        grade.input = .display
        #expect(EditSummaryGenerator.isEdited(EditSummaryInput(grade: grade, sourceDefault: expected)))
    }
}

import CoreGraphics
import Foundation
import LuttyCore
import LuttyTestSupport
import Testing

/// What counts as an edit, and what each reset clears.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EditStateTests {
    private let photo = URL(fileURLWithPath: "/media/photo.jpg")
    private let clip = URL(fileURLWithPath: "/media/clip.mov")

    private func untouched(_ input: InputProfile = .display, auto: AutoMode = .folderDefault,
                           source: URL? = nil) -> EditState.SourceDefault {
        EditState.SourceDefault(input: input, autoMode: auto, source: source ?? photo)
    }

    // MARK: - The edited mark

    @Test func everyKindOfEditCounts() throws {
        let stroke = try RetouchOperation.spot(.init(center: CGPoint(x: 0.5, y: 0.5), radius: 0.02,
                                                     sourceOffset: CGPoint(x: 0.1, y: 0)))
        let edits: [(String, (inout Grade) -> Void)] = [
            ("brushed retouch", { $0.retouchOperations = [stroke] }),
            ("adjustment", { $0.picture.exposure = 0.1 }),
            ("crop", { $0.crop = .square }),
            ("straighten", { $0.geometry.straighten = 1 }),
            ("lens", { $0.geometry.rawLensCorrection = false }),
            ("input", { $0.input = .slog3Cine }),
            ("base contrast", { $0.rendering = .punchy }),
            ("missing style", { $0.unresolvedCreativeStyle = "gone.cube" }),
            ("missing technical style", { $0.unresolvedTechnicalStyle = "gone.cube" }),
            ("video effect", { $0.videoFX = [VideoFXSpan(kind: .lightLeak)] }),
            ("text", { $0.textOverlays = [TextOverlay(kind: .title)] }),
            ("cut", { _ = $0.timeline.split(at: 1, sourceDuration: 4) }),
            ("sound", { $0.audio.muted = true }),
        ]
        for (name, apply) in edits {
            var grade = Grade()
            apply(&grade)
            #expect(EditState.isEdited(grade, default: untouched()), "\(name)")
        }

        // A file that only has its folder's defaults is untouched, whatever they are.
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
        // The correction measured when a log clip opens arrives by itself, so it isn't an edit. Turning it off is.
        #expect(untouched(.slog3Cine, source: clip).matches(.auto, input: .slog3Cine))
        #expect(!untouched(.slog3Cine, source: clip).matches(.off, input: .slog3Cine))
        // Off does the same as the folder default on an ordinary photo, unless the folder normalises.
        var off = Grade()
        off.autoMode = .off
        #expect(!EditState.isEdited(off, default: untouched()))
        #expect(EditState.isEdited(off, default: untouched(auto: .auto)))
        #expect(EditState.hasSourceEdits(off, default: EditState.SourceDefault()))

        // The edit summary agrees with the mark.
        var log = Grade()
        log.input = .slog3Cine
        let logDefault = untouched(.slog3Cine, source: clip)
        #expect(!EditSummaryGenerator.isEdited(EditSummaryInput(grade: log, sourceDefault: logDefault)))
        log.input = .display
        #expect(EditSummaryGenerator.isEdited(EditSummaryInput(grade: log, sourceDefault: logDefault)))
    }

    // MARK: - Resets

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

        // Each framing change alone offers the reset. Perspective belongs to its own section.
        let changes: [(String, (inout Grade) -> Void)] = [
            ("crop", { $0.crop = .square }), ("turn", { $0.geometry.quarterTurns = 1 }),
            ("mirror", { $0.geometry.flipVertical = true }), ("straighten", { $0.geometry.straighten = -0.5 }),
            ("custom shape", { $0.customCropRatio = 1.6 }),
        ]
        for (name, change) in changes {
            var changed = Grade()
            change(&changed)
            #expect(EditState.hasCropOrFramingEdits(changed), "\(name)")
            #expect(!EditState.hasCropOrFramingEdits(EditState.resettingCropAndFraming(changed)), "\(name)")
        }
        var perspective = Grade()
        #expect(!EditState.hasCropOrFramingEdits(perspective))
        perspective.geometry.vertical = 4
        #expect(!EditState.hasCropOrFramingEdits(perspective))

        // Resetting the input settings goes back to the file's own default and keeps the other edits.
        let expected = untouched(.slog3Cine, auto: .color, source: clip)
        var source = Grade()
        source.input = .display
        source.rendering = .punchy
        source.autoMode = .off
        source.unresolvedTechnicalStyle = "gone.cube"
        source.picture.exposure = 0.4
        let restored = EditState.resettingSource(source, to: expected)
        #expect(restored.input == .slog3Cine)
        #expect(restored.autoMode == .color)
        #expect(restored.picture.exposure == 0.4)
        #expect(!EditState.hasSourceEdits(restored, default: expected))
        #expect(EditState.isEdited(restored, default: expected))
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

    /// Everything a section reset can touch, all of it edited.
    struct Sections: Equatable {
        var picture = PictureAdjustments()
        var geometry = PictureGeometry()
        var audio = AudioEdits()
        var stabilisation = StabilisationSettings()

        static let edited: Sections = {
            var all = Sections()
            all.picture.exposure = 1.25
            all.picture.brilliance = 0.4
            all.picture.contrast = -0.2
            all.picture.highlights = -0.35
            all.picture.shadows = 0.5
            all.picture.blackPoint = 0.15
            all.picture.saturation = 0.3
            all.picture.vibrance = 0.25
            all.picture.warmth = -0.4
            all.picture.tint = 0.2
            all.picture.definition = 0.45
            all.picture.noiseReduction = 0.2
            all.picture.temporalNoiseReduction = true
            all.picture.sharpness = 0.6
            all.picture.vignette = 0.35
            all.picture.rgb[.midtones, .red] = 0.3
            all.picture.depth = DepthAdjustments(
                blur: LensBlurSettings(amount: 0.75, focus: 0.62, focusRange: 0.3, highlightBoost: 0.85, aperture: .oval,
                                       edgeProtect: 0.35, focusMode: .point, focusPoint: CGPoint(x: 0.4, y: 0.6),
                                       keyframes: [DepthFocusKeyframe(sourceTime: 1.5, focusDepth: 0.5)]),
                haze: AtmosphericHazeSettings(amount: 0.4, startDistance: 0.2, falloff: 0.7, tint: 0.3))
            all.geometry.quarterTurns = 1
            all.geometry.flipHorizontal = true
            all.geometry.flipVertical = true
            all.geometry.straighten = 7.5
            all.geometry.vertical = 12
            all.geometry.horizontal = -8
            all.geometry.focalLength35 = 35
            all.geometry.distortion = 0.4
            all.geometry.stretch = 1.5
            all.geometry.removeVignetting = true
            all.geometry.removeFringing = true
            all.geometry.rawLensCorrection = false
            all.audio.removed = true
            all.audio.muted = true
            all.audio.leftMuted = true
            all.audio.rightMuted = true
            all.audio.setEQGain(4, for: .bass, channel: .both)
            all.audio.setEQGain(-3, for: .mid, channel: .left)
            all.audio.setEQGain(2.5, for: .highMid, channel: .right)
            all.audio.gainDB = 6
            all.audio.normalizeLoudness = true
            all.audio.loudnessTarget = .social
            all.audio.noiseReduction = 0.7
            all.audio.voiceMode = .isolate
            all.audio.highPassHz = 90
            all.stabilisation = StabilisationSettings(
                enabled: true, mode: .tripod, strength: 0.8, maxZoom: 1.35, framing: .keepFullFrame,
                rollingShutter: .high, tripodReferenceSourceTime: 4.25)
            return all
        }()
    }

    struct SectionReset: Sendable, CustomTestStringConvertible {
        let testDescription: String
        /// Whether the section shows its reset button.
        let isEdited: @Sendable (Sections) -> Bool
        let reset: @Sendable (inout Sections) -> Void
        /// The only values the reset may change.
        let cleared: @Sendable (inout Sections) -> Void

        static let all = [
            SectionReset(testDescription: "light", isEdited: { $0.picture.hasLightAdjustments },
                         reset: { $0.picture.resetLight() }) {
                $0.picture.exposure = 0
                $0.picture.brilliance = 0
                $0.picture.contrast = 0
                $0.picture.highlights = 0
                $0.picture.shadows = 0
                $0.picture.blackPoint = 0
            },
            SectionReset(testDescription: "colour", isEdited: { $0.picture.hasColorAdjustments },
                         reset: { $0.picture.resetColor() }) {
                $0.picture.saturation = 0
                $0.picture.vibrance = 0
                $0.picture.warmth = 0
                $0.picture.tint = 0
            },
            SectionReset(testDescription: "detail", isEdited: { $0.picture.hasDetailAdjustments(includeVignette: true) },
                         reset: { $0.picture.resetDetail(includeVignette: true) }) {
                $0.picture.definition = 0
                $0.picture.noiseReduction = 0
                $0.picture.temporalNoiseReduction = false
                $0.picture.sharpness = 0
                $0.picture.vignette = 0
            },
            SectionReset(testDescription: "detail without vignette",
                         isEdited: { $0.picture.hasDetailAdjustments(includeVignette: false) },
                         reset: { $0.picture.resetDetail(includeVignette: false) }) {
                $0.picture.definition = 0
                $0.picture.noiseReduction = 0
                $0.picture.temporalNoiseReduction = false
                $0.picture.sharpness = 0
            },
            SectionReset(testDescription: "background blur shape",
                         isEdited: { $0.picture.depth?.hasBokehOptionAdjustments == true },
                         reset: { $0.picture.depth?.resetBokehOptions() }) {
                let standard = LensBlurSettings()
                $0.picture.depth?.blur.aperture = standard.aperture
                $0.picture.depth?.blur.highlightBoost = standard.highlightBoost
                $0.picture.depth?.blur.edgeProtect = standard.edgeProtect
            },
            SectionReset(testDescription: "perspective and lens", isEdited: { $0.geometry.hasPerspectiveOrLensAdjustments },
                         reset: { $0.geometry.resetPerspectiveAndLens() }) {
                $0.geometry.vertical = 0
                $0.geometry.horizontal = 0
                $0.geometry.focalLength35 = nil
                $0.geometry.distortion = 0
                $0.geometry.stretch = 1
                $0.geometry.removeVignetting = false
                $0.geometry.removeFringing = false
                $0.geometry.rawLensCorrection = true
            },
            SectionReset(testDescription: "sound track", isEdited: { $0.audio.hasTrackAdjustments },
                         reset: { $0.audio.resetTrack() }) {
                $0.audio.removed = false
                $0.audio.muted = false
                $0.audio.leftMuted = false
                $0.audio.rightMuted = false
            },
            SectionReset(testDescription: "equalizer", isEdited: { $0.audio.hasEQAdjustments },
                         reset: { $0.audio.resetEqualizer() }) {
                $0.audio.bassDB = 0
                $0.audio.lowMidDB = nil
                $0.audio.midDB = 0
                $0.audio.highMidDB = nil
                $0.audio.trebleDB = 0
                $0.audio.leftEQ = nil
                $0.audio.rightEQ = nil
                $0.audio.eqPresetID = nil
            },
            SectionReset(testDescription: "sound level", isEdited: { $0.audio.hasLevelAdjustments },
                         reset: { $0.audio.resetLevel() }) {
                $0.audio.gainDB = 0
                $0.audio.normalizeLoudness = false
                $0.audio.loudnessTarget = nil
            },
            SectionReset(testDescription: "sound clean-up", isEdited: { $0.audio.hasCleanupAdjustments },
                         reset: { $0.audio.resetCleanup() }) {
                $0.audio.noiseReduction = 0
                $0.audio.voiceMode = .off
                $0.audio.highPassHz = nil
            },
            SectionReset(testDescription: "stabilisation options", isEdited: { $0.stabilisation.hasAdvancedAdjustments },
                         reset: { $0.stabilisation.resetAdvanced() }) {
                $0.stabilisation.rollingShutter = .off
                $0.stabilisation.tripodReferenceSourceTime = nil
            },
        ]
    }

    @Test(arguments: SectionReset.all) func aSectionResetLeavesTheOtherSectionsAlone(_ section: SectionReset) {
        var sections = Sections.edited
        #expect(section.isEdited(sections))
        section.reset(&sections)
        #expect(!section.isEdited(sections))
        var expected = Sections.edited
        section.cleared(&expected)
        #expect(sections == expected)
    }
}

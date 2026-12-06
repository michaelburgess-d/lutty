import Foundation
import LuttyCore
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SectionResetTests {
    @Test func pictureAdjustmentsPartialResetsIsolateGroups() {
        var adjustments = PictureAdjustments()
        adjustments.exposure = 1.25
        adjustments.brilliance = 0.4
        adjustments.contrast = -0.2
        adjustments.highlights = -0.35
        adjustments.shadows = 0.5
        adjustments.blackPoint = 0.15
        adjustments.saturation = 0.3
        adjustments.vibrance = 0.25
        adjustments.warmth = -0.4
        adjustments.tint = 0.2
        adjustments.definition = 0.45
        adjustments.noiseReduction = 0.2
        adjustments.sharpness = 0.6
        adjustments.vignette = 0.35
        adjustments.rgb[.midtones, .red] = 0.3
        adjustments.depth = DepthAdjustments(blur: LensBlurSettings(amount: 0.6))

        #expect(adjustments.hasLightAdjustments)
        #expect(adjustments.hasColorAdjustments)
        #expect(adjustments.hasDetailAdjustments(includeVignette: true))
        #expect(adjustments.hasDetailAdjustments(includeVignette: false))

        adjustments.resetLight()
        #expect(!adjustments.hasLightAdjustments)
        #expect(adjustments.exposure == 0)
        #expect(adjustments.brilliance == 0)
        #expect(adjustments.contrast == 0)
        #expect(adjustments.highlights == 0)
        #expect(adjustments.shadows == 0)
        #expect(adjustments.blackPoint == 0)
        #expect(adjustments.saturation == 0.3)
        #expect(adjustments.definition == 0.45)
        #expect(adjustments.rgb[.midtones, .red] == 0.3)
        #expect(adjustments.depth?.blur.amount == 0.6)

        adjustments.resetColor()
        #expect(!adjustments.hasColorAdjustments)
        #expect(adjustments.saturation == 0)
        #expect(adjustments.vibrance == 0)
        #expect(adjustments.warmth == 0)
        #expect(adjustments.tint == 0)
        #expect(adjustments.definition == 0.45)
        #expect(adjustments.vignette == 0.35)
        #expect(adjustments.rgb[.midtones, .red] == 0.3)

        adjustments.resetDetail(includeVignette: false)
        #expect(!adjustments.hasDetailAdjustments(includeVignette: false))
        #expect(adjustments.hasDetailAdjustments(includeVignette: true))
        #expect(adjustments.definition == 0)
        #expect(adjustments.noiseReduction == 0)
        #expect(adjustments.sharpness == 0)
        #expect(adjustments.vignette == 0.35)

        adjustments.resetDetail(includeVignette: true)
        #expect(!adjustments.hasDetailAdjustments(includeVignette: true))
        #expect(adjustments.vignette == 0)
        #expect(adjustments.rgb[.midtones, .red] == 0.3)
        #expect(adjustments.depth?.blur.amount == 0.6)
    }

    @Test func pictureGeometryResetPerspectiveAndLensPreservesOrientationAndStraighten() {
        var geometry = PictureGeometry()
        geometry.quarterTurns = 1
        geometry.flipHorizontal = true
        geometry.flipVertical = true
        geometry.straighten = 7.5
        geometry.vertical = 12.0
        geometry.horizontal = -8.0
        geometry.focalLength35 = 35.0
        geometry.distortion = 0.4
        geometry.stretch = 1.5
        geometry.removeVignetting = true
        geometry.removeFringing = true
        geometry.rawLensCorrection = false

        #expect(geometry.hasPerspectiveOrLensAdjustments)
        geometry.resetPerspectiveAndLens()
        #expect(!geometry.hasPerspectiveOrLensAdjustments)
        #expect(geometry.vertical == 0)
        #expect(geometry.horizontal == 0)
        #expect(geometry.focalLength35 == nil)
        #expect(geometry.distortion == 0)
        #expect(geometry.stretch == 1.0)
        #expect(!geometry.removeVignetting)
        #expect(!geometry.removeFringing)
        #expect(geometry.rawLensCorrection)

        #expect(geometry.quarterTurns == 1)
        #expect(geometry.flipHorizontal)
        #expect(geometry.flipVertical)
        #expect(geometry.straighten == 7.5)
    }

    @Test func audioEditsPartialResetsIsolateSubsections() {
        var audio = AudioEdits()
        audio.removed = true
        audio.muted = true
        audio.leftMuted = true
        audio.rightMuted = true
        audio.setEQGain(4.0, for: .bass, channel: .both)
        audio.setEQGain(-3.0, for: .mid, channel: .left)
        audio.setEQGain(2.5, for: .highMid, channel: .right)
        audio.gainDB = 6.0
        audio.normalizeLoudness = true
        audio.loudnessTarget = .social
        audio.noiseReduction = 0.7
        audio.voiceMode = .isolate
        audio.highPassHz = 90.0

        #expect(audio.hasTrackAdjustments)
        #expect(audio.hasEQAdjustments)
        #expect(audio.hasLevelAdjustments)
        #expect(audio.hasCleanupAdjustments)

        audio.resetTrack()
        #expect(!audio.hasTrackAdjustments)
        #expect(audio.hasEQAdjustments)
        #expect(audio.hasLevelAdjustments)
        #expect(audio.hasCleanupAdjustments)

        audio.resetEqualizer()
        #expect(!audio.hasEQAdjustments)
        #expect(audio.bassDB == 0)
        #expect(audio.lowMidDB == nil)
        #expect(audio.midDB == 0)
        #expect(audio.highMidDB == nil)
        #expect(audio.trebleDB == 0)
        #expect(audio.leftEQ == nil)
        #expect(audio.rightEQ == nil)
        #expect(audio.hasLevelAdjustments)
        #expect(audio.hasCleanupAdjustments)

        audio.resetLevel()
        #expect(!audio.hasLevelAdjustments)
        #expect(audio.gainDB == 0)
        #expect(!audio.normalizeLoudness)
        #expect(audio.loudnessTarget == nil)
        #expect(audio.hasCleanupAdjustments)

        audio.resetCleanup()
        #expect(!audio.hasCleanupAdjustments)
        #expect(audio.noiseReduction == 0)
        #expect(audio.voiceMode == .off)
        #expect(audio.highPassHz == nil)
        #expect(audio.isNeutral)
    }

    @Test func depthBokehResetPreservesBlurFocusKeyframesAndHaze() {
        var depth = DepthAdjustments(
            blur: LensBlurSettings(
                amount: 0.75,
                focus: 0.62,
                focusRange: 0.30,
                highlightBoost: 0.85,
                aperture: .oval,
                edgeProtect: 0.35,
                focusMode: .point,
                focusPoint: CGPoint(x: 0.4, y: 0.6),
                keyframes: [DepthFocusKeyframe(sourceTime: 1.5, focusDepth: 0.5)]
            ),
            haze: AtmosphericHazeSettings(amount: 0.4, startDistance: 0.2, falloff: 0.7, tint: 0.3)
        )

        #expect(depth.hasBokehOptionAdjustments)
        depth.resetBokehOptions()
        #expect(!depth.hasBokehOptionAdjustments)

        let defaultBlur = LensBlurSettings()
        #expect(depth.blur.aperture == defaultBlur.aperture)
        #expect(depth.blur.highlightBoost == defaultBlur.highlightBoost)
        #expect(depth.blur.edgeProtect == defaultBlur.edgeProtect)
        #expect(depth.blur.amount == 0.75)
        #expect(depth.blur.focus == 0.62)
        #expect(depth.blur.focusRange == 0.30)
        #expect(depth.blur.focusMode == .point)
        #expect(depth.blur.focusPoint == CGPoint(x: 0.4, y: 0.6))
        #expect(depth.blur.keyframes.count == 1)
        #expect(depth.haze.amount == 0.4)
    }

    @Test func stabilisationResetAdvancedPreservesCoreSettings() {
        var stab = StabilisationSettings(
            enabled: true,
            mode: .tripod,
            strength: 0.8,
            maxZoom: 1.35,
            framing: .keepFullFrame,
            rollingShutter: .high,
            tripodReferenceSourceTime: 4.25
        )

        #expect(stab.hasAdvancedAdjustments)
        stab.resetAdvanced()
        #expect(!stab.hasAdvancedAdjustments)
        #expect(stab.rollingShutter == .off)
        #expect(stab.tripodReferenceSourceTime == nil)
        #expect(stab.enabled)
        #expect(stab.mode == .tripod)
        #expect(stab.strength == 0.8)
        #expect(stab.maxZoom == 1.35)
        #expect(stab.framing == .keepFullFrame)
    }

    @Test func shortcutProfileResetGroupResetsOnlyTargetGroupAndResolvesConflicts() {
        var profile = ShortcutProfile()
        let pictureAction = ShortcutAction.allCases.first { $0.group == .picture && !$0.defaults.isEmpty }!
        let otherAction = ShortcutAction.allCases.first {
            $0.group != .picture && ($0.scope == .global || $0.scope == pictureAction.scope) && !$0.defaults.isEmpty
        }!
        let originalDefault = pictureAction.defaults[0]
        let customChord = ShortcutChord("k", [.command, .option, .shift])

        profile.set(customChord, for: pictureAction)
        profile.set(originalDefault, for: otherAction)
        #expect(profile.hasOverrides(in: .picture))
        #expect(profile.hasOverrides(in: otherAction.group))

        profile.resetGroup(.picture)
        #expect(!profile.hasOverrides(in: .picture))
        #expect(profile.bindings(for: pictureAction) == pictureAction.defaults)
        #expect(profile.validationProblems().isEmpty)
    }
}

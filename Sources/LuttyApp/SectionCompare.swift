import AppKit
import LuttyCore
import SwiftUI

/// Scopes for per-section Before/After comparison in inspector disclosures (`Plan 131`).
/// Each scope bypasses ONLY the effects owned by that section during preview rendering or audio playback,
/// leaving all other sections active so the user can judge a single section's contribution in isolation.
enum SectionCompareScope: String, CaseIterable, Hashable, Sendable {
    case stylesLibrary
    case adjustments
    case localMasks
    case inputProfile
    case retouch
    case depthEffects
    case crop
    case perspective
    case videoFX
    case clipMotion
    case stabilisation
    case frameProcessing
    case audioLoudness
    case audioCleanup
    case audioEqualizer
    case textLayers

    var displayTitle: String {
        switch self {
        case .stylesLibrary: "Style Library"
        case .adjustments: "Adjustments"
        case .localMasks: "Local Masks"
        case .inputProfile: "Input Profile"
        case .retouch: "Retouch"
        case .depthEffects: "Depth Effects"
        case .crop: "Crop & Framing"
        case .perspective: "Perspective & Lens"
        case .videoFX: "Video FX"
        case .clipMotion: "Clip Motion"
        case .stabilisation: "Stabilisation"
        case .frameProcessing: "Frame Processing"
        case .audioLoudness: "Loudness"
        case .audioCleanup: "Cleanup"
        case .audioEqualizer: "Equaliser"
        case .textLayers: "Text Layers"
        }
    }

    var isAudioScope: Bool {
        switch self {
        case .audioLoudness, .audioCleanup, .audioEqualizer:
            true
        default:
            false
        }
    }
}

/// True when `grade` carries non-default edits belonging to the `Adjustments` section
/// (whole-image tonal/colour/detail controls, Auto Adjust, Shot Match, or per-shot overrides),
/// excluding Depth Effects and Frame Processing fields that live in separate sections.
func hasAdjustmentsSectionEdits(_ grade: Grade) -> Bool {
    var stripped = grade.picture
    stripped.depth = nil
    stripped.motionBlur = 0
    stripped.temporalNoiseReduction = false
    return stripped != PictureAdjustments()
        || grade.autoAdjustment != nil
        || grade.shotMatch != nil
        || !grade.shotGrades.isEmpty
}

/// Bypasses ONLY the fields owned by `scope` on a transient render copy of `grade`.
/// Never mutates committed workspace state.
func applyingSectionCompare(_ scope: SectionCompareScope, to grade: inout Grade) {
    switch scope {
    case .stylesLibrary:
        grade.look = nil
        grade.strength = 1
        grade.styleLayers.removeAll { $0.mask == .whole }

    case .adjustments:
        let savedDepth = grade.picture.depth
        let savedMotionBlur = grade.picture.motionBlur
        let savedTemporalNR = grade.picture.temporalNoiseReduction
        grade.picture = PictureAdjustments()
        grade.picture.depth = savedDepth
        grade.picture.motionBlur = savedMotionBlur
        grade.picture.temporalNoiseReduction = savedTemporalNR
        grade.autoAdjustment = nil
        grade.autoBias = nil
        grade.shotMatch = nil
        grade.shotGrades.resetAll()

    case .localMasks:
        grade.styleLayers.removeAll { $0.mask != .whole }

    case .inputProfile:
        grade.input = .display
        grade.rendering = .standard
        grade.technicalLook = nil
        grade.autoMode = .off
        grade.autoAdjustment = nil

    case .retouch:
        // `Grade.retouch` and `Grade.retouchOperations` clear `autoAdjustment` in `didSet`,
        // so preserve `autoAdjustment` across the transient bypass.
        let savedAuto = grade.autoAdjustment
        grade.retouch = []
        grade.retouchOperations = []
        grade.autoAdjustment = savedAuto

    case .depthEffects:
        grade.picture.depth = nil

    case .crop:
        grade.crop = .original
        grade.cropRectangle = nil
        grade.customCropRatio = nil
        grade.geometry.quarterTurns = 0
        grade.geometry.flipHorizontal = false
        grade.geometry.flipVertical = false
        grade.geometry.straighten = 0

    case .perspective:
        grade.geometry.resetPerspectiveAndLens()

    case .videoFX:
        grade.videoFX = []

    case .clipMotion:
        grade.clipMotion = ClipMotion()

    case .stabilisation:
        grade.stabilisation.enabled = false
        grade.stabilisationSolution = nil

    case .frameProcessing:
        grade.picture.motionBlur = 0
        grade.picture.temporalNoiseReduction = false

    case .audioLoudness:
        grade.audio.resetLevel()

    case .audioCleanup:
        grade.audio.resetCleanup()

    case .audioEqualizer:
        grade.audio.resetEqualizer()

    case .textLayers:
        grade.textOverlays = []
    }
}

/// Applies the global Compare bypass to a transient render copy of `grade`.
/// - `"normalized"` (`Original`): bypasses ALL visual edits (looks, style layers, adjustments, auto-adjust,
///   shot match, retouch, depth, video FX, clip motion, stabilisation, motion blur, TNR, and text overlays),
///   preserving source display normalization (`input`/`rendering`/`technicalLook`) and framing (`crop`/`geometry`).
/// - `"creative"` (`Before Styles`): bypasses creative looks, style layers, shot match, stabilisation,
///   motion blur, and TNR while preserving Auto Adjust and whole-image Adjustments.
func applyingGlobalCompare(mode: String, to grade: inout Grade) {
    if mode == "normalized" {
        grade.look = nil
        grade.strength = 1
        grade.styleLayers = []
        grade.shotMatch = nil
        grade.shotGrades.resetAll()
        grade.picture = PictureAdjustments()
        grade.retouch = []
        grade.retouchOperations = []
        grade.autoAdjustment = nil
        grade.autoBias = nil
        grade.videoFX = []
        grade.clipMotion = ClipMotion()
        grade.stabilisation.enabled = false
        grade.stabilisationSolution = nil
        grade.textOverlays = []
    } else {
        grade.look = nil
        grade.strength = 1
        grade.styleLayers = []
        grade.shotMatch = nil
        for sectionID in grade.shotGrades.sectionIDs {
            grade.shotGrades.setShotMatch(nil, for: sectionID)
        }
        grade.stabilisation.enabled = false
        grade.stabilisationSolution = nil
        grade.picture.motionBlur = 0
        grade.picture.temporalNoiseReduction = false
    }
}

/// Applies active global or section-scoped audio bypasses to a transient copy of `AudioEdits` for live playback.
func applyingAudioCompare(
    compareMode: String?,
    sectionCompare: SectionCompareScope?,
    to audio: inout AudioEdits
) {
    if compareMode == "normalized" {
        audio.resetLevel()
        audio.resetCleanup()
        audio.resetEqualizer()
        return
    }
    guard compareMode == nil, let sectionCompare else { return }
    switch sectionCompare {
    case .audioLoudness:
        audio.resetLevel()
    case .audioCleanup:
        audio.resetCleanup()
    case .audioEqualizer:
        audio.resetEqualizer()
    default:
        break
    }
}

/// Calm top-center floating stage pill shown while a section-scoped Before/After compare is active
/// (hidden when global `compareMode` takes precedence). Click `Done` or `×` (or press Esc) to exit.
struct SectionCompareBadge: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private var activeScope: SectionCompareScope? {
        guard workspace.compareMode == nil else { return nil }
        return workspace.activeSectionCompare
    }

    private var hasUpperStagePill: Bool {
        workspace.canvasModeBarModel != nil
            || workspace.previewFullscreen
            || workspace.multiPreviewEffective
            || (workspace.page == .export && workspace.exportPreviewStageLabel != nil)
    }

    var body: some View {
        Group {
            if let scope = activeScope {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.lefthalf.filled")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.accent)
                        .accessibilityHidden(true)

                    Text("Before: \(scope.displayTitle)")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Button {
                        workspace.clearSectionCompare()
                    } label: {
                        HStack(spacing: 4) {
                            Text("Done")
                                .font(LuttyTheme.captionFont.weight(.semibold))
                            Image(systemName: "xmark")
                                .font(LuttyTheme.microFont.weight(.bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 22)
                        .background(.white.opacity(0.16), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
                    .accessibilityLabel("Exit Before/After \(scope.displayTitle)")
                    .accessibilityIdentifier("lutty.stage.sectionCompare.dismiss")
                    .optionTooltip(
                        "Return to After",
                        detail: "Stops comparing Before: \(scope.displayTitle) and restores the section's live edits."
                    )
                }
                .padding(.leading, 12)
                .padding(.trailing, 5)
                .padding(.vertical, 5)
                .frame(minHeight: 30)
                .background(.black.opacity(0.75), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        .white.opacity(contrast == .increased ? 0.55 : 0.22),
                        lineWidth: contrast == .increased ? 1.5 : 1
                    )
                }
                .padding(.top, hasUpperStagePill ? 46 : 10)
                .transition(.opacity)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Section compare active: Before \(scope.displayTitle)")
                .accessibilityIdentifier("lutty.stage.sectionCompareBadge")
                .onKeyPress(.escape) {
                    workspace.clearSectionCompare()
                    return .handled
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: activeScope)
    }
}

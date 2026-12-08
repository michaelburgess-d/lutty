import LuttyCore
import SwiftUI

/// Unified `Video › Effects` inspector panel (`Plan 109`, `Plan 111`).
/// Hosts Creative Video FX spans (`video.fx`), Clip Motion keyframes (`video.motion`),
/// Video Stabilisation (`picture.stabilisation`), and consolidated Plan 40 Frame Processing
/// (`video.frameProcessing` including `styles.controls.motion` + Temporal Denoise + Optical Flow status).
@MainActor
struct VideoEffectsPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var depthSession: DepthSession
    @ObservedObject private var tutorials: GuidedTutorials

    init(workspace: Workspace) {
        self.workspace = workspace
        _depthSession = ObservedObject(wrappedValue: workspace.depthSession)
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    /// The Add a Video Effect tutorial expects a Video FX control (VIDEO, AUDIO & TEXT tutorials).
    private var expectsVideoFXTutorial: Bool {
        switch tutorials.expected {
        case .addVideoFX, .videoFXIntensity: true
        default: false
        }
    }

    /// The Animate with Ken Burns tutorial expects a Clip Motion control (VIDEO tutorials, round 2).
    private var expectsClipMotionTutorial: Bool {
        switch tutorials.expected {
        case .clipMotionPreset, .clipMotionKeyframe: true
        default: false
        }
    }

    private var hasVideoSelection: Bool {
        workspace.isVideo && workspace.selection != nil
    }

    private var showsCinematicFocusLink: Bool {
        depthSession.cinematicFocus.isCinematicClip
            || depthSession.hasCameraAuxiliaryDepth
            || workspace.grade.picture.hasDepthEffects
            || workspace.grade.depthMap != nil
    }

    var body: some View {
        if !hasVideoSelection {
            // section-inventory: header
            LuttyEmptyState(
                workspace.selection == nil
                    ? "Select a video clip to add video FX, clip motion, stabilisation, or frame processing."
                    : "Video effects apply to video clips. Select a video to animate motion, FX, or stabilisation.",
                title: "Video Effects",
                systemImage: "wand.and.stars"
            )
            .accessibilityIdentifier("lutty.video.effects.emptyState")
        } else {
            videoFXSection
            clipMotionSection
            StabilisationControls(workspace: workspace)
            frameProcessingSection
        }
    }

    // MARK: - Creative Video FX (`video.fx` — starting section)

    private var videoFXSection: some View {
        let spans = workspace.grade.videoFX
        let detailText: String? = workspace.headerSummary(for: .videoFX)

        return LuttyDisclosure(
            "Video FX",
            id: "video.fx",
            systemImage: "wand.and.stars",
            detail: detailText,
            revealed: expectsVideoFXTutorial
        ) {
            VideoFXControls(workspace: workspace)
        }
        .resetAction(
            title: "Clear Video FX",
            detail: "Remove all creative video FX spans from this clip. ⌘Z restores them.",
            disabled: spans.isEmpty
        ) {
            var next = workspace.grade
            next.videoFX = []
            workspace.selectedVideoFXID = nil
            workspace.edit("Clear Video FX", scope: .timeline, grade: next)
            workspace.requestViewerRedraw()
        }
        .compareAction(
            active: workspace.activeSectionCompare == .videoFX,
            disabled: !spans.contains(where: \.enabled),
            help: "Toggle Before/After for Video FX."
        ) {
            workspace.toggleSectionCompare(.videoFX)
        }
        .accessibilityIdentifier("lutty.video.fx")
    }

    // MARK: - Clip Motion (`video.motion`)

    private var clipMotionSection: some View {
        let motion = workspace.grade.clipMotion
        let detailText: String? = workspace.headerSummary(for: .videoMotion)

        return LuttyDisclosure(
            "Clip Motion",
            id: "video.motion",
            systemImage: "move.3d",
            detail: detailText,
            revealed: expectsClipMotionTutorial
        ) {
            ClipMotionControls(workspace: workspace)
        }
        .resetAction(
            title: "Reset Clip Motion",
            detail: "Clear clip motion keyframes and return to static framing. ⌘Z restores them.",
            disabled: motion.isNeutral
        ) {
            workspace.applyClipMotionPreset(.none)
        }
        .compareAction(
            active: workspace.activeSectionCompare == .clipMotion,
            disabled: motion.isNeutral,
            help: "Toggle Before/After for Clip Motion."
        ) {
            workspace.toggleSectionCompare(.clipMotion)
        }
        .accessibilityIdentifier("lutty.video.motion")
    }

    // MARK: - Consolidated Frame Processing (`video.frameProcessing`)

    private var frameProcessingSection: some View {
        let caps = FrameFXSupport.capabilities
        let motionBlurActive = workspace.grade.picture.motionBlur > 0
        let temporalActive = workspace.grade.picture.temporalNoiseReduction
        let exportFX = workspace.exportFrameProcessing
        let detailParts: [String] = [
            motionBlurActive ? "Motion Blur" : nil,
            temporalActive ? "Temporal Denoise" : nil,
            exportFX.frameRateMode == .opticalFlow ? "Optical Flow" : nil,
            exportFX.enhanceResolution ? "Super Res" : nil,
        ].compactMap { $0 }
        let detailText: String? = detailParts.isEmpty ? nil : detailParts.joined(separator: " · ")

        return LuttyDisclosure(
            "Frame Processing",
            id: "video.frameProcessing",
            systemImage: "sparkles.tv",
            detail: detailText
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                if caps.motionBlur.available {
                    MotionFrameFXControls(
                        workspace: workspace,
                        adjustments: $workspace.grade.picture,
                        onEditingChanged: workspace.sliderEditing
                    )
                } else {
                    LuttyDisclosure("Motion", id: "styles.controls.motion", level: .group) {
                        LuttyRowNote("Optical-flow motion blur requires macOS 26 on Apple silicon.")
                    }
                }

                temporalDenoiseControls

                LuttyDivider()

                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    LuttyGroupLabel("Export Frame Processing")
                    LuttyValueRow(
                        "Frame Rate Mode",
                        value: exportFX.frameRateMode == .opticalFlow ? "Optical Flow" : "Cadence"
                    )
                    LuttyValueRow(
                        "Super Resolution",
                        value: exportFX.enhanceResolution ? "On" : "Standard Scaling"
                    )
                    Button("Configure in Export › Output Settings →") {
                        workspace.openInspectorSection("export.settings")
                    }
                    .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                    .accessibilityLabel("Configure Frame Processing in Export Output Settings")
                    .accessibilityIdentifier("lutty.video.frameProcessing.openExport")

                    if showsCinematicFocusLink {
                        Button("Cinematic Focus in Styles › TouchUp →") {
                            workspace.openInspectorSection("picture.depth")
                        }
                        .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                        .accessibilityLabel("Open Cinematic Focus in Styles TouchUp")
                        .accessibilityIdentifier("lutty.video.frameProcessing.openCinematicFocus")
                    }
                }
            }
            .task(id: workspace.selection) {
                await workspace.refreshCinematicFocusAvailability()
            }
        }
        .compareAction(
            active: workspace.activeSectionCompare == .frameProcessing,
            disabled: !motionBlurActive && !temporalActive,
            help: "Toggle Before/After for Frame Processing."
        ) {
            workspace.toggleSectionCompare(.frameProcessing)
        }
        .accessibilityIdentifier("lutty.video.frameProcessing")
    }

    @ViewBuilder
    private var temporalDenoiseControls: some View {
        let available = FrameFXSupport.capabilities.temporalDenoise.available
        if available {
            let selection = Binding<Bool>(
                get: { workspace.grade.picture.temporalNoiseReduction },
                set: { next in
                    guard workspace.grade.picture.temporalNoiseReduction != next else { return }
                    workspace.sliderEditing(false)
                    workspace.grade.picture.temporalNoiseReduction = next
                    workspace.sliderEditing(false)
                }
            )
            LuttyFormRow("Noise Mode", field: true) {
                LuttySegments(
                    title: "Noise reduction mode",
                    selection: selection,
                    choices: [
                        .init(false, "Spatial"),
                        .init(true, "Temporal"),
                    ],
                    showsTitle: true,
                    detail: { isTemporal in
                        isTemporal
                            ? "Compares neighbouring frames to remove video noise without softening static detail. On-device."
                            : "Smooths grain and colour noise within each frame independently. On-device."
                    }
                )
                .frame(minWidth: 164)
            }
        } else {
            LuttyRowNote("Temporal noise reduction requires macOS 26 on Apple silicon. Using Spatial.")
        }
    }
}

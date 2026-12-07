import LuttyCore
import SwiftUI

/// Unified `Video › Effects` inspector panel (`Plan 109`, `Plan 111`).
/// Hosts Creative Video FX spans (`video.fx`), Clip Motion keyframes (`video.motion`),
/// Video Stabilisation (`picture.stabilisation`), and consolidated Plan 40 Frame Processing
/// (`video.frameProcessing` including `styles.controls.motion` + Temporal Denoise + Optical Flow status).
@MainActor
struct VideoEffectsPanel: View {
    @ObservedObject var workspace: Workspace

    private var hasVideoSelection: Bool {
        workspace.isVideo && workspace.selection != nil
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
            detail: detailText
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                LuttyTitleMenu(
                    "Add Video FX…",
                    systemImage: "plus",
                    fillsWidth: true,
                    detail: "Add a time-ranged creative video effect span at the current playhead."
                ) {
                    ForEach(VideoFXKind.allCases, id: \.self) { kind in
                        Button(kind.displayName) {
                            let start = max(0, workspace.playhead)
                            let spanLength = min(3.0, max(0.5, workspace.duration - start))
                            let end = workspace.duration > 0 ? min(workspace.duration, start + spanLength) : nil
                            let span = VideoFXSpan(
                                kind: kind,
                                startTime: workspace.duration > 0 ? start : nil,
                                endTime: end
                            )
                            workspace.addVideoFXSpan(span)
                        }
                    }
                }
                .accessibilityLabel("Add Video FX")
                .accessibilityIdentifier("lutty.video.fx.addMenu")

                if spans.isEmpty {
                    LuttyRowNote("Add Camera Shake, Zoom Pulse, Light Leak, Prism Split, Blur, VHS Retro, Glitch, Glow Pulse, or Freeze Pop.")
                } else {
                    VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                        ForEach(spans) { span in
                            videoFXSpanRow(span)
                        }
                    }
                }
            }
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
        .accessibilityIdentifier("lutty.video.fx")
    }

    private func videoFXSpanRow(_ span: VideoFXSpan) -> some View {
        let isSelected = workspace.selectedVideoFXID == span.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Toggle(
                    span.kind.displayName,
                    isOn: Binding(
                        get: { span.enabled },
                        set: { nextEnabled in
                            var updated = span
                            updated.enabled = nextEnabled
                            workspace.updateVideoFXSpan(updated)
                        }
                    )
                )
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .accessibilityLabel("Enable \(span.kind.displayName)")

                Spacer(minLength: 4)

                Button("Remove", role: .destructive) {
                    workspace.removeVideoFXSpan(id: span.id)
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel("Remove \(span.kind.displayName)")
                .optionTooltip("Remove \(span.kind.displayName)", detail: "Remove this video FX span from the clip.")
            }

            LuttySlider(
                title: "Intensity",
                value: Binding(
                    get: { span.intensity },
                    set: { nextVal in
                        var updated = span
                        updated.intensity = nextVal
                        workspace.updateVideoFXSpan(updated)
                    }
                ),
                range: VideoFXSpan.intensityRange,
                step: 0.02,
                readout: span.intensity.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0.6,
                accessibilityTitle: "\(span.kind.displayName) intensity",
                defaultLabel: "60%"
            )

            LuttySlider(
                title: "Rate",
                value: Binding(
                    get: { span.rate },
                    set: { nextRate in
                        var updated = span
                        updated.rate = nextRate
                        workspace.updateVideoFXSpan(updated)
                    }
                ),
                range: VideoFXSpan.rateRange,
                step: 0.1,
                readout: String(format: "%.1f×", locale: Locale(identifier: "en_US_POSIX"), span.rate),
                resetTo: 1.0,
                accessibilityTitle: "\(span.kind.displayName) rate",
                defaultLabel: "1.0×"
            )
        }
        .padding(8)
        .background {
            LuttyTheme.optionSurface(selected: isSelected, cornerRadius: LuttyTheme.controlCornerRadius)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            workspace.selectedVideoFXID = span.id
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(span.kind.displayName) video effect")
        .accessibilityAction {
            workspace.selectedVideoFXID = span.id
        }
    }

    // MARK: - Clip Motion (`video.motion`)

    private var clipMotionSection: some View {
        let motion = workspace.grade.clipMotion
        let detailText: String? = workspace.headerSummary(for: .videoMotion)
        let keyframeCount = motion.allKeyframeTimes.count

        return LuttyDisclosure(
            "Clip Motion",
            id: "video.motion",
            systemImage: "move.3d",
            detail: detailText
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                let presetChoices = ClipMotionPreset.allCases
                    .filter { $0 != .followSubject }
                    .map { LuttyChoice($0, $0.displayName) }

                LuttyPicker(
                    "Preset",
                    selection: Binding(
                        get: { motion.preset == .followSubject ? .none : motion.preset },
                        set: { nextPreset in
                            workspace.applyClipMotionPreset(nextPreset)
                        }
                    ),
                    choices: presetChoices,
                    accessibilityTitle: "Clip motion preset"
                )
                .optionTooltip(
                    "Clip Motion Preset",
                    detail: "Apply an editable keyframed motion preset such as Ken Burns In, Drift, or Punch In."
                )

                Toggle(
                    "Auto Edge Clamp",
                    isOn: Binding(
                        get: { motion.autoEdgeClamp },
                        set: { nextClamp in
                            var updated = motion
                            updated.autoEdgeClamp = nextClamp
                            workspace.setClipMotion(updated, label: nextClamp ? "Enable Auto Edge Clamp" : "Disable Auto Edge Clamp")
                        }
                    )
                )
                .font(LuttyTheme.secondaryFont)
                .accessibilityLabel("Auto Edge Clamp")
                .accessibilityIdentifier("lutty.video.motion.autoEdgeClamp")
                .optionTooltip(
                    "Auto Edge Clamp",
                    detail: "Automatically scales the frame slightly when panning or shaking so black edges never appear."
                )

                if keyframeCount > 0 {
                    LuttyValueRow("Keyframes", value: keyframeCount == 1 ? "1 keyframe" : "\(keyframeCount) keyframes")
                        .accessibilityIdentifier("lutty.video.motion.keyframeCount")
                } else {
                    LuttyRowNote("Choose a preset to animate scale and pan smoothly over the clip in a single resampling pass.")
                }
            }
        }
        .resetAction(
            title: "Reset Clip Motion",
            detail: "Clear clip motion keyframes and return to static framing. ⌘Z restores them.",
            disabled: motion.isNeutral
        ) {
            workspace.applyClipMotionPreset(.none)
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
                }
            }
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

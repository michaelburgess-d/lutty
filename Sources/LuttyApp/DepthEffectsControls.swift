import LuttyCore
import SwiftUI

/// Picture › Depth Effects inspector section (`id: "picture.depth"`).
/// Provides Lens Blur (click-to-focus bokeh), Atmospheric Haze, Depth Overlay (`D`),
/// video depth stabilization with live progress/cancel, focus rack keyframes, Plan 94
/// camera auxiliary depth badge, and inline `depth-anything-v2-small` download prompt.
/// Sized cleanly for the 378 pt inspector with zero label truncation.
struct DepthEffectsControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session: DepthSession
    @ObservedObject private var models: ModelStoreController

    init(workspace: Workspace) {
        self.workspace = workspace
        _session = ObservedObject(wrappedValue: workspace.depthSession)
        _models = ObservedObject(wrappedValue: workspace.models)
    }

    private var depth: DepthAdjustments {
        workspace.grade.picture.effectiveDepth
    }

    private var modelReady: Bool {
        models.isReady(CoreMLDepthBackend.manifestModelID)
    }

    private var showsDownloadPrompt: Bool {
        guard !session.hasCameraAuxiliaryDepth, !modelReady else { return false }
        if session.showDownloadPrompt { return true }
        if case .active = models.availability(CoreMLDepthBackend.manifestModelID) { return true }
        return workspace.grade.picture.hasDepthEffects || session.overlayMode != .off || session.isPickingFocus
    }

    var body: some View {
        LuttyDisclosure("Depth Effects", id: "picture.depth", systemImage: "camera.aperture",
                        detail: headerDetail, busy: isBusy) {
            VStack(alignment: .leading, spacing: 10) {
                statusBar

                if showsDownloadPrompt {
                    InlineModelDownloadPrompt(
                        modelID: CoreMLDepthBackend.manifestModelID,
                        controller: models,
                        dismiss: { session.showDownloadPrompt = false },
                        onInstalled: { [weak target = workspace] in
                            guard let target else { return }
                            target.depthSession.showDownloadPrompt = false
                            target.scheduleDepthMapRefresh()
                        }
                    )
                }

                depthViewRow

                if workspace.isVideo {
                    videoAnalysisSection
                }

                Divider().overlay(LuttyTheme.divider)
                lensBlurSection

                Divider().overlay(LuttyTheme.divider)
                atmosphericHazeSection
            }
            .disabled(workspace.selection == nil)
            .task { await models.refreshIfNeeded() }
        }
        .accessory {
            LuttyIconButton(
                title: session.overlayMode == .off ? "Show Depth Overlay" : "Hide Depth Overlay",
                systemImage: session.overlayMode == .off ? "square.3.layers.3d" : "square.3.layers.3d.top.filled",
                detail: "Preview the estimated depth map or in-focus plane.",
                shortcut: .toggleDepthOverlay,
                prominent: session.overlayMode != .off
            ) {
                workspace.toggleDepthOverlay()
            }
            .disabled(workspace.selection == nil)
        }
        .resetAction(title: "Reset Depth Effects",
                     detail: "Reset Lens Blur and Atmospheric Haze to defaults.",
                     disabled: workspace.selection == nil || workspace.grade.picture.depth == nil) {
            workspace.resetDepthEffects()
        }
    }

    private var headerDetail: String? {
        if workspace.grade.picture.hasDepthEffects { return "Active" }
        return nil
    }

    private var isBusy: Bool {
        if session.analysisProgress != nil { return true }
        if case .estimating = workspace.effectiveDepthStatus { return true }
        return false
    }

    // MARK: - Status & Badges

    @ViewBuilder
    private var statusBar: some View {
        let status = workspace.effectiveDepthStatus
        VStack(alignment: .leading, spacing: 6) {
            switch status {
            case .idle:
                HStack(spacing: 6) {
                    Text(session.hasCameraAuxiliaryDepth
                         ? "Camera depth ready"
                         : (modelReady ? "On-device · Ready" : "On-device depth model required"))
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if session.hasCameraAuxiliaryDepth {
                        DepthFromCameraBadge()
                    }
                    OnDeviceBadge()
                }

            case .estimating:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                    Text("Estimating depth…")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 4)
                    OnDeviceBadge()
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Depth status")
                .accessibilityValue("Estimating depth")

            case .ready(let origin, let isFlat, let shotSummary):
                let summary: String = if let shotSummary {
                    shotSummary
                } else if workspace.isVideo {
                    "On-device · Current frame"
                } else {
                    "On-device · Ready"
                }
                HStack(spacing: 6) {
                    Text(summary)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if origin == .cameraAuxiliary {
                        DepthFromCameraBadge()
                    }
                    OnDeviceBadge()
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Depth status")
                .accessibilityValue(origin == .cameraAuxiliary ? "\(summary), From camera" : summary)

                if isFlat {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(LuttyTheme.secondary)
                            .accessibilityHidden(true)
                        Text("Scene looks mostly flat — depth separation may be subtle.")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

            case .failed(let reason):
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                        Text(reason)
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button {
                        workspace.reanalyzeDepth()
                    } label: {
                        Text("Re-analyze")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                    }
                    .buttonStyle(LuttyButtonStyle())
                    .optionTooltip("Re-analyze Depth", detail: "Run on-device depth estimation again.")
                }
            }
        }
    }

    // MARK: - Depth View Overlay

    private var depthViewRow: some View {
        LuttyPicker(
            "Depth View",
            selection: Binding(
                get: { session.overlayMode },
                set: { workspace.setDepthOverlayMode($0) }
            ),
            choices: DepthOverlayMode.allCases.map { .init($0, $0.title) }
        )
        .optionTooltip(
            "Depth View",
            detail: "Preview the estimated depth map or in-focus plane.",
            action: .toggleDepthOverlay
        )
        .accessibilityLabel("Depth overlay mode")
    }

    // MARK: - Video Depth Stabilization

    @ViewBuilder
    private var videoAnalysisSection: some View {
        if let progress = session.analysisProgress {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(progress.detail.isEmpty ? progress.stage : "\(progress.stage) · \(progress.detail)")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    LuttyIconButton(
                        title: "Cancel Depth Analysis",
                        systemImage: "xmark",
                        detail: "Stop stabilizing depth across video frames."
                    ) {
                        workspace.cancelVideoDepthAnalysis()
                    }
                }
                if let fraction = progress.fraction, fraction.isFinite {
                    ProgressView(value: min(1, max(0, fraction)))
                        .accessibilityLabel("Depth analysis progress")
                        .accessibilityValue("\(Int((min(1, max(0, fraction)) * 100).rounded())) percent")
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .accessibilityLabel("Depth analysis progress")
                        .accessibilityValue(progress.stage)
                }
            }
        } else {
            let stabilized = workspace.grade.depthMap?.track != nil
            let fullClip = workspace.isVideoDepthFullyStabilized
            HStack(spacing: 6) {
                if !stabilized {
                    Button {
                        workspace.analyzeVideoDepth(scope: .shot)
                    } label: {
                        Text("Analyze Shot")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: true))
                    .optionTooltip("Analyze Shot", detail: "Stabilize depth across the active shot to prevent focus and haze flicker.")

                    Button {
                        workspace.analyzeVideoDepth(scope: .clip)
                    } label: {
                        Text("Analyze Clip")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                    }
                    .buttonStyle(LuttyButtonStyle())
                    .optionTooltip("Analyze Whole Clip", detail: "Stabilize depth across every shot in this video clip.")
                } else {
                    if !fullClip {
                        Button {
                            workspace.analyzeVideoDepth(scope: .clip)
                        } label: {
                            Text("Analyze Clip")
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                        }
                        .buttonStyle(LuttyButtonStyle())
                        .optionTooltip("Analyze Whole Clip", detail: "Stabilize depth across the entire clip.")
                    }
                    Button {
                        workspace.analyzeVideoDepth(scope: .shot, force: true)
                    } label: {
                        Text("Re-analyze")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                    }
                    .buttonStyle(LuttyButtonStyle())
                    .optionTooltip("Re-analyze Depth", detail: "Recompute stabilized depth for the active shot.")
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Lens Blur

    private var lensBlurSection: some View {
        let blur = depth.blur
        let hasKeyframes = workspace.isVideo && !blur.keyframes.isEmpty
        let resolvedFocus = blur.resolvedFocus(
            atSourceTime: workspace.depthSourceTime(),
            depthMap: workspace.grade.depthMap,
            editedTime: workspace.overlayTime,
            timeline: workspace.grade.timeline
        )
        let focusSummaryLabel = hasKeyframes ? "Keyframed" : blur.focusMode.title
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Lens Blur")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Text("\(focusSummaryLabel) · \(Int((resolvedFocus * 100).rounded()))%")
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if blur != LensBlurSettings() {
                    LuttyIconButton(
                        title: "Reset Lens Blur",
                        systemImage: "arrow.counterclockwise",
                        detail: "Reset Lens Blur settings to defaults."
                    ) {
                        workspace.resetLensBlur()
                    }
                }
            }

            HStack(spacing: 6) {
                focusModeButton(title: "Auto", selected: !session.isPickingFocus && !hasKeyframes && blur.focusMode == .autoForeground) {
                    workspace.setLensBlurFocusMode(.autoForeground)
                }
                .optionTooltip("Auto Foreground", detail: "Automatically focus on the foreground subject.")

                focusModeButton(
                    title: session.isPickingFocus ? "Picking…" : "Pick Focus",
                    systemImage: "scope",
                    selected: session.isPickingFocus || (!hasKeyframes && blur.focusMode == .point)
                ) {
                    workspace.togglePickingDepthFocus()
                }
                .optionTooltip("Pick Focus", detail: "Click any point in the image to focus on its depth.", action: .pickFocusPoint)
                .accessibilityLabel("Pick focus point in viewer")

                focusModeButton(title: "Manual", selected: !session.isPickingFocus && !hasKeyframes && blur.focusMode == .manual) {
                    workspace.setLensBlurFocusMode(.manual)
                }
                .optionTooltip("Manual Focus", detail: "Set the focus distance directly with the Focus slider.")
            }

            LuttySlider(
                title: "Blur",
                value: workspace.lensBlurBinding(\.amount),
                range: 0...1,
                readout: blur.amount.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0,
                accessibilityTitle: "Lens blur strength",
                onEditingChanged: workspace.depthSliderEditing
            )
            .optionTooltip("Blur", detail: "Strength of out-of-focus lens blur.")

            LuttySlider(
                title: "Focus",
                value: workspace.lensBlurBinding(\.focus),
                range: 0...1,
                readout: resolvedFocus.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0.25,
                accessibilityTitle: "Focus distance",
                onEditingChanged: workspace.depthSliderEditing
            )
            .optionTooltip("Focus", detail: "Distance of the sharp focus plane from near to far.")

            LuttySlider(
                title: "Focus Range",
                value: workspace.lensBlurBinding(\.focusRange),
                range: 0...1,
                readout: blur.focusRange.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0.15,
                accessibilityTitle: "Depth of field range",
                onEditingChanged: workspace.depthSliderEditing
            )
            .optionTooltip("Focus Range", detail: "Width of the depth band kept sharp around the focus plane.")

            bokehOptionsDisclosure

            if workspace.isVideo {
                focusKeyframesRow(keyframes: blur.keyframes)
            }
        }
    }

    private var bokehOptionsDisclosure: some View {
        let blur = depth.blur
        let adjusted = blur.aperture != .circular
            || abs(blur.highlightBoost - 0.25) > 0.005
            || abs(blur.edgeProtect - 0.80) > 0.005
        return LuttyDisclosure("Bokeh Options", id: "picture.depth.bokeh",
                               detail: adjusted ? "Adjusted" : nil, level: .group) {
            VStack(alignment: .leading, spacing: 8) {
                LuttySlider(
                    title: "Highlight Boost",
                    value: workspace.lensBlurBinding(\.highlightBoost),
                    range: 0...1,
                    readout: blur.highlightBoost.formatted(.percent.precision(.fractionLength(0))),
                    resetTo: 0.25,
                    accessibilityTitle: "Bokeh highlight boost",
                    onEditingChanged: workspace.depthSliderEditing
                )
                .optionTooltip("Highlight Boost", detail: "Emphasizes bright specular highlights inside bokeh discs.")

                LuttyPicker(
                    "Aperture",
                    selection: Binding(
                        get: { depth.blur.aperture },
                        set: { workspace.setLensBlurAperture($0) }
                    ),
                    choices: ApertureShape.allCases.map { .init($0, $0.title) }
                )
                .optionTooltip("Aperture", detail: "Shape of out-of-focus bokeh highlights.")
                .accessibilityLabel("Lens aperture shape")

                LuttySlider(
                    title: "Edge Protect",
                    value: workspace.lensBlurBinding(\.edgeProtect),
                    range: 0...1,
                    readout: blur.edgeProtect.formatted(.percent.precision(.fractionLength(0))),
                    resetTo: 0.80,
                    accessibilityTitle: "Foreground edge protection",
                    onEditingChanged: workspace.depthSliderEditing
                )
                .optionTooltip("Edge Protect", detail: "Prevents background blur from bleeding across sharp foreground edges.")
            }
            .padding(.leading, 12)
        }
        .resetAction(title: "Reset Bokeh Options",
                     detail: "Reset aperture shape, highlight boost and edge protection.",
                     disabled: !workspace.canResetBokehOptions) {
            workspace.resetBokehOptions()
        }
    }

    private func focusKeyframesRow(keyframes: [DepthFocusKeyframe]) -> some View {
        let atPlayhead = workspace.depthFocusKeyframeAtPlayhead
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    workspace.upsertDepthFocusKeyframe()
                } label: {
                    Label(atPlayhead == nil ? "Add Focus Keyframe" : "Update Keyframe", systemImage: "diamond")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .lineLimit(1)
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Focus Keyframe", detail: "Record the current focus depth at the playhead to rack focus over time.")

                if atPlayhead != nil {
                    LuttyIconButton(
                        title: "Remove Focus Keyframe",
                        systemImage: "trash",
                        detail: "Delete the focus keyframe at the playhead.",
                        role: .destructive
                    ) {
                        workspace.deleteDepthFocusKeyframe()
                    }
                }
                Spacer(minLength: 0)
                if !keyframes.isEmpty {
                    Button("Clear") {
                        workspace.clearDepthFocusKeyframes()
                    }
                    .font(LuttyTheme.secondaryFont)
                    .buttonStyle(.plain)
                    .foregroundStyle(LuttyTheme.secondary)
                    .optionTooltip("Clear Keyframes", detail: "Remove all focus keyframes on this clip.")
                }
            }

            if !keyframes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(Array(keyframes.enumerated()), id: \.offset) { _, kf in
                            let selected = atPlayhead == kf
                            Button {
                                workspace.seekToDepthFocusKeyframe(kf)
                            } label: {
                                Text("\(Workspace.formatDepthTimecode(kf.sourceTime)) · \(Int((kf.focusDepth * 100).rounded()))%")
                                    .font(LuttyTheme.secondaryFont.monospacedDigit().weight(selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                                    .lineLimit(1)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: 5) }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Focus keyframe at \(Workspace.formatDepthTimecode(kf.sourceTime)), \(Int((kf.focusDepth * 100).rounded())) percent")
                        }
                    }
                }
            }
        }
    }

    // MARK: - Atmospheric Haze

    private var atmosphericHazeSection: some View {
        let haze = depth.haze
        let tintPercent = Int((haze.tint * 100).rounded())
        let tintReadout = tintPercent == 0 ? "0" : (tintPercent > 0 ? "+\(tintPercent)" : "\(tintPercent)")
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Atmospheric Haze")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if haze != AtmosphericHazeSettings() {
                    LuttyIconButton(
                        title: "Reset Atmospheric Haze",
                        systemImage: "arrow.counterclockwise",
                        detail: "Reset Atmospheric Haze settings to defaults."
                    ) {
                        workspace.resetAtmosphericHaze()
                    }
                }
            }

            LuttySlider(
                title: "Haze",
                value: workspace.atmosphericHazeBinding(\.amount),
                range: 0...1,
                readout: haze.amount.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0,
                accessibilityTitle: "Atmospheric haze amount",
                onEditingChanged: workspace.depthSliderEditing
            )
            .optionTooltip("Haze", detail: "Adds distance-based atmospheric fog in scene light.")

            LuttySlider(
                title: "Start Distance",
                value: workspace.atmosphericHazeBinding(\.startDistance),
                range: 0...1,
                readout: haze.startDistance.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0.30,
                accessibilityTitle: "Haze start distance",
                onEditingChanged: workspace.depthSliderEditing
            )
            .optionTooltip("Start Distance", detail: "Depth where atmospheric haze begins to build.")

            LuttySlider(
                title: "Falloff",
                value: workspace.atmosphericHazeBinding(\.falloff),
                range: 0...1,
                readout: haze.falloff.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0.50,
                accessibilityTitle: "Haze falloff",
                onEditingChanged: workspace.depthSliderEditing
            )
            .optionTooltip("Falloff", detail: "Controls whether haze builds gradually or concentrates in the far distance.")

            LuttySlider(
                title: "Tint",
                value: workspace.atmosphericHazeBinding(\.tint, range: -1...1),
                range: -1...1,
                readout: tintReadout,
                resetTo: 0,
                accessibilityTitle: "Haze airlight tint",
                onEditingChanged: workspace.depthSliderEditing
            )
            .optionTooltip("Tint", detail: "Color temperature of the scattered atmospheric light (cool to warm).")
        }
    }

    // MARK: - Helpers

    private func focusModeButton(
        title: String,
        systemImage: String? = nil,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11, weight: .medium))
                }
                Text(title)
                    .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 28)
            .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: 6) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Subtle Plan 94 badge marking a depth map that came directly from the photo's embedded camera auxiliary data.
private struct DepthFromCameraBadge: View {
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "camera")
            Text("From camera")
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(LuttyTheme.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(LuttyTheme.raised, in: Capsule())
        .overlay(Capsule().strokeBorder(LuttyTheme.divider, lineWidth: 1))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("From camera. Embedded camera depth.")
        .optionTooltip("From Camera", detail: "This depth map was captured by the camera and embedded in the photo.")
    }
}

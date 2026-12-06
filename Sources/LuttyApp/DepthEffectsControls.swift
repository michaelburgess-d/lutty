import LuttyCore
import SwiftUI

/// Picture › Depth Effects inspector section (`id: "picture.depth"`).
/// Staged disclosure (UX-066): leads with simple Background Blur (`Off | Light | Strong`) and Atmospheric Haze
/// (`Amount`) ahead of a nested `Fine-Tune` disclosure, plus Cinematic Focus on Cinematic-mode clips (`UX-253`).
/// Video depth analysis buttons appear only on video clips once Blur or Haze > 0 (`UX-066`, `UX-067`).
struct DepthEffectsControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session: DepthSession
    @ObservedObject private var models: ModelStoreController
    @ObservedObject private var tutorials: GuidedTutorials

    init(workspace: Workspace) {
        self.workspace = workspace
        _session = ObservedObject(wrappedValue: workspace.depthSession)
        _models = ObservedObject(wrappedValue: workspace.models)
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    private var expectsDepthTutorial: Bool {
        guard let expected = tutorials.expected else { return false }
        return expected == .depthPickFocus || expected == .depthBlur || expected == .depthHaze
    }

    private var activeDepthDownloadTarget: TutorialTarget? {
        guard showsDownloadPrompt, let expected = tutorials.expected else { return nil }
        switch expected {
        case .depthPickFocus, .depthBlur, .depthHaze:
            return expected
        default:
            return nil
        }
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

    private var showsVideoAnalysis: Bool {
        guard workspace.isVideo else { return false }
        return depth.blur.amount > 0
            || depth.haze.amount > 0
            || session.analysisProgress != nil
            || workspace.grade.depthMap?.track != nil
    }

    private var revealsFineTune: Bool {
        session.isPickingFocus
            || depth.blur.focusMode == .manual
            || depth.blur.focusMode == .point
            || tutorials.expected == .depthPickFocus
            || tutorials.expected == .depthBlur
    }

    var body: some View {
        LuttyDisclosure("Depth Effects", id: "picture.depth", systemImage: "camera.aperture",
                        detail: headerDetail, busy: isBusy, revealed: expectsDepthTutorial) {
            VStack(alignment: .leading, spacing: 10) {
                if session.cinematicFocus.isCinematicClip {
                    cinematicFocusGroup
                    Divider().overlay(LuttyTheme.divider)
                }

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
                    .tutorialTarget(activeDepthDownloadTarget)
                }

                // Level 1 (UX-066): simple task rows up front
                stagedBackgroundBlurRow
                stagedAtmosphericHazeRow

                if showsVideoAnalysis {
                    Divider().overlay(LuttyTheme.divider)
                    videoAnalysisSection
                }

                // Level 2 (UX-066): advanced Focus, Focus Range, Bokeh Options, Depth View, and Haze tuning
                fineTuneDisclosure
            }
            .disabled(workspace.selection == nil)
            .task { await models.refreshIfNeeded() }
            .task(id: workspace.selection) { await workspace.refreshCinematicFocusAvailability() }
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
        .helpTopic("depth-blur-haze")
        .resetAction(title: "Reset Depth Effects",
                     detail: "Reset Lens Blur and Atmospheric Haze to defaults.",
                     target: "off",
                     disabled: workspace.selection == nil || workspace.grade.picture.depth == nil) {
            workspace.resetDepthEffects()
        }
    }

    // MARK: - UXP-3 Header Summary (UX-068, UX-253)

    private var headerDetail: String? {
        guard workspace.selection != nil else { return nil }
        var parts: [String] = []
        if session.cinematicFocus.isCinematicClip && session.cinematicFocus.isEdited {
            parts.append(session.cinematicFocus.headerSummary)
        }
        if workspace.grade.picture.hasDepthEffects {
            let d = depth
            if !d.blur.isIdentity {
                parts.append("Blur \(d.blur.amount.formatted(.percent.precision(.fractionLength(0))))")
            }
            if !d.haze.isIdentity {
                parts.append(d.blur.isIdentity
                    ? "Haze \(d.haze.amount.formatted(.percent.precision(.fractionLength(0))))"
                    : "Haze")
            }
        }
        return EditSummaryGenerator.formatValues(parts)?.text
    }

    private var isBusy: Bool {
        if session.analysisProgress != nil { return true }
        if case .estimating = workspace.effectiveDepthStatus { return true }
        return false
    }

    // MARK: - Cinematic Focus (UX-253, hidden completely on non-Cinematic media)

    private var cinematicFocusGroup: some View {
        let cf = session.cinematicFocus
        let range = cf.apertureRange
        let recordedFraction = min(1, max(0, (cf.recordedAperture - range.lowerBound)
            / max(0.01, range.upperBound - range.lowerBound)))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Cinematic Focus")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .accessibilityAddTraits(.isHeader)
                Text("From camera")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background { LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.badgeCornerRadius) }
                Spacer(minLength: 4)
                Text(cf.headerSummary)
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 6) {
                Button {
                    workspace.toggleChoosingCinematicFocus()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "viewfinder.circle")
                            .accessibilityHidden(true)
                        Text(cf.isPickingSubject ? "Picking Subject…" : "Choose Focus Subject")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(LuttyButtonStyle(prominent: cf.isPickingSubject))
                .optionTooltip(
                    "Choose Focus Subject",
                    detail: "Click a subject on the video canvas to focus on it from the playhead forward."
                )

                Button("Revert to Recorded Focus") {
                    workspace.revertCinematicFocusToRecorded()
                }
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .buttonStyle(LuttyButtonStyle())
                .disabled(!cf.isEdited)
                .optionTooltip(
                    "Revert to Recorded Focus",
                    detail: cf.isEdited
                        ? "Restores the camera's recorded focus decisions and aperture. ⌘Z undoes."
                        : "Nothing to reset"
                )
            }

            VStack(alignment: .leading, spacing: 2) {
                LuttySliderHeader(title: "Aperture", value: cf.formattedAperture)
                ZStack(alignment: .leading) {
                    Slider(
                        value: Binding(
                            get: { session.cinematicFocus.aperture },
                            set: { workspace.setCinematicAperture($0) }
                        ),
                        in: range,
                        step: 0.1
                    ) {
                        Text("Cinematic Aperture")
                    }
                    .labelsHidden()
                    .accessibilityValue(cf.formattedAperture)

                    // Subtle tick marking the camera's recorded aperture along the track (UX-253).
                    GeometryReader { geo in
                        Rectangle()
                            .fill(LuttyTheme.accent.opacity(0.85))
                            .frame(width: 2, height: 8)
                            .position(
                                x: 8 + max(0, geo.size.width - 16) * recordedFraction,
                                y: geo.size.height / 2
                            )
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .frame(height: 20)
            }
            .optionTooltip(
                "Aperture",
                detail: "Adjust simulated depth-of-field f-stop. The tick marks the camera's recorded f/\(String(format: "%.1f", cf.recordedAperture)) aperture."
            )
        }
    }

    // MARK: - Staged Level 1 Controls (UX-066)

    private var stagedBackgroundBlurRow: some View {
        let blur = depth.blur
        let matched = BackgroundBlurPreset.matching(amount: blur.amount)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("Background Blur")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if blur.amount > 0 {
                    Text(blur.amount.formatted(.percent.precision(.fractionLength(0))))
                        .font(LuttyTheme.secondaryFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }
            HStack(spacing: 4) {
                ForEach(BackgroundBlurPreset.allCases) { preset in
                    let selected = matched == preset
                    Button {
                        workspace.setBackgroundBlurPreset(preset)
                    } label: {
                        Text(preset.title)
                            .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: LuttyTheme.segmentMinHeight)
                            .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: LuttyTheme.fieldCornerRadius) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Background Blur, \(preset.title)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .optionTooltip(
                        "Background Blur — \(preset.title)",
                        detail: preset == .off
                            ? "Turn background blur off."
                            : "Apply \(preset.title.lowercased()) (\(Int((preset.amount * 100).rounded()))%) background blur focused on the foreground subject."
                    )
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Background Blur")
        }
    }

    private var stagedAtmosphericHazeRow: some View {
        let haze = depth.haze
        return VStack(alignment: .leading, spacing: 4) {
            Text("Atmospheric Haze")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityAddTraits(.isHeader)
            LuttySlider(
                title: "Amount",
                value: workspace.atmosphericHazeBinding(\.amount),
                range: 0...1,
                readout: haze.amount.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0,
                accessibilityTitle: "Atmospheric haze amount",
                onEditingChanged: { editing in
                    workspace.depthSliderEditing(editing)
                    if !editing && workspace.grade.picture.effectiveDepth.haze.amount > 0 {
                        workspace.tutorials.perform(.depthHaze)
                    }
                }
            )
            .optionTooltip("Atmospheric Haze", detail: "Adds distance-based atmospheric fog in scene light.")
        }
        .tutorialTarget(.depthHaze, enabled: !showsDownloadPrompt)
    }

    // MARK: - Status & Badges

    /// Engine detail for the shared status row's `OnDeviceBadge` tooltip (UX-201).
    private var badgeDetail: String {
        "Depth is estimated by the Depth Anything V2 model."
    }

    private var cameraBadgeDetail: String {
        "This depth map was captured by the camera and embedded in the photo."
    }

    @ViewBuilder
    private var statusBar: some View {
        let status = workspace.effectiveDepthStatus
        VStack(alignment: .leading, spacing: 6) {
            if let input = AnalysisStatusInput(depthStatus: status, modelReady: modelReady,
                                               hasCameraDepth: session.hasCameraAuxiliaryDepth,
                                               isVideo: workspace.isVideo) {
                AnalysisInspectorStatusRow(input: input, actions: statusActions(for: status),
                                           badgeDetail: badgeDetail, cameraBadgeDetail: cameraBadgeDetail)
            } else {
                LuttyEmptyState("Download the On-Device depth model to estimate depth for Lens Blur and Atmospheric Haze.",
                                title: "Depth model required") {
                    HStack(spacing: 6) {
                        Button {
                            session.showDownloadPrompt = true
                        } label: {
                            Text("Download Model…")
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: true))
                        .accessibilityLabel("Download depth model")
                        .optionTooltip("Download Depth Model",
                                       detail: "Download the On-Device depth model used by Lens Blur and Atmospheric Haze.")
                        Spacer(minLength: 4)
                        OnDeviceBadge(detail: badgeDetail)
                    }
                }
            }

            if case .ready(_, true, _) = status {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                    Text("Scene looks mostly flat — depth separation may be subtle.")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func statusActions(for status: DepthStatus) -> AnalysisStatusActions {
        switch status {
        case .failed:
            AnalysisStatusActions(retry: { workspace.reanalyzeDepth() })
        case .ready:
            // Video keeps its shot/clip re-analyse buttons in `videoAnalysisSection` below.
            workspace.isVideo ? AnalysisStatusActions()
                : AnalysisStatusActions(reanalyse: { workspace.reanalyzeDepth() })
        case .idle, .estimating:
            AnalysisStatusActions()
        }
    }

    // MARK: - Video Depth Stabilisation (Video only, shown when Blur or Haze > 0; UX-066, UX-067)

    @ViewBuilder
    private var videoAnalysisSection: some View {
        if let progress = session.analysisProgress {
            // The status row directly above already carries the badge, so this progress row hides its own.
            AnalysisInspectorStatusRow(
                input: AnalysisStatusInput(depthProgress: progress),
                actions: AnalysisStatusActions(cancel: { workspace.cancelVideoDepthAnalysis() }),
                showsOnDeviceBadge: false,
                badgeDetail: badgeDetail,
                showsIndeterminateBar: true
            )
        } else {
            let stabilised = workspace.grade.depthMap?.track != nil
            let fullClip = workspace.isVideoDepthFullyStabilized
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if !stabilised {
                        Button {
                            workspace.analyzeVideoDepth(scope: .shot)
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Analyse Shot")
                                    .font(LuttyTheme.secondaryFont.weight(.medium))
                                Text("Faster; may flicker at cuts.")
                                    .font(LuttyTheme.captionFont)
                                    .foregroundStyle(LuttyTheme.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: true))
                        .optionTooltip("Analyse Shot", detail: "Faster; may flicker at cuts. Stabilises depth across the active shot.")

                        Button {
                            workspace.analyzeVideoDepth(scope: .clip)
                        } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Analyse Clip")
                                    .font(LuttyTheme.secondaryFont.weight(.medium))
                                Text("Steadier across cuts.")
                                    .font(LuttyTheme.captionFont)
                                    .foregroundStyle(LuttyTheme.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(LuttyButtonStyle())
                        .optionTooltip("Analyse Clip", detail: "Steadier across cuts. Stabilises depth across every shot in this video clip.")
                    } else {
                        if !fullClip {
                            Button {
                                workspace.analyzeVideoDepth(scope: .clip)
                            } label: {
                                Text("Analyse Clip")
                                    .font(LuttyTheme.secondaryFont.weight(.medium))
                            }
                            .buttonStyle(LuttyButtonStyle())
                            .optionTooltip("Analyse Clip", detail: "Steadier across cuts. Stabilises depth across the entire clip.")
                        }
                        Button {
                            workspace.analyzeVideoDepth(scope: .shot, force: true)
                        } label: {
                            Text("Reanalyse")
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                        }
                        .buttonStyle(LuttyButtonStyle())
                        .optionTooltip("Reanalyse Depth", detail: "Recompute stabilised depth for the active shot.")
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    // MARK: - Staged Level 2: Fine-Tune Disclosure (UX-066)

    private var fineTuneDisclosure: some View {
        let blur = depth.blur
        let haze = depth.haze
        let fineTuned = blur.focusMode != .autoForeground
            || abs(blur.focusRange - 0.15) > 0.005
            || !blur.keyframes.isEmpty
            || workspace.canResetBokehOptions
            || abs(haze.startDistance - 0.30) > 0.005
            || abs(haze.falloff - 0.50) > 0.005
            || abs(haze.tint) > 0.005
        return LuttyDisclosure(
            "Fine-Tune",
            id: "picture.depth.fineTune",
            detail: fineTuned ? "Adjusted" : nil,
            level: .group,
            revealed: revealsFineTune
        ) {
            VStack(alignment: .leading, spacing: 10) {
                depthViewRow
                Divider().overlay(LuttyTheme.divider)
                lensBlurFineTuneSection
                Divider().overlay(LuttyTheme.divider)
                hazeFineTuneSection
            }
            .padding(.leading, 12)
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

    // MARK: - Lens Blur Fine-Tune

    private var lensBlurFineTuneSection: some View {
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
                LuttyIconButton(
                    title: "Reset Lens Blur",
                    systemImage: "arrow.counterclockwise",
                    detail: blur == LensBlurSettings() ? "Nothing to reset" : "Reset Lens Blur settings to defaults."
                ) {
                    workspace.resetLensBlur()
                }
                .disabled(blur == LensBlurSettings())
            }

            HStack(spacing: 6) {
                focusModeButton(title: "Auto Focus", selected: !session.isPickingFocus && !hasKeyframes && blur.focusMode == .autoForeground) {
                    workspace.setLensBlurFocusMode(.autoForeground)
                }
                .optionTooltip("Auto Foreground Focus", detail: "Automatically focus on the foreground subject.")

                focusModeButton(
                    title: session.isPickingFocus ? "Picking…" : "Pick Focus",
                    systemImage: "scope",
                    selected: session.isPickingFocus || (!hasKeyframes && blur.focusMode == .point)
                ) {
                    workspace.togglePickingDepthFocus()
                }
                .optionTooltip("Pick Focus", detail: "Click any point in the image to focus on its depth.", action: .pickFocusPoint)
                .accessibilityLabel("Pick focus point in viewer")
                .tutorialTarget(.depthPickFocus, enabled: !showsDownloadPrompt)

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
                onEditingChanged: { editing in
                    workspace.depthSliderEditing(editing)
                    if !editing && workspace.grade.picture.effectiveDepth.blur.amount > 0 {
                        workspace.tutorials.perform(.depthBlur)
                    }
                }
            )
            .optionTooltip("Blur", detail: "Fine control over out-of-focus lens blur strength.")
            .tutorialTarget(.depthBlur, enabled: !showsDownloadPrompt)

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

            // Video-only focus keyframes (omitted on stills, UX-067)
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
                .optionTooltip("Highlight Boost", detail: "Emphasises bright specular highlights inside bokeh discs.")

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
                     target: "default bokeh options",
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
                LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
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
                                .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: LuttyTheme.badgeCornerRadius) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Focus keyframe at \(Workspace.formatDepthTimecode(kf.sourceTime)), \(Int((kf.focusDepth * 100).rounded())) percent")
                    }
                }
            }
        }
    }

    // MARK: - Atmospheric Haze Fine-Tune

    private var hazeFineTuneSection: some View {
        let haze = depth.haze
        let tintPercent = Int((haze.tint * 100).rounded())
        let tintReadout = tintPercent == 0 ? "0" : (tintPercent > 0 ? "+\(tintPercent)" : "\(tintPercent)")
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Haze Tuning")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                LuttyIconButton(
                    title: "Reset Atmospheric Haze",
                    systemImage: "arrow.counterclockwise",
                    detail: haze == AtmosphericHazeSettings() ? "Nothing to reset" : "Reset Atmospheric Haze settings to defaults."
                ) {
                    workspace.resetAtmosphericHaze()
                }
                .disabled(haze == AtmosphericHazeSettings())
            }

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
            .optionTooltip("Tint", detail: "Colour temperature of the scattered atmospheric light (cool to warm).")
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
                        .font(LuttyTheme.captionFont.weight(.medium))
                }
                Text(title)
                    .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: LuttyTheme.segmentMinHeight)
            .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

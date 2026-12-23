import LuttyCore
import SwiftUI

/// Styles › TouchUp › Depth Effects inspector section (`id: "picture.depth"`).
/// Two groups and no deeper level: Background Blur (`Off | Light | Strong`, then amount, focus and shape) and Haze.
/// Video depth analysis buttons appear only on video clips once Blur or Haze > 0 (`UX-066`, `UX-067`).
struct DepthEffectsControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session: DepthSession
    @ObservedObject private var models: ModelStoreController
    @ObservedObject private var tutorials: GuidedTutorials
    @Environment(\.luttyCaptureSession) private var captureSession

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

    var body: some View {
        LuttyDisclosure("Depth Effects", id: "picture.depth", systemImage: "camera.aperture",
                        detail: headerDetail, busy: isBusy, revealed: expectsDepthTutorial) {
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
                    .tutorialTarget(activeDepthDownloadTarget)
                }

                backgroundBlurGroup
                hazeGroup

                if showsVideoAnalysis {
                    LuttyDivider()
                    videoAnalysisSection
                }

                if showsLookDepthMaskLink {
                    lookDepthMaskCrossLink
                }
            }
            .disabled(workspace.selection == nil)
            .task { await models.refreshIfNeeded() }
            .onAppear { openBlurOnFirstVisit() }
        }
        .accessory {
            LuttyIconMenu(
                title: "Depth Overlay",
                systemImage: session.overlayMode == .off ? "square.3.layers.3d" : "square.3.layers.3d.top.filled",
                detail: "Show how far away each part of the picture is, or what is in focus.",
                shortcut: .toggleDepthOverlay
            ) {
                ForEach(DepthOverlayMode.allCases, id: \.self) { mode in
                    Button {
                        workspace.setDepthOverlayMode(mode)
                    } label: {
                        if session.overlayMode == mode {
                            Label(mode.title, systemImage: "checkmark")
                        } else {
                            Text(mode.title)
                        }
                    }
                }
            }
            .disabled(workspace.selection == nil)
        }
        .resetAction(title: "Reset Depth Effects",
                     detail: "Turn off background blur and haze.",
                     target: "off",
                     disabled: workspace.selection == nil || workspace.grade.picture.depth == nil) {
            workspace.resetDepthEffects()
        }
        .compareAction(
            active: workspace.activeSectionCompare == .depthEffects,
            disabled: workspace.selection == nil || !workspace.grade.picture.hasDepthEffects,
            help: "Toggle Before/After for Depth Effects."
        ) {
            workspace.toggleSectionCompare(.depthEffects)
        }
    }

    /// Background Blur is what most people open Depth Effects for, so it starts open. Once either group has a saved
    /// choice, that choice wins.
    private func openBlurOnFirstVisit() {
        guard !captureSession else { return }
        let settings = LuttySettings.shared
        let saved = settings.collapsedSections.union(settings.expandedSections)
        guard saved.isDisjoint(with: ["picture.depth.blur", "picture.depth.haze"]) else { return }
        settings.setSections(["picture.depth.blur"], expanded: true)
    }

    // MARK: - UXP-3 Header Summary (UX-068)

    private var headerDetail: String? {
        guard workspace.selection != nil else { return nil }
        var parts: [String] = []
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

    // MARK: - Background Blur

    private static let blurIsOffReason = "Turn on background blur first."

    /// Pick Focus stays available with blur off, because picking a subject also turns blur on.
    private var backgroundBlurGroup: some View {
        let blur = depth.blur
        let blurIsOff = blur.amount <= 0
        let focusReason = blurIsOff ? Self.blurIsOffReason : nil
        return LuttyDisclosure(
            "Background Blur",
            id: "picture.depth.blur",
            detail: blurIsOff ? nil : blur.amount.formatted(.percent.precision(.fractionLength(0))),
            level: .group,
            revealed: session.isPickingFocus
                || tutorials.expected == .depthPickFocus
                || tutorials.expected == .depthBlur
        ) {
            VStack(alignment: .leading, spacing: 8) {
                blurPresetRow
                blurAmountRow
                focusModeRow(disabledReason: focusReason)
                focusSliders(disabledReason: focusReason)
                blurShapeControls(disabledReason: focusReason)
                // Video-only focus keyframes (omitted on stills, UX-067)
                if workspace.isVideo {
                    focusKeyframesRow(keyframes: blur.keyframes)
                        .luttyDisabled(reason: focusReason)
                }
            }
        }
        .resetAction(title: "Reset Background Blur",
                     detail: "Turn blur off and reset its focus and shape.",
                     target: "off",
                     disabled: workspace.selection == nil || blur == LensBlurSettings()) {
            workspace.resetLensBlur()
        }
    }

    private var blurPresetRow: some View {
        let matched = BackgroundBlurPreset.matching(amount: depth.blur.amount)
        return LuttySegments(
            title: "Background Blur",
            selection: Binding<BackgroundBlurPreset?>(
                get: { matched },
                set: { if let preset = $0 { workspace.setBackgroundBlurPreset(preset) } }
            ),
            choices: BackgroundBlurPreset.allCases.map { LuttyChoice($0, $0.title) },
            showsTitle: true,
            detail: { preset in
                guard let preset else { return "" }
                return preset == .off
                    ? "Turn background blur off."
                    : "Keep the subject sharp and blur the background by \(Int((preset.amount * 100).rounded()))%."
            }
        )
    }

    private var blurAmountRow: some View {
        LuttySlider(
            title: "Amount",
            value: workspace.lensBlurBinding(\.amount),
            range: 0...1,
            readout: depth.blur.amount.formatted(.percent.precision(.fractionLength(0))),
            resetTo: 0,
            accessibilityTitle: "Background blur amount",
            onEditingChanged: { editing in
                workspace.depthSliderEditing(editing)
                if !editing && workspace.grade.picture.effectiveDepth.blur.amount > 0 {
                    workspace.tutorials.perform(.depthBlur)
                }
            }
        )
        .optionTooltip("Blur Amount", detail: "How soft everything outside the focus range looks.")
        .tutorialTarget(.depthBlur, enabled: !showsDownloadPrompt)
    }

    private func focusModeRow(disabledReason: String?) -> some View {
        let blur = depth.blur
        let hasKeyframes = workspace.isVideo && !blur.keyframes.isEmpty
        let settled = !session.isPickingFocus && !hasKeyframes && disabledReason == nil
        return HStack(spacing: 6) {
            focusModeButton(title: "Auto Focus", selected: settled && blur.focusMode == .autoForeground) {
                workspace.setLensBlurFocusMode(.autoForeground)
            }
            .optionTooltip("Auto Focus", detail: "Focus on whatever is nearest the camera.")
            .luttyDisabled(reason: disabledReason)

            focusModeButton(
                title: session.isPickingFocus ? "Picking…" : "Pick Focus",
                systemImage: "scope",
                selected: session.isPickingFocus || (settled && blur.focusMode == .point)
            ) {
                workspace.togglePickingDepthFocus()
            }
            .optionTooltip("Pick Focus", detail: "Click what should be sharp. Turns on blur if it’s off.", action: .pickFocusPoint)
            .accessibilityLabel("Pick focus point in viewer")
            .tutorialTarget(.depthPickFocus, enabled: !showsDownloadPrompt)

            focusModeButton(title: "Manual", selected: settled && blur.focusMode == .manual) {
                workspace.setLensBlurFocusMode(.manual)
            }
            .optionTooltip("Manual Focus", detail: "Set the distance yourself with the Focus slider.")
            .luttyDisabled(reason: disabledReason)
        }
    }

    private func focusSliders(disabledReason: String?) -> some View {
        let blur = depth.blur
        let resolvedFocus = blur.resolvedFocus(
            atSourceTime: workspace.depthSourceTime(),
            depthMap: workspace.grade.depthMap,
            editedTime: workspace.overlayTime,
            timeline: workspace.grade.timeline
        )
        return VStack(alignment: .leading, spacing: 8) {
            LuttySlider(
                title: "Focus",
                value: workspace.lensBlurBinding(\.focus),
                range: 0...1,
                readout: resolvedFocus.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0.25,
                accessibilityTitle: "Focus distance",
                onEditingChanged: workspace.depthSliderEditing
            )
            .optionTooltip("Focus", detail: "The distance that is sharp, from near (0%) to far (100%).")

            LuttySlider(
                title: "Range",
                value: workspace.lensBlurBinding(\.focusRange),
                range: 0...1,
                readout: blur.focusRange.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0.15,
                accessibilityTitle: "Focus range",
                onEditingChanged: workspace.depthSliderEditing
            )
            .optionTooltip("Focus Range", detail: "How much in front of and behind the focus distance stays sharp.")
        }
        .luttyDisabled(reason: disabledReason)
    }

    private func blurShapeControls(disabledReason: String?) -> some View {
        let blur = depth.blur
        return VStack(alignment: .leading, spacing: 8) {
            LuttyPicker(
                "Shape",
                selection: Binding(
                    get: { depth.blur.aperture },
                    set: { workspace.setLensBlurAperture($0) }
                ),
                choices: ApertureShape.allCases.map { .init($0, $0.title) }
            )
            .optionTooltip("Shape", detail: "The shape that blurred lights take.")
            .accessibilityLabel("Shape of blurred lights")

            LuttySlider(
                title: "Highlights",
                value: workspace.lensBlurBinding(\.highlightBoost),
                range: 0...1,
                readout: blur.highlightBoost.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0.25,
                accessibilityTitle: "Blurred highlight brightness",
                onEditingChanged: workspace.depthSliderEditing
            )
            .optionTooltip("Highlights", detail: "How brightly lights glow in the blurred area.")

            LuttySlider(
                title: "Edge Protection",
                value: workspace.lensBlurBinding(\.edgeProtect),
                range: 0...1,
                readout: blur.edgeProtect.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0.80,
                accessibilityTitle: "Subject edge protection",
                onEditingChanged: workspace.depthSliderEditing
            )
            .optionTooltip("Edge Protection", detail: "Stops the blur from spreading over the edges of the subject.")
        }
        .luttyDisabled(reason: disabledReason)
    }

    // MARK: - Haze

    private var hazeGroup: some View {
        let haze = depth.haze
        let tintPercent = Int((haze.tint * 100).rounded())
        return LuttyDisclosure(
            "Haze",
            id: "picture.depth.haze",
            detail: haze.amount > 0 ? haze.amount.formatted(.percent.precision(.fractionLength(0))) : nil,
            level: .group,
            revealed: tutorials.expected == .depthHaze
        ) {
            VStack(alignment: .leading, spacing: 8) {
                LuttySlider(
                    title: "Amount",
                    value: workspace.atmosphericHazeBinding(\.amount),
                    range: 0...1,
                    readout: haze.amount.formatted(.percent.precision(.fractionLength(0))),
                    resetTo: 0,
                    accessibilityTitle: "Haze amount",
                    onEditingChanged: { editing in
                        workspace.depthSliderEditing(editing)
                        if !editing && workspace.grade.picture.effectiveDepth.haze.amount > 0 {
                            workspace.tutorials.perform(.depthHaze)
                        }
                    }
                )
                .optionTooltip("Haze Amount", detail: "Adds mist that gets thicker with distance.")
                .tutorialTarget(.depthHaze, enabled: !showsDownloadPrompt)

                VStack(alignment: .leading, spacing: 8) {
                    LuttySlider(
                        title: "Start",
                        value: workspace.atmosphericHazeBinding(\.startDistance),
                        range: 0...1,
                        readout: haze.startDistance.formatted(.percent.precision(.fractionLength(0))),
                        resetTo: 0.30,
                        accessibilityTitle: "Haze start distance",
                        onEditingChanged: workspace.depthSliderEditing
                    )
                    .optionTooltip("Start", detail: "How far away the haze begins.")

                    LuttySlider(
                        title: "Falloff",
                        value: workspace.atmosphericHazeBinding(\.falloff),
                        range: 0...1,
                        readout: haze.falloff.formatted(.percent.precision(.fractionLength(0))),
                        resetTo: 0.50,
                        accessibilityTitle: "Haze falloff",
                        onEditingChanged: workspace.depthSliderEditing
                    )
                    .optionTooltip("Falloff", detail: "Whether haze builds up gradually or mostly in the far distance.")

                    LuttySlider(
                        title: "Tint",
                        value: workspace.atmosphericHazeBinding(\.tint, range: -1...1),
                        range: -1...1,
                        readout: tintPercent > 0 ? "+\(tintPercent)%" : "\(tintPercent)%",
                        resetTo: 0,
                        accessibilityTitle: "Haze tint",
                        onEditingChanged: workspace.depthSliderEditing
                    )
                    .optionTooltip("Tint", detail: "Makes the haze cooler (left) or warmer (right).")
                }
                .luttyDisabled(reason: haze.amount > 0 ? nil : "Raise the haze amount first.")
            }
        }
        .resetAction(title: "Reset Haze",
                     detail: "Turn haze off and reset its distance and tint.",
                     target: "off",
                     disabled: workspace.selection == nil || haze == AtmosphericHazeSettings()) {
            workspace.resetAtmosphericHaze()
        }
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
            } else if !showsDownloadPrompt {
                LuttyEmptyState("Background blur and haze need a small model that works out how far away things are. It runs on this Mac.",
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
                                       detail: "Download the model that background blur and haze need. It runs on this Mac.")
                        Spacer(minLength: 4)
                        OnDeviceBadge(detail: badgeDetail)
                    }
                }
            }

            if case .ready(_, true, _) = status {
                LuttyBanner(severity: .info, message: "This picture has little depth, so the effect may be subtle.",
                            dismissal: .whileTrue("Shown while this picture is selected."))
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

    // MARK: - Video Depth Stabilisation (video only, shown when Blur or Haze > 0; UX-066, UX-067)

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
                            Text("Analyse Shot")
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: !showsDownloadPrompt))
                        .optionTooltip("Analyse Shot", detail: "Steadies blur and haze in this shot. Faster, but may flicker at cuts.")

                        Button {
                            workspace.analyzeVideoDepth(scope: .clip)
                        } label: {
                            Text("Analyse Clip")
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(LuttyButtonStyle())
                        .optionTooltip("Analyse Clip", detail: "Steadies blur and haze in the whole clip. Slower, and smoother across cuts.")
                    } else {
                        if !fullClip {
                            Button {
                                workspace.analyzeVideoDepth(scope: .clip)
                            } label: {
                                Text("Analyse Clip")
                                    .font(LuttyTheme.secondaryFont.weight(.medium))
                            }
                            .buttonStyle(LuttyButtonStyle())
                            .optionTooltip("Analyse Clip", detail: "Steadies blur and haze in the whole clip, and across cuts.")
                        }
                        Button {
                            workspace.analyzeVideoDepth(scope: .shot, force: true)
                        } label: {
                            Text("Reanalyse")
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                        }
                        .buttonStyle(LuttyButtonStyle())
                        .optionTooltip("Reanalyse Depth", detail: "Work out the depth of this shot again.")
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    // MARK: - Focus Keyframes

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
                .optionTooltip("Focus Keyframe", detail: "Save the focus distance at the playhead. Add more to move focus over time.")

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
                    .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                    .optionTooltip("Clear Keyframes", detail: "Remove all focus keyframes on this clip.")
                }
            }

            if !keyframes.isEmpty {
                let maxVisible = 8
                let visibleKeyframes: [DepthFocusKeyframe] = {
                    guard keyframes.count > maxVisible else { return keyframes }
                    if let current = atPlayhead, !keyframes.suffix(maxVisible).contains(current) {
                        return [current] + Array(keyframes.filter { $0 != current }.suffix(maxVisible - 1))
                    }
                    return Array(keyframes.suffix(maxVisible))
                }()
                let hiddenCount = max(0, keyframes.count - visibleKeyframes.count)
                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    ForEach(Array(visibleKeyframes.enumerated()), id: \.offset) { _, kf in
                        let selected = atPlayhead == kf
                        let tc = Workspace.formatDepthTimecode(kf.sourceTime)
                        let pct = Int((kf.focusDepth * 100).rounded())
                        LuttyChip(
                            "\(tc) · \(pct)%",
                            detail: "Jump to focus keyframe at \(tc).",
                            isSelected: selected
                        ) {
                            workspace.seekToDepthFocusKeyframe(kf)
                        }
                        .accessibilityLabel("Focus keyframe at \(tc), \(pct) percent")
                    }
                }
                if hiddenCount > 0 {
                    LuttyRowNote("+\(hiddenCount) more keyframes on timeline", font: LuttyTheme.captionFont)
                }
            }
        }
    }

    private var showsLookDepthMaskLink: Bool {
        guard workspace.selection != nil else { return false }
        if workspace.grade.picture.hasDepthEffects
            || workspace.grade.depthMap != nil
            || session.hasCameraAuxiliaryDepth {
            return true
        }
        if case .ready = workspace.effectiveDepthStatus { return true }
        return modelReady
    }

    private var lookDepthMaskCrossLink: some View {
        VStack(alignment: .leading, spacing: 4) {
            LuttyDivider()
            Button("Add a Depth Mask in Look") {
                workspace.page = .looks
            }
            .font(LuttyTheme.captionFont.weight(.semibold))
            .buttonStyle(LuttyLinkButtonStyle())
            .optionTooltip("Go to Look", detail: "Adjust just the foreground or background.")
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

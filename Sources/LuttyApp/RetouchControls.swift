import LuttyCore
import SwiftUI

/// Styles › TouchUp › Retouch. Expanding the section never enters Retouch automatically (UX-066, UXP-1/UXP-4):
/// click Start Retouching (H) to enter, and Done or Esc to return to the calm TouchUp view.
/// The grouped Retouch history list remains visible whenever the section is expanded, even when the tool is inactive.
struct RetouchControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session: RetouchSession
    @ObservedObject private var settings = LuttySettings.shared
    @ObservedObject private var tutorials: GuidedTutorials

    @StateObject private var uiState = UIState()

    private final class UIState: ObservableObject {
        @Published var lastRemoveTool: RetouchToolKind = .spotHeal
        @Published var lastCloneTool: RetouchToolKind = .heal
        @Published var lastSkinTool: RetouchToolKind = .smooth
        @Published var expandedGroups: Set<RetouchHistoryGroup> = []
        @Published var showAllInGroups: Set<RetouchHistoryGroup> = []
    }

    /// The 3 plain-English pixel-repair modes in `Styles › TouchUp › Retouch` (Plan 108).
    private enum RetouchMode: String, CaseIterable, Identifiable, Hashable {
        case remove
        case cloneAndRepair
        case skinAndEyes

        var id: Self { self }

        var title: String {
            switch self {
            case .remove: "Remove"
            case .cloneAndRepair: "Clone & Repair"
            case .skinAndEyes: "Skin & Eyes"
            }
        }

        var tooltip: String {
            switch self {
            case .remove: "Paint over a spot, circle something with Patch, or let Find Dust look for marks."
            case .cloneAndRepair: "Choose a clean area to copy from, then paint over the problem."
            case .skinAndEyes: "Soften skin while keeping its texture, or fix red-eye."
            }
        }

        static func matching(_ tool: RetouchToolKind) -> RetouchMode {
            switch tool {
            case .spotHeal, .patch: .remove
            case .heal, .clone: .cloneAndRepair
            case .smooth, .redEye: .skinAndEyes
            default: .remove
            }
        }
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        _session = ObservedObject(wrappedValue: workspace.retouchSession)
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    /// True while the TouchUp tutorial waits on a Retouch control, so the section opens for it.
    private var expectsRetouchTutorial: Bool {
        switch tutorials.expected {
        case .startRetouch, .retouchHeal, .sectionCompare: true
        default: false
        }
    }

    private var activeMode: RetouchMode {
        RetouchMode.matching(workspace.retouchBrush.tool)
    }

    private var totalEditCount: Int {
        workspace.grade.retouch.count + workspace.grade.retouchOperations.count
    }

    private var sectionDetail: String? {
        guard totalEditCount > 0 else { return nil }
        return totalEditCount == 1 ? "1 edit" : "\(totalEditCount) edits"
    }

    var body: some View {
        LuttyDisclosure("Retouch", id: "picture.retouch", systemImage: "bandage",
                        detail: sectionDetail,
                        revealed: workspace.retouchEditing || expectsRetouchTutorial) {
            if workspace.retouchEditing {
                editor
            } else {
                inactiveBody
            }
        }
        .resetAction(title: "Reset Retouch",
                     detail: "Clear all retouch spots and strokes on this item.",
                     target: "no retouch edits",
                     disabled: workspace.selection == nil || totalEditCount == 0) {
            workspace.clearAllRetouch()
        }
        .compareAction(
            active: workspace.activeSectionCompare == .retouch
                || (workspace.retouchEditing && session.temporaryCompareActive),
            disabled: workspace.selection == nil || totalEditCount == 0,
            help: "Toggle Before/After for Retouch edits.",
            tutorialTarget: .sectionCompare
        ) {
            if workspace.retouchEditing && session.temporaryCompareActive {
                session.temporaryCompareActive = false
                workspace.requestViewerRedraw()
            } else {
                workspace.toggleSectionCompare(.retouch)
                if workspace.activeSectionCompare == .retouch {
                    workspace.performStylesTutorialStep(.sectionCompare)
                }
            }
        }
        .paletteTarget(.retouch)
        .onChange(of: workspace.retouchBrush.tool) { _, tool in
            rememberSubTool(tool)
        }
        .onChange(of: workspace.selectedRetouchOperation) { _, opID in
            if let opID, let op = workspace.grade.retouchOperations.first(where: { $0.id == opID }),
               let group = RetouchHistoryGroup.allCases.first(where: { $0.contains(operation: op) }) {
                uiState.expandedGroups.insert(group)
            }
        }
        .onChange(of: workspace.selectedRetouchSpot) { _, spotID in
            if spotID != nil {
                uiState.expandedGroups.insert(.spotRemoval)
            }
        }
    }

    private func rememberSubTool(_ tool: RetouchToolKind) {
        switch tool {
        case .spotHeal, .patch: uiState.lastRemoveTool = tool
        case .heal, .clone: uiState.lastCloneTool = tool
        case .smooth, .redEye: uiState.lastSkinTool = tool
        default: break
        }
    }

    private func selectMode(_ mode: RetouchMode) {
        let target: RetouchToolKind = switch mode {
        case .remove: uiState.lastRemoveTool
        case .cloneAndRepair: uiState.lastCloneTool
        case .skinAndEyes: uiState.lastSkinTool
        }
        workspace.selectRetouchTool(target)
    }

    // MARK: Inactive Body (UX-066)

    @ViewBuilder
    private var inactiveBody: some View {
        LuttyRowNote(workspace.retouchUnavailableReason
            ?? "Remove dust, spots and blemishes, copy a clean area over a problem, soften skin or fix red-eye.")

        Button {
            workspace.beginRetouch()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "bandage")
                    .accessibilityHidden(true)
                Text("Start Retouching")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .lineLimit(1)
                // The button's own label colour: accent on an accent fill can't be read.
                if let key = settings.shortcuts.bindings(for: .retouch).first?.display {
                    Text(key)
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(LuttyButtonStyle(prominent: true))
        .disabled(!workspace.canRetouch)
        .tutorialTarget(.startRetouch, enabled: workspace.canRetouch)
        .accessibilityLabel("Start Retouching")
        .optionTooltip(
            "Start Retouching",
            detail: workspace.retouchUnavailableReason
                ?? "Opens the brushes for removing spots, copying clean areas, and touching up skin and eyes.",
            action: .retouch
        )

        groupedLayerList
        tonalBrushMigrationRow
    }

    // MARK: Editor

    @ViewBuilder
    private var editor: some View {
        liveStatusBanner
        modeSelector
        subToolSelector
            .tutorialTarget(.retouchHeal)
        if activeMode == .cloneAndRepair {
            donorSourcePrompt
        }
        toolOptions
        if activeMode == .remove || !session.dustCandidates.isEmpty || session.searchingDust {
            findDustSection
        }
        brushDynamicsGroup
        if activeMode == .cloneAndRepair {
            sourceTransformGroup
        }
        Toggle("Show Overlays", isOn: $workspace.showRetouchSpots)
            .font(LuttyTheme.secondaryFont)
            .optionTooltip("Show Overlays", detail: "Hide stroke paths, spot circles, and source guides to judge the result.")
        if workspace.selectedRetouchSpotValue != nil {
            legacySpotActions
        }
        if workspace.isVideo && session.showVideoRangeHint {
            LuttyBanner(
                severity: .info,
                message: "This edit applies to the whole clip. Change it in the edit's row.",
                dismissal: .dismiss {
                    session.showVideoRangeHint = false
                    session.videoRangeHintDismissed = true
                }
            )
        }
        groupedLayerList
        tonalBrushMigrationRow
        footerRow
    }

    @ViewBuilder
    private var liveStatusBanner: some View {
        if session.searchingDust || session.searching {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(session.searchingDust ? "Scanning for dust" : "Finding a source")
                Text(session.searchingDust ? "Scanning for sensor dust…" : "Finding a source…")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 0)
            }
        } else if session.temporaryCompareActive {
            LuttyBanner(severity: .info, message: "Comparing original before retouch (press \\ to return).",
                        dismissal: .whileTrue("Clears when you stop comparing."))
        }
    }

    // MARK: 3-Mode Selector & Sub-Mode Picker (Plan 108)

    private var modeSelector: some View {
        LuttySegments(
            title: "Retouch Mode",
            selection: Binding(
                get: { activeMode },
                set: { selectMode($0) }
            ),
            choices: RetouchMode.allCases.map { LuttyChoice($0, $0.title) },
            showsTitle: true,
            detail: { $0.tooltip },
            shortcut: { $0 != activeMode && $0 == RetouchMode.matching(workspace.nextRetouchTool) ? .nextRetouchTool : nil }
        )
    }

    /// The key chooses the next tool, so it is shown on that one.
    private func nextToolKey(_ tool: RetouchToolKind) -> ShortcutAction? {
        tool == workspace.nextRetouchTool ? .nextRetouchTool : nil
    }

    @ViewBuilder
    private var subToolSelector: some View {
        switch activeMode {
        case .remove:
            LuttySegments(
                title: "Remove Tool",
                selection: Binding(
                    get: { workspace.retouchBrush.tool == .patch ? RetouchToolKind.patch : .spotHeal },
                    set: { workspace.selectRetouchTool($0) }
                ),
                choices: [
                    LuttyChoice(.spotHeal, "Spot Heal"),
                    LuttyChoice(.patch, "Patch"),
                ],
                showsTitle: true,
                detail: { tool in
                    tool == .patch
                        ? "Draw a freehand loop around a distraction, then drag onto a clean area to heal seamlessly."
                        : "Click or brush across dust, blemishes, or wires to auto-sample nearby texture."
                },
                shortcut: nextToolKey
            )
        case .cloneAndRepair:
            LuttySegments(
                title: "Clone & Repair Mode",
                selection: Binding(
                    get: { workspace.retouchBrush.tool == .clone ? RetouchToolKind.clone : .heal },
                    set: { workspace.selectRetouchTool($0) }
                ),
                choices: [
                    LuttyChoice(.heal, "Blend Texture"),
                    LuttyChoice(.clone, "Exact Copy"),
                ],
                showsTitle: true,
                detail: { tool in
                    tool == .clone
                        ? "Copies exact pixels from your picked source area without blending tone or colour."
                        : "Blends texture from your picked source area with the destination's tone and colour."
                },
                shortcut: nextToolKey
            )
        case .skinAndEyes:
            LuttySegments(
                title: "Skin & Eyes Tool",
                selection: Binding(
                    get: { workspace.retouchBrush.tool == .redEye ? RetouchToolKind.redEye : .smooth },
                    set: { workspace.selectRetouchTool($0) }
                ),
                choices: [
                    LuttyChoice(.smooth, "Skin Smooth"),
                    LuttyChoice(.redEye, "Red-Eye"),
                ],
                showsTitle: true,
                detail: { tool in
                    tool == .redEye
                        ? "Darken red pupils and leave the skin alone."
                        : "Soften skin and keep its natural texture and edges."
                },
                shortcut: nextToolKey
            )
        }
    }

    // MARK: Inline Donor Source Prompt (Clone & Repair)

    private var donorSourcePrompt: some View {
        let hasDonor = session.activeDonorSource != nil
        return HStack(spacing: 6) {
            Image(systemName: hasDonor ? "checkmark.circle.fill" : "scope")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(hasDonor ? LuttyTheme.success : LuttyTheme.accent)
                .accessibilityHidden(true)

            if hasDonor {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Area to copy from is set")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                    Text(workspace.retouchBrush.aligned
                        ? "Follows the brush · Option-click or right-click to pick a new area"
                        : "Stays put · Option-click or right-click to pick a new area")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button("Clear Source") {
                    workspace.clearRetouchDonorSource()
                }
                .buttonStyle(LuttyLinkButtonStyle())
                .accessibilityLabel("Clear picked source area")
                .optionTooltip("Clear Source", detail: "Forget the area to copy from, so you can pick a new one.")
            } else {
                Text("Option-click or right-click the picture to choose the area to copy from.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius)
        }
    }

    // MARK: Contextual Tool Options (UX-214 / UX-281 shared single-column geometry)

    @ViewBuilder
    private var toolOptions: some View {
        let tool = workspace.retouchBrush.tool
        let isLegacy = workspace.selectedRetouchSpotValue != nil
        let familyDefaults = settings.retouchBrushDefaults(for: tool.brushFamily)

        switch tool {
        case .patch:
            LuttyPicker(
                "Patch Mode",
                selection: binding(\.patchMode),
                choices: RetouchPatchMode.allCases.map { .init($0, $0.title) }
            )
            .optionTooltip("Patch Mode", detail: "Source → Destination draws around the flaw and drags to clean texture; Destination → Source copies the drawn region elsewhere.")
            retouchSlider(
                "Feather",
                value: setting(\.patchFeather),
                range: 0...1,
                step: 0.01,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                resetTo: 0.15,
                label: "Change Patch Feather",
                detail: "Edge softness around the closed patch contour."
            )
            retouchSlider(
                "Opacity",
                value: setting(\.opacity),
                range: 0.01...1,
                step: 0.01,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                resetTo: familyDefaults.opacity,
                label: "Change Retouch Opacity",
                detail: "Overall strength of the patch. The number keys set 10% to 100%.",
                keys: [.fixed(.retouchOpacity)]
            )

        case .smooth:
            retouchSlider(
                "Size",
                value: displayedSizeBinding,
                range: RetouchBrush.displayedSizeRange(for: workspace.sourceSize, forLegacySpot: isLegacy),
                step: 0.001,
                readout: { $0.formatted(.percent.precision(.fractionLength(0...1))) },
                resetTo: familyDefaults.size,
                label: "Resize Retouch Brush",
                detail: "Brush diameter as a share of the picture's shorter side. You can also scroll over the picture.",
                keys: [.action(.smallerRetouchBrush), .action(.largerRetouchBrush)]
            )
            retouchSlider(
                "Strength",
                value: setting(\.strength),
                range: 0.01...1,
                step: 0.01,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                resetTo: 0.5,
                label: "Change Skin Smooth Strength",
                detail: "How strongly skin texture is smoothed while preserving natural edges."
            )
            retouchSlider(
                "Softness",
                value: softnessBinding,
                range: 0...1,
                step: 0.01,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                resetTo: max(0, min(1, 1 - familyDefaults.hardness)),
                label: "Change Skin Smooth Softness",
                detail: "How softly the brush edge feathers into surrounding skin.",
                keys: [.action(.retouchSofterBrush), .action(.retouchHarderBrush)]
            )

        case .redEye:
            retouchSlider(
                "Size",
                value: displayedSizeBinding,
                range: RetouchBrush.displayedSizeRange(for: workspace.sourceSize, forLegacySpot: isLegacy),
                step: 0.001,
                readout: { $0.formatted(.percent.precision(.fractionLength(0...1))) },
                resetTo: familyDefaults.size,
                label: "Resize Red-Eye Brush",
                detail: "Brush diameter covering the red pupil. You can also scroll over the picture.",
                keys: [.action(.smallerRetouchBrush), .action(.largerRetouchBrush)]
            )
            retouchSlider(
                "Darken",
                value: setting(\.strength),
                range: 0.01...1,
                step: 0.01,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                resetTo: 0.5,
                label: "Change Red-Eye Darken Amount",
                detail: "How dark the red pupils become."
            )
            retouchSlider(
                "Opacity",
                value: setting(\.opacity),
                range: 0.01...1,
                step: 0.01,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                resetTo: familyDefaults.opacity,
                label: "Change Red-Eye Opacity",
                detail: "Overall strength of the red-eye correction."
            )

        default:
            retouchSlider(
                "Size",
                value: displayedSizeBinding,
                range: RetouchBrush.displayedSizeRange(for: workspace.sourceSize, forLegacySpot: isLegacy),
                step: 0.001,
                readout: { $0.formatted(.percent.precision(.fractionLength(0...1))) },
                resetTo: familyDefaults.size,
                label: "Resize Retouch Brush",
                detail: "Brush diameter as a share of the picture's shorter side (matches Style brushes). You can also scroll over the picture.",
                keys: [.action(.smallerRetouchBrush), .action(.largerRetouchBrush)]
            )
            retouchSlider(
                "Hardness",
                value: setting(\.hardness),
                range: 0...1,
                step: 0.01,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                resetTo: familyDefaults.hardness,
                label: "Change Retouch Hardness",
                detail: "How much of the brush stays solid before its edge softens. The keys step by 5%.",
                keys: [.action(.retouchSofterBrush), .action(.retouchHarderBrush)]
            )
            retouchSlider(
                "Opacity",
                value: setting(\.opacity),
                range: 0.01...1,
                step: 0.01,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                resetTo: familyDefaults.opacity,
                label: "Change Retouch Opacity",
                detail: "Overall strength of the edit. The number keys set 10% to 100%.",
                keys: [.fixed(.retouchOpacity)]
            )
        }
    }

    // MARK: Collapsible Brush Dynamics Group (Registered in LuttySectionRegistry)

    @ViewBuilder
    private var brushDynamicsGroup: some View {
        let tool = workspace.retouchBrush.tool
        let showsAlignedAndOverlay = tool.requiresManualDonor
        let showsBlendMode = tool == .spotHeal || tool == .heal
        let showsSmoothOpacity = tool == .smooth
        let showsFlowSpacing = tool != .patch && tool != .redEye
        let showsOverlayOpacity = showsAlignedAndOverlay && session.showSourceOverlay
        if showsFlowSpacing || showsAlignedAndOverlay || showsBlendMode {
            let familyDefaults = settings.retouchBrushDefaults(for: tool.brushFamily)
            let flowSpacingAdjusted = showsFlowSpacing
                && (abs(workspace.retouchBrush.flow - 1.0) > 0.005 || abs(workspace.retouchBrush.spacing - 0.15) > 0.005)
            let alignedAdjusted = showsAlignedAndOverlay && (!workspace.retouchBrush.aligned || !session.showSourceOverlay)
            let overlayAdjusted = showsOverlayOpacity && abs(session.sourceOverlayOpacity - 0.65) > 0.005
            let blendAdjusted = showsBlendMode && workspace.retouchBrush.blendMode != .normal
            let smoothOpacityAdjusted = showsSmoothOpacity && abs(workspace.retouchBrush.opacity - familyDefaults.opacity) > 0.005
            let isAdjusted = flowSpacingAdjusted || alignedAdjusted || overlayAdjusted || blendAdjusted || smoothOpacityAdjusted
            let detail = isAdjusted ? "Adjusted" : nil
            LuttyDisclosure("Brush Dynamics", id: "picture.retouch.brushDynamics", detail: detail, level: .group) {
                VStack(alignment: .leading, spacing: 8) {
                    if showsAlignedAndOverlay {
                        HStack(spacing: 8) {
                            Toggle("Aligned", isOn: Binding(
                                get: { workspace.retouchBrush.aligned },
                                set: { next in
                                    workspace.retouchBrush.aligned = next
                                    session.syncBrush(workspace.retouchBrush)
                                }
                            ))
                            .font(LuttyTheme.secondaryFont)
                            .optionTooltip("Aligned Sampling", detail: "Keep the picked source-to-destination offset locked across strokes. Turn off to reset to the picked point on every new stroke.", action: .toggleRetouchAligned)
                            Spacer(minLength: 4)
                            if session.pointerState.sampling.lockedOffset != nil {
                                Button("Reset Alignment") { workspace.resetRetouchDonorAlignment() }
                                    .buttonStyle(LuttyLinkButtonStyle())
                                    .optionTooltip("Reset Alignment", detail: "Unlock the aligned offset while keeping the picked source area.")
                            }
                        }
                        Toggle("Show Source Overlay", isOn: $session.showSourceOverlay)
                            .font(LuttyTheme.secondaryFont)
                            .optionTooltip("Show Source Overlay", detail: "Preview aligned source texture inside the brush circle before clicking.")
                    }
                    if showsOverlayOpacity {
                        LuttyInlineSliderRow(
                            title: "Overlay",
                            value: $session.sourceOverlayOpacity,
                            range: 0.1...1.0,
                            resetTo: 0.65,
                            step: 0.05,
                            readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                            labelWidth: 65,
                            readoutWidth: 44,
                            accessibilityTitle: "Source Overlay Opacity",
                            undoable: false
                        )
                        .optionTooltip("Source Overlay Opacity", detail: "Opacity of the live source texture preview inside the cursor ring.")
                    }
                    if showsBlendMode {
                        LuttyPicker(
                            "Blend Mode",
                            selection: binding(\.blendMode),
                            choices: RetouchBlendMode.allCases.map { .init($0, $0.title) }
                        )
                        .optionTooltip("Blend Mode", detail: "Normal blends smoothly across the edge; Replace keeps detail crisp near the edge.")
                    }
                    if showsSmoothOpacity {
                        retouchSlider(
                            "Opacity",
                            value: setting(\.opacity),
                            range: 0.01...1,
                            step: 0.01,
                            readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                            resetTo: familyDefaults.opacity,
                            label: "Change Skin Smooth Opacity",
                            detail: "Overall cap on skin smoothing along a single stroke."
                        )
                    }
                    if showsFlowSpacing {
                        retouchSlider(
                            "Flow",
                            value: setting(\.flow),
                            range: 0.05...1,
                            step: 0.01,
                            readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                            resetTo: 1.0,
                            label: "Change Retouch Flow",
                            detail: "Per-dab build-up along a continuous stroke."
                        )
                        retouchSlider(
                            "Spacing",
                            value: setting(\.spacing),
                            range: RetouchStroke.spacingRange,
                            step: 0.01,
                            readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                            resetTo: 0.15,
                            label: "Change Brush Spacing",
                            detail: "Distance between consecutive dabs as a fraction of brush radius."
                        )
                    }
                }
                .padding(.leading, LuttyTheme.groupIndent)
            }
            .resetAction(
                title: "Reset Brush Dynamics",
                detail: "Reset sampling alignment, blend mode, flow, spacing, and source overlay opacity to defaults.",
                disabled: !isAdjusted
            ) {
                if showsFlowSpacing {
                    workspace.retouchBrush.flow = 1.0
                    workspace.retouchBrush.spacing = 0.15
                }
                if showsAlignedAndOverlay {
                    workspace.retouchBrush.aligned = true
                    session.showSourceOverlay = true
                    session.sourceOverlayOpacity = 0.65
                }
                if showsBlendMode {
                    workspace.retouchBrush.blendMode = .normal
                }
                if showsSmoothOpacity {
                    workspace.retouchBrush.opacity = familyDefaults.opacity
                }
                session.syncBrush(workspace.retouchBrush)
                session.revision &+= 1
            }
        }
    }

    // MARK: Collapsible Source Transform Group (Registered in LuttySectionRegistry)

    private var sourceTransformGroup: some View {
        let transform = workspace.retouchBrush.sourceTransform
        let detail = transform.isIdentity ? nil : "Adjusted"
        let scaleBinding = Binding(
            get: { workspace.retouchBrush.sourceTransform.scale },
            set: { value in
                workspace.retouchBrush.sourceTransform.scale = value
                session.syncBrush(workspace.retouchBrush)
                session.clearSourceOverlayPreview()
                session.revision &+= 1
            }
        )
        let rotationBinding = Binding(
            get: { workspace.retouchBrush.sourceTransform.rotationDegrees },
            set: { value in
                workspace.retouchBrush.sourceTransform.rotationDegrees = value
                session.syncBrush(workspace.retouchBrush)
                session.clearSourceOverlayPreview()
                session.revision &+= 1
            }
        )
        return LuttyDisclosure("Source Transform", id: "picture.retouch.sourceTransform", detail: detail, level: .group) {
            VStack(alignment: .leading, spacing: 8) {
                LuttySlider(
                    title: "Scale",
                    value: scaleBinding,
                    range: RetouchBrush.sourceScaleRange,
                    step: 0.01,
                    readout: transform.scale.formatted(.percent.precision(.fractionLength(0))),
                    resetTo: 1.0,
                    accessibilityTitle: "Source Scale"
                )
                .optionTooltip("Source Scale", detail: "Scale sampled source texture (80%–125%) for perspective or symmetry cloning.")

                LuttySlider(
                    title: "Rotation",
                    value: rotationBinding,
                    range: RetouchSourceTransform.rotationRange,
                    step: 1,
                    readout: String(format: "%.0f°", transform.rotationDegrees),
                    resetTo: 0.0,
                    accessibilityTitle: "Source Rotation"
                )
                .optionTooltip("Source Rotation", detail: "Rotate sampled source texture (-180° to +180°).")

                HStack(spacing: 6) {
                    Toggle("Flip H", isOn: Binding(
                        get: { workspace.retouchBrush.sourceTransform.flipHorizontal },
                        set: { value in
                            workspace.retouchBrush.sourceTransform.flipHorizontal = value
                            session.syncBrush(workspace.retouchBrush)
                            session.clearSourceOverlayPreview()
                            session.revision &+= 1
                        }
                    ))
                    .optionTooltip("Flip Horizontal", detail: "Mirror sampled source texture left to right.")
                    Toggle("Flip V", isOn: Binding(
                        get: { workspace.retouchBrush.sourceTransform.flipVertical },
                        set: { value in
                            workspace.retouchBrush.sourceTransform.flipVertical = value
                            session.syncBrush(workspace.retouchBrush)
                            session.clearSourceOverlayPreview()
                            session.revision &+= 1
                        }
                    ))
                    .optionTooltip("Flip Vertical", detail: "Mirror sampled source texture top to bottom.")
                    Spacer(minLength: 0)
                }
                .font(LuttyTheme.secondaryFont)
            }
            .padding(.leading, LuttyTheme.groupIndent)
        }
        .resetAction(title: "Reset Source Transform",
                     detail: "Reset scale, rotation and flips to identity.",
                     disabled: transform.isIdentity) {
            workspace.resetRetouchSourceTransform()
        }
    }

    // MARK: Find Dust

    private var findDustSection: some View {
        let dustSensitivityBinding = Binding(
            get: { workspace.retouchBrush.dustSensitivity },
            set: { workspace.retouchBrush.dustSensitivity = $0 }
        )
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                LuttyIconButton(
                    title: "Find Dust",
                    systemImage: "sparkle.magnifyingglass",
                    detail: "Scan flat skies and studio tones for sensor dust specks.",
                    shortcut: .retouchFindDust,
                    showsTitle: true
                ) {
                    workspace.runFindDust()
                }
                .disabled(session.searchingDust)
                Spacer(minLength: 0)
                if !session.dustCandidates.isEmpty {
                    Button("Accept All") { workspace.acceptAllDustCandidates() }
                        .buttonStyle(LuttyLinkButtonStyle())
                        .optionTooltip("Accept All Dust Spots", detail: "Heal every detected dust candidate in one undoable step.")
                    Button("Dismiss") { workspace.dismissAllDustCandidates() }
                        .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                        .optionTooltip("Dismiss Dust Candidates", detail: "Clear all detected dust candidates without healing them.")
                }
            }

            LuttySlider(
                title: "Dust Sensitivity",
                value: dustSensitivityBinding,
                range: 0...1,
                step: 0.05,
                readout: workspace.retouchBrush.dustSensitivity.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0.5
            )
            .optionTooltip("Dust Sensitivity", detail: "Higher sensitivity flags fainter sensor specks on smooth regions.")

            if !session.dustCandidates.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    LuttyGroupLabel("\(session.dustCandidates.count) dust \(session.dustCandidates.count == 1 ? "candidate" : "candidates")")
                    ForEach(Array(session.dustCandidates.prefix(6).enumerated()), id: \.element.id) { index, candidate in
                        HStack(spacing: 6) {
                            Text("Dust \(index + 1)")
                                .font(LuttyTheme.secondaryFont)
                            Text(candidate.confidence.formatted(.percent.precision(.fractionLength(0))))
                                .font(LuttyTheme.secondaryFont.monospacedDigit())
                                .foregroundStyle(LuttyTheme.secondary)
                            Spacer(minLength: 0)
                            Button("Heal") {
                                workspace.acceptDustCandidate(candidate.id)
                            }
                            .buttonStyle(LuttyLinkButtonStyle())
                            .accessibilityLabel("Heal Dust \(index + 1)")
                            .optionTooltip("Heal Dust \(index + 1)", detail: "Heal this dust candidate in one undoable step.")
                            LuttyCloseButton(
                                label: "Dismiss Dust \(index + 1)",
                                detail: "Dismiss this dust candidate without healing it."
                            ) {
                                workspace.dismissDustCandidate(candidate.id)
                            }
                        }
                    }
                    if session.dustCandidates.count > 6 {
                        LuttyRowNote("+\(session.dustCandidates.count - 6) more on canvas", font: LuttyTheme.captionFont)
                    }
                }
            }
        }
    }

    // MARK: Legacy Spot Actions

    @ViewBuilder
    private var legacySpotActions: some View {
        let selected = workspace.selectedRetouchSpotValue
        HStack(spacing: 6) {
            LuttyIconButton(title: "Next Source", systemImage: "arrow.triangle.2.circlepath",
                            detail: "Try the next-best source for the selected spot.",
                            shortcut: .nextRetouchSource, showsTitle: true) {
                workspace.nextRetouchSource()
            }
            .disabled(selected == nil || session.searching)
            LuttyIconButton(title: "Delete Spot", systemImage: "trash",
                            detail: "Remove the selected spot. Press Delete on the picture.",
                            role: .destructive, showsTitle: true) {
                if let id = selected?.id { workspace.deleteRetouchSpot(id) }
            }
            .disabled(selected == nil)
            Spacer(minLength: 0)
        }
    }

    // MARK: Collapsible Grouped Retouch History List (Plan 108)

    private enum RetouchLayerRowItem: Identifiable {
        case operation(index: Int, operation: RetouchOperation, selected: Bool)
        case spot(number: Int, spot: RetouchSpot, selected: Bool)

        var id: String {
            switch self {
            case .operation(_, let op, _): "op-\(op.id)"
            case .spot(_, let spot, _): "spot-\(spot.id)"
            }
        }

        var isSelected: Bool {
            switch self {
            case .operation(_, _, let selected), .spot(_, _, let selected): selected
            }
        }
    }

    private struct RetouchGroupSection: Identifiable {
        let group: RetouchHistoryGroup
        let items: [RetouchLayerRowItem]

        var id: RetouchHistoryGroup { group }
    }

    private var groupedSections: [RetouchGroupSection] {
        let operations = workspace.grade.retouchOperations
        let spots = workspace.grade.retouch
        return RetouchHistoryGroup.allCases.compactMap { group in
            var items: [RetouchLayerRowItem] = []
            for (index, operation) in operations.enumerated() where group.contains(operation: operation) {
                items.append(.operation(
                    index: index,
                    operation: operation,
                    selected: operation.id == workspace.selectedRetouchOperation
                ))
            }
            if group == .spotRemoval {
                for (index, spot) in spots.enumerated() {
                    items.append(.spot(
                        number: operations.count + index + 1,
                        spot: spot,
                        selected: spot.id == workspace.selectedRetouchSpot
                    ))
                }
            }
            guard !items.isEmpty else { return nil }
            return RetouchGroupSection(group: group, items: items)
        }
    }

    @ViewBuilder
    private var groupedLayerList: some View {
        let sections = groupedSections
        let totalCount = totalEditCount
        let totalOperations = workspace.grade.retouchOperations.count
        if totalCount > 0 {
            VStack(alignment: .leading, spacing: 6) {
                LuttyDivider()
                HStack {
                    LuttyGroupLabel("Retouch Edits", detail: "\(totalCount)")
                    Button("Clear All") { workspace.clearAllRetouch() }
                        .buttonStyle(LuttyLinkButtonStyle())
                        .accessibilityLabel("Clear all retouch edits")
                        .optionTooltip("Clear All Retouch Edits", detail: "Remove every retouch edit on this item in one undoable step.")
                }

                ForEach(sections) { section in
                    groupSectionView(section, totalOperations: totalOperations)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Retouch edits")
        }
    }

    private func groupSectionView(_ section: RetouchGroupSection, totalOperations: Int) -> some View {
        let group = section.group
        let expanded = uiState.expandedGroups.contains(group)
        let groupEnabled = workspace.isRetouchGroupEnabled(group)
        let countText = group.countLabel(for: section.items.count)
        let defaultLimit = 12
        let showingAll = uiState.showAllInGroups.contains(group) || section.items.count <= defaultLimit
        let visibleItems: [RetouchLayerRowItem] = {
            guard !showingAll else { return section.items }
            let selectedItems = section.items.filter(\.isSelected)
            let unselectedRecent = Array(section.items.filter { !$0.isSelected }.suffix(max(0, defaultLimit - selectedItems.count)))
            return selectedItems + unselectedRecent
        }()
        let hiddenCount = max(0, section.items.count - visibleItems.count)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Button {
                    if expanded {
                        uiState.expandedGroups.remove(group)
                    } else {
                        uiState.expandedGroups.insert(group)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                            .frame(width: 12)
                            .accessibilityHidden(true)
                        Image(systemName: group.systemImage)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(groupEnabled ? LuttyTheme.accent : LuttyTheme.secondary)
                            .accessibilityHidden(true)
                        Text(group.title)
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(groupEnabled ? LuttyTheme.primary : LuttyTheme.secondary)
                            .lineLimit(1)
                        Text("·")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .accessibilityHidden(true)
                        Text(countText)
                            .font(LuttyTheme.secondaryFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                    }
                    .padding(.horizontal, 6)
                    .frame(minHeight: 28)
                    .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(group.title), \(countText)")
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .optionTooltip(
                    group.title,
                    detail: expanded
                        ? "Collapse individual edits in \(group.title)."
                        : "Expand to inspect, adjust opacity, or remove individual edits in \(group.title)."
                )

                Button {
                    workspace.setRetouchGroupEnabled(group, enabled: !groupEnabled)
                } label: {
                    Image(systemName: groupEnabled ? "eye" : "eye.slash")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(groupEnabled ? LuttyTheme.primary : LuttyTheme.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(groupEnabled ? "Hide \(group.title)" : "Show \(group.title)")
                .optionTooltip(
                    groupEnabled ? "Hide \(group.title)" : "Show \(group.title)",
                    detail: "Toggle visibility of all edits in \(group.title) in one undoable step."
                )

                LuttyCloseButton(
                    label: "Remove \(group.title)",
                    detail: "Removes every edit in \(group.title). ⌘Z brings them back."
                ) {
                    workspace.clearRetouchGroup(group)
                }
            }

            if expanded {
                VStack(alignment: .leading, spacing: 4) {
                    if group == .legacyTonal {
                        LuttyRowNote(
                            "These older strokes still work and look the same. To add more, use a brush mask in Look.",
                            font: LuttyTheme.captionFont
                        )
                    }
                    ForEach(visibleItems) { item in
                        switch item {
                        case .operation(let index, let operation, let selected):
                            operationRow(operation, index: index, total: totalOperations, selected: selected)
                        case .spot(let number, let spot, let selected):
                            spotRow(spot, number: number, selected: selected)
                        }
                    }
                    if hiddenCount > 0 {
                        Button("Show all \(section.items.count)") {
                            uiState.showAllInGroups.insert(group)
                        }
                        .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                        .optionTooltip("Show All Edits", detail: "Display all \(section.items.count) edits in \(group.title).")
                    }
                }
                .padding(.leading, LuttyTheme.groupIndent)
            }
        }
    }

    /// Concise parameter summary for one Retouch history sub-row (UX-066, UX-214, Plan 108).
    private func operationParameterSummary(_ operation: RetouchOperation) -> String {
        switch operation {
        case .spot(let spot):
            let size = RetouchBrush.displayedSize(fromStoredRadius: spot.radius, sourceSize: workspace.sourceSize)
                .formatted(.percent.precision(.fractionLength(0...1)))
            return "\(spot.mode == .heal ? "Blend Texture" : "Exact Copy") · \(size)"
        case .stroke(let stroke):
            let size = RetouchBrush.displayedSize(fromStoredRadius: stroke.radius, sourceSize: workspace.sourceSize)
                .formatted(.percent.precision(.fractionLength(0...1)))
            let opacity = stroke.opacity.formatted(.percent.precision(.fractionLength(0)))
            switch stroke.tool {
            case .dodge, .burn:
                return "\(stroke.tool.title) · \(stroke.toneRange.title) · \(opacity)"
            case .sponge:
                return "\(stroke.tool.title) · \(stroke.polarity.title) · \(opacity)"
            case .spotHeal, .heal, .clone:
                return "\(stroke.tool.touchUpTitle) · \(size)"
            case .smooth, .sharpen, .blur, .clarity, .redEye:
                let strength = stroke.strength.formatted(.percent.precision(.fractionLength(0)))
                return "\(stroke.tool.touchUpTitle) · \(strength)"
            case .patch:
                return "Patch · \(opacity)"
            }
        case .patch(let patch):
            let opacity = patch.opacity.formatted(.percent.precision(.fractionLength(0)))
            return "Patch · \(opacity)"
        }
    }

    /// Representative normalised source coordinate for centring a selected operation on canvas (UX-066).
    private func operationAnchorPoint(_ operation: RetouchOperation) -> CGPoint? {
        switch operation {
        case .spot(let spot):
            return spot.center
        case .stroke(let stroke):
            guard !stroke.points.isEmpty else { return nil }
            let count = Double(stroke.points.count)
            let sx = stroke.points.reduce(0.0) { $0 + $1.x }
            let sy = stroke.points.reduce(0.0) { $0 + $1.y }
            return CGPoint(x: sx / count, y: sy / count)
        case .patch(let patch):
            guard !patch.contour.isEmpty else { return nil }
            let count = CGFloat(patch.contour.count)
            let sx = patch.contour.reduce(CGFloat(0)) { $0 + $1.x }
            let sy = patch.contour.reduce(CGFloat(0)) { $0 + $1.y }
            return CGPoint(x: sx / count, y: sy / count)
        }
    }

    private func operationRow(_ operation: RetouchOperation, index: Int, total: Int, selected: Bool) -> some View {
        let summary = operationParameterSummary(operation)
        let toolName = operation.tool.touchUpTitle
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Button {
                    workspace.toggleRetouchOperationVisibility(operation.id)
                } label: {
                    Image(systemName: operation.visible ? "eye" : "eye.slash")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(operation.visible ? LuttyTheme.primary : LuttyTheme.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(operation.visible ? "Hide \(toolName)" : "Show \(toolName)")
                .optionTooltip(operation.visible ? "Hide Edit" : "Show Edit", detail: "Toggle visibility of this retouch edit.")

                Button {
                    let nextID = selected ? nil : operation.id
                    workspace.selectRetouchOperation(nextID)
                    if nextID != nil, let anchor = operationAnchorPoint(operation) {
                        workspace.focusRetouchEditOnCanvas(at: anchor)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text("\(index + 1).")
                            .font(LuttyTheme.secondaryFont.monospacedDigit().weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                        Text(summary)
                            .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 2)
                    }
                    .padding(.horizontal, 6)
                    .frame(minHeight: 26)
                    .background { LuttyTheme.optionSurface(selected: selected) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit \(index + 1), \(summary)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .optionTooltip(summary, detail: "Select to adjust opacity or focus this edit on the canvas.")

                if total > 1 {
                    LuttyIconMenu(
                        title: "Edit Order",
                        systemImage: "ellipsis",
                        detail: "Reorder this retouch edit in the stack."
                    ) {
                        Button("Move Earlier") {
                            workspace.moveRetouchOperation(operation.id, by: -1)
                        }
                        .disabled(index == 0)

                        Button("Move Later") {
                            workspace.moveRetouchOperation(operation.id, by: 1)
                        }
                        .disabled(index >= total - 1)
                    }
                }

                LuttyIconButton(
                    title: "Delete \(toolName)",
                    systemImage: "xmark",
                    detail: "Removes this retouch edit. ⌘Z brings it back.",
                    role: .destructive
                ) {
                    workspace.deleteRetouchOperation(operation.id)
                }
            }

            if selected {
                VStack(alignment: .leading, spacing: 6) {
                    LuttySlider(
                        title: "Layer Opacity",
                        value: Binding(
                            get: { operation.opacity },
                            set: { workspace.setRetouchOperationOpacity(operation.id, opacity: $0) }
                        ),
                        range: 0...1,
                        step: 0.01,
                        readout: operation.opacity.formatted(.percent.precision(.fractionLength(0))),
                        resetTo: 1.0,
                        onEditingChanged: { editing in
                            workspace.sliderEditing(editing)
                        }
                    )
                    .optionTooltip(
                        "Layer Opacity",
                        detail: "Strength of this retouch edit from 0% (hidden) to 100% (full strength)."
                    )

                    if workspace.isVideo && workspace.duration > 0 {
                        timedVideoRangeControls(for: operation)
                    }
                }
                .padding(.leading, LuttyTheme.groupIndent)
                .padding(.vertical, 2)
            }
        }
    }

    private func timedVideoRangeControls(for operation: RetouchOperation) -> some View {
        timedVideoRangeControls(
            start: operation.start,
            end: operation.end,
            isTimed: operation.isTimed,
            startAccessibilityTitle: "Retouch Start Time",
            endAccessibilityTitle: "Retouch End Time"
        ) { start, end, coalesce in
            workspace.setRetouchOperationTimeRange(operation.id, start: start, end: end, coalesce: coalesce)
        }
    }

    private func timedVideoRangeControls(for spot: RetouchSpot) -> some View {
        timedVideoRangeControls(
            start: spot.start,
            end: spot.end,
            isTimed: spot.isTimed,
            startAccessibilityTitle: "Spot Start Time",
            endAccessibilityTitle: "Spot End Time"
        ) { start, end, coalesce in
            workspace.setRetouchSpotTimeRange(spot.id, start: start, end: end, coalesce: coalesce)
        }
    }

    private func timedVideoRangeControls(
        start currentStart: Double?,
        end currentEnd: Double?,
        isTimed: Bool,
        startAccessibilityTitle: String,
        endAccessibilityTitle: String,
        onSet: @escaping (Double?, Double?, Bool) -> Void
    ) -> some View {
        let dur = max(0.1, workspace.duration)
        let startVal = currentStart ?? 0
        let endVal = currentEnd ?? dur
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                LuttyGroupLabel("Video Range")
                if isTimed {
                    Button("Full Clip") {
                        onSet(nil, nil, false)
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .optionTooltip("Full Clip", detail: "Apply this retouch edit across the entire video clip.")
                } else {
                    Button("Use Playhead") {
                        let start = min(max(0, workspace.playhead), max(0, dur - 0.1))
                        let end = min(dur, start + min(3.0, max(0.25, dur - start)))
                        onSet(start, end, false)
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .optionTooltip("Use Playhead", detail: "Limit this retouch edit to a short time window starting at the current playhead.")
                }
            }

            LuttySlider(
                title: "Start",
                value: Binding(
                    get: { min(startVal, max(0, endVal - 0.05)) },
                    set: { newStart in
                        let clampedEnd = max(newStart + 0.05, endVal)
                        onSet(newStart, currentEnd == nil ? nil : clampedEnd, true)
                    }
                ),
                range: 0...max(0.05, dur - 0.05),
                step: 0.05,
                readout: currentStart.map { String(format: "%.2fs", $0) } ?? "0.00s (Start)",
                resetTo: 0,
                accessibilityTitle: startAccessibilityTitle,
                onEditingChanged: { editing in
                    workspace.sliderEditing(editing)
                }
            )
            .optionTooltip("Start Time", detail: "Time in the clip where this retouch edit begins.")

            LuttySlider(
                title: "End",
                value: Binding(
                    get: { max(endVal, startVal + 0.05) },
                    set: { newEnd in
                        let clampedStart = min(startVal, max(0, newEnd - 0.05))
                        onSet(currentStart == nil ? nil : clampedStart, newEnd, true)
                    }
                ),
                range: min(dur, 0.05)...dur,
                step: 0.05,
                readout: currentEnd.map { String(format: "%.2fs", $0) } ?? String(format: "%.2fs (End)", dur),
                resetTo: dur,
                accessibilityTitle: endAccessibilityTitle,
                onEditingChanged: { editing in
                    workspace.sliderEditing(editing)
                }
            )
            .optionTooltip("End Time", detail: "Time in the clip where this retouch edit ends.")
        }
    }

    private func spotRow(_ spot: RetouchSpot, number: Int, selected: Bool) -> some View {
        let visible = spot.opacity > 0
        let displayed = RetouchBrush.displayedSize(fromStoredRadius: spot.radius, sourceSize: workspace.sourceSize)
            .formatted(.percent.precision(.fractionLength(0...1)))
        let baseSummary = "\(spot.mode == .heal ? "Blend Texture" : "Exact Copy") · \(displayed)"
        let summary: String
        if workspace.isVideo && spot.isTimed {
            let startText = String(format: "%.2fs", spot.start ?? 0)
            let endText = spot.end.map { String(format: "%.2fs", $0) }
                ?? (workspace.duration > 0 ? String(format: "%.2fs", workspace.duration) : "End")
            summary = "\(baseSummary) · \(startText)–\(endText)"
        } else {
            summary = baseSummary
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Button {
                    workspace.toggleRetouchSpotVisibility(spot.id)
                } label: {
                    Image(systemName: visible ? "eye" : "eye.slash")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(visible ? LuttyTheme.primary : LuttyTheme.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(visible ? "Hide Spot \(number)" : "Show Spot \(number)")
                .optionTooltip(visible ? "Hide Spot" : "Show Spot", detail: "Toggle visibility of this retouch spot.")

                Button {
                    let nextID = selected ? nil : spot.id
                    workspace.selectRetouchSpot(nextID)
                    if nextID != nil {
                        workspace.focusRetouchEditOnCanvas(at: spot.center)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                            .accessibilityHidden(true)
                        Text("\(number). Spot")
                            .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                        Text(summary)
                            .font(LuttyTheme.secondaryFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .frame(minHeight: 26)
                    .background { LuttyTheme.optionSurface(selected: selected) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Spot \(number), \(summary)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .optionTooltip("Spot \(number)", detail: "Select to adjust opacity or focus this spot on the canvas.")

                LuttyIconButton(
                    title: "Delete Spot \(number)",
                    systemImage: "xmark",
                    detail: "Removes this retouch spot. ⌘Z brings it back.",
                    role: .destructive
                ) {
                    workspace.deleteRetouchSpot(spot.id)
                }
            }

            if selected {
                VStack(alignment: .leading, spacing: 6) {
                    LuttySlider(
                        title: "Spot Opacity",
                        value: Binding(
                            get: { spot.opacity },
                            set: { workspace.setRetouchSpotOpacity(spot.id, opacity: $0) }
                        ),
                        range: 0...1,
                        step: 0.01,
                        readout: spot.opacity.formatted(.percent.precision(.fractionLength(0))),
                        resetTo: 1.0,
                        onEditingChanged: { editing in
                            workspace.sliderEditing(editing)
                        }
                    )
                    .optionTooltip(
                        "Spot Opacity",
                        detail: "Strength of this retouch spot from 0% (hidden) to 100% (full strength)."
                    )

                    if workspace.isVideo && workspace.duration > 0 {
                        timedVideoRangeControls(for: spot)
                    }
                }
                .padding(.leading, LuttyTheme.groupIndent)
                .padding(.vertical, 2)
            }
        }
    }

    // MARK: Tonal Brush Migration Discoverability (Plan 108)

    private var tonalBrushMigrationRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            LuttyDivider()
            LuttyRowNote(
                "To lighten, darken or sharpen an area, use a brush mask in Look.",
                font: LuttyTheme.captionFont
            )
            Button {
                workspace.openLookBrushPresets()
            } label: {
                Text("Open Brush Presets")
                    .font(LuttyTheme.captionFont.weight(.semibold))
            }
            .buttonStyle(LuttyLinkButtonStyle())
            .accessibilityLabel("Open Brush Presets in Look")
            .optionTooltip(
                "Open Brush Presets",
                detail: "Opens Look with ready-made brushes: Dodge, Burn, Clarity, Sharpen, Blur and Saturation."
            )
        }
    }

    private var footerRow: some View {
        let zoomText = workspace.viewerZoomReadout
        let sizeText = workspace.retouchBrush.displayedSize(for: workspace.sourceSize)
            .formatted(.percent.precision(.fractionLength(0...1)))
        return HStack(spacing: 6) {
            Text("\(zoomText) · \(workspace.retouchBrush.tool.touchUpTitle) · \(sizeText)")
                .font(LuttyTheme.secondaryFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            LuttyIconButton(title: "Done", systemImage: "checkmark",
                            detail: "Leave Retouch and keep all edits. Esc also finishes.",
                            key: .fixed(.retouchDone), prominent: true, showsTitle: true) {
                workspace.endRetouch(resumeCrop: false)
            }
        }
    }

    // MARK: Settings Bindings

    /// Unified display Size binding: diameter as a share of the picture's shorter side (UX-214).
    private var displayedSizeBinding: Binding<Double> {
        Binding(
            get: { workspace.retouchBrush.displayedSize(for: workspace.sourceSize) },
            set: { next in
                let isLegacy = workspace.selectedRetouchSpotValue != nil
                workspace.retouchBrush.setDisplayedSize(next, for: workspace.sourceSize, forLegacySpot: isLegacy)
                session.syncBrush(workspace.retouchBrush)
                session.clearSourceOverlayPreview()
                session.revision &+= 1
            }
        )
    }

    /// Feather/Softness binding (`1 - hardness`) for Skin Smooth.
    private var softnessBinding: Binding<Double> {
        Binding(
            get: { workspace.retouchBrush.feather },
            set: { next in
                workspace.retouchBrush.feather = next
                session.syncBrush(workspace.retouchBrush)
                session.revision &+= 1
            }
        )
    }

    private func setting(_ keyPath: WritableKeyPath<RetouchBrush, Double>) -> Binding<Double> {
        Binding(
            get: { workspace.retouchBrush[keyPath: keyPath] },
            set: { next in
                workspace.retouchBrush[keyPath: keyPath] = next
                session.syncBrush(workspace.retouchBrush)
                session.revision &+= 1
            }
        )
    }

    private func binding<T: Equatable>(_ keyPath: WritableKeyPath<RetouchBrush, T>) -> Binding<T> {
        Binding(
            get: { workspace.retouchBrush[keyPath: keyPath] },
            set: { next in
                guard workspace.retouchBrush[keyPath: keyPath] != next else { return }
                workspace.retouchBrush[keyPath: keyPath] = next
                session.syncBrush(workspace.retouchBrush)
                session.revision &+= 1
            }
        )
    }

    /// Shared single-column brush slider matching `StyleBrushToolBlock` (`65 pt` label, `44 pt` readout, UX-214).
    /// With a legacy spot selected, a drag commits to the spot once on release, and a key step or reset
    /// commits at once, so each change is one Undo and one Automation step.
    private func retouchSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double,
                               readout: @escaping (Double) -> String, resetTo defaultValue: Double, label: String,
                               detail: String, keys: [ControlKey] = []) -> some View {
        let clampedReset = min(range.upperBound, max(range.lowerBound, defaultValue))
        let position = Binding {
            value.wrappedValue
        } set: { proposed in
            let next = min(range.upperBound, max(range.lowerBound, proposed))
            guard next != value.wrappedValue else { return }
            value.wrappedValue = next
            if !session.sliderActive { workspace.commitRetouchBrushToSelection(label) }
        }
        return LuttyInlineSliderRow(
            title: title,
            value: position,
            range: range,
            resetTo: clampedReset,
            step: step,
            readout: readout,
            labelWidth: 65,
            readoutWidth: 44,
            accessibilityTitle: "Retouch \(title)",
            undoable: workspace.selectedRetouchSpotValue != nil,
            onEditingChanged: { editing in
                session.sliderActive = editing
                if !editing { workspace.commitRetouchBrushToSelection(label) }
            }
        )
        .optionTooltip(title, detail: detail, keys: keys)
    }
}

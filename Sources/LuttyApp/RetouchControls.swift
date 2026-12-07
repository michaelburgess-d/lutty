import LuttyCore
import SwiftUI

/// Picture › Retouch. Expanding the section never enters Retouch automatically (UX-066, UXP-1/UXP-4):
/// click Start Retouching (H) to enter, and Done or Esc to return to the calm Picture view.
/// The Retouch Layers list remains visible whenever the section is expanded, even when the tool is inactive.
struct RetouchControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session: RetouchSession
    @ObservedObject private var settings = LuttySettings.shared

    /// The 9 primary palette tiles; `.detail` expands the 4-way Detail sub-mode picker (`Smooth`, `Sharpen`, `Blur`, `Clarity`).
    private enum ToolPaletteItem: String, CaseIterable, Identifiable {
        case spotHeal, heal, clone, patch, dodge, burn, sponge, detail, redEye

        var id: String { rawValue }

        var title: String {
            switch self {
            case .spotHeal: "Spot Heal"
            case .heal: "Heal"
            case .clone: "Clone"
            case .patch: "Patch"
            case .dodge: "Dodge"
            case .burn: "Burn"
            case .sponge: "Sponge"
            case .detail: "Detail"
            case .redEye: "Red-Eye"
            }
        }

        var systemImage: String {
            switch self {
            case .spotHeal: "sparkles"
            case .heal: "bandage"
            case .clone: "square.on.square"
            case .patch: "lasso"
            case .dodge: "sun.max"
            case .burn: "moon"
            case .sponge: "drop.halffull"
            case .detail: "wand.and.stars"
            case .redEye: "eye"
            }
        }

        var tooltip: String {
            switch self {
            case .spotHeal: "Auto-sample nearby texture along clicks or strokes to remove dust, blemishes, and wires."
            case .heal: "Option-click or Right-click to pick a donor source, then drag to blend donor texture with destination tone."
            case .clone: "Option-click or Right-click to pick a donor source, then drag to copy exact pixels."
            case .patch: "Draw a freehand loop around a distraction, then drag onto a clean area to heal seamlessly."
            case .dodge: "Brighten local exposure along brush strokes in Shadows, Midtones, or Highlights."
            case .burn: "Deepen local exposure along brush strokes in Shadows, Midtones, or Highlights."
            case .sponge: "Boost or reduce local colour saturation with skin-tone protection."
            case .detail: "Local Smooth (skin), Sharpen, Blur, or Clarity micro-contrast brush."
            case .redEye: "Neutralise and darken crimson red-eye pupils while leaving skin untouched."
            }
        }

        func matches(_ tool: RetouchToolKind) -> Bool {
            switch self {
            case .spotHeal: tool == .spotHeal
            case .heal: tool == .heal
            case .clone: tool == .clone
            case .patch: tool == .patch
            case .dodge: tool == .dodge
            case .burn: tool == .burn
            case .sponge: tool == .sponge
            case .detail: RetouchBrush.detailTools.contains(tool)
            case .redEye: tool == .redEye
            }
        }

        func resolvedTool(detailFallback: RetouchToolKind) -> RetouchToolKind {
            switch self {
            case .spotHeal: .spotHeal
            case .heal: .heal
            case .clone: .clone
            case .patch: .patch
            case .dodge: .dodge
            case .burn: .burn
            case .sponge: .sponge
            case .detail: RetouchBrush.detailTools.contains(detailFallback) ? detailFallback : .smooth
            case .redEye: .redEye
            }
        }
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        _session = ObservedObject(wrappedValue: workspace.retouchSession)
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
                        revealed: workspace.retouchEditing) {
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
        .paletteTarget(.retouch)
    }

    // MARK: Inactive Body (UX-066)

    @ViewBuilder
    private var inactiveBody: some View {
        LuttyRowNote(workspace.retouchUnavailableReason
            ?? "Heal blemishes, clone texture, patch distractions, or brush local exposure and detail.")

        Button {
            workspace.beginRetouch()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "bandage")
                    .accessibilityHidden(true)
                Text("Start Retouching")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let key = settings.shortcuts.bindings(for: .retouch).first?.display {
                    Text(key)
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.accent.opacity(0.75))
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(LuttyButtonStyle(prominent: true))
        .disabled(!workspace.canRetouch)
        .accessibilityLabel("Start Retouching")
        .optionTooltip(
            "Start Retouching",
            detail: workspace.retouchUnavailableReason
                ?? "Enter Retouch mode to heal spots, clone, patch, or brush local adjustments on the picture.",
            action: .retouch
        )

        unifiedLayerList
    }

    // MARK: Editor

    @ViewBuilder
    private var editor: some View {
        liveStatusBanner
        toolPalette
        if workspace.retouchBrush.isDetailTool {
            detailSubModePicker
        }
        toolOptions
        brushDynamicsGroup
        if workspace.retouchBrush.tool == .heal || workspace.retouchBrush.tool == .clone {
            sourceTransformGroup
        }
        if workspace.retouchBrush.tool == .spotHeal || !session.dustCandidates.isEmpty || session.searchingDust {
            findDustSection
        }
        Toggle("Show Overlays", isOn: $workspace.showRetouchSpots)
            .font(LuttyTheme.secondaryFont)
            .optionTooltip("Show Overlays", detail: "Hide stroke paths, spot circles, and donor guides to judge the result.")
        if workspace.selectedRetouchSpotValue != nil {
            legacySpotActions
        }
        if workspace.isVideo && session.showVideoRangeHint {
            LuttyBanner(
                severity: .info,
                message: "This edit applies to the whole clip. Change it in the edit's row.",
                dismissAction: {
                    session.showVideoRangeHint = false
                    session.videoRangeHintDismissed = true
                }
            )
        }
        unifiedLayerList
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
            LuttyBanner(severity: .info, message: "Comparing original before retouch (press \\ to return).")
        }
    }

    // MARK: 12-Tool Selector Palette

    private var toolPalette: some View {
        let activeTool = workspace.retouchBrush.tool
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 70), spacing: 5)], spacing: 5) {
            ForEach(ToolPaletteItem.allCases) { item in
                let selected = item.matches(activeTool)
                let targetTool = item.resolvedTool(detailFallback: workspace.retouchBrush.detailTool)
                Button {
                    workspace.selectRetouchTool(targetTool)
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.systemImage)
                            .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                        Text(item == .detail && selected ? activeTool.title : item.title)
                            .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                    }
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .padding(.horizontal, 4)
                    .background { LuttyTheme.optionSurface(selected: selected) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item == .detail ? "Detail brush, \(targetTool.title)" : item.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .optionTooltip(item.title, detail: item.tooltip)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Retouch tools")
    }

    private var detailSubModePicker: some View {
        LuttySegments(
            title: "Detail brush sub-mode",
            selection: Binding(
                get: { workspace.retouchBrush.tool },
                set: { workspace.selectRetouchTool($0) }
            ),
            choices: RetouchBrush.detailTools.map { LuttyChoice($0, $0.title) },
            showsTitle: true,
            detail: { detailSubModeTooltip($0) }
        )
    }

    private func detailSubModeTooltip(_ tool: RetouchToolKind) -> String {
        switch tool {
        case .smooth: "Edge-preserving frequency smoothing for natural skin texture."
        case .sharpen: "Enhance fine edge detail in eyes, hair, and textures."
        case .blur: "Soften distracting background details locally."
        case .clarity: "Boost midtone micro-contrast and structure locally."
        default: ""
        }
    }

    // MARK: Contextual Tool Options (UX-214 / UX-281 shared single-column geometry)

    @ViewBuilder
    private var toolOptions: some View {
        let tool = workspace.retouchBrush.tool
        let isLegacy = workspace.selectedRetouchSpotValue != nil
        let familyDefaults = settings.retouchBrushDefaults(for: tool.brushFamily)

        if tool != .patch {
            retouchSlider(
                "Size",
                value: displayedSizeBinding,
                range: RetouchBrush.displayedSizeRange(for: workspace.sourceSize, forLegacySpot: isLegacy),
                step: 0.001,
                readout: { $0.formatted(.percent.precision(.fractionLength(0...1))) },
                resetTo: familyDefaults.size,
                label: "Resize Retouch Brush",
                detail: "Brush diameter as a share of the picture's shorter side (matches Style brushes). Press [ or ] or scroll over the picture."
            )
            retouchSlider(
                "Hardness",
                value: setting(\.hardness),
                range: 0...1,
                step: 0.01,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                resetTo: familyDefaults.hardness,
                label: "Change Retouch Hardness",
                detail: "How much of the brush stays solid before its edge softens. Press ⇧[ or ⇧] to step by 5%."
            )
        } else {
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
        }

        retouchSlider(
            "Opacity",
            value: setting(\.opacity),
            range: 0.01...1,
            step: 0.01,
            readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
            resetTo: familyDefaults.opacity,
            label: "Change Retouch Opacity",
            detail: "Overall strength of the edit. Press 1–9 or 0 while the canvas has focus to set 10%–100%."
        )

        if tool == .spotHeal || tool == .heal {
            LuttyPicker(
                "Blend Mode",
                selection: binding(\.blendMode),
                choices: RetouchBlendMode.allCases.map { .init($0, $0.title) }
            )
            .optionTooltip("Blend Mode", detail: "Normal blends smoothly across the edge; Replace holds crisp high-frequency texture near borders.")
        }

        if tool == .heal || tool == .clone {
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
                if session.activeDonorSource != nil {
                    Button("Reset") { workspace.resetRetouchDonorAlignment() }
                        .buttonStyle(LuttyLinkButtonStyle())
                        .optionTooltip("Reset Alignment", detail: "Unlock the aligned offset while keeping the picked donor source.")
                }
            }
        }

        if tool.requiresManualDonor {
            Toggle("Show Source Overlay", isOn: $session.showSourceOverlay)
                .font(LuttyTheme.secondaryFont)
                .optionTooltip("Show Source Overlay", detail: "Preview aligned donor texture inside the brush circle before clicking.")
        }

        if tool == .dodge || tool == .burn {
            LuttyPicker(
                "Range",
                selection: binding(\.toneRange),
                choices: RetouchToneRange.allCases.map { .init($0, $0.title) }
            )
            .optionTooltip("Tone Range", detail: "Target Shadows, Midtones, or Highlights selectively.")
            retouchSlider(
                "Exposure",
                value: setting(\.strength),
                range: 0.01...1,
                step: 0.01,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                resetTo: 0.35,
                label: "Change Dodge/Burn Exposure",
                detail: "Intensity of the local exposure lift or burn."
            )
            Toggle("Protect Tones", isOn: binding(\.protectTones))
                .font(LuttyTheme.secondaryFont)
                .optionTooltip("Protect Tones", detail: "Preserve hue and highlight headroom while dodging or burning.")
        }

        if tool == .sponge {
            LuttyPicker(
                "Mode",
                selection: binding(\.polarity),
                choices: RetouchSpongePolarity.allCases.map { .init($0, $0.title) }
            )
            .optionTooltip("Sponge Mode", detail: "Saturate boosts local chroma with skin-tone protection; Desaturate reduces colour.")
            retouchSlider(
                "Strength",
                value: setting(\.strength),
                range: 0.01...1,
                step: 0.01,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                resetTo: 0.5,
                label: "Change Sponge Strength",
                detail: "How strongly the Sponge brush shifts saturation."
            )
        }

        if workspace.retouchBrush.isDetailTool || tool == .redEye {
            retouchSlider(
                tool == .redEye ? "Darken" : "Strength",
                value: setting(\.strength),
                range: 0.01...1,
                step: 0.01,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                resetTo: 0.5,
                label: tool == .redEye ? "Change Red-Eye Darken Amount" : "Change Detail Strength",
                detail: tool == .redEye ? "How deeply crimson pupils are neutralised and darkened." : "Intensity of the local detail effect."
            )
        }
    }

    // MARK: Collapsible Brush Dynamics Group (Registered in LuttySectionRegistry)

    @ViewBuilder
    private var brushDynamicsGroup: some View {
        let tool = workspace.retouchBrush.tool
        let showsFlowSpacing = tool != .patch && tool != .redEye
        let showsOverlayOpacity = tool.requiresManualDonor && session.showSourceOverlay
        if showsFlowSpacing || showsOverlayOpacity {
            let flowSpacingAdjusted = showsFlowSpacing
                && (abs(workspace.retouchBrush.flow - 1.0) > 0.005 || abs(workspace.retouchBrush.spacing - 0.15) > 0.005)
            let overlayAdjusted = showsOverlayOpacity && abs(session.sourceOverlayOpacity - 0.65) > 0.005
            let isAdjusted = flowSpacingAdjusted || overlayAdjusted
            let detail = isAdjusted ? "Adjusted" : nil
            LuttyDisclosure("Brush Dynamics", id: "picture.retouch.brushDynamics", detail: detail, level: .group) {
                VStack(alignment: .leading, spacing: 8) {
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
                    if showsOverlayOpacity {
                        LuttyInlineSliderRow(
                            title: "Overlay Opacity",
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
                        .optionTooltip("Overlay Opacity", detail: "Opacity of the live donor texture preview inside the cursor ring.")
                    }
                }
                .padding(.leading, LuttyTheme.groupIndent)
            }
            .resetAction(
                title: "Reset Brush Dynamics",
                detail: "Reset brush flow, spacing and source overlay opacity to defaults.",
                disabled: !isAdjusted
            ) {
                if showsFlowSpacing {
                    workspace.retouchBrush.flow = 1.0
                    workspace.retouchBrush.spacing = 0.15
                    session.syncBrush(workspace.retouchBrush)
                    session.revision &+= 1
                }
                if showsOverlayOpacity {
                    session.sourceOverlayOpacity = 0.65
                }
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
                .optionTooltip("Source Scale", detail: "Scale sampled donor texture (80%–125%) for perspective or symmetry cloning.")

                LuttySlider(
                    title: "Rotation",
                    value: rotationBinding,
                    range: RetouchSourceTransform.rotationRange,
                    step: 1,
                    readout: String(format: "%.0f°", transform.rotationDegrees),
                    resetTo: 0.0,
                    accessibilityTitle: "Source Rotation"
                )
                .optionTooltip("Source Rotation", detail: "Rotate sampled donor texture (-180° to +180°).")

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
                    .optionTooltip("Flip Horizontal", detail: "Mirror sampled donor texture left to right.")
                    Toggle("Flip V", isOn: Binding(
                        get: { workspace.retouchBrush.sourceTransform.flipVertical },
                        set: { value in
                            workspace.retouchBrush.sourceTransform.flipVertical = value
                            session.syncBrush(workspace.retouchBrush)
                            session.clearSourceOverlayPreview()
                            session.revision &+= 1
                        }
                    ))
                    .optionTooltip("Flip Vertical", detail: "Mirror sampled donor texture top to bottom.")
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
                            LuttyIconButton(
                                title: "Accept Dust \(index + 1)",
                                systemImage: "checkmark",
                                detail: "Heal this dust candidate in one undoable step.",
                                prominent: true
                            ) {
                                workspace.acceptDustCandidate(candidate.id)
                            }
                            LuttyIconButton(
                                title: "Dismiss Dust \(index + 1)",
                                systemImage: "xmark",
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
                            detail: "Remove the selected spot. Press Delete on the picture.", role: .destructive) {
                if let id = selected?.id { workspace.deleteRetouchSpot(id) }
            }
            .disabled(selected == nil)
            Spacer(minLength: 0)
        }
    }

    // MARK: Unified Spots + Operations Layer List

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

    @ViewBuilder
    private var unifiedLayerList: some View {
        let operations = workspace.grade.retouchOperations
        let spots = workspace.grade.retouch
        let totalCount = operations.count + spots.count
        if totalCount > 0 {
            let allItems: [RetouchLayerRowItem] =
                operations.enumerated().map { index, operation in
                    .operation(index: index, operation: operation, selected: operation.id == workspace.selectedRetouchOperation)
                }
                + spots.enumerated().map { index, spot in
                    .spot(number: operations.count + index + 1, spot: spot, selected: spot.id == workspace.selectedRetouchSpot)
                }
            let maxVisible = 8
            let visibleItems: [RetouchLayerRowItem] = {
                guard allItems.count > maxVisible else { return allItems }
                let selectedItems = allItems.filter(\.isSelected)
                let unselectedRecent = Array(allItems.filter { !$0.isSelected }.suffix(max(0, maxVisible - selectedItems.count)))
                return selectedItems + unselectedRecent
            }()
            let hiddenCount = max(0, allItems.count - visibleItems.count)

            VStack(alignment: .leading, spacing: 6) {
                LuttyDivider()
                HStack {
                    LuttyGroupLabel("Retouch Layers", detail: "\(totalCount)")
                    Button("Clear All") { workspace.clearAllRetouch() }
                        .buttonStyle(LuttyLinkButtonStyle())
                        .accessibilityLabel("Clear all retouch edits")
                }

                ForEach(visibleItems) { item in
                    switch item {
                    case .operation(let index, let operation, let selected):
                        operationRow(operation, index: index, total: operations.count, selected: selected)
                    case .spot(let number, let spot, let selected):
                        spotRow(spot, number: number, selected: selected)
                    }
                }

                if hiddenCount > 0 {
                    LuttyRowNote("+\(hiddenCount) more — select on canvas", font: LuttyTheme.captionFont)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Retouch layers")
        }
    }

    /// Concise parameter summary for one Retouch Layers row (UX-066, UX-214).
    private func operationParameterSummary(_ operation: RetouchOperation) -> String {
        switch operation {
        case .spot(let spot):
            let size = RetouchBrush.displayedSize(fromStoredRadius: spot.radius, sourceSize: workspace.sourceSize)
                .formatted(.percent.precision(.fractionLength(0...1)))
            return "\(spot.mode == .heal ? "Heal" : "Clone") · \(size)"
        case .stroke(let stroke):
            let size = RetouchBrush.displayedSize(fromStoredRadius: stroke.radius, sourceSize: workspace.sourceSize)
                .formatted(.percent.precision(.fractionLength(0...1)))
            let opacity = stroke.opacity.formatted(.percent.precision(.fractionLength(0)))
            switch stroke.tool {
            case .dodge, .burn:
                return "\(stroke.tool.title) · \(stroke.toneRange.title) · \(opacity)"
            case .sponge:
                return "\(stroke.tool.title) · \(stroke.polarity.title) · \(opacity)"
            case .spotHeal:
                return "Spot Heal · \(size)"
            case .heal, .clone:
                return "\(stroke.tool.title) · \(size)"
            case .smooth, .sharpen, .blur, .clarity, .redEye:
                let strength = stroke.strength.formatted(.percent.precision(.fractionLength(0)))
                return "\(stroke.tool.title) · \(strength)"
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
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Button {
                    workspace.toggleRetouchOperationVisibility(operation.id)
                } label: {
                    Image(systemName: operation.visible ? "eye" : "eye.slash")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(operation.visible ? LuttyTheme.primary : LuttyTheme.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(operation.visible ? "Hide \(operation.tool.title)" : "Show \(operation.tool.title)")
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

                let moveUpAvailability = ActionAvailability.when(
                    index > 0,
                    item: "Move Up",
                    requirement: "already the first edit"
                )
                Button {
                    workspace.moveRetouchOperation(operation.id, by: -1)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(moveUpAvailability.isDisabled)
                .accessibilityLabel("Move Up")
                .optionTooltip(
                    "Move Up",
                    detail: moveUpAvailability.tooltip(whenEnabled: "Move this retouch edit earlier in the stack.")
                )

                let moveDownAvailability = ActionAvailability.when(
                    index < total - 1,
                    item: "Move Down",
                    requirement: "already the last edit"
                )
                Button {
                    workspace.moveRetouchOperation(operation.id, by: 1)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(moveDownAvailability.isDisabled)
                .accessibilityLabel("Move Down")
                .optionTooltip(
                    "Move Down",
                    detail: moveDownAvailability.tooltip(whenEnabled: "Move this retouch edit later in the stack.")
                )

                LuttyIconButton(
                    title: "Delete \(operation.tool.title)",
                    systemImage: "trash",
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
        let displayed = RetouchBrush.displayedSize(fromStoredRadius: spot.radius, sourceSize: workspace.sourceSize)
            .formatted(.percent.precision(.fractionLength(0...1)))
        let baseSummary = "\(spot.mode == .heal ? "Heal" : "Clone") · \(displayed)"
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
            HStack(spacing: 6) {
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
                        Text("\(number). Spot").font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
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
                LuttyIconButton(
                    title: "Delete Spot \(number)",
                    systemImage: "trash",
                    detail: "Removes this retouch spot. ⌘Z brings it back.",
                    role: .destructive
                ) {
                    workspace.deleteRetouchSpot(spot.id)
                }
            }

            if selected && workspace.isVideo && workspace.duration > 0 {
                timedVideoRangeControls(for: spot)
                    .padding(.leading, LuttyTheme.groupIndent)
                    .padding(.vertical, 2)
            }
        }
    }

    private var footerRow: some View {
        let zoomText = workspace.zoom <= 1.001 ? "Fit" : workspace.zoom.formatted(.percent.precision(.fractionLength(0)))
        let sizeText = workspace.retouchBrush.displayedSize(for: workspace.sourceSize)
            .formatted(.percent.precision(.fractionLength(0...1)))
        return HStack(spacing: 6) {
            Text("\(zoomText) · \(workspace.retouchBrush.tool.title) · \(sizeText)")
                .font(LuttyTheme.secondaryFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            LuttyIconButton(title: "Done", systemImage: "checkmark",
                            detail: "Leave Retouch and keep all edits. Return or Esc also finishes.",
                            prominent: true, showsTitle: true) {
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
                               detail: String) -> some View {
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
        .optionTooltip(title, detail: detail)
    }
}

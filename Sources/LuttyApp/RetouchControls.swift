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
        Text(workspace.retouchUnavailableReason
            ?? "Heal blemishes, clone texture, patch distractions, or brush local exposure and detail.")
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)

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
        .optionTooltip("Start Retouching",
                       detail: "Enter Retouch mode to heal spots, clone, patch, or brush local adjustments on the picture.",
                       action: .retouch)

        unifiedLayerList
    }

    // MARK: Editor

    @ViewBuilder
    private var editor: some View {
        guidanceHeader
        toolPalette
        if workspace.retouchBrush.isDetailTool {
            detailSubModePicker
        }
        toolOptions
        if workspace.retouchBrush.tool == .heal || workspace.retouchBrush.tool == .clone {
            sourceTransformGroup
        }
        findDustSection
        Toggle("Show Overlays", isOn: $workspace.showRetouchSpots)
            .font(LuttyTheme.secondaryFont)
            .optionTooltip("Show Overlays", detail: "Hide stroke paths, spot circles, and donor guides to judge the result.")
        if workspace.selectedRetouchSpotValue != nil {
            legacySpotActions
        }
        if workspace.isVideo && session.showVideoRangeHint {
            HStack(alignment: .top, spacing: 6) {
                Text("This edit applies to the whole clip. Change it in the edit's row.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button {
                    session.showVideoRangeHint = false
                    session.videoRangeHintDismissed = true
                } label: {
                    Image(systemName: "xmark")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss timed retouch hint")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
        }
        unifiedLayerList
        footerRow
    }

    private var guidanceHeader: some View {
        HStack(spacing: 6) {
            Text(contextualHint)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if session.searching || session.searchingDust {
                ProgressView().controlSize(.small).accessibilityLabel(session.searchingDust ? "Scanning for dust" : "Finding a source")
            }
        }
    }

    private var contextualHint: String {
        if session.searchingDust { return "Scanning for sensor dust…" }
        if session.searching { return "Finding a source…" }
        if session.temporaryCompareActive { return "Comparing original before retouch (press \\ to return)." }
        switch workspace.retouchBrush.tool {
        case .spotHeal:
            return "Click or drag across spots, dust, or wires to auto-heal."
        case .heal, .clone:
            if session.activeDonorSource == nil {
                return "Option-click or Right-click to pick a donor source, then drag."
            }
            return "Drag to paint. Option-click or Right-click to re-sample source."
        case .patch:
            return session.pointerState.activePatchContour == nil
                ? "Draw a freehand loop around the area to repair."
                : "Drag the loop onto a clean area, then release to apply."
        case .dodge:
            return "Drag across areas to lift local exposure."
        case .burn:
            return "Drag across areas to deepen local exposure."
        case .sponge:
            return workspace.retouchBrush.polarity == .saturate
                ? "Drag to boost local saturation."
                : "Drag to reduce local saturation."
        case .smooth, .sharpen, .blur, .clarity:
            return "Drag to paint local \(workspace.retouchBrush.tool.title.lowercased())."
        case .redEye:
            return "Click or dab over crimson red-eye pupils."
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
        HStack(spacing: 4) {
            ForEach(RetouchBrush.detailTools, id: \.self) { sub in
                let selected = workspace.retouchBrush.tool == sub
                Button {
                    workspace.selectRetouchTool(sub)
                } label: {
                    Text(sub.title)
                        .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .background { LuttyTheme.optionSurface(selected: selected) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Detail mode: \(sub.title)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .optionTooltip(sub.title, detail: detailSubModeTooltip(sub))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Detail brush sub-mode")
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

        if tool != .patch && tool != .redEye {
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
                        .font(LuttyTheme.secondaryFont)
                        .buttonStyle(.plain)
                        .foregroundStyle(LuttyTheme.accent)
                        .optionTooltip("Reset Alignment", detail: "Unlock the aligned offset while keeping the picked donor source.")
                }
            }
        }

        if tool.requiresManualDonor {
            Toggle("Show Source Overlay", isOn: $session.showSourceOverlay)
                .font(LuttyTheme.secondaryFont)
                .optionTooltip("Show Source Overlay", detail: "Preview aligned donor texture inside the brush circle before clicking.")
            if session.showSourceOverlay {
                VStack(alignment: .leading, spacing: 2) {
                    LuttySliderHeader(
                        title: "Overlay Opacity",
                        value: session.sourceOverlayOpacity.formatted(.percent.precision(.fractionLength(0)))
                    )
                    Slider(value: $session.sourceOverlayOpacity, in: 0.1...1.0, step: 0.05) {
                        Text("Source Overlay Opacity")
                    }
                    .labelsHidden()
                    .sliderReset("Source Overlay Opacity", value: $session.sourceOverlayOpacity, to: 0.65)
                }
                .optionTooltip("Overlay Opacity", detail: "Opacity of the live donor texture preview inside the cursor ring.")
            }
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

    // MARK: Collapsible Source Transform Group (Registered in LuttySectionRegistry)

    private var sourceTransformGroup: some View {
        let transform = workspace.retouchBrush.sourceTransform
        let detail = transform.isIdentity ? nil : "Adjusted"
        return LuttyDisclosure("Source Transform", id: "picture.retouch.sourceTransform", detail: detail, level: .group) {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    LuttySliderHeader(
                        title: "Scale",
                        value: transform.scale.formatted(.percent.precision(.fractionLength(0)))
                    )
                    Slider(value: Binding(
                        get: { workspace.retouchBrush.sourceTransform.scale },
                        set: { value in
                            workspace.retouchBrush.sourceTransform.scale = value
                            session.syncBrush(workspace.retouchBrush)
                            session.clearSourceOverlayPreview()
                            session.revision &+= 1
                        }
                    ), in: RetouchBrush.sourceScaleRange, step: 0.01) {
                        Text("Source Scale")
                    }
                    .labelsHidden()
                    .sliderReset("Source Scale", value: Binding(
                        get: { workspace.retouchBrush.sourceTransform.scale },
                        set: { value in
                            workspace.retouchBrush.sourceTransform.scale = value
                            session.syncBrush(workspace.retouchBrush)
                            session.clearSourceOverlayPreview()
                            session.revision &+= 1
                        }
                    ), to: 1.0)
                }
                .optionTooltip("Source Scale", detail: "Scale sampled donor texture (80%–125%) for perspective or symmetry cloning.")

                VStack(alignment: .leading, spacing: 2) {
                    LuttySliderHeader(
                        title: "Rotation",
                        value: String(format: "%.0f°", transform.rotationDegrees)
                    )
                    Slider(value: Binding(
                        get: { workspace.retouchBrush.sourceTransform.rotationDegrees },
                        set: { value in
                            workspace.retouchBrush.sourceTransform.rotationDegrees = value
                            session.syncBrush(workspace.retouchBrush)
                            session.clearSourceOverlayPreview()
                            session.revision &+= 1
                        }
                    ), in: RetouchSourceTransform.rotationRange, step: 1) {
                        Text("Source Rotation")
                    }
                    .labelsHidden()
                    .sliderReset("Source Rotation", value: Binding(
                        get: { workspace.retouchBrush.sourceTransform.rotationDegrees },
                        set: { value in
                            workspace.retouchBrush.sourceTransform.rotationDegrees = value
                            session.syncBrush(workspace.retouchBrush)
                            session.clearSourceOverlayPreview()
                            session.revision &+= 1
                        }
                    ), to: 0.0)
                }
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
            .padding(.leading, 14)
        }
        .resetAction(title: "Reset Source Transform",
                     detail: "Reset scale, rotation and flips to identity.",
                     disabled: transform.isIdentity) {
            workspace.resetRetouchSourceTransform()
        }
    }

    // MARK: Find Dust

    private var findDustSection: some View {
        VStack(alignment: .leading, spacing: 6) {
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
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(LuttyTheme.accent)
                        .optionTooltip("Accept All Dust Spots", detail: "Heal every detected dust candidate in one undoable step.")
                    Button("Dismiss") { workspace.dismissAllDustCandidates() }
                        .font(LuttyTheme.secondaryFont)
                        .buttonStyle(.plain)
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                LuttySliderHeader(
                    title: "Dust Sensitivity",
                    value: workspace.retouchBrush.dustSensitivity.formatted(.percent.precision(.fractionLength(0)))
                )
                Slider(value: Binding(
                    get: { workspace.retouchBrush.dustSensitivity },
                    set: { workspace.retouchBrush.dustSensitivity = $0 }
                ), in: 0...1, step: 0.05) {
                    Text("Dust Sensitivity")
                }
                .labelsHidden()
                .sliderReset("Dust Sensitivity", value: Binding(
                    get: { workspace.retouchBrush.dustSensitivity },
                    set: { workspace.retouchBrush.dustSensitivity = $0 }
                ), to: 0.5)
            }
            .optionTooltip("Dust Sensitivity", detail: "Higher sensitivity flags fainter sensor specks on smooth regions.")

            if !session.dustCandidates.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(session.dustCandidates.count) dust \(session.dustCandidates.count == 1 ? "candidate" : "candidates")")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                    ForEach(Array(session.dustCandidates.prefix(12).enumerated()), id: \.element.id) { index, candidate in
                        HStack(spacing: 6) {
                            Text("Dust \(index + 1)")
                                .font(LuttyTheme.secondaryFont)
                            Text(candidate.confidence.formatted(.percent.precision(.fractionLength(0))))
                                .font(LuttyTheme.secondaryFont.monospacedDigit())
                                .foregroundStyle(LuttyTheme.secondary)
                            Spacer(minLength: 0)
                            LuttyIconButton(title: "Accept Dust \(index + 1)", systemImage: "checkmark", prominent: true) {
                                workspace.acceptDustCandidate(candidate.id)
                            }
                            LuttyIconButton(title: "Dismiss Dust \(index + 1)", systemImage: "xmark") {
                                workspace.dismissDustCandidate(candidate.id)
                            }
                        }
                    }
                    if session.dustCandidates.count > 12 {
                        Text("+ \(session.dustCandidates.count - 12) more on canvas")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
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

    @ViewBuilder
    private var unifiedLayerList: some View {
        let operations = workspace.grade.retouchOperations
        let spots = workspace.grade.retouch
        if !operations.isEmpty || !spots.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Retouch Layers (\(operations.count + spots.count))")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Clear All") { workspace.clearAllRetouch() }
                        .font(LuttyTheme.secondaryFont)
                        .buttonStyle(.plain)
                        .foregroundStyle(LuttyTheme.accent)
                        .accessibilityLabel("Clear all retouch edits")
                }

                ForEach(Array(operations.enumerated()), id: \.element.id) { index, operation in
                    operationRow(
                        operation,
                        index: index,
                        total: operations.count,
                        selected: operation.id == workspace.selectedRetouchOperation
                    )
                }

                ForEach(Array(spots.enumerated()), id: \.element.id) { index, spot in
                    spotRow(spot, number: operations.count + index + 1, selected: spot.id == workspace.selectedRetouchSpot)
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

                Button {
                    workspace.moveRetouchOperation(operation.id, by: -1)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .frame(width: 20, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(index == 0)
                .accessibilityLabel("Move Up")

                Button {
                    workspace.moveRetouchOperation(operation.id, by: 1)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .frame(width: 20, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(index >= total - 1)
                .accessibilityLabel("Move Down")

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
                    VStack(alignment: .leading, spacing: 2) {
                        LuttySliderHeader(
                            title: "Layer Opacity",
                            value: operation.opacity.formatted(.percent.precision(.fractionLength(0)))
                        )
                        Slider(value: Binding(
                            get: { operation.opacity },
                            set: { workspace.setRetouchOperationOpacity(operation.id, opacity: $0) }
                        ), in: 0...1, step: 0.01, label: { Text("Layer Opacity") }, onEditingChanged: { editing in
                            workspace.sliderEditing(editing)
                        })
                        .labelsHidden()
                    }

                    if workspace.isVideo && workspace.duration > 0 {
                        timedVideoRangeControls(for: operation)
                    }
                }
                .padding(.leading, 22)
                .padding(.vertical, 2)
            }
        }
    }

    private func timedVideoRangeControls(for operation: RetouchOperation) -> some View {
        let dur = max(0.1, workspace.duration)
        let startVal = operation.start ?? 0
        let endVal = operation.end ?? dur
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Video Range")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 0)
                if operation.isTimed {
                    Button("Full Clip") {
                        workspace.setRetouchOperationTimeRange(operation.id, start: nil, end: nil, coalesce: false)
                    }
                    .font(LuttyTheme.secondaryFont)
                    .buttonStyle(.plain)
                    .foregroundStyle(LuttyTheme.accent)
                } else {
                    Button("Use Playhead") {
                        let start = min(max(0, workspace.playhead), max(0, dur - 0.1))
                        let end = min(dur, start + min(3.0, max(0.25, dur - start)))
                        workspace.setRetouchOperationTimeRange(operation.id, start: start, end: end, coalesce: false)
                    }
                    .font(LuttyTheme.secondaryFont)
                    .buttonStyle(.plain)
                    .foregroundStyle(LuttyTheme.accent)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                LuttySliderHeader(
                    title: "Start",
                    value: operation.start.map { String(format: "%.2fs", $0) } ?? "0.00s (Start)"
                )
                Slider(value: Binding(
                    get: { min(startVal, max(0, endVal - 0.05)) },
                    set: { newStart in
                        let clampedEnd = max(newStart + 0.05, endVal)
                        workspace.setRetouchOperationTimeRange(operation.id, start: newStart, end: operation.end == nil ? nil : clampedEnd)
                    }
                ), in: 0...max(0.05, dur - 0.05), step: 0.05, label: { Text("Retouch Start Time") }, onEditingChanged: { editing in
                    workspace.sliderEditing(editing)
                })
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 2) {
                LuttySliderHeader(
                    title: "End",
                    value: operation.end.map { String(format: "%.2fs", $0) } ?? String(format: "%.2fs (End)", dur)
                )
                Slider(value: Binding(
                    get: { max(endVal, startVal + 0.05) },
                    set: { newEnd in
                        let clampedStart = min(startVal, max(0, newEnd - 0.05))
                        workspace.setRetouchOperationTimeRange(operation.id, start: operation.start == nil ? nil : clampedStart, end: newEnd)
                    }
                ), in: min(dur, 0.05)...dur, step: 0.05, label: { Text("Retouch End Time") }, onEditingChanged: { editing in
                    workspace.sliderEditing(editing)
                })
                .labelsHidden()
            }
        }
    }

    private func spotRow(_ spot: RetouchSpot, number: Int, selected: Bool) -> some View {
        let displayed = RetouchBrush.displayedSize(fromStoredRadius: spot.radius, sourceSize: workspace.sourceSize)
            .formatted(.percent.precision(.fractionLength(0...1)))
        let summary = "\(spot.mode == .heal ? "Heal" : "Clone") · \(displayed)"
        return HStack(spacing: 6) {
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
                    Text(summary).font(LuttyTheme.secondaryFont.monospacedDigit()).foregroundStyle(LuttyTheme.secondary)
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

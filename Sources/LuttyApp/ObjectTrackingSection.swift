import LuttyCore
import SwiftUI

/// Dedicated top-level **Object Tracking** section in the Styles inspector (`id: "styles.objectTracking"`).
///
/// Designed around a calm, 3-step workflow:
/// 1. Click **Click Object in Video** (or Photo), then click the subject directly on the preview.
/// 2. Pick a style (**Mono**, **Stark Mono**, **Warm**, **Vibrant**, or any style in the picker), Strength, and **Object** vs **Background**.
/// 3. Video tracking runs automatically with live progress on both the section and the preview; secondary edge/selection tools stay tucked under **More**.
struct ObjectTrackingSection: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session: SmartMaskSession
    @ObservedObject private var models: ModelStoreController

    private static let quickStyles: [StockLook] = [.mono, .starkMono, .warm, .vibrant]

    init(workspace: Workspace) {
        self.workspace = workspace
        _session = ObservedObject(wrappedValue: workspace.smartMaskSession)
        _models = ObservedObject(wrappedValue: workspace.models)
    }

    private var trackedObjects: [StyleLayerDecision] {
        workspace.trackedObjectLayers
    }

    private var trackedObjectsTopFirst: [StyleLayerDecision] {
        Array(trackedObjects.reversed())
    }

    private var activeObject: StyleLayerDecision? {
        workspace.selectedTrackedObjectLayer
    }

    private var smartContext: SmartMaskRowContext {
        workspace.smartMaskRowContext
    }

    private var samReady: Bool {
        models.isReady(CoreMLSAM2Backend.manifestModelID)
    }

    private var sectionDetail: String? {
        for layer in trackedObjectsTopFirst {
            if let progress = session.trackingProgress[layer.id] {
                if let fraction = progress.fraction, fraction.isFinite {
                    return "Tracking \(Int((min(1, max(0, fraction)) * 100).rounded()))%"
                }
                return "Tracking…"
            }
        }
        guard !trackedObjects.isEmpty else { return nil }
        if trackedObjects.count == 1, let only = trackedObjects.first {
            var parts: [String] = []
            if let key = only.styleKey, let title = workspace.titleForStyleKey(key) {
                parts.append(title)
            }
            if workspace.isVideo && smartContext.isTracked(only.id) {
                parts.append("Tracked")
            }
            if only.maskInverted {
                parts.append("Background")
            }
            return parts.isEmpty ? "1 object" : parts.joined(separator: " · ")
        }
        return "\(trackedObjects.count) objects"
    }

    var body: some View {
        LuttyDisclosure(
            "Object Tracking",
            id: "styles.objectTracking",
            systemImage: "viewfinder",
            detail: sectionDetail
        ) {
            if trackedObjects.isEmpty {
                emptyState
            } else {
                objectList
                if let layer = activeObject {
                    activeControls(for: layer)
                }
            }
        }
        .accessory {
            if !trackedObjects.isEmpty {
                LuttyIconButton(
                    title: "Add Object",
                    systemImage: "plus",
                    detail: "Track another object independently.",
                    showsTitle: false,
                    action: workspace.addTrackedObjectLayer
                )
                .disabled(workspace.selection == nil)
                .accessibilityIdentifier("lutty.styles.objectTracking.addAccessory")
            }
        }
        .resetAction(
            title: "Remove Tracked Objects",
            detail: "Removes every tracked object layer from this file. ⌘Z restores them.",
            disabled: trackedObjects.isEmpty
        ) {
            workspace.removeAllTrackedObjectLayers()
        }
        .disabled(workspace.selection == nil)
        .task { await models.refreshIfNeeded() }
    }

    // MARK: - Empty State

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: workspace.addTrackedObjectLayer) {
                HStack(spacing: 6) {
                    Image(systemName: "viewfinder")
                        .accessibilityHidden(true)
                    Text(workspace.isVideo ? "Click Object in Video" : "Click Object in Photo")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .disabled(workspace.selection == nil)
            .accessibilityIdentifier("lutty.styles.objectTracking.pickFirst")
            .optionTooltip(
                workspace.isVideo ? "Click Object in Video" : "Click Object in Photo",
                detail: "Click any subject on the preview to isolate it, track it across the video, and style just that object."
            )

            LuttyRowNote(
                workspace.isVideo
                    ? "Click any subject on the preview to track it across the clip and apply a style."
                    : "Click any subject on the preview to isolate it and apply a style."
            )

            if !samReady {
                InlineModelDownloadPrompt(
                    modelID: CoreMLSAM2Backend.manifestModelID,
                    controller: models,
                    dismiss: {},
                    onInstalled: { workspace.addTrackedObjectLayer() }
                )
            }
        }
    }

    // MARK: - Tracked Object List

    private var objectList: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(trackedObjectsTopFirst) { layer in
                TrackedObjectRow(
                    layer: layer,
                    isSelected: activeObject?.id == layer.id,
                    subtitle: rowSubtitle(for: layer),
                    matteThumbnail: smartContext.matteThumbnail(layer.id),
                    isTracking: session.trackingProgress[layer.id] != nil,
                    onSelect: {
                        if workspace.styleBrush.enabled { workspace.endBrushing() }
                        workspace.selectStyleLayer(layer.id)
                    },
                    onToggleEnabled: {
                        _ = workspace.updateStyleLayer(layer.id, layer.enabled ? "Hide \(layer.name)" : "Show \(layer.name)") {
                            $0.enabled.toggle()
                        }
                    },
                    onTapThumbnail: {
                        smartContext.showMaskThumbnailOverlay(layer.id)
                    },
                    onDuplicateInverted: {
                        workspace.duplicateStyleLayerWithInvertedMask(layer.id)
                    },
                    onDelete: {
                        workspace.removeStyleLayer(layer.id)
                    }
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.styles.objectTracking.list")
    }

    private func rowSubtitle(for layer: StyleLayerDecision) -> String {
        if let progress = session.trackingProgress[layer.id] {
            if let frac = progress.fraction, frac.isFinite {
                return "Tracking \(Int((min(1, max(0, frac)) * 100).rounded()))%…"
            }
            return "Tracking…"
        }
        let hasSelection = layer.smartMask?.kind == .click
            ? !(layer.smartMask?.prompts.isEmpty ?? true)
            : !(layer.smartMask?.objectTrack?.keyframes.isEmpty ?? true)
        if !hasSelection {
            return "Click object on preview"
        }
        var parts: [String] = []
        if let key = layer.styleKey, let title = workspace.titleForStyleKey(key) {
            parts.append(title)
        } else {
            parts.append("Choose style")
        }
        if layer.maskInverted {
            parts.append("Background")
        }
        if workspace.isVideo {
            parts.append(smartContext.isTracked(layer.id) ? "Tracked" : "Not tracked")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Active Object Controls (Minimal 4-Row Layout)

    @ViewBuilder
    private func activeControls(for layer: StyleLayerDecision) -> some View {
        let isClick = layer.smartMask?.kind == .click
        let isPicking = isClick
            ? (workspace.clickMaskEditing && workspace.activeClickMaskLayer?.id == layer.id)
            : (session.objectCorrectionLayerID == layer.id)
        let prompts = layer.smartMask?.prompts ?? []
        let hasSelection = isClick ? !prompts.isEmpty : !(layer.smartMask?.objectTrack?.keyframes.isEmpty ?? true)

        VStack(alignment: .leading, spacing: 10) {
            LuttyDivider()

            // 1. Single adaptive status / tracking bar
            if !samReady && isClick {
                InlineModelDownloadPrompt(
                    modelID: CoreMLSAM2Backend.manifestModelID,
                    controller: models,
                    dismiss: { smartContext.dismissClickDownload(layer.id) },
                    onInstalled: { smartContext.activateClick(layer.id) }
                )
            } else {
                statusBar(for: layer, hasSelection: hasSelection, isPicking: isPicking)
            }

            if let banner = smartContext.cutBanner(layer.id), session.trackingProgress[layer.id] == nil {
                LuttyStaleBanner(
                    message: "Track stops at cut \(banner.cutTimeFormatted)",
                    actionTitle: "Track Here",
                    actionDetail: "Anchor at the playhead and track across this shot.",
                    action: { smartContext.track(layer.id, .segment, true) },
                    secondaryTitle: "Dismiss",
                    secondaryDetail: "Leave frames after the cut unmasked.",
                    secondaryAction: { smartContext.dismissCutBanner(layer.id, banner.cutSourceSeconds) }
                )
            }

            // 2. Style (inline picker + 4 quick chips)
            VStack(alignment: .leading, spacing: 6) {
                LuttyPicker(
                    "Style",
                    selection: Binding<String?>(
                        get: { layer.styleKey },
                        set: { workspace.applyStyleKey($0, toTrackedObject: layer.id) }
                    ),
                    choices: styleChoices(for: layer),
                    isActive: layer.styleKey != nil
                )
                .optionTooltip("Style", detail: "Apply any style directly to this tracked object.")

                LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
                    ForEach(Self.quickStyles, id: \.rawValue) { stock in
                        LuttyChip(
                            stock.title,
                            detail: "Apply \(stock.title) to \(layer.name).",
                            isSelected: layer.styleKey == stock.rawValue
                        ) {
                            workspace.applyStyleKey(stock.rawValue, toTrackedObject: layer.id)
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Quick styles")
            }

            // 3. Strength
            LuttyInlineSliderRow(
                title: "Strength",
                value: Binding(
                    get: { layer.strength },
                    set: { value in
                        _ = workspace.updateStyleLayer(layer.id, "Object Style Strength") { $0.strength = value }
                    }
                ),
                range: 0...1,
                resetTo: StyleLayerDecision().strength,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Object style strength",
                onEditingChanged: workspace.sliderEditing
            )

            // 4. Target (Object vs Background)
            LuttySegments(
                title: "Apply to",
                selection: Binding<Bool>(
                    get: { layer.maskInverted },
                    set: { smartContext.setInverted(layer.id, $0) }
                ),
                choices: [
                    .init(false, "Object"),
                    .init(true, "Background"),
                ],
                showsTitle: true,
                detail: { inverted in
                    inverted
                        ? "Keep the tracked object original and style the background."
                        : "Style only the tracked object."
                }
            )
            .optionTooltip(
                "Apply To",
                detail: "Style just the tracked object, or switch to Background to keep the object in colour while styling everything else.",
                action: .invertMask
            )

            // 5. Secondary tools tucked cleanly in More
            moreGroup(for: layer, isClick: isClick, isPicking: isPicking, hasSelection: hasSelection, prompts: prompts)
        }
    }

    @ViewBuilder
    private func statusBar(for layer: StyleLayerDecision, hasSelection: Bool, isPicking: Bool) -> some View {
        if let progress = session.trackingProgress[layer.id] {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    let pct: String = if let frac = progress.fraction, frac.isFinite {
                        " \(Int((min(1, max(0, frac)) * 100).rounded()))%"
                    } else {
                        ""
                    }
                    Text("Tracking across video\(pct)")
                        .font(LuttyTheme.secondaryFont.weight(.medium).monospacedDigit())
                        .foregroundStyle(LuttyTheme.primary)
                    Spacer(minLength: 4)
                    Button("Cancel") {
                        smartContext.cancelTracking(layer.id)
                    }
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .buttonStyle(LuttyButtonStyle(compact: true))
                }
                if let frac = progress.fraction, frac.isFinite {
                    ProgressView(value: min(1, max(0, frac)))
                        .progressViewStyle(.linear)
                        .tint(LuttyTheme.accent)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background { LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.fieldCornerRadius) }
        } else if case .analysing = smartContext.status(layer.id) {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Isolating object…")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.primary)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
        } else if case .failed(let reason) = smartContext.status(layer.id) {
            AnalysisInspectorStatusRow(
                input: AnalysisStatusInput(state: .failed(message: reason), feature: "Object Tracking", subject: "object"),
                actions: AnalysisStatusActions(retry: { smartContext.retry(layer.id) }),
                badgeDetail: "Object tracking runs on this Mac."
            )
        } else if !hasSelection {
            if isPicking {
                HStack(spacing: 6) {
                    Image(systemName: "cursorarrow.rays")
                        .foregroundStyle(LuttyTheme.accent)
                        .accessibilityHidden(true)
                    Text("Click the object on the preview")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.accent)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Done") {
                        workspace.togglePickTrackedObject(layer.id)
                    }
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .buttonStyle(LuttyButtonStyle(compact: true))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background { LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.fieldCornerRadius) }
            } else {
                Button {
                    workspace.togglePickTrackedObject(layer.id)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "cursorarrow.rays")
                            .accessibilityHidden(true)
                        Text("Click Object on Preview")
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                        Spacer(minLength: 4)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
            }
        } else if isPicking {
            HStack(spacing: 6) {
                Image(systemName: "cursorarrow.rays")
                    .foregroundStyle(LuttyTheme.accent)
                    .accessibilityHidden(true)
                Text("Click to refine · ⌥-click to exclude")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.accent)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("Done") {
                    workspace.togglePickTrackedObject(layer.id)
                }
                .font(LuttyTheme.captionFont.weight(.semibold))
                .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background { LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.fieldCornerRadius) }
        } else if workspace.isVideo {
            if smartContext.isTracked(layer.id) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(LuttyTheme.accent)
                        .font(LuttyTheme.secondaryFont)
                        .accessibilityHidden(true)
                    Text("Tracked across video")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Re-pick") {
                        workspace.togglePickTrackedObject(layer.id)
                    }
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .optionTooltip("Re-pick Object", detail: "Click to adjust or add a correction point on the current frame.")
                }
                .optionTooltip("Video Track", detail: smartContext.trackedRangeSummary(layer.id) ?? "Tracked across video.")
            } else {
                HStack(spacing: 6) {
                    Text("Single frame")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 4)
                    Button("Track Video") {
                        smartContext.track(layer.id, .clip, false)
                    }
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
                    .optionTooltip("Track Video", detail: "Track this object across the full clip.")
                }
            }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(LuttyTheme.accent)
                    .font(LuttyTheme.secondaryFont)
                    .accessibilityHidden(true)
                Text("Object isolated")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.primary)
                Spacer(minLength: 4)
                Button("Re-pick") {
                    workspace.togglePickTrackedObject(layer.id)
                }
                .font(LuttyTheme.captionFont.weight(.medium))
                .buttonStyle(LuttyButtonStyle(compact: true))
            }
        }
    }

    // MARK: - More (Selection Refinement & Edges)

    private func moreGroup(
        for layer: StyleLayerDecision,
        isClick: Bool,
        isPicking: Bool,
        hasSelection: Bool,
        prompts: [SmartMaskPrompt]
    ) -> some View {
        let feather = smartContext.refinement(layer.id, \.feather)
        let expand = smartContext.refinement(layer.id, \.expand)
        let fineEdges = Binding(
            get: { layer.smartMask?.refinement.fineEdges ?? false },
            set: { smartContext.setFineEdges(layer.id, $0) }
        )
        let refinement = layer.smartMask?.refinement ?? SmartMaskRefinement()
        var baseline = SmartMaskRefinement()
        baseline.invert = refinement.invert
        let canReset = refinement != baseline || !layer.strokes.isEmpty

        let detail: String? = {
            var count = 0
            if refinement.feather != 0 { count += 1 }
            if refinement.expand != 0 { count += 1 }
            if refinement.fineEdges { count += 1 }
            guard count > 0 else { return nil }
            return count == 1 ? "1 adjusted" : "\(count) adjusted"
        }()

        let currentOverlay = smartContext.overlay.wrappedValue

        return LuttyDisclosure(
            "More",
            id: "styles.objectTracking.refine",
            detail: detail,
            level: .group,
            defaultExpanded: false
        ) {
            if isClick && samReady {
                LuttySegments(
                    title: "Input",
                    selection: Binding(
                        get: { workspace.clickInputMode },
                        set: { workspace.clickInputMode = $0 }
                    ),
                    choices: [.init(.pointOrBox, "Point / Box"), .init(.smartBrush, "Smart Brush")],
                    showsTitle: true
                )

                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    Button(isPicking ? "Done Picking" : "Refine on Preview") {
                        workspace.togglePickTrackedObject(layer.id)
                    }
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .buttonStyle(LuttyButtonStyle(compact: true))

                    if !prompts.isEmpty {
                        Button("Undo Point") {
                            smartContext.undoPrompt(layer.id)
                        }
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .buttonStyle(LuttyButtonStyle(compact: true))

                        Button("Clear") {
                            smartContext.clearPrompts(layer.id)
                        }
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .buttonStyle(LuttyButtonStyle(compact: true))
                    }

                    if workspace.isVideo && hasSelection {
                        Button("Re-track") {
                            smartContext.track(layer.id, .clip, true)
                        }
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .disabled(session.trackingProgress[layer.id] != nil)
                    }
                }
            }

            HStack(spacing: 6) {
                LuttyTitleMenu(
                    currentOverlay == .off ? "Overlay" : "Overlay: \(currentOverlay.title)",
                    systemImage: currentOverlay == .off ? "square.dashed" : "square.on.square.dashed",
                    isActive: currentOverlay != .off,
                    detail: "",
                    accessibilityLabel: "Mask overlay mode"
                ) {
                    ForEach(MaskOverlayMode.allCases) { mode in
                        Button {
                            smartContext.overlay.wrappedValue = mode
                        } label: {
                            if currentOverlay == mode {
                                Label(mode.title, systemImage: "checkmark")
                            } else {
                                Text(mode.title)
                            }
                        }
                    }
                }
                .fixedSize()
                .optionTooltip("Mask Overlay", detail: "Show the tracked mask over the preview.", action: .toggleMaskOverlay)

                Spacer(minLength: 4)

                if hasSelection {
                    Button("Style Opposite") {
                        workspace.duplicateStyleLayerWithInvertedMask(layer.id)
                    }
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .optionTooltip("Style Opposite", detail: "Duplicate this tracked mask inverted so you can style object and background separately.")
                }
            }

            LuttyInlineSliderRow(
                title: "Feather",
                value: feather,
                range: SmartMaskRefinement.featherRange,
                resetTo: 0,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Object mask feather",
                onEditingChanged: workspace.sliderEditing
            )

            LuttyInlineSliderRow(
                title: "Expand",
                value: expand,
                range: SmartMaskRefinement.expandRange,
                resetTo: 0,
                readout: { $0.formatted(.percent.sign(strategy: .always(includingZero: false)).precision(.fractionLength(0))) },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Expand or contract object mask",
                onEditingChanged: workspace.sliderEditing
            )

            Toggle("Fine Edges", isOn: fineEdges)
                .optionTooltip("Fine Edges", detail: "Refine fine hair, fur, wings, and foliage edges against the image.")
        }
        .resetAction(
            title: "Reset Edge Refinement",
            detail: "Resets feather, expand, and fine edges to defaults. ⌘Z restores them.",
            disabled: !canReset
        ) {
            smartContext.resetRefinement(layer.id)
        }
    }

    private func styleChoices(for layer: StyleLayerDecision) -> [LuttyChoice<String?>] {
        let choices = workspace.qualifiedStyleLayerChoices
        var options: [LuttyChoice<String?>] = [.init(nil, "None")]
        if let key = layer.styleKey, !choices.contains(where: { $0.id == key }) {
            options.append(.init(key, URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent))
        }
        return options + choices.map { .init($0.id, $0.title) }
    }
}

/// Compact row for a single tracked object inside `ObjectTrackingSection`.
private struct TrackedObjectRow: View {
    let layer: StyleLayerDecision
    let isSelected: Bool
    let subtitle: String
    let matteThumbnail: CGImage?
    let isTracking: Bool
    let onSelect: () -> Void
    let onToggleEnabled: () -> Void
    let onTapThumbnail: () -> Void
    let onDuplicateInverted: () -> Void
    let onDelete: () -> Void

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        HStack(spacing: 7) {
            Button(action: onToggleEnabled) {
                Image(systemName: layer.enabled ? "eye" : "eye.slash")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                    .opacity(layer.enabled ? 1 : LuttyTheme.disabledOpacity)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(layer.enabled ? "Hide \(layer.name)" : "Show \(layer.name)")

            StyleMaskThumbnailView(
                layer: layer,
                smartMatte: matteThumbnail,
                onTap: onTapThumbnail
            )

            VStack(alignment: .leading, spacing: 1) {
                Text(layer.name)
                    .font(LuttyTheme.secondaryFont.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                HStack(spacing: 4) {
                    if isTracking {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Text(subtitle)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if hover.isHovered || isSelected {
                Button(action: onDelete) {
                    Image(systemName: "xmark")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(layer.name)")
                .optionTooltip("Remove", detail: "Deletes this tracked object layer. ⌘Z restores it.")
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background {
            LuttyTheme.optionSurface(selected: isSelected, cornerRadius: LuttyTheme.fieldCornerRadius)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hover.isHovered = $0 }
        .contextMenu {
            Button(layer.enabled ? "Hide" : "Show", action: onToggleEnabled)
            Button("Style Opposite", action: onDuplicateInverted)
            Divider()
            Button("Remove", role: .destructive, action: onDelete)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.styles.objectTracking.row.\(layer.id.uuidString)")
    }
}

import LuttyCore
import SwiftUI

/// Dedicated top-level **Object Tracking** section in the Styles inspector (`id: "styles.objectTracking"`).
///
/// Replaces the scattered Style Layers → Mask → Click Points / Objects → Style Library maze with one
/// self-contained, progressive workflow:
/// 1. Pick an object directly on the preview (auto-tracks across video via `ClickROIVideoTracker`).
/// 2. Choose any style (inline picker, 1-click quick chips, or Style Library), Strength, and `Object` / `Background`.
/// 3. Manage multiple tracked objects, monitor live tracking/coverage, re-track or add correction points, and
///    optionally refine edges — all backed by the same `StyleLayerDecision` stack (full Undo, CLI & Export parity).
struct ObjectTrackingSection: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session: SmartMaskSession
    @ObservedObject private var models: ModelStoreController

    private static let quickStylePicks: [StockLook] = [.mono, .starkMono, .warm, .vibrant]

    init(workspace: Workspace) {
        self.workspace = workspace
        _session = ObservedObject(wrappedValue: workspace.smartMaskSession)
        _models = ObservedObject(wrappedValue: workspace.models)
    }

    private var trackedObjects: [StyleLayerDecision] {
        workspace.trackedObjectLayers
    }

    /// Top-first display order matching `Style Layers`.
    private var trackedObjectsTopFirst: [StyleLayerDecision] {
        Array(trackedObjects.reversed())
    }

    /// Active tracked object shown in the detail workspace below the list.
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
        // Active tracking progress takes top priority in the collapsed header.
        for layer in trackedObjectsTopFirst {
            if let progress = session.trackingProgress[layer.id] {
                if let fraction = progress.fraction {
                    let pct = Int((min(1, max(0, fraction)) * 100).rounded())
                    return "Tracking… \(pct)%"
                }
                return "Tracking…"
            }
        }
        guard !trackedObjects.isEmpty else { return nil }
        if trackedObjects.count == 1, let only = trackedObjects.first {
            var parts: [String] = []
            if let key = only.styleKey, let title = workspace.titleForStyleKey(key) {
                parts.append(title)
            } else {
                parts.append("No style")
            }
            if workspace.isVideo {
                if smartContext.isTracked(only.id) {
                    parts.append("Tracked")
                } else if !(only.smartMask?.prompts.isEmpty ?? true) {
                    parts.append("1 frame")
                }
            }
            if only.maskInverted {
                parts.append("Background")
            }
            return parts.joined(separator: " · ")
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
                emptyOnboardingView
            } else {
                objectListSection
                if let layer = activeObject {
                    LuttyDivider()
                    activeObjectControls(for: layer)
                } else if let first = trackedObjectsTopFirst.first {
                    LuttyRowNote("Click any tracked object above to edit its selection, tracking, or style.")
                        .onTapGesture { workspace.selectStyleLayer(first.id) }
                }
            }
        }
        .accessory {
            if !trackedObjects.isEmpty {
                LuttyIconButton(
                    title: "Add Object",
                    systemImage: "plus",
                    detail: "Pick another object on the preview to track and style independently.",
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

    // MARK: - Empty State Onboarding

    private var emptyOnboardingView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: workspace.addTrackedObjectLayer) {
                HStack(spacing: 6) {
                    Image(systemName: "viewfinder")
                        .accessibilityHidden(true)
                    Text("Pick Object on Preview")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .disabled(workspace.selection == nil)
            .accessibilityIdentifier("lutty.styles.objectTracking.pickFirst")
            .optionTooltip(
                "Pick Object on Preview",
                detail: "Click any object in the preview to isolate it, automatically track it across video, and apply a style to just that object."
            )

            LuttyRowNote(
                workspace.isVideo
                    ? "Click any moving object in the preview to isolate and automatically track it across the clip, then pick a style (like Mono) below."
                    : "Click any object in the preview to isolate it, then pick a style (like Mono) to style just that object or its background."
            )

            if !samReady {
                InlineModelDownloadPrompt(
                    modelID: CoreMLSAM2Backend.manifestModelID,
                    controller: models,
                    dismiss: {},
                    onInstalled: {
                        workspace.addTrackedObjectLayer()
                    }
                )
            }
        }
    }

    // MARK: - Tracked Objects List

    private var objectListSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(trackedObjectsTopFirst) { layer in
                TrackedObjectRow(
                    layer: layer,
                    isSelected: activeObject?.id == layer.id,
                    styleTitle: layer.styleKey.flatMap { workspace.titleForStyleKey($0) },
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

            HStack(spacing: 6) {
                Button(action: workspace.addTrackedObjectLayer) {
                    Label("Add Object", systemImage: "plus")
                        .font(LuttyTheme.captionFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityIdentifier("lutty.styles.objectTracking.addObject")
                .optionTooltip("Add Object", detail: "Create another tracked object layer and pick it on the preview.")

                Spacer(minLength: 4)

                if activeObject != nil {
                    Button {
                        workspace.setClickMaskEditing(false)
                        workspace.selectWholeImageTarget()
                    } label: {
                        Text("Whole Image")
                            .font(LuttyTheme.captionFont.weight(.medium))
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .optionTooltip("Whole Image", detail: "Deselect the object so Style Library edits apply to the whole picture.")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.styles.objectTracking.list")
    }

    private func rowSubtitle(for layer: StyleLayerDecision) -> String {
        if let progress = session.trackingProgress[layer.id] {
            if let fraction = progress.fraction {
                let pct = Int((min(1, max(0, fraction)) * 100).rounded())
                return "Tracking… \(pct)%"
            }
            return progress.stage
        }
        var parts: [String] = []
        if let key = layer.styleKey, let title = workspace.titleForStyleKey(key) {
            let strengthText = abs(layer.strength - 1) > 0.005
                ? "\(title) \(StyleStackEditing.percent(layer.strength))"
                : title
            parts.append(strengthText)
        } else {
            parts.append("Pick a style")
        }
        if layer.maskInverted {
            parts.append("Background")
        }
        if workspace.isVideo {
            if let summary = smartContext.trackedRangeSummary(layer.id) {
                parts.append(summary)
            } else if layer.smartMask?.prompts.isEmpty == true && layer.smartMask?.kind == .click {
                parts.append("Click preview")
            } else {
                parts.append("Single frame")
            }
        } else if layer.smartMask?.prompts.isEmpty == true && layer.smartMask?.kind == .click {
            parts.append("Click preview")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Active Object Controls

    @ViewBuilder
    private func activeObjectControls(for layer: StyleLayerDecision) -> some View {
        let isClick = layer.smartMask?.kind == .click
        let isPicking = isClick
            ? (workspace.clickMaskEditing && workspace.activeClickMaskLayer?.id == layer.id)
            : (session.objectCorrectionLayerID == layer.id)
        let prompts = layer.smartMask?.prompts ?? []
        let hasSelection = isClick ? !prompts.isEmpty : !(layer.smartMask?.objectTrack?.keyframes.isEmpty ?? true)
        let isTracking = session.trackingProgress[layer.id] != nil

        VStack(alignment: .leading, spacing: 10) {
            // 1. Selection & Tracking
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    workspace.togglePickTrackedObject(layer.id)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isPicking ? "checkmark" : "cursorarrow.rays")
                            .accessibilityHidden(true)
                        Text(isPicking ? "Done Picking" : (hasSelection ? "Refine Selection on Preview" : "Pick Object on Preview"))
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(LuttyButtonStyle(prominent: isPicking || !hasSelection))
                .disabled(isTracking)
                .accessibilityIdentifier("lutty.styles.objectTracking.pickToggle")
                .optionTooltip(
                    isPicking ? "Done Picking" : "Pick on Preview",
                    detail: isPicking
                        ? "Finishes placing points and hides temporary selection guides. Your mask and track stay."
                        : "Click the object in the preview to isolate it, add points, ⌥-click to exclude, or drag a box."
                )

                if !samReady && isClick {
                    InlineModelDownloadPrompt(
                        modelID: CoreMLSAM2Backend.manifestModelID,
                        controller: models,
                        dismiss: { smartContext.dismissClickDownload(layer.id) },
                        onInstalled: { smartContext.activateClick(layer.id) }
                    )
                }

                if isClick && isPicking && samReady {
                    LuttySegments(
                        title: "Input",
                        selection: Binding(
                            get: { workspace.clickInputMode },
                            set: { workspace.clickInputMode = $0 }
                        ),
                        choices: [.init(.pointOrBox, "Point / Box"), .init(.smartBrush, "Smart Brush")],
                        showsTitle: true,
                        detail: { mode in
                            mode == .smartBrush
                                ? "Scribble over the object to snap the mask to its edges."
                                : "Click to include, ⌥-click to exclude, or drag a box around the object."
                        }
                    )

                    LuttyRowNote(
                        workspace.clickInputMode == .smartBrush
                            ? "Scribble over the object to add · ⌥-scribble to exclude."
                            : "Click the object to include · ⌥-click to exclude · drag a box."
                    )
                }

                if isClick && !prompts.isEmpty {
                    promptSummaryBar(for: layer, prompts: prompts)
                }

                trackingStatusAndActions(for: layer, hasSelection: hasSelection, isClick: isClick)
            }

            LuttyDivider()

            // 2. Style & Target (right here — no jumping to another section!)
            VStack(alignment: .leading, spacing: 7) {
                LuttyPicker(
                    "Style",
                    selection: Binding<String?>(
                        get: { layer.styleKey },
                        set: { workspace.applyStyleKey($0, toTrackedObject: layer.id) }
                    ),
                    choices: styleChoices(for: layer),
                    isActive: layer.styleKey != nil
                )
                .optionTooltip("Object Style", detail: "Choose any style to apply directly to this tracked object.")

                quickStyleChips(for: layer)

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
                    accessibilityTitle: "Tracked object style strength",
                    onEditingChanged: workspace.sliderEditing
                )
                .optionTooltip("Strength", detail: "Controls how strongly the style blends onto the tracked object.")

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
                            ? "Keeps the tracked object original and applies the style to everything around it."
                            : "Applies the style only to the tracked object."
                    }
                )
                .optionTooltip(
                    "Apply To",
                    detail: "Style just the tracked object, or flip to Background to keep the object in original colour while styling the scene.",
                    action: .invertMask
                )

                overlayAndInvertActions(for: layer, hasSelection: hasSelection)
            }

            // 3. Optional Refine Edges (collapsed by default)
            refineEdgesGroup(for: layer)
        }
    }

    // MARK: - Prompts & Tracking Subviews

    private func promptSummaryBar(for layer: StyleLayerDecision, prompts: [SmartMaskPrompt]) -> some View {
        let positiveCount = prompts.count(where: {
            if case .point(_, _, true) = $0.kind { return true }
            return false
        })
        let negativeCount = prompts.count(where: {
            if case .point(_, _, false) = $0.kind { return true }
            return false
        })
        let boxCount = prompts.count(where: {
            if case .box = $0.kind { return true }
            return false
        })
        var parts: [String] = []
        let ptCount = positiveCount + negativeCount
        if ptCount > 0 {
            parts.append("\(ptCount) \(ptCount == 1 ? "point" : "points") (+\(positiveCount) / −\(negativeCount))")
        }
        if boxCount > 0 {
            parts.append("\(boxCount) \(boxCount == 1 ? "box" : "boxes")")
        }
        return HStack(spacing: 6) {
            Text(parts.joined(separator: " · "))
                .font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("Undo") {
                smartContext.undoPrompt(layer.id)
            }
            .font(LuttyTheme.captionFont.weight(.medium))
            .buttonStyle(LuttyButtonStyle(compact: true))
            .optionTooltip("Undo Point", detail: "Remove the last placed point or box.")

            Button("Clear") {
                smartContext.clearPrompts(layer.id)
            }
            .font(LuttyTheme.captionFont.weight(.medium))
            .buttonStyle(LuttyButtonStyle(compact: true))
            .optionTooltip("Clear Points", detail: "Clear all points and boxes on this object so you can pick again.")
        }
    }

    @ViewBuilder
    private func trackingStatusAndActions(for layer: StyleLayerDecision, hasSelection: Bool, isClick: Bool) -> some View {
        if let tracking = session.trackingProgress[layer.id] {
            AnalysisInspectorStatusRow(
                input: AnalysisStatusInput(maskTracking: tracking),
                actions: AnalysisStatusActions(cancel: { smartContext.cancelTracking(layer.id) }),
                badgeDetail: "Object tracking runs on this Mac using SAM 2.1 and Vision.",
                showsIndeterminateBar: true
            )
        } else {
            if let status = smartContext.status(layer.id), status != .idle {
                statusBanner(for: layer, status: status)
            }

            if let anchor = clickAnchorTimeOffFrame(for: layer) {
                LuttyStaleBanner(
                    message: "Selection anchored at \(Self.formatTimecode(anchor))",
                    actionTitle: "Jump",
                    actionDetail: "Move the playhead to the frame where this object was picked.",
                    action: { workspace.jumpToSmartMaskAnchor(for: layer.id) },
                    secondaryTitle: "Re-pick Here",
                    secondaryDetail: "Clear points and pick the object on this frame instead.",
                    secondaryAction: { workspace.reanchorSmartMaskHere(for: layer.id) }
                )
            }

            if let banner = smartContext.cutBanner(layer.id) {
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

            if workspace.isVideo && hasSelection {
                let tracked = smartContext.isTracked(layer.id)
                let fullyTracked = smartContext.isFullyTracked(layer.id)
                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    if !tracked {
                        Button("Track Full Clip") {
                            smartContext.track(layer.id, .clip, false)
                        }
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .buttonStyle(LuttyButtonStyle(prominent: true))
                        .optionTooltip("Track Full Clip", detail: "Follow this object across the entire video clip.")

                        Button("Track Shot") {
                            smartContext.track(layer.id, .segment, false)
                        }
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .buttonStyle(LuttyButtonStyle())
                        .optionTooltip("Track Shot", detail: "Follow this object within the current shot only.")
                    } else {
                        if !fullyTracked {
                            Button("Track Full Clip") {
                                smartContext.track(layer.id, .clip, false)
                            }
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .buttonStyle(LuttyButtonStyle())
                            .optionTooltip("Track Full Clip", detail: "Extend tracking across the entire video clip.")
                        }
                        Button("Re-track") {
                            smartContext.track(layer.id, .clip, true)
                        }
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .buttonStyle(LuttyButtonStyle())
                        .optionTooltip("Re-track", detail: "Re-run full-clip tracking from the current frame.")

                        Button("Correct at Playhead") {
                            if isClick {
                                workspace.setClickMaskEditing(true)
                                workspace.status = "Click the object on this frame to correct the track from here"
                            } else {
                                smartContext.correctObjectHere(layer.id)
                            }
                        }
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .buttonStyle(LuttyButtonStyle())
                        .optionTooltip("Correct at Playhead", detail: "Click the object on the current frame if the track drifted or lost it.")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func statusBanner(for layer: StyleLayerDecision, status: SmartMaskStatus) -> some View {
        switch status {
        case .idle:
            EmptyView()
        case .analysing:
            AnalysisInspectorStatusRow(
                input: AnalysisStatusInput(
                    state: .analysing(fraction: nil),
                    feature: "Object Tracking",
                    subject: "object",
                    analysingLabel: "Isolating object…"
                ),
                actions: AnalysisStatusActions(),
                badgeDetail: "Object isolation runs on this Mac using SAM 2.1."
            )
        case .ready(_, _, let isVideo, let sourceTime, let frameRemoved):
            let trackedSummary = smartContext.trackedRangeSummary(layer.id)
            if frameRemoved && trackedSummary == nil {
                AnalysisInspectorStatusRow(
                    input: AnalysisStatusInput(
                        state: .outdated,
                        feature: "Object Tracking",
                        subject: "object",
                        detail: "Frame outside cut"
                    ),
                    actions: AnalysisStatusActions(reanalyse: { smartContext.retry(layer.id) }),
                    badgeDetail: "Object tracking runs on this Mac."
                )
            } else {
                let detail: String? = trackedSummary ?? (isVideo
                    ? (sourceTime.map { "Single frame (\(Self.formatTimecode($0)))" } ?? "Single frame")
                    : "Object isolated")
                AnalysisInspectorStatusRow(
                    input: AnalysisStatusInput(
                        state: .ready(cached: false),
                        feature: "Object Tracking",
                        subject: "object",
                        detail: detail
                    ),
                    actions: AnalysisStatusActions(),
                    badgeDetail: "Object tracking runs on this Mac using SAM 2.1 and Vision."
                )
            }
        case .empty:
            LuttyRowNote("No object detected at that point — click directly on the subject or drag a box around it.")
        case .failed(let reason):
            AnalysisInspectorStatusRow(
                input: AnalysisStatusInput(
                    state: .failed(message: reason),
                    feature: "Object Tracking",
                    subject: "object"
                ),
                actions: AnalysisStatusActions(retry: { smartContext.retry(layer.id) }),
                badgeDetail: "Object tracking runs on this Mac."
            )
        }
    }

    // MARK: - Style & Overlay Helpers

    private func styleChoices(for layer: StyleLayerDecision) -> [LuttyChoice<String?>] {
        let choices = workspace.qualifiedStyleLayerChoices
        var options: [LuttyChoice<String?>] = [.init(nil, "None (Mask Only)")]
        if let key = layer.styleKey, !choices.contains(where: { $0.id == key }) {
            options.append(.init(key, URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent))
        }
        return options + choices.map { .init($0.id, $0.title) }
    }

    private func quickStyleChips(for layer: StyleLayerDecision) -> some View {
        LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
            ForEach(Self.quickStylePicks, id: \.rawValue) { stock in
                let isSelected = layer.styleKey == stock.rawValue
                LuttyChip(
                    stock.title,
                    detail: "Apply \(stock.title) directly to \(layer.name).",
                    isSelected: isSelected
                ) {
                    workspace.applyStyleKey(stock.rawValue, toTrackedObject: layer.id)
                }
            }
            LuttyChip(
                "All Styles…",
                icon: "camera.filters",
                detail: "Open Style Library to hover-preview and apply any built-in or imported style to \(layer.name)."
            ) {
                LuttySectionRegistry.open("styles.library")
                workspace.styleLibraryScrollRequest += 1
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Quick styles for tracked object")
    }

    private func overlayAndInvertActions(for layer: StyleLayerDecision, hasSelection: Bool) -> some View {
        let currentOverlay = smartContext.overlay.wrappedValue
        return HStack(spacing: 6) {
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
                Button {
                    workspace.duplicateStyleLayerWithInvertedMask(layer.id)
                } label: {
                    Text("Style Opposite")
                        .font(LuttyTheme.captionFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .optionTooltip(
                    "Style Opposite",
                    detail: "Duplicates this tracked mask inverted so you can style the object and the background separately."
                )
            }
        }
    }

    // MARK: - Refine Edges Group

    private func refineEdgesGroup(for layer: StyleLayerDecision) -> some View {
        let feather = smartContext.refinement(layer.id, \.feather)
        let expand = smartContext.refinement(layer.id, \.expand)
        let cleanBlack = smartContext.refinement(layer.id, \.cleanBlack)
        let cleanWhite = smartContext.refinement(layer.id, \.cleanWhite)
        let fineEdges = Binding(
            get: { layer.smartMask?.refinement.fineEdges ?? false },
            set: { smartContext.setFineEdges(layer.id, $0) }
        )
        let refinement = layer.smartMask?.refinement ?? SmartMaskRefinement()
        var baseline = SmartMaskRefinement()
        baseline.invert = refinement.invert
        let canReset = refinement != baseline || !layer.strokes.isEmpty

        let refineDetail: String? = {
            var count = 0
            if refinement.feather != 0 { count += 1 }
            if refinement.expand != 0 { count += 1 }
            if refinement.cleanBlack != 0 { count += 1 }
            if refinement.cleanWhite != 0 { count += 1 }
            if refinement.fineEdges { count += 1 }
            guard count > 0 else { return nil }
            return count == 1 ? "1 adjusted" : "\(count) adjusted"
        }()

        return LuttyDisclosure(
            "Refine Edges",
            id: "styles.objectTracking.refine",
            detail: refineDetail,
            level: .group,
            defaultExpanded: false
        ) {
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
            .optionTooltip("Feather", detail: "Softens the transition around the tracked object.")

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
            .optionTooltip("Expand", detail: "Grows or shrinks the tracked mask boundary.")

            LuttyInlineSliderRow(
                title: "Clean Black",
                value: cleanBlack,
                range: SmartMaskRefinement.cleanBlackRange,
                resetTo: 0,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Clean mask blacks",
                onEditingChanged: workspace.sliderEditing
            )
            .optionTooltip("Clean Black", detail: "Removes faint halo outside the object.")

            LuttyInlineSliderRow(
                title: "Clean White",
                value: cleanWhite,
                range: SmartMaskRefinement.cleanWhiteRange,
                resetTo: 0,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Clean mask whites",
                onEditingChanged: workspace.sliderEditing
            )
            .optionTooltip("Clean White", detail: "Solidifies near-opaque interiors of the object mask.")

            Toggle("Fine Edges", isOn: fineEdges)
                .optionTooltip("Fine Edges", detail: "Refines fine hair, fur, wings, and foliage edges against the picture.")
        }
        .resetAction(
            title: "Reset Edge Refinement",
            detail: "Resets feather, expand, clean black/white, and fine edges to defaults. ⌘Z restores them.",
            disabled: !canReset
        ) {
            smartContext.resetRefinement(layer.id)
        }
    }

    private func clickAnchorTimeOffFrame(for layer: StyleLayerDecision) -> Double? {
        guard workspace.isVideo,
              layer.smartMask?.kind == .click,
              !smartContext.isTracked(layer.id),
              let config = layer.smartMask, !config.prompts.isEmpty,
              let anchor = config.sourceTime,
              let current = workspace.currentSmartMaskSourceTime else { return nil }
        let fps = workspace.nativeSourceFPS.isFinite && workspace.nativeSourceFPS > 0
            ? workspace.nativeSourceFPS : 30
        return abs(current - anchor) > (1.0 / fps) ? anchor : nil
    }

    private static func formatTimecode(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00.00" }
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        let hundredths = Int(((seconds - floor(seconds)) * 100).rounded()) % 100
        return String(format: "%02d:%02d.%02d", mins, secs, hundredths)
    }
}

/// Compact row for a single tracked object inside `ObjectTrackingSection`.
/// Uses `LuttyHoverBox` (`ObservableObject`) instead of `@State` for CLT compatibility.
private struct TrackedObjectRow: View {
    let layer: StyleLayerDecision
    let isSelected: Bool
    let styleTitle: String?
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
            .optionTooltip(layer.enabled ? "Hide Object Style" : "Show Object Style",
                           detail: "Temporarily hides or shows this tracked object's style.")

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
                    Image(systemName: "trash")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(layer.name)")
                .optionTooltip("Remove Tracked Object", detail: "Deletes this tracked object layer. ⌘Z restores it.")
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
            Button("Style Opposite (Duplicate Inverted)", action: onDuplicateInverted)
            Divider()
            Button("Remove", role: .destructive, action: onDelete)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.styles.objectTracking.row.\(layer.id.uuidString)")
    }
}

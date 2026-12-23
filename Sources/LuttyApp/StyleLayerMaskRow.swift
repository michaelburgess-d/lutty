import LuttyCore
import SwiftUI

/// Kind-specific smart-mask selection controls rendered inside Level 2's **Selection & Motion** section (`Plan 107`).
/// Handles model download prompts, status/coverage readout, Click/Object `+ Add` / `− Subtract` & prompt management,
/// Depth presets & Near–Far sliders, Person chips, and optional brush refinement for any smart mask.
struct StyleLayerMaskRow<BrushRefinement: View>: View {
    let layer: StyleLayerDecision
    let context: SmartMaskRowContext
    var onEditingChanged: (Bool) -> Void = { _ in }
    var brushRefinementContent: (() -> BrushRefinement)?
    @ObservedObject private var session: SmartMaskSession
    @ObservedObject private var depthSession: DepthSession
    @ObservedObject private var models: ModelStoreController
    @EnvironmentObject private var workspace: Workspace

    init(
        layer: StyleLayerDecision,
        context: SmartMaskRowContext,
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        @ViewBuilder brushRefinementContent: @escaping () -> BrushRefinement
    ) {
        self.layer = layer
        self.context = context
        self.onEditingChanged = onEditingChanged
        self.brushRefinementContent = brushRefinementContent
        _session = ObservedObject(wrappedValue: context.session)
        _depthSession = ObservedObject(wrappedValue: context.depthSession)
        _models = ObservedObject(wrappedValue: context.models)
    }

    fileprivate init(
        layer: StyleLayerDecision,
        context: SmartMaskRowContext,
        onEditingChanged: @escaping (Bool) -> Void,
        optionalBrushRefinement: (() -> BrushRefinement)?
    ) {
        self.layer = layer
        self.context = context
        self.onEditingChanged = onEditingChanged
        self.brushRefinementContent = optionalBrushRefinement
        _session = ObservedObject(wrappedValue: context.session)
        _depthSession = ObservedObject(wrappedValue: context.depthSession)
        _models = ObservedObject(wrappedValue: context.models)
    }

    private var pendingChoice: SmartMaskSession.PendingChoice? {
        context.pending(layer.id)
    }

    private var status: SmartMaskStatus? {
        context.status(layer.id)
    }

    private var maskBadgeDetail: String {
        switch layer.smartMask?.kind {
        case .click:
            return "Object selection uses the SAM 2.1 model on this Mac."
        case .object:
            return "Object masks use Apple Vision detection with SAM 2.1 refinement."
        case .depth:
            return "Depth masks use the Depth Anything V2 model."
        default:
            return "Smart masks are analysed on this Mac."
        }
    }

    private var cameraMatteDetail: String {
        "This matte was captured by the camera and embedded in the photo."
    }

    private var isClickLayer: Bool {
        layer.mask == .smart && layer.smartMask?.kind == .click
    }

    private var isObjectBound: Bool {
        layer.mask == .smart && layer.smartMask?.kind == .object
    }

    private var isObjectPicking: Bool {
        session.objectPickLayerID == layer.id
    }

    private var isObjectLayer: Bool {
        isObjectBound || isObjectPicking
    }

    private var isDepthLayer: Bool {
        layer.mask == .smart && layer.smartMask?.kind == .depth
    }

    private var samReady: Bool {
        models.isReady(CoreMLSAM2Backend.manifestModelID)
    }

    private var depthReady: Bool {
        depthSession.hasCameraAuxiliaryDepth
            || workspace.grade.depthMap != nil
            || models.isReady(CoreMLDepthBackend.manifestModelID)
    }

    private var showsClickDownloadPrompt: Bool {
        guard !samReady else { return false }
        return session.clickDownloadPromptLayerID == layer.id || isClickLayer
    }

    private var showsDepthDownloadPrompt: Bool {
        guard !depthReady else { return false }
        return session.depthDownloadPromptLayerID == layer.id || isDepthLayer
    }

    private var detectedPersonCount: Int {
        min(rawPersonCount, SmartMaskConfig.maximumInstances)
    }

    private var rawPersonCount: Int {
        guard layer.mask == .smart, layer.smartMask?.kind == .person,
              case .ready(let count, _, _, _, _) = status else { return 0 }
        return count
    }

    private var isCrowdFallback: Bool {
        context.isCrowdFallback(layer.id)
    }

    private var isCrowd: Bool {
        isCrowdFallback || rawPersonCount > SmartMaskConfig.maximumInstances
    }

    private var clickInputModeBinding: Binding<SmartMaskClickInputMode> {
        Binding(
            get: { workspace.clickInputMode },
            set: { workspace.clickInputMode = $0 }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showsClickDownloadPrompt {
                clickDownloadCard
            }

            if showsDepthDownloadPrompt {
                depthDownloadCard
            }

            if let status, status != .idle, session.trackingProgress[layer.id] == nil {
                statusRow(status)
            }

            if isDepthLayer {
                depthRangeControls
            }

            if isClickLayer && samReady {
                clickRefineControls
            }

            if isObjectLayer {
                objectControls
            }

            if isCrowd {
                crowdFallbackRow
            } else if detectedPersonCount >= 2 {
                personChips(count: detectedPersonCount)
                if context.personCountVariesInShot(layer.id) {
                    LuttyRowNote("People count changes in this shot — chips use the first frame.")
                }
            }

            if !isClickLayer && !isObjectLayer, let brushRefinementContent {
                let brushBinding = context.brushRefinement(layer.id)
                let showBrush = brushBinding.wrappedValue || !layer.strokes.isEmpty
                if showBrush {
                    brushRefinementContent()
                } else {
                    quickSmartBrushRefineRow(brushBinding: brushBinding)
                }
            }
        }
        .task { await models.refreshIfNeeded() }
    }

    // MARK: - Quick Brush Refine Trigger for Subject / Depth / Person Masks

    private func quickSmartBrushRefineRow(brushBinding: Binding<Bool>) -> some View {
        HStack(spacing: 6) {
            Button {
                workspace.styleBrush.erases = false
                brushBinding.wrappedValue = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .accessibilityHidden(true)
                    Text("Add")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .disabled(!layer.enabled)
            .accessibilityLabel("Add to mask with brush")
            .optionTooltip("+ Add", detail: "Paint with a brush to add missed areas onto this mask.")

            Button {
                workspace.styleBrush.erases = true
                brushBinding.wrappedValue = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "minus")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .accessibilityHidden(true)
                    Text("Subtract")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .disabled(!layer.enabled)
            .accessibilityLabel("Subtract from mask with brush")
            .optionTooltip("− Subtract", detail: "Paint with an eraser brush to remove unwanted areas from this mask.")
        }
    }

    // MARK: - Click / Select Object Controls

    private var clickRefineControls: some View {
        let prompts = layer.smartMask?.prompts ?? []
        let isEditing = workspace.clickMaskEditing && workspace.activeClickMaskLayer?.id == layer.id

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button {
                    workspace.clickMaskEditing = !isEditing
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isEditing ? "checkmark" : "cursorarrow.rays")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .accessibilityHidden(true)
                        Text(isEditing ? "Done Selecting" : (prompts.isEmpty ? "Select on Picture" : "+ Add / − Subtract"))
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(LuttyButtonStyle(prominent: isEditing || prompts.isEmpty))
                .accessibilityLabel(isEditing ? "Done selecting object" : "Select or refine object on picture")
                .optionTooltip(
                    isEditing ? "Done Selecting" : "Refine Selection",
                    detail: isEditing
                        ? "Exits click-selection mode and keeps your selected object."
                        : "Click to add (+), ⌥-click to subtract (−), drag a box, or scribble directly on the preview."
                )
            }

            if isEditing {
                LuttySegments(
                    title: "Selection tool",
                    selection: clickInputModeBinding,
                    choices: [.init(.pointOrBox, "Click / Box"), .init(.smartBrush, "Scribble")],
                    showsTitle: true,
                    detail: { inputMode in
                        inputMode == .smartBrush
                            ? "Scribble over an object to snap the selection to its edges. ⌥-scribble subtracts."
                            : "Click points to add, ⌥-click to subtract, or drag a box around the object."
                    }
                )
                .optionTooltip(
                    "Selection Tool",
                    detail: "Click / Box places include or exclude points. Scribble lets you drag roughly over the object."
                )
            }

            if prompts.isEmpty {
                LuttyRowNote(
                    isEditing
                        ? (workspace.clickInputMode == .smartBrush
                            ? "Scribble over an object on the picture to isolate it. Hold ⌥ to subtract."
                            : "Click an object on the picture to isolate it. Hold ⌥ to subtract, or drag a box.")
                        : "Choose Select on Picture to click or box any object."
                )
            } else {
                clickPromptsStrip(prompts: prompts)
            }
        }
    }

    private func clickPromptsStrip(prompts: [SmartMaskPrompt]) -> some View {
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
        if positiveCount + negativeCount > 0 {
            parts.append("+\(positiveCount) / −\(negativeCount)")
        }
        if boxCount > 0 {
            parts.append(boxCount == 1 ? "1 box" : "\(boxCount) boxes")
        }
        let summary = parts.joined(separator: " · ")

        return HStack(spacing: 6) {
            Text(summary)
                .font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("Undo Point") {
                context.undoPrompt(layer.id)
            }
            .font(LuttyTheme.captionFont.weight(.medium))
            .buttonStyle(LuttyButtonStyle(compact: true))
            .optionTooltip("Undo Point", detail: "Removes the last click or box prompt.")
            .accessibilityLabel("Undo mask prompt")

            Button("Clear") {
                context.clearPrompts(layer.id)
            }
            .font(LuttyTheme.captionFont.weight(.medium))
            .buttonStyle(LuttyButtonStyle(compact: true))
            .optionTooltip("Clear Points", detail: "Removes all click and box prompts from this mask.")
            .accessibilityLabel("Clear mask prompts")
        }
    }

    // MARK: - Download Prompts

    private var clickDownloadCard: some View {
        InlineModelDownloadPrompt(
            modelID: CoreMLSAM2Backend.manifestModelID,
            controller: models,
            dismiss: { context.dismissClickDownload(layer.id) },
            onInstalled: { [layerID = layer.id, context] in
                context.activateClick(layerID)
            },
            fallbackTitle: "Use Quick Subject",
            onFallback: { [layerID = layer.id, context] in
                context.dismissClickDownload(layerID)
                context.choose(layerID, .subject)
            }
        )
    }

    private var depthDownloadCard: some View {
        InlineModelDownloadPrompt(
            modelID: CoreMLDepthBackend.manifestModelID,
            controller: models,
            dismiss: { context.dismissDepthDownload(layer.id) },
            onInstalled: { [layerID = layer.id, context] in
                context.activateDepth(layerID)
            },
            fallbackTitle: "Use Quick Subject",
            onFallback: { [layerID = layer.id, context] in
                context.dismissDepthDownload(layerID)
                context.choose(layerID, .subject)
            }
        )
    }

    // MARK: - Depth Mask Range Controls

    private var depthRangeControls: some View {
        let near = context.depthRange(layer.id, \.near)
        let far = context.depthRange(layer.id, \.far)
        let falloff = context.depthRange(layer.id, \.falloff)
        let current = layer.smartMask?.depthRange ?? DepthMaskRange()
        let picking = depthSession.depthMaskPickLayerID == layer.id

        return VStack(alignment: .leading, spacing: 6) {
            LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
                LuttyChip(
                    "Foreground",
                    detail: "Masks foreground subjects closest to the camera (0%–45% depth).",
                    isSelected: abs(current.near - 0.0) < 0.02 && abs(current.far - 0.45) < 0.02
                ) {
                    context.setDepthRange(layer.id, DepthMaskRange(near: 0.0, far: 0.45, falloff: current.falloff))
                }
                LuttyChip(
                    "Midground",
                    detail: "Masks mid-distance subjects between foreground and background (30%–70% depth).",
                    isSelected: abs(current.near - 0.30) < 0.02 && abs(current.far - 0.70) < 0.02
                ) {
                    context.setDepthRange(layer.id, DepthMaskRange(near: 0.30, far: 0.70, falloff: current.falloff))
                }
                LuttyChip(
                    "Background",
                    detail: "Masks distant background areas farthest from the camera (55%–100% depth).",
                    isSelected: abs(current.near - 0.55) < 0.02 && abs(current.far - 1.0) < 0.02
                ) {
                    context.setDepthRange(layer.id, DepthMaskRange(near: 0.55, far: 1.0, falloff: current.falloff))
                }
                LuttyChip(
                    picking ? "Picking…" : "Pick on Picture",
                    icon: "scope",
                    detail: "Click anywhere in the preview to centre this depth mask range on that depth.",
                    isSelected: picking
                ) {
                    context.togglePickDepth(layer.id)
                }
                .accessibilityLabel("Pick depth range on picture")
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Depth mask range presets")

            LuttyInlineSliderRow(
                title: "Near",
                value: near,
                range: 0...1,
                resetTo: DepthMaskRange().near,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Depth mask near bound",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip("Near", detail: "Closest depth included in this depth mask.")

            LuttyInlineSliderRow(
                title: "Far",
                value: far,
                range: 0...1,
                resetTo: DepthMaskRange().far,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Depth mask far bound",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip("Far", detail: "Farthest depth included in this depth mask.")

            LuttyInlineSliderRow(
                title: "Falloff",
                value: falloff,
                range: 0...1,
                resetTo: DepthMaskRange().falloff,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Depth mask falloff",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip("Falloff", detail: "Softness of the depth transition at the near and far boundaries.")
        }
    }

    // MARK: - Object Controls

    private var objectControls: some View {
        let isFresh = context.objectDetectionIsFresh()
        let objects: [DetectedObject] = isFresh
            ? session.detectedObjects
            : (session.isDetectingObjects ? session.detectedObjects : [])
        let dimmed = !isFresh && session.isDetectingObjects
        let boundIndex = isFresh ? context.boundObjectIndex(layer.id, objects) : nil
        let busy = session.isDetectingObjects || pendingChoice != nil

        return VStack(alignment: .leading, spacing: 6) {
            if !objects.isEmpty {
                LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
                    ForEach(Array(objects.enumerated()), id: \.element.id) { index, object in
                        let pct = Int((object.confidence * 100).rounded())
                        let isBound = boundIndex == index
                        LuttyChip(
                            "\(object.label) \(pct)%",
                            detail: "Click to mask \(object.label).",
                            isSelected: isBound
                        ) {
                            context.bindObject(layer.id, object)
                        }
                        .onHover { hovered in
                            if hovered {
                                context.setHoveredObjectIndex(index)
                            } else if session.hoveredObjectIndex == index {
                                context.setHoveredObjectIndex(nil)
                            }
                        }
                    }
                }
                .disabled(busy || dimmed)
                .opacity(dimmed ? LuttyTheme.disabledOpacity : 1)
                .tutorialTarget(.maskObjectSelect)
            }

            Button {
                context.findObjects(layer.id)
            } label: {
                Text(isFresh ? "Re-scan Frame" : "Detect Objects in Frame")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .disabled(busy)
            .optionTooltip("Detect Objects", detail: "Finds objects in the current frame so you can pick one.",
                           action: .findObjects)
            .tutorialTarget(.maskObjects)
        }
    }

    // MARK: - Status Row

    @ViewBuilder
    private func statusRow(_ status: SmartMaskStatus) -> some View {
        switch status {
        case .idle:
            EmptyView()
        case .empty:
            LuttyRowNote("No matching area found on this frame. Try Select Object or switch to Brush.")
        case .analysing:
            AnalysisInspectorStatusRow(
                input: AnalysisStatusInput(
                    state: .analysing(fraction: nil),
                    feature: "Mask",
                    subject: "mask",
                    analysingLabel: "Finding mask…",
                    fromCamera: context.isCameraOrigin(layer.id)
                ),
                actions: AnalysisStatusActions(),
                badgeDetail: maskBadgeDetail,
                cameraBadgeDetail: cameraMatteDetail
            )
        case .ready(let instanceCount, _, _, _, let frameRemoved):
            if frameRemoved {
                AnalysisInspectorStatusRow(
                    input: AnalysisStatusInput(
                        state: .outdated,
                        feature: "Mask",
                        subject: "mask",
                        detail: "Frame outside cut",
                        fromCamera: context.isCameraOrigin(layer.id)
                    ),
                    actions: AnalysisStatusActions(reanalyse: { context.retry(layer.id) }),
                    badgeDetail: maskBadgeDetail,
                    cameraBadgeDetail: cameraMatteDetail
                )
            } else if context.isCameraOrigin(layer.id) {
                HStack(spacing: 6) {
                    FromCameraBadge(detail: cameraMatteDetail)
                    Spacer(minLength: 4)
                }
            } else if layer.smartMask?.kind == .person && instanceCount == 1 && !isCrowdFallback {
                LuttyRowNote("1 person detected")
            }
        case .failed(let reason):
            AnalysisInspectorStatusRow(
                input: AnalysisStatusInput(
                    state: .failed(message: reason),
                    feature: "Mask",
                    subject: "mask",
                    fromCamera: context.isCameraOrigin(layer.id)
                ),
                actions: AnalysisStatusActions(retry: { context.retry(layer.id) }),
                badgeDetail: maskBadgeDetail,
                cameraBadgeDetail: cameraMatteDetail
            )
        }
    }

    // MARK: - Person Chips

    private var crowdFallbackRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            LuttyRowNote("Everyone is selected. Choose Select One Person to pick someone.")
            Button {
                context.choose(layer.id, .click)
            } label: {
                Text("Select One Person")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .optionTooltip("Select One Person", detail: "Click the person you want in the picture.")
        }
    }

    private func personChips(count: Int) -> some View {
        let selected = Set(layer.smartMask?.instances ?? [])
        let allSelected = selected.isEmpty
        let busy = pendingChoice != nil
        return LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
            LuttyChip(
                "All",
                detail: "Masks every person detected in this frame.",
                isSelected: allSelected
            ) {
                context.setInstances(layer.id, nil)
            }
            .onHover { hovering in
                if hovering { workspace.hoverPersonInstance(nil, for: layer.id) }
            }
            .accessibilityLabel("Mask all people")

            ForEach(1...count, id: \.self) { index in
                let isSelected = selected.contains(index)
                LuttyChip(
                    "Person \(index)",
                    detail: "Include or exclude Person \(index). Hover to highlight on the preview.",
                    isSelected: isSelected
                ) {
                    togglePerson(index, count: count)
                }
                .onHover { hovering in
                    workspace.hoverPersonInstance(hovering ? index : nil, for: layer.id)
                }
                .accessibilityLabel("Mask person \(index)")
            }
        }
        .disabled(busy)
        .onDisappear { workspace.hoverPersonInstance(nil, for: layer.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Detected people")
    }

    private func togglePerson(_ index: Int, count: Int) {
        let current = layer.smartMask?.instances
        var next: Set<Int>
        if let current, !current.isEmpty {
            next = Set(current)
            if next.contains(index) {
                next.remove(index)
            } else {
                next.insert(index)
            }
        } else {
            next = [index]
        }
        if next.isEmpty || next.count >= count {
            context.setInstances(layer.id, nil)
        } else {
            context.setInstances(layer.id, next.sorted())
        }
    }
}

extension StyleLayerMaskRow where BrushRefinement == EmptyView {
    init(
        layer: StyleLayerDecision,
        context: SmartMaskRowContext,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.init(
            layer: layer,
            context: context,
            onEditingChanged: onEditingChanged,
            optionalBrushRefinement: nil
        )
    }
}

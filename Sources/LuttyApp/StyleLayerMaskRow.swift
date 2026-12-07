import LuttyCore
import SwiftUI

/// Mask controls for a single style layer: Mask picker (`Whole`, `Subject`, `Person`, `Click`, `Object`, `Depth`,
/// `Brush`, plus Plan 94 camera auxiliary mattes when present on stills), inline first-use `sam2.1-small` download
/// prompt, on-device / `"From camera"` status, video tracking progress & cut-boundary banner, Click prompt controls,
/// Object detection strip & bind/clear controls, `Invert` toggle, preview `Overlay` menu, person instance chips,
/// and `Refine Mask` (`Feather`, `Expand`, `Fine Edges`, `Refine with Brush`).
struct StyleLayerMaskRow<BrushRefinement: View>: View {
    let layer: StyleLayerDecision
    let context: SmartMaskRowContext
    var onEditingChanged: (Bool) -> Void = { _ in }
    var brushRefinementContent: (() -> BrushRefinement)?
    @ObservedObject private var session: SmartMaskSession
    @ObservedObject private var depthSession: DepthSession
    @ObservedObject private var models: ModelStoreController
    @ObservedObject private var settings = LuttySettings.shared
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

    /// Mask choice whose first-use model download card is open for this layer, so the picker keeps
    /// naming the requested mask (`"Click (Download)"`) instead of snapping back to `Whole`.
    private var downloadPromptChoice: StyleMaskChoice? {
        if session.clickDownloadPromptLayerID == layer.id { return .click }
        if session.depthDownloadPromptLayerID == layer.id { return .depth }
        return nil
    }

    private var activeTitle: String {
        if let pending = pendingChoice {
            return pending.title
        }
        if let downloadPromptChoice {
            return "\(downloadPromptChoice.title) (Download)"
        }
        if isObjectPicking && !isObjectBound {
            return StyleMaskChoice.object.title
        }
        if layer.mask == .smart, let kind = layer.smartMask?.kind, kind.isCameraAuxiliary {
            return "\(kind.title) (Camera)"
        }
        return layer.maskChoice.title
    }

    private var status: SmartMaskStatus? {
        context.status(layer.id)
    }

    /// Engine detail for the shared status row's `OnDeviceBadge` tooltip (UX-201), per mask kind.
    private var maskBadgeDetail: String {
        switch layer.smartMask?.kind {
        case .click:
            return "Click masks use the SAM 2.1 model."
        case .object:
            return "Object masks use Apple Vision detection with SAM 2.1 refinement."
        case .depth:
            return "Depth masks use the Depth Anything V2 model."
        default:
            if isObjectPicking {
                return "Object detection uses Apple Vision on this Mac."
            }
            return "Smart masks are found with Apple Vision."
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

    private var isCorrectingObject: Bool {
        session.objectCorrectionLayerID == layer.id
    }

    private var isObjectLayer: Bool {
        isObjectBound || isObjectPicking
    }

    private var showsFindObjectsButton: Bool {
        isObjectLayer && settings.isSectionExpanded("styles.mask.controls", default: LuttySectionRegistry.defaultExpanded)
    }

    private var isDepthLayer: Bool {
        layer.mask == .smart && layer.smartMask?.kind == .depth
    }

    private var samReady: Bool {
        models.isReady(CoreMLSAM2Backend.manifestModelID)
    }

    private var depthReady: Bool {
        depthSession.hasCameraAuxiliaryDepth || models.isReady(CoreMLDepthBackend.manifestModelID)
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

    /// Uncapped detected person count, so crowds past the 4-instance cap are never silently truncated.
    private var rawPersonCount: Int {
        guard layer.mask == .smart, layer.smartMask?.kind == .person,
              case .ready(let count, _, _, _, _) = status else { return 0 }
        return count
    }

    private var isCrowdFallback: Bool {
        context.isCrowdFallback(layer.id)
    }

    /// True when everyone is masked together: Vision's crowd fallback or more people than instance chips.
    private var isCrowd: Bool {
        isCrowdFallback || rawPersonCount > SmartMaskConfig.maximumInstances
    }

    private var extraCameraMattes: [SmartMaskKind] {
        session.availableCameraMattes.filter(\.isCameraAuxiliary)
    }

    private var hasTaskSpecificControls: Bool {
        if isDepthLayer { return true }
        if isObjectLayer { return true }
        if isClickLayer, samReady, (layer.smartMask?.prompts.isEmpty ?? true), session.trackingProgress[layer.id] == nil {
            return true
        }
        if isClickLayer, let prompts = layer.smartMask?.prompts, !prompts.isEmpty { return true }
        if context.cutBanner(layer.id) != nil, session.trackingProgress[layer.id] == nil { return true }
        if shouldShowVideoTrackingActions { return true }
        if isCrowd || detectedPersonCount >= 2 { return true }
        return false
    }

    private var taskControlsTitle: String {
        if isDepthLayer { return "Depth Range" }
        if isObjectLayer { return "Objects" }
        if isClickLayer { return "Click Points" }
        if isCrowd || detectedPersonCount >= 2 { return "People" }
        return "Tracking"
    }

    /// Explicit binding onto the Workspace Click input mode (`Point / Box` | `Smart Brush`).
    private var clickInputModeBinding: Binding<SmartMaskClickInputMode> {
        Binding(
            get: { workspace.clickInputMode },
            set: { workspace.clickInputMode = $0 }
        )
    }

    /// Anchor frame for this Click mask's prompts when the playhead has moved more than one frame
    /// away on video, or `nil` when the prompts are being viewed on their own frame.
    private var clickAnchorTimeOffFrame: Double? {
        guard context.isVideo, isClickLayer,
              let config = layer.smartMask, !config.prompts.isEmpty,
              let anchor = config.sourceTime,
              let current = workspace.currentSmartMaskSourceTime else { return nil }
        let fps = workspace.nativeSourceFPS.isFinite && workspace.nativeSourceFPS > 0
            ? workspace.nativeSourceFPS : 30
        return abs(current - anchor) > (1.0 / fps) ? anchor : nil
    }

    /// `MM:SS.hh` source timecode matching the tracking summaries, for anchor/static-frame labels.
    private static func formatMaskTimecode(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00.00" }
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        let hundredths = Int(((seconds - floor(seconds)) * 100).rounded()) % 100
        return String(format: "%02d:%02d.%02d", mins, secs, hundredths)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LuttyFormRow("Mask", field: true) { maskMenu }
                .optionTooltip("Mask", detail: "Choose what this style layer affects. Smart masks run on this Mac.")

            actionRow
                .opacity(layer.mask == .whole ? LuttyTheme.disabledOpacity : 1)

            if showsClickDownloadPrompt {
                clickDownloadCard
            }

            if showsDepthDownloadPrompt {
                depthDownloadCard
            }

            if isDepthLayer, let depthProgress = depthSession.analysisProgress {
                AnalysisInspectorStatusRow(
                    input: AnalysisStatusInput(depthProgress: depthProgress),
                    actions: AnalysisStatusActions(cancel: { context.cancelDepthAnalysis() }),
                    badgeDetail: maskBadgeDetail,
                    showsIndeterminateBar: true
                )
            } else if let tracking = session.trackingProgress[layer.id] {
                AnalysisInspectorStatusRow(
                    input: AnalysisStatusInput(maskTracking: tracking),
                    actions: AnalysisStatusActions(cancel: { context.cancelTracking(layer.id) }),
                    badgeDetail: maskBadgeDetail,
                    showsIndeterminateBar: true
                )
            } else if isObjectLayer {
                objectStatusRow
            } else if let status, status != .idle {
                statusRow(status)
            }

            if hasTaskSpecificControls {
                let isDepthRangeDefault = (layer.smartMask?.depthRange ?? DepthMaskRange()) == DepthMaskRange()
                LuttyDisclosure(taskControlsTitle, id: "styles.mask.controls", level: .group, revealed: isObjectPicking || isCorrectingObject) {
                    if isDepthLayer {
                        depthRangeControls
                    }

                    if isObjectLayer {
                        objectControls
                    }

                    if isClickLayer, samReady {
                        clickEditControls
                    }

                    if isClickLayer, samReady, (layer.smartMask?.prompts.isEmpty ?? true),
                       session.trackingProgress[layer.id] == nil {
                        LuttyRowNote(clickInstructionText)
                            .accessibilityLabel("Click mask instructions")
                    }

                    if let anchor = clickAnchorTimeOffFrame {
                        clickAnchorBanner(anchor: anchor)
                    }

                    if isClickLayer, let prompts = layer.smartMask?.prompts, !prompts.isEmpty {
                        clickPromptsStrip(prompts: prompts)
                    }

                    if let banner = context.cutBanner(layer.id), session.trackingProgress[layer.id] == nil {
                        cutBoundaryBanner(banner)
                    }

                    if shouldShowVideoTrackingActions {
                        if isDepthLayer {
                            videoDepthAnalysisRow
                        } else if isObjectBound {
                            objectVideoTrackingActionRow
                        } else {
                            videoTrackingActionRow
                        }
                    }

                    if isCrowd {
                        crowdFallbackRow
                    } else if detectedPersonCount >= 2 {
                        personChips(count: detectedPersonCount)
                        if context.personCountVariesInShot(layer.id) {
                            LuttyRowNote("People count changes in this shot — chips use the first frame.")
                        }
                    }
                }
                .resetAction(
                    title: "Reset Depth Range",
                    detail: "Reset Near, Far and Falloff to default depth bounds. ⌘Z restores them.",
                    target: "default depth bounds",
                    disabled: !isDepthLayer || isDepthRangeDefault
                ) {
                    context.setDepthRange(layer.id, DepthMaskRange())
                }
            }

            if layer.mask == .smart {
                refineDisclosure
            }
        }
        .task { await models.refreshIfNeeded() }
    }

    // MARK: - Mask Picker

    private var maskMenu: some View {
        let currentTitle = activeTitle
        let currentCameraKind: SmartMaskKind? = if let pending = pendingChoice, let k = pending.kind, k.isCameraAuxiliary {
            k
        } else if layer.mask == .smart, let k = layer.smartMask?.kind, k.isCameraAuxiliary {
            k
        } else {
            nil
        }
        let currentChoice: StyleMaskChoice? = currentCameraKind == nil
            ? (pendingChoice?.choice ?? downloadPromptChoice
               ?? (isObjectPicking && !isObjectBound ? .object : layer.maskChoice))
            : nil
        let menuDetail = currentChoice == .object
            ? "Style one detected or brushed object and follow it through the video. Runs on this Mac."
            : "Choose what this style layer affects. Smart masks run on this Mac."

        let maskObjectsTarget: TutorialTarget? = showsFindObjectsButton ? nil : .maskObjects
        return LuttyTitleMenu(
            currentTitle,
            isActive: layer.mask != .whole || isObjectPicking || downloadPromptChoice != nil,
            fillsWidth: true,
            detail: menuDetail,
            accessibilityLabel: "Mask source: \(currentTitle)"
        ) {
            ForEach(StyleMaskChoice.allCases) { choice in
                Button {
                    context.choose(layer.id, choice)
                } label: {
                    if currentChoice == choice {
                        Label(choice.title, systemImage: "checkmark")
                    } else {
                        Text(choice.title)
                    }
                }
                .help(choice == .object
                      ? "Style one detected or brushed object and follow it through the video. Runs on this Mac."
                      : "")
            }
            if !extraCameraMattes.isEmpty {
                Divider()
                Section("From Camera") {
                    ForEach(extraCameraMattes, id: \.rawValue) { kind in
                        Button {
                            context.chooseKind(layer.id, kind)
                        } label: {
                            if currentCameraKind == kind {
                                Label("\(kind.title) (Camera)", systemImage: "checkmark")
                            } else {
                                Text("\(kind.title) (Camera)")
                            }
                        }
                    }
                }
            }
        }
        .accessibilityValue(currentTitle)
        .tutorialTarget(maskObjectsTarget)
    }

    // MARK: - First-use Click Download Prompt

    private var clickDownloadCard: some View {
        InlineModelDownloadPrompt(
            modelID: CoreMLSAM2Backend.manifestModelID,
            controller: models,
            dismiss: {
                context.dismissClickDownload(layer.id)
            },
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
            dismiss: {
                context.dismissDepthDownload(layer.id)
            },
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
        return VStack(alignment: .leading, spacing: 6) {
            LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
                LuttyChip(
                    "Near",
                    detail: "Mask foreground subjects closest to the camera (0%–45% depth).",
                    isSelected: abs(current.near - 0.0) < 0.02 && abs(current.far - 0.45) < 0.02
                ) {
                    context.setDepthRange(layer.id, DepthMaskRange(near: 0.0, far: 0.45, falloff: current.falloff))
                }
                LuttyChip(
                    "Mid",
                    detail: "Mask mid-ground subjects between near and far planes (30%–70% depth).",
                    isSelected: abs(current.near - 0.30) < 0.02 && abs(current.far - 0.70) < 0.02
                ) {
                    context.setDepthRange(layer.id, DepthMaskRange(near: 0.30, far: 0.70, falloff: current.falloff))
                }
                LuttyChip(
                    "Far",
                    detail: "Mask distant background areas farthest from the camera (55%–100% depth).",
                    isSelected: abs(current.near - 0.55) < 0.02 && abs(current.far - 1.0) < 0.02
                ) {
                    context.setDepthRange(layer.id, DepthMaskRange(near: 0.55, far: 1.0, falloff: current.falloff))
                }
                let picking = depthSession.depthMaskPickLayerID == layer.id
                LuttyChip(
                    picking ? "Picking…" : "Pick",
                    icon: "scope",
                    detail: "Click anywhere in the preview to centre this depth mask range on that depth.",
                    isSelected: picking
                ) {
                    context.togglePickDepth(layer.id)
                }
                .accessibilityLabel("Pick depth range in viewer")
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
            .optionTooltip("Near", detail: "Closest depth included in this style layer mask.")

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
            .optionTooltip("Far", detail: "Farthest depth included in this style layer mask.")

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

    private var videoDepthAnalysisRow: some View {
        let summary = context.depthTrackSummary()
        let fullyStabilized = context.depthTrackFullyStabilized()
        return LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
            if summary == nil {
                Button {
                    context.analyzeDepth(.shot, false)
                } label: {
                    Text("Analyse Shot")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .optionTooltip("Analyse Shot Depth", detail: "Stabilises shared depth across this shot.")

                Button {
                    context.analyzeDepth(.clip, false)
                } label: {
                    Text("Analyse Clip")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Analyse Whole Clip Depth", detail: "Stabilises shared depth across the whole clip.")
            } else if !fullyStabilized {
                Button {
                    context.analyzeDepth(.clip, false)
                } label: {
                    Text("Analyse Clip")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Analyse Whole Clip Depth", detail: "Stabilises shared depth across the whole clip.")
            }
        }
    }

    // MARK: - Status & Progress Rows

    private func cutBoundaryBanner(_ banner: SmartMaskCutBanner) -> some View {
        LuttyStaleBanner(
            message: "Mask stops at cut \(banner.cutTimeFormatted)",
            actionTitle: "Re-track Here",
            actionDetail: "Anchor the mask at the playhead and track across this shot.",
            action: { context.track(layer.id, .segment, true) },
            secondaryTitle: "Continue Without Mask",
            secondaryDetail: "Dismiss this cut notice and leave frames after the cut unmasked.",
            secondaryAction: { context.dismissCutBanner(layer.id, banner.cutSourceSeconds) }
        )
    }

    @ViewBuilder
    private func statusRow(_ status: SmartMaskStatus) -> some View {
        if case .empty = status {
            emptyState(status)
        } else if let input = maskStatusInput(status) {
            AnalysisInspectorStatusRow(input: input, actions: maskActions(for: input),
                                       badgeDetail: maskBadgeDetail, cameraBadgeDetail: cameraMatteDetail)
        }
    }

    /// Adapts `SmartMaskStatus` onto the shared five states. A ready matte whose frame was trimmed away is
    /// outdated ("Frame outside cut") with a Re-analyse action, where it was previously only orange text.
    /// Ready wording is composed here rather than read from `SmartMaskStatus.message`, whose execution-location
    /// prefixes are retired by UX-201 (the badge now carries that marker).
    private func maskStatusInput(_ status: SmartMaskStatus) -> AnalysisStatusInput? {
        let cameraOrigin = context.isCameraOrigin(layer.id)
        switch status {
        case .idle, .empty:
            return nil
        case .analysing:
            return AnalysisStatusInput(state: .analysing(fraction: nil), feature: "Smart Mask", subject: "mask",
                                       analysingLabel: Self.strippedDevicePrefix(status.message), fromCamera: cameraOrigin)
        case .ready(let instanceCount, _, let isVideo, let statusSourceTime, let frameRemoved):
            let trackedSummary = isDepthLayer
                ? context.depthTrackSummary().map(AnalysisStatusInput.depthSummaryDetail)
                : context.trackedRangeSummary(layer.id)
            if frameRemoved, trackedSummary == nil {
                return AnalysisStatusInput(state: .outdated, feature: "Smart Mask", subject: "mask",
                                           detail: "Frame outside cut", fromCamera: cameraOrigin)
            }
            let singlePersonDetail: String? = (layer.smartMask?.kind == .person && instanceCount == 1 && !isCrowdFallback)
                ? "1 person"
                : nil
            let boundObjectDetail: String? = (layer.smartMask?.kind == .object)
                ? layer.smartMask?.objectTrack?.name
                : nil
            let detail = [singlePersonDetail, boundObjectDetail,
                          trackedSummary ?? Self.staticFrameDetail(isVideo: isVideo,
                                                                   sourceTime: statusSourceTime ?? layer.smartMask?.sourceTime)]
                .compactMap { $0 }
                .joined(separator: " · ")
            return AnalysisStatusInput(state: .ready(cached: false), feature: "Smart Mask", subject: "mask",
                                       detail: detail.isEmpty ? nil : detail,
                                       fromCamera: cameraOrigin)
        case .failed(let reason):
            return AnalysisStatusInput(state: .failed(message: reason), feature: "Smart Mask", subject: "mask",
                                       fromCamera: cameraOrigin)
        }
    }

    /// Untracked-video ready detail naming the single analysed frame, replacing "Current frame only".
    private static func staticFrameDetail(isVideo: Bool, sourceTime: Double?) -> String? {
        guard isVideo else { return nil }
        guard let sourceTime else { return "Static frame · Track for motion" }
        return "Static frame (\(formatMaskTimecode(sourceTime))) · Track for motion"
    }

    /// Drops a leading execution-location prefix from status text shown beside `OnDeviceBadge()`,
    /// which already carries that marker on the same row.
    private static func strippedDevicePrefix(_ message: String) -> String {
        for prefix in ["On-device · ", "On-Device · "] where message.hasPrefix(prefix) {
            return String(message.dropFirst(prefix.count))
        }
        return message
    }

    private func maskActions(for input: AnalysisStatusInput) -> AnalysisStatusActions {
        switch input.state {
        case .failed:
            AnalysisStatusActions(retry: { context.retry(layer.id) })
        case .outdated:
            AnalysisStatusActions(reanalyse: { context.retry(layer.id) })
        case .analysing, .ready, .paused:
            AnalysisStatusActions()
        }
    }

    private func emptyState(_ status: SmartMaskStatus) -> some View {
        let message: String = if case .empty(let kind) = status, kind == .object {
            "No objects found in this frame — try Sticky Object brush, Click, or another frame."
        } else {
            Self.strippedDevicePrefix(status.message)
        }
        return LuttyEmptyState(message) {
            VStack(alignment: .leading, spacing: 6) {
                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    if !isClickLayer {
                        Button {
                            context.choose(layer.id, .click)
                        } label: {
                            Text("Try Click")
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                        }
                        .buttonStyle(LuttyButtonStyle())
                        .optionTooltip("Try Click", detail: "Click the object directly in the preview.")
                    }
                    Button {
                        context.choose(layer.id, .brush)
                    } label: {
                        Text("Switch to Brush")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                    }
                    .buttonStyle(LuttyButtonStyle())
                    .optionTooltip("Switch to Brush", detail: "Paint the mask by hand instead.")
                    .accessibilityLabel("Switch to Brush")
                }

                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    if context.isCameraOrigin(layer.id) {
                        FromCameraBadge(detail: cameraMatteDetail)
                    }
                    OnDeviceBadge(detail: maskBadgeDetail)
                }
            }
        }
    }

    // MARK: - Object Detection Status & Controls (Plan 15 Stage 1)

    @ViewBuilder
    private var objectStatusRow: some View {
        let isFresh = context.objectDetectionIsFresh()
        if session.isDetectingObjects {
            AnalysisInspectorStatusRow(
                input: AnalysisStatusInput(
                    state: .analysing(fraction: nil),
                    feature: "Object Mask",
                    subject: "objects",
                    analysingLabel: "Finding objects…"
                ),
                actions: AnalysisStatusActions(cancel: { context.cancelObjectDetection() }),
                badgeDetail: maskBadgeDetail
            )
        } else if let pending = pendingChoice, pending.choice == .object, let status, status != .idle {
            statusRow(status)
        } else if let error = session.objectDetectionError {
            AnalysisInspectorStatusRow(
                input: AnalysisStatusInput(
                    state: .failed(message: error),
                    feature: "Object Mask",
                    subject: "objects"
                ),
                actions: AnalysisStatusActions(retry: { context.findObjects(layer.id) }),
                badgeDetail: maskBadgeDetail
            )
        } else if isCorrectingObject, isFresh {
            if session.detectedObjects.isEmpty {
                emptyState(.empty(kind: .object))
            } else {
                let line = "Click the object on this frame to correct the track"
                HStack(spacing: 6) {
                    Image(systemName: "scope")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.accent)
                        .accessibilityHidden(true)
                    Text(line)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    OnDeviceBadge(detail: maskBadgeDetail)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Object track correction")
                .accessibilityValue(line)
            }
        } else if isObjectBound, let status, status != .idle {
            statusRow(status)
        } else if isFresh {
            if session.detectedObjects.isEmpty {
                emptyState(.empty(kind: .object))
            } else {
                let count = session.detectedObjects.count
                let noun = count == 1 ? "object" : "objects"
                let line = "\(count) \(noun) found — click one"
                HStack(spacing: 6) {
                    Image(systemName: "scope")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                    Text(line)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    OnDeviceBadge(detail: maskBadgeDetail)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Object mask status")
                .accessibilityValue(line)
            }
        } else {
            HStack(spacing: 6) {
                Image(systemName: "scope")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
                Text("Find objects in this frame to pick one.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                OnDeviceBadge(detail: maskBadgeDetail)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Object mask status")
            .accessibilityValue("No objects detected for this frame yet")
        }
    }

    private var objectControls: some View {
        let isFresh = context.objectDetectionIsFresh()
        let objects: [DetectedObject] = isFresh
            ? session.detectedObjects
            : (session.isDetectingObjects ? session.detectedObjects : [])
        let dimmed = !isFresh && session.isDetectingObjects
        let boundIndex = isFresh ? context.boundObjectIndex(layer.id, objects) : nil
        let busy = session.isDetectingObjects || pendingChoice != nil
        let findTitle = isFresh ? "Re-find" : "Find Objects"
        let promoteFind = !isObjectBound && (!isFresh || objects.isEmpty)

        return VStack(alignment: .leading, spacing: 6) {
            if !objects.isEmpty {
                LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
                    ForEach(Array(objects.enumerated()), id: \.element.id) { index, object in
                        let pct = Int((object.confidence * 100).rounded())
                        let isBound = boundIndex == index
                        let isHighlighted = !dimmed && session.hoveredObjectIndex == index
                        ObjectMaskChip(
                            label: object.label,
                            confidencePercent: pct,
                            isBound: isBound,
                            isHighlighted: isHighlighted,
                            action: {
                                context.bindObject(layer.id, object)
                            },
                            onHoverChanged: { hovered in
                                if hovered {
                                    context.setHoveredObjectIndex(index)
                                } else if session.hoveredObjectIndex == index {
                                    context.setHoveredObjectIndex(nil)
                                }
                            }
                        )
                        .contextMenu {
                            Button("Mask \(object.label) on This Layer") {
                                context.bindObject(layer.id, object)
                            }
                            Button("New Layer for Object…") {
                                context.newLayerForObject(object)
                            }
                        }
                    }
                }
                .disabled(busy || dimmed)
                .opacity(dimmed ? 0.55 : 1)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Detected objects")
                .tutorialTarget(.maskObjectSelect)
            }

            let findButtonTarget: TutorialTarget? = showsFindObjectsButton ? .maskObjects : nil
            LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                Button {
                    context.findObjects(layer.id)
                } label: {
                    Text(findTitle)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle(prominent: promoteFind))
                .disabled(busy)
                .optionTooltip(findTitle, detail: "Find the objects in this frame so you can pick one.")
                .accessibilityLabel("Find objects in this frame")
                .tutorialTarget(findButtonTarget)

                if isObjectBound {
                    Button {
                        context.clearObject(layer.id)
                    } label: {
                        Text("Clear Object")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                    }
                    .buttonStyle(LuttyButtonStyle())
                    .disabled(busy)
                    .optionTooltip("Clear Object", detail: "Detach this layer from its object. The style stays; the mask returns to Whole Frame.")
                    .accessibilityLabel("Clear object mask")
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: - Video Tracking Actions

    private var shouldShowVideoTrackingActions: Bool {
        guard context.isVideo,
              layer.mask == .smart,
              let config = layer.smartMask,
              config.kind.isSupported,
              !config.kind.isCameraAuxiliary,
              session.trackingProgress[layer.id] == nil else {
            return false
        }
        if config.kind == .depth {
            return depthSession.analysisProgress == nil
        }
        if config.kind == .click && config.prompts.isEmpty { return false }
        if config.kind == .object && (config.objectTrack?.keyframes.isEmpty ?? true) { return false }
        return true
    }

    private var objectVideoTrackingActionRow: some View {
        let tracked = context.isTracked(layer.id)
        let fullyTracked = context.isFullyTracked(layer.id)
        let lostAtPlayhead = context.isObjectLostAtPlayhead(layer.id)
        let busy = session.isDetectingObjects || pendingChoice != nil
        return LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
            if !tracked {
                Button {
                    context.track(layer.id, .segment, false)
                } label: {
                    Text("Track Segment")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .disabled(busy)
                .optionTooltip("Track Segment", detail: "Follow this object across frames until the next cut.")
                .accessibilityLabel("Track object across video")

                Button {
                    context.track(layer.id, .clip, false)
                } label: {
                    Text("Track Whole Clip")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .disabled(busy)
                .optionTooltip("Track Whole Clip", detail: "Follow this object across the entire video clip.")
                .accessibilityLabel("Track object across whole clip")
            } else if !fullyTracked {
                Button {
                    context.track(layer.id, .clip, false)
                } label: {
                    Text("Track Whole Clip")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .disabled(busy)
                .optionTooltip("Track Whole Clip", detail: "Follow this object across the entire video clip.")
                .accessibilityLabel("Track object across whole clip")
            }

            let correctAvailability = ActionAvailability.firstBlocker([
                .when(!busy, item: "Correct Here…", requirement: "wait for object detection to finish"),
                .when(tracked, item: "Correct Here…", requirement: "track this object first"),
            ])
            Button {
                context.correctObjectHere(layer.id)
            } label: {
                Text("Correct Here…")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
            }
            .buttonStyle(LuttyButtonStyle(prominent: tracked && (lostAtPlayhead || isCorrectingObject)))
            .disabled(correctAvailability.isDisabled)
            .optionTooltip(
                "Correct Here…",
                detail: correctAvailability.tooltip(whenEnabled: "Click the object on this frame to fix the track from here.")
            )
            .accessibilityLabel("Correct object track at playhead")

            if tracked {
                Button {
                    context.track(layer.id, .segment, true)
                } label: {
                    Text("Re-track")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .disabled(busy)
                .optionTooltip("Re-track", detail: "Re-track this object across frames until the next cut.")
                .accessibilityLabel("Re-track object across video")
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var videoTrackingActionRow: some View {
        let tracked = context.isTracked(layer.id)
        let fullyTracked = context.isFullyTracked(layer.id)
        return LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
            if !tracked {
                Button {
                    context.track(layer.id, .segment, false)
                } label: {
                    Text("Track Segment")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .optionTooltip("Track Segment", detail: "Track this mask across frames until the next cut.")
                .accessibilityLabel("Track mask across video")

                Button {
                    context.track(layer.id, .clip, false)
                } label: {
                    Text("Track Whole Clip")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Track Whole Clip", detail: "Track this mask across the entire video clip.")
            } else {
                if !fullyTracked {
                    Button {
                        context.track(layer.id, .clip, false)
                    } label: {
                        Text("Track Whole Clip")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                    }
                    .buttonStyle(LuttyButtonStyle())
                    .optionTooltip("Track Whole Clip", detail: "Track this mask across the entire video clip.")
                }
                Button {
                    context.track(layer.id, .segment, true)
                } label: {
                    Text("Re-track")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Re-track", detail: "Re-track this mask starting from the current frame.")
                .accessibilityLabel("Re-track mask across video")
            }
        }
    }

    // MARK: - Invert & Overlay Row

    private var actionRow: some View {
        let invertBinding = Binding(
            get: { layer.maskInverted },
            set: { context.setInverted(layer.id, $0) }
        )
        let currentOverlay = context.overlay.wrappedValue
        let invertAvailability = ActionAvailability.when(
            layer.mask != .whole,
            item: "Invert Mask",
            requirement: "choose a mask first"
        )
        let overlayAvailability = ActionAvailability.when(
            layer.mask != .whole,
            item: "Mask Overlay",
            requirement: "choose a mask first"
        )
        return HStack(spacing: 8) {
            Toggle("Invert", isOn: invertBinding)
                .disabled(invertAvailability.isDisabled)
                .accessibilityLabel("Invert mask")
                .accessibilityValue(layer.maskInverted ? "On" : "Off")
                .optionTooltip(
                    "Invert Mask",
                    detail: invertAvailability.tooltip(whenEnabled: "Apply this layer outside the selected area."),
                    action: .invertMask
                )

            Spacer(minLength: 4)

            // Empty menu detail keeps `LuttyTitleMenu`'s own tooltip dormant so the shortcut-bearing
            // tooltip below is the only one shown for this control.
            LuttyTitleMenu(
                currentOverlay == .off ? "Overlay" : "Overlay: \(currentOverlay.title)",
                systemImage: currentOverlay == .off ? "square.dashed" : "square.on.square.dashed",
                isActive: currentOverlay != .off,
                detail: "",
                accessibilityLabel: "Mask overlay mode"
            ) {
                ForEach(MaskOverlayMode.allCases) { mode in
                    Button {
                        context.overlay.wrappedValue = mode
                    } label: {
                        if currentOverlay == mode {
                            Label(mode.title, systemImage: "checkmark")
                        } else {
                            Text(mode.title)
                        }
                    }
                }
            }
            .disabled(overlayAvailability.isDisabled)
            .fixedSize()
            .accessibilityValue(currentOverlay.title)
            .optionTooltip(
                "Mask Overlay",
                detail: overlayAvailability.tooltip(whenEnabled: "Show the mask area over the preview."),
                action: .toggleMaskOverlay
            )
        }
    }

    // MARK: - Click Edit Session & Anchor Banner

    /// Instruction line for an empty Click mask, matching the live edit session and input mode.
    private var clickInstructionText: String {
        guard workspace.clickMaskEditing else {
            return "Choose Edit Selection to place points on the preview."
        }
        if workspace.clickInputMode == .smartBrush {
            return "Scribble over an object in the preview to mask it. ⌥-scribble to exclude."
        }
        return "Click an object in the preview to mask it. ⌥-click to exclude, or drag a box."
    }

    /// Edit Selection lifecycle plus the `Point / Box` | `Smart Brush` input toggle, mirroring the
    /// Brush and Depth Pick session grammar so Click prompting is never ambiently armed.
    private var clickEditControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                workspace.clickMaskEditing = !workspace.clickMaskEditing
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: workspace.clickMaskEditing ? "checkmark" : "cursorarrow.rays")
                        .accessibilityHidden(true)
                    Text(workspace.clickMaskEditing ? "Done" : "Edit Selection")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle(prominent: workspace.clickMaskEditing))
            .accessibilityLabel(workspace.clickMaskEditing ? "Done editing selection" : "Edit selection")
            .optionTooltip(
                workspace.clickMaskEditing ? "Done" : "Edit Selection",
                detail: workspace.clickMaskEditing
                    ? "Stops placing points and returns the preview to normal clicking. Points stay."
                    : "Places, moves, or removes prompts directly on the preview."
            )

            LuttySegments(
                title: "Click input",
                selection: clickInputModeBinding,
                choices: [.init(.pointOrBox, "Point / Box"), .init(.smartBrush, "Smart Brush")],
                showsTitle: true,
                detail: { inputMode in
                    inputMode == .smartBrush
                        ? "Scribble over an object to snap the selection to its edges."
                        : "Click points, ⌥-click to exclude, or drag a box around the object."
                }
            )
            .disabled(!workspace.clickMaskEditing)
            .optionTooltip("Click Input", detail: "Point / Box places individual prompts. Smart Brush turns a rough scribble into prompts for one object.")
        }
        .accessibilityElement(children: .contain)
    }

    private func clickAnchorBanner(anchor: Double) -> some View {
        LuttyStaleBanner(
            message: "Prompts anchored at \(Self.formatMaskTimecode(anchor))",
            actionTitle: "Jump to Frame",
            actionDetail: "Moves the playhead to the frame these prompts were placed on.",
            action: { workspace.jumpToSmartMaskAnchor(for: layer.id) },
            secondaryTitle: "Re-anchor Here",
            secondaryDetail: "Moves these prompts onto the current frame.",
            secondaryAction: { workspace.reanchorSmartMaskHere(for: layer.id) }
        )
    }

    // MARK: - Click Prompts Strip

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
        let pointCount = positiveCount + negativeCount
        var parts: [String] = []
        if pointCount > 0 {
            let noun = pointCount == 1 ? "point" : "points"
            parts.append("\(pointCount) \(noun) (+\(positiveCount) / −\(negativeCount))")
        }
        if boxCount > 0 {
            let noun = boxCount == 1 ? "box" : "boxes"
            parts.append("\(boxCount) \(noun)")
        }
        let summary = parts.joined(separator: " · ")
        let tokens = prompts.reduce(0) { $0 + $1.tokenCount }

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(summary)
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if tokens >= SmartMaskPrompt.maximumTokens - 2 {
                    Text("\(tokens)/\(SmartMaskPrompt.maximumTokens)")
                        .font(LuttyTheme.secondaryFont.monospacedDigit())
                        .foregroundStyle(tokens >= SmartMaskPrompt.maximumTokens ? LuttyTheme.warning : LuttyTheme.secondary)
                }
            }
            LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                Button {
                    context.undoPrompt(layer.id)
                } label: {
                    Text("Undo Point")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Undo Point", detail: "Remove the last click or box prompt.")
                .accessibilityLabel("Undo mask prompt")

                Button {
                    context.clearPrompts(layer.id)
                } label: {
                    Text("Clear Points")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Clear Points", detail: "Remove all click and box prompts from this mask.")
                .accessibilityLabel("Clear mask prompts")
            }
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: - Person Instance Chips & Crowd Fallback (`UX-212`)

    private var crowdFallbackRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            LuttyRowNote("More than 4 people — masking everyone. Use Click to pick one person.")
            Button {
                context.choose(layer.id, .click)
            } label: {
                Text("Use Click")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
            }
            .buttonStyle(LuttyButtonStyle())
            .optionTooltip("Use Click", detail: "Switches this mask to Click so you can pick an individual person in the preview. ⌘Z restores it.")
            .accessibilityLabel("Use Click to pick one person")
        }
        .accessibilityElement(children: .contain)
    }

    private func personChips(count: Int) -> some View {
        let selected = Set(layer.smartMask?.instances ?? [])
        let allSelected = selected.isEmpty
        let busy = pendingChoice != nil
        return LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
            LuttyChip(
                "All",
                detail: "Include or exclude individual people detected in this frame.",
                isSelected: allSelected
            ) {
                context.setInstances(layer.id, nil)
            }
            .onHover { hovering in
                if hovering { workspace.hoverPersonInstance(nil, for: layer.id) }
            }
            .accessibilityLabel("Mask all people")
            .accessibilityValue(allSelected ? "Selected" : "Not selected")

            ForEach(1...count, id: \.self) { index in
                let isSelected = selected.contains(index)
                LuttyChip(
                    "Person \(index)",
                    detail: "Include or exclude individual people detected in this frame. Hover to highlight this person in the preview.",
                    isSelected: isSelected
                ) {
                    togglePerson(index, count: count)
                }
                .onHover { hovering in
                    workspace.hoverPersonInstance(hovering ? index : nil, for: layer.id)
                }
                .accessibilityLabel("Mask person \(index)")
                .accessibilityValue(isSelected ? "Selected" : "Not selected")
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

    // MARK: - Refine Mask Disclosure

    private var refineDisclosure: some View {
        let feather = context.refinement(layer.id, \.feather)
        let expand = context.refinement(layer.id, \.expand)
        let cleanBlack = context.refinement(layer.id, \.cleanBlack)
        let cleanWhite = context.refinement(layer.id, \.cleanWhite)
        let fineEdgesBinding = Binding(
            get: { layer.smartMask?.refinement.fineEdges ?? false },
            set: { context.setFineEdges(layer.id, $0) }
        )
        let brushBinding = context.brushRefinement(layer.id)
        // `invert` is excluded: Reset preserves it, so an inverted-but-otherwise-default mask
        // must not advertise a reset that visibly does nothing.
        let refinement = layer.smartMask?.refinement ?? SmartMaskRefinement()
        var resetBaseline = SmartMaskRefinement()
        resetBaseline.invert = refinement.invert
        let canResetRefinement = refinement != resetBaseline || !layer.strokes.isEmpty

        let refineDetail: String? = {
            var count = 0
            if (layer.smartMask?.refinement.feather ?? 0) != 0 { count += 1 }
            if (layer.smartMask?.refinement.expand ?? 0) != 0 { count += 1 }
            if (layer.smartMask?.refinement.cleanBlack ?? 0) != 0 { count += 1 }
            if (layer.smartMask?.refinement.cleanWhite ?? 0) != 0 { count += 1 }
            if layer.smartMask?.refinement.fineEdges == true { count += 1 }
            if !layer.strokes.isEmpty { count += 1 }
            guard count > 0 else { return nil }
            return count == 1 ? "1 adjusted" : "\(count) adjusted"
        }()

        // Never force this disclosure open from brush state (`IDEAS.md:7`): refining must not
        // trap the inspector while painting.
        return LuttyDisclosure("Refine Mask", id: "styles.layer.maskRefine", detail: refineDetail,
                               level: .group, defaultExpanded: false) {
            LuttyInlineSliderRow(
                title: "Edge Feather",
                value: feather,
                range: SmartMaskRefinement.featherRange,
                resetTo: 0,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Mask edge feather",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip("Edge Feather", detail: "Soften the transition at the mask edge.")

            LuttyInlineSliderRow(
                title: "Expand",
                value: expand,
                range: SmartMaskRefinement.expandRange,
                resetTo: 0,
                readout: { $0.formatted(.percent.sign(strategy: .always(includingZero: false)).precision(.fractionLength(0))) },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Expand or contract mask",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip("Expand", detail: "Grow or shrink the mask boundary.")

            LuttyInlineSliderRow(
                title: "Clean Black",
                value: cleanBlack,
                range: SmartMaskRefinement.cleanBlackRange,
                resetTo: 0,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Clean mask blacks",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip("Clean Black", detail: "Pushes faint mask haze outside the selection down to clean black.")

            LuttyInlineSliderRow(
                title: "Clean White",
                value: cleanWhite,
                range: SmartMaskRefinement.cleanWhiteRange,
                resetTo: 0,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                labelWidth: 65,
                readoutWidth: 44,
                accessibilityTitle: "Clean mask whites",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip("Clean White", detail: "Pushes near-solid areas inside the selection up to clean white.")

            Toggle("Fine Edges", isOn: fineEdgesBinding)
                .optionTooltip("Fine Edges", detail: "Refine hair, fur, and foliage edges against the image.")
                .accessibilityLabel("Refine fine mask edges")

            let refineBrushAvailability = ActionAvailability.when(
                layer.enabled && layer.hasActiveContent,
                item: "Refine with Brush",
                requirement: !layer.enabled ? "show this layer first" : "choose a style or move an adjustment slider first"
            )
            let refineBrushTarget: TutorialTarget? = brushBinding.wrappedValue ? nil : .maskSticky
            Toggle("Refine with Brush", isOn: brushBinding)
                .disabled(refineBrushAvailability.isDisabled)
                .optionTooltip(
                    "Refine with Brush",
                    detail: refineBrushAvailability.tooltip(whenEnabled: "Paint to add or erase areas on top of the smart mask.")
                )
                .accessibilityLabel("Refine smart mask with brush")
                .tutorialTarget(refineBrushTarget)

            if brushBinding.wrappedValue || !layer.strokes.isEmpty, let brushRefinementContent {
                brushRefinementContent()
            }
        }
        .resetAction(title: "Reset Mask Refinement",
                     detail: "Reset edge feather, expand, clean black/white, fine edges and refinement brush strokes. Invert stays as set.",
                     disabled: !canResetRefinement) {
            context.resetRefinement(layer.id)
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

/// Compact inspector chip for one detected object instance (label + confidence % + bound indicator dot).
/// Mirrors `LuttyChip` tokens and uses `LuttyHoverBox` (`ObservableObject`) for CLT-safe hover tracking.
private struct ObjectMaskChip: View {
    let label: String
    let confidencePercent: Int
    let isBound: Bool
    let isHighlighted: Bool
    let action: () -> Void
    let onHoverChanged: (Bool) -> Void

    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let highlighted = isHighlighted || hover.isHovered
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
        Button(action: action) {
            HStack(spacing: 5) {
                if isBound {
                    Circle()
                        .fill(LuttyTheme.accent)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
                Text(label)
                    .font(LuttyTheme.captionFont.weight(isBound ? .semibold : .medium))
                    .foregroundStyle(isBound ? LuttyTheme.accent : LuttyTheme.primary)
                    .lineLimit(1)
                Text("\(confidencePercent)%")
                    .font(LuttyTheme.microFont.monospacedDigit())
                    .foregroundStyle(isBound ? LuttyTheme.accent.opacity(0.85) : LuttyTheme.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .frame(minHeight: LuttyTheme.segmentMinHeight)
            .background {
                ZStack {
                    if highlighted && !isBound && isEnabled {
                        shape.fill(LuttyTheme.primary.opacity(0.08))
                    }
                    LuttyTheme.optionSurface(selected: isBound, cornerRadius: LuttyTheme.fieldCornerRadius)
                    if highlighted && !isBound && isEnabled {
                        shape.strokeBorder(LuttyTheme.accent.opacity(0.55), lineWidth: 1)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hover.isHovered = inside
            onHoverChanged(inside)
        }
        .opacity(isEnabled ? 1 : LuttyTheme.disabledOpacity)
        .optionTooltip(label, detail: "Click to apply this layer to \(label) only.")
        .accessibilityLabel("\(label), \(confidencePercent) percent, \(isBound ? "bound" : "not bound")")
        .accessibilityAddTraits(isBound ? .isSelected : [])
    }
}

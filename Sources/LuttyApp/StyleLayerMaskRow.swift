import LuttyCore
import SwiftUI

/// Mask controls for a single style layer: Mask picker (`Whole`, `Subject`, `Person`, `Click`, `Brush`, plus
/// Plan 94 camera auxiliary mattes when present on stills), inline first-use `sam2.1-small` download prompt,
/// on-device / `"From camera"` status, video tracking progress & cut-boundary banner, Click prompt controls,
/// `Invert` toggle, preview `Overlay` menu, person instance chips, and `Refine Mask` (`Feather`, `Expand`,
/// `Fine Edges`, `Refine with Brush`).
struct StyleLayerMaskRow: View {
    let layer: StyleLayerDecision
    let context: SmartMaskRowContext
    var onEditingChanged: (Bool) -> Void = { _ in }
    var brushRefinementContent: (() -> AnyView)? = nil
    @ObservedObject private var session: SmartMaskSession
    @ObservedObject private var depthSession: DepthSession
    @ObservedObject private var models: ModelStoreController

    init(
        layer: StyleLayerDecision,
        context: SmartMaskRowContext,
        onEditingChanged: @escaping (Bool) -> Void = { _ in },
        brushRefinementContent: (() -> AnyView)? = nil
    ) {
        self.layer = layer
        self.context = context
        self.onEditingChanged = onEditingChanged
        self.brushRefinementContent = brushRefinementContent
        _session = ObservedObject(wrappedValue: context.session)
        _depthSession = ObservedObject(wrappedValue: context.depthSession)
        _models = ObservedObject(wrappedValue: context.models)
    }

    private var pendingChoice: SmartMaskSession.PendingChoice? {
        context.pending(layer.id)
    }

    private var activeTitle: String {
        if let pending = pendingChoice {
            return pending.title
        }
        if layer.mask == .smart, let kind = layer.smartMask?.kind, kind.isCameraAuxiliary {
            return "\(kind.title) (Camera)"
        }
        return layer.maskChoice.title
    }

    private var status: SmartMaskStatus? {
        context.status(layer.id)
    }

    private var isClickLayer: Bool {
        layer.mask == .smart && layer.smartMask?.kind == .click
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
        guard layer.mask == .smart, layer.smartMask?.kind == .person,
              case .ready(let count, _, _, _, _) = status else { return 0 }
        return min(count, SmartMaskConfig.maximumInstances)
    }

    private var extraCameraMattes: [SmartMaskKind] {
        session.availableCameraMattes.filter(\.isCameraAuxiliary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LuttyFormRow("Mask", field: true) { maskMenu }
                .optionTooltip("Mask", detail: "Choose what this style layer affects. Smart masks run on this Mac.")

            actionRow
                .disabled(layer.mask == .whole)
                .opacity(layer.mask == .whole ? 0.42 : 1)

            if showsClickDownloadPrompt {
                clickDownloadCard
            }

            if showsDepthDownloadPrompt {
                depthDownloadCard
            }

            if isDepthLayer, let depthProgress = depthSession.analysisProgress {
                depthAnalysisProgressRow(depthProgress)
            } else if let tracking = session.trackingProgress[layer.id] {
                trackingProgressRow(tracking)
            } else if let status, status != .idle {
                statusRow(status)
            }

            if isDepthLayer {
                depthRangeControls
            }

            if isClickLayer, samReady, (layer.smartMask?.prompts.isEmpty ?? true),
               session.trackingProgress[layer.id] == nil {
                Text("Click an object in the preview to mask it. ⌥-click to exclude, or drag a box.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Click mask instructions")
            }

            if let banner = context.cutBanner(layer.id), session.trackingProgress[layer.id] == nil {
                cutBoundaryBanner(banner)
            }

            if shouldShowVideoTrackingActions {
                if isDepthLayer {
                    videoDepthAnalysisRow
                } else {
                    videoTrackingActionRow
                }
            }

            if detectedPersonCount >= 2 {
                personChips(count: detectedPersonCount)
            }

            if layer.mask == .smart {
                refineDisclosure
            }

            if isClickLayer, let prompts = layer.smartMask?.prompts, !prompts.isEmpty {
                clickPromptsStrip(prompts: prompts)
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
            ? (pendingChoice?.choice ?? layer.maskChoice)
            : nil

        return Menu {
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
        } label: {
            HStack(spacing: 7) {
                Text(currentTitle).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: LuttyTheme.formControlHeight)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("Mask source: \(currentTitle)")
        .accessibilityValue(currentTitle)
    }

    // MARK: - First-use Click Download Prompt

    private var clickDownloadCard: some View {
        let state = models.availability(CoreMLSAM2Backend.manifestModelID)
        let isDownloading: Bool = if case .active = state { true } else { false }
        return VStack(alignment: .leading, spacing: 6) {
            InlineModelDownloadPrompt(
                modelID: CoreMLSAM2Backend.manifestModelID,
                controller: models,
                dismiss: {
                    context.dismissClickDownload(layer.id)
                },
                onInstalled: { [layerID = layer.id, context] in
                    context.activateClick(layerID)
                },
                basicMode: { [layerID = layer.id, context] in
                    context.dismissClickDownload(layerID)
                    context.choose(layerID, .subject)
                }
            )
            if !isDownloading {
                Button {
                    context.dismissClickDownload(layer.id)
                    context.choose(layer.id, .subject)
                } label: {
                    Text("Use Quick Subject")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Use Quick Subject", detail: "Mask the main subject immediately using Apple Vision with no download.")
                .accessibilityLabel("Use Quick Subject")
            }
        }
    }

    private var depthDownloadCard: some View {
        let state = models.availability(CoreMLDepthBackend.manifestModelID)
        let isDownloading: Bool = if case .active = state { true } else { false }
        return VStack(alignment: .leading, spacing: 6) {
            InlineModelDownloadPrompt(
                modelID: CoreMLDepthBackend.manifestModelID,
                controller: models,
                dismiss: {
                    context.dismissDepthDownload(layer.id)
                },
                onInstalled: { [layerID = layer.id, context] in
                    context.activateDepth(layerID)
                },
                basicMode: { [layerID = layer.id, context] in
                    context.dismissDepthDownload(layerID)
                    context.choose(layerID, .subject)
                }
            )
            if !isDownloading {
                Button {
                    context.dismissDepthDownload(layer.id)
                    context.choose(layer.id, .subject)
                } label: {
                    Text("Use Quick Subject")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Use Quick Subject", detail: "Mask the main subject immediately using Apple Vision with no download.")
            }
        }
    }

    // MARK: - Depth Mask Range Controls

    private var depthRangeControls: some View {
        let near = context.depthRange(layer.id, \.near)
        let far = context.depthRange(layer.id, \.far)
        let falloff = context.depthRange(layer.id, \.falloff)
        let current = layer.smartMask?.depthRange ?? DepthMaskRange()
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                depthPresetChip("Near", selected: abs(current.near - 0.0) < 0.02 && abs(current.far - 0.45) < 0.02) {
                    context.setDepthRange(layer.id, DepthMaskRange(near: 0.0, far: 0.45, falloff: current.falloff))
                }
                depthPresetChip("Mid", selected: abs(current.near - 0.30) < 0.02 && abs(current.far - 0.70) < 0.02) {
                    context.setDepthRange(layer.id, DepthMaskRange(near: 0.30, far: 0.70, falloff: current.falloff))
                }
                depthPresetChip("Far", selected: abs(current.near - 0.55) < 0.02 && abs(current.far - 1.0) < 0.02) {
                    context.setDepthRange(layer.id, DepthMaskRange(near: 0.55, far: 1.0, falloff: current.falloff))
                }
                let picking = depthSession.depthMaskPickLayerID == layer.id
                Button {
                    context.togglePickDepth(layer.id)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "scope")
                            .font(.system(size: 10, weight: .semibold))
                            .accessibilityHidden(true)
                        Text(picking ? "Picking…" : "Pick")
                            .font(LuttyTheme.secondaryFont.weight(picking ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .foregroundStyle(picking ? LuttyTheme.accent : LuttyTheme.primary)
                    .frame(maxWidth: .infinity, minHeight: 24)
                    .background { LuttyTheme.optionSurface(selected: picking, cornerRadius: 5) }
                    .contentShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .optionTooltip("Pick Depth", detail: "Click anywhere in the preview to center this depth mask range on that depth.")
                .accessibilityLabel("Pick depth range in viewer")
                .accessibilityAddTraits(picking ? .isSelected : [])
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Depth mask range presets")

            LuttySlider(
                title: "Near",
                value: near,
                range: 0...1,
                readout: current.near.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0.0,
                accessibilityTitle: "Depth mask near bound",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip("Near", detail: "Closest depth included in this style layer mask.")

            LuttySlider(
                title: "Far",
                value: far,
                range: 0...1,
                readout: current.far.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0.45,
                accessibilityTitle: "Depth mask far bound",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip("Far", detail: "Farthest depth included in this style layer mask.")

            LuttySlider(
                title: "Falloff",
                value: falloff,
                range: 0...1,
                readout: current.falloff.formatted(.percent.precision(.fractionLength(0))),
                resetTo: 0.18,
                accessibilityTitle: "Depth mask falloff",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip("Falloff", detail: "Softness of the depth transition at the near and far boundaries.")
        }
    }

    private func depthPresetChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 24)
                .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: 5) }
                .contentShape(RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func depthAnalysisProgressRow(_ progress: DepthAnalysisProgressState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(progress.detail.isEmpty ? progress.stage : "\(progress.stage) · \(progress.detail)")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                LuttyIconButton(
                    title: "Cancel Depth Analysis",
                    systemImage: "xmark",
                    detail: "Stop stabilizing video depth."
                ) {
                    context.cancelDepthAnalysis()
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
    }

    private var videoDepthAnalysisRow: some View {
        let summary = context.depthTrackSummary()
        let fullyStabilized = context.depthTrackFullyStabilized()
        return HStack(spacing: 6) {
            if summary == nil {
                Button {
                    context.analyzeDepth(.shot, false)
                } label: {
                    Text("Analyze Shot")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .optionTooltip("Analyze Shot Depth", detail: "Stabilize shared depth across this shot.")

                Button {
                    context.analyzeDepth(.clip, false)
                } label: {
                    Text("Analyze Clip")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Analyze Whole Clip Depth", detail: "Stabilize shared depth across the entire clip.")
            } else if !fullyStabilized {
                Button {
                    context.analyzeDepth(.clip, false)
                } label: {
                    Text("Analyze Clip")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Analyze Whole Clip Depth", detail: "Stabilize shared depth across the entire clip.")
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Status & Progress Rows

    private func trackingProgressRow(_ progress: SmartMaskTrackingProgress) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(progress.stage)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                LuttyIconButton(
                    title: "Cancel Tracking",
                    systemImage: "xmark",
                    detail: "Stop tracking this mask."
                ) {
                    context.cancelTracking(layer.id)
                }
            }
            if let fraction = progress.fraction, fraction.isFinite {
                ProgressView(value: min(1, max(0, fraction)))
                    .accessibilityLabel("Mask tracking progress")
                    .accessibilityValue("\(Int((min(1, max(0, fraction)) * 100).rounded())) percent")
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .accessibilityLabel("Mask tracking progress")
                    .accessibilityValue(progress.stage)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func cutBoundaryBanner(_ banner: SmartMaskCutBanner) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "scissors")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text("Mask stops at cut \(banner.cutTimeFormatted)")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Button {
                    context.track(layer.id, .segment, true)
                } label: {
                    Text("Re-track Here")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .optionTooltip("Re-track Here", detail: "Anchor the mask at the playhead and track across this shot.")

                Button {
                    context.dismissCutBanner(layer.id, banner.cutSourceSeconds)
                } label: {
                    Text("Continue Without Mask")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Continue Without Mask", detail: "Dismiss this cut notice and leave frames after the cut unmasked.")
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mask stops at cut \(banner.cutTimeFormatted)")
    }

    @ViewBuilder
    private func statusRow(_ status: SmartMaskStatus) -> some View {
        let cameraOrigin = context.isCameraOrigin(layer.id)
        switch status {
        case .idle:
            EmptyView()

        case .analysing:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
                Text(status.message)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                OnDeviceBadge()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Mask status")
            .accessibilityValue(status.message)

        case .ready(_, _, _, _, let frameRemoved):
            let trackedSummary = isDepthLayer ? context.depthTrackSummary() : context.trackedRangeSummary(layer.id)
            let message: String = if let trackedSummary {
                isDepthLayer ? trackedSummary : "On-device · Ready · \(trackedSummary)"
            } else {
                status.message
            }
            HStack(alignment: .center, spacing: 6) {
                Text(message)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(frameRemoved && trackedSummary == nil ? .orange : LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if cameraOrigin {
                    FromCameraBadge()
                }
                OnDeviceBadge()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Mask status")
            .accessibilityValue(cameraOrigin ? "\(message), From camera" : message)

        case .empty:
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                    Text(status.message)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if cameraOrigin {
                        FromCameraBadge()
                    }
                    OnDeviceBadge()
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Mask status")
                .accessibilityValue(status.message)

                HStack(spacing: 6) {
                    if !isClickLayer {
                        Button {
                            context.choose(layer.id, .click)
                        } label: {
                            Text("Try Click Selection")
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                        }
                        .buttonStyle(LuttyButtonStyle())
                        .optionTooltip("Try Click Selection", detail: "Click the object directly in the preview.")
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
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Mask error")
                .accessibilityValue(reason)

                Button {
                    context.retry(layer.id)
                } label: {
                    Text("Retry")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Retry Mask", detail: "Run on-device mask analysis again.")
                .accessibilityLabel("Retry mask")
            }
        }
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
        return true
    }

    private var videoTrackingActionRow: some View {
        let tracked = context.isTracked(layer.id)
        let fullyTracked = context.isFullyTracked(layer.id)
        return HStack(spacing: 6) {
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
            Spacer(minLength: 0)
        }
    }

    // MARK: - Invert & Overlay Row

    private var actionRow: some View {
        let invertBinding = Binding(
            get: { layer.maskInverted },
            set: { context.setInverted(layer.id, $0) }
        )
        let currentOverlay = context.overlay.wrappedValue
        return HStack(spacing: 8) {
            Toggle("Invert", isOn: invertBinding)
                .accessibilityLabel("Invert mask")
                .accessibilityValue(layer.maskInverted ? "On" : "Off")
                .optionTooltip("Invert Mask", detail: "Apply this layer outside the selected area.")

            Spacer(minLength: 4)

            Menu {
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
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: currentOverlay == .off ? "square.dashed" : "square.on.square.dashed")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(currentOverlay == .off ? LuttyTheme.secondary : LuttyTheme.accent)
                    Text(currentOverlay == .off ? "Overlay" : "Overlay: \(currentOverlay.title)")
                        .font(LuttyTheme.secondaryFont.weight(currentOverlay == .off ? .regular : .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                }
                .foregroundStyle(currentOverlay == .off ? LuttyTheme.primary : LuttyTheme.accent)
                .padding(.horizontal, 8)
                .frame(minHeight: 26)
                .background { LuttyTheme.optionSurface(selected: currentOverlay != .off, cornerRadius: 6) }
                .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel("Mask overlay mode")
            .accessibilityValue(currentOverlay.title)
            .optionTooltip("Mask Overlay", detail: "Show the mask area over the preview.")
        }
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
                        .foregroundStyle(tokens >= SmartMaskPrompt.maximumTokens ? .orange : LuttyTheme.secondary)
                }
            }
            HStack(spacing: 6) {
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

    // MARK: - Person Instance Chips

    private func personChips(count: Int) -> some View {
        let selected = Set(layer.smartMask?.instances ?? [])
        let allSelected = selected.isEmpty
        let busy = pendingChoice != nil
        return MaskChipWrapLayout(horizontalSpacing: 5, verticalSpacing: 5) {
            chipButton(title: "All", selected: allSelected, accessibilityLabel: "Mask all people") {
                context.setInstances(layer.id, nil)
            }
            ForEach(1...count, id: \.self) { index in
                chipButton(
                    title: "Person \(index)",
                    selected: selected.contains(index),
                    accessibilityLabel: "Mask person \(index)"
                ) {
                    togglePerson(index, count: count)
                }
            }
        }
        .disabled(busy)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Detected people")
    }

    private func chipButton(
        title: String,
        selected: Bool,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: 6) }
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(selected ? "Selected" : "Not selected")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(title, detail: "Include or exclude individual people detected in this frame.")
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
        let featherReadout = feather.wrappedValue.formatted(.percent.precision(.fractionLength(0)))
        let expandReadout = expand.wrappedValue.formatted(
            .percent.sign(strategy: .always(includingZero: false)).precision(.fractionLength(0))
        )
        let fineEdgesBinding = Binding(
            get: { layer.smartMask?.refinement.fineEdges ?? false },
            set: { context.setFineEdges(layer.id, $0) }
        )
        let brushBinding = context.brushRefinement(layer.id)
        let canResetRefinement = (layer.smartMask?.refinement ?? SmartMaskRefinement()) != SmartMaskRefinement()
            || !layer.strokes.isEmpty

        return LuttyDisclosure("Refine Mask", id: "styles.layer.maskRefine", level: .group,
                               defaultExpanded: false, revealed: brushBinding.wrappedValue) {
            LuttySlider(
                title: "Edge Feather",
                value: feather,
                range: SmartMaskRefinement.featherRange,
                readout: featherReadout,
                resetTo: 0,
                accessibilityTitle: "Mask edge feather",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip("Edge Feather", detail: "Soften the transition at the mask edge.")

            LuttySlider(
                title: "Expand",
                value: expand,
                range: SmartMaskRefinement.expandRange,
                readout: expandReadout,
                resetTo: 0,
                accessibilityTitle: "Expand or contract mask",
                onEditingChanged: onEditingChanged
            )
            .optionTooltip("Expand", detail: "Grow or shrink the mask boundary.")

            Toggle("Fine Edges", isOn: fineEdgesBinding)
                .optionTooltip("Fine Edges", detail: "Refine hair, fur, and foliage edges against the image.")
                .accessibilityLabel("Refine fine mask edges")

            Toggle("Refine with Brush", isOn: brushBinding)
                .disabled(!layer.enabled || !layer.hasActiveContent)
                .optionTooltip("Refine with Brush", detail: "Paint to add or erase areas on top of the smart mask.")
                .accessibilityLabel("Refine smart mask with brush")

            if brushBinding.wrappedValue || !layer.strokes.isEmpty, let brushRefinementContent {
                brushRefinementContent()
            }
        }
        .resetAction(title: "Reset Mask Refinement",
                     detail: "Reset edge feather, expand, fine edges and refinement brush strokes.",
                     disabled: !canResetRefinement) {
            context.resetRefinement(layer.id)
        }
    }
}

/// Subtle Plan 94 badge marking a matte that came directly from the photo's embedded camera auxiliary data.
private struct FromCameraBadge: View {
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
        .accessibilityLabel("From camera. Embedded camera matte.")
        .optionTooltip("From Camera", detail: "This matte was captured by the camera and embedded in the photo.")
    }
}

/// Compact wrapping row for person-instance chips so up to 5 chips never clip in the 378 pt inspector.
private struct MaskChipWrapLayout: Layout {
    var horizontalSpacing: CGFloat = 5
    var verticalSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + horizontalSpacing + size.width > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            if x > 0 { x += horizontalSpacing }
            x += size.width
            rowHeight = max(rowHeight, size.height)
            totalWidth = max(totalWidth, x)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : totalWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + horizontalSpacing + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            if x > bounds.minX { x += horizontalSpacing }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width
            rowHeight = max(rowHeight, size.height)
        }
    }
}

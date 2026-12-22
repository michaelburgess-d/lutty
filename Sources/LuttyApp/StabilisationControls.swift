import CoreMedia
import LuttyCore
import SwiftUI

/// Picture › Stabilisation collapsible section (video only).
/// Displays all five states (`idle`, `analysing`, `ready`, `stale`, `failed`), live framing readout,
/// drift warning, and the collapsed `Rolling Shutter & Lock` disclosure group.
struct StabilisationControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session: StabilisationSession
    @ObservedObject private var tutorials: GuidedTutorials

    init(workspace: Workspace) {
        self.workspace = workspace
        _session = ObservedObject(wrappedValue: workspace.stabilisationSession)
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    private var isAvailable: Bool {
        workspace.isVideo && workspace.selection != nil
    }

    var body: some View {
        LuttyDisclosure("Stabilisation", id: "picture.stabilisation",
                        systemImage: "camera.metering.center.weighted",
                        detail: headerDetail, busy: isAvailable && session.isAnalysing,
                        expanded: isAvailable ? nil : .constant(false),
                        revealed: isAvailable && revealsStabilisation) {
            content
        }
        .accessory {
            if isAvailable && showsReanalyseAccessory {
                Button("Reanalyse") {
                    workspace.reanalyseStabilisation()
                }
                .font(LuttyTheme.captionFont.weight(.medium))
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel("Reanalyse camera motion")
                .optionTooltip("Reanalyse", detail: "Recompute motion analysis for this clip.")
            }
        }
        .resetAction(title: "Reset Stabilisation",
                     detail: "Turn off stabilisation and restore its default settings.",
                     target: "off",
                     disabled: !workspace.canResetStabilisation) {
            workspace.resetStabilisation()
        }
        .compareAction(
            active: workspace.activeSectionCompare == .stabilisation,
            disabled: !isAvailable || !workspace.grade.stabilisation.enabled,
            help: "Toggle Before/After for Stabilisation."
        ) {
            workspace.toggleSectionCompare(.stabilisation)
        }
        .disabled(!isAvailable)
        .opacity(isAvailable ? 1 : LuttyTheme.disabledOpacity)
        .modifier(StabilisationUnavailableTooltip(active: !isAvailable))
        .paletteTarget(.stabilisation)
    }

    // MARK: - Header Metadata

    private var revealsStabilisation: Bool {
        tutorials.expected == .stabilise
    }

    private var showsReanalyseAccessory: Bool {
        switch session.state {
        case .ready, .stale: true
        case .idle, .analysing, .failed: false
        }
    }

    private var headerDetail: String? {
        guard isAvailable else {
            return workspace.selection != nil ? "Video only" : nil
        }
        switch session.state {
        case .stale:
            return "Outdated"
        case .analysing, .idle, .failed:
            return nil
        case .ready:
            guard workspace.grade.stabilisation.enabled,
                  let solution = workspace.activeStabilisationSolution else { return nil }
            if solution.settings.framing == .keepFullFrame {
                return "Full frame"
            }
            let percent = Int((solution.minimumZoom * 100).rounded())
            return "\(percent)% zoom"
        }
    }

    // MARK: - State Router

    private var usesCameraData: Bool { session.cachedTrack?.camera != nil }

    /// Which motion data is in use, for clips from a camera that can record its own.
    private var motionNote: String? {
        if usesCameraData { return "Using camera motion data." }
        return session.cachedTrack?.motionNote.map { "Using picture analysis. \($0)" }
    }

    /// Engine detail for the shared status row's `OnDeviceBadge` tooltip (UX-201).
    private var badgeDetail: String {
        usesCameraData
            ? "Camera motion comes from the gyro data your camera recorded with this clip."
            : "Camera motion is analysed with Vision registration."
    }

    @ViewBuilder
    private var content: some View {
        if !isAvailable {
            LuttyEmptyState(workspace.selection == nil
                            ? "Select a video clip to stabilise camera motion."
                            : "Video only — select a video clip to stabilise camera motion.")
        } else {
            switch session.state {
            case .idle:
                idleView
            case .analysing:
                if let input = AnalysisStatusInput(stabilisation: session.state) {
                    AnalysisInspectorStatusRow(
                        input: input,
                        actions: AnalysisStatusActions(cancel: { workspace.cancelStabilisationAnalysis() }),
                        badgeDetail: badgeDetail
                    )
                }
            case .stale:
                if let input = AnalysisStatusInput(stabilisation: session.state) {
                    AnalysisInspectorStatusRow(
                        input: input,
                        actions: AnalysisStatusActions(reanalyse: { workspace.reanalyseStabilisation() }),
                        badgeDetail: badgeDetail
                    )
                }
            case .failed:
                if let input = AnalysisStatusInput(stabilisation: session.state) {
                    AnalysisInspectorStatusRow(
                        input: input,
                        actions: AnalysisStatusActions(
                            retry: { workspace.retryStabilisationAnalysis() },
                            secondaryTitle: "Disable",
                            secondaryDetail: "Turn off stabilisation for this clip.",
                            secondaryAction: { workspace.disableStabilisationFromFailure() }
                        ),
                        badgeDetail: badgeDetail
                    )
                }
            case .ready(let cached):
                readyView(cached: cached)
            }
        }
    }

    // MARK: - Idle (Plan 100 calm CTA + concise feedforward)

    private var idleView: some View {
        let defaultCropInPercent = Int((StabilisationSettings.defaultMaxZoom * 100).rounded())
        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            Button {
                workspace.enableStabilisation()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "camera.metering.center.weighted")
                    Text("Stabilise Video")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .accessibilityLabel("Enable video stabilisation")
            .optionTooltip("Enable Stabilisation",
                           detail: "Smooths handheld camera shake on-device using Vision motion analysis.",
                           action: .toggleStabilisation)
            .tutorialTarget(.stabilise, enabled: workspace.isVideo && workspace.selection != nil)

            LuttyRowNote("Steadies handheld shake; crops in up to \(defaultCropInPercent)%. Analysis runs in the background.")

            OnDeviceBadge(detail: badgeDetail)
        }
    }

    // MARK: - Ready

    private func readyView(cached: Bool) -> some View {
        let settings = workspace.grade.stabilisation
        return VStack(alignment: .leading, spacing: 10) {
            // Ready line with the shared badge slot. Reanalyse stays on the section header accessory,
            // so the row itself carries no second copy of that action.
            if let input = AnalysisStatusInput(stabilisation: session.state) {
                AnalysisInspectorStatusRow(input: input, badgeDetail: badgeDetail)
            }
            if let motionNote { LuttyRowNote(motionNote) }

            Toggle("Enable Stabilisation", isOn: enableBinding)
                .font(LuttyTheme.secondaryFont)
                .accessibilityLabel("Enable video stabilisation")
                .optionTooltip("Enable Stabilisation",
                               detail: "Smooths handheld camera shake on-device using Vision motion analysis.",
                               action: .toggleStabilisation)
                .tutorialTarget(.stabilise, enabled: !settings.enabled)

            stabilisationParametersGroup(settings: settings, includeAdvanced: true)
                .disabled(!settings.enabled)
                .opacity(settings.enabled ? 1 : LuttyTheme.disabledOpacity)

            if settings.enabled, let solution = workspace.activeStabilisationSolution {
                if solution.clampedFrameCount > 0 {
                    // No banner button: the remedy is the Max Crop-In slider directly above, named in the text.
                    LuttyErrorBanner(driftWarningText(for: solution, maxZoom: settings.maxZoom))
                }
                Text(framingReadout(for: solution, settings: settings))
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Stabilisation framing summary")
            }
        }
    }

    private func stabilisationParametersGroup(settings: StabilisationSettings, includeAdvanced: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            LuttyFormRow("Mode") {
                LuttySegments(
                    title: "Stabilisation mode",
                    selection: modeBinding,
                    choices: [
                        LuttyChoice(.smooth, "Smooth"),
                        LuttyChoice(.tripod, "Tripod"),
                    ],
                    showsTitle: true,
                    detail: { mode in
                        switch mode {
                        case .smooth: "Dampens handheld shake while keeping pans and tilts."
                        case .tripod: "Locks the frame to a single reference pose."
                        }
                    }
                )
            }
            .optionTooltip("Mode",
                           detail: "Smooth dampens hand shake while keeping pans and tilts. Tripod locks the frame to a single reference pose.")

            if settings.mode == .smooth {
                stabilisationSlider(
                    "Strength",
                    accessibilityName: "Stabilisation strength",
                    value: strengthBinding,
                    range: StabilisationSettings.strengthRange,
                    step: 0.01,
                    readout: "\(Int((settings.strength * 100).rounded()))%",
                    resetTo: StabilisationSettings.defaultStrength,
                    detail: "Controls how aggressively camera movement is smoothed. Higher values require more crop-in."
                )
            }

            stabilisationSlider(
                "Max Crop-In",
                accessibilityName: "Maximum stabilisation crop-in",
                value: maxZoomBinding,
                range: StabilisationSettings.maxZoomRange,
                step: 0.01,
                readout: "\(Int((settings.maxZoom * 100).rounded()))%",
                resetTo: StabilisationSettings.defaultMaxZoom,
                detail: "Limits how far Lutty crops in to hide warped edges. Extreme bumps softly relax instead of adding black bars."
            )

            LuttyFormRow("Framing") {
                LuttySegments(
                    title: "Stabilisation framing",
                    selection: framingBinding,
                    choices: [
                        LuttyChoice(.cropToFill, "Crop to Fill"),
                        LuttyChoice(.keepFullFrame, "Fit (Border)"),
                    ],
                    showsTitle: true,
                    detail: { framing in
                        switch framing {
                        case .cropToFill: "Crops in by the minimum needed to hide black edges."
                        case .keepFullFrame: "Shows raw warp edges without cropping."
                        }
                    }
                )
            }
            .optionTooltip("Framing",
                           detail: "Crop to Fill crops in by the minimum needed to hide black edges. Fit (Border) shows raw warp edges.")

            if includeAdvanced {
                LuttyDisclosure("Rolling Shutter & Lock", id: "picture.stabilisation.advanced",
                                detail: advancedDetail, level: .group) {
                    VStack(alignment: .leading, spacing: 8) {
                        if usesCameraData {
                            // The camera recorded its exact readout time, so there is no amount to choose.
                            LuttyRowNote("Rolling shutter is corrected from the camera's own data.")
                        } else {
                            LuttyFormRow("Rolling Shutter") {
                                LuttySegments(
                                    title: "Rolling shutter reduction",
                                    selection: rollingShutterBinding,
                                    choices: [
                                        LuttyChoice(.off, "Off"),
                                        LuttyChoice(.low, "Low"),
                                        LuttyChoice(.medium, "Med"),
                                        LuttyChoice(.high, "High"),
                                    ],
                                    showsTitle: true,
                                    detail: { _ in
                                        "Reduces diagonal CMOS skew (jello) from fast horizontal shake. Re-runs optical-flow strip analysis when turned on."
                                    }
                                )
                            }
                            .optionTooltip("Rolling Shutter",
                                           detail: "Reduces diagonal CMOS skew (jello) from fast horizontal shake. Re-runs optical-flow strip analysis when turned on.")
                        }

                        if settings.mode == .tripod {
                            LuttyFormRow("Tripod Ref") {
                                HStack(spacing: 6) {
                                    Text(tripodReferenceReadout)
                                        .font(LuttyTheme.secondaryFont.monospacedDigit())
                                        .foregroundStyle(LuttyTheme.secondary)
                                        .lineLimit(1)
                                    Button("Use Playhead") {
                                        workspace.lockTripodToCurrentFrame()
                                    }
                                    .font(LuttyTheme.secondaryFont.weight(.medium))
                                    .buttonStyle(LuttyButtonStyle())
                                    .disabled(workspace.showingTimelineGap)
                                    .accessibilityLabel("Lock tripod to current frame")
                                    .optionTooltip("Use Playhead",
                                                   detail: "Lock this timeline segment to the camera framing at the current playhead.")
                                }
                            }
                        }
                    }
                    .padding(.leading, LuttyTheme.groupIndent)
                }
                .resetAction(title: "Reset Rolling Shutter & Lock",
                             detail: "Reset rolling shutter reduction and tripod reference lock.",
                             target: "off",
                             disabled: !workspace.canResetStabilisationAdvanced) {
                    workspace.resetStabilisationAdvanced()
                }
            }
        }
    }

    // MARK: - Bindings

    private var enableBinding: Binding<Bool> {
        Binding(
            get: { workspace.grade.stabilisation.enabled },
            set: { enabled in
                guard enabled != workspace.grade.stabilisation.enabled else { return }
                workspace.toggleStabilisation()
            }
        )
    }

    private var modeBinding: Binding<StabilisationSettings.Mode> {
        Binding(
            get: { workspace.grade.stabilisation.mode },
            set: { mode in
                workspace.setStabilisationMode(mode)
            }
        )
    }

    private var strengthBinding: Binding<Double> {
        Binding(
            get: { workspace.grade.stabilisation.strength },
            set: { value in
                workspace.setStabilisationStrength(value)
            }
        )
    }

    private var maxZoomBinding: Binding<Double> {
        Binding(
            get: { workspace.grade.stabilisation.maxZoom },
            set: { value in
                workspace.setStabilisationMaxZoom(value)
            }
        )
    }

    private var framingBinding: Binding<StabilisationSettings.Framing> {
        Binding(
            get: { workspace.grade.stabilisation.framing },
            set: { framing in
                workspace.setStabilisationFraming(framing)
            }
        )
    }

    private var rollingShutterBinding: Binding<StabilisationSettings.RollingShutterLevel> {
        Binding(
            get: { workspace.grade.stabilisation.rollingShutter },
            set: { level in
                workspace.setStabilisationRollingShutter(level)
            }
        )
    }

    // MARK: - Formatting & Helpers

    private var advancedDetail: String? {
        let settings = workspace.grade.stabilisation
        if settings.rollingShutter != .off {
            return settings.rollingShutter.title
        }
        if settings.mode == .tripod, let ref = settings.tripodReferenceSourceTime {
            return formatTimestamp(ref)
        }
        return nil
    }

    private var tripodReferenceReadout: String {
        if let ref = workspace.grade.stabilisation.tripodReferenceSourceTime {
            return formatTimestamp(ref)
        }
        return "Start"
    }

    private func framingReadout(for solution: StabilisationSolution, settings: StabilisationSettings) -> String {
        let zoomPercent = Int((solution.minimumZoom * 100).rounded())
        let effW = max(1, Int(solution.effectiveSize.width.rounded()))
        let effH = max(1, Int(solution.effectiveSize.height.rounded()))
        if settings.framing == .keepFullFrame {
            return "Fit (Border) · \(effW) × \(effH) effective"
        }
        if solution.usesCropMargin {
            if zoomPercent <= 100 {
                return "Extra zoom: 0% · Using crop margin"
            }
            return "Extra zoom: \(zoomPercent)% (reusing crop margin)"
        }
        return "Zoom: \(zoomPercent)% · Effective \(effW) × \(effH)"
    }

    private func driftWarningText(for solution: StabilisationSolution, maxZoom: Double) -> String {
        let budget = Int((maxZoom * 100).rounded())
        if let first = solution.clampedRanges.first {
            let timeMap = workspace.stabilisationTimeMap(for: workspace.grade.timeline)
            func mappedSeconds(_ sourceSeconds: Double) -> Double {
                guard let timeMap, sourceSeconds.isFinite, sourceSeconds >= 0 else { return sourceSeconds }
                let cm = CMTime(seconds: sourceSeconds, preferredTimescale: TimelineEdits.timeScale)
                return timeMap.editedTimes(forSourceTime: cm).first?.seconds ?? sourceSeconds
            }
            let startSec = mappedSeconds(first.startSeconds)
            let endSec = mappedSeconds(first.endSeconds)
            let start = formatTimestamp(min(startSec, endSec))
            let end = formatTimestamp(max(startSec, endSec))
            let span = start == end ? start : "\(start)–\(end)"
            let extra = solution.clampedRanges.count > 1 ? " (+\(solution.clampedRanges.count - 1) more)" : ""
            return "Drift exceeds \(budget)% crop-in on \(span)\(extra); raise Max Crop-In or trim clip"
        }
        return "Drift exceeds \(budget)% crop-in on \(solution.clampedFrameCount) frames; raise Max Crop-In or trim clip"
    }

    private func formatTimestamp(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00.0" }
        let totalTenths = Int((seconds * 10).rounded())
        let minutes = totalTenths / 600
        let secs = (totalTenths % 600) / 10
        let tenths = totalTenths % 10
        return String(format: "%d:%02d.%d", minutes, secs, tenths)
    }

    private func stabilisationSlider(
        _ title: String,
        accessibilityName: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        readout: String,
        resetTo defaultValue: Double,
        detail: String
    ) -> some View {
        let position = Binding {
            value.wrappedValue
        } set: { proposed in
            let steps = ((proposed - range.lowerBound) / step).rounded()
            let next = min(range.upperBound, max(range.lowerBound, range.lowerBound + steps * step))
            if next != value.wrappedValue { value.wrappedValue = next }
        }
        return LuttySlider(
            title: title,
            value: position,
            range: range,
            readout: readout,
            resetTo: defaultValue,
            accessibilityTitle: accessibilityName,
            onEditingChanged: workspace.sliderEditing
        )
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: position.wrappedValue += step
            case .decrement: position.wrappedValue -= step
            @unknown default: break
            }
        }
        .onKeyPress(phases: [.down, .repeat]) { press in
            switch press.key {
            case .rightArrow, .upArrow: position.wrappedValue += step
            case .leftArrow, .downArrow: position.wrappedValue -= step
            case .home: position.wrappedValue = range.lowerBound
            case .end: position.wrappedValue = range.upperBound
            default: return .ignored
            }
            return .handled
        }
        .optionTooltip(title, detail: detail)
    }
}

private struct StabilisationUnavailableTooltip: ViewModifier {
    let active: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if active {
            content.optionTooltip("Stabilisation", detail: "Works on video clips. Select a video to use it.")
        } else {
            content
        }
    }
}

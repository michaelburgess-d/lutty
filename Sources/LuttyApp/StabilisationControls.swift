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
                        revealed: isAvailable && revealsStabilisation) {
            content
        }
        .accessory {
            if isAvailable && showsReanalyseAccessory {
                Button("Reanalyse") {
                    workspace.reanalyseStabilisation()
                }
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(LuttyTheme.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 5) }
                .buttonStyle(.plain)
                .accessibilityLabel("Reanalyse camera motion")
                .optionTooltip("Reanalyse", detail: "Recompute motion analysis for this clip.")
            }
        }
        .resetAction(title: "Reset Stabilisation",
                     detail: "Turn off stabilisation and restore its default settings.",
                     disabled: !workspace.canResetStabilisation) {
            workspace.resetStabilisation()
        }
        .disabled(!isAvailable)
        .opacity(isAvailable ? 1 : 0.45)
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
            return "Stale"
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

    @ViewBuilder
    private var content: some View {
        if !isAvailable {
            Text(workspace.selection == nil
                 ? "Select a video clip to stabilise camera motion."
                 : "Video only — select a video clip to stabilise camera motion.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            switch session.state {
            case .idle:
                idleView
            case .analysing(let progress):
                analysingView(progress: progress)
            case .stale:
                staleView
            case .failed(let message):
                failedView(message: message)
            case .ready(let cached):
                readyView(cached: cached)
            }
        }
    }

    // MARK: - Idle

    private var idleView: some View {
        VStack(alignment: .leading, spacing: 6) {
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

            Text("On-device · Vision")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
        }
    }

    // MARK: - Analysing

    private func analysingView(progress: Double) -> some View {
        let clamped = min(1, max(0, progress))
        let percent = Int((clamped * 100).rounded())
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Analysing camera motion… \(percent)%")
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("Cancel") {
                    workspace.cancelStabilisationAnalysis()
                }
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .buttonStyle(LuttyButtonStyle())
                .accessibilityLabel("Cancel motion analysis")
            }
            ProgressView(value: clamped, total: 1)
                .progressViewStyle(.linear)
                .accessibilityLabel("Motion analysis progress")
                .accessibilityValue("\(percent) percent")
            Text("On-device · Vision registration")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
        }
    }

    // MARK: - Stale

    private var staleView: some View {
        VStack(alignment: .leading, spacing: 8) {
            amberBanner("Source clip changed · Reanalyse needed")
            HStack(spacing: 8) {
                Button {
                    workspace.reanalyseStabilisation()
                } label: {
                    Label("Reanalyse", systemImage: "arrow.clockwise")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .accessibilityLabel("Reanalyse camera motion")
                .optionTooltip("Reanalyse", detail: "Recompute motion analysis for this clip.")
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Failed

    private func failedView(message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            amberBanner(message.isEmpty ? "Could not track camera motion reliably" : message)
            HStack(spacing: 8) {
                Button("Retry") {
                    workspace.retryStabilisationAnalysis()
                }
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .accessibilityLabel("Retry motion analysis")

                Button("Disable") {
                    workspace.disableStabilisationFromFailure()
                }
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .buttonStyle(LuttyButtonStyle())
                .accessibilityLabel("Disable video stabilisation")

                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Ready

    private func readyView(cached: Bool) -> some View {
        let settings = workspace.grade.stabilisation
        return VStack(alignment: .leading, spacing: 10) {
            Toggle("Enable Stabilisation", isOn: enableBinding)
                .font(LuttyTheme.secondaryFont)
                .accessibilityLabel("Enable video stabilisation")
                .optionTooltip("Enable Stabilisation",
                               detail: "Smooths handheld camera shake on-device using Vision motion analysis.",
                               action: .toggleStabilisation)
                .tutorialTarget(.stabilise, enabled: !settings.enabled)

            VStack(alignment: .leading, spacing: 10) {
                LuttyFormRow("Mode") {
                    Picker("Stabilisation mode", selection: modeBinding) {
                        Text("Smooth").tag(StabilisationSettings.Mode.smooth)
                        Text("Tripod").tag(StabilisationSettings.Mode.tripod)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel("Stabilisation mode")
                    .accessibilityValue(settings.mode.title)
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
                        detail: "Controls how aggressively camera movement is smoothed. Higher values require more zoom."
                    )
                }

                stabilisationSlider(
                    "Max Zoom",
                    accessibilityName: "Maximum stabilisation zoom",
                    value: maxZoomBinding,
                    range: StabilisationSettings.maxZoomRange,
                    step: 0.01,
                    readout: "\(Int((settings.maxZoom * 100).rounded()))%",
                    resetTo: StabilisationSettings.defaultMaxZoom,
                    detail: "Limits how far Lutty zooms in to hide warped edges. Extreme bumps softly relax instead of adding black bars."
                )

                LuttyFormRow("Framing") {
                    Picker("Stabilisation framing", selection: framingBinding) {
                        Text("Crop to Fill").tag(StabilisationSettings.Framing.cropToFill)
                        Text("Fit (Border)").tag(StabilisationSettings.Framing.keepFullFrame)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel("Stabilisation framing")
                    .accessibilityValue(settings.framing.title)
                }
                .optionTooltip("Framing",
                               detail: "Crop to Fill zooms in by the minimum needed to hide black edges. Keep Full Frame shows raw warp edges.")

                LuttyDisclosure("Rolling Shutter & Lock", id: "picture.stabilisation.advanced",
                                detail: advancedDetail, level: .group) {
                    VStack(alignment: .leading, spacing: 8) {
                        LuttyFormRow("Rolling Shutter") {
                            Picker("Rolling shutter reduction", selection: rollingShutterBinding) {
                                Text("Off").tag(StabilisationSettings.RollingShutterLevel.off)
                                Text("Low").tag(StabilisationSettings.RollingShutterLevel.low)
                                Text("Med").tag(StabilisationSettings.RollingShutterLevel.medium)
                                Text("High").tag(StabilisationSettings.RollingShutterLevel.high)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .accessibilityLabel("Rolling shutter reduction")
                            .accessibilityValue(settings.rollingShutter.title)
                        }
                        .optionTooltip("Rolling Shutter",
                                       detail: "Reduces diagonal CMOS skew (jello) from fast horizontal shake. Re-runs optical-flow strip analysis when turned on.")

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
                    .padding(.leading, 19)
                }
                .resetAction(title: "Reset Rolling Shutter & Lock",
                             detail: "Reset rolling shutter reduction and tripod reference lock.",
                             disabled: !workspace.canResetStabilisationAdvanced) {
                    workspace.resetStabilisationAdvanced()
                }
            }
            .disabled(!settings.enabled)
            .opacity(settings.enabled ? 1 : 0.55)

            if settings.enabled, let solution = workspace.activeStabilisationSolution {
                if solution.clampedFrameCount > 0 {
                    amberBanner(driftWarningText(for: solution, maxZoom: settings.maxZoom))
                }
                Text(framingReadout(for: solution, settings: settings))
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Stabilisation framing summary")
            }

            Text(cached ? "On-device · Cached" : "On-device · Vision")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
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
            return "Drift exceeds \(budget)% zoom on \(span)\(extra); raise Max Zoom or trim clip"
        }
        return "Drift exceeds \(budget)% zoom on \(solution.clampedFrameCount) frames; raise Max Zoom or trim clip"
    }

    private func formatTimestamp(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00.0" }
        let totalTenths = Int((seconds * 10).rounded())
        let minutes = totalTenths / 600
        let secs = (totalTenths % 600) / 10
        let tenths = totalTenths % 10
        return String(format: "%d:%02d.%d", minutes, secs, tenths)
    }

    private func amberBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.orange)
                .accessibilityHidden(true)
            Text(text)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(Color.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.orange.opacity(0.10))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
        }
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
        return VStack(alignment: .leading, spacing: 2) {
            LuttySliderHeader(title: title, value: readout)
            Slider(value: position, in: range, label: { Text(accessibilityName) },
                   onEditingChanged: workspace.sliderEditing)
                .labelsHidden()
                .accessibilityLabel(accessibilityName)
                .accessibilityValue(readout)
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
                .sliderReset(accessibilityName, value: value, to: defaultValue,
                             onReset: { workspace.sliderEditing(false) })
        }
        .optionTooltip(title, detail: detail)
    }
}

private struct StabilisationUnavailableTooltip: ViewModifier {
    let active: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if active {
            content.optionTooltip("Stabilisation", detail: "Video only. Select a video clip to stabilise handheld camera shake.")
        } else {
            content
        }
    }
}

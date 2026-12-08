import AppKit
import AVFoundation
import LuttyCore
import SwiftUI
import LuttyTimeline

/// Captures vertical and horizontal scroll-wheel gestures started directly over a video speed control
/// without hijacking an enclosing inspector `ScrollView` when scrolling past from outside.
struct SpeedScrollWheelOverlay: NSViewRepresentable {
    let isEnabled: Bool
    let onScrollDelta: (Double, Bool) -> Void

    func makeNSView(context: Context) -> SpeedScrollWheelCaptureNSView {
        let view = SpeedScrollWheelCaptureNSView()
        view.isCaptureEnabled = isEnabled
        view.onScrollDelta = onScrollDelta
        return view
    }

    func updateNSView(_ nsView: SpeedScrollWheelCaptureNSView, context: Context) {
        nsView.isCaptureEnabled = isEnabled
        nsView.onScrollDelta = onScrollDelta
    }
}

final class SpeedScrollWheelCaptureNSView: NSView {
    var isCaptureEnabled: Bool = true
    var onScrollDelta: ((Double, Bool) -> Void)?

    private var beganScrollHere = false
    private var capturedScrollGesture = false
    nonisolated(unsafe) private var monitor: Any?

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Let clicks, slider drags, double-click reset, hover and tooltips pass through to SwiftUI.
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorIfNeeded()
        } else if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
            beganScrollHere = false
            capturedScrollGesture = false
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func installMonitorIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self,
                  self.isCaptureEnabled,
                  let window = self.window,
                  event.window === window,
                  !self.isHiddenOrHasHiddenAncestor else {
                return event
            }

            if !event.momentumPhase.isEmpty {
                let shouldConsume = self.capturedScrollGesture
                if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                    self.capturedScrollGesture = false
                }
                return shouldConsume ? nil : event
            }

            let local = self.convert(event.locationInWindow, from: nil)
            let inside = self.bounds.contains(local)

            if !event.phase.isEmpty {
                if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
                    self.beganScrollHere = inside
                    self.capturedScrollGesture = inside
                }
                guard self.beganScrollHere else {
                    self.capturedScrollGesture = false
                    return event
                }
                if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                    self.beganScrollHere = false
                }
            } else {
                self.capturedScrollGesture = false
                guard inside else { return event }
            }

            let dx = Double(event.scrollingDeltaX)
            let dy = Double(event.scrollingDeltaY)
            let hasHorizontal = abs(dx) > 0.01
            let hasVertical = abs(dy) > 0.01
            guard hasHorizontal || hasVertical else {
                return self.capturedScrollGesture ? nil : event
            }

            let horizontalIntent = abs(dx) > abs(dy)
            let rawDelta: Double = if horizontalIntent {
                event.isDirectionInvertedFromDevice ? -dx : dx
            } else {
                dy
            }
            let fine = event.modifierFlags.contains(.option) || event.modifierFlags.contains(.shift)
            let normalized = event.hasPreciseScrollingDeltas ? (rawDelta / 120.0) : (rawDelta * 0.04)
            self.onScrollDelta?(normalized, fine)
            return nil
        }
    }
}

/// Anchored popover for constant segment speed, pitch mode, slow-motion frame synthesis,
/// and interactive speed-ramp editing on a playing timeline section (Plan 42).
struct SegmentSpeedPopover: View {
    @MainActor
    private final class Draft: ObservableObject {
        var lastSegmentID: UUID?
        @Published var logRate: Double = 0
        @Published var draggingSlider = false
        @Published var audioMode: SegmentAudioSpeedMode = .keepPitch
        @Published var userChoseAudioMode = false
        @Published var slowMotionMethod: SlowMotionMethod = .automatic
        @Published var rampExpanded = false
        @Published var rampEnabled = false
        @Published var rampPoints: [SpeedRampPoint] = [
            SpeedRampPoint(sourceFraction: 0, rate: 1),
            SpeedRampPoint(sourceFraction: 1, rate: 1),
        ]
        @Published var retimeOverlays = true
        var scrollCommitTask: Task<Void, Never>?
        var hasPendingScrollCommit = false
    }

    @ObservedObject var workspace: Workspace
    let segment: TimelineSegment
    @StateObject private var draft = Draft()

    private let minLogRate = log2(SpeedRamp.minRate)

    private var maxAllowedRate: Double {
        workspace.maxAllowedSpeedRate(for: segment)
    }

    private var maxLogRate: Double {
        max(minLogRate + 1e-4, log2(max(SpeedRamp.minRate, maxAllowedRate)))
    }

    private var currentConstantRate: Double {
        min(maxAllowedRate, max(SpeedRamp.minRate, pow(2.0, draft.logRate)))
    }

    private var previewRamp: SpeedRamp? {
        draft.rampEnabled ? SpeedRamp(points: draft.rampPoints) : nil
    }

    private var effectiveMinRate: Double {
        if let ramp = previewRamp { return ramp.minRate }
        return currentConstantRate
    }

    private var hasExtremeSpeed: Bool {
        if let ramp = previewRamp {
            let minR = ramp.points.map(\.rate).min() ?? 1.0
            let maxR = ramp.points.map(\.rate).max() ?? 1.0
            return maxR > 4.0 || minR < 0.25
        }
        return currentConstantRate > 4.0 || currentConstantRate < 0.25
    }

    private var sourceSeconds: Double {
        max(0, segment.sourceEnd - segment.sourceStart)
    }

    private var previewEditedSeconds: Double {
        if let ramp = previewRamp {
            let sourceCM = segment.sourceEndTime - segment.sourceStartTime
            return ramp.editedDuration(forSourceDuration: sourceCM).seconds
        }
        return sourceSeconds / max(SpeedRamp.minRate, currentConstantRate)
    }

    private static let popoverPresetValues: [Double] = [0.25, 0.5, 1.0, 2.0, 4.0]

    private var popoverSpeedPresets: [Workspace.SpeedPreset] {
        Workspace.speedPresets.filter { preset in
            Self.popoverPresetValues.contains { abs($0 - preset.value) < 0.005 }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            header
            presetRow
            if !draft.rampEnabled {
                speedSlider
                if maxAllowedRate < SpeedRamp.maxRate - 1e-6 {
                    LuttyRowNote("Maximum speed for this short shot is \(Workspace.speedTitle(maxAllowedRate)).",
                                 font: LuttyTheme.captionFont)
                }
            }
            durationReadout
            LuttyDivider()
            audioModeSection
            if effectiveMinRate < 0.999 && !segment.isConformed {
                slowMotionSection
            }
            LuttyDivider()
            speedRampSection
            retimeOverlaysRow
            LuttyDivider()
            footer
        }
        .padding(14)
        .frame(width: 308)
        .font(LuttyTheme.secondaryFont)
        .controlSize(.small)
        .luttyFormControls()
        .onAppear { syncFromSegment() }
        .onChange(of: segment) { _, _ in syncFromSegment() }
        .onDisappear { flushPendingScrollCommit() }
    }

    private var header: some View {
        let title = SingleClipShotNaming.speedPopoverTitle(
            for: segment,
            in: workspace.timelineSegments,
            rateLabel: Workspace.speedTitle(currentConstantRate),
            rampName: activeRampName
        )
        return HStack(spacing: 6) {
            Label(title, systemImage: "gauge.with.needle")
                .font(LuttyTheme.bodyFont.weight(.semibold))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if segment.isConformed {
                LuttyStatusPill("1:1 Conformed", tint: LuttyTheme.accent, style: .capsule)
            }
        }
    }

    private var activeRampName: String? {
        guard let ramp = previewRamp else { return nil }
        if ramp == SpeedRamp.easeIn() { return "Ease In" }
        if ramp == SpeedRamp.easeOut() { return "Ease Out" }
        if ramp == SpeedRamp.pulseSlowMo() { return "Pulse Slow-Mo" }
        return "Custom"
    }

    private var retimeOverlaysRow: some View {
        let hasTimedText = workspace.hasTimedTextOverlays
        return HStack(spacing: 6) {
            Toggle("Retime overlays with clip", isOn: $draft.retimeOverlays)
                .font(LuttyTheme.secondaryFont)
                .disabled(!hasTimedText)
            if !hasTimedText {
                Spacer(minLength: 4)
                Text("No timed text")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary.opacity(0.65))
            }
        }
        .optionTooltip(
            "Retime Overlays",
            detail: hasTimedText
                ? "Scale and shift timed text overlays so they stay aligned with the clip."
                : "No timed text overlays on this clip to retime."
        )
    }

    private var presetRow: some View {
        HStack(spacing: 5) {
            ForEach(popoverSpeedPresets) { preset in
                let clampedValue = min(maxAllowedRate, max(SpeedRamp.minRate, preset.value))
                let exceedsLimit = preset.value > maxAllowedRate + 1e-6
                let active = !draft.rampEnabled && !exceedsLimit && abs(currentConstantRate - preset.value) < 0.005
                Button {
                    cancelPendingScrollCommit()
                    draft.rampEnabled = false
                    draft.logRate = log2(clampedValue)
                    suggestAudioModeIfNeeded(for: clampedValue)
                    let quantized = Int32(max(10, min(1600, (clampedValue * 100).rounded(.down))))
                    let commitRate = exceedsLimit ? RationalRate(numerator: quantized, denominator: 100) : preset.rate
                    if let rate = commitRate {
                        workspace.setTimelineSpeed(
                            rate: rate,
                            audioMode: draft.audioMode,
                            slowMotionMethod: draft.slowMotionMethod,
                            retimeOverlays: draft.retimeOverlays
                        )
                    }
                } label: {
                    Text(preset.title)
                        .font(LuttyTheme.captionFont.monospacedDigit().weight(active ? .semibold : .medium))
                        .foregroundStyle(active ? LuttyTheme.accent : LuttyTheme.primary)
                        .frame(maxWidth: .infinity, minHeight: LuttyTheme.segmentMinHeight)
                        .background { LuttyTheme.optionSurface(selected: active, cornerRadius: LuttyTheme.fieldCornerRadius) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(exceedsLimit)
                .opacity(exceedsLimit ? LuttyTheme.disabledOpacity : 1)
                .accessibilityLabel("Set shot speed to \(preset.spokenTitle)")
                .accessibilityAddTraits(active ? .isSelected : [])
                .optionTooltip("Speed \(preset.title)", detail: "Set constant shot speed to \(preset.spokenTitle).")
            }
        }
    }

    private var speedSlider: some View {
        let formattedAX = String(format: "%.2f×", locale: Locale(identifier: "en_US_POSIX"), currentConstantRate)
        let canAdjust = maxAllowedRate > SpeedRamp.minRate + 1e-6
        return VStack(alignment: .leading, spacing: 2) {
            LuttySliderHeader(title: "Speed", value: Workspace.speedTitle(currentConstantRate))
            Slider(
                value: $draft.logRate,
                in: minLogRate...maxLogRate,
                onEditingChanged: { editing in
                    if editing { cancelPendingScrollCommit() }
                    draft.draggingSlider = editing
                    if !editing {
                        commitConstantSpeed()
                    }
                }
            )
            .labelsHidden()
            .accessibilityLabel("Shot speed")
            .accessibilityValue(formattedAX)
            .sliderReset("Shot speed", value: $draft.logRate, to: 0, defaultLabel: "1×", undoable: true) {
                cancelPendingScrollCommit()
                commitConstantSpeed()
            }
            Text("Scroll over speed area to adjust · ⌥ fine")
                .font(LuttyTheme.microFont)
                .foregroundStyle(LuttyTheme.muted)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .overlay {
            SpeedScrollWheelOverlay(isEnabled: canAdjust) { delta, fine in
                applySpeedScroll(delta, fine: fine)
            }
        }
        .disabled(!canAdjust)
        .optionTooltip(
            "Shot Speed",
            detail: "Adjust constant playback rate smoothly on a logarithmic scale. Scroll vertically or horizontally over this area to increase or decrease speed (hold ⌥ or ⇧ for fine steps)."
        )
        .onChange(of: draft.logRate) { _, newValue in
            let rate = min(maxAllowedRate, max(SpeedRamp.minRate, pow(2.0, newValue)))
            if draft.draggingSlider {
                suggestAudioModeIfNeeded(for: rate)
            }
        }
    }

    private var durationReadout: some View {
        let editedText = previewEditedSeconds.formatted(.number.precision(.fractionLength(2)))
        let sourceText = sourceSeconds.formatted(.number.precision(.fractionLength(2)))
        return Text("Duration: \(editedText) s (from \(sourceText) s source)")
            .font(LuttyTheme.secondaryFont.monospacedDigit())
            .foregroundStyle(LuttyTheme.secondary)
            .accessibilityLabel("Edited duration \(editedText) seconds from \(sourceText) seconds source")
    }

    private var audioModeSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            LuttyGroupLabel("Audio Pitch", detail: workspace.hasAudioTrack ? nil : "No audio track")
            LuttySegments(
                title: "Audio Pitch",
                selection: Binding(
                    get: { draft.audioMode },
                    set: { mode in
                        draft.userChoseAudioMode = true
                        draft.audioMode = mode
                        commitCurrentSettings()
                    }
                ),
                choices: SegmentAudioSpeedMode.allCases.map { LuttyChoice($0, audioModeTitle($0)) },
                showsTitle: true,
                detail: { audioModeTooltip($0) }
            )
            .disabled(!workspace.hasAudioTrack)
            .opacity(workspace.hasAudioTrack ? 1 : LuttyTheme.disabledOpacity)
            if workspace.hasAudioTrack && hasExtremeSpeed {
                LuttyRowNote("Extreme speeds sound cleanest when silent or varispeed.", font: LuttyTheme.captionFont)
            }
        }
    }

    private var slowMotionSection: some View {
        let capability = SlowMotionCapability.current
        let detail = capability.opticalFlowAvailable
            ? "Choose how intermediate frames are synthesised for slow motion. Automatic uses Optical Flow on this Mac."
            : "Choose how intermediate frames are synthesised for slow motion. Automatic uses linear Frame Blend on this Mac; Optical Flow requires macOS 15.4+ on Apple Silicon."
        return VStack(alignment: .leading, spacing: 5) {
            LuttyPicker(
                "Slow-Mo Frames",
                selection: Binding(
                    get: { draft.slowMotionMethod },
                    set: { next in
                        draft.slowMotionMethod = next
                        commitCurrentSettings()
                    }
                ),
                choices: SlowMotionMethod.allCases.map { .init($0, slowMotionTitle($0)) }
            )
            .optionTooltip("Slow-Mo Frames", detail: detail)
            if draft.slowMotionMethod == .opticalFlow && !capability.opticalFlowAvailable {
                LuttyRowNote("Optical Flow requires macOS 15.4+ on Apple Silicon; using Frame Blend.", font: LuttyTheme.captionFont)
            }
        }
    }

    private var speedRampSection: some View {
        let rampTitle = draft.rampEnabled
            ? "Speed Ramp · \(activeRampName ?? "On")"
            : "Speed Ramp · Off"
        return DisclosureGroup(rampTitle, isExpanded: $draft.rampExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Enable speed ramp", isOn: Binding(
                    get: { draft.rampEnabled },
                    set: { enabled in
                        draft.rampEnabled = enabled
                        if enabled {
                            if draft.rampPoints.count < 2 {
                                draft.rampPoints = SpeedRamp.easeIn().points
                            }
                            commitRamp()
                        } else {
                            workspace.setTimelineSpeedRamp(
                                nil,
                                audioMode: draft.audioMode,
                                slowMotionMethod: draft.slowMotionMethod,
                                retimeOverlays: draft.retimeOverlays
                            )
                        }
                    }
                ))
                .optionTooltip("Enable Speed Ramp",
                               detail: "Vary speed smoothly across this shot using a curve instead of one constant rate.")

                HStack(spacing: 4) {
                    rampPresetButton("Ease In") { applyRampPreset(.easeIn()) }
                    rampPresetButton("Ease Out") { applyRampPreset(.easeOut()) }
                    rampPresetButton("Dip") { applyRampPreset(.pulseSlowMo()) }
                    rampPresetButton("Flat") {
                        draft.rampEnabled = false
                        draft.logRate = 0
                        workspace.setTimelineSpeedRamp(
                            nil,
                            audioMode: draft.audioMode,
                            slowMotionMethod: draft.slowMotionMethod,
                            retimeOverlays: draft.retimeOverlays
                        )
                    }
                }

                if draft.rampEnabled {
                    SpeedRampCurveEditor(points: $draft.rampPoints) {
                        draft.rampEnabled = true
                        commitRamp()
                    }
                    .frame(height: 112)
                    .optionTooltip(
                        "Speed Ramp Curve",
                        detail: "Click curve to add up to 6 points. Drag points to shape speed; right-click or double-click an interior point to remove it."
                    )
                }
            }
            .padding(.top, 6)
        }
    }

    private func rampPresetButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(LuttyTheme.captionFont.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 24)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .optionTooltip("Ramp Preset — \(title)", detail: "Apply the \(title) speed-ramp curve to this shot.")
    }

    private var footer: some View {
        HStack {
            Button("Reset to 1×") {
                cancelPendingScrollCommit()
                draft.rampEnabled = false
                draft.logRate = 0
                draft.audioMode = .keepPitch
                draft.userChoseAudioMode = false
                draft.slowMotionMethod = .automatic
                workspace.resetSelectedSegmentSpeed(retimeOverlays: draft.retimeOverlays)
            }
            .disabled(segment.ramp == nil && (segment.rationalRate?.isUnit ?? true)
                      && segment.audioMode == .keepPitch && segment.slowMotionMethod == .automatic)
            Spacer()
            Button("Done") {
                workspace.showingSegmentSpeedPopover = false
            }
            .keyboardShortcut(.defaultAction)
        }
    }

    private func syncFromSegment() {
        cancelPendingScrollCommit()
        let segmentChanged = draft.lastSegmentID != segment.id
        if segmentChanged {
            draft.lastSegmentID = segment.id
            draft.userChoseAudioMode = false
        }
        let rate = segment.rationalRate?.value ?? 1.0
        draft.logRate = log2(min(maxAllowedRate, max(SpeedRamp.minRate, rate)))
        draft.audioMode = segment.audioMode
        draft.slowMotionMethod = segment.slowMotionMethod
        if let ramp = segment.ramp {
            draft.rampEnabled = true
            draft.rampExpanded = true
            draft.rampPoints = ramp.points
        } else {
            draft.rampEnabled = false
            if segmentChanged {
                draft.rampExpanded = false
            }
            draft.rampPoints = [
                SpeedRampPoint(sourceFraction: 0, rate: rate),
                SpeedRampPoint(sourceFraction: 1, rate: rate),
            ]
        }
    }

    private func suggestAudioModeIfNeeded(for rate: Double) {
        guard workspace.hasAudioTrack, !draft.userChoseAudioMode else { return }
        if rate > 4.0 || rate < 0.25 {
            draft.audioMode = .mute
        } else if draft.audioMode == .mute {
            draft.audioMode = .keepPitch
        }
    }

    private func applyRampPreset(_ ramp: SpeedRamp) {
        draft.rampEnabled = true
        draft.rampExpanded = true
        draft.rampPoints = ramp.points
        commitRamp()
    }

    private func commitCurrentSettings() {
        if draft.rampEnabled {
            commitRamp()
        } else {
            commitConstantSpeed()
        }
    }

    private func applySpeedScroll(_ normalizedDelta: Double, fine: Bool) {
        guard !draft.rampEnabled, maxAllowedRate > SpeedRamp.minRate + 1e-6 else { return }
        let span = maxLogRate - minLogRate
        guard span > 0 else { return }
        let factor = fine ? 0.12 : 0.45
        let next = min(maxLogRate, max(minLogRate, draft.logRate + normalizedDelta * span * factor))
        guard abs(next - draft.logRate) > 1e-6 else { return }
        draft.logRate = next
        suggestAudioModeIfNeeded(for: currentConstantRate)
        draft.hasPendingScrollCommit = true
        draft.scrollCommitTask?.cancel()
        draft.scrollCommitTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            draft.hasPendingScrollCommit = false
            draft.scrollCommitTask = nil
            commitConstantSpeed()
        }
    }

    private func cancelPendingScrollCommit() {
        draft.scrollCommitTask?.cancel()
        draft.scrollCommitTask = nil
        draft.hasPendingScrollCommit = false
    }

    private func flushPendingScrollCommit() {
        let pending = draft.hasPendingScrollCommit
        cancelPendingScrollCommit()
        if pending && !draft.rampEnabled {
            commitConstantSpeed()
        }
    }

    private func commitConstantSpeed() {
        let rateValue = min(maxAllowedRate, max(SpeedRamp.minRate, currentConstantRate))
        let quantized = Int32(max(10, min(1600, (rateValue * 100).rounded(.down))))
        guard let rate = RationalRate(numerator: quantized, denominator: 100) else { return }
        workspace.setTimelineSpeed(
            rate: rate,
            audioMode: draft.audioMode,
            slowMotionMethod: draft.slowMotionMethod,
            retimeOverlays: draft.retimeOverlays
        )
    }

    private func commitRamp() {
        guard let ramp = SpeedRamp(points: draft.rampPoints) else { return }
        workspace.setTimelineSpeedRamp(
            ramp,
            audioMode: draft.audioMode,
            slowMotionMethod: draft.slowMotionMethod,
            retimeOverlays: draft.retimeOverlays
        )
    }

    private func audioModeTitle(_ mode: SegmentAudioSpeedMode) -> String {
        switch mode {
        case .keepPitch: "Keep Pitch"
        case .varispeed: "Varispeed"
        case .mute: "Silent"
        }
    }

    private func audioModeTooltip(_ mode: SegmentAudioSpeedMode) -> String {
        switch mode {
        case .keepPitch: "Keeps voices and instruments at their original pitch when speed changes."
        case .varispeed: "Lets pitch rise and fall naturally with speed."
        case .mute: "Silences this shot's audio only."
        }
    }

    private func slowMotionTitle(_ method: SlowMotionMethod) -> String {
        switch method {
        case .automatic: "Automatic"
        case .nearest: "Nearest"
        case .blend: "Blend"
        case .opticalFlow: "Optical Flow"
        }
    }
}

/// Interactive monotone cubic speed-ramp curve editor (2–6 control points, log-rate vertical axis).
struct SpeedRampCurveEditor: View {
    @Binding var points: [SpeedRampPoint]
    let onCommit: () -> Void
    @StateObject private var draggedIndex = ValueBox<Int?>(nil)

    private let minLog = log2(0.1)
    private let maxLog = log2(16.0)
    private let guides: [Double] = [0.25, 0.5, 1.0, 2.0, 4.0, 8.0]

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let inset = CGSize(width: 26, height: 10)
            let plot = CGRect(
                x: inset.width,
                y: inset.height,
                width: max(1, size.width - inset.width - 8),
                height: max(1, size.height - inset.height * 2)
            )
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                    .fill(LuttyTheme.canvas.opacity(0.6))
                    .overlay {
                        RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                            .strokeBorder(LuttyTheme.divider, lineWidth: 1)
                    }

                Canvas { ctx, _ in
                    for guide in guides {
                        let y = yForRate(guide, in: plot)
                        var line = Path()
                        line.move(to: CGPoint(x: plot.minX, y: y))
                        line.addLine(to: CGPoint(x: plot.maxX, y: y))
                        ctx.stroke(
                            line,
                            with: .color(LuttyTheme.primary.opacity(guide == 1.0 ? 0.28 : 0.1)),
                            lineWidth: guide == 1.0 ? 1 : 0.5
                        )
                        if guide == 0.25 || guide == 1.0 || guide == 4.0 {
                            let label = Text(Workspace.speedTitle(guide))
                                .font(LuttyTheme.captionFont.monospaced())
                                .foregroundColor(LuttyTheme.secondary)
                            ctx.draw(label, at: CGPoint(x: plot.minX - 4, y: y), anchor: .trailing)
                        }
                    }

                    if let ramp = SpeedRamp(points: points) {
                        var curve = Path()
                        var fillPath = Path()
                        let steps = 48
                        for i in 0...steps {
                            let u = Double(i) / Double(steps)
                            let rate = ramp.rate(atSourceFraction: u)
                            let pt = CGPoint(x: plot.minX + u * plot.width, y: yForRate(rate, in: plot))
                            if i == 0 {
                                curve.move(to: pt)
                                fillPath.move(to: CGPoint(x: pt.x, y: plot.maxY))
                                fillPath.addLine(to: pt)
                            } else {
                                curve.addLine(to: pt)
                                fillPath.addLine(to: pt)
                            }
                        }
                        fillPath.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
                        fillPath.closeSubpath()
                        ctx.fill(fillPath, with: .color(LuttyTheme.accent.opacity(0.16)))
                        ctx.stroke(curve, with: .color(LuttyTheme.accent), lineWidth: 2)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { location in
                    addPoint(at: location, in: plot)
                }

                ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                    let pos = CGPoint(
                        x: plot.minX + point.sourceFraction * plot.width,
                        y: yForRate(point.rate, in: plot)
                    )
                    let isInterior = index > 0 && index < points.count - 1
                    let summary = "\(Workspace.speedTitle(point.rate)) at \(Int((point.sourceFraction * 100).rounded()))%"
                    let pointHandle = Circle()
                        .fill(draggedIndex.value == index ? Color.white : LuttyTheme.accent)
                        .overlay { Circle().strokeBorder(.white, lineWidth: 1.5) }
                        .frame(width: 10, height: 10)
                        .position(pos)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { value in
                                    draggedIndex.value = index
                                    updatePoint(at: index, to: value.location, in: plot)
                                }
                                .onEnded { _ in
                                    draggedIndex.value = nil
                                    onCommit()
                                }
                        )
                        .onTapGesture(count: 2) {
                            removeInteriorPoint(at: index)
                        }
                        .accessibilityLabel("Ramp Point, \(summary)")
                        .accessibilityAddTraits(.isButton)
                        .contextMenu {
                            if isInterior {
                                Button("Remove Point", role: .destructive) {
                                    removeInteriorPoint(at: index)
                                }
                            }
                        }
                        .optionTooltip(
                            "Ramp Point",
                            detail: summary
                        )
                    if isInterior {
                        pointHandle.accessibilityAction(named: "Remove Point") {
                            removeInteriorPoint(at: index)
                        }
                    } else {
                        pointHandle
                    }
                }
            }
        }
    }

    private func yForRate(_ rate: Double, in plot: CGRect) -> CGFloat {
        let clamped = min(SpeedRamp.maxRate, max(SpeedRamp.minRate, rate))
        let norm = (log2(clamped) - minLog) / (maxLog - minLog)
        return plot.maxY - norm * plot.height
    }

    private func rateForY(_ y: CGFloat, in plot: CGRect) -> Double {
        let norm = min(1, max(0, (plot.maxY - y) / plot.height))
        let raw = pow(2.0, minLog + norm * (maxLog - minLog))
        return (raw * 100).rounded() / 100
    }

    private func updatePoint(at index: Int, to location: CGPoint, in plot: CGRect) {
        guard points.indices.contains(index) else { return }
        let newRate = min(SpeedRamp.maxRate, max(SpeedRamp.minRate, rateForY(location.y, in: plot)))
        let newU: Double
        if index == 0 {
            newU = 0
        } else if index == points.count - 1 {
            newU = 1
        } else {
            let lo = points[index - 1].sourceFraction + 0.02
            let hi = points[index + 1].sourceFraction - 0.02
            let raw = (location.x - plot.minX) / plot.width
            newU = min(hi, max(lo, raw))
        }
        points[index] = SpeedRampPoint(sourceFraction: newU, rate: newRate)
    }

    private func addPoint(at location: CGPoint, in plot: CGRect) {
        guard points.count < SpeedRamp.maxPoints else { return }
        let u = min(0.98, max(0.02, (location.x - plot.minX) / plot.width))
        guard points.allSatisfy({ abs($0.sourceFraction - u) > 0.03 }) else { return }
        let rate = min(SpeedRamp.maxRate, max(SpeedRamp.minRate, rateForY(location.y, in: plot)))
        points.append(SpeedRampPoint(sourceFraction: u, rate: rate))
        points.sort { $0.sourceFraction < $1.sourceFraction }
        onCommit()
    }

    private func removeInteriorPoint(at index: Int) {
        guard index > 0, index < points.count - 1, points.count > 2 else { return }
        points.remove(at: index)
        onCommit()
    }
}

/// Anchored popover for inspecting and resizing a selected freeze frame.
struct FreezeFramePopover: View {
    @MainActor
    private final class Draft: ObservableObject {
        @Published var holdSeconds: Double = 2.0
        @Published var retimeOverlays = true
    }

    @ObservedObject var workspace: Workspace
    let segment: TimelineSegment
    @StateObject private var draft = Draft()

    var body: some View {
        let title = SingleClipShotNaming.freezePopoverTitle(for: segment, in: workspace.timelineSegments)
        let hasTimedText = workspace.hasTimedTextOverlays
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label(title, systemImage: "snowflake")
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                Spacer()
                Text("Holds \(segment.sourceStart.formatted(.number.precision(.fractionLength(2)))) s")
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
            }

            LuttySlider(
                title: "Hold Duration",
                value: $draft.holdSeconds,
                range: 0.1...60.0,
                step: 0.1,
                readout: Workspace.holdTitle(draft.holdSeconds),
                resetTo: Workspace.defaultFreezeSeconds,
                accessibilityTitle: "Freeze duration"
            ) { editing in
                if !editing {
                    workspace.setFreezeFrameDuration(
                        segmentID: segment.id,
                        seconds: draft.holdSeconds,
                        retimeOverlays: draft.retimeOverlays
                    )
                }
            }

            Text("Audio is silent during freezes. Dragging this freeze's edge also changes its length.")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Toggle("Retime overlays with clip", isOn: $draft.retimeOverlays)
                    .font(LuttyTheme.secondaryFont)
                    .disabled(!hasTimedText)
                if !hasTimedText {
                    Spacer(minLength: 4)
                    Text("No timed text")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary.opacity(0.65))
                }
            }
            .optionTooltip(
                "Retime Overlays",
                detail: hasTimedText
                    ? "Scale and shift timed text overlays so they stay aligned with the clip."
                    : "No timed text overlays on this clip to retime."
            )

            LuttyDivider()

            HStack {
                Button("Remove Freeze", role: .destructive) {
                    workspace.showingSegmentSpeedPopover = false
                    workspace.removeSelectedFreezeFrame(retimeOverlays: draft.retimeOverlays)
                }
                Spacer()
                Button("Done") {
                    workspace.showingSegmentSpeedPopover = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 276)
        .font(LuttyTheme.secondaryFont)
        .controlSize(.small)
        .luttyFormControls()
        .onAppear {
            draft.holdSeconds = max(0.1, min(60.0, segment.end - segment.start))
        }
        .onChange(of: segment) { _, updated in
            draft.holdSeconds = max(0.1, min(60.0, updated.end - updated.start))
        }
    }
}

/// Contextual High-FPS Conform chip shown only on clips >= 95 fps.
struct HighFPSConformChip: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let sourceInt = Int(workspace.nativeSourceFPS.rounded())
        let current = workspace.grade.timeline.conformedFrameRate
        let targets = HighFPSConform.targets(forSourceFPS: workspace.nativeSourceFPS,
                                             sourceFrameDuration: workspace.sourceFrameDuration)
        let title: String = if let current {
            "\(sourceInt)→\(current.title)"
        } else {
            "\(sourceInt) fps · Conform"
        }
        Menu {
            ForEach(targets, id: \.self) { target in
                Button {
                    workspace.conformTimeline(to: target)
                } label: {
                    if current == target {
                        Label("\(target.title) fps (1:1 frames)", systemImage: "checkmark")
                    } else {
                        Text("\(target.title) fps (1:1 frames)")
                    }
                }
            }
            Divider()
            Button {
                workspace.conformTimeline(to: nil)
            } label: {
                if current == nil {
                    Label("Original (\(sourceInt) fps)", systemImage: "checkmark")
                } else {
                    Text("Original (\(sourceInt) fps)")
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(title)
                    .font(LuttyTheme.captionFont.monospacedDigit().weight(.medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(LuttyTheme.captionFont.weight(.semibold))
            }
            .foregroundStyle(current != nil ? LuttyTheme.accent : LuttyTheme.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background { LuttyTheme.optionSurface(selected: current != nil, cornerRadius: LuttyTheme.fieldCornerRadius) }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("High-FPS Conform")
        .accessibilityValue(current.map { "\($0.title) fps" } ?? "Original \(sourceInt) fps")
        .optionTooltip("High-FPS Conform",
                       detail: "Conform high-frame-rate footage 1:1 to a lower delivery frame rate for lossless slow motion.")
    }
}

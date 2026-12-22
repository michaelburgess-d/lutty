import AVFoundation
import LuttyCore
import SwiftUI
import LuttyTimeline

/// The constant-speed slider for a shot. Equal travel multiplies the speed, so slow and fast are as easy to set.
struct SpeedSlider: View {
    @Binding var rate: Double
    /// The fastest this shot can play.
    let maximum: Double
    /// Runs once when the change is finished.
    let onCommit: () -> Void

    var body: some View {
        let canAdjust = maximum > SpeedRamp.minRate + 1e-6
        LuttySlider(
            title: "Speed",
            // Speeds are saved in hundredths.
            value: Binding(get: { rate }, set: { rate = ($0 * 100).rounded() / 100 }),
            range: SpeedRamp.minRate...max(SpeedRamp.minRate, maximum),
            keyStep: 0.05,
            unit: .multiplier,
            curve: .logarithmic,
            readout: Workspace.speedTitle(rate),
            resetTo: 1,
            accessibilityTitle: "Shot speed",
            defaultLabel: "1×"
        ) { editing in
            if !editing { onCommit() }
        }
        .optionTooltip("Shot Speed",
                       detail: "Drag, or click the number to type a speed. Hold ⌥ or ⇧ for fine movement.")
        .luttyDisabled(reason: canAdjust ? nil : "This shot is too short to play at another speed.")
    }

    /// Why a speed above the shot's limit can't be chosen.
    static func limitReason(_ maximum: Double) -> String {
        "This shot is too short for that. Its fastest speed is \(Workspace.speedTitle(maximum))."
    }
}

/// Anchored popover for constant segment speed, pitch mode, slow-motion frame synthesis,
/// and interactive speed-ramp editing on a playing timeline section (Plan 42).
struct SegmentSpeedPopover: View {
    @MainActor
    private final class Draft: ObservableObject {
        var lastSegmentID: UUID?
        @Published var rate = 1.0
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
    }

    @ObservedObject var workspace: Workspace
    let segment: TimelineSegment
    @StateObject private var draft = Draft()

    private var maxAllowedRate: Double {
        workspace.maxAllowedSpeedRate(for: segment)
    }

    private var currentConstantRate: Double {
        min(maxAllowedRate, max(SpeedRamp.minRate, draft.rate))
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

    private var isDefaultSpeedSettings: Bool {
        segment.ramp == nil
            && (segment.rationalRate?.isUnit ?? true)
            && segment.audioMode == .keepPitch
            && segment.slowMotionMethod == .automatic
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
                SpeedSlider(rate: Binding(
                    get: { currentConstantRate },
                    set: { rate in
                        draft.rate = rate
                        suggestAudioModeIfNeeded(for: rate)
                    }
                ), maximum: maxAllowedRate) {
                    // A ramp chosen meanwhile replaces the constant speed.
                    if !draft.rampEnabled { commitConstantSpeed() }
                }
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
                .retimeOverlaysHelp(hasTimedText: hasTimedText)
            if !hasTimedText {
                Spacer(minLength: 4)
                Text("No timed text")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.muted)
            }
        }
    }

    private var presetRow: some View {
        HStack(spacing: 5) {
            ForEach(popoverSpeedPresets) { preset in
                let clampedValue = min(maxAllowedRate, max(SpeedRamp.minRate, preset.value))
                let exceedsLimit = preset.value > maxAllowedRate + 1e-6
                let active = !draft.rampEnabled && !exceedsLimit && abs(currentConstantRate - preset.value) < 0.005
                Button {
                    draft.rampEnabled = false
                    draft.rate = clampedValue
                    suggestAudioModeIfNeeded(for: clampedValue)
                    let quantized = Int32(max(10, min(1600, (clampedValue * 100).rounded(.down))))
                    let commitRate = exceedsLimit ? RationalRate(numerator: quantized, denominator: 100) : preset.rate
                    if let rate = commitRate {
                        workspace.setTimelineSpeed(
                            rate: rate,
                            audioMode: draft.audioMode,
                            slowMotionMethod: draft.slowMotionMethod,
                            retimeOverlays: draft.retimeOverlays,
                            segmentID: segment.id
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
                .accessibilityLabel("Set shot speed to \(preset.spokenTitle)")
                .accessibilityAddTraits(active ? .isSelected : [])
                .optionTooltip("Speed \(preset.title)", detail: "Set constant shot speed to \(preset.spokenTitle).")
                .luttyDisabled(reason: exceedsLimit ? SpeedSlider.limitReason(maxAllowedRate) : nil)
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
            .luttyDisabled(reason: workspace.hasAudioTrack ? nil : "This clip has no audio track.")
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
                                retimeOverlays: draft.retimeOverlays,
                                segmentID: segment.id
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
                        draft.rate = 1
                        workspace.setTimelineSpeedRamp(
                            nil,
                            audioMode: draft.audioMode,
                            slowMotionMethod: draft.slowMotionMethod,
                            retimeOverlays: draft.retimeOverlays,
                            segmentID: segment.id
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
                        detail: "Click the curve to add a point. Drag points to change the speed. Double-click a point to remove it."
                    )
                    // The curve itself can only be clicked. This adds a point from the keyboard too.
                    let withPoint = SpeedRamp.addingPoint(to: draft.rampPoints)
                    Button("Add Point") {
                        guard let withPoint else { return }
                        draft.rampPoints = withPoint
                        commitRamp()
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .optionTooltip("Add Point", detail: "Adds a point in the widest gap of the curve. Arrow keys move the point in focus.")
                    .luttyDisabled(reason: withPoint == nil ? "A curve has up to \(SpeedRamp.maxPoints) points." : nil)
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
                draft.rampEnabled = false
                draft.rate = 1
                draft.audioMode = .keepPitch
                draft.userChoseAudioMode = false
                draft.slowMotionMethod = .automatic
                workspace.resetSelectedSegmentSpeed(retimeOverlays: draft.retimeOverlays, segmentID: segment.id)
            }
            .luttyDisabled(reason: isDefaultSpeedSettings ? "This shot already plays at normal speed." : nil)
            Spacer()
            Button("Done") {
                workspace.showingSegmentSpeedPopover = false
            }
            .keyboardShortcut(.defaultAction)
        }
    }

    private func syncFromSegment() {
        let segmentChanged = draft.lastSegmentID != segment.id
        if segmentChanged {
            draft.lastSegmentID = segment.id
            draft.userChoseAudioMode = false
        }
        let rate = segment.rationalRate?.value ?? 1.0
        draft.rate = min(maxAllowedRate, max(SpeedRamp.minRate, rate))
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

    private func commitConstantSpeed() {
        // `setTimelineSpeed` keeps the rate within what the shot allows.
        let quantized = Int32(max(10, min(1600, (currentConstantRate * 100).rounded())))
        guard let rate = RationalRate(numerator: quantized, denominator: 100) else { return }
        workspace.setTimelineSpeed(
            rate: rate,
            audioMode: draft.audioMode,
            slowMotionMethod: draft.slowMotionMethod,
            retimeOverlays: draft.retimeOverlays,
            segmentID: segment.id
        )
    }

    private func commitRamp() {
        guard let ramp = SpeedRamp(points: draft.rampPoints) else { return }
        workspace.setTimelineSpeedRamp(
            ramp,
            audioMode: draft.audioMode,
            slowMotionMethod: draft.slowMotionMethod,
            retimeOverlays: draft.retimeOverlays,
            segmentID: segment.id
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
    @StateObject private var dragStart = ValueBox<CGPoint?>(nil)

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
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                        .luttyDragHandle(
                            name: "Speed Point \(index + 1) of \(points.count)",
                            value: summary,
                            focusRadius: 12,
                            directions: isInterior ? [.left, .right] : [],
                            onEditingChanged: { if !$0 { onCommit() } },
                            onAdjust: { step(index, along: 0, faster: $0) },
                            onMove: { right, down in step(index, along: right, faster: -down) }
                        )
                        .position(pos)
                        .gesture(
                            // From the point itself, so picking it up off centre doesn't move it.
                            DragGesture(minimumDistance: 1)
                                .onChanged { value in
                                    if draggedIndex.value != index || dragStart.value == nil {
                                        draggedIndex.value = index
                                        dragStart.value = pos
                                    }
                                    guard let start = dragStart.value else { return }
                                    updatePoint(at: index, to: CGPoint(x: start.x + value.translation.width,
                                                                       y: start.y + value.translation.height), in: plot)
                                }
                                .onEnded { _ in
                                    draggedIndex.value = nil
                                    dragStart.value = nil
                                    onCommit()
                                }
                        )
                        .onTapGesture(count: 2) {
                            removeInteriorPoint(at: index)
                        }
                        .contextMenu {
                            if isInterior {
                                Button("Remove Point", role: .destructive) {
                                    removeInteriorPoint(at: index)
                                }
                            }
                        }
                        .optionTooltip(
                            "Speed Point",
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

    /// Steps along the shot by 1% of it, and faster by 5%.
    private func step(_ index: Int, along: Int, faster: Int) {
        guard points.indices.contains(index) else { return }
        let point = points[index]
        points = SpeedRamp.movingPoint(index, in: points,
                                       toFraction: point.sourceFraction + Double(along) * 0.01,
                                       rate: SpeedRamp.steppedRate(point.rate, by: faster))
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
        points = SpeedRamp.movingPoint(index, in: points,
                                       toFraction: Double((location.x - plot.minX) / plot.width),
                                       rate: rateForY(location.y, in: plot))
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

extension View {
    /// Explains the Retime Overlays switch, and why it's off limits when the clip has no timed text.
    func retimeOverlaysHelp(hasTimedText: Bool) -> some View {
        optionTooltip("Retime Overlays",
                      detail: "Moves and stretches timed text so it stays aligned with the clip.")
            .luttyDisabled(reason: hasTimedText ? nil : "This clip has no timed text to retime.")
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
                    .retimeOverlaysHelp(hasTimedText: hasTimedText)
                if !hasTimedText {
                    Spacer(minLength: 4)
                    Text("No timed text")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.muted)
                }
            }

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

import AVFoundation
import LuttyCore
import SwiftUI
import LuttyTimeline

/// The constant-speed slider for a shot. Equal travel multiplies the speed, so slow and fast are as easy to set.
struct SpeedSlider: View {
    @Binding var rate: Double
    /// The fastest this shot can play.
    let maximum: Double
    /// Runs once when the change is finished, with the speed that was set. A held key finishes a moment later, when
    /// `rate` may already be another shot's.
    let onCommit: (Double) -> Void
    @StateObject private var pending = ValueBox<Double?>(nil)

    var body: some View {
        let canAdjust = maximum > SpeedRamp.minRate + 1e-6
        LuttySlider(
            title: "Speed",
            value: Binding(get: { rate }, set: { next in
                // Speeds are saved in hundredths.
                let rounded = (next * 100).rounded() / 100
                pending.value = rounded
                rate = rounded
            }),
            range: SpeedRamp.minRate...max(SpeedRamp.minRate, maximum),
            keyStep: 0.05,
            unit: .multiplier,
            curve: .logarithmic,
            readout: Workspace.speedTitle(rate),
            resetTo: 1,
            accessibilityTitle: "Shot speed",
            defaultLabel: "1×"
        ) { editing in
            let changed = editing ? nil : pending.value
            pending.value = nil
            if let changed { onCommit(changed) }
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

/// The ready-made speed ramps, with one name each wherever they appear.
enum SpeedRampPreset: String, CaseIterable, Identifiable {
    case easeIn, easeOut, dip, peakFast

    var id: String { rawValue }

    var title: String {
        switch self {
        case .easeIn: "Ease In"
        case .easeOut: "Ease Out"
        case .dip: "Dip"
        case .peakFast: "Peak Fast"
        }
    }

    var detail: String {
        switch self {
        case .easeIn: "Starts at 1× and eases down to 0.25×."
        case .easeOut: "Starts at 0.25× and eases back up to 1×."
        case .dip: "Starts at 1×, slows to 0.25× in the middle, then returns to 1×."
        case .peakFast: "Starts at 1×, speeds up through the middle, then settles back to 1×."
        }
    }

    /// `maximum` is the fastest the shot can play.
    func ramp(maximum: Double) -> SpeedRamp? {
        switch self {
        case .easeIn: return SpeedRamp.easeIn()
        case .easeOut: return SpeedRamp.easeOut()
        case .dip: return SpeedRamp.pulseSlowMo()
        case .peakFast:
            let peak = min(maximum, 2.5)
            return SpeedRamp(points: [
                SpeedRampPoint(sourceFraction: 0, rate: 1),
                SpeedRampPoint(sourceFraction: 0.25, rate: peak),
                SpeedRampPoint(sourceFraction: 0.75, rate: peak),
                SpeedRampPoint(sourceFraction: 1, rate: 1),
            ])
        }
    }

    static func name(of ramp: SpeedRamp, maximum: Double) -> String {
        allCases.first { $0.ramp(maximum: maximum) == ramp }?.title ?? "Custom"
    }
}

/// Whether a change of speed or freeze length moves everything timed on the clip with the footage it sits on.
struct KeepInStepToggle: View {
    @ObservedObject var workspace: Workspace
    @Binding var isOn: Bool

    var body: some View {
        Toggle("Keep titles and effects in step", isOn: $isOn)
            .font(LuttyTheme.secondaryFont)
            .optionTooltip("Keep Titles and Effects in Step",
                           detail: "Moves and stretches titles, effects and motion keyframes with the footage they are on. Style layers and retouching with a time range move too.")
            .luttyDisabled(reason: workspace.grade.hasTimedItems
                ? nil : "This clip has nothing with a time range or motion keyframes.")
    }
}

/// Speed, sound, slow motion and speed ramp for one shot. The timeline's popover and Video › Edit both show it.
///
/// Give it the shot's `id`, so a change still being made when another shot is chosen stays with the shot it was made on.
struct ShotSpeedEditor: View {
    @MainActor
    private final class Draft: ObservableObject {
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
    /// Closes the popover. Without it there are no Reset and Done buttons.
    var onDone: (() -> Void)?
    @StateObject private var draft = Draft()

    private var isDefaultSpeedSettings: Bool {
        segment.ramp == nil
            && (segment.rationalRate?.isUnit ?? true)
            && segment.audioMode == .keepPitch
            && segment.slowMotionMethod == .automatic
    }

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
        previewRamp?.minRate ?? currentConstantRate
    }

    private var hasExtremeSpeed: Bool {
        let rates = previewRamp?.points.map(\.rate) ?? [currentConstantRate]
        return rates.contains { $0 > 4.0 || $0 < 0.25 }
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

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            presetRow
            if !draft.rampEnabled {
                SpeedSlider(rate: Binding(
                    get: { currentConstantRate },
                    set: { rate in
                        draft.rate = rate
                        suggestAudioModeIfNeeded(for: rate)
                    }
                ), maximum: maxAllowedRate) { rate in
                    // A ramp chosen meanwhile replaces the constant speed.
                    if !draft.rampEnabled { commitConstantSpeed(rate) }
                }
                if maxAllowedRate < SpeedRamp.maxRate - 1e-6 {
                    LuttyRowNote("Maximum speed for this short shot is \(Workspace.speedTitle(maxAllowedRate)).",
                                 font: LuttyTheme.captionFont)
                }
            }
            durationReadout
            LuttyDivider()
            audioControl
            if effectiveMinRate < 0.999 && !segment.isConformed {
                slowMotionControl
            }
            LuttyDivider()
            speedRampSection
            KeepInStepToggle(workspace: workspace, isOn: $draft.retimeOverlays)
                .accessibilityIdentifier("lutty.video.shot.retimeOverlays")
            if let onDone {
                LuttyDivider()
                HStack {
                    Button("Reset to 1×") {
                        draft.userChoseAudioMode = false
                        workspace.resetSelectedSegmentSpeed(retimeOverlays: draft.retimeOverlays, segmentID: segment.id)
                    }
                    .optionTooltip("Reset to 1×", detail: "Puts the speed, sound, slow motion and speed ramp back to normal.",
                                   action: .resetSegmentSpeed)
                    .luttyDisabled(reason: isDefaultSpeedSettings ? "This shot already plays at normal speed." : nil)
                    Spacer()
                    Button("Done", action: onDone)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .onAppear { syncFromSegment(isFirst: true) }
        .onChange(of: segment) { _, _ in syncFromSegment(isFirst: false) }
    }

    private var presetRow: some View {
        // Close enough together that all seven speeds stay on one row.
        LuttyFlowLayout(spacing: 3, rowSpacing: 5) {
            ForEach(Workspace.speedPresets) { preset in
                let exceedsLimit = preset.value > maxAllowedRate + 1e-6
                let isCurrent = !draft.rampEnabled && !exceedsLimit && abs(currentConstantRate - preset.value) < 0.005
                Button(preset.title) {
                    guard let rate = preset.rate else { return }
                    draft.rampEnabled = false
                    draft.rate = preset.value
                    suggestAudioModeIfNeeded(for: preset.value)
                    commitConstantSpeed(rate)
                }
                .buttonStyle(LuttyButtonStyle(prominent: isCurrent, compact: true))
                .accessibilityLabel("Set speed to \(preset.spokenTitle)")
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .optionTooltip("Set Speed to \(preset.title)", detail: "Changes this shot’s speed. ⌘Z restores it.")
                .luttyDisabled(reason: exceedsLimit ? SpeedSlider.limitReason(maxAllowedRate) : nil)
            }
        }
    }

    private var durationReadout: some View {
        let editedText = previewEditedSeconds.formatted(.number.precision(.fractionLength(2)))
        let sourceText = sourceSeconds.formatted(.number.precision(.fractionLength(2)))
        return Text("Duration: \(editedText) s (from \(sourceText) s source)")
            .font(LuttyTheme.captionFont.monospacedDigit())
            .foregroundStyle(LuttyTheme.secondary)
            .accessibilityLabel("Duration \(editedText) seconds, from \(sourceText) seconds of source")
    }

    private var audioControl: some View {
        VStack(alignment: .leading, spacing: 5) {
            LuttyGroupLabel("Audio", detail: workspace.hasAudioTrack ? nil : "No audio track")
            LuttySegments(
                title: "Audio",
                selection: Binding(
                    get: { draft.audioMode },
                    set: { mode in
                        draft.userChoseAudioMode = true
                        draft.audioMode = mode
                        commitCurrentSettings()
                    }
                ),
                choices: SegmentAudioSpeedMode.allCases.map { LuttyChoice($0, $0.title) },
                showsTitle: true,
                detail: { $0.detail }
            )
            .luttyDisabled(reason: workspace.hasAudioTrack ? nil : "This clip has no audio track.")
            .accessibilityIdentifier("lutty.video.shot.audioMode")

            if workspace.hasAudioTrack && hasExtremeSpeed && draft.audioMode == .keepPitch {
                LuttyRowNote("At speeds this far from normal, Silent or Change Pitch sounds cleaner.",
                             font: LuttyTheme.captionFont)
            }
        }
    }

    private var slowMotionControl: some View {
        let capability = SlowMotionCapability.current
        let detail = capability.opticalFlowAvailable
            ? "Choose how the extra frames for slow motion are made. Automatic uses Optical Flow on this Mac."
            : "Choose how the extra frames for slow motion are made. Automatic uses Frame Blending on this Mac. Optical Flow needs macOS 15.4 or later on Apple silicon."
        return VStack(alignment: .leading, spacing: 5) {
            LuttyPicker(
                "Slow Motion",
                selection: Binding(
                    get: { draft.slowMotionMethod },
                    set: { next in
                        draft.slowMotionMethod = next
                        commitCurrentSettings()
                    }
                ),
                choices: SlowMotionMethod.allCases.map { LuttyChoice($0, $0.title) }
            )
            .optionTooltip("Slow Motion", detail: detail)
            .accessibilityIdentifier("lutty.video.shot.slowMoMethod")

            if draft.slowMotionMethod == .opticalFlow && !capability.opticalFlowAvailable {
                LuttyRowNote("Optical Flow needs macOS 15.4 or later on Apple silicon. Lutty uses Frame Blending here.",
                             font: LuttyTheme.captionFont)
            }
        }
    }

    private var speedRampSection: some View {
        let rampStatus = previewRamp.map { SpeedRampPreset.name(of: $0, maximum: maxAllowedRate) } ?? "Off"
        return DisclosureGroup(isExpanded: $draft.rampExpanded) {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
                    ForEach(SpeedRampPreset.allCases) { preset in
                        rampButton(preset.title, detail: preset.detail) {
                            guard let ramp = preset.ramp(maximum: maxAllowedRate) else { return }
                            draft.rampEnabled = true
                            draft.rampPoints = ramp.points
                            commitRamp()
                        }
                    }
                    rampButton("Clear Ramp", detail: "Removes the speed ramp and goes back to one speed.") {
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
                    .luttyDisabled(reason: draft.rampEnabled ? nil : "This shot has no speed ramp to clear.")
                }

                SpeedRampCurveEditor(points: $draft.rampPoints) {
                    draft.rampEnabled = true
                    commitRamp()
                }
            }
            .padding(.top, 6)
        } label: {
            Text("Speed Ramp · \(rampStatus)")
                .optionTooltip("Speed Ramp", detail: "Changes speed smoothly within this shot.")
        }
        .font(LuttyTheme.secondaryFont)
        .accessibilityIdentifier("lutty.video.shot.speedRamp")
    }

    private func rampButton(_ title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(LuttyButtonStyle(compact: true))
            .accessibilityLabel("Speed ramp: \(title)")
            .optionTooltip(title, detail: detail)
    }

    private func syncFromSegment(isFirst: Bool) {
        let rate = segment.rationalRate?.value ?? 1.0
        draft.rate = min(maxAllowedRate, max(SpeedRamp.minRate, rate))
        draft.audioMode = segment.audioMode
        draft.slowMotionMethod = segment.slowMotionMethod
        draft.rampEnabled = segment.ramp != nil
        draft.rampPoints = segment.ramp?.points ?? [
            SpeedRampPoint(sourceFraction: 0, rate: rate),
            SpeedRampPoint(sourceFraction: 1, rate: rate),
        ]
        if segment.ramp != nil {
            draft.rampExpanded = true
        } else if isFirst {
            draft.rampExpanded = false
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

    private func commitCurrentSettings() {
        if draft.rampEnabled {
            commitRamp()
        } else {
            commitConstantSpeed(currentConstantRate)
        }
    }

    private func commitConstantSpeed(_ rate: Double) {
        guard let rate = RationalRate(numerator: Int32(max(10, min(1600, (rate * 100).rounded()))), denominator: 100) else { return }
        commitConstantSpeed(rate)
    }

    /// `setTimelineSpeed` keeps the rate within what the shot allows.
    private func commitConstantSpeed(_ rate: RationalRate) {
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
}

/// The timeline's popover for the speed of a playing shot.
struct SegmentSpeedPopover: View {
    @ObservedObject var workspace: Workspace
    let segment: TimelineSegment

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            header
            ShotSpeedEditor(workspace: workspace, segment: segment) { workspace.showingSegmentSpeedPopover = false }
                .id(segment.id)
        }
        .padding(14)
        .frame(width: 308)
        .font(LuttyTheme.secondaryFont)
        .controlSize(.small)
        .luttyFormControls()
    }

    private var header: some View {
        let title = SingleClipShotNaming.speedPopoverTitle(
            for: segment,
            in: workspace.timelineSegments,
            rateLabel: Workspace.speedTitle(segment.rationalRate?.value ?? 1),
            rampName: segment.ramp.map {
                SpeedRampPreset.name(of: $0, maximum: workspace.maxAllowedSpeedRate(for: segment))
            }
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
}

/// Interactive monotone cubic speed-ramp curve editor (2–6 control points, log-rate vertical axis).
struct SpeedRampCurveEditor: View {
    @Binding var points: [SpeedRampPoint]
    let onCommit: () -> Void
    @StateObject private var draggedIndex = ValueBox<Int?>(nil)
    @StateObject private var dragStart = ValueBox<CGPoint?>(nil)
    /// The curve as it was when the drag began, put back if the drag is taken away.
    @StateObject private var pointsBefore = ValueBox<[SpeedRampPoint]?>(nil)
    @GestureState private var isDragging = false

    private let minLog = log2(0.1)
    private let maxLog = log2(16.0)
    private let guides: [Double] = [0.25, 0.5, 1.0, 2.0, 4.0, 8.0]

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            curve
                .frame(height: 120)
                .accessibilityIdentifier("lutty.video.shot.speedRampCurve")
                .optionTooltip(
                    "Speed Ramp Curve",
                    detail: "Click the curve to add a point. Drag points to change the speed. Double-click a point to remove it."
                )
            // The curve itself can only be clicked. This adds a point from the keyboard too.
            let withPoint = SpeedRamp.addingPoint(to: points)
            Button("Add Point") {
                guard let withPoint else { return }
                points = withPoint
                onCommit()
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .optionTooltip("Add Point", detail: "Adds a point in the widest gap of the curve. Arrow keys move the point in focus.")
            .luttyDisabled(reason: withPoint == nil ? "A curve has up to \(SpeedRamp.maxPoints) points." : nil)
        }
        .onChange(of: isDragging) { _, dragging in
            // Reached without `onEnded` when the gesture was taken away.
            if !dragging { cancelDrag() }
        }
        .onDisappear { cancelDrag() }
    }

    private func cancelDrag() {
        guard let before = pointsBefore.value else { return }
        endDrag()
        points = before
    }

    private func endDrag() {
        draggedIndex.value = nil
        dragStart.value = nil
        pointsBefore.value = nil
    }

    private var curve: some View {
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
                                .updating($isDragging) { _, dragging, _ in dragging = true }
                                .onChanged { value in
                                    if draggedIndex.value != index || dragStart.value == nil {
                                        draggedIndex.value = index
                                        dragStart.value = pos
                                        pointsBefore.value = points
                                    }
                                    guard let start = dragStart.value else { return }
                                    updatePoint(at: index, to: CGPoint(x: start.x + value.translation.width,
                                                                       y: start.y + value.translation.height), in: plot)
                                }
                                .onEnded { _ in
                                    guard pointsBefore.value != nil else { return }
                                    endDrag()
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

/// Anchored popover for inspecting and resizing a selected freeze frame. Give it the freeze's `id`, so a change still
/// being made when another is chosen stays with its own.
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

            KeepInStepToggle(workspace: workspace, isOn: $draft.retimeOverlays)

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

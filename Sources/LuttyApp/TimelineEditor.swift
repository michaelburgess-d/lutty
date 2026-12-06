import LuttyCore
import SwiftUI

struct TimelineEditor: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let segments = workspace.timelineSegments
        let suggestions = workspace.visibleShotSuggestions
        HStack(spacing: 8) {
            TimelineEditorLeadingControls(workspace: workspace)
                .frame(width: TimelineLaneLayout.leading, alignment: .leading)
            GeometryReader { proxy in
                let scale = proxy.size.width / max(0.001, workspace.duration)
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 3).fill(.black.opacity(0.22))
                    ForEach(segments) { segment in
                        let selected = workspace.selectedTimelineSegment == segment.id
                        let start = scale * segment.start
                        let width = max(1, scale * (segment.end - segment.start))
                        Button {
                            workspace.selectTimelineSegment(segment)
                        } label: {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(fill(segment, selected: selected))
                                .overlay {
                                    if let ramp = segment.ramp, width >= 20 {
                                        SpeedRampSparkline(ramp: ramp)
                                            .padding(.horizontal, 2)
                                            .padding(.vertical, 3)
                                            .allowsHitTesting(false)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .overlay {
                                    if selected { RoundedRectangle(cornerRadius: 3).strokeBorder(.white, lineWidth: 1.5) }
                                }
                                .overlay {
                                    if let badge = badge(segment), width >= 30 {
                                        Text(badge)
                                            .font(.caption2.monospacedDigit().weight(.semibold))
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.7)
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 3)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .overlay(alignment: width < 16 ? .center : .topTrailing) {
                                    // A shot with per-shot overrides. The label says so too, so color is not the only cue.
                                    if width >= 12, workspace.segmentHasShotPictureOverride(segment) {
                                        ShotPictureOverridePip()
                                            .padding(.top, width < 16 ? 0 : 2.5)
                                            .padding(.trailing, width < 16 ? 0 : 3)
                                    }
                                }
                                .padding(.trailing, width > 3 ? 1 : 0)
                        }
                        .buttonStyle(.plain)
                        .frame(width: width, height: proxy.size.height)
                        .offset(x: start)
                        .accessibilityLabel(sectionLabel(segment))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help(sectionLabel(segment))
                    }
                    if workspace.duration > 0 {
                        if let coverage = workspace.smartMaskTimelineCoverage {
                            SmartMaskTimelineCoverageBar(coverage: coverage, width: proxy.size.width, scale: scale)
                        } else if let depthCoverage = workspace.depthTimelineCoverage, !depthCoverage.spans.isEmpty {
                            DepthTimelineCoverageBar(coverage: depthCoverage, width: proxy.size.width, scale: scale)
                        }
                        if let depthCoverage = workspace.depthTimelineCoverage, !depthCoverage.keyframes.isEmpty {
                            DepthFocusKeyframeMarkers(
                                keyframes: depthCoverage.keyframes,
                                width: proxy.size.width,
                                height: proxy.size.height,
                                scale: scale
                            )
                        }
                        ShotSuggestionTicks(workspace: workspace, suggestions: suggestions, scale: scale,
                                            height: proxy.size.height)
                        TimelineMarker(workspace: workspace, width: proxy.size.width, scale: scale)
                    }
                }
                .overlay {
                    if workspace.duration > 0 {
                        EditorClicks(
                            single: { click in
                                if let suggestion = ShotSuggestionTicks.hit(click.point.x, in: suggestions, scale: scale) {
                                    workspace.selectShotSuggestion(suggestion)
                                } else if let segment = TimelineSegment.containing(time(at: click.point.x, width: proxy.size.width), in: segments) {
                                    workspace.selectTimelineSegment(segment)
                                }
                            },
                            double: { click in
                                if let suggestion = ShotSuggestionTicks.hit(click.point.x, in: suggestions, scale: scale) {
                                    workspace.selectShotSuggestion(suggestion)
                                } else if let segment = TimelineSegment.containing(time(at: click.point.x, width: proxy.size.width), in: segments) {
                                    workspace.deleteTimelineSegment(segment.id)
                                }
                            },
                            secondary: { click in
                                if let suggestion = ShotSuggestionTicks.hit(click.point.x, in: suggestions, scale: scale) {
                                    workspace.selectShotSuggestion(suggestion)
                                } else {
                                    workspace.splitTimeline(at: time(at: click.point.x, width: proxy.size.width))
                                }
                            }
                        )
                        .accessibilityHidden(true)
                    }
                }
                .help(suggestions.isEmpty
                      ? "Click to select, right-click to cut here, or double-click to delete a section."
                      : "Click an amber tick to review a suggested cut. Accept it from Timeline Sections.")
            }
            .frame(height: 29)
            TimelineEditorTrailingControls(workspace: workspace, nleState: workspace.nleTimelineState)
                .frame(width: TimelineLaneLayout.trailingWidth(showingConformChip: workspace.isHighFPSConformEligible),
                       alignment: .trailing)
        }
        .font(LuttyTheme.secondaryFont)
        .controlSize(.small)
        .padding(.horizontal, TimelineLaneLayout.inset)
        .frame(height: PreviewLayout.videoLaneHeight)
    }

    private func fill(_ segment: TimelineSegment, selected: Bool) -> Color {
        if segment.isGap { return Color.secondary.opacity(0.20) }
        if segment.isFreeze { return Color.cyan.opacity(selected ? 0.75 : 0.32) }
        let retimed = segment.ramp != nil || (segment.rationalRate.map { !$0.isUnit } ?? false)
        return Color.accentColor.opacity(selected ? 0.85 : retimed ? 0.52 : 0.36)
    }

    private func badge(_ segment: TimelineSegment) -> String? {
        if segment.isFreeze { return "❄ " + Workspace.holdTitle(segment.end - segment.start) }
        guard !segment.isGap else { return nil }
        if segment.ramp != nil { return "Ramp" }
        guard let rate = segment.rationalRate, !rate.isUnit else { return nil }
        if segment.isConformed { return "1:1 " + Workspace.speedTitle(rate.value) }
        return Workspace.speedTitle(rate.value)
    }

    private func time(at x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return min(width, max(0, x)) / width * workspace.duration
    }

    private func sectionLabel(_ segment: TimelineSegment) -> String {
        Self.sectionLabel(segment, in: workspace)
    }

    @MainActor
    static func sectionLabel(_ segment: TimelineSegment, in workspace: Workspace) -> String {
        let base = baseSectionLabel(segment)
        let prefixed: String
        if workspace.showsShotPictureScope, !segment.isGap,
           let shotIndex = workspace.shotIndex(for: segment.sectionID) {
            prefixed = "Shot \(shotIndex), \(base)"
        } else {
            prefixed = base
        }
        return workspace.segmentHasShotPictureOverride(segment)
            ? prefixed + ", has per-shot overrides" : prefixed
    }

    private static func baseSectionLabel(_ segment: TimelineSegment) -> String {
        let start = segment.start.formatted(.number.precision(.fractionLength(2)))
        let end = segment.end.formatted(.number.precision(.fractionLength(2)))
        if segment.isFreeze {
            let source = segment.sourceStart.formatted(.number.precision(.fractionLength(2)))
            return "Freeze Frame \(start)–\(end) s, holds \(source) s for \(Workspace.holdTitle(segment.end - segment.start))"
        }
        let base = "\(segment.isGap ? "Gap" : "Section") \(start)–\(end) s"
        if segment.ramp != nil { return base + ", speed ramp" }
        guard !segment.isGap, let rate = segment.rationalRate, !rate.isUnit else { return base }
        let suffix = segment.isConformed ? " (1:1 conformed)" : " (\(Workspace.spokenSpeed(rate.value)))"
        return base + ", \(Workspace.speedTitle(rate.value))\(suffix)"
    }
}

/// Leading timeline tool buttons (Split, Delete, Speed, Freeze) shared by `TimelineEditor` and `WorkspaceTray`.
struct TimelineEditorLeadingControls: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        HStack(spacing: 4) {
            SplitAtPlayhead(workspace: workspace)
            LuttyIconButton(title: "Delete Section", systemImage: "trash",
                            detail: "Select a section, then click here or press Delete.",
                            shortcut: .deleteSection, action: workspace.deleteTimelineSegment)
                .disabled(!workspace.canDeleteTimelineSegment)
            SegmentSpeedButton(workspace: workspace)
            FreezeFrameButton(workspace: workspace)
        }
    }
}

/// Trailing timeline controls (High-FPS Conform chip, Ripple toggle, Timeline Sections menu) shared by
/// `TimelineEditor` and `WorkspaceTray`.
struct TimelineEditorTrailingControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var nleState: NLETimelineViewState

    var body: some View {
        let segments = workspace.timelineSegments
        let suggestions = workspace.visibleShotSuggestions
        let canZoomIn = workspace.canUseNLETimelineControls && nleState.canZoomIn(
            duration: workspace.duration,
            viewportWidth: nleState.lastViewportWidth,
            frameRate: workspace.effectiveTimelineFPS
        )
        HStack(spacing: 6) {
            if workspace.isHighFPSConformEligible {
                HighFPSConformChip(workspace: workspace)
            }
            Toggle("Ripple", isOn: Binding(get: { workspace.rippleDelete }, set: { workspace.rippleDelete = $0 }))
                .optionTooltip("Ripple Delete", detail: "Close the gap after deleting a section. Turn off to keep its original timing.")
            LuttyIconMenu(title: "Timeline Sections", systemImage: "ellipsis.circle") {
                ForEach(segments) { segment in
                    Button(TimelineEditor.sectionLabel(segment, in: workspace)) {
                        workspace.selectTimelineSegment(segment)
                    }
                }
                Divider()
                Button("Segment Speed…") {
                    workspace.showingSegmentSpeedPopover = true
                }
                .disabled(workspace.speedTarget == nil && workspace.selectedFreezeFrame == nil)
                speedMenu
                rampMenu
                if workspace.isHighFPSConformEligible {
                    conformMenu
                }
                Button("Reset Segment Speed") {
                    workspace.resetSelectedSegmentSpeed()
                }
                .disabled(workspace.speedTarget == nil)
                freezeItems
                Divider()
                Button("Zoom In Timeline") { workspace.zoomInTimeline() }
                    .disabled(!canZoomIn)
                Button("Zoom Out Timeline") { workspace.zoomOutTimeline() }
                    .disabled(!workspace.canUseNLETimelineControls || nleState.isFitted)
                Button("Fit Timeline") { workspace.fitTimeline() }
                    .disabled(!workspace.canUseNLETimelineControls || nleState.isFitted)
                Button {
                    workspace.toggleTimelineSnapping()
                } label: {
                    if nleState.snappingEnabled {
                        Label("Magnetic Snapping", systemImage: "checkmark")
                    } else {
                        Text("Magnetic Snapping")
                    }
                }
                .disabled(!workspace.canUseNLETimelineControls)
                Divider()
                ShotSuggestionMenuItems(workspace: workspace, suggestions: suggestions)
                Divider()
                MomentActionMenuItems(workspace: workspace, moments: workspace.moments)
                Divider()
                Button("Set as Reel Cover") { workspace.setReelCoverToPlayhead() }
                    .disabled(!workspace.isVideo || workspace.duration <= 0)
                Divider()
                Button("Reset All Cuts", action: workspace.resetTimeline)
                    .disabled(!workspace.grade.timeline.hasEdits)
            }
        }
    }

    /// Speed applies to the selected section, or to the one under the playhead when nothing is selected.
    @ViewBuilder private var speedMenu: some View {
        let target = workspace.speedTarget
        let current = workspace.speedTargetRate
        Menu(workspace.selectedTimelineSegment == nil ? "Speed (Section at Playhead)" : "Speed (Selected Section)") {
            ForEach(Workspace.speedPresets) { preset in
                Button {
                    workspace.setTimelineSpeed(preset)
                } label: {
                    if target?.ramp == nil && current == preset.value {
                        Label(preset.title, systemImage: "checkmark")
                    } else {
                        Text(preset.title)
                    }
                }
                .disabled(target == nil)
                .accessibilityLabel("Set speed to \(preset.spokenTitle)")
            }
            if let reason = workspace.speedUnavailableReason {
                Divider()
                Text(reason)
            }
        }
        .help(workspace.speedUnavailableReason
              ?? "Change the playback speed of this section. Exported with the video; J/K/L only change review speed.")
        .accessibilityLabel("Segment speed")
    }

    @ViewBuilder private var rampMenu: some View {
        let target = workspace.speedTarget
        Menu("Speed Ramp") {
            Button("Ease In (1× → 0.25×)") { workspace.setTimelineSpeedRamp(.easeIn()) }
                .disabled(target == nil)
            Button("Ease Out (0.25× → 1×)") { workspace.setTimelineSpeedRamp(.easeOut()) }
                .disabled(target == nil)
            Button("Pulse Slow-Mo (1× → 0.25× → 1×)") { workspace.setTimelineSpeedRamp(.pulseSlowMo()) }
                .disabled(target == nil)
            Divider()
            Button("Clear Speed Ramp") { workspace.setTimelineSpeedRamp(nil) }
                .disabled(target?.ramp == nil)
        }
    }

    @ViewBuilder private var conformMenu: some View {
        let current = workspace.grade.timeline.conformedFrameRate
        let sourceInt = Int(workspace.nativeSourceFPS.rounded())
        let targets = HighFPSConform.targets(forSourceFPS: workspace.nativeSourceFPS,
                                             sourceFrameDuration: workspace.sourceFrameDuration)
        Menu("High-FPS Conform") {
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
        }
    }

    /// Freeze holds the frame under the playhead, never the selection.
    @ViewBuilder private var freezeItems: some View {
        let reason = workspace.freezeUnavailableReason
        let length = Workspace.holdTitle(LuttySettings.shared.freezeFrameDefaultSeconds)
        let key = LuttySettings.shared.shortcuts.bindings(for: .freezeFrame).first.map { " (\($0.display))" } ?? ""
        Button("Insert \(length) Freeze Frame at Playhead") { workspace.insertFreezeFrame() }
            .disabled(reason != nil)
            .help(reason ?? "Freeze the frame at the playhead for \(length)\(key). Audio is silent while it holds.")
            .accessibilityLabel("Insert freeze frame at playhead, \(length)")
        Menu("Freeze Frame Length") {
            ForEach(Workspace.freezeLengths, id: \.self) { seconds in
                Button("Insert \(Workspace.holdTitle(seconds)) Freeze Frame") {
                    workspace.insertFreezeFrame(seconds: seconds)
                }
                .accessibilityLabel("Insert freeze frame at playhead, \(Workspace.holdTitle(seconds))")
            }
        }
        .disabled(reason != nil)
        if let reason {
            Text(reason)
        }
        if let freeze = workspace.selectedFreezeFrame {
            Button("Remove Selected Freeze Frame") { workspace.removeSelectedFreezeFrame() }
                .accessibilityLabel("Remove freeze frame, \(Workspace.holdTitle(freeze.end - freeze.start))")
        }
    }
}

/// Miniature inline sparkline drawn across a ramped timeline segment.
private struct SpeedRampSparkline: View {
    let ramp: SpeedRamp

    var body: some View {
        Canvas { ctx, size in
            guard size.width > 4, size.height > 4 else { return }
            let minLog = log2(SpeedRamp.minRate)
            let maxLog = log2(SpeedRamp.maxRate)
            var path = Path()
            let steps = min(32, max(8, Int(size.width / 3)))
            for i in 0...steps {
                let u = Double(i) / Double(steps)
                let rate = min(SpeedRamp.maxRate, max(SpeedRamp.minRate, ramp.rate(atSourceFraction: u)))
                let norm = (log2(rate) - minLog) / (maxLog - minLog)
                let pt = CGPoint(x: u * size.width, y: size.height - norm * size.height)
                if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
            }
            ctx.stroke(path, with: .color(.white.opacity(0.65)), lineWidth: 1.25)
        }
    }
}

/// A 4 pt dot marking a timeline section whose shot has per-shot overrides. Its 7 pt layout frame matches the halo
/// so the badge stays cleanly inside narrow segments, selection strokes, and cyan freeze fills.
private struct ShotPictureOverridePip: View {
    var body: some View {
        ZStack {
            Circle().fill(.black.opacity(0.72)).frame(width: 7, height: 7)
            Circle().fill(.white.opacity(0.95)).frame(width: 4, height: 4)
        }
        .frame(width: 7, height: 7)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SplitAtPlayhead: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        LuttyIconButton(title: "Split at Playhead", systemImage: "scissors",
                        detail: "Add a cut at the current time.", shortcut: .split, action: workspace.splitTimeline)
            .disabled(workspace.playhead <= 0 || workspace.playhead >= workspace.duration)
            .tutorialTarget(.split)
    }
}

private struct SegmentSpeedButton: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let canOpen = workspace.speedTarget != nil || workspace.selectedFreezeFrame != nil
        LuttyIconButton(
            title: "Segment Speed",
            systemImage: "gauge.with.needle",
            detail: workspace.speedUnavailableReason
                ?? "Change speed, speed ramp, pitch, or slow-motion frame synthesis on this section.",
            shortcut: .openSegmentSpeed
        ) {
            workspace.showingSegmentSpeedPopover.toggle()
        }
        .disabled(!canOpen)
        .tutorialTarget(.speed)
        .popover(isPresented: $workspace.showingSegmentSpeedPopover, arrowEdge: .top) {
            if let freeze = workspace.selectedFreezeFrame {
                FreezeFramePopover(workspace: workspace, segment: freeze)
            } else if let target = workspace.speedTarget {
                SegmentSpeedPopover(workspace: workspace, segment: target)
            }
        }
    }
}

private struct FreezeFrameButton: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let length = Workspace.holdTitle(LuttySettings.shared.freezeFrameDefaultSeconds)
        LuttyIconButton(
            title: "Freeze Frame",
            systemImage: "snowflake",
            detail: workspace.freezeUnavailableReason
                ?? "Hold the frame at the playhead for \(length). Audio is silent while it holds.",
            shortcut: .freezeFrame
        ) {
            workspace.insertFreezeFrame()
        }
        .disabled(!workspace.canInsertFreezeFrame)
        .tutorialTarget(.freeze)
    }
}

enum TimelineLaneLayout {
    static let leading: CGFloat = 122
    static let trailing: CGFloat = 108
    static let trailingWithConformChip: CGFloat = 224
    static let inset: CGFloat = 10

    static func trailingWidth(showingConformChip: Bool) -> CGFloat {
        showingConformChip ? trailingWithConformChip : trailing
    }
}

struct TimelineMarker: View {
    let workspace: Workspace
    let width: CGFloat
    let scale: CGFloat

    var body: some View {
        Rectangle().fill(.white.opacity(0.85))
            .frame(width: 1)
            .offset(x: min(width - 1, scale * workspace.playhead))
            .allowsHitTesting(false)
    }
}

/// Thin 4 pt tracking coverage band pinned along the top edge of the cut strip (no extra lane added).
/// Shows tracked intervals in `LuttyTheme.accent`, untracked intervals as a dimmed dashed band, and
/// detected cut boundaries as 1.5 pt amber ticks.
struct SmartMaskTimelineCoverageBar: View {
    let coverage: SmartMaskTimelineCoverage
    let width: CGFloat
    let scale: CGFloat
    var windowStartX: CGFloat = 0
    var windowWidth: CGFloat? = nil

    private static let barHeight: CGFloat = 4

    var body: some View {
        let drawWidth = min(3584, max(0, windowWidth ?? width))
        let startX = windowWidth == nil ? CGFloat(0) : windowStartX

        ZStack(alignment: .topLeading) {
            if drawWidth > 0 {
                Canvas { canvas, size in
                    for span in coverage.spans {
                        let x = CGFloat(span.start) * scale - startX
                        let w = max(1, CGFloat(span.end - span.start) * scale)
                        guard x + w >= -2, x <= size.width + 2 else { continue }
                        let rect = CGRect(x: x, y: 0, width: w, height: size.height)
                        if span.tracked {
                            canvas.fill(Path(rect), with: .color(LuttyTheme.accent))
                        } else {
                            canvas.fill(Path(rect), with: .color(Color.white.opacity(0.14)))
                            var dashLine = Path()
                            dashLine.move(to: CGPoint(x: rect.minX, y: size.height * 0.5))
                            dashLine.addLine(to: CGPoint(x: rect.maxX, y: size.height * 0.5))
                            canvas.stroke(
                                dashLine,
                                with: .color(Color.white.opacity(0.30)),
                                style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])
                            )
                        }
                    }
                    for cut in coverage.cuts {
                        let globalX = min(width - 1.5, max(0, CGFloat(cut) * scale - 0.75))
                        let cx = globalX - startX
                        guard cx >= -2, cx <= size.width + 2 else { continue }
                        let tick = CGRect(x: cx, y: 0, width: 1.5, height: size.height)
                        canvas.fill(Path(tick), with: .color(.orange))
                    }
                }
                .frame(width: drawWidth, height: Self.barHeight)
                .offset(x: startX)
            }
        }
        .frame(width: width, height: Self.barHeight, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 1.5))
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Smart mask tracking coverage")
        .accessibilityValue(coverage.accessibilitySummary)
    }
}

/// Thin 4 pt depth stabilization coverage band pinned along the top edge of the cut strip (shared with Plan 10).
/// Shows stabilized shots in cyan/teal, pending intervals as a dimmed dashed band, and shot boundaries as ticks.
struct DepthTimelineCoverageBar: View {
    let coverage: DepthTimelineCoverage
    let width: CGFloat
    let scale: CGFloat
    var windowStartX: CGFloat = 0
    var windowWidth: CGFloat? = nil

    private static let barHeight: CGFloat = 4

    var body: some View {
        let drawWidth = min(3584, max(0, windowWidth ?? width))
        let startX = windowWidth == nil ? CGFloat(0) : windowStartX

        ZStack(alignment: .topLeading) {
            if drawWidth > 0 {
                Canvas { canvas, size in
                    for span in coverage.spans {
                        let x = CGFloat(span.start) * scale - startX
                        let w = max(1, CGFloat(span.end - span.start) * scale)
                        guard x + w >= -2, x <= size.width + 2 else { continue }
                        let rect = CGRect(x: x, y: 0, width: w, height: size.height)
                        if span.analyzed {
                            canvas.fill(Path(rect), with: .color(Color.cyan.opacity(0.85)))
                        } else {
                            canvas.fill(Path(rect), with: .color(Color.white.opacity(0.14)))
                            var dashLine = Path()
                            dashLine.move(to: CGPoint(x: rect.minX, y: size.height * 0.5))
                            dashLine.addLine(to: CGPoint(x: rect.maxX, y: size.height * 0.5))
                            canvas.stroke(
                                dashLine,
                                with: .color(Color.white.opacity(0.30)),
                                style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])
                            )
                        }
                    }
                    for boundary in coverage.shotBoundaries {
                        let globalX = min(width - 1.5, max(0, CGFloat(boundary) * scale - 0.75))
                        let bx = globalX - startX
                        guard bx >= -2, bx <= size.width + 2 else { continue }
                        let tick = CGRect(x: bx, y: 0, width: 1.5, height: size.height)
                        canvas.fill(Path(tick), with: .color(.white.opacity(0.85)))
                    }
                }
                .frame(width: drawWidth, height: Self.barHeight)
                .offset(x: startX)
            }
        }
        .frame(width: width, height: Self.barHeight, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 1.5))
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Video depth analysis coverage")
        .accessibilityValue(coverage.accessibilitySummary)
    }
}

/// Diamond markers rendered along the timeline strip for video `DepthFocusKeyframe` focus-rack points.
struct DepthFocusKeyframeMarkers: View {
    let keyframes: [DepthTimelineCoverage.KeyframeMarker]
    let width: CGFloat
    let height: CGFloat
    let scale: CGFloat
    var bottomInset: CGFloat = 0
    var windowStartX: CGFloat = 0
    var windowWidth: CGFloat? = nil

    var body: some View {
        let drawWidth = min(3584, max(0, windowWidth ?? width))
        let startX = windowWidth == nil ? CGFloat(0) : windowStartX

        ZStack(alignment: .topLeading) {
            if drawWidth > 0 {
                Canvas { canvas, size in
                    let r: CGFloat = 4
                    let cy = max(5, size.height - bottomInset - 6)
                    for marker in keyframes {
                        let globalX = min(width - r, max(r, CGFloat(marker.editedTime) * scale))
                        let cx = globalX - startX
                        guard cx >= -r - 2, cx <= size.width + r + 2 else { continue }
                        var diamond = Path()
                        diamond.move(to: CGPoint(x: cx, y: cy - r))
                        diamond.addLine(to: CGPoint(x: cx + r, y: cy))
                        diamond.addLine(to: CGPoint(x: cx, y: cy + r))
                        diamond.addLine(to: CGPoint(x: cx - r, y: cy))
                        diamond.closeSubpath()
                        canvas.fill(diamond, with: .color(.cyan))
                        canvas.stroke(diamond, with: .color(.black.opacity(0.8)), lineWidth: 1)
                    }
                }
                .frame(width: drawWidth, height: height)
                .offset(x: startX)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Focus rack keyframes")
        .accessibilityValue("\(keyframes.count) focus keyframe" + (keyframes.count == 1 ? "" : "s"))
    }
}

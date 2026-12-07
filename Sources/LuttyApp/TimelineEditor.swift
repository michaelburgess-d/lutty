import AppKit
import LuttyCore
import SwiftUI
import LuttyTimeline

struct TimelineEditor: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let segments = workspace.timelineSegments
        let suggestions = workspace.visibleShotSuggestions
        let hasCuts = segments.count > 1
        HStack(spacing: 8) {
            TimelineEditorLeadingControls(workspace: workspace)
                .frame(width: TimelineLaneLayout.leadingWidth(hasCuts: hasCuts), alignment: .leading)
            GeometryReader { proxy in
                let scale = proxy.size.width / max(0.001, workspace.duration)
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).fill(LuttyTheme.canvas.opacity(0.6))
                    ForEach(segments) { segment in
                        let selected = workspace.selectedTimelineSegment == segment.id
                        let start = scale * segment.start
                        let width = max(1, scale * (segment.end - segment.start))
                        Button {
                            workspace.selectTimelineSegment(segment)
                        } label: {
                            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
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
                                    if selected {
                                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                            .strokeBorder(LuttyTheme.accent, lineWidth: 1.5)
                                    }
                                }
                                .overlay {
                                    if let badge = badge(segment), width >= 30 {
                                        Text(badge)
                                            .font(LuttyTheme.captionFont.monospacedDigit().weight(.semibold))
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.7)
                                            .foregroundStyle(LuttyTheme.primary)
                                            .padding(.horizontal, 3)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .overlay(alignment: width < 16 ? .center : .topTrailing) {
                                    // A shot with per-shot overrides. The label says so too, so colour is not the only cue.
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
                        .luttyContextMenu {
                            ShotContextMenuItems.nsMenu(workspace: workspace, segment: segment)
                        }
                        .accessibilityLabel(sectionLabel(segment))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help(sectionLabel(segment))
                    }
                    if workspace.duration > 0 {
                        if let coverage = workspace.smartMaskTimelineCoverage {
                            SmartMaskTimelineCoverageBar(
                                coverage: coverage,
                                width: proxy.size.width,
                                scale: scale,
                                onLostSpanClick: coverage.lostSpans.isEmpty ? nil : { editedTime in
                                    workspace.seekToLostObjectSpan(layerID: coverage.layerID, editedTime: editedTime)
                                }
                            )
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
                .help(suggestions.isEmpty
                      ? "Click to select a shot, drag an edge to trim, or right-click for shot actions."
                      : "Click an amber tick to review a suggested cut.")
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
        if segment.isFreeze { return SingleClipShotNaming.freezeBarLabel(duration: segment.end - segment.start) }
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

    /// Unified user-facing shot/freeze/gap label (`UX-083`, O-2) backed by `SingleClipShotNaming`.
    @MainActor
    static func sectionLabel(_ segment: TimelineSegment, in workspace: Workspace) -> String {
        SingleClipShotNaming.accessibilityLabel(
            for: segment,
            in: workspace.timelineSegments,
            hasPerShotOverride: workspace.segmentHasShotPictureOverride(segment)
        )
    }
}

/// Calm leading LHS timeline rail control (`A1-13`, `A1-19`): replaces the cramped 2×2 25×18 icon wall with
/// a single clear **`Edit ▾`** menu button (`54 × 24`) holding Split, Delete Shot / Close Gap, Shot Speed,
/// Freeze Frame, optional Moments / Text actions, Fit Timeline, Ripple Delete, and Magnetic Snapping while
/// keeping keyboard shortcuts, undo/Automation, segment context menus, speed popover, and tutorial targets intact.
struct TimelineEditorLeadingControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var hover = LuttyHoverBox()
    var compact: Bool = false
    var showsMoments: Bool = false
    var hasOverlays: Bool = false
    var onAddMoment: (() -> Void)? = nil
    var onAddText: (() -> Void)? = nil

    init(
        workspace: Workspace,
        compact: Bool = false,
        showsMoments: Bool = false,
        hasOverlays: Bool = false,
        onAddMoment: (() -> Void)? = nil,
        onAddText: (() -> Void)? = nil
    ) {
        self.workspace = workspace
        self.compact = compact
        self.showsMoments = showsMoments
        self.hasOverlays = hasOverlays
        self.onAddMoment = onAddMoment
        self.onAddText = onAddText
    }

    var body: some View {
        let segments = workspace.timelineSegments
        let hasCuts = segments.count > 1
        let selected = segments.first { $0.id == workspace.selectedTimelineSegment }
        let canSplit = workspace.playhead > 0 && workspace.playhead < workspace.duration
        let canDelete = workspace.canDeleteTimelineSegment || (selected?.isGap == true)
        let freeze = workspace.selectedFreezeFrame
        let speedTarget = workspace.speedTarget
        let canOpenSpeed = speedTarget != nil || freeze != nil
        let nleState = workspace.nleTimelineState
        let canAddMoment = workspace.canAddMoment
            && onAddMoment != nil
            && workspace.duration > 0
            && workspace.playhead >= 0
            && workspace.playhead < workspace.duration

        let deleteTitle: String = if let selected {
            if selected.isFreeze {
                "Remove Freeze"
            } else if selected.isGap {
                "Close Gap"
            } else {
                "Delete \(SingleClipShotNaming.shotTitle(for: selected, in: segments))"
            }
        } else {
            "Delete Shot"
        }

        let speedTitle = freeze != nil ? "Freeze Length…" : "Shot Speed…"
        let isPopoverActive = workspace.showingSegmentSpeedPopover

        ZStack {
            Menu {
                Button("Split at Playhead", systemImage: "scissors", action: workspace.splitTimeline)
                    .menuShortcut(.split, in: settings.shortcuts)
                    .disabled(!canSplit)

                Button(role: selected?.isGap == true ? nil : .destructive) {
                    if let selected {
                        workspace.deleteTimelineShotWithConfirmation(selected.id)
                    }
                } label: {
                    Label(deleteTitle, systemImage: "trash")
                }
                .menuShortcut(.deleteSection, in: settings.shortcuts)
                .disabled(!canDelete)

                Button(speedTitle, systemImage: freeze != nil ? "snowflake" : "gauge.with.dots.needle.50percent") {
                    DispatchQueue.main.async {
                        workspace.showingSegmentSpeedPopover = true
                    }
                }
                .menuShortcut(.openSegmentSpeed, in: settings.shortcuts)
                .disabled(!canOpenSpeed)

                Button("Insert Freeze Frame", systemImage: "snowflake") {
                    workspace.insertFreezeFrame()
                }
                .menuShortcut(.freezeFrame, in: settings.shortcuts)
                .disabled(!workspace.canInsertFreezeFrame)

                if showsMoments || hasOverlays {
                    Divider()
                    if showsMoments {
                        Button("Add Moment at Playhead", systemImage: "sparkles") {
                            onAddMoment?()
                        }
                        .menuShortcut(.addMoment, in: settings.shortcuts)
                        .disabled(!canAddMoment)
                    }
                    if hasOverlays {
                        Button("Add Text at Playhead", systemImage: "text.badge.plus") {
                            onAddText?()
                        }
                    }
                }

                Divider()

                Button("Fit Timeline to View", systemImage: "arrow.up.left.and.arrow.down.right") {
                    nleState.fitToView()
                }
                .disabled(workspace.duration <= 0 || nleState.isFitted)

                if hasCuts {
                    Button {
                        workspace.rippleDelete.toggle()
                    } label: {
                        if workspace.rippleDelete {
                            Label("Close Gap (Ripple)", systemImage: "checkmark")
                        } else {
                            Text("Close Gap (Ripple)")
                        }
                    }
                }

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
            } label: {
                HStack(spacing: 3) {
                    Text("Edit")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(isPopoverActive ? LuttyTheme.accent : LuttyTheme.primary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(isPopoverActive ? LuttyTheme.accent : LuttyTheme.secondary)
                        .accessibilityHidden(true)
                }
                .frame(minWidth: 54, minHeight: 24)
                .background {
                    if isPopoverActive {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(LuttyTheme.accent.opacity(0.18))
                    } else if hover.isHovered {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(LuttyTheme.raised.opacity(0.85))
                    }
                }
                .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .onHover { hover.isHovered = $0 }
            .accessibilityLabel("Timeline Edit")
            .accessibilityIdentifier("lutty.timeline.editMenu")
            .optionTooltip(
                "Timeline Edit",
                detail: "Split at playhead (B), delete shot, shot speed, freeze frame, fit timeline, and snapping."
            )
            .background {
                Color.clear.tutorialTarget(.split)
                Color.clear.tutorialTarget(.speed)
                Color.clear.tutorialTarget(.freeze)
            }
        }
        .popover(isPresented: $workspace.showingSegmentSpeedPopover, arrowEdge: .top) {
            if let freeze = workspace.selectedFreezeFrame {
                FreezeFramePopover(workspace: workspace, segment: freeze)
            } else if let target = workspace.speedTarget {
                SegmentSpeedPopover(workspace: workspace, segment: target)
            }
        }
    }
}

/// Trailing timeline controls: High-FPS Conform chip (when eligible) and the pruned **Timeline** `⋯` menu (`UX-088`).
struct TimelineEditorTrailingControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var nleState: NLETimelineViewState
    var compact: Bool = false

    var body: some View {
        let suggestions = workspace.visibleShotSuggestions
        let cutCount = max(0, workspace.timelineSegments.filter { !$0.isGap && !$0.isFreeze }.count - 1)
        let hasEdits = workspace.grade.timeline.hasEdits
        let hasCuts = workspace.timelineSegments.count > 1
        let resetTitle = if cutCount > 0 {
            cutCount == 1 ? "Reset 1 Cut" : "Reset \(cutCount) Cuts"
        } else if hasEdits {
            "Reset Timeline Edits"
        } else {
            "Reset Cuts (no cuts yet)"
        }
        HStack(spacing: 6) {
            if workspace.isHighFPSConformEligible && !compact {
                HighFPSConformChip(workspace: workspace)
            }
            LuttyIconMenu(
                title: "Timeline",
                systemImage: "ellipsis.circle",
                detail: "More Timeline Actions: detect shots, find moments and reset cuts."
            ) {
                ShotSuggestionMenuItems(workspace: workspace, suggestions: suggestions)
                Button("Find Moments…") {
                    workspace.findMomentsForCurrent()
                }
                .disabled(!workspace.isVideo || workspace.selection == nil)
                .help(workspace.isVideo ? "Find standout moments in this video." : "Moments are available for videos.")
                Button(resetTitle, action: workspace.resetTimeline)
                    .disabled(!hasEdits)
                if compact && workspace.isHighFPSConformEligible {
                    Divider()
                    let sourceInt = Int(workspace.nativeSourceFPS.rounded())
                    let current = workspace.grade.timeline.conformedFrameRate
                    let targets = HighFPSConform.targets(
                        forSourceFPS: workspace.nativeSourceFPS,
                        sourceFrameDuration: workspace.sourceFrameDuration
                    )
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
                Divider()
                if hasCuts {
                    Button {
                        workspace.rippleDelete.toggle()
                    } label: {
                        if workspace.rippleDelete {
                            Label("Close Gap (Ripple)", systemImage: "checkmark")
                        } else {
                            Text("Close Gap (Ripple)")
                        }
                    }
                }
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
            }
        }
    }
}

/// Canonical right-click context menu for a timeline shot, freeze or retained gap (`UX-081`, `UX-082`, `UX-087`).
struct ShotContextMenuItems: View {
    /// Non-observing reference so 60 fps playback or playhead ticks never rebuild the open menu and collapse
    /// its `Insert Freeze Frame` submenu (`IDEAS #4`).
    let workspace: Workspace
    let segment: TimelineSegment

    @MainActor
    static func nsMenu(workspace: Workspace, segment: TimelineSegment) -> NSMenu {
        let segments = workspace.timelineSegments
        let header = SingleClipShotNaming.contextMenuHeader(for: segment, in: segments)
        let menu = LuttyNativeMenu.menu(title: header)
        LuttyNativeMenu.addSectionHeader(to: menu, title: header)

        if segment.isGap {
            LuttyNativeMenu.addItem(to: menu, title: "Close Gap") {
                workspace.closeTimelineGap(itemID: segment.id.uuidString)
            }
        } else if segment.isFreeze {
            LuttyNativeMenu.addItem(to: menu, title: "Freeze Length…") {
                workspace.selectTimelineSegment(segment)
                DispatchQueue.main.async {
                    workspace.showingSegmentSpeedPopover = true
                }
            }
            LuttyNativeMenu.addSeparator(to: menu)
            LuttyNativeMenu.addItem(to: menu, title: "Remove Freeze", symbol: "trash") {
                workspace.selectTimelineSegment(segment)
                workspace.removeSelectedFreezeFrame()
            }
        } else {
            let canSplit = workspace.playhead > 0 && workspace.playhead < workspace.duration
            let canDelete = segments.filter { !$0.isGap && !$0.isFreeze }.count > 1
            let splitKey = LuttySettings.shared.shortcuts.bindings(for: .split).first.map { " (\($0.display))" } ?? ""
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Split at Playhead\(splitKey)",
                symbol: "scissors",
                enabled: canSplit,
                toolTip: canSplit ? "Add a cut at the current playhead frame." : "Move the playhead inside the clip to add a cut."
            ) {
                workspace.splitTimeline()
            }
            LuttyNativeMenu.addItem(to: menu, title: "Shot Speed…", symbol: "gauge.with.needle") {
                workspace.selectTimelineSegment(segment)
                DispatchQueue.main.async {
                    workspace.showingSegmentSpeedPopover = true
                }
            }
            let canFreeze = workspace.canInsertFreezeFrame
            LuttyNativeMenu.addSubmenu(
                to: menu,
                title: "Insert Freeze Frame",
                symbol: "snowflake",
                enabled: canFreeze,
                toolTip: canFreeze ? "Hold the current frame at the playhead." : workspace.freezeUnavailableReason
            ) { submenu in
                for seconds in Workspace.freezeLengths {
                    LuttyNativeMenu.addItem(to: submenu, title: "Hold \(Workspace.holdTitle(seconds)) at Playhead") {
                        workspace.insertFreezeFrame(seconds: seconds)
                    }
                }
            }
            LuttyNativeMenu.addSeparator(to: menu)
            LuttyNativeMenu.addItem(
                to: menu,
                title: canDelete ? "Delete Shot" : "Delete Shot (only shot)",
                symbol: "trash",
                enabled: canDelete,
                toolTip: canDelete ? nil : "Split the clip before deleting a shot."
            ) {
                workspace.deleteTimelineShotWithConfirmation(segment.id)
            }
        }
        return menu
    }

    var body: some View {
        let segments = workspace.timelineSegments
        let header = SingleClipShotNaming.contextMenuHeader(for: segment, in: segments)
        if segment.isGap {
            Text(header)
            Divider()
            Button("Close Gap") {
                workspace.closeTimelineGap(itemID: segment.id.uuidString)
            }
        } else if segment.isFreeze {
            Text(header)
            Divider()
            Button("Freeze Length…") {
                workspace.selectTimelineSegment(segment)
                DispatchQueue.main.async {
                    workspace.showingSegmentSpeedPopover = true
                }
            }
            Divider()
            Button("Remove Freeze", role: .destructive) {
                workspace.selectTimelineSegment(segment)
                workspace.removeSelectedFreezeFrame()
            }
        } else {
            let canSplit = workspace.playhead > 0 && workspace.playhead < workspace.duration
            let canDelete = segments.filter { !$0.isGap && !$0.isFreeze }.count > 1
            let splitKey = LuttySettings.shared.shortcuts.bindings(for: .split).first.map { " (\($0.display))" } ?? ""
            Text(header)
            Divider()
            Button("Split at Playhead\(splitKey)") {
                workspace.splitTimeline()
            }
            .disabled(!canSplit)
            .help(canSplit ? "Add a cut at the current playhead frame." : "Move the playhead inside the clip to add a cut.")
            Button("Shot Speed…") {
                workspace.selectTimelineSegment(segment)
                DispatchQueue.main.async {
                    workspace.showingSegmentSpeedPopover = true
                }
            }
            Menu("Insert Freeze Frame") {
                ForEach(Workspace.freezeLengths, id: \.self) { seconds in
                    Button("Hold \(Workspace.holdTitle(seconds)) at Playhead") {
                        workspace.insertFreezeFrame(seconds: seconds)
                    }
                }
            }
            .disabled(!workspace.canInsertFreezeFrame)
            .help(workspace.freezeUnavailableReason ?? "Insert a freeze frame at the playhead.")
            Divider()
            Button(canDelete ? "Delete Shot" : "Delete Shot (only shot)", role: .destructive) {
                workspace.deleteTimelineShotWithConfirmation(segment.id)
            }
            .disabled(!canDelete)
            .help(canDelete ? "Delete this shot." : "Split the clip before deleting a shot.")
        }
    }
}

/// Empty video lane context menu (`UX-081`).
struct EmptyTimelineLaneContextMenuItems: View {
    /// Non-observing references so playback and hover updates never rebuild the open menu (`IDEAS #4`).
    let workspace: Workspace
    let nleState: NLETimelineViewState

    @MainActor
    static func nsMenu(workspace: Workspace, nleState: NLETimelineViewState) -> NSMenu {
        let menu = LuttyNativeMenu.menu(title: "Timeline")
        let canSplit = workspace.playhead > 0 && workspace.playhead < workspace.duration
        LuttyNativeMenu.addItem(
            to: menu,
            title: "Split at Playhead",
            symbol: "scissors",
            enabled: canSplit,
            toolTip: canSplit ? "Add a cut at the current playhead frame." : "Move the playhead inside the clip to add a cut."
        ) {
            workspace.splitTimeline()
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: workspace.shots.suggestions == nil ? "Detect Shots" : "Detect Shots Again",
            enabled: workspace.canDetectShots,
            toolTip: workspace.canDetectShots ? "Detect scene cuts in this clip." : "Shot detection is unavailable for this clip."
        ) {
            workspace.detectShots()
        }
        let canFindMoments = workspace.isVideo && workspace.selection != nil
        LuttyNativeMenu.addItem(
            to: menu,
            title: "Find Moments…",
            enabled: canFindMoments,
            toolTip: workspace.isVideo ? "Find standout moments in this video." : "Moments are available for videos."
        ) {
            workspace.findMomentsForCurrent()
        }
        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(
            to: menu,
            title: "Magnetic Snapping",
            checked: nleState.snappingEnabled,
            enabled: workspace.canUseNLETimelineControls
        ) {
            workspace.toggleTimelineSnapping()
        }
        return menu
    }

    var body: some View {
        let canSplit = workspace.playhead > 0 && workspace.playhead < workspace.duration
        Button("Split at Playhead") {
            workspace.splitTimeline()
        }
        .disabled(!canSplit)
        .help(canSplit ? "Add a cut at the current playhead frame." : "Move the playhead inside the clip to add a cut.")
        Button(workspace.shots.suggestions == nil ? "Detect Shots" : "Detect Shots Again") {
            workspace.detectShots()
        }
        .disabled(!workspace.canDetectShots)
        .help(workspace.canDetectShots ? "Detect scene cuts in this clip." : "Shot detection is unavailable for this clip.")
        Button("Find Moments…") {
            workspace.findMomentsForCurrent()
        }
        .disabled(!workspace.isVideo || workspace.selection == nil)
        .help(workspace.isVideo ? "Find standout moments in this video." : "Moments are available for videos.")
        Divider()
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

enum TimelineLaneLayout {
    /// Calm vertical LHS rail width (`58 pt`, accommodating `26 × 24` `LuttyRailCell` targets cleanly).
    static let leading: CGFloat = 58
    static let leadingWithCuts: CGFloat = 58
    /// Sleek vertical trailing icon column width (`42 pt`, with Compact Timeline button retired).
    static let trailing: CGFloat = 42
    static let trailingWithConformChip: CGFloat = 42
    static let inset: CGFloat = 8
    static let columnSpacing: CGFloat = 6
    /// Minimum scrollable timeline track width preserved even at narrow column widths (`B-B1`).
    static let minimumTrackWidth: CGFloat = 140
    static let minimumLeadingWidth: CGFloat = 54
    static let minimumTrailingWidth: CGFloat = 36

    static func leadingWidth(
        hasCuts: Bool,
        showingConformChip: Bool = false,
        availableWidth: CGFloat? = nil
    ) -> CGFloat {
        let idealLeading = hasCuts ? leadingWithCuts : leading
        guard let availableWidth, availableWidth.isFinite, availableWidth > 0 else {
            return idealLeading
        }
        let idealTrailing = showingConformChip ? trailingWithConformChip : trailing
        let budget = max(0, availableWidth - inset * 2 - columnSpacing * 2 - minimumTrackWidth)
        let totalIdeal = idealLeading + idealTrailing
        guard totalIdeal > budget else { return idealLeading }
        let minTotal = minimumLeadingWidth + minimumTrailingWidth
        if budget <= minTotal {
            let ratio = minimumLeadingWidth / minTotal
            return max(44, (budget * ratio).rounded(.down))
        }
        let excess = budget - minTotal
        let leadingShare = (idealLeading - minimumLeadingWidth) / max(1, totalIdeal - minTotal)
        return min(idealLeading, (minimumLeadingWidth + excess * leadingShare).rounded(.down))
    }

    static func trailingWidth(
        showingConformChip: Bool,
        hasCuts: Bool = false,
        availableWidth: CGFloat? = nil
    ) -> CGFloat {
        let idealTrailing = showingConformChip ? trailingWithConformChip : trailing
        guard let availableWidth, availableWidth.isFinite, availableWidth > 0 else {
            return idealTrailing
        }
        let idealLeading = hasCuts ? leadingWithCuts : leading
        let budget = max(0, availableWidth - inset * 2 - columnSpacing * 2 - minimumTrackWidth)
        let totalIdeal = idealLeading + idealTrailing
        guard totalIdeal > budget else { return idealTrailing }
        let resolvedLeading = leadingWidth(
            hasCuts: hasCuts,
            showingConformChip: showingConformChip,
            availableWidth: availableWidth
        )
        return min(idealTrailing, max(34, (budget - resolvedLeading).rounded(.down)))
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
/// Shows tracked intervals in `LuttyTheme.accent`, untracked intervals as a dimmed dashed band,
/// Lost object spans as 45° amber hatching (clickable to seek + arm `Correct Here…`), detected cut
/// boundaries as 1.5 pt amber ticks, and user correction keyframes as white diamond markers.
struct SmartMaskTimelineCoverageBar: View {
    let coverage: SmartMaskTimelineCoverage
    let width: CGFloat
    let scale: CGFloat
    var windowStartX: CGFloat = 0
    var windowWidth: CGFloat? = nil
    var onLostSpanClick: ((Double) -> Void)? = nil

    private static let barHeight: CGFloat = 4

    var body: some View {
        let drawWidth = min(3584, max(0, windowWidth ?? width))
        let startX = windowWidth == nil ? CGFloat(0) : windowStartX
        let canvasHeight: CGFloat = coverage.correctionTimes.isEmpty ? Self.barHeight : 7
        let interactiveLost = onLostSpanClick != nil && !coverage.lostSpans.isEmpty
        let frameHeight: CGFloat = interactiveLost ? max(10, canvasHeight) : canvasHeight

        ZStack(alignment: .topLeading) {
            if drawWidth > 0 {
                Canvas { canvas, size in
                    let barRect = CGRect(x: 0, y: 0, width: size.width, height: Self.barHeight)
                    canvas.drawLayer { barCtx in
                        barCtx.clip(to: Path(roundedRect: barRect, cornerRadius: LuttyTheme.badgeCornerRadius))
                        for span in coverage.spans {
                            let x = CGFloat(span.start) * scale - startX
                            let w = max(1, CGFloat(span.end - span.start) * scale)
                            guard x + w >= -2, x <= size.width + 2 else { continue }
                            let rect = CGRect(x: x, y: 0, width: w, height: Self.barHeight)
                            if span.tracked {
                                barCtx.fill(Path(rect), with: .color(LuttyTheme.accent))
                            } else {
                                barCtx.fill(Path(rect), with: .color(Color.white.opacity(0.14)))
                                var dashLine = Path()
                                dashLine.move(to: CGPoint(x: rect.minX, y: Self.barHeight * 0.5))
                                dashLine.addLine(to: CGPoint(x: rect.maxX, y: Self.barHeight * 0.5))
                                barCtx.stroke(
                                    dashLine,
                                    with: .color(Color.white.opacity(0.30)),
                                    style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])
                                )
                            }
                        }
                        for lost in coverage.lostSpans {
                            let x = CGFloat(lost.start) * scale - startX
                            let w = max(2, CGFloat(lost.end - lost.start) * scale)
                            guard x + w >= -2, x <= size.width + 2 else { continue }
                            let rect = CGRect(x: x, y: 0, width: w, height: Self.barHeight)
                            barCtx.fill(Path(rect), with: .color(Color.orange.opacity(0.28)))
                            barCtx.drawLayer { hatchCtx in
                                hatchCtx.clip(to: Path(rect))
                                let step: CGFloat = 4
                                var hatch = Path()
                                var hx = rect.minX - Self.barHeight
                                while hx <= rect.maxX + Self.barHeight {
                                    hatch.move(to: CGPoint(x: hx, y: Self.barHeight))
                                    hatch.addLine(to: CGPoint(x: hx + Self.barHeight, y: 0))
                                    hx += step
                                }
                                hatchCtx.stroke(hatch, with: .color(Color.orange.opacity(0.9)), lineWidth: 1.2)
                            }
                        }
                        for cut in coverage.cuts {
                            let globalX = min(width - 1.5, max(0, CGFloat(cut) * scale - 0.75))
                            let cx = globalX - startX
                            guard cx >= -2, cx <= size.width + 2 else { continue }
                            let tick = CGRect(x: cx, y: 0, width: 1.5, height: Self.barHeight)
                            barCtx.fill(Path(tick), with: .color(.orange))
                        }
                    }

                    if !coverage.correctionTimes.isEmpty {
                        let r: CGFloat = 3
                        let cy: CGFloat = 3.5
                        for time in coverage.correctionTimes {
                            let globalX = min(width - r, max(r, CGFloat(time) * scale))
                            let cx = globalX - startX
                            guard cx >= -r - 2, cx <= size.width + r + 2 else { continue }
                            var diamond = Path()
                            diamond.move(to: CGPoint(x: cx, y: cy - r))
                            diamond.addLine(to: CGPoint(x: cx + r, y: cy))
                            diamond.addLine(to: CGPoint(x: cx, y: cy + r))
                            diamond.addLine(to: CGPoint(x: cx - r, y: cy))
                            diamond.closeSubpath()
                            canvas.fill(diamond, with: .color(.white))
                            canvas.stroke(diamond, with: .color(.black.opacity(0.85)), lineWidth: 1)
                        }
                    }
                }
                .frame(width: drawWidth, height: canvasHeight)
                .offset(x: startX)
                .allowsHitTesting(false)
            }

            if interactiveLost, let onLostSpanClick {
                ForEach(coverage.lostSpans) { lost in
                    let spanX = max(0, CGFloat(lost.start) * scale)
                    let spanW = min(max(0, width - spanX), max(8, CGFloat(lost.end - lost.start) * scale))
                    if spanW > 0, spanX + spanW >= startX - 16, spanX <= startX + drawWidth + 16 {
                        Button {
                            onLostSpanClick(lost.start)
                        } label: {
                            Color.clear
                                .frame(width: spanW, height: frameHeight)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .offset(x: spanX)
                        .help("Object lost — click to jump here and correct track")
                        .accessibilityLabel("Object lost span, click to seek and correct")
                    }
                }
            }
        }
        .frame(width: width, height: frameHeight, alignment: .topLeading)
        .allowsHitTesting(interactiveLost)
        .accessibilityElement(children: interactiveLost ? .contain : .ignore)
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
        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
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

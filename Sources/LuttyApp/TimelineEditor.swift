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
                        .optionTooltip(sectionLabel(segment), detail: "Click to select. Drag an edge to trim. Right-click for shot actions.")
                    }
                    if workspace.duration > 0 {
                        if let coverage = workspace.smartMaskTimelineCoverage {
                            SmartMaskTimelineCoverageBar(
                                coverage: coverage,
                                width: proxy.size.width,
                                scale: scale,
                                layerName: workspace.displayedStyleLayer(withID: coverage.layerID)?.name,
                                onSeekTime: { editedTime, promptTrack in
                                    workspace.seekToSmartMaskTime(editedTime, promptTrack: promptTrack)
                                },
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
        if segment.isFreeze { return LuttyTheme.guide.opacity(selected ? 0.75 : 0.32) }
        let retimed = segment.ramp != nil || (segment.rationalRate.map { !$0.isUnit } ?? false)
        return LuttyTheme.accent.opacity(selected ? 0.85 : retimed ? 0.52 : 0.36)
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

/// Compact vertical 2×2 grid of `LuttyRailCell` (`26 × 24`) edit icons on the 58 pt LHS timeline rail:
/// **Split** (`scissors`), **Delete** (`trash`), **Shot Speed / Freeze Length** (`gauge.with.dots.needle.50percent`
/// / `snowflake`), and **Freeze Frame** (`snowflake`), preserving keyboard shortcuts, undo/Automation,
/// speed popover, and tutorial targets.
struct TimelineEditorLeadingControls: View {
    @ObservedObject var workspace: Workspace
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
        let _ = BodyCounts.note("TimelineEditorLeadingControls")
        let canSplit = workspace.playheadInsideClip
        let (deleteTarget, deleteTitle, deleteUnavailableReason) = workspace.ignoringSliderTicks {
            (workspace.timelineDeleteTarget, workspace.timelineDeleteTitle, workspace.timelineDeleteUnavailableReason)
        }
        let freeze = workspace.selectedFreezeFrame
        let speedTarget = workspace.speedTarget
        let canOpenSpeed = speedTarget != nil || freeze != nil

        let speedTitle = freeze != nil ? "Freeze Length…" : "Shot Speed…"
        let speedDetail = freeze != nil
            ? "Adjust how long the selected freeze frame holds."
            : (canOpenSpeed
                ? "Adjust playback speed or add a speed ramp for the selected shot."
                : "Select a shot to adjust its speed.")
        let isPopoverActive = workspace.showingSegmentSpeedPopover

        VStack(spacing: 2) {
            HStack(spacing: 2) {
                LuttyRailCell(
                    title: "Split at Playhead",
                    detail: canSplit
                        ? "Cuts at the playhead. Hold the key to cut where you click."
                        : "Move the playhead inside the clip to add a cut.",
                    shortcut: .split,
                    action: workspace.splitTimeline
                ) {
                    Image(systemName: "scissors")
                        .font(LuttyTheme.iconSmallFont)
                }
                .disabled(!canSplit)
                .accessibilityIdentifier("lutty.timeline.split")
                .tutorialTarget(.split)

                LuttyRailCell(
                    title: deleteTitle,
                    detail: deleteUnavailableReason ?? Self.deleteDetail(for: deleteTarget),
                    shortcut: .deleteSection,
                    isDestructive: true
                ) {
                    workspace.deleteSelectedTimelineItem()
                } label: {
                    Image(systemName: "trash")
                        .font(LuttyTheme.iconSmallFont)
                }
                .disabled(deleteTarget == nil)
                .accessibilityIdentifier("lutty.timeline.delete")
            }

            HStack(spacing: 2) {
                LuttyRailCell(
                    title: speedTitle,
                    detail: speedDetail,
                    shortcut: .openSegmentSpeed,
                    active: isPopoverActive
                ) {
                    workspace.showingSegmentSpeedPopover = true
                } label: {
                    Image(systemName: freeze != nil ? "snowflake" : "gauge.with.dots.needle.50percent")
                        .font(LuttyTheme.iconSmallFont)
                }
                .disabled(!canOpenSpeed)
                .accessibilityIdentifier("lutty.timeline.speed")
                .tutorialTarget(.speed)
                .popover(isPresented: $workspace.showingSegmentSpeedPopover, arrowEdge: .top) {
                    if let freeze = workspace.selectedFreezeFrame {
                        FreezeFramePopover(workspace: workspace, segment: freeze).id(freeze.id)
                    } else if let target = workspace.speedTarget {
                        SegmentSpeedPopover(workspace: workspace, segment: target)
                    }
                }

                PlayheadScope {
                    LuttyRailCell(
                        title: "Insert Freeze Frame",
                        detail: workspace.freezeUnavailableReason ?? "Hold the current frame at the playhead.",
                        shortcut: .freezeFrame
                    ) {
                        workspace.insertFreezeFrame()
                    } label: {
                        Image(systemName: "snowflake")
                            .font(LuttyTheme.iconSmallFont)
                    }
                    .disabled(!workspace.canInsertFreezeFrame)
                    .accessibilityIdentifier("lutty.timeline.freeze")
                    .tutorialTarget(.freeze)
                }
            }

            if onAddMoment != nil || onAddText != nil {
                HStack(spacing: 2) {
                    if let onAddMoment {
                        PlayheadScope {
                            LuttyRailCell(
                                title: "Add Moment",
                                detail: workspace.canAddMoment
                                    ? "Mark a moment at the current playhead."
                                    : "Open a video clip to add a moment.",
                                shortcut: .addMoment,
                                action: onAddMoment
                            ) {
                                Image(systemName: "sparkles")
                                    .font(LuttyTheme.iconSmallFont)
                            }
                            .disabled(!workspace.canAddMoment)
                            .accessibilityIdentifier("lutty.timeline.addMoment")
                            .tutorialTarget(.addMoment)
                        }
                    }

                    if let onAddText {
                        LuttyRailCell(
                            title: "Add Text",
                            detail: workspace.selection != nil
                                ? "Add a timed title overlay at the current playhead."
                                : "Open media to add a text overlay.",
                            action: onAddText
                        ) {
                            Image(systemName: "textformat")
                                .font(LuttyTheme.iconSmallFont)
                        }
                        .disabled(workspace.selection == nil)
                        .accessibilityIdentifier("lutty.timeline.addText")
                    }
                }
            }
        }
        .frame(width: 54)
    }

    private static func deleteDetail(for target: TimelineDeleteTarget?) -> String {
        switch target {
        case .shot: LuttySettings.shared.rippleDelete
            ? "Later shots move earlier to close the gap." : "Leaves a black, silent gap in its place."
        case .freeze: "The shot plays on without holding this frame."
        case .gap: "Later shots move earlier to close it."
        case .title: "Takes the selected title off this clip."
        case .keyframe: "Takes away only the selected keyframe."
        case .effect: "Takes the selected effect and its keyframes off this clip."
        case .transition: "The cut stays, with no transition or audio split."
        case .cut: "Joins the two shots back together."
        case nil: ""
        }
    }
}

/// Trailing timeline configuration menu popup (`gearshape`): **Fit Timeline to View**, **Magnetic Snapping**,
/// **Close Gap After Delete**, **High-FPS Conform**, and **Reset Cuts**. (`Detect Shots` and `Find Moments` live
/// directly in `StagePreviewTopStrip`.)
struct TimelineEditorTrailingControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var nleState: NLETimelineViewState
    var compact: Bool = false
    /// Overrides the default `!compact` gate so the trailing timeline rail can surface `HighFPSConformChip`
    /// whenever the active clip qualifies (`Plan 109`).
    var showConformChip: Bool? = nil

    var body: some View {
        let _ = BodyCounts.note("TimelineEditorTrailingControls")
        let cutCount = max(0, workspace.timelineSegments.filter { !$0.isGap && !$0.isFreeze }.count - 1)
        let hasEdits = workspace.ignoringSliderTicks { workspace.grade.timeline.hasEdits }
        let hasCuts = workspace.timelineSegments.count > 1
        let resetTitle = if cutCount > 0 {
            cutCount == 1 ? "Reset 1 Cut" : "Reset \(cutCount) Cuts"
        } else if hasEdits {
            "Reset Timeline Edits"
        } else {
            "Reset Cuts (no cuts yet)"
        }
        HStack(spacing: 6) {
            if workspace.isHighFPSConformEligible && (showConformChip ?? !compact) {
                HighFPSConformChip(workspace: workspace)
            }
            LuttyIconMenu(
                title: "Timeline Settings",
                systemImage: "gearshape",
                detail: "Fit the timeline, choose how snapping and deleting work, conform the frame rate, and reset cuts."
            ) {
                Button("Fit Timeline to View", systemImage: "arrow.up.left.and.arrow.down.right") {
                    nleState.fitToView()
                }
                .disabled(workspace.duration <= 0 || nleState.isFitted)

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

                if hasCuts {
                    Button {
                        workspace.rippleDelete.toggle()
                    } label: {
                        if workspace.rippleDelete {
                            Label("Close Gap After Delete", systemImage: "checkmark")
                        } else {
                            Text("Close Gap After Delete")
                        }
                    }
                }

                if workspace.isHighFPSConformEligible {
                    let sourceInt = Int(workspace.nativeSourceFPS.rounded())
                    let current = workspace.ignoringSliderTicks { workspace.grade.timeline.conformedFrameRate }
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

                Button(resetTitle, action: workspace.resetTimeline)
                    .disabled(!hasEdits)
            }
            .accessibilityIdentifier("lutty.timeline.configMenu")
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
    /// `time` is where on the timeline the menu was opened, when it was opened with the pointer.
    static func nsMenu(workspace: Workspace, segment: TimelineSegment, at time: Double? = nil) -> NSMenu {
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
            let canSplit = workspace.playheadInsideClip
            let canDelete = segments.filter { !$0.isGap && !$0.isFreeze }.count > 1
            let splitKey = LuttySettings.shared.shortcuts.bindings(for: .split).first.map { " (\($0.display))" } ?? ""
            if let time {
                let canSplitHere = time > segment.start && time < segment.end
                LuttyNativeMenu.addItem(
                    to: menu,
                    title: "Split Here",
                    symbol: "scissors",
                    enabled: canSplitHere,
                    toolTip: canSplitHere ? "Add a cut where you clicked, at \(MomentsLaneFormat.timecode(time))."
                        : "Click inside the shot to cut there."
                ) {
                    workspace.splitTimeline(at: time)
                }
            }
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
            let canSplit = workspace.playheadInsideClip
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
    static func nsMenu(workspace: Workspace, nleState: NLETimelineViewState, at time: Double? = nil) -> NSMenu {
        let menu = LuttyNativeMenu.menu(title: "Timeline")
        if let time, TimelineSegment.containing(time, in: workspace.timelineSegments)?.kind == .clip {
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Split Here",
                symbol: "scissors",
                toolTip: "Add a cut where you clicked, at \(MomentsLaneFormat.timecode(time))."
            ) {
                workspace.splitTimeline(at: time)
            }
        }
        let canSplit = workspace.playheadInsideClip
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
        let canSplit = workspace.playheadInsideClip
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

/// Thin 4 pt tracking coverage band pinned along the top edge of the cut strip (no extra lane added),
/// backed by an 8 pt interactive hit band (`D3`).
/// Shows tracked intervals in `LuttyTheme.accent`, untracked intervals as a dimmed dashed band (clickable
/// to seek & prompt `Track Segment`), Lost object spans as 45° amber hatching (clickable to seek + arm
/// `Correct Here…`), detected cut boundaries as 1.5 pt amber ticks (clickable to jump to the cut), and
/// user correction keyframes as white diamond markers.
struct SmartMaskTimelineCoverageBar: View {
    let coverage: SmartMaskTimelineCoverage
    let width: CGFloat
    let scale: CGFloat
    var layerName: String? = nil
    var windowStartX: CGFloat = 0
    var windowWidth: CGFloat? = nil
    var onSeekTime: ((Double, Bool) -> Void)? = nil
    var onLostSpanClick: ((Double) -> Void)? = nil

    @MainActor
    private final class HoverState: ObservableObject {
        @Published var hoveredGlobalX: CGFloat? = nil
    }

    @StateObject private var hoverState = HoverState()

    private static let barHeight: CGFloat = 4
    private static let hitBandHeight: CGFloat = 8
    private static let cutTickHitHalfWidth: CGFloat = 5

    private enum HitRegion: Equatable {
        case cut(Double)
        case lost(SmartMaskTimelineCoverage.LostSpan)
        case untracked(SmartMaskTimelineCoverage.Span, editedTime: Double)
        case tracked(editedTime: Double)
    }

    private var trackedPercent: Int {
        var tracked = 0.0
        var total = 0.0
        for span in coverage.spans {
            let len = max(0, span.end - span.start)
            total += len
            if span.tracked { tracked += len }
        }
        guard total > 1e-6 else { return 0 }
        return Int(((tracked / total) * 100).rounded())
    }

    private var displayLayerName: String {
        if let name = layerName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return "Smart Mask"
    }

    private func hitRegion(atGlobalX x: CGFloat) -> HitRegion? {
        guard width > 0, scale > 0 else { return nil }
        // 1. Amber cut ticks take highest precision priority.
        var bestCut: Double?
        var bestCutDist = Self.cutTickHitHalfWidth
        for cut in coverage.cuts {
            let cutCenterX = min(width - 0.75, max(0.75, CGFloat(cut) * scale))
            let dist = abs(x - cutCenterX)
            if dist <= bestCutDist {
                bestCutDist = dist
                bestCut = cut
            }
        }
        if let bestCut {
            return .cut(bestCut)
        }

        // 2. Lost object spans (when correction callback is wired).
        if onLostSpanClick != nil {
            for lost in coverage.lostSpans {
                let spanX = max(0, CGFloat(lost.start) * scale)
                let spanW = min(max(0, width - spanX), max(8, CGFloat(lost.end - lost.start) * scale))
                if x >= spanX, x <= spanX + spanW {
                    return .lost(lost)
                }
            }
        }

        let editedTime = min(coverage.duration, max(0, Double(x / scale)))

        // 3. Untracked dashed spans (with 2 pt tolerance for narrow untracked regions).
        let timeTolerance = Double(2.0 / scale)
        if let untracked = coverage.spans.first(where: {
            !$0.tracked && editedTime >= $0.start - timeTolerance && editedTime <= $0.end + timeTolerance
        }) {
            let clamped = min(untracked.end, max(untracked.start, editedTime))
            return .untracked(untracked, editedTime: clamped)
        }

        // 4. Tracked coverage region.
        return .tracked(editedTime: editedTime)
    }

    private func tooltipText(for region: HitRegion?) -> String {
        let prefix = "\(displayLayerName) · Tracked \(trackedPercent)%"
        let hasUntracked = coverage.spans.contains(where: { !$0.tracked })
        switch region {
        case .cut:
            return "\(prefix) — click to jump to detected cut"
        case .lost:
            return "Object lost — click to jump here and correct track"
        case .untracked:
            return "\(prefix) — click untracked region to seek & track"
        case .tracked, .none:
            if hasUntracked {
                return "\(prefix) — click untracked region to seek & track"
            }
            if !coverage.cuts.isEmpty {
                return "\(prefix) — click an amber cut tick to jump to the cut"
            }
            return prefix
        }
    }

    var body: some View {
        let drawWidth = min(3584, max(0, windowWidth ?? width))
        let startX = windowWidth == nil ? CGFloat(0) : windowStartX
        let canvasHeight: CGFloat = coverage.correctionTimes.isEmpty ? Self.barHeight : 7
        let interactiveLost = onLostSpanClick != nil && !coverage.lostSpans.isEmpty
        let isInteractive = onSeekTime != nil || interactiveLost
        let frameHeight: CGFloat = isInteractive
            ? max(Self.hitBandHeight, interactiveLost ? 10 : canvasHeight)
            : canvasHeight
        let hoveredRegion = hoverState.hoveredGlobalX.flatMap { hitRegion(atGlobalX: $0) }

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
                                let isHoveredSpan: Bool = if case let .untracked(hoveredSpan, _) = hoveredRegion {
                                    hoveredSpan.id == span.id
                                } else {
                                    false
                                }
                                barCtx.fill(
                                    Path(rect),
                                    with: .color(Color.white.opacity(isHoveredSpan ? 0.24 : 0.14))
                                )
                                var dashLine = Path()
                                dashLine.move(to: CGPoint(x: rect.minX, y: Self.barHeight * 0.5))
                                dashLine.addLine(to: CGPoint(x: rect.maxX, y: Self.barHeight * 0.5))
                                barCtx.stroke(
                                    dashLine,
                                    with: .color(Color.white.opacity(isHoveredSpan ? 0.58 : 0.30)),
                                    style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])
                                )
                            }
                        }
                        for lost in coverage.lostSpans {
                            let x = CGFloat(lost.start) * scale - startX
                            let w = max(2, CGFloat(lost.end - lost.start) * scale)
                            guard x + w >= -2, x <= size.width + 2 else { continue }
                            let rect = CGRect(x: x, y: 0, width: w, height: Self.barHeight)
                            barCtx.fill(Path(rect), with: .color(LuttyTheme.warning.opacity(0.28)))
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
                                hatchCtx.stroke(hatch, with: .color(LuttyTheme.warning.opacity(0.9)), lineWidth: 1.2)
                            }
                        }
                        for cut in coverage.cuts {
                            let isHoveredCut: Bool = if case let .cut(hoveredCut) = hoveredRegion {
                                abs(hoveredCut - cut) < 1e-6
                            } else {
                                false
                            }
                            let tickWidth: CGFloat = isHoveredCut ? 2.5 : 1.5
                            let globalX = min(width - tickWidth, max(0, CGFloat(cut) * scale - tickWidth * 0.5))
                            let cx = globalX - startX
                            guard cx >= -2, cx <= size.width + 2 else { continue }
                            let tick = CGRect(x: cx, y: 0, width: tickWidth, height: Self.barHeight)
                            barCtx.fill(Path(tick), with: .color(LuttyTheme.warning))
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

                if isInteractive {
                    Color.clear
                        .frame(width: drawWidth, height: frameHeight)
                        .contentShape(Rectangle())
                        .offset(x: startX)
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                hoverState.hoveredGlobalX = startX + location.x
                            case .ended:
                                hoverState.hoveredGlobalX = nil
                            }
                        }
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                                .onEnded { value in
                                    guard hypot(value.translation.width, value.translation.height) < 6 else { return }
                                    let globalX = startX + value.location.x
                                    guard let target = hitRegion(atGlobalX: globalX) else { return }
                                    switch target {
                                    case .cut(let cutTime):
                                        onSeekTime?(cutTime, false)
                                    case .lost(let lost):
                                        if let onLostSpanClick {
                                            onLostSpanClick(lost.start)
                                        } else {
                                            onSeekTime?(lost.start, true)
                                        }
                                    case .untracked(_, let editedTime):
                                        onSeekTime?(editedTime, true)
                                    case .tracked(let editedTime):
                                        onSeekTime?(editedTime, false)
                                    }
                                }
                        )
                        .help(tooltipText(for: hoveredRegion))
                }
            }
        }
        .frame(width: width, height: frameHeight, alignment: .topLeading)
        .allowsHitTesting(isInteractive)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(displayLayerName) smart mask tracking coverage")
        .accessibilityValue(coverage.accessibilitySummary)
        .accessibilityHint("Click an untracked span to seek and track, or click an amber cut tick to jump to the cut.")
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
                            canvas.fill(Path(rect), with: .color(LuttyTheme.guide.opacity(0.85)))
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
                        canvas.fill(diamond, with: .color(LuttyTheme.guide))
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

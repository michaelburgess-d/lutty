import AVFoundation
import LuttyCore
import LuttyTimeline
import SwiftUI

/// Unified `Video › Edit` inspector panel (`Plan 109`, `Plan 110`, `Plan 112`).
/// Hosts clip-level timeline actions, two-level drill-in navigation, inline non-dismissing shot speed & ramp,
/// cut-boundary transitions + J/L cuts, selected title bridge, shot detection, and Moments (`media.moments`).
@MainActor
struct VideoEditPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var moments: MomentsController
    @ObservedObject private var tutorials: GuidedTutorials

    init(workspace: Workspace) {
        self.workspace = workspace
        _moments = ObservedObject(wrappedValue: workspace.moments)
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    /// The Add a Transition tutorial expects a Transitions control (VIDEO tutorials, round 2).
    private var expectsTransitionTutorial: Bool {
        switch tutorials.expected {
        case .addTransition, .transitionDuration: true
        default: false
        }
    }

    /// The Keep the Best Moment tutorial expects a Moments control (VIDEO tutorials, round 2).
    private var expectsMomentsTutorial: Bool {
        switch tutorials.expected {
        case .addMoment, .keepOnlyMoments: true
        default: false
        }
    }

    private var hasVideoSelection: Bool {
        workspace.isVideo && workspace.selection != nil
    }

    private var isDrilledShot: Bool {
        if case .shot = workspace.videoEditDrillTarget { return true }
        return false
    }

    private var isDrilledTransition: Bool {
        if case .transition = workspace.videoEditDrillTarget { return true }
        return false
    }

    private var isDrilledTextOverlay: Bool {
        if case .textOverlay = workspace.videoEditDrillTarget { return true }
        return false
    }

    var body: some View {
        let _ = BodyCounts.note("VideoEditPanel")
        if !hasVideoSelection {
            // section-inventory: header
            LuttyEmptyState(
                workspace.selection == nil
                    ? "Select a video clip to cut, retime, add transitions, or review moments."
                    : "Video editing applies to video clips. Select a video to edit its timeline.",
                title: "Video Edit",
                systemImage: "film"
            ) {
                VideoNeededActions(workspace: workspace)
            }
            .accessibilityIdentifier("lutty.video.edit.emptyState")
        } else {
            // section-inventory: header
            EditingScopeLine(workspace: workspace, part: editedPart)
            // section-inventory: header
            drillInBreadcrumbBar

            clipSection
            shotSection
            transitionsSection
            ReplaceScreenSection(workspace: workspace)
            shotDetectionSection
            MomentsInspectorSection(workspace: workspace, moments: moments, revealed: expectsMomentsTutorial)
        }
    }

    // MARK: - Two-Level Drill-In Breadcrumb (`Plan 109`)

    @ViewBuilder
    private var drillInBreadcrumbBar: some View {
        if workspace.videoEditDrillTarget != .clip {
            HStack(spacing: LuttyTheme.rowSpacing) {
                Button {
                    if case .transition = workspace.videoEditDrillTarget {
                        workspace.selectedTransitionSectionID = nil
                    }
                    workspace.videoEditDrillTarget = .clip
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .accessibilityHidden(true)
                        Text("Back to Clip")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                    }
                    .foregroundStyle(LuttyTheme.accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to Clip")
                .accessibilityIdentifier("lutty.video.edit.backToClip")
                .optionTooltip("Back to Clip", detail: "Return to the top-level clip inspector.")

                Text("·")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)

                Text(drillInTargetLabel)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background { LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.video.edit.drillInBar")
        }
    }

    /// The part named beside the file at the top. The clip itself needs no name.
    private var editedPart: String? {
        workspace.videoEditDrillTarget == .clip ? nil : drillInTargetLabel
    }

    private var drillInTargetLabel: String {
        switch workspace.videoEditDrillTarget {
        case .clip:
            return "Clip"
        case .shot(let segmentID):
            let segments = workspace.timelineSegments
            guard let segment = segments.first(where: { $0.id == segmentID }) else { return "Shot" }
            if segment.isFreeze {
                return SingleClipShotNaming.freezeBarLabel(duration: segment.end - segment.start)
            }
            if segment.isGap { return "Gap" }
            return SingleClipShotNaming.shotTitle(for: segment, in: segments)
        case .transition(let incomingSectionID):
            let joins = TimelineCutJoin.adjacentCutJoins(
                in: workspace.timelineSegments,
                transitions: workspace.grade.timeline.transitions
            )
            if let join = joins.first(where: { $0.incomingSectionID == incomingSectionID }) {
                return "Cut \(join.index)"
            }
            return "Cut"
        case .textOverlay(let overlayID):
            if let overlay = workspace.grade.textOverlays.first(where: { $0.id == overlayID }) {
                let trimmed = overlay.content
                    .split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty }
                if let trimmed, !trimmed.isEmpty {
                    return "Title · \(trimmed)"
                }
            }
            return "Title"
        }
    }

    // MARK: - Clip Section (`video.clip` — starting section)

    private var clipSection: some View {
        let sourceText = SingleClipShotNaming.durationSeconds(max(0, workspace.sourceDuration))
        let editedText = SingleClipShotNaming.durationSeconds(max(0, workspace.duration))
        let durationDetail: String? = workspace.grade.timeline.hasEdits ? "\(sourceText) → \(editedText)" : nil
        let canSplit = workspace.playheadInsideClip
        let selectedOverlay = resolvedSelectedTextOverlay

        return LuttyDisclosure(
            "Clip",
            id: "video.clip",
            systemImage: "film",
            detail: durationDetail,
            revealed: isDrilledTextOverlay
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                LuttyValueRow("Duration", value: workspace.grade.timeline.hasEdits ? "\(sourceText) → \(editedText)" : editedText)
                    .accessibilityIdentifier("lutty.video.clip.duration")

                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    LuttyIconButton(
                        title: "Split at Playhead",
                        systemImage: "scissors",
                        detail: canSplit
                            ? "Add a cut at the current playhead frame."
                            : "Move the playhead inside the clip to add a cut.",
                        shortcut: .split,
                        showsTitle: true,
                        action: workspace.splitTimeline
                    )
                    .disabled(!canSplit)
                    .accessibilityIdentifier("lutty.video.clip.split")

                    PlayheadScope {
                        LuttyIconButton(
                            title: "Insert Freeze",
                            systemImage: "snowflake",
                            detail: workspace.freezeUnavailableReason ?? "Hold the current frame at the playhead.",
                            shortcut: .freezeFrame,
                            showsTitle: true
                        ) {
                            workspace.insertFreezeFrame()
                        }
                        .disabled(!workspace.canInsertFreezeFrame)
                        .accessibilityIdentifier("lutty.video.clip.freeze")
                    }
                }

                Toggle(
                    "Close Gap After Delete",
                    isOn: Binding(
                        get: { workspace.rippleDelete },
                        set: { workspace.rippleDelete = $0 }
                    )
                )
                .font(LuttyTheme.secondaryFont)
                .accessibilityLabel("Close Gap After Delete")
                .accessibilityIdentifier("lutty.video.clip.ripple")
                .optionTooltip(
                    "Close Gap After Delete",
                    detail: "When enabled, deleting a shot pulls following shots earlier instead of leaving a black gap."
                )

                if workspace.isHighFPSConformEligible {
                    HStack(spacing: LuttyTheme.rowSpacing) {
                        Text("High-FPS Conform")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                        Spacer(minLength: 4)
                        HighFPSConformChip(workspace: workspace)
                    }
                    .accessibilityIdentifier("lutty.video.clip.highFPSConform")
                }

                if let overlay = selectedOverlay {
                    LuttyDivider()
                    selectedTitleBridgeCard(overlay)
                }

                if workspace.activeProject?.kind == .mediaEdit, let currentURL = workspace.selection {
                    LuttyDivider()
                    VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                        LuttyGroupLabel("Combine Clips")
                        LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                            Button("Make Reel…") {
                                if workspace.batchSelection.isEmpty {
                                    Task { await workspace.spawnScratchProjectFromSelection(kind: .reel, urls: [currentURL]) }
                                } else {
                                    workspace.makeReelFromSelection()
                                }
                            }
                            .buttonStyle(LuttyButtonStyle(compact: true))
                            .accessibilityLabel("Make Reel from Selection")
                            .accessibilityIdentifier("lutty.video.clip.makeReel")
                            .optionTooltip(
                                "Make Reel…",
                                detail: "Open this clip (or the current selection) in an unsaved Reel project with all edits carried over."
                            )

                            Button("Open in Composite…") {
                                workspace.openInComposite(currentURL)
                            }
                            .buttonStyle(LuttyButtonStyle(compact: true))
                            .accessibilityLabel("Open in Composite Project")
                            .accessibilityIdentifier("lutty.video.clip.openComposite")
                            .optionTooltip(
                                "Open in Composite…",
                                detail: "Open this clip in an unsaved Talk & Composite project with its edits carried over."
                            )
                        }
                    }
                }
            }
        }
        .resetAction(
            title: "Reset All Cuts",
            detail: "Restore the full unedited clip timeline. ⌘Z restores cuts.",
            disabled: !workspace.grade.timeline.hasEdits
        ) {
            workspace.resetTimeline()
        }
        .accessibilityIdentifier("lutty.video.clip")
        .onChange(of: workspace.videoEditDrillTarget) { _, target in
            switch target {
            case .clip:
                break
            case .shot:
                LuttySectionRegistry.open("video.shot")
            case .transition:
                LuttySectionRegistry.open("video.transitions")
            case .textOverlay:
                LuttySectionRegistry.open("video.clip")
            }
        }
    }

    // MARK: - Selected Title Bridge Card (`Plan 112`)

    private var resolvedSelectedTextOverlay: TextOverlay? {
        if case .textOverlay(let id) = workspace.videoEditDrillTarget,
           let drilled = workspace.grade.textOverlays.first(where: { $0.id == id }) {
            return drilled
        }
        guard let selectedID = workspace.selectedTextOverlay else { return nil }
        return workspace.grade.textOverlays.first(where: { $0.id == selectedID })
    }

    private func selectedTitleBridgeCard(_ overlay: TextOverlay) -> some View {
        let clipDuration = max(0, workspace.duration)
        let hasRange = overlay.start != nil || overlay.end != nil
        let effectiveStart = max(0, min(clipDuration, overlay.start ?? 0))
        let effectiveEnd = max(effectiveStart, min(clipDuration, overlay.end ?? clipDuration))
        let spanDuration = max(0, effectiveEnd - effectiveStart)

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                LuttyGroupLabel("Selected Title")
                LuttyStatusPill(overlay.kind.title, tint: LuttyTheme.secondary)
                Spacer(minLength: 4)
                Button("Style in Text →") {
                    workspace.selectedTextOverlay = overlay.id
                    workspace.isEditingTextOnCanvas = false
                    workspace.page = .text
                    LuttySectionRegistry.open("text.layers")
                }
                .buttonStyle(LuttyLinkButtonStyle())
                .accessibilityLabel("Style selected title in Text tab")
                .accessibilityIdentifier("lutty.video.clip.selectedTitle.styleInText")
                .optionTooltip("Style in Text", detail: "Open the Text tab to adjust font, size, colour, tokens, and full styling.")
            }

            TextField(
                "Title words",
                text: Binding(
                    get: {
                        (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay).content
                    },
                    set: { newText in
                        workspace.adjustTextOverlay(overlay.id, label: "Edit Title Words") {
                            $0.content = newText
                        }
                    }
                )
            )
            .textFieldStyle(.roundedBorder)
            .font(LuttyTheme.secondaryFont)
            .accessibilityLabel("Selected title words")
            .accessibilityIdentifier("lutty.video.clip.selectedTitle.words")

            HStack(spacing: 10) {
                titleTimingBadge(label: "In", value: hasRange ? LuttyTimeFormat.tenths(effectiveStart) : "0:00.0")
                titleTimingBadge(label: "Out", value: hasRange ? LuttyTimeFormat.tenths(effectiveEnd) : LuttyTimeFormat.tenths(clipDuration))
                titleTimingBadge(label: "Duration", value: String(format: "%.1f s", locale: Locale(identifier: "en_US_POSIX"), spanDuration))
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                hasRange
                    ? "In \(LuttyTimeFormat.tenths(effectiveStart)), Out \(LuttyTimeFormat.tenths(effectiveEnd)), Duration \(String(format: "%.1f", spanDuration)) seconds"
                    : "Whole clip, Duration \(String(format: "%.1f", spanDuration)) seconds"
            )

            LuttyPicker(
                "Backing",
                selection: Binding(
                    get: { (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay).backingStyle },
                    set: { style in
                        workspace.adjustTextOverlay(overlay.id, label: "Change Text Backing") {
                            $0.backingStyle = style
                        }
                    }
                ),
                choices: TextBackingStyle.allCases.map { LuttyChoice($0, $0.displayName) },
                accessibilityTitle: "Title backing style"
            )
            .optionTooltip("Backing Style", detail: "Choose a pill, lower-third bar, or frosted glass backing behind the title.")

            LuttyPicker(
                "Enter",
                selection: Binding(
                    get: { (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay).enterAnimation },
                    set: { anim in
                        workspace.adjustTextOverlay(overlay.id, label: "Change Enter Animation") {
                            $0.enterAnimation = anim
                        }
                    }
                ),
                choices: TextAnimationKind.allCases.map { LuttyChoice($0, $0.displayName) },
                accessibilityTitle: "Title enter animation"
            )

            LuttyPicker(
                "Exit",
                selection: Binding(
                    get: { (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay).exitAnimation },
                    set: { anim in
                        workspace.adjustTextOverlay(overlay.id, label: "Change Exit Animation") {
                            $0.exitAnimation = anim
                        }
                    }
                ),
                choices: TextAnimationKind.allCases.map { LuttyChoice($0, $0.displayName) },
                accessibilityTitle: "Title exit animation"
            )

            HStack(spacing: 6) {
                LuttyIconButton(
                    title: workspace.isEditingTextOnCanvas ? "Done on Canvas" : "Move on Canvas",
                    systemImage: "hand.point.up.left",
                    detail: workspace.isEditingTextOnCanvas
                        ? "Finish direct on-canvas text positioning and resizing."
                        : "Drag and resize this title directly on the video preview canvas.",
                    prominent: workspace.isEditingTextOnCanvas,
                    showsTitle: true
                ) {
                    workspace.selectedTextOverlay = overlay.id
                    workspace.isEditingTextOnCanvas.toggle()
                }
                .accessibilityIdentifier("lutty.video.clip.selectedTitle.editOnCanvas")

                Spacer(minLength: 0)
            }
        }
        .padding(LuttyTheme.rowSpacing)
        .background { LuttyTheme.optionSurface(selected: isDrilledTextOverlay, cornerRadius: LuttyTheme.fieldCornerRadius) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.video.clip.selectedTitle")
    }

    private func titleTimingBadge(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(LuttyTheme.microFont)
                .foregroundStyle(LuttyTheme.secondary)
            Text(value)
                .font(LuttyTheme.captionFont.monospacedDigit().weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
        }
    }

    // MARK: - Shot & Speed Section (`video.shot`)

    private var shotSection: some View {
        let segments = workspace.timelineSegments
        let selectedSegment = resolvedSelectedSegment(in: segments)
        let selectedDetail: String? = selectedSegment.map { segment in
            if segment.isFreeze {
                return SingleClipShotNaming.freezeBarLabel(duration: segment.end - segment.start)
            }
            if segment.isGap { return "Gap" }
            let name = SingleClipShotNaming.shotTitle(for: segment, in: segments)
            var parts = [name]
            if segment.ramp != nil {
                parts.append("Ramp")
            } else if let rate = segment.rationalRate, !rate.isUnit {
                parts.append(Workspace.speedTitle(rate.value))
            }
            let volume = workspace.shotVolume(for: segment.id)
            if volume != 0 {
                parts.append(SingleClipShotNaming.formatVolume(volume))
            }
            return parts.joined(separator: " · ")
        }

        return LuttyDisclosure(
            "Shot & Speed",
            id: "video.shot",
            systemImage: "gauge.with.dots.needle.50percent",
            detail: selectedDetail,
            revealed: isDrilledShot
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                if let segment = selectedSegment {
                    if segment.isFreeze {
                        let holdSeconds = max(0.1, segment.end - segment.start)
                        LuttyValueRow("Selected", value: SingleClipShotNaming.freezeBarLabel(duration: holdSeconds))
                        LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                            ForEach(Workspace.freezeLengths, id: \.self) { seconds in
                                let isCurrent = abs(holdSeconds - seconds) < 0.05
                                Button(Workspace.holdTitle(seconds)) {
                                    workspace.setFreezeFrameDuration(segmentID: segment.id, seconds: seconds)
                                }
                                .buttonStyle(LuttyButtonStyle(prominent: isCurrent, compact: true))
                                .accessibilityLabel("Freeze for \(Workspace.holdTitle(seconds))")
                            }
                        }
                        Button("Remove Freeze Frame", role: .destructive) {
                            workspace.removeSelectedFreezeFrame()
                        }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .accessibilityLabel("Remove Freeze Frame")
                        .accessibilityIdentifier("lutty.video.shot.removeFreeze")
                        if workspace.showsLevelDialogue {
                            LevelDialogueButton(workspace: workspace)
                        }
                    } else if segment.isGap {
                        LuttyValueRow("Selected", value: "Retained gap")
                        Button("Close Gap") {
                            workspace.deleteTimelineShotWithConfirmation(segment.id)
                        }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .accessibilityLabel("Close Gap")
                        .accessibilityIdentifier("lutty.video.shot.closeGap")
                        if workspace.showsLevelDialogue {
                            LevelDialogueButton(workspace: workspace)
                        }
                    } else {
                        SelectedShotControls(workspace: workspace, segment: segment)
                    }
                } else {
                    LuttyRowNote("Select a shot or freeze frame on the timeline to adjust its speed, volume, speed ramp, or freeze length.")
                    if workspace.showsLevelDialogue {
                        LevelDialogueButton(workspace: workspace)
                    }
                }
            }
        }
        .accessibilityIdentifier("lutty.video.shot")
    }

    private func resolvedSelectedSegment(in segments: [TimelineSegment]) -> TimelineSegment? {
        if let selectedID = workspace.selectedTimelineSegment,
           let selected = segments.first(where: { $0.id == selectedID }) {
            return selected
        }
        if case .shot(let id) = workspace.videoEditDrillTarget,
           let drilled = segments.first(where: { $0.id == id }) {
            return drilled
        }
        // A clip with one shot has its speed here without a selection.
        return workspace.speedTarget
    }

    // MARK: - Transitions & J/L Cuts Section (`video.transitions`)

    private var transitionsSection: some View {
        let detailText: String? = workspace.headerSummary(for: .videoTransitions)

        return LuttyDisclosure(
            "Transitions",
            id: "video.transitions",
            systemImage: "arrow.left.arrow.right",
            detail: detailText,
            revealed: isDrilledTransition || expectsTransitionTutorial
        ) {
            TransitionInspectorView(workspace: workspace)
        }
        .accessibilityIdentifier("lutty.video.transitions")
    }

    // MARK: - Shot Detection Section (`video.shots`)

    private var shotDetectionSection: some View {
        let detecting = workspace.shots.phase == .detecting
        let suggestions = workspace.visibleShotSuggestions
        let detailText: String? = if detecting {
            "Analysing…"
        } else if !suggestions.isEmpty {
            suggestions.count == 1 ? "1 cut" : "\(suggestions.count) cuts"
        } else {
            nil
        }

        return LuttyDisclosure(
            "Shot Detection",
            id: "video.shots",
            systemImage: "scissors.badge.ellipsis",
            detail: detailText,
            busy: detecting
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                HStack(spacing: 6) {
                    LuttyIconButton(
                        title: detecting ? "Cancel Detection" : "Detect Shots",
                        systemImage: detecting ? "xmark.circle" : "scissors.badge.ellipsis",
                        detail: detecting
                            ? "Cancel shot-change analysis."
                            : (workspace.shotDetectionUnavailableReason ?? "Analyse this clip for shot changes and suggest cuts."),
                        shortcut: .detectShots,
                        showsTitle: true
                    ) {
                        if detecting {
                            workspace.cancelShotDetection()
                        } else {
                            workspace.detectShots()
                        }
                    }
                    .disabled(!detecting && !workspace.canDetectShots)
                    .accessibilityIdentifier("lutty.video.shots.detect")

                    Spacer(minLength: 0)
                }

                if !suggestions.isEmpty {
                    HStack(spacing: 6) {
                        Button("Accept All (\(suggestions.count))") {
                            workspace.acceptAllShotSuggestions()
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
                        .accessibilityLabel("Accept all \(suggestions.count) suggested cuts")
                        .accessibilityIdentifier("lutty.video.shots.acceptAll")

                        Button("Dismiss") {
                            workspace.dismissShotSuggestions()
                        }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .accessibilityLabel("Dismiss suggested cuts")
                        .accessibilityIdentifier("lutty.video.shots.dismiss")
                    }
                } else if !detecting {
                    LuttyRowNote("Detects camera cuts and scene boundaries without changing the clip until you accept.")
                }
            }
        }
        .accessibilityIdentifier("lutty.video.shots")
    }
}

// MARK: - The selected shot (`Plan 109`)

private struct SelectedShotControls: View {
    @ObservedObject var workspace: Workspace
    let segment: TimelineSegment

    var body: some View {
        let shotName = SingleClipShotNaming.shotTitle(for: segment, in: workspace.timelineSegments)
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                LuttyValueRow("Selected", value: shotName)
                if segment.isConformed {
                    LuttyStatusPill("1:1 Conformed", tint: LuttyTheme.accent, style: .capsule)
                }
            }
            ShotSpeedEditor(workspace: workspace, segment: segment)
                .id(segment.id)
            LuttyDivider()
            ShotVolumeControl(workspace: workspace, segment: segment)
            if workspace.canDeleteTimelineSegment {
                Button("Delete Shot", role: .destructive) {
                    workspace.deleteTimelineShotWithConfirmation(segment.id)
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel("Delete \(shotName)")
                .accessibilityIdentifier("lutty.video.shot.delete")
            }
        }
    }
}

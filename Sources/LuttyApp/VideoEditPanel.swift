import LuttyCore
import LuttyTimeline
import SwiftUI

/// Unified `Video › Edit` inspector panel (`Plan 109`, `Plan 110`, `Plan 112`).
/// Hosts clip-level timeline actions, shot speed/freeze controls, cut-boundary transitions + J/L cuts,
/// shot detection, and Moments (`media.moments`), with a calm empty state on stills.
@MainActor
struct VideoEditPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var moments: MomentsController

    init(workspace: Workspace) {
        self.workspace = workspace
        _moments = ObservedObject(wrappedValue: workspace.moments)
    }

    private var hasVideoSelection: Bool {
        workspace.isVideo && workspace.selection != nil
    }

    var body: some View {
        if !hasVideoSelection {
            // section-inventory: header
            LuttyEmptyState(
                workspace.selection == nil
                    ? "Select a video clip to cut, retime, add transitions, or review moments."
                    : "Video editing applies to video clips. Select a video to edit its timeline.",
                title: "Video Edit",
                systemImage: "film"
            )
            .accessibilityIdentifier("lutty.video.edit.emptyState")
        } else {
            clipSection
            shotSection
            transitionsSection
            shotDetectionSection
            MomentsInspectorSection(workspace: workspace, moments: moments)
        }
    }

    // MARK: - Clip Section (`video.clip` — starting section)

    private var clipSection: some View {
        let sourceText = SingleClipShotNaming.durationSeconds(max(0, workspace.sourceDuration))
        let editedText = SingleClipShotNaming.durationSeconds(max(0, workspace.duration))
        let durationDetail: String? = workspace.grade.timeline.hasEdits ? "\(sourceText) → \(editedText)" : nil
        let canSplit = workspace.playhead > 0 && workspace.playhead < workspace.duration

        return LuttyDisclosure(
            "Clip",
            id: "video.clip",
            systemImage: "film",
            detail: durationDetail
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

                Toggle(
                    "Close Gap (Ripple)",
                    isOn: Binding(
                        get: { workspace.rippleDelete },
                        set: { workspace.rippleDelete = $0 }
                    )
                )
                .font(LuttyTheme.secondaryFont)
                .accessibilityLabel("Close Gap (Ripple)")
                .accessibilityIdentifier("lutty.video.clip.ripple")
                .optionTooltip(
                    "Close Gap (Ripple)",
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
    }

    // MARK: - Shot & Speed Section (`video.shot`)

    private var shotSection: some View {
        let segments = workspace.timelineSegments
        let selectedSegment = segments.first { $0.id == workspace.selectedTimelineSegment }
        let selectedDetail: String? = selectedSegment.map { segment in
            if segment.isFreeze {
                return SingleClipShotNaming.freezeBarLabel(duration: segment.end - segment.start)
            }
            if segment.isGap { return "Gap" }
            let name = SingleClipShotNaming.shotTitle(for: segment, in: segments)
            if segment.ramp != nil { return "\(name) · Ramp" }
            if let rate = segment.rationalRate, !rate.isUnit {
                return "\(name) · \(Workspace.speedTitle(rate.value))"
            }
            return name
        }

        return LuttyDisclosure(
            "Shot & Speed",
            id: "video.shot",
            systemImage: "gauge.with.dots.needle.50percent",
            detail: selectedDetail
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
                    } else if segment.isGap {
                        LuttyValueRow("Selected", value: "Retained gap")
                        Button("Close Gap") {
                            workspace.deleteTimelineShotWithConfirmation(segment.id)
                        }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .accessibilityLabel("Close Gap")
                        .accessibilityIdentifier("lutty.video.shot.closeGap")
                    } else {
                        let shotName = SingleClipShotNaming.shotTitle(for: segment, in: segments)
                        let currentRate = segment.rationalRate?.value ?? 1.0
                        LuttyValueRow("Selected", value: "\(shotName) · \(Workspace.speedTitle(currentRate))")

                        LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
                            ForEach(Workspace.speedPresets) { preset in
                                let isCurrent = segment.ramp == nil && abs(currentRate - preset.value) < 0.01
                                Button(preset.title) {
                                    workspace.setTimelineSpeed(preset)
                                }
                                .buttonStyle(LuttyButtonStyle(prominent: isCurrent, compact: true))
                                .accessibilityLabel("Set speed to \(preset.spokenTitle)")
                            }
                        }

                        HStack(spacing: 6) {
                            Button("Speed Ramp…") {
                                workspace.showingSegmentSpeedPopover = true
                            }
                            .buttonStyle(LuttyButtonStyle(compact: true))
                            .accessibilityLabel("Open Speed Ramp Curve")
                            .accessibilityIdentifier("lutty.video.shot.speedRamp")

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
                } else {
                    LuttyRowNote("Select a shot or freeze frame on the timeline to adjust its speed, speed ramp, or freeze length.")
                }
            }
        }
        .accessibilityIdentifier("lutty.video.shot")
    }

    // MARK: - Transitions & J/L Cuts Section (`video.transitions`)

    private var transitionsSection: some View {
        let joins = adjacentCutJoins()
        let activeIncomingID = resolvedSelectedTransitionIncomingID(in: joins)
        let activeTransition = activeIncomingID.flatMap { workspace.grade.timeline.transition(forIncomingSectionID: $0) }
        let detailText: String? = workspace.headerSummary(for: .videoTransitions)

        return LuttyDisclosure(
            "Transitions",
            id: "video.transitions",
            systemImage: "arrow.left.arrow.right",
            detail: detailText
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                if joins.isEmpty {
                    LuttyRowNote("Split the clip at the playhead (B) to add cut-boundary transitions or J/L audio splits.")
                } else if let incomingID = activeIncomingID {
                    if joins.count > 1 {
                        let joinChoices = joins.enumerated().map { idx, join in
                            LuttyChoice(join.incomingSectionID, "Cut \(idx + 1) (\(MomentsLaneFormat.timecode(join.joinTime)))")
                        }
                        LuttyPicker(
                            "Cut boundary",
                            selection: Binding(
                                get: { incomingID },
                                set: { nextID in
                                    workspace.selectedTransitionSectionID = nextID
                                    workspace.videoEditDrillTarget = .transition(nextID)
                                }
                            ),
                            choices: joinChoices,
                            accessibilityTitle: "Cut boundary"
                        )
                    }

                    let kindChoices: [LuttyChoice<TimelineTransitionKind?>] =
                        [LuttyChoice(nil, "Hard Cut (None)")]
                        + TimelineTransitionKind.allCases.map { LuttyChoice($0, $0.displayName) }

                    LuttyPicker(
                        "Style",
                        selection: Binding<TimelineTransitionKind?>(
                            get: { activeTransition.flatMap { $0.duration > 0 ? $0.kind : nil } },
                            set: { nextKind in
                                if let nextKind {
                                    var updated = activeTransition ?? TimelineTransition(
                                        incomingSectionID: incomingID,
                                        kind: nextKind
                                    )
                                    updated.kind = nextKind
                                    if updated.duration <= 0 {
                                        updated.duration = TimelineTransition.defaultDuration
                                    }
                                    workspace.setTimelineTransition(updated)
                                } else {
                                    workspace.clearTimelineTransition(forIncomingSectionID: incomingID)
                                }
                            }
                        ),
                        choices: kindChoices,
                        accessibilityTitle: "Transition style"
                    )

                    if let current = activeTransition, current.duration > 0 {
                        LuttySlider(
                            title: "Duration",
                            value: Binding(
                                get: { current.duration },
                                set: { nextDuration in
                                    var updated = current
                                    updated.duration = nextDuration
                                    workspace.setTimelineTransition(updated)
                                }
                            ),
                            range: TimelineTransition.durationRange,
                            step: 0.05,
                            readout: String(format: "%.2f s", locale: Locale(identifier: "en_US_POSIX"), current.duration),
                            resetTo: TimelineTransition.defaultDuration,
                            accessibilityTitle: "Transition duration",
                            defaultLabel: "0.40 s"
                        )

                        if current.kind.supportsDirection {
                            let dirChoices = TransitionDirection.allCases.map { LuttyChoice($0, $0.displayName) }
                            LuttyPicker(
                                "Direction",
                                selection: Binding(
                                    get: { current.direction },
                                    set: { nextDir in
                                        var updated = current
                                        updated.direction = nextDir
                                        workspace.setTimelineTransition(updated)
                                    }
                                ),
                                choices: dirChoices,
                                accessibilityTitle: "Transition direction"
                            )
                        }
                    }

                    let splitOffset = activeTransition?.audioSplitOffset ?? 0.0
                    let offsetLabel: String = if abs(splitOffset) <= TimelineTransition.activeSplitThreshold {
                        "0.0 s"
                    } else if splitOffset < 0 {
                        String(format: "J %.1f s", locale: Locale(identifier: "en_US_POSIX"), abs(splitOffset))
                    } else {
                        String(format: "L +%.1f s", locale: Locale(identifier: "en_US_POSIX"), splitOffset)
                    }
                    LuttySlider(
                        title: "J / L Audio Split",
                        value: Binding(
                            get: { splitOffset },
                            set: { nextOffset in
                                workspace.setTimelineAudioSplitOffset(nextOffset, forIncomingSectionID: incomingID)
                            }
                        ),
                        range: TimelineTransition.audioSplitOffsetRange,
                        step: 0.1,
                        readout: offsetLabel,
                        resetTo: 0,
                        accessibilityTitle: "Audio J or L cut split offset",
                        defaultLabel: "0.0 s"
                    )
                    .optionTooltip(
                        "J / L Audio Split",
                        detail: "Negative values create a J-Cut (incoming audio enters early); positive values create an L-Cut (outgoing audio trails over the cut)."
                    )
                }
            }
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

    // MARK: - Helpers

    private struct CutJoinInfo: Identifiable {
        let incomingSectionID: UUID
        let joinTime: Double
        var id: UUID { incomingSectionID }
    }

    private func adjacentCutJoins() -> [CutJoinInfo] {
        let segments = workspace.timelineSegments.filter { !$0.isGap }
        guard segments.count >= 2 else { return [] }
        var result: [CutJoinInfo] = []
        for index in 1..<segments.count {
            let previous = segments[index - 1]
            let current = segments[index]
            guard previous.kind == .clip && current.kind == .clip else { continue }
            result.append(CutJoinInfo(incomingSectionID: current.sectionID, joinTime: current.start))
        }
        return result
    }

    private func resolvedSelectedTransitionIncomingID(in joins: [CutJoinInfo]) -> UUID? {
        if let selected = workspace.selectedTransitionSectionID,
           joins.contains(where: { $0.incomingSectionID == selected }) {
            return selected
        }
        return joins.first?.incomingSectionID
    }
}

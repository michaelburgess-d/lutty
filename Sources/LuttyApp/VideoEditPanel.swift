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
            )
            .accessibilityIdentifier("lutty.video.edit.emptyState")
        } else {
            // section-inventory: header
            drillInBreadcrumbBar

            clipSection
            shotSection
            transitionsSection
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
                titleTimingBadge(label: "In", value: hasRange ? Self.formatPreciseTime(effectiveStart) : "0:00.0")
                titleTimingBadge(label: "Out", value: hasRange ? Self.formatPreciseTime(effectiveEnd) : Self.formatPreciseTime(clipDuration))
                titleTimingBadge(label: "Duration", value: String(format: "%.1f s", locale: Locale(identifier: "en_US_POSIX"), spanDuration))
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                hasRange
                    ? "In \(Self.formatPreciseTime(effectiveStart)), Out \(Self.formatPreciseTime(effectiveEnd)), Duration \(String(format: "%.1f", spanDuration)) seconds"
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
                    title: workspace.isEditingTextOnCanvas ? "Done on Canvas" : "Edit on Canvas",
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

    private static func formatPreciseTime(_ seconds: Double) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        let mins = Int(clamped) / 60
        let secs = clamped - Double(mins * 60)
        return String(format: "%d:%04.1f", locale: Locale(identifier: "en_US_POSIX"), mins, secs)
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
                    } else if segment.isGap {
                        LuttyValueRow("Selected", value: "Retained gap")
                        Button("Close Gap") {
                            workspace.deleteTimelineShotWithConfirmation(segment.id)
                        }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .accessibilityLabel("Close Gap")
                        .accessibilityIdentifier("lutty.video.shot.closeGap")
                    } else {
                        InlineShotSpeedEditor(workspace: workspace, segment: segment)
                    }
                } else {
                    LuttyRowNote("Select a shot or freeze frame on the timeline to adjust its speed, speed ramp, or freeze length.")
                }
            }
        }
        .accessibilityIdentifier("lutty.video.shot")
    }

    private func resolvedSelectedSegment(in segments: [TimelineSegment]) -> TimelineSegment? {
        if case .shot(let id) = workspace.videoEditDrillTarget,
           let drilled = segments.first(where: { $0.id == id }) {
            return drilled
        }
        guard let selectedID = workspace.selectedTimelineSegment else { return nil }
        return segments.first(where: { $0.id == selectedID })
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

// MARK: - Inline Non-Dismissing Shot & Speed Editor (`Plan 109`)

@MainActor
private struct InlineShotSpeedEditor: View {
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
        previewRamp?.minRate ?? currentConstantRate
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

    var body: some View {
        let shotName = SingleClipShotNaming.shotTitle(for: segment, in: workspace.timelineSegments)

        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                LuttyValueRow(
                    "Selected",
                    value: draft.rampEnabled
                        ? "\(shotName) · Ramp"
                        : "\(shotName) · \(Workspace.speedTitle(currentConstantRate))"
                )
                if segment.isConformed {
                    LuttyStatusPill("1:1 Conformed", tint: LuttyTheme.accent, style: .capsule)
                }
            }

            presetPills

            if !draft.rampEnabled {
                fineSpeedSlider
                if maxAllowedRate < SpeedRamp.maxRate - 1e-6 {
                    LuttyRowNote(
                        "Maximum speed for this short shot is \(Workspace.speedTitle(maxAllowedRate)).",
                        font: LuttyTheme.captionFont
                    )
                }
            }

            durationReadout

            LuttyDivider()

            audioModeControl

            if effectiveMinRate < 0.999 && !segment.isConformed {
                slowMotionControl
            }

            LuttyDivider()

            inlineSpeedRampSection

            retimeOverlaysToggle

            HStack(spacing: 6) {
                Button("Reset to 1×") {
                    cancelPendingScrollCommit()
                    draft.rampEnabled = false
                    draft.logRate = 0
                    draft.audioMode = .keepPitch
                    draft.userChoseAudioMode = false
                    draft.slowMotionMethod = .automatic
                    workspace.resetSelectedSegmentSpeed(retimeOverlays: draft.retimeOverlays)
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .disabled(isDefaultSpeedSettings)
                .accessibilityLabel("Reset \(shotName) speed to normal")
                .accessibilityIdentifier("lutty.video.shot.resetSpeed")

                Spacer(minLength: 4)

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
        .onAppear { syncFromSegment() }
        .onChange(of: segment) { _, _ in syncFromSegment() }
        .onDisappear { flushPendingScrollCommit() }
    }

    private var presetPills: some View {
        LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
            ForEach(Workspace.speedPresets) { preset in
                let clampedValue = min(maxAllowedRate, max(SpeedRamp.minRate, preset.value))
                let exceedsLimit = preset.value > maxAllowedRate + 1e-6
                let isCurrent = !draft.rampEnabled && !exceedsLimit && abs(currentConstantRate - preset.value) < 0.01
                Button(preset.title) {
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
                }
                .buttonStyle(LuttyButtonStyle(prominent: isCurrent, compact: true))
                .disabled(exceedsLimit)
                .opacity(exceedsLimit ? LuttyTheme.disabledOpacity : 1)
                .accessibilityLabel("Set speed to \(preset.spokenTitle)")
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
    }

    private var fineSpeedSlider: some View {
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
        return Text("Edited duration: \(editedText) s (from \(sourceText) s source)")
            .font(LuttyTheme.captionFont.monospacedDigit())
            .foregroundStyle(LuttyTheme.secondary)
            .accessibilityLabel("Edited duration \(editedText) seconds from \(sourceText) seconds source")
    }

    private var audioModeControl: some View {
        VStack(alignment: .leading, spacing: 5) {
            LuttyGroupLabel("Audio Speed Mode", detail: workspace.hasAudioTrack ? nil : "No audio track")
            LuttySegments(
                title: "Audio Speed Mode",
                selection: Binding(
                    get: { draft.audioMode },
                    set: { mode in
                        draft.userChoseAudioMode = true
                        draft.audioMode = mode
                        commitCurrentSettings()
                    }
                ),
                choices: SegmentAudioSpeedMode.allCases.map { LuttyChoice($0, Self.audioModeTitle($0)) },
                showsTitle: true,
                detail: { Self.audioModeTooltip($0) }
            )
            .disabled(!workspace.hasAudioTrack)
            .opacity(workspace.hasAudioTrack ? 1 : LuttyTheme.disabledOpacity)
            .accessibilityIdentifier("lutty.video.shot.audioMode")

            if workspace.hasAudioTrack && hasExtremeSpeed {
                LuttyRowNote("Extreme speeds sound cleanest when silent or varispeed.", font: LuttyTheme.captionFont)
            }
        }
    }

    private var slowMotionControl: some View {
        let capability = SlowMotionCapability.current
        let detail = capability.opticalFlowAvailable
            ? "Choose how intermediate frames are synthesised for slow motion. Automatic uses Optical Flow on this Mac."
            : "Choose how intermediate frames are synthesised for slow motion. Automatic uses Frame Blending on this Mac; Optical Flow requires macOS 15.4+ on Apple Silicon."
        return VStack(alignment: .leading, spacing: 5) {
            LuttyPicker(
                "Slow-Motion Method",
                selection: Binding(
                    get: { draft.slowMotionMethod },
                    set: { next in
                        draft.slowMotionMethod = next
                        commitCurrentSettings()
                    }
                ),
                choices: SlowMotionMethod.allCases.map { LuttyChoice($0, Self.slowMotionTitle($0)) },
                accessibilityTitle: "Slow-Motion Method"
            )
            .optionTooltip("Slow-Motion Method", detail: detail)
            .accessibilityIdentifier("lutty.video.shot.slowMoMethod")

            if draft.slowMotionMethod == .opticalFlow && !capability.opticalFlowAvailable {
                LuttyRowNote("Optical Flow requires macOS 15.4+ on Apple Silicon; using Frame Blending.", font: LuttyTheme.captionFont)
            }
        }
    }

    private var inlineSpeedRampSection: some View {
        let rampStatus = draft.rampEnabled ? "On" : "Off"
        return DisclosureGroup("Speed Ramp · \(rampStatus)", isExpanded: $draft.rampExpanded) {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
                    rampPresetChip("Ramp In", detail: "Start at 1× and ease smoothly down to 0.25×.") {
                        applyRampPreset(.easeIn())
                    }
                    rampPresetChip("Ramp Out", detail: "Start slow at 0.25× and ramp smoothly back up to 1×.") {
                        applyRampPreset(.easeOut())
                    }
                    rampPresetChip("Dip Slow", detail: "Start at 1×, dip to 0.25× in the middle, then return to 1×.") {
                        applyRampPreset(.pulseSlowMo(dipRate: 0.25))
                    }
                    rampPresetChip("Peak Fast", detail: "Start at 1×, speed up through the middle, then settle back to 1×.") {
                        let peak = min(maxAllowedRate, 2.5)
                        if let ramp = SpeedRamp(points: [
                            SpeedRampPoint(sourceFraction: 0.0, rate: 1.0),
                            SpeedRampPoint(sourceFraction: 0.25, rate: peak),
                            SpeedRampPoint(sourceFraction: 0.75, rate: peak),
                            SpeedRampPoint(sourceFraction: 1.0, rate: 1.0),
                        ]) {
                            applyRampPreset(ramp)
                        }
                    }
                    rampPresetChip("Clear Ramp", detail: "Remove the speed ramp curve and return to constant speed.") {
                        draft.rampEnabled = false
                        draft.logRate = 0
                        workspace.setTimelineSpeedRamp(
                            nil,
                            audioMode: draft.audioMode,
                            slowMotionMethod: draft.slowMotionMethod,
                            retimeOverlays: draft.retimeOverlays
                        )
                    }
                    .disabled(!draft.rampEnabled)
                }

                SpeedRampCurveEditor(points: $draft.rampPoints) {
                    draft.rampEnabled = true
                    commitRamp()
                }
                .frame(height: 124)
                .accessibilityIdentifier("lutty.video.shot.speedRampCurve")
                .optionTooltip(
                    "Speed Ramp Curve",
                    detail: "Click the curve to add up to 6 points. Drag points to shape speed; double-click or right-click an interior point to remove it."
                )
            }
            .padding(.top, 6)
        }
        .font(LuttyTheme.secondaryFont)
        .accessibilityIdentifier("lutty.video.shot.speedRamp")
    }

    private func rampPresetChip(_ title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(LuttyButtonStyle(compact: true))
            .accessibilityLabel("Speed ramp preset: \(title)")
            .optionTooltip(title, detail: detail)
    }

    private var retimeOverlaysToggle: some View {
        let hasTimedText = workspace.hasTimedTextOverlays
        return HStack(spacing: 6) {
            Toggle("Retime text overlays", isOn: $draft.retimeOverlays)
                .font(LuttyTheme.secondaryFont)
                .disabled(!hasTimedText)
                .accessibilityLabel("Retime text overlays")
                .accessibilityIdentifier("lutty.video.shot.retimeOverlays")
            if !hasTimedText {
                Spacer(minLength: 4)
                Text("No timed text")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary.opacity(0.65))
            }
        }
        .optionTooltip(
            "Retime Text Overlays",
            detail: hasTimedText
                ? "Scale and shift timed text overlays so they stay aligned with the retimed shot."
                : "No timed text overlays on this clip to retime."
        )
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

    private static func audioModeTitle(_ mode: SegmentAudioSpeedMode) -> String {
        switch mode {
        case .keepPitch: "Keep Pitch"
        case .varispeed: "Varispeed"
        case .mute: "Silent"
        }
    }

    private static func audioModeTooltip(_ mode: SegmentAudioSpeedMode) -> String {
        switch mode {
        case .keepPitch: "Keeps voices and instruments at their original pitch when speed changes."
        case .varispeed: "Lets pitch rise and fall naturally with speed."
        case .mute: "Silences this shot's audio only."
        }
    }

    private static func slowMotionTitle(_ method: SlowMotionMethod) -> String {
        switch method {
        case .automatic: "Automatic"
        case .nearest: "Nearest"
        case .blend: "Frame Blending"
        case .opticalFlow: "Optical Flow"
        }
    }
}

import LuttyCore
import LuttyTimeline
import SwiftUI

/// The clip timeline's tools, in the transport row above the lanes: cut, add, then the view tools and settings.
///
/// It draws two pieces with a `Spacer` between them, so the row can put the cutting tools beside Play and the view
/// tools at the far end. Labels come from `luttyToolLabels`, which `WorkspaceTray` sets for each width it tries.
@MainActor
struct ClipTimelineTools: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var nleState: NLETimelineViewState
    /// The narrowest row leaves Snap and zoom to the settings menu, which always has them.
    var foldsViewTools = false
    /// The widest row also has room for the tip about trimming.
    var showsTip = false

    var body: some View {
        let _ = BodyCounts.note("ClipTimelineTools")
        // The row draws several of these to find one that fits, so slider and playhead ticks must not redraw it.
        workspace.ignoringSliderTicks { tools }
    }

    private var tools: some View {
        HStack(spacing: LuttyToolMetrics.groupSpacing) {
            cutting
            adding
            if showsTip { TimelineTrimTip() }
            Spacer(minLength: 4)
            if !foldsViewTools {
                NLETimelineViewTools(
                    state: nleState,
                    duration: workspace.duration,
                    frameRate: workspace.effectiveTimelineFPS,
                    canZoom: workspace.canUseNLETimelineControls,
                    canSnap: workspace.canUseNLETimelineControls,
                    anchorTime: { workspace.playhead },
                    toggleSnapping: workspace.toggleTimelineSnapping
                )
            }
            TimelineEditorTrailingControls(workspace: workspace, nleState: nleState, compact: true, showConformChip: false)
        }
    }

    private var cutting: some View {
        let canSplit = workspace.playheadInsideClip
        let deleteTarget = workspace.timelineDeleteTarget
        let freeze = workspace.selectedFreezeFrame
        let canOpenSpeed = workspace.speedTarget != nil || freeze != nil
        return LuttyToolGroup("Cutting") {
            LuttyToolButton(
                "Split",
                title: "Split at Playhead",
                systemImage: "scissors",
                detail: "Add a cut at the current playhead frame.",
                shortcut: .split,
                unavailable: canSplit ? nil : "Move the playhead inside the clip to add a cut.",
                action: workspace.splitTimeline
            )
            .accessibilityIdentifier("lutty.timeline.split")
            .tutorialTarget(.split)

            LuttyToolButton(
                "Delete",
                title: workspace.timelineDeleteTitle,
                systemImage: "trash",
                detail: Self.deleteDetail(for: deleteTarget),
                shortcut: .deleteSection,
                unavailable: deleteTarget == nil
                    ? (workspace.timelineDeleteUnavailableReason ?? "Select something on the timeline first.") : nil,
                action: { workspace.deleteSelectedTimelineItem() }
            )
            .accessibilityIdentifier("lutty.timeline.delete")

            LuttyToolButton(
                freeze == nil ? "Speed" : "Length",
                title: freeze == nil ? "Shot Speed…" : "Freeze Length…",
                systemImage: freeze == nil ? "gauge.with.dots.needle.50percent" : "timer",
                detail: freeze == nil
                    ? "Adjust playback speed or add a speed ramp for the selected shot."
                    : "Adjust how long the selected freeze frame holds.",
                shortcut: .openSegmentSpeed,
                unavailable: canOpenSpeed ? nil : "Select a shot to adjust its speed."
            ) {
                workspace.showingSegmentSpeedPopover = true
            }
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
                LuttyToolButton(
                    "Freeze",
                    title: "Insert Freeze Frame",
                    systemImage: "snowflake",
                    detail: "Hold the current frame at the playhead.",
                    shortcut: .freezeFrame,
                    unavailable: workspace.canInsertFreezeFrame
                        ? nil : (workspace.freezeUnavailableReason ?? "Move the playhead inside a shot to hold its frame."),
                    action: { workspace.insertFreezeFrame() }
                )
                .accessibilityIdentifier("lutty.timeline.freeze")
                .tutorialTarget(.freeze)
            }
        }
    }

    private var adding: some View {
        LuttyToolGroup("Adding") {
            LuttyToolButton(
                "Title",
                title: "Add Title",
                systemImage: "textformat",
                detail: "Add a title at the playhead and type its words on the picture.",
                shortcut: .addTitle,
                unavailable: workspace.selection == nil ? "Open a video or photo to add a title." : nil,
                action: { workspace.addTitle() }
            )
            .accessibilityIdentifier("lutty.timeline.addText")

            PlayheadScope {
                LuttyToolButton(
                    "Moment",
                    title: "Add Moment",
                    systemImage: "sparkles",
                    detail: "Mark a moment at the current playhead.",
                    shortcut: .addMoment,
                    rank: .extra,
                    unavailable: workspace.canAddMoment ? nil : "Open a video clip to add a moment.",
                    action: { workspace.addMoment(at: workspace.playhead) }
                )
                .accessibilityIdentifier("lutty.timeline.addMoment")
                .tutorialTarget(.addMoment)
            }
        }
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

/// One tip about cutting, shown beside the tools until the first cut or trim.
@MainActor
struct TimelineTrimTip: View {
    @ObservedObject private var settings = LuttySettings.shared

    static let tipID = "timeline.emptyLaneHint"

    /// Whether the tip still has something to teach on this clip.
    static func applies(to workspace: Workspace) -> Bool {
        !LuttySettings.shared.isTipDismissed(tipID) && workspace.isVideo && workspace.duration > 0
            && !workspace.grade.timeline.hasEdits
    }

    var body: some View {
        if !settings.isTipDismissed(Self.tipID) {
            HStack(spacing: 2) {
                Text("Drag a shot’s ends to trim")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .fixedSize()
                LuttyCloseButton(label: "Dismiss Tip", detail: "Hides this tip for good.") {
                    settings.dismissTip(Self.tipID)
                }
            }
            .padding(.leading, 9)
            .background(LuttyTheme.surface, in: Capsule())
            .accessibilityElement(children: .contain)
        }
    }
}

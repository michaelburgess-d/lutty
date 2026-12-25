import AppKit
import LuttyCore
import LuttyTimeline
import SwiftUI
import LuttyUnify

// MARK: - UnifyTransportBar

/// The reel's transport row, matching the clip's: Play and the time, then the scrubber, or the timeline's tools while
/// the lanes show, then speed, loop and which preview plays.
@MainActor
struct UnifyTransportBar: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    let layout: LuttyCore.PreviewLayout

    var body: some View {
        Group {
            if layout.showsLanes {
                ViewThatFits(in: .horizontal) {
                    row(.all)
                    row(.main)
                    row(.none)
                    row(.none, foldsViewTools: true)
                }
            } else {
                row(.main)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(height: LuttyCore.PreviewLayout.transportHeight)
        .frame(maxWidth: .infinity)
        .background(LuttyTheme.rail)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.unify.transport")
    }

    private func row(_ labels: LuttyToolLabels, foldsViewTools: Bool = false) -> some View {
        let hasPlan = unify.plan != nil && !unify.isStale
        return HStack(spacing: 6) {
            playControl

            UnifyTransportScrubAndTime(
                clock: unify.playbackClock,
                duration: unify.plan?.duration ?? 0,
                showsScrubber: !layout.showsLanes,
                isDisabled: !hasPlan,
                onScrub: { unify.scrub(to: $0) }
            )

            if layout.showsLanes {
                UnifyTimelineTools(workspace: workspace, unify: unify, nleState: workspace.unifyNLETimelineState,
                                   foldsViewTools: foldsViewTools)
            } else {
                LuttyDivider(vertical: true).frame(height: 16)
            }

            UnifySpeedMenu(speed: $unify.playbackRate)
                .luttyDisabled(reason: hasPlan ? nil : "Add something to the reel first.", title: "Preview Speed")

            TrayIconButton(
                title: "Loop",
                systemImage: "repeat",
                detail: unify.loopEnabled
                    ? "The preview starts again when it reaches the end."
                    : "The preview stops when it reaches the end.",
                active: unify.loopEnabled
            ) {
                unify.loopEnabled.toggle()
            }
            .accessibilityValue(unify.loopEnabled ? "On" : "Off")
            .luttyDisabled(reason: hasPlan ? nil : "Add something to the reel first.", title: "Loop")

            previewKind(hasPlan: hasPlan)
        }
        .luttyToolLabels(labels)
    }

    /// Which preview Play shows: the live one, which has an explanation of how it differs from the export, or the
    /// full-quality one while it matches the reel.
    @ViewBuilder
    private func previewKind(hasPlan: Bool) -> some View {
        if unify.isRenderingDraft {
            UnifyDraftRenderProgressPill(clock: unify.playbackClock, onCancel: unify.cancelDraft)
        } else if unify.draftIsCurrent {
            LuttyChip(
                unify.showsDraft ? "Full quality" : "Still",
                icon: unify.showsDraft ? "film" : "photo",
                detail: unify.showsDraft
                    ? "This is what the export will look like. Click for one still frame. Changing the reel goes back to live playback."
                    : "Showing one still frame. Click for the full-quality preview.",
                isSelected: unify.showsDraft
            ) {
                unify.showsDraft.toggle()
            }
        } else {
            UnifyLivePreviewButton(unify: unify, isEnabled: hasPlan)
        }
    }

    private var playControl: some View {
        let playing = unify.playing || unify.playsWhenPlanned
        return TrayIconButton(
            title: playing ? "Pause" : "Play",
            systemImage: playing ? "pause.fill" : "play.fill",
            detail: playing
                ? "Stops here. Play carries on from the same place."
                : unify.draftIsCurrent
                    ? "Plays the full-quality preview."
                    : "Plays the reel from your shots at half size. Your export is full size.",
            shortcut: .playPause,
            size: LuttyTheme.playButtonSize,
            action: unify.togglePlayback
        )
        .luttyDisabled(reason: playUnavailable, title: "Play")
        .accessibilityIdentifier("lutty.unify.play")
        .tutorialTarget(.reelDraft)
    }

    private var playUnavailable: String? {
        if unify.canTogglePlayback { return nil }
        if unify.statusError != nil { return "Fix the problem under the preview first." }
        return "Add something to the reel first."
    }
}

/// Says that playback is live, how it can differ from the export, and offers the preview that doesn't.
@MainActor
private struct UnifyLivePreviewButton: View {
    @ObservedObject var unify: UnifyWorkspace
    let isEnabled: Bool

    @StateObject private var popover = PopoverBox()

    @MainActor
    private final class PopoverBox: ObservableObject {
        @Published var isShown = false
    }

    /// Every way live playback can differ from the exported movie. Keep this complete: anything not listed here must
    /// match.
    private static let differences: [(icon: String, text: String)] = [
        ("arrow.down.right.and.arrow.up.left", "The picture is half the export’s size, so it looks softer."),
        ("hare", "If this Mac can’t draw every frame in time, some are left out. The sound isn’t. Lutty tells you while it happens."),
        ("square.stack.3d.down.right", "It isn’t compressed. An export can lose a little fine detail and grain."),
        ("speaker.wave.2", "When you start partway through, noise reduction and the volume limiter take a moment to settle."),
        ("backward", "It only plays forwards. Going backwards steps through still frames."),
    ]

    var body: some View {
        LuttyChip(
            "Live",
            icon: "play.rectangle",
            detail: "Plays straight from your shots. Click to see how that can differ from the export, or to make a full-quality preview.",
            isSelected: popover.isShown
        ) {
            popover.isShown.toggle()
        }
        .luttyDisabled(reason: isEnabled ? nil : "Add something to the reel first.", title: "Live Preview")
        .accessibilityIdentifier("lutty.unify.livePreview")
        .popover(isPresented: $popover.isShown, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Live preview")
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                Text("Cuts, styles, trims, transitions, music and levels are made the same way as your export. These things can differ:")
                    .foregroundStyle(LuttyTheme.secondary)
                ForEach(Self.differences, id: \.text) { difference in
                    Label {
                        Text(difference.text).foregroundStyle(LuttyTheme.primary)
                    } icon: {
                        Image(systemName: difference.icon).foregroundStyle(LuttyTheme.secondary)
                    }
                }
                LuttyDivider()
                Text("A full-quality preview is made exactly like the export. It takes about as long, and changing the reel discards it.")
                    .foregroundStyle(LuttyTheme.secondary)
                Button("Make Full-Quality Preview") {
                    popover.isShown = false
                    unify.renderFullQualityPreview()
                }
                .buttonStyle(LuttyButtonStyle())
                .disabled(!unify.canRender)
                .accessibilityIdentifier("lutty.unify.fullQualityPreview")
            }
            .font(LuttyTheme.secondaryFont)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 320, alignment: .leading)
            .padding(14)
        }
    }
}

/// The reel timeline's tools, in the transport row above the lanes: the selected shot, then the view tools and
/// settings. It follows `ClipTimelineTools`.
@MainActor
struct UnifyTimelineTools: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    @ObservedObject var nleState: NLETimelineViewState
    /// The narrowest row leaves Snap and zoom to the settings menu, which always has them.
    var foldsViewTools = false

    var body: some View {
        HStack(spacing: LuttyToolMetrics.groupSpacing) {
            shot
            Spacer(minLength: 4)
            if !foldsViewTools {
                NLETimelineViewTools(
                    state: nleState,
                    duration: unify.plan?.duration ?? 0,
                    frameRate: Double(unify.plan?.fps ?? unify.options.fps),
                    anchorTime: { unify.playbackClock.inspectTime },
                    toggleSnapping: workspace.toggleTimelineSnapping
                )
            }
            UnifyTimelineSettingsMenu(workspace: workspace, unify: unify, nleState: nleState)
        }
    }

    private var shot: some View {
        let segIndex = unify.inspectedSegment
        let selIndex = segIndex.flatMap { unify.selectionIndex(forSegmentIndex: $0) }
        let kept = segIndex.map { unify.isKept(segmentIndex: $0) } ?? false
        let swapPool = workspace.unifySwapPool
        let swapUnavailable = segIndex.map {
            unify.swapShotUnavailableReason(forSegmentIndex: $0, fallbackPool: swapPool)
        } ?? "Select a shot on the timeline first."
        let ordered = unify.options.order == .given
        let needsShot = "Select a shot on the timeline first."
        let needsOrder = "The reel is ordered by \(unify.options.order == .date ? "date" : "shuffle"). Choose As Selected to move shots yourself."
        return LuttyToolGroup("Selected shot") {
            LuttyToolButton(
                kept ? "Kept" : "Keep",
                title: kept ? "Stop Keeping Shot" : "Keep Shot",
                systemImage: kept ? "pin.fill" : "pin",
                detail: kept
                    ? "Holds this shot’s file, part and place among kept shots when Edit for Me runs again. Click to unpin."
                    : "Hold this shot’s file, part and place among kept shots when Edit for Me runs again.",
                isOn: kept,
                unavailable: selIndex == nil || unify.plan == nil ? needsShot : nil
            ) {
                if let segIndex { unify.toggleKeep(segmentIndex: segIndex) }
            }
            .accessibilityIdentifier("lutty.unify.timeline.keep")

            LuttyToolButton(
                "Swap",
                title: "Swap Shot",
                systemImage: "arrow.triangle.2.circlepath",
                detail: "Replace this shot with the next best Moment or unused file without moving other shots. Press again to cycle.",
                unavailable: swapUnavailable
            ) {
                if let segIndex {
                    unify.swapShot(atSegmentIndex: segIndex, fallbackPool: swapPool)
                }
            }
            .accessibilityIdentifier("lutty.unify.timeline.swap")

            LuttyToolButton(
                "Earlier",
                title: "Move Shot Earlier",
                systemImage: "arrow.left.to.line",
                detail: "Plays the selected shot one place sooner.",
                rank: .extra,
                unavailable: !ordered ? needsOrder : selIndex == nil ? needsShot : selIndex == 0 ? "This shot is already first." : nil
            ) {
                if let segIndex { unify.moveSegment(segIndex, by: -1) }
            }
            .accessibilityIdentifier("lutty.unify.timeline.earlier")

            LuttyToolButton(
                "Later",
                title: "Move Shot Later",
                systemImage: "arrow.right.to.line",
                detail: "Plays the selected shot one place further on.",
                rank: .extra,
                unavailable: !ordered ? needsOrder : selIndex == nil ? needsShot
                    : selIndex == unify.selection.count - 1 ? "This shot is already last." : nil
            ) {
                if let segIndex { unify.moveSegment(segIndex, by: 1) }
            }
            .accessibilityIdentifier("lutty.unify.timeline.later")

            LuttyToolButton(
                "Remove",
                title: "Remove Shot from Reel",
                systemImage: "trash",
                detail: "Takes the selected shot or card out of the reel. The file itself isn’t deleted.",
                shortcut: .deleteSection,
                unavailable: unify.inspectedSegment == nil || unify.plan == nil ? needsShot : nil,
                action: unify.removeSelectedSegment
            )
            .accessibilityIdentifier("lutty.unify.timeline.remove")

            if unify.options.order == .shuffle {
                LuttyToolButton(
                    "Shuffle",
                    title: "Shuffle Again",
                    systemImage: "shuffle",
                    detail: "Picks another random order.",
                    unavailable: unify.selection.count < 2 ? "Add at least two shots first." : nil
                ) {
                    unify.options.seed &+= 1
                }
                .accessibilityIdentifier("lutty.unify.timeline.shuffle")
            }
        }
    }
}

/// Everything about how the reel timeline looks and orders itself, and the idle preview setting.
@MainActor
private struct UnifyTimelineSettingsMenu: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    @ObservedObject var nleState: NLETimelineViewState
    @ObservedObject private var settings = LuttySettings.shared

    init(workspace: Workspace, unify: UnifyWorkspace, nleState: NLETimelineViewState) {
        self.workspace = workspace
        self.unify = unify
        self.nleState = nleState
    }

    var body: some View {
        let empty = (unify.plan?.duration ?? 0) <= 0
        LuttyIconMenu(
            title: "Timeline Settings",
            systemImage: "gearshape",
            detail: "Shot order, snapping, fitting the timeline and getting ready to play."
        ) {
            Picker("Order", selection: $unify.options.order) {
                Text("As Selected").tag(UnifyOptions.Order.given)
                Text("Capture Date").tag(UnifyOptions.Order.date)
                Text("Shuffle").tag(UnifyOptions.Order.shuffle)
            }
            .pickerStyle(.menu)

            Divider()

            Button("Fit Timeline") { nleState.fitToView() }
                .disabled(nleState.isFitted || empty)
            Toggle("Magnetic Snapping", isOn: Binding(
                get: { nleState.snappingEnabled },
                set: { _ in workspace.toggleTimelineSnapping() }
            ))
            .disabled(empty)

            Divider()

            Toggle("Get Reels Ready to Play While Idle", isOn: Binding(
                get: { settings.reelPreviewsWhileIdle },
                set: {
                    settings.reelPreviewsWhileIdle = $0
                    unify.scheduleIdlePreview()
                }
            ))

            if !unify.issues.isEmpty {
                Divider()
                Button("Try Unreadable Files Again") { unify.retry() }
            }
        }
        .accessibilityIdentifier("lutty.unify.timeline.settings")
    }
}

/// Isolated 15 Hz capsule scrubber + clickable `MM:SS.t / MM:SS.t` timecode observing only `UnifyPlaybackClock`.
@MainActor
private struct UnifyTransportScrubAndTime: View {
    let clock: UnifyPlaybackClock
    let duration: Double
    /// Off while the lanes show: their ruler scrubs.
    let showsScrubber: Bool
    let isDisabled: Bool
    let onScrub: @MainActor (Double) -> Void

    @StateObject private var scrub = ScrubBox()

    @MainActor
    private final class ScrubBox: ObservableObject {
        @Published var isScrubbing = false
    }

    var body: some View {
        let time = min(max(0, clock.inspectTime), max(0, duration))
        let fraction = duration > 0 ? min(1, max(0, time / duration)) : 0
        let currentText = LuttyTimeFormat.tenths(time, rounding: .down)
        let totalText = LuttyTimeFormat.tenths(duration, rounding: .down)

        HStack(spacing: 6) {
            if showsScrubber {
            GeometryReader { geometry in
                let width = max(1, geometry.size.width - 8)
                let position = width * fraction
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(LuttyTheme.primary.opacity(0.16))
                        .frame(width: width, height: 3)
                    Capsule()
                        .fill(LuttyTheme.accent)
                        .frame(width: position, height: 3)
                    Circle()
                        .fill(scrub.isScrubbing ? LuttyTheme.accent : LuttyTheme.primary)
                        .frame(width: 7, height: 7)
                        .offset(x: position - 3.5)
                }
                .padding(.leading, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard !isDisabled, duration > 0 else { return }
                            if !scrub.isScrubbing { scrub.isScrubbing = true }
                            let target = min(1, max(0, (value.location.x - 4) / width)) * duration
                            onScrub(target)
                        }
                        .onEnded { value in
                            scrub.isScrubbing = false
                            guard !isDisabled, duration > 0 else { return }
                            let target = min(1, max(0, (value.location.x - 4) / width)) * duration
                            onScrub(target)
                        }
                )
            }
            .frame(minWidth: 44, idealWidth: TimelineControl.comfortableWidth, maxWidth: .infinity)
            .frame(height: 25)
            .opacity(isDisabled ? LuttyTheme.disabledOpacity : 1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Reel playhead")
            .accessibilityValue("\(currentText) of \(totalText)")
            .accessibilityAdjustableAction { direction in
                guard !isDisabled, duration > 0 else { return }
                let increment = max(0.1, duration / 100)
                let next = time + (direction == .increment ? increment : -increment)
                if direction == .increment || direction == .decrement {
                    onScrub(min(duration, max(0, next)))
                }
            }
            .accessibilityAction(named: "Reset Playhead") {
                guard !isDisabled else { return }
                onScrub(0)
            }
            .optionTooltip("Playhead", detail: "Drag or click to move through the reel.")
            }

            Button {
                guard !isDisabled else { return }
                onScrub(0)
            } label: {
                Text("\(currentText) / \(totalText)")
                    .font(LuttyTheme.captionFont.monospaced())
                    .monospacedDigit()
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 3)
                    .frame(minHeight: TrayIconButton.rowSize.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
            .accessibilityLabel("Reel playhead \(currentText) of \(totalText)")
            .accessibilityHint("Click to return to start.")
            .optionTooltip("Timecode", detail: "Where you are in the reel, and how long it is. Click to go back to the start.",
                           action: .goToStart)
        }
    }
}

/// Isolated draft-render progress pill observing only `UnifyPlaybackClock.draftRenderFraction`.
@MainActor
private struct UnifyDraftRenderProgressPill: View {
    let clock: UnifyPlaybackClock
    let onCancel: () -> Void

    var body: some View {
        let fraction = clock.draftRenderFraction ?? 0
        HStack(spacing: 5) {
            ProgressView(value: fraction)
                .frame(width: 56)
                .accessibilityLabel("Rendering the reel preview")
            Text("\(Int((fraction * 100).rounded()))%")
                .font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize()
            TrayIconButton(
                title: "Cancel Preview",
                systemImage: "xmark",
                detail: "Stops making the preview. Your reel isn’t affected.",
                action: onCancel
            )
        }
    }
}

/// Labelled **Preview Speed** menu (`1× ▾`) matching `TransportView`'s `SpeedMenu`.
@MainActor
private struct UnifySpeedMenu: View {
    @Binding var speed: Double
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        let absSpeed = abs(speed)
        let prefix = speed < 0 ? "−" : ""
        let speedText = prefix + absSpeed.formatted(.number.precision(.fractionLength(0...2)))
        let isCustom = abs(speed - 1.0) > 0.01

        Menu {
            ForEach(PlaybackRates.forward, id: \.self) { rate in
                let title = rate.formatted(.number.precision(.fractionLength(0...2))) + "×"
                Button {
                    speed = rate
                } label: {
                    if abs(rate - speed) < 0.01 {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
            Divider()
            Button("Reset to 1×") { speed = 1.0 }
                .disabled(!isCustom)
        } label: {
            HStack(spacing: 3) {
                Text("\(speedText)×")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(isCustom ? LuttyTheme.accent : LuttyTheme.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(isCustom ? LuttyTheme.accent : LuttyTheme.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: TrayIconButton.rowSize.height)
            .background {
                if isCustom {
                    LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.fieldCornerRadius)
                }
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .opacity(isEnabled ? 1 : LuttyTheme.disabledOpacity)
        .accessibilityLabel("Preview Speed")
        .accessibilityValue("\(speedText) times preview")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: speed = PlaybackRates.forwardStep(from: abs(speed), by: 1)
            case .decrement: speed = PlaybackRates.forwardStep(from: abs(speed), by: -1)
            @unknown default: break
            }
        }
        .accessibilityAction(named: "Reset Preview Speed") {
            speed = 1.0
        }
        .optionTooltip("Preview Speed", detail: "How fast the preview plays. The exported reel always plays at normal speed.",
                       action: .slower, also: .faster)
    }
}

// MARK: - UnifyNLETimelineView

/// Synchronised 3-column NLE timeline for Unify mounted inside `WorkspaceTray` when `layout.showsLanes`,
/// matching `WorkspaceTrayTimelineStack` and `CompositeTimeline`:
/// - LHS rail (`58 pt`): the name of each lane, and the mute and soundtrack buttons.
/// - Centre synchronized `ScrollView`: Beat-grid ruler, filmstrip video lane with drag-to-reorder and
///   editable transition bowties, clip audio lane, optional soundtrack music lane, and continuous playhead.
/// - RHS rail (`42 pt`): the tempo cuts follow.
///
/// The tools are in the transport row above (`UnifyTimelineTools`).
@MainActor
struct UnifyNLETimelineView: View {
    static let rulerHeight: CGFloat = 26
    static let videoLaneHeight: CGFloat = 56
    static let audioLaneHeight: CGFloat = 40
    static let musicLaneHeight: CGFloat = 30

    /// Exact lanes height needed by `UnifyNLETimelineView`, shared with `WorkspaceView` so `PreviewLayout`
    /// reserves the exact vertical height and never clips the tray.
    static func measuredLanesHeight(for unify: UnifyWorkspace) -> CGFloat {
        let hasMusic = unify.options.audio.soundtrack != nil
        return rulerHeight + videoLaneHeight + audioLaneHeight + (hasMusic ? musicLaneHeight : 0)
    }

    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    @ObservedObject private var nleState: NLETimelineViewState
    var availableWidth: CGFloat? = nil

    @StateObject private var filmstripLoader = NLEFilmstripLoader()
    @StateObject private var pinchState = NLEPinchGestureState()
    @FocusState private var timelineFocused: Bool

    init(workspace: Workspace, unify: UnifyWorkspace, availableWidth: CGFloat? = nil) {
        self.workspace = workspace
        self.unify = unify
        self.availableWidth = availableWidth
        _nleState = ObservedObject(wrappedValue: workspace.unifyNLETimelineState)
    }

    private struct TrackContext {
        let snapshot: NLETimelineSnapshot
        let interaction: NLETimelineActionHandler
        let snapTargets: [NLESnapTarget]
        let videoItems: [NLEVideoItem]
        let videoJoins: [NLETransitionItem]
        let audioItems: [NLEAudioItem]
        let musicItems: [NLEAudioItem]
        let hasMusicLane: Bool
        let leadingWidth: CGFloat
        let trailingWidth: CGFloat
        let totalHeight: CGFloat
    }

    private func makeTrackContext() -> TrackContext {
        let hasMusic = unify.options.audio.soundtrack != nil
        let totalHeight = Self.measuredLanesHeight(for: unify)
        let leadingWidth = TimelineLaneLayout.leadingWidth(
            hasCuts: false,
            showingConformChip: false,
            availableWidth: availableWidth
        )
        let trailingWidth = TimelineLaneLayout.trailingWidth(
            showingConformChip: false,
            hasCuts: false,
            availableWidth: availableWidth
        )

        let snapshot: NLETimelineSnapshot
        if let prepared = unify.prepared {
            var titles: [URL: String] = [:]
            for key in prepared.keys {
                titles[key.url] = workspace.mediaTitle(key.url)
            }
            snapshot = UnifyNLEAdapter.project(
                UnifyNLEInput(
                    plan: prepared.plan,
                    options: prepared.options,
                    items: prepared.items,
                    sourceURLs: prepared.keys.map(\.url),
                    sourceTitles: titles,
                    soundtrack: prepared.soundtrack,
                    playheadTime: 0,
                    selectedSegmentIndex: unify.inspectedSegment,
                    failedURLs: Set(unify.issues.keys),
                    heightClass: .standard
                )
            )
        } else {
            snapshot = NLETimelineSnapshot(
                totalDuration: 0,
                playheadTime: 0,
                frameRate: Double(unify.options.fps),
                beatGrid: nil,
                lanes: [],
                capabilities: .unifyReel
            )
        }

        let snapTargets = NLETimelineGeometry.snapTargets(from: snapshot, includePlayhead: false)
        let videoLane = snapshot.lane(for: .video)
        let videoItems: [NLEVideoItem] = videoLane?.items.compactMap {
            if case let .video(item) = $0 { return item }
            return nil
        } ?? []
        let videoJoins = videoLane?.joins ?? []
        let audioItems: [NLEAudioItem] = snapshot.lane(for: .audio)?.items.compactMap {
            if case let .audio(item) = $0 { return item }
            return nil
        } ?? []
        let musicItems: [NLEAudioItem] = snapshot.lane(for: .music)?.items.compactMap {
            if case let .audio(item) = $0 { return item }
            return nil
        } ?? []

        let interaction = makeInteraction()
        return TrackContext(
            snapshot: snapshot,
            interaction: interaction,
            snapTargets: snapTargets,
            videoItems: videoItems,
            videoJoins: videoJoins,
            audioItems: audioItems,
            musicItems: musicItems,
            hasMusicLane: hasMusic,
            leadingWidth: leadingWidth,
            trailingWidth: trailingWidth,
            totalHeight: totalHeight
        )
    }

    private func makeInteraction() -> NLETimelineActionHandler {
        NLETimelineActionHandler(
            onSelectItem: { [weak unify, weak nleState] id in
                Task { @MainActor in
                    nleState?.selectedTransitionID = nil
                    guard let unify, let id, let segIndex = UnifyNLEAdapter.segmentIndex(fromItemID: id) else { return }
                    unify.inspect(segment: segIndex)
                }
            },
            onDeleteItem: { [weak unify] id in
                Task { @MainActor in
                    guard let unify, let segIndex = UnifyNLEAdapter.segmentIndex(fromItemID: id) else { return }
                    if unify.selectionIndex(forSegmentIndex: segIndex) != nil {
                        unify.removeShot(atSegmentIndex: segIndex)
                    } else if let plan = unify.plan, plan.segments.indices.contains(segIndex) {
                        switch plan.segments[segIndex].kind {
                        case .title: unify.options.title = nil
                        case .end: unify.options.endCard = nil
                        case .photo, .clip: break
                        }
                    }
                }
            },
            onSelectTransition: { [weak workspace, weak nleState] id in
                Task { @MainActor in
                    nleState?.selectedTransitionID = id
                    if id != nil {
                        workspace?.openInspectorSection("unify.transitions")
                    }
                }
            },
            onSelectEffectBadge: { [weak workspace, weak unify] itemID, badge, _ in
                Task { @MainActor in
                    if let segIndex = UnifyNLEAdapter.segmentIndex(fromItemID: itemID) {
                        unify?.inspect(segment: segIndex)
                    }
                    workspace?.openInspectorSection(badge.targetInspectorSection)
                }
            },
            onScrub: { [weak unify] time, _ in
                Task { @MainActor in
                    unify?.scrub(to: time)
                }
            },
            onTrimEdge: { [weak unify] id, edge, delta in
                Task { @MainActor in
                    guard let unify, let segIndex = UnifyNLEAdapter.segmentIndex(fromItemID: id) else { return }
                    unify.trimSegmentEdge(segmentIndex: segIndex, isLeading: edge == .leading, delta: delta)
                }
            },
            onResizeTransition: { [weak unify] _, duration in
                Task { @MainActor in
                    unify?.resizeTransition(seconds: duration)
                }
            },
            onReorderItem: { [weak unify] fromIndex, toIndex in
                Task { @MainActor in
                    unify?.reorderSegment(fromIndex: fromIndex, toIndex: toIndex)
                }
            }
        )
    }

    var body: some View {
        let ctx = makeTrackContext()

        HStack(alignment: .top, spacing: TimelineLaneLayout.columnSpacing) {
            leadingTrackColumn(ctx: ctx)

            GeometryReader { proxy in
                timelineTracksCanvas(ctx: ctx, viewportWidth: max(1, proxy.size.width))
            }
            .frame(height: ctx.totalHeight)

            trailingTrackColumn(ctx: ctx)
        }
        .font(LuttyTheme.secondaryFont)
        .controlSize(.small)
        .padding(.horizontal, TimelineLaneLayout.inset)
        .frame(height: ctx.totalHeight, alignment: .top)
        .background(LuttyTheme.rail)
        .overlay(alignment: .top) {
            LuttyDivider()
        }
        .luttyFocusRing(timelineFocused, cornerRadius: LuttyTheme.badgeCornerRadius)
        .focusable()
        .focusEffectDisabled()
        .focused($timelineFocused)
        .onKeyPress(.escape) {
            if nleState.selectedTransitionID != nil {
                nleState.selectedTransitionID = nil
                return .handled
            }
            if timelineFocused {
                timelineFocused = false
                return .handled
            }
            return .ignored
        }
        .onChange(of: unify.selection) { _, _ in
            nleState.activeSnapGuide = nil
            nleState.drag.cancel()
            nleState.selectedTransitionID = nil
            nleState.highlightedItemID = nil
        }
        .onChange(of: unify.options.audio.soundtrack != nil) { _, _ in
            // Re-measure PreviewLayout in WorkspaceView when the conditional Music lane mounts/unmounts.
            workspace.objectWillChange.send()
        }
        .onDisappear {
            filmstripLoader.cancelAll()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.unify.timeline")
        .tutorialTarget(.reelReorder)
    }

    // MARK: - 1. LHS Rail (58 pt)

    private func leadingTrackColumn(ctx: TrackContext) -> some View {
        let upperHeight = Self.rulerHeight + Self.videoLaneHeight
        let isMuted = !unify.keepsClipAudio

        return VStack(alignment: .center, spacing: 0) {
            VStack(alignment: .center, spacing: 0) {
                Color.clear.frame(height: Self.rulerHeight)
                // The lane speaks its own name, so VoiceOver skips this.
                Text("Shots")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, minHeight: Self.videoLaneHeight, maxHeight: Self.videoLaneHeight)
            }
            .accessibilityHidden(true)
            .frame(width: ctx.leadingWidth, height: upperHeight, alignment: .top)

            LuttyDivider().frame(width: 28)

            LuttyRailCell(
                title: isMuted ? "Unmute File Audio" : "Mute File Audio",
                detail: isMuted
                    ? "File audio is muted. Click to restore original sound from video files."
                    : "Mute original audio from video files in the reel.",
                active: isMuted
            ) {
                unify.toggleClipAudioMute()
            } label: {
                Image(systemName: isMuted ? "speaker.slash" : "speaker.wave.2")
                    .font(LuttyTheme.captionFont.weight(.medium))
            }
            .frame(width: ctx.leadingWidth, height: max(0, Self.audioLaneHeight - 1), alignment: .center)

            if ctx.hasMusicLane {
                LuttyDivider().frame(width: 28)

                LuttyRailCell(
                    title: "Soundtrack Settings",
                    detail: "Open Audio in the inspector to adjust soundtrack volume, ducking, Beat Sync and fade-out.",
                    active: unify.plan?.beatSynced == true
                ) {
                    workspace.openInspectorSection("unify.audio")
                } label: {
                    Image(systemName: "music.note")
                        .font(LuttyTheme.captionFont.weight(.medium))
                }
                .frame(width: ctx.leadingWidth, height: max(0, Self.musicLaneHeight - 1), alignment: .center)
            }
        }
        .frame(width: ctx.leadingWidth, height: ctx.totalHeight, alignment: .top)
        .clipped()
    }

    // MARK: - 2. Centre Synchronised Tracks Canvas

    private func timelineTracksCanvas(ctx: TrackContext, viewportWidth: CGFloat) -> some View {
        let totalDuration = ctx.snapshot.totalDuration
        let effectiveDuration = max(totalDuration, 1.0)
        let pps = nleState.effectivePixelsPerSecond(
            duration: effectiveDuration,
            viewportWidth: viewportWidth,
            frameRate: ctx.snapshot.frameRate
        )
        let contentWidth = nleState.contentWidth(
            duration: effectiveDuration,
            viewportWidth: viewportWidth,
            frameRate: ctx.snapshot.frameRate
        )

        return ScrollView(.horizontal, showsIndicators: !nleState.isFitted) {
            ZStack(alignment: .topLeading) {
                NLEHorizontalScrollBridge(
                    state: nleState,
                    pendingScrollOffset: nleState.pendingScrollOffset
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                VStack(spacing: 0) {
                    UnifyNLERulerTrack(
                        clock: unify.playbackClock,
                        duration: effectiveDuration,
                        frameRate: ctx.snapshot.frameRate,
                        pixelsPerSecond: pps,
                        contentWidth: contentWidth,
                        viewportWidth: viewportWidth,
                        height: Self.rulerHeight,
                        beatGrid: ctx.snapshot.beatGrid,
                        snapTargets: ctx.snapTargets,
                        snappingEnabled: nleState.snappingEnabled && ctx.snapshot.capabilities.canSnap,
                        canScrub: totalDuration > 0 && !unify.isStale,
                        state: nleState,
                        onScrub: { time, _ in
                            unify.scrub(to: time)
                        }
                    )

                    if totalDuration > 0, !ctx.videoItems.isEmpty {
                        NLEVideoLaneView(
                            items: ctx.videoItems,
                            joins: ctx.videoJoins,
                            duration: totalDuration,
                            pixelsPerSecond: pps,
                            contentWidth: contentWidth,
                            viewportWidth: viewportWidth,
                            height: Self.videoLaneHeight,
                            capabilities: ctx.snapshot.capabilities,
                            compact: false,
                            snapTargets: ctx.snapTargets,
                            snappingEnabled: nleState.snappingEnabled && ctx.snapshot.capabilities.canSnap,
                            // Photos and cards keep their lengths in tenths of a second.
                            nudgeSeconds: 0.1,
                            state: nleState,
                            filmstripLoader: filmstripLoader,
                            interaction: ctx.interaction,
                            itemAccessibilityLabel: { item in
                                videoItemAccessibilityLabel(item)
                            },
                            onBodySingleClick: { laneX in
                                timelineFocused = true
                                nleState.selectedTransitionID = nil
                                let t = NLETimelineGeometry.time(forX: laneX, pixelsPerSecond: pps, duration: totalDuration)
                                unify.scrub(to: t)
                            },
                            onBodyDoubleClickItem: { item in
                                timelineFocused = true
                                if let segIdx = UnifyNLEAdapter.segmentIndex(fromItemID: item.id) {
                                    unify.inspect(segment: segIdx)
                                }
                                nleState.zoomToRange(
                                    item.timeRange,
                                    duration: totalDuration,
                                    viewportWidth: viewportWidth,
                                    frameRate: ctx.snapshot.frameRate
                                )
                            },
                            itemNativeMenu: { item in
                                shotNativeMenu(for: item)
                            },
                            emptyLaneNativeMenu: {
                                emptyLaneNativeMenu()
                            },
                            coverageOverlay: { EmptyView() },
                            suggestedCutsOverlay: { EmptyView() }
                        )
                        .opacity(unify.isStale ? 0.5 : 1)
                    } else {
                        emptyVideoLanePlaceholder(width: contentWidth)
                    }

                    NLEAudioLaneView(
                        items: ctx.audioItems,
                        duration: effectiveDuration,
                        pixelsPerSecond: pps,
                        contentWidth: contentWidth,
                        viewportWidth: viewportWidth,
                        height: Self.audioLaneHeight,
                        snapTargets: ctx.snapTargets,
                        snappingEnabled: nleState.snappingEnabled && ctx.snapshot.capabilities.canSnap,
                        canScrub: totalDuration > 0 && !unify.isStale,
                        compact: true,
                        canToggleBypass: false,
                        showsSourceTag: false,
                        laneNativeMenu: { clipAudioNativeMenu() },
                        state: nleState,
                        interaction: ctx.interaction
                    )

                    if ctx.hasMusicLane {
                        NLEAudioLaneView(
                            items: ctx.musicItems,
                            duration: effectiveDuration,
                            pixelsPerSecond: pps,
                            contentWidth: contentWidth,
                            viewportWidth: viewportWidth,
                            height: Self.musicLaneHeight,
                            snapTargets: ctx.snapTargets,
                            snappingEnabled: nleState.snappingEnabled && ctx.snapshot.capabilities.canSnap,
                            canScrub: totalDuration > 0 && !unify.isStale,
                            compact: false,
                            canToggleBypass: false,
                            showsSourceTag: false,
                            laneNativeMenu: { musicLaneNativeMenu() },
                            state: nleState,
                            interaction: ctx.interaction
                        )
                    }
                }

                if totalDuration > 0 {
                    UnifyNLEPlayheadOverlay(
                        clock: unify.playbackClock,
                        nleState: nleState,
                        duration: totalDuration,
                        pixelsPerSecond: pps,
                        contentWidth: contentWidth,
                        viewportWidth: viewportWidth,
                        frameRate: ctx.snapshot.frameRate,
                        height: ctx.totalHeight
                    )
                }
            }
            .frame(width: contentWidth, height: ctx.totalHeight, alignment: .topLeading)
        }
        .gesture(pinchZoomGesture(ctx: ctx, viewportWidth: viewportWidth))
        .onAppear {
            if abs(nleState.lastViewportWidth - viewportWidth) > 0.5 {
                nleState.lastViewportWidth = viewportWidth
            }
        }
        .onChange(of: viewportWidth) { _, nextWidth in
            if abs(nleState.lastViewportWidth - nextWidth) > 0.5 {
                nleState.lastViewportWidth = nextWidth
            }
        }
    }

    private func emptyVideoLanePlaceholder(width: CGFloat) -> some View {
        let message: String = if unify.isUpdating {
            "Building reel timeline…"
        } else if unify.selection.isEmpty {
            "Click media in the strip below to add shots to the reel"
        } else {
            "No playable shots in the reel"
        }
        return ZStack {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(LuttyTheme.canvas.opacity(0.6))
            HStack(spacing: 6) {
                if unify.isUpdating {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "film.stack")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                }
                Text(message)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
        }
        .frame(width: width, height: Self.videoLaneHeight)
    }

    private func pinchZoomGesture(ctx: TrackContext, viewportWidth: CGFloat) -> some Gesture {
        MagnificationGesture()
            .onChanged { value in
                let duration = ctx.snapshot.totalDuration
                guard ctx.snapshot.capabilities.canZoom, duration > 0 else { return }
                if pinchState.basePPS == nil {
                    pinchState.basePPS = nleState.effectivePixelsPerSecond(
                        duration: duration,
                        viewportWidth: viewportWidth,
                        frameRate: ctx.snapshot.frameRate
                    )
                }
                if let base = pinchState.basePPS {
                    nleState.setZoom(
                        scaleFactor: Double(value),
                        basePPS: base,
                        duration: duration,
                        viewportWidth: viewportWidth,
                        frameRate: ctx.snapshot.frameRate,
                        anchorTime: nleState.hoveredTime ?? unify.playbackClock.inspectTime
                    )
                }
            }
            .onEnded { _ in
                pinchState.basePPS = nil
            }
    }

    // MARK: - 3. RHS Rail (42 pt)

    private func trailingTrackColumn(ctx: TrackContext) -> some View {
        VStack(alignment: .center, spacing: 0) {
            Color.clear
                .frame(width: ctx.trailingWidth, height: Self.rulerHeight)
                .accessibilityHidden(true)

            Color.clear
                .frame(width: ctx.trailingWidth, height: Self.videoLaneHeight)
                .accessibilityHidden(true)

            if let tempo = unify.plan?.tempo, unify.plan?.beatSynced == true {
                Text("\(Int(tempo.rounded()))")
                    .font(LuttyTheme.microFont.weight(.semibold).monospacedDigit())
                    .foregroundStyle(LuttyTheme.accent)
                    .frame(width: ctx.trailingWidth, height: Self.audioLaneHeight, alignment: .center)
                    .optionTooltip("Beats per Minute", detail: "Cuts land on the beats of the soundtrack.")
                    .accessibilityLabel(String(format: "%.0f beats per minute", tempo))
            } else {
                Color.clear
                    .frame(width: ctx.trailingWidth, height: Self.audioLaneHeight)
                    .accessibilityHidden(true)
            }

            if ctx.hasMusicLane {
                Color.clear
                    .frame(width: ctx.trailingWidth, height: Self.musicLaneHeight)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: ctx.trailingWidth, alignment: .center)
        .clipped()
    }

    // MARK: - Context Menus & Accessibility

    private func videoItemAccessibilityLabel(_ item: NLEVideoItem) -> String {
        let start = NLETimelineView.formatDurationShort(item.timeRange.start)
        let dur = NLETimelineView.formatDurationShort(item.timeRange.duration)
        var parts: [String]
        if let shot = item.shotIndex {
            parts = ["Shot \(shot)", item.title, "starts at \(start)", "lasts \(dur)"]
        } else {
            parts = [item.title, "starts at \(start)", "lasts \(dur)"]
        }
        if let segIndex = UnifyNLEAdapter.segmentIndex(fromItemID: item.id) {
            if unify.isKept(segmentIndex: segIndex) {
                parts.append("kept")
            }
            if let reason = unify.reason(forSegmentIndex: segIndex), !reason.isEmpty {
                parts.append(reason)
            }
        }
        return parts.joined(separator: ", ")
    }

    private func shotNativeMenu(for item: NLEVideoItem) -> NSMenu? {
        guard let segIndex = UnifyNLEAdapter.segmentIndex(fromItemID: item.id) else { return nil }
        let menu = LuttyNativeMenu.menu(title: item.title)

        if let url = unify.sourceURL(forSegmentIndex: segIndex) {
            let canReorder = unify.options.order == .given
            let selIndex = unify.selectionIndex(forSegmentIndex: segIndex)
            let isFirst = selIndex == 0
            let isLast = selIndex == unify.selection.count - 1
            let isKept = unify.isKept(segmentIndex: segIndex)

            LuttyNativeMenu.addSectionHeader(
                to: menu,
                title: item.shotIndex.map { "Shot \($0) · \(item.title)" } ?? item.title
            )
            if let reason = unify.reason(forSegmentIndex: segIndex), !reason.isEmpty {
                LuttyNativeMenu.addSectionHeader(to: menu, title: reason)
            }
            LuttyNativeMenu.addItem(
                to: menu,
                title: isKept ? "Stop Keeping Shot" : "Keep Shot",
                symbol: isKept ? "pin.slash" : "pin",
                checked: isKept
            ) {
                unify.toggleKeep(segmentIndex: segIndex)
            }
            let swapPool = workspace.unifySwapPool
            let swapUnavailable = unify.swapShotUnavailableReason(forSegmentIndex: segIndex, fallbackPool: swapPool)
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Swap Shot",
                symbol: "arrow.triangle.2.circlepath",
                enabled: swapUnavailable == nil,
                toolTip: swapUnavailable ?? "Replace this shot with the next best Moment or unused file."
            ) {
                unify.swapShot(atSegmentIndex: segIndex, fallbackPool: swapPool)
            }
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Duplicate Shot",
                symbol: "plus.square.on.square",
                enabled: !unify.isUpdating,
                toolTip: unify.isUpdating
                    ? "Wait for the reel to finish updating."
                    : "Add this recording again right after this shot, starting with its next best Moment or the part after it."
            ) {
                unify.duplicateShot(atSegmentIndex: segIndex)
            }
            LuttyNativeMenu.addSeparator(to: menu)
            LuttyNativeMenu.addItem(to: menu, title: "Move to Start", enabled: canReorder && !isFirst) {
                unify.moveSegment(segIndex, by: -unify.selection.count)
            }
            LuttyNativeMenu.addItem(to: menu, title: "Move Earlier", enabled: canReorder && !isFirst) {
                unify.moveSegment(segIndex, by: -1)
            }
            LuttyNativeMenu.addItem(to: menu, title: "Move Later", enabled: canReorder && !isLast) {
                unify.moveSegment(segIndex, by: 1)
            }
            LuttyNativeMenu.addItem(to: menu, title: "Move to End", enabled: canReorder && !isLast) {
                unify.moveSegmentToEnd(segIndex)
            }
            if !canReorder {
                LuttyNativeMenu.addItem(to: menu, title: "Set Order to As Selected") {
                    unify.options.order = .given
                }
            }
            LuttyNativeMenu.addSeparator(to: menu)
            if unify.issues[url] != nil {
                LuttyNativeMenu.addItem(to: menu, title: "Retry Reading File") {
                    unify.retry(url)
                }
            }
            LuttyNativeMenu.addItem(to: menu, title: "Remove from Reel", symbol: "trash") {
                unify.removeShot(atSegmentIndex: segIndex)
            }
            return menu
        }

        // Title or End card context menu
        if let plan = unify.plan, plan.segments.indices.contains(segIndex) {
            let kind = plan.segments[segIndex].kind
            let cardName = kind == .title ? "Title Card" : "End Card"
            LuttyNativeMenu.addSectionHeader(to: menu, title: "\(cardName) · \(item.title)")
            LuttyNativeMenu.addItem(to: menu, title: "Edit \(cardName)…", symbol: "textformat") {
                workspace.openInspectorSection("unify.cards")
            }
            LuttyNativeMenu.addSeparator(to: menu)
            LuttyNativeMenu.addItem(to: menu, title: "Remove \(cardName)", symbol: "trash") {
                if kind == .title {
                    unify.options.title = nil
                } else if kind == .end {
                    unify.options.endCard = nil
                }
            }
            return menu
        }

        return nil
    }

    private func emptyLaneNativeMenu() -> NSMenu {
        let menu = LuttyNativeMenu.menu(title: "Reel Timeline")
        LuttyNativeMenu.addItem(to: menu, title: "Fit Timeline to View", enabled: !nleState.isFitted) {
            nleState.fitToView()
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: nleState.snappingEnabled ? "Disable Magnetic Snapping" : "Enable Magnetic Snapping"
        ) {
            workspace.toggleTimelineSnapping()
        }
        return menu
    }

    private func clipAudioNativeMenu() -> NSMenu {
        let menu = LuttyNativeMenu.menu(title: "File Audio")
        let muted = !unify.keepsClipAudio
        LuttyNativeMenu.addItem(
            to: menu,
            title: muted ? "Keep File Audio" : "Mute File Audio",
            symbol: muted ? "speaker.wave.2" : "speaker.slash"
        ) {
            unify.toggleClipAudioMute()
        }
        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(to: menu, title: "Open Audio Settings…", symbol: "waveform") {
            workspace.openInspectorSection("unify.audio")
        }
        return menu
    }

    private func musicLaneNativeMenu() -> NSMenu {
        let menu = LuttyNativeMenu.menu(title: "Soundtrack")
        LuttyNativeMenu.addItem(
            to: menu,
            title: unify.options.audio.duck ? "Disable Music Ducking" : "Lower Music Under File Sound"
        ) {
            unify.options.audio.duck.toggle()
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: unify.options.recipe.beatSync ? "Turn Off Beat Sync" : "Turn On Beat Sync"
        ) {
            unify.options.beatSync = !unify.options.recipe.beatSync
        }
        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(to: menu, title: "Open Audio Settings…", symbol: "music.note") {
            workspace.openInspectorSection("unify.audio")
        }
        LuttyNativeMenu.addItem(to: menu, title: "Remove Soundtrack", symbol: "trash") {
            unify.options.audio.soundtrack = nil
        }
        return menu
    }
}

/// Isolates 15 Hz `UnifyPlaybackClock.inspectTime` observation to the ruler track.
@MainActor
private struct UnifyNLERulerTrack: View {
    let clock: UnifyPlaybackClock
    let duration: Double
    let frameRate: Double
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let viewportWidth: CGFloat
    let height: CGFloat
    let beatGrid: [Double]?
    let snapTargets: [NLESnapTarget]
    let snappingEnabled: Bool
    let canScrub: Bool
    @ObservedObject var state: NLETimelineViewState
    let onScrub: (Double, NLEScrubPhase) -> Void

    var body: some View {
        NLETimelineRuler(
            duration: duration,
            frameRate: frameRate,
            playheadTime: clock.inspectTime,
            pixelsPerSecond: pixelsPerSecond,
            contentWidth: contentWidth,
            viewportWidth: viewportWidth,
            height: height,
            beatGrid: beatGrid,
            snapTargets: snapTargets,
            snappingEnabled: snappingEnabled,
            canScrub: canScrub,
            compact: true,
            state: state,
            onScrub: onScrub
        )
    }
}

/// Isolates 15 Hz `UnifyPlaybackClock.inspectTime` observation to the continuous playhead & snap guide overlay.
@MainActor
private struct UnifyNLEPlayheadOverlay: View {
    let clock: UnifyPlaybackClock
    @ObservedObject var nleState: NLETimelineViewState
    let duration: Double
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let viewportWidth: CGFloat
    let frameRate: Double
    let height: CGFloat

    var body: some View {
        NLEPlayheadOverlay(
            playheadTime: clock.inspectTime,
            duration: duration,
            pixelsPerSecond: pixelsPerSecond,
            contentWidth: contentWidth,
            height: height,
            snapGuide: nleState.activeSnapGuide
        )
        .onChange(of: clock.inspectTime) { _, nextTime in
            nleState.followPlayheadIfNeeded(
                playhead: nextTime,
                duration: duration,
                viewportWidth: viewportWidth,
                frameRate: frameRate
            )
        }
    }
}

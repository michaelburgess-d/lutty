import AppKit
import LuttyCore
import LuttyTimeline
import SwiftUI
import LuttyUnify

// MARK: - UnifyTransportBar

/// Unified 34 pt transport bar for Unify matching `TransportView` pixel-for-pixel:
/// Play/Pause (or inline draft render progress), custom capsule progress/scrubber that demotes when
/// NLE lanes are shown, clickable `MM:SS.t / MM:SS.t` timecode, Preview Speed menu, Loop toggle,
/// and Frame / Draft switch.
@MainActor
struct UnifyTransportBar: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    let layout: LuttyCore.PreviewLayout

    var body: some View {
        let duration = unify.plan?.duration ?? 0
        let hasPlan = unify.plan != nil && !unify.isStale

        HStack(spacing: 6) {
            playControl

            UnifyTransportScrubAndTime(
                clock: unify.playbackClock,
                duration: duration,
                isDemoted: layout.showsLanes,
                isDisabled: !hasPlan,
                onScrub: { unify.scrub(to: $0) }
            )

            LuttyDivider(vertical: true).frame(height: 16)

            UnifySpeedMenu(speed: $unify.playbackRate)
                .disabled(!hasPlan)

            TrayIconButton(
                title: unify.loopEnabled ? "Disable Loop" : "Loop Playback",
                systemImage: "repeat",
                detail: unify.loopEnabled
                    ? "Looping draft playback is on. Click to stop at the end of the reel."
                    : "Loop draft playback continuously from the start when it reaches the end.",
                active: unify.loopEnabled
            ) {
                unify.loopEnabled.toggle()
            }
            .disabled(!hasPlan)

            if unify.draftIsCurrent {
                LuttyChip(
                    unify.showsDraft ? "Draft" : "Frame",
                    icon: unify.showsDraft ? "film" : "photo",
                    detail: unify.showsDraft
                        ? "Showing rendered draft playback. Click to inspect single storyboard frames."
                        : "Showing single-frame preview. Click to switch to the rendered draft movie.",
                    isSelected: unify.showsDraft
                ) {
                    unify.showsDraft.toggle()
                }
            }

            if case let .failed(message) = unify.draft {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.warning)
                    .help(message)
                    .accessibilityLabel("Draft error: \(message)")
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

    @ViewBuilder
    private var playControl: some View {
        if case let .rendering(fallbackFraction) = unify.draft {
            UnifyDraftRenderProgressPill(
                clock: unify.playbackClock,
                fallbackFraction: fallbackFraction,
                onCancel: unify.cancelDraft
            )
            .tutorialTarget(.reelDraft)
        } else {
            let playing = unify.showsDraft && unify.playing
            TrayIconButton(
                title: playing ? "Pause" : "Play",
                systemImage: playing ? "pause.fill" : "play.fill",
                detail: playing
                    ? "Pause draft playback."
                    : (unify.draftIsCurrent
                       ? "Play the rendered draft preview."
                       : "Render a half-size draft preview and start playing automatically."),
                shortcut: .playPause,
                size: LuttyTheme.playButtonSize,
                action: unify.togglePlayback
            )
            .disabled(!unify.canTogglePlayback)
            .tutorialTarget(.reelDraft)
        }
    }
}

/// Isolated 15 Hz capsule scrubber + clickable `MM:SS.t / MM:SS.t` timecode observing only `UnifyPlaybackClock`.
@MainActor
private struct UnifyTransportScrubAndTime: View {
    let clock: UnifyPlaybackClock
    let duration: Double
    let isDemoted: Bool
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
                    if !isDemoted {
                        Circle()
                            .fill(scrub.isScrubbing ? LuttyTheme.accent : LuttyTheme.primary)
                            .frame(width: 7, height: 7)
                            .offset(x: position - 3.5)
                    }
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
            .accessibilityLabel(isDemoted ? "Reel playback progress" : "Reel playhead")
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
            .optionTooltip(
                isDemoted ? "Playback Progress" : "Playhead",
                detail: isDemoted
                    ? "Shows reel playback position. Click to jump coarsely; use the timeline ruler below for precise scrubbing."
                    : "Drag or click to scrub the reel."
            )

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
            .optionTooltip("Timecode", detail: "Current reel time and total length. Click to return to start.")
        }
    }
}

/// Isolated draft-render progress pill observing only `UnifyPlaybackClock.draftRenderFraction`.
@MainActor
private struct UnifyDraftRenderProgressPill: View {
    let clock: UnifyPlaybackClock
    let fallbackFraction: Double
    let onCancel: () -> Void

    var body: some View {
        let fraction = clock.draftRenderFraction ?? fallbackFraction
        HStack(spacing: 5) {
            ProgressView(value: fraction)
                .frame(width: 56)
                .accessibilityLabel("Rendering draft preview")
            Text("\(Int((fraction * 100).rounded()))%")
                .font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize()
            TrayIconButton(
                title: "Cancel Draft",
                systemImage: "xmark",
                detail: "Stop rendering the draft preview.",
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
        .optionTooltip("Preview Speed", detail: "How fast the Unify draft preview plays. Never affects the exported reel.")
    }
}

// MARK: - UnifyNLETimelineView

/// Synchronised 3-column NLE timeline for Unify mounted inside `WorkspaceTray` when `layout.showsLanes`,
/// matching `WorkspaceTrayTimelineStack` and `CompositeTimeline`:
/// - LHS rail (`58 pt`): Zoom −/+ controls, shot move/remove/shuffle actions, and File Audio mute toggle.
/// - Centre synchronized `ScrollView`: Beat-grid ruler, filmstrip video lane with drag-to-reorder and
///   editable transition bowties, clip audio lane, optional soundtrack music lane, and continuous playhead.
/// - RHS rail (`42 pt`): Timeline configuration menu (`Fit Timeline to View`, `Magnetic Snapping`,
///   `Order`, `Show Frame Preview`, `Retry Failed Files`).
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
                    if let url = unify.sourceURL(forSegmentIndex: segIndex) {
                        unify.remove(url)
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
        .overlay {
            if timelineFocused {
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                    .strokeBorder(LuttyTheme.accent.opacity(0.65), lineWidth: 1.5)
                    .padding(.horizontal, 2)
                    .allowsHitTesting(false)
            }
        }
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
            nleState.activeTrimTooltip = nil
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
    }

    // MARK: - 1. LHS Rail (58 pt)

    private func leadingTrackColumn(ctx: TrackContext) -> some View {
        let upperHeight = Self.rulerHeight + Self.videoLaneHeight
        let selectedURL = unify.inspectedShotURL
        let canReorder = unify.options.order == .given
        let selectedSelectionIndex = selectedURL.flatMap { unify.selection.firstIndex(of: $0) }
        let canMoveEarlier = canReorder && (selectedSelectionIndex ?? 0) > 0
        let canMoveLater = canReorder && selectedSelectionIndex.map { $0 < unify.selection.count - 1 } == true
        let canRemoveSelected = unify.inspectedSegment != nil && unify.plan != nil
        let isMuted = !unify.keepsClipAudio

        return VStack(alignment: .center, spacing: 0) {
            VStack(alignment: .center, spacing: 0) {
                NLEZoomToolbarControls(
                    state: nleState,
                    duration: ctx.snapshot.totalDuration,
                    frameRate: ctx.snapshot.frameRate,
                    canZoom: ctx.snapshot.capabilities.canZoom && ctx.snapshot.totalDuration > 0,
                    canSnap: ctx.snapshot.capabilities.canSnap && ctx.snapshot.totalDuration > 0,
                    compact: true,
                    verticalGrid: true,
                    anchorTimeProvider: { unify.playbackClock.inspectTime }
                )

                LuttyDivider()
                    .frame(width: 28)
                    .padding(.vertical, 3)

                if canReorder {
                    HStack(spacing: 2) {
                        LuttyRailCell(
                            title: "Move Shot Earlier",
                            detail: "Move the selected shot one position earlier in the reel."
                        ) {
                            if let url = selectedURL { unify.move(url, by: -1) }
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(LuttyTheme.captionFont.weight(.semibold))
                        }
                        .disabled(!canMoveEarlier)

                        LuttyRailCell(
                            title: "Move Shot Later",
                            detail: "Move the selected shot one position later in the reel."
                        ) {
                            if let url = selectedURL { unify.move(url, by: 1) }
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(LuttyTheme.captionFont.weight(.semibold))
                        }
                        .disabled(!canMoveLater)
                    }
                    .frame(width: 54, height: 24)

                    HStack(spacing: 2) {
                        LuttyRailCell(
                            title: "Remove Selected Shot",
                            detail: "Remove the selected shot or card from the reel (⌫). Files on disk are not deleted.",
                            isDestructive: true
                        ) {
                            unify.removeSelectedSegment()
                        } label: {
                            Image(systemName: "trash")
                                .font(LuttyTheme.captionFont.weight(.medium))
                        }
                        .disabled(!canRemoveSelected)

                        LuttyRailCell(
                            title: "Fit Timeline to View",
                            detail: "Fit the full reel timeline into view."
                        ) {
                            nleState.fitToView()
                        } label: {
                            Image(systemName: "arrow.left.and.right.square")
                                .font(LuttyTheme.captionFont.weight(.medium))
                        }
                        .disabled(nleState.isFitted || ctx.snapshot.totalDuration <= 0)
                    }
                    .frame(width: 54, height: 24)
                } else {
                    HStack(spacing: 2) {
                        if unify.options.order == .shuffle {
                            LuttyRailCell(
                                title: "Shuffle Again",
                                detail: "Pick a new random play order for the shots in the reel."
                            ) {
                                unify.options.seed &+= 1
                            } label: {
                                Image(systemName: "shuffle")
                                    .font(LuttyTheme.captionFont.weight(.medium))
                            }
                            .disabled(unify.selection.count < 2)
                        } else {
                            LuttyRailCell(
                                title: "Switch to Custom Order",
                                detail: "Switch Order to As Selected so you can drag shots into any order."
                            ) {
                                unify.options.order = .given
                            } label: {
                                Image(systemName: "arrow.up.arrow.down")
                                    .font(LuttyTheme.captionFont.weight(.medium))
                            }
                        }

                        LuttyRailCell(
                            title: "Remove Selected Shot",
                            detail: "Remove the selected shot or card from the reel (⌫). Files on disk are not deleted.",
                            isDestructive: true
                        ) {
                            unify.removeSelectedSegment()
                        } label: {
                            Image(systemName: "trash")
                                .font(LuttyTheme.captionFont.weight(.medium))
                        }
                        .disabled(!canRemoveSelected)
                    }
                    .frame(width: 54, height: 24)
                }

                Spacer(minLength: 0)
            }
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

    // MARK: - 3. RHS Rail (42 pt) — Timeline Config Popup

    private func trailingTrackColumn(ctx: TrackContext) -> some View {
        let warnings = unify.plan?.warnings ?? []
        return VStack(alignment: .center, spacing: 0) {
            Color.clear
                .frame(width: ctx.trailingWidth, height: Self.rulerHeight)
                .accessibilityHidden(true)

            LuttyIconMenu(
                title: "Timeline Settings",
                systemImage: "gearshape",
                detail: "Fit timeline, toggle magnetic snapping, change shot order or retry failed files."
            ) {
                Button("Fit Timeline to View") {
                    nleState.fitToView()
                }
                .disabled(nleState.isFitted || ctx.snapshot.totalDuration <= 0)

                Button {
                    nleState.toggleSnapping()
                } label: {
                    if nleState.snappingEnabled {
                        Label("Magnetic Snapping", systemImage: "checkmark")
                    } else {
                        Text("Magnetic Snapping")
                    }
                }
                .disabled(ctx.snapshot.totalDuration <= 0)

                Divider()

                Menu("Order") {
                    orderMenuItem(.given, title: "As Selected")
                    orderMenuItem(.date, title: "Capture Date")
                    orderMenuItem(.shuffle, title: "Shuffle")
                    Divider()
                    Button("Shuffle Again") {
                        unify.options.order = .shuffle
                        unify.options.seed &+= 1
                    }
                }

                if unify.draftIsCurrent {
                    Divider()
                    Button {
                        unify.showsDraft.toggle()
                    } label: {
                        if !unify.showsDraft {
                            Label("Show Frame Preview", systemImage: "checkmark")
                        } else {
                            Text("Show Frame Preview")
                        }
                    }
                }

                if !unify.issues.isEmpty {
                    Divider()
                    Button("Retry Failed Files") {
                        unify.retry()
                    }
                }

                if !warnings.isEmpty {
                    Divider()
                    Section("Warnings (\(warnings.count))") {
                        ForEach(warnings, id: \.self) { warning in
                            Text(warning)
                        }
                    }
                }
            }
            .frame(width: ctx.trailingWidth, height: Self.videoLaneHeight, alignment: .center)

            if let tempo = unify.plan?.tempo, unify.plan?.beatSynced == true {
                Text("\(Int(tempo.rounded()))")
                    .font(LuttyTheme.microFont.weight(.semibold).monospacedDigit())
                    .foregroundStyle(LuttyTheme.accent)
                    .frame(width: ctx.trailingWidth, height: Self.audioLaneHeight, alignment: .center)
                    .help(String(format: "Cuts synced to beats at %.0f BPM.", tempo))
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

    private func orderMenuItem(_ order: UnifyOptions.Order, title: String) -> some View {
        Button {
            unify.options.order = order
        } label: {
            if unify.options.order == order {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    // MARK: - Context Menus & Accessibility

    private func videoItemAccessibilityLabel(_ item: NLEVideoItem) -> String {
        let start = NLETimelineView.formatDurationShort(item.timeRange.start)
        let dur = NLETimelineView.formatDurationShort(item.timeRange.duration)
        if let shot = item.shotIndex {
            return "Shot \(shot), \(item.title), starts at \(start), lasts \(dur)"
        }
        return "\(item.title), starts at \(start), lasts \(dur)"
    }

    private func shotNativeMenu(for item: NLEVideoItem) -> NSMenu? {
        guard let segIndex = UnifyNLEAdapter.segmentIndex(fromItemID: item.id) else { return nil }
        let menu = LuttyNativeMenu.menu(title: item.title)

        if let url = unify.sourceURL(forSegmentIndex: segIndex) {
            let canReorder = unify.options.order == .given
            let isFirst = unify.selection.first == url
            let isLast = unify.selection.last == url

            LuttyNativeMenu.addSectionHeader(
                to: menu,
                title: item.shotIndex.map { "Shot \($0) · \(item.title)" } ?? item.title
            )
            LuttyNativeMenu.addItem(to: menu, title: "Move to Start", enabled: canReorder && !isFirst) {
                unify.move(url, by: -unify.selection.count)
            }
            LuttyNativeMenu.addItem(to: menu, title: "Move Earlier", enabled: canReorder && !isFirst) {
                unify.move(url, by: -1)
            }
            LuttyNativeMenu.addItem(to: menu, title: "Move Later", enabled: canReorder && !isLast) {
                unify.move(url, by: 1)
            }
            LuttyNativeMenu.addItem(to: menu, title: "Move to End", enabled: canReorder && !isLast) {
                unify.move(url, before: nil)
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
                unify.remove(url)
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
            nleState.toggleSnapping()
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

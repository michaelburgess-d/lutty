import LuttyCore
import LuttyTimeline
import SwiftUI

/// Represents an adjacent clip-to-clip cut boundary on the active video timeline (`Plan 110`).
struct TimelineCutJoin: Identifiable, Equatable {
    let index: Int
    let outgoing: TimelineSegment
    let incoming: TimelineSegment
    let hasAdjacentLeft: Bool
    let hasAdjacentRight: Bool

    var id: UUID { incoming.sectionID }
    var incomingSectionID: UUID { incoming.sectionID }
    var joinTime: Double { incoming.start }

    /// Finds every adjacent clip-to-clip cut boundary in `segments`.
    static func adjacentCutJoins(
        in segments: [TimelineSegment],
        transitions: [TimelineTransition]
    ) -> [TimelineCutJoin] {
        guard segments.count >= 2 else { return [] }
        let activeIDs = Set(transitions.filter(\.isActive).map(\.incomingSectionID))
        var pairs: [(outgoingIndex: Int, incomingIndex: Int)] = []
        for incomingIndex in 1..<segments.count {
            let outgoing = segments[incomingIndex - 1]
            let incoming = segments[incomingIndex]
            guard outgoing.kind == .clip, incoming.kind == .clip,
                  abs(incoming.start - outgoing.end) < 1e-4 else { continue }
            pairs.append((incomingIndex - 1, incomingIndex))
        }
        let activeIncomingIndices = Set(pairs.compactMap { pair in
            activeIDs.contains(segments[pair.incomingIndex].sectionID) ? pair.incomingIndex : nil
        })
        return pairs.enumerated().map { offset, pair in
            TimelineCutJoin(
                index: offset + 1,
                outgoing: segments[pair.outgoingIndex],
                incoming: segments[pair.incomingIndex],
                hasAdjacentLeft: activeIncomingIndices.contains(pair.outgoingIndex),
                hasAdjacentRight: activeIncomingIndices.contains(pair.incomingIndex + 1)
            )
        }
    }

    static func formattedSplitOffset(_ offset: Double) -> String {
        if abs(offset) <= TimelineTransition.activeSplitThreshold {
            return "Synced (0.0 s)"
        }
        if offset < 0 {
            return String(format: "J -%.1f s", locale: Locale(identifier: "en_US_POSIX"), abs(offset))
        }
        return String(format: "L +%.1f s", locale: Locale(identifier: "en_US_POSIX"), offset)
    }
}

/// Cut-boundary visual transition, audio crossfade, and J/L cut split inspector (`Plan 110`).
/// With no cut selected, it acts on the cut nearest the playhead.
@MainActor
struct TransitionInspectorView: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        // Only this view follows the playhead, so playing doesn't rebuild the controls until the nearest cut changes.
        TransitionInspectorControls(
            workspace: workspace,
            cutID: workspace.selectedTransitionSectionID ?? Self.nearestCutID(in: workspace)
        )
    }

    static func nearestCutID(in workspace: Workspace) -> UUID? {
        let joins = TimelineCutJoin.adjacentCutJoins(in: workspace.timelineSegments, transitions: [])
        return TimelineEditNavigation.nearestCut(to: workspace.playhead,
                                                 in: joins.map { ($0.incomingSectionID, $0.joinTime) })
    }
}

@MainActor
private struct TransitionInspectorControls: View {
    @ObservedObject var workspace: Workspace
    let cutID: UUID?

    private static let audioCrossfadeRange: ClosedRange<Double> = 0.0...TimelineTransition.maxEffectiveAudioCrossfade

    var body: some View {
        let joins = TimelineCutJoin.adjacentCutJoins(
            in: workspace.timelineSegments,
            transitions: workspace.grade.timeline.transitions
        )
        let activeJoin = joins.first { $0.incomingSectionID == cutID } ?? joins.first

        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            if joins.isEmpty {
                LuttyRowNote("\(ShortcutAction.split.named("Split the clip at the playhead")). Then you can dissolve between the two shots, or let one shot’s sound run into the next.")
            } else if let join = activeJoin {
                let activeTransition = workspace.grade.timeline.transition(forIncomingSectionID: join.incomingSectionID)
                let resolvedSpan: ResolvedTransitionSpan? = activeTransition.map { transition in
                    ResolvedTransitionSpan.resolve(
                        transition: transition,
                        outgoing: join.outgoing,
                        incoming: join.incoming,
                        sourceDuration: workspace.sourceDuration,
                        hasAdjacentLeft: join.hasAdjacentLeft,
                        hasAdjacentRight: join.hasAdjacentRight
                    )
                }

                if joins.count >= 2 {
                    let joinChoices = joins.map { item in
                        LuttyChoice(
                            item.incomingSectionID,
                            "Cut \(item.index) (\(MomentsLaneFormat.timecode(item.joinTime)))"
                        )
                    }
                    LuttyPicker(
                        "Cut boundary",
                        selection: Binding(
                            get: { join.incomingSectionID },
                            set: { nextID in
                                workspace.selectedTransitionSectionID = nextID
                            }
                        ),
                        choices: joinChoices,
                        accessibilityTitle: "Cut boundary"
                    )
                    .accessibilityIdentifier("lutty.video.transitions.boundaryPicker")
                }

                HStack(spacing: LuttyTheme.rowSpacing) {
                    Text("Cut \(join.index) · \(MomentsLaneFormat.timecode(join.joinTime))")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 4)
                    LuttyIconButton(
                        title: "Play Across Cut",
                        systemImage: "play.fill",
                        detail: "Seek 1.5 seconds before Cut \(join.index) and play across the transition and audio split.",
                        showsTitle: true
                    ) {
                        playAcrossCut(join)
                    }
                    .accessibilityLabel("Play across Cut \(join.index)")
                    .accessibilityIdentifier("lutty.video.transitions.playAcrossCut")
                }

                styleGrid(for: join, activeTransition: activeTransition)

                if let current = activeTransition, current.duration > 0 {
                    activeTransitionControls(
                        current: current,
                        resolved: resolvedSpan
                    )
                }

                LuttyDivider()

                jlAudioSplitControls(
                    join: join,
                    activeTransition: activeTransition,
                    resolved: resolvedSpan
                )
            }
        }
        .onChange(of: activeJoin?.incomingSectionID, initial: true) { _, sectionID in
            workspace.nleTimelineState.highlightedTransitionID = sectionID.flatMap { id in
                workspace.timelineJoinID(forIncomingSectionID: id)
            }
        }
        .onDisappear { workspace.nleTimelineState.highlightedTransitionID = nil }
    }

    // MARK: - Style Grid

    private func styleGrid(for join: TimelineCutJoin, activeTransition: TimelineTransition?) -> some View {
        let activeKind: TimelineTransitionKind? = activeTransition.flatMap { $0.duration > 0 ? $0.kind : nil }
        let columns = Array(repeating: GridItem(.flexible(), spacing: 5), count: 2)

        return VStack(alignment: .leading, spacing: 5) {
            LuttyGroupLabel("Style", detail: activeKind?.displayName ?? "Cut")
            LazyVGrid(columns: columns, spacing: 5) {
                transitionStyleTile(
                    title: "Cut",
                    symbol: "scissors",
                    selected: activeKind == nil,
                    tooltipDetail: "Hard cut with no visual transition. Keeps any J/L audio split."
                ) {
                    applyHardCut(for: join, existing: activeTransition)
                }
                .accessibilityIdentifier("lutty.video.transitions.style.cut")

                ForEach(TimelineTransitionKind.allCases, id: \.self) { kind in
                    transitionStyleTile(
                        title: kind.displayName,
                        symbol: Self.symbol(for: kind),
                        selected: activeKind == kind,
                        tooltipDetail: Self.tooltipDetail(for: kind)
                    ) {
                        applyTransitionKind(kind, for: join, existing: activeTransition)
                    }
                    .accessibilityIdentifier("lutty.video.transitions.style.\(kind.rawValue)")
                    .tutorialTarget(.addTransition(kind))
                }
            }
        }
    }

    private func transitionStyleTile(
        title: String,
        symbol: String,
        selected: Bool,
        tooltipDetail: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                Text(title)
                    .font(LuttyTheme.captionFont.weight(selected ? .semibold : .medium))
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: LuttyTheme.segmentMinHeight)
            .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(title, detail: tooltipDetail)
    }

    // MARK: - Active Visual Transition Controls

    @ViewBuilder
    private func activeTransitionControls(
        current: TimelineTransition,
        resolved: ResolvedTransitionSpan?
    ) -> some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttySlider(
                title: "Duration",
                value: Binding(
                    get: { current.duration },
                    set: { nextDuration in
                        var updated = current
                        updated.duration = nextDuration
                        workspace.setTimelineTransition(updated, control: "duration")
                    }
                ),
                range: TimelineTransition.durationRange,
                step: 0.05,
                readout: String(format: "%.2f s", locale: Locale(identifier: "en_US_POSIX"), current.duration),
                resetTo: TimelineTransition.defaultDuration,
                accessibilityTitle: "Transition duration",
                defaultLabel: "0.40 s",
                onEditingChanged: workspace.sliderEditing
            )
            .accessibilityIdentifier("lutty.video.transitions.duration")
            .tutorialTarget(.transitionDuration)
            .optionTooltip(
                "Transition Duration",
                detail: "Length of the visual blend across the cut. Automatically clamped if source handles are shorter."
            )

            if let resolved, resolved.effectiveDuration < current.duration - 0.01 {
                LuttyRowNote(
                    String(
                        format: "Clamped to %.2f s due to available clip handles.",
                        locale: Locale(identifier: "en_US_POSIX"),
                        resolved.effectiveDuration
                    ),
                    font: LuttyTheme.captionFont
                )
                .accessibilityIdentifier("lutty.video.transitions.handleWarning")
            }

            if current.kind.supportsDirection {
                LuttySegments(
                    title: "Direction",
                    selection: Binding(
                        get: { current.direction },
                        set: { nextDirection in
                            var updated = current
                            updated.direction = nextDirection
                            workspace.setTimelineTransition(updated)
                        }
                    ),
                    choices: TransitionDirection.allCases.map { LuttyChoice($0, $0.displayName) },
                    showsTitle: true,
                    detail: { direction in
                        "Sweep the \(current.kind.displayName.lowercased()) \(direction.displayName.lowercased())."
                    }
                )
                .accessibilityIdentifier("lutty.video.transitions.direction")
            }

            if current.kind.supportsFeather {
                LuttySlider(
                    title: "Feather",
                    value: Binding(
                        get: { current.feather },
                        set: { nextFeather in
                            var updated = current
                            updated.feather = nextFeather
                            workspace.setTimelineTransition(updated, control: "feather")
                        }
                    ),
                    range: TimelineTransition.featherRange,
                    step: 0.05,
                    readout: current.feather.formatted(.percent.precision(.fractionLength(0))),
                    resetTo: TimelineTransition.defaultFeather,
                    accessibilityTitle: "Wipe edge feather",
                    defaultLabel: "15%",
                    onEditingChanged: workspace.sliderEditing
                )
                .accessibilityIdentifier("lutty.video.transitions.feather")
                .optionTooltip("Wipe Feather", detail: "Softens the moving boundary edge between the outgoing and incoming shots.")
            }

            let effectiveAudioXfade = current.audioCrossfadeDuration ?? min(Self.audioCrossfadeRange.upperBound, current.duration)
            LuttySlider(
                title: "Audio Crossfade",
                value: Binding(
                    get: { min(Self.audioCrossfadeRange.upperBound, max(Self.audioCrossfadeRange.lowerBound, effectiveAudioXfade)) },
                    set: { nextCrossfade in
                        var updated = current
                        updated.audioCrossfadeDuration = nextCrossfade
                        workspace.setTimelineTransition(updated, control: "audioCrossfade")
                    }
                ),
                range: Self.audioCrossfadeRange,
                step: 0.05,
                readout: String(format: "%.2f s", locale: Locale(identifier: "en_US_POSIX"), effectiveAudioXfade),
                resetTo: min(Self.audioCrossfadeRange.upperBound, current.duration),
                accessibilityTitle: "Audio crossfade duration",
                defaultLabel: String(format: "%.2f s", locale: Locale(identifier: "en_US_POSIX"),
                                         min(Self.audioCrossfadeRange.upperBound, current.duration)),
                onEditingChanged: workspace.sliderEditing
            )
            .accessibilityIdentifier("lutty.video.transitions.audioCrossfade")
            .optionTooltip(
                "Audio Crossfade",
                detail: "Equal-power audio fade across the cut join. Defaults to matching the visual transition length."
            )

            if let resolved,
               effectiveAudioXfade > 0,
               resolved.effectiveAudioCrossfade < effectiveAudioXfade - 0.01 {
                LuttyRowNote(
                    String(
                        format: "Audio crossfade shortened to %.2f s due to available clip handles.",
                        locale: Locale(identifier: "en_US_POSIX"),
                        resolved.effectiveAudioCrossfade
                    ),
                    font: LuttyTheme.captionFont
                )
                .accessibilityIdentifier("lutty.video.transitions.audioCrossfadeWarning")
            }
        }
    }

    // MARK: - J / L Cut Audio Split

    private func jlAudioSplitControls(
        join: TimelineCutJoin,
        activeTransition: TimelineTransition?,
        resolved: ResolvedTransitionSpan?
    ) -> some View {
        let splitOffset = activeTransition?.audioSplitOffset ?? 0.0
        let readout = TimelineCutJoin.formattedSplitOffset(splitOffset)

        return VStack(alignment: .leading, spacing: 5) {
            LuttyGroupLabel("J / L Cut Audio Split", detail: readout)
            LuttySlider(
                title: "Audio Split",
                value: Binding(
                    get: { splitOffset },
                    set: { nextOffset in
                        workspace.setTimelineAudioSplitOffset(
                            nextOffset, forIncomingSectionID: join.incomingSectionID, continuous: true
                        )
                    }
                ),
                range: TimelineTransition.audioSplitOffsetRange,
                step: 0.1,
                readout: readout,
                resetTo: 0,
                accessibilityTitle: "Audio J or L cut split offset",
                defaultLabel: "Synced (0.0 s)",
                onEditingChanged: workspace.sliderEditing
            )
            .accessibilityIdentifier("lutty.video.transitions.audioSplit")
            .optionTooltip(
                "J / L Cut Audio Split",
                detail: "Negative values create a J-Cut (incoming audio enters early); positive values create an L-Cut (outgoing audio trails past the cut). Works on hard cuts too."
            )

            if let resolved,
               abs(splitOffset) > TimelineTransition.activeSplitThreshold,
               abs(resolved.effectiveAudioSplitOffset) < abs(splitOffset) - 0.05 {
                LuttyRowNote(
                    "Audio split clamped to \(TimelineCutJoin.formattedSplitOffset(resolved.effectiveAudioSplitOffset)) due to available clip handles.",
                    font: LuttyTheme.captionFont
                )
            }
        }
    }

    // MARK: - Actions & Helpers

    private func applyHardCut(for join: TimelineCutJoin, existing: TimelineTransition?) {
        guard let existing else { return }
        if abs(existing.audioSplitOffset) > TimelineTransition.activeSplitThreshold, existing.duration > 0 {
            var audioOnly = existing
            audioOnly.duration = 0
            workspace.setTimelineTransition(audioOnly)
        } else {
            workspace.clearTimelineTransition(forIncomingSectionID: join.incomingSectionID)
        }
    }

    private func applyTransitionKind(
        _ kind: TimelineTransitionKind,
        for join: TimelineCutJoin,
        existing: TimelineTransition?
    ) {
        var updated = existing ?? TimelineTransition(incomingSectionID: join.incomingSectionID, kind: kind)
        updated.kind = kind
        if updated.duration <= 0 {
            updated.duration = TimelineTransition.defaultDuration
        }
        workspace.setTimelineTransition(updated)
    }

    private func playAcrossCut(_ join: TimelineCutJoin) {
        if workspace.playing {
            workspace.stopTransport()
        }
        let target = max(0, min(workspace.duration, join.joinTime - 1.5))
        workspace.playhead = target
        workspace.seek(to: target, precise: true)
        workspace.togglePlayback()
    }

    private static func symbol(for kind: TimelineTransitionKind) -> String {
        switch kind {
        case .dissolve: "rectangle.on.rectangle"
        case .dipBlack: "moon.fill"
        case .dipWhite: "sun.max.fill"
        case .slide: "arrow.right.square"
        case .wipe: "rectangle.lefthalf.inset.filled"
        case .whipBlur: "wind"
        case .zoomCut: "plus.magnifyingglass"
        case .flash: "bolt.fill"
        case .filmBurn: "flame.fill"
        }
    }

    private static func tooltipDetail(for kind: TimelineTransitionKind) -> String {
        switch kind {
        case .dissolve: "Linear-light cross dissolve blending outgoing and incoming frames smoothly."
        case .dipBlack: "Fade out to black, then fade in the incoming shot."
        case .dipWhite: "Fade out to white, then fade in the incoming shot."
        case .slide: "Push the outgoing shot off screen as the incoming shot slides in."
        case .wipe: "Reveal the incoming shot across a directional moving edge."
        case .whipBlur: "Fast directional whip pan with motion blur across the cut."
        case .zoomCut: "Punch-in zoom transition into the incoming shot."
        case .flash: "Brief bright highlight bloom across the cut."
        case .filmBurn: "Warm amber halation light leak sweep across the cut."
        }
    }
}

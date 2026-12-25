import LuttyCore
import LuttyTimeline
import SwiftUI

/// Combined contextual header mounted above disclosures in `AudioPanel` (`Plan 113`).
/// Renders zero visible chrome when editing an idle single clip outside Reel/Composite projects.
@MainActor
struct AudioContextHeader: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let showsScope = AudioContextScopeCard.isRelevant(for: workspace)
        let showsShotOrJoin = AudioShotAndJoinCard.isRelevant(for: workspace)

        if showsScope || showsShotOrJoin {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                if showsScope {
                    AudioContextScopeCard(workspace: workspace)
                }
                if showsShotOrJoin {
                    AudioShotAndJoinCard(workspace: workspace)
                }
            }
            .padding(.bottom, 4)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.audio.contextHeader")
        }
    }
}

/// Shows the active clip's audio scope and offers a 1-click return bridge to Reel Mix or Composite Mix (`Plan 113`).
@MainActor
struct AudioContextScopeCard: View {
    @ObservedObject var workspace: Workspace

    static func isRelevant(for workspace: Workspace) -> Bool {
        guard workspace.selection != nil else { return false }
        let kind = workspace.activeProject?.kind
        return kind == .reel || kind == .composite
    }

    var body: some View {
        if let selection = workspace.selection,
           let kind = workspace.activeProject?.kind,
           kind == .reel || kind == .composite {
            let clipTitle = workspace.mediaTitle(selection)
            let returnTitle = kind == .reel ? "Reel Mix →" : "Composite Mix →"
            let returnTooltip = kind == .reel
                ? "Return to Reel › Audio for soundtrack, beat sync, and music ducking."
                : "Return to Composite › Audio for multi-source voice mix, music ducking, and fades."

            HStack(spacing: LuttyTheme.rowSpacing) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Current Clip")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                    Text(clipTitle)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 6)
                Button(returnTitle) {
                    if kind == .reel {
                        workspace.openUnifyTab()
                        LuttySectionRegistry.open("unify.audio")
                    } else {
                        workspace.openCompositeTab()
                        LuttySectionRegistry.open("record.composite.audio")
                    }
                }
                .buttonStyle(LuttyLinkButtonStyle())
                .accessibilityLabel(kind == .reel ? "Return to Reel Mix" : "Return to Composite Mix")
                .accessibilityIdentifier("lutty.audio.scopeReturn")
                .optionTooltip(returnTitle, detail: returnTooltip)
            }
            .padding(LuttyTheme.rowSpacing)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.audio.scopeCard")
        }
    }
}

/// Contextual card in `Video › Audio` surfacing each shot's Audio choice and cut-join Audio Crossfade + J/L Cut Offset (`Plan 113`).
@MainActor
struct AudioShotAndJoinCard: View {
    @ObservedObject var workspace: Workspace

    private static let audioCrossfadeRange: ClosedRange<Double> = 0.0...TimelineTransition.maxEffectiveAudioCrossfade

    static func selectedCutJoin(in workspace: Workspace) -> TimelineCutJoin? {
        guard workspace.isVideo, workspace.selection != nil,
              let selectedID = workspace.selectedTransitionSectionID else { return nil }
        let joins = TimelineCutJoin.adjacentCutJoins(
            in: workspace.timelineSegments,
            transitions: workspace.grade.timeline.transitions
        )
        return joins.first(where: { $0.incomingSectionID == selectedID })
    }

    static func isRelevant(for workspace: Workspace) -> Bool {
        guard workspace.isVideo, workspace.selection != nil else { return false }
        return selectedShot(in: workspace) != nil || selectedCutJoin(in: workspace) != nil
    }

    /// The shot chosen on the timeline. A clip's only shot doesn't count here until it is clicked.
    private static func selectedShot(in workspace: Workspace) -> TimelineSegment? {
        workspace.selectedTimelineSegment == nil ? nil : workspace.speedTarget
    }

    var body: some View {
        let shot = Self.selectedShot(in: workspace)
        let cutJoin = Self.selectedCutJoin(in: workspace)

        if shot != nil || cutJoin != nil {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                HStack(spacing: 6) {
                    LuttyGroupLabel("Timeline Audio")
                    Spacer(minLength: 4)
                    Button("Edit Cut in Video →") {
                        workspace.page = .video
                        if let cutJoin {
                            workspace.selectedTransitionSectionID = cutJoin.incomingSectionID
                            workspace.videoEditDrillTarget = .transition(cutJoin.incomingSectionID)
                            LuttySectionRegistry.open("video.transitions")
                        } else if let shot {
                            workspace.videoEditDrillTarget = .shot(shot.id)
                            LuttySectionRegistry.open("video.shot")
                        }
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .lineLimit(1)
                    .fixedSize()
                    .accessibilityLabel("Edit cut in Video Edit")
                    .accessibilityIdentifier("lutty.audio.editCutInVideo")
                    .optionTooltip("Edit Cut in Video › Edit", detail: "Open Video › Edit for full visual transitions, speed ramps, and shot controls.")
                }

                if let shot {
                    shotAudioControls(shot)
                }

                if shot != nil && cutJoin != nil {
                    LuttyDivider()
                }

                if let cutJoin {
                    cutJoinAudioControls(cutJoin)
                }
            }
            .padding(LuttyTheme.rowSpacing)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.audio.shotAndJoinCard")
        }
    }

    private func shotAudioControls(_ segment: TimelineSegment) -> some View {
        let shotName = SingleClipShotNaming.shotTitle(for: segment, in: workspace.timelineSegments)
        return VStack(alignment: .leading, spacing: 5) {
            LuttyValueRow("Selected Shot", value: shotName)
            LuttySegments(
                title: "Audio",
                selection: Binding(
                    get: { segment.audioMode },
                    set: { nextMode in
                        if let ramp = segment.ramp {
                            workspace.setTimelineSpeedRamp(
                                ramp,
                                audioMode: nextMode,
                                slowMotionMethod: segment.slowMotionMethod,
                                segmentID: segment.id
                            )
                        } else if let rate = segment.rationalRate ?? RationalRate(numerator: 1, denominator: 1) {
                            workspace.setTimelineSpeed(
                                rate: rate,
                                audioMode: nextMode,
                                slowMotionMethod: segment.slowMotionMethod,
                                segmentID: segment.id
                            )
                        }
                    }
                ),
                choices: SegmentAudioSpeedMode.allCases.map { LuttyChoice($0, $0.title) },
                showsTitle: true,
                detail: { $0.detail }
            )
            .disabled(!workspace.hasAudioTrack)
            .opacity(workspace.hasAudioTrack ? 1 : LuttyTheme.disabledOpacity)
            .accessibilityIdentifier("lutty.audio.shotAudioMode")
            ShotVolumeControl(workspace: workspace, segment: segment, showsLevelDialogue: false)
        }
    }

    private func cutJoinAudioControls(_ join: TimelineCutJoin) -> some View {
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
        let splitOffset = activeTransition?.audioSplitOffset ?? 0.0
        let splitReadout = TimelineCutJoin.formattedSplitOffset(splitOffset)

        return VStack(alignment: .leading, spacing: 6) {
            LuttyValueRow("Selected Cut", value: "Cut \(join.index) · \(MomentsLaneFormat.timecode(join.joinTime))")

            if let current = activeTransition, current.isActive {
                let effectiveAudioXfade = current.audioCrossfadeDuration
                    ?? min(Self.audioCrossfadeRange.upperBound, current.duration)
                LuttySlider(
                    title: "Audio Crossfade",
                    value: Binding(
                        get: {
                            min(Self.audioCrossfadeRange.upperBound, max(Self.audioCrossfadeRange.lowerBound, effectiveAudioXfade))
                        },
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
                    accessibilityTitle: "Cut audio crossfade duration",
                    defaultLabel: String(format: "%.2f s", locale: Locale(identifier: "en_US_POSIX"),
                                         min(Self.audioCrossfadeRange.upperBound, current.duration)),
                    onEditingChanged: workspace.sliderEditing
                )
                .accessibilityIdentifier("lutty.audio.joinCrossfade")
                .optionTooltip("Audio Crossfade", detail: "Equal-power audio fade across this cut join.")

                if let resolvedSpan,
                   effectiveAudioXfade > 0,
                   resolvedSpan.effectiveAudioCrossfade < effectiveAudioXfade - 0.01 {
                    LuttyRowNote(
                        String(
                            format: "Audio crossfade shortened to %.2f s due to available clip handles.",
                            locale: Locale(identifier: "en_US_POSIX"),
                            resolvedSpan.effectiveAudioCrossfade
                        ),
                        font: LuttyTheme.captionFont
                    )
                    .accessibilityIdentifier("lutty.audio.joinCrossfadeWarning")
                }
            }

            LuttySlider(
                title: "J / L Cut Offset",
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
                readout: splitReadout,
                resetTo: 0,
                accessibilityTitle: "Audio J or L cut split offset",
                defaultLabel: "Synced (0.0 s)",
                onEditingChanged: workspace.sliderEditing
            )
            .accessibilityIdentifier("lutty.audio.joinSplitOffset")
            .optionTooltip(
                "J / L Cut Offset",
                detail: "Negative values bring incoming audio in early (J-Cut); positive values let outgoing audio trail past the cut (L-Cut)."
            )

            if let resolvedSpan,
               abs(splitOffset) > TimelineTransition.activeSplitThreshold,
               abs(resolvedSpan.effectiveAudioSplitOffset) < abs(splitOffset) - 0.05 {
                LuttyRowNote(
                    "Audio split clamped to \(TimelineCutJoin.formattedSplitOffset(resolvedSpan.effectiveAudioSplitOffset)) due to available clip handles.",
                    font: LuttyTheme.captionFont
                )
                .accessibilityIdentifier("lutty.audio.joinSplitOffsetWarning")
            }
        }
    }
}

/// Shared music ducking & fade controls with consistent en-GB vocabulary across Reel (`UnifyPanel`) and Composite (`CompositePanel`) (`Plan 113`).
@MainActor
struct AudioDuckingAndFadesGroup: View {
    enum DuckingControl {
        case toggle(isOn: Binding<Bool>, tooltipDetail: String)
        case decibels(value: Binding<Double>, range: ClosedRange<Double>, resetTo: Double, tooltipDetail: String)
    }

    struct FadeControl {
        let value: Binding<Double>
        let range: ClosedRange<Double>
        let resetTo: Double
        let tooltipDetail: String
    }

    let title: String?
    let ducking: DuckingControl
    var fadeIn: FadeControl? = nil
    var fadeOut: FadeControl? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if let title {
                LuttyGroupLabel(title)
            }

            switch ducking {
            case let .toggle(isOn, tooltipDetail):
                Toggle("Music Ducking", isOn: isOn)
                    .font(LuttyTheme.secondaryFont)
                    .accessibilityLabel("Music Ducking")
                    .optionTooltip("Music Ducking", detail: tooltipDetail)

            case let .decibels(value, range, resetTo, tooltipDetail):
                LuttySlider(
                    title: "Music Ducking",
                    value: value,
                    range: range,
                    step: 1.0,
                    readout: "\(Int(value.wrappedValue.rounded())) dB",
                    resetTo: resetTo,
                    accessibilityTitle: "Music Ducking"
                )
                .optionTooltip("Music Ducking", detail: tooltipDetail)
            }

            if let fadeIn {
                LuttySlider(
                    title: "Fade In",
                    value: fadeIn.value,
                    range: fadeIn.range,
                    step: 0.1,
                    readout: String(format: "%.1f s", locale: Locale(identifier: "en_US_POSIX"), fadeIn.value.wrappedValue),
                    resetTo: fadeIn.resetTo,
                    accessibilityTitle: "Fade In"
                )
                .optionTooltip("Fade In", detail: fadeIn.tooltipDetail)
            }

            if let fadeOut {
                LuttySlider(
                    title: "Fade Out",
                    value: fadeOut.value,
                    range: fadeOut.range,
                    step: 0.1,
                    readout: String(format: "%.1f s", locale: Locale(identifier: "en_US_POSIX"), fadeOut.value.wrappedValue),
                    resetTo: fadeOut.resetTo,
                    accessibilityTitle: "Fade Out"
                )
                .optionTooltip("Fade Out", detail: fadeOut.tooltipDetail)
            }
        }
    }
}

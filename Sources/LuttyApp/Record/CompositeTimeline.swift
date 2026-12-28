import LuttyCore
import SwiftUI
import LuttyTimeline
import LuttyComposite

/// The Composite transport row: Play and the time, then what is on screen, or the timeline's tools while the lanes show.
///
/// Playback moves the time 60 times a second, so only the small views that read it redraw then.
struct CompositeTransportBar: View {
    @ObservedObject var composite: CompositeWorkspace
    let playback: CompositePlaybackEngine

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(.all, showsScene: true)
            row(.main, showsScene: true)
            row(.main)
            row(.none)
            row(.none, foldsViewTools: true)
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(height: LuttyCore.PreviewLayout.transportHeight)
        .frame(maxWidth: .infinity)
        .background(LuttyTheme.rail)
        .overlay(alignment: .top) {
            LuttyDivider()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.composite.transport")
    }

    private func row(_ labels: LuttyToolLabels, showsScene: Bool = false, foldsViewTools: Bool = false) -> some View {
        HStack(spacing: 6) {
            CompositePlayControls(composite: composite, playback: playback)
            if composite.hasContent {
                sceneTools.fixedSize(horizontal: true, vertical: false) // Otherwise the labels run into each other.
                if showsScene { CompositeNowShowing(composite: composite, playback: playback) }
            }
            if !composite.suggestedScenes.isEmpty { suggestions }
            Spacer(minLength: 4)
            if composite.hasContent, composite.showsTimelineTools, let controls = composite.timelineControls {
                if !foldsViewTools {
                    NLETimelineViewTools(
                        state: controls.state,
                        duration: composite.duration,
                        frameRate: composite.project.output.frameRate.value,
                        anchorTime: { composite.currentTime },
                        toggleSnapping: controls.toggleSnapping
                    )
                    .fixedSize(horizontal: true, vertical: false)
                }
                CompositeTimelineSettingsMenu(nleState: controls.state, duration: composite.duration,
                                              toggleSnapping: controls.toggleSnapping)
            }
        }
        .luttyToolLabels(labels)
    }

    private var sceneTools: some View {
        let empty = composite.duration > 0 ? nil : "Add a recording first."
        let sceneCount = composite.project.scenes.count
        let redoCount = composite.project.redoMarkers.count
        return LuttyToolGroup("Scenes") {
            LuttyToolButton(
                "Cut",
                title: "Cut Scene at Playhead",
                systemImage: "scissors",
                detail: "Starts a new scene here, so you can change its layout from this point on.",
                shortcut: .compositeCutScene,
                unavailable: empty,
                action: composite.cutSceneAtPlayhead
            )
            .accessibilityIdentifier("lutty.composite.timeline.cut")

            LuttyToolButton(
                "Delete",
                title: "Delete Selected Scene",
                systemImage: "trash",
                detail: "The scene before it carries on in its place. Your recordings stay as they are.",
                unavailable: composite.selectedScene == nil ? "Select a scene on the timeline first."
                    : sceneCount > 1 ? nil : "This is the only scene."
            ) {
                if let selected = composite.selectedScene { composite.deleteScene(id: selected.id) }
            }
            .accessibilityIdentifier("lutty.composite.timeline.delete")

            LuttyToolButton(
                "Next Focus",
                systemImage: "arrow.triangle.2.circlepath",
                detail: "Puts the next recording in the layout’s main spot.",
                shortcut: .compositeNextFocus,
                rank: .extra,
                unavailable: composite.project.sources.isEmpty ? "Add a recording first." : nil,
                action: composite.cycleFocus
            )
            .accessibilityIdentifier("lutty.composite.timeline.focus")

            if composite.passageMarkStart != nil {
                LuttyToolButton(
                    "Clear Mark",
                    title: "Clear Passage Mark",
                    systemImage: "xmark.circle",
                    detail: "Clears the marked passage start. Escape does the same.",
                    isOn: true,
                    action: composite.clearPassageMark
                )
                .accessibilityIdentifier("lutty.composite.timeline.clearPassageMark")
            } else {
                LuttyToolButton(
                    "Mark Start",
                    title: "Mark Passage Start",
                    systemImage: "timeline.selection",
                    detail: "Marks the start of a passage to remove from every recording. Move the playhead, then choose Remove Passage.",
                    unavailable: composite.markPassageStartDisabledReason(),
                    action: composite.markPassageStart
                )
                .accessibilityIdentifier("lutty.composite.timeline.markPassageStart")
            }

            CompositeRemovePassageButton(composite: composite, playback: playback)

            if redoCount > 0 {
                LuttyToolButton(
                    "Cut Back",
                    title: "Cut Back to Last Retake",
                    systemImage: "arrow.uturn.backward.circle",
                    detail: "You marked \(redoCount) \(redoCount == 1 ? "retake" : "retakes") while recording. This removes everything before the latest one.",
                    rank: .extra
                ) {
                    composite.cutBackToRedoMarker(nil)
                }
                .accessibilityIdentifier("lutty.composite.timeline.redo")
            }
        }
    }

    private var suggestions: some View {
        let count = composite.suggestedScenes.count
        return HStack(spacing: 6) {
            Label("\(count) suggested \(count == 1 ? "scene" : "scenes")", systemImage: "sparkles")
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.accent)
                .lineLimit(1)
                .fixedSize()
            Button("Accept All", action: composite.acceptAllSuggestedScenes)
                .buttonStyle(LuttyButtonStyle(compact: true))
                .optionTooltip("Accept All", detail: "Adds every suggested scene in one step you can undo.")
            Button("Clear", action: composite.clearSuggestedScenes)
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel("Clear Suggestions")
                .optionTooltip("Clear Suggestions", detail: "Removes the suggestions. Your scenes stay as they are.")
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.composite.timeline.suggestedScenesBar")
    }
}

/// Remove Passage tool button that watches the playhead so it enables as soon as you move past the mark.
private struct CompositeRemovePassageButton: View {
    @ObservedObject var composite: CompositeWorkspace
    @ObservedObject var playback: CompositePlaybackEngine

    var body: some View {
        LuttyToolButton(
            "Remove Passage",
            title: "Remove Passage",
            systemImage: "scissors.badge.ellipsis",
            detail: "Cuts from the mark to the playhead out of every recording so they stay in step.",
            unavailable: composite.removePassageDisabledReason(at: playback.currentTime),
            action: composite.removeMarkedPassage
        )
        .accessibilityIdentifier("lutty.composite.timeline.removePassage")
    }
}

/// The zoom and snapping of the Composite timeline, which the workspace showing it owns.
struct CompositeTimelineControls {
    let state: NLETimelineViewState
    /// `Workspace.toggleTimelineSnapping`, so the Clip menu's tick stays right.
    let toggleSnapping: () -> Void
}

/// Step, Play, step and the time. Redraws with the playhead.
private struct CompositePlayControls: View {
    let composite: CompositeWorkspace
    @ObservedObject var playback: CompositePlaybackEngine

    private var speedBadge: String? {
        let rate = playback.playbackRate
        guard abs(rate - 1.0) > 0.01 else { return nil }
        let size = abs(rate)
        let number = size == size.rounded() ? "\(Int(size))" : String(format: "%.2g", size)
        return "\(rate < 0 ? "−" : "")\(number)×"
    }

    var body: some View {
        let empty = playback.duration <= 0
        let playing = playback.isPlaying
        HStack(spacing: 4) {
            TrayIconButton(title: "Previous Frame", systemImage: "backward.frame",
                           detail: "Moves the playhead back one frame.", shortcut: .previousFrame) {
                composite.stepFrames(-1)
            }
            .luttyDisabled(reason: empty ? "Add a recording first." : nil, title: "Previous Frame")

            TrayIconButton(
                title: playing ? "Pause" : "Play",
                systemImage: playing ? "pause.fill" : "play.fill",
                detail: playing ? "Stops here. Play carries on from the same place." : "Plays every recording together, as it will be exported.",
                shortcut: .playPause,
                size: LuttyTheme.playButtonSize,
                action: composite.togglePlayback
            )
            .luttyDisabled(reason: empty ? "Add a recording first." : nil, title: "Play")

            TrayIconButton(title: "Next Frame", systemImage: "forward.frame",
                           detail: "Moves the playhead on one frame.", shortcut: .nextFrame) {
                composite.stepFrames(1)
            }
            .luttyDisabled(reason: empty ? "Add a recording first." : nil, title: "Next Frame")

            if !empty {
                Text("\(LuttyTimeFormat.tenths(composite.currentTime)) / \(LuttyTimeFormat.tenths(composite.duration))")
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 2)
            }

            if let speedBadge {
                LuttyStatusPill(speedBadge, tint: LuttyTheme.accent, style: .badge)
                    .optionTooltip("Playback Speed", detail: "Playing at \(speedBadge). The Stop key goes back to normal speed.",
                                   action: .stop)
            }

            if playback.halfScaleActive {
                LuttyStatusPill("Half size", tint: LuttyTheme.accent, style: .badge)
                    .optionTooltip("Half-Size Preview", detail: "Playing at half size so it stays smooth. Paused frames and exports are full size.")
            }
        }
    }
}

/// The layout and focus at the playhead.
private struct CompositeNowShowing: View {
    @ObservedObject var composite: CompositeWorkspace
    @ObservedObject var playback: CompositePlaybackEngine

    var body: some View {
        // The engine names the scene as it changes, so this doesn't redraw with every frame.
        let scene = composite.project.scenes.first { $0.id == playback.activeSceneID } ?? composite.project.scenes.first
        let layout = composite.project.layout(forID: scene?.layoutID ?? "presenter")?.name ?? "Presenter"
        let focus = scene?.focusSourceID.flatMap { composite.project.source(forID: $0) }
            .map { CompositeWorkspace.displayLabel(for: $0) }
        HStack(spacing: 8) {
            Label(layout, systemImage: "rectangle.3.group")
            if let focus { Label(focus, systemImage: "scope").accessibilityLabel("Focus: \(focus)") }
        }
        .font(LuttyTheme.secondaryFont)
        .foregroundStyle(LuttyTheme.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(maxWidth: 260, alignment: .leading)
        .padding(.leading, 4)
    }
}

/// The settings menu at the end of the Composite tool row. It always has Fit and Snapping, for narrow windows.
private struct CompositeTimelineSettingsMenu: View {
    @ObservedObject var nleState: NLETimelineViewState
    let duration: Double
    let toggleSnapping: () -> Void

    var body: some View {
        LuttyIconMenu(title: "Timeline Settings", systemImage: "gearshape",
                      detail: "Fit the timeline to the space, and choose whether edits snap.") {
            Button("Fit Timeline") { nleState.fitToView() }
                .disabled(duration <= 0 || nleState.isFitted)
            Toggle("Magnetic Snapping", isOn: Binding(get: { nleState.snappingEnabled }, set: { _ in toggleSnapping() }))
                .disabled(duration <= 0)
        }
        .accessibilityIdentifier("lutty.composite.timeline.configMenu")
    }
}

/// Shared-tray timeline for `Record › Composite` (`PreviewLayout.compositeLanesHeight` = 122 pt),
/// integrating Plan 62's `CompositeNLEAdapter`, zoomable `NLETimelineRuler`, `NLEHorizontalScrollBridge` and
/// `NLEPlayheadOverlay` with scenes, suggested scenes, stretch markers, marks, retakes and recording tracks.
/// Its tools are in `CompositeTransportBar`.
struct CompositeTimeline: View {
    @ObservedObject var composite: CompositeWorkspace
    @ObservedObject var nleState: NLETimelineViewState

    @StateObject private var pinchState = NLEPinchGestureState()
    @StateObject private var waveformDrag = SourceWaveformDragState()
    @GestureState private var isWaveformPressed = false
    /// The suggested scene showing its Accept and Remove buttons.
    @StateObject private var selectedSuggestion = ValueBox<String?>(nil)

    @MainActor private final class SourceWaveformDragState: ObservableObject {
        @Published var draggingSourceID: String?
        @Published var startOffsetSeconds: Double = 0
        /// This drag, as `NLELiveDrag` knows it. After Escape it is no longer live.
        var token: Int?
        var startLocation: CGPoint?
    }

    private static let leadingColumnWidth: CGFloat = 58
    private static let rulerHeight: CGFloat = 20
    private static let scenesRowHeight: CGFloat = 34
    private static let annotationsRowHeight: CGFloat = 22
    private static let sourcesAreaHeight: CGFloat = 60
    /// Tall enough to grab; two recordings fit without scrolling.
    private static let sourceRowHeight: CGFloat = 24

    var body: some View {
        Group {
            if composite.hasContent {
                lanes
            } else {
                // No ruler or lanes until there is something on them.
                Text("Your timeline appears here once you add a recording.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(LuttyTheme.rail)
        .overlay(alignment: .top) {
            LuttyDivider()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.composite.timeline")
        .onAppear { composite.showsTimelineTools = true }
        .onChange(of: isWaveformPressed) { _, pressed in
            // Reached without `onEnded` when the gesture was taken away.
            guard !pressed, waveformDrag.draggingSourceID != nil else { return }
            waveformDrag.draggingSourceID = nil
            if nleState.drag.isLive(waveformDrag.token) { nleState.drag.cancel() }
        }
        .onDisappear {
            composite.showsTimelineTools = false
            nleState.drag.cancel()
        }
    }

    private var lanes: some View {
        let durationsByID: [String: Double] = Dictionary(
            uniqueKeysWithValues: composite.sourceDurations.compactMap { id, cmTime in
                guard cmTime.isNumeric, cmTime.seconds.isFinite, cmTime.seconds > 0 else { return nil }
                return (id, cmTime.seconds)
            }
        )
        let snapshot = CompositeNLEAdapter.project(CompositeNLEInput(
            project: composite.project,
            plan: composite.plan,
            playheadTime: 0,
            selectedSceneID: composite.selectedScene?.id,
            selectedSourceID: composite.selectedSource?.id,
            sourceDurations: durationsByID,
            baseDirectory: composite.baseDirectory,
            heightClass: .standard
        ))
        let totalDuration = max(snapshot.totalDuration, composite.duration)
        let effectiveDuration = max(totalDuration, 1.0)
        let snapTargets = NLETimelineGeometry.snapTargets(from: snapshot, includePlayhead: false)
        let hasAnnotations = !composite.project.annotations.isEmpty
        let totalTracksHeight = Self.rulerHeight
            + Self.scenesRowHeight
            + (hasAnnotations ? Self.annotationsRowHeight : 0)
            + Self.sourcesAreaHeight

        return HStack(alignment: .top, spacing: 6) {
            leadingRail(height: totalTracksHeight, hasAnnotations: hasAnnotations)

            // Synchronized horizontal ScrollView with ruler, scenes track, source tracks, and continuous playhead
            GeometryReader { proxy in
                let viewportWidth = max(120, proxy.size.width)
                let pps = nleState.effectivePixelsPerSecond(
                    duration: effectiveDuration,
                    viewportWidth: viewportWidth,
                    frameRate: snapshot.frameRate
                )
                let contentWidth = nleState.contentWidth(
                    duration: effectiveDuration,
                    viewportWidth: viewportWidth,
                    frameRate: snapshot.frameRate
                )

                ScrollView(.horizontal, showsIndicators: !nleState.isFitted) {
                    ZStack(alignment: .topLeading) {
                        NLEHorizontalScrollBridge(
                            state: nleState,
                            pendingScrollOffset: nleState.pendingScrollOffset
                        )
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 0) {
                            CompositeTimelineRulerRow(
                                composite: composite,
                                playback: composite.playback,
                                duration: effectiveDuration,
                                frameRate: snapshot.frameRate,
                                pixelsPerSecond: pps,
                                contentWidth: contentWidth,
                                viewportWidth: viewportWidth,
                                height: Self.rulerHeight,
                                snapTargets: snapTargets,
                                snappingEnabled: nleState.snappingEnabled && snapshot.capabilities.canSnap,
                                canScrub: totalDuration > 0,
                                nleState: nleState
                            )

                            scenesTrack(
                                contentWidth: contentWidth,
                                pixelsPerSecond: pps,
                                totalDuration: effectiveDuration
                            )
                            .frame(width: contentWidth, height: Self.scenesRowHeight)

                            if hasAnnotations {
                                CompositeAnnotationsTimelineTrack(
                                    composite: composite,
                                    nleState: nleState,
                                    contentWidth: contentWidth,
                                    pixelsPerSecond: pps,
                                    totalDuration: effectiveDuration,
                                    height: Self.annotationsRowHeight
                                )
                                .frame(width: contentWidth, height: Self.annotationsRowHeight)
                            }

                            sourceTracksArea(
                                contentWidth: contentWidth,
                                pixelsPerSecond: pps,
                                totalDuration: effectiveDuration
                            )
                            .frame(width: contentWidth, height: Self.sourcesAreaHeight)
                        }

                        if let markStart = composite.passageMarkStart {
                            CompositePassageMarkOverlay(
                                markStart: markStart,
                                playback: composite.playback,
                                duration: effectiveDuration,
                                pixelsPerSecond: pps,
                                contentWidth: contentWidth,
                                topOffset: Self.rulerHeight,
                                height: Self.scenesRowHeight + Self.sourcesAreaHeight
                            )
                        }

                        CompositeNLEPlayheadLayer(
                            composite: composite,
                            playback: composite.playback,
                            nleState: nleState,
                            duration: effectiveDuration,
                            pixelsPerSecond: pps,
                            contentWidth: contentWidth,
                            viewportWidth: viewportWidth,
                            frameRate: snapshot.frameRate,
                            height: totalTracksHeight
                        )
                    }
                    .frame(width: contentWidth, height: totalTracksHeight, alignment: .topLeading)
                }
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            guard snapshot.capabilities.canZoom, totalDuration > 0 else { return }
                            if pinchState.basePPS == nil {
                                pinchState.basePPS = nleState.effectivePixelsPerSecond(
                                    duration: effectiveDuration,
                                    viewportWidth: viewportWidth,
                                    frameRate: snapshot.frameRate
                                )
                            }
                            if let base = pinchState.basePPS {
                                nleState.setZoom(
                                    scaleFactor: Double(value),
                                    basePPS: base,
                                    duration: effectiveDuration,
                                    viewportWidth: viewportWidth,
                                    frameRate: snapshot.frameRate,
                                    anchorTime: nleState.hoveredTime ?? composite.currentTime
                                )
                            }
                        }
                        .onEnded { _ in
                            pinchState.basePPS = nil
                        }
                )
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
            .frame(height: totalTracksHeight)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Lane names

    private func leadingRail(height: CGFloat, hasAnnotations: Bool) -> some View {
        let sceneCount = composite.project.scenes.count
        let annotationCount = composite.project.annotations.count
        let sourceCount = composite.project.sources.count
        let markCount = composite.project.marks.count

        return VStack(alignment: .center, spacing: 0) {
            CompositeTimelineReadout(composite: composite, playback: composite.playback, nleState: nleState)
                .frame(width: Self.leadingColumnWidth, height: Self.rulerHeight, alignment: .center)
            Text("Scenes")
                .frame(height: Self.scenesRowHeight)
                .optionTooltip("Scenes", detail: "\(sceneCount) \(sceneCount == 1 ? "scene" : "scenes"). Each one has a layout and a focus.")
            if hasAnnotations {
                Text("Callouts")
                    .frame(height: Self.annotationsRowHeight)
                    .optionTooltip("Callouts", detail: "\(annotationCount) \(annotationCount == 1 ? "callout" : "callouts"). Drag a bar to move it in time, or drag an edge to trim.")
            }
            VStack(spacing: 2) {
                Text("Recordings")
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .optionTooltip("Recordings", detail: "\(sourceCount) \(sourceCount == 1 ? "recording" : "recordings"). Drag one sideways to line it up with the others.")
                if markCount > 0 {
                    Label("\(markCount)", systemImage: "bookmark.fill")
                        .foregroundStyle(LuttyTheme.marker)
                        .accessibilityLabel("\(markCount) \(markCount == 1 ? "mark" : "marks")")
                        .optionTooltip("Marks", detail: "Places you marked while recording. They show above the scenes.")
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 4)
            .frame(height: Self.sourcesAreaHeight)
        }
        .font(LuttyTheme.captionFont)
        .foregroundStyle(LuttyTheme.secondary)
        .frame(width: Self.leadingColumnWidth, height: height, alignment: .top)
        .clipped()
    }

    // MARK: - Scenes Track

    private func scenesTrack(contentWidth: CGFloat, pixelsPerSecond: Double, totalDuration: Double) -> some View {
        let plannedScenes = composite.plan?.scenes ?? []

        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(LuttyTheme.canvas)
                .overlay { RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).strokeBorder(LuttyTheme.divider) }

            // After a cut one scene can be shown twice, so its ID alone doesn't tell the bars apart.
            ForEach(Array(plannedScenes.enumerated()), id: \.offset) { _, planned in
                let startSec = max(0, min(totalDuration, planned.startTime.seconds))
                let endSec = max(startSec, min(totalDuration, planned.endTime.seconds))
                let x = CGFloat(NLETimelineGeometry.x(forTime: startSec, pixelsPerSecond: pixelsPerSecond))
                let endX = CGFloat(NLETimelineGeometry.x(forTime: endSec, pixelsPerSecond: pixelsPerSecond))
                let w = max(18, endX - x)
                let isSelected = composite.selectedScene?.id == planned.sceneID
                let isTitleCard = planned.titleCard != nil || planned.layout.id == "title-card"

                Button {
                    composite.selectScene(planned.sceneID)
                    composite.seek(to: planned.startTime.seconds)
                } label: {
                    HStack(spacing: 3) {
                        if case .crossfade = planned.transitionIn {
                            Image(systemName: "circle.lefthalf.filled")
                                .font(LuttyTheme.microFont)
                                .foregroundStyle(LuttyTheme.accent)
                        }
                        if isTitleCard {
                            Image(systemName: "textformat")
                                .font(LuttyTheme.microFont)
                                .foregroundStyle(LuttyTheme.accent)
                        }
                        Text(planned.name ?? planned.layout.name)
                            .font(LuttyTheme.microFont.weight(isSelected ? .semibold : .regular))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .foregroundStyle(isSelected ? LuttyTheme.primary : LuttyTheme.secondary)
                    .padding(.horizontal, 5)
                    .frame(width: max(14, w - 2), height: 24, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(isSelected ? LuttyTheme.accent.opacity(0.22) : LuttyTheme.raised)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .strokeBorder(isSelected ? LuttyTheme.accent : LuttyTheme.divider, lineWidth: isSelected ? 1.5 : 1)
                    }
                }
                .buttonStyle(.plain)
                .offset(x: x + 1)
                .accessibilityLabel(planned.name ?? planned.layout.name)
                .accessibilityValue("\(planned.layout.name), \(LuttyTimeFormat.tenths(planned.startTime.seconds)) to \(LuttyTimeFormat.tenths(planned.endTime.seconds))")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .optionTooltip(planned.name ?? planned.layout.name,
                               detail: "\(planned.layout.name) · \(LuttyTimeFormat.tenths(planned.startTime.seconds)) to \(LuttyTimeFormat.tenths(planned.endTime.seconds))")
            }

            // Ephemeral dashed Suggest Scenes preview blocks (UX-248)
            ForEach(composite.suggestedScenes) { suggested in
                let startSec = max(0, min(totalDuration, suggested.startSeconds))
                let endSec = max(startSec, min(totalDuration, suggested.endSeconds))
                let x = CGFloat(NLETimelineGeometry.x(forTime: startSec, pixelsPerSecond: pixelsPerSecond))
                let endX = CGFloat(NLETimelineGeometry.x(forTime: endSec, pixelsPerSecond: pixelsPerSecond))
                let w = max(24, endX - x)

                CompositeSuggestionBlock(
                    suggested: suggested,
                    width: max(24, w - 2),
                    isSelected: selectedSuggestion.value == suggested.id,
                    select: { selectedSuggestion.value = suggested.id },
                    accept: { finish(suggested, accept: true) },
                    remove: { finish(suggested, accept: false) }
                )
                .offset(x: x + 1)
                .zIndex(selectedSuggestion.value == suggested.id ? 2 : 1)
                .luttyContextMenu(isEnabled: true) {
                    let menu = LuttyNativeMenu.menu(title: suggested.layoutName)
                    LuttyNativeMenu.addItem(to: menu, title: "Accept") { finish(suggested, accept: true) }
                    LuttyNativeMenu.addItem(to: menu, title: "Remove") { finish(suggested, accept: false) }
                    return menu
                }
            }

            // Stretch transition markers for multi-stretch single-recording regions (Plan 81)
            if composite.hasSingleRecordingRegions {
                ForEach(Array(stretchTransitionMarkers(in: plannedScenes).enumerated()), id: \.offset) { _, marker in
                    let x = CGFloat(NLETimelineGeometry.x(forTime: marker.timeSeconds, pixelsPerSecond: pixelsPerSecond))
                    ZStack(alignment: .top) {
                        Rectangle()
                            .fill(LuttyTheme.guide.opacity(0.85))
                            .frame(width: 1.5, height: Self.scenesRowHeight)
                        Image(systemName: "viewfinder.rectangular")
                            .font(LuttyTheme.miniGlyphFont)
                            .foregroundStyle(.black)
                            .padding(1.5)
                            .background(LuttyTheme.guide, in: RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius))
                    }
                    .offset(x: max(0, x - 5))
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(marker.label) at \(LuttyTimeFormat.tenths(marker.timeSeconds))")
                }
            }

            // Mark ticks
            ForEach(composite.project.marks) { mark in
                let x = CGFloat(NLETimelineGeometry.x(forTime: mark.timeSeconds, pixelsPerSecond: pixelsPerSecond))
                let markName = ExportChapter.cleanedTitle(mark.label)
                Rectangle()
                    .fill(LuttyTheme.marker)
                    .frame(width: 2, height: 10)
                    .offset(x: min(max(0, x), max(0, contentWidth - 2)), y: -9)
                    .accessibilityElement()
                    .accessibilityLabel(markName.map { "\($0) at \(LuttyTimeFormat.tenths(mark.timeSeconds))" }
                        ?? "Mark at \(LuttyTimeFormat.tenths(mark.timeSeconds))")
            }

            // Redo markers
            ForEach(composite.project.redoMarkers) { redo in
                let x = CGFloat(NLETimelineGeometry.x(forTime: redo.timeSeconds, pixelsPerSecond: pixelsPerSecond))
                Button {
                    composite.cutBackToRedoMarker(redo.id)
                } label: {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.warning)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .luttyPressFocus()
                .offset(x: min(max(0, x - 12), max(0, contentWidth - 24)), y: -10)
                .zIndex(3)
                .accessibilityLabel("Cut back to the retake at \(LuttyTimeFormat.tenths(redo.timeSeconds))")
                .optionTooltip("Cut Back to This Retake",
                               detail: "You started again here, at \(LuttyTimeFormat.tenths(redo.timeSeconds)). Click to remove everything before it. You can undo it.")
            }
        }
        .frame(width: contentWidth, height: Self.scenesRowHeight)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let rawTime = NLETimelineGeometry.time(
                        forX: Double(value.location.x),
                        pixelsPerSecond: pixelsPerSecond,
                        duration: totalDuration
                    )
                    composite.seek(to: rawTime)
                }
        )
    }

    /// Accepts or removes one suggestion and moves on to the next, so a list of them can be worked through from the keyboard.
    private func finish(_ suggested: CompositeSuggestedScene, accept: Bool) {
        let index = composite.suggestedScenes.firstIndex { $0.id == suggested.id } ?? 0
        if accept {
            composite.acceptSuggestedScene(id: suggested.id)
        } else {
            composite.removeSuggestedScene(id: suggested.id)
        }
        let rest = composite.suggestedScenes
        selectedSuggestion.value = rest.isEmpty ? nil : rest[min(index, rest.count - 1)].id
        luttyAnnounce(accept ? "Added \(suggested.layoutName)" : "Removed the suggestion")
    }

    // MARK: - Source Tracks

    @ViewBuilder
    private func sourceTracksArea(contentWidth: CGFloat, pixelsPerSecond: Double, totalDuration: Double) -> some View {
        if composite.project.sources.isEmpty {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(LuttyTheme.canvas.opacity(0.45))
                .overlay {
                    LuttyEmptyState(
                        "Add a recording to put it under this title",
                        systemImage: "film.stack"
                    )
                    .padding(.horizontal, LuttyTheme.rowSpacing)
                }
                .padding(.top, 2)
        } else {
            ScrollView(.vertical, showsIndicators: composite.project.sources.count > 2) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(composite.project.sources) { source in
                        sourceTrackBar(
                            source: source,
                            contentWidth: contentWidth,
                            pixelsPerSecond: pixelsPerSecond,
                            totalDuration: totalDuration
                        )
                    }
                }
                .padding(.top, 3)
            }
        }
    }

    private func sourceTrackBar(
        source: CompositeSource,
        contentWidth: CGFloat,
        pixelsPerSecond: Double,
        totalDuration: Double
    ) -> some View {
        let isSelected = composite.selectedSource?.id == source.id
        let isPrimaryVoice = composite.plan?.audioVoices.first(where: { $0.isPrimaryVoice })?.sourceID == source.id
        let rawDuration: Double = {
            if let probed = composite.sourceDurations[source.id], probed.isNumeric, probed > .zero {
                return probed.seconds
            }
            if let stored = source.durationSeconds, stored > 0 {
                return stored
            }
            return source.isStillImage ? totalDuration : 0
        }()
        let editedDuration = source.playedSeconds(ofDuration: rawDuration)
        let baseStart = max(0, source.offsetSeconds)
        let baseEnd = min(totalDuration, max(baseStart, source.offsetSeconds + editedDuration))
        let startSec: Double = {
            if let rStart = source.region?.startSeconds, rStart.isFinite {
                let masterStart = CompositeProject.masterTime(for: source, atNativeSeconds: rStart)
                return max(baseStart, min(baseEnd, masterStart))
            }
            return baseStart
        }()
        let endSec: Double = {
            if let rEnd = source.region?.endSeconds, rEnd.isFinite {
                let masterEnd = CompositeProject.masterTime(for: source, atNativeSeconds: rEnd)
                return max(startSec, min(baseEnd, masterEnd))
            }
            return baseEnd
        }()
        let barX = CGFloat(NLETimelineGeometry.x(forTime: startSec, pixelsPerSecond: pixelsPerSecond))
        let barEndX = CGFloat(NLETimelineGeometry.x(forTime: endSec, pixelsPerSecond: pixelsPerSecond))
        let barW = max(16, min(max(16, contentWidth - barX), barEndX - barX))

        let waveformSamples = composite.sourceWaveforms[source.id] ?? []

        let bar = ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(isSelected ? LuttyTheme.accent.opacity(0.32) : LuttyTheme.raised)
            if !waveformSamples.isEmpty {
                Canvas { context, size in
                    let midY = size.height * 0.5
                    let step = size.width / CGFloat(max(1, waveformSamples.count))
                    let barW = max(1, step - 0.5)
                    var path = Path()
                    for (index, amp) in waveformSamples.enumerated() {
                        let bh = max(1.5, CGFloat(min(1, max(0, amp))) * (size.height * 0.8))
                        let rect = CGRect(x: CGFloat(index) * step, y: midY - bh * 0.5, width: barW, height: bh)
                        path.addRect(rect)
                    }
                    context.fill(path, with: .color((isSelected ? LuttyTheme.accent : LuttyTheme.secondary).opacity(0.35)))
                }
                .allowsHitTesting(false)
            }
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .strokeBorder(isSelected ? LuttyTheme.accent : LuttyTheme.divider, lineWidth: 1)
            HStack(spacing: 4) {
                Image(systemName: CompositeWorkspace.roleSymbol(source.role))
                    .font(LuttyTheme.microFont)
                    .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
                Text(CompositeWorkspace.displayLabel(for: source))
                    .font(LuttyTheme.microFont.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? LuttyTheme.primary : LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if isPrimaryVoice {
                    Image(systemName: "waveform")
                        .font(LuttyTheme.microFont)
                        .foregroundStyle(LuttyTheme.accent)
                        .accessibilityLabel("Main voice")
                }
                if abs(source.offsetSeconds) > 0.0005 {
                    Text(CompositeWorkspace.offsetText(source.offsetSeconds))
                        .font(LuttyTheme.microFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }
            .padding(.horizontal, 4)
        }
        .frame(width: barW, height: Self.sourceRowHeight - 1)
        .contentShape(Rectangle())

        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(LuttyTheme.canvas.opacity(0.65))

            offsetHandle(for: source, frameRate: composite.project.output.frameRate.value) { bar }
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { composite.selectedSourceID = source.id }
                .offset(x: barX)
                .optionTooltip(CompositeWorkspace.displayLabel(for: source),
                               detail: source.region == nil ? "Drag sideways to line it up with the others."
                                   : "Part of one recording, so it always stays in time.")
                .gesture(offsetDrag(for: source, pixelsPerSecond: pixelsPerSecond))
        }
        .frame(width: contentWidth, height: Self.sourceRowHeight)
        .contentShape(Rectangle())
        .onTapGesture {
            composite.selectedSourceID = source.id
        }
    }

    /// The bar moves its recording in time with arrow keys and VoiceOver steps of one frame. A region of a shared
    /// recording always stays in time, so it only has a name.
    @ViewBuilder
    private func offsetHandle(for source: CompositeSource, frameRate: Double,
                              @ViewBuilder bar: () -> some View) -> some View {
        let name = CompositeWorkspace.displayLabel(for: source)
        if source.region == nil {
            bar().luttyDragHandle(
                name: "\(name), start",
                value: String(format: "%+.2f seconds", source.offsetSeconds),
                step: 1 / max(1, frameRate),
                onEditingChanged: { editing in
                    if editing {
                        composite.selectedSourceID = source.id
                    } else {
                        composite.commitPreviewedSourceOffset(id: source.id)
                    }
                },
                onStep: { delta in
                    let current = composite.project.source(forID: source.id)?.offsetSeconds ?? source.offsetSeconds
                    composite.previewSourceOffset(id: source.id, offsetSeconds: current + delta)
                }
            )
        } else {
            bar().accessibilityElement(children: .ignore).accessibilityLabel(name)
        }
    }

    private func offsetDrag(for source: CompositeSource, pixelsPerSecond: Double) -> some Gesture {
        DragGesture(minimumDistance: 3)
            .updating($isWaveformPressed) { _, pressed, _ in pressed = true }
            .onChanged { value in
                guard pixelsPerSecond > 0, source.region == nil else { return }
                if waveformDrag.draggingSourceID != source.id || waveformDrag.startLocation != value.startLocation {
                    waveformDrag.startLocation = value.startLocation
                    composite.selectedSourceID = source.id
                    waveformDrag.draggingSourceID = source.id
                    waveformDrag.startOffsetSeconds = source.offsetSeconds
                    waveformDrag.token = nleState.drag.begin { composite.cancelPreviewedSourceOffset() }
                }
                guard nleState.drag.isLive(waveformDrag.token) else { return }
                composite.previewSourceOffset(
                    id: source.id,
                    offsetSeconds: waveformDrag.startOffsetSeconds + Double(value.translation.width) / pixelsPerSecond
                )
            }
            .onEnded { _ in
                guard waveformDrag.draggingSourceID == source.id else { return }
                waveformDrag.draggingSourceID = nil
                guard nleState.drag.isLive(waveformDrag.token) else { return }
                nleState.drag.finish()
                composite.commitPreviewedSourceOffset(id: source.id)
            }
    }

    private struct StretchMarker {
        let sceneID: String
        let timeSeconds: Double
        let label: String
    }

    private func stretchTransitionMarkers(in plannedScenes: [CompositePlannedScene]) -> [StretchMarker] {
        guard plannedScenes.count > 1 else { return [] }
        let regionStarts = Set(
            composite.project.sources
                .compactMap { source -> Double? in
                    guard let rStart = source.region?.startSeconds, rStart.isFinite, rStart > 0.01 else {
                        return nil
                    }
                    return CompositeProject.masterTime(for: source, atNativeSeconds: rStart)
                }
                .filter { $0.isFinite && $0 > 0.01 }
                .map { Int64(($0 * 100).rounded()) }
        )
        var markers: [StretchMarker] = []
        for scene in plannedScenes {
            guard scene.layout.id != "title-card", scene.titleCard == nil else { continue }
            let t = scene.startTime.seconds
            guard t.isFinite, t > 0.01 else { continue }
            let bucket = Int64((t * 100).rounded())
            let isNamedStretch = scene.name?.hasPrefix("Stretch ") == true
            let matchesRegionBoundary = regionStarts.contains(bucket)
                || regionStarts.contains(bucket - 1)
                || regionStarts.contains(bucket + 1)
            if isNamedStretch || matchesRegionBoundary {
                markers.append(StretchMarker(
                    sceneID: scene.sceneID,
                    timeSeconds: t,
                    label: scene.name ?? "Layout change"
                ))
            }
        }
        return markers
    }
}

/// Isolates 60 Hz `CompositePlaybackEngine.currentTime` observation to the ruler track.
private struct CompositeTimelineRulerRow: View {
    let composite: CompositeWorkspace
    @ObservedObject var playback: CompositePlaybackEngine
    let duration: Double
    let frameRate: Double
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let viewportWidth: CGFloat
    let height: CGFloat
    let snapTargets: [NLESnapTarget]
    let snappingEnabled: Bool
    let canScrub: Bool
    @ObservedObject var nleState: NLETimelineViewState

    var body: some View {
        NLETimelineRuler(
            duration: duration,
            frameRate: frameRate,
            playheadTime: composite.currentTime,
            pixelsPerSecond: pixelsPerSecond,
            contentWidth: contentWidth,
            viewportWidth: viewportWidth,
            height: height,
            beatGrid: nil,
            snapTargets: snapTargets,
            snappingEnabled: snappingEnabled,
            canScrub: canScrub,
            compact: true,
            state: nleState,
            onScrub: { time, _ in
                composite.seek(to: time)
            }
        )
    }
}

/// One suggested scene. Selecting it shows Accept and Remove; Return and Delete do the same.
private struct CompositeSuggestionBlock: View {
    let suggested: CompositeSuggestedScene
    let width: CGFloat
    let isSelected: Bool
    let select: () -> Void
    let accept: () -> Void
    let remove: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 0) {
            Button {
                select()
                focused = true
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "sparkles")
                        .font(LuttyTheme.microFont)
                    Text(suggested.layoutName)
                        .font(LuttyTheme.microFont.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .foregroundStyle(LuttyTheme.accent)
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Suggested scene, \(suggested.layoutName)")
            .accessibilityValue(suggested.reason)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction(named: Text("Accept"), accept)
            .accessibilityAction(named: Text("Remove"), remove)
            .optionTooltip("Suggested: \(suggested.layoutName)",
                           detail: "\(suggested.reason). Click it, then press Return to accept or Delete to remove.")

            if isSelected {
                button("Accept Scene", systemImage: "checkmark", detail: "Adds this scene. Return does the same.",
                       tint: LuttyTheme.success, action: accept)
                    .accessibilityIdentifier("lutty.composite.suggestion.accept")
                button("Remove Suggestion", systemImage: "xmark", detail: "Your scenes stay as they are. Delete does the same.",
                       tint: LuttyTheme.secondary, action: remove)
                    .accessibilityIdentifier("lutty.composite.suggestion.remove")
            }
        }
        .frame(width: isSelected ? max(118, width) : width, height: 24)
        .background {
            let shape = RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
            if isSelected { shape.fill(LuttyTheme.raised) }
            shape.fill(LuttyTheme.accent.opacity(isSelected ? 0.22 : 0.10))
        }
        .overlay {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .strokeBorder(LuttyTheme.accent, style: StrokeStyle(lineWidth: 1.5, dash: isSelected ? [] : [4, 3]))
                .allowsHitTesting(false)
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .luttyFocusRing(focused, cornerRadius: LuttyTheme.badgeCornerRadius)
        .onChange(of: focused) { _, isFocused in
            if isFocused { select() }
        }
        .onKeyPress(.return) {
            guard isSelected else { return .ignored }
            accept()
            return .handled
        }
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in
            guard isSelected else { return .ignored }
            remove()
            return .handled
        }
    }

    private func button(_ title: String, systemImage: String, detail: String, tint: Color,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .luttyPressFocus()
        .accessibilityLabel(title)
        .optionTooltip(title, detail: detail)
    }
}

/// Isolates 60 Hz `CompositePlaybackEngine.currentTime` observation to the compact timecode readout.
private struct CompositeTimelineReadout: View {
    let composite: CompositeWorkspace
    @ObservedObject var playback: CompositePlaybackEngine
    @ObservedObject var nleState: NLETimelineViewState

    var body: some View {
        let shown = nleState.hoveredTime ?? composite.currentTime
        Text(LuttyTimeFormat.centiseconds(shown))
            .font(LuttyTheme.microFont.weight(.medium).monospaced())
            .monospacedDigit()
            .foregroundStyle(nleState.hoveredTime != nil ? LuttyTheme.accent : LuttyTheme.secondary)
            .lineLimit(1)
    }
}

/// Shaded passage between the marked start and the playhead across scenes and recordings.
private struct CompositePassageMarkOverlay: View {
    let markStart: Double
    @ObservedObject var playback: CompositePlaybackEngine
    let duration: Double
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let topOffset: CGFloat
    let height: CGFloat

    var body: some View {
        let clampedMark = min(max(0, markStart), duration)
        let clampedPlayhead = min(max(0, playback.currentTime), duration)
        let startSec = min(clampedMark, clampedPlayhead)
        let endSec = max(clampedMark, clampedPlayhead)
        let markX = CGFloat(NLETimelineGeometry.x(forTime: clampedMark, pixelsPerSecond: pixelsPerSecond))
        let startX = CGFloat(NLETimelineGeometry.x(forTime: startSec, pixelsPerSecond: pixelsPerSecond))
        let endX = CGFloat(NLETimelineGeometry.x(forTime: endSec, pixelsPerSecond: pixelsPerSecond))
        let width = max(0, min(contentWidth, endX) - max(0, startX))

        ZStack(alignment: .topLeading) {
            if width > 0.5 {
                Rectangle()
                    .fill(LuttyTheme.warning.opacity(0.22))
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(LuttyTheme.warning.opacity(0.85))
                            .frame(height: 2)
                    }
                    .frame(width: width, height: height)
                    .offset(x: max(0, startX), y: topOffset)
            }
            Rectangle()
                .fill(LuttyTheme.warning)
                .frame(width: 1.5, height: height)
                .offset(x: min(max(0, markX), max(0, contentWidth - 1.5)), y: topOffset)
        }
        .frame(width: contentWidth, height: topOffset + height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Isolates 60 Hz `CompositePlaybackEngine.currentTime` observation to the continuous NLE playhead overlay.
private struct CompositeNLEPlayheadLayer: View {
    let composite: CompositeWorkspace
    @ObservedObject var playback: CompositePlaybackEngine
    @ObservedObject var nleState: NLETimelineViewState
    let duration: Double
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let viewportWidth: CGFloat
    let frameRate: Double
    let height: CGFloat

    var body: some View {
        NLEPlayheadOverlay(
            playheadTime: composite.currentTime,
            duration: duration,
            pixelsPerSecond: pixelsPerSecond,
            contentWidth: contentWidth,
            height: height,
            snapGuide: nleState.activeSnapGuide
        )
        .onChange(of: composite.currentTime) { _, nextTime in
            nleState.followPlayheadIfNeeded(
                playhead: nextTime,
                duration: duration,
                viewportWidth: viewportWidth,
                frameRate: frameRate
            )
        }
    }
}

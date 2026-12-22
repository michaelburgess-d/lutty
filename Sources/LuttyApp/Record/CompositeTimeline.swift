import LuttyCore
import SwiftUI
import LuttyTimeline
import LuttyComposite

/// Shared-tray transport bar (`PreviewLayout.transportHeight` = 34 pt) for `Record › Composite`.
/// Observes `CompositePlaybackEngine` directly so 60 Hz playhead ticks only re-render the transport bar.
struct CompositeTransportBar: View {
    @ObservedObject var composite: CompositeWorkspace
    @ObservedObject var playback: CompositePlaybackEngine

    private var activeSceneAtPlayhead: CompositeScene? {
        composite.project.scene(at: playback.currentTime) ?? composite.project.scenes.first
    }

    private var activeLayoutName: String {
        let id = activeSceneAtPlayhead?.layoutID ?? composite.project.scenes.first?.layoutID ?? "presenter"
        return composite.project.layout(forID: id)?.name ?? "Presenter"
    }

    private var activeFocusLabel: String {
        guard let focusID = activeSceneAtPlayhead?.focusSourceID,
              let src = composite.project.source(forID: focusID) else {
            return "None"
        }
        return CompositeWorkspace.displayLabel(for: src)
    }

    private var formattedSpeedBadge: String? {
        guard abs(playback.playbackRate - 1.0) > 0.01 else { return nil }
        let absRate = abs(playback.playbackRate)
        let prefix = playback.playbackRate < 0 ? "-" : ""
        if absRate == absRate.rounded() {
            return "\(prefix)\(Int(absRate))×"
        }
        return String(format: "%@%.2g×", prefix, absRate)
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                composite.stepFrames(-1)
            } label: {
                Image(systemName: "backward.frame")
                    .font(LuttyTheme.captionFont.weight(.medium))
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .disabled(playback.duration <= 0)
            .accessibilityLabel("Previous frame")
            .optionTooltip("Previous Frame", detail: "Step the Composite playhead back one frame.")

            Button {
                composite.togglePlayback()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(LuttyTheme.captionFont.weight(.semibold))
            }
            .buttonStyle(LuttyButtonStyle(prominent: playback.isPlaying, compact: true))
            .disabled(playback.duration <= 0)
            .help("Play or pause Composite preview (Space).")
            .accessibilityLabel(playback.isPlaying ? "Pause Composite" : "Play Composite")

            Button {
                composite.stepFrames(1)
            } label: {
                Image(systemName: "forward.frame")
                    .font(LuttyTheme.captionFont.weight(.medium))
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .disabled(playback.duration <= 0)
            .accessibilityLabel("Next frame")
            .optionTooltip("Next Frame", detail: "Step the Composite playhead forward one frame.")

            Text("\(LuttyTimeFormat.tenths(playback.currentTime)) / \(LuttyTimeFormat.tenths(playback.duration))")
                .font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .fixedSize()

            if let speedBadge = formattedSpeedBadge {
                LuttyStatusPill(speedBadge, tint: LuttyTheme.accent, style: .badge)
                    .help("Composite playback speed (\(speedBadge)). Press K or Stop to reset to 1×.")
            }

            LuttyDivider(vertical: true).frame(height: 14)

            Label(activeLayoutName, systemImage: "rectangle.3.group")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)

            Label("Focus: \(activeFocusLabel)", systemImage: "scope")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)

            if playback.halfScaleActive {
                LuttyStatusPill("1/2×", tint: LuttyTheme.accent, style: .badge)
                    .help("Half-scale live preview active during playback.")
            }

            if !composite.suggestedScenes.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(LuttyTheme.microFont)
                        .foregroundStyle(LuttyTheme.accent)
                    Text("\(composite.suggestedScenes.count) suggested \(composite.suggestedScenes.count == 1 ? "scene" : "scenes")")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.accent)
                    Button("Accept All") {
                        composite.acceptAllSuggestedScenes()
                    }
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
                    Button("Clear Suggestions") {
                        composite.clearSuggestedScenes()
                    }
                    .font(LuttyTheme.microFont.weight(.medium))
                    .buttonStyle(LuttyButtonStyle(compact: true))
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("lutty.composite.timeline.suggestedScenesBar")
            }

            Spacer(minLength: 0)

            Button {
                composite.cycleFocus()
            } label: {
                Label("Focus", systemImage: "arrow.triangle.2.circlepath")
                    .font(LuttyTheme.captionFont.weight(.medium))
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .disabled(composite.project.sources.isEmpty)
            .help("Cycle focus source (N).")

            Button {
                composite.cutSceneAtPlayhead()
            } label: {
                Label("Cut", systemImage: "scissors")
                    .font(LuttyTheme.captionFont.weight(.medium))
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .disabled(playback.duration <= 0)
            .help("Cut scene at playhead (B).")
        }
        .padding(.horizontal, 12)
        .frame(height: LuttyCore.PreviewLayout.transportHeight)
        .frame(maxWidth: .infinity)
        .background(LuttyTheme.rail)
        .overlay(alignment: .top) {
            LuttyDivider()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.composite.transport")
    }
}

/// Shared-tray timeline for `Record › Composite` (`PreviewLayout.compositeLanesHeight` = 122 pt),
/// integrating Plan 62's `CompositeNLEAdapter`, zoomable `NLETimelineRuler`, `NLEZoomToolbarControls`,
/// `NLEHorizontalScrollBridge`, and `NLEPlayheadOverlay` with Composite scene cuts, stretch markers,
/// marks, redo cut-back controls, and source offset tracks.
struct CompositeTimeline: View {
    @ObservedObject var composite: CompositeWorkspace
    @ObservedObject var nleState: NLETimelineViewState

    @StateObject private var pinchState = NLEPinchGestureState()
    @StateObject private var waveformDrag = SourceWaveformDragState()

    @MainActor private final class SourceWaveformDragState: ObservableObject {
        @Published var draggingSourceID: String?
        @Published var startOffsetSeconds: Double = 0
    }

    private static let leadingColumnWidth: CGFloat = 58
    private static let rulerHeight: CGFloat = 20
    private static let scenesRowHeight: CGFloat = 34
    private static let sourcesAreaHeight: CGFloat = 60

    var body: some View {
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
        let totalTracksHeight = Self.rulerHeight + Self.scenesRowHeight + Self.sourcesAreaHeight

        HStack(alignment: .top, spacing: 6) {
            // Sleek vertical LHS icon rail (~54 pt, matching WorkspaceTray & MediaSelector's left edge)
            verticalLeadingRail(snapshot: snapshot, totalDuration: totalDuration, height: totalTracksHeight)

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

                            sourceTracksArea(
                                contentWidth: contentWidth,
                                pixelsPerSecond: pps,
                                totalDuration: effectiveDuration
                            )
                            .frame(width: contentWidth, height: Self.sourcesAreaHeight)
                        }

                        CompositeNLEPlayheadLayer(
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
        .background(LuttyTheme.rail)
        .overlay(alignment: .top) {
            LuttyDivider()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.composite.timeline")
    }

    // MARK: - Vertical LHS Icon Rail

    private func verticalLeadingRail(
        snapshot: NLETimelineSnapshot,
        totalDuration: Double,
        height: CGFloat
    ) -> some View {
        let canCut = composite.duration > 0
        let canDelete = composite.selectedScene != nil && composite.project.scenes.count > 1
        let redoCount = composite.project.redoMarkers.count
        let markCount = composite.project.marks.count
        let summaryTooltip = "\(composite.project.scenes.count) \(composite.project.scenes.count == 1 ? "scene" : "scenes") · \(composite.project.sources.count) \(composite.project.sources.count == 1 ? "source" : "sources")"

        return VStack(alignment: .center, spacing: 0) {
            NLEZoomToolbarControls(
                state: nleState,
                duration: totalDuration,
                frameRate: snapshot.frameRate,
                canZoom: snapshot.capabilities.canZoom,
                canSnap: snapshot.capabilities.canSnap,
                compact: true,
                verticalGrid: true,
                anchorTimeProvider: { composite.currentTime }
            )

            LuttyDivider()
                .frame(width: 28)
                .padding(.vertical, 2)

            CompositeRailActionGrid(
                composite: composite,
                nleState: nleState,
                totalDuration: totalDuration,
                canCut: canCut,
                canDelete: canDelete,
                redoCount: redoCount
            )

            if markCount > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "bookmark.fill")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.warning)
                        .accessibilityHidden(true)
                    Text("\(markCount)")
                        .font(LuttyTheme.microFont.weight(.medium).monospacedDigit())
                        .foregroundStyle(LuttyTheme.warning)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.top, 3)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(markCount) \(markCount == 1 ? "mark" : "marks")")
                .help("\(markCount) \(markCount == 1 ? "mark" : "marks") on timeline.")
            }

            Spacer(minLength: 0)

            CompositeTimelineReadout(playback: composite.playback, nleState: nleState)
                .frame(width: Self.leadingColumnWidth, height: 16, alignment: .center)
                .help(summaryTooltip)
        }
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

            ForEach(Array(plannedScenes.enumerated()), id: \.element.sceneID) { _, planned in
                let startSec = max(0, min(totalDuration, planned.startTime.seconds))
                let endSec = max(startSec, min(totalDuration, planned.endTime.seconds))
                let x = CGFloat(NLETimelineGeometry.x(forTime: startSec, pixelsPerSecond: pixelsPerSecond))
                let endX = CGFloat(NLETimelineGeometry.x(forTime: endSec, pixelsPerSecond: pixelsPerSecond))
                let w = max(18, endX - x)
                let isSelected = composite.selectedScene?.id == planned.sceneID
                let isTitleCard = planned.titleCard != nil || planned.layout.id == "title-card"

                Button {
                    composite.selectScene(planned.sceneID, seekToStart: true)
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
                .help("\(planned.name ?? planned.layout.name) (\(LuttyTimeFormat.tenths(planned.startTime.seconds)) – \(LuttyTimeFormat.tenths(planned.endTime.seconds)))")
            }

            // Ephemeral dashed Suggest Scenes preview blocks (UX-248)
            ForEach(composite.suggestedScenes) { suggested in
                let startSec = max(0, min(totalDuration, suggested.startSeconds))
                let endSec = max(startSec, min(totalDuration, suggested.endSeconds))
                let x = CGFloat(NLETimelineGeometry.x(forTime: startSec, pixelsPerSecond: pixelsPerSecond))
                let endX = CGFloat(NLETimelineGeometry.x(forTime: endSec, pixelsPerSecond: pixelsPerSecond))
                let w = max(24, endX - x)

                HStack(spacing: 3) {
                    Image(systemName: "sparkles")
                        .font(LuttyTheme.microFont)
                        .foregroundStyle(LuttyTheme.accent)
                    Text(suggested.layoutName)
                        .font(LuttyTheme.microFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.accent)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 5)
                .frame(width: max(20, w - 2), height: 24, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(LuttyTheme.accent.opacity(0.10))
                )
                .overlay {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .strokeBorder(LuttyTheme.accent, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                }
                .offset(x: x + 1)
                .help("Suggested scene: \(suggested.layoutName) (\(suggested.reason)). Right-click to Accept or Remove.")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Suggested scene, \(suggested.layoutName)")
                .accessibilityValue(suggested.reason)
                .accessibilityAction(named: Text("Accept")) { composite.acceptSuggestedScene(id: suggested.id) }
                .accessibilityAction(named: Text("Remove")) { composite.removeSuggestedScene(id: suggested.id) }
                .luttyContextMenu(isEnabled: true) {
                    let menu = LuttyNativeMenu.menu(title: suggested.layoutName)
                    LuttyNativeMenu.addItem(to: menu, title: "Accept") {
                        composite.acceptSuggestedScene(id: suggested.id)
                    }
                    LuttyNativeMenu.addItem(to: menu, title: "Remove") {
                        composite.removeSuggestedScene(id: suggested.id)
                    }
                    return menu
                }
            }

            // Stretch transition markers for multi-stretch single-recording regions (Plan 81)
            if composite.hasSingleRecordingRegions {
                ForEach(stretchTransitionMarkers(in: plannedScenes), id: \.sceneID) { marker in
                    let x = CGFloat(NLETimelineGeometry.x(forTime: marker.timeSeconds, pixelsPerSecond: pixelsPerSecond))
                    ZStack(alignment: .top) {
                        Rectangle()
                            .fill(Color.cyan.opacity(0.85))
                            .frame(width: 1.5, height: Self.scenesRowHeight)
                        Image(systemName: "viewfinder.rectangular")
                            .font(LuttyTheme.miniGlyphFont)
                            .foregroundStyle(.black)
                            .padding(1.5)
                            .background(Color.cyan, in: RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius))
                    }
                    .offset(x: max(0, x - 5))
                    .allowsHitTesting(false)
                    .help("\(marker.label) at \(LuttyTimeFormat.tenths(marker.timeSeconds))")
                }
            }

            // Mark ticks
            ForEach(composite.project.marks) { mark in
                let x = CGFloat(NLETimelineGeometry.x(forTime: mark.timeSeconds, pixelsPerSecond: pixelsPerSecond))
                Rectangle()
                    .fill(Color.yellow)
                    .frame(width: 2, height: 10)
                    .offset(x: min(max(0, x), max(0, contentWidth - 2)), y: -9)
                    .help("Mark at \(LuttyTimeFormat.tenths(mark.timeSeconds))")
            }

            // Redo markers
            ForEach(composite.project.redoMarkers) { redo in
                let x = CGFloat(NLETimelineGeometry.x(forTime: redo.timeSeconds, pixelsPerSecond: pixelsPerSecond))
                Button {
                    composite.cutBackToRedoMarker(redo.id)
                } label: {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                        .font(LuttyTheme.microFont)
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
                .offset(x: max(0, x - 5), y: -10)
                .help("Redo marker at \(LuttyTimeFormat.tenths(redo.timeSeconds)) — click to cut back here.")
                .accessibilityLabel("Cut back to redo marker at \(LuttyTimeFormat.tenths(redo.timeSeconds))")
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

    // MARK: - Source Tracks

    @ViewBuilder
    private func sourceTracksArea(contentWidth: CGFloat, pixelsPerSecond: Double, totalDuration: Double) -> some View {
        if composite.project.sources.isEmpty {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(LuttyTheme.canvas.opacity(0.45))
                .overlay {
                    LuttyEmptyState(
                        "Click or drag media from the tray below to add Composite sources",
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
        let editedDuration: Double = {
            guard !source.isStillImage, rawDuration > 0 else { return rawDuration }
            let tStart = min(rawDuration, max(0, source.trimStartSeconds ?? 0))
            let tEnd = min(rawDuration, source.trimEndSeconds ?? rawDuration)
            return tEnd > tStart ? (tEnd - tStart) : rawDuration
        }()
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

        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .fill(LuttyTheme.canvas.opacity(0.65))

            ZStack(alignment: .leading) {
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
                            .help("Primary voice")
                    }
                    if abs(source.offsetSeconds) > 0.0005 {
                        Text(CompositeWorkspace.offsetText(source.offsetSeconds))
                            .font(LuttyTheme.microFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                }
                .padding(.horizontal, 4)
            }
            .frame(width: barW, height: 17)
            .offset(x: barX)
            .contentShape(Rectangle())
            .help("Drag horizontally to nudge \(CompositeWorkspace.displayLabel(for: source)) sync offset.")
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { value in
                        guard pixelsPerSecond > 0, source.region == nil else { return }
                        if waveformDrag.draggingSourceID != source.id {
                            composite.selectedSourceID = source.id
                            waveformDrag.draggingSourceID = source.id
                            waveformDrag.startOffsetSeconds = source.offsetSeconds
                        }
                        let deltaSec = Double(value.translation.width) / pixelsPerSecond
                        composite.previewSourceOffset(
                            id: source.id,
                            offsetSeconds: waveformDrag.startOffsetSeconds + deltaSec
                        )
                    }
                    .onEnded { _ in
                        guard waveformDrag.draggingSourceID == source.id else { return }
                        waveformDrag.draggingSourceID = nil
                        composite.commitPreviewedSourceOffset(id: source.id)
                    }
            )
        }
        .frame(width: contentWidth, height: 18)
        .contentShape(Rectangle())
        .onTapGesture {
            composite.selectedSourceID = source.id
        }
        .accessibilityLabel(CompositeWorkspace.displayLabel(for: source))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            composite.selectedSourceID = source.id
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
            playheadTime: playback.currentTime,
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

/// Compact 2×2 `LuttyRailCell` (`26 × 24`) grid on Composite's LHS rail: Cut Scene, Delete Scene,
/// Cut Back to Redo, and the Timeline Settings config popup (Fit Timeline to View & Magnetic Snapping),
/// matching the single-clip timeline rail.
@MainActor
private struct CompositeRailActionGrid: View {
    @ObservedObject var composite: CompositeWorkspace
    @ObservedObject var nleState: NLETimelineViewState
    let totalDuration: Double
    let canCut: Bool
    let canDelete: Bool
    let redoCount: Int
    @StateObject private var configHover = LuttyHoverBox()

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 2) {
                LuttyRailCell(
                    title: "Cut Scene at Playhead",
                    detail: canCut
                        ? "Split the scene at the current playhead."
                        : "Add a source before cutting scenes.",
                    shortcut: .split
                ) {
                    composite.cutSceneAtPlayhead()
                } label: {
                    Image(systemName: "scissors")
                        .font(LuttyTheme.captionFont.weight(.medium))
                }
                .disabled(!canCut)
                .accessibilityIdentifier("lutty.composite.timeline.cut")

                LuttyRailCell(
                    title: "Delete Selected Scene",
                    detail: canDelete
                        ? "Delete the selected scene from the Composite timeline."
                        : "Select a scene when more than one scene exists to delete it.",
                    shortcut: .deleteSection,
                    isDestructive: true
                ) {
                    if let selected = composite.selectedScene {
                        composite.deleteScene(id: selected.id)
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(LuttyTheme.captionFont.weight(.medium))
                }
                .disabled(!canDelete)
                .accessibilityIdentifier("lutty.composite.timeline.delete")
            }

            HStack(spacing: 2) {
                LuttyRailCell(
                    title: redoCount > 0 ? "Cut Back to Redo (\(redoCount))" : "Cut Back to Redo",
                    detail: redoCount > 0
                        ? "Jump back to the previous redo marker (\(redoCount) available)."
                        : "No redo markers on the timeline.",
                    active: redoCount > 0
                ) {
                    composite.cutBackToRedoMarker(nil)
                } label: {
                    Image(systemName: "arrow.uturn.backward.circle")
                        .font(LuttyTheme.captionFont.weight(.medium))
                }
                .disabled(redoCount == 0)
                .accessibilityIdentifier("lutty.composite.timeline.redo")

                Menu {
                    Button("Fit Timeline to View", systemImage: "arrow.up.left.and.arrow.down.right") {
                        nleState.fitToView()
                    }
                    .disabled(totalDuration <= 0 || nleState.isFitted)

                    Button {
                        nleState.toggleSnapping()
                    } label: {
                        if nleState.snappingEnabled {
                            Label("Magnetic Snapping", systemImage: "checkmark")
                        } else {
                            Text("Magnetic Snapping")
                        }
                    }
                    .disabled(totalDuration <= 0)
                } label: {
                    Image(systemName: "gearshape")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                        .frame(minWidth: 26, minHeight: 24)
                        .background {
                            if configHover.isHovered {
                                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                    .fill(LuttyTheme.raised.opacity(0.85))
                            }
                        }
                        .contentShape(Rectangle())
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .onHover { configHover.isHovered = $0 }
                .accessibilityLabel("Composite Timeline Settings")
                .accessibilityIdentifier("lutty.composite.timeline.configMenu")
                .optionTooltip(
                    "Composite Timeline Settings",
                    detail: "Fit timeline to view and toggle magnetic snapping."
                )
            }
        }
        .frame(width: 54, height: 50)
    }
}

/// Isolates 60 Hz `CompositePlaybackEngine.currentTime` observation to the compact timecode readout.
private struct CompositeTimelineReadout: View {
    @ObservedObject var playback: CompositePlaybackEngine
    @ObservedObject var nleState: NLETimelineViewState

    var body: some View {
        let shown = nleState.hoveredTime ?? playback.currentTime
        Text(LuttyTimeFormat.centiseconds(shown))
            .font(LuttyTheme.microFont.weight(.medium).monospaced())
            .monospacedDigit()
            .foregroundStyle(nleState.hoveredTime != nil ? LuttyTheme.accent : LuttyTheme.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

/// Isolates 60 Hz `CompositePlaybackEngine.currentTime` observation to the continuous NLE playhead overlay.
private struct CompositeNLEPlayheadLayer: View {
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
            playheadTime: playback.currentTime,
            duration: duration,
            pixelsPerSecond: pixelsPerSecond,
            contentWidth: contentWidth,
            height: height,
            snapGuide: nleState.activeSnapGuide
        )
        .onChange(of: playback.currentTime) { _, nextTime in
            nleState.followPlayheadIfNeeded(
                playhead: nextTime,
                duration: duration,
                viewportWidth: viewportWidth,
                frameRate: frameRate
            )
        }
    }
}

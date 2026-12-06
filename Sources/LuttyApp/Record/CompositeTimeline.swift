import LuttyCore
import SwiftUI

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
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(playback.duration <= 0)
            .help("Previous frame")

            Button {
                composite.togglePlayback()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 11, weight: .semibold))
            }
            .buttonStyle(LuttyButtonStyle(prominent: playback.isPlaying))
            .disabled(playback.duration <= 0)
            .help("Play or pause Composite preview (Space).")
            .accessibilityLabel(playback.isPlaying ? "Pause Composite" : "Play Composite")

            Button {
                composite.stepFrames(1)
            } label: {
                Image(systemName: "forward.frame")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(playback.duration <= 0)
            .help("Next frame")

            Text("\(CompositeWorkspace.timecode(playback.currentTime)) / \(CompositeWorkspace.timecode(playback.duration))")
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .fixedSize()

            if let speedBadge = formattedSpeedBadge {
                Text(speedBadge)
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(LuttyTheme.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(LuttyTheme.accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
                    .help("Composite playback speed (\(speedBadge)). Press K or Stop to reset to 1×.")
            }

            Divider().frame(height: 14)

            Label(activeLayoutName, systemImage: "rectangle.3.group")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)

            Label("Focus: \(activeFocusLabel)", systemImage: "scope")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)

            if playback.halfScaleActive {
                Text("1/2×")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(LuttyTheme.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(LuttyTheme.accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                    .help("Half-scale live preview active during playback.")
            }

            Spacer(minLength: 0)

            Button {
                composite.cycleFocus()
            } label: {
                Label("Focus", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(composite.project.sources.isEmpty)
            .help("Cycle focus source (N, or Tab while playing).")

            Button {
                composite.cutSceneAtPlayhead()
            } label: {
                Label("Cut", systemImage: "scissors")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(playback.duration <= 0)
            .help("Cut scene at playhead (B).")
        }
        .padding(.horizontal, 12)
        .frame(height: LuttyCore.PreviewLayout.transportHeight)
        .frame(maxWidth: .infinity)
        .background(LuttyTheme.rail)
        .overlay(alignment: .top) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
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

    private static let leadingColumnWidth: CGFloat = 94
    private static let headerHeight: CGFloat = 22
    private static let rulerHeight: CGFloat = 16
    private static let scenesRowHeight: CGFloat = 30
    private static let sourcesAreaHeight: CGFloat = 43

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
            heightClass: .compact
        ))
        let totalDuration = max(snapshot.totalDuration, composite.duration)
        let effectiveDuration = max(totalDuration, 1.0)
        let snapTargets = NLETimelineGeometry.snapTargets(from: snapshot, includePlayhead: false)
        let totalTracksHeight = Self.rulerHeight + Self.scenesRowHeight + Self.sourcesAreaHeight

        VStack(alignment: .leading, spacing: 3) {
            headerBar(snapshot: snapshot, totalDuration: totalDuration)
                .frame(height: Self.headerHeight)

            HStack(alignment: .top, spacing: 8) {
                // Fixed leading track labels
                VStack(alignment: .trailing, spacing: 0) {
                    Text("Time")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: Self.leadingColumnWidth, height: Self.rulerHeight, alignment: .trailing)

                    Text("Scenes")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: Self.leadingColumnWidth, height: Self.scenesRowHeight, alignment: .trailing)

                    VStack(alignment: .trailing, spacing: 1) {
                        Text(composite.project.sources.isEmpty ? "Sources" : "Sources (\(composite.project.sources.count))")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(LuttyTheme.secondary)
                        if let selected = composite.selectedSource {
                            Text(CompositeWorkspace.displayLabel(for: selected))
                                .font(.system(size: 9.5))
                                .foregroundStyle(LuttyTheme.accent)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .frame(width: Self.leadingColumnWidth, height: Self.sourcesAreaHeight, alignment: .trailing)
                }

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
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(LuttyTheme.rail)
        .overlay(alignment: .top) {
            Rectangle().fill(LuttyTheme.divider.opacity(0.75)).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.composite.timeline")
    }

    // MARK: - Header & NLE Zoom Controls

    private func headerBar(snapshot: NLETimelineSnapshot, totalDuration: Double) -> some View {
        HStack(spacing: 8) {
            NLEZoomToolbarControls(
                state: nleState,
                duration: totalDuration,
                frameRate: snapshot.frameRate,
                canZoom: snapshot.capabilities.canZoom,
                canSnap: snapshot.capabilities.canSnap,
                compact: true,
                anchorTimeProvider: { composite.currentTime }
            )

            Text("\(composite.project.scenes.count) \(composite.project.scenes.count == 1 ? "scene" : "scenes")")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(LuttyTheme.secondary)

            if !composite.project.marks.isEmpty {
                Label("\(composite.project.marks.count)", systemImage: "bookmark.fill")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.yellow)
            }

            if !composite.project.redoMarkers.isEmpty {
                Button {
                    composite.cutBackToRedoMarker(nil)
                } label: {
                    Label("Cut Back to Redo (\(composite.project.redoMarkers.count))", systemImage: "scissors")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .help("Discard everything before the latest Redo marker while keeping all sources in sync.")
            }

            Spacer(minLength: 0)

            CompositeTimelineReadout(playback: composite.playback, nleState: nleState)

            Button {
                composite.cutSceneAtPlayhead()
            } label: {
                Label("Cut", systemImage: "scissors")
                    .font(.system(size: 10.5, weight: .medium))
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(composite.duration <= 0)
            .help("Insert a scene cut at the playhead (B).")

            if let selected = composite.selectedScene, composite.project.scenes.count > 1 {
                Button(role: .destructive) {
                    composite.deleteScene(id: selected.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5))
                }
                .buttonStyle(LuttyButtonStyle())
                .help("Delete the selected scene.")
            }
        }
    }

    // MARK: - Scenes Track

    private func scenesTrack(contentWidth: CGFloat, pixelsPerSecond: Double, totalDuration: Double) -> some View {
        let plannedScenes = composite.plan?.scenes ?? []

        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 4)
                .fill(LuttyTheme.canvas)
                .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(LuttyTheme.divider) }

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
                                .font(.system(size: 8.5))
                                .foregroundStyle(LuttyTheme.accent)
                        }
                        if isTitleCard {
                            Image(systemName: "textformat")
                                .font(.system(size: 8.5))
                                .foregroundStyle(LuttyTheme.accent)
                        }
                        Text(planned.name ?? planned.layout.name)
                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .foregroundStyle(isSelected ? LuttyTheme.primary : LuttyTheme.secondary)
                    .padding(.horizontal, 5)
                    .frame(width: max(14, w - 2), height: 24, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(isSelected ? LuttyTheme.accent.opacity(0.22) : LuttyTheme.raised)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(isSelected ? LuttyTheme.accent : LuttyTheme.divider, lineWidth: isSelected ? 1.5 : 1)
                    }
                }
                .buttonStyle(.plain)
                .offset(x: x + 1)
                .help("\(planned.name ?? planned.layout.name) (\(CompositeWorkspace.timecode(planned.startTime.seconds)) – \(CompositeWorkspace.timecode(planned.endTime.seconds)))")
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
                            .font(.system(size: 7.5, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(1.5)
                            .background(Color.cyan, in: RoundedRectangle(cornerRadius: 2.5))
                    }
                    .offset(x: max(0, x - 5))
                    .allowsHitTesting(false)
                    .help("\(marker.label) at \(CompositeWorkspace.timecode(marker.timeSeconds))")
                }
            }

            // Mark ticks
            ForEach(composite.project.marks) { mark in
                let x = CGFloat(NLETimelineGeometry.x(forTime: mark.timeSeconds, pixelsPerSecond: pixelsPerSecond))
                Rectangle()
                    .fill(Color.yellow)
                    .frame(width: 2, height: 10)
                    .offset(x: min(max(0, x), max(0, contentWidth - 2)), y: -9)
                    .help("Mark at \(CompositeWorkspace.timecode(mark.timeSeconds))")
            }

            // Redo markers
            ForEach(composite.project.redoMarkers) { redo in
                let x = CGFloat(NLETimelineGeometry.x(forTime: redo.timeSeconds, pixelsPerSecond: pixelsPerSecond))
                Button {
                    composite.cutBackToRedoMarker(redo.id)
                } label: {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                }
                .buttonStyle(.plain)
                .offset(x: max(0, x - 5), y: -10)
                .help("Redo marker at \(CompositeWorkspace.timecode(redo.timeSeconds)) — click to cut back here.")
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
            RoundedRectangle(cornerRadius: 3)
                .fill(LuttyTheme.canvas.opacity(0.45))
                .overlay {
                    Text("Click or drag media from the tray below to add Composite sources")
                        .font(.system(size: 10))
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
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

        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 3)
                .fill(LuttyTheme.canvas.opacity(0.65))

            RoundedRectangle(cornerRadius: 3)
                .fill(isSelected ? LuttyTheme.accent.opacity(0.32) : LuttyTheme.raised)
                .overlay {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(isSelected ? LuttyTheme.accent : LuttyTheme.divider, lineWidth: 1)
                }
                .overlay(alignment: .leading) {
                    HStack(spacing: 4) {
                        Image(systemName: CompositeWorkspace.roleSymbol(source.role))
                            .font(.system(size: 8.5))
                            .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
                        Text(CompositeWorkspace.displayLabel(for: source))
                            .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? LuttyTheme.primary : LuttyTheme.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if isPrimaryVoice {
                            Image(systemName: "waveform")
                                .font(.system(size: 8.5))
                                .foregroundStyle(LuttyTheme.accent)
                                .help("Primary voice")
                        }
                        if abs(source.offsetSeconds) > 0.0005 {
                            Text(CompositeWorkspace.offsetText(source.offsetSeconds))
                                .font(.system(size: 8.5).monospacedDigit())
                                .foregroundStyle(LuttyTheme.secondary)
                        }
                    }
                    .padding(.horizontal, 4)
                }
                .frame(width: barW, height: 17)
                .offset(x: barX)
        }
        .frame(width: contentWidth, height: 18)
        .contentShape(Rectangle())
        .onTapGesture {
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

/// Isolates 60 Hz `CompositePlaybackEngine.currentTime` observation to the compact timecode readout.
private struct CompositeTimelineReadout: View {
    @ObservedObject var playback: CompositePlaybackEngine
    @ObservedObject var nleState: NLETimelineViewState

    var body: some View {
        let shown = nleState.hoveredTime ?? playback.currentTime
        Text(NLETimelineView.formatTimecode(shown))
            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(nleState.hoveredTime != nil ? LuttyTheme.accent : LuttyTheme.secondary)
            .lineLimit(1)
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

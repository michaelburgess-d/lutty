import LuttyCore
import SwiftUI

/// Bottom timeline for `Record › Composite` (Plan 80 Stage 1):
/// - Scenes lane: clickable scene blocks showing layout name, title-card badge, transition indicator,
///   playhead scrubber, cut/delete controls, and Redo markers with one-click "Cut Back to Redo".
/// - Source tracks: start offset and duration bars below with primary-voice badge and quick nudge controls.
struct CompositeTimeline: View {
    @ObservedObject var composite: CompositeWorkspace

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            headerBar
            GeometryReader { geometry in
                let trackWidth = max(120, geometry.size.width - 108)
                let totalDuration = max(composite.duration, 1.0)
                VStack(alignment: .leading, spacing: 4) {
                    scenesLane(trackWidth: trackWidth, totalDuration: totalDuration)
                    if !composite.project.sources.isEmpty {
                        ScrollView(.vertical) {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(composite.project.sources) { source in
                                    sourceTrackRow(source: source, trackWidth: trackWidth, totalDuration: totalDuration)
                                }
                            }
                        }
                        .frame(maxHeight: 96)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(LuttyTheme.inspector)
        .overlay(alignment: .top) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.composite.timeline")
    }

    // MARK: - Header & Controls

    private var headerBar: some View {
        HStack(spacing: 8) {
            Text("Scenes")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.primary)
            Text("\(composite.project.scenes.count) \(composite.project.scenes.count == 1 ? "scene" : "scenes")")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
            if !composite.project.marks.isEmpty {
                Label("\(composite.project.marks.count)", systemImage: "bookmark.fill")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.accent)
            }
            if !composite.project.redoMarkers.isEmpty {
                Button {
                    composite.cutBackToRedoMarker(nil)
                } label: {
                    Label("Cut Back to Redo (\(composite.project.redoMarkers.count))", systemImage: "scissors")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .help("Discard everything before the latest Redo marker while keeping all sources in sync.")
            }
            Spacer(minLength: 0)
            Button {
                composite.cutSceneAtPlayhead()
            } label: {
                Label("Cut", systemImage: "scissors")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(composite.duration <= 0)
            .help("Insert a scene cut at the playhead (B).")
            if let selected = composite.selectedScene, composite.project.scenes.count > 1 {
                Button(role: .destructive) {
                    composite.deleteScene(id: selected.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                }
                .buttonStyle(LuttyButtonStyle())
                .help("Delete the selected scene.")
            }
        }
    }

    // MARK: - Scenes Lane

    private func scenesLane(trackWidth: CGFloat, totalDuration: Double) -> some View {
        let plannedScenes = composite.plan?.scenes ?? []
        return HStack(spacing: 8) {
            Text("Scenes")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(LuttyTheme.secondary)
                .frame(width: 96, alignment: .trailing)

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(LuttyTheme.canvas)
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(LuttyTheme.divider) }

                // Scene blocks
                ForEach(Array(plannedScenes.enumerated()), id: \.element.sceneID) { _, planned in
                    let startFrac = max(0, min(1, planned.startTime.seconds / totalDuration))
                    let endFrac = max(startFrac, min(1, planned.endTime.seconds / totalDuration))
                    let x = CGFloat(startFrac) * trackWidth
                    let w = max(18, CGFloat(endFrac - startFrac) * trackWidth)
                    let isSelected = composite.selectedScene?.id == planned.sceneID
                    let isTitleCard = planned.titleCard != nil || planned.layout.id == "title-card"

                    Button {
                        composite.selectScene(planned.sceneID, seekToStart: true)
                    } label: {
                        HStack(spacing: 3) {
                            if case .crossfade = planned.transitionIn {
                                Image(systemName: "circle.lefthalf.filled")
                                    .font(.system(size: 9))
                                    .foregroundStyle(LuttyTheme.accent)
                            }
                            if isTitleCard {
                                Image(systemName: "textformat")
                                    .font(.system(size: 9))
                                    .foregroundStyle(LuttyTheme.accent)
                            }
                            Text(planned.name ?? planned.layout.name)
                                .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .foregroundStyle(isSelected ? LuttyTheme.primary : LuttyTheme.secondary)
                        .padding(.horizontal, 6)
                        .frame(width: max(14, w - 2), height: 28, alignment: .leading)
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
                        let x = CGFloat(max(0, min(1, marker.timeSeconds / totalDuration))) * trackWidth
                        ZStack(alignment: .top) {
                            Rectangle()
                                .fill(Color.cyan.opacity(0.85))
                                .frame(width: 1.5, height: 32)
                            Image(systemName: "viewfinder.rectangular")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.black)
                                .padding(2)
                                .background(Color.cyan, in: RoundedRectangle(cornerRadius: 3))
                                .offset(y: -4)
                        }
                        .offset(x: max(0, x - 6))
                        .allowsHitTesting(false)
                        .help("\(marker.label) at \(CompositeWorkspace.timecode(marker.timeSeconds))")
                    }
                }

                // Mark ticks
                ForEach(composite.project.marks) { mark in
                    let x = CGFloat(max(0, min(1, mark.timeSeconds / totalDuration))) * trackWidth
                    Rectangle()
                        .fill(Color.yellow)
                        .frame(width: 2, height: 10)
                        .offset(x: x, y: -11)
                        .help("Mark at \(CompositeWorkspace.timecode(mark.timeSeconds))")
                }

                // Redo markers
                ForEach(composite.project.redoMarkers) { redo in
                    let x = CGFloat(max(0, min(1, redo.timeSeconds / totalDuration))) * trackWidth
                    Button {
                        composite.cutBackToRedoMarker(redo.id)
                    } label: {
                        Image(systemName: "arrow.uturn.backward.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                    }
                    .buttonStyle(.plain)
                    .offset(x: max(0, x - 5), y: -12)
                    .help("Redo marker at \(CompositeWorkspace.timecode(redo.timeSeconds)) — click to cut back here.")
                }

                // Playhead line (observes `playback` directly so 60 Hz ticks only move this hairline)
                CompositePlayheadLine(
                    playback: composite.playback,
                    trackWidth: trackWidth,
                    totalDuration: totalDuration,
                    width: 2,
                    height: 32,
                    opacity: 1.0
                )
            }
            .frame(width: trackWidth, height: 32)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let frac = max(0, min(1, Double(value.location.x / trackWidth)))
                        composite.seek(to: frac * totalDuration)
                    }
            )
        }
    }

    // MARK: - Source Tracks

    private func sourceTrackRow(source: CompositeSource, trackWidth: CGFloat, totalDuration: Double) -> some View {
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
        let barX = CGFloat(max(0, min(1, startSec / totalDuration))) * trackWidth
        let barW = max(6, CGFloat(max(0, endSec - startSec) / totalDuration) * trackWidth)

        return HStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: CompositeWorkspace.roleSymbol(source.role))
                    .font(.system(size: 10))
                    .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
                Text(CompositeWorkspace.displayLabel(for: source))
                    .font(.system(size: 11))
                    .foregroundStyle(isSelected ? LuttyTheme.primary : LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if isPrimaryVoice {
                    Image(systemName: "waveform")
                        .font(.system(size: 9))
                        .foregroundStyle(LuttyTheme.accent)
                        .help("Primary voice")
                }
            }
            .frame(width: 96, alignment: .trailing)

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(LuttyTheme.canvas.opacity(0.65))
                RoundedRectangle(cornerRadius: 3)
                    .fill(isSelected ? LuttyTheme.accent.opacity(0.35) : LuttyTheme.raised)
                    .overlay {
                        RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(isSelected ? LuttyTheme.accent : LuttyTheme.divider, lineWidth: 1)
                    }
                    .frame(width: min(trackWidth - barX, barW), height: 16)
                    .offset(x: barX)
                    .overlay(alignment: .leading) {
                        Text(CompositeWorkspace.offsetText(source.offsetSeconds))
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .padding(.leading, 4)
                            .offset(x: barX)
                    }

                CompositePlayheadLine(
                    playback: composite.playback,
                    trackWidth: trackWidth,
                    totalDuration: totalDuration,
                    width: 1,
                    height: 18,
                    opacity: 0.6
                )
            }
            .frame(width: trackWidth, height: 18)
            .contentShape(Rectangle())
            .onTapGesture {
                composite.selectedSourceID = source.id
            }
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

private struct CompositePlayheadLine: View {
    @ObservedObject var playback: CompositePlaybackEngine
    let trackWidth: CGFloat
    let totalDuration: Double
    let width: CGFloat
    let height: CGFloat
    let opacity: Double

    var body: some View {
        let playheadX = CGFloat(max(0, min(1, playback.currentTime / max(totalDuration, 1e-6)))) * trackWidth
        Rectangle()
            .fill(LuttyTheme.accent.opacity(opacity))
            .frame(width: width, height: height)
            .offset(x: playheadX)
            .allowsHitTesting(false)
    }
}

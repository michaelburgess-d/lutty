import LuttyCore
import SwiftUI

/// Keyframed Clip Motion presets, `Follow Subject` solver card, and 5-channel transform sliders (`Plan 111`).
/// Hosted inside `Video › Effects` (`video.motion`). Every change commits via `workspace.setClipMotion`
/// or `workspace.applyClipMotionPreset` so edits are undoable and Automation-recorded.
@MainActor
struct ClipMotionControls: View {
    @ObservedObject var workspace: Workspace

    @StateObject private var ui = UIState()

    @MainActor
    private final class UIState: ObservableObject {
        @Published var activeEasing: KeyframeEasing = .smooth
        @Published var showFollowSubjectCard: Bool = false
        @Published var selectedTrackedLayerID: UUID? = nil
        @Published var followDamping: Double = 0.35
        @Published var followBaseScale: Double = 1.25
    }

    private static let keyframeTolerance: Double = 0.05
    private static let dampingRange: ClosedRange<Double> = 0.10...1.20
    private static let followScaleRange: ClosedRange<Double> = 1.05...2.20
    private static let posix = Locale(identifier: "en_US_POSIX")

    private struct TrackedSubjectOption: Identifiable {
        let layerID: UUID
        let title: String
        let track: ObjectTrackRef

        var id: UUID { layerID }
    }

    private var motion: ClipMotion {
        workspace.grade.clipMotion
    }

    private var trackedSubjects: [TrackedSubjectOption] {
        workspace.grade.styleLayers.compactMap { layer in
            guard let track = layer.smartMask?.objectTrack, !track.keyframes.isEmpty else {
                return nil
            }
            let trimmedLayer = layer.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedTrack = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = !trimmedLayer.isEmpty ? trimmedLayer : (!trimmedTrack.isEmpty ? trimmedTrack : "Tracked Subject")
            return TrackedSubjectOption(layerID: layer.id, title: title, track: track)
        }
    }

    private var resolvedTrackedSubject: TrackedSubjectOption? {
        if let id = ui.selectedTrackedLayerID,
           let matched = trackedSubjects.first(where: { $0.layerID == id }) {
            return matched
        }
        return trackedSubjects.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            presetGrid

            if ui.showFollowSubjectCard || motion.preset == .followSubject {
                followSubjectCard
            }

            LuttyDivider()

            keyframedTransformSliders

            LuttyDivider()

            keyframeNavigationAndEasingBar

            Toggle(
                "Keep Inside Frame (Edge Clamp)",
                isOn: Binding(
                    get: { motion.autoEdgeClamp },
                    set: { nextClamp in
                        var updated = motion
                        updated.autoEdgeClamp = nextClamp
                        workspace.setClipMotion(
                            updated,
                            label: nextClamp ? "Enable Edge Clamp" : "Disable Edge Clamp"
                        )
                    }
                )
            )
            .font(LuttyTheme.secondaryFont)
            .accessibilityLabel("Keep Inside Frame (Edge Clamp)")
            .accessibilityIdentifier("lutty.video.motion.autoEdgeClamp")
            .optionTooltip(
                "Keep Inside Frame (Edge Clamp)",
                detail: "Automatically clamps scale and pan so corners never reveal black edges when zooming, panning, rotating, or shaking."
            )
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: - 1-Click Motion Preset Grid

    private var presetGrid: some View {
        let columns = [
            GridItem(.flexible(), spacing: 6),
            GridItem(.flexible(), spacing: 6),
        ]
        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(ClipMotionPreset.allCases, id: \.self) { preset in
                let isSelected = preset == .followSubject
                    ? (motion.preset == .followSubject || ui.showFollowSubjectCard)
                    : (motion.preset == preset && !ui.showFollowSubjectCard)
                Button {
                    if preset == .followSubject {
                        ui.showFollowSubjectCard = true
                    } else {
                        ui.showFollowSubjectCard = false
                        workspace.applyClipMotionPreset(preset)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: Self.symbol(for: preset))
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
                            .frame(width: 16)
                        Text(preset.displayName)
                            .font(LuttyTheme.secondaryFont.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 2)
                    }
                    .padding(.horizontal, 8)
                    .frame(minHeight: LuttyTheme.actionMinSize, alignment: .leading)
                    .background {
                        LuttyTheme.optionSurface(selected: isSelected, cornerRadius: LuttyTheme.fieldCornerRadius)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(preset.displayName)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .accessibilityIdentifier("lutty.video.motion.preset.\(preset.rawValue)")
                .optionTooltip(preset.displayName, detail: Self.description(for: preset))
                .tutorialTarget(.clipMotionPreset(preset))
            }
        }
    }

    // MARK: - Follow Subject (`ObjectTracker` -> `SubjectFollowSolver`)

    private var followSubjectCard: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                LuttyGroupLabel("Follow Subject")
                Spacer(minLength: 4)
                if !trackedSubjects.isEmpty {
                    Text(trackedSubjects.count == 1 ? "1 track" : "\(trackedSubjects.count) tracks")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.accent)
                }
            }

            if let currentSubject = resolvedTrackedSubject {
                if trackedSubjects.count > 1 {
                    LuttyPicker(
                        "Subject",
                        selection: Binding(
                            get: { currentSubject.layerID },
                            set: { ui.selectedTrackedLayerID = $0 }
                        ),
                        choices: trackedSubjects.map { LuttyChoice($0.layerID, $0.title) },
                        accessibilityTitle: "Tracked subject layer"
                    )
                    .optionTooltip(
                        "Tracked Subject",
                        detail: "Choose which tracked subject mask layer the camera should follow."
                    )
                } else {
                    LuttyValueRow("Tracked Layer", value: currentSubject.title)
                }

                LuttySlider(
                    title: "Smoothing",
                    value: $ui.followDamping,
                    range: Self.dampingRange,
                    step: 0.05,
                    readout: LuttyTimeFormat.seconds(ui.followDamping, decimals: 2),
                    resetTo: 0.35,
                    accessibilityTitle: "Follow subject smoothing",
                    defaultLabel: "0.35s"
                )

                LuttySlider(
                    title: "Framing Zoom",
                    value: $ui.followBaseScale,
                    range: Self.followScaleRange,
                    step: 0.05,
                    readout: "\(Int((ui.followBaseScale * 100).rounded()))%",
                    resetTo: 1.25,
                    accessibilityTitle: "Follow subject framing zoom",
                    defaultLabel: "125%"
                )

                LuttyIconButton(
                    title: "Bake Follow Keyframes",
                    systemImage: "sparkles",
                    detail: "Solve smooth critically damped pan and zoom keyframes to keep '\(currentSubject.title)' centred.",
                    prominent: true,
                    showsTitle: true
                ) {
                    bakeFollowSubject(currentSubject)
                }
                .accessibilityIdentifier("lutty.video.motion.bakeFollow")
            } else {
                LuttyRowNote("Track a subject on a Smart Mask layer first so Lutty can solve smooth camera-follow keyframes.")
                Button("Track Subject in Styles › Look →") {
                    workspace.page = .looks
                }
                .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                .accessibilityLabel("Track Subject in Styles Look")
                .accessibilityIdentifier("lutty.video.motion.trackSubjectLink")
            }
        }
        .padding(8)
        .background {
            LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.controlCornerRadius)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.video.motion.followCard")
    }

    // MARK: - Keyframed Transform Sliders

    private var keyframedTransformSliders: some View {
        let playhead = workspace.playhead
        let sample = motion.sample(at: playhead)

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            transformSliderRow(
                title: "Scale",
                value: sample.scale,
                range: ClipMotion.scaleRange,
                step: 0.01,
                readout: "\(Int((sample.scale * 100).rounded()))%",
                defaultValue: 1.0,
                defaultLabel: "100%",
                track: \.scale
            )
            .tutorialTarget(.clipMotionKeyframe)

            transformSliderRow(
                title: "Pan X",
                value: sample.panX,
                range: ClipMotion.panRange,
                step: 0.01,
                readout: "\(Int((sample.panX * 100).rounded()))%",
                defaultValue: 0.0,
                defaultLabel: "0%",
                track: \.panX
            )

            transformSliderRow(
                title: "Pan Y",
                value: sample.panY,
                range: ClipMotion.panRange,
                step: 0.01,
                readout: "\(Int((sample.panY * 100).rounded()))%",
                defaultValue: 0.0,
                defaultLabel: "0%",
                track: \.panY
            )

            transformSliderRow(
                title: "Rotation",
                value: sample.rotationDegrees,
                range: ClipMotion.rotationRange,
                step: 0.5,
                readout: String(format: "%.1f°", locale: Self.posix, sample.rotationDegrees),
                defaultValue: 0.0,
                defaultLabel: "0.0°",
                track: \.rotationDegrees
            )

            transformSliderRow(
                title: "Opacity",
                value: sample.opacity,
                range: ClipMotion.opacityRange,
                step: 0.01,
                readout: "\(Int((sample.opacity * 100).rounded()))%",
                defaultValue: 1.0,
                defaultLabel: "100%",
                track: \.opacity
            )
        }
    }

    private func transformSliderRow(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        step: Double,
        readout: String,
        defaultValue: Double,
        defaultLabel: String,
        track keyPath: WritableKeyPath<ClipMotion, KeyframedTrack>
    ) -> some View {
        let currentTrack = motion[keyPath: keyPath]
        let hasKeyframeHere = hasKeyframe(in: currentTrack, near: workspace.playhead)

        return HStack(alignment: .bottom, spacing: 6) {
            LuttySlider(
                title: title,
                value: Binding(
                    get: {
                        let sample = workspace.grade.clipMotion.sample(at: workspace.playhead)
                        return Self.channelValue(from: sample, keyPath: keyPath)
                    },
                    set: { nextVal in
                        updateTrackValue(
                            keyPath: keyPath,
                            value: nextVal,
                            defaultValue: defaultValue,
                            channel: title
                        )
                    }
                ),
                range: range,
                step: step,
                readout: readout,
                resetTo: defaultValue,
                accessibilityTitle: "Clip motion \(title.lowercased())",
                isOverridden: !currentTrack.isEmpty,
                defaultLabel: defaultLabel,
                onEditingChanged: workspace.sliderEditing
            )

            Button {
                toggleTrackKeyframe(
                    keyPath: keyPath,
                    currentValue: value,
                    channelTitle: title
                )
            } label: {
                Text(hasKeyframeHere ? "◆" : "◇")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(hasKeyframeHere ? LuttyTheme.accent : LuttyTheme.secondary)
                    .frame(width: 26, height: 24)
                    .background {
                        LuttyTheme.optionSurface(selected: hasKeyframeHere, cornerRadius: LuttyTheme.fieldCornerRadius)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Toggle \(title) keyframe at playhead")
            .accessibilityValue(hasKeyframeHere ? "Keyframe set" : "No keyframe")
            .optionTooltip(
                hasKeyframeHere ? "Remove \(title) Keyframe" : "Add \(title) Keyframe",
                detail: hasKeyframeHere
                    ? "Remove the \(title.lowercased()) keyframe at the current playhead."
                    : "Add a \(title.lowercased()) keyframe at the current playhead."
            )
        }
    }

    // MARK: - Keyframe Navigation & Easing Bar

    private var keyframeNavigationAndEasingBar: some View {
        let allTimes = motion.allKeyframeTimes
        let playhead = workspace.playhead
        let prevTime = allTimes.last(where: { $0 < playhead - Self.keyframeTolerance })
        let nextTime = allTimes.first(where: { $0 > playhead + Self.keyframeTolerance })
        let hasAnyAtPlayhead = hasAnyKeyframe(near: playhead)
        let currentEasing = easingAtPlayhead() ?? ui.activeEasing

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                Text(allTimes.isEmpty ? "No keyframes" : (allTimes.count == 1 ? "1 keyframe" : "\(allTimes.count) keyframes"))
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(allTimes.isEmpty ? LuttyTheme.secondary : LuttyTheme.accent)
                    .accessibilityIdentifier("lutty.video.motion.keyframeCount")

                Spacer(minLength: 4)

                Button {
                    if let prevTime {
                        workspace.scrub(to: prevTime, precise: true)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                        Text("Prev")
                            .font(LuttyTheme.captionFont.weight(.medium))
                    }
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .disabled(prevTime == nil)
                .accessibilityLabel("Previous motion keyframe")
                .optionTooltip("Previous Keyframe", detail: "Jump the playhead to the previous motion keyframe.")

                Button {
                    if let nextTime {
                        workspace.scrub(to: nextTime, precise: true)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("Next")
                            .font(LuttyTheme.captionFont.weight(.medium))
                        Image(systemName: "chevron.right")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                    }
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .disabled(nextTime == nil)
                .accessibilityLabel("Next motion keyframe")
                .optionTooltip("Next Keyframe", detail: "Jump the playhead to the next motion keyframe.")
            }

            LuttyPicker(
                "Easing",
                selection: Binding(
                    get: { currentEasing },
                    set: { nextEasing in
                        ui.activeEasing = nextEasing
                        if hasAnyKeyframe(near: workspace.playhead) {
                            applyEasingAtPlayhead(nextEasing)
                        }
                    }
                ),
                choices: Self.orderedEasings.map { LuttyChoice($0, $0.displayName) },
                accessibilityTitle: "Keyframe easing curve"
            )
            .optionTooltip(
                "Keyframe Easing",
                detail: hasAnyAtPlayhead
                    ? "Change the interpolation curve for motion keyframes at the playhead."
                    : "Choose the default interpolation curve for newly added keyframes."
            )

            if hasAnyAtPlayhead {
                Button("Clear Keyframes at Playhead", role: .destructive) {
                    clearKeyframesAtPlayhead()
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel("Clear all motion keyframes at playhead")
                .accessibilityIdentifier("lutty.video.motion.clearAtPlayhead")
                .optionTooltip(
                    "Clear Keyframes at Playhead",
                    detail: "Remove all clip motion keyframes at the current playhead timestamp."
                )
            }
        }
    }

    // MARK: - Mutations

    private func bakeFollowSubject(_ subject: TrackedSubjectOption) {
        let sourceSize = workspace.sourceSize
        let sourceAspect = (sourceSize.width > 0 && sourceSize.height > 0)
            ? Double(sourceSize.width / sourceSize.height)
            : (16.0 / 9.0)
        var targetAspect: Double? = nil
        if (workspace.grade.crop != .original || workspace.grade.cropRectangle != nil),
           sourceSize.width > 0, sourceSize.height > 0 {
            let cropBounds = workspace.grade.cropBounds(in: CGRect(origin: .zero, size: sourceSize))
            if cropBounds.width > 0, cropBounds.height > 0 {
                targetAspect = Double(cropBounds.width / cropBounds.height)
            }
        }
        let options = SubjectFollowSolver.Options(
            sourceAspectRatio: sourceAspect,
            targetAspectRatio: targetAspect,
            baseScale: ui.followBaseScale,
            maxScale: max(ui.followBaseScale + 0.5, 2.0),
            dampingTime: ui.followDamping,
            autoEdgeClamp: motion.autoEdgeClamp
        )
        let solved: ClipMotion
        if workspace.grade.timeline.hasEdits, workspace.sourceDuration > 0 {
            let timeline = workspace.grade.timeline
            let sourceDur = workspace.sourceDuration
            let remappedSamples: [SubjectTrackSample] = subject.track.keyframes.compactMap { kf in
                guard let edited = timeline.editedTime(forSourceTime: kf.sourceTime, sourceDuration: sourceDur) else {
                    return nil
                }
                return SubjectTrackSample(time: edited, box: kf.bounds, confidence: 1.0)
            }
            if !remappedSamples.isEmpty {
                solved = SubjectFollowSolver.solve(samples: remappedSamples, options: options)
            } else {
                solved = SubjectFollowSolver.solve(track: subject.track, options: options)
            }
        } else {
            solved = SubjectFollowSolver.solve(track: subject.track, options: options)
        }
        workspace.setClipMotion(solved, label: "Follow Subject")
    }

    private func hasKeyframe(in track: KeyframedTrack, near time: Double) -> Bool {
        track.keyframes.contains { abs($0.time - time) <= Self.keyframeTolerance }
    }

    private func hasAnyKeyframe(near time: Double) -> Bool {
        hasKeyframe(in: motion.scale, near: time)
            || hasKeyframe(in: motion.panX, near: time)
            || hasKeyframe(in: motion.panY, near: time)
            || hasKeyframe(in: motion.rotationDegrees, near: time)
            || hasKeyframe(in: motion.opacity, near: time)
    }

    private func easingAtPlayhead() -> KeyframeEasing? {
        let playhead = workspace.playhead
        let tracks = [motion.scale, motion.panX, motion.panY, motion.rotationDegrees, motion.opacity]
        for track in tracks {
            if let kf = track.keyframes.first(where: { abs($0.time - playhead) <= Self.keyframeTolerance }) {
                return kf.easing
            }
        }
        return nil
    }

    private func updateTrackValue(
        keyPath: WritableKeyPath<ClipMotion, KeyframedTrack>,
        value: Double,
        defaultValue: Double,
        channel: String
    ) {
        let playhead = workspace.playhead
        var updated = workspace.grade.clipMotion
        var track = updated[keyPath: keyPath]
        if track.keyframes.count == 1,
           abs(track.keyframes[0].time - playhead) <= Self.keyframeTolerance,
           abs(value - defaultValue) <= 1e-6 {
            track.clear()
        } else {
            let existingEasing = track.keyframes
                .first(where: { abs($0.time - playhead) <= Self.keyframeTolerance })?
                .easing ?? ui.activeEasing
            track.setKeyframe(
                at: playhead,
                value: value,
                easing: existingEasing,
                tolerance: Self.keyframeTolerance
            )
        }
        updated[keyPath: keyPath] = track
        workspace.setClipMotion(updated, label: "Adjust Clip Motion", mergeKey: "clipMotion.\(channel)")
    }

    private func toggleTrackKeyframe(
        keyPath: WritableKeyPath<ClipMotion, KeyframedTrack>,
        currentValue: Double,
        channelTitle: String
    ) {
        let playhead = workspace.playhead
        var updated = workspace.grade.clipMotion
        var track = updated[keyPath: keyPath]
        if hasKeyframe(in: track, near: playhead) {
            track.removeKeyframe(near: playhead, tolerance: Self.keyframeTolerance)
            updated[keyPath: keyPath] = track
            workspace.setClipMotion(updated, label: "Remove \(channelTitle) Keyframe")
        } else {
            track.setKeyframe(
                at: playhead,
                value: currentValue,
                easing: ui.activeEasing,
                tolerance: Self.keyframeTolerance
            )
            updated[keyPath: keyPath] = track
            workspace.setClipMotion(updated, label: "Add \(channelTitle) Keyframe")
        }
    }

    private func applyEasingAtPlayhead(_ easing: KeyframeEasing) {
        let playhead = workspace.playhead
        var updated = workspace.grade.clipMotion
        let keyPaths: [WritableKeyPath<ClipMotion, KeyframedTrack>] = [
            \.scale, \.panX, \.panY, \.rotationDegrees, \.opacity,
        ]
        var changed = false
        for kp in keyPaths {
            var track = updated[keyPath: kp]
            for idx in track.keyframes.indices where abs(track.keyframes[idx].time - playhead) <= Self.keyframeTolerance {
                if track.keyframes[idx].easing != easing {
                    track.keyframes[idx].easing = easing
                    changed = true
                }
            }
            updated[keyPath: kp] = track
        }
        if changed {
            workspace.setClipMotion(updated, label: "Set Keyframe Easing")
        }
    }

    private func clearKeyframesAtPlayhead() {
        let playhead = workspace.playhead
        var updated = workspace.grade.clipMotion
        updated.scale.removeKeyframe(near: playhead, tolerance: Self.keyframeTolerance)
        updated.panX.removeKeyframe(near: playhead, tolerance: Self.keyframeTolerance)
        updated.panY.removeKeyframe(near: playhead, tolerance: Self.keyframeTolerance)
        updated.rotationDegrees.removeKeyframe(near: playhead, tolerance: Self.keyframeTolerance)
        updated.opacity.removeKeyframe(near: playhead, tolerance: Self.keyframeTolerance)
        if !updated.hasKeyframes {
            updated.preset = .none
        }
        workspace.setClipMotion(updated, label: "Clear Keyframes at Playhead")
    }

    // MARK: - Helpers & Metadata

    private static let orderedEasings: [KeyframeEasing] = [
        .smooth, .easeInOut, .easeIn, .easeOut, .linear, .hold,
    ]

    private static func channelValue(
        from sample: ClipMotionSample,
        keyPath: WritableKeyPath<ClipMotion, KeyframedTrack>
    ) -> Double {
        switch keyPath {
        case \.scale: sample.scale
        case \.panX: sample.panX
        case \.panY: sample.panY
        case \.rotationDegrees: sample.rotationDegrees
        case \.opacity: sample.opacity
        default: 0
        }
    }

    private static func symbol(for preset: ClipMotionPreset) -> String {
        switch preset {
        case .none: "nosign"
        case .kenBurnsIn: "plus.magnifyingglass"
        case .kenBurnsOut: "minus.magnifyingglass"
        case .driftLeft: "arrow.left"
        case .driftRight: "arrow.right"
        case .punchIn: "viewfinder"
        case .dynamicZoom: "arrow.up.left.and.arrow.down.right"
        case .followSubject: "person.crop.rectangle"
        }
    }

    private static func description(for preset: ClipMotionPreset) -> String {
        switch preset {
        case .none: "Remove clip motion keyframes and return to static framing."
        case .kenBurnsIn: "Smooth slow push-in across the length of the clip."
        case .kenBurnsOut: "Smooth slow pull-out across the length of the clip."
        case .driftLeft: "Gentle horizontal pan drifting left across the frame."
        case .driftRight: "Gentle horizontal pan drifting right across the frame."
        case .punchIn: "Fast emphasis punch-in at the current playhead."
        case .dynamicZoom: "Combined zoom and subtle diagonal camera drift."
        case .followSubject: "Solve smooth auto-reframe keyframes from a tracked subject mask layer."
        }
    }
}

import LuttyCore
import SwiftUI

/// Creative 9-effect Video FX library and per-span inspector (`Plan 111`).
/// Hosted inside `Video › Effects` (`video.fx`). Every mutation commits through `Workspace`
/// (`addVideoFXSpan`, `updateVideoFXSpan`, `removeVideoFXSpan`) so edits are undoable and recorded by Automation.
@MainActor
struct VideoFXControls: View {
    @ObservedObject var workspace: Workspace

    private static let keyframeTolerance: Double = 0.05
    private static let defaultSpanLength: Double = 2.5
    private static let fadeRange: ClosedRange<Double> = 0.0...2.0
    private static let posix = Locale(identifier: "en_US_POSIX")

    private var spans: [VideoFXSpan] {
        workspace.grade.videoFX
    }

    private var selectedSpan: VideoFXSpan? {
        if let id = workspace.selectedVideoFXID,
           let matched = spans.first(where: { $0.id == id }) {
            return matched
        }
        return spans.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            effectLibraryGrid
            freezePopMacroButton

            if spans.isEmpty {
                LuttyRowNote("Choose an effect above to add a time-ranged FX span at the playhead.")
            } else {
                LuttyDivider()
                activeSpansList
                if let active = selectedSpan {
                    LuttyDivider()
                    selectedSpanInspector(active)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    // MARK: - 9-Effect Creative FX Grid

    private var effectLibraryGrid: some View {
        let columns = [
            GridItem(.flexible(), spacing: 6),
            GridItem(.flexible(), spacing: 6),
        ]
        return LazyVGrid(columns: columns, spacing: 6) {
            ForEach(VideoFXKind.allCases, id: \.self) { kind in
                let activeCount = spans.filter { $0.kind == kind && $0.enabled }.count
                Button {
                    addFXSpan(kind)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: Self.symbol(for: kind))
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(activeCount > 0 ? LuttyTheme.accent : LuttyTheme.secondary)
                            .frame(width: 16)
                        Text(kind.displayName)
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 2)
                        if activeCount > 0 {
                            Text("\(activeCount)")
                                .font(LuttyTheme.microFont.weight(.semibold).monospacedDigit())
                                .foregroundStyle(LuttyTheme.accent)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(LuttyTheme.accent.opacity(0.14), in: Capsule())
                        }
                    }
                    .padding(.horizontal, 8)
                    .frame(minHeight: LuttyTheme.actionMinSize, alignment: .leading)
                    .background {
                        LuttyTheme.optionSurface(selected: activeCount > 0, cornerRadius: LuttyTheme.fieldCornerRadius)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add \(kind.displayName)")
                .accessibilityHint(Self.description(for: kind))
                .accessibilityIdentifier("lutty.video.fx.tile.\(kind.rawValue)")
                .optionTooltip("Add \(kind.displayName)", detail: Self.description(for: kind))
                .tutorialTarget(.addVideoFX(kind))
            }
        }
    }

    // MARK: - 1-Click Freeze-Frame Pop Macro

    private var freezePopMacroButton: some View {
        let canFreeze = workspace.canInsertFreezeFrame
        let holdSeconds = max(0.5, LuttySettings.shared.freezeFrameDefaultSeconds)
        return LuttyIconButton(
            title: "Insert Freeze + Pop at Playhead",
            systemImage: "snowflake",
            detail: workspace.freezeUnavailableReason
                ?? "Hold the current frame for \(LuttyTimeFormat.seconds(holdSeconds)) and attach a Freeze Pop effect at the playhead.",
            showsTitle: true
        ) {
            insertFreezePopMacro()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(!canFreeze)
        .accessibilityIdentifier("lutty.video.fx.freezePopMacro")
    }

    // MARK: - Active FX Span List

    private var activeSpansList: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyGroupLabel(spans.count == 1 ? "Active Effect" : "Active Effects (\(spans.count))")
            VStack(alignment: .leading, spacing: 6) {
                ForEach(spans) { span in
                    spanListRow(span)
                }
            }
        }
    }

    private func spanListRow(_ span: VideoFXSpan) -> some View {
        let isSelected = selectedSpan?.id == span.id
        let rangeLabel = Self.timeRangeReadout(for: span)
        return HStack(spacing: 6) {
            Toggle(
                "Enable \(span.kind.displayName)",
                isOn: Binding(
                    get: { span.enabled },
                    set: { nextEnabled in
                        var updated = span
                        updated.enabled = nextEnabled
                        workspace.updateVideoFXSpan(
                            updated,
                            label: nextEnabled ? "Enable \(span.kind.displayName)" : "Disable \(span.kind.displayName)"
                        )
                    }
                )
            )
            .labelsHidden()
            .toggleStyle(.checkbox)
            .accessibilityLabel("Enable \(span.kind.displayName)")
            .optionTooltip(
                span.enabled ? "Disable \(span.kind.displayName)" : "Enable \(span.kind.displayName)",
                detail: "Toggle this effect span on or off without removing it."
            )

            Image(systemName: Self.symbol(for: span.kind))
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(span.kind.displayName)
                    .font(LuttyTheme.secondaryFont.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(span.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                    .lineLimit(1)
                Text(rangeLabel)
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                workspace.removeVideoFXSpan(id: span.id)
            } label: {
                Image(systemName: "xmark")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(span.kind.displayName)")
            .optionTooltip("Remove \(span.kind.displayName)", detail: "Remove this video FX span from the clip.")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            LuttyTheme.optionSurface(selected: isSelected, cornerRadius: LuttyTheme.fieldCornerRadius)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            workspace.selectedVideoFXID = span.id
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(span.kind.displayName), \(rangeLabel)")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityAction {
            workspace.selectedVideoFXID = span.id
        }
        .accessibilityIdentifier("lutty.video.fx.row.\(span.id.uuidString)")
    }

    // MARK: - Selected FX Span Inspector

    private func selectedSpanInspector(_ span: VideoFXSpan) -> some View {
        let playhead = workspace.playhead
        let currentIntensity = currentIntensityValue(for: span, at: playhead)
        let hasKeyframeHere = hasIntensityKeyframe(in: span, near: playhead)
        let keyframeTimes = span.intensityTrack.times
        let prevKeyframe = keyframeTimes.last(where: { $0 < playhead - Self.keyframeTolerance })
        let nextKeyframe = keyframeTimes.first(where: { $0 > playhead + Self.keyframeTolerance })
        let isWholeClip = span.startTime == nil && span.endTime == nil

        return VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            HStack(spacing: 6) {
                LuttyGroupLabel(span.kind.displayName)
                Spacer(minLength: 4)
                if !keyframeTimes.isEmpty {
                    Text(keyframeTimes.count == 1 ? "1 keyframe" : "\(keyframeTimes.count) keyframes")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.accent)
                }
            }

            // Intensity slider paired with keyframe diamond toggle
            HStack(alignment: .bottom, spacing: 6) {
                LuttySlider(
                    title: "Intensity",
                    value: Binding(
                        get: { currentIntensityValue(for: span, at: workspace.playhead) },
                        set: { nextVal in
                            updateIntensity(for: span, to: nextVal)
                        }
                    ),
                    range: VideoFXSpan.intensityRange,
                    step: 0.02,
                    readout: "\(Int((currentIntensity * 100).rounded()))%",
                    resetTo: 0.6,
                    accessibilityTitle: "\(span.kind.displayName) intensity",
                    isOverridden: !keyframeTimes.isEmpty,
                    defaultLabel: "60%",
                    onEditingChanged: workspace.sliderEditing
                )

                Button {
                    toggleIntensityKeyframe(for: span)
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
                .accessibilityLabel("Toggle \(span.kind.displayName) intensity keyframe at playhead")
                .accessibilityValue(hasKeyframeHere ? "Keyframe set" : "No keyframe")
                .accessibilityIdentifier("lutty.video.fx.intensityKeyframe")
                .optionTooltip(
                    hasKeyframeHere ? "Remove Intensity Keyframe" : "Add Intensity Keyframe",
                    detail: hasKeyframeHere
                        ? "Remove the intensity keyframe at the current playhead."
                        : "Add an intensity keyframe at the current playhead to animate effect strength over time."
                )
            }
            .tutorialTarget(.videoFXIntensity)

            // Prev / Next Keyframe jump buttons when intensityTrack has keyframes
            if !keyframeTimes.isEmpty {
                HStack(spacing: 6) {
                    Button {
                        if let prevKeyframe {
                            workspace.scrub(to: prevKeyframe, precise: true)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left")
                                .font(LuttyTheme.captionFont.weight(.semibold))
                            Text("Prev Keyframe")
                                .font(LuttyTheme.captionFont.weight(.medium))
                        }
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .disabled(prevKeyframe == nil)
                    .accessibilityLabel("Previous intensity keyframe")
                    .optionTooltip("Previous Keyframe", detail: "Jump the playhead to the previous intensity keyframe.")

                    Button {
                        if let nextKeyframe {
                            workspace.scrub(to: nextKeyframe, precise: true)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Next Keyframe")
                                .font(LuttyTheme.captionFont.weight(.medium))
                            Image(systemName: "chevron.right")
                                .font(LuttyTheme.captionFont.weight(.semibold))
                        }
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .disabled(nextKeyframe == nil)
                    .accessibilityLabel("Next intensity keyframe")
                    .optionTooltip("Next Keyframe", detail: "Jump the playhead to the next intensity keyframe.")

                    Spacer(minLength: 0)
                }
            }

            // Rate slider for rate-driven FX kinds
            if Self.isRateDriven(span.kind) {
                LuttySlider(
                    title: "Rate",
                    value: Binding(
                        get: { span.clampedRate },
                        set: { nextRate in
                            var updated = span
                            updated.rate = nextRate
                            workspace.updateVideoFXSpan(updated, control: "rate")
                        }
                    ),
                    range: VideoFXSpan.rateRange,
                    step: 0.1,
                    readout: String(format: "%.1f×", locale: Self.posix, span.clampedRate),
                    resetTo: 1.0,
                    accessibilityTitle: "\(span.kind.displayName) rate",
                    defaultLabel: "1.0×",
                    onEditingChanged: workspace.sliderEditing
                )
            }

            // Blur Style picker for `.blur`
            if span.kind == .blur {
                LuttyFormRow("Blur Style", field: true) {
                    LuttySegments(
                        title: "Blur style",
                        selection: Binding(
                            get: { span.blurStyle },
                            set: { nextStyle in
                                var updated = span
                                updated.blurStyle = nextStyle
                                workspace.updateVideoFXSpan(updated, label: "Set Blur Style")
                            }
                        ),
                        choices: VideoBlurStyle.allCases.map { LuttyChoice($0, $0.displayName) },
                        showsTitle: true,
                        detail: { style in
                            switch style {
                            case .gaussian: "Soft uniform blur across the whole frame."
                            case .directional: "Motion-streaked horizontal blur."
                            case .radial: "Zoom-burst radial blur radiating from the centre."
                            }
                        }
                    )
                }
            }

            // Timing controls
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                LuttyGroupLabel("Timing")

                Toggle(
                    "Whole Clip",
                    isOn: Binding(
                        get: { isWholeClip },
                        set: { whole in
                            setWholeClip(whole, for: span)
                        }
                    )
                )
                .font(LuttyTheme.secondaryFont)
                .accessibilityLabel("Apply \(span.kind.displayName) to whole clip")
                .accessibilityIdentifier("lutty.video.fx.wholeClip")
                .optionTooltip(
                    "Whole Clip",
                    detail: "Apply this effect from the start to the end of the clip instead of a timed range."
                )

                if !isWholeClip {
                    let startVal = span.startTime ?? 0
                    let endVal = span.endTime ?? max(startVal, workspace.duration)

                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Start")
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                            Text(LuttyTimeFormat.tenths(startVal))
                                .font(LuttyTheme.secondaryFont.monospacedDigit())
                                .foregroundStyle(LuttyTheme.primary)
                        }
                        Spacer(minLength: 4)
                        Button("Start = Playhead") {
                            setStartToPlayhead(for: span)
                        }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .disabled(workspace.duration <= 0)
                        .accessibilityLabel("Set effect start to playhead")
                        .optionTooltip("Start = Playhead", detail: "Move the start of this FX span to the current playhead.")
                    }

                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("End")
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                            Text(LuttyTimeFormat.tenths(endVal))
                                .font(LuttyTheme.secondaryFont.monospacedDigit())
                                .foregroundStyle(LuttyTheme.primary)
                        }
                        Spacer(minLength: 4)
                        Button("End = Playhead") {
                            setEndToPlayhead(for: span)
                        }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .disabled(workspace.duration <= 0)
                        .accessibilityLabel("Set effect end to playhead")
                        .optionTooltip("End = Playhead", detail: "Move the end of this FX span to the current playhead.")
                    }

                    LuttySlider(
                        title: "Fade In",
                        value: Binding(
                            get: { min(Self.fadeRange.upperBound, max(0, span.fadeIn)) },
                            set: { nextFade in
                                var updated = span
                                updated.fadeIn = nextFade
                                workspace.updateVideoFXSpan(updated, label: "Adjust \(span.kind.displayName) Fade In",
                                                            control: "fadeIn")
                            }
                        ),
                        range: Self.fadeRange,
                        step: 0.05,
                        readout: LuttyTimeFormat.seconds(span.fadeIn, decimals: 2),
                        resetTo: 0.25,
                        accessibilityTitle: "\(span.kind.displayName) fade in",
                        defaultLabel: "0.25s",
                        onEditingChanged: workspace.sliderEditing
                    )

                    LuttySlider(
                        title: "Fade Out",
                        value: Binding(
                            get: { min(Self.fadeRange.upperBound, max(0, span.fadeOut)) },
                            set: { nextFade in
                                var updated = span
                                updated.fadeOut = nextFade
                                workspace.updateVideoFXSpan(updated, label: "Adjust \(span.kind.displayName) Fade Out",
                                                            control: "fadeOut")
                            }
                        ),
                        range: Self.fadeRange,
                        step: 0.05,
                        readout: LuttyTimeFormat.seconds(span.fadeOut, decimals: 2),
                        resetTo: 0.25,
                        accessibilityTitle: "\(span.kind.displayName) fade out",
                        defaultLabel: "0.25s",
                        onEditingChanged: workspace.sliderEditing
                    )
                }
            }
        }
    }

    // MARK: - Actions

    private func addFXSpan(_ kind: VideoFXKind) {
        let dur = workspace.duration
        let startTime: Double?
        let endTime: Double?
        if dur > 0 {
            let clampedStart = min(max(0, workspace.playhead), max(0, dur - 0.2))
            let clampedEnd = min(dur, clampedStart + Self.defaultSpanLength)
            startTime = clampedStart
            endTime = max(clampedStart + 0.2, clampedEnd)
        } else {
            startTime = nil
            endTime = nil
        }
        let span = VideoFXSpan(
            kind: kind,
            enabled: true,
            intensity: 0.6,
            rate: 1.0,
            seed: UInt32.random(in: 1...UInt32.max),
            startTime: startTime,
            endTime: endTime
        )
        workspace.addVideoFXSpan(span)
    }

    private func insertFreezePopMacro() {
        guard workspace.canInsertFreezeFrame else { return }
        let holdSeconds = max(0.5, LuttySettings.shared.freezeFrameDefaultSeconds)
        let start = max(0, workspace.playhead)
        let span = VideoFXSpan(
            kind: .freezePop,
            enabled: true,
            intensity: 0.8,
            rate: 1.0,
            seed: UInt32.random(in: 1...UInt32.max),
            startTime: start,
            endTime: start + holdSeconds,
            fadeIn: 0.0,
            fadeOut: min(0.35, holdSeconds * 0.25)
        )
        workspace.addVideoFXSpan(span)
        workspace.insertFreezeFrame(seconds: holdSeconds)
    }

    private func currentIntensityValue(for span: VideoFXSpan, at time: Double) -> Double {
        let raw = span.intensityTrack.isEmpty
            ? span.intensity
            : span.intensityTrack.evaluate(at: time, defaultValue: span.intensity)
        return raw.isFinite ? min(1.0, max(0.0, raw)) : 0.6
    }

    private func hasIntensityKeyframe(in span: VideoFXSpan, near time: Double) -> Bool {
        span.intensityTrack.keyframes.contains { abs($0.time - time) <= Self.keyframeTolerance }
    }

    private func updateIntensity(for span: VideoFXSpan, to value: Double) {
        let clamped = min(1.0, max(0.0, value))
        var updated = span
        updated.intensity = clamped
        if !updated.intensityTrack.isEmpty {
            let existingEasing = updated.intensityTrack.keyframes
                .min(by: { abs($0.time - workspace.playhead) < abs($1.time - workspace.playhead) })
                .flatMap { abs($0.time - workspace.playhead) <= Self.keyframeTolerance ? $0.easing : nil }
                ?? .smooth
            updated.intensityTrack.setKeyframe(
                at: workspace.playhead,
                value: clamped,
                easing: existingEasing,
                tolerance: Self.keyframeTolerance
            )
        }
        workspace.updateVideoFXSpan(updated, control: "intensity")
    }

    private func toggleIntensityKeyframe(for span: VideoFXSpan) {
        var updated = span
        let playhead = workspace.playhead
        if hasIntensityKeyframe(in: span, near: playhead) {
            updated.intensityTrack.removeKeyframe(near: playhead, tolerance: Self.keyframeTolerance)
            workspace.updateVideoFXSpan(updated, label: "Remove \(span.kind.displayName) Keyframe")
        } else {
            let value = currentIntensityValue(for: span, at: playhead)
            updated.intensityTrack.setKeyframe(
                at: playhead,
                value: value,
                easing: .smooth,
                tolerance: Self.keyframeTolerance
            )
            workspace.updateVideoFXSpan(updated, label: "Add \(span.kind.displayName) Keyframe")
        }
    }

    private func setWholeClip(_ whole: Bool, for span: VideoFXSpan) {
        var updated = span
        if whole {
            updated.startTime = nil
            updated.endTime = nil
        } else {
            let dur = max(0.2, workspace.duration)
            let start = min(max(0, workspace.playhead), max(0, dur - 0.2))
            let end = min(dur, start + Self.defaultSpanLength)
            updated.startTime = start
            updated.endTime = max(start + 0.2, end)
        }
        workspace.updateVideoFXSpan(updated, label: whole ? "Apply \(span.kind.displayName) to Whole Clip" : "Set \(span.kind.displayName) Time Range")
    }

    private func setStartToPlayhead(for span: VideoFXSpan) {
        guard workspace.duration > 0 else { return }
        var updated = span
        let currentEnd = span.endTime ?? workspace.duration
        let nextStart = min(max(0, workspace.playhead), max(0, currentEnd - 0.2))
        updated.startTime = nextStart
        if updated.endTime == nil {
            updated.endTime = currentEnd
        }
        workspace.updateVideoFXSpan(updated, label: "Set \(span.kind.displayName) Start")
    }

    private func setEndToPlayhead(for span: VideoFXSpan) {
        guard workspace.duration > 0 else { return }
        var updated = span
        let currentStart = span.startTime ?? 0
        let nextEnd = max(min(workspace.duration, workspace.playhead), min(workspace.duration, currentStart + 0.2))
        if updated.startTime == nil {
            updated.startTime = currentStart
        }
        updated.endTime = nextEnd
        workspace.updateVideoFXSpan(updated, label: "Set \(span.kind.displayName) End")
    }

    // MARK: - Formatting & Metadata

    private static func isRateDriven(_ kind: VideoFXKind) -> Bool {
        switch kind {
        case .cameraShake, .zoomPulse, .lightLeak, .vhsRetro, .glitch, .glowPulse:
            true
        case .prismSplit, .blur, .freezePop:
            false
        }
    }

    private static func timeRangeReadout(for span: VideoFXSpan) -> String {
        guard span.startTime != nil || span.endTime != nil else {
            return "Whole Clip"
        }
        let startText = span.startTime.map { LuttyTimeFormat.tenths($0) } ?? "0:00.0"
        let endText = span.endTime.map { LuttyTimeFormat.tenths($0) } ?? "End"
        return "\(startText)–\(endText)"
    }

    private static func symbol(for kind: VideoFXKind) -> String {
        switch kind {
        case .cameraShake: "waveform.path"
        case .zoomPulse: "plus.magnifyingglass"
        case .lightLeak: "sun.max.fill"
        case .prismSplit: "camera.filters"
        case .blur: "aqi.medium"
        case .vhsRetro: "tv"
        case .glitch: "bolt.horizontal.fill"
        case .glowPulse: "sparkles"
        case .freezePop: "snowflake"
        }
    }

    private static func description(for kind: VideoFXKind) -> String {
        switch kind {
        case .cameraShake: "Add organic handheld camera shake folded into the frame transform."
        case .zoomPulse: "Add a rhythmic punch-in zoom pulse at the playhead."
        case .lightLeak: "Add a warm cinematic film-burn light leak sweep."
        case .prismSplit: "Add chromatic RGB prism separation towards frame edges."
        case .blur: "Add a Gaussian, directional, or radial blur span."
        case .vhsRetro: "Add retro VHS chroma bleed, scanlines, and tracking grain."
        case .glitch: "Add seeded horizontal slice and RGB channel glitch hits."
        case .glowPulse: "Add a soft highlight bloom and halation pulse."
        case .freezePop: "Add an energetic zoom-pop and flash treatment ideal for freeze frames."
        }
    }
}

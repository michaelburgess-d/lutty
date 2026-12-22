import LuttyCore
import QuartzCore
import SwiftUI

/// Stereo signal view for the bottom of the Audio inspector.
///
/// The scrolling scope and overview draw `Workspace.audioWaveform` (per-bin timeline peaks for
/// visual navigation). The peak meters on the right read live post-processing output levels from
/// `Workspace.audioPlaybackSession` (after EQ, gain, normalization, denoise, and the limiter).
struct AudioVisualizer: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var clock = AudioVisualizerClock()
    @StateObject private var meterState = AudioLiveMeterState()

    var body: some View {
        let edits = workspace.grade.audio
        let transportRunning = workspace.playing && !workspace.scrubbing
        let active = workspace.playing || workspace.scrubbing
        let waveform = edits.removed ? nil : workspace.audioWaveform
        let mono = (waveform?.channelCount ?? workspace.audioChannelCount) == 1
        let hasAudio = waveform != nil || workspace.audioPlaybackSession != nil
        // Read here while idle, because the schedule stops then and a paused seek must still redraw.
        let idlePlayhead = active ? nil : workspace.playhead
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Source Waveform")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .optionTooltip("Source Waveform",
                                   detail: "Original recording, before Gain, Normalise and Cleanup.")
                Spacer(minLength: 4)
                Text("Output")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .optionTooltip("Output",
                                   detail: "Live post-processing output level, after Gain, Normalise, Equaliser and Cleanup.")
            }
            TimelineView(AudioVisualizerSchedule(live: active && hasAudio)) { context in
                let rate = transportRunning && workspace.speed > 0 && workspace.speed <= 3 ? workspace.speed : nil
                let metering = rate != nil && !edits.muted && !edits.removed
                let meter = meterState.sample(
                    reading: metering ? workspace.audioPlaybackSession?.pollMeter() : nil,
                    playing: metering
                )
                AudioVisualizerCanvas(
                    waveform: waveform,
                    time: clock.time(raw: idlePlayhead ?? workspace.playhead, at: context.date, rate: rate, duration: workspace.duration),
                    duration: workspace.duration,
                    active: active,
                    leftMuted: edits.muted || edits.leftMuted || (mono && edits.rightMuted),
                    rightMuted: edits.muted || edits.rightMuted || (mono && edits.leftMuted),
                    liveMeter: meter)
                    .equatable()
            }
            .frame(minHeight: 84, idealHeight: 116, maxHeight: 116)
            .accessibilityElement()
            .accessibilityLabel("Source Waveform and Output Meter")
            .accessibilityValue(accessibilityValue(edits: edits, waveform: waveform))
            .allowsHitTesting(false)
        }
    }

    private func accessibilityValue(edits: AudioEdits, waveform: StereoWaveform?) -> String {
        if edits.removed { return "Audio removed" }
        if workspace.audioChannelCount == 0, workspace.audioWaveform == nil {
            return workspace.audioLaneStatus.isEmpty ? "No audio" : workspace.audioLaneStatus
        }
        guard let waveform else { return workspace.audioLaneStatus.isEmpty ? "Reading audio" : workspace.audioLaneStatus }
        let layout = switch waveform.channelCount {
        case 1: "Mono"
        case 2: "Stereo"
        default: "\(waveform.channelCount)-channel"
        }
        return "\(layout) waveform, \(workspace.playing ? "playing" : "paused")"
    }
}

/// Compact two-bar post-processing output meter (~13 pt bars) placed inside Loudness beside Gain / Trim (`UX-076`).
/// Reuses `AudioVisualizerSchedule` (30 Hz playing, stopped when idle) and `AudioVisualizerCanvas` meter drawing, holding
/// the last peak while paused so cause (Gain / Normalise) and effect share one screen.
struct CompactAudioOutputMeter: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var meterState = AudioLiveMeterState(holdPeakWhenPaused: true)

    var body: some View {
        let edits = workspace.grade.audio
        let transportRunning = workspace.playing && !workspace.scrubbing
        let active = workspace.playing || workspace.scrubbing
        let hasAudio = workspace.audioWaveform != nil || workspace.audioPlaybackSession != nil
        let silenced = edits.muted || edits.removed
        TimelineView(AudioVisualizerSchedule(live: active && hasAudio)) { _ in
            let rate = transportRunning && workspace.speed > 0 && workspace.speed <= 3 ? workspace.speed : nil
            let metering = rate != nil && !silenced
            let meter = meterState.sample(
                reading: metering ? workspace.audioPlaybackSession?.pollMeter() : nil,
                playing: metering
            )
            CompactAudioOutputMeterCanvas(liveMeter: meter)
                .equatable()
        }
        .frame(width: 21, height: 34)
        .onChange(of: workspace.selection) { meterState.reset() }
        .onChange(of: silenced) { _, isSilenced in if isSilenced { meterState.reset() } }
        .accessibilityElement()
        .accessibilityLabel("Output level")
        .accessibilityValue(silenced ? "Muted" : (workspace.playing ? "Live output level" : "Holding last peak"))
        .optionTooltip("Output Level",
                       detail: "Live post-processing output level after Gain, Normalise, Equaliser and Cleanup. Holds the last peak when paused.")
    }
}

private struct CompactAudioOutputMeterCanvas: View, Equatable {
    let liveMeter: AudioVisualizerCanvas.LiveMeter

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            let insetX: CGFloat = 4
            let insetY: CGFloat = 4
            let rect = CGRect(x: insetX, y: insetY, width: max(6, size.width - insetX * 2),
                              height: max(12, size.height - insetY * 2))
            AudioVisualizerCanvas.drawMeterBars(in: &context, rect: rect, liveMeter: liveMeter,
                                                showReferenceTicks: false)
        }
        .background(AudioVisualizerCanvas.panelColor, in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
        .overlay(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).strokeBorder(LuttyTheme.divider))
        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
    }
}

/// Ballistics and peak-hold state for the live post-processing output meters.
private final class AudioLiveMeterState: ObservableObject {
    private let holdPeakWhenPaused: Bool
    private var leftLevel = 0.0
    private var rightLevel = 0.0
    private var leftHold = 0.0
    private var rightHold = 0.0
    private var leftHoldTime = 0.0
    private var rightHoldTime = 0.0
    private var limitingUntil = 0.0
    private var clippedUntil = 0.0
    private var lastTick = 0.0
    /// Redraws a paused meter, whose timeline no longer ticks.
    @Published private var resets = 0

    init(holdPeakWhenPaused: Bool = false) {
        self.holdPeakWhenPaused = holdPeakWhenPaused
    }

    func reset() {
        leftLevel = 0
        rightLevel = 0
        leftHold = 0
        rightHold = 0
        leftHoldTime = 0
        rightHoldTime = 0
        limitingUntil = 0
        clippedUntil = 0
        lastTick = 0
        resets &+= 1
    }

    func sample(reading: AudioMeterReading?, playing: Bool) -> AudioVisualizerCanvas.LiveMeter {
        let now = CACurrentMediaTime()
        let dt = lastTick > 0 ? min(0.1, max(0, now - lastTick)) : 1.0 / 30.0
        lastTick = now

        if playing, let reading, now - reading.timestamp < 0.25 {
            let l = AudioVisualizerCanvas.display(reading.leftPeak)
            let r = AudioVisualizerCanvas.display(reading.rightPeak)
            leftLevel = max(l, max(0, leftLevel - dt * 0.55))
            rightLevel = max(r, max(0, rightLevel - dt * 0.55))
            if leftLevel >= leftHold {
                leftHold = leftLevel
                leftHoldTime = now
            } else if now - leftHoldTime > 1.5 {
                leftHold = max(leftLevel, leftHold - dt * 0.35)
            }
            if rightLevel >= rightHold {
                rightHold = rightLevel
                rightHoldTime = now
            } else if now - rightHoldTime > 1.5 {
                rightHold = max(rightLevel, rightHold - dt * 0.35)
            }
            if reading.limiting { limitingUntil = now + 0.8 }
            if reading.clipped { clippedUntil = now + 1.5 }
        } else {
            let decay = dt * 1.4
            leftLevel = max(0, leftLevel - decay)
            rightLevel = max(0, rightLevel - decay)
            if !holdPeakWhenPaused {
                leftHold = max(leftLevel, leftHold - decay)
                rightHold = max(rightLevel, rightHold - decay)
            }
            if !playing {
                limitingUntil = 0
                clippedUntil = 0
            }
        }
        return AudioVisualizerCanvas.LiveMeter(
            leftLevel: leftLevel,
            rightLevel: rightLevel,
            leftHold: leftHold,
            rightHold: rightHold,
            limiting: now < limitingUntil,
            clipped: now < clippedUntil
        )
    }
}

/// Smooths the 15 Hz player time observer into per-frame motion while playback runs.
private final class AudioVisualizerClock: ObservableObject {
    private var anchor = -1.0
    private var anchorDate = Date.distantPast

    func time(raw: Double, at date: Date, rate: Double?, duration: Double) -> Double {
        if raw != anchor {
            anchor = raw
            anchorDate = date
        }
        guard let rate else { return raw }
        // Extrapolate at most a little past the last observed time so a stall never runs ahead.
        let elapsed = min(0.12, max(0, date.timeIntervalSince(anchorDate)))
        return min(duration, raw + elapsed * rate)
    }
}

/// 30 Hz while playing or scrubbing. Otherwise a slow tick until the meters have fallen, then none.
private struct AudioVisualizerSchedule: TimelineSchedule {
    let live: Bool
    /// `AudioLiveMeterState` drops a stopped meter by 1.4 a second and counts at most 0.1 s per tick, so a full
    /// meter reaches zero in 8 ticks.
    private static let idleTicks = 12

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        let interval = live && mode == .normal ? 1.0 / 30 : 0.25
        var next = startDate
        var remaining = live ? Int.max : Self.idleTicks
        return AnyIterator {
            guard remaining > 0 else { return nil }
            remaining -= 1
            defer { next += interval }
            return next
        }
    }
}

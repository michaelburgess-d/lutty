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
                    time: clock.time(raw: workspace.playhead, at: context.date, rate: rate, duration: workspace.duration),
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
/// Reuses `AudioVisualizerSchedule` (30 Hz playing, 4 Hz idle) and `AudioVisualizerCanvas` meter drawing, holding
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

/// 30 Hz while playing or scrubbing; a slow tick otherwise so paused seeks still land.
/// Idle ticks are cheap because the canvas is `Equatable` and skips unchanged redraws.
private struct AudioVisualizerSchedule: TimelineSchedule {
    let live: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        let interval = live && mode == .normal ? 1.0 / 30 : 0.25
        var next = startDate
        return AnyIterator {
            defer { next += interval }
            return next
        }
    }
}

struct AudioVisualizerCanvas: View, Equatable {
    struct LiveMeter: Equatable {
        let leftLevel: Double
        let rightLevel: Double
        let leftHold: Double
        let rightHold: Double
        let limiting: Bool
        let clipped: Bool
    }

    let waveform: StereoWaveform?
    let time: Double
    let duration: Double
    let active: Bool
    let leftMuted: Bool
    let rightMuted: Bool
    let liveMeter: LiveMeter

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.time == rhs.time && lhs.duration == rhs.duration && lhs.active == rhs.active &&
            lhs.leftMuted == rhs.leftMuted && lhs.rightMuted == rhs.rightMuted &&
            lhs.liveMeter == rhs.liveMeter &&
            lhs.waveform?.channelCount == rhs.waveform?.channelCount &&
            lhs.waveform?.left == rhs.waveform?.left && lhs.waveform?.right == rhs.waveform?.right
    }

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            draw(in: &context, size: size)
        }
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
        .overlay(RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius).strokeBorder(.white.opacity(0.07)))
        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
    }

    static var panelColor: Color { Palette.panel }

    // MARK: Layout

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        let inset: CGFloat = 8
        let meterWidth: CGFloat = 13
        let overviewHeight: CGFloat = min(14, max(8, size.height * 0.12))
        let content = CGRect(x: inset, y: inset, width: size.width - inset * 2, height: size.height - inset * 2)
        guard content.width > 40, content.height > 30 else { return }
        let main = CGRect(x: content.minX, y: content.minY,
                          width: content.width - meterWidth - 10,
                          height: content.height - overviewHeight - 7)
        let meters = CGRect(x: main.maxX + 10, y: main.minY, width: meterWidth, height: main.height)
        let overview = CGRect(x: main.minX, y: main.maxY + 7, width: main.width, height: overviewHeight)

        let channels = channelData()
        context.drawLayer { layer in
            drawScope(in: &layer, rect: main, channels: channels)
            // Erase the scrolling edges so the signal fades out into the panel.
            let fade = min(36, main.width * 0.12)
            layer.blendMode = .destinationOut
            layer.fill(Path(CGRect(x: main.minX - 1, y: main.minY - 1, width: fade + 1, height: main.height + 2)),
                       with: .linearGradient(Gradient(colors: [.black, .black.opacity(0)]),
                                             startPoint: CGPoint(x: main.minX, y: 0),
                                             endPoint: CGPoint(x: main.minX + fade, y: 0)))
            layer.fill(Path(CGRect(x: main.maxX - fade, y: main.minY - 1, width: fade + 1, height: main.height + 2)),
                       with: .linearGradient(Gradient(colors: [.black.opacity(0), .black]),
                                             startPoint: CGPoint(x: main.maxX - fade, y: 0),
                                             endPoint: CGPoint(x: main.maxX, y: 0)))
        }
        drawMeters(in: &context, rect: meters)
        drawOverview(in: &context, rect: overview, channels: channels)
    }

    private struct Channels {
        let left: [Float]
        let right: [Float]
        var count: Int { left.count }
    }

    private func channelData() -> Channels? {
        guard let waveform, !waveform.left.isEmpty, duration > 0 else { return nil }
        let right = waveform.channelCount > 1 && waveform.right.count == waveform.left.count ? waveform.right : waveform.left
        return Channels(left: waveform.left, right: right)
    }

    // MARK: Scrolling stereo scope

    private func drawScope(in context: inout GraphicsContext, rect: CGRect, channels: Channels?) {
        let center = rect.midY
        let halfHeight = rect.height / 2 - 1
        let playheadX = rect.minX + rect.width * 0.5

        var baseline = Path()
        baseline.move(to: CGPoint(x: rect.minX, y: center))
        baseline.addLine(to: CGPoint(x: rect.maxX, y: center))

        guard let channels else {
            context.stroke(baseline, with: .color(.white.opacity(0.12)), lineWidth: 1)
            return
        }

        let binSeconds = duration / Double(channels.count)
        let span = min(max(duration, 0.5), max(6, binSeconds * 48))
        let secondsPerPoint = span / Double(rect.width)
        let start = time - Double(playheadX - rect.minX) * secondsPerPoint

        drawGrid(in: &context, rect: rect, start: start, span: span, secondsPerPoint: secondsPerPoint)

        let step: CGFloat = 1.5
        var top: [CGPoint] = []
        var bottom: [CGPoint] = []
        top.reserveCapacity(Int(rect.width / step) + 2)
        bottom.reserveCapacity(top.capacity)
        var x = rect.minX
        while x <= rect.maxX + 0.01 {
            let t = start + Double(x - rect.minX) * secondsPerPoint
            let position = t / binSeconds - 0.5
            let l = Self.display(Self.sample(channels.left, at: position, inRange: t >= 0 && t <= duration))
            let r = Self.display(Self.sample(channels.right, at: position, inRange: t >= 0 && t <= duration))
            top.append(CGPoint(x: x, y: center - max(0.5, CGFloat(l) * halfHeight)))
            bottom.append(CGPoint(x: x, y: center + max(0.5, CGFloat(r) * halfHeight)))
            x += step
        }
        let leftShape = Self.envelope(top, center: center)
        let rightShape = Self.envelope(bottom, center: center)
        let pastRect = CGRect(x: rect.minX, y: rect.minY, width: playheadX - rect.minX, height: rect.height)
        let futureRect = CGRect(x: playheadX, y: rect.minY, width: rect.maxX - playheadX, height: rect.height)

        for (shape, outline, muted, upward) in [(leftShape.fill, leftShape.outline, leftMuted, true),
                                                (rightShape.fill, rightShape.outline, rightMuted, false)] {
            let edge = upward ? rect.minY : rect.maxY
            let gradient = Gradient(colors: muted ? [Palette.muted.opacity(0.5), Palette.muted.opacity(0.25)]
                                                  : [Palette.peak, Palette.body.opacity(0.62)])
            context.drawLayer { past in
                past.clip(to: Path(pastRect))
                past.fill(shape, with: .linearGradient(gradient, startPoint: CGPoint(x: 0, y: edge),
                                                       endPoint: CGPoint(x: 0, y: center)))
                past.stroke(outline, with: .color(muted ? Palette.muted.opacity(0.6) : Palette.rim), lineWidth: 1)
            }
            context.drawLayer { future in
                future.clip(to: Path(futureRect))
                future.fill(shape, with: .color(.white.opacity(muted ? 0.07 : 0.14)))
                future.stroke(outline, with: .color(.white.opacity(muted ? 0.1 : 0.24)), lineWidth: 1)
            }
        }
        context.stroke(baseline, with: .color(.black.opacity(0.55)), lineWidth: 1)

        var playhead = Path()
        playhead.move(to: CGPoint(x: playheadX, y: rect.minY))
        playhead.addLine(to: CGPoint(x: playheadX, y: rect.maxY))
        if active {
            context.stroke(playhead, with: .color(Palette.body.opacity(0.28)), lineWidth: 5)
        }
        context.stroke(playhead, with: .color(.white.opacity(active ? 0.95 : 0.7)), lineWidth: 1)
    }

    private func drawGrid(in context: inout GraphicsContext, rect: CGRect, start: Double, span: Double,
                          secondsPerPoint: Double) {
        let interval = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600].first { span / $0 <= 8 } ?? 1_200
        var grid = Path()
        var mark = (max(0, start) / interval).rounded(.up) * interval
        while mark <= min(duration, start + span) {
            let x = rect.minX + CGFloat((mark - start) / secondsPerPoint)
            grid.move(to: CGPoint(x: x, y: rect.minY + 2))
            grid.addLine(to: CGPoint(x: x, y: rect.maxY - 2))
            mark += interval
        }
        context.stroke(grid, with: .color(.white.opacity(0.045)), lineWidth: 1)
    }

    // MARK: Live post-processing output meters

    private func drawMeters(in context: inout GraphicsContext, rect: CGRect) {
        Self.drawMeterBars(in: &context, rect: rect, liveMeter: liveMeter, showReferenceTicks: true)
    }

    static func drawMeterBars(in context: inout GraphicsContext, rect: CGRect, liveMeter: LiveMeter,
                              showReferenceTicks: Bool) {
        let gap: CGFloat = 3
        let barWidth = (rect.width - gap) / 2
        let bars = [CGRect(x: rect.minX, y: rect.minY, width: barWidth, height: rect.height),
                    CGRect(x: rect.maxX - barWidth, y: rect.minY, width: barWidth, height: rect.height)]
        let segment: CGFloat = 3
        let segmentGap: CGFloat = 1

        let levels: [(level: Double, hold: Double)] = [
            (liveMeter.leftLevel, liveMeter.leftHold),
            (liveMeter.rightLevel, liveMeter.rightHold),
        ]

        for (index, bar) in bars.enumerated() {
            var y = bar.maxY - segment
            var unlit = Path()
            var lit = Path()
            let litHeight = CGFloat(levels[index].level) * bar.height
            while y >= bar.minY - 0.01 {
                let cell = CGRect(x: bar.minX, y: y, width: bar.width, height: segment)
                if bar.maxY - y <= litHeight + segment * 0.5, litHeight > 0 {
                    lit.addRoundedRect(in: cell, cornerSize: CGSize(width: 0.8, height: 0.8))
                } else {
                    unlit.addRoundedRect(in: cell, cornerSize: CGSize(width: 0.8, height: 0.8))
                }
                y -= segment + segmentGap
            }
            context.fill(unlit, with: .color(.white.opacity(0.06)))
            context.fill(lit, with: .linearGradient(Palette.meter, startPoint: CGPoint(x: 0, y: bar.maxY),
                                                    endPoint: CGPoint(x: 0, y: bar.minY)))
            let hold = levels[index].hold
            if hold > 0.02 {
                let holdY = max(bar.minY, bar.maxY - CGFloat(hold) * bar.height)
                context.fill(Path(CGRect(x: bar.minX, y: holdY, width: bar.width, height: 1.5)),
                             with: .color(Self.meterColor(at: hold)))
            }
        }

        // Latching clip / limiter-engaged cap at the top of the meters.
        if liveMeter.clipped || liveMeter.limiting {
            let capColor = liveMeter.clipped ? Palette.hot : Palette.warm
            let cap = CGRect(x: rect.minX, y: rect.minY - 3, width: rect.width, height: 2)
            context.fill(Path(cap), with: .color(capColor))
        }

        if showReferenceTicks {
            // Unlabelled reference ticks at -6, -12, -24 and -36 dBFS.
            var ticks = Path()
            for db in [-6.0, -12, -24, -36] {
                let y = rect.maxY - CGFloat(Self.display(db: db)) * rect.height
                ticks.move(to: CGPoint(x: rect.minX - 4, y: y))
                ticks.addLine(to: CGPoint(x: rect.minX - 1.5, y: y))
            }
            context.stroke(ticks, with: .color(.white.opacity(0.18)), lineWidth: 1)
        }
    }

    // MARK: Whole-file overview

    private func drawOverview(in context: inout GraphicsContext, rect: CGRect, channels: Channels?) {
        let center = rect.midY
        context.fill(Path(roundedRect: rect, cornerSize: CGSize(width: 2.5, height: 2.5)), with: .color(.white.opacity(0.03)))
        guard let channels else {
            var line = Path()
            line.move(to: CGPoint(x: rect.minX, y: center))
            line.addLine(to: CGPoint(x: rect.maxX, y: center))
            context.stroke(line, with: .color(.white.opacity(0.08)), lineWidth: 1)
            return
        }
        let half = rect.height / 2 - 0.5
        let columns = max(1, Int(rect.width / 2))
        var bars = Path()
        for column in 0..<columns {
            let from = column * channels.count / columns
            let to = max(from + 1, (column + 1) * channels.count / columns)
            var peak: Float = 0
            for bin in from..<min(to, channels.count) {
                peak = max(peak, leftMuted ? 0 : channels.left[bin], rightMuted ? 0 : channels.right[bin])
            }
            let h = max(0.5, CGFloat(Self.display(peak)) * half)
            let x = rect.minX + (CGFloat(column) + 0.5) * rect.width / CGFloat(columns)
            bars.move(to: CGPoint(x: x, y: center - h))
            bars.addLine(to: CGPoint(x: x, y: center + h))
        }
        let progress = CGFloat(min(1, max(0, time / duration)))
        let playedX = rect.minX + rect.width * progress
        context.drawLayer { layer in
            layer.clip(to: Path(CGRect(x: rect.minX, y: rect.minY, width: playedX - rect.minX, height: rect.height)))
            layer.stroke(bars, with: .color(Palette.body.opacity(0.8)), lineWidth: 1.2)
        }
        context.drawLayer { layer in
            layer.clip(to: Path(CGRect(x: playedX, y: rect.minY, width: rect.maxX - playedX, height: rect.height)))
            layer.stroke(bars, with: .color(.white.opacity(0.2)), lineWidth: 1.2)
        }
        // The slice shown in the scope above.
        let binSeconds = duration / Double(channels.count)
        let span = min(max(duration, 0.5), max(6, binSeconds * 48))
        let windowWidth = max(3, rect.width * CGFloat(span / duration))
        let window = CGRect(x: playedX - windowWidth / 2, y: rect.minY, width: windowWidth, height: rect.height)
            .intersection(rect)
        if !window.isNull, windowWidth < rect.width {
            context.fill(Path(roundedRect: window, cornerSize: CGSize(width: 2, height: 2)), with: .color(.white.opacity(0.07)))
        }
        context.fill(Path(CGRect(x: playedX - 0.5, y: rect.minY - 1, width: 1, height: rect.height + 2)),
                     with: .color(.white.opacity(0.85)))
    }

    // MARK: Signal math

    /// Linear interpolation between bin centres; zero outside the media.
    nonisolated static func sample(_ samples: [Float], at position: Double, inRange: Bool) -> Float {
        guard inRange, !samples.isEmpty, position.isFinite else { return 0 }
        let clamped = min(Double(samples.count - 1), max(0, position))
        let lower = Int(clamped.rounded(.down))
        let upper = min(samples.count - 1, lower + 1)
        let fraction = Float(clamped - Double(lower))
        return samples[lower] + (samples[upper] - samples[lower]) * fraction
    }

    nonisolated static let floorDB = -48.0

    /// Maps a linear sample peak to 0…1 on a dBFS scale with a -48 dB floor.
    nonisolated static func display(_ peak: Float) -> Double {
        guard peak > 0, peak.isFinite else { return 0 }
        return display(db: 20 * log10(Double(min(peak, 1))))
    }

    nonisolated static func display(db: Double) -> Double {
        min(1, max(0, (db - floorDB) / -floorDB))
    }

    nonisolated private static func meterColor(at level: Double) -> Color {
        if level >= display(db: -3) { return Palette.hot }
        if level >= display(db: -12) { return Palette.warm }
        return Palette.safe
    }

    private static func envelope(_ points: [CGPoint], center: CGFloat) -> (fill: Path, outline: Path) {
        guard let first = points.first, let last = points.last else { return (Path(), Path()) }
        var outline = Path()
        outline.move(to: first)
        for point in points.dropFirst() { outline.addLine(to: point) }
        var fill = outline
        fill.addLine(to: CGPoint(x: last.x, y: center))
        fill.addLine(to: CGPoint(x: first.x, y: center))
        fill.closeSubpath()
        return (fill, outline)
    }

    private enum Palette {
        static let panel = Color(.sRGB, red: 0.024, green: 0.025, blue: 0.031)
        static let peak = Color(.sRGB, red: 0.78, green: 0.87, blue: 1.0)
        static let body = Color(.sRGB, red: 0.30, green: 0.52, blue: 0.95)
        static let rim = Color(.sRGB, red: 0.86, green: 0.92, blue: 1.0).opacity(0.85)
        static let muted = Color(.sRGB, red: 0.55, green: 0.57, blue: 0.62)
        static let safe = Color(.sRGB, red: 0.33, green: 0.80, blue: 0.56)
        static let warm = Color(.sRGB, red: 0.93, green: 0.78, blue: 0.30)
        static let hot = Color(.sRGB, red: 1.0, green: 0.36, blue: 0.32)
        static var meter: Gradient {
            let warmStop = AudioVisualizerCanvas.display(db: -12)
            let hotStop = AudioVisualizerCanvas.display(db: -3)
            return Gradient(stops: [.init(color: safe, location: 0), .init(color: safe, location: warmStop - 0.04),
                                    .init(color: warm, location: warmStop), .init(color: warm, location: hotStop - 0.03),
                                    .init(color: hot, location: hotStop), .init(color: hot, location: 1)])
        }
    }
}

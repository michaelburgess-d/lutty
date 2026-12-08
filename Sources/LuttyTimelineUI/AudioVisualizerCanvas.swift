import CoreGraphics
import Foundation
import LuttyCore
import LuttyDesignSystem
import SwiftUI

package struct AudioVisualizerCanvas: View, Equatable {
    package struct LiveMeter: Equatable {
        package let leftLevel: Double
        package let rightLevel: Double
        package let leftHold: Double
        package let rightHold: Double
        package let limiting: Bool
        package let clipped: Bool

        package init(
            leftLevel: Double,
            rightLevel: Double,
            leftHold: Double,
            rightHold: Double,
            limiting: Bool,
            clipped: Bool
        ) {
            self.leftLevel = leftLevel
            self.rightLevel = rightLevel
            self.leftHold = leftHold
            self.rightHold = rightHold
            self.limiting = limiting
            self.clipped = clipped
        }
    }

    package let waveform: StereoWaveform?
    package let time: Double
    package let duration: Double
    package let active: Bool
    package let leftMuted: Bool
    package let rightMuted: Bool
    package let liveMeter: LiveMeter

    package init(
        waveform: StereoWaveform?,
        time: Double,
        duration: Double,
        active: Bool,
        leftMuted: Bool,
        rightMuted: Bool,
        liveMeter: LiveMeter
    ) {
        self.waveform = waveform
        self.time = time
        self.duration = duration
        self.active = active
        self.leftMuted = leftMuted
        self.rightMuted = rightMuted
        self.liveMeter = liveMeter
    }

    package nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.time == rhs.time && lhs.duration == rhs.duration && lhs.active == rhs.active &&
            lhs.leftMuted == rhs.leftMuted && lhs.rightMuted == rhs.rightMuted &&
            lhs.liveMeter == rhs.liveMeter &&
            lhs.waveform?.channelCount == rhs.waveform?.channelCount &&
            lhs.waveform?.left == rhs.waveform?.left && lhs.waveform?.right == rhs.waveform?.right
    }

    package var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            draw(in: &context, size: size)
        }
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
        .overlay(RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius).strokeBorder(LuttyTheme.divider))
        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
    }

    package static var panelColor: Color { Palette.panel }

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

    package static func drawMeterBars(in context: inout GraphicsContext, rect: CGRect, liveMeter: LiveMeter,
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
    package nonisolated static func sample(_ samples: [Float], at position: Double, inRange: Bool) -> Float {
        guard inRange, !samples.isEmpty, position.isFinite else { return 0 }
        let clamped = min(Double(samples.count - 1), max(0, position))
        let lower = Int(clamped.rounded(.down))
        let upper = min(samples.count - 1, lower + 1)
        let fraction = Float(clamped - Double(lower))
        return samples[lower] + (samples[upper] - samples[lower]) * fraction
    }

    package nonisolated static let floorDB = -48.0

    /// Maps a linear sample peak to 0…1 on a dBFS scale with a -48 dB floor.
    package nonisolated static func display(_ peak: Float) -> Double {
        guard peak > 0, peak.isFinite else { return 0 }
        return display(db: 20 * log10(Double(min(peak, 1))))
    }

    package nonisolated static func display(db: Double) -> Double {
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

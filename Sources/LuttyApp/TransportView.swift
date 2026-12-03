import LuttyCore
import SwiftUI

struct TransportView: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        HStack(spacing: 10) {
            Button(workspace.playing ? "Pause" : "Play",
                   systemImage: workspace.playing ? "pause.fill" : "play.fill", action: workspace.togglePlayback)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .frame(width: 26, height: 26)
                .help(workspace.playing ? "Pause" : "Play")
            TimelineControl(workspace: workspace)
                .sliderReset("Playhead", value: Binding(get: { workspace.playhead },
                    set: { workspace.scrub(to: $0, precise: true) }), to: 0)
            Text("\(timecode(workspace.playhead)) / \(timecode(workspace.duration))")
                .font(.system(size: 10, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityLabel("Playhead \(timecode(workspace.playhead)) of \(timecode(workspace.duration))")
            Divider().frame(height: 16)
            SpeedControl(speed: $workspace.speed)
                .sliderReset("Playback Speed", value: $workspace.speed, to: 1)
                .frame(minWidth: 150, idealWidth: 210, maxWidth: 210)
                .frame(height: 27)
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
    }

    private func timecode(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded(.down))
        return "\(tenths / 600):" + String(format: "%02d.%d", tenths / 10 % 60, tenths % 10)
    }
}

private struct TimelineControl: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 8)
            let time = workspace.duration > 0 ? workspace.playhead / workspace.duration : 0
            let position = width * min(1, max(0, time))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.16))
                    .frame(width: width, height: 3)
                Capsule().fill(Color.accentColor)
                    .frame(width: position, height: 3)
                Circle().fill(workspace.scrubbing ? Color.accentColor : .white)
                    .frame(width: 7, height: 7)
                    .offset(x: position - 3.5)
            }
            .padding(.leading, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !workspace.scrubbing { workspace.beginScrubbing() }
                    workspace.scrub(to: seconds(at: value.location.x, width: width))
                }
                .onEnded { value in
                    workspace.endScrubbing(at: seconds(at: value.location.x, width: width))
                })

        }
        .frame(minWidth: 70, maxWidth: .infinity)
        .frame(height: 25)
        .accessibilityLabel("Playhead")
        .accessibilityValue("\(workspace.playhead.formatted(.number.precision(.fractionLength(2)))) seconds")
        .accessibilityAdjustableAction { direction in
            let increment = max(0.1, workspace.duration / 100)
            let next = workspace.playhead + (direction == .increment ? increment : -increment)
            if direction == .increment || direction == .decrement { workspace.scrub(to: next, precise: true) }
        }
        .help("Drag or click to scrub")
    }

    private func seconds(at x: CGFloat, width: CGFloat) -> Double {
        min(1, max(0, (x - 4) / width)) * workspace.duration
    }
}

private struct SpeedControl: View {
    @Binding var speed: Double
    private let rates = PlaybackRates.forward
    private let captions = ["0.1×", "0.33×", "1×", "1.5×", "2×", "3×"]

    var body: some View {
        GeometryReader { geometry in
            let inset = 15.0
            let width = max(1, geometry.size.width - 2 * inset)
            let step = width / Double(rates.count - 1)
            let selected = rates.firstIndex(of: speed)
            ZStack {
                Capsule().fill(.white.opacity(0.18))
                    .frame(width: width, height: 2)
                    .position(x: geometry.size.width / 2, y: 8)
                ForEach(rates.indices, id: \.self) { index in
                    let x = inset + Double(index) * step
                    Circle().fill(index == selected ? Color.white : Color.secondary)
                        .frame(width: index == selected ? 8 : 3, height: index == selected ? 8 : 3)
                        .position(x: x, y: 8)
                    Text(captions[index])
                        .font(.system(size: 10, weight: index == selected ? .semibold : .regular))
                        .foregroundStyle(index == selected ? Color.primary : Color.primary.opacity(0.72))
                        .fixedSize()
                        .position(x: x, y: 21)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let index = Int(((value.location.x - inset) / step).rounded())
                    let rate = rates[min(rates.count - 1, max(0, index))]
                    if speed != rate { speed = rate }
                })
        }
        .accessibilityLabel("Playback speed")
        .accessibilityValue("\(speed.formatted()) times")
        .accessibilityAdjustableAction { direction in
            guard let index = rates.firstIndex(of: speed) else { return }
            if direction == .increment, index < rates.count - 1 { speed = rates[index + 1] }
            if direction == .decrement, index > 0 { speed = rates[index - 1] }
        }
        .help("Playback speed")
    }
}

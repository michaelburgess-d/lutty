import LuttyCore
import SwiftUI

/// The Style Controls sliders. Travel is finer near neutral and faster toward the ends (`StyleControlScale`);
/// the saved values keep their units, increments and reset values.
struct PictureAdjustmentControls: View {
    @Binding var adjustments: PictureAdjustments
    var onEditingChanged: (Bool) -> Void = { _ in }
    /// Runs Auto for one control from its context menu. Nil hides the per-control Auto actions.
    var onAuto: ((StyleAutoControl) -> Void)?
    /// Why Auto chose each value, appended to the control's tooltip.
    var autoNotes: [StyleAutoControl: String] = [:]

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Tone and Detail").font(LuttyTheme.sectionFont)
                Spacer()
                LuttyIconButton(title: "Reset Style Controls", systemImage: "arrow.counterclockwise") {
                    adjustments = PictureAdjustments()
                }
                    .disabled(adjustments == PictureAdjustments())
            }

            slider("Exposure / ISO", value: $adjustments.exposure, scale: .exposure, step: 0.05, keyStep: 0.1,
                   readout: exposureReadout, auto: .exposure,
                   detail: "Adjust digital exposure in stops. ISO is an equivalent relative to ISO 100.")
            slider("Brilliance", value: $adjustments.brilliance, auto: .brilliance,
                   detail: "Lift midtones and soften bright areas.")
            slider("Contrast", value: $adjustments.contrast, auto: .contrast,
                   detail: "Change the separation between dark and light tones.")
            slider("Highlights", value: $adjustments.highlights, auto: .highlights,
                   detail: "Adjust the brightest tones.")
            slider("Shadows", value: $adjustments.shadows, auto: .shadows,
                   detail: "Adjust the darkest tones.")
            slider("Black Point", value: $adjustments.blackPoint, auto: .blackPoint,
                   detail: "Deepen the darkest tones toward black, or lift them for a faded look. Midtones and highlights stay put.")
            slider("Saturation", value: $adjustments.saturation,
                   detail: "Change the intensity of colors.")
            slider("Vibrance", value: $adjustments.vibrance, auto: .vibrance,
                   detail: "Change the intensity of muted colors and leave already vivid colors alone.")
            slider("Warmth", value: $adjustments.warmth, auto: .warmth,
                   detail: "Shift the color balance toward blue or amber (color temperature).")
            slider("Tint", value: $adjustments.tint, auto: .tint,
                   detail: "Shift the color balance toward green or magenta.")
            slider("Definition", value: $adjustments.definition, scale: .amount,
                   detail: "Add local contrast to the midtones without clipping blacks or whites.")
            slider("Noise Reduction", value: $adjustments.noiseReduction, scale: .amount,
                   detail: "Smooth grain and color noise.")
            slider("Sharpness", value: $adjustments.sharpness, scale: .amount,
                   detail: "Bring out fine edges and detail.")
            slider("Vignette", value: $adjustments.vignette, scale: .amount,
                   detail: "Darken the picture toward its edges.")
        }
    }

    private var exposureReadout: String {
        let stops = adjustments.exposure.formatted(.number.sign(strategy: .always(includingZero: false))
            .precision(.fractionLength(1...2)))
        return "\(stops) EV · ISO \(adjustments.isoEquivalent)"
    }

    private func slider(_ title: String, value: Binding<Double>, scale: StyleControlScale = .bipolar,
                        step: Double = 0.01, keyStep: Double? = nil, readout: String? = nil,
                        auto: StyleAutoControl? = nil, detail: String) -> some View {
        let displayValue = readout ?? value.wrappedValue.formatted(.percent.precision(.fractionLength(0)))
        let nudge = keyStep ?? step
        // Native stepped sliders take substantially longer to lay out on macOS. Keep the native continuous
        // control on the reshaped position and save the value on the control's increment grid.
        let position = Binding {
            scale.position(forValue: value.wrappedValue)
        } set: { proposed in
            let next = scale.snapped(scale.value(forPosition: proposed), step: step)
            if next != value.wrappedValue { value.wrappedValue = next }
        }
        // Keys and accessibility actions move in value units, so one press is always one increment.
        let move: (Int) -> Void = { steps in
            let next = scale.nudged(value.wrappedValue, by: steps, step: nudge)
            if next != value.wrappedValue { value.wrappedValue = next }
        }
        let note = auto.flatMap { autoNotes[$0] }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(title).font(LuttyTheme.secondaryFont)
                Spacer()
                Text(displayValue)
                    .font(LuttyTheme.secondaryFont.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: position, in: scale.range, label: { Text(title) }, onEditingChanged: onEditingChanged)
                .labelsHidden()
                .accessibilityValue(displayValue)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: move(1)
                    case .decrement: move(-1)
                    @unknown default: break
                    }
                }
                .onKeyPress(phases: [.down, .repeat]) { press in
                    let steps = press.modifiers.contains(.shift) ? 10 : 1
                    switch press.key {
                    case .rightArrow, .upArrow: move(steps)
                    case .leftArrow, .downArrow: move(-steps)
                    case .home: value.wrappedValue = scale.range.lowerBound
                    case .end: value.wrappedValue = scale.range.upperBound
                    default: return .ignored
                    }
                    // Like the other sliders, a run of key presses settles into one recorded step after a pause.
                    return .handled
                }
                .sliderReset(title, value: value, to: scale.neutral, onReset: { onEditingChanged(false) })
        }
        .contextMenu {
            if let auto, let onAuto {
                Button("Auto \(auto.title)") { onAuto(auto) }
            }
            Button("Reset \(title)") {
                value.wrappedValue = scale.neutral
                onEditingChanged(false)
            }
            .disabled(value.wrappedValue == scale.neutral)
        }
        .optionTooltip(title, detail: note.map { detail + "\n\nAuto: " + $0 } ?? detail)
    }
}

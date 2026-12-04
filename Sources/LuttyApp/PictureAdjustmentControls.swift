import LuttyCore
import SwiftUI

struct PictureAdjustmentControls: View {
    @Binding var adjustments: PictureAdjustments
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Tone and Detail").font(LuttyTheme.sectionFont)
                Spacer()
                LuttyIconButton(title: "Reset Picture Adjustments", systemImage: "arrow.counterclockwise") {
                    adjustments = PictureAdjustments()
                }
                    .disabled(adjustments == PictureAdjustments())
            }

            slider("Exposure / ISO", value: $adjustments.exposure, range: -4...4, step: 0.1,
                   readout: exposureReadout,
                   detail: "Adjust digital exposure in stops. ISO is an equivalent relative to ISO 100.")
            slider("Brilliance", value: $adjustments.brilliance,
                   detail: "Lift midtones and soften bright areas.")
            slider("Contrast", value: $adjustments.contrast,
                   detail: "Change the separation between dark and light tones.")
            slider("Highlights", value: $adjustments.highlights,
                   detail: "Adjust the brightest tones.")
            slider("Shadows", value: $adjustments.shadows,
                   detail: "Adjust the darkest tones.")
            slider("Black Point", value: $adjustments.blackPoint,
                   detail: "Deepen the darkest tones toward black, or lift them for a faded look. Midtones and highlights stay put.")
            slider("Saturation", value: $adjustments.saturation,
                   detail: "Change the intensity of colors.")
            slider("Vibrance", value: $adjustments.vibrance,
                   detail: "Change the intensity of muted colors and leave already vivid colors alone.")
            slider("Warmth", value: $adjustments.warmth,
                   detail: "Shift the color balance toward blue or amber.")
            slider("Tint", value: $adjustments.tint,
                   detail: "Shift the color balance toward green or magenta.")
            slider("Definition", value: $adjustments.definition, range: 0...1,
                   detail: "Add local contrast to the midtones without clipping blacks or whites.")
            slider("Noise Reduction", value: $adjustments.noiseReduction, range: 0...1,
                   detail: "Smooth grain and color noise.")
            slider("Sharpness", value: $adjustments.sharpness, range: 0...1,
                   detail: "Bring out fine edges and detail.")
            slider("Vignette", value: $adjustments.vignette, range: 0...1,
                   detail: "Darken the picture toward its edges.")
        }
    }

    private var exposureReadout: String {
        let stops = adjustments.exposure.formatted(.number.sign(strategy: .always(includingZero: false))
            .precision(.fractionLength(1)))
        return "\(stops) EV · ISO \(adjustments.isoEquivalent)"
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double> = -1...1, step: Double = 0.01,
                        readout: String? = nil, detail: String) -> some View {
        let displayValue = readout ?? value.wrappedValue.formatted(.percent.precision(.fractionLength(0)))
        // Native stepped sliders take substantially longer to lay out on macOS.
        // Keep the native continuous control and apply the edit's increment at the binding.
        let position = Binding {
            value.wrappedValue
        } set: { proposed in
            let steps = ((proposed - range.lowerBound) / step).rounded()
            let next = min(range.upperBound, max(range.lowerBound, range.lowerBound + steps * step))
            if next != value.wrappedValue { value.wrappedValue = next }
        }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(title).font(LuttyTheme.secondaryFont)
                Spacer()
                Text(displayValue)
                    .font(LuttyTheme.secondaryFont.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: position, in: range, label: { Text(title) }, onEditingChanged: onEditingChanged)
                .labelsHidden()
                .accessibilityValue(displayValue)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: position.wrappedValue += step
                    case .decrement: position.wrappedValue -= step
                    @unknown default: break
                    }
                }
                .onKeyPress(phases: [.down, .repeat]) { press in
                    switch press.key {
                    case .rightArrow, .upArrow: position.wrappedValue += step
                    case .leftArrow, .downArrow: position.wrappedValue -= step
                    case .home: position.wrappedValue = range.lowerBound
                    case .end: position.wrappedValue = range.upperBound
                    default: return .ignored
                    }
                    return .handled
                }
                .sliderReset(title, value: value, to: 0, onReset: { onEditingChanged(false) })
        }
        .optionTooltip(title, detail: detail)
    }
}

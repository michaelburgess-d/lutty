import AppKit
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
    /// Marks each slider for command palette jumps. Only the Styles tab sets it, so Batch's copy adds no anchors.
    var paletteAnchors = false
    /// The control that takes the arrow keys. An AppKit slider only takes keyboard focus when Full Keyboard Access
    /// is on, so a click on a slider or its title focuses the control's row here instead.
    @FocusState private var focusedControl: String?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            HStack {
                // A label inside the Style Controls section, not a section of its own.
                Text("Tone and Detail").font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                LuttyIconButton(title: "Reset Style Controls", systemImage: "arrow.counterclockwise") {
                    adjustments = PictureAdjustments()
                }
                    .disabled(adjustments == PictureAdjustments())
            }

            slider("Exposure / ISO", value: $adjustments.exposure, scale: .exposure, step: 0.05, keyStep: 0.1,
                   readout: exposureReadout, auto: .exposure,
                   palette: .exposure,
                   detail: "Adjust digital exposure in stops. ISO is an equivalent relative to ISO 100.")
            slider("Brilliance", value: $adjustments.brilliance, auto: .brilliance,
                   palette: .brilliance,
                   detail: "Lift midtones and soften bright areas.")
            slider("Contrast", value: $adjustments.contrast, auto: .contrast,
                   palette: .contrast,
                   detail: "Change the separation between dark and light tones.")
            slider("Highlights", value: $adjustments.highlights, auto: .highlights,
                   palette: .highlights,
                   detail: "Adjust the brightest tones.")
            slider("Shadows", value: $adjustments.shadows, auto: .shadows,
                   palette: .shadows,
                   detail: "Adjust the darkest tones.")
            slider("Black Point", value: $adjustments.blackPoint, auto: .blackPoint,
                   palette: .blackPoint,
                   detail: "Deepen the darkest tones toward black, or lift them for a faded look. Midtones and highlights stay put.")
            slider("Saturation", value: $adjustments.saturation,
                   palette: .saturation,
                   detail: "Change the intensity of colors.")
            slider("Vibrance", value: $adjustments.vibrance, auto: .vibrance,
                   palette: .vibrance,
                   detail: "Change the intensity of muted colors and leave already vivid colors alone.")
            slider("Warmth", value: $adjustments.warmth, auto: .warmth,
                   palette: .warmth,
                   detail: "Shift the color balance toward blue or amber (color temperature).")
            slider("Tint", value: $adjustments.tint, auto: .tint,
                   palette: .tint,
                   detail: "Shift the color balance toward green or magenta.")
            slider("Definition", value: $adjustments.definition, scale: .amount,
                   palette: .definition,
                   detail: "Add local contrast to the midtones without clipping blacks or whites.")
            slider("Noise Reduction", value: $adjustments.noiseReduction, scale: .amount,
                   palette: .noiseReduction,
                   detail: "Smooth grain and color noise.")
            slider("Sharpness", value: $adjustments.sharpness, scale: .amount,
                   palette: .sharpness,
                   detail: "Bring out fine edges and detail.")
            slider("Vignette", value: $adjustments.vignette, scale: .amount,
                   palette: .vignette,
                   detail: "Darken the picture toward its edges.")
        }
        .paletteScrollContainer(paletteAnchors ? .styleControls : nil)
    }

    private var exposureReadout: String {
        let stops = adjustments.exposure.formatted(.number.sign(strategy: .always(includingZero: false))
            .precision(.fractionLength(1...2)))
        return "\(stops) EV · ISO \(adjustments.isoEquivalent)"
    }

    private func slider(_ title: String, value: Binding<Double>, scale: StyleControlScale = .bipolar,
                        step: Double = 0.01, keyStep: Double? = nil, readout: String? = nil,
                        auto: StyleAutoControl? = nil, palette: PaletteDestination, detail: String) -> some View {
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
        let runAuto: (() -> Void)? = {
            guard let auto, let onAuto else { return nil }
            return { onAuto(auto) }
        }()
        let reset = {
            value.wrappedValue = scale.neutral
            onEditingChanged(false)
        }
        let focused = focusedControl == title
        let fullKeyboardAccess = NSApp.isFullKeyboardAccessEnabled
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Text(title).font(LuttyTheme.secondaryFont)
                    .foregroundStyle(focused && !fullKeyboardAccess ? LuttyTheme.accent : LuttyTheme.primary)
                Spacer()
                Text(displayValue)
                    .font(LuttyTheme.secondaryFont.monospacedDigit()).foregroundStyle(.secondary)
            }
            // The gap above the slider belongs to the title, so no point between them misses both.
            .padding(.bottom, 2)
            .contentShape(Rectangle())
            .overlay {
                // A click on the title or readout focuses the control for the arrow keys. Secondary and Control-clicks
                // pass through to the control's menu, as on a style tile.
                StyleTilePointer(single: { _ in focusedControl = title }, double: nil)
                    .accessibilityHidden(true)
            }
            Slider(value: position, in: scale.range, label: { Text(title) }, onEditingChanged: { editing in
                if editing { focusedControl = title }
                onEditingChanged(editing)
            })
                .labelsHidden()
                .accessibilityValue(displayValue)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: move(1)
                    case .decrement: move(-1)
                    @unknown default: break
                    }
                }
                .accessibilityAction(named: "Reset \(title)", reset)
                .modifier(OptionalAccessibilityAction(name: runAuto == nil ? nil : "Auto \(title)", action: runAuto))
                // The row below takes keyboard focus, so the slider is not a second stop with its own arrow steps.
                .focusable(false)
                .sliderReset(title, value: value, to: scale.neutral, onReset: { onEditingChanged(false) })
        }
        .contentShape(Rectangle())
        .focusable(interactions: .edit)
        .focused($focusedControl, equals: title)
        // Without Full Keyboard Access the system ring would appear on every drag; the accent title shows focus.
        .focusEffectDisabled(!fullKeyboardAccess)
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
        .contextMenu {
            if let auto, let runAuto {
                Button("Auto \(auto.title)", action: runAuto)
            }
            Button("Reset \(title)", action: reset)
                .disabled(value.wrappedValue == scale.neutral)
        }
        .optionTooltip(title, detail: note.map { detail + "\n\nAuto: " + $0 } ?? detail)
        .paletteTarget(paletteAnchors ? palette : nil)
    }
}

/// Adds a named VoiceOver action only when there is one to run.
private struct OptionalAccessibilityAction: ViewModifier {
    let name: String?
    let action: (() -> Void)?

    func body(content: Content) -> some View {
        if let name, let action {
            content.accessibilityAction(named: name, action)
        } else {
            content
        }
    }
}

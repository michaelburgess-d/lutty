import AppKit
import LuttyCore
import SwiftUI

/// A titled slider: its name and value above a full-width track. Every slider in an inspector has this shape, so
/// the tracks and the numbers all line up.
///
/// The number can be clicked and typed over. ↺ appears beside it whenever the value isn't the default. See
/// `LuttyValueInteraction` for the drag, key, scroll and VoiceOver behaviour every value control shares.
package struct LuttySlider: View {
    package let title: String
    @Binding package var value: Double
    package let range: ClosedRange<Double>
    package var step: Double?
    package let readout: String
    package var resetTo: Double?
    package var accessibilityTitle: String?
    package var accessibilityValue: String? = nil
    package var isOverridden = false
    package var defaultLabel: String? = nil
    package var onEditingChanged: (Bool) -> Void = { _ in }
    private var keyStep: Double?
    private var optionKeyStep: Double? = nil
    private var unit: SliderValueUnit?
    private var curve = ValueTrack.Curve.linear
    private var marker: Double?
    private var isAtDefaultOverride: Bool? = nil
    private var onResetOverride: (() -> Void)? = nil

    @StateObject private var interaction = LuttyValueInteraction()
    @FocusState private var isFocused: Bool
    @Environment(\.isEnabled) private var isEnabled

    /// - Parameters:
    ///   - keyStep: One arrow press or scroll step. Defaults to `step`, or about a hundredth of the range.
    ///   - optionKeyStep: Opt-in ⌥-arrow step. Nil leaves ⌥-arrows to the app.
    ///   - unit: Needed only when `readout` can be a word, such as "Off". Otherwise it comes from `readout`.
    ///   - curve: How travel maps to the value. Use `.logarithmic` for a rate.
    ///   - marker: A value to mark on the track, such as the one recorded with the clip.
    ///   - accessibilityValue: Optional spoken value for VoiceOver, used in place of `readout`.
    package init(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double? = nil,
        keyStep: Double? = nil,
        optionKeyStep: Double? = nil,
        unit: SliderValueUnit? = nil,
        curve: ValueTrack.Curve = .linear,
        marker: Double? = nil,
        readout: String,
        resetTo: Double? = nil,
        accessibilityTitle: String? = nil,
        accessibilityValue: String? = nil,
        isOverridden: Bool = false,
        defaultLabel: String? = nil,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.keyStep = keyStep
        self.optionKeyStep = optionKeyStep
        self.unit = unit
        self.curve = curve
        self.marker = marker
        self.readout = readout
        self.resetTo = resetTo
        self.accessibilityTitle = accessibilityTitle
        self.accessibilityValue = accessibilityValue
        self.isOverridden = isOverridden
        self.defaultLabel = defaultLabel
        self.onEditingChanged = onEditingChanged
    }

    /// Optional-value convenience for overrides where `nil` means default/automatic (e.g. Unify sliders).
    /// Displays `fallback` when `nil`, marks `isOverridden` when non-nil, and resets back to `nil`.
    package init(
        title: String,
        value: Binding<Double?>,
        fallback: Double,
        in range: ClosedRange<Double>,
        step: Double? = nil,
        keyStep: Double? = nil,
        readout: String,
        accessibilityTitle: String? = nil,
        defaultLabel: String? = nil,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        let nonNil = value.wrappedValue != nil
        self.title = title
        _value = Binding<Double>(
            get: { value.wrappedValue ?? fallback },
            set: { value.wrappedValue = $0 }
        )
        self.range = range
        self.step = step
        self.keyStep = keyStep
        self.readout = readout
        self.resetTo = fallback
        self.accessibilityTitle = accessibilityTitle
        self.isOverridden = nonNil
        self.defaultLabel = defaultLabel
        self.onEditingChanged = onEditingChanged
        self.isAtDefaultOverride = !nonNil
        self.onResetOverride = { value.wrappedValue = nil }
    }

    private var spec: LuttyValueSpec {
        let resolvedStep = keyStep ?? SliderBehavior.resolveStep(explicit: step, range: range,
                                                                 resetTo: resetTo ?? range.lowerBound)
        return LuttyValueSpec(
            name: accessibilityTitle ?? title,
            value: $value,
            track: ValueTrack(range: range, neutral: resetTo, curve: curve),
            step: step,
            keyStep: resolvedStep,
            optionKeyStep: optionKeyStep,
            readout: readout,
            unit: unit,
            resetTo: resetTo,
            isAtDefault: isAtDefaultOverride ?? resetTo.map { abs(value - $0) < 1e-9 } ?? true,
            onReset: onResetOverride,
            onEditingChanged: onEditingChanged
        )
    }

    package var body: some View {
        let spec = self.spec
        let _ = interaction.configure(spec, isEnabled: isEnabled) { isFocused = true }
        let shown = interaction.readout

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(title).font(LuttyTheme.secondaryFont).lineLimit(1)
                Spacer(minLength: 4)
                if spec.canReset {
                    LuttyResetButton(title: spec.name, target: defaultLabel ?? "default") { interaction.reset() }
                }
                LuttyValueReadout(interaction: interaction, name: spec.name, readout: shown)
            }
            .frame(minHeight: 24)
            // The number and ↺ keep 24 pt targets without spreading the rows out.
            .padding(.vertical, -3)
            .zIndex(1)

            LuttySliderTrack(interaction: interaction, track: spec.track, value: value, marker: marker)
            LuttyValueEntryMessage(interaction: interaction)
        }
        .contentShape(Rectangle())
        .luttyValueInput(
            interaction,
            focused: $isFocused,
            keys: optionKeyStep == nil ? [.arrows, .returnKey, .digits] : [.arrows, .modifiedArrows, .returnKey, .digits],
            ringOutset: 4
        )
        .luttyValueAccessibility(interaction, name: spec.name, readout: accessibilityValue ?? shown, canReset: spec.canReset)
    }
}

/// The track and knob. The system slider draws them; the shared behaviour moves them, because the system one can't
/// drag finely from where it is, reset, or let the panel scroll.
private struct LuttySliderTrack: View {
    @ObservedObject var interaction: LuttyValueInteraction
    let track: ValueTrack
    let value: Double
    var marker: Double?
    @GestureState private var pressing = false

    /// From the edge of the track to the middle of the knob at either end.
    private static let knobInset: CGFloat = 10

    var body: some View {
        let fraction = track.fraction(for: value)
        Slider(value: .constant(fraction), in: 0...1)
            .labelsHidden()
            .focusable(false)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity, minHeight: 20)
            .overlay {
                GeometryReader { proxy in
                    let length = max(1, proxy.size.width - 2 * Self.knobInset)
                    ZStack(alignment: .topLeading) {
                        Color.clear
                        if let marker {
                            Rectangle()
                                .fill(LuttyTheme.secondary)
                                .frame(width: 1, height: 5)
                                .offset(x: Self.knobInset + CGFloat(track.fraction(for: marker)) * length,
                                        y: proxy.size.height - 5)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($pressing) { _, pressing, _ in pressing = true }
                            .onChanged { gesture in
                                let pressed = Double((gesture.startLocation.x - Self.knobInset) / length)
                                // A press on the knob holds it where it is. Elsewhere, the knob comes to the pointer.
                                let onKnob = abs(pressed - fraction) * Double(length) <= Double(Self.knobInset)
                                interaction.pointerMoved(gesture, width: length,
                                                         jumpTo: onKnob ? nil : min(1, max(0, pressed)))
                            }
                            .onEnded { _ in interaction.pointerReleased() }
                    )
                    // Also ends a drag the system cancelled.
                    .onChange(of: pressing) { _, pressing in if !pressing { interaction.pointerReleased() } }
                }
            }
    }
}

/// Canonical inline value-slider row (`UX-203`): name, track, value and ↺ on one line.
///
/// It behaves as every value control does (`LuttyValueInteraction`), and its number always shows the default and the
/// step in full (`4.5%` never rounds to `"5%"`).
package struct LuttyInlineSliderRow: View {
    package let title: String
    package var subtitle: String? = nil
    @Binding package var value: Double
    package let range: ClosedRange<Double>
    package let resetTo: Double
    package var step: Double? = nil
    package var unit: SliderValueUnit? = nil
    package var fineFactor: Double = 0.1
    package var quantize: ((Double) -> Double)? = nil
    package var mixed = false
    package let readout: (Double) -> String
    package var isAtDefault: ((Double) -> Bool)? = nil
    package var labelWidth: CGFloat = 65
    package var readoutWidth: CGFloat = 60
    package var accessibilityTitle: String? = nil
    package var undoable: Bool = true
    package var onEditingChanged: (Bool) -> Void = { _ in }

    @StateObject private var interaction = LuttyValueInteraction()
    @FocusState private var isFocused: Bool
    @Environment(\.isEnabled) private var isEnabled

    private var resolvedStep: Double {
        SliderBehavior.resolveStep(explicit: step, range: range, resetTo: resetTo, quantize: quantize)
    }

    private var resolvedUnit: SliderValueUnit {
        unit ?? SliderValueUnit.infer(fromSampleReadout: readout(resetTo), range: range)
    }

    /// The caller's text for `value`, with more decimal places when it would round away the default or a step.
    private func honest(_ value: Double) -> String {
        SliderBehavior.honestReadout(value: value, callerReadout: readout(value), unit: resolvedUnit,
                                     resetTo: resetTo, step: resolvedStep, range: range)
    }

    private var spec: LuttyValueSpec {
        LuttyValueSpec(
            name: accessibilityTitle ?? title,
            value: $value,
            track: ValueTrack(range: range, neutral: resetTo),
            // Dragging stays smooth unless the caller rounds.
            step: nil,
            keyStep: resolvedStep,
            quantize: quantize,
            fineFactor: fineFactor,
            readout: mixed ? readout(value) : honest(value),
            unit: unit,
            sample: { (range.upperBound, readout(range.upperBound)) },
            mixed: mixed,
            resetTo: resetTo,
            isAtDefault: !mixed && (isAtDefault?(value) ?? (abs(value - resetTo) < 1e-9)),
            onEditingChanged: onEditingChanged
        )
    }

    /// What ↺ puts back. `readout` may only say "Mixed", so then the number is written out here.
    private var defaultReadout: String {
        mixed ? SliderBehavior.formatValue(resetTo, unit: resolvedUnit) : honest(resetTo)
    }

    package var body: some View {
        let spec = self.spec
        let _ = interaction.configure(spec, isEnabled: isEnabled) { isFocused = true }
        let shown = interaction.readout

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: LuttyTheme.rowSpacing) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                    if let subtitle {
                        Text(subtitle).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary)
                    }
                }
                .frame(width: labelWidth, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { if isEnabled { isFocused = true } }

                HStack(spacing: 0) {
                    LuttySliderTrack(interaction: interaction, track: spec.track, value: value)
                    LuttyValueReadout(interaction: interaction, name: spec.name, readout: shown,
                                      colour: mixed ? LuttyTheme.accent : LuttyTheme.secondary,
                                      width: readoutWidth)
                        .padding(.leading, 6)
                    if spec.isAtDefault {
                        // Holds the space, so the track keeps its length when ↺ appears.
                        Color.clear.frame(width: 24, height: 24)
                    } else {
                        LuttyResetButton(title: spec.name, target: defaultReadout, undoable: undoable) {
                            interaction.reset()
                        }
                    }
                }
            }
            LuttyValueEntryMessage(interaction: interaction)
        }
        .contentShape(Rectangle())
        .luttyValueInput(interaction, focused: $isFocused, ringOutset: 3)
        .luttyValueAccessibility(interaction, name: spec.name, readout: shown, canReset: !spec.isAtDefault)
    }

    package init(
        title: String,
        subtitle: String? = nil,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        resetTo: Double,
        step: Double? = nil,
        unit: SliderValueUnit? = nil,
        fineFactor: Double = 0.1,
        quantize: ((Double) -> Double)? = nil,
        mixed: Bool = false,
        readout: @escaping (Double) -> String,
        isAtDefault: ((Double) -> Bool)? = nil,
        labelWidth: CGFloat = 65,
        readoutWidth: CGFloat = 60,
        accessibilityTitle: String? = nil,
        undoable: Bool = true,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.title = title
        self.subtitle = subtitle
        self._value = value
        self.range = range
        self.resetTo = resetTo
        self.step = step
        self.unit = unit
        self.fineFactor = fineFactor
        self.quantize = quantize
        self.mixed = mixed
        self.readout = readout
        self.isAtDefault = isAtDefault
        self.labelWidth = labelWidth
        self.readoutWidth = readoutWidth
        self.accessibilityTitle = accessibilityTitle
        self.undoable = undoable
        self.onEditingChanged = onEditingChanged
    }
}

import AppKit
import LuttyCore
import SwiftUI

/// A slider's title at the leading edge and its value at the trailing edge, above the slider. Every slider row in
/// an inspector has this shape, so the sliders all start and end at the same place.
package struct LuttySliderHeader: View {
    package let title: String
    package let value: String
    package var isOverridden = false

    package var body: some View {
        HStack(spacing: 5) {
            Text(title).lineLimit(1)
            Spacer(minLength: 4)
            Text(value).monospacedDigit().foregroundStyle(LuttyTheme.secondary).lineLimit(1)
        }
        .font(LuttyTheme.secondaryFont)
        // The slider itself carries the name and value.
        .accessibilityHidden(true)
    }

    package init(
        title: String,
        value: String,
        isOverridden: Bool = false
    ) {
        self.title = title
        self.value = value
        self.isOverridden = isOverridden
    }
}

/// A titled slider with its value and reset button, in the shared slider row shape.
package struct LuttySlider: View {
    package let title: String
    @Binding package var value: Double
    package let range: ClosedRange<Double>
    package var step: Double?
    package let readout: String
    package var resetTo: Double?
    package var accessibilityTitle: String?
    package var isOverridden = false
    package var defaultLabel: String? = nil
    package var onEditingChanged: (Bool) -> Void = { _ in }
    private var isAtDefaultOverride: Bool? = nil
    private var onResetOverride: (() -> Void)? = nil

    package init(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double? = nil,
        readout: String,
        resetTo: Double? = nil,
        accessibilityTitle: String? = nil,
        isOverridden: Bool = false,
        defaultLabel: String? = nil,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.title = title
        _value = value
        self.range = range
        self.step = step
        self.readout = readout
        self.resetTo = resetTo
        self.accessibilityTitle = accessibilityTitle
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
        self.readout = readout
        self.resetTo = fallback
        self.accessibilityTitle = accessibilityTitle
        self.isOverridden = nonNil
        self.defaultLabel = defaultLabel
        self.onEditingChanged = onEditingChanged
        self.isAtDefaultOverride = !nonNil
        self.onResetOverride = {
            value.wrappedValue = nil
            onEditingChanged(false)
        }
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            LuttySliderHeader(title: title, value: readout, isOverridden: isOverridden)
            slider
                .labelsHidden()
                .accessibilityLabel(accessibilityTitle ?? title)
                .accessibilityValue(readout)
                .modifier(OptionalSliderReset(title: accessibilityTitle ?? title, value: $value, resetTo: resetTo,
                                              isAtDefault: isAtDefaultOverride,
                                              defaultLabel: defaultLabel,
                                              onReset: { onEditingChanged(false) },
                                              onResetOverride: onResetOverride))
        }
    }

    @ViewBuilder private var slider: some View {
        if let step {
            Slider(value: $value, in: range, step: step, label: { Text(title) }, onEditingChanged: onEditingChanged)
        } else {
            Slider(value: $value, in: range, label: { Text(title) }, onEditingChanged: onEditingChanged)
        }
    }
}

private struct OptionalSliderReset: ViewModifier {
    let title: String
    @Binding var value: Double
    let resetTo: Double?
    var isAtDefault: Bool? = nil
    var defaultLabel: String? = nil
    let onReset: () -> Void
    var onResetOverride: (() -> Void)? = nil

    func body(content: Content) -> some View {
        if let resetTo {
            if let onResetOverride {
                let resetBinding = Binding<Double>(
                    get: { value },
                    set: { _ in onResetOverride() }
                )
                content.sliderReset(
                    title,
                    value: resetBinding,
                    to: resetTo,
                    isAtDefault: isAtDefault,
                    defaultLabel: defaultLabel
                )
            } else {
                content.sliderReset(
                    title,
                    value: $value,
                    to: resetTo,
                    isAtDefault: isAtDefault,
                    defaultLabel: defaultLabel,
                    onReset: onReset
                )
            }
        } else {
            content
        }
    }
}

/// Canonical inline value-slider row (`UX-203`), enforcing one slider behaviour across the app:
/// 1. Live drag commits as one undo/Automation step via the caller's binding and `onEditingChanged` (existing coalescing).
/// 2. Scroll over track nudges one step (`Shift` = 10 steps); arrow keys when focused; `Home`/`End` jump to bounds.
/// 3. Double-click numeric readout opens inline text entry (`Return` commits, `Esc` cancels, out-of-range clamps with
///    an inline cue).
/// 4. Reset via `↺` (always visible, dimmed at default per `O-21`/`UXP-7`) or double-click on the slider knob restores
///    the documented or configured default (`resetTo`).
/// 5. Readout precision always represents `resetTo` and `step` honestly (`4.5%` never rounds to `"5%"`).
/// 6. `Option`-drag engages fine precision (`fineFactor`, default `0.1` = 10× finer).
///
/// Documented non-linear exceptions (kept separate from `LuttyInlineSliderRow`; see `DESIGN.md` / `UX-205`):
/// - Shot Speed (`SegmentSpeedPopover.swift`): logarithmic (`log2`) rate slider (`pow(2, logRate)`).
/// - Tone & Detail / Tonal RGB (`PictureAdjustmentControls.swift`, `TonalRGBControls.swift`): cubic `StyleControlScale`
///   shaping around neutral for fine near-neutral travel.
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

    /// View-local interaction state. Uses `@StateObject` rather than `@State` because Command Line Tools builds omit
    /// Xcode's `SwiftUIMacros` plugin.
    @StateObject private var state = SliderRowState()
    @FocusState private var isRowFocused: Bool
    @FocusState private var isTextFieldFocused: Bool
    @Environment(\.isEnabled) private var isEnabled

    @MainActor
    private final class SliderRowState: ObservableObject {
        @Published var isEditingText = false
        @Published var draftText = ""
        @Published var isHoveringTrack = false
        @Published var clampCue: String? = nil
        @Published var finePrecisionActive = false
        @Published var customPrecisionDigits: Int? = nil
        @Published var customPrecisionValue: Double? = nil

        var dragMapper: SliderDragMapper?
        var clampCueTask: Task<Void, Never>?

        func showClampCue(_ message: String) {
            clampCueTask?.cancel()
            clampCue = message
            clampCueTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.4))
                guard !Task.isCancelled else { return }
                self?.clampCue = nil
            }
        }

        func clearClampCue() {
            clampCueTask?.cancel()
            clampCueTask = nil
            clampCue = nil
        }
    }

    package var body: some View {
        let resolvedStep = SliderBehavior.resolveStep(
            explicit: step,
            range: range,
            resetTo: resetTo,
            quantize: quantize
        )
        let resolvedUnit = unit ?? SliderValueUnit.infer(
            fromSampleReadout: readout(resetTo),
            range: range
        )
        let extraDigits = activeExtraFractionDigits(resolvedStep: resolvedStep, resolvedUnit: resolvedUnit)
        let reading = formattedReading(resolvedUnit: resolvedUnit, resolvedStep: resolvedStep, extraDigits: extraDigits)
        let resetReadout = formattedResetReadout(resolvedUnit: resolvedUnit, resolvedStep: resolvedStep)
        let resolvedAccessibilityTitle = accessibilityTitle ?? title
        let atDefault = !mixed && (isAtDefault?(value) ?? (abs(value - resetTo) < 1e-9))
        let fullKeyboardAccess = NSApp.isFullKeyboardAccessEnabled
        let resetBinding = Binding<Double>(get: { value }, set: { _ in performReset() })

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: LuttyTheme.rowSpacing) {
                sliderLabel(fullKeyboardAccess: fullKeyboardAccess)

                HStack(spacing: 6) {
                    sliderControl(
                        resolvedStep: resolvedStep,
                        resolvedUnit: resolvedUnit,
                        reading: reading,
                        resolvedAccessibilityTitle: resolvedAccessibilityTitle
                    )

                    inlineReadoutOrEditor(
                        reading: reading,
                        resolvedUnit: resolvedUnit,
                        resolvedStep: resolvedStep,
                        resolvedAccessibilityTitle: resolvedAccessibilityTitle
                    )
                }
                .sliderReset(
                    resolvedAccessibilityTitle,
                    value: resetBinding,
                    to: resetTo,
                    isAtDefault: atDefault,
                    defaultLabel: resetReadout,
                    undoable: undoable
                )
            }

            if let cue = state.clampCue {
                clampCueView(cue)
            }
        }
        .contentShape(Rectangle())
        .focusable(interactions: .edit)
        .focused($isRowFocused)
        .focusEffectDisabled(!fullKeyboardAccess)
        .onKeyPress(phases: [.down, .repeat]) { press in
            handleKeyPress(press, resolvedStep: resolvedStep)
        }
        .onDisappear {
            state.clearClampCue()
        }
    }

    // MARK: - Subviews

    private func sliderLabel(fullKeyboardAccess: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(isRowFocused && !fullKeyboardAccess ? LuttyTheme.accent : LuttyTheme.primary)
            if let subtitle {
                Text(subtitle).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary)
            }
        }
        .frame(width: labelWidth, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
            if isEnabled { isRowFocused = true }
        }
        .accessibilityHidden(true)
    }

    private func sliderControl(
        resolvedStep: Double,
        resolvedUnit: SliderValueUnit,
        reading: String,
        resolvedAccessibilityTitle: String
    ) -> some View {
        Slider(
            value: dragBinding(resolvedStep: resolvedStep, resolvedUnit: resolvedUnit),
            in: range,
            label: { Text(resolvedAccessibilityTitle) },
            onEditingChanged: { editing in
                if editing {
                    isRowFocused = true
                    if state.isEditingText {
                        cancelTextEditing()
                    }
                    state.clearClampCue()
                    var mapper = SliderDragMapper(range: range, fineFactor: fineFactor)
                    mapper.begin(currentValue: value)
                    state.dragMapper = mapper
                } else {
                    state.dragMapper?.end()
                    state.finePrecisionActive = false
                }
                onEditingChanged(editing)
            }
        )
        .labelsHidden()
        .accessibilityValue(reading)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: nudgeBy(1, resolvedStep: resolvedStep)
            case .decrement: nudgeBy(-1, resolvedStep: resolvedStep)
            @unknown default: break
            }
        }
        .accessibilityAction(named: "Reset \(resolvedAccessibilityTitle)", performReset)
        .accessibilityAction(named: "Edit \(resolvedAccessibilityTitle) Value") {
            beginTextEditing(initialReading: reading)
        }
        // The row owns keyboard focus so arrow keys and Home/End step cleanly without a duplicate tab stop.
        .focusable(false)
        .onHover { hovering in
            state.isHoveringTrack = hovering
        }
        .overlay {
            SliderTrackInteractionOverlay(
                active: state.isHoveringTrack && isEnabled && !state.isEditingText,
                currentValue: value,
                range: range,
                onFocusRow: { isRowFocused = true },
                onScrollSteps: { steps in nudgeBy(steps, resolvedStep: resolvedStep) },
                onResetKnob: performReset
            )
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func inlineReadoutOrEditor(
        reading: String,
        resolvedUnit: SliderValueUnit,
        resolvedStep: Double,
        resolvedAccessibilityTitle: String
    ) -> some View {
        if state.isEditingText {
            TextField(mixed ? "Mixed" : reading, text: $state.draftText)
                .textFieldStyle(.plain)
                .font(LuttyTheme.secondaryFont)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .foregroundStyle(LuttyTheme.primary)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(LuttyTheme.canvas, in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .strokeBorder(LuttyTheme.accent, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .frame(minWidth: max(readoutWidth, 52), maxWidth: max(readoutWidth, 72))
                .focused($isTextFieldFocused)
                .onAppear {
                    DispatchQueue.main.async {
                        if state.isEditingText {
                            isTextFieldFocused = true
                        }
                    }
                }
                .onSubmit {
                    commitTextEditing(resolvedUnit: resolvedUnit, resolvedStep: resolvedStep)
                }
                .onExitCommand {
                    cancelTextEditing()
                }
                .onKeyPress(.escape) {
                    cancelTextEditing()
                    return .handled
                }
                .onChange(of: isTextFieldFocused) { wasFocused, nowFocused in
                    if wasFocused && !nowFocused && state.isEditingText {
                        commitTextEditing(resolvedUnit: resolvedUnit, resolvedStep: resolvedStep)
                    }
                }
                .accessibilityLabel("\(resolvedAccessibilityTitle) value")
        } else {
            Text(reading)
                .monospacedDigit()
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(mixed ? LuttyTheme.accent : LuttyTheme.secondary)
                .frame(width: readoutWidth, alignment: .trailing)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    beginTextEditing(initialReading: reading)
                }
                .accessibilityHidden(true)
        }
    }

    private func clampCueView(_ cue: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "exclamationmark.circle")
                .font(LuttyTheme.captionFont)
                .accessibilityHidden(true)
            Text(cue)
                .font(LuttyTheme.captionFont)
                .lineLimit(1)
        }
        .foregroundStyle(LuttyTheme.warning)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityLabel(cue)
    }

    // MARK: - Interaction Helpers

    private func dragBinding(resolvedStep: Double, resolvedUnit: SliderValueUnit) -> Binding<Double> {
        Binding<Double>(
            get: { value },
            set: { proposed in
                let optionHeld = NSEvent.modifierFlags.contains(.option)
                if state.dragMapper == nil || state.dragMapper?.range != range || state.dragMapper?.fineFactor != fineFactor {
                    state.dragMapper = SliderDragMapper(range: range, fineFactor: fineFactor)
                }
                let mapped = state.dragMapper?.update(proposed: proposed, currentValue: value, optionHeld: optionHeld) ?? proposed
                state.finePrecisionActive = optionHeld
                state.clearClampCue()
                if optionHeld, quantize == nil {
                    let fineStep = max(1e-6, resolvedStep * fineFactor)
                    let snappedFine = StyleControlScale(range: range, neutral: resetTo, neutralSlope: 1)
                        .snapped(mapped, step: fineStep)
                    let baseRequired = SliderBehavior.requiredFractionDigits(
                        resetTo: resetTo, step: resolvedStep, range: range, unit: resolvedUnit
                    )
                    state.customPrecisionDigits = min(3, baseRequired + 1)
                    state.customPrecisionValue = snappedFine == 0 ? 0 : snappedFine
                    applyValue(snappedFine, allowQuantize: false)
                } else {
                    if !optionHeld {
                        state.customPrecisionDigits = nil
                        state.customPrecisionValue = nil
                    }
                    applyValue(mapped, allowQuantize: true)
                }
            }
        )
    }

    private func nudgeBy(_ steps: Int, resolvedStep: Double) {
        guard isEnabled else { return }
        state.clearClampCue()
        state.customPrecisionDigits = nil
        state.customPrecisionValue = nil
        let next = SliderBehavior.nudge(
            value,
            by: steps,
            step: resolvedStep,
            in: range,
            anchor: resetTo,
            quantize: quantize
        )
        applyValue(next, allowQuantize: false)
    }

    private func performReset() {
        guard isEnabled else { return }
        state.clearClampCue()
        state.customPrecisionDigits = nil
        state.customPrecisionValue = nil
        state.isEditingText = false
        isTextFieldFocused = false
        if mixed || value != resetTo {
            value = resetTo
        }
        onEditingChanged(false)
    }

    private func handleKeyPress(_ press: KeyPress, resolvedStep: Double) -> KeyPress.Result {
        guard isEnabled, !state.isEditingText else { return .ignored }
        let steps = press.modifiers.contains(.shift) ? 10 : 1
        switch press.key {
        case .rightArrow, .upArrow:
            nudgeBy(steps, resolvedStep: resolvedStep)
        case .leftArrow, .downArrow:
            nudgeBy(-steps, resolvedStep: resolvedStep)
        case .home:
            state.clearClampCue()
            state.customPrecisionDigits = nil
            state.customPrecisionValue = nil
            applyValue(range.lowerBound, allowQuantize: false)
        case .end:
            state.clearClampCue()
            state.customPrecisionDigits = nil
            state.customPrecisionValue = nil
            applyValue(range.upperBound, allowQuantize: false)
        default:
            return .ignored
        }
        return .handled
    }

    private func formattedReading(resolvedUnit: SliderValueUnit, resolvedStep: Double, extraDigits: Int) -> String {
        if mixed {
            return readout(value)
        }
        return SliderBehavior.honestReadout(
            value: value,
            callerReadout: readout(value),
            unit: resolvedUnit,
            resetTo: resetTo,
            step: resolvedStep,
            range: range,
            extraFractionDigits: extraDigits
        )
    }

    private func formattedResetReadout(resolvedUnit: SliderValueUnit, resolvedStep: Double) -> String {
        if mixed {
            return SliderBehavior.formatValue(
                resetTo,
                unit: resolvedUnit,
                minFractionDigits: SliderBehavior.minimumFractionDigits(
                    forDisplayValue: resetTo * resolvedUnit.displayScale
                )
            )
        }
        return SliderBehavior.honestReadout(
            value: resetTo,
            callerReadout: readout(resetTo),
            unit: resolvedUnit,
            resetTo: resetTo,
            step: resolvedStep,
            range: range
        )
    }

    private func activeExtraFractionDigits(resolvedStep: Double, resolvedUnit: SliderValueUnit) -> Int {
        if state.finePrecisionActive {
            let base = SliderBehavior.requiredFractionDigits(
                resetTo: resetTo,
                step: resolvedStep,
                range: range,
                unit: resolvedUnit
            )
            return min(3, base + 1)
        }
        if let digits = state.customPrecisionDigits,
           let remembered = state.customPrecisionValue,
           abs(value - remembered) < 1e-9 {
            return digits
        }
        return 0
    }

    /// Single value-write path so drags, scroll nudges, keyboard steps, and numeric commits all flow through the
    /// caller's undoable, Automation-recorded binding.
    private func applyValue(_ next: Double, allowQuantize: Bool = true, endGesture: Bool = false) {
        let clamped = min(range.upperBound, max(range.lowerBound, next))
        let quantized = allowQuantize ? (quantize?(clamped) ?? clamped) : clamped
        let finalValue = min(range.upperBound, max(range.lowerBound, quantized))
        let normalized = finalValue == 0 ? 0 : finalValue
        if mixed || normalized != value {
            value = normalized
        }
        if endGesture {
            onEditingChanged(false)
        }
    }

    private func beginTextEditing(initialReading: String) {
        guard isEnabled else { return }
        state.clearClampCue()
        state.draftText = mixed ? "" : initialReading
        state.isEditingText = true
    }

    private func cancelTextEditing() {
        state.isEditingText = false
        isTextFieldFocused = false
        isRowFocused = true
    }

    private func commitTextEditing(resolvedUnit: SliderValueUnit, resolvedStep: Double) {
        guard state.isEditingText else { return }
        let entered = state.draftText
        state.isEditingText = false
        isTextFieldFocused = false
        isRowFocused = true

        switch SliderBehavior.parse(entered, unit: resolvedUnit, range: range, quantize: quantize) {
        case .exact(let parsed):
            state.clearClampCue()
            state.customPrecisionDigits = SliderBehavior.minimumFractionDigits(
                forDisplayValue: parsed * resolvedUnit.displayScale
            )
            state.customPrecisionValue = parsed
            applyValue(parsed, allowQuantize: false, endGesture: true)
        case .clamped(let clampedValue, let bound):
            state.customPrecisionDigits = SliderBehavior.minimumFractionDigits(
                forDisplayValue: clampedValue * resolvedUnit.displayScale
            )
            state.customPrecisionValue = clampedValue
            applyValue(clampedValue, allowQuantize: false, endGesture: true)
            let boundText = mixed
                ? SliderBehavior.formatValue(
                    clampedValue,
                    unit: resolvedUnit,
                    minFractionDigits: SliderBehavior.minimumFractionDigits(
                        forDisplayValue: clampedValue * resolvedUnit.displayScale
                    )
                )
                : SliderBehavior.honestReadout(
                    value: clampedValue,
                    callerReadout: readout(clampedValue),
                    unit: resolvedUnit,
                    resetTo: resetTo,
                    step: resolvedStep,
                    range: range
                )
            state.showClampCue(SliderBehavior.clampCueMessage(bound: bound, formattedLimit: boundText))
        case .invalid:
            break
        }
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

/// Passive AppKit overlay for `LuttyInlineSliderRow` tracks (`hitTest` returns `nil`), monitoring scroll-wheel nudges,
/// click-to-focus, and double-click-on-knob reset only while the pointer hovers the track (mirroring `StyleTileScroll`).
private struct SliderTrackInteractionOverlay: NSViewRepresentable {
    let active: Bool
    let currentValue: Double
    let range: ClosedRange<Double>
    let onFocusRow: () -> Void
    let onScrollSteps: (Int) -> Void
    let onResetKnob: () -> Void

    func makeNSView(context: Context) -> Region { Region() }

    func updateNSView(_ view: Region, context: Context) {
        view.currentValue = currentValue
        view.range = range
        view.onFocusRow = onFocusRow
        view.onScrollSteps = onScrollSteps
        view.onResetKnob = onResetKnob
        view.active = active
    }

    static func dismantleNSView(_ view: Region, coordinator: ()) {
        view.active = false
    }

    final class Region: NSView {
        var currentValue: Double = 0
        var range: ClosedRange<Double> = 0...1
        var onFocusRow: (() -> Void)?
        var onScrollSteps: ((Int) -> Void)?
        var onResetKnob: (() -> Void)?
        var active = false { didSet { updateMonitor() } }

        private var monitor: Any?
        private var scrollAccumulator = SliderScrollAccumulator()
        private var beganScrollHere = false
        private var capturedScrollGesture = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateMonitor()
        }

        private func updateMonitor() {
            if active, window != nil {
                guard monitor == nil else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown]) { [weak self] event in
                    guard let self, self.active, self.window === event.window else { return event }
                    let localPoint = self.convert(event.locationInWindow, from: nil)
                    guard self.visibleRect.contains(localPoint) else { return event }
                    return self.handle(event, localPoint: localPoint)
                }
            } else if let monitor {
                beganScrollHere = false
                capturedScrollGesture = false
                scrollAccumulator.reset()
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handle(_ event: NSEvent, localPoint: NSPoint) -> NSEvent? {
            switch event.type {
            case .leftMouseDown:
                guard !event.modifierFlags.contains(.control) else { return event }
                if event.clickCount == 1 {
                    onFocusRow?()
                    return event
                }
                if event.clickCount == 2,
                   SliderBehavior.isPointOnKnob(
                       x: Double(localPoint.x),
                       trackWidth: Double(bounds.width),
                       value: currentValue,
                       range: range,
                       isRightToLeft: userInterfaceLayoutDirection == .rightToLeft
                   ) {
                    onResetKnob?()
                    return nil
                }
                return event

            case .scrollWheel:
                if !event.momentumPhase.isEmpty {
                    let shouldConsume = capturedScrollGesture
                    if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) {
                        capturedScrollGesture = false
                    }
                    return shouldConsume ? nil : event
                }
                if !event.phase.isEmpty {
                    if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
                        beganScrollHere = true
                        capturedScrollGesture = true
                        scrollAccumulator.reset()
                    }
                    guard beganScrollHere else {
                        capturedScrollGesture = false
                        return event
                    }
                    if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                        beganScrollHere = false
                        scrollAccumulator.reset()
                    }
                } else {
                    capturedScrollGesture = false
                }
                let steps = scrollAccumulator.consume(
                    deltaX: Double(event.scrollingDeltaX),
                    deltaY: Double(event.scrollingDeltaY),
                    isPrecise: event.hasPreciseScrollingDeltas,
                    shiftHeld: event.modifierFlags.contains(.shift)
                )
                if steps != 0 {
                    onScrollSteps?(steps)
                }
                let hasDelta = event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0
                return (capturedScrollGesture || hasDelta) ? nil : event

            default:
                return event
            }
        }
    }
}

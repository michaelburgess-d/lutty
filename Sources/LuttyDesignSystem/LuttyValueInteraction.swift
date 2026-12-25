import AppKit
import LuttyCore
import SwiftUI

// The one way to change a value: `LuttySlider`, `LuttyInlineSliderRow`, `LuttyScrubberPill` and `LuttyColourWheel`
// all drag, step, scroll, type, reset and speak through this file. The rules themselves are in LuttyCore
// (`ValueInteraction.swift`), where they are tested.
//
// - Drag, with ⌥ or ⇧ ten times finer from the moment the key goes down. Double-click resets.
// - Arrows move one step and ⇧ arrows ten. Home and End go to the limits.
// - Click the number, or press Return or a digit, to type. Return applies and Escape cancels.
// - Scrolling up and down moves the panel, unless the person chose in Settings that it changes the value. Sideways,
//   with ⌥, or while the control has focus, it changes the value.
// - Each drag, burst of keys, scroll or run of VoiceOver steps reports one began and one ended, so it is one undo step.

// MARK: - Editing session

/// Reports editing began and ended in pairs, and ends a burst of keys or scrolling once it pauses.
@MainActor
final class LuttyEditSession {
    private var group = ValueGestureGroup()
    /// The caller that heard "began", so it is also the one that hears "ended", even if the view moved to another item.
    private var target: ((Bool) -> Void)?
    private var ending: Task<Void, Never>?
    /// The sessions that have reported "began" and not yet "ended".
    private static let open = NSHashTable<LuttyEditSession>.weakObjects()

    /// Ends every open session, so a burst of keys counts for the file it was made on.
    fileprivate static func endAll() {
        for session in open.allObjects { session.end() }
    }

    func begin(_ source: ValueGestureGroup.Source, reportingTo report: @escaping (Bool) -> Void) {
        ending?.cancel()
        ending = nil
        Self.open.add(self)
        for editing in group.begin(source) {
            if editing { target = report }
            target?(editing)
        }
        if source.pause > 0 { end(after: source.pause) }
    }

    func end(after pause: TimeInterval) {
        ending?.cancel()
        ending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(pause))
            guard !Task.isCancelled else { return }
            self?.end()
        }
    }

    func end() {
        ending?.cancel()
        ending = nil
        Self.open.remove(self)
        let report = target
        target = nil
        for editing in group.end() { report?(editing) }
    }
}

/// Edits that are still open when the thing being edited is about to change.
@MainActor
package enum LuttyOpenEdits {
    /// Applies what is being typed and ends any burst of keys. Call it before another file is shown, because most
    /// controls write to the file on screen.
    package static func finish() {
        if let window = NSApp.keyWindow, window.firstResponder is NSText { window.makeFirstResponder(nil) }
        LuttyEditSession.endAll()
    }
}

/// True while ⌥ or ⇧ is held, which makes a drag fine.
@MainActor
private var isFineDrag: Bool {
    !NSEvent.modifierFlags.isDisjoint(with: [.option, .shift])
}

// MARK: - What a control changes

/// Everything the shared behaviour needs to know about one value. Controls build it afresh each time they draw.
@MainActor
struct LuttyValueSpec {
    /// The spoken name, also used in "Reset Contrast".
    let name: String
    let value: Binding<Double>
    let track: ValueTrack
    /// Rounding while dragging. Nil drags smoothly.
    var step: Double?
    /// One arrow press or one scroll step.
    let keyStep: Double
    /// One ⌥-arrow press. Nil leaves ⌥-arrows to the app.
    var optionKeyStep: Double? = nil
    var quantize: ((Double) -> Double)?
    var fineFactor = ValueDrag.fineFactor
    /// The value as the control shows it.
    let readout: String
    /// Overrides the unit worked out from `readout`.
    var unit: SliderValueUnit?
    /// Another value and how it reads, for controls that can show a word such as "Off".
    var sample: (() -> (value: Double, readout: String))?
    var mixed = false
    /// Nil when the control has no reset.
    var resetTo: Double?
    var isAtDefault = true
    /// Runs in place of writing `resetTo`, for values whose default isn't a number.
    var onReset: (() -> Void)?
    let onEditingChanged: (Bool) -> Void

    var canReset: Bool { resetTo != nil && !isAtDefault }
}

// MARK: - Shared behaviour for one value

@MainActor
final class LuttyValueInteraction: ObservableObject {
    @Published private(set) var isEntering = false
    @Published private(set) var entryMessage: String?
    @Published private(set) var isDragging = false
    @Published var isHovered = false
    /// A value typed or dragged finely. It is shown in full, even where the control normally rounds.
    @Published private var exactValue: Double?

    private(set) var entryText = ""
    /// True when a digit opened the field, so typing carries on after it.
    private(set) var entryWasSeeded = false
    /// Where the number is drawn, for a control whose whole surface drags.
    var readoutFrame = CGRect.null
    /// Gives the control keyboard focus.
    private var takeFocus: () -> Void = {}

    private var spec: LuttyValueSpec?
    private var isEnabled = true
    private let session = LuttyEditSession()
    private var presses = ValuePressTracker()
    private var drag: ValueDrag?
    private var isPressed = false
    private var pressLocation = CGPoint.zero
    private var pressChangedValue = false
    private var pressIsReset = false
    private var knownFormat: ValueEntryFormat?
    private var openingText = ""
    /// The value the field was opened for, and how it reads. The control may show something else by the time typing
    /// ends.
    private var entry: (spec: LuttyValueSpec, format: ValueEntryFormat)?

    /// Call while drawing, so every action uses the current value.
    func configure(_ spec: LuttyValueSpec, isEnabled: Bool, takeFocus: @escaping () -> Void) {
        self.spec = spec
        self.isEnabled = isEnabled
        self.takeFocus = takeFocus
    }

    // MARK: Changing the value

    private func set(_ next: Double, exact: Bool = false, on target: LuttyValueSpec? = nil) {
        guard let spec = target ?? self.spec else { return }
        let next = spec.track.clamped(next)
        let remembered = exact ? next : nil
        if exactValue != remembered { exactValue = remembered }
        if spec.mixed || next != spec.value.wrappedValue { spec.value.wrappedValue = next }
    }

    private func rounded(_ value: Double, fine: Bool) -> Double {
        guard let spec else { return value }
        if let quantize = spec.quantize { return spec.track.clamped(quantize(value)) }
        guard fine else { return spec.track.snapped(value, step: spec.step) }
        return spec.track.snapped(value, step: (spec.step ?? spec.keyStep) * spec.fineFactor)
    }

    /// Moves by whole steps, for keys, scrolling and VoiceOver.
    func step(by steps: Int, stepSize: Double? = nil, from source: ValueGestureGroup.Source) {
        guard let spec, isEnabled, !isEntering, steps != 0 else { return }
        session.begin(source, reportingTo: spec.onEditingChanged)
        let delta = stepSize ?? spec.keyStep
        set(SliderBehavior.nudge(spec.value.wrappedValue, by: steps, step: delta, in: spec.track.range,
                                 anchor: spec.track.neutral, quantize: spec.quantize),
            exact: stepSize != nil && spec.quantize == nil)
    }

    /// What dragging and clicking do here, for the status bar.
    var pointerHint: String? {
        HoverHints.line("⌥ drag for small steps", spec?.resetTo == nil ? nil : "Double-click resets")
    }

    let hintID = UUID().uuidString

    /// Puts back the default as one undo step. Inside a drag or click it joins that gesture.
    func reset() {
        cancelEntry(keepingFocus: false)
        let joinsPress = pressIsReset
        guard let spec, isEnabled, let resetTo = spec.resetTo,
              spec.canReset || spec.mixed || (joinsPress && pressChangedValue) else { return }
        session.begin(joinsPress ? .pointer : .reset, reportingTo: spec.onEditingChanged)
        exactValue = nil
        if let onReset = spec.onReset {
            onReset()
        } else {
            set(resetTo)
        }
        if !joinsPress { session.end() }
    }

    /// Ends anything unfinished, when the control goes away, is disabled or loses focus.
    func close() {
        if isEnabled { entryLostFocus() } else { cancelEntry(keepingFocus: false) }
        isPressed = false
        drag = nil
        if isDragging { isDragging = false }
        session.end()
    }

    func focusChanged(_ focused: Bool) {
        // A drag carries on without focus.
        if !focused, !isPressed { session.end() }
    }

    // MARK: Pointer

    /// Follows a press and drag. `width` is the length of the track, and `jumpTo` the fraction under the pointer for
    /// a control whose track can be clicked, or nil to move from the current value.
    func pointerMoved(_ gesture: DragGesture.Value, width: CGFloat, jumpTo: Double? = nil) {
        guard let spec, isEnabled, width > 0 else { return }
        let fine = isFineDrag
        if !isPressed {
            // Pressing the track finishes any typing first, as its own undo step.
            entryLostFocus()
            isPressed = true
            pressLocation = gesture.startLocation
            pressIsReset = presses.press(
                x: gesture.startLocation.x, y: gesture.startLocation.y,
                time: gesture.time.timeIntervalSinceReferenceDate, interval: NSEvent.doubleClickInterval
            ) && spec.resetTo != nil
            takeFocus()
            if pressIsReset {
                reset()
                return
            }
            session.end()
            pressChangedValue = false
            if let jumpTo, !fine {
                drag = ValueDrag(track: spec.track, fromFraction: jumpTo, fineFactor: spec.fineFactor)
                startDragging(spec)
                let next = rounded(spec.track.value(at: jumpTo), fine: false)
                pressChangedValue = next != spec.value.wrappedValue
                set(next)
            } else {
                drag = ValueDrag(track: spec.track, from: spec.value.wrappedValue, fineFactor: spec.fineFactor)
            }
        }
        guard !pressIsReset, drag != nil else { return }
        if !isDragging || pressChangedValue {
            // A small slip of the hand is still a click.
            guard abs(gesture.translation.width) >= 2 else { return }
            pressChangedValue = false
            if !isDragging { startDragging(spec) }
        }
        guard let next = drag?.move(to: Double(gesture.translation.width / width), fine: fine) else { return }
        set(rounded(next, fine: fine), exact: fine && spec.quantize == nil)
    }

    private func startDragging(_ spec: LuttyValueSpec) {
        isDragging = true
        session.begin(.pointer, reportingTo: spec.onEditingChanged)
    }

    /// The press ended. A click on the number opens it for typing.
    func pointerReleased() {
        guard isPressed else { return }
        let opensEntry = !pressIsReset && !isDragging
            && readoutFrame.insetBy(dx: -6, dy: -12).contains(pressLocation)
        isPressed = false
        drag = nil
        if isDragging { isDragging = false }
        if pressChangedValue, !pressIsReset, spec?.resetTo != nil {
            // Wait for a second click, so a double click is one undo step from start to finish.
            session.end(after: NSEvent.doubleClickInterval)
        } else {
            session.end()
        }
        if pressIsReset { pressChangedValue = false }
        pressIsReset = false
        if opensEntry { beginEntry() }
    }

    // MARK: Keys

    func handle(_ press: KeyPress) -> KeyPress.Result {
        guard let spec, !isEntering, press.modifiers.isDisjoint(with: [.command, .control]),
              let key = Self.valueKey(press) else { return .ignored }
        if press.modifiers.contains(.option) {
            guard let optionStep = spec.optionKeyStep, !press.modifiers.contains(.shift) else { return .ignored }
            let direction: Int
            switch key {
            case .right, .up: direction = 1
            case .left, .down: direction = -1
            default: return .ignored
            }
            step(by: direction, stepSize: optionStep, from: .keyboard)
            return .handled
        }
        guard let command = ValueKeyCommand.command(for: key, shift: press.modifiers.contains(.shift),
                                                    range: spec.track.range) else { return .ignored }
        switch command {
        case .step(let steps):
            step(by: steps, from: .keyboard)
        case .lowest, .highest:
            session.begin(.keyboard, reportingTo: spec.onEditingChanged)
            set(command == .lowest ? spec.track.range.lowerBound : spec.track.range.upperBound)
        case .type(let text):
            beginEntry(typing: text)
        }
        return .handled
    }

    static func valueKey(_ press: KeyPress) -> ValueKey? {
        switch press.key {
        case .leftArrow: .left
        case .rightArrow: .right
        case .upArrow: .up
        case .downArrow: .down
        case .home: .home
        case .end: .end
        case .return: .returnKey
        default: press.characters.count == 1 ? press.characters.first.map(ValueKey.character) : nil
        }
    }

    // MARK: Typing

    private var format: ValueEntryFormat {
        guard let spec else { return ValueEntryFormat(unit: .plain) }
        if let unit = spec.unit { return ValueEntryFormat(unit: unit) }
        let range = spec.track.range
        if !spec.mixed,
           let format = ValueEntryFormat.infer(readout: spec.readout, value: spec.value.wrappedValue, range: range) {
            knownFormat = format
            return format
        }
        if let knownFormat { return knownFormat }
        if let sample = spec.sample?(),
           let format = ValueEntryFormat.infer(readout: sample.readout, value: sample.value, range: range) {
            return format
        }
        return ValueEntryFormat(unit: .plain)
    }

    /// Opens the value field, starting with `typed` or with the current value selected.
    func beginEntry(typing typed: String = "") {
        guard let spec, isEnabled, !isEntering else { return }
        session.end()
        let format = self.format
        entry = (spec, format)
        openingText = spec.mixed ? "" : format.startingText(readout: readout, value: spec.value.wrappedValue)
        entryText = typed.isEmpty ? openingText : typed
        entryWasSeeded = !typed.isEmpty
        entryMessage = nil
        isEntering = true
    }

    func entryChanged(_ text: String) {
        entryText = text
        if entryMessage != nil { entryMessage = nil }
    }

    /// Return: applies the text, or keeps the field open and says what can be typed.
    func submitEntry() {
        guard isEntering, let (spec, format) = entry else { return }
        guard entryText != openingText else { return cancelEntry(keepingFocus: true) }
        switch format.parse(entryText, range: spec.track.range, quantize: spec.quantize) {
        case .value(let value):
            endEntry()
            commit(value, spec)
            restoreFocus()
        case .rejected(let message):
            entryMessage = message
            luttyAnnounce(message, urgent: true)
        }
    }

    /// Clicking or tabbing away applies a value that can be used and drops one that can't.
    func entryLostFocus() {
        guard isEntering, let (spec, format) = entry else { return }
        endEntry()
        guard entryText != openingText,
              case .value(let value) = format.parse(entryText, range: spec.track.range, quantize: spec.quantize) else {
            return
        }
        commit(value, spec)
    }

    func cancelEntry(keepingFocus: Bool) {
        guard isEntering else { return }
        endEntry()
        if keepingFocus { restoreFocus() }
    }

    private func endEntry() {
        isEntering = false
        entryMessage = nil
        entry = nil
    }

    private func commit(_ value: Double, _ spec: LuttyValueSpec) {
        session.begin(.entry, reportingTo: spec.onEditingChanged)
        set(value, exact: spec.quantize == nil, on: spec)
        session.end()
    }

    /// The control can take focus again once the field has gone.
    private func restoreFocus() {
        DispatchQueue.main.async { [weak self] in self?.takeFocus() }
    }

    // MARK: Showing the value

    /// What the control shows: the caller's text, with more decimal places when a finer value would be rounded away.
    var readout: String {
        guard let spec else { return "" }
        guard !spec.mixed, let exactValue, abs(exactValue - spec.value.wrappedValue) < 1e-9 else { return spec.readout }
        let format = self.format
        guard !format.isClock else { return spec.readout }
        return SliderBehavior.honestReadout(
            value: exactValue, callerReadout: spec.readout, unit: format.unit, resetTo: spec.track.neutral,
            step: spec.keyStep, range: spec.track.range,
            extraFractionDigits: SliderBehavior.minimumFractionDigits(
                forDisplayValue: exactValue * format.unit.displayScale)
        )
    }
}

// MARK: - Input shared by every value control

extension View {
    /// Keys, scrolling, hover and focus for a value control, and closing its gesture when it goes away.
    func luttyValueInput(
        focused: FocusState<Bool>.Binding,
        keys: LuttyOwnedKeys = [.arrows, .returnKey, .digits],
        ringOutset: CGFloat = 0,
        cornerRadius: CGFloat = LuttyTheme.controlCornerRadius,
        onKey: @escaping (KeyPress) -> KeyPress.Result,
        onScroll: @escaping (Int) -> Void,
        onHover: @escaping (Bool) -> Void,
        onFocus: @escaping (Bool) -> Void,
        onClose: @escaping () -> Void
    ) -> some View {
        modifier(LuttyValueInput(focused: focused, keys: keys, ringOutset: ringOutset, cornerRadius: cornerRadius,
                                 onKey: onKey, onScroll: onScroll, onHover: onHover, onFocus: onFocus,
                                 onClose: onClose))
    }

    /// The same, for a control with one value.
    func luttyValueInput(_ interaction: LuttyValueInteraction, focused: FocusState<Bool>.Binding,
                         keys: LuttyOwnedKeys = [.arrows, .returnKey, .digits],
                         ringOutset: CGFloat = 0,
                         cornerRadius: CGFloat = LuttyTheme.controlCornerRadius) -> some View {
        luttyValueInput(
            focused: focused, keys: keys, ringOutset: ringOutset, cornerRadius: cornerRadius,
            onKey: { interaction.handle($0) },
            onScroll: { interaction.step(by: $0, from: .scroll) },
            onHover: {
                interaction.isHovered = $0
                LuttyHintStore.shared.hover(interaction.hintID, $0 ? interaction.pointerHint : nil)
            },
            onFocus: { interaction.focusChanged($0) },
            onClose: {
                interaction.close()
                LuttyHintStore.shared.hover(interaction.hintID, nil)
            }
        )
    }

    /// The spoken name, value and actions. While the number is being typed, the field speaks for itself.
    func luttyValueAccessibility(_ interaction: LuttyValueInteraction, name: String, readout: String,
                                 canReset: Bool) -> some View {
        accessibilityElement(children: interaction.isEntering ? .contain : .ignore)
            .accessibilityLabel(name)
            .accessibilityValue(readout)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: interaction.step(by: 1, from: .assistive)
                case .decrement: interaction.step(by: -1, from: .assistive)
                @unknown default: break
                }
            }
            .accessibilityActions {
                Button("Enter Value for \(name)") { interaction.beginEntry() }
                if canReset { Button("Reset \(name)") { interaction.reset() } }
            }
    }
}

private struct LuttyValueInput: ViewModifier {
    let focused: FocusState<Bool>.Binding
    let keys: LuttyOwnedKeys
    let ringOutset: CGFloat
    let cornerRadius: CGFloat
    let onKey: (KeyPress) -> KeyPress.Result
    let onScroll: (Int) -> Void
    let onHover: (Bool) -> Void
    let onFocus: (Bool) -> Void
    let onClose: () -> Void
    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        let isFocused = focused.wrappedValue
        content
            .background {
                LuttyValueScrollArea(active: hover.isHovered && isEnabled, focused: isFocused, onSteps: onScroll)
                    .accessibilityHidden(true)
            }
            .overlay {
                Color.clear
                    .luttyFocusRing(isFocused, cornerRadius: cornerRadius)
                    .padding(-ringOutset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .focusable(interactions: .edit)
            .focused(focused)
            .focusEffectDisabled()
            .luttyOwnsKeys(keys, focused: isFocused)
            .onKeyPress(phases: [.down, .repeat]) { isEnabled ? onKey($0) : .ignored }
            .onHover { inside in
                hover.isHovered = inside
                onHover(inside && isEnabled)
            }
            .onChange(of: isFocused) { _, focused in onFocus(focused) }
            .onChange(of: isEnabled) { _, enabled in
                guard !enabled else { return }
                onHover(false)
                onClose()
            }
            .onDisappear { onClose() }
    }
}

/// Listens for scrolling while the pointer is over the control. It never takes clicks.
private struct LuttyValueScrollArea: NSViewRepresentable {
    let active: Bool
    let focused: Bool
    let onSteps: (Int) -> Void

    func makeNSView(context: Context) -> Region { Region() }

    func updateNSView(_ view: Region, context: Context) {
        view.isFocused = focused
        view.onSteps = onSteps
        view.active = active
    }

    static func dismantleNSView(_ view: Region, coordinator: ()) {
        view.active = false
    }

    final class Region: NSView {
        var isFocused = false
        var onSteps: ((Int) -> Void)?
        var active = false { didSet { if active != oldValue { updateMonitor() } } }

        private var router = ValueScrollRouter()
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateMonitor()
        }

        private func updateMonitor() {
            if active, window != nil {
                guard monitor == nil else { return }
                router.pointerArrived(at: ProcessInfo.processInfo.systemUptime)
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    guard let self else { return event }
                    return self.handle(event)
                }
            } else if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            guard active, let window, event.window === window,
                  visibleRect.contains(convert(event.locationInWindow, from: nil)) else { return event }
            let phase: ValueScrollEvent.Phase
            if event.phase.isEmpty {
                phase = .none
            } else if event.phase.contains(.mayBegin) {
                return event
            } else if event.phase.contains(.began) {
                phase = .began
            } else if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                phase = .ended
            } else {
                phase = .changed
            }
            let outcome = router.route(
                ValueScrollEvent(
                    deltaX: Double(event.scrollingDeltaX), deltaY: Double(event.scrollingDeltaY),
                    isPrecise: event.hasPreciseScrollingDeltas, phase: phase,
                    isMomentum: !event.momentumPhase.isEmpty,
                    isDirectionInverted: event.isDirectionInvertedFromDevice,
                    optionHeld: event.modifierFlags.contains(.option), time: event.timestamp
                ),
                focused: isFocused,
                overControl: LuttyDesignPreferences.shared.valueScroll
            )
            guard case .changesValue(let steps) = outcome else { return event }
            if steps != 0 { onSteps?(steps) }
            return nil
        }
    }
}

// MARK: - The number, and typing over it

/// A control's value. Click it to type a new one.
struct LuttyValueReadout: View {
    @ObservedObject var interaction: LuttyValueInteraction
    let name: String
    let readout: String
    var colour = LuttyTheme.secondary
    /// Fixed width, or nil to fit the number.
    var width: CGFloat?
    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        if interaction.isEntering {
            LuttyValueField(interaction: interaction, name: name)
                .frame(width: max(width ?? 0, 64))
        } else {
            Text(readout)
                .font(LuttyTheme.secondaryFont)
                .monospacedDigit()
                .foregroundStyle(hover.isHovered && isEnabled ? LuttyTheme.primary : colour)
                .lineLimit(1)
                .minimumScaleFactor(0.88)
                .frame(width: width, alignment: .trailing)
                .frame(minHeight: 24)
                .contentShape(Rectangle())
                .onHover { hover.isHovered = $0 }
                .onTapGesture { if isEnabled { interaction.beginEntry() } }
        }
    }
}

/// The field for typing a value, outlined like the app's other fields.
struct LuttyValueField: View {
    @ObservedObject var interaction: LuttyValueInteraction
    let name: String
    var fontSize: CGFloat = 12.5

    var body: some View {
        LuttyValueTextField(interaction: interaction, name: name, fontSize: fontSize)
            .frame(height: 16)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(LuttyTheme.canvas, in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                    .strokeBorder(interaction.entryMessage == nil ? LuttyTheme.accent : LuttyTheme.warning,
                                  lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

/// Says why the typed text can't be used. Shown under the control while the field stays open.
struct LuttyValueEntryMessage: View {
    @ObservedObject var interaction: LuttyValueInteraction

    var body: some View {
        if let message = interaction.entryMessage {
            Label(message, systemImage: "exclamationmark.circle")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.warning)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// An AppKit field, because it can take the keyboard the moment it appears and tell Return, Escape and clicking away
/// apart.
private struct LuttyValueTextField: NSViewRepresentable {
    let interaction: LuttyValueInteraction
    let name: String
    let fontSize: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(interaction) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.alignment = .right
        field.font = .monospacedDigitSystemFont(ofSize: fontSize, weight: .regular)
        field.textColor = LuttyTheme.primaryNSColor
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.stringValue = interaction.entryText
        field.placesCaretAtEnd = interaction.entryWasSeeded
        field.delegate = context.coordinator
        field.setAccessibilityLabel("\(name) value")
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.interaction = interaction
        field.setAccessibilityLabel("\(name) value")
        field.setAccessibilityHelp(interaction.entryMessage ?? "Return applies the value. Escape cancels.")
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var interaction: LuttyValueInteraction

        init(_ interaction: LuttyValueInteraction) {
            self.interaction = interaction
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            interaction.entryChanged(field.stringValue)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            interaction.entryLostFocus()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                interaction.submitEntry()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                interaction.cancelEntry(keepingFocus: true)
                return true
            default:
                return false
            }
        }
    }

    final class Field: NSTextField {
        var placesCaretAtEnd = false
        private var tookFocus = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, !tookFocus else { return }
            tookFocus = true
            // Wait until SwiftUI has finished placing the field.
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window, window.makeFirstResponder(self) else { return }
                if self.placesCaretAtEnd {
                    self.currentEditor()?.selectedRange = NSRange(location: (self.stringValue as NSString).length,
                                                                  length: 0)
                } else {
                    self.selectText(nil)
                }
            }
        }
    }
}

// MARK: - Colour wheel

/// The same behaviour for the colour wheel's two dimensions. Arrows move the puck. Scrolling and VoiceOver steps make
/// the tint stronger or weaker.
@MainActor
final class LuttyWheelInteraction: ObservableObject {
    @Published private(set) var isDragging = false
    private var takeFocus: () -> Void = {}
    private var isEnabled = true
    private var balance: Binding<ColourBalance>?
    private var onEditingChanged: (Bool) -> Void = { _ in }
    private var onReset: () -> Void = {}
    private let session = LuttyEditSession()
    private var presses = ValuePressTracker()
    private var drag: ColourWheelDrag?
    private var isPressed = false
    private var pressIsReset = false
    private var clickIsPending = false
    private var grabbedPuck = false
    /// The puck before rounding to whole per cents, so small steps add up in a straight line.
    private var unrounded: ColourWheelPoint?

    func configure(balance: Binding<ColourBalance>, onEditingChanged: @escaping (Bool) -> Void,
                   onReset: @escaping () -> Void, isEnabled: Bool, takeFocus: @escaping () -> Void) {
        self.isEnabled = isEnabled
        self.takeFocus = takeFocus
        self.balance = balance
        self.onEditingChanged = onEditingChanged
        self.onReset = onReset
    }

    private var point: ColourWheelPoint {
        guard let current = balance?.wrappedValue else { return ColourWheelPoint(x: 0, y: 0) }
        if let unrounded, ColourBalance(unrounded) == current { return unrounded }
        return current.point
    }

    private func set(_ point: ColourWheelPoint) {
        unrounded = point.onWheel
        let next = ColourBalance(point)
        if balance?.wrappedValue != next { balance?.wrappedValue = next }
    }

    private func move(_ source: ValueGestureGroup.Source, _ change: (ColourWheelPoint) -> ColourWheelPoint) {
        guard isEnabled else { return }
        session.begin(source, reportingTo: onEditingChanged)
        set(change(point))
    }

    func strengthen(by steps: Int, from source: ValueGestureGroup.Source) {
        move(source) { $0.strengthened(by: Double(steps) * 0.01) }
    }

    func nudge(_ direction: ColourWheelDirection) {
        move(.assistive) { $0.moved(toward: direction, by: 0.05) }
    }

    func reset() {
        guard isEnabled, balance?.wrappedValue.isNeutral == false else { return }
        session.begin(.reset, reportingTo: onEditingChanged)
        unrounded = nil
        onReset()
        session.end()
    }

    func close() {
        isPressed = false
        clickIsPending = false
        drag = nil
        if isDragging { isDragging = false }
        session.end()
    }

    func focusChanged(_ focused: Bool) {
        if !focused, !isPressed { session.end() }
    }

    func pointerMoved(_ gesture: DragGesture.Value, centre: CGFloat, radius: CGFloat) {
        guard isEnabled, radius > 0 else { return }
        let pointer = ColourWheelPoint(x: Double((gesture.location.x - centre) / radius),
                                       y: Double((gesture.location.y - centre) / radius))
        if !isPressed {
            isPressed = true
            pressIsReset = presses.press(
                x: gesture.startLocation.x, y: gesture.startLocation.y,
                time: gesture.time.timeIntervalSinceReferenceDate, interval: NSEvent.doubleClickInterval)
            takeFocus()
            if pressIsReset {
                // Still inside the first click's gesture, so the click and the reset are one undo step.
                session.begin(.pointer, reportingTo: onEditingChanged)
                unrounded = nil
                set(ColourWheelPoint(x: 0, y: 0))
                return
            }
            session.end()
            let puck = point
            grabbedPuck = hypot(pointer.x - puck.x, pointer.y - puck.y) * Double(radius) <= 9
            drag = ColourWheelDrag(from: puck, grabbedAt: grabbedPuck ? pointer : nil)
            isDragging = true
            clickIsPending = true
            session.begin(.pointer, reportingTo: onEditingChanged)
        }
        guard !pressIsReset, drag != nil else { return }
        if hypot(gesture.translation.width, gesture.translation.height) >= 2 { clickIsPending = false }
        // Clicking the puck without moving it changes nothing.
        guard !(grabbedPuck && clickIsPending) else { return }
        guard let next = drag?.move(to: pointer, fine: isFineDrag) else { return }
        set(next)
    }

    func pointerReleased() {
        guard isPressed else { return }
        isPressed = false
        drag = nil
        if isDragging { isDragging = false }
        if clickIsPending, !pressIsReset {
            session.end(after: NSEvent.doubleClickInterval)
        } else {
            clickIsPending = false
            session.end()
        }
        pressIsReset = false
    }

    func handle(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        if press.key == .delete || press.key == .deleteForward {
            reset()
            return .handled
        }
        guard let key = LuttyValueInteraction.valueKey(press) else { return .ignored }
        let amount = press.modifiers.contains(.shift) ? 0.1 : 0.01
        switch key {
        case .left: move(.keyboard) { $0.moved(x: -amount, y: 0) }
        case .right: move(.keyboard) { $0.moved(x: amount, y: 0) }
        case .up: move(.keyboard) { $0.moved(x: 0, y: -amount) }
        case .down: move(.keyboard) { $0.moved(x: 0, y: amount) }
        case .home: move(.keyboard) { _ in ColourWheelPoint(x: 0, y: 0) }
        case .end: move(.keyboard) { $0.strength > 0 ? $0.strengthened(by: 1) : $0 }
        case .returnKey, .character: return .ignored
        }
        return .handled
    }
}

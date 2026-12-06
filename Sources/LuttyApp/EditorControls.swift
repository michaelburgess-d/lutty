import AppKit
import LuttyCore
import SwiftUI

struct LuttyIconButton: View {
    let title: String
    let systemImage: String
    var detail: String?
    var shortcut: ShortcutAction?
    var role: ButtonRole?
    var prominent = false
    var showsTitle = false
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            if showsTitle {
                Label(title, systemImage: systemImage)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Image(systemName: systemImage)
            }
        }
            .buttonStyle(LuttyButtonStyle(prominent: prominent))
            .accessibilityLabel(title)
            .optionTooltip(title, detail: detail ?? "", action: shortcut)
    }
}

/// The app's button: flat and dark, with a hairline outline on the pane's own background. A prominent button, the
/// section's main action or the chosen one of a set, has the accent outline and accent content instead.
struct LuttyButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? Color.red :
                             prominent ? LuttyTheme.accent : LuttyTheme.primary)
            .padding(.horizontal, 8)
            .frame(minWidth: LuttyTheme.actionMinSize, minHeight: LuttyTheme.actionMinSize)
            .background {
                ZStack {
                    if configuration.isPressed {
                        RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                            .fill(LuttyTheme.primary.opacity(0.1))
                    }
                    LuttyTheme.optionSurface(selected: prominent)
                }
            }
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.42)
    }
}

struct LuttyIconMenu<Content: View>: View {
    let title: String
    let systemImage: String
    var detail: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        // The button menu style with the plain button style draws the label as given. The borderless menu style
        // reduces it to a tinted image and drops its surface.
        Menu(content: content) {
            Image(systemName: systemImage)
                .foregroundStyle(LuttyTheme.primary)
                .frame(width: LuttyTheme.actionMinSize, height: LuttyTheme.actionMinSize)
                .background { LuttyTheme.optionSurface(selected: false) }
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(title)
        .optionTooltip(title, detail: detail ?? "")
    }
}

struct LuttyChoice<Value: Hashable>: Identifiable {
    let id: Value
    let title: String

    init(_ id: Value, _ title: String) {
        self.id = id
        self.title = title
    }
}

/// A labelled control row: the label at the leading edge and the control at the pane's trailing edge, on the same
/// row height everywhere. Every labelled row in an inspector uses it, so labels share one edge and controls another.
///
/// With `field` set, the control is at least `LuttyTheme.formFieldWidth` wide, so pickers and text fields line up
/// on both edges. A longer value grows toward the label, which wraps to two lines before the value truncates.
/// VoiceOver reads the control, which carries its own label; the visible label is hidden from it.
struct LuttyFormRow<Control: View>: View {
    let title: String
    var field = false
    @ViewBuilder let control: () -> Control

    init(_ title: String, field: Bool = false, @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.field = field
        self.control = control
    }

    var body: some View {
        LuttyFormRowLayout(fieldWidth: field ? LuttyTheme.formFieldWidth : 0, rowHeight: LuttyTheme.formRowHeight) {
            Text(title)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityHidden(true)
            control()
        }
    }
}

/// A labelled read-only value on the form grid: the label at the leading edge, the value at the trailing edge.
struct LuttyValueRow: View {
    let title: String
    let value: String

    init(_ title: String, value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        LuttyFormRowLayout(fieldWidth: 0, rowHeight: 0) {
            Text(title).foregroundStyle(LuttyTheme.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Text(value).multilineTextAlignment(.trailing).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}

/// Places a form row's label and control. The control takes its own width, or the field width if that is wider,
/// and ends at the trailing edge; the label takes what is left. Without a width, as under `fixedSize`, both take
/// their own widths side by side.
private struct LuttyFormRowLayout: Layout {
    var fieldWidth: CGFloat
    var rowHeight: CGFloat
    var spacing: CGFloat = 10
    /// The label keeps this much, or its own width if narrower, before the control starts to truncate.
    var reservedLabel: CGFloat = 76

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let widths = widths(proposal.width, subviews)
        let label = subviews[0].sizeThatFits(ProposedViewSize(width: widths.label, height: nil))
        let control = subviews[1].sizeThatFits(ProposedViewSize(width: widths.control, height: nil))
        let width: CGFloat
        if let proposed = proposal.width, proposed.isFinite {
            width = proposed
        } else {
            width = widths.label + spacing + widths.control
        }
        return CGSize(width: width, height: max(label.height, control.height, rowHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let widths = widths(bounds.width, subviews)
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: widths.label, height: nil))
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing,
                          proposal: ProposedViewSize(width: widths.control, height: nil))
    }

    private func widths(_ available: CGFloat?, _ subviews: Subviews) -> (label: CGFloat, control: CGFloat) {
        let labelIdeal = subviews[0].sizeThatFits(.unspecified).width
        let controlIdeal = max(subviews[1].sizeThatFits(.unspecified).width, fieldWidth)
        guard let available, available.isFinite else { return (labelIdeal, controlIdeal) }
        let control = max(0, min(controlIdeal, available - spacing - min(labelIdeal, reservedLabel)))
        return (max(0, available - spacing - control), control)
    }
}

/// A slider's title at the leading edge and its value at the trailing edge, above the slider. Every slider row in
/// an inspector has this shape, so the sliders all start and end at the same place.
struct LuttySliderHeader: View {
    let title: String
    let value: String
    var isOverridden = false

    var body: some View {
        HStack(spacing: 5) {
            if isOverridden {
                Circle()
                    .fill(LuttyTheme.accent)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
            Text(title).lineLimit(1)
            Spacer(minLength: 4)
            Text(value).monospacedDigit().foregroundStyle(LuttyTheme.secondary).lineLimit(1)
        }
        .font(LuttyTheme.secondaryFont)
        // The slider itself carries the name and value.
        .accessibilityHidden(true)
    }
}

/// A titled slider with its value and reset button, in the shared slider row shape.
struct LuttySlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double?
    let readout: String
    var resetTo: Double?
    var accessibilityTitle: String?
    var isOverridden = false
    var defaultLabel: String? = nil
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            LuttySliderHeader(title: title, value: readout, isOverridden: isOverridden)
            slider
                .labelsHidden()
                .accessibilityLabel(accessibilityTitle ?? title)
                .accessibilityValue(readout)
                .modifier(OptionalSliderReset(title: accessibilityTitle ?? title, value: $value, resetTo: resetTo,
                                              defaultLabel: defaultLabel,
                                              onReset: { onEditingChanged(false) }))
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
    var defaultLabel: String? = nil
    let onReset: () -> Void

    func body(content: Content) -> some View {
        if let resetTo {
            content.sliderReset(title, value: $value, to: resetTo, defaultLabel: defaultLabel, onReset: onReset)
        } else {
            content
        }
    }
}

struct LuttyPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [LuttyChoice<Value>]
    let showsTitle: Bool
    let accessibilityTitle: String?

    init(
        _ title: String,
        selection: Binding<Value>,
        choices: [LuttyChoice<Value>],
        showsTitle: Bool = true,
        accessibilityTitle: String? = nil
    ) {
        self.title = title
        _selection = selection
        self.choices = choices
        self.showsTitle = showsTitle
        self.accessibilityTitle = accessibilityTitle
    }

    var body: some View {
        if showsTitle { LuttyFormRow(title, field: true) { menu(fills: true) } }
        else { menu(fills: false) }
    }

    /// The value and a chevron on a flat outlined field. In a form row it fills the field column, with the value
    /// at its leading edge and the chevron at its trailing edge; alone it takes the value's width.
    private func menu(fills: Bool) -> some View {
        let current = choices.first { $0.id == selection }?.title ?? "Choose"
        // The button menu style with the plain button style draws this label as given. The borderless menu style
        // reduced it to tinted text after its chevron, with no surface.
        return Menu {
            ForEach(choices) { choice in
                Button {
                    selection = choice.id
                } label: {
                    if selection == choice.id { Label(choice.title, systemImage: "checkmark") }
                    else { Text(choice.title) }
                }
            }
        } label: {
            HStack(spacing: 7) {
                Text(current).lineLimit(1).truncationMode(.tail)
                if fills { Spacer(minLength: 0) }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 9)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: LuttyTheme.formControlHeight)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle ?? title)
        .accessibilityValue(current)
        .disabled(choices.isEmpty)
    }
}

/// A row of icon or titled choices in one outlined group. The chosen one has the accent outline and accent content;
/// the others sit plain on the pane's background.
struct LuttySegments<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [LuttyChoice<Value>]
    let symbol: ((Value) -> String)?
    let showsTitle: Bool
    var detail: (Value) -> String = { _ in "" }
    var shortcut: (Value) -> ShortcutAction? = { _ in nil }

    init(
        title: String,
        selection: Binding<Value>,
        choices: [LuttyChoice<Value>],
        symbol: @escaping (Value) -> String,
        detail: @escaping (Value) -> String = { _ in "" },
        shortcut: @escaping (Value) -> ShortcutAction? = { _ in nil }
    ) {
        self.title = title
        _selection = selection
        self.choices = choices
        self.symbol = symbol
        self.showsTitle = false
        self.detail = detail
        self.shortcut = shortcut
    }

    init(
        title: String,
        selection: Binding<Value>,
        choices: [LuttyChoice<Value>],
        showsTitle: Bool,
        symbol: ((Value) -> String)? = nil,
        detail: @escaping (Value) -> String = { _ in "" },
        shortcut: @escaping (Value) -> ShortcutAction? = { _ in nil }
    ) {
        self.title = title
        _selection = selection
        self.choices = choices
        self.symbol = symbol
        self.showsTitle = showsTitle
        self.detail = detail
        self.shortcut = shortcut
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices) { choice in
                let selected = selection == choice.id
                Button { selection = choice.id } label: {
                    Group {
                        if showsTitle {
                            HStack(spacing: 5) {
                                if let symbolName = symbol?(choice.id) {
                                    Image(systemName: symbolName)
                                        .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                                        .accessibilityHidden(true)
                                }
                                Text(choice.title)
                                    .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 6)
                        } else if let symbolName = symbol?(choice.id) {
                            Image(systemName: symbolName)
                                .font(LuttyTheme.bodyFont.weight(selected ? .semibold : .regular))
                        } else {
                            Text(choice.title)
                                .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, minHeight: LuttyTheme.segmentMinHeight)
                    .background {
                        if selected {
                            LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.fieldCornerRadius)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .optionTooltip(choice.title, detail: detail(choice.id), action: shortcut(choice.id))
            }
        }
        .padding(2)
        .background { LuttyTheme.optionSurface(selected: false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

struct LuttyTextFieldStyle: TextFieldStyle {
    let fill: Color
    let stroke: Color

    func _body(configuration: TextField<_Label>) -> some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
        return configuration
            .textFieldStyle(.plain)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(fill, in: shape)
            .overlay { shape.strokeBorder(stroke).allowsHitTesting(false) }
    }
}

struct LuttyToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .foregroundStyle(configuration.isOn ? LuttyTheme.accent : LuttyTheme.secondary)
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.checkbox)
        }
    }
}

extension View {
    func luttyInputSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
        return background(LuttyTheme.canvas, in: shape)
            .overlay { shape.strokeBorder(LuttyTheme.divider).allowsHitTesting(false) }
    }

    func luttyFormControls() -> some View {
        textFieldStyle(LuttyTextFieldStyle(fill: LuttyTheme.canvas, stroke: LuttyTheme.divider))
            .buttonStyle(LuttyButtonStyle())
            .toggleStyle(LuttyToggleStyle())
    }
}

/// Shared icon label used by plain tray buttons and menus so glyph size, tint, and hit area stay identical.
struct TrayIconGlyph: View {
    let systemImage: String
    var active = false
    var size = LuttyTheme.trayControlSize

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: LuttyTheme.trayGlyphSize, weight: .medium))
            .foregroundStyle(active ? LuttyTheme.accent : LuttyTheme.primary)
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
    }
}

/// A plain icon button for the tray's rows and edge columns: a glyph with no surface behind it, like the
/// transport's Play button. `active` draws it in the accent colour, for the current choice of a toggle.
struct TrayIconButton: View {
    /// The cell in a row: as tall as the Play button.
    static let rowSize = LuttyTheme.trayControlSize
    /// The glyph size, as large as Play and Grab Frame so each icon reads at a glance.
    static let glyphSize: CGFloat = LuttyTheme.trayGlyphSize

    let title: String
    let systemImage: String
    var detail = ""
    var shortcut: ShortcutAction?
    var active = false
    var size = TrayIconButton.rowSize
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            TrayIconGlyph(systemImage: systemImage, active: active, size: size)
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(title)
        .optionTooltip(title, detail: detail, action: shortcut)
    }
}

/// A plain icon menu sharing `TrayIconGlyph` metrics, tooltip, and accessibility semantics with `TrayIconButton`.
/// Uses `.menuStyle(.button).buttonStyle(.plain)` so disabled opacity applies once without template-rendering tint loss.
struct TrayIconMenu<Content: View>: View {
    let title: String
    let systemImage: String
    var detail = ""
    var shortcut: ShortcutAction?
    var active = false
    var size = TrayIconButton.rowSize
    @ViewBuilder let content: () -> Content
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Menu(content: content) {
            TrayIconGlyph(systemImage: systemImage, active: active, size: size)
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(title)
        .optionTooltip(title, detail: detail, action: shortcut)
    }
}

/// Shared secondary/caption description text under an inspector control.
struct LuttyRowNote: View {
    let text: String
    var font: Font = LuttyTheme.secondaryFont

    init(_ text: String, font: Font = LuttyTheme.secondaryFont) {
        self.text = text
        self.font = font
    }

    var body: some View {
        Text(text)
            .font(font)
            .foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Reusable toggle row with optional tooltip detail and optional caption note below.
/// When `caption` is non-empty, `body` wraps the `Toggle` and `LuttyRowNote` in a `VStack`; callers that need
/// view modifiers (such as `.accessibilityIdentifier`) applied directly to the `Toggle` should omit `caption`
/// and place `LuttyRowNote` separately below.
struct LuttyToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    var tooltipTitle: String? = nil
    var detail: String? = nil
    var caption: String? = nil

    var body: some View {
        if let caption, !caption.isEmpty {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                toggleControl
                LuttyRowNote(caption)
            }
        } else {
            toggleControl
        }
    }

    @ViewBuilder private var toggleControl: some View {
        if let detail, !detail.isEmpty {
            Toggle(title, isOn: $isOn)
                .optionTooltip(tooltipTitle ?? title, detail: detail)
        } else {
            Toggle(title, isOn: $isOn)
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
struct LuttyInlineSliderRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var value: Double
    let range: ClosedRange<Double>
    let resetTo: Double
    var step: Double? = nil
    var unit: SliderValueUnit? = nil
    var fineFactor: Double = 0.1
    var quantize: ((Double) -> Double)? = nil
    var mixed = false
    let readout: (Double) -> String
    var isAtDefault: ((Double) -> Bool)? = nil
    var labelWidth: CGFloat = 65
    var readoutWidth: CGFloat = 60
    var accessibilityTitle: String? = nil
    var undoable: Bool = true
    var onEditingChanged: (Bool) -> Void = { _ in }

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

    var body: some View {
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
        let reading = mixed
            ? readout(value)
            : SliderBehavior.honestReadout(
                value: value,
                callerReadout: readout(value),
                unit: resolvedUnit,
                resetTo: resetTo,
                step: resolvedStep,
                range: range,
                extraFractionDigits: extraDigits
            )
        let resetReadout = mixed
            ? SliderBehavior.formatValue(
                resetTo,
                unit: resolvedUnit,
                minFractionDigits: SliderBehavior.minimumFractionDigits(
                    forDisplayValue: resetTo * resolvedUnit.displayScale
                )
            )
            : SliderBehavior.honestReadout(
                value: resetTo,
                callerReadout: readout(resetTo),
                unit: resolvedUnit,
                resetTo: resetTo,
                step: resolvedStep,
                range: range
            )
        let resolvedAccessibilityTitle = accessibilityTitle ?? title
        let atDefault = !mixed && (isAtDefault?(value) ?? (abs(value - resetTo) < 1e-9))
        let fullKeyboardAccess = NSApp.isFullKeyboardAccessEnabled

        let dragBinding = Binding<Double>(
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

        let nudgeBy: (Int) -> Void = { steps in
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

        let performReset: () -> Void = {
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

        let resetBinding = Binding<Double>(get: { value }, set: { _ in performReset() })

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: LuttyTheme.rowSpacing) {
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

                HStack(spacing: 6) {
                    Slider(
                        value: dragBinding,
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
                        case .increment: nudgeBy(1)
                        case .decrement: nudgeBy(-1)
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
                            onScrollSteps: nudgeBy,
                            onResetKnob: performReset
                        )
                        .accessibilityHidden(true)
                    }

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
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.circle")
                        .font(LuttyTheme.captionFont)
                        .accessibilityHidden(true)
                    Text(cue)
                        .font(LuttyTheme.captionFont)
                        .lineLimit(1)
                }
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .accessibilityLabel(cue)
            }
        }
        .contentShape(Rectangle())
        .focusable(interactions: .edit)
        .focused($isRowFocused)
        .focusEffectDisabled(!fullKeyboardAccess)
        .onKeyPress(phases: [.down, .repeat]) { press in
            guard isEnabled, !state.isEditingText else { return .ignored }
            let steps = press.modifiers.contains(.shift) ? 10 : 1
            switch press.key {
            case .rightArrow, .upArrow:
                nudgeBy(steps)
            case .leftArrow, .downArrow:
                nudgeBy(-steps)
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
        .onDisappear {
            state.clearClampCue()
        }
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

// MARK: - Settings Registry Row Chrome (Plan 96 UX-121, UX-122, UX-255)

/// Maps setting keys to their inline owning control for `Show Control` jumps (`UX-121`, `UX-255`).
enum LuttySettingControlMap {
    struct ControlHome {
        let tabName: String
        let destination: PaletteDestination?
        let sectionID: String?
        let scope: String
    }

    static func home(for key: String) -> ControlHome? {
        if key.hasPrefix("editing.brush.") {
            return ControlHome(tabName: "Styles", destination: .styleLayers, sectionID: nil, scope: "App")
        }
        if key.hasPrefix("editing.retouch.") {
            return ControlHome(tabName: "Picture", destination: .retouch, sectionID: nil, scope: "App")
        }
        if key.hasPrefix("editing.shotMatch.") {
            return ControlHome(tabName: "Styles", destination: .shotMatch, sectionID: nil, scope: "App")
        }
        switch key {
        case "editing.enhance.stillSteps", "editing.enhance.videoSteps":
            return ControlHome(tabName: "Enhance", destination: .folderEnhance, sectionID: nil, scope: "App")
        case "editing.styleAuto.method":
            return ControlHome(tabName: "Styles", destination: .sourceAuto, sectionID: nil, scope: "App")
        case "editing.crop.guide":
            return ControlHome(tabName: "Picture", destination: .cropPresets, sectionID: nil, scope: "App")
        case "editing.timeline.rippleDelete", "timeline.freezeFrame.defaultSeconds":
            return ControlHome(tabName: "Timeline", destination: nil, sectionID: "timeline", scope: "App")
        case "text.title.defaultDurationSeconds":
            return ControlHome(tabName: "Text", destination: .textLayers, sectionID: nil, scope: "App")
        case "media.placeNames.enabled":
            return ControlHome(tabName: "Media", destination: .mediaGroup, sectionID: nil, scope: "App")
        case "ai.openRouter.credentialSource":
            return ControlHome(tabName: "AI Generation", destination: nil, sectionID: "generation.account", scope: "App")
        case "ai.generation.defaultMode":
            return ControlHome(tabName: "AI Generation", destination: nil, sectionID: "generation.task", scope: "App")
        case "appearance.viewer.sdrViewingTransform":
            return ControlHome(tabName: "View menu", destination: nil, sectionID: nil, scope: "App")
        case "appearance.layout.showInspector":
            return ControlHome(tabName: "View menu", destination: nil, sectionID: nil, scope: "App")
        default:
            return nil
        }
    }

    @MainActor
    static func canJump(for key: String) -> Bool {
        guard let home = home(for: key) else { return false }
        return home.destination != nil || home.sectionID != nil
    }

    @MainActor
    static func jump(for key: String, workspace: Workspace) {
        guard let home = home(for: key) else { return }
        if let destination = home.destination, let page = destination.page {
            workspace.beginPaletteJump(destination, page: page)
        } else if let sectionID = home.sectionID {
            workspace.openInspectorSection(sectionID)
        }
    }
}

/// Filled accent indicator shown beside overridden setting rows (`UX-122`).
struct LuttySettingOverriddenDot: View {
    let isOverridden: Bool

    var body: some View {
        if isOverridden {
            Circle()
                .fill(LuttyTheme.accent)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
        }
    }
}

/// Inline per-row `↺` reset button for Settings rows (`O-21`, `UXP-7`, `UX-122`).
/// Always visible: dimmed with `"Nothing to reset"` at default, one-click reset when overridden.
struct LuttySettingRowResetButton: View {
    let title: String
    let isOverridden: Bool
    let defaultLabel: String
    let action: () -> Void

    @StateObject private var hover = HoverState()
    @Environment(\.colorSchemeContrast) private var contrast

    @MainActor
    private final class HoverState: ObservableObject {
        @Published var isHovered = false
    }

    private var tooltipDetail: String {
        isOverridden ? "Reset \(title) to \(defaultLabel)." : "Nothing to reset"
    }

    var body: some View {
        let dimmedOpacity = contrast == .increased ? 0.45 : 0.28
        Button(action: action) {
            Image(systemName: "arrow.counterclockwise")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(isOverridden && hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary)
                .frame(width: 17, height: 19)
                .background {
                    if isOverridden && hover.isHovered {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(LuttyTheme.primary.opacity(0.08))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isOverridden)
        .opacity(isOverridden ? 0.85 : dimmedOpacity)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel("Reset \(title)")
        .accessibilityHint(tooltipDetail)
        .optionTooltip("Reset \(title)", detail: tooltipDetail)
    }
}

/// Tracks one-time `.appliesToNewEdits` confirmation notes (`UX-255`) without `@State`.
@MainActor
final class SettingAppliesToNoteState: ObservableObject {
    private static var shownKeys: Set<String> = []
    @Published var showingConfirmation = false

    func triggerOnce(for descriptor: SettingDescriptor?) {
        guard let descriptor, descriptor.flags.contains(.appliesToNewEdits) else { return }
        guard Self.shownKeys.insert(descriptor.key).inserted else { return }
        showingConfirmation = true
    }
}

/// Pre-edit registry flags (`Needs restart`, `Uses network`, `Downloads a model`, `Applies to new edits`)
/// plus optional one-time post-change confirmation with a `Show Control` jump (`UX-122`, `UX-255`).
struct LuttySettingFlagsCaption: View {
    let descriptor: SettingDescriptor?
    var showingAppliesToConfirmation = false
    var onShowControl: (() -> Void)? = nil

    private var badgeTexts: [(symbol: String, text: String)] {
        guard let descriptor else { return [] }
        var items: [(String, String)] = []
        if descriptor.flags.contains(.needsRestart) {
            items.append(("arrow.clockwise", "Needs restart"))
        }
        if descriptor.flags.contains(.usesNetwork) {
            items.append(("network", "Uses network"))
        }
        if descriptor.flags.contains(.requiresDownload) {
            items.append(("arrow.down.circle", "Downloads a model"))
        }
        return items
    }

    private var appliesToNote: String? {
        guard let descriptor else { return nil }
        if let note = descriptor.effectiveAppliesToNote, !note.isEmpty {
            return note
        }
        if descriptor.flags.contains(.appliesToNewEdits) {
            return "Applies to new edits — existing edits stay unchanged."
        }
        return nil
    }

    var body: some View {
        let badges = badgeTexts
        let note = appliesToNote
        if !badges.isEmpty || note != nil || showingAppliesToConfirmation {
            VStack(alignment: .leading, spacing: 3) {
                if !badges.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(badges, id: \.text) { badge in
                            HStack(spacing: 3) {
                                Image(systemName: badge.symbol)
                                    .font(.system(size: 10, weight: .medium))
                                    .accessibilityHidden(true)
                                Text(badge.text)
                                    .font(LuttyTheme.captionFont)
                            }
                            .foregroundStyle(LuttyTheme.secondary)
                        }
                    }
                }
                if let note {
                    Text(note)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if showingAppliesToConfirmation, let descriptor {
                    let tabName = LuttySettingControlMap.home(for: descriptor.key)?.tabName
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(tabName.map { "Existing edits are unchanged. To update a file, change it in \($0)." }
                             ?? "Existing edits are unchanged.")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.accent)
                            .fixedSize(horizontal: false, vertical: true)
                        if let onShowControl {
                            Button("Show Control", action: onShowControl)
                                .buttonStyle(.link)
                                .font(LuttyTheme.captionFont.weight(.medium))
                        }
                    }
                }
            }
        }
    }
}

/// Toggle row backed by `SettingsRegistry` metadata (`title`, `summary`, overridden dot, inline `↺` reset,
/// pre-edit flags, `.appliesToNewEdits` confirmation, and `.paletteSettingTarget`).
struct LuttySettingToggleRow: View {
    let key: String
    @Binding var isOn: Bool
    var title: String? = nil
    var tooltipTitle: String? = nil
    var detail: String? = nil
    var caption: String? = nil
    var isOverriddenOverride: Bool? = nil
    var onReset: (() -> Void)? = nil

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var noteState = SettingAppliesToNoteState()

    var body: some View {
        let descriptor = SettingsRegistry.descriptor(for: key)
        let resolvedTitle = title ?? descriptor?.title ?? key
        let resolvedDetail = detail ?? descriptor?.summary
        let overridden = isOverriddenOverride ?? settings.isOverridden(key)
        let defaultText = descriptor.map { LuttySettings.formatSettingValue($0.defaultValue, descriptor: $0) } ?? "default"
        let watchedBinding = Binding<Bool>(
            get: { isOn },
            set: { next in
                if next != isOn {
                    isOn = next
                    noteState.triggerOnce(for: descriptor)
                }
            }
        )
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                LuttySettingOverriddenDot(isOverridden: overridden)
                LuttyToggleRow(
                    title: resolvedTitle,
                    isOn: watchedBinding,
                    tooltipTitle: tooltipTitle ?? resolvedTitle,
                    detail: resolvedDetail,
                    caption: nil
                )
                Spacer(minLength: 4)
                LuttySettingRowResetButton(title: resolvedTitle, isOverridden: overridden, defaultLabel: defaultText) {
                    if let onReset {
                        onReset()
                    } else {
                        _ = try? settings.reset(key: key)
                    }
                }
            }
            if let caption, !caption.isEmpty {
                LuttyRowNote(caption)
            }
            LuttySettingFlagsCaption(
                descriptor: descriptor,
                showingAppliesToConfirmation: noteState.showingConfirmation,
                onShowControl: LuttySettingControlMap.canJump(for: key)
                    ? { LuttySettingControlMap.jump(for: key, workspace: workspace) }
                    : nil
            )
        }
        .paletteSettingTarget(key)
    }
}

/// Picker row backed by `SettingsRegistry` metadata (`title`, `summary`, overridden dot, inline `↺` reset,
/// pre-edit flags, `.appliesToNewEdits` confirmation, and `.paletteSettingTarget`).
struct LuttySettingPickerRow<Value: Hashable>: View {
    let key: String
    @Binding var selection: Value
    let choices: [LuttyChoice<Value>]
    var title: String? = nil
    var detail: String? = nil
    var showsTitle = true
    var isOverriddenOverride: Bool? = nil
    var onReset: (() -> Void)? = nil

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var noteState = SettingAppliesToNoteState()

    var body: some View {
        let descriptor = SettingsRegistry.descriptor(for: key)
        let resolvedTitle = title ?? descriptor?.title ?? key
        let resolvedDetail = detail ?? descriptor?.summary
        let overridden = isOverriddenOverride ?? settings.isOverridden(key)
        let defaultText = descriptor.map { LuttySettings.formatSettingValue($0.defaultValue, descriptor: $0) } ?? "default"
        let watchedBinding = Binding<Value>(
            get: { selection },
            set: { next in
                if next != selection {
                    selection = next
                    noteState.triggerOnce(for: descriptor)
                }
            }
        )
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                LuttySettingOverriddenDot(isOverridden: overridden)
                let picker = LuttyPicker(resolvedTitle, selection: watchedBinding, choices: choices, showsTitle: showsTitle)
                Group {
                    if let resolvedDetail, !resolvedDetail.isEmpty {
                        picker.optionTooltip(resolvedTitle, detail: resolvedDetail)
                    } else {
                        picker
                    }
                }
                LuttySettingRowResetButton(title: resolvedTitle, isOverridden: overridden, defaultLabel: defaultText) {
                    if let onReset {
                        onReset()
                    } else {
                        _ = try? settings.reset(key: key)
                    }
                }
            }
            LuttySettingFlagsCaption(
                descriptor: descriptor,
                showingAppliesToConfirmation: noteState.showingConfirmation,
                onShowControl: LuttySettingControlMap.canJump(for: key)
                    ? { LuttySettingControlMap.jump(for: key, workspace: workspace) }
                    : nil
            )
        }
        .paletteSettingTarget(key)
    }
}

/// Slider row backed by `SettingsRegistry` metadata (`doubleSliderSpec`, `title`, `summary`, overridden dot,
/// inline `↺` reset, pre-edit flags, `.appliesToNewEdits` confirmation, and `.paletteSettingTarget`).
struct LuttySettingSliderRow: View {
    let key: String
    @Binding var value: Double
    var fallbackRange: ClosedRange<Double> = 0...1
    var fallbackStep: Double? = nil
    var fallbackResetTo: Double? = nil
    var title: String? = nil
    var detail: String? = nil
    var accessibilityTitle: String? = nil
    var isOverriddenOverride: Bool? = nil
    let readout: (Double) -> String

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var noteState = SettingAppliesToNoteState()

    var body: some View {
        let descriptor = SettingsRegistry.descriptor(for: key)
        let spec = descriptor?.doubleSliderSpec
        let resolvedTitle = title ?? descriptor?.title ?? key
        let resolvedDetail = detail ?? descriptor?.summary
        let overridden = isOverriddenOverride ?? settings.isOverridden(key)
        let resolvedReset = spec?.defaultValue ?? fallbackResetTo
        let defaultLabel = resolvedReset.map(readout)
        let watchedBinding = Binding<Double>(
            get: { value },
            set: { next in
                if next != value {
                    value = next
                    noteState.triggerOnce(for: descriptor)
                }
            }
        )
        VStack(alignment: .leading, spacing: 4) {
            let slider = LuttySlider(
                title: resolvedTitle,
                value: watchedBinding,
                range: spec?.range ?? fallbackRange,
                step: spec?.step ?? fallbackStep,
                readout: readout(value),
                resetTo: resolvedReset,
                accessibilityTitle: accessibilityTitle,
                isOverridden: overridden,
                defaultLabel: defaultLabel
            )
            Group {
                if let resolvedDetail, !resolvedDetail.isEmpty {
                    slider.optionTooltip(resolvedTitle, detail: resolvedDetail)
                } else {
                    slider
                }
            }
            LuttySettingFlagsCaption(
                descriptor: descriptor,
                showingAppliesToConfirmation: noteState.showingConfirmation,
                onShowControl: LuttySettingControlMap.canJump(for: key)
                    ? { LuttySettingControlMap.jump(for: key, workspace: workspace) }
                    : nil
            )
        }
        .paletteSettingTarget(key)
    }
}

/// Integer stepper/picker row backed by `SettingsRegistry` metadata (`UX-122`).
struct LuttySettingIntRow: View {
    let key: String
    @Binding var value: Int
    var fallbackRange: ClosedRange<Int> = 0...100
    var fallbackStep: Int = 1
    var title: String? = nil
    var detail: String? = nil
    var unit: String? = nil
    var choices: [LuttyChoice<Int>]? = nil

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var noteState = SettingAppliesToNoteState()

    var body: some View {
        let descriptor = SettingsRegistry.descriptor(for: key)
        let resolvedTitle = title ?? descriptor?.title ?? key
        let resolvedDetail = detail ?? descriptor?.summary
        let overridden = settings.isOverridden(key)
        let defaultText = descriptor.map { LuttySettings.formatSettingValue($0.defaultValue, descriptor: $0) } ?? "default"
        let bounds: (range: ClosedRange<Int>, unit: String?) = {
            if case .int(let minVal, let maxVal, _, let descUnit) = descriptor?.kind {
                return (minVal...maxVal, unit ?? descUnit)
            }
            return (fallbackRange, unit)
        }()
        let watchedBinding = Binding<Int>(
            get: { value },
            set: { next in
                let clamped = min(bounds.range.upperBound, max(bounds.range.lowerBound, next))
                if clamped != value {
                    value = clamped
                    noteState.triggerOnce(for: descriptor)
                }
            }
        )
        let readoutText: String = {
            if key == "cache.analysis.maxMB", value == 0 {
                return "No limit"
            }
            if bounds.unit == "MB", value >= 1024, value % 1024 == 0 {
                return "\(value / 1024) GB"
            }
            if let suffix = bounds.unit, !suffix.isEmpty {
                return "\(value) \(suffix)"
            }
            return "\(value)"
        }()

        VStack(alignment: .leading, spacing: 4) {
            if let choices, !choices.isEmpty {
                HStack(spacing: 4) {
                    LuttySettingOverriddenDot(isOverridden: overridden)
                    let picker = LuttyPicker(resolvedTitle, selection: watchedBinding, choices: choices)
                    Group {
                        if let resolvedDetail, !resolvedDetail.isEmpty {
                            picker.optionTooltip(resolvedTitle, detail: resolvedDetail)
                        } else {
                            picker
                        }
                    }
                    LuttySettingRowResetButton(title: resolvedTitle, isOverridden: overridden, defaultLabel: defaultText) {
                        _ = try? settings.reset(key: key)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    LuttySettingOverriddenDot(isOverridden: overridden)
                    Text(resolvedTitle)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Text(readoutText)
                        .font(LuttyTheme.secondaryFont)
                        .monospacedDigit()
                        .foregroundStyle(LuttyTheme.secondary)
                    Stepper("", value: watchedBinding, in: bounds.range, step: fallbackStep)
                        .labelsHidden()
                        .controlSize(.small)
                        .accessibilityLabel(resolvedTitle)
                        .accessibilityValue(readoutText)
                    LuttySettingRowResetButton(title: resolvedTitle, isOverridden: overridden, defaultLabel: defaultText) {
                        _ = try? settings.reset(key: key)
                    }
                }
                .frame(minHeight: LuttyTheme.formRowHeight)
                .optionTooltip(resolvedTitle, detail: resolvedDetail ?? "")
            }
            LuttySettingFlagsCaption(
                descriptor: descriptor,
                showingAppliesToConfirmation: noteState.showingConfirmation,
                onShowControl: LuttySettingControlMap.canJump(for: key)
                    ? { LuttySettingControlMap.jump(for: key, workspace: workspace) }
                    : nil
            )
        }
        .paletteSettingTarget(key)
    }
}

/// Read-only preference home link row (`UX-121`, `UX-125`): shows current value, scope (`App`/`This folder`/`This file`),
/// optional inline reset when overridden, and a `Show Control` jump to the inline control that owns it.
struct LuttySettingLinkRow: View {
    let key: String
    let title: String
    let valueText: String
    var scope: String = "App"
    var caption: String? = nil
    var showControlTitle: String = "Show Control"
    var allowReset = true
    var onShowControl: (() -> Void)? = nil

    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        let descriptor = SettingsRegistry.descriptor(for: key)
        let overridden = settings.isOverridden(key)
        let defaultText = descriptor.map { LuttySettings.formatSettingValue($0.defaultValue, descriptor: $0) } ?? "default"
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                LuttySettingOverriddenDot(isOverridden: overridden)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(LuttyTheme.bodyFont)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(scope)
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 4))
                    }
                    Text(valueText)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if let onShowControl {
                    Button(showControlTitle, action: onShowControl)
                        .buttonStyle(.link)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                if allowReset {
                    LuttySettingRowResetButton(title: title, isOverridden: overridden, defaultLabel: defaultText) {
                        _ = try? settings.reset(key: key)
                    }
                }
            }
            if let caption, !caption.isEmpty {
                LuttyRowNote(caption)
            }
            LuttySettingFlagsCaption(descriptor: descriptor)
        }
        .accessibilityElement(children: .contain)
        .paletteSettingTarget(key)
    }
}

/// Generic registry-driven row for any `SettingDescriptor` in `SettingsRegistry.all` (`UX-119`, `UX-122`).
/// Used both in cross-section Search / `"Changed only"` results and for dynamically surfaced Advanced descriptors.
struct LuttyRegistrySettingRow: View {
    let descriptor: SettingDescriptor
    var breadcrumb: String? = nil
    var onOpenOwningSection: (() -> Void)? = nil

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var textState = TextDraftState()

    @MainActor
    private final class TextDraftState: ObservableObject {
        @Published var draft = ""
        @Published var loaded = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let breadcrumb, !breadcrumb.isEmpty {
                HStack(spacing: 6) {
                    Text(breadcrumb)
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 4)
                    if let onOpenOwningSection {
                        Button("Open Section", action: onOpenOwningSection)
                            .buttonStyle(.link)
                            .font(LuttyTheme.captionFont)
                    }
                }
            }
            controlBody
        }
    }

    @ViewBuilder
    private var controlBody: some View {
        let key = descriptor.key
        switch descriptor.kind {
        case .bool:
            if key == "appearance.layout.showInspector" || key == "editing.timeline.rippleDelete" {
                let current = settings.formattedValue(for: descriptor)
                let hint = key == "appearance.layout.showInspector"
                    ? "Hide with View › Hide Inspector (\(settings.shortcuts.bindings(for: .toggleInspector).first?.display ?? "⌥⌘I"))."
                    : "Change directly on the Timeline toolbar."
                LuttySettingLinkRow(
                    key: key,
                    title: descriptor.title,
                    valueText: current,
                    scope: "App",
                    caption: hint,
                    allowReset: key != "appearance.layout.showInspector",
                    onShowControl: LuttySettingControlMap.canJump(for: key)
                        ? { LuttySettingControlMap.jump(for: key, workspace: workspace) }
                        : nil
                )
            } else {
                let binding = Binding<Bool>(
                    get: { settings.value(forKey: key)?.boolValue ?? descriptor.defaultValue.boolValue ?? false },
                    set: { _ = try? settings.setValue(.bool($0), forKey: key) }
                )
                LuttySettingToggleRow(key: key, isOn: binding)
            }

        case .choice(let choices):
            if key == "editing.crop.guide" || key == "appearance.viewer.sdrViewingTransform" || key == "ai.openRouter.credentialSource" {
                let current = settings.formattedValue(for: descriptor)
                let caption: String = switch key {
                case "editing.crop.guide": "Change directly in Picture › Crop & Framing."
                case "appearance.viewer.sdrViewingTransform": "Change from View › SDR Viewing."
                case "ai.openRouter.credentialSource": "Manage OpenRouter credentials in AI Generation."
                default: descriptor.summary
                }
                LuttySettingLinkRow(
                    key: key,
                    title: descriptor.title,
                    valueText: current,
                    scope: "App",
                    caption: caption,
                    allowReset: key != "ai.openRouter.credentialSource",
                    onShowControl: LuttySettingControlMap.canJump(for: key)
                        ? { LuttySettingControlMap.jump(for: key, workspace: workspace) }
                        : nil
                )
            } else {
                let binding = Binding<String>(
                    get: { settings.value(forKey: key)?.stringValue ?? descriptor.defaultValue.stringValue ?? choices.first?.value ?? "" },
                    set: { _ = try? settings.setValue(.string($0), forKey: key) }
                )
                LuttySettingPickerRow(
                    key: key,
                    selection: binding,
                    choices: choices.map { LuttyChoice($0.value, $0.title) }
                )
            }

        case .int(let minVal, let maxVal, let allowed, let unit):
            let binding = Binding<Int>(
                get: { settings.value(forKey: key)?.intValue ?? descriptor.defaultValue.intValue ?? minVal },
                set: { _ = try? settings.setValue(.int($0), forKey: key) }
            )
            let pickerChoices: [LuttyChoice<Int>]? = {
                if let allowed, !allowed.isEmpty {
                    return allowed.map { LuttyChoice($0, "\($0)") }
                }
                if unit == "MB" {
                    let presets = (key == "cache.analysis.maxMB"
                        ? [1024, 2048, 4096, 8192, 0]
                        : [512, 1024, 2048, 4096, 8192, 10240, 16384, 32768, 65536])
                        .filter { (minVal...maxVal).contains($0) }
                    if !presets.isEmpty {
                        var list = presets
                        let current = binding.wrappedValue
                        if !list.contains(current) { list.insert(current, at: 0) }
                        return list.map { mb in
                            let label: String
                            if key == "cache.analysis.maxMB", mb == 0 {
                                label = "No limit"
                            } else if mb >= 1024 && mb % 1024 == 0 {
                                label = "\(mb / 1024) GB"
                            } else {
                                label = "\(mb) MB"
                            }
                            return LuttyChoice(mb, label)
                        }
                    }
                }
                return nil
            }()
            let step: Int = (maxVal - minVal) >= 500 ? 50 : ((maxVal - minVal) >= 100 ? 10 : 1)
            LuttySettingIntRow(
                key: key,
                value: binding,
                fallbackRange: minVal...maxVal,
                fallbackStep: step,
                unit: unit,
                choices: pickerChoices
            )

        case .double(let minVal, let maxVal, let step, _):
            let binding = Binding<Double>(
                get: { settings.value(forKey: key)?.doubleValue ?? descriptor.defaultValue.doubleValue ?? minVal },
                set: { _ = try? settings.setValue(.double($0), forKey: key) }
            )
            LuttySettingSliderRow(
                key: key,
                value: binding,
                fallbackRange: minVal...maxVal,
                fallbackStep: step,
                fallbackResetTo: descriptor.defaultValue.doubleValue
            ) { val in
                LuttySettings.formatSettingValue(.double(val), descriptor: descriptor)
            }

        case .string, .optionalString:
            let overridden = settings.isOverridden(key)
            let defaultText = LuttySettings.formatSettingValue(descriptor.defaultValue, descriptor: descriptor)
            let currentText = settings.value(forKey: key)?.optionalStringValue ?? ""
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    LuttySettingOverriddenDot(isOverridden: overridden)
                    Text(descriptor.title)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    TextField(defaultText, text: $textState.draft)
                        .frame(maxWidth: 160)
                        .onSubmit {
                            let trimmed = textState.draft.trimmingCharacters(in: .whitespacesAndNewlines)
                            if case .optionalString = descriptor.kind {
                                _ = try? settings.setValue(trimmed.isEmpty ? .null : .string(trimmed), forKey: key)
                            } else {
                                _ = try? settings.setValue(.string(textState.draft), forKey: key)
                            }
                        }
                    LuttySettingRowResetButton(title: descriptor.title, isOverridden: overridden, defaultLabel: defaultText) {
                        _ = try? settings.reset(key: key)
                        textState.draft = settings.value(forKey: key)?.optionalStringValue ?? ""
                    }
                }
                LuttySettingFlagsCaption(descriptor: descriptor)
            }
            .onAppear {
                if !textState.loaded {
                    textState.draft = currentText
                    textState.loaded = true
                }
            }
            .onChange(of: currentText) { _, next in
                if textState.draft != next { textState.draft = next }
            }
            .paletteSettingTarget(key)

        case .stringList:
            let current = settings.formattedValue(for: descriptor)
            LuttySettingLinkRow(
                key: key,
                title: descriptor.title,
                valueText: current,
                scope: "App",
                caption: descriptor.summary,
                showControlTitle: "Edit",
                allowReset: true,
                onShowControl: onOpenOwningSection
            )
        }
    }
}

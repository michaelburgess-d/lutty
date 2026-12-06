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
    var compact = false
    var tint: Color? = nil
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    init(prominent: Bool = false, compact: Bool = false, tint: Color? = nil) {
        self.prominent = prominent
        self.compact = compact
        self.tint = tint
    }

    func makeBody(configuration: Configuration) -> some View {
        let radius = compact ? LuttyTheme.fieldCornerRadius : LuttyTheme.controlCornerRadius
        let minSize: CGFloat = compact ? 24 : LuttyTheme.actionMinSize
        let resolvedAccent = tint ?? LuttyTheme.accent
        let emphasise = differentiateWithoutColor || contrast == .increased
        return configuration.label
            .foregroundStyle(configuration.role == .destructive ? LuttyTheme.error :
                             prominent ? resolvedAccent : LuttyTheme.primary)
            .padding(.horizontal, compact ? 6 : 8)
            .frame(minWidth: minSize, minHeight: minSize)
            .background {
                ZStack {
                    if configuration.isPressed {
                        RoundedRectangle(cornerRadius: radius)
                            .fill(LuttyTheme.primary.opacity(0.1))
                    }
                    if prominent, let tint {
                        let shape = RoundedRectangle(cornerRadius: radius)
                        shape.fill(tint.opacity(0.10))
                        shape.strokeBorder(emphasise ? LuttyTheme.primary : tint, lineWidth: emphasise ? 2.5 : 1.5)
                    } else {
                        LuttyTheme.optionSurface(selected: prominent, cornerRadius: radius)
                    }
                }
            }
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : LuttyTheme.disabledOpacity)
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
    private var isAtDefaultOverride: Bool? = nil
    private var onResetOverride: (() -> Void)? = nil

    init(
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
    init(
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

    var body: some View {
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

struct LuttyPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [LuttyChoice<Value>]
    let showsTitle: Bool
    let accessibilityTitle: String?
    let isActive: Bool
    let placeholder: String

    init(
        _ title: String,
        selection: Binding<Value>,
        choices: [LuttyChoice<Value>],
        showsTitle: Bool = true,
        accessibilityTitle: String? = nil,
        isActive: Bool = false
    ) {
        self.title = title
        _selection = selection
        self.choices = choices
        self.showsTitle = showsTitle
        self.accessibilityTitle = accessibilityTitle
        self.isActive = isActive
        self.placeholder = "Choose"
    }

    init<Selection: Hashable>(
        _ title: String,
        selection: Binding<Selection?>,
        choices: [LuttyChoice<Selection>],
        placeholder: String = "Choose",
        clearTitle: String? = nil,
        showsTitle: Bool = true,
        accessibilityTitle: String? = nil,
        isActive: Bool = false
    ) where Value == Selection? {
        self.title = title
        _selection = selection
        var mapped = choices.map { LuttyChoice(Optional($0.id), $0.title) }
        if let clearTitle {
            mapped.insert(LuttyChoice(nil, clearTitle), at: 0)
        }
        self.choices = mapped
        self.showsTitle = showsTitle
        self.accessibilityTitle = accessibilityTitle
        self.isActive = isActive
        self.placeholder = placeholder
    }

    var body: some View {
        if showsTitle { LuttyFormRow(title, field: true) { menu(fills: true) } }
        else { menu(fills: false) }
    }

    /// The value and a chevron on a flat outlined field. In a form row it fills the field column, with the value
    /// at its leading edge and the chevron at its trailing edge; alone it takes the value's width.
    private func menu(fills: Bool) -> some View {
        let current = choices.first { $0.id == selection }?.title ?? placeholder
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
                Image(systemName: "chevron.up.chevron.down").font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(isActive ? LuttyTheme.accent : LuttyTheme.secondary)
            }
            .foregroundStyle(isActive ? LuttyTheme.accent : LuttyTheme.primary)
            .padding(.horizontal, 9)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: LuttyTheme.formControlHeight)
            .background { LuttyTheme.optionSurface(selected: isActive, cornerRadius: LuttyTheme.fieldCornerRadius) }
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
                .foregroundStyle(LuttyTheme.warning)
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

/// Retained as a quiet no-op compatibility view (Plan 100): the active `↺` reset button is the single signal
/// that a setting differs from default, eliminating redundant 6 pt dots on every overridden row.
struct LuttySettingOverriddenDot: View {
    let isOverridden: Bool

    var body: some View {
        EmptyView()
    }
}

/// Inline per-row `↺` reset button for Settings rows (`UXP-7`, `UX-122`, Plan 100).
/// Renders `LuttyResetButton` only when overridden; reserves a quiet `17 × 19` clear spacer at default so
/// controls stay horizontally aligned with zero dimmed ghost glyphs.
struct LuttySettingRowResetButton: View {
    let title: String
    let isOverridden: Bool
    let defaultLabel: String
    let action: () -> Void

    var body: some View {
        if isOverridden {
            LuttyResetButton(
                title: title,
                target: defaultLabel,
                undoable: false,
                width: 17,
                height: 19,
                action: action
            )
        } else {
            Color.clear
                .frame(width: 17, height: 19)
                .accessibilityHidden(true)
        }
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

/// Post-change `.appliesToNewEdits` confirmation banner (`UX-255`) and shared tooltip-detail builder (Plan 100).
/// Pre-edit flags (`Needs restart`, `Uses network`, `Downloads a model`) and scope/applies-to notes live in the
/// row's `.optionTooltip(...)` detail instead of stacking permanent caption noise under every Settings row.
struct LuttySettingFlagsCaption: View {
    let descriptor: SettingDescriptor?
    var showingAppliesToConfirmation = false
    var onShowControl: (() -> Void)? = nil

    static func tooltipDetail(base: String?, descriptor: SettingDescriptor?, scope: String? = nil) -> String {
        var parts: [String] = []
        let primary = base?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let primary, !primary.isEmpty {
            parts.append(primary)
        } else if let summary = descriptor?.summary.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            parts.append(summary)
        }
        var notes: [String] = []
        if let scope, !scope.isEmpty, scope != "App" {
            notes.append("Scope: \(scope)")
        }
        if let descriptor {
            if descriptor.flags.contains(.needsRestart) { notes.append("Needs restart") }
            if descriptor.flags.contains(.usesNetwork) { notes.append("Uses network") }
            if descriptor.flags.contains(.requiresDownload) { notes.append("Downloads a model") }
            if let note = descriptor.effectiveAppliesToNote, !note.isEmpty {
                notes.append(note)
            } else if descriptor.flags.contains(.appliesToNewEdits) {
                notes.append("Applies to new edits — existing edits stay unchanged.")
            }
        }
        if !notes.isEmpty {
            parts.append(notes.joined(separator: " · "))
        }
        return parts.joined(separator: " ")
    }

    var body: some View {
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
                        .buttonStyle(LuttyLinkButtonStyle())
                }
            }
        }
    }
}

/// Toggle row backed by `SettingsRegistry` metadata (`title`, `summary`, inline `↺` reset when overridden,
/// tooltipped pre-edit flags, `.appliesToNewEdits` confirmation, and `.paletteSettingTarget`).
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
        let resolvedDetail = LuttySettingFlagsCaption.tooltipDetail(base: detail, descriptor: descriptor)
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
                LuttyToggleRow(
                    title: resolvedTitle,
                    isOn: watchedBinding,
                    tooltipTitle: tooltipTitle ?? resolvedTitle,
                    detail: resolvedDetail.isEmpty ? nil : resolvedDetail,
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

/// Picker row backed by `SettingsRegistry` metadata (`title`, `summary`, inline `↺` reset when overridden,
/// tooltipped pre-edit flags, `.appliesToNewEdits` confirmation, and `.paletteSettingTarget`).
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
        let resolvedDetail = LuttySettingFlagsCaption.tooltipDetail(base: detail, descriptor: descriptor)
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
                let picker = LuttyPicker(resolvedTitle, selection: watchedBinding, choices: choices, showsTitle: showsTitle)
                Group {
                    if !resolvedDetail.isEmpty {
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

/// Slider row backed by `SettingsRegistry` metadata (`doubleSliderSpec`, `title`, `summary`, inline `↺` reset,
/// tooltipped pre-edit flags, `.appliesToNewEdits` confirmation, and `.paletteSettingTarget`).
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
        let resolvedDetail = LuttySettingFlagsCaption.tooltipDetail(base: detail, descriptor: descriptor)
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
                if !resolvedDetail.isEmpty {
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
        let resolvedDetail = LuttySettingFlagsCaption.tooltipDetail(base: detail, descriptor: descriptor)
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
                    let picker = LuttyPicker(resolvedTitle, selection: watchedBinding, choices: choices)
                    Group {
                        if !resolvedDetail.isEmpty {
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
                .optionTooltip(resolvedTitle, detail: resolvedDetail)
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

/// Read-only preference home link row (`UX-121`, `UX-125`): shows current value, optional inline reset when
/// overridden, and a `Show Control` jump to the inline control that owns it. Scope and registry flags live in
/// the row's `.optionTooltip(...)` detail.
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
        let tooltipDetail = LuttySettingFlagsCaption.tooltipDetail(base: caption, descriptor: descriptor, scope: scope)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(LuttyTheme.bodyFont)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(valueText)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if let onShowControl {
                    Button(showControlTitle, action: onShowControl)
                        .buttonStyle(LuttyLinkButtonStyle())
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
        .optionTooltip(title, detail: tooltipDetail)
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
            let tooltipDetail = LuttySettingFlagsCaption.tooltipDetail(base: nil, descriptor: descriptor)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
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
            .optionTooltip(descriptor.title, detail: tooltipDetail)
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

// MARK: - Shared Component Kit (Plan 100 Batch 6.1)

/// Shared 1 pt hairline divider (horizontal by default, or vertical when `vertical: true`).
struct LuttyDivider: View {
    var vertical: Bool = false
    var horizontalPadding: CGFloat = 0

    init(vertical: Bool = false, horizontalPadding: CGFloat = 0) {
        self.vertical = vertical
        self.horizontalPadding = horizontalPadding
    }

    var body: some View {
        Rectangle()
            .fill(LuttyTheme.divider)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .padding(.horizontal, horizontalPadding)
            .accessibilityHidden(true)
    }
}

/// Shared subtle middle-dot (`·`) separator for status trays and metadata rows.
struct LuttyMiddleDot: View {
    var font: Font = LuttyTheme.captionFont

    init(font: Font = LuttyTheme.captionFont) {
        self.font = font
    }

    var body: some View {
        Text("·")
            .font(font)
            .foregroundStyle(LuttyTheme.secondary.opacity(0.65))
            .accessibilityHidden(true)
    }
}

/// Shared search field with magnifier glyph, clear `×` button when non-empty, and `optionSurface(field)` chrome.
struct LuttySearchField: View {
    let placeholder: String
    @Binding var text: String
    var accessibilityIdentifier: String? = nil
    var focusBinding: FocusState<Bool>.Binding? = nil
    var onSubmit: (() -> Void)? = nil

    init(
        _ placeholder: String = "Search",
        text: Binding<String>,
        accessibilityIdentifier: String? = nil,
        focusBinding: FocusState<Bool>.Binding? = nil,
        onSubmit: (() -> Void)? = nil
    ) {
        self.placeholder = placeholder
        _text = text
        self.accessibilityIdentifier = accessibilityIdentifier
        self.focusBinding = focusBinding
        self.onSubmit = onSubmit
    }

    var body: some View {
        let isFocused = focusBinding?.wrappedValue ?? false
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)

            configuredField

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
                .optionTooltip("Clear Search", detail: "Clear the search query.")
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: LuttyTheme.formControlHeight)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                    .fill(LuttyTheme.canvas)
                LuttyTheme.optionSurface(selected: isFocused, cornerRadius: LuttyTheme.fieldCornerRadius)
            }
        }
    }

    @ViewBuilder
    private var configuredField: some View {
        let base = TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.primary)
            .onSubmit { onSubmit?() }

        if let focusBinding, let accessibilityIdentifier {
            base
                .focused(focusBinding)
                .accessibilityIdentifier(accessibilityIdentifier)
        } else if let focusBinding {
            base.focused(focusBinding)
        } else if let accessibilityIdentifier {
            base.accessibilityIdentifier(accessibilityIdentifier)
        } else {
            base
        }
    }
}

/// Shared tappable chip/filter button (`segmentMinHeight`, `fieldCornerRadius`, theme tint, optional `overImage` HUD backdrop).
struct LuttyChip: View {
    let title: String
    var icon: String? = nil
    var detail: String? = nil
    var isSelected: Bool = false
    var overImage: Bool = false
    var tint: Color = LuttyTheme.accent
    let action: () -> Void

    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

    init(
        _ title: String,
        icon: String? = nil,
        detail: String? = nil,
        isSelected: Bool = false,
        overImage: Bool = false,
        tint: Color = LuttyTheme.accent,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.detail = detail
        self.isSelected = isSelected
        self.overImage = overImage
        self.tint = tint
        self.action = action
    }

    init(
        title: String,
        icon: String? = nil,
        detail: String? = nil,
        isSelected: Bool = false,
        overImage: Bool = false,
        tint: Color = LuttyTheme.accent,
        action: @escaping () -> Void
    ) {
        self.init(title, icon: icon, detail: detail, isSelected: isSelected, overImage: overImage, tint: tint, action: action)
    }

    var body: some View {
        let foreground: Color = isSelected ? tint : (overImage ? Color.white : LuttyTheme.primary)
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon, !icon.isEmpty {
                    Image(systemName: icon)
                        .font(LuttyTheme.captionFont.weight(isSelected ? .semibold : .medium))
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(LuttyTheme.captionFont.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 9)
            .frame(minHeight: LuttyTheme.segmentMinHeight)
            .background {
                if overImage {
                    ZStack {
                        shape.fill(isSelected ? tint.opacity(0.24) : Color.black.opacity(hover.isHovered ? 0.70 : 0.56))
                        shape.strokeBorder(isSelected ? tint : Color.white.opacity(0.22), lineWidth: isSelected ? 1.5 : 1)
                    }
                } else {
                    ZStack {
                        if hover.isHovered && !isSelected && isEnabled {
                            shape.fill(LuttyTheme.primary.opacity(0.05))
                        }
                        if isSelected && tint != LuttyTheme.accent {
                            shape.fill(tint.opacity(0.10))
                            shape.strokeBorder(tint, lineWidth: 1.5)
                        } else {
                            LuttyTheme.optionSurface(selected: isSelected, cornerRadius: LuttyTheme.fieldCornerRadius)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovered = $0 }
        .opacity(isEnabled ? 1 : LuttyTheme.disabledOpacity)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .optionTooltip(title, detail: detail ?? "")
    }
}

/// Consistent sub-group heading inside an expanded section.
struct LuttyGroupLabel: View {
    let title: String
    var detail: String? = nil

    init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .layoutPriority(1)
            if let detail, !detail.isEmpty {
                Spacer(minLength: 4)
                Text(detail)
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct LuttyLinkButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let quiet: Bool
    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .font(LuttyTheme.secondaryFont.weight(quiet ? .regular : .medium))
            .underline(hover.isHovered && isEnabled)
            .foregroundStyle(quiet ? (hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary) : LuttyTheme.accent)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : LuttyTheme.disabledOpacity)
            .onHover { hover.isHovered = $0 }
    }
}

/// Shared inline text-link button style: accent by default, muted secondary when `quiet: true`, underline on hover.
struct LuttyLinkButtonStyle: ButtonStyle {
    var quiet: Bool = false

    init(quiet: Bool = false) {
        self.quiet = quiet
    }

    func makeBody(configuration: Configuration) -> some View {
        LuttyLinkButtonBody(configuration: configuration, quiet: quiet)
    }
}

/// `Menu` styled with exact `LuttyPicker` field chrome, replacing bespoke menu labels across panels.
struct LuttyTitleMenu<Content: View>: View {
    let title: String
    var systemImage: String? = nil
    var isActive: Bool = false
    var fillsWidth: Bool = false
    var detail: String = ""
    var accessibilityLabel: String? = nil
    @ViewBuilder let content: () -> Content

    init(
        _ title: String,
        systemImage: String? = nil,
        isActive: Bool = false,
        fillsWidth: Bool = false,
        detail: String = "",
        accessibilityLabel: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isActive = isActive
        self.fillsWidth = fillsWidth
        self.detail = detail
        self.accessibilityLabel = accessibilityLabel
        self.content = content
    }

    var body: some View {
        Menu(content: content) {
            HStack(spacing: 6) {
                if let systemImage, !systemImage.isEmpty {
                    Image(systemName: systemImage)
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(isActive ? LuttyTheme.accent : LuttyTheme.secondary)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(LuttyTheme.secondaryFont)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if fillsWidth { Spacer(minLength: 0) }
                Image(systemName: "chevron.up.chevron.down")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(isActive ? LuttyTheme.accent : LuttyTheme.secondary)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(isActive ? LuttyTheme.accent : LuttyTheme.primary)
            .padding(.horizontal, 9)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: LuttyTheme.formControlHeight)
            .background {
                LuttyTheme.optionSurface(selected: isActive, cornerRadius: LuttyTheme.fieldCornerRadius)
            }
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel ?? title)
        .optionTooltip(accessibilityLabel ?? title, detail: detail)
    }
}

/// Compact `26 × 24` minimum-target rail button replacing `TimelineRailIconButton`, `CompositeRailIconButton`,
/// and `NLECompactRailCell` across timelines and composite rails.
struct LuttyRailCell<Label: View>: View {
    let title: String
    var detail: String = ""
    var shortcut: ShortcutAction? = nil
    var active: Bool = false
    var isDestructive: Bool = false
    var tint: Color? = nil
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

    init(
        title: String,
        detail: String = "",
        shortcut: ShortcutAction? = nil,
        active: Bool = false,
        isDestructive: Bool = false,
        tint: Color? = nil,
        action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.title = title
        self.detail = detail
        self.shortcut = shortcut
        self.active = active
        self.isDestructive = isDestructive
        self.tint = tint
        self.action = action
        self.label = label
    }

    var body: some View {
        let resolvedTint = tint ?? (isDestructive ? LuttyTheme.error : (active ? LuttyTheme.accent : LuttyTheme.primary))
        let activeFillTint = tint ?? LuttyTheme.accent
        Button(role: isDestructive ? .destructive : nil, action: action) {
            label()
                .foregroundStyle(resolvedTint)
                .frame(minWidth: 26, minHeight: 24)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(activeFillTint.opacity(0.18))
                    } else if hover.isHovered && isEnabled {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(LuttyTheme.raised.opacity(0.85))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : LuttyTheme.disabledOpacity)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .optionTooltip(title, detail: detail, action: shortcut)
    }
}

extension LuttyRailCell where Label == Image {
    init(
        title: String,
        systemImage: String,
        detail: String = "",
        shortcut: ShortcutAction? = nil,
        active: Bool = false,
        isDestructive: Bool = false,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) {
        self.init(
            title: title,
            detail: detail,
            shortcut: shortcut,
            active: active,
            isDestructive: isDestructive,
            tint: tint,
            action: action
        ) {
            Image(systemName: systemImage)
        }
    }
}

/// Selectable row container with `optionSurface(fieldCornerRadius)` and consistent padding for Composite, Record,
/// Settings, and Help lists.
struct LuttyListRow<Content: View>: View {
    var isSelected: Bool = false
    var horizontalPadding: CGFloat = 10
    var verticalPadding: CGFloat = 8
    var action: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content

    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

    init(
        isSelected: Bool = false,
        horizontalPadding: CGFloat = 10,
        verticalPadding: CGFloat = 8,
        action: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.isSelected = isSelected
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.action = action
        self.content = content
    }

    var body: some View {
        if let action {
            Button(action: action) {
                rowSurface
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        } else {
            rowSurface
        }
    }

    private var rowSurface: some View {
        content()
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    if action != nil && hover.isHovered && !isSelected && isEnabled {
                        RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                            .fill(LuttyTheme.primary.opacity(0.045))
                    }
                    LuttyTheme.optionSurface(selected: isSelected, cornerRadius: LuttyTheme.fieldCornerRadius)
                }
            }
            .contentShape(Rectangle())
            .onHover { hover.isHovered = $0 }
    }
}

/// Shared preset colour swatch strip with optional `"None"` clear chip and optional inline hex input field
/// (reusable across Record Styles and Composite Titles).
struct LuttyColorSwatchRow: View {
    let presets: [String]
    let selectedHex: String?
    var clearTitle: String? = nil
    var onClear: (() -> Void)? = nil
    var hexBinding: Binding<String>? = nil
    var hexPlaceholder: String = "#FFFFFF"
    var swatchSize: CGFloat = 20
    let onSelect: (String) -> Void

    init(
        presets: [String],
        selectedHex: String?,
        clearTitle: String? = nil,
        onClear: (() -> Void)? = nil,
        hexBinding: Binding<String>? = nil,
        hexPlaceholder: String = "#FFFFFF",
        swatchSize: CGFloat = 20,
        onSelect: @escaping (String) -> Void
    ) {
        self.presets = presets
        self.selectedHex = selectedHex
        self.clearTitle = clearTitle
        self.onClear = onClear
        self.hexBinding = hexBinding
        self.hexPlaceholder = hexPlaceholder
        self.swatchSize = swatchSize
        self.onSelect = onSelect
    }

    init(
        hex: Binding<String>,
        presets: [String],
        showsHexField: Bool = true,
        hexPlaceholder: String = "#FFFFFF",
        swatchSize: CGFloat = 20
    ) {
        self.init(
            presets: presets,
            selectedHex: hex.wrappedValue,
            hexBinding: showsHexField ? hex : nil,
            hexPlaceholder: hexPlaceholder,
            swatchSize: swatchSize,
            onSelect: { hex.wrappedValue = $0 }
        )
    }

    /// Parses `#RGB`, `#RRGGBB`, or `#RRGGBBAA` hex strings into sRGB `Color`.
    static func color(fromHex raw: String, fallback: Color = .white) -> Color {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard let value = UInt64(cleaned, radix: 16) else { return fallback }
        switch cleaned.count {
        case 3:
            let r = Double((value >> 8) & 0xF) / 15.0
            let g = Double((value >> 4) & 0xF) / 15.0
            let b = Double(value & 0xF) / 15.0
            return Color(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
        case 6:
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            return Color(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
        case 8:
            let r = Double((value >> 24) & 0xFF) / 255.0
            let g = Double((value >> 16) & 0xFF) / 255.0
            let b = Double((value >> 8) & 0xFF) / 255.0
            let a = Double(value & 0xFF) / 255.0
            return Color(.sRGB, red: r, green: g, blue: b, opacity: a)
        default:
            return fallback
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            if let clearTitle, let onClear {
                LuttyChip(clearTitle, isSelected: selectedHex == nil, action: onClear)
            }
            ForEach(presets, id: \.self) { hex in
                let isSelected = selectedHex?.caseInsensitiveCompare(hex) == .orderedSame
                Button {
                    onSelect(hex)
                } label: {
                    Circle()
                        .fill(Self.color(fromHex: hex))
                        .overlay {
                            Circle()
                                .strokeBorder(
                                    isSelected ? LuttyTheme.accent : LuttyTheme.divider,
                                    lineWidth: isSelected ? 2 : 1
                                )
                        }
                        .frame(width: swatchSize, height: swatchSize)
                        .frame(width: max(24, swatchSize), height: max(24, swatchSize))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Colour \(hex)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .optionTooltip("Colour", detail: hex)
            }
            if let hexBinding {
                TextField(hexPlaceholder, text: hexBinding)
                    .font(LuttyTheme.captionFont.monospaced())
                    .frame(minWidth: 74, maxWidth: 96)
                    .accessibilityLabel("Colour hex")
            }
        }
    }
}

/// Consistent modal sheet shell with header, divider, padded content area, and Cancel / primary action footer.
struct LuttySheet<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    var primaryTitle: String = "Done"
    var primaryDisabled: Bool = false
    var cancelTitle: String = "Cancel"
    var width: CGFloat? = nil
    let onCancel: () -> Void
    let onPrimary: () -> Void
    @ViewBuilder let content: () -> Content

    init(
        title: String,
        subtitle: String? = nil,
        primaryTitle: String = "Done",
        primaryDisabled: Bool = false,
        cancelTitle: String = "Cancel",
        width: CGFloat? = nil,
        onCancel: @escaping () -> Void,
        onPrimary: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.primaryTitle = primaryTitle
        self.primaryDisabled = primaryDisabled
        self.cancelTitle = cancelTitle
        self.width = width
        self.onCancel = onCancel
        self.onPrimary = onPrimary
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(LuttyTheme.sectionFont)
                    .foregroundStyle(LuttyTheme.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, LuttyTheme.paneInset)
            .padding(.vertical, 14)

            LuttyDivider()

            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                content()
            }
            .padding(LuttyTheme.paneInset)
            .frame(maxWidth: .infinity, alignment: .leading)

            LuttyDivider()

            HStack(spacing: LuttyTheme.rowSpacing) {
                Spacer(minLength: 0)
                Button(cancelTitle, action: onCancel)
                    .buttonStyle(LuttyButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(primaryTitle, action: onPrimary)
                    .buttonStyle(LuttyButtonStyle(prominent: true))
                    .disabled(primaryDisabled)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, LuttyTheme.paneInset)
            .padding(.vertical, 12)
        }
        .frame(width: width)
        .luttyFormControls()
        .background(LuttyTheme.inspector)
    }
}

/// Single-field name prompt sheet built on `LuttySheet` (save/rename preset, style, or layout).
struct LuttyNamePromptSheet: View {
    let title: String
    var subtitle: String? = nil
    var placeholder: String = "Name"
    var primaryTitle: String = "Save"
    var cancelTitle: String = "Cancel"
    var width: CGFloat = 380
    let onCancel: () -> Void
    let onSubmit: (String) throws -> Void

    @StateObject private var model: Model

    @MainActor
    private final class Model: ObservableObject {
        @Published var text: String
        @Published var errorMessage: String?

        init(text: String) {
            self.text = text
        }
    }

    init(
        title: String,
        subtitle: String? = nil,
        placeholder: String = "Name",
        initialText: String = "",
        primaryTitle: String = "Save",
        cancelTitle: String = "Cancel",
        width: CGFloat = 380,
        onCancel: @escaping () -> Void,
        onSubmit: @escaping (String) throws -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.placeholder = placeholder
        self.primaryTitle = primaryTitle
        self.cancelTitle = cancelTitle
        self.width = width
        self.onCancel = onCancel
        self.onSubmit = onSubmit
        _model = StateObject(wrappedValue: Model(text: initialText))
    }

    var body: some View {
        LuttySheet(
            title: title,
            subtitle: subtitle,
            primaryTitle: primaryTitle,
            primaryDisabled: model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            cancelTitle: cancelTitle,
            width: width,
            onCancel: onCancel,
            onPrimary: {
                do {
                    try onSubmit(model.text)
                } catch {
                    model.errorMessage = error.localizedDescription
                }
            }
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                TextField(placeholder, text: $model.text)
                if let errorMessage = model.errorMessage {
                    LuttyBanner(severity: .warning, message: errorMessage)
                }
            }
        }
    }
}

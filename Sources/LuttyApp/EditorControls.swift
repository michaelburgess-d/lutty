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
            .frame(minWidth: 32, minHeight: 32)
            .background {
                ZStack {
                    if configuration.isPressed {
                        RoundedRectangle(cornerRadius: 8).fill(LuttyTheme.primary.opacity(0.1))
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
                .frame(width: 32, height: 32)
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
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            LuttySliderHeader(title: title, value: readout)
            slider
                .labelsHidden()
                .accessibilityLabel(accessibilityTitle ?? title)
                .accessibilityValue(readout)
                .modifier(OptionalSliderReset(title: accessibilityTitle ?? title, value: $value, resetTo: resetTo,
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
    let onReset: () -> Void

    func body(content: Content) -> some View {
        if let resetTo {
            content.sliderReset(title, value: $value, to: resetTo, onReset: onReset)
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

    init(_ title: String, selection: Binding<Value>, choices: [LuttyChoice<Value>], showsTitle: Bool = true) {
        self.title = title
        _selection = selection
        self.choices = choices
        self.showsTitle = showsTitle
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
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(current)
        .disabled(choices.isEmpty)
    }
}

/// A row of icon choices in one outlined group. The chosen one has the accent outline and a heavier accent icon;
/// the others are plain icons on the pane's background.
struct LuttySegments<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let choices: [LuttyChoice<Value>]
    let symbol: (Value) -> String
    var detail: (Value) -> String = { _ in "" }
    var shortcut: (Value) -> ShortcutAction? = { _ in nil }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices) { choice in
                let selected = selection == choice.id
                Button { selection = choice.id } label: {
                    Image(systemName: symbol(choice.id))
                        .font(LuttyTheme.bodyFont.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background { if selected { LuttyTheme.optionSurface(selected: true, cornerRadius: 6) } }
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
        let shape = RoundedRectangle(cornerRadius: 6)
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
        let shape = RoundedRectangle(cornerRadius: 6)
        return background(LuttyTheme.canvas, in: shape)
            .overlay { shape.strokeBorder(LuttyTheme.divider).allowsHitTesting(false) }
    }

    func luttyFormControls() -> some View {
        textFieldStyle(LuttyTextFieldStyle(fill: LuttyTheme.canvas, stroke: LuttyTheme.divider))
            .buttonStyle(LuttyButtonStyle())
            .toggleStyle(LuttyToggleStyle())
    }
}

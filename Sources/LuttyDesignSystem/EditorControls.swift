import AppKit
import LuttyCore
import SwiftUI

package struct LuttyIconButton: View {
    package let title: String
    package let systemImage: String
    package var detail: String?
    /// The key that does the same.
    package var key: ControlKey?
    package var role: ButtonRole?
    package var prominent = false
    package var showsTitle = false
    package let action: () -> Void

    package var body: some View {
        Button(role: role, action: action) {
            if showsTitle {
                Label(title, systemImage: systemImage)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Image(systemName: systemImage)
            }
        }
            .buttonStyle(LuttyButtonStyle(prominent: prominent))
            .accessibilityLabel(title)
            .optionTooltip(title, detail: detail ?? "", key: key)
    }

    package init(
        title: String,
        systemImage: String,
        detail: String? = nil,
        shortcut: ShortcutAction? = nil,
        key: ControlKey? = nil,
        role: ButtonRole? = nil,
        prominent: Bool = false,
        showsTitle: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.detail = detail
        self.key = key ?? shortcut.map { .action($0) }
        self.role = role
        self.prominent = prominent
        self.showsTitle = showsTitle
        self.action = action
    }
}

/// The app's button (`DESIGN-GUIDE.md §5.1`):
/// - Regular: calm borderless `LuttyTheme.surface` fill lifting to `elevated` on hover/press.
/// - Prominent (strict 1-CTA budget): solid `accent` or tinted fill with high-contrast dark ink text on every tint.
///   Disabled, it is an `elevated` fill with `secondary` text, so people can still read what they can't do yet.
package struct LuttyButtonStyle: ButtonStyle {
    package var prominent = false
    package var compact = false
    package var tint: Color? = nil

    package init(prominent: Bool = false, compact: Bool = false, tint: Color? = nil) {
        self.prominent = prominent
        self.compact = compact
        self.tint = tint
    }

    package func makeBody(configuration: Configuration) -> some View {
        LuttyButtonBody(configuration: configuration, prominent: prominent, compact: compact, tint: tint)
    }
}

private struct LuttyButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let prominent: Bool
    let compact: Bool
    let tint: Color?

    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let radius = compact ? LuttyTheme.fieldCornerRadius : LuttyTheme.controlCornerRadius
        let minSize: CGFloat = compact ? 26 : LuttyTheme.actionMinSize
        let resolvedAccent = tint ?? LuttyTheme.accent
        let emphasise = differentiateWithoutColor || contrast == .increased
        let foreground: Color = if prominent {
            enabled ? LuttyTheme.accentInk : LuttyTheme.secondary
        } else if configuration.role == .destructive {
            LuttyTheme.error
        } else {
            LuttyTheme.primary
        }
        let shape = RoundedRectangle(cornerRadius: radius)

        return configuration.label
            .foregroundStyle(foreground)
            .padding(.horizontal, compact ? 9 : 12)
            .frame(minWidth: minSize, minHeight: minSize)
            .background {
                if prominent {
                    ZStack {
                        if enabled {
                            shape.fill(resolvedAccent.opacity(configuration.isPressed ? 0.84 : (hover.isHovered ? 0.94 : 1.0)))
                        } else {
                            shape.fill(LuttyTheme.elevated)
                        }
                        if emphasise {
                            shape.strokeBorder(LuttyTheme.primary, lineWidth: 1.5)
                        }
                    }
                    .shadow(
                        color: (LuttyTheme.isNeon && enabled) ? resolvedAccent.opacity(0.22) : .clear,
                        radius: 8,
                        y: 0
                    )
                } else {
                    ZStack {
                        shape.fill(
                            configuration.isPressed
                                ? LuttyTheme.popoverSurface
                                : (hover.isHovered && enabled ? LuttyTheme.elevated : LuttyTheme.surface)
                        )
                        if emphasise {
                            shape.strokeBorder(LuttyTheme.divider, lineWidth: 1)
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .luttyDisabledLook(enabled: enabled, dims: !prominent)
            .onHover { hover.isHovered = $0 }
            .modifier(LuttyStyledButtonFocus(cornerRadius: radius))
    }
}

/// Unified split button (`DESIGN-GUIDE.md §5.1`): merges a primary action and its trailing dropdown menu into one
/// cohesive borderless tonal or prominent pill with an internal hairline separator (never two disconnected boxes).
package struct LuttySplitButton<MenuContent: View>: View {
    package let title: String
    package var systemImage: String? = nil
    package var prominent: Bool = false
    package var tint: Color? = nil
    package var detail: String = ""
    package var menuTitle: String = "Options"
    package var menuDetail: String = ""
    package var actionIdentifier: String? = nil
    package var menuIdentifier: String? = nil
    /// The key that does the same as the main part, which shows it after its title.
    package var key: ControlKey? = nil
    package let action: () -> Void
    @ViewBuilder package let menuContent: () -> MenuContent

    @StateObject private var hoverAction = LuttyHoverBox()
    @StateObject private var hoverMenu = LuttyHoverBox()
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    package var body: some View {
        let resolvedAccent = tint ?? LuttyTheme.accent
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
        let foreground: Color = prominent ? (enabled ? LuttyTheme.accentInk : LuttyTheme.secondary) : LuttyTheme.primary
        let separatorColor: Color = prominent ? foreground.opacity(0.22) : Color.white.opacity(0.08)
        let emphasise = differentiateWithoutColor || contrast == .increased

        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 6) {
                    if let systemImage, !systemImage.isEmpty {
                        Image(systemName: systemImage)
                            .font(LuttyTheme.iconSmallFont.weight(.medium))
                            .foregroundStyle(prominent ? foreground : (tint ?? LuttyTheme.accent))
                            .accessibilityHidden(true)
                    }
                    Text(key?.display.map { "\(title)  \($0)" } ?? title)
                        .font(LuttyTheme.secondaryFont.weight(prominent ? .semibold : .medium))
                        .foregroundStyle(foreground)
                        .lineLimit(1)
                }
                .padding(.leading, 12)
                .padding(.trailing, 10)
                .frame(minHeight: LuttyTheme.actionMinSize)
                .background(
                    hoverAction.isHovered && enabled
                        ? (prominent ? Color.white.opacity(0.08) : LuttyTheme.elevated)
                        : Color.clear
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .luttyPressFocus()
            .onHover { hoverAction.isHovered = $0 }
            .accessibilityLabel(title)
            .modifier(OptionalAccessibilityIdentifier(id: actionIdentifier))
            .optionTooltip(title, detail: detail, key: key)

            Rectangle()
                .fill(separatorColor)
                .frame(width: 1, height: 16)
                .accessibilityHidden(true)

            Menu(content: menuContent) {
                Image(systemName: "chevron.down")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(prominent ? foreground : LuttyTheme.secondary)
                    .frame(width: 28, height: LuttyTheme.actionMinSize)
                    .background(
                        hoverMenu.isHovered && enabled
                            ? (prominent ? Color.white.opacity(0.08) : LuttyTheme.elevated)
                            : Color.clear
                    )
                    .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .luttyPressFocus()
            .onHover { hoverMenu.isHovered = $0 }
            .accessibilityLabel(menuTitle)
            .modifier(OptionalAccessibilityIdentifier(id: menuIdentifier))
            .optionTooltip(menuTitle, detail: menuDetail)
        }
        .background {
            if prominent {
                shape.fill(enabled ? resolvedAccent : LuttyTheme.elevated)
                    .shadow(
                        color: (LuttyTheme.isNeon && enabled) ? resolvedAccent.opacity(0.22) : .clear,
                        radius: 8,
                        y: 0
                    )
            } else {
                shape.fill(LuttyTheme.surface)
            }
        }
        .overlay {
            if emphasise {
                shape.strokeBorder(prominent ? LuttyTheme.primary : LuttyTheme.divider, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .luttyDisabledLook(enabled: enabled, dims: !prominent)
    }

    package init(
        title: String,
        systemImage: String? = nil,
        prominent: Bool = false,
        tint: Color? = nil,
        detail: String = "",
        menuTitle: String = "Options",
        menuDetail: String = "",
        actionIdentifier: String? = nil,
        menuIdentifier: String? = nil,
        key: ControlKey? = nil,
        action: @escaping () -> Void,
        @ViewBuilder menuContent: @escaping () -> MenuContent
    ) {
        self.title = title
        self.systemImage = systemImage
        self.prominent = prominent
        self.tint = tint
        self.detail = detail
        self.menuTitle = menuTitle
        self.menuDetail = menuDetail
        self.actionIdentifier = actionIdentifier
        self.menuIdentifier = menuIdentifier
        self.key = key
        self.action = action
        self.menuContent = menuContent
    }
}

private struct OptionalAccessibilityIdentifier: ViewModifier {
    let id: String?
    func body(content: Content) -> some View {
        if let id {
            content.accessibilityIdentifier(id)
        } else {
            content
        }
    }
}

package struct LuttyIconMenu<Content: View>: View {
    package let title: String
    package let systemImage: String
    package var detail: String?
    /// Why the menu can't be used now. Disables and dims it, and replaces its tooltip and spoken hint.
    package var disabledReason: String?
    package var shortcut: ShortcutAction?
    @ViewBuilder package let content: () -> Content
    @StateObject private var hover = LuttyHoverBox()

    package var body: some View {
        Menu(content: content) {
            Image(systemName: systemImage)
                .font(LuttyTheme.iconSmallFont.weight(.medium))
                .foregroundStyle(hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary)
                .frame(width: LuttyTheme.actionMinSize, height: LuttyTheme.actionMinSize)
                .background {
                    RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                        .fill(hover.isHovered ? LuttyTheme.elevated : LuttyTheme.surface)
                }
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .luttyPressFocus()
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(title)
        .optionTooltip(title, detail: detail ?? "", action: shortcut)
        .luttyDisabled(reason: disabledReason, title: title)
    }

    package init(
        title: String,
        systemImage: String,
        detail: String? = nil,
        disabledReason: String? = nil,
        shortcut: ShortcutAction? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.detail = detail
        self.disabledReason = disabledReason
        self.shortcut = shortcut
        self.content = content
    }
}

package struct LuttyChoice<Value: Hashable>: Identifiable {
    package let id: Value
    package let title: String

    package init(_ id: Value, _ title: String) {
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
package struct LuttyFormRow<Control: View>: View {
    package let title: String
    package var field = false
    @ViewBuilder package let control: () -> Control

    package init(_ title: String, field: Bool = false, @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.field = field
        self.control = control
    }

    package var body: some View {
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
package struct LuttyValueRow: View {
    package let title: String
    package let value: String

    package init(_ title: String, value: String) {
        self.title = title
        self.value = value
    }

    package var body: some View {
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

package struct LuttyPicker<Value: Hashable>: View {
    package let title: String
    @Binding package var selection: Value
    package let choices: [LuttyChoice<Value>]
    package let showsTitle: Bool
    package let accessibilityTitle: String?
    package let isActive: Bool
    package let placeholder: String
    /// Why the picker can't be used now, as an instruction. Disables and dims it, and becomes its tooltip and spoken
    /// hint: "Turn on Normalise Loudness to choose a target."
    package let disabledReason: String?

    package init(
        _ title: String,
        selection: Binding<Value>,
        choices: [LuttyChoice<Value>],
        showsTitle: Bool = true,
        accessibilityTitle: String? = nil,
        isActive: Bool = false,
        disabledReason: String? = nil
    ) {
        self.title = title
        _selection = selection
        self.choices = choices
        self.showsTitle = showsTitle
        self.accessibilityTitle = accessibilityTitle
        self.isActive = isActive
        self.placeholder = "Choose"
        self.disabledReason = disabledReason
    }

    package init<Selection: Hashable>(
        _ title: String,
        selection: Binding<Selection?>,
        choices: [LuttyChoice<Selection>],
        placeholder: String = "Choose",
        clearTitle: String? = nil,
        showsTitle: Bool = true,
        accessibilityTitle: String? = nil,
        isActive: Bool = false,
        disabledReason: String? = nil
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
        self.disabledReason = disabledReason
    }

    package var body: some View {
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
                    // The menu exposes each part of its label, so visible arrows would be a second control.
                    .accessibilityHidden(true)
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
        .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
        .accessibilityLabel(accessibilityTitle ?? title)
        .accessibilityValue(current)
        .luttyDisabled(reason: disabledReason ?? (choices.isEmpty ? "There is nothing to choose from yet." : nil),
                       title: accessibilityTitle ?? title)
    }
}

/// A row of icon or titled choices in one outlined group. The chosen one is raised, with brighter
/// words and an accent line under it; the others sit plain on the pane's background.
package struct LuttySegments<Value: Hashable>: View {
    package let title: String
    @Binding package var selection: Value
    package let choices: [LuttyChoice<Value>]
    package let symbol: ((Value) -> String)?
    package let showsTitle: Bool
    package var detail: (Value) -> String = { _ in "" }
    package var shortcut: (Value) -> ShortcutAction? = { _ in nil }
    /// For keys that aren't commands people can change.
    package var key: (Value) -> ControlKey? = { _ in nil }

    package init(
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

    package init(
        title: String,
        selection: Binding<Value>,
        choices: [LuttyChoice<Value>],
        showsTitle: Bool,
        symbol: ((Value) -> String)? = nil,
        detail: @escaping (Value) -> String = { _ in "" },
        shortcut: @escaping (Value) -> ShortcutAction? = { _ in nil },
        key: @escaping (Value) -> ControlKey? = { _ in nil }
    ) {
        self.title = title
        _selection = selection
        self.choices = choices
        self.symbol = symbol
        self.showsTitle = showsTitle
        self.detail = detail
        self.shortcut = shortcut
        self.key = key
    }

    package var body: some View {
        HStack(spacing: 2) {
            ForEach(choices) { choice in
                let selected = selection == choice.id
                Button { selection = choice.id } label: {
                    Group {
                        if showsTitle {
                            HStack(spacing: 5) {
                                if let symbolName = symbol?(choice.id) {
                                    Image(systemName: symbolName)
                                        .font(LuttyTheme.iconSmallFont.weight(selected ? .semibold : .regular))
                                        .accessibilityHidden(true)
                                }
                                Text(choice.title)
                                    .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .medium))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 6)
                        } else if let symbolName = symbol?(choice.id) {
                            Image(systemName: symbolName)
                                .font(LuttyTheme.iconSmallFont.weight(selected ? .semibold : .regular))
                        } else {
                            Text(choice.title)
                                .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(selected ? LuttyTheme.primary : LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, minHeight: LuttyTheme.segmentMinHeight - 2)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius - 1)
                                .fill(LuttyTheme.elevated)
                        }
                    }
                    .luttySelectedUnderline(selected)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius - 1)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .optionTooltip(choice.title, detail: detail(choice.id),
                               key: key(choice.id) ?? shortcut(choice.id).map { ControlKey.action($0) })
            }
        }
        .padding(3)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(LuttyTheme.canvas)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

package struct LuttyTextFieldStyle: TextFieldStyle {
    package let fill: Color
    package let stroke: Color

    package func _body(configuration: TextField<_Label>) -> some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
        return configuration
            .textFieldStyle(.plain)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(fill, in: shape)
            .overlay {
                if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                    shape.strokeBorder(stroke).allowsHitTesting(false)
                }
            }
    }

    package init(fill: Color, stroke: Color) {
        self.fill = fill
        self.stroke = stroke
    }
}

package struct LuttyToggleStyle: ToggleStyle {
    package func makeBody(configuration: Configuration) -> some View {
        LuttyToggleBody(configuration: configuration)
    }

    package init() {}
}

private struct LuttyToggleBody: View {
    let configuration: ToggleStyle.Configuration
    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .foregroundStyle(configuration.isOn ? LuttyTheme.accent : LuttyTheme.secondary)
                configuration.label
            }
            .frame(minHeight: 24)
            .background {
                if hover.isHovered && enabled {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(LuttyTheme.surface)
                        // Drawn past the words so they keep their place on the form's edge.
                        .padding(.horizontal, -4)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
        .luttyDisabledLook(enabled: enabled)
        .onHover { hover.isHovered = $0 }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.checkbox)
        }
    }
}

extension View {
    package func luttyInputSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
        return background(LuttyTheme.canvas, in: shape)
            .overlay {
                if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                    shape.strokeBorder(LuttyTheme.divider).allowsHitTesting(false)
                }
            }
    }

    package func luttyFormControls() -> some View {
        textFieldStyle(LuttyTextFieldStyle(fill: LuttyTheme.canvas, stroke: LuttyTheme.divider))
            .buttonStyle(LuttyButtonStyle())
            .toggleStyle(LuttyToggleStyle())
    }
}

/// Shared icon label used by plain tray buttons and menus so glyph size, tint, and hit area stay identical.
package struct TrayIconGlyph: View {
    package let systemImage: String
    package var active = false
    package var size = LuttyTheme.trayControlSize

    package var body: some View {
        Image(systemName: systemImage)
            .font(LuttyTheme.iconSmallFont.weight(active ? .medium : .regular))
            .foregroundStyle(active ? LuttyTheme.primary : LuttyTheme.secondary)
            .frame(width: size.width, height: size.height)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(LuttyTheme.surface)
                }
            }
            .contentShape(Rectangle())
    }

    package init(systemImage: String, active: Bool = false, size: CGSize = LuttyTheme.trayControlSize) {
        self.systemImage = systemImage
        self.active = active
        self.size = size
    }
}

/// A plain icon button for the tray's rows and edge columns: a glyph with no surface behind it, like the
/// transport's Play button. `active` draws it in the accent colour, for the current choice of a toggle.
package struct TrayIconButton: View {
    /// The cell in a row: as tall as the Play button.
    package static let rowSize = LuttyTheme.trayControlSize
    /// The glyph size, as large as Play and Grab Frame so each icon reads at a glance.
    package static let glyphSize: CGFloat = LuttyTheme.trayGlyphSize

    package let title: String
    package let systemImage: String
    package var detail = ""
    package var shortcut: ShortcutAction?
    package var active = false
    package var size = TrayIconButton.rowSize
    package let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    package var body: some View {
        Button(action: action) {
            TrayIconGlyph(systemImage: systemImage, active: active, size: size)
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
        .luttyDisabledLook(enabled: enabled)
        .accessibilityLabel(title)
        .optionTooltip(title, detail: detail, action: shortcut)
    }

    package init(
        title: String,
        systemImage: String,
        detail: String = "",
        shortcut: ShortcutAction? = nil,
        active: Bool = false,
        size: CGSize = TrayIconButton.rowSize,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.detail = detail
        self.shortcut = shortcut
        self.active = active
        self.size = size
        self.action = action
    }
}

/// Shared secondary/caption description text under an inspector control.
package struct LuttyRowNote: View {
    package let text: String
    package var font: Font = LuttyTheme.secondaryFont

    package init(_ text: String, font: Font = LuttyTheme.secondaryFont) {
        self.text = text
        self.font = font
    }

    package var body: some View {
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
package struct LuttyToggleRow: View {
    package let title: String
    @Binding package var isOn: Bool
    package var tooltipTitle: String? = nil
    package var detail: String? = nil
    package var caption: String? = nil

    package var body: some View {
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

    package init(
        title: String,
        isOn: Binding<Bool>,
        tooltipTitle: String? = nil,
        detail: String? = nil,
        caption: String? = nil
    ) {
        self.title = title
        self._isOn = isOn
        self.tooltipTitle = tooltipTitle
        self.detail = detail
        self.caption = caption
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
            .opacity(isEnabled && configuration.isPressed ? 0.75 : 1)
            .luttyDisabledLook(enabled: isEnabled)
            .onHover { hover.isHovered = $0 }
            .modifier(LuttyStyledButtonFocus(cornerRadius: LuttyTheme.microCornerRadius))
    }
}

/// Shared inline text-link button style: accent by default, secondary when `quiet: true`, underline on hover.
package struct LuttyLinkButtonStyle: ButtonStyle {
    package var quiet: Bool = false

    package init(quiet: Bool = false) {
        self.quiet = quiet
    }

    package func makeBody(configuration: Configuration) -> some View {
        LuttyLinkButtonBody(configuration: configuration, quiet: quiet)
    }
}

/// `Menu` styled with exact `LuttyPicker` field chrome, replacing bespoke menu labels across panels.
package struct LuttyTitleMenu<Content: View>: View {
    package let title: String
    package var systemImage: String? = nil
    package var isActive: Bool = false
    package var fillsWidth: Bool = false
    package var detail: String = ""
    package var accessibilityLabel: String? = nil
    /// Why the menu can't be used now. Disables and dims it, and replaces its tooltip and spoken hint.
    package var disabledReason: String? = nil
    @ViewBuilder package let content: () -> Content

    package init(
        _ title: String,
        systemImage: String? = nil,
        isActive: Bool = false,
        fillsWidth: Bool = false,
        detail: String = "",
        accessibilityLabel: String? = nil,
        disabledReason: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isActive = isActive
        self.fillsWidth = fillsWidth
        self.detail = detail
        self.accessibilityLabel = accessibilityLabel
        self.disabledReason = disabledReason
        self.content = content
    }

    package var body: some View {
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
        .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
        .accessibilityLabel(accessibilityLabel ?? title)
        .optionTooltip(accessibilityLabel ?? title, detail: detail)
        .luttyDisabled(reason: disabledReason, title: accessibilityLabel ?? title)
    }
}

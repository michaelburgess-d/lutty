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
                    .lineLimit(1)
                    .truncationMode(.tail)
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

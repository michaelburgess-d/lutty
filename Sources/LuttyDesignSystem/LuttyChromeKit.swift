import AppKit
import LuttyCore
import SwiftUI

// MARK: - Shared Component Kit (Plan 100 Batch 6.1)

/// Shared 1 pt hairline divider (horizontal by default, or vertical when `vertical: true`).
package struct LuttyDivider: View {
    package var vertical: Bool = false
    package var horizontalPadding: CGFloat = 0

    package init(vertical: Bool = false, horizontalPadding: CGFloat = 0) {
        self.vertical = vertical
        self.horizontalPadding = horizontalPadding
    }

    package var body: some View {
        Rectangle()
            .fill(LuttyTheme.subtleHairline)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .padding(.horizontal, horizontalPadding)
            .accessibilityHidden(true)
    }
}

/// Shared subtle middle-dot (`·`) separator for status trays and metadata rows.
package struct LuttyMiddleDot: View {
    package var font: Font = LuttyTheme.captionFont

    package init(font: Font = LuttyTheme.captionFont) {
        self.font = font
    }

    package var body: some View {
        Text("·")
            .font(font)
            .foregroundStyle(LuttyTheme.muted)
            .accessibilityHidden(true)
    }
}

/// Shared search field with magnifier glyph, clear `×` button when non-empty, and `optionSurface(field)` chrome.
package struct LuttySearchField: View {
    package let placeholder: String
    @Binding package var text: String
    package var accessibilityIdentifier: String? = nil
    package var focusBinding: FocusState<Bool>.Binding? = nil
    package var onSubmit: (() -> Void)? = nil
    /// Follows focus for callers that don't bind it themselves.
    @FocusState private var ownFocus: Bool

    package init(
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

    package var body: some View {
        let isFocused = focusBinding?.wrappedValue ?? ownFocus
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
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
                .accessibilityLabel("Clear search")
                .optionTooltip("Clear Search", detail: "Clear the search query.")
            }
        }
        .padding(.horizontal, 8)
        .frame(minHeight: LuttyTheme.formControlHeight)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                .fill(LuttyTheme.canvas)
        }
        .luttyFocusRing(isFocused, cornerRadius: LuttyTheme.fieldCornerRadius)
    }

    @ViewBuilder
    private var configuredField: some View {
        let base = TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.primary)
            .onSubmit { onSubmit?() }
            .focused(focusBinding ?? $ownFocus)
            .accessibilityLabel(placeholder)

        if let accessibilityIdentifier {
            base.accessibilityIdentifier(accessibilityIdentifier)
        } else {
            base
        }
    }
}

/// The one close or dismiss button: a quiet × with a 24 pt target. `label` says what it closes ("Dismiss tip"), and
/// `detail` what happens next.
package struct LuttyCloseButton: View {
    package let label: String
    package var detail: String
    package var accessibilityIdentifier: String?
    /// The key that does the same.
    package var key: ControlKey?
    package let action: () -> Void

    @StateObject private var hover = LuttyHoverBox()

    package init(
        label: String,
        detail: String = "",
        accessibilityIdentifier: String? = nil,
        key: ControlKey? = nil,
        action: @escaping () -> Void
    ) {
        self.label = label
        self.detail = detail
        self.accessibilityIdentifier = accessibilityIdentifier
        self.key = key
        self.action = action
    }

    package var body: some View {
        let button = Button(action: action) {
            Image(systemName: "xmark")
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary)
                .frame(width: 24, height: 24)
                .background {
                    if hover.isHovered {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(LuttyTheme.primary.opacity(0.08))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(label)
        .optionTooltip(label, detail: detail, key: key)

        if let accessibilityIdentifier {
            button.accessibilityIdentifier(accessibilityIdentifier)
        } else {
            button
        }
    }
}

/// Shared tappable chip/filter button (`segmentMinHeight`, `fieldCornerRadius`, theme tint, optional `overImage` HUD backdrop).
package struct LuttyChip: View {
    package let title: String
    package var icon: String? = nil
    package var detail: String? = nil
    package var isSelected: Bool = false
    package var overImage: Bool = false
    package var tint: Color = LuttyTheme.accent
    /// The key that does the same.
    package var key: ControlKey?
    package let action: () -> Void

    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

    package init(
        _ title: String,
        icon: String? = nil,
        detail: String? = nil,
        isSelected: Bool = false,
        overImage: Bool = false,
        tint: Color = LuttyTheme.accent,
        shortcut: ShortcutAction? = nil,
        key: ControlKey? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.detail = detail
        self.isSelected = isSelected
        self.overImage = overImage
        self.tint = tint
        self.key = key ?? shortcut.map { .action($0) }
        self.action = action
    }

    package init(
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

    package var body: some View {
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
                        shape.fill(isSelected ? tint.opacity(0.24) : Color.black.opacity(hover.isHovered ? 0.72 : 0.56))
                        if isSelected {
                            shape.strokeBorder(tint.opacity(0.65), lineWidth: 1)
                        }
                    }
                } else {
                    if isSelected {
                        shape.fill(tint.opacity(0.15))
                    } else {
                        shape.fill(hover.isHovered && isEnabled ? LuttyTheme.elevated : LuttyTheme.surface)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
        .onHover { hover.isHovered = $0 }
        .luttyDisabledLook(enabled: isEnabled)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .optionTooltip(title, detail: detail ?? "", key: key)
    }
}

/// Consistent sub-group heading inside an expanded section.
package struct LuttyGroupLabel: View {
    package let title: String
    package var detail: String? = nil

    package init(_ title: String, detail: String? = nil) {
        self.title = title
        self.detail = detail
    }

    package var body: some View {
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
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Compact `26 × 24` minimum-target rail button replacing `TimelineRailIconButton`, `CompositeRailIconButton`,
/// and `NLECompactRailCell` across timelines and composite rails.
package struct LuttyRailCell<Label: View>: View {
    package let title: String
    package var detail: String = ""
    package var shortcut: ShortcutAction? = nil
    package var active: Bool = false
    package var isDestructive: Bool = false
    package var tint: Color? = nil
    package let action: () -> Void
    @ViewBuilder package let label: () -> Label

    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

    package init(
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

    package var body: some View {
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
        .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
        .luttyDisabledLook(enabled: isEnabled)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(active ? .isSelected : [])
        .optionTooltip(title, detail: detail, action: shortcut)
    }
}

extension LuttyRailCell where Label == Image {
    package init(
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
package struct LuttyListRow<Content: View>: View {
    package var isSelected: Bool = false
    package var horizontalPadding: CGFloat = 10
    package var verticalPadding: CGFloat = 8
    package var action: (() -> Void)? = nil
    @ViewBuilder package let content: () -> Content

    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

    package init(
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

    package var body: some View {
        if let action {
            Button(action: action) {
                rowSurface
            }
            .buttonStyle(.plain)
            .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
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
                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                    .fill(
                        isSelected
                            ? LuttyTheme.elevated
                            : (action != nil && hover.isHovered && isEnabled ? LuttyTheme.elevated.opacity(0.75) : LuttyTheme.surface)
                    )
            }
            .contentShape(Rectangle())
            .onHover { hover.isHovered = $0 }
    }
}

private struct SelectedTick: ViewModifier {
    let selected: Bool
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.overlay(alignment: .topTrailing) {
            if selected, differentiateWithoutColor || contrast == .increased {
                Image(systemName: "checkmark.circle.fill")
                    .font(LuttyTheme.captionFont.weight(.bold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(LuttyTheme.accentInk, LuttyTheme.accent)
                    .padding(2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    /// The 2 pt line under the chosen one of several words or icons, so the choice doesn't rest on a small change of shade.
    package func luttySelectedUnderline(_ selected: Bool, inset: CGFloat = 8) -> some View {
        overlay(alignment: .bottom) {
            if selected {
                Capsule()
                    .fill(LuttyTheme.accent)
                    .frame(height: 2)
                    .padding(.horizontal, inset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    /// Adds a tick to a chosen tile or swatch when Differentiate Without Colour or Increase Contrast is on.
    package func luttySelectedTick(_ selected: Bool) -> some View {
        modifier(SelectedTick(selected: selected))
    }
}

/// Shared preset colour swatch strip with optional `"None"` clear chip and optional inline hex input field
/// (reusable across Record Styles and Composite Titles).
package struct LuttyColorSwatchRow: View {
    package let presets: [String]
    package let selectedHex: String?
    package var clearTitle: String? = nil
    package var onClear: (() -> Void)? = nil
    package var hexBinding: Binding<String>? = nil
    package var hexPlaceholder: String = "#FFFFFF"
    package var swatchSize: CGFloat = 20
    package let onSelect: (String) -> Void

    package init(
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

    package init(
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
    package static func color(fromHex raw: String, fallback: Color = .white) -> Color {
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

    package var body: some View {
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
                        .luttySelectedTick(isSelected)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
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
package struct LuttySheet<Content: View>: View {
    package let title: String
    package var subtitle: String? = nil
    package var primaryTitle: String = "Done"
    package var primaryDisabled: Bool = false
    /// Why the main button is disabled, for its tooltip and spoken hint.
    package var primaryDisabledReason: String? = nil
    package var cancelTitle: String = "Cancel"
    package var width: CGFloat? = nil
    package let onCancel: () -> Void
    package let onPrimary: () -> Void
    @ViewBuilder package let content: () -> Content

    package init(
        title: String,
        subtitle: String? = nil,
        primaryTitle: String = "Done",
        primaryDisabled: Bool = false,
        primaryDisabledReason: String? = nil,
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
        self.primaryDisabledReason = primaryDisabledReason
        self.cancelTitle = cancelTitle
        self.width = width
        self.onCancel = onCancel
        self.onPrimary = onPrimary
        self.content = content
    }

    package var body: some View {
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
                    .luttyDisabled(reason: primaryDisabled ? primaryDisabledReason : nil, title: primaryTitle)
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
package struct LuttyNamePromptSheet: View {
    package let title: String
    package var subtitle: String? = nil
    package var placeholder: String = "Name"
    package var primaryTitle: String = "Save"
    package var cancelTitle: String = "Cancel"
    package var width: CGFloat = 380
    package let onCancel: () -> Void
    package let onSubmit: (String) throws -> Void

    @StateObject private var model: Model

    @MainActor
    private final class Model: ObservableObject {
        @Published var text: String
        @Published var errorMessage: String?

        init(text: String) {
            self.text = text
        }
    }

    package init(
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

    package var body: some View {
        LuttySheet(
            title: title,
            subtitle: subtitle,
            primaryTitle: primaryTitle,
            primaryDisabled: model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            primaryDisabledReason: "Type a name first.",
            cancelTitle: cancelTitle,
            width: width,
            onCancel: onCancel,
            onPrimary: {
                do {
                    try onSubmit(model.text)
                } catch {
                    model.errorMessage = FailureText.plainReason(for: error)
                }
            }
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                TextField(placeholder, text: $model.text)
                if let errorMessage = model.errorMessage {
                    LuttyBanner(severity: .warning, message: errorMessage, dismissal: .dismiss { model.errorMessage = nil })
                }
            }
        }
    }
}

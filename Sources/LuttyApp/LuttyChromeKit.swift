import LuttyCore
import SwiftUI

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

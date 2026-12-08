import LuttyCore
import SwiftUI

/// Unified compact reset (`↺`) button shared across `LuttyDisclosure`, `sliderReset`, and `LuttySetting*Row`.
///
/// Callers render `LuttyResetButton` only when a value or section is modified/overridden; at defaults, omit it
/// (or reserve clear space on sliders/settings so controls never shift horizontally).
package struct LuttyResetButton: View {
    package let title: String
    package var detail: String = ""
    package var target: String? = nil
    package var undoable: Bool = false
    package var shortcut: ShortcutAction? = nil
    package var glyphFont: Font = LuttyTheme.captionFont.weight(.medium)
    package var width: CGFloat = 20
    package var height: CGFloat = 20
    package var accessibilityIdentifier: String? = nil
    package let action: () -> Void

    @StateObject private var hover = LuttyHoverBox()

    private var resolvedLabel: String {
        title.hasPrefix("Reset ") ? title : "Reset \(title)"
    }

    private var tooltipDetail: String {
        if let target, !target.isEmpty {
            let thing = title.hasPrefix("Reset ") ? String(title.dropFirst("Reset ".count)) : title
            return undoable
                ? "Reset \(thing) to \(target). ⌘Z restores it."
                : "Reset \(thing) to \(target)."
        }
        if !detail.isEmpty {
            return detail
        }
        let thing = title.hasPrefix("Reset ") ? String(title.dropFirst("Reset ".count)) : title
        return undoable
            ? "Reset \(thing) to default. ⌘Z restores it."
            : "Reset \(thing) to default."
    }

    package var body: some View {
        let button = Button(action: action) {
            Image(systemName: "arrow.counterclockwise")
                .font(glyphFont)
                .foregroundStyle(hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary)
                .frame(width: width, height: height)
                .background {
                    if hover.isHovered {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(LuttyTheme.primary.opacity(0.08))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(hover.isHovered ? 1.0 : 0.85)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(resolvedLabel)
        .accessibilityHint(tooltipDetail)
        .optionTooltip(resolvedLabel, detail: tooltipDetail, action: shortcut)

        if let accessibilityIdentifier {
            button.accessibilityIdentifier(accessibilityIdentifier)
        } else {
            button
        }
    }

    package init(
        title: String,
        detail: String = "",
        target: String? = nil,
        undoable: Bool = false,
        shortcut: ShortcutAction? = nil,
        glyphFont: Font = LuttyTheme.captionFont.weight(.medium),
        width: CGFloat = 20,
        height: CGFloat = 20,
        accessibilityIdentifier: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.detail = detail
        self.target = target
        self.undoable = undoable
        self.shortcut = shortcut
        self.glyphFont = glyphFont
        self.width = width
        self.height = height
        self.accessibilityIdentifier = accessibilityIdentifier
        self.action = action
    }
}

extension View {
    /// Appends a reset (`↺`) button beside a slider control (`UXP-7`, `UX-203`, Plan 100).
    ///
    /// Renders `LuttyResetButton` only when modified; at default, reserves a quiet `17 × 19` clear spacer so
    /// sliders stay horizontally aligned without dimmed ghost glyphs. Pass `defaultLabel` (and `undoable: true`
    /// for edit sliders) so the tooltip names what the reset restores and its reversibility.
    package func sliderReset<Value: Equatable>(
        _ title: String,
        value: Binding<Value>,
        to defaultValue: Value,
        isAtDefault: Bool? = nil,
        defaultLabel: String? = nil,
        undoable: Bool = false,
        onReset: (() -> Void)? = nil
    ) -> some View {
        let atDefault = isAtDefault ?? (value.wrappedValue == defaultValue)
        let target = (defaultLabel?.isEmpty == false) ? defaultLabel : "default"
        return HStack(spacing: 4) {
            self
            if atDefault {
                Color.clear
                    .frame(width: 17, height: 19)
                    .accessibilityHidden(true)
            } else {
                LuttyResetButton(
                    title: title,
                    target: target,
                    undoable: undoable,
                    width: 17,
                    height: 19
                ) {
                    value.wrappedValue = defaultValue
                    onReset?()
                }
            }
        }
    }
}

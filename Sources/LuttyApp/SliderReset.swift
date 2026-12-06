import SwiftUI

extension View {
    /// Appends a reset (`↺`) button beside a slider control (`UXP-7`, `O-21`, `UX-203`).
    ///
    /// Always remains visible and dims at default with tooltip `"Nothing to reset"`. Pass `defaultLabel` (and
    /// `undoable: true` for edit sliders) so the tooltip names what the reset restores and its reversibility.
    func sliderReset<Value: Equatable>(
        _ title: String,
        value: Binding<Value>,
        to defaultValue: Value,
        isAtDefault: Bool? = nil,
        defaultLabel: String? = nil,
        undoable: Bool = false,
        onReset: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 4) {
            self
            SliderResetButton(
                title: title,
                isAtDefault: isAtDefault ?? (value.wrappedValue == defaultValue),
                defaultLabel: defaultLabel,
                undoable: undoable
            ) {
                value.wrappedValue = defaultValue
                onReset?()
            }
        }
    }
}

private struct SliderResetButton: View {
    let title: String
    let isAtDefault: Bool
    let defaultLabel: String?
    let undoable: Bool
    let action: () -> Void

    @StateObject private var hover = HoverState()
    @Environment(\.colorSchemeContrast) private var contrast

    @MainActor
    private final class HoverState: ObservableObject {
        @Published var isHovered = false
    }

    private var tooltipDetail: String {
        if isAtDefault { return "Nothing to reset" }
        let target = (defaultLabel?.isEmpty == false) ? defaultLabel! : "default"
        return undoable
            ? "Reset \(title) to \(target). ⌘Z restores it."
            : "Reset \(title) to \(target)."
    }

    var body: some View {
        let dimmedOpacity = contrast == .increased ? 0.45 : 0.28
        Button(action: action) {
            Image(systemName: "arrow.counterclockwise")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(!isAtDefault && hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary)
                .frame(width: 17, height: 19)
                .background {
                    if !isAtDefault && hover.isHovered {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(LuttyTheme.primary.opacity(0.08))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isAtDefault)
        .opacity(isAtDefault ? dimmedOpacity : 0.85)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel("Reset " + title)
        .accessibilityHint(tooltipDetail)
        .optionTooltip("Reset " + title, detail: tooltipDetail)
    }
}

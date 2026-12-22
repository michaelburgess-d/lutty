import SwiftUI

/// Visual footprint for `LargeIconButton`.
package enum LargeIconButtonSize: Sendable {
    /// Standard prominent tile (e.g. Export presets, Tutorials).
    case regular
    /// Compact tile (<= 80% footprint) for dense menus such as Text presets.
    case compact
}

/// Default SF Symbol icon rendered at the top of a `LargeIconButton`.
package struct LargeIconButtonSystemIcon: View {
    package let systemImage: String
    package let size: LargeIconButtonSize
    package let tint: Color

    package var body: some View {
        Image(systemName: systemImage)
            .font(size == .compact ? LuttyTheme.largeIconCompactFont : LuttyTheme.largeIconRegularFont)
            .foregroundStyle(tint)
            .frame(minHeight: size == .compact ? 20 : 26)
            .accessibilityHidden(true)
    }

    package init(
        systemImage: String,
        size: LargeIconButtonSize,
        tint: Color
    ) {
        self.systemImage = systemImage
        self.size = size
        self.tint = tint
    }
}

/// Universal tile button with a prominent top icon and multi-line title/subtitle that expand to fit without ellipsis.
package struct LargeIconButton<Icon: View>: View {
    package let title: String
    package var subtitle: String? = nil
    package var isSelected: Bool = false
    package var size: LargeIconButtonSize = .regular
    package var badge: String? = nil
    package var iconTint: Color? = nil
    package let action: () -> Void
    @ViewBuilder package let icon: () -> Icon

    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

    package init(
        title: String,
        subtitle: String? = nil,
        isSelected: Bool = false,
        size: LargeIconButtonSize = .regular,
        badge: String? = nil,
        iconTint: Color? = nil,
        action: @escaping () -> Void,
        @ViewBuilder icon: @escaping () -> Icon
    ) {
        self.title = title
        self.subtitle = subtitle
        self.isSelected = isSelected
        self.size = size
        self.badge = badge
        self.iconTint = iconTint
        self.action = action
        self.icon = icon
    }

    private var iconSpacing: CGFloat { size == .compact ? 3 : 6 }
    private var horizontalPadding: CGFloat { size == .compact ? 5 : 8 }
    private var verticalPadding: CGFloat { size == .compact ? 6 : 9 }
    private var minimumHeight: CGFloat { size == .compact ? 58 : 84 }

    private var titleFont: Font {
        size == .compact
            ? LuttyTheme.captionFont.weight(.semibold)
            : LuttyTheme.secondaryFont.weight(.semibold)
    }

    private var subtitleFont: Font {
        size == .compact
            ? LuttyTheme.microFont
            : LuttyTheme.captionFont
    }

    private var accessibilityValueText: String {
        [subtitle, badge]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    package var body: some View {
        Button(action: action) {
            VStack(spacing: iconSpacing) {
                icon()

                VStack(spacing: size == .compact ? 1 : 2) {
                    Text(title)
                        .font(titleFont)
                        .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.primary)
                        .lineLimit(nil)
                        // Never below 11 pt: the compact title already is 11.
                        .minimumScaleFactor(size == .compact ? 1 : 0.88)
                        .fixedSize(horizontal: false, vertical: true)

                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(subtitleFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .multilineTextAlignment(.center)

                if let badge, !badge.isEmpty {
                    Text(badge)
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(LuttyTheme.primary.opacity(0.08)))
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, minHeight: minimumHeight, maxHeight: .infinity)
            .background {
                ZStack {
                    if hover.isHovered && !isSelected && isEnabled {
                        RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                            .fill(LuttyTheme.primary.opacity(0.045))
                    }
                    LuttyTheme.optionSurface(selected: isSelected, cornerRadius: LuttyTheme.fieldCornerRadius)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
        .onHover { hover.isHovered = $0 }
        .luttyDisabledLook(enabled: isEnabled)
        .accessibilityLabel(title)
        .accessibilityValue(accessibilityValueText)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension LargeIconButton where Icon == LargeIconButtonSystemIcon {
    package init(
        title: String,
        subtitle: String? = nil,
        systemImage: String,
        isSelected: Bool = false,
        size: LargeIconButtonSize = .regular,
        badge: String? = nil,
        iconTint: Color? = nil,
        action: @escaping () -> Void
    ) {
        let resolvedTint = iconTint ?? (isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
        self.init(
            title: title,
            subtitle: subtitle,
            isSelected: isSelected,
            size: size,
            badge: badge,
            iconTint: iconTint,
            action: action
        ) {
            LargeIconButtonSystemIcon(systemImage: systemImage, size: size, tint: resolvedTint)
        }
    }
}

/// Column layout strategy for `LargeIconMenu`.
package enum LargeIconMenuLayout: Sendable {
    case fixed(Int)
    case adaptive(minimum: CGFloat)
}

/// Universal responsive grid container for `LargeIconButton` items with optional heading and uniform row heights.
package struct LargeIconMenu<Content: View>: View {
    package let title: String?
    package let layout: LargeIconMenuLayout
    package let spacing: CGFloat
    @ViewBuilder package let content: () -> Content

    package init(
        _ title: String? = nil,
        columns: Int = 2,
        spacing: CGFloat = 8,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.layout = .fixed(max(1, columns))
        self.spacing = spacing
        self.content = content
    }

    package init(
        _ title: String? = nil,
        minimumWidth: CGFloat,
        spacing: CGFloat = 8,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.layout = .adaptive(minimum: minimumWidth)
        self.spacing = spacing
        self.content = content
    }

    private var gridColumns: [GridItem] {
        switch layout {
        case .fixed(let count):
            Array(repeating: GridItem(.flexible(), spacing: spacing), count: count)
        case .adaptive(let minimum):
            [GridItem(.adaptive(minimum: minimum), spacing: spacing)]
        }
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let title, !title.isEmpty {
                Text(title)
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityAddTraits(.isHeader)
            }
            LazyVGrid(columns: gridColumns, spacing: spacing) {
                content()
            }
        }
    }
}

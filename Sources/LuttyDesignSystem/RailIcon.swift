import SwiftUI

/// One rail button's glyph, permanent short caption, and hit area (`IDEAS #2`, `UX-133`): each tab carries its own
/// artwork palette tint (`tint`), muted at rest and full vibrancy when selected or hovered, while keeping contrast
/// and `Differentiate Without Color` cues crisp.
package struct RailIcon: View {
    package static let glyphSize: CGFloat = 16
    package static let compactGlyphSize: CGFloat = 12
    package static let size = CGSize(width: 34, height: 28)
    package static let compactSize = CGSize(width: 18, height: 24)
    package static let cornerRadius: CGFloat = LuttyTheme.fieldCornerRadius

    package let symbol: String
    package var selected = false
    package var hovered = false
    package var dimmed = false
    package var compact = false
    /// Edited marker (`UX-004`, `UXP-3`): one dot in the top-trailing corner while this tab owns
    /// non-default committed edits on the current file (`Workspace.railPageEdited(_:)`). Drawn as
    /// an overlay inside the existing frame, so the rail's layout, hit area and identifiers are
    /// unchanged whether the dot is lit or not.
    package var edited = false
    /// Per-tab artwork palette accent (`IDEAS #2`). Nil falls back to `LuttyTheme.accent` / neutral secondary.
    package var tint: Color? = nil
    /// Short tab caption drawn permanently beneath the icon inside `LuttyTheme.railWidth`. Nil keeps icon-only frame.
    package var label: String? = nil

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    package var body: some View {
        let frame = compact ? Self.compactSize : Self.size
        let emphasise = differentiateWithoutColor || contrast == .increased
        let accent = tint ?? LuttyTheme.accent
        let glyphColor: Color = if selected || hovered {
            accent
        } else {
            emphasise ? LuttyTheme.primary.opacity(0.85) : LuttyTheme.secondary
        }
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius)
        let glyph = Image(systemName: symbol)
            .font(.system(size: compact ? Self.compactGlyphSize : Self.glyphSize, weight: selected ? .semibold : .medium))
            .foregroundStyle(glyphColor)
            .opacity(dimmed ? LuttyTheme.disabledOpacity : 1)
            .frame(width: frame.width, height: frame.height)
            .background {
                if selected {
                    ZStack {
                        shape.fill(accent.opacity(emphasise ? 0.22 : 0.16))
                        shape.strokeBorder(emphasise ? LuttyTheme.primary : accent.opacity(0.45),
                                           lineWidth: emphasise ? 1.75 : 1)
                    }
                } else if hovered {
                    ZStack {
                        shape.fill(accent.opacity(0.10))
                        shape.strokeBorder(emphasise ? LuttyTheme.primary.opacity(0.7) : accent.opacity(0.24),
                                           lineWidth: 1)
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                if edited {
                    Circle()
                        .fill(accent)
                        .frame(width: 5, height: 5)
                        .padding(4)
                        // The rail button owns the spoken name and trait; the dot alone is decorative here.
                        .accessibilityHidden(true)
                }
            }
        if let label, !label.isEmpty {
            let labelColor: Color = if selected {
                emphasise ? LuttyTheme.primary : accent
            } else if hovered {
                LuttyTheme.primary
            } else {
                LuttyTheme.secondary
            }
            VStack(spacing: 2) {
                glyph
                Text(label)
                    .font(LuttyTheme.captionFont.weight(selected ? .semibold : .medium))
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.horizontal, 2)
                    .frame(maxWidth: LuttyTheme.railWidth)
                    // The outer rail button owns the spoken name; keep the caption visual-only.
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        } else {
            glyph
                .contentShape(Rectangle())
        }
    }

    package init(
        symbol: String,
        selected: Bool = false,
        hovered: Bool = false,
        dimmed: Bool = false,
        compact: Bool = false,
        edited: Bool = false,
        tint: Color? = nil,
        label: String? = nil
    ) {
        self.symbol = symbol
        self.selected = selected
        self.hovered = hovered
        self.dimmed = dimmed
        self.compact = compact
        self.edited = edited
        self.tint = tint
        self.label = label
    }
}

import SwiftUI

/// One rail button's glyph, permanent short caption, and hit area (`IDEAS #2`, `UX-133`): each tab carries its own
/// artwork palette tint (`tint`), muted at rest and full vibrancy when selected or hovered, while keeping contrast
/// and `Differentiate Without Color` cues crisp.
struct RailIcon: View {
    static let glyphSize: CGFloat = 16
    static let compactGlyphSize: CGFloat = 12
    static let size = CGSize(width: 34, height: 28)
    static let compactSize = CGSize(width: 18, height: 24)
    /// 8 pt at the old 36-point width, kept in proportion.
    static let cornerRadius: CGFloat = 7

    let symbol: String
    var selected = false
    var hovered = false
    var dimmed = false
    var compact = false
    /// Edited marker (`UX-004`, `UXP-3`): one dot in the top-trailing corner while this tab owns
    /// non-default committed edits on the current file (`Workspace.railPageEdited(_:)`). Drawn as
    /// an overlay inside the existing frame, so the rail's layout, hit area and identifiers are
    /// unchanged whether the dot is lit or not.
    var edited = false
    /// Per-tab artwork palette accent (`IDEAS #2`). Nil falls back to `LuttyTheme.accent` / neutral secondary.
    var tint: Color? = nil
    /// Short tab caption drawn permanently beneath the icon inside `LuttyTheme.railWidth`. Nil keeps icon-only frame.
    var label: String? = nil

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let frame = compact ? Self.compactSize : Self.size
        let emphasise = differentiateWithoutColor || contrast == .increased
        let accent = tint ?? LuttyTheme.accent
        let glyphColor: Color = if selected || hovered {
            accent
        } else if tint != nil {
            accent.opacity(emphasise ? 0.92 : 0.72)
        } else {
            LuttyTheme.secondary
        }
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius)
        let glyph = Image(systemName: symbol)
            .font(.system(size: compact ? Self.compactGlyphSize : Self.glyphSize, weight: selected ? .semibold : .medium))
            .foregroundStyle(glyphColor)
            .opacity(dimmed ? 0.42 : 1)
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
}

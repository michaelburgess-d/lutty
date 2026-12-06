import SwiftUI

/// One rail button's glyph and hit area: the tabs, Background Jobs, Edit History, Reset Edits and the compact
/// Undo and Redo arrows. Plan 57 shrank every rail icon together, Help and Export included, so the rail stays
/// consistent: the glyph by 2 pt (18 to 16, compact 14 to 12) and the button to about 85% (36 × 35 to 31 × 30,
/// compact 21 × 28 to 18 × 24), with the selected background's corner radius scaled the same way.
struct RailIcon: View {
    static let glyphSize: CGFloat = 16
    static let compactGlyphSize: CGFloat = 12
    static let size = CGSize(width: 31, height: 30)
    static let compactSize = CGSize(width: 18, height: 24)
    /// 8 pt at the old 36-point width, kept in proportion.
    static let cornerRadius: CGFloat = 7

    let symbol: String
    var selected = false
    var dimmed = false
    var compact = false
    /// Edited marker (`UX-004`, `UXP-3`): one dot in the top-trailing corner while this tab owns
    /// non-default committed edits on the current file (`Workspace.railPageEdited(_:)`). Drawn as
    /// an overlay inside the existing frame, so the rail's layout, hit area and identifiers are
    /// unchanged whether the dot is lit or not.
    var edited = false
    /// Optional short caption drawn beneath the icon inside `LuttyTheme.railWidth` (`UX-017`: shown for the
    /// selected tab in the resting rail). Nil keeps the exact icon-only frame.
    var label: String? = nil

    var body: some View {
        let frame = compact ? Self.compactSize : Self.size
        let glyph = Image(systemName: symbol)
            .font(.system(size: compact ? Self.compactGlyphSize : Self.glyphSize, weight: .medium))
            .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
            .opacity(dimmed ? 0.42 : 1)
            .frame(width: frame.width, height: frame.height)
            .background(selected ? LuttyTheme.accent.opacity(0.15) : .clear,
                        in: RoundedRectangle(cornerRadius: Self.cornerRadius))
            .overlay(alignment: .topTrailing) {
                if edited {
                    Circle()
                        .fill(LuttyTheme.accent)
                        .frame(width: 5, height: 5)
                        .padding(4)
                        // The rail button owns the spoken name and trait; the dot alone is decorative here.
                        .accessibilityHidden(true)
                }
            }
        if let label, !label.isEmpty {
            VStack(spacing: 2) {
                glyph
                Text(label)
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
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

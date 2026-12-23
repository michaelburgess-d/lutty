import AppKit
import SwiftUI

/// One key, or a few pressed together, drawn as a key cap. For the shortcut guide's badges and rows.
package struct LuttyKeyCap: View {
    package let text: String
    /// The key does nothing now.
    package var dimmed = false

    package init(_ text: String, dimmed: Bool = false) {
        self.text = text
        self.dimmed = dimmed
    }

    private nonisolated static let height: CGFloat = 18
    private nonisolated static let fontSize: CGFloat = 11

    /// Known before it is drawn, so badges can be placed without laying them out first.
    package static func size(_ text: String) -> CGSize {
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        return CGSize(width: max(height, ceil(width) + 9), height: height)
    }

    package var body: some View {
        let size = Self.size(text)
        Text(text)
            .font(.system(size: Self.fontSize, weight: .semibold))
            // Dimmed text is still read, so it keeps its contrast and loses the bright edge instead.
            .foregroundStyle(dimmed ? LuttyTheme.muted : LuttyTheme.primary)
            .lineLimit(1)
            .fixedSize()
            .frame(width: size.width, height: size.height)
            .background {
                let shape = RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                shape.fill(dimmed ? LuttyTheme.surface : LuttyTheme.popoverSurface)
                    .overlay(shape.strokeBorder(dimmed ? LuttyTheme.divider : LuttyTheme.accent.opacity(0.75)))
            }
            .accessibilityHidden(true)
    }
}

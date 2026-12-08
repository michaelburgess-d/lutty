import SwiftUI

/// Universal wrapping horizontal flow layout used instead of hidden horizontal `ScrollView` icon/chip trays.
/// Every item stays visible within its parent's fixed width, wrapping cleanly onto subsequent rows as needed.
package struct LuttyFlowLayout: Layout {
    package var spacing: CGFloat = 6
    package var rowSpacing: CGFloat = 6
    package var alignment: HorizontalAlignment = .leading

    package init(spacing: CGFloat = 6, rowSpacing: CGFloat = 6, alignment: HorizontalAlignment = .leading) {
        self.spacing = spacing
        self.rowSpacing = rowSpacing
        self.alignment = alignment
    }

    package func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
            if x > 0 && x + size.width > maxWidth + 0.5 {
                x = 0
                y += rowHeight + rowSpacing
                rowHeight = 0
            }
            x += size.width + spacing
            usedWidth = max(usedWidth, min(maxWidth, x - spacing))
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? usedWidth, height: y + rowHeight)
    }

    package func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        struct RowItem {
            let subview: LayoutSubview
            let size: CGSize
        }
        struct Row {
            var items: [RowItem] = []
            var width: CGFloat = 0
            var height: CGFloat = 0
        }

        var rows: [Row] = []
        var current = Row()

        for subview in subviews {
            let measured = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            let size = CGSize(width: min(measured.width, bounds.width), height: measured.height)
            let nextWidth = current.items.isEmpty ? size.width : current.width + spacing + size.width
            if !current.items.isEmpty && nextWidth > bounds.width + 0.5 {
                rows.append(current)
                current = Row(items: [RowItem(subview: subview, size: size)], width: size.width, height: size.height)
            } else {
                current.items.append(RowItem(subview: subview, size: size))
                current.width = nextWidth
                current.height = max(current.height, size.height)
            }
        }
        if !current.items.isEmpty {
            rows.append(current)
        }

        var y = bounds.minY
        for row in rows {
            let startX: CGFloat = switch alignment {
            case .center:
                bounds.minX + max(0, (bounds.width - row.width) / 2)
            case .trailing:
                bounds.maxX - row.width
            default:
                bounds.minX
            }
            var x = startX
            for item in row.items {
                item.subview.place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: item.size.width, height: item.size.height)
                )
                x += item.size.width + spacing
            }
            y += row.height + rowSpacing
        }
    }
}

import SwiftUI

struct RailIcon: View {
    let symbol: String
    var selected = false
    var dimmed = false
    var compact = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: compact ? 14 : 18, weight: .medium))
            .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
            .opacity(dimmed ? 0.42 : 1)
            .frame(width: compact ? 21 : 36, height: compact ? 28 : 35)
            .background(selected ? LuttyTheme.accent.opacity(0.15) : .clear,
                        in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
    }
}

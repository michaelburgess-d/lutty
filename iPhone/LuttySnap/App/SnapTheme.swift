import SwiftUI

/// Lutty's Neon colours, from Docs/DESIGN-GUIDE.md.
enum SnapTheme {
    static let canvas = Color(hex: 0x050507)
    static let panel = Color(hex: 0x0F1014)
    static let surface = Color(hex: 0x171920)
    static let elevated = Color(hex: 0x20232C)
    static let primary = Color(hex: 0xF0F1F3)
    static let secondary = Color(hex: 0xA9AFBC)
    static let accent = Color(hex: 0x38C7FF)
    static let accentInk = Color(hex: 0x04131E)
}

private extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

/// A round icon button, large enough for a thumb.
struct SnapIconButton: View {
    var title: String
    var icon: String
    var isOn = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(isOn ? SnapTheme.accentInk : SnapTheme.primary)
                .frame(width: 44, height: 44)
                .background(isOn ? SnapTheme.accent : SnapTheme.surface, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

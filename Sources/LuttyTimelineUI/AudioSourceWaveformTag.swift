import LuttyDesignSystem
import SwiftUI

/// Subtle caption tag explaining that the tray waveform shows the original source recording (`UX-076`).
package struct AudioSourceWaveformTag: View {
    package init() {}

    package var body: some View {
        Text("Source")
            .font(LuttyTheme.captionFont)
            .foregroundStyle(LuttyTheme.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(LuttyTheme.canvas.opacity(0.75), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
            .accessibilityLabel("Source waveform")
            .optionTooltip("Source Waveform", detail: "Shows the original recording, before Shot Volume, Gain, Normalise and Cleanup.")
    }
}

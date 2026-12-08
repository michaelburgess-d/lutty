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
            .help("Source waveform: the original recording, before Gain, Normalise and Cleanup.")
            .accessibilityLabel("Source waveform")
            .accessibilityHint("Shows the original recording, before Gain, Normalise and Cleanup.")
    }
}

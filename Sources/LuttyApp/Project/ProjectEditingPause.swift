import LuttyDesignSystem
import SwiftUI

/// Covers the workspace while the files behind it are swapped for the saved copy's, and says why. An edit made in that
/// moment would belong to neither project. `Workspace.handleKey` holds back keys for the same time.
struct ProjectEditingPause: View {
    let reason: String

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture {}
            .overlay(alignment: .bottom) {
                LuttyBanner(
                    message: reason,
                    dismissal: .whileTrue("Clears when the project is ready.")
                )
                .frame(maxWidth: 520)
                .padding(24)
            }
            .accessibilityAddTraits(.isModal)
    }
}

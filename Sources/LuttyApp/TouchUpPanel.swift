import LuttyCore
import SwiftUI

/// Inspector panel for `Styles › TouchUp` (`Page.touchUp`): hosts `RetouchControls`, `DepthEffectsControls`,
/// and an explicit cloud-badged handoff card into `Cloud AI` (`Cloud Edit`) when permitted by `ProjectTabPolicy`.
struct TouchUpPanel: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        // section-inventory: header
        EditingScopeLine(workspace: workspace)
        RetouchControls(workspace: workspace)
        DepthEffectsControls(workspace: workspace)
        if workspace.activeTabPolicy.isVisible(.generation) && workspace.selection != nil {
            TouchUpCloudEditCard(workspace: workspace)
        }
    }
}

/// The way from TouchUp to paid edits in the Cloud AI tab.
@MainActor
private struct TouchUpCloudEditCard: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        LuttyDisclosure("Cloud AI", id: "picture.useAI", systemImage: "cloud") {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                Text("Remove or replace things with AI. The current photo or frame is sent to OpenRouter after you approve the cost.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("OpenRouter · Paid")
                    .font(LuttyTheme.microFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).fill(LuttyTheme.elevated)
                    }
                Button {
                    workspace.openCloudEdit()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "cloud")
                            .accessibilityHidden(true)
                        Text("Open in Cloud AI →")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(LuttyButtonStyle())
                .disabled(workspace.cropEditing)
                .accessibilityLabel("Open in Cloud AI")
                .accessibilityIdentifier("lutty.touchup.cloudEdit")
                .optionTooltip(
                    "Open in Cloud AI",
                    detail: workspace.cropEditing
                        ? "Finish or cancel Crop before opening Cloud AI."
                        : "Switch to the Cloud AI tab with the current photo or frame. Nothing uploads until you approve a cost quote."
                )
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Cloud AI, OpenRouter, paid")
            .accessibilityIdentifier("lutty.touchup.cloudEditCard")
        }
    }
}

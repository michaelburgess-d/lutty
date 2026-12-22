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

/// Calm, explicitly cloud-badged collapsible section from local `Styles › TouchUp` to paid OpenRouter `Cloud Edit` (Plan 116, Plan 131).
@MainActor
private struct TouchUpCloudEditCard: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        LuttyDisclosure("Use AI", id: "picture.useAI", systemImage: "sparkles", detail: "Cloud Edit") {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                HStack(spacing: 6) {
                    Image(systemName: "cloud")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.railAccent(for: .generation))
                        .accessibilityHidden(true)
                    Text("Cloud Edit")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                    Spacer(minLength: 4)
                    Text("OpenRouter · Paid")
                        .font(LuttyTheme.microFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.railAccent(for: .generation))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background {
                            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                .fill(LuttyTheme.railAccent(for: .generation).opacity(0.14))
                        }
                }
                Text("Remove or replace things with AI. The current photo or frame is sent to OpenRouter after you approve the cost.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
                        ? "Finish or cancel Crop before opening Cloud Edit."
                        : "Switch to the Cloud AI tab in Cloud Edit mode with the current photo or frame. Nothing uploads until you approve a cost quote."
                )
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Cloud Edit, OpenRouter paid")
            .accessibilityIdentifier("lutty.touchup.cloudEditCard")
        }
    }
}

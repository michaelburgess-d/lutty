import LuttyComposite
import LuttyCore
import SwiftUI

/// Trailing top-strip controls for Composite draft improvement status, Compare Original, and Review Changes
/// (Plan 178 item 2). Uses quiet tonal surfaces so Export remains the single solid primary CTA.
@MainActor
struct CompositeDraftToolbarControls: View {
    @ObservedObject var composite: CompositeWorkspace
    @StateObject private var showingChanges = ValueBox(false)

    var body: some View {
        let changes = composite.draftChanges
        if composite.isImprovingDraft {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Improving draft…")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .fixedSize()
                Button("Cancel") {
                    composite.cancelDraftImprovement(notifyUser: true)
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityIdentifier("lutty.composite.draft.cancelAnalysis")
                .optionTooltip(
                    "Cancel Draft Improvement",
                    detail: "Stops background analysis. The recording stays playable as recorded."
                )
            }
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.composite.draft.improvingStatus")
        } else if !changes.isEmpty || composite.isComparingOriginal {
            HStack(spacing: 4) {
                PreviewTopStripButton(
                    "Compare Original",
                    systemImage: "arrow.left.arrow.right",
                    isSelected: composite.isComparingOriginal,
                    accessibilityLabel: composite.isComparingOriginal ? "Stop Comparing Original" : "Compare Original"
                ) {
                    composite.toggleCompareOriginal()
                }
                .fixedSize()
                .accessibilityIdentifier("lutty.composite.draft.compareOriginal")
                .optionTooltip(
                    "Compare Original",
                    detail: "Preview and listen without the draft improvements. Never saved and never exported."
                )

                if !changes.isEmpty {
                    PreviewTopStripButton(
                        "Review Changes (\(changes.count))",
                        systemImage: "checklist",
                        isSelected: showingChanges.value,
                        accessibilityLabel: "Review Changes, \(changes.count) active"
                    ) {
                        showingChanges.value.toggle()
                    }
                    .fixedSize()
                    .accessibilityIdentifier("lutty.composite.draft.reviewChanges")
                    .optionTooltip(
                        "Review Changes",
                        detail: "See what was improved in this draft and turn off any change you don’t want."
                    )
                    .popover(isPresented: $showingChanges.value, arrowEdge: .bottom) {
                        CompositeDraftChangesPopover(
                            composite: composite,
                            changes: changes,
                            onClose: { showingChanges.value = false }
                        )
                    }
                }
            }
        }
    }
}

/// Short plain list of active draft improvements, each able to be turned off independently.
@MainActor
private struct CompositeDraftChangesPopover: View {
    @ObservedObject var composite: CompositeWorkspace
    let changes: [CompositeDraftChange]
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Draft Changes")
                        .font(LuttyTheme.sectionFont)
                        .foregroundStyle(LuttyTheme.primary)
                    Text("Originals are never modified. Turn off any change below.")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
                Spacer(minLength: 0)
                LuttyCloseButton(
                    label: "Close Draft Changes",
                    detail: "Close the list of draft changes.",
                    action: onClose
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(changes) { change in
                    changeRow(change)
                }
            }

            HStack(spacing: 8) {
                Button(composite.isComparingOriginal ? "Back to Draft" : "Compare Original") {
                    composite.toggleCompareOriginal()
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityIdentifier("lutty.composite.draft.popover.compareOriginal")
                .optionTooltip(
                    "Compare Original",
                    detail: "Temporarily watch and hear the project without these improvements."
                )

                Spacer(minLength: 0)

                Button("Revert All") {
                    composite.revertAllDraftImprovements()
                    onClose()
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityIdentifier("lutty.composite.draft.popover.revertAll")
                .optionTooltip(
                    "Revert All Draft Changes",
                    detail: "Turns off every draft improvement in one undoable step."
                )
            }
            .padding(.top, 2)
        }
        .padding(14)
        .frame(width: 340)
        .background(LuttyTheme.panel)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.composite.draft.changesPopover")
    }

    private func changeRow(_ change: CompositeDraftChange) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: Self.symbol(for: change.kind))
                .font(LuttyTheme.iconSmallFont)
                .foregroundStyle(LuttyTheme.accent)
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(change.title)
                    .font(LuttyTheme.bodyFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.primary)
                Text(change.detail)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            Button("Turn Off") {
                composite.turnOffDraftChange(change)
                if !composite.hasDraftChanges {
                    onClose()
                }
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .accessibilityLabel("Turn off \(change.title)")
            .accessibilityIdentifier("lutty.composite.draft.turnOff.\(change.kind.rawValue)")
            .optionTooltip(
                "Turn Off \(change.title)",
                detail: "Reverts only this improvement as a normal undoable edit."
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
    }

    private static func symbol(for kind: CompositeDraftChange.Kind) -> String {
        switch kind {
        case .speechCleanup: "waveform"
        case .trimLeadingSilence, .trimTrailingSilence: "scissors"
        case .frameSharedContent: "viewfinder"
        case .hideIgnoredRegions: "eye.slash"
        case .layout: "rectangle.3.group"
        case .openingTitleCard: "textformat"
        }
    }
}

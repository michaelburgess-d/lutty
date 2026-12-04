import LuttyCore
import SwiftUI

/// Saved workflows. The work surface lists them beside the chosen workflow's steps; the inspector uses it in Batch
/// or on the Unify reel, opens it in Repeat for editing, and explains why an action is unavailable.
struct WorkflowsPanel: View {
    let workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace
    let paneWidth: CGFloat
    @StateObject private var selection = Selection()

    @MainActor private final class Selection: ObservableObject {
        @Published var id: UUID?
    }

    /// Below this width the list sits above the step preview instead of beside it.
    private static let sideBySideWidth: CGFloat = 620

    private var selectedWorkflow: AutomationWorkflow? {
        automation.saved.first { $0.id == selection.id } ?? automation.saved.first
    }

    var body: some View {
        LuttyWorkspaceSplit(width: paneWidth, page: .workflows, inspectorTitle: "Details") {
            browser
        } inspector: {
            if let selectedWorkflow {
                workflowDetails(selectedWorkflow)
            } else if automation.loaded {
                Text("Record a workflow in Repeat and save it. It then appears here, ready to use in Batch or on the Unify reel.")
                    .font(LuttyTheme.bodyFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(LuttyTheme.primary)
    }

    // MARK: Work surface

    private var browser: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Workflows").font(LuttyTheme.titleFont).accessibilityAddTraits(.isHeader)
                .padding([.horizontal, .top], 22)
                .padding(.bottom, 14)
            if !automation.loaded {
                ProgressView("Loading workflows…").controlSize(.small)
                    .padding(.horizontal, 22)
                Spacer(minLength: 0)
            } else if let selectedWorkflow {
                GeometryReader { geometry in
                    if geometry.size.width >= Self.sideBySideWidth {
                        HStack(alignment: .top, spacing: 0) {
                            list(selected: selectedWorkflow)
                                .frame(width: min(340, geometry.size.width * 0.42))
                            Rectangle().fill(LuttyTheme.divider).frame(width: 1).accessibilityHidden(true)
                            stepPreview(selectedWorkflow)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        VStack(spacing: 0) {
                            list(selected: selectedWorkflow)
                                .frame(height: max(120, geometry.size.height * 0.4))
                            Rectangle().fill(LuttyTheme.divider).frame(height: 1).accessibilityHidden(true)
                            stepPreview(selectedWorkflow)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            } else {
                emptyLibrary
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var emptyLibrary: some View {
        VStack(spacing: 14) {
            Image(systemName: Page.automation.icon).font(.system(size: 34)).accessibilityHidden(true)
            Text(automation.message ?? "No saved workflows yet. Record edits on one file in Repeat, save them as a workflow, then use it here on many files in Batch.")
                .foregroundStyle(LuttyTheme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440)
            LuttyIconButton(title: "Open Repeat", systemImage: Page.automation.icon,
                            detail: "Record a new workflow.", showsTitle: true) {
                workspace.page = .automation
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.workflows.empty")
    }

    private func list(selected: AutomationWorkflow) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(automation.saved) { workflow in
                    workflowRow(workflow, selected: workflow.id == selected.id)
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 22)
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Saved workflows")
        .accessibilityIdentifier("lutty.workflows.list")
    }

    private func workflowRow(_ workflow: AutomationWorkflow, selected: Bool) -> some View {
        Button {
            selection.id = workflow.id
        } label: {
            HStack(spacing: 12) {
                Image(systemName: Page.automation.icon)
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(workflow.name)
                        .font(LuttyTheme.bodyFont.weight(.semibold))
                        .lineLimit(2)
                    Text(([stepCount(workflow)] + tags(workflow)).joined(separator: " · "))
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(LuttyTheme.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { LuttyTheme.optionSurface(selected: selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(([stepCount(workflow)] + tags(workflow)).joined(separator: ", "))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Where a workflow is in use: Batch's chosen workflow, or the draft open in Repeat.
    private func tags(_ workflow: AutomationWorkflow) -> [String] {
        var tags: [String] = []
        if automation.batchWorkflowID == workflow.id { tags.append("Batch") }
        if automation.draft.id == workflow.id { tags.append(automation.unsaved ? "Edited in Repeat" : "Open in Repeat") }
        return tags
    }

    private func stepPreview(_ workflow: AutomationWorkflow) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(workflow.name).font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
                    Text(stepCount(workflow))
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
                if workflow.stepCount == 0 {
                    Text("This workflow has no steps.")
                        .foregroundStyle(LuttyTheme.secondary)
                }
                if !workflow.steps.isEmpty {
                    sectionHeading("Each file")
                    ForEach(Array(workflow.steps.enumerated()), id: \.element.id) { index, step in
                        stepRow(index: index, title: step.title) {
                            if step.requiresVideo {
                                Image(systemName: "film")
                                    .accessibilityLabel("Requires video")
                                    .optionTooltip("Requires Video", detail: "This step applies to video assets.")
                            }
                        }
                    }
                }
                if workflow.hasUnifySteps {
                    sectionHeading("Unify reel")
                    ForEach(Array(workflow.unify.enumerated()), id: \.element.id) { index, step in
                        stepRow(index: index, title: step.title) {
                            if step.namesFiles {
                                Image(systemName: "photo.on.rectangle")
                                    .accessibilityLabel("Uses recorded media")
                                    .optionTooltip("Uses Recorded Media", detail: "This step sets the reel to the files it recorded.")
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.bottom, 22)
        }
        .scrollBounceBehavior(.basedOnSize)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Steps")
        .accessibilityIdentifier("lutty.workflows.steps")
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title)
            .font(LuttyTheme.secondaryFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func stepRow<Accessory: View>(index: Int, title: String,
                                          @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(index + 1).")
                .monospacedDigit()
                .foregroundStyle(LuttyTheme.secondary)
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
            accessory()
        }
        .font(LuttyTheme.bodyFont)
        .padding(10)
        .background { LuttyTheme.optionSurface(selected: false) }
    }

    // MARK: Inspector

    private func workflowDetails(_ workflow: AutomationWorkflow) -> some View {
        let videoSteps = workflow.steps.filter(\.requiresVideo).count
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(workflow.name).font(LuttyTheme.sectionFont)
                Text(stepCount(workflow))
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Steps for each file", value: workflow.steps.count.formatted())
                if videoSteps > 0 {
                    LabeledContent("Video only", value: videoSteps.formatted())
                }
                LabeledContent("Unify reel steps", value: workflow.unify.count.formatted())
                LabeledContent("Batch", value: automation.batchWorkflowID == workflow.id ? "In use" : "Not in use")
            }
            .font(LuttyTheme.secondaryFont)
            if automation.running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("A workflow is running.").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                }
            }
            Divider()
            batchActions(workflow)
            if workflow.hasUnifySteps {
                Divider()
                unifyActions(workflow)
            }
            Divider()
            editAction(workflow)
        }
    }

    private func stepCount(_ workflow: AutomationWorkflow) -> String {
        "\(workflow.stepCount) \(workflow.stepCount == 1 ? "step" : "steps")"
    }

    @ViewBuilder
    private func batchActions(_ workflow: AutomationWorkflow) -> some View {
        Text("Batch").font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
        if workflow.steps.isEmpty {
            note("Batch applies a workflow’s steps to each file. This workflow only changes the Unify reel.")
        } else {
            let inUse = automation.batchWorkflowID == workflow.id
            note(inUse ? "Batch applies this workflow to each file it exports."
                 : "Apply these steps to each file in the Batch when it exports.")
            HStack(spacing: 8) {
                LuttyIconButton(title: inUse ? "Open Batch" : "Use in Batch", systemImage: Page.batch.icon,
                                detail: "Choose this workflow in Batch, then pick the files to apply it to.",
                                showsTitle: true) {
                    automation.batchWorkflowID = workflow.id
                    workspace.page = .batch
                }
                .disabled(automation.running && !inUse)
                if inUse {
                    LuttyIconButton(title: "Stop Using in Batch", systemImage: "xmark",
                                    detail: "Batch exports with its own settings instead.") {
                        automation.batchWorkflowID = nil
                    }
                    .disabled(automation.running)
                }
            }
        }
    }

    @ViewBuilder
    private func unifyActions(_ workflow: AutomationWorkflow) -> some View {
        Text("Unify").font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
        note("Apply this workflow to the Unify reel. Undo on the Unify tab reverses it.")
        LuttyIconButton(title: "Apply to Unify", systemImage: Page.unify.icon,
                        detail: "Apply this workflow to the Unify reel. Undo on the Unify tab reverses it.",
                        showsTitle: true) {
            workspace.page = .unify
            workspace.runUnifyAutomation(workflow, purpose: .apply)
        }
        .disabled(!automation.canEdit || automation.running)
        if let reason = busyReason {
            note(reason)
        }
    }

    @ViewBuilder
    private func editAction(_ workflow: AutomationWorkflow) -> some View {
        let reason = openReason(workflow)
        Text("Edit").font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
        LuttyIconButton(title: "Edit Workflow", systemImage: "square.and.pencil",
                        detail: reason ?? "Open this workflow in Repeat to rename it, record more steps or change them.",
                        showsTitle: true) {
            if automation.draft.id != workflow.id { automation.select(workflow.id) }
            workspace.page = .automation
        }
        .disabled(reason != nil)
        if let reason {
            note(reason)
        }
    }

    /// Why the shared workflow controls are unavailable, or nil when they are free.
    private var busyReason: String? {
        if automation.running { return "Wait for the running workflow to finish." }
        if automation.recordingAsset != nil || automation.recordingUnify { return "Pause recording in Repeat first." }
        if !automation.canEdit { return "Wait for Repeat to finish saving or processing steps." }
        return nil
    }

    /// Why this workflow cannot open in Repeat, or nil when it can.
    private func openReason(_ workflow: AutomationWorkflow) -> String? {
        if let busy = busyReason { return busy }
        if automation.unsaved && automation.draft.id != workflow.id {
            return "Save or revert the draft in Repeat before opening another workflow."
        }
        return nil
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

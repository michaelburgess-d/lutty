import LuttyCore
import SwiftUI

struct WorkflowsPanel: View {
    let workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace
    let paneWidth: CGFloat
    @StateObject private var selection = Selection()

    @MainActor private final class Selection: ObservableObject {
        @Published var id: UUID?
    }

    private var selectedWorkflow: AutomationWorkflow? {
        automation.saved.first { $0.id == selection.id } ?? automation.saved.first
    }

    var body: some View {
        LuttyWorkspaceSplit(width: paneWidth, page: .workflows, inspectorTitle: "Details") {
            LuttyWorkspacePage(title: "Workflows") {
                if !automation.loaded {
                    ProgressView("Loading workflows…").controlSize(.small)
                } else if let selectedWorkflow {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(automation.saved) { workflow in
                            workflowRow(workflow, selected: workflow.id == selectedWorkflow.id)
                        }
                    }
                } else {
                    Text(automation.message ?? "No saved workflows yet.")
                        .font(LuttyTheme.bodyFont)
                        .foregroundStyle(LuttyTheme.secondary)
                    LuttyIconButton(title: "Open Automation", systemImage: "flowchart", showsTitle: true) {
                        workspace.page = .automation
                    }
                }
            }
        } inspector: {
            if let selectedWorkflow {
                workflowDetails(selectedWorkflow)
            }
        }
    }

    private func workflowRow(_ workflow: AutomationWorkflow, selected: Bool) -> some View {
        Button {
            selection.id = workflow.id
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "flowchart")
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                    .accessibilityHidden(true)
                Text(workflow.name)
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .lineLimit(2)
                Spacer(minLength: 8)
                Text(stepCount(workflow))
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize()
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(LuttyTheme.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { LuttyTheme.optionSurface(selected: selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func workflowDetails(_ workflow: AutomationWorkflow) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(workflow.name).font(LuttyTheme.sectionFont)
                Text(stepCount(workflow))
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
            workflowActions(workflow)
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(Array(workflow.steps.enumerated()), id: \.element.id) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(index + 1).")
                            .monospacedDigit()
                            .foregroundStyle(LuttyTheme.secondary)
                        Text(step.title)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if step.requiresVideo {
                            Image(systemName: "film")
                                .accessibilityLabel("Requires video")
                                .optionTooltip("Requires Video", detail: "This step applies to video assets.")
                        }
                    }
                    .font(LuttyTheme.bodyFont)
                }
                if workflow.hasUnifySteps {
                    Text("Unify").font(LuttyTheme.secondaryFont.weight(.semibold)).foregroundStyle(LuttyTheme.secondary)
                    ForEach(Array(workflow.unify.enumerated()), id: \.element.id) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(index + 1).")
                                .monospacedDigit()
                                .foregroundStyle(LuttyTheme.secondary)
                            Text(step.title)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if step.namesFiles {
                                Image(systemName: "photo.on.rectangle")
                                    .accessibilityLabel("Uses recorded media")
                                    .optionTooltip("Uses Recorded Media", detail: "This step sets the reel to the files it recorded.")
                            }
                        }
                        .font(LuttyTheme.bodyFont)
                    }
                }
            }
        }
    }

    private func stepCount(_ workflow: AutomationWorkflow) -> String {
        "\(workflow.stepCount) \(workflow.stepCount == 1 ? "step" : "steps")"
    }

    private func workflowActions(_ workflow: AutomationWorkflow) -> some View {
        let canOpen = automation.canEdit && !automation.running &&
            (!automation.unsaved || automation.draft.id == workflow.id)
        return HStack(spacing: 8) {
            LuttyIconButton(title: "Edit Workflow", systemImage: "square.and.pencil",
                            detail: canOpen ? "Open this workflow in Automation."
                                : "Finish the active workflow or save your current draft before opening another.",
                            showsTitle: true) {
                if automation.draft.id != workflow.id { automation.select(workflow.id) }
                workspace.page = .automation
            }
            .disabled(!canOpen)
            if !workflow.steps.isEmpty {
                LuttyIconButton(title: "Use in Batch", systemImage: "square.stack", showsTitle: true) {
                    automation.batchWorkflowID = workflow.id
                    workspace.page = .batch
                }
            }
            if workflow.hasUnifySteps {
                LuttyIconButton(title: "Apply to Unify", systemImage: "film.stack",
                                detail: "Apply this workflow to the Unify reel. Undo on the Unify tab reverses it.",
                                showsTitle: true) {
                    workspace.page = .unify
                    workspace.runUnifyAutomation(workflow, purpose: .apply)
                }
                .disabled(!automation.canEdit || automation.running)
            }
        }
    }
}

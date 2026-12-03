import LuttyCore
import SwiftUI

struct WorkflowsPanel: View {
    let workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    TabHeading(title: "Workflows", page: .workflows, wide: true)
                    Text("Open a saved workflow in Automation or apply it to a Batch.")
                        .font(.callout)
                        .foregroundStyle(LuttyTheme.secondary)
                }
                if !automation.loaded {
                    ProgressView("Loading workflows…").controlSize(.small)
                } else if automation.saved.isEmpty {
                    Text(automation.message ?? "No saved workflows yet.")
                        .font(.body)
                        .foregroundStyle(LuttyTheme.secondary)
                    LuttyIconButton(title: "Open Automation", systemImage: "flowchart") { workspace.page = .automation }
                } else {
                    LazyVStack(spacing: 8) {
                        ForEach(automation.saved) { workflow in
                            workflowRow(workflow)
                        }
                    }
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .top)
        }
    }

    private func workflowRow(_ workflow: AutomationWorkflow) -> some View {
        let canOpen = automation.canEdit && !automation.running &&
            (!automation.unsaved || automation.draft.id == workflow.id)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                workflowTitle(workflow)
                Spacer(minLength: 12)
                workflowActions(workflow, canOpen: canOpen)
            }
            VStack(alignment: .leading, spacing: 10) {
                workflowTitle(workflow)
                workflowActions(workflow, canOpen: canOpen)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 10))
    }

    private func workflowTitle(_ workflow: AutomationWorkflow) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "flowchart").foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(workflow.name).font(.body.weight(.semibold)).lineLimit(1)
                Text("\(workflow.steps.count) \(workflow.steps.count == 1 ? "step" : "steps")")
                    .font(.callout)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
    }

    private func workflowActions(_ workflow: AutomationWorkflow, canOpen: Bool) -> some View {
        HStack {
            LuttyIconButton(title: "Edit Workflow", systemImage: "square.and.pencil",
                            detail: canOpen ? "Open this workflow in Automation."
                                : "Finish the active workflow or save your current draft before opening another.") {
                if automation.draft.id != workflow.id { automation.select(workflow.id) }
                workspace.page = .automation
            }
            .disabled(!canOpen)
            LuttyIconButton(title: "Use in Batch", systemImage: "square.stack") {
                automation.batchWorkflowID = workflow.id
                workspace.page = .batch
            }
        }
    }
}

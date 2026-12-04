import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

struct AutomationPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace
    let paneWidth: CGFloat

    var body: some View {
        LuttyWorkspaceSplit(width: paneWidth, page: .automation, inspectorTitle: "Library") {
            LuttyWorkspacePage(title: "Automation") {
                editor
                runControls
                AutomationRunReport(automation: automation)
            }
        } inspector: {
            library
        }
        .foregroundStyle(LuttyTheme.primary)
    }

    @ViewBuilder private var library: some View {
        HStack(spacing: 8) {
            LuttyIconButton(title: "New Workflow", systemImage: "plus", showsTitle: true) { automation.select(nil) }
            LuttyIconButton(title: "Import Workflow", systemImage: "square.and.arrow.down",
                            showsTitle: true, action: importWorkflow)
        }
        .disabled(!automation.canEdit || automation.unsaved || automation.running)
        if !automation.loaded {
            ProgressView("Loading workflows…").controlSize(.small)
        } else if automation.saved.isEmpty {
            Text("No saved workflows yet.")
                .font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
        } else {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(automation.saved) { workflow in
                    let selected = workflow.id == automation.draft.id
                    Button { automation.select(workflow.id) } label: {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(workflow.name).lineLimit(1).font(LuttyTheme.bodyFont.weight(.semibold))
                                Text("\(workflow.stepCount) \(workflow.stepCount == 1 ? "step" : "steps")")
                                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                            }
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark").foregroundStyle(LuttyTheme.accent)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background { LuttyTheme.optionSurface(selected: selected) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .disabled(!automation.canEdit || automation.unsaved || automation.running)
                }
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Workflow Name", text: Binding(get: { automation.draft.name }, set: automation.rename))
                .font(LuttyTheme.sectionFont)
                .disabled(!automation.canEdit)
            if let asset = automation.recordingAsset {
                HStack(spacing: 8) {
                    Label("Recording edits on \(asset.lastPathComponent)", systemImage: "record.circle")
                        .font(LuttyTheme.bodyFont)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    LuttyIconButton(title: "Pause Recording", systemImage: "pause.fill",
                                    prominent: true, showsTitle: true, action: automation.pause)
                }
            } else if automation.recordingUnify {
                HStack(spacing: 8) {
                    Label("Recording Unify changes", systemImage: "record.circle")
                        .font(LuttyTheme.bodyFont)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    LuttyIconButton(title: "Open Unify", systemImage: "film.stack", showsTitle: true) {
                        workspace.page = .unify
                    }
                    LuttyIconButton(title: "Pause Recording", systemImage: "pause.fill",
                                    prominent: true, showsTitle: true, action: automation.pause)
                }
            } else {
                HStack {
                    LuttyIconButton(title: "Record Workflow", systemImage: "record.circle",
                                    showsTitle: true) { beginRecording() }
                        .disabled(workspace.selection == nil || !automation.canEdit || automation.running)
                    LuttyIconButton(title: "Record Unify Changes", systemImage: "film.stack",
                                    detail: "Record changes to the Unify reel’s media, order, style and options.") {
                        beginUnifyRecording()
                    }
                        .disabled(!automation.canEdit || automation.running)
                    if !automation.draft.steps.isEmpty {
                        LuttyIconButton(title: "Record at Start", systemImage: "arrow.up.to.line") { beginRecording(at: 0) }
                            .disabled(workspace.selection == nil || !automation.canEdit || automation.running)
                    }
                    if automation.processingSteps || automation.saving { ProgressView().controlSize(.small) }
                    Spacer(minLength: 6)
                    LuttyIconMenu(title: "Manage Workflow", systemImage: "ellipsis.circle") {
                        Button("Export Workflow…", action: exportWorkflow)
                            .disabled(!automation.canEdit || automation.draft.stepCount == 0)
                        Button("Revert Unsaved Changes", action: automation.revert)
                            .disabled(!automation.canEdit || !automation.unsaved)
                        if automation.saved.contains(where: { $0.id == automation.draft.id }) {
                            Button("Remove Saved Workflow", role: .destructive) { automation.removeSaved(automation.draft.id) }
                                .disabled(!automation.canEdit || automation.running)
                        }
                    }
                    LuttyIconButton(title: "Save Workflow", systemImage: "checkmark", prominent: true,
                                    showsTitle: true, action: automation.save)
                        .disabled(!automation.canEdit || !automation.unsaved || automation.draft.stepCount == 0)
                }
                if automation.draft.stepCount == 0 {
                    Text(workspace.selection == nil ? "Select a photo or video to record a workflow."
                         : "Press Record, edit the selected item, then pause to review its steps.")
                        .font(LuttyTheme.bodyFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }
            let steps = automation.draft.steps
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                HStack(spacing: 8) {
                    Text(step.title)
                        .font(LuttyTheme.bodyFont.weight(.medium))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if step.requiresVideo { Image(systemName: "film").help("Requires video") }
                    stepButton("Record After Step", icon: "record.circle") { beginRecording(at: index + 1) }
                        .disabled(workspace.selection == nil || automation.running)
                    stepButton("Move Step Up", icon: "arrow.up") { automation.move(step.id, by: -1) }
                        .disabled(index == 0)
                    stepButton("Move Step Down", icon: "arrow.down") { automation.move(step.id, by: 1) }
                        .disabled(index == steps.count - 1)
                    stepButton("Delete Step", icon: "trash") { automation.remove(step.id) }
                }
                .padding(12)
                .background { LuttyTheme.optionSurface(selected: false) }
                .disabled(!automation.canEdit)
            }
            unifySteps
        }
    }

    /// Unify steps replay on the Unify reel after the grade steps apply to each file.
    @ViewBuilder private var unifySteps: some View {
        let steps = automation.draft.unify
        if !steps.isEmpty {
            Text("Unify")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                HStack(spacing: 8) {
                    Text(step.title)
                        .font(LuttyTheme.bodyFont.weight(.medium))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if step.namesFiles {
                        Image(systemName: "photo.on.rectangle").help("Sets the reel to the recorded files")
                    }
                    stepButton("Record After Step", icon: "record.circle") { beginUnifyRecording(at: index + 1) }
                        .disabled(automation.running)
                    stepButton("Move Step Up", icon: "arrow.up") { automation.move(step.id, by: -1) }
                        .disabled(index == 0)
                    stepButton("Move Step Down", icon: "arrow.down") { automation.move(step.id, by: 1) }
                        .disabled(index == steps.count - 1)
                    stepButton("Delete Step", icon: "trash") { automation.remove(step.id) }
                }
                .padding(12)
                .background { LuttyTheme.optionSurface(selected: false) }
                .disabled(!automation.canEdit)
            }
        }
    }

    private var runControls: some View {
        HStack {
            runMenu("Preview Workflow", symbol: "eye", purpose: .preview)
            runMenu("Apply Workflow", symbol: "checkmark.circle", purpose: .apply)
        }
        .disabled(!automation.canEdit || automation.running || automation.draft.stepCount == 0)
    }

    private func runMenu(_ title: String, symbol: String, purpose: AutomationRunPurpose) -> some View {
        LuttyIconMenu(title: title, systemImage: symbol) {
            Button("Current Asset") {
                guard let url = workspace.selection else { return }
                workspace.runAutomation(automation.draft, on: [url], purpose: purpose)
            }
            .disabled(workspace.selection == nil || automation.draft.steps.isEmpty)
            Button("Selected Assets") {
                let urls = workspace.media.filter(workspace.mediaSelection.contains)
                workspace.runAutomation(automation.draft, on: urls, purpose: purpose)
            }
            .disabled(workspace.mediaSelection.isEmpty || automation.draft.steps.isEmpty)
            Button("Unify Reel") {
                if purpose == .apply { workspace.page = .unify }
                workspace.runUnifyAutomation(automation.draft, purpose: purpose)
            }
            .disabled(!automation.draft.hasUnifySteps)
        }
    }

    private func stepButton(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        LuttyIconButton(title: title, systemImage: icon, action: perform)
    }

    private func beginRecording(at index: Int? = nil) {
        if let selected = workspace.selection { automation.begin(on: selected, at: index) }
    }

    private func beginUnifyRecording(at index: Int? = nil) {
        automation.beginUnify(at: index)
        if automation.recordingUnify { workspace.page = .unify }
    }

    private func importWorkflow() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url { automation.importWorkflow(from: url) }
    }

    private func exportWorkflow() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = automation.draft.name.replacingOccurrences(of: "/", with: "-") + ".lutty-workflow.json"
        if panel.runModal() == .OK, let url = panel.url { automation.exportWorkflow(to: url) }
    }
}

struct AutomationRunReport: View {
    @ObservedObject var automation: AutomationWorkspace

    var body: some View {
        if let message = automation.message {
            Text(message).font(LuttyTheme.bodyFont).textSelection(.enabled)
        }
        if !automation.report.isEmpty {
            DisclosureGroup("Results (\(automation.report.count))") {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(automation.report) { item in
                        HStack {
                            Image(systemName: item.error == nil ? "checkmark.circle" : "exclamationmark.circle")
                            Text(item.id.lastPathComponent).lineLimit(1)
                            if let error = item.error { Text(error).foregroundStyle(.secondary) }
                        }
                        .font(LuttyTheme.secondaryFont)
                    }
                }
            }
        }
    }
}

struct AutomationBatchControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace

    var body: some View {
        LuttyPicker("Workflow", selection: $automation.batchWorkflowID,
                    choices: [.init(nil, "None")] + automation.saved.filter { !$0.steps.isEmpty }.map { .init($0.id, $0.name) })
        .disabled(automation.running)
        if let workflow = automation.batchWorkflow {
            LuttyIconButton(title: "Preview Workflow", systemImage: "eye") {
                let selected = workspace.media.filter(workspace.batchSelection.contains)
                workspace.runAutomation(workflow, on: selected, purpose: .batchPreview)
            }
            .disabled(workspace.batchSelection.isEmpty || automation.running)
            AutomationRunReport(automation: automation)
        }
    }
}

struct AutomationRecordingBadge: View {
    @ObservedObject var automation: AutomationWorkspace

    var body: some View {
        if let asset = automation.recordingAsset {
            LuttyIconButton(title: "Pause Recording", systemImage: "pause.circle.fill",
                            detail: "Recording edits to \(asset.lastPathComponent).", prominent: true, action: automation.pause)
        } else if automation.recordingUnify {
            LuttyIconButton(title: "Pause Recording", systemImage: "pause.circle.fill",
                            detail: "Recording Unify changes.", prominent: true, action: automation.pause)
        }
    }
}

enum AutomationRunPurpose: Equatable, Sendable {
    case preview, batchPreview, apply, export
}

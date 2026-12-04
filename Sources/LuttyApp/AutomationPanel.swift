import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Repeat: the workflow draft. The work surface shows its step sequence, with each step's actions, and the results
/// of the last run. The inspector switches between saved workflows, names, records, saves, imports and exports the
/// draft, and runs it. Browsing saved workflows and sending one to Batch or Unify belongs to Workflows.
struct AutomationPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace
    let paneWidth: CGFloat

    var body: some View {
        LuttyWorkspaceSplit(width: paneWidth, page: .automation, inspectorTitle: "Workflow") {
            LuttyWorkspacePage(title: "Automation") {
                draftHeader
                recordingStatus
                steps
                unifySteps
                RepeatRunResults(automation: automation)
            }
        } inspector: {
            library
            Divider()
            recording
            Divider()
            saving
            Divider()
            runControls
        }
        .foregroundStyle(LuttyTheme.primary)
    }

    // MARK: Work surface

    private var draftHeader: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(automation.draft.name.isEmpty ? "Untitled Workflow" : automation.draft.name)
                    .font(LuttyTheme.sectionFont)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                if automation.unsaved {
                    Text("Unsaved")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(LuttyTheme.raised, in: Capsule())
                }
                if automation.processingSteps || automation.saving { ProgressView().controlSize(.small) }
            }
            Text(stepSummary)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var stepSummary: String {
        let draft = automation.draft
        var parts = ["\(draft.steps.count) \(draft.steps.count == 1 ? "step" : "steps") for each file"]
        if !draft.unify.isEmpty {
            parts.append("\(draft.unify.count) Unify \(draft.unify.count == 1 ? "step" : "steps")")
        }
        return parts.joined(separator: ", ")
    }

    /// What is being recorded. Pause sits in the inspector and in the recording badge.
    @ViewBuilder private var recordingStatus: some View {
        if let asset = automation.recordingAsset {
            Label("Recording edits on \(asset.lastPathComponent)", systemImage: "record.circle")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(.red)
                .lineLimit(1)
        } else if automation.recordingUnify {
            Label("Recording Unify changes", systemImage: "record.circle")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(.red)
                .lineLimit(1)
        }
    }

    @ViewBuilder private var steps: some View {
        let steps = automation.draft.steps
        if automation.draft.stepCount == 0 {
            emptyDraft
        } else if !steps.isEmpty {
            sectionHeading("Each file")
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                stepRow(index: index, title: step.title) {
                    if step.requiresVideo { Image(systemName: "film").help("Requires video") }
                    stepButton("Record After Step", icon: "record.circle") { beginRecording(at: index + 1) }
                        .disabled(workspace.selection == nil || automation.running)
                    stepButton("Move Step Up", icon: "arrow.up") { automation.move(step.id, by: -1) }
                        .disabled(index == 0)
                    stepButton("Move Step Down", icon: "arrow.down") { automation.move(step.id, by: 1) }
                        .disabled(index == steps.count - 1)
                    stepButton("Delete Step", icon: "trash") { automation.remove(step.id) }
                }
            }
        }
    }

    /// Unify steps replay on the Unify reel after the grade steps apply to each file.
    @ViewBuilder private var unifySteps: some View {
        let steps = automation.draft.unify
        if !steps.isEmpty {
            sectionHeading("Unify reel")
            ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                stepRow(index: index, title: step.title) {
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
            }
        }
    }

    private var emptyDraft: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: Page.automation.icon).font(.system(size: 28)).foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
            Text(automation.recordingAsset != nil || automation.recordingUnify
                 ? "Make your edits. Each one appears here as a step. Pause recording to review them."
                 : workspace.selection == nil
                 ? "Select a photo or video, then press Record Workflow in the inspector to record a workflow."
                 : "Press Record Workflow in the inspector, edit the selected item, then pause to review its steps here.")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false) }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("lutty.automation.empty")
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(title)
            .font(LuttyTheme.secondaryFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func stepRow<Actions: View>(index: Int, title: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 8) {
            Text("\(index + 1).")
                .font(LuttyTheme.bodyFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
            Text(title)
                .font(LuttyTheme.bodyFont.weight(.medium))
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions()
        }
        .padding(12)
        .background { LuttyTheme.optionSurface(selected: false) }
        .disabled(!automation.canEdit)
    }

    private func stepButton(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        LuttyIconButton(title: title, systemImage: icon, action: perform)
    }

    // MARK: Inspector

    /// The draft's saved workflow, or nil for a new draft that has not been saved.
    private var savedDraftID: UUID? {
        automation.saved.contains(where: { $0.id == automation.draft.id }) ? automation.draft.id : nil
    }

    private var libraryLocked: Bool { !automation.canEdit || automation.unsaved || automation.running }

    @ViewBuilder private var library: some View {
        if !automation.loaded {
            ProgressView("Loading workflows…").controlSize(.small)
        } else {
            LuttyPicker("Workflow", selection: Binding<UUID?>(
                get: { savedDraftID },
                set: { id in if id != savedDraftID { automation.select(id) } }
            ), choices: [.init(nil, "New Workflow")] + automation.saved.map { .init($0.id, $0.name) })
            .disabled(libraryLocked)
            LuttyIconButton(title: "Import Workflow", systemImage: "square.and.arrow.down",
                            detail: "Add a workflow file to the saved workflows.", showsTitle: true,
                            action: importWorkflow)
                .disabled(libraryLocked)
            if automation.loaded, automation.unsaved {
                note("Save or revert this draft before switching or importing workflows.")
            }
        }
        TextField("Workflow Name", text: Binding(get: { automation.draft.name }, set: automation.rename))
            .font(LuttyTheme.sectionFont)
            .disabled(!automation.canEdit)
    }

    @ViewBuilder private var recording: some View {
        Text("Record").font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
        if automation.recordingAsset != nil || automation.recordingUnify {
            HStack(spacing: 8) {
                LuttyIconButton(title: "Pause Recording", systemImage: "pause.fill",
                                prominent: true, showsTitle: true, action: automation.pause)
                if automation.recordingUnify {
                    LuttyIconButton(title: "Open Unify", systemImage: "film.stack", showsTitle: true) {
                        workspace.page = .unify
                    }
                }
            }
        } else {
            HStack(spacing: 8) {
                LuttyIconButton(title: "Record Workflow", systemImage: "record.circle",
                                detail: "Record your edits to the selected photo or video as steps.",
                                showsTitle: true) { beginRecording() }
                    .disabled(workspace.selection == nil || !automation.canEdit || automation.running)
                if !automation.draft.steps.isEmpty {
                    LuttyIconButton(title: "Record at Start", systemImage: "arrow.up.to.line",
                                    detail: "Record new steps before the existing ones.") { beginRecording(at: 0) }
                        .disabled(workspace.selection == nil || !automation.canEdit || automation.running)
                }
            }
            LuttyIconButton(title: "Record Unify Changes", systemImage: "film.stack",
                            detail: "Record changes to the Unify reel’s media, order, style and options.",
                            showsTitle: true) {
                beginUnifyRecording()
            }
                .disabled(!automation.canEdit || automation.running)
            if workspace.selection == nil {
                note("Select a photo or video to record edits on it.")
            }
        }
    }

    @ViewBuilder private var saving: some View {
        HStack(spacing: 8) {
            LuttyIconButton(title: "Save Workflow", systemImage: "checkmark", prominent: true,
                            showsTitle: true, action: automation.save)
                .disabled(!automation.canEdit || !automation.unsaved || automation.draft.stepCount == 0)
            LuttyIconButton(title: "Export Workflow…", systemImage: "square.and.arrow.up",
                            detail: "Save this workflow as a file to share or keep.", action: exportWorkflow)
                .disabled(!automation.canEdit || automation.draft.stepCount == 0)
            if automation.processingSteps || automation.saving { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            LuttyIconMenu(title: "Manage Workflow", systemImage: "ellipsis.circle") {
                Button("Revert Unsaved Changes", action: automation.revert)
                    .disabled(!automation.canEdit || !automation.unsaved)
                if automation.saved.contains(where: { $0.id == automation.draft.id }) {
                    Button("Remove Saved Workflow", role: .destructive) { automation.removeSaved(automation.draft.id) }
                        .disabled(!automation.canEdit || automation.running)
                }
            }
        }
    }

    @ViewBuilder private var runControls: some View {
        Text("Run").font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
        HStack(spacing: 8) {
            runMenu("Preview Workflow", symbol: "eye", purpose: .preview)
            runMenu("Apply Workflow", symbol: "checkmark.circle", purpose: .apply)
        }
        .disabled(!automation.canEdit || automation.running || automation.draft.stepCount == 0)
        note(runTargets)
        if automation.running {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Running…").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            }
        }
    }

    /// What each run target means now, so the menu choices are clear before opening it.
    private var runTargets: String {
        let current = workspace.selection.map { "Current asset: \(workspace.mediaTitle($0))." } ?? "No current asset."
        let selected = workspace.mediaSelection.count
        return current + " Selected assets: \(selected)."
            + (automation.draft.hasUnifySteps ? " Unify Reel applies the Unify steps." : "")
    }

    /// A run menu with its title shown, so Preview and Apply read as actions in the inspector.
    private func runMenu(_ title: String, symbol: String, purpose: AutomationRunPurpose) -> some View {
        Menu {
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
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                Text(title.replacingOccurrences(of: " Workflow", with: ""))
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .font(LuttyTheme.secondaryFont.weight(.medium))
            .padding(.horizontal, 8)
            .frame(minHeight: 32)
            .background { LuttyTheme.optionSurface(selected: false) }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(title)
        .optionTooltip(title, detail: "Run the draft on the current asset, the assets selected in Media, or the Unify reel.")
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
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

/// The last run's message and per-file results on Repeat's work surface, listed in full.
private struct RepeatRunResults: View {
    @ObservedObject var automation: AutomationWorkspace

    private var heading: String {
        guard !automation.report.isEmpty else { return "Results" }
        let failed = automation.report.filter { $0.error != nil }.count
        let done = automation.report.count - failed
        return failed > 0 ? "Results: \(done) done, \(failed) failed" : "Results: \(done) done"
    }

    var body: some View {
        if automation.message != nil || !automation.report.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(heading)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityAddTraits(.isHeader)
                if let message = automation.message {
                    Text(message).font(LuttyTheme.bodyFont).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(automation.report) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: item.error == nil ? "checkmark.circle" : "exclamationmark.circle")
                                .foregroundStyle(item.error == nil ? LuttyTheme.secondary : Color.yellow)
                                .accessibilityLabel(item.error == nil ? "Done" : "Failed")
                            Text(item.id.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                .help(item.id.path)
                            if let error = item.error {
                                Text(error).foregroundStyle(LuttyTheme.secondary).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .font(LuttyTheme.secondaryFont)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { LuttyTheme.optionSurface(selected: false) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.automation.results")
        }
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
        if automation.loaded, !automation.saved.contains(where: { !$0.steps.isEmpty }) {
            Text("Record and save a workflow in Repeat to apply it to every file in the Batch.")
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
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

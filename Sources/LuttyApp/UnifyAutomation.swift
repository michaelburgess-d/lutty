import AppKit
import LuttyCore
import SwiftUI

// Automation on the Unify tab: replaying a workflow's Unify steps, the tab's undo/redo and workflow controls, reel
// recipes for the CLI, and Edit menu routing. Recording is in AutomationWorkspace; the step model is in LuttyCore.

extension Workspace {
    /// Apply `workflow` to the Unify reel. Its Unify steps change the reel's media, order and options as one undoable
    /// Unify step; its grade steps, if any, then apply to each file in the reel as one undoable editor step, as
    /// "Apply Workflow" does on selected assets. Preview reports the resulting reel without changing anything.
    func runUnifyAutomation(_ workflow: AutomationWorkflow, purpose: AutomationRunPurpose) {
        guard workflow.hasUnifySteps, automation.canEdit, !automation.running else { return }
        let reel = unify
        let result: UnifyCommit
        do {
            result = try workflow.applyingUnify(to: reel.commit)
        } catch {
            automation.note(error.localizedDescription)
            reportWorkflowStatus(error.localizedDescription)
            return
        }
        let items = "\(result.files.count) \(result.files.count == 1 ? "item" : "items")"
        let summary = "\(items) in \(result.options.style.title)"
        guard purpose == .apply else {
            let message = "“\(workflow.name)” makes a Unify reel of \(summary)." +
                (workflow.steps.isEmpty ? "" : " Its \(workflow.steps.count) grade steps apply to each item.")
            automation.note(message)
            reportWorkflowStatus(message)
            return
        }
        reel.replay(result, label: "Apply \(workflow.name)")
        let message = "Applied “\(workflow.name)” to the Unify reel: \(summary)."
        if !workflow.steps.isEmpty, !result.files.isEmpty {
            // Reports per file in the Automation results and the background jobs tray.
            runAutomation(workflow, on: result.files, purpose: .apply)
        } else {
            automation.note(message)
        }
        reportWorkflowStatus(message)
    }
}

/// Undo and redo for the reel, and its workflow and recipe actions, at the top of the Unify inspector.
struct UnifyWorkflowControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    @ObservedObject var automation: AutomationWorkspace
    /// The outcome of the last recipe action. (The command line tools have no SwiftUI macros, so no @State.)
    @StateObject private var status = Status()

    @MainActor private final class Status: ObservableObject {
        @Published var notice: String?
    }

    private var notice: String? {
        get { status.notice }
        nonmutating set { status.notice = newValue }
    }

    private var unifyWorkflows: [AutomationWorkflow] { automation.saved.filter(\.hasUnifySteps) }

    var body: some View {
        HStack(spacing: 8) {
            LuttyIconButton(title: unify.undoTitle ?? "Undo", systemImage: "arrow.uturn.backward",
                            detail: "Undo the last change to the Unify media, order or options. Grade edits are undone on their own tabs.",
                            shortcut: .undo, action: unify.undo)
                .disabled(!unify.canUndo)
            LuttyIconButton(title: unify.redoTitle ?? "Redo", systemImage: "arrow.uturn.forward",
                            detail: "Redo the last undone change to the Unify reel.", shortcut: .redo, action: unify.redo)
                .disabled(!unify.canRedo)
            Spacer(minLength: 0)
            if automation.recordingUnify {
                LuttyIconButton(title: "Pause Recording", systemImage: "pause.circle.fill",
                                detail: "Stop recording Unify changes into “\(automation.draft.name)”.",
                                prominent: true, showsTitle: true, action: automation.pause)
            }
            LuttyIconMenu(title: "Unify Workflows", systemImage: "flowchart",
                          detail: "Record, apply or save the reel’s media, order and options.") {
                Button("Record Unify Changes") { automation.beginUnify() }
                    .disabled(!automation.loaded || !automation.canEdit || automation.running)
                Menu("Apply Saved Workflow") {
                    ForEach(unifyWorkflows) { workflow in
                        Button(workflow.name) { workspace.runUnifyAutomation(workflow, purpose: .apply) }
                    }
                }
                .disabled(unifyWorkflows.isEmpty || !automation.canEdit || automation.running)
                Button("Edit Workflows") { workspace.page = .automation }
                Divider()
                Button("Open Reel Recipe…", action: openRecipe)
                Button("Save Reel Recipe…", action: saveRecipe)
                    .disabled(unify.selection.isEmpty)
            }
        }
        if automation.recordingUnify {
            Label("Recording Unify changes into “\(automation.draft.name)”", systemImage: "record.circle")
                .font(LuttyTheme.secondaryFont).foregroundStyle(.red).lineLimit(2)
        }
        if let notice {
            Text(notice).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    /// Replace the reel with a recipe folder's `files.json` and `options.json`, as one undoable step.
    private func openRecipe() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Open Recipe"
        panel.message = "Choose a folder containing \(UnifyCommit.filesName) and \(UnifyCommit.optionsName)."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            let recipe = try UnifyCommit.read(from: folder, waitingForLock: false)
            unify.replay(recipe, label: "Open Reel Recipe")
            notice = "Opened the reel recipe in \(folder.lastPathComponent)."
        } catch {
            notice = error.localizedDescription
        }
    }

    /// Write the reel as `files.json` and `options.json`, which `lutty-cli unify run` replays.
    private func saveRecipe() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Save Recipe"
        panel.message = "Choose a folder for \(UnifyCommit.filesName) and \(UnifyCommit.optionsName)."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let existing = [UnifyCommit.filesName, UnifyCommit.optionsName]
            .filter { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
        if !existing.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Replace the reel recipe in “\(folder.lastPathComponent)”?"
            alert.informativeText = "\(existing.joined(separator: " and ")) will be replaced."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        do {
            try unify.commit.write(to: folder, replacing: !existing.isEmpty, waitingForLock: false)
            notice = "Saved the reel recipe. Render it with: lutty-cli unify run OUT.mp4 --files-from " +
                "\(folder.appending(path: UnifyCommit.filesName).path) --options-file " +
                "\(folder.appending(path: UnifyCommit.optionsName).path)"
        } catch {
            notice = error.localizedDescription
        }
    }
}

/// The Edit menu's history items. On Unify and Record › Composite they undo and redo that document, as ⌘Z and ⇧⌘Z do.
struct HistoryMenuCommands: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        switch workspace.historyDocument {
        case .reel:
            UnifyHistoryMenuItems(unify: workspace.unify)
        case .composite:
            CompositeHistoryMenuItems(composite: workspace.record.composite)
        case .edits:
            Button("Undo Edit") { workspace.performHistory(.undo) }
                .disabled(!workspace.editHistory.availability(.undo).canApply)
            Button("Redo Edit") { workspace.performHistory(.redo) }
                .disabled(!workspace.editHistory.availability(.redo).canApply)
        }
        Button("Edit History", action: workspace.openHistory)
    }
}

private struct UnifyHistoryMenuItems: View {
    @ObservedObject var unify: UnifyWorkspace

    var body: some View {
        Button(unify.undoTitle ?? "Undo Unify Change", action: unify.undo)
            .disabled(!unify.canUndo)
        Button(unify.redoTitle ?? "Redo Unify Change", action: unify.redo)
            .disabled(!unify.canRedo)
    }
}

private struct CompositeHistoryMenuItems: View {
    @ObservedObject var composite: CompositeWorkspace

    var body: some View {
        Button(composite.undoTitle ?? "Undo Composite Change", action: composite.undo)
            .disabled(!composite.canUndo)
        Button(composite.redoTitle ?? "Redo Composite Change", action: composite.redo)
            .disabled(!composite.canRedo)
    }
}

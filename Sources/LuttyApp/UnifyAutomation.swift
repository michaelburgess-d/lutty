import AppKit
import LuttyCore
import SwiftUI
import LuttyUnify
import LuttyWorkflow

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
            let failure = FailureText(doing: "apply the workflow to the reel", unaffected: "The reel is unchanged.", error: error)
            automation.note(failure.text)
            report(failure)
            return
        }
        succeeded(doing: "apply the workflow to the reel")
        let items = "\(result.files.count) \(result.files.count == 1 ? "item" : "items")"
        let summary = "\(items) in \(result.options.style.title)"
        guard purpose == .apply else {
            let message = "“\(workflow.name)” makes a reel of \(summary)." +
                (workflow.steps.isEmpty ? "" : " Its \(workflow.steps.count) grade steps apply to each item.")
            automation.note(message)
            reportWorkflowStatus(message)
            return
        }
        reel.replay(result, label: "Apply \(workflow.name)")
        let message = "Applied “\(workflow.name)” to the reel: \(summary)."
        if !workflow.steps.isEmpty, !result.files.isEmpty {
            // Reports per unique file in the Automation results and the background jobs tray.
            var seen: Set<String> = []
            let uniqueFiles = result.files.filter { seen.insert($0.standardizedFileURL.path).inserted }
            runAutomation(workflow, on: uniqueFiles, purpose: .apply)
        } else {
            automation.note(message)
        }
        reportWorkflowStatus(message)
    }
}

/// Shared transient status notice for Open / Save Reel Settings, displayed via workspace status and the `⋯` menu.
@MainActor final class UnifyWorkflowNotice: ObservableObject {
    @Published var text: String?
    @Published var lastCLICommand: String?
}

/// Compact `⋯` menu in the Reel header row: workflow recording/application and Open/Save Reel Settings.
/// Undo and Redo live once in the shared preview tray (`historyReel`), so they are never duplicated here (UX-045).
struct UnifyWorkflowControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    @ObservedObject var automation: AutomationWorkspace
    @ObservedObject var status: UnifyWorkflowNotice

    private var unifyWorkflows: [AutomationWorkflow] { automation.saved.filter(\.hasUnifySteps) }

    var body: some View {
        LuttyIconMenu(
            title: "Reel Actions",
            systemImage: "ellipsis.circle",
            detail: "Record steps, apply a saved workflow, or open and save Reel Settings."
        ) {
            if automation.recordingUnify {
                Button("Pause Recording") { automation.pause() }
            } else {
                Button("Record Steps") { automation.beginUnify() }
                    .disabled(!automation.loaded || !automation.canEdit || automation.running)
            }
            Menu("Apply Saved Workflow") {
                ForEach(unifyWorkflows) { workflow in
                    Button(workflow.name) { workspace.runUnifyAutomation(workflow, purpose: .apply) }
                }
            }
            .disabled(unifyWorkflows.isEmpty || !automation.canEdit || automation.running)
            Button("Edit Workflows") { workspace.page = .automation }
            Divider()
            Button("Open Reel Settings…", action: openSettings)
            Button(
                unify.selection.isEmpty ? "Save Reel Settings… (add media first)" : "Save Reel Settings…",
                action: saveSettings
            )
            .disabled(unify.selection.isEmpty)
            Button("Copy CLI Command", action: copyCLICommand)
                .disabled(status.lastCLICommand == nil)
        }
    }

    private func copyCLICommand() {
        guard let command = status.lastCLICommand else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        workspace.status = "Copied the reel’s CLI command."
    }

    /// Replace the reel with a settings folder's `files.json` and `options.json`, as one undoable step.
    private func openSettings() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Open Settings"
        panel.message = "Choose a folder containing \(UnifyCommit.filesName) and \(UnifyCommit.optionsName)."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            let settings = try UnifyCommit.read(from: folder, waitingForLock: false)
            unify.replay(settings, label: "Open Reel Settings")
            let message = "Opened Reel Settings from \(folder.lastPathComponent)."
            status.text = message
            workspace.succeeded(doing: "open the Reel Settings")
            workspace.status = message
        } catch {
            let failure = FailureText(doing: "open the Reel Settings", unaffected: "The reel is unchanged.", error: error)
            status.text = failure.text
            workspace.report(failure)
        }
    }

    /// Write the reel as `files.json` and `options.json`, which `lutty-cli unify run` replays.
    private func saveSettings() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Save Settings"
        panel.message = "Choose a folder for \(UnifyCommit.filesName) and \(UnifyCommit.optionsName)."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let existing = [UnifyCommit.filesName, UnifyCommit.optionsName]
            .filter { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
        if !existing.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Replace the Reel Settings in “\(folder.lastPathComponent)”?"
            alert.informativeText = "\(existing.joined(separator: " and ")) will be replaced."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        do {
            try unify.commit.write(to: folder, replacing: !existing.isEmpty, waitingForLock: false)
            status.lastCLICommand = "lutty-cli unify run OUT.mp4 --files-from " +
                "\(folder.appending(path: UnifyCommit.filesName).path) --options-file " +
                "\(folder.appending(path: UnifyCommit.optionsName).path)"
            let message = "Saved Reel Settings to \(folder.lastPathComponent)."
            status.text = message
            workspace.succeeded(doing: "save the Reel Settings")
            workspace.status = message
        } catch {
            let failure = FailureText(doing: "save the Reel Settings", unaffected: "The reel is unchanged.", error: error)
            status.text = failure.text
            workspace.report(failure)
        }
    }
}

/// The Edit menu's history items. On the Unify tab they undo and redo the reel, as ⌘Z and ⇧⌘Z do there.
struct HistoryMenuCommands: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        if workspace.historyDocument == .reel {
            UnifyHistoryMenuItems(unify: workspace.unify)
        } else {
            Button("Undo Edit") { workspace.performHistory(.undo) }
                .disabled(!workspace.editHistory.availability(.undo).canApply)
            Button("Redo Edit") { workspace.performHistory(.redo) }
                .disabled(!workspace.editHistory.availability(.redo).canApply)
        }
        Button("History", action: workspace.openHistory)
    }
}

private struct UnifyHistoryMenuItems: View {
    @ObservedObject var unify: UnifyWorkspace

    var body: some View {
        Button(unify.undoTitle ?? "Undo Reel Change", action: unify.undo)
            .disabled(!unify.canUndo)
        Button(unify.redoTitle ?? "Redo Reel Change", action: unify.redo)
            .disabled(!unify.canRedo)
    }
}

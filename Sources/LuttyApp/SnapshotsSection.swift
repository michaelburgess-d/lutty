import AppKit
import LuttyCore
import LuttyDesignSystem
import LuttyProject
import SwiftUI

/// The current file's named snapshots, above its History.
struct SnapshotsSection: View {
    @ObservedObject var workspace: Workspace
    let file: URL
    @StateObject private var form = Form()

    @MainActor private final class Form: ObservableObject {
        @Published var name = ""
        @Published var problem: String?
    }

    var body: some View {
        let snapshots = workspace.snapshots(for: file)
        VStack(alignment: .leading, spacing: 8) {
            Text("Snapshots")
                .font(LuttyTheme.sectionFont)
                .foregroundStyle(LuttyTheme.primary)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 6) {
                TextField("Snapshot name", text: $form.name, prompt: Text("Name this version"))
                    .onSubmit(take)
                    .onChange(of: form.name) { _, _ in form.problem = nil }
                    .accessibilityIdentifier("lutty.history.snapshot.name")
                LuttyIconButton(title: "Take Snapshot", systemImage: "bookmark",
                                detail: "Keep the edit as it is now, so you can come back to it.",
                                showsTitle: true, action: take)
                    .luttyDisabled(reason: form.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "Type a name first." : nil, title: "Take Snapshot")
                    .accessibilityIdentifier("lutty.history.snapshot.take")
            }
            if let problem = form.problem {
                Text(problem).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if snapshots.isEmpty {
                LuttyRowNote("Take one to keep this edit, then carry on. You can restore it at any time, and undo that too.",
                             font: LuttyTheme.captionFont)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(snapshots) { row($0) }
                    }
                }
                .frame(maxHeight: 150)
                .fixedSize(horizontal: false, vertical: snapshots.count < 4)
            }
        }
        .onChange(of: file) { _, _ in
            form.name = ""
            form.problem = nil
        }
    }

    private func row(_ snapshot: EditSnapshot) -> some View {
        let input = EditSummaryInput(grade: workspace.savedGrade(snapshot.edit, for: file),
                                     sourceDefault: workspace.sourceDefault(for: file))
        let summary = EditSummaryGenerator.editsLine(for: input)
        let when = snapshot.createdAt.formatted(.dateTime.day().month(.abbreviated).hour().minute())
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 3) {
                Text(snapshot.name)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .lineLimit(1)
                Text("\(when) · \(summary.text.isEmpty ? "No edits" : summary.text)")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .optionTooltip(snapshot.name, detail: "\(snapshot.createdAt.formatted(date: .long, time: .shortened)). "
                + (summary.fullText.isEmpty ? "No edits" : summary.fullText))
            Spacer(minLength: 4)
            Button("Restore") { workspace.restoreSnapshot(snapshot, to: file) }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel("Restore \(snapshot.name)")
                .optionTooltip("Restore", detail: "Make this the file’s edit. Undo brings back the edit you have now.")
            if workspace.activeProject?.kind == .mediaEdit {
                let copyProblem = workspace.virtualCopyProblem(file)
                Button { workspace.askForVirtualCopy(of: file, from: snapshot) } label: {
                    Image(systemName: "plus.square.on.square")
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel("Create Virtual Copy from \(snapshot.name)")
                .optionTooltip(
                    Workspace.createVirtualCopyFromSnapshotLabel,
                    detail: Workspace.createVirtualCopyFromSnapshotDetail
                )
                .luttyDisabled(reason: copyProblem, title: Workspace.createVirtualCopyFromSnapshotLabel)
            }
            Button { report(workspace.deleteSnapshot(snapshot, of: file)) } label: { Image(systemName: "trash") }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel("Delete \(snapshot.name)")
                .optionTooltip("Delete Snapshot", detail: "Undo brings it back.")
        }
        .luttyContextMenu { snapshotMenu(snapshot) }
    }

    private func snapshotMenu(_ snapshot: EditSnapshot) -> NSMenu {
        let menu = LuttyNativeMenu.menu(title: snapshot.name)
        LuttyNativeMenu.addItem(
            to: menu,
            title: "Restore",
            symbol: "arrow.uturn.backward",
            toolTip: "Make this the file’s edit. Undo brings back the edit you have now."
        ) {
            workspace.restoreSnapshot(snapshot, to: file)
        }
        if workspace.activeProject?.kind == .mediaEdit {
            let copyProblem = workspace.virtualCopyProblem(file)
            LuttyNativeMenu.addItem(
                to: menu,
                title: Workspace.createVirtualCopyFromSnapshotLabel,
                symbol: "plus.square.on.square",
                enabled: copyProblem == nil,
                toolTip: copyProblem ?? Workspace.createVirtualCopyFromSnapshotDetail
            ) {
                workspace.askForVirtualCopy(of: file, from: snapshot)
            }
        }
        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(
            to: menu,
            title: "Delete Snapshot",
            symbol: "trash",
            toolTip: "Undo brings it back."
        ) {
            report(workspace.deleteSnapshot(snapshot, of: file))
        }
        return menu
    }

    private func take() {
        let problem = workspace.takeSnapshot(named: form.name, of: file)
        if problem == nil { form.name = "" }
        report(problem)
    }

    private func report(_ problem: String?) {
        // Clearing the name clears the problem too, so it is set once that has settled.
        Task { form.problem = problem }
        if let problem { luttyAnnounce(problem, urgent: true) }
    }
}

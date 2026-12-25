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
                    .accessibilityIdentifier("lutty.history.snapshot.name")
                LuttyIconButton(title: "Take Snapshot", systemImage: "camera.on.rectangle",
                                detail: "Keep the edit as it is now, so you can come back to it.",
                                showsTitle: true, action: take)
                    .disabled(form.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("lutty.history.snapshot.take")
            }
            if let problem = form.problem {
                Text(problem).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.warning)
            }
            if !snapshots.isEmpty {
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
        let when = snapshot.createdAt.formatted(date: .abbreviated, time: .shortened)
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
            Spacer(minLength: 4)
            Button("Restore") { workspace.restoreSnapshot(snapshot, to: file) }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel("Restore \(snapshot.name)")
                .optionTooltip("Restore", detail: "Make this the file’s edit. Undo brings back the edit you have now.")
            LuttyIconButton(title: "Delete \(snapshot.name)", systemImage: "trash",
                            detail: "Delete this snapshot. Undo brings it back.") {
                form.problem = workspace.deleteSnapshot(snapshot, of: file)
            }
        }
    }

    private func take() {
        form.problem = workspace.takeSnapshot(named: form.name, of: file)
        if form.problem == nil { form.name = "" }
    }
}

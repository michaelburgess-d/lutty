import AppKit
import LuttyCore
import SwiftUI

/// Controls inside Export › Export Sets.
struct ExportSetsControls: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var presentation = Presentation()

    @MainActor private final class Presentation: ObservableObject {
        @Published var editorDraft: ExportSetEditorDraft?
        @Published var lastDeletedSet: ExportSet?
        @Published var showAllSets = false
    }

    private var visibleSets: [ExportSet] {
        if presentation.showAllSets { return workspace.exportSets }
        let filtered = workspace.exportSets(matching: workspace.exportMediaMode)
        guard !filtered.isEmpty else { return workspace.exportSets }
        // A set chosen from Show All stays listed, so the picker always shows the set Export will use.
        if let selected = workspace.selectedExportSet, !filtered.contains(where: { $0.id == selected.id }) {
            return workspace.exportSets.filter { set in set.id == selected.id || filtered.contains { $0.id == set.id } }
        }
        return filtered
    }

    /// Always the set Export uses (`Workspace.selectedExportSet`), never a separate on-screen fallback.
    private var selectedSet: ExportSet? {
        workspace.selectedExportSet
    }

    var body: some View {
        let selectionBinding = Binding<UUID?>(
            get: { selectedSet?.id },
            set: { workspace.chooseExportSet($0) }
        )
        VStack(alignment: .leading, spacing: 8) {
            LuttyRowNote("Exports each file once for every preset in the set that fits it.")
            if let loadError = ExportSetStore.shared.loadError {
                LuttyBanner(severity: .warning, message: FailureText.plain(loadError),
                            dismissal: .whileTrue("Clears when the saved sets can be read."))
            }
            if let deleted = presentation.lastDeletedSet,
               !workspace.exportSets.contains(where: { $0.id == deleted.id }) {
                HStack(spacing: 8) {
                    Text("Deleted \"\(deleted.name)\".")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    LuttyIconButton(
                        title: "Undo",
                        systemImage: "arrow.uturn.backward",
                        detail: "Restore deleted export set \"\(deleted.name)\".",
                        showsTitle: true
                    ) {
                        do {
                            _ = try workspace.saveExportSet(id: deleted.id, name: deleted.name, members: deleted.members)
                            presentation.lastDeletedSet = nil
                            workspace.succeeded(doing: "restore the export set")
                        } catch {
                            workspace.report(error, doing: "restore the export set")
                        }
                    }
                }
            }
            if !workspace.exportSets.isEmpty {
                LuttyPicker("Set", selection: selectionBinding,
                            choices: visibleSets.map { .init($0.id as UUID?, $0.name) })
                    .optionTooltip("Export Set", detail: "A group of presets that export together.")
                Toggle("All sets", isOn: $presentation.showAllSets)
                    .font(LuttyTheme.secondaryFont)
                    .optionTooltip(
                        "All Sets",
                        detail: "Show export sets for both photos and videos, rather than only sets matching \(workspace.exportMediaMode.title)."
                    )
            }
            if let set = selectedSet {
                let outputs = workspace.exportSetOutputs
                if outputs.isEmpty {
                    ExportSetMemberBadges(members: set.members)
                } else {
                    ExportSetOutputRows(workspace: workspace, outputs: outputs)
                }
                let scoped = workspace.exportScopedURLs(for: workspace.exportScope)
                let unavailable = workspace.exportSetUnavailableReason(set, scope: workspace.exportScope)
                LuttyFlowLayout(spacing: 8, rowSpacing: 6) {
                    LuttyIconButton(
                        title: set.isBuiltIn ? "Copy & Edit…" : "Edit…",
                        systemImage: "pencil",
                        detail: set.isBuiltIn ? "Customise a copy of this built-in set." : "Edit or delete this export set.",
                        showsTitle: true
                    ) {
                        presentation.editorDraft = ExportSetEditorDraft(editing: set)
                    }
                    LuttyIconButton(
                        title: "New Set…",
                        systemImage: "plus",
                        detail: "Create a new named export set.",
                        showsTitle: true
                    ) {
                        presentation.editorDraft = ExportSetEditorDraft.blank()
                    }
                }
                if let unavailable {
                    LuttyBanner(severity: .warning, message: unavailable,
                                dismissal: .whileTrue("Clears when the set can be exported."))
                } else if let skip = workspace.exportSetSkipSummary(set, in: scoped) {
                    LuttyBanner(severity: .warning, message: skip,
                                dismissal: .whileTrue("Clears when the set fits every file."))
                }
            } else {
                LuttyIconButton(
                    title: "New Set…",
                    systemImage: "plus",
                    detail: "Create a named export set.",
                    prominent: true,
                    showsTitle: true
                ) {
                    presentation.editorDraft = ExportSetEditorDraft.blank()
                }
            }
        }
        .sheet(item: $presentation.editorDraft) { draft in
            ExportSetEditorSheet(workspace: workspace, initialDraft: draft) { deleted in
                presentation.lastDeletedSet = deleted
            } onSaved: {
                presentation.lastDeletedSet = nil
            }
        }
    }
}

/// What the set makes from the file on screen, one row each. Choosing a row shows that output on the stage.
private struct ExportSetOutputRows: View {
    @ObservedObject var workspace: Workspace
    let outputs: [ExportSetOutput]

    var body: some View {
        let shown = workspace.exportSetPreviewMember?.id
        VStack(alignment: .leading, spacing: 2) {
            ForEach(outputs) { output in
                let isShown = output.id == shown
                Button { workspace.exportSetPreviewMemberID = output.id } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: isShown ? "eye.fill" : "eye")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(isShown ? LuttyTheme.accent : LuttyTheme.secondary)
                            .frame(width: 18)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(output.name)
                                .font(LuttyTheme.secondaryFont.weight(isShown ? .semibold : .regular))
                                .foregroundStyle(LuttyTheme.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(output.detail)
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 5)
                    .background { LuttyTheme.optionSurface(selected: isShown, cornerRadius: LuttyTheme.fieldCornerRadius) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
                .accessibilityLabel(output.name)
                .accessibilityValue(output.detail)
                .accessibilityAddTraits(isShown ? .isSelected : [])
                .optionTooltip("Show This Output", detail: "Shows on the stage how \(output.name) will be framed.")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Files this set makes")
        .accessibilityIdentifier("lutty.export.sets.outputs")
    }
}

/// Compact pill strip showing the ordered presets in an Export Set.
struct ExportSetMemberBadges: View {
    let members: [ExportSetMember]

    var body: some View {
        let summary = members.map { member -> String in
            let title = ExportTarget(rawValue: member.preset)?.tileTitle ?? ExportSet.presetTitle(for: member.preset)
            return member.aspect == "keep" ? "\(title) (Keep)" : title
        }.joined(separator: " · ")
        Text(summary)
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct ExportSetEditorDraft: Identifiable {
    let id = UUID()
    let editingID: UUID?
    let editingBuiltIn: Bool
    var name: String
    var members: [ExportSetMember]

    init(editing set: ExportSet) {
        self.editingID = set.isBuiltIn ? nil : set.id
        self.editingBuiltIn = set.isBuiltIn
        self.name = set.isBuiltIn ? "\(set.name) Copy" : set.name
        self.members = set.members
    }

    init(editingID: UUID?, editingBuiltIn: Bool, name: String, members: [ExportSetMember]) {
        self.editingID = editingID
        self.editingBuiltIn = editingBuiltIn
        self.name = name
        self.members = members
    }

    static func blank() -> ExportSetEditorDraft {
        ExportSetEditorDraft(
            editingID: nil,
            editingBuiltIn: false,
            name: "",
            members: [
                ExportSetMember(preset: ExportTarget.youtubeHD.rawValue, aspect: "set"),
                ExportSetMember(preset: ExportTarget.instagramReel.rawValue, aspect: "set"),
                ExportSetMember(preset: ExportTarget.posterFrame.rawValue, aspect: "set"),
            ]
        )
    }
}

private struct ExportSetEditorSheet: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @StateObject private var editor: EditorModel
    let onDeleted: (ExportSet) -> Void
    let onSaved: () -> Void

    @MainActor private final class EditorModel: ObservableObject {
        @Published var draft: ExportSetEditorDraft
        @Published var errorMessage: String?
        @Published var confirmingDelete = false

        init(draft: ExportSetEditorDraft) {
            self.draft = draft
        }
    }

    init(
        workspace: Workspace,
        initialDraft: ExportSetEditorDraft,
        onDeleted: @escaping (ExportSet) -> Void = { _ in },
        onSaved: @escaping () -> Void = {}
    ) {
        self.workspace = workspace
        self.onDeleted = onDeleted
        self.onSaved = onSaved
        _editor = StateObject(wrappedValue: EditorModel(draft: initialDraft))
    }

    var body: some View {
        LuttySheet(
            title: editor.draft.editingID == nil ? "New Export Set" : "Edit Export Set",
            subtitle: editor.draft.editingBuiltIn ? "Built-in sets are read-only. Saving creates a custom export set." : nil,
            primaryTitle: editor.draft.editingBuiltIn ? "Save Copy" : "Save",
            primaryDisabled: editor.draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || editor.draft.members.isEmpty,
            width: 480,
            onCancel: { dismiss() },
            onPrimary: {
                do {
                    _ = try workspace.saveExportSet(
                        id: editor.draft.editingID,
                        name: editor.draft.name,
                        members: editor.draft.members
                    )
                    onSaved()
                    dismiss()
                } catch {
                    editor.errorMessage = FailureText(doing: "save the export set", error: error).text
                }
            }
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                TextField("Export set name", text: $editor.draft.name)
                ScrollView {
                    VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                        ForEach(editor.draft.members) { member in
                            let currentIndex = editor.draft.members.firstIndex(where: { $0.id == member.id })
                            let isFirst = currentIndex == 0
                            let isLast = currentIndex.map { $0 + 1 >= editor.draft.members.count } ?? true
                            let currentRaw = editor.draft.members.first(where: { $0.id == member.id })?.preset ?? member.preset
                            let catalogIDs = ExportPresetCatalog.all
                                .filter { $0.id != "prototype" && !$0.isLegacyAlias }
                                .map(\.id)
                            let pickerIDs = catalogIDs.contains(currentRaw) ? catalogIDs : [currentRaw] + catalogIDs
                            HStack(spacing: 6) {
                                LuttyPicker(
                                    "Preset",
                                    selection: Binding(
                                        get: {
                                            editor.draft.members.first(where: { $0.id == member.id })?.preset ?? member.preset
                                        },
                                        set: { newPresetID in
                                            guard let idx = editor.draft.members.firstIndex(where: { $0.id == member.id }) else { return }
                                            if editor.draft.members[idx].preset != newPresetID {
                                                editor.draft.members[idx].preset = newPresetID
                                                editor.draft.members[idx].settings = [:]
                                                editor.draft.members[idx].stillSettings = nil
                                                editor.draft.members[idx].videoSettings = nil
                                            }
                                        }
                                    ),
                                    choices: pickerIDs.map { .init($0, ExportSet.presetTitle(for: $0)) },
                                    showsTitle: false
                                )
                                .frame(maxWidth: .infinity, alignment: .leading)

                                LuttyPicker(
                                    "Aspect",
                                    selection: Binding(
                                        get: {
                                            let raw = editor.draft.members.first(where: { $0.id == member.id })?.aspect ?? member.aspect
                                            return ExportAspect(rawValue: raw) ?? .set
                                        },
                                        set: { newAspect in
                                            guard let idx = editor.draft.members.firstIndex(where: { $0.id == member.id }) else { return }
                                            editor.draft.members[idx].aspect = newAspect.rawValue
                                        }
                                    ),
                                    choices: [.init(ExportAspect.set, "Set"), .init(ExportAspect.keep, "Keep")],
                                    showsTitle: false
                                )

                                LuttyIconButton(
                                    title: "Move Preset Up",
                                    systemImage: "arrow.up",
                                    detail: "Move preset earlier in the export set."
                                ) {
                                    guard let idx = editor.draft.members.firstIndex(where: { $0.id == member.id }), idx > 0 else { return }
                                    editor.draft.members.swapAt(idx, idx - 1)
                                }
                                .disabled(isFirst)

                                LuttyIconButton(
                                    title: "Move Preset Down",
                                    systemImage: "arrow.down",
                                    detail: "Move preset later in the export set."
                                ) {
                                    guard let idx = editor.draft.members.firstIndex(where: { $0.id == member.id }),
                                          idx + 1 < editor.draft.members.count else { return }
                                    editor.draft.members.swapAt(idx, idx + 1)
                                }
                                .disabled(isLast)

                                LuttyIconButton(
                                    title: "Remove Preset",
                                    systemImage: "trash",
                                    detail: "Remove this preset from the export set.",
                                    role: .destructive
                                ) {
                                    guard editor.draft.members.count > 1,
                                          let idx = editor.draft.members.firstIndex(where: { $0.id == member.id }) else { return }
                                    editor.draft.members.remove(at: idx)
                                }
                                .disabled(editor.draft.members.count <= 1)
                            }
                        }
                    }
                }
                .frame(maxHeight: 240)

                HStack(spacing: LuttyTheme.rowSpacing) {
                    LuttyIconButton(
                        title: "Add Preset",
                        systemImage: "plus",
                        detail: "Add another preset to this export set.",
                        showsTitle: true
                    ) {
                        editor.draft.members.append(ExportSetMember(preset: ExportTarget.posterFrame.rawValue, aspect: "set"))
                    }
                    .disabled(editor.draft.members.count >= ExportSet.maxMemberCount)

                    Spacer(minLength: 4)

                    if let editingID = editor.draft.editingID,
                       let existing = workspace.exportSets.first(where: { $0.id == editingID && !$0.isBuiltIn }) {
                        LuttyIconButton(
                            title: "Delete Set…",
                            systemImage: "trash",
                            detail: "Delete this custom export set.",
                            role: .destructive,
                            showsTitle: true
                        ) {
                            editor.confirmingDelete = true
                        }
                        .confirmationDialog(
                            "Delete \"\(existing.name)\"?",
                            isPresented: $editor.confirmingDelete,
                            titleVisibility: .visible
                        ) {
                            Button("Delete Export Set", role: .destructive) {
                                do {
                                    try workspace.deleteExportSet(existing)
                                    onDeleted(existing)
                                    dismiss()
                                } catch {
                                    editor.errorMessage = FailureText(doing: "delete the export set", error: error).text
                                }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("You can immediately restore this set with Undo after deleting.")
                        }
                    }
                }

                if let errorMessage = editor.errorMessage {
                    LuttyBanner(severity: .warning, message: errorMessage,
                                dismissal: .dismiss { editor.errorMessage = nil })
                }
            }
        }
    }
}

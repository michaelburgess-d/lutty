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
        return filtered.isEmpty ? workspace.exportSets : filtered
    }

    private var selectedSet: ExportSet? {
        if let current = workspace.selectedExportSet, visibleSets.contains(where: { $0.id == current.id }) {
            return current
        }
        return visibleSets.first ?? workspace.selectedExportSet
    }

    var body: some View {
        let selectionBinding = Binding<UUID?>(
            get: { selectedSet?.id },
            set: { workspace.selectedExportSetID = $0 }
        )
        VStack(alignment: .leading, spacing: 8) {
            Text("Exports every preset in the set; the preset chosen above is not used.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let loadError = ExportSetStore.shared.loadError {
                Label(loadError, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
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
                        } catch {
                            workspace.status = error.localizedDescription
                        }
                    }
                }
            }
            if !workspace.exportSets.isEmpty {
                LuttyPicker("Set", selection: selectionBinding,
                            choices: visibleSets.map { .init($0.id as UUID?, $0.name) })
                Toggle("All sets", isOn: $presentation.showAllSets)
                    .font(LuttyTheme.secondaryFont)
                    .optionTooltip(
                        "All Sets",
                        detail: "Show export sets for both photos and videos, rather than only sets matching \(workspace.exportMediaMode.title)."
                    )
            }
            if let set = selectedSet {
                ExportSetMemberBadges(members: set.members)
                let scoped = workspace.exportScopedURLs(for: workspace.exportScope)
                let compatibleOutputs = workspace.exportSetCompatibleOutputCount(set, in: scoped)
                let unavailable = workspace.exportSetUnavailableReason(set, scope: workspace.exportScope)
                let buttonTitle = compatibleOutputs > 0
                    ? "Export Set (\(compatibleOutputs) \(compatibleOutputs == 1 ? "output" : "outputs"))"
                    : "Export Set"
                HStack(spacing: 8) {
                    LuttyIconButton(
                        title: buttonTitle,
                        systemImage: "square.stack.3d.up",
                        detail: unavailable ?? "Queue every compatible preset in \"\(set.name)\" as one group.",
                        showsTitle: true
                    ) {
                        workspace.selectedExportSetID = set.id
                        workspace.exportSelectedSet()
                    }
                    .disabled(unavailable != nil)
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
                    Label(unavailable, systemImage: "exclamationmark.triangle")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let skip = workspace.exportSetSkipSummary(set, in: scoped) {
                    Label(skip, systemImage: "exclamationmark.triangle")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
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

/// Export Set controls embedded inside Batch › Export when the user switches from Single Preset to Export Set.
struct BatchExportSetControls: View {
    @ObservedObject var workspace: Workspace
    let targets: [URL]

    private var selectedSet: ExportSet? { workspace.selectedBatchExportSet }

    var body: some View {
        let selectionBinding = Binding<UUID?>(
            get: { workspace.selectedBatchExportSet?.id },
            set: { workspace.batchExportSetID = $0 }
        )
        let count = targets.count
        VStack(alignment: .leading, spacing: 8) {
            if let loadError = ExportSetStore.shared.loadError {
                Label(loadError, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !workspace.exportSets.isEmpty {
                LuttyPicker("Export Set", selection: selectionBinding,
                            choices: workspace.exportSets.map { .init($0.id as UUID?, $0.name) })
            }
            if let set = selectedSet {
                ExportSetMemberBadges(members: set.members)
                let compatible = count > 0 ? workspace.exportSetCompatibleOutputCount(set, in: targets) : 0
                let allIncompatible = count > 0 && compatible == 0
                if allIncompatible {
                    Label("None of the \(count) selected \(count == 1 ? "item is" : "items are") compatible with \(set.name).",
                          systemImage: "exclamationmark.triangle")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let skip = workspace.exportSetSkipSummary(set, in: targets) {
                    Label(skip, systemImage: "exclamationmark.triangle")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Destination: export-batch/ beside each source (fixed for Batch)")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let example = workspace.batchExampleFilenameLine(for: targets) {
                        Text(example)
                            .font(LuttyTheme.secondaryFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(Workspace.exportCollisionRuleDescription)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    LuttyIconButton(
                        title: count == 0 ? "Export Set" : "Export Set (\(compatible) \(compatible == 1 ? "output" : "outputs"))",
                        systemImage: "square.stack.3d.up",
                        detail: count == 0 ? "Select files to export."
                            : allIncompatible ? "None of the selected files are compatible with \(set.name)."
                            : "Queue every compatible preset in \"\(set.name)\" for the \(count) selected \(count == 1 ? "file" : "files").",
                        shortcut: .exportBatch,
                        prominent: true,
                        showsTitle: true
                    ) {
                        workspace.exportBatchSet()
                    }
                    .disabled(count == 0 || allIncompatible)
                    if !workspace.exportJobs.isEmpty {
                        LuttyIconButton(
                            title: "Export Queue",
                            systemImage: "tray.full",
                            detail: "Open the Export tab to follow the queued exports.",
                            showsTitle: true
                        ) {
                            workspace.page = .export
                        }
                    }
                }
            }
            if count == 0 {
                Text("Select files to export.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
    }
}

/// Queue card showing a grouped Export Set with shared progress and per-output rows.
struct ExportGroupQueueCard: View {
    let summary: ExportGroupSummary
    let jobs: [AppExportJob]
    @ObservedObject var workspace: Workspace
    @StateObject private var disclosure = DisclosureState()

    @MainActor private final class DisclosureState: ObservableObject {
        @Published var expanded = true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    disclosure.expanded.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: disclosure.expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                        Text(summary.name)
                            .font(LuttyTheme.bodyFont.weight(.semibold))
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(summary.name) outputs")
                .accessibilityValue(disclosure.expanded ? "Expanded" : "Collapsed")
                .help(disclosure.expanded ? "Hide individual outputs in this group." : "Show individual outputs in this group.")
                Spacer(minLength: 4)
                Text(summary.statusText)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(summary.failedCount > 0 ? Color.orange : LuttyTheme.secondary)
                    .monospacedDigit()
            }
            ProgressView(value: summary.fraction)
                .accessibilityLabel("\(summary.name) progress")
                .accessibilityValue(summary.statusText)
            let hasRetryable = jobs.contains { ($0.status == .failed || $0.status == .cancelled) && $0.grade != nil }
            if !summary.isFinished || hasRetryable {
                HStack(spacing: 8) {
                    if !summary.isFinished {
                        LuttyIconButton(title: "Cancel Group", systemImage: "xmark", showsTitle: true) {
                            workspace.cancelExportGroup(summary.id)
                        }
                    }
                    if hasRetryable {
                        LuttyIconButton(title: "Retry Failed", systemImage: "arrow.clockwise", showsTitle: true) {
                            workspace.retryFailedInExportGroup(summary.id)
                        }
                    }
                }
            }
            if disclosure.expanded {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(jobs) { job in
                        ExportJobRowView(job: job, workspace: workspace)
                    }
                }
                .padding(.leading, 8)
            }
        }
        .padding(9)
        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 7))
    }
}

/// Shared single export job row used for both standalone queue items and group members.
struct ExportJobRowView: View {
    let job: AppExportJob
    @ObservedObject var workspace: Workspace

    var body: some View {
        let rawOutputs = [job.destination] + (job.coverOutput.map { [$0] } ?? [])
        let shareable = ShareButton.shareableOutputs(finished: job.status == .done, outputs: rawOutputs)
        let hasOutput = !shareable.isEmpty
        VStack(alignment: .leading, spacing: 6) {
            Text(job.destination.lastPathComponent).lineLimit(1).font(LuttyTheme.bodyFont.weight(.semibold))
            let statusLine = job.error ?? job.actualBytes.map {
                "Done · \($0.formatted(.byteCount(style: .file)))"
            } ?? job.status.rawValue.capitalized
            Text(job.userPresetTitle.map { "\($0) · \(statusLine)" } ?? statusLine)
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            if job.status == .done {
                let extras = [
                    job.coverOutput.map { "Cover: \($0.lastPathComponent)" },
                    job.captionSidecarOutput.map { "Caption: \($0.lastPathComponent)" },
                ].compactMap { $0 }
                if !extras.isEmpty {
                    Text(extras.joined(separator: " · "))
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(2)
                }
                ForEach(job.warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            switch job.status {
            case .waiting, .rendering:
                LuttyIconButton(title: "Cancel Export", systemImage: "xmark", showsTitle: true) {
                    workspace.cancelExport(job.id)
                }
            case .failed, .cancelled:
                LuttyIconButton(title: "Retry Export", systemImage: "arrow.clockwise", showsTitle: true) {
                    workspace.retryExport(job.id)
                }
                .disabled(job.grade == nil)
            case .done:
                PhotosExportActions(photos: workspace.photos, url: job.destination, exportID: job.id, jobs: workspace.jobs) {
                    LuttyIconButton(title: "Show in Finder", systemImage: "folder", showsTitle: true) {
                        NSWorkspace.shared.activateFileViewerSelecting([job.destination])
                    }
                    .disabled(!hasOutput)
                    if hasOutput { ShareButton(urls: shareable) }
                }
            }
        }
        .help(job.remaining?.path ?? job.destination.path)
        .contextMenu {
            if let remaining = job.remaining, job.status == .failed {
                Button("Show Remaining File in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([remaining])
                }
            }
            if hasOutput {
                Button("Reveal in Finder", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([job.destination])
                }
                Button("Share…", systemImage: "square.and.arrow.up") { ShareButton.present(urls: shareable) }
                Button("Copy Path", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(job.destination.path, forType: .string)
                }
                if !workspace.postNotes(for: job.source).caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Copy Caption", systemImage: "text.quote") {
                        _ = workspace.copyCaptionToPasteboard(for: job.source)
                    }
                }
            }
        }
    }
}

/// Queue presentation item grouping jobs that share an Export Set `groupID`.
enum ExportQueueDisplayItem: Identifiable {
    case single(AppExportJob)
    case group(id: UUID, jobs: [AppExportJob])

    var id: UUID {
        switch self {
        case let .single(job): job.id
        case let .group(id, _): id
        }
    }

    static func grouped(from jobs: [AppExportJob]) -> [ExportQueueDisplayItem] {
        var items: [ExportQueueDisplayItem] = []
        var seenGroups: Set<UUID> = []
        for job in jobs {
            if let groupID = job.groupID {
                guard seenGroups.insert(groupID).inserted else { continue }
                let members = jobs.filter { $0.groupID == groupID }
                items.append(.group(id: groupID, jobs: members))
            } else {
                items.append(.single(job))
            }
        }
        return items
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
        VStack(alignment: .leading, spacing: 12) {
            Text(editor.draft.editingID == nil ? "New Export Set" : "Edit Export Set")
                .font(.headline)
            if editor.draft.editingBuiltIn {
                Text("Built-in sets are read-only. Saving creates a custom export set.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
            TextField("Export set name", text: $editor.draft.name)
                .textFieldStyle(.roundedBorder)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(editor.draft.members) { member in
                        let currentIndex = editor.draft.members.firstIndex(where: { $0.id == member.id })
                        let isFirst = currentIndex == 0
                        let isLast = currentIndex.map { $0 + 1 >= editor.draft.members.count } ?? true
                        let currentRaw = editor.draft.members.first(where: { $0.id == member.id })?.preset ?? member.preset
                        let catalogIDs = ExportPresetCatalog.all
                            .filter { $0.id != "prototype" && !$0.isLegacyAlias }
                            .map(\.id)
                        let pickerIDs = catalogIDs.contains(currentRaw) ? catalogIDs : [currentRaw] + catalogIDs
                        HStack(spacing: 8) {
                            Picker("Preset", selection: Binding(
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
                            )) {
                                ForEach(pickerIDs, id: \.self) { presetID in
                                    Text(ExportSet.presetTitle(for: presetID)).tag(presetID)
                                }
                            }
                            .labelsHidden()
                            Picker("Aspect", selection: Binding(
                                get: {
                                    let raw = editor.draft.members.first(where: { $0.id == member.id })?.aspect ?? member.aspect
                                    return ExportAspect(rawValue: raw) ?? .set
                                },
                                set: { newAspect in
                                    guard let idx = editor.draft.members.firstIndex(where: { $0.id == member.id }) else { return }
                                    editor.draft.members[idx].aspect = newAspect.rawValue
                                }
                            )) {
                                Text("Set").tag(ExportAspect.set)
                                Text("Keep").tag(ExportAspect.keep)
                            }
                            .labelsHidden()
                            .frame(width: 78)
                            Button {
                                guard let idx = editor.draft.members.firstIndex(where: { $0.id == member.id }), idx > 0 else { return }
                                editor.draft.members.swapAt(idx, idx - 1)
                            } label: {
                                Image(systemName: "arrow.up")
                            }
                            .disabled(isFirst)
                            .accessibilityLabel("Move preset up")
                            .help("Move preset earlier in the export set.")
                            Button {
                                guard let idx = editor.draft.members.firstIndex(where: { $0.id == member.id }),
                                      idx + 1 < editor.draft.members.count else { return }
                                editor.draft.members.swapAt(idx, idx + 1)
                            } label: {
                                Image(systemName: "arrow.down")
                            }
                            .disabled(isLast)
                            .accessibilityLabel("Move preset down")
                            .help("Move preset later in the export set.")
                            Button(role: .destructive) {
                                guard editor.draft.members.count > 1,
                                      let idx = editor.draft.members.firstIndex(where: { $0.id == member.id }) else { return }
                                editor.draft.members.remove(at: idx)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .disabled(editor.draft.members.count <= 1)
                            .accessibilityLabel("Remove preset")
                            .help("Remove this preset from the export set.")
                        }
                    }
                }
            }
            .frame(maxHeight: 240)
            Button {
                editor.draft.members.append(ExportSetMember(preset: ExportTarget.posterFrame.rawValue, aspect: "set"))
            } label: {
                Label("Add Preset", systemImage: "plus")
            }
            .disabled(editor.draft.members.count >= ExportSet.maxMemberCount)
            if let errorMessage = editor.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if let editingID = editor.draft.editingID,
                   let existing = workspace.exportSets.first(where: { $0.id == editingID && !$0.isBuiltIn }) {
                    Button("Delete", role: .destructive) {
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
                                editor.errorMessage = error.localizedDescription
                            }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("You can immediately restore this set with Undo after deleting.")
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(editor.draft.editingBuiltIn ? "Save Copy" : "Save") {
                    do {
                        _ = try workspace.saveExportSet(
                            id: editor.draft.editingID,
                            name: editor.draft.name,
                            members: editor.draft.members
                        )
                        onSaved()
                        dismiss()
                    } catch {
                        editor.errorMessage = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(editor.draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || editor.draft.members.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 460)
    }
}

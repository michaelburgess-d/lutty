import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

struct RecipeControls: View {
    @ObservedObject var workspace: Workspace
    let batch: Bool
    @Environment(\.inspectorPopoverEdge) private var popoverEdge
    @StateObject private var state = FormState()

    private final class FormState: ObservableObject {
        @Published var selectedID: UUID?
        @Published var included: Set<RecipeGroup> = []
        @Published var saving = false
        @Published var autoFrame = false
        @Published var name = ""
        @Published var savedGroups: Set<RecipeGroup> = [.styles, .picture]
    }

    var body: some View {
        let library = workspace.workflow.recipes
        let current = batch ? workspace.workflow.batchRecipe : library.first { $0.id == state.selectedID }
        VStack(alignment: .leading, spacing: 8) {
            // Batch's Apply section names the choice above its controls.
            if !batch { Text("Edit Recipes").font(LuttyTheme.bodyFont.weight(.semibold)) }
            if !library.isEmpty {
                LuttyPicker("Recipe", selection: selection,
                            choices: [.init(nil, "None")] + library.map { .init($0.id, $0.name) })
                if let current {
                    groupChoices(current.groups, selected: groups)
                }
            }
            HStack(spacing: 8) {
                if let current, !batch {
                    LuttyIconMenu(title: "Apply Recipe", systemImage: "checkmark.circle") {
                        Button("Current Media") { apply(current, to: workspace.selection.map { [$0] } ?? []) }
                            .disabled(workspace.selection == nil)
                        // The selection when the current file is in it, otherwise the current file.
                        Button("Selected Media") { apply(current, to: workspace.selectedTargets) }
                            .disabled(workspace.selectedTargets.isEmpty)
                    }
                    .disabled(state.included.isEmpty)
                }
                LuttyIconButton(title: "Save as Recipe", systemImage: "plus.rectangle") {
                    state.name = ""
                    state.autoFrame = false
                    state.savedGroups = [.styles, .picture]
                    state.saving = true
                }
                .disabled(workspace.selection == nil)
                .popover(isPresented: $state.saving, arrowEdge: popoverEdge) { saveForm }
                LuttyIconMenu(title: "Manage Recipes", systemImage: "ellipsis.circle") {
                    Button("Import Recipe…", action: importRecipe)
                    if let current {
                        Button("Export Recipe…") { exportRecipe(current) }
                        Button("Remove Recipe", role: .destructive) { workspace.workflow.removeRecipe(current.id) }
                    }
                }
            }
        }
    }

    private func groupChoices(_ supported: Set<RecipeGroup>, selected: Binding<Set<RecipeGroup>>) -> some View {
        ForEach(RecipeGroup.allCases.filter { supported.contains($0) }, id: \.self) { group in
            Toggle(group.title, isOn: Binding(get: {
                selected.wrappedValue.contains(group)
            }, set: { isOn in
                if isOn { selected.wrappedValue.insert(group) }
                else { selected.wrappedValue.remove(group) }
            }))
        }
    }

    private var selection: Binding<UUID?> {
        Binding(get: {
            batch ? workspace.workflow.selectedBatchRecipeID : state.selectedID
        }, set: { value in
            if batch {
                workspace.workflow.selectBatchRecipe(value)
            } else {
                state.selectedID = value
                state.included = workspace.workflow.recipes.first { $0.id == value }?.groups ?? []
            }
        })
    }

    private var groups: Binding<Set<RecipeGroup>> {
        batch ? Binding(get: { workspace.workflow.batchRecipeGroups }, set: { workspace.workflow.batchRecipeGroups = $0 })
            : $state.included
    }

    private var saveForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Save Edit Recipe").font(LuttyTheme.sectionFont)
            TextField("Name", text: $state.name)
            groupChoices(Set(RecipeGroup.allCases), selected: $state.savedGroups)
            if state.savedGroups.contains(.crop) {
                Toggle("Run Auto Frame on each file", isOn: $state.autoFrame)
            }
            HStack {
                LuttyIconButton(title: "Cancel", systemImage: "xmark", role: .cancel, showsTitle: true) { state.saving = false }
                Spacer()
                LuttyIconButton(title: "Save Recipe", systemImage: "checkmark", prominent: true,
                                showsTitle: true, action: saveRecipe)
                    .keyboardShortcut(.defaultAction)
                    .disabled(state.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.savedGroups.isEmpty)
            }
        }
        .luttyFormControls()
        .background(LuttyTheme.inspector)
        .frame(width: 240)
        .padding()
    }

    private func saveRecipe() {
        do {
            let recipe = try PortableEditRecipe(name: state.name, grade: workspace.grade, groups: state.savedGroups, autoFrame: state.autoFrame)
            workspace.workflow.saveRecipe(recipe)
            selection.wrappedValue = recipe.id
            state.saving = false
        } catch {
            workspace.reportWorkflowStatus(error.localizedDescription)
        }
    }

    private func apply(_ recipe: PortableEditRecipe, to targets: Set<URL>) {
        let groups = state.included
        Task { await workspace.applySavedRecipe(recipe, groups: groups, targets: targets) }
    }

    private static let importSizeLimit = 4 * 1024 * 1024

    private func importRecipe() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let limit = Self.importSizeLimit
            let data = try handle.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else {
                throw LuttyError.message("The edit recipe exceeds the 4 MiB limit.")
            }
            let recipe = try JSONDecoder().decode(PortableEditRecipe.self, from: data)
            guard (1...PortableEditRecipe.currentVersion).contains(recipe.version), !recipe.groups.isEmpty else {
                throw LuttyError.message("This file has no supported edit recipe.")
            }
            workspace.workflow.saveRecipe(recipe)
            selection.wrappedValue = recipe.id
        } catch {
            workspace.reportWorkflowStatus(error.localizedDescription)
        }
    }

    private func exportRecipe(_ recipe: PortableEditRecipe) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = recipe.name.replacingOccurrences(of: "/", with: "-") + ".lutty-recipe.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(recipe).write(to: url, options: .atomic)
            workspace.reportWorkflowStatus("Saved \(url.lastPathComponent).")
        } catch {
            workspace.reportWorkflowStatus(error.localizedDescription)
        }
    }
}

/// Paste Edits Special: a tick for each copied group, with what it would replace on the targets. Crop, Audio and
/// Text start unticked, as in a plain paste.
struct PasteSpecialSheet: View {
    @ObservedObject var workspace: Workspace
    let request: EditClipboard.SpecialRequest
    @StateObject private var form: FormState

    private final class FormState: ObservableObject {
        @Published var selected: Set<RecipeGroup>

        init(selected: Set<RecipeGroup>) {
            self.selected = selected
        }
    }

    init(workspace: Workspace, request: EditClipboard.SpecialRequest) {
        self.workspace = workspace
        self.request = request
        _form = StateObject(wrappedValue: FormState(selected: request.selected))
    }

    var body: some View {
        let count = request.targets.count
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste Edits Special").font(LuttyTheme.sectionFont)
            Text("Paste \(request.sourceTitle.map { "the edits of " + $0 } ?? "the copied edits") onto \(count) " +
                 "item\(count == 1 ? "" : "s"). Cuts, moments and retouch spots are never pasted.")
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(request.offered, id: \.self) { group in
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(group.title, isOn: Binding(get: { form.selected.contains(group) }, set: { isOn in
                        if isOn { form.selected.insert(group) } else { form.selected.remove(group) }
                    }))
                    .accessibilityHint(EditClipboard.detail(group, request: request))
                    Text(EditClipboard.detail(group, request: request))
                        .accessibilityHidden(true)
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 20)
                }
                .disabled(group == .audio && request.stills == count)
            }
            HStack {
                LuttyIconButton(title: "Cancel", systemImage: "xmark", role: .cancel, showsTitle: true) {
                    EditClipboard.shared.special = nil
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                LuttyIconButton(title: "Paste", systemImage: "doc.on.clipboard", prominent: true, showsTitle: true) {
                    workspace.completePasteSpecial(request, groups: form.selected)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(form.selected.intersection(request.offered).isEmpty)
            }
        }
        .luttyFormControls()
        .padding(16)
        .frame(width: 380)
        .background(LuttyTheme.inspector)
    }
}

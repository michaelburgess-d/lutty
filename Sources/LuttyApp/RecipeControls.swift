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
        let counts = workspace.fileScopeCounts
        let saveAvailability = ActionAvailability.when(
            workspace.selection != nil,
            item: "Save Recipe…",
            requirement: "open or select a file first"
        )
        let currentAvailability = FileScopeLabel.availability(for: .current, counts: counts)
        let selectedAvailability = FileScopeLabel.availability(for: .selected, counts: counts)
        let shownAvailability = FileScopeLabel.availability(for: .shown, counts: counts)
        let pickedAvailability = FileScopeLabel.availability(for: .picked, counts: counts)
        let folderAvailability = FileScopeLabel.availability(for: .wholeFolder, counts: counts)
        let folderTitle = "\(FileScopeLabel.wholeFolder) (\(counts.total))"

        VStack(alignment: .leading, spacing: 8) {
            if library.isEmpty && !batch {
                LuttyEmptyState(
                    "Recipes save styles, adjustments, framing, audio and text together, to reuse or share.",
                    systemImage: "doc.text"
                ) {
                    HStack(spacing: 8) {
                        LuttyIconButton(
                            title: "Save Recipe…",
                            systemImage: "plus.rectangle",
                            detail: saveAvailability.tooltip(whenEnabled: "Saves this file's edits as a reusable recipe."),
                            showsTitle: true
                        ) {
                            beginSaveForm()
                        }
                        .disabled(saveAvailability.isDisabled)
                        .popover(isPresented: $state.saving, arrowEdge: popoverEdge) { saveForm }

                        LuttyIconButton(
                            title: "Import Recipe…",
                            systemImage: "square.and.arrow.down",
                            detail: "Imports a saved .lutty-recipe.json file into your Recipes list.",
                            showsTitle: true,
                            action: importRecipe
                        )
                    }
                }
            } else {
                if !library.isEmpty {
                    LuttyPicker("Recipe", selection: selection,
                                choices: [.init(nil, "None")] + library.map { .init($0.id, $0.name) })
                }
                HStack(spacing: 8) {
                    if let current, !batch {
                        let applyAvailability = ActionAvailability.when(
                            !state.included.isEmpty,
                            item: "Apply",
                            requirement: "tick at least one group first"
                        )
                        LuttyTitleMenu(
                            "Apply",
                            systemImage: "checkmark.circle",
                            detail: applyAvailability.tooltip(whenEnabled: "Applies the selected recipe groups. ⌘Z restores them."),
                            accessibilityLabel: "Apply Recipe"
                        ) {
                            Button(currentAvailability.inlineLabel(FileScopeLabel.currentFile)) {
                                apply(current, to: workspace.selection.map { [$0] } ?? [])
                            }
                            .disabled(currentAvailability.isDisabled)
                            .help(currentAvailability.menuHelpTag ?? "Apply this recipe to the current file.")

                            Button(selectedAvailability.inlineLabel(FileScopeLabel.selectedFiles(counts.selected))) {
                                apply(current, to: workspace.batchSelection)
                            }
                            .disabled(selectedAvailability.isDisabled)
                            .help(selectedAvailability.menuHelpTag ?? "Apply this recipe to the selected files.")

                            Button(shownAvailability.inlineLabel(FileScopeLabel.shownFiles(counts.shown, of: counts.total))) {
                                apply(current, to: Set(workspace.visibleMedia))
                            }
                            .disabled(shownAvailability.isDisabled)
                            .help(shownAvailability.menuHelpTag ?? "Apply this recipe to every shown file.")

                            Button(pickedAvailability.inlineLabel(FileScopeLabel.pickedFiles(counts.picked))) {
                                let picked = Set(workspace.media.filter { workspace.workflow.mark(for: $0) == .pick })
                                apply(current, to: picked)
                            }
                            .disabled(pickedAvailability.isDisabled)
                            .help(pickedAvailability.menuHelpTag ?? "Apply this recipe to every file marked Pick.")

                            Button(folderAvailability.inlineLabel(folderTitle)) {
                                apply(current, to: Set(workspace.media))
                            }
                            .disabled(folderAvailability.isDisabled)
                            .help(folderAvailability.menuHelpTag ?? "Apply this recipe to every file in the folder.")
                        }
                        .fixedSize()
                        .disabled(applyAvailability.isDisabled)
                    }
                    LuttyIconButton(
                        title: "Save Recipe…",
                        systemImage: "plus.rectangle",
                        detail: saveAvailability.tooltip(whenEnabled: "Saves this file's edits as a reusable recipe."),
                        showsTitle: true
                    ) {
                        beginSaveForm()
                    }
                    .disabled(saveAvailability.isDisabled)
                    .popover(isPresented: $state.saving, arrowEdge: popoverEdge) { saveForm }

                    LuttyTitleMenu(
                        "Recipes",
                        systemImage: "ellipsis.circle",
                        detail: "Import, export or remove saved edit recipes.",
                        accessibilityLabel: "Manage Recipes"
                    ) {
                        Button("Import Recipe…", action: importRecipe)
                        if let current {
                            Button("Export Recipe…") { exportRecipe(current) }
                            Divider()
                            Button("Remove Recipe", role: .destructive) { workspace.workflow.removeRecipe(current.id) }
                        }
                    }
                    .fixedSize()
                }
                if let current {
                    let supported = current.groups
                    let selectedCount = groups.wrappedValue.intersection(supported).count
                    if batch {
                        LuttyDisclosure("Groups to Apply", id: "batch.recipes.groups",
                                        detail: "\(selectedCount) of \(supported.count)",
                                        level: .group) {
                            groupChoices(supported, selected: groups)
                        }
                    } else {
                        LuttyDisclosure("Groups to Apply", id: "styles.recipes.groups",
                                        detail: "\(selectedCount) of \(supported.count)",
                                        level: .group) {
                            groupChoices(supported, selected: groups)
                        }
                    }
                }
            }
        }
        .onAppear {
            workspace.workflow.reloadRecipes()
        }
    }

    private func beginSaveForm() {
        state.name = ""
        state.autoFrame = false
        state.savedGroups = [.styles, .picture]
        state.saving = true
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
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark",
                    detail: "Close without saving an edit recipe.",
                    role: .cancel,
                    showsTitle: true
                ) { state.saving = false }
                Spacer()
                LuttyIconButton(title: "Save Recipe", systemImage: "checkmark",
                                detail: "Save the selected edit groups as a reusable edit recipe.",
                                prominent: true,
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
            workspace.succeeded(doing: "save the recipe")
            selection.wrappedValue = recipe.id
            state.saving = false
        } catch {
            workspace.report(error, doing: "save the recipe")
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
            workspace.succeeded(doing: "import the recipe")
            selection.wrappedValue = recipe.id
        } catch {
            workspace.report(error, doing: "import the recipe", unaffected: "Your recipes are unchanged.")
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
            workspace.succeeded(doing: "export the recipe")
            workspace.reportWorkflowStatus("Saved \(url.lastPathComponent).")
        } catch {
            workspace.report(error, doing: "export the recipe", unaffected: "It is still saved in Lutty.")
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
                 "item\(count == 1 ? "" : "s"). Cuts and moments are never pasted; retouch spots and strokes are optional below.")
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
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark",
                    detail: "Close without pasting copied edits.",
                    role: .cancel,
                    showsTitle: true
                ) {
                    EditClipboard.shared.special = nil
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                LuttyIconButton(
                    title: "Paste",
                    systemImage: "doc.on.clipboard",
                    detail: "Apply the selected copied edit groups to the target items.",
                    prominent: true,
                    showsTitle: true
                ) {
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

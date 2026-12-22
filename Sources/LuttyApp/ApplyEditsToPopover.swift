import CoreImage
import Foundation
import LuttyCore
import SwiftUI

// MARK: - Live Custom Style Thumbnail Renderer (Plan 115 §2.1)

/// Renders live current-frame preview thumbnails for saved `CustomAdjustmentStyle` tiles off the main actor,
/// caching by photo revision + style ID + updatedAt.
actor CustomStyleThumbnailRenderer {
    static let shared = CustomStyleThumbnailRenderer()

    private lazy var engine = GradeEngine()
    private let cache = NSCache<NSString, CGImage>()
    private var lastGeneration = 0
    /// The photo as every tile uses it, so a grid of tiles reduces the full picture once.
    private var reducedPhoto: (key: String, bitmap: CGImage)?

    init() {
        cache.totalCostLimit = 6 * 1024 * 1024
    }

    func resetIfNeeded(generation: Int) {
        guard generation > lastGeneration else { return }
        lastGeneration = generation
        cache.removeAllObjects()
        reducedPhoto = nil
    }

    func image(
        for style: CustomAdjustmentStyle,
        generation: Int,
        photo: StyleThumbnailRenderer.Photo?,
        fallbackBase: CGImage?,
        availableStyles: [String: Cube]
    ) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        resetIfNeeded(generation: generation)

        let sourceKey: String = if let photo {
            "\(photo.revision)|\(photo.input.rawValue)|\(photo.rendering.rawValue)|\(photo.technicalLook?.id.uuidString ?? "none")"
        } else {
            "sample"
        }
        let stamp = Int(style.updatedAt.timeIntervalSinceReferenceDate.rounded())
        let cacheKey = "\(sourceKey)/\(style.id.uuidString)/\(stamp)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached
        }

        let sourceCI: CIImage
        let sourceScale: CGFloat
        if let photo {
            let size = photo.image.extent.size
            guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite else {
                return fallbackBase
            }
            let bitmap: CGImage
            if let reducedPhoto, reducedPhoto.key == sourceKey {
                bitmap = reducedPhoto.bitmap
            } else {
                let resized = PreviewMedia.scaled(photo.image, longEdge: 220)
                guard let reduced = engine.context.createCGImage(
                    resized,
                    from: resized.extent,
                    format: .RGBA8,
                    colorSpace: GradeEngine.sRGB
                ) else { return fallbackBase }
                bitmap = reduced
                reducedPhoto = (sourceKey, reduced)
            }
            sourceCI = CIImage(cgImage: bitmap)
            sourceScale = min(1, max(sourceCI.extent.width / size.width, sourceCI.extent.height / size.height))
        } else if let fallbackBase {
            sourceCI = CIImage(cgImage: fallbackBase)
            sourceScale = 1
        } else {
            return nil
        }

        var grade = Grade()
        grade.autoMode = .off
        if let photo {
            grade.input = photo.input
            grade.rendering = photo.rendering
            grade.technicalLook = photo.technicalLook
        }
        if style.isAdjustmentsOnly {
            grade.picture = style.adjustments.withoutVignette
        } else {
            var layers = style.makeBaseLayers()
            let extraAdj = style.adjustments.withoutVignette
            if extraAdj != PictureAdjustments(),
               !layers.isEmpty,
               !layers.contains(where: { $0.hasEffectiveAdjustments }) {
                layers[layers.count - 1].adjustments = extraAdj
            }
            grade.styleLayers = layers
            for layer in layers {
                if let key = layer.styleKey, let cube = availableStyles[key] {
                    grade.layerStyles[key] = cube
                }
            }
        }

        let rendered = engine.render(sourceCI, with: grade, sourceScale: sourceScale)
        guard !rendered.extent.isNull, !rendered.extent.isEmpty,
              let cg = engine.context.createCGImage(
                rendered,
                from: rendered.extent,
                format: .RGBA8,
                colorSpace: GradeEngine.sRGB
              ) else {
            return fallbackBase
        }
        cache.setObject(cg, forKey: cacheKey, cost: cg.bytesPerRow * cg.height)
        return cg
    }
}

// MARK: - Unified Transfer Engine Popover (`Apply Edits to…`, Plan 115 §2.2)

enum ApplyEditsTargetScope: String, CaseIterable, Identifiable {
    case selected
    case shown
    case picked
    case folder

    var id: Self { self }
}

/// Unified transfer popover launched from `Styles › Look › Apply Edits to…` (Plan 115 §2.2).
/// Shares the exact `RecipeGroup` checklist (including v10 `.source` `"Source Profile"`) and UXP-5 multi-file scopes,
/// with a single primary apply button and a secondary `"Save as Recipe…"` action.
struct ApplyEditsToPopover: View {
    @ObservedObject var workspace: Workspace
    let onDismiss: () -> Void
    @StateObject private var form = FormState()

    @MainActor
    private final class FormState: ObservableObject {
        @Published var scope: ApplyEditsTargetScope = .selected
        @Published var selectedGroups: Set<RecipeGroup> = [.styles, .picture]
        @Published var savingRecipe = false
        @Published var recipeName = ""
        @Published var errorMessage: String?
    }

    private var offeredGroups: [RecipeGroup] {
        RecipeGroup.allCases.filter { group in
            switch group {
            case .audio: workspace.isVideo
            case .match: workspace.grade.shotMatch != nil
            case .retouch: !workspace.grade.retouch.isEmpty || !workspace.grade.retouchOperations.isEmpty
            case .styles, .picture, .crop, .auto, .text, .source: true
            }
        }
    }

    private func targetURLs(for scope: ApplyEditsTargetScope) -> Set<URL> {
        var set: Set<URL> = switch scope {
        case .selected: workspace.selectedTargets
        case .shown: Set(workspace.visibleMedia)
        case .picked: Set(workspace.media.filter { workspace.workflow.mark(for: $0) == .pick })
        case .folder: Set(workspace.media)
        }
        if let current = workspace.selection {
            set.remove(current)
        }
        return set
    }

    private func scopeTitle(_ scope: ApplyEditsTargetScope) -> String {
        let counts = workspace.fileScopeCounts
        return switch scope {
        case .selected: FileScopeLabel.selectedFiles(counts.selected)
        case .shown: FileScopeLabel.shownFiles(counts.shown, of: counts.total)
        case .picked: FileScopeLabel.pickedFiles(counts.picked)
        case .folder: "\(FileScopeLabel.wholeFolder) (\(counts.total))"
        }
    }

    private func scopeShortLabel(_ scope: ApplyEditsTargetScope, targetCount: Int) -> String {
        let noun = targetCount == 1 ? "File" : "Files"
        return switch scope {
        case .selected: "\(targetCount) Selected \(noun)"
        case .shown: "\(targetCount) Shown \(noun)"
        case .picked: "\(targetCount) Picked \(noun)"
        case .folder: "\(targetCount) Folder \(noun)"
        }
    }

    private var activeGroups: Set<RecipeGroup> {
        form.selectedGroups.intersection(offeredGroups)
    }

    private var scopeDisabledReason: String? {
        let targets = targetURLs(for: form.scope)
        guard targets.isEmpty else { return nil }
        let counts = workspace.fileScopeCounts
        switch form.scope {
        case .selected:
            return "Select another file; this one is the source."
        case .shown:
            return counts.total <= 1 ? "Add more files to the folder first." : "Clear filters to show other files."
        case .picked:
            return "Mark other files as Pick first."
        case .folder:
            return "Add more files to the folder first."
        }
    }

    var body: some View {
        let targets = targetURLs(for: form.scope)
        let groups = activeGroups
        let groupCount = groups.count
        let groupWord = groupCount == 1 ? "Group" : "Groups"
        let applyTitle = targets.isEmpty
            ? "Apply \(groupCount) \(groupWord)"
            : "Apply \(groupCount) \(groupWord) to \(scopeShortLabel(form.scope, targetCount: targets.count))"
        let canApply = workspace.selection != nil && !groups.isEmpty && !targets.isEmpty && !EditClipboard.shared.applying

        VStack(alignment: .leading, spacing: 10) {
            Text("Apply Edits to…")
                .font(LuttyTheme.sectionFont)

            Text("Copies the ticked edit groups from this file onto other files in one undoable step.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            LuttyPicker(
                "Target",
                selection: $form.scope,
                choices: ApplyEditsTargetScope.allCases.map { .init($0, scopeTitle($0)) },
                showsTitle: true
            )
            .accessibilityIdentifier("lutty.styles.applyEditsTo.scope")

            VStack(alignment: .leading, spacing: 5) {
                Text("Edit Groups")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)

                ForEach(offeredGroups, id: \.self) { group in
                    Toggle(group.title, isOn: Binding(
                        get: { form.selectedGroups.contains(group) },
                        set: { on in
                            form.errorMessage = nil
                            if on { form.selectedGroups.insert(group) } else { form.selectedGroups.remove(group) }
                        }
                    ))
                    .font(LuttyTheme.secondaryFont)
                    .optionTooltip(group.title, detail: group.summary)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }

            if let reason = scopeDisabledReason {
                LuttyRowNote(reason)
            } else if groups.isEmpty {
                LuttyRowNote("Tick at least one edit group to apply.")
            }

            if form.savingRecipe {
                VStack(alignment: .leading, spacing: 6) {
                    LuttyFormRow("Recipe Name", field: true) {
                        TextField("My Edit Recipe", text: $form.recipeName)
                            .frame(width: 190)
                            .onChange(of: form.recipeName) { _, _ in form.errorMessage = nil }
                    }
                    HStack(spacing: 8) {
                        LuttyIconButton(
                            title: "Cancel",
                            systemImage: "xmark",
                            detail: "Cancel saving as a recipe.",
                            role: .cancel,
                            showsTitle: true
                        ) {
                            form.savingRecipe = false
                            form.errorMessage = nil
                        }
                        Spacer(minLength: 4)
                        LuttyIconButton(
                            title: "Save Recipe",
                            systemImage: "checkmark",
                            detail: "Save these ticked groups into your app-wide Edit Recipes library.",
                            prominent: true,
                            showsTitle: true
                        ) {
                            saveAsRecipe()
                        }
                        .disabled(form.recipeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || groups.isEmpty)
                    }
                }
                .padding(8)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            }

            if let errorMessage = form.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.error)
                    .fixedSize(horizontal: false, vertical: true)
            }

            LuttyDivider()

            HStack(spacing: 8) {
                if !form.savingRecipe {
                    LuttyIconButton(
                        title: "Save as Recipe…",
                        systemImage: "plus.rectangle",
                        detail: "Save the ticked edit groups as a reusable Edit Recipe.",
                        showsTitle: true
                    ) {
                        form.recipeName = ""
                        form.errorMessage = nil
                        form.savingRecipe = true
                    }
                    .disabled(workspace.selection == nil || groups.isEmpty)
                }

                Spacer(minLength: 4)

                LuttyIconButton(
                    title: applyTitle,
                    systemImage: "checkmark.circle",
                    detail: scopeDisabledReason ?? "Apply the ticked groups to the chosen scope. ⌘Z restores them.",
                    prominent: true,
                    showsTitle: true
                ) {
                    applyNow(groups: groups, targets: targets)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canApply)
                .accessibilityIdentifier("lutty.styles.applyEditsTo.apply")
            }
        }
        .luttyFormControls()
        .padding(14)
        .frame(width: 340, alignment: .leading)
        .onAppear {
            form.selectedGroups = Set([.styles, .picture]).intersection(offeredGroups)
            if targetURLs(for: .selected).isEmpty {
                if !targetURLs(for: .picked).isEmpty {
                    form.scope = .picked
                } else if !targetURLs(for: .shown).isEmpty {
                    form.scope = .shown
                } else {
                    form.scope = .folder
                }
            }
        }
    }

    private func applyNow(groups: Set<RecipeGroup>, targets: Set<URL>) {
        let grade = workspace.grade
        let scope = form.scope
        onDismiss()
        Task {
            do {
                let recipe = try await Task.detached(priority: .userInitiated) {
                    try PortableEditRecipe(copyingEditsFrom: grade, groups: groups)
                }.value
                let label: String = switch scope {
                case .selected: "Apply Edits to Selected"
                case .shown: "Apply Edits to Shown"
                case .picked: "Apply Edits to Picked"
                case .folder: "Apply Edits to Folder"
                }
                await workspace.applyCopiedEdits(recipe, groups: groups, to: targets, label: label)
            } catch {
                workspace.reportWorkflowStatus(error.localizedDescription)
            }
        }
    }

    private func saveAsRecipe() {
        let name = form.recipeName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            let recipe = try PortableEditRecipe(name: name, grade: workspace.grade, groups: activeGroups, autoFrame: false)
            workspace.workflow.saveRecipe(recipe)
            workspace.reportWorkflowStatus("Saved recipe “\(recipe.name)”.")
            form.savingRecipe = false
            onDismiss()
        } catch {
            form.errorMessage = error.localizedDescription
        }
    }
}

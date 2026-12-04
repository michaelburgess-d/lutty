import LuttyCore
import SwiftUI

struct BatchPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var automation: AutomationWorkspace

    init(workspace: Workspace) {
        self.workspace = workspace
        self.automation = workspace.automation
    }

    var body: some View {
        Text("\(workspace.batchSelection.count) of \(workspace.media.count) in Batch")
            .font(LuttyTheme.secondaryFont).foregroundStyle(.secondary)
        currentAsset
        PhotosImportControl(workspace: workspace, forBatch: true) {
            LuttyIconButton(title: "Select All", systemImage: "checklist") { workspace.batchSelection = Set(workspace.media) }
                .disabled(workspace.media.isEmpty)
            LuttyIconButton(title: "Open Folder", systemImage: "folder", shortcut: .openFolder, action: workspace.openFolder)
        }
        AutomationBatchControls(workspace: workspace, automation: automation)
        if automation.batchWorkflow == nil {
            RecipeControls(workspace: workspace, batch: true)
            if workspace.workflow.batchRecipe == nil {
                sharedAdjustments
            }
        }
        LuttyPicker("Preset", selection: $workspace.batchTarget, choices: ExportTarget.allCases.map { .init($0, $0.title) })
        if workspace.batchTarget == .custom {
            let selected = workspace.batchSelection
            CustomExportControls(settings: $workspace.batchCustomExport,
                                 showsStill: selected.isEmpty || selected.contains(where: GradeEngine.isStill),
                                 showsVideo: selected.isEmpty || selected.contains(where: GradeEngine.isVideo))
        }
        Text("Saves to export-batch/ alongside each source.")
            .font(LuttyTheme.secondaryFont).foregroundStyle(.secondary)
        HStack(spacing: 8) {
            LuttyIconButton(title: "Export Batch", systemImage: "square.and.arrow.up", shortcut: .exportBatch,
                            prominent: true, showsTitle: true, action: workspace.exportBatch)
                .disabled(workspace.batchSelection.isEmpty || automation.running ||
                    (automation.batchWorkflow != nil ? !automation.canEdit :
                        (workspace.workflow.batchRecipe != nil && workspace.workflow.batchRecipeGroups.isEmpty)))
            if !workspace.exportJobs.isEmpty {
                LuttyIconButton(title: "Export Queue", systemImage: "list.bullet.clipboard", showsTitle: true) {
                    workspace.page = .export
                }
            }
        }
    }

    /// The asset in the preview and whether it is in the Batch, with the same toggle as its check in the browser.
    @ViewBuilder
    private var currentAsset: some View {
        if let current = workspace.selection {
            let member = workspace.batchSelection.contains(current)
            HStack(spacing: 8) {
                Image(systemName: "eye.fill").foregroundStyle(LuttyTheme.secondary).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(workspace.mediaTitle(current)).lineLimit(1).truncationMode(.middle)
                    Text(member ? "Current, in Batch" : "Current, not in Batch")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                LuttyIconButton(title: member ? "Remove Current from Batch" : "Add Current to Batch",
                                systemImage: member ? "minus.circle" : "plus.circle",
                                detail: "Change whether the asset in the preview is in the Batch.") {
                    workspace.toggleBatchMembership(current, visible: workspace.batchVisibleMedia, extends: false)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.batch.current")
        }
    }

    @ViewBuilder
    private var sharedAdjustments: some View {
        LuttyPicker("Style", selection: $workspace.batchStyle, choices: [
            .init("", "Each file’s edits"), .init("current", "Current style and layers"), .init("original", "Original"),
        ] + workspace.styleLayerChoices.map { .init($0.id, $0.title) })
        if !["", "current", "original"].contains(workspace.batchStyle) {
            Slider(value: $workspace.batchStyleStrength, in: 0...1) { Text("Strength") }
                .sliderReset("Batch Style Strength", value: $workspace.batchStyleStrength, to: 1)
        }
        Toggle("Apply shared Picture settings", isOn: $workspace.batchApplyPicture)
        if workspace.batchApplyPicture {
            LuttyIconButton(title: "Copy Current Picture Settings", systemImage: "doc.on.doc") {
                workspace.batchPicture = workspace.grade.picture
            }
                .disabled(workspace.selection == nil)
            PictureAdjustmentControls(adjustments: $workspace.batchPicture)
        }
    }
}

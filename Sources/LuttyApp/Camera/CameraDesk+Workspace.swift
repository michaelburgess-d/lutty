import Foundation
import LuttyCore
import LuttyProject

/// Where the desk hands over to the rest of Lutty.
extension CameraDesk {
    /// Puts imported files in the open project, or in a new one, with the chosen look and crop as ordinary edits.
    /// `problem` is what went wrong with the others.
    func openInLutty(_ imports: [DeskDelivery.Import], problem: String?) async {
        let files = imports.map(\.file.standardizedFileURL)
        let keepsAuto = !hasChosenAuto
        leave()
        if let kind = workspace.projectSession.activeProject?.kind, kind == .mediaEdit || kind == .reel {
            await workspace.addAndWait(files, preservingOrder: true)
        } else {
            await workspace.createProject(kind: .mediaEdit, mediaURLs: files)
        }
        // A project the person chose not to close stays as it was.
        guard let first = files.first(where: workspace.media.contains) else {
            workspace.status = "Not opened. \(files.count == 1 ? "The picture is" : "The pictures are") in \(files[0].deletingLastPathComponent().path)."
            return
        }
        workspace.page = .looks
        workspace.select(first)
        apply(imports, keepsAuto: keepsAuto)
        if let problem { workspace.status = problem }
    }

    private func apply(_ imports: [DeskDelivery.Import], keepsAuto: Bool) {
        func edit(_ label: String, _ scope: EditScope, _ change: (inout Grade, DeskRecipe) -> Void) {
            var changes: [EditHistoryChange] = [], grades: [URL: Grade] = [:]
            for item in imports {
                let file = item.file.standardizedFileURL
                guard workspace.media.contains(file) else { continue }
                let before = workspace.resolvedGrade(for: file)
                var after = before
                change(&after, item.recipe)
                let entry = EditHistoryChange(media: file, before: before, after: after)
                guard entry.inferredScope != nil else { continue }
                changes.append(entry)
                grades[file] = after
            }
            if !changes.isEmpty { workspace.applyGradeChanges(changes, grades: grades, label: label, scope: scope) }
        }
        edit("Apply Camera Desk Look", .styles) { grade, recipe in
            if let cube = recipe.look.cube, let token = workspace.styleToken(cube) {
                grade.look = nil
                grade.styleLayers = [StyleLayerDecision(name: cube.title, styleKey: token, strength: 1, enabled: true, mask: .whole)]
                if cube.kind != .stock { grade.layerStyles[token] = cube }
            }
            // Without a choice of the person's own, the project's default for this file stands.
            if !keepsAuto { grade.autoMode = recipe.auto ? .auto : .off }
        }
        edit("Apply Camera Desk Crop", .picture) { grade, recipe in
            guard recipe.crop != .none else { return }
            grade.crop = recipe.grade(input: .display).crop
            grade.cropRectangle = recipe.cropArea
        }
    }

    /// Opens Record with the camera chosen as the webcam. Record belongs to Composite projects.
    func openRecord(_ deviceID: String) {
        leave()
        let workspace = workspace
        Task {
            if workspace.projectSession.activeProject?.kind != .composite {
                await workspace.createProject(kind: .composite)
            }
            guard workspace.projectSession.activeProject?.kind == .composite else { return }
            workspace.record.section = .capture
            workspace.page = .record
            workspace.record.refreshDevices()
            if workspace.record.cameras.contains(where: { $0.id == deviceID }) { workspace.record.cameraID = deviceID }
        }
    }
}

import Foundation
import LuttyCamera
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
        // Held so Save As or Copy Media In cannot load the media again while these files are being added.
        await workspace.withProjectTransition {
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
            if let problem {
                workspace.report(FailureText(doing: DeskDestination.openInLutty.doing(count: nil), unaffected: "The others are open.",
                                             reason: problem))
            }
        }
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

// MARK: - Failures

extension FailureText {
    /// For the camera's errors. The code in its reply goes to Details, and the step it refused stays in the words.
    static func camera(_ error: any Error, doing: String, unaffected: String? = nil) -> FailureText {
        switch error as? CameraError {
        case .refused(let step, _): FailureText(doing: doing, unaffected: unaffected, reason: "The camera refused \(step).", details: "\(error)")
        case .shutterDidNotFire(let reason): FailureText(doing: doing, unaffected: unaffected, reason: reason)
        default: FailureText(doing: doing, unaffected: unaffected, error: error)
        }
    }

    /// `loggedReason(for:doing:)` for the camera's errors, for a state on screen that says what failed by itself.
    static func cameraReason(for error: any Error, doing: String) -> String {
        let reason = loggedReason(for: error, doing: doing)
        guard case .refused(let step, _) = error as? CameraError else { return reason }
        return "The camera refused \(step)."
    }
}

extension DeskDestination {
    /// The delivery as `FailureText` names it. Nil: some of the pictures got there and some did not.
    func doing(count: Int?) -> String {
        let what = count.map { $0 > 1 ? "the pictures" : "the picture" } ?? "every picture"
        return switch self {
        case .whatsApp, .whatsAppHD, .instagramPost, .instagramStory: "copy \(what)"
        case .share: "share \(what)"
        case .photos: "save \(what) to Photos"
        case .importFiles: "import \(what)"
        case .openInLutty: "open \(what) in Lutty"
        }
    }
}

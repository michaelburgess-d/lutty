import Foundation
import LuttyCamera
import LuttyCore
import LuttyProject

/// Where the desk hands over to the rest of Lutty.
extension CameraDesk {
    /// Puts imported files in the open project, or in a new one, with the chosen look and crop as ordinary edits.
    /// `problem` is what went wrong with the others.
    func openInLutty(_ imports: [DeskDelivery.Import], problem: String?) async {
        let keepsAuto = !hasChosenAuto
        leave()
        // Held so Save As or Copy Media In cannot load the media again while these files are being added.
        await workspace.withProjectTransition {
            guard let first = await add(imports) else { return }
            workspace.page = .looks
            workspace.select(first)
            apply(imports, keepsAuto: keepsAuto)
            report(problem)
        }
    }

    /// The same for all the five-star pictures at once, and then the finishing screen. They arrive with their stars, look
    /// and crop, so there is nothing to undo about that, and a large set neither fills the undo list nor holds up the window.
    func openForStyling(_ imports: [DeskDelivery.Import], ids: [RollItem.ID], problem: String?) async {
        let keepsAuto = !hasChosenAuto, history = services.history
        leave()
        await workspace.withProjectTransition {
            let edited = Set(imports.map(\.file.standardizedFileURL).filter(hasEdits))
            guard let first = await add(imports) else { return }
            let here = Set(workspace.media), arrived = imports.filter { here.contains($0.file.standardizedFileURL) }
            await dress(arrived.filter { !edited.contains($0.file.standardizedFileURL) }, keepsAuto: keepsAuto)
            for _ in 0..<100 where !workspace.libraryMarksLoaded { try? await Task.sleep(for: .milliseconds(50)) }
            _ = workspace.workflow.applyMarks(Dictionary(arrived.map { ($0.file.standardizedFileURL, .pick) }, uniquingKeysWith: { $1 }))
            workspace.select(first)
            workspace.openFinish()
            report(problem)
            // Only now: pictures that could not be opened are still wanted.
            await history.markHandled(ids)
        }
    }

    /// Returns the first one that is in the project now. A project the person chose not to close stays as it was.
    private func add(_ imports: [DeskDelivery.Import]) async -> URL? {
        let files = imports.map(\.file.standardizedFileURL)
        if let kind = workspace.projectSession.activeProject?.kind, kind == .mediaEdit || kind == .reel {
            await workspace.addAndWait(files, preservingOrder: true)
        } else {
            await workspace.createProject(kind: .mediaEdit, mediaURLs: files)
        }
        let here = Set(workspace.media)
        if let first = files.first(where: here.contains) { return first }
        workspace.status = "Not opened. \(files.count == 1 ? "The picture is" : "The pictures are") in \(files[0].deletingLastPathComponent().path)."
        return nil
    }

    private func report(_ problem: String?) {
        let doing = DeskDestination.openInLutty.doing(count: nil)
        guard let problem else { return workspace.succeeded(doing: doing) }
        workspace.report(FailureText(doing: doing, unaffected: "The others are open.", reason: problem))
    }

    /// Edited in the open project before, so the desk's look must not replace that.
    private func hasEdits(_ file: URL) -> Bool {
        workspace.media.contains(file)
            && (workspace.decisions[file] != nil || workspace.librarySlice.edits[LibraryPathKey.normalizedFilePath(file.path)] != nil)
    }

    /// Sets the look, Auto and crop of new files a few at a time, so the window stays quick.
    private func dress(_ imports: [DeskDelivery.Import], keepsAuto: Bool) async {
        for start in stride(from: 0, to: imports.count, by: 20) {
            let styles = workspace.currentStyles
            workspace.applyingEditHistory = true
            for item in imports[start..<min(imports.count, start + 20)] {
                let file = item.file.standardizedFileURL
                var grade = workspace.resolvedGrade(for: file)
                putLook(item.recipe, on: &grade, keepsAuto: keepsAuto)
                putCrop(item.recipe, on: &grade)
                grade = grade.refreshingStyles(styles)
                workspace.decisions[file] = grade
                if file == workspace.selection { workspace.grade = grade } else { workspace.saveDecision(grade, for: file) }
            }
            workspace.applyingEditHistory = false
            workspace.scheduleLibraryWrite()
            await Task.yield()
        }
    }

    private func putLook(_ recipe: DeskRecipe, on grade: inout Grade, keepsAuto: Bool) {
        if let cube = recipe.look.cube, let token = workspace.styleToken(cube) {
            grade.look = nil
            grade.styleLayers = [StyleLayerDecision(name: cube.title, styleKey: token, strength: 1, enabled: true, mask: .whole)]
            if cube.kind != .stock { grade.layerStyles[token] = cube }
        }
        // Without a choice of the person's own, the project's default for this file stands.
        if !keepsAuto { grade.autoMode = recipe.auto ? .auto : .off }
    }

    private func putCrop(_ recipe: DeskRecipe, on grade: inout Grade) {
        guard recipe.crop != .none else { return }
        grade.crop = recipe.grade(input: .display).crop
        grade.cropRectangle = recipe.cropArea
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
        edit("Apply Camera Desk Look", .styles) { putLook($1, on: &$0, keepsAuto: keepsAuto) }
        edit("Apply Camera Desk Crop", .picture) { putCrop($1, on: &$0) }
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
    func doing(count: Int?, isClip: Bool = false) -> String {
        let singular = isClip ? "the clip" : "the picture"
        let plural = isClip ? "the clips" : "the pictures"
        let what = count.map { $0 > 1 ? plural : singular } ?? (isClip ? "every clip" : "every picture")
        return switch self {
        case .whatsApp, .whatsAppHD, .instagramPost, .instagramStory: "copy \(what)"
        case .share: "share \(what)"
        case .photos: "save \(what) to Photos"
        case .importFiles: "import \(what)"
        case .openInLutty: "open \(what) in Lutty"
        }
    }
}

extension DeskDestination {
    /// The key that goes there from any picture.
    var key: String? { DeskKey.entry(for: .deliver(self))?.keys.first.map { ShortcutChord($0).display } }
}

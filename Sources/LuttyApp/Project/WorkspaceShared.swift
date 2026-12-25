import AppKit
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyProject
import UniformTypeIdentifiers

/// App-global Shared list actions on `Workspace`: recording finished shares off the main actor,
/// navigating to the Shared list from anywhere, reopening an item with its shared edit, relinking
/// moved originals, and removing or clearing entries.
@MainActor
extension Workspace {
    private static let openingSharedItem = "open the shared item"
    private static let removingSharedItem = "remove the shared item"
    private static let clearingSharedItems = "clear the Shared list"

    /// Records a finished share off the main actor so it never delays or fails the export.
    func recordSharedExport(
        source: URL,
        outputs: [URL],
        edit: LibrarySnapshot.Edit,
        destinationID: String?,
        destinationName: String?,
        projectID: UUID?,
        projectPath: String?
    ) {
        guard !isCaptureSession else { return }
        let normalizedEdit = edit.withoutBookmark()
        Task.detached(priority: .utility) {
            let saved = await SharedHistoryStore.recordShareOffMain(
                store: .shared,
                source: source,
                outputs: outputs,
                edit: normalizedEdit,
                destinationID: destinationID,
                destinationName: destinationName,
                projectID: projectID,
                projectPath: projectPath
            )
            guard saved != nil else { return }
            await MainActor.run {
                NotificationCenter.default.post(name: .luttySharedHistoryDidChange, object: nil)
            }
        }
    }

    /// Shows the Shared list on the Project Hub, closing any open project with the normal unsaved-work questions.
    func showSharedList() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if CameraDesk.loaded?.isOpen == true {
                CameraDesk.loaded?.leave()
            }
            if hasActiveProject {
                guard await closeCurrentProject(confirmUnsaved: true) else { return }
            }
            await refreshProjectHubState()
            projectSession.sharedScrollToken = UUID()
        }
    }

    /// Removes a single entry from the Shared list and refreshes the Hub.
    func removeSharedItem(_ id: UUID) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                _ = try await SharedHistoryStore.shared.remove(id: id)
                succeeded(doing: Self.removingSharedItem)
                projectSession.clearError(doing: Self.removingSharedItem)
                await refreshProjectHubState()
            } catch {
                presentSharedError(error, doing: Self.removingSharedItem)
            }
        }
    }

    /// Asks for confirmation before clearing the Shared list. Originals and finished files stay on disk.
    func confirmClearSharedHistory() {
        let count = projectSession.sharedItems.count
        guard count > 0 else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Clear the Shared list?"
        alert.informativeText = count == 1
            ? "This removes 1 item from Shared. Your original file, project and exported file stay where they are."
            : "This removes all \(count) items from Shared. Your originals, projects and exported files stay where they are."
        alert.addButton(withTitle: "Clear List")
        let cancelButton = alert.addButton(withTitle: "Cancel")
        cancelButton.keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await SharedHistoryStore.shared.clear()
                succeeded(doing: Self.clearingSharedItems)
                projectSession.clearError(doing: Self.clearingSharedItems)
                await refreshProjectHubState()
            } catch {
                presentSharedError(error, doing: Self.clearingSharedItems)
            }
        }
    }

    /// Reopens a shared item with its edit.
    ///
    /// - If its project still exists, opens that project and selects the file; if the edit has changed since,
    ///   restores the shared edit as one undo step.
    /// - Otherwise makes a new project the way a dropped photo does, with the file and its shared edit.
    /// - If the original moved, resolves it by bookmark and otherwise offers Relink without ever opening
    ///   the finished copy as the original. If it is gone, says so plainly and leaves the entry in the list.
    func openSharedItem(_ resolved: ResolvedSharedItem) async {
        guard !projectSession.isTransitioning else { return }
        let item = resolved.item
        let fresh = await Task.detached(priority: .userInitiated) {
            SharedHistoryStore.shared.resolve(item)
        }.value

        guard fresh.hasOriginalOnThisMac else {
            presentSharedMessage(
                "This original isn’t on this Mac.",
                doing: Self.openingSharedItem
            )
            return
        }

        var originalURL: URL
        var wasRelinked = false
        if let found = fresh.resolvedOriginalURL {
            originalURL = found
            if let oldPath = item.originalPath,
               LibraryPathKey.normalizedFilePath(oldPath) != LibraryPathKey.normalizedFilePath(found.path) {
                wasRelinked = true
                Task.detached(priority: .utility) {
                    _ = try? await SharedHistoryStore.shared.updateOriginal(id: item.id, url: found)
                }
            }
        } else {
            guard let relinked = promptRelinkSharedOriginal(item: item, isUnmountedVolume: fresh.isOriginalUnmountedVolume) else {
                return
            }
            originalURL = relinked
            wasRelinked = true
            _ = try? await SharedHistoryStore.shared.updateOriginal(id: item.id, url: relinked)
            await refreshProjectHubState()
        }

        // Open existing project if it is still mounted or on disk; otherwise create a new project.
        let projectAlreadyOpen = item.projectID != nil && activeProject?.id == item.projectID
        if projectAlreadyOpen || fresh.resolvedProjectURL != nil {
            if !projectAlreadyOpen, let projectURL = fresh.resolvedProjectURL {
                await openProject(at: projectURL)
                guard activeProject?.packageURL == projectURL.standardizedFileURL else {
                    // User cancelled closing unsaved work, or opening failed.
                    return
                }
            }

            if wasRelinked, let oldPath = item.originalPath {
                let oldURL = URL(fileURLWithPath: oldPath).standardizedFileURL
                if oldURL != originalURL, isMissing(oldURL) {
                    _ = await relinkFiles([.init(missing: oldURL, replacement: originalURL)])
                }
            }

            await ensureReferencedStylesLoaded(for: item.edit)

            if !media.contains(originalURL) {
                await addAndWait([originalURL], preservingOrder: true)
            }
            guard media.contains(originalURL) else {
                presentSharedMessage(
                    "Lutty couldn’t open ‘\(originalURL.lastPathComponent)’ in this project.",
                    doing: Self.openingSharedItem
                )
                return
            }

            select(originalURL)
            let sharedEdit = item.edit.withoutBookmark()
            let currentGrade = resolvedGrade(for: originalURL)
            let sharedGrade = savedGrade(sharedEdit, for: originalURL).refreshingStyles(currentStyles)
            let change = EditHistoryChange(media: originalURL, before: currentGrade, after: sharedGrade)

            if let scope = change.inferredScope {
                if activeProject?.isReadOnly == true {
                    let message = "This project is open read-only, so the shared edit wasn’t applied."
                    status = message
                    lastCommandNotice = message
                } else {
                    applyGradeChanges(
                        [change],
                        grades: [originalURL: sharedGrade],
                        label: "Restore Shared Edit",
                        scope: scope
                    )
                    let notice = "This is the edit you shared. Undo brings back the later one."
                    status = notice
                    lastCommandNotice = notice
                }
            }

            succeeded(doing: Self.openingSharedItem)
            projectSession.clearError(doing: Self.openingSharedItem)
            return
        }

        // No existing project: make a new project the way a dropped photo does, with the file and its shared edit.
        guard await createProject(kind: .mediaEdit, mediaURLs: [originalURL]) != nil else {
            return
        }
        await ensureReferencedStylesLoaded(for: item.edit)
        if !media.contains(originalURL) {
            await addAndWait([originalURL], preservingOrder: true)
        }
        guard media.contains(originalURL) else {
            presentSharedMessage(
                "Lutty couldn’t open ‘\(originalURL.lastPathComponent)’.",
                doing: Self.openingSharedItem
            )
            return
        }

        select(originalURL)
        let sharedGrade = savedGrade(item.edit.withoutBookmark(), for: originalURL).refreshingStyles(currentStyles)
        applyingEditHistory = true
        decisions[originalURL] = sharedGrade
        if selection == originalURL {
            let previousCover = grade.reelCover
            grade = sharedGrade
            if previousCover != sharedGrade.reelCover {
                exportReelCover = sharedGrade.reelCover != nil
            }
            repairEditSelection()
        } else {
            saveDecision(sharedGrade, for: originalURL)
        }
        applyingEditHistory = false
        saveDecision(sharedGrade, for: originalURL)
        scheduleLibraryWrite()

        succeeded(doing: Self.openingSharedItem)
        projectSession.clearError(doing: Self.openingSharedItem)
    }

    // MARK: - Helpers

    private func promptRelinkSharedOriginal(item: SharedItem, isUnmountedVolume: Bool) -> URL? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if isUnmountedVolume {
            alert.messageText = "‘\(item.displayName)’ isn’t connected."
            alert.informativeText = "The drive or card holding the original isn’t mounted. Connect it and try again, or choose Relink… if you moved the original to this Mac. The entry stays on your Shared list."
        } else {
            alert.messageText = "The original ‘\(item.displayName)’ can’t be found."
            alert.informativeText = "It may have been moved, renamed or deleted from its card. Choose Relink… to locate the original, or leave it on your Shared list."
        }
        alert.addButton(withTitle: "Relink…")
        let cancelButton = alert.addButton(withTitle: "OK")
        cancelButton.keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }

        let panel = NSOpenPanel()
        panel.title = "Find \(item.displayName)"
        panel.message = "Choose the original photo or video for \(item.displayName)."
        panel.prompt = "Relink"
        let extensions = item.isVideo ? MediaFormats.videoExtensions : MediaFormats.stillExtensions
        panel.allowedContentTypes = extensions.sorted().compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let replacement = panel.url?.standardizedFileURL else { return nil }

        if SharedHistoryStore.isFinishedCopy(replacement, of: item) {
            presentSharedMessage(
                "That’s the finished copy, not the original. Choose the original photo or clip instead.",
                doing: Self.openingSharedItem
            )
            return nil
        }
        return replacement
    }

    private func ensureReferencedStylesLoaded(for edit: LibrarySnapshot.Edit) async {
        var tokens: [String] = []
        if let look = edit.look { tokens.append(look) }
        if let technical = edit.technical { tokens.append(technical) }
        if let layers = edit.styleLayers {
            tokens.append(contentsOf: layers.compactMap(\.styleKey))
        }
        let knownFiles = Set(styleFiles.values.map(\.standardizedFileURL))
        var missingStyleURLs: [URL] = []
        var seen: Set<URL> = []
        for token in tokens where StockLook(rawValue: token) == nil {
            let url = URL(fileURLWithPath: token).standardizedFileURL
            guard !knownFiles.contains(url), seen.insert(url).inserted,
                  !VolumeSpace.isUnmountedVolumePath(url),
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            missingStyleURLs.append(url)
        }
        if !missingStyleURLs.isEmpty {
            await addAndWait(missingStyleURLs, styleOnly: true)
        }
    }

    private func presentSharedError(_ error: any Error, doing: String) {
        guard !FailureText.isCancellation(error) else { return }
        let failure = FailureText(doing: doing, error: error)
        if hasActiveProject {
            report(failure)
        } else {
            jobs.recordProblem(failure)
            projectSession.showError(failure.text, doing: doing)
        }
    }

    private func presentSharedMessage(_ reason: String, doing: String) {
        let failure = FailureText(doing: doing, reason: reason)
        if hasActiveProject {
            report(failure)
        } else {
            jobs.recordProblem(failure)
            projectSession.showError(failure.text, doing: doing)
        }
    }
}

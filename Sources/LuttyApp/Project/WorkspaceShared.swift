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
    private static let removingSharedCopy = "remove the kept copy"
    private static let removingAllSharedCopies = "remove all kept copies"
    private static let clearingSharedItems = "clear the Shared list"

    private struct ManifestIDHeader: Decodable {
        let id: UUID
    }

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
            guard let saved else { return }
            await MainActor.run {
                NotificationCenter.default.post(name: .luttySharedHistoryDidChange, object: nil)
            }
            if saved.pendingCopy {
                await SharedOriginalCopyDrainer.shared.kick(store: .shared) {
                    Task { @MainActor in
                        NotificationCenter.default.post(name: .luttySharedHistoryDidChange, object: nil)
                    }
                }
            }
        }
    }

    /// Shows the Shared list on the Project Hub: asks about active camera copies and unsaved project
    /// changes first, closes the current project inside the project transition, and leaves Camera Desk last.
    func showSharedList() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if CameraDesk.loaded?.isCopyingOriginals == true {
                guard LiveWorkQuestion.copyingFromCamera.confirm() else { return }
            }
            var closed = true
            await withProjectTransition {
                if self.hasActiveProject {
                    closed = await self.closeCurrentProject(confirmUnsaved: true)
                }
            }
            guard closed else { return }
            if CameraDesk.loaded?.isOpen == true {
                CameraDesk.loaded?.leave()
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

    /// Removes the kept copy for a single Shared item while keeping the entry on the list.
    /// Asks first only when the original is gone and this copy is the only one left.
    func confirmRemoveSharedCopy(_ resolved: ResolvedSharedItem) {
        let itemID = resolved.item.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            let fresh = await Task.detached(priority: .userInitiated) { () async -> ResolvedSharedItem? in
                guard let current = await SharedHistoryStore.shared.item(id: itemID) else { return nil }
                return await SharedHistoryStore.shared.resolveForOpen(current)
            }.value
            guard let fresh, fresh.hasKeptCopy else {
                await refreshProjectHubState()
                return
            }
            let item = fresh.item
            if !fresh.isOriginalAvailable {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Remove the kept copy of ‘\(item.displayName)’?"
                alert.informativeText = item.isVideo
                    ? "The original is gone. Without this copy, the clip can’t be opened again."
                    : "The original is gone. Without this copy, the photo can’t be opened again."
                alert.addButton(withTitle: "Remove Copy")
                let cancelButton = alert.addButton(withTitle: "Cancel")
                cancelButton.keyEquivalent = "\u{1b}"
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
            do {
                _ = try await SharedHistoryStore.shared.removeCopy(id: item.id)
                succeeded(doing: Self.removingSharedCopy)
                projectSession.clearError(doing: Self.removingSharedCopy)
                await refreshProjectHubState()
            } catch {
                presentSharedError(error, doing: Self.removingSharedCopy)
            }
        }
    }

    /// Resolves entries fresh off the main actor, then asks before removing all kept copies across the
    /// Shared list while keeping the entries.
    func confirmRemoveAllSharedCopies() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let snapshot = await Task.detached(priority: .userInitiated) { () async -> (items: [ResolvedSharedItem], totalBytes: Int64) in
                let rawItems = await SharedHistoryStore.shared.load()
                var resolved: [ResolvedSharedItem] = []
                resolved.reserveCapacity(rawItems.count)
                for item in rawItems {
                    resolved.append(await SharedHistoryStore.shared.resolveForOpen(item))
                }
                let totalBytes = await SharedHistoryStore.shared.totalCopiesBytes()
                return (resolved, totalBytes)
            }.value
            guard snapshot.totalBytes > 0 else {
                await refreshProjectHubState()
                return
            }
            let formattedSize = ByteCountFormatter.string(fromByteCount: snapshot.totalBytes, countStyle: .file)
            let missingOriginalsCount = snapshot.items.filter { $0.hasKeptCopy && !$0.isOriginalAvailable }.count
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Remove all kept copies?"
            if missingOriginalsCount == 1 {
                alert.informativeText = "This frees up to \(formattedSize) and keeps your Shared list. 1 item has no original left and won’t open again without its copy."
            } else if missingOriginalsCount > 1 {
                alert.informativeText = "This frees up to \(formattedSize) and keeps your Shared list. \(missingOriginalsCount) items have no original left and won’t open again without their copies."
            } else {
                alert.informativeText = "This frees up to \(formattedSize) and keeps your Shared list. Your originals stay where they are."
            }
            alert.addButton(withTitle: "Remove All Copies")
            let cancelButton = alert.addButton(withTitle: "Cancel")
            cancelButton.keyEquivalent = "\u{1b}"
            guard alert.runModal() == .alertFirstButtonReturn else { return }

            do {
                _ = try await SharedHistoryStore.shared.removeAllCopies()
                succeeded(doing: Self.removingAllSharedCopies)
                projectSession.clearError(doing: Self.removingAllSharedCopies)
                await refreshProjectHubState()
            } catch {
                presentSharedError(error, doing: Self.removingAllSharedCopies)
            }
        }
    }

    /// Asks for confirmation before clearing the Shared list. Kept copies are deleted too; originals and finished files stay on disk.
    func confirmClearSharedHistory() {
        let count = projectSession.sharedItems.count
        guard count > 0 else { return }
        let hasCopies = projectSession.sharedCopiesBytes > 0
            || SharedHistoryStore.totalCopiesBytes(in: projectSession.sharedItems) > 0
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Clear the Shared list?"
        if hasCopies {
            alert.informativeText = count == 1
                ? "This removes 1 item from Shared and deletes its kept copy. Your original file, project and exported file stay where they are."
                : "This removes all \(count) items from Shared and deletes their kept copies. Your originals, projects and exported files stay where they are."
        } else {
            alert.informativeText = count == 1
                ? "This removes 1 item from Shared. Your original file, project and exported file stay where they are."
                : "This removes all \(count) items from Shared. Your originals, projects and exported files stay where they are."
        }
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

    /// A shared item whose project is open, waiting for its file and its edit to be put back there.
    private struct SharedItemInProject {
        var item: SharedItem
        var originalURL: URL
        /// Where the original was when it was shared, if it is somewhere else now (moved, restored from copy, or relinked).
        var oldURL: URL?
        /// The Shared list doesn't have `originalURL` yet: it was moved, restored from its kept copy, or chosen via Relink.
        var isNewOriginal: Bool
        /// Notice to show when the missing original was restored from its kept copy.
        var restoredNotice: String?
        /// The project this belongs in. Nothing more is done once another one is open.
        var mountID: UUID
    }

    /// Reopens a shared item with its edit. Finding the original and opening its project is one project transition.
    /// The file and its edit go back into that project afterwards, because nothing can be relinked during a transition.
    ///
    /// - Checks size first and then capture date when both are known; if the file at the old path isn't the
    ///   original, tries the bookmark, then the kept copy (putting it back into Pictures ▸ Lutty), then reports
    ///   missing and offers Relink (never accepting a finished copy or a kept copy in Originals/).
    /// - If its project still exists with the same ID, opens that project, waits for folder-backed media to
    ///   finish loading, selects the file (or shows the JPEG beside its RAW if the edit was made on the JPEG),
    ///   and puts the shared edit back as one undo step if it changed. A moved or restored original is relinked
    ///   first, as its own undo step. If that is refused, says why and changes nothing.
    /// - Read-only projects are never mutated: selects the file and says the shared edit can't be put back.
    /// - Otherwise makes a new project like a dropped photo with the file and its shared edit.
    func openSharedItem(_ resolved: ResolvedSharedItem) async {
        guard !projectSession.isTransitioning else { return }
        var opened: SharedItemInProject?
        await withProjectTransition {
            opened = await self.openProjectOfSharedItem(resolved)
        }
        if let opened { await restoreSharedItem(opened) }
    }

    /// Opens the project `resolved` was shared from. Returns nil when there is nothing left to do: a new project was made
    /// for the file, the person cancelled, or a problem was shown.
    private func openProjectOfSharedItem(_ resolved: ResolvedSharedItem) async -> SharedItemInProject? {
        let itemID = resolved.item.id
        let fallbackItem = resolved.item
        let fresh = await Task.detached(priority: .userInitiated) { () async -> ResolvedSharedItem in
            let current = await SharedHistoryStore.shared.item(id: itemID) ?? fallbackItem
            return await SharedHistoryStore.shared.resolveForOpen(current)
        }.value
        let item = fresh.item

        guard fresh.hasOriginalOnThisMac else {
            presentSharedMessage(
                "This original isn’t on this Mac.",
                doing: Self.openingSharedItem
            )
            return nil
        }

        let originalURL: URL
        var restoredNotice: String?
        if let found = fresh.resolvedOriginalURL {
            originalURL = found
        } else if let copyURL = fresh.keptCopyURL {
            do {
                let restored = try await Task.detached(priority: .userInitiated) {
                    try SharedOriginalCopies.restoreFromKeptCopy(item: item, copyURL: copyURL)
                }.value
                originalURL = restored.url
                restoredNotice = restored.isDefaultPicturesFolder
                    ? "The original was gone, so Lutty put its copy in Pictures ▸ Lutty."
                    : "The original was gone, so Lutty put its copy in \(restored.url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent)."
            } catch {
                presentSharedError(error, doing: Self.openingSharedItem)
                return nil
            }
        } else {
            guard let chosen = promptRelinkSharedOriginal(item: item, isUnmountedVolume: fresh.isOriginalUnmountedVolume) else {
                return nil
            }
            originalURL = chosen
        }
        var oldURL: URL?
        if let oldPath = item.originalPath,
           LibraryPathKey.normalizedFilePath(oldPath) != LibraryPathKey.normalizedFilePath(originalURL.path) {
            oldURL = URL(fileURLWithPath: oldPath).standardizedFileURL
        }
        let isNewOriginal = oldURL != nil || fresh.resolvedOriginalURL == nil

        // The recorded project has to exist still AND have the same project ID.
        var isOpen = item.projectID != nil && activeProject?.id == item.projectID
        if !isOpen, let projectURL = fresh.resolvedProjectURL,
           await Self.projectPackageMatchesID(at: projectURL, expectedID: item.projectID) {
            await openProject(at: projectURL)
            guard activeProject?.packageURL == projectURL.standardizedFileURL else {
                // User cancelled closing unsaved work, or opening failed.
                return nil
            }
            isOpen = item.projectID == nil || activeProject?.id == item.projectID
        }
        guard isOpen else {
            if isNewOriginal { rememberSharedOriginal(originalURL, of: item) }
            await openSharedItemInNewProject(originalURL: originalURL, edit: item.edit, notice: restoredNotice)
            return nil
        }
        return SharedItemInProject(
            item: item,
            originalURL: originalURL,
            oldURL: oldURL,
            isNewOriginal: isNewOriginal,
            restoredNotice: restoredNotice,
            mountID: projectSession.mountID
        )
    }

    /// Selects the file of a shared item in its open project and puts its edit back. Stops without a word when another
    /// project is opened meanwhile.
    private func restoreSharedItem(_ opened: SharedItemInProject) async {
        let originalURL = opened.originalURL
        let edit = opened.item.edit
        func isStillOpen() -> Bool { projectSession.mountID == opened.mountID }

        // Wait until a folder-backed project has finished listing its files before touching selection or media.
        guard isStillOpen() else { return }
        await projectSession.waitForInitialMediaLoad()
        guard isStillOpen() else { return }

        if activeProject?.isReadOnly == true {
            handleReadOnlySharedOpen(originalURL: originalURL, edit: edit, notice: opened.restoredNotice)
            return
        }

        if let oldURL = opened.oldURL, isMissing(oldURL) {
            let result = await relinkFiles([.init(missing: oldURL, replacement: originalURL)])
            guard isStillOpen() else { return }
            // The project may have found the file by itself meanwhile. While it is still missing, adding the original
            // would list it twice. With no refusal, `relinkFiles` has reported the failure.
            guard !isMissing(oldURL) else {
                if let reason = result.refusals.first {
                    presentSharedMessage(reason, doing: Self.openingSharedItem)
                }
                return
            }
        }
        // Only now: after a refusal, the old place is what lets the next try relink instead of adding the file.
        if opened.isNewOriginal { rememberSharedOriginal(originalURL, of: opened.item) }

        await ensureReferencedStylesLoaded(for: edit)
        guard isStillOpen() else { return }

        if !media.contains(originalURL) {
            await addAndWait([originalURL], preservingOrder: true)
            guard isStillOpen() else { return }
        }
        guard media.contains(originalURL) else {
            presentSharedMessage(
                "Lutty couldn’t open ‘\(originalURL.lastPathComponent)’ in this project.",
                doing: Self.openingSharedItem
            )
            return
        }

        let outcome = restoreSharedEdit(edit.withoutBookmark(), onto: originalURL, recordUndo: true)
        if outcome.changed {
            let editNotice = "This is the edit you shared. Undo brings back the later one."
            let notice = opened.restoredNotice.map { "\($0) \(editNotice)" } ?? editNotice
            status = notice
            lastCommandNotice = notice
        } else if let restoredNotice = opened.restoredNotice {
            status = restoredNotice
            lastCommandNotice = restoredNotice
        }
        succeeded(doing: Self.openingSharedItem)
        projectSession.clearError(doing: Self.openingSharedItem)
    }

    /// Saves where the original of a shared item is now, and shows it in the Shared list.
    private func rememberSharedOriginal(_ originalURL: URL, of item: SharedItem) {
        Task { @MainActor [weak self] in
            _ = try? await SharedHistoryStore.shared.updateOriginal(id: item.id, url: originalURL)
            await self?.refreshProjectHubState()
        }
    }

    /// Runs inside the transition, so nobody can edit the file before its shared edit is there: this isn't undoable.
    private func openSharedItemInNewProject(
        originalURL: URL,
        edit: LibrarySnapshot.Edit,
        notice: String? = nil
    ) async {
        guard await createProject(kind: .mediaEdit, mediaURLs: [originalURL]) != nil else {
            return
        }
        await ensureReferencedStylesLoaded(for: edit)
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

        _ = restoreSharedEdit(edit.withoutBookmark(), onto: originalURL, recordUndo: false)
        if let notice {
            status = notice
            lastCommandNotice = notice
        }
        succeeded(doing: Self.openingSharedItem)
        projectSession.clearError(doing: Self.openingSharedItem)
    }

    /// Selects `originalURL` and restores `edit` onto it. When `originalURL` is a JPEG hidden behind its RAW,
    /// puts the edit on `originalURL` first (and reveals both files if the edit is neutral) so that exact file
    /// receives the edit and is the one shown.
    private func restoreSharedEdit(
        _ edit: LibrarySnapshot.Edit,
        onto originalURL: URL,
        recordUndo: Bool
    ) -> (changed: Bool, grade: Grade) {
        if picturePairs.isHidden(originalURL) {
            let outcome = applySavedEdit(
                edit,
                to: originalURL,
                recordUndo: recordUndo,
                undoLabel: "Restore Shared Edit"
            )
            if picturePairs.isHidden(originalURL) {
                setShowsBothFiles(true, of: originalURL)
            }
            select(originalURL)
            return outcome
        }
        select(originalURL)
        return applySavedEdit(
            edit,
            to: originalURL,
            recordUndo: recordUndo,
            undoLabel: "Restore Shared Edit"
        )
    }

    private func handleReadOnlySharedOpen(
        originalURL: URL,
        edit: LibrarySnapshot.Edit,
        notice: String? = nil
    ) {
        guard media.contains(originalURL) else {
            presentSharedMessage(
                "This project is read-only, so ‘\(originalURL.lastPathComponent)’ couldn’t be added to it.",
                doing: Self.openingSharedItem
            )
            return
        }
        select(originalURL)
        let before = resolvedGrade(for: originalURL)
        var next = savedGrade(edit.withoutBookmark(), for: originalURL)
        next.layerStyles = importedLayerStyles
        next.timeline.rippleDelete = before.timeline.rippleDelete
        next.lookLink = LinkedLooks.linkAfterRestoring(next, over: before)
        if EditHistoryChange(media: originalURL, before: before, after: next).inferredScope != nil {
            let readOnlyMessage = "This project is read-only, so the shared edit can’t be put back."
            let combined = notice.map { "\($0) \(readOnlyMessage)" } ?? readOnlyMessage
            status = combined
            lastCommandNotice = combined
        } else if let notice {
            status = notice
            lastCommandNotice = notice
        }
        succeeded(doing: Self.openingSharedItem)
        projectSession.clearError(doing: Self.openingSharedItem)
    }

    // MARK: - Helpers

    private static func projectPackageMatchesID(at packageURL: URL, expectedID: UUID?) async -> Bool {
        guard let expectedID else { return true }
        return await Task.detached(priority: .userInitiated) {
            let manifestURL = packageURL.appending(path: ProjectPackageLayout.manifestFileName)
            guard let data = try? Data(contentsOf: manifestURL),
                  let header = try? JSONDecoder().decode(ManifestIDHeader.self, from: data) else {
                return false
            }
            return header.id == expectedID
        }.value
    }

    private func promptRelinkSharedOriginal(item: SharedItem, isUnmountedVolume: Bool) -> URL? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        if isUnmountedVolume {
            alert.messageText = "‘\(item.displayName)’ isn’t connected."
            alert.informativeText = "Connect the drive or card and try again, or choose Relink… if you moved it to this Mac. It stays in Shared."
        } else {
            alert.messageText = "The original ‘\(item.displayName)’ can’t be found."
            alert.informativeText = "It may have been moved, renamed or deleted. Choose Relink… to find it, or leave it in Shared."
        }
        alert.addButton(withTitle: "Relink…")
        let cancelButton = alert.addButton(withTitle: "OK")
        cancelButton.keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }

        let panel = NSOpenPanel()
        panel.title = "Find \(item.displayName)"
        panel.message = "Choose the original photo or clip for \(item.displayName)."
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
        if SharedHistoryStore.shared.isInsideOriginalsDirectory(replacement) {
            presentSharedMessage(
                "That’s a kept copy in Lutty’s Shared folder. Choose the original photo or clip instead.",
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

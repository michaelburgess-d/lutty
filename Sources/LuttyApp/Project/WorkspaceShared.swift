import AppKit
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyProject
import LuttyUnify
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

    func recordSharedReel(_ sources: [UnifySource], options: UnifyOptions, output: URL) {
        guard let first = sources.first else { return }
        let inputs = sources.map { SharedReelInput($0, edit: libraryEdit($0.grade, bookmark: nil)) }
        recordSharedExport(
            source: first.url, outputs: [output], edit: inputs[0].edit,
            destinationID: options.canvas.rawValue, destinationName: "Reel · " + options.canvas.title,
            projectID: activeProject?.id, projectPath: activeProject?.packageURL.path,
            reel: ProjectUnifyState(commit: UnifyCommit(files: sources.map(\.url), options: options)),
            reelInputs: inputs
        )
    }

    /// Records a finished share off the main actor so it never delays or fails the export.
    func recordSharedExport(
        source: URL,
        outputs: [URL],
        edit: LibrarySnapshot.Edit,
        destinationID: String?,
        destinationName: String?,
        projectID: UUID?,
        projectPath: String?,
        clipSequence: ClipSequence? = nil,
        reel: ProjectUnifyState? = nil,
        reelInputs: [SharedReelInput] = []
    ) {
        guard !isCaptureSession else { return }
        let normalizedEdit = edit.withoutBookmark()
        let refs = activeProject?.id == projectID ? activeProject?.manifest.mediaItems : nil
        Task.detached(priority: .utility) {
            let saved = await SharedHistoryStore.recordShareOffMain(
                store: .shared,
                source: source,
                outputs: outputs,
                edit: normalizedEdit,
                destinationID: destinationID,
                destinationName: destinationName,
                projectID: projectID,
                projectPath: projectPath,
                clipSequence: clipSequence, reel: reel, reelInputs: reelInputs, projectMedia: refs
            )
            guard let saved else { return }
            await MainActor.run {
                NotificationCenter.default.post(name: .luttySharedHistoryDidChange, object: nil)
            }
            if saved.needsCopies {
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

    /// Removes a single entry from the Shared list and refreshes the Hub. Asks first only when that deletes the last
    /// original.
    func removeSharedItem(_ id: UUID) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let last = await Task.detached(priority: .userInitiated) {
                await SharedHistoryStore.shared.lastOriginals(removing: id)
            }.value
            if last.count > 1 {
                guard confirmSharedRemoval(
                    "Remove this delivery and its kept copies?",
                    detail: "This may delete the only remaining copies of \(last.count) originals.",
                    button: "Remove and Delete Copies"
                ) else { return }
            } else if let last = last.first {
                let name = last.item.displayName
                guard confirmSharedRemoval(
                    "Remove ‘\(name)’ from Shared and delete its kept copy?",
                    detail: "The original \(Self.originalProblem(last)). Without this copy, the "
                        + (last.item.isVideo ? "clip" : "photo") + " may be lost.",
                    button: "Remove and Delete Copy"
                ) else { return }
            }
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
                let sources = await SharedHistoryStore.shared.resolveSources(current)
                var summary = sources[0]
                summary.additionalResolvedSources = Array(sources.dropFirst())
                return summary
            }.value
            guard let fresh, fresh.hasKeptCopy else {
                await refreshProjectHubState()
                return
            }
            let item = fresh.item
            if !item.additionalSources.isEmpty {
                let last = await SharedHistoryStore.shared.lastOriginals(removing: itemID)
                if !last.isEmpty, !confirmSharedRemoval(
                    "Remove all kept copies for this delivery?",
                    detail: "This may delete the only remaining copies of \(last.count) originals.",
                    button: "Remove Copies"
                ) { return }
            } else if !fresh.isOriginalAvailable {
                let kind = item.isVideo ? "clip" : "photo"
                guard confirmSharedRemoval(
                    "Remove the kept copy of ‘\(item.displayName)’?",
                    detail: fresh.isOriginalUnmountedVolume
                        ? "The original isn’t connected. Without this copy, the \(kind) only opens while its drive or card is connected."
                        : "The original \(Self.originalProblem(fresh)). Without this copy, the \(kind) can’t be opened again.",
                    button: "Remove Copy"
                ) else { return }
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
            let snapshot = await Task.detached(priority: .userInitiated) {
                () async -> (items: [ResolvedSharedItem], totalBytes: Int64, hasUnlisted: Bool) in
                let rawItems = await SharedHistoryStore.shared.load()
                var resolved: [ResolvedSharedItem] = []
                resolved.reserveCapacity(rawItems.count)
                for item in rawItems.flatMap(\.sources) {
                    resolved.append(await SharedHistoryStore.shared.resolveForOpen(item))
                }
                let totalBytes = await SharedHistoryStore.shared.totalCopiesBytes()
                return (resolved, totalBytes, await SharedHistoryStore.shared.hasUnlistedCopies())
            }.value
            guard snapshot.totalBytes > 0 else {
                await refreshProjectHubState()
                return
            }
            let formattedSize = ByteCountFormatter.string(fromByteCount: snapshot.totalBytes, countStyle: .file)
            let missing = snapshot.items.filter { $0.hasKeptCopy && !$0.isOriginalAvailable }
            let away = missing.filter(\.isOriginalUnmountedVolume).count
            let gone = missing.count - away
            var detail = ["This frees up to \(formattedSize) and keeps your Shared list."]
            if gone > 0 {
                detail.append(gone == 1
                    ? "1 item has no original left and won’t open again without its copy."
                    : "\(gone) items have no original left and won’t open again without their copies.")
            }
            if away > 0 {
                detail.append(away == 1
                    ? "The original of 1 item isn’t connected. Without its copy, it only opens while that drive or card is connected."
                    : "The originals of \(away) items aren’t connected. Without their copies, they only open while those drives or cards are connected.")
            }
            if snapshot.hasUnlisted { detail.append(Self.unlistedCopiesWarning) }
            if detail.count == 1 { detail.append("Your originals stay where they are.") }
            guard confirmSharedRemoval(
                "Remove all kept copies?", detail: detail.joined(separator: " "), button: "Remove All Copies"
            ) else { return }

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

    /// Asks for confirmation before clearing the Shared list. Kept copies are deleted too, and the question says how many of
    /// them are the last original. Originals and finished files stay on disk.
    func confirmClearSharedHistory() {
        guard !projectSession.sharedItems.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let snapshot = await Task.detached(priority: .userInitiated) {
                () async -> (count: Int, copyBytes: Int64, lastOriginals: Int, hasUnlisted: Bool) in
                let store = SharedHistoryStore.shared
                return (await store.load().count, await store.totalCopiesBytes(),
                        await store.lastOriginals().count, await store.hasUnlistedCopies())
            }.value
            let count = snapshot.count
            guard count > 0 else {
                await refreshProjectHubState()
                return
            }
            var detail = [count == 1 ? "This removes 1 item from Shared" : "This removes all \(count) items from Shared"]
            if snapshot.copyBytes > 0 { detail[0] += count == 1 ? " and deletes its kept copy" : " and deletes their kept copies" }
            detail[0] += "."
            if snapshot.lastOriginals > 0 {
                detail.append(snapshot.lastOriginals == 1
                    ? "1 of the copies may be the only original left, because the original is gone or isn’t connected."
                    : "\(snapshot.lastOriginals) of the copies may be the only originals left, because the originals are gone or aren’t connected.")
            }
            if snapshot.hasUnlisted { detail.append(Self.unlistedCopiesWarning) }
            let kept = snapshot.lastOriginals > 0 || snapshot.hasUnlisted ? "Projects" : "Your originals, projects"
            detail.append("\(kept) and exported files stay where they are.")
            guard confirmSharedRemoval(
                "Clear the Shared list?", detail: detail.joined(separator: " "), button: "Clear List"
            ) else { return }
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

    /// A delivery is a snapshot. Opening it never writes over later edits in the source project.
    func openSharedItem(_ resolved: ResolvedSharedItem) async {
        guard !projectSession.isTransitioning else { return }
        await withProjectTransition {
            let store = SharedHistoryStore.shared
            guard let item = await store.item(id: resolved.id) else { return }
            let entries = await store.resolveSources(item)
            var replacements: [UUID: URL] = [:]
            for entry in entries where !entry.canOpen {
                guard let url = self.promptRelinkSharedOriginal(
                    item: entry.item, isUnmountedVolume: entry.isOriginalUnmountedVolume
                ) else { return }
                replacements[entry.id] = url
            }
            do {
                let version = try await Task.detached(priority: .userInitiated) { [replacements] in
                    try SharedVersion(item, resolved: entries, replacements: replacements)
                }.value
                guard !Task.isCancelled, await self.createProject(kind: version.kind, mediaURLs: version.media) != nil else { return }
                guard version.media.allSatisfy({ self.media.contains($0) }) else {
                    self.presentSharedMessage("Some originals could not be loaded.", doing: Self.openingSharedItem)
                    return
                }
                for (index, url) in version.media.enumerated() {
                    let edit = version.edits[index]
                    await self.ensureReferencedStylesLoaded(for: edit)
                    _ = self.restoreSharedEdit(edit, onto: url, recordUndo: false)
                    if let moments = entries[index].item.moments { self.saveMoments(moments, for: url) }
                }
                let configuration = item.versionConfiguration
                self.applyProjectExportConfigurationToWorkspace(configuration)
                self.updateActiveProjectExportConfiguration { $0 = configuration }
                self.select(version.media[0])
                if let reel = version.reel {
                    self.unify.loadFromProject(reel)
                } else if let film = version.media.first {
                    if let sequence = version.sequence {
                        self.page = .media
                        self.clips.loadFromProject(
                            ProjectClipSequences(restoring: sequence, for: film),
                            viewState: item.projectViewState(for: film), projectKind: .mediaEdit
                        )
                    }
                    if !entries[0].projectMayListOldPlace, item.normalizedOriginalPath != film.path {
                        _ = try? await store.updateOriginal(id: item.id, url: film)
                    }
                }
                if item.sources.contains(where: { $0.sourceForID != nil }) {
                    try self.saveSharedSourceLinks(version)
                } else {
                    self.scheduleProjectSidecarSave()
                }
                if let restored = version.restored.first {
                    let notice = "Restored originals to " + restored.deletingLastPathComponent().path
                    self.status = notice
                    self.lastCommandNotice = notice
                }
                self.succeeded(doing: Self.openingSharedItem)
                self.projectSession.clearError(doing: Self.openingSharedItem)
            } catch {
                self.presentSharedError(error, doing: Self.openingSharedItem)
            }
        }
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

    // MARK: - Helpers

    private static let unlistedCopiesWarning =
        "It also deletes copies that are no longer in the list, which may be the only originals left."

    /// Why the original of `resolved` can’t be used, to follow “The original”.
    private static func originalProblem(_ resolved: ResolvedSharedItem) -> String {
        if resolved.isOriginalUnmountedVolume { return "isn’t connected" }
        guard let path = resolved.item.originalPath, FileManager.default.fileExists(atPath: path) else { return "is gone" }
        if SharedOriginalCopies.isInCache(URL(fileURLWithPath: path)) { return "was only in Lutty’s temporary files" }
        return "has changed"
    }

    private func confirmSharedRemoval(_ question: String, detail: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = question
        alert.informativeText = detail
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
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

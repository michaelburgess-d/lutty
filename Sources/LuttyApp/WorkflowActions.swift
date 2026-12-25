import AppKit
import CoreImage
import LuttyCore
import LuttyFoundation
import SwiftUI
import UniformTypeIdentifiers

extension Workspace {
    func quickExport() {
        quickExportActiveProject()
    }

    /// Makes the selection every five-star file, and only those.
    func selectPicks() {
        batchSelection = Set(pickedMedia)
        selectionAnchor = nil
    }

    /// Cull is showing one file at full size, so marks decide on that file and not on a selection out of sight.
    var cullingFullSize: Bool { cullActive && !multiPreviewEffective }

    /// What P, X and U mark: the selection on Batch; the file on screen in full-size Cull; elsewhere the selection,
    /// or the file on screen when nothing is selected.
    var markTargets: Set<URL> {
        guard page != .batch else { return batchSelection }
        return LibrarySelection.markTargets(current: selection, selection: batchSelection,
                                            cullingFullSize: cullingFullSize)
    }

    /// Marks `markTargets` as one undo step and reports how many files changed.
    func markCurrent(_ mark: MediaMark) {
        if collectionsActive {
            // Search results cover the pictures, so nothing out of sight is changed.
            guard !collections.isSearchActive else { return }
            switch mark {
            case .pick: collections.setRating(5)
            case .unmarked: collections.setRating(0)
            case .reject: break
            }
            return
        }
        guard libraryMarksLoaded, page == .media || page == .batch else { return }
        if cullingFullSize { return markInCull(mark, stays: false) }
        let targets = markTargets
        guard !targets.isEmpty else { return }
        let changedCount = targets.count { workflow.mark(for: $0) != mark }
        if markMedia(mark, urls: targets) {
            reportWorkflowStatus(LibrarySelection.markStatus(mark, changed: changedCount))
        }
        tutorials.perform(.mark(mark))
    }

    /// Saves the current graded video frame directly to the active project's configured `ProjectExportDestination`
    /// and logs it in `Recent Exports` so `Show in Finder`, `Share…`, and `Save to Photos` work immediately
    /// (Plan 117 §2.3).
    func saveCurrentFrameToExports() {
        guard let source = selection, isVideo, !refusesRawPicture(of: source) else { return }
        let directory = mainExportDestination ?? defaultExportDirectory(for: source, batch: false)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            succeeded(doing: "create the export folder")
        } catch {
            report(error, doing: "create the export folder", unaffected: "Nothing was exported.",
                   next: chooseExportFolderRemedy)
            return
        }
        let stem = source.itemStem + "__frame"
        var names = ExportNames(reserving: reservedExportDestinations)
        let target = names.allocate(directory.appending(path: "\(stem).png"))
        captureAndSaveCurrentFrame(source: source, destination: target)
    }

    func saveCurrentFrame() {
        guard let source = selection, isVideo, !refusesRawPicture(of: source) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.nameFieldStringValue = source.itemStem + "-frame.png"
        panel.directoryURL = mainExportDestination ?? source.deletingLastPathComponent()
        guard panel.runModal() == .OK, let path = panel.url else { return }
        var names = ExportNames(reserving: reservedExportDestinations)
        let target = names.allocate(path)
        captureAndSaveCurrentFrame(source: source, destination: target)
    }

    private func captureAndSaveCurrentFrame(source: URL, destination target: URL) {
        finishPendingRetouchCommits()
        let exactTime = currentDisplayedFrameCMTime
        let fallbackTime = overlayTime ?? playhead
        var decision = grade
        let needsTokens = decision.textOverlays.contains { TextTokens.containsTokens($0.content) }
        let savedPlaces = needsTokens ? placeNames.savedNames : nil
        let tokenIndex = needsTokens ? textTokenIndex(for: source) : nil
        let cachedMetadata = needsTokens ? cachedTextTokenMetadata(for: source) : nil
        if needsTokens, let cachedMetadata {
            decision.textTokenContext = TextTokenContext(source: source, metadata: cachedMetadata,
                                                         savedPlaces: savedPlaces, index: tokenIndex)
        }
        let frozenDecision = decision
        let deliveryJob = AppExportJob(
            source: source,
            destination: target,
            grade: nil,
            preset: .posterFrame,
            aspect: .keep,
            location: false,
            settings: [:],
            status: .rendering,
            writeCaptionSidecar: exportWriteCaptionSidecar,
            userPresetTitle: "Frame Capture"
        )
        let deliveryID = deliveryJob.id
        exportJobs.append(deliveryJob)
        let jobID = jobs.start("Save Frame", kind: .export, detail: target.lastPathComponent)
        Task {
            reportWorkflowStatus("Rendering frame…")
            do {
                let destination = try await Task.detached(priority: .userInitiated) {
                    let engine = GradeEngine()
                    var renderGrade = frozenDecision
                    if needsTokens, renderGrade.textTokenContext == nil {
                        let metadata: MediaMetadata?
                        if let catalog = try? await MediaMetadataReader.readCatalog([source]),
                           let entry = catalog[source] {
                            metadata = entry
                        } else {
                            metadata = try? await MediaMetadataReader.read(source)
                        }
                        renderGrade.textTokenContext = TextTokenContext(source: source, metadata: metadata,
                                                                        savedPlaces: savedPlaces, index: tokenIndex)
                    }
                    let frame = if let exactTime {
                        try await engine.captureVideoFrame(from: source, at: exactTime, with: renderGrade)
                    } else {
                        try await engine.captureVideoFrame(from: source, at: fallbackTime, with: renderGrade)
                    }
                    try engine.writeCapturedFrame(frame.image, to: target)
                    return target
                }.value
                let bytes = Int64((try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                if let idx = exportJobs.firstIndex(where: { $0.id == deliveryID }) {
                    exportJobs[idx].status = .done
                    exportJobs[idx].actualBytes = bytes > 0 ? bytes : nil
                }
                let notes = postNotes(for: source)
                let writtenSidecar = didCompleteExportHandoff(
                    outputs: [destination],
                    captionText: notes.caption,
                    sidecarText: exportWriteCaptionSidecar ? notes.sidecarText() : nil,
                    sidecarDestination: destination
                )
                if let writtenSidecar, let idx = exportJobs.firstIndex(where: { $0.id == deliveryID }) {
                    exportJobs[idx].captionSidecarOutput = writtenSidecar
                }
                trimExportHistory()
                jobs.finish(jobID, detail: "Saved \(destination.lastPathComponent)")
                succeeded(doing: "save the frame")
                reportWorkflowStatus("Saved \(destination.lastPathComponent).")
            } catch {
                if let idx = exportJobs.firstIndex(where: { $0.id == deliveryID }) {
                    exportJobs[idx].status = .failed
                    exportJobs[idx].error = FailureText.plainReason(for: error)
                }
                trimExportHistory()
                report(error, doing: "save the frame", job: jobID)
            }
        }
    }

    func copyCurrentFrame() {
        guard let source = selection, isVideo, !refusesRawPicture(of: source) else { return }
        finishPendingRetouchCommits()
        let exactTime = currentDisplayedFrameCMTime
        let fallbackTime = overlayTime ?? playhead
        var decision = grade
        let needsTokens = decision.textOverlays.contains { TextTokens.containsTokens($0.content) }
        let savedPlaces = needsTokens ? placeNames.savedNames : nil
        let tokenIndex = needsTokens ? textTokenIndex(for: source) : nil
        let cachedMetadata = needsTokens ? cachedTextTokenMetadata(for: source) : nil
        if needsTokens, let cachedMetadata {
            decision.textTokenContext = TextTokenContext(source: source, metadata: cachedMetadata,
                                                         savedPlaces: savedPlaces, index: tokenIndex)
        }
        let frozenDecision = decision
        Task {
            reportWorkflowStatus("Rendering frame…")
            do {
                let png = try await Task.detached(priority: .userInitiated) {
                    let engine = GradeEngine()
                    var renderGrade = frozenDecision
                    if needsTokens, renderGrade.textTokenContext == nil {
                        let metadata: MediaMetadata?
                        if let catalog = try? await MediaMetadataReader.readCatalog([source]),
                           let entry = catalog[source] {
                            metadata = entry
                        } else {
                            metadata = try? await MediaMetadataReader.read(source)
                        }
                        renderGrade.textTokenContext = TextTokenContext(source: source, metadata: metadata,
                                                                        savedPlaces: savedPlaces, index: tokenIndex)
                    }
                    let frame = if let exactTime {
                        try await engine.captureVideoFrame(from: source, at: exactTime, with: renderGrade)
                    } else {
                        try await engine.captureVideoFrame(from: source, at: fallbackTime, with: renderGrade)
                    }
                    guard let bytes = engine.context.pngRepresentation(of: frame.image.withoutFileDetails, format: .RGBA8,
                                                                       colorSpace: GradeEngine.sRGB) else {
                        throw LuttyError.message("Could not encode the captured frame.")
                    }
                    return bytes
                }.value
                NSPasteboard.general.clearContents()
                guard NSPasteboard.general.setData(png, forType: .png) else {
                    throw LuttyError.message("Could not copy the frame to the clipboard.")
                }
                succeeded(doing: "copy the frame")
                reportWorkflowStatus("Copied the full-resolution frame.")
            } catch {
                report(error, doing: "copy the frame")
            }
        }
    }
}

struct MediaMarkMenu: View {
    let current: MediaMark
    var enabled: Bool = true
    let apply: (MediaMark) -> Void

    /// The mark command without its key, for a title that adds a file count.
    static func name(for mark: MediaMark) -> String {
        switch mark {
        case .pick: "Give Five Stars to"
        case .reject: "Reject"
        case .unmarked: "Clear Stars on"
        }
    }

    static func actionTitle(for mark: MediaMark) -> String {
        switch mark {
        case .pick: "Five Stars  P"
        case .reject: "Reject  X"
        case .unmarked: "Clear Stars  U"
        }
    }

    var body: some View {
        ForEach(MediaMark.allCases, id: \.self) { mark in
            Button {
                apply(mark)
            } label: {
                Label(Self.actionTitle(for: mark), systemImage: mark.icon)
            }
            .disabled(!enabled || mark == current)
        }
    }
}

/// Canonical native AppKit thumbnail context menu (`UX-039`, `UX-093`, `UX-094`, `IDEAS #4`).
///
/// Used identically across `MediaTile` in Media's catalogue and ready for Batch 2 wiring in `MediaSelector`
/// (Strip, Grid, Batch and Cull), with fixed group order: Preview / Selection / Mark / Edits / Make,
/// visible key hints (`Five Stars  P`, `Reject  X`, `Clear Stars  U`), and stable disabled-reason labels.
@MainActor
enum CanonicalMediaThumbnailMenu {
    private static let rawExtensions: Set<String> = [
        "arw", "dng", "cr2", "cr3", "nef", "nrw", "raf", "orf", "rw2", "pef", "srw", "raw",
    ]

    static func nsMenu(
        workspace: Workspace,
        url: URL,
        inCull: Bool? = nil,
        selectable: Bool = true
    ) -> NSMenu {
        let cull = workspace.cull
        let versions = workspace.versions
        let isCull = inCull ?? workspace.cullActive
        let current = workspace.selection == url
        let selected = selectable && workspace.batchSelection.contains(url)
        let menu = LuttyNativeMenu.menu(title: workspace.mediaTitle(url))

        // 1. Preview
        LuttyNativeMenu.addItem(
            to: menu,
            title: current ? "Show in Preview (already shown)" : "Show in Preview",
            symbol: "eye",
            enabled: !current,
            toolTip: current ? "This file is already shown in the preview." : "Show this file in the preview."
        ) {
            workspace.chooseMedia(url, modifiers: [])
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: "Open in Styles › Frame",
            symbol: "crop",
            toolTip: "Open this file in Styles › Frame (same as double-clicking)."
        ) {
            workspace.openExample(url)
            workspace.page = .picture
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: ShortcutAction.quickLookOriginal.menuTitle("Quick Look Original"),
            symbol: "magnifyingglass",
            toolTip: "Inspect the unmodified original file with Quick Look."
        ) {
            workspace.toggleQuickLookOriginal(url)
        }
        let isVideo = MediaFormats.isVideo(url)
        let isRaw = rawExtensions.contains(url.pathExtension.lowercased())
        let compositeVisible = workspace.activeTabPolicy.isVisible(.composite)
        let compositeBaseTitle = compositeVisible ? "Open in Composite" : "Open in Composite Project…"
        let compositeTitle = isVideo
            ? compositeBaseTitle
            : (isRaw ? "\(compositeBaseTitle) (not for RAW)" : "\(compositeBaseTitle) (video only)")
        LuttyNativeMenu.addItem(
            to: menu,
            title: compositeTitle,
            symbol: "rectangle.3.group",
            enabled: isVideo,
            toolTip: isVideo
                ? (compositeVisible
                    ? "Open this clip in Composite."
                    : "Create an unsaved Talk & Composite project with this clip and its edits.")
                : "Composite accepts video clips."
        ) {
            workspace.openInComposite(url)
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: "Find Similar",
            symbol: "sparkles",
            toolTip: "Show media visually similar to this item."
        ) {
            workspace.semantic.findSimilar(to: url)
        }

        // 2. Selection
        LuttyNativeMenu.addSeparator(to: menu)
        let selectionTitle = !selectable
            ? "Add to Selection (not in library)"
            : (selected ? "Remove from Selection" : "Add to Selection")
        LuttyNativeMenu.addItem(
            to: menu,
            title: selectionTitle,
            symbol: selected ? "checkmark.circle.fill" : "circle",
            enabled: selectable,
            toolTip: !selectable ? "Open this file in the library before adding it to the selection." : nil
        ) {
            workspace.toggleSelection(url, extends: false)
        }

        // 3. Mark (+ burst group actions in Cull, + clip-version stack actions when applicable)
        LuttyNativeMenu.addSeparator(to: menu)
        let menuTargets: Set<URL> = selectable ? workspace.editPasteTargets(clicked: url) : [url]
        let marksLoaded = workspace.libraryMarksLoaded
        for mark in MediaMark.allCases {
            // P, X and U act on the preview, so the key hint is left off when the menu acts on a selection.
            let base = menuTargets.count > 1
                ? LibrarySelection.title(MediaMarkMenu.name(for: mark), count: menuTargets.count)
                : MediaMarkMenu.actionTitle(for: mark)
            let isCurrentMark = menuTargets.allSatisfy { workspace.workflow.mark(for: $0) == mark }
            let title: String
            if !marksLoaded {
                title = "\(base) (loading marks…)"
            } else if isCurrentMark {
                switch mark {
                case .pick: title = "\(base) (already five stars)"
                case .reject: title = "\(base) (already rejected)"
                case .unmarked: title = "\(base) (no stars)"
                }
            } else {
                title = base
            }
            LuttyNativeMenu.addItem(
                to: menu,
                title: title,
                symbol: mark.icon,
                checked: isCurrentMark && mark != .unmarked,
                enabled: marksLoaded && !isCurrentMark,
                toolTip: !marksLoaded ? "Library marks are still loading."
                    : menuTargets.count > 1 ? "Changes all \(menuTargets.count) selected files. ⌘Z undoes it." : nil
            ) {
                workspace.markFiles(mark, urls: menuTargets)
            }
        }

        if let companion = workspace.picturePairs.companion(of: url), let raw = workspace.picturePairs.raw(of: url) {
            let isOne = workspace.picturePairs.isHidden(companion)
            let problem = isOne ? nil : workspace.showAsOnePictureProblem(url)
            LuttyNativeMenu.addItem(
                to: menu,
                title: isOne ? "Show Both Files" : "Show RAW and \(companion.pathExtension.uppercased()) as One Picture",
                symbol: isOne ? "square.on.square" : "square",
                enabled: problem == nil,
                toolTip: problem ?? (isOne ? "Also lists \(companion.lastPathComponent), so you can use it on its own."
                    : "Lists only \(raw.lastPathComponent). Both files stay in the project.")
            ) {
                workspace.setShowsBothFiles(isOne, of: url)
            }
        }

        if isCull {
            let group = cull.group(for: url)
            let bestPicked = group.map { workspace.workflow.mark(for: $0.bestURL) == .pick } ?? false
            let pickBestTitle: String = if group == nil {
                "Five Stars for the Best of the Burst (not in a burst)"
            } else if !marksLoaded {
                "Five Stars for the Best of the Burst (loading marks…)"
            } else if bestPicked {
                "Five Stars for the Best of the Burst (already five stars)"
            } else {
                "Five Stars for the Best of the Burst"
            }
            LuttyNativeMenu.addItem(
                to: menu,
                title: pickBestTitle,
                symbol: "star",
                enabled: group != nil && marksLoaded && !bestPicked,
                toolTip: group == nil ? "This picture is not in a burst." : nil
            ) {
                workspace.cullPickBest(inGroupOf: url)
            }

            let othersRejected = group.map { g in
                g.members.allSatisfy { $0 == url || workspace.workflow.mark(for: $0) == .reject }
            } ?? false
            let rejectOthersTitle: String = if group == nil {
                "Reject the Rest of the Burst (not in a burst)"
            } else if !marksLoaded {
                "Reject the Rest of the Burst (loading marks…)"
            } else if othersRejected {
                "Reject the Rest of the Burst (already rejected)"
            } else {
                "Reject the Rest of the Burst"
            }
            LuttyNativeMenu.addItem(
                to: menu,
                title: rejectOthersTitle,
                symbol: "xmark.circle",
                enabled: group != nil && marksLoaded && !othersRejected,
                toolTip: group == nil ? "This picture is not in a burst." : nil
            ) {
                workspace.cullRejectOthers(keeping: url)
            }
        }

        if let stack = versions.stack(for: url) {
            let member = versions.member(for: url)
            let isKeeper = versions.isKeeper(url)
            let hasDuplicates = stack.members.contains { MediaVersions.isFlaggedDuplicate($0, in: stack) }
            let confirmedTrims = versions.confirmedTrimMembers(in: stack)

            LuttyNativeMenu.addSeparator(to: menu)
            let keeperPicked = workspace.workflow.mark(for: stack.keeperURL) == .pick
            LuttyNativeMenu.addItem(
                to: menu,
                title: keeperPicked ? "Five Stars for the Keeper (already five stars)" : "Five Stars for the Keeper",
                symbol: "film.stack",
                enabled: marksLoaded && !keeperPicked
            ) {
                workspace.pickVersionKeeper(for: url)
            }
            if hasDuplicates {
                LuttyNativeMenu.addItem(
                    to: menu,
                    title: "Reject Duplicates in Stack",
                    symbol: "xmark.circle",
                    enabled: marksLoaded
                ) {
                    workspace.rejectVersionDuplicates(inStackOf: url)
                }
            }
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Reject Other Versions",
                symbol: "minus.circle",
                enabled: marksLoaded
            ) {
                workspace.rejectOtherVersions(keeping: url)
            }
            if let member, member.isConfirmedTrim, member.range?.isValid == true {
                LuttyNativeMenu.addItem(to: menu, title: "Add Trim Moment to Keeper", symbol: "bookmark.fill") {
                    workspace.addTrimMoment(for: url)
                }
            } else if isKeeper, !confirmedTrims.isEmpty {
                let trimTitle = confirmedTrims.count == 1
                    ? "Add Trim Moment to Keeper"
                    : "Add \(confirmedTrims.count) Trim Moments to Keeper"
                LuttyNativeMenu.addItem(to: menu, title: trimTitle, symbol: "bookmark.fill") {
                    workspace.addConfirmedTrimMoments(inStackOf: url)
                }
            }
        }

        // 4. Edits
        LuttyNativeMenu.addSeparator(to: menu)
        let pasteTargets = selectable ? workspace.editPasteTargets(clicked: url) : Set<URL>()
        let recipients = workspace.pasteRecipients(pasteTargets)
        let pasteProblem = pasteTargets.isEmpty ? "Add this file to the library before pasting edits."
            : workspace.pasteEditsUnavailableReason(targets: pasteTargets)
        let canPaste = pasteProblem == nil
        let pasteSuffix = pasteTargets.isEmpty ? " (not in library)"
            : !workspace.canPasteEdits ? " (nothing copied)"
            : recipients.isEmpty ? " (copied from this file)" : ""
        let pasteTip = pasteProblem ?? (recipients.count > 1
            ? "Changes \(recipients.count) selected files. One Undo restores them."
            : "Changes this file only.")

        LuttyNativeMenu.addItem(to: menu, title: ShortcutAction.copyEdits.menuTitle("Copy Edits"), symbol: "doc.on.doc") {
            workspace.copyEdits(from: url)
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: workspace.pasteEditsTitle(targets: pasteTargets, onScreen: url) + pasteSuffix,
            symbol: "doc.on.clipboard",
            enabled: canPaste,
            toolTip: pasteTip
        ) {
            workspace.pasteEdits(to: pasteTargets)
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: "Paste Special…\(pasteSuffix)",
            symbol: "list.bullet.clipboard",
            enabled: canPaste,
            toolTip: pasteTip
        ) {
            workspace.pasteEditsSpecial(to: pasteTargets)
        }
        let copyProblem = workspace.virtualCopyProblem(url)
        LuttyNativeMenu.addItem(
            to: menu,
            title: Workspace.createVirtualCopyLabel,
            symbol: "plus.square.on.square",
            enabled: copyProblem == nil,
            toolTip: copyProblem ?? Workspace.createVirtualCopyDetail
        ) {
            workspace.askForVirtualCopy(of: url)
        }
        let previous = workspace.previousEditedMedia(excluding: url)
        let canApplyPrevious = previous != nil && !EditClipboard.shared.applying
            && pasteTargets.contains(where: { $0 != previous })
        let previousTitle = previous.map { ShortcutAction.sameAsPrevious.menuTitle("Same as \(workspace.mediaTitle($0))") }
            ?? "Same as Previous (no prior edit)"
        LuttyNativeMenu.addItem(
            to: menu,
            title: previousTitle,
            symbol: "arrow.uturn.backward",
            enabled: canApplyPrevious,
            toolTip: canApplyPrevious ? "Apply the most recently edited file's adjustments here." : "Edit another file first."
        ) {
            workspace.applyPreviousEdits(to: pasteTargets, relativeTo: url)
        }
        if pasteTargets.count >= 2 {
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Link Look",
                symbol: "link",
                toolTip: "Keeps the look of these \(pasteTargets.count) files in step. Each keeps its own adjustments and masks."
            ) {
                workspace.linkLooks(pasteTargets)
            }
        }
        if pasteTargets.contains(where: { workspace.isLookLinked($0) }) {
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Unlink Look",
                symbol: "minus.circle",
                toolTip: "Takes \(pasteTargets.count == 1 ? "this file" : "these files") out of their linked look. They keep how they look now."
            ) {
                workspace.unlinkLooks(pasteTargets)
            }
        }
        if workspace.canOfferMatchCameraClocks(targets: pasteTargets, preferredReference: workspace.selection ?? url) {
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Match Camera Clocks",
                symbol: "clock",
                toolTip: "Shifts the other camera’s capture times so these two pictures share the same moment. ⌘Z undoes it."
            ) {
                workspace.matchCameraClocks(targets: pasteTargets, preferredReference: workspace.selection ?? url)
            }
        }
        if workspace.hasCameraClockCorrections {
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Reset Camera Clocks",
                symbol: "clock.arrow.circlepath",
                toolTip: "Clears all camera clock corrections in this project. ⌘Z undoes it."
            ) {
                workspace.resetCameraClocks()
            }
        }

        let currentSelection = workspace.selection
        let isMatchRunning = workspace.shotMatchState.isRunning
        let canEditMatch = workspace.canEditActiveShotMatch
        let canUseReference = currentSelection != nil && canEditMatch && !isMatchRunning
        let useRefTitle = canUseReference
            ? "Use as Match Reference"
            : (isMatchRunning ? "Use as Match Reference (match running)" : "Use as Match Reference (select a file first)")
        LuttyNativeMenu.addItem(
            to: menu,
            title: useRefTitle,
            enabled: canUseReference,
            toolTip: canUseReference ? "Choose this file as the reference in the Match to… picker." : nil
        ) {
            workspace.openMatchPicker(pendingReference: url)
        }

        let matchBaseTitle: String = {
            if workspace.isEditingShotPicture, let shot = workspace.activeShotPictureShot {
                return "Match Shot \(shot.index) to This"
            }
            return "Match Current File to This"
        }()
        let canMatchCurrent = currentSelection != nil && currentSelection != url && canEditMatch && !isMatchRunning
        let matchTitle: String = if canMatchCurrent {
            matchBaseTitle
        } else if isMatchRunning {
            "\(matchBaseTitle) (match running)"
        } else if currentSelection == url {
            "\(matchBaseTitle) (already in preview)"
        } else {
            "\(matchBaseTitle) (select another file)"
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: matchTitle,
            enabled: canMatchCurrent,
            toolTip: canMatchCurrent
                ? "Compute and apply a Match Layer on the current file using this file as the reference."
                : nil
        ) {
            workspace.matchCurrent(to: .file(url: url))
        }

        // 5. Make
        LuttyNativeMenu.addSeparator(to: menu)
        if workspace.supportsCollections {
            CollectionAddNativeMenu.addSubmenu(
                to: menu,
                workspace: workspace,
                files: Array(menuTargets),
                enabled: selectable
            )
        }
        if workspace.supportsClips && menuTargets.count == 1 && GradeEngine.isVideo(url) {
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Make Clip Sequence…",
                symbol: "film.stack",
                enabled: selectable,
                toolTip: "Split this video into a numbered sequence of short clips to review and export."
            ) {
                workspace.clips.open(film: url)
            }
        }
        let canMakeReel = workspace.batchSelection.count >= 2
        let reelVisible = workspace.activeTabPolicy.isVisible(.unify)
        let reelMenuTitle = reelVisible ? "Make Reel from Selection" : "Make Reel from Selection…"
        LuttyNativeMenu.addItem(
            to: menu,
            title: canMakeReel ? reelMenuTitle : "\(reelMenuTitle) (select 2 or more files)",
            symbol: Page.unify.icon,
            enabled: canMakeReel,
            toolTip: canMakeReel
                ? (reelVisible
                    ? "Add the \(workspace.batchSelection.count) selected files to the Reel."
                    : "Create an unsaved Reel project from the \(workspace.batchSelection.count) selected files.")
                : "Select 2 or more files first."
        ) {
            workspace.makeReelFromSelection()
        }
        if workspace.batchSelection.count >= 2 {
            let composeTitle = compositeVisible
                ? "Compose Selected in Composite"
                : "Open Selected in Composite Project…"
            LuttyNativeMenu.addItem(to: menu, title: composeTitle) {
                workspace.composeSelectedInComposite()
            }
        }

        // 6. Files
        LuttyNativeMenu.addSeparator(to: menu)
        if (workspace.activeProject?.kind ?? .mediaEdit) == .mediaEdit {
            LuttyNativeMenu.addItem(
                to: menu,
                title: LibrarySelection.title("Export", count: menuTargets.count) + "…",
                symbol: "square.and.arrow.up",
                enabled: selectable,
                toolTip: menuTargets.count > 1
                    ? "Open Export with the \(menuTargets.count) selected files." : "Open Export with this file."
            ) {
                if menuTargets.count > 1 {
                    workspace.openExport(once: .selected)
                } else {
                    workspace.chooseMedia(url, modifiers: [])
                    workspace.openExport(once: .current)
                }
            }
        }
        let whatsAppTargets = menuTargets.count > 1
            ? LibrarySelection.ordered(menuTargets, shown: workspace.visibleMedia, library: workspace.media)
            : [url]
        let whatsAppTitle = menuTargets.count > 1
            ? "Copy \(menuTargets.count) Files for WhatsApp"
            : ShortcutAction.copyForWhatsApp.menuTitle("Copy for WhatsApp")
        let whatsAppDisabled = workspace.copyForWhatsAppUnavailableReason(for: whatsAppTargets)
        LuttyNativeMenu.addItem(
            to: menu,
            title: whatsAppTitle,
            symbol: "doc.on.doc",
            enabled: whatsAppDisabled == nil,
            toolTip: whatsAppDisabled ?? (menuTargets.count > 1
                ? "Export the \(menuTargets.count) selected files for WhatsApp and copy them to paste with ⌘V."
                : "Export this file for WhatsApp and copy it to paste with ⌘V.")
        ) {
            workspace.copyForWhatsApp(urls: whatsAppTargets)
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: "Show in Finder",
            symbol: "folder",
            toolTip: menuTargets.count > 1
                ? "Show the \(menuTargets.count) original files in Finder." : "Show the original file in Finder."
        ) {
            workspace.revealOriginalsInFinder(Array(menuTargets))
        }
        LuttyNativeMenu.addSeparator(to: menu)
        if workspace.activeProject?.kind == .mediaEdit, menuTargets.count == 1, VirtualCopyKey.isCopy(url.path) {
            let renameProblem = workspace.renameVirtualCopyProblem(url)
            LuttyNativeMenu.addItem(
                to: menu,
                title: Workspace.renameVirtualCopyLabel,
                symbol: "pencil",
                enabled: renameProblem == nil,
                toolTip: renameProblem ?? Workspace.renameVirtualCopyDetail
            ) {
                workspace.askToRenameVirtualCopy(url)
            }
        }
        let removeProblem = workspace.removeFromProjectProblem(menuTargets)
        LuttyNativeMenu.addItem(
            to: menu,
            title: menuTargets.count > 1
                ? "Remove \(menuTargets.count) Files from Project" : Workspace.removeFromProjectLabel(url),
            symbol: "minus.circle",
            enabled: removeProblem == nil,
            toolTip: removeProblem ?? Workspace.removeFromProjectDetail(menuTargets)
        ) {
            workspace.removeFromProject(menuTargets)
        }

        LuttyNativeMenu.trimTrailingSeparators(in: menu)
        return menu
    }
}

/// Shared menu items for the labelled **Frame ▾** capture & Reel Cover menu (`UX-033`, Plan 117 §2.3).
struct SaveFrameMenuItems: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        let canCapture = workspace.isVideo && workspace.duration > 0
        Button("Save Frame to Exports", systemImage: "square.and.arrow.down", action: workspace.saveCurrentFrameToExports)
            .menuShortcut(.grabFrame, in: settings.shortcuts)
            .disabled(!canCapture)
            .help(canCapture
                  ? "Save this graded frame directly to the project's Exports folder and list it in Recent Exports."
                  : "Select a video first.")
        Button("Save Frame As…", systemImage: "square.and.arrow.down.on.square", action: workspace.saveCurrentFrame)
            .disabled(!canCapture)
            .help(canCapture ? "Choose a location and format (PNG or JPEG) to save this graded frame at full resolution." : "Select a video first.")
        Button("Copy Graded Frame", systemImage: "doc.on.doc", action: workspace.copyCurrentFrame)
            .menuShortcut(.copyFrame, in: settings.shortcuts)
            .disabled(!canCapture)
            .help(canCapture ? "Copy this graded frame to the clipboard at full resolution." : "Select a video first.")
        Divider()
        Button("Set Playhead as Reel Cover", systemImage: "pin", action: workspace.setReelCoverToPlayhead)
            .menuShortcut(.setReelCover, in: settings.shortcuts)
            .disabled(!canCapture)
            .help(canCapture
                  ? "Use the current playhead frame as this clip's Instagram Reel Cover image (exported as <stem>__cover.jpg)."
                  : "Select a video first.")
        Divider()
        Button("Find Frames…", systemImage: "film.stack", action: workspace.openFrameFinder)
            .disabled(!canCapture)
            .help(canCapture
                  ? "Find still pictures in this video by what is said, by time or by moment, and export them."
                  : "Select a video first.")
    }
}

/// Plain-language Moments menu items ordered by consequence (`UX-033`, `UXP-5`, `UXP-9`, `UXP-10`).
struct TransportMomentsMenuItems: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var moments: MomentsController
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        let selectedVideoCount = workspace.batchSelection.count { GradeEngine.isVideo($0) }
        let useMultiScope = selectedVideoCount > 1
        let findTitle = useMultiScope
            ? "Find Moments in \(selectedVideoCount) Selected Videos"
            : "Find Moments"
        let findAvailability = useMultiScope
            ? workspace.findMomentsInFolderAvailability
            : workspace.findMomentsAvailability

        Button(findTitle) {
            if useMultiScope {
                workspace.findMomentsInFolder()
            } else {
                workspace.findMomentsForCurrent()
            }
        }
        .menuShortcut(.findMoments, in: settings.shortcuts)
        .disabled(findAvailability.isDisabled)
        .help(findAvailability.menuHelpTag ?? "Analyse sound and motion to suggest lively moments.")

        let addAvailability = workspace.addMomentAvailability
        Button("Add Moment at Playhead") { workspace.addMoment(at: workspace.playhead) }
            .menuShortcut(.addMoment, in: settings.shortcuts)
            .disabled(addAvailability.isDisabled)
            .help(addAvailability.menuHelpTag ?? "Mark a moment around the playhead (2 s before, 3 s after).")

        Divider()

        let playAvailability = workspace.playMomentsOnlyAvailability
        Button {
            workspace.togglePlayMomentsOnly()
        } label: {
            if moments.playMomentsOnly {
                Label("Play Moments Only", systemImage: "checkmark")
            } else {
                Text(playAvailability.isDisabled ? "Play Moments Only (no moments yet)" : "Play Moments Only")
            }
        }
        .disabled(playAvailability.isDisabled)
        .help(playAvailability.menuHelpTag ?? "Play only the marked moments and skip the rest.")

        Divider()

        let keepOnlyAvailability = workspace.keepOnlyMomentsAvailability
        Button(keepOnlyAvailability.isDisabled ? "Keep Only Moments (no moments yet)" : "Keep Only Moments") {
            workspace.keepOnlyMoments()
        }
        .disabled(keepOnlyAvailability.isDisabled)
        .help(keepOnlyAvailability.menuHelpTag ?? "Removes everything outside the moments. ⌘Z restores it.")

        let clearAvailability = workspace.clearMomentSuggestionsAvailability
        Button(clearAvailability.isDisabled ? "Clear Suggested Moments (no suggestions)" : "Clear Suggested Moments") {
            workspace.clearMomentSuggestionsForCurrent()
        }
        .disabled(clearAvailability.isDisabled)
        .help(clearAvailability.menuHelpTag ?? "Remove unkept automatic suggestions from this clip.")
    }
}

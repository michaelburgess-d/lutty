import AppKit
import CoreImage
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

extension Workspace {
    func quickExport() {
        quickExportActiveProject()
    }

    /// Makes the selection every file marked Pick, and only those.
    func selectPicks() {
        batchSelection = Set(media.filter { workflow.mark(for: $0) == .pick })
        selectionAnchor = nil
    }

    /// Targets marked by keyboard shortcuts: the selection on Batch, or the selection containing the current file on Media.
    var markTargets: Set<URL> { page == .batch ? batchSelection : selectedTargets }

    /// Marks the selection on Batch; on Media, the selection when the current file is in it, or the current file.
    func markCurrent(_ mark: MediaMark) {
        guard libraryMarksLoaded, page == .media || page == .batch else { return }
        let targets = markTargets
        guard !targets.isEmpty else { return }
        let changedCount = targets.count { workflow.mark(for: $0) != mark }
        if markMedia(mark, urls: targets) {
            reportWorkflowStatus(Self.markStatusMessage(mark, count: changedCount))
        }
        tutorials.perform(.mark(mark))
        afterMarkingCurrent(mark, targets: targets)
    }

    private static func markStatusMessage(_ mark: MediaMark, count: Int) -> String {
        switch mark {
        case .pick: count == 1 ? "Marked Pick" : "Marked \(count) Picks"
        case .reject: count == 1 ? "Marked Reject" : "Marked \(count) Rejects"
        case .unmarked: count == 1 ? "Cleared mark" : "Cleared \(count) marks"
        }
    }

    func saveCurrentFrame() {
        guard let source = selection, isVideo else { return }
        let exactTime = currentDisplayedFrameCMTime
        let fallbackTime = overlayTime ?? playhead
        var decision = grade
        let needsTokens = decision.textOverlays.contains { TextTokens.containsTokens($0.content) }
        let savedPlaces = needsTokens ? placeNames.savedNames : nil
        let tokenIndex = needsTokens ? textTokenIndex(for: source) : nil
        let cachedMetadata = needsTokens ? cachedTextTokenMetadata(for: source) : nil
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .jpeg]
        panel.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + "-frame.png"
        panel.directoryURL = source.deletingLastPathComponent()
        guard panel.runModal() == .OK, let path = panel.url else { return }
        if needsTokens, let cachedMetadata {
            decision.textTokenContext = TextTokenContext(source: source, metadata: cachedMetadata,
                                                         savedPlaces: savedPlaces, index: tokenIndex)
        }
        let frozenDecision = decision
        Task {
            reportWorkflowStatus("Rendering frame…")
            do {
                let destination = try await Task.detached(priority: .userInitiated) {
                    var names = ExportNames()
                    let target = names.allocate(path)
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
                reportWorkflowStatus("Saved \(destination.lastPathComponent).")
            } catch {
                reportWorkflowStatus(error.localizedDescription)
            }
        }
    }

    func copyCurrentFrame() {
        guard let source = selection, isVideo else { return }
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
                    guard let bytes = engine.context.pngRepresentation(of: frame.image, format: .RGBA8,
                                                                       colorSpace: GradeEngine.sRGB) else {
                        throw LuttyError.message("Could not encode the captured frame.")
                    }
                    return bytes
                }.value
                NSPasteboard.general.clearContents()
                guard NSPasteboard.general.setData(png, forType: .png) else {
                    throw LuttyError.message("Could not copy the frame to the clipboard.")
                }
                reportWorkflowStatus("Copied the full-resolution frame.")
            } catch {
                reportWorkflowStatus(error.localizedDescription)
            }
        }
    }
}

struct MediaMarkMenu: View {
    let current: MediaMark
    var enabled: Bool = true
    let apply: (MediaMark) -> Void

    static func actionTitle(for mark: MediaMark) -> String {
        switch mark {
        case .pick: "Pick  P"
        case .reject: "Reject  X"
        case .unmarked: "Clear Mark  U"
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
/// visible key hints (`Pick  P`, `Reject  X`, `Clear Mark  U`), and stable disabled-reason labels.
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
            title: "Quick Look Original  ⌘Y",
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
        let currentMark = workspace.workflow.mark(for: url)
        let marksLoaded = workspace.libraryMarksLoaded
        for mark in MediaMark.allCases {
            let base = MediaMarkMenu.actionTitle(for: mark)
            let isCurrentMark = (mark == currentMark)
            let title: String
            if !marksLoaded {
                title = "\(base) (loading marks…)"
            } else if isCurrentMark {
                switch mark {
                case .pick: title = "\(base) (already picked)"
                case .reject: title = "\(base) (already rejected)"
                case .unmarked: title = "\(base) (not marked)"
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
                toolTip: !marksLoaded ? "Library marks are still loading." : nil
            ) {
                workspace.markMedia(mark, urls: [url])
            }
        }

        if isCull {
            let group = cull.group(for: url)
            let bestPicked = group.map { workspace.workflow.mark(for: $0.bestURL) == .pick } ?? false
            let pickBestTitle: String = if group == nil {
                "Pick Best in Group (not in a burst group)"
            } else if !marksLoaded {
                "Pick Best in Group (loading marks…)"
            } else if bestPicked {
                "Pick Best in Group (already picked)"
            } else {
                "Pick Best in Group"
            }
            LuttyNativeMenu.addItem(
                to: menu,
                title: pickBestTitle,
                symbol: "star",
                enabled: group != nil && marksLoaded && !bestPicked,
                toolTip: group == nil ? "This file is not in a burst group." : nil
            ) {
                workspace.cullPickBest(inGroupOf: url)
            }

            let othersRejected = group.map { g in
                g.members.allSatisfy { $0 == url || workspace.workflow.mark(for: $0) == .reject }
            } ?? false
            let rejectOthersTitle: String = if group == nil {
                "Reject Others in Group (not in a burst group)"
            } else if !marksLoaded {
                "Reject Others in Group (loading marks…)"
            } else if othersRejected {
                "Reject Others in Group (others already rejected)"
            } else {
                "Reject Others in Group"
            }
            LuttyNativeMenu.addItem(
                to: menu,
                title: rejectOthersTitle,
                symbol: "xmark.circle",
                enabled: group != nil && marksLoaded && !othersRejected,
                toolTip: group == nil ? "This file is not in a burst group." : nil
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
                title: keeperPicked ? "Pick Keeper (already picked)" : "Pick Keeper",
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
        let canPaste = !pasteTargets.isEmpty && workspace.canPasteEdits
        let pasteSuffix = pasteTargets.isEmpty ? " (not in library)" : (workspace.canPasteEdits ? "" : " (nothing copied)")
        let pasteScopeTip: String? = if canPaste {
            pasteTargets.count > 1
                ? "Paste copied edits to \(pasteTargets.count) selected files."
                : "Paste copied edits to this file."
        } else {
            pasteTargets.isEmpty ? "Add this file to the library before pasting edits." : "Copy edits from another file first."
        }

        LuttyNativeMenu.addItem(to: menu, title: "Copy Edits  ⇧⌘C", symbol: "doc.on.doc") {
            workspace.copyEdits(from: url)
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: "Paste Edits  ⇧⌘V\(pasteSuffix)",
            symbol: "doc.on.clipboard",
            enabled: canPaste,
            toolTip: pasteScopeTip
        ) {
            workspace.pasteEdits(to: pasteTargets)
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: "Paste Special…  ⌥⇧⌘V\(pasteSuffix)",
            symbol: "list.bullet.clipboard",
            enabled: canPaste,
            toolTip: pasteScopeTip
        ) {
            workspace.pasteEditsSpecial(to: pasteTargets)
        }
        let previous = workspace.previousEditedMedia(excluding: url)
        let canApplyPrevious = previous != nil && !EditClipboard.shared.applying
            && pasteTargets.contains(where: { $0 != previous })
        let previousTitle = previous.map { "Same as \(workspace.mediaTitle($0))  ⌘D" }
            ?? "Same as Previous  ⌘D (no prior edit)"
        LuttyNativeMenu.addItem(
            to: menu,
            title: previousTitle,
            symbol: "arrow.uturn.backward",
            enabled: canApplyPrevious,
            toolTip: canApplyPrevious ? "Apply the most recently edited file's adjustments here." : "Edit another file first."
        ) {
            workspace.applyPreviousEdits(to: pasteTargets, relativeTo: url)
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

        LuttyNativeMenu.trimTrailingSeparators(in: menu)
        return menu
    }
}

/// Shared menu items for **Save Frame** (`UX-033`, `O-7`) used in the compact `Actions ▾` menu.
struct SaveFrameMenuItems: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        let canCapture = workspace.isVideo && workspace.duration > 0
        Button("Save Frame…", systemImage: "square.and.arrow.down", action: workspace.saveCurrentFrame)
            .menuShortcut(.grabFrame, in: settings.shortcuts)
            .disabled(!canCapture)
            .help(canCapture ? "Save this frame as a PNG or JPEG at full resolution." : "Select a video first.")
        Button("Copy Frame", systemImage: "document.on.document", action: workspace.copyCurrentFrame)
            .menuShortcut(.copyFrame, in: settings.shortcuts)
            .disabled(!canCapture)
            .help(canCapture ? "Copy this frame to the clipboard at full resolution." : "Select a video first.")
        Divider()
        Button("Set as Reel Cover", systemImage: "pin", action: workspace.setReelCoverToPlayhead)
            .disabled(!canCapture)
            .help(canCapture
                  ? "Use this frame as the reel cover, the opening still, when this clip is in a Unify reel."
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

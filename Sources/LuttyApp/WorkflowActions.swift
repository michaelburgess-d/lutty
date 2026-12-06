import AppKit
import CoreImage
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

extension Workspace {
    func quickExport() {
        guard let selection else {
            page = .export
            return
        }
        guard let configuration = workflow.lastExport, enqueueQuickExport(source: selection, configuration: configuration) else {
            page = .export
            return
        }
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

    var body: some View {
        ForEach(MediaMark.allCases, id: \.self) { mark in
            Button {
                apply(mark)
            } label: {
                Label(mark.title, systemImage: mark.icon)
            }
            .disabled(!enabled || mark == current)
        }
    }
}

/// Cull mode's group marks in a tile's right-click menu (plan 51), shown for files in a burst group. Each is one
/// undo step.
struct CullGroupMenu: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var cull: CullController
    let url: URL

    var body: some View {
        if let group = cull.group(for: url) {
            Divider()
            Button("Pick Best in Group", systemImage: "star") { workspace.cullPickBest(inGroupOf: url) }
                .disabled(!workspace.libraryMarksLoaded || workspace.workflow.mark(for: group.bestURL) == .pick)
            Button("Reject Others in Group", systemImage: "xmark.circle") { workspace.cullRejectOthers(keeping: url) }
                .disabled(!workspace.libraryMarksLoaded || group.members.allSatisfy { $0 == url || workspace.workflow.mark(for: $0) == .reject })
        }
    }
}

/// Permanent labelled **Save Frame** menu (`UX-026`, `UX-033`, `O-7`, `O-9`).
struct VideoFrameActions: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    var modeLockReason: String? = nil

    var body: some View {
        let disabledReason = modeLockReason ?? (workspace.duration <= 0 ? "Select a video first." : nil)
        Menu {
            SaveFrameMenuItems(workspace: workspace)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "camera")
                    .font(.system(size: LuttyTheme.trayGlyphSize, weight: .regular))
                    .foregroundStyle(LuttyTheme.primary)
                    .accessibilityHidden(true)
                Text("Save Frame")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(height: TrayIconButton.rowSize.height)
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(disabledReason != nil)
        .opacity(disabledReason != nil ? 0.42 : 1)
        .accessibilityLabel("Save Frame")
        .optionTooltip(
            "Save Frame",
            detail: disabledReason ?? "Save or copy this frame as an image at full resolution."
        )
    }
}

/// Shared menu items for **Save Frame** (`UX-033`, `O-7`) used both in the transport row and in the compact `Actions ▾` menu.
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

/// Permanent labelled **Moments** menu (`UX-025`, `UX-026`, `UX-033`, `O-9`) in the transport's Act on file group.
struct TransportMomentsControl: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var moments: MomentsController
    var modeLockReason: String? = nil

    init(workspace: Workspace, modeLockReason: String? = nil) {
        self.workspace = workspace
        _moments = ObservedObject(wrappedValue: workspace.moments)
        self.modeLockReason = modeLockReason
    }

    var body: some View {
        let active = moments.playMomentsOnly
        Menu {
            TransportMomentsMenuItems(workspace: workspace, moments: moments)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: active ? "sparkles.rectangle.stack.fill" : "sparkles")
                    .font(.system(size: LuttyTheme.trayGlyphSize, weight: .regular))
                    .foregroundStyle(active ? LuttyTheme.accent : LuttyTheme.primary)
                    .accessibilityHidden(true)
                Text("Moments")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(active ? LuttyTheme.accent : LuttyTheme.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(height: TrayIconButton.rowSize.height)
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(modeLockReason != nil)
        .opacity(modeLockReason != nil ? 0.42 : 1)
        .accessibilityLabel("Moments")
        .accessibilityValue(active ? "Playing moments only" : "")
        .optionTooltip(
            "Moments",
            detail: modeLockReason
                ?? "Find the lively parts of this clip. Press M during playback, or Find Moments to analyse sound and motion.",
            action: .findMoments
        )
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

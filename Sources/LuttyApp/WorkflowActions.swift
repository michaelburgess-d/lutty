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

struct VideoFrameActions: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        // A plain icon, like Play and the preview's controls on the same row (`TrayIconButton`).
        Menu {
            Button("Save Frame…", systemImage: "square.and.arrow.down", action: workspace.saveCurrentFrame)
            Button("Copy Frame", systemImage: "document.on.document", action: workspace.copyCurrentFrame)
            Divider()
            Button("Set as Reel Cover", systemImage: "pin", action: workspace.setReelCoverToPlayhead)
        } label: {
            Image(systemName: "camera")
                .font(.system(size: TrayIconButton.glyphSize, weight: .medium))
                .foregroundStyle(LuttyTheme.primary)
                .frame(width: TrayIconButton.rowSize.width, height: TrayIconButton.rowSize.height)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(workspace.duration <= 0)
        .accessibilityLabel("Grab Frame")
        .optionTooltip("Grab Frame", detail: "Save or copy the current video frame at full resolution.")
    }
}

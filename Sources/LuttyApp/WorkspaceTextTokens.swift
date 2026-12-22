import Foundation
import LuttyCore

/// Coordinates focusing the Level 1 inline text editor in `TextPanel` when a new text layer is added
/// (`UX-078`), and typing a title on the picture when a command asks for it.
@MainActor
final class TextInlineEditFocusBus: ObservableObject {
    static let shared = TextInlineEditFocusBus()

    struct Request: Equatable {
        let serial: Int
        let overlayID: UUID
        let selectAll: Bool
    }

    @Published private(set) var request: Request?
    private var serial = 0

    func focus(_ overlayID: UUID, selectAll: Bool) {
        serial += 1
        request = Request(serial: serial, overlayID: overlayID, selectAll: selectAll)
    }

    /// The title to type on the picture, until the viewer takes it.
    private(set) var canvasRequest: (overlayID: UUID, selectAll: Bool)?

    func typeOnCanvas(_ overlayID: UUID, selectAll: Bool) {
        request = nil
        canvasRequest = (overlayID, selectAll)
    }

    func takeCanvasRequest() -> (overlayID: UUID, selectAll: Bool)? {
        defer { canvasRequest = nil }
        return canvasRequest
    }

    func consume(serial: Int) {
        if request?.serial == serial {
            request = nil
        }
    }

    func clear() {
        request = nil
        canvasRequest = nil
    }
}

/// Side-effect-free hover and keyboard-focus preview coordinator for `Add Text` preset tiles (`UX-077`).
///
/// Wraps Wave 1's shared `HoverPreviewScheduler<TextPreset>`: hovering or keyboard-focusing a tile
/// builds a transient `TextOverlay` with the preset's real default words and asks the viewer to redraw.
/// It never writes `Workspace.grade`, undo history, or Automation records, and never leaks into export.
/// Batch 2 wires `applyHoverOverlay(to:page:hasSelection:)` into `Viewer.swift` alongside `applyHoverStyle(to:)`
/// and calls `cancel()` on Escape in `WorkspaceShortcuts.swift`.
@MainActor
final class TextPresetHoverPreviewHost: ObservableObject {
    static let shared = TextPresetHoverPreviewHost()

    let scheduler = HoverPreviewScheduler<TextPreset>()
    @Published private(set) var activePreset: TextPreset?
    @Published private(set) var activeOverlay: TextOverlay?
    @Published private(set) var revision: UInt64 = 0
    private weak var boundWorkspace: Workspace?

    init() {
        scheduler.onActiveChanged = { [weak self] preset in
            guard let self else { return }
            self.activePreset = preset
            self.activeOverlay = preset?.overlay()
            self.revision &+= 1
            self.boundWorkspace?.requestViewerRedraw()
        }
    }

    var hasActivePreview: Bool { activeOverlay != nil }

    func bind(workspace: Workspace) {
        boundWorkspace = workspace
    }

    func schedule(_ preset: TextPreset, workspace: Workspace) {
        boundWorkspace = workspace
        scheduler.schedule(preset) { [weak workspace] in
            guard let workspace else { return false }
            return workspace.page == .text && workspace.selection != nil
        }
    }

    func end(_ preset: TextPreset) {
        scheduler.end(preset)
    }

    func cancel() {
        scheduler.cancel()
    }

    /// Auditions the hovered text preset on a throwaway render `Grade` through the exact same
    /// `GradeEngine.compositeText` renderer used by export (`UXP-13`).
    func applyHoverOverlay(to grade: inout Grade, page: Page, hasSelection: Bool) {
        guard page == .text, hasSelection, let overlay = activeOverlay else { return }
        grade.textOverlays.append(overlay)
    }
}

/// On-demand capture metadata cache for text token rendering when `MediaCatalog` has not loaded an item yet.
@MainActor
final class TextTokenMetadataStore {
    var entries: [URL: MediaMetadata] = [:]
    var failed: Set<URL> = []
    var inFlight: Set<URL> = []
    var tasks: [URL: Task<Void, Never>] = [:]
}

@MainActor
extension Workspace {
    /// 1-based position of `url` in the active library order (`visibleMedia` / `visibleExamples`),
    /// falling back to all media and examples.
    func textTokenIndex(for url: URL) -> Int? {
        if let index = visibleMedia.firstIndex(of: url) { return index + 1 }
        if let index = workflow.visibleMarkedMedia(visibleExamples).firstIndex(of: url) { return index + 1 }
        if let index = media.firstIndex(of: url) { return index + 1 }
        if let index = examples.firstIndex(of: url) { return index + 1 }
        return nil
    }

    /// Cached capture metadata for `url`, preferring `mediaCatalog` and falling back to on-demand token reads.
    func cachedTextTokenMetadata(for url: URL) -> MediaMetadata? {
        mediaCatalog.metadata(for: url) ?? textTokenMetadata.entries[url]
    }

    /// Synchronously builds the `TextTokenContext` for `url` from currently available metadata, saved place
    /// names and the item's 1-based library index.
    func textTokenContext(for url: URL) -> TextTokenContext {
        TextTokenContext(
            source: url,
            metadata: cachedTextTokenMetadata(for: url),
            savedPlaces: placeNames.savedNames,
            index: textTokenIndex(for: url)
        )
    }

    /// Convenience `TextTokenContext` for the currently selected item, or `nil` when nothing is selected.
    var currentTextTokenContext: TextTokenContext? {
        selection.map { textTokenContext(for: $0) }
    }

    /// True while an on-demand metadata load for `url` is still running.
    func isLoadingTextTokenMetadata(for url: URL) -> Bool {
        textTokenMetadata.inFlight.contains(url)
    }

    /// Token issues to show in the UI for `overlay` on `url`, suppressing transient metadata-dependent
    /// empty warnings while metadata is still loading and deduplicating repeated issues in order.
    func visibleTextTokenIssues(for overlay: TextOverlay, url: URL) -> [TextTokens.Issue] {
        let issues = TextTokens.resolve(overlay.content, in: textTokenContext(for: url)).issues
        let loading = isLoadingTextTokenMetadata(for: url)
        var seen = Set<TextTokens.Issue>()
        return issues.filter { issue in
            if loading {
                switch issue {
                case .unknown, .empty(.name, _), .empty(.index, _), .empty(.title, _):
                    break
                case .empty(.date, _), .empty(.time, _), .empty(.place, _), .empty(.camera, _):
                    return false
                }
            }
            return seen.insert(issue).inserted
        }
    }

    /// Triggers an on-demand metadata read for `url` when it has token overlays (or when `force` is true)
    /// and no metadata yet, publishing and redrawing the viewer once the metadata arrives.
    func ensureTextTokenMetadata(for url: URL, force: Bool = false) {
        if !force {
            let overlays = url == selection ? grade.textOverlays : resolvedGrade(for: url).textOverlays
            guard overlays.contains(where: { TextTokens.containsTokens($0.content) }) else { return }
        }
        fetchTextTokenMetadataIfNeeded(for: url)
    }

    /// Cancels and clears cached on-demand token metadata for one file or the entire workspace.
    func resetTextTokenMetadata(for url: URL? = nil) {
        if let url {
            textTokenMetadata.tasks.removeValue(forKey: url)?.cancel()
            textTokenMetadata.inFlight.remove(url)
            textTokenMetadata.failed.remove(url)
            textTokenMetadata.entries.removeValue(forKey: url)
        } else {
            for task in textTokenMetadata.tasks.values {
                task.cancel()
            }
            textTokenMetadata.tasks.removeAll()
            textTokenMetadata.inFlight.removeAll()
            textTokenMetadata.failed.removeAll()
            textTokenMetadata.entries.removeAll()
        }
    }

    /// Clears failed on-demand token metadata attempts so a refresh can retry them.
    func clearFailedTextTokenMetadata() {
        textTokenMetadata.failed.removeAll()
    }

    private func fetchTextTokenMetadataIfNeeded(for url: URL) {
        guard cachedTextTokenMetadata(for: url) == nil,
              !textTokenMetadata.inFlight.contains(url),
              !textTokenMetadata.failed.contains(url) else { return }
        textTokenMetadata.inFlight.insert(url)
        textTokenMetadata.tasks[url] = Task { [weak self] in
            let read = Task.detached(priority: .userInitiated) { () -> MediaMetadata? in
                if let catalog = try? await MediaMetadataReader.readCatalog([url]),
                   let metadata = catalog[url] {
                    return metadata
                }
                return try? await MediaMetadataReader.read(url)
            }
            let metadata = await withTaskCancellationHandler(
                operation: { await read.value },
                onCancel: { read.cancel() }
            )
            guard let self else { return }
            self.textTokenMetadata.inFlight.remove(url)
            self.textTokenMetadata.tasks[url] = nil
            guard !Task.isCancelled else { return }
            if let metadata {
                self.textTokenMetadata.entries[url] = metadata
                self.objectWillChange.send()
                if self.selection == url {
                    self.requestViewerRedraw()
                }
            } else {
                self.textTokenMetadata.failed.insert(url)
                self.objectWillChange.send()
            }
        }
    }

    /// Runs `work` synchronously when every file in `files` with token overlays already has metadata
    /// (or has already been attempted). Otherwise reads the missing metadata off the main actor, tracks it
    /// on `exportPreparation` and `jobs`, caches it, and invokes `work` afterwards, returning `false`.
    func whenTextTokenMetadataKnown(_ files: [URL], _ work: @escaping @MainActor () -> Void) -> Bool {
        var seen = Set<URL>()
        let pending = files.filter { url in
            guard seen.insert(url).inserted,
                  cachedTextTokenMetadata(for: url) == nil,
                  !textTokenMetadata.failed.contains(url) else { return false }
            let overlays = url == selection ? grade.textOverlays : resolvedGrade(for: url).textOverlays
            return overlays.contains { TextTokens.containsTokens($0.content) }
        }
        guard !pending.isEmpty else { return true }
        guard exportPreparation == nil else {
            // Another export is reading its details. This one starts when that is done.
            exportsAwaitingPreparation.append(work)
            status = "This export starts when the one before it is ready."
            return false
        }
        let prepID = UUID()
        let detail = pending.count == 1 ? "1 item" : "\(pending.count) items"
        status = "Preparing export metadata…"
        let task = Task { [weak self] in
            let read = Task.detached(priority: .userInitiated) { () -> [URL: MediaMetadata] in
                if let catalog = try? await MediaMetadataReader.readCatalog(pending) {
                    return catalog
                }
                guard !Task.isCancelled else { return [:] }
                var results: [URL: MediaMetadata] = [:]
                for url in pending {
                    guard !Task.isCancelled else { break }
                    if let metadata = try? await MediaMetadataReader.read(url) {
                        results[url] = metadata
                    }
                }
                return results
            }
            let results = await withTaskCancellationHandler(
                operation: { await read.value },
                onCancel: { read.cancel() }
            )
            guard let self else { return }
            if self.exportPreparation?.id == prepID {
                self.exportPreparation = nil
            }
            if Task.isCancelled {
                self.jobs.finish(prepID, state: .cancelled)
                self.startExportsAwaitingPreparation()
                return
            }
            var changed = false
            for url in pending {
                if let metadata = results[url] {
                    self.textTokenMetadata.entries[url] = metadata
                    changed = true
                } else if self.textTokenMetadata.failed.insert(url).inserted {
                    changed = true
                }
            }
            if changed { self.objectWillChange.send() }
            self.jobs.finish(prepID, state: .completed)
            work()
            self.startExportsAwaitingPreparation()
        }
        exportPreparation = (id: prepID, task: task)
        jobs.queue([
            BackgroundJob(
                id: prepID,
                title: "Preparing export metadata",
                kind: .export,
                state: .running,
                detail: detail
            ),
        ]) { _ in
            task.cancel()
        }
        return false
    }

    /// Starts what was asked for while an export was preparing. Any that needs details of its own prepares in turn.
    private func startExportsAwaitingPreparation() {
        let waiting = exportsAwaitingPreparation
        exportsAwaitingPreparation = []
        for start in waiting { start() }
    }
}

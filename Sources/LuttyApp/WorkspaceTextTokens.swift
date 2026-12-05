import Foundation
import LuttyCore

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
    /// 1-based position of `url` in the active library order (`visibleMedia`), falling back to all media.
    func textTokenIndex(for url: URL) -> Int? {
        if let index = visibleMedia.firstIndex(of: url) { return index + 1 }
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
    /// empty warnings while metadata is still loading.
    func visibleTextTokenIssues(for overlay: TextOverlay, url: URL) -> [TextTokens.Issue] {
        let issues = TextTokens.resolve(overlay.content, in: textTokenContext(for: url)).issues
        guard isLoadingTextTokenMetadata(for: url) else { return issues }
        return issues.filter { issue in
            switch issue {
            case .unknown, .empty(.name, _), .empty(.index, _):
                return true
            case .empty(.date, _), .empty(.time, _), .empty(.place, _), .empty(.camera, _):
                return false
            }
        }
    }

    /// Triggers an on-demand metadata read for `url` when it has token overlays and no metadata yet,
    /// publishing and redrawing the viewer once the metadata arrives.
    func ensureTextTokenMetadata(for url: URL) {
        let overlays = url == selection ? grade.textOverlays : resolvedGrade(for: url).textOverlays
        guard overlays.contains(where: { TextTokens.containsTokens($0.content) }) else { return }
        fetchTextTokenMetadataIfNeeded(for: url)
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
    /// (or has already been attempted). Otherwise reads the missing metadata off the main actor, caches it,
    /// and invokes `work` afterwards, returning `false`.
    func whenTextTokenMetadataKnown(_ files: [URL], _ work: @escaping @MainActor () -> Void) -> Bool {
        let pending = files.filter { url in
            guard cachedTextTokenMetadata(for: url) == nil,
                  !textTokenMetadata.failed.contains(url) else { return false }
            let overlays = url == selection ? grade.textOverlays : resolvedGrade(for: url).textOverlays
            return overlays.contains { TextTokens.containsTokens($0.content) }
        }
        guard !pending.isEmpty else { return true }
        Task { [weak self] in
            let read = Task.detached(priority: .userInitiated) { () -> [URL: MediaMetadata] in
                if let catalog = try? await MediaMetadataReader.readCatalog(pending) {
                    return catalog
                }
                var results: [URL: MediaMetadata] = [:]
                for url in pending {
                    if let metadata = try? await MediaMetadataReader.read(url) {
                        results[url] = metadata
                    }
                }
                return results
            }
            let results = await read.value
            guard let self else { return }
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
            work()
        }
        return false
    }
}

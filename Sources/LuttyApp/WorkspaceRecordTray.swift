import Foundation
import LuttyCore
import SwiftUI

/// Which media pool `MediaSelector` browses while on the Record tab.
enum TrayMediaScope: String, CaseIterable, Identifiable, Equatable, Sendable {
    case library = "Library"
    case takes = "Takes"

    var id: Self { self }
}

/// Session-only Record tray state shared by `MediaSelector`, `Workspace`, and `WorkspaceShortcuts`.
@MainActor
final class RecordTrayState: ObservableObject {
    @Published var scope: TrayMediaScope = .library
    @Published var filterInCompositeOnly = false
}

/// Active round-trip breadcrumb state when jumping from `Composite` to edit a source in
/// `Styles` / `Picture` / `Audio` (`"← Back to Composite"` pill in `StatusLine`).
@MainActor
final class CompositeReturnState: ObservableObject {
    @Published var returnSourceURL: URL? = nil
    @Published var returnLabel: String? = nil

    var isActive: Bool { returnSourceURL != nil }
}

@MainActor
extension Workspace {
    private static let compositeNLEStates = NSMapTable<AnyObject, NLETimelineViewState>.weakToStrongObjects()

    /// Per-workspace UI state (zoom, magnetic snapping, hover, scroll offset) for `CompositeTimeline`.
    var compositeNLETimelineState: NLETimelineViewState {
        if let existing = Self.compositeNLEStates.object(forKey: self) {
            return existing
        }
        let created = NLETimelineViewState()
        Self.compositeNLEStates.setObject(created, forKey: self)
        return created
    }

    /// Filtered Session Takes media URLs matching the shared search and kind filters.
    var filteredSessionTakes: [URL] {
        guard let takes = loadedRecord?.sessionTakeMediaURLs, !takes.isEmpty else { return [] }
        let search = mediaSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = mediaKind
        return takes.filter { url in
            let isVid = GradeEngine.isVideo(url)
            let isStill = GradeEngine.isStill(url)
            switch kind {
            case .all: break
            case .video: if !isVid { return false }
            case .still: if !isStill { return false }
            }
            if !search.isEmpty {
                let matchesFile = url.lastPathComponent.localizedCaseInsensitiveContains(search)
                let matchesParent = url.deletingLastPathComponent().lastPathComponent.localizedCaseInsensitiveContains(search)
                if !matchesFile && !matchesParent { return false }
            }
            return true
        }
    }

    /// Takes the ordered `batchSelection` (or `[selection]` fallback), switches to `Composite`,
    /// imports the files with smart role inference, and fits the recommended starter layout — or spawns a
    /// new Talk & Composite project from the selection when the active project has no Composite tab.
    func composeSelectedInComposite() {
        var ordered = LibrarySelection.ordered(batchSelection, shown: visibleMedia, library: media)
        if ordered.isEmpty, let selection {
            ordered = [selection]
        }
        guard !ordered.isEmpty else {
            status = "Select media files to compose in Composite."
            return
        }
        guard activeTabPolicy.isVisible(.composite) else {
            Task { await spawnScratchProjectFromSelection(kind: .composite, urls: ordered) }
            return
        }
        openCompositeTab()
        let before = record.composite.project.sources.count
        record.composite.addSourceFilesWithSmartRoles(ordered, fitStarterLayout: true)
        let added = record.composite.project.sources.count - before
        if added > 0 {
            status = "Added \(added) \(added == 1 ? "source" : "sources") to Composite."
        } else {
            status = "Selected media is already in Composite."
        }
    }

    /// Jumps from `Composite` to grade or trim `url` in `targetPage` (`Styles` by default),
    /// activating the dismissible `"← Back to Composite"` return pill in `StatusLine`.
    func openSourceInEditorFromComposite(_ url: URL, targetPage: Page = .looks) {
        let standardized = url.standardizedFileURL
        loadedRecord?.composite.pause()
        compositeReturn.returnSourceURL = standardized
        compositeReturn.returnLabel = standardized.lastPathComponent
        let targetURL = media.first(where: { $0.standardizedFileURL == standardized }) ?? standardized
        select(targetURL)
        page = targetPage
        status = "Editing \(standardized.lastPathComponent) from Composite."
    }

    /// Returns from `Styles`/`Picture`/`Audio` back to `Compose › Composite` and invalidates cached
    /// preview frames so any grade, crop, audio, or trim edits render live immediately.
    func returnToCompositeFromEditor() {
        let wasAlreadyComposite = isCompositeActive
        dismissCompositeReturnBanner()
        openCompositeTab()
        // `page.didSet` and `composeSection.didSet` refresh when entering Compose › Composite;
        // refresh directly if already there.
        if wasAlreadyComposite {
            record.composite.refreshSourceEditsAndInvalidateIfNeeded()
        }
    }

    /// Dismisses the `"← Back to Composite"` return pill without switching tabs.
    func dismissCompositeReturnBanner() {
        compositeReturn.returnSourceURL = nil
        compositeReturn.returnLabel = nil
    }

    /// Toggles `MediaSelector`'s Record media scope between `Library` and `Takes`.
    func toggleTrayTakesScope() {
        let next: TrayMediaScope = recordTrayState.scope == .takes ? .library : .takes
        setTrayMediaScope(next)
    }

    /// Sets `MediaSelector`'s Record media scope, scanning `sessionsFolder` whenever switching to `Takes`.
    func setTrayMediaScope(_ scope: TrayMediaScope) {
        if recordTrayState.scope != scope {
            recordTrayState.scope = scope
        }
        if scope == .takes {
            loadedRecord?.refreshSessionTakes()
        }
    }

    /// Unified transport action router across `.clip`, `.storyboard`, `.composite`, `.recordReview`, and `.none`.
    func performTransportShortcut(_ action: ShortcutAction) {
        switch columnRegions.transport {
        case .clip:
            switch action {
            case .playPause: togglePlayback()
            case .stop:
                stopTransport()
                invalidateNavigation()
            case .previousFrame: step(-1)
            case .nextFrame: step(1)
            case .slower: changePreviewSpeed(by: -1)
            case .faster: changePreviewSpeed(by: 1)
            case .shuttleReverse: shuttle(direction: -1, fast: false)
            case .shuttleForward: shuttle(direction: 1, fast: false)
            case .fastReverse: shuttle(direction: -1, fast: true)
            case .fastForward: shuttle(direction: 1, fast: true)
            default: break
            }
        case .storyboard:
            switch action {
            case .playPause: unify.togglePlayback()
            case .stop: unify.stop()
            case .previousFrame: unify.stepFrames(-1)
            case .nextFrame: unify.stepFrames(1)
            case .slower: unify.changeSpeed(by: -1)
            case .faster: unify.changeSpeed(by: 1)
            case .shuttleReverse: unify.shuttle(direction: -1, fast: false)
            case .shuttleForward: unify.shuttle(direction: 1, fast: false)
            case .fastReverse: unify.shuttle(direction: -1, fast: true)
            case .fastForward: unify.shuttle(direction: 1, fast: true)
            default: break
            }
        case .composite:
            let composite = record.composite
            switch action {
            case .playPause: composite.togglePlayback()
            case .stop: composite.stop()
            case .previousFrame: composite.stepFrames(-1)
            case .nextFrame: composite.stepFrames(1)
            case .slower: composite.changeSpeed(by: -1)
            case .faster: composite.changeSpeed(by: 1)
            case .shuttleReverse: composite.shuttle(direction: -1, fast: false)
            case .shuttleForward: composite.shuttle(direction: 1, fast: false)
            case .fastReverse: composite.shuttle(direction: -1, fast: true)
            case .fastForward: composite.shuttle(direction: 1, fast: true)
            default: break
            }
        case .recordReview:
            let controller = record.reviewPlayback
            switch action {
            case .playPause: controller.togglePlayback()
            case .stop: controller.stop()
            case .previousFrame: controller.stepFrames(-1)
            case .nextFrame: controller.stepFrames(1)
            case .slower: controller.changeSpeed(by: -1)
            case .faster: controller.changeSpeed(by: 1)
            case .shuttleReverse: controller.shuttle(direction: -1, fast: false)
            case .shuttleForward: controller.shuttle(direction: 1, fast: false)
            case .fastReverse: controller.shuttle(direction: -1, fast: true)
            case .fastForward: controller.shuttle(direction: 1, fast: true)
            default: break
            }
        case .none:
            break
        }
    }
}

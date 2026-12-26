import AppKit
import Combine
import LuttyCore
import Observation

/// Incremental `@Observable` domain stores owned by `Workspace` (UI Foundation Slice F / `@Observable` migration).
/// Moving high-frequency and shell-wide UI state onto `@Observable` stores prevents unrelated views across
/// `WorkspaceView` from invalidating when layout, Enhance progress, or style hover previews update.
@MainActor @Observable
final class LayoutStore {
    var previewMode: PreviewMode = .editor {
        didSet {
            if previewMode != oldValue { onLayoutChanged?() }
        }
    }
    var nativeFullscreen = false
    var multiPreviewPage = 0
    /// Set to scroll the inspector to Privacy Check, and cleared once it has.
    var privacyCheckScrollRequest: UUID?
    private(set) var captureLayout: LayoutPreferences?
    private(set) var storedLayout: LayoutPreferences

    @ObservationIgnored private let settings: LuttySettings
    @ObservationIgnored private var settingsObserver: AnyCancellable?
    @ObservationIgnored private var terminationObserver: AnyCancellable?
    /// `storedLayout` holds a drag's value that is not saved yet.
    @ObservationIgnored private var hasUnsavedDrag = false
    @ObservationIgnored var onLayoutChanged: (() -> Void)?

    var current: LayoutPreferences { captureLayout ?? storedLayout }

    init(settings: LuttySettings = .shared, captureLayout: LayoutPreferences? = nil) {
        self.settings = settings
        self.captureLayout = captureLayout?.normalized()
        self.storedLayout = settings.layout.normalized()
        settingsObserver = settings.$layout.dropFirst().removeDuplicates()
            .sink { [weak self] next in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // An outside change wins; the drag's next event applies on top of it.
                    self.hasUnsavedDrag = false
                    let normalized = next.normalized()
                    if self.storedLayout != normalized {
                        self.storedLayout = normalized
                        if self.captureLayout == nil {
                            self.onLayoutChanged?()
                        }
                    }
                }
            }
        terminationObserver = NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.saveDrag() }
            }
    }

    /// Applies one layout operation and saves it. While `dragging`, only the screen changes: each save locks and
    /// rewrites the settings file, so the caller saves once with `saveDrag()` when the drag ends.
    @discardableResult
    func change(dragging: Bool = false, _ mutate: (inout LayoutPreferences) -> Void) -> Bool {
        let existing = current
        var next = existing
        mutate(&next)
        next = next.normalized()
        guard next != existing else { return false }
        if captureLayout != nil {
            captureLayout = next
            onLayoutChanged?()
        } else {
            storedLayout = next
            hasUnsavedDrag = dragging
            if !dragging { settings.setLayout(next) }
            onLayoutChanged?()
        }
        return true
    }

    func saveDrag() {
        guard hasUnsavedDrag else { return }
        hasUnsavedDrag = false
        settings.setLayout(storedLayout)
    }
}

/// Session Enhance state isolated from `Workspace.objectWillChange`.
@MainActor @Observable
final class EnhanceStore {
    var receipts: [URL: EnhanceReceipt] = [:]
    var preferenceRevision = 0
    var notice: (asset: URL, text: String)?
    var enhancingAsset: URL? {
        didSet {
            if enhancingAsset != oldValue { activity.send() }
        }
    }
    var spinner = false
    var batch = BatchEnhanceState() {
        didSet {
            if batch.running != oldValue.running { activity.send() }
        }
    }
    var folderEnabled = false

    @ObservationIgnored let activity = PassthroughSubject<Void, Never>()
}

/// Hover preview and scroll requests for the Styles panel/shelf, isolated from window-wide redraws.
struct StyleHoverPreview {
    let id: UUID
    let look: Cube?
    /// A saved custom style, previewed as a click would apply it. `look` is nil then.
    var custom: CustomAdjustmentStyle?
}

@MainActor @Observable
final class StylePreviewStore {
    var hover: StyleHoverPreview? {
        didSet {
            if hover?.id != oldValue?.id
                || hover?.look?.id != oldValue?.look?.id
                || hover?.look?.contentFingerprint != oldValue?.look?.contentFingerprint {
                onHoverChanged?()
            }
        }
    }
    var libraryScrollRequest = 0

    @ObservationIgnored var onHoverChanged: (() -> Void)?
}

/// High-frequency viewer zoom, pan, scrubbing, and geometry-drag flags isolated from `Workspace.objectWillChange`.
///
/// Pinch/scroll zoom and interactive timeline/geometry dragging mutate at up to 60 fps. Keeping them on an
/// `@Observable` store prevents window-wide `Workspace.objectWillChange` blasts into menus, media tiles, and
/// unrelated inspector panels while still notifying the Metal viewer via `onRedrawNeeded`.
@MainActor @Observable
final class ViewportZoomStore {
    var zoomMode: ViewerZoomMode = .fit
    /// The viewer's size in screen pixels. Observed, because Fit's percentage follows it while the zoom stays the same.
    var viewportSize = CGSize.zero
    /// Screen pixels per point in the viewer, set with `viewportSize`.
    var backingScale: Double = 2
    var zoom: Double = 1.0 {
        didSet {
            if zoom != oldValue {
                onRedrawNeeded?()
            }
        }
    }
    var pan: CGSize = .zero
    var geometryDragging: Bool = false
    var scrubbing: Bool = false {
        didSet {
            if scrubbing != oldValue {
                onRedrawNeeded?()
            }
        }
    }

    @ObservationIgnored var onRedrawNeeded: (() -> Void)?
}

/// Per-job export progress fractions isolated from `Workspace.objectWillChange` so high-frequency export
/// callbacks only invalidate Export progress views instead of all 200+ `Workspace` observers.
@MainActor @Observable
final class ExportProgressStore {
    var jobProgress: [UUID: Double] = [:]
    /// The pace of everything exporting now. Views redraw with `jobProgress`, so this needn't be observed.
    @ObservationIgnored var timeEstimate = ExportTimeEstimate()
}

/// Interactive search queries and background metadata revision isolated from `Workspace.objectWillChange`
/// so typing in Media, Styles, or Help search and background metadata updates only redraw views reading them.
@MainActor @Observable
final class SearchFilterStore {
    var mediaSearch: String = ""
    var styleSearch: String = ""
    var helpSearchQuery: String = ""
    var mediaInfoRevision: Int = 0
}

/// The open file's edits. A view that reads them while drawing redraws when they change, so a slider drag
/// redraws the views that show its value instead of every `Workspace` observer.
@MainActor @Observable
final class OpenEditStore {
    var grade = Grade()
    /// Bumped when a slider tick changes what the clip timeline's badges say.
    var timelineBadgeRevision = 0
    /// Bumped by the slider ticks that change a style layer, and not by those of the picture adjustments.
    var styleTickRevision = 0
    @ObservationIgnored private var ignoresReads = false

    var current: Grade { ignoresReads ? _grade : grade }

    /// `grade`, without registering the caller for redraws.
    var untracked: Grade { _grade }

    func ignoringReads<Value>(_ body: () -> Value) -> Value {
        let previous = ignoresReads
        ignoresReads = true
        defer { ignoresReads = previous }
        return body()
    }
}

/// One-time startup readiness flag isolated from `Workspace.objectWillChange` so `LuttyWindowRoot`
/// does not subscribe to `Workspace.objectWillChange` for the rest of the session.
@MainActor @Observable
final class WorkspaceStartupStore {
    var loadedExamples: Bool = false
}

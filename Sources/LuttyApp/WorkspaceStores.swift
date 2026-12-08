import Combine
import Foundation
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
    private(set) var captureLayout: LayoutPreferences?
    private(set) var storedLayout: LayoutPreferences

    @ObservationIgnored private let settings: LuttySettings
    @ObservationIgnored private var settingsObserver: AnyCancellable?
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
                    let normalized = next.normalized()
                    if self.storedLayout != normalized {
                        self.storedLayout = normalized
                        if self.captureLayout == nil {
                            self.onLayoutChanged?()
                        }
                    }
                }
            }
    }

    @discardableResult
    func change(_ mutate: (inout LayoutPreferences) -> Void) -> Bool {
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
            settings.setLayout(next)
            onLayoutChanged?()
        }
        return true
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

/// Viewer zoom behaviour mode (`Plan 131`):
/// - `.fitToActual` (default): crisp 100% actual pixels when media fits inside the Retina viewport without upscaling,
///   or full-viewport Fit (`1.0`) when larger. Stays dynamically synced as source/viewport size settles.
/// - `.fit`: explicit fill-viewport Fit (`1.0`), upscaling smaller media if requested.
/// - `.actualPixels`: explicit 100% actual pixels (`actualPixelsZoomFactor`).
/// - `.custom`: user-driven magnification via pinch, ⌘-scroll, or preset factor (`200%`, `400%`).
enum ViewerZoomMode: String, Equatable, Sendable {
    case fitToActual
    case fit
    case actualPixels
    case custom
}

/// High-frequency viewer zoom, pan, scrubbing, and geometry-drag flags isolated from `Workspace.objectWillChange`.
///
/// Pinch/scroll zoom and interactive timeline/geometry dragging mutate at up to 60 fps. Keeping them on an
/// `@Observable` store prevents window-wide `Workspace.objectWillChange` blasts into menus, media tiles, and
/// unrelated inspector panels while still notifying the Metal viewer via `onRedrawNeeded`.
@MainActor @Observable
final class ViewportZoomStore {
    var zoomMode: ViewerZoomMode = .fitToActual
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

/// One-time startup readiness flag isolated from `Workspace.objectWillChange` so `LuttyWindowRoot`
/// does not subscribe to `Workspace.objectWillChange` for the rest of the session.
@MainActor @Observable
final class WorkspaceStartupStore {
    var loadedExamples: Bool = false
}

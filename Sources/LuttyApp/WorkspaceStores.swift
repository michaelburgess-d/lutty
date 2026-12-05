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

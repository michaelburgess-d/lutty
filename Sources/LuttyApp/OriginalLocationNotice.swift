import AppKit
import Foundation
import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// Non-blocking, dismissible privacy notice shown when original files holding a location leave Lutty
/// (dragged out of Media past Lutty's window, or revealed in Finder). Never blocks or delays drags,
/// never reads files during a drag, shows nothing for drags inside Lutty, and never logs or displays
/// coordinates or place names.
@MainActor
final class OriginalLocationNoticeCenter: ObservableObject {
    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let message: String
    }

    private struct ActiveDrag {
        let urls: [URL]
        let knownMetadata: @MainActor (URL) -> MediaMetadata?
        var notified = false
    }

    @Published private(set) var current: Notice?
    var lifetime: Duration = .seconds(8)

    private let teardownBag = KeyedTaskBag()
    private var expiry: Task<Void, Never>? {
        didSet { teardownBag.track("expiry", task: expiry) }
    }
    private var lookupTask: Task<Void, Never>? {
        didSet { teardownBag.track("lookup", task: lookupTask) }
    }
    private var activeDrag: ActiveDrag?
    private var isHovered = false

    init() {
        let becomeActive = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppDidBecomeActive()
            }
        }
        let resignActive = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppDidResignActive()
            }
        }
        teardownBag.storeNotificationObserver("didBecomeActive", token: becomeActive)
        teardownBag.storeNotificationObserver("didResignActive", token: resignActive)
    }

    deinit {
        teardownBag.cancelAll()
    }

    /// Remembers the dragged Media original(s) with zero file I/O. The notice is shown if the drag
    /// leaves Lutty's window, at most once per drag.
    func beginDrag(
        urls: [URL],
        knownMetadata: @escaping @MainActor (URL) -> MediaMetadata?
    ) {
        let unique = Self.deduplicated(urls)
        guard !unique.isEmpty else {
            activeDrag = nil
            return
        }
        activeDrag = ActiveDrag(urls: unique, knownMetadata: knownMetadata)
    }

    /// Called by the window-level SwiftUI drop target's `isTargeted` callback. When targeting drops
    /// to `false` and the pointer is outside every Lutty window (not merely entering a nested drop
    /// target), shows the notice once using already-known metadata only (never reading disk).
    func handleWindowDragTargeting(_ targeted: Bool) {
        guard !targeted, var drag = activeDrag, !drag.notified else { return }
        guard !Self.isPointInsideAnyLuttyWindow(NSEvent.mouseLocation) else { return }
        drag.notified = true
        activeDrag = drag

        let located = drag.urls.count(where: { url in
            drag.knownMetadata(url).flatMap(MediaPlaces.Coordinate.init) != nil
        })
        if let text = MediaPlaces.originalLocationNotice(located: located, total: drag.urls.count) {
            show(text)
        }
    }

    /// Forgets the remembered drag once dropped inside Lutty or superseded.
    func clearActiveDrag() {
        activeDrag = nil
    }

    /// Shows a single plain-English notice if any of `urls` holds a location, using cached metadata when
    /// available and reading lightweight headers off the main actor only for files not yet read (for
    /// menu commands such as Show in Finder, never during a drag).
    func notifyIfLocated(
        urls: [URL],
        knownMetadata: @escaping @MainActor (URL) -> MediaMetadata?,
        adoptMetadata: @escaping @MainActor ([URL: MediaMetadata], [URL: UnifyFileFingerprint]) -> Void
    ) {
        let unique = Self.deduplicated(urls)
        guard !unique.isEmpty else { return }

        lookupTask?.cancel()
        lookupTask = nil

        var knownLocated = 0
        var unknown: [URL] = []
        for url in unique {
            if let metadata = knownMetadata(url) {
                if MediaPlaces.Coordinate(metadata) != nil {
                    knownLocated += 1
                }
            } else if !MediaFormats.isMatroska(url), MediaFormats.isVideo(url) || MediaFormats.isStill(url) {
                unknown.append(url)
            }
        }

        if unknown.isEmpty {
            if let text = MediaPlaces.originalLocationNotice(located: knownLocated, total: unique.count) {
                show(text)
            }
            return
        }

        let totalCount = unique.count
        let initialLocated = knownLocated
        let batch = Array(unknown.prefix(64))
        lookupTask = Task { @MainActor [weak self] in
            let read = Task.detached(priority: .utility) { () -> (results: [URL: MediaMetadata], prints: [URL: UnifyFileFingerprint]) in
                var prints: [URL: UnifyFileFingerprint] = [:]
                var present: [URL] = []
                for url in batch {
                    guard !Task.isCancelled else { return ([:], [:]) }
                    if let print = UnifyFileFingerprint.resolved(url) {
                        prints[url] = print
                        present.append(url)
                    }
                }
                guard !present.isEmpty, !Task.isCancelled else { return ([:], prints) }
                let results = (try? await MediaMetadataReader.readCatalog(present)) ?? [:]
                return (results, prints)
            }
            let loaded = await withTaskCancellationHandler(operation: { await read.value },
                                                           onCancel: { read.cancel() })
            guard !Task.isCancelled, let self else { return }
            self.lookupTask = nil
            adoptMetadata(loaded.results, loaded.prints)
            let extraLocated = loaded.results.values.count(where: { MediaPlaces.Coordinate($0) != nil })
            if let text = MediaPlaces.originalLocationNotice(located: initialLocated + extraLocated, total: totalCount) {
                self.show(text)
            }
        }
    }

    func show(_ message: String) {
        let notice = Notice(message: message)
        current = notice
        luttyAnnounce(message)
        if NSApp?.isActive ?? true, !isHovered {
            scheduleExpiry(for: notice.id)
        } else {
            expiry?.cancel()
            expiry = nil
        }
    }

    func hold(_ holding: Bool) {
        isHovered = holding
        guard let current else { return }
        if holding {
            expiry?.cancel()
            expiry = nil
        } else if NSApp?.isActive ?? true {
            scheduleExpiry(for: current.id)
        }
    }

    func dismiss() {
        expiry?.cancel()
        expiry = nil
        isHovered = false
        current = nil
    }

    // MARK: - Helpers

    private func handleAppDidBecomeActive() {
        guard let current, !isHovered else { return }
        scheduleExpiry(for: current.id)
    }

    private func handleAppDidResignActive() {
        expiry?.cancel()
        expiry = nil
        activeDrag = nil
    }

    private func scheduleExpiry(for id: UUID) {
        expiry?.cancel()
        let wait = max(.zero, lifetime)
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard let self, self.current?.id == id else { return }
            self.current = nil
            self.expiry = nil
            self.isHovered = false
        }
    }

    /// True when `screenPoint` lies inside any visible Lutty window.
    static func isPointInsideAnyLuttyWindow(_ screenPoint: NSPoint) -> Bool {
        guard let windows = NSApp?.windows else { return false }
        return windows.contains { window in
            window.isVisible && !window.isMiniaturized && !window.ignoresMouseEvents
                && window.alphaValue > 0 && window.frame.contains(screenPoint)
        }
    }

    private static func deduplicated(_ urls: [URL]) -> [URL] {
        var seen = Set<URL>()
        return urls.filter { seen.insert($0.standardizedFileURL).inserted }
    }
}

/// Floating dismissible banner mounted over the workspace stage when located originals leave Lutty.
struct OriginalLocationNoticeBanner: View {
    @ObservedObject var center: OriginalLocationNoticeCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            if let notice = center.current {
                LuttyBanner(
                    severity: .warning,
                    message: notice.message,
                    systemImage: "location.fill",
                    dismissal: .dismiss { center.dismiss() },
                    announces: false
                )
                .frame(maxWidth: 520)
                .shadow(color: Color.black.opacity(0.30), radius: 12, y: 5)
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .onHover { center.hold($0) }
                .accessibilityIdentifier("lutty.media.originalLocationNotice")
                .transition(
                    reduceMotion
                        ? .opacity
                        : .move(edge: .bottom).combined(with: .opacity)
                )
            }
        }
        .animation(
            reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.88),
            value: center.current?.id
        )
    }
}

@MainActor
extension Workspace {
    /// Starts a non-blocking original-file drag out of Media and remembers it until dropped inside Lutty or superseded.
    func dragOriginalFromMedia(_ item: URL) -> NSItemProvider {
        let url = item.mediaFile
        originalLocationNotices.beginDrag(
            urls: [url],
            // Media may have read it only for the copy that is dragged.
            knownMetadata: { [weak self] file in self?.mediaCatalog.metadata(for: file) ?? self?.mediaCatalog.metadata(for: item) }
        )
        return NSItemProvider(object: url as NSURL)
    }

    /// Reveals original Media files in Finder immediately and posts a non-blocking notice if any hold a location.
    func revealOriginalsInFinder(_ items: [URL]) {
        // A virtual copy and its original are one file.
        let urls = Array(Set(items.map(\.mediaFile)))
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
        originalLocationNotices.notifyIfLocated(
            urls: urls,
            knownMetadata: { [weak self] item in self?.mediaCatalog.metadata(for: item) },
            adoptMetadata: { [weak self] results, prints in
                self?.mediaCatalog.adoptBackgroundMetadata(results, fingerprints: prints)
            }
        )
    }
}

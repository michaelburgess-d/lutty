import AppKit
import Foundation
import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// Non-blocking, dismissible privacy notice shown when original files holding a location leave Lutty
/// (dragged out of Media to another app, or revealed in Finder). Never blocks or delays drags, shows
/// nothing for drags inside Lutty, and never logs or displays coordinates or place names.
@MainActor
final class OriginalLocationNoticeCenter: ObservableObject {
    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let message: String
    }

    private struct PendingDrag {
        let id: UInt64
        let urls: [URL]
        let knownMetadata: @MainActor (URL) -> MediaMetadata?
        let adoptMetadata: @MainActor ([URL: MediaMetadata], [URL: UnifyFileFingerprint]) -> Void
        let exportsLeaveItOut: Bool
    }

    @Published private(set) var current: Notice?
    var lifetime: Duration = .seconds(8)

    private var expiry: Task<Void, Never>?
    private var lookupTask: Task<Void, Never>?
    private var dragWatchTask: Task<Void, Never>?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var activeDragID: UInt64 = 0
    private var pendingDrag: PendingDrag?

    /// Watches an in-progress Media drag and, if it ends outside Lutty's windows, shows a single notice
    /// when any dragged original holds a location. Does zero file I/O while the drag is in progress.
    func beginExternalDragWatch(
        urls: [URL],
        knownMetadata: @escaping @MainActor (URL) -> MediaMetadata?,
        adoptMetadata: @escaping @MainActor ([URL: MediaMetadata], [URL: UnifyFileFingerprint]) -> Void,
        exportsLeaveItOut: Bool
    ) {
        cancelPendingDrag()
        let unique = Self.deduplicated(urls)
        guard !unique.isEmpty else { return }

        activeDragID &+= 1
        let dragID = activeDragID
        pendingDrag = PendingDrag(
            id: dragID,
            urls: unique,
            knownMetadata: knownMetadata,
            adoptMetadata: adoptMetadata,
            exportsLeaveItOut: exportsLeaveItOut
        )

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseUp]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.pendingDrag?.id == dragID else { return }
                if event.type == .keyDown, event.keyCode == 53 {
                    self.cancelPendingDrag()
                } else if event.type == .leftMouseUp {
                    self.finishPendingDrag(id: dragID)
                }
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            Task { @MainActor in
                self?.finishPendingDrag(id: dragID)
            }
        }

        // CoreDrag runs its own event-tracking loop and can consume leftMouseUp before event monitors see it.
        // Watching button release on a short bounded timer catches drop completion without delaying the drag.
        dragWatchTask = Task { @MainActor [weak self] in
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            while !Task.isCancelled, ContinuousClock.now < deadline {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard let self, self.pendingDrag?.id == dragID else { return }
                if (NSEvent.pressedMouseButtons & 1) == 0 {
                    self.finishPendingDrag(id: dragID)
                    return
                }
            }
            self?.cancelPendingDrag()
        }
    }

    /// Shows a single plain-English notice if any of `urls` holds a location, using cached metadata when
    /// available and reading lightweight headers off the main actor only for files not yet read.
    func notifyIfLocated(
        urls: [URL],
        knownMetadata: @escaping @MainActor (URL) -> MediaMetadata?,
        adoptMetadata: @escaping @MainActor ([URL: MediaMetadata], [URL: UnifyFileFingerprint]) -> Void,
        exportsLeaveItOut: Bool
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
            if let text = MediaPlaces.originalLocationNotice(
                located: knownLocated,
                total: unique.count,
                exportsLeaveItOut: exportsLeaveItOut
            ) {
                show(text)
            }
            return
        }

        let totalCount = unique.count
        let initialLocated = knownLocated
        let batch = Array(unknown.prefix(64))
        lookupTask = Task { @MainActor [weak self] in
            let loaded = await Task.detached(priority: .utility) { () -> (results: [URL: MediaMetadata], prints: [URL: UnifyFileFingerprint]) in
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
            }.value
            guard !Task.isCancelled, let self else { return }
            self.lookupTask = nil
            adoptMetadata(loaded.results, loaded.prints)
            let extraLocated = loaded.results.values.count { MediaPlaces.Coordinate($0) != nil }
            if let text = MediaPlaces.originalLocationNotice(
                located: initialLocated + extraLocated,
                total: totalCount,
                exportsLeaveItOut: exportsLeaveItOut
            ) {
                self.show(text)
            }
        }
    }

    func show(_ message: String) {
        let notice = Notice(message: message)
        current = notice
        scheduleExpiry(for: notice.id)
        luttyAnnounce(message)
    }

    func hold(_ holding: Bool) {
        guard let current else { return }
        if holding {
            expiry?.cancel()
            expiry = nil
        } else {
            scheduleExpiry(for: current.id)
        }
    }

    func dismiss() {
        expiry?.cancel()
        expiry = nil
        current = nil
    }

    func cancelPendingDrag() {
        dragWatchTask?.cancel()
        dragWatchTask = nil
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        pendingDrag = nil
    }

    // MARK: - Helpers

    private func finishPendingDrag(id: UInt64) {
        guard let drag = pendingDrag, drag.id == id else { return }
        cancelPendingDrag()
        guard !Self.isPointInsideThisApp(NSEvent.mouseLocation) else { return }
        notifyIfLocated(
            urls: drag.urls,
            knownMetadata: drag.knownMetadata,
            adoptMetadata: drag.adoptMetadata,
            exportsLeaveItOut: drag.exportsLeaveItOut
        )
    }

    private func scheduleExpiry(for id: UUID) {
        expiry?.cancel()
        let wait = max(.zero, lifetime)
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard let self, self.current?.id == id else { return }
            self.current = nil
            self.expiry = nil
        }
    }

    /// True when the topmost visible window at `screenPoint` belongs to Lutty.
    static func isPointInsideThisApp(_ screenPoint: NSPoint) -> Bool {
        let windowNumber = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
        guard windowNumber > 0 else { return false }
        return NSApp.window(withWindowNumber: windowNumber) != nil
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
    /// Starts a non-blocking original-file drag out of Media and watches whether it lands outside Lutty.
    func dragOriginalFromMedia(_ url: URL) -> NSItemProvider {
        originalLocationNotices.beginExternalDragWatch(
            urls: [url],
            knownMetadata: { [weak self] item in self?.mediaCatalog.metadata(for: item) },
            adoptMetadata: { [weak self] results, prints in
                self?.mediaCatalog.adoptBackgroundMetadata(results, fingerprints: prints)
            },
            exportsLeaveItOut: !exportLocation
        )
        return NSItemProvider(object: url as NSURL)
    }

    /// Reveals original Media files in Finder immediately and posts a non-blocking notice if any hold a location.
    func revealOriginalsInFinder(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
        originalLocationNotices.notifyIfLocated(
            urls: urls,
            knownMetadata: { [weak self] item in self?.mediaCatalog.metadata(for: item) },
            adoptMetadata: { [weak self] results, prints in
                self?.mediaCatalog.adoptBackgroundMetadata(results, fingerprints: prints)
            },
            exportsLeaveItOut: !exportLocation
        )
    }
}

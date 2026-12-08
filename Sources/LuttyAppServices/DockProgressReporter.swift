import AppKit
import Foundation
import LuttyDesignSystem

/// Guards view-only macOS system feedback (Dock progress, user notifications, haptics) so CLI, unit tests, and
/// headless UI-capture sessions never touch `NSApp.dockTile`, `UNUserNotificationCenter`, or `NSHapticFeedbackManager`.
@MainActor
package enum SystemFeedbackEnvironment {
    /// True only when running inside an interactive, Dock-visible macOS app session.
    package static var isInteractiveApp: Bool {
        let env = ProcessInfo.processInfo.environment
        if env["XCTestConfigurationFilePath"] != nil
            || env["LUTTY_SNAP_DIR"] != nil
            || env["LUTTY_HEADLESS"] != nil {
            return false
        }
        guard let app = NSApp else { return false }
        return app.activationPolicy() == .regular
    }

    /// True only when `UNUserNotificationCenter.current()` can be accessed safely without raising an unbundled
    /// Objective-C exception (bare SwiftPM binaries without a `.app` bundle and `CFBundleIdentifier` will abort).
    package static var supportsUserNotifications: Bool {
        guard isInteractiveApp else { return false }
        let bundle = Bundle.main
        guard bundle.bundleURL.pathExtension.lowercased() == "app",
              let identifier = bundle.bundleIdentifier,
              !identifier.isEmpty else {
            return false
        }
        return true
    }
}

/// Renders aggregate background-job progress and an active-job / failure badge on `NSApp.dockTile`
/// (Plan 65 UX-207 & Plan 58 UX-254). Strictly view-only and a silent no-op in headless/test processes.
@MainActor
package final class DockProgressReporter {
    package struct Snapshot: Equatable, Sendable {
        package let activeCount: Int
        /// Aggregate fraction in `0...1`, or `nil` when active jobs are running indeterminately.
        package let fraction: Double?
        package let badgeLabel: String?
    }

    private struct RenderedState: Equatable {
        let isActive: Bool
        /// Quantised percentage (`0...100`), or `nil` when indeterminate.
        let quantizedPercent: Int?
        let badgeLabel: String?
    }

    private final class NotificationObserverToken: @unchecked Sendable {
        private let token: NSObjectProtocol

        init(token: NSObjectProtocol) {
            self.token = token
        }

        deinit {
            NotificationCenter.default.removeObserver(token)
        }
    }

    private var batchJobIDs: Set<UUID> = []
    package private(set) var hasUnacknowledgedFailure = false
    private var lastRendered: RenderedState?
    private var tileView: DockProgressTileView?
    private var activationObserver: NotificationObserverToken?

    /// Recomputes aggregate Dock progress and badge state from `BackgroundJobs.entries`.
    package func sync(entries: [BackgroundJob]) {
        let activeIDs = entries.compactMap { $0.state.isActive ? $0.id : nil }
        let pausedIDs = Set(entries.compactMap { $0.state.isPaused ? $0.id : nil })
        if activeIDs.isEmpty {
            batchJobIDs.removeAll()
        } else {
            batchJobIDs.formUnion(activeIDs)
            batchJobIDs.subtract(pausedIDs)
        }
        apply(entries: entries)
    }

    /// Preserves batch membership when `BackgroundJobs.useID(_:inPlaceOf:)` swaps a job's identifier.
    package func replaceID(_ oldID: UUID, with newID: UUID) {
        if batchJobIDs.remove(oldID) != nil {
            batchJobIDs.insert(newID)
        }
    }

    /// Records a job failure. Marks an unacknowledged `"!"` badge when Lutty is inactive so the user notices on return.
    package func recordFailure(entries: [BackgroundJob]) {
        if SystemFeedbackEnvironment.isInteractiveApp, let app = NSApp, !app.isActive {
            hasUnacknowledgedFailure = true
            observeAppActivation()
        }
        sync(entries: entries)
    }

    /// Clears any unacknowledged `"!"` failure badge (called automatically when Lutty becomes active or when Activity opens).
    package func acknowledgeFailures(entries: [BackgroundJob]? = nil) {
        guard hasUnacknowledgedFailure else { return }
        hasUnacknowledgedFailure = false
        activationObserver = nil
        if let entries {
            apply(entries: entries)
        } else if lastRendered?.isActive != true {
            apply(snapshot: Snapshot(activeCount: 0, fraction: nil, badgeLabel: nil))
        }
    }

    /// Immediately clears both the Dock progress overlay and badge label.
    package func clear() {
        batchJobIDs.removeAll()
        hasUnacknowledgedFailure = false
        activationObserver = nil
        apply(snapshot: Snapshot(activeCount: 0, fraction: nil, badgeLabel: nil))
    }

    // MARK: - Pure calculations (testable headlessly)

    package nonisolated static func computeSnapshot(
        entries: [BackgroundJob],
        batchJobIDs: Set<UUID>,
        hasUnacknowledgedFailure: Bool
    ) -> Snapshot {
        let activeCount = entries.count(where: { $0.state.isActive })
        let badgeLabel = computeBadgeLabel(activeCount: activeCount, hasUnacknowledgedFailure: hasUnacknowledgedFailure)
        guard activeCount > 0 else {
            return Snapshot(activeCount: 0, fraction: nil, badgeLabel: badgeLabel)
        }
        let fraction = computeAggregateFraction(entries: entries, batchJobIDs: batchJobIDs)
        return Snapshot(activeCount: activeCount, fraction: fraction, badgeLabel: badgeLabel)
    }

    package nonisolated static func computeBadgeLabel(activeCount: Int, hasUnacknowledgedFailure: Bool) -> String? {
        if activeCount > 0 { return "\(activeCount)" }
        if hasUnacknowledgedFailure { return "!" }
        return nil
    }

    package nonisolated static func computeAggregateFraction(entries: [BackgroundJob], batchJobIDs: Set<UUID>) -> Double? {
        var totalProgress = 0.0
        var totalWeight = 0
        var hasDeterminate = false

        for entry in entries {
            let inBatch = entry.state.isActive || batchJobIDs.contains(entry.id)
            guard inBatch else { continue }
            switch entry.state {
            case .completed, .failed, .cancelled:
                totalProgress += 1.0
                totalWeight += 1
                hasDeterminate = true
            case .running, .cancelling:
                if let fraction = entry.fraction, fraction.isFinite {
                    totalProgress += min(1.0, max(0.0, fraction))
                    totalWeight += 1
                    hasDeterminate = true
                } else {
                    totalWeight += 1
                }
            case .queued:
                totalWeight += 1
            case .paused:
                continue
            }
        }

        guard hasDeterminate, totalWeight > 0 else { return nil }
        return min(1.0, max(0.0, totalProgress / Double(totalWeight)))
    }

    // MARK: - AppKit Dock tile updates

    private func apply(entries: [BackgroundJob]) {
        let snapshot = Self.computeSnapshot(
            entries: entries,
            batchJobIDs: batchJobIDs,
            hasUnacknowledgedFailure: hasUnacknowledgedFailure
        )
        apply(snapshot: snapshot)
    }

    private func apply(snapshot: Snapshot) {
        guard SystemFeedbackEnvironment.isInteractiveApp, let app = NSApp else { return }

        let isActive = snapshot.activeCount > 0
        let quantized = snapshot.fraction.map { Int((min(1.0, max(0.0, $0)) * 100.0).rounded()) }
        let nextRendered = RenderedState(
            isActive: isActive,
            quantizedPercent: quantized,
            badgeLabel: snapshot.badgeLabel
        )
        if nextRendered == lastRendered { return }
        lastRendered = nextRendered

        let dockTile = app.dockTile
        dockTile.badgeLabel = snapshot.badgeLabel

        if isActive {
            let tileSize = dockTile.size.width > 0 && dockTile.size.height > 0
                ? dockTile.size
                : NSSize(width: 128, height: 128)
            let view: DockProgressTileView
            if let existing = tileView {
                view = existing
            } else {
                let created = DockProgressTileView(frame: NSRect(origin: .zero, size: tileSize))
                tileView = created
                view = created
            }
            view.iconImage = app.applicationIconImage
            view.fraction = snapshot.fraction
            if dockTile.contentView !== view {
                dockTile.contentView = view
            }
        } else {
            if dockTile.contentView != nil {
                dockTile.contentView = nil
            }
            tileView = nil
        }

        dockTile.display()
    }

    private func observeAppActivation() {
        guard activationObserver == nil else { return }
        let token = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.hasUnacknowledgedFailure else { return }
                let hadActive = self.lastRendered?.isActive == true
                self.hasUnacknowledgedFailure = false
                self.activationObserver = nil
                if !hadActive {
                    self.apply(snapshot: Snapshot(activeCount: 0, fraction: nil, badgeLabel: nil))
                }
            }
        }
        activationObserver = NotificationObserverToken(token: token)
    }

    package init() {}
}

/// Custom `NSDockTile` content view drawing the app icon with a subtle pill progress bar along its lower edge.
@MainActor
private final class DockProgressTileView: NSView {
    var iconImage: NSImage?
    var fraction: Double?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        if let iconImage {
            iconImage.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1.0)
        }

        let horizontalInset = bounds.width * 0.09
        let trackHeight = max(10.0, (bounds.height * 0.11).rounded())
        let bottomMargin = bounds.height * 0.08
        let trackRect = NSRect(
            x: horizontalInset,
            y: bottomMargin,
            width: max(0, bounds.width - horizontalInset * 2),
            height: trackHeight
        )
        guard trackRect.width > 4 else { return }

        let trackRadius = trackRect.height / 2
        let trackPath = NSBezierPath(roundedRect: trackRect, xRadius: trackRadius, yRadius: trackRadius)
        NSColor(white: 0.08, alpha: 0.86).setFill()
        trackPath.fill()

        NSColor(white: 1.0, alpha: 0.24).setStroke()
        trackPath.lineWidth = 1.0
        trackPath.stroke()

        let fillInset = max(1.5, (trackRect.height * 0.16).rounded())
        let innerRect = trackRect.insetBy(dx: fillInset, dy: fillInset)
        guard innerRect.width > 0, innerRect.height > 0 else { return }

        let fillRadius = innerRect.height / 2
        if let fraction {
            let clamped = min(1.0, max(0.0, fraction))
            guard clamped > 0 else { return }
            let fillWidth = min(innerRect.width, max(innerRect.height, innerRect.width * clamped))
            let fillRect = NSRect(x: innerRect.minX, y: innerRect.minY, width: fillWidth, height: innerRect.height)
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: fillRect, xRadius: fillRadius, yRadius: fillRadius).fill()
        } else {
            // Indeterminate active run: subtle centred segment so activity reads without fabricating a percentage.
            let segmentWidth = max(innerRect.height * 1.5, innerRect.width * 0.35)
            let fillRect = NSRect(
                x: innerRect.midX - segmentWidth / 2,
                y: innerRect.minY,
                width: min(innerRect.width, segmentWidth),
                height: innerRect.height
            )
            NSColor.controlAccentColor.withAlphaComponent(0.8).setFill()
            NSBezierPath(roundedRect: fillRect, xRadius: fillRadius, yRadius: fillRadius).fill()
        }
    }
}

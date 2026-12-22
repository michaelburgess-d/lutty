import AppKit
import LuttyCore
import SwiftUI
import LuttyTimeline
import LuttyDesignSystem

// MARK: - NLETimelineLayout & Horizontal Scroll Bridge

package enum NLETimelineLayout {
    package static let compactBadgeStripHeight: CGFloat = 14
    package static let standardBadgeStripHeight: CGFloat = 18
}

/// Bridges an enclosing AppKit `NSScrollView` inside a SwiftUI horizontal `ScrollView` with
/// `NLETimelineViewState` so zoom anchoring, playhead auto-follow, and windowed canvas rendering
/// stay synchronized on macOS 14+ without feedback loops.
package struct NLEHorizontalScrollBridge: NSViewRepresentable {
    package let state: NLETimelineViewState
    package let pendingScrollOffset: CGFloat?

    package func makeCoordinator() -> Coordinator {
        Coordinator(state: state)
    }

    package func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.onAttach = { [weak coordinator = context.coordinator] attached in
            coordinator?.attachIfNeeded(from: attached)
        }
        return view
    }

    package func updateNSView(_ nsView: BridgeView, context: Context) {
        context.coordinator.state = state
        context.coordinator.attachIfNeeded(from: nsView)
        context.coordinator.applyPendingScrollIfNeeded(targetOffset: pendingScrollOffset)
    }

    package static func dismantleNSView(_ nsView: BridgeView, coordinator: Coordinator) {
        coordinator.detachObservers()
    }

    package final class BridgeView: NSView {
        package var onAttach: ((NSView) -> Void)?

        package override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            onAttach?(self)
        }

        package override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onAttach?(self)
        }
    }

    @MainActor
    package final class Coordinator: NSObject {
        package weak var state: NLETimelineViewState?
        private weak var scrollView: NSScrollView?
        private var isProgrammaticScroll = false

        package init(state: NLETimelineViewState) {
            self.state = state
        }

        package func attachIfNeeded(from view: NSView) {
            guard let found = findEnclosingScrollView(from: view) else { return }
            if scrollView === found { return }
            detachObservers()
            scrollView = found
            found.contentView.postsBoundsChangedNotifications = true

            let center = NotificationCenter.default
            center.addObserver(
                self,
                selector: #selector(boundsDidChange(_:)),
                name: NSView.boundsDidChangeNotification,
                object: found.contentView
            )
            center.addObserver(
                self,
                selector: #selector(willStartLiveScroll(_:)),
                name: NSScrollView.willStartLiveScrollNotification,
                object: found
            )
            center.addObserver(
                self,
                selector: #selector(didEndLiveScroll(_:)),
                name: NSScrollView.didEndLiveScrollNotification,
                object: found
            )

            handleBoundsDidChange()
            // `NLEPendingScrollBridge` updates only when the pending offset changes, so one set before this view had
            // a scroll view to move is applied here.
            DispatchQueue.main.async { [weak self] in
                self?.applyPendingScrollIfNeeded(targetOffset: self?.state?.pendingScrollOffset)
            }
        }

        @objc private func boundsDidChange(_ notification: Notification) {
            handleBoundsDidChange()
        }

        @objc private func willStartLiveScroll(_ notification: Notification) {
            state?.isUserScrolling = true
        }

        @objc private func didEndLiveScroll(_ notification: Notification) {
            state?.isUserScrolling = false
            handleBoundsDidChange()
        }

        package func applyPendingScrollIfNeeded(targetOffset: CGFloat?) {
            guard let targetOffset, let scrollView else { return }
            let docWidth = scrollView.documentView?.bounds.width ?? 0
            let clipWidth = scrollView.contentView.bounds.width
            let maxOffset = max(0, docWidth - clipWidth)
            let clamped = min(maxOffset, max(0, targetOffset))
            let currentOrigin = scrollView.contentView.bounds.origin

            isProgrammaticScroll = true
            scrollView.contentView.setBoundsOrigin(NSPoint(x: clamped, y: currentOrigin.y))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            isProgrammaticScroll = false

            DispatchQueue.main.async { [weak self] in
                guard let self, let state = self.state else { return }
                if abs(state.scrollOffset - clamped) > 0.5 {
                    state.scrollOffset = clamped
                }
                if state.pendingScrollOffset == targetOffset {
                    state.pendingScrollOffset = nil
                }
            }
        }

        private func handleBoundsDidChange() {
            guard !isProgrammaticScroll, let scrollView, let state else { return }
            let x = max(0, scrollView.contentView.bounds.origin.x)
            guard abs(state.scrollOffset - x) > 0.5 else { return }
            DispatchQueue.main.async { [weak state] in
                guard let state else { return }
                if abs(state.scrollOffset - x) > 0.5 {
                    state.scrollOffset = x
                }
            }
        }

        private func findEnclosingScrollView(from view: NSView) -> NSScrollView? {
            if let direct = view.enclosingScrollView { return direct }
            var cursor = view.superview
            while let current = cursor {
                if let sv = current as? NSScrollView { return sv }
                cursor = current.superview
            }
            return nil
        }

        package func detachObservers() {
            NotificationCenter.default.removeObserver(self)
            scrollView = nil
        }
    }

    package init(state: NLETimelineViewState, pendingScrollOffset: CGFloat?) {
        self.state = state
        self.pendingScrollOffset = pendingScrollOffset
    }
}

/// `NLEHorizontalScrollBridge` for a timeline's pending scroll. It alone reads the pending offset, so following the
/// playhead does not redraw the lanes' container.
package struct NLEPendingScrollBridge: View {
    package let state: NLETimelineViewState

    package init(state: NLETimelineViewState) {
        self.state = state
    }

    package var body: some View {
        NLEHorizontalScrollBridge(state: state, pendingScrollOffset: state.pendingScrollOffset)
    }
}

// MARK: - NLEPlayheadOverlay

/// Continuous vertical playhead line and live magnetic snap guide spanning all mounted lanes.
package struct NLEPlayheadOverlay: View {
    package let playheadTime: Double
    package let duration: Double
    package let pixelsPerSecond: Double
    package let contentWidth: CGFloat
    package let height: CGFloat
    package var snapGuide: NLESnapResult? = nil

    @Environment(\.displayScale) private var displayScale

    package var body: some View {
        let scale = Double(max(1, displayScale))
        ZStack(alignment: .topLeading) {
            if let snap = snapGuide, duration > 0, pixelsPerSecond > 0 {
                let sx = min(
                    max(0, contentWidth - 1.5),
                    CGFloat(NLETimelineGeometry.x(forTime: snap.snappedTime, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
                )
                Rectangle()
                    .fill(LuttyTheme.warning.opacity(0.9))
                    .frame(width: 1.5, height: height)
                    .offset(x: sx)
            }

            if duration > 0, pixelsPerSecond > 0 {
                let px = min(
                    max(0, contentWidth - 1),
                    CGFloat(NLETimelineGeometry.x(forTime: playheadTime, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
                )
                Rectangle()
                    .fill(Color.white.opacity(0.9))
                    .frame(width: 1.25, height: height)
                    .offset(x: px)
            }
        }
        .frame(width: contentWidth, height: height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    package init(
        playheadTime: Double,
        duration: Double,
        pixelsPerSecond: Double,
        contentWidth: CGFloat,
        height: CGFloat,
        snapGuide: NLESnapResult? = nil
    ) {
        self.playheadTime = playheadTime
        self.duration = duration
        self.pixelsPerSecond = pixelsPerSecond
        self.contentWidth = contentWidth
        self.height = height
        self.snapGuide = snapGuide
    }
}

// MARK: - Gesture State Boxes & Context Menu Helper (CLT-safe, no SwiftUIMacros @State)

@MainActor
package final class NLEPinchGestureState: ObservableObject {
    package var basePPS: Double?

    package init() {}
}

@MainActor
package final class NLEScrubGestureState: ObservableObject {
    package var isScrubbing = false
    package var lastTime: Double = 0

    package init() {}
}

extension View {
    /// Attaches a native AppKit `NSMenu` context menu when `native` is provided (immune to 60 fps
    /// playhead redraws collapsing open submenus, `IDEAS #4`).
    @MainActor
    @ViewBuilder
    package func nleContextMenu(
        native: (@MainActor () -> NSMenu?)? = nil
    ) -> some View {
        if let native {
            self.luttyContextMenu(makeMenu: native)
        } else {
            self
        }
    }
}

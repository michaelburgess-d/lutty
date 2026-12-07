import AppKit
import LuttyCore
import SwiftUI
import LuttyTimeline

// MARK: - NLETimelineLayout & Horizontal Scroll Bridge

enum NLETimelineLayout {
    static let compactBadgeStripHeight: CGFloat = 14
    static let standardBadgeStripHeight: CGFloat = 18
}

/// Bridges an enclosing AppKit `NSScrollView` inside a SwiftUI horizontal `ScrollView` with
/// `NLETimelineViewState` so zoom anchoring, playhead auto-follow, and windowed canvas rendering
/// stay synchronized on macOS 14+ without feedback loops.
struct NLEHorizontalScrollBridge: NSViewRepresentable {
    let state: NLETimelineViewState
    let pendingScrollOffset: CGFloat?

    func makeCoordinator() -> Coordinator {
        Coordinator(state: state)
    }

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.onAttach = { [weak coordinator = context.coordinator] attached in
            coordinator?.attachIfNeeded(from: attached)
        }
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        context.coordinator.state = state
        context.coordinator.attachIfNeeded(from: nsView)
        context.coordinator.applyPendingScrollIfNeeded(targetOffset: pendingScrollOffset)
    }

    static func dismantleNSView(_ nsView: BridgeView, coordinator: Coordinator) {
        coordinator.detachObservers()
    }

    final class BridgeView: NSView {
        var onAttach: ((NSView) -> Void)?

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            onAttach?(self)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onAttach?(self)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var state: NLETimelineViewState?
        private weak var scrollView: NSScrollView?
        private var isProgrammaticScroll = false

        init(state: NLETimelineViewState) {
            self.state = state
        }

        func attachIfNeeded(from view: NSView) {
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

        func applyPendingScrollIfNeeded(targetOffset: CGFloat?) {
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

        func detachObservers() {
            NotificationCenter.default.removeObserver(self)
            scrollView = nil
        }
    }
}

// MARK: - NLEPlayheadOverlay

/// Continuous vertical playhead line and live magnetic snap guide spanning all mounted lanes.
struct NLEPlayheadOverlay: View {
    let playheadTime: Double
    let duration: Double
    let pixelsPerSecond: Double
    let contentWidth: CGFloat
    let height: CGFloat
    var snapGuide: NLESnapResult? = nil

    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let scale = Double(max(1, displayScale))
        ZStack(alignment: .topLeading) {
            if let snap = snapGuide, duration > 0, pixelsPerSecond > 0 {
                let sx = min(
                    max(0, contentWidth - 1.5),
                    CGFloat(NLETimelineGeometry.x(forTime: snap.snappedTime, pixelsPerSecond: pixelsPerSecond, displayScale: scale))
                )
                Rectangle()
                    .fill(Color.orange.opacity(0.9))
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
}

// MARK: - Gesture State Boxes & Context Menu Helper (CLT-safe, no SwiftUIMacros @State)

@MainActor
final class NLEPinchGestureState: ObservableObject {
    var basePPS: Double?
}

@MainActor
final class NLEScrubGestureState: ObservableObject {
    var isScrubbing = false
    var lastTime: Double = 0
}

extension View {
    /// Attaches a native AppKit `NSMenu` context menu when `native` is provided (immune to 60 fps
    /// playhead redraws collapsing open submenus, `IDEAS #4`).
    @MainActor
    @ViewBuilder
    func nleContextMenu(
        native: (@MainActor () -> NSMenu?)? = nil
    ) -> some View {
        if let native {
            self.luttyContextMenu(makeMenu: native)
        } else {
            self
        }
    }
}

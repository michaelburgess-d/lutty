import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// Snapping and zoom for any timeline, as one `LuttyToolGroup`: Snap, zoom out, Fit, zoom in.
package struct NLETimelineViewTools: View {
    @ObservedObject private var state: NLETimelineViewState
    private let duration: Double
    private let frameRate: Double
    private let canZoom: Bool
    private let canSnap: Bool
    private let anchorTime: () -> Double?
    private let toggleSnapping: () -> Void

    /// `toggleSnapping` should be `workspace.toggleTimelineSnapping`, so the Clip menu's tick stays right.
    package init(
        state: NLETimelineViewState,
        duration: Double,
        frameRate: Double = 30,
        canZoom: Bool = true,
        canSnap: Bool = true,
        anchorTime: @escaping () -> Double? = { nil },
        toggleSnapping: @escaping () -> Void
    ) {
        self.state = state
        self.duration = duration
        self.frameRate = frameRate
        self.canZoom = canZoom
        self.canSnap = canSnap
        self.anchorTime = anchorTime
        self.toggleSnapping = toggleSnapping
    }

    package var body: some View {
        let empty = duration > 0 ? nil : "Add something to the timeline first."
        let atLimit = !state.canZoomIn(duration: duration, viewportWidth: state.lastViewportWidth, frameRate: frameRate)
        LuttyToolGroup("Timeline view") {
            LuttyToolButton(
                "Snap",
                title: "Magnetic Snapping",
                systemImage: "arrow.right.and.line.vertical.and.arrow.left",
                detail: "Pulls the playhead and edits to cuts, moments, titles and beats.",
                shortcut: .toggleSnapping,
                rank: .extra,
                isOn: state.snappingEnabled,
                unavailable: empty ?? (canSnap ? nil : "This timeline has nothing to snap to."),
                action: toggleSnapping
            )
            .accessibilityIdentifier("lutty.timeline.snap")
            LuttyToolButton(
                "Zoom Out",
                title: "Zoom Out Timeline",
                systemImage: "minus.magnifyingglass",
                detail: "Show more of the timeline at once.",
                shortcut: .timelineZoomOut,
                rank: .never,
                unavailable: empty ?? (canZoom && !state.isFitted ? nil : "The whole timeline is already showing.")
            ) {
                state.zoomOut(duration: duration, viewportWidth: state.lastViewportWidth, frameRate: frameRate,
                              anchorTime: state.hoveredTime ?? anchorTime())
            }
            .accessibilityIdentifier("lutty.timeline.zoomOut")
            LuttyToolButton(
                "Fit",
                title: "Fit Timeline",
                systemImage: "arrow.left.and.right.square",
                detail: "Show the whole timeline in the space there is.",
                shortcut: .timelineFit,
                rank: .never,
                unavailable: empty ?? (state.isFitted ? "The whole timeline is already showing." : nil)
            ) {
                state.fitToView()
            }
            .accessibilityIdentifier("lutty.timeline.fit")
            LuttyToolButton(
                "Zoom In",
                title: "Zoom In Timeline",
                systemImage: "plus.magnifyingglass",
                detail: "Look closer, to work on single frames.",
                shortcut: .timelineZoomIn,
                rank: .never,
                unavailable: empty ?? (canZoom && !atLimit ? nil : "The timeline is already as close as it goes.")
            ) {
                state.zoomIn(duration: duration, viewportWidth: state.lastViewportWidth, frameRate: frameRate,
                             anchorTime: state.hoveredTime ?? anchorTime())
            }
            .accessibilityIdentifier("lutty.timeline.zoomIn")
        }
    }
}

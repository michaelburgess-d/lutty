import LuttyCore
import SwiftUI

/// The one tray at the bottom of the left-hand column on every tab: transport and lanes, then the media selector.
/// `WorkspaceView` creates it once, outside the per-tab content, so its identity, scroll position and the
/// playhead it shows survive every tab switch. Its transport drives the selected clip, or the Unify storyboard
/// while Unify is open; its selector's click follows `TraySelectorRole`.
@MainActor
struct WorkspaceTray: View {
    @ObservedObject var workspace: Workspace
    let layout: LuttyCore.PreviewLayout

    var body: some View {
        VStack(spacing: 0) {
            switch layout.transport {
            case .clip:
                HStack(spacing: 4) {
                    TransportView(workspace: workspace)
                        .devLabel("TransportView", row: 1)
                    VideoFrameActions(workspace: workspace).padding(.trailing, 8)
                }
                .frame(height: LuttyCore.PreviewLayout.transportHeight)
                .background(LuttyTheme.rail)
                .accessibilityIdentifier("lutty.tray.transport")
                VStack(spacing: 0) {
                    if layout.momentsLaneHeight > 0 {
                        MomentsLane(entries: workspace.momentLaneEntries, selectedID: workspace.selectedMomentID,
                                    duration: workspace.duration, playhead: workspace.playhead,
                                    actions: .init(select: workspace.selectMoment,
                                                   seek: { workspace.scrub(to: $0, precise: true) },
                                                   add: workspace.addMoment, setBounds: workspace.setMomentBounds,
                                                   remove: workspace.removeMoment, dismiss: workspace.dismissMoment,
                                                   markerFocusChanged: { workspace.momentMarkerFocused = $0 }),
                                    addShortcut: .addMoment, previousShortcut: .previousMoment, nextShortcut: .nextMoment,
                                    allowsAdd: workspace.canAddMoment)
                        .devLabel("MomentsLane")
                    }
                    TimelineEditor(workspace: workspace)
                        .devLabel("TimelineEditor")
                    AudioTimeline(workspace: workspace)
                        .devLabel("AudioTimeline")
                }
                .frame(height: layout.videoControlsHeight - LuttyCore.PreviewLayout.transportHeight, alignment: .top)
                .clipped()
                .background(LuttyTheme.rail)
                .accessibilityIdentifier("lutty.tray.timeline")
            case .storyboard:
                UnifyTransport(unify: workspace.unify)
                    .accessibilityIdentifier("lutty.tray.transport")
                    .devLabel("UnifyTransport", row: 1)
            case .none:
                EmptyView()
            }
            // Hidden leaves no selector; the strip, rows and grid take the height `PreviewLayout` gives them. The
            // grid's drag handle measures against the whole column, and the canvas above keeps its minimum.
            if layout.filmstripHeight > 0 {
                MediaSelector(workspace: workspace, height: layout.filmstripHeight, columnHeight: layout.trayTop + layout.trayHeight,
                              maximumGridHeight: layout.filmstripHeight + layout.canvasHeight
                                  - LuttyCore.PreviewLayout.minimumCanvasHeightWithGrid)
                    .frame(height: layout.filmstripHeight)
                    .background(LuttyTheme.rail)
                    .accessibilityIdentifier("lutty.tray.mediaSelector")
                    .devLabel("MediaSelector", row: 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Transport and media")
        .accessibilityIdentifier("lutty.tray")
    }
}

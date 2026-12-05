import LuttyCore
import SwiftUI

/// The one tray at the bottom of the left-hand column on every tab: transport and lanes, then the media selector.
/// `WorkspaceView` creates it once, outside the per-tab content, so its identity, scroll position and the
/// playhead it shows survive every tab switch. Its transport drives the selected clip, or the Unify storyboard
/// while Unify is open; its selector's click follows `TraySelectorRole`.
///
/// On the tabs that show the preview, the clip's transport row ends with the preview's controls
/// (`PreviewControls`), next to Grab Frame. A still's controls have a row of their own in `WorkspaceColumnHost`.
///
/// The lanes and the media selector hide and show the same way, from one place: the Timeline and Media toggles at
/// the left end of the window's status line (`Workspace.statusToggles`). A hidden region takes no room, and the
/// lanes keep the column's full width.
@MainActor
struct WorkspaceTray: View {
    @ObservedObject var workspace: Workspace
    let layout: LuttyCore.PreviewLayout

    /// Width of the media selector's control column at its left edge.
    static let edgeColumnWidth: CGFloat = 30
    /// A cell in that column: one icon, short enough for its four to fit the strip.
    static let edgeCellSize = CGSize(width: edgeColumnWidth, height: 24)
    /// Space between the last control of a row and the column's right edge.
    static let rowTrailingInset: CGFloat = 6

    var body: some View {
        VStack(spacing: 0) {
            switch layout.transport {
            case .clip:
                // The row shows as much as the column has room for. A narrower column first shortens the transport
                // (the playhead time alone, and the speed as a menu); only the narrowest drops Enhance's label.
                ViewThatFits(in: .horizontal) {
                    transportRow(compactTransport: false, compactControls: false)
                    transportRow(compactTransport: true, compactControls: false)
                    transportRow(compactTransport: true, compactControls: true)
                }
                .frame(height: LuttyCore.PreviewLayout.transportHeight)
                .frame(maxWidth: .infinity)
                .background(LuttyTheme.rail)
                .accessibilityIdentifier("lutty.tray.transport")
                // Hidden lanes leave the transport row alone; `PreviewLayout` gives the canvas their height.
                if layout.showsLanes {
                    HStack(alignment: .top, spacing: 0) {
                        VStack(spacing: 0) {
                            if layout.showsMomentsLane {
                                MomentsLane(entries: workspace.momentLaneEntries, selectedID: workspace.selectedMomentID,
                                            duration: workspace.duration, playhead: workspace.playhead,
                                            actions: .init(select: workspace.selectMoment,
                                                           seek: { workspace.scrub(to: $0, precise: true) },
                                                           add: workspace.addMoment, setBounds: workspace.setMomentBounds,
                                                           remove: workspace.removeMoment, dismiss: workspace.dismissMoment,
                                                           keep: workspace.keepMoment, cutToMoment: workspace.cutToMoment,
                                                           markerFocusChanged: { workspace.momentMarkerFocused = $0 }),
                                            addShortcut: .addMoment, previousShortcut: .previousMoment, nextShortcut: .nextMoment,
                                            allowsAdd: workspace.canAddMoment,
                                            trailingWidth: TimelineLaneLayout.trailingWidth(showingConformChip: workspace.isHighFPSConformEligible))
                                .devLabel("MomentsLane")
                            }
                            TimelineEditor(workspace: workspace)
                                .devLabel("TimelineEditor")
                            AudioTimeline(workspace: workspace)
                                .devLabel("AudioTimeline")
                        }
                    }
                    .frame(height: layout.lanesHeight, alignment: .top)
                    .clipped()
                    .background(LuttyTheme.rail)
                    .accessibilityIdentifier("lutty.tray.timeline")
                }
            case .storyboard:
                UnifyTransport(unify: workspace.unify)
                    .accessibilityIdentifier("lutty.tray.transport")
                    .devLabel("UnifyTransport", row: 1)
            case .none:
                EmptyView()
            }
            // The strip, rows and grid take the height `PreviewLayout` gives them; a hidden selector takes none. The
            // grid's drag handle measures against the whole column, and the canvas above keeps its minimum.
            if layout.showsSelector {
                MediaSelector(workspace: workspace, height: layout.filmstripHeight, columnHeight: layout.columnHeight,
                              maximumGridHeight: layout.maximumGridHeight)
                    .frame(height: layout.filmstripHeight)
                    .clipped()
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

    /// The clip's transport row: Play, scrub bar, time and speed, then Grab Frame and, on the tabs that show the
    /// preview, the preview's controls at the right end.
    private func transportRow(compactTransport: Bool, compactControls: Bool) -> some View {
        HStack(spacing: 4) {
            TransportView(workspace: workspace, compact: compactTransport)
                .devLabel("TransportView", row: 1)
            VideoFrameActions(workspace: workspace)
            if layout.controlsPlacement == .clipTransport {
                PreviewControls(workspace: workspace, compact: compactControls)
                    .devLabel("PreviewControls", row: 1)
            }
        }
        .padding(.trailing, Self.rowTrailingInset)
        .frame(height: LuttyCore.PreviewLayout.transportHeight)
    }
}

import LuttyCore
import SwiftUI

/// The one tray at the bottom of the left-hand column on every tab: transport and lanes, then the media selector.
/// `WorkspaceView` creates it once, outside the per-tab content, so its identity, scroll position and the
/// playhead it shows survive every tab switch. Its transport drives the selected clip, or the Unify storyboard
/// while Unify is open; its selector's click follows `TraySelectorRole`.
///
/// On the tabs that show the preview, the clip's transport row ends with the preview's controls
/// (`PreviewControls`), next to Grab Frame. A still's controls have a row of their own in `WorkspaceStage`.
///
/// The lanes and the media selector hide the same way: each has a narrow column at its left edge
/// (`edgeColumnWidth`) with the same hide icon at its top, a hidden region takes no room, and both come back from
/// the window's status line (`Workspace.statusRestores`): Show Timeline and Show Media.
@MainActor
struct WorkspaceTray: View {
    @ObservedObject var workspace: Workspace
    let layout: LuttyCore.PreviewLayout

    /// Width of the column at the left edge of the lanes and of the media selector. The transport's Play button is
    /// centred on it too, so the tray's left-edge controls share one axis.
    static let edgeColumnWidth: CGFloat = 28
    /// A cell in an edge column: one icon, short enough for the selector's five to fit its strip.
    static let edgeCellSize = CGSize(width: edgeColumnWidth, height: 20)
    /// The symbol that hides a tray region, at the top of its edge column.
    static let hideSymbol = "eye.slash"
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
                        // The lanes' edge column. Its hide icon lines up with the first lane's row.
                        hideLanesButton
                            .padding(.top, layout.momentsLaneHeight > 0 ? 2 : 10)
                            .frame(width: Self.edgeColumnWidth)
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
                    }
                    .frame(height: layout.videoControlsHeight - LuttyCore.PreviewLayout.transportHeight, alignment: .top)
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
            if layout.filmstripHeight > 0 {
                MediaSelector(workspace: workspace, height: layout.filmstripHeight, columnHeight: layout.trayTop + layout.trayHeight,
                              maximumGridHeight: layout.filmstripHeight + layout.canvasHeight
                                  - LuttyCore.PreviewLayout.minimumCanvasHeightWithGrid)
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
            if layout.showsPreviewControls {
                PreviewControls(workspace: workspace, compact: compactControls)
                    .devLabel("PreviewControls", row: 1)
            }
        }
        .padding(.trailing, Self.rowTrailingInset)
        .frame(height: LuttyCore.PreviewLayout.transportHeight)
    }

    /// Hides the clip's moments, video and audio lanes (`LayoutPreferences.lanes`), as View ▸ Hide Timeline Lanes
    /// and its shortcut do. It is the same icon, in the same place, as the media selector's hide control; the
    /// status line's Show Timeline brings the lanes back.
    private var hideLanesButton: some View {
        TrayIconButton(title: "Hide Timeline Lanes", systemImage: Self.hideSymbol,
                       detail: "Leave only the transport row, so the preview grows. Show Timeline in the status "
                           + "line brings the moments, video and audio lanes back.",
                       shortcut: .toggleTimelineLanes, size: Self.edgeCellSize) {
            workspace.layout.lanes = false
        }
        .accessibilityIdentifier("lutty.tray.lanesToggle")
    }
}

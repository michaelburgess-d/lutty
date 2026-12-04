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
                    VideoFrameActions(workspace: workspace)
                    lanesDisclosure.padding(.trailing, 6)
                }
                .frame(height: LuttyCore.PreviewLayout.transportHeight)
                .background(LuttyTheme.rail)
                .accessibilityIdentifier("lutty.tray.transport")
                // Collapsed lanes leave the transport row alone; `PreviewLayout` gives the canvas their height.
                if layout.showsLanes {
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
                }
            case .storyboard:
                UnifyTransport(unify: workspace.unify)
                    .accessibilityIdentifier("lutty.tray.transport")
                    .devLabel("UnifyTransport", row: 1)
            case .none:
                EmptyView()
            }
            // Hidden leaves a thin bar that brings the selector back; the strip, rows and grid take the height
            // `PreviewLayout` gives them. The grid's drag handle measures against the whole column, and the canvas
            // above keeps its minimum.
            if layout.selectorCollapsed {
                collapsedSelector
                    .frame(height: layout.filmstripHeight)
                    .background(LuttyTheme.rail)
                    .accessibilityIdentifier("lutty.tray.mediaSelector")
                    .devLabel("MediaSelector", row: 1)
            } else if layout.filmstripHeight > 0 {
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

    /// The hidden selector's bar: one click, or the Show/Hide Media Selector shortcut, brings the strip back.
    private var collapsedSelector: some View {
        let count = workspace.trayMedia.count
        let files = count == 1 ? "1 file" : "\(count.formatted()) files"
        return Button {
            workspace.layout.selector = .strip
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.up").font(.system(size: 10, weight: .semibold))
                Text("Show Media").font(LuttyTheme.secondaryFont.weight(.medium))
                Text("· " + files + (workspace.libraryFiltersActive ? " shown by the filter" : ""))
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 0)
            }
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .top) { Rectangle().fill(LuttyTheme.divider).frame(height: 1).allowsHitTesting(false) }
        .optionTooltip("Show Media Selector", detail: "Bring back the media selector as one row of thumbnails. Its "
                       + "size menu also offers two rows or a grid. Applies on every tab.",
                       action: .toggleMediaSelector)
        .accessibilityLabel("Show Media Selector")
        .accessibilityValue(files)
    }

    /// The disclosure at the end of the transport row: collapses or expands the clip's moments, video and audio
    /// lanes (`LayoutPreferences.lanes`), as View ▸ Hide Timeline Lanes and its shortcut do.
    private var lanesDisclosure: some View {
        let shown = layout.showsLanes
        let title = shown ? "Hide Timeline Lanes" : "Show Timeline Lanes"
        return Button {
            workspace.layout.lanes.toggle()
        } label: {
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(LuttyTheme.secondary)
                .rotationEffect(.degrees(shown ? 90 : 0))
                .frame(width: 22, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .optionTooltip(title, detail: shown ? "Leave only the transport row, so the preview grows."
                       : "Show the moments, video and audio lanes under the transport row.",
                       action: .toggleTimelineLanes)
        .accessibilityLabel("Timeline Lanes")
        .accessibilityValue(shown ? "Expanded" : "Collapsed")
        .accessibilityIdentifier("lutty.tray.lanesToggle")
    }
}

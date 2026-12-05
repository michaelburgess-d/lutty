import CoreGraphics
import LuttyCore
import SwiftUI

/// The layout controls' narrow preference adapter (UI foundation slice D). The status line, View menu, shortcuts,
/// Settings, the preview's overlays and controls, the media selector and its accessibility actions all change the
/// layout through these operations, which apply the shared `LayoutPreferences` operations through the one writer,
/// `changeLayout`. The CLI applies the same operations to its view state.
///
/// Layout is a setting, not an edit: none of these is undoable or recorded by Automation.
@MainActor
extension Workspace {
    /// Hides a shown region or shows a hidden one. A hidden media selector comes back as the strip.
    func toggleLayoutRegion(_ region: LayoutRegion) {
        changeLayout { $0.toggle(region) }
    }

    /// Shows a region the next step needs, such as the inspector for a palette jump. A shown region keeps its
    /// state, so a rows or grid selector stays as it is; a hidden selector comes back as the strip.
    func showLayoutRegion(_ region: LayoutRegion) {
        changeLayout { $0.setShown(true, region) }
    }

    func setSelectorSize(_ size: SelectorSize) {
        changeLayout { $0.setSelector(size) }
    }

    /// Cycle Media Selector Size: Strip, Rows and Grid in turn; a hidden selector comes back as the strip.
    func cycleSelectorSize() {
        changeLayout { $0.cycleSelector() }
    }

    func setPreviewArrangement(_ arrangement: PreviewArrangement) {
        changeLayout { $0.setArrangement(arrangement) }
    }

    /// The grid selector's height from a drag on its top edge, within the grid's and the canvas's minimums.
    func setGridHeight(_ height: CGFloat, columnHeight: CGFloat, maximumHeight: CGFloat) {
        changeLayout { $0.setGridHeight(height, columnHeight: columnHeight, maximumHeight: maximumHeight) }
    }

    /// The grid's accessibility increment and decrement: a step of the column from the displayed height, within the
    /// same bounds as the drag.
    func stepGridHeight(by steps: Int, from displayedHeight: CGFloat, columnHeight: CGFloat, maximumHeight: CGFloat) {
        changeLayout {
            $0.stepGridHeight(by: steps, from: displayedHeight, columnHeight: columnHeight, maximumHeight: maximumHeight)
        }
    }

    func moveOverlay(_ overlay: PreviewOverlay, to anchor: OverlayAnchor) {
        changeLayout { $0.moveOverlay(overlay, to: anchor) }
    }

    func setOverlayHidden(_ hidden: Bool, for overlay: PreviewOverlay) {
        changeLayout { $0.setOverlayHidden(hidden, for: overlay) }
    }

    func resetOverlayPosition(_ overlay: PreviewOverlay) {
        changeLayout { $0.resetOverlayPosition(overlay) }
    }

    func resetOverlayPositions() {
        changeLayout { $0.resetOverlayPositions() }
    }

    func setSafeZoneGuide(_ guide: SafeZoneGuide) {
        changeLayout { $0.setSafeZoneGuide(guide) }
    }

    func setShowReelGridCrop(_ show: Bool) {
        changeLayout { $0.setShowReelGridCrop(show) }
    }

    func toggleSafeZoneGuide() {
        changeLayout { $0.cycleSafeZoneGuide() }
    }

    /// Reset Layout: the default layout only. Reset UI (`resetUI`) also collapses the sections.
    func resetLayout() {
        changeLayout { $0.reset() }
        multiPreview.layoutStyleChanged()
    }

    /// The adapter Settings binds its layout rows through.
    /// Settings keeps a snapshot for drawing and reads live through `read`. A workspace that has gone reads the saved
    /// layout and changes nothing.
    var layoutAdapter: LayoutPreferenceAdapter {
        LayoutPreferenceAdapter(current: layout,
                                read: { [weak self] in self?.layout ?? LuttySettings.shared.layout },
                                change: { [weak self] change in self?.changeLayout(change) })
    }
}

/// Reads the current layout and applies `LayoutPreferences` operations through `Workspace.changeLayout`, for views
/// such as Settings that do not hold the workspace.
///
/// `current` is the layout when the adapter was made: a value the view draws from, so it redraws when the layout
/// changes, including a capture session's in-memory layout, which `LuttySettings` does not publish. Bindings still
/// read the live value through `read` each time, so a write never starts from a stale snapshot.
@MainActor
struct LayoutPreferenceAdapter {
    let current: LayoutPreferences
    let read: () -> LayoutPreferences
    let change: ((inout LayoutPreferences) -> Void) -> Void

    func binding<Value>(_ get: @escaping (LayoutPreferences) -> Value,
                        _ set: @escaping (inout LayoutPreferences, Value) -> Void) -> Binding<Value> {
        Binding(get: { get(read()) }, set: { newValue in change { set(&$0, newValue) } })
    }
}

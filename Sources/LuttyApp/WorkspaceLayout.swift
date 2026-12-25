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
        if region == .lanes {
            let next = !columnRegions.effectiveLanes
            surfaceLanesOverride = WorkspaceSurface.lanesStartHidden(page: page.automationName) ? next : nil
            changeLayout { $0.setShown(next, .lanes) }
            return
        }
        if region == .selector && page == .media && layout.selector == .hidden
            && !expandedPreviewHidesSelector {
            if effectiveSelectorOverride != nil {
                mediaVisitManuallyHidTray = true
            } else {
                mediaVisitManuallyHidTray = false
            }
            return
        }
        if region == .selector {
            mediaVisitManuallyHidTray = false
        }
        changeLayout { $0.toggle(region) }
    }

    /// Shows a region the next step needs, such as the inspector for a palette jump. A shown region keeps its
    /// state, so a rows or grid selector stays as it is; a hidden selector comes back as the strip.
    func showLayoutRegion(_ region: LayoutRegion) {
        if region == .lanes {
            surfaceLanesOverride = WorkspaceSurface.lanesStartHidden(page: page.automationName) ? true : nil
        }
        if region == .selector {
            mediaVisitManuallyHidTray = false
        }
        changeLayout { $0.setShown(true, region) }
    }

    /// Expand Preview is on, by the person's choice of what it hides.
    var isPreviewExpanded: Bool {
        layout.isPreviewExpanded(hiding: LuttySettings.shared.choice(ExpandPreviewChoice.self))
    }

    /// The media selector is hidden by Expand Preview, so arriving on the Media tab must not bring it back.
    var expandedPreviewHidesSelector: Bool {
        LuttySettings.shared.choice(ExpandPreviewChoice.self) == .everything && isPreviewExpanded
    }

    /// What Expand Preview does now, for its tooltip and menu item.
    var expandPreviewDetail: String {
        switch (LuttySettings.shared.choice(ExpandPreviewChoice.self), isPreviewExpanded) {
        case (.everything, true): "Puts back the Inspector, timeline and Media Tray that were showing before."
        case (.everything, false): "Hides the Inspector, timeline and Media Tray so the picture takes the window."
        case (.inspector, true): "Puts back the Inspector."
        case (.inspector, false): "Hides the Inspector to give the picture more room. Change what it hides in Settings › Interface."
        }
    }

    /// Expand Preview: hides what the person chose in Settings so the picture has more room, or puts back what it hid.
    func toggleExpandedPreview() {
        inspectorAutoRevealed = false
        mediaVisitManuallyHidTray = false
        var saved = previewExpansion
        let hides = LuttySettings.shared.choice(ExpandPreviewChoice.self)
        changeLayout { saved = $0.togglePreviewExpansion(saved: saved, hiding: hides) }
        previewExpansion = saved
        luttyAnnounce(isPreviewExpanded ? "Preview expanded" : "Preview restored")
    }

    /// What Expand Preview hid when the app last ran.
    nonisolated static var savedPreviewExpansion: PreviewExpansion? {
        get {
            UserDefaults.standard.data(forKey: "LuttyPreviewExpansion")
                .flatMap { try? JSONDecoder().decode(PreviewExpansion.self, from: $0) }
        }
        set {
            guard let data = newValue.flatMap({ try? JSONEncoder().encode($0) }) else {
                UserDefaults.standard.removeObject(forKey: "LuttyPreviewExpansion")
                return
            }
            UserDefaults.standard.set(data, forKey: "LuttyPreviewExpansion")
        }
    }

    func setLayoutSide(_ side: LayoutSide) {
        changeLayout { $0.setSide(side) }
    }

    func setInspectorWidth(_ width: Double?) {
        changeLayout { $0.setInspectorWidth(width) }
    }

    func setSelectorSize(_ size: SelectorSize) {
        if size == .hidden && page == .media {
            mediaVisitManuallyHidTray = true
        } else {
            mediaVisitManuallyHidTray = false
        }
        changeLayout { $0.setSelector(size) }
    }

    /// The slim row or the full strip while a video is open. The choice is remembered for every video.
    func setVideoStrip(full: Bool) {
        mediaVisitManuallyHidTray = false
        changeLayout { $0.setVideoStrip(full: full) }
    }

    /// Cycle Media Selector Size: Strip, Rows and Grid in turn; a hidden selector comes back as the strip.
    func cycleSelectorSize() {
        mediaVisitManuallyHidTray = false
        changeLayout { $0.cycleSelector() }
    }

    func setPreviewArrangement(_ arrangement: PreviewArrangement) {
        changeLayout { $0.setArrangement(arrangement) }
    }

    /// The grid selector's height from a drag on its top edge, within the grid's and the canvas's minimums.
    /// While `dragging`, the height is saved by `layoutStore.saveDrag()` when the drag ends.
    func setGridHeight(_ height: CGFloat, columnHeight: CGFloat, maximumHeight: CGFloat, dragging: Bool = false) {
        changeLayout(dragging: dragging) {
            $0.setGridHeight(height, columnHeight: columnHeight, maximumHeight: maximumHeight)
        }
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

    /// Reset Layout: the default layout only. Reset UI (`resetUI`) also restores each tab's starting section.
    func resetLayout() {
        inspectorAutoRevealed = false
        surfaceLanesOverride = nil
        previewExpansion = nil
        mediaVisitManuallyHidTray = false
        nleTimelineState.resetHeightClassOverrides()
        if unifyLoaded {
            unifyNLETimelineState.resetHeightClassOverrides()
        }
        if loadedRecord != nil {
            compositeNLETimelineState.resetHeightClassOverrides()
        }
        changeLayout { $0.reset() }
        multiPreview.layoutStyleChanged()
    }

    /// Current section scope for View menu and Command Palette Collapse All / Expand All actions (`UX-022`).
    var currentSectionScope: LuttySectionScope {
        if collectionsActive { return .collections }
        if clipsActive { return .clips }
        if isReelExportActive { return .exportReel }
        if isCompositeExportActive { return .exportComposite }
        if isCompositeActive { return .composite }
        if page == .record && loadedRecord?.section == .stream { return .recordStream }
        return page == .settings ? .settings(activeSettingsSection) : .page(page)
    }

    /// True when any non-tool section in the current scope is expanded by user choice (never instantiates `generation`).
    var hasAnyExpandedSectionInCurrentScope: Bool {
        let settings = LuttySettings.shared
        return LuttySectionRegistry.sections(in: currentSectionScope).contains { entry in
            guard entry.storage != .tool else { return false }
            if entry.isPrefix {
                return settings.expandedSections.contains { $0.hasPrefix(entry.id) }
            }
            switch entry.storage {
            case .settings:
                return settings.isSectionExpanded(entry.id, default: LuttySectionRegistry.defaultExpanded)
            case .defaults(let key):
                return UserDefaults.standard.bool(forKey: key)
            case .drafts:
                return generationLoaded && generation.allDrafts.contains(where: \.optionsExpanded)
            case .tool:
                return false
            }
        }
    }

    /// True when every static non-tool section in the current scope is already expanded (never instantiates `generation`).
    var allSectionsExpandedInCurrentScope: Bool {
        let settings = LuttySettings.shared
        let staticSections = LuttySectionRegistry.sections(in: currentSectionScope).filter {
            !$0.isPrefix && $0.storage != .tool
        }
        guard !staticSections.isEmpty else { return false }
        return staticSections.allSatisfy { entry in
            switch entry.storage {
            case .settings:
                return settings.isSectionExpanded(entry.id, default: LuttySectionRegistry.defaultExpanded)
            case .defaults(let key):
                return UserDefaults.standard.bool(forKey: key)
            case .drafts:
                return generationLoaded && generation.allDrafts.allSatisfy(\.optionsExpanded)
            case .tool:
                return true
            }
        }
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

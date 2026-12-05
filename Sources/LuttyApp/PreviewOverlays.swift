import LuttyCore
import SwiftUI

/// The preview's chrome (plan 56).
///
/// **Controls** are not an overlay. Single | Multi, Enhance, Clean Up, Expand Preview and Full Screen sit in a row
/// directly below the preview, at its right: at the end of a clip's transport row (`WorkspaceTray`), or in a row of
/// their own for a still or no media (`PreviewControlsRow`, `PreviewLayout.controlsRowHeight`). They are plain icons
/// in the style of the transport's Play button (`TrayIconButton`), and they never cover the picture or a crop.
///
/// **Info** is the one overlay: the file's name, size, time and style at one of nine anchors inside the canvas
/// (`LayoutPreferences.overlays`), 9 pt in from the edges and sized to its content, so it never takes clicks outside
/// its own bounds: the canvas keeps its clicks for play and pause, text editing and the crop. A right-click on it
/// offers Move To (the nine anchors), Hide and Reset Position, and Settings › UI › Layout, View › Preview Overlays
/// and the CLI do the same. It hides while a crop is edited, so it never covers the crop's handles.
///
/// Text overlays and crop handles are edits, not these. All of this is a layout preference, so it is not undoable
/// and Automation does not record it.
struct PreviewOverlays: ViewModifier {
    @ObservedObject var workspace: Workspace

    static let inset: CGFloat = 9

    func body(content: Content) -> some View {
        let shown = PreviewOverlay.allCases.filter(isVisible)
        // Overlays that share an anchor stack there.
        var anchors: [OverlayAnchor] = []
        for overlay in shown where !anchors.contains(workspace.layout.placement(for: overlay).anchor) {
            anchors.append(workspace.layout.placement(for: overlay).anchor)
        }
        let first = anchors.first
        return content
            .overlay { CullOverlayView(workspace: workspace) } // Cull mode's HUD, loupe and compare (plan 51).
            .overlay(alignment: first?.alignment ?? .center) {
                if let first { stack(at: first, overlays: shown) }
            }
    }

    private func isVisible(_ overlay: PreviewOverlay) -> Bool {
        guard !workspace.layout.placement(for: overlay).hidden, !workspace.cropEditing else { return false }
        switch overlay {
        case .info: return workspace.selection != nil && !workspace.showingGenerationJobPreview
        }
    }

    private func stack(at anchor: OverlayAnchor, overlays: [PreviewOverlay]) -> some View {
        let here = overlays.filter { workspace.layout.placement(for: $0).anchor == anchor }
        return VStack(alignment: anchor.alignment.horizontal, spacing: 6) {
            ForEach(here, id: \.self) { overlay in
                PreviewOverlayFrame(overlay: overlay, workspace: workspace) {
                    switch overlay {
                    case .info:
                        PreviewInfoOverlay(workspace: workspace)
                            .devLabel("PreviewInfoOverlay")
                    }
                }
            }
        }
        .padding(Self.inset)
    }
}

extension View {
    /// Places the preview's overlays over this canvas. See `PreviewOverlays`.
    func previewOverlays(_ workspace: Workspace) -> some View {
        modifier(PreviewOverlays(workspace: workspace))
    }
}

extension OverlayAnchor {
    /// The SwiftUI alignment for this anchor's unit point.
    var alignment: Alignment {
        let point = unitPoint
        let horizontal: HorizontalAlignment = point.x < 0.25 ? .leading : (point.x > 0.75 ? .trailing : .center)
        let vertical: VerticalAlignment = point.y < 0.25 ? .top : (point.y > 0.75 ? .bottom : .center)
        return Alignment(horizontal: horizontal, vertical: vertical)
    }

    var title: String {
        switch self {
        case .topLeading: "Top Left"
        case .top: "Top"
        case .topTrailing: "Top Right"
        case .leading: "Left"
        case .center: "Center"
        case .trailing: "Right"
        case .bottomLeading: "Bottom Left"
        case .bottom: "Bottom"
        case .bottomTrailing: "Bottom Right"
        }
    }
}

extension PreviewOverlay {
    var title: String {
        switch self {
        case .info: "Info"
        }
    }

    var detail: String {
        switch self {
        case .info: "The current file's name, size, time and style."
        }
    }
}

/// One overlay, with its right-click menu: Move To, Hide and Reset Position.
private struct PreviewOverlayFrame<Content: View>: View {
    let overlay: PreviewOverlay
    @ObservedObject var workspace: Workspace
    @ViewBuilder let content: () -> Content

    var body: some View {
        let placement = workspace.layout.placement(for: overlay)
        content()
            .contextMenu {
                Menu("Move \(overlay.title) To") {
                    ForEach(OverlayAnchor.allCases, id: \.self) { anchor in
                        Button {
                            workspace.moveOverlay(overlay, to: anchor)
                        } label: {
                            if anchor == placement.anchor { Label(anchor.title, systemImage: "checkmark") }
                            else { Text(anchor.title) }
                        }
                    }
                }
                Button("Hide \(overlay.title)") { workspace.setOverlayHidden(true, for: overlay) }
                Button("Reset Position") { workspace.resetOverlayPosition(overlay) }
                .disabled(placement.anchor == overlay.defaultPlacement.anchor)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(overlay.title) overlay")
            .accessibilityValue(placement.anchor.title)
            .accessibilityAction(named: "Hide") { workspace.setOverlayHidden(true, for: overlay) }
            .accessibilityIdentifier("lutty.stage.overlay.\(overlay.rawValue)")
    }
}

/// A plain icon button for the tray's rows and edge columns: a glyph with no surface behind it, like the
/// transport's Play button. `active` draws it in the accent colour, for the current choice of a toggle.
struct TrayIconButton: View {
    /// The cell in a row: as tall as the Play button.
    static let rowSize = CGSize(width: 30, height: 28)
    /// The glyph size, as large as Play and Grab Frame so each icon reads at a glance.
    static let glyphSize: CGFloat = 15

    let title: String
    let systemImage: String
    var detail = ""
    var shortcut: ShortcutAction?
    var active = false
    var size = TrayIconButton.rowSize
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: Self.glyphSize, weight: .medium))
                .foregroundStyle(active ? LuttyTheme.accent : LuttyTheme.primary)
                .frame(width: size.width, height: size.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(title)
        .optionTooltip(title, detail: detail, action: shortcut)
    }
}

/// The preview's controls: Single | Multi, Enhance on the editing tabs, Clean Up, Expand Preview and Full Screen,
/// with Multi's pages before them. They are the same on a clip's transport row and on a still's own row, so each
/// keeps its place at the right, directly below the preview.
@MainActor
struct PreviewControls: View {
    @ObservedObject var workspace: Workspace
    /// Enhance shows its icon alone, for a narrow column.
    var compact = false
    /// Multi's pages show here, in short form. The still's own row shows them in full at its leading end instead.
    var showsPaging = true
    // Read here so Enhance and its popover redraw when Settings changes the steps.
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        let regions = workspace.columnRegions
        HStack(spacing: 2) {
            if showsPaging, workspace.multiPreviewEffective, workspace.layout.multiStyle == .compare {
                MultiPreviewPaging(workspace: workspace, model: workspace.multiPreview, compact: true)
            }
            arrangementControl
            if workspace.multiPreviewEffective {
                profileGridStyleToggle
            }
            if Workspace.enhanceTabs.contains(workspace.page) {
                EnhanceControl(model: workspace.enhancePresentation(
                    stillSteps: EnhancePreferences.encode(Set(settings.enhanceStillSteps)),
                    videoSteps: EnhancePreferences.encode(Set(settings.enhanceVideoSteps))
                ), compact: compact)
            }
            if regions.showsRail, workspace.page != .settings {
                TrayIconButton(title: "Clean Up", systemImage: "sparkles",
                               detail: "Open AI Clean Up for the selected media: edit a photo, a frame or a clip "
                                   + "with a prompt.",
                               action: workspace.openCleanup)
                    .disabled(workspace.selection == nil)
            }
            if regions.showsRail { expandButton(showsInspector: regions.showsInspector) }
            if WorkspaceSurface.stagePages.contains(workspace.page.automationName) {
                PreviewFullscreenButton(workspace: workspace)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview controls")
        .accessibilityIdentifier("lutty.stage.controls")
    }

    /// Single | Multi, as View ▸ Preview, its CLI `view preview` and `set-arrangement` choose. While Multi is chosen
    /// but the preview shows one file, its icon dims and its tooltip says why.
    private var arrangementControl: some View {
        let arrangement = workspace.layout.arrangement
        let fallback = arrangement == .multi && !workspace.multiPreviewEffective
        let reason = workspace.multiPreviewSingleReason
        let multiDetail = (fallback ? reason + (reason.hasSuffix(".") ? " " : ". ") : "")
            + "Show the selected files side by side, with their edits."
        return HStack(spacing: 0) {
            ForEach(PreviewArrangement.allCases, id: \.self) { choice in
                let selected = arrangement == choice
                let multi = choice == .multi
                let waiting = multi && fallback
                TrayIconButton(title: multi ? "Multi Preview" : "Single Preview",
                               systemImage: multi ? "square.grid.2x2" : "rectangle",
                               detail: multi ? multiDetail : "Show only the current file.",
                               active: selected) {
                    workspace.setPreviewArrangement(choice)
                }
                .opacity(waiting ? 0.6 : 1)
                .accessibilityValue(waiting ? reason : "")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview arrangement")
        .accessibilityIdentifier("lutty.stage.arrangement")
    }

    /// Compact Compare | Profile Grid toggle shown beside Single | Multi when Multi preview is effective.
    private var profileGridStyleToggle: some View {
        let isGrid = workspace.layout.multiStyle == .profileGrid
        return TrayIconButton(
            title: isGrid ? "Compare Grid" : "Profile Grid",
            systemImage: isGrid ? "square.grid.3x3.fill" : "square.grid.3x3",
            detail: isGrid
                ? "Showing 3-column Instagram Profile Grid. Click to switch back to Compare preview."
                : "Preview selected files as a 3-column Instagram Profile Grid.",
            shortcut: .toggleProfileGrid,
            active: isGrid
        ) {
            workspace.toggleProfileGrid()
        }
        .accessibilityValue(isGrid ? "Profile Grid" : "Compare")
        .accessibilityIdentifier("lutty.stage.profileGridToggle")
    }

    /// Expand Preview hides the inspector so the preview takes its width, and shows it again
    /// (`LayoutPreferences.inspector`), as View ▸ Hide Inspector and its shortcut do. The rail stays.
    private func expandButton(showsInspector: Bool) -> some View {
        let expanded = !showsInspector
        return TrayIconButton(title: "Expand Preview", systemImage: "arrow.left.and.right",
                              detail: expanded ? "The inspector is hidden. Click to show it beside the preview again."
                                  : "Hide the inspector so the preview takes its width. The rail stays. Click again "
                                  + "to show the inspector.",
                              shortcut: .toggleInspector, active: expanded) {
            workspace.toggleLayoutRegion(.inspector)
        }
        .accessibilityValue(expanded ? "Expanded" : "Not expanded")
        .accessibilityIdentifier("lutty.stage.expandPreview")
    }
}

/// The preview's controls for a still or no media: a row of their own directly below the canvas, as tall as a
/// clip's transport row, whose right end holds the same controls. Multi's pages, or why Multi shows one file, sit
/// at its leading end.
@MainActor
struct PreviewControlsRow: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        HStack(spacing: 8) {
            if workspace.multiPreviewEffective {
                if workspace.layout.multiStyle == .compare {
                    MultiPreviewPaging(workspace: workspace, model: workspace.multiPreview, compact: false)
                }
            } else if workspace.layout.arrangement == .multi {
                Text(workspace.multiPreviewSingleReason)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("lutty.stage.multiPreview.note")
            }
            Spacer(minLength: 0)
            PreviewControls(workspace: workspace, showsPaging: false)
        }
        .padding(.leading, 10)
        .padding(.trailing, WorkspaceTray.rowTrailingInset)
        .frame(maxWidth: .infinity)
        .frame(height: LuttyCore.PreviewLayout.transportHeight)
        .background(LuttyTheme.rail)
    }
}

/// Multi's page arrows, "Page n of m" and, with a still current, Play Page. Page Up and Page Down also turn pages
/// while the Multi preview has focus (`MultiPreview`). `compact` shortens the count to "n/m" for a clip's transport
/// row.
@MainActor
private struct MultiPreviewPaging: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: MultiPreviewModel
    let compact: Bool

    var body: some View {
        let grid = MultiPreviewLayout(in: .zero, fileCount: workspace.multiPreviewFiles.count,
                                      perPage: workspace.layout.multiPerPage, page: workspace.multiPreviewPage)
        let playsPage = model.pageHasVideo && !workspace.isVideo
        if grid.pageCount > 1 || playsPage {
            HStack(spacing: compact ? 0 : 2) {
                if playsPage {
                    // With a still current, the tray has no transport; this plays every clip on the page.
                    TrayIconButton(title: model.pagePlaying ? "Pause Page" : "Play Page",
                                   systemImage: model.pagePlaying ? "pause.fill" : "play.fill",
                                   detail: model.pagePlaying ? "Pause every clip on this page."
                                       : "Play every clip on this page.") {
                        model.togglePagePlayback()
                    }
                }
                if grid.pageCount > 1 {
                    TrayIconButton(title: "Previous Page", systemImage: "chevron.left",
                                   detail: "Show the previous page of the selection (Page Up).",
                                   size: CGSize(width: compact ? 18 : 22, height: TrayIconButton.rowSize.height)) {
                        workspace.multiPreviewPage = max(0, grid.page - 1)
                    }
                    .disabled(grid.page == 0)
                    Text(compact ? "\(grid.page + 1)/\(grid.pageCount)" : "Page \(grid.page + 1) of \(grid.pageCount)")
                        .font(LuttyTheme.secondaryFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityLabel("Page \(grid.page + 1) of \(grid.pageCount)")
                        .accessibilityIdentifier("lutty.stage.multiPreview.page")
                    TrayIconButton(title: "Next Page", systemImage: "chevron.right",
                                   detail: "Show the next page of the selection (Page Down).",
                                   size: CGSize(width: compact ? 18 : 22, height: TrayIconButton.rowSize.height)) {
                        workspace.multiPreviewPage = min(grid.pageCount - 1, grid.page + 1)
                    }
                    .disabled(grid.page >= grid.pageCount - 1)
                }
            }
            .padding(.trailing, compact ? 4 : 0)
        }
    }
}

/// Info: the current file's name, pixel size, time for a clip, and its style. It reads only what the workspace
/// already holds, so showing it never starts a metadata read.
@MainActor
struct PreviewInfoOverlay: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let file = workspace.selection {
                Text(file.lastPathComponent)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                let details = [sizeText, timeText, styleText].compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator: " · "))
                        .font(LuttyTheme.secondaryFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: 360, alignment: .leading)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .combine)
    }

    private var sizeText: String? {
        let size = workspace.sourceSize
        guard size.width > 0, size.height > 0 else { return nil }
        return "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
    }

    private var timeText: String? {
        guard workspace.isVideo, workspace.duration > 0 else { return nil }
        return "\(Self.timecode(workspace.playhead)) / \(Self.timecode(workspace.duration))"
    }

    /// The creative style, or the first enabled style layer's style, with a count of any further layers.
    private var styleText: String? {
        let grade = workspace.grade
        var names: [String] = []
        if let look = grade.look { names.append(look.title) }
        for layer in grade.styleLayers where layer.enabled {
            if let key = layer.styleKey {
                names.append(StockLook(rawValue: key)?.title ?? URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent)
            } else if layer.hasEffectiveAdjustments {
                names.append(layer.name)
            }
        }
        guard let first = names.first else { return nil }
        return names.count > 1 ? "\(first) +\(names.count - 1)" : first
    }

    private static func timecode(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded(.down))
        return "\(tenths / 600):" + String(format: "%02d.%d", tenths / 10 % 60, tenths % 10)
    }
}

/// View menu commands for the layout (plan 56): the inspector, the timeline lanes, the preview arrangement, the
/// preview overlays and Reset Layout. Each is a layout preference, so none is undoable or recorded by Automation.
struct LayoutCommands: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let layout = workspace.layout
        Button(layout.inspector ? "Hide Inspector" : "Show Inspector") { workspace.toggleLayoutRegion(.inspector) }
        Button(layout.lanes ? "Hide Timeline Lanes" : "Show Timeline Lanes") { workspace.toggleLayoutRegion(.lanes) }
        Picker("Preview", selection: Binding(
            get: { workspace.layout.arrangement }, set: { workspace.setPreviewArrangement($0) }
        )) {
            Text("Single").tag(PreviewArrangement.single)
            Text("Multi").tag(PreviewArrangement.multi)
        }
        Menu("Preview Overlays") {
            ForEach(PreviewOverlay.allCases, id: \.self) { overlay in
                Toggle("Show \(overlay.title)", isOn: Binding(
                    get: { !workspace.layout.placement(for: overlay).hidden },
                    set: { shown in workspace.setOverlayHidden(!shown, for: overlay) }
                ))
            }
            Divider()
            Button("Reset Overlay Positions", action: workspace.resetOverlayPositions)
        }
        Button("Reset Layout", action: workspace.resetLayout)
    }
}

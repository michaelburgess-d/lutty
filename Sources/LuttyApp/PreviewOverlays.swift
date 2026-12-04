import LuttyCore
import SwiftUI

/// The preview's chrome (plan 56): the Controls overlay and the Info overlay, each at one of nine anchors inside the
/// canvas (`LayoutPreferences.overlays`).
///
/// Each overlay sits at its anchor, 9 pt in from the canvas edges, and is sized to its content, so it never takes
/// clicks outside its own bounds: the canvas keeps its clicks for play and pause, text editing and the crop. There
/// is no grip: a right-click on an overlay offers Move To (the nine anchors), Hide and Reset Position, and Settings ›
/// UI › Layout, View › Preview Overlays and the CLI do the same. Hidden overlays come back from those too.
///
/// Text overlays and crop handles are edits, not these. While a crop is edited both overlays hide, so they never
/// cover the crop's handles. A layout preference, so moving one is not undoable and Automation does not record it.
struct PreviewOverlays: ViewModifier {
    @ObservedObject var workspace: Workspace

    static let inset: CGFloat = 9

    func body(content: Content) -> some View {
        let layout = workspace.layout
        let shown = PreviewOverlay.allCases.filter(isVisible)
        // Overlays that share an anchor stack there, Controls nearest the edge it is anchored to.
        var anchors: [OverlayAnchor] = []
        for overlay in shown where !anchors.contains(layout.placement(for: overlay).anchor) {
            anchors.append(layout.placement(for: overlay).anchor)
        }
        let first = anchors.first
        let second = anchors.count > 1 ? anchors[1] : nil
        return content
            .overlay(alignment: first?.alignment ?? .center) {
                if let first { stack(at: first, overlays: shown) }
            }
            .overlay(alignment: second?.alignment ?? .center) {
                if let second { stack(at: second, overlays: shown) }
            }
    }

    private func isVisible(_ overlay: PreviewOverlay) -> Bool {
        guard !workspace.layout.placement(for: overlay).hidden, !workspace.cropEditing else { return false }
        switch overlay {
        case .controls: return workspace.selection != nil || workspace.multiPreviewEffective
        case .info: return workspace.selection != nil
        }
    }

    private func stack(at anchor: OverlayAnchor, overlays: [PreviewOverlay]) -> some View {
        let here = overlays.filter { workspace.layout.placement(for: $0).anchor == anchor }
        let ordered = anchor.unitPoint.y > 0.5 ? Array(here.reversed()) : here
        return VStack(alignment: anchor.alignment.horizontal, spacing: 6) {
            ForEach(ordered, id: \.self) { overlay in
                PreviewOverlayFrame(overlay: overlay, workspace: workspace) {
                    switch overlay {
                    case .controls:
                        PreviewControlsOverlay(workspace: workspace)
                            .devLabel("PreviewControlsOverlay")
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
        case .controls: "Controls"
        case .info: "Info"
        }
    }

    var detail: String {
        switch self {
        case .controls: "Single or Multi, Enhance, Clean Up, Full Screen and Multi pages."
        case .info: "The current file's name, size, time and style."
        }
    }
}

extension Workspace {
    /// Changes one overlay's placement in the layout preferences.
    func updateOverlay(_ overlay: PreviewOverlay, _ modify: (inout PreviewOverlayPlacement) -> Void) {
        var placement = layout.placement(for: overlay)
        modify(&placement)
        layout.setPlacement(placement, for: overlay)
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
                            workspace.updateOverlay(overlay) { $0.anchor = anchor }
                        } label: {
                            if anchor == placement.anchor { Label(anchor.title, systemImage: "checkmark") }
                            else { Text(anchor.title) }
                        }
                    }
                }
                Button("Hide \(overlay.title)") { workspace.updateOverlay(overlay) { $0.hidden = true } }
                Button("Reset Position") {
                    workspace.updateOverlay(overlay) { $0.anchor = overlay.defaultPlacement.anchor }
                }
                .disabled(placement.anchor == overlay.defaultPlacement.anchor)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(overlay.title) overlay")
            .accessibilityValue(placement.anchor.title)
            .accessibilityAction(named: "Hide") { workspace.updateOverlay(overlay) { $0.hidden = true } }
            .accessibilityIdentifier("lutty.stage.overlay.\(overlay.rawValue)")
    }
}

/// Controls: Single | Multi, Enhance on the editing tabs, Clean Up, Full Screen, and Multi's pages.
@MainActor
struct PreviewControlsOverlay: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let multi = workspace.multiPreviewEffective
        let arrangement = workspace.layout.arrangement
        let trailing = workspace.layout.placement(for: .controls).anchor.unitPoint.x > 0.75
        VStack(alignment: trailing ? .trailing : .leading, spacing: 6) {
            HStack(spacing: 6) {
                arrangementControl(arrangement)
                if workspace.selection != nil, Workspace.enhanceTabs.contains(workspace.page) {
                    EnhanceControl(workspace: workspace)
                }
                if workspace.selection != nil, !workspace.previewFullscreen, workspace.page != .settings {
                    LuttyIconButton(title: "Clean Up", systemImage: "sparkles",
                                    detail: "Open AI Clean Up for the selected media: edit a photo, a frame or a "
                                        + "clip with a prompt.",
                                    action: workspace.openCleanup)
                }
                if WorkspaceSurface.stagePages.contains(workspace.page.automationName) {
                    PreviewFullscreenButton(workspace: workspace)
                }
            }
            if arrangement == .multi, !multi {
                Text(workspace.multiPreviewSingleReason)
                    .font(.caption)
                    .foregroundStyle(LuttyTheme.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.6), in: Capsule())
                    .accessibilityIdentifier("lutty.stage.multiPreview.note")
            }
            if multi {
                MultiPreviewPaging(workspace: workspace, model: workspace.multiPreview)
            }
        }
    }

    /// Single | Multi, as View ▸ Preview, its CLI `view preview` and `set-arrangement` choose.
    private func arrangementControl(_ arrangement: PreviewArrangement) -> some View {
        HStack(spacing: 2) {
            ForEach(PreviewArrangement.allCases, id: \.self) { choice in
                let selected = arrangement == choice
                Button {
                    workspace.layout.arrangement = choice
                } label: {
                    Image(systemName: choice == .multi ? "square.grid.2x2" : "rectangle")
                        .font(LuttyTheme.bodyFont.weight(.medium))
                        .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                        .frame(width: 30, height: 28)
                        .background { LuttyTheme.optionSurface(selected: selected) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(choice == .multi ? "Multi Preview" : "Single Preview")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .optionTooltip(choice == .multi ? "Multi Preview" : "Single Preview",
                               detail: choice == .multi ? "Show the selected files side by side, with their edits."
                                   : "Show only the current file.")
            }
        }
        .padding(2)
        .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview arrangement")
        .accessibilityIdentifier("lutty.stage.arrangement")
    }
}

/// Multi's page arrows, "Page n of m" and, with a still current, Play Page. Page Up and Page Down also turn pages
/// while the Multi preview has focus (`MultiPreview`).
@MainActor
private struct MultiPreviewPaging: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: MultiPreviewModel

    var body: some View {
        let grid = MultiPreviewLayout(in: .zero, fileCount: workspace.multiPreviewFiles.count,
                                      perPage: workspace.layout.multiPerPage, page: workspace.multiPreviewPage)
        let playsPage = model.pageHasVideo && !workspace.isVideo
        if grid.pageCount > 1 || playsPage {
            HStack(spacing: 8) {
                if playsPage {
                    // With a still current, the tray has no transport; this plays every clip on the page.
                    Button {
                        model.togglePagePlayback()
                    } label: {
                        Image(systemName: model.pagePlaying ? "pause.fill" : "play.fill")
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.borderless)
                    .help(model.pagePlaying ? "Pause every clip on this page" : "Play every clip on this page")
                    .accessibilityLabel(model.pagePlaying ? "Pause Page" : "Play Page")
                }
                if grid.pageCount > 1 {
                    Button {
                        workspace.multiPreviewPage = max(0, grid.page - 1)
                    } label: {
                        Image(systemName: "chevron.left").frame(width: 18, height: 18)
                    }
                    .buttonStyle(.borderless)
                    .disabled(grid.page == 0)
                    .help("Previous page (Page Up)")
                    .accessibilityLabel("Previous Page")
                    Text("Page \(grid.page + 1) of \(grid.pageCount)")
                        .font(LuttyTheme.secondaryFont.monospacedDigit())
                        .accessibilityIdentifier("lutty.stage.multiPreview.page")
                    Button {
                        workspace.multiPreviewPage = min(grid.pageCount - 1, grid.page + 1)
                    } label: {
                        Image(systemName: "chevron.right").frame(width: 18, height: 18)
                    }
                    .buttonStyle(.borderless)
                    .disabled(grid.page >= grid.pageCount - 1)
                    .help("Next page (Page Down)")
                    .accessibilityLabel("Next Page")
                }
            }
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.black.opacity(0.62), in: Capsule())
            .overlay(Capsule().strokeBorder(LuttyTheme.divider))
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
            guard let key = layer.styleKey else { continue }
            names.append(StockLook(rawValue: key)?.title ?? URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent)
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
        Button(layout.inspector ? "Hide Inspector" : "Show Inspector") { workspace.layout.inspector.toggle() }
        Button(layout.lanes ? "Hide Timeline Lanes" : "Show Timeline Lanes") { workspace.layout.lanes.toggle() }
        Picker("Preview", selection: Binding(
            get: { workspace.layout.arrangement }, set: { workspace.layout.arrangement = $0 }
        )) {
            Text("Single").tag(PreviewArrangement.single)
            Text("Multi").tag(PreviewArrangement.multi)
        }
        Menu("Preview Overlays") {
            ForEach(PreviewOverlay.allCases, id: \.self) { overlay in
                Toggle("Show \(overlay.title)", isOn: Binding(
                    get: { !workspace.layout.placement(for: overlay).hidden },
                    set: { shown in workspace.updateOverlay(overlay) { $0.hidden = !shown } }
                ))
            }
            Divider()
            Button("Reset Overlay Positions") {
                for overlay in PreviewOverlay.allCases {
                    workspace.updateOverlay(overlay) { $0.anchor = overlay.defaultPlacement.anchor }
                }
            }
        }
        Button("Reset Layout") { workspace.layout = .defaults }
    }
}

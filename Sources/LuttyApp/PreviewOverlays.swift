import AppKit
import LuttyCore
import SwiftUI

/// The preview's movable chrome (plan 56): the Controls overlay and the Info overlay, each at one of nine anchors
/// inside the canvas (`LayoutPreferences.overlays`).
///
/// Each overlay sits at its anchor, 9 pt in from the canvas edges, and is sized to its content, so it never takes
/// clicks outside its own bounds: the canvas keeps its clicks for play and pause, text editing and the crop. A grip
/// at the overlay's edge moves it: dragging snaps to the anchor nearest the pointer on release
/// (`OverlayAnchor.nearest(to:in:)`), and a click opens its menu (Lock, Hide, Reset Position). Hidden overlays come
/// back from Settings › UI › Layout and View › Preview Overlays.
///
/// Text overlays and crop handles are edits, not these. While a crop is edited both overlays hide, so they never
/// cover the crop's handles. A layout preference, so moving one is not undoable and Automation does not record it.
struct PreviewOverlays: ViewModifier {
    @ObservedObject var workspace: Workspace
    @Environment(\.luttyCaptureSession) private var captureSession
    @StateObject private var canvas = CanvasSize()

    static let inset: CGFloat = 9
    fileprivate static let space = "lutty.previewOverlays"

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
            .background {
                GeometryReader { geometry in
                    Color.clear
                        .onAppear { canvas.size = geometry.size }
                        .onChange(of: geometry.size) { _, size in canvas.size = size }
                }
                .accessibilityHidden(true)
            }
            .overlay(alignment: first?.alignment ?? .center) {
                if let first { stack(at: first, overlays: shown) }
            }
            .overlay(alignment: second?.alignment ?? .center) {
                if let second { stack(at: second, overlays: shown) }
            }
            .coordinateSpace(name: Self.space)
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
                PreviewOverlayFrame(overlay: overlay, workspace: workspace, canvas: canvas,
                                    showsGrip: !captureSession) {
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

/// The canvas size the grips snap against. The app keeps view state in observable objects (it builds without the
/// SwiftUI macro plugin), so this and `OverlayDrag` stand in for `@State`. Not published: nothing draws from it, and
/// each drag reads the size when it ends, so a resize between drags is never stale.
@MainActor private final class CanvasSize: ObservableObject {
    var size = CGSize.zero
}

@MainActor private final class OverlayDrag: ObservableObject {
    @Published var offset = CGSize.zero
    @Published var active = false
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
        case .controls: "Clean Up, Full Screen, Single or Multi, Multi pages and Show Media."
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

/// One overlay with its grip. The grip sits on the side nearest the canvas edge the overlay is anchored to.
private struct PreviewOverlayFrame<Content: View>: View {
    let overlay: PreviewOverlay
    @ObservedObject var workspace: Workspace
    /// Read when a drag ends, for the canvas's size at that moment.
    let canvas: CanvasSize
    /// Captures leave the grip out, so they show the overlay as before it could move.
    let showsGrip: Bool
    @ViewBuilder let content: () -> Content
    @StateObject private var drag = OverlayDrag()

    var body: some View {
        let placement = workspace.layout.placement(for: overlay)
        let gripLeads = placement.anchor.unitPoint.x < 0.25
        HStack(spacing: 4) {
            if showsGrip && gripLeads { grip(placement) }
            content()
            if showsGrip && !gripLeads { grip(placement) }
        }
        .offset(drag.offset)
        .opacity(drag.active ? 0.8 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(overlay.title) overlay")
        .accessibilityIdentifier("lutty.stage.overlay.\(overlay.rawValue)")
    }

    private func grip(_ placement: PreviewOverlayPlacement) -> some View {
        Image(systemName: placement.locked ? "lock.fill" : "line.3.horizontal")
            .font(.system(size: placement.locked ? 9 : 11, weight: .semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .frame(width: 16, height: 26)
            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(PreviewOverlays.space))
                .onChanged { value in
                    guard !placement.locked else { return }
                    let moved = hypot(value.translation.width, value.translation.height)
                    if drag.active || moved > 3 {
                        drag.active = true
                        drag.offset = value.translation
                    }
                }
                .onEnded { value in
                    if drag.active {
                        let anchor = OverlayAnchor.nearest(to: value.location, in: canvas.size)
                        drag.active = false
                        drag.offset = .zero
                        workspace.updateOverlay(overlay) { $0.anchor = anchor }
                    } else if hypot(value.translation.width, value.translation.height) <= 3 {
                        showMenu(placement)
                    }
                })
            .contextMenu { menuItems(placement) }
            .optionTooltip("Move \(overlay.title)",
                           detail: placement.locked ? "Locked in place. Click for Unlock, Hide and Reset Position."
                               : "Drag to a corner, an edge or the center. Click for Lock, Hide and Reset Position.")
            .accessibilityLabel("Move \(overlay.title) overlay")
            .accessibilityValue(placement.locked ? "Locked, \(placement.anchor.title)" : placement.anchor.title)
            .accessibilityAction(named: placement.locked ? "Unlock" : "Lock") { toggleLock() }
            .accessibilityAction(named: "Hide") { hide() }
            .accessibilityAction(named: "Reset Position") { reset() }
            .accessibilityIdentifier("lutty.stage.overlay.\(overlay.rawValue).grip")
    }

    @ViewBuilder
    private func menuItems(_ placement: PreviewOverlayPlacement) -> some View {
        Button(placement.locked ? "Unlock Position" : "Lock Position", action: toggleLock)
        Button("Hide \(overlay.title)", action: hide)
        Button("Reset Position", action: reset)
            .disabled(placement.anchor == overlay.defaultPlacement.anchor)
    }

    private func toggleLock() { workspace.updateOverlay(overlay) { $0.locked.toggle() } }
    private func hide() { workspace.updateOverlay(overlay) { $0.hidden = true } }
    private func reset() { workspace.updateOverlay(overlay) { $0.anchor = overlay.defaultPlacement.anchor } }

    /// The grip's click menu, at the pointer.
    private func showMenu(_ placement: PreviewOverlayPlacement) {
        let menu = NSMenu(title: overlay.title)
        menu.autoenablesItems = false
        func add(_ title: String, enabled: Bool = true, _ perform: @escaping () -> Void) {
            let handler = OverlayMenuHandler(perform)
            let item = NSMenuItem(title: title, action: #selector(OverlayMenuHandler.run), keyEquivalent: "")
            item.target = handler
            item.representedObject = handler
            item.isEnabled = enabled
            menu.addItem(item)
        }
        add(placement.locked ? "Unlock Position" : "Lock Position", toggleLock)
        add("Hide \(overlay.title)", hide)
        add("Reset Position", enabled: placement.anchor != overlay.defaultPlacement.anchor, reset)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

@MainActor private final class OverlayMenuHandler: NSObject {
    let perform: () -> Void
    init(_ perform: @escaping () -> Void) { self.perform = perform }
    @objc func run() { perform() }
}

/// Controls: Single | Multi, Clean Up, Full Screen, Show Media when the selector is hidden, and Multi's pages.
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
                if workspace.layout.selector == .hidden, workspace.showsTraySelector {
                    LuttyIconButton(title: "Show Media", systemImage: MediaSelector.symbol(.strip),
                                    detail: "Show the media selector in the tray. Applies on every tab.",
                                    shortcut: .toggleMediaSelector) {
                        workspace.layout.selector = .strip
                    }
                    .accessibilityIdentifier("lutty.stage.showMedia")
                }
                if workspace.selection != nil, !workspace.previewFullscreen, workspace.page != .settings {
                    LuttyIconButton(title: "Clean Up", systemImage: "wand.and.stars",
                                    detail: "Open AI cleanup for the selected media.",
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

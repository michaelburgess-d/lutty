import AppKit
import LuttyCore
import SwiftUI

// MARK: - Transient Teaching Pulse & Canvas Playback Glyph Notifiers (UX-029, UX-030)

/// Triggers a single non-intrusive teaching pulse on the **Compare** control whenever Enhance, Auto Adjust,
/// or a style change alters the current file (`UX-028`, `UX-029`). Pure view chrome.
@MainActor
final class ComparePulseNotifier: ObservableObject {
    static let shared = ComparePulseNotifier()
    @Published private(set) var pulseToken: Int = 0

    func pulse() {
        pulseToken &+= 1
    }
}

/// Triggers the brief centred play/pause glyph (< 1 s) when single-clicking empty canvas toggles video
/// playback (`UX-030`, `UXP-12`). Pure SwiftUI overlay — never renders into exports or Save Frame.
@MainActor
final class CanvasPlaybackGlyphNotifier: ObservableObject {
    static let shared = CanvasPlaybackGlyphNotifier()
    @Published private(set) var playing: Bool? = nil
    private var hideTask: Task<Void, Never>?

    func flash(playing isPlaying: Bool) {
        hideTask?.cancel()
        playing = isPlaying
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            self?.playing = nil
        }
    }
}

// MARK: - Preview Overlays Modifier (UX-029, UX-030, UX-031)

/// The preview's chrome (plan 56, plan 66).
///
/// **Controls** sit in a row directly below the preview, grouped left-to-right by consequence:
/// Playback | Preview (view-only) | Act on file (`UX-025`, `UX-026`).
///
/// **Info** is the user-positioned overlay (`hidden: true` by default; always-on identity lives in InfoTray).
///
/// **Mode bar & passive stage labels** (`CanvasModeBar`, `UX-005`, `UX-029`, `UX-031`) sit top-centre:
/// active pointer-owning mode > Compare (`Original` / `Before Styles`) > Full Screen identity/hint >
/// Export preview (`Export preview · <Preset> · W × H · padded`) > Multi (`Multi · N files`).
///
/// None of these overlays ever render into Save Frame or Export.
struct PreviewOverlays: ViewModifier {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var depthSession: DepthSession
    @ObservedObject private var smartMaskSession: SmartMaskSession
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var fullscreenHint = FullscreenHintState()
    @ObservedObject private var playbackGlyph = CanvasPlaybackGlyphNotifier.shared
    @ObservedObject private var titleTyping = TextCanvasTyping.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let inset: CGFloat = 9

    init(workspace: Workspace) {
        self.workspace = workspace
        _depthSession = ObservedObject(wrappedValue: workspace.depthSession)
        _smartMaskSession = ObservedObject(wrappedValue: workspace.smartMaskSession)
    }

    /// Tracks both the `"Full Screen Preview — Esc to return"` hint (`UX-019`) and the ~2 s transient
    /// `"filename · style"` identity pill shown when switching files in Full Screen (`UX-031`).
    @MainActor
    private final class FullscreenHintState: ObservableObject {
        @Published var visible = false
        @Published var fileIdentity: String? = nil
        private var hideTask: Task<Void, Never>?
        private var identityTask: Task<Void, Never>?
        private var mouseMonitor: Any?
        private var lastSchedule: ContinuousClock.Instant?

        func setFullscreen(_ active: Bool, identity: String?) {
            if active {
                flash(forceReschedule: true)
                if let identity { flashFileIdentity(identity) }
                installMouseMonitor()
            } else {
                tearDown()
            }
        }

        func flashFileIdentity(_ identity: String) {
            identityTask?.cancel()
            fileIdentity = identity
            identityTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(2000))
                guard !Task.isCancelled else { return }
                self?.fileIdentity = nil
            }
        }

        func flash(forceReschedule: Bool = false) {
            let now = ContinuousClock.now
            if visible, !forceReschedule, let last = lastSchedule, last.duration(to: now) < .milliseconds(250) {
                return
            }
            lastSchedule = now
            if !visible { visible = true }
            hideTask?.cancel()
            hideTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(2500))
                guard !Task.isCancelled else { return }
                self?.visible = false
            }
        }

        private func installMouseMonitor() {
            guard mouseMonitor == nil else { return }
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
                Task { @MainActor [weak self] in
                    self?.flash()
                }
                return event
            }
        }

        func tearDown() {
            hideTask?.cancel()
            hideTask = nil
            identityTask?.cancel()
            identityTask = nil
            lastSchedule = nil
            if let mouseMonitor {
                NSEvent.removeMonitor(mouseMonitor)
                self.mouseMonitor = nil
            }
            if visible { visible = false }
            if fileIdentity != nil { fileIdentity = nil }
        }
    }

    func body(content: Content) -> some View {
        let shown = PreviewOverlay.allCases.filter(isVisible)
        var anchors: [OverlayAnchor] = []
        for overlay in shown where !anchors.contains(workspace.layout.placement(for: overlay).anchor) {
            anchors.append(workspace.layout.placement(for: overlay).anchor)
        }
        let first = anchors.first
        let effectiveModeBar = resolvedStagePill()

        return content
            .overlay { CullOverlayView(workspace: workspace) }
            .overlay(alignment: .top) {
                CanvasModeBar(model: effectiveModeBar)
                    .padding(.top, Self.inset)
                    .devLabel("CanvasModeBar")
            }
            .overlay {
                if let playing = playbackGlyph.playing {
                    Image(systemName: playing ? "play.fill" : "pause.fill")
                        .font(LuttyTheme.titleFont)
                        .foregroundStyle(.white)
                        .frame(width: 54, height: 54)
                        .background(.black.opacity(0.62), in: Circle())
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: playbackGlyph.playing)
            .overlay(alignment: first?.alignment ?? .center) {
                if let first { stack(at: first, overlays: shown) }
            }
            .overlay(alignment: .bottomTrailing) {
                if workspace.isVideo, workspace.selection != nil, !workspace.cropEditing {
                    ViewerFrameFXPreviewPill(workspace: workspace)
                        .padding(Self.inset)
                }
            }
            .onAppear {
                fullscreenHint.setFullscreen(workspace.previewFullscreen, identity: workspace.fullscreenIdentityPillText)
            }
            .onChange(of: workspace.previewFullscreen) { _, active in
                fullscreenHint.setFullscreen(active, identity: workspace.fullscreenIdentityPillText)
            }
            .onChange(of: workspace.selection) { _, _ in
                if workspace.previewFullscreen, let identity = workspace.fullscreenIdentityPillText {
                    fullscreenHint.flashFileIdentity(identity)
                }
            }
            .onDisappear { fullscreenHint.tearDown() }
    }

    /// Resolves the single top-centre stage pill (`UXP-4`, `UX-029`, `UX-031`):
    /// Active tool mode > Compare (`Original` / `Before Styles`) > Full Screen identity/hint >
    /// Export preview (`Export preview · <Preset> · W × H · padded`) > Multi (`Multi · N files`).
    private func resolvedStagePill() -> CanvasModeBarModel? {
        let _ = (
            titleTyping.isActive,
            depthSession.isPickingFocus,
            depthSession.hoverSampledDepth,
            depthSession.depthMaskPickLayerID,
            depthSession.cinematicFocus.isPickingSubject,
            smartMaskSession.clickMaskEditing,
            smartMaskSession.overlay
        )
        let activeModeBar = workspace.canvasModeBarModel
        if let activeModeBar, !activeModeBar.isPassive {
            return activeModeBar
        }
        if let compare = workspace.compareMode {
            let label = switch compare {
            case "creative": "Before Styles"
            case "originalEdit": "Original’s Edit"
            default: "Original"
            }
            return .passive(label, systemImage: "rectangle.lefthalf.filled")
        }
        if workspace.previewFullscreen {
            if let identity = fullscreenHint.fileIdentity {
                if fullscreenHint.visible {
                    return .passive("\(identity) · Full Screen Preview — Esc to return")
                }
                return .passive(identity)
            }
            if fullscreenHint.visible {
                return .passive("Full Screen Preview — Esc to return", systemImage: "arrow.up.left.and.arrow.down.right")
            }
        }
        if workspace.multiPreviewEffective {
            let count = workspace.multiPreviewFiles.count
            return .passive("Multi · \(count) file\(count == 1 ? "" : "s")", systemImage: "square.grid.2x2")
        }
        if workspace.page == .export,
           let label = workspace.exportPreviewStageLabel {
            return .passive(label, systemImage: Page.export.icon)
        }
        return activeModeBar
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

// MARK: - Workspace Preview Helpers (Mode Lock, Zoom, Identity)

@MainActor
extension Workspace {
    /// Mode lock predicate for transport group (3) file-acting controls (`UX-025`, `UXP-4`).
    /// Returns the active pointer-owning mode's plain-English reason while editing a crop, retouch, or brush mask.
    var activeCanvasModeLockReason: String? {
        if cropEditing {
            return "Finish the crop first — Apply or Esc"
        }
        if isEditingTextOnCanvas && page != .text {
            return "Finish editing text first — Done or Esc"
        }
        if retouchEditing && page == .touchUp && selection != nil {
            return "Finish retouching first — Done or Esc"
        }
        if brushEditing {
            return "Finish painting first — Done or Esc"
        }
        return nil
    }

    /// Converts the viewer's zoom factor to a percentage of actual pixels, and back.
    var viewerZoomScale: ViewerZoomScale? {
        guard sourceSize.width > 0, sourceSize.height > 0 else { return nil }
        let shown: CGSize
        if cropEditing {
            shown = activeFraming.canvas.size
        } else {
            let crop = ignoringSliderTicks { grade }.normalizedCrop(for: sourceSize)
            shown = CGSize(width: crop.width * sourceSize.width, height: crop.height * sourceSize.height)
        }
        return ViewerZoomScale(
            picturePixels: shown,
            viewportPixels: viewportSize,
            backingScale: viewportStore.backingScale,
            rule: previewFullscreen
                ? .fullScreen : ViewerFitRule(opening: LuttySettings.shared.choice(MediaOpeningZoom.self))
        )
    }

    /// Fits the picture in the viewer, enlarging a small one as far as the person's `MediaOpeningZoom` allows.
    func fit() {
        viewportStore.zoomMode = .fit
        zoom = viewerZoomScale?.fitZoom ?? 1
        pan = .zero
        requestViewerRedraw()
    }

    /// Shows actual pixels around `point`, from 0 to 1 from the lower-left corner of the whole photo before any crop.
    func lookClosely(at point: CGPoint) {
        guard let scale = viewerZoomScale, let percent = scale.toggledPercent(from: .fit) else { return }
        let onCanvas = currentFraming.normalizedPoint(forSource: point)
        let crop = ignoringSliderTicks { grade }.normalizedCrop(for: sourceSize)
        guard crop.width > 0, crop.height > 0, onCanvas.x.isFinite, onCanvas.y.isFinite else { return }
        let shown = CGPoint(x: min(1, max(0, (onCanvas.x - crop.minX) / crop.width)),
                            y: min(1, max(0, (onCanvas.y - crop.minY) / crop.height)))
        viewportStore.zoomMode = .custom
        zoom = scale.zoom(forPercent: percent)
        pan = scale.pan(centring: shown, zoom: zoom)
        requestViewerRedraw()
    }

    /// Keeps Fit and Actual Size true while the picture or viewer size changes.
    func syncViewerZoomIfNeeded() {
        let target: Double
        switch viewportStore.zoomMode {
        case .fit: target = viewerZoomScale?.fitZoom ?? 1
        case .actualPixels:
            guard let scale = viewerZoomScale else { return }
            target = scale.actualZoom
        case .custom: return
        }
        guard abs(zoom - target) > 0.0005 else { return }
        zoom = target
        pan = viewerZoomScale?.clampedPan(pan, zoom: target) ?? .zero
        requestViewerRedraw()
    }

    /// Shows `percent` of actual pixels, holding the picture still under `pointer` or at the viewer's centre.
    func setViewerZoom(percent: Double, at pointer: CGPoint? = nil) {
        guard let scale = viewerZoomScale else { return }
        setViewerZoom(scale.zoom(forPercent: percent), mode: abs(percent - 100) < 0.01 ? .actualPixels : .custom,
                      at: pointer)
    }

    /// Pinch and ⌘-scroll, on every tab and in Retouch: changes the zoom around the pointer.
    /// - Parameter pointer: In viewer points from the lower-left corner.
    func magnifyViewer(by factor: Double, at pointer: CGPoint?) {
        guard factor.isFinite, factor > 0, let scale = viewerZoomScale else { return }
        setViewerZoom(scale.clamped(zoom * factor), mode: .custom, at: pointer)
    }

    /// Z and a double-click: Fit to actual pixels, and back.
    func toggleViewerZoom(at pointer: CGPoint? = nil) {
        guard let percent = viewerZoomScale?.toggledPercent(from: viewportStore.zoomMode) else {
            fit()
            return
        }
        setViewerZoom(percent: percent, at: pointer)
    }

    /// Moves a zoomed picture by `delta` points, right and down positive, stopping at its edges.
    func panViewer(by delta: CGSize) {
        guard zoom > 1 else { return }
        let moved = CGSize(width: pan.width + delta.width, height: pan.height - delta.height)
        pan = viewerZoomScale?.clampedPan(moved, zoom: zoom) ?? moved
        requestViewerRedraw()
    }

    private func setViewerZoom(_ next: Double, mode: ViewerZoomMode, at pointer: CGPoint?) {
        guard let scale = viewerZoomScale else { return }
        let centre = CGPoint(x: viewportSize.width / scale.backingScale / 2,
                             y: viewportSize.height / scale.backingScale / 2)
        let nextPan = scale.pan(pan, from: zoom, to: next, keeping: pointer ?? centre, anchor: pictureAnchor)
        viewportStore.zoomMode = mode
        zoom = next
        pan = nextPan
        requestViewerRedraw()
    }

    /// "Fit · 200%" or "100%". The percentage is always of actual pixels.
    var viewerZoomReadout: String {
        viewerZoomScale?.readout(zoom: zoom, mode: viewportStore.zoomMode) ?? "Fit"
    }

    var viewerZoomAccessibilityValue: String {
        guard let scale = viewerZoomScale else { return "Fit" }
        let percent = "\(max(1, Int(scale.percent(atZoom: zoom).rounded())))% of actual pixels"
        return viewportStore.zoomMode == .fit ? "Fit, \(percent)" : percent
    }

    /// Whether the viewer shows `percent` of actual pixels, for the zoom menus' checkmarks.
    func viewerShowsZoom(percent: Double) -> Bool {
        guard viewportStore.zoomMode != .fit, let scale = viewerZoomScale else { return false }
        return abs(scale.percent(atZoom: zoom) - percent) < percent * 0.01
    }

    /// Compact style summary for Full Screen identity pill and still leading row (`UX-031`).
    var previewIdentityStyleText: String? {
        var names: [String] = []
        if let look = grade.look { names.append(look.title) }
        for layer in grade.styleLayers.reversed() where layer.enabled {
            if let key = layer.styleKey {
                names.append(StockLook(rawValue: key)?.title ?? URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent)
            } else if layer.hasEffectiveAdjustments {
                names.append(layer.name)
            }
        }
        guard let first = names.first else { return nil }
        return names.count > 1 ? "\(first) +\(names.count - 1)" : first
    }

    /// `"filename · style"` transient Full Screen identity pill (`UX-031`).
    var fullscreenIdentityPillText: String? {
        guard let file = selection else { return nil }
        if let style = previewIdentityStyleText {
            return "\(file.itemName) · \(style)"
        }
        return file.itemName
    }
}

// MARK: - Overlay Anchor & Info Overlay

extension OverlayAnchor {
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
        case .center: "Centre"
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

private struct PreviewOverlayFrame<Content: View>: View {
    let overlay: PreviewOverlay
    @ObservedObject var workspace: Workspace
    @ViewBuilder let content: () -> Content

    var body: some View {
        let placement = workspace.layout.placement(for: overlay)
        content()
            .luttyContextMenu {
                let currentPlacement = workspace.layout.placement(for: overlay)
                let menu = LuttyNativeMenu.menu(title: overlay.title)
                LuttyNativeMenu.addSubmenu(to: menu, title: "Move \(overlay.title) To") { submenu in
                    for anchor in OverlayAnchor.allCases {
                        LuttyNativeMenu.addItem(
                            to: submenu,
                            title: anchor.title,
                            checked: anchor == currentPlacement.anchor
                        ) {
                            workspace.moveOverlay(overlay, to: anchor)
                        }
                    }
                }
                LuttyNativeMenu.addItem(to: menu, title: "Hide \(overlay.title)") {
                    workspace.setOverlayHidden(true, for: overlay)
                }
                LuttyNativeMenu.addItem(
                    to: menu,
                    title: "Reset Position",
                    enabled: currentPlacement.anchor != overlay.defaultPlacement.anchor
                ) {
                    workspace.resetOverlayPosition(overlay)
                }
                return menu
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(overlay.title) overlay")
            .accessibilityValue(placement.anchor.title)
            .accessibilityAction(named: "Hide") { workspace.setOverlayHidden(true, for: overlay) }
            .accessibilityIdentifier("lutty.stage.overlay.\(overlay.rawValue)")
    }
}

// MARK: - View-Only Preview Controls (UX-025, UX-026, UX-029, UX-030, UX-032)

/// View-only preview controls below the preview canvas:
/// `Compare`, `Viewer Zoom` (`100%` / `Fit`), and `Exit Full Screen` while full-screen preview is active.
///
/// File-acting controls (`Enhance`, `Revert`, `Frame`), view arrangement (`Single | Multi`, `MultiPreviewPaging`),
/// `Guides`, and display chrome (`Expand Preview`, `Full Screen Preview`, `Show Viewer On…`) live in the global
/// `StagePreviewTopStrip` above the preview so the bottom bar stays clean and uncluttered.
@MainActor
struct PreviewControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    /// Retained for call-site compatibility.
    var compact = false
    /// Retained for call-site compatibility; secondary file actions now live in `StagePreviewTopStrip`.
    var foldSecondaryActions = false
    /// Narrow-column tier (`< ~520 pt` column): folds view-only Preview controls into `Preview ▾` so the
    /// scrubber keeps `>= TimelineControl.comfortableWidth` (`120 pt`) with zero clipping.
    var foldPreviewChrome = false
    /// Retained for call-site compatibility; Multi paging now lives in `StagePreviewTopStrip`.
    var showsPaging = true
    /// Retained for call-site compatibility; video file actions now live in `StagePreviewTopStrip`.
    var showsVideoFileActions = false

    var body: some View {
        let isStagePage = WorkspaceSurface.stagePages.contains(workspace.page.automationName)

        HStack(spacing: 4) {
            if !foldPreviewChrome {
                HStack(spacing: 2) {
                    CompareControl(workspace: workspace)
                    if workspace.selection != nil, !workspace.multiPreviewEffective {
                        ViewerZoomControl(workspace: workspace)
                    }
                    if workspace.previewFullscreen, isStagePage {
                        exitFullscreenButton
                            .padding(.leading, 4)
                    }
                }
            } else {
                if workspace.previewFullscreen, isStagePage {
                    exitFullscreenButton
                }
                foldedPreviewMenu
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview controls")
        .accessibilityIdentifier("lutty.stage.controls")
    }

    private var foldedPreviewMenu: some View {
        let compareDisabled = workspace.cropEditing || workspace.selection == nil
        let originalTitle = CompareKeys.title("Original", .compareNormalized, in: settings.shortcuts)
        let beforeTitle = CompareKeys.title("Before Styles", .compareCreative, in: settings.shortcuts)
        return Menu {
            Menu {
                Button {
                    workspace.compareMode = workspace.compareMode == "normalized" ? nil : "normalized"
                } label: {
                    if workspace.compareMode == "normalized" {
                        Label(originalTitle, systemImage: "checkmark")
                    } else {
                        Text(originalTitle)
                    }
                }
                .disabled(compareDisabled)
                Button {
                    workspace.compareMode = workspace.compareMode == "creative" ? nil : "creative"
                } label: {
                    if workspace.compareMode == "creative" {
                        Label(beforeTitle, systemImage: "checkmark")
                    } else {
                        Text(beforeTitle)
                    }
                }
                .disabled(compareDisabled)
                if workspace.canCompareWithOriginalEdit {
                    Button {
                        workspace.compareMode = workspace.compareMode == "originalEdit" ? nil : "originalEdit"
                    } label: {
                        if workspace.compareMode == "originalEdit" {
                            Label("Original’s Edit", systemImage: "checkmark")
                        } else {
                            Text("Original’s Edit")
                        }
                    }
                    .disabled(compareDisabled)
                }
                if workspace.compareMode != nil {
                    Divider()
                    Button("Return to Edited") {
                        workspace.compareMode = nil
                    }
                }
            } label: {
                Label("Compare", systemImage: workspace.compareMode != nil ? "rectangle.lefthalf.filled" : "rectangle.split.2x1")
            }
            Menu("Preview Arrangement") {
                ForEach(PreviewArrangement.allCases, id: \.self) { choice in
                    Button {
                        workspace.setPreviewArrangement(choice)
                    } label: {
                        let label = choice == .multi ? "Multi Preview" : "Single Preview"
                        if workspace.layout.arrangement == choice {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
                        }
                    }
                }
                if workspace.multiPreviewEffective {
                    Divider()
                    Button {
                        workspace.setMultiStyle(.compare)
                    } label: {
                        if workspace.layout.multiStyle == .compare {
                            Label("Side by Side", systemImage: "checkmark")
                        } else {
                            Text("Side by Side")
                        }
                    }
                    Button {
                        workspace.setMultiStyle(.profileGrid)
                    } label: {
                        if workspace.layout.multiStyle == .profileGrid {
                            Label("Profile Grid", systemImage: "checkmark")
                        } else {
                            Text("Profile Grid")
                        }
                    }
                }
            }
            Menu("Guides") {
                ForEach(SafeZoneGuide.allCases) { guide in
                    Button {
                        workspace.setSafeZoneGuide(guide)
                    } label: {
                        if workspace.layout.safeZoneGuide == guide {
                            Label(guide.title, systemImage: "checkmark")
                        } else {
                            Text(guide.title)
                        }
                    }
                }
                // Only the Reel guide draws the grid crop, so the choice appears with it.
                if workspace.layout.safeZoneGuide
                    .resolved(forExportPreset: workspace.activeExportBaseTarget.rawValue) == .instagramReel {
                    Divider()
                    Button {
                        workspace.setShowReelGridCrop(!workspace.layout.showReelGridCrop)
                    } label: {
                        if workspace.layout.showReelGridCrop {
                            Label("Show 3:4 Grid Crop on Reel", systemImage: "checkmark")
                        } else {
                            Text("Show 3:4 Grid Crop on Reel")
                        }
                    }
                }
                Divider()
                Button("Profile Grid Preview", systemImage: "square.grid.3x3") {
                    workspace.openProfileGridPreview()
                }
            }
            if workspace.selection != nil, !workspace.multiPreviewEffective {
                Menu("Viewer Zoom (\(workspace.viewerZoomReadout))") {
                    ViewerZoomChoices(workspace: workspace)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("Preview")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 7)
            .frame(height: TrayIconButton.rowSize.height)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Preview Controls")
        .optionTooltip(
            "Preview Controls",
            detail: "Compare, Single/Multi arrangement, Guides, and Viewer Zoom."
        )
    }

    /// Mounted only while `workspace.previewFullscreen` is active (since `StagePreviewTopStrip` hides in full screen).
    private var exitFullscreenButton: some View {
        Button(action: workspace.togglePreviewFullscreen) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .accessibilityHidden(true)
                Text("Exit Full Screen")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 9)
            .frame(minHeight: 24)
            .background {
                LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.fieldCornerRadius)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .optionTooltip(
            "Exit Full Screen",
            detail: "Show the Media Tray, Inspector and rail again. Esc returns.",
            action: .fullScreenPreview
        )
        .accessibilityLabel("Exit Full Screen")
        .accessibilityIdentifier("lutty.stage.fullscreen")
    }
}

// MARK: - Top Strip Arrangement & Guides Controls (`Plan 131`)

/// Single | Multi view arrangement toggle hosted in `StagePreviewTopStrip` next to `Expand Preview` (`UX-025`, `UX-032`, Plan 131).
@MainActor
struct StageArrangementControl: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let arrangement = workspace.layout.arrangement
        let fallback = arrangement == .multi && !workspace.multiPreviewEffective
        let reason = workspace.multiPreviewSingleReason
        let multiDetail = (fallback ? reason + (reason.hasSuffix(".") ? " " : ". ") : "")
            + "Show the selected files side by side, with their edits."
        HStack(spacing: 0) {
            ForEach(PreviewArrangement.allCases, id: \.self) { choice in
                let selected = arrangement == choice
                let multi = choice == .multi
                let waiting = multi && fallback
                PreviewTopStripButton(
                    systemImage: multi ? "square.grid.2x2" : "rectangle",
                    isSelected: selected,
                    accessibilityLabel: multi ? "Multi Preview" : "Single Preview"
                ) {
                    workspace.setPreviewArrangement(choice)
                }
                .opacity(waiting ? 0.6 : 1)
                .accessibilityValue(waiting ? reason : "")
                .optionTooltip(
                    multi ? "Multi Preview" : "Single Preview",
                    detail: multi ? multiDetail : "Show only the current file."
                )
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview arrangement")
        .accessibilityIdentifier("lutty.stage.arrangement")
    }
}

// MARK: - Stage HUD Guides Popover (`Plan 117 §2.3`, `Plan 131`)

/// Flat borderless `Guides` HUD button & popover hosted in `StagePreviewTopStrip` next to `Expand Preview`,
/// providing one-click access to `Safe-Zone Guide`, `Show 3:4 Grid Crop on Reel`, and `Profile Grid Preview`.
@MainActor
struct StageGuidesHUDControl: View {
    @ObservedObject var workspace: Workspace
    var compact: Bool = false
    @StateObject private var presentation = BoolBox(false)
    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        let guideActive = workspace.layout.safeZoneGuide != .off
        let profileGridActive = workspace.layout.arrangement == .multi && workspace.layout.multiStyle == .profileGrid
        let highlighted = guideActive || profileGridActive

        Button {
            presentation.value.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "viewfinder")
                    .font(LuttyTheme.iconSmallFont.weight(highlighted ? .medium : .regular))
                    .accessibilityHidden(true)
                if !compact {
                    Text("Guides")
                        .font(LuttyTheme.secondaryFont.weight(highlighted ? .semibold : .medium))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(highlighted ? LuttyTheme.accent : (hover.isHovered ? LuttyTheme.primary : LuttyTheme.primary.opacity(0.88)))
            .padding(.horizontal, compact ? 6 : 9)
            .frame(minWidth: 26, minHeight: 26)
            .background {
                if highlighted {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(LuttyTheme.accent.opacity(0.16))
                } else if hover.isHovered {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(LuttyTheme.elevated)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
        .onHover { hover.isHovered = $0 }
        .popover(isPresented: $presentation.value, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                Text("Stage Guides")
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                ExportSafeZoneGuideControls(workspace: workspace)
                LuttyDivider()
                LuttyIconButton(
                    title: "Profile Grid Preview",
                    systemImage: "square.grid.3x3",
                    detail: "Open the 3-column Instagram Profile Grid preview on the stage.",
                    shortcut: .toggleProfileGrid,
                    prominent: profileGridActive,
                    showsTitle: true
                ) {
                    presentation.value = false
                    workspace.openProfileGridPreview()
                }
                .accessibilityIdentifier("lutty.stage.guides.profileGrid")
            }
            .padding(12)
            .frame(width: 270)
        }
        .accessibilityLabel("Guides")
        .accessibilityValue(guideActive ? workspace.layout.safeZoneGuide.title : "Off")
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .accessibilityIdentifier("lutty.stage.guides")
        .optionTooltip(
            "Stage Guides",
            detail: "Toggle Instagram Safe-Zone Guides, 3:4 Reel grid crop, or jump to Profile Grid Preview."
        )
    }
}

// MARK: - Hold-to-Compare Control (UX-029)

/// Visible press-and-hold **Compare** button at the leading end of the Preview group (`UX-029`, `O-17`).
/// Mouse/trackpad hold shows Original (`⇧`-hold shows Before Styles); keyboard / VoiceOver activation latches.
@MainActor
private struct CompareControl: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var pulseNotifier = ComparePulseNotifier.shared
    @ObservedObject private var settings = LuttySettings.shared
    @FocusState private var focused: Bool
    @StateObject private var holdState = HoldState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @MainActor
    private final class HoldState: ObservableObject {
        @Published var holding = false
        @Published var latched = false
        @Published var pulsing = false
        private var pulseTask: Task<Void, Never>?

        func triggerPulse() {
            pulseTask?.cancel()
            pulsing = true
            pulseTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                self?.pulsing = false
            }
        }

        func tearDown() {
            pulseTask?.cancel()
            pulseTask = nil
        }
    }

    var body: some View {
        let disabledReason: String? = if workspace.cropEditing {
            "Finish the crop first — Apply or Esc"
        } else if workspace.selection == nil {
            "Select a photo or video to compare."
        } else {
            nil
        }
        let active = workspace.compareMode != nil
        let highlighted = active || holdState.pulsing
        let accessibilityValue = switch workspace.compareMode {
        case "creative": "Showing before styles"
        case "originalEdit": "Showing original’s edit"
        case .some: "Showing original"
        case nil: "Showing edited"
        }
        let tooltipDetail = disabledReason ?? (workspace.canCompareWithOriginalEdit
            ? "Hold to see the original, hold ⇧ for before styles, or right-click to compare with the original’s edit."
            : "Hold to see the original, or hold ⇧ and press to see it before styles only.")

        CompareControlLabel(active: active, highlighted: highlighted)
            .opacity(disabledReason != nil ? LuttyTheme.disabledOpacity : 1)
            .focusable(disabledReason == nil)
            .focused($focused)
            .luttyOwnsKeys([.space, .returnKey], focused: focused)
            .onKeyPress(keys: [.return, .space]) { press in
                guard disabledReason == nil else { return .ignored }
                let mode = press.modifiers.contains(.shift) ? "creative" : "normalized"
                toggleLatch(mode: mode)
                return .handled
            }
            .onKeyPress(.escape) {
                guard workspace.compareMode != nil || holdState.latched else { return .ignored }
                holdState.holding = false
                holdState.latched = false
                workspace.compareMode = nil
                announce("Showing edited")
                return .handled
            }
            .gesture(holdGesture(disabledReason: disabledReason))
            .luttyContextMenu { makeCompareMenu(disabledReason: disabledReason) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Compare")
            .accessibilityValue(accessibilityValue)
            .accessibilityAddTraits(active ? [.isButton, .isSelected] : [.isButton])
            .accessibilityAction {
                guard disabledReason == nil else { return }
                let shift = NSEvent.modifierFlags.contains(.shift)
                toggleLatch(mode: shift ? "creative" : "normalized")
            }
            .accessibilityIdentifier("lutty.stage.compare")
            .optionTooltip("Compare", detail: tooltipDetail, action: .compareNormalized, also: .compareCreative)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: holdState.pulsing)
            .onChange(of: pulseNotifier.pulseToken) { _, _ in
                guard disabledReason == nil else { return }
                holdState.triggerPulse()
            }
            .onChange(of: workspace.cropEditing) { _, cropping in
                if cropping, workspace.compareMode != nil {
                    holdState.holding = false
                    holdState.latched = false
                    workspace.compareMode = nil
                }
            }
            .onDisappear { holdState.tearDown() }
    }

    private func holdGesture(disabledReason: String?) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard disabledReason == nil else { return }
                if !holdState.holding {
                    holdState.holding = true
                    holdState.latched = false
                    let shift = NSEvent.modifierFlags.contains(.shift)
                    workspace.compareMode = shift ? "creative" : "normalized"
                }
            }
            .onEnded { _ in
                guard holdState.holding else { return }
                holdState.holding = false
                if !holdState.latched {
                    workspace.compareMode = nil
                }
            }
    }

    private func makeCompareMenu(disabledReason: String?) -> NSMenu {
        let menu = LuttyNativeMenu.menu(title: "Compare")
        let isDisabled = disabledReason != nil
        LuttyNativeMenu.addItem(
            to: menu,
            title: CompareKeys.title("Compare to Original", .compareNormalized, in: settings.shortcuts),
            checked: workspace.compareMode == "normalized",
            enabled: !isDisabled,
            toolTip: disabledReason
        ) {
            toggleLatch(mode: "normalized", switching: true)
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: CompareKeys.title("Compare Before Styles", .compareCreative, in: settings.shortcuts),
            checked: workspace.compareMode == "creative",
            enabled: !isDisabled,
            toolTip: disabledReason
        ) {
            toggleLatch(mode: "creative", switching: true)
        }
        if workspace.canCompareWithOriginalEdit {
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Compare to Original’s Edit",
                checked: workspace.compareMode == "originalEdit",
                enabled: !isDisabled,
                toolTip: disabledReason ?? "Show the original file’s current edit instead of this copy’s."
            ) {
                toggleLatch(mode: "originalEdit", switching: true)
            }
        }
        if workspace.compareMode != nil {
            LuttyNativeMenu.addSeparator(to: menu)
            LuttyNativeMenu.addItem(to: menu, title: "Return to Edited") {
                holdState.latched = false
                workspace.compareMode = nil
            }
        }
        return menu
    }

    private func toggleLatch(mode: String, switching: Bool = false) {
        if switching ? workspace.compareMode == mode : workspace.compareMode != nil {
            holdState.latched = false
            workspace.compareMode = nil
            announce("Showing edited")
        } else {
            holdState.latched = true
            workspace.compareMode = mode
            let message = switch mode {
            case "creative": "Showing before styles"
            case "originalEdit": "Showing original’s edit"
            default: "Showing original"
            }
            announce(message)
        }
    }

    private func announce(_ message: String) {
        luttyAnnounce(message, group: "compare")
    }
}

/// The keys that compare, read from the person's own shortcuts so no label can disagree with them.
@MainActor
enum CompareKeys {
    static func title(_ title: String, _ action: ShortcutAction, in profile: ShortcutProfile) -> String {
        profile.bindings(for: action).first.map { "\(title) (hold \($0.display))" } ?? title
    }
}

private struct CompareControlLabel: View {
    let active: Bool
    let highlighted: Bool

    var body: some View {
        let foregroundColor = highlighted ? LuttyTheme.accent : LuttyTheme.primary
        let fillOpacity: Double = active ? 0.20 : 0.14
        let strokeOpacity: Double = active ? 0.65 : 0.45

        HStack(spacing: 4) {
            Image(systemName: active ? "rectangle.lefthalf.filled" : "rectangle.split.2x1")
                .font(.system(size: LuttyTheme.trayGlyphSize, weight: .regular))
                .foregroundStyle(foregroundColor)
                .accessibilityHidden(true)
            Text("Compare")
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(foregroundColor)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .frame(height: TrayIconButton.rowSize.height)
        .background {
            if highlighted {
                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                    .fill(LuttyTheme.accent.opacity(fillOpacity))
                    .overlay {
                        RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                            .strokeBorder(LuttyTheme.accent.opacity(strokeOpacity), lineWidth: 1)
                    }
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Viewer Zoom Control (UX-030, O-17)

/// Fit, Actual Size, 200% and 400%, named and checked the same way in the Media menu, the zoom readout and the
/// folded Preview menu.
@MainActor
struct ViewerZoomChoices: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        let fitReason = workspace.paletteUnavailableReason(.zoomFit)
        let actualReason = workspace.paletteUnavailableReason(.zoomActual)
            ?? (workspace.viewerZoomScale == nil ? "The preview is still loading." : nil)

        Toggle(MenuShortcutHelper.singleKeyTitle("Fit", action: .zoomFit, in: settings.shortcuts),
               isOn: choice(workspace.viewportStore.zoomMode == .fit) { workspace.fit() })
            .menuShortcut(.zoomFit, in: settings.shortcuts)
            .disabled(fitReason != nil)
            .help(fitReason ?? (settings.choice(MediaOpeningZoom.self) == .fit
                ? "Fit the whole picture in the preview. Small pictures are enlarged a little."
                : "Fit the whole picture in the preview. Small pictures stay at their actual size."))
        Toggle(MenuShortcutHelper.singleKeyTitle("Actual Size (100%)", action: .zoomActual, in: settings.shortcuts),
               isOn: choice(workspace.viewerShowsZoom(percent: 100)) { workspace.setViewerZoom(percent: 100) })
            .menuShortcut(.zoomActual, in: settings.shortcuts)
            .disabled(actualReason != nil)
            .help(actualReason ?? "Show one picture pixel on each screen pixel.")
        ForEach([200.0, 400.0], id: \.self) { percent in
            Toggle("\(Int(percent))%", isOn: choice(workspace.viewerShowsZoom(percent: percent)) {
                workspace.setViewerZoom(percent: percent)
            })
            .disabled(actualReason != nil)
            .help(actualReason ?? "Enlarge the preview to \(Int(percent))% of actual pixels.")
        }
    }

    private func choice(_ selected: Bool, action: @escaping () -> Void) -> Binding<Bool> {
        Binding(get: { selected }, set: { _ in action() })
    }
}

/// The Preview group's zoom readout, such as "Fit · 200%" or "100%", which opens the zoom choices.
@MainActor
private struct ViewerZoomControl: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let isFit = workspace.viewportStore.zoomMode == .fit
        let readout = workspace.viewerZoomReadout

        Menu {
            ViewerZoomChoices(workspace: workspace)
        } label: {
            HStack(spacing: 4) {
                Text(readout)
                    .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                    .foregroundStyle(isFit ? LuttyTheme.secondary : LuttyTheme.primary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(LuttyTheme.miniGlyphFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .frame(height: TrayIconButton.rowSize.height)
            .background {
                if !isFit {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(LuttyTheme.surface)
                }
            }
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
        .fixedSize()
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                workspace.fit()
            }
        )
        .accessibilityLabel("Viewer Zoom")
        .accessibilityValue(workspace.viewerZoomAccessibilityValue)
        .accessibilityIdentifier("lutty.stage.zoom")
        .optionTooltip(
            "Viewer Zoom — \(workspace.viewerZoomAccessibilityValue)",
            detail: "Zooms the preview canvas without affecting the exported picture. Double-click to return to Fit.",
            action: .toggleZoom
        )
    }
}

// MARK: - Multi Entry Offer Banner (UX-032)

/// Per-workspace dismissal tracking for `MultiEntryOfferBanner` so both the banner and
/// `WorkspaceTray.requiredExtraTrayHeight` stay in sync when dismissed.
@MainActor
final class MultiOfferDismissState: ObservableObject {
    @Published var dismissedSelection: Set<URL> = []
}

@MainActor
extension Workspace {
    private static let multiOfferDismissStates = NSMapTable<AnyObject, MultiOfferDismissState>.weakToStrongObjects()

    var multiOfferDismissState: MultiOfferDismissState {
        if let existing = Self.multiOfferDismissStates.object(forKey: self) {
            return existing
        }
        let created = MultiOfferDismissState()
        Self.multiOfferDismissStates.setObject(created, forKey: self)
        return created
    }

    var showsMultiEntryOfferBanner: Bool {
        batchSelection.count >= 2
            && layout.arrangement == .single
            && multiOfferDismissState.dismissedSelection != batchSelection
    }
}

/// Dismissible one-line offer shown when 2+ files are selected in Single preview (`UX-032`, `UXP-5`).
@MainActor
struct MultiEntryOfferBanner: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var dismissState: MultiOfferDismissState

    init(workspace: Workspace) {
        self.workspace = workspace
        _dismissState = ObservedObject(wrappedValue: workspace.multiOfferDismissState)
    }

    var body: some View {
        let selected = workspace.batchSelection
        let show = selected.count >= 2
            && workspace.layout.arrangement == .single
            && dismissState.dismissedSelection != selected
        if show {
            HStack(spacing: 6) {
                Button {
                    workspace.setPreviewArrangement(.multi)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.grid.2x2")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .accessibilityHidden(true)
                        Text("\(selected.count) selected — View Together (Multi)")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(LuttyTheme.accent)
                }
                .buttonStyle(.plain)
                .optionTooltip("View Together (Multi)", detail: "Show the \(selected.count) selected files side by side.")

                LuttyCloseButton(label: "Dismiss Multi Preview Offer",
                                 detail: "Hide this offer for the current selection.") {
                    dismissState.dismissedSelection = selected
                    workspace.objectWillChange.send()
                }
            }
            .padding(.horizontal, 8)
            .background { LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.badgeCornerRadius) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.stage.multiOffer")
        }
    }
}

// MARK: - Still Controls Row (UX-031, UX-032)

/// The preview's controls row for a still or no media (`UX-031`, `UX-032`, `A1-06`): shows Multi paging /
/// fallback / entry offer on the leading side (file identity lives once in `InfoTray`), and the grouped `PreviewControls`.
@MainActor
struct PreviewControlsRow: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        HStack(spacing: LuttyTheme.rowSpacing) {
            if !workspace.multiPreviewEffective {
                if workspace.showsMultiReasonRow {
                    Text(workspace.multiPreviewSingleReason)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityIdentifier("lutty.stage.multiPreview.note")
                } else if workspace.batchSelection.count >= 2 {
                    MultiEntryOfferBanner(workspace: workspace)
                }
            }
            Spacer(minLength: 4)
            ViewThatFits(in: .horizontal) {
                PreviewControls(workspace: workspace, foldPreviewChrome: false, showsPaging: false)
                PreviewControls(workspace: workspace, foldPreviewChrome: true, showsPaging: false)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, WorkspaceTray.rowTrailingInset)
        .frame(maxWidth: .infinity)
        .frame(height: LuttyCore.PreviewLayout.transportHeight)
        .background(LuttyTheme.rail)
    }
}

// MARK: - Multi Preview Paging & Mode Switch (UX-026, UX-032)

/// Multi's presentation switcher (`Side by Side | Profile Grid`), per-page count menu (`2 / 4 / 6 / 9`),
/// page arrows, `"Page n of m"`, and Play Page when a still is current (`UX-026`, `UX-032`).
@MainActor
struct MultiPreviewPaging: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: MultiPreviewModel
    let compact: Bool

    var body: some View {
        let grid = MultiPreviewLayout(in: .zero, fileCount: workspace.multiPreviewFiles.count,
                                      perPage: workspace.layout.multiPerPage, page: workspace.multiPreviewPage)
        let playsPage = model.pageHasVideo && !workspace.isVideo && workspace.layout.multiStyle == .compare
        let isGrid = workspace.layout.multiStyle == .profileGrid

        HStack(spacing: compact ? 3 : 6) {
            // Labelled `Side by Side | Profile Grid` segmented switch (`UX-026`, `UX-032`, `UXP-11`)
            HStack(spacing: 0) {
                styleSegment(title: "Side by Side", selected: !isGrid) {
                    workspace.setMultiStyle(.compare)
                }
                styleSegment(title: "Profile Grid", selected: isGrid) {
                    workspace.setMultiStyle(.profileGrid)
                }
            }
            .padding(2)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Multi preview style")
            .accessibilityIdentifier("lutty.stage.multiStyle")

            if !isGrid {
                if playsPage {
                    TrayIconButton(title: model.pagePlaying ? "Pause Page" : "Play Page",
                                   systemImage: model.pagePlaying ? "pause.fill" : "play.fill",
                                   detail: model.pagePlaying ? "Pause every clip on this page."
                                       : "Play every clip on this page.") {
                        model.togglePagePlayback()
                    }
                }
                if grid.pageCount > 1 {
                    HStack(spacing: compact ? 0 : 2) {
                        TrayIconButton(title: "Previous Page", systemImage: "chevron.left",
                                       detail: "Show the previous page of the selection (Page Up).",
                                       size: CGSize(width: compact ? 20 : 22, height: TrayIconButton.rowSize.height)) {
                            workspace.multiPreviewPage = max(0, grid.page - 1)
                        }
                        .disabled(grid.page == 0)
                        Text(compact ? "\(grid.page + 1)/\(grid.pageCount)" : "Page \(grid.page + 1) of \(grid.pageCount)")
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                            .fixedSize()
                            .accessibilityLabel("Page \(grid.page + 1) of \(grid.pageCount)")
                            .accessibilityIdentifier("lutty.stage.multiPreview.page")
                        TrayIconButton(title: "Next Page", systemImage: "chevron.right",
                                       detail: "Show the next page of the selection (Page Down).",
                                       size: CGSize(width: compact ? 20 : 22, height: TrayIconButton.rowSize.height)) {
                            workspace.multiPreviewPage = min(grid.pageCount - 1, grid.page + 1)
                        }
                        .disabled(grid.page >= grid.pageCount - 1)
                    }
                }
                // Direct per-page count menu (`2`, `4`, `6`, `9`) (`UX-032`)
                Menu {
                    ForEach(LayoutPreferences.multiPerPageChoices, id: \.self) { count in
                        Button {
                            workspace.changeLayout { $0.setMultiPerPage(count) }
                        } label: {
                            if workspace.layout.multiPerPage == count {
                                Label("\(count) per page", systemImage: "checkmark")
                            } else {
                                Text("\(count) per page")
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 2) {
                        Text("\(workspace.layout.multiPerPage)/pg")
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                        Image(systemName: "chevron.down")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 5)
                    .frame(height: 24)
                    .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.badgeCornerRadius) }
                    .contentShape(Rectangle())
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("Files per Multi page")
                .accessibilityValue("\(workspace.layout.multiPerPage) per page")
                .optionTooltip("Files per Page", detail: "Choose how many selected files show on each Multi page (2, 4, 6 or 9).")
            }
        }
        .padding(.trailing, compact ? 4 : 0)
    }

    private func styleSegment(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(LuttyTheme.captionFont.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                .lineLimit(1)
                .padding(.horizontal, compact ? 5 : 7)
                .frame(minWidth: 24, minHeight: 24)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(LuttyTheme.accent.opacity(0.16))
                    }
                }
                .luttySelectedUnderline(selected, inset: 5)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Preview Info Overlay

@MainActor
struct PreviewInfoOverlay: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let file = workspace.selection {
                Text(file.itemName)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                let details = [sizeText, timeText, workspace.previewIdentityStyleText].compactMap { $0 }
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
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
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

    private static func timecode(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded(.down))
        return "\(tenths / 600):" + String(format: "%02d.%d", tenths / 10 % 60, tenths % 10)
    }
}

// MARK: - View Menu Layout Commands (UX-019, UX-252)

struct LayoutCommands: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        let layout = workspace.layout
        let regions = workspace.columnRegions
        let supportsLanes = regions.transport.supportsLanes
        let timelineDisabledReason: String = if workspace.page == .record {
            workspace.loadedRecord?.section == .stream
                ? "Not used while streaming."
                : "Not used while setting up Capture."
        } else {
            "No timeline for photos"
        }
        let canFullscreen = workspace.selection != nil
            && WorkspaceSurface.stagePages.contains(workspace.page.automationName)

        Button(layout.inspector ? "Hide Inspector" : "Show Inspector") {
            workspace.toggleLayoutRegion(.inspector)
        }
        .menuShortcut(.toggleInspector, in: settings.shortcuts)
        .help(layout.inspector
              ? "Hide the Inspector so the preview grows."
              : "Show the Inspector beside the preview.")

        Button(regions.effectiveLanes ? "Hide Timeline" : "Show Timeline") {
            workspace.toggleLayoutRegion(.lanes)
        }
        .menuShortcut(.toggleTimelineLanes, in: settings.shortcuts)
        .disabled(!supportsLanes)
        .help(supportsLanes ? "Timeline — cuts, speed and moments of the current file." : timelineDisabledReason)

        Toggle("Expand Preview", isOn: Binding(
            get: { workspace.isPreviewExpanded },
            set: { _ in workspace.toggleExpandedPreview() }
        ))
        .menuShortcut(.expandPreview, in: settings.shortcuts)
        .help(workspace.expandPreviewDetail)

        Button(workspace.previewFullscreen ? "Exit Full Screen" : "Full Screen Preview") {
            workspace.togglePreviewFullscreen()
        }
        .menuShortcut(.fullScreenPreview, in: settings.shortcuts)
        .disabled(!canFullscreen && !workspace.previewFullscreen)
        .help(workspace.previewFullscreen
              ? "Show the Media Tray, Inspector and rail again. Esc returns."
              : (workspace.selection == nil
                 ? "Select media before opening full-screen preview."
                 : "Fills the screen with the picture. Esc returns."))

        ShowViewerOnMenu(workspace: workspace)

        Divider()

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
    }
}

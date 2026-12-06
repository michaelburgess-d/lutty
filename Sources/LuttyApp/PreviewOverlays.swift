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
    @StateObject private var fullscreenHint = FullscreenHintState()
    @ObservedObject private var playbackGlyph = CanvasPlaybackGlyphNotifier.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let inset: CGFloat = 9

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
        let activeModeBar = workspace.canvasModeBarModel
        if let activeModeBar, !activeModeBar.isPassive {
            return activeModeBar
        }
        if let compare = workspace.compareMode {
            let label = compare == "creative" ? "Before Styles" : "Original"
            return .passive(label, systemImage: "eye")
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
        if workspace.page == .export, let plan = workspace.exportPreviewPlan,
           workspace.selection != nil, workspace.exportPreviewSource == workspace.selection {
            var parts = ["Export preview", workspace.activeExportPresetTitle, "\(plan.width) × \(plan.height)"]
            switch plan.fill {
            case .color, .blur: parts.append("padded")
            case .matte: parts.append("framed")
            case nil: break
            }
            return .passive(parts.joined(separator: " · "))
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
        if retouchEditing && page == .picture && selection != nil {
            return "Finish retouching first — Done or Esc"
        }
        if brushEditing {
            return "Finish painting first — Done or Esc"
        }
        return nil
    }

    /// The zoom factor corresponding to 100% actual image pixels in the current viewer viewport (`UX-030`).
    var actualPixelsZoomFactor: Double? {
        guard viewportSize.width > 0, viewportSize.height > 0,
              sourceSize.width > 0, sourceSize.height > 0 else { return nil }
        let pixelSize: CGSize
        if cropEditing {
            let canvas = activeFraming.canvas.size
            guard canvas.width > 0, canvas.height > 0 else { return nil }
            pixelSize = canvas
        } else {
            let crop = grade.normalizedCrop(for: sourceSize)
            pixelSize = CGSize(
                width: crop.width * sourceSize.width,
                height: crop.height * sourceSize.height
            )
        }
        let factor = max(
            pixelSize.width / viewportSize.width,
            pixelSize.height / viewportSize.height
        )
        guard factor.isFinite, factor > 0 else { return nil }
        return min(8, max(0.15, factor))
    }

    /// Sets viewer zoom directly to 100% actual pixels (`UX-030`).
    func zoomViewerToActualPixels() {
        guard let actual = actualPixelsZoomFactor else { return }
        zoom = actual
        pan = .zero
        requestViewerRedraw()
    }

    /// Plain-language viewer zoom readout (`UX-030`, `O-17`): never shows bare `"100%"` for Fit.
    var viewerZoomReadout: String {
        if abs(zoom - 1.0) < 0.01 { return "Fit" }
        if let actual = actualPixelsZoomFactor,
           abs(zoom - actual) / max(0.01, actual) < 0.025 {
            return "100% (actual pixels)"
        }
        return "\(Int((zoom * 100).rounded()))% of fit"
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
            return "\(file.lastPathComponent) · \(style)"
        }
        return file.lastPathComponent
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

// MARK: - Grouped Preview & File-Acting Controls (UX-025, UX-026, UX-029, UX-030, UX-032, UX-252)

/// Preview (view-only) and Act-on-file controls below the preview canvas, grouped left-to-right by consequence:
/// 1. **Preview (view-only):** `Compare`, `Single | Multi`, optional Multi paging (`Side by Side | Profile Grid` +
///    pages + per-page menu), `Viewer Zoom`, `Expand Preview`, `Full Screen Preview`, and `Show Viewer On…`.
/// 2. **Divider**
/// 3. **Act on file (labelled, mode-locked under UXP-4):** `Moments`, `Save Frame`, `Enhance`, `AI Clean Up`
///    (folding `Moments`, `Save Frame` and `AI Clean Up` into `Actions ▾` at compact widths while keeping
///    `Enhance` labelled).
@MainActor
struct PreviewControls: View {
    @ObservedObject var workspace: Workspace
    /// Retained for compatibility; Enhance always keeps its label (`UX-025`, `O-9`).
    var compact = false
    /// Compact tier (`UX-025`): folds Moments, Save Frame and AI Clean Up into `Actions ▾`, keeping Enhance labelled.
    var foldSecondaryActions = false
    /// Narrow-column tier (`< ~520 pt` column / `820 pt` window, `B-B2`, `UX-025`): also folds secondary Preview-group
    /// chrome (Compare, Single/Multi, Zoom, Expand/Fullscreen, Show Viewer On) into `Actions ▾` so `Enhance` keeps its
    /// label and the scrubber remains `>= TimelineControl.comfortableWidth` (`120 pt`) with zero clipping.
    var foldPreviewChrome = false
    /// Multi's paging cluster shows here for video clips; stills show it at the leading end of `PreviewControlsRow`.
    var showsPaging = true
    /// Include video-only file-acting menus (`Moments`, `Save Frame`) in group (3).
    var showsVideoFileActions = false
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        let regions = workspace.columnRegions
        let lockReason = workspace.activeCanvasModeLockReason
        let showsEnhance = Workspace.enhanceTabs.contains(workspace.page)
        let showsCleanup = regions.showsRail && workspace.page != .settings
        let hasFileActions = showsVideoFileActions || showsEnhance || showsCleanup

        HStack(spacing: 4) {
            if !foldPreviewChrome {
                // Group (2): Preview (view-only)
                HStack(spacing: 2) {
                    CompareControl(workspace: workspace)
                    arrangementControl
                    if showsPaging, workspace.multiPreviewEffective {
                        MultiPreviewPaging(workspace: workspace, model: workspace.multiPreview, compact: true)
                    }
                    if workspace.selection != nil, !workspace.multiPreviewEffective {
                        ViewerZoomControl(workspace: workspace)
                    }
                    if regions.showsRail || WorkspaceSurface.stagePages.contains(workspace.page.automationName) {
                        HStack(spacing: 4) {
                            if regions.showsRail { expandButton(showsInspector: regions.showsInspector) }
                            if WorkspaceSurface.stagePages.contains(workspace.page.automationName) {
                                fullscreenButton
                            }
                            if !foldSecondaryActions {
                                ExternalDisplayTransportMenu(workspace: workspace)
                            }
                        }
                        .padding(.leading, 4)
                    }
                }
            } else if workspace.previewFullscreen, WorkspaceSurface.stagePages.contains(workspace.page.automationName) {
                fullscreenButton
            }

            // Divider separating view-only Preview controls from Act-on-file controls (`UX-025`)
            if hasFileActions || foldPreviewChrome {
                if !foldPreviewChrome {
                    Divider().frame(height: 16).padding(.horizontal, 2)
                }

                // Group (3): Act on file (labelled, mode-locked under UXP-4)
                HStack(spacing: 3) {
                    if foldSecondaryActions || foldPreviewChrome {
                        if showsVideoFileActions || showsCleanup || foldPreviewChrome {
                            foldedActionsMenu(
                                showsVideoActions: showsVideoFileActions,
                                showsCleanup: showsCleanup,
                                includesPreviewChrome: foldPreviewChrome,
                                regions: regions,
                                lockReason: lockReason
                            )
                        }
                    } else {
                        if showsVideoFileActions {
                            TransportMomentsControl(workspace: workspace, modeLockReason: lockReason)
                            VideoFrameActions(workspace: workspace, modeLockReason: lockReason)
                        }
                    }

                    if showsEnhance {
                        EnhanceControl(model: workspace.enhancePresentation(
                            stillSteps: EnhancePreferences.encode(Set(settings.enhanceStillSteps)),
                            videoSteps: EnhancePreferences.encode(Set(settings.enhanceVideoSteps)),
                            modeLockReason: lockReason
                        ), compact: false)
                    }

                    if !foldSecondaryActions && !foldPreviewChrome && showsCleanup {
                        aiCleanupButton(lockReason: lockReason)
                    }
                }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview controls")
        .accessibilityIdentifier("lutty.stage.controls")
    }

    private func aiCleanupButton(lockReason: String?) -> some View {
        let reason = lockReason ?? (workspace.selection == nil ? "Select a photo or video first." : nil)
        return Button(action: workspace.openCleanup) {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.system(size: LuttyTheme.trayGlyphSize, weight: .regular))
                    .foregroundStyle(LuttyTheme.primary)
                    .accessibilityHidden(true)
                Text("AI Clean Up")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(height: TrayIconButton.rowSize.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(reason != nil)
        .opacity(reason != nil ? 0.42 : 1)
        .accessibilityLabel("AI Clean Up")
        .optionTooltip(
            "AI Clean Up",
            detail: reason ?? "Remove or replace objects with generative AI. Opens in AI with the selected media."
        )
    }

    private func foldedActionsMenu(
        showsVideoActions: Bool,
        showsCleanup: Bool,
        includesPreviewChrome: Bool,
        regions: LuttyCore.PreviewLayout.Regions,
        lockReason: String?
    ) -> some View {
        let disableWholeMenu = !includesPreviewChrome && lockReason != nil
        let compareDisabled = workspace.cropEditing || workspace.selection == nil
        let isFit = abs(workspace.zoom - 1.0) < 0.01
        let actualZoom = workspace.actualPixelsZoomFactor
        let isActual = actualZoom.map { abs(workspace.zoom - $0) / max(0.01, $0) < 0.025 } ?? false
        let canFullscreen = workspace.selection != nil
            && WorkspaceSurface.stagePages.contains(workspace.page.automationName)

        return Menu {
            if showsVideoActions {
                Menu("Moments") {
                    TransportMomentsMenuItems(workspace: workspace, moments: workspace.moments)
                }
                .disabled(lockReason != nil)
                Menu("Save Frame") {
                    SaveFrameMenuItems(workspace: workspace)
                }
                .disabled(lockReason != nil || workspace.duration <= 0)
            }
            if showsCleanup {
                if showsVideoActions { Divider() }
                Button("AI Clean Up", systemImage: "sparkles", action: workspace.openCleanup)
                    .disabled(lockReason != nil || workspace.selection == nil)
            }
            if includesPreviewChrome {
                if showsVideoActions || showsCleanup { Divider() }
                Menu("Compare") {
                    Button {
                        workspace.compareMode = workspace.compareMode == "normalized" ? nil : "normalized"
                    } label: {
                        if workspace.compareMode == "normalized" {
                            Label("Original (hold `)", systemImage: "checkmark")
                        } else {
                            Text("Original (hold `)")
                        }
                    }
                    .disabled(compareDisabled)
                    Button {
                        workspace.compareMode = workspace.compareMode == "creative" ? nil : "creative"
                    } label: {
                        if workspace.compareMode == "creative" {
                            Label("Before Styles (hold ⇧`)", systemImage: "checkmark")
                        } else {
                            Text("Before Styles (hold ⇧`)")
                        }
                    }
                    .disabled(compareDisabled)
                    if workspace.compareMode != nil {
                        Divider()
                        Button("Return to Edited") {
                            workspace.compareMode = nil
                        }
                    }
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
                if workspace.selection != nil, !workspace.multiPreviewEffective {
                    Menu("Viewer Zoom (\(workspace.viewerZoomReadout))") {
                        Button {
                            workspace.fit()
                        } label: {
                            if isFit { Label("Zoom to Fit", systemImage: "checkmark") } else { Text("Zoom to Fit") }
                        }
                        Button {
                            workspace.zoomViewerToActualPixels()
                        } label: {
                            if isActual { Label("Actual Size (100% pixels)", systemImage: "checkmark") }
                            else { Text("Actual Size (100% pixels)") }
                        }
                        .disabled(actualZoom == nil)
                        Divider()
                        ForEach([2.0, 4.0], id: \.self) { factor in
                            Button("\(Int(factor * 100))% of fit") {
                                workspace.zoom = factor
                                workspace.requestViewerRedraw()
                            }
                        }
                    }
                }
                if regions.showsRail {
                    Button {
                        workspace.toggleLayoutRegion(.inspector)
                    } label: {
                        if !regions.showsInspector {
                            Label("Expand Preview", systemImage: "checkmark")
                        } else {
                            Text("Expand Preview")
                        }
                    }
                }
                if WorkspaceSurface.stagePages.contains(workspace.page.automationName) {
                    Button(workspace.previewFullscreen ? "Exit Full Screen" : "Full Screen Preview") {
                        workspace.togglePreviewFullscreen()
                    }
                    .disabled(!canFullscreen && !workspace.previewFullscreen)
                }
                ShowViewerOnMenu(workspace: workspace)
            }
        } label: {
            HStack(spacing: 4) {
                Text("Actions")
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
        .disabled(disableWholeMenu)
        .opacity(disableWholeMenu ? 0.42 : 1)
        .accessibilityLabel("Actions")
        .optionTooltip(
            "Actions",
            detail: disableWholeMenu
                ? (lockReason ?? "Moments, Save Frame, and AI Clean Up for the current file.")
                : (includesPreviewChrome
                    ? "Preview controls (Compare, Single/Multi, Zoom, Expand, Full Screen) and file actions."
                    : "Moments, Save Frame, and AI Clean Up for the current file.")
        )
    }

    /// Single | Multi view arrangement toggle (`UX-025`, `UX-032`).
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

    /// Expand Preview hides the Inspector so the preview takes its width (`O-9`, `O-10`, `UX-026`).
    private func expandButton(showsInspector: Bool) -> some View {
        let expanded = !showsInspector
        return Button {
            workspace.toggleLayoutRegion(.inspector)
        } label: {
            TrayIconGlyph(systemImage: "arrow.left.and.right", active: expanded, size: TrayIconButton.rowSize)
                .background {
                    if expanded {
                        RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                            .fill(LuttyTheme.accent.opacity(0.22))
                            .overlay {
                                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                                    .strokeBorder(LuttyTheme.accent.opacity(0.55), lineWidth: 1)
                            }
                    }
                }
        }
        .buttonStyle(.plain)
        .optionTooltip(
            "Expand Preview",
            detail: expanded
                ? "Hides the inspector. The inspector is hidden; click to show it beside the preview again."
                : "Hides the inspector. Click again to show it beside the preview.",
            action: .toggleInspector
        )
        .accessibilityLabel("Expand Preview")
        .accessibilityValue(expanded ? "Expanded" : "Not expanded")
        .accessibilityIdentifier("lutty.stage.expandPreview")
    }

    @ViewBuilder
    private var fullscreenButton: some View {
        if workspace.previewFullscreen {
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
                detail: "Show the media selector, Inspector and rail again. Esc returns."
            )
            .accessibilityLabel("Exit Full Screen")
            .accessibilityIdentifier("lutty.stage.fullscreen")
        } else {
            PreviewFullscreenButton(workspace: workspace)
        }
    }
}

// MARK: - Hold-to-Compare Control (UX-029)

/// Visible press-and-hold **Compare** button at the leading end of the Preview group (`UX-029`, `O-17`).
/// Mouse/trackpad hold shows Original (`⇧`-hold shows Before Styles); keyboard / VoiceOver activation latches.
@MainActor
private struct CompareControl: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var pulseNotifier = ComparePulseNotifier.shared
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

        HStack(spacing: 4) {
            Image(systemName: active ? "eye.fill" : "eye")
                .font(.system(size: LuttyTheme.trayGlyphSize, weight: .regular))
                .foregroundStyle(highlighted ? LuttyTheme.accent : LuttyTheme.primary)
                .accessibilityHidden(true)
            Text("Compare")
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(highlighted ? LuttyTheme.accent : LuttyTheme.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .frame(height: TrayIconButton.rowSize.height)
        .background {
            if highlighted {
                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                    .fill(LuttyTheme.accent.opacity(active ? 0.20 : 0.14))
                    .overlay {
                        RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                            .strokeBorder(LuttyTheme.accent.opacity(active ? 0.65 : 0.45), lineWidth: 1)
                    }
            }
        }
        .contentShape(Rectangle())
        .opacity(disabledReason != nil ? 0.42 : 1)
        .focusable(disabledReason == nil)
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
        .gesture(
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
        )
        .luttyContextMenu {
            let menu = LuttyNativeMenu.menu(title: "Compare")
            let isDisabled = disabledReason != nil
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Compare to Original (hold `)",
                enabled: !isDisabled,
                toolTip: disabledReason
            ) {
                toggleLatch(mode: "normalized")
            }
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Compare Before Styles (hold ⇧`)",
                enabled: !isDisabled,
                toolTip: disabledReason
            ) {
                toggleLatch(mode: "creative")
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Compare")
        .accessibilityValue(workspace.compareMode == "creative" ? "Showing before styles"
                            : workspace.compareMode != nil ? "Showing original" : "Showing edited")
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : [.isButton])
        .accessibilityAction {
            guard disabledReason == nil else { return }
            let shift = NSEvent.modifierFlags.contains(.shift)
            toggleLatch(mode: shift ? "creative" : "normalized")
        }
        .accessibilityIdentifier("lutty.stage.compare")
        .optionTooltip(
            "Compare",
            detail: disabledReason ?? "Hold to see the original. Hold ⇧ to see it before styles only. Shortcut: hold `."
        )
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

    private func toggleLatch(mode: String) {
        if workspace.compareMode != nil {
            holdState.latched = false
            workspace.compareMode = nil
            announce("Showing edited")
        } else {
            holdState.latched = true
            workspace.compareMode = mode
            announce(mode == "creative" ? "Showing before styles" : "Showing original")
        }
    }

    private func announce(_ message: String) {
        if let app = NSApp {
            NSAccessibility.post(
                element: app,
                notification: .announcementRequested,
                userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue]
            )
        }
    }
}

// MARK: - Viewer Zoom Control (UX-030, O-17)

/// Compact Viewer Zoom readout/control in the Preview group (`UX-030`, `O-17`).
/// Reads `"Fit"`, `"100% (actual pixels)"`, or `"240% of fit"` — never bare `"100%"` for Fit.
/// Opens Zoom to Fit (`1`) and Actual Size (`2`); double-clicking returns to Fit immediately.
@MainActor
private struct ViewerZoomControl: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        let isFit = abs(workspace.zoom - 1.0) < 0.01
        let readout = workspace.viewerZoomReadout
        let actualZoom = workspace.actualPixelsZoomFactor
        let isActual = actualZoom.map { abs(workspace.zoom - $0) / max(0.01, $0) < 0.025 } ?? false

        Menu {
            Button {
                workspace.fit()
            } label: {
                if isFit { Label("Zoom to Fit", systemImage: "checkmark") } else { Text("Zoom to Fit") }
            }
            .menuShortcut(.zoomFit, in: settings.shortcuts)

            Button {
                workspace.zoomViewerToActualPixels()
            } label: {
                if isActual { Label("Actual Size (100% pixels)", systemImage: "checkmark") }
                else { Text("Actual Size (100% pixels)") }
            }
            .menuShortcut(.zoomActual, in: settings.shortcuts)
            .disabled(actualZoom == nil)

            Divider()

            ForEach([2.0, 4.0], id: \.self) { factor in
                Button("\(Int(factor * 100))% of fit") {
                    workspace.zoom = factor
                    workspace.requestViewerRedraw()
                }
            }
        } label: {
            Text(readout)
                .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                .foregroundStyle(isFit ? LuttyTheme.secondary : LuttyTheme.accent)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .frame(height: TrayIconButton.rowSize.height)
                .background {
                    if !isFit {
                        LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.fieldCornerRadius)
                    }
                }
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                workspace.fit()
            }
        )
        .accessibilityLabel("Viewer Zoom")
        .accessibilityValue(readout)
        .accessibilityIdentifier("lutty.stage.zoom")
        .optionTooltip(
            "Viewer Zoom",
            detail: "Zooms the preview canvas without affecting the exported picture. Double-click to return to Fit."
        )
    }
}

/// Compact **Show Viewer On…** menu inside the transport's Preview group (`UX-252`, `O-17`).
@MainActor
private struct ExternalDisplayTransportMenu: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var controller: ExternalViewerController

    init(workspace: Workspace) {
        self.workspace = workspace
        _controller = ObservedObject(wrappedValue: workspace.externalViewer)
    }

    var body: some View {
        let displays = controller.availableSecondaryDisplays
        let active = controller.isActive
        Menu {
            if displays.isEmpty {
                Text(ExternalViewerController.noDisplayDisabledReason)
            } else {
                Button {
                    workspace.setExternalViewerDisplay(nil)
                } label: {
                    if !active { Label("Main Window Only", systemImage: "checkmark") }
                    else { Text("Main Window Only") }
                }
                Divider()
                ForEach(displays) { display in
                    Button {
                        workspace.setExternalViewerDisplay(display.id)
                    } label: {
                        if controller.activeDisplayID == display.id {
                            Label(display.name, systemImage: "checkmark")
                        } else {
                            Text(display.name)
                        }
                    }
                }
            }
        } label: {
            TrayIconGlyph(systemImage: active ? "display.2" : "display", active: active, size: TrayIconButton.rowSize)
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(displays.isEmpty)
        .opacity(displays.isEmpty ? 0.42 : 1)
        .accessibilityLabel("Show Viewer On")
        .accessibilityValue(controller.activeDisplayName ?? "Main Window Only")
        .accessibilityIdentifier("lutty.stage.externalDisplay")
        .optionTooltip(
            "Show Viewer On…",
            detail: displays.isEmpty
                ? ExternalViewerController.noDisplayDisabledReason
                : (controller.activeDisplayName.map { "Showing clean Zoom-to-Fit viewer on \($0)." }
                   ?? "Show a clean Zoom-to-Fit picture on another display or AirPlay TV.")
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

                Button {
                    dismissState.dismissedSelection = selected
                    workspace.objectWillChange.send()
                } label: {
                    Image(systemName: "xmark")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss Multi Preview suggestion")
                .optionTooltip("Dismiss", detail: "Hide this offer for the current selection.")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background { LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.badgeCornerRadius) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.stage.multiOffer")
        }
    }
}

// MARK: - Still Controls Row (UX-031, UX-032)

/// The preview's controls row for a still or no media (`UX-031`, `UX-032`): shows leading still identity
/// (`"filename · W × H · Style"`), Multi paging / fallback / entry offer, and the grouped `PreviewControls`.
@MainActor
struct PreviewControlsRow: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        HStack(spacing: 8) {
            if workspace.multiPreviewEffective {
                MultiPreviewPaging(workspace: workspace, model: workspace.multiPreview, compact: false)
            } else if workspace.layout.arrangement == .multi {
                Text(workspace.multiPreviewSingleReason)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("lutty.stage.multiPreview.note")
            } else if workspace.batchSelection.count >= 2 {
                MultiEntryOfferBanner(workspace: workspace)
            } else if let file = workspace.selection {
                stillIdentityLabel(for: file)
            }
            Spacer(minLength: 4)
            ViewThatFits(in: .horizontal) {
                PreviewControls(workspace: workspace, foldSecondaryActions: false, foldPreviewChrome: false, showsPaging: false)
                PreviewControls(workspace: workspace, foldSecondaryActions: true, foldPreviewChrome: false, showsPaging: false)
                PreviewControls(workspace: workspace, foldSecondaryActions: true, foldPreviewChrome: true, showsPaging: false)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, WorkspaceTray.rowTrailingInset)
        .frame(maxWidth: .infinity)
        .frame(height: LuttyCore.PreviewLayout.transportHeight)
        .background(LuttyTheme.rail)
    }

    private func stillIdentityLabel(for file: URL) -> some View {
        let sizeText: String? = {
            let size = workspace.sourceSize
            guard size.width > 0, size.height > 0 else { return nil }
            return "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))"
        }()
        let trailing = [sizeText, workspace.previewIdentityStyleText].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 4) {
            Text(file.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
            if !trailing.isEmpty {
                Text("· \(trailing)")
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .font(LuttyTheme.secondaryFont)
        .foregroundStyle(LuttyTheme.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("lutty.stage.stillIdentity")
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
                    .frame(height: 22)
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
                .frame(height: 20)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .fill(LuttyTheme.accent.opacity(0.16))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
                Text(file.lastPathComponent)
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
            get: { !layout.inspector },
            set: { expanded in workspace.changeLayout { $0.setShown(!expanded, .inspector) } }
        ))
        .help("Expand Preview — hides the inspector")

        Button(workspace.previewFullscreen ? "Exit Full Screen" : "Full Screen Preview") {
            workspace.togglePreviewFullscreen()
        }
        .disabled(!canFullscreen && !workspace.previewFullscreen)
        .help(workspace.previewFullscreen
              ? "Show the media selector, Inspector and rail again. Esc returns."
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

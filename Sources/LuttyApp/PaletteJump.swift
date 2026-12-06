import LuttyCore
import SwiftUI

// Command palette Stage 2: jumping to a named control or Settings section. The palette opens the control's tab,
// the panel that owns the control opens its disclosure, the inspector scrolls the control into view, and a short
// highlight marks it. Nothing here edits media, settings or tutorial progress.

extension PaletteDestination {
    /// The tab that holds the control.
    var page: Page? { Page.allCases.first { $0.automationName == pageName } }

    var settingsSection: SettingsSection? {
        switch self {
        // The destination ids predate the Settings inspector's sections and stay stable for saved usage counts.
        case .keyboardSettings: .shortcuts
        case .toolSettings: .editing
        case .appearanceSettings: .interface
        case .modelsSettings: .models
        case .generationSettings: .ai
        default: nil
        }
    }

    static func settings(_ section: SettingsSection) -> PaletteDestination? {
        switch section {
        case .shortcuts: .keyboardSettings
        case .editing: .toolSettings
        case .interface: .appearanceSettings
        case .models: .modelsSettings
        case .ai: .generationSettings
        }
    }

    /// The Style Controls sliders in the order `PictureAdjustmentControls` draws them.
    static let styleSliders: [PaletteDestination] = [
        .exposure, .brilliance, .contrast, .highlights, .shadows, .blackPoint, .saturation, .vibrance,
        .warmth, .tint, .definition, .noiseReduction, .sharpness, .vignette,
    ]

    /// The `LuttySectionRegistry` section the control sits in. The jump opens it before the inspector scrolls, as a
    /// choice made for the person, so it stays open afterwards like a title click (plan 57).
    var sectionID: String? {
        switch self {
        case .styleLayers: "styles.layers"
        case .tonalRGB, .shotMatch: "styles.controls"
        case .sourceAuto, .personalAuto: "styles.source"
        case .cropPresets, .autoFrame, .cropScale, .straighten, .safeZoneGuide: "picture.crop"
        case .perspective, .lensCorrection: "picture.perspective"
        case .stabilisation: "picture.stabilisation"
        case .retouch: "picture.retouch"
        case .viewerZoom: nil
        case .audioEqualizer: "audio.equalizer"
        case .audioGain, .normalizeLoudness: "audio.level"
        case .audioDenoise, .voiceIsolation: "audio.cleanup"
        case .audioMatch: "audio.match"
        case .textPresets: "text.presets"
        case .textLayers: "text.layers"
        case .folderEnhance, .folderAnalyze: "media.library"
        case .mediaFilter, .mediaSort, .mediaGroup: "media.filter"
        case .mediaMoments: "media.moments"
        case .exportPresets: "export.presets"
        case .exportSets: "export.sets"
        case .exportSettings: "export.settings"
        case .exportQueue: "export.queue"
        case .compositeRegions: "record.composite.regions"
        case .recordStream: "record.stream"
        case .batchApply: "batch.apply"
        case .batchExport: "batch.export"
        case .generationJobs: "generation.jobs"
        case .workflowSteps: "workflows.workflow"
        case .workflowGraph: "workflows.workflow"
        case .workflowLastRun: "workflows.lastRun"
        // Enhance's settings, which Enhance's own link opens through this jump.
        case .toolSettings: "settings.editing.enhance"
        default: Self.styleSliders.contains(self) ? "styles.controls" : nil
        }
    }

    /// The `LuttySectionRegistry` nested group inside `sectionID`, if any. Opened alongside `sectionID` on a jump.
    var groupID: String? {
        switch self {
        case .exposure, .brilliance, .contrast, .highlights, .shadows, .blackPoint: "styles.controls.light"
        case .saturation, .vibrance, .warmth, .tint: "styles.controls.color"
        case .tonalRGB: "styles.controls.rgb"
        case .definition, .noiseReduction, .sharpness, .vignette: "styles.controls.detail"
        default: nil
        }
    }

    /// A non-lazy view around a lazily mounted control, and the point of it that brings the control on screen.
    /// Scrolling there first mounts the control so the exact scroll and the highlight can find it.
    var scrollContainer: (id: PaletteScrollID, anchor: UnitPoint)? {
        if settingsSection != nil { return (id: .container(.settingsSections), anchor: .top) }
        if self == .tonalRGB { return (id: .container(.styleControls), anchor: UnitPoint(x: 0.5, y: 0.65)) }
        guard let index = Self.styleSliders.firstIndex(of: self) else { return nil }
        let fraction = Double(index) / Double(max(1, Self.styleSliders.count - 1))
        return (id: .container(.styleControls), anchor: UnitPoint(x: 0.5, y: fraction))
    }

    /// Whether the control only exists for the selected media, so a new selection abandons the jump.
    var followsSelection: Bool { unavailableReason(hasSelection: false, isVideo: false) != nil }
}

enum PaletteContainer: Hashable {
    case styleControls
    /// The Settings section switcher, which marks whichever section is open.
    case settingsSections
}

/// Scroll identifiers for palette jumps, kept apart from tutorial target identifiers.
enum PaletteScrollID: Hashable {
    case control(PaletteDestination)
    case container(PaletteContainer)
}

extension View {
    /// Marks the view the palette scrolls to and highlights for `destination`. Nil leaves the view unmarked. The
    /// anchor is added to the tutorial marker preference without replacing tutorial targets inside the view.
    @ViewBuilder
    func paletteTarget(_ destination: PaletteDestination?) -> some View {
        if let destination {
            id(PaletteScrollID.control(destination)).paletteAnchor(destination)
        } else {
            self
        }
    }

    /// The highlight anchor alone, for a view whose destination changes with its state. Giving such a view a
    /// changing scroll identity would rebuild it and drop keyboard focus, so it scrolls by a container instead.
    func paletteAnchor(_ destination: PaletteDestination) -> some View {
        transformAnchorPreference(key: TutorialTargetPreference.self, value: .bounds) { markers, anchor in
            markers[.control(destination)] = anchor
        }
    }

    /// The same anchor for a view whose destination may be absent, keeping the view's identity either way.
    func paletteAnchor(_ destination: PaletteDestination?) -> some View {
        transformAnchorPreference(key: TutorialTargetPreference.self, value: .bounds) { markers, anchor in
            if let destination { markers[.control(destination)] = anchor }
        }
    }

    @ViewBuilder
    func paletteScrollContainer(_ container: PaletteContainer?) -> some View {
        if let container { id(PaletteScrollID.container(container)) } else { self }
    }
}

private struct PaletteJumpKey: EnvironmentKey {
    static let defaultValue: PaletteJumpModel? = nil
}

extension EnvironmentValues {
    var paletteJump: PaletteJumpModel? {
        get { self[PaletteJumpKey.self] }
        set { self[PaletteJumpKey.self] = newValue }
    }
}

/// The palette jump in progress. A new jump replaces the old one; a jump ends when its highlight fades, when the
/// control cannot be found in time, or when the tab or the selection it was for changes.
@MainActor
final class PaletteJumpModel: ObservableObject {
    struct Request: Equatable {
        let id: Int
        let destination: PaletteDestination
        let page: Page
        /// The selection the control belongs to, for controls that exist only for selected media.
        let selection: URL?
    }

    static let findTimeout: Duration = .milliseconds(2500)
    static let highlightDuration: Duration = .milliseconds(1600)

    @Published private(set) var request: Request?
    /// True once the control is on screen and highlighted. Scrolling stops then.
    @Published private(set) var reached = false
    private var serial = 0
    private var expiry: Task<Void, Never>?

    func begin(_ destination: PaletteDestination, page: Page, selection: URL?) {
        serial += 1
        reached = false
        request = Request(id: serial, destination: destination, page: page,
                          selection: destination.followsSelection ? selection : nil)
        if let section = destination.sectionID { LuttySectionRegistry.open(section) }
        if let group = destination.groupID { LuttySectionRegistry.open(group) }
        expire(serial, after: Self.findTimeout, found: false)
    }

    func markReached(_ id: Int) {
        guard let request, request.id == id, !reached else { return }
        reached = true
        AccessibilityNotification.Announcement(request.destination.title).post()
        expire(id, after: Self.highlightDuration, found: true)
    }

    /// Ends the jump when the user moves elsewhere before it finishes.
    func cancelIfStale(page: Page, selection: URL?) {
        guard let request else { return }
        if request.page != page || (request.destination.followsSelection && request.selection != selection) {
            cancel()
        }
    }

    func cancel() {
        expiry?.cancel()
        expiry = nil
        request = nil
        reached = false
    }

    private func expire(_ id: Int, after delay: Duration, found: Bool) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, let request = self.request, request.id == id else { return }
            if !found && !self.reached {
                let message: String = "\(request.page.rawValue) is open. \(request.destination.title) could not be shown."
                AccessibilityNotification.Announcement(message).post()
            }
            self.expiry = nil
            self.request = nil
            self.reached = false
        }
    }
}

/// Scrolls an inspector to the palette's control. Lazily mounted sliders may not exist on the first attempt, so it
/// alternates between the surrounding container and the control for a short while, stopping once it is shown.
struct PaletteAutoScroll: ViewModifier {
    @ObservedObject var jump: PaletteJumpModel
    let proxy: ScrollViewProxy

    /// Delays in milliseconds before each attempt. Steps 0 and 3 scroll the container when there is one.
    private static let attempts: [Int] = [16, 60, 120, 240, 400, 650, 950]

    func body(content: Content) -> some View {
        content.task(id: jump.request?.id) {
            await follow()
        }
    }

    @MainActor
    private func follow() async {
        guard let request = jump.request else { return }
        let id = request.id
        let destination = request.destination
        for (step, delay) in Self.attempts.enumerated() {
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard !Task.isCancelled, jump.request?.id == id, !jump.reached else { return }
            if let container = destination.scrollContainer, step == 0 || step == 3 {
                proxy.scrollTo(container.id, anchor: container.anchor)
            } else {
                proxy.scrollTo(PaletteScrollID.control(destination), anchor: .center)
            }
        }
    }
}

/// The brief highlight on the control a palette jump reached. Drawn from the control's anchor, clipped to the
/// inspector, hidden from VoiceOver (the model announces the control) and never takes clicks.
struct PaletteHighlight: View {
    @ObservedObject var jump: PaletteJumpModel
    let anchors: [TutorialMarker: Anchor<CGRect>]
    let page: Page
    let selection: URL?
    /// Whether the inspector the control lives in is drawn. Hiding it, or entering full-screen preview, means the
    /// control can no longer mount, so the jump ends quietly. A jump leaving full screen never turns this off.
    var inspectorShown = true

    var body: some View {
        GeometryReader { geometry in
            if let request = jump.request, let shown = visibleFrames(for: request, in: geometry) {
                RoundedRectangle(cornerRadius: 7)
                    .fill(LuttyTheme.accent.opacity(0.14))
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(LuttyTheme.accent, lineWidth: 2) }
                    .frame(width: shown.target.width, height: shown.target.height)
                    .position(x: shown.target.midX, y: shown.target.midY)
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                    .mask {
                        Rectangle()
                            .frame(width: shown.viewport.width, height: shown.viewport.height)
                            .position(x: shown.viewport.midX, y: shown.viewport.midY)
                    }
                    .id(request.id)
                    .transition(.opacity)
                    .onAppear { jump.markReached(request.id) }
            }
        }
        .animation(.easeOut(duration: 0.25), value: jump.request?.id)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: page) { _, page in jump.cancelIfStale(page: page, selection: selection) }
        .onChange(of: selection) { _, selection in jump.cancelIfStale(page: page, selection: selection) }
        .onChange(of: inspectorShown) { _, shown in if !shown { jump.cancel() } }
    }

    /// The control's frame and the inspector viewport it is clipped to, once most of the control is visible.
    private func visibleFrames(for request: PaletteJumpModel.Request,
                        in geometry: GeometryProxy) -> (target: CGRect, viewport: CGRect)? {
        guard request.page == page, let anchor = anchors[.control(request.destination)] else { return nil }
        let bounds = CGRect(origin: .zero, size: geometry.size)
        let viewport = anchors[.viewport(.inspector)].map { geometry[$0].intersection(bounds) } ?? bounds
        let target = geometry[anchor].insetBy(dx: -3, dy: -3)
        let visible = target.intersection(viewport)
        // A control taller than a small inspector counts as shown when it fills most of the inspector.
        let needed = min(target.height, viewport.height) * 0.8
        guard !visible.isNull, visible.width > 0, visible.height >= needed else { return nil }
        return (target, viewport)
    }
}

@MainActor
extension Workspace {
    /// Opens the tab and inspector disclosure for a registered `LuttySectionRegistry` section ID
    /// (such as `"picture.depth"` or `"picture.retouch"`), leaving full screen and revealing the inspector if needed.
    /// `"timeline"` (`EditSummarySection.timeline`) is not an inspector disclosure: it reveals the shared
    /// tray's timeline lanes instead, on an editing (stage) tab.
    func openInspectorSection(_ sectionID: String) {
        OptionTooltips.dismissAll()
        if sectionID == "timeline" {
            if !WorkspaceSurface.stagePages.contains(page.automationName) {
                // Switching tabs leaves full screen through `page`'s didSet, as switching does for a palette jump.
                page = .media
            } else if previewFullscreen {
                leavePreviewFullscreen()
            }
            showLayoutRegion(.lanes)
            AccessibilityNotification.Announcement("Timeline").post()
            return
        }
        if sectionID == "export.deliver" {
            // UX-097: retired bottom Deliver section aliases to Export's pinned primary action header.
            let plan = WorkspaceNavigationReducer.paletteJumpPlan(
                currentPage: page.automationName,
                targetPage: Page.export.automationName,
                isFullscreen: previewFullscreen,
                inspectorShown: layout.isShown(.inspector),
                inspectorAutoRevealed: inspectorAutoRevealed
            )
            if plan.shouldSwitchPage { page = .export }
            if plan.shouldLeaveFullscreen { leavePreviewFullscreen() }
            if !layout.isShown(.inspector) { showLayoutRegion(.inspector) }
            AccessibilityNotification.Announcement("Export").post()
            return
        }
        guard let target = LuttySectionRegistry.page(for: sectionID) else { return }
        let plan = WorkspaceNavigationReducer.paletteJumpPlan(
            currentPage: page.automationName,
            targetPage: target.automationName,
            isFullscreen: previewFullscreen,
            inspectorShown: layout.isShown(.inspector),
            inspectorAutoRevealed: inspectorAutoRevealed
        )
        if sectionID.hasPrefix("record.composite.") {
            openCompositeTab()
        } else if sectionID.hasPrefix("unify.") {
            openUnifyTab()
        } else {
            if sectionID.hasPrefix("settings."),
               case .settings(let section) = LuttySectionRegistry.entry(sectionID)?.scope {
                requestedSettingsSection = section
            }
            if plan.shouldSwitchPage { page = target }
        }
        if plan.shouldLeaveFullscreen { leavePreviewFullscreen() }
        // Check after switching pages so leaving auto-revealed Settings never closes the Inspector on the destination.
        if !layout.isShown(.inspector) { showLayoutRegion(.inspector) }
        if sectionID == "picture.retouch" {
            beginRetouch()
        } else {
            LuttySectionRegistry.open(sectionID)
            if sectionID == "picture.depth" {
                AccessibilityNotification.Announcement("Depth Effects").post()
            }
        }
    }
}

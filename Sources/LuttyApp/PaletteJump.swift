import LuttyCore
import SwiftUI

// Command palette Stage 2: jumping to a named control or Settings section. The palette opens the control's tab,
// the panel that owns the control opens its disclosure, the inspector scrolls the control into view, and a short
// highlight marks it. Nothing here edits media, settings or tutorial progress.

extension PaletteDestination {
    /// The tab that holds the control.
    var page: Page? {
        switch self {
        case .stabilisation: .videoEffects
        case .mediaMoments: .video
        default: Page.allCases.first { $0.automationName == pageName }
        }
    }

    var settingsSection: SettingsSection? {
        switch self {
        // The destination ids predate the Settings inspector's sections and stay stable for saved usage counts.
        case .keyboardSettings: .shortcuts
        case .toolSettings: .editing
        case .appearanceSettings: .interface
        case .modelsSettings: .models
        case .generationSettings: .ai
        case .privacySettings: .privacy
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
        case .privacy: .privacySettings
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
        case .tonalRGB, .shotMatch, .personalAuto: "styles.controls"
        case .sourceAuto: "styles.source"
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
        case .batchExport: "batch.export" // Aliased to unified Export (selected scope) in openInspectorSection (Plan 116)
        case .generationJobs: "generation.jobs"
        case .workflowSteps: "workflows.workflow"
        case .workflowGraph: "workflows.workflow"
        case .workflowLastRun: "workflows.lastRun"
        // Enhance's settings, which Enhance's own link opens through this jump.
        case .toolSettings: "settings.editing.enhance"
        default: Self.styleSliders.contains(self) ? "styles.controls" : nil
        }
    }

    /// The section to open while one mask is open on Styles. Its sliders have their own section there.
    func sectionID(insideMask: Bool) -> String? {
        insideMask && sectionID == "styles.controls" ? "styles.mask.controls" : sectionID
    }

    /// Whether the control belongs to the whole picture, so a jump to it leaves the open mask first.
    var leavesMask: Bool {
        switch self {
        case .styleLayers, .shotMatch, .sourceAuto, .personalAuto, .vignette: true
        default: false
        }
    }

    /// The `LuttySectionRegistry` nested group inside `sectionID`, if any. Opened alongside `sectionID` on a jump.
    var groupID: String? {
        switch self {
        case .exposure, .brilliance, .contrast, .highlights, .shadows, .blackPoint: "styles.controls.light"
        case .saturation, .vibrance, .warmth, .tint: "styles.controls.color"
        case .tonalRGB: "styles.controls.rgb"
        case .sourceAuto: "styles.source.advanced"
        case .definition, .noiseReduction, .sharpness, .vignette: "styles.controls.detail"
        case .folderEnhance, .folderAnalyze: "media.library.settings"
        case .mediaFilter: "media.search.moreFilters"
        case .cropScale, .safeZoneGuide: "picture.crop.guides"
        case .lensCorrection: "picture.perspective.lens"
        case .audioEqualizer: "audio.equalizer.bands"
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
    case settingRow(String)
}

/// Shared focus and per-setting jump bus bridging `⌘F` in Settings, Settings search, and Command Palette (`UX-119`, `UX-126`).
@MainActor
final class LuttySettingsFocusBus: ObservableObject {
    static let shared = LuttySettingsFocusBus()

    @Published var focusSearchSerial: Int = 0
    @Published private(set) var pendingSearchFocus: Bool = false
    @Published var pendingSettingKey: String? = nil
    @Published private(set) var pendingSettingJumpSerial: Int = 0
    @Published var requestedHelpTopicID: String? = nil
    @Published var requestedHelpQuery: String? = nil
    @Published private(set) var requestedHelpQuerySerial: Int = 0

    // Shared Settings pinned-header & search filter state between `WorkspacePane` and `LuttySettingsPanel`.
    @Published var settingsSearch: String = ""
    @Published var changedOnly: Bool = false
    @Published var settingsBanner: SettingsNotice?
    @Published var includeSettingsExporter: Bool = false
    @Published var includeSettingsImporter: Bool = false
    @Published var confirmingResetAllSettings: Bool = false

    private init() {}

    func focusSearch() {
        pendingSearchFocus = true
        focusSearchSerial &+= 1
    }

    func consumeSearchFocus() -> Bool {
        guard pendingSearchFocus else { return false }
        pendingSearchFocus = false
        return true
    }

    func clearSearchFilter() {
        if !settingsSearch.isEmpty { settingsSearch = "" }
        if changedOnly { changedOnly = false }
    }

    func jumpToSetting(_ key: String) {
        pendingSettingKey = key
        pendingSettingJumpSerial &+= 1
    }

    func requestSettingJump(_ key: String) {
        jumpToSetting(key)
    }

    func clearPendingSettingJump(matching key: String? = nil) {
        if let key {
            if pendingSettingKey == key { pendingSettingKey = nil }
        } else {
            pendingSettingKey = nil
        }
    }

    func openHelpTopic(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        requestedHelpQuery = trimmed
        requestedHelpQuerySerial &+= 1
        LuttySectionRegistry.open("help.search")
    }
}

private struct PaletteSettingTargetModifier: ViewModifier {
    let key: String
    @Environment(\.paletteJump) private var paletteJump

    func body(content: Content) -> some View {
        if let paletteJump {
            PaletteSettingTargetObserved(key: key, jump: paletteJump, content: content)
        } else {
            content.id(PaletteScrollID.settingRow(key))
        }
    }
}

private struct PaletteSettingTargetObserved<TargetContent: View>: View {
    let key: String
    @ObservedObject var jump: PaletteJumpModel
    let content: TargetContent

    var body: some View {
        let highlighted = jump.highlightedSettingKey == key
        content
            .id(PaletteScrollID.settingRow(key))
            .overlay {
                if highlighted {
                    RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                        .fill(LuttyTheme.accent.opacity(0.14))
                        .overlay { RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius).strokeBorder(LuttyTheme.accent, lineWidth: 2) }
                        .padding(-3)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .id(jump.settingRequest?.id)
                        .transition(.opacity)
                        .onAppear { jump.markSettingReached(key) }
                }
            }
            .onChange(of: jump.settingRequest?.id, initial: true) { _, _ in
                if jump.highlightedSettingKey == key {
                    jump.markSettingReached(key)
                }
            }
            .animation(.easeOut(duration: 0.25), value: highlighted)
    }
}

extension View {
    /// Marks a Settings row for per-setting palette and search jumps (`UX-126`): attaches a stable
    /// `PaletteScrollID.settingRow(key)` scroll identifier and draws the standard highlight pulse ring
    /// while `paletteJump.highlightedSettingKey == key`.
    func paletteSettingTarget(_ key: String) -> some View {
        modifier(PaletteSettingTargetModifier(key: key))
    }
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

    struct SettingRequest: Equatable {
        let id: Int
        let key: String
        let title: String
    }

    static let findTimeout: Duration = .milliseconds(2500)
    static let highlightDuration: Duration = .milliseconds(1600)

    @Published private(set) var request: Request?
    /// True once the control is on screen and highlighted. Scrolling stops then.
    @Published private(set) var reached = false
    /// Active per-setting row jump request (`UX-126`).
    @Published private(set) var settingRequest: SettingRequest?
    /// The setting key currently displaying its highlight pulse ring (`View.paletteSettingTarget`).
    @Published var highlightedSettingKey: String?
    private(set) var settingReached = false
    private var serial = 0
    private var expiry: Task<Void, Never>?

    func begin(_ destination: PaletteDestination, page: Page, selection: URL?, insideMask: Bool = false) {
        serial += 1
        reached = false
        settingRequest = nil
        highlightedSettingKey = nil
        settingReached = false
        request = Request(id: serial, destination: destination, page: page,
                          selection: destination.followsSelection ? selection : nil)
        if let section = destination.sectionID(insideMask: insideMask) { LuttySectionRegistry.open(section) }
        if let group = destination.groupID { LuttySectionRegistry.open(group) }
        expire(serial, after: Self.findTimeout, found: false)
    }

    func beginSetting(key: String, title: String) {
        serial += 1
        request = nil
        reached = false
        settingReached = false
        settingRequest = SettingRequest(id: serial, key: key, title: title)
        highlightedSettingKey = key
        expireSetting(serial, after: Self.findTimeout, found: false)
    }

    func markReached(_ id: Int) {
        guard let request, request.id == id, !reached else { return }
        reached = true
        luttyAnnounce(request.destination.title)
        expire(id, after: Self.highlightDuration, found: true)
    }

    func markSettingReached(_ key: String) {
        guard let settingRequest, settingRequest.key == key, !settingReached else { return }
        settingReached = true
        luttyAnnounce(settingRequest.title)
        expireSetting(settingRequest.id, after: Self.highlightDuration, found: true)
    }

    /// Ends the jump when the user moves elsewhere before it finishes.
    func cancelIfStale(page: Page, selection: URL?) {
        if let request {
            if request.page != page || (request.destination.followsSelection && request.selection != selection) {
                cancel()
            }
            return
        }
        if settingRequest != nil && page != .settings {
            cancel()
        }
    }

    func cancel() {
        expiry?.cancel()
        expiry = nil
        request = nil
        reached = false
        if let key = settingRequest?.key {
            LuttySettingsFocusBus.shared.clearPendingSettingJump(matching: key)
        }
        settingRequest = nil
        highlightedSettingKey = nil
        settingReached = false
    }

    private func expire(_ id: Int, after delay: Duration, found: Bool) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, let request = self.request, request.id == id else { return }
            if !found && !self.reached {
                let message: String = "\(request.page.rawValue) is open. \(request.destination.title) could not be shown."
                luttyAnnounce(message)
            }
            self.expiry = nil
            self.request = nil
            self.reached = false
        }
    }

    private func expireSetting(_ id: Int, after delay: Duration, found: Bool) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, let settingRequest = self.settingRequest, settingRequest.id == id else { return }
            if !found && !self.settingReached {
                let message = "Settings is open. \(settingRequest.title) could not be shown."
                luttyAnnounce(message)
            }
            self.expiry = nil
            self.settingRequest = nil
            self.highlightedSettingKey = nil
            self.settingReached = false
            LuttySettingsFocusBus.shared.clearPendingSettingJump(matching: settingRequest.key)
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
        content
            .task(id: jump.request?.id) {
                await follow()
            }
            .task(id: jump.settingRequest?.id) {
                await followSetting()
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

    @MainActor
    private func followSetting() async {
        guard let settingRequest = jump.settingRequest else { return }
        let id = settingRequest.id
        let key = settingRequest.key
        for delay in Self.attempts {
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard !Task.isCancelled, jump.settingRequest?.id == id, !jump.settingReached else { return }
            proxy.scrollTo(PaletteScrollID.settingRow(key), anchor: .center)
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
                RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                    .fill(LuttyTheme.accent.opacity(0.14))
                    .overlay { RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius).strokeBorder(LuttyTheme.accent, lineWidth: 2) }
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
    /// Media's other sections are not in Cull's inspector, so going to one of them leaves Cull.
    func leaveCull(toShow sectionID: String) {
        guard LuttySectionRegistry.page(for: sectionID) == .media else { return }
        let inCollections = sectionID.hasPrefix("media.collections.")
        if collectionsLoaded, collections.isOpen, !inCollections {
            collections.close()
        }
        let inClips = sectionID.hasPrefix("media.clips.")
        if clipsLoaded, clips.isOpen, !inClips {
            clips.close()
        }
        let inCull = ["media.cull", "media.cull.options", "media.info", "media.info.technical", "media.missing"]
        if cull.isCullMode, !inCull.contains(sectionID) {
            setCullMode(false)
        }
    }

    /// Opens the tab and inspector disclosure for a registered `LuttySectionRegistry` section ID
    /// (such as `"picture.depth"` or `"picture.retouch"`), leaving full screen and revealing the inspector if needed.
    /// `"timeline"` (`EditSummarySection.timeline`) is not an inspector disclosure: it reveals the shared
    /// tray's timeline lanes instead, on an editing (stage) tab.
    func openInspectorSection(_ rawSectionID: String) {
        OptionTooltips.dismissAll()
        let sectionID: String = {
            switch activeProject?.kind {
            case .reel:
                switch rawSectionID {
                case "export.queue": return "export.reel.queue"
                case "export.notes": return "export.reel.notes"
                case "export.presets": return "export.reel.format"
                default: return rawSectionID
                }
            case .composite:
                switch rawSectionID {
                case "export.queue": return "export.composite.queue"
                case "export.notes": return "export.composite.notes"
                case "export.presets": return "export.composite.output"
                default: return rawSectionID
                }
            default:
                return rawSectionID
            }
        }()
        if sectionID == "timeline" {
            if activeTabPolicy.isVisible(.video), isVideo {
                page = .video
            } else if !WorkspaceSurface.stagePages.contains(page.automationName) {
                // Switching tabs leaves full screen through `page`'s didSet, as switching does for a palette jump.
                page = .media
            } else if previewFullscreen {
                leavePreviewFullscreen()
            }
            showLayoutRegion(.lanes)
            luttyAnnounce("Timeline")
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
            luttyAnnounce("Export")
            return
        }
        // Plan 116 / 117: backwards-compatible section aliases for retired Batch, Workflows, and Export sections.
        if sectionID == "batch.export" || sectionID == "batch.export.frameProcessing" {
            guard activeTabPolicy.isPageAllowed(Page.export.automationName) else { return }
            let plan = WorkspaceNavigationReducer.paletteJumpPlan(
                currentPage: page.automationName,
                targetPage: Page.export.automationName,
                isFullscreen: previewFullscreen,
                inspectorShown: layout.isShown(.inspector),
                inspectorAutoRevealed: inspectorAutoRevealed
            )
            // For this export only, as the selection bar's Export does.
            if !batchSelection.isEmpty { useExportScopeOnce(.selected) }
            if plan.shouldSwitchPage { page = .export }
            if plan.shouldLeaveFullscreen { leavePreviewFullscreen() }
            if !layout.isShown(.inspector) { showLayoutRegion(.inspector) }
            if sectionID == "batch.export.frameProcessing" {
                LuttySectionRegistry.open("export.settings")
                LuttySectionRegistry.open("export.settings.frameProcessing")
            } else {
                LuttySectionRegistry.open("export.presets")
            }
            luttyAnnounce("Export")
            return
        }
        if sectionID == "batch.selection" || sectionID == "batch.selection.arrange" {
            showLayoutRegion(.selector)
            if page != .batch && page != .media {
                openInspectorSection("media.selection")
            }
            luttyAnnounce("Selection")
            return
        }
        if sectionID == "batch.match" || sectionID == "batch.audio" {
            batchApplyKind = .match
            tutorials.perform(.applyKind(.match))
            batchMatchSubMode = sectionID == "batch.audio" ? .audio : .colour
            openInspectorSection("batch.apply")
            return
        }
        if sectionID == "workflows.run" {
            openInspectorSection("workflows.workflow")
            return
        }
        if sectionID == "export.presets.checks" {
            openInspectorSection("export.preflight")
            return
        }
        if sectionID == "export.settings.carousel" {
            batchExportMode = .carousel
            tutorials.perform(.exportCarousel)
            openInspectorSection("export.carousel")
            return
        }
        guard let target = LuttySectionRegistry.page(for: sectionID),
              activeTabPolicy.isPageAllowed(target.automationName) else { return }
        leaveCull(toShow: sectionID)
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
            if sectionID.hasPrefix("settings.") {
                if case .settings(let section) = LuttySectionRegistry.entry(sectionID)?.scope {
                    requestedSettingsSection = section
                } else if sectionID.hasPrefix("settings.privacy.") {
                    requestedSettingsSection = .privacy
                }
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
                luttyAnnounce("Depth Effects")
            }
        }
    }

    /// Opens Settings at a specific `SettingsRegistry` key, expands its owning disclosure, scrolls to the row,
    /// and flashes the highlight ring (`UX-126`). Never commits edits and never cancels a running tutorial.
    func beginSettingJump(_ key: String) {
        OptionTooltips.dismissAll()
        let descriptor = SettingsRegistry.descriptor(for: key)
        let target = Self.settingsDestination(for: key, descriptor: descriptor)
        let plan = WorkspaceNavigationReducer.paletteJumpPlan(
            currentPage: page.automationName,
            targetPage: Page.settings.automationName,
            isFullscreen: previewFullscreen,
            inspectorShown: layout.isShown(.inspector),
            inspectorAutoRevealed: inspectorAutoRevealed
        )
        requestedSettingsSection = target.section
        if plan.shouldSwitchPage { page = .settings }
        if plan.shouldLeaveFullscreen { leavePreviewFullscreen() }
        if !layout.isShown(.inspector) { showLayoutRegion(.inspector) }
        if let disclosureID = target.disclosureID {
            LuttySectionRegistry.open(disclosureID)
        }
        paletteJump.beginSetting(key: key, title: descriptor?.title ?? key)
        LuttySettingsFocusBus.shared.requestSettingJump(key)
    }

    /// Maps a `SettingsRegistry` key and descriptor to its owning `SettingsSection` and `LuttySectionRegistry`
    /// disclosure ID so per-setting jumps always open the exact disclosure that hosts the row.
    static func settingsDestination(
        for key: String,
        descriptor: SettingDescriptor? = nil
    ) -> (section: SettingsSection, disclosureID: String?) {
        let descriptor = descriptor ?? SettingsRegistry.descriptor(for: key)
        if key.hasPrefix("general.") {
            return (.interface, "settings.interface.general")
        }
        if key.hasPrefix("camera.") {
            return (.interface, "settings.interface.camera")
        }
        if key.hasPrefix("record.menuBar.") {
            return (.interface, "settings.interface.menuBar")
        }
        if key.hasPrefix("appearance.tooltips.") {
            return (.interface, "settings.ui.tooltips")
        }
        if key == StopCueChoice.settingKey {
            return (.shortcuts, "settings.keys.recordCues")
        }
        if key.hasPrefix("appearance.layout.") || key == MediaOpeningZoom.settingKey {
            return (.interface, "settings.ui.layout")
        }
        if key.hasPrefix("appearance.viewer.") {
            return (.interface, "settings.interface.advanced")
        }
        if key == "appearance.tips.enabled" {
            return (.interface, "settings.interface.general")
        }
        if key.hasPrefix("appearance.") {
            return (.interface, "settings.ui.appearance")
        }
        if key == "tools.developerMode" {
            return (.editing, "settings.editing.advanced")
        }
        if key.hasPrefix("editing.enhance.") {
            return (.editing, "settings.editing.enhance")
        }
        if key == "editing.stylePreviewDelay" || key.hasPrefix("editing.styleAuto.") {
            return (.editing, "settings.editing.styles")
        }
        if key.hasPrefix("editing.brush.") || key.hasPrefix("editing.retouch.") {
            return (.editing, "settings.editing.brushes")
        }
        if key.hasPrefix("editing.shotMatch.") {
            return (.editing, "settings.editing.shotMatch")
        }
        if key.hasPrefix("media.placeNames.") {
            return (.privacy, "settings.privacy.network")
        }
        if key.hasPrefix("export.") {
            return (.editing, "settings.editing.export")
        }
        if key == "tools.ffmpegPath" || key == "tools.ffprobePath" {
            return (.editing, "settings.editing.advanced")
        }
        if key == "cache.preview.maxMB" || key == "cache.mkv.maxMB" {
            return (.interface, "settings.interface.advanced")
        }
        if key.hasPrefix("editing.crop.") || key.hasPrefix("editing.timeline.") || key.hasPrefix("timeline.")
            || key.hasPrefix("text.") || key.hasPrefix("editing.history.") {
            return (.editing, "settings.editing.advanced")
        }
        if key == "cache.analysis.maxMB" {
            return (.models, "settings.models.storage")
        }
        if key.hasPrefix("models.") {
            return (.models, "settings.models.performance")
        }
        if key == "ai.cloud.enabled" || key == "ai.openRouter.credentialSource" {
            return (.ai, "settings.ai.account")
        }
        if key.hasPrefix("ai.") {
            return (.ai, "settings.ai.search")
        }
        if key.hasPrefix("privacy.") {
            return (.privacy, "settings.privacy.network")
        }
        if key.hasPrefix("keyboard.") || key.hasPrefix("shortcuts.") {
            return (.shortcuts, "settings.keys.search")
        }

        guard let descriptor else {
            return (.interface, nil)
        }
        let isAdvanced = descriptor.flags.contains(.advanced)
        switch descriptor.section {
        case .general:
            return (.interface, "settings.interface.general")
        case .appearance:
            return (.interface, isAdvanced ? "settings.interface.advanced" : "settings.ui.appearance")
        case .media:
            return (.privacy, "settings.privacy.network")
        case .editing, .audio, .record, .unify:
            return (.editing, isAdvanced ? "settings.editing.advanced" : "settings.editing.enhance")
        case .export:
            return (.editing, "settings.editing.export")
        case .tools:
            return (.editing, "settings.editing.advanced")
        case .models:
            return (.models, "settings.models.performance")
        case .ai:
            return (.ai, "settings.ai.search")
        case .privacy:
            return (.privacy, "settings.privacy.network")
        case .keyboard:
            return (.shortcuts, "settings.keys.search")
        case .advanced:
            return key.hasPrefix("appearance.")
                ? (.interface, "settings.interface.advanced")
                : (.editing, "settings.editing.advanced")
        }
    }
}

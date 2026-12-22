import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyRecord

/// The Settings inspector's sections. Each holds collapsible subsections (`LuttyDisclosure`).
enum SettingsSection: String, CaseIterable, Identifiable {
    case interface = "Interface"
    case editing = "Editing"
    case models = "Models"
    case ai = "Cloud AI"
    case privacy = "Privacy"
    case shortcuts = "Shortcuts"

    var id: Self { self }

    /// Stable suffix for `lutty.settings.section.*` accessibility identifiers (preserved across label updates).
    var identifierKey: String {
        switch self {
        case .interface: "interface"
        case .editing: "editing"
        case .models: "models"
        case .ai: "ai"
        case .privacy: "privacy"
        case .shortcuts: "shortcuts"
        }
    }

    /// Concise single-row tab label fitting inside 368 pt inspector width without wrapping (`DESIGN-GUIDE.md §5.6`, DG-08):
    /// `Interface · Edit · Models · AI · Privacy · Keys`.
    var word: String {
        switch self {
        case .interface: "Interface"
        case .editing: "Edit"
        case .models: "Models"
        case .ai: "AI"
        case .privacy: "Privacy"
        case .shortcuts: "Keys"
        }
    }

    /// Full glossary name read aloud by VoiceOver, matched by search/palette, and shown in scope tooltips (`UX-120`).
    var title: String {
        switch self {
        case .interface: "Interface"
        case .editing: "Editing"
        case .models: "On-Device Models"
        case .ai: "Cloud AI"
        case .privacy: "Privacy"
        case .shortcuts: "Shortcuts"
        }
    }

    var detail: String {
        switch self {
        case .interface: "Theme, startup, tooltips and workspace layout."
        case .editing: "Enhance, style previews, brush defaults, Shot Match, Remembered Tweaks, export and advanced tools."
        case .models: "On-device models: downloads, storage, performance and licences."
        case .ai: "Turn Cloud AI on, add your OpenRouter key, set a spending limit and choose models."
        case .privacy: "Network services, Cloud AI toggle, place names and macOS system permissions."
        case .shortcuts: "Filter, record, import, export and print keyboard shortcuts."
        }
    }

    var icon: String {
        switch self {
        case .interface: "macwindow"
        case .editing: "slider.horizontal.3"
        case .models: "cpu"
        case .ai: "cloud"
        case .privacy: "hand.raised"
        case .shortcuts: "keyboard"
        }
    }
}

/// A result or a failure shown at the top of Settings.
struct SettingsNotice: Equatable {
    let text: String
    let severity: LuttyNoticeSeverity

    static func done(_ text: String) -> SettingsNotice { SettingsNotice(text: text, severity: .info) }

    /// Nil when the person cancelled.
    static func failed(_ doing: String, unaffected: String? = nil, _ error: any Error) -> SettingsNotice? {
        guard !FailureText.isCancellation(error) else { return nil }
        return SettingsNotice(text: FailureText(doing: doing, unaffected: unaffected, error: error).text, severity: .error)
    }
}

/// What stops Lutty reading its settings file, if anything.
@MainActor
private final class SettingsFileStatus: ObservableObject {
    @Published private(set) var problem = SettingsStore.shared.loadError

    func check() {
        let found = SettingsStore.shared.loadError
        if problem != found { problem = found }
    }
}

/// Pinned Settings header hoisted above `inspectorScroll` in `WorkspacePane` so the search bar, `Changed only`
/// toggle, backup/reset menu, and wrapping 2-row section switcher stay fixed while scrolling long sections (`B-M3`).
struct LuttySettingsPinnedHeader: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var settingsFile = SettingsFileStatus()
    @ObservedObject private var settings = LuttySettings.shared
    @ObservedObject private var focusBus = LuttySettingsFocusBus.shared
    @FocusState private var isSettingsSearchFocused: Bool

    var body: some View {
        let currentSection = workspace.activeSettingsSection
        let overrideCount = settings.allOverriddenKeys.count
        let changedOnlyActive = focusBus.changedOnly && settings.hasAnyOverrides
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                LuttySearchField(
                    "Search settings",
                    text: $focusBus.settingsSearch,
                    accessibilityIdentifier: "lutty.settings.search",
                    focusBinding: $isSettingsSearchFocused
                )
                .optionTooltip(
                    "Search Settings",
                    detail: "Search across all settings. Changes apply immediately; edits to media are separate and undoable."
                )

                Menu {
                    if settings.hasAnyOverrides {
                        Button {
                            focusBus.changedOnly.toggle()
                        } label: {
                            let label = "Changed Only (\(overrideCount))"
                            if changedOnlyActive {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                        .accessibilityIdentifier("lutty.settings.changedOnly")
                        Divider()
                    }
                    Button("Export Settings…") {
                        focusBus.includeSettingsExporter = true
                    }
                    .help("Saves every setting to a file. Shortcuts have their own file, in Shortcut Profile.")
                    Button("Import Settings…") {
                        focusBus.includeSettingsImporter = true
                    }
                    Divider()
                    Button("Shortcut Profile…") {
                        focusBus.clearSearchFilter()
                        workspace.requestedSettingsSection = .shortcuts
                        LuttySectionRegistry.open("settings.keys.search")
                    }
                    Button("Remembered Tweaks…") {
                        focusBus.clearSearchFilter()
                        workspace.requestedSettingsSection = .editing
                        LuttySectionRegistry.open("settings.editing.myAuto")
                    }
                    Divider()
                    Button("Reset All Settings…", role: .destructive) {
                        focusBus.confirmingResetAllSettings = true
                    }
                    .disabled(!settings.hasAnyOverrides)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "ellipsis")
                            .foregroundStyle(changedOnlyActive ? LuttyTheme.accent : LuttyTheme.primary)
                        if changedOnlyActive {
                            Text("\(overrideCount)")
                                .font(LuttyTheme.microFont.weight(.semibold).monospacedDigit())
                                .foregroundStyle(LuttyTheme.accent)
                        }
                    }
                    .padding(.horizontal, changedOnlyActive ? 7 : 0)
                    .frame(minWidth: LuttyTheme.actionMinSize, minHeight: LuttyTheme.actionMinSize)
                    .background { LuttyTheme.optionSurface(selected: changedOnlyActive) }
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(changedOnlyActive ? "Settings menu, Changed only active (\(overrideCount))" : "Settings Backup & Reset")
                .accessibilityIdentifier("lutty.settings.menu")
                .optionTooltip(
                    "Settings Options",
                    detail: changedOnlyActive
                        ? "Filtering to \(overrideCount) changed setting\(overrideCount == 1 ? "" : "s"). Export, import, or reset settings."
                        : "Filter to changed settings, export, import, or reset settings."
                )
            }

            // Single-row Quiet Segmented Track (`DESIGN-GUIDE.md §5.6`, Option 1 — zero wrapping, zero focus rings).
            SettingsSectionSegmentedTrack(current: currentSection) { next in
                focusBus.clearSearchFilter()
                workspace.requestedSettingsSection = next
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Settings sections")
            .accessibilityIdentifier("lutty.settings.sections")
            .paletteAnchor(PaletteDestination.settings(currentSection))
            .paletteScrollContainer(.settingsSections)

            if let problem = settingsFile.problem {
                LuttyBanner(
                    severity: .error,
                    title: "Couldn’t read your settings",
                    message: problem,
                    actionTitle: "Show in Finder",
                    action: { NSWorkspace.shared.activateFileViewerSelecting([SettingsStore.shared.fileURL]) },
                    dismissal: .whileTrue("Clears when the settings file can be read.")
                )
                .accessibilityIdentifier("lutty.settings.fileProblem")
            }
            if let banner = focusBus.settingsBanner {
                LuttyBanner(
                    severity: banner.severity,
                    message: banner.text,
                    dismissal: .dismiss { focusBus.settingsBanner = nil }
                )
            }
        }
        .onAppear {
            settingsFile.check()
            if focusBus.consumeSearchFocus() {
                isSettingsSearchFocused = true
            }
        }
        // The person may have just moved the file in the Finder.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            settingsFile.check()
        }
        .onChange(of: focusBus.pendingSearchFocus) { _, pending in
            if pending, focusBus.consumeSearchFocus() {
                isSettingsSearchFocused = true
            }
        }
        .onReceive(focusBus.$focusSearchSerial.dropFirst()) { _ in
            _ = focusBus.consumeSearchFocus()
            isSettingsSearchFocused = true
        }
    }
}

/// Locked Option 1 Settings tab bar (`DESIGN-GUIDE.md §5.6`, `Plan 131`): single-row recessed segmented track with
/// concise icon + label tabs (`Interface · Edit · Models · AI · Privacy · Keys`), active Settings silver accent
/// indicator, zero wrapping, and automatic compact fallback at narrow inspector widths.
private struct SettingsSectionSegmentedTrack: View {
    let current: SettingsSection
    let select: (SettingsSection) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            SettingsSegmentTrackLayout(spacing: 2) {
                ForEach(SettingsSection.allCases) { section in
                    SettingsSectionSegmentButton(
                        section: section,
                        isSelected: section == current,
                        showsIcon: true,
                        action: { select(section) }
                    )
                }
            }
            SettingsSegmentTrackLayout(spacing: 2) {
                ForEach(SettingsSection.allCases) { section in
                    SettingsSectionSegmentButton(
                        section: section,
                        isSelected: section == current,
                        showsIcon: false,
                        action: { select(section) }
                    )
                }
            }
        }
        .padding(3)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(LuttyTheme.canvas)
        }
    }
}

/// Gives each Settings segment its natural ideal width plus an equal share of any surplus track width so longer labels
/// (`Interface`) and short labels (`AI`) sit side-by-side with crisp leading icons without truncation.
private struct SettingsSegmentTrackLayout: Layout {
    var spacing: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let idealSizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let totalSpacing = spacing * CGFloat(max(0, subviews.count - 1))
        let naturalWidth = idealSizes.reduce(0) { $0 + $1.width } + totalSpacing
        let height = idealSizes.map(\.height).max() ?? 26
        if let proposedWidth = proposal.width, proposedWidth.isFinite {
            return CGSize(width: max(naturalWidth, proposedWidth), height: height)
        }
        return CGSize(width: naturalWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty, bounds.width.isFinite, bounds.height.isFinite else { return }
        let idealSizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let totalSpacing = spacing * CGFloat(max(0, subviews.count - 1))
        let naturalWidth = idealSizes.reduce(0) { $0 + $1.width } + totalSpacing
        let extra = max(0, bounds.width - naturalWidth) / CGFloat(subviews.count)
        var x = bounds.minX
        for (index, subview) in subviews.enumerated() {
            let width = idealSizes[index].width + extra
            subview.place(
                at: CGPoint(x: x, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: width, height: bounds.height)
            )
            x += width + spacing
        }
    }
}

private struct SettingsSectionSegmentButton: View {
    let section: SettingsSection
    let isSelected: Bool
    var showsIcon: Bool = true
    let action: () -> Void

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast
    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        let accent = LuttyTheme.railAccent(for: .settings)
        let emphasise = differentiateWithoutColor || contrast == .increased
        Button(action: action) {
            HStack(spacing: 2.5) {
                if showsIcon {
                    Image(systemName: section.icon)
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(
                            isSelected
                                ? (emphasise ? LuttyTheme.primary : accent)
                                : (hover.isHovered ? LuttyTheme.primary.opacity(0.85) : LuttyTheme.secondary)
                        )
                        .accessibilityHidden(true)
                }
                Text(section.word)
                    .font(LuttyTheme.captionFont.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? LuttyTheme.primary : (hover.isHovered ? LuttyTheme.primary : LuttyTheme.secondary))
                    .lineLimit(1)
                    .allowsTightening(true)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 26)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(LuttyTheme.elevated)
                        .overlay {
                            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                .strokeBorder(emphasise ? LuttyTheme.primary : accent.opacity(0.28), lineWidth: emphasise ? 1.5 : 1)
                        }
                } else if hover.isHovered {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(LuttyTheme.surface.opacity(0.65))
                }
            }
            .overlay(alignment: .bottom) {
                if isSelected {
                    Capsule()
                        .fill(emphasise ? LuttyTheme.primary : accent)
                        .frame(height: emphasise ? 2.5 : 2)
                        .padding(.horizontal, 6)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(section.title)
        .accessibilityValue(isSelected ? "Current section" : "")
        .accessibilityAddTraits(isSelected ? [.isSelected, .isHeader] : [])
        .accessibilityIdentifier("lutty.settings.section." + section.identifierKey)
        .optionTooltip(section.title, detail: section.detail)
    }
}

/// Settings, drawn in the inspector beside the shared preview.
struct LuttySettingsPanel: View {
    @Binding var section: SettingsSection
    /// Supplies the model catalogs and saved choices for AI Generation.
    @ObservedObject var generation: GenerationWorkspace
    /// Saved place names, for the Place Names count and Clear button. Reads never start a lookup.
    @ObservedObject var placeNames: PlaceNameStore
    /// False in capture sessions, which never list models from the network.
    var loadsModels = true
    /// The workspace's layout (`Workspace.layout`): the person's saved layout, or a capture's own copy. Rows read it
    /// live and change it through the shared layout operations (`Workspace.layoutAdapter`).
    let layout: LayoutPreferenceAdapter
    /// Supplies the on-device models controller for Settings › On-Device Models.
    let models: ModelStoreController
    @ObservedObject private var settings = LuttySettings.shared
    @ObservedObject private var focusBus = LuttySettingsFocusBus.shared
    /// Shared workspace for effective-lanes toggle parity, palette jumps, and analysis cache clearing.
    @EnvironmentObject private var workspace: Workspace
    /// The inspector's section tracker, told which subsection the masthead chevron acts on (plan 57).
    @Environment(\.luttySectionTracker) private var sectionTracker
    @Environment(\.luttyCaptureSession) private var captureSession
    @StateObject private var model = Model()

    private struct PendingSectionReset {
        let sectionTitle: String
        let count: Int
        let isShortcuts: Bool
        let perform: () -> Void
    }

    @MainActor
    private final class Model: ObservableObject {
        // Cross-section Settings import preview & scoped reset confirmation (`UX-125`, `B-M4`)
        @Published var pendingSettingsImport: SettingsImportPreview?
        @Published var pendingSectionReset: PendingSectionReset?

        // Shortcuts filter, recording, conflicts & export (UX-123, UX-125)
        @Published var search = ""
        @Published var assignedOnly = true
        @Published var findingByKey = false
        @Published var findKeyChord: ShortcutChord?
        @Published var recording: ShortcutAction?
        @Published var recordingCue: RecordCueAction?
        @Published var physical = false
        @Published var message: SettingsNotice?
        @Published var cueMessage: String?
        @Published var includeImporter = false
        @Published var includeExporter = false
        @Published var includeCheatSheetExporter = false
        @Published var pendingConflict: Assignment?
        @Published var confirmingResetAllShortcuts = false
        @Published var confirmingResetAllCues = false
        /// Groups collapsed during the current shortcut search. A search opens every matching group; this keeps a
        /// group the person closes closed until the search text changes.
        @Published var searchCollapsed: Set<ShortcutAction.Group> = []

        var profileImport: Task<ShortcutProfile, Error>?
        var profileImportRevision = 0
        var settingsImportTask: Task<SettingsImportPreview, Error>?
        var settingsImportRevision = 0
    }

    private struct Assignment {
        let action: ShortcutAction
        let chord: ShortcutChord?
        let display: String
        let conflicts: [ShortcutAction]
    }

    /// Keys explicitly rendered in curated disclosures across Interface, Editing, Models, and AI so any remaining
    /// descriptors added to `SettingsRegistry.all` are rendered automatically in the appropriate Advanced disclosure.
    static let explicitlyPlacedKeys: Set<String> = [
        // Interface › Appearance
        "appearance.theme",
        "appearance.showArt",
        "appearance.notifications.longJobs",
        // Interface › General
        "interface.reopenLastProject",
        DontSaveChoice.settingKey,
        "general.recentFolders.limit",
        ValueScrollChoice.settingKey,
        "appearance.tips.enabled",
        "camera.onConnect",
        "camera.importFolder",
        // Shortcuts › Global Recording Cues
        StopCueChoice.settingKey,
        // Interface › Menu Bar Companion
        "record.menuBar.enabled",
        "record.menuBar.afterCapture",
        "record.menuBar.countdown",
        "record.menuBar.dropAction",
        "record.menuBar.optionClickAction",
        // Interface › Tooltips
        "appearance.tooltips.visibility",
        "appearance.tooltips.delay",
        "appearance.tooltips.duration",
        // Interface › Layout
        "appearance.layout.showInspector",
        "appearance.layout.showLanes",
        "appearance.layout.selector",
        "appearance.layout.fullStripForVideo",
        "appearance.layout.gridFraction",
        "appearance.layout.side",
        "appearance.layout.previewArrangement",
        "appearance.layout.multiPerPage",
        "appearance.layout.multiStyle",
        "appearance.layout.profileGridAspect",
        "appearance.layout.infoOverlayAnchor",
        "appearance.layout.infoOverlayHidden",
        ExpandPreviewChoice.settingKey,
        MediaOpeningZoom.settingKey,
        // Interface › Advanced
        "appearance.viewer.sdrViewingTransform",
        "appearance.viewer.surface",
        "cache.preview.maxMB",
        "cache.mkv.maxMB",
        // Editing › Enhance
        "editing.enhance.stillSteps",
        "editing.enhance.videoSteps",
        // Editing › Styles
        "editing.stylePreviewDelay",
        "editing.styleAuto.method",
        // Editing › Brushes
        "editing.brush.defaultSize",
        "editing.brush.defaultHardness",
        "editing.brush.defaultFeather",
        "editing.retouch.heal.size",
        "editing.retouch.heal.hardness",
        "editing.retouch.heal.opacity",
        "editing.retouch.tone.size",
        "editing.retouch.tone.hardness",
        "editing.retouch.tone.opacity",
        "editing.retouch.detail.size",
        "editing.retouch.detail.hardness",
        "editing.retouch.detail.opacity",
        // Editing › Shot Match
        "editing.shotMatch.defaultMode",
        "editing.shotMatch.skinAwareWhenFacesFound",
        // Editing › Export & Photos
        "export.photosAlbum",
        "export.copyCaptionAfterExport",
        "export.revealInFinderAfterExport",
        ExportLocationChoice.settingKey,
        FirstExportPreset.photoSettingKey,
        FirstExportPreset.videoSettingKey,
        // Editing › Advanced (including folded FFmpeg/FFprobe paths)
        "editing.timeline.rippleDelete",
        "editing.crop.guide",
        "timeline.freezeFrame.defaultSeconds",
        "text.title.defaultDurationSeconds",
        "editing.history.maxEntries",
        "editing.history.coalesceMs",
        "tools.ffmpegPath",
        "tools.ffprobePath",
        "tools.developerMode",
        // On-Device Models › Storage & Performance
        "cache.analysis.maxMB",
        "models.computeUnits",
        "models.pauseOnLowPowerMode",
        "models.removeOlderVersionsAfterUpdate",
        // Cloud AI
        "ai.cloud.enabled",
        "ai.openRouter.credentialSource",
        "ai.generation.defaultMode",
        "ai.generation.stripReferenceMetadata",
        // Privacy › Network & Cloud Services
        "media.placeNames.enabled",
    ]

    static func disclosureDetail(_ base: String?, overrides: Int) -> String? {
        if let base, !base.isEmpty {
            return overrides > 0 ? "\(base) · \(overrides) changed" : base
        }
        return overrides > 0 ? "\(overrides) changed" : nil
    }

    static func formatSeconds(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + " s"
    }

    private var trimmedSettingsQuery: String {
        focusBus.settingsSearch.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isFilteringSettings: Bool {
        !trimmedSettingsQuery.isEmpty || (focusBus.changedOnly && settings.hasAnyOverrides)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
            if isFilteringSettings {
                // section-inventory: header. Cross-section search / Changed-only results replace the section stack while active.
                SettingsSearchView(section: $section, query: trimmedSettingsQuery)
            } else {
                switch section {
                case .interface:
                    SettingsInterfaceSection(
                        layout: layout,
                        onOpenSection: { targetSection, disclosureID in
                            section = targetSection
                            if let disclosureID {
                                LuttySectionRegistry.open(disclosureID)
                            }
                        },
                        onRequestSectionReset: { title, count, perform in
                            requestSectionReset(sectionTitle: title, overriddenCount: count, perform: perform)
                        }
                    )
                case .editing:
                    SettingsEditingSection { title, count, perform in
                        requestSectionReset(sectionTitle: title, overriddenCount: count, perform: perform)
                    }
                case .models:
                    modelsSection
                case .ai:
                    SettingsAISection(
                        generation: generation,
                        loadsModels: loadsModels,
                        onRequestSectionReset: { title, count, perform in
                            requestSectionReset(sectionTitle: title, overriddenCount: count, perform: perform)
                        }
                    )
                case .privacy:
                    privacySection
                case .shortcuts:
                    shortcutsSection
                }
            }
        }
        // Model Licences… and inline prompts' Settings link ask for the On-Device Models section.
        .onReceive(models.$settingsRequested) { requested in
            guard requested else { return }
            models.settingsRequested = false
            focusBus.clearSearchFilter()
            section = .models
        }
        // Programmatic section jumps clear any active search / Changed-only filter (`A-M6`).
        .onReceive(workspace.paletteJump.$request) { request in
            guard request?.destination.settingsSection != nil else { return }
            focusBus.clearSearchFilter()
        }
        .onChange(of: workspace.requestedSettingsSection) { _, target in
            if target != nil { focusBus.clearSearchFilter() }
        }
        // ⌘K setting-row jump switches to the owning section, clears search filter, and opens the disclosure.
        .onReceive(focusBus.$pendingSettingKey) { key in
            guard let key else { return }
            revealSettingKey(key)
        }
        .foregroundStyle(LuttyTheme.primary)
        .onAppear {
            if !captureSession,
               !settings.hasAppliedInitialSettingsSection,
               section == .interface,
               workspace.paletteJump.request == nil,
               focusBus.pendingSettingKey == nil {
                settings.hasAppliedInitialSettingsSection = true
                if let saved = settings.lastSettingsSection,
                   let restored = SettingsSection.allCases.first(where: { $0.identifierKey == saved }) {
                    section = restored
                }
            } else {
                settings.hasAppliedInitialSettingsSection = true
            }
        }
        .onDisappear { cancelRecording() }
        .onChange(of: section) { _, _ in
            cancelRecording()
        }
        .onChange(of: section, initial: true) { _, section in sectionTracker?.settingsSection = section }
        .onChange(of: model.search) { _, _ in model.searchCollapsed = [] }
        .onChange(of: settings.hasAnyOverrides) { _, hasAny in
            if !hasAny && focusBus.changedOnly { focusBus.changedOnly = false }
        }
        // Shortcut profile & cheat-sheet file panels
        .fileImporter(isPresented: $model.includeImporter, allowedContentTypes: [.json]) { result in
            importProfile(result)
        }
        .fileExporter(isPresented: $model.includeExporter, document: ShortcutProfileFile(profile: settings.shortcuts),
                      contentType: .json, defaultFilename: "lutty-shortcuts") { result in
            if case let .failure(error) = result {
                model.message = SettingsNotice.failed("export the shortcuts", unaffected: "Your shortcuts are unchanged.", error)
            }
        }
        .fileExporter(isPresented: $model.includeCheatSheetExporter,
                      document: ShortcutCheatSheetDocument(profile: settings.shortcuts,
                                                           globalCues: globalCueProfile,
                                                           assignedOnly: model.assignedOnly),
                      contentType: .html, defaultFilename: "lutty-shortcuts") { result in
            switch result {
            case .success:
                model.message = .done("Shortcut cheat sheet exported (open in Safari or Preview to print or save as PDF).")
            case .failure(let error):
                model.message = SettingsNotice.failed("export the cheat sheet", error)
            }
        }
        // App settings JSON export & dry-run import (`UX-125`)
        .fileExporter(isPresented: $focusBus.includeSettingsExporter,
                      document: SettingsBackupFile(data: (try? settings.exportSettingsData()) ?? Data("{\"overrides\":{},\"version\":2}".utf8)),
                      contentType: .json, defaultFilename: "lutty-settings") { result in
            switch result {
            case .success:
                focusBus.settingsBanner = .done("Settings exported (shortcuts are exported separately).")
            case .failure(let error):
                focusBus.settingsBanner = SettingsNotice.failed("export the settings", unaffected: "Your settings are unchanged.", error)
            }
        }
        .fileImporter(isPresented: $focusBus.includeSettingsImporter, allowedContentTypes: [.json]) { result in
            loadSettingsImportPreview(result)
        }
        .sheet(item: $model.pendingSettingsImport) { preview in
            SettingsImportPreviewSheet(preview: preview) {
                applyPendingSettingsImport(preview)
            } onCancel: {
                model.pendingSettingsImport = nil
            }
        }
        // Multi-value non-undoable reset confirmations with "Export First…" (`UX-125`, `B-M4`)
        .alert(
            model.pendingSectionReset.map { "Reset \($0.sectionTitle)?" } ?? "Reset Section?",
            isPresented: Binding(
                get: { model.pendingSectionReset != nil },
                set: { if !$0 { model.pendingSectionReset = nil } }
            ),
            presenting: model.pendingSectionReset
        ) { pending in
            Button("Export First…") {
                model.pendingSectionReset = nil
                if pending.isShortcuts {
                    cancelRecording()
                    model.includeExporter = true
                } else {
                    focusBus.includeSettingsExporter = true
                }
            }
            Button("Reset \(pending.sectionTitle)", role: .destructive) {
                model.pendingSectionReset = nil
                pending.perform()
            }
            Button("Cancel", role: .cancel) {
                model.pendingSectionReset = nil
            }
        } message: { pending in
            let noun = pending.isShortcuts ? "custom shortcut" : "overridden setting"
            Text("Reset \(pending.count) \(noun)\(pending.count == 1 ? "" : "s") in \(pending.sectionTitle) to defaults? This can’t be undone.")
        }
        .alert("Reset All Settings?", isPresented: $focusBus.confirmingResetAllSettings) {
            Button("Export First…") {
                focusBus.includeSettingsExporter = true
            }
            Button("Reset All", role: .destructive) {
                do {
                    let cleared = try settings.resetAll()
                    focusBus.settingsBanner = .done(cleared.isEmpty
                        ? "All settings are already at their defaults."
                        : "Reset \(cleared.count) overridden setting\(cleared.count == 1 ? "" : "s") to defaults.")
                } catch {
                    focusBus.settingsBanner = SettingsNotice.failed("reset the settings", error)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let count = settings.allOverriddenKeys.count
            Text("Reset \(count) overridden setting\(count == 1 ? "" : "s") across Interface, Editing, On-Device Models, Cloud AI, and Privacy? "
                 + "Shortcuts and edits to media are kept. This can’t be undone.")
        }
        .alert("Reset All Shortcuts?", isPresented: $model.confirmingResetAllShortcuts) {
            Button("Export First…") {
                cancelRecording()
                model.includeExporter = true
            }
            Button("Reset All", role: .destructive) {
                cancelRecording()
                model.pendingConflict = nil
                settings.shortcuts = ShortcutProfile()
                model.message = .done("Shortcuts reset to factory defaults (Scheme \(ShortcutProfile.currentSchemeVersion)).")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Reset all \(ShortcutAction.allCases.count) shortcuts to Scheme \(ShortcutProfile.currentSchemeVersion) defaults? This can’t be undone.")
        }
        .alert("Reset All Global Recording Cues?", isPresented: $model.confirmingResetAllCues) {
            Button("Export Shortcuts First…") {
                cancelRecording()
                model.includeExporter = true
            }
            Button("Reset All Cues", role: .destructive) {
                cancelRecording()
                model.cueMessage = nil
                var prefs = settings.record
                prefs.globalCues = nil
                settings.record = prefs
                _ = try? settings.reset(key: StopCueChoice.settingKey)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Reset all \(RecordCueAction.allCases.count) global recording cue hot keys, and what Stop ends while on air, to their defaults? This can’t be undone.")
        }
    }

    // MARK: - Section Reset & Setting Reveal

    private func requestSectionReset(
        sectionTitle: String,
        overriddenCount: Int,
        isShortcuts: Bool = false,
        perform: @escaping () -> Void
    ) {
        if overriddenCount > 1 {
            model.pendingSectionReset = PendingSectionReset(
                sectionTitle: sectionTitle,
                count: overriddenCount,
                isShortcuts: isShortcuts,
                perform: perform
            )
        } else {
            perform()
        }
    }

    private func revealSettingKey(_ key: String) {
        focusBus.clearSearchFilter()
        if let descriptor = SettingsRegistry.descriptor(for: key) {
            let location = SettingsSearchView.location(for: descriptor)
            section = location.section
            if let disclosureID = location.disclosureID {
                LuttySectionRegistry.open(disclosureID)
            }
        }
    }

    // MARK: - Settings Import / Export (`UX-125`)

    @MainActor
    private func loadSettingsImportPreview(_ result: Result<URL, Error>) {
        model.settingsImportTask?.cancel()
        model.settingsImportTask = nil
        model.settingsImportRevision += 1
        let revision = model.settingsImportRevision
        do {
            let url = try result.get()
            let request = Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try SettingsStore.readSettingsFile(at: url)
            }
            Task { @MainActor in
                do {
                    let data = try await request.value
                    guard model.settingsImportRevision == revision else { return }
                    let preview = try settings.previewSettingsImport(from: data)
                    model.pendingSettingsImport = preview
                } catch {
                    guard model.settingsImportRevision == revision else { return }
                    focusBus.settingsBanner = SettingsNotice.failed("import the settings", error)
                }
            }
        } catch {
            focusBus.settingsBanner = SettingsNotice.failed("import the settings", error)
        }
    }

    private func applyPendingSettingsImport(_ preview: SettingsImportPreview) {
        model.pendingSettingsImport = nil
        do {
            try settings.applySettingsImport(preview)
            if preview.changes.isEmpty {
                focusBus.settingsBanner = .done("Imported settings matched your current values.")
            } else {
                focusBus.settingsBanner = .done("Applied \(preview.changes.count) imported setting\(preview.changes.count == 1 ? "" : "s").")
            }
        } catch {
            focusBus.settingsBanner = SettingsNotice.failed("import the settings", error)
        }
    }

    // MARK: - On-Device Models

    /// Settings › On-Device Models (ModelsSettingsView.swift).
    private var modelsSection: some View {
        ModelsSettingsView(
            controller: models,
            onOpenPrivacy: { section = .privacy },
            onClearAnalysisCache: { workspace.clearAnalysisCache() },
            clearingAnalysisCache: workspace.clearingAnalysisCache
        )
    }

    // MARK: - Privacy (`UX-124`)

    /// Settings › Privacy (PrivacySettingsView.swift).
    private var privacySection: some View {
        PrivacySettingsView(generation: generation, models: models, placeNames: placeNames) { targetSection, disclosureID in
            section = targetSection
            if let disclosureID {
                LuttySectionRegistry.open(disclosureID)
            }
        }
    }

    // MARK: - Shortcuts (`UX-123`, `UX-125`)

    /// Reference-first Shortcuts: visible filter bar + Assigned-only toggle + Find by pressing keys at the top,
    /// then Profile & Cheat Sheet, then collapsed shortcut groups with scope badges and inline conflicts.
    private var shortcutsSection: some View {
        let groups = shortcutGroups()
        let hiddenUnassignedMatches = hiddenUnassignedSearchCount()
        return VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
            // section-inventory: header. Promoted filter bar, Assigned-only toggle, and Find-by-key lookup (`UX-123`).
            shortcutsFilterBar(hiddenUnassignedMatches: hiddenUnassignedMatches)

            LuttyDisclosure("Profile & Cheat Sheet", id: "settings.keys.search", systemImage: "keyboard",
                            detail: settings.shortcuts.overrides.isEmpty ? nil : "\(settings.shortcuts.overrides.count) custom") {
                shortcutProfileControls
            }
            .onChange(of: model.message) { _, message in
                if message != nil { LuttySectionRegistry.open("settings.keys.search") }
            }

            if groups.isEmpty {
                // section-inventory: header. Empty filter result message while a shortcut filter is active.
                Text(model.findKeyChord.map { "No shortcut is bound to \($0.display)." } ?? "No matching shortcuts.")
                    .font(LuttyTheme.bodyFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }

            ForEach(groups) { entry in
                let customCount = entry.actions.filter { settings.shortcuts.overrides[$0.rawValue] != nil }.count
                LuttyDisclosure(entry.group.rawValue, id: Self.shortcutGroupID(entry.group),
                                detail: customCount > 0 ? "\(entry.actions.count) · \(customCount) custom" : "\(entry.actions.count)",
                                expanded: searchExpansion(entry.group)) {
                    VStack(alignment: .leading, spacing: 2) {
                        if entry.group == .record {
                            recordGroupShortcutRows(entry.actions)
                        } else {
                            ForEach(entry.actions, id: \.self) { shortcutRow($0) }
                        }
                    }
                }
                .resetAction(title: "Reset \(entry.group.rawValue) Shortcuts",
                             detail: "Restore factory shortcuts for \(entry.group.rawValue).",
                             disabled: !settings.shortcuts.hasOverrides(in: entry.group)) {
                    requestSectionReset(
                        sectionTitle: "\(entry.group.rawValue) Shortcuts",
                        overriddenCount: customCount,
                        isShortcuts: true
                    ) {
                        cancelRecording()
                        model.pendingConflict = nil
                        var profile = settings.shortcuts
                        profile.resetGroup(entry.group)
                        settings.shortcuts = profile
                    }
                }
            }

            LuttyDisclosure("Global Recording Cues", id: "settings.keys.recordCues", systemImage: "record.circle",
                            detail: globalCueProfile.enabled ? "On" : "Off") {
                globalCueControls
            }
            .resetAction(title: "Reset Global Recording Cues",
                         detail: "Restore the default global cue keys, enabled state and what Stop ends while on air.",
                         disabled: settings.record.globalCues == nil && !settings.isOverridden(StopCueChoice.settingKey)) {
                model.confirmingResetAllCues = true
            }
        }
    }

    private func shortcutsFilterBar(hiddenUnassignedMatches: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                LuttySearchField(
                    "Filter shortcuts",
                    text: $model.search,
                    accessibilityIdentifier: "lutty.settings.shortcuts.filter"
                )
                LuttyIconMenu(title: "Shortcut Profile", systemImage: "ellipsis",
                              detail: "Import, export JSON profile, export HTML cheat sheet, or reset all shortcuts.") {
                    Button("Import Profile…") {
                        cancelRecording()
                        model.includeImporter = true
                    }
                    Button("Export Profile (JSON)…") {
                        cancelRecording()
                        model.includeExporter = true
                    }
                    Button("Export Cheat Sheet (HTML)…") {
                        cancelRecording()
                        model.includeCheatSheetExporter = true
                    }
                    Divider()
                    Button(
                        settings.shortcuts.usesCurrentScheme
                            ? "Reset All Shortcuts…"
                            : "Reset All to Scheme \(ShortcutProfile.currentSchemeVersion)…",
                        role: .destructive
                    ) {
                        cancelRecording()
                        model.confirmingResetAllShortcuts = true
                    }
                    .disabled(settings.shortcuts.overrides.isEmpty && settings.shortcuts.usesCurrentScheme)
                }
            }
            LuttyFlowLayout(spacing: 8, rowSpacing: 6) {
                Button {
                    model.assignedOnly.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: model.assignedOnly ? "checkmark.square.fill" : "square")
                            .foregroundStyle(model.assignedOnly ? LuttyTheme.accent : LuttyTheme.secondary)
                        Text("Assigned only")
                            .font(LuttyTheme.secondaryFont)
                    }
                    .frame(minHeight: LuttyTheme.actionMinSize)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Assigned shortcuts only")
                .accessibilityValue(model.assignedOnly ? "On" : "Off")
                .accessibilityIdentifier("lutty.settings.shortcuts.assignedOnly")

                if model.findingByKey {
                    HStack(spacing: 4) {
                        Text("Press Keys…")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.accent)
                            .fixedSize()
                            .background {
                                ShortcutRecorder(physical: false) { chord in
                                    stopFindByKey(applying: chord)
                                }
                            }
                        Button("Cancel", systemImage: "xmark") {
                            stopFindByKey(applying: nil)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .frame(minHeight: LuttyTheme.actionMinSize)
                    .background { LuttyTheme.optionSurface(selected: true) }
                } else {
                    LuttyIconButton(
                        title: model.findKeyChord.map { "Key: \($0.display)" } ?? "Find by Key",
                        systemImage: "keyboard.badge.eye",
                        detail: "Press any key combination to find which action uses it.",
                        prominent: model.findKeyChord != nil,
                        showsTitle: true
                    ) {
                        if model.findKeyChord != nil {
                            model.findKeyChord = nil
                        } else {
                            beginFindByKey()
                        }
                    }
                    .accessibilityIdentifier("lutty.settings.shortcuts.findByKey")
                }

                if let chord = model.findKeyChord {
                    Button("Clear \(chord.display)") {
                        model.findKeyChord = nil
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .frame(minHeight: LuttyTheme.actionMinSize)
                } else if hiddenUnassignedMatches > 0 {
                    Button("Show \(hiddenUnassignedMatches) unassigned match\(hiddenUnassignedMatches == 1 ? "" : "es")") {
                        model.assignedOnly = false
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .frame(minHeight: LuttyTheme.actionMinSize)
                }
            }
        }
    }

    private func recordGroupShortcutRows(_ actions: [ShortcutAction]) -> some View {
        let layoutActions = actions.filter(Self.isCompositeLayoutAction)
        let otherActions = actions.filter { !Self.isCompositeLayoutAction($0) }
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(otherActions, id: \.self) { shortcutRow($0) }
            if !layoutActions.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Composite layouts — in Lutty (1–9); from any app while recording (⌃⌥1–9 in Global Recording Cues)")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, otherActions.isEmpty ? 0 : 8)
                        .padding(.bottom, 2)
                    ForEach(layoutActions, id: \.self) { shortcutRow($0) }
                }
            }
            Text("macOS Mission Control uses ⌃1–⌃3 for Switch to Desktop when enabled in System Settings › Keyboard › Keyboard Shortcuts › Mission Control. Rebind Show Capture, Composite, or Stream above if they clash.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
        }
    }

    private static func isCompositeLayoutAction(_ action: ShortcutAction) -> Bool {
        switch action {
        case .compositeLayout1, .compositeLayout2, .compositeLayout3,
             .compositeLayout4, .compositeLayout5, .compositeLayout6,
             .compositeLayout7, .compositeLayout8, .compositeLayout9:
            true
        default:
            false
        }
    }

    private static func shortcutGroupID(_ group: ShortcutAction.Group) -> String {
        "settings.shortcuts.\(group.rawValue)"
    }

    /// While searching or finding by key, every matching group is open unless the person closed it during this search.
    private func searchExpansion(_ group: ShortcutAction.Group) -> Binding<Bool>? {
        guard !model.search.isEmpty || model.findKeyChord != nil else { return nil }
        return Binding {
            !model.searchCollapsed.contains(group)
        } set: { open in
            if open { model.searchCollapsed.remove(group) } else { model.searchCollapsed.insert(group) }
        }
    }

    private var shortcutProfileControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if !settings.shortcuts.usesCurrentScheme {
                LuttyRowNote("Using legacy Scheme \(settings.shortcuts.schemeVersion) defaults to preserve your custom shortcuts. Choose Reset All from the ⋯ menu to switch to Scheme \(ShortcutProfile.currentSchemeVersion).")
            }
            if let message = model.message {
                LuttyBanner(severity: message.severity, message: message.text, dismissal: .dismiss { model.message = nil })
            } else if settings.shortcuts.usesCurrentScheme {
                LuttyRowNote("Import, export, print a cheat sheet, or reset all shortcuts from the ⋯ menu above. Use a row’s ⋯ menu to bind a fixed physical key.")
            }
        }
    }

    private struct ShortcutGroupEntry: Identifiable {
        let group: ShortcutAction.Group
        let actions: [ShortcutAction]
        var id: ShortcutAction.Group { group }
    }

    /// The groups with at least one action matching the filter / find-by-key / Assigned-only toggle.
    private func shortcutGroups() -> [ShortcutGroupEntry] {
        ShortcutAction.Group.allCases.compactMap { group in
            let actions = ShortcutAction.allCases.filter { action in
                guard action.group == group else { return false }
                if let targetChord = model.findKeyChord {
                    return settings.shortcuts.bindings(for: action).contains(targetChord)
                }
                if model.assignedOnly && settings.shortcuts.bindings(for: action).isEmpty {
                    return false
                }
                return matchesShortcutTextFilter(action)
            }
            return actions.isEmpty ? nil : ShortcutGroupEntry(group: group, actions: actions)
        }
    }

    private func matchesShortcutTextFilter(_ action: ShortcutAction) -> Bool {
        guard !model.search.isEmpty else { return true }
        return action.title.localizedCaseInsensitiveContains(model.search)
            || shortcutTitle(action).localizedCaseInsensitiveContains(model.search)
            || chordLabel(action).localizedCaseInsensitiveContains(model.search)
            || action.scope.settingsBadgeTitle.localizedCaseInsensitiveContains(model.search)
    }

    private func hiddenUnassignedSearchCount() -> Int {
        guard model.assignedOnly, model.findKeyChord == nil, !model.search.isEmpty else { return 0 }
        return ShortcutAction.allCases.filter { action in
            settings.shortcuts.bindings(for: action).isEmpty && matchesShortcutTextFilter(action)
        }.count
    }

    /// Actions in non-overlapping scopes that intentionally share a bound chord with `action` (`UX-123`).
    private func nonOverlappingSharedActions(for action: ShortcutAction) -> [ShortcutAction] {
        let bindings = settings.shortcuts.bindings(for: action)
        guard !bindings.isEmpty else { return [] }
        var seen: Set<ShortcutAction> = []
        var result: [ShortcutAction] = []
        for chord in bindings {
            let conflicting = Set(settings.shortcuts.conflicts(for: chord, assigning: action))
            for other in ShortcutAction.allCases where other != action && !conflicting.contains(other) {
                if settings.shortcuts.bindings(for: other).contains(chord), seen.insert(other).inserted {
                    result.append(other)
                }
            }
        }
        return result
    }

    /// One shortcut: clean single-line `title + chord + ⋯` (`A5-22`), with scope and intentional reuse in tooltip,
    /// and inline conflict resolution when a recorded chord collides (`UX-123`).
    private func shortcutRow(_ action: ShortcutAction) -> some View {
        let shared = nonOverlappingSharedActions(for: action)
        let currentBinding = chordLabel(action)
        let isCustom = settings.shortcuts.overrides[action.rawValue] != nil
        let chordTooltipDetail: String = {
            var parts = [
                "Binding: \(currentBinding)\(isCustom ? " (custom)" : "")",
                "Scope: \(action.scope.settingsBadgeTitle)",
            ]
            if let firstShared = shared.first {
                let extra = shared.count > 1 ? " (+\(shared.count - 1))" : ""
                parts.append("Also: \(shortcutTitle(firstShared)) in \(firstShared.scope.settingsBadgeTitle)\(extra)")
            }
            parts.append("Click to record a new shortcut.")
            return parts.joined(separator: " · ")
        }()

        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                Text(shortcutTitle(action))
                    .font(LuttyTheme.secondaryFont.weight(isCustom ? .semibold : .regular))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(action.title)
                    .layoutPriority(1)
                Spacer(minLength: 4)
                if model.recording == action {
                    Text("Press keys")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.accent)
                        .fixedSize()
                        .background {
                            ShortcutRecorder(physical: model.physical) { chord in write(chord, for: action) }
                        }
                    Button("Cancel", systemImage: "xmark", action: cancelRecording)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                } else {
                    Button { beginRecording(action, physical: false) } label: {
                        Text(chordBadge(action))
                            .font(LuttyTheme.secondaryFont.monospaced())
                            .foregroundStyle(isCustom ? LuttyTheme.accent : LuttyTheme.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.88)
                            .frame(minWidth: 22, maxWidth: 110)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background { LuttyTheme.optionSurface(selected: isCustom, cornerRadius: LuttyTheme.badgeCornerRadius) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Record shortcut for \(action.title)")
                    .accessibilityValue("\(currentBinding), scope \(action.scope.settingsBadgeTitle)")
                    .optionTooltip(action.title, detail: chordTooltipDetail)
                    Menu {
                        Button("Record Shortcut…") { beginRecording(action, physical: false) }
                        Button("Record Physical Key…") { beginRecording(action, physical: true) }
                        Button("Disable") { settings.shortcuts.set(nil, for: action) }
                            .disabled(settings.shortcuts.bindings(for: action).isEmpty)
                        Button("Reset to Default") { resetShortcut(action) }
                            .disabled(settings.shortcuts.overrides[action.rawValue] == nil)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .foregroundStyle(LuttyTheme.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .menuIndicator(.hidden)
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .fixedSize()
                    .accessibilityLabel("More shortcut actions for \(action.title)")
                    .optionTooltip(action.title, detail: chordTooltipDetail)
                }
            }
            .frame(minHeight: 30)

            // Inline conflict resolution directly on the active row (`UX-123`).
            if let assignment = model.pendingConflict, assignment.action == action {
                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    Text("\(assignment.display) overlaps \(assignment.conflicts.map(\.title).joined(separator: ", ")).")
                        .font(LuttyTheme.secondaryFont)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: LuttyTheme.rowSpacing) {
                        LuttyIconButton(title: "Replace Binding", systemImage: "checkmark",
                                        detail: "Assign this shortcut here and clear the conflicting binding.",
                                        prominent: true, showsTitle: true) {
                            var profile = settings.shortcuts
                            for conflict in assignment.conflicts { profile.set(nil, for: conflict) }
                            if let chord = assignment.chord { profile.set(chord, for: assignment.action) }
                            else { profile.reset(assignment.action) }
                            settings.shortcuts = profile
                            model.pendingConflict = nil
                        }
                        LuttyIconButton(title: "Cancel", systemImage: "xmark",
                                        detail: "Keep the existing shortcut bindings unchanged.",
                                        showsTitle: true) {
                            model.pendingConflict = nil
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(LuttyTheme.rowSpacing)
                .background { LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.fieldCornerRadius) }
            }
        }
        .padding(.vertical, 2)
        .onDisappear {
            if model.recording == action { cancelRecording() }
        }
    }

    private func shortcutTitle(_ action: ShortcutAction) -> String {
        switch action {
        case .extendPreviousMedia: "Extend to Previous"
        case .extendNextMedia: "Extend to Next"
        case .openInPicture: "Open in Picture"
        case .slower: "Decrease Speed"
        case .faster: "Increase Speed"
        case .nudgeLeft: "Nudge Crop Left"
        case .nudgeRight: "Nudge Crop Right"
        case .nudgeUp: "Nudge Crop Up"
        case .nudgeDown: "Nudge Crop Down"
        case .resetPicture: "Reset Picture"
        case .disableStyle: "Disable Style"
        case .deleteOverlay: "Delete Overlay"
        case .revealOutput: "Reveal Export"
        case .focusGenerationPrompt: "Focus Prompt"
        case .addGenerationReference: "Add Reference"
        case .reviewGeneration: "Review Cost"
        default: action.title.replacingOccurrences(of: "Go to ", with: "", options: .anchored)
        }
    }

    private func chordBadge(_ action: ShortcutAction) -> String {
        let label = chordLabel(action)
        return label == "Unassigned" ? "–" : label.replacingOccurrences(of: " / ", with: "·")
    }

    private func chordLabel(_ action: ShortcutAction) -> String {
        let bindings = settings.shortcuts.bindings(for: action)
        if !bindings.isEmpty { return bindings.map(\.display).joined(separator: " / ") }
        return settings.shortcuts.overrides[action.rawValue] == nil ? "Unassigned" : "Off"
    }

    private func beginRecording(_ action: ShortcutAction, physical: Bool) {
        model.message = nil
        model.pendingConflict = nil
        model.recordingCue = nil
        model.findingByKey = false
        model.physical = physical
        model.recording = action
        settings.isRecordingShortcut = true
    }

    private func beginFindByKey() {
        cancelRecording()
        model.findingByKey = true
        settings.isRecordingShortcut = true
    }

    private func stopFindByKey(applying chord: ShortcutChord?) {
        model.findingByKey = false
        settings.isRecordingShortcut = false
        if let chord {
            model.findKeyChord = chord
            model.searchCollapsed = []
        }
    }

    private func cancelRecording() {
        if model.recording != nil || model.recordingCue != nil || model.findingByKey {
            settings.isRecordingShortcut = false
        }
        model.recording = nil
        model.recordingCue = nil
        model.findingByKey = false
    }

    // MARK: - Global Recording Cues (`UX-123`, `UX-125`)

    /// Defaults off until the person has used Record (`UX-123`).
    private var globalCueProfile: RecordGlobalCueProfile {
        settings.record.globalCues ?? RecordGlobalCueProfile(enabled: settings.hasUsedRecord)
    }

    private func updateGlobalCueProfile(_ mutate: (inout RecordGlobalCueProfile) -> Void) {
        var profile = globalCueProfile
        mutate(&profile)
        var prefs = settings.record
        prefs.globalCues = profile
        settings.record = prefs
    }

    private var globalCueControls: some View {
        let profile = globalCueProfile
        let layoutCues: [RecordCueAction] = [
            .layout1, .layout2, .layout3, .layout4, .layout5, .layout6, .layout7, .layout8, .layout9,
        ]
        let controlCues = RecordCueAction.allCases.filter { !layoutCues.contains($0) }

        return VStack(alignment: .leading, spacing: 8) {
            Toggle("Enable global cue keys while recording", isOn: Binding(
                get: { profile.enabled },
                set: { enabled in updateGlobalCueProfile { $0.enabled = enabled } }
            ))
            if !profile.enabled && !settings.hasUsedRecord {
                Text("Off by default until you use Record. Turn on anytime to trigger cues from other apps while Capture is recording.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Active only while Capture is recording, even when another app is in front. Uses system hot keys and requires no Accessibility permission.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let cueMessage = model.cueMessage {
                Label(cueMessage, systemImage: "info.circle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Composite layouts — from any app while recording (⌃⌥1–9; in Lutty use 1–9)")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
                ForEach(layoutCues) { action in
                    globalCueRow(action, profile: profile)
                }
                Text("Recording controls")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .padding(.top, 6)
                ForEach(controlCues) { action in
                    globalCueRow(action, profile: profile)
                }
            }
            .opacity(profile.enabled ? 1.0 : 0.5)
            LuttyChoiceSettingRow(key: StopCueChoice.settingKey)
        }
    }

    private func globalCueRow(_ action: RecordCueAction, profile: RecordGlobalCueProfile) -> some View {
        let chord = profile.binding(for: action)
        let badge = chord?.display ?? "Off"
        return HStack(spacing: 6) {
            Text(action.title)
                .font(LuttyTheme.bodyFont)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Spacer(minLength: 4)
            if model.recordingCue == action {
                Text("Press keys")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.accent)
                    .fixedSize()
                    .background {
                        GlobalCueRecorder { recorded in writeGlobalCue(recorded, for: action) }
                    }
                Button("Cancel", systemImage: "xmark", action: cancelRecording)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
            } else {
                Button { beginRecordingGlobalCue(action) } label: {
                    Text(badge)
                        .font(LuttyTheme.secondaryFont.monospaced())
                        .lineLimit(1)
                        .minimumScaleFactor(0.88)
                        .frame(minWidth: 28, maxWidth: 110)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.badgeCornerRadius) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Record global cue shortcut for \(action.title)")
                .accessibilityValue(badge)
                .optionTooltip(action.title, detail: "Now \(badge). Click, then press the new keys.")
                Menu {
                    Button("Record Cue Key…") { beginRecordingGlobalCue(action) }
                    Button("Disable") {
                        model.cueMessage = nil
                        updateGlobalCueProfile { $0.set(nil, for: action) }
                    }
                    .disabled(chord == nil)
                    Button("Reset to Default") {
                        model.cueMessage = nil
                        let defaultChord = action.defaultChord
                        let conflicts = globalCueProfile.conflicts(for: defaultChord, assigning: action)
                        updateGlobalCueProfile { p in
                            for conflict in conflicts { p.set(nil, for: conflict) }
                            p.reset(action)
                        }
                    }
                    .disabled(profile.overrides[action.rawValue] == nil)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("More global cue options for \(action.title)")
                .optionTooltip("More Global Cue Options", detail: "Record, disable, or reset this global cue key.")
            }
        }
        .frame(minHeight: 30)
        .onDisappear {
            if model.recordingCue == action { cancelRecording() }
        }
    }

    private func beginRecordingGlobalCue(_ action: RecordCueAction) {
        model.cueMessage = nil
        model.recording = nil
        model.findingByKey = false
        model.recordingCue = action
        settings.isRecordingShortcut = true
    }

    private func writeGlobalCue(_ chord: RecordGlobalCueChord?, for action: RecordCueAction) {
        cancelRecording()
        guard let chord else { return }
        guard chord.isValid else {
            model.cueMessage = "Global cue keys require Control, Option, or Command with a supported key."
            return
        }
        let conflicts = globalCueProfile.conflicts(for: chord, assigning: action)
        updateGlobalCueProfile { profile in
            for conflict in conflicts {
                profile.set(nil, for: conflict)
            }
            profile.set(chord, for: action)
        }
        if !conflicts.isEmpty {
            model.cueMessage = "Assigned \(chord.display) to \(action.title) and cleared \(conflicts.map(\.title).joined(separator: ", "))."
        } else {
            model.cueMessage = nil
        }
    }

    private func write(_ chord: ShortcutChord?, for action: ShortcutAction) {
        cancelRecording()
        guard let chord else { return }
        var profile = settings.shortcuts
        let result = profile.assign(chord, to: action)
        switch result {
        case .assigned: settings.shortcuts = profile
        case .reserved: model.message = result.message(for: chord).map { SettingsNotice(text: $0, severity: .warning) }
        case .overlaps(let conflicts):
            model.pendingConflict = Assignment(action: action, chord: chord, display: chord.display, conflicts: conflicts)
        }
    }

    private func resetShortcut(_ action: ShortcutAction) {
        let defaults = action.defaults(forScheme: settings.shortcuts.schemeVersion)
        let conflicting = Set(defaults.flatMap { settings.shortcuts.conflicts(for: $0, assigning: action) })
        if conflicting.isEmpty {
            settings.shortcuts.reset(action)
        } else {
            let display = defaults.map(\.display).joined(separator: " / ")
            model.pendingConflict = Assignment(action: action, chord: nil, display: display,
                conflicts: conflicting.sorted { $0.title < $1.title })
        }
    }

    @MainActor
    private func importProfile(_ result: Result<URL, Error>) {
        model.profileImport?.cancel()
        model.profileImport = nil
        model.profileImportRevision += 1
        let revision = model.profileImportRevision
        do {
            let url = try result.get()
            let request = Task.detached(priority: .userInitiated) {
                try Self.readShortcutProfile(at: url)
            }
            model.profileImport = request
            Task { @MainActor in
                defer {
                    if model.profileImportRevision == revision { model.profileImport = nil }
                }
                do {
                    let profile = try await request.value
                    guard model.profileImportRevision == revision else { return }
                    cancelRecording()
                    settings.shortcuts = profile
                    model.message = .done("Shortcut profile imported.")
                } catch {
                    guard model.profileImportRevision == revision else { return }
                    model.message = SettingsNotice.failed("import the shortcuts", unaffected: "Your shortcuts are unchanged.", error)
                }
            }
        } catch {
            model.message = SettingsNotice.failed("import the shortcuts", unaffected: "Your shortcuts are unchanged.", error)
        }
    }

    private nonisolated static func readShortcutProfile(at url: URL) throws -> ShortcutProfile {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw LuttyError.message("Choose a shortcut profile file.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = 1024 * 1024
        var data = Data()
        while data.count <= limit {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: min(64 * 1024, limit + 1 - data.count)),
                  !chunk.isEmpty else { break }
            data.append(chunk)
        }
        guard data.count <= limit else {
            throw LuttyError.message("The shortcut profile exceeds the 1 MiB limit.")
        }
        let profile = try JSONDecoder().decode(ShortcutProfile.self, from: data)
        let issues = profile.validationProblems()
        guard issues.isEmpty else { throw LuttyError.message(issues.joined(separator: " ")) }
        return profile
    }
}

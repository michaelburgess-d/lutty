import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// The Settings inspector's sections. Each holds collapsible subsections (`LuttyDisclosure`).
enum SettingsSection: String, CaseIterable, Identifiable {
    case interface = "UI"
    case editing = "Edit"
    case models = "Plugins"
    case ai = "AI"
    case privacy = "Privacy"
    case shortcuts = "Keys"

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

    /// Concise single-row switcher label (`IDEAS #6`): `UI | Edit | Plugins | AI | Privacy | Keys`.
    var word: String { rawValue }

    /// Full glossary name read aloud by VoiceOver, matched by search/palette, and shown in scope tooltips (`UX-120`).
    var title: String {
        switch self {
        case .interface: "Interface"
        case .editing: "Editing"
        case .models: "On-Device Models"
        case .ai: "AI Generation"
        case .privacy: "Privacy"
        case .shortcuts: "Shortcuts"
        }
    }

    var detail: String {
        switch self {
        case .interface: "Theme, startup, tooltips and layout."
        case .editing: "Enhance, style previews, brush defaults, Shot Match, Remembered Tweaks, place names, export and media tools."
        case .models: "On-device models and plugins: downloads, storage, performance and licences."
        case .ai: "OpenRouter connection, default mode and the models AI Generation offers."
        case .privacy: "Network services and macOS system permissions, read-only."
        case .shortcuts: "Filter, record, import, export and print keyboard shortcuts."
        }
    }
}

/// Pinned Settings header hoisted above `inspectorScroll` in `WorkspacePane` so the search bar, `Changed only`
/// toggle, backup/reset menu, and single-row section switcher stay fixed while scrolling long sections (`B-M3`).
struct LuttySettingsPinnedHeader: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @ObservedObject private var focusBus = LuttySettingsFocusBus.shared
    @FocusState private var isSettingsSearchFocused: Bool

    var body: some View {
        let currentSection = workspace.activeSettingsSection
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                    TextField("Search settings", text: $focusBus.settingsSearch)
                        .textFieldStyle(.plain)
                        .focused($isSettingsSearchFocused)
                        .accessibilityLabel("Search settings")
                        .accessibilityIdentifier("lutty.settings.search")
                    if !focusBus.settingsSearch.isEmpty {
                        Button {
                            focusBus.settingsSearch = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear settings search")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .luttyInputSurface()

                if settings.hasAnyOverrides {
                    Button {
                        focusBus.changedOnly.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(focusBus.changedOnly ? LuttyTheme.accent : LuttyTheme.secondary)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Text("Changed only")
                                .font(LuttyTheme.captionFont.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(focusBus.changedOnly ? LuttyTheme.accent : LuttyTheme.primary)
                        .padding(.horizontal, 8)
                        .frame(minHeight: LuttyTheme.actionMinSize)
                        .background { LuttyTheme.optionSurface(selected: focusBus.changedOnly) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .accessibilityLabel("Show changed settings only")
                    .accessibilityValue(focusBus.changedOnly ? "On" : "Off")
                    .accessibilityAddTraits(focusBus.changedOnly ? .isSelected : [])
                    .accessibilityIdentifier("lutty.settings.changedOnly")
                    .optionTooltip("Changed Only", detail: "Filter Settings to the \(settings.allOverriddenKeys.count) overridden value\(settings.allOverriddenKeys.count == 1 ? "" : "s").")
                }

                LuttyIconMenu(title: "Settings Backup & Reset", systemImage: "ellipsis",
                              detail: "Export, import, or reset settings and jump to shortcut or Remembered Tweaks backups.") {
                    Button("Export Settings… (All settings — shortcuts are exported separately)") {
                        focusBus.includeSettingsExporter = true
                    }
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
                }
                .accessibilityIdentifier("lutty.settings.menu")
            }

            // The same words-as-title switcher as a grouped page title, kept on one single horizontal row (`IDEAS #6`).
            LuttyWordSwitcher(words: SettingsSection.allCases.map { choice in
                LuttyWord(choice, title: choice.word, accessibilityTitle: choice.title, detail: choice.detail,
                          identifier: "lutty.settings.section." + choice.identifierKey)
            }, current: currentSection, fit: .pane, wraps: false, currentValue: "Current section") { next in
                focusBus.clearSearchFilter()
                workspace.requestedSettingsSection = next
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Settings sections")
            .accessibilityIdentifier("lutty.settings.sections")
            .paletteAnchor(PaletteDestination.settings(currentSection))
            .paletteScrollContainer(.settingsSections)

            if let banner = focusBus.settingsBanner {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Label(banner, systemImage: "info.circle")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Dismiss", systemImage: "xmark") {
                        focusBus.settingsBanner = nil
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(LuttyTheme.secondary)
                }
            }
        }
        .onAppear {
            if focusBus.consumeSearchFocus() {
                isSettingsSearchFocused = true
            }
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

/// Settings, drawn in the inspector beside the shared preview. The pinned search bar, `Changed only` pill, and
/// single-row section switcher (`UI | Edit | Plugins | AI | Privacy | Keys`) sit above the scroll view in
/// `WorkspacePane` (`LuttySettingsPinnedHeader`), while this view renders the active section's disclosures.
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
        @Published var modelSearch = ""
        @Published var recording: ShortcutAction?
        @Published var recordingCue: RecordCueAction?
        @Published var physical = false
        @Published var message: String?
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

        // Photos album draft state
        @Published var customPhotosAlbumMode = false
        @Published var customPhotosAlbumDraft = ""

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

    private struct NonRegistrySearchEntry: Identifiable {
        let id: String
        let title: String
        let breadcrumb: String
        let summary: String
        let keywords: [String]
        let targetSection: SettingsSection
        let disclosureID: String?
    }

    private static let nonRegistrySearchEntries: [NonRegistrySearchEntry] = [
        NonRegistrySearchEntry(
            id: "group.models",
            title: "On-Device Models",
            breadcrumb: "On-Device Models › Storage & Downloads",
            summary: "Download, verify, update, or remove local Core ML models and inspect licences.",
            keywords: ["models", "plugins", "on-device", "downloads", "core ml", "licences", "licenses", "sam", "depth", "denoise", "storage", "performance"],
            targetSection: .models,
            disclosureID: "settings.models.storage"
        ),
        NonRegistrySearchEntry(
            id: "group.rememberedTweaks",
            title: "Remembered Tweaks",
            breadcrumb: "Editing › Remembered Tweaks",
            summary: "Manage per-camera Auto Adjust offsets saved with Remember My Tweaks.",
            keywords: ["remembered tweaks", "my auto", "personal auto", "auto bias", "offsets", "camera"],
            targetSection: .editing,
            disclosureID: "settings.editing.myAuto"
        ),
        NonRegistrySearchEntry(
            id: "group.aiShelves",
            title: "AI Model Shelves",
            breadcrumb: "AI Generation › Video, Image & Clean Up",
            summary: "Choose up to six OpenRouter models shown for Video, Image, and Clean Up.",
            keywords: ["ai", "generation", "openrouter", "shelves", "video models", "image models", "clean up", "remote models"],
            targetSection: .ai,
            disclosureID: "settings.ai.search"
        ),
        NonRegistrySearchEntry(
            id: "group.privacy",
            title: "Privacy & macOS Permissions",
            breadcrumb: "Privacy › Network & Permissions",
            summary: "Inspect network services and read-only Camera, Microphone, Screen Recording, and Photos permissions.",
            keywords: ["privacy", "permissions", "camera", "microphone", "screen recording", "photos", "tcc", "network"],
            targetSection: .privacy,
            disclosureID: "settings.privacy.permissions"
        ),
        NonRegistrySearchEntry(
            id: "group.shortcuts",
            title: "Keyboard Shortcuts & Recording Cues",
            breadcrumb: "Shortcuts › Filter & Profile",
            summary: "Filter, record, import, export, or print a keyboard shortcut cheat sheet.",
            keywords: ["shortcuts", "keys", "keybindings", "hotkeys", "cheat sheet", "recording cues", "profile"],
            targetSection: .shortcuts,
            disclosureID: "settings.keys.search"
        ),
    ]

    /// Keys explicitly rendered in curated disclosures across Interface, Editing, Models, and AI so any remaining
    /// descriptors added to `SettingsRegistry.all` are rendered automatically in the appropriate Advanced disclosure.
    private static let explicitlyPlacedKeys: Set<String> = [
        // Interface › Appearance
        "appearance.theme",
        "appearance.showArt",
        "appearance.notifications.longJobs",
        // Interface › General
        "general.startPage",
        "general.reopenLastFolder",
        "general.recentFolders.limit",
        "appearance.tips.enabled",
        // Interface › Tooltips
        "appearance.tooltips.visibility",
        "appearance.tooltips.delay",
        "appearance.tooltips.duration",
        // Interface › Layout
        "appearance.layout.showInspector",
        "appearance.layout.showLanes",
        "appearance.layout.selector",
        "appearance.layout.gridFraction",
        "appearance.layout.side",
        "appearance.layout.previewArrangement",
        "appearance.layout.multiPerPage",
        "appearance.layout.multiStyle",
        "appearance.layout.profileGridAspect",
        "appearance.layout.infoOverlayAnchor",
        "appearance.layout.infoOverlayHidden",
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
        // Editing › Place Names
        "media.placeNames.enabled",
        // Editing › Export & Photos
        "export.photosAlbum",
        "export.copyCaptionAfterExport",
        // Editing › Media Tools
        "tools.ffmpegPath",
        "tools.ffprobePath",
        // Editing › Advanced
        "editing.timeline.rippleDelete",
        "editing.crop.guide",
        "timeline.freezeFrame.defaultSeconds",
        "text.title.defaultDurationSeconds",
        "editing.history.maxEntries",
        "editing.history.coalesceMs",
        "tools.developerMode",
        // On-Device Models › Storage & Performance
        "cache.analysis.maxMB",
        "models.computeUnits",
        "models.pauseOnLowPowerMode",
        "models.removeOlderVersionsAfterUpdate",
        // AI Generation
        "ai.openRouter.credentialSource",
        "ai.generation.defaultMode",
    ]

    private var trimmedSettingsQuery: String {
        focusBus.settingsSearch.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isFilteringSettings: Bool {
        !trimmedSettingsQuery.isEmpty || (focusBus.changedOnly && settings.hasAnyOverrides)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if isFilteringSettings {
                // section-inventory: header. Cross-section search / Changed-only results replace the section stack while active.
                filteredSettingsResults
            } else {
                // section-inventory: header. Section summary and quiet mental-model note above the section disclosures.
                settingsSectionIntro
                switch section {
                case .interface: interfaceSection
                case .editing: editingSection
                case .models: modelsSection
                case .ai: aiSection
                case .privacy: privacySection
                case .shortcuts: shortcutsSection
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
            if case let .failure(error) = result { model.message = error.localizedDescription }
        }
        .fileExporter(isPresented: $model.includeCheatSheetExporter,
                      document: ShortcutCheatSheetDocument(profile: settings.shortcuts,
                                                           globalCues: globalCueProfile,
                                                           assignedOnly: model.assignedOnly),
                      contentType: .html, defaultFilename: "lutty-shortcuts") { result in
            switch result {
            case .success:
                model.message = "Shortcut cheat sheet exported (open in Safari or Preview to print or save as PDF)."
            case .failure(let error):
                model.message = error.localizedDescription
            }
        }
        // App settings JSON export & dry-run import (`UX-125`)
        .fileExporter(isPresented: $focusBus.includeSettingsExporter,
                      document: SettingsBackupFile(data: (try? settings.exportSettingsData()) ?? Data("{\"overrides\":{},\"version\":2}".utf8)),
                      contentType: .json, defaultFilename: "lutty-settings") { result in
            switch result {
            case .success:
                focusBus.settingsBanner = "Settings exported (shortcuts are exported separately)."
            case .failure(let error):
                focusBus.settingsBanner = error.localizedDescription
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
                    focusBus.settingsBanner = cleared.isEmpty
                        ? "All settings are already at their defaults."
                        : "Reset \(cleared.count) overridden setting\(cleared.count == 1 ? "" : "s") to defaults."
                } catch {
                    focusBus.settingsBanner = error.localizedDescription
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let count = settings.allOverriddenKeys.count
            Text("Reset \(count) overridden setting\(count == 1 ? "" : "s") across Interface, Editing, On-Device Models, and AI Generation? "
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
                model.message = "Shortcuts reset to factory defaults (Scheme \(ShortcutProfile.currentSchemeVersion))."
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
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Reset all \(RecordCueAction.allCases.count) global recording cue hot keys to their defaults? This can’t be undone.")
        }
    }

    // MARK: - Section Intro, Search Results & Location Mapping (`UX-118`, `UX-119`, `UX-122`, `UX-125`)

    private var settingsSectionIntro: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(section.detail)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Changes apply immediately. Edits to media are separate and undoable.")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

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

    private var filteredSettingsResults: some View {
        let query = trimmedSettingsQuery
        let baseDescriptors: [SettingDescriptor] = query.isEmpty
            ? SettingsRegistry.all.sorted { ($0.section.order, $0.order, $0.key) < ($1.section.order, $1.order, $1.key) }
            : PaletteIndex.searchSettings(query)
        let matchedDescriptors = focusBus.changedOnly
            ? baseDescriptors.filter { settings.isOverridden($0.key) }
            : baseDescriptors
        let matchedGroups: [NonRegistrySearchEntry] = (query.isEmpty || focusBus.changedOnly)
            ? []
            : Self.nonRegistrySearchEntries.filter { entry in
                entry.title.localizedCaseInsensitiveContains(query)
                    || entry.summary.localizedCaseInsensitiveContains(query)
                    || entry.breadcrumb.localizedCaseInsensitiveContains(query)
                    || entry.keywords.contains { $0.localizedCaseInsensitiveContains(query) }
            }
        let crossSurface = query.isEmpty
            ? (actions: 0, tutorials: 0, helpTopics: 0)
            : crossSurfaceMatchCounts(for: query)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                let totalMatches = matchedDescriptors.count + matchedGroups.count
                Text(focusBus.changedOnly && query.isEmpty
                     ? "\(matchedDescriptors.count) changed setting\(matchedDescriptors.count == 1 ? "" : "s")"
                     : "\(totalMatches) matching setting\(totalMatches == 1 ? "" : "s")")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 4)
                Button("Done") {
                    focusBus.clearSearchFilter()
                }
                .buttonStyle(.link)
                .font(LuttyTheme.secondaryFont)
            }

            if matchedDescriptors.isEmpty && matchedGroups.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(query.isEmpty
                         ? "No settings are currently overridden."
                         : "No setting matches ‘\(query)’.")
                        .font(LuttyTheme.bodyFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !query.isEmpty {
                        HStack(spacing: 10) {
                            LuttyIconButton(title: "Search Help", systemImage: "questionmark.circle",
                                            detail: "Open Help & Tutorials.", prominent: true, showsTitle: true) {
                                workspace.page = .help
                            }
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 8))
            } else {
                ForEach(matchedDescriptors) { descriptor in
                    let location = Self.location(for: descriptor)
                    VStack(alignment: .leading, spacing: 6) {
                        LuttyRegistrySettingRow(
                            descriptor: descriptor,
                            breadcrumb: location.breadcrumb,
                            onOpenOwningSection: {
                                focusBus.clearSearchFilter()
                                section = location.section
                                if let disclosureID = location.disclosureID {
                                    LuttySectionRegistry.open(disclosureID)
                                }
                            }
                        )
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 8))
                }

                ForEach(matchedGroups) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.breadcrumb)
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(entry.title)
                                .font(LuttyTheme.bodyFont.weight(.medium))
                            Spacer(minLength: 4)
                            Button("Open") {
                                focusBus.clearSearchFilter()
                                section = entry.targetSection
                                if let disclosureID = entry.disclosureID {
                                    LuttySectionRegistry.open(disclosureID)
                                }
                            }
                            .buttonStyle(.link)
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                        }
                        Text(entry.summary)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 8))
                }
            }

            // Cross-surface footer backed by the shared PaletteIndex (`UX-119`, `B-M3`).
            if !query.isEmpty, crossSurface.actions + crossSurface.tutorials + crossSurface.helpTopics > 0 {
                let parts: [String] = [
                    crossSurface.actions > 0 ? "\(crossSurface.actions) action\(crossSurface.actions == 1 ? "" : "s")" : nil,
                    crossSurface.tutorials > 0 ? "\(crossSurface.tutorials) tutorial\(crossSurface.tutorials == 1 ? "" : "s")" : nil,
                    crossSurface.helpTopics > 0 ? "\(crossSurface.helpTopics) help topic\(crossSurface.helpTopics == 1 ? "" : "s")" : nil,
                ].compactMap { $0 }
                let summary: String = switch parts.count {
                case 0: ""
                case 1: parts[0]
                case 2: "\(parts[0]) and \(parts[1])"
                default: parts.dropLast().joined(separator: ", ") + ", and " + parts.last!
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(summary) match")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 4)
                    Button("Open in Palette") {
                        openPalettePrefilled(query)
                    }
                    .buttonStyle(.link)
                    .font(LuttyTheme.captionFont.weight(.medium))
                }
                .padding(.top, 2)
            }
        }
    }

    private func crossSurfaceMatchCounts(for query: String) -> (actions: Int, tutorials: Int, helpTopics: Int) {
        let entries = PaletteIndex.shortcutEntries(profile: settings.shortcuts)
            + PaletteIndex.tutorialEntries()
            + PaletteIndex.helpTopicEntries()
            + PaletteIndex.whatsNewEntries()
        let matches = PaletteIndex(entries: entries).search(query, limit: 100)
        var actions = 0
        var tutorials = 0
        var helpTopics = 0
        for entry in matches {
            switch entry.kind {
            case .action: actions += 1
            case .tutorial: tutorials += 1
            case .helpTopic, .whatsNew: helpTopics += 1
            default: break
            }
        }
        return (actions, tutorials, helpTopics)
    }

    private func openPalettePrefilled(_ query: String) {
        workspace.openCommandPalette(initialQuery: query)
    }

    private func revealSettingKey(_ key: String) {
        focusBus.clearSearchFilter()
        if let descriptor = SettingsRegistry.descriptor(for: key) {
            let location = Self.location(for: descriptor)
            section = location.section
            if let disclosureID = location.disclosureID {
                LuttySectionRegistry.open(disclosureID)
            }
        }
    }

    private static func location(for descriptor: SettingDescriptor) -> (section: SettingsSection, disclosureID: String?, breadcrumb: String) {
        let target = Workspace.settingsDestination(for: descriptor.key, descriptor: descriptor)
        let breadcrumb = Self.breadcrumb(for: target.section, disclosureID: target.disclosureID)
        return (target.section, target.disclosureID, breadcrumb)
    }

    private static func breadcrumb(for section: SettingsSection, disclosureID: String?) -> String {
        guard let disclosureID, let groupTitle = Self.disclosureTitle(for: disclosureID) else {
            return section.title
        }
        return "\(section.title) › \(groupTitle)"
    }

    private static func disclosureTitle(for disclosureID: String) -> String? {
        switch disclosureID {
        case "settings.ui.appearance": "Appearance"
        case "settings.interface.general": "General"
        case "settings.ui.tooltips": "Tooltips"
        case "settings.ui.layout": "Layout"
        case "settings.interface.advanced": "Advanced"
        case "settings.editing.enhance": "Enhance"
        case "settings.editing.styles": "Styles"
        case "settings.editing.brushes": "Brushes"
        case "settings.editing.shotMatch": "Shot Match"
        case "settings.editing.myAuto": "Remembered Tweaks"
        case "settings.editing.places": "Place Names"
        case "settings.editing.export": "Export & Photos"
        case "settings.editing.mediaTools": "Media Tools"
        case "settings.editing.advanced": "Advanced"
        case "settings.models.storage": "Storage"
        case "settings.models.performance": "Performance"
        case "settings.ai.search": "Models"
        case "settings.privacy.network": "Network & Cloud Services"
        case "settings.privacy.permissions": "macOS Permissions"
        case "settings.keys.search": "Filter & Profile"
        default: nil
        }
    }

    private func disclosureDetail(_ base: String?, overrides: Int) -> String? {
        if let base, !base.isEmpty {
            return overrides > 0 ? "\(base) · \(overrides) changed" : base
        }
        return overrides > 0 ? "\(overrides) changed" : nil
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
                    focusBus.settingsBanner = error.localizedDescription
                }
            }
        } catch {
            focusBus.settingsBanner = error.localizedDescription
        }
    }

    private func applyPendingSettingsImport(_ preview: SettingsImportPreview) {
        model.pendingSettingsImport = nil
        do {
            try settings.applySettingsImport(preview)
            if preview.changes.isEmpty {
                focusBus.settingsBanner = "Imported settings matched your current values."
            } else {
                focusBus.settingsBanner = "Applied \(preview.changes.count) imported setting\(preview.changes.count == 1 ? "" : "s")."
            }
        } catch {
            focusBus.settingsBanner = error.localizedDescription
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
        PrivacySettingsView(generation: generation, models: models) { targetSection, disclosureID in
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
        return VStack(alignment: .leading, spacing: 14) {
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
                         detail: "Restore default global cue keys and enabled state.",
                         disabled: settings.record.globalCues == nil) {
                model.confirmingResetAllCues = true
            }
        }
    }

    private func shortcutsFilterBar(hiddenUnassignedMatches: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("Filter shortcuts", text: $model.search)
                    .accessibilityLabel("Filter shortcuts")
                    .accessibilityIdentifier("lutty.settings.shortcuts.filter")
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
                    .buttonStyle(.link)
                    .font(LuttyTheme.captionFont)
                    .frame(minHeight: LuttyTheme.actionMinSize)
                } else if hiddenUnassignedMatches > 0 {
                    Button("Show \(hiddenUnassignedMatches) unassigned match\(hiddenUnassignedMatches == 1 ? "" : "es")") {
                        model.assignedOnly = false
                    }
                    .buttonStyle(.link)
                    .font(LuttyTheme.captionFont)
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
        VStack(alignment: .leading, spacing: 10) {
            LuttyFlowLayout(spacing: 8, rowSpacing: 6) {
                LuttyIconButton(title: "Import…", systemImage: "square.and.arrow.down", showsTitle: true) {
                    cancelRecording()
                    model.includeImporter = true
                }
                LuttyIconButton(title: "Export…", systemImage: "square.and.arrow.up", showsTitle: true) {
                    cancelRecording()
                    model.includeExporter = true
                }
                LuttyIconButton(title: "Cheat Sheet (HTML)…", systemImage: "doc.richtext",
                                detail: "Export a printable HTML shortcut cheat sheet grouped by area, showing scope.",
                                showsTitle: true) {
                    cancelRecording()
                    model.includeCheatSheetExporter = true
                }
            }
            Text("About physical keys: normal recording follows the character your keyboard layout types. Choose Record Physical Key… from a row’s menu to bind a fixed key position across keyboard layouts.")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !settings.shortcuts.usesCurrentScheme {
                Text("Using legacy Scheme \(settings.shortcuts.schemeVersion) defaults to preserve your custom shortcuts. Choose Reset All to switch to Scheme \(ShortcutProfile.currentSchemeVersion).")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = model.message {
                Label(message, systemImage: "info.circle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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

    /// One shortcut: its name, scope badge, intentional-reuse note, chord pill (click to record), options menu,
    /// and inline conflict resolution when a recorded chord collides (`UX-123`).
    private func shortcutRow(_ action: ShortcutAction) -> some View {
        let shared = nonOverlappingSharedActions(for: action)
        let currentBinding = chordLabel(action)
        let isCustom = settings.shortcuts.overrides[action.rawValue] != nil

        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                LuttySettingOverriddenDot(isOverridden: isCustom)
                VStack(alignment: .leading, spacing: 2) {
                    Text(shortcutTitle(action))
                        .font(LuttyTheme.bodyFont)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(action.title)
                    HStack(spacing: 5) {
                        Text(action.scope.settingsBadgeTitle)
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 4))
                    }
                    if let firstShared = shared.first {
                        let extra = shared.count > 1 ? " (+\(shared.count - 1))" : ""
                        Text("Also: \(shortcutTitle(firstShared)) in \(firstShared.scope.settingsBadgeTitle)\(extra)")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 4)
                if model.recording == action {
                    Text("Press keys")
                        .font(.system(size: 13, weight: .medium))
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
                            .font(.system(size: 13, design: .monospaced))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(minWidth: 22, maxWidth: 110)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 5) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Record shortcut for \(action.title)")
                    .accessibilityValue("\(currentBinding), scope \(action.scope.settingsBadgeTitle)")
                    .help("Current binding: \(currentBinding). Click to record a new one.")
                    .optionTooltip(action.title, detail: "Current binding: \(currentBinding). Click to record a new one.")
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
                            .frame(width: 17, height: 22)
                            .contentShape(Rectangle())
                    }
                    .menuIndicator(.hidden)
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .fixedSize()
                    .accessibilityLabel("More shortcut actions for \(action.title)")
                    .optionTooltip(action.title, detail: "Current binding: \(currentBinding). Click the shortcut pill to record a new one.")
                }
            }
            .frame(minHeight: 34)

            // Inline conflict resolution directly on the active row (`UX-123`).
            if let assignment = model.pendingConflict, assignment.action == action {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(assignment.display) overlaps \(assignment.conflicts.map(\.title).joined(separator: ", ")).")
                        .font(LuttyTheme.secondaryFont)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        LuttyIconButton(title: "Replace Binding", systemImage: "checkmark",
                                        prominent: true, showsTitle: true) {
                            var profile = settings.shortcuts
                            for conflict in assignment.conflicts { profile.set(nil, for: conflict) }
                            if let chord = assignment.chord { profile.set(chord, for: assignment.action) }
                            else { profile.reset(assignment.action) }
                            settings.shortcuts = profile
                            model.pendingConflict = nil
                        }
                        LuttyIconButton(title: "Cancel", systemImage: "xmark", showsTitle: true) {
                            model.pendingConflict = nil
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background { LuttyTheme.optionSurface(selected: true, cornerRadius: 6) }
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
                    .foregroundStyle(.yellow)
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
                    .font(.system(size: 13, weight: .medium))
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
                        .font(.system(size: 13, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(minWidth: 28, maxWidth: 110)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 5) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Record global cue shortcut for \(action.title)")
                .accessibilityValue(badge)
                .help("Current binding: \(badge). Click to record a new one.")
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
                        .frame(width: 17, height: 22)
                        .contentShape(Rectangle())
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("More global cue options for \(action.title)")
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
        guard chord.isValid && !chord.isReserved else {
            model.message = "That key combination is reserved."
            return
        }
        let conflicts = settings.shortcuts.conflicts(for: chord, assigning: action)
        if conflicts.isEmpty {
            settings.shortcuts.set(chord, for: action)
        } else {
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
                    model.message = "Shortcut profile imported."
                } catch {
                    guard model.profileImportRevision == revision else { return }
                    model.message = error.localizedDescription
                }
            }
        } catch {
            model.message = error.localizedDescription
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

    // MARK: - Interface (`UX-118`, `UX-121`, `UX-122`, `UX-125`, `UX-256`)

    private static let appearanceKeys = ["appearance.theme", "appearance.showArt", "appearance.notifications.longJobs"]
    private static let generalKeys = ["general.startPage", "general.reopenLastFolder", "general.recentFolders.limit", "appearance.tips.enabled"]
    private static let tooltipKeys = ["appearance.tooltips.visibility", "appearance.tooltips.delay", "appearance.tooltips.duration"]
    private static let layoutKeys = [
        "appearance.layout.showLanes", "appearance.layout.selector", "appearance.layout.gridFraction",
        "appearance.layout.side", "appearance.layout.previewArrangement", "appearance.layout.multiPerPage",
        "appearance.layout.multiStyle", "appearance.layout.profileGridAspect",
        "appearance.layout.infoOverlayAnchor", "appearance.layout.infoOverlayHidden",
    ]
    private static let interfaceAdvancedKeys = [
        "appearance.viewer.sdrViewingTransform", "appearance.viewer.surface", "cache.preview.maxMB", "cache.mkv.maxMB",
    ]

    private var extraInterfaceAdvancedDescriptors: [SettingDescriptor] {
        SettingsRegistry.all.filter { descriptor in
            !Self.explicitlyPlacedKeys.contains(descriptor.key)
                && (descriptor.section == .appearance || descriptor.section == .general
                    || (descriptor.section == .advanced && descriptor.key.hasPrefix("appearance.")))
        }
        .sorted { ($0.order, $0.key) < ($1.order, $1.key) }
    }

    private var interfaceSection: some View {
        let appearanceOverrides = settings.overriddenCount(forKeys: Self.appearanceKeys)
        let generalOverrides = settings.overriddenCount(forKeys: Self.generalKeys)
        let tooltipOverrides = settings.overriddenCount(forKeys: Self.tooltipKeys)
        let layoutOverrides = settings.overriddenCount(forKeys: Self.layoutKeys)
        let extraAdvanced = extraInterfaceAdvancedDescriptors
        let allInterfaceAdvancedKeys = Self.interfaceAdvancedKeys + extraAdvanced.map(\.key)
        let interfaceAdvancedOverrides = settings.overriddenCount(forKeys: allInterfaceAdvancedKeys)
        let layoutSummary = "\(MediaSelector.title(layout.current.selector.resolvedAppSize)) · \(layout.current.side == .left ? "Left" : "Right")"
        let startPageTitle = startPageChoices.first { $0.id == settings.startPage }?.title ?? "Media"

        return VStack(alignment: .leading, spacing: 14) {
            LuttyDisclosure("Appearance", id: "settings.ui.appearance", systemImage: "circle.lefthalf.filled",
                            detail: disclosureDetail(settings.appearance.title, overrides: appearanceOverrides)) {
                appearanceControls
            }
            .resetAction(title: "Reset Appearance",
                         detail: "Restore Near Black theme, Tab Artwork, and notification defaults.",
                         disabled: appearanceOverrides == 0) {
                requestSectionReset(sectionTitle: "Appearance", overriddenCount: appearanceOverrides) {
                    settings.resetAppearance()
                }
            }

            LuttyDisclosure("General", id: "settings.interface.general", systemImage: "gearshape",
                            detail: disclosureDetail(startPageTitle, overrides: generalOverrides)) {
                generalControls
            }
            .resetAction(title: "Reset General",
                         detail: "Restore Media start page, Reopen Last Folder, Recent Folders limit, and Timely Tips.",
                         disabled: generalOverrides == 0) {
                requestSectionReset(sectionTitle: "General", overriddenCount: generalOverrides) {
                    settings.resetGeneral()
                }
            }

            LuttyDisclosure("Tooltips", id: "settings.ui.tooltips", systemImage: "text.bubble",
                            detail: disclosureDetail(settings.tooltips.visibility.title, overrides: tooltipOverrides)) {
                tooltipControls
            }
            .resetAction(title: "Reset Tooltips",
                         detail: "Restore default tooltip visibility and timing.",
                         disabled: tooltipOverrides == 0 && settings.tooltips == TooltipPreferences()) {
                requestSectionReset(sectionTitle: "Tooltips", overriddenCount: tooltipOverrides) {
                    settings.resetTooltips()
                }
            }

            LuttyDisclosure("Layout", id: "settings.ui.layout", systemImage: "rectangle.3.group",
                            detail: disclosureDetail(layoutSummary, overrides: layoutOverrides)) {
                layoutControls
            }
            .resetAction(title: "Reset Layout",
                         detail: "Restore the default selector, lanes, inspector, preview and overlays.",
                         disabled: layout.current == LayoutPreferences.defaults && layoutOverrides == 0) {
                requestSectionReset(sectionTitle: "Layout", overriddenCount: layoutOverrides) {
                    layout.change { $0.reset() }
                }
            }

            LuttyDisclosure("Advanced", id: "settings.interface.advanced", systemImage: "gearshape.2",
                            detail: disclosureDetail(interfaceAdvancedOverrides == 0 ? "Default" : nil, overrides: interfaceAdvancedOverrides)) {
                interfaceAdvancedControls(extraDescriptors: extraAdvanced)
            }
            .resetAction(title: "Reset Advanced Interface Settings",
                         detail: "Restore default viewer surface, SDR viewing transform, and disk cache budgets.",
                         disabled: interfaceAdvancedOverrides == 0) {
                requestSectionReset(sectionTitle: "Interface Advanced", overriddenCount: interfaceAdvancedOverrides) {
                    _ = try? settings.reset(keys: allInterfaceAdvancedKeys)
                }
            }
        }
    }

    private var startPageChoices: [LuttyChoice<String>] {
        if let choices = SettingsRegistry.descriptor(for: "general.startPage")?.choices, !choices.isEmpty {
            return choices.map { LuttyChoice($0.value, $0.title) }
        }
        return [
            LuttyChoice("media", "Media"),
            LuttyChoice("lastUsed", "Last Used Tab"),
            LuttyChoice("looks", "Styles"),
            LuttyChoice("picture", "Picture"),
            LuttyChoice("audio", "Audio"),
            LuttyChoice("text", "Text"),
            LuttyChoice("unify", "Unify"),
            LuttyChoice("batch", "Batch"),
            LuttyChoice("export", "Export"),
        ]
    }

    private var generalControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttySettingPickerRow(
                key: "general.startPage",
                selection: $settings.startPage,
                choices: startPageChoices,
                title: "Start Page"
            )
            .accessibilityIdentifier("lutty.settings.general.startPage")
            LuttyRowNote("Record and Settings are never restored automatically on launch.")
            LuttySettingToggleRow(
                key: "general.reopenLastFolder",
                isOn: $settings.reopenLastFolder,
                title: "Reopen Last Folder"
            )
            .accessibilityIdentifier("lutty.settings.general.reopenLastFolder")
            LuttySettingIntRow(
                key: "general.recentFolders.limit",
                value: Binding(
                    get: { settings.recentFoldersLimit },
                    set: { settings.recentFoldersLimit = $0 }
                ),
                fallbackRange: 0...50,
                fallbackStep: 1,
                title: "Recent folders limit"
            )
            .accessibilityIdentifier("lutty.settings.general.recentFoldersLimit")
            LuttySettingToggleRow(
                key: "appearance.tips.enabled",
                isOn: $settings.showTimelyTips,
                title: "Show Timely Tips"
            )
            .accessibilityIdentifier("lutty.settings.general.timelyTips")
        }
    }

    private var appearanceControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttySettingPickerRow(key: "appearance.theme",
                                  selection: $settings.appearance,
                                  choices: LuttyAppearance.allCases.map { .init($0, $0.title) })
            HStack(alignment: .top, spacing: LuttyTheme.rowSpacing) {
                themeSwatch("Canvas", color: LuttyTheme.canvas)
                themeSwatch("Inspector", color: LuttyTheme.inspector)
                themeSwatch("Tooltips", color: LuttyTheme.raised)
            }
            LuttySettingToggleRow(key: "appearance.showArt", isOn: $settings.showArt, title: "Tab Artwork")
            LuttySettingToggleRow(key: "appearance.notifications.longJobs", isOn: $settings.notifyLongJobs)
        }
    }

    /// The workspace layout (plans 56 & 57, `UX-019`, `UX-125`, `UX-134`): Inspector is a read-only link row
    /// pointing to `View › Hide Inspector (⌥⌘I)` so Settings can never hide itself (`UX-125`).
    private var layoutControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            let preferences = layout.current
            LuttySettingLinkRow(
                key: "appearance.layout.showInspector",
                title: "Inspector",
                valueText: preferences.isShown(.inspector) ? "Shown" : "Hidden",
                scope: "App",
                caption: "Hide with View › Hide Inspector (\(shortcutHint(.toggleInspector))).",
                allowReset: false
            )
            .accessibilityIdentifier("lutty.settings.layout.inspectorLink")
            LuttySettingToggleRow(key: "appearance.layout.showLanes",
                                  isOn: Binding(
                                      get: { workspace.columnRegions.effectiveLanes },
                                      set: { next in
                                          if next != workspace.columnRegions.effectiveLanes {
                                              workspace.toggleLayoutRegion(.lanes)
                                          }
                                      }
                                  ),
                                  title: "Timeline",
                                  isOverriddenOverride: preferences.lanes != LayoutPreferences.defaults.lanes,
                                  onReset: { layout.change { $0.setShown(LayoutPreferences.defaults.lanes, .lanes) } })
            LuttySettingPickerRow(key: "appearance.layout.selector",
                                  selection: layout.binding({ $0.selector.resolvedAppSize }, { $0.setSelector($1) }),
                                  choices: SelectorSize.appCases.map { .init($0, MediaSelector.title($0)) },
                                  title: "Media Selector",
                                  isOverriddenOverride: preferences.selector.resolvedAppSize != LayoutPreferences.defaults.selector,
                                  onReset: { layout.change { $0.setSelector(LayoutPreferences.defaults.selector) } })
            LuttySettingSliderRow(key: "appearance.layout.gridFraction",
                                  value: layout.binding({ $0.gridFraction }, { $0.setGridFraction($1) }),
                                  fallbackRange: LayoutPreferences.gridFractionRange,
                                  fallbackStep: LayoutPreferences.gridFractionStep,
                                  fallbackResetTo: LayoutPreferences.defaultGridFraction,
                                  title: "Grid share",
                                  isOverriddenOverride: abs(preferences.gridFraction - LayoutPreferences.defaultGridFraction) > 0.001) {
                $0.formatted(.percent.precision(.fractionLength(0)))
            }
            .disabled(preferences.selector != .grid)
            .opacity(preferences.selector == .grid ? 1.0 : 0.5)
            if preferences.selector == .grid {
                LuttyRowNote("The grid takes " + preferences.gridFraction.formatted(.percent.precision(.fractionLength(0)))
                             + " of the column. The preview keeps at least 120 points.")
            }
            LuttySettingPickerRow(key: "appearance.layout.side",
                                  selection: layout.binding({ $0.side }, { $0.setSide($1) }),
                                  choices: [.init(.right, "Right"), .init(.left, "Left")],
                                  title: "Side",
                                  isOverriddenOverride: preferences.side != LayoutPreferences.defaults.side,
                                  onReset: { layout.change { $0.setSide(LayoutPreferences.defaults.side) } })
                .accessibilityIdentifier("lutty.settings.layout.side")
            LuttySettingPickerRow(key: "appearance.layout.previewArrangement",
                                  selection: layout.binding({ $0.arrangement }, { $0.setArrangement($1) }),
                                  choices: [.init(.single, "Single"), .init(.multi, "Multi")],
                                  title: "Preview",
                                  isOverriddenOverride: preferences.arrangement != LayoutPreferences.defaults.arrangement,
                                  onReset: { layout.change { $0.setArrangement(LayoutPreferences.defaults.arrangement) } })
            let perPageValues = SettingsRegistry.descriptor(for: "appearance.layout.multiPerPage")?.allowedIntChoices
                ?? LayoutPreferences.multiPerPageChoices
            LuttySettingPickerRow(key: "appearance.layout.multiPerPage",
                                  selection: layout.binding({ $0.multiPerPage }, { $0.setMultiPerPage($1) }),
                                  choices: perPageValues.map { .init($0, "\($0)") },
                                  title: "Cells per page",
                                  isOverriddenOverride: preferences.multiPerPage != LayoutPreferences.defaults.multiPerPage,
                                  onReset: { layout.change { $0.setMultiPerPage(LayoutPreferences.defaults.multiPerPage) } })
            LuttySettingPickerRow(key: "appearance.layout.multiStyle",
                                  selection: layout.binding({ $0.multiStyle }, { $0.setMultiStyle($1) }),
                                  choices: [.init(.compare, "Compare"), .init(.profileGrid, "Profile Grid")],
                                  title: "Multi-preview style",
                                  isOverriddenOverride: preferences.multiStyle != LayoutPreferences.defaults.multiStyle,
                                  onReset: { layout.change { $0.setMultiStyle(LayoutPreferences.defaults.multiStyle) } })
            LuttySettingPickerRow(key: "appearance.layout.profileGridAspect",
                                  selection: layout.binding({ $0.profileGridAspect }, { $0.setProfileGridAspect($1) }),
                                  choices: [.init(.threeByFour, "3:4"), .init(.fourByFive, "4:5"), .init(.square, "1:1")],
                                  title: "Profile Grid aspect",
                                  isOverriddenOverride: preferences.profileGridAspect != LayoutPreferences.defaults.profileGridAspect,
                                  onReset: { layout.change { $0.setProfileGridAspect(LayoutPreferences.defaults.profileGridAspect) } })
            ForEach(PreviewOverlay.allCases, id: \.self) { overlay in
                overlayRow(overlay)
            }
            LuttyToggleRow(title: "Show 3:4 grid crop on Reel guide",
                           isOn: layout.binding({ $0.showReelGridCrop }, { $0.setShowReelGridCrop($1) }))
        }
    }

    private func overlayRow(_ overlay: PreviewOverlay) -> some View {
        let anchor = layout.binding({ $0.placement(for: overlay).anchor }, { $0.moveOverlay(overlay, to: $1) })
        let hidden = layout.binding({ $0.placement(for: overlay).hidden }, { $0.setOverlayHidden($1, for: overlay) })
        return VStack(alignment: .leading, spacing: 6) {
            if overlay == .info {
                LuttySettingPickerRow(
                    key: "appearance.layout.infoOverlayAnchor",
                    selection: anchor,
                    choices: OverlayAnchor.allCases.map { .init($0, $0.title) },
                    title: "\(overlay.title) overlay",
                    detail: overlay.detail,
                    isOverriddenOverride: layout.current.placement(for: .info).anchor != PreviewOverlay.info.defaultPlacement.anchor,
                    onReset: { layout.change { $0.moveOverlay(.info, to: PreviewOverlay.info.defaultPlacement.anchor) } }
                )
                LuttySettingToggleRow(
                    key: "appearance.layout.infoOverlayHidden",
                    isOn: hidden,
                    title: "Hidden",
                    tooltipTitle: "Hide \(overlay.title) Overlay",
                    isOverriddenOverride: layout.current.placement(for: .info).hidden != PreviewOverlay.info.defaultPlacement.hidden,
                    onReset: { layout.change { $0.setOverlayHidden(PreviewOverlay.info.defaultPlacement.hidden, for: .info) } }
                )
            } else {
                LuttyPicker("\(overlay.title) overlay", selection: anchor,
                            choices: OverlayAnchor.allCases.map { .init($0, $0.title) },
                            accessibilityTitle: "\(overlay.title) overlay position")
                    .optionTooltip("\(overlay.title) Overlay", detail: overlay.detail)
                LuttyToggleRow(title: "Hidden", isOn: hidden,
                               tooltipTitle: "Hide \(overlay.title) Overlay", detail: nil)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.settings.overlay.\(overlay.rawValue)")
    }

    private func interfaceAdvancedControls(extraDescriptors: [SettingDescriptor]) -> some View {
        let viewerSurfaceChoices: [LuttyChoice<String>] = SettingsRegistry.descriptor(for: "appearance.viewer.surface")?.choices?.map {
            LuttyChoice($0.value, $0.title)
        } ?? [
            .init("auto", "Automatic"),
            .init("sdr", "Half-Float SDR"),
            .init("10bit", "10-Bit SDR"),
            .init("8bit", "8-Bit Dithered"),
        ]
        let sdrLabel = settings.sdrViewingTransform == .bt1886 ? "BT.1886" : "Standard"

        return VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttySettingLinkRow(
                key: "appearance.viewer.sdrViewingTransform",
                title: "SDR Viewing Transform",
                valueText: sdrLabel,
                scope: "App",
                caption: "Change from View › SDR Viewing. Applies to the preview without altering exports."
            )
            LuttySettingPickerRow(
                key: "appearance.viewer.surface",
                selection: $settings.viewerSurface,
                choices: viewerSurfaceChoices,
                title: "Viewer drawable surface"
            )
            LuttySettingIntRow(
                key: "cache.preview.maxMB",
                value: Binding(
                    get: { settings.previewCacheMaxMB },
                    set: { settings.previewCacheMaxMB = $0 }
                ),
                title: "Preview disk cache",
                choices: Self.cacheSizeChoices(current: settings.previewCacheMaxMB, presets: [512, 1024, 2048, 4096, 8192, 16384])
            )
            LuttySettingIntRow(
                key: "cache.mkv.maxMB",
                value: Binding(
                    get: { settings.mkvCacheMaxMB },
                    set: { settings.mkvCacheMaxMB = $0 }
                ),
                title: "MKV prepared-video cache",
                choices: Self.cacheSizeChoices(current: settings.mkvCacheMaxMB, presets: [1024, 2048, 5120, 10240, 20480, 40960])
            )
            ForEach(extraDescriptors) { descriptor in
                LuttyRegistrySettingRow(descriptor: descriptor)
            }
        }
    }

    private static func cacheSizeChoices(current: Int, presets: [Int]) -> [LuttyChoice<Int>] {
        var values = presets
        if !values.contains(current) {
            values.append(current)
            values.sort()
        }
        return values.map { mb in
            let label = (mb >= 1024 && mb % 1024 == 0) ? "\(mb / 1024) GB" : "\(mb) MB"
            return LuttyChoice(mb, label)
        }
    }

    private func shortcutHint(_ action: ShortcutAction) -> String {
        settings.shortcuts.bindings(for: action).first.map(\.display) ?? "⌥⌘I"
    }

    private func themeSwatch(_ title: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                .fill(color)
                .frame(height: 34)
                .overlay {
                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius).strokeBorder(LuttyTheme.divider)
                }
                .accessibilityHidden(true)
            Text(title)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tooltipControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttySettingPickerRow(key: "appearance.tooltips.visibility",
                                  selection: $settings.tooltips.visibility,
                                  choices: TooltipPreferences.Visibility.allCases.map { .init($0, $0.title) },
                                  title: "Tooltips")
            LuttySettingSliderRow(key: "appearance.tooltips.delay",
                                  value: $settings.tooltips.delay,
                                  fallbackRange: 0...2,
                                  fallbackStep: 0.1,
                                  fallbackResetTo: TooltipPreferences().delay,
                                  title: "Hover delay",
                                  accessibilityTitle: "Tooltip Hover Delay") { Self.seconds($0) }
            LuttySettingSliderRow(key: "appearance.tooltips.duration",
                                  value: $settings.tooltips.duration,
                                  fallbackRange: 0.5...5,
                                  fallbackStep: 0.1,
                                  fallbackResetTo: TooltipPreferences().duration,
                                  title: "Time before fading",
                                  accessibilityTitle: "Tooltip Display Time") { Self.seconds($0) }
                .disabled(settings.tooltips.visibility != .timed)
                .opacity(settings.tooltips.visibility == .timed ? 1.0 : 0.5)
            Label("Hover to preview", systemImage: "cursorarrow")
                .padding(7)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.badgeCornerRadius) }
                .optionTooltip("Tooltip Preview", detail: "This uses the current timing and appearance.")
        }
    }

    private static func seconds(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + " s"
    }

    // MARK: - Editing (`UX-121`, `UX-122`, `UX-125`, `UX-217`, `UX-255`)

    private static let enhanceKeys = ["editing.enhance.stillSteps", "editing.enhance.videoSteps"]
    private static let stylesKeys = ["editing.stylePreviewDelay", "editing.styleAuto.method"]
    private static let shotMatchKeys = ["editing.shotMatch.defaultMode", "editing.shotMatch.skinAwareWhenFacesFound"]
    private static let exportKeys = ["export.photosAlbum", "export.copyCaptionAfterExport"]
    private static let mediaToolsKeys = ["tools.ffmpegPath", "tools.ffprobePath"]
    private static let editingAdvancedKeys = [
        "editing.timeline.rippleDelete",
        "editing.crop.guide",
        "timeline.freezeFrame.defaultSeconds",
        "text.title.defaultDurationSeconds",
        "editing.history.maxEntries",
        "editing.history.coalesceMs",
        "tools.developerMode",
    ]

    private var extraEditingAdvancedDescriptors: [SettingDescriptor] {
        SettingsRegistry.all.filter { descriptor in
            !Self.explicitlyPlacedKeys.contains(descriptor.key)
                && descriptor.section != .appearance
                && descriptor.section != .general
                && descriptor.section != .models
                && descriptor.section != .ai
                && descriptor.section != .privacy
                && descriptor.section != .keyboard
                && !(descriptor.section == .advanced && descriptor.key.hasPrefix("appearance."))
        }
        .sorted { ($0.section.order, $0.order, $0.key) < ($1.section.order, $1.order, $1.key) }
    }

    private var editingSection: some View {
        let enhanceOverrides = settings.overriddenCount(forKeys: Self.enhanceKeys)
        let stylesOverrides = settings.overriddenCount(forKeys: Self.stylesKeys)
        let brushOverrides = settings.overriddenCount(forKeys: LuttySettings.allBrushDefaultKeys)
        let shotMatchOverrides = settings.overriddenCount(forKeys: Self.shotMatchKeys)
        let exportOverrides = settings.overriddenCount(forKeys: Self.exportKeys)
        let mediaToolsOverrides = settings.overriddenCount(forKeys: Self.mediaToolsKeys)
        let extraAdvanced = extraEditingAdvancedDescriptors
        let allEditingAdvancedKeys = Self.editingAdvancedKeys + extraAdvanced.map(\.key)
        let editingAdvancedOverrides = settings.overriddenCount(forKeys: allEditingAdvancedKeys)

        let autoMethodTitle: String = switch settings.styleAutoMethod {
        case .balanced: "Balanced"
        case .subtle: "Subtle"
        case .levels: "Levels"
        }
        let shotMatchTitle = settings.shotMatchDefaultMode == .graded ? "Reference Grade" : "Source Only"
        let placesBase = settings.lookUpPlaceNames ? "On" : "Off"
        let exportBase = settings.photosDestinationAlbum ?? "Recents"
        let mediaToolsBase = (settings.ffmpegPath != nil || settings.ffprobePath != nil) ? "Custom" : "Automatic"

        return VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
            LuttyDisclosure("Enhance", id: "settings.editing.enhance", systemImage: "wand.and.rays",
                            detail: disclosureDetail("\(settings.enhanceStillSteps.count) photo · \(settings.enhanceVideoSteps.count) video", overrides: enhanceOverrides)) {
                EnhanceSettings()
            }
            .resetAction(title: "Reset Enhance Defaults",
                         detail: "Restore default Enhance steps for photos and video.",
                         disabled: enhanceOverrides == 0) {
                requestSectionReset(sectionTitle: "Enhance", overriddenCount: enhanceOverrides) {
                    settings.resetEnhanceSteps()
                    EnhanceFrontDoorStore.reset()
                }
            }

            LuttyDisclosure("Styles", id: "settings.editing.styles", systemImage: Page.looks.icon,
                            detail: disclosureDetail(autoMethodTitle, overrides: stylesOverrides)) {
                VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                    LuttySettingSliderRow(key: "editing.stylePreviewDelay",
                                          value: $settings.stylePreviewDelay,
                                          fallbackRange: 0...2,
                                          fallbackStep: 0.1,
                                          fallbackResetTo: LuttySettings.defaultStylePreviewDelay) {
                        Self.seconds($0)
                    }
                    LuttySettingPickerRow(
                        key: "editing.styleAuto.method",
                        selection: $settings.styleAutoMethod,
                        choices: [
                            .init(.standard, "Balanced"),
                            .init(.subtle, "Subtle"),
                            .init(.levels, "Levels"),
                        ],
                        title: "Auto Adjust method"
                    )
                }
            }
            .resetAction(title: "Reset Styles Defaults",
                         detail: "Restore default hover preview delay and Auto Adjust method.",
                         disabled: stylesOverrides == 0) {
                requestSectionReset(sectionTitle: "Styles", overriddenCount: stylesOverrides) {
                    _ = try? settings.reset(keys: Self.stylesKeys)
                }
            }

            LuttyDisclosure("Brushes", id: "settings.editing.brushes", systemImage: "paintbrush.pointed",
                            detail: disclosureDetail(brushOverrides == 0 ? "Default" : nil, overrides: brushOverrides)) {
                brushDefaultsSettings
            }
            .resetAction(title: "Reset Brush Defaults",
                         detail: "Restore factory Style and Retouch brush defaults.",
                         disabled: !settings.hasCustomBrushDefaults) {
                requestSectionReset(sectionTitle: "Brushes", overriddenCount: brushOverrides) {
                    settings.resetBrushDefaults()
                }
            }

            LuttyDisclosure("Shot Match", id: "settings.editing.shotMatch", systemImage: "rectangle.split.2x1",
                            detail: disclosureDetail(shotMatchTitle, overrides: shotMatchOverrides)) {
                shotMatchSettings
            }
            .resetAction(title: "Reset Shot Match Defaults",
                         detail: "Restore Include Reference Grade and Skin-Aware defaults.",
                         disabled: shotMatchOverrides == 0) {
                requestSectionReset(sectionTitle: "Shot Match", overriddenCount: shotMatchOverrides) {
                    settings.resetShotMatchDefaults()
                }
            }

            LuttyDisclosure("Remembered Tweaks", id: "settings.editing.myAuto", systemImage: "wand.and.stars",
                            detail: "Per camera") {
                PersonalAutoSettings(showsTitle: false)
            }

            LuttyDisclosure("Place Names", id: "settings.editing.places", systemImage: "mappin.and.ellipse",
                            detail: disclosureDetail(placesBase, overrides: settings.isOverridden("media.placeNames.enabled") ? 1 : 0)) {
                placeNamesSettings
            }
            .resetAction(title: "Reset Place Names Setting",
                         detail: "Turn off place-name lookups without deleting saved place names.",
                         disabled: !settings.lookUpPlaceNames) {
                _ = try? settings.reset(key: "media.placeNames.enabled")
            }

            LuttyDisclosure("Export & Photos", id: "settings.editing.export", systemImage: "square.and.arrow.up",
                            detail: disclosureDetail(exportBase, overrides: exportOverrides)) {
                exportAndPhotosSettings
            }
            .resetAction(title: "Reset Export & Photos",
                         detail: "Restore None (Recents) album and turn off automatic caption copy.",
                         disabled: !model.customPhotosAlbumMode && exportOverrides == 0) {
                requestSectionReset(sectionTitle: "Export & Photos", overriddenCount: exportOverrides) {
                    model.customPhotosAlbumMode = false
                    model.customPhotosAlbumDraft = ""
                    settings.photosDestinationAlbum = nil
                    settings.copyCaptionAfterExport = false
                }
            }

            LuttyDisclosure("Media Tools", id: "settings.editing.mediaTools", systemImage: "wrench.and.screwdriver",
                            detail: disclosureDetail(mediaToolsBase, overrides: mediaToolsOverrides)) {
                VStack(alignment: .leading, spacing: 10) {
                    FFmpegControls(settings: settings)
                }
            }
            .resetAction(title: "Reset Media Tools",
                         detail: "Clear custom FFmpeg and FFprobe paths to use Automatic.",
                         disabled: settings.ffmpegPath == nil && settings.ffprobePath == nil) {
                requestSectionReset(sectionTitle: "Media Tools", overriddenCount: mediaToolsOverrides) {
                    settings.configureMediaTools(ffmpeg: "", ffprobe: "")
                }
            }

            LuttyDisclosure("Advanced", id: "settings.editing.advanced", systemImage: "gearshape.2",
                            detail: disclosureDetail(editingAdvancedOverrides == 0 ? "Default" : nil, overrides: editingAdvancedOverrides)) {
                editingAdvancedControls(extraDescriptors: extraAdvanced)
            }
            .resetAction(title: "Reset Advanced Editing Settings",
                         detail: "Restore default timeline, crop guide, freeze-frame, title duration, history, and developer settings.",
                         disabled: editingAdvancedOverrides == 0) {
                requestSectionReset(sectionTitle: "Editing Advanced", overriddenCount: editingAdvancedOverrides) {
                    _ = try? settings.reset(keys: allEditingAdvancedKeys)
                }
            }
        }
    }

    private func editingAdvancedControls(extraDescriptors: [SettingDescriptor]) -> some View {
        let cropGuideLabel = SettingsRegistry.descriptor(for: "editing.crop.guide")?.choices?
            .first { $0.value == settings.cropGuide.settingSlug }?.title ?? "Rule of Thirds"

        return VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttySettingLinkRow(
                key: "editing.timeline.rippleDelete",
                title: "Close Gap (Ripple)",
                valueText: settings.rippleDelete ? "On" : "Off",
                scope: "App",
                caption: "Toggle directly on the Timeline toolbar when editing video cuts.",
                onShowControl: { workspace.openInspectorSection("timeline") }
            )
            LuttySettingLinkRow(
                key: "editing.crop.guide",
                title: "Crop Overlay Guide",
                valueText: cropGuideLabel,
                scope: "App",
                caption: "Change directly in Picture › Crop & Framing.",
                onShowControl: { workspace.beginPaletteJump(.cropPresets, page: .picture) }
            )
            LuttySettingSliderRow(
                key: "timeline.freezeFrame.defaultSeconds",
                value: Binding(
                    get: { settings.freezeFrameDefaultSeconds },
                    set: { settings.freezeFrameDefaultSeconds = $0 }
                ),
                fallbackRange: 0.2...30.0,
                fallbackStep: 0.1,
                fallbackResetTo: 2.0,
                title: "Default freeze-frame duration"
            ) { Self.seconds($0) }
            LuttySettingSliderRow(
                key: "text.title.defaultDurationSeconds",
                value: Binding(
                    get: { settings.titleDefaultDurationSeconds },
                    set: { settings.titleDefaultDurationSeconds = $0 }
                ),
                fallbackRange: 0.5...30.0,
                fallbackStep: 0.5,
                fallbackResetTo: 3.0,
                title: "Default title duration"
            ) { Self.seconds($0) }
            LuttySettingIntRow(
                key: "editing.history.maxEntries",
                value: Binding(
                    get: { settings.historyMaxEntries },
                    set: { settings.historyMaxEntries = $0 }
                ),
                fallbackRange: 10...1000,
                fallbackStep: 10,
                title: "Undo history depth"
            )
            LuttySettingIntRow(
                key: "editing.history.coalesceMs",
                value: Binding(
                    get: { settings.historyCoalesceMs },
                    set: { settings.historyCoalesceMs = $0 }
                ),
                fallbackRange: 100...2000,
                fallbackStep: 50,
                title: "Undo coalescing window",
                unit: "ms"
            )
            LuttySettingToggleRow(
                key: "tools.developerMode",
                isOn: $settings.developerMode,
                title: "Developer Mode",
                caption: "Labels each major part of the window with the name of the Swift type that draws it, in "
                    + "small faint text at its top-right corner. Labels ignore clicks and never appear in captures."
            )
            ForEach(extraDescriptors) { descriptor in
                LuttyRegistrySettingRow(descriptor: descriptor)
            }
        }
    }

    private var brushDefaultsSettings: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            Text("Style Brushes")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityAddTraits(.isHeader)
            LuttySettingSliderRow(key: StyleBrushDefaults.sizeKey,
                                  value: $settings.defaultBrushSize,
                                  fallbackRange: StyleBrushDefaults.sizeRange,
                                  fallbackStep: 0.005,
                                  fallbackResetTo: StyleBrushDefaults.factory.size,
                                  title: "Size",
                                  accessibilityTitle: "Default style brush size") {
                $0.formatted(.percent.precision(.fractionLength(0...1)))
            }
            LuttySettingSliderRow(key: StyleBrushDefaults.hardnessKey,
                                  value: $settings.defaultBrushHardness,
                                  fallbackRange: StyleBrushDefaults.hardnessRange,
                                  fallbackStep: 0.05,
                                  fallbackResetTo: StyleBrushDefaults.factory.hardness,
                                  title: "Hardness",
                                  accessibilityTitle: "Default style brush hardness") {
                $0.formatted(.percent.precision(.fractionLength(0)))
            }
            LuttySettingSliderRow(key: StyleBrushDefaults.featherKey,
                                  value: $settings.defaultBrushFeather,
                                  fallbackRange: StyleBrushDefaults.featherRange,
                                  fallbackStep: 0.05,
                                  fallbackResetTo: StyleBrushDefaults.factory.feather,
                                  title: "Feather",
                                  accessibilityTitle: "Default style brush feather") {
                $0.formatted(.percent.precision(.fractionLength(0)))
            }
            LuttyRowNote("New style brush layers start with these. Size is diameter as a share of the picture's shorter side.")

            Rectangle()
                .fill(LuttyTheme.divider)
                .frame(height: 1)
                .accessibilityHidden(true)

            Text("Retouch Brushes")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(RetouchBrushFamily.allCases) { family in
                retouchBrushFamilyControls(family)
            }
            LuttyRowNote("New retouch sessions start with each tool family's defaults, using the same shorter-side Size unit.")
        }
    }

    private func retouchBrushFamilyControls(_ family: RetouchBrushFamily) -> some View {
        let factory = RetouchBrushFamilyDefaults.factory(for: family)
        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            Text(family.title)
                .font(LuttyTheme.bodyFont.weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
            LuttySettingSliderRow(
                key: family.sizeKey,
                value: Binding(
                    get: { settings.retouchBrushSize(for: family) },
                    set: { settings.setRetouchBrushSize($0, for: family) }
                ),
                fallbackRange: 0.005...0.30,
                fallbackStep: 0.005,
                fallbackResetTo: factory.size,
                title: "Size",
                accessibilityTitle: "\(family.title) default brush size"
            ) {
                $0.formatted(.percent.precision(.fractionLength(0...1)))
            }
            LuttySettingSliderRow(
                key: family.hardnessKey,
                value: Binding(
                    get: { settings.retouchBrushHardness(for: family) },
                    set: { settings.setRetouchBrushHardness($0, for: family) }
                ),
                fallbackRange: 0...1,
                fallbackStep: 0.05,
                fallbackResetTo: factory.hardness,
                title: "Hardness",
                accessibilityTitle: "\(family.title) default brush hardness"
            ) {
                $0.formatted(.percent.precision(.fractionLength(0)))
            }
            LuttySettingSliderRow(
                key: family.opacityKey,
                value: Binding(
                    get: { settings.retouchBrushOpacity(for: family) },
                    set: { settings.setRetouchBrushOpacity($0, for: family) }
                ),
                fallbackRange: 0.05...1,
                fallbackStep: 0.05,
                fallbackResetTo: factory.opacity,
                title: "Opacity",
                accessibilityTitle: "\(family.title) default brush opacity"
            ) {
                $0.formatted(.percent.precision(.fractionLength(0)))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.settings.brushes.retouch.\(family.rawValue)")
    }

    private var shotMatchSettings: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttySettingPickerRow(
                key: "editing.shotMatch.defaultMode",
                selection: $settings.shotMatchDefaultMode,
                choices: [
                    .init(.graded, "Include Reference Grade"),
                    .init(.source, "Source Only"),
                ],
                title: "Default Mode"
            )
            .accessibilityIdentifier("lutty.settings.shotMatch.defaultMode")
            LuttySettingToggleRow(
                key: "editing.shotMatch.skinAwareWhenFacesFound",
                isOn: $settings.shotMatchSkinAwareWhenFacesFound,
                title: "Skin-Aware When Faces Found"
            )
            .accessibilityIdentifier("lutty.settings.shotMatch.skinAware")
            LuttyRowNote("New matches start with these defaults. Existing saved matches keep their own settings.")
        }
    }

    /// Opt-in reverse geocoding for Media's Place group, Day and Event headers, tile tooltips and search. Off by
    /// default; nothing is sent while it is off or during a capture.
    private var placeNamesSettings: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttySettingToggleRow(key: "media.placeNames.enabled",
                                  isOn: $settings.lookUpPlaceNames,
                                  tooltipTitle: "Look Up Place Names",
                                  detail: "Names places for Media’s Place group, Day and Event headers, tooltips and search.")
                .accessibilityIdentifier("lutty.settings.places.toggle")
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                LuttyRowNote("Sends each file location, rounded to about 100 m, to Apple to get its name.")
                Spacer(minLength: 4)
                Button("Show Control") {
                    workspace.beginPaletteJump(.mediaGroup, page: .media)
                }
                .buttonStyle(.link)
                .font(LuttyTheme.captionFont.weight(.medium))
            }
            LuttyRowNote(Self.savedPlaceNamesText(placeNames.savedCount))
            if placeNames.isResolving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Looking up place names…").foregroundStyle(LuttyTheme.secondary)
                }
                .font(LuttyTheme.secondaryFont)
                .accessibilityElement(children: .combine)
            }
            LuttyIconButton(title: "Clear Saved Place Names", systemImage: "trash",
                            detail: placeNames.savedCount == 0 ? "No saved place names to clear."
                                : "Remove saved place names from the library. Names are looked up again the next "
                                + "time a folder opens.",
                            role: .destructive, showsTitle: true) {
                Task { await placeNames.clearSavedNames() }
            }
            .disabled(placeNames.savedCount == 0)
            .accessibilityIdentifier("lutty.settings.places.clear")
        }
    }

    private enum PhotosAlbumPreset: String, CaseIterable, Identifiable {
        case none, luttyExports, custom

        var id: Self { self }

        var title: String {
            switch self {
            case .none: "None (Recents)"
            case .luttyExports: "Lutty Exports"
            case .custom: "Custom…"
            }
        }
    }

    private var photosAlbumSelection: Binding<PhotosAlbumPreset> {
        Binding(
            get: {
                if model.customPhotosAlbumMode { return .custom }
                guard let name = settings.photosDestinationAlbum, !name.isEmpty else { return .none }
                return name == "Lutty Exports" ? .luttyExports : .custom
            },
            set: { next in
                switch next {
                case .none:
                    model.customPhotosAlbumMode = false
                    settings.photosDestinationAlbum = nil
                case .luttyExports:
                    model.customPhotosAlbumMode = false
                    settings.photosDestinationAlbum = "Lutty Exports"
                case .custom:
                    model.customPhotosAlbumMode = true
                    if model.customPhotosAlbumDraft.isEmpty {
                        model.customPhotosAlbumDraft = settings.photosDestinationAlbum ?? ""
                    }
                }
            }
        )
    }

    /// Export handoff & Photos destination album settings (plan 88).
    private var exportAndPhotosSettings: some View {
        let albumOverridden = settings.isOverridden("export.photosAlbum")
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    LuttySettingOverriddenDot(isOverridden: albumOverridden)
                    LuttyPicker("Photos album", selection: photosAlbumSelection,
                                choices: PhotosAlbumPreset.allCases.map { .init($0, $0.title) })
                        .accessibilityIdentifier("lutty.settings.export.photosAlbum")
                    LuttySettingRowResetButton(title: "Photos album", isOverridden: albumOverridden, defaultLabel: "None (Recents)") {
                        model.customPhotosAlbumMode = false
                        model.customPhotosAlbumDraft = ""
                        _ = try? settings.reset(key: "export.photosAlbum")
                    }
                }
                if photosAlbumSelection.wrappedValue == .custom {
                    TextField("Album name", text: Binding(
                        get: {
                            model.customPhotosAlbumMode
                                ? model.customPhotosAlbumDraft
                                : (settings.photosDestinationAlbum ?? "")
                        },
                        set: { value in
                            let limited = Self.truncateUTF8(value, maxBytes: 120)
                            model.customPhotosAlbumDraft = limited
                            let trimmed = limited.trimmingCharacters(in: .whitespacesAndNewlines)
                            settings.photosDestinationAlbum = trimmed.isEmpty ? nil : trimmed
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Custom Photos album name")
                    .accessibilityIdentifier("lutty.settings.export.photosAlbum.custom")
                }
                Text("Adding to a named album requires Photos library access to find or create the album. None (Recents) uses add-only access.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .paletteSettingTarget("export.photosAlbum")

            LuttySettingToggleRow(
                key: "export.copyCaptionAfterExport",
                isOn: $settings.copyCaptionAfterExport,
                title: "Copy caption automatically after export",
                tooltipTitle: "Copy Caption After Export",
                detail: "Copies the item's post caption to the clipboard when an export finishes."
            )
            .accessibilityIdentifier("lutty.settings.export.copyCaptionAfterExport")
        }
    }

    private static func truncateUTF8(_ value: String, maxBytes: Int) -> String {
        guard value.utf8.count > maxBytes else { return value }
        var result = ""
        var byteCount = 0
        for ch in value {
            let size = ch.utf8.count
            if byteCount + size > maxBytes { break }
            result.append(ch)
            byteCount += size
        }
        return result
    }

    private static func savedPlaceNamesText(_ count: Int) -> String {
        switch count {
        case 0: "No saved place names."
        case 1: "1 saved place name."
        default: "\(count) saved place names."
        }
    }

    // MARK: - AI Generation (`UX-120`, `UX-121`)

    private var openRouterStatusSummary: (connected: Bool, sourceLabel: String) {
        switch generation.credentialSource {
        case .keychain: (true, "Keychain")
        case .gopass: (true, "gopass")
        case .disconnected:
            generation.hasCredential ? (true, "Keychain") : (false, "Disconnected")
        }
    }

    private var aiSection: some View {
        let status = openRouterStatusSummary
        let aiOverrides = settings.overriddenCount(forKeys: ["ai.generation.defaultMode"])

        return VStack(alignment: .leading, spacing: 14) {
            // section-inventory: header. Live OpenRouter connection status banner at the top of Settings › AI Generation (`UX-120`).
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: status.connected ? "checkmark.circle.fill" : "key")
                    .foregroundStyle(status.connected ? .green : LuttyTheme.secondary)
                    .accessibilityHidden(true)
                if status.connected {
                    Text("OpenRouter: Connected (\(status.sourceLabel))")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                    Spacer(minLength: 4)
                    Button("Manage") {
                        workspace.openInspectorSection("generation.account")
                    }
                    .buttonStyle(.link)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                } else {
                    Button {
                        workspace.openInspectorSection("generation.account")
                    } label: {
                        Text("OpenRouter: Disconnected — Connect in AI Generation")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.accent)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
            .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(LuttyTheme.divider, lineWidth: 1))
            .accessibilityIdentifier("lutty.settings.ai.openRouterStatus")

            LuttyDisclosure("Filter Models", id: "settings.ai.search", systemImage: "magnifyingglass",
                            detail: disclosureDetail(model.modelSearch.isEmpty ? nil : model.modelSearch, overrides: aiOverrides)) {
                VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                    LuttySettingLinkRow(
                        key: "ai.openRouter.credentialSource",
                        title: "OpenRouter API Key",
                        valueText: status.connected ? "Connected (\(status.sourceLabel))" : "Disconnected",
                        scope: "App",
                        caption: "Manage your OpenRouter key or disconnect in AI Generation › Account.",
                        allowReset: false,
                        onShowControl: { workspace.openInspectorSection("generation.account") }
                    )
                    LuttySettingPickerRow(
                        key: "ai.generation.defaultMode",
                        selection: $settings.generationDefaultMode,
                        choices: [.init(.image, "Image"), .init(.video, "Video")],
                        title: "Default mode"
                    )
                    Divider().overlay(LuttyTheme.divider)
                    GenerationModelSettingsControls(generation: generation, search: $model.modelSearch)
                }
            }
            GenerationModelSettingsGroups(generation: generation, search: model.modelSearch, loadsModels: loadsModels)
        }
    }
}

// MARK: - Dry-Run Settings Import Preview Sheet (`UX-125`)

private struct SettingsImportPreviewSheet: View {
    let preview: SettingsImportPreview
    let onApply: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import Settings")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text("Version \(preview.version) · \(preview.changes.count) change\(preview.changes.count == 1 ? "" : "s") · \(preview.unchangedCount) unchanged")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Apply", action: onApply)
                    .keyboardShortcut(.defaultAction)
                    .disabled(preview.changes.isEmpty)
            }
            .padding(14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if preview.changes.isEmpty {
                        Text("Every recognised setting in this file already matches your current configuration.")
                            .font(LuttyTheme.bodyFont)
                            .foregroundStyle(LuttyTheme.secondary)
                    } else {
                        Text("Settings that will change")
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                        ForEach(preview.changes, id: \.key) { change in
                            let descriptor = SettingsRegistry.descriptor(for: change.key)
                            let oldText = descriptor.map { LuttySettings.formatSettingValue(change.oldValue, descriptor: $0) }
                                ?? "\(change.oldValue)"
                            let newText = descriptor.map { LuttySettings.formatSettingValue(change.newValue, descriptor: $0) }
                                ?? "\(change.newValue)"
                            VStack(alignment: .leading, spacing: 2) {
                                Text(descriptor?.title ?? change.key)
                                    .font(LuttyTheme.bodyFont.weight(.medium))
                                HStack(spacing: 6) {
                                    Text(oldText)
                                        .foregroundStyle(LuttyTheme.secondary)
                                    Image(systemName: "arrow.right")
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(LuttyTheme.secondary)
                                        .accessibilityHidden(true)
                                    Text(newText)
                                        .foregroundStyle(LuttyTheme.accent)
                                        .fontWeight(.medium)
                                }
                                .font(LuttyTheme.secondaryFont)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                    if !preview.unknownKeys.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("\(preview.unknownKeys.count) unknown key\(preview.unknownKeys.count == 1 ? "" : "s") will be ignored",
                                  systemImage: "exclamationmark.triangle")
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                                .foregroundStyle(.orange)
                            Text(preview.unknownKeys.joined(separator: ", "))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(LuttyTheme.secondary)
                                .textSelection(.enabled)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(14)
            }
        }
        .frame(width: 480, height: 420)
        .background(LuttyTheme.inspector)
        .foregroundStyle(LuttyTheme.primary)
    }
}

private struct SettingsBackupFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = contents
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct ShortcutProfileFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let profile: ShortcutProfile

    init(profile: ShortcutProfile) { self.profile = profile }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        profile = try JSONDecoder().decode(ShortcutProfile.self, from: data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(profile))
    }
}

private struct ShortcutRecorder: NSViewRepresentable {
    let physical: Bool
    let receive: (ShortcutChord?) -> Void

    func makeNSView(context: Context) -> RecorderView { RecorderView() }

    func updateNSView(_ view: RecorderView, context: Context) {
        view.physical = physical
        view.receive = receive
    }

    static func dismantleNSView(_ view: RecorderView, coordinator: ()) {
        view.stop()
    }

    final class RecorderView: NSView {
        var physical = false
        var receive: ((ShortcutChord?) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window == self.window, !event.isARepeat else { return event }
                let logical = ShortcutRouter.chord(event, physical: false)
                if logical == ShortcutChord("escape") {
                    self.receive?(nil)
                    return nil
                }
                if logical?.isReserved == true {
                    self.receive?(logical)
                    return nil
                }
                let shiftedSymbol: ShortcutChord? = if !self.physical,
                    let shifted = ShortcutRouter.shiftedSymbolChord(event),
                    shifted.modifiers.contains(.command),
                    shifted.key == "?" {
                    shifted
                } else {
                    nil
                }
                guard let chord = shiftedSymbol ?? ShortcutRouter.chord(event, physical: self.physical) else { return nil }
                self.receive?(chord)
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

private struct GlobalCueRecorder: NSViewRepresentable {
    let receive: (RecordGlobalCueChord?) -> Void

    func makeNSView(context: Context) -> RecorderView { RecorderView() }

    func updateNSView(_ view: RecorderView, context: Context) {
        view.receive = receive
    }

    static func dismantleNSView(_ view: RecorderView, coordinator: ()) {
        view.stop()
    }

    final class RecorderView: NSView {
        var receive: ((RecordGlobalCueChord?) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window == self.window, !event.isARepeat else { return event }
                let logical = ShortcutRouter.chord(event, physical: false)
                if logical == ShortcutChord("escape") {
                    self.receive?(nil)
                    return nil
                }
                if let logical {
                    self.receive?(RecordGlobalCueChord(logical))
                } else if let physical = ShortcutRouter.chord(event, physical: true) {
                    self.receive?(RecordGlobalCueChord(physical))
                }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

import LuttyCore
import SwiftUI
import LuttyGeneration

/// Settings › Editing tab (`UX-121`, `UX-122`, `UX-125`, `UX-217`, `UX-255`):
/// Enhance, Styles, Brushes, Shot Match, Remembered Tweaks, Export & Photos, and Advanced (with folded Media Tools).
struct SettingsEditingSection: View {
    let onRequestSectionReset: (_ sectionTitle: String, _ overriddenCount: Int, _ perform: @escaping () -> Void) -> Void

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var photosAlbumState = PhotosAlbumState()
    @StateObject private var autoBiasCount = AutoBiasCountState()

    @MainActor
    private final class PhotosAlbumState: ObservableObject {
        @Published var customMode = false
        @Published var customDraft = ""
    }

    @MainActor
    private final class AutoBiasCountState: ObservableObject {
        @Published var count: Int? = nil

        func refresh() {
            Task { [weak self] in
                let loaded = await Task.detached(priority: .utility) {
                    (try? AutoBiasStore.shared.entries().count) ?? 0
                }.value
                self?.count = loaded
            }
        }
    }

    private static let enhanceKeys = ["editing.enhance.stillSteps", "editing.enhance.videoSteps"]
    private static let stylesKeys = ["editing.stylePreviewDelay", "editing.styleAuto.method"]
    private static let shotMatchKeys = ["editing.shotMatch.defaultMode", "editing.shotMatch.skinAwareWhenFacesFound"]
    private static let exportKeys = [
        "export.photosAlbum",
        "export.copyCaptionAfterExport",
        "export.revealInFinderAfterExport",
        ExportLocationChoice.settingKey,
        FirstExportPreset.photoSettingKey,
        FirstExportPreset.videoSettingKey,
    ]
    private static let editingAdvancedKeys = [
        "editing.timeline.rippleDelete",
        "editing.crop.guide",
        "timeline.freezeFrame.defaultSeconds",
        "text.title.defaultDurationSeconds",
        "editing.history.maxEntries",
        "editing.history.coalesceMs",
        "tools.ffmpegPath",
        "tools.ffprobePath",
        "tools.developerMode",
    ]

    private var extraEditingAdvancedDescriptors: [SettingDescriptor] {
        SettingsRegistry.all.filter { descriptor in
            !LuttySettingsPanel.explicitlyPlacedKeys.contains(descriptor.key)
                && !Self.exportKeys.contains(descriptor.key)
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

    var body: some View {
        let enhanceOverrides = settings.overriddenCount(forKeys: Self.enhanceKeys)
        let stylesOverrides = settings.overriddenCount(forKeys: Self.stylesKeys)
        let brushOverrides = settings.overriddenCount(forKeys: LuttySettings.allBrushDefaultKeys)
        let shotMatchOverrides = settings.overriddenCount(forKeys: Self.shotMatchKeys)
        let exportOverrides = settings.overriddenCount(forKeys: Self.exportKeys)
        let extraAdvanced = extraEditingAdvancedDescriptors
        let allEditingAdvancedKeys = Self.editingAdvancedKeys + extraAdvanced.map(\.key)
        let editingAdvancedOverrides = settings.overriddenCount(forKeys: allEditingAdvancedKeys)

        let autoMethodTitle: String = switch settings.styleAutoMethod {
        case .balanced: "Balanced"
        case .subtle: "Subtle"
        case .levels: "Levels"
        }
        let shotMatchTitle = settings.shotMatchDefaultMode == .graded ? "Reference Grade" : "Source Only"
        let exportBase = settings.photosDestinationAlbum ?? "Recents"

        VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
            LuttyDisclosure("Enhance", id: "settings.editing.enhance", systemImage: "wand.and.rays",
                            detail: LuttySettingsPanel.disclosureDetail("\(settings.enhanceStillSteps.count) photo · \(settings.enhanceVideoSteps.count) video", overrides: enhanceOverrides)) {
                EnhanceSettings()
            }
            .resetAction(title: "Reset Enhance Defaults",
                         detail: "Restore default Enhance steps for photos and video.",
                         disabled: enhanceOverrides == 0) {
                onRequestSectionReset("Enhance", enhanceOverrides) {
                    settings.resetEnhanceSteps()
                    EnhanceFrontDoorStore.reset()
                }
            }

            LuttyDisclosure("Styles", id: "settings.editing.styles", systemImage: Page.looks.icon,
                            detail: LuttySettingsPanel.disclosureDetail(autoMethodTitle, overrides: stylesOverrides)) {
                VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                    LuttySettingSliderRow(key: "editing.stylePreviewDelay",
                                          value: $settings.stylePreviewDelay,
                                          fallbackRange: 0...2,
                                          fallbackStep: 0.1,
                                          fallbackResetTo: LuttySettings.defaultStylePreviewDelay) {
                        LuttySettingsPanel.formatSeconds($0)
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
                onRequestSectionReset("Styles", stylesOverrides) {
                    _ = try? settings.reset(keys: Self.stylesKeys)
                }
            }

            LuttyDisclosure("Brushes", id: "settings.editing.brushes", systemImage: "paintbrush.pointed",
                            detail: LuttySettingsPanel.disclosureDetail(brushOverrides == 0 ? "Default" : nil, overrides: brushOverrides)) {
                brushDefaultsSettings
            }
            .resetAction(title: "Reset Brush Defaults",
                         detail: "Restore factory Style and Retouch brush defaults.",
                         disabled: !settings.hasCustomBrushDefaults) {
                onRequestSectionReset("Brushes", brushOverrides) {
                    settings.resetBrushDefaults()
                }
            }

            LuttyDisclosure("Shot Match", id: "settings.editing.shotMatch", systemImage: "rectangle.split.2x1",
                            detail: LuttySettingsPanel.disclosureDetail(shotMatchTitle, overrides: shotMatchOverrides)) {
                shotMatchSettings
            }
            .resetAction(title: "Reset Shot Match Defaults",
                         detail: "Restore Include Reference Grade and Skin-Aware defaults.",
                         disabled: shotMatchOverrides == 0) {
                onRequestSectionReset("Shot Match", shotMatchOverrides) {
                    settings.resetShotMatchDefaults()
                }
            }

            let autoBiasDetail: String = if let savedCount = autoBiasCount.count {
                savedCount == 0 ? "None saved" : "\(savedCount) saved"
            } else {
                "None saved"
            }
            LuttyDisclosure("Remembered Tweaks", id: "settings.editing.myAuto", systemImage: "wand.and.stars",
                            detail: autoBiasDetail) {
                PersonalAutoSettings(showsTitle: false)
            }
            .onAppear { autoBiasCount.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: .luttyAutoBiasStoreDidChange)) { _ in
                autoBiasCount.refresh()
            }

            LuttyDisclosure("Export & Photos", id: "settings.editing.export", systemImage: "square.and.arrow.up",
                            detail: LuttySettingsPanel.disclosureDetail(exportBase, overrides: exportOverrides)) {
                exportAndPhotosSettings
            }
            .resetAction(title: "Reset Export & Photos",
                         detail: "Start new projects at the original size without location, restore None (Recents) album, turn off automatic caption copy, and turn on Finder reveal after export.",
                         disabled: !photosAlbumState.customMode && exportOverrides == 0) {
                onRequestSectionReset("Export & Photos", exportOverrides) {
                    photosAlbumState.customMode = false
                    photosAlbumState.customDraft = ""
                    settings.photosDestinationAlbum = nil
                    settings.copyCaptionAfterExport = false
                    settings.revealInFinderAfterExport = true
                    _ = try? settings.reset(keys: Self.exportKeys)
                }
            }

            LuttyDisclosure("Advanced", id: "settings.editing.advanced", systemImage: "gearshape.2",
                            detail: LuttySettingsPanel.disclosureDetail(editingAdvancedOverrides == 0 ? "Default" : nil, overrides: editingAdvancedOverrides)) {
                editingAdvancedControls(extraDescriptors: extraAdvanced)
            }
            .resetAction(title: "Reset Advanced Editing Settings",
                         detail: "Restore default timeline, crop guide, freeze-frame, title duration, history, FFmpeg/FFprobe, and developer settings.",
                         disabled: editingAdvancedOverrides == 0) {
                onRequestSectionReset("Editing Advanced", editingAdvancedOverrides) {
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
                title: "Close Gap After Delete",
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
                caption: "Change directly in Styles › Frame › Crop & Framing.",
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
            ) { LuttySettingsPanel.formatSeconds($0) }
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
            ) { LuttySettingsPanel.formatSeconds($0) }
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
            LuttyDivider()
            VStack(alignment: .leading, spacing: 10) {
                FFmpegControls(settings: settings)
            }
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

            LuttyDivider()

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
                if photosAlbumState.customMode { return .custom }
                guard let name = settings.photosDestinationAlbum, !name.isEmpty else { return .none }
                return name == "Lutty Exports" ? .luttyExports : .custom
            },
            set: { next in
                switch next {
                case .none:
                    photosAlbumState.customMode = false
                    settings.photosDestinationAlbum = nil
                case .luttyExports:
                    photosAlbumState.customMode = false
                    settings.photosDestinationAlbum = "Lutty Exports"
                case .custom:
                    photosAlbumState.customMode = true
                    if photosAlbumState.customDraft.isEmpty {
                        photosAlbumState.customDraft = settings.photosDestinationAlbum ?? ""
                    }
                }
            }
        )
    }

    /// Export handoff & Photos destination album settings (plan 88).
    private var exportAndPhotosSettings: some View {
        let albumOverridden = settings.isOverridden("export.photosAlbum")
        return VStack(alignment: .leading, spacing: 10) {
            LuttyChoiceSettingRow(key: FirstExportPreset.photoSettingKey)
            LuttyChoiceSettingRow(key: FirstExportPreset.videoSettingKey)
            LuttyChoiceSettingRow(key: ExportLocationChoice.settingKey)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    LuttySettingOverriddenDot(isOverridden: albumOverridden)
                    LuttyPicker("Photos album", selection: photosAlbumSelection,
                                choices: PhotosAlbumPreset.allCases.map { .init($0, $0.title) })
                        .accessibilityIdentifier("lutty.settings.export.photosAlbum")
                    LuttySettingRowResetButton(title: "Photos album", isOverridden: albumOverridden, defaultLabel: "None (Recents)") {
                        photosAlbumState.customMode = false
                        photosAlbumState.customDraft = ""
                        _ = try? settings.reset(key: "export.photosAlbum")
                    }
                }
                if photosAlbumSelection.wrappedValue == .custom {
                    TextField("Album name", text: Binding(
                        get: {
                            photosAlbumState.customMode
                                ? photosAlbumState.customDraft
                                : (settings.photosDestinationAlbum ?? "")
                        },
                        set: { value in
                            let limited = Self.truncateUTF8(value, maxBytes: 120)
                            photosAlbumState.customDraft = limited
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

            LuttySettingToggleRow(
                key: "export.revealInFinderAfterExport",
                isOn: $settings.revealInFinderAfterExport,
                title: "Reveal in Finder after export",
                tooltipTitle: "Reveal in Finder After Export",
                detail: "Opens Finder and selects exported files at the export location when an export finishes."
            )
            .accessibilityIdentifier("lutty.settings.export.revealInFinderAfterExport")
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
}

// MARK: - Cloud AI (`UX-120`, `UX-121`, Plan 117)

extension GenerationWorkspace {
    /// What is known about the OpenRouter key, for Settings and Privacy. It never claims a connection that wasn't tried.
    var keyStatus: (text: String, works: Bool) {
        if keyRejected { return ("Key not accepted", false) }
        if hasCredential {
            return (credentialSource == .gopass ? "Key read from gopass" : "Key saved in your keychain", true)
        }
        // Cloud AI reads the key when it opens, so until then only the choice of where it's kept is known.
        return (credentialSource == .disconnected ? "No key saved" : "Key not checked yet", false)
    }
}

/// Settings › Cloud AI tab: single source of truth for Cloud AI opt-in, OpenRouter credentials,
/// local spending limits & remote usage, defaults, and remote model shelves.
struct SettingsAISection: View {
    @ObservedObject var generation: GenerationWorkspace
    var loadsModels: Bool = true
    let onRequestSectionReset: (_ sectionTitle: String, _ overriddenCount: Int, _ perform: @escaping () -> Void) -> Void

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var modelSearch = ValueBox("")
    @StateObject private var uiState = UIState()

    private enum ActiveSheet: String, Identifiable {
        case key, budget
        var id: Self { self }
    }

    @MainActor
    private final class UIState: ObservableObject {
        @Published var activeSheet: ActiveSheet?
        @Published var checkingBalance = false
        @Published var disconnecting = false
        @Published var confirmingDisconnect = false
    }

    private static let defaultsKeys = [
        "ai.generation.defaultMode",
        "ai.generation.stripReferenceMetadata",
    ]

    private var openRouterStatus: (connected: Bool, badgeText: String) {
        (generation.credentialSource != .disconnected || generation.hasCredential, generation.keyStatus.text)
    }

    private var accountSummaryDetail: String {
        if !settings.cloudAIEnabled { return "Off" }
        return openRouterStatus.badgeText
    }

    private var budgetSummaryDetail: String {
        if let periodCap = generation.budget.periodUSD {
            return "\(generationMoney(generation.periodSpendUSD)) of \(generationMoney(periodCap))"
        }
        if let perJob = generation.budget.perJobUSD {
            return "\(generationMoney(perJob)) for one request"
        }
        if generation.periodSpendUSD > 0 {
            return "\(generationMoney(generation.periodSpendUSD)) spent"
        }
        return "No limit"
    }

    var body: some View {
        let status = openRouterStatus
        let accountOverrides = settings.overriddenCount(forKeys: ["ai.cloud.enabled"])
        let defaultsOverrides = settings.overriddenCount(forKeys: Self.defaultsKeys)

        VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
            LuttyDisclosure(
                "Cloud Access & Account",
                id: "settings.ai.account",
                systemImage: "cloud",
                detail: LuttySettingsPanel.disclosureDetail(accountSummaryDetail, overrides: accountOverrides)
            ) {
                cloudAccessAndAccountControls(status: status)
            }

            LuttyDisclosure(
                "Spending Limits & Usage",
                id: "settings.ai.budget",
                systemImage: "chart.bar",
                detail: budgetSummaryDetail
            ) {
                spendingLimitsAndUsageControls
            }

            LuttyDisclosure(
                "Defaults & Model Search",
                id: "settings.ai.search",
                systemImage: "slider.horizontal.3",
                detail: LuttySettingsPanel.disclosureDetail(modelSearch.value.isEmpty ? nil : modelSearch.value, overrides: defaultsOverrides)
            ) {
                defaultsAndSearchControls
            }
            .resetAction(
                title: "Reset Cloud AI Defaults",
                detail: "Start with Image, and remove private details from files you add.",
                disabled: defaultsOverrides == 0
            ) {
                onRequestSectionReset("Cloud AI Defaults", defaultsOverrides) {
                    _ = try? settings.reset(keys: Self.defaultsKeys)
                }
            }

            if settings.cloudAIEnabled {
                GenerationModelSettingsGroups(generation: generation, search: modelSearch.value, loadsModels: loadsModels)
            } else {
                // section-inventory: header. Calm zero-network note shown while Cloud AI is turned off.
                LuttyRowNote("Turn on Cloud AI above to browse models.")
                    .accessibilityIdentifier("lutty.settings.ai.modelsDisabledNote")
            }
        }
        .task {
            if loadsModels {
                await generation.open()
            }
        }
        .sheet(item: $uiState.activeSheet) { active in
            switch active {
            case .key: GenerationKeySheet(model: generation)
            case .budget:
                GenerationBudgetSheet(model: generation,
                                      suggestsLimit: generation.budget.perJobUSD == nil && generation.budget.periodUSD == nil)
            }
        }
    }

    private func cloudAccessAndAccountControls(status: (connected: Bool, badgeText: String)) -> some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttySettingToggleRow(
                key: "ai.cloud.enabled",
                isOn: $settings.cloudAIEnabled,
                title: "Use Cloud AI (OpenRouter)",
                caption: "A paid service that isn’t part of Lutty. While this is off, Lutty never contacts OpenRouter."
            )
            .accessibilityIdentifier("lutty.settings.ai.cloudEnabled")

            LuttyDivider()

            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                HStack(alignment: .center, spacing: 6) {
                    Text("OpenRouter key")
                        .font(LuttyTheme.bodyFont)
                        .foregroundStyle(LuttyTheme.primary)
                    Spacer(minLength: 4)
                    LuttyStatusPill(
                        status.badgeText,
                        tint: generation.keyStatus.works ? LuttyTheme.success : LuttyTheme.secondary,
                        style: .badge
                    )
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("OpenRouter key, \(status.badgeText)")
                .accessibilityIdentifier("lutty.settings.ai.openRouterStatus")

                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    LuttyIconButton(
                        title: status.connected ? "Change Key…" : "Connect Key…",
                        systemImage: "key",
                        detail: status.connected
                            ? "Use a different OpenRouter key."
                            : "Add the key from your OpenRouter account. It’s stored in your Mac’s keychain.",
                        prominent: !status.connected,
                        showsTitle: true
                    ) {
                        uiState.activeSheet = .key
                    }
                    .accessibilityIdentifier("lutty.settings.ai.manageKey")

                    if status.connected {
                        LuttyIconButton(
                            title: uiState.checkingBalance ? "Checking…" : "Check Balance",
                            systemImage: "gauge.medium",
                            detail: settings.cloudAIEnabled
                                ? "Ask OpenRouter for the limit and credit left on this key."
                                : "Turn on Cloud AI above to check your balance.",
                            showsTitle: true
                        ) {
                            Task {
                                uiState.checkingBalance = true
                                await generation.refreshKeyUsage()
                                uiState.checkingBalance = false
                            }
                        }
                        .disabled(!settings.cloudAIEnabled || !generation.hasCredential || uiState.checkingBalance)
                        .accessibilityIdentifier("lutty.settings.ai.checkBalance")

                        LuttyIconButton(
                            title: uiState.disconnecting ? "Disconnecting…" : GenerationDisconnect.title,
                            systemImage: "xmark.circle",
                            detail: GenerationDisconnect.detail(generation.credentialSource),
                            role: .destructive,
                            showsTitle: true
                        ) { uiState.confirmingDisconnect = true }
                        .disabled(uiState.disconnecting)
                        .generationDisconnectConfirmation(isPresented: $uiState.confirmingDisconnect,
                                                          source: generation.credentialSource) {
                            Task {
                                uiState.disconnecting = true
                                _ = await generation.updateKey(nil)
                                uiState.disconnecting = false
                            }
                        }
                        .accessibilityIdentifier("lutty.settings.ai.disconnect")
                    }
                }
            }
            .paletteSettingTarget("ai.openRouter.credentialSource")

            GenerationNoticeBanner(model: generation, perform: performNoticeAction)
                .accessibilityIdentifier("lutty.settings.ai.message")
        }
    }

    private func performNoticeAction(_ action: GenerationNotice.Action) {
        switch action {
        case .replaceKey: uiState.activeSheet = .key
        case .changeLimit: uiState.activeSheet = .budget
        case .turnOnCloudAI: settings.cloudAIEnabled = true
        case .checkOnOpenRouter: OpenRouterPage.activity.open()
        case .addCredit: OpenRouterPage.credits.open()
        case .tryAgain: generation.retryNotice()
        // Models and costs are chosen on the Cloud AI page, next to what they apply to.
        case .chooseModel:
            GenerationReviewButton.openModels(for: generation.activeDraft)
            workspace.page = .generation
        case .reviewAgain:
            workspace.page = .generation
            generation.review(folder: workspace.currentFolder)
        }
    }

    private var spendingLimitsAndUsageControls: some View {
        let budget = generation.budget
        let periodCap = budget.periodUSD
        let spendFraction: Double? = periodCap.flatMap { cap in
            let capDouble = NSDecimalNumber(decimal: cap).doubleValue
            guard capDouble > 0 else { return nil }
            let spentDouble = NSDecimalNumber(decimal: generation.periodSpendUSD).doubleValue
            return min(1.0, max(0.0, spentDouble / capDouble))
        }

        return VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Spent from Lutty: " + budget.spentText(generation.periodSpendUSD))
                    .font(LuttyTheme.secondaryFont.weight(.medium).monospacedDigit())
                    .foregroundStyle(LuttyTheme.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lutty.settings.ai.periodSpend")
                if let spendFraction {
                    ProgressView(value: spendFraction)
                        .tint(spendFraction >= 0.9 ? LuttyTheme.warning : LuttyTheme.accent)
                        .accessibilityLabel("Cloud AI spending against your limit")
                        .accessibilityValue("\(Int((spendFraction * 100).rounded())) percent")
                }
            }

            VStack(spacing: 0) {
                LuttyValueRow("For one request", value: budget.perJobUSD.map(generationMoney) ?? "No limit")
                LuttyValueRow("In total", value: periodCap.map { "\(generationMoney($0)) \(budget.periodText)" } ?? "No limit")
                if let usage = generation.keyUsage {
                    LuttyValueRow("Limit set on OpenRouter", value: usage.limitUSD.map(generationMoney) ?? "No limit")
                    if let remaining = usage.remainingUSD {
                        LuttyValueRow("Left on OpenRouter", value: generationMoney(remaining))
                    }
                }
            }

            LuttyIconButton(
                title: periodCap == nil && budget.perJobUSD == nil ? "Set Limit…" : "Change Limits…",
                systemImage: "slider.horizontal.3",
                detail: "Lutty stops before a request that could go over a limit.",
                showsTitle: true
            ) {
                uiState.activeSheet = .budget
            }
            .accessibilityIdentifier("lutty.settings.ai.editLimits")
        }
    }

    private var defaultsAndSearchControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttySettingPickerRow(
                key: "ai.generation.defaultMode",
                selection: $settings.generationDefaultMode,
                choices: [.init(.image, "Image"), .init(.video, "Video")],
                title: "Default Cloud AI mode"
            )
            LuttySettingToggleRow(
                key: "ai.generation.stripReferenceMetadata",
                isOn: $settings.stripGenerationReferenceMetadata,
                title: "Strip metadata from uploaded references",
                caption: "Removes the location and camera details from pictures you add before they’re sent."
            )
            .accessibilityIdentifier("lutty.settings.ai.stripReferenceMetadata")
            LuttyDivider()
            GenerationModelSettingsControls(generation: generation, search: $modelSearch.value)
        }
    }
}

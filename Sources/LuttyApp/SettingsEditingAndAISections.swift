import LuttyCore
import SwiftUI

/// Settings › Editing tab (`UX-121`, `UX-122`, `UX-125`, `UX-217`, `UX-255`):
/// Enhance, Styles, Brushes, Shot Match, Remembered Tweaks, Place Names, Export & Photos, Media Tools, and Advanced.
struct SettingsEditingSection: View {
    @ObservedObject var placeNames: PlaceNameStore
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
            !LuttySettingsPanel.explicitlyPlacedKeys.contains(descriptor.key)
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

            LuttyDisclosure("Place Names", id: "settings.editing.places", systemImage: "mappin.and.ellipse",
                            detail: LuttySettingsPanel.disclosureDetail(placesBase, overrides: settings.isOverridden("media.placeNames.enabled") ? 1 : 0)) {
                placeNamesSettings
            }
            .resetAction(title: "Reset Place Names Setting",
                         detail: "Turn off place-name lookups without deleting saved place names.",
                         disabled: !settings.lookUpPlaceNames) {
                _ = try? settings.reset(key: "media.placeNames.enabled")
            }

            LuttyDisclosure("Export & Photos", id: "settings.editing.export", systemImage: "square.and.arrow.up",
                            detail: LuttySettingsPanel.disclosureDetail(exportBase, overrides: exportOverrides)) {
                exportAndPhotosSettings
            }
            .resetAction(title: "Reset Export & Photos",
                         detail: "Restore None (Recents) album and turn off automatic caption copy.",
                         disabled: !photosAlbumState.customMode && exportOverrides == 0) {
                onRequestSectionReset("Export & Photos", exportOverrides) {
                    photosAlbumState.customMode = false
                    photosAlbumState.customDraft = ""
                    settings.photosDestinationAlbum = nil
                    settings.copyCaptionAfterExport = false
                }
            }

            LuttyDisclosure("Media Tools", id: "settings.editing.mediaTools", systemImage: "wrench.and.screwdriver",
                            detail: LuttySettingsPanel.disclosureDetail(mediaToolsBase, overrides: mediaToolsOverrides)) {
                VStack(alignment: .leading, spacing: 10) {
                    FFmpegControls(settings: settings)
                }
            }
            .resetAction(title: "Reset Media Tools",
                         detail: "Clear custom FFmpeg and FFprobe paths to use Automatic.",
                         disabled: settings.ffmpegPath == nil && settings.ffprobePath == nil) {
                onRequestSectionReset("Media Tools", mediaToolsOverrides) {
                    settings.configureMediaTools(ffmpeg: "", ffprobe: "")
                }
            }

            LuttyDisclosure("Advanced", id: "settings.editing.advanced", systemImage: "gearshape.2",
                            detail: LuttySettingsPanel.disclosureDetail(editingAdvancedOverrides == 0 ? "Default" : nil, overrides: editingAdvancedOverrides)) {
                editingAdvancedControls(extraDescriptors: extraAdvanced)
            }
            .resetAction(title: "Reset Advanced Editing Settings",
                         detail: "Restore default timeline, crop guide, freeze-frame, title duration, history, and developer settings.",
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
                .buttonStyle(LuttyLinkButtonStyle())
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
}

// MARK: - AI Generation (`UX-120`, `UX-121`)

/// Settings › AI Generation tab: OpenRouter connection, default mode, and remote model shelves.
struct SettingsAISection: View {
    @ObservedObject var generation: GenerationWorkspace
    var loadsModels: Bool = true

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var modelSearch = ValueBox("")

    private var openRouterStatusSummary: (connected: Bool, sourceLabel: String) {
        switch generation.credentialSource {
        case .keychain: (true, "Keychain")
        case .gopass: (true, "gopass")
        case .disconnected:
            generation.hasCredential ? (true, "Keychain") : (false, "Disconnected")
        }
    }

    var body: some View {
        let status = openRouterStatusSummary
        let aiOverrides = settings.overriddenCount(forKeys: ["ai.generation.defaultMode"])

        VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
            LuttyDisclosure("Connection & Defaults", id: "settings.ai.search", systemImage: "slider.horizontal.3",
                            detail: LuttySettingsPanel.disclosureDetail(modelSearch.value.isEmpty ? nil : modelSearch.value, overrides: aiOverrides)) {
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
                    .accessibilityIdentifier("lutty.settings.ai.openRouterStatus")
                    LuttySettingPickerRow(
                        key: "ai.generation.defaultMode",
                        selection: $settings.generationDefaultMode,
                        choices: [.init(.image, "Image"), .init(.video, "Video")],
                        title: "Default mode"
                    )
                    LuttyDivider()
                    GenerationModelSettingsControls(generation: generation, search: $modelSearch.value)
                }
            }
            GenerationModelSettingsGroups(generation: generation, search: modelSearch.value, loadsModels: loadsModels)
        }
    }
}

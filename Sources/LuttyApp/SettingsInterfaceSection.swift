import AppKit
import LuttyCamera
import LuttyCore
import LuttyDesignSystem
import LuttyRecord
import LuttySettings
import SwiftUI
import LuttyUnify

/// Settings › Interface tab (`UX-118`, `UX-121`, `UX-122`, `UX-125`, `UX-256`):
/// Appearance, General, Tooltips, Workspace Layout (with Overlays), and Advanced.
struct SettingsInterfaceSection: View {
    let layout: LayoutPreferenceAdapter
    let onOpenSection: (SettingsSection, String?) -> Void
    let onRequestSectionReset: (_ sectionTitle: String, _ overriddenCount: Int, _ perform: @escaping () -> Void) -> Void

    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace

    private static let appearanceKeys = ["appearance.theme", "appearance.showArt", "appearance.notifications.longJobs"]
    private static let generalKeys = [
        "interface.reopenLastProject",
        DontSaveChoice.settingKey,
        "general.recentFolders.limit",
        ValueScrollChoice.settingKey,
        "appearance.tips.enabled",
    ]
    private static let cameraKeys = [
        "camera.onConnect",
        "camera.importFolder",
        ArrivalDraftController.SettingKeys.card,
        ArrivalDraftController.SettingKeys.photos,
        ArrivalDraftController.SettingKeys.folderEnabled,
        ArrivalDraftController.SettingKeys.folderPath,
    ]
    private static let menuBarKeys = [
        "record.menuBar.enabled",
        "record.menuBar.afterCapture",
        "record.menuBar.countdown",
        "record.menuBar.dropAction",
        "record.menuBar.optionClickAction",
    ]
    private static let tooltipKeys = ["appearance.tooltips.visibility", "appearance.tooltips.delay", "appearance.tooltips.duration"]
    private static let layoutKeys = [
        "appearance.layout.showLanes", "appearance.layout.selector",
        "appearance.layout.fullStripForVideo", "appearance.layout.gridFraction",
        "appearance.layout.side", "appearance.layout.previewArrangement", "appearance.layout.multiPerPage",
        "appearance.layout.multiStyle", "appearance.layout.profileGridAspect",
        "appearance.layout.infoOverlayAnchor", "appearance.layout.infoOverlayHidden",
        ExpandPreviewChoice.settingKey, MediaOpeningZoom.settingKey,
    ]
    private static let interfaceAdvancedKeys = [
        "appearance.viewer.sdrViewingTransform", "appearance.viewer.surface", "cache.preview.maxMB", "cache.mkv.maxMB",
    ]

    private var defaultThemeName: String {
        SettingsRegistry.descriptor(for: "appearance.theme")
            .map { LuttySettings.formatSettingValue($0.defaultValue, descriptor: $0) } ?? "default"
    }

    private var extraInterfaceAdvancedDescriptors: [SettingDescriptor] {
        SettingsRegistry.all.filter { descriptor in
            !LuttySettingsPanel.explicitlyPlacedKeys.contains(descriptor.key)
                && !Self.generalKeys.contains(descriptor.key)
                && (descriptor.section == .appearance || descriptor.section == .general
                    || (descriptor.section == .advanced && descriptor.key.hasPrefix("appearance.")))
        }
        .sorted { ($0.order, $0.key) < ($1.order, $1.key) }
    }

    var body: some View {
        let appearanceOverrides = settings.overriddenCount(forKeys: Self.appearanceKeys)
        let generalOverrides = settings.overriddenCount(forKeys: Self.generalKeys)
        let cameraOverrides = settings.overriddenCount(forKeys: Self.cameraKeys)
        let menuBarOverrides = settings.overriddenCount(forKeys: Self.menuBarKeys)
        let tooltipOverrides = settings.overriddenCount(forKeys: Self.tooltipKeys)
        let layoutOverrides = settings.overriddenCount(forKeys: Self.layoutKeys)
        let extraAdvanced = extraInterfaceAdvancedDescriptors
        let allInterfaceAdvancedKeys = Self.interfaceAdvancedKeys + extraAdvanced.map(\.key)
        let interfaceAdvancedOverrides = settings.overriddenCount(forKeys: allInterfaceAdvancedKeys)
        let layoutSummary = "\(MediaSelector.title(layout.current.selector.resolvedAppSize)) · \(layout.current.side == .left ? "Left" : "Right")"

        VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
            LuttyDisclosure("Appearance", id: "settings.ui.appearance", systemImage: "circle.lefthalf.filled",
                            detail: LuttySettingsPanel.disclosureDetail(settings.appearance.title, overrides: appearanceOverrides)) {
                appearanceControls
            }
            .resetAction(title: "Reset Appearance",
                         detail: "Restore the \(defaultThemeName) theme, tab artwork and notification defaults.",
                         disabled: appearanceOverrides == 0) {
                onRequestSectionReset("Appearance", appearanceOverrides) {
                    settings.resetAppearance()
                }
            }

            LuttyDisclosure("General", id: "settings.interface.general", systemImage: "gearshape",
                            detail: LuttySettingsPanel.disclosureDetail(
                                settings.reopenLastProject ? "Opens last project" : "Opens Project Hub",
                                overrides: generalOverrides)) {
                generalControls
            }
            .resetAction(title: "Reset General",
                         detail: "Restore the defaults for reopening your last project, Don’t Save, recent folders, scrolling and tips.",
                         disabled: generalOverrides == 0) {
                onRequestSectionReset("General", generalOverrides) {
                    settings.resetGeneral()
                }
            }

            LuttyDisclosure("Camera", id: "settings.interface.camera", systemImage: "camera",
                            detail: LuttySettingsPanel.disclosureDetail(cameraSummary, overrides: cameraOverrides)) {
                CameraSettingsControls(arrivalDrafts: workspace.cameraDesk.arrivalDrafts)
            }
            .resetAction(title: "Reset Camera",
                         detail: "Restore default camera connection, import folder, and draft preparation settings.",
                         disabled: cameraOverrides == 0) {
                onRequestSectionReset("Camera", cameraOverrides) {
                    settings.resetCamera()
                }
            }

            LuttyDisclosure("Menu Bar Companion", id: "settings.interface.menuBar", systemImage: "menubar.rectangle",
                            detail: LuttySettingsPanel.disclosureDetail(settings.menuBarEnabled ? "Shown" : "Hidden", overrides: menuBarOverrides)) {
                menuBarControls
            }
            .resetAction(title: "Reset Menu Bar Companion",
                         detail: "Restore default menu bar icon, quick capture, drag-and-drop, and Option-click settings.",
                         disabled: menuBarOverrides == 0) {
                onRequestSectionReset("Menu Bar Companion", menuBarOverrides) {
                    settings.resetMenuBar()
                }
            }

            LuttyDisclosure("Tooltips", id: "settings.ui.tooltips", systemImage: "text.bubble",
                            detail: LuttySettingsPanel.disclosureDetail(settings.tooltips.visibility.title, overrides: tooltipOverrides)) {
                tooltipControls
            }
            .resetAction(title: "Reset Tooltips",
                         detail: "Restore default tooltip visibility and timing.",
                         disabled: tooltipOverrides == 0 && settings.tooltips == TooltipPreferences()) {
                onRequestSectionReset("Tooltips", tooltipOverrides) {
                    settings.resetTooltips()
                }
            }

            LuttyDisclosure("Workspace Layout", id: "settings.ui.layout", systemImage: "rectangle.3.group",
                            detail: LuttySettingsPanel.disclosureDetail(layoutSummary, overrides: layoutOverrides)) {
                layoutControls
            }
            .resetAction(title: "Reset Workspace Layout",
                         detail: "Restore the default Media Tray, lanes, inspector, preview, overlays, opening zoom and Expand Preview.",
                         disabled: layout.current == LayoutPreferences.defaults && layoutOverrides == 0) {
                onRequestSectionReset("Workspace Layout", layoutOverrides) {
                    layout.change { $0.reset() }
                    _ = try? settings.reset(keys: [ExpandPreviewChoice.settingKey, MediaOpeningZoom.settingKey])
                }
            }

            LuttyDisclosure("Advanced", id: "settings.interface.advanced", systemImage: "gearshape.2",
                            detail: LuttySettingsPanel.disclosureDetail(interfaceAdvancedOverrides == 0 ? "Default" : nil, overrides: interfaceAdvancedOverrides)) {
                interfaceAdvancedControls(extraDescriptors: extraAdvanced)
            }
            .resetAction(title: "Reset Advanced Interface Settings",
                         detail: "Restore the default preview colour depth, SDR viewing and cache sizes.",
                         disabled: interfaceAdvancedOverrides == 0) {
                onRequestSectionReset("Interface Advanced", interfaceAdvancedOverrides) {
                    _ = try? settings.reset(keys: allInterfaceAdvancedKeys)
                }
            }
        }
    }

    private var generalControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttySettingToggleRow(
                key: "interface.reopenLastProject",
                isOn: $settings.reopenLastProject
            )
            .accessibilityIdentifier("lutty.settings.interface.reopenLastProject")
            LuttyChoiceSettingRow(key: DontSaveChoice.settingKey)
            LuttyChoiceSettingRow(key: ValueScrollChoice.settingKey)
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
                title: "Show tips in the status bar"
            )
            .accessibilityIdentifier("lutty.settings.general.timelyTips")
        }
    }

    private var cameraSummary: String {
        let store = SettingsStore.shared
        let enabledCount = [
            store.bool(for: ArrivalDraftController.SettingKeys.card),
            store.bool(for: ArrivalDraftController.SettingKeys.photos),
            store.bool(for: ArrivalDraftController.SettingKeys.folderEnabled),
        ].filter { $0 }.count
        if enabledCount == 0 {
            return "Prepare drafts off"
        }
        return enabledCount == 1 ? "1 draft source on" : "\(enabledCount) draft sources on"
    }

    private var menuBarAfterCaptureChoices: [LuttyChoice<String>] {
        if let choices = SettingsRegistry.descriptor(for: "record.menuBar.afterCapture")?.choices, !choices.isEmpty {
            return choices.map { LuttyChoice($0.value, $0.title) }
        }
        return [
            LuttyChoice(MenuBarAfterCaptureAction.review.rawValue, MenuBarAfterCaptureAction.review.displayTitle),
            LuttyChoice(MenuBarAfterCaptureAction.composite.rawValue, MenuBarAfterCaptureAction.composite.displayTitle),
            LuttyChoice(MenuBarAfterCaptureAction.stayHidden.rawValue, MenuBarAfterCaptureAction.stayHidden.displayTitle),
        ]
    }

    private var menuBarDropActionChoices: [LuttyChoice<String>] {
        if let choices = SettingsRegistry.descriptor(for: "record.menuBar.dropAction")?.choices, !choices.isEmpty {
            return choices.map { LuttyChoice($0.value, $0.title) }
        }
        return [
            LuttyChoice(MenuBarDropAction.open.rawValue, MenuBarDropAction.open.displayTitle),
            LuttyChoice(MenuBarDropAction.enhance.rawValue, MenuBarDropAction.enhance.displayTitle),
            LuttyChoice(MenuBarDropAction.enhanceExport.rawValue, MenuBarDropAction.enhanceExport.displayTitle),
            LuttyChoice(MenuBarDropAction.quickExport.rawValue, MenuBarDropAction.quickExport.displayTitle),
        ]
    }

    private var menuBarOptionClickChoices: [LuttyChoice<String>] {
        if let choices = SettingsRegistry.descriptor(for: "record.menuBar.optionClickAction")?.choices, !choices.isEmpty {
            return choices.map { LuttyChoice($0.value, $0.title) }
        }
        return [
            LuttyChoice(MenuBarOptionClickAction.recordLast.rawValue, MenuBarOptionClickAction.recordLast.displayTitle),
            LuttyChoice(MenuBarOptionClickAction.toggleOnAir.rawValue, MenuBarOptionClickAction.toggleOnAir.displayTitle),
            LuttyChoice(MenuBarOptionClickAction.openLutty.rawValue, MenuBarOptionClickAction.openLutty.displayTitle),
        ]
    }

    private var menuBarControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttySettingToggleRow(
                key: "record.menuBar.enabled",
                isOn: $settings.menuBarEnabled,
                title: "Show the menu bar companion",
                caption: "Keep Lutty in the macOS menu bar for quick capture, Stream controls, export handoff, and file drops. Active recordings always show a menu bar indicator."
            )
            .accessibilityIdentifier("lutty.settings.interface.menuBarEnabled")
            LuttySettingPickerRow(
                key: "record.menuBar.afterCapture",
                selection: $settings.menuBarAfterCapture,
                choices: menuBarAfterCaptureChoices,
                title: "After quick capture"
            )
            .accessibilityIdentifier("lutty.settings.interface.menuBarAfterCapture")
            LuttySettingToggleRow(
                key: "record.menuBar.countdown",
                isOn: $settings.menuBarCountdown,
                title: "Countdown before quick capture",
                caption: "Show a 3-second countdown before menu bar captures start."
            )
            .accessibilityIdentifier("lutty.settings.interface.menuBarCountdown")
            LuttySettingPickerRow(
                key: "record.menuBar.dropAction",
                selection: $settings.menuBarDropAction,
                choices: menuBarDropActionChoices,
                title: "Drop files onto icon"
            )
            .accessibilityIdentifier("lutty.settings.interface.menuBarDropAction")
            LuttySettingPickerRow(
                key: "record.menuBar.optionClickAction",
                selection: $settings.menuBarOptionClickAction,
                choices: menuBarOptionClickChoices,
                title: "Option-click icon"
            )
            .accessibilityIdentifier("lutty.settings.interface.menuBarOptionClickAction")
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
                themeSwatch("Surface", color: LuttyTheme.surface)
                themeSwatch("Accent", color: LuttyTheme.accent)
            }
            LuttySettingToggleRow(key: "appearance.showArt", isOn: $settings.showArt, title: "Tab artwork")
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
                                  title: "Media Tray",
                                  isOverriddenOverride: preferences.selector.resolvedAppSize != LayoutPreferences.defaults.selector,
                                  onReset: { layout.change { $0.setSelector(LayoutPreferences.defaults.selector) } })
            LuttySettingToggleRow(key: "appearance.layout.fullStripForVideo",
                                  isOn: layout.binding({ $0.fullStripForVideo }, { $0.setFullStripForVideo($1) }),
                                  title: "Full strip for video",
                                  isOverriddenOverride: preferences.fullStripForVideo,
                                  onReset: { layout.change { $0.setFullStripForVideo(false) } })
                .accessibilityIdentifier("lutty.settings.layout.fullStripForVideo")
            LuttySettingSliderRow(key: "appearance.layout.gridFraction",
                                  value: layout.binding({ $0.gridFraction }, { $0.setGridFraction($1) }),
                                  fallbackRange: LayoutPreferences.gridFractionRange,
                                  fallbackStep: LayoutPreferences.gridFractionStep,
                                  fallbackResetTo: LayoutPreferences.defaultGridFraction,
                                  title: "Grid height",
                                  isOverriddenOverride: abs(preferences.gridFraction - LayoutPreferences.defaultGridFraction) > 0.001) {
                $0.formatted(.percent.precision(.fractionLength(0)))
            }
            .luttyDisabled(reason: preferences.selector == .grid
                ? nil : "Choose the Grid Media Tray to set its share.")
            if preferences.selector == .grid {
                LuttyRowNote("The grid takes " + preferences.gridFraction.formatted(.percent.precision(.fractionLength(0)))
                             + " of the column. The preview keeps at least 120 points.")
            }
            LuttySettingPickerRow(key: "appearance.layout.side",
                                  selection: layout.binding({ $0.side }, { $0.setSide($1) }),
                                  choices: [.init(.left, "Left"), .init(.right, "Right")],
                                  title: "Inspector side",
                                  isOverriddenOverride: preferences.side != LayoutPreferences.defaults.side,
                                  onReset: { layout.change { $0.setSide(LayoutPreferences.defaults.side) } })
                .accessibilityIdentifier("lutty.settings.layout.side")
            LuttySettingPickerRow(key: "appearance.layout.previewArrangement",
                                  selection: layout.binding({ $0.arrangement }, { $0.setArrangement($1) }),
                                  choices: [.init(.single, "Single"), .init(.multi, "Multi")],
                                  title: "Preview layout",
                                  isOverriddenOverride: preferences.arrangement != LayoutPreferences.defaults.arrangement,
                                  onReset: { layout.change { $0.setArrangement(LayoutPreferences.defaults.arrangement) } })
            let perPageValues = SettingsRegistry.descriptor(for: "appearance.layout.multiPerPage")?.allowedIntChoices
                ?? LayoutPreferences.multiPerPageChoices
            LuttySettingPickerRow(key: "appearance.layout.multiPerPage",
                                  selection: layout.binding({ $0.multiPerPage }, { $0.setMultiPerPage($1) }),
                                  choices: perPageValues.map { .init($0, "\($0)") },
                                  title: "Files per page in Multi",
                                  isOverriddenOverride: preferences.multiPerPage != LayoutPreferences.defaults.multiPerPage,
                                  onReset: { layout.change { $0.setMultiPerPage(LayoutPreferences.defaults.multiPerPage) } })
            LuttySettingPickerRow(key: "appearance.layout.multiStyle",
                                  selection: layout.binding({ $0.multiStyle }, { $0.setMultiStyle($1) }),
                                  choices: [.init(.compare, "Compare"), .init(.profileGrid, "Profile Grid")],
                                  title: "Multi style",
                                  isOverriddenOverride: preferences.multiStyle != LayoutPreferences.defaults.multiStyle,
                                  onReset: { layout.change { $0.setMultiStyle(LayoutPreferences.defaults.multiStyle) } })
            LuttySettingPickerRow(key: "appearance.layout.profileGridAspect",
                                  selection: layout.binding({ $0.profileGridAspect }, { $0.setProfileGridAspect($1) }),
                                  choices: [.init(.threeByFour, "3:4"), .init(.fourByFive, "4:5"), .init(.square, "1:1")],
                                  title: "Profile Grid shape",
                                  isOverriddenOverride: preferences.profileGridAspect != LayoutPreferences.defaults.profileGridAspect,
                                  onReset: { layout.change { $0.setProfileGridAspect(LayoutPreferences.defaults.profileGridAspect) } })
            LuttyChoiceSettingRow(key: MediaOpeningZoom.settingKey)
            LuttyChoiceSettingRow(key: ExpandPreviewChoice.settingKey)
            ForEach(PreviewOverlay.allCases, id: \.self) { overlay in
                overlayRow(overlay)
            }
            LuttyToggleRow(title: "Show 3:4 grid crop on Reel guide",
                           isOn: layout.binding({ $0.showReelGridCrop }, { $0.setShowReelGridCrop($1) }),
                           detail: "The Reel safe-zone guide also marks the part your profile grid shows.")
            Button("Reset UI", action: workspace.resetUI)
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Reset UI", detail: workspace.resetUIDetail, action: .resetUI)
                .accessibilityIdentifier("lutty.settings.layout.resetUI")
        }
    }

    private func overlayRow(_ overlay: PreviewOverlay) -> some View {
        let anchor = layout.binding({ $0.placement(for: overlay).anchor }, { $0.moveOverlay(overlay, to: $1) })
        let shown = layout.binding({ !$0.placement(for: overlay).hidden }, { $0.setOverlayHidden(!$1, for: overlay) })
        let name = overlay.title.lowercased()
        return VStack(alignment: .leading, spacing: 6) {
            if overlay == .info {
                LuttySettingPickerRow(
                    key: "appearance.layout.infoOverlayAnchor",
                    selection: anchor,
                    choices: OverlayAnchor.allCases.map { .init($0, $0.title) },
                    title: "\(overlay.title) overlay position",
                    detail: overlay.detail,
                    isOverriddenOverride: layout.current.placement(for: .info).anchor != PreviewOverlay.info.defaultPlacement.anchor,
                    onReset: { layout.change { $0.moveOverlay(.info, to: PreviewOverlay.info.defaultPlacement.anchor) } }
                )
                LuttySettingToggleRow(
                    key: "appearance.layout.infoOverlayHidden",
                    isOn: shown,
                    title: "Show \(name) overlay",
                    tooltipTitle: "Show \(overlay.title) Overlay",
                    detail: overlay.detail,
                    isOverriddenOverride: layout.current.placement(for: .info).hidden != PreviewOverlay.info.defaultPlacement.hidden,
                    onReset: { layout.change { $0.setOverlayHidden(PreviewOverlay.info.defaultPlacement.hidden, for: .info) } }
                )
            } else {
                LuttyPicker("\(overlay.title) overlay position", selection: anchor,
                            choices: OverlayAnchor.allCases.map { .init($0, $0.title) },
                            accessibilityTitle: "\(overlay.title) overlay position")
                    .optionTooltip("\(overlay.title) Overlay", detail: overlay.detail)
                LuttyToggleRow(title: "Show \(name) overlay", isOn: shown,
                               tooltipTitle: "Show \(overlay.title) Overlay", detail: overlay.detail)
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
            .init("sdr", "16-Bit SDR"),
            .init("10bit", "10-Bit SDR"),
            .init("8bit", "8-Bit SDR"),
        ]
        let sdrLabel = settings.sdrViewingTransform == .bt1886 ? "BT.1886" : "Standard"

        return VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttySettingLinkRow(
                key: "appearance.viewer.sdrViewingTransform",
                title: "SDR viewing",
                valueText: sdrLabel,
                scope: "App",
                caption: "Change from View › SDR Viewing. Applies to the preview without altering exports."
            )
            LuttySettingPickerRow(
                key: "appearance.viewer.surface",
                selection: $settings.viewerSurface,
                choices: viewerSurfaceChoices,
                title: "Preview colour depth"
            )
            LuttySettingIntRow(
                key: "cache.preview.maxMB",
                value: Binding(
                    get: { settings.previewCacheMaxMB },
                    set: { settings.previewCacheMaxMB = $0 }
                ),
                title: "Preview disk cache",
                choices: LuttySettingIntRow.cacheSizeChoices(current: settings.previewCacheMaxMB, presets: [512, 1024, 2048, 4096, 8192, 16384])
            )
            LuttySettingIntRow(
                key: "cache.mkv.maxMB",
                value: Binding(
                    get: { settings.mkvCacheMaxMB },
                    set: { settings.mkvCacheMaxMB = $0 }
                ),
                title: "MKV prepared-video cache",
                choices: LuttySettingIntRow.cacheSizeChoices(current: settings.mkvCacheMaxMB, presets: [1024, 2048, 5120, 10240, 20480, 40960])
            )
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Analysis cache")
                    .font(LuttyTheme.bodyFont)
                    .foregroundStyle(LuttyTheme.primary)
                Spacer(minLength: 4)
                Button("On-Device Models →") {
                    onOpenSection(.models, "settings.models.storage")
                }
                .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                .optionTooltip(
                    "Analysis Cache",
                    detail: "Configure the on-device model analysis cache limit or empty cached analysis in Settings › On-Device Models › Storage."
                )
                .accessibilityIdentifier("lutty.settings.interface.analysisCacheLink")
            }
            .frame(minHeight: LuttyTheme.formRowHeight)
            ForEach(extraDescriptors) { descriptor in
                LuttyRegistrySettingRow(descriptor: descriptor)
            }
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
                                  accessibilityTitle: "Tooltip Hover Delay") { LuttySettingsPanel.formatSeconds($0) }
            LuttySettingSliderRow(key: "appearance.tooltips.duration",
                                  value: $settings.tooltips.duration,
                                  fallbackRange: 0.5...5,
                                  fallbackStep: 0.1,
                                  fallbackResetTo: TooltipPreferences().duration,
                                  title: "Time before fading",
                                  accessibilityTitle: "Tooltip Display Time") { LuttySettingsPanel.formatSeconds($0) }
                .disabled(settings.tooltips.visibility != .timed)
                .opacity(settings.tooltips.visibility == .timed ? 1.0 : 0.5)
            Label("Hover to preview", systemImage: "cursorarrow")
                .padding(7)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.badgeCornerRadius) }
                .optionTooltip("Tooltip Preview", detail: "This uses the current timing and appearance.")
        }
    }
}

/// Controls inside Settings › Camera: camera connection, import folder, and Prepare Drafts sources.
private struct CameraSettingsControls: View {
    @ObservedObject var arrivalDrafts: ArrivalDraftController
    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace

    var body: some View {
        let cardOn = Binding<Bool>(
            get: { settings.value(forKey: ArrivalDraftController.SettingKeys.card)?.boolValue ?? false },
            set: { _ = try? settings.setValue(.bool($0), forKey: ArrivalDraftController.SettingKeys.card) }
        )
        let photosOn = Binding<Bool>(
            get: { settings.value(forKey: ArrivalDraftController.SettingKeys.photos)?.boolValue ?? false },
            set: { arrivalDrafts.setPhotosEnabled($0) }
        )
        let folderOn = Binding<Bool>(
            get: { settings.value(forKey: ArrivalDraftController.SettingKeys.folderEnabled)?.boolValue ?? false },
            set: { _ = try? settings.setValue(.bool($0), forKey: ArrivalDraftController.SettingKeys.folderEnabled) }
        )
        let folderPath = settings.value(forKey: ArrivalDraftController.SettingKeys.folderPath)?.optionalStringValue
        let folderOverridden = settings.isOverridden(ArrivalDraftController.SettingKeys.folderPath)

        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            ForEach(["camera.onConnect", "camera.importFolder"], id: \.self) { key in
                if let descriptor = SettingsRegistry.descriptor(for: key) {
                    LuttyRegistrySettingRow(descriptor: descriptor)
                        .accessibilityIdentifier("lutty.settings.\(key)")
                }
            }

            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                Text("Prepare Drafts")
                    .font(LuttyTheme.eyebrowFont)
                    .foregroundStyle(LuttyTheme.muted)
                    .textCase(.uppercase)
                    .tracking(0.8)
                    .padding(.top, 4)

                LuttyRowNote("While Lutty is open, Lutty copies new photos and clips into Drafts, including alternatives and RAW companions. Sources arriving together share a draft with up to ten picks and your last Camera look and destination.")

                LuttySettingToggleRow(
                    key: ArrivalDraftController.SettingKeys.card,
                    isOn: cardOn,
                    title: "Camera cards"
                )
                .accessibilityIdentifier("lutty.settings.camera.drafts.card")

                LuttySettingToggleRow(
                    key: ArrivalDraftController.SettingKeys.photos,
                    isOn: photosOn,
                    title: "iPhone and Photos"
                )
                .accessibilityIdentifier("lutty.settings.camera.drafts.photos")

                if photosOn.wrappedValue, arrivalDrafts.photosAccess == .notAsked {
                    LuttyBanner(
                        severity: .info,
                        title: "Allow Apple Photos access",
                        message: "Allow Lutty to read Apple Photos so new photos and clips there become drafts. Your iPhone on a cable still works.",
                        actionTitle: "Allow Photos",
                        action: { arrivalDrafts.requestPhotosAccess() },
                        dismissal: .whileTrue("Clears once you answer macOS.")
                    )
                    .accessibilityIdentifier("lutty.settings.camera.drafts.photosAllow")
                } else if photosOn.wrappedValue, arrivalDrafts.photosAccess == .refused {
                    LuttyBanner(
                        severity: .warning,
                        title: "Apple Photos access is off",
                        message: "Allow Lutty in System Settings › Privacy & Security › Photos to prepare drafts from Apple Photos. Your iPhone on a cable still works.",
                        actionTitle: "System Settings",
                        action: { workspace.cameraDesk.openPhotosSettings() },
                        dismissal: .whileTrue("Clears when Apple Photos access is allowed.")
                    )
                    .accessibilityIdentifier("lutty.settings.camera.drafts.photosPermission")
                }

                LuttySettingToggleRow(
                    key: ArrivalDraftController.SettingKeys.folderEnabled,
                    isOn: folderOn,
                    title: "A folder"
                )
                .accessibilityIdentifier("lutty.settings.camera.drafts.folderEnabled")

                HStack(alignment: .center, spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Watched folder")
                            .font(LuttyTheme.bodyFont)
                            .foregroundStyle(LuttyTheme.primary)
                        Text(folderDisplayLabel(folderPath))
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Button("Choose…", action: chooseWatchFolder)
                        .buttonStyle(LuttyButtonStyle())
                        .optionTooltip(
                            "Choose Watched Folder",
                            detail: "Choose a folder Lutty watches for arriving photos and clips when A folder is switched on."
                        )
                        .accessibilityIdentifier("lutty.settings.camera.drafts.chooseFolder")
                    LuttySettingRowResetButton(
                        title: "Watched folder",
                        isOverridden: folderOverridden,
                        defaultLabel: "None"
                    ) {
                        _ = try? settings.reset(key: ArrivalDraftController.SettingKeys.folderPath)
                    }
                }
                .paletteSettingTarget(ArrivalDraftController.SettingKeys.folderPath)

                let visibleProblems = arrivalDrafts.sourceProblems.filter { problem in
                    switch problem.source {
                    case .card: cardOn.wrappedValue
                    case .iphone, .photos: photosOn.wrappedValue
                    case .folder: folderOn.wrappedValue
                    }
                }
                ForEach(visibleProblems) { problem in
                    LuttyBanner(
                        severity: .warning,
                        title: "Couldn’t prepare from \(problem.source.title)",
                        message: problem.lastReason,
                        dismissal: .whileTrue("Clears once \(problem.source.phrase) succeeds.")
                    )
                    .accessibilityIdentifier("lutty.settings.camera.drafts.problem.\(problem.source.rawValue)")
                }
            }
        }
    }

    private func folderDisplayLabel(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return "None chosen" }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    private func chooseWatchFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Folder to Watch"
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        if let existing = settings.value(forKey: ArrivalDraftController.SettingKeys.folderPath)?.optionalStringValue,
           !existing.isEmpty {
            let expanded = (existing as NSString).expandingTildeInPath
            panel.directoryURL = URL(fileURLWithPath: expanded, isDirectory: true)
        }
        guard panel.runModal() == .OK, let chosen = panel.url?.standardizedFileURL else { return }
        _ = try? settings.setValue(.string(chosen.path), forKey: ArrivalDraftController.SettingKeys.folderPath)
        if settings.value(forKey: ArrivalDraftController.SettingKeys.folderEnabled)?.boolValue != true {
            _ = try? settings.setValue(.bool(true), forKey: ArrivalDraftController.SettingKeys.folderEnabled)
        }
    }
}

import AppKit
import LuttyComposite
import LuttyCore
import os
import SwiftUI
import LuttyGeneration
import LuttyRecord

private let settingsLogger = Logger(subsystem: "com.lutty.app", category: "LuttySettings")

/// The Record tab's last-used setup (plan 82): devices, screen target, formats, layout, sessions folder and name.
/// A setting, not an edit. Every field is optional, so an older or newer saved copy always decodes; nil means the
/// default. Background and content files are chosen per session and are not saved.
struct RecordPreferences: Codable, Equatable {
    /// Saved for a camera or microphone set to None, so None stays chosen rather than falling back to the default.
    static let none = "none"

    var camera: String?
    var microphone: String?
    /// "display:ID", "window:ID", "app:BUNDLE", "app:BUNDLE@DISPLAYID", or `none`. Window ids do not survive
    /// a relaunch; a missing one reads as None.
    var screen: String?
    var systemAudio: Bool?
    var separateVoiceFile: Bool?
    var cameraCodec: String?
    var screenCodec: String?
    var screenFrameRate: Int?
    var screenFullRetina: Bool?
    var showsCursor: Bool?
    var recordPointerLog: Bool?
    var copyAttachments: Bool?
    var layoutID: String?
    var sessionsFolder: String?
    var name: String?
    var globalCues: RecordGlobalCueProfile?
    // Stream preferences (Plan 83)
    var streamPreset: String?
    var streamWidth: Int?
    var streamHeight: Int?
    var streamFrameRate: Int?
    var streamOutputMode: String?
    var streamShowSafeArea: Bool?
    var streamPointerGuard: Bool?
    var streamRecordToo: Bool?
    var streamConnectApp: String?
    /// The layout people last saw on air, which a new stream project starts with.
    var teachingLayout: CompositeLayout?
}

@MainActor
final class LuttySettings: ObservableObject {
    static let shared: LuttySettings = {
        let settings = LuttySettings()
        settings.bindDesignPreferences()
        return settings
    }()
    static let defaultStylePreviewDelay = 0.5
    private var isDesignPreferencesBound = false

    private struct StoredSettings: Codable {
        var tooltips = TooltipPreferences()
        var appearance = LuttyAppearance.neon
        var shortcuts = ShortcutProfile()
        var showArt: Bool? = nil
        var stylePreviewDelay: Double? = nil
        var tooltipTimingVersion: Int? = nil
        var ffmpegPath: String? = nil
        var ffprobePath: String? = nil
        /// Disclosure ids the person collapsed or expanded (`LuttyDisclosure`). Missing keys read as empty.
        var collapsedSections: Set<String>? = nil
        var expandedSections: Set<String>? = nil
        var developerMode: Bool? = nil
        /// Plan 56 layout: selector size, lanes, inspector, preview arrangement and overlays. Missing reads as the
        /// earlier gallery default migrated onto the selector.
        var layout: LayoutPreferences? = nil
        /// 1 once the panels' earlier per-section `@AppStorage` keys were folded into the section sets (plan 57).
        var sectionStateVersion: Int? = nil
        /// Opt-in reverse-geocoding of rounded media coordinates into saved place names (plan 53). Off by default.
        var lookUpPlaceNames: Bool? = nil
        /// The Record tab's last-used setup (plan 82).
        var record: RecordPreferences? = nil
        /// Optional Photos destination album name (plan 88). Nil uses Recents with add-only permission.
        var photosDestinationAlbum: String? = nil
        /// Whether to copy the post caption automatically when an export finishes (plan 88).
        var copyCaptionAfterExport: Bool? = nil
        /// Whether to reveal exported files in Finder automatically when an export finishes (plan 131).
        var revealInFinderAfterExport: Bool? = nil
        /// Last opened Settings section identifier key (`UX-118`). Reset on Reset UI.
        var lastSettingsSection: String? = nil
        /// Whether the person has used Record, used to default Global Recording Cues off (`UX-123`).
        var hasUsedRecord: Bool? = nil
        /// Completed guided tutorial IDs (`TutorialGuide.rawValue`, Plan 98 `UX-128`). Outside edit history.
        var completedTutorials: Set<String>? = nil
        /// Saved tutorial guide ID to resume after Pause/Cancel/Quit (`UX-128`).
        var resumeTutorialGuideID: String? = nil
        /// Saved 0-based step index for `resumeTutorialGuideID` (`UX-128`).
        var resumeTutorialStepIndex: Int? = nil
        /// Whether the Help › Start Here first-run checklist was dismissed (`UX-129`).
        var firstRunChecklistDismissed: Bool? = nil
        /// Completed first-run checklist step IDs (`openFolder`, `enhance`, `export`; `UX-129`).
        var firstRunCompletedSteps: Set<String>? = nil
        /// Last app version whose What's New card was seen (`UX-130`).
        var lastSeenWhatsNewVersion: String? = nil
        /// Individually dismissed contextual tip IDs (`UX-129`, `UX-130`).
        var dismissedTipIDs: Set<String>? = nil
        /// Whether the info-area first-run tour prompt was dismissed (`UX-129`).
        var firstRunTourPromptDismissed: Bool? = nil
        /// Lightweight timely-tip counters (`UX-129`). Outside edit history and Automation.
        var autoAdjustUseCount: Int? = nil
        var longClipOpenCount: Int? = nil
        var lastCountedLongClipPath: String? = nil
        var hasHiddenRegionOnce: Bool? = nil
        var hasCompletedInitialEdit: Bool? = nil
    }

    private let defaults: UserDefaults
    private let store: SettingsStore
    private let storageKey = "LuttyPreferences.v1"
    private var syncingFromStore = false

    @Published var tooltips: TooltipPreferences {
        didSet {
            let clamped = Self.clampedTooltips(tooltips)
            if clamped != tooltips { tooltips = clamped; return }
            guard !syncingFromStore else { return }
            OptionTooltips.dismissAll()
            writeTooltipSettings(tooltips)
            save()
        }
    }
    @Published var appearance: LuttyAppearance {
        didSet {
            if isDesignPreferencesBound {
                LuttyDesignPreferences.shared.appearance = appearance
            }
            guard !syncingFromStore else { return }
            OptionTooltips.dismissAll()
            _ = try? store.set(.string(appearance.rawValue), for: "appearance.theme")
            save()
        }
    }
    @Published var shortcuts: ShortcutProfile { didSet { guard !syncingFromStore else { return }; save() } }
    @Published var showArt: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(showArt), for: "appearance.showArt")
            save()
        }
    }
    /// Whether to show subtle contextual tips in the interface (`appearance.tips.enabled`). On by default.
    @Published var showTimelyTips: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(showTimelyTips), for: "appearance.tips.enabled")
        }
    }
    /// Whether launching Lutty reopens the last project instead of showing the Project Hub (`interface.reopenLastProject`). On by default.
    @Published var reopenLastProject: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(reopenLastProject), for: "interface.reopenLastProject")
        }
    }
    /// Whether the persistent macOS Menu Bar Companion icon is shown (`record.menuBar.enabled`, Plan 118). On by default.
    @Published var menuBarEnabled: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(menuBarEnabled), for: "record.menuBar.enabled")
        }
    }
    /// Action taken after a Menu Bar quick capture finishes (`record.menuBar.afterCapture`, Plan 118).
    @Published var menuBarAfterCapture: String {
        didSet {
            guard !syncingFromStore else { return }
            if (try? store.set(.string(menuBarAfterCapture), for: "record.menuBar.afterCapture")) == nil {
                let authoritative = store.string(for: "record.menuBar.afterCapture") ?? "review"
                if menuBarAfterCapture != authoritative {
                    syncingFromStore = true
                    menuBarAfterCapture = authoritative
                    syncingFromStore = false
                }
            }
        }
    }
    /// Whether Menu Bar quick captures show a 3-second countdown before starting (`record.menuBar.countdown`, Plan 118).
    @Published var menuBarCountdown: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(menuBarCountdown), for: "record.menuBar.countdown")
        }
    }
    /// Action performed when media files are dropped onto the Menu Bar icon (`record.menuBar.dropAction`).
    @Published var menuBarDropAction: String {
        didSet {
            guard !syncingFromStore else { return }
            if (try? store.set(.string(menuBarDropAction), for: "record.menuBar.dropAction")) == nil {
                let authoritative = store.string(for: "record.menuBar.dropAction") ?? "open"
                if menuBarDropAction != authoritative {
                    syncingFromStore = true
                    menuBarDropAction = authoritative
                    syncingFromStore = false
                }
            }
        }
    }
    /// Action performed when Option-clicking the Menu Bar icon (`record.menuBar.optionClickAction`).
    @Published var menuBarOptionClickAction: String {
        didSet {
            guard !syncingFromStore else { return }
            if (try? store.set(.string(menuBarOptionClickAction), for: "record.menuBar.optionClickAction")) == nil {
                let authoritative = store.string(for: "record.menuBar.optionClickAction") ?? "recordLast"
                if menuBarOptionClickAction != authoritative {
                    syncingFromStore = true
                    menuBarOptionClickAction = authoritative
                    syncingFromStore = false
                }
            }
        }
    }
    /// Preferred Core ML compute units for on-device models (`models.computeUnits`, `UX-216`/`UX-284`).
    @Published var modelsComputeUnits: String {
        didSet {
            guard !syncingFromStore else { return }
            if (try? store.set(.string(modelsComputeUnits), for: "models.computeUnits")) == nil {
                let authoritative = store.string(for: "models.computeUnits") ?? "automatic"
                if modelsComputeUnits != authoritative {
                    syncingFromStore = true
                    modelsComputeUnits = authoritative
                    syncingFromStore = false
                }
            }
            syncModelRuntimeSettings()
        }
    }
    /// Pause background on-device model analysis when macOS Low Power Mode is active (`models.pauseOnLowPowerMode`).
    @Published var modelsPauseOnLowPowerMode: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(modelsPauseOnLowPowerMode), for: "models.pauseOnLowPowerMode")
            syncModelRuntimeSettings()
        }
    }
    /// Remove superseded on-device model versions after installing an update (`models.removeOlderVersionsAfterUpdate`).
    @Published var modelsRemoveOlderVersionsAfterUpdate: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(modelsRemoveOlderVersionsAfterUpdate), for: "models.removeOlderVersionsAfterUpdate")
        }
    }
    /// Last opened Settings section identifier key (`UX-118`). Nil on fresh install and after Reset UI.
    @Published var lastSettingsSection: String? {
        didSet {
            guard !syncingFromStore, lastSettingsSection != oldValue else { return }
            save()
        }
    }
    /// Tracks whether `LuttySettingsPanel` already applied `lastSettingsSection` in this session.
    var hasAppliedInitialSettingsSection = false
    /// Whether the person has used Record, so Global Recording Cues default off beforehand (`UX-123`).
    @Published var hasUsedRecord: Bool {
        didSet {
            guard !syncingFromStore, hasUsedRecord != oldValue else { return }
            save()
        }
    }

    // MARK: Help, onboarding and timely tips persistence (Plan 98 UX-128 / UX-129 / UX-130)

    /// Canonical 3-step first-run checklist IDs (`UX-129`).
    static let firstRunChecklistStepIDs: [String] = ["openFolder", "enhance", "export"]

    /// Completed guided tutorial IDs (`TutorialGuide.rawValue`), persisted outside edit history and Automation.
    @Published var completedTutorials: Set<String> {
        didSet {
            guard !syncingFromStore, completedTutorials != oldValue else { return }
            save()
        }
    }

    /// Saved tutorial guide ID to resume after pausing, cancelling or quitting mid-tutorial (`UX-128`).
    @Published var resumeTutorialGuideID: String? {
        didSet {
            guard !syncingFromStore, resumeTutorialGuideID != oldValue else { return }
            save()
        }
    }

    /// Saved 0-based step index paired with `resumeTutorialGuideID` (`UX-128`).
    @Published var resumeTutorialStepIndex: Int {
        didSet {
            let clamped = max(0, resumeTutorialStepIndex)
            if clamped != resumeTutorialStepIndex { resumeTutorialStepIndex = clamped; return }
            guard !syncingFromStore, resumeTutorialStepIndex != oldValue else { return }
            save()
        }
    }

    /// Whether the Help › Start Here first-run checklist was dismissed (`UX-129`).
    @Published var firstRunChecklistDismissed: Bool {
        didSet {
            guard !syncingFromStore, firstRunChecklistDismissed != oldValue else { return }
            save()
        }
    }

    /// Completed first-run checklist step IDs (`openFolder`, `enhance`, `export`; `UX-129`).
    @Published var firstRunCompletedSteps: Set<String> {
        didSet {
            guard !syncingFromStore, firstRunCompletedSteps != oldValue else { return }
            save()
        }
    }

    /// Last packaged version whose What's New card the user has seen (`UX-130`).
    @Published var lastSeenWhatsNewVersion: String? {
        didSet {
            guard !syncingFromStore, lastSeenWhatsNewVersion != oldValue else { return }
            save()
        }
    }

    /// Individually dismissed contextual tip IDs (`UX-129`, `UX-130`).
    @Published var dismissedTipIDs: Set<String> {
        didSet {
            guard !syncingFromStore, dismissedTipIDs != oldValue else { return }
            save()
        }
    }

    /// Whether the info-area first-run tour prompt (`"New here? Start the 2-minute tour"`) was dismissed (`UX-129`).
    @Published var firstRunTourPromptDismissed: Bool {
        didSet {
            guard !syncingFromStore, firstRunTourPromptDismissed != oldValue else { return }
            save()
        }
    }

    /// Timely-tip trigger counters (`UX-129`), persisted outside edit history and Automation.
    @Published var autoAdjustUseCount: Int {
        didSet {
            let clamped = max(0, autoAdjustUseCount)
            if clamped != autoAdjustUseCount { autoAdjustUseCount = clamped; return }
            guard !syncingFromStore, autoAdjustUseCount != oldValue else { return }
            save()
        }
    }

    @Published var longClipOpenCount: Int {
        didSet {
            let clamped = max(0, longClipOpenCount)
            if clamped != longClipOpenCount { longClipOpenCount = clamped; return }
            guard !syncingFromStore, longClipOpenCount != oldValue else { return }
            save()
        }
    }

    var lastCountedLongClipPath: String? {
        didSet {
            guard !syncingFromStore, lastCountedLongClipPath != oldValue else { return }
            save()
        }
    }

    @Published var hasHiddenRegionOnce: Bool {
        didSet {
            guard !syncingFromStore, hasHiddenRegionOnce != oldValue else { return }
            save()
        }
    }

    @Published var hasCompletedInitialEdit: Bool {
        didSet {
            guard !syncingFromStore, hasCompletedInitialEdit != oldValue else { return }
            save()
        }
    }

    var isFirstRunChecklistComplete: Bool {
        Self.firstRunChecklistStepIDs.allSatisfy(firstRunCompletedSteps.contains)
    }

    func markTutorialCompleted(_ id: String) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !completedTutorials.contains(trimmed) else { return }
        completedTutorials.insert(trimmed)
    }

    func isTutorialCompleted(_ id: String) -> Bool {
        completedTutorials.contains(id)
    }

    func saveResumeTutorial(guideID: String, stepIndex: Int) {
        let trimmed = guideID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearResumeTutorial()
            return
        }
        let clamped = max(0, stepIndex)
        guard resumeTutorialGuideID != trimmed || resumeTutorialStepIndex != clamped else { return }
        let previousSync = syncingFromStore
        syncingFromStore = true
        resumeTutorialGuideID = trimmed
        resumeTutorialStepIndex = clamped
        syncingFromStore = previousSync
        if !syncingFromStore { save() }
    }

    func clearResumeTutorial() {
        guard resumeTutorialGuideID != nil || resumeTutorialStepIndex != 0 else { return }
        let previousSync = syncingFromStore
        syncingFromStore = true
        resumeTutorialGuideID = nil
        resumeTutorialStepIndex = 0
        syncingFromStore = previousSync
        if !syncingFromStore { save() }
    }

    func markFirstRunStepCompleted(_ step: String) {
        let trimmed = step.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !firstRunCompletedSteps.contains(trimmed) else { return }
        firstRunCompletedSteps.insert(trimmed)
    }

    func markWhatsNewSeen(_ version: String) {
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, lastSeenWhatsNewVersion != trimmed else { return }
        lastSeenWhatsNewVersion = trimmed
    }

    func dismissTip(_ id: String) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !dismissedTipIDs.contains(trimmed) else { return }
        dismissedTipIDs.insert(trimmed)
    }

    func isTipDismissed(_ id: String) -> Bool {
        dismissedTipIDs.contains(id)
    }

    func recordAutoAdjustUse() {
        autoAdjustUseCount += 1
    }

    func recordLongClipOpened(path: String? = nil) {
        if let path {
            let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
            guard !normalized.isEmpty, lastCountedLongClipPath != normalized else { return }
            let previousSync = syncingFromStore
            syncingFromStore = true
            lastCountedLongClipPath = normalized
            longClipOpenCount += 1
            syncingFromStore = previousSync
            if !syncingFromStore { save() }
            return
        }
        longClipOpenCount += 1
    }

    func recordRegionHidden() {
        if !hasHiddenRegionOnce { hasHiddenRegionOnce = true }
    }

    func recordInitialEditCompleted() {
        if !hasCompletedInitialEdit { hasCompletedInitialEdit = true }
    }

    func resetHelpOnboardingForTesting() {
        let previousSync = syncingFromStore
        syncingFromStore = true
        completedTutorials = []
        resumeTutorialGuideID = nil
        resumeTutorialStepIndex = 0
        firstRunChecklistDismissed = false
        firstRunCompletedSteps = []
        lastSeenWhatsNewVersion = nil
        dismissedTipIDs = []
        firstRunTourPromptDismissed = false
        autoAdjustUseCount = 0
        longClipOpenCount = 0
        lastCountedLongClipPath = nil
        hasHiddenRegionOnce = false
        hasCompletedInitialEdit = false
        syncingFromStore = previousSync
        save()
    }
    /// Posts a macOS notification when a background job running longer than 10 seconds finishes or fails while Lutty
    /// is inactive (`UX-207`). On by default.
    @Published var notifyLongJobs: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(notifyLongJobs), for: "appearance.notifications.longJobs")
        }
    }
    @Published var stylePreviewDelay: Double {
        didSet {
            let clamped = stylePreviewDelay.isFinite
                ? min(2, max(0, stylePreviewDelay))
                : Self.defaultStylePreviewDelay
            if clamped != stylePreviewDelay { stylePreviewDelay = clamped; return }
            guard !syncingFromStore else { return }
            _ = try? store.set(.double(stylePreviewDelay), for: "editing.stylePreviewDelay")
            save()
        }
    }
    @Published private(set) var brushDefaults: StyleBrushDefaults
    @Published private(set) var retouchBrushDefaults: [RetouchBrushFamily: RetouchBrushFamilyDefaults]
    @Published var shotMatchDefaultMode: ShotMatchReference.Mode {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.string(shotMatchDefaultMode.rawValue), for: "editing.shotMatch.defaultMode")
        }
    }
    @Published var shotMatchSkinAwareWhenFacesFound: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(shotMatchSkinAwareWhenFacesFound), for: "editing.shotMatch.skinAwareWhenFacesFound")
        }
    }
    @Published private(set) var ffmpegPath: String?
    @Published private(set) var ffprobePath: String?
    /// Shows each major component's Swift type name at its corner (`DeveloperLabels.swift`). Off by default.
    @Published var developerMode: Bool {
        didSet {
            if isDesignPreferencesBound {
                LuttyDesignPreferences.shared.developerMode = developerMode
            }
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(developerMode), for: "tools.developerMode")
            save()
        }
    }
    /// Opt-in reverse-geocoding of rounded media coordinates into saved place names (plan 53). Off by default.
    @Published var lookUpPlaceNames: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(lookUpPlaceNames), for: "media.placeNames.enabled")
            save()
        }
    }
    /// Optional Photos destination album (plan 88). Nil saves to Recents with add-only permission.
    @Published var photosDestinationAlbum: String? {
        didSet {
            let trimmed = photosDestinationAlbum?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = (trimmed?.isEmpty == true) ? nil : trimmed
            if normalized != photosDestinationAlbum {
                photosDestinationAlbum = normalized
                return
            }
            guard !syncingFromStore else { return }
            let val: SettingValue = normalized.map(SettingValue.string) ?? .null
            _ = try? store.set(val, for: "export.photosAlbum")
            save()
        }
    }
    /// Automatically copy post caption to clipboard when an export finishes (plan 88). Off by default.
    @Published var copyCaptionAfterExport: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(copyCaptionAfterExport), for: "export.copyCaptionAfterExport")
            save()
        }
    }
    /// Automatically open Finder selecting exported files when an export finishes (plan 131). On by default.
    @Published var revealInFinderAfterExport: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(revealInFinderAfterExport), for: "export.revealInFinderAfterExport")
            save()
        }
    }
    /// The Record tab's last-used devices, formats and sessions folder (plan 82). Not undoable.
    @Published var record: RecordPreferences { didSet { guard !syncingFromStore else { return }; if record != oldValue { save() } } }
    /// The left column's layout (plan 56). A setting, not an edit: it is not undoable and Automation does not
    /// record it. The CLI keeps its own copy in its view state.
    @Published private(set) var layout: LayoutPreferences {
        didSet {
            let normalized = layout.normalized()
            if normalized != layout { layout = normalized; return }
            guard !syncingFromStore else { return }
            writeLayoutSettings(layout)
            save()
        }
    }

    /// Controlled writer for saved layout preferences (`Workspace.changeLayout`).
    func setLayout(_ next: LayoutPreferences) {
        let normalized = next.normalized()
        guard normalized != layout else { return }
        layout = normalized
    }

    // MARK: Bridged standalone settings (Plan 96 Stage 2)

    @Published var enhanceStillSteps: [EnhanceStep] {
        didSet {
            guard !syncingFromStore else { return }
            let val = SettingValue.stringList(enhanceStillSteps.map(\.rawValue))
            _ = try? store.set(val, for: "editing.enhance.stillSteps")
            SettingsMigration.mirrorToLegacyDefaults(store.value(for: "editing.enhance.stillSteps") ?? val,
                                                     for: "editing.enhance.stillSteps", defaults: defaults)
        }
    }
    @Published var enhanceVideoSteps: [EnhanceStep] {
        didSet {
            guard !syncingFromStore else { return }
            let val = SettingValue.stringList(enhanceVideoSteps.map(\.rawValue))
            _ = try? store.set(val, for: "editing.enhance.videoSteps")
            SettingsMigration.mirrorToLegacyDefaults(store.value(for: "editing.enhance.videoSteps") ?? val,
                                                     for: "editing.enhance.videoSteps", defaults: defaults)
        }
    }
    @Published var styleAutoMethod: StyleAutoMethod {
        didSet {
            guard !syncingFromStore else { return }
            let val = SettingValue.string(styleAutoMethod.rawValue)
            _ = try? store.set(val, for: "editing.styleAuto.method")
            SettingsMigration.mirrorToLegacyDefaults(val, for: "editing.styleAuto.method", defaults: defaults)
        }
    }
    @Published var cropGuide: CropGuideOverlay {
        didSet {
            guard !syncingFromStore else { return }
            let val = SettingValue.string(cropGuide.settingSlug)
            _ = try? store.set(val, for: "editing.crop.guide")
            SettingsMigration.mirrorToLegacyDefaults(val, for: "editing.crop.guide", defaults: defaults)
        }
    }
    /// Whether a Reel is got ready to play before anyone presses Play (`timeline.reelPreviewsWhileIdle`). On by default.
    @Published var reelPreviewsWhileIdle: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(reelPreviewsWhileIdle), for: "timeline.reelPreviewsWhileIdle")
        }
    }
    @Published var rippleDelete: Bool {
        didSet {
            guard !syncingFromStore else { return }
            let val = SettingValue.bool(rippleDelete)
            _ = try? store.set(val, for: "editing.timeline.rippleDelete")
            SettingsMigration.mirrorToLegacyDefaults(val, for: "editing.timeline.rippleDelete", defaults: defaults)
        }
    }
    /// Master opt-in switch for Cloud AI (`ai.cloud.enabled`, Plan 114). Defaults to `false`; while off,
    /// zero network requests to `openrouter.ai` fire (including catalogue loads).
    @Published var cloudAIEnabled: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(cloudAIEnabled), for: "ai.cloud.enabled")
        }
    }
    @Published var openRouterCredentialSource: GenerationWorkspace.CredentialSource {
        didSet {
            guard !syncingFromStore else { return }
            let val = SettingValue.string(openRouterCredentialSource.rawValue)
            _ = try? store.set(val, for: "ai.openRouter.credentialSource")
            SettingsMigration.mirrorToLegacyDefaults(val, for: "ai.openRouter.credentialSource", defaults: defaults)
        }
    }
    @Published var generationDefaultMode: GenerationKind {
        didSet {
            let normalized = GenerationWorkspace.composerKind(generationDefaultMode)
            if normalized != generationDefaultMode { generationDefaultMode = normalized; return }
            guard !syncingFromStore else { return }
            let val = SettingValue.string(generationDefaultMode.rawValue)
            _ = try? store.set(val, for: "ai.generation.defaultMode")
            SettingsMigration.mirrorToLegacyDefaults(val, for: "ai.generation.defaultMode", defaults: defaults)
        }
    }
    /// Default for stripping EXIF/GPS metadata from uploaded Cloud AI references (`ai.generation.stripReferenceMetadata`).
    @Published var stripGenerationReferenceMetadata: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(stripGenerationReferenceMetadata), for: "ai.generation.stripReferenceMetadata")
        }
    }
    @Published var viewerSurface: String {
        didSet {
            guard !syncingFromStore else { return }
            let val = SettingValue.string(viewerSurface)
            if let result = try? store.set(val, for: "appearance.viewer.surface") {
                SettingsMigration.mirrorToLegacyDefaults(result.new, for: "appearance.viewer.surface", defaults: defaults)
            } else {
                let authoritative = store.string(for: "appearance.viewer.surface") ?? "auto"
                if viewerSurface != authoritative {
                    syncingFromStore = true
                    viewerSurface = authoritative
                    syncingFromStore = false
                }
            }
        }
    }
    @Published var sdrViewingTransform: ViewingTransform {
        didSet {
            guard !syncingFromStore else { return }
            let val = SettingValue.string(sdrViewingTransform.rawValue)
            _ = try? store.set(val, for: "appearance.viewer.sdrViewingTransform")
            SettingsMigration.mirrorToLegacyDefaults(val, for: "appearance.viewer.sdrViewingTransform", defaults: defaults)
        }
    }

    // MARK: Stage 2 typed defaults backed directly by SettingsStore

    var defaultBrushSize: Double {
        get { brushDefaults.size }
        set {
            let clamped = newValue.isFinite
                ? min(StyleBrushDefaults.sizeRange.upperBound, max(StyleBrushDefaults.sizeRange.lowerBound, newValue))
                : StyleBrushDefaults.factory.size
            _ = try? set(.double(StyleBrushDefaults.snap(clamped)), for: StyleBrushDefaults.sizeKey)
        }
    }
    var defaultBrushHardness: Double {
        get { brushDefaults.hardness }
        set {
            let clamped = newValue.isFinite
                ? min(StyleBrushDefaults.hardnessRange.upperBound, max(StyleBrushDefaults.hardnessRange.lowerBound, newValue))
                : StyleBrushDefaults.factory.hardness
            _ = try? set(.double(StyleBrushDefaults.snap(clamped)), for: StyleBrushDefaults.hardnessKey)
        }
    }
    var defaultBrushFeather: Double {
        get { brushDefaults.feather }
        set {
            let clamped = newValue.isFinite
                ? min(StyleBrushDefaults.featherRange.upperBound, max(StyleBrushDefaults.featherRange.lowerBound, newValue))
                : StyleBrushDefaults.factory.feather
            _ = try? set(.double(StyleBrushDefaults.snap(clamped)), for: StyleBrushDefaults.featherKey)
        }
    }
    static let retouchBrushKeys: [String] = RetouchBrushFamily.allCases.flatMap {
        [$0.sizeKey, $0.hardnessKey, $0.opacityKey]
    }
    static let allBrushDefaultKeys: [String] = StyleBrushDefaults.allKeys + retouchBrushKeys

    var hasCustomBrushDefaults: Bool {
        Self.allBrushDefaultKeys.contains { isOverridden($0) }
    }

    func retouchBrushDefaults(for family: RetouchBrushFamily) -> RetouchBrushFamilyDefaults {
        retouchBrushDefaults[family] ?? RetouchBrushFamilyDefaults.factory(for: family)
    }

    func retouchBrushSize(for family: RetouchBrushFamily) -> Double {
        retouchBrushDefaults(for: family).size
    }

    func setRetouchBrushSize(_ newValue: Double, for family: RetouchBrushFamily) {
        let factory = RetouchBrushFamilyDefaults.factory(for: family)
        let clamped = newValue.isFinite ? min(0.30, max(0.005, newValue)) : factory.size
        _ = try? set(.double(StyleBrushDefaults.snap(clamped)), for: family.sizeKey)
    }

    func retouchBrushHardness(for family: RetouchBrushFamily) -> Double {
        retouchBrushDefaults(for: family).hardness
    }

    func setRetouchBrushHardness(_ newValue: Double, for family: RetouchBrushFamily) {
        let factory = RetouchBrushFamilyDefaults.factory(for: family)
        let clamped = newValue.isFinite ? min(1, max(0, newValue)) : factory.hardness
        _ = try? set(.double(StyleBrushDefaults.snap(clamped)), for: family.hardnessKey)
    }

    func retouchBrushOpacity(for family: RetouchBrushFamily) -> Double {
        retouchBrushDefaults(for: family).opacity
    }

    func setRetouchBrushOpacity(_ newValue: Double, for family: RetouchBrushFamily) {
        let factory = RetouchBrushFamilyDefaults.factory(for: family)
        let clamped = newValue.isFinite ? min(1, max(0.05, newValue)) : factory.opacity
        _ = try? set(.double(StyleBrushDefaults.snap(clamped)), for: family.opacityKey)
    }

    var freezeFrameDefaultSeconds: Double {
        get { store.double(for: "timeline.freezeFrame.defaultSeconds") }
        set { _ = try? set(.double(newValue), for: "timeline.freezeFrame.defaultSeconds") }
    }
    var titleDefaultDurationSeconds: Double {
        get { store.double(for: "text.title.defaultDurationSeconds") }
        set { _ = try? set(.double(newValue), for: "text.title.defaultDurationSeconds") }
    }
    var recentFoldersLimit: Int {
        get { store.int(for: "general.recentFolders.limit") }
        set { _ = try? set(.int(newValue), for: "general.recentFolders.limit") }
    }
    var historyMaxEntries: Int {
        get { store.int(for: "editing.history.maxEntries") }
        set { _ = try? set(.int(newValue), for: "editing.history.maxEntries") }
    }
    var historyCoalesceMs: Int {
        get { store.int(for: "editing.history.coalesceMs") }
        set { _ = try? set(.int(newValue), for: "editing.history.coalesceMs") }
    }
    var previewCacheMaxMB: Int {
        get { store.int(for: "cache.preview.maxMB") }
        set { _ = try? set(.int(newValue), for: "cache.preview.maxMB") }
    }
    var mkvCacheMaxMB: Int {
        get { store.int(for: "cache.mkv.maxMB") }
        set { _ = try? set(.int(newValue), for: "cache.mkv.maxMB") }
    }
    var analysisCacheMaxMB: Int {
        get { store.int(for: "cache.analysis.maxMB") }
        set { _ = try? set(.int(newValue), for: "cache.analysis.maxMB") }
    }

    /// Sections the person collapsed or expanded. An id in neither set uses its disclosure's default, collapsed.
    @Published private(set) var collapsedSections: Set<String>
    @Published private(set) var expandedSections: Set<String>
    /// The last Collapse All, Expand All or Reset UI, for disclosures bound to other state. Not saved.
    @Published private(set) var sectionCommand: LuttySectionCommand?
    private var sectionCommandSerial = 0
    var isRecordingShortcut = false

    /// The panels' earlier per-section keys and the ids that replace them. A key holds a value only once the person
    /// toggled the section, so only those choices carry over.
    private static let legacySectionKeys: [(key: String, id: String)] = [
        ("LuttyStylesShowLayers", "styles.layers"), ("LuttyStylesShowPresets", "styles.library"),
        ("LuttyStylesShowControls", "styles.controls"), ("LuttyStylesShowAdjustments", "styles.source"),
        ("LuttyPictureShowPresets", "picture.crop"), ("LuttyPictureShowGeometry", "picture.perspective"),
        ("LuttyPictureShowPerspective", "picture.perspective"),
        ("LuttyTextShowPresets", "text.presets"), ("LuttyTextShowAdjustments", "text.layers"),
        ("LuttyExportShowPresets", "export.presets"), ("LuttyExportShowSettings", "export.settings"),
    ]

    init(defaults: UserDefaults = .standard, store: SettingsStore = .shared) {
        self.defaults = defaults
        self.store = store
        _ = try? SettingsMigration.migrateIfNeeded(from: defaults, into: store)
        if store.hasMigratedLegacyDefaults && store.loadError == nil {
            for descriptor in SettingsRegistry.all {
                if case .userDefaults = descriptor.legacyStorage?.origin,
                   let value = store.value(for: descriptor.key) {
                    SettingsMigration.mirrorToLegacyDefaults(value, for: descriptor.key, defaults: defaults)
                }
            }
        }

        let stored = defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode(StoredSettings.self, from: $0) }
            ?? StoredSettings()

        tooltips = Self.readTooltips(from: store)
        stylePreviewDelay = store.double(for: "editing.stylePreviewDelay")
        brushDefaults = StyleBrushDefaults(store: store)
        retouchBrushDefaults = Self.readRetouchBrushDefaults(from: store)
        shotMatchDefaultMode = store.string(for: "editing.shotMatch.defaultMode")
            .flatMap(ShotMatchReference.Mode.init(rawValue:)) ?? .graded
        shotMatchSkinAwareWhenFacesFound = store.bool(for: "editing.shotMatch.skinAwareWhenFacesFound")
        appearance = store.string(for: "appearance.theme").flatMap(LuttyAppearance.init(rawValue:)) ?? .neon
        showArt = store.bool(for: "appearance.showArt")
        showTimelyTips = store.value(for: "appearance.tips.enabled")?.boolValue ?? true
        reopenLastProject = store.value(for: "interface.reopenLastProject")?.boolValue ?? true
        menuBarEnabled = store.value(for: "record.menuBar.enabled")?.boolValue ?? true
        menuBarAfterCapture = store.string(for: "record.menuBar.afterCapture") ?? "review"
        menuBarCountdown = store.value(for: "record.menuBar.countdown")?.boolValue ?? false
        menuBarDropAction = store.string(for: "record.menuBar.dropAction") ?? "open"
        menuBarOptionClickAction = store.string(for: "record.menuBar.optionClickAction") ?? "recordLast"
        modelsComputeUnits = store.string(for: "models.computeUnits") ?? "automatic"
        modelsPauseOnLowPowerMode = store.value(for: "models.pauseOnLowPowerMode")?.boolValue ?? true
        modelsRemoveOlderVersionsAfterUpdate = store.value(for: "models.removeOlderVersionsAfterUpdate")?.boolValue ?? true
        lastSettingsSection = stored.lastSettingsSection
        hasUsedRecord = stored.hasUsedRecord ?? false
        completedTutorials = stored.completedTutorials ?? []
        resumeTutorialGuideID = stored.resumeTutorialGuideID
        resumeTutorialStepIndex = max(0, stored.resumeTutorialStepIndex ?? 0)
        firstRunChecklistDismissed = stored.firstRunChecklistDismissed ?? false
        firstRunCompletedSteps = stored.firstRunCompletedSteps ?? []
        lastSeenWhatsNewVersion = stored.lastSeenWhatsNewVersion
        dismissedTipIDs = stored.dismissedTipIDs ?? []
        firstRunTourPromptDismissed = stored.firstRunTourPromptDismissed ?? false
        autoAdjustUseCount = max(0, stored.autoAdjustUseCount ?? 0)
        longClipOpenCount = max(0, stored.longClipOpenCount ?? 0)
        lastCountedLongClipPath = stored.lastCountedLongClipPath
        hasHiddenRegionOnce = stored.hasHiddenRegionOnce ?? false
        hasCompletedInitialEdit = stored.hasCompletedInitialEdit ?? false
        notifyLongJobs = store.bool(for: "appearance.notifications.longJobs")
        ffmpegPath = store.optionalString(for: "tools.ffmpegPath")
        ffprobePath = store.optionalString(for: "tools.ffprobePath")
        developerMode = store.bool(for: "tools.developerMode")
        lookUpPlaceNames = store.bool(for: "media.placeNames.enabled")
        photosDestinationAlbum = store.optionalString(for: "export.photosAlbum")
        copyCaptionAfterExport = store.bool(for: "export.copyCaptionAfterExport")
        revealInFinderAfterExport = store.value(for: "export.revealInFinderAfterExport")?.boolValue ?? true
        record = stored.record ?? RecordPreferences()
        layout = Self.readLayout(from: store, inspectorWidth: stored.layout?.inspectorWidth)

        enhanceStillSteps = Self.readEnhanceSteps(from: store, video: false)
        enhanceVideoSteps = Self.readEnhanceSteps(from: store, video: true)
        styleAutoMethod = store.string(for: "editing.styleAuto.method").flatMap(StyleAutoMethod.init(rawValue:)) ?? .standard
        cropGuide = store.string(for: "editing.crop.guide").flatMap(CropGuideOverlay.init(settingSlug:)) ?? .thirds
        rippleDelete = store.bool(for: "editing.timeline.rippleDelete")
        reelPreviewsWhileIdle = store.bool(for: "timeline.reelPreviewsWhileIdle")
        openRouterCredentialSource = store.string(for: "ai.openRouter.credentialSource")
            .flatMap(GenerationWorkspace.CredentialSource.init(rawValue:)) ?? .disconnected
        // Saving a key never turns Cloud AI on: only the person's own choice does.
        cloudAIEnabled = store.value(for: "ai.cloud.enabled")?.boolValue ?? false
        generationDefaultMode = GenerationWorkspace.composerKind(
            store.string(for: "ai.generation.defaultMode").flatMap(GenerationKind.init(rawValue:)) ?? .image
        )
        stripGenerationReferenceMetadata = store.value(for: "ai.generation.stripReferenceMetadata")?.boolValue ?? true
        viewerSurface = store.string(for: "appearance.viewer.surface") ?? "auto"
        sdrViewingTransform = store.string(for: "appearance.viewer.sdrViewingTransform")
            .flatMap(ViewingTransform.init(rawValue:)) ?? .standard

        var collapsed = stored.collapsedSections ?? []
        var expanded = stored.expandedSections ?? []
        // Once only, so a Reset UI later is never undone by the old keys, which stay for an earlier build.
        let migratesSections = stored.sectionStateVersion == nil
        if migratesSections {
            for (key, id) in Self.legacySectionKeys where !collapsed.contains(id) && !expanded.contains(id) {
                guard let open = defaults.object(forKey: key) as? Bool else { continue }
                if open { expanded.insert(id) } else { collapsed.insert(id) }
            }
        }
        let migratedRetired = SettingsMigration.migrateRetiredSectionIDs(collapsed: collapsed, expanded: expanded)
        collapsed = migratedRetired.collapsed
        expanded = migratedRetired.expanded
        collapsedSections = collapsed
        expandedSections = expanded
        shortcuts = stored.shortcuts.validationProblems().isEmpty ? stored.shortcuts : ShortcutProfile()
        MediaFormats.setToolPaths(ffmpeg: ffmpegPath, ffprobe: ffprobePath)
        syncModelRuntimeSettings()
        if migratesSections || migratedRetired.changed { save() }
    }

    private func bindDesignPreferences() {
        isDesignPreferencesBound = true
        let prefs = LuttyDesignPreferences.shared
        prefs.appearance = appearance
        prefs.developerMode = developerMode
        prefs.tooltipsProvider = { [weak self] in self?.tooltips ?? TooltipPreferences() }
        prefs.shortcutBindingsProvider = { [weak self] action in
            self?.shortcuts.bindings(for: action) ?? []
        }
        prefs.stylePreviewDelayProvider = { [weak self] in
            self?.stylePreviewDelay ?? Self.defaultStylePreviewDelay
        }
        prefs.valueScrollProvider = { [weak self] in
            self?.choice(ValueScrollChoice.self) ?? .standard
        }
    }

    func configureMediaTools(ffmpeg: String, ffprobe: String) {
        let encoder = ffmpeg.trimmingCharacters(in: .whitespacesAndNewlines)
        let probe = ffprobe.trimmingCharacters(in: .whitespacesAndNewlines)
        let updates: [String: SettingValue] = [
            "tools.ffmpegPath": encoder.isEmpty ? .null : .string(encoder),
            "tools.ffprobePath": probe.isEmpty ? .null : .string(probe),
        ]
        _ = try? store.setValues(updates)
        ffmpegPath = store.optionalString(for: "tools.ffmpegPath")
        ffprobePath = store.optionalString(for: "tools.ffprobePath")
        MediaFormats.setToolPaths(ffmpeg: ffmpegPath, ffprobe: ffprobePath)
        save()
    }

    // MARK: Registry facade (Plan 96 Stage 2 & UI Foundation Slice F & Wave 5B)

    func value(for key: String) -> SettingValue? {
        store.value(for: key)
    }

    /// The person's choice for one of the `WorkflowChoice` settings. Changing it updates every view of these settings.
    func choice<Choice: WorkflowChoice>(_ type: Choice.Type) -> Choice {
        Choice.current(in: store)
    }

    func value(forKey key: String) -> SettingValue? {
        store.value(for: key)
    }

    func isOverridden(_ key: String) -> Bool {
        store.isOverridden(key)
    }

    func overriddenCount(forKeys keys: [String]) -> Int {
        keys.reduce(into: 0) { count, key in
            if store.isOverridden(key) { count += 1 }
        }
    }

    var hasAnyOverrides: Bool {
        !store.allOverrides().isEmpty
    }

    var allOverriddenKeys: [String] {
        store.allOverrides().keys.sorted()
    }

    @discardableResult
    func set(_ value: SettingValue, for key: String) throws -> Bool {
        let result = try store.set(value, for: key)
        if result.changed {
            SettingsMigration.mirrorToLegacyDefaults(result.new, for: key, defaults: defaults)
            syncPublishedFromStore(changedKeys: [key])
        }
        return result.changed
    }

    @discardableResult
    func setValue(_ value: SettingValue, forKey key: String) throws -> Bool {
        try set(value, for: key)
    }

    @discardableResult
    func reset(key: String) throws -> Bool {
        let changed = try store.reset(key: key)
        if changed, let value = store.value(for: key) {
            SettingsMigration.mirrorToLegacyDefaults(value, for: key, defaults: defaults)
            syncPublishedFromStore(changedKeys: [key])
        }
        return changed
    }

    @discardableResult
    func resetKey(_ key: String) throws -> Bool {
        try reset(key: key)
    }

    /// Exports all overridden settings as versioned JSON (`UX-125`).
    func exportSettingsData() throws -> Data {
        try store.exportData()
    }

    /// Computes a dry-run diff preview for an imported settings JSON file (`UX-125`).
    func previewSettingsImport(from data: Data) throws -> SettingsImportPreview {
        let plan = try store.importPlan(from: data)
        return SettingsImportPreview(plan: plan)
    }

    /// Validates and applies an imported settings JSON payload, syncing live app properties (`UX-125`).
    @discardableResult
    func applySettingsImport(from data: Data) throws -> SettingsImportPreview {
        let preview = try previewSettingsImport(from: data)
        try applySettingsImport(preview)
        return preview
    }

    /// Applies a previously computed dry-run import preview (`UX-125`).
    func applySettingsImport(_ preview: SettingsImportPreview) throws {
        try store.applyImport(preview.plan)
        let changedKeys = preview.changes.map(\.key)
        for key in changedKeys {
            if let value = store.value(for: key) {
                SettingsMigration.mirrorToLegacyDefaults(value, for: key, defaults: defaults)
            }
        }
        syncPublishedFromStore(changedKeys: changedKeys)
    }

    /// Human-readable display label for a setting's current or explicit `SettingValue`.
    func formattedValue(for descriptor: SettingDescriptor, value explicit: SettingValue? = nil) -> String {
        let val = explicit ?? store.value(for: descriptor.key) ?? descriptor.defaultValue
        return Self.formatSettingValue(val, descriptor: descriptor)
    }

    static func formatSettingValue(_ value: SettingValue, descriptor: SettingDescriptor) -> String {
        switch descriptor.kind {
        case .bool:
            return (value.boolValue ?? false) ? "On" : "Off"
        case .choice(let choices):
            if let raw = value.stringValue, let choice = choices.first(where: { $0.value == raw }) {
                return choice.title
            }
            if let raw = value.stringValue, raw.hasPrefix(UserExportPreset.idPrefix) {
                return UserExportPresetStore.shared.preset(id: raw)?.name ?? "Deleted preset"
            }
            return value.stringValue ?? "Default"
        case .int(_, _, _, let unit):
            let number = value.intValue ?? 0
            if descriptor.key == "cache.analysis.maxMB", number == 0 {
                return "No limit"
            }
            if unit == "MB", number >= 1024, number % 1024 == 0 {
                return "\(number / 1024) GB"
            }
            if let unit, !unit.isEmpty { return "\(number) \(unit)" }
            return "\(number)"
        case .double(_, _, _, let unit):
            let number = value.doubleValue ?? 0
            if unit == "s" {
                return number.formatted(.number.precision(.fractionLength(1))) + " s"
            }
            if unit == nil, descriptor.key.contains("brush") || descriptor.key.contains("retouch") || descriptor.key.contains("Fraction") {
                return number.formatted(.percent.precision(.fractionLength(0...1)))
            }
            let text = number.formatted(.number.precision(.fractionLength(0...2)))
            if let unit, !unit.isEmpty { return "\(text) \(unit)" }
            return text
        case .string:
            return value.stringValue ?? ""
        case .optionalString:
            if let text = value.optionalStringValue, !text.isEmpty { return text }
            if descriptor.key == "export.photosAlbum" { return "None (Recents)" }
            if descriptor.key == "camera.drafts.folder.path" { return "None" }
            return "Automatic"
        case .stringList:
            let items = value.stringListValue ?? []
            if items.isEmpty { return "None" }
            return items.map { item in
                if let step = EnhanceStep(rawValue: item) {
                    return step.displayTitle
                }
                return item.capitalized
            }.joined(separator: ", ")
        }
    }

    func markRecordUsed() {
        if !hasUsedRecord { hasUsedRecord = true }
    }

    @discardableResult
    func resetSection(_ section: SettingSection) throws -> [String] {
        let resetKeys = try store.resetSection(section)
        let resetsInspectorWidth = section == .appearance && layout.inspectorWidth != nil
        if !resetKeys.isEmpty || resetsInspectorWidth {
            for key in resetKeys {
                if let value = store.value(for: key) {
                    SettingsMigration.mirrorToLegacyDefaults(value, for: key, defaults: defaults)
                }
            }
            syncPublishedFromStore(changedKeys: resetKeys, resetInspectorWidth: resetsInspectorWidth)
        }
        return resetKeys
    }

    @discardableResult
    func resetAll() throws -> [String] {
        let resetKeys = try store.resetAll()
        let resetsInspectorWidth = layout.inspectorWidth != nil
        if !resetKeys.isEmpty || resetsInspectorWidth {
            for key in resetKeys {
                if let value = store.value(for: key) {
                    SettingsMigration.mirrorToLegacyDefaults(value, for: key, defaults: defaults)
                }
            }
            syncPublishedFromStore(changedKeys: resetKeys, resetInspectorWidth: resetsInspectorWidth)
        }
        return resetKeys
    }

    @discardableResult
    func reset(keys: [String]) throws -> [String] {
        let resetKeys = try store.reset(keys: keys)
        if !resetKeys.isEmpty {
            for key in resetKeys {
                if let value = store.value(for: key) {
                    SettingsMigration.mirrorToLegacyDefaults(value, for: key, defaults: defaults)
                }
            }
            syncPublishedFromStore(changedKeys: resetKeys)
        }
        return resetKeys
    }

    func resetAppearance() {
        _ = try? reset(keys: ["appearance.theme", "appearance.showArt", "appearance.notifications.longJobs"])
    }

    func resetGeneral() {
        _ = try? reset(keys: [
            "interface.reopenLastProject",
            DontSaveChoice.settingKey,
            "general.recentFolders.limit",
            ValueScrollChoice.settingKey,
            "appearance.tips.enabled",
        ])
    }

    func resetCamera() {
        _ = try? reset(keys: [
            "camera.onConnect",
            "camera.importFolder",
            "camera.drafts.card",
            "camera.drafts.photos",
            "camera.drafts.folder.enabled",
            "camera.drafts.folder.path",
        ])
    }

    func resetMenuBar() {
        _ = try? reset(keys: [
            "record.menuBar.enabled",
            "record.menuBar.afterCapture",
            "record.menuBar.countdown",
            "record.menuBar.dropAction",
            "record.menuBar.optionClickAction",
        ])
    }

    func resetModelsPerformance() {
        _ = try? reset(keys: [
            "models.computeUnits",
            "models.pauseOnLowPowerMode",
            "models.removeOlderVersionsAfterUpdate",
        ])
    }

    func resetTooltips() {
        _ = try? reset(keys: [
            "appearance.tooltips.visibility",
            "appearance.tooltips.delay",
            "appearance.tooltips.duration",
        ])
    }

    func resetEnhanceSteps() {
        _ = try? reset(keys: ["editing.enhance.stillSteps", "editing.enhance.videoSteps"])
    }

    func resetBrushDefaults() {
        _ = try? reset(keys: Self.allBrushDefaultKeys)
    }

    func resetShotMatchDefaults() {
        _ = try? reset(keys: ["editing.shotMatch.defaultMode", "editing.shotMatch.skinAwareWhenFacesFound"])
    }

    private func writeTooltipSettings(_ value: TooltipPreferences) {
        _ = try? store.setValues([
            "appearance.tooltips.visibility": .string(value.visibility.rawValue),
            "appearance.tooltips.delay": .double(value.delay),
            "appearance.tooltips.duration": .double(value.duration),
        ])
    }

    private func writeLayoutSettings(_ value: LayoutPreferences) {
        let info = value.placement(for: .info)
        _ = try? store.setValues([
            "appearance.layout.selector": .string(value.selector.rawValue),
            "appearance.layout.fullStripForVideo": .bool(value.fullStripForVideo),
            "appearance.layout.gridFraction": .double(value.gridFraction),
            "appearance.layout.showLanes": .bool(value.lanes),
            "appearance.layout.showInspector": .bool(value.inspector),
            "appearance.layout.side": .string(value.side.rawValue),
            "appearance.layout.previewArrangement": .string(value.arrangement.rawValue),
            "appearance.layout.multiPerPage": .int(value.multiPerPage),
            "appearance.layout.multiStyle": .string(value.multiStyle.rawValue),
            "appearance.layout.profileGridAspect": .string(value.profileGridAspect.rawValue),
            "appearance.layout.infoOverlayAnchor": .string(info.anchor.rawValue),
            "appearance.layout.infoOverlayHidden": .bool(info.hidden),
        ])
    }

    private func syncModelRuntimeSettings() {
        let preference = ModelComputePreference(rawValue: modelsComputeUnits) ?? .automatic
        let pauseOnLowPowerMode = modelsPauseOnLowPowerMode
        Task {
            await ModelRuntime.shared.setDefaultComputePreference(preference)
            await AnalysisScheduler.shared.setPauseOnLowPowerMode(pauseOnLowPowerMode)
        }
    }

    private static func clampedTooltips(_ value: TooltipPreferences) -> TooltipPreferences {
        var next = value
        next.delay = next.delay.isFinite ? min(2, max(0, next.delay)) : 0.3
        next.duration = next.duration.isFinite ? min(5, max(0.5, next.duration)) : 3.0
        return next
    }

    private func syncPublishedFromStore(changedKeys: [String], resetInspectorWidth: Bool = false) {
        syncingFromStore = true
        defer { syncingFromStore = false }
        objectWillChange.send()

        let nextTooltips = Self.readTooltips(from: store)
        if tooltips != nextTooltips {
            OptionTooltips.dismissAll()
            tooltips = nextTooltips
        }
        let nextAppearance = store.string(for: "appearance.theme").flatMap(LuttyAppearance.init(rawValue:)) ?? .neon
        if appearance != nextAppearance {
            OptionTooltips.dismissAll()
            appearance = nextAppearance
        }
        let nextShowArt = store.bool(for: "appearance.showArt")
        if showArt != nextShowArt { showArt = nextShowArt }
        let nextShowTips = store.value(for: "appearance.tips.enabled")?.boolValue ?? true
        if showTimelyTips != nextShowTips { showTimelyTips = nextShowTips }
        let nextReopenLastProject = store.value(for: "interface.reopenLastProject")?.boolValue ?? true
        if reopenLastProject != nextReopenLastProject { reopenLastProject = nextReopenLastProject }
        let nextMenuBarEnabled = store.value(for: "record.menuBar.enabled")?.boolValue ?? true
        if menuBarEnabled != nextMenuBarEnabled { menuBarEnabled = nextMenuBarEnabled }
        let nextMenuBarAfterCapture = store.string(for: "record.menuBar.afterCapture") ?? "review"
        if menuBarAfterCapture != nextMenuBarAfterCapture { menuBarAfterCapture = nextMenuBarAfterCapture }
        let nextMenuBarCountdown = store.value(for: "record.menuBar.countdown")?.boolValue ?? false
        if menuBarCountdown != nextMenuBarCountdown { menuBarCountdown = nextMenuBarCountdown }
        let nextMenuBarDropAction = store.string(for: "record.menuBar.dropAction") ?? "open"
        if menuBarDropAction != nextMenuBarDropAction { menuBarDropAction = nextMenuBarDropAction }
        let nextMenuBarOptionClick = store.string(for: "record.menuBar.optionClickAction") ?? "recordLast"
        if menuBarOptionClickAction != nextMenuBarOptionClick { menuBarOptionClickAction = nextMenuBarOptionClick }
        let nextComputeUnits = store.string(for: "models.computeUnits") ?? "automatic"
        let computeUnitsChanged = modelsComputeUnits != nextComputeUnits
        if computeUnitsChanged { modelsComputeUnits = nextComputeUnits }
        let nextPauseLPM = store.value(for: "models.pauseOnLowPowerMode")?.boolValue ?? true
        let pauseLPMChanged = modelsPauseOnLowPowerMode != nextPauseLPM
        if pauseLPMChanged { modelsPauseOnLowPowerMode = nextPauseLPM }
        if computeUnitsChanged || pauseLPMChanged
            || changedKeys.contains("models.computeUnits")
            || changedKeys.contains("models.pauseOnLowPowerMode") {
            syncModelRuntimeSettings()
        }
        let nextRemoveOlder = store.value(for: "models.removeOlderVersionsAfterUpdate")?.boolValue ?? true
        if modelsRemoveOlderVersionsAfterUpdate != nextRemoveOlder { modelsRemoveOlderVersionsAfterUpdate = nextRemoveOlder }
        let nextNotifyLongJobs = store.bool(for: "appearance.notifications.longJobs")
        if notifyLongJobs != nextNotifyLongJobs { notifyLongJobs = nextNotifyLongJobs }
        let nextStyleDelay = store.double(for: "editing.stylePreviewDelay")
        if stylePreviewDelay != nextStyleDelay { stylePreviewDelay = nextStyleDelay }
        let nextBrushDefaults = StyleBrushDefaults(store: store)
        if brushDefaults != nextBrushDefaults { brushDefaults = nextBrushDefaults }
        let nextRetouchBrushDefaults = Self.readRetouchBrushDefaults(from: store)
        if retouchBrushDefaults != nextRetouchBrushDefaults { retouchBrushDefaults = nextRetouchBrushDefaults }
        let nextShotMatchMode = store.string(for: "editing.shotMatch.defaultMode")
            .flatMap(ShotMatchReference.Mode.init(rawValue:)) ?? .graded
        if shotMatchDefaultMode != nextShotMatchMode { shotMatchDefaultMode = nextShotMatchMode }
        let nextShotMatchSkinAware = store.bool(for: "editing.shotMatch.skinAwareWhenFacesFound")
        if shotMatchSkinAwareWhenFacesFound != nextShotMatchSkinAware {
            shotMatchSkinAwareWhenFacesFound = nextShotMatchSkinAware
        }
        let nextFfmpeg = store.optionalString(for: "tools.ffmpegPath")
        let nextFfprobe = store.optionalString(for: "tools.ffprobePath")
        if ffmpegPath != nextFfmpeg || ffprobePath != nextFfprobe {
            ffmpegPath = nextFfmpeg
            ffprobePath = nextFfprobe
            MediaFormats.setToolPaths(ffmpeg: ffmpegPath, ffprobe: ffprobePath)
        }
        let nextDev = store.bool(for: "tools.developerMode")
        if developerMode != nextDev { developerMode = nextDev }
        let nextPlaces = store.bool(for: "media.placeNames.enabled")
        if lookUpPlaceNames != nextPlaces { lookUpPlaceNames = nextPlaces }
        let nextAlbum = store.optionalString(for: "export.photosAlbum")
        if photosDestinationAlbum != nextAlbum { photosDestinationAlbum = nextAlbum }
        let nextCopyCaption = store.bool(for: "export.copyCaptionAfterExport")
        if copyCaptionAfterExport != nextCopyCaption { copyCaptionAfterExport = nextCopyCaption }
        let nextRevealInFinder = store.value(for: "export.revealInFinderAfterExport")?.boolValue ?? true
        if revealInFinderAfterExport != nextRevealInFinder { revealInFinderAfterExport = nextRevealInFinder }
        let nextLayout = Self.readLayout(from: store, inspectorWidth: resetInspectorWidth ? nil : layout.inspectorWidth)
        if layout != nextLayout { layout = nextLayout }

        let nextStillSteps = Self.readEnhanceSteps(from: store, video: false)
        if enhanceStillSteps != nextStillSteps { enhanceStillSteps = nextStillSteps }
        let nextVideoSteps = Self.readEnhanceSteps(from: store, video: true)
        if enhanceVideoSteps != nextVideoSteps { enhanceVideoSteps = nextVideoSteps }
        let nextAutoMethod = store.string(for: "editing.styleAuto.method")
            .flatMap(StyleAutoMethod.init(rawValue:)) ?? .standard
        if styleAutoMethod != nextAutoMethod { styleAutoMethod = nextAutoMethod }
        let nextCropGuide = store.string(for: "editing.crop.guide")
            .flatMap(CropGuideOverlay.init(settingSlug:)) ?? .thirds
        if cropGuide != nextCropGuide { cropGuide = nextCropGuide }
        let nextRipple = store.bool(for: "editing.timeline.rippleDelete")
        if rippleDelete != nextRipple { rippleDelete = nextRipple }
        let nextReelPreviews = store.bool(for: "timeline.reelPreviewsWhileIdle")
        if reelPreviewsWhileIdle != nextReelPreviews { reelPreviewsWhileIdle = nextReelPreviews }
        let nextCloudAIEnabled = store.value(for: "ai.cloud.enabled")?.boolValue ?? false
        if cloudAIEnabled != nextCloudAIEnabled { cloudAIEnabled = nextCloudAIEnabled }
        let nextCred = store.string(for: "ai.openRouter.credentialSource")
            .flatMap(GenerationWorkspace.CredentialSource.init(rawValue:)) ?? .disconnected
        if openRouterCredentialSource != nextCred { openRouterCredentialSource = nextCred }
        let nextGenMode = GenerationWorkspace.composerKind(
            store.string(for: "ai.generation.defaultMode").flatMap(GenerationKind.init(rawValue:)) ?? .image
        )
        if generationDefaultMode != nextGenMode { generationDefaultMode = nextGenMode }
        let nextStripMeta = store.value(for: "ai.generation.stripReferenceMetadata")?.boolValue ?? true
        if stripGenerationReferenceMetadata != nextStripMeta {
            stripGenerationReferenceMetadata = nextStripMeta
        }
        let nextSurface = store.string(for: "appearance.viewer.surface") ?? "auto"
        if viewerSurface != nextSurface { viewerSurface = nextSurface }
        let nextViewing = store.string(for: "appearance.viewer.sdrViewingTransform")
            .flatMap(ViewingTransform.init(rawValue:)) ?? .standard
        if sdrViewingTransform != nextViewing { sdrViewingTransform = nextViewing }

        if resetInspectorWidth || changedKeys.contains(where: { key in
            if let origin = SettingsRegistry.descriptor(for: key)?.legacyStorage?.origin,
               case .preferencesV1 = origin { return true }
            return false
        }) {
            save()
        }
    }

    private static func readTooltips(from store: SettingsStore) -> TooltipPreferences {
        var result = TooltipPreferences()
        if let raw = store.string(for: "appearance.tooltips.visibility"),
           let vis = TooltipPreferences.Visibility(rawValue: raw) {
            result.visibility = vis
        }
        result.delay = store.double(for: "appearance.tooltips.delay")
        result.duration = store.double(for: "appearance.tooltips.duration")
        return result
    }

    private static func readLayout(from store: SettingsStore, inspectorWidth: Double? = nil) -> LayoutPreferences {
        var result = LayoutPreferences()
        if let raw = store.string(for: "appearance.layout.selector"),
           let selector = SelectorSize(rawValue: raw) {
            result.selector = selector
        }
        result.fullStripForVideo = store.bool(for: "appearance.layout.fullStripForVideo")
        result.gridFraction = store.double(for: "appearance.layout.gridFraction")
        result.lanes = store.bool(for: "appearance.layout.showLanes")
        result.inspector = store.bool(for: "appearance.layout.showInspector")
        if let raw = store.string(for: "appearance.layout.side"),
           let side = LayoutSide(rawValue: raw) {
            result.side = side
        }
        result.inspectorWidth = inspectorWidth
        if let raw = store.string(for: "appearance.layout.previewArrangement"),
           let arrangement = PreviewArrangement(rawValue: raw) {
            result.arrangement = arrangement
        }
        result.multiPerPage = store.int(for: "appearance.layout.multiPerPage")
        if let raw = store.string(for: "appearance.layout.multiStyle"),
           let style = MultiPreviewStyle(rawValue: raw) {
            result.multiStyle = style
        }
        if let raw = store.string(for: "appearance.layout.profileGridAspect"),
           let gridAspect = ProfileGridAspect(rawValue: raw) {
            result.profileGridAspect = gridAspect
        }
        let anchor = store.string(for: "appearance.layout.infoOverlayAnchor")
            .flatMap(OverlayAnchor.init(rawValue:)) ?? PreviewOverlay.info.defaultPlacement.anchor
        let hidden = store.bool(for: "appearance.layout.infoOverlayHidden")
        result.setPlacement(PreviewOverlayPlacement(anchor: anchor, hidden: hidden), for: .info)
        return result.normalized()
    }

    private static func readRetouchBrushDefaults(from store: SettingsStore) -> [RetouchBrushFamily: RetouchBrushFamilyDefaults] {
        Dictionary(uniqueKeysWithValues: RetouchBrushFamily.allCases.map { family in
            let factory = RetouchBrushFamilyDefaults.factory(for: family)
            let size = store.double(for: family.sizeKey)
            let hardness = store.double(for: family.hardnessKey)
            let opacity = store.double(for: family.opacityKey)
            return (
                family,
                RetouchBrushFamilyDefaults(
                    size: size.isFinite ? min(0.30, max(0.005, size)) : factory.size,
                    hardness: hardness.isFinite ? min(1, max(0, hardness)) : factory.hardness,
                    opacity: opacity.isFinite ? min(1, max(0.05, opacity)) : factory.opacity
                )
            )
        })
    }

    private static func readEnhanceSteps(from store: SettingsStore, video: Bool) -> [EnhanceStep] {
        let key = video ? "editing.enhance.videoSteps" : "editing.enhance.stillSteps"
        let chosen = Set(store.stringList(for: key).flatMap { EnhanceStep.expandToken($0) ?? [] })
        return EnhanceStep.offered(video: video).filter(chosen.contains)
    }

    /// Whether a disclosure is open: the person's last choice for this id, or `defaultExpanded`.
    func isSectionExpanded(_ id: String, default defaultExpanded: Bool) -> Bool {
        if collapsedSections.contains(id) { return false }
        if expandedSections.contains(id) { return true }
        return defaultExpanded
    }

    /// Records the open or closed state of one or more disclosures, saving once.
    func setSections<S: Sequence>(_ ids: S, expanded: Bool) where S.Element == String {
        var collapsed = collapsedSections
        var opened = expandedSections
        for id in ids {
            if expanded {
                collapsed.remove(id)
                opened.insert(id)
            } else {
                opened.remove(id)
                collapsed.insert(id)
            }
        }
        guard collapsed != collapsedSections || opened != expandedSections else { return }
        collapsedSections = collapsed
        expandedSections = opened
        save()
    }

    /// Reset UI: forgets every saved section, including ids no panel uses any more, so each shows its collapsed
    /// default. `LuttySectionRegistry.reset()` calls it and then tells bound disclosures.
    func resetSections() {
        let hadSavedSection = lastSettingsSection != nil
        lastSettingsSection = nil
        hasAppliedInitialSettingsSection = false
        guard !collapsedSections.isEmpty || !expandedSections.isEmpty || hadSavedSection else { return }
        collapsedSections = []
        expandedSections = []
        save()
    }

    /// Puts back the saved sections Reset UI forgot.
    func restoreSections(collapsed: Set<String>, expanded: Set<String>) {
        guard collapsed != collapsedSections || expanded != expandedSections else { return }
        collapsedSections = collapsed
        expandedSections = expanded
        save()
    }

    /// Tells mounted disclosures bound to other state (`expanded:`) about a Collapse All, Expand All or Reset UI.
    func sendSectionCommand(_ action: LuttySectionCommand.Action, scope: LuttySectionScope?) {
        sectionCommandSerial += 1
        sectionCommand = LuttySectionCommand(serial: sectionCommandSerial, action: action, scope: scope)
    }

    private func save() {
        let stored = StoredSettings(tooltips: tooltips, appearance: appearance, shortcuts: shortcuts, showArt: showArt,
                                    stylePreviewDelay: stylePreviewDelay, tooltipTimingVersion: 1,
                                    ffmpegPath: ffmpegPath, ffprobePath: ffprobePath,
                                    collapsedSections: collapsedSections.isEmpty ? nil : collapsedSections,
                                    expandedSections: expandedSections.isEmpty ? nil : expandedSections,
                                    developerMode: developerMode, layout: layout, sectionStateVersion: 1,
                                    lookUpPlaceNames: lookUpPlaceNames, record: record,
                                    photosDestinationAlbum: photosDestinationAlbum,
                                    copyCaptionAfterExport: copyCaptionAfterExport,
                                    revealInFinderAfterExport: revealInFinderAfterExport,
                                    lastSettingsSection: lastSettingsSection,
                                    hasUsedRecord: hasUsedRecord ? true : nil,
                                    completedTutorials: completedTutorials.isEmpty ? nil : completedTutorials,
                                    resumeTutorialGuideID: resumeTutorialGuideID,
                                    resumeTutorialStepIndex: resumeTutorialGuideID != nil ? resumeTutorialStepIndex : nil,
                                    firstRunChecklistDismissed: firstRunChecklistDismissed ? true : nil,
                                    firstRunCompletedSteps: firstRunCompletedSteps.isEmpty ? nil : firstRunCompletedSteps,
                                    lastSeenWhatsNewVersion: lastSeenWhatsNewVersion,
                                    dismissedTipIDs: dismissedTipIDs.isEmpty ? nil : dismissedTipIDs,
                                    firstRunTourPromptDismissed: firstRunTourPromptDismissed ? true : nil,
                                    autoAdjustUseCount: autoAdjustUseCount > 0 ? autoAdjustUseCount : nil,
                                    longClipOpenCount: longClipOpenCount > 0 ? longClipOpenCount : nil,
                                    lastCountedLongClipPath: lastCountedLongClipPath,
                                    hasHiddenRegionOnce: hasHiddenRegionOnce ? true : nil,
                                    hasCompletedInitialEdit: hasCompletedInitialEdit ? true : nil)
        do {
            let data = try JSONEncoder().encode(stored)
            defaults.set(data, forKey: storageKey)
        } catch {
            settingsLogger.error("Failed to encode LuttySettings: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Dry-run diff preview for an in-app Settings JSON import (`UX-125`).
struct SettingsImportPreview: Identifiable, Equatable, Sendable {
    let id = UUID()
    let version: Int
    let changes: [SettingsImportChange]
    let unchangedCount: Int
    let unknownKeys: [String]
    let plan: SettingsImportPlan

    init(plan: SettingsImportPlan) {
        self.version = plan.version
        self.changes = plan.changes
        self.unchangedCount = plan.unchangedCount
        self.unknownKeys = plan.unknownKeys
        self.plan = plan
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.plan == rhs.plan
    }
}

import AppKit
import LuttyCore
import SwiftUI

struct TooltipPreferences: Codable, Equatable {
    enum Visibility: String, CaseIterable, Codable, Identifiable {
        case timed, whileHovered, off

        var id: Self { self }

        var title: String {
            switch self {
            case .timed: "Timed"
            case .whileHovered: "While Hovered"
            case .off: "Off"
            }
        }
    }

    var visibility = Visibility.timed
    var delay = 0.3
    var duration = 3.0
    static let fadeDuration = 0.5
}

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
}

enum LuttyAppearance: String, CaseIterable, Codable, Identifiable {
    case nearBlack, graphite

    var id: Self { self }
    var title: String { self == .nearBlack ? "Near Black" : "Graphite" }
}

@MainActor
final class LuttySettings: ObservableObject {
    static let shared = LuttySettings()
    static let defaultStylePreviewDelay = 0.5

    private struct StoredSettings: Codable {
        var tooltips = TooltipPreferences()
        var appearance = LuttyAppearance.nearBlack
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
    /// Tab opened on launch (`general.startPage`, `UX-256`). Defaults to `"media"`.
    @Published var startPage: String {
        didSet {
            guard !syncingFromStore else { return }
            if (try? store.set(.string(startPage), for: "general.startPage")) == nil {
                let authoritative = store.string(for: "general.startPage") ?? "media"
                if startPage != authoritative {
                    syncingFromStore = true
                    startPage = authoritative
                    syncingFromStore = false
                }
            }
        }
    }
    /// Whether launching Lutty reopens the last opened folder (`general.reopenLastFolder`, `UX-256`). On by default.
    @Published var reopenLastFolder: Bool {
        didSet {
            guard !syncingFromStore else { return }
            _ = try? store.set(.bool(reopenLastFolder), for: "general.reopenLastFolder")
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

    @Published var lastCountedLongClipPath: String? {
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
    @Published var rippleDelete: Bool {
        didSet {
            guard !syncingFromStore else { return }
            let val = SettingValue.bool(rippleDelete)
            _ = try? store.set(val, for: "editing.timeline.rippleDelete")
            SettingsMigration.mirrorToLegacyDefaults(val, for: "editing.timeline.rippleDelete", defaults: defaults)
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
        appearance = store.string(for: "appearance.theme").flatMap(LuttyAppearance.init(rawValue:)) ?? .nearBlack
        showArt = store.bool(for: "appearance.showArt")
        showTimelyTips = store.value(for: "appearance.tips.enabled")?.boolValue ?? true
        startPage = store.string(for: "general.startPage") ?? "media"
        reopenLastFolder = store.value(for: "general.reopenLastFolder")?.boolValue ?? true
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
        record = stored.record ?? RecordPreferences()
        layout = Self.readLayout(from: store, inspectorWidth: stored.layout?.inspectorWidth)

        enhanceStillSteps = Self.readEnhanceSteps(from: store, video: false)
        enhanceVideoSteps = Self.readEnhanceSteps(from: store, video: true)
        styleAutoMethod = store.string(for: "editing.styleAuto.method").flatMap(StyleAutoMethod.init(rawValue:)) ?? .standard
        cropGuide = store.string(for: "editing.crop.guide").flatMap(CropGuideOverlay.init(settingSlug:)) ?? .thirds
        rippleDelete = store.bool(for: "editing.timeline.rippleDelete")
        openRouterCredentialSource = store.string(for: "ai.openRouter.credentialSource")
            .flatMap(GenerationWorkspace.CredentialSource.init(rawValue:)) ?? .disconnected
        generationDefaultMode = GenerationWorkspace.composerKind(
            store.string(for: "ai.generation.defaultMode").flatMap(GenerationKind.init(rawValue:)) ?? .image
        )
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
            return descriptor.key == "export.photosAlbum" ? "None (Recents)" : "Automatic"
        case .stringList:
            let items = value.stringListValue ?? []
            if items.isEmpty { return "None" }
            return items.map { item in
                switch item {
                case "colour": "Colour"
                case "frame": "Level & Frame"
                case "audio": "Loudness"
                default: item.capitalized
                }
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
            "general.startPage",
            "general.reopenLastFolder",
            "general.recentFolders.limit",
            "appearance.tips.enabled",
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
        let nextAppearance = store.string(for: "appearance.theme").flatMap(LuttyAppearance.init(rawValue:)) ?? .nearBlack
        if appearance != nextAppearance {
            OptionTooltips.dismissAll()
            appearance = nextAppearance
        }
        let nextShowArt = store.bool(for: "appearance.showArt")
        if showArt != nextShowArt { showArt = nextShowArt }
        let nextShowTips = store.value(for: "appearance.tips.enabled")?.boolValue ?? true
        if showTimelyTips != nextShowTips { showTimelyTips = nextShowTips }
        let nextStartPage = store.string(for: "general.startPage") ?? "media"
        if startPage != nextStartPage { startPage = nextStartPage }
        let nextReopenLast = store.value(for: "general.reopenLastFolder")?.boolValue ?? true
        if reopenLastFolder != nextReopenLast { reopenLastFolder = nextReopenLast }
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
        let nextCred = store.string(for: "ai.openRouter.credentialSource")
            .flatMap(GenerationWorkspace.CredentialSource.init(rawValue:)) ?? .disconnected
        if openRouterCredentialSource != nextCred { openRouterCredentialSource = nextCred }
        let nextGenMode = GenerationWorkspace.composerKind(
            store.string(for: "ai.generation.defaultMode").flatMap(GenerationKind.init(rawValue:)) ?? .image
        )
        if generationDefaultMode != nextGenMode { generationDefaultMode = nextGenMode }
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
        let chosen = Set(store.stringList(for: key).compactMap(EnhanceStep.init(rawValue:)))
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
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: storageKey)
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

@MainActor
enum LuttyTheme {
    nonisolated static let railWidth: CGFloat = 56
    nonisolated static let paneInset: CGFloat = 18
    nonisolated static let inspectorMinWidth: CGFloat = 368
    nonisolated static let inspectorMaxWidth: CGFloat = 396
    static let bodyFont: Font = .system(size: 15)
    static let secondaryFont: Font = .system(size: 13)
    static let captionFont: Font = .system(size: 11)
    static let microFont: Font = .system(size: 10)
    static let sectionFont: Font = .system(size: 17, weight: .semibold)
    static let titleFont: Font = .system(size: 23, weight: .semibold)
    nonisolated static let actionMinSize: CGFloat = 32
    nonisolated static let segmentMinHeight: CGFloat = 28
    nonisolated static let trayControlSize = CGSize(width: 30, height: 28)
    nonisolated static let trayGlyphSize: CGFloat = 15
    nonisolated static let playButtonSize = CGSize(width: 26, height: 26)
    nonisolated static let panelCornerRadius: CGFloat = 12
    nonisolated static let controlCornerRadius: CGFloat = 8
    nonisolated static let fieldCornerRadius: CGFloat = 6
    nonisolated static let badgeCornerRadius: CGFloat = 5
    nonisolated static let sectionSpacing: CGFloat = 20
    nonisolated static let controlSpacing: CGFloat = 12
    nonisolated static let rowSpacing: CGFloat = 8
    nonisolated static let groupIndent: CGFloat = 12
    nonisolated static let disabledOpacity: Double = 0.45

    static func inspectorWidth(windowWidth: CGFloat) -> CGFloat {
        LayoutPreferences.automaticInspectorWidth(windowWidth: windowWidth)
    }
    static var canvas: Color { color(0x040405, 0x121315) }
    static var rail: Color { color(0x080809, 0x181A1D) }
    static var inspector: Color { color(0x0B0B0D, 0x202227) }
    static var raised: Color { color(0x15161A, 0x2A2C32) }
    static var divider: Color {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            ? color(0x808792, 0x9299A5) : color(0x292B32, 0x3E424B)
    }
    static let primary = rgb(0xF0F1F3)
    static let secondary = rgb(0xB6BAC3)
    static let accent = rgb(0x72A6FF)
    /// Muted semantic status colours tuned for dark inspector surfaces (Plan 100).
    static var warning: Color { color(0xE0A85B, 0xE8B468) }
    static var error: Color { color(0xE07373, 0xEA8080) }
    static var success: Color { color(0x7EC48F, 0x8BD09B) }
    /// High-clarity live / recording indicator red.
    static var live: Color { color(0xE5484D, 0xEF5358) }

    /// Per-tab rail accent tokens derived from each tab's masthead artwork SVG palette (`IDEAS #2`).
    static func railAccent(for page: Page) -> Color {
        switch page {
        case .media: rgb(0x82ABC5)      // TabMedia.svg cerulean
        case .looks: rgb(0xB599DB)      // TabStyles.svg lavender
        case .picture: rgb(0x81ABAA)    // TabPicture.svg sea-glass teal
        case .audio: rgb(0x8AC4CE)      // TabAudio.svg aqua-cyan
        case .text: rgb(0xAF9D7F)       // TabText.svg warm parchment
        case .record: rgb(0xD98282)     // Record muted coral-rose
        case .unify: rgb(0x7FA1C3)      // TabUnify.svg steel blue
        case .batch: rgb(0x96A6C9)      // TabBatch.svg periwinkle slate
        case .export: rgb(0xC19D78)     // TabExport.svg warm amber
        case .settings: rgb(0xA0B197)   // TabSettings.svg sage green
        case .help: rgb(0x8CA9DB)       // TabHelp.svg cornflower blue
        case .generation: rgb(0x9DA8D1) // TabGeneration.svg indigo-periwinkle
        case .automation: rgb(0x90B6AC) // TabAutomation.svg mint sage
        case .updates: rgb(0x8CA9DB)    // TabHelp.svg cornflower blue
        }
    }

    /// Height of a labelled control row and of the control in it, so every form row in the inspector is the same.
    nonisolated static let formRowHeight: CGFloat = 30
    nonisolated static let formControlHeight: CGFloat = 30
    /// Least width of the value control in a labelled row. The controls end at the pane's trailing edge and most
    /// are this wide, so their leading edges line up too; a long value grows toward the label.
    nonisolated static let formFieldWidth: CGFloat = 150

    /// The surface behind an option, a button or a row. It is flat and dark: an unselected surface is a hairline
    /// on the pane's own background, and a selected one is an accent outline over a faint tint. `raised` is for
    /// surfaces that float over other content, such as tooltips, and is not used for controls.
    static func optionSurface(selected: Bool, cornerRadius: CGFloat = controlCornerRadius) -> some View {
        LuttyOptionSurface(selected: selected, cornerRadius: cornerRadius)
    }

    private static func color(_ nearBlack: Int, _ graphite: Int) -> Color {
        rgb(LuttySettings.shared.appearance == .nearBlack ? nearBlack : graphite)
    }

    private static func rgb(_ value: Int) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 255) / 255,
              green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}

/// Draws `LuttyTheme.optionSurface`. With Increase Contrast or Differentiate Without Color, a selected surface has
/// a heavier outline in the text colour, so it does not rely on the accent hue.
struct LuttyOptionSurface: View {
    let selected: Bool
    var cornerRadius: CGFloat = LuttyTheme.controlCornerRadius

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        let emphasise = differentiateWithoutColor || contrast == .increased
        ZStack {
            if selected {
                shape.fill(LuttyTheme.accent.opacity(0.07))
                shape.strokeBorder(emphasise ? LuttyTheme.primary : LuttyTheme.accent, lineWidth: emphasise ? 2.5 : 1.5)
            } else {
                shape.strokeBorder(LuttyTheme.divider, lineWidth: 1)
            }
        }
    }
}

struct LuttyOptionLabel: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 2) {
            Text(title)
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.92)
            Text(subtitle)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(2)
        }
        .multilineTextAlignment(.center)
    }
}

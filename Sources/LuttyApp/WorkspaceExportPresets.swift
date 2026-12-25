import Foundation
import LuttyCore
import LuttyProject
import SwiftUI

/// Photo | Video export mode switching, user-saved export presets, and mixed Photo + Video Batch export.
@MainActor
extension Workspace {
    // MARK: Active preset resolution

    var selectedUserExportPreset: UserExportPreset? {
        guard let id = selectedUserExportPresetID else { return nil }
        return userExportPresets.first(where: { $0.id == id })
    }

    var activeExportPresetID: String {
        selectedUserExportPreset?.id ?? exportTarget.rawValue
    }

    var activeExportPresetTitle: String {
        selectedUserExportPreset?.name ?? exportTarget.title
    }

    var activeExportBaseTarget: ExportTarget {
        if let saved = selectedUserExportPreset,
           let base = ExportTarget(rawValue: saved.basePreset) {
            return base
        }
        return exportTarget
    }

    /// Whether the Export inspector is currently showing Photo (still) controls.
    /// Governed directly by the top-level `Photo | Video` tab switcher (`IDEAS #5`).
    var outputsStillInExportInspector: Bool {
        exportMediaMode == .photo
    }

    /// Media composition of an Export scope (`Files` sub-page auto-adaptation, Plan 117 §2.1).
    enum ExportScopeMediaComposition: Equatable {
        case empty
        case photosOnly(Int)
        case videosOnly(Int)
        case mixed(photos: Int, videos: Int)

        var hasVideos: Bool {
            switch self {
            case .videosOnly, .mixed: true
            case .empty, .photosOnly: false
            }
        }

        var hasPhotos: Bool {
            switch self {
            case .photosOnly, .mixed: true
            case .empty, .videosOnly: false
            }
        }
    }

    func exportScopeMediaComposition(for scope: AppExportScope? = nil) -> ExportScopeMediaComposition {
        let scoped = exportScopedURLs(for: scope ?? exportScope)
        guard !scoped.isEmpty else { return .empty }
        let photos = scoped.count(where: GradeEngine.isStill)
        let videos = scoped.count(where: GradeEngine.isVideo)
        if photos > 0 && videos > 0 { return .mixed(photos: photos, videos: videos) }
        if videos > 0 { return .videosOnly(videos) }
        if photos > 0 { return .photosOnly(photos) }
        return .empty
    }

    /// Resolves the displayed `Photo | Video` preset grid mode for `Export › Files`, auto-adapting to
    /// single-kind scopes so users never hit a `"Switch to Photo/Video"` dead-end blocker (Plan 117 §2.1).
    func displayedExportMediaMode(tutorials: GuidedTutorials) -> ExportMediaKind {
        if case let .preset(expectedTarget) = tutorials.expected {
            if !ExportTarget.presets(for: exportMediaMode).contains(expectedTarget) {
                if ExportTarget.presets(for: .video).contains(expectedTarget) { return .video }
                if ExportTarget.presets(for: .photo).contains(expectedTarget) { return .photo }
            }
        }
        switch exportScopeMediaComposition() {
        case .photosOnly:
            return .photo
        case .videosOnly:
            return .video
        case .mixed, .empty:
            return exportMediaMode
        }
    }

    /// Keeps `exportMediaMode` and active preset synced to single-kind scopes automatically (Plan 117 §2.1).
    func syncExportMediaModeToScope(scope: AppExportScope? = nil) {
        if case .preset = tutorials.expected { return }
        let desiredKind: ExportMediaKind? = switch exportScopeMediaComposition(for: scope) {
        case .photosOnly: .photo
        case .videosOnly: .video
        case .mixed, .empty: nil
        }
        guard let desiredKind else { return }
        if exportMediaMode != desiredKind {
            rememberCurrentExportTarget(for: exportMediaMode)
            exportMediaMode = desiredKind
        }
        exportMediaModeManuallyPinned = false
        lastAutoFollowedMediaKind = desiredKind
        ensureActiveExportPresetSupports(desiredKind)
    }

    func detachUserExportPresetIfNeeded() {
        guard !isApplyingSavedExportPreset, selectedUserExportPresetID != nil else { return }
        selectedUserExportPresetID = nil
    }

    /// Safe filename slug derived from a built-in or `user:<slug>` preset ID.
    static func exportPresetFilenameSlug(_ presetID: String) -> String {
        ProductionExport.presetFilenameSlug(presetID)
    }

    func exportPresetTitle(for presetID: String) -> String {
        if presetID.hasPrefix(UserExportPreset.idPrefix),
           let saved = userExportPresets.first(where: { $0.id == presetID }) {
            return saved.name
        }
        return ExportTarget(rawValue: presetID)?.title ?? ExportSet.presetTitle(for: presetID)
    }

    // MARK: Photo | Video export mode switching

    /// Auto-follows the selected file's media kind unless the user pinned the opposite mode for the same kind.
    func exportSelectionChanged() {
        guard let selection else { return }
        let newKind: ExportMediaKind = GradeEngine.isVideo(selection) ? .video : .photo
        if !exportMediaModeManuallyPinned || lastAutoFollowedMediaKind != newKind {
            if exportMediaMode != newKind {
                rememberCurrentExportTarget(for: exportMediaMode)
                exportMediaMode = newKind
            }
            exportMediaModeManuallyPinned = false
            lastAutoFollowedMediaKind = newKind
            ensureActiveExportPresetSupports(newKind)
        }
    }

    /// Explicitly switches the Export Presets view between Photo and Video modes.
    func setExportMediaMode(_ kind: ExportMediaKind) {
        guard kind != exportMediaMode else { return }
        rememberCurrentExportTarget(for: exportMediaMode)
        exportMediaMode = kind
        if let selection {
            let selectionKind: ExportMediaKind = GradeEngine.isVideo(selection) ? .video : .photo
            exportMediaModeManuallyPinned = (selectionKind != kind)
            lastAutoFollowedMediaKind = selectionKind
        } else {
            exportMediaModeManuallyPinned = false
        }
        ensureActiveExportPresetSupports(kind)
    }

    private func rememberCurrentExportTarget(for kind: ExportMediaKind) {
        guard selectedUserExportPresetID == nil else { return }
        if kind == .photo, ExportTarget.presets(for: .photo).contains(exportTarget) {
            lastPhotoExportTarget = exportTarget
        } else if kind == .video, ExportTarget.presets(for: .video).contains(exportTarget) {
            lastVideoExportTarget = exportTarget
        }
    }

    /// Shows a project created just now with the first presets its settings chose. Call it after mounting, before
    /// any media is added.
    func startNewProjectExportPresets(_ configuration: ProjectExportConfiguration, kind: ProjectKind) {
        let settings = configuration.mediaEdit
        exportFramingIsAutomatic = true
        exportMediaMode = kind == .reel ? .video : .photo
        exportMediaModeManuallyPinned = false
        lastAutoFollowedMediaKind = nil
        if let saved = UserExportPresetStore.shared.preset(id: settings.activePresetID) {
            loadUserExportPresets()
            selectUserExportPreset(saved)
        } else {
            updateDefaultFramingForPresetChange()
        }
        newProjectExportPresetIDs = [.photo: settings.photoPresetID, .video: settings.videoPresetID]
    }

    /// Applies the first preset for `kind` the first time a new project needs one.
    private func applyNewProjectExportPreset(for kind: ExportMediaKind) -> Bool {
        var remaining = newProjectExportPresetIDs
        guard let presetID = remaining.removeValue(forKey: kind) else { return false }
        // Applying a preset clears the list, so the other kind's preset goes back afterwards.
        defer { newProjectExportPresetIDs = remaining }
        if presetID == activeExportPresetID { return true }
        if let saved = UserExportPresetStore.shared.preset(id: presetID) {
            loadUserExportPresets()
            selectUserExportPreset(saved)
            return true
        }
        guard let target = ExportTarget(rawValue: presetID), target.supports(kind) else { return false }
        let leavesSavedPreset = selectedUserExportPresetID != nil
        exportTarget = target
        // The saved preset's own choice about location ends with it.
        if leavesSavedPreset { exportLocation = target.defaultIncludeLocation }
        return true
    }

    private func ensureActiveExportPresetSupports(_ kind: ExportMediaKind) {
        if applyNewProjectExportPreset(for: kind) { return }
        if let saved = selectedUserExportPreset {
            if saved.mediaKind != kind {
                selectedUserExportPresetID = nil
                exportTarget = kind == .photo ? lastPhotoExportTarget : lastVideoExportTarget
            }
            return
        }
        if exportTarget == .custom {
            exportTarget = kind == .photo ? .customPhoto : .customVideo
            return
        }
        let validForMode = ExportTarget.presets(for: kind)
        if !validForMode.contains(exportTarget) {
            let fallback = kind == .photo ? lastPhotoExportTarget : lastVideoExportTarget
            exportTarget = validForMode.contains(fallback)
                ? fallback
                : .original
        }
    }

    // MARK: Saved user export presets CRUD

    func loadUserExportPresets() {
        let loaded = UserExportPresetStore.shared.allPresets()
        userExportPresets = loaded
        if let selectedID = selectedUserExportPresetID,
           !loaded.contains(where: { $0.id == selectedID }) {
            selectedUserExportPresetID = nil
        }
        if batchPhotoPresetID.hasPrefix(UserExportPreset.idPrefix),
           !loaded.contains(where: { $0.id == batchPhotoPresetID && $0.mediaKind == .photo }) {
            batchPhotoPresetID = ExportTarget.web2048.rawValue
        }
        if batchVideoPresetID.hasPrefix(UserExportPreset.idPrefix),
           !loaded.contains(where: { $0.id == batchVideoPresetID && $0.mediaKind == .video }) {
            batchVideoPresetID = ExportTarget.youtubeHD.rawValue
        }
    }

    /// Default framing for the currently selected preset and media mode.
    var defaultExportAspectForCurrentPreset: ExportAspect {
        let raw = ExportFramingState.automaticAspect(
            for: exportTarget.rawValue,
            isVideo: exportMediaMode == .video,
            isUserPreset: selectedUserExportPresetID != nil
        )
        return ExportAspect(rawValue: raw) ?? .keep
    }

    /// Framing (`aspect`) for one file in a single, mixed, or batch export, following a saved preset's aspect,
    /// automatic Instagram photo Fill Frame while `exportFramingIsAutomatic` is on, or the user's chosen framing.
    func resolvedExportAspect(for presetID: String, isVideo: Bool, userPreset: UserExportPreset? = nil) -> ExportAspect {
        if let saved = userPreset.flatMap({ ExportAspect(rawValue: $0.aspect) }) {
            return saved
        }
        if exportFramingIsAutomatic {
            let raw = ExportFramingState.automaticAspect(for: presetID, isVideo: isVideo, isUserPreset: false)
            return ExportAspect(rawValue: raw) ?? .keep
        }
        return exportAspect
    }

    /// Applies Fill Frame by default for built-in Instagram photo presets while automatic framing is on.
    func updateDefaultFramingForPresetChange() {
        guard !isApplyingSavedExportPreset else { return }
        var state = ExportFramingState(aspect: exportAspect.rawValue, isAutomatic: exportFramingIsAutomatic)
        state.updateForPreset(
            exportTarget.rawValue,
            isVideo: exportMediaMode == .video,
            isUserPreset: selectedUserExportPresetID != nil
        )
        let resolved = ExportAspect(rawValue: state.aspect) ?? .keep
        if exportAspect != resolved {
            exportAspect = resolved
        }
    }

    func selectBuiltInExportTarget(_ target: ExportTarget) {
        newProjectExportPresetIDs = [:]
        let wasUserPreset = selectedUserExportPresetID != nil
        selectedUserExportPresetID = nil
        if target.supports(.photo) && !target.supports(.video) {
            exportMediaMode = .photo
        } else if target.supports(.video) && !target.supports(.photo) {
            exportMediaMode = .video
        }
        if let selection {
            let selectionKind: ExportMediaKind = GradeEngine.isVideo(selection) ? .video : .photo
            exportMediaModeManuallyPinned = (selectionKind != exportMediaMode)
            lastAutoFollowedMediaKind = selectionKind
        }
        let changed = exportTarget != target
        exportTarget = target
        if wasUserPreset && !changed {
            updateDefaultFramingForPresetChange()
        }
        if target.isPrintPreset, let printSize = ExportPrintSize(presetID: target.rawValue) {
            ExportRecentPresetsStore.shared.lastPrintSize = printSize
        }
        if wasUserPreset { exportLocation = exportLocation && target.defaultIncludeLocation }
        if !changed || wasUserPreset {
            exportDPI = nil
            exportIncludeMetadata = true
            if target.isPrintPreset {
                printFormatOverride = nil
            }
        }
    }

    func selectUserExportPreset(_ preset: UserExportPreset) {
        newProjectExportPresetIDs = [:]
        isApplyingSavedExportPreset = true
        defer { isApplyingSavedExportPreset = false }
        exportFramingIsAutomatic = false
        selectedUserExportPresetID = preset.id
        exportMediaMode = preset.mediaKind
        if let selection {
            let selectionKind: ExportMediaKind = GradeEngine.isVideo(selection) ? .video : .photo
            exportMediaModeManuallyPinned = (selectionKind != preset.mediaKind)
            lastAutoFollowedMediaKind = selectionKind
        }
        let baseTarget = ExportTarget(rawValue: preset.basePreset)
            ?? (preset.mediaKind == .photo ? .customPhoto : .customVideo)
        let targetChanged = exportTarget != baseTarget
        exportTarget = baseTarget
        exportAspect = ExportAspect(rawValue: preset.aspect) ?? .keep
        exportLocation = preset.includeLocation
        exportIncludeMetadata = preset.includeMetadata
        applySavedExportSettings(preset.settings, baseTarget: baseTarget, mediaKind: preset.mediaKind)
        if targetChanged || (isVideo && grade.audio.normalizeLoudness && grade.audio.loudnessTarget == nil) {
            if isVideo, grade.audio.normalizeLoudness, grade.audio.loudnessTarget == nil {
                refreshAudioMix()
            }
        }
    }

    private func applySavedExportSettings(
        _ settings: [String: String],
        baseTarget: ExportTarget,
        mediaKind: ExportMediaKind
    ) {
        let wasApplying = isApplyingSavedExportPreset
        isApplyingSavedExportPreset = true
        defer { isApplyingSavedExportPreset = wasApplying }

        let isVideoKind = mediaKind == .video
        let parsedDPI = settings["dpi"].flatMap(Int.init)
        exportDPI = (baseTarget.isPrintPreset && parsedDPI == 300) ? nil : parsedDPI

        // Framing fill
        if let rawFill = settings["fill"], let fill = ProductionExport.FillMode(rawValue: rawFill.lowercased()) {
            exportFill = fill
        } else {
            exportFill = .color
        }
        exportMatteWidth = settings["matteWidth"].flatMap(Double.init) ?? ProductionExport.defaultMatteWidth
        exportMatteColor = settings["matteColor"] ?? ProductionExport.defaultMatteColor
        exportFillColor = settings["fillColor"] ?? "000000"

        // Target size / audio budget
        if let rawTarget = settings["targetBytes"], let bytes = Int64(rawTarget), bytes > 0 {
            if isVideoKind {
                deliveryBudget.enabled = true
                let mb = Double(bytes) / 1_000_000.0
                deliveryBudget.megabytes = ProductionExport.formatPOSIXDecimal(mb, maxFractionDigits: 2)
                instagramStillAutoFit = false
            } else {
                deliveryBudget.enabled = false
                instagramStillAutoFit =
                    [.instagramFeed, .instagramPortrait, .instagramSquare, .instagramStory].contains(baseTarget)
                    && bytes == InstagramPreflight.stillAutoFitTargetBytes
            }
        } else {
            deliveryBudget.enabled = false
            instagramStillAutoFit = !isVideoKind && ProductionExport.parseBoolSetting(settings["autoFit8MB"] ?? "") == true
        }
        if let rawAudio = settings["audioMode"], let audio = DeliveryBudget.Audio(rawValue: rawAudio.lowercased()) {
            deliveryBudget.audio = audio
        } else {
            deliveryBudget.audio = .automatic
        }
        deliveryBudget.audioKbps = settings["audioKbps"].flatMap(Int.init)
        exportFrameProcessing = isVideoKind ? ExportFrameProcessing.fromSettings(settings) : ExportFrameProcessing()

        // Reset preset-specific overrides cleanly before applying the selected base preset's values.
        printFormatOverride = nil
        printOrientation = "auto"
        printColorSpace = .sRGB
        printBitDepth = 16
        portfolioFormat = .jpeg
        portfolioColorSpace = .displayP3
        pngAlphaBitDepth = 8
        pngAlphaColorSpace = .displayP3
        archivalTIFFCompression = "lzw"
        archivalTIFFColorSpace = .displayP3
        hdrHEIFQuality = "0.9"
        hdrHEIFColorSpace = .displayP3
        highDefColorSpace = .sRGB
        instagramReelDynamicRange = .sdr
        verticalHDCodec = "h264"
        verticalHDDynamicRange = .sdr
        highDefCodec = "prores"
        highDefDynamicRange = .sdr

        // Preset-specific controls
        switch baseTarget {
        case .print4x6, .print5x7, .print8x10, .printA4:
            printFormatOverride = settings["format"].flatMap(MediaFormats.StillFormat.init(name:))
            printOrientation = settings["orientation"]?.lowercased() ?? "auto"
            printColorSpace = settings["colorSpace"].flatMap { try? StillColorSpace(setting: $0) } ?? .sRGB
            printBitDepth = settings["bitDepth"].flatMap(Int.init) ?? 16
        case .portfolio4K:
            portfolioFormat = settings["format"].flatMap(MediaFormats.StillFormat.init(name:)) ?? .jpeg
            portfolioColorSpace = settings["colorSpace"].flatMap { try? StillColorSpace(setting: $0) } ?? .displayP3
        case .pngAlpha:
            pngAlphaBitDepth = settings["bitDepth"].flatMap(Int.init) ?? 8
            pngAlphaColorSpace = settings["colorSpace"].flatMap { try? StillColorSpace(setting: $0) } ?? .displayP3
        case .archivalTIFF:
            archivalTIFFCompression = settings["compression"]?.lowercased() ?? "lzw"
            archivalTIFFColorSpace = settings["colorSpace"].flatMap { try? StillColorSpace(setting: $0) } ?? .displayP3
        case .hdrHEIF:
            hdrHEIFQuality = settings["quality"] ?? settings["jpegQuality"] ?? "0.9"
            hdrHEIFColorSpace = .displayP3
        case .highDefImage:
            highDefColorSpace = settings["colorSpace"].flatMap { try? StillColorSpace(setting: $0) } ?? .sRGB
        case .instagramReel:
            instagramReelDynamicRange = settings["dynamicRange"].flatMap { DynamicRange(rawValue: $0.lowercased()) } ?? .sdr
        case .verticalHD:
            let codec = settings["codec"].flatMap(MediaFormats.VideoCodec.init(setting:)) ?? .h264
            verticalHDCodec = codec.rawValue
            verticalHDDynamicRange = settings["dynamicRange"].flatMap { DynamicRange(rawValue: $0.lowercased()) } ?? .sdr
        case .highDefVideo:
            let codec = settings["codec"].flatMap(MediaFormats.VideoCodec.init(setting:)) ?? .proRes
            highDefCodec = codec == .hevc10 ? MediaFormats.VideoCodec.hevc10.rawValue : "prores"
            highDefDynamicRange = settings["dynamicRange"].flatMap { DynamicRange(rawValue: $0.lowercased()) } ?? .sdr
        case .customPhoto, .customVideo, .custom:
            customExport.apply(from: settings, video: isVideoKind)
        default:
            break
        }
    }

    @discardableResult
    func saveCurrentExportPreset(name: String) throws -> UserExportPreset {
        let mode = exportMediaMode
        let baseTarget = activeExportBaseTarget
        let resolvedBaseID: String
        if baseTarget == .custom {
            resolvedBaseID = mode == .video ? ExportTarget.customVideo.rawValue : ExportTarget.customPhoto.rawValue
        } else if baseTarget.supports(mode) {
            resolvedBaseID = baseTarget.rawValue
        } else {
            resolvedBaseID = mode == .video ? ExportTarget.customVideo.rawValue : ExportTarget.customPhoto.rawValue
        }

        var settings = exportSettings(video: mode == .video, includeCarouselSplit: false)
        // `UserExportPreset` stores metadata/location privacy as first-class fields; drop transient keys.
        settings.removeValue(forKey: "includeMetadata")
        settings.removeValue(forKey: "stripGPS")
        settings.removeValue(forKey: "time")
        settings.removeValue(forKey: "carouselSlides")
        settings.removeValue(forKey: "carouselAlign")
        // Preserve only safe non-UI keys when re-saving from an existing user preset with the same base.
        if let currentSaved = selectedUserExportPreset, currentSaved.basePreset == resolvedBaseID {
            for key in ["complexityProbe", "autoTrackMasks"] {
                if settings[key] == nil, let value = currentSaved.settings[key] {
                    settings[key] = value
                }
            }
            if (baseTarget.isPrintPreset || (resolvedBaseID == "custom-photo" && settings["format"] == "tiff")),
               settings["compression"] == nil,
               let compression = currentSaved.settings["compression"] {
                settings["compression"] = compression
            }
        }

        let draft = UserExportPreset(
            name: name,
            mediaKind: mode,
            basePreset: resolvedBaseID,
            aspect: exportAspect.rawValue,
            includeLocation: exportLocation,
            includeMetadata: exportIncludeMetadata,
            settings: settings
        )
        let saved = try UserExportPresetStore.shared.save(draft)
        lastDeletedUserExportPreset = nil
        loadUserExportPresets()
        selectUserExportPreset(saved)
        status = "Saved export preset \"\(saved.name)\"."
        return saved
    }

    @discardableResult
    func renameUserExportPreset(id: String, to newName: String) throws -> UserExportPreset {
        let updated = try UserExportPresetStore.shared.rename(id: id, to: newName)
        loadUserExportPresets()
        status = "Renamed export preset to \"\(updated.name)\"."
        return updated
    }

    func deleteUserExportPreset(id: String) throws {
        guard let removed = try UserExportPresetStore.shared.remove(id: id) else { return }
        lastDeletedUserExportPreset = removed
        if selectedUserExportPresetID == id {
            selectedUserExportPresetID = nil
        }
        loadUserExportPresets()
        status = "Deleted export preset \"\(removed.name)\"."
    }

    func undoDeleteUserExportPreset() {
        guard let deleted = lastDeletedUserExportPreset else { return }
        do {
            let restored = try UserExportPresetStore.shared.save(deleted)
            lastDeletedUserExportPreset = nil
            loadUserExportPresets()
            selectUserExportPreset(restored)
            succeeded(doing: "restore the preset")
            status = "Restored export preset \"\(restored.name)\"."
        } catch {
            report(error, doing: "restore the preset")
        }
    }

    // MARK: Compact Print Size (`UX-099`)

    /// Maps the compact `Print Size` segmented picker (`4×6 | 5×7 | 8×10 | A4`) 1:1 onto the four `print-*` preset IDs.
    var activePrintSize: ExportPrintSize {
        ExportPrintSize(presetID: activeExportBaseTarget.rawValue) ?? ExportRecentPresetsStore.shared.lastPrintSize
    }

    func selectPrintSize(_ size: ExportPrintSize) {
        ExportRecentPresetsStore.shared.lastPrintSize = size
        guard let target = ExportTarget(rawValue: size.presetID) else { return }
        selectBuiltInExportTarget(target)
    }

    /// Selects the single `Print (300 DPI)` tile using the last chosen print size (defaults to `4×6`).
    func selectCompactPrintTile() {
        selectPrintSize(ExportRecentPresetsStore.shared.lastPrintSize)
    }

    // MARK: Mixed Batch Export (Photo + Video)

    func setBatchExportMediaModeManually(_ kind: ExportMediaKind) {
        BatchApplySessionStore.shared.batchExportMediaModePinned = true
        if batchExportMediaMode != kind {
            batchExportMediaMode = kind
        }
    }

    /// Smart default segment for `Batch › Export` (`UX-100`):
    /// - 0 selected: defaults to the current file's media kind;
    /// - single-kind selection: auto-follows that kind;
    /// - mixed selection: defaults to the majority kind (unless explicitly pinned by click).
    func batchExportSelectionChanged() {
        if batchSelection.isEmpty {
            guard !BatchApplySessionStore.shared.batchExportMediaModePinned else { return }
            if let selection {
                let kind: ExportMediaKind = GradeEngine.isVideo(selection) ? .video : .photo
                if batchExportMediaMode != kind { batchExportMediaMode = kind }
            }
            return
        }
        let photoCount = batchSelection.count(where: GradeEngine.isStill)
        let videoCount = batchSelection.count(where: GradeEngine.isVideo)
        if photoCount > 0 && videoCount == 0 {
            if batchExportMediaMode != .photo { batchExportMediaMode = .photo }
        } else if videoCount > 0 && photoCount == 0 {
            if batchExportMediaMode != .video { batchExportMediaMode = .video }
        } else if !BatchApplySessionStore.shared.batchExportMediaModePinned {
            let majority: ExportMediaKind = videoCount > photoCount ? .video : .photo
            if batchExportMediaMode != majority { batchExportMediaMode = majority }
        }
    }

    /// Evaluates aggregated `InstagramPreflight` warnings and compatibility skips across Batch targets (`UX-250`).
    func batchPreflightSummary(for targets: [URL]) -> InstagramPreflight.BatchSummary {
        guard !targets.isEmpty else { return .empty }
        let autoFit8MB = BatchApplySessionStore.shared.batchStillAutoFit8MB
        let inputs: [InstagramPreflight.BatchInput] = targets.map { url in
            let isVideo = GradeEngine.isVideo(url)
            let presetID: String
            if batchExportMode == .carousel {
                presetID = batchCarouselOptions.frame.presetID
            } else {
                presetID = isVideo ? effectiveBatchVideoPresetID : effectiveBatchPhotoPresetID
            }
            let presetTitle = exportPresetTitle(for: presetID)
            let compatible: Bool
            if batchExportMode == .carousel {
                compatible = !isVideo || batchCarouselOptions.frame.supportsVideo
            } else {
                compatible = ExportPresetCatalog.supports(presetID: presetID, isVideo: isVideo)
            }
            guard compatible else {
                return InstagramPreflight.BatchInput(
                    url: url,
                    isVideo: isVideo,
                    presetID: presetID,
                    presetTitle: presetTitle,
                    compatible: false,
                    notices: []
                )
            }
            let savedUserPreset = presetID.hasPrefix(UserExportPreset.idPrefix)
                ? userExportPresets.first(where: { $0.id == presetID })
                : nil
            let effectiveBaseID = savedUserPreset?.basePreset ?? presetID
            guard InstagramPreflight.isInstagramPreset(effectiveBaseID) else {
                return InstagramPreflight.BatchInput(
                    url: url,
                    isVideo: isVideo,
                    presetID: presetID,
                    presetTitle: presetTitle,
                    compatible: true,
                    notices: []
                )
            }
            let decision = resolvedGrade(for: url)
            let def = ExportPresetCatalog.definition(for: effectiveBaseID)
            let width = def?.dimensions.width ?? 1080
            let height = def?.dimensions.height ?? 1350
            let duration: Double? = (url == selection && isVideo && sourceDuration > 0) ? sourceDuration : nil
            let metadataBytes = (!isVideo && batchPhotoIncludeMetadata)
                ? InstagramPreflight.retainedStillMetadataBytes(at: url)
                : 0
            let estStillBytes: Int64? = isVideo ? nil : InstagramPreflight.estimateStillBytes(
                width: width,
                height: height,
                jpegQuality: 0.85,
                metadataBytes: metadataBytes
            )
            let targetBytes: Int64? = (!isVideo && autoFit8MB) ? InstagramPreflight.stillAutoFitTargetBytes : nil
            let batchAspect = batchExportMode == .carousel
                ? batchCarouselOptions.aspect
                : resolvedExportAspect(for: effectiveBaseID, isVideo: isVideo, userPreset: savedUserPreset).rawValue
            let batchFill: ProductionExport.FillMode? = if batchExportMode == .carousel {
                batchCarouselOptions.fill
            } else if batchAspect == ExportAspect.keep.rawValue {
                exportFill
            } else {
                nil
            }
            let notices = InstagramPreflight.evaluate(
                preset: effectiveBaseID,
                isVideo: isVideo,
                width: width,
                height: height,
                crop: CGRect(x: 0, y: 0, width: width, height: height),
                aspect: batchAspect,
                fill: batchFill,
                duration: duration,
                dynamicRange: .sdr,
                sourceIsHDR: false,
                hasAudio: isVideo,
                loudnessNormalized: decision.audio.normalizeLoudness,
                audioSilenced: decision.audio.silencesTrack,
                estimatedStillBytes: estStillBytes,
                targetBytes: targetBytes
            )
            return InstagramPreflight.BatchInput(
                url: url,
                isVideo: isVideo,
                presetID: presetID,
                presetTitle: presetTitle,
                compatible: true,
                notices: notices
            )
        }
        return InstagramPreflight.aggregateBatch(inputs)
    }

    var effectiveBatchPhotoPresetID: String {
        if batchPhotoPresetID.hasPrefix(UserExportPreset.idPrefix) {
            if userExportPresets.contains(where: { $0.id == batchPhotoPresetID && $0.mediaKind == .photo }) {
                return batchPhotoPresetID
            }
            return ExportTarget.web2048.rawValue
        }
        if ExportPresetCatalog.supports(presetID: batchPhotoPresetID, isVideo: false) {
            return batchPhotoPresetID
        }
        return ExportTarget.web2048.rawValue
    }

    var effectiveBatchVideoPresetID: String {
        if batchVideoPresetID.hasPrefix(UserExportPreset.idPrefix) {
            if userExportPresets.contains(where: { $0.id == batchVideoPresetID && $0.mediaKind == .video }) {
                return batchVideoPresetID
            }
            return ExportTarget.youtubeHD.rawValue
        }
        if ExportPresetCatalog.supports(presetID: batchVideoPresetID, isVideo: true) {
            return batchVideoPresetID
        }
        return ExportTarget.youtubeHD.rawValue
    }

    func batchMixedSummary(for targets: [URL]) -> (
        photoCount: Int,
        videoCount: Int,
        photoPresetTitle: String,
        videoPresetTitle: String
    ) {
        let photoCount = targets.filter(GradeEngine.isStill).count
        let videoCount = targets.filter(GradeEngine.isVideo).count
        return (
            photoCount: photoCount,
            videoCount: videoCount,
            photoPresetTitle: exportPresetTitle(for: effectiveBatchPhotoPresetID),
            videoPresetTitle: exportPresetTitle(for: effectiveBatchVideoPresetID)
        )
    }

    @discardableResult
    func exportBatchFilesMixed(sources: [URL]) -> Bool {
        finishPendingRetouchCommits()
        guard !sources.isEmpty else {
            status = "Select files to export."
            return false
        }

        let photoPresetID = effectiveBatchPhotoPresetID
        let videoPresetID = effectiveBatchVideoPresetID
        var pending: [AppExportJob] = []
        var skipped: [String] = []
        var names = ExportNames(reserving: reservedExportDestinations)
        var preparedFolders: Set<URL> = []

        for source in sources {
            do {
                let isVideo = GradeEngine.isVideo(source)
                let presetID = isVideo ? videoPresetID : photoPresetID
                let userPreset = presetID.hasPrefix(UserExportPreset.idPrefix)
                    ? userExportPresets.first(where: { $0.id == presetID })
                    : nil
                let target = userPreset.flatMap { ExportTarget(rawValue: $0.basePreset) }
                    ?? ExportTarget(rawValue: presetID)
                    ?? (isVideo ? .customVideo : .customPhoto)
                let aspect = resolvedExportAspect(for: presetID, isVideo: isVideo, userPreset: userPreset)
                let directory = defaultExportDirectory(for: source, batch: true)

                var settings: [String: String]
                let includeLocation: Bool
                if isVideo {
                    if presetID == ExportTarget.customVideo.rawValue || presetID == ExportTarget.custom.rawValue {
                        settings = batchCustomExport.settings(video: true)
                    } else {
                        settings = [:]
                    }
                    if presetID != ExportTarget.posterFrame.rawValue {
                        for (key, value) in batchFrameProcessing.exportSettingsDictionary(includeTargetFps: false) where settings[key] == nil {
                            settings[key] = value
                        }
                        settings["autoTrackMasks"] = exportAutoTrackMasks ? "true" : "false"
                    }
                    // The setting never adds location to a project that leaves it out. Projects saved before
                    // location became opt-in kept it in videos only for these presets.
                    includeLocation = ExportSetMember.defaultLocation(
                        forPreset: presetID, following: exportLocation ? .current() : .omit)
                        || (exportLocation && ExportPresetCatalog.includedLocationBeforeOptIn.contains(presetID))
                } else {
                    if presetID == ExportTarget.customPhoto.rawValue || presetID == ExportTarget.custom.rawValue {
                        settings = batchCustomExport.settings(video: false)
                    } else {
                        settings = [:]
                        if let dpi = batchPhotoDPI {
                            settings["dpi"] = String(dpi)
                        }
                        if BatchApplySessionStore.shared.batchStillAutoFit8MB
                            && InstagramPreflight.isInstagramPreset(presetID) {
                            settings["targetBytes"] = String(InstagramPreflight.stillAutoFitTargetBytes)
                        }
                    }
                    includeLocation = exportLocation
                    if !batchPhotoIncludeMetadata {
                        settings["includeMetadata"] = "false"
                    } else if userPreset != nil {
                        settings["includeMetadata"] = "true"
                    }
                    if !exportLocation {
                        settings["stripGPS"] = "true"
                    } else if userPreset != nil {
                        settings["stripGPS"] = "false"
                    }
                }
                if userPreset == nil, aspect == .keep {
                    if exportFill != .color {
                        settings["fill"] = exportFill.rawValue
                        if exportFill == .matte {
                            settings["matteWidth"] = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), exportMatteWidth)
                            settings["matteColor"] = exportMatteColor
                        }
                    } else if exportFillColor != "000000" {
                        settings["fillColor"] = exportFillColor
                    }
                }

                let formats = try ProductionExport.outputExtensions(source: source, preset: presetID, settings: settings)
                guard !formats.isEmpty else {
                    skipped.append("\(source.lastPathComponent) is incompatible with \(exportPresetTitle(for: presetID)).")
                    continue
                }
                if !preparedFolders.contains(directory) {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    preparedFolders.insert(directory)
                }
                var decision = resolvedGrade(for: source)
                if source != selection || loadedAutoKey != autoKey { decision.autoAdjustment = nil }
                if decision.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
                    decision.textTokenContext = textTokenContext(for: source)
                }
                let slug = ProductionExport.presetFilenameSlug(presetID)
                for ext in formats {
                    let stem = source.deletingPathExtension().lastPathComponent + "__" + slug
                    let destination = names.allocate(directory.appending(path: "\(stem).\(ext)"))
                    let batchConform = isVideo ? batchConformHighFPS.frameRate : nil
                    pending.append(AppExportJob(
                        source: source,
                        destination: destination,
                        grade: decision,
                        preset: target,
                        aspect: aspect,
                        location: includeLocation,
                        settings: settings,
                        conformHighFPS: batchConform,
                        userPresetID: userPreset?.id,
                        userPresetTitle: userPreset?.name
                    ))
                }
            } catch {
                skipped.append("\(source.lastPathComponent) · \(FailureText.plainReason(for: error))")
            }
        }

        guard !pending.isEmpty else {
            status = skipped.first ?? "Select files to export."
            return false
        }
        queueExportRun(pending, name: exportRunName(pending))
        if let first = skipped.first {
            status = "Queued \(pending.count) exports. Skipped \(skipped.count). \(first)"
        } else {
            let summary = batchMixedSummary(for: sources)
            if summary.photoCount > 0 && summary.videoCount > 0 {
                let photoWord = summary.photoCount == 1 ? "photo" : "photos"
                let videoWord = summary.videoCount == 1 ? "video" : "videos"
                status = "Queued \(pending.count) exports (\(summary.photoCount) \(photoWord) → \(summary.photoPresetTitle), \(summary.videoCount) \(videoWord) → \(summary.videoPresetTitle))."
            } else {
                status = "Queued \(pending.count) \(pending.count == 1 ? "export" : "exports")."
            }
        }
        return true
    }
}

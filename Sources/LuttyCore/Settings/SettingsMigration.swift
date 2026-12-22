import Foundation

/// Result of running one-time migration from legacy `UserDefaults` into `SettingsStore`.
public struct SettingsMigrationReport: Equatable, Sendable {
    public let didMigrate: Bool
    public let migratedKeys: [String]

    public init(didMigrate: Bool, migratedKeys: [String]) {
        self.didMigrate = didMigrate
        self.migratedKeys = migratedKeys
    }
}

/// One-time, non-destructive migration from `LuttyPreferences.v1` and standalone `UserDefaults` keys
/// into `SettingsStore`, plus reverse mirroring so legacy observers stay live.
public enum SettingsMigration {
    public static let preferencesV1Key = "LuttyPreferences.v1"

    /// Standalone / legacy `UserDefaults` keys from Plan 96 lines 143-160 that are intentionally NOT
    /// scalar registry settings (migration flags, non-scalar blobs, ephemeral UI/ranking state, or
    /// one-time disclosure migrations). Recorded here so schema tests account for every legacy key.
    public static let nonSettingLegacyKeys: Set<String> = [
        "LuttyEnhanceFramingOptIn",
        "LuttyGenerationModelShelves.v1",
        "LuttyStyleLayerSettingsExpanded",
        "LuttyCommandPaletteUsage",
        "lutty.workflow.v1",
        "LuttyPreviewGallery",
        // 12 legacy per-section disclosure keys (folded into LuttyPreferences.v1 in plan 57)
        "LuttyStylesShowLayers",
        "LuttyStylesShowPresets",
        "LuttyStylesShowControls",
        "LuttyStylesShowAdjustments",
        "LuttyPictureShowPresets",
        "LuttyPictureShowGeometry",
        "LuttyPictureShowPerspective",
        "LuttyPictureShowAdjustments",
        "LuttyTextShowPresets",
        "LuttyTextShowAdjustments",
        "LuttyExportShowPresets",
        "LuttyExportShowSettings",
    ]

    private struct LegacyTooltips: Decodable {
        var visibility: String?
        var delay: Double?
        var duration: Double?
    }

    private struct LegacyPreferencesV1: Decodable {
        var tooltips: LegacyTooltips?
        var appearance: String?
        var showArt: Bool?
        var stylePreviewDelay: Double?
        var tooltipTimingVersion: Int?
        var ffmpegPath: String?
        var ffprobePath: String?
        var developerMode: Bool?
        var layout: LayoutPreferences?
        var lookUpPlaceNames: Bool?
        var photosDestinationAlbum: String?
        var copyCaptionAfterExport: Bool?
    }

    /// Maps legacy `CropGuideOverlay` display names (or clean slugs) to canonical `editing.crop.guide` slugs.
    public static func cropGuideSlug(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "thirds", "rule of thirds": return "thirds"
        case "golden", "golden ratio": return "golden"
        case "grid", "grid (4×4)", "grid (4x4)": return "grid"
        case "diagonal", "diagonals": return "diagonal"
        case "crosshair", "crosshairs": return "crosshair"
        case "safearea", "safe area": return "safeArea"
        case "off": return "off"
        default: return nil
        }
    }

    /// Maps a canonical `editing.crop.guide` slug back to the legacy `CropGuideOverlay` display string.
    public static func legacyCropGuideDisplay(for slug: String) -> String {
        switch slug {
        case "thirds": "Rule of Thirds"
        case "golden": "Golden Ratio"
        case "grid": "Grid (4×4)"
        case "diagonal": "Diagonals"
        case "crosshair": "Crosshairs"
        case "safeArea": "Safe Area"
        case "off": "Off"
        default: "Rule of Thirds"
        }
    }

    /// Runs one-time, non-destructive migration from `defaults` into `store`.
    /// Legacy keys in `defaults` are never deleted so older builds remain safe and future resets
    /// never re-import old values.
    @discardableResult
    public static func migrateIfNeeded(from defaults: UserDefaults, into store: SettingsStore) throws -> SettingsMigrationReport {
        if store.hasMigratedLegacyDefaults {
            return SettingsMigrationReport(didMigrate: false, migratedKeys: [])
        }

        var candidateOverrides: [String: SettingValue] = [:]

        // 1. Migrate LuttyPreferences.v1 scalar & layout fields
        let storedV1: LegacyPreferencesV1? = defaults.data(forKey: preferencesV1Key)
            .flatMap { try? JSONDecoder().decode(LegacyPreferencesV1.self, from: $0) }

        if let stored = storedV1 {
            if let appearance = stored.appearance {
                candidateOverrides["appearance.theme"] = .string(appearance)
            }
            if let showArt = stored.showArt {
                candidateOverrides["appearance.showArt"] = .bool(showArt)
            }
            if let tooltips = stored.tooltips {
                if let visibility = tooltips.visibility {
                    candidateOverrides["appearance.tooltips.visibility"] = .string(visibility)
                }
                if let delay = tooltips.delay, delay.isFinite {
                    candidateOverrides["appearance.tooltips.delay"] = .double(min(2, max(0, delay)))
                }
                if var duration = tooltips.duration, duration.isFinite {
                    if stored.tooltipTimingVersion == nil && duration == 0.5 {
                        duration = 3.0
                    }
                    candidateOverrides["appearance.tooltips.duration"] = .double(min(5, max(0.5, duration)))
                }
            }
            if let delay = stored.stylePreviewDelay, delay.isFinite {
                candidateOverrides["editing.stylePreviewDelay"] = .double(min(2, max(0, delay)))
            }
            if let lookUpPlaceNames = stored.lookUpPlaceNames {
                candidateOverrides["media.placeNames.enabled"] = .bool(lookUpPlaceNames)
            }
            if let ffmpeg = stored.ffmpegPath {
                candidateOverrides["tools.ffmpegPath"] = .string(ffmpeg)
            }
            if let ffprobe = stored.ffprobePath {
                candidateOverrides["tools.ffprobePath"] = .string(ffprobe)
            }
            if let developerMode = stored.developerMode {
                candidateOverrides["tools.developerMode"] = .bool(developerMode)
            }
            if let album = stored.photosDestinationAlbum {
                let trimmed = album.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    candidateOverrides["export.photosAlbum"] = .string(trimmed)
                }
            }
            if let copyCaption = stored.copyCaptionAfterExport {
                candidateOverrides["export.copyCaptionAfterExport"] = .bool(copyCaption)
            }
        }

        // Layout: from LuttyPreferences.v1.layout, or legacy LuttyPreviewGallery fallback when layout == nil.
        let resolvedLayout: LayoutPreferences?
        if let storedLayout = storedV1?.layout {
            resolvedLayout = storedLayout.normalized()
        } else if let legacyGalleryRaw = defaults.string(forKey: "LuttyPreviewGallery"),
                  let gallery = PreviewGallery(rawValue: legacyGalleryRaw) {
            resolvedLayout = LayoutPreferences(gallery: gallery).normalized()
        } else {
            resolvedLayout = nil
        }

        if let layout = resolvedLayout {
            candidateOverrides["appearance.layout.selector"] = .string(layout.selector.rawValue)
            candidateOverrides["appearance.layout.fullStripForVideo"] = .bool(layout.fullStripForVideo)
            candidateOverrides["appearance.layout.gridFraction"] = .double(layout.gridFraction)
            candidateOverrides["appearance.layout.showLanes"] = .bool(layout.lanes)
            candidateOverrides["appearance.layout.showInspector"] = .bool(layout.inspector)
            candidateOverrides["appearance.layout.side"] = .string(layout.side.rawValue)
            candidateOverrides["appearance.layout.previewArrangement"] = .string(layout.arrangement.rawValue)
            candidateOverrides["appearance.layout.multiPerPage"] = .int(layout.multiPerPage)
            candidateOverrides["appearance.layout.multiStyle"] = .string(layout.multiStyle.rawValue)
            candidateOverrides["appearance.layout.profileGridAspect"] = .string(layout.profileGridAspect.rawValue)
            let infoPlacement = layout.placement(for: .info)
            candidateOverrides["appearance.layout.infoOverlayAnchor"] = .string(infoPlacement.anchor.rawValue)
            candidateOverrides["appearance.layout.infoOverlayHidden"] = .bool(infoPlacement.hidden)
        }

        // 2. Migrate bridged standalone UserDefaults keys
        let framingOptIn = defaults.bool(forKey: "LuttyEnhanceFramingOptIn")
        let allowedStill = EnhanceStep.offered(forVideo: false).map(\.rawValue)
        let allowedVideo = EnhanceStep.offered(forVideo: true).map(\.rawValue)
        if let rawStill = defaults.string(forKey: "LuttyEnhanceStepsStill") {
            let steps = parseLegacyEnhanceSteps(rawStill, allowed: allowedStill, stripFrame: !framingOptIn)
            candidateOverrides["editing.enhance.stillSteps"] = .stringList(steps)
        }
        if let rawVideo = defaults.string(forKey: "LuttyEnhanceStepsVideo") {
            let steps = parseLegacyEnhanceSteps(rawVideo, allowed: allowedVideo, stripFrame: !framingOptIn)
            candidateOverrides["editing.enhance.videoSteps"] = .stringList(steps)
        }
        if let rawCredential = defaults.string(forKey: "LuttyOpenRouterCredentialSource") {
            candidateOverrides["ai.openRouter.credentialSource"] = .string(rawCredential)
        }
        if let rawMode = defaults.string(forKey: "LuttyGenerationMode") {
            let normalized = rawMode.lowercased() == "svg" ? "image" : rawMode.lowercased()
            candidateOverrides["ai.generation.defaultMode"] = .string(normalized)
        }
        if let rawMethod = defaults.string(forKey: "LuttyStyleAutoMethod") {
            candidateOverrides["editing.styleAuto.method"] = .string(rawMethod)
        }
        if let rawGuide = defaults.string(forKey: "LuttyCropGuide"),
           let slug = cropGuideSlug(from: rawGuide) {
            candidateOverrides["editing.crop.guide"] = .string(slug)
        }
        if let ripple = defaults.object(forKey: "rippleDelete") as? Bool {
            candidateOverrides["editing.timeline.rippleDelete"] = .bool(ripple)
        }
        if let rawSurface = defaults.string(forKey: "LuttyViewerSurface") {
            candidateOverrides["appearance.viewer.surface"] = .string(rawSurface.lowercased())
        }
        if let rawViewing = defaults.string(forKey: "LuttyViewingTransform") {
            candidateOverrides["appearance.viewer.sdrViewingTransform"] = .string(rawViewing.lowercased())
        }

        let migrated = try store.commitLegacyMigration(overrides: candidateOverrides)
        return SettingsMigrationReport(didMigrate: true, migratedKeys: migrated)
    }

    /// Mirrors a standalone registry value change back to its legacy `UserDefaults` key so any
    /// `UserDefaults.didChangeNotification` or `@AppStorage` observer reacts immediately.
    public static func mirrorToLegacyDefaults(_ value: SettingValue, for key: String, defaults: UserDefaults) {
        guard let descriptor = SettingsRegistry.descriptor(for: key),
              let legacy = descriptor.legacyStorage,
              case .userDefaults(let defaultsKey) = legacy.origin else {
            return
        }
        switch key {
        case "editing.enhance.stillSteps", "editing.enhance.videoSteps":
            if value == descriptor.defaultValue {
                defaults.removeObject(forKey: defaultsKey)
            } else if let list = value.stringListValue {
                defaults.set(list.joined(separator: ","), forKey: defaultsKey)
                if list.contains("level") || list.contains("frame") {
                    defaults.set(true, forKey: "LuttyEnhanceFramingOptIn")
                }
            }
        case "editing.crop.guide":
            if let slug = value.stringValue {
                defaults.set(legacyCropGuideDisplay(for: slug), forKey: defaultsKey)
            }
        case "editing.timeline.rippleDelete":
            if let flag = value.boolValue {
                defaults.set(flag, forKey: defaultsKey)
            }
        default:
            switch value {
            case .bool(let flag): defaults.set(flag, forKey: defaultsKey)
            case .int(let number): defaults.set(number, forKey: defaultsKey)
            case .double(let number): defaults.set(number, forKey: defaultsKey)
            case .string(let text): defaults.set(text, forKey: defaultsKey)
            case .stringList(let list): defaults.set(list.joined(separator: ","), forKey: defaultsKey)
            case .null: defaults.removeObject(forKey: defaultsKey)
            }
        }
    }

    /// Migrates retired inspector section IDs in persisted collapsed/expanded sets (`UX-060`, `UX-061`).
    ///
    /// - `picture.viewer` was retired when Viewer Zoom moved to the transport Preview group and is removed.
    /// - `picture.geometry` was retired when Perspective & Lens was promoted to `picture.perspective`; its saved
    ///   state carries forward to `picture.perspective` only when `picture.perspective` has no explicit choice.
    public static func migrateRetiredSectionIDs(
        collapsed: Set<String>,
        expanded: Set<String>
    ) -> (collapsed: Set<String>, expanded: Set<String>, changed: Bool) {
        var nextCollapsed = collapsed
        var nextExpanded = expanded
        var changed = false

        if nextCollapsed.remove("picture.viewer") != nil { changed = true }
        if nextExpanded.remove("picture.viewer") != nil { changed = true }

        let hadGeometryCollapsed = nextCollapsed.remove("picture.geometry") != nil
        let hadGeometryExpanded = nextExpanded.remove("picture.geometry") != nil
        if hadGeometryCollapsed || hadGeometryExpanded {
            changed = true
            let hasPerspectiveChoice = nextCollapsed.contains("picture.perspective")
                || nextExpanded.contains("picture.perspective")
            if !hasPerspectiveChoice {
                if hadGeometryExpanded {
                    nextExpanded.insert("picture.perspective")
                } else if hadGeometryCollapsed {
                    nextCollapsed.insert("picture.perspective")
                }
            }
        }

        return (nextCollapsed, nextExpanded, changed)
    }

    private static func parseLegacyEnhanceSteps(_ raw: String, allowed: [String], stripFrame: Bool) -> [String] {
        var chosen = Set<String>()
        for piece in raw.split(separator: ",") {
            let token = String(piece).trimmingCharacters(in: .whitespacesAndNewlines)
            if stripFrame && token.lowercased() == "frame" {
                continue
            }
            if let expanded = EnhanceStep.expandToken(token) {
                for step in expanded where allowed.contains(step.rawValue) {
                    chosen.insert(step.rawValue)
                }
            }
        }
        return allowed.filter(chosen.contains)
    }
}

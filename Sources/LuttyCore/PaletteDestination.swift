/// Destinations shared by the app's control links and headless palette navigation.
package enum PaletteDestination: String, CaseIterable, Sendable {
    case exposure, brilliance, contrast, highlights, shadows, blackPoint
    case saturation, vibrance, warmth, tint, definition, noiseReduction, sharpness, vignette
    case sourceAuto, personalAuto, cropPresets, autoFrame, audioGain, normalizeLoudness, mediaSort, mediaGroup
    case generationJobs, workflowSteps, workflowLastRun
    case keyboardSettings, toolSettings, appearanceSettings, modelsSettings, generationSettings

    package var pageName: String {
        switch self {
        case .cropPresets, .autoFrame: "picture"
        case .audioGain, .normalizeLoudness: "audio"
        case .mediaSort, .mediaGroup: "media"
        case .generationJobs: "generation"
        case .workflowSteps, .workflowLastRun: "automation"
        case .keyboardSettings, .toolSettings, .appearanceSettings, .modelsSettings, .generationSettings: "settings"
        default: "looks"
        }
    }

    package var kind: PaletteEntry.Kind { pageName == "settings" ? .setting : .control }
    package var entryID: String { "\(kind.rawValue):\(rawValue)" }

    package var title: String {
        switch self {
        case .exposure: "Exposure / ISO"
        case .brilliance: "Brilliance"
        case .contrast: "Contrast"
        case .highlights: "Highlights"
        case .shadows: "Shadows"
        case .blackPoint: "Black Point"
        case .saturation: "Saturation"
        case .vibrance: "Vibrance"
        case .warmth: "Warmth"
        case .tint: "Tint"
        case .definition: "Definition"
        case .noiseReduction: "Noise Reduction"
        case .sharpness: "Sharpness"
        case .vignette: "Vignette"
        case .sourceAuto: "Source Auto"
        case .personalAuto: "My Auto"
        case .cropPresets: "Crop Presets"
        case .autoFrame: "Auto Frame"
        case .audioGain: "Audio Gain"
        case .normalizeLoudness: "Normalize Loudness"
        case .mediaSort: "Sort Media"
        case .mediaGroup: "Group Media"
        case .generationJobs: "AI Generation Jobs"
        case .workflowSteps: "Workflow Steps"
        case .workflowLastRun: "Workflow Last Run"
        case .keyboardSettings: "Keyboard Shortcuts"
        case .toolSettings: "Editing Settings"
        case .appearanceSettings: "UI Settings"
        case .modelsSettings: "Models Settings"
        case .generationSettings: "AI Settings"
        }
    }

    package func unavailableReason(hasSelection: Bool, isVideo: Bool) -> String? {
        switch self {
        case .mediaSort, .mediaGroup, .generationJobs, .workflowSteps, .workflowLastRun,
             .keyboardSettings, .toolSettings, .appearanceSettings, .modelsSettings, .generationSettings:
            nil
        case .audioGain, .normalizeLoudness:
            hasSelection && isVideo ? nil : "Needs a selected video"
        default:
            hasSelection ? nil : "Needs selected media"
        }
    }

    package func entry(hasSelection: Bool, isVideo: Bool) -> PaletteEntry {
        let synonyms: [String]
        switch self {
        case .warmth, .tint: synonyms = ["white balance", "colour temperature"]
        case .exposure: synonyms = ["brightness", "stops"]
        case .personalAuto: synonyms = ["personal auto", "make this my auto"]
        case .audioGain: synonyms = ["volume", "level"]
        case .normalizeLoudness: synonyms = ["volume", "lufs"]
        case .autoFrame: synonyms = ["level", "straighten"]
        case .keyboardSettings: synonyms = ["shortcuts", "keys"]
        case .toolSettings: synonyms = ["ffmpeg", "ffprobe", "tools", "my auto", "style preview", "enhance",
                                        "place names", "locations"]
        case .appearanceSettings: synonyms = ["appearance", "theme", "tooltips", "layout", "developer mode"]
        case .modelsSettings: synonyms = ["models", "on-device models", "downloads", "core ml", "licences"]
        case .generationSettings: synonyms = ["ai generation", "openrouter"]
        case .mediaSort: synonyms = ["capture date", "order", "duration"]
        case .mediaGroup: synonyms = ["camera", "day", "event", "place", "location"]
        case .generationJobs: synonyms = ["ai", "jobs", "outputs", "generated"]
        case .workflowSteps: synonyms = ["workflows", "steps", "draft"]
        case .workflowLastRun: synonyms = ["workflows", "last run", "results", "report"]
        default: synonyms = []
        }
        let pageKeyword = pageName == "looks" ? "styles" : pageName
        return PaletteEntry(id: entryID, kind: kind, title: title, keywords: [pageKeyword] + synonyms,
                            suggestedAction: kind == .setting ? "Open Settings" : "Open Control",
                            disabledReason: unavailableReason(hasSelection: hasSelection, isVideo: isVideo))
    }
}

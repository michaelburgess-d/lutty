/// Destinations shared by the app's control links and headless palette navigation.
package enum PaletteDestination: String, CaseIterable, Sendable {
    // Styles › Adjustments
    case exposure, brilliance, contrast, highlights, shadows, blackPoint
    case saturation, vibrance, warmth, tint, definition, noiseReduction, sharpness, vignette
    // Styles › Layers, RGB, Match, Source
    case styleLayers, tonalRGB, shotMatch, sourceAuto, personalAuto
    // Picture
    case cropPresets, autoFrame, stabilisation, retouch, cropScale, straighten, perspective, lensCorrection, viewerZoom, safeZoneGuide
    // Audio
    case audioEqualizer, audioGain, normalizeLoudness, audioDenoise, voiceIsolation, audioMatch
    // Text
    case textPresets, textLayers
    // Media
    case folderEnhance, folderAnalyze, mediaFilter, mediaSort, mediaGroup, mediaMoments
    // Export
    case exportPresets, exportSets, exportSettings, exportQueue
    // Record, Composite & Stream
    case compositeRegions, recordStream
    // Batch
    case batchApply, batchExport
    // AI Generation & Workflows
    case generationJobs, workflowSteps, workflowGraph, workflowLastRun
    // Settings
    case keyboardSettings, toolSettings, appearanceSettings, modelsSettings, generationSettings, privacySettings

    package var pageName: String {
        switch self {
        case .exposure, .brilliance, .contrast, .highlights, .shadows, .blackPoint,
             .saturation, .vibrance, .warmth, .tint, .definition, .noiseReduction, .sharpness, .vignette,
             .styleLayers, .tonalRGB, .shotMatch, .sourceAuto, .personalAuto:
            "looks"
        case .retouch:
            "touchup"
        case .cropPresets, .autoFrame, .stabilisation, .cropScale, .straighten, .perspective, .lensCorrection, .viewerZoom, .safeZoneGuide:
            "picture"
        case .audioEqualizer, .audioGain, .normalizeLoudness, .audioDenoise, .voiceIsolation, .audioMatch:
            "audio"
        case .textPresets, .textLayers:
            "text"
        case .folderEnhance, .folderAnalyze, .mediaFilter, .mediaSort, .mediaGroup, .mediaMoments:
            "media"
        case .exportPresets, .exportSets, .exportSettings, .exportQueue:
            "export"
        case .compositeRegions:
            "unify"
        case .recordStream:
            "record"
        case .batchApply, .batchExport:
            "batch"
        case .generationJobs:
            "generation"
        case .workflowSteps, .workflowGraph, .workflowLastRun:
            "automation"
        case .keyboardSettings, .toolSettings, .appearanceSettings, .modelsSettings, .generationSettings, .privacySettings:
            "settings"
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
        case .styleLayers: "Local Masks"
        case .tonalRGB: "Tonal RGB"
        case .shotMatch: "Shot Match"
        case .sourceAuto: "Normalise Source"
        case .personalAuto: "Remember My Tweaks"
        case .cropPresets: "Crop Presets"
        case .autoFrame: "Auto Frame"
        case .stabilisation: "Video Stabilisation"
        case .retouch: "Retouch Brushes"
        case .cropScale: "Crop Scale"
        case .straighten: "Straighten"
        case .perspective: "Perspective"
        case .lensCorrection: "Lens Correction"
        case .viewerZoom: "Viewer Zoom"
        case .safeZoneGuide: "Safe-Zone Guide"
        case .audioEqualizer: "Audio Equaliser"
        case .audioGain: "Audio Gain"
        case .normalizeLoudness: "Normalise Loudness"
        case .audioDenoise: "Audio Denoise"
        case .voiceIsolation: "Voice Isolation"
        case .audioMatch: "Match Audio"
        case .textPresets: "Text Presets"
        case .textLayers: "Text Layers"
        case .folderEnhance: "Enhance on Open"
        case .folderAnalyze: "Analyse on Open"
        case .mediaFilter: "Media Filters"
        case .mediaSort: "Sort Media"
        case .mediaGroup: "Group Media"
        case .mediaMoments: "Moments"
        case .exportPresets: "Export Presets"
        case .exportSets: "Export Sets"
        case .exportSettings: "Size, Format & Framing"
        case .exportQueue: "Export Queue"
        case .compositeRegions: "Composite Regions"
        case .recordStream: "Stream"
        case .batchApply: "Batch Apply"
        case .batchExport: "Batch Export"
        case .generationJobs: "Cloud AI Outputs"
        case .workflowSteps: "Workflow Steps"
        case .workflowGraph: "Workflow Graph"
        case .workflowLastRun: "Workflow Last Run"
        case .keyboardSettings: "Shortcuts"
        case .toolSettings: "Editing Settings"
        case .appearanceSettings: "Interface Settings"
        case .modelsSettings: "On-Device Models Settings"
        case .generationSettings: "Cloud AI Settings"
        case .privacySettings: "Privacy Settings"
        }
    }

    package func unavailableReason(hasSelection: Bool, isVideo: Bool, hasFolder: Bool = true) -> String? {
        switch self {
        case .folderEnhance, .folderAnalyze:
            hasFolder ? nil : "Open a folder first"
        case .mediaFilter, .mediaSort, .mediaGroup, .mediaMoments, .safeZoneGuide,
             .exportPresets, .exportSets, .exportSettings, .exportQueue,
             .compositeRegions, .recordStream,
             .batchApply, .batchExport,
             .generationJobs, .workflowSteps, .workflowGraph, .workflowLastRun,
             .keyboardSettings, .toolSettings, .appearanceSettings, .modelsSettings, .generationSettings, .privacySettings:
            nil
        case .stabilisation, .audioEqualizer, .audioGain, .normalizeLoudness, .audioDenoise, .voiceIsolation, .audioMatch:
            hasSelection && isVideo ? nil : "Needs a selected video"
        case .exposure, .brilliance, .contrast, .highlights, .shadows, .blackPoint,
             .saturation, .vibrance, .warmth, .tint, .definition, .noiseReduction, .sharpness, .vignette,
             .styleLayers, .tonalRGB, .shotMatch, .sourceAuto, .personalAuto,
             .cropPresets, .autoFrame, .retouch, .cropScale, .straighten, .perspective, .lensCorrection, .viewerZoom,
             .textPresets, .textLayers:
            hasSelection ? nil : "Needs selected media"
        }
    }

    package var synonyms: [String] {
        switch self {
        case .exposure: ["brightness", "stops", "iso", "adjustments", "style controls", "auto adjust", "auto style"]
        case .brilliance: ["midtones", "dynamic range", "lift"]
        case .contrast: ["punch", "tone separation", "dynamic contrast"]
        case .highlights: ["bright areas", "specular", "whites"]
        case .shadows: ["dark areas", "fill light", "shadow lift"]
        case .blackPoint: ["blacks", "black floor", "fade"]
        case .saturation: ["color intensity", "chroma", "vivid"]
        case .vibrance: ["muted colors", "skin safe saturation", "natural color"]
        case .warmth: ["white balance", "colour temperature", "amber blue"]
        case .tint: ["white balance", "green magenta", "color cast"]
        case .definition: ["clarity", "local contrast", "midtone pop"]
        case .noiseReduction: ["denoise picture", "grain smoothing", "chroma noise"]
        case .sharpness: ["sharpen", "edge detail", "crispness"]
        case .vignette: ["edge darken", "corner falloff", "lens shading"]
        case .styleLayers: ["style layers", "layer stack", "mask", "brush layer"]
        case .tonalRGB: ["color balance", "shadows midtones highlights", "rgb channels", "adjustments"]
        case .shotMatch: ["match color", "reference frame", "color match"]
        case .sourceAuto: ["source auto", "normalize source", "auto normalize", "input auto", "auto white balance", "input profile"]
        case .personalAuto: ["my auto", "remembered tweaks", "personal auto", "make this my auto", "auto bias"]
        case .cropPresets: ["aspect ratio", "framing ratios", "square vertical"]
        case .autoFrame: ["level", "reframe", "smart crop"]
        case .stabilisation: ["stabilise", "stabilize", "camera shake", "tripod", "rolling shutter"]
        case .retouch: ["heal brush", "clone stamp", "dodge burn", "spot removal", "find dust", "picture"]
        case .cropScale: ["scale", "zoom crop", "resize frame"]
        case .straighten: ["horizon", "level tilt", "angle"]
        case .perspective: ["keystone", "vertical tilt", "horizontal skew"]
        case .lensCorrection: ["distortion", "anamorphic", "chromatic aberration"]
        case .viewerZoom: ["magnify", "preview zoom", "fit preview"]
        case .safeZoneGuide: ["instagram", "reel overlay", "story guide"]
        case .audioEqualizer: ["audio equalizer", "equalizer", "eq", "frequency bands", "audio tone"]
        case .audioGain: ["volume", "audio level", "decibels"]
        case .normalizeLoudness: ["normalize loudness", "volume", "lufs", "loudness target"]
        case .audioDenoise: ["noise reduction", "background noise", "audio cleanup"]
        case .voiceIsolation: ["dialogue", "speech", "reduce voice"]
        case .audioMatch: ["loudness match", "reference audio", "match tone"]
        case .textPresets: ["text presets", "titles", "captions", "watermarks"]
        case .textLayers: ["overlays", "text list", "tokens"]
        case .folderEnhance: ["auto enhance", "folder enhance", "open folder", "folder settings", "folder automation"]
        case .folderAnalyze: ["analyze on open", "background analysis", "watch folder", "folder settings", "folder automation"]
        case .mediaFilter: ["orientation", "length", "has audio", "hdr"]
        case .mediaSort: ["capture date", "order", "duration"]
        case .mediaGroup: ["camera", "day", "event", "place"]
        case .mediaMoments: ["find moments", "highlights", "clips", "interest"]
        case .exportPresets: ["photo", "video", "print", "300 dpi", "heif", "tiff", "png", "instagram", "youtube", "whatsapp", "prores"]
        case .exportSets: ["multi preset", "export bundle", "poster frame"]
        case .exportSettings: ["output settings", "framing", "fill", "destination", "target size", "dpi", "exif", "gps"]
        case .exportQueue: ["active exports", "export progress", "jobs", "activity"]
        case .compositeRegions: ["regions", "single recording", "zoom", "teams", "meet", "hide participants", "hide others", "presenter", "clean-up presets", "quick layouts"]
        case .recordStream: ["stream", "virtual display", "on air", "zoom", "teams", "meet", "slack", "video call", "present", "broadcast", "output display"]
        case .batchApply: ["apply edits", "batch enhance", "apply recipe"]
        case .batchExport: ["export selection", "carousel export", "batch preset"]
        case .generationJobs: ["ai", "cloud ai", "jobs", "activity", "outputs", "generated", "ai generation jobs", "cloud edit", "clean up"]
        case .workflowSteps: ["workflows", "steps", "draft"]
        case .workflowGraph: ["node editor", "workflow canvas", "branching", "if else", "flowchart"]
        case .workflowLastRun: ["workflows", "last run", "results", "report"]
        case .keyboardSettings: ["keyboard shortcuts", "shortcuts", "keys", "keybindings"]
        case .toolSettings: ["edit", "ffmpeg", "ffprobe", "tools", "my auto", "remembered tweaks", "style preview", "enhance", "brush", "brush defaults"]
        case .appearanceSettings: ["ui settings", "ui", "interface", "appearance", "theme", "tooltips", "layout", "workspace layout", "developer mode"]
        case .modelsSettings: ["models settings", "models", "on-device models", "plugins", "downloads", "core ml", "licences"]
        case .generationSettings: ["ai settings", "ai generation", "cloud ai", "cloud edit", "clean up", "openrouter", "api key", "budget", "spend"]
        case .privacySettings: ["privacy", "network", "permissions", "camera", "microphone", "screen recording", "photos", "tcc", "place names", "locations", "cloud ai"]
        }
    }

    package func entry(hasSelection: Bool, isVideo: Bool, hasFolder: Bool = true) -> PaletteEntry {
        let pageKeyword = pageName == "looks" ? "styles" : pageName
        return PaletteEntry(id: entryID, kind: kind, title: title, keywords: [pageKeyword] + synonyms,
                            suggestedAction: kind == .setting ? "Open Settings" : "Open Control",
                            disabledReason: unavailableReason(hasSelection: hasSelection, isVideo: isVideo, hasFolder: hasFolder))
    }

    /// Maps an NLE timeline inspector section ID (and optional explicit badge destination)
    /// to an existing `PaletteDestination` without adding new destination cases.
    package static func forInspectorSection(_ sectionID: String, badgeDestination: String? = nil) -> PaletteDestination? {
        if let badgeDestination, let explicit = PaletteDestination(rawValue: badgeDestination) {
            return explicit
        }
        switch sectionID {
        case "styles.layers": return .styleLayers
        case "styles.controls": return .exposure
        case "styles.source": return .sourceAuto
        case "picture.crop": return .cropPresets
        case "picture.geometry": return .straighten
        case "picture.viewer": return .viewerZoom
        case "picture.stabilisation": return .stabilisation
        case "audio.equalizer": return .audioEqualizer
        case "audio.level": return .audioGain
        case "audio.cleanup": return .voiceIsolation
        case "audio.match": return .audioMatch
        case "text.layers": return .textLayers
        case "text.presets": return .textPresets
        case "media.moments": return .mediaMoments
        default: return nil
        }
    }
}

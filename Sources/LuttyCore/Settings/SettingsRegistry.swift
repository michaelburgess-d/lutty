import Foundation

/// Single canonical catalog of user settings shared by the app, CLI, command palette, and documentation (Plan 96).
public enum SettingsRegistry {
    public static let all: [SettingDescriptor] = [
        // MARK: - General
        SettingDescriptor(
            key: "general.recentFolders.limit",
            section: .general,
            order: 10,
            title: "Recent folders limit",
            summary: "Maximum number of recently opened folders kept in the Recent Folders list.",
            searchTerms: ["recent", "folders", "history", "limit", "privacy"],
            kind: .int(min: 0, max: 50, allowed: nil, unit: nil),
            defaultValue: .int(10)
        ),

        // MARK: - Media
        SettingDescriptor(
            key: "media.placeNames.enabled",
            section: .media,
            order: 10,
            title: "Look up place names",
            summary: "Sends rounded media coordinates to Apple to name places in headers, groups, and search.",
            searchTerms: ["place", "places", "location", "gps", "geocode", "network", "privacy"],
            kind: .bool,
            defaultValue: .bool(false),
            flags: [.usesNetwork],
            legacyStorage: .preferencesV1("lookUpPlaceNames")
        ),

        // MARK: - Editing
        SettingDescriptor(
            key: "editing.enhance.stillSteps",
            section: .editing,
            order: 10,
            title: "Enhance steps for photos",
            summary: "Automatic corrections that one-press Enhance runs on still images.",
            searchTerms: ["enhance", "photos", "stills", "auto", "colour", "color", "frame"],
            kind: .stringList(allowedValues: ["colour", "frame"], maxItems: 2),
            defaultValue: .stringList(["colour"]),
            legacyStorage: .userDefaults("LuttyEnhanceStepsStill")
        ),
        SettingDescriptor(
            key: "editing.enhance.videoSteps",
            section: .editing,
            order: 20,
            title: "Enhance steps for video",
            summary: "Automatic corrections that one-press Enhance runs on video clips.",
            searchTerms: ["enhance", "video", "clips", "auto", "colour", "color", "frame", "audio"],
            kind: .stringList(allowedValues: ["colour", "frame", "audio"], maxItems: 3),
            defaultValue: .stringList(["colour", "audio"]),
            legacyStorage: .userDefaults("LuttyEnhanceStepsVideo")
        ),
        SettingDescriptor(
            key: "editing.stylePreviewDelay",
            section: .editing,
            order: 30,
            title: "Style preview delay",
            summary: "Wait time before hovering over a style tile previews it on the canvas.",
            searchTerms: ["style", "look", "lut", "hover", "preview", "delay"],
            kind: .double(min: 0, max: 2, step: 0.1, unit: "s"),
            defaultValue: .double(0.5),
            legacyStorage: .preferencesV1("stylePreviewDelay")
        ),
        SettingDescriptor(
            key: "editing.brush.defaultSize",
            section: .editing,
            order: 32,
            title: "Default brush size",
            summary: "Sets the diameter new mask brushes start with, as a fraction of the picture's shorter side.",
            searchTerms: ["brush", "default", "mask", "paint", "adjustment brush", "style layer", "size", "diameter", "radius"],
            kind: .double(min: 0.005, max: 0.2, step: 0.005, unit: nil),
            defaultValue: .double(0.05)
        ),
        SettingDescriptor(
            key: "editing.brush.defaultHardness",
            section: .editing,
            order: 34,
            title: "Default brush hardness",
            summary: "Sets how much of a new mask brush is solid before its edge softens.",
            searchTerms: ["brush", "default", "mask", "paint", "adjustment brush", "style layer", "hardness", "hard", "soft", "edge"],
            kind: .double(min: 0, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(0.75)
        ),
        SettingDescriptor(
            key: "editing.brush.defaultFeather",
            section: .editing,
            order: 36,
            title: "Default brush feather",
            summary: "Sets how far a new mask brush's soft edge extends beyond its size.",
            searchTerms: ["brush", "default", "mask", "paint", "adjustment brush", "style layer", "feather", "soft", "falloff"],
            kind: .double(min: 0, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(0.20)
        ),
        SettingDescriptor(
            key: "editing.styleAuto.method",
            section: .editing,
            order: 40,
            title: "Auto Adjust method",
            summary: "Default heuristic used when running Auto Adjust on the Adjustments sliders.",
            searchTerms: ["auto", "auto adjust", "adjustments", "style", "style controls", "controls", "method", "balanced", "subtle", "levels"],
            kind: .choice([
                SettingChoice(value: "balanced", title: "Balanced", summary: "Key-aware exposure, neutral white balance, and tone repair."),
                SettingChoice(value: "subtle", title: "Subtle", summary: "The Balanced estimate at half strength."),
                SettingChoice(value: "levels", title: "Levels", summary: "Histogram stretch to middle gray with white-patch balance."),
            ]),
            defaultValue: .string("balanced"),
            legacyStorage: .userDefaults("LuttyStyleAutoMethod")
        ),
        SettingDescriptor(
            key: "editing.crop.guide",
            section: .editing,
            order: 50,
            title: "Crop overlay guide",
            summary: "Composition grid drawn over the picture while adjusting crop and framing.",
            searchTerms: ["crop", "guide", "grid", "thirds", "golden", "overlay", "framing"],
            kind: .choice([
                SettingChoice(value: "thirds", title: "Rule of Thirds"),
                SettingChoice(value: "golden", title: "Golden Ratio"),
                SettingChoice(value: "grid", title: "Grid (4×4)"),
                SettingChoice(value: "diagonal", title: "Diagonals"),
                SettingChoice(value: "crosshair", title: "Crosshairs"),
                SettingChoice(value: "safeArea", title: "Safe Area"),
                SettingChoice(value: "off", title: "Off"),
            ]),
            defaultValue: .string("thirds"),
            legacyStorage: .userDefaults("LuttyCropGuide", notes: "Legacy UserDefaults stored display titles such as 'Rule of Thirds'.")
        ),
        SettingDescriptor(
            key: "editing.timeline.rippleDelete",
            section: .editing,
            order: 60,
            title: "Ripple delete",
            summary: "Closes the gap automatically when deleting a timeline section.",
            searchTerms: ["timeline", "ripple", "delete", "gap", "cuts", "trim"],
            kind: .bool,
            defaultValue: .bool(true),
            legacyStorage: .userDefaults("rippleDelete")
        ),
        SettingDescriptor(
            key: "timeline.freezeFrame.defaultSeconds",
            section: .editing,
            order: 70,
            title: "Default freeze-frame duration",
            summary: "Hold duration used when inserting a freeze frame with the default action.",
            searchTerms: ["timeline", "freeze", "frame", "hold", "duration", "seconds"],
            kind: .double(min: 0.2, max: 30.0, step: 0.1, unit: "s"),
            defaultValue: .double(2.0)
        ),
        SettingDescriptor(
            key: "text.title.defaultDurationSeconds",
            section: .editing,
            order: 80,
            title: "Default title duration",
            summary: "Initial duration assigned when adding a title overlay to a video clip.",
            searchTerms: ["text", "title", "overlay", "duration", "seconds", "video"],
            kind: .double(min: 0.5, max: 30.0, step: 0.5, unit: "s"),
            defaultValue: .double(3.0)
        ),
        SettingDescriptor(
            key: "editing.history.maxEntries",
            section: .editing,
            order: 90,
            title: "Undo history depth",
            summary: "Maximum number of edit transactions kept in the undo journal per session.",
            searchTerms: ["undo", "redo", "history", "journal", "depth", "limit"],
            kind: .int(min: 10, max: 1000, allowed: nil, unit: nil),
            defaultValue: .int(100),
            flags: [.needsRestart]
        ),
        SettingDescriptor(
            key: "editing.retouch.heal.size",
            section: .editing,
            order: 100,
            title: "Heal & Clone default brush size",
            summary: "Default diameter for Heal, Spot Heal, Clone, Patch, and Red-Eye brushes as a share of the picture's shorter side.",
            searchTerms: ["retouch", "brush", "default", "heal", "spot heal", "clone", "size", "diameter"],
            kind: .double(min: 0.005, max: 0.30, step: 0.005, unit: nil),
            defaultValue: .double(0.05)
        ),
        SettingDescriptor(
            key: "editing.retouch.heal.hardness",
            section: .editing,
            order: 101,
            title: "Heal & Clone default brush hardness",
            summary: "Default edge hardness for Heal and Clone retouch brushes.",
            searchTerms: ["retouch", "brush", "default", "heal", "clone", "hardness", "edge", "soft"],
            kind: .double(min: 0, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(0.60)
        ),
        SettingDescriptor(
            key: "editing.retouch.heal.opacity",
            section: .editing,
            order: 102,
            title: "Heal & Clone default brush opacity",
            summary: "Default stroke opacity for Heal and Clone retouch brushes.",
            searchTerms: ["retouch", "brush", "default", "heal", "clone", "opacity", "strength"],
            kind: .double(min: 0.05, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(1.0)
        ),
        SettingDescriptor(
            key: "editing.retouch.tone.size",
            section: .editing,
            order: 103,
            title: "Dodge, Burn & Sponge default brush size",
            summary: "Default diameter for Dodge, Burn, and Sponge retouch brushes as a share of the picture's shorter side.",
            searchTerms: ["retouch", "brush", "default", "dodge", "burn", "sponge", "tone", "size", "diameter"],
            kind: .double(min: 0.005, max: 0.30, step: 0.005, unit: nil),
            defaultValue: .double(0.08)
        ),
        SettingDescriptor(
            key: "editing.retouch.tone.hardness",
            section: .editing,
            order: 104,
            title: "Dodge, Burn & Sponge default brush hardness",
            summary: "Default edge hardness for Dodge, Burn, and Sponge retouch brushes.",
            searchTerms: ["retouch", "brush", "default", "dodge", "burn", "sponge", "tone", "hardness", "edge"],
            kind: .double(min: 0, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(0.35)
        ),
        SettingDescriptor(
            key: "editing.retouch.tone.opacity",
            section: .editing,
            order: 105,
            title: "Dodge, Burn & Sponge default brush opacity",
            summary: "Default stroke opacity for Dodge, Burn, and Sponge retouch brushes.",
            searchTerms: ["retouch", "brush", "default", "dodge", "burn", "sponge", "tone", "opacity"],
            kind: .double(min: 0.05, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(0.60)
        ),
        SettingDescriptor(
            key: "editing.retouch.detail.size",
            section: .editing,
            order: 106,
            title: "Smooth, Blur & Sharpen default brush size",
            summary: "Default diameter for Smooth, Blur, Sharpen, and Clarity retouch brushes as a share of the picture's shorter side.",
            searchTerms: ["retouch", "brush", "default", "smooth", "blur", "sharpen", "clarity", "detail", "size", "diameter"],
            kind: .double(min: 0.005, max: 0.30, step: 0.005, unit: nil),
            defaultValue: .double(0.06)
        ),
        SettingDescriptor(
            key: "editing.retouch.detail.hardness",
            section: .editing,
            order: 107,
            title: "Smooth, Blur & Sharpen default brush hardness",
            summary: "Default edge hardness for Smooth, Blur, Sharpen, and Clarity retouch brushes.",
            searchTerms: ["retouch", "brush", "default", "smooth", "blur", "sharpen", "clarity", "detail", "hardness"],
            kind: .double(min: 0, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(0.50)
        ),
        SettingDescriptor(
            key: "editing.retouch.detail.opacity",
            section: .editing,
            order: 108,
            title: "Smooth, Blur & Sharpen default brush opacity",
            summary: "Default stroke opacity for Smooth, Blur, Sharpen, and Clarity retouch brushes.",
            searchTerms: ["retouch", "brush", "default", "smooth", "blur", "sharpen", "clarity", "detail", "opacity"],
            kind: .double(min: 0.05, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(0.80)
        ),
        SettingDescriptor(
            key: "editing.shotMatch.defaultMode",
            section: .editing,
            order: 110,
            title: "Shot Match default mode",
            summary: "Whether Shot Match includes the reference's colour grade or matches its ungraded source by default.",
            searchTerms: ["shot", "match", "reference", "grade", "graded", "source", "colour", "color", "mode", "default"],
            kind: .choice([
                SettingChoice(value: "graded", title: "Include Reference Grade", summary: "Match exposure and colour to the reference's graded appearance."),
                SettingChoice(value: "source", title: "Source Only", summary: "Match exposure and colour to the reference's ungraded source frame."),
            ]),
            defaultValue: .string("graded")
        ),
        SettingDescriptor(
            key: "editing.shotMatch.skinAwareWhenFacesFound",
            section: .editing,
            order: 112,
            title: "Skin-Aware when faces are found",
            summary: "Automatically enables Skin-Aware protection during Shot Match when Vision detects faces in the target or reference.",
            searchTerms: ["shot", "match", "skin", "skin-aware", "faces", "portrait", "auto", "colour", "color"],
            kind: .bool,
            defaultValue: .bool(true)
        ),

        // MARK: - Export
        SettingDescriptor(
            key: "export.photosAlbum",
            section: .export,
            order: 10,
            title: "Photos destination album",
            summary: "Optional Apple Photos album for Save to Photos exports; leave unset to save to Recents without library read access.",
            searchTerms: ["photos", "album", "export", "icloud", "instagram", "iphone", "handoff", "permission", "privacy"],
            kind: .optionalString(maxBytes: 120),
            defaultValue: .null,
            flags: [.requiresPermission],
            legacyStorage: .preferencesV1("photosDestinationAlbum")
        ),
        SettingDescriptor(
            key: "export.copyCaptionAfterExport",
            section: .export,
            order: 20,
            title: "Copy caption after export",
            summary: "Automatically copies the item's Post Notes caption to the clipboard after a successful export.",
            searchTerms: ["caption", "clipboard", "copy", "export", "instagram", "notes", "handoff"],
            kind: .bool,
            defaultValue: .bool(false),
            legacyStorage: .preferencesV1("copyCaptionAfterExport")
        ),

        // MARK: - Models
        SettingDescriptor(
            key: "cache.analysis.maxMB",
            section: .models,
            order: 10,
            title: "Analysis cache size",
            summary: "Maximum disk space reserved for cached on-device model analysis results.",
            searchTerms: ["cache", "analysis", "models", "ml", "disk", "storage", "mb"],
            kind: .int(min: 256, max: 65536, allowed: nil, unit: "MB"),
            defaultValue: .int(4096),
            flags: [.needsRestart]
        ),

        // MARK: - AI
        SettingDescriptor(
            key: "ai.openRouter.credentialSource",
            section: .ai,
            order: 10,
            title: "OpenRouter API key source",
            summary: "Where AI Generation reads the OpenRouter credential when connecting to remote models.",
            searchTerms: ["ai", "generation", "openrouter", "api", "key", "keychain", "gopass", "network", "privacy"],
            kind: .choice([
                SettingChoice(value: "disconnected", title: "Disconnected", summary: "Do not connect to OpenRouter."),
                SettingChoice(value: "keychain", title: "Keychain", summary: "Read the API key from the macOS Keychain."),
                SettingChoice(value: "gopass", title: "gopass", summary: "Read the API key from gopass."),
            ]),
            defaultValue: .string("disconnected"),
            flags: [.usesNetwork],
            legacyStorage: .userDefaults("LuttyOpenRouterCredentialSource")
        ),
        SettingDescriptor(
            key: "ai.generation.defaultMode",
            section: .ai,
            order: 20,
            title: "Default AI Generation mode",
            summary: "Output mode selected when opening the AI Generation composer.",
            searchTerms: ["ai", "generation", "composer", "mode", "image", "video"],
            kind: .choice([
                SettingChoice(value: "image", title: "Image"),
                SettingChoice(value: "video", title: "Video"),
            ]),
            defaultValue: .string("image"),
            legacyStorage: .userDefaults("LuttyGenerationMode")
        ),

        // MARK: - Tools
        SettingDescriptor(
            key: "tools.ffmpegPath",
            section: .tools,
            order: 10,
            title: "FFmpeg binary path",
            summary: "Optional custom path to ffmpeg; leave unset (auto) to discover it automatically.",
            searchTerms: ["ffmpeg", "tools", "path", "binary", "mkv", "export", "media"],
            kind: .optionalString(maxBytes: 4096),
            defaultValue: .null,
            legacyStorage: .preferencesV1("ffmpegPath")
        ),
        SettingDescriptor(
            key: "tools.ffprobePath",
            section: .tools,
            order: 20,
            title: "FFprobe binary path",
            summary: "Optional custom path to ffprobe; leave unset (auto) to discover it automatically.",
            searchTerms: ["ffprobe", "tools", "path", "binary", "mkv", "inspect", "media"],
            kind: .optionalString(maxBytes: 4096),
            defaultValue: .null,
            legacyStorage: .preferencesV1("ffprobePath")
        ),
        SettingDescriptor(
            key: "cache.preview.maxMB",
            section: .tools,
            order: 30,
            title: "Preview disk cache size",
            summary: "Maximum disk space reserved for cached still and video preview frames.",
            searchTerms: ["cache", "preview", "disk", "storage", "mb", "thumbnails"],
            kind: .int(min: 256, max: 65536, allowed: nil, unit: "MB"),
            defaultValue: .int(2048)
        ),
        SettingDescriptor(
            key: "cache.mkv.maxMB",
            section: .tools,
            order: 40,
            title: "MKV prepared-video cache size",
            summary: "Maximum disk space reserved for remuxed Matroska playback files.",
            searchTerms: ["cache", "mkv", "matroska", "video", "disk", "storage", "mb"],
            kind: .int(min: 512, max: 131072, allowed: nil, unit: "MB"),
            defaultValue: .int(10240)
        ),
        SettingDescriptor(
            key: "tools.developerMode",
            section: .tools,
            order: 50,
            title: "Developer mode",
            summary: "Displays Swift view type labels in the corners of major window components.",
            searchTerms: ["developer", "debug", "labels", "diagnostics", "swift"],
            kind: .bool,
            defaultValue: .bool(false),
            legacyStorage: .preferencesV1("developerMode")
        ),

        // MARK: - Appearance
        SettingDescriptor(
            key: "appearance.theme",
            section: .appearance,
            order: 10,
            title: "Theme",
            summary: "Window surface palette used for the canvas, rail, and inspector.",
            searchTerms: ["theme", "appearance", "colour", "color", "nearBlack", "graphite", "dark"],
            kind: .choice([
                SettingChoice(value: "nearBlack", title: "Near Black"),
                SettingChoice(value: "graphite", title: "Graphite"),
            ]),
            defaultValue: .string("nearBlack"),
            legacyStorage: .preferencesV1("appearance")
        ),
        SettingDescriptor(
            key: "appearance.showArt",
            section: .appearance,
            order: 20,
            title: "Tab artwork",
            summary: "Shows subtle generative artwork behind empty workspace tabs.",
            searchTerms: ["art", "artwork", "tabs", "appearance", "background"],
            kind: .bool,
            defaultValue: .bool(true),
            legacyStorage: .preferencesV1("showArt")
        ),
        SettingDescriptor(
            key: "appearance.tooltips.visibility",
            section: .appearance,
            order: 30,
            title: "Tooltip visibility",
            summary: "Controls whether option tooltips fade out after a timer, stay while hovered, or stay off.",
            searchTerms: ["tooltips", "help", "hover", "visibility", "timed"],
            kind: .choice([
                SettingChoice(value: "timed", title: "Timed"),
                SettingChoice(value: "whileHovered", title: "While Hovered"),
                SettingChoice(value: "off", title: "Off"),
            ]),
            defaultValue: .string("timed"),
            legacyStorage: .preferencesV1("tooltips.visibility")
        ),
        SettingDescriptor(
            key: "appearance.tooltips.delay",
            section: .appearance,
            order: 40,
            title: "Tooltip hover delay",
            summary: "Delay in seconds before an option tooltip appears on hover.",
            searchTerms: ["tooltips", "hover", "delay", "timing"],
            kind: .double(min: 0, max: 2, step: 0.1, unit: "s"),
            defaultValue: .double(0.3),
            legacyStorage: .preferencesV1("tooltips.delay")
        ),
        SettingDescriptor(
            key: "appearance.tooltips.duration",
            section: .appearance,
            order: 50,
            title: "Tooltip display duration",
            summary: "Seconds a timed tooltip remains visible before fading out.",
            searchTerms: ["tooltips", "duration", "fade", "timing"],
            kind: .double(min: 0.5, max: 5, step: 0.1, unit: "s"),
            defaultValue: .double(3.0),
            legacyStorage: .preferencesV1("tooltips.duration")
        ),
        SettingDescriptor(
            key: "appearance.layout.selector",
            section: .appearance,
            order: 60,
            title: "Media selector layout",
            summary: "How the media selector sits below the preview: hidden, strip, two rows, or vertical grid.",
            searchTerms: ["layout", "selector", "filmstrip", "strip", "rows", "grid", "gallery"],
            kind: .choice([
                SettingChoice(value: "hidden", title: "Hidden"),
                SettingChoice(value: "strip", title: "Strip"),
                SettingChoice(value: "rows", title: "Two Rows"),
                SettingChoice(value: "grid", title: "Grid"),
            ]),
            defaultValue: .string("strip"),
            legacyStorage: .preferencesV1("layout.selector")
        ),
        SettingDescriptor(
            key: "appearance.layout.gridFraction",
            section: .appearance,
            order: 70,
            title: "Grid selector share",
            summary: "Fraction of the workspace column height given to the vertical grid selector.",
            searchTerms: ["layout", "grid", "fraction", "height", "share", "selector"],
            kind: .double(min: 0.2, max: 0.8, step: 0.05, unit: nil),
            defaultValue: .double(0.45),
            legacyStorage: .preferencesV1("layout.gridFraction")
        ),
        SettingDescriptor(
            key: "appearance.layout.showLanes",
            section: .appearance,
            order: 80,
            title: "Show timeline lanes",
            summary: "Displays the video, audio, and moments lanes below the transport bar.",
            searchTerms: ["layout", "timeline", "lanes", "show", "hide"],
            kind: .bool,
            defaultValue: .bool(true),
            legacyStorage: .preferencesV1("layout.lanes")
        ),
        SettingDescriptor(
            key: "appearance.layout.showInspector",
            section: .appearance,
            order: 90,
            title: "Show inspector",
            summary: "Displays the right-hand controls inspector beside the shared preview.",
            searchTerms: ["layout", "inspector", "sidebar", "expand", "preview"],
            kind: .bool,
            defaultValue: .bool(true),
            legacyStorage: .preferencesV1("layout.inspector")
        ),
        SettingDescriptor(
            key: "appearance.layout.side",
            section: .appearance,
            order: 95,
            title: "Inspector side",
            summary: "Places the Inspector and navigation rail on the right or left side of the window.",
            searchTerms: ["layout", "side", "left", "right", "inspector", "rail", "bias", "handedness"],
            kind: .choice([
                SettingChoice(value: LayoutSide.right.rawValue, title: "Right", summary: "Preview on the left, Inspector and rail on the right."),
                SettingChoice(value: LayoutSide.left.rawValue, title: "Left", summary: "Rail and Inspector on the left, preview on the right."),
            ]),
            defaultValue: .string(LayoutSide.right.rawValue),
            legacyStorage: .preferencesV1("layout.side")
        ),
        SettingDescriptor(
            key: "appearance.layout.previewArrangement",
            section: .appearance,
            order: 100,
            title: "Preview arrangement",
            summary: "Shows either one selected file or a multi-cell grid of selected files in the preview.",
            searchTerms: ["layout", "preview", "single", "multi", "arrangement", "compare"],
            kind: .choice([
                SettingChoice(value: "single", title: "Single"),
                SettingChoice(value: "multi", title: "Multi"),
            ]),
            defaultValue: .string("single"),
            legacyStorage: .preferencesV1("layout.arrangement")
        ),
        SettingDescriptor(
            key: "appearance.layout.multiPerPage",
            section: .appearance,
            order: 110,
            title: "Multi-preview cells per page",
            summary: "Number of files shown at once on each Multi preview page.",
            searchTerms: ["layout", "multi", "preview", "cells", "page", "count"],
            kind: .int(min: 2, max: 9, allowed: [2, 4, 6, 9], unit: nil),
            defaultValue: .int(4),
            legacyStorage: .preferencesV1("layout.multiPerPage")
        ),
        SettingDescriptor(
            key: "appearance.layout.multiStyle",
            section: .appearance,
            order: 112,
            title: "Multi-preview style",
            summary: "Presentation mode used when Multi preview is active: Compare grid or 3-column Instagram Profile Grid.",
            searchTerms: ["layout", "multi", "preview", "compare", "profile", "grid", "instagram"],
            kind: .choice([
                SettingChoice(value: "compare", title: "Compare"),
                SettingChoice(value: "profileGrid", title: "Profile Grid"),
            ]),
            defaultValue: .string("compare"),
            legacyStorage: .preferencesV1("layout.multiStyle")
        ),
        SettingDescriptor(
            key: "appearance.layout.profileGridAspect",
            section: .appearance,
            order: 114,
            title: "Profile Grid tile aspect",
            summary: "Crop aspect ratio used for tiles in the 3-column Profile Grid preview.",
            searchTerms: ["layout", "profile", "grid", "aspect", "3:4", "4:5", "1:1", "instagram"],
            kind: .choice([
                SettingChoice(value: "3:4", title: "3:4"),
                SettingChoice(value: "4:5", title: "4:5"),
                SettingChoice(value: "1:1", title: "1:1"),
            ]),
            defaultValue: .string("3:4"),
            legacyStorage: .preferencesV1("layout.profileGridAspect")
        ),
        SettingDescriptor(
            key: "appearance.layout.infoOverlayAnchor",
            section: .appearance,
            order: 120,
            title: "Info overlay position",
            summary: "Corner or edge inside the preview canvas where the info overlay anchors.",
            searchTerms: ["layout", "overlay", "info", "anchor", "position", "corner"],
            kind: .choice(OverlayAnchor.allCases.map { anchor in
                SettingChoice(value: anchor.rawValue, title: Self.overlayAnchorTitle(anchor))
            }),
            defaultValue: .string(OverlayAnchor.bottomLeading.rawValue),
            legacyStorage: .preferencesV1("layout.overlays.info.anchor")
        ),
        SettingDescriptor(
            key: "appearance.layout.infoOverlayHidden",
            section: .appearance,
            order: 130,
            title: "Hide info overlay",
            summary: "Hides the filename, resolution, timecode, and style badge on the preview canvas.",
            searchTerms: ["layout", "overlay", "info", "hidden", "hide", "hud"],
            kind: .bool,
            defaultValue: .bool(true),
            legacyStorage: .preferencesV1("layout.overlays.info.hidden")
        ),
        SettingDescriptor(
            key: "appearance.viewer.sdrViewingTransform",
            section: .appearance,
            order: 140,
            title: "SDR viewing transform",
            summary: "Display transform applied to SDR frames in the viewer without altering exports.",
            searchTerms: ["viewer", "sdr", "viewing", "transform", "bt1886", "standard", "gamma", "reference"],
            kind: .choice([
                SettingChoice(value: "standard", title: "Standard", summary: "Matches macOS QuickTime and Preview."),
                SettingChoice(value: "bt1886", title: "BT.1886", summary: "Matches a calibrated Rec.709 reference monitor."),
            ]),
            defaultValue: .string("standard"),
            legacyStorage: .userDefaults("LuttyViewingTransform")
        ),
        SettingDescriptor(
            key: "appearance.notifications.longJobs",
            section: .appearance,
            order: 150,
            title: "Notify When Long Jobs Finish",
            summary: "Posts a macOS notification when a background job running longer than 10 seconds finishes or fails while Lutty is inactive.",
            searchTerms: ["notifications", "notify", "alerts", "banner", "long", "jobs", "background", "export", "dock", "finish"],
            kind: .bool,
            defaultValue: .bool(true)
        ),

        // MARK: - Advanced
        SettingDescriptor(
            key: "appearance.viewer.surface",
            section: .advanced,
            order: 10,
            title: "Viewer drawable surface",
            summary: "Overrides the Metal drawable pixel format and EDR mode used by the preview.",
            searchTerms: ["viewer", "surface", "metal", "edr", "hdr", "sdr", "10bit", "8bit", "float"],
            kind: .choice([
                SettingChoice(value: "auto", title: "Automatic", summary: "Half-float surface with EDR for HDR clips on capable displays."),
                SettingChoice(value: "sdr", title: "Half-Float SDR", summary: "Half-float surface without requesting EDR headroom."),
                SettingChoice(value: "10bit", title: "10-Bit SDR", summary: "10-bit integer sRGB surface."),
                SettingChoice(value: "8bit", title: "8-Bit Dithered", summary: "Legacy dithered 8-bit sRGB surface."),
            ]),
            defaultValue: .string("auto"),
            flags: [.advanced],
            legacyStorage: .userDefaults("LuttyViewerSurface")
        ),
        SettingDescriptor(
            key: "editing.history.coalesceMs",
            section: .advanced,
            order: 20,
            title: "Undo coalescing window",
            summary: "Milliseconds within which rapid repeated edits to the same control merge into one undo step.",
            searchTerms: ["undo", "history", "coalesce", "merge", "milliseconds", "debounce"],
            kind: .int(min: 100, max: 2000, allowed: nil, unit: "ms"),
            defaultValue: .int(650),
            flags: [.advanced, .needsRestart]
        ),
    ]

    public static let byKey: [String: SettingDescriptor] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.key, $0) }
    )

    public static func descriptor(for key: String) -> SettingDescriptor? {
        byKey[key]
    }

    public static func entries(in section: SettingSection) -> [SettingDescriptor] {
        all.filter { $0.section == section }
            .sorted { ($0.order, $0.key) < ($1.order, $1.key) }
    }

    /// Every setting that can use the network or requires a system permission, in deterministic display order.
    public static var privacyDescriptors: [SettingDescriptor] {
        all.filter { $0.flags.contains(.usesNetwork) || $0.flags.contains(.requiresPermission) }
            .sorted { ($0.section.order, $0.order, $0.key) < ($1.section.order, $1.order, $1.key) }
    }

    public static func validate(_ value: SettingValue, for key: String) throws -> SettingValue {
        guard let descriptor = byKey[key] else {
            throw LuttyError.message("Unknown setting '\(key)'.")
        }
        return try descriptor.validate(value)
    }

    public static func parseCLIValue(_ raw: String, for key: String) throws -> SettingValue {
        guard let descriptor = byKey[key] else {
            throw LuttyError.message("Unknown setting '\(key)'.")
        }
        return try descriptor.parseCLIValue(raw)
    }

    /// Searches settings by key, title, summary, section name, search terms, and choice labels.
    /// Key/title prefix matches are ranked ahead of substring/term/summary matches.
    public static func search(
        _ query: String,
        section: SettingSection? = nil,
        includeAdvanced: Bool = true
    ) -> [SettingDescriptor] {
        let base: [SettingDescriptor]
        if let section {
            if section == .privacy {
                let privacy = privacyDescriptors
                let direct = entries(in: .privacy)
                var seen: Set<String> = []
                base = (direct + privacy).filter { seen.insert($0.key).inserted }
            } else {
                base = entries(in: section)
            }
        } else {
            base = all.sorted { ($0.section.order, $0.order, $0.key) < ($1.section.order, $1.order, $1.key) }
        }

        let filtered = base.filter { includeAdvanced || !$0.flags.contains(.advanced) }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return filtered }

        let tokens = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return filtered }

        let scored: [(descriptor: SettingDescriptor, rank: Int)] = filtered.compactMap { descriptor in
            guard let rank = matchRank(descriptor: descriptor, fullQuery: trimmed.lowercased(), tokens: tokens) else {
                return nil
            }
            return (descriptor, rank)
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                return (lhs.descriptor.section.order, lhs.descriptor.order, lhs.descriptor.key)
                    < (rhs.descriptor.section.order, rhs.descriptor.order, rhs.descriptor.key)
            }
            .map(\.descriptor)
    }

    private static func matchRank(descriptor: SettingDescriptor, fullQuery: String, tokens: [String]) -> Int? {
        let key = descriptor.key.lowercased()
        let title = descriptor.title.lowercased()
        let summary = descriptor.summary.lowercased()
        let sectionTitle = descriptor.section.title.lowercased()
        let sectionRaw = descriptor.section.rawValue.lowercased()
        let terms = descriptor.searchTerms.map { $0.lowercased() }
        let choiceStrings: [String]
        if case .choice(let choices) = descriptor.kind {
            choiceStrings = choices.flatMap { [$0.value.lowercased(), $0.title.lowercased()] }
        } else {
            choiceStrings = []
        }
        let haystack = ([key, title, summary, sectionTitle, sectionRaw] + terms + choiceStrings).joined(separator: " ")

        guard tokens.allSatisfy({ haystack.contains($0) }) else { return nil }

        if key == fullQuery || title == fullQuery { return 0 }
        if key.hasPrefix(fullQuery) || title.hasPrefix(fullQuery) { return 1 }
        if tokens.allSatisfy({ key.contains($0) || title.contains($0) }) { return 2 }
        if terms.contains(where: { $0.hasPrefix(fullQuery) }) || sectionTitle.hasPrefix(fullQuery) { return 3 }
        if choiceStrings.contains(where: { $0.contains(fullQuery) }) { return 4 }
        return 5
    }

    private static func overlayAnchorTitle(_ anchor: OverlayAnchor) -> String {
        switch anchor {
        case .topLeading: "Top Left"
        case .top: "Top"
        case .topTrailing: "Top Right"
        case .leading: "Left"
        case .center: "Centre"
        case .trailing: "Right"
        case .bottomLeading: "Bottom Left"
        case .bottom: "Bottom"
        case .bottomTrailing: "Bottom Right"
        }
    }
}

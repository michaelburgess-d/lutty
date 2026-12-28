import Foundation
import LuttyFoundation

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
        SettingDescriptor(
            key: "interface.reopenLastProject",
            section: .general,
            order: 25,
            title: "Reopen the last project when Lutty opens",
            summary: "Turn this off to start in the Project Hub. Hold ⌥ while Lutty opens to see the Project Hub once.",
            searchTerms: ["reopen", "last", "project", "launch", "start", "startup", "start page", "folder", "hub", "recent", "open"],
            kind: .bool,
            defaultValue: .bool(true),
            affectsRendering: false
        ),
        SettingDescriptor(
            key: DontSaveChoice.settingKey,
            section: .general,
            order: 30,
            title: "After Don’t Save",
            summary: "Chooses what happens to a project you never saved when you close it or quit. Your original photos and videos aren’t affected.",
            searchTerms: ["don't save", "dont save", "unsaved", "close", "quit", "trash", "bin", "recover", "copy", "delete", "discard"],
            kind: .choice(DontSaveChoice.settingChoices),
            defaultValue: .string(DontSaveChoice.standard.rawValue)
        ),
        SettingDescriptor(
            key: ValueScrollChoice.settingKey,
            section: .general,
            order: 40,
            title: "Scrolling over a value control",
            summary: "Chooses what scrolling does with the pointer over a slider or number. ⌥-scroll always changes the value.",
            searchTerms: ["scroll", "wheel", "mouse", "trackpad", "slider", "value", "number", "panel", "inspector", "accident"],
            kind: .choice(ValueScrollChoice.settingChoices),
            defaultValue: .string(ValueScrollChoice.standard.rawValue)
        ),
        SettingDescriptor(
            key: "camera.onConnect",
            section: .general,
            order: 40,
            title: "When a camera connects",
            summary: "Open Camera takes over the window at launch and on the Project Hub. With a project open, or while Lutty is recording, streaming or exporting, it shows a notice instead.",
            searchTerms: ["camera", "sony", "usb", "connect", "tether", "card", "open", "notice"],
            kind: .choice([
                SettingChoice(value: "open", title: "Open Camera"),
                SettingChoice(value: "notice", title: "Show a Notice"),
                SettingChoice(value: "nothing", title: "Do Nothing"),
            ]),
            defaultValue: .string("open"),
            affectsRendering: false
        ),
        SettingDescriptor(
            key: "camera.importFolder",
            section: .general,
            order: 45,
            title: "Camera import folder",
            summary: "Where pictures copied from a camera go, in a folder for each day. Automatic is Pictures/Lutty.",
            searchTerms: ["camera", "sony", "import", "copy", "card", "folder", "pictures"],
            kind: .optionalString(maxBytes: 4096),
            defaultValue: .null,
            affectsRendering: false
        ),
        SettingDescriptor(
            key: "camera.drafts.card",
            section: .general,
            order: 46,
            title: "Prepare drafts from camera cards",
            summary: "When a camera card is connected while Lutty is open, copy new photos and clips into a draft with up to ten suggested picks.",
            searchTerms: ["camera", "card", "draft", "drafts", "prepare", "arrive", "arrival", "sd"],
            kind: .bool,
            defaultValue: .bool(false),
            affectsRendering: false
        ),
        SettingDescriptor(
            key: "camera.drafts.photos",
            section: .general,
            order: 47,
            title: "Prepare drafts from iPhone and Photos",
            summary: "When new photos and clips arrive from your iPhone or Apple Photos while Lutty is open, prepare one draft in Drafts.",
            searchTerms: ["camera", "iphone", "photos", "apple photos", "draft", "drafts", "prepare", "arrive", "arrival"],
            kind: .bool,
            defaultValue: .bool(false),
            affectsRendering: false
        ),
        SettingDescriptor(
            key: "camera.drafts.folder.enabled",
            section: .general,
            order: 48,
            title: "Prepare drafts from a folder",
            summary: "Watch the chosen folder while Lutty is open and prepare one draft in Drafts when new photos or clips arrive.",
            searchTerms: ["camera", "folder", "watch", "airdrop", "draft", "drafts", "prepare", "arrive", "arrival"],
            kind: .bool,
            defaultValue: .bool(false),
            affectsRendering: false
        ),
        SettingDescriptor(
            key: "camera.drafts.folder.path",
            section: .general,
            order: 49,
            title: "Drafts watch folder",
            summary: "The folder Lutty watches for new photos and clips when preparing drafts from a folder is switched on.",
            searchTerms: ["camera", "folder", "watch", "path", "draft", "drafts", "prepare"],
            kind: .optionalString(maxBytes: 4096),
            defaultValue: .null,
            affectsRendering: false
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
            searchTerms: ["enhance", "photos", "stills", "auto", "tone", "exposure", "white balance", "vibrance", "clarity", "detail", "level", "horizon", "perspective", "vertical"],
            kind: .stringList(allowedValues: ["tone", "whiteBalance", "vibrance", "denoise", "clarity", "level", "perspective"], maxItems: 7),
            defaultValue: .stringList(["tone", "whiteBalance", "vibrance"]),
            flags: [.appliesToNewEdits],
            legacyStorage: .userDefaults("LuttyEnhanceStepsStill"),
            appliesToNote: "Applies to new Enhance runs — existing edits stay unchanged."
        ),
        SettingDescriptor(
            key: "editing.enhance.videoSteps",
            section: .editing,
            order: 20,
            title: "Enhance steps for video",
            summary: "Automatic corrections that one-press Enhance runs on video files.",
            searchTerms: ["enhance", "video", "clips", "auto", "tone", "exposure", "white balance", "vibrance", "clarity", "detail", "level", "horizon", "audio", "loudness", "clean", "stabilise", "stabilize"],
            kind: .stringList(allowedValues: ["tone", "whiteBalance", "vibrance", "clarity", "level", "audio", "audioClean", "stabilise"], maxItems: 8),
            defaultValue: .stringList(["tone", "whiteBalance", "vibrance", "audio"]),
            flags: [.appliesToNewEdits],
            legacyStorage: .userDefaults("LuttyEnhanceStepsVideo"),
            appliesToNote: "Applies to new Enhance runs — existing edits stay unchanged."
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
            defaultValue: .double(0.05),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new brush strokes — existing masks stay unchanged."
        ),
        SettingDescriptor(
            key: "editing.brush.defaultHardness",
            section: .editing,
            order: 34,
            title: "Default brush hardness",
            summary: "Sets how much of a new mask brush is solid before its edge softens.",
            searchTerms: ["brush", "default", "mask", "paint", "adjustment brush", "style layer", "hardness", "hard", "soft", "edge"],
            kind: .double(min: 0, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(0.75),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new brush strokes — existing masks stay unchanged."
        ),
        SettingDescriptor(
            key: "editing.brush.defaultFeather",
            section: .editing,
            order: 36,
            title: "Default brush feather",
            summary: "Sets how far a new mask brush's soft edge extends beyond its size.",
            searchTerms: ["brush", "default", "mask", "paint", "adjustment brush", "style layer", "feather", "soft", "falloff"],
            kind: .double(min: 0, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(0.20),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new brush strokes — existing masks stay unchanged."
        ),
        SettingDescriptor(
            key: "editing.styleAuto.method",
            section: .editing,
            order: 40,
            title: "Auto Adjust method",
            summary: "Default heuristic used when running Auto Adjust on the Adjustments sliders.",
            searchTerms: ["auto", "auto adjust", "auto style", "adjustments", "style", "style controls", "controls", "method", "balanced", "subtle", "levels"],
            kind: .choice([
                SettingChoice(value: "balanced", title: "Balanced", summary: "Key-aware exposure, neutral white balance, and tone repair."),
                SettingChoice(value: "subtle", title: "Subtle", summary: "The Balanced estimate at half strength."),
                SettingChoice(value: "levels", title: "Levels", summary: "Histogram stretch to middle grey with white-patch balance."),
            ]),
            defaultValue: .string("balanced"),
            flags: [.appliesToNewEdits],
            legacyStorage: .userDefaults("LuttyStyleAutoMethod"),
            appliesToNote: "Applies to new Auto Adjust runs — existing adjustments stay unchanged."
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
            title: "Close Gap",
            summary: "Closes the gap automatically when deleting a timeline range.",
            searchTerms: ["timeline", "ripple", "ripple delete", "close gap", "delete", "gap", "cuts", "trim"],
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
            defaultValue: .double(2.0),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new freeze frames — existing freeze frames keep their duration."
        ),
        SettingDescriptor(
            key: "timeline.reelPreviewsWhileIdle",
            section: .editing,
            order: 75,
            title: "Get Reels ready to play while idle",
            summary: "Draws the first frames and measures the sound about a second after you stop changing a Reel, so Play starts at once. Waits during exports, in Low Power Mode and when the Mac is hot. Off, Play takes a moment to start.",
            searchTerms: ["reel", "preview", "idle", "background", "play", "render", "draft", "battery", "low power"],
            kind: .bool,
            defaultValue: .bool(true)
        ),
        SettingDescriptor(
            key: "text.title.defaultDurationSeconds",
            section: .editing,
            order: 80,
            title: "Default title duration",
            summary: "Initial duration assigned when adding a title overlay to a video file.",
            searchTerms: ["text", "title", "overlay", "duration", "seconds", "video"],
            kind: .double(min: 0.5, max: 30.0, step: 0.5, unit: "s"),
            defaultValue: .double(3.0),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new titles — existing titles keep their duration."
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
            defaultValue: .double(0.05),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new retouch strokes — existing edits stay unchanged."
        ),
        SettingDescriptor(
            key: "editing.retouch.heal.hardness",
            section: .editing,
            order: 101,
            title: "Heal & Clone default brush hardness",
            summary: "Default edge hardness for Heal and Clone retouch brushes.",
            searchTerms: ["retouch", "brush", "default", "heal", "clone", "hardness", "edge", "soft"],
            kind: .double(min: 0, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(0.60),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new retouch strokes — existing edits stay unchanged."
        ),
        SettingDescriptor(
            key: "editing.retouch.heal.opacity",
            section: .editing,
            order: 102,
            title: "Heal & Clone default brush opacity",
            summary: "Default stroke opacity for Heal and Clone retouch brushes.",
            searchTerms: ["retouch", "brush", "default", "heal", "clone", "opacity", "strength"],
            kind: .double(min: 0.05, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(1.0),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new retouch strokes — existing edits stay unchanged."
        ),
        SettingDescriptor(
            key: "editing.retouch.tone.size",
            section: .editing,
            order: 103,
            title: "Dodge, Burn & Sponge default brush size",
            summary: "Default diameter for Dodge, Burn, and Sponge retouch brushes as a share of the picture's shorter side.",
            searchTerms: ["retouch", "brush", "default", "dodge", "burn", "sponge", "tone", "size", "diameter"],
            kind: .double(min: 0.005, max: 0.30, step: 0.005, unit: nil),
            defaultValue: .double(0.08),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new retouch strokes — existing edits stay unchanged."
        ),
        SettingDescriptor(
            key: "editing.retouch.tone.hardness",
            section: .editing,
            order: 104,
            title: "Dodge, Burn & Sponge default brush hardness",
            summary: "Default edge hardness for Dodge, Burn, and Sponge retouch brushes.",
            searchTerms: ["retouch", "brush", "default", "dodge", "burn", "sponge", "tone", "hardness", "edge"],
            kind: .double(min: 0, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(0.35),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new retouch strokes — existing edits stay unchanged."
        ),
        SettingDescriptor(
            key: "editing.retouch.tone.opacity",
            section: .editing,
            order: 105,
            title: "Dodge, Burn & Sponge default brush opacity",
            summary: "Default stroke opacity for Dodge, Burn, and Sponge retouch brushes.",
            searchTerms: ["retouch", "brush", "default", "dodge", "burn", "sponge", "tone", "opacity"],
            kind: .double(min: 0.05, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(0.60),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new retouch strokes — existing edits stay unchanged."
        ),
        SettingDescriptor(
            key: "editing.retouch.detail.size",
            section: .editing,
            order: 106,
            title: "Smooth, Blur & Sharpen default brush size",
            summary: "Default diameter for Smooth, Blur, Sharpen, and Clarity retouch brushes as a share of the picture's shorter side.",
            searchTerms: ["retouch", "brush", "default", "smooth", "blur", "sharpen", "clarity", "detail", "size", "diameter"],
            kind: .double(min: 0.005, max: 0.30, step: 0.005, unit: nil),
            defaultValue: .double(0.06),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new retouch strokes — existing edits stay unchanged."
        ),
        SettingDescriptor(
            key: "editing.retouch.detail.hardness",
            section: .editing,
            order: 107,
            title: "Smooth, Blur & Sharpen default brush hardness",
            summary: "Default edge hardness for Smooth, Blur, Sharpen, and Clarity retouch brushes.",
            searchTerms: ["retouch", "brush", "default", "smooth", "blur", "sharpen", "clarity", "detail", "hardness"],
            kind: .double(min: 0, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(0.50),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new retouch strokes — existing edits stay unchanged."
        ),
        SettingDescriptor(
            key: "editing.retouch.detail.opacity",
            section: .editing,
            order: 108,
            title: "Smooth, Blur & Sharpen default brush opacity",
            summary: "Default stroke opacity for Smooth, Blur, Sharpen, and Clarity retouch brushes.",
            searchTerms: ["retouch", "brush", "default", "smooth", "blur", "sharpen", "clarity", "detail", "opacity"],
            kind: .double(min: 0.05, max: 1, step: 0.05, unit: nil),
            defaultValue: .double(0.80),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new retouch strokes — existing edits stay unchanged."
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
            defaultValue: .string("graded"),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new Shot Matches — existing matches stay unchanged."
        ),
        SettingDescriptor(
            key: "editing.shotMatch.skinAwareWhenFacesFound",
            section: .editing,
            order: 112,
            title: "Skin-Aware when faces are found",
            summary: "Automatically enables Skin-Aware protection during Shot Match when Vision detects faces in the target or reference.",
            searchTerms: ["shot", "match", "skin", "skin-aware", "faces", "portrait", "auto", "colour", "color"],
            kind: .bool,
            defaultValue: .bool(true),
            flags: [.appliesToNewEdits],
            appliesToNote: "Applies to new Shot Matches — existing matches stay unchanged."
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
        SettingDescriptor(
            key: "export.revealInFinderAfterExport",
            section: .export,
            order: 30,
            title: "Reveal in Finder after export",
            summary: "Automatically opens Finder and selects exported files at the export location when an export finishes.",
            searchTerms: ["finder", "reveal", "open", "show", "export", "folder", "complete", "handoff"],
            kind: .bool,
            defaultValue: .bool(true)
        ),
        SettingDescriptor(
            key: ExportLocationChoice.settingKey,
            section: .export,
            order: 40,
            title: "Location in exports",
            summary: "Chooses whether exported files say where a photo or video was taken. You can change it for any export.",
            searchTerms: ["location", "gps", "place", "coordinates", "metadata", "privacy", "strip", "share", "where"],
            kind: .choice(ExportLocationChoice.settingChoices),
            defaultValue: .string(ExportLocationChoice.standard.rawValue),
            appliesToNote: "Applies to new projects and new command-line exports. Projects you already have keep their own choice."
        ),
        SettingDescriptor(
            key: FirstExportPreset.photoSettingKey,
            section: .export,
            order: 50,
            title: "First photo preset",
            summary: "The photo export preset a new project starts with.",
            searchTerms: ["preset", "export", "photo", "image", "default", "last used", "original", "instagram", "print", "new project"],
            kind: .choice(FirstExportPreset.photoChoices),
            defaultValue: .string(FirstExportPreset.standard.settingValue),
            appliesToNote: "Applies to new projects.",
            openChoicePrefix: FirstExportPreset.savedPresetPrefix
        ),
        SettingDescriptor(
            key: FirstExportPreset.videoSettingKey,
            section: .export,
            order: 60,
            title: "First video preset",
            summary: "The video export preset a new project starts with.",
            searchTerms: ["preset", "export", "video", "movie", "clip", "default", "last used", "original", "reel", "youtube", "new project"],
            kind: .choice(FirstExportPreset.videoChoices),
            defaultValue: .string(FirstExportPreset.standard.settingValue),
            appliesToNote: "Applies to new projects.",
            openChoicePrefix: FirstExportPreset.savedPresetPrefix
        ),

        // MARK: - Record
        SettingDescriptor(
            key: "record.menuBar.enabled",
            section: .record,
            order: 10,
            title: "Menu bar companion",
            summary: "Keeps a Lutty icon in the menu bar for quick capture, live controls and dropped files while Lutty runs.",
            searchTerms: ["menu bar", "menubar", "status item", "tray", "companion", "quick capture", "record", "icon"],
            kind: .bool,
            defaultValue: .bool(true),
            affectsRendering: false
        ),
        SettingDescriptor(
            key: "record.menuBar.afterCapture",
            section: .record,
            order: 20,
            title: "After quick capture",
            summary: "Chooses whether a finished quick capture opens Review, hands straight over to Composite, or keeps Lutty hidden.",
            searchTerms: ["menu bar", "quick capture", "after capture", "review", "composite", "stay hidden", "background", "record"],
            kind: .choice([
                SettingChoice(value: "review", title: "Open Review", summary: "Open the finished take in Record › Capture › Review."),
                SettingChoice(value: "composite", title: "Open in Composite", summary: "Hand the finished take straight to Composite."),
                SettingChoice(value: "stayHidden", title: "Stay Hidden", summary: "Keep Lutty in the background after saving the take."),
            ]),
            defaultValue: .string("review"),
            affectsRendering: false
        ),
        SettingDescriptor(
            key: "record.menuBar.countdown",
            section: .record,
            order: 30,
            title: "Quick capture countdown",
            summary: "Shows a short 3-2-1 countdown before a quick capture starts recording.",
            searchTerms: ["menu bar", "quick capture", "countdown", "timer", "delay", "record"],
            kind: .bool,
            defaultValue: .bool(false),
            affectsRendering: false
        ),
        SettingDescriptor(
            key: "record.menuBar.dropAction",
            section: .record,
            order: 40,
            title: "Menu bar drop action",
            summary: "Action run automatically when photos or videos are dragged onto the Lutty menu bar icon.",
            searchTerms: ["menu bar", "drop", "drag and drop", "enhance", "export", "quick export", "open", "icon"],
            kind: .choice([
                SettingChoice(value: "open", title: "Open in Lutty", summary: "Open dropped photos or videos in the main window."),
                SettingChoice(value: "enhance", title: "Enhance", summary: "Open dropped files and run one-press Enhance."),
                SettingChoice(value: "enhanceExport", title: "Enhance & Export", summary: "Run Enhance and export dropped files immediately."),
                SettingChoice(value: "quickExport", title: "Quick Export", summary: "Export dropped files using the last export preset."),
            ]),
            defaultValue: .string("open"),
            affectsRendering: false
        ),
        SettingDescriptor(
            key: "record.menuBar.optionClickAction",
            section: .record,
            order: 50,
            title: "Menu bar Option-click",
            summary: "Shortcut action triggered when Option-clicking the Lutty menu bar icon.",
            searchTerms: ["menu bar", "option click", "alt click", "quick capture", "on air", "stream", "open lutty", "icon"],
            kind: .choice([
                SettingChoice(value: "recordLast", title: "Record 'til Stop", summary: "Start or stop a quick capture with your last sources."),
                SettingChoice(value: "toggleOnAir", title: "Go Off Air, or Show Live Controls", summary: "Go off air if you’re live. Otherwise open the live controls."),
                SettingChoice(value: "openLutty", title: "Open Lutty", summary: "Bring the main Lutty window to the front."),
            ]),
            defaultValue: .string("recordLast"),
            affectsRendering: false
        ),
        SettingDescriptor(
            key: StopCueChoice.settingKey,
            section: .record,
            order: 60,
            title: "Stop cue while on air",
            summary: "Chooses what the Stop cue key ends when you record while on air. The Stop button only ends the recording.",
            searchTerms: ["stop", "cue", "hot key", "record", "recording", "on air", "off air", "broadcast", "stream", "meeting"],
            kind: .choice(StopCueChoice.settingChoices),
            defaultValue: .string(StopCueChoice.standard.rawValue)
        ),

        // MARK: - Models
        SettingDescriptor(
            key: "cache.analysis.maxMB",
            section: .models,
            order: 10,
            title: "Analysis cache size",
            summary: "Maximum disk space reserved for cached on-device model analysis results (0 = No limit).",
            searchTerms: ["cache", "analysis", "models", "ml", "disk", "storage", "mb", "no limit", "unlimited"],
            kind: .int(min: 0, max: 65536, allowed: nil, unit: "MB"),
            defaultValue: .int(4096),
            flags: [.needsRestart]
        ),
        SettingDescriptor(
            key: "models.computeUnits",
            section: .models,
            order: 20,
            title: "Compute units",
            summary: "Hardware preference used when loading on-device Core ML models; applies the next time a model loads.",
            searchTerms: ["models", "compute", "units", "neural engine", "ane", "gpu", "cpu", "performance", "core ml", "ml", "automatic", "hardware"],
            kind: .choice([
                SettingChoice(value: "automatic", title: "Automatic (recommended)", summary: "Uses the Neural Engine and GPU when supported, falling back automatically."),
                SettingChoice(value: "cpuAndNeuralEngine", title: "CPU & Neural Engine"),
                SettingChoice(value: "cpuAndGPU", title: "CPU & GPU"),
                SettingChoice(value: "cpuOnly", title: "CPU Only"),
            ]),
            defaultValue: .string("automatic")
        ),
        SettingDescriptor(
            key: "models.pauseOnLowPowerMode",
            section: .models,
            order: 30,
            title: "Pause background analysis on Low Power Mode",
            summary: "Pauses background on-device model analysis while macOS Low Power Mode is active.",
            searchTerms: ["models", "pause", "low power", "battery", "background", "analysis", "performance", "ml"],
            kind: .bool,
            defaultValue: .bool(true)
        ),
        SettingDescriptor(
            key: "models.removeOlderVersionsAfterUpdate",
            section: .models,
            order: 40,
            title: "Remove older model versions after update",
            summary: "Deletes superseded on-device model versions automatically after a model update finishes.",
            searchTerms: ["models", "remove", "older", "versions", "update", "cleanup", "storage", "disk", "ml"],
            kind: .bool,
            defaultValue: .bool(true)
        ),

        // MARK: - AI
        SettingDescriptor(
            key: "ai.cloud.enabled",
            section: .ai,
            order: 5,
            title: "Use Cloud AI (OpenRouter)",
            summary: "Allows Cloud AI to load OpenRouter model catalogues and submit paid generation or Cloud Edit requests after cost approval. While off, Lutty makes zero requests to openrouter.ai.",
            searchTerms: ["ai", "cloud", "cloud ai", "generation", "openrouter", "enable", "network", "privacy", "off"],
            kind: .bool,
            defaultValue: .bool(false),
            flags: [.usesNetwork]
        ),
        SettingDescriptor(
            key: "ai.openRouter.credentialSource",
            section: .ai,
            order: 10,
            title: "OpenRouter API key source",
            summary: "Where Cloud AI reads the OpenRouter credential when connecting to remote models.",
            searchTerms: ["ai", "cloud ai", "generation", "openrouter", "api", "key", "keychain", "gopass", "network", "privacy"],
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
            title: "Default Cloud AI mode",
            summary: "Output mode selected when opening the Cloud AI composer.",
            searchTerms: ["ai", "cloud ai", "generation", "composer", "mode", "image", "video"],
            kind: .choice([
                SettingChoice(value: "image", title: "Image"),
                SettingChoice(value: "video", title: "Video"),
            ]),
            defaultValue: .string("image"),
            legacyStorage: .userDefaults("LuttyGenerationMode")
        ),
        SettingDescriptor(
            key: "ai.generation.stripReferenceMetadata",
            section: .ai,
            order: 30,
            title: "Strip metadata from uploaded references",
            summary: "Removes EXIF, GPS, and camera metadata from reference images before uploading them to OpenRouter.",
            searchTerms: ["ai", "cloud ai", "generation", "strip", "metadata", "exif", "gps", "references", "privacy"],
            kind: .bool,
            defaultValue: .bool(true)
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
            summary: "Window surface and accent palette used for the canvas, rail, and inspector.",
            searchTerms: ["theme", "appearance", "colour", "color", "neon", "nearBlack", "graphite", "dark"],
            kind: .choice([
                SettingChoice(value: "neon", title: "Neon"),
                SettingChoice(value: "nearBlack", title: "Near Black"),
                SettingChoice(value: "graphite", title: "Graphite"),
            ]),
            defaultValue: .string("neon"),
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
            key: "appearance.tips.enabled",
            section: .appearance,
            order: 55,
            title: "Show tips in the status bar",
            summary: "Shows short tips, and what the mouse and keys do where the pointer rests.",
            searchTerms: ["tips", "hints", "timely", "guidance", "help", "info", "suggestions"],
            kind: .bool,
            defaultValue: .bool(true)
        ),
        SettingDescriptor(
            key: "appearance.layout.selector",
            section: .appearance,
            order: 60,
            title: "Media Tray layout",
            summary: "How the Media Tray sits below the preview: hidden, strip, two rows, or vertical grid.",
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
            key: "appearance.layout.fullStripForVideo",
            section: .appearance,
            order: 65,
            title: "Full strip for video",
            summary: "Keeps the Media Tray full size while a video is open. Off, a video gets one slim row of thumbnails and a larger picture.",
            searchTerms: ["layout", "selector", "filmstrip", "strip", "row", "slim", "thumbnails", "video", "picture", "larger"],
            kind: .bool,
            defaultValue: .bool(false)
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
            summary: "Displays the controls inspector beside the shared preview.",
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
            summary: "Places the Inspector and navigation rail on the left or right side of the window.",
            searchTerms: ["layout", "side", "left", "right", "inspector", "rail", "bias", "handedness"],
            kind: .choice([
                SettingChoice(value: LayoutSide.left.rawValue, title: "Left", summary: "Rail and Inspector on the left, preview on the right."),
                SettingChoice(value: LayoutSide.right.rawValue, title: "Right", summary: "Preview on the left, Inspector and rail on the right."),
            ]),
            defaultValue: .string(LayoutSide.left.rawValue),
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
            key: ExpandPreviewChoice.settingKey,
            section: .appearance,
            order: 132,
            title: "Expand Preview hides",
            summary: "Chooses what Expand Preview hides to make room for the picture.",
            searchTerms: ["expand", "preview", "hide", "inspector", "timeline", "media strip", "media tray", "selector", "layout", "room"],
            kind: .choice(ExpandPreviewChoice.settingChoices),
            defaultValue: .string(ExpandPreviewChoice.standard.rawValue)
        ),
        SettingDescriptor(
            key: MediaOpeningZoom.settingKey,
            section: .appearance,
            order: 134,
            title: "Media opens at",
            summary: "Chooses how large a photo or video first appears in the preview, and what Fit does. Exports aren’t affected.",
            searchTerms: ["zoom", "fit", "actual size", "100%", "enlarge", "small", "preview", "viewer", "open", "pixels"],
            kind: .choice(MediaOpeningZoom.settingChoices),
            defaultValue: .string(MediaOpeningZoom.standard.rawValue)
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
            title: "Notify when long jobs finish",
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
            title: "Preview colour depth",
            summary: "How finely the preview shows colour, and whether it can show HDR. Exports don’t change.",
            searchTerms: ["viewer", "surface", "metal", "edr", "hdr", "sdr", "10bit", "8bit", "float"],
            kind: .choice([
                SettingChoice(value: "auto", title: "Automatic", summary: "Shows HDR files in HDR when the display can."),
                SettingChoice(value: "sdr", title: "16-Bit SDR", summary: "The finest colour, never brighter than SDR."),
                SettingChoice(value: "10bit", title: "10-Bit SDR", summary: "Fine colour, in half the memory of 16-bit."),
                SettingChoice(value: "8bit", title: "8-Bit SDR", summary: "Coarser colour, with faint noise added to keep skies smooth."),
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

    /// Resolves either a canonical `SettingSection` raw name (e.g. `appearance`, `models`, `keyboard`)
    /// or a visible Settings UI tab alias (e.g. `interface`, `ui`, `edit`, `plugins`, `on-device-models`,
    /// `ai-generation`, `shortcuts`, `keys`).
    public static func section(matchingAlias rawName: String) -> SettingSection? {
        let normalized = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
            .replacingOccurrences(of: " ", with: "-")
        if let exact = SettingSection(rawValue: normalized) {
            return exact
        }
        switch normalized {
        case "interface", "ui":
            return .appearance
        case "edit":
            return .editing
        case "plugins", "on-device-models", "on-device", "ml":
            return .models
        case "ai-generation", "cloud-ai", "cloud", "generation":
            return .ai
        case "shortcuts", "keys":
            return .keyboard
        default:
            return nil
        }
    }

    /// Canonical visible Settings UI tab ID (`interface`, `editing`, `models`, `ai`, `privacy`, `shortcuts`)
    /// shared by `LuttyApp`, `LuttyCLI`, and `PaletteIndex` so all surfaces agree on every setting key.
    public static func uiSectionID(forKey key: String, descriptor: SettingDescriptor? = nil) -> String {
        switch key {
        case "cache.preview.maxMB", "cache.mkv.maxMB":
            return "interface"
        case "cache.analysis.maxMB":
            return "models"
        case "tools.developerMode", "tools.ffmpegPath", "tools.ffprobePath":
            return "editing"
        // Beside the global recording cues it changes.
        case StopCueChoice.settingKey:
            return "shortcuts"
        default:
            break
        }
        if key.hasPrefix("general.") || key.hasPrefix("appearance.") || key.hasPrefix("interface.")
            || key.hasPrefix("camera.") {
            return "interface"
        }
        if key.hasPrefix("media.placeNames.") {
            return "privacy"
        }
        if key.hasPrefix("editing.") || key.hasPrefix("export.")
            || key.hasPrefix("timeline.") || key.hasPrefix("text.") {
            return "editing"
        }
        if key.hasPrefix("models.") {
            return "models"
        }
        if key.hasPrefix("ai.") {
            return "ai"
        }
        if key.hasPrefix("privacy.") {
            return "privacy"
        }
        if key.hasPrefix("keyboard.") || key.hasPrefix("shortcuts.") {
            return "shortcuts"
        }
        if key.hasPrefix("record.menuBar.") {
            return "interface"
        }
        let resolvedDescriptor = descriptor ?? byKey[key]
        switch resolvedDescriptor?.section {
        case .general, .appearance:
            return "interface"
        case .models:
            return "models"
        case .ai:
            return "ai"
        case .privacy:
            return "privacy"
        case .keyboard:
            return "shortcuts"
        case .editing, .media, .audio, .export, .record, .unify, .tools, .advanced, nil:
            return "editing"
        }
    }

    /// Display title for a visible Settings UI tab ID (`interface`, `editing`, `models`, `ai`, `privacy`, `shortcuts`).
    public static func uiSectionTitle(forID id: String) -> String {
        switch id {
        case "interface": "Interface"
        case "editing": "Editing"
        case "models": "On-Device Models"
        case "ai": "Cloud AI"
        case "privacy": "Privacy"
        case "shortcuts": "Shortcuts"
        default: id
        }
    }

    /// Returns descriptors belonging to a visible Settings UI tab ID (`interface`, `editing`, `models`,
    /// `ai`, `privacy`, `shortcuts`), or `nil` when `uiSectionID` is unknown.
    public static func descriptors(inUISection uiSectionID: String) -> [SettingDescriptor]? {
        let normalized = uiSectionID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "privacy":
            let direct = entries(in: .privacy)
            let privacy = privacyDescriptors
            var seen: Set<String> = []
            return (direct + privacy).filter { seen.insert($0.key).inserted }
        case "interface", "editing", "models", "ai", "shortcuts":
            return all
                .filter { Self.uiSectionID(forKey: $0.key, descriptor: $0) == normalized }
                .sorted { ($0.section.order, $0.order, $0.key) < ($1.section.order, $1.order, $1.key) }
        default:
            return nil
        }
    }

    /// Returns descriptors for a canonical `SettingSection` name or visible Settings UI tab alias,
    /// or `nil` when `sectionName` is unknown.
    public static func descriptors(matchingSectionName sectionName: String) -> [SettingDescriptor]? {
        let normalized = sectionName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
            .replacingOccurrences(of: " ", with: "-")
        if let exact = SettingSection(rawValue: normalized) {
            if exact == .privacy {
                return descriptors(inUISection: "privacy")
            }
            return entries(in: exact)
        }
        switch normalized {
        case "interface", "ui":
            return descriptors(inUISection: "interface")
        case "edit":
            return descriptors(inUISection: "editing")
        case "plugins", "on-device-models", "on-device", "ml":
            return descriptors(inUISection: "models")
        case "ai-generation", "cloud-ai", "cloud", "generation":
            return descriptors(inUISection: "ai")
        case "shortcuts", "keys":
            return descriptors(inUISection: "shortcuts")
        default:
            return nil
        }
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

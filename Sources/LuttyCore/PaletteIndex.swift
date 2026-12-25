import Foundation

/// Shared Help topic metadata indexed by the Command Palette, Help search, and CLI (Plan 93 UX-126).
public struct HelpTopic: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let summary: String
    public let keywords: [String]

    public init(id: String, title: String, summary: String, keywords: [String]) {
        self.id = id
        self.title = title
        self.summary = summary
        self.keywords = keywords
    }

    public static let allHelpTopics: [HelpTopic] = [
        HelpTopic(
            id: "media-library",
            title: "Media & Library",
            summary: "Open folders, browse files, filter, sort, group by date or place, and navigate the Media Tray.",
            keywords: ["media", "library", "folders", "browse", "filter", "sort", "group", "place names", "filmstrip"]
        ),
        HelpTopic(
            id: "culling",
            title: "Culling & Burst Review",
            summary: "Give the best photos five stars, reject the rest, settle bursts, look closely at the eyes, and compare with the best of a burst.",
            keywords: ["cull", "culling", "burst", "stacks", "pick", "stars", "rating", "reject", "flag", "face loupe", "triage"]
        ),
        HelpTopic(
            id: "styles-looks",
            title: "Styles & Looks",
            summary: "Apply stock or imported styles, layer LUTs, run Auto Adjust, match shots, and remember personal tweaks.",
            keywords: ["styles", "looks", "lut", "cube", "adjustments", "auto adjust", "auto style", "shot match", "recipes"]
        ),
        HelpTopic(
            id: "picture-crop",
            title: "Picture, Crop & Retouch",
            summary: "Frame with Auto Frame and crop presets, straighten, fix perspective, retouch dust spots, and stabilise video.",
            keywords: ["picture", "crop", "framing", "auto frame", "straighten", "perspective", "retouch", "stabilise", "stabilize"]
        ),
        HelpTopic(
            id: "smart-masks",
            title: "Smart Masks & Brushes",
            summary: "Isolate subjects, people, or brushed regions on style layers with on-device segmentation and tracking.",
            keywords: ["masks", "smart masks", "subject", "person", "brush", "segmentation", "tracking", "local adjustments"]
        ),
        HelpTopic(
            id: "depth-blur-haze",
            title: "Background Blur & Haze",
            summary: "Estimate on-device scene depth to add realistic focus blur, pick a focus point, and add haze.",
            keywords: ["depth", "blur", "bokeh", "focus", "haze", "lens blur", "depth map", "portrait"]
        ),
        HelpTopic(
            id: "audio-sound",
            title: "Audio & Sound",
            summary: "Shape tone with the equaliser, normalise loudness, isolate dialogue, reduce noise, and match audio across files.",
            keywords: ["audio", "sound", "equaliser", "equalizer", "loudness", "normalise", "voice isolation", "denoise", "rumble"]
        ),
        HelpTopic(
            id: "text-captions",
            title: "Text & Captions",
            summary: "Add titles, captions, watermarks, and timed text overlays with reusable presets.",
            keywords: ["text", "titles", "captions", "watermarks", "overlays", "subtitles", "typography"]
        ),
        HelpTopic(
            id: "export",
            title: "Export & Delivery",
            summary: "Export photos and videos with presets, multi-preset Export Sets, target file sizes, Photos handoff, and Post Notes.",
            keywords: ["export", "deliver", "presets", "export sets", "photos", "instagram", "youtube", "prores", "save frame"]
        ),
        HelpTopic(
            id: "unify-reels",
            title: "Reels",
            summary: "Combine selected photos and videos into a paced reel with templates, transitions, beat sync, and title cards.",
            keywords: ["unify", "reels", "montage", "template", "vibe", "slideshow", "beat sync", "before after", "storyboard"]
        ),
        HelpTopic(
            id: "batch",
            title: "Batch Edits & Export",
            summary: "Apply styles, recipes, or Enhance across many selected files and export carousels or folders in one pass.",
            keywords: ["batch", "bulk", "carousel", "multi file", "apply edits", "queue"]
        ),
        HelpTopic(
            id: "workflows-automation",
            title: "Workflows & Automation",
            summary: "Record repeatable multi-step workflows, build branching workflow graphs, and replay edits across libraries.",
            keywords: ["workflows", "automation", "macro", "record steps", "graph", "branching", "repeat"]
        ),
        HelpTopic(
            id: "ai-generation",
            title: "Cloud AI",
            summary: "Generate or Cloud Edit images and video using optional connected OpenRouter models with upfront cost review.",
            keywords: ["ai", "cloud ai", "cloud edit", "ai generation", "generation", "openrouter", "prompt", "reference", "cleanup", "clean up", "remote models"]
        ),
        HelpTopic(
            id: "record-stream",
            title: "Record & Stream",
            summary: "Capture camera, screen, and microphone takes or go On Air to video calls through a virtual display.",
            keywords: ["record", "capture", "stream", "on air", "virtual display", "screen recording", "camera", "takes"]
        ),
        HelpTopic(
            id: "composite",
            title: "Composite Layouts",
            summary: "Arrange live cameras, screens, and media into multicam presenter layouts and switch scenes on the fly.",
            keywords: ["composite", "multicam", "layout", "scenes", "presenter", "vision mixer", "regions"]
        ),
        HelpTopic(
            id: "settings-privacy",
            title: "Settings & Privacy",
            summary: "Configure interface layout, editing defaults, on-device model storage, network opt-ins, and macOS permissions.",
            keywords: ["settings", "preferences", "privacy", "network", "permissions", "models", "cache", "backup"]
        ),
        HelpTopic(
            id: "keyboard-shortcuts",
            title: "Shortcuts Guide",
            summary: "Browse, search, and customise keyboard shortcuts for navigation, culling, playback, timeline, and editing.",
            keywords: ["shortcuts guide", "keys", "keybindings", "hotkeys", "command palette", "reference"]
        ),
        HelpTopic(
            id: "last-tutorial-help",
            title: "Last Tutorial & Help",
            summary: "Resume your last interactive tutorial, browse guided walkthroughs, and share feedback or bug reports.",
            keywords: ["last tutorial", "tutorials", "walkthrough", "getting started", "feedback", "report bug", "support", "help"]
        ),
    ]
}

package struct PaletteEntry: Identifiable, Equatable, Sendable {
    package enum Kind: String, Sendable {
        case action, tab, style, recipe, exportPreset, textPreset, unifyStyle, control, setting, media, recentFolder
        case tutorial, helpTopic, whatsNew
    }

    package let id: String
    package let kind: Kind
    package let title: String
    package let keywords: [String]
    package let shortcutText: String?
    package let suggestedAction: String
    package let disabledReason: String?
    package let shortcutAction: ShortcutAction?
    package let settingKey: String?
    package let subtitle: String?
    /// A setting's value now, such as "On" or "Graphite".
    package let valueText: String?

    package var isEnabled: Bool { disabledReason == nil }

    package init(id: String, kind: Kind, title: String, keywords: [String] = [], shortcutText: String? = nil,
                 suggestedAction: String, disabledReason: String? = nil, shortcutAction: ShortcutAction? = nil,
                 settingKey: String? = nil, subtitle: String? = nil, valueText: String? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.keywords = keywords
        self.shortcutText = shortcutText
        self.suggestedAction = suggestedAction
        self.disabledReason = disabledReason
        self.shortcutAction = shortcutAction
        self.settingKey = settingKey
        self.subtitle = subtitle
        self.valueText = valueText
    }
}

package struct PaletteIndex: Sendable {
    package struct Usage: Sendable {
        package let lastUsed: Date?
        package let count: Int

        package init(lastUsed: Date? = nil, count: Int = 0) {
            self.lastUsed = lastUsed
            self.count = count
        }
    }

    /// What the palette lists first before anything is typed, after the person's own recent and frequent commands.
    package static let starterIDs = [
        "action:\(ShortcutAction.openFolder.rawValue)",
        "action:\(ShortcutAction.enhance.rawValue)",
        "action:\(ShortcutAction.quickExport.rawValue)",
        "action:\(ShortcutAction.undo.rawValue)",
        tourEntry.id,
    ]

    /// The first-run tour, which opens Help › Start Here.
    package static let tourEntry = PaletteEntry(
        id: "tutorial:tour",
        kind: .tutorial,
        title: "Take the 2-Minute Tour",
        keywords: ["tour", "start here", "getting started", "new", "learn", "help", "introduction"],
        suggestedAction: "Start Tour",
        subtitle: "Help › Start Here"
    )

    private let entries: [IndexedEntry]

    /// The first entry with a given ID wins. Supply entries in provider priority order.
    package init(entries: [PaletteEntry]) {
        var ids = Set<String>()
        self.entries = entries.compactMap { entry in
            guard ids.insert(entry.id).inserted else { return nil }
            return IndexedEntry(entry: entry, title: SearchText(entry.title), keywords: entry.keywords.map(SearchText.init))
        }
    }

    /// The caller supplies the same capability check it uses at execution time.
    /// The reason records availability when the entries were generated. `page` gives each command its name there.
    package static func shortcutEntries(profile: ShortcutProfile = ShortcutProfile(), page: String? = nil,
                                        disabledReason: (ShortcutAction) -> String? = { _ in nil }) -> [PaletteEntry] {
        ShortcutAction.allCases.map { action in
            let bindings = profile.bindings(for: action).map(\.display)
            return PaletteEntry(id: "action:\(action.rawValue)", kind: .action, title: action.title(onPage: page),
                                keywords: action.paletteKeywords,
                                shortcutText: bindings.isEmpty ? nil : bindings.joined(separator: ", "),
                                suggestedAction: "Run", disabledReason: disabledReason(action), shortcutAction: action)
        }
    }

    /// Registry-driven per-setting entries shared by the command palette, Settings search, and CLI (Plan 93 UX-126).
    package static func settingEntries(descriptors: [SettingDescriptor] = SettingsRegistry.all) -> [PaletteEntry] {
        descriptors.map { descriptor in
            let uiSectionID = SettingsRegistry.uiSectionID(forKey: descriptor.key, descriptor: descriptor)
            let uiSectionTitle = SettingsRegistry.uiSectionTitle(forID: uiSectionID)
            return PaletteEntry(
                id: "setting:\(descriptor.key)",
                kind: .setting,
                title: descriptor.title,
                keywords: descriptor.searchTerms + [descriptor.key, descriptor.summary, uiSectionTitle],
                suggestedAction: "Open Setting",
                settingKey: descriptor.key,
                subtitle: "Settings › \(uiSectionTitle)"
            )
        }
    }

    /// Canonical Help topics shared across the app's Command Palette, Help view, and headless CLI.
    package static var allHelpTopics: [HelpTopic] { HelpTopic.allHelpTopics }

    /// Help topic entries shared by the command palette, Help search, and CLI (Plan 93 UX-126).
    package static func helpTopicEntries(topics: [HelpTopic] = HelpTopic.allHelpTopics) -> [PaletteEntry] {
        topics.map { topic in
            PaletteEntry(
                id: "help:\(topic.id)",
                kind: .helpTopic,
                title: topic.title,
                keywords: [topic.summary, "help", "topic", "guide"] + topic.keywords,
                suggestedAction: "Open Help",
                subtitle: "Help"
            )
        }
    }

    /// Registry-driven tutorial entries shared by the command palette and Help search (Plan 93 UX-126, Plan 98 UX-128).
    package static func tutorialEntries(guides: [TutorialGuide] = TutorialGuide.allCases) -> [PaletteEntry] {
        guides.map { guide in
            var keywords = [
                guide.rawValue,
                guide.subtitle,
                guide.group.rawValue,
                guide.group.title,
                guide.durationAndStepLabel,
                "tutorial",
                "guide",
                "learn",
            ]
            switch guide {
            case .stabilise:
                keywords.append("stabilize")
            case .smartMasks:
                keywords.append(contentsOf: ["smart mask", "smart masks", "subject", "mask", "foreground", "background", "invert"])
            case .depth:
                keywords.append(contentsOf: ["depth", "blur", "haze", "bokeh", "focus", "lens blur", "portrait"])
            case .frameFX:
                keywords.append(contentsOf: ["frame processing", "motion blur", "super resolution", "upscale", "4k", "optical flow", "temporal denoise", "preview 2s"])
            // MEDIA, PROJECTS & EXPORT tutorials
            case .projects:
                keywords.append(contentsOf: ["project", "projects", "luttyproj", "project hub", "save project", "open project", "recent projects", "new project"])
            case .copyEdits:
                keywords.append(contentsOf: ["copy edits", "paste edits", "copy paste", "sync edits", "apply edits to", "same look", "match settings"])
            case .findSimilar:
                keywords.append(contentsOf: ["find similar", "similar", "search", "visual search", "look alike", "duplicates", "vision"])
            case .enhance:
                keywords.append(contentsOf: ["enhance", "auto", "auto correct", "one click", "fix photo", "auto enhance", "magic"])
            case .exportSets:
                keywords.append(contentsOf: ["export set", "export sets", "multiple formats", "deliverables", "reel", "youtube", "poster frame", "social"])
            // STYLES & TOUCHUP tutorials
            case .touchUp:
                keywords.append(contentsOf: ["touchup", "touch up", "retouch", "heal", "spot heal", "blemish", "dust", "clone", "before after", "compare"])
            case .localBrush:
                keywords.append(contentsOf: ["brush", "brush mask", "local adjustment", "local mask", "dodge", "brighten", "paint", "exposure"])
            case .stackLooks:
                keywords.append(contentsOf: ["stack", "stack looks", "lut", "luts", "multiple styles", "layer styles", "strength", "active looks"])
            // VIDEO, AUDIO & TEXT tutorials
            case .audioCleanup:
                keywords.append(contentsOf: ["audio", "sound", "noise", "denoise", "noise reduction", "rumble", "wind", "loudness", "normalise", "normalize", "lufs"])
            case .addTitle:
                keywords.append(contentsOf: ["text", "title", "titles", "caption", "overlay", "lower third", "words", "opening title"])
            case .videoFX:
                keywords.append(contentsOf: ["video fx", "effects", "effect", "light leak", "glitch", "vhs", "camera shake", "zoom pulse", "intensity"])
            // PICTURE tutorials (round 2)
            case .adjustPhoto:
                keywords.append(contentsOf: ["auto adjust", "adjustments", "exposure", "highlights", "shadows", "warmth", "temperature", "white balance", "saturation", "light", "colour", "color", "before after"])
            case .customStyle:
                keywords.append(contentsOf: ["custom style", "save style", "my style", "preset", "save preset", "reuse", "style library"])
            case .straightenLens:
                keywords.append(contentsOf: ["straighten", "level", "horizon", "tilt", "perspective", "keystone", "lens correction", "distortion", "vignetting", "fringing", "chromatic aberration"])
            // VIDEO tutorials (round 2)
            case .transitions:
                keywords.append(contentsOf: ["transition", "transitions", "dissolve", "cross dissolve", "crossfade", "fade", "dip to black", "wipe", "cut"])
            case .clipMotion:
                keywords.append(contentsOf: ["clip motion", "ken burns", "push in", "zoom in", "pan", "keyframe", "keyframes", "animate", "motion"])
            case .moments:
                keywords.append(contentsOf: ["moments", "moment", "highlights", "best bits", "keep only moments", "add moment", "trim to highlights"])
            default:
                break
            }
            return PaletteEntry(
                id: "tutorial:\(guide.rawValue)",
                kind: .tutorial,
                title: guide.title,
                keywords: keywords,
                suggestedAction: "Start Tutorial",
                subtitle: "\(guide.group.title) · \(guide.durationAndStepLabel)"
            )
        }
    }

    /// Palette entry for resuming a paused or interrupted tutorial at its saved step (Plan 98 UX-128).
    package static func resumeTutorialEntry(guide: TutorialGuide, stepIndex: Int) -> PaletteEntry {
        let clampedIndex = max(0, min(stepIndex, max(0, guide.steps.count - 1)))
        return PaletteEntry(
            id: "tutorial:resume:\(guide.rawValue)",
            kind: .tutorial,
            title: "Resume: \(guide.title), step \(clampedIndex + 1)",
            keywords: [
                "resume",
                "continue",
                "tutorial",
                guide.rawValue,
                guide.title,
                guide.group.title,
            ],
            suggestedAction: "Resume Tutorial",
            subtitle: "Resume Tutorial"
        )
    }

    /// Changelog What's New entries shared by the command palette and Help/Updates search (Plan 93 UX-126).
    package static func whatsNewEntries(releases: [ReleaseEntry] = ReleaseChangelog.loadDefault().releases) -> [PaletteEntry] {
        releases.flatMap { release in
            release.changes.enumerated().map { index, change in
                let trimmedTitle = change.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (trimmedTitle?.isEmpty == false) ? trimmedTitle! : change.summary
                var keywords = [release.version]
                if trimmedTitle?.isEmpty == false {
                    keywords.append(change.summary)
                }
                keywords.append(contentsOf: ["whats new", "updates", "release"])
                return PaletteEntry(
                    id: "whatsNew:\(release.version):\(index)",
                    kind: .whatsNew,
                    title: title,
                    keywords: keywords,
                    suggestedAction: "View Update",
                    subtitle: release.version
                )
            }
        }
    }

    /// Searches setting descriptors through the shared `PaletteIndex` matcher so App Settings search and
    /// `lutty-cli settings list --search` always return identical ordered results.
    package static func searchSettings(
        _ query: String,
        descriptors: [SettingDescriptor] = SettingsRegistry.all
    ) -> [SettingDescriptor] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return descriptors.sorted { ($0.section.order, $0.order, $0.key) < ($1.section.order, $1.order, $1.key) }
        }
        let byKey = Dictionary(descriptors.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        return PaletteIndex(entries: settingEntries(descriptors: descriptors))
            .search(trimmed)
            .compactMap { $0.settingKey.flatMap { byKey[$0] } }
    }

    /// Search includes disabled entries. Matching and title ties use the first 512 Unicode scalars of each field.
    /// Overlong queries and nonpositive limits return no results.
    package func search(_ query: String, usage: [String: Usage] = [:], limit: Int = .max) -> [PaletteEntry] {
        guard limit > 0 else { return [] }
        let (query, truncated) = SearchText.normalized(query)
        guard !truncated else { return [] }

        let ranked = entries.compactMap { entry -> (entry: IndexedEntry, match: Match, usage: Usage)? in
            guard let match = query.isEmpty ? .unfiltered : entry.match(query) else { return nil }
            return (entry, match, usage[entry.entry.id] ?? Usage())
        }.sorted { lhs, rhs in
            if lhs.match != rhs.match { return lhs.match.rawValue < rhs.match.rawValue }
            switch (lhs.usage.lastUsed, rhs.usage.lastUsed) {
            case let (left?, right?) where left != right: return left > right
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            if lhs.usage.count != rhs.usage.count { return lhs.usage.count > rhs.usage.count }
            if lhs.entry.title.value != rhs.entry.title.value { return lhs.entry.title.value < rhs.entry.title.value }
            return lhs.entry.entry.id < rhs.entry.entry.id
        }
        return ranked.prefix(limit).map { $0.entry.entry }
    }

    private enum Match: Int {
        case exactTitle, titlePrefix, wordStart, fuzzy, unfiltered
    }

    private struct IndexedEntry: Sendable {
        let entry: PaletteEntry
        let title: SearchText
        let keywords: [SearchText]

        func match(_ query: String) -> Match? {
            if !title.truncated, title.value == query { return .exactTitle }
            if title.value.hasPrefix(query) { return .titlePrefix }
            if title.matchesWordStart(query) { return .wordStart }

            var fuzzy = PaletteIndex.isSubsequence(query, of: title.value)
            for keyword in keywords {
                let isProse = keyword.wordCount > 4
                if keyword.value.hasPrefix(query) || keyword.matchesWordStart(query, includeInitials: !isProse) {
                    return .wordStart
                }
                if !isProse, !fuzzy {
                    fuzzy = PaletteIndex.isSubsequence(query, of: keyword.value)
                }
            }
            return fuzzy ? .fuzzy : nil
        }
    }

    private struct SearchText: Sendable {
        private static let scalarLimit = 512
        private static let searchLocale = Locale(identifier: "en_US_POSIX")

        let value: String
        let truncated: Bool
        private let wordStarts: [String.Index]

        init(_ source: String) {
            let (value, truncated) = Self.normalized(source)
            self.value = value
            self.truncated = truncated
            var starts: [String.Index] = []
            var startsWord = true
            for index in value.indices {
                let character = value[index]
                let separatesWords = character.isWhitespace || character.isPunctuation
                if startsWord && !separatesWords { starts.append(index) }
                startsWord = separatesWords
            }
            wordStarts = starts
        }

        static func normalized(_ source: String) -> (String, truncated: Bool) {
            // Bound the input before folding, even if one grapheme spans many scalars.
            let scalars = source.unicodeScalars
            let end = scalars.index(scalars.startIndex, offsetBy: scalarLimit, limitedBy: scalars.endIndex)
                ?? scalars.endIndex
            let folded = String(scalars[..<end]).folding(options: [.caseInsensitive, .diacriticInsensitive],
                                                         locale: searchLocale)
            return (folded.split(whereSeparator: \.isWhitespace).joined(separator: " "), end != scalars.endIndex)
        }

        var wordCount: Int { wordStarts.count }

        func matchesWordStart(_ query: String, includeInitials: Bool = true) -> Bool {
            wordStarts.contains { value[$0...].hasPrefix(query) }
                || (includeInitials && PaletteIndex.isSubsequence(query, of: wordStarts.lazy.map { value[$0] }))
        }
    }

    private static func isSubsequence(_ query: String, of text: some Sequence<Character>) -> Bool {
        var pending = query.makeIterator()
        guard var next = pending.next() else { return true }
        for character in text where character == next {
            guard let following = pending.next() else { return true }
            next = following
        }
        return false
    }
}

package extension ShortcutAction {
    var paletteKeywords: [String] {
        let aliases: [String] = switch self {
        // Navigation
        case .openFolder: ["browse", "directory", "load folder"]
        case .newProject: ["create project", "hub", "home", "switch project"]
        case .openProject: ["luttyproj", "existing project", "composite json"]
        case .saveProject: ["save", "luttyproj", "write project"]
        case .saveProjectAs: ["save copy", "save a copy", "luttyproj"]
        case .closeProject: ["return to hub", "leave project", "home"]
        case .projectSettings: ["rename project", "customise tabs", "project type", "storage"]
        case .importMedia: ["import", "add files", "open media"]
        case .importStyles: ["look", "LUT", "cube"]
        case .mediaTab: ["library", "browser", "files tab"]
        case .stylesTab: ["looks", "color grade", "adjustments"]
        case .pictureTab: ["picture", "go to picture", "framing", "geometry", "crop tab", "crop", "touchup", "retouch"]
        case .videoTab: ["edit tab", "timeline tab", "cuts tab", "transitions"]
        case .audioTab: ["sound", "equalizer", "loudness"]
        case .textTab: ["titles", "captions", "overlays"]
        case .exportTab: ["render", "deliver", "save output"]
        case .unifyTab: ["unify", "compose", "montage", "auto edit", "template"]
        case .batchTab: ["bulk", "multi file", "queue"]
        case .settingsTab: ["preferences", "options", "config"]
        case .openCamera: ["sony", "a7c", "iphone", "photos", "connect", "card", "shoot", "tether", "whatsapp", "instagram", "usb"]
        case .styleAndSend: ["finish", "five stars", "picks", "looks", "crop all", "export picks", "share photos", "instagram", "whatsapp"]
        case .openModels: ["models", "plugins", "downloads", "core ml", "on-device", "ml"]
        case .helpTab: ["tutorials", "guide", "learn", "feedback"]
        case .updatesTab: ["changelog", "release notes", "what's new"]
        case .generationTab: ["ai", "openrouter", "generate"]
        case .automationTab: ["automation", "batch workflow", "macro", "repeat"]
        case .firstPage, .secondPage, .thirdPage: ["page", "section", "sub tab"]
        case .showShortcuts: ["shortcuts", "keys", "cheat sheet", "keyboard", "hotkeys"]
        case .commandPalette: ["quick open", "find command", "launcher"]
        case .toggleInspector: ["sidebar", "right panel", "inspector visibility", "properties panel"]
        case .resetUI: ["reset layout", "default layout", "restore panels", "interface"]
        case .recordTab: ["capture", "screen recording", "studio"]

        // Media & Cull
        case .previousMedia: ["prev file", "prior item", "earlier clip"]
        case .nextMedia: ["following file", "advance item", "later clip"]
        case .extendPreviousMedia: ["shift select previous", "range back", "multi select previous"]
        case .extendNextMedia: ["shift select next", "range forward", "multi select next"]
        case .openInPicture: ["edit framing", "jump to picture", "open crop", "open selected media in picture"]
        case .focusSearch: ["find", "filter box", "search field"]
        case .findSimilar: ["visual similarity", "similar photos", "matching shots"]
        case .selectVisible: ["select shown", "select all shown", "select filtered", "highlight visible"]
        case .clearSelection: ["clear selection", "deselect all", "unselect", "empty selection"]
        case .markPick: ["pick", "star", "rate", "keep", "approve"]
        case .markReject: ["flag reject", "discard", "trash flag"]
        case .clearMark: ["unflag", "unmark", "no stars", "remove stars"]
        case .toggleCullMode: ["culling", "review mode", "triage"]
        case .toggleGroupStacks: ["burst stacks", "collapse groups", "stack bursts"]
        case .toggleFaceLoupe: ["eye zoom", "face check", "focus loupe"]
        case .toggleCullOverlay: ["quality hud", "problem label", "cull badges"]
        case .compareGroupBest: ["side by side best", "two up", "best shot"]
        case .previousInGroup: ["prev burst shot", "prior in stack", "previous take"]
        case .nextInGroup: ["next burst shot", "following in stack", "next take"]
        case .cullPicks: ["picks", "cull pile", "starred"]
        case .cullReview: ["unreviewed", "cull pile", "undecided"]
        case .cullAll: ["everything", "cull pile"]
        case .toggleFiveStars: ["star", "pick and stay", "rate"]
        case .closeLook: ["zoom to eyes", "check focus", "loupe"]
        case .enhance: ["auto fix", "one press", "quick improve"]
        case .cycleMediaSelector: ["tray size", "filmstrip grid", "selector view"]
        case .toggleMediaSelector: ["hide tray", "show filmstrip", "media strip"]
        case .quickLookOriginal: ["preview original", "unmodified", "source quick look"]

        // Viewer & Playback
        case .playPause: ["transport", "playback", "resume"]
        case .stop: ["halt", "pause playback", "k shuttle"]
        case .previousFrame: ["step back", "back frame", "nudge frame left"]
        case .nextFrame: ["step forward", "advance frame", "nudge frame right"]
        case .slower: ["decrease speed", "slow motion", "half speed"]
        case .faster: ["increase speed", "speed up", "double speed"]
        case .shuttleReverse: ["j shuttle", "rewind", "backward play"]
        case .shuttleForward: ["l shuttle", "forward play", "play ahead"]
        case .fastReverse: ["fast rewind", "quick backward", "shift j"]
        case .fastForward: ["fast ahead", "quick forward", "shift l"]
        case .goToStart: ["home", "beginning", "rewind to start", "first frame"]
        case .goToEnd: ["last frame", "finish", "jump to end"]
        case .previousEdit: ["previous edit", "previous shot", "jump back a cut"]
        case .nextEdit: ["next edit", "next shot", "jump forward a cut"]
        case .backTenFrames: ["step back ten", "jump back", "rewind ten frames"]
        case .forwardTenFrames: ["step forward ten", "jump ahead", "advance ten frames"]
        case .expandPreview: ["larger preview", "bigger picture", "hide panels", "more room"]
        case .fullScreenPreview: ["fullscreen", "fill the screen", "presentation"]
        case .zoomFit: ["zoom to fit", "fit screen", "fit window", "reset zoom"]
        case .zoomActual: ["100%", "one to one", "native pixels"]
        case .toggleZoom: ["magnify", "switch zoom", "zoom fit actual"]
        case .compareCreative: ["compare styles", "before after", "original grade", "hold compare"]
        case .compareNormalized: ["log raw", "bypass input", "source compare"]
        case .toggleSafeZoneGuide: ["safe zone", "instagram", "reel", "story", "overlay", "guide", "grid crop"]
        case .toggleProfileGrid: ["profile grid", "instagram grid", "3:4", "multi preview"]

        // Timeline & Moments
        case .split: ["cut", "slice", "razor"]
        case .freezeFrame: ["hold frame", "still hold", "pause frame"]
        case .openSegmentSpeed: ["speed", "slow motion", "ramp", "retime", "conform", "segment speed"]
        case .resetSegmentSpeed: ["speed", "1x", "normal speed", "reset retime", "reset segment speed", "segment speed"]
        case .detectShots: ["scene cut", "auto cuts", "find shots"]
        case .trimStartToPlayhead: ["top", "trim in", "cut before playhead", "trim head"]
        case .trimEndToPlayhead: ["tail", "trim out", "cut after playhead", "trim tail"]
        case .trimStartEarlier: ["nudge in point earlier", "extend start", "trim start left"]
        case .trimStartLater: ["nudge in point later", "shorten start", "trim start right"]
        case .trimEndEarlier: ["nudge out point earlier", "shorten end", "trim end left"]
        case .trimEndLater: ["nudge out point later", "extend end", "trim end right"]
        case .toggleSnapping: ["snap", "magnetic snapping", "magnet", "snap to cuts"]
        case .timelineZoomIn: ["magnify timeline", "nle zoom in", "ruler closer"]
        case .timelineZoomOut: ["shrink timeline", "nle zoom out", "ruler wider"]
        case .timelineFit: ["show whole timeline", "reset timeline zoom", "nle fit"]
        case .deleteSection: ["delete shot", "remove segment", "cut section", "delete section"]
        case .rippleDelete: ["ripple delete", "auto shift", "ripple mode"]
        case .resetCuts: ["restore timeline", "clear splits", "uncut clip"]
        case .addMoment: ["mark moment", "bookmark time", "highlight clip"]
        case .findMoments: ["detect moments", "highlights", "auto moments", "interesting"]
        case .previousMoment: ["prev marker", "jump back moment", "earlier moment"]
        case .nextMoment: ["following marker", "jump forward moment", "later moment"]
        case .keepMoment: ["accept moment", "approve moment", "save moment"]
        case .dismissMoment: ["hide moment", "remove marker", "reject moment"]
        case .keepOnlyMoments: ["cut to moments", "trim to highlights", "extract moments"]
        case .toggleTimelineLanes: ["hide lanes", "show video track", "audio lane"]

        // Picture & Geometry & Retouch
        case .crop: ["framing", "reframe", "crop box"]
        case .commitCrop: ["apply framing", "accept crop", "confirm crop"]
        case .cancelCrop: ["discard crop", "exit crop", "abort framing"]
        case .cropLeft: ["pan crop left", "shift frame left", "move box left"]
        case .cropRight: ["pan crop right", "shift frame right", "move box right"]
        case .cropUp: ["pan crop up", "shift frame up", "move box up"]
        case .cropDown: ["pan crop down", "shift frame down", "move box down"]
        case .nudgeLeft: ["big crop left", "shift left 10", "fast move left"]
        case .nudgeRight: ["big crop right", "shift right 10", "fast move right"]
        case .nudgeUp: ["big crop up", "shift up 10", "fast move up"]
        case .nudgeDown: ["big crop down", "shift down 10", "fast move down"]
        case .retouch: ["heal", "blemish", "spot removal"]
        case .nextRetouchSource: ["alternate patch", "cycle source", "sample spot"]
        case .smallerRetouchBrush: ["shrink brush", "narrow spot", "decrease radius"]
        case .largerRetouchBrush: ["grow brush", "widen spot", "increase radius"]
        case .retouchSofterBrush: ["softer brush", "more feather", "decrease hardness"]
        case .retouchHarderBrush: ["harder brush", "less feather", "increase hardness"]
        case .toggleRetouchAligned: ["aligned sampling", "lock donor offset", "clone alignment"]
        case .retouchFindDust: ["sensor dust", "auto dust", "detect specks"]
        case .nextRetouchTool: ["cycle retouch brush", "switch retouch tool", "heal clone dodge"]
        case .rotateLeft: ["turn counter clockwise", "90 left", "rotate ccw"]
        case .rotateRight: ["turn clockwise", "90 right", "rotate cw"]
        case .flipHorizontal: ["mirror horizontal", "mirror left right", "flip x"]
        case .flipVertical: ["mirror vertical", "upside down", "flip y"]
        case .resetGeometry: ["clear transforms", "reset rotation", "restore geometry"]
        case .autoFrame: ["reframe", "smart crop", "auto level"]
        case .resetPicture: ["clear adjustments", "neutral tone", "zero sliders"]
        case .toggleStabilisation: ["stabilise", "stabilize", "shake", "smooth", "tripod", "rolling shutter"]
        case .pickFocusPoint: ["depth", "focus", "lens blur", "bokeh", "refocus"]
        case .toggleDepthOverlay: ["depth", "heatmap", "focus band", "depth map", "overlay"]
        case .previewFrameEffects: ["frame fx", "preview 2s", "motion blur", "temporal denoise", "optical flow"]
        case .toggleFrameEffectsPreview: ["live frame fx", "paused frame", "motion blur", "temporal denoise"]

        // Styles
        case .toggleStyle: ["disable style", "mute layer", "hide look", "toggle style"]
        case .toggleBrush: ["paint mask", "style brush", "local brush"]
        case .undoStroke: ["revert paint", "remove brushstroke", "undo mask"]
        case .moveStyleUp: ["raise layer", "reorder up", "bring forward"]
        case .moveStyleDown: ["lower layer", "reorder down", "send backward"]
        case .matchToReference: ["shot match", "color match", "match look"]
        case .toggleMatchReference: ["compare reference", "match split", "reference preview"]
        case .toggleMaskOverlay: ["show mask", "mask preview", "matte overlay", "rubylith"]
        case .invertMask: ["flip mask", "reverse mask", "outside mask"]
        case .findObjects: ["detect objects", "object mask", "track object", "find objects"]
        case .toggleStickyBrush: ["sticky object", "object brush", "smart brush", "magnet brush"]
        case .correctObjectTrack: ["fix track", "correct track", "object correction", "re-anchor object"]

        // Text
        case .addTitle: ["title card", "heading", "opening title"]
        case .addText: ["caption", "subtitle", "text overlay"]
        case .addWatermark: ["logo stamp", "copyright", "signature"]
        case .deleteOverlay: ["remove text", "delete title", "trash overlay"]

        // Delivery
        case .quickExport: ["instant export", "repeat export", "last preset"]
        case .copyForWhatsApp: ["whatsapp", "copy", "chat", "send", "share", "paste", "export"]
        case .applyBatch: ["apply to selected", "batch apply", "run batch", "enhance batch"]
        case .exportBatch: ["export selection", "bulk render", "batch deliver"]
        case .exportCollection: ["collection", "contact sheet", "save collection", "pictures"]
        case .grabFrame: ["still", "snapshot", "grab frame", "export frame"]
        case .copyFrame: ["clipboard frame", "copy still", "screenshot"]
        case .revealOutput: ["Finder", "output folder", "show export"]
        case .setReelCover: ["reel cover", "thumbnail", "poster", "instagram", "grid offset"]
        case .copyCaption: ["caption", "alt text", "post notes", "instagram", "clipboard"]
        case .shareLastExport: ["airdrop", "share", "export", "iphone", "handoff", "photos album"]

        // History & Clipboard
        case .undo: ["revert", "step back", "cancel last"]
        case .redo: ["reapply", "step forward", "restore undone"]
        case .showHistory: ["edit log", "journal", "audit trail"]
        case .resetEdits: ["clear all edits", "revert original", "start over"]
        case .copyEdits: ["copy grade", "copy settings", "copy adjustments"]
        case .pasteEdits: ["apply copied", "paste grade", "paste settings"]
        case .pasteEditsSpecial: ["selective paste", "choose groups", "paste options"]
        case .sameAsPrevious: ["match previous", "repeat last edit", "copy prior"]

        // AI Generation
        case .focusGenerationPrompt: ["prompt box", "write prompt", "ai input"]
        case .addGenerationReference: ["attach reference", "use as reference", "seed image", "add selected media as reference"]
        case .reviewGeneration: ["cost estimate", "quote", "check price"]

        // Record & Composite
        case .startRecording: ["begin capture", "stop recording", "rec toggle"]
        case .recordCaptureTab: ["camera screen", "capture subtab", "recording source"]
        case .recordCompositeTab: ["multicam", "vision mixer", "layout mixer"]
        case .recordStreamTab: ["broadcast", "live stream", "rtmp"]
        case .compositeLayout1: ["scene 1", "mixer layout 1", "preset 1"]
        case .compositeLayout2: ["scene 2", "mixer layout 2", "preset 2"]
        case .compositeLayout3: ["scene 3", "mixer layout 3", "preset 3"]
        case .compositeLayout4: ["scene 4", "mixer layout 4", "preset 4"]
        case .compositeLayout5: ["scene 5", "mixer layout 5", "preset 5"]
        case .compositeLayout6: ["scene 6", "mixer layout 6", "preset 6"]
        case .compositeLayout7: ["scene 7", "mixer layout 7", "preset 7"]
        case .compositeLayout8: ["scene 8", "mixer layout 8", "preset 8"]
        case .compositeLayout9: ["scene 9", "mixer layout 9", "preset 9"]
        case .compositeNextFocus: ["cycle speaker", "switch active source", "next camera"]
        case .compositeCutScene: ["switch scene", "cut transition", "live cut"]
        case .addSelectionToComposite: ["compose selected", "send to composite", "import to composite", "add selected media to composite"]
        case .returnToComposite: ["return to composite", "composite stage", "back to studio"]
        case .switchTrayToTakes: ["session takes", "recorded takes", "takes filter"]
        case .quickCaptureLast: ["quick capture", "til stop", "last sources", "menu bar record"]
        case .quickCaptureDesktop: ["screen capture", "main display", "desktop capture", "capture screen"]
        case .quickCaptureAllSources: ["all inputs", "camera screen mic", "multicam capture", "full studio capture"]
        case .quickCaptureWindow: ["active window", "front window", "window capture", "app window"]
        case .toggleRecordMicrophoneMute: ["mute mic", "silence microphone", "mic mute toggle", "unmute microphone"]
        }
        return aliases + [rawValue, group.rawValue]
    }
}

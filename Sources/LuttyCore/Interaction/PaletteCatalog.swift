import Foundation

/// Shared command-palette entry construction and search over `PaletteIndex` for both `LuttyApp` and `LuttyCLI`.
package struct PaletteCatalog: Sendable {
    package struct TabDescriptor: Equatable, Sendable {
        package let pageName: String
        package let title: String
        package let keywords: [String]
        package let shortcutText: String?
        package let disabledReason: String?
        package let shortcutAction: ShortcutAction?

        package init(
            pageName: String,
            title: String,
            keywords: [String] = [],
            shortcutText: String? = nil,
            disabledReason: String? = nil,
            shortcutAction: ShortcutAction? = nil
        ) {
            self.pageName = pageName
            self.title = title
            self.keywords = keywords
            self.shortcutText = shortcutText
            self.disabledReason = disabledReason
            self.shortcutAction = shortcutAction
        }
    }

    package struct StyleDescriptor: Equatable, Sendable {
        package let token: String
        package let title: String
        package let keywords: [String]
        package let disabledReason: String?

        package init(token: String, title: String, keywords: [String] = [], disabledReason: String? = nil) {
            self.token = token
            self.title = title
            self.keywords = keywords
            self.disabledReason = disabledReason
        }
    }

    package struct MediaDescriptor: Equatable, Sendable {
        package let path: String
        package let title: String
        package let keywords: [String]
        package let disabledReason: String?

        package init(path: String, title: String, keywords: [String] = [], disabledReason: String? = nil) {
            self.path = path
            self.title = title
            self.keywords = keywords
            self.disabledReason = disabledReason
        }

        package init(url: URL, folder: URL? = nil, disabledReason: String? = nil) {
            let parent = url.deletingLastPathComponent()
            let keywords: [String] = if let folder, parent.path != folder.path,
                                        parent.path.hasPrefix(folder.path.hasSuffix("/") ? folder.path : folder.path + "/") {
                [parent.lastPathComponent]
            } else {
                []
            }
            self.init(path: url.path, title: url.lastPathComponent, keywords: keywords, disabledReason: disabledReason)
        }
    }

    package struct FolderDescriptor: Equatable, Sendable {
        package let idPrefix: String
        package let path: String
        package let title: String
        package let keywords: [String]
        package let disabledReason: String?

        package init(
            idPrefix: String = "folder",
            path: String,
            title: String,
            keywords: [String] = [],
            disabledReason: String? = nil
        ) {
            self.idPrefix = idPrefix
            self.path = path
            self.title = title
            self.keywords = keywords
            self.disabledReason = disabledReason
        }
    }

    package struct PresetDescriptor: Equatable, Sendable {
        package let idPrefix: String
        package let id: String
        package let title: String
        package let keywords: [String]
        package let suggestedAction: String
        package let disabledReason: String?

        package init(
            idPrefix: String = "export",
            id: String,
            title: String,
            keywords: [String] = [],
            suggestedAction: String = "Export",
            disabledReason: String? = nil
        ) {
            self.idPrefix = idPrefix
            self.id = id
            self.title = title
            self.keywords = keywords
            self.suggestedAction = suggestedAction
            self.disabledReason = disabledReason
        }
    }

    package struct TextPresetDescriptor: Equatable, Sendable {
        package let idPrefix: String
        package let id: String
        package let title: String
        package let keywords: [String]
        package let disabledReason: String?

        package init(
            idPrefix: String = "text",
            id: String,
            title: String,
            keywords: [String] = [],
            disabledReason: String? = nil
        ) {
            self.idPrefix = idPrefix
            self.id = id
            self.title = title
            self.keywords = keywords
            self.disabledReason = disabledReason
        }
    }

    package struct RecipeDescriptor: Equatable, Sendable {
        package let id: UUID
        package let name: String
        package let groupTitles: [String]
        package let disabledReason: String?

        package init(id: UUID, name: String, groupTitles: [String], disabledReason: String? = nil) {
            self.id = id
            self.name = name
            self.groupTitles = groupTitles
            self.disabledReason = disabledReason
        }
    }

    package struct UnifyStyleDescriptor: Equatable, Sendable {
        package let rawValue: String
        package let title: String
        package let disabledReason: String?

        package init(rawValue: String, title: String, disabledReason: String? = nil) {
            self.rawValue = rawValue
            self.title = title
            self.disabledReason = disabledReason
        }
    }

    package struct CLIInputs: Sendable {
        package let context: ShortcutContext
        package let shortcuts: ShortcutProfile
        package let importedStyles: [StyleDescriptor]
        package let mediaPaths: [String]
        package let recentFolders: [String]
        package let exportPresets: [PresetDescriptor]
        package let hasFolder: Bool

        package init(
            context: ShortcutContext,
            shortcuts: ShortcutProfile = ShortcutProfile(),
            importedStyles: [StyleDescriptor] = [],
            mediaPaths: [String] = [],
            recentFolders: [String] = [],
            exportPresets: [PresetDescriptor] = [],
            hasFolder: Bool = false
        ) {
            self.context = context
            self.shortcuts = shortcuts
            self.importedStyles = importedStyles
            self.mediaPaths = mediaPaths
            self.recentFolders = recentFolders
            self.exportPresets = exportPresets
            self.hasFolder = hasFolder
        }
    }

    // MARK: - Single-entry & provider builders

    package static func shortcutEntries(
        profile: ShortcutProfile = ShortcutProfile(),
        disabledReason: (ShortcutAction) -> String? = { _ in nil }
    ) -> [PaletteEntry] {
        PaletteIndex.shortcutEntries(profile: profile, disabledReason: disabledReason)
    }

    package static func tabEntry(_ descriptor: TabDescriptor) -> PaletteEntry {
        PaletteEntry(
            id: "tab:\(descriptor.pageName)",
            kind: .tab,
            title: descriptor.title,
            keywords: descriptor.keywords,
            shortcutText: descriptor.shortcutText,
            suggestedAction: "Open",
            disabledReason: descriptor.disabledReason,
            shortcutAction: descriptor.shortcutAction
        )
    }

    package static func tabEntries(_ descriptors: [TabDescriptor]) -> [PaletteEntry] {
        descriptors.map(tabEntry)
    }

    package static func controlEntries(
        hasSelection: Bool,
        isVideo: Bool,
        hasFolder: Bool = false,
        disabledReason: ((PaletteDestination) -> String?)? = nil
    ) -> [PaletteEntry] {
        PaletteDestination.allCases.map { destination in
            let base = destination.entry(hasSelection: hasSelection, isVideo: isVideo, hasFolder: hasFolder)
            guard let disabledReason else { return base }
            return PaletteEntry(
                id: base.id,
                kind: base.kind,
                title: base.title,
                keywords: base.keywords,
                shortcutText: base.shortcutText,
                suggestedAction: base.suggestedAction,
                disabledReason: disabledReason(destination),
                shortcutAction: base.shortcutAction
            )
        }
    }

    package static func styleEntry(_ descriptor: StyleDescriptor) -> PaletteEntry {
        PaletteEntry(
            id: "style:\(descriptor.token)",
            kind: .style,
            title: descriptor.title,
            keywords: descriptor.keywords,
            suggestedAction: "Apply",
            disabledReason: descriptor.disabledReason
        )
    }

    package static func styleEntries(_ descriptors: [StyleDescriptor]) -> [PaletteEntry] {
        descriptors.map(styleEntry)
    }

    package static func recipeEntry(_ descriptor: RecipeDescriptor) -> PaletteEntry {
        PaletteEntry(
            id: "recipe:\(descriptor.id.uuidString)",
            kind: .recipe,
            title: descriptor.name,
            keywords: ["recipe"] + descriptor.groupTitles,
            suggestedAction: "Apply",
            disabledReason: descriptor.disabledReason
        )
    }

    package static func recipeEntries(_ descriptors: [RecipeDescriptor]) -> [PaletteEntry] {
        descriptors.map(recipeEntry)
    }

    package static func exportPresetEntry(_ descriptor: PresetDescriptor) -> PaletteEntry {
        PaletteEntry(
            id: "\(descriptor.idPrefix):\(descriptor.id)",
            kind: .exportPreset,
            title: descriptor.title,
            keywords: descriptor.keywords,
            suggestedAction: descriptor.suggestedAction,
            disabledReason: descriptor.disabledReason
        )
    }

    package static func exportPresetEntries(_ descriptors: [PresetDescriptor]) -> [PaletteEntry] {
        descriptors.map(exportPresetEntry)
    }

    package static func textPresetEntry(_ descriptor: TextPresetDescriptor) -> PaletteEntry {
        PaletteEntry(
            id: "\(descriptor.idPrefix):\(descriptor.id)",
            kind: .textPreset,
            title: descriptor.title,
            keywords: descriptor.keywords,
            suggestedAction: "Add",
            disabledReason: descriptor.disabledReason
        )
    }

    package static func textPresetEntries(_ descriptors: [TextPresetDescriptor]) -> [PaletteEntry] {
        descriptors.map(textPresetEntry)
    }

    package static func unifyStyleEntry(_ descriptor: UnifyStyleDescriptor) -> PaletteEntry {
        PaletteEntry(
            id: "unify:\(descriptor.rawValue)",
            kind: .unifyStyle,
            title: descriptor.title,
            keywords: ["Unify", "reel", "vibe", "template"],
            suggestedAction: "Use",
            disabledReason: descriptor.disabledReason
        )
    }

    package static func unifyStyleEntries(_ descriptors: [UnifyStyleDescriptor]) -> [PaletteEntry] {
        descriptors.map(unifyStyleEntry)
    }

    package static func mediaEntry(_ descriptor: MediaDescriptor) -> PaletteEntry {
        PaletteEntry(
            id: "media:\(descriptor.path)",
            kind: .media,
            title: descriptor.title,
            keywords: descriptor.keywords,
            suggestedAction: "Select",
            disabledReason: descriptor.disabledReason
        )
    }

    package static func mediaEntries(_ descriptors: [MediaDescriptor]) -> [PaletteEntry] {
        descriptors.map(mediaEntry)
    }

    package static func folderEntry(_ descriptor: FolderDescriptor) -> PaletteEntry {
        PaletteEntry(
            id: "\(descriptor.idPrefix):\(descriptor.path)",
            kind: .recentFolder,
            title: descriptor.title,
            keywords: descriptor.keywords,
            suggestedAction: "Open",
            disabledReason: descriptor.disabledReason
        )
    }

    package static func folderEntries(_ descriptors: [FolderDescriptor]) -> [PaletteEntry] {
        descriptors.map(folderEntry)
    }

    // MARK: - CLI Catalog & Search

    /// Builds the full headless CLI palette catalog in canonical provider priority order:
    /// `actions + tabs + stock + imported + media + folders + presets + text + controls`.
    package static func buildCLIEntries(_ inputs: CLIInputs) -> [PaletteEntry] {
        let context = inputs.context
        let actions = shortcutEntries(
            profile: inputs.shortcuts,
            disabledReason: context.headlessPaletteUnavailableReason(for:)
        )
        // ⌘9's Go to Workflows (Alternate) opens the same page as ⌘8, so the page is listed once.
        let tabs = tabEntries(
            ShortcutContext.canonicalTabShortcuts.map { item in
                TabDescriptor(
                    pageName: item.page,
                    title: String(item.action.title.dropFirst("Go to ".count)),
                    shortcutText: inputs.shortcuts.bindings(for: item.action).first?.display,
                    shortcutAction: item.action
                )
            } + [
                TabDescriptor(
                    pageName: "help",
                    title: "Help",
                    keywords: ["tutorials", "guide", "learn", "feedback"],
                    shortcutText: inputs.shortcuts.bindings(for: .helpTab).first?.display,
                    shortcutAction: .helpTab
                ),
                TabDescriptor(
                    pageName: "updates",
                    title: "Updates",
                    keywords: ["changelog", "release notes", "what's new", "releases", "version", "history"],
                    shortcutText: inputs.shortcuts.bindings(for: .updatesTab).first?.display,
                    shortcutAction: .updatesTab
                ),
            ]
        )
        let needsSelection = context.hasSelection ? nil : "Select media first"
        let stock = styleEntries(
            StockLook.allCases.map { style in
                StyleDescriptor(token: style.rawValue, title: style.title, disabledReason: needsSelection)
            }
        )
        let imported = styleEntries(inputs.importedStyles)
        let media = mediaEntries(
            inputs.mediaPaths.map { path in
                MediaDescriptor(path: path, title: URL(fileURLWithPath: path).lastPathComponent)
            }
        )
        let folders = folderEntries(
            inputs.recentFolders.map { path in
                FolderDescriptor(
                    idPrefix: "recentFolder",
                    path: path,
                    title: URL(fileURLWithPath: path).lastPathComponent
                )
            }
        )
        let presets = exportPresetEntries(inputs.exportPresets)
        let text = textPresetEntries(
            TextPreset.allCases.map { preset in
                TextPresetDescriptor(
                    idPrefix: "textPreset",
                    id: preset.rawValue,
                    title: preset.title,
                    disabledReason: "Available in the app"
                )
            }
        )
        let controls = controlEntries(
            hasSelection: context.hasSelection,
            isVideo: context.isVideo,
            hasFolder: inputs.hasFolder
        )
        return actions + tabs + stock + imported + media + folders + presets + text + controls
    }

    package static func searchCLI(_ query: String, inputs: CLIInputs, limit: Int) -> [PaletteEntry] {
        PaletteIndex(entries: buildCLIEntries(inputs)).search(query, limit: limit)
    }
}

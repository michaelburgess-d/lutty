import CoreGraphics
import CoreText
import Foundation
import LuttyCore
import LuttyFoundation

/// Reusable appearance captured from a Composite lesson (`CompositeProject`) for applying to other lessons.
///
/// Holds visual appearance only: custom layouts and customised built-in layouts (with logo/overlay images,
/// visual borders, backdrops, and lower-third/fixed text styles), title-card styling, and optional still
/// background image. Never holds recordings, source paths, scene order or timing, cuts, title/caption words,
/// presenter or learner names, notes, devices, or permissions.
public struct CompositeLessonTheme: Codable, Equatable, Hashable, Sendable {
    public static let maxFontNameLength = 200
    public static let assetsDirectoryName = "LessonThemeAssets"

    /// Styling of a Composite title card, without any title, subtitle, speaker, or date words.
    public struct TitleCardStyle: Codable, Equatable, Hashable, Sendable {
        public enum Background: Codable, Equatable, Hashable, Sendable {
            case solid(hex: String)
            case gradient(topHex: String, bottomHex: String)
            case image(assetPath: String)
            case blurredSource(role: CompositeSourceRole?)

            private enum CodingKeys: String, CodingKey {
                case kind
                case hex
                case topHex
                case bottomHex
                case assetPath
                case role
            }

            private enum Kind: String, Codable {
                case solid
                case gradient
                case image
                case blurredSource = "blurred-source"
            }

            public init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                let kind = try container.decode(Kind.self, forKey: .kind)
                switch kind {
                case .solid:
                    self = .solid(hex: try container.decode(String.self, forKey: .hex))
                case .gradient:
                    self = .gradient(
                        topHex: try container.decode(String.self, forKey: .topHex),
                        bottomHex: try container.decode(String.self, forKey: .bottomHex)
                    )
                case .image:
                    self = .image(assetPath: try container.decode(String.self, forKey: .assetPath))
                case .blurredSource:
                    self = .blurredSource(role: try container.decodeIfPresent(CompositeSourceRole.self, forKey: .role))
                }
            }

            public func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                switch self {
                case let .solid(hex):
                    try container.encode(Kind.solid, forKey: .kind)
                    try container.encode(hex, forKey: .hex)
                case let .gradient(topHex, bottomHex):
                    try container.encode(Kind.gradient, forKey: .kind)
                    try container.encode(topHex, forKey: .topHex)
                    try container.encode(bottomHex, forKey: .bottomHex)
                case let .image(assetPath):
                    try container.encode(Kind.image, forKey: .kind)
                    try container.encode(assetPath, forKey: .assetPath)
                case let .blurredSource(role):
                    try container.encode(Kind.blurredSource, forKey: .kind)
                    try container.encodeIfPresent(role, forKey: .role)
                }
            }
        }

        public var background: Background
        public var presetID: String?
        public var fontName: String?
        public var textColorHex: String?
        public var accentColorHex: String?
        public var alignment: TextOverlay.Alignment

        public init(
            background: Background = .solid(hex: CompositeTitleCardBackground.standardHex),
            presetID: String? = TextPreset.openingTitle.rawValue,
            fontName: String? = nil,
            textColorHex: String? = nil,
            accentColorHex: String? = nil,
            alignment: TextOverlay.Alignment = .center
        ) {
            self.background = background
            self.presetID = presetID
            self.fontName = fontName
            self.textColorHex = textColorHex
            self.accentColorHex = accentColorHex
            self.alignment = alignment
        }

        public func validated(requireStoreRelativeAssets: Bool = false) throws -> TitleCardStyle {
            switch background {
            case let .solid(hex):
                guard CompositeLessonTheme.isNonEmptyColorHex(hex) else {
                    throw LuttyError.message("Title card background colour can’t be empty.")
                }
            case let .gradient(topHex, bottomHex):
                guard CompositeLessonTheme.isNonEmptyColorHex(topHex),
                      CompositeLessonTheme.isNonEmptyColorHex(bottomHex) else {
                    throw LuttyError.message("Title card gradient colours can’t be empty.")
                }
            case let .image(assetPath):
                try CompositeLessonTheme.validateAssetPath(
                    assetPath,
                    requireStoreRelative: requireStoreRelativeAssets,
                    label: "title card background image"
                )
            case .blurredSource:
                break
            }
            let cleanFont = try CompositeLessonTheme.validateOptionalFontName(fontName, label: "title card font")
            if let textColorHex, !CompositeLessonTheme.isNonEmptyColorHex(textColorHex) {
                throw LuttyError.message("Title card text colour can’t be empty.")
            }
            if let accentColorHex, !CompositeLessonTheme.isNonEmptyColorHex(accentColorHex) {
                throw LuttyError.message("Title card accent colour can’t be empty.")
            }
            return TitleCardStyle(
                background: background,
                presetID: presetID,
                fontName: cleanFont,
                textColorHex: textColorHex,
                accentColorHex: accentColorHex,
                alignment: alignment
            )
        }
    }

    /// Outcome of applying a lesson theme to a `CompositeProject`.
    public struct ApplyResult: Equatable, Sendable {
        public let project: CompositeProject
        /// Theme with store-relative image paths and chosen replacement fonts already applied,
        /// suitable for saving in an Automation workflow without leaking home paths.
        public let replayTheme: CompositeLessonTheme
        /// Layout IDs added or updated in `project.customLayouts`.
        public let updatedLayoutIDs: [String]
        /// Scene IDs whose own `customLayout` was kept because it could hold hand-made changes.
        public let preservedCustomSceneIDs: [String]
        /// Scene IDs whose layout was not present in the theme and kept their own layout.
        public let keptUnmatchedSceneIDs: [String]
        /// Number of title-card scenes whose style was updated.
        public let updatedTitleCardCount: Int
        /// Whether a still-image background source was added or updated.
        public let updatedBackground: Bool
        /// Missing fonts that were replaced (original font name -> replacement font name).
        public let replacedFonts: [String: String]

        /// Plain-English note when scenes kept their own layout, or `nil` when none were kept.
        public var keptOwnLayoutMessage: String? {
            guard !preservedCustomSceneIDs.isEmpty else { return nil }
            let count = preservedCustomSceneIDs.count
            return count == 1 ? "1 scene kept its own layout" : "\(count) scenes kept their own layout"
        }
    }

    public enum AssetKind: String, Sendable {
        case overlayImage = "image"
        case border = "border"
        case titleCardImage = "card"
        case backgroundImage = "background"
    }

    /// Custom layouts and customised appearances of built-in layouts captured from the source lesson.
    public var layouts: [CompositeLayout]
    /// Title-card appearance captured from the source lesson, if it had a title card.
    public var titleCardStyle: TitleCardStyle?
    /// Store-relative asset path for a still-image background source, if present.
    public var backgroundImage: String?

    public init(
        layouts: [CompositeLayout] = [],
        titleCardStyle: TitleCardStyle? = nil,
        backgroundImage: String? = nil
    ) {
        self.layouts = layouts
        self.titleCardStyle = titleCardStyle
        self.backgroundImage = backgroundImage
    }

    /// One-line plain-English summary for menus, sheets and CLI output.
    public var summary: String {
        var parts: [String] = []
        if !layouts.isEmpty {
            parts.append(layouts.count == 1 ? "1 layout" : "\(layouts.count) layouts")
        }
        let imageCount = layouts.reduce(0) { count, layout in
            count + (layout.customParts ?? []).count { $0.isImage }
        }
        if imageCount > 0 {
            parts.append(imageCount == 1 ? "1 image" : "\(imageCount) images")
        }
        if titleCardStyle != nil {
            parts.append("title card")
        }
        if backgroundImage != nil {
            parts.append("background")
        }
        return parts.isEmpty ? "Default look" : parts.joined(separator: " · ")
    }

    /// Distinct user-typed names kept in this theme (custom layout names and text part names),
    /// shown in the Save sheet so nothing personal is saved unseen.
    public var keptUserNames: [String] {
        var names: [String] = []
        var seen: Set<String> = []
        func append(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let key = Self.normalizedPartName(trimmed)
            if seen.insert(key).inserted {
                names.append(trimmed)
            }
        }
        for layout in layouts {
            if CompositeLayout.builtIn(id: layout.id) == nil {
                append(layout.name)
            }
            for part in layout.customParts ?? [] where part.isText {
                append(part.name)
            }
        }
        return names
    }

    public func validated(requireStoreRelativeAssets: Bool = false) throws -> CompositeLessonTheme {
        var seenLayoutIDs: Set<String> = []
        for layout in layouts {
            do {
                try layout.validate()
            } catch {
                throw LuttyError.message("The theme contains an invalid layout: \(error.localizedDescription)")
            }
            guard seenLayoutIDs.insert(layout.id).inserted else {
                throw LuttyError.message("The theme contains duplicate layout “\(layout.id)”.")
            }
            var checkCopy = layout
            try checkCopy.mapImagePaths { path, isBorder in
                try Self.validateAssetPath(
                    path,
                    requireStoreRelative: requireStoreRelativeAssets,
                    label: isBorder ? "border image" : "overlay image"
                )
                return path
            }
            for part in layout.customParts ?? [] {
                if case let .text(spec) = part.content {
                    _ = try Self.validateOptionalFontName(spec.fontName, label: "overlay font")
                }
            }
        }
        let validCard = try titleCardStyle?.validated(requireStoreRelativeAssets: requireStoreRelativeAssets)
        if let backgroundImage {
            try Self.validateAssetPath(
                backgroundImage,
                requireStoreRelative: requireStoreRelativeAssets,
                label: "background image"
            )
        }
        return CompositeLessonTheme(
            layouts: layouts,
            titleCardStyle: validCard,
            backgroundImage: backgroundImage
        )
    }

    // MARK: - Font Discovery & Availability

    /// Distinct font names referenced by text overlay parts and title-card styling, in stable order.
    public func referencedFonts() -> [String] {
        var result: [String] = []
        var seen: Set<String> = []

        func append(_ raw: String?) {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return
            }
            if seen.insert(trimmed.lowercased()).inserted {
                result.append(trimmed)
            }
        }

        for layout in layouts {
            for part in layout.customParts ?? [] {
                if case let .text(spec) = part.content {
                    append(spec.fontName)
                }
            }
        }
        append(titleCardStyle?.fontName)
        return result
    }

    /// Installed system font family names sorted deterministically.
    public static func installedFontFamilies() -> [String] {
        RecordLayoutAssetStore.systemFontNames()
    }

    /// Resolves a font family, PostScript name, or full name to an installed canonical name, or returns `nil`.
    public static func resolveInstalledFontName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let families = installedFontFamilies()
        if let matchedFamily = families.first(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return matchedFamily
        }
        let font = CTFontCreateWithName(trimmed as CFString, 12, nil)
        let psName = CTFontCopyPostScriptName(font) as String
        if psName.caseInsensitiveCompare(trimmed) == .orderedSame {
            return psName
        }
        let familyName = CTFontCopyFamilyName(font) as String
        if familyName.caseInsensitiveCompare(trimmed) == .orderedSame {
            return familyName
        }
        let fullName = CTFontCopyFullName(font) as String
        if fullName.caseInsensitiveCompare(trimmed) == .orderedSame {
            return fullName
        }
        return nil
    }

    /// Checks whether a font family, PostScript name, or full name is installed on this Mac.
    public static func isFontInstalled(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return resolveInstalledFontName(trimmed) != nil
    }

    /// Distinct font names referenced by this theme that are not installed on this Mac.
    public func missingFonts() -> [String] {
        referencedFonts().filter { !Self.isFontInstalled($0) }
    }

    // MARK: - Text Token Sanitization

    private static let validDateTimeSymbols: Set<Unicode.Scalar> = Set(
        "GyYuUrQqMLwWdDFgEecabBhHKkjJCmsSAzZOvVXx".unicodeScalars
    )

    /// Keeps purely token-driven text (such as `"{title}"` or `"{title} · {date:yyyy-MM-dd}"`), and clears
    /// typed words so a saved theme never carries words, names, or captions from the originating lesson.
    public static func sanitizedOverlayText(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        var hasValidToken = false
        var index = trimmed.startIndex
        while index < trimmed.endIndex {
            let ch = trimmed[index]
            let next = trimmed.index(after: index)
            if ch == "{" {
                if next < trimmed.endIndex, trimmed[next] == "{" {
                    return ""
                }
                guard let close = findTokenClose(in: trimmed, from: next) else {
                    return ""
                }
                let inner = trimmed[next..<close]
                guard isRecognizedToken(inner) else {
                    return ""
                }
                hasValidToken = true
                index = trimmed.index(after: close)
            } else if ch == "}" {
                return ""
            } else {
                if ch.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) {
                    return ""
                }
                index = next
            }
        }
        return hasValidToken ? trimmed : ""
    }

    private static func findTokenClose(in text: String, from start: String.Index) -> String.Index? {
        var cursor = start
        while cursor < text.endIndex {
            let ch = text[cursor]
            if ch == "}" { return cursor }
            if ch == "{" || ch.isNewline { return nil }
            cursor = text.index(after: cursor)
        }
        return nil
    }

    private static func isRecognizedToken(_ inner: Substring) -> Bool {
        let name: Substring
        let pattern: Substring?
        if let colon = inner.firstIndex(of: ":") {
            name = inner[..<colon]
            pattern = inner[inner.index(after: colon)...]
        } else {
            name = inner
            pattern = nil
        }
        guard let kind = TextTokens.Kind(rawValue: String(name)) else {
            return false
        }
        if let pattern {
            guard (kind == .date || kind == .time),
                  !pattern.isEmpty,
                  pattern.count <= TextTokens.maxPatternLength else {
                return false
            }
            var hasFieldSymbol = false
            for scalar in pattern.unicodeScalars {
                if CharacterSet.controlCharacters.contains(scalar)
                    || scalar == "'"
                    || scalar == "\""
                    || CharacterSet.decimalDigits.contains(scalar) {
                    return false
                }
                if CharacterSet.letters.contains(scalar) {
                    guard validDateTimeSymbols.contains(scalar) else { return false }
                    hasFieldSymbol = true
                }
            }
            return hasFieldSymbol
        }
        return true
    }

    // MARK: - Capture From Project

    /// Extracts a `CompositeLessonTheme` from `project`, copying every referenced image asset through
    /// `copyAsset` so the theme remains self-contained after original files are moved or deleted.
    ///
    /// Pass `{ rawPath, _ in rawPath }` for a read-only preview capture (such as in the Save sheet).
    public static func capturing(
        from project: CompositeProject,
        copyAsset: (_ rawPath: String, _ kind: AssetKind) throws -> String
    ) throws -> CompositeLessonTheme {
        var capturedLayouts: [CompositeLayout] = []
        var seenIDs: Set<String> = []

        func sanitizeLayout(_ layout: CompositeLayout) throws -> CompositeLayout {
            var copy = layout
            // Built-in layouts keep their own built-in name so no custom label leaks.
            if let builtIn = CompositeLayout.builtIn(id: copy.id) {
                copy.name = builtIn.name
            }
            try copy.mapImagePaths { path, isBorder in
                try copyAsset(path, isBorder ? .border : .overlayImage)
            }
            if var parts = copy.customParts {
                let imageTotal = parts.count { $0.isImage }
                var imageIndex = 0
                var usedIDs = Set(copy.slots.map(\.id))
                if let variants = copy.aspectVariants {
                    for variant in variants.values {
                        usedIDs.formUnion(variant.map(\.id))
                    }
                }
                for part in parts where part.isText {
                    usedIDs.insert(part.id)
                }
                for idx in parts.indices {
                    switch parts[idx].content {
                    case .image:
                        imageIndex += 1
                        parts[idx].name = imageTotal == 1 ? "Image" : "Image \(imageIndex)"
                        parts[idx].id = Self.uniquePartID(preferring: "image-\(imageIndex)", used: &usedIDs)
                    case var .text(spec):
                        spec.text = sanitizedOverlayText(spec.text)
                        spec.fontAssetPath = nil
                        parts[idx].content = .text(spec)
                    }
                }
                copy.customParts = parts
            }
            return copy
        }

        // 1. Capture all project custom layouts (including overrides of built-in layouts).
        for layout in project.customLayouts {
            guard seenIDs.insert(layout.id).inserted else { continue }
            capturedLayouts.append(try sanitizeLayout(layout))
        }

        // 2. Also capture customised layouts stored on scenes (e.g. a built-in layout edited in Layout Studio).
        let orderedScenes = project.scenes.sorted { $0.startSeconds < $1.startSeconds }
        for scene in orderedScenes {
            guard let custom = scene.customLayout else { continue }
            guard !seenIDs.contains(custom.id) else { continue }
            if let builtIn = CompositeLayout.builtIn(id: custom.id), custom == builtIn {
                continue
            }
            seenIDs.insert(custom.id)
            capturedLayouts.append(try sanitizeLayout(custom))
        }

        // 3. Capture title-card style from the first title-card scene (words are never saved).
        var capturedCardStyle: TitleCardStyle?
        if let cardScene = orderedScenes.first(where: { $0.titleCard != nil }),
           let card = cardScene.titleCard {
            let themedBackground: TitleCardStyle.Background
            switch card.background {
            case let .solid(hex):
                themedBackground = .solid(hex: hex)
            case let .gradient(topHex, bottomHex):
                themedBackground = .gradient(topHex: topHex, bottomHex: bottomHex)
            case let .image(path):
                themedBackground = .image(assetPath: try copyAsset(path, .titleCardImage))
            case let .blurredSource(sourceID):
                let role = project.source(forID: sourceID)?.role
                themedBackground = .blurredSource(role: role)
            }
            capturedCardStyle = TitleCardStyle(
                background: themedBackground,
                presetID: card.presetID,
                fontName: card.fontName,
                textColorHex: card.textColorHex,
                accentColorHex: card.accentColorHex,
                alignment: card.alignment
            )
        }

        // 4. Capture still-image background source if present (video recordings are never saved).
        var capturedBackground: String?
        if let bgSource = project.sources.first(where: { $0.role == .background && $0.isStillImage }) {
            capturedBackground = try copyAsset(bgSource.path, .backgroundImage)
        }

        return try CompositeLessonTheme(
            layouts: capturedLayouts,
            titleCardStyle: capturedCardStyle,
            backgroundImage: capturedBackground
        ).validated(requireStoreRelativeAssets: false)
    }

    // MARK: - Applying To Project

    /// Applies this theme's appearance to `project`, keeping scene order, timing, cuts, source bindings,
    /// typed title-card/text words, extra lesson overlay parts, scenes whose layout the theme lacks,
    /// and any scene whose `customLayout` could hold hand-made changes.
    public func applying(
        to project: CompositeProject,
        fontReplacements: [String: String] = [:],
        overrideAllFontsWith: String? = nil,
        resolveAsset: (_ rawPath: String) throws -> String = { $0 }
    ) throws -> ApplyResult {
        let replacementLookup: [String: String] = Dictionary(
            fontReplacements.map { ($0.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )
        var usedReplacements: [String: String] = [:]

        func resolveFont(_ original: String) -> String {
            let trimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
            if let replacement = replacementLookup[trimmed.lowercased()] {
                usedReplacements[trimmed] = replacement
                return replacement
            }
            if let overrideAllFontsWith {
                return overrideAllFontsWith
            }
            return original
        }

        let beforeProject = project
        var updated = project

        var replayLayouts: [CompositeLayout] = []
        var updatedLayoutIDs: [String] = []
        var themeLayoutIDs: Set<String> = []

        for themeLayout in layouts {
            themeLayoutIDs.insert(themeLayout.id)

            // Build the replay layout (keeps store-relative image paths, puts chosen fonts in).
            var replayLayout = themeLayout
            if var replayParts = replayLayout.customParts {
                for idx in replayParts.indices {
                    if case var .text(spec) = replayParts[idx].content {
                        spec.fontName = resolveFont(spec.fontName)
                        spec.fontAssetPath = nil
                        replayParts[idx].content = .text(spec)
                    }
                }
                replayLayout.customParts = replayParts
            }
            replayLayouts.append(replayLayout)

            // Resolve image paths for applying to the target project.
            var appliedLayout = replayLayout
            try appliedLayout.mapImagePaths { path, _ in try resolveAsset(path) }

            // Match text parts by name only (never by ID, never overwriting tokens), and carry over
            // any lesson-owned text or image parts that the theme does not provide.
            let existingParts = beforeProject.layout(forID: themeLayout.id)?.customParts ?? []
            var existingTextByName: [String: (id: String, text: String)] = [:]
            for existing in existingParts {
                if case let .text(spec) = existing.content {
                    let key = Self.normalizedPartName(existing.name)
                    if !key.isEmpty, existingTextByName[key] == nil {
                        existingTextByName[key] = (existing.id, spec.text)
                    }
                }
            }

            var matchedExistingIDs: Set<String> = []
            var appliedParts = appliedLayout.customParts ?? []
            for idx in appliedParts.indices {
                guard case var .text(spec) = appliedParts[idx].content else { continue }
                let nameKey = Self.normalizedPartName(appliedParts[idx].name)
                let hasToken = !spec.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if let matched = existingTextByName[nameKey] {
                    matchedExistingIDs.insert(matched.id)
                    // Never overwrite a theme token (such as `{title}`); only restore typed words
                    // into a styled placeholder that left words out.
                    if !hasToken, !matched.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        spec.text = matched.text
                        appliedParts[idx].content = .text(spec)
                    }
                }
            }

            // Carry over lesson's own text and image parts not matched by the theme.
            var usedIDs = Set(appliedLayout.slots.map(\.id))
            if let variants = appliedLayout.aspectVariants {
                for variant in variants.values {
                    usedIDs.formUnion(variant.map(\.id))
                }
            }
            usedIDs.formUnion(appliedParts.map(\.id))

            for existing in existingParts {
                switch existing.content {
                case .text:
                    guard !matchedExistingIDs.contains(existing.id) else { continue }
                    var carried = existing
                    carried.id = Self.uniquePartID(preferring: existing.id, used: &usedIDs)
                    appliedParts.append(carried)
                case let .image(path, _):
                    guard !Self.isThemeStoreAssetPath(path) else { continue }
                    var carried = existing
                    carried.id = Self.uniquePartID(preferring: existing.id, used: &usedIDs)
                    appliedParts.append(carried)
                }
            }

            appliedLayout.customParts = appliedParts.isEmpty ? nil : appliedParts

            if let existingIdx = updated.customLayouts.firstIndex(where: { $0.id == appliedLayout.id }) {
                updated.customLayouts[existingIdx] = appliedLayout
            } else {
                updated.customLayouts.append(appliedLayout)
            }
            updatedLayoutIDs.append(appliedLayout.id)
        }

        // Preserve any scene whose `customLayout` could hold hand-made edits (Layout Studio and `--scene`
        // write to both `scene.customLayout` and `project.customLayouts`, so any non-default `customLayout`
        // is kept rather than risking loss of a hand-made layout).
        var preservedCustomSceneIDs: [String] = []
        var keptUnmatchedSceneIDs: [String] = []
        for idx in updated.scenes.indices {
            let scene = updated.scenes[idx]
            let hasThemeLayout = themeLayoutIDs.contains(scene.layoutID)
            if let sceneCustom = scene.customLayout {
                let isUntouchedBuiltIn = CompositeLayout.builtIn(id: scene.layoutID).map { sceneCustom == $0 } ?? false
                if isUntouchedBuiltIn && hasThemeLayout {
                    updated.scenes[idx].customLayout = nil
                } else {
                    preservedCustomSceneIDs.append(scene.id)
                }
            } else if !hasThemeLayout && scene.titleCard == nil {
                keptUnmatchedSceneIDs.append(scene.id)
            }
        }

        // Apply title-card style to existing title-card scenes, preserving all words.
        var replayCardStyle = titleCardStyle
        var updatedTitleCardCount = 0
        if var cardStyle = titleCardStyle {
            if let explicitFont = cardStyle.fontName {
                cardStyle.fontName = resolveFont(explicitFont)
            } else if let overrideAllFontsWith {
                cardStyle.fontName = overrideAllFontsWith
            }
            // `replayCardStyle` keeps the store-relative `.image(assetPath:)` for workflow replay.
            replayCardStyle = cardStyle

            let resolvedCardBackground: CompositeTitleCardBackground
            switch cardStyle.background {
            case let .solid(hex):
                resolvedCardBackground = .solid(hex: hex)
            case let .gradient(topHex, bottomHex):
                resolvedCardBackground = .gradient(topHex: topHex, bottomHex: bottomHex)
            case let .image(assetPath):
                resolvedCardBackground = .image(path: try resolveAsset(assetPath))
            case let .blurredSource(preferredRole):
                let matchedSource = preferredRole.flatMap { role in
                    updated.sources.first { $0.role == role && $0.role.isVisual }
                } ?? updated.sources.first { $0.role.isVisual }
                if let matchedSource {
                    resolvedCardBackground = .blurredSource(sourceID: matchedSource.id)
                } else {
                    resolvedCardBackground = .solid(hex: CompositeTitleCardBackground.standardHex)
                }
            }

            for idx in updated.scenes.indices {
                guard var card = updated.scenes[idx].titleCard else { continue }
                card.background = resolvedCardBackground
                card.presetID = cardStyle.presetID
                card.fontName = cardStyle.fontName
                card.textColorHex = cardStyle.textColorHex
                card.accentColorHex = cardStyle.accentColorHex
                card.alignment = cardStyle.alignment
                updated.scenes[idx].titleCard = card
                updatedTitleCardCount += 1
            }
        }

        // Apply still-image background if the theme includes one, resetting any stale crop/profile/label/times.
        var updatedBackground = false
        if let backgroundImage {
            let resolvedPath = try resolveAsset(backgroundImage)
            if let existingStillIndex = updated.sources.firstIndex(where: { $0.role == .background && $0.isStillImage }) {
                let existingID = updated.sources[existingStillIndex].id
                updated.sources[existingStillIndex] = CompositeSource(
                    id: existingID,
                    path: resolvedPath,
                    role: .background,
                    label: "Theme Background",
                    isStillImage: true,
                    hasAudio: false
                )
                updatedBackground = true
            } else if !updated.sources.contains(where: { $0.role == .background }) {
                let existingIDs = Set(updated.sources.map(\.id))
                let sourceID = CompositeProject.uniqueSourceID(for: .background, existing: existingIDs)
                updated.sources.append(CompositeSource(
                    id: sourceID,
                    path: resolvedPath,
                    role: .background,
                    label: "Theme Background",
                    isStillImage: true,
                    hasAudio: false
                ))
                updatedBackground = true
            }
        }

        let replayTheme = CompositeLessonTheme(
            layouts: replayLayouts,
            titleCardStyle: replayCardStyle,
            backgroundImage: backgroundImage
        )

        return ApplyResult(
            project: updated,
            replayTheme: replayTheme,
            updatedLayoutIDs: updatedLayoutIDs,
            preservedCustomSceneIDs: preservedCustomSceneIDs,
            keptUnmatchedSceneIDs: keptUnmatchedSceneIDs,
            updatedTitleCardCount: updatedTitleCardCount,
            updatedBackground: updatedBackground,
            replacedFonts: usedReplacements
        )
    }

    // MARK: - Private Validation & Naming Helpers

    private static func normalizedPartName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    private static func uniquePartID(preferring preferred: String, used: inout Set<String>) -> String {
        if used.insert(preferred).inserted {
            return preferred
        }
        var n = 2
        while used.contains("\(preferred)-\(n)") {
            n += 1
        }
        let candidate = "\(preferred)-\(n)"
        used.insert(candidate)
        return candidate
    }

    private static func isThemeStoreAssetPath(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("\(assetsDirectoryName)/")
            || trimmed.contains("/\(assetsDirectoryName)/")
    }

    private static func isNonEmptyColorHex(_ raw: String) -> Bool {
        !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func validateOptionalFontName(_ raw: String?, label: String) throws -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LuttyError.message("The \(label) name can’t be empty.")
        }
        guard trimmed.count <= maxFontNameLength,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw LuttyError.message("The \(label) name is not valid.")
        }
        return trimmed
    }

    private static func validateAssetPath(
        _ raw: String,
        requireStoreRelative: Bool,
        label: String
    ) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LuttyError.message("The \(label) path can’t be empty.")
        }
        guard !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw LuttyError.message("The \(label) path is not valid.")
        }
        if requireStoreRelative {
            guard !trimmed.hasPrefix("/"),
                  trimmed.hasPrefix("\(assetsDirectoryName)/"),
                  !trimmed.split(separator: "/").contains("..") else {
                throw LuttyError.message("The \(label) path must stay inside the saved themes folder.")
            }
        }
    }
}

private extension CompositeLayout {
    /// Walks and rewrites every visual-border and overlay-image path across slots, aspect variants, and custom parts.
    mutating func mapImagePaths(_ transform: (_ path: String, _ isBorder: Bool) throws -> String) rethrows {
        for idx in slots.indices {
            if let path = slots[idx].visualBorder?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines),
               !path.isEmpty {
                slots[idx].visualBorder?.relativePath = try transform(path, true)
            }
        }
        if var variants = aspectVariants {
            for key in variants.keys {
                guard var variantSlots = variants[key] else { continue }
                for idx in variantSlots.indices {
                    if let path = variantSlots[idx].visualBorder?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !path.isEmpty {
                        variantSlots[idx].visualBorder?.relativePath = try transform(path, true)
                    }
                }
                variants[key] = variantSlots
            }
            aspectVariants = variants
        }
        if var parts = customParts {
            for idx in parts.indices {
                if let path = parts[idx].visualBorder?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !path.isEmpty {
                    parts[idx].visualBorder?.relativePath = try transform(path, true)
                }
                if case let .image(path, fit) = parts[idx].content {
                    parts[idx].content = .image(path: try transform(path, false), fit: fit)
                }
            }
            customParts = parts
        }
    }
}

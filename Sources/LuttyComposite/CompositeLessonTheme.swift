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
        /// Theme with asset paths resolved and font replacements applied, suitable for deterministic replay.
        public let resolvedTheme: CompositeLessonTheme
        /// Layout IDs added or updated in `project.customLayouts`.
        public let updatedLayoutIDs: [String]
        /// Scene IDs whose hand-edited `customLayout` was left unchanged.
        public let preservedCustomSceneIDs: [String]
        /// Scene IDs whose layout was not present in the theme and kept their own layout.
        public let keptUnmatchedSceneIDs: [String]
        /// Number of title-card scenes whose style was updated.
        public let updatedTitleCardCount: Int
        /// Whether a still-image background source was added or updated.
        public let updatedBackground: Bool
        /// Missing fonts that were replaced (original font name -> replacement font name).
        public let replacedFonts: [String: String]
    }

    /// Custom layouts and customised appearances of built-in layouts captured from the source lesson.
    public var layouts: [CompositeLayout]
    /// Title-card appearance captured from the source lesson, if it had a title card.
    public var titleCardStyle: TitleCardStyle?
    /// Store-relative (or resolved) asset path for a still-image background source, if present.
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

    public var isEmpty: Bool {
        layouts.isEmpty && titleCardStyle == nil && backgroundImage == nil
    }

    /// One-line plain-English summary for menus and CLI output.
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
            for slot in layout.slots {
                if let path = slot.visualBorder?.relativePath {
                    try Self.validateAssetPath(path, requireStoreRelative: requireStoreRelativeAssets, label: "border image")
                }
            }
            if let variants = layout.aspectVariants {
                for variantSlots in variants.values {
                    for slot in variantSlots {
                        if let path = slot.visualBorder?.relativePath {
                            try Self.validateAssetPath(path, requireStoreRelative: requireStoreRelativeAssets, label: "border image")
                        }
                    }
                }
            }
            for part in layout.customParts ?? [] {
                if let path = part.visualBorder?.relativePath {
                    try Self.validateAssetPath(path, requireStoreRelative: requireStoreRelativeAssets, label: "border image")
                }
                switch part.content {
                case let .image(path, _):
                    try Self.validateAssetPath(path, requireStoreRelative: requireStoreRelativeAssets, label: "overlay image")
                case let .text(spec):
                    _ = try Self.validateOptionalFontName(spec.fontName, label: "overlay font")
                    if let fontPath = spec.fontAssetPath {
                        try Self.validateAssetPath(fontPath, requireStoreRelative: requireStoreRelativeAssets, label: "font file")
                    }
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
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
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

    /// Checks whether a font family, PostScript name, or full name is installed on this Mac.
    public static func isFontInstalled(_ name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let families = installedFontFamilies()
        if families.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return true
        }
        let font = CTFontCreateWithName(trimmed as CFString, 12, nil)
        let psName = CTFontCopyPostScriptName(font) as String
        if psName.caseInsensitiveCompare(trimmed) == .orderedSame {
            return true
        }
        let familyName = CTFontCopyFamilyName(font) as String
        if familyName.caseInsensitiveCompare(trimmed) == .orderedSame {
            return true
        }
        let fullName = CTFontCopyFullName(font) as String
        if fullName.caseInsensitiveCompare(trimmed) == .orderedSame {
            return true
        }
        return false
    }

    /// Resolves a user-supplied font name to an installed canonical family or PostScript name, or returns `nil`.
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

    /// Distinct font names referenced by this theme that are not installed on this Mac (after registering
    /// any bundled custom font assets that exist via `resolveAsset`).
    public func missingFonts(resolveAsset: ((String) -> URL?)? = nil) -> [String] {
        // Register any custom font files carried by the theme before checking availability.
        for layout in layouts {
            for part in layout.customParts ?? [] {
                if case let .text(spec) = part.content,
                   let fontPath = spec.fontAssetPath?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !fontPath.isEmpty {
                    let url = resolveAsset?(fontPath) ?? RecordLayoutAssetStore.resolveAssetURL(fontPath)
                    if FileManager.default.fileExists(atPath: url.path) {
                        _ = RecordLayoutAssetStore.registerFontIfNeeded(at: url)
                    }
                }
            }
        }
        return referencedFonts().filter { !Self.isFontInstalled($0) }
    }

    // MARK: - Text Token Sanitization

    /// Keeps purely token-driven text (such as `"{title}"` or `"{title} · {date}"`), and clears typed words
    /// so a saved theme never carries words, names, or captions from the originating lesson.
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
                    // Escaped literal brace — not a token.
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
        guard let kind = TextTokens.Kind(rawValue: name.lowercased()) else {
            return false
        }
        if let pattern {
            guard (kind == .date || kind == .time), !pattern.isEmpty, pattern.count <= TextTokens.maxPatternLength else {
                return false
            }
        }
        return true
    }

    // MARK: - Capture From Project

    /// Extracts a `CompositeLessonTheme` from `project`, copying every referenced image/font asset through
    /// `copyAsset` so the theme remains self-contained after original files are moved or deleted.
    ///
    /// `copyAsset` receives `(rawPath, kind, isTitleCardBackground)` and returns a store-relative asset path.
    public static func capturing(
        from project: CompositeProject,
        copyAsset: (_ rawPath: String, _ kind: AssetKind) throws -> String
    ) throws -> CompositeLessonTheme {
        var capturedLayouts: [CompositeLayout] = []
        var seenIDs: Set<String> = []

        func sanitizeLayout(_ layout: CompositeLayout) throws -> CompositeLayout {
            var copy = layout
            for idx in copy.slots.indices {
                if let path = copy.slots[idx].visualBorder?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !path.isEmpty {
                    copy.slots[idx].visualBorder?.relativePath = try copyAsset(path, .border)
                }
            }
            if var variants = copy.aspectVariants {
                for key in variants.keys {
                    guard var variantSlots = variants[key] else { continue }
                    for idx in variantSlots.indices {
                        if let path = variantSlots[idx].visualBorder?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !path.isEmpty {
                            variantSlots[idx].visualBorder?.relativePath = try copyAsset(path, .border)
                        }
                    }
                    variants[key] = variantSlots
                }
                copy.aspectVariants = variants
            }
            if var parts = copy.customParts {
                for idx in parts.indices {
                    if let path = parts[idx].visualBorder?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !path.isEmpty {
                        parts[idx].visualBorder?.relativePath = try copyAsset(path, .border)
                    }
                    switch parts[idx].content {
                    case let .image(path, fit):
                        let copied = try copyAsset(path, .overlayImage)
                        parts[idx].content = .image(path: copied, fit: fit)
                    case var .text(spec):
                        spec.text = sanitizedOverlayText(spec.text)
                        if let fontPath = spec.fontAssetPath?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !fontPath.isEmpty {
                            spec.fontAssetPath = try copyAsset(fontPath, .font)
                        }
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

        // 2. Also capture customised layouts stored on scenes (for example a built-in layout modified in Layout Studio).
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

    public enum AssetKind: String, Sendable {
        case overlayImage = "image"
        case border = "border"
        case titleCardImage = "card"
        case backgroundImage = "background"
        case font = "font"
    }

    // MARK: - Applying To Project

    /// Applies this theme's appearance to `project`, keeping scene order, timing, cuts, source bindings,
    /// typed title-card/text words, hand-customised scene layouts, and scenes whose layout the theme lacks.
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

        func resolveFont(_ original: String) -> (name: String, replaced: Bool) {
            let trimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
            if let replacement = replacementLookup[trimmed.lowercased()] {
                usedReplacements[trimmed] = replacement
                return (replacement, true)
            }
            if let overrideAllFontsWith {
                return (overrideAllFontsWith, true)
            }
            return (original, false)
        }

        let beforeProject = project
        var updated = project

        // Gather existing non-empty typed words from Lesson 2's layouts so text parts of the same name keep their words.
        struct ExistingTextLookup {
            var byName: [String: String] = [:]
            var byID: [String: String] = [:]

            mutating func absorb(_ layout: CompositeLayout?) {
                for part in layout?.customParts ?? [] {
                    guard case let .text(spec) = part.content else { continue }
                    let trimmed = spec.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    let nameKey = CompositeLessonTheme.normalizedPartName(part.name)
                    if !nameKey.isEmpty, byName[nameKey] == nil {
                        byName[nameKey] = spec.text
                    }
                    if byID[part.id] == nil {
                        byID[part.id] = spec.text
                    }
                }
            }
        }

        // Resolve theme layouts (for both deterministic replay and applying to `updated`).
        var resolvedThemeLayouts: [CompositeLayout] = []
        var updatedLayoutIDs: [String] = []
        var themeLayoutIDs: Set<String> = []

        for themeLayout in layouts {
            themeLayoutIDs.insert(themeLayout.id)

            // Collect existing text words on this layout ID in the target project.
            var existingText = ExistingTextLookup()
            existingText.absorb(beforeProject.layout(forID: themeLayout.id))
            for scene in beforeProject.scenes where scene.layoutID == themeLayout.id {
                if let sceneCustom = scene.customLayout, sceneCustom == beforeProject.layout(forID: themeLayout.id) {
                    existingText.absorb(sceneCustom)
                }
            }

            var resolvedLayout = themeLayout
            for idx in resolvedLayout.slots.indices {
                if let path = resolvedLayout.slots[idx].visualBorder?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !path.isEmpty {
                    resolvedLayout.slots[idx].visualBorder?.relativePath = try resolveAsset(path)
                }
            }
            if var variants = resolvedLayout.aspectVariants {
                for key in variants.keys {
                    guard var variantSlots = variants[key] else { continue }
                    for idx in variantSlots.indices {
                        if let path = variantSlots[idx].visualBorder?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !path.isEmpty {
                            variantSlots[idx].visualBorder?.relativePath = try resolveAsset(path)
                        }
                    }
                    variants[key] = variantSlots
                }
                resolvedLayout.aspectVariants = variants
            }

            var appliedLayout = resolvedLayout
            if var resolvedParts = resolvedLayout.customParts {
                var appliedParts = resolvedParts
                for idx in resolvedParts.indices {
                    if let path = resolvedParts[idx].visualBorder?.relativePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !path.isEmpty {
                        let resolved = try resolveAsset(path)
                        resolvedParts[idx].visualBorder?.relativePath = resolved
                        appliedParts[idx].visualBorder?.relativePath = resolved
                    }
                    switch resolvedParts[idx].content {
                    case let .image(path, fit):
                        let resolved = try resolveAsset(path)
                        resolvedParts[idx].content = .image(path: resolved, fit: fit)
                        appliedParts[idx].content = .image(path: resolved, fit: fit)
                    case var .text(spec):
                        let fontResult = resolveFont(spec.fontName)
                        spec.fontName = fontResult.name
                        if fontResult.replaced {
                            spec.fontAssetPath = nil
                        } else if let fontPath = spec.fontAssetPath?.trimmingCharacters(in: .whitespacesAndNewlines),
                                  !fontPath.isEmpty {
                            spec.fontAssetPath = try resolveAsset(fontPath)
                        }
                        resolvedParts[idx].content = .text(spec)

                        var targetSpec = spec
                        let nameKey = Self.normalizedPartName(appliedParts[idx].name)
                        if let preserved = existingText.byName[nameKey] ?? existingText.byID[appliedParts[idx].id] {
                            targetSpec.text = preserved
                        }
                        appliedParts[idx].content = .text(targetSpec)
                    }
                }
                resolvedLayout.customParts = resolvedParts
                appliedLayout.customParts = appliedParts
            }

            resolvedThemeLayouts.append(resolvedLayout)
            if let existingIdx = updated.customLayouts.firstIndex(where: { $0.id == appliedLayout.id }) {
                updated.customLayouts[existingIdx] = appliedLayout
            } else {
                updated.customLayouts.append(appliedLayout)
            }
            updatedLayoutIDs.append(appliedLayout.id)
        }

        // Preserve hand-edited per-scene customLayouts and scenes whose layout the theme lacks.
        var preservedCustomSceneIDs: [String] = []
        var keptUnmatchedSceneIDs: [String] = []
        for idx in updated.scenes.indices {
            let scene = updated.scenes[idx]
            let hasThemeLayout = themeLayoutIDs.contains(scene.layoutID)
            if let sceneCustom = scene.customLayout {
                let baseline = beforeProject.layout(forID: scene.layoutID)
                if sceneCustom != baseline {
                    preservedCustomSceneIDs.append(scene.id)
                } else if hasThemeLayout {
                    // Was an unmodified snapshot of the project's shared layout — clear so the theme takes effect.
                    updated.scenes[idx].customLayout = nil
                } else {
                    keptUnmatchedSceneIDs.append(scene.id)
                }
            } else if !hasThemeLayout && scene.titleCard == nil {
                keptUnmatchedSceneIDs.append(scene.id)
            }
        }

        // Apply title-card style to existing title-card scenes, preserving all words.
        var resolvedCardStyle = titleCardStyle
        var updatedTitleCardCount = 0
        if var cardStyle = titleCardStyle {
            let resolvedCardBackground: CompositeTitleCardBackground
            switch cardStyle.background {
            case let .solid(hex):
                resolvedCardBackground = .solid(hex: hex)
            case let .gradient(topHex, bottomHex):
                resolvedCardBackground = .gradient(topHex: topHex, bottomHex: bottomHex)
            case let .image(assetPath):
                let resolvedPath = try resolveAsset(assetPath)
                cardStyle.background = .image(assetPath: resolvedPath)
                resolvedCardBackground = .image(path: resolvedPath)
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

            if let explicitFont = cardStyle.fontName {
                let fontResult = resolveFont(explicitFont)
                cardStyle.fontName = fontResult.name
            } else if let overrideAllFontsWith {
                cardStyle.fontName = overrideAllFontsWith
            }
            resolvedCardStyle = cardStyle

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

        // Apply still-image background if the theme includes one.
        var resolvedBackground: String?
        var updatedBackground = false
        if let backgroundImage {
            let resolvedPath = try resolveAsset(backgroundImage)
            resolvedBackground = resolvedPath
            if let existingStillIndex = updated.sources.firstIndex(where: { $0.role == .background && $0.isStillImage }) {
                updated.sources[existingStillIndex].path = resolvedPath
                updatedBackground = true
            } else if !updated.sources.contains(where: { $0.role == .background }) {
                let existingIDs = Set(updated.sources.map(\.id))
                let sourceID = CompositeProject.uniqueSourceID(for: .background, existing: existingIDs)
                updated.sources.append(CompositeSource(
                    id: sourceID,
                    path: resolvedPath,
                    role: .background,
                    label: "Theme Background",
                    offsetSeconds: 0,
                    durationSeconds: nil,
                    isStillImage: true,
                    hasAudio: false
                ))
                updatedBackground = true
            }
        }

        let resolvedTheme = CompositeLessonTheme(
            layouts: resolvedThemeLayouts,
            titleCardStyle: resolvedCardStyle,
            backgroundImage: resolvedBackground
        )

        return ApplyResult(
            project: updated,
            resolvedTheme: resolvedTheme,
            updatedLayoutIDs: updatedLayoutIDs,
            preservedCustomSceneIDs: preservedCustomSceneIDs,
            keptUnmatchedSceneIDs: keptUnmatchedSceneIDs,
            updatedTitleCardCount: updatedTitleCardCount,
            updatedBackground: updatedBackground,
            replacedFonts: usedReplacements
        )
    }

    // MARK: - Private Validation Helpers

    private static func normalizedPartName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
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

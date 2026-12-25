import Foundation
import LuttyCollection
import LuttyCore
import LuttyFoundation
import LuttySemantic

/// CLI handlers for collection page setup (`collection page`) and reusable saved page styles
/// (`collection style list|save|show|apply|rename|remove`).
enum CollectionStyleCommands {
    static let commands: [Command] = [
        Command("collection page NAME [--page a4|a5|letter|square] [--orientation landscape|portrait] [--layout single|pair|contact-sheet] [--columns 2-6] [--fit whole|fill] [--margin MM] [--captions on|off] [--credits on|off]",
                1...1, values: ["page", "orientation", "layout", "columns", "fit", "margin", "captions", "credits"]),
        Command("collection style list", nameWords: 3),
        Command("collection style save STYLE --from COLLECTION [--replace]",
                1...1, values: ["from"], flags: ["replace"], nameWords: 3),
        Command("collection style show STYLE", 1...1, nameWords: 3),
        Command("collection style apply STYLE COLLECTION [--font NAME]",
                2...2, values: ["font"], nameWords: 3),
        Command("collection style rename STYLE NEW", 2...2, nameWords: 3),
        Command("collection style remove STYLE", 1...1, nameWords: 3),
    ]

    // MARK: - Projectless store commands

    static func list(store: CollectionPageStyleStore = .shared) throws -> [String: Any] {
        let styles = try store.load()
        return [
            "styles": styles.map { savedStylePayload($0) },
            "count": styles.count,
        ]
    }

    static func show(_ c: Invocation, store: CollectionPageStyleStore = .shared) throws -> [String: Any] {
        try store.checkReadable()
        let name = c.arguments[0]
        guard let saved = store.style(named: name) else {
            throw CLIError.failed("E_COLLECTION", "There is no saved page style named “\(name)”.")
        }
        return savedStylePayload(saved)
    }

    static func rename(_ c: Invocation, store: CollectionPageStyleStore = .shared) throws -> [String: Any] {
        let previous = c.arguments[0]
        let updated = try store.rename(previous, to: c.arguments[1])
        var payload = savedStylePayload(updated)
        payload["previousName"] = previous
        return payload
    }

    static func remove(_ c: Invocation, store: CollectionPageStyleStore = .shared) throws -> [String: Any] {
        let removed = try store.remove(named: c.arguments[0])
        return ["removed": savedStylePayload(removed)]
    }

    // MARK: - Project commands

    static func parseLayoutOptions(
        _ c: Invocation
    ) throws -> (layoutKind: CollectionPageLayout.Kind?, columns: Int?, fills: Bool?) {
        let layoutKind = try c["layout"].map { raw -> CollectionPageLayout.Kind in
            let chosen = try c.choice(raw, from: CollectionPageLayout.Kind.allCases.map(\.rawValue), label: "layout")
            return CollectionPageLayout.Kind(rawValue: chosen) ?? .single
        }
        let columns = try c["columns"].map {
            try c.integer($0, in: CollectionPageLayout.contactSheetColumns, label: "columns")
        }
        if columns != nil, let layoutKind, layoutKind != .contactSheet {
            throw CLIError.usage("--columns only applies when --layout is contact-sheet.")
        }
        let fills = try c["fit"].map {
            try c.choice($0, from: ["whole", "fill"], label: "fit") == "fill"
        }
        return (layoutKind, columns, fills)
    }

    static func resolveLayout(
        current: CollectionPageLayout,
        layoutKind: CollectionPageLayout.Kind?,
        columns: Int?
    ) throws -> CollectionPageLayout {
        if let layoutKind {
            switch layoutKind {
            case .single:
                return .single
            case .pair:
                return .pair
            case .contactSheet:
                let count = columns ?? current.columns ?? CollectionPageLayout.defaultContactSheetColumns
                return try CollectionPageLayout.contactSheet(columns: count).validated()
            }
        }
        if let columns {
            guard case .contactSheet = current else {
                throw CLIError.usage("--columns only applies to a contact sheet. Pass --layout contact-sheet.")
            }
            return try CollectionPageLayout.contactSheet(columns: columns).validated()
        }
        return current
    }

    static func page(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        let pageChoice = try c["page"].map { raw -> CollectionPageSize in
            let chosen = try c.choice(raw, from: CollectionPageSize.allCases.map(\.rawValue), label: "page")
            return CollectionPageSize(rawValue: chosen) ?? .a4
        }
        let isPortrait = try c["orientation"].map {
            try c.choice($0, from: ["landscape", "portrait"], label: "orientation") == "portrait"
        }
        let layoutOptions = try parseLayoutOptions(c)
        let margin = try c["margin"].map {
            try c.number($0, in: CollectionPageStyle.margins, label: "margin")
        }
        let captioned = try CollectionCommands.toggle(c, "captions")
        let credited = try CollectionCommands.toggle(c, "credits")

        let hasEdits = pageChoice != nil || isPortrait != nil || layoutOptions.layoutKind != nil
            || layoutOptions.columns != nil || layoutOptions.fills != nil
            || margin != nil || captioned != nil || credited != nil
        if !hasEdits {
            let collections = try await CollectionCommands.read(project, c).collections
            let collection = try CollectionCommands.find(c.arguments[0], in: collections)
            let style = collection.effectivePageStyle()
            var result = CollectionCommands.summary(collections)
            result["changed"] = false
            result["collection"] = CollectionCommands.row(collection)
            result["pageStyle"] = stylePayload(style)
            return result.merging(stylePayload(style)) { _, new in new }
        }

        var finalStyle = CollectionPageStyle()
        var result = try await CollectionCommands.edit(project, c, "Change Page Setup") { collection in
            var updated = collection.pageStyle ?? CollectionPageStyle()
            if let pageChoice { updated.page = pageChoice }
            if let isPortrait { updated.isPortrait = isPortrait }
            updated.layout = try resolveLayout(
                current: updated.layout,
                layoutKind: layoutOptions.layoutKind,
                columns: layoutOptions.columns
            )
            if let fills = layoutOptions.fills { updated.fills = fills }
            if let margin { updated.margin = margin }
            if let captioned { updated.captioned = captioned }
            if let credited { updated.credited = credited }
            let validated = try updated.validated()
            collection.pageStyle = validated == CollectionPageStyle() ? nil : validated
            finalStyle = collection.effectivePageStyle()
        }
        result["pageStyle"] = stylePayload(finalStyle)
        return result.merging(stylePayload(finalStyle)) { _, new in new }
    }

    static func save(_ c: Invocation, _ project: String, store: CollectionPageStyleStore = .shared) async throws -> [String: Any] {
        guard let fromName = c["from"] else {
            throw CLIError.usage("Name the source collection with --from COLLECTION.")
        }
        let snapshot = try await CollectionCommands.read(project, c)
        let collection = try CollectionCommands.find(fromName, in: snapshot.collections)
        let style = collection.effectivePageStyle()
        let saved = try store.save(style, named: c.arguments[0], replace: c["replace"] != nil)
        var payload = savedStylePayload(saved)
        payload["from"] = collection.name
        payload["replaced"] = c["replace"] != nil
        return payload
    }

    static func apply(_ c: Invocation, _ project: String, store: CollectionPageStyleStore = .shared) async throws -> [String: Any] {
        try store.checkReadable()
        let styleName = c.arguments[0]
        let collectionName = c.arguments[1]
        guard let saved = store.style(named: styleName) else {
            throw CLIError.failed("E_COLLECTION", "There is no saved page style named “\(styleName)”.")
        }

        let installed = FrameCredit.fontFamilies
        let missingRoles = saved.style.missingFontRoles(in: installed)
        let missingList = saved.style.missingFonts(in: installed)
        var creditFontOverride: String?
        var subtitleFontOverride: String?
        var replacedFonts: [String: String] = [:]

        if let requestedFont = c["font"] {
            let trimmedFont = requestedFont.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let resolvedFont = installed.first(where: { $0.caseInsensitiveCompare(trimmedFont) == .orderedSame }) else {
                throw CLIError.failed(
                    "E_COLLECTION",
                    "Font “\(trimmedFont)” is not installed on this Mac. Choose an installed font family for --font."
                )
            }
            if missingRoles.creditFont != nil || missingRoles.subtitleFont != nil {
                if let missing = missingRoles.creditFont {
                    creditFontOverride = resolvedFont
                    replacedFonts[missing] = resolvedFont
                }
                if let missing = missingRoles.subtitleFont {
                    subtitleFontOverride = resolvedFont
                    replacedFonts[missing] = resolvedFont
                }
            } else {
                creditFontOverride = resolvedFont
                subtitleFontOverride = resolvedFont
            }
        } else if !missingList.isEmpty {
            let names = missingList.map { "“\($0)”" }.joined(separator: ", ")
            let verb = missingList.count == 1 ? "is" : "are"
            throw CLIError.failed(
                "E_COLLECTION",
                "Font \(names) \(verb) not installed on this Mac. Pass --font NAME to use a replacement."
            )
        }

        var appliedStyle = saved.style
        var updatedCredits = 0
        var result = try await CollectionCommands.change(project, c) { collections in
            let id = try CollectionCommands.find(collectionName, in: collections).id
            try collections.edit(id, "Apply Page Style") { collection in
                updatedCredits = collection.sources.filter { $0.kind == .film && $0.credit != nil }.count
                try collection.applyPageStyle(
                    saved.style,
                    creditFontOverride: creditFontOverride,
                    subtitleFontOverride: subtitleFontOverride
                )
                appliedStyle = collection.effectivePageStyle()
            }
            return id
        }
        result["style"] = saved.name
        result["pageStyle"] = stylePayload(appliedStyle)
        result["updatedCredits"] = updatedCredits
        if !replacedFonts.isEmpty {
            result["replacedFonts"] = replacedFonts
        }
        return result
    }

    // MARK: - Payloads

    static func stylePayload(_ style: CollectionPageStyle) -> [String: Any] {
        var typography: [String: Any] = ["scale": style.creditTypography.scale]
        typography["creditFont"] = style.creditTypography.creditFont ?? NSNull()
        typography["subtitleFont"] = style.creditTypography.subtitleFont ?? NSNull()
        var payload: [String: Any] = [
            "page": style.page.rawValue,
            "orientation": style.isPortrait ? "portrait" : "landscape",
            "layout": style.layout.kind.rawValue,
            "fit": style.fills ? "fill" : "whole",
            "fills": style.fills,
            "margin": style.margin,
            "captions": style.captioned,
            "credits": style.credited,
            "creditTypography": typography,
            "summary": style.summary,
        ]
        if case .contactSheet(let columns) = style.layout {
            payload["columns"] = columns
        }
        return payload
    }

    static func savedStylePayload(_ saved: SavedCollectionPageStyle) -> [String: Any] {
        var payload = stylePayload(saved.style)
        payload["name"] = saved.name
        let missing = saved.style.missingFonts(in: FrameCredit.fontFamilies)
        if !missing.isEmpty {
            payload["missingFonts"] = missing
        }
        return payload
    }
}

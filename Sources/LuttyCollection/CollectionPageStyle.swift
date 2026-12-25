import CoreText
import Foundation
import LuttyCore
import LuttyFoundation

/// Standard page sizes for a collection's PDF proof.
public enum CollectionPageSize: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
    case a4, a5, letter, square

    public var displayTitle: String {
        switch self {
        case .a4: "A4"
        case .a5: "A5"
        case .letter: "Letter"
        case .square: "Square"
        }
    }
}

/// How pictures are arranged on each page of a collection's PDF proof.
public enum CollectionPageLayout: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Equatable, Hashable, CaseIterable, Sendable {
        case single
        case pair
        case contactSheet = "contact-sheet"

        public var displayTitle: String {
            switch self {
            case .single: "Single"
            case .pair: "Pair"
            case .contactSheet: "Contact Sheet"
            }
        }
    }

    public static let contactSheetColumns: ClosedRange<Int> = 2...6
    public static let defaultContactSheetColumns = 4

    case single
    case pair
    case contactSheet(columns: Int)

    public var kind: Kind {
        switch self {
        case .single: .single
        case .pair: .pair
        case .contactSheet: .contactSheet
        }
    }

    public var columns: Int? {
        if case .contactSheet(let count) = self { return count }
        return nil
    }

    public func validated() throws -> CollectionPageLayout {
        if case .contactSheet(let count) = self {
            guard Self.contactSheetColumns.contains(count) else {
                throw LuttyError.message("Choose from \(Self.contactSheetColumns.lowerBound) to \(Self.contactSheetColumns.upperBound) columns for a contact sheet.")
            }
        }
        return self
    }

    private enum CodingKeys: String, CodingKey {
        case kind, columns
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .single:
            self = .single
        case .pair:
            self = .pair
        case .contactSheet:
            let cols = try container.decodeIfPresent(Int.self, forKey: .columns) ?? Self.defaultContactSheetColumns
            self = try CollectionPageLayout.contactSheet(columns: cols).validated()
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        if case .contactSheet(let count) = self {
            try container.encode(count, forKey: .columns)
        }
    }
}

/// Reusable page setup and credit typography for a collection's PDF proof.
///
/// Holds layout preferences and font choices only — never file names, film titles, timestamps,
/// dialogue, private notes or subtitle file paths.
public struct CollectionPageStyle: Codable, Equatable, Hashable, Sendable {
    /// Fonts and text scale applied to film credits when a page style is used.
    public struct CreditTypography: Codable, Equatable, Hashable, Sendable {
        public static let scales: ClosedRange<Double> = 0.75...1.5
        public static let defaultScale: Double = 1.0
        public static let maxFontNameLength = 200

        /// Nil uses `FrameCredit.defaultFont` ("Charter").
        public var creditFont: String?
        /// Nil uses `FrameCredit.defaultFont` ("Charter").
        public var subtitleFont: String?
        public var scale: Double

        public init(
            creditFont: String? = nil,
            subtitleFont: String? = nil,
            scale: Double = CreditTypography.defaultScale
        ) {
            self.creditFont = creditFont
            self.subtitleFont = subtitleFont
            self.scale = scale
        }

        private enum CodingKeys: String, CodingKey {
            case creditFont, subtitleFont, scale
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let rawCreditFont = try container.decodeIfPresent(String.self, forKey: .creditFont)
            let rawSubtitleFont = try container.decodeIfPresent(String.self, forKey: .subtitleFont)
            let rawScale = try container.decodeIfPresent(Double.self, forKey: .scale) ?? Self.defaultScale
            let candidate = CreditTypography(
                creditFont: rawCreditFont,
                subtitleFont: rawSubtitleFont,
                scale: rawScale
            )
            self = try candidate.validated()
        }

        public func validated() throws -> CreditTypography {
            guard scale.isFinite, Self.scales.contains(scale) else {
                throw LuttyError.message("Choose a credit text scale from 0.75 to 1.5.")
            }
            let cleanCredit = try Self.validateFontName(creditFont, label: "title font")
            let cleanSubtitle = try Self.validateFontName(subtitleFont, label: "subtitle font")
            return CreditTypography(
                creditFont: cleanCredit,
                subtitleFont: cleanSubtitle,
                scale: scale
            )
        }

        private static func validateFontName(_ raw: String?, label: String) throws -> String? {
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
    }

    public static let margins: ClosedRange<Double> = 0.0...50.0
    public static let defaultMargin: Double = 15.0

    public var page: CollectionPageSize
    public var isPortrait: Bool
    /// Millimetres on every side.
    public var margin: Double
    /// Each page's number, file name and time, in the bottom margin.
    public var captioned: Bool
    public var credited: Bool
    public var creditTypography: CreditTypography
    public var layout: CollectionPageLayout
    /// False fits the whole picture; true fills its space and crops around the focal point.
    public var fills: Bool

    public init(
        page: CollectionPageSize = .a4,
        isPortrait: Bool = false,
        margin: Double = CollectionPageStyle.defaultMargin,
        captioned: Bool = false,
        credited: Bool = false,
        creditTypography: CreditTypography = .init(),
        layout: CollectionPageLayout = .single,
        fills: Bool = false
    ) {
        self.page = page
        self.isPortrait = isPortrait
        self.margin = margin
        self.captioned = captioned
        self.credited = credited
        self.creditTypography = creditTypography
        self.layout = layout
        self.fills = fills
    }

    private enum CodingKeys: String, CodingKey {
        case page, isPortrait, margin, captioned, credited, creditTypography, layout, columns, fills
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let page = try container.decode(CollectionPageSize.self, forKey: .page)
        let isPortrait = try container.decodeIfPresent(Bool.self, forKey: .isPortrait) ?? false
        let margin = try container.decodeIfPresent(Double.self, forKey: .margin) ?? Self.defaultMargin
        let captioned = try container.decodeIfPresent(Bool.self, forKey: .captioned) ?? false
        let credited = try container.decodeIfPresent(Bool.self, forKey: .credited) ?? false
        let typography = try container.decodeIfPresent(CreditTypography.self, forKey: .creditTypography) ?? .init()
        let layoutKind = try container.decodeIfPresent(CollectionPageLayout.Kind.self, forKey: .layout) ?? .single
        let rawColumns = try container.decodeIfPresent(Int.self, forKey: .columns)
        let layout: CollectionPageLayout = switch layoutKind {
        case .single: .single
        case .pair: .pair
        case .contactSheet: .contactSheet(columns: rawColumns ?? CollectionPageLayout.defaultContactSheetColumns)
        }
        let fills = try container.decodeIfPresent(Bool.self, forKey: .fills) ?? false
        let candidate = CollectionPageStyle(
            page: page,
            isPortrait: isPortrait,
            margin: margin,
            captioned: captioned,
            credited: credited,
            creditTypography: typography,
            layout: layout,
            fills: fills
        )
        self = try candidate.validated()
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(page, forKey: .page)
        try container.encode(isPortrait, forKey: .isPortrait)
        try container.encode(margin, forKey: .margin)
        try container.encode(captioned, forKey: .captioned)
        try container.encode(credited, forKey: .credited)
        try container.encode(creditTypography, forKey: .creditTypography)
        try container.encode(layout.kind, forKey: .layout)
        if case .contactSheet(let columns) = layout {
            try container.encode(columns, forKey: .columns)
        }
        try container.encode(fills, forKey: .fills)
    }

    public func validated() throws -> CollectionPageStyle {
        guard margin.isFinite, Self.margins.contains(margin) else {
            throw LuttyError.message("Choose a margin from 0 to 50 mm.")
        }
        let validatedTypography = try creditTypography.validated()
        let validatedLayout = try layout.validated()
        return CollectionPageStyle(
            page: page,
            isPortrait: isPortrait,
            margin: margin,
            captioned: captioned,
            credited: credited,
            creditTypography: validatedTypography,
            layout: validatedLayout,
            fills: fills
        )
    }

    /// One-line summary for menus and CLI output, such as `"A5 landscape · 12 mm · captions"`.
    public var summary: String {
        var parts: [String] = []
        if page == .square {
            parts.append(page.displayTitle)
        } else {
            parts.append("\(page.displayTitle) \(isPortrait ? "portrait" : "landscape")")
        }
        switch layout {
        case .single:
            break
        case .pair:
            parts.append("pair")
        case .contactSheet(let columns):
            parts.append("contact sheet (\(columns) columns)")
        }
        if fills { parts.append("fill") }
        if abs(margin.rounded() - margin) < 0.05 {
            parts.append("\(Int(margin.rounded())) mm")
        } else {
            parts.append(String(format: "%.1f mm", margin))
        }
        if captioned { parts.append("captions") }
        if credited { parts.append("credits") }
        if let fontSummary = typographySummary {
            parts.append(fontSummary)
        }
        return parts.joined(separator: " · ")
    }

    private var typographySummary: String? {
        let creditFont = creditTypography.creditFont
        let subtitleFont = creditTypography.subtitleFont
        var tokens: [String] = []
        if let creditFont, let subtitleFont, creditFont != subtitleFont {
            tokens.append("\(creditFont) / \(subtitleFont)")
        } else if let font = creditFont ?? subtitleFont {
            tokens.append(font)
        }
        if abs(creditTypography.scale - CreditTypography.defaultScale) >= 0.005 {
            tokens.append("\(Int((creditTypography.scale * 100).rounded()))%")
        }
        return tokens.isEmpty ? nil : tokens.joined(separator: " ")
    }

    /// Installed font family names on this Mac, sorted deterministically.
    public static func installedFontFamilies() -> [String] {
        let families = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
        return Set(families).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Distinct font family names referenced by this style that are not installed on this Mac.
    public func missingFonts(in installed: [String] = CollectionPageStyle.installedFontFamilies()) -> [String] {
        let available = Set(installed)
        var missing: [String] = []
        for family in [creditTypography.creditFont, creditTypography.subtitleFont].compactMap({ $0 }) {
            if !available.contains(family), !missing.contains(family) {
                missing.append(family)
            }
        }
        return missing
    }

    /// Missing font names broken down by credit role.
    public func missingFontRoles(
        in installed: [String] = CollectionPageStyle.installedFontFamilies()
    ) -> (creditFont: String?, subtitleFont: String?) {
        let available = Set(installed)
        let missingCredit = creditTypography.creditFont.flatMap { available.contains($0) ? nil : $0 }
        let missingSubtitle = creditTypography.subtitleFont.flatMap { available.contains($0) ? nil : $0 }
        return (missingCredit, missingSubtitle)
    }
}

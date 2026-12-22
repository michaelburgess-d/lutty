import Foundation
import Testing

/// Holds every text colour in `LuttyTheme` to 4.5:1 on every surface, in every theme.
///
/// The colours are read from the source, because the theme lives in a UI module this target doesn't link. A token
/// that can't be read fails the test, so rewriting one in another form can't quietly drop it from the check.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ThemeContrastTests {
    private enum Theme: String, CaseIterable {
        case neon = "Neon"
        case nearBlack = "Near Black"
        case graphite = "Graphite"
    }

    private static let surfaces = ["canvas", "chrome", "panel", "surface", "elevated", "popoverSurface"]
    private static let textTokens = [
        "primary", "secondary", "muted", "accent", "warning", "error", "success", "looksRailAccent",
    ]

    @Test func everyTextColourIsReadableOnEverySurface() throws {
        let source = try Self.themeSource()
        for theme in Theme.allCases {
            for token in Self.textTokens {
                let text = try Self.colour(token, theme: theme, in: source)
                for surface in Self.surfaces {
                    let ratio = Self.contrast(text, try Self.colour(surface, theme: theme, in: source))
                    #expect(ratio >= 4.5, "\(token) on \(surface) in \(theme.rawValue) is \(ratio):1")
                }
            }
        }
    }

    @Test func darkInkIsReadableOnTintedButtons() throws {
        let source = try Self.themeSource()
        for theme in Theme.allCases {
            let ink = try Self.colour("accentInk", theme: theme, in: source)
            for fill in ["accent", "error", "live"] {
                let ratio = Self.contrast(ink, try Self.colour(fill, theme: theme, in: source))
                #expect(ratio >= 4.5, "accentInk on \(fill) in \(theme.rawValue) is \(ratio):1")
            }
        }
    }

    /// `live` colours dots, icons and fills, never words, so it needs the 3:1 that graphics need.
    @Test func liveIndicatorIsVisibleOnEverySurface() throws {
        let source = try Self.themeSource()
        for theme in Theme.allCases {
            let live = try Self.colour("live", theme: theme, in: source)
            for surface in Self.surfaces {
                let ratio = Self.contrast(live, try Self.colour(surface, theme: theme, in: source))
                #expect(ratio >= 3, "live on \(surface) in \(theme.rawValue) is \(ratio):1")
            }
        }
    }

    @Test func contrastMatchesKnownValues() {
        #expect(abs(Self.contrast(0xFFFFFF, 0x000000) - 21) < 0.001)
        #expect(abs(Self.contrast(0x767676, 0xFFFFFF) - 4.54) < 0.01)
    }

    // MARK: - Reading the theme

    private static func themeSource() throws -> String {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/LuttyDesignSystem/LuttyTheme.swift"), encoding: .utf8
        )
    }

    /// The token's value in one theme. Neon shares Near Black's surfaces and may give its own value for the rest.
    private static func colour(_ token: String, theme: Theme, in source: String) throws -> Int {
        let start = try #require(
            source.range(of: "package static (var|let) \(token)\\b", options: .regularExpression),
            "LuttyTheme has no colour named \(token)"
        ).upperBound
        let end = source.range(of: "package static", range: start..<source.endIndex)?.lowerBound ?? source.endIndex
        let body = String(source[start..<end])

        // `rgb(0x…)` appears once for a fixed colour or Neon's own value, and twice for Neon followed by the rest.
        let fixed = values(#"\brgb\(0x([0-9A-Fa-f]{6})\)"#, in: body)
        let paired = values(#"surfaceColor\(obsidian: 0x([0-9A-Fa-f]{6}), graphite: 0x([0-9A-Fa-f]{6})\)"#, in: body)
        let value: Int? = switch theme {
        case .neon: fixed.first ?? paired.first
        case .nearBlack: paired.first ?? fixed.last
        case .graphite: paired.last ?? fixed.last
        }
        return try #require(value, "Can't read the value of \(token)")
    }

    private static func values(_ pattern: String, in text: String) -> [Int] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).flatMap { match in
            (1..<match.numberOfRanges).compactMap { index in
                Range(match.range(at: index), in: text).flatMap { Int(text[$0], radix: 16) }
            }
        }
    }

    // MARK: - WCAG contrast

    private static func luminance(_ colour: Int) -> Double {
        func channel(_ shift: Int) -> Double {
            let value = Double((colour >> shift) & 0xFF) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }

    private static func contrast(_ first: Int, _ second: Int) -> Double {
        let light = max(luminance(first), luminance(second))
        let dark = min(luminance(first), luminance(second))
        return (light + 0.05) / (dark + 0.05)
    }
}

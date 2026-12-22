import AppKit
import LuttyCore
import SwiftUI

/// Deterministic inspector-width-driven masthead sizing (`Plan 131`): shared uniformly across every tab's
/// multi-word switcher and single-title masthead so headers resize together cleanly as the inspector is resized.
package struct LuttyMastheadMetrics: Equatable, Hashable, Sendable {
    package let fontSize: CGFloat
    package let iconSize: CGFloat
    package let gap: CGFloat
    package let wordWidth: Font.Width

    package init(fontSize: CGFloat, iconSize: CGFloat, gap: CGFloat, wordWidth: Font.Width) {
        self.fontSize = fontSize
        self.iconSize = iconSize
        self.gap = gap
        self.wordWidth = wordWidth
    }
}

@MainActor
package enum LuttyTheme {
    package nonisolated static let railWidth: CGFloat = 56
    package nonisolated static let paneInset: CGFloat = 18
    package nonisolated static let inspectorMinWidth: CGFloat = 368
    package nonisolated static let inspectorMaxWidth: CGFloat = 396
    package static let bodyFont: Font = .system(size: 14)
    package static let secondaryFont: Font = .system(size: 12.5)
    package static let captionFont: Font = .system(size: 11)
    /// The smallest font for words. 11 pt is the floor for anything a person has to read.
    package static let microFont: Font = .system(size: 11)
    /// Uppercase group labels only ("ON AIR", "SHOTS"), never sentences or values.
    package static let eyebrowFont: Font = .system(size: 10, weight: .semibold)
    /// Symbols only, never words.
    package static let miniGlyphFont: Font = .system(size: 8.5, weight: .semibold)
    package static let sectionFont: Font = .system(size: 15.5, weight: .semibold)
    package static let titleFont: Font = .system(size: 21, weight: .semibold)
    package static let emptyStateHeadingFont: Font = .system(size: 18, weight: .semibold)
    package static let emptyStateGlyphFont: Font = .system(size: 32, weight: .light)
    package static let largeIconCompactFont: Font = .system(size: 15, weight: .medium)
    package static let largeIconRegularFont: Font = .system(size: 18, weight: .regular)
    package static let countdownFont: Font = .system(size: 96, weight: .bold).monospacedDigit()
    package static let stageTimerFont: Font = .system(size: 54, weight: .semibold).monospacedDigit()

    /// Unified 3-tier optical icon scale (`DESIGN-GUIDE.md §5.2`, uniform 1.5 pt stroke family).
    package static let iconSmallFont: Font = .system(size: 13, weight: .regular)
    package static let iconMediumFont: Font = .system(size: 15, weight: .medium)
    package static let iconRailFont: Font = .system(size: 18, weight: .regular)

    /// Typography and geometry tokens for the Menu Bar Companion popover and its live controls (`Plan 131`).
    package static let popoverTitleFont: Font = .system(size: 14, weight: .semibold)
    package static let popoverSectionFont: Font = .system(size: 11.5, weight: .semibold)
    package static let statusPillFont: Font = .system(size: 11, weight: .semibold).monospacedDigit()
    package static let deckIconFont: Font = .system(size: 15, weight: .semibold)
    package static let deckLabelFont: Font = .system(size: 11, weight: .medium)
    package nonisolated static let menuBarPopoverWidth: CGFloat = 368
    package nonisolated static let menuBarPopoverMaxContentHeight: CGFloat = 620
    package nonisolated static let schematicCornerRadius: CGFloat = 2
    package static var popoverNSBackgroundColor: NSColor { NSColor(panel) }

    /// Deterministic inspector-width-driven masthead metrics (`Plan 131`), applied identically to all tabs.
    package nonisolated static func mastheadMetrics(forInspectorWidth width: CGFloat) -> LuttyMastheadMetrics {
        if width >= 430 {
            LuttyMastheadMetrics(fontSize: 19, iconSize: 13, gap: 12, wordWidth: .standard)
        } else if width >= 375 {
            LuttyMastheadMetrics(fontSize: 17, iconSize: 12, gap: 10, wordWidth: .standard)
        } else if width >= 335 {
            LuttyMastheadMetrics(fontSize: 15, iconSize: 11, gap: 8, wordWidth: .standard)
        } else {
            LuttyMastheadMetrics(fontSize: 13.5, iconSize: 10, gap: 6, wordWidth: .condensed)
        }
    }

    package nonisolated static func mastheadFont(forInspectorWidth width: CGFloat) -> Font {
        mastheadFont(for: mastheadMetrics(forInspectorWidth: width))
    }

    package nonisolated static func mastheadIconFont(forInspectorWidth width: CGFloat) -> Font {
        mastheadIconFont(for: mastheadMetrics(forInspectorWidth: width))
    }

    package nonisolated static func mastheadFont(for metrics: LuttyMastheadMetrics) -> Font {
        .system(size: metrics.fontSize, weight: .semibold).width(metrics.wordWidth)
    }

    package nonisolated static func mastheadIconFont(for metrics: LuttyMastheadMetrics) -> Font {
        .system(size: metrics.iconSize, weight: .semibold)
    }

    package nonisolated static func wordSwitcherFont(size: CGFloat, width: Font.Width) -> Font {
        .system(size: size, weight: .semibold).width(width)
    }

    package nonisolated static func wordSwitcherIconFont(size: CGFloat) -> Font {
        .system(size: size, weight: .semibold)
    }

    package nonisolated static let actionMinSize: CGFloat = 32
    package nonisolated static let segmentMinHeight: CGFloat = 28
    package nonisolated static let trayControlSize = CGSize(width: 28, height: 26)
    package nonisolated static let trayGlyphSize: CGFloat = 13
    package nonisolated static let playButtonSize = CGSize(width: 28, height: 28)
    package nonisolated static let heroCornerRadius: CGFloat = 16
    package nonisolated static let panelCornerRadius: CGFloat = 12
    package nonisolated static let cardCornerRadius: CGFloat = 10
    package nonisolated static let controlCornerRadius: CGFloat = 8
    package nonisolated static let fieldCornerRadius: CGFloat = 7
    package nonisolated static let badgeCornerRadius: CGFloat = 5
    package nonisolated static let microCornerRadius: CGFloat = 3
    package nonisolated static let sectionSpacing: CGFloat = 20
    package nonisolated static let controlSpacing: CGFloat = 12
    package nonisolated static let rowSpacing: CGFloat = 8
    package nonisolated static let groupIndent: CGFloat = 12
    package nonisolated static let disabledOpacity: Double = 0.45

    package static func inspectorWidth(windowWidth: CGFloat) -> CGFloat {
        LayoutPreferences.automaticInspectorWidth(windowWidth: windowWidth)
    }

    package static var isNeon: Bool {
        LuttyDesignPreferences.shared.appearance == .neon
    }

    // MARK: - 5-Step Tonal Elevation Ramp (`DESIGN-GUIDE.md §2.1`)

    /// 01 · Canvas — obsidian dark-room viewport, recessed segmented tracks & search fields.
    package static var canvas: Color { surfaceColor(obsidian: 0x050507, graphite: 0x111216) }
    /// 02 · Chrome (`rail`) — top strip, transport bar, timeline track & bottom status tray.
    package static var chrome: Color { surfaceColor(obsidian: 0x0A0B0E, graphite: 0x17191E) }
    package static var rail: Color { chrome }
    /// 03 · Panel (`inspector`) — inspector & navigation rail backdrop.
    package static var panel: Color { surfaceColor(obsidian: 0x0F1014, graphite: 0x1E2026) }
    package static var inspector: Color { panel }
    /// 04 · Surface — resting tonal buttons, cards, pickers, scrubber wells & quiet notices.
    package static var surface: Color { surfaceColor(obsidian: 0x171920, graphite: 0x272A32) }
    /// 05 · Elevated (`raised`) — hover lifts, selected tonal cards & active segmented pills.
    package static var elevated: Color { surfaceColor(obsidian: 0x20232C, graphite: 0x313540) }
    package static var raised: Color { elevated }
    /// Floating popover / tooltip surface.
    package static var popoverSurface: Color { surfaceColor(obsidian: 0x272B36, graphite: 0x383D4A) }

    /// Quiet structural hairline used only between major pane regions (never around individual controls).
    package static var subtleHairline: Color {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            ? surfaceColor(obsidian: 0x808792, graphite: 0x9299A5)
            : Color.white.opacity(0.06)
    }

    /// Structural hairline / high-contrast control stroke fallback.
    package static var divider: Color {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            ? surfaceColor(obsidian: 0x808792, graphite: 0x9299A5)
            : surfaceColor(obsidian: 0x22252D, graphite: 0x373B46)
    }

    /// Text colours. `ThemeContrastTests` holds every one to 4.5:1 on every surface above, in every theme.
    package static let primary = rgb(0xF0F1F3)
    /// `primary` for AppKit text.
    package static var primaryNSColor: NSColor { NSColor(primary) }
    package static var secondary: Color { surfaceColor(obsidian: 0xA9AFBC, graphite: 0xB4BAC6) }
    package static var muted: Color { surfaceColor(obsidian: 0x8E94A3, graphite: 0xA2A9BA) }

    /// Primary CTA accent (Electric Sky in Neon mode; calm studio blue in Near Black / Graphite).
    package static var accent: Color {
        isNeon ? rgb(0x38C7FF) : surfaceColor(obsidian: 0x72A6FF, graphite: 0x82B0FF)
    }

    /// High-contrast dark ink foreground placed atop solid `accent` primary CTAs.
    package static var accentInk: Color {
        isNeon ? rgb(0x04131E) : rgb(0x071120)
    }

    /// Semantic status colours tuned for Near Black/Graphite and luminous Neon modes.
    package static var warning: Color { isNeon ? rgb(0xFFA142) : surfaceColor(obsidian: 0xE0A85B, graphite: 0xE8B468) }
    package static var error: Color { isNeon ? rgb(0xFF5C72) : surfaceColor(obsidian: 0xE07373, graphite: 0xF08C8C) }
    package static var success: Color { isNeon ? rgb(0x52EB8C) : surfaceColor(obsidian: 0x7EC48F, graphite: 0x8BD09B) }
    /// High-clarity live / recording indicator red: dots, icons and fills. Words beside it use `primary`.
    package static var live: Color { isNeon ? rgb(0xFF3B5C) : surfaceColor(obsidian: 0xE5484D, graphite: 0xEF5358) }

    /// Lines drawn over a picture or timeline to show position, such as safe areas, held frames and keyframes.
    package static var guide: Color { isNeon ? rgb(0x4DE8F0) : surfaceColor(obsidian: 0x5CC8D6, graphite: 0x6CD2DF) }
    /// Marks a person sets or drags on a timeline, such as the volume line.
    package static var marker: Color { isNeon ? rgb(0xFFE14D) : surfaceColor(obsidian: 0xE8CB5A, graphite: 0xF0D56C) }

    /// Look / Styles tab accent (used in both rail tinting and tonal grading controls).
    package static var looksRailAccent: Color { isNeon ? rgb(0xCC7AFF) : surfaceColor(obsidian: 0xB599DB, graphite: 0xB99EDE) }

    /// Desaturated dark-room chromatic sweep for the 2D RGB Colour Balance wheel (0 deg Red -> 360 deg Red).
    package static let colourWheelSpectrum: [Color] = [
        rgb(0xE65C61).opacity(0.46), // 0 deg Red (right)
        rgb(0xB866E0).opacity(0.42), // 60 deg Magenta (bottom-right)
        rgb(0x5C9EF5).opacity(0.46), // 120 deg Blue (bottom-left)
        rgb(0x4DCCD6).opacity(0.42), // 180 deg Cyan (left)
        rgb(0x61D67A).opacity(0.46), // 240 deg Green (top-left)
        rgb(0xE6B857).opacity(0.42), // 300 deg Yellow (top-right)
        rgb(0xE65C61).opacity(0.46), // 360 deg Red
    ]

    /// Height of a labelled control row and of the control in it, so every form row in the inspector is the same.
    package nonisolated static let formRowHeight: CGFloat = 30
    package nonisolated static let formControlHeight: CGFloat = 30
    /// Least width of the value control in a labelled row.
    package nonisolated static let formFieldWidth: CGFloat = 150

    /// Calm tonal control surface (`DESIGN-GUIDE.md §1`, §2.1): uses luminance elevation (`surface` -> `elevated`)
    /// rather than wireframe borders. Under macOS Increase Contrast or Differentiate Without Color, automatically
    /// steps up crisp neutral outlines so accessibility never relies on fill subtlety alone.
    package static func optionSurface(selected: Bool, cornerRadius: CGFloat = controlCornerRadius) -> some View {
        LuttyOptionSurface(selected: selected, cornerRadius: cornerRadius)
    }

    private static func surfaceColor(obsidian: Int, graphite: Int) -> Color {
        rgb(LuttyDesignPreferences.shared.appearance == .graphite ? graphite : obsidian)
    }

    package static func rgb(_ value: Int) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 255) / 255,
              green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}

/// Draws `LuttyTheme.optionSurface` using calm tonal elevation (zero wireframe cages at default contrast).
/// With Increase Contrast or Differentiate Without Color, adds clear neutral outlines for legibility.
package struct LuttyOptionSurface: View {
    package let selected: Bool
    package var cornerRadius: CGFloat = LuttyTheme.controlCornerRadius

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    package init(selected: Bool, cornerRadius: CGFloat = LuttyTheme.controlCornerRadius) {
        self.selected = selected
        self.cornerRadius = cornerRadius
    }

    package var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        let emphasise = differentiateWithoutColor || contrast == .increased
        ZStack {
            if selected {
                shape.fill(LuttyTheme.elevated)
                if emphasise {
                    shape.strokeBorder(LuttyTheme.primary, lineWidth: 2)
                } else {
                    shape.strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
                }
            } else {
                shape.fill(LuttyTheme.surface)
                if emphasise {
                    shape.strokeBorder(LuttyTheme.divider, lineWidth: 1)
                }
            }
        }
    }
}

import AppKit
import LuttyCore
import SwiftUI

@MainActor
enum LuttyTheme {
    nonisolated static let railWidth: CGFloat = 56
    nonisolated static let paneInset: CGFloat = 18
    nonisolated static let inspectorMinWidth: CGFloat = 368
    nonisolated static let inspectorMaxWidth: CGFloat = 396
    static let bodyFont: Font = .system(size: 14)
    static let secondaryFont: Font = .system(size: 12.5)
    static let captionFont: Font = .system(size: 11)
    static let microFont: Font = .system(size: 10)
    static let miniGlyphFont: Font = .system(size: 8.5, weight: .semibold)
    static let sectionFont: Font = .system(size: 15.5, weight: .semibold)
    static let titleFont: Font = .system(size: 21, weight: .semibold)
    static let emptyStateHeadingFont: Font = .system(size: 18, weight: .semibold)
    static let emptyStateGlyphFont: Font = .system(size: 32, weight: .light)
    static let largeIconCompactFont: Font = .system(size: 15, weight: .medium)
    static let largeIconRegularFont: Font = .system(size: 18, weight: .regular)
    static let countdownFont: Font = .system(size: 96, weight: .bold).monospacedDigit()
    static let stageTimerFont: Font = .system(size: 54, weight: .semibold).monospacedDigit()

    /// Unified 3-tier optical icon scale (`DESIGN-GUIDE.md §5.2`, uniform 1.5 pt stroke family).
    static let iconSmallFont: Font = .system(size: 13, weight: .regular)
    static let iconMediumFont: Font = .system(size: 15, weight: .medium)
    static let iconRailFont: Font = .system(size: 18, weight: .regular)

    nonisolated static let actionMinSize: CGFloat = 32
    nonisolated static let segmentMinHeight: CGFloat = 28
    nonisolated static let trayControlSize = CGSize(width: 28, height: 26)
    nonisolated static let trayGlyphSize: CGFloat = 13
    nonisolated static let playButtonSize = CGSize(width: 26, height: 26)
    nonisolated static let heroCornerRadius: CGFloat = 16
    nonisolated static let panelCornerRadius: CGFloat = 12
    nonisolated static let cardCornerRadius: CGFloat = 10
    nonisolated static let controlCornerRadius: CGFloat = 8
    nonisolated static let fieldCornerRadius: CGFloat = 7
    nonisolated static let badgeCornerRadius: CGFloat = 5
    nonisolated static let microCornerRadius: CGFloat = 3
    nonisolated static let sectionSpacing: CGFloat = 20
    nonisolated static let controlSpacing: CGFloat = 12
    nonisolated static let rowSpacing: CGFloat = 8
    nonisolated static let groupIndent: CGFloat = 12
    nonisolated static let disabledOpacity: Double = 0.45

    static func inspectorWidth(windowWidth: CGFloat) -> CGFloat {
        LayoutPreferences.automaticInspectorWidth(windowWidth: windowWidth)
    }

    static var isNeon: Bool {
        LuttySettings.shared.appearance == .neon
    }

    // MARK: - 5-Step Tonal Elevation Ramp (`DESIGN-GUIDE.md §2.1`)

    /// 01 · Canvas — obsidian dark-room viewport, recessed segmented tracks & search fields.
    static var canvas: Color { surfaceColor(obsidian: 0x050507, graphite: 0x111216) }
    /// 02 · Chrome (`rail`) — top strip, transport bar, timeline track & bottom status tray.
    static var chrome: Color { surfaceColor(obsidian: 0x0A0B0E, graphite: 0x17191E) }
    static var rail: Color { chrome }
    /// 03 · Panel (`inspector`) — inspector & navigation rail backdrop.
    static var panel: Color { surfaceColor(obsidian: 0x0F1014, graphite: 0x1E2026) }
    static var inspector: Color { panel }
    /// 04 · Surface — resting tonal buttons, cards, pickers, scrubber wells & quiet notices.
    static var surface: Color { surfaceColor(obsidian: 0x171920, graphite: 0x272A32) }
    /// 05 · Elevated (`raised`) — hover lifts, selected tonal cards & active segmented pills.
    static var elevated: Color { surfaceColor(obsidian: 0x20232C, graphite: 0x313540) }
    static var raised: Color { elevated }
    /// Floating popover / tooltip surface.
    static var popoverSurface: Color { surfaceColor(obsidian: 0x272B36, graphite: 0x383D4A) }

    /// Quiet structural hairline used only between major pane regions (never around individual controls).
    static var subtleHairline: Color {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            ? surfaceColor(obsidian: 0x808792, graphite: 0x9299A5)
            : Color.white.opacity(0.06)
    }

    /// Structural hairline / high-contrast control stroke fallback.
    static var divider: Color {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            ? surfaceColor(obsidian: 0x808792, graphite: 0x9299A5)
            : surfaceColor(obsidian: 0x22252D, graphite: 0x373B46)
    }

    static let primary = rgb(0xF0F1F3)
    static let secondary = rgb(0x9CA2B0)
    static let muted = rgb(0x666C7A)

    /// Primary CTA accent (Electric Sky in Neon mode; calm studio blue in Near Black / Graphite).
    static var accent: Color {
        isNeon ? rgb(0x38C7FF) : rgb(0x72A6FF)
    }

    /// High-contrast dark ink foreground placed atop solid `accent` primary CTAs.
    static var accentInk: Color {
        isNeon ? rgb(0x04131E) : rgb(0x071120)
    }

    /// Semantic status colours tuned for Near Black/Graphite and luminous Neon modes.
    static var warning: Color { isNeon ? rgb(0xFFA142) : surfaceColor(obsidian: 0xE0A85B, graphite: 0xE8B468) }
    static var error: Color { isNeon ? rgb(0xFF5C72) : surfaceColor(obsidian: 0xE07373, graphite: 0xEA8080) }
    static var success: Color { isNeon ? rgb(0x52EB8C) : surfaceColor(obsidian: 0x7EC48F, graphite: 0x8BD09B) }
    /// High-clarity live / recording indicator red.
    static var live: Color { isNeon ? rgb(0xFF3B5C) : surfaceColor(obsidian: 0xE5484D, graphite: 0xEF5358) }

    /// Desaturated dark-room chromatic sweep for the 2D RGB Colour Balance wheel (0 deg Red -> 360 deg Red).
    static let colourWheelSpectrum: [Color] = [
        rgb(0xE65C61).opacity(0.46), // 0 deg Red (right)
        rgb(0xB866E0).opacity(0.42), // 60 deg Magenta (bottom-right)
        rgb(0x5C9EF5).opacity(0.46), // 120 deg Blue (bottom-left)
        rgb(0x4DCCD6).opacity(0.42), // 180 deg Cyan (left)
        rgb(0x61D67A).opacity(0.46), // 240 deg Green (top-left)
        rgb(0xE6B857).opacity(0.42), // 300 deg Yellow (top-right)
        rgb(0xE65C61).opacity(0.46), // 360 deg Red
    ]

    /// Per-tab accents (`DESIGN-GUIDE.md §2.3`): luminous neon hues in Neon mode, calm pastels otherwise.
    static func railAccent(for page: Page) -> Color {
        if isNeon {
            switch page {
            case .media: rgb(0x35D6FF)       // Neon Cyan
            case .looks: rgb(0xCC7AFF)       // Electric Violet
            case .touchUp: rgb(0x2BE8C8)     // Neon Mint
            case .picture: rgb(0x2BE8C8)     // Neon Mint
            case .video: rgb(0x3DE3FF)       // Aqua Pulse
            case .videoEffects: rgb(0x3DE3FF)
            case .audio: rgb(0x3DE3FF)       // Aqua Pulse
            case .text: rgb(0xFFD25A)        // Luminous Gold
            case .record: rgb(0xFF5484)      // Neon Coral
            case .unify: rgb(0x6B9CFF)       // Electric Cobalt
            case .batch: rgb(0x88A6FF)       // Electric Periwinkle
            case .export: rgb(0xFFA142)      // Solar Amber
            case .settings: rgb(0x52EB8C)    // Neon Emerald
            case .help: rgb(0x6BB6FF)        // Electric Sky
            case .generation: rgb(0x7AB8FF)  // Luminous Cloud Blue
            case .automation: rgb(0x4EE6B8)  // Neon Mint-Sage
            case .updates: rgb(0x6BB6FF)
            }
        } else {
            switch page {
            case .media: rgb(0x82ABC5)      // TabMedia.svg cerulean
            case .looks: rgb(0xB599DB)      // TabStyles.svg lavender
            case .touchUp: rgb(0x81ABAA)    // TabPicture.svg sea-glass teal
            case .picture: rgb(0x81ABAA)    // TabPicture.svg sea-glass teal
            case .video: rgb(0x8AC4CE)      // Video aqua-cyan
            case .videoEffects: rgb(0x8AC4CE)
            case .audio: rgb(0x8AC4CE)      // TabAudio.svg aqua-cyan
            case .text: rgb(0xAF9D7F)       // TabText.svg warm parchment
            case .record: rgb(0xD98282)     // Record muted coral-rose
            case .unify: rgb(0x7FA1C3)      // TabUnify.svg steel blue
            case .batch: rgb(0x96A6C9)      // TabBatch.svg periwinkle slate
            case .export: rgb(0xC19D78)     // TabExport.svg warm amber
            case .settings: rgb(0xA0B197)   // TabSettings.svg sage green
            case .help: rgb(0x8CA9DB)       // TabHelp.svg cornflower blue
            case .generation: rgb(0x8CB6E3) // TabGeneration.svg cloud sky-periwinkle
            case .automation: rgb(0x90B6AC) // TabAutomation.svg mint sage
            case .updates: rgb(0x8CA9DB)    // TabHelp.svg cornflower blue
            }
        }
    }

    /// Height of a labelled control row and of the control in it, so every form row in the inspector is the same.
    nonisolated static let formRowHeight: CGFloat = 30
    nonisolated static let formControlHeight: CGFloat = 30
    /// Least width of the value control in a labelled row.
    nonisolated static let formFieldWidth: CGFloat = 150

    /// Calm tonal control surface (`DESIGN-GUIDE.md §1`, §2.1): uses luminance elevation (`surface` -> `elevated`)
    /// rather than wireframe borders. Under macOS Increase Contrast or Differentiate Without Color, automatically
    /// steps up crisp neutral outlines so accessibility never relies on fill subtlety alone.
    static func optionSurface(selected: Bool, cornerRadius: CGFloat = controlCornerRadius) -> some View {
        LuttyOptionSurface(selected: selected, cornerRadius: cornerRadius)
    }

    private static func surfaceColor(obsidian: Int, graphite: Int) -> Color {
        rgb(LuttySettings.shared.appearance == .graphite ? graphite : obsidian)
    }

    private static func rgb(_ value: Int) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 255) / 255,
              green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}

/// Draws `LuttyTheme.optionSurface` using calm tonal elevation (zero wireframe cages at default contrast).
/// With Increase Contrast or Differentiate Without Color, adds clear neutral outlines for legibility.
struct LuttyOptionSurface: View {
    let selected: Bool
    var cornerRadius: CGFloat = LuttyTheme.controlCornerRadius

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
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

import AppKit
import LuttyCore
import SwiftUI

@MainActor
enum LuttyTheme {
    nonisolated static let railWidth: CGFloat = 56
    nonisolated static let paneInset: CGFloat = 18
    nonisolated static let inspectorMinWidth: CGFloat = 368
    nonisolated static let inspectorMaxWidth: CGFloat = 396
    static let bodyFont: Font = .system(size: 15)
    static let secondaryFont: Font = .system(size: 13)
    static let captionFont: Font = .system(size: 11)
    static let microFont: Font = .system(size: 10)
    static let miniGlyphFont: Font = .system(size: 8.5, weight: .semibold)
    static let sectionFont: Font = .system(size: 17, weight: .semibold)
    static let titleFont: Font = .system(size: 23, weight: .semibold)
    static let emptyStateGlyphFont: Font = .system(size: 32, weight: .light)
    static let largeIconCompactFont: Font = .system(size: 18, weight: .medium)
    static let largeIconRegularFont: Font = .system(size: 24, weight: .medium)
    static let countdownFont: Font = .system(size: 96, weight: .bold).monospacedDigit()
    static let stageTimerFont: Font = .system(size: 54, weight: .semibold).monospacedDigit()
    nonisolated static let actionMinSize: CGFloat = 32
    nonisolated static let segmentMinHeight: CGFloat = 28
    nonisolated static let trayControlSize = CGSize(width: 30, height: 28)
    nonisolated static let trayGlyphSize: CGFloat = 15
    nonisolated static let playButtonSize = CGSize(width: 26, height: 26)
    nonisolated static let panelCornerRadius: CGFloat = 12
    nonisolated static let controlCornerRadius: CGFloat = 8
    nonisolated static let fieldCornerRadius: CGFloat = 6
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
    static var canvas: Color { color(0x040405, 0x121315) }
    static var rail: Color { color(0x080809, 0x181A1D) }
    static var inspector: Color { color(0x0B0B0D, 0x202227) }
    static var raised: Color { color(0x15161A, 0x2A2C32) }
    static var divider: Color {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            ? color(0x808792, 0x9299A5) : color(0x292B32, 0x3E424B)
    }
    static let primary = rgb(0xF0F1F3)
    static let secondary = rgb(0xB6BAC3)
    static let accent = rgb(0x72A6FF)
    /// Muted semantic status colours tuned for dark inspector surfaces (Plan 100).
    static var warning: Color { color(0xE0A85B, 0xE8B468) }
    static var error: Color { color(0xE07373, 0xEA8080) }
    static var success: Color { color(0x7EC48F, 0x8BD09B) }
    /// High-clarity live / recording indicator red.
    static var live: Color { color(0xE5484D, 0xEF5358) }

    /// Per-tab rail accent tokens derived from each tab's masthead artwork SVG palette (`IDEAS #2`).
    static func railAccent(for page: Page) -> Color {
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

    /// Height of a labelled control row and of the control in it, so every form row in the inspector is the same.
    nonisolated static let formRowHeight: CGFloat = 30
    nonisolated static let formControlHeight: CGFloat = 30
    /// Least width of the value control in a labelled row. The controls end at the pane's trailing edge and most
    /// are this wide, so their leading edges line up too; a long value grows toward the label.
    nonisolated static let formFieldWidth: CGFloat = 150

    /// The surface behind an option, a button or a row. It is flat and dark: an unselected surface is a hairline
    /// on the pane's own background, and a selected one is an accent outline over a faint tint. `raised` is for
    /// surfaces that float over other content, such as tooltips, and is not used for controls.
    static func optionSurface(selected: Bool, cornerRadius: CGFloat = controlCornerRadius) -> some View {
        LuttyOptionSurface(selected: selected, cornerRadius: cornerRadius)
    }

    private static func color(_ nearBlack: Int, _ graphite: Int) -> Color {
        rgb(LuttySettings.shared.appearance == .nearBlack ? nearBlack : graphite)
    }

    private static func rgb(_ value: Int) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 255) / 255,
              green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}

/// Draws `LuttyTheme.optionSurface`. With Increase Contrast or Differentiate Without Color, a selected surface has
/// a heavier outline in the text colour, so it does not rely on the accent hue.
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
                shape.fill(LuttyTheme.accent.opacity(0.07))
                shape.strokeBorder(emphasise ? LuttyTheme.primary : LuttyTheme.accent, lineWidth: emphasise ? 2.5 : 1.5)
            } else {
                shape.strokeBorder(LuttyTheme.divider, lineWidth: 1)
            }
        }
    }
}

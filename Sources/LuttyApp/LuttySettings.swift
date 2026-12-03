import AppKit
import LuttyCore
import SwiftUI

struct TooltipPreferences: Codable, Equatable {
    enum Visibility: String, CaseIterable, Codable, Identifiable {
        case timed, whileHovered, off

        var id: Self { self }

        var title: String {
            switch self {
            case .timed: "Timed"
            case .whileHovered: "While Hovered"
            case .off: "Off"
            }
        }
    }

    var visibility = Visibility.timed
    var delay = 0.3
    var duration = 1.0
    static let fadeDuration = 0.5
}

enum LuttyAppearance: String, CaseIterable, Codable, Identifiable {
    case nearBlack, graphite

    var id: Self { self }
    var title: String { self == .nearBlack ? "Near Black" : "Graphite" }
}

@MainActor
final class LuttySettings: ObservableObject {
    static let shared = LuttySettings()
    static let defaultStylePreviewDelay = 0.5

    private struct StoredSettings: Codable {
        var tooltips = TooltipPreferences()
        var appearance = LuttyAppearance.nearBlack
        var shortcuts = ShortcutProfile()
        var showArt: Bool? = nil
        var stylePreviewDelay: Double? = nil
        var tooltipTimingVersion: Int? = nil
        var ffmpegPath: String? = nil
        var ffprobePath: String? = nil
    }

    private let defaults: UserDefaults
    private let storageKey = "LuttyPreferences.v1"
    @Published var tooltips: TooltipPreferences { didSet { OptionTooltips.dismissAll(); save() } }
    @Published var appearance: LuttyAppearance { didSet { OptionTooltips.dismissAll(); save() } }
    @Published var shortcuts: ShortcutProfile { didSet { save() } }
    @Published var showArt: Bool { didSet { save() } }
    @Published var stylePreviewDelay: Double { didSet { save() } }
    @Published private(set) var ffmpegPath: String?
    @Published private(set) var ffprobePath: String?
    var isRecordingShortcut = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode(StoredSettings.self, from: $0) }
            ?? StoredSettings()
        var timing = stored.tooltips
        if stored.tooltipTimingVersion == nil && timing.duration == 0.5 {
            timing.duration = TooltipPreferences().duration
        }
        tooltips = timing
        let previewDelay = stored.stylePreviewDelay ?? Self.defaultStylePreviewDelay
        stylePreviewDelay = previewDelay.isFinite ? min(2, max(0, previewDelay)) : Self.defaultStylePreviewDelay
        appearance = stored.appearance
        showArt = stored.showArt ?? true
        ffmpegPath = stored.ffmpegPath
        ffprobePath = stored.ffprobePath
        shortcuts = stored.shortcuts.validationProblems().isEmpty ? stored.shortcuts : ShortcutProfile()
        MediaFormats.setToolPaths(ffmpeg: ffmpegPath, ffprobe: ffprobePath)
    }

    func configureMediaTools(ffmpeg: String, ffprobe: String) {
        let encoder = ffmpeg.trimmingCharacters(in: .whitespacesAndNewlines)
        let probe = ffprobe.trimmingCharacters(in: .whitespacesAndNewlines)
        ffmpegPath = encoder.isEmpty ? nil : encoder
        ffprobePath = probe.isEmpty ? nil : probe
        MediaFormats.setToolPaths(ffmpeg: ffmpegPath, ffprobe: ffprobePath)
        save()
    }

    private func save() {
        let stored = StoredSettings(tooltips: tooltips, appearance: appearance, shortcuts: shortcuts, showArt: showArt,
                                    stylePreviewDelay: stylePreviewDelay, tooltipTimingVersion: 1,
                                    ffmpegPath: ffmpegPath, ffprobePath: ffprobePath)
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: storageKey)
        }
    }
}

@MainActor
enum LuttyTheme {
    static let railWidth: CGFloat = 48
    static let paneInset: CGFloat = 18
    static let bodyFont: Font = .system(size: 15)
    static let secondaryFont: Font = .system(size: 13)
    static let sectionFont: Font = .system(size: 16, weight: .semibold)
    static let titleFont: Font = .system(size: 23, weight: .semibold)

    static func inspectorWidth(windowWidth: CGFloat) -> CGFloat {
        min(378, max(340, windowWidth - 480))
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

    static func optionSurface(selected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        return ZStack {
            shape.fill(raised)
            if selected { shape.fill(accent.opacity(0.13)) }
            shape.strokeBorder(selected ? accent.opacity(0.85) : divider)
        }
    }

    private static func color(_ nearBlack: Int, _ graphite: Int) -> Color {
        rgb(LuttySettings.shared.appearance == .nearBlack ? nearBlack : graphite)
    }

    private static func rgb(_ value: Int) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 255) / 255,
              green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
    }
}

struct LuttyOptionLabel: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.92)
            Text(subtitle)
                .font(.system(size: 14))
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(2)
        }
        .multilineTextAlignment(.center)
    }
}

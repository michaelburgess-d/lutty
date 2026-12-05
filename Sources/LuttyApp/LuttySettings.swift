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

/// The Record tab's last-used setup (plan 82): devices, screen target, formats, layout, sessions folder and name.
/// A setting, not an edit. Every field is optional, so an older or newer saved copy always decodes; nil means the
/// default. Background and content files are chosen per session and are not saved.
struct RecordPreferences: Codable, Equatable {
    /// Saved for a camera or microphone set to None, so None stays chosen rather than falling back to the default.
    static let none = "none"

    var camera: String?
    var microphone: String?
    /// "display:ID", "window:ID", "app:BUNDLE" or `none`. Window ids do not survive a relaunch; a missing one reads
    /// as None.
    var screen: String?
    var systemAudio: Bool?
    var separateVoiceFile: Bool?
    var cameraCodec: String?
    var screenCodec: String?
    var screenFrameRate: Int?
    var screenFullRetina: Bool?
    var copyAttachments: Bool?
    var layoutID: String?
    var sessionsFolder: String?
    var name: String?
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
        /// Disclosure ids the person collapsed or expanded (`LuttyDisclosure`). Missing keys read as empty.
        var collapsedSections: Set<String>? = nil
        var expandedSections: Set<String>? = nil
        var developerMode: Bool? = nil
        /// Plan 56 layout: selector size, lanes, inspector, preview arrangement and overlays. Missing reads as the
        /// earlier gallery default migrated onto the selector.
        var layout: LayoutPreferences? = nil
        /// 1 once the panels' earlier per-section `@AppStorage` keys were folded into the section sets (plan 57).
        var sectionStateVersion: Int? = nil
        /// Opt-in reverse-geocoding of rounded media coordinates into saved place names (plan 53). Off by default.
        var lookUpPlaceNames: Bool? = nil
        /// The Record tab's last-used setup (plan 82).
        var record: RecordPreferences? = nil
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
    /// Shows each major component's Swift type name at its corner (`DeveloperLabels.swift`). Off by default.
    @Published var developerMode: Bool { didSet { save() } }
    /// Opt-in reverse-geocoding of rounded media coordinates into saved place names (plan 53). Off by default.
    @Published var lookUpPlaceNames: Bool { didSet { save() } }
    /// The Record tab's last-used devices, formats and sessions folder (plan 82). Not undoable.
    @Published var record: RecordPreferences { didSet { if record != oldValue { save() } } }
    /// The left column's layout (plan 56). A setting, not an edit: it is not undoable and Automation does not
    /// record it. The CLI keeps its own copy in its view state.
    @Published var layout: LayoutPreferences {
        didSet {
            let normalized = layout.normalized()
            if normalized != layout { layout = normalized; return }
            save()
        }
    }
    /// Sections the person collapsed or expanded. An id in neither set uses its disclosure's default, collapsed.
    @Published private(set) var collapsedSections: Set<String>
    @Published private(set) var expandedSections: Set<String>
    /// The last Collapse All, Expand All or Reset UI, for disclosures bound to other state. Not saved.
    @Published private(set) var sectionCommand: LuttySectionCommand?
    private var sectionCommandSerial = 0
    var isRecordingShortcut = false

    /// The panels' earlier per-section keys and the ids that replace them. A key holds a value only once the person
    /// toggled the section, so only those choices carry over.
    private static let legacySectionKeys: [(key: String, id: String)] = [
        ("LuttyStylesShowLayers", "styles.layers"), ("LuttyStylesShowPresets", "styles.library"),
        ("LuttyStylesShowControls", "styles.controls"), ("LuttyStylesShowAdjustments", "styles.source"),
        ("LuttyPictureShowPresets", "picture.crop"), ("LuttyPictureShowGeometry", "picture.geometry"),
        ("LuttyPictureShowPerspective", "picture.perspective"), ("LuttyPictureShowAdjustments", "picture.viewer"),
        ("LuttyTextShowPresets", "text.presets"), ("LuttyTextShowAdjustments", "text.layers"),
        ("LuttyExportShowPresets", "export.presets"), ("LuttyExportShowSettings", "export.settings"),
    ]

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
        developerMode = stored.developerMode ?? false
        lookUpPlaceNames = stored.lookUpPlaceNames ?? false
        record = stored.record ?? RecordPreferences()
        // Before plan 56 the selector's one or two rows were saved on their own as `LuttyPreviewGallery`.
        layout = (stored.layout ?? LayoutPreferences(gallery: defaults.string(forKey: "LuttyPreviewGallery")
            .flatMap(PreviewGallery.init(rawValue:)))).normalized()
        EnhancePreferences.migrateFramingOptIn(defaults)
        var collapsed = stored.collapsedSections ?? []
        var expanded = stored.expandedSections ?? []
        // Once only, so a Reset UI later is never undone by the old keys, which stay for an earlier build.
        let migratesSections = stored.sectionStateVersion == nil
        if migratesSections {
            for (key, id) in Self.legacySectionKeys where !collapsed.contains(id) && !expanded.contains(id) {
                guard let open = defaults.object(forKey: key) as? Bool else { continue }
                if open { expanded.insert(id) } else { collapsed.insert(id) }
            }
        }
        collapsedSections = collapsed
        expandedSections = expanded
        shortcuts = stored.shortcuts.validationProblems().isEmpty ? stored.shortcuts : ShortcutProfile()
        MediaFormats.setToolPaths(ffmpeg: ffmpegPath, ffprobe: ffprobePath)
        if migratesSections { save() }
    }

    func configureMediaTools(ffmpeg: String, ffprobe: String) {
        let encoder = ffmpeg.trimmingCharacters(in: .whitespacesAndNewlines)
        let probe = ffprobe.trimmingCharacters(in: .whitespacesAndNewlines)
        ffmpegPath = encoder.isEmpty ? nil : encoder
        ffprobePath = probe.isEmpty ? nil : probe
        MediaFormats.setToolPaths(ffmpeg: ffmpegPath, ffprobe: ffprobePath)
        save()
    }

    /// Whether a disclosure is open: the person's last choice for this id, or `defaultExpanded`.
    func isSectionExpanded(_ id: String, default defaultExpanded: Bool) -> Bool {
        if collapsedSections.contains(id) { return false }
        if expandedSections.contains(id) { return true }
        return defaultExpanded
    }

    /// Records the open or closed state of one or more disclosures, saving once.
    func setSections<S: Sequence>(_ ids: S, expanded: Bool) where S.Element == String {
        var collapsed = collapsedSections
        var opened = expandedSections
        for id in ids {
            if expanded {
                collapsed.remove(id)
                opened.insert(id)
            } else {
                opened.remove(id)
                collapsed.insert(id)
            }
        }
        guard collapsed != collapsedSections || opened != expandedSections else { return }
        collapsedSections = collapsed
        expandedSections = opened
        save()
    }

    /// Reset UI: forgets every saved section, including ids no panel uses any more, so each shows its collapsed
    /// default. `LuttySectionRegistry.reset()` calls it and then tells bound disclosures.
    func resetSections() {
        guard !collapsedSections.isEmpty || !expandedSections.isEmpty else { return }
        collapsedSections = []
        expandedSections = []
        save()
    }

    /// Tells mounted disclosures bound to other state (`expanded:`) about a Collapse All, Expand All or Reset UI.
    func sendSectionCommand(_ action: LuttySectionCommand.Action, scope: LuttySectionScope?) {
        sectionCommandSerial += 1
        sectionCommand = LuttySectionCommand(serial: sectionCommandSerial, action: action, scope: scope)
    }

    private func save() {
        let stored = StoredSettings(tooltips: tooltips, appearance: appearance, shortcuts: shortcuts, showArt: showArt,
                                    stylePreviewDelay: stylePreviewDelay, tooltipTimingVersion: 1,
                                    ffmpegPath: ffmpegPath, ffprobePath: ffprobePath,
                                    collapsedSections: collapsedSections.isEmpty ? nil : collapsedSections,
                                    expandedSections: expandedSections.isEmpty ? nil : expandedSections,
                                    developerMode: developerMode, layout: layout, sectionStateVersion: 1,
                                    lookUpPlaceNames: lookUpPlaceNames, record: record)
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

    /// Height of a labelled control row and of the control in it, so every form row in the inspector is the same.
    static let formRowHeight: CGFloat = 30
    static let formControlHeight: CGFloat = 30
    /// Least width of the value control in a labelled row. The controls end at the pane's trailing edge and most
    /// are this wide, so their leading edges line up too; a long value grows toward the label.
    static let formFieldWidth: CGFloat = 150

    /// The surface behind an option, a button or a row. It is flat and dark: an unselected surface is a hairline
    /// on the pane's own background, and a selected one is an accent outline over a faint tint. `raised` is for
    /// surfaces that float over other content, such as tooltips, and is not used for controls.
    static func optionSurface(selected: Bool, cornerRadius: CGFloat = 8) -> some View {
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
    var cornerRadius: CGFloat = 8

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

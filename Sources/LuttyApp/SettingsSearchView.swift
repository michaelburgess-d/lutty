import LuttyCore
import SwiftUI

/// Cross-section search results and `"Changed only"` view for `LuttySettingsPanel` (`UX-118`, `UX-119`, `UX-122`, `UX-125`).
struct SettingsSearchView: View {
    @Binding var section: SettingsSection
    let query: String

    @ObservedObject private var settings = LuttySettings.shared
    @ObservedObject private var focusBus = LuttySettingsFocusBus.shared
    @EnvironmentObject private var workspace: Workspace

    struct NonRegistrySearchEntry: Identifiable {
        let id: String
        let title: String
        let breadcrumb: String
        let summary: String
        let keywords: [String]
        let targetSection: SettingsSection
        let disclosureID: String?
    }

    static let nonRegistrySearchEntries: [NonRegistrySearchEntry] = [
        NonRegistrySearchEntry(
            id: "group.models",
            title: "On-Device Models",
            breadcrumb: "On-Device Models › Storage & Downloads",
            summary: "Download, verify, update, or remove local Core ML models and inspect licences.",
            keywords: ["models", "plugins", "on-device", "downloads", "core ml", "licences", "licenses", "sam", "depth", "denoise", "storage", "performance"],
            targetSection: .models,
            disclosureID: "settings.models.storage"
        ),
        NonRegistrySearchEntry(
            id: "group.rememberedTweaks",
            title: "Remembered Tweaks",
            breadcrumb: "Editing › Remembered Tweaks",
            summary: "Manage per-camera Auto Adjust offsets saved with Remember My Tweaks.",
            keywords: ["remembered tweaks", "my auto", "personal auto", "auto bias", "offsets", "camera"],
            targetSection: .editing,
            disclosureID: "settings.editing.myAuto"
        ),
        NonRegistrySearchEntry(
            id: "group.aiShelves",
            title: "AI Model Shelves",
            breadcrumb: "AI Generation › Video, Image & Clean Up",
            summary: "Choose up to six OpenRouter models shown for Video, Image, and Clean Up.",
            keywords: ["ai", "generation", "openrouter", "shelves", "video models", "image models", "clean up", "remote models"],
            targetSection: .ai,
            disclosureID: "settings.ai.search"
        ),
        NonRegistrySearchEntry(
            id: "group.privacy",
            title: "Privacy & macOS Permissions",
            breadcrumb: "Privacy › Network & Permissions",
            summary: "Inspect network services and read-only Camera, Microphone, Screen Recording, and Photos permissions.",
            keywords: ["privacy", "permissions", "camera", "microphone", "screen recording", "photos", "tcc", "network"],
            targetSection: .privacy,
            disclosureID: "settings.privacy.permissions"
        ),
        NonRegistrySearchEntry(
            id: "group.shortcuts",
            title: "Keyboard Shortcuts & Recording Cues",
            breadcrumb: "Shortcuts › Filter & Profile",
            summary: "Filter, record, import, export, or print a keyboard shortcut cheat sheet.",
            keywords: ["shortcuts", "keys", "keybindings", "hotkeys", "cheat sheet", "recording cues", "profile"],
            targetSection: .shortcuts,
            disclosureID: "settings.keys.search"
        ),
    ]

    var body: some View {
        let baseDescriptors: [SettingDescriptor] = query.isEmpty
            ? SettingsRegistry.all.sorted { ($0.section.order, $0.order, $0.key) < ($1.section.order, $1.order, $1.key) }
            : PaletteIndex.searchSettings(query)
        let matchedDescriptors = focusBus.changedOnly
            ? baseDescriptors.filter { settings.isOverridden($0.key) }
            : baseDescriptors
        let matchedGroups: [NonRegistrySearchEntry] = (query.isEmpty || focusBus.changedOnly)
            ? []
            : Self.nonRegistrySearchEntries.filter { entry in
                entry.title.localizedCaseInsensitiveContains(query)
                    || entry.summary.localizedCaseInsensitiveContains(query)
                    || entry.breadcrumb.localizedCaseInsensitiveContains(query)
                    || entry.keywords.contains { $0.localizedCaseInsensitiveContains(query) }
            }
        let crossSurface = query.isEmpty
            ? (actions: 0, tutorials: 0, helpTopics: 0)
            : crossSurfaceMatchCounts(for: query)

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                let totalMatches = matchedDescriptors.count + matchedGroups.count
                Text(focusBus.changedOnly && query.isEmpty
                     ? "\(matchedDescriptors.count) changed setting\(matchedDescriptors.count == 1 ? "" : "s")"
                     : "\(totalMatches) matching setting\(totalMatches == 1 ? "" : "s")")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 4)
                Button("Done") {
                    focusBus.clearSearchFilter()
                }
                .buttonStyle(LuttyLinkButtonStyle())
            }

            if matchedDescriptors.isEmpty && matchedGroups.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(query.isEmpty
                         ? "No settings are currently overridden."
                         : "No setting matches ‘\(query)’.")
                        .font(LuttyTheme.bodyFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !query.isEmpty {
                        HStack(spacing: 10) {
                            LuttyIconButton(title: "Search Help", systemImage: "questionmark.circle",
                                            detail: "Open Help & Tutorials.", prominent: true, showsTitle: true) {
                                workspace.page = .help
                            }
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
            } else {
                ForEach(matchedDescriptors) { descriptor in
                    let location = Self.location(for: descriptor)
                    VStack(alignment: .leading, spacing: 6) {
                        LuttyRegistrySettingRow(
                            descriptor: descriptor,
                            breadcrumb: location.breadcrumb,
                            onOpenOwningSection: {
                                focusBus.clearSearchFilter()
                                section = location.section
                                if let disclosureID = location.disclosureID {
                                    LuttySectionRegistry.open(disclosureID)
                                }
                            }
                        )
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
                }

                ForEach(matchedGroups) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.breadcrumb)
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(entry.title)
                                .font(LuttyTheme.bodyFont.weight(.medium))
                            Spacer(minLength: 4)
                            Button("Open") {
                                focusBus.clearSearchFilter()
                                section = entry.targetSection
                                if let disclosureID = entry.disclosureID {
                                    LuttySectionRegistry.open(disclosureID)
                                }
                            }
                            .buttonStyle(LuttyLinkButtonStyle())
                        }
                        Text(entry.summary)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
                }
            }

            // Cross-surface footer backed by the shared PaletteIndex (`UX-119`, `B-M3`).
            if !query.isEmpty, crossSurface.actions + crossSurface.tutorials + crossSurface.helpTopics > 0 {
                let parts: [String] = [
                    crossSurface.actions > 0 ? "\(crossSurface.actions) action\(crossSurface.actions == 1 ? "" : "s")" : nil,
                    crossSurface.tutorials > 0 ? "\(crossSurface.tutorials) tutorial\(crossSurface.tutorials == 1 ? "" : "s")" : nil,
                    crossSurface.helpTopics > 0 ? "\(crossSurface.helpTopics) help topic\(crossSurface.helpTopics == 1 ? "" : "s")" : nil,
                ].compactMap { $0 }
                let summary: String = switch parts.count {
                case 0: ""
                case 1: parts[0]
                case 2: "\(parts[0]) and \(parts[1])"
                default: parts.dropLast().joined(separator: ", ") + ", and " + parts.last!
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(summary) match")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 4)
                    Button("Open in Palette") {
                        workspace.openCommandPalette(initialQuery: query)
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                }
                .padding(.top, 2)
            }
        }
    }

    private func crossSurfaceMatchCounts(for query: String) -> (actions: Int, tutorials: Int, helpTopics: Int) {
        let entries = PaletteIndex.shortcutEntries(profile: settings.shortcuts)
            + PaletteIndex.tutorialEntries()
            + PaletteIndex.helpTopicEntries()
            + PaletteIndex.whatsNewEntries()
        let matches = PaletteIndex(entries: entries).search(query, limit: 100)
        var actions = 0
        var tutorials = 0
        var helpTopics = 0
        for entry in matches {
            switch entry.kind {
            case .action: actions += 1
            case .tutorial: tutorials += 1
            case .helpTopic, .whatsNew: helpTopics += 1
            default: break
            }
        }
        return (actions, tutorials, helpTopics)
    }

    @MainActor
    static func location(for descriptor: SettingDescriptor) -> (section: SettingsSection, disclosureID: String?, breadcrumb: String) {
        let target = Workspace.settingsDestination(for: descriptor.key, descriptor: descriptor)
        let breadcrumb = Self.breadcrumb(for: target.section, disclosureID: target.disclosureID)
        return (target.section, target.disclosureID, breadcrumb)
    }

    static func breadcrumb(for section: SettingsSection, disclosureID: String?) -> String {
        guard let disclosureID, let groupTitle = Self.disclosureTitle(for: disclosureID) else {
            return section.title
        }
        return "\(section.title) › \(groupTitle)"
    }

    static func disclosureTitle(for disclosureID: String) -> String? {
        switch disclosureID {
        case "settings.ui.appearance": "Appearance"
        case "settings.interface.general": "General"
        case "settings.ui.tooltips": "Tooltips"
        case "settings.ui.layout": "Layout"
        case "settings.interface.advanced": "Advanced"
        case "settings.editing.enhance": "Enhance"
        case "settings.editing.styles": "Styles"
        case "settings.editing.brushes": "Brushes"
        case "settings.editing.shotMatch": "Shot Match"
        case "settings.editing.myAuto": "Remembered Tweaks"
        case "settings.editing.places": "Place Names"
        case "settings.editing.export": "Export & Photos"
        case "settings.editing.mediaTools": "Media Tools"
        case "settings.editing.advanced": "Advanced"
        case "settings.models.storage": "Storage"
        case "settings.models.performance": "Performance"
        case "settings.ai.search": "Connection & Defaults"
        case "settings.privacy.network": "Network & Cloud Services"
        case "settings.privacy.permissions": "macOS Permissions"
        case "settings.keys.search": "Filter & Profile"
        default: nil
        }
    }
}

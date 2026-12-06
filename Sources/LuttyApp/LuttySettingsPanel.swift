import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// The Settings inspector's sections. Each holds collapsible subsections (`LuttyDisclosure`).
enum SettingsSection: String, CaseIterable, Identifiable {
    case interface = "UI"
    case editing = "Edit"
    case models = "Plugins"
    case ai = "AI"
    case shortcuts = "Keys"

    var id: Self { self }

    /// Stable suffix for `lutty.settings.section.*` accessibility identifiers (preserved across label updates).
    var identifierKey: String {
        switch self {
        case .interface: "interface"
        case .editing: "editing"
        case .models: "models"
        case .ai: "ai"
        case .shortcuts: "shortcuts"
        }
    }

    /// Concise single-row switcher label (`IDEAS #6`): `UI | Edit | Plugins | AI | Keys`.
    var word: String { rawValue }

    /// Full glossary name read aloud by VoiceOver, matched by search/palette, and shown in scope tooltips.
    var title: String {
        switch self {
        case .interface: "Interface"
        case .editing: "Editing"
        case .models: "On-Device Models"
        case .ai: "AI Generation"
        case .shortcuts: "Shortcuts"
        }
    }

    var detail: String {
        switch self {
        case .interface: "Theme, tooltips, layout and developer options."
        case .editing: "Enhance, style previews, brush defaults, Shot Match, Remembered Tweaks, place names and media tools."
        case .models: "On-device models and plugins: downloads, disk use and licences."
        case .ai: "The models AI Generation offers."
        case .shortcuts: "Record, import and export keyboard shortcuts."
        }
    }
}

/// Settings, drawn in the inspector beside the shared preview. Every control is here: the single-row section
/// switcher, then that section's collapsible subsections, sized for the inspector's default 368–396 pt width.
struct LuttySettingsPanel: View {
    @Binding var section: SettingsSection
    /// Supplies the model catalogs and saved choices for AI Generation.
    @ObservedObject var generation: GenerationWorkspace
    /// Saved place names, for the Place Names count and Clear button. Reads never start a lookup.
    @ObservedObject var placeNames: PlaceNameStore
    /// False in capture sessions, which never list models from the network.
    var loadsModels = true
    /// The workspace's layout (`Workspace.layout`): the person's saved layout, or a capture's own copy. Rows read it
    /// live and change it through the shared layout operations (`Workspace.layoutAdapter`).
    let layout: LayoutPreferenceAdapter
    /// Supplies the on-device models controller for Settings › Models.
    let models: ModelStoreController
    @ObservedObject private var settings = LuttySettings.shared
    /// Shared workspace for effective-lanes toggle parity with PreviewTray and View ▸ Show Timeline.
    @EnvironmentObject private var workspace: Workspace
    /// The inspector's section tracker, told which subsection the masthead chevron acts on (plan 57).
    @Environment(\.luttySectionTracker) private var sectionTracker
    @StateObject private var model = Model()

    @MainActor
    private final class Model: ObservableObject {
        @Published var search = ""
        @Published var modelSearch = ""
        @Published var recording: ShortcutAction?
        @Published var recordingCue: RecordCueAction?
        @Published var physical = false
        @Published var message: String?
        @Published var cueMessage: String?
        @Published var includeImporter = false
        @Published var includeExporter = false
        @Published var pendingConflict: Assignment?
        /// Groups collapsed during the current shortcut search. A search opens every matching group; this keeps a
        /// group the person closes closed until the search text changes.
        @Published var searchCollapsed: Set<ShortcutAction.Group> = []
        @Published var customPhotosAlbumMode = false
        @Published var customPhotosAlbumDraft = ""
        var profileImport: Task<ShortcutProfile, Error>?
        var profileImportRevision = 0
    }

    private struct Assignment {
        let action: ShortcutAction
        let chord: ShortcutChord?
        let display: String
        let conflicts: [ShortcutAction]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // section-inventory: header. The subsection switcher is the inspector's header, not a section: the
            // masthead chevron acts on the subsection it shows.
            VStack(alignment: .leading, spacing: 8) {
                // The same words-as-title switcher as a grouped page title, kept on one single horizontal row (`IDEAS #6`).
                LuttyWordSwitcher(words: SettingsSection.allCases.map { choice in
                    LuttyWord(choice, title: choice.word, accessibilityTitle: choice.title, detail: choice.detail,
                              identifier: "lutty.settings.section." + choice.identifierKey)
                }, current: section, fit: .pane, wraps: false, currentValue: "Current section") { section = $0 }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Settings sections")
                    .accessibilityIdentifier("lutty.settings.sections")
                    .paletteAnchor(.settings(section))
                    .paletteScrollContainer(.settingsSections)
                Text(section.detail)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch section {
            case .shortcuts: shortcutsSection
            case .interface: interfaceSection
            case .editing: editingSection
            case .models: modelsSection
            case .ai: aiSection
            }
        }
        // Model Licences… and the inline prompts' Settings link ask for the Models section.
        .onReceive(models.$settingsRequested) { requested in
            guard requested else { return }
            models.settingsRequested = false
            section = .models
        }
        .foregroundStyle(LuttyTheme.primary)
        .onDisappear { cancelRecording() }
        .onChange(of: section) { _, _ in cancelRecording() }
        .onChange(of: section, initial: true) { _, section in sectionTracker?.settingsSection = section }
        .onChange(of: model.search) { _, _ in model.searchCollapsed = [] }
        .fileImporter(isPresented: $model.includeImporter, allowedContentTypes: [.json]) { result in
            importProfile(result)
        }
        .fileExporter(isPresented: $model.includeExporter, document: ShortcutProfileFile(profile: settings.shortcuts),
                      contentType: .json, defaultFilename: "lutty-shortcuts") { result in
            if case let .failure(error) = result { model.message = error.localizedDescription }
        }
    }

    // MARK: Models

    /// Settings › Models (ModelsSettingsView.swift).
    private var modelsSection: some View {
        ModelsSettingsView(controller: models)
    }

    // MARK: Shortcuts

    /// The search and profile, then a section per shortcut group. The masthead chevron collapses or expands every
    /// group, and during a search it acts on the groups the search opened.
    private var shortcutsSection: some View {
        let groups = shortcutGroups()
        return VStack(alignment: .leading, spacing: 14) {
            // An overlapping binding waits for a choice, so it holds the section open until it is resolved.
            LuttyDisclosure("Search & Profile", id: "settings.keys.search", systemImage: "magnifyingglass",
                            detail: model.search.isEmpty ? nil : "\(groups.count) groups",
                            revealed: model.pendingConflict != nil) {
                keyboardControls
                if groups.isEmpty {
                    Text("No matching shortcuts.").font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
                }
            }
            // A recording or import result opens the section that shows it, as the result of the person's action.
            .onChange(of: model.message) { _, message in
                if message != nil { LuttySectionRegistry.open("settings.keys.search") }
            }
            ForEach(groups) { entry in
                LuttyDisclosure(entry.group.rawValue, id: Self.shortcutGroupID(entry.group),
                                detail: "\(entry.actions.count)", expanded: searchExpansion(entry.group)) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(entry.actions, id: \.self) { shortcutRow($0) }
                        if entry.group == .record {
                            Text("macOS Mission Control uses ⌃1–⌃3 for Switch to Desktop when enabled in System Settings › Keyboard › Keyboard Shortcuts › Mission Control. Rebind Show Capture, Composite, or Stream above if they clash.")
                                .font(LuttyTheme.secondaryFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 8)
                        }
                    }
                }
                .resetAction(title: "Reset \(entry.group.rawValue) Shortcuts",
                             detail: "Restore factory shortcuts for \(entry.group.rawValue).",
                             disabled: !settings.shortcuts.hasOverrides(in: entry.group)) {
                    cancelRecording()
                    model.pendingConflict = nil
                    var profile = settings.shortcuts
                    profile.resetGroup(entry.group)
                    settings.shortcuts = profile
                }
            }
            LuttyDisclosure("Global Recording Cues", id: "settings.keys.recordCues", systemImage: "record.circle",
                            detail: globalCueProfile.enabled ? "On" : "Off") {
                globalCueControls
            }
            .resetAction(title: "Reset Global Recording Cues",
                         detail: "Restore default global cue keys and enabled state.",
                         disabled: settings.record.globalCues == nil || settings.record.globalCues == RecordGlobalCueProfile()) {
                cancelRecording()
                model.cueMessage = nil
                var prefs = settings.record
                prefs.globalCues = nil
                settings.record = prefs
            }
        }
    }

    private static func shortcutGroupID(_ group: ShortcutAction.Group) -> String {
        "settings.shortcuts.\(group.rawValue)"
    }

    /// While searching, every matching group is open unless the person closed it during this search.
    private func searchExpansion(_ group: ShortcutAction.Group) -> Binding<Bool>? {
        guard !model.search.isEmpty else { return nil }
        return Binding {
            !model.searchCollapsed.contains(group)
        } set: { open in
            if open { model.searchCollapsed.remove(group) } else { model.searchCollapsed.insert(group) }
        }
    }

    private var keyboardControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Search shortcuts", text: $model.search)
                LuttyIconMenu(title: "Shortcut Profile", systemImage: "keyboard",
                              detail: "Import, export, or reset your shortcut profile.") {
                    Button("Import…") {
                        cancelRecording()
                        model.includeImporter = true
                    }
                    Button("Export…") {
                        cancelRecording()
                        model.includeExporter = true
                    }
                    Button(
                        settings.shortcuts.usesCurrentScheme
                            ? "Reset All (Scheme \(ShortcutProfile.currentSchemeVersion))"
                            : "Reset All to Scheme \(ShortcutProfile.currentSchemeVersion)",
                        role: .destructive
                    ) {
                        cancelRecording()
                        model.pendingConflict = nil
                        settings.shortcuts = ShortcutProfile()
                        model.message = "Shortcuts reset to factory defaults (Scheme \(ShortcutProfile.currentSchemeVersion))."
                    }
                    .disabled(settings.shortcuts.overrides.isEmpty && settings.shortcuts.usesCurrentScheme)
                }
            }
            if !settings.shortcuts.usesCurrentScheme {
                Text("Using legacy Scheme \(settings.shortcuts.schemeVersion) defaults to preserve your custom shortcuts. Choose Reset All to switch to Scheme \(ShortcutProfile.currentSchemeVersion).")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = model.message {
                Label(message, systemImage: "info.circle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let assignment = model.pendingConflict {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(assignment.display) overlaps a binding for \(assignment.conflicts.map(\.title).joined(separator: ", ")).")
                        .font(LuttyTheme.bodyFont)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        LuttyIconButton(title: "Replace Binding", systemImage: "checkmark",
                                        prominent: true, showsTitle: true) {
                            var profile = settings.shortcuts
                            for conflict in assignment.conflicts { profile.set(nil, for: conflict) }
                            if let chord = assignment.chord { profile.set(chord, for: assignment.action) }
                            else { profile.reset(assignment.action) }
                            settings.shortcuts = profile
                            model.pendingConflict = nil
                        }
                        LuttyIconButton(title: "Cancel", systemImage: "xmark", showsTitle: true) {
                            model.pendingConflict = nil
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background { LuttyTheme.optionSurface(selected: false) }
            }
        }
    }

    private struct ShortcutGroupEntry: Identifiable {
        let group: ShortcutAction.Group
        let actions: [ShortcutAction]
        var id: ShortcutAction.Group { group }
    }

    /// The groups with at least one action matching the search, in the profile's group order.
    private func shortcutGroups() -> [ShortcutGroupEntry] {
        ShortcutAction.Group.allCases.compactMap { group in
            let actions = ShortcutAction.allCases.filter {
                $0.group == group && (model.search.isEmpty || $0.title.localizedCaseInsensitiveContains(model.search) ||
                    chordLabel($0).localizedCaseInsensitiveContains(model.search))
            }
            return actions.isEmpty ? nil : ShortcutGroupEntry(group: group, actions: actions)
        }
    }

    /// One shortcut: its name, the chord badge (click to record) and the options menu, in one row.
    private func shortcutRow(_ action: ShortcutAction) -> some View {
        HStack(spacing: 6) {
            Text(shortcutTitle(action))
                .font(LuttyTheme.bodyFont)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                .accessibilityLabel(action.title)
                .help(action.title)
            Spacer(minLength: 4)
            if model.recording == action {
                Text("Press keys")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(LuttyTheme.accent)
                    .fixedSize()
                    .background {
                        ShortcutRecorder(physical: model.physical) { chord in write(chord, for: action) }
                    }
                Button("Cancel", systemImage: "xmark", action: cancelRecording)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
            } else {
                Button { beginRecording(action, physical: false) } label: {
                    Text(chordBadge(action))
                        .font(.system(size: 13, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(minWidth: 22, maxWidth: 110)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 5) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Record shortcut for \(action.title)")
                .accessibilityValue(chordLabel(action))
                .help("Record a shortcut for \(action.title). Current binding: \(chordLabel(action)).")
                Menu {
                    Button("Record Shortcut…") { beginRecording(action, physical: false) }
                    Button("Record Physical Key…") { beginRecording(action, physical: true) }
                    Button("Disable") { settings.shortcuts.set(nil, for: action) }
                        .disabled(settings.shortcuts.bindings(for: action).isEmpty)
                    Button("Reset to Default") { resetShortcut(action) }
                        .disabled(settings.shortcuts.overrides[action.rawValue] == nil)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 17, height: 22)
                        .contentShape(Rectangle())
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("Shortcut options for \(action.title)")
                .optionTooltip("Shortcut Options", detail: action.title)
            }
        }
        .frame(minHeight: 30)
        .onDisappear {
            if model.recording == action { cancelRecording() }
        }
    }

    private func shortcutTitle(_ action: ShortcutAction) -> String {
        switch action {
        case .extendPreviousMedia: "Extend to Previous"
        case .extendNextMedia: "Extend to Next"
        case .openInPicture: "Open in Picture"
        case .slower: "Decrease Speed"
        case .faster: "Increase Speed"
        case .nudgeLeft: "Nudge Crop Left"
        case .nudgeRight: "Nudge Crop Right"
        case .nudgeUp: "Nudge Crop Up"
        case .nudgeDown: "Nudge Crop Down"
        case .resetPicture: "Reset Picture"
        case .disableStyle: "Disable Style"
        case .deleteOverlay: "Delete Overlay"
        case .revealOutput: "Reveal Export"
        case .focusGenerationPrompt: "Focus Prompt"
        case .addGenerationReference: "Add Reference"
        case .reviewGeneration: "Review Cost"
        default: action.title.replacingOccurrences(of: "Go to ", with: "", options: .anchored)
        }
    }

    private func chordBadge(_ action: ShortcutAction) -> String {
        let label = chordLabel(action)
        return label == "Unassigned" ? "–" : label.replacingOccurrences(of: " / ", with: "·")
    }

    private func chordLabel(_ action: ShortcutAction) -> String {
        let bindings = settings.shortcuts.bindings(for: action)
        if !bindings.isEmpty { return bindings.map(\.display).joined(separator: " / ") }
        return settings.shortcuts.overrides[action.rawValue] == nil ? "Unassigned" : "Off"
    }

    private func beginRecording(_ action: ShortcutAction, physical: Bool) {
        model.message = nil
        model.pendingConflict = nil
        model.recordingCue = nil
        model.physical = physical
        model.recording = action
        settings.isRecordingShortcut = true
    }

    private func cancelRecording() {
        if model.recording != nil || model.recordingCue != nil { settings.isRecordingShortcut = false }
        model.recording = nil
        model.recordingCue = nil
    }

    // MARK: Global Recording Cues (Plan 82 Stage 4)

    private var globalCueProfile: RecordGlobalCueProfile {
        settings.record.globalCues ?? RecordGlobalCueProfile()
    }

    private func updateGlobalCueProfile(_ mutate: (inout RecordGlobalCueProfile) -> Void) {
        var profile = globalCueProfile
        mutate(&profile)
        var prefs = settings.record
        prefs.globalCues = profile
        settings.record = prefs
    }

    private var globalCueControls: some View {
        let profile = globalCueProfile
        return VStack(alignment: .leading, spacing: 8) {
            Toggle("Enable global cue keys while recording", isOn: Binding(
                get: { profile.enabled },
                set: { enabled in updateGlobalCueProfile { $0.enabled = enabled } }
            ))
            Text("Active only while Capture is recording, even when another app is in front. Uses system hot keys and requires no Accessibility permission.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let cueMessage = model.cueMessage {
                Label(cueMessage, systemImage: "info.circle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.yellow)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(RecordCueAction.allCases) { action in
                    globalCueRow(action, profile: profile)
                }
            }
            .opacity(profile.enabled ? 1.0 : 0.5)
            HStack {
                Spacer(minLength: 0)
                Button("Reset Cue Keys") {
                    cancelRecording()
                    model.cueMessage = nil
                    updateGlobalCueProfile { $0.resetAllBindings() }
                }
                .buttonStyle(LuttyButtonStyle())
            }
        }
    }

    private func globalCueRow(_ action: RecordCueAction, profile: RecordGlobalCueProfile) -> some View {
        let chord = profile.binding(for: action)
        let badge = chord?.display ?? "Off"
        return HStack(spacing: 6) {
            Text(action.title)
                .font(LuttyTheme.bodyFont)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Spacer(minLength: 4)
            if model.recordingCue == action {
                Text("Press keys")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(LuttyTheme.accent)
                    .fixedSize()
                    .background {
                        GlobalCueRecorder { recorded in writeGlobalCue(recorded, for: action) }
                    }
                Button("Cancel", systemImage: "xmark", action: cancelRecording)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
            } else {
                Button { beginRecordingGlobalCue(action) } label: {
                    Text(badge)
                        .font(.system(size: 13, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(minWidth: 28, maxWidth: 110)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 5) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Record global cue shortcut for \(action.title)")
                .accessibilityValue(badge)
                Menu {
                    Button("Record Cue Key…") { beginRecordingGlobalCue(action) }
                    Button("Disable") {
                        model.cueMessage = nil
                        updateGlobalCueProfile { $0.set(nil, for: action) }
                    }
                    .disabled(chord == nil)
                    Button("Reset to Default") {
                        model.cueMessage = nil
                        let defaultChord = action.defaultChord
                        let conflicts = globalCueProfile.conflicts(for: defaultChord, assigning: action)
                        updateGlobalCueProfile { p in
                            for conflict in conflicts { p.set(nil, for: conflict) }
                            p.reset(action)
                        }
                    }
                    .disabled(profile.overrides[action.rawValue] == nil)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 17, height: 22)
                        .contentShape(Rectangle())
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("Global cue options for \(action.title)")
            }
        }
        .frame(minHeight: 30)
        .onDisappear {
            if model.recordingCue == action { cancelRecording() }
        }
    }

    private func beginRecordingGlobalCue(_ action: RecordCueAction) {
        model.cueMessage = nil
        model.recording = nil
        model.recordingCue = action
        settings.isRecordingShortcut = true
    }

    private func writeGlobalCue(_ chord: RecordGlobalCueChord?, for action: RecordCueAction) {
        cancelRecording()
        guard let chord else { return }
        guard chord.isValid else {
            model.cueMessage = "Global cue keys require Control, Option, or Command with a supported key."
            return
        }
        let conflicts = globalCueProfile.conflicts(for: chord, assigning: action)
        updateGlobalCueProfile { profile in
            for conflict in conflicts {
                profile.set(nil, for: conflict)
            }
            profile.set(chord, for: action)
        }
        if !conflicts.isEmpty {
            model.cueMessage = "Assigned \(chord.display) to \(action.title) and cleared \(conflicts.map(\.title).joined(separator: ", "))."
        } else {
            model.cueMessage = nil
        }
    }

    private func write(_ chord: ShortcutChord?, for action: ShortcutAction) {
        cancelRecording()
        guard let chord else { return }
        guard chord.isValid && !chord.isReserved else {
            model.message = "That key combination is reserved."
            return
        }
        let conflicts = settings.shortcuts.conflicts(for: chord, assigning: action)
        if conflicts.isEmpty {
            settings.shortcuts.set(chord, for: action)
        } else {
            model.pendingConflict = Assignment(action: action, chord: chord, display: chord.display, conflicts: conflicts)
        }
    }

    private func resetShortcut(_ action: ShortcutAction) {
        let defaults = action.defaults(forScheme: settings.shortcuts.schemeVersion)
        let conflicting = Set(defaults.flatMap { settings.shortcuts.conflicts(for: $0, assigning: action) })
        if conflicting.isEmpty {
            settings.shortcuts.reset(action)
        } else {
            let display = defaults.map(\.display).joined(separator: " / ")
            model.pendingConflict = Assignment(action: action, chord: nil, display: display,
                conflicts: conflicting.sorted { $0.title < $1.title })
        }
    }

    @MainActor
    private func importProfile(_ result: Result<URL, Error>) {
        model.profileImport?.cancel()
        model.profileImport = nil
        model.profileImportRevision += 1
        let revision = model.profileImportRevision
        do {
            let url = try result.get()
            let request = Task.detached(priority: .userInitiated) {
                try Self.readShortcutProfile(at: url)
            }
            model.profileImport = request
            Task { @MainActor in
                defer {
                    if model.profileImportRevision == revision { model.profileImport = nil }
                }
                do {
                    let profile = try await request.value
                    guard model.profileImportRevision == revision else { return }
                    cancelRecording()
                    settings.shortcuts = profile
                    model.message = "Shortcut profile imported."
                } catch {
                    guard model.profileImportRevision == revision else { return }
                    model.message = error.localizedDescription
                }
            }
        } catch {
            model.message = error.localizedDescription
        }
    }

    private nonisolated static func readShortcutProfile(at url: URL) throws -> ShortcutProfile {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw LuttyError.message("Choose a shortcut profile file.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let limit = 1024 * 1024
        var data = Data()
        while data.count <= limit {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: min(64 * 1024, limit + 1 - data.count)),
                  !chunk.isEmpty else { break }
            data.append(chunk)
        }
        guard data.count <= limit else {
            throw LuttyError.message("The shortcut profile exceeds the 1 MiB limit.")
        }
        let profile = try JSONDecoder().decode(ShortcutProfile.self, from: data)
        let issues = profile.validationProblems()
        guard issues.isEmpty else { throw LuttyError.message(issues.joined(separator: " ")) }
        return profile
    }

    // MARK: UI

    private var interfaceSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            LuttyDisclosure("Appearance", id: "settings.ui.appearance", systemImage: "circle.lefthalf.filled") {
                appearanceControls
            }
            .resetAction(title: "Reset Appearance",
                         detail: "Restore Near Black theme, Tab Artwork, and notification defaults.",
                         disabled: !settings.isOverridden("appearance.theme")
                             && !settings.isOverridden("appearance.showArt")
                             && !settings.isOverridden("appearance.notifications.longJobs")) {
                settings.resetAppearance()
            }
            LuttyDisclosure("Tooltips", id: "settings.ui.tooltips", systemImage: "text.bubble") {
                tooltipControls
            }
            .resetAction(title: "Reset Tooltips",
                         detail: "Restore default tooltip visibility and timing.",
                         disabled: settings.tooltips == TooltipPreferences()) {
                settings.resetTooltips()
            }
            LuttyDisclosure("Layout", id: "settings.ui.layout", systemImage: "rectangle.3.group") {
                layoutControls
            }
            .resetAction(title: "Reset Layout",
                         detail: "Restore the default selector, lanes, inspector, preview and overlays.",
                         disabled: layout.current == LayoutPreferences.defaults) {
                layout.change { $0.reset() }
            }
            LuttyDisclosure("Developer", id: "settings.ui.developer", systemImage: "hammer") {
                LuttySettingToggleRow(
                    key: "tools.developerMode",
                    isOn: $settings.developerMode,
                    title: "Developer Mode",
                    caption: "Labels each major part of the window with the name of the Swift type that draws it, in "
                        + "small faint text at its top-right corner. Labels ignore clicks and never appear in captures."
                )
            }
            .resetAction(title: "Reset Developer Mode",
                         detail: "Turn Developer Mode off.",
                         disabled: !settings.developerMode) {
                _ = try? settings.reset(key: "tools.developerMode")
            }
        }
    }

    private var appearanceControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttySettingPickerRow(key: "appearance.theme",
                                  selection: $settings.appearance,
                                  choices: LuttyAppearance.allCases.map { .init($0, $0.title) })
            HStack(alignment: .top, spacing: LuttyTheme.rowSpacing) {
                themeSwatch("Canvas", color: LuttyTheme.canvas)
                themeSwatch("Inspector", color: LuttyTheme.inspector)
                themeSwatch("Tooltips", color: LuttyTheme.raised)
            }
            LuttySettingToggleRow(key: "appearance.showArt", isOn: $settings.showArt, title: "Tab Artwork")
            LuttySettingToggleRow(key: "appearance.notifications.longJobs", isOn: $settings.notifyLongJobs)
            LuttyIconButton(title: "Restore Appearance Defaults", systemImage: "arrow.counterclockwise", showsTitle: true) {
                settings.resetAppearance()
            }
        }
    }

    /// The workspace layout (plans 56 & 57, `UX-019`, `UX-134`): mirrors `Inspector`, `Timeline`, `Media Selector`,
    /// and `Side` in the same order and wording as the View menu and preview tray. A setting, not an edit, so
    /// changes are not undoable and Automation does not record them.
    private var layoutControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            let preferences = layout.current
            LuttySettingToggleRow(key: "appearance.layout.showInspector",
                                  isOn: layout.binding({ $0.isShown(.inspector) }, { $0.setShown($1, .inspector) }),
                                  title: "Inspector")
            LuttyRowNote("Hiding the Inspector hides these settings too. Bring it back with Show Inspector in the "
                         + "preview tray, Expand Preview, View ▸ Show Inspector or \(shortcutHint(.toggleInspector)).")
            LuttySettingToggleRow(key: "appearance.layout.showLanes",
                                  isOn: Binding(
                                      get: { workspace.columnRegions.effectiveLanes },
                                      set: { next in
                                          if next != workspace.columnRegions.effectiveLanes {
                                              workspace.toggleLayoutRegion(.lanes)
                                          }
                                      }
                                  ),
                                  title: "Timeline")
            LuttySettingPickerRow(key: "appearance.layout.selector",
                                  selection: layout.binding({ $0.selector.resolvedAppSize }, { $0.setSelector($1) }),
                                  choices: SelectorSize.appCases.map { .init($0, MediaSelector.title($0)) },
                                  title: "Media Selector")
            if preferences.selector == .grid {
                LuttySettingSliderRow(key: "appearance.layout.gridFraction",
                                      value: layout.binding({ $0.gridFraction }, { $0.setGridFraction($1) }),
                                      fallbackRange: LayoutPreferences.gridFractionRange,
                                      fallbackStep: LayoutPreferences.gridFractionStep,
                                      fallbackResetTo: LayoutPreferences.defaultGridFraction,
                                      title: "Grid share") {
                    $0.formatted(.percent.precision(.fractionLength(0)))
                }
                LuttyRowNote("The grid takes " + preferences.gridFraction.formatted(.percent.precision(.fractionLength(0)))
                             + " of the column. The preview keeps at least 120 points.")
            }
            LuttySettingPickerRow(key: "appearance.layout.side",
                                  selection: layout.binding({ $0.side }, { $0.setSide($1) }),
                                  choices: [.init(.right, "Right"), .init(.left, "Left")],
                                  title: "Side")
                .accessibilityIdentifier("lutty.settings.layout.side")
            LuttySettingPickerRow(key: "appearance.layout.previewArrangement",
                                  selection: layout.binding({ $0.arrangement }, { $0.setArrangement($1) }),
                                  choices: [.init(.single, "Single"), .init(.multi, "Multi")],
                                  title: "Preview")
            let perPageValues = SettingsRegistry.descriptor(for: "appearance.layout.multiPerPage")?.allowedIntChoices
                ?? LayoutPreferences.multiPerPageChoices
            LuttySettingPickerRow(key: "appearance.layout.multiPerPage",
                                  selection: layout.binding({ $0.multiPerPage }, { $0.setMultiPerPage($1) }),
                                  choices: perPageValues.map { .init($0, "\($0)") },
                                  title: "Cells per page")
            ForEach(PreviewOverlay.allCases, id: \.self) { overlay in
                overlayRow(overlay)
            }
            LuttyToggleRow(title: "Show 3:4 grid crop on Reel guide",
                           isOn: layout.binding({ $0.showReelGridCrop }, { $0.setShowReelGridCrop($1) }))
            LuttyIconButton(title: "Reset Layout", systemImage: "arrow.counterclockwise",
                            detail: "Restore the default selector, lanes, inspector, preview and overlays.",
                            showsTitle: true) {
                layout.change { $0.reset() }
            }
        }
    }

    private func overlayRow(_ overlay: PreviewOverlay) -> some View {
        let anchor = layout.binding({ $0.placement(for: overlay).anchor }, { $0.moveOverlay(overlay, to: $1) })
        let hidden = layout.binding({ $0.placement(for: overlay).hidden }, { $0.setOverlayHidden($1, for: overlay) })
        let hiddenDetail = overlay == .info
            ? SettingsRegistry.descriptor(for: "appearance.layout.infoOverlayHidden")?.summary
            : nil
        return VStack(alignment: .leading, spacing: 6) {
            LuttyPicker("\(overlay.title) overlay", selection: anchor,
                        choices: OverlayAnchor.allCases.map { .init($0, $0.title) },
                        accessibilityTitle: "\(overlay.title) overlay position")
                .optionTooltip("\(overlay.title) Overlay", detail: overlay.detail)
            LuttyToggleRow(title: "Hidden", isOn: hidden,
                           tooltipTitle: "Hide \(overlay.title) Overlay", detail: hiddenDetail)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.settings.overlay.\(overlay.rawValue)")
    }

    private func shortcutHint(_ action: ShortcutAction) -> String {
        settings.shortcuts.bindings(for: action).first.map(\.display) ?? "its shortcut"
    }

    private func themeSwatch(_ title: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                .fill(color)
                .frame(height: 34)
                .overlay {
                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius).strokeBorder(LuttyTheme.divider)
                }
                .accessibilityHidden(true)
            Text(title)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tooltipControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttySettingPickerRow(key: "appearance.tooltips.visibility",
                                  selection: $settings.tooltips.visibility,
                                  choices: TooltipPreferences.Visibility.allCases.map { .init($0, $0.title) },
                                  title: "Tooltips")
            LuttySettingSliderRow(key: "appearance.tooltips.delay",
                                  value: $settings.tooltips.delay,
                                  fallbackRange: 0...2,
                                  fallbackStep: 0.1,
                                  fallbackResetTo: TooltipPreferences().delay,
                                  title: "Hover delay",
                                  accessibilityTitle: "Tooltip Hover Delay") { Self.seconds($0) }
            if settings.tooltips.visibility == .timed {
                LuttySettingSliderRow(key: "appearance.tooltips.duration",
                                      value: $settings.tooltips.duration,
                                      fallbackRange: 0.5...5,
                                      fallbackStep: 0.1,
                                      fallbackResetTo: TooltipPreferences().duration,
                                      title: "Time before fading",
                                      accessibilityTitle: "Tooltip Display Time") { Self.seconds($0) }
            }
            HStack(spacing: LuttyTheme.rowSpacing) {
                Label("Hover to preview", systemImage: "cursorarrow")
                    .padding(7)
                    .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.badgeCornerRadius) }
                    .optionTooltip("Tooltip Preview", detail: "This uses the current timing and appearance.")
                Spacer(minLength: 0)
                LuttyIconButton(title: "Restore Tooltip Defaults", systemImage: "arrow.counterclockwise") {
                    settings.resetTooltips()
                }
            }
        }
    }

    private static func seconds(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1))) + " s"
    }

    // MARK: Editing

    private var editingSection: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
            LuttyDisclosure("Enhance", id: "settings.editing.enhance", systemImage: "wand.and.rays") {
                EnhanceSettings()
            }
            .resetAction(title: "Reset Enhance Defaults",
                         detail: "Restore default Enhance steps for photos and video.",
                         disabled: !settings.isOverridden("editing.enhance.stillSteps")
                             && !settings.isOverridden("editing.enhance.videoSteps")) {
                settings.resetEnhanceSteps()
            }
            LuttyDisclosure("Styles", id: "settings.editing.styles", systemImage: Page.looks.icon) {
                LuttySettingSliderRow(key: "editing.stylePreviewDelay",
                                      value: $settings.stylePreviewDelay,
                                      fallbackRange: 0...2,
                                      fallbackStep: 0.1,
                                      fallbackResetTo: LuttySettings.defaultStylePreviewDelay) {
                    Self.seconds($0)
                }
            }
            .resetAction(title: "Reset Style Preview Delay",
                         detail: "Restore the default hover preview delay.",
                         disabled: !settings.isOverridden("editing.stylePreviewDelay")) {
                _ = try? settings.reset(key: "editing.stylePreviewDelay")
            }
            LuttyDisclosure("Brushes", id: "settings.editing.brushes", systemImage: "paintbrush.pointed") {
                brushDefaultsSettings
            }
            .resetAction(title: "Reset Brush Defaults",
                         detail: "Restore factory Style and Retouch brush defaults.",
                         disabled: !settings.hasCustomBrushDefaults) {
                settings.resetBrushDefaults()
            }
            LuttyDisclosure("Shot Match", id: "settings.editing.shotMatch", systemImage: "rectangle.split.2x1") {
                shotMatchSettings
            }
            .resetAction(title: "Reset Shot Match Defaults",
                         detail: "Restore Include Reference Grade and Skin-Aware defaults.",
                         disabled: !settings.isOverridden("editing.shotMatch.defaultMode")
                             && !settings.isOverridden("editing.shotMatch.skinAwareWhenFacesFound")) {
                settings.resetShotMatchDefaults()
            }
            LuttyDisclosure("Remembered Tweaks", id: "settings.editing.myAuto", systemImage: "wand.and.stars") {
                PersonalAutoSettings(showsTitle: false)
            }
            LuttyDisclosure("Place Names", id: "settings.editing.places", systemImage: "mappin.and.ellipse") {
                placeNamesSettings
            }
            .resetAction(title: "Reset Place Names Setting",
                         detail: "Turn off place-name lookups without deleting saved place names.",
                         disabled: !settings.lookUpPlaceNames) {
                _ = try? settings.reset(key: "media.placeNames.enabled")
            }
            LuttyDisclosure("Export & Photos", id: "settings.editing.export", systemImage: "square.and.arrow.up") {
                exportAndPhotosSettings
            }
            .resetAction(title: "Reset Export & Photos",
                         detail: "Restore None (Recents) album and turn off automatic caption copy.",
                         disabled: !model.customPhotosAlbumMode
                             && settings.photosDestinationAlbum == nil
                             && !settings.copyCaptionAfterExport) {
                model.customPhotosAlbumMode = false
                model.customPhotosAlbumDraft = ""
                settings.photosDestinationAlbum = nil
                settings.copyCaptionAfterExport = false
            }
            LuttyDisclosure("Media Tools", id: "settings.editing.mediaTools", systemImage: "wrench.and.screwdriver") {
                VStack(alignment: .leading, spacing: 10) {
                    FFmpegControls(settings: settings)
                }
            }
            .resetAction(title: "Reset Media Tools",
                         detail: "Clear custom FFmpeg and FFprobe paths to use Automatic.",
                         disabled: settings.ffmpegPath == nil && settings.ffprobePath == nil) {
                settings.configureMediaTools(ffmpeg: "", ffprobe: "")
            }
        }
    }

    private var brushDefaultsSettings: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            Text("Style Brushes")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityAddTraits(.isHeader)
            LuttySettingSliderRow(key: StyleBrushDefaults.sizeKey,
                                  value: $settings.defaultBrushSize,
                                  fallbackRange: StyleBrushDefaults.sizeRange,
                                  fallbackStep: 0.005,
                                  fallbackResetTo: StyleBrushDefaults.factory.size,
                                  title: "Size",
                                  accessibilityTitle: "Default style brush size") {
                $0.formatted(.percent.precision(.fractionLength(0...1)))
            }
            LuttySettingSliderRow(key: StyleBrushDefaults.hardnessKey,
                                  value: $settings.defaultBrushHardness,
                                  fallbackRange: StyleBrushDefaults.hardnessRange,
                                  fallbackStep: 0.05,
                                  fallbackResetTo: StyleBrushDefaults.factory.hardness,
                                  title: "Hardness",
                                  accessibilityTitle: "Default style brush hardness") {
                $0.formatted(.percent.precision(.fractionLength(0)))
            }
            LuttySettingSliderRow(key: StyleBrushDefaults.featherKey,
                                  value: $settings.defaultBrushFeather,
                                  fallbackRange: StyleBrushDefaults.featherRange,
                                  fallbackStep: 0.05,
                                  fallbackResetTo: StyleBrushDefaults.factory.feather,
                                  title: "Feather",
                                  accessibilityTitle: "Default style brush feather") {
                $0.formatted(.percent.precision(.fractionLength(0)))
            }
            LuttyRowNote("New style brush layers start with these. Size is diameter as a share of the picture's shorter side.")

            Rectangle()
                .fill(LuttyTheme.divider)
                .frame(height: 1)
                .accessibilityHidden(true)

            Text("Retouch Brushes")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(RetouchBrushFamily.allCases) { family in
                retouchBrushFamilyControls(family)
            }
            LuttyRowNote("New retouch sessions start with each tool family's defaults, using the same shorter-side Size unit.")

            LuttyIconButton(title: "Restore Brush Defaults",
                            systemImage: "arrow.counterclockwise",
                            detail: "Restore factory defaults for Style and Retouch brushes.",
                            showsTitle: true) {
                settings.resetBrushDefaults()
            }
            .disabled(!settings.hasCustomBrushDefaults)
            .accessibilityIdentifier("lutty.settings.brushes.restoreDefaults")
        }
    }

    private func retouchBrushFamilyControls(_ family: RetouchBrushFamily) -> some View {
        let factory = RetouchBrushFamilyDefaults.factory(for: family)
        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            Text(family.title)
                .font(LuttyTheme.bodyFont.weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
            LuttySettingSliderRow(
                key: family.sizeKey,
                value: Binding(
                    get: { settings.retouchBrushSize(for: family) },
                    set: { settings.setRetouchBrushSize($0, for: family) }
                ),
                fallbackRange: 0.005...0.30,
                fallbackStep: 0.005,
                fallbackResetTo: factory.size,
                title: "Size",
                accessibilityTitle: "\(family.title) default brush size"
            ) {
                $0.formatted(.percent.precision(.fractionLength(0...1)))
            }
            LuttySettingSliderRow(
                key: family.hardnessKey,
                value: Binding(
                    get: { settings.retouchBrushHardness(for: family) },
                    set: { settings.setRetouchBrushHardness($0, for: family) }
                ),
                fallbackRange: 0...1,
                fallbackStep: 0.05,
                fallbackResetTo: factory.hardness,
                title: "Hardness",
                accessibilityTitle: "\(family.title) default brush hardness"
            ) {
                $0.formatted(.percent.precision(.fractionLength(0)))
            }
            LuttySettingSliderRow(
                key: family.opacityKey,
                value: Binding(
                    get: { settings.retouchBrushOpacity(for: family) },
                    set: { settings.setRetouchBrushOpacity($0, for: family) }
                ),
                fallbackRange: 0.05...1,
                fallbackStep: 0.05,
                fallbackResetTo: factory.opacity,
                title: "Opacity",
                accessibilityTitle: "\(family.title) default brush opacity"
            ) {
                $0.formatted(.percent.precision(.fractionLength(0)))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.settings.brushes.retouch.\(family.rawValue)")
    }

    private var shotMatchSettings: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttySettingPickerRow(
                key: "editing.shotMatch.defaultMode",
                selection: $settings.shotMatchDefaultMode,
                choices: [
                    .init(.graded, "Include Reference Grade"),
                    .init(.source, "Source Only"),
                ],
                title: "Default Mode"
            )
            .accessibilityIdentifier("lutty.settings.shotMatch.defaultMode")
            LuttySettingToggleRow(
                key: "editing.shotMatch.skinAwareWhenFacesFound",
                isOn: $settings.shotMatchSkinAwareWhenFacesFound,
                title: "Skin-Aware When Faces Found"
            )
            .accessibilityIdentifier("lutty.settings.shotMatch.skinAware")
            LuttyRowNote("New matches start with these defaults. Existing saved matches keep their own settings.")
        }
    }

    /// Opt-in reverse geocoding for Media's Place group, Day and Event headers, tile tooltips and search. Off by
    /// default; nothing is sent while it is off or during a capture.
    private var placeNamesSettings: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            // The tooltip also gives VoiceOver its hint.
            LuttySettingToggleRow(key: "media.placeNames.enabled",
                                  isOn: $settings.lookUpPlaceNames,
                                  tooltipTitle: "Look Up Place Names",
                                  detail: "Names places for Media’s Place group, Day and Event headers, tooltips and search.")
                .accessibilityIdentifier("lutty.settings.places.toggle")
            LuttyRowNote("Sends each clip location, rounded to about 100 m, to Apple to get its name.")
            LuttyRowNote(Self.savedPlaceNamesText(placeNames.savedCount))
            if placeNames.isResolving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Looking up place names…").foregroundStyle(LuttyTheme.secondary)
                }
                .font(LuttyTheme.secondaryFont)
                .accessibilityElement(children: .combine)
            }
            LuttyIconButton(title: "Clear Saved Place Names", systemImage: "trash",
                            detail: placeNames.savedCount == 0 ? "No saved place names to clear."
                                : "Remove saved place names from the library. Names are looked up again the next "
                                + "time a folder opens.",
                            role: .destructive, showsTitle: true) {
                Task { await placeNames.clearSavedNames() }
            }
            .disabled(placeNames.savedCount == 0)
            .accessibilityIdentifier("lutty.settings.places.clear")
        }
    }

    private enum PhotosAlbumPreset: String, CaseIterable, Identifiable {
        case none, luttyExports, custom

        var id: Self { self }

        var title: String {
            switch self {
            case .none: "None (Recents)"
            case .luttyExports: "Lutty Exports"
            case .custom: "Custom…"
            }
        }
    }

    private var photosAlbumSelection: Binding<PhotosAlbumPreset> {
        Binding(
            get: {
                if model.customPhotosAlbumMode { return .custom }
                guard let name = settings.photosDestinationAlbum, !name.isEmpty else { return .none }
                return name == "Lutty Exports" ? .luttyExports : .custom
            },
            set: { next in
                switch next {
                case .none:
                    model.customPhotosAlbumMode = false
                    settings.photosDestinationAlbum = nil
                case .luttyExports:
                    model.customPhotosAlbumMode = false
                    settings.photosDestinationAlbum = "Lutty Exports"
                case .custom:
                    model.customPhotosAlbumMode = true
                    if model.customPhotosAlbumDraft.isEmpty {
                        model.customPhotosAlbumDraft = settings.photosDestinationAlbum ?? ""
                    }
                }
            }
        )
    }

    /// Export handoff & Photos destination album settings (plan 88).
    private var exportAndPhotosSettings: some View {
        VStack(alignment: .leading, spacing: 10) {
            LuttyPicker("Photos album", selection: photosAlbumSelection,
                        choices: PhotosAlbumPreset.allCases.map { .init($0, $0.title) })
                .accessibilityIdentifier("lutty.settings.export.photosAlbum")
            if photosAlbumSelection.wrappedValue == .custom {
                TextField("Album name", text: Binding(
                    get: {
                        model.customPhotosAlbumMode
                            ? model.customPhotosAlbumDraft
                            : (settings.photosDestinationAlbum ?? "")
                    },
                    set: { value in
                        let limited = Self.truncateUTF8(value, maxBytes: 120)
                        model.customPhotosAlbumDraft = limited
                        let trimmed = limited.trimmingCharacters(in: .whitespacesAndNewlines)
                        settings.photosDestinationAlbum = trimmed.isEmpty ? nil : trimmed
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Custom Photos album name")
                .accessibilityIdentifier("lutty.settings.export.photosAlbum.custom")
            }
            Text("Adding to a named album requires Photos library access to find or create the album. None (Recents) uses add-only access.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Copy caption automatically after export", isOn: $settings.copyCaptionAfterExport)
                .optionTooltip("Copy Caption After Export",
                               detail: "Copies the item's post caption to the clipboard when an export finishes.")
                .accessibilityIdentifier("lutty.settings.export.copyCaptionAfterExport")
        }
    }

    private static func truncateUTF8(_ value: String, maxBytes: Int) -> String {
        guard value.utf8.count > maxBytes else { return value }
        var result = ""
        var byteCount = 0
        for ch in value {
            let size = ch.utf8.count
            if byteCount + size > maxBytes { break }
            result.append(ch)
            byteCount += size
        }
        return result
    }

    private static func savedPlaceNamesText(_ count: Int) -> String {
        switch count {
        case 0: "No saved place names."
        case 1: "1 saved place name."
        default: "\(count) saved place names."
        }
    }

    // MARK: AI

    private var aiSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            LuttyDisclosure("Search Models", id: "settings.ai.search", systemImage: "magnifyingglass",
                            detail: model.modelSearch.isEmpty ? nil : model.modelSearch) {
                GenerationModelSettingsControls(generation: generation, search: $model.modelSearch)
            }
            GenerationModelSettingsGroups(generation: generation, search: model.modelSearch, loadsModels: loadsModels)
        }
    }
}

private struct ShortcutProfileFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let profile: ShortcutProfile

    init(profile: ShortcutProfile) { self.profile = profile }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        profile = try JSONDecoder().decode(ShortcutProfile.self, from: data)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return FileWrapper(regularFileWithContents: try encoder.encode(profile))
    }
}

private struct ShortcutRecorder: NSViewRepresentable {
    let physical: Bool
    let receive: (ShortcutChord?) -> Void

    func makeNSView(context: Context) -> RecorderView { RecorderView() }

    func updateNSView(_ view: RecorderView, context: Context) {
        view.physical = physical
        view.receive = receive
    }

    static func dismantleNSView(_ view: RecorderView, coordinator: ()) {
        view.stop()
    }

    final class RecorderView: NSView {
        var physical = false
        var receive: ((ShortcutChord?) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window == self.window, !event.isARepeat else { return event }
                let logical = ShortcutRouter.chord(event, physical: false)
                if logical == ShortcutChord("escape") {
                    self.receive?(nil)
                    return nil
                }
                if logical?.isReserved == true {
                    self.receive?(logical)
                    return nil
                }
                let shiftedSymbol: ShortcutChord? = if !self.physical,
                    let shifted = ShortcutRouter.shiftedSymbolChord(event),
                    shifted.modifiers.contains(.command),
                    shifted.key == "?" {
                    shifted
                } else {
                    nil
                }
                guard let chord = shiftedSymbol ?? ShortcutRouter.chord(event, physical: self.physical) else { return nil }
                self.receive?(chord)
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

private struct GlobalCueRecorder: NSViewRepresentable {
    let receive: (RecordGlobalCueChord?) -> Void

    func makeNSView(context: Context) -> RecorderView { RecorderView() }

    func updateNSView(_ view: RecorderView, context: Context) {
        view.receive = receive
    }

    static func dismantleNSView(_ view: RecorderView, coordinator: ()) {
        view.stop()
    }

    final class RecorderView: NSView {
        var receive: ((RecordGlobalCueChord?) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window == self.window, !event.isARepeat else { return event }
                let logical = ShortcutRouter.chord(event, physical: false)
                if logical == ShortcutChord("escape") {
                    self.receive?(nil)
                    return nil
                }
                if let logical {
                    self.receive?(RecordGlobalCueChord(logical))
                } else if let physical = ShortcutRouter.chord(event, physical: true) {
                    self.receive?(RecordGlobalCueChord(physical))
                }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

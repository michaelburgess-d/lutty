import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// The Settings inspector's sections. Each holds collapsible subsections (`LuttyDisclosure`).
enum SettingsSection: String, CaseIterable, Identifiable {
    case shortcuts = "Shortcuts"
    case interface = "UI"
    case editing = "Editing"
    case ai = "AI"

    var id: Self { self }

    var icon: String {
        switch self {
        case .shortcuts: "keyboard"
        case .interface: "macwindow"
        case .editing: "slider.horizontal.3"
        case .ai: "sparkles"
        }
    }

    /// The name the section control reads aloud and shows in its tooltip.
    var title: String {
        switch self {
        case .shortcuts: "Shortcuts"
        case .interface: "UI"
        case .editing: "Editing"
        case .ai: "AI Models"
        }
    }

    var detail: String {
        switch self {
        case .shortcuts: "Record, import and export keyboard shortcuts."
        case .interface: "Theme, tooltips, layout and developer options."
        case .editing: "Enhance, style previews, My Auto and media tools."
        case .ai: "The models AI Generation offers."
        }
    }
}

/// Settings, drawn in the inspector beside the shared preview. Every control is here: the section control, then
/// that section's collapsible subsections, sized for the inspector's 340–378 pt width.
struct LuttySettingsPanel: View {
    @Binding var section: SettingsSection
    /// Supplies the model catalogs and saved choices for AI Generation.
    @ObservedObject var generation: GenerationWorkspace
    /// False in capture sessions, which never list models from the network.
    var loadsModels = true
    /// The workspace's layout (`Workspace.layout`): the person's saved layout, or a capture's own copy.
    var layoutPreferences: Binding<LayoutPreferences>
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var model = Model()

    @MainActor
    private final class Model: ObservableObject {
        @Published var search = ""
        @Published var modelSearch = ""
        @Published var recording: ShortcutAction?
        @Published var physical = false
        @Published var message: String?
        @Published var includeImporter = false
        @Published var includeExporter = false
        @Published var pendingConflict: Assignment?
        /// Groups collapsed during the current shortcut search. A search opens every matching group; this keeps a
        /// group the person closes closed until the search text changes.
        @Published var searchCollapsed: Set<ShortcutAction.Group> = []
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
            VStack(alignment: .leading, spacing: 8) {
                LuttySegments(title: "Settings sections", selection: $section,
                              choices: SettingsSection.allCases.map { .init($0, $0.title) },
                              symbol: { $0.icon })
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
            case .ai: aiSection
            }
        }
        .foregroundStyle(LuttyTheme.primary)
        .onDisappear { cancelRecording() }
        .onChange(of: section) { _, _ in cancelRecording() }
        .onChange(of: model.search) { _, _ in model.searchCollapsed = [] }
        .fileImporter(isPresented: $model.includeImporter, allowedContentTypes: [.json]) { result in
            importProfile(result)
        }
        .fileExporter(isPresented: $model.includeExporter, document: ShortcutProfileFile(profile: settings.shortcuts),
                      contentType: .json, defaultFilename: "lutty-shortcuts") { result in
            if case let .failure(error) = result { model.message = error.localizedDescription }
        }
    }

    // MARK: Shortcuts

    private var shortcutsSection: some View {
        let groups = shortcutGroups()
        return VStack(alignment: .leading, spacing: 12) {
            keyboardControls
            HStack(spacing: 8) {
                LuttyIconButton(title: "Expand All", systemImage: "rectangle.expand.vertical",
                                detail: "Open every shortcut group.", showsTitle: true) {
                    setShortcutGroups(groups.map(\.group), expanded: true)
                }
                LuttyIconButton(title: "Collapse All", systemImage: "rectangle.compress.vertical",
                                detail: "Close every shortcut group.", showsTitle: true) {
                    setShortcutGroups(groups.map(\.group), expanded: false)
                }
                Spacer(minLength: 0)
            }
            .disabled(groups.isEmpty)
            if groups.isEmpty {
                Text("No matching shortcuts.").font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
            }
            ForEach(groups) { entry in
                LuttyDisclosure(entry.group.rawValue, id: Self.shortcutGroupID(entry.group),
                                detail: "\(entry.actions.count)", defaultExpanded: false,
                                expanded: searchExpansion(entry.group)) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(entry.actions, id: \.self) { shortcutRow($0) }
                    }
                }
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

    private func setShortcutGroups(_ groups: [ShortcutAction.Group], expanded: Bool) {
        withAnimation(.easeInOut(duration: 0.16)) {
            if model.search.isEmpty {
                settings.setSections(groups.map(Self.shortcutGroupID), expanded: expanded)
            } else {
                model.searchCollapsed = expanded ? [] : Set(groups)
            }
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
                    Button("Reset All", role: .destructive) {
                        cancelRecording()
                        settings.shortcuts = ShortcutProfile()
                    }
                }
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
                .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 8))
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
                        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 5))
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
                    Button("Reset to Default") { resetShortcut(action) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuIndicator(.hidden)
                .menuStyle(.borderlessButton)
                .frame(width: 17)
                .accessibilityLabel("Shortcut options for \(action.title)")
                .optionTooltip("Shortcut Options", detail: action.title)
            }
        }
        .padding(.leading, 19)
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
        model.physical = physical
        model.recording = action
        settings.isRecordingShortcut = true
    }

    private func cancelRecording() {
        if model.recording != nil { settings.isRecordingShortcut = false }
        model.recording = nil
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
        let conflicting = Set(action.defaults.flatMap { settings.shortcuts.conflicts(for: $0, assigning: action) })
        if conflicting.isEmpty {
            settings.shortcuts.reset(action)
        } else {
            let display = action.defaults.map(\.display).joined(separator: " / ")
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
        VStack(alignment: .leading, spacing: 18) {
            LuttyDisclosure("Appearance", id: "settings.ui.appearance", systemImage: "circle.lefthalf.filled") {
                appearanceControls
            }
            LuttyDisclosure("Tooltips", id: "settings.ui.tooltips", systemImage: "text.bubble") {
                tooltipControls
            }
            LuttyDisclosure("Layout", id: "settings.ui.layout", systemImage: "rectangle.3.group") {
                layoutControls
            }
            LuttyDisclosure("Developer", id: "settings.ui.developer", systemImage: "hammer") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Developer Mode", isOn: $settings.developerMode)
                    Text("Labels each major part of the window with the name of the Swift type that draws it, in "
                         + "small faint text at its top-right corner. Labels ignore clicks and never appear in captures.")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var appearanceControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            LuttyPicker("Theme", selection: $settings.appearance,
                        choices: LuttyAppearance.allCases.map { .init($0, $0.title) })
            .fixedSize()
            HStack(alignment: .top, spacing: 8) {
                themeSwatch("Canvas", color: LuttyTheme.canvas)
                themeSwatch("Inspector", color: LuttyTheme.inspector)
                themeSwatch("Controls", color: LuttyTheme.raised)
            }
            Toggle("Tab Artwork", isOn: $settings.showArt)
            LuttyIconButton(title: "Restore Appearance Defaults", systemImage: "arrow.counterclockwise", showsTitle: true) {
                settings.appearance = .nearBlack
                settings.showArt = true
            }
        }
    }

    /// The workspace layout (plan 56): the same preferences as the View menu, the shortcuts and the CLI's `view`
    /// commands. A setting, not an edit, so changes are not undoable and Automation does not record them.
    private var layoutControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            LuttyPicker("Media selector", selection: layoutPreferences.selector,
                        choices: SelectorSize.allCases.map { .init($0, MediaSelector.title($0)) })
            .fixedSize()
            if layoutPreferences.wrappedValue.selector == .grid {
                Slider(value: layoutPreferences.gridFraction, in: LayoutPreferences.gridFractionRange, step: 0.05) {
                    Text("Grid share")
                } minimumValueLabel: { Text("20%") } maximumValueLabel: { Text("80%") }
                .accessibilityValue(layoutPreferences.wrappedValue.gridFraction.formatted(.percent.precision(.fractionLength(0))))
                .sliderReset("Grid Share", value: layoutPreferences.gridFraction, to: LayoutPreferences.defaultGridFraction)
                Text("The grid takes " + layoutPreferences.wrappedValue.gridFraction.formatted(.percent.precision(.fractionLength(0)))
                     + " of the column. The preview keeps at least 120 points.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Toggle("Timeline Lanes", isOn: layoutPreferences.lanes)
            Toggle("Inspector", isOn: layoutPreferences.inspector)
            Text("Hiding the inspector hides these settings too. Bring it back with the button at the top of the "
                 + "rail, View ▸ Show Inspector or \(shortcutHint(.toggleInspector)).")
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LuttyPicker("Preview", selection: layoutPreferences.arrangement,
                        choices: [.init(.single, "Single"), .init(.multi, "Multi")])
            .fixedSize()
            LuttyPicker("Cells per page", selection: layoutPreferences.multiPerPage,
                        choices: LayoutPreferences.multiPerPageChoices.map { .init($0, "\($0)") })
            .fixedSize()
            ForEach(PreviewOverlay.allCases, id: \.self) { overlay in
                overlayRow(overlay)
            }
            LuttyIconButton(title: "Reset Layout", systemImage: "arrow.counterclockwise",
                            detail: "Restore the default selector, lanes, inspector, preview and overlays.",
                            showsTitle: true) {
                layoutPreferences.wrappedValue = .defaults
            }
        }
    }

    private func overlayRow(_ overlay: PreviewOverlay) -> some View {
        let placement = Binding {
            layoutPreferences.wrappedValue.placement(for: overlay)
        } set: { layoutPreferences.wrappedValue.setPlacement($0, for: overlay) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("\(overlay.title) overlay").font(LuttyTheme.bodyFont.weight(.medium))
                Spacer(minLength: 4)
                LuttyPicker("\(overlay.title) overlay position", selection: placement.anchor,
                            choices: OverlayAnchor.allCases.map { .init($0, $0.title) }, showsTitle: false)
                .fixedSize()
            }
            .optionTooltip("\(overlay.title) Overlay", detail: overlay.detail)
            Toggle("Hidden", isOn: placement.hidden)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.settings.overlay.\(overlay.rawValue)")
    }

    private func shortcutHint(_ action: ShortcutAction) -> String {
        settings.shortcuts.bindings(for: action).first.map(\.display) ?? "its shortcut"
    }

    private func themeSwatch(_ title: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            RoundedRectangle(cornerRadius: 6)
                .fill(color)
                .frame(height: 34)
                .overlay {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(LuttyTheme.divider)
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
        VStack(alignment: .leading, spacing: 12) {
            LuttyPicker("Tooltips", selection: $settings.tooltips.visibility,
                        choices: TooltipPreferences.Visibility.allCases.map { .init($0, $0.title) })
            .fixedSize()
            Slider(value: $settings.tooltips.delay, in: 0...2, step: 0.1) {
                Text("Hover delay")
            } minimumValueLabel: { Text("0 s") } maximumValueLabel: { Text("2 s") }
            .accessibilityValue(settings.tooltips.delay.formatted(.number.precision(.fractionLength(1))))
            .sliderReset("Tooltip Hover Delay", value: $settings.tooltips.delay, to: TooltipPreferences().delay)
            Text(settings.tooltips.delay.formatted(.number.precision(.fractionLength(1))) + " seconds")
                .foregroundStyle(LuttyTheme.secondary)
            if settings.tooltips.visibility == .timed {
                Slider(value: $settings.tooltips.duration, in: 0.5...5, step: 0.1) {
                    Text("Time before fading")
                } minimumValueLabel: { Text("0.5 s") } maximumValueLabel: { Text("5 s") }
                .accessibilityValue(settings.tooltips.duration.formatted(.number.precision(.fractionLength(1))))
                .sliderReset("Tooltip Display Time", value: $settings.tooltips.duration, to: TooltipPreferences().duration)
                Text(settings.tooltips.duration.formatted(.number.precision(.fractionLength(1))) + " seconds")
                    .foregroundStyle(LuttyTheme.secondary)
            }
            HStack(spacing: 8) {
                Label("Hover to preview", systemImage: "cursorarrow")
                    .padding(7)
                    .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 5))
                    .optionTooltip("Tooltip Preview", detail: "This uses the current timing and appearance.")
                Spacer(minLength: 0)
                LuttyIconButton(title: "Restore Tooltip Defaults", systemImage: "arrow.counterclockwise") {
                    settings.tooltips = TooltipPreferences()
                }
            }
        }
    }

    // MARK: Editing

    private var editingSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            LuttyDisclosure("Enhance", id: "settings.editing.enhance", systemImage: "wand.and.rays") {
                EnhanceSettings()
            }
            LuttyDisclosure("Styles", id: "settings.editing.styles", systemImage: Page.looks.icon) {
                VStack(alignment: .leading, spacing: 8) {
                    Slider(value: $settings.stylePreviewDelay, in: 0...2, step: 0.1) {
                        Text("Style preview delay")
                    } minimumValueLabel: { Text("0 s") } maximumValueLabel: { Text("2 s") }
                    .sliderReset("Style Preview Delay", value: $settings.stylePreviewDelay,
                                 to: LuttySettings.defaultStylePreviewDelay)
                    Text(settings.stylePreviewDelay.formatted(.number.precision(.fractionLength(1))) + " seconds")
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }
            LuttyDisclosure("My Auto", id: "settings.editing.myAuto", systemImage: "wand.and.stars") {
                PersonalAutoSettings(showsTitle: false)
            }
            LuttyDisclosure("Media Tools", id: "settings.editing.mediaTools", systemImage: "wrench.and.screwdriver") {
                VStack(alignment: .leading, spacing: 10) {
                    FFmpegControls(settings: settings)
                }
            }
        }
    }

    // MARK: AI

    private var aiSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            GenerationModelSettingsControls(generation: generation, search: $model.modelSearch)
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
                guard let chord = ShortcutRouter.chord(event, physical: self.physical) else { return nil }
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

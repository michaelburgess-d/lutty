import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

enum SettingsSection: String, CaseIterable, Identifiable {
    case keyboard = "Keyboard Shortcuts"
    case tools = "Tools"
    case appearance = "Appearance"
    case generation = "AI Generation"

    var id: Self { self }

    var icon: String {
        switch self {
        case .keyboard: "keyboard"
        case .tools: "wrench.and.screwdriver"
        case .appearance: "circle.lefthalf.filled"
        case .generation: "sparkles"
        }
    }

}

struct LuttySettingsPanel: View {
    @Binding var section: SettingsSection
    let paneWidth: CGFloat
    /// Supplies the model catalogs and saved choices for AI Generation.
    @ObservedObject var generation: GenerationWorkspace
    /// False in capture sessions, which never list models from the network.
    var loadsModels = true
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var model = Model()
    private static let shortcutRowHeight: CGFloat = 34
    private static let shortcutColumnCount = 4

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
        LuttyWorkspaceSplit(width: paneWidth, page: .settings) {
            LuttyWorkspacePage(title: section.rawValue) {
                switch section {
                case .keyboard: keyboardGrid
                case .tools: toolSettings
                case .appearance: appearanceTheme
                case .generation:
                    GenerationModelSettingsPage(generation: generation, search: model.modelSearch,
                                                loadsModels: loadsModels)
                }
            }
        } inspector: {
            VStack(alignment: .leading, spacing: 16) {
                LuttySegments(title: "Settings sections", selection: $section,
                              choices: SettingsSection.allCases.map { .init($0, $0.rawValue) },
                              symbol: { $0.icon })
                    .paletteAnchor(.settings(section))
                    .paletteScrollContainer(.settingsSections)

                switch section {
                case .keyboard:
                    keyboardControls
                case .tools:
                    FFmpegControls(settings: settings)
                case .appearance:
                    appearanceControls
                case .generation:
                    GenerationModelSettingsControls(generation: generation, search: $model.modelSearch)
                }
            }
        }
        .foregroundStyle(LuttyTheme.primary)
        .onDisappear { cancelRecording() }
        .onChange(of: section) { _, _ in cancelRecording() }
        .fileImporter(isPresented: $model.includeImporter, allowedContentTypes: [.json]) { result in
            importProfile(result)
        }
        .fileExporter(isPresented: $model.includeExporter, document: ShortcutProfileFile(profile: settings.shortcuts),
                      contentType: .json, defaultFilename: "lutty-shortcuts") { result in
            if case let .failure(error) = result { model.message = error.localizedDescription }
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
            }
            if let assignment = model.pendingConflict {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(assignment.display) overlaps a binding for \(assignment.conflicts.map(\.title).joined(separator: ", ")).")
                        .font(LuttyTheme.bodyFont)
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

    @ViewBuilder
    private var keyboardGrid: some View {
        let columns = shortcutColumns()
        if columns.isEmpty {
            Text("No matching shortcuts.").font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
        } else {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(0..<Self.shortcutColumnCount, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 2) {
                            if columns.indices.contains(index) {
                                ForEach(columns[index]) { row in
                                    switch row {
                                    case let .heading(group):
                                        Text(group.rawValue)
                                            .font(LuttyTheme.sectionFont)
                                            .foregroundStyle(LuttyTheme.secondary)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.85)
                                            .frame(height: Self.shortcutRowHeight, alignment: .bottom)
                                            .accessibilityAddTraits(.isHeader)
                                    case let .action(action):
                                        shortcutRow(action)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                .containerRelativeFrame(.horizontal) { width, _ in max(640, width) }
                .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private enum ShortcutRow: Identifiable {
        case heading(ShortcutAction.Group)
        case action(ShortcutAction)

        var id: String {
            switch self {
            case let .heading(group): group.rawValue
            case let .action(action): action.rawValue
            }
        }
    }

    private func shortcutColumns() -> [[ShortcutRow]] {
        let groups = ShortcutAction.Group.allCases.compactMap { group -> (ShortcutAction.Group, [ShortcutAction])? in
            let actions = ShortcutAction.allCases.filter {
                $0.group == group && (model.search.isEmpty || $0.title.localizedCaseInsensitiveContains(model.search) ||
                    chordLabel($0).localizedCaseInsensitiveContains(model.search))
            }
            return actions.isEmpty ? nil : (group, actions)
        }
        guard !groups.isEmpty else { return [] }
        let count = Self.shortcutColumnCount
        let totalRows = groups.reduce(0) { $0 + 1 + $1.1.count }
        var rowLimit = max(3, (totalRows + count - 1) / count)

        while true {
            var columns: [[ShortcutRow]] = [[]]
            for (group, actions) in groups {
                var remaining = actions[...]
                while !remaining.isEmpty {
                    if columns[columns.count - 1].count >= rowLimit - 1 {
                        columns.append([])
                    }
                    let column = columns.count - 1
                    columns[column].append(.heading(group))
                    let available = rowLimit - columns[column].count
                    columns[column].append(contentsOf: remaining.prefix(available).map(ShortcutRow.action))
                    remaining = remaining.dropFirst(available)
                }
            }
            if columns.count <= count { return columns }
            rowLimit += 1
        }
    }

    private func shortcutRow(_ action: ShortcutAction) -> some View {
        HStack(spacing: 4) {
            Text(shortcutTitle(action))
                .font(LuttyTheme.bodyFont)
                .lineLimit(2)
                .minimumScaleFactor(0.92)
                .layoutPriority(1)
                .accessibilityLabel(action.title)
                .help(action.title)
            Spacer(minLength: 0)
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
                        .minimumScaleFactor(0.85)
                        .frame(minWidth: 20, maxWidth: 61)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 3)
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
        .padding(.horizontal, 5)
        .frame(height: Self.shortcutRowHeight)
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

    private var toolSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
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
            Label("Hover to preview", systemImage: "cursorarrow")
                .padding(7)
                .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 5))
                .optionTooltip("Tooltip Preview", detail: "This uses the current timing and appearance.")
            LuttyIconButton(title: "Restore Tooltip Defaults", systemImage: "arrow.counterclockwise") {
                settings.tooltips = TooltipPreferences()
            }
            Divider()
            Slider(value: $settings.stylePreviewDelay, in: 0...2, step: 0.1) {
                Text("Style preview delay")
            } minimumValueLabel: { Text("0 s") } maximumValueLabel: { Text("2 s") }
            .sliderReset("Style Preview Delay", value: $settings.stylePreviewDelay, to: LuttySettings.defaultStylePreviewDelay)
            Text(settings.stylePreviewDelay.formatted(.number.precision(.fractionLength(1))) + " seconds")
                .foregroundStyle(LuttyTheme.secondary)
            Divider()
            PersonalAutoSettings()
        }
    }

    private var appearanceTheme: some View {
        VStack(alignment: .leading, spacing: 14) {
            LuttyPicker("Theme", selection: $settings.appearance,
                        choices: LuttyAppearance.allCases.map { .init($0, $0.title) })
            .fixedSize()
            HStack(alignment: .top, spacing: 12) {
                themeSwatch("Canvas", color: LuttyTheme.canvas)
                themeSwatch("Inspector", color: LuttyTheme.inspector)
                themeSwatch("Controls", color: LuttyTheme.raised)
            }
        }
    }

    private func themeSwatch(_ title: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            RoundedRectangle(cornerRadius: 8)
                .fill(color)
                .frame(height: 84)
                .overlay {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(LuttyTheme.divider)
                }
                .accessibilityHidden(true)
            Text(title)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var appearanceControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle("Tab Artwork", isOn: $settings.showArt)
            LuttyIconButton(title: "Restore Appearance Defaults", systemImage: "arrow.counterclockwise", showsTitle: true) {
                settings.appearance = .nearBlack
                settings.showArt = true
            }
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

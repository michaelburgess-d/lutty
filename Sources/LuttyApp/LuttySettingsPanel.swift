import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

enum SettingsSection: String, CaseIterable, Identifiable {
    case keyboard = "Keyboard Shortcuts"
    case tools = "Tools"
    case appearance = "Appearance"

    var id: Self { self }

    var icon: String {
        switch self {
        case .keyboard: "keyboard"
        case .tools: "wrench.and.screwdriver"
        case .appearance: "circle.lefthalf.filled"
        }
    }

    var detail: String {
        switch self {
        case .keyboard: "Search, remap, or export shortcuts."
        case .tools: "Adjust previews and tooltips, and configure FFmpeg."
        case .appearance: "Set the theme and tab artwork."
        }
    }
}

struct LuttySettingsPanel: View {
    let section: SettingsSection
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var model = Model()
    private static let shortcutRowHeight: CGFloat = 28
    private static let shortcutColumnCount = 4

    @MainActor
    private final class Model: ObservableObject {
        @Published var search = ""
        @Published var recording: ShortcutAction?
        @Published var physical = false
        @Published var message: String?
        @Published var includeImporter = false
        @Published var includeExporter = false
        @Published var pendingConflict: Assignment?
    }

    private struct Assignment {
        let action: ShortcutAction
        let chord: ShortcutChord?
        let display: String
        let conflicts: [ShortcutAction]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                TabHeading(title: section.rawValue, page: .settings, wide: true)
                switch section {
                case .keyboard: keyboard
                case .tools: toolSettings
                case .appearance: appearanceSettings
                }
            }
            .frame(maxWidth: section == .keyboard ? .infinity : 760, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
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

    private var keyboard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Search shortcuts", text: $model.search)
                    .frame(maxWidth: 260)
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
                    .font(.callout)
                    .foregroundStyle(LuttyTheme.secondary)
            }
            if let assignment = model.pendingConflict {
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(assignment.display) overlaps a binding for \(assignment.conflicts.map(\.title).joined(separator: ", ")).")
                        .font(.callout)
                    HStack {
                        LuttyIconButton(title: "Replace Binding", systemImage: "checkmark", prominent: true) {
                            var profile = settings.shortcuts
                            for conflict in assignment.conflicts { profile.set(nil, for: conflict) }
                            if let chord = assignment.chord { profile.set(chord, for: assignment.action) }
                            else { profile.reset(assignment.action) }
                            settings.shortcuts = profile
                            model.pendingConflict = nil
                        }
                        LuttyIconButton(title: "Cancel", systemImage: "xmark") { model.pendingConflict = nil }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 8))
            }
            let columns = shortcutColumns()
            if columns.isEmpty {
                Text("No matching shortcuts.").font(.callout).foregroundStyle(LuttyTheme.secondary)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(0..<Self.shortcutColumnCount, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 2) {
                            if columns.indices.contains(index) {
                                ForEach(columns[index]) { row in
                                    switch row {
                                    case let .heading(group):
                                        Text(group.rawValue)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(LuttyTheme.secondary)
                                            .lineLimit(1)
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
            }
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
            Text(action.title.replacingOccurrences(of: "Go to ", with: "", options: .anchored))
                .font(.system(size: 14))
                .lineLimit(2)
                .minimumScaleFactor(0.92)
                .help(action.title)
            Spacer(minLength: 0)
            if model.recording == action {
                Text("Press keys")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(LuttyTheme.accent)
                    .background {
                        ShortcutRecorder(physical: model.physical) { chord in write(chord, for: action) }
                    }
                Button("Cancel", systemImage: "xmark", action: cancelRecording)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
            } else {
                Button { beginRecording(action, physical: false) } label: {
                    Text(chordLabel(action))
                        .font(.system(size: 12, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: 76, alignment: .trailing)
                        .padding(.horizontal, 3)
                        .background(LuttyTheme.canvas, in: RoundedRectangle(cornerRadius: 3))
                }
                .buttonStyle(.plain)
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
                .frame(width: 15)
                .accessibilityLabel("Shortcut options for \(action.title)")
                .optionTooltip("Shortcut Options", detail: action.title)
            }
        }
        .padding(.horizontal, 5)
        .frame(height: Self.shortcutRowHeight)
        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 5))
        .onDisappear {
            if model.recording == action { cancelRecording() }
        }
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

    private func importProfile(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let profile = try JSONDecoder().decode(ShortcutProfile.self, from: Data(contentsOf: url))
            let issues = profile.validationProblems()
            guard issues.isEmpty else {
                model.message = issues.joined(separator: " ")
                return
            }
            cancelRecording()
            settings.shortcuts = profile
            model.message = "Shortcut profile imported."
        } catch {
            model.message = error.localizedDescription
        }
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
            FFmpegControls(settings: settings)
        }
    }

    private var appearanceSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            LuttyPicker("Theme", selection: $settings.appearance,
                        choices: LuttyAppearance.allCases.map { .init($0, $0.title) })
            .fixedSize()
            Toggle("Tab Artwork", isOn: $settings.showArt)
            LuttyIconButton(title: "Restore Appearance Defaults", systemImage: "arrow.counterclockwise") {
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

import AppKit
import LuttyCore
import SwiftUI
import LuttyUnify
import LuttyProject

/// View-only shell layout commands surfaced in the Command Palette (`⌘K`) (`UX-134`, `UX-022`).
enum ShellLayoutCommand: String, CaseIterable, Sendable {
    case inspectorLeft
    case inspectorRight
    case collapseAllSections
    case expandAllSections

    var entryID: String { "shell.layout.\(rawValue)" }

    var title: String {
        switch self {
        case .inspectorLeft: "Move inspector to left"
        case .inspectorRight: "Move inspector to right"
        case .collapseAllSections: "Collapse All Sections"
        case .expandAllSections: "Expand All Sections"
        }
    }

    var keywords: [String] {
        switch self {
        case .inspectorLeft: ["inspector on left", "left-biased", "layout", "side", "rail", "sidebar"]
        case .inspectorRight: ["inspector on right", "right-biased", "layout", "side", "rail", "sidebar"]
        case .collapseAllSections: ["collapse", "sections", "fold", "close all", "inspector"]
        case .expandAllSections: ["expand", "sections", "unfold", "open all", "inspector"]
        }
    }

    var suggestedAction: String { "Run" }
}

/// Project lifecycle commands surfaced in the Command Palette (`⌘K`, Plan 102 §5.2).
enum ProjectPaletteCommand: String, CaseIterable, Sendable {
    case newProject
    case openProject
    case showShared
    case saveProject
    case saveProjectAs
    case projectSettings
    case consolidateMedia
    case closeProject
    case createReelFromSelection
    case createCompositeFromSelection

    var entryID: String { "project.\(rawValue)" }

    var title: String {
        switch self {
        case .newProject: "New Project…"
        case .openProject: "Open Project…"
        case .showShared: "Show Shared"
        case .saveProject: "Save Project"
        case .saveProjectAs: "Save Project As…"
        case .projectSettings: "Project Settings…"
        case .consolidateMedia: "Consolidate Media into Project…"
        case .closeProject: "Close Project"
        case .createReelFromSelection: "Create Reel Project from Selection…"
        case .createCompositeFromSelection: "Create Composite Project from Selection…"
        }
    }

    /// The shortcut action this row stands for. Its key comes from the person's shortcuts, and the action gets no
    /// second row of its own.
    var shortcutAction: ShortcutAction? {
        switch self {
        case .newProject: .newProject
        case .openProject: .openProject
        case .saveProject: .saveProject
        case .saveProjectAs: .saveProjectAs
        case .projectSettings: .projectSettings
        case .closeProject: .closeProject
        case .showShared, .consolidateMedia, .createReelFromSelection, .createCompositeFromSelection: nil
        }
    }

    var keywords: [String] {
        switch self {
        case .newProject: ["project", "hub", "home", "switch project", "create project", "new"]
        case .openProject: ["project", "luttyproj", "open", "import", "composite json"]
        case .showShared: ["shared", "sent", "exports", "whatsapp", "instagram", "reopen", "hub", "history"]
        case .saveProject: ["project", "save", "luttyproj", "flush"]
        case .saveProjectAs: ["project", "save as", "duplicate", "luttyproj"]
        case .projectSettings: ["project", "settings", "rename", "customise tabs", "project type", "change type", "storage"]
        case .consolidateMedia: ["project", "consolidate", "copy media", "managed", "self-contained", "package"]
        case .closeProject: ["project", "close", "return to hub", "hub", "home"]
        case .createReelFromSelection: ["project", "spawn", "reel", "unify", "selection", "new reel"]
        case .createCompositeFromSelection: ["project", "spawn", "composite", "talk", "selection", "new composite"]
        }
    }

    var suggestedAction: String { "Run" }
}

/// Collections commands surfaced in the Command Palette (`⌘K`).
enum CollectionPaletteCommand: String, CaseIterable, Sendable {
    case openCollections
    case newCollection
    case renameCollection
    case duplicateCollection
    case deleteCollection
    case addToCollection
    case toggleLarge
    case pinPicture
    case repeatPicture

    var entryID: String { "collections.\(rawValue)" }

    var title: String {
        switch self {
        case .openCollections: "Collections"
        case .newCollection: "New Collection…"
        case .renameCollection: "Rename Collection…"
        case .duplicateCollection: "Duplicate Collection"
        case .deleteCollection: "Delete Collection"
        case .addToCollection: "Add to Collection"
        case .toggleLarge: "Show Picture Large / Grid"
        case .pinPicture: "Pin / Unpin Picture in Collection"
        case .repeatPicture: "Repeat Picture in Collection"
        }
    }

    var keywords: [String] {
        switch self {
        case .openCollections: ["collections", "media", "contact sheet", "film frames", "set", "sequence"]
        case .newCollection: ["collection", "create", "new", "set"]
        case .renameCollection: ["collection", "rename", "title"]
        case .duplicateCollection: ["collection", "duplicate", "copy"]
        case .deleteCollection: ["collection", "delete", "remove"]
        case .addToCollection: ["collection", "add", "collect", "selected"]
        case .toggleLarge: ["collection", "large", "grid", "space", "preview"]
        case .pinPicture: ["collection", "pin", "unpin", "lock", "position"]
        case .repeatPicture: ["collection", "repeat", "duplicate", "picture"]
        }
    }

    var suggestedAction: String {
        switch self {
        case .openCollections: "Open"
        default: "Run"
        }
    }
}

/// What a palette row does when it runs. Each case calls an entry point the app already uses for the same
/// command, so undo, Automation recording and enablement need no palette-specific handling.
enum PaletteCommand: Sendable {
    /// Runs a Project Hub / project lifecycle command (Plan 102 §5.2).
    case project(ProjectPaletteCommand)
    /// Opens a recent saved `.luttyproj` package directly from the palette (Plan 102 §5.2).
    case recentProject(URL)
    /// `performShortcut`, the handler behind the action's keyboard shortcut.
    case action(ShortcutAction)
    /// Sets the page, as a click on the tab's title or rail icon does.
    case tab(Page)
    /// `activateStyleTile(_:mode: .only)`, as a click on the style's tile.
    case style(Cube)
    /// `applySavedRecipe` on the current media with all of the recipe's groups, as Apply Recipe ▸ Current Media.
    case recipe(UUID)
    /// Queues the selected media using the chosen preset and the current export destination.
    case exportPreset(ExportTarget)
    /// Queues the selected media using a saved user export preset.
    case userExportPreset(UserExportPreset)
    /// `addTextOverlay`, as the Text tab's preset menu.
    case textPreset(TextPreset)
    /// `UnifyWorkspace.choose`, as the Unify tab's style grid.
    case unifyStyle(UnifyStyle)
    /// `chooseMedia` without modifiers, as a plain click on a tile.
    case media(URL)
    /// `openFolder(_:)`, as Recent Folders on the Media tab.
    case recentFolder(URL)
    /// Opens the control's tab or Settings section and highlights it (PaletteJump.swift). Changes no edits.
    case control(PaletteDestination)
    /// Opens a registered inspector disclosure directly (e.g. `styles.recipes`). Changes no edits.
    case inspectorSection(String)
    /// Opens Settings at a specific `SettingsRegistry` key and highlights its row (`UX-126`). Changes no edits.
    case setting(String)
    /// Starts a guided tutorial, or opens Help if another tutorial is already running (`UX-126`).
    case tutorial(TutorialGuide)
    /// Resumes a paused or interrupted guided tutorial at its saved step (`UX-128`).
    case resumeTutorial(TutorialGuide, stepIndex: Int)
    /// Opens Help without cancelling a running tutorial (`UX-126`). Changes no edits.
    case helpTopic(String)
    /// Opens Updates (`What's New`), optionally expanding the matching release disclosure (`UX-126`). Changes no edits.
    case whatsNew(releaseID: String?)
    /// Runs a shell layout preference command (Inspector side, Collapse/Expand All Sections). Changes no edits.
    case shellLayout(ShellLayoutCommand)
    /// Routes the clean external viewer to a secondary display (`nil` returns to Main Window Only, `UX-252`).
    case externalViewerDisplay(CGDirectDisplayID?)
    /// Starts or pauses Workflows step recording (`O-19`: Record Steps, with "Record Workflow" search synonym).
    case recordSteps
    /// Selects every file marked Pick across the library (`UX-104`).
    case selectPicks
    case createVirtualCopy
    case renameVirtualCopy
    /// Links the whole-frame look across the selected files (Plan 153).
    case linkLook
    /// Unlinks the look on the selected files (Plan 153).
    case unlinkLook
    /// Shifts the other selected camera's capture times to match the current file's camera.
    case matchCameraClocks
    /// Clears all per-camera clock corrections in the active project.
    case resetCameraClocks
    /// Opens the Find Frames temporary inspector for the current video clip.
    case findFrames
    /// Opens the transport Go to Time… popover for the current video clip.
    case goToTime
    /// Opens the transport Shot Volume popover for the target shot.
    case setShotVolume
    /// Copies the target shot's volume to every shot with sound.
    case applyShotVolumeToAll
    /// Resets every shot's volume to 0 dB, including Silent shots.
    case resetAllShotVolumes
    /// Levels speech loudness across shots by setting per-shot volumes.
    case levelDialogue
    /// Marks the start of a Composite passage to remove at the playhead.
    case compositeMarkPassageStart
    /// Removes the marked passage from every recording in Composite.
    case compositeRemovePassage
    /// Runs a Media › Collections command.
    case collection(CollectionPaletteCommand)
    /// Opens Media › Clip Sequence for the selected video.
    case makeClipSequence
    /// Opens the Activity delivery report for the most recent completed export.
    case inspectLastExport
    /// Opens the Activity delivery report for the most recent completed export without starting a full scan.
    case showLastExportReport
}

struct PaletteMediaSource: Equatable, Sendable {
    let files: [URL]
    let folder: URL?
}

/// The palette's state. The workspace builds the entries; this model searches them, keeps the selection and
/// remembers which entries were used. Usage is a local, UI-only preference.
@MainActor
final class CommandPaletteModel: ObservableObject {
    /// Results shown for one query. Media has its own smaller cap so a large folder cannot drown the commands.
    static let resultLimit = 60
    static let mediaLimit = 20
    /// Media is searched only after this many typed characters.
    static let mediaQueryLength = 2
    /// Bounds the media index for very large folders.
    static let mediaIndexLimit = 20_000

    @Published private(set) var isPresented = false
    @Published var query = "" {
        didSet { if query != oldValue { refreshResults(keepSelection: false) } }
    }
    @Published private(set) var results: [PaletteEntry] = []
    @Published private(set) var searchingMedia = false
    @Published var selectedID: String?
    /// Why the last Return did nothing, or what it did when the palette stayed open.
    @Published private(set) var notice: String?
    /// The command waiting for new keys. While it is set, every key goes to it instead of the search.
    @Published private(set) var recording: ShortcutRecording?
    /// Incremented to move keyboard focus back into the search field.
    @Published private(set) var focusRequest = 0

    struct ShortcutRecording {
        let title: String
        let action: ShortcutAction
        /// Keys other commands already use, waiting for the person to replace them or not.
        var overlap: (chord: ShortcutChord, message: String)?
    }

    private(set) var commands: [String: PaletteCommand] = [:]
    private var entriesByID: [String: PaletteEntry] = [:]
    private var index = PaletteIndex(entries: [])
    private var mediaSource: PaletteMediaSource?
    private var currentMedia: URL?
    private var mediaSearch: Task<Void, Never>?
    private var mediaBuild: Task<MediaIndex?, Never>?
    private var mediaIndex: MediaIndex?
    private var usage = PaletteUsageStore()
    private weak var restoreWindow: NSWindow?
    private weak var restoreResponder: NSResponder?

    var selectedEntry: PaletteEntry? {
        results.first { $0.id == selectedID } ?? results.first
    }

    func present(window: NSWindow?, entries: [(PaletteEntry, PaletteCommand)],
                 media: PaletteMediaSource, selection: URL?, initialQuery: String? = nil) {
        restoreWindow = window
        restoreResponder = window?.firstResponder
        notice = nil
        query = initialQuery ?? ""
        replace(entries: entries, media: media, selection: selection)
        isPresented = true
        refreshResults(keepSelection: false)
        focusRequest += 1
    }

    /// Rebuilds the entries after a command ran with the palette kept open, so availability is current.
    func replace(entries: [(PaletteEntry, PaletteCommand)], media: PaletteMediaSource, selection: URL?) {
        commands = Dictionary(entries.map { ($0.0.id, $0.1) }, uniquingKeysWith: { first, _ in first })
        entriesByID = Dictionary(entries.map { ($0.0.id, $0.0) }, uniquingKeysWith: { first, _ in first })
        index = PaletteIndex(entries: entries.map(\.0))
        currentMedia = selection
        if mediaSource != media {
            mediaBuild?.cancel()
            mediaBuild = nil
            mediaIndex = nil
            mediaSource = media
        }
    }

    /// Hides the palette, returns focus where it was, then runs `then` once the panel is gone, so a sheet or
    /// open panel the command shows is not covered by the palette.
    func close(then: (@MainActor @Sendable () -> Void)? = nil) {
        guard isPresented else { return }
        endRecording()
        isPresented = false
        let window = restoreWindow
        let responder = restoreResponder
        restoreWindow = nil
        restoreResponder = nil
        mediaSource = nil
        currentMedia = nil
        mediaSearch?.cancel()
        mediaSearch = nil
        mediaBuild?.cancel()
        mediaBuild = nil
        searchingMedia = false
        mediaIndex = nil
        index = PaletteIndex(entries: [])
        commands = [:]
        entriesByID = [:]
        results = []
        selectedID = nil
        notice = nil
        query = ""
        DispatchQueue.main.async { [weak window, weak responder] in
            if let window, window.isVisible {
                let view = responder as? NSView
                window.makeFirstResponder(view?.window === window ? view : nil)
            }
            then?()
        }
    }

    func moveSelection(by offset: Int) {
        guard !results.isEmpty else { return }
        let current = results.firstIndex { $0.id == selectedID } ?? 0
        let entry = results[min(results.count - 1, max(0, current + offset))]
        guard entry.id != selectedID else { return }
        selectedID = entry.id
        let availability = entry.disabledReason.map { "Unavailable: \($0)" } ?? entry.suggestedAction
        let value = entry.valueText.map { ", \($0)" } ?? ""
        luttyAnnounce("\(CommandPaletteOverlay.kindTitle(entry)), \(entry.title)\(value). \(availability)",
                      group: "palette.selection")
    }

    func beginRecording(_ action: ShortcutAction, title: String) {
        recording = ShortcutRecording(title: title, action: action)
        LuttySettings.shared.isRecordingShortcut = true
        notice = nil
        luttyAnnounce("Press the new keys for \(title). Escape keeps the old ones.")
    }

    func noteOverlap(_ chord: ShortcutChord, message: String) {
        recording?.overlap = (chord, message)
        luttyAnnounce("\(message) Return replaces, Escape keeps the old keys.")
    }

    func endRecording() {
        guard recording != nil else { return }
        recording = nil
        LuttySettings.shared.isRecordingShortcut = false
    }

    /// Shows new values and keys in the rows already listed, without changing their order under the person's hand.
    func refreshRows() {
        results = results.map { entriesByID[$0.id] ?? $0 }
    }

    func command(for entry: PaletteEntry) -> PaletteCommand? {
        if let command = commands[entry.id] { return command }
        return mediaIndex?.files[entry.id].map(PaletteCommand.media)
    }

    func noteUsed(_ entry: PaletteEntry) { usage.note(entry.id) }

    func show(_ message: String) {
        notice = message
        luttyAnnounce(message)
    }

    func requestFocus() { focusRequest += 1 }

    /// Something was typed, and neither the commands nor the files have it.
    var nothingMatches: Bool {
        results.isEmpty && !searchingMedia && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func refreshResults(keepSelection: Bool) {
        guard isPresented else { return }
        mediaSearch?.cancel()
        mediaSearch = nil
        searchingMedia = false

        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let used = usage.values
        let found = text.isEmpty ? emptyQueryResults(used) : index.search(text, usage: used, limit: Self.resultLimit)
        let retained = keepSelection && mediaIndex != nil ? results.filter { $0.kind == .media }.map(mediaAvailability) : []
        results = found + retained
        if !keepSelection || !results.contains(where: { $0.id == selectedID }) { selectedID = results.first?.id }
        if !keepSelection { notice = nil }

        guard text.unicodeScalars.dropFirst(Self.mediaQueryLength - 1).first != nil,
              let source = mediaSource, !source.files.isEmpty else { return }
        let build = mediaBuild ?? Task.detached(priority: .userInitiated) { MediaIndex(source) }
        mediaBuild = build
        let limit = Self.mediaLimit
        searchingMedia = true
        mediaSearch = Task.detached(priority: .userInitiated) { [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard let media = await build.value, !Task.isCancelled else { return }
            let matches = media.index.search(text, usage: used, limit: limit)
            guard !Task.isCancelled else { return }
            await self?.appendMedia(matches, index: media)
        }
    }

    private func appendMedia(_ matches: [PaletteEntry], index: MediaIndex) {
        guard isPresented, !Task.isCancelled else { return }
        mediaIndex = index
        searchingMedia = false
        results = results.filter { $0.kind != .media } + matches.map(mediaAvailability)
        if !results.contains(where: { $0.id == selectedID }) { selectedID = results.first?.id }
    }

    private func mediaAvailability(_ entry: PaletteEntry) -> PaletteEntry {
        let selected = currentMedia.map { mediaIndex?.files[entry.id] == $0 } ?? false
        let availability = ActionAvailability.when(!selected, disabledReason: "Selected now")
        return PaletteEntry(id: entry.id, kind: entry.kind, title: entry.title, suggestedAction: entry.suggestedAction,
                            disabledReason: availability.disabledReason)
    }

    /// Recent entries, then the most used, then the everyday starters that work now, then the rest in title order.
    private func emptyQueryResults(_ used: [String: PaletteIndex.Usage]) -> [PaletteEntry] {
        let known = used.filter { entriesByID[$0.key] != nil }
        let recent = known.compactMap { id, use in use.lastUsed.map { (id, $0) } }
            .sorted { $0.1 > $1.1 }.prefix(5).map(\.0)
        let frequent = known.filter { !recent.contains($0.key) && $0.value.count > 1 }
            .sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key < $1.key }
            .prefix(5).map(\.key)
        let own = Set(recent + frequent)
        let starters = PaletteIndex.starterIDs.filter { !own.contains($0) && entriesByID[$0]?.isEnabled == true }
        let leading = (recent + frequent + starters).compactMap { entriesByID[$0] }
        let ids = Set(leading.map(\.id))
        let rest = index.search("", usage: [:], limit: Self.resultLimit + ids.count).filter { !ids.contains($0.id) }
        return Array((leading + rest).prefix(Self.resultLimit))
    }

    private struct MediaIndex: Sendable {
        let index: PaletteIndex
        let files: [String: URL]

        init?(_ source: PaletteMediaSource) {
            var entries: [PaletteEntry] = []
            var files: [String: URL] = [:]
            for url in source.files {
                if Task.isCancelled { return nil }
                let id = "media:\(url.path)"
                guard files[id] == nil else { continue }
                files[id] = url
                let descriptor = PaletteCatalog.MediaDescriptor(url: url, folder: source.folder)
                entries.append(PaletteCatalog.mediaEntry(descriptor))
            }
            index = PaletteIndex(entries: entries)
            self.files = files
        }
    }
}

/// When each palette entry was last used and how often, kept in user defaults on this Mac only.
struct PaletteUsageStore {
    private struct Record: Codable {
        var lastUsed: Date
        var count: Int
    }

    private static let key = "LuttyCommandPaletteUsage"
    private static let limit = 200
    private var records: [String: Record]

    init() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        records = data.flatMap { try? JSONDecoder().decode([String: Record].self, from: $0) } ?? [:]
    }

    var values: [String: PaletteIndex.Usage] {
        records.mapValues { PaletteIndex.Usage(lastUsed: $0.lastUsed, count: $0.count) }
    }

    mutating func note(_ id: String) {
        var record = records[id] ?? Record(lastUsed: .now, count: 0)
        record.lastUsed = .now
        record.count = min(record.count + 1, 1_000_000)
        records[id] = record
        if records.count > Self.limit {
            for (stale, _) in records.sorted(by: { $0.value.lastUsed < $1.value.lastUsed }).prefix(records.count - Self.limit) {
                records[stale] = nil
            }
        }
        if let data = try? JSONEncoder().encode(records) { UserDefaults.standard.set(data, forKey: Self.key) }
    }
}

// MARK: - Workspace

@MainActor
extension Workspace {
    private static let bundledChangelogReleases: [ReleaseEntry] = ReleaseChangelog.loadDefault().releases

    func openCommandPalette() {
        openCommandPalette(initialQuery: nil)
    }

    func openCommandPalette(initialQuery: String?) {
        if commandPalette.isPresented {
            if let initialQuery {
                commandPalette.query = initialQuery
                commandPalette.requestFocus()
            }
            return
        }
        // A held compare key or a style audition would otherwise stay on while the palette has the keyboard.
        endHeldPreviews()
        shortcutGuide.close()
        commandPalette.present(window: NSApp.keyWindow, entries: paletteEntries(),
                               media: paletteMediaSource(), selection: selection,
                               initialQuery: initialQuery)
    }

    func closeCommandPalette() { commandPalette.close() }

    func runSelectedPaletteEntry(keepOpen: Bool) {
        guard let entry = commandPalette.selectedEntry else {
            if commandPalette.nothingMatches { searchHelpFromPalette() } else { NSSound.beep() }
            return
        }
        runPaletteEntry(entry, keepOpen: keepOpen)
    }

    /// Checks availability again, because state can change while the palette is open, then runs the entry.
    func runPaletteEntry(_ entry: PaletteEntry, keepOpen: Bool) {
        let palette = commandPalette
        palette.endRecording()
        palette.selectedID = entry.id
        guard let command = palette.command(for: entry) else { return }
        if let reason = paletteAvailability(command).disabledReason {
            palette.show("\(entry.title): \(reason)")
            NSSound.beep()
            return
        }
        // Return changes a simple setting where it's listed; Command-Return opens it in Settings.
        if !keepOpen, case .setting(let key) = command, changeSettingFromPalette(entry, key: key) { return }
        if keepOpen && !paletteCommandLeavesPalette(command) {
            let failure = performPaletteCommand(command)
            if failure == nil { palette.noteUsed(entry) }
            palette.replace(entries: paletteEntries(), media: paletteMediaSource(), selection: selection)
            palette.refreshResults(keepSelection: true)
            if let failure {
                palette.show(failure)
                NSSound.beep()
            } else {
                palette.show("\(entry.kind == .exportPreset ? "Export requested" : "Ran") \(entry.title).")
            }
            palette.requestFocus()
        } else {
            palette.close { [weak self] in
                guard let self else { return }
                if let failure = self.paletteAvailability(command).disabledReason ?? self.performPaletteCommand(command) {
                    self.status = failure
                } else {
                    self.commandPalette.noteUsed(entry)
                }
            }
        }
    }

    /// Moves a setting to its next value and keeps the palette open. False for one that has to be opened instead.
    private func changeSettingFromPalette(_ entry: PaletteEntry, key: String) -> Bool {
        let settings = LuttySettings.shared
        guard let descriptor = SettingsRegistry.descriptor(for: key),
              let next = descriptor.nextValue(after: settings.value(for: key) ?? descriptor.defaultValue) else { return false }
        let palette = commandPalette
        do {
            try settings.set(next, for: key)
            palette.noteUsed(entry)
            palette.replace(entries: paletteEntries(), media: paletteMediaSource(), selection: selection)
            palette.refreshRows()
            palette.show("\(descriptor.title): \(settings.formattedValue(for: descriptor))")
        } catch {
            palette.show(FailureText.plainReason(for: error))
            NSSound.beep()
        }
        palette.requestFocus()
        return true
    }

    /// Closes the palette and looks for the typed words in Help.
    func searchHelpFromPalette() {
        let query = commandPalette.query
        commandPalette.close { [weak self] in self?.openHelp(topicQuery: query) }
    }

    /// Set Shortcut… on a command's row: the next keys pressed become its shortcut.
    func beginPaletteShortcut(_ entry: PaletteEntry) {
        guard let action = entry.shortcutAction else {
            NSSound.beep()
            return
        }
        commandPalette.selectedID = entry.id
        commandPalette.beginRecording(action, title: entry.title)
        commandPalette.requestFocus()
    }

    func setPaletteShortcut(_ chord: ShortcutChord, replacing: Bool = false) {
        let palette = commandPalette
        guard let recording = palette.recording else { return }
        var profile = LuttySettings.shared.shortcuts
        let result = profile.assign(chord, to: recording.action, replacing: replacing)
        switch result {
        case .assigned:
            LuttySettings.shared.shortcuts = profile
            palette.endRecording()
            palette.replace(entries: paletteEntries(), media: paletteMediaSource(), selection: selection)
            palette.refreshRows()
            palette.show("\(recording.title) is now \(chord.display).")
        case .reserved:
            palette.endRecording()
            palette.show("\(result.message(for: chord) ?? "") The shortcut wasn’t changed.")
            NSSound.beep()
        case .overlaps:
            palette.noteOverlap(chord, message: result.message(for: chord) ?? "")
        }
    }

    func cancelPaletteShortcut() {
        commandPalette.endRecording()
        commandPalette.show("The shortcut wasn’t changed.")
        commandPalette.requestFocus()
    }

    /// Every key while a shortcut is being set. Return replaces an overlap; Escape keeps the old keys.
    private func recordPaletteShortcut(_ event: NSEvent) {
        guard !event.isARepeat, let recording = commandPalette.recording else { return }
        let logical = ShortcutRouter.chord(event, physical: false)
        if logical == ShortcutChord("escape") {
            cancelPaletteShortcut()
        } else if logical == ShortcutChord("return"), let overlap = recording.overlap {
            setPaletteShortcut(overlap.chord, replacing: true)
        } else if let chord = ShortcutRecorder.chord(event, logical: logical, physical: false) {
            setPaletteShortcut(chord)
        }
    }

    /// Commands that open a panel or sheet, or move keyboard focus, close the palette even with ⌘Return.
    private func paletteCommandLeavesPalette(_ command: PaletteCommand) -> Bool {
        switch command {
        case .project, .recentProject:
            return true
        case .action(let action):
            return [.openFolder, .importMedia, .importStyles, .fullScreenPreview, .openSegmentSpeed, .pasteEditsSpecial, .showHistory, .focusSearch,
                    .focusGenerationPrompt, .reviewGeneration, .commandPalette, .retouch, .openModels, .openCamera, .styleAndSend].contains(action)
        case .recentFolder, .control, .inspectorSection, .setting, .tutorial, .resumeTutorial, .helpTopic, .whatsNew,
             .findFrames, .goToTime, .setShotVolume, .makeClipSequence, .inspectLastExport, .showLastExportReport, .createVirtualCopy, .renameVirtualCopy:
            // A jump needs the palette gone to show the control, setting or help view it opens.
            return true
        case .collection(let command):
            return [.openCollections, .newCollection, .renameCollection, .addToCollection].contains(command)
        case .tab, .exportPreset, .userExportPreset, .textPreset, .unifyStyle, .media:
            return cropDraftNeedsConfirmation
        case .style, .recipe, .shellLayout, .externalViewerDisplay, .recordSteps, .selectPicks, .linkLook, .unlinkLook,
             .matchCameraClocks, .resetCameraClocks,
             .applyShotVolumeToAll, .resetAllShotVolumes, .levelDialogue,
             .compositeMarkPassageStart, .compositeRemovePassage:
            return false
        }
    }

    private func performPaletteCommand(_ command: PaletteCommand) -> String? {
        switch command {
        case .project(let projectCommand):
            switch projectCommand {
            case .newProject:
                presentNewProjectHub()
            case .openProject:
                openProjectPanel()
            case .showShared:
                showSharedList()
            case .saveProject:
                Task { @MainActor [weak self] in await self?.saveProject() }
            case .saveProjectAs:
                saveProjectAsPanel()
            case .projectSettings:
                presentProjectSettings()
            case .consolidateMedia:
                consolidateProjectMediaPanel()
            case .closeProject:
                Task { @MainActor [weak self] in _ = await self?.closeCurrentProject(confirmUnsaved: true) }
            case .createReelFromSelection:
                Task { @MainActor [weak self] in await self?.spawnProjectFromSelection(kind: .reel) }
            case .createCompositeFromSelection:
                Task { @MainActor [weak self] in await self?.spawnProjectFromSelection(kind: .composite) }
            }
        case .recentProject(let url):
            Task { @MainActor [weak self] in await self?.openProject(at: url) }
        case .action(let action):
            return performPaletteAction(action)
        case .tab(let target):
            if !hasActiveProject, [.settings, .help, .updates].contains(target) {
                self.page = target
                showLayoutRegion(.inspector)
                tutorials.perform(.tab(target))
                return nil
            }
            let policy = activeTabPolicy
            switch target {
            case .looks:
                let destination: Page = (!policy.isVisible(.styles) && policy.isVisible(.picture))
                    ? .picture : .looks
                self.page = destination
                tutorials.perform(.tab(destination))
            case .unify:
                if policy.isVisible(.composite) && !policy.isVisible(.unify) {
                    openCompositeTab()
                } else if policy.isVisible(.unify) && !policy.isVisible(.composite) {
                    openUnifyTab()
                } else {
                    self.page = .unify
                }
                tutorials.perform(.tab(.unify))
            case .record:
                if policy.isVisible(.recordStream) && !policy.isVisible(.recordCapture) {
                    record.section = .stream
                } else if policy.isVisible(.recordCapture) && !policy.isVisible(.recordStream) {
                    record.section = .capture
                }
                self.page = .record
                tutorials.perform(.tab(.record))
            case .batch:
                let destination: Page = (!policy.isVisible(.batch) && policy.isVisible(.workflows))
                    ? .automation : .batch
                self.page = destination
                tutorials.perform(.tab(destination))
            default:
                self.page = target
                tutorials.perform(.tab(target))
            }
        case .style(let look):
            // Styles change the selected media; show it on a tab whose stage displays that media.
            if page.surface != .stage || showingGenerationJobPreview { page = .looks }
            activateStyleTile(look, mode: .only)
            if let stock = look.stockLook, tutorials.expected == .style(stock),
               let current = selection, tutorials.run?.source == nil || current == tutorials.run?.source {
                tutorials.perform(.style(stock))
            }
        case .recipe(let id):
            guard let recipe = workflow.recipes.first(where: { $0.id == id }), let selection else {
                return "Select a file and a saved recipe."
            }
            Task { await applySavedRecipe(recipe, groups: recipe.groups, targets: [selection]) }
        case .exportPreset(let target):
            if cropDraftNeedsConfirmation {
                leaveCropOrConfirm { [weak self] in
                    guard let self else { return }
                    self.selectBuiltInExportTarget(target)
                    if let selection = self.selection, selection == self.tutorials.run?.source {
                        self.tutorials.perform(.preset(target))
                    }
                    self.page = .export
                    _ = self.export(scope: .current)
                }
                return nil
            }
            if cropEditing { cancelCrop() }
            selectBuiltInExportTarget(target)
            if let selection, selection == tutorials.run?.source { tutorials.perform(.preset(target)) }
            page = .export
            return export(scope: .current) ? nil : status
        case .userExportPreset(let saved):
            if cropDraftNeedsConfirmation {
                leaveCropOrConfirm { [weak self] in
                    guard let self else { return }
                    self.selectUserExportPreset(saved)
                    self.page = .export
                    _ = self.export(scope: .current)
                }
                return nil
            }
            if cropEditing { cancelCrop() }
            selectUserExportPreset(saved)
            page = .export
            return export(scope: .current) ? nil : status
        case .textPreset(let preset):
            leaveCropOrConfirm { [weak self] in
                guard let self else { return }
                self.page = .text
                self.addTextOverlay(preset)
            }
        case .unifyStyle(let style):
            leaveCropOrConfirm { [weak self] in
                guard let self else { return }
                self.openUnifyTab()
                self.unify.choose(style)
            }
        case .media(let url):
            leaveCropOrConfirm { [weak self] in
                guard let self else { return }
                if self.page.surface != .stage { self.page = .media }
                self.chooseMedia(url, modifiers: [])
            }
        case .recentFolder(let url):
            openFolder(url)
        case .control(let destination):
            return jumpToPaletteDestination(destination)
        case .inspectorSection(let sectionID):
            openInspectorSection(sectionID)
        case .setting(let key):
            beginSettingJump(key)
        case .tutorial(let guide):
            if tutorials.run != nil {
                openInspectorSection("help.tutorials")
            } else {
                Task { @MainActor [weak self] in
                    await self?.beginIsolatedTutorial(guide)
                }
            }
        case .resumeTutorial(let guide, let stepIndex):
            if tutorials.run != nil {
                openInspectorSection("help.tutorials")
            } else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if await self.prepareTutorialProjectIfNeeded(for: guide) {
                        self.resumeTutorial(guide, at: stepIndex)
                    }
                }
            }
        case .helpTopic(let topicID):
            if previewFullscreen { leavePreviewFullscreen() }
            let query = HelpTopic.allHelpTopics.first(where: { $0.id == topicID })?.title ?? topicID
            openHelp(topicQuery: query)
        case .whatsNew(let releaseID):
            OptionTooltips.dismissAll()
            page = .updates
            showLayoutRegion(.inspector)
            if let releaseID {
                LuttySectionRegistry.open("updates.history")
                LuttySectionRegistry.open("updates.release.\(releaseID)")
            }
        case .shellLayout(let command):
            switch command {
            case .inspectorLeft: setLayoutSide(.left)
            case .inspectorRight: setLayoutSide(.right)
            case .collapseAllSections: setAllSections(false, in: currentSectionScope)
            case .expandAllSections: setAllSections(true, in: currentSectionScope)
            }
        case .externalViewerDisplay(let displayID):
            setExternalViewerDisplay(displayID)
        case .recordSteps:
            performWorkflowRecordingCommand()
        case .selectPicks:
            selectPicks()
        case .createVirtualCopy:
            if let selection { askForVirtualCopy(of: selection) }
        case .renameVirtualCopy:
            if let selection { askToRenameVirtualCopy(selection) }
        case .linkLook:
            linkLooks(editPasteTargets)
        case .unlinkLook:
            unlinkLooks(editPasteTargets)
        case .matchCameraClocks:
            matchCameraClocks()
        case .resetCameraClocks:
            resetCameraClocks()
        case .findFrames:
            openFrameFinder()
        case .goToTime:
            openGoToTime()
        case .setShotVolume:
            openShotVolumePopover()
        case .applyShotVolumeToAll:
            applyShotVolumeToAll()
        case .resetAllShotVolumes:
            resetAllShotVolumes()
        case .levelDialogue:
            levelDialogue()
        case .compositeMarkPassageStart:
            record.composite.markPassageStart()
        case .compositeRemovePassage:
            record.composite.removeMarkedPassage()
        case .collection(let command):
            switch command {
            case .openCollections:
                collections.open()
            case .newCollection:
                collections.promptNewCollection()
            case .renameCollection:
                collections.promptRenameActiveCollection()
            case .duplicateCollection:
                collections.duplicateActiveCollection()
            case .deleteCollection:
                collections.deleteActiveCollection()
            case .addToCollection:
                let targets = Array(selectedTargets)
                if let first = collections.recentCollections.first {
                    collections.addFromMedia(files: targets, to: first.id)
                } else {
                    collections.promptNewCollection(pendingMedia: targets)
                }
            case .toggleLarge:
                collections.toggleLarge()
            case .pinPicture:
                collections.togglePin()
            case .repeatPicture:
                collections.repeatPlacement()
            }
        case .makeClipSequence:
            if let video = singleSelectedVideoForClips {
                clips.open(film: video)
            }
        case .inspectLastExport:
            inspectLastExport()
        case .showLastExportReport:
            showLastExportReport()
        }
        return nil
    }

    /// Opens the destination's tab, or Settings at its section, and starts the scroll and highlight. It does not
    /// advance a tutorial or change an edit; the panel that owns the control opens the section it sits in.
    private func jumpToPaletteDestination(_ destination: PaletteDestination) -> String? {
        if destination == .viewerZoom {
            // Viewer Zoom lives in the transport's Preview group (UX-030, UX-060), not picture.viewer.
            focusTransportViewerZoom()
            return nil
        }
        guard let target = destination.page else { return "\(destination.title) cannot be found." }
        beginPaletteJump(destination, page: target)
        return nil
    }

    /// Reveals the transport Preview group's Viewer Zoom control without jumping to the retired `picture.viewer` section.
    private func focusTransportViewerZoom() {
        OptionTooltips.dismissAll()
        if page.surface != .stage || showingGenerationJobPreview {
            page = .picture
        }
        if previewFullscreen {
            leavePreviewFullscreen()
        }
        if multiPreviewEffective {
            setPreviewArrangement(.single)
        }
        let readout = viewerZoomReadout
        let notice = "Viewer Zoom (\(readout)) — in the Preview controls below"
        lastCommandNotice = notice
        status = notice
        luttyAnnounce("Viewer Zoom, \(readout), in the Preview controls below the viewer.")
    }

    /// Opens `target`, shows the inspector the destination lives in, and starts the jump. Every palette control and
    /// Settings destination sits in the inspector, so a hidden inspector is shown first with `showLayoutRegion`
    /// (a capture's own copy during a capture); otherwise the control never mounts. Tab-only jumps don't come here.
    func beginPaletteJump(_ destination: PaletteDestination, page target: Page) {
        if destination == .viewerZoom {
            focusTransportViewerZoom()
            return
        }
        OptionTooltips.dismissAll()
        if destination.leavesMask, isEditingAdjustmentLayer || drilledLocalMaskLayer != nil {
            selectWholeImageTarget()
        }
        if destination == .tonalRGB && isEditingShotPicture {
            pictureEditScope = .clip
        }
        let resolvedTarget: Page = destination == .compositeRegions ? .unify : target
        let plan = WorkspaceNavigationReducer.paletteJumpPlan(
            currentPage: page.automationName,
            targetPage: resolvedTarget.automationName,
            isFullscreen: previewFullscreen,
            inspectorShown: layout.isShown(.inspector),
            inspectorAutoRevealed: inspectorAutoRevealed
        )
        if destination == .compositeRegions {
            openCompositeTab()
        } else {
            if destination == .recordStream {
                record.section = .stream
            }
            if destination == .workflowGraph {
                automation.viewMode = .graph
            }
            if plan.shouldSwitchPage { page = resolvedTarget }
        }
        if plan.shouldLeaveFullscreen { leavePreviewFullscreen() }
        // Check after switching pages so leaving auto-revealed Settings never closes the Inspector on the destination.
        if !layout.isShown(.inspector) { showLayoutRegion(.inspector) }
        if let section = destination.sectionID { leaveCull(toShow: section) }
        paletteJump.begin(destination, page: resolvedTarget, selection: selection,
                          insideMask: drilledLocalMaskLayer != nil)
    }

    /// The shared availability rule, plus controls this window only draws for some media.
    private func paletteControlUnavailableReason(_ destination: PaletteDestination) -> String? {
        if let reason = destination.unavailableReason(
            hasSelection: selection != nil,
            isVideo: isVideo,
            hasFolder: currentFolder != nil
        ) {
            return reason
        }
        switch destination {
        case .folderEnhance, .folderAnalyze:
            if !saveEnabled { return "Library saving is unavailable" }
        case .audioEqualizer, .audioGain, .normalizeLoudness, .audioDenoise, .voiceIsolation, .audioMatch:
            // Audio draws Equaliser, Gain, Cleanup and Match only for a video with an audio track that has not been removed.
            if audioChannelCount == 0 { return "Needs a video with audio" }
            if grade.audio.removed { return "The audio track is removed" }
        case .exportQueue:
            if exportJobs.isEmpty { return "No exports in queue" }
        default:
            break
        }
        return nil
    }

    /// The palette's availability as an `ActionAvailability` (`UX-010`, `UXP-9`), over the one
    /// reason predicate below. Entry building (`paletteEntries`) stamps that predicate's string
    /// onto each `PaletteEntry` for the disabled row's caption; both run paths re-check through
    /// this value, so a row can never look enabled while running it would refuse, or the reverse.
    private func paletteAvailability(_ command: PaletteCommand) -> ActionAvailability {
        .from(disabledReason: paletteUnavailableReason(command))
    }

    /// Returns a concise palette availability reason when `target` is disallowed by the active project's
    /// `ProjectTabPolicy`, or when on the Project Hub with no active project (Plan 102 §5.2).
    func projectNavigationUnavailableReason(for target: Page) -> String? {
        if target == .settings || target == .help || target == .updates { return nil }
        guard let project = activeProject else { return "Open or start a project first" }
        if project.tabPolicy.isPageAllowed(target.automationName) { return nil }
        if let tab = Self.primaryProjectTab(for: target),
           ProjectTabPolicy.toggleableOptionalTabs(for: project.kind).contains(tab) {
            return "Hidden in Project Settings — enable \(tab.displayTitle) in Project Settings"
        }
        let kinds = ProjectKind.allCases.filter { ProjectTabPolicy(kind: $0).isPageAllowed(target.automationName) }
        return Self.availableInProjectsMessage(kinds)
    }

    /// Returns a concise palette availability reason when a specific `ProjectTab` (e.g. `.recordStream`,
    /// `.composite`, `.cull`) is not visible in the active project.
    func projectNavigationUnavailableReason(forTab tab: ProjectTab) -> String? {
        if tab == .settings || tab == .help || tab == .updates { return nil }
        guard let project = activeProject else { return "Open or start a project first" }
        if project.tabPolicy.isVisible(tab) { return nil }
        if ProjectTabPolicy.toggleableOptionalTabs(for: project.kind).contains(tab) {
            return "Hidden in Project Settings — enable \(tab.displayTitle) in Project Settings"
        }
        let kinds = ProjectKind.allCases.filter { ProjectTabPolicy.defaultTabs(for: $0).contains(tab) }
        return Self.availableInProjectsMessage(kinds)
    }

    /// Project-level availability check for shortcut actions shown in the Command Palette.
    func projectShortcutPaletteUnavailableReason(for action: ShortcutAction) -> String? {
        switch action {
        case .settingsTab, .helpTab, .updatesTab, .openModels, .openCamera, .openFolder, .importMedia,
             .quickCaptureLast, .quickCaptureDesktop, .quickCaptureAllSources, .quickCaptureWindow,
             .toggleRecordMicrophoneMute,
             .newProject, .openProject, .saveProject, .saveProjectAs, .projectSettings, .closeProject:
            return nil
        case .styleAndSend: return finishUnavailableReason
        case .recordCaptureTab:
            return projectNavigationUnavailableReason(forTab: .recordCapture)
        case .recordStreamTab:
            return projectNavigationUnavailableReason(forTab: .recordStream)
        case .recordCompositeTab, .addSelectionToComposite, .returnToComposite, .switchTrayToTakes,
             .compositeLayout1, .compositeLayout2, .compositeLayout3, .compositeLayout4, .compositeLayout5,
             .compositeLayout6, .compositeLayout7, .compositeLayout8, .compositeLayout9,
             .compositeNextFocus, .compositeCutScene:
            return projectNavigationUnavailableReason(forTab: .composite)
        case .startRecording:
            return projectNavigationUnavailableReason(forTab: .recordCapture)
        case .openInPicture:
            return projectNavigationUnavailableReason(forTab: .picture)
        case .toggleCullMode, .toggleFaceLoupe, .toggleCullOverlay, .compareGroupBest,
             .previousInGroup, .nextInGroup, .cullPicks, .cullReview, .cullAll, .toggleFiveStars, .closeLook:
            return projectNavigationUnavailableReason(forTab: .cull)
        case .focusGenerationPrompt, .addGenerationReference, .reviewGeneration:
            return projectNavigationUnavailableReason(forTab: .generation)
        case .quickExport, .copyForWhatsApp:
            return projectNavigationUnavailableReason(forTab: .export)
        case .applyBatch, .exportBatch:
            return projectNavigationUnavailableReason(forTab: .batch)
        case .mediaTab, .stylesTab, .pictureTab, .videoTab, .audioTab, .textTab, .exportTab,
             .unifyTab, .batchTab, .generationTab, .automationTab, .recordTab:
            guard let targetPage = ShortcutContext.shortcutPages[action],
                  let destination = Page.allCases.first(where: { $0.automationName == targetPage }) else {
                return nil
            }
            return projectNavigationUnavailableReason(for: destination)
        default:
            return nil
        }
    }

    private static func primaryProjectTab(for page: Page) -> ProjectTab? {
        switch page {
        case .media: .media
        case .looks: .styles
        case .touchUp: .picture
        case .picture: .picture
        case .video: .video
        case .videoEffects: .videoEffects
        case .audio: .audio
        case .text: .text
        case .export: .export
        case .record: .recordCapture
        case .unify: .unify
        case .batch: .batch
        case .generation: .generation
        case .automation: .workflows
        case .settings: .settings
        case .help: .help
        case .updates: .updates
        }
    }

    private static func availableInProjectsMessage(_ kinds: [ProjectKind]) -> String {
        switch kinds.count {
        case 0:
            return "Not available in this project"
        case 1:
            return "Available in \(kinds[0].displayName) projects"
        case 2:
            return "Available in \(kinds[0].displayName) and \(kinds[1].displayName) projects"
        default:
            let head = kinds.dropLast().map(\.displayName).joined(separator: ", ")
            return "Available in \(head), and \(kinds[kinds.count - 1].displayName) projects"
        }
    }

    private func paletteUnavailableReason(_ command: PaletteCommand) -> String? {
        switch command {
        case .project(let projectCommand):
            if projectSession.isTransitioning {
                return "Wait for the current project transition to finish"
            }
            switch projectCommand {
            case .newProject, .openProject, .showShared:
                return nil
            case .saveProject, .saveProjectAs, .projectSettings:
                return hasActiveProject ? nil : "Open or start a project first"
            case .consolidateMedia:
                return consolidateProjectMediaDisabledReason
            case .closeProject:
                return hasActiveProject ? nil : "No project open"
            case .createReelFromSelection, .createCompositeFromSelection:
                guard let project = activeProject else { return "Open or start a project first" }
                guard project.kind == .mediaEdit else { return "Available in Photo & Video projects" }
                return (!batchSelection.isEmpty || selection != nil) ? nil : "Select photos or videos first"
            }
        case .recentProject(let url):
            if projectSession.isTransitioning {
                return "Wait for the current project transition to finish"
            }
            if activeProject?.packageURL == url.standardizedFileURL { return "Open now" }
            return FileManager.default.fileExists(atPath: url.path) ? nil : "The project cannot be found"
        case .action(let action):
            return paletteUnavailableReason(action)
        case .tab(let target):
            if let reason = projectNavigationUnavailableReason(for: target) { return reason }
            return page == target ? "Open now" : nil
        case .style(let look):
            if let reason = projectNavigationUnavailableReason(for: .looks) { return reason }
            if selection == nil { return "Needs a selected file" }
            return styleToken(look) == nil ? "The style file is unavailable" : nil
        case .recipe(let id):
            if let reason = projectNavigationUnavailableReason(for: .looks) { return reason }
            guard let recipe = workflow.recipes.first(where: { $0.id == id }) else { return "The recipe was removed" }
            if recipe.groups.isEmpty { return "The recipe has no edits to apply" }
            return selection == nil ? "Needs a selected file" : nil
        case .exportPreset(let target):
            if let reason = projectNavigationUnavailableReason(for: .export) { return reason }
            if let reason = exportUnavailableReason(preset: target, scope: .current, ignoreSelectedUserPreset: true) { return reason }
            if let reason = rawPictureUnavailableReason(for: selection) { return reason }
            if tutorials.run?.pendingExport != nil { return "Wait for the tutorial export to finish" }
            guard let selection else { return "Needs a selected file" }
            guard let extensions = try? ProductionExport.outputExtensions(source: selection, preset: target.rawValue),
                  !extensions.isEmpty else { return "This preset needs a different media type" }
            return nil
        case .userExportPreset(let saved):
            if let reason = projectNavigationUnavailableReason(for: .export) { return reason }
            if let reason = rawPictureUnavailableReason(for: selection) { return reason }
            if tutorials.run?.pendingExport != nil { return "Wait for the tutorial export to finish" }
            guard let selection else { return "Needs a selected file" }
            guard saved.mediaKind == (GradeEngine.isVideo(selection) ? .video : .photo) else {
                return "This preset needs a different media type"
            }
            guard let extensions = try? ProductionExport.outputExtensions(source: selection, preset: saved.id),
                  !extensions.isEmpty else { return "This preset needs a different media type" }
            return nil
        case .textPreset:
            if let reason = projectNavigationUnavailableReason(for: .text) { return reason }
            return selection == nil ? "Needs a selected file" : nil
        case .unifyStyle:
            return projectNavigationUnavailableReason(forTab: .unify)
        case .media(let url):
            if !hasActiveProject { return "Open or start a project first" }
            if selection == url { return "Selected now" }
            return media.contains(url) || examples.contains(url) ? nil : "No longer in this folder"
        case .recentFolder(let url):
            if hasActiveProject, currentFolder?.standardizedFileURL == url.standardizedFileURL { return "Open now" }
            return FileManager.default.fileExists(atPath: url.path) ? nil : "The folder cannot be found"
        case .control(let destination):
            if destination == .compositeRegions,
               let reason = projectNavigationUnavailableReason(forTab: .composite) {
                return reason
            }
            if destination == .recordStream,
               let reason = projectNavigationUnavailableReason(forTab: .recordStream) {
                return reason
            }
            if let targetPage = destination.page,
               let reason = projectNavigationUnavailableReason(for: targetPage) {
                return reason
            }
            return paletteControlUnavailableReason(destination)
        case .inspectorSection(let sectionID):
            if sectionID.hasPrefix("styles."), let reason = projectNavigationUnavailableReason(for: .looks) {
                return reason
            }
            if sectionID.hasPrefix("audio."), let reason = projectNavigationUnavailableReason(for: .audio) {
                return reason
            }
            if sectionID.hasPrefix("export."), let reason = projectNavigationUnavailableReason(for: .export) {
                return reason
            }
            if sectionID == "audio.cleanup" {
                return paletteControlUnavailableReason(.audioDenoise)
            }
            return nil
        case .setting, .tutorial, .resumeTutorial, .helpTopic, .whatsNew:
            return nil
        case .shellLayout(let shellCommand):
            switch shellCommand {
            case .inspectorLeft:
                return layout.side == .left ? "Inspector is already on the left" : nil
            case .inspectorRight:
                return layout.side == .right ? "Inspector is already on the right" : nil
            case .collapseAllSections:
                if !layout.inspector { return "Inspector is hidden" }
                return hasAnyExpandedSectionInCurrentScope ? nil : "All sections are already collapsed"
            case .expandAllSections:
                if !layout.inspector { return "Inspector is hidden" }
                return allSectionsExpandedInCurrentScope ? "All sections are already expanded" : nil
            }
        case .externalViewerDisplay(let displayID):
            externalViewer.refreshDisplays()
            let displays = externalViewer.availableSecondaryDisplays
            if let displayID {
                guard displays.contains(where: { $0.id == displayID }) else {
                    return "Display is no longer connected"
                }
                return externalViewer.activeDisplayID == displayID ? "Showing on this display now" : nil
            } else {
                if displays.isEmpty && externalViewer.activeDisplayID == nil {
                    return ExternalViewerController.noDisplayDisabledReason
                }
                return externalViewer.activeDisplayID == nil ? "Active now" : nil
            }
        case .recordSteps:
            if let reason = projectNavigationUnavailableReason(forTab: .workflows) { return reason }
            return workflowRecordingUnavailableReason
        case .selectPicks:
            if let reason = projectNavigationUnavailableReason(forTab: .cull) { return reason }
            return fileScopeCounts.picked == 0 ? "Give files five stars in Media › Cull first" : nil
        case .createVirtualCopy:
            return virtualCopyProblem(selection)
        case .renameVirtualCopy:
            return renameVirtualCopyProblem(selection)
        case .linkLook:
            if let reason = projectNavigationUnavailableReason(for: .looks) { return reason }
            return editPasteTargets.count >= 2 ? nil : "Select two or more files first"
        case .unlinkLook:
            if let reason = projectNavigationUnavailableReason(for: .looks) { return reason }
            return editPasteTargets.contains(where: { isLookLinked($0) }) ? nil : "Select a file with a linked look first"
        case .matchCameraClocks:
            return matchCameraClocksUnavailableReason()
        case .resetCameraClocks:
            if !hasActiveProject { return "Open or start a project first" }
            return hasCameraClockCorrections ? nil : "No camera clock corrections are set"
        case .findFrames, .goToTime:
            if !hasActiveProject { return "Open or start a project first" }
            guard selection != nil, isVideo, duration > 0 else { return "Needs a selected video clip" }
            return nil
        case .setShotVolume:
            return shotVolumeDisabledReason()
        case .applyShotVolumeToAll:
            return applyShotVolumeToAllDisabledReason()
        case .resetAllShotVolumes:
            return resetAllShotVolumesDisabledReason
        case .levelDialogue:
            return levelDialogueDisabledReason
        case .compositeMarkPassageStart:
            guard isCompositeActive else { return "Only in Composite." }
            return record.composite.markPassageStartDisabledReason()
        case .compositeRemovePassage:
            guard isCompositeActive else { return "Only in Composite." }
            return record.composite.removePassageDisabledReason()
        case .collection(let command):
            if !hasActiveProject { return "Open or start a project first" }
            if !supportsCollections { return "Collections need a Photo & Video or Reel project" }
            switch command {
            case .openCollections, .newCollection:
                return nil
            case .renameCollection, .duplicateCollection, .deleteCollection:
                guard collectionsLoaded, collections.activeCollection != nil else { return "Create a collection first" }
                return nil
            case .addToCollection:
                guard !collectionsActive else { return "Select photos or a video in Media first" }
                guard !selectedTargets.isEmpty else { return "Select a photo or video first" }
                return nil
            case .toggleLarge:
                guard collectionsActive, !collections.activePlacements.isEmpty else { return "Open a collection with pictures first" }
                return nil
            case .pinPicture:
                guard !collections.isSearchActive else { return "Close the search first" }
                guard collectionsActive, !collections.selectedPlacementIDs.isEmpty else { return "Select a picture in Collections first" }
                return nil
            case .repeatPicture:
                guard !collections.isSearchActive else { return "Close the search first" }
                guard collectionsActive, collections.currentPlacement != nil else { return "Select a picture in Collections first" }
                return nil
            }
        case .makeClipSequence:
            if !hasActiveProject { return "Open or start a project first" }
            if !supportsClips { return "Clip sequences need a Photo & Video or Reel project" }
            if clipsActive { return nil }
            if batchSelection.count > 1 { return "Select a single video first" }
            guard let video = singleSelectedVideoForClips, GradeEngine.isVideo(video) else {
                return "Select a video first"
            }
            return nil
        case .inspectLastExport:
            return jobs.latestInspectableExportJobID == nil ? "Export a file first" : nil
        case .showLastExportReport:
            return lastExportReportUnavailableReason.map { reason in
                reason.hasSuffix(".") ? String(reason.dropLast()) : reason
            }
        }
    }

    /// Glossary display names for palette entries whose canonical titles in `PaletteDestination` and
    /// `ShortcutAction` (LuttyCore) still use retired terms (Plan 65 UX-001/UX-002). Entry IDs, commands and
    /// availability are unchanged, and every retired term stays searchable as a keyword. Remove this bridge
    /// once the LuttyCore titles themselves adopt the glossary.
    private static func paletteGlossaryEntry(_ entry: PaletteEntry, destination: PaletteDestination) -> PaletteEntry {
        let display: (String, [String])? = switch destination {
        case .sourceAuto:
            ("Normalise Source", ["source auto", "input style", "input profile", "auto color", "auto tone", "normalize source"])
        case .personalAuto:
            ("Remembered Tweaks", ["remember my tweaks", "make this my auto", "my auto", "my auto adjust", "auto adjust + my tweaks"])
        case .viewerZoom:
            ("Viewer Zoom", ["preview zoom", "transport", "preview group", "fit", "actual size", "picture.viewer"])
        case .straighten:
            (entry.title, ["level", "horizon"])
        case .audioEqualizer:
            ("Audio Equaliser", ["equalizer", "equaliser"])
        case .audioGain:
            (entry.title, ["level", "loudness", "trim", "audio.level"])
        case .normalizeLoudness:
            ("Normalise Loudness", ["normalize loudness", "level", "loudness", "audio.level"])
        case .textPresets:
            (entry.title, ["add text", "presets"])
        case .mediaFilter:
            (entry.title, ["filtered media", "shown files"])
        case .batchApply, .exportSettings:
            (entry.title, ["filtered media", "shown files"])
        case .keyboardSettings:
            (entry.title, ["shortcuts", "keyboard shortcuts", "keys"])
        case .appearanceSettings:
            ("Interface Settings", ["interface", "ui settings", "ui"])
        case .modelsSettings:
            ("On-Device Models Settings", ["on-device models", "models settings", "models"])
        case .generationSettings:
            ("Cloud AI Settings", ["cloud ai", "ai generation", "ai settings", "openrouter"])
        case .privacySettings:
            ("Privacy Settings", ["privacy", "permissions", "network", "camera", "microphone", "screen recording", "photos"])
        case .exposure:
            (entry.title, ["style controls", "picture controls", "look adjustments", "adjustments", "auto adjust"])
        case .warmth, .tint:
            (entry.title, ["temperature", "warmth & tint"])
        case .toolSettings:
            (entry.title, ["editing", "editing settings", "remembered tweaks"])
        default:
            nil
        }
        let reason = entry.disabledReason == "Needs selected media" ? "Needs a selected file" : entry.disabledReason
        guard display != nil || reason != entry.disabledReason else { return entry }
        return PaletteEntry(id: entry.id, kind: entry.kind, title: display?.0 ?? entry.title,
                            keywords: entry.keywords + (display?.1 ?? []),
                            shortcutText: entry.shortcutText, suggestedAction: entry.suggestedAction,
                            disabledReason: reason, shortcutAction: entry.shortcutAction)
    }

    private static func paletteGlossaryEntry(_ entry: PaletteEntry, action: ShortcutAction) -> PaletteEntry {
        let display: (String, [String])? = switch action {
        case .grabFrame:
            (entry.title, ["grab frame"])
        case .openSegmentSpeed:
            (entry.title, ["shot speed", "section", "segment", "clip"])
        case .resetSegmentSpeed:
            (entry.title, ["reset shot speed", "section", "segment", "clip"])
        case .deleteSection:
            (entry.title, ["delete segment", "delete cut", "delete title", "delete effect", "section", "segment", "clip"])
        case .rippleDelete:
            (entry.title, ["ripple", "ripple delete", "close gap", "section", "segment", "clip"])
        case .split:
            (entry.title, ["split section", "split segment", "split shot", "split clip", "section", "segment", "clip"])
        case .resetCuts:
            (entry.title, ["section", "segment", "clip"])
        case .resetEdits:
            ("Revert Edits", ["reset edits"])
        case .resetPicture:
            ("Reset Adjustments", ["reset picture adjustments", "style controls", "picture controls"])
        case .resetUI:
            (entry.title, ["reset layout"])
        case .toggleMediaSelector:
            (entry.title, ["hide media selector", "show media selector"])
        case .toggleInspector:
            (entry.title, ["hide inspector", "show inspector"])
        case .addSelectionToComposite:
            (entry.title, ["add selected media to composite", "add selected files to composite", "compose selected"])
        case .returnToComposite:
            (entry.title, ["back to composite", "fix in editor", "composite"])
        case .switchTrayToTakes:
            (entry.title, ["show session takes", "takes", "record tray", "media tray"])
        case .quickCaptureLast:
            (entry.title, ["quick capture", "menu bar", "record til stop", "start recording"])
        case .quickCaptureDesktop:
            (entry.title, ["quick capture", "menu bar", "screen recording", "desktop"])
        case .quickCaptureAllSources:
            (entry.title, ["quick capture", "menu bar", "camera and screen", "multicam"])
        case .quickCaptureWindow:
            (entry.title, ["quick capture", "menu bar", "frontmost window", "window capture"])
        case .toggleRecordMicrophoneMute:
            (entry.title, ["mute mic", "unmute", "microphone", "record", "stream", "menu bar"])
        default:
            nil
        }
        guard let display else { return entry }
        return PaletteEntry(id: entry.id, kind: entry.kind, title: display.0,
                            keywords: entry.keywords + display.1,
                            shortcutText: entry.shortcutText, suggestedAction: entry.suggestedAction,
                            disabledReason: entry.disabledReason, shortcutAction: entry.shortcutAction)
    }

    /// A setting's row with its value now, and what Return does to it.
    private static func paletteSettingEntry(_ entry: PaletteEntry, key: String) -> PaletteEntry {
        let settings = LuttySettings.shared
        guard let descriptor = SettingsRegistry.descriptor(for: key) else { return entry }
        let value: String? = switch descriptor.kind {
        case .bool, .choice, .int, .double: settings.formattedValue(for: descriptor)
        case .string, .optionalString, .stringList: nil
        }
        let next = descriptor.nextValue(after: settings.value(for: key) ?? descriptor.defaultValue)
        let action: String = switch next {
        case .bool(let on): on ? "Turn On" : "Turn Off"
        case .some(let next): "Change to \(settings.formattedValue(for: descriptor, value: next))"
        case nil: entry.suggestedAction
        }
        return PaletteEntry(id: entry.id, kind: entry.kind, title: entry.title, keywords: entry.keywords,
                            suggestedAction: action, disabledReason: entry.disabledReason,
                            settingKey: entry.settingKey, subtitle: entry.subtitle, valueText: value)
    }

    /// Every entry except media, in provider priority order. Availability is recorded now and checked again on run.
    private func paletteEntries() -> [(PaletteEntry, PaletteCommand)] {
        var entries: [(PaletteEntry, PaletteCommand)] = []
        let profile = LuttySettings.shared.shortcuts
        let policy = activeTabPolicy

        // Project lifecycle command group (Plan 102 §5.2).
        for projectCmd in ProjectPaletteCommand.allCases {
            let keys = projectCmd.shortcutAction.map { profile.bindings(for: $0).map(\.display) } ?? []
            let entry = PaletteEntry(
                id: projectCmd.entryID,
                kind: .action,
                title: projectCmd.title,
                keywords: projectCmd.keywords,
                shortcutText: keys.isEmpty ? nil : keys.joined(separator: ", "),
                suggestedAction: projectCmd.suggestedAction,
                disabledReason: paletteUnavailableReason(.project(projectCmd)),
                shortcutAction: projectCmd.shortcutAction,
                subtitle: "Project"
            )
            entries.append((entry, .project(projectCmd)))
        }
        for recent in projectSession.recentProjects where recent.isAvailable {
            guard let packageURL = recent.resolvedURL else { continue }
            let parentFolder = packageURL.deletingLastPathComponent().lastPathComponent
            let subtitle = parentFolder.isEmpty
                ? recent.entry.kind.displayName
                : "\(recent.entry.kind.displayName) · \(parentFolder)"
            let entry = PaletteEntry(
                id: "project.recent:\(recent.entry.id.uuidString)",
                kind: .action,
                title: "Open Recent: \(recent.entry.name)",
                keywords: [
                    "open recent", "recent project", "project", recent.entry.name,
                    recent.entry.kind.displayName, parentFolder, packageURL.path,
                ],
                suggestedAction: "Open Project",
                disabledReason: paletteUnavailableReason(.recentProject(packageURL)),
                subtitle: subtitle
            )
            entries.append((entry, .recentProject(packageURL)))
        }

        for entry in PaletteCatalog.shortcutEntries(
            profile: profile,
            page: page.automationName,
            disabledReason: { paletteUnavailableReason(.action($0)) }
        ) {
            // Project commands are listed above, with their recent projects.
            if let action = entry.shortcutAction, !ShortcutAction.projectActions.contains(action) {
                entries.append((Self.paletteGlossaryEntry(entry, action: action), .action(action)))
            }
        }

        for shellCmd in ShellLayoutCommand.allCases {
            let entry = PaletteEntry(
                id: shellCmd.entryID,
                kind: .action,
                title: shellCmd.title,
                keywords: shellCmd.keywords,
                suggestedAction: shellCmd.suggestedAction,
                disabledReason: paletteUnavailableReason(.shellLayout(shellCmd))
            )
            entries.append((entry, .shellLayout(shellCmd)))
        }

        let recordStepsEntry = PaletteEntry(
            id: "action.recordSteps",
            kind: .action,
            title: workflowRecordingCommand.menuTitle,
            keywords: [
                "record workflow", "record steps", "pause recording", "pause recording steps",
                "workflows", "automation", "macro", "capture steps",
            ],
            suggestedAction: "Run",
            disabledReason: paletteUnavailableReason(.recordSteps)
        )
        entries.append((recordStepsEntry, .recordSteps))

        let selectPicksEntry = PaletteEntry(
            id: "action.selectPicks",
            kind: .action,
            title: "Select Five Stars",
            keywords: ["select picks", "picks", "picked", "cull", "batch", "selection", "star", "rating"],
            suggestedAction: "Run",
            disabledReason: paletteUnavailableReason(.selectPicks)
        )
        entries.append((selectPicksEntry, .selectPicks))

        let createVirtualCopyEntry = PaletteEntry(
            id: "action.createVirtualCopy",
            kind: .action,
            title: Self.createVirtualCopyLabel,
            keywords: ["virtual copy", "duplicate", "version", "second edit", "variant"],
            suggestedAction: "Run",
            disabledReason: paletteUnavailableReason(.createVirtualCopy)
        )
        entries.append((createVirtualCopyEntry, .createVirtualCopy))

        if activeProject?.kind == .mediaEdit {
            let renameVirtualCopyEntry = PaletteEntry(
                id: "action.renameVirtualCopy",
                kind: .action,
                title: Self.renameVirtualCopyLabel,
                keywords: ["rename virtual copy", "virtual copy", "rename copy", "version", "variant"],
                suggestedAction: "Run",
                disabledReason: paletteUnavailableReason(.renameVirtualCopy)
            )
            entries.append((renameVirtualCopyEntry, .renameVirtualCopy))
        }

        let linkLookEntry = PaletteEntry(
            id: "action.linkLook",
            kind: .action,
            title: "Link Look",
            keywords: ["link look", "linked look", "sync look", "style", "group", "selection"],
            suggestedAction: "Run",
            disabledReason: paletteUnavailableReason(.linkLook)
        )
        entries.append((linkLookEntry, .linkLook))

        let unlinkLookEntry = PaletteEntry(
            id: "action.unlinkLook",
            kind: .action,
            title: "Unlink Look",
            keywords: ["unlink look", "detach look", "linked look", "style", "selection"],
            suggestedAction: "Run",
            disabledReason: paletteUnavailableReason(.unlinkLook)
        )
        entries.append((unlinkLookEntry, .unlinkLook))

        let matchCameraClocksEntry = PaletteEntry(
            id: "action.matchCameraClocks",
            kind: .action,
            title: "Match Camera Clocks",
            keywords: ["match camera clocks", "camera clock", "clock", "sync clock", "time offset", "capture time", "cameras"],
            suggestedAction: "Run",
            disabledReason: paletteUnavailableReason(.matchCameraClocks)
        )
        entries.append((matchCameraClocksEntry, .matchCameraClocks))

        if hasCameraClockCorrections {
            let resetCameraClocksEntry = PaletteEntry(
                id: "action.resetCameraClocks",
                kind: .action,
                title: "Reset Camera Clocks",
                keywords: ["reset camera clocks", "clear camera clocks", "camera clock", "clock", "time offset", "capture time"],
                suggestedAction: "Run",
                disabledReason: paletteUnavailableReason(.resetCameraClocks)
            )
            entries.append((resetCameraClocksEntry, .resetCameraClocks))
        }

        let findFramesEntry = PaletteEntry(
            id: "action.findFrames",
            kind: .action,
            title: "Find Frames",
            keywords: [
                "find frames", "frames", "stills", "extract frames", "subtitles", "srt", "vtt",
                "dialogue", "contact sheet", "smart pick", "moments", "video frames",
            ],
            suggestedAction: "Open",
            disabledReason: paletteUnavailableReason(.findFrames)
        )
        entries.append((findFramesEntry, .findFrames))

        let goToTimeEntry = PaletteEntry(
            id: "action.goToTime",
            kind: .action,
            title: "Go to Time…",
            keywords: ["go to time", "jump to time", "seek", "timecode", "timestamp", "playhead"],
            suggestedAction: "Open",
            disabledReason: paletteUnavailableReason(.goToTime)
        )
        entries.append((goToTimeEntry, .goToTime))

        let setShotVolumeEntry = PaletteEntry(
            id: "action.setShotVolume",
            kind: .action,
            title: "Set Shot Volume…",
            keywords: ["shot volume", "volume", "loudness", "gain", "db", "decibels", "audio", "level", "clip volume"],
            suggestedAction: "Open",
            disabledReason: paletteUnavailableReason(.setShotVolume)
        )
        entries.append((setShotVolumeEntry, .setShotVolume))

        let applyShotVolumeToAllEntry = PaletteEntry(
            id: "action.applyShotVolumeToAll",
            kind: .action,
            title: "Apply Shot Volume to All Shots",
            keywords: ["apply shot volume", "all shots", "volume", "audio", "db", "decibels", "match volume"],
            suggestedAction: "Run",
            disabledReason: paletteUnavailableReason(.applyShotVolumeToAll)
        )
        entries.append((applyShotVolumeToAllEntry, .applyShotVolumeToAll))

        let resetAllShotVolumesEntry = PaletteEntry(
            id: "action.resetAllShotVolumes",
            kind: .action,
            title: "Reset All Shot Volumes",
            keywords: ["reset shot volume", "reset all shot volumes", "clear volume", "zero db", "volume", "audio"],
            suggestedAction: "Run",
            disabledReason: paletteUnavailableReason(.resetAllShotVolumes)
        )
        entries.append((resetAllShotVolumesEntry, .resetAllShotVolumes))

        let levelDialogueEntry = PaletteEntry(
            id: "action.levelDialogue",
            kind: .action,
            title: "Level Dialogue",
            keywords: ["level dialogue", "level speech", "dialogue", "speech", "shot volume", "loudness", "balance", "audio", "voice"],
            suggestedAction: "Run",
            disabledReason: paletteUnavailableReason(.levelDialogue)
        )
        entries.append((levelDialogueEntry, .levelDialogue))

        let markPassageEntry = PaletteEntry(
            id: "action.compositeMarkPassageStart",
            kind: .action,
            title: "Mark Passage Start",
            keywords: ["composite", "mark", "start", "passage", "cut", "remove", "range"],
            suggestedAction: "Run",
            disabledReason: paletteUnavailableReason(.compositeMarkPassageStart)
        )
        entries.append((markPassageEntry, .compositeMarkPassageStart))

        let removePassageEntry = PaletteEntry(
            id: "action.compositeRemovePassage",
            kind: .action,
            title: "Remove Passage",
            keywords: ["composite", "remove passage", "cut", "delete", "range", "take", "trim"],
            suggestedAction: "Run",
            disabledReason: paletteUnavailableReason(.compositeRemovePassage)
        )
        entries.append((removePassageEntry, .compositeRemovePassage))

        for command in CollectionPaletteCommand.allCases {
            let entry = PaletteEntry(
                id: command.entryID,
                kind: command == .openCollections ? .tab : .action,
                title: command.title,
                keywords: command.keywords,
                suggestedAction: command.suggestedAction,
                disabledReason: paletteUnavailableReason(.collection(command))
            )
            entries.append((entry, .collection(command)))
        }
        let makeClipSequenceEntry = PaletteEntry(
            id: "clips.makeSequence",
            kind: .action,
            title: "Make Clip Sequence…",
            keywords: ["clip", "clips", "sequence", "split", "lesson", "chapters", "moments", "silence", "video"],
            suggestedAction: "Open",
            disabledReason: paletteUnavailableReason(.makeClipSequence)
        )
        entries.append((makeClipSequenceEntry, .makeClipSequence))
        let inspectLastExportEntry = PaletteEntry(
            id: "action.inspectLastExport",
            kind: .action,
            title: "Inspect Last Export",
            keywords: [
                "inspect last export", "inspect", "check export", "delivery report", "see report",
                "verify export", "fault", "activity",
            ],
            suggestedAction: "Open",
            disabledReason: paletteUnavailableReason(.inspectLastExport)
        )
        entries.append((inspectLastExportEntry, .inspectLastExport))

        let lastExportReportEntry = PaletteEntry(
            id: "action.showLastExportReport",
            kind: .action,
            title: "Show Last Export Report",
            keywords: [
                "show last export report", "last export report", "export report", "delivery report",
                "see report", "export check", "check report", "activity",
            ],
            suggestedAction: "Open",
            disabledReason: paletteUnavailableReason(.showLastExportReport)
        )
        entries.append((lastExportReportEntry, .showLastExportReport))

        externalViewer.refreshDisplays()
        let secondaryDisplays = externalViewer.availableSecondaryDisplays
        let mainWindowViewerEntry = PaletteEntry(
            id: "viewer.external.mainWindowOnly",
            kind: .action,
            title: "Show Viewer On: Main Window Only",
            keywords: ["show viewer on", "main window only", "external viewer", "second display", "airplay", "tv", "monitor", "screen", "stop external"],
            suggestedAction: "Run",
            disabledReason: paletteUnavailableReason(.externalViewerDisplay(nil))
        )
        entries.append((mainWindowViewerEntry, .externalViewerDisplay(nil)))
        for display in secondaryDisplays {
            let entry = PaletteEntry(
                id: "viewer.external.display.\(display.id)",
                kind: .action,
                title: "Show Viewer On: \(display.name)",
                keywords: ["show viewer on", display.name, "external viewer", "second display", "airplay", "tv", "monitor", "screen"],
                suggestedAction: "Run",
                disabledReason: paletteUnavailableReason(.externalViewerDisplay(display.id))
            )
            entries.append((entry, .externalViewerDisplay(display.id)))
        }

        let tabPages = Page.allCases
        let tabEntries = PaletteCatalog.tabEntries(tabPages.map { target in
            let keys = target.shortcut.map { profile.bindings(for: $0).map(\.display) } ?? []
            let displayTitle: String = switch target {
            case .unify: target.railLabel(for: policy)
            case .picture: "Frame"
            default: target.rawValue
            }
            return PaletteCatalog.TabDescriptor(
                pageName: target.automationName,
                title: displayTitle,
                keywords: [target.rawValue, target.railLabel, target.sectionTitle, "tab", "page"] + target.paletteKeywords,
                shortcutText: keys.isEmpty ? nil : keys.joined(separator: ", "),
                disabledReason: paletteUnavailableReason(.tab(target)),
                shortcutAction: target.shortcut
            )
        })
        entries.append(contentsOf: zip(tabEntries, tabPages.map(PaletteCommand.tab)))

        let destinations = PaletteDestination.allCases
        let controlEntries = PaletteCatalog.controlEntries(
            hasSelection: selection != nil,
            isVideo: isVideo,
            hasFolder: currentFolder != nil,
            disabledReason: { self.paletteUnavailableReason(.control($0)) }
        )
        let glossaryControlEntries = zip(controlEntries, destinations).map {
            Self.paletteGlossaryEntry($0.0, destination: $0.1)
        }
        entries.append(contentsOf: zip(glossaryControlEntries, destinations.map(PaletteCommand.control)))
        let recipesSectionEntry = PaletteEntry(
            id: "control:styles.recipes",
            kind: .control,
            title: "Recipes",
            keywords: ["styles", "styles.recipes", "recipe", "recipes", "save recipe", "apply recipe", "source"],
            suggestedAction: "Open Control",
            disabledReason: nil
        )
        entries.append((recipesSectionEntry, .inspectorSection("styles.recipes")))
        let reduceRumbleEntry = PaletteEntry(
            id: "control:audio.reduceRumble",
            kind: .control,
            title: "Reduce Rumble",
            keywords: ["audio", "audio.cleanup", "cleanup", "rumble filter", "high-pass", "high pass", "low cut", "wind", "cutoff", "hz"],
            suggestedAction: "Open Control",
            disabledReason: paletteUnavailableReason(.inspectorSection("audio.cleanup"))
        )
        entries.append((reduceRumbleEntry, .inspectorSection("audio.cleanup")))
        let exportDeliverEntry = PaletteEntry(
            id: "control:export.deliver",
            kind: .control,
            title: "Export Header",
            keywords: ["export.deliver", "deliver", "export", "quick export", "export primary action"],
            suggestedAction: "Open Control",
            disabledReason: nil
        )
        entries.append((exportDeliverEntry, .inspectorSection("export.deliver")))

        for entry in PaletteIndex.settingEntries(descriptors: SettingsRegistry.all) {
            let key: String
            if let settingKey = entry.settingKey {
                key = settingKey
            } else if entry.id.hasPrefix("setting:") {
                key = String(entry.id.dropFirst("setting:".count))
            } else {
                key = entry.id
            }
            entries.append((Self.paletteSettingEntry(entry, key: key), .setting(key)))
        }

        entries.append((PaletteIndex.tourEntry, .inspectorSection("help.startHere")))

        if tutorials.run == nil,
           let resumeID = LuttySettings.shared.resumeTutorialGuideID,
           let resumeGuide = TutorialGuide(rawValue: resumeID) {
            let stepIndex = LuttySettings.shared.resumeTutorialStepIndex
            let resumeEntry = PaletteIndex.resumeTutorialEntry(guide: resumeGuide, stepIndex: stepIndex)
            entries.append((resumeEntry, .resumeTutorial(resumeGuide, stepIndex: stepIndex)))
        }

        let tutorialGuides = TutorialGuide.allCases
        let tutorialEntries = PaletteIndex.tutorialEntries(guides: tutorialGuides)
        for (index, entry) in tutorialEntries.enumerated() {
            let guide = tutorialGuides.first {
                entry.id == "tutorial:\($0.rawValue)" || entry.id == $0.rawValue
            } ?? (tutorialGuides.indices.contains(index) ? tutorialGuides[index] : nil)
            if let guide {
                entries.append((entry, .tutorial(guide)))
            }
        }

        for entry in PaletteIndex.helpTopicEntries() {
            let topicID = entry.id.hasPrefix("help:")
                ? String(entry.id.dropFirst("help:".count))
                : entry.id
            entries.append((entry, .helpTopic(topicID)))
        }

        let releases = Self.bundledChangelogReleases
        for entry in PaletteIndex.whatsNewEntries(releases: releases) {
            let releaseID = releases.first { release in
                entry.subtitle == release.version || entry.id.hasPrefix("whatsNew:\(release.version):")
            }?.id
            entries.append((entry, .whatsNew(releaseID: releaseID)))
        }

        let validStyles: [(look: Cube, token: String)] = (stockStyles + looks).compactMap { look in
            styleToken(look).map { (look, $0) }
        }
        let styleEntries = PaletteCatalog.styleEntries(validStyles.map { item in
            PaletteCatalog.StyleDescriptor(
                token: item.token,
                title: item.look.title,
                keywords: item.look.kind == .stock ? ["style", "look"] : ["style", "look", "imported"],
                disabledReason: paletteUnavailableReason(.style(item.look))
            )
        })
        entries.append(contentsOf: zip(styleEntries, validStyles.map { .style($0.look) }))

        let recipes = workflow.recipes
        let recipeEntries = PaletteCatalog.recipeEntries(recipes.map { recipe in
            PaletteCatalog.RecipeDescriptor(
                id: recipe.id,
                name: recipe.name,
                groupTitles: recipe.groups.map(\.title),
                disabledReason: paletteUnavailableReason(.recipe(recipe.id))
            )
        })
        entries.append(contentsOf: zip(recipeEntries, recipes.map { .recipe($0.id) }))

        let exportTargets = ExportTarget.paletteCases
        let exportEntries = PaletteCatalog.exportPresetEntries(exportTargets.map { target in
            var keywords = [target.summary, target.category.title, "export", "preset"]
                + target.supportedKinds.map(\.title)
            if target.isCustomPreset { keywords.append("custom") }
            if target.isPrintPreset { keywords.append(contentsOf: ["print", "300 dpi"]) }
            return PaletteCatalog.PresetDescriptor(
                idPrefix: "export",
                id: target.rawValue,
                title: target.title,
                keywords: keywords,
                suggestedAction: "Export Current File",
                disabledReason: paletteUnavailableReason(.exportPreset(target))
            )
        })
        entries.append(contentsOf: zip(exportEntries, exportTargets.map(PaletteCommand.exportPreset)))

        let savedPresets = userExportPresets
        let savedExportEntries = PaletteCatalog.exportPresetEntries(savedPresets.map { saved in
            PaletteCatalog.PresetDescriptor(
                idPrefix: "export",
                id: saved.id,
                title: saved.name,
                keywords: [saved.mediaKind.title, ExportSet.presetTitle(for: saved.basePreset), "saved", "export", "preset"],
                suggestedAction: "Export Current File",
                disabledReason: paletteUnavailableReason(.userExportPreset(saved))
            )
        })
        entries.append(contentsOf: zip(savedExportEntries, savedPresets.map(PaletteCommand.userExportPreset)))

        let textPresets = TextPreset.allCases
        let textEntries = PaletteCatalog.textPresetEntries(textPresets.map { preset in
            PaletteCatalog.TextPresetDescriptor(
                idPrefix: "text",
                id: preset.rawValue,
                title: preset.title,
                keywords: [preset.kind.title, "text", "overlay"],
                disabledReason: paletteUnavailableReason(.textPreset(preset))
            )
        })
        entries.append(contentsOf: zip(textEntries, textPresets.map(PaletteCommand.textPreset)))

        let unifyStyles = UnifyStyle.gridTemplates
        let unifyEntries = PaletteCatalog.unifyStyleEntries(unifyStyles.map { style in
            PaletteCatalog.UnifyStyleDescriptor(
                rawValue: style.rawValue,
                title: style.title,
                disabledReason: paletteUnavailableReason(.unifyStyle(style))
            )
        })
        entries.append(contentsOf: zip(unifyEntries, unifyStyles.map(PaletteCommand.unifyStyle)))

        let folders = recentFolders
        let folderEntries = PaletteCatalog.folderEntries(folders.map { folder in
            PaletteCatalog.FolderDescriptor(
                idPrefix: "folder",
                path: folder.standardizedFileURL.path,
                title: folder.lastPathComponent,
                keywords: ["recent folder", folder.path],
                disabledReason: paletteUnavailableReason(.recentFolder(folder))
            )
        })
        entries.append(contentsOf: zip(folderEntries, folders.map(PaletteCommand.recentFolder)))

        return entries
    }

    private func paletteMediaSource() -> PaletteMediaSource {
        let limit = CommandPaletteModel.mediaIndexLimit
        let files = pictures.prefix(limit)
        let extra = showExamples ? examples.prefix(limit - files.count) : []
        return PaletteMediaSource(files: Array(files + extra), folder: currentFolder)
    }

    /// Keys while the palette is open. Escape closes, arrows move, Return runs, ⌘Return runs and keeps it open,
    /// ⌥Return sets the command's shortcut. On a simple setting, Return changes it and ⌘Return opens it.
    /// Typing goes to the search field; other command keys are held back from the menus and the workspace.
    func handlePaletteKey(_ event: NSEvent) -> Bool {
        // A sheet, alert or popover over the palette keeps its own keys.
        guard let window = event.window, window.isKeyWindow, !(window is NSPanel), !window.isSheet,
              window.attachedSheet == nil, NSApp.modalWindow == nil else { return false }
        if commandPalette.recording != nil {
            recordPaletteShortcut(event)
            return true
        }
        if let text = window.firstResponder as? NSTextView, text.hasMarkedText() { return false }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case 53:
            if !event.isARepeat { closeCommandPalette() }
            return true
        case 125: commandPalette.moveSelection(by: 1); return true
        case 126: commandPalette.moveSelection(by: -1); return true
        case 121: commandPalette.moveSelection(by: 8); return true
        case 116: commandPalette.moveSelection(by: -8); return true
        case 36, 76:
            if event.isARepeat { return true }
            if flags == .option {
                if let entry = commandPalette.selectedEntry { beginPaletteShortcut(entry) } else { NSSound.beep() }
            } else {
                runSelectedPaletteEntry(keepOpen: flags.contains(.command))
            }
            return true
        case 48: return true // Tab would move focus out of the search field.
        default: break
        }
        let toggle = LuttySettings.shared.shortcuts.bindings(for: .commandPalette)
        let chords = [ShortcutRouter.chord(event, physical: true), ShortcutRouter.chord(event, physical: false)]
        if chords.contains(where: { chord in chord.map { toggle.contains($0) } ?? false }) {
            if !event.isARepeat { closeCommandPalette() }
            return true
        }
        guard flags.contains(.command) else { return false }
        // Standard text editing and the reserved window commands still work.
        let logical = ShortcutRouter.chord(event, physical: false)
        if let logical {
            if logical.isReserved { return false }
            if let field = window.firstResponder as? NSTextView, field.isEditable {
                let editing: Set<ShortcutChord> = [
                    .init("a", .command), .init("c", .command), .init("v", .command), .init("x", .command),
                    .init("z", .command), .init("z", [.command, .shift]),
                    .init("left", .command), .init("right", .command), .init("delete", .command),
                    .init("left", [.command, .shift]), .init("right", [.command, .shift]),
                    .init("delete", [.command, .shift]),
                ]
                if editing.contains(logical) { return false }
            }
        }
        return true
    }
}

// MARK: - View

/// The palette, drawn over the window. It is part of the window's own view tree rather than a separate panel, so
/// it follows LuttyTheme and full-screen preview, and the workspace's key monitor can route keys to it.
struct CommandPaletteOverlay: View {
    let workspace: Workspace
    @ObservedObject var palette: CommandPaletteModel
    @FocusState private var searchFocused: Bool

    var body: some View {
        if palette.isPresented {
            ZStack(alignment: .top) {
                Color.black.opacity(0.32)
                    .contentShape(Rectangle())
                    .onTapGesture { workspace.closeCommandPalette() }
                    .accessibilityHidden(true)
                panel
                    .padding(.top, 64)
                    .padding(.horizontal, 16)
            }
        }
    }

    private var panel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
                TextField(ShortcutAction.commandPalette.named("Search…"), text: $palette.query)
                    .textFieldStyle(.plain)
                    .font(LuttyTheme.sectionFont)
                    .focused($searchFocused)
                    .accessibilityLabel("Search commands")
                    .accessibilityHint("Up and down arrows choose a result. Return runs it or changes the setting; "
                                       + "Command-Return runs it and keeps the palette open, or opens the setting. "
                                       + "Option-Return sets a command’s shortcut. Escape closes.")
                    .optionTooltip("Command Palette", detail: "Search actions, settings, tutorials, tabs, styles, and files.")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            LuttyDivider()
            if palette.results.isEmpty, palette.searchingMedia {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Searching files")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            } else if palette.nothingMatches {
                HStack(spacing: 8) {
                    Text("Nothing matches “\(palette.query)”.")
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Search Help") { workspace.searchHelpFromPalette() }
                        .buttonStyle(LuttyLinkButtonStyle())
                        .fixedSize()
                        .optionTooltip("Search Help", detail: "Looks for these words in Help.")
                }
                .font(LuttyTheme.secondaryFont)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            } else if palette.results.isEmpty {
                Text("Nothing to show.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            } else {
                results
            }
            LuttyDivider()
            footer
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
        }
        .frame(maxWidth: 600)
        .background(LuttyTheme.inspector, in: RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius))
        .overlay { RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius).strokeBorder(LuttyTheme.divider) }
        .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command Palette")
        .accessibilityAddTraits(.isModal)
        .onAppear { searchFocused = true }
        .onChange(of: palette.focusRequest) { _, _ in searchFocused = true }
    }

    @ViewBuilder
    private var footer: some View {
        if let recording = palette.recording {
            HStack(spacing: 10) {
                Text(recording.overlap?.message ?? "Press the new keys for \(recording.title).")
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(2)
                Spacer(minLength: 4)
                if let overlap = recording.overlap {
                    Button("Replace (↩)") { workspace.setPaletteShortcut(overlap.chord, replacing: true) }
                        .buttonStyle(LuttyLinkButtonStyle())
                        .fixedSize()
                        .optionTooltip("Replace", detail: "Uses the keys here and takes them from the other command.")
                }
                Button("Cancel (⎋)") { workspace.cancelPaletteShortcut() }
                    .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                    .fixedSize()
                    .optionTooltip("Cancel", detail: "Keeps the old keys.")
            }
        } else {
            VStack(alignment: .leading, spacing: 3) {
                if let notice = palette.notice {
                    Text(notice)
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(2)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                Text(keyHint)
                    .lineLimit(1)
                    .accessibilityHidden(true)
            }
        }
    }

    /// What the keys do to the chosen row.
    private var keyHint: String {
        guard let entry = palette.selectedEntry else {
            return palette.nothingMatches ? "↩ Search Help  ·  ⎋ Close" : "⎋ Close"
        }
        if let key = entry.settingKey {
            return SettingsRegistry.descriptor(for: key)?.changesInPlace == true
                ? "↩ \(entry.suggestedAction)  ·  ⌘↩ Open in Settings  ·  ⎋ Close"
                : "↩ Open in Settings  ·  ⎋ Close"
        }
        let shortcut = entry.shortcutAction == nil ? "" : "⌥↩ Set shortcut  ·  "
        return "↩ Run  ·  ⌘↩ Run and keep open  ·  \(shortcut)⎋ Close"
    }

    private var results: some View {
        let selectedID = palette.selectedID ?? palette.results.first?.id
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(palette.results) { entry in
                        CommandPaletteRow(
                            entry: entry,
                            kindTitle: Self.kindTitle(entry),
                            symbol: Self.kindSymbol(entry),
                            selected: entry.id == selectedID,
                            action: {
                                workspace.runPaletteEntry(entry, keepOpen: NSEvent.modifierFlags.contains(.command))
                                if palette.isPresented { palette.requestFocus() }
                            },
                            setShortcut: entry.shortcutAction == nil ? nil : { workspace.beginPaletteShortcut(entry) }
                        )
                        .id(entry.id)
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 380)
            .onChange(of: palette.selectedID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    static func kindSymbol(_ entry: PaletteEntry) -> String {
        switch entry.kind {
        case .action: "command"
        case .tab: "sidebar.right"
        case .style: "paintpalette"
        case .recipe: "doc.text"
        case .exportPreset: "square.and.arrow.up"
        case .textPreset: "textformat"
        case .unifyStyle: "film.stack"
        case .control: "slider.horizontal.3"
        case .setting: "gearshape"
        case .tutorial: "graduationcap"
        case .helpTopic: "questionmark.circle"
        case .whatsNew: "gift"
        case .media: "photo"
        case .recentFolder: "folder"
        }
    }

    static func kindTitle(_ entry: PaletteEntry) -> String {
        switch entry.kind {
        case .action: "Action"
        case .tab: "Tab"
        case .style: "Style"
        case .recipe: "Recipe"
        case .exportPreset: "Export"
        case .textPreset: "Text"
        case .unifyStyle: "Reel"
        case .control: "Control"
        case .setting: "Setting"
        case .tutorial: "Tutorial"
        case .helpTopic: "Help"
        case .whatsNew: "What's New"
        case .media: "Media"
        case .recentFolder: "Folder"
        }
    }
}

private struct CommandPaletteRow: View {
    let entry: PaletteEntry
    let kindTitle: String
    let symbol: String
    let selected: Bool
    let action: () -> Void
    /// Sets the command's shortcut. Nil for rows that can't have one.
    let setShortcut: (() -> Void)?

    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        HStack(spacing: 6) {
            row
            if let setShortcut, selected || hover.isHovered {
                Button("Set Shortcut…", action: setShortcut)
                    .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                    .font(LuttyTheme.captionFont)
                    .fixedSize()
                    .focusable(false)
                    .optionTooltip("Set Shortcut…", detail: "Press new keys for \(entry.title) here. ⌥↩ does the same.")
                    .accessibilityLabel("Set Shortcut for \(entry.title)")
                    .padding(.trailing, 10)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                .fill(selected ? LuttyTheme.accent.opacity(0.16) : .clear)
        }
        .onHover { hover.isHovered = $0 }
    }

    private var row: some View {
        let secondaryLine: String = if let reason = entry.disabledReason {
            reason
        } else if let subtitle = entry.subtitle, !subtitle.isEmpty {
            "\(kindTitle) · \(subtitle)"
        } else {
            kindTitle
        }
        let accessibilityValue = entry.disabledReason.map { "Unavailable: \($0)" }
            ?? [entry.valueText, entry.suggestedAction].compactMap { $0 }.joined(separator: ". ")
        let accessibilityHint = entry.shortcutText.map { "Shortcut \($0)" } ?? ""
        let titleColor = entry.isEnabled ? LuttyTheme.primary : LuttyTheme.secondary

        return Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(entry.isEnabled && selected ? LuttyTheme.accent : LuttyTheme.secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .medium))
                        .foregroundStyle(titleColor)
                        .lineLimit(1)
                    Text(secondaryLine)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let value = entry.valueText {
                    Text(value)
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let shortcut = entry.shortcutText {
                    Text(shortcut)
                        .font(LuttyTheme.captionFont.monospaced())
                        .foregroundStyle(LuttyTheme.secondary)
                }
                if entry.isEnabled && selected {
                    Text(entry.suggestedAction)
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.accent)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .accessibilityLabel("\(kindTitle), \(entry.title)")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(accessibilityHint)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

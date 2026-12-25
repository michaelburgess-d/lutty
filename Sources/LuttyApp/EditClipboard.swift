import AppKit
import LuttyCore
import SwiftUI

/// Copy Edits, Paste Edits, Paste Edits Special and Same as Previous (Plan 91).
///
/// A copy is a `PortableEditRecipe` built with every portable group. It is placed on the system pasteboard under a
/// Lutty type, so another Lutty window can paste it, and as plain JSON text, so it can be pasted into a file. Only
/// the Lutty type is read back: text on the pasteboard is never decoded as edits.
@MainActor
final class EditClipboard: ObservableObject {
    static let shared = EditClipboard()
    static let pasteboardType = NSPasteboard.PasteboardType("com.michaelburgess-d.lutty.edit-recipe")
    /// The same limit as importing a recipe file. Larger or malformed pasteboard data is refused before use.
    static let sizeLimit = 4 * 1024 * 1024

    struct Copied {
        let recipe: PortableEditRecipe
        let sourceTitle: String?
        let sourceURL: URL?
        let changeCount: Int
    }

    struct SpecialRequest: Identifiable {
        let id = UUID()
        let recipe: PortableEditRecipe
        /// The copied item's name when this process made the copy; nil for a copy from another process.
        let sourceTitle: String?
        let targets: Set<URL>
        let windowNumber: Int
        let stills: Int
        let selected: Set<RecipeGroup>
        var offered: [RecipeGroup] { RecipeGroup.allCases.filter { recipe.groups.contains($0) } }
    }

    /// The copy this process made, used while the pasteboard still holds it so its source name is known.
    private var copied: Copied?
    /// Republished when the app becomes active, so menus re-check a pasteboard another process may have changed.
    @Published private(set) var pasteboardChangeCount = NSPasteboard.general.changeCount
    @Published var special: SpecialRequest?
    /// One paste at a time: a second request while styles resolve would race the first.
    @Published private(set) var applying = false
    private var activation: NSObjectProtocol?

    private init() {
        activation = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.pasteboardChangeCount = NSPasteboard.general.changeCount }
        }
    }

    var hasEdits: Bool {
        let board = NSPasteboard.general
        if let copied, copied.changeCount == board.changeCount { return true }
        return board.availableType(from: [Self.pasteboardType]) != nil
    }

    /// The copied file's name while this process's copy is still on the pasteboard.
    var sourceTitle: String? { currentCopy?.sourceTitle }

    /// The copied file, which a paste leaves alone.
    fileprivate var sourceURL: URL? { currentCopy?.sourceURL }

    private var currentCopy: Copied? {
        copied.flatMap { $0.changeCount == NSPasteboard.general.changeCount ? $0 : nil }
    }

    func store(_ recipe: PortableEditRecipe, sourceTitle: String, sourceURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(recipe)
        guard data.count <= Self.sizeLimit else {
            throw LuttyError.message("These edits are too large to copy. Save them as a recipe instead.")
        }
        let board = NSPasteboard.general
        board.declareTypes([Self.pasteboardType, .string], owner: nil)
        guard board.setData(data, forType: Self.pasteboardType) else {
            throw LuttyError.message("Could not copy the edits to the clipboard.")
        }
        // JSON is UTF-8 by definition, and the encoder escapes control characters.
        board.setString(String(decoding: data, as: UTF8.self), forType: .string)
        copied = Copied(recipe: recipe, sourceTitle: sourceTitle, sourceURL: sourceURL, changeCount: board.changeCount)
        pasteboardChangeCount = board.changeCount
    }

    /// The edits on the pasteboard, or nil with a reason. Data from another process is untrusted.
    func load() -> Result<Copied, LuttyError> {
        let board = NSPasteboard.general
        if let copied, copied.changeCount == board.changeCount {
            return .success(copied)
        }
        copied = nil
        guard board.availableType(from: [Self.pasteboardType]) != nil,
              let data = board.data(forType: Self.pasteboardType) else {
            return .failure(.message("Copy the edits of a photo or clip first."))
        }
        guard data.count <= Self.sizeLimit else {
            return .failure(.message("The copied edits exceed the 4 MiB limit."))
        }
        guard let recipe = try? JSONDecoder().decode(PortableEditRecipe.self, from: data),
              (1...PortableEditRecipe.currentVersion).contains(recipe.version), !recipe.groups.isEmpty else {
            return .failure(.message("The clipboard has no edits this version of Lutty can paste."))
        }
        return .success(Copied(recipe: recipe, sourceTitle: nil, sourceURL: nil, changeCount: board.changeCount))
    }

    fileprivate func begin() -> Bool {
        guard !applying else { return false }
        applying = true
        return true
    }

    fileprivate func end() { applying = false }

    /// Builds a copy with every group the source can give. A style that is not imported, or text that a recipe
    /// cannot hold, drops that group rather than the whole copy; the caller reports what was left out.
    nonisolated static func recipe(copying grade: Grade, isVideo: Bool) throws -> (PortableEditRecipe, [RecipeGroup]) {
        var all = Set(RecipeGroup.allCases)
        // A still has no audio, and pasting its default audio onto a clip would reset that clip's mix.
        if !isVideo { all.remove(.audio) }
        if grade.shotMatch == nil { all.remove(.match) }
        if grade.retouch.isEmpty && grade.retouchOperations.isEmpty { all.remove(.retouch) }
        var firstError: Error?
        for omitted in [[], [RecipeGroup.styles], [.text], [.styles, .text]] {
            do {
                let recipe = try PortableEditRecipe(copyingEditsFrom: grade, groups: all.subtracting(omitted))
                return (recipe, omitted)
            } catch {
                firstError = firstError ?? error
            }
        }
        throw firstError ?? LuttyError.message("Could not copy these edits.")
    }

    static func names(_ groups: some Collection<RecipeGroup>) -> String {
        let titles = RecipeGroup.allCases.filter { groups.contains($0) }.map(shortTitle)
        switch titles.count {
        case 0: return "nothing"
        case 1: return titles[0]
        default: return titles.dropLast().joined(separator: ", ") + " and " + titles.last!
        }
    }

    static func shortTitle(_ group: RecipeGroup) -> String {
        switch group {
        case .styles: "Styles"
        case .picture: "Picture"
        case .crop: "Crop"
        case .auto: "Normalise Source"
        case .audio: "Audio"
        case .text: "Text"
        case .match: "Shot Match"
        case .retouch: "Retouch"
        case .source: "Input Profile"
        }
    }

    static func detail(_ group: RecipeGroup, request: SpecialRequest) -> String {
        let count = request.targets.count
        let items = count == 1 ? "the file" : "\(count) files"
        switch group {
        case .styles: return "Replaces the style layers and creative style on \(items). Brush masks are left out."
        case .picture: return "Replaces the picture adjustments on \(items)."
        case .auto: return "Sets Normalise Source on \(items). Each item is analysed itself, so results differ by design."
        case .crop: return "Sets the aspect choice on \(items) and re-fits it to each picture."
        case .audio:
            let skipped = request.stills == 0 ? "" : request.stills == count ? " Skipped: every item is a still." :
                " Skipped on \(request.stills) still\(request.stills == 1 ? "" : "s")."
            return "Replaces the audio adjustments on clips." + skipped
        case .text: return "Replaces every text overlay and watermark on \(items)."
        case .match: return "Replaces the Shot Match layer on \(items)."
        case .retouch: return "Replaces the retouch spots and strokes on \(items)."
        case .source: return "Replaces the Input Profile, Base Contrast and Conversion LUT on \(items)."
        }
    }
}

@MainActor
extension Workspace {
    private var clipboard: EditClipboard { .shared }

    /// What the keyboard and Edit menu act on: the selection, or the file on screen when nothing is selected. Batch's
    /// stage is the selection, so there it never falls back. Items no longer in the library are dropped when pasting.
    var editPasteTargets: Set<URL> {
        page == .batch ? batchSelection : selectedTargets
    }

    /// What a tile's context menu acts on: the selection it belongs to, or the clicked item alone.
    func editPasteTargets(clicked url: URL) -> Set<URL> {
        LibrarySelection.targets(clicked: url, selection: batchSelection)
    }

    /// The files a paste onto `targets` changes: a copy never pastes onto its own source.
    func pasteRecipients(_ targets: Set<URL>? = nil) -> Set<URL> {
        let targets = targets ?? editPasteTargets
        return clipboard.sourceURL.map { targets.subtracting([$0]) } ?? targets
    }

    /// "Paste Edits from Lavender onto 3 Files", naming what a paste onto `targets` changes. `onScreen` is the file
    /// the command appears on: the clicked tile, or the one in the preview.
    func pasteEditsTitle(_ verb: String = "Paste Edits", targets: Set<URL>? = nil, onScreen: URL? = nil) -> String {
        let recipients = pasteRecipients(targets)
        let shown = onScreen ?? selection
        return LibrarySelection.pasteTitle(verb, source: canPasteEdits ? clipboard.sourceTitle : nil,
                                           count: recipients.count,
                                           includesCurrent: shown.map(recipients.contains) ?? false)
    }

    /// Why Paste Edits can't run, or nil when it can.
    func pasteEditsUnavailableReason(targets: Set<URL>? = nil) -> String? {
        if clipboard.applying { return "Wait for the current paste to finish." }
        if !clipboard.hasEdits { return "Copy edits from another file first." }
        if (targets ?? editPasteTargets).isEmpty { return "Select the files to paste onto." }
        return pasteRecipients(targets).isEmpty
            ? "These edits came from this file. Select other files to paste onto." : nil
    }

    var canPasteEdits: Bool { !clipboard.applying && clipboard.hasEdits }

    /// Changing the selection does not record history, so the previous edit survives browsing.
    func previousEditedMedia(excluding current: URL?) -> URL? {
        let loaded = Set(media)
        for entry in editHistory.entries.reversed() where entry.isApplied {
            if let url = entry.media.last(where: { $0 != current && loaded.contains($0) }) { return url }
        }
        return nil
    }

    func copyEdits(from source: URL? = nil) {
        guard let source = source ?? selection else { return }
        finishPendingRetouchCommits()
        let decision = resolvedGrade(for: source)
        let video = GradeEngine.isVideo(source)
        let title = mediaTitle(source)
        Task {
            do {
                // Imported styles are fingerprinted from disk, so build the copy away from the main thread.
                let (recipe, omitted) = try await Task.detached(priority: .userInitiated) {
                    try EditClipboard.recipe(copying: decision, isVideo: video)
                }.value
                try clipboard.store(recipe, sourceTitle: title, sourceURL: source)
                if source == tutorials.run?.source { tutorials.perform(.copyEdits) }
                var message = "Copied the edits of \(title)."
                if !omitted.isEmpty { message += " \(EditClipboard.names(omitted)) could not be copied." }
                succeeded(doing: "copy the edits")
                reportWorkflowStatus(message)
            } catch {
                report(error, doing: "copy the edits")
            }
        }
    }

    func pasteEdits(to explicitTargets: Set<URL>? = nil) {
        switch clipboard.load() {
        case .failure(let error):
            report(error, doing: "paste the edits", unaffected: "No file was changed.")
        case .success(let copy):
            let groups = PortableEditRecipe.defaultCopyGroups.intersection(copy.recipe.groups)
            let targets = pasteRecipients(explicitTargets)
            Task { await applyCopiedEdits(copy.recipe, groups: groups, to: targets, label: "Paste Edits") }
        }
    }

    func pasteEditsSpecial(to explicitTargets: Set<URL>? = nil) {
        switch clipboard.load() {
        case .failure(let error):
            report(error, doing: "paste the edits", unaffected: "No file was changed.")
        case .success(let copy):
            let targets = pasteRecipients(explicitTargets)
            guard !targets.isEmpty else {
                reportWorkflowStatus(pasteEditsUnavailableReason(targets: explicitTargets)
                    ?? "Select the files to paste onto.")
                return
            }
            guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
            clipboard.special = .init(recipe: copy.recipe, sourceTitle: copy.sourceTitle, targets: targets,
                                      windowNumber: window.windowNumber, stills: targets.filter { !GradeEngine.isVideo($0) }.count,
                                      selected: PortableEditRecipe.defaultCopyGroups.intersection(copy.recipe.groups))
        }
    }

    func completePasteSpecial(_ request: EditClipboard.SpecialRequest, groups: Set<RecipeGroup>) {
        clipboard.special = nil
        Task {
            await applyCopiedEdits(request.recipe, groups: groups, to: request.targets, label: "Paste Edits Special")
        }
    }

    func applyPreviousEdits(to explicitTargets: Set<URL>? = nil, relativeTo current: URL? = nil) {
        guard let source = previousEditedMedia(excluding: current ?? selection) else {
            reportWorkflowStatus("Edit another file first.")
            return
        }
        applyEdits(from: source, to: (explicitTargets ?? editPasteTargets).subtracting([source]),
                   label: "Same as " + mediaTitle(source))
    }

    /// Puts the usual edit groups of `source` onto `targets` without touching the clipboard.
    func applyEdits(from source: URL, to targets: Set<URL>, label: String) {
        guard !targets.isEmpty else {
            reportWorkflowStatus("Select another file to paste onto.")
            return
        }
        finishPendingRetouchCommits()
        let decision = resolvedGrade(for: source)
        let video = GradeEngine.isVideo(source)
        let title = mediaTitle(source)
        Task {
            do {
                let (recipe, _) = try await Task.detached(priority: .userInitiated) {
                    try EditClipboard.recipe(copying: decision, isVideo: video)
                }.value
                let groups = PortableEditRecipe.defaultCopyGroups.intersection(recipe.groups)
                await applyCopiedEdits(recipe, groups: groups, to: targets, label: label, previous: title)
            } catch {
                report(error, doing: "paste the edits", unaffected: "No file was changed.")
            }
        }
    }

    /// Applies the chosen groups to every eligible target as one undoable, recorded transaction.
    func applyCopiedEdits(_ recipe: PortableEditRecipe, groups requested: Set<RecipeGroup>, to requestedTargets: Set<URL>,
                          label: String, previous: String? = nil) async {
        let groups = requested.intersection(recipe.groups)
        let targets = requestedTargets.intersection(media)
        guard !groups.isEmpty else {
            reportWorkflowStatus("Choose at least one group of edits to paste.")
            return
        }
        guard !targets.isEmpty else {
            reportWorkflowStatus(pasteEditsUnavailableReason(targets: requestedTargets)
                ?? "Select the files to paste onto.")
            return
        }
        guard clipboard.begin() else { return }
        defer { clipboard.end() }
        // A crop being drawn on a target is committed first, so the paste starts from what the user sees.
        if cropEditing, let selection, targets.contains(selection) { finishCrop() }
        do {
            let styles = importedLayerStyles
            let prepared = try await Task.detached(priority: .userInitiated) {
                try recipe.prepared(groups: groups, availableStyles: styles)
            }.value
            let ordered = media.filter(targets.contains)
            let originals = ordered.map { ($0, resolvedGrade(for: $0)) }
            var changes: [EditHistoryChange] = []
            var grades: [URL: Grade] = [:]
            var applied: Set<RecipeGroup> = []
            var stills = 0
            var unchanged = 0
            for (url, original) in originals {
                let video = GradeEngine.isVideo(url)
                if groups.contains(.audio), !video { stills += 1 }
                var next = prepared.applying(to: original, isVideo: video)
                if prepared.runsAutoFrame { next = try await GradeEngine().autoFramed(next, source: url) }
                let change = EditHistoryChange(media: url, before: original, after: next)
                guard change.inferredScope != nil else {
                    unchanged += 1
                    continue
                }
                applied.formUnion(prepared.applicableGroups(isVideo: video))
                changes.append(change)
                grades[url] = next
            }
            let library = Set(media)
            for change in changes {
                guard library.contains(change.media),
                      EditHistoryChange(media: change.media, before: change.before,
                                        after: resolvedGrade(for: change.media)).inferredScope == nil else {
                    throw LuttyError.message("A file changed while the edits were pasting. Try again.")
                }
            }
            let skippedAudio = stills == 0 ? "" : stills == originals.count ? " Audio skipped: stills have none." :
                " Audio skipped on \(stills) still\(stills == 1 ? "" : "s")."
            guard !changes.isEmpty else {
                reportWorkflowStatus((originals.count == 1 ? "This file already has these edits." : "The selected files already have these edits.") + skippedAudio)
                return
            }
            applyGradeChanges(changes, grades: grades, label: label, scope: .batch)
            // Batch's Apply with Copied Edits is the Batch tutorial's Apply step when it reaches the samples.
            if tutorials.includesTutorialSamples(requestedTargets) { tutorials.perform(.apply) }
            // Copy Edits to Other Files pastes onto the step's samples other than the copied source.
            if let source = tutorials.run?.source,
               tutorials.includesTutorialSamples(requestedTargets.union([source])) {
                tutorials.perform(.pasteEdits)
            }
            let count = changes.count
            var message = if let previous {
                "Applied \(EditClipboard.names(applied)) from \(previous) to \(count) file\(count == 1 ? "" : "s")."
            } else {
                "Pasted \(EditClipboard.names(applied)) onto \(count) file\(count == 1 ? "" : "s")."
            }
            message += skippedAudio
            if unchanged > 0 { message += " \(unchanged) already matched." }
            if applied.contains(.auto) { message += " Normalise Source analyses each file itself." }
            succeeded(doing: "paste the edits")
            reportWorkflowStatus(message)
        } catch is CancellationError {
            reportWorkflowStatus("Paste cancelled.")
        } catch {
            report(error, doing: "paste the edits", unaffected: "No file was changed.")
        }
    }
}

/// Copy and paste items for the Edit menu and tile context menus. None carries a key
/// equivalent: the shortcut registry handles the keys, so a menu never fires a second time or takes ⇧⌘V from a
/// focused text field.
struct EditClipboardMenuItems: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var clipboard = EditClipboard.shared
    /// The item to copy from; nil means the current item.
    var source: URL?
    /// The items to paste onto; nil means the current targets.
    var targets: Set<URL>?

    var body: some View {
        let pasteTargets = targets ?? workspace.editPasteTargets
        let copySource = source ?? workspace.selection
        let canPaste = workspace.pasteEditsUnavailableReason(targets: pasteTargets) == nil
        Button("Copy Edits", systemImage: "doc.on.doc") { workspace.copyEdits(from: copySource) }
            .disabled(copySource == nil)
        Button(workspace.pasteEditsTitle(targets: pasteTargets, onScreen: source), systemImage: "doc.on.clipboard") { workspace.pasteEdits(to: pasteTargets) }
            .disabled(!canPaste)
        Button("Paste Edits Special…", systemImage: "list.bullet.clipboard") {
            workspace.pasteEditsSpecial(to: pasteTargets)
        }
            .disabled(!canPaste)
        let previous = workspace.previousEditedMedia(excluding: copySource)
        let previousTitle = previous.map { "Same as " + workspace.mediaTitle($0) } ?? "Same as Previous"
        Button(previousTitle, systemImage: "arrow.uturn.backward") {
            workspace.applyPreviousEdits(to: pasteTargets, relativeTo: copySource)
        }
            .disabled(previous == nil || clipboard.applying || !pasteTargets.contains(where: { $0 != previous }))
        if pasteTargets.count >= 2 {
            Button("Link Look", systemImage: "link") {
                workspace.linkLooks(pasteTargets)
            }
        }
        if pasteTargets.contains(where: { workspace.isLookLinked($0) }) {
            Button("Unlink Look", systemImage: "minus.circle") {
                workspace.unlinkLooks(pasteTargets)
            }
        }
    }
}

/// The Edit menu's copy and paste commands. They paste onto the selection, or onto the file on screen when nothing is
/// selected.
@MainActor
struct EditClipboardCommands: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var finish: FinishScreen

    init(workspace: Workspace) {
        self.workspace = workspace
        finish = workspace.finish
    }

    var body: some View {
        let showsClipboard = workspace.loadedExamples && workspace.page.hasEditTargets && !workspace.collectionsActive
            && !workspace.clipsActive
        if showsClipboard {
            Divider()
            EditClipboardMenuItems(workspace: workspace)
        }
        if showsClipboard || finish.isOpen {
            let canMatchClocks = workspace.canOfferMatchCameraClocks()
            let hasClockCorrections = workspace.hasCameraClockCorrections
            if !showsClipboard && (canMatchClocks || hasClockCorrections) {
                Divider()
            }
            if canMatchClocks {
                Button("Match Camera Clocks", systemImage: "clock") {
                    workspace.matchCameraClocks()
                }
            }
            if hasClockCorrections {
                Button("Reset Camera Clocks", systemImage: "clock.arrow.circlepath") {
                    workspace.resetCameraClocks()
                }
            }
        }
    }
}

extension Page {
    /// Tabs where copy and paste act on media edits. Unify edits a reel and the utility tabs edit no media.
    var hasEditTargets: Bool {
        switch self {
        case .media, .looks, .touchUp, .picture, .video, .videoEffects, .audio, .text, .export, .batch: true
        default: false
        }
    }
}

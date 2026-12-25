import AppKit
import Combine
import CoreImage
import LuttyAppServices
import LuttyCore
import LuttyDesignSystem
import LuttyFoundation
import LuttyProject
import LuttyUnify
import SwiftUI

/// One photo in the grid.
@MainActor
final class FinishTile: ObservableObject {
    @Published fileprivate(set) var image: CGImage?
    @Published fileprivate(set) var problem: FinishProblem?
    /// How long a video plays after its edits. Nil for a photo.
    @Published fileprivate(set) var duration: Double?
}

/// The finishing screen: what is in the set, what is chosen, and the work that draws it.
///
/// The decisions are in `FinishPolicy.swift` and the pictures come from `FinishPictures`. Every change goes into the
/// project as an ordinary edit, so this holds nothing that could be lost.
@MainActor
final class FinishScreen: ObservableObject {
    enum Origin { case camera, project }

    /// What the rows show for the photos a choice applies to. Nil where they differ.
    struct Choices: Equatable {
        var look: FinishLook?
        var auto: Bool?
        var crop: FinishCrop?
    }

    struct Large {
        var photo: URL
        var image: CGImage?
        /// The image is the export's, and not the tile while that is drawn.
        var isExact = false
        /// What it shows the photo as.
        var framing = FinishMake.files
    }

    private(set) static weak var loaded: FinishScreen?
    /// For the views that watch keys by themselves. They stay in place underneath, where nobody sees them.
    static var coversWindow: Bool { loaded?.isOpen == true }

    unowned let workspace: Workspace
    let lookTiles = StyleThumbnailRenderer()

    @Published private(set) var isOpen = false
    /// A photo of the set is open in the editor, and the way back shows there.
    @Published private(set) var isAway = false
    @Published private(set) var photos: [URL] = []
    @Published private(set) var selection = FinishSelection<URL>()
    @Published private(set) var choices = Choices()
    @Published private(set) var looks = FinishLooks()
    @Published private(set) var lookPhoto: StyleThumbnailRenderer.Photo?
    /// Where the files go. More than one makes a set for each.
    @Published private(set) var destinations: Set<FinishDestination> = [.web]
    /// What one press makes. A set of one is always sent as a file.
    @Published var makes = FinishMakes()
    @Published var slideFrame = CarouselFrame.feed4x5
    @Published var reelStyle = UnifyStyle.slideshow
    @Published var reelShape = UnifyCanvas.portrait1080
    @Published private(set) var problems: [URL: FinishProblem] = [:]
    /// The photos with a problem when Check was pressed, and any found since. A solved one stays until the person goes
    /// back, so nothing moves under their hands.
    @Published private(set) var checking: [URL]?
    @Published private(set) var large: Large?
    /// What the large view shows a photo as. Nil until one is chosen.
    @Published private var framing: FinishMake?
    /// The Reel the large view was drawn from, or is being drawn from.
    private var largeReel: UnifyWorkspace.Signature?
    /// What the light is being matched for. Nil: nothing is.
    @Published var lightMatch: LightMatch?
    var lightTask: Task<Void, Never>?
    /// How many photos still wait for their crop.
    @Published private(set) var placing = 0
    /// Return was pressed before the crops were placed, the light was matched or the capture times were read.
    @Published var isExportWaiting = false
    private var waitsForSelected = false
    /// What the last press did, beside the buttons.
    @Published private(set) var note: String?
    /// The window the screen is in, whose keys it takes.
    weak var window: NSWindow?
    /// Photos in one row, for ↑ and ↓.
    var columns = 4

    /// What the last press makes, and what it was made from.
    @Published var sent: Sent?
    /// The reel of this screen, apart from the project's own. Made when a Reel is first switched on.
    var reelIfLoaded: UnifyWorkspace?
    var reelObservers: Set<AnyCancellable> = []
    /// What the Reel was last given.
    var reelKey: ReelKey?

    private var origin = Origin.project
    /// Photos that had their chance to get the last choices. Undoing those is not undone by coming back.
    private var prepared: Set<URL> = []
    private var preparedProject: UUID?
    private var loadWaits = 0
    private var pictures: FinishPictures?
    private var tiles: [URL: FinishTile] = [:]
    private var states: [URL: State] = [:]
    /// Choices that wait until the people in the photo are found.
    private var pending: [URL: FinishEdit] = [:]
    private var pendingLabel = ""
    private var visible: Set<URL> = []
    /// The rows just outside the window, which are made ready.
    private var near: Set<URL> = []
    private var running: [URL: (task: Task<Void, Never>, isHeavy: Bool)] = [:]
    private var largeTask: Task<Void, Never>?
    private var sampleTask: Task<Void, Never>?
    private var sampled: URL?
    private var samples = 0
    private var noteTask: Task<Void, Never>?
    private var isRefreshing = false
    private var observers: Set<AnyCancellable> = []
    /// Files moved with a key that may still be held down. The grid shows them there already.
    private var heldMove: (files: [URL], label: String, coalescingKey: String?)?
    private var holdTask: Task<Void, Never>?
    /// Capture metadata read off the main actor, for the order of files from several cameras.
    private var metadataCache: [URL: MediaMetadata] = [:]
    private var metadataUnreadable: Set<URL> = []
    private var metadataTask: Task<Void, Never>?
    private var metadataReading: Set<URL> = []
    @Published private(set) var isReadingDates = false

    /// What is known about one photo, and what was drawn from it.
    private struct State {
        var grade: Grade
        /// Counts the changes of `grade`.
        var revision = 0
        var subjects: CropSubjects?
        /// Kept only while the photo is near the screen and not developed yet.
        var quick: FinishPictures.Quick?
        var drawn: (revision: Int, isExact: Bool)?
        var checked: Int?
        var light: FinishProblem?
        var failure: FinishProblem?
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        Self.loaded = self
    }

    var defaults: UserDefaults? { workspace.isCaptureSession ? nil : .standard }
    private static let autoKey = "LuttyFinishAuto.v1", cropKey = "LuttyFinishCrop.v1", destinationKey = "LuttyFinishDestinations.v1"

    // MARK: - Opening and leaving

    func open(from origin: Origin) {
        guard !isOpen else { return }
        guard workspace.hasActiveProject else {
            workspace.reportWorkflowStatus("Open or start a project first.")
            return
        }
        // A crop that is not applied yet asks first. Nothing else is ever unsaved.
        workspace.leaveCropOrConfirm { [weak self] in self?.show(from: origin) }
    }

    private func show(from origin: Origin) {
        self.origin = origin
        workspace.cameraDesk.leave()
        workspace.finishPendingRetouchCommits()
        workspace.player.pause()
        if workspace.unifyLoaded { workspace.unify.pausePlayback() }
        RecordWorkspace.loaded?.composite.pause()
        // A field or a control of the project underneath must not go on taking keys.
        window?.makeFirstResponder(nil)
        if preparedProject != workspace.activeProject?.id {
            preparedProject = workspace.activeProject?.id
            prepared = []
            sent = nil
        }
        if isSending { sent?.set = nil } else { sent = nil }
        looks = FinishLooks(workspace, defaults: defaults)
        destinations = Set((defaults?.stringArray(forKey: Self.destinationKey) ?? []).compactMap(FinishDestination.init(rawValue:)))
        if destinations.isEmpty { destinations = [.web] }
        readMakes()
        selection = FinishSelection()
        checking = nil
        large = nil
        note = nil
        isAway = false
        isOpen = true
        // It covers whatever a guide that is still open lists.
        workspace.shortcutGuide.close()
        observe()
        refresh()
    }

    /// Shows the screen again as it was before a photo was opened in the editor.
    func comeBack() {
        guard isAway else { return }
        workspace.leaveCropOrConfirm { [weak self] in
            guard let self else { return }
            workspace.finishPendingRetouchCommits()
            workspace.player.pause()
            if workspace.unifyLoaded { workspace.unify.pausePlayback() }
            window?.makeFirstResponder(nil)
            isAway = false
            isOpen = true
            observe()
            refresh()
        }
    }

    /// Back to the ordinary editor. Every choice is in the project already. Crops still being placed are finished.
    func leave() {
        guard isOpen || isAway else { return }
        isOpen = false
        workspace.shortcutGuide.close(.finish)
        isAway = false
        isExportWaiting = false
        large = nil
        checking = nil
        framing = nil
        rest()
        if pending.isEmpty { forget() }
    }

    /// Another project: nothing here belongs to it.
    func projectChanged() {
        guard preparedProject != workspace.activeProject?.id else { return }
        pending = [:]
        stopLightMatch()
        leave()
        forget()
        preparedProject = nil
        sent = nil
        reelKey = nil
        reelIfLoaded?.resetForProjectSwitch()
    }

    /// A log or HDR clip is drawn differently once its camera tag is known.
    func cameraTagsChanged() {
        sampled = nil
        if isOpen { refreshSoon() }
    }

    private func observe() {
        guard observers.isEmpty else { return }
        workspace.editHistoryChanges.dropFirst().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSoon() }
        }.store(in: &observers)
        workspace.$shotMatchState.map(\.phase).removeDuplicates().dropFirst().sink { [weak self] phase in
            // The edits are saved right after it.
            Task { @MainActor in if phase == .idle { self?.lightMatchEnded() } }
        }.store(in: &observers)
        workspace.pictureFacts.changed.sink { [weak self] in
            MainActor.assumeIsolated { self?.refreshSoon() }
        }.store(in: &observers)
        workspace.$libraryMarksLoaded.dropFirst().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSoon() }
        }.store(in: &observers)
        workspace.$cameraClocksRevision.dropFirst().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSoon() }
        }.store(in: &observers)
        workspace.$profileGridOrderRevision.dropFirst().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSoon() }
        }.store(in: &observers)
        // Going somewhere else from a menu leaves the screen, so nothing changes unseen underneath it.
        workspace.$page.dropFirst().removeDuplicates().sink { [weak self] _ in
            MainActor.assumeIsolated { if self?.isOpen == true { self?.leave() } }
        }.store(in: &observers)
        workspace.cameraDesk.$isOpen.dropFirst().sink { [weak self] isOpen in
            MainActor.assumeIsolated { if isOpen { self?.leave() } }
        }.store(in: &observers)
    }

    /// Stops drawing, and keeps what is known.
    private func rest() {
        saveOrder()
        observers = []
        visible = []
        near = []
        largeTask?.cancel()
        sampleTask?.cancel()
        metadataTask?.cancel()
        metadataTask = nil
        metadataReading = []
        isReadingDates = false
        restReel()
        // Shot Match goes on by itself, and shows in Activity.
        endLightMatch()
        if pending.isEmpty { stopWork() }
    }

    private func stopWork() {
        running.values.forEach { $0.task.cancel() }
        running = [:]
    }

    private func forget() {
        stopWork()
        tiles = [:]
        states = [:]
        problems = [:]
        photos = []
        lookPhoto = nil
        sampled = nil
        pictures = nil
        placing = 0
        metadataCache = [:]
        metadataUnreadable = []
    }

    /// Pick goes back to where the photos were chosen.
    func goToPick() {
        let toCamera = origin == .camera && !workspace.cameraDesk.presences.isEmpty
        leave()
        if toCamera { workspace.cameraDesk.open() } else { workspace.setCullMode(true); workspace.page = .media }
    }

    func goToExport() {
        leave()
        workspace.exportPicks()
    }

    // MARK: - The set

    var isReading: Bool { !workspace.libraryMarksLoaded }
    func metadata(for url: URL) -> MediaMetadata? { metadataCache[url] }
    /// The grid: every photo, or the ones worth a second look.
    var shown: [URL] { checking.map { list in photos.filter(Set(list).contains) } ?? photos }
    var targets: [URL] { selection.targets(in: shown) }
    var sendable: [URL] { photos.filter { problems[$0]?.preventsExport != true } }
    var sendableSelection: [URL] { sendable.filter(selection.selected.contains) }
    /// A set of one is always shown large.
    var isSingle: Bool { photos.count == 1 }
    /// Going through a set in the large view, where Return goes to the next.
    var isBrowsing: Bool { large != nil && !isSingle }
    var noun: FinishNoun { Self.noun(of: photos) }
    static func noun(of files: [URL]) -> FinishNoun {
        let videos = files.count(where: GradeEngine.isVideo)
        return .of(photos: files.count - videos, videos: videos)
    }

    func grade(of photo: URL) -> Grade { states[photo]?.grade ?? workspace.resolvedGrade(for: photo) }

    func tile(_ photo: URL) -> FinishTile {
        if let tile = tiles[photo] { return tile }
        let tile = FinishTile()
        tiles[photo] = tile
        return tile
    }

    private func refreshSoon() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task { [weak self] in
            self?.isRefreshing = false
            // `saveOrder` comes back here once a key held down is let go.
            if self?.isOpen == true, self?.heldMove == nil { self?.refresh() }
        }
    }

    /// Takes over the set and the edits as the project has them now.
    func refresh() {
        guard isOpen || !pending.isEmpty else { return }
        saveOrder()
        let wasSingle = isSingle
        if isOpen, workspace.libraryMarksLoaded {
            // The tiles don't wait for the dates. A file goes last until its date is read, and then takes its place.
            let missingDates = picksNeedingDates(in: workspace.pickedMedia)
            if !missingDates.isEmpty {
                startReadingDates(missingDates)
            } else if isReadingDates {
                isReadingDates = false
            }
        }
        let now = workspace.libraryMarksLoaded ? workspace.finishPicks : []
        if isOpen, now != photos {
            let before = shown
            photos = now
            workspace.inspectCameraTags(now.filter(GradeEngine.isVideo))
            let here = Set(now)
            for gone in states.keys where !here.contains(gone) {
                states[gone] = nil
                tiles[gone] = nil
                problems[gone] = nil
                pending[gone] = nil
                running.removeValue(forKey: gone)?.task.cancel()
            }
            visible.formIntersection(here)
            selection.settle(in: shown, before: before)
            if let large, !here.contains(large.photo) { self.large = selection.current.map { Large(photo: $0) } }
            if checking != nil, shown.isEmpty { checking = nil }
        }
        if isOpen {
            // One alone is always shown large, with nothing to go back to.
            if isSingle, large == nil { large = Large(photo: photos[0], image: tile(photos[0]).image) }
            if wasSingle, !isSingle { large = nil }
        }
        prepareNew()
        updateGrades()
        settlePending()
        updateChoices()
        drawLarge()
        pump()
    }

    /// Picks whose capture dates are still needed to order them chronologically.
    private func picksNeedingDates(in picks: [URL]) -> [URL] {
        let unordered = CameraClocks.unorderedPicks(picks, savedOrder: workspace.finishOrder)
        guard unordered.count > 1 else { return [] }
        return unordered.filter { url in
            workspace.mediaCatalog.confirmedMetadata(for: url) == nil
                && metadataCache[url] == nil
                && !workspace.mediaCatalog.unreadable.contains(url)
                && !metadataUnreadable.contains(url)
        }
    }

    private func startReadingDates(_ missing: [URL]) {
        let wanted = Set(missing)
        if metadataTask != nil, wanted.isSubset(of: metadataReading) { return }
        metadataTask?.cancel()
        metadataReading = wanted
        isReadingDates = true
        let files = missing
        metadataTask = Task { [weak self] in
            let reading = Task.detached(priority: .userInitiated) {
                await CameraClocks.readDates(for: files)
            }
            let found = await withTaskCancellationHandler { await reading.value } onCancel: { reading.cancel() }
            guard !Task.isCancelled, let self else { return }
            for url in files {
                if let meta = found[url], meta.captureDate != nil {
                    metadataCache[url] = meta
                } else {
                    metadataUnreadable.insert(url)
                }
            }
            metadataTask = nil
            metadataReading = []
            isReadingDates = false
            if isOpen { refresh() }
        }
    }

    /// True once the project's saved edits for this file are here. Before that a change would replace them.
    private func isLoaded(_ photo: URL) -> Bool {
        workspace.loadedLibraryFiles.contains(LibraryPathKey.normalizedFilePath(photo.path))
    }

    /// Photos without edits of their own start with the last look, Auto and crop. That is one step to undo.
    private func prepareNew() {
        guard isOpen, workspace.libraryMarksLoaded else { return }
        var new = photos.filter { !prepared.contains($0) }
        guard !new.isEmpty else { return }
        if !new.allSatisfy(isLoaded) {
            // Together, so that it stays one step. A file that never loads must not hold up the others.
            loadWaits += 1
            guard loadWaits > 15 else {
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(200))
                    self?.refreshSoon()
                }
                return
            }
            new = new.filter(isLoaded)
        }
        loadWaits = 0
        prepared.formUnion(new)
        // The Camera page has put its own choices on them.
        guard origin != .camera, workspace.saveEnabled || workspace.isCaptureSession else { return }
        var edit = FinishEdit()
        edit.look = looks.last?.edit
        edit.auto = defaults?.object(forKey: Self.autoKey) as? Bool
        if let crop = defaults?.string(forKey: Self.cropKey).flatMap(FinishCrop.init(rawValue:)), crop != .full { edit.crop = crop }
        guard !edit.isEmpty else { return }
        let plain = new.filter {
            EditHistoryChange(media: $0, before: workspace.folderDefaultGrade(for: $0), after: workspace.resolvedGrade(for: $0)).inferredScope == nil
        }
        if !plain.isEmpty { change(plain, edit, label: FinishWords.label("Last Choices", plain.count, noun: Self.noun(of: plain)), scope: .batch) }
    }

    /// The edits each photo has, with the choice that still waits for its crop.
    private func updateGrades() {
        for photo in states.isEmpty ? photos : photos + states.keys.filter({ pending[$0] != nil && !photos.contains($0) }) {
            var grade = workspace.resolvedGrade(for: photo)
            if let edit = pending[photo] { grade = edit.applied(to: grade, subjects: states[photo]?.subjects) }
            grade.autoAdjustment = nil
            guard let old = states[photo]?.grade else {
                states[photo] = State(grade: grade)
                continue
            }
            var oldVisual = old, newVisual = grade
            oldVisual.lookLink = nil
            newVisual.lookLink = nil
            guard EditHistoryChange(media: photo, before: oldVisual, after: newVisual).inferredScope != nil else {
                // Link membership alone neither changes the pixels nor marks a finished export out of date.
                states[photo]?.grade.lookLink = grade.lookLink
                continue
            }
            states[photo]?.grade = grade
            states[photo]?.revision += 1
            // Another length, and another picture in the middle of it.
            if old.timeline != grade.timeline, GradeEngine.isVideo(photo) { states[photo]?.subjects = nil }
            if states[photo]?.subjects?.geometry != grade.geometry.normalized { states[photo]?.subjects = nil }
            updateProblem(photo)
        }
        placing = pending.count
    }

    private func updateChoices() {
        let grades = targets.compactMap { photo in states[photo].map { (photo, $0.grade) } }
        let new = Choices(
            look: FinishWords.common(grades.lazy.map { [workspace] in $0.1.finishLook(token: { workspace.styleToken($0) }) }),
            auto: FinishWords.common(grades.lazy.map { $0.1.autoMode.resolved(for: $0.0, input: $0.1.input) != .off }),
            crop: FinishWords.common(grades.lazy.map(\.1.finishCrop)) ?? nil
        )
        if new != choices { choices = new }
        sampleLooks()
    }

    // MARK: - Choices

    func choose(_ look: DeskLook) {
        FinishLooks.remember(look, in: defaults)
        apply(FinishEdit(look: look.edit), what: look.title, scope: .styles)
    }

    func toggleAuto() {
        let isOn = choices.auto != true
        defaults?.set(isOn, forKey: Self.autoKey)
        apply(FinishEdit(auto: isOn), what: isOn ? "Auto" : "Auto Off", scope: .styles)
    }

    func choose(_ crop: FinishCrop) {
        defaults?.set(crop.rawValue, forKey: Self.cropKey)
        apply(FinishEdit(crop: crop), what: crop == .full ? "Full Picture" : "\(crop.title) Crop", scope: .picture)
    }

    private func apply(_ edit: FinishEdit, what: String, scope: EditScope) {
        let photos = targets.filter { isLoaded($0) && problems[$0]?.preventsExport != true }
        guard !photos.isEmpty else { return }
        change(photos, edit, label: FinishWords.label(what, photos.count, noun: Self.noun(of: photos)), scope: scope, what: what)
        updateGrades()
        settlePending()
        updateChoices()
        drawLarge()
        pump()
    }

    /// Changes `photos` in one step: now, or when the people in all of them are found.
    private func change(_ photos: [URL], _ edit: FinishEdit, label: String, scope: EditScope, what: String? = nil) {
        for photo in photos { ensureState(photo) }
        let mustWait = edit.needsSubjects && photos.contains { states[$0]?.subjects == nil && states[$0]?.failure == nil }
        if mustWait {
            pendingLabel = pending.isEmpty ? label : FinishWords.label("Crops", Set(pending.keys).union(photos).count, noun: noun)
            for photo in photos { pending[photo] = (pending[photo] ?? FinishEdit()).merging(edit) }
            return
        }
        commit(Dictionary(uniqueKeysWithValues: photos.map { ($0, edit) }), label: label, scope: scope, what: what)
        // What was chosen now wins over what still waits.
        for photo in photos {
            guard var waiting = pending[photo] else { continue }
            if edit.look != nil { waiting.look = nil }
            if edit.auto != nil { waiting.auto = nil }
            if edit.crop != nil { waiting.crop = nil }
            pending[photo] = waiting.isEmpty ? nil : waiting
        }
    }

    private func ensureState(_ photo: URL) {
        if states[photo] == nil { states[photo] = State(grade: workspace.resolvedGrade(for: photo)) }
    }

    private func commit(_ edits: [URL: FinishEdit], label: String, scope: EditScope, what: String? = nil) {
        var changes: [EditHistoryChange] = [], grades: [URL: Grade] = [:]
        let here = Set(workspace.media)
        for photo in edits.keys.sorted(by: { $0.path < $1.path }) where here.contains(photo) && isLoaded(photo) {
            guard let edit = edits[photo] else { continue }
            let before = workspace.resolvedGrade(for: photo)
            let after = edit.applied(to: before, subjects: states[photo]?.subjects)
            let entry = EditHistoryChange(media: photo, before: before, after: after)
            guard entry.inferredScope != nil else { continue }
            changes.append(entry)
            grades[photo] = after
        }
        guard !changes.isEmpty else { return }
        let requested = Set(edits.keys)
        let added = LinkedLooks.propagating(&changes) { id in
            workspace.linkedLookMembers(for: id)
        }
        for change in changes {
            grades[change.media] = change.after
        }
        let extraLinked = added.filter { !requested.contains($0.media) }
        let effectiveLabel: String = if !extraLinked.isEmpty, let what {
            FinishWords.label(what, changes.count, noun: Self.noun(of: changes.map(\.media)))
        } else {
            label
        }
        workspace.applyGradeChanges(
            changes,
            grades: grades,
            label: effectiveLabel,
            scope: scope,
            propagateLinkedLooks: false
        )
        if !extraLinked.isEmpty {
            say("Changed on \(changes.count), because their looks are linked.")
        }
    }

    /// Saves the crops once every photo that waits has its people found, as one step.
    private func settlePending() {
        guard pending.keys.allSatisfy({ states[$0]?.subjects != nil || states[$0]?.failure != nil }) else { return }
        defer { resumeExport() }
        guard !pending.isEmpty else { return }
        let edits = pending.filter { states[$0.key]?.failure == nil }
        pending = [:]
        commit(edits, label: pendingLabel, scope: edits.values.allSatisfy { $0.look == nil && $0.auto == nil } ? .picture : .batch)
        updateGrades()
        if !isOpen, !isAway { forget() }
    }

    /// Exports now when Return was pressed too early. It goes on waiting when something is still being worked out.
    func resumeExport() {
        guard isExportWaiting else { return }
        isExportWaiting = false
        export(selectedOnly: waitsForSelected)
    }

    func undo(_ direction: EditDirection) {
        if direction == .undo, !pending.isEmpty {
            pending = [:]
            isExportWaiting = false
            say("Undid \(pendingLabel)")
            return refresh()
        }
        guard workspace.editHistory.availability(direction).canApply else { return }
        workspace.performHistory(direction, document: .edits)
        if let notice = workspace.lastCommandNotice { say(notice, aloud: false) }
    }

    /// Clears the stars, so the photos leave the set.
    func remove(_ photo: URL? = nil) {
        let gone = photo.map { selection.selected.contains($0) ? selection.selected : [$0] }
            ?? (large.map { [$0.photo] } ?? selection.selected)
        guard !gone.isEmpty, workspace.markMedia(.unmarked, urls: gone) else { return }
        say(gone.count == 1 ? "Left out. ⌘Z brings it back." : "Left out \(gone.count). ⌘Z brings them back.")
        refresh()
    }

    /// What a tile's Link Look / Unlink Look menu items act on: the selection when `photo` is in it, else `photo`.
    func linkTargets(for photo: URL) -> Set<URL> {
        selection.selected.contains(photo) ? selection.selected : [photo]
    }

    func linkLooks(_ targets: Set<URL>, clicked photo: URL) {
        let lead = selection.lead.flatMap { targets.contains($0) ? $0 : nil } ?? photo
        workspace.linkLooks(targets, lead: lead) { [weak self] count in
            guard let self, count > 0 else { return }
            self.refresh()
            self.say("Linked look on \(count). ⌘Z undoes it.")
        }
    }

    func unlinkLooks(_ targets: Set<URL>) {
        workspace.unlinkLooks(targets) { [weak self] count in
            guard let self, count > 0 else { return }
            self.refresh()
            self.say(count == 1 ? "Unlinked look. ⌘Z undoes it." : "Unlinked look on \(count). ⌘Z undoes it.")
        }
    }

    func clockMatchReference(clicked photo: URL) -> URL {
        let targets = linkTargets(for: photo)
        return selection.current.flatMap { targets.contains($0) ? $0 : nil }
            ?? selection.lead.flatMap { targets.contains($0) ? $0 : nil }
            ?? photo
    }

    func matchCameraClocks(clicked photo: URL) {
        workspace.matchCameraClocks(targets: linkTargets(for: photo), preferredReference: clockMatchReference(clicked: photo))
    }

    func resetCameraClocks() {
        workspace.resetCameraClocks()
    }

    // MARK: - Selecting

    func click(_ photo: URL, modifiers: NSEvent.ModifierFlags = []) {
        if modifiers.contains(.shift) {
            selection.extend(to: photo, in: shown)
        } else if modifiers.contains(.command) {
            selection.toggle(photo)
        } else {
            selection.select(photo)
        }
        updateChoices()
    }

    func selectAll() {
        guard large == nil else { return }
        selection.selectAll(shown)
        updateChoices()
    }

    func clearSelection() {
        selection.clear()
        updateChoices()
    }

    private func move(_ direction: FinishCommand.Direction, extending: Bool) {
        guard !isSingle else { return }
        let step = switch direction {
        case .left: -1
        case .right: 1
        case .up: large == nil ? -columns : -1
        case .down: large == nil ? columns : 1
        }
        if let large { selection.select(large.photo) }
        selection.move(step, extending: extending && large == nil, in: shown)
        if large != nil, let current = selection.current { show(current) }
        updateChoices()
    }

    // MARK: - The order

    /// Not while only some are shown, where a move would jump past ones that nobody sees, and not while the capture
    /// times are read, because a move saves the order of all of them.
    var canReorder: Bool { large == nil && checking == nil && photos.count > 1 && !isReading && !isReadingDates }

    /// Moves what is selected, or `photo` when that isn't part of it. Without `photo` it is a key, which can be held down.
    func reorder(_ step: FinishReorder, _ photo: URL? = nil) {
        let isStep = step != .first
        reorder(photo, label: isStep ? "Move" : "Move to Front", coalescingKey: isStep ? "finish.reorder" : nil,
                isHeld: isStep && photo == nil) {
            step.applied(to: $0, moving: $1)
        }
    }

    /// Dragged onto `target`.
    func drop(_ photo: URL, on target: URL) {
        reorder(photo, label: "Move") { FinishReorder.dropping($1, on: target, in: $0) }
    }

    private func reorder(_ photo: URL?, label: String, coalescingKey: String? = nil, isHeld: Bool = false,
                         _ order: ([URL], Set<URL>) -> [URL]) {
        guard canReorder else { return }
        if let photo, !selection.selected.contains(photo) {
            selection.select(photo)
            updateChoices()
        }
        let moved = photos.filter(selection.selected.contains), new = order(photos, Set(moved))
        guard new != photos, let first = moved.first, let place = new.firstIndex(of: first) else { return }
        if !isHeld || heldMove?.files != moved { saveOrder() }
        photos = new
        heldMove = (moved, label, coalescingKey)
        if isHeld { saveOrderSoon() } else { saveOrder() }
        say(moved.count == 1 ? "Moved to \(place + 1) of \(new.count)"
            : "Moved \(moved.count) to \(place + 1)–\(place + moved.count) of \(new.count)")
    }

    /// Usually `saveOrder` comes first, when the key is let go. This is for a release that Lutty never sees, so it waits
    /// longer than the key takes to start repeating.
    private func saveOrderSoon() {
        holdTask?.cancel()
        holdTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(min(3, NSEvent.keyRepeatDelay) + 0.2))
            if !Task.isCancelled { self?.saveOrder() }
        }
    }

    /// Saves files moved with a key as one step to undo, and brings everything else up to date with their new order.
    func saveOrder() {
        guard let move = heldMove else { return }
        heldMove = nil
        holdTask?.cancel()
        // Never into another project.
        guard preparedProject == workspace.activeProject?.id else { return }
        workspace.reorderFinish(photos, moved: move.files, label: move.label, coalescingKey: move.coalescingKey)
        refreshSoon()
    }

    func toggleChecking() {
        if checking == nil {
            let list = photos.filter { problems[$0] != nil }
            guard !list.isEmpty else { return }
            checking = list
        } else {
            checking = nil
        }
        selection.clear()
        updateChoices()
        pump()
    }

    // MARK: - The large view

    func toggleLarge(_ photo: URL? = nil) {
        guard !isSingle else { return }
        if large != nil, photo == nil {
            large = nil
            largeTask?.cancel()
            return
        }
        guard let photo = photo ?? selection.current ?? shown.first else { return }
        selection.select(photo)
        show(photo)
        updateChoices()
    }

    private func show(_ photo: URL) {
        guard large?.photo != photo else { return }
        large = Large(photo: photo, image: tile(photo).image)
        drawLarge()
    }

    /// What `photo` is sent as, one after the other in the large view. After the last slide it is not one.
    func framings(of photo: URL) -> [FinishMake] {
        made.filter { $0 != .carousel || (sendable.firstIndex(of: photo) ?? .max) < CarouselBatchPlan.maximumSlideCount }
    }

    var largeFraming: FinishMake {
        guard let photo = large?.photo else { return .files }
        let all = framings(of: photo)
        return framing.flatMap { all.contains($0) ? $0 : nil } ?? all.first ?? .files
    }

    func show(as make: FinishMake) {
        framing = make
        drawLarge()
        luttyAnnounce("Shown as \(make.framingTitle)")
    }

    /// The Reel has been planned again, or for the first time.
    func largeReelChanged() {
        guard large != nil, largeFraming == .reel, let reel = reelIfLoaded, reel.canRender, let signature = reel.prepared?.signature,
              signature != largeReel else { return }
        drawLarge()
    }

    /// The shot shown large can't be in the Reel.
    var isLargeUnreadable: Bool { isReelUnreadable || large.flatMap { reelIfLoaded?.issues[$0.photo.mediaFile] } != nil }

    private func drawLarge() {
        largeTask?.cancel()
        largeReel = nil
        guard isOpen, let photo = large?.photo, let state = states[photo], state.failure == nil, let pictures = pictures() else { return }
        let framing = largeFraming, slideFrame = slideFrame
        // It doesn't wait for the grid.
        if framing == .reel { followReel() }
        let reel = reelIfLoaded
        if framing == .reel {
            // The picture stays until the shots are measured. Then `largeReelChanged` comes back here.
            guard let reel, reel.canRender else { large?.isExact = false; return }
            largeReel = reel.prepared?.signature
        }
        let list = shown, place = list.firstIndex(of: photo)
        let next = place.flatMap { list.indices.contains($0 + 1) ? list[$0 + 1] : nil }.flatMap { url in states[url].map { (url, $0.grade) } }
        largeTask = Task { [weak self] in
            let image: CGImage?
            if framing == .reel {
                image = await reel?.picture(of: photo.mediaFile)
            } else {
                let drawing = Task.detached(priority: .userInitiated) { [grade = state.grade] in
                    framing == .carousel ? try? await pictures.drawSlide(photo, with: grade, frame: slideFrame)
                        : try? await pictures.drawLarge(photo, with: grade)
                }
                image = await withTaskCancellationHandler { await drawing.value } onCancel: { drawing.cancel() }
            }
            guard !Task.isCancelled, let self, large?.photo == photo else { return }
            if let image { large = Large(photo: photo, image: image, isExact: true, framing: framing) } else { largeReel = nil }
            // The person goes on in a moment.
            if let next {
                let preparing = Task.detached(priority: .utility) { _ = try? await pictures.prepareLarge(next.0, with: next.1) }
                await withTaskCancellationHandler { await preparing.value } onCancel: { preparing.cancel() }
            }
        }
    }

    func openInEditor(_ photo: URL? = nil) {
        guard let photo = photo ?? large?.photo ?? selection.current ?? shown.first else { return }
        selection.select(photo)
        goAway()
        workspace.page = .looks
        workspace.select(photo)
    }

    /// Leaves for another tab with a way back.
    func goAway() {
        isOpen = false
        isExportWaiting = false
        workspace.shortcutGuide.close(.finish)
        isAway = true
        rest()
    }

    // MARK: - Drawing

    func appeared(_ photo: URL) {
        visible.insert(photo)
        pumpSoon()
    }

    func disappeared(_ photo: URL) {
        visible.remove(photo)
        pumpSoon()
    }

    private var isPumping = false
    /// Scrolling reports many tiles at once.
    private func pumpSoon() {
        guard !isPumping else { return }
        isPumping = true
        Task { [weak self] in
            self?.isPumping = false
            self?.pump()
        }
    }

    private func pictures(making: Bool = true) -> FinishPictures? {
        if pictures == nil, making { pictures = FinishPictures() }
        return pictures
    }

    /// Developing three at once is 2.4 times as fast as one, measured on an 8-core M3. New looks always have two slots left.
    private static let slots = 5, heavySlots = 3

    /// Starts as much work as there is room for, what is on screen first.
    private func pump() {
        guard isOpen || !pending.isEmpty, let pictures = pictures() else { return }
        let list = shown
        near = isOpen ? FinishQueue.near(visible, in: list) : []
        letGo(of: list)
        while running.count < Self.slots {
            let heavy = running.values.count(where: \.isHeavy) < Self.heavySlots
            let needs = (isOpen ? photos : Array(pending.keys)).compactMap { need(of: $0, pictures) }
            guard let next = FinishQueue.next(needs, visible: visible, near: near, heavy: heavy) else {
                // Measuring the shots of a Reel can wait until everything on screen is drawn.
                if running.isEmpty { followReel() }
                return
            }
            start(next.work, next.id, pictures)
        }
    }

    /// Pictures far from the screen are drawn again when they come back, so a large set stays within its memory.
    private func letGo(of list: [URL]) {
        guard list.count > 150, !visible.isEmpty else { return }
        for photo in list where !visible.contains(photo) && !near.contains(photo) && tiles[photo]?.image != nil {
            tiles[photo]?.image = nil
            states[photo]?.drawn = nil
            states[photo]?.quick = nil
        }
    }

    private func isNearScreen(_ photo: URL) -> Bool { visible.contains(photo) || near.contains(photo) || isSingle && large?.photo == photo }

    private func need(of photo: URL, _ pictures: FinishPictures) -> FinishQueue.Need<URL>? {
        guard running[photo] == nil, let state = states[photo], state.failure == nil else { return nil }
        let isShown = isNearScreen(photo)
        let work: FinishWork
        if state.subjects == nil {
            work = .quick
        } else if isShown, state.drawn?.revision != state.revision || state.drawn?.isExact == false {
            if pictures.isReady(photo, with: state.grade) {
                work = .redraw
            } else if let quick = state.quick {
                // The camera's picture shows first, unless it would change colour when the exact one comes.
                work = state.drawn?.revision != state.revision && pictures.canDraw(quick, with: state.grade) ? .redraw : .exact
            } else {
                work = state.drawn == nil ? .quick : .exact
            }
        } else if isOpen, state.checked != state.revision, !isSending {
            work = .check
        } else {
            return nil
        }
        guard isOpen || work == .quick else { return nil }
        return .init(photo, work, isAwaited: pending[photo] != nil, isBlank: state.drawn == nil)
    }

    private enum Outcome: Sendable {
        case quick(FinishPictures.Quick)
        case drawn(CGImage, isExact: Bool)
        case checked(FinishProblem?)
        case failed(FinishProblem)
        case stopped
    }

    private func start(_ work: FinishWork, _ photo: URL, _ pictures: FinishPictures) {
        guard let state = states[photo] else { return }
        let grade = state.grade, revision = state.revision, quick = state.quick
        let priority: TaskPriority = visible.contains(photo) || pending[photo] != nil ? .userInitiated : .utility
        let task = Task { [weak self] in
            let job = Task.detached(priority: priority) { await Self.run(work, photo, grade, quick, pictures) }
            let outcome = await withTaskCancellationHandler { await job.value } onCancel: { job.cancel() }
            guard let self, !Task.isCancelled else { return }
            running[photo] = nil
            finish(outcome, photo, revision)
            pump()
        }
        running[photo] = (task, work.isHeavy)
    }

    private nonisolated static func run(_ work: FinishWork, _ photo: URL, _ grade: Grade, _ quick: FinishPictures.Quick?,
                                        _ pictures: FinishPictures) async -> Outcome {
        do {
            switch work {
            case .quick: return .quick(try await pictures.quick(photo, grade: grade))
            case .redraw:
                if let quick, !pictures.isReady(photo, with: grade), let first = try pictures.draw(quick, with: grade) {
                    return .drawn(first, isExact: false)
                }
                return .drawn(try await pictures.draw(photo, with: grade), isExact: true)
            case .exact: return .drawn(try await pictures.draw(photo, with: grade), isExact: true)
            case .check: return .checked(try await pictures.light(photo, with: grade).problem)
            }
        } catch {
            if error is CancellationError || Task.isCancelled { return .stopped }
            return .failed(FileManager.default.fileExists(atPath: photo.mediaFile.path) ? .unreadable : .missing)
        }
    }

    private func finish(_ outcome: Outcome, _ photo: URL, _ revision: Int) {
        guard var state = states[photo] else { return }
        switch outcome {
        case .quick(let quick):
            // The photo may have been turned meanwhile. Then it is looked at again.
            guard quick.subjects.geometry == state.grade.geometry.normalized,
                  state.revision == revision || !GradeEngine.isVideo(photo) else { return }
            state.subjects = quick.subjects
            if tile(photo).duration != quick.duration { tile(photo).duration = quick.duration }
            // Only for what is drawn soon. The rest of a large set would fill the memory.
            if isNearScreen(photo) { state.quick = quick }
            states[photo] = state
            if pending[photo] != nil {
                updateGrades()
                settlePending()
                updateChoices()
            }
        case .drawn(let image, let isExact):
            // Something else was chosen meanwhile, so a newer picture is on its way.
            guard state.revision == revision else { return }
            state.drawn = (revision, isExact)
            if isExact { state.quick = nil }
            states[photo] = state
            tile(photo).image = image
            if large?.photo == photo, large?.isExact == false { large?.image = image }
        case .checked(let problem):
            guard state.revision == revision else { return }
            state.checked = revision
            state.light = problem
            states[photo] = state
        case .failed(let problem):
            state.failure = problem
            states[photo] = state
            settlePending()
        case .stopped: return
        }
        updateProblem(photo)
    }

    private func updateProblem(_ photo: URL) {
        guard let state = states[photo] else { return }
        let problem = state.failure ?? (state.subjects.map(state.grade.cropCutsFace) == true ? .cutFace : state.light)
        guard problems[photo] != problem else { return }
        problems[photo] = problem
        tile(photo).problem = problem
        if problem != nil, let list = checking, !list.contains(photo) { checking = list + [photo] }
    }

    /// The looks are shown on the first photo they would go on.
    private func sampleLooks() {
        guard isOpen, let photo = targets.first(where: { problems[$0]?.preventsExport != true }), photo != sampled,
              let pictures = pictures() else { return }
        sampled = photo
        sampleTask?.cancel()
        let grade = states[photo]?.grade ?? workspace.resolvedGrade(for: photo)
        sampleTask = Task { [weak self] in
            // Holding an arrow key passes many photos.
            if self?.lookPhoto != nil { try? await Task.sleep(for: .milliseconds(250)) }
            guard !Task.isCancelled else { return }
            let image = await Task.detached(priority: .utility) { try? await pictures.sample(photo, with: grade) }.value
            guard let self, !Task.isCancelled, let image else { return }
            samples += 1
            lookPhoto = .init(revision: samples, image: image)
        }
    }

    // MARK: - Sending

    func choose(_ destination: FinishDestination) { choose([destination]) }

    /// Another place for the same files, or one fewer. The last one stays.
    func toggleAlso(_ destination: FinishDestination) {
        let chosen = destinations.symmetricDifference([destination])
        if !chosen.isEmpty { choose(chosen) }
    }

    private func choose(_ chosen: Set<FinishDestination>) {
        destinations = chosen
        defaults?.set(chosen.map(\.rawValue).sorted(), forKey: Self.destinationKey)
    }

    /// `list` with the edits as they are now.
    func items(_ list: [URL]) -> [SentSet.Item] { list.map { .init(photo: $0, revision: states[$0]?.revision ?? 0) } }

    var currentSet: SentSet {
        SentSet(destinations: destinations, folder: photos.first.map(workspace.finishFolder),
                photos: items(photos),
                makes: made, slideFrame: slideFrame, reelStyle: reelStyle, reelShape: reelShape)
    }

    /// Everything is sent as it is now, so one more Return shows the files instead of making them again.
    var isDone: Bool { !isSending && outcome?.kind == .done && sent?.set == currentSet }

    /// Sends the whole set, or only what is selected.
    func export(selectedOnly: Bool = false) {
        guard !isSending else { return }
        // The capture times decide the order of the slides and the shots.
        guard pending.isEmpty, lightMatch == nil, !isReadingDates else {
            isExportWaiting = true
            waitsForSelected = selectedOnly
            return
        }
        let list = selectedOnly ? sendableSelection : sendable
        guard !list.isEmpty else { return }
        note = nil
        let pictures = pictures
        send(list, set: selectedOnly ? nil : currentSet) { pictures?.autoAdjustment(for: $0, with: $1) }
    }

    // MARK: - Words

    func say(_ text: String, aloud: Bool = true) {
        note = text
        if aloud { luttyAnnounce(text) }
        noteTask?.cancel()
        noteTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { self?.note = nil }
        }
    }

    // MARK: - Keys

    /// Returns true when the screen took the key. Keys it has no use for are kept from the project underneath, except
    /// the ones that belong to macOS.
    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        if NSApp.isFullKeyboardAccessEnabled {
            let isTab = event.keyCode == 48 && flags.isDisjoint(with: [.command, .option, .control])
            if isTab || ShortcutRouter.focusOwns(event) { return false }
        }
        let key = FinishKey(code: event.keyCode, character: event.charactersIgnoringModifiers?.lowercased() ?? "",
                            command: flags.contains(.command), shift: flags.contains(.shift),
                            option: flags.contains(.option), control: flags.contains(.control))
        if let action = key.action {
            // First, so nothing that opens finds the guide in front of it.
            if workspace.shortcutGuide.isOpen, canRun(action) { workspace.shortcutGuide.ran() }
            perform(action, isRepeat: event.isARepeat)
            return true
        }
        if workspace.isGuideKey(event) {
            workspace.toggleShortcutGuide()
            return true
        }
        return !key.isForSystem
    }

    func perform(_ action: FinishCommand, isRepeat: Bool = false) {
        // Whatever else is pressed comes after the move.
        if action != .reorder(.earlier), action != .reorder(.later) { saveOrder() }
        switch action {
        case .make, .exportSelected, .openReel, .reorder, .matchLight: guard canRun(action) else { return }
        default: break
        }
        switch action {
        case .move(let direction, let extending): move(direction, extending: extending)
        case .reorder(let step) where step != .first: reorder(step)
        // Holding any other key down must not repeat it.
        case _ where isRepeat: break
        case .reorder(let step): reorder(step)
        case .main: mainAction()
        case .large: if !photos.isEmpty { toggleLarge() }
        case .openInEditor: openInEditor()
        case .remove: remove()
        case .auto: toggleAuto()
        case .matchLight: matchLight()
        case .make(let make): if large != nil { show(as: make) } else { toggle(make) }
        case .exportSelected: export(selectedOnly: true)
        case .openReel: openReelInCompose()
        case .selectAll: selectAll()
        case .undo: undo(.undo)
        case .redo: undo(.redo)
        case .back:
            switch backStep {
            case .large: toggleLarge()
            case .selection: clearSelection()
            case .checking: toggleChecking()
            case .screen: leave()
            }
        case .leave: leave()
        case .fullScreen: window?.toggleFullScreen(nil)
        }
    }

    /// Whether a key would do something now. The guide leaves out the ones that would not.
    func canRun(_ action: FinishCommand) -> Bool {
        switch action {
        case .back, .leave, .fullScreen: true
        case .main: solidButton != nil
        case .move, .large: !shown.isEmpty && !isSingle
        case .openInEditor: !shown.isEmpty
        case .reorder: canReorder && !selection.selected.isEmpty
        case .remove: large != nil || !selection.selected.isEmpty
        case .auto: !targets.isEmpty
        case .matchLight: lightReference != nil && lightMatch == nil
        case .make(let make):
            if let large { framings(of: large.photo).contains(make) && make != largeFraming }
            else { showsMakes && !isSending && sendable.count >= make.minimum }
        case .exportSelected: large == nil && !isSending && !sendableSelection.isEmpty
        case .openReel: large == nil && !isSending && showsMakes && made.contains(.reel)
        case .selectAll: large == nil && !shown.isEmpty
        case .undo: !pending.isEmpty || workspace.editHistory.availability(.undo).canApply
        case .redo: workspace.editHistory.availability(.redo).canApply
        }
    }

    /// What Escape steps out of now.
    enum BackStep { case large, selection, checking, screen }

    var backStep: BackStep {
        if isBrowsing { return .large }
        if !selection.selected.isEmpty { return .selection }
        return checking != nil ? .checking : .screen
    }

    /// The one solid button on the screen, which Return presses.
    enum SolidButton { case openCull, next, done, copy, showInFinder, export }

    /// Nil: there is none, or it can't be pressed now.
    var solidButton: SolidButton? {
        if photos.isEmpty { return isReading ? nil : .openCull }
        if isBrowsing, let large { return large.photo == shown.last ? .done : .next }
        if isDone { return isCopyMainWhenDone ? .copy : .showInFinder }
        return isSending || sendable.isEmpty ? nil : .export
    }

    func mainAction() {
        switch solidButton {
        case .openCull: goToPick()
        case .next: move(.right, extending: false)
        case .done: toggleLarge()
        case .copy: copyFinished()
        case .showInFinder: showInFinder()
        case .export: export()
        case nil: break
        }
    }
}

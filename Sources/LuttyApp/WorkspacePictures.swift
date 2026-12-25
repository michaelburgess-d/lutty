import Combine
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyProject

/// Camera stars, and the RAW and JPEG files that are one picture (plan 188).
///
/// `media` lists every file of the project. `pictures` lists one file for each picture, and is what the lists, counts,
/// selection, Batch and Export use.
@MainActor
final class PictureFacts {
    fileprivate struct Lists {
        let media: Int
        let revision: Int
        let pairs: PicturePairs
        let pictures: [URL]
        let stars: [URL: Int]
    }

    fileprivate var lists: Lists?
    fileprivate var revision = 0
    fileprivate var reading: Task<Void, Never>?
    fileprivate var isScheduled = false
    /// Files that could not be read. They are not tried again until the app opens them again.
    fileprivate var unreadable: Set<URL> = []
    /// Marks the person made while photos were being read. They win over the camera's stars.
    fileprivate var markedMeanwhile: Set<URL> = []
    fileprivate(set) var isMarkingFromCamera = false
    /// Sent when `Workspace.pictures` or the camera stars may have changed.
    let changed = PassthroughSubject<Void, Never>()

    deinit { reading?.cancel() }
}

@MainActor
extension Workspace {
    private var pictureLists: PictureFacts.Lists {
        if let lists = pictureFacts.lists, lists.media == mediaRevision, lists.revision == pictureFacts.revision { return lists }
        let pairs = PicturePairs(media, facts: cameraFacts, isEdited: { self.hasSavedEdits(on: $0, includingMark: false) })
        let pictures = pairs.pictures(media)
        var stars: [URL: Int] = [:]
        if !librarySlice.cameraFacts.isEmpty {
            for url in pictures {
                let count = pairs.stars(of: url, facts: cameraFacts)
                if count > 0 { stars[url] = count }
            }
        }
        let lists = PictureFacts.Lists(media: mediaRevision, revision: pictureFacts.revision, pairs: pairs, pictures: pictures,
                                       stars: stars)
        pictureFacts.lists = lists
        return lists
    }

    /// The files of `media` with one for each picture: the RAW when the camera wrote a JPEG with it.
    var pictures: [URL] { pictureLists.pictures }

    var picturePairs: PicturePairs { pictureLists.pairs }

    /// Stars given on the camera, 0 to 5.
    func cameraStars(of url: URL) -> Int { pictureLists.stars[url] ?? 0 }

    /// Whether the camera rated any picture here, so sorting and filtering by stars has something to work with.
    var hasCameraStars: Bool { !pictureLists.stars.isEmpty }

    /// The stars to show: five for a pick, otherwise the camera's.
    func stars(of url: URL) -> Int { workflow.mark(for: url).stars(camera: cameraStars(of: url)) }

    func cameraFacts(_ url: URL) -> CameraFacts? {
        librarySlice.cameraFacts[LibraryPathKey.normalizedFilePath(url.path)]
    }

    /// Call when files, their camera facts or a JPEG's edits changed.
    func picturesChanged() {
        pictureFacts.revision &+= 1
        pictureListChanged()
        pictureFacts.changed.send()
        objectWillChange.send()
        readNewCameraFacts()
    }

    /// Reads the photos that are new to the project once the change being made now is complete.
    func readNewCameraFacts() {
        guard !pictureFacts.isScheduled else { return }
        pictureFacts.isScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            pictureFacts.isScheduled = false
            showOneFileForEachPicture()
            startReadingCameraFacts()
        }
    }

    /// A JPEG on screen or in the selection hands over to its RAW when that joins it.
    private func showOneFileForEachPicture() {
        let pairs = picturePairs
        guard !pairs.isEmpty else { return }
        if batchSelection.contains(where: pairs.isHidden) { batchSelection = Set(batchSelection.map(pairs.shown)) }
        if let selection, pairs.isHidden(selection) { select(pairs.shown(selection)) }
    }

    private func startReadingCameraFacts() {
        guard pictureFacts.reading == nil else { return }
        pictureFacts.markedMeanwhile = []
        pictureFacts.reading = Task { [weak self] in
            while let store = self?.activeLibraryStore, let files = self?.filesWithoutCameraFacts(), !files.isEmpty {
                let facts = await Task.detached(priority: .userInitiated) { CameraFactsReader.read(files) }.value
                guard !Task.isCancelled else { return }
                self?.takeCameraFacts(facts, of: files, from: store)
            }
            self?.pictureFacts.reading = nil
        }
    }

    /// The next photos to read. Saved marks must be here first, or a mark the person cleared could come back.
    private func filesWithoutCameraFacts() -> [URL] {
        guard libraryMarksLoaded, saveEnabled || isCaptureSession || activeProject?.isReadOnly == true else { return [] }
        let new = media.lazy.filter { [pictureFacts, loadedLibraryFiles, librarySlice] url in
            let key = LibraryPathKey.normalizedFilePath(url.path)
            return !VirtualCopyKey.isCopy(key) && librarySlice.cameraFacts[key] == nil && loadedLibraryFiles.contains(key)
                && MediaFormats.isStill(url) && !pictureFacts.unreadable.contains(url)
        }
        return Array(new.prefix(500))
    }

    private func takeCameraFacts(_ facts: [URL: CameraFacts], of files: [URL], from store: LibraryStore) {
        guard store === activeLibraryStore else { return }
        var new: Set<URL> = []
        for file in files {
            let key = LibraryPathKey.normalizedFilePath(file.path)
            // The folder may have changed in the meantime. Its saved marks are then not known here.
            guard loadedLibraryFiles.contains(key), librarySlice.cameraFacts[key] == nil else { continue }
            guard let row = facts[file] else {
                pictureFacts.unreadable.insert(file)
                continue
            }
            setCameraFacts(row, key: key)
            new.insert(file)
        }
        guard !new.isEmpty else { return }
        picturesChanged()
        let person = pictureFacts.markedMeanwhile
        let marks = picturePairs.marks(for: new.subtracting(person), facts: cameraFacts, mark: { workflow.mark(for: $0) })
            .filter { !person.contains($0.key) }
        pictureFacts.isMarkingFromCamera = true
        _ = workflow.applyMarks(marks)
        pictureFacts.isMarkingFromCamera = false
        scheduleLibraryWrite(byPerson: false)
    }

    private func setCameraFacts(_ facts: CameraFacts, key: String) {
        librarySlice.cameraFacts[key] = facts
        if saveEnabled { pendingLibraryMutations.setCameraFacts(facts, forFilePath: key) }
    }

    func noteMarkedByPerson(_ files: some Sequence<URL>) {
        if pictureFacts.reading != nil, !pictureFacts.isMarkingFromCamera { pictureFacts.markedMeanwhile.formUnion(files) }
    }

    // MARK: Show Both Files

    /// Shows the JPEG of `url`'s picture beside its RAW, or the two as one picture again.
    func setShowsBothFiles(_ on: Bool, of url: URL) {
        guard let companion = picturePairs.companion(of: url), let raw = picturePairs.raw(of: url) else { return }
        // Without its facts the file could never be matched to its RAW again.
        guard var facts = cameraFacts(companion) else {
            reportWorkflowStatus("\(companion.lastPathComponent) can’t be read yet. Try again in a moment.")
            return
        }
        guard facts.showsBoth != on else { return }
        facts.showsBoth = on
        setCameraFacts(facts, key: LibraryPathKey.normalizedFilePath(companion.path))
        picturesChanged()
        scheduleLibraryWrite()
        if on {
            reportWorkflowStatus("Showing \(raw.lastPathComponent) and \(companion.lastPathComponent).")
            return
        }
        // One picture has one mark. The RAW's counts, or the JPEG's when the RAW has none.
        let marks = [raw, companion].map { workflow.mark(for: $0) }
        if marks[0] != marks[1] {
            let mark = marks[0] == .unmarked ? marks[1] : marks[0]
            applyMarkChanges([raw: mark, companion: mark], label: MediaMarkTable.historyLabel(for: mark))
        }
        reportWorkflowStatus("Showing \(raw.lastPathComponent) for both files.")
    }

    /// Why the RAW and JPEG of `url` can't be shown as one picture, or nil.
    func showAsOnePictureProblem(_ url: URL) -> String? {
        guard let companion = picturePairs.companion(of: url), hasSavedEdits(on: companion, includingMark: false) else { return nil }
        return "The \(companion.pathExtension.uppercased()) has edits of its own."
    }
}

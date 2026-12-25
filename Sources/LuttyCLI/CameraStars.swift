import Foundation
import LuttyCore
import LuttyFoundation
import LuttyProject

/// Camera stars, and the RAW and JPEG files that are one picture (plan 188). The app's rules are in `PicturePairs` and
/// `CameraFactsReader`, and these commands use the same ones.
extension WorkspaceState {
    /// `files` with one file for each picture: the RAW when the camera wrote a JPEG with it.
    var pictures: [String] {
        let pairs = picturePairs
        return pairs.isEmpty ? files : files.filter { !pairs.isHidden(Self.url($0)) }
    }

    var picturePairs: PicturePairs {
        // Most workspaces have no RAW, and then there is nothing to pair.
        guard files.contains(where: { path in PicturePairs.rawExtensions.contains { path.lowercased().hasSuffix("." + $0) } })
        else { return PicturePairs() }
        return PicturePairs(files.map(Self.url), facts: { cameraFacts?[$0.path] }, isEdited: { hasEdits($0.path) })
    }

    /// Camera stars of every picture that has some.
    var cameraStars: [String: Int] {
        guard cameraFacts?.contains(where: { $0.value.stars > 0 }) == true else { return [:] }
        let pairs = picturePairs
        var stars: [String: Int] = [:]
        for file in files {
            let count = pairs.stars(of: Self.url(file), facts: { cameraFacts?[$0.path] })
            if count > 0 { stars[file] = count }
        }
        return stars
    }

    /// Reads the photos that are new here. Those with five stars and no mark become picks, once: a photo with stored
    /// facts is not read again, so a mark that was cleared stays cleared. This is not an edit and has no undo step.
    mutating func readNewCameraFacts() async {
        let new = files.filter { !VirtualCopyKey.isCopy($0) && cameraFacts?[$0] == nil }
            .map(Self.url).filter(MediaFormats.isStill)
        if !new.isEmpty {
            let found = await Task.detached(priority: .userInitiated) { CameraFactsReader.read(new) }.value
            if !found.isEmpty {
                var rows = cameraFacts ?? [:]
                for (url, facts) in found { rows[url.path] = facts }
                cameraFacts = rows
                let known = marks ?? [:]
                let changes = picturePairs.marks(for: Set(found.keys), facts: { rows[$0.path] }, mark: { known[$0.path] ?? .unmarked })
                for (url, mark) in changes {
                    setMarkOfFile(mark, url.path)
                }
            }
        }
        showOneFileForEachPicture()
    }

    /// A JPEG in view or in the selection hands over to its RAW when that joins it.
    private mutating func showOneFileForEachPicture() {
        let pairs = picturePairs
        guard !pairs.isEmpty else { return }
        var seen: Set<String> = []
        selected = selected.map { pairs.shown(Self.url($0)).path }.filter { seen.insert($0).inserted }
        if let current { activate(pairs.shown(Self.url(current)).path) }
    }

    /// Whether `file` has work of its own, as the app sees it. Marks don't count: they belong to the picture.
    private func hasEdits(_ file: String) -> Bool {
        !virtualCopyPaths(of: file).isEmpty || !snapshots(for: file).isEmpty || !MissingMediaResolver.isUnmodifiedSampleEdit(
            path: file, edit: decisions[file]?.savedEditState, moments: momentsByFile?[file],
            enhance: enhanceByFile?[file], postNotes: postNotes?[file])
    }

    static func url(_ file: String) -> URL { URL(filePath: file, directoryHint: .notDirectory) }

    /// `media pair both|one`: shows the JPEG beside its RAW, or the two as one picture again.
    mutating func setShowsBothFiles(_ on: Bool, of file: String) throws -> [String: Any] {
        let pairs = picturePairs
        guard let companion = pairs.companion(of: Self.url(file)), let raw = pairs.raw(of: Self.url(file)) else {
            throw CLIError.failed("E_MEDIA", "\(Self.url(file).lastPathComponent) has no RAW or JPEG taken with it.")
        }
        guard on || !hasEdits(companion.path) else {
            throw CLIError.failed("E_MEDIA", "\(companion.lastPathComponent) has edits of its own, so it stays in the list.")
        }
        // Without its facts the file could never be matched to its RAW again.
        guard var facts = cameraFacts?[companion.path] ?? CameraFactsReader.read(companion) else {
            throw CLIError.failed("E_MEDIA", "\(companion.lastPathComponent) can’t be read.")
        }
        facts.showsBoth = on
        cameraFacts = (cameraFacts ?? [:]).merging([companion.path: facts]) { $1 }
        if !on {
            // One picture has one mark. The RAW's counts, or the JPEG's when the RAW has none.
            let mark = mark(for: raw.path) == .unmarked ? mark(for: companion.path) : mark(for: raw.path)
            setMark(mark, files: [raw.path])
            showOneFileForEachPicture()
        }
        return ["show": on ? "both" : "one", "raw": raw.path, "pair": companion.path]
    }
}

extension Decision {
    fileprivate var savedEditState: MissingMediaResolver.SavedEditState {
        func rect(_ values: [Double]) -> CGRect? {
            values.count == 4 ? CGRect(x: values[0], y: values[1], width: values[2], height: values[3]) : nil
        }
        return .init(
            input: input, look: look, lookLink: lookLink, technical: inputLut, strength: strength, crop: crop, rectangle: rectangle.flatMap(rect),
            customCropRatio: customCropRatio, cropVariants: cropVariants?.compactMapValues(rect), geometry: geometry, auto: auto,
            autoBias: autoBias, shotMatch: shotMatch, picture: picture, retouch: retouch, retouchOperations: retouchOperations,
            styleLayers: styleLayers, textOverlays: textOverlays, timeline: timeline, shotGrades: shotGrades, audio: audio,
            rendering: rendering, stabilisation: stabilisation, clipMotion: clipMotion, videoFX: videoFX, pictureReplacements: pictureReplacements, reelCover: reelCover)
    }
}

extension ProjectWorkspaceBridge {
    /// What `WorkspaceState.readNewCameraFacts` does, for commands that change a project's files without a workspace.
    /// `files` are all of the project's. Returns one file for each picture.
    @discardableResult
    static func readNewCameraFacts(of files: [URL], in store: LibraryStore) async throws -> [URL] {
        var state = try await pictureState(of: files, in: store)
        let before = state
        await state.readNewCameraFacts()
        var batch = LibraryMutationBatch()
        for (file, facts) in state.cameraFacts ?? [:] where before.cameraFacts?[file] != facts {
            batch.setCameraFacts(facts, forFilePath: file)
        }
        for (file, mark) in state.marks ?? [:] where before.marks?[file] != mark { batch.setMark(mark, forFilePath: file) }
        if !batch.isEmpty { try await store.saveMutations(batch) }
        return state.pictures.map(WorkspaceState.url)
    }

    /// Just enough of a project's library to tell which files are one picture.
    static func pictureState(of files: [URL], in store: LibraryStore) async throws -> WorkspaceState {
        let snapshot = try await store.loadSnapshot()
        var state = WorkspaceState()
        state.files = files.map { LibraryPathKey.normalizedFilePath($0.path) }
        state.decisions = byFile(snapshot.edits).mapValues(decision(from:))
        state.editSnapshots = byFile(snapshot.edits).compactMapValues(\.snapshots)
        state.momentsByFile = byFile(snapshot.momentsByFile).mapValues(\.moments)
        state.enhanceByFile = byFile(snapshot.enhanceByFile)
        state.postNotes = byFile(snapshot.postNotes)
        state.marks = byFile(snapshot.marks)
        state.cameraFacts = byFile(snapshot.cameraFacts)
        return state
    }

    private static func byFile<Value>(_ rows: [String: Value]?) -> [String: Value] {
        Dictionary((rows ?? [:]).map { (LibraryPathKey.normalizedFilePath($0.key), $0.value) }) { $1 }
    }
}

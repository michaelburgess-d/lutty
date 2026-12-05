import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Saved edits: the library snapshot, per-file grades, folder defaults and relinking.
@MainActor
extension Workspace {
    @discardableResult
    func loadLibrary(samplesDirectory: URL? = nil) async -> Bool {
        let loaded: LibrarySnapshot
        do {
            loaded = try await LibraryStore.shared.load()
        } catch {
            saveEnabled = false
            libraryMarksLoaded = true
            libraryRecoveryMessage = "Could not read the Lutty library. Library changes last only for this session. "
                + error.localizedDescription
            return false
        }
        snapshot = loaded
        customStyles = loaded.customStyles ?? []
        placeNames.load(from: loaded.placeNames)
        restoreCompositeProjectsFromLibrary()
        var changed = loadLibraryMarks()
        recentFolders = Array(loaded.recentFolders.prefix(LuttySettings.shared.recentFoldersLimit).map { URL(fileURLWithPath: $0) })
        let migratedMarks = snapshot.marks
        let (orderedPaths, resolutions, unmodifiedPaths) = await Task.detached(priority: .utility) {
            let momentPaths = loaded.momentsByFile.map { Array($0.keys) } ?? []
            let paths = Set(loaded.edits.keys).union(momentPaths)
            let sampleIndex = MissingMediaResolver.SampleIndex(samplesDirectory: samplesDirectory)
            var entries: [MissingMediaResolver.MissingEntry] = []
            var unmodified: Set<String> = []
            var existingRecordPaths: Set<String> = []
            let allRecordPaths = paths
                .union(migratedMarks.map { Array($0.keys) } ?? [])
                .union(loaded.enhanceByFile.map { Array($0.keys) } ?? [])
            for path in allRecordPaths where FileManager.default.fileExists(atPath: path) {
                existingRecordPaths.insert(path)
            }
            for path in paths.sorted() where !FileManager.default.fileExists(atPath: path) {
                var stale = false
                var bookmarkURL: URL?
                if let bookmark = loaded.edits[path]?.bookmark ?? loaded.momentsByFile?[path]?.bookmark,
                   let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                      relativeTo: nil, bookmarkDataIsStale: &stale),
                   FileManager.default.fileExists(atPath: url.path) {
                    bookmarkURL = url.standardizedFileURL
                }
                let standardizedPath = URL(fileURLWithPath: path).standardizedFileURL.path
                let editState = loaded.edits[path].map(Self.savedEditState(from:))
                let isUnmodified = MissingMediaResolver.isUnmodifiedSampleEdit(
                    path: path,
                    edit: editState,
                    moments: loaded.momentsByFile?[path]?.moments,
                    mark: migratedMarks?[path] ?? migratedMarks?[standardizedPath],
                    enhance: loaded.enhanceByFile?[path] ?? loaded.enhanceByFile?[standardizedPath]
                )
                if isUnmodified { unmodified.insert(path) }
                entries.append(.init(path: path, bookmarkResolvedURL: bookmarkURL, isUnmodified: isUnmodified))
            }
            let resolved = MissingMediaResolver.resolveMissingPaths(
                entries,
                index: sampleIndex,
                existingRecordPaths: existingRecordPaths
            )
            return (entries.map(\.path), resolved, unmodified)
        }.value
        var collision: String?
        for path in orderedPaths {
            let missing = URL(fileURLWithPath: path)
            switch resolutions[path] ?? .missing {
            case .relink(let replacement):
                if let problem = relinkProblem(missing, to: replacement) {
                    if unmodifiedPaths.contains(path), MissingMediaResolver.sampleSubpath(from: path) != nil {
                        removeSnapshotRecords(for: missing)
                        changed = true
                    } else {
                        collision = collision ?? problem
                        missingFiles.append(missing)
                    }
                } else {
                    applyRelink(missing, to: replacement)
                    changed = true
                }
            case .prune:
                removeSnapshotRecords(for: missing)
                changed = true
            case .missing:
                missingFiles.append(missing)
            }
        }
        await addAndWait(snapshot.styles.map { URL(fileURLWithPath: $0) }, styleOnly: true)
        saveEnabled = true
        libraryMarksLoaded = true
        if changed {
            libraryRevision += 1
            scheduleLibraryWrite()
        }
        if let collision { status = collision }
        return true
    }

    private nonisolated static func savedEditState(from edit: LibrarySnapshot.Edit) -> MissingMediaResolver.SavedEditState {
        MissingMediaResolver.SavedEditState(
            input: edit.input,
            look: edit.look,
            technical: edit.technical,
            strength: edit.strength,
            crop: edit.crop,
            rectangle: edit.rectangle,
            customCropRatio: edit.customCropRatio,
            cropVariants: edit.cropVariants,
            geometry: edit.geometry,
            auto: edit.auto,
            autoBias: edit.autoBias,
            shotMatch: edit.shotMatch,
            picture: edit.picture,
            retouch: edit.retouch,
            styleLayers: edit.styleLayers,
            textOverlays: edit.textOverlays,
            timeline: edit.timeline,
            shotGrades: edit.shotGrades,
            moments: edit.moments,
            audio: edit.audio,
            rendering: edit.rendering
        )
    }

    /// Every imported style at its loaded revision, by identity. Grades captured before a reload, such as undo history,
    /// pass through `Grade.refreshingStyles` with this so they render the current file.
    var currentStyles: [UUID: Cube] {
        Dictionary(looks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func resolvedGrade(for file: URL, includingSelection: Bool = true) -> Grade {
        if includingSelection && file == selection { return grade }
        if let decision = decisions[file] {
            var existing = decision.refreshingStyles(currentStyles)
            existing.layerStyles = importedLayerStyles
            return existing
        }
        if var existing = savedGrade(for: file) {
            existing.layerStyles = importedLayerStyles
            return existing
        }
        return folderDefaultGrade(for: file)
    }

    /// The grade a file starts with before any edit: its folder's input and Auto defaults. Enhance on Open compares
    /// against this to tell an untouched file from one that was edited during the session.
    func folderDefaultGrade(for file: URL) -> Grade {
        let defaults = snapshot.inheritedDefaults?[file.path] ?? currentFolder.flatMap { snapshot.defaults[$0.path] }
        var result = Grade()
        result.layerStyles = importedLayerStyles
        result.input = PreviewMedia.defaultInput(
            for: file,
            inherited: defaults?.input.flatMap(InputProfile.init(rawValue:))
        )
        result.autoMode = defaults?.auto.flatMap(AutoMode.init(rawValue:)) ?? .folderDefault
        return result
    }

    private func savedGrade(for file: URL) -> Grade? {
        guard let edit = snapshot.edits[file.path] else { return nil }
        var restored = Grade()
        // Log profiles return for video and RAW scene development for a Sony RAW still.
        restored.input = (InputProfile(rawValue: edit.input) ?? .display).supported(for: file)
        if GradeEngine.isVideo(file) {
            restored.technicalLook = libraryStyle(edit.technical)
        }
        if restored.technicalLook == nil { restored.unresolvedTechnicalStyle = edit.technical }
        restored.rendering = edit.rendering.flatMap(LogRendering.init(rawValue:)) ?? .standard
        restored.look = libraryStyle(edit.look)
        if restored.look == nil { restored.unresolvedCreativeStyle = edit.look }
        restored.strength = edit.strength
        restored.crop = FrameCrop(rawValue: edit.crop) ?? .original
        restored.cropRectangle = edit.rectangle
        // A saved ratio outside the accepted range restores as unset, the crop controls' own default.
        restored.customCropRatio = FrameCrop.validCustomRatio(edit.customCropRatio)
        restored.cropVariants = edit.cropVariants ?? [:]
        restored.geometry = edit.geometry ?? PictureGeometry()
        restored.autoMode = AutoMode(rawValue: edit.auto) ?? .folderDefault
        restored.autoBias = edit.autoBias
        restored.shotMatch = edit.shotMatch
        restored.picture = edit.picture ?? PictureAdjustments()
        restored.retouch = edit.retouch ?? []
        restored.styleLayers = edit.styleLayers ?? []
        restored.textOverlays = edit.textOverlays ?? []
        restored.timeline = edit.timeline ?? TimelineEdits()
        restored.shotGrades = edit.shotGrades ?? ShotGrades()
        restored.audio = edit.audio ?? AudioEdits()
        if GradeEngine.isVideo(file), let stabilisation = edit.stabilisation {
            restored.stabilisation = stabilisation.clamped
        }
        restored.reelCover = edit.reelCover
        return restored
    }

    private func libraryStyle(_ token: String?) -> Cube? {
        guard let token else { return nil }
        if let stock = StockLook(rawValue: token) { return Cube(stock: stock) }
        let url = URL(fileURLWithPath: token).standardizedFileURL
        return looks.first { styleFiles[$0.id] == url }
    }

    func styleToken(_ look: Cube?) -> String? {
        guard let look else { return nil }
        if look.kind == .stock { return look.stockLook?.rawValue }
        return styleFiles[look.id]?.path
    }

    func saveDecision(_ decision: Grade, for file: URL) {
        guard saveEnabled else { return }
        let previous = snapshot.edits[file.path]
        let bookmark = previous?.bookmark ?? (try? file.bookmarkData(options: .minimalBookmark))
        var edit = libraryEdit(decision, bookmark: bookmark)
        edit.moments = previous?.moments
        snapshot.edits[file.path] = edit
    }

    func clipMoments(for file: URL) -> ClipMoments {
        snapshot.momentsByFile?[file.path]?.moments ?? snapshot.edits[file.path]?.moments ?? ClipMoments()
    }

    func saveMoments(_ moments: ClipMoments, for file: URL) {
        var records = snapshot.momentsByFile ?? [:]
        if moments.moments.isEmpty {
            records[file.path] = nil
        } else {
            let bookmark = records[file.path]?.bookmark ?? snapshot.edits[file.path]?.bookmark
                ?? (saveEnabled ? try? file.bookmarkData(options: .minimalBookmark) : nil)
            records[file.path] = .init(moments: moments, bookmark: bookmark)
        }
        snapshot.momentsByFile = records.isEmpty ? nil : records
        snapshot.edits[file.path]?.moments = nil
        if selection == file, let id = selectedMomentID,
           !moments.moments.contains(where: { $0.id == id && $0.state != .dismissed }) {
            selectedMomentID = nil
        }
    }

    /// A file's saved Enhance preferences. A dictionary read with no disk access, so views may call it per render.
    func enhanceRecord(for file: URL) -> EnhanceRecord? {
        snapshot.enhanceByFile?[file.standardizedFileURL.path]
    }

    /// Declines or allows Enhance steps for a file. This is a preference, never an edit: Undo leaves it alone.
    /// It is kept in memory when the library cannot be saved, and written with the normal library schedule.
    func saveEnhanceDeclined(_ steps: Set<EnhanceStep>, to disabled: Bool, for file: URL) {
        let key = file.standardizedFileURL.path
        var records = snapshot.enhanceByFile ?? [:]
        var record = records[key] ?? EnhanceRecord()
        let previous = record
        record.setDeclined(steps, to: disabled)
        guard record != previous else { return }
        records[key] = record.isEmpty ? nil : record
        snapshot.enhanceByFile = records.isEmpty ? nil : records
        enhancePreferenceRevision += 1
        scheduleLibraryWrite()
    }

    /// Saves resolved place names to the library snapshot. Separate from edits so Undo and rendering never read them.
    func persistPlaceNames(_ dictionary: [String: String]?) {
        let normalized = dictionary.flatMap { $0.isEmpty ? nil : $0 }
        guard snapshot.placeNames != normalized else { return }
        snapshot.placeNames = normalized
        scheduleLibraryWrite()
    }

    /// Each file's grade as the editor would use it now, with a fingerprint that changes when its edits change, when
    /// an imported style it links to is imported again, or when that style's file is reloaded after changing on disk
    /// at the same path. Styles are stamped with the revision loaded in memory, not the file on disk now, so a plan
    /// keyed before a reload is never reused for the new content. A changed file starts a reload, which plans again
    /// when it finishes. The media file itself is stamped by the Unify tab.
    func unifyGrades(for files: [URL]) -> [(grade: Grade, fingerprint: Data)] {
        reloadChangedStyleFiles()
        // Unread camera tags are read in the background; a changed default input re-plans through `gradesChanged`.
        inspectCameraTags(files)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var stamps: [URL: Data] = [:]
        let layerStyles = importedLayerStyles
        func stamp(_ look: Cube?) -> Data {
            guard let look, look.kind != .stock else { return Data() }
            var result = Data(look.id.uuidString.utf8)
            if let file = styleFiles[look.id] {
                if stamps[file] == nil { stamps[file] = styleRevisions.stamp(file) ?? UnifyWorkspace.fileStamp(file) }
                result += stamps[file] ?? Data()
            }
            return result
        }
        return files.map { file in
            let grade = resolvedGrade(for: file)
            var fingerprint = (try? encoder.encode(libraryEdit(grade, bookmark: nil))) ?? Data()
            fingerprint += Data(grade.styleLayers.compactMap(\.styleKey).compactMap { layerStyles[$0]?.id.uuidString }
                .joined(separator: "|").utf8)
            var linked: [Cube?] = [grade.look, grade.technicalLook]
            linked += grade.styleLayers.map { layer in layer.styleKey.flatMap { layerStyles[$0] } }
            for look in linked { fingerprint += stamp(look) }
            return (grade, fingerprint)
        }
    }

    /// Stable fingerprint of a clip's visual grade excluding `reelCover`, for caching Reel Cover thumbnail decodes.
    func nonReelCoverGradeFingerprint(for source: URL, grade: Grade) -> Data {
        var stripped = grade
        stripped.reelCover = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var data = (try? encoder.encode(libraryEdit(stripped, bookmark: nil))) ?? Data()
        if let auto = grade.autoAdjustment, let autoData = try? encoder.encode(auto) {
            data += autoData
        }
        if let tokenContext = grade.textTokenContext, let tokenData = try? encoder.encode(tokenContext) {
            data += tokenData
        }
        return data
    }

    private func libraryEdit(_ decision: Grade, bookmark: Data?) -> LibrarySnapshot.Edit {
        .init(bookmark: bookmark, input: decision.input.rawValue,
            look: styleToken(decision.look) ?? decision.unresolvedCreativeStyle,
            technical: styleToken(decision.technicalLook) ?? decision.unresolvedTechnicalStyle,
            strength: decision.strength, crop: decision.crop.rawValue,
            rectangle: decision.cropRectangle, customCropRatio: decision.customCropRatio,
            cropVariants: decision.cropVariants.isEmpty ? nil : decision.cropVariants,
            geometry: decision.geometry.isIdentity ? nil : decision.geometry.normalized,
            auto: decision.autoMode.rawValue, autoBias: decision.autoBias, shotMatch: decision.shotMatch,
            picture: decision.picture,
            retouch: decision.retouch.isEmpty ? nil : decision.retouch,
            styleLayers: decision.styleLayers, textOverlays: decision.textOverlays, timeline: decision.timeline,
            shotGrades: decision.shotGrades.isEmpty ? nil : decision.shotGrades,
            audio: decision.audio.isNeutral ? nil : decision.audio,
            rendering: decision.rendering == .standard ? nil : decision.rendering.rawValue,
            stabilisation: decision.stabilisation.isDefault ? nil : decision.stabilisation.clamped,
            reelCover: decision.reelCover)
    }

    func updateSavedDecision() {
        guard saveEnabled, !switchingMedia, let selection else { return }
        saveDecision(grade, for: selection)
        scheduleLibraryWrite()
    }

    func scheduleLibraryWrite() {
        // Every committed grade change, including undo and redo applied to an editor that is not on screen, comes
        // through here. A visible Unify tab plans again; unchanged fingerprints leave its storyboard alone.
        if unifyLoaded, page == .unify { unify.gradesChanged() }
        guard saveEnabled else { return }
        libraryRevision += 1
        guard !flushingLibrary else { return }
        writeLibraryTask?.cancel()
        writeLibraryTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self else { return }
            _ = await self.writeLibraryRevision()
        }
    }

    var hasDirtyLibrary: Bool { saveEnabled && savedLibraryRevision < libraryRevision }

    func flushLibrary() async -> Bool {
        guard hasDirtyLibrary else { return true }
        flushingLibrary = true
        defer { flushingLibrary = false }
        writeLibraryTask?.cancel()
        while hasDirtyLibrary {
            guard await writeLibraryRevision() else { return false }
        }
        return true
    }

    private func writeLibraryRevision() async -> Bool {
        let revision = libraryRevision
        do {
            try await LibraryStore.shared.save(snapshot)
            if revision > savedLibraryRevision {
                savedLibraryRevision = revision
                libraryWriteError = nil
                finishPendingLegacyMarksCleanupIfNeeded()
            }
            return true
        } catch {
            if !Task.isCancelled, (flushingLibrary || revision == libraryRevision), revision > savedLibraryRevision {
                libraryWriteError = "Changes are still open in Lutty. " + error.localizedDescription
            }
            return false
        }
    }

    func saveFolderDefaults() {
        guard let currentFolder else { return }
        // Update in place so the folder's Enhance on Open setting survives.
        var settings = snapshot.defaults[currentFolder.path] ?? .init()
        settings.input = grade.input.rawValue
        settings.auto = grade.autoMode.rawValue
        snapshot.defaults[currentFolder.path] = settings
        scheduleLibraryWrite()
        status = saveEnabled ? "Saved input and Auto defaults for new media." : "Set defaults for this session."
    }

    func relink(_ missing: URL) {
        guard saveEnabled else { return }
        let panel = NSOpenPanel()
        guard panel.runModal() == .OK, let replacement = panel.url?.standardizedFileURL else { return }
        if let problem = relinkProblem(missing, to: replacement) {
            status = problem
            return
        }
        applyRelink(missing, to: replacement)
        missingFiles.removeAll { $0 == missing }
        scheduleLibraryWrite()
        add([replacement])
        select(replacement)
    }

    /// Whether a missing media entry has user-modified edits, moments, marks, or enhance preferences.
    func hasSavedEdits(forMissing url: URL) -> Bool {
        let rawPath = url.path
        let standardizedPath = url.standardizedFileURL.path
        let edit = snapshot.edits[rawPath] ?? snapshot.edits[standardizedPath]
        let moments = snapshot.momentsByFile?[rawPath]?.moments ?? snapshot.momentsByFile?[standardizedPath]?.moments
        let mark = snapshot.marks?[rawPath] ?? snapshot.marks?[standardizedPath] ?? workflow.mark(for: url)
        let enhance = snapshot.enhanceByFile?[rawPath] ?? snapshot.enhanceByFile?[standardizedPath]
        return !MissingMediaResolver.isUnmodifiedSampleEdit(
            path: standardizedPath,
            edit: edit.map(Self.savedEditState(from:)),
            moments: moments,
            mark: mark,
            enhance: enhance
        )
    }

    /// Removes one missing file entry and its orphaned snapshot records (plan 58).
    func dismissMissingFile(_ missing: URL) {
        let target = missing.standardizedFileURL
        guard missingFiles.contains(where: { $0 == missing || $0.standardizedFileURL == target }) else { return }
        missingFiles.removeAll { $0 == missing || $0.standardizedFileURL == target }
        removeSnapshotRecords(for: missing)
        status = "Removed \(missing.lastPathComponent) from missing media."
        scheduleLibraryWrite()
    }

    /// Removes every missing file entry and its orphaned snapshot records (plan 58).
    func clearMissingFiles() {
        guard !missingFiles.isEmpty else { return }
        let removed = missingFiles
        missingFiles.removeAll()
        for url in removed {
            removeSnapshotRecords(for: url)
        }
        status = removed.count == 1
            ? "Removed \(removed[0].lastPathComponent) from missing media."
            : "Cleared \(removed.count) missing media items."
        scheduleLibraryWrite()
    }

    private func removeSnapshotRecords(for missing: URL) {
        let standardized = missing.standardizedFileURL
        let keys = Set([missing.path, standardized.path])
        for key in keys {
            snapshot.edits.removeValue(forKey: key)
            snapshot.momentsByFile?.removeValue(forKey: key)
            snapshot.inheritedDefaults?.removeValue(forKey: key)
            if snapshot.enhanceByFile?.removeValue(forKey: key) != nil {
                enhancePreferenceRevision += 1
            }
            snapshot.marks?.removeValue(forKey: key)
        }
        if snapshot.momentsByFile?.isEmpty == true { snapshot.momentsByFile = nil }
        if snapshot.inheritedDefaults?.isEmpty == true { snapshot.inheritedDefaults = nil }
        if snapshot.enhanceByFile?.isEmpty == true { snapshot.enhanceByFile = nil }
        if snapshot.marks?.isEmpty == true { snapshot.marks = nil }
        if var pending = snapshot.pendingMarkRelinks {
            pending.removeAll { keys.contains($0.source) || keys.contains($0.destination) }
            snapshot.pendingMarkRelinks = pending.isEmpty ? nil : pending
        }
        workflow.replaceMarks(snapshot.marks)
        decisions[missing] = nil
        decisions[standardized] = nil
        enhanceReceipts[missing] = nil
        enhanceReceipts[standardized] = nil
        resetTextTokenMetadata(for: missing)
    }

    private func relinkProblem(_ missing: URL, to replacement: URL) -> String? {
        guard MediaFiles.isMedia(replacement), GradeEngine.isVideo(missing) == GradeEngine.isVideo(replacement),
              missing.standardizedFileURL != replacement else {
            return "Choose a different file of the same media type."
        }
        let target = replacement.path
        let sourceDefaults = snapshot.inheritedDefaults?[missing.path]
        let targetDefaults = snapshot.inheritedDefaults?[target]
        let hasDifferentDefaults = targetDefaults != nil && targetDefaults != LibrarySnapshot.FolderSettings() &&
            sourceDefaults != targetDefaults
        guard !snapshot.edits.keys.contains(where: { URL(fileURLWithPath: $0).standardizedFileURL == replacement }),
              snapshot.momentsByFile?.keys.contains(where: {
                  URL(fileURLWithPath: $0).standardizedFileURL == replacement
              }) != true,
              snapshot.enhanceByFile?.keys.contains(where: {
                  URL(fileURLWithPath: $0).standardizedFileURL == replacement
              }) != true,
              snapshot.postNotes?.keys.contains(where: {
                  URL(fileURLWithPath: $0).standardizedFileURL == replacement
              }) != true,
              !decisions.keys.contains(where: { $0.standardizedFileURL == replacement }),
              !editHistory.entries.contains(where: { $0.media.contains(replacement) }),
              workflow.mark(for: replacement) == .unmarked,
              snapshot.marks?[target] == nil,
              !hasDifferentDefaults,
              !(snapshot.pendingMarkRelinks ?? []).contains(where: { $0.source == target || $0.destination == target }) else {
            return "\(replacement.lastPathComponent) already has saved or open decisions. Choose another file to relink."
        }
        return nil
    }

    private func applyRelink(_ missing: URL, to replacement: URL) {
        if selection == replacement {
            select(nil)
            decisions[replacement] = nil
        } else if selection == missing {
            select(nil)
        }
        editHistory.relink(from: missing.standardizedFileURL, to: replacement)
        if var edit = snapshot.edits.removeValue(forKey: missing.path) {
            edit.bookmark = (try? replacement.bookmarkData(options: .minimalBookmark)) ?? edit.bookmark
            snapshot.edits[replacement.path] = edit
        }
        if var record = snapshot.momentsByFile?.removeValue(forKey: missing.path) {
            record.bookmark = (try? replacement.bookmarkData(options: .minimalBookmark)) ?? record.bookmark
            snapshot.momentsByFile?[replacement.path] = record
        }
        if let decision = decisions.removeValue(forKey: missing.standardizedFileURL) {
            decisions[replacement] = decision
        }
        if let inherited = snapshot.inheritedDefaults?.removeValue(forKey: missing.path) {
            snapshot.inheritedDefaults?[replacement.path] = inherited
        }
        // Enhance preferences follow the file. `relinkProblem` rejects a destination that already has its own.
        if let record = snapshot.enhanceByFile?.removeValue(forKey: missing.standardizedFileURL.path) {
            snapshot.enhanceByFile?[replacement.standardizedFileURL.path] = record
            enhancePreferenceRevision += 1
        }
        enhanceReceipts[missing.standardizedFileURL] = nil
        resetTextTokenMetadata(for: missing)
        resetTextTokenMetadata(for: replacement)
        relinkMark(from: missing, to: replacement)
        relinkPostNotes(from: missing, to: replacement)
        relinkProfileGridOrder(from: missing, to: replacement)
    }
}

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
    func loadLibrary() async {
        do {
            snapshot = try LibraryStore.load()
            recentFolders = snapshot.recentFolders.map { URL(fileURLWithPath: $0) }
            for (path, settings) in snapshot.edits where !FileManager.default.fileExists(atPath: path) {
                var stale = false
                if let bookmark = settings.bookmark,
                   let moved = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                        relativeTo: nil, bookmarkDataIsStale: &stale),
                   FileManager.default.fileExists(atPath: moved.path) {
                    snapshot.edits.removeValue(forKey: path)
                    snapshot.edits[moved.path] = settings
                    moveMediaPreferences(from: URL(fileURLWithPath: path), to: moved)
                } else {
                    missingFiles.append(URL(fileURLWithPath: path))
                }
            }
            await addAndWait(snapshot.styles.map { URL(fileURLWithPath: $0) }, styleOnly: true)
        } catch {
            status = error.localizedDescription
        }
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
        func style(_ key: String?) -> Cube? {
            guard let key else { return nil }
            if let stock = StockLook(rawValue: key) { return Cube(stock: stock) }
            return looks.first { styleFiles[$0.id]?.path == key }
        }
        var restored = Grade()
        // Log profiles return for video and RAW scene development for a Sony RAW still.
        restored.input = (InputProfile(rawValue: edit.input) ?? .display).supported(for: file)
        if GradeEngine.isVideo(file) {
            restored.technicalLook = style(edit.technical)
        }
        restored.rendering = edit.rendering.flatMap(LogRendering.init(rawValue:)) ?? .standard
        restored.look = style(edit.look)
        restored.strength = edit.strength
        restored.crop = FrameCrop(rawValue: edit.crop) ?? .original
        restored.cropRectangle = edit.rectangle
        restored.customCropRatio = edit.customCropRatio
        restored.cropVariants = edit.cropVariants ?? [:]
        restored.geometry = edit.geometry ?? PictureGeometry()
        restored.autoMode = AutoMode(rawValue: edit.auto) ?? .folderDefault
        restored.picture = edit.picture ?? PictureAdjustments()
        restored.styleLayers = edit.styleLayers ?? []
        restored.textOverlays = edit.textOverlays ?? []
        restored.timeline = edit.timeline ?? TimelineEdits()
        restored.audio = edit.audio ?? AudioEdits()
        return restored
    }

    func styleToken(_ look: Cube?) -> String? {
        guard let look else { return nil }
        if look.kind == .stock { return look.stockLook?.rawValue }
        return styleFiles[look.id]?.path
    }

    func saveDecision(_ decision: Grade, for file: URL) {
        guard saveEnabled else { return }
        let bookmark = snapshot.edits[file.path]?.bookmark ?? (try? file.bookmarkData(options: .minimalBookmark))
        snapshot.edits[file.path] = libraryEdit(decision, bookmark: bookmark)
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

    private func libraryEdit(_ decision: Grade, bookmark: Data?) -> LibrarySnapshot.Edit {
        .init(bookmark: bookmark, input: decision.input.rawValue, look: styleToken(decision.look),
            technical: styleToken(decision.technicalLook), strength: decision.strength, crop: decision.crop.rawValue,
            rectangle: decision.cropRectangle, customCropRatio: decision.customCropRatio,
            cropVariants: decision.cropVariants.isEmpty ? nil : decision.cropVariants,
            geometry: decision.geometry.isIdentity ? nil : decision.geometry.normalized,
            auto: decision.autoMode.rawValue, picture: decision.picture,
            styleLayers: decision.styleLayers, textOverlays: decision.textOverlays, timeline: decision.timeline,
            audio: decision.audio.isNeutral ? nil : decision.audio,
            rendering: decision.rendering == .standard ? nil : decision.rendering.rawValue)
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
        writeLibraryTask?.cancel()
        writeLibraryTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self else { return }
            do { try await LibraryStore.shared.save(self.snapshot) }
            catch where !Task.isCancelled { self.status = error.localizedDescription }
            catch {}
        }
    }

    func saveFolderDefaults() {
        guard let currentFolder else { return }
        snapshot.defaults[currentFolder.path] = .init(input: grade.input.rawValue, auto: grade.autoMode.rawValue)
        scheduleLibraryWrite()
        status = "Saved input and Auto defaults for new media."
    }

    func relink(_ missing: URL) {
        let panel = NSOpenPanel()
        guard panel.runModal() == .OK, let replacement = panel.url,
              MediaFiles.isMedia(replacement), GradeEngine.isVideo(missing) == GradeEngine.isVideo(replacement) else { return }
        if var edit = snapshot.edits.removeValue(forKey: missing.path) {
            edit.bookmark = try? replacement.bookmarkData(options: .minimalBookmark)
            snapshot.edits[replacement.path] = edit
        }
        missingFiles.removeAll { $0 == missing }
        moveMediaPreferences(from: missing, to: replacement)
        add([replacement])
        select(replacement)
        scheduleLibraryWrite()
    }

    private func moveMediaPreferences(from old: URL, to replacement: URL) {
        workflow.relink(from: old, to: replacement)
        if let inherited = snapshot.inheritedDefaults?.removeValue(forKey: old.path),
           snapshot.inheritedDefaults?[replacement.path] == nil {
            snapshot.inheritedDefaults?[replacement.path] = inherited
        }
    }
}

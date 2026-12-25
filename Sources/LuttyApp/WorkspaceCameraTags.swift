import Foundation
import LuttyCore
import SwiftUI
import LuttyProject

/// Camera log tags (Apple Log) for clips the viewer has not opened. The viewer records a clip's tag when it opens
/// it; these helpers read the tags of every other clip off the main actor, so library defaults, batch export,
/// Automation runs and Unify give a never-opened clip the input the viewer would give it.
@MainActor
extension Workspace {
    /// The explicit input an unedited file inherits from its folder default, exactly as `resolvedGrade` reads it.
    /// An inherited Display is explicit too, and wins over the camera tag.
    func inheritedInput(for file: URL) -> InputProfile? {
        let fileKey = LibraryPathKey.normalizedFilePath(file.path)
        let defaults = librarySlice.inheritedDefaults[fileKey]
            ?? currentFolder.flatMap { libraryGlobal.defaults[LibraryPathKey.normalizedFolderPath($0.path)] }
        return defaults?.input.flatMap(InputProfile.init(rawValue:))
    }

    /// True when the file's input comes from its default: a video with no grade decision, no saved edit and no
    /// explicit inherited input. Saved decisions and folder overrides never change when a tag is read.
    func inputFollowsCameraTag(_ file: URL) -> Bool {
        let fileKey = LibraryPathKey.normalizedFilePath(file.path)
        return GradeEngine.isVideo(file) && decisions[file] == nil && librarySlice.edits[fileKey] == nil
            && inheritedInput(for: file) == nil
    }

    /// Videos whose default input depends on a camera tag that has not been read yet. The open clip is left out:
    /// the viewer reads its tag while loading and its grade is the current one.
    func videosAwaitingCameraTags(_ files: [URL]) -> [URL] {
        let tags = PreviewMedia.CameraLogTags.shared
        return files.filter { $0 != selection && inputFollowsCameraTag($0) && tags.profile(for: $0) == nil }
    }

    /// Reads tags in the background. With `refresh`, files already read are checked again and read anew when they
    /// changed at the same path (library ingest); otherwise only unread files are read (Unify).
    func inspectCameraTags(_ files: [URL], refresh: Bool = false) {
        let pending = refresh ? files.filter(inputFollowsCameraTag) : videosAwaitingCameraTags(files)
        guard !pending.isEmpty else { return }
        Task { [weak self] in
            let changed = await PreviewMedia.CameraLogTags.shared.inspect(pending)
            if !changed.isEmpty { self?.cameraTagsChanged(changed) }
        }
    }

    /// Runs `work` now and returns true when every video in `files` has a known tag. Otherwise reads the missing
    /// tags off the main actor, runs `work` afterwards and returns false. `work` may call back into the caller:
    /// files it has waited for once are never waited for again while it runs.
    func whenCameraTagsKnown(_ files: [URL], _ work: @escaping @MainActor () -> Void) -> Bool {
        let settled = Self.settledCameraTagFiles
        let pending = videosAwaitingCameraTags(files).filter { !settled.contains($0) }
        guard !pending.isEmpty else { return true }
        let tags = PreviewMedia.CameraLogTags.shared
        tags.reserve(files.count)
        Task { [weak self] in
            var changed = await tags.inspect(pending)
            // Reading many files can drop older tags of the same request from a full cache. The limit holds twice
            // the request, so one more read restores them.
            if let evicted = self?.videosAwaitingCameraTags(files), !evicted.isEmpty {
                changed += await tags.inspect(evicted)
            }
            if !changed.isEmpty { self?.cameraTagsChanged(changed) }
            let outer = Self.settledCameraTagFiles
            Self.settledCameraTagFiles = settled.union(files)
            defer { Self.settledCameraTagFiles = outer }
            work()
        }
        return false
    }

    /// Files whose tags were read for the `work` that is running now. Empty outside `whenCameraTagsKnown`'s `work`.
    private static var settledCameraTagFiles: Set<URL> = []

    func cameraTagsChanged(_ changed: [URL]) {
        if unifyLoaded, page == .unify { unify.gradesChanged() }
        FinishScreen.loaded?.cameraTagsChanged()
        if momentsLoaded { moments.cameraLogTagsChanged(for: changed) }
    }
}

/// View ▸ SDR Viewing: the standard (QuickTime) or BT.1886 reference-monitor transform the viewer applies to SDR
/// frames (`ViewerSurface.viewingTransformKey`). A display preference like the viewer surface, so it is not an edit:
/// no undo step, Automation record or saved decision. The viewer redraws when the default changes.
struct ViewingTransformMenu: View {
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        Picker("SDR Viewing", selection: $settings.sdrViewingTransform) {
            ForEach(ViewingTransform.allCases) { transform in
                Text(transform.title).tag(transform)
            }
        }
    }
}

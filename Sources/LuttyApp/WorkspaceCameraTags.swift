import Foundation
import LuttyCore
import SwiftUI

/// Camera log tags (Apple Log) for clips the viewer has not opened. The viewer records a clip's tag when it opens
/// it; these helpers read the tags of every other clip off the main actor, so library defaults, batch export,
/// Automation runs and Unify give a never-opened clip the input the viewer would give it.
@MainActor
extension Workspace {
    /// The explicit input an unedited file inherits from its folder default, exactly as `resolvedGrade` reads it.
    /// An inherited Display is explicit too, and wins over the camera tag.
    func inheritedInput(for file: URL) -> InputProfile? {
        let defaults = snapshot.inheritedDefaults?[file.path] ?? currentFolder.flatMap { snapshot.defaults[$0.path] }
        return defaults?.input.flatMap(InputProfile.init(rawValue:))
    }

    /// True when the file's input comes from its default: a video with no grade decision, no saved edit and no
    /// explicit inherited input. Saved decisions and folder overrides never change when a tag is read.
    func inputFollowsCameraTag(_ file: URL) -> Bool {
        GradeEngine.isVideo(file) && decisions[file] == nil && snapshot.edits[file.path] == nil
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
            if !changed.isEmpty { self?.cameraTagsChanged() }
        }
    }

    /// Runs `work` now and returns true when every video in `files` has a known tag. Otherwise reads the missing
    /// tags off the main actor, runs `work` afterwards and returns false. Each read stores a record, even for a
    /// missing or unreadable file, so `work` may call back into the caller without waiting again.
    func whenCameraTagsKnown(_ files: [URL], _ work: @escaping @MainActor () -> Void) -> Bool {
        let pending = videosAwaitingCameraTags(files)
        guard !pending.isEmpty else { return true }
        Task { [weak self] in
            let changed = await PreviewMedia.CameraLogTags.shared.inspect(pending)
            if !changed.isEmpty { self?.cameraTagsChanged() }
            work()
        }
        return false
    }

    private func cameraTagsChanged() {
        if unifyLoaded, page == .unify { unify.gradesChanged() }
    }
}

/// View ▸ SDR Viewing: the standard (QuickTime) or BT.1886 reference-monitor transform the viewer applies to SDR
/// frames (`ViewerSurface.viewingTransformKey`). A display preference like the viewer surface, so it is not an edit:
/// no undo step, Automation record or saved decision. The viewer redraws when the default changes.
struct ViewingTransformMenu: View {
    @AppStorage(ViewerSurface.viewingTransformKey) private var setting = ViewingTransform.standard.rawValue

    var body: some View {
        Picker("SDR Viewing", selection: Binding(
            get: { ViewingTransform(rawValue: setting.lowercased()) ?? .standard },
            set: { setting = $0.rawValue }
        )) {
            ForEach(ViewingTransform.allCases) { transform in
                Text(transform.title).tag(transform)
            }
        }
    }
}

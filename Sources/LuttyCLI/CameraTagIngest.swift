import Foundation
import LuttyCore

/// Camera log tags (Apple Log, Sony S-Log3) for the CLI. Each run is a new process, so the workspace stores every tag with the
/// file revision it was read from (`WorkspaceState.cameraLogTags`). A command loads them into the shared cache and
/// reads only new files, files changed at the same path and tags an older detector stored, so `Decision(file:)` gives a never-opened clip the
/// same default input the app's viewer gives it.
extension WorkspaceState {
    /// Videos whose input comes from their default: no saved decision and no explicit inherited input (a folder
    /// default, Display included, wins over the tag).
    func inputFollowsCameraTag(_ file: String) -> Bool {
        decisions[file] == nil && inheritedDefaults?[file]?.input == nil && GradeEngine.isVideo(URL(fileURLWithPath: file))
    }

    /// Adds the stored tags to the shared cache.
    func seedCameraLogTags() {
        for (path, record) in cameraLogTags ?? [:] {
            PreviewMedia.CameraLogTags.shared.seed(record, for: URL(fileURLWithPath: path))
        }
    }

    /// Makes the tags of the workspace's default-input videos current and stores them; tags of files that left the
    /// workspace are dropped. Returns true when the stored tags changed.
    @discardableResult
    mutating func refreshCameraLogTags() async -> Bool {
        seedCameraLogTags()
        let before = cameraLogTags ?? [:]
        var stored: [String: PreviewMedia.CameraLogTags.Record] = [:]
        for file in files where inputFollowsCameraTag(file) {
            stored[file] = await PreviewMedia.CameraLogTags.shared.inspect(URL(fileURLWithPath: file))
        }
        // Keep a tag a decision now overrides, so it is not read again if the decision is reset.
        for file in files where stored[file] == nil { stored[file] = before[file] }
        cameraLogTags = stored.isEmpty ? nil : stored
        return stored != before
    }
}

enum CameraTagIngest {
    /// Prepares the shared cache for commands that resolve defaults for files that may be outside the workspace
    /// (Unify sources, generation references): stored tags first, then the files' current tags.
    static func prepare(_ files: [String], state: WorkspaceState?,
                        beforeRead: (@Sendable (URL) async throws -> Void)? = nil) async {
        state?.seedCameraLogTags()
        let candidates = files.filter { state?.inputFollowsCameraTag($0) ?? GradeEngine.isVideo(URL(fileURLWithPath: $0)) }
        await PreviewMedia.CameraLogTags.shared.inspect(candidates.map { URL(fileURLWithPath: $0) }, beforeRead: beforeRead)
    }
}

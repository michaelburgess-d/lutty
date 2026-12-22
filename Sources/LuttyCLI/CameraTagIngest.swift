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
        MediaPathKind.isVideo(file) && decisions[file] == nil && inheritedDefaults?[file]?.input == nil
    }

    /// Adds the stored tags to the shared cache.
    func seedCameraLogTags() {
        PreviewMedia.CameraLogTags.shared.seed((cameraLogTags ?? [:]).map {
            (source: URL(filePath: $0.key, directoryHint: .notDirectory), record: $0.value)
        })
    }

    /// Makes the tags of the workspace's default-input videos current and stores them; tags of files that left the
    /// workspace are dropped. Returns true when the stored tags changed. A project has nowhere to store them, so it
    /// keeps them in the analysis cache, which a dry run only reads.
    @discardableResult
    mutating func refreshCameraLogTags(dryRun: Bool = false) async -> Bool {
        let before = cameraLogTags ?? [:]
        var stored: [String: PreviewMedia.CameraLogTags.Record] = [:]
        let sources = files.filter { inputFollowsCameraTag($0) }.map {
            (file: $0, url: URL(filePath: $0, directoryHint: .notDirectory))
        }
        seedCameraLogTags()
        if !sources.isEmpty {
            let tags = PreviewMedia.CameraLogTags.shared
            await tags.inspect(sources.map { $0.url }, cache: isProject ? AnalysisCache.shared : nil, readOnly: dryRun)
            for source in sources {
                stored[source.file] = tags.record(for: source.url) ?? .init(profile: nil, revision: nil)
            }
        }
        // Keep a tag a decision now overrides, so it is not read again if the decision is reset.
        for file in files where stored[file] == nil { stored[file] = before[file] }
        cameraLogTags = stored.isEmpty ? nil : stored
        return stored != before
    }
}

extension WorkspaceState {
    /// True when `refreshCameraLogTags` on this state would inspect the same files as it did for `refreshed` and
    /// store the same tags.
    func hasCameraLogTags(of refreshed: WorkspaceState) -> Bool {
        cameraLogTags == refreshed.cameraLogTags && files == refreshed.files
            && files.allSatisfy { inputFollowsCameraTag($0) == refreshed.inputFollowsCameraTag($0) }
    }
}

/// `GradeEngine.isVideo` for a path. Most library files are photos, and building a URL for each costs more than
/// the rest of the check.
enum MediaPathKind {
    static func isVideo(_ path: String) -> Bool {
        guard let dot = path.utf8.lastIndex(of: UInt8(ascii: ".")) else { return false }
        let tail = path[path.utf8.index(after: dot)...]
        guard tail.utf8.count <= 8 else { return false }
        return videoExtensions.contains(tail.lowercased())
            && GradeEngine.isVideo(URL(filePath: path, directoryHint: .notDirectory))
    }

    private static let videoExtensions = MediaFormats.videoExtensions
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

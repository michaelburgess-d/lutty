import Foundation
import LuttyCore

/// What a new project does with the files and folders chosen for it.
public enum NewProjectMedia {
    /// A folder with more than this many files is linked but not put in the project's timeline: nobody wants a reel
    /// of 800 photos they only meant to browse. Files picked one by one are never limited.
    public static func folderLimit(_ kind: ProjectKind) -> Int {
        switch kind {
        case .reel: 60
        case .composite: 12
        case .mediaEdit, .stream: 0
        }
    }

    /// Every file in `urls`, with each folder replaced by the photos and videos in it. A file is listed once.
    public static func files(in urls: [URL], recursive: Bool) -> [URL] {
        var seen: Set<URL> = []
        return urls.flatMap { url -> [URL] in
            let standardized = url.standardizedFileURL
            guard isFolder(standardized) else { return [standardized] }
            return (try? MediaFiles.scan(standardized, recursive: recursive)) ?? []
        }
        .filter { seen.insert($0).inserted }
    }

    public static func isFolder(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    /// The files that go straight into a new Reel or Talk. `fromFolders` came from a chosen folder, `picked` one by one.
    public static func starting(_ kind: ProjectKind, fromFolders: [URL], picked: [URL]) -> Start {
        let picked = picked.filter(MediaFiles.isMedia)
        var fromFolders = fromFolders.filter(MediaFiles.isMedia)
        switch kind {
        case .mediaEdit, .stream:
            return Start(files: [], leftOut: 0)
        case .reel:
            break
        case .composite:
            // A talk is cut from recordings. Photos in the folder stay in the library.
            let videos = fromFolders.filter(GradeEngine.isVideo)
            if !videos.isEmpty { fromFolders = videos }
        }
        guard fromFolders.count <= folderLimit(kind) else { return Start(files: picked, leftOut: fromFolders.count) }
        var seen: Set<URL> = []
        return Start(files: (fromFolders + picked).filter { seen.insert($0).inserted }, leftOut: 0)
    }

    public struct Start: Equatable, Sendable {
        public let files: [URL]
        /// Files in chosen folders that weren't added because there are too many. Nought when all were.
        public let leftOut: Int

        /// Tells the person their folder is there but not in the timeline. Nil when everything was added.
        public func notice(_ kind: ProjectKind) -> String? {
            guard leftOut > 0 else { return nil }
            let place = kind == .composite ? "talk" : "reel"
            return "\(leftOut.formatted()) files are ready below. Choose the ones you want in the \(place)."
        }
    }
}

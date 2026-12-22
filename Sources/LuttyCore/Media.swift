import Foundation

public enum MediaFiles {
    public static let limit = 5_000
    private static let exportFolders: Set<String> = ["lutty export", "export", "export-batch"]

    public static func scan(_ root: URL, recursive: Bool = false) throws -> [URL] {
        let manager = FileManager.default
        guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw LuttyError.message("Open requires a folder.")
        }
        var folders = [root]
        var index = 0
        var files: [URL] = []
        while index < folders.count && files.count < limit {
            try Task.checkCancellation()
            let folder = folders[index]
            index += 1
            let children = try manager.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: .skipsHiddenFiles
            ).map { (url: $0, name: $0.lastPathComponent) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            for (child, name) in children {
                try Task.checkCancellation()
                let values = try child.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
                if values.isDirectory == true, recursive, values.isSymbolicLink != true,
                   !exportFolders.contains(name.lowercased()) {
                    folders.append(child)
                }
                if values.isRegularFile == true && isMedia(child) {
                    files.append(child.standardizedFileURL)
                    if files.count == limit { break }
                }
            }
        }
        return files
    }

    public static func isMedia(_ url: URL) -> Bool {
        GradeEngine.isStill(url) || GradeEngine.isVideo(url)
    }

    public static func input(for url: URL) -> InputProfile {
        ["SLog3-Cine-MovingChart.mp4", "Lavender-SLog3-Cine-Derived.mp4"].contains(url.lastPathComponent)
            ? .slog3Cine : .display
    }
}

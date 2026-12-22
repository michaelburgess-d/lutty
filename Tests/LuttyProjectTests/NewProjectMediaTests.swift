import Foundation
import LuttyCore
import LuttyProject
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct NewProjectMediaTests {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "NewProjectMedia-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.standardizedFileURL
    }

    private func file(_ name: String, in folder: URL) throws -> URL {
        let url = folder.appending(path: name)
        try Data().write(to: url)
        return url.standardizedFileURL
    }

    private func names(_ urls: [URL]) -> [String] { urls.map(\.lastPathComponent) }

    @Test func everyChosenFolderIsRead() throws {
        let first = try folder(), second = try folder()
        defer { for url in [first, second] { try? FileManager.default.removeItem(at: url) } }
        _ = try file("a.mov", in: first)
        let b = try file("b.jpg", in: second)
        _ = try file("notes.txt", in: second)
        let loose = try file("look.cube", in: first)

        let files = NewProjectMedia.files(in: [first, second, b, loose], recursive: false)
        // The chosen style file stays, a file in a chosen folder is listed once, and other kinds in folders are left out.
        #expect(names(files) == ["a.mov", "b.jpg", "look.cube"])
        #expect(NewProjectMedia.isFolder(first) && !NewProjectMedia.isFolder(b))
    }
}

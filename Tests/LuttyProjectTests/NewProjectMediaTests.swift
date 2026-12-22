import Foundation
import LuttyCore
import LuttyProject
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

    @Test func aReelStartsWithTheFolderAndTheFilesPicked() {
        let clips = (0..<3).map { URL(fileURLWithPath: "/shoot/clip\($0).mov") }
        let photo = URL(fileURLWithPath: "/desk/photo.jpg")
        let start = NewProjectMedia.starting(.reel, fromFolders: clips, picked: [photo, clips[0]])
        #expect(start.files == clips + [photo] && start.leftOut == 0)
        #expect(start.notice(.reel) == nil)
    }

    @Test func aHugeFolderIsLinkedButNotPouredIntoTheTimeline() throws {
        let limit = NewProjectMedia.folderLimit(.reel)
        let many = (0...limit).map { URL(fileURLWithPath: "/shoot/\($0).jpg") }
        let picked = URL(fileURLWithPath: "/desk/photo.jpg")
        let start = NewProjectMedia.starting(.reel, fromFolders: many, picked: [picked])
        #expect(start.files == [picked] && start.leftOut == limit + 1)
        #expect(try #require(start.notice(.reel)).contains("reel"))
        // Files picked one by one are all wanted.
        #expect(NewProjectMedia.starting(.reel, fromFolders: [], picked: many).files.count == many.count)
    }

    @Test func aTalkTakesTheRecordingsInAFolder() {
        let video = URL(fileURLWithPath: "/talk/camera.mov"), photo = URL(fileURLWithPath: "/talk/slide.png")
        #expect(NewProjectMedia.starting(.composite, fromFolders: [photo, video], picked: []).files == [video])
        #expect(NewProjectMedia.starting(.composite, fromFolders: [photo], picked: []).files == [photo])
        #expect(NewProjectMedia.starting(.mediaEdit, fromFolders: [video], picked: [photo]).files.isEmpty)
    }
}

import AppKit
import LuttyCamera
import Testing

@Suite("Camera Desk outbox and clipboard", .fastTest, .timeLimit(.minutes(1)))
struct DeskOutboxTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "DeskOutbox-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func picture(in folder: URL, named name: String = "DSC01234.jpg") throws -> URL {
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 36, bitsPerSample: 8,
                                                   samplesPerPixel: 3, hasAlpha: false, isPlanar: false,
                                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let url = folder.appending(path: name)
        try #require(bitmap.representation(using: .jpeg, properties: [:])).write(to: url)
        return url
    }

    @Test("A copied photo is on the clipboard as a file and as an image")
    func clipboard() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try picture(in: folder)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        #expect(DeskClipboard.copy([file], to: pasteboard))
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(urls?.map(\.standardizedFileURL) == [file.standardizedFileURL])
        #expect(try pasteboard.data(forType: .init("public.jpeg")) == Data(contentsOf: file))
        let image = try #require(NSImage(pasteboard: pasteboard))
        #expect(image.representations.first?.pixelsWide == 64)
        #expect(pasteboard.pasteboardItems?.count == 1)
    }

    @Test("Several photos are several files, and a clip has no image data")
    func several() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = folder.appending(path: "C0001.mp4")
        try Data([0, 1, 2]).write(to: clip)
        let files = [try picture(in: folder), try picture(in: folder, named: "DSC01235.jpg"), clip]
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        #expect(DeskClipboard.copy(files, to: pasteboard))
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        #expect(urls?.map(\.lastPathComponent) == files.map(\.lastPathComponent))
        #expect(pasteboard.pasteboardItems?.map { $0.types.contains(.init("public.jpeg")) } == [true, true, false])
        #expect(!DeskClipboard.copy([], to: pasteboard))
    }

    @Test("Outbox folders are private, and only old ones of its own are removed")
    func cleaning() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let outbox = DeskOutbox(root: root)
        let made = try outbox.makeFolder()
        let other = root.appending(path: "Keep me", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let mode = try FileManager.default.attributesOfItem(atPath: made.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)

        outbox.removeOld()
        #expect(FileManager.default.fileExists(atPath: made.path))
        outbox.removeOld(now: Date(timeIntervalSinceNow: DeskOutbox.lifetime + 60))
        #expect(!FileManager.default.fileExists(atPath: made.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }
}

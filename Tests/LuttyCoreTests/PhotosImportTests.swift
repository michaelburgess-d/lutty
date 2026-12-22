import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Test(.fastTest, .timeLimit(.minutes(1))) func photosImportKeepsFileBytesAndNamesAfterTransferEnds() throws {
    let root = temporaryPhotosDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let incoming = root.appending(path: "Picker", directoryHint: .isDirectory)
    let imports = root.appending(path: "Photos Imports", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
    let store = PhotosImportStore(directory: imports)
    for (index, name) in ["Camera Original.ARW", "Clip.MOV", "Portrait.jpeg"].enumerated() {
        let source = incoming.appending(path: name)
        let bytes = Data(repeating: UInt8(index + 1), count: 4 * 1024 * 1024 + 17)
        try bytes.write(to: source)
        let staged = try store.stage(source)
        try FileManager.default.removeItem(at: source)
        let output = try store.publish(staged)
        #expect(output.lastPathComponent == name)
        #expect(try Data(contentsOf: output) == bytes)
    }
}

@Test(.fastTest, .timeLimit(.minutes(1))) func photosImportPublishesConcurrentCollisionsWithoutReplacingFiles() async throws {
    let root = temporaryPhotosDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = PhotosImportStore(directory: root.appending(path: "Imports"))
    let sources = try (0 ..< 4).map { number -> URL in
        let selected = root.appending(path: "\(number)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: selected, withIntermediateDirectories: true)
        let source = selected.appending(path: "IMG_1234.ARW")
        try Data([UInt8(number)]).write(to: source)
        return source
    }
    let outputs = try await withThrowingTaskGroup(of: URL.self) { group in
        for source in sources {
            group.addTask { try store.publish(store.stage(source)) }
        }
        return try await group.reduce(into: [URL]()) { $0.append($1) }
    }
    #expect(Set(outputs.map(\.lastPathComponent)) == ["IMG_1234.ARW", "IMG_1234-1.ARW", "IMG_1234-2.ARW", "IMG_1234-3.ARW"])
    #expect(try Set(outputs.flatMap { try Data(contentsOf: $0) }) == [0, 1, 2, 3])
}

@Test(.fastTest, .timeLimit(.minutes(1))) func photosImportSniffsExtensionlessFilesAndLeavesNoIncompleteOutput() async throws {
    let root = temporaryPhotosDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let picker = root.appending(path: "Photo")
    let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l9sAAAAASUVORK5CYII="))
    try png.write(to: picker)
    let store = PhotosImportStore(directory: root.appending(path: "Imports"))
    let staged = try store.stage(picker)
    let cancelled = Task {
        try? await Task.sleep(for: .milliseconds(50))
        return try store.publish(staged)
    }
    cancelled.cancel()
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    #expect(try FileManager.default.contentsOfDirectory(at: store.directory,
                                                        includingPropertiesForKeys: nil, options: .skipsHiddenFiles).isEmpty)

    let imported = try store.publish(staged)
    #expect(imported.lastPathComponent == "Photo.png")
    #expect(try Data(contentsOf: imported) == png)

    let unsupported = root.appending(path: "Unrecognized.asset")
    try Data([1, 2, 3]).write(to: unsupported)
    #expect(throws: LuttyError.self) { try store.publish(store.stage(unsupported)) }
    #expect(try MediaFiles.scan(store.directory) == [imported])
}

private func temporaryPhotosDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "lutty-photos-test-" + UUID().uuidString,
                                                      directoryHint: .isDirectory)
}

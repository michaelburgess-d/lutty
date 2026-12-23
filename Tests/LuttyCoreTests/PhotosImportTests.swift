import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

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

    // Photos takes its file back once the transfer ends. A cancelled import shows nothing.
    let picker = root.appending(path: "Camera Original.ARW"), bytes = Data((0 ..< 4 * 1024 * 1024 + 17).map { UInt8(truncatingIfNeeded: $0 >> 10) })
    try bytes.write(to: picker)
    let staged = try store.stage(picker)
    try FileManager.default.removeItem(at: picker)
    let cancelled = Task {
        while !Task.isCancelled { await Task.yield() }
        return try store.publish(staged)
    }
    cancelled.cancel()
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    #expect(try Set(MediaFiles.scan(store.directory).map(\.lastPathComponent)) == Set(outputs.map(\.lastPathComponent)))
    let original = try store.publish(staged)
    #expect(original.lastPathComponent == "Camera Original.ARW")
    #expect(try Data(contentsOf: original) == bytes)

    // A file without an extension is named by what it holds, and refused when that is no picture or clip.
    let nameless = root.appending(path: "Photo"), unknown = root.appending(path: "Unrecognized.asset")
    let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l9sAAAAASUVORK5CYII="))
    try png.write(to: nameless)
    try Data([1, 2, 3]).write(to: unknown)
    let named = try store.publish(store.stage(nameless))
    #expect(named.lastPathComponent == "Photo.png")
    #expect(try Data(contentsOf: named) == png)
    #expect(throws: LuttyError.self) { try store.publish(store.stage(unknown)) }
    #expect(try FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil,
                                                        options: .skipsHiddenFiles).count == 6)
}

private func temporaryPhotosDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "lutty-photos-test-" + UUID().uuidString,
                                                      directoryHint: .isDirectory)
}

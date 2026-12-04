import Darwin
import Foundation
import Testing
@testable import LuttyCore

struct UnifyReleaseRecipeTests {
    @Test(.fastTest, .timeLimit(.minutes(1)), arguments: [true, false])
    func secondPublicationRestoresThePairAndPermitsRetry(replacing: Bool) throws {
        let folder = try temporaryRecipe()
        defer { try? FileManager.default.removeItem(at: folder) }
        let previous = UnifyCommit(files: [URL(fileURLWithPath: "/before.jpg")], options: UnifyOptions(style: .noir))
        let updated = UnifyCommit(files: [URL(fileURLWithPath: "/after.jpg")], options: UnifyOptions(style: .memories))
        if replacing { try previous.write(to: folder) }
        let unrelated = folder.appending(path: "keep")
        try Data([42]).write(to: unrelated)
        do {
            try updated.write(to: folder, replacing: replacing) { target in
                if target.lastPathComponent == UnifyCommit.optionsName {
                    throw ExportPublication.error(ENOSPC, at: target)
                }
            }
            Issue.record("The second publication should fail")
        } catch {
            let failure = error as NSError
            #expect(failure.domain == NSPOSIXErrorDomain && failure.code == Int(ENOSPC))
            #expect(failure.userInfo[NSFilePathErrorKey] as? String == folder.appending(path: UnifyCommit.optionsName).path)
        }
        if replacing {
            #expect(try UnifyCommit.read(from: folder) == previous)
        } else {
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["keep"])
        }
        #expect(try Data(contentsOf: unrelated) == Data([42]))
        try updated.write(to: folder, replacing: replacing)
        #expect(try UnifyCommit.read(from: folder) == updated)
    }

    @Test(.fastTest, .timeLimit(.minutes(1)))
    func pendingRecipeRefusesToReadAndKeepsTheOriginalAndUnknownEntries() throws {
        let folder = try temporaryRecipe()
        defer { try? FileManager.default.removeItem(at: folder) }
        let commit = UnifyCommit(files: [URL(fileURLWithPath: "/before.jpg")], options: UnifyOptions())
        try commit.write(to: folder)
        let pending = folder.appending(path: UnifyRecipeTransaction.pending)
        let intruder = pending.appending(path: "keep")
        let target = folder.appending(path: UnifyCommit.filesName)
        let replacement = UnifyCommit(files: [URL(fileURLWithPath: "/after.jpg")], options: UnifyOptions(style: .noir))
        #expect(throws: UnifyRecipeTransaction.Recovery.self) {
            try replacement.write(to: folder, replacing: true) { destination in
                if destination.lastPathComponent == UnifyCommit.optionsName {
                    // Substitute a different inode at the first name while its prior contents are in escrow.
                    try Data("external".utf8).write(to: target, options: .atomic)
                    try Data([42]).write(to: intruder)
                    throw ExportPublication.error(EACCES, at: destination)
                }
            }
        }
        #expect(throws: UnifyRecipeTransaction.Recovery.self) { try UnifyCommit.read(from: folder) }
        #expect(try Data(contentsOf: target) == Data("external".utf8))
        #expect(try Data(contentsOf: intruder) == Data([42]))
        #expect(try Data(contentsOf: pending.appending(path: "previous-files.json")) == commit.encoded().files)
    }

    @Test(.fastTest, .timeLimit(.minutes(1)))
    func anUnknownStagingEntrySurvivesSuccessfulRollback() throws {
        let folder = try temporaryRecipe()
        defer { try? FileManager.default.removeItem(at: folder) }
        let commit = UnifyCommit(files: [URL(fileURLWithPath: "/reel.jpg")], options: UnifyOptions())
        #expect(throws: (any Error).self) {
            try commit.write(to: folder, replacing: false) { destination in
                if destination.lastPathComponent == UnifyCommit.optionsName {
                    let keep = folder.appending(path: UnifyRecipeTransaction.pending).appending(path: "keep")
                    try Data([42]).write(to: keep)
                    throw ExportPublication.error(ENOSPC, at: destination)
                }
            }
        }
        let leftover = try #require(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        #expect(try FileManager.default.contentsOfDirectory(atPath: leftover.path) == ["keep"])
        #expect(try Data(contentsOf: leftover.appending(path: "keep")) == Data([42]))
        try commit.write(to: folder, replacing: false)
        #expect(try UnifyCommit.read(from: folder) == commit)
    }

    @Test(.fastTest, .timeLimit(.minutes(1)))
    func readerOpeningDuringPublicationReceivesOneCompletePair() async throws {
        let folder = try temporaryRecipe()
        defer { try? FileManager.default.removeItem(at: folder) }
        let previous = UnifyCommit(files: [URL(fileURLWithPath: "/before.jpg")], options: UnifyOptions(style: .noir))
        let updated = UnifyCommit(files: [URL(fileURLWithPath: "/after.jpg")], options: UnifyOptions(style: .memories))
        try previous.write(to: folder)
        let (results, reader) = AsyncThrowingStream<UnifyCommit, Error>.makeStream()
        try updated.write(to: folder, replacing: true) { destination in
            guard destination.lastPathComponent == UnifyCommit.optionsName else { return }
            let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY)
            try #require(descriptor >= 0)
            defer { close(descriptor) }
            let lock = flock(descriptor, LOCK_SH | LOCK_NB)
            #expect(lock == -1 && errno == EWOULDBLOCK)
            Task.detached {
                do {
                    reader.yield(try UnifyCommit.read(from: folder))
                    reader.finish()
                } catch {
                    reader.finish(throwing: error)
                }
            }
        }
        var iterator = results.makeAsyncIterator()
        #expect(try await iterator.next() == updated)
        #expect(try await iterator.next() == nil)
    }

    @Test(.fastTest, .timeLimit(.minutes(1)))
    func recipeOpensOnlyObjectsAndResolvesSoundtracks() throws {
        let folder = try temporaryRecipe()
        defer { try? FileManager.default.removeItem(at: folder) }
        let commit = UnifyCommit(files: [URL(fileURLWithPath: "/reel.jpg")], options: UnifyOptions())
        try commit.write(to: folder)
        let options = folder.appending(path: UnifyCommit.optionsName)
        try Data("[]".utf8).write(to: options)
        #expect(throws: LuttyError.self) { try UnifyCommit.read(from: folder) }
        try Data("{}".utf8).write(to: options)
        #expect(try UnifyCommit.read(from: folder) == commit)
        for path in ["music.wav", "~/music.wav"] {
            try JSONSerialization.data(withJSONObject: ["audio": ["soundtrack": path]]).write(to: options)
            let base = path.hasPrefix("~") ? FileManager.default.homeDirectoryForCurrentUser : folder
            #expect(try UnifyCommit.read(from: folder).options.audio.soundtrack?.path == base.appending(path: "music.wav").path)
        }
    }

    private func temporaryRecipe() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }
}

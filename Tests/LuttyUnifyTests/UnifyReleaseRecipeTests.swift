import CoreGraphics
import Darwin
import Dispatch
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore
@testable import LuttyUnify

struct UnifyReleaseRecipeTests {
    @Test(.fastTest, .timeLimit(.minutes(1)), arguments: [true, false], [1, 2, 3])
    func unsupportedExclusiveRenameLeavesOriginalNamesReadable(replacing: Bool, firstUnsupportedCall: Int) throws {
        let folder = try temporaryRecipe()
        defer { try? FileManager.default.removeItem(at: folder) }
        let previous = UnifyCommit(files: [URL(fileURLWithPath: "/before.jpg")], options: UnifyOptions(style: .noir))
        let updated = UnifyCommit(files: [URL(fileURLWithPath: "/after.jpg")], options: UnifyOptions(style: .memories))
        if replacing { try previous.write(to: folder) }
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        let bytes = try before.map { try Data(contentsOf: folder.appending(path: $0)) }
        let identities = before.map { UnifyFileIdentity.regularFile(at: folder.appending(path: $0)) }
        let encoded = try updated.encoded()
        var calls = 0
        #expect(throws: UnifyRecipeTransaction.UnsupportedVolume.self) {
            try UnifyRecipeTransaction.write(
                [(UnifyCommit.filesName, encoded.files), (UnifyCommit.optionsName, encoded.options)],
                in: folder, replacing: replacing,
                rename: { source, name, destination, target in
                    calls += 1
                    if calls >= firstUnsupportedCall { return ENOTSUP }
                    return UnifyRecipeTransaction.renameExclusively(source, name, destination, target)
                },
                beforePublishing: { _ in }
            )
        }
        #expect(calls >= firstUnsupportedCall)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == before)
        #expect(try before.map { try Data(contentsOf: folder.appending(path: $0)) } == bytes)
        #expect(before.map { UnifyFileIdentity.regularFile(at: folder.appending(path: $0)) } == identities)
        if replacing { #expect(try UnifyCommit.read(from: folder) == previous) }
        try updated.write(to: folder, replacing: replacing)
        #expect(try UnifyCommit.read(from: folder) == updated)
    }

    @Test(.fastTest, .timeLimit(.minutes(1)))
    func secondNameCollisionKeepsItsLateOccupant() throws {
        let folder = try temporaryRecipe()
        defer { try? FileManager.default.removeItem(at: folder) }
        let commit = UnifyCommit(files: [URL(fileURLWithPath: "/reel.jpg")], options: UnifyOptions())
        let occupant = Data("external".utf8)
        let options = folder.appending(path: UnifyCommit.optionsName)
        do {
            try commit.write(to: folder, replacing: false) { destination in
                if destination == options { try occupant.write(to: options, options: .withoutOverwriting) }
            }
            Issue.record("A late occupant should cause a collision")
        } catch {
            let failure = error as NSError
            #expect(failure.domain == NSPOSIXErrorDomain && failure.code == Int(EEXIST))
            #expect(failure.userInfo[NSFilePathErrorKey] as? String == options.path)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [UnifyCommit.optionsName])
        #expect(try Data(contentsOf: options) == occupant)
    }

    @Test(.fastTest, .timeLimit(.minutes(1)))
    func nativeRecipeAccessReturnsBusyAndPreservesThePair() throws {
        let folder = try temporaryRecipe()
        defer { try? FileManager.default.removeItem(at: folder) }
        let previous = UnifyCommit(files: [URL(fileURLWithPath: "/before.jpg")], options: UnifyOptions(style: .noir))
        let updated = UnifyCommit(files: [URL(fileURLWithPath: "/after.jpg")], options: UnifyOptions(style: .memories))
        try previous.write(to: folder)
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)

        // Release on a deadline even if a regression turns a prompt operation into a blocking one.
        let release = DispatchSemaphore(value: 0)
        let unlocked = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            _ = release.wait(timeout: .now() + .seconds(2))
            flock(descriptor, LOCK_UN)
            unlocked.signal()
        }
        #expect(throws: UnifyRecipeTransaction.Busy.self) {
            try UnifyCommit.read(from: folder, waitingForLock: false)
        }
        #expect(throws: UnifyRecipeTransaction.Busy.self) {
            try updated.write(to: folder, replacing: true, waitingForLock: false)
        }
        release.signal()
        try #require(unlocked.wait(timeout: .now() + .seconds(3)) == .success)
        #expect(try UnifyCommit.read(from: folder, waitingForLock: false) == previous)
        try updated.write(to: folder, replacing: true, waitingForLock: false)
        #expect(try UnifyCommit.read(from: folder, waitingForLock: false) == updated)
    }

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

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct UnifyReleaseTimelineTests {
    @Test func matchesScanAtOverlapCutGapAndEndAfterDecodeAndRandomSeeks() throws {
        var original = try planWithPhotos(4)
        original.segments[0].duration = 1.25
        original.segments[3].start = 3.5
        let data = try JSONEncoder().encode(original)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["hasOrderedBoundaries"] == nil)
        let decoded = try JSONDecoder().decode(UnifyPlan.self, from: data)
        #expect(decoded == original && decoded.hasOrderedBoundaries)

        var boundary = UnifyTimelineBoundary()
        var previous: Double?
        let times: [Double] = [-1, 0, 1 - 0.5e-9, 1, 1.125, 1.25 - 1e-9, 1.25,
                               2, 3.2, 3.5, 4.5, 8, 0.5, 1.125, 1.25, 2, 4.5]
        for time in times {
            let expected = legacySegments(decoded, at: time)
            #expect(decoded.activeSegments(at: time) == expected)
            #expect(decoded.activeSegments(at: time, cursor: &boundary, previousTime: previous) == expected)
            previous = max(0, time)
        }
        #expect(decoded.activeSegments(at: 1.125).map(\.index) == [0, 1])
        #expect(decoded.activeSegments(at: 2).map(\.index) == [2])
        #expect(decoded.activeSegments(at: 4.5).map(\.index) == [3])

        // An older or externally edited storyboard can have a long overlapping interval or out-of-order starts.
        original.segments[0].duration = 3.8
        original.segments.swapAt(1, 2)
        let unordered = try JSONDecoder().decode(UnifyPlan.self, from: JSONEncoder().encode(original))
        #expect(!unordered.hasOrderedBoundaries)
        for time in times {
            let expected = legacySegments(unordered, at: time)
            #expect(unordered.activeSegments(at: time) == expected)
            #expect(unordered.activeSegments(at: time, cursor: &boundary, previousTime: previous) == expected)
        }
    }

    @Test func watchdogStopsUnreadyInputsAndRestartsOnEachProgressTransition() async throws {
        let epoch = ContinuousClock.now
        let pump = UnifyWriterPump(timeout: .milliseconds(5))
        var time = epoch
        var polls = 0
        do {
            try await pump.run(now: { time }) {
                polls += 1
                time = time.advanced(by: .milliseconds(1))
                return (false, false)
            }
            Issue.record("A permanently unready input should time out")
        } catch {
            #expect(error.localizedDescription.contains("encoder stalled"))
            #expect(polls == 5)
        }

        time = epoch
        polls = 0
        try await pump.run(now: { time }) {
            polls += 1
            time = time.advanced(by: .milliseconds(1))
            return (polls % 4 == 0, polls == 12)
        }
        #expect(polls == 12)
    }

    private func planWithPhotos(_ count: Int) throws -> UnifyPlan {
        var options = UnifyOptions(style: .slideshow)
        options.fps = 30
        options.photoSeconds = 1
        options.transition = .cut
        let items = (0..<count).map {
            UnifyItem(url: URL(fileURLWithPath: "/photo-\($0).jpg"), kind: .photo, width: 64, height: 36)
        }
        return try Unify.plan(items: items, options: options)
    }

    private func legacySegments(_ plan: UnifyPlan, at seconds: Double) -> [UnifyPlan.Segment] {
        let time = max(0, seconds)
        let visible = plan.segments.filter { $0.start <= time + 1e-9 && time < $0.end - 1e-9 }.suffix(2)
        if visible.isEmpty, let last = plan.segments.last(where: { $0.start <= time }) { return [last] }
        return Array(visible)
    }
}

@Suite(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct UnifyReleaseWriterTests {
    @Test func stalledRenderRemovesItsStagingMovie() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "source.png")
        let context = try #require(CGContext(data: nil, width: 64, height: 36, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let writer = try #require(CGImageDestinationCreateWithURL(source as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        try #require(CGImageDestinationFinalize(writer))
        var options = UnifyOptions(style: .slideshow)
        options.draft = true
        options.photoSeconds = 1
        let item = UnifyItem(url: source, kind: .photo, width: 64, height: 36)
        var plan = try Unify.plan(items: [item], options: options)
        plan.width = 64
        plan.height = 36
        let destination = folder.appending(path: "stall.mp4")
        do {
            _ = try await Unify.renderVerified(sources: [UnifySource(url: source)], plan: plan, options: options,
                                               to: destination, pump: UnifyWriterPump(timeout: .milliseconds(10),
                                                                                      permitsInput: false))
            Issue.record("The unready writer should time out")
        } catch {
            #expect(error.localizedDescription.contains("encoder stalled"))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [source.lastPathComponent])
    }
}

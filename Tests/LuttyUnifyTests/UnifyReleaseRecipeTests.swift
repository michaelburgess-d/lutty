import Darwin
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyUnify

/// The two recipe files are saved together or not at all.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct UnifyReleaseRecipeTests {
    /// How saving the recipe fails partway.
    enum Fault: Equatable {
        /// The volume refuses exclusive renames from this one on.
        case unsupportedRename(Int)
        /// The disk is full when the second file is published.
        case diskFull
        /// Another program takes the second name just before it is published.
        case nameTaken
    }

    /// Another program's file can only take a free name, so that one isn't tried when replacing.
    private static let failedSaves: [(replacing: Bool, fault: Fault)] = [(false, .nameTaken)] + [false, true].flatMap { replacing in
        [Fault.unsupportedRename(1), .unsupportedRename(2), .unsupportedRename(3), .diskFull].map { (replacing, $0) }
    }

    @Test(arguments: failedSaves)
    func secondPublicationRestoresThePairAndPermitsRetry(replacing: Bool, fault: Fault) throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let previous = UnifyCommit(files: [URL(fileURLWithPath: "/before.jpg")], options: UnifyOptions(style: .noir))
        let updated = UnifyCommit(files: [URL(fileURLWithPath: "/after.jpg")], options: UnifyOptions(style: .memories))
        if replacing { try previous.write(to: folder) }
        try Data([42]).write(to: folder.appending(path: "keep"))
        func contents() throws -> [String: Data] {
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            return try Dictionary(uniqueKeysWithValues: names.map { ($0, try Data(contentsOf: folder.appending(path: $0))) })
        }
        var expected = try contents()
        let identities = expected.keys.map { UnifyFileIdentity.regularFile(at: folder.appending(path: $0)) }
        let names = Array(expected.keys)
        let options = folder.appending(path: UnifyCommit.optionsName)
        let encoded = try updated.encoded()
        var renames = 0
        let error = try #require(throws: (any Error).self) {
            try UnifyRecipeTransaction.write(
                [(UnifyCommit.filesName, encoded.files), (UnifyCommit.optionsName, encoded.options)],
                in: folder, replacing: replacing,
                rename: { source, name, destination, target in
                    renames += 1
                    if case .unsupportedRename(let first) = fault, renames >= first { return ENOTSUP }
                    return UnifyRecipeTransaction.renameExclusively(source, name, destination, target)
                },
                beforePublishing: { destination in
                    guard destination == options else { return }
                    if fault == .diskFull { throw ExportPublication.error(ENOSPC, at: destination) }
                    if fault == .nameTaken { try Data("external".utf8).write(to: options, options: .withoutOverwriting) }
                }
            )
        }
        switch fault {
        case .unsupportedRename(let first): #expect(error is UnifyRecipeTransaction.UnsupportedVolume && renames >= first)
        case .diskFull, .nameTaken:
            let failure = error as NSError
            #expect(failure.domain == NSPOSIXErrorDomain)
            #expect(failure.code == Int(fault == .diskFull ? ENOSPC : EEXIST))
            #expect(failure.userInfo[NSFilePathErrorKey] as? String == options.path)
        }
        if fault == .nameTaken { expected[UnifyCommit.optionsName] = Data("external".utf8) }
        #expect(try contents() == expected)
        #expect(names.map { UnifyFileIdentity.regularFile(at: folder.appending(path: $0)) } == identities)
        if replacing { #expect(try UnifyCommit.read(from: folder) == previous) }

        if fault == .nameTaken { try FileManager.default.removeItem(at: options) }
        try updated.write(to: folder, replacing: replacing)
        #expect(try UnifyCommit.read(from: folder) == updated)
    }

    @Test func pendingRecipeRefusesToReadAndKeepsTheOriginalAndUnknownEntries() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let commit = UnifyCommit(files: [URL(fileURLWithPath: "/before.jpg")], options: UnifyOptions())
        try commit.write(to: folder)
        let replacement = UnifyCommit(files: [URL(fileURLWithPath: "/after.jpg")], options: UnifyOptions(style: .noir))

        // While another process holds the folder, callers that don't wait are told so.
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        #expect(throws: UnifyRecipeTransaction.Busy.self) {
            try UnifyCommit.read(from: folder, waitingForLock: false)
        }
        #expect(throws: UnifyRecipeTransaction.Busy.self) {
            try replacement.write(to: folder, replacing: true, waitingForLock: false)
        }
        try #require(flock(descriptor, LOCK_UN) == 0)
        #expect(try UnifyCommit.read(from: folder, waitingForLock: false) == commit)

        // A save that failed and was undone sets a file it doesn't know aside. The recipe stays usable.
        let pending = folder.appending(path: UnifyRecipeTransaction.pending)
        let intruder = pending.appending(path: "keep")
        #expect(throws: (any Error).self) {
            try replacement.write(to: folder, replacing: true) { destination in
                guard destination.lastPathComponent == UnifyCommit.optionsName else { return }
                try Data([42]).write(to: intruder)
                throw ExportPublication.error(ENOSPC, at: destination)
            }
        }
        #expect(try UnifyCommit.read(from: folder) == commit)
        let recipe = [UnifyCommit.filesName, UnifyCommit.optionsName]
        let aside = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !recipe.contains($0) }
        try #require(aside.count == 1)
        let leftover = folder.appending(path: aside[0])
        #expect(try FileManager.default.contentsOfDirectory(atPath: leftover.path) == ["keep"])
        #expect(try Data(contentsOf: leftover.appending(path: "keep")) == Data([42]))
        try FileManager.default.removeItem(at: leftover)

        // One that can't be undone, because the first name now holds another file, stops reading until it is sorted out.
        let target = folder.appending(path: UnifyCommit.filesName)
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
            let expected = scannedSegments(decoded, at: time)
            #expect(decoded.activeSegments(at: time) == expected)
            #expect(decoded.activeSegments(at: time, cursor: &boundary, previousTime: previous) == expected)
            previous = max(0, time)
        }
        #expect(decoded.activeSegments(at: 1.125).map(\.index) == [0, 1])
        #expect(decoded.activeSegments(at: 2).map(\.index) == [2])
        #expect(decoded.activeSegments(at: 4.5).map(\.index) == [3])

        // An edited storyboard can have a long overlapping interval or out-of-order starts.
        original.segments[0].duration = 3.8
        original.segments.swapAt(1, 2)
        let unordered = try JSONDecoder().decode(UnifyPlan.self, from: JSONEncoder().encode(original))
        #expect(!unordered.hasOrderedBoundaries)
        for time in times {
            let expected = scannedSegments(unordered, at: time)
            #expect(unordered.activeSegments(at: time) == expected)
            #expect(unordered.activeSegments(at: time, cursor: &boundary, previousTime: previous) == expected)
        }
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

    /// What is on screen, found by looking at every segment.
    private func scannedSegments(_ plan: UnifyPlan, at seconds: Double) -> [UnifyPlan.Segment] {
        let time = max(0, seconds)
        let visible = plan.segments.filter { $0.start <= time + 1e-9 && time < $0.end - 1e-9 }.suffix(2)
        if visible.isEmpty, let last = plan.segments.last(where: { $0.start <= time }) { return [last] }
        return Array(visible)
    }
}

@Suite(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct UnifyReleaseWriterTests {
    @Test func stalledRenderRemovesItsStagingMovie() async throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "source.png")
        try ImageTestFixture.writeSolidPNG(to: source, width: 64, height: 36, rgba: (0, 0, 0, 255))
        let options = draftOptions()
        let item = UnifyItem(url: source, kind: .photo, width: 64, height: 36)
        let plan = try Unify.plan(items: [item], options: options).tiny
        let destination = folder.appending(path: "stall.mp4")
        let stalled = try await #require(throws: (any Error).self) {
            try await Unify.renderVerified(sources: [UnifySource(url: source)], plan: plan, options: options,
                                           to: destination, pump: UnifyWriterPump(timeout: .milliseconds(10),
                                                                                  permitsInput: false))
        }
        #expect(stalled.localizedDescription.contains("encoder stalled"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [source.lastPathComponent])

        // The limit counts from the last progress, so a slow encoder that still moves is left alone.
        let pump = UnifyWriterPump(timeout: .milliseconds(5))
        for moves in [false, true] {
            var time = ContinuousClock.now
            var polls = 0
            func run() async throws {
                try await pump.run(now: { time }) {
                    polls += 1
                    time = time.advanced(by: .milliseconds(1))
                    return (moves && polls % 4 == 0, moves && polls == 12)
                }
            }
            if moves {
                try await run()
                #expect(polls == 12)
            } else {
                let error = try await #require(throws: (any Error).self) { try await run() }
                #expect(error.localizedDescription.contains("encoder stalled") && polls == 5)
            }
        }
    }
}

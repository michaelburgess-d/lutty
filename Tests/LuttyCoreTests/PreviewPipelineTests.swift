import CoreImage
import CoreMedia
import CryptoKit
import Foundation
import os
import Testing
@testable import LuttyCore

/// Shared RAW previews, poster turns, remembered segments and the full preview folder. No media is decoded.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct PreviewPipelineTests {
    private struct DevelopFailure: Error {}

    private final class Developer: Sendable {
        private let calls = OSAllocatedUnfairLock(initialState: [String]())

        var names: [String] { calls.withLock { $0 } }

        /// Records the call and returns how many there have been.
        func record(_ url: URL) -> Int {
            calls.withLock {
                $0.append(url.lastPathComponent)
                return $0.count
            }
        }

        /// A picture that weighs 800 bytes in the store.
        static let picture = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 10, height: 10))
    }

    private func withFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyPreviewPipeline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try body(folder)
    }

    private func file(_ name: String, in folder: URL) throws -> URL {
        let url = folder.appending(path: name)
        try Data(name.utf8).write(to: url)
        return url
    }

    // MARK: RAW previews

    @Test func rawPreviewsKeepTheLimitAndAtLeastTwoEntries() throws {
        try withFolder { folder in
            let files = try ["a.arw", "b.arw", "c.arw", "d.arw"].map { try file($0, in: folder) }
            let engine = GradeEngine()
            func developed(byteLimit: Int, order: [Int]) throws -> [String] {
                let developer = Developer()
                let store = RawPreviewStore(byteLimit: byteLimit) { url, _, _, _ in
                    _ = developer.record(url)
                    return Developer.picture
                }
                for index in order { _ = try store.openStill(files[index], using: engine) }
                return developer.names
            }
            // Three pictures fit. Reading A again keeps it, so D replaces B.
            #expect(try developed(byteLimit: 2_400, order: [0, 1, 2, 0, 3, 0, 2, 1])
                    == ["a.arw", "b.arw", "c.arw", "d.arw", "b.arw"])
            #expect(try developed(byteLimit: 1, order: [0, 1, 0, 1, 2, 1, 0])
                    == ["a.arw", "b.arw", "c.arw", "a.arw"])
        }
    }

    @Test func rawPreviewsAreKeyedByFileAndDevelopSettings() throws {
        try withFolder { folder in
            let raw = try file("a.arw", in: folder)
            let still = try file("a.jpg", in: folder)
            let engine = GradeEngine()
            let developer = Developer()
            let store = RawPreviewStore(byteLimit: 1 << 20) { url, _, _, _ in
                _ = developer.record(url)
                return Developer.picture
            }
            for _ in 0..<2 {
                _ = try store.openStill(raw, using: engine)
                _ = try store.openStill(raw, using: engine, lensCorrection: false)
                _ = try store.openStill(raw, using: engine, input: .cameraRaw)
            }
            #expect(developer.names.count == 3)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)],
                                                  ofItemAtPath: raw.path)
            _ = try store.openStill(raw, using: engine)
            #expect(developer.names.count == 4)
            store.clear()
            _ = try store.openStill(raw, using: engine)
            #expect(developer.names.count == 5)
            // Other stills are opened every time, as before.
            for _ in 0..<2 { _ = try store.openStill(still, using: engine) }
            #expect(developer.names.count == 7)
        }
    }

    @Test func simultaneousRequestsShareOneDevelopment() throws {
        try withFolder { folder in
            let raw = try file("a.arw", in: folder)
            let engine = GradeEngine()
            let developer = Developer()
            let store = RawPreviewStore(byteLimit: 1 << 20) { url, _, _, _ in
                _ = developer.record(url)
                Thread.sleep(forTimeInterval: 0.05)
                return Developer.picture
            }
            let opened = OSAllocatedUnfairLock(initialState: 0)
            DispatchQueue.concurrentPerform(iterations: 4) { _ in
                if (try? store.openStill(raw, using: engine)) != nil { opened.withLock { $0 += 1 } }
            }
            let openedCount = opened.withLock { $0 }
            #expect(openedCount == 4)
            #expect(developer.names == ["a.arw"])
        }
    }

    @Test func aFailedDevelopmentHandsOverToItsWaiter() throws {
        try withFolder { folder in
            let raw = try file("a.arw", in: folder)
            let engine = GradeEngine()
            let developer = Developer()
            let started = DispatchSemaphore(value: 0)
            let store = RawPreviewStore(byteLimit: 1 << 20) { url, _, _, _ in
                guard developer.record(url) == 1 else { return Developer.picture }
                started.signal()
                Thread.sleep(forTimeInterval: 0.05)
                throw DevelopFailure()
            }
            let ownerFailed = OSAllocatedUnfairLock(initialState: false)
            let owner = DispatchGroup()
            DispatchQueue.global().async(group: owner) {
                do { _ = try store.openStill(raw, using: engine) } catch { ownerFailed.withLock { $0 = true } }
            }
            started.wait()
            #expect(try store.openStill(raw, using: engine).extent == Developer.picture.extent)
            owner.wait()
            let failed = ownerFailed.withLock { $0 }
            #expect(failed)
            #expect(developer.names.count == 2)
        }
    }

    // MARK: Poster turns

    @MainActor private final class Places {
        var free = 0
        var asked = 0
        var order: [Int] = []

        func claim() -> Bool {
            asked += 1
            guard free > 0 else { return false }
            free -= 1
            return true
        }
    }

    @MainActor @Test func turnsAreGivenInOrderAndCancelledWaitersLeave() async {
        let queue = TurnQueue()
        let places = Places()
        var tasks: [Task<Bool, Never>] = []
        for index in 0..<4 {
            tasks.append(Task { @MainActor in
                let started = await queue.wait { places.claim() }
                if started { places.order.append(index) }
                return started
            })
            while places.asked <= index { await Task.yield() }
        }
        tasks[1].cancel()
        #expect(await tasks[1].value == false)
        places.free = 1
        queue.advance()
        #expect(await tasks[0].value)
        #expect(places.order == [0])
        places.free = 2
        queue.advance()
        #expect(await tasks[2].value)
        #expect(await tasks[3].value)
        #expect(places.order == [0, 2, 3])
        places.free = 1
        let startedAtOnce = await queue.wait { places.claim() }
        #expect(startedAtOnce)
        #expect(places.free == 0)
    }

    // MARK: Timeline loads

    @MainActor @Test func aPreparedLoadIsSharedAndReportsWhenItFinished() async throws {
        let load = SharedAsyncLoad<Int>()
        #expect(!load.isFinished)
        load.prepare { 1 }
        load.prepare { 2 }
        #expect(load.isLoaded)
        #expect(try await load.value { 3 } == 1)
        #expect(load.isFinished)
        load.reset()
        #expect(!load.isFinished)
        #expect(try await load.value { 4 } == 4)
    }

    @Test func recentSegmentsNeedTheSameFileAndTimeline() throws {
        try withFolder { folder in
            let length = CMTime(value: 10, timescale: 1)
            var edited = TimelineEdits()
            _ = edited.split(at: CMTime(value: 4, timescale: 1), sourceDuration: length)
            let segments = edited.segments(sourceDuration: length)
            let files = try (0..<9).compactMap { index in
                UnifyFileFingerprint.resolved(try file("\(index).mov", in: folder))
            }
            try #require(files.count == 9)
            var recent = RecentExactSegments()
            for file in files.prefix(8) { recent.insert(segments, of: file, for: edited) }
            #expect(recent.segments(of: files[0], for: edited) == segments)
            #expect(recent.segments(of: files[0], for: TimelineEdits()) == nil)
            #expect(recent.segments(of: files[8], for: edited) == nil)
            // A ninth clip replaces the least recently used one, which is no longer the first.
            recent.insert(segments, of: files[8], for: edited)
            #expect(recent.segments(of: files[0], for: edited) == segments)
            #expect(recent.segments(of: files[1], for: edited) == nil)
            #expect(recent.segments(of: files[8], for: edited) == segments)
        }
    }

    // MARK: Preview folder

    @Test func previewFileNamesAreUnchanged() throws {
        try withFolder { folder in
            let source = try file("source", in: folder)
            let directory = folder.appending(path: "cache")
            try PreviewCache(directory: directory, byteLimit: 1_000)
                .put(Data([1]), for: PreviewCache.Key(source: source, variant: "v", longEdge: 10, time: 1.5))
            let url = source.resolvingSymlinksInPath().standardizedFileURL
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let modified = try #require(attributes[.modificationDate] as? Date)
            let values = [url.path,
                          try #require(attributes[.systemNumber] as? NSNumber).stringValue,
                          try #require(attributes[.systemFileNumber] as? NSNumber).stringValue,
                          try #require(attributes[.size] as? NSNumber).stringValue,
                          String(modified.timeIntervalSinceReferenceDate), "v", "10", "1.5"]
            let expected = SHA256.hash(data: try JSONEncoder().encode(values))
                .map { String(format: "%02x", $0) }.joined() + ".preview"
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains(expected))
        }
    }

    @Test func aFullLargePreviewFolderMakesRoomForSeveralWrites() throws {
        try withFolder { folder in
            let source = try file("source", in: folder)
            let cache = PreviewCache(directory: folder.appending(path: "cache"), byteLimit: 2_600)
            func add(_ index: Int) throws {
                try cache.put(Data(repeating: 1, count: 10),
                              for: PreviewCache.Key(source: source, variant: "\(index)", longEdge: 10))
            }
            for index in 0..<260 { try add(index) }
            #expect(try cache.stats().bytes == 2_600)
            try add(260)
            #expect(try cache.stats().bytes == 2_340)
            try add(261)
            #expect(try cache.stats().bytes == 2_350)
        }
    }

    // MARK: Prewarm

    @Test func prewarmGradesRenderAndKeepTheirRetouchStrokes() {
        let grades = GradeEngine.prewarmGrades()
        #expect(grades.count == 6)
        #expect(grades.last?.retouchOperations.count == 2)
        for grade in grades { GradeEngine().prewarm(grade) }
    }
}

import Foundation
@testable import LuttyCamera
import os
import LuttyFoundationTestSupport
import Testing

private let progress: @Sendable (Double) -> Void = { _ in }

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1)))
struct CameraRollTests {
    // MARK: A mounted card

    @Test("A card lists photos and clips newest first, with only what the files say")
    func volume() async throws {
        let card = try CardFixture()
        defer { card.remove() }
        try card.jpeg("DSC00001.JPG", "2026:12:22 10:00:00", stars: .element(5))
        try card.raw("DSC00001.ARW", "2026:12:22 10:00:00")
        try card.jpeg("DSC00002.JPG", "2026:12:22 10:00:05", stars: .attribute(3))
        try card.raw("DSC00003.ARW", "2026:12:22 11:00:00", stars: .element(4))
        try card.clip("C0001.MP4", "2026-12-22T10:30:00", isSLog3: true)
        try card.clip("C0002.MP4", "2026-12-22T10:40:00", isMarked: true, hasSidecar: false)
        // None of these is a picture of its own.
        try card.jpeg("._DSC00001.JPG", nil)
        try card.write(Data(count: 10), "C0001T01.JPG", card.root.appending(path: "PRIVATE/M4ROOT/THMBNL"), nil)
        try card.write(Data(count: 10), "C0001S03.MP4", card.root.appending(path: "PRIVATE/M4ROOT/SUB"), nil)
        try card.write(Data(count: 10), "notes.txt", card.dcim, nil)

        let items = try await all(VolumeRoll(volume: card.root))
        #expect(items.map(\.name) == ["DSC00003", "C0002", "C0001", "DSC00002", "DSC00001"])
        let pair = try #require(items.last)
        #expect(pair.hasRAW && pair.hasJPEG && pair.rating == 5 && pair.kind == .photo && !pair.isProtected)
        #expect(pair.taken.description == "2026-12-22T10:00:00" && pair.id == "DSC00001-\(pair.taken.milliseconds / 1000)")
        #expect(items[3].rating == 3 && !items[3].hasRAW)
        #expect(items[0].rating == 4 && !items[0].hasJPEG)
        #expect(items[2].isSLog3 && !items[2].hasShotMarks)
        #expect(!items[1].isSLog3 && items[1].hasShotMarks)
    }

    @Test("Two shots with one name are two items, and a JPEG without tags is still listed")
    func names() async throws {
        let card = try CardFixture()
        defer { card.remove() }
        // The counter went round after 9999: the same names an hour later, in the next folder and in this one.
        let next = card.root.appending(path: "DCIM/101MSDCF")
        try FileManager.default.createDirectory(at: next, withIntermediateDirectories: true)
        try card.jpeg("DSC00001.JPG", "2026:12:22 10:00:00")
        try card.jpeg("DSC00001.JPG", "2026:12:22 11:00:00", in: next)
        try card.raw("DSC00002.ARW", "2026:12:22 10:00:00", stars: .element(2))
        try card.jpeg("DSC00002.JPG", "2026:12:22 11:00:00")
        let date = try #require(CardFixture.date("2026:12:22 09:00:00"))
        try card.jpeg("DSC00003.JPG", nil, modified: date)
        try card.write(Data("not a picture".utf8), "DSC00004.JPG", card.dcim, date)

        let roll = VolumeRoll(volume: card.root), items = try await all(roll)
        #expect(items.filter { $0.name == "DSC00001" }.count == 2 && Set(items.map(\.id)).count == 6)
        let raw = try #require(items.first { $0.name == "DSC00002" && $0.hasRAW })
        #expect(!raw.hasJPEG && raw.rating == 2 && raw.taken.description.hasSuffix("10:00:00"))
        #expect(items.contains { $0.name == "DSC00003" && $0.taken == CameraClock(fileDate: date) })
        await #expect(throws: CameraError.card("DSC00004.JPG cannot be shown.")) {
            _ = try await roll.preview(try #require(items.first { $0.name == "DSC00004" }), .tile)
        }
    }

    @Test("A large card arrives in batches, each a complete list so far, and can be cancelled")
    func batches() async throws {
        let card = try CardFixture()
        defer { card.remove() }
        let photo = try Data(contentsOf: card.jpeg("DSC10000.JPG", "2026:12:22 10:00:00"))
        for index in 1..<200 { try card.write(photo, "DSC\(10_000 + index).JPG", card.dcim, Date(timeIntervalSince1970: 1_797_900_000 + Double(index))) }
        var counts: [Int] = []
        for try await items in VolumeRoll(volume: card.root).items() {
            counts.append(items.count)
            #expect(items == items.sorted { ($0.taken, $0.name) > ($1.taken, $1.name) })
        }
        #expect(counts.last == 200)
        let task = Task { try await all(VolumeRoll(volume: card.root)) }
        task.cancel()
        _ = await task.result
    }

    @Test("An empty card is an empty list. A missing or closed one is an error")
    func problems() async throws {
        let card = try CardFixture()
        defer { card.remove() }
        #expect(try await all(VolumeRoll(volume: card.root)).isEmpty)
        try FileManager.default.removeItem(at: card.root.appending(path: "DCIM"))
        try card.clip("C0001.MP4", "2026-12-22T10:30:00")
        #expect(try await all(VolumeRoll(volume: card.root)).map(\.name) == ["C0001"])

        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: card.clips.path)
        await #expect(throws: CameraError.card(CardAccess.notAllowed)) { _ = try await all(VolumeRoll(volume: card.root)) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: card.clips.path)

        let roll = VolumeRoll(volume: card.root), item = try #require(try await all(roll).first)
        card.remove()
        await #expect(throws: CameraError.card(CardAccess.removed)) { _ = try await all(VolumeRoll(volume: card.root)) }
        await #expect(throws: CameraError.self) { _ = try await roll.files(item, .quick, progress: progress) }
        await #expect(throws: CameraError.self) { _ = try await roll.preview(item, .screen) }
    }

    @Test("A folder is listed by one caller at a time, and a list counts only when two in a row agree")
    func listing() throws {
        let card = try CardFixture()
        defer { card.remove() }
        for index in 0..<5 { try card.write(Data([1]), "DSC0000\(index).JPG", card.dcim, nil) }
        // The exFAT driver fails, or leaves files out, when a folder is listed twice at once.
        let busy = OSAllocatedUnfairLock(initialState: 0), overlaps = OSAllocatedUnfairLock(initialState: 0)
        let counts = OSAllocatedUnfairLock(initialState: [Int]())
        DispatchQueue.concurrentPerform(iterations: 12) { _ in
            let found = try? CardFolder.entries(card.dcim, on: card.root) { path throws(CardFolder.Failure) in
                let isAlone = busy.withLock { $0 += 1; return $0 == 1 }
                defer { busy.withLock { $0 -= 1 } }
                if !isAlone { overlaps.withLock { $0 += 1 } }
                usleep(500)
                return try CardFolder.names(path)
            }
            counts.withLock { $0.append(found?.count ?? -1) }
        }
        #expect(overlaps.withLock { $0 } == 0 && counts.withLock { $0 } == Array(repeating: 5, count: 12))

        // Another program is listing it too: a short list, an error, and then the truth.
        let whole = try CardFolder.names(card.dcim.path)
        var answers: [Result<[String], CardFolder.Failure>] = [.success(["DSC00001.JPG"]), .failure(.init(code: EIO)), .success(whole), .success(whole)]
        #expect(try CardFolder.entries(card.dcim, on: card.root) { _ throws(CardFolder.Failure) in try answers.removeFirst().get() }.count == 5)
        #expect(answers.isEmpty)
        #expect(throws: CameraError.card(CardAccess.removed)) {
            try CardFolder.entries(card.dcim, on: card.root) { _ throws(CardFolder.Failure) in throw .init(code: EIO) }
        }
        var turn = 0
        #expect(throws: CameraError.card("The card's folder keeps changing. Try again in a moment.")) {
            try CardFolder.entries(card.dcim, on: card.root) { _ throws(CardFolder.Failure) in
                turn += 1
                return ["\(turn).JPG"]
            }
        }
    }

    @Test("Files of a card are used in place, and copies are checked and never overwrite")
    func copies() async throws {
        let card = try CardFixture(), out = try CardFixture()
        defer { card.remove(); out.remove() }
        let photo = try card.jpeg("DSC00001.JPG", "2026:12:22 10:00:00"), raw = try card.raw("DSC00001.ARW", "2026:12:22 10:00:00")
        let folder = out.dcim
        let roll = VolumeRoll(volume: card.root), item = try #require(try await all(roll).first)
        #expect(try await roll.files(item, .quick, progress: progress).map(\.lastPathComponent) == ["DSC00001.JPG"])
        #expect(try await roll.files(item, .best, progress: progress).map(\.lastPathComponent) == ["DSC00001.ARW"])

        let fractions = OSAllocatedUnfairLock(initialState: [Double]())
        try Data("mine".utf8).write(to: folder.appending(path: "DSC00001.JPG"))
        // Another roll object knows the item too, as after a reconnect.
        let copied = try await VolumeRoll(volume: card.root).copy(item, .all, into: folder) { value in fractions.withLock { $0.append(value) } }
        #expect(Set(copied.map(\.lastPathComponent)) == ["DSC00001 (2).JPG", "DSC00001.ARW"])
        #expect(try Data(contentsOf: folder.appending(path: "DSC00001.JPG")) == Data("mine".utf8))
        #expect(try Data(contentsOf: folder.appending(path: "DSC00001 (2).JPG")) == Data(contentsOf: photo))
        #expect(try Data(contentsOf: folder.appending(path: "DSC00001.ARW")) == Data(contentsOf: raw))
        #expect(fractions.withLock { $0.last == 1 && $0 == $0.sorted() })
        #expect(try await roll.copy(item, .all, into: folder, progress: progress) == copied)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3)

        // The first import of a day has no folder yet.
        let day = out.root.appending(path: "Lutty/2026-12-22")
        #expect(try await roll.copy(item, .quick, into: day, progress: progress) == [day.appending(path: "DSC00001.JPG")])

        // A protected picture is marked on the card, and its copy is an ordinary file.
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: raw.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: raw.path) }
        #expect(try await all(roll).first?.isProtected == true)
        await #expect(throws: CameraError.self) {
            _ = try await roll.files(RollItem(id: "DSC09999-1", name: "DSC09999", kind: .photo, taken: .init(milliseconds: 0)), .quick, progress: progress)
        }
    }

    // MARK: A camera

    private func withRoll(_ card: CardFixture, limit: UInt64 = 1 << 30,
                          _ body: (RemoteRoll, SimulatedCamera, CameraSession, RollFileCache) async throws -> Void) async throws {
        let camera = SimulatedCamera { SimulatedCamera.stock(from: card.root) }
        let session = CameraSession(connector: SimulatedConnector(camera), reconnects: false)
        let cache = RollFileCache(root: card.root.appending(path: "cache"), limit: limit)
        do {
            try await session.open(timeout: .seconds(2))
            try await body(RemoteRoll(session: session, cache: cache), camera, session, cache)
            await session.close()
        } catch {
            await session.close()
            throw error
        }
    }

    @Test("A picture has the same ID and facts through the camera and through its card")
    func sameItems() async throws {
        let card = try CardFixture()
        defer { card.remove() }
        try card.jpeg("DSC00001.JPG", "2026:12:22 10:00:00", fraction: "916", stars: .element(5))
        try card.raw("DSC00001.ARW", "2026:12:22 10:00:00")
        try card.jpeg("DSC00002.JPG", "2026:12:23 00:00:01", fraction: "004")
        try card.clip("C0001.MP4", "2026-12-23T08:00:00", isSLog3: true)
        try card.clip("C0002.MP4", "2026-12-23T09:00:00", isMarked: true)
        let mounted = try await all(VolumeRoll(volume: card.root))
        try await withRoll(card) { roll, _, _, _ in
            var lists: [[RollItem]] = []
            for try await items in roll.items() { lists.append(items) }
            #expect(lists.last == mounted && mounted.count == 4)
            #expect(lists.last?.map(\.hasShotMarks) == [true, false, false, false])
        }
    }
}

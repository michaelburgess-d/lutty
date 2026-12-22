import Foundation
@testable import LuttyCamera
import os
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

    @Test("Previews come from inside the file and turn upright")
    func previews() async throws {
        let card = try CardFixture()
        defer { card.remove() }
        try card.jpeg("DSC00001.JPG", "2026:12:22 10:00:00", orientation: 8)
        try card.raw("DSC00002.ARW", "2026:12:22 10:01:00", orientation: 6)
        try card.jpeg("DSC00003.JPG", "2026:12:22 10:02:00", orientation: 6, hasPreview: false)
        let roll = VolumeRoll(volume: card.root)
        for item in try await all(roll) {
            let screen = describe(try await roll.preview(item, .screen)), tile = describe(try await roll.preview(item, .tile))
            // The third has none inside, so it is made from the photo, already turned.
            if item.name == "DSC00003" { #expect(screen == (64, 96, 1)) } else {
                #expect(screen == (48, 32, item.name == "DSC00001" ? 8 : 6))
                #expect(tile == (32, 48, 1))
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

    @Test("Damaged headers never crash the reader")
    func damage() throws {
        let card = try CardFixture()
        defer { card.remove() }
        let files = [try card.jpeg("A.JPG", "2026:12:22 10:00:00", stars: .element(5)), try card.raw("B.ARW", "2026:12:22 10:00:00", stars: .element(5))]
        var random = SystemRandomNumberGenerator()
        for file in files {
            let whole = try Data(contentsOf: file)
            #expect(try PhotoHeader(CardFileReader(file)).rating == 5)
            for round in 0..<300 {
                var bytes = whole.prefix(round % 3 == 0 ? Int.random(in: 0..<600, using: &random) : whole.count)
                for _ in 0..<8 where !bytes.isEmpty {
                    bytes[Int.random(in: 0..<min(400, bytes.count), using: &random)] = UInt8.random(in: 0...255, using: &random)
                }
                let url = try card.write(Data(bytes), "broken", card.dcim, nil)
                _ = try? PhotoHeader(CardFileReader(url))
                _ = try? CardPreview.screen(photo: url)
                _ = try? ClipHeader.read(clip: url, sidecar: nil)
            }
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

    @Test("Files from the camera go into the cache once, and copies can use them after the cable is pulled")
    func remoteFiles() async throws {
        let card = try CardFixture(), out = try CardFixture()
        defer { card.remove(); out.remove() }
        let photo = try card.jpeg("DSC00001.JPG", "2026:12:22 10:00:00")
        try card.raw("DSC00001.ARW", "2026:12:22 10:00:00")
        try await withRoll(card) { roll, camera, session, cache in
            // No listing first: the item is found on its day.
            let item = try #require(try await all(VolumeRoll(volume: card.root)).first)
            async let one = roll.files(item, .quick, progress: progress)
            async let two = roll.files(item, .quick, progress: progress)
            let files = try await [one, two]
            #expect(files[0] == files[1] && files[0].first?.path.hasPrefix(cache.root.path) == true)
            #expect(try Data(contentsOf: try #require(files[0].first)) == Data(contentsOf: photo))
            #expect(await camera.log.count { $0.operation == .readFile } == 1)
            let day = out.root.appending(path: "Lutty/2026-12-22")
            #expect(try await roll.copy(item, .best, into: day, progress: progress) == [day.appending(path: "DSC00001.ARW")])
            let mode = try FileManager.default.attributesOfItem(atPath: files[0][0].deletingLastPathComponent().path)[.posixPermissions] as? Int
            #expect(mode == 0o700)

            await camera.unplug()
            #expect(try await roll.copy(item, .quick, into: out.dcim, progress: progress).map(\.lastPathComponent) == ["DSC00001.JPG"])
            await #expect(throws: CameraError.self) { _ = try await roll.files(item, .best, progress: progress) }
            _ = session
        }
    }

    @Test("A cable pulled during a copy is an error, and nothing half done has a real name")
    func pulledCable() async throws {
        let card = try CardFixture(), out = try CardFixture()
        defer { card.remove(); out.remove() }
        try card.write(Data(count: 7 << 20), "DSC00001.ARW", card.dcim, CardFixture.date("2026:12:22 10:00:00"))
        try await withRoll(card) { roll, camera, _, _ in
            let item = try #require(try await all(roll).first)
            // Three reads look for an identical file only when one is there, so these are all the file's own.
            await camera.inject { $0.unplugAfterReads = 1 }
            await #expect(throws: CameraError.disconnected) { _ = try await roll.copy(item, .best, into: out.dcim, progress: progress) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: out.dcim.path).allSatisfy { $0.hasPrefix(".") })
        }
    }

    @Test("Camera thumbnails lose their black bars, and each preview is fetched once")
    func remotePreviews() async throws {
        let card = try CardFixture()
        defer { card.remove() }
        try card.jpeg("DSC00001.JPG", "2026:12:22 10:00:00")
        try await withRoll(card) { roll, camera, _, _ in
            let item = try #require(try await all(roll).first)
            #expect(describe(try await roll.preview(item, .screen)).width == 48)
            for _ in 0..<3 { _ = try await roll.preview(item, .tile) }
            #expect(await camera.log.count { $0.operation == .previewImage } == 2)
        }
        let boxed = describe(CardPreview.withoutBars(CardFixture.picture(width: 160, height: 120), width: 7008, height: 4672))
        #expect(boxed == (160, 106, 1))
        let clip = describe(CardPreview.withoutBars(CardFixture.picture(width: 160, height: 120), width: 1920, height: 1080))
        #expect(clip == (160, 90, 1))
    }

    @Test("The cache stays within its limit and keeps what was used last")
    func cacheLimit() async throws {
        let card = try CardFixture()
        defer { card.remove() }
        let cache = RollFileCache(root: card.root.appending(path: "cache"), limit: 250)
        var folders: [URL] = []
        for name in ["old", "../../escape", "new"] {
            let url = try await cache.file(name, name: "a.jpg", size: 100) { folder in
                let url = folder.appending(path: "a.jpg")
                try Data(count: 100).write(to: url)
                return url
            }
            #expect(url.path.hasPrefix(cache.root.path) && !url.path.contains(".."))
            folders.append(url.deletingLastPathComponent())
        }
        // Dated only now, because each new file trims the cache.
        for (index, folder) in folders.enumerated() {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(index) * 100 - 5_000)],
                                                  ofItemAtPath: folder.path)
        }
        cache.trim(now: Date(timeIntervalSinceNow: -4_900))
        #expect(cache.existing("old", name: "a.jpg", size: 100) != nil, "Just used")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -5_000)],
                                              ofItemAtPath: cache.root.appending(path: "old").path)
        cache.trim()
        #expect(cache.existing("old", name: "a.jpg", size: 100) == nil)
        #expect(cache.existing("new", name: "a.jpg", size: 100) != nil && cache.existing("new", name: "a.jpg", size: 99) == nil)
    }

    // MARK: Waiting and remembering

    @Test("Large previews go first, and a cancelled one never runs")
    func gate() async throws {
        let gate = PreviewGate(slots: 1), order = OSAllocatedUnfairLock(initialState: [String]())
        let hold = AsyncStream<Void>.makeStream()
        let first = Task { try await gate.run(.tile) { for await _ in hold.stream { break } } }
        try await Task.sleep(for: .milliseconds(30))
        func add(_ name: String, _ size: RollPreview) async throws -> Task<Void, any Error> {
            let task = Task { try await gate.run(size) { order.withLock { $0.append(name) } } }
            try await Task.sleep(for: .milliseconds(10))
            return task
        }
        let one = try await add("tile 1", .tile), gone = try await add("gone", .screen), two = try await add("tile 2", .tile)
        let large = try await add("screen", .screen)
        gone.cancel()
        await #expect(throws: CancellationError.self) { try await gone.value }
        hold.continuation.yield()
        for task in [first, one, two, large] { try await task.value }
        #expect(order.withLock { $0 } == ["screen", "tile 1", "tile 2"])
        // The slot is free again.
        try await gate.run(.tile) {}
    }

    @Test("History survives a restart, a damaged file and a cancelled task, and stays small")
    func history() async throws {
        let card = try CardFixture()
        defer { card.remove() }
        let file = card.root.appending(path: "state/history.json")
        func item(_ id: String) -> RollItem { RollItem(id: id, name: id, kind: .photo, taken: .init(milliseconds: 0)) }
        let store = RollHistoryStore(file: file, limit: 3)
        #expect(await store.isNew([item("a"), item("b")]) == ["a", "b"])
        await store.markHandled(["a", "b", "a"])
        // The app and the command line each have their own store on one file.
        let other = RollHistoryStore(file: file, limit: 3)
        #expect(await other.isNew([item("a"), item("c")]) == ["c"])
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await other.markHandled(["c"])
        }
        await cancelled.value
        await store.markHandled(["a", "d"])
        #expect(await store.isNew(["a", "b", "c", "d"].map(item)) == ["b"], "The oldest goes first")
        try Data("{".utf8).write(to: file)
        #expect(await store.isNew([item("a")]) == ["a"])
        await store.markHandled(["a"])
        #expect(await other.isNew([item("a")]).isEmpty)
    }

    @Test("A pretend camera keeps out of the person's own folders")
    func pretendFolders() {
        let own = URL(filePath: "/own")
        #expect(CameraFolders.base("LUTTY_STATE_DIR", or: own, environment: [:]).path() == "/own/Lutty")
        #expect(!CameraFolders.base("LUTTY_STATE_DIR", or: own, environment: ["LUTTY_CAMERA": "simulated"]).path().hasPrefix("/own"))
        #expect(CameraFolders.base("LUTTY_STATE_DIR", or: own, environment: ["LUTTY_CAMERA": "simulated", "LUTTY_STATE_DIR": "/named"]).path() == "/named")
    }
}

import Foundation
@testable import LuttyCamera
import os
import LuttyFoundationTestSupport
import Testing

private let progress: @Sendable (Double) -> Void = { _ in }

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1)))
struct CameraRollTests {
    // MARK: A mounted card

    @Test("Only removable, local volumes with the format and folders of a Sony card count")
    func volumes() throws {
        let path = URL(filePath: "/Volumes/Untitled/")
        func description(removable: Bool = true, ejectable: Bool = true, network: Bool = false, format: String? = "exfat", path: URL?) -> [String: Any] {
            var all: [String: Any] = ["DAMediaRemovable": removable, "DAMediaEjectable": ejectable, "DAVolumeNetwork": network]
            all["DAVolumePath"] = path
            all["DAVolumeKind"] = format
            return all
        }
        #expect(CardVolumeSource.candidate(description(path: path)) == path)
        #expect(CardVolumeSource.candidate(description(removable: false, path: path)) == path)
        #expect(CardVolumeSource.candidate(description(removable: false, ejectable: false, path: path)) == nil)
        #expect(CardVolumeSource.candidate(description(network: true, path: path)) == nil)
        #expect(CardVolumeSource.candidate(description(path: nil)) == nil)
        // Backup disks are never looked into, so macOS does not ask about them.
        #expect(CardVolumeSource.candidate(description(format: "msdos", path: path)) == path)
        for format in ["apfs", "hfs", "ntfs", nil] { #expect(CardVolumeSource.candidate(description(format: format, path: path)) == nil) }

        let card = try CardFixture()
        defer { card.remove() }
        #expect(CardVolumeSource.looksLikeCard(card.root))
        try FileManager.default.removeItem(at: card.root.appending(path: "DCIM"))
        #expect(CardVolumeSource.looksLikeCard(card.root))
        try FileManager.default.removeItem(at: card.root.appending(path: "PRIVATE"))
        // What the camera's own small volume looks like.
        try Data().write(to: card.root.appending(path: "LICENSE"))
        #expect(!CardVolumeSource.looksLikeCard(card.root) && !CardVolumeSource.looksLikeCard(card.root, isCamera: true))
        // Other makers' cards, whose RAW files Lutty would leave behind.
        for folder in ["100CANON", "100NIKON", "101_PANA", "MSDCF", "1000MSDCF"] {
            try FileManager.default.createDirectory(at: card.root.appending(path: "DCIM/\(folder)"), withIntermediateDirectories: true)
        }
        #expect(!CardVolumeSource.looksLikeCard(card.root))
        try FileManager.default.createDirectory(at: card.root.appending(path: "DCIM/101MSDCF"), withIntermediateDirectories: true)
        #expect(CardVolumeSource.looksLikeCard(card.root))
        // Before the person allowed removable volumes, only the camera itself says what it is.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: card.root.path)
        #expect(!CardVolumeSource.looksLikeCard(card.root) && CardVolumeSource.looksLikeCard(card.root, isCamera: true))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: card.root.path)

        #expect(CardMaker.usbDevice(vendor: 0x054C, productID: nil, sonyProductName: "ILCE-7CM2") == .init(maker: .sony, name: "Sony A7C II"))
        #expect(CardMaker.usbDevice(vendor: 0x054C, productID: nil, sonyProductName: "ILCE-7M4") == .init(maker: .sony, name: "Sony ILCE-7M4"))
        #expect(CardMaker.usbDevice(vendor: 0x054C, productID: nil, sonyProductName: "MRW-G2") == nil)
        #expect(CardMaker.usbDevice(vendor: 0x05E3, productID: 0x0749, sonyProductName: "USB3.0 Card Reader") == nil)
        #expect(CardMaker.usbDevice(vendor: nil, productID: nil, sonyProductName: nil) == nil)
        // DJI is identified only by vendor and product numbers; any product string is ignored so a serial number can never leak.
        let fakeSerial = "INVENTEDSERIAL99"
        let avata = CardMaker.usbDevice(vendor: 0x2CA3, productID: 0x0020, sonyProductName: fakeSerial)
        #expect(avata == .init(maker: .dji, name: "DJI Avata 2") && !(avata?.name.contains(fakeSerial) ?? false))
        let otherDJI = CardMaker.usbDevice(vendor: 0x2CA3, productID: 0x0099, sonyProductName: fakeSerial)
        #expect(otherDJI == .init(maker: .dji, name: "DJI drone") && !(otherDJI?.name.contains(fakeSerial) ?? false))
        #expect(CardMaker.usbDevice(vendor: 0x2CA3, productID: nil) == .init(maker: .dji, name: "DJI drone"))

        // DJI folder recognition: DCIM/DJI_NNN only; bad digit counts and other makers stay refused.
        let drone = FileManager.default.temporaryDirectory.appending(path: "lutty-dji-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: drone) }
        for bad in ["DJI_01", "DJI_0001", "DJI_ABC", "100GOPRO"] {
            try FileManager.default.createDirectory(at: drone.appending(path: "DCIM/\(bad)"), withIntermediateDirectories: true)
        }
        #expect(CardMaker.recognise(drone) == nil)
        try FileManager.default.createDirectory(at: drone.appending(path: "DCIM/DJI_001"), withIntermediateDirectories: true)
        #expect(CardMaker.recognise(drone) == .dji && CardMaker.dji.readerName == "DJI drone")

        // Two volumes on one USB device join into one presence; an empty volume does not hide the other; losing one keeps the other.
        let volA = URL(filePath: "/Volumes/Untitled/"), volB = URL(filePath: "/Volumes/Untitled 1/")
        let joined = CardVolumeSource.group([
            .init(mount: 1, groupKey: "usb-10-1", url: volA, name: "DJI Avata 2", maker: .dji, locationID: 10, isCard: true),
            .init(mount: 2, groupKey: "usb-10-1", url: volB, name: "DJI Avata 2", maker: .dji, locationID: 10, isCard: true),
        ])
        #expect(joined == [FoundCamera(key: "usb-10-1", name: "DJI Avata 2", link: .storage([volA, volB]), capabilities: .dji)])
        let oneEmpty = CardVolumeSource.group([
            .init(mount: 1, groupKey: "usb-10-1", url: volA, name: "DJI Avata 2", maker: .dji, locationID: 10, isCard: false),
            .init(mount: 2, groupKey: "usb-10-1", url: volB, name: "DJI Avata 2", maker: .dji, locationID: 10, isCard: true),
        ])
        #expect(oneEmpty == [FoundCamera(key: "usb-10-1", name: "DJI Avata 2", link: .storage([volB]), capabilities: .dji)])
        #expect(StreamingCameraSource.isSony(maker: "Sony", model: "UVC"))
        #expect(StreamingCameraSource.isSony(maker: "Generic", model: "UVC Camera VendorID_1356 ProductID_1"))
        #expect(!StreamingCameraSource.isSony(maker: "DJI", model: "UVC Camera VendorID_11427 ProductID_32"))
    }

    @Test("A card lists every photo and clip newest first, with only what the files say, and keeps shots that share a name apart")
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

        // The counter went round after 9999: the same names an hour later, in the next folder and in this one.
        let full = try CardFixture()
        defer { full.remove() }
        let next = full.root.appending(path: "DCIM/101MSDCF")
        try FileManager.default.createDirectory(at: next, withIntermediateDirectories: true)
        let photo = try full.jpeg("DSC00001.JPG", "2026:12:22 10:00:00")
        try full.jpeg("DSC00001.JPG", "2026:12:22 11:00:00", in: next)
        try full.raw("DSC00002.ARW", "2026:12:22 10:00:00", stars: .element(2))
        try full.jpeg("DSC00002.JPG", "2026:12:22 11:00:00")
        let date = try #require(CardFixture.date("2026:12:22 09:00:00"))
        try full.jpeg("DSC00003.JPG", nil, modified: date)
        try full.write(Data("not a picture".utf8), "DSC00004.JPG", full.dcim, date)
        // More than the first batch of 64. Each list is in order as far as it goes.
        for index in 0..<94 {
            try full.write(try Data(contentsOf: photo), "DSC\(10_000 + index).JPG", full.dcim, date.addingTimeInterval(Double(index)))
        }
        let roll = VolumeRoll(volume: full.root)
        var found: [RollItem] = []
        for try await items in roll.items() {
            #expect(items == items.sorted { ($0.taken, $0.name) > ($1.taken, $1.name) })
            found = items
        }
        #expect(found.count == 100 && Set(found.map(\.id)).count == 100 && found.filter { $0.name == "DSC00001" }.count == 2)
        let raw = try #require(found.first { $0.name == "DSC00002" && $0.hasRAW })
        #expect(!raw.hasJPEG && raw.rating == 2 && raw.taken.description.hasSuffix("10:00:00"))
        #expect(found.contains { $0.name == "DSC00003" && $0.taken == CameraClock(fileDate: date) })
        await #expect(throws: CameraError.card("DSC00004.JPG cannot be shown.")) {
            _ = try await roll.preview(try #require(found.first { $0.name == "DSC00004" }), .tile)
        }

        // DJI flights: embedded covr JPEG, .LRF fallback, UTC mvhd timestamp (not filename), damaged MP4 bounded failure, and .LRF never listed or copied.
        let djiRoot = FileManager.default.temporaryDirectory.appending(path: "lutty-dji-mp4-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: djiRoot) }
        let djiDir = djiRoot.appending(path: "DCIM/DJI_001", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: djiDir, withIntermediateDirectories: true)
        let coverA = CardFixture.picture(width: 64, height: 36)
        let coverB = CardFixture.picture(width: 48, height: 32)
        let utcA = Date(timeIntervalSince1970: 1_798_207_200) // 2026-12-25 14:00:00 UTC
        let utcB = Date(timeIntervalSince1970: 1_798_210_800) // 2026-12-25 15:00:00 UTC
        let wrongFileDate = Date(timeIntervalSince1970: 1_798_100_000)
        // Clip 1: wrong date in filename & mtime, valid UTC creation_time & covr JPEG inside MP4, plus a companion .LRF.
        let clip1URL = djiDir.appending(path: "DJI_20261225060000_0001_D.MP4")
        try CardFixture.mp4(createdUTC: utcA, durationSeconds: 270, cover: coverA).write(to: clip1URL)
        try FileManager.default.setAttributes([.modificationDate: wrongFileDate], ofItemAtPath: clip1URL.path)
        let lrf1URL = djiDir.appending(path: "DJI_20261225060000_0001_D.LRF")
        try CardFixture.mp4(createdUTC: utcA, durationSeconds: 270, cover: coverB).write(to: lrf1URL)
        // Clip 2: MP4 without covr, valid companion .LRF with covr (QuickTime meta variant).
        let clip2URL = djiDir.appending(path: "DJI_20261225070000_0002_D.MP4")
        try CardFixture.mp4(createdUTC: utcB, durationSeconds: 45, cover: nil).write(to: clip2URL)
        let lrf2URL = djiDir.appending(path: "DJI_20261225070000_0002_D.LRF")
        try CardFixture.mp4(createdUTC: utcB, durationSeconds: 45, cover: coverB, quickTimeMeta: true).write(to: lrf2URL)
        // Clip 3: damaged/half-written MP4 with bogus box length and no .LRF -> listed with file date, preview fails cleanly.
        let clip3URL = djiDir.appending(path: "DJI_20261225080000_0003_D.MP4")
        try (CardFixture.big(0xFFFF_FFFF, 4) + Data("moov".utf8) + Data(repeating: 0xAA, count: 64)).write(to: clip3URL)
        try FileManager.default.setAttributes([.modificationDate: wrongFileDate], ofItemAtPath: clip3URL.path)
        // Orphan .LRF with no matching MP4 -> must never be listed or counted.
        try CardFixture.mp4(createdUTC: utcB, durationSeconds: 10, cover: coverB).write(to: djiDir.appending(path: "DJI_ORPHAN.LRF"))

        let djiRoll = VolumeRoll(volume: djiRoot)
        let djiItems = try await all(djiRoll)
        #expect(djiItems.count == 3)
        #expect(djiItems.map(\.name) == ["DJI_20261225070000_0002_D", "DJI_20261225060000_0001_D", "DJI_20261225080000_0003_D"])
        let item2 = djiItems[0], item1 = djiItems[1], item3 = djiItems[2]
        #expect(item1.taken == CameraClock(photoDate: utcA) && item1.durationSeconds == 270)
        #expect(item2.taken == CameraClock(photoDate: utcB) && item2.durationSeconds == 45)
        #expect(item3.taken == CameraClock(fileDate: wrongFileDate) && item3.durationSeconds == nil)
        // Size counts only the MP4, never the .LRF.
        #expect(item1.bytes == UInt64(try Data(contentsOf: clip1URL).count))
        // Preview uses MP4 covr first, else .LRF covr, and fails cleanly on a damaged MP4.
        #expect(try await djiRoll.preview(item1, .screen) == coverA)
        #expect(try await !djiRoll.preview(item1, .tile).isEmpty)
        #expect(try await djiRoll.preview(item2, .screen) == coverB)
        await #expect(throws: CameraError.card("DJI_20261225080000_0003_D.MP4 has no preview.")) {
            _ = try await djiRoll.preview(item3, .screen)
        }
        // Copying copies only the MP4, never the .LRF.
        let djiOut = djiRoot.appending(path: "copied", directoryHint: .isDirectory)
        let copiedDJI = try await djiRoll.copy(item1, .all, into: djiOut, progress: progress)
        #expect(copiedDJI.map(\.lastPathComponent) == ["DJI_20261225060000_0001_D.MP4"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: djiOut.path) == ["DJI_20261225060000_0001_D.MP4"])

        // DJI still photos ignore XMP camera star ratings (hasCameraStars == false).
        try card.jpeg("DJI_20261225090000_0004_D.JPG", "2026:12:25 16:00:00", stars: .element(5), in: djiDir)
        let djiStill = try #require(try await all(VolumeRoll(volume: djiRoot)).first { $0.name == "DJI_20261225090000_0004_D" })
        #expect(djiStill.kind == .photo && djiStill.rating == 0)

        // MP4Header: DST-aware local conversion, mvhd v1 + 64-bit box (size32 == 1), unknown/corrupt duration sentinels, and readCover: false.
        let zurich = try #require(TimeZone(identifier: "Europe/Zurich"))
        let summerUTC = Date(timeIntervalSince1970: 1_784_124_000) // 2026-07-15 14:00:00 UTC -> 16:00:00 CEST
        let winterHeader = MP4Header(try CardFileReader(clip1URL), zone: zurich)
        #expect(winterHeader.taken?.description == "2026-12-25T15:00:00" && winterHeader.durationSeconds == 270 && winterHeader.cover != nil)
        let v1URL = djiRoot.appending(path: "v1-extended.MP4")
        try CardFixture.mp4(createdUTC: summerUTC, durationSeconds: 90, cover: coverA, version: 1, extendedMoov: true).write(to: v1URL)
        let v1Header = MP4Header(try CardFileReader(v1URL), zone: zurich)
        #expect(v1Header.taken?.description == "2026-07-15T16:00:00" && v1Header.durationSeconds == 90 && v1Header.cover != nil)
        let noCoverHeader = MP4Header(try CardFileReader(v1URL), zone: zurich, readCover: false)
        #expect(noCoverHeader.taken?.description == "2026-07-15T16:00:00" && noCoverHeader.durationSeconds == 90 && noCoverHeader.cover == nil)
        for (name, version, rawDuration) in [
            ("sentinel-v0.MP4", UInt8(0), UInt64(UInt32.max)),
            ("sentinel-v1.MP4", UInt8(1), UInt64.max),
            ("huge-v1.MP4", UInt8(1), UInt64(1_000_000_000_000)),
        ] {
            let url = djiRoot.appending(path: name)
            try CardFixture.mp4(createdUTC: utcA, version: version, timescale: 1, rawDuration: rawDuration).write(to: url)
            let header = MP4Header(try CardFileReader(url), zone: zurich)
            #expect(header.taken?.description == "2026-12-25T15:00:00" && header.durationSeconds == nil)
        }
    }

    @Test("A list is never short without an error: one caller lists at a time, two lists in a row must agree, and a missing card is no empty card")
    func listing() async throws {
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

        let other = try CardFixture()
        defer { other.remove() }
        #expect(try await all(VolumeRoll(volume: other.root)).isEmpty)
        try FileManager.default.removeItem(at: other.root.appending(path: "DCIM"))
        try other.clip("C0001.MP4", "2026-12-22T10:30:00")
        let roll = VolumeRoll(volume: other.root)
        #expect(try await all(roll).map(\.name) == ["C0001"])
        let item = try #require(try await all(roll).first)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: other.clips.path)
        await #expect(throws: CameraError.card(CardAccess.notAllowed)) { _ = try await all(VolumeRoll(volume: other.root)) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: other.clips.path)
        other.remove()
        await #expect(throws: CameraError.card(CardAccess.removed)) { _ = try await all(VolumeRoll(volume: other.root)) }
        await #expect(throws: CameraError.self) { _ = try await roll.files(item, .quick, progress: progress) }
        await #expect(throws: CameraError.self) { _ = try await roll.preview(item, .screen) }

        // Two DJI volumes: same filename on both stays separate, an empty volume never hides the other, and losing one keeps the other working.
        let root2 = FileManager.default.temporaryDirectory.appending(path: "lutty-dji-pair-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root2) }
        let internalVol = root2.appending(path: "internal", directoryHint: .isDirectory)
        let sdVol = root2.appending(path: "sd", directoryHint: .isDirectory)
        let emptyVol = root2.appending(path: "empty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: internalVol.appending(path: "DCIM/DJI_001"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sdVol.appending(path: "DCIM/DJI_001"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: emptyVol.appending(path: "DCIM/DJI_001"), withIntermediateDirectories: true)
        let sameDate = try #require(CardFixture.date("2026:12:25 10:00:00"))
        let internalClip = internalVol.appending(path: "DCIM/DJI_001/DJI_20261225100000_0001_D.MP4")
        let sdClip = sdVol.appending(path: "DCIM/DJI_001/DJI_20261225100000_0001_D.MP4")
        try Data(repeating: 0x11, count: 512).write(to: internalClip)
        try Data(repeating: 0x22, count: 1024).write(to: sdClip)
        try FileManager.default.setAttributes([.modificationDate: sameDate], ofItemAtPath: internalClip.path)
        try FileManager.default.setAttributes([.modificationDate: sameDate], ofItemAtPath: sdClip.path)

        let dualRoll = VolumeRoll(volumes: [internalVol, sdVol])
        let dualItems = try await all(dualRoll)
        #expect(dualItems.count == 2 && Set(dualItems.map(\.id)).count == 2 && Set(dualItems.map(\.bytes)) == [512, 1024])
        let fromEmptyAndSD = try await all(VolumeRoll(volumes: [emptyVol, sdVol]))
        #expect(fromEmptyAndSD.count == 1 && fromEmptyAndSD[0].bytes == 1024)
        // If one volume disappears mid-listing (between groups() and read()), its items are discarded and the remaining volume keeps its ID.
        let sdItem = try #require(dualItems.first { $0.bytes == 1024 })
        let midGroups = try dualRoll.groups()
        try FileManager.default.removeItem(at: internalVol)
        let midRead = try dualRoll.read(midGroups)
        #expect(midRead.map(\.item) == [sdItem])
        let remaining = try await all(dualRoll)
        #expect(remaining == [sdItem])
        let copyDir = root2.appending(path: "out", directoryHint: .isDirectory)
        let copiedSD = try await dualRoll.copy(sdItem, .all, into: copyDir, progress: progress)
        #expect(copiedSD.count == 1)
        let copiedBytes = try Data(contentsOf: #require(copiedSD.first))
        #expect(copiedBytes == Data(repeating: 0x22, count: 1024))
        // If both disappear, listing fails instead of claiming an empty card.
        try FileManager.default.removeItem(at: sdVol)
        await #expect(throws: CameraError.card(CardAccess.removed)) { _ = try await all(dualRoll) }

        // A two-volume Sony roll never adds a volume tag: Sony photos keep their canonical ID, and exact collisions suffix `#2`.
        let sonyA = try CardFixture(), sonyB = try CardFixture()
        defer { sonyA.remove(); sonyB.remove() }
        try sonyA.jpeg("DSC00001.JPG", "2026:12:22 10:00:00")
        try sonyB.jpeg("DSC00001.JPG", "2026:12:22 10:00:00")
        try sonyB.jpeg("DSC00002.JPG", "2026:12:22 10:05:00")
        let singleSony = try await all(VolumeRoll(volume: sonyA.root))
        let dualSonyRoll = VolumeRoll(volumes: [sonyA.root, sonyB.root])
        let dualSony = try await all(dualSonyRoll)
        let expected1 = try #require(singleSony.first).id
        let expected2 = RollItem.id(name: "DSC00002", taken: try #require(dualSony.first { $0.name == "DSC00002" }).taken)
        #expect(Set(dualSony.map(\.id)) == [expected1, "\(expected1)#2", expected2])
        // cardEntries() assigns the same `#2` ID to the same file as items(), and volumeTag ignores trailing slashes.
        let dualSonyEntries = try await VolumeRoll(volumes: [sonyA.root, sonyB.root]).cardEntries()
        let item2 = try #require(dualSony.first { $0.id == "\(expected1)#2" })
        let entry2 = try #require(dualSonyEntries.first { $0.item.id == "\(expected1)#2" })
        #expect(try await dualSonyRoll.files(item2, .quick, progress: progress) == entry2.files.map(\.url))
        #expect(VolumeRoll.volumeTag(for: sonyA.root) == VolumeRoll.volumeTag(for: URL(fileURLWithPath: sonyA.root.path)))
        // Remote Shoot wins over a mounted card and returns without waiting for grace.
        let mixedWatcher = SimulatedWatcher(found: [
            FoundCamera(key: "card", name: "DJI drone", link: .storage([sonyA.root]), capabilities: .dji),
            FoundCamera(key: "cam", name: "Sony A7C II", link: .remote, capabilities: .sony),
        ])
        let mixedFound = await mixedWatcher.found(within: .seconds(5), grace: .seconds(5), stopEarly: { $0.contains { $0.link == .remote } })
        #expect(DeskArrivals.best(mixedFound)?.link == .remote)
        // Same-volume DJI collisions keep their volume tag on the suffixed ID.
        var djiIndex = RollIndex<Int>()
        let sampleClock = CameraClock(milliseconds: 1_798_207_200_000)
        let taggedID = "\(RollItem.id(name: "DJI_0001", taken: sampleClock))-abcd1234"
        let taggedItem = RollItem(id: taggedID, name: "DJI_0001", kind: .clip, taken: sampleClock)
        djiIndex.add([(taggedItem, 1), (taggedItem, 2)])
        #expect(Set(djiIndex.items.map(\.id)) == [taggedID, "\(taggedID)#2"])

        // Per-process temp folders: accept only exact prefixes + plain positive PIDs, skip living processes and symlinks.
        #expect(ProcessTempFolder.parsePID(of: "lutty-simulated-camera-123") == 123)
        #expect(ProcessTempFolder.parsePID(of: "LuttyPretendCamera-456") == 456)
        for bad in ["lutty-simulated-camera-0", "lutty-simulated-camera--5", "lutty-simulated-camera-+5",
                    "lutty-simulated-camera-0123", "lutty-simulated-camera-12a", "lutty-simulated-camera-",
                    "lutty-simulated-iphone-123", "other-123"] {
            #expect(ProcessTempFolder.parsePID(of: bad) == nil)
        }
        #expect(!ProcessTempFolder.isProcessGone(getpid()) && !ProcessTempFolder.isProcessGone(0) && !ProcessTempFolder.isProcessGone(-1))

        let tempBase = FileManager.default.temporaryDirectory.appending(path: "lutty-temp-sweep-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempBase) }
        try FileManager.default.createDirectory(at: tempBase, withIntermediateDirectories: true)
        let staleA = tempBase.appending(path: "lutty-simulated-camera-90001", directoryHint: .isDirectory)
        let staleB = tempBase.appending(path: "LuttyPretendCamera-90002", directoryHint: .isDirectory)
        let aliveOther = tempBase.appending(path: "lutty-simulated-camera-90003", directoryHint: .isDirectory)
        let unrelated = tempBase.appending(path: "other-90001", directoryHint: .isDirectory)
        let realTarget = tempBase.appending(path: "keep-target", directoryHint: .isDirectory)
        for dir in [staleA, staleB, aliveOther, unrelated, realTarget] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let symlinkEntry = tempBase.appending(path: "lutty-simulated-camera-90004")
        try FileManager.default.createSymbolicLink(at: symlinkEntry, withDestinationURL: realTarget)

        ProcessTempFolder.cleanStale(in: tempBase) { pid in pid != 90003 }
        #expect(!FileManager.default.fileExists(atPath: staleA.path))
        #expect(!FileManager.default.fileExists(atPath: staleB.path))
        #expect(FileManager.default.fileExists(atPath: aliveOther.path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
        #expect(FileManager.default.fileExists(atPath: realTarget.path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: symlinkEntry.path)) != nil)
        #expect(!ProcessTempFolder.isRealDirectory(symlinkEntry.path))
        #expect(!ProcessTempFolder.isRealDirectory(symlinkEntry.path + "/"))
        let pidSymlinkBase = tempBase.appending(path: "pid-link", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: pidSymlinkBase, withIntermediateDirectories: true)
        let pidSymlink = pidSymlinkBase.appending(path: "\(ProcessTempFolder.simulatedCameraPrefix)\(getpid())")
        try FileManager.default.createSymbolicLink(at: pidSymlink, withDestinationURL: realTarget)
        _ = ProcessTempFolder.folder(prefix: ProcessTempFolder.simulatedCameraPrefix, in: pidSymlinkBase)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: pidSymlink.path)) != nil)
        #expect(FileManager.default.fileExists(atPath: realTarget.path))

        let own1 = ProcessTempFolder.folder(prefix: ProcessTempFolder.simulatedCameraPrefix, in: tempBase)
        let own2 = ProcessTempFolder.folder(prefix: ProcessTempFolder.simulatedCameraPrefix, in: tempBase)
        #expect(own1 == own2 && FileManager.default.fileExists(atPath: own1.path))
    }

    @Test("Files of a card are used in place, copies are checked and never overwrite, and the card stays as it was")
    func copies() async throws {
        let card = try CardFixture(), out = try CardFixture()
        defer { card.remove(); out.remove() }
        let photo = try card.jpeg("DSC00001.JPG", "2026:12:22 10:00:00"), raw = try card.raw("DSC00001.ARW", "2026:12:22 10:00:00")
        try card.clip("C0001.MP4", "2026-12-22T09:00:00")
        let folder = out.dcim, before = try card.contents()
        let roll = VolumeRoll(volume: card.root), item = try #require(try await all(roll).first)
        #expect(try await roll.files(item, .quick, progress: progress).map(\.lastPathComponent) == ["DSC00001.JPG"])
        #expect(try await roll.files(item, .best, progress: progress).map(\.lastPathComponent) == ["DSC00001.ARW"])

        let fractions = OSAllocatedUnfairLock(initialState: [Double]())
        try Data("mine".utf8).write(to: folder.appending(path: "DSC00001.JPG"))
        // Another roll object knows the item too, as after a reconnect.
        let copied = try await VolumeRoll(volume: card.root).copy(item, .all, into: folder) { value in fractions.withLock { $0.append(value) } }
        #expect(Set(copied.map(\.lastPathComponent)) == ["DSC00001 (2).JPG", "DSC00001.ARW"])
        let observation = try await CaptureManifest.imported(item, files: copied)
        #expect(observation.frames.first?.files == copied.map(\.lastPathComponent))
        #expect(observation.frames.first?.motion == nil)
        #expect(observation.missing.contains("tracking") && observation.missing.contains("motion"))
        #expect(try Data(contentsOf: folder.appending(path: "DSC00001.JPG")) == Data("mine".utf8))
        #expect(try Data(contentsOf: folder.appending(path: "DSC00001 (2).JPG")) == Data(contentsOf: photo))
        #expect(try Data(contentsOf: folder.appending(path: "DSC00001.ARW")) == Data(contentsOf: raw))
        #expect(fractions.withLock { $0.last == 1 && $0 == $0.sorted() })
        #expect(try await roll.copy(item, .all, into: folder, progress: progress) == copied)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3)

        // The first import of a day has no folder yet.
        let day = out.root.appending(path: "Lutty/2026-12-22")
        #expect(try await roll.copy(item, .quick, into: day, progress: progress) == [day.appending(path: "DSC00001.JPG")])

        // Fetched ahead, a picture can be copied after the camera is gone, and only what fits is fetched.
        let cache = RollFileCache(root: out.root.appending(path: "cache"), limit: 1 << 30)
        let ahead = VolumeRoll(volume: card.root, cache: cache)
        #expect(try await !VolumeRoll(volume: card.root, cache: RollFileCache(root: out.root.appending(path: "full"), limit: 1)).fetchAhead(item, keeping: []))
        let clip = try #require(try await all(ahead).first { $0.kind == .clip })
        #expect(try await ahead.fetchAhead(item, keeping: [item.id]))
        #expect(cache.existing(item.id, name: "DSC00001.ARW", size: UInt64(try Data(contentsOf: raw).count)) != nil)
        #expect(try card.contents() == before)
        let hidden = card.root.appendingPathExtension("away"), later = out.root.appending(path: "later")
        try FileManager.default.moveItem(at: card.root, to: hidden)
        #expect(Set(try await ahead.copy(item, .all, into: later, progress: progress).map(\.lastPathComponent)) == ["DSC00001.JPG", "DSC00001.ARW"])
        await #expect(throws: CameraError.self) { _ = try await ahead.copy(clip, .all, into: later, progress: progress) }
        try FileManager.default.moveItem(at: hidden, to: card.root)
        #expect(try Data(contentsOf: later.appending(path: "DSC00001.ARW")) == Data(contentsOf: raw))

        // A protected picture is marked on the card, and its copy is an ordinary file.
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: raw.path)
        defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: raw.path) }
        #expect(try await all(roll).first?.isProtected == true)
        await #expect(throws: CameraError.self) {
            _ = try await roll.files(RollItem(id: "DSC09999-1", name: "DSC09999", kind: .photo, taken: .init(milliseconds: 0)), .quick, progress: progress)
        }
    }

    // MARK: A camera

    @Test("A picture has the same ID and facts through the camera, through its card and once received")
    func sameItems() async throws {
        let card = try CardFixture()
        defer { card.remove() }
        let photo = try card.jpeg("DSC00001.JPG", "2026:12:22 10:00:00", fraction: "916", stars: .element(5))
        try card.raw("DSC00001.ARW", "2026:12:22 10:00:00")
        try card.jpeg("DSC00002.JPG", "2026:12:23 00:00:01", fraction: "004")
        try card.clip("C0001.MP4", "2026-12-23T08:00:00", isSLog3: true)
        try card.clip("C0002.MP4", "2026-12-23T09:00:00", isMarked: true)
        let mounted = try await all(VolumeRoll(volume: card.root))
        #expect(mounted.count == 4 && mounted.map(\.hasShotMarks) == [true, false, false, false])

        let camera = SimulatedCamera { SimulatedCamera.stock(from: card.root) }
        let session = CameraSession(connector: SimulatedConnector(camera), reconnects: false)
        try await session.open(timeout: .seconds(2))
        let remote = try? await all(RemoteRoll(session: session, cache: RollFileCache(root: card.root.appending(path: "cache"))))
        await session.close()
        #expect(remote == mounted)

        // The second file of that name gets a number from Lutty, which is no part of the camera's name.
        let copy = card.root.appending(path: "DSC00001 (2).JPG")
        try FileManager.default.copyItem(at: photo, to: copy)
        for file in [photo, copy] {
            let item = try #require(RollItem(received: file))
            #expect(item.id == mounted.last?.id && item.rating == 5)
        }
        #expect(RollItem(received: card.root) == nil)
    }

    // MARK: Received photos

    @Test("The RAW and the JPEG of a received shot share one item, another picture with its name does not, and importing copies nothing")
    func theRawAndTheJpegOfAShotShareOneItem() async throws {
        let card = try CardFixture()
        defer { card.remove() }
        let roll = ReceivedRoll(folder: card.dcim)
        let jpeg = try card.jpeg("DSC00001.JPG", "2026:12:22 10:43:37", stars: .element(3))
        let first = try #require(try await roll.add(jpeg))
        #expect(first.hasJPEG && !first.hasRAW && first.rating == 3)

        let raw = try card.raw("DSC00001.ARW", "2026:12:22 10:43:37")
        let both = try #require(try await roll.add(raw))
        #expect(both.id == first.id)
        #expect(both.hasJPEG && both.hasRAW && both.rating == 3)
        #expect(both.bytes > first.bytes)
        // Sent once more, it changes nothing.
        #expect(try await roll.add(jpeg) == both)
        #expect(try await roll.files(both, .quick) { _ in } == [jpeg])
        #expect(Set(try await roll.files(both, .all) { _ in }) == [jpeg, raw])
        #expect(try await !roll.preview(both, .tile).isEmpty)

        // The same name in the same second, but another picture.
        let twin = try card.jpeg("DSC00001 (2).JPG", "2026:12:22 10:43:37")
        let second = try #require(try await roll.add(twin))
        #expect(second.id != both.id)
        #expect(try await roll.files(second, .quick) { _ in } == [twin])

        // A new list of the folder agrees, newest first.
        try card.jpeg("DSC00002.JPG", "2026:12:22 11:00:00")
        let notes = try card.write(Data("no".utf8), "notes.txt", card.dcim, nil)
        #expect(try await all(ReceivedRoll(folder: card.dcim)).map(\.name) == ["DSC00002", "DSC00001", "DSC00001"])
        #expect(try await roll.add(notes) == nil)

        // The files are on this Mac already, so a second copy would only take space.
        let other = card.root.appending(path: "other")
        #expect(try await roll.copy(second, .all, into: other) { _ in } == [twin])
        #expect(!FileManager.default.fileExists(atPath: other.path))
        try FileManager.default.removeItem(at: twin)
        await #expect(throws: (any Error).self) { try await roll.files(second, .quick) { _ in } }

        // iPhone pairing over plain values: RAW listed before JPEG without a group ID, edited HEIC with a JPEG render,
        // two FullSizeRender edits, a Live Photo with a group ID on one half only, and same-name photos in separate folders.
        let base = Date(timeIntervalSince1970: 1_797_900_000)
        func phoneFile(
            folder: String = "100APPLE",
            name: String,
            originalName: String = "",
            size: Int64 = 1000,
            offset: TimeInterval = 0,
            groupID: String? = nil,
            fileID: String? = nil,
            pairedRawID: String? = nil
        ) throws -> PhoneFile {
            try #require(PhoneFile(
                folder: folder,
                name: name,
                originalName: originalName,
                size: size,
                date: base.addingTimeInterval(offset),
                groupID: groupID,
                fileID: fileID,
                pairedRawID: pairedRawID
            ))
        }

        // 1. RAW listed before its JPEG without a group ID (linked via pairedRawID).
        let rawBeforeJpeg = PhoneRoll.shots([
            try phoneFile(name: "IMG_1001.DNG", size: 20_000, offset: 0, fileID: "raw-1"),
            try phoneFile(name: "IMG_1001.JPG", size: 3_000, offset: 0, fileID: "jpg-1", pairedRawID: "raw-1"),
        ])
        #expect(rawBeforeJpeg.count == 1)
        #expect(rawBeforeJpeg[0].item.name == "IMG_1001" && rawBeforeJpeg[0].item.hasRAW && rawBeforeJpeg[0].item.hasJPEG && rawBeforeJpeg[0].item.canOpen)
        #expect(rawBeforeJpeg[0].shot.map(\.savedName) == ["IMG_1001.JPG", "IMG_1001.DNG"])

        // 2. Edited HEIC with a JPEG render (HEIC has a lone relatedUUID or Live Photo group; JPEG render has no ID).
        let editedHeic = PhoneRoll.shots([
            try phoneFile(name: "IMG_1002.HEIC", size: 4_000, offset: 10, groupID: "aae-only"),
            try phoneFile(name: "IMG_E1002.JPG", size: 3_500, offset: 300),
            try phoneFile(name: "IMG_1003.HEIC", size: 4_000, offset: 20, groupID: "live-edit"),
            try phoneFile(name: "IMG_1003.MOV", size: 5_000, offset: 20, groupID: "live-edit"),
            try phoneFile(name: "IMG_E1003.JPG", size: 3_600, offset: 400),
        ])
        #expect(editedHeic.count == 2)
        #expect(editedHeic.map(\.item.name) == ["IMG_1003", "IMG_1002"])
        #expect(editedHeic.map { $0.shot.map(\.savedName) } == [["IMG_1003.JPG", "IMG_1003.MOV"], ["IMG_1002.JPG"]])
        #expect(editedHeic.allSatisfy { $0.shot[0].isEdited && $0.item.kind == .photo })

        // 3. Two edits called FullSizeRender.jpg each save under their original photo's name.
        let fullSizeRenders = PhoneRoll.shots([
            try phoneFile(name: "IMG_1004.HEIC", size: 4_000, offset: 30, groupID: "fsr-1"),
            try phoneFile(name: "FullSizeRender.jpg", size: 3_200, offset: 130, groupID: "fsr-1"),
            try phoneFile(name: "IMG_1005.HEIC", size: 4_100, offset: 40, groupID: "fsr-2"),
            try phoneFile(name: "FullSizeRender.jpg", size: 3_300, offset: 140, groupID: "fsr-2"),
        ])
        #expect(fullSizeRenders.count == 2)
        #expect(fullSizeRenders.map(\.item.name) == ["IMG_1004", "IMG_1005"])
        #expect(fullSizeRenders.map { $0.shot.map(\.savedName) } == [["IMG_1004.jpg"], ["IMG_1005.jpg"]])

        // 4. Live Photo with an ID on one half only keeps both files under the still.
        let halfIDLive = PhoneRoll.shots([
            try phoneFile(name: "IMG_1006.HEIC", size: 4_000, offset: 50, groupID: "half-1"),
            try phoneFile(name: "IMG_1006.MOV", size: 5_000, offset: 50.5),
            try phoneFile(name: "IMG_1007.HEIC", size: 4_000, offset: 60),
            try phoneFile(name: "IMG_1007.MOV", size: 5_000, offset: 60.5, groupID: "half-2"),
        ])
        #expect(halfIDLive.count == 2)
        #expect(halfIDLive.map(\.item.name) == ["IMG_1006", "IMG_1007"])
        #expect(halfIDLive.allSatisfy { $0.item.kind == .photo && $0.item.hasMotion && $0.shot.map(\.kind) == [.heif, .movie] })

        let unrelated = PhoneRoll.shots([
            try phoneFile(name: "IMG_1008.HEIC", size: 4_000, offset: 60),
            try phoneFile(name: "IMG_1008.MOV", size: 5_000, offset: 70),
            try phoneFile(name: "IMG_1009.HEIC", size: 4_000, offset: 80, groupID: "different-a"),
            try phoneFile(name: "IMG_1009.MOV", size: 5_000, offset: 80, groupID: "different-b"),
        ])
        #expect(unrelated.count == 4 && unrelated.allSatisfy { !$0.item.hasMotion })

        // 5. Two different photos with the same name in different folders stay separate.
        let separateFolders = PhoneRoll.shots([
            try phoneFile(folder: "100APPLE", name: "IMG_0001.JPG", size: 2_000, offset: 70),
            try phoneFile(folder: "101APPLE", name: "IMG_0001.JPG", size: 2_500, offset: 70),
        ])
        #expect(separateFolders.count == 2)
        #expect(separateFolders.map { $0.shot[0].folder } == ["100APPLE", "101APPLE"])
        var separateIndex = RollIndex<[PhoneFile]>()
        separateIndex.add(separateFolders)
        #expect(separateIndex.items.count == 2 && Set(separateIndex.items.map(\.id)).count == 2)
    }
}

import Foundation
@testable import LuttyCamera
import LuttyFoundationTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ReceivedRollTests {
    @Test func theRawAndTheJpegOfAShotShareOneItem() async throws {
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
    }

    @Test func theFolderIsListedNewestFirstWithoutOtherFiles() async throws {
        let card = try CardFixture()
        defer { card.remove() }
        try card.jpeg("DSC00001.JPG", "2026:12:22 10:00:00")
        try card.jpeg("DSC00002.JPG", "2026:12:22 11:00:00")
        try card.raw("DSC00002.ARW", "2026:12:22 11:00:00")
        try card.write(Data("no".utf8), "notes.txt", card.dcim, nil)
        let roll = ReceivedRoll(folder: card.dcim)
        var items: [RollItem] = []
        for try await list in roll.items() { items = list }
        #expect(items.map(\.name) == ["DSC00002", "DSC00001"])
        #expect(items[0].hasRAW && items[0].hasJPEG)
        #expect(try await roll.add(card.dcim.appending(path: "notes.txt")) == nil)
    }

    @Test func anotherPictureWithTheSameNameAndSecondStaysApart() async throws {
        let card = try CardFixture()
        defer { card.remove() }
        let one = try card.jpeg("DSC00001.JPG", "2026:12:22 10:00:00")
        let two = try card.jpeg("DSC00001 (2).JPG", "2026:12:22 10:00:00")
        let roll = ReceivedRoll(folder: card.dcim)
        let first = try #require(try await roll.add(one)), second = try #require(try await roll.add(two))
        #expect(first.id != second.id)
        #expect(try await roll.files(second, .quick) { _ in } == [two])
    }

    /// They are on this Mac already. A second copy would only take space.
    @Test func importingLeavesReceivedFilesWhereTheyAre() async throws {
        let card = try CardFixture()
        defer { card.remove() }
        let photo = try card.jpeg("DSC00001.JPG", "2026:12:22 10:00:00")
        let roll = ReceivedRoll(folder: card.dcim), other = card.root.appending(path: "other")
        let item = try #require(try await roll.add(photo))
        #expect(try await roll.copy(item, .all, into: other) { _ in } == [photo])
        #expect(!FileManager.default.fileExists(atPath: other.path))
        try FileManager.default.removeItem(at: photo)
        await #expect(throws: (any Error).self) { try await roll.files(item, .quick) { _ in } }
    }

    /// The camera counts to 9999 and starts again, so Shoot must not take an old photo for the shot just taken.
    @Test func aShotIsMatchedByNameAndTime() throws {
        func content(_ id: UInt32, _ time: UInt64) -> CardContent {
            CardContent(id: id, kind: .still, createdUTC: .init(milliseconds: time), created: .init(milliseconds: time),
                        files: [CardFile(id: 1, path: "A:/DCIM/100MSDCF/DSC00001.ARW", kind: .raw, size: 1)])
        }
        let old = content(1, 1_000_000), new = content(2, 9_000_000)
        var ledger = ShotLedger()
        ledger.ignore([old])
        #expect(ledger.addProof(named: "DSC00001.JPG").item == nil)
        let listed = ledger.add([old, new])
        let shot = try #require(listed.first?.shot.item)
        #expect(shot.name == "DSC00001" && shot.taken == new.created)
        #expect(shot.id == RemoteRoll.item(new)?.id && shot.id != RemoteRoll.item(old)?.id)
    }
}

import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SpotlightMetadataTests {
    private struct StubSpotlightProvider: SpotlightAttributeProvider {
        let map: [URL: SpotlightAttributes]

        func attributes(for files: [URL], in folder: URL?, timeout: Duration) async -> [URL: SpotlightAttributes] {
            var out: [URL: SpotlightAttributes] = [:]
            for file in files {
                if let value = map[file] { out[file] = value }
            }
            return out
        }
    }

    @Test func mapsSpotlightAttributesToProvisionalMetadataWithoutClaimingZoneOrTransfer() async throws {
        let a = URL(fileURLWithPath: "/shoot/a.mov")
        let b = URL(fileURLWithPath: "/shoot/b.mov")
        let unindexed = URL(fileURLWithPath: "/shoot/c.mov")

        let t1 = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let t2 = Date(timeIntervalSinceReferenceDate: 800_000_100)
        let provider = StubSpotlightProvider(map: [
            a: SpotlightAttributes(
                contentCreationDate: t2,
                durationSeconds: 12.5,
                pixelWidth: 1920,
                pixelHeight: 1080,
                orientation: 1, // Spotlight Portrait -> swaps 1920x1080 to 1080x1920
                fileSize: 42_000_000,
                latitude: 32.66,
                longitude: -117.33,
                acquisitionMake: "Apple",
                acquisitionModel: "iPhone 16 Pro",
                fileCreationDate: t2
            ),
            b: SpotlightAttributes(
                contentCreationDate: t1,
                durationSeconds: 30.0,
                pixelWidth: 1080,
                pixelHeight: 1920,
                orientation: 0, // Spotlight Landscape -> swaps 1080x1920 to 1920x1080
                fileSize: 80_000_000,
                latitude: 95.0, // Out of range -> ignored
                longitude: -117.33,
                acquisitionMake: "  ",
                acquisitionModel: "DJI Air 3"
            ),
            unindexed: SpotlightAttributes(),
        ])

        let results = await SpotlightMetadataReader.readProvisional([a, b, unindexed], in: URL(fileURLWithPath: "/shoot"), provider: provider)
        #expect(results.count == 2)
        #expect(results[unindexed] == nil)

        let metaA = try #require(results[a])
        #expect(metaA.captureDate == t2)
        #expect(metaA.utcOffsetSeconds == nil)
        #expect(metaA.captureTimeAssumesLocalZone == true)
        #expect(metaA.duration == 12.5)
        #expect(metaA.pixelSize == .init(width: 1080, height: 1920))
        #expect(metaA.orientation == .portrait)
        #expect(metaA.fileSize == 42_000_000)
        #expect(metaA.latitude == 32.66 && metaA.longitude == -117.33)
        #expect(metaA.make == "Apple" && metaA.model == "iPhone 16 Pro")
        #expect(metaA.transfer == nil)
        #expect(metaA.audioTracks == nil)

        let metaB = try #require(results[b])
        #expect(metaB.pixelSize == .init(width: 1920, height: 1080))
        #expect(metaB.orientation == .landscape)
        #expect(metaB.latitude == nil && metaB.longitude == nil)
        #expect(metaB.make == nil && metaB.model == "DJI Air 3")

        // Provisional sort order matches native captured & duration order.
        let items = [a, b].map { MediaGrouping.Item(url: $0, metadata: results[$0]) }
        #expect(MediaGrouping.sort(items, by: .captured).map(\.url) == [b, a])
        #expect(MediaGrouping.sort(items, by: .duration).map(\.url) == [b, a])
        #expect(MediaGrouping.sort(items, by: .size).map(\.url) == [b, a])
    }

    @Test func unavailableAndCancelledReadsReturnEmptyCleanly() async {
        let file = URL(fileURLWithPath: "/shoot/missing.mov")
        let empty = await SpotlightMetadataReader.readProvisional([file], provider: StubSpotlightProvider(map: [:]))
        #expect(empty.isEmpty)

        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await SpotlightMetadataReader.readProvisional(
                [file],
                provider: StubSpotlightProvider(map: [file: SpotlightAttributes(durationSeconds: 5)])
            )
        }
        #expect(await task.value.isEmpty)
    }
}

import Foundation
@testable import LuttyCamera
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct DeskLeftoversTests {
    private let left: UnrestoredSettings = {
        var journal = SettingsJournal(), left = UnrestoredSettings()
        journal.record(CameraSetting.iso.code, original: 400, in: .init(program: 1, log: 0))
        left.add(journal, of: CameraMark(model: "ILCE-7CM2", serial: "1"))
        return left
    }()

    @Test func theNextSessionGetsThemWithoutAWord() {
        var leftovers = DeskLeftovers()
        #expect(leftovers.closed(left, isNextOpening: true) == nil)
        #expect(leftovers.settings == left)
        leftovers.handOver()
        #expect(leftovers.settings == nil)
        // It put them back.
        #expect(leftovers.closed(UnrestoredSettings(), isNextOpening: false) == nil)
        #expect(leftovers.settings == nil)
    }

    @Test func thePersonIsToldWhenNoSessionFollows() {
        var leftovers = DeskLeftovers()
        #expect(leftovers.closed(left, isNextOpening: false) == left.descriptions)
        #expect(left.descriptions.count == 1)
        // Still kept, for when the camera comes back.
        #expect(leftovers.settings == left)
    }

    /// Lost cable, Try Again, leave: what the first session changed goes back with the second.
    @Test func aSecondSessionPutsBackWhatTheFirstChanged() async throws {
        let camera = SimulatedCamera(), connector = SimulatedConnector(camera)
        let first = CameraSession(connector: connector, reconnects: false)
        try await first.open()
        let before = try #require(await first.status[.iso]?.value)
        try await first.set(.iso, to: before == "400" ? "800" : "400")
        await camera.unplug()
        var leftovers = DeskLeftovers()
        let lost = await first.close().unrestored
        #expect(leftovers.closed(lost, isNextOpening: true) == nil)
        await camera.plugIn()

        let second = CameraSession(connector: connector, reconnects: false)
        await second.adopt(try #require(leftovers.settings))
        leftovers.handOver()
        try await second.open()
        #expect(await second.status[.iso]?.value != before)
        let rest = await second.close().unrestored
        #expect(leftovers.closed(rest, isNextOpening: false) == nil)

        let third = CameraSession(connector: connector, reconnects: false)
        try await third.open()
        #expect(await third.status[.iso]?.value == before)
        await third.close()
    }
}

import Foundation
import LuttyCamera
import LuttyFoundationTestSupport
import Testing

@Suite("Camera Desk decisions", .fastTest, .timeLimit(.minutes(1)))
struct DeskPolicyTests {
    private let remote = CameraPresence(name: "Sony A7C II", link: .remote)
    private let card = CameraPresence(name: "Untitled", link: .storage(URL(fileURLWithPath: "/Volumes/Untitled")))

    private func arrivals(_ presences: CameraPresence...) -> DeskArrivals {
        var arrivals = DeskArrivals()
        arrivals.update(presences)
        return arrivals
    }

    // MARK: When it reacts

    @Test("While Lutty is busy nothing happens, then the notice appears, even on the Project Hub")
    func busy() {
        var arrivals = arrivals(remote)
        #expect(arrivals.react(.open, .init(hasProject: true, isBusy: true)) == .none)
        #expect(arrivals.react(.open, .init(hasProject: true, isBusy: true)) == .none)
        #expect(arrivals.react(.open, .init()) == .notice(remote))
        #expect(arrivals.react(.open, .init()) == .none)
    }

    // MARK: What is shown first

    private func item(_ id: String, minutes: UInt64, rating: Int = 0, kind: RollItem.Kind = .photo,
                      raw: Bool = false, jpeg: Bool = true, log: Bool = false) -> RollItem {
        RollItem(id: id, name: id, kind: kind, taken: CameraClock(milliseconds: 1_797_900_000_000 + minutes * 60_000),
                 rating: rating, hasRAW: raw, hasJPEG: jpeg, isSLog3: log)
    }

    // MARK: Where files come from

    @Test("Importing uses the card when it lists the shot, because the camera may have sent only its JPEG")
    func originalsComeFromTheCard() {
        let card = ReceivedRoll(folder: URL(fileURLWithPath: "/card")), received = ReceivedRoll(folder: URL(fileURLWithPath: "/received"))
        let shot = item("1", minutes: 1), other = item("2", minutes: 2)
        var sources = DeskSources()
        func isCard(_ roll: (any CameraRoll)?) -> Bool { (roll as? ReceivedRoll) === card }
        func isReceived(_ roll: (any CameraRoll)?) -> Bool { (roll as? ReceivedRoll) === received }

        sources.receive([shot], in: received)
        #expect(isReceived(sources.originals("1")) && sources.isInPlace("1"))

        sources.use(card: card)
        sources.list([other], isComplete: false)
        #expect(isReceived(sources.originals("1")))
        sources.list([shot], isComplete: false)
        #expect(isCard(sources.originals("1")) && !sources.isInPlace("1"))
        #expect(isReceived(sources.quick("1")))
        #expect(isCard(sources.originals("2")) && isCard(sources.quick("2")))
        #expect(sources.received(without: [other]) == [shot])
        #expect(sources.received(without: [shot]).isEmpty)

        // Gone from the card, then another card, then none.
        sources.list([other], isComplete: true)
        #expect(sources.isInPlace("1"))
        sources.list([shot], isComplete: true)
        sources.use(card: nil)
        #expect(isReceived(sources.originals("1")) && sources.originals("2") == nil)
    }
}

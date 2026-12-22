import Foundation
import LuttyCamera
import Testing

@Suite("Camera Desk decisions", .fastTest, .timeLimit(.minutes(1)))
struct DeskPolicyTests {
    private let remote = CameraPresence(name: "Sony A7C II", link: .remote)
    private let card = CameraPresence(name: "Untitled", link: .storage(URL(fileURLWithPath: "/Volumes/Untitled")))
    private let webcam = CameraPresence(name: "Sony A7C II", link: .streaming(deviceID: "abc"))
    private let mtp = CameraPresence(name: "Sony A7C II", link: .transferOnly)

    private func arrivals(_ presences: CameraPresence...) -> DeskArrivals {
        var arrivals = DeskArrivals()
        arrivals.update(presences)
        return arrivals
    }

    // MARK: When it reacts

    @Test("A normal launch and the Project Hub open the desk, a project gets a notice")
    func reactions() {
        var launch = arrivals(remote)
        #expect(launch.react(.open, .init(isStarting: true)) == .open(remote))
        var reopened = arrivals(remote)
        #expect(reopened.react(.open, .init(isStarting: true, hasProject: true)) == .open(remote))
        var hub = arrivals(card)
        #expect(hub.react(.open, .init()) == .open(card))
        var project = arrivals(remote)
        #expect(project.react(.open, .init(hasProject: true)) == .notice(remote))
    }

    @Test("Capture, command-line, tutorial and project launches never react")
    func routedLaunch() {
        var arrivals = arrivals(remote)
        #expect(arrivals.react(.open, .init(isNormalLaunch: false)) == .none)
        #expect(arrivals.react(.open, .init()) == .none)
    }

    @Test("The setting can ask for a notice or for nothing")
    func setting() {
        var notice = arrivals(remote)
        #expect(notice.react(.notice, .init(isStarting: true)) == .notice(remote))
        var nothing = arrivals(remote)
        #expect(nothing.react(.nothing, .init()) == .none)
        #expect(nothing.react(.open, .init()) == .none)
    }

    @Test("While Lutty is busy nothing happens, then the notice appears, even on the Project Hub")
    func busy() {
        var arrivals = arrivals(remote)
        #expect(arrivals.react(.open, .init(hasProject: true, isBusy: true)) == .none)
        #expect(arrivals.react(.open, .init(hasProject: true, isBusy: true)) == .none)
        #expect(arrivals.react(.open, .init()) == .notice(remote))
        #expect(arrivals.react(.open, .init()) == .none)
    }

    @Test("One connection opens the desk once, and a new connection may open it again")
    func once() {
        var arrivals = arrivals(remote)
        #expect(arrivals.react(.open, .init()) == .open(remote))
        #expect(arrivals.react(.open, .init()) == .none)
        arrivals.update([])
        let again = CameraPresence(name: "Sony A7C II", link: .remote)
        arrivals.update([again])
        #expect(arrivals.react(.open, .init()) == .open(again))
    }

    @Test("Leaving the desk answers every connection")
    func leaving() {
        var arrivals = DeskArrivals()
        arrivals.update([remote])
        #expect(arrivals.react(.open, .init(isDeskOpen: true)) == .none)
        #expect(arrivals.react(.open, .init()) == .none)
        arrivals.update([remote, card])
        arrivals.markAnswered()
        #expect(arrivals.react(.open, .init()) == .none)
    }

    @Test("The camera's USB mode chooses the screen")
    func screens() {
        #expect(remote.screen() == .shoot)
        #expect(remote.screen(shooting: false) == .pick)
        #expect(card.screen() == .pick)
        #expect(card.screen(shooting: true) == .needsRemote)
        #expect(webcam.screen() == .webcam(deviceID: "abc"))
        #expect(mtp.screen(shooting: true) == .transferOnly)
        #expect(DeskArrivals.best([mtp, webcam, card, remote]) == remote)
        #expect(DeskArrivals.best([mtp, card]) == card)
        #expect(DeskArrivals.best([]) == nil)
    }

    @Test("The notice says what is new and leaves out what is unknown")
    func noticeText() {
        #expect(remote.notice(new: 14, starred: 3) == "Sony A7C II · 14 new · 3 starred")
        #expect(remote.notice(new: 14, starred: 0) == "Sony A7C II · 14 new")
        #expect(remote.notice(new: nil, starred: nil) == "Sony A7C II")
    }

    // MARK: What is shown first

    private func item(_ id: String, minutes: UInt64, rating: Int = 0, kind: RollItem.Kind = .photo,
                      raw: Bool = false, jpeg: Bool = true, log: Bool = false) -> RollItem {
        RollItem(id: id, name: id, kind: kind, taken: CameraClock(milliseconds: 1_797_900_000_000 + minutes * 60_000),
                 rating: rating, hasRAW: raw, hasJPEG: jpeg, isSLog3: log)
    }

    @Test("New five-star pictures come first, then everything new, then the latest session")
    func firstFilter() {
        let items = [item("a", minutes: 1, rating: 5), item("b", minutes: 2, rating: 5), item("c", minutes: 3)]
        var roll = DeskRoll()
        roll.replace(items, new: ["b", "c"])
        #expect(roll.firstFilter == .starred)
        #expect(roll[.starred].map(\.id) == ["b"])
        #expect(roll[.new].map(\.id) == ["c", "b"])
        #expect(roll[.all].map(\.id) == ["c", "b", "a"])
        #expect((roll.newCount, roll.newStarredCount) == (2, 1))

        var unrated = DeskRoll()
        unrated.replace(items, new: ["c"])
        #expect(unrated.firstFilter == .new)
        var seen = DeskRoll()
        seen.replace(items, new: [])
        #expect(seen.firstFilter == .all)
        #expect(seen[.starred].map(\.id) == ["b", "a"])
    }

    @Test("A delivered picture stays in view for the visit, and one that left the card goes")
    func delivered() {
        var roll = DeskRoll()
        roll.replace([item("a", minutes: 1), item("b", minutes: 2)], new: ["a", "b"])
        roll.markDone(["b"])
        roll.replace([item("a", minutes: 1), item("b", minutes: 2)], new: ["a"])
        #expect(roll[.new].map(\.id) == ["b", "a"])
        #expect(roll.done == ["b"])
        roll.replace([item("a", minutes: 1)], new: ["a"])
        #expect(roll[.new].map(\.id) == ["a"])
    }

    @Test("Three quiet hours start a new session")
    func sessions() {
        let items = [item("d", minutes: 600), item("c", minutes: 590), item("b", minutes: 400), item("a", minutes: 0)]
        #expect(DeskRoll.sessions(items).map { $0.items.map(\.id) } == [["d", "c"], ["b"], ["a"]])
        #expect(DeskRoll.sessions([]).isEmpty)
    }

    @Test("Session titles use the camera's own day")
    func sessionTitles() throws {
        let day = try #require(CameraClock(day: "2026-12-22"))
        let now = CameraClock(milliseconds: day.milliseconds + 20 * 3_600_000)
        #expect(DeskRoll.title(CameraClock(milliseconds: day.milliseconds + 14 * 3_600_000 + 120_000), now: now) == "Today 14:02")
        #expect(DeskRoll.title(CameraClock(milliseconds: day.milliseconds - 3_600_000), now: now) == "Yesterday 23:00")
        let older = try #require(CameraClock(day: "2025-03-01"))
        #expect(DeskRoll.title(older, now: now) == "1 Mar 2025 00:00")
    }

    @Test("RAW and log start with Auto, camera JPEGs without")
    func auto() {
        #expect(item("a", minutes: 0, raw: true, jpeg: false).startsWithAuto)
        #expect(!item("a", minutes: 0, raw: true).startsWithAuto)
        #expect(item("a", minutes: 0, kind: .clip, jpeg: false, log: true).startsWithAuto)
        #expect(!item("a", minutes: 0, kind: .clip, jpeg: false).startsWithAuto)
    }

    // MARK: Selection

    @Test("Arrows move, Space picks and Shift extends")
    func selection() {
        let items = (0..<5).reversed().map { item("\($0)", minutes: UInt64($0)) }
        var selection = DeskSelection()
        selection.settle(in: items, card: items)
        #expect(selection.current == "4")
        #expect(selection.targets(in: items).map(\.id) == ["4"])
        selection.move(-1, in: items)
        #expect(selection.current == "4")
        selection.move(1, in: items)
        selection.toggle("3")
        selection.move(2, in: items)
        #expect(selection.current == "1")
        #expect(selection.targets(in: items).map(\.id) == ["3"])
        selection.move(1, extending: true, in: items)
        #expect(selection.targets(in: items).map(\.id) == ["3", "1", "0"])
        selection.toggle("3")
        #expect(selection.targets(in: items).map(\.id) == ["1", "0"])
        selection.clear()
        #expect(selection.targets(in: items).map(\.id) == ["3"])
    }

    @Test("Picks survive a filter change, and only what left the card is dropped")
    func settling() {
        let items = (0..<3).reversed().map { item("\($0)", minutes: UInt64($0)) }
        var selection = DeskSelection()
        selection.settle(in: items, card: items)
        selection.toggle("2")
        selection.toggle("0")
        selection.settle(in: [items[1]], card: items)
        #expect(selection.current == "1")
        #expect(selection.picked == ["0", "2"])
        selection.settle(in: [items[1]], card: [items[1], items[2]])
        #expect(selection.picked == ["0"])
        selection.settle(in: [], card: [])
        #expect(selection.current == nil && selection.picked.isEmpty)
        #expect(selection.targets(in: []).isEmpty)
    }

    @Test func anArrivalNeverReplacesWhatThePersonIsWorkingOn() {
        var selection = DeskSelection()
        #expect(selection.givesWay(done: []))
        selection.show("1")
        #expect(!selection.givesWay(done: []))
        #expect(!selection.givesWay(done: ["2"]))
        #expect(selection.givesWay(done: ["1"]))
        selection.toggle("2")
        #expect(!selection.givesWay(done: ["1", "2"]))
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

    @Test("A failed start is tried again when the card or sending changes, and only twice by itself")
    func captureRetries() {
        let ready = DeskCaptureRetry.Conditions(hasCard: true, isSending: false)
        var retry = DeskCaptureRetry()
        func changed(to conditions: DeskCaptureRetry.Conditions) -> Bool { retry.changed(to: conditions) }
        #expect(!changed(to: .init(hasCard: false, isSending: false)))
        let first = retry.failed()
        #expect(first.isNews && first.wait == nil)
        #expect(!changed(to: .init(hasCard: false, isSending: false)))
        #expect(!changed(to: .init(hasCard: true, isSending: true)))
        #expect(changed(to: ready))
        #expect(!changed(to: ready))
        let waits = (0..<4).map { _ in retry.failed() }
        #expect(waits.map(\.wait) == [.seconds(3), .seconds(10), nil, nil])
        #expect(!waits.contains { $0.isNews })
        // Taking the card out and putting it back starts over.
        #expect(!changed(to: .init(hasCard: false, isSending: false)))
        #expect(changed(to: ready))
        #expect(retry.failed().wait == .seconds(3))
        retry.started()
        #expect(!changed(to: .init(hasCard: false, isSending: false)) && !changed(to: ready))
    }

    // MARK: Words and keys

    @Test("The main button counts more than one picture")
    func buttonTitles() {
        #expect(DeskDestination.whatsApp.title(count: 1) == "Copy for WhatsApp")
        #expect(DeskDestination.whatsApp.title(count: 3) == "Copy 3 for WhatsApp")
        #expect(DeskDestination.photos.title(count: 2) == "Save 2 to Photos")
        #expect(DeskDestination.instagramPost.crop == .portrait)
        #expect(DeskDestination.share.crop == nil)
        #expect(DeskDestination.allCases.filter(\.takesOriginals) == [.importFiles, .openInLutty])
    }

    @Test("Every key in the Pick list has its command")
    func pickKeys() {
        func press(_ code: UInt16, _ character: String = "", command: Bool = false, shift: Bool = false) -> DeskCommand? {
            DeskKey(code: code, character: character, command: command, shift: shift).command(on: .pick)
        }
        #expect(press(123) == .move(-1, extending: false))
        #expect(press(124, shift: true) == .move(1, extending: true))
        #expect(press(49, " ") == .pick)
        #expect(press(126) == .look(-1))
        #expect(press(125) == .look(1))
        #expect(press(0, "a") == .auto)
        #expect(press(18, "1") == .filter(.new))
        #expect(press(19, "2") == .filter(.starred))
        #expect(press(20, "3") == .filter(.all))
        #expect(press(36) == .main)
        #expect(press(8, "c", command: true) == .deliver(.whatsApp))
        #expect(press(1, "s", command: true) == .deliver(.importFiles))
        #expect(press(31, "o", command: true) == .deliver(.openInLutty))
        #expect(press(48) == .switchScreen)
        #expect(press(53) == .leave)
        #expect(press(11, "b") == nil)
        #expect(press(1, "s", command: true, shift: true) == nil)
    }

    @Test("Shoot has its own Space and R, and panels only answer Return and Escape")
    func otherKeys() {
        #expect(DeskKey(code: 49, character: " ").command(on: .shoot) == .shutter)
        #expect(DeskKey(code: 15, character: "r").command(on: .shoot) == .record)
        #expect(DeskKey(code: 15, character: "r").command(on: .pick) == nil)
        #expect(DeskKey(code: 124).command(on: .shoot) == nil)
        for screen in [DeskScreen.connect, .transferOnly, .webcam(deviceID: "a")] {
            #expect(DeskKey(code: 53).command(on: screen) == .leave)
            #expect(DeskKey(code: 36).command(on: screen) == .main)
            #expect(DeskKey(code: 49, character: " ").command(on: screen) == nil)
            #expect(DeskKey(code: 8, character: "c", command: true).command(on: screen) == nil)
        }
        #expect(DeskKey(code: 48).command(on: .needsRemote) == .switchScreen)
    }

    @Test("Only macOS keys pass through while the desk covers a project")
    func systemKeys() {
        #expect(DeskKey(code: 12, character: "q", command: true).isForSystem)
        #expect(DeskKey(code: 4, character: "h", command: true, option: true).isForSystem)
        #expect(DeskKey(code: 50, character: "`", command: true, shift: true).isForSystem)
        #expect(!DeskKey(code: 14, character: "e", command: true).isForSystem)
        #expect(!DeskKey(code: 15, character: "r", command: true, option: true).isForSystem)
        // Show History, Cycle Media Selector and Expand Preview belong to the project.
        #expect(!DeskKey(code: 4, character: "h", command: true, shift: true).isForSystem)
        #expect(!DeskKey(code: 46, character: "m", command: true, shift: true).isForSystem)
        #expect(!DeskKey(code: 3, character: "f", command: true, option: true).isForSystem)
    }

    @Test("⌘W and full screen act on the desk and its window, never on the project underneath")
    func windowKeys() {
        let close = DeskKey(code: 13, character: "w", command: true)
        let fullScreen = DeskKey(code: 3, character: "f", command: true, control: true)
        for screen in [DeskScreen.pick, .shoot, .connect, .needsRemote, .transferOnly, .webcam(deviceID: "a")] {
            #expect(close.command(on: screen) == .leave)
            #expect(fullScreen.command(on: screen) == .fullScreen)
        }
        #expect(!close.isForSystem && !fullScreen.isForSystem)
    }

    @Test("Camera values read as words")
    func readouts() {
        #expect(DeskReadout.value(.iso, "auto") == "Auto ISO")
        #expect(DeskReadout.value(.shutter, "1/250") == "1/250")
        #expect(DeskReadout.value(.exposureCompensation, "-0.3") == "−0.3")
        #expect(DeskReadout.value(.whiteBalance, "daylight") == "Daylight")
        #expect(DeskReadout.value(.aperture, "") == "–")
        #expect(DeskReadout.movieSpace(4_350) == "1 h 12 min")
        #expect(DeskReadout.recordingTime(65) == "01:05")
        #expect(DeskReadout.recordingTime(3_725) == "1:02:05")
    }
}

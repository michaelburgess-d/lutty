import AppKit
import Foundation
@testable import LuttyCamera
import LuttyFoundation
import LuttyFoundationTestSupport
import Testing

@Suite("Camera Desk decisions", .fastTest, .timeLimit(.minutes(1)))
struct DeskPolicyTests {
    private let remote = CameraPresence(name: "Sony A7C II", link: .remote)

    @Test("Importing uses the card when it lists the shot, because the camera may have sent only its JPEG")
    func originalsComeFromTheCard() {
        let card = ReceivedRoll(folder: URL(fileURLWithPath: "/card")), received = ReceivedRoll(folder: URL(fileURLWithPath: "/received"))
        let shot = RollItem(id: "1", name: "1", kind: .photo, taken: CameraClock(milliseconds: 1_797_900_000_000), hasJPEG: true)
        let other = RollItem(id: "2", name: "2", kind: .photo, taken: CameraClock(milliseconds: 1_797_900_060_000), hasJPEG: true)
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

        // DeskClipboard copies every file type in order, adds JPEG data for JPEGs, and leaves the pasteboard alone if any file is missing.
        let dir = FileManager.default.temporaryDirectory.appending(path: "desk-clipboard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let jpg = dir.appending(path: "one.jpg"), png = dir.appending(path: "two.png"), mp4 = dir.appending(path: "three.mp4")
        let jpegBytes = Data("jpeg-bytes".utf8)
        try? jpegBytes.write(to: jpg)
        try? Data("png-bytes".utf8).write(to: png)
        try? Data("mp4-bytes".utf8).write(to: mp4)
        let board = NSPasteboard(name: .init("LuttyTestClipboard-\(UUID().uuidString)"))
        defer {
            board.clearContents()
            board.releaseGlobally()
        }
        #expect(DeskClipboard.copy([jpg, png, mp4], to: board))
        let items = board.pasteboardItems ?? []
        #expect(items.count == 3)
        let urls = items.compactMap { $0.string(forType: .fileURL).flatMap(URL.init(string:))?.standardizedFileURL.path }
        #expect(urls == [jpg, png, mp4].map(\.standardizedFileURL.path))
        #expect(items.first?.data(forType: .init("public.jpeg")) == jpegBytes)
        #expect(items.dropFirst().allSatisfy { $0.data(forType: .init("public.jpeg")) == nil })

        try? FileManager.default.removeItem(at: png)
        #expect(!DeskClipboard.copy([jpg, png], to: board))
        #expect((board.pasteboardItems ?? []).count == 3)
        #expect(!DeskClipboard.copy([], to: board))
        #expect((board.pasteboardItems ?? []).count == 3)
        #expect(!DeskClipboard.copy([dir], to: board))
        #expect((board.pasteboardItems ?? []).count == 3)
    }

    @Test("Marks decide the piles, nothing moves under the person's hands, undo takes a mark back, and marks outlast the desk")
    func picking() async throws {
        // Newest first: a five-star picture, a burst of three, a blurred one, one with three stars, and an older five-star one.
        let stars = ["star": 5, "three": 3, "old": 5]
        let names = ["star", "b1", "b2", "b3", "blurred", "three", "old"]
        let items = names.enumerated().map { index, name in
            RollItem(id: name, name: name, kind: .photo, taken: CameraClock(milliseconds: 1_797_900_000_000 - UInt64(index) * 1000),
                     rating: stars[name] ?? 0)
        }
        var roll = DeskRoll(), pile = DeskPile(), selection = DeskSelection(), history = DeskMarkHistory()
        roll.replace(items.reversed(), new: Set(names).subtracting(["old"]))
        #expect(roll.rows(.all).first?.id == "star" && roll.fiveStars.map(\.id) == ["star"])
        #expect(roll.rows(.review).map(\.id) == ["three", "b1", "b2", "b3", "blurred"])
        roll.score(["b1": .init(value: 0.2), "b2": .init(value: 0.9), "b3": .init(value: 0.4), "blurred": .init(value: 0.1, isWeak: true)],
                   bursts: ["b1": "b", "b2": "b", "b3": "b"])
        // The picture in view stays, although a better one of its burst is known now.
        #expect(roll.rows(.review, shown: roll.rows(.all), current: "b1").first { $0.members.contains("b1") }?.id == "b1")
        pile.show(roll.rows(.review), in: roll)
        #expect(pile.pictures.map(\.id) == ["three", "b2", "blurred"] && pile.pictures.map(\.count) == [1, 3, 1])
        #expect(pile.near("b2", going: 1) == ["blurred", "three"])

        // Rejecting a burst nobody opened rejects all of it, and one step takes it back.
        let row = try #require(pile.row(of: "b2")), burst = PickOrder.targets(.reject, on: row, isOpen: pile.isOpen(row))
        #expect(Set(burst) == ["b1", "b2", "b3"] && pile.next(after: Set(burst)) == "blurred")
        let rejection = history.record(.reject, on: burst, in: roll, current: "b2", pile: .review), rejected = try #require(rejection)
        roll.choose(rejected.after)
        #expect(roll.rows(.review).map(\.id) == ["three", "blurred"])
        // It stays in place while it is in view.
        #expect(roll.rows(.review, shown: pile.rows, current: "b2").map(\.id) == ["three", "b2", "blurred"])
        let undone = history.undo()
        roll.choose(try #require(undone).before)
        #expect(roll.chosen.isEmpty && roll.rows(.review).map(\.id) == ["three", "b2", "blurred"])
        let redone = history.redo()
        #expect(redone == rejected && history.undo() == rejected)

        // Five stars settle an opened burst. A picture handled before is wanted again.
        pile.open(roll.burst(of: "b2"))
        pile.show(roll.rows(.review), in: roll)
        #expect(pile.pictures.map(\.id) == ["three", "b1", "b2", "b3", "blurred"] && pile.neighbour(of: "b2", by: 1) == "b3")
        #expect(pile.moved(from: "b2", by: 1) == "blurred" && pile.moved(from: "blurred", by: 1) == "blurred")
        let picked = history.record(.pick, on: ["b3"], in: roll, current: "b3", pile: .review)
        roll.choose(try #require(picked).after)
        #expect(roll.rows(.review).map(\.id) == ["three", "blurred"] && roll.fiveStars.map(\.id) == ["star", "b3"])
        #expect(history.record(.pick, on: ["old"], in: roll, current: "old", pile: .all) == nil)
        roll.markSeen(["star", "b3"])
        #expect(roll.fiveStars.map(\.id) == ["star", "b3", "old"])
        roll.choose(["star": .unmarked])
        #expect(roll.mark("star") == .unmarked && roll.fiveStars.map(\.id) == ["b3", "old"])
        // Handled before, so it is not asked about again.
        #expect(roll.rows(.review).map(\.id) == ["three", "blurred"])

        // Shift selects from where it began.
        selection.show("b1")
        selection.extend(to: "b3", in: pile)
        #expect(selection.targets == ["b1", "b2", "b3"] && selection.current == "b3")
        selection.extend(to: "three", in: pile)
        #expect(selection.targets == ["three", "b1"])

        let keys: [(DeskKey, DeskCommand?)] = [
            (.init(code: 35, character: "p"), .mark(.pick)), (.init(code: 23, character: "5"), .mark(.pick)),
            (.init(code: 7, character: "x"), .mark(.reject)), (.init(code: 32, character: "u"), .mark(.unmarked)),
            (.init(code: 29, character: "0"), .mark(.unmarked)), (.init(code: 49, character: " "), .toggleStars),
            (.init(code: 6, character: "z"), .closeLook), (.init(code: 6, character: "z", command: true), .undo),
            (.init(code: 124, option: true), .step(1)), (.init(code: 124, shift: true), .move(1, extending: true)),
            (.init(code: 19, character: "2"), .pile(.review)), (.init(code: 36), .main), (.init(code: 8, character: "c", command: true), .deliver(.whatsApp)),
        ]
        for (key, command) in keys { #expect(key.command(on: .pick) == command) }
        #expect(DeskKey(code: 35, character: "p").command(on: .shoot) == nil)

        // The shortcut guide lists every command each screen has, and every key in the table works somewhere.
        let screens: [DeskScreen] = [.connect, .pick, .shoot, .needsRemote, .webcam(deviceID: "1"), .transferOnly]
        #expect(Set(DeskKey.table.map(\.id)).count == DeskKey.table.count)
        for entry in DeskKey.table {
            for key in entry.keys { #expect(screens.contains { key.command(on: $0) == entry.command }, "\(entry.id)") }
        }
        var presses: [(code: UInt16, character: String)] = (0..<128).map { (code: UInt16($0), character: "") }
        presses += "abcdefghijklmnopqrstuvwxyz0123456789`-=[];',./?".map { (code: UInt16.max, character: String($0)) }
        for screen in screens {
            let listed = DeskKey.list(on: screen)
            #expect(listed.allSatisfy { entry in entry.keys.allSatisfy { $0.command(on: screen) == entry.command } })
            var missing: [String] = []
            for press in presses {
                for modifiers in 0..<16 {
                    let key = DeskKey(code: press.code, character: press.character, command: modifiers & 1 != 0, shift: modifiers & 2 != 0,
                                      option: modifiers & 4 != 0, control: modifiers & 8 != 0)
                    guard let command = key.command(on: screen), !listed.contains(where: { $0.command == command }) else { continue }
                    missing.append("\(command)")
                }
            }
            #expect(missing.isEmpty, "\(screen)")
        }
        #expect(DeskKey.list(on: .shoot).first { $0.command == .shutter }?.keys == [.init(code: 49)])
        #expect(!DeskKey.list(on: .connect).contains { $0.command == .switchScreen })

        // Saved on the Mac, also by a second store, and a file that cannot be read is put aside and not lost.
        let folder = FileManager.default.temporaryDirectory.appending(path: "desk-marks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "camera-marks.json"), store = RollMarkStore(file: file, limit: 3)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store.save(["a": .pick, "b": .reject]) { #expect($0 == nil) }
        store.save(["a": nil, "c": .unmarked]) { #expect($0 == nil) }
        #expect(await store.all() == ["b": .reject, "c": .unmarked])
        store.finish()
        let other = RollMarkStore(file: file, limit: 3)
        other.save(["d": .pick, "e": .pick]) { #expect($0 == nil) }
        #expect(await other.all() == ["c": .unmarked, "d": .pick, "e": .pick])
        try Data("half a fi".utf8).write(to: file)
        #expect(await other.all().isEmpty)
        #expect(try Data(contentsOf: folder.appending(path: "camera-marks.damaged.json")) == Data("half a fi".utf8))

        // Files fetched ahead leave room on the Mac.
        #expect(RollFileCache.budget(free: 400_000_000_000, used: 0) == 20_000_000_000)
        #expect(RollFileCache.budget(free: 40_000_000_000, used: 5_000_000_000) == 9_000_000_000)
        #expect(RollFileCache.budget(free: 9_000_000_000, used: 3_000_000_000) == 2_000_000_000)
        #expect(RollFileCache.budget(free: 5_000_000_000, used: 0) == 0)

        // Capabilities decide what a source can do and how it is named.
        let cardURL = URL(fileURLWithPath: "/Volumes/Card")
        #expect(CameraPresence(name: "Sony A7C II", link: .storage([cardURL]), capabilities: .sony).screen(shooting: true) == .needsRemote)
        #expect(CameraPresence(name: "DJI Avata 2", link: .storage([cardURL]), capabilities: .dji).screen(shooting: true) == .pick)
        #expect(SourceCapabilities.sony.sentenceSubject == "The camera" && SourceCapabilities.sony.waitingTarget == "the Camera")
        #expect(SourceCapabilities.iPhone.sentenceSubject == "The iPhone" && SourceCapabilities.iPhone.waitingTarget == "the iPhone")
        #expect(SourceCapabilities.photos.sentenceSubject == "Photos" && SourceCapabilities.photos.waitingTarget == "Photos")
        #expect(SourceCapabilities.dji.sentenceSubject == "The drone" && SourceCapabilities.dji.waitingTarget == "the Drone")

        // Return on a drone clip opens a verified copy in Lutty; Sony, iPhone and photos keep the chosen destination.
        let sampleClip = RollItem(id: "clip-1", name: "DJI_0001", kind: .clip, taken: CameraClock(milliseconds: 1_798_207_200_000))
        let samplePhoto = RollItem(id: "photo-1", name: "DJI_0002", kind: .photo, taken: CameraClock(milliseconds: 1_798_207_200_000))
        #expect(DeskDestination.primary(chosen: .whatsApp, targets: [sampleClip], capabilities: .dji) == .openInLutty)
        #expect(DeskDestination.primary(chosen: .whatsApp, targets: [samplePhoto], capabilities: .dji) == .whatsApp)
        #expect(DeskDestination.primary(chosen: .whatsApp, targets: [sampleClip], capabilities: .sony) == .whatsApp)
        #expect(DeskDestination.primary(chosen: .whatsApp, targets: [sampleClip], capabilities: .iPhone) == .whatsApp)
    }
}

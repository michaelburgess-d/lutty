import Foundation
@testable import LuttyCamera
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct PTPCodecTests {
    @Test("Integers are little-endian and reads stop at the end")
    func reader() throws {
        var reader = PTPReader(Data([0x01, 0x02, 0x03, 0x04, 0xFF]))
        #expect(try reader.u16() == 0x0201)
        #expect(try reader.u8() == 3)
        #expect(throws: PTPDecodingError.truncated(at: 3, needed: 4)) { try reader.u32() }
        #expect(try reader.u8() == 4)
        #expect(reader.remaining == 1)
        #expect(throws: PTPDecodingError.self) { try reader.skip(-1) }
        #expect(throws: PTPDecodingError.self) { try reader.seek(6) }
    }

    @Test("A slice of a larger buffer reads from its own start")
    func slice() throws {
        let data = Data([9, 9, 0x34, 0x12]).dropFirst(2)
        var reader = PTPReader(data)
        #expect(try reader.u16() == 0x1234)
    }

    @Test("Command containers match what the camera was sent")
    func command() {
        let data = PTPCommand(.connect, [1, 0, 0]).container(transaction: 7)
        #expect(Array(data) == [24, 0, 0, 0, 1, 0, 0x01, 0x92, 7, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
    }

    @Test("Events decode with and without parameters")
    func events() throws {
        let changed = Data([0x10, 0, 0, 0, 4, 0, 0x03, 0xC2, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        #expect(try PTPEvent(container: changed) == PTPEvent(PTPEventCode.propertyChanged, [0xFFFF_FFFF]))
        let captured = Data([0x0C, 0, 0, 0, 4, 0, 0x06, 0xC2, 0xFF, 0xFF, 0xFF, 0xFF])
        #expect(try PTPEvent(container: captured) == PTPEvent(PTPEventCode.captured))
        #expect(throws: PTPDecodingError.self) { try PTPEvent(container: changed.dropLast()) }
        #expect(throws: PTPDecodingError.self) { try PTPEvent(container: Data([4, 0, 0, 0])) }
    }

    static let properties: [PTPProperty] = [
        PTPProperty(code: 0x5010, type: .i16, factory: .integer(0), current: .integer(0xFED4),
                    form: .choices(settable: [.integer(0), .integer(0xFED4)], reportable: [.integer(0)])),
        PTPProperty(code: 0xD20F, type: .u16, availability: .unavailable, current: .integer(5500),
                    form: .range(min: .integer(2500), max: .integer(9900), step: .integer(100))),
        PTPProperty(code: 0xD07B, type: .string, acceptsWrites: false, current: .string("FE 85mm F1.8")),
        PTPProperty(code: 0xD04C, type: .string, current: .string("")),
        PTPProperty(code: 1, type: .i8, current: .integer(0xFF)), PTPProperty(code: 2, type: .u8, current: .integer(9)),
        PTPProperty(code: 3, type: .i32, current: .integer(0xFFFF_FFFE)), PTPProperty(code: 4, type: .i64, current: .integer(.max)),
        PTPProperty(code: 5, type: .u64, availability: .displayOnly, current: .integer(1 << 40)),
        PTPProperty(code: 6, type: PTPDataType(rawValue: 10), current: .wide(low: 1, high: 2)),
        PTPProperty(code: 7, type: PTPDataType(rawValue: 0x4004), current: .array([1, 0xFFFF])),
    ]

    @Test("The settings list survives a round trip for every value type and form")
    func propertyRoundTrip() throws {
        #expect(try PTPProperty.decodeList(PTPProperty.encodeList(Self.properties)) == Self.properties)
        #expect(Self.properties[0].number == -300)
        #expect(Self.properties[4].number == -1)
        #expect(Self.properties[6].number == -2)
    }

    @Test("A settings list cut at any byte throws")
    func propertyTruncation() {
        let data = PTPProperty.encodeList(Self.properties)
        for length in 0..<data.count {
            #expect(throws: PTPDecodingError.self) { try PTPProperty.decodeList(data.prefix(length)) }
        }
        #expect(throws: PTPDecodingError.self) { try PTPProperty.decodeList(data + [0]) }
    }

    @Test("Impossible counts and types throw before any memory is reserved")
    func propertyNonsense() {
        #expect(throws: PTPDecodingError.self) { try PTPProperty.decodeList(Data(repeating: 0xFF, count: 64)) }
        var writer = PTPWriter()
        writer.put(UInt64(1))
        for value in [UInt16(1), 0x0042] { writer.put(value) }
        writer.zeros(20)
        #expect(throws: PTPDecodingError.self) { try PTPProperty.decodeList(writer.data) }
    }

    @Test("Ranges compare signed values as signed")
    func ranges() {
        let property = PTPProperty(code: 1, type: .i16, current: .integer(0),
                                   form: .range(min: .integer(0xFFFE), max: .integer(2), step: .integer(1)))
        #expect(property.allows(0xFFFF))
        #expect(property.allows(2))
        #expect(!property.allows(0xFFF0))
        #expect(!property.allows(3))
    }

    @Test("Device information drops the serial number")
    func deviceInfo() throws {
        let info = CameraDeviceInfo(manufacturer: "Sony Corporation", model: "ILCE-7CM2", firmware: "2.01",
                                    operations: [0x1001, 0x9209], events: [0xC203])
        #expect(try CameraDeviceInfo(info.encoded) == info)
        for length in 0..<(info.encoded.count - 1) {
            #expect(throws: PTPDecodingError.self) { try CameraDeviceInfo(info.encoded.prefix(length)) }
        }
        let labels = Mirror(reflecting: info).children.compactMap(\.label)
        #expect(!labels.contains { $0.lowercased().contains("serial") })
    }

    @Test("Live view frames keep their picture, boxes and level")
    func liveView() throws {
        let jpeg = Data([0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9])
        let frame = LiveViewFrame(jpeg: jpeg,
                                  focusBoxes: [LiveViewBox(kind: 6, isFocused: true, centreX: 0.25, centreY: 0.5, width: 0.125, height: 0.0625)],
                                  trackingBoxes: [LiveViewBox(centreX: 0.5, centreY: 0.75, width: 0.25, height: 0.5)],
                                  level: LiveViewLevel(x: -9, y: 9))
        #expect(try LiveViewFrame(frame.encoded) == frame)
    }

    @Test("A damaged overlay loses the overlay, a damaged picture throws")
    func liveViewDamage() throws {
        let frame = LiveViewFrame(jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]),
                                  focusBoxes: [LiveViewBox(centreX: 0.5, centreY: 0.5, width: 0.1, height: 0.1)])
        var data = frame.encoded
        // The focus box count sits 8 bytes into the first group, which starts 56 bytes into the block at 16.
        data[16 + 56 + 8] = 0xFF
        data[16 + 56 + 9] = 0xFF
        let decoded = try LiveViewFrame(data)
        #expect(decoded.jpeg == frame.jpeg)
        #expect(decoded.focusBoxes.isEmpty)
        for length in 0..<(frame.encoded.count - 125) {
            _ = try? LiveViewFrame(frame.encoded.prefix(length))
        }
        #expect(throws: PTPDecodingError.self) { try LiveViewFrame(Data(count: 1024)) }
    }

    static let contents = [
        CardContent(id: 0x2042A, kind: .still, createdUTC: .init(milliseconds: 1_000), created: .init(milliseconds: 3_601_000),
                    rating: 4, isProtected: true,
                    files: [CardFile(id: 1, path: "B:/DCIM/100MSDCF/DSC00001.JPG", kind: .jpeg, size: 4_000, width: 7008, height: 4672),
                            CardFile(id: 2, path: "B:/DCIM/100MSDCF/DSC00001.ARW", kind: .raw, size: 5 << 32, width: 7008, height: 4672)]),
        CardContent(id: 0x2042B, kind: .clip, createdUTC: .init(milliseconds: 2_000), created: .init(milliseconds: 3_602_000),
                    rating: -1, shotMarks: 3,
                    files: [CardFile(id: 5, path: "B:/PRIVATE/M4ROOT/CLIP/C0001.MP4", kind: .movie, size: 9, width: 1920, height: 1080,
                                     video: .init(codec: "H264", framesPerSecond: 50, megabitsPerSecond: 50, gamma: 85))]),
    ]

    @Test("The card list keeps rating, protection, marks, sizes and codec")
    func cardList() throws {
        #expect(try CardListing.decode(CardListing.encode(Self.contents)) == Self.contents)
        #expect(Self.contents[1].files[0].video?.isSLog3 == true)
        let dates = [CameraClock(milliseconds: 5), CameraClock(milliseconds: 6)]
        #expect(try CardListing.dates(CardListing.encode(dates: dates)) == dates)
        #expect(throws: PTPDecodingError.self) { try CardListing.dates(CardListing.encode(dates: dates).dropLast()) }
    }

    @Test("A clip without a Shot Mark still sends two flags, both zero")
    func shotMarkFlags() throws {
        var clip = Self.contents[1]
        clip.shotMarks = 0
        let none = CardListing.encode([clip])
        clip.shotMarks = 1
        let one = CardListing.encode([clip])
        // The same length: the camera says which kinds of mark are set, not how many there are.
        #expect(none.count == one.count)
        #expect(try CardListing.decode(none).first?.shotMarks == 0)
        #expect(try CardListing.decode(one).first?.shotMarks == 1)
        // The flags as the camera sent them, after the rating, the lock and four unused bytes.
        let flags = 0x94 + 28 + 8 + 8 + 8 + 8 + 4 + 4 + 4
        #expect(Data(none[flags..<(flags + 6)]) == Data([2, 0, 0, 0, 0, 0]))
    }

    @Test("A card list cut at any byte throws, and deleted entries are skipped")
    func cardListTruncation() throws {
        let data = CardListing.encode(Self.contents)
        for length in 0..<data.count {
            #expect(throws: PTPDecodingError.self) { try CardListing.decode(data.prefix(length)) }
        }
        var deleted = Self.contents
        deleted[0].kind = .other(0)
        #expect(try CardListing.decode(CardListing.encode(deleted)) == [Self.contents[1]])
    }

    @Test("Card file names that could escape the folder are refused")
    func safeNames() {
        func name(_ path: String) -> String? { CardFile(id: 1, path: path, kind: .raw, size: 1).safeName }
        #expect(name("B:/DCIM/100MSDCF/DSC00001.ARW") == "DSC00001.ARW")
        for path in ["", "B:/", "B:/..", "B:/.hidden", "a\u{7}b", "x:y"] { #expect(name(path) == nil) }
    }

    @Test("Camera dates are read as the camera's own clock")
    func cameraClock() {
        let clock = CameraClock(milliseconds: 1_797_936_217_504)
        #expect(clock.description == "2026-12-22T10:43:37")
        #expect(CameraClock(day: "2026-12-22") == clock.startOfDay)
        #expect(clock.nextDay.dayDescription == "2026-12-23")
        for text in ["2026-13-01", "2026-02-30", "26-1-1", "today", "2026-12-22x"] { #expect(CameraClock(day: text) == nil) }
    }

    @Test("Upload dataset, install record and labels round trip")
    func looks() throws {
        let upload = LookUpload(name: "LUTTY.cube", file: Data([1, 2, 3]))
        #expect(try LookUpload(upload.encoded) == upload)
        #expect(Array(upload.encoded.prefix(24)) == [100, 0, 0, 0, 24, 0, 0, 0, 11, 0, 0, 0, 35, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0])
        for length in 0..<upload.encoded.count { #expect(throws: PTPDecodingError.self) { try LookUpload(upload.encoded.prefix(length)) } }
        let slot = try #require(LookSlot(16))
        #expect(Array(LookUpload.install(slot: slot)) == [0x64, 0, 0, 0, 0x10, 0])

        let list = CameraLabelList(kind: 3, type: .u16, labels: [.init(value: 2, text: "s709"),
                                                                 .init(value: 0x101, text: "User1:(No Import)"),
                                                                 .init(value: 0x110, text: "User16:My: look.cube")])
        #expect(try CameraLabelList.decode(CameraLabelList.encode([list])) == [list])
        #expect(CameraLookSlot(list.labels[0]) == nil)
        #expect(CameraLookSlot(list.labels[1])?.name == nil)
        #expect(CameraLookSlot(list.labels[2])?.name == "My: look.cube")
    }

    @Test("Random bytes never crash a decoder")
    func noise() {
        var state: UInt64 = 42
        func next() -> UInt8 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: state >> 33)
        }
        for round in 0..<400 {
            var data = Data((0..<(round % 200)).map { _ in next() })
            if round % 2 == 0, data.count > 8 { data.replaceSubrange(0..<8, with: [UInt8(round % 5), 0, 0, 0, 0, 0, 0, 0]) }
            _ = try? PTPProperty.decodeList(data)
            _ = try? CameraDeviceInfo(data)
            _ = try? PendingImageInfo(data)
            _ = try? LiveViewFrame(data)
            _ = try? CardListing.decode(data)
            _ = try? CardListing.dates(data)
            _ = try? CameraLabelList.decode(data)
            _ = try? LookUpload(data)
            _ = try? PTPContainer(data)
        }
    }

    @Test("The server list decodes byte for byte, writes one entry and never shows a password")
    func servers() throws {
        func text(_ text: String) -> [UInt8] { [UInt8(text.utf8.count), 0] + Array(text.utf8) }
        // Two entries laid out as the camera sends them: one in use, one never filled in.
        let entries: [UInt8] = [1, 0, 1] + text("Studio") + text("10.0.0.5") + [0x49, 0x08] + text("me") + [1] + text("") + [2] + text("in") + [1, 2, 1, 2]
            + [2, 0, 1] + text("") + text("") + [21, 0] + text("") + [0] + text("") + [2] + text("") + [1, 1, 1, 2]
        let body: [UInt8] = [0x66, 0, 0, 0, 2, 0, 0, 0] + entries
        let data = Data([8, 0, 0, 0, UInt8(body.count), 0, 0, 0] + body)
        let servers = try ServerList.decode(data)
        #expect(servers.map(\.name) == ["Studio", ""] && servers.map(\.isEmpty) == [false, true])
        #expect(servers[0].host == "10.0.0.5" && servers[0].port == 2121 && servers[0].user == "me" && servers[0].hasPassword)
        #expect(servers[0].isPassive && servers[0].folder == "in" && servers[0].hierarchy == 2 && servers[0].certificateError == 2)
        #expect(ServerList.encode(servers) == data)
        for count in 0..<data.count { #expect(throws: PTPDecodingError.self) { try ServerList.decode(data.prefix(count)) } }

        var own = servers[1]
        own.point(to: "192.168.1.2", port: 2121, user: "lutty", password: Secret("hush"))
        #expect(try ServerList.decode(ServerList.encode([own])) == [own])
        var dumped = ""
        dump(own, to: &dumped)
        #expect(!"\(own)".contains("hush") && !String(reflecting: own).contains("hush") && !dumped.contains("hush"))
    }

    @Test("Nothing that deletes, formats, resets or updates the camera can be named")
    func forbidden() {
        let operations: [UInt16] = [0x100B, 0x100D, 0x100F, 0x9210, 0x9212, 0x9227, 0x9228, 0x9232, 0x9250, 0x9252]
        for code in operations { #expect(PTPOperation(rawValue: code) == nil) }
        let controls: [UInt16] = [0xD2DA, 0xD2DB, 0xD2E2, 0xD2E8] + Array(0xD300...0xD311)
        for code in controls { #expect(CameraControl(rawValue: code) == nil) }
        #expect(LookSlot(0) == nil && LookSlot(17) == nil && LookSlot(0xFFFF) == nil)
        #expect(!CameraSetting.allCases.map(\.code).contains(0xE0D5))
    }
}

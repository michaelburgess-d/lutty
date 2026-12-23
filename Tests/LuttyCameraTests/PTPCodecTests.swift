import Foundation
@testable import LuttyCamera
import LuttyFoundationTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct PTPCodecTests {
    @Test("Commands, events, card lists and looks have the camera's own bytes")
    func command() throws {
        let data = PTPCommand(.connect, [1, 0, 0]).container(transaction: 7)
        #expect(Array(data) == [24, 0, 0, 0, 1, 0, 0x01, 0x92, 7, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])

        // Numbers are little-endian, and a read that would pass the end moves nothing.
        var reader = PTPReader(Data([0x01, 0x02, 0x03, 0x04, 0xFF]))
        #expect(try reader.u16() == 0x0201)
        #expect(try reader.u8() == 3)
        #expect(throws: PTPDecodingError.truncated(at: 3, needed: 4)) { try reader.u32() }
        #expect(try reader.u8() == 4)
        #expect(reader.remaining == 1)
        #expect(throws: PTPDecodingError.self) { try reader.skip(-1) }
        #expect(throws: PTPDecodingError.self) { try reader.seek(6) }

        // Events come with and without parameters.
        let changed = Data([0x10, 0, 0, 0, 4, 0, 0x03, 0xC2, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
        #expect(try PTPEvent(container: changed) == PTPEvent(PTPEventCode.propertyChanged, [0xFFFF_FFFF]))
        let captured = Data([0x0C, 0, 0, 0, 4, 0, 0x06, 0xC2, 0xFF, 0xFF, 0xFF, 0xFF])
        #expect(try PTPEvent(container: captured) == PTPEvent(PTPEventCode.captured))
        #expect(throws: PTPDecodingError.self) { try PTPEvent(container: changed.dropLast()) }
        #expect(throws: PTPDecodingError.self) { try PTPEvent(container: Data([4, 0, 0, 0])) }

        // A clip without a Shot Mark still sends two flags, both zero: they say which kinds are set, not how many marks.
        var clip = Self.contents[1]
        clip.shotMarks = 0
        let none = CardListing.encode([clip])
        clip.shotMarks = 1
        let one = CardListing.encode([clip])
        #expect(none.count == one.count)
        #expect(try CardListing.decode(none).first?.shotMarks == 0)
        #expect(try CardListing.decode(one).first?.shotMarks == 1)
        // As the camera sent them, after the rating, the lock and four unused bytes.
        let flags = 0x94 + 28 + 8 + 8 + 8 + 8 + 4 + 4 + 4
        #expect(Data(none[flags..<(flags + 6)]) == Data([2, 0, 0, 0, 0, 0]))

        let upload = LookUpload(name: "LUTTY.cube", file: Data([1, 2, 3]))
        #expect(try LookUpload(upload.encoded) == upload)
        #expect(Array(upload.encoded.prefix(24)) == [100, 0, 0, 0, 24, 0, 0, 0, 11, 0, 0, 0, 35, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0])
        #expect(Array(LookUpload.install(slot: try #require(LookSlot(16)))) == [0x64, 0, 0, 0, 0x10, 0])
        #expect(try CameraLabelList.decode(CameraLabelList.encode([Self.labels])) == [Self.labels])
        #expect(CameraLookSlot(Self.labels.labels[0]) == nil)
        #expect(CameraLookSlot(Self.labels.labels[1])?.name == nil)
        #expect(CameraLookSlot(Self.labels.labels[2])?.name == "My: look.cube")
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

    @Test("Replies that are cut, damaged or random throw and never crash a decoder")
    func noise() throws {
        let properties = PTPProperty.encodeList(Self.properties), contents = CardListing.encode(Self.contents)
        let upload = LookUpload(name: "LUTTY.cube", file: Data([1, 2, 3])).encoded
        expectEveryCutToThrow(properties, PTPProperty.decodeList)
        expectEveryCutToThrow(contents, CardListing.decode)
        expectEveryCutToThrow(upload, LookUpload.init(_:))
        #expect(throws: PTPDecodingError.self) { try PTPProperty.decodeList(properties + [0]) }
        var deleted = Self.contents
        deleted[0].kind = .other(0)
        #expect(try CardListing.decode(CardListing.encode(deleted)) == [Self.contents[1]], "Deleted entries are skipped")

        // Impossible counts and types throw before any memory is reserved.
        #expect(throws: PTPDecodingError.self) { try PTPProperty.decodeList(Data(repeating: 0xFF, count: 64)) }
        var writer = PTPWriter()
        writer.put(UInt64(1))
        for value in [UInt16(1), 0x0042] { writer.put(value) }
        writer.zeros(20)
        #expect(throws: PTPDecodingError.self) { try PTPProperty.decodeList(writer.data) }

        // A damaged overlay loses the overlay, a damaged picture throws.
        let frame = LiveViewFrame(jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]),
                                  focusBoxes: [LiveViewBox(centreX: 0.5, centreY: 0.5, width: 0.1, height: 0.1)])
        #expect(try LiveViewFrame(frame.encoded).focusBoxes.count == 1)
        var damaged = frame.encoded
        // The focus box count sits 8 bytes into the first group, which starts 56 bytes into the block at 16.
        damaged[16 + 56 + 8] = 0xFF
        damaged[16 + 56 + 9] = 0xFF
        let decoded = try LiveViewFrame(damaged)
        #expect(decoded.jpeg == frame.jpeg && decoded.focusBoxes.isEmpty)
        #expect(throws: PTPDecodingError.self) { try LiveViewFrame(Data(count: 1024)) }

        let decoders: [(Data) throws -> Any] = [
            PTPProperty.decodeList, CameraDeviceInfo.init(_:), PendingImageInfo.init(_:), LiveViewFrame.init(_:), CardListing.decode,
            CardListing.dates, CameraLabelList.decode, LookUpload.init(_:), PTPContainer.init(_:), ServerList.decode,
        ]
        func feed(_ data: Data) { for decode in decoders { _ = try? decode(data) } }
        // Real replies with each byte in turn at its extremes, so damage also reaches the counts and lengths deep inside.
        let info = CameraDeviceInfo(manufacturer: "Sony", model: "A", firmware: "1", operations: [1, 2], events: [3])
        let replies = [properties, contents, upload, frame.encoded, info.encoded, CameraLabelList.encode([Self.labels]),
                       PendingImageInfo(format: 0x3801, size: 9, name: "DSC00001.JPG").encoded, CardListing.encode(dates: [.init(milliseconds: 0)]),
                       ServerList.encode([CameraServer(id: 1, name: "Studio", host: "10.0.0.5", user: "me", folder: "in"), CameraServer(id: 2)])]
        for reply in replies {
            for index in reply.indices {
                for value: UInt8 in [0, 0x7F, 0xFF] {
                    var bytes = reply
                    bytes[index] = value
                    feed(bytes)
                }
            }
        }
        var state: UInt64 = 42
        func next() -> UInt8 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return UInt8(truncatingIfNeeded: state >> 33)
        }
        for round in 0..<400 {
            var data = Data((0..<(round % 200)).map { _ in next() })
            feed(data)
            // Behind a header that a server list, a settings list or a label list may have.
            _ = try? ServerList.decode(Data([8, 0, 0, 0, 0, 0, 0, 0, 0x66, 0, 0, 0, UInt8(round % 5), 0, 0, 0]) + data)
            _ = try? CameraLabelList.decode(Data([8, 0, 0, 0, 0, 0, 0, 0, UInt8(round % 5), 0, 0, 0]) + data)
            guard data.count > 8 else { continue }
            data.replaceSubrange(0..<8, with: [UInt8(round % 5), 0, 0, 0, 0, 0, 0, 0])
            feed(data)
        }
    }

    static let labels = CameraLabelList(kind: 3, type: .u16, labels: [.init(value: 2, text: "s709"),
                                                                      .init(value: 0x101, text: "User1:(No Import)"),
                                                                      .init(value: 0x110, text: "User16:My: look.cube")])

    /// A reply cut short at any byte is an error. Read as a shorter list, it would hide settings or photos.
    private func expectEveryCutToThrow<Reply>(_ data: Data, _ decode: (Data) throws -> Reply) {
        for length in 0..<data.count {
            #expect(throws: PTPDecodingError.self, "\(Reply.self), \(length) bytes") { try decode(data.prefix(length)) }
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
        expectEveryCutToThrow(data, ServerList.decode)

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

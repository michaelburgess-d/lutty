import Foundation

/// Builds the metadata of a Sony clip or raw file in code. No recorded media and no Sony table is stored in the repo.
enum SonyFixture {
    static func be(_ value: Int, _ bytes: Int) -> [UInt8] {
        (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * (bytes - 1 - $0))) }
    }

    static func le(_ value: Int, _ bytes: Int) -> [UInt8] { be(value, bytes).reversed() }

    static func hex(_ text: String) -> [UInt8] {
        let digits = Array(text.filter(\.isHexDigit))
        return stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...$0 + 1]), radix: 16)! }
    }

    /// Joins parts one by one: long `+` chains of arrays are slow to type-check.
    static func join(_ parts: [UInt8]...) -> [UInt8] { parts.flatMap { $0 } }

    static func box(_ type: String, _ payload: [UInt8]...) -> [UInt8] {
        let body = payload.flatMap { $0 }
        return be(body.count + 8, 4) + Array(type.utf8) + body
    }

    // MARK: XML

    static func xml(gamma: String = "s-log3-cine", gamut: String = "s-gamut3-cine", frames: Int = 250,
                    capture: String = "25.00p", format: String = "25p", marks: [(Int, String)] = [], gyro: String = "start",
                    look: String? = nil, prologue: String = "") -> [UInt8] {
        let packets = ([(0, "_RecStart")] + marks).map { frame, text in
            let value = ([UInt8(text.utf8.count)] + Array(text.utf8)).map { String(format: "%02X", $0) }.joined()
            return #"<KlvPacket key="060E2B34010101050301020A02000000" frameCount="\#(frame)" lengthValue="\#(value)" status="spot"/>"#
        }.joined()
        let files = look.map { #"<RelevantFiles><RelatedTo file="\#($0)" rel="LUT"/></RelevantFiles>"# } ?? ""
        return Array("""
            <?xml version="1.0" encoding="UTF-8"?>\(prologue)
            <NonRealTimeMeta xmlns="urn:schemas-professionalDisc:nonRealTimeMeta:ver.2.20" lastUpdate="2026-01-01T00:00:10Z">
            <Duration value="\(frames)"/><KlvPacketTable>\(packets)</KlvPacketTable>
            <VideoFormat><VideoFrame videoCodec="AVC" captureFps="\(capture)" formatFps="\(format)"/></VideoFormat>
            <Device manufacturer="Sony" modelName="ILCE-7CM2" serialNo="1234567"/><Lens modelName="FE 35mm F1.8"/>
            <RecordingMode type="normal"/><AcquisitionRecord><Group name="CameraUnitMetadataSet">
            <Item name="CaptureGammaEquation" value="\(gamma)"/><Item name="CaptureColorPrimaries" value="\(gamut)"/>
            <Item name="CodingEquations" value="rec709"/></Group>
            <ChangeTable name="Gyroscope"><Event frameCount="0" status="\(gyro)"/></ChangeTable></AcquisitionRecord>
            \(files)</NonRealTimeMeta>
            """.utf8) + [UInt8](repeating: 0, count: 7)
    }

    // MARK: rtmd

    static let slog3Cine = "060E2B34 04010106 0E060401 01010605", sgamut3Cine = "060E2B34 04010106 0E060401 01030105"
    static let slog3 = "060E2B34 04010106 0E060401 01010604", sgamut3 = "060E2B34 04010106 0E060401 01030104"
    static let rec709Gamma = "060E2B34 04010101 04010101 01020000", rec709Gamut = "060E2B34 04010106 04010101 03030000"

    static func set(_ items: [(UInt16, [UInt8])]) -> [UInt8] {
        let body = items.flatMap { join(be(Int($0.0), 2), be($0.1.count, 2), $0.1) }
        return join(hex("060E2B34 02530101 0C020101 02010000"), [0x83], be(body.count, 3), body)
    }

    static func frame(gamma: String = slog3Cine, gamut: String = sgamut3Cine, gyroSamples: Int = 2, size: Int = 1024) -> [UInt8] {
        var bytes = be(0x1C, 2) + [UInt8](repeating: 0, count: 26)
        // f/1.8, 85 mm, 1/101 s, ISO 800, 4000 K, and a serial number that must be dropped.
        bytes += set([(0x8000, hex("E4BF")), (0x8005, hex("C352"))])
        bytes += set([(0x8106, be(50, 4) + be(1, 4)), (0x8109, be(1, 4) + be(101, 4)), (0x810B, be(800, 2)),
                      (0x810E, be(4000, 2)), (0x3210, hex(gamma)), (0x3219, hex(gamut)), (0x8114, Array("SECRET".utf8))])
        bytes += set([(0xE000, [UInt8](repeating: 1, count: 16)), (0xE435, be(2000, 4)), (0xE439, hex("428C0000")),
                      (0xE43B, be(gyroSamples, 4) + be(6, 4) + [UInt8](repeating: 0, count: gyroSamples * 6))])
        return bytes + [UInt8](repeating: 0, count: max(0, size - bytes.count))
    }

    /// A frame with everything stabilisation needs: a 1920 × 1080 crop from the middle of the sensor, a lens of `focal`
    /// pixels, and a readout that starts 10 ms into the frame. `gyro` is in degrees a second as the camera writes it,
    /// `shift` in nanometres and `roll` in degrees, all at a time in seconds from the start of the clip.
    static func motionFrame(_ index: Int, rate: Int = 25, focal: Double = 1500, readout: Double = 0.02, bias: [Int]? = nil,
                            axes: String = "0430", leaving: Set<UInt16> = [],
                            gyro: (Double) -> [Double] = { _ in [0, 0, 0] }, shift: (Double) -> [Double] = { _ in [0, 0] },
                            roll: (Double) -> Double = { _ in 0 }) -> [UInt8] {
        let start = Double(index) / Double(rate), lag = -0.00336, scale = 1000.0
        let turns = (0..<2000 / rate).flatMap { sample -> [UInt8] in
            let rates = gyro(start + lag + Double(sample) / 2000)
            return (0..<3).flatMap { be(Int((rates[$0] * scale).rounded()) + (bias?[$0] ?? 0), 2) }
        }
        let steps = 200 / rate
        let times = (0..<steps).map { Double($0) / 200 }
        let shifts = times.flatMap { time in
            join(be(Int(time * 1e6), 4), shift(start + time).flatMap { be(Int($0.rounded()), 4) }, be(0, 4))
        }
        let rolls = times.flatMap { join(be(Int($0 * 1e6), 4), be(0, 4), be(Int((roll(start + $0) * 1000).rounded()), 2)) }
        var items: [(UInt16, [UInt8])] = [
            (0x8106, be(rate, 4) + be(1, 4)), (0xE405, be(7008, 2) + be(3942, 2)), (0xE407, be(5120, 2) + be(5120, 2)), (0xE408, be(16, 4)),
            (0xE409, be((7008 - 1920) * 8, 4) + be((3942 - 1080) * 8, 4)), (0xE40A, be(1920 * 16, 4) + be(1080 * 16, 4)),
            (0xE40C, be(11_000, 4)), (0xE40D, be(2000, 4)), (0xE40E, be(Int(readout * 1e6), 4)),
            (0xE40F, be(steps, 4) + be(16, 4) + shifts), (0xE410, be(0, 8) + be(Int(focal * 5120), 4)),
            (0xE435, be(2000, 4)), (0xE437, be(Int(lag * 1e6), 4)), (0xE439, be(Int(Float(scale).bitPattern), 4)), (0xE43A, hex(axes)),
            (0xE43B, be(2000 / rate, 4) + be(6, 4) + turns), (0xE450, be(steps, 4) + be(10, 4) + rolls),
        ]
        if let bias { items += [(0xE43D, bias.flatMap { be($0, 2) }), (0xE43E, hex("8000"))] }
        return be(0x1C, 2) + [UInt8](repeating: 0, count: 26) + set(items.filter { !leaving.contains($0.0) })
    }

    // MARK: Clip

    struct Clip {
        var brand = "XAVC"
        var xml: [UInt8]? = SonyFixture.xml()
        var frames: [[UInt8]] = [SonyFixture.frame()]
        /// Samples in each chunk but the last.
        var samplesPerChunk = 2
        var largeOffsets = false
        var look: [UInt8]?
        /// Frame count of a video track at 25 frames a second.
        var videoFrames: Int?

        var bytes: [UInt8] {
            let header = box("ftyp", Array(brand.utf8), be(0, 4), Array("mp42".utf8))
            var result = header + box("mdat", frames.flatMap { $0 })
            var tracks: [UInt8] = []
            if let videoFrames { tracks += videoTrack(videoFrames) }
            if !frames.isEmpty { tracks += metadataTrack(start: header.count + 8) }
            result += box("moov", box("mvhd", [UInt8](repeating: 0, count: 100)), tracks)
            if let xml { result += box("meta", be(0, 4), metaChildren(xml)) }
            return result
        }

        private func metaChildren(_ xml: [UInt8]) -> [UInt8] {
            var children = box("hdlr", be(0, 8), Array("nrtm".utf8), be(0, 8))
            if let look {
                // The look is the second item, so its offset inside `idat` is not zero.
                func entry(_ id: Int, _ name: String) -> [UInt8] {
                    box("infe", be(0, 4), be(id, 2), be(0, 2), Array("\(name)\0application/octet-stream\0".utf8))
                }
                func location(_ id: Int, _ offset: Int, _ length: Int) -> [UInt8] {
                    join(be(id, 2), be(1, 2), be(0, 2), be(1, 2), be(offset, 4), be(length, 4))
                }
                children += box("iinf", be(0, 4), be(2, 2), entry(7, "Lens profile"), entry(9, "Look Control data"))
                children += box("iloc", hex("01000000 4400"), be(2, 2), location(7, 0, 5), location(9, 5, look.count))
                children += box("idat", [1, 2, 3, 4, 5], look)
            }
            return children + box("xml ", be(0, 4), xml)
        }

        private func metadataTrack(start: Int) -> [UInt8] {
            let uniform = Set(frames.map(\.count)).count == 1
            var offsets: [Int] = [], offset = start
            for (index, frame) in frames.enumerated() {
                if index.isMultiple(of: samplesPerChunk) { offsets.append(offset) }
                offset += frame.count
            }
            let left = frames.count % samplesPerChunk
            var groups = join(be(1, 4), be(frames.count < samplesPerChunk ? left : samplesPerChunk, 4), be(1, 4))
            if left > 0, offsets.count > 1 { groups += join(be(offsets.count, 4), be(left, 4), be(1, 4)) }
            let sizes = uniform ? [] : frames.flatMap { be($0.count, 4) }
            let table = join(
                box("stsd", be(0, 4), be(1, 4), box("rtmd", be(1, 8))),
                box("stsz", be(0, 4), be(uniform ? frames[0].count : 0, 4), be(frames.count, 4), sizes),
                box("stsc", be(0, 4), be(groups.count / 12, 4), groups),
                box(largeOffsets ? "co64" : "stco", be(0, 4), be(offsets.count, 4),
                    offsets.flatMap { be($0, largeOffsets ? 8 : 4) }))
            return box("trak", box("mdia", box("hdlr", be(0, 8), Array("meta".utf8)), box("minf", box("stbl", table))))
        }

        private func videoTrack(_ count: Int) -> [UInt8] {
            let table = join(box("stsd", be(0, 4), be(1, 4), box("avc1", be(0, 8))),
                             box("stsz", be(0, 4), be(0, 4), be(count, 4)))
            return box("trak", box("mdia", box("mdhd", be(0, 12), be(2500, 4), be(count * 100, 4), be(0, 4)),
                                   box("hdlr", be(0, 8), Array("vide".utf8)), box("minf", box("stbl", table))))
        }
    }

    // MARK: Look

    /// A look item whose table inverts its input, with tagged values and block header as the camera writes them.
    static func look(name: String = "My Look.cube", size: Int = 3, value: (Float) -> Float = { 1 - $0 }) -> [UInt8] {
        func float(_ value: Float) -> [UInt8] { be(Int(value.bitPattern), 4) }
        var table: [UInt8] = []
        for blue in 0..<size { for green in 0..<size { for red in 0..<size {
            for channel in [red, green, blue] { table += float(value(Float(channel) / Float(size - 1))) }
        } } }
        var block = Array("SONYBCUB".utf8) + [UInt8](repeating: 0, count: 0xD00 - 8)
        func put(_ offset: Int, _ bytes: [UInt8]) { block.replaceSubrange(offset..<offset + bytes.count, with: bytes) }
        put(0x80, be(size, 4)); put(0x84, be(1, 4)); put(0x88, be(0xD00, 4)); put(0x8C, be(table.count, 4))
        put(0x90, [0, 0, 0, 1, 1, 1].flatMap(float))
        put(0x100, Array(name.utf8) + [0])
        block += table
        let values = join(hex("FE00 83000001 01"), hex("FE01 83"), be(block.count, 3), block)
        let group = join(hex("060E2B34 02130101 0E060C02 01020242"), [0x83], be(values.count, 3), values)
        return join(be(group.count + 12, 4), Array("ELUT".utf8), be(0, 4), group)
    }

    // MARK: ARW

    /// A little-endian TIFF with the directories of a Sony raw file and a JPEG in the third one.
    static func raw(make: String = "SONY", orientation: Int = 1, focus: [Int]? = [7008, 4672, 1752, 1168],
                    frame: [UInt8]? = hex("4000 4900 0101"), jpeg: [UInt8] = hex("FFD8 0102 FFD9"),
                    jpegLength: Int? = nil) -> [UInt8] {
        var file = join(hex("49492A00"), le(8, 4), [UInt8](repeating: 0, count: 2040))
        func put(_ offset: Int, _ bytes: [UInt8]) { file.replaceSubrange(offset..<offset + bytes.count, with: bytes) }
        func directory(_ offset: Int, _ entries: [(Int, Int, Int, [UInt8])], next: Int = 0) {
            let list = entries.flatMap { tag, type, count, field in
                join(le(tag, 2), le(type, 2), le(count, 4), field, [UInt8](repeating: 0, count: 4 - field.count))
            }
            put(offset, join(le(entries.count, 2), list, le(next, 4)))
        }
        put(1000, Array(make.utf8) + [0])
        put(1100, jpeg)
        directory(8, [(0x010F, 2, 5, le(1000, 4)), (0x0112, 3, 1, le(orientation, 2)), (0x0201, 4, 1, le(1100, 4)),
                      (0x0202, 4, 1, le(jpeg.count, 4)), (0x8769, 4, 1, le(400, 4))], next: 200)
        directory(200, [(0x0201, 4, 1, le(1100, 4)), (0x0202, 4, 1, le(jpeg.count, 4))], next: 300)
        directory(300, [(0x0100, 3, 1, le(7008, 2)), (0x0101, 3, 1, le(4672, 2)), (0x0201, 4, 1, le(1100, 4)),
                        (0x0202, 4, 1, le(jpegLength ?? jpeg.count, 4))])
        directory(400, [(0x927C, 7, 600, le(500, 4))])
        var note: [(Int, Int, Int, [UInt8])] = [(0xB020, 2, 16, le(1200, 4))]
        put(1200, Array("Standard".utf8))
        if let focus {
            put(1220, focus.flatMap { le($0, 2) })
            note.append((0x2027, 3, 4, le(1220, 4)))
        }
        if let frame {
            put(1240, frame)
            note.append((0x2037, 7, 6, le(1240, 4)))
        }
        directory(500, note)
        return file
    }
}

import Foundation

/// The parts of an MP4 or QuickTime file that hold Sony's metadata. AVFoundation hides both the file-level `meta`
/// box and the `rtmd` track, so they are read directly. `MP4Location` reads the movie's user data through it as well.
/// Every size and count comes from an untrusted file.
struct SonyMP4 {
    struct Box {
        let type: String
        let payload: Range<Int64>
    }

    /// Far above any camera file. A fragmented movie has thousands of top-level boxes and no Sony metadata.
    private static let maximumBoxes = 256
    private static let maximumXML = 1 << 20
    private static let maximumTable = 16 << 20

    let source: SonyByteSource
    /// The file's major brand is Sony's `XAVC`.
    let isXAVC: Bool
    private let movie: Range<Int64>?
    private let meta: Range<Int64>?

    init?(_ source: SonyByteSource) throws {
        self.source = source
        let top = try Self.boxes(in: 0..<source.size, of: source)
        guard let first = top.first, ["ftyp", "wide", "moov", "mdat", "free", "skip"].contains(first.type) else { return nil }
        isXAVC = try top.first { $0.type == "ftyp" }
            .flatMap { try source.prefix(of: $0.payload, count: 4) }.map { $0 == Array("XAVC".utf8) } ?? false
        movie = top.first { $0.type == "moov" }?.payload
        // The version and flags come before the children of a file-level `meta`.
        var found: Range<Int64>?
        for box in top where box.type == "meta" && box.payload.count > 4 {
            let children = box.payload.lowerBound + 4..<box.payload.upperBound
            if try Self.handler(in: children, of: source) == "nrtm" { found = children; break }
        }
        meta = found
    }

    private static func boxes(in range: Range<Int64>, of source: SonyByteSource) throws -> [Box] {
        var result: [Box] = []
        var offset = range.lowerBound
        while range.upperBound - offset >= 8, result.count < maximumBoxes {
            guard let header = try source.prefix(of: offset..<range.upperBound, count: 16),
                  let size = header.u32(0), let type = String(bytes: header[4..<8], encoding: .isoLatin1) else { break }
            var length = Int64(size)
            var headerLength: Int64 = 8
            if size == 1 {
                guard let large = header.sonyInteger(at: 8, bytes: 8), large <= UInt64(Int64.max) else { break }
                length = Int64(large)
                headerLength = 16
            } else if size == 0 {
                length = range.upperBound - offset
            }
            guard length >= headerLength, length <= range.upperBound - offset else { break }
            result.append(Box(type: type, payload: offset + headerLength..<offset + length))
            offset += length
        }
        return result
    }

    private func child(_ path: String..., in range: Range<Int64>) throws -> Range<Int64>? {
        var range = range
        for type in path {
            guard let box = try Self.boxes(in: range, of: source).first(where: { $0.type == type }) else { return nil }
            range = box.payload
        }
        return range
    }

    private static func handler(in range: Range<Int64>, of source: SonyByteSource) throws -> String? {
        guard let box = try boxes(in: range, of: source).first(where: { $0.type == "hdlr" }) else { return nil }
        return try source.prefix(of: box.payload, count: 12)?.asciiText(8, 4)
    }

    /// The start of the first box of this type in the movie's user data.
    func userData(_ type: String, limit: Int) throws -> [UInt8]? {
        guard let movie, let box = try child("udta", type, in: movie) else { return nil }
        return try source.prefix(of: box, count: limit)
    }

    /// Container comment text from the movie's metadata (`moov/udta/meta/ilst/©cmt`, `moov/udta/©cmt`,
    /// `moov/meta/ilst/©cmt`, or `moov/meta/keys` + `ilst` for `com.apple.quicktime.comment`).
    /// Reads only bounded box headers and the comment payload, never scanning `mdat` or `covr`.
    func comment(limit: Int = 1024) throws -> String? {
        guard let movie else { return nil }
        if let udta = try child("udta", in: movie) {
            if let meta = try child("meta", in: udta),
               let text = try metaComment(in: meta, limit: limit) {
                return text
            }
            if let direct = try child("\u{A9}cmt", in: udta),
               let bytes = try source.prefix(of: direct, count: limit),
               let text = Self.quickTimeComment(bytes) {
                return text
            }
        }
        if let meta = try child("meta", in: movie),
           let text = try metaComment(in: meta, limit: limit) {
            return text
        }
        return nil
    }

    private func metaComment(in metaPayload: Range<Int64>, limit: Int) throws -> String? {
        let children = try metaChildren(in: metaPayload)
        if let ilst = children.first(where: { $0.type == "ilst" })?.payload {
            if let cmt = try child("\u{A9}cmt", "data", in: ilst),
               let bytes = try source.prefix(of: cmt, count: limit),
               let text = Self.ilstDataText(bytes) {
                return text
            }
            if let keysBox = children.first(where: { $0.type == "keys" })?.payload,
               keysBox.count <= 16_384,
               let keysBytes = try source.read(at: keysBox.lowerBound, count: Int(keysBox.count)),
               let index = Self.mdtaCommentKeyIndex(in: keysBytes),
               let indexType = Self.fourCharIndex(index),
               let entry = try child(indexType, "data", in: ilst),
               let bytes = try source.prefix(of: entry, count: limit),
               let text = Self.ilstDataText(bytes) {
                return text
            }
        }
        return nil
    }

    /// ISO BMFF `meta` begins with a 4-byte version/flags header; QuickTime `meta` sometimes omits it.
    private func metaChildren(in range: Range<Int64>) throws -> [Box] {
        if range.count >= 12 {
            let fullBox = try Self.boxes(in: range.lowerBound + 4..<range.upperBound, of: source)
            if fullBox.contains(where: { $0.type == "hdlr" || $0.type == "ilst" || $0.type == "keys" }) {
                return fullBox
            }
        }
        return try Self.boxes(in: range, of: source)
    }

    private static func ilstDataText(_ bytes: [UInt8]) -> String? {
        guard bytes.count > 8, let dataType = bytes.u32(0) else { return nil }
        let payload = Array(bytes[8...])
        let text: String?
        switch dataType {
        case 0, 1:
            text = String(bytes: payload, encoding: .utf8)
        case 2:
            text = String(bytes: payload, encoding: .utf16BigEndian)
        default:
            return nil
        }
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func quickTimeComment(_ bytes: [UInt8]) -> String? {
        guard !bytes.isEmpty else { return nil }
        if let length = bytes.u16(0), length > 0, 4 + length <= bytes.count,
           let slice = bytes.slice(4, length),
           let text = String(bytes: slice, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            return text
        }
        guard let raw = String(bytes: bytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return raw
    }

    /// 1-based key index for `com.apple.quicktime.comment` in a QuickTime `keys` box.
    private static func mdtaCommentKeyIndex(in table: [UInt8]) -> Int? {
        guard let count = table.u32(4), count > 0, count <= maximumBoxes else { return nil }
        var offset = 8
        for index in 1...count {
            guard let size = table.u32(offset), size >= 8, offset + size <= table.count else { break }
            let namespace = table.asciiText(offset + 4, 4)
            let nameLength = size - 8
            if namespace == "mdta",
               let nameBytes = table.slice(offset + 8, nameLength),
               let name = String(bytes: nameBytes, encoding: .utf8),
               name == "com.apple.quicktime.comment" {
                return index
            }
            offset += size
        }
        return nil
    }

    private static func fourCharIndex(_ index: Int) -> String? {
        guard index > 0, index <= Int(UInt32.max) else { return nil }
        let value = UInt32(index)
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ]
        return String(bytes: bytes, encoding: .isoLatin1)
    }

    // MARK: File-level metadata

    /// The bytes of the embedded `NonRealTimeMeta` document.
    func xml() throws -> [UInt8]? {
        guard let meta, let box = try child("xml ", in: meta), (5...Int64(Self.maximumXML)).contains(Int64(box.count))
        else { return nil }
        return try source.read(at: box.lowerBound + 4, count: Int(box.count) - 4)
    }

    /// The bytes of the `meta` item with this name, or nil when there is none or it is larger than `limit`.
    func item(named name: String, limit: Int) throws -> [UInt8]? {
        guard let range = try itemRange(named: name), range.count <= limit else { return nil }
        return try source.read(at: range.lowerBound, count: Int(range.count))
    }

    func hasItem(named name: String) throws -> Bool { try itemRange(named: name) != nil }

    private func itemRange(named name: String) throws -> Range<Int64>? {
        guard let meta else { return nil }
        let children = try Self.boxes(in: meta, of: source)
        func table(_ type: String) throws -> [UInt8]? {
            guard let box = children.first(where: { $0.type == type }), box.payload.count <= 65_536 else { return nil }
            return try source.read(at: box.payload.lowerBound, count: Int(box.payload.count))
        }
        guard let names = try table("iinf"), let locations = try table("iloc"),
              let data = children.first(where: { $0.type == "idat" })?.payload,
              let id = Self.itemID(named: name, in: names),
              let extent = Self.extent(of: id, in: locations),
              extent.length > 0, extent.offset <= data.count, extent.length <= Int64(data.count) - extent.offset
        else { return nil }
        let start = data.lowerBound + extent.offset
        return start..<start + extent.length
    }

    private static func itemID(named name: String, in table: [UInt8]) -> Int? {
        guard let version = table.first else { return nil }
        var offset = version == 0 ? 6 : 8
        while let size = table.u32(offset), size >= 12, let entry = table.slice(offset, size) {
            offset += size
            guard entry.asciiText(4, 4) == "infe" else { continue }
            // Version 2 adds a four-byte item type before the name; version 3 also widens the item number.
            let id: Int?, text: Int
            switch entry[8] {
            case 0, 1: (id, text) = (entry.u16(12), 16)
            case 2: (id, text) = (entry.u16(12), 20)
            default: (id, text) = (entry.u32(12), 22)
            }
            if entry.count > text, Array(entry[text...]).nulTerminatedText == name { return id }
        }
        return nil
    }

    /// An item stored in one piece inside `idat` (construction method 1), which is how Sony writes them.
    private static func extent(of id: Int, in table: [UInt8]) -> (offset: Int64, length: Int64)? {
        guard let version = table.first, version <= 2, let sizes = table.u16(4) else { return nil }
        let offsetSize = sizes >> 12, lengthSize = sizes >> 8 & 15, baseSize = sizes >> 4 & 15
        let indexSize = version == 0 ? 0 : sizes & 15
        let numberSize = version == 2 ? 4 : 2
        var cursor = 6
        func next(_ bytes: Int) -> Int64? {
            guard let value = table.sonyInteger(at: cursor, bytes: bytes), value <= UInt64(Int64.max / 4) else { return nil }
            cursor += bytes
            return Int64(value)
        }
        guard let count = next(numberSize) else { return nil }
        for _ in 0..<count {
            guard let item = next(numberSize), let method = version == 0 ? 0 : next(2), next(2) != nil,
                  let base = next(baseSize), let extents = next(2), extents <= 256 else { return nil }
            for index in 0..<extents {
                guard next(indexSize) != nil, let offset = next(offsetSize), let length = next(lengthSize) else { return nil }
                if item == id {
                    return method & 15 == 1 && extents == 1 && index == 0 ? (base + offset, length) : nil
                }
            }
        }
        return nil
    }

    // MARK: Tracks

    /// Frame count and rate of the first video track, to check that a sidecar describes this movie.
    func videoTiming() throws -> (frames: Int, rate: Double)? {
        for media in try mediaBoxes() where try Self.handler(in: media, of: source) == "vide" {
            guard let header = try child("mdhd", in: media).flatMap({ try source.prefix(of: $0, count: 32) }),
                  let sizes = try child("minf", "stbl", "stsz", in: media).flatMap({ try source.prefix(of: $0, count: 12) }),
                  let frames = sizes.u32(8), frames > 0 else { return nil }
            let long = header.first == 1
            guard let scale = header.u32(long ? 20 : 12),
                  let duration = header.sonyInteger(at: long ? 24 : 16, bytes: long ? 8 : 4), scale > 0, duration > 0
            else { return nil }
            return (frames, Double(frames) * Double(scale) / Double(duration))
        }
        return nil
    }

    private func mediaBoxes() throws -> [Range<Int64>] {
        guard let movie else { return [] }
        return try Self.boxes(in: movie, of: source).filter { $0.type == "trak" }
            .compactMap { try child("mdia", in: $0.payload) }
    }

    /// The sample table of the `rtmd` track.
    func frameMetadataTrack() throws -> SampleTable? {
        for media in try mediaBoxes() {
            guard let table = try child("minf", "stbl", in: media),
                  let description = try child("stsd", in: table),
                  try source.prefix(of: description, count: 16)?.asciiText(12, 4) == "rtmd" else { continue }
            return try sampleTable(in: table)
        }
        return nil
    }

    /// The metadata recorded with the first frame.
    func firstFrame(prefix: Int = SonyFrameMetadataReader.headerLength) throws -> SonyFrameMetadata? {
        var frame: SonyFrameMetadata?
        try frameMetadataTrack()?.forEachRange { _, range in
            frame = try source.prefix(of: range, count: prefix).map(SonyFrameMetadata.init)
            return false
        }
        return frame?.tags.isEmpty == false ? frame : nil
    }

    private func sampleTable(in range: Range<Int64>) throws -> SampleTable? {
        let boxes = try Self.boxes(in: range, of: source)
        func table(_ type: String) throws -> [UInt8]? {
            guard let box = boxes.first(where: { $0.type == type }), box.payload.count <= Self.maximumTable else { return nil }
            return try source.read(at: box.payload.lowerBound, count: Int(box.payload.count))
        }
        guard let sizes = try table("stsz"), let groups = try table("stsc") else { return nil }
        if let offsets = try table("stco") {
            return SampleTable(sizes: sizes, groups: groups, offsets: offsets, offsetBytes: 4)
        }
        guard let offsets = try table("co64") else { return nil }
        return SampleTable(sizes: sizes, groups: groups, offsets: offsets, offsetBytes: 8)
    }

    /// `stsz`, `stsc` and `stco` or `co64`, kept as bytes so a false entry count reserves nothing.
    struct SampleTable {
        let count: Int
        private let sizes: [UInt8]
        private let groups: [UInt8]
        private let offsets: [UInt8]
        private let offsetBytes: Int

        fileprivate init?(sizes: [UInt8], groups: [UInt8], offsets: [UInt8], offsetBytes: Int) {
            guard let count = sizes.u32(8), count > 0 else { return nil }
            self.count = count
            self.sizes = sizes
            self.groups = groups
            self.offsets = offsets
            self.offsetBytes = offsetBytes
        }

        /// The file range of each sample in order, until `body` returns false or an entry is missing.
        func forEachRange(_ body: (Int, Range<Int64>) throws -> Bool) rethrows {
            let uniform = sizes.u32(4) ?? 0
            var sample = 0
            var chunk = 1
            var group = 0
            while sample < count, let raw = offsets.sonyInteger(at: 8 + (chunk - 1) * offsetBytes, bytes: offsetBytes),
                  raw <= UInt64(Int64.max / 2) {
                while let next = groups.u32(8 + (group + 1) * 12), next <= chunk { group += 1 }
                guard let first = groups.u32(8 + group * 12), first <= chunk,
                      let perChunk = groups.u32(12 + group * 12), perChunk > 0 else { return }
                var offset = Int64(raw)
                for _ in 0..<min(perChunk, count - sample) {
                    guard let size = uniform > 0 ? uniform : sizes.u32(12 + sample * 4), size > 0,
                          try body(sample, offset..<offset + Int64(size)) else { return }
                    offset += Int64(size)
                    sample += 1
                }
                chunk += 1
            }
        }
    }
}

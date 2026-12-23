import CoreGraphics
import Foundation

/// What a Sony ARW holds beside its raw pixels: the point the camera focused on, and a full-size JPEG that Image I/O does
/// not offer. Reads the TIFF directories only, never the raw data.
public struct SonyRawFile: Equatable, Sendable {
    /// The camera's focus position, in sensor orientation with the origin at the top left.
    public struct Focus: Equatable, Sendable {
        /// Centre, from 0 to 1 across and down.
        public let point: CGPoint
        /// Size of the focus frame relative to the image. Nil when the camera did not record one.
        public let frame: CGSize?

        /// The focus frame, or the bare point when it has none, in Vision's coordinates: from 0 to 1 with the origin at the
        /// lower left, after turning the picture upright by its EXIF `orientation`.
        public func visionRect(orientation: Int) -> CGRect {
            let size = frame ?? .zero
            let rect = CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !rect.isNull else { return .null }
            // Corner to corner through the EXIF turn or flip, still top left.
            func upright(_ p: CGPoint) -> CGPoint {
                switch orientation {
                case 2: CGPoint(x: 1 - p.x, y: p.y)
                case 3: CGPoint(x: 1 - p.x, y: 1 - p.y)
                case 4: CGPoint(x: p.x, y: 1 - p.y)
                case 5: CGPoint(x: p.y, y: p.x)
                case 6: CGPoint(x: 1 - p.y, y: p.x)
                case 7: CGPoint(x: 1 - p.y, y: 1 - p.x)
                case 8: CGPoint(x: p.y, y: 1 - p.x)
                default: p
                }
            }
            let a = upright(rect.origin), b = upright(CGPoint(x: rect.maxX, y: rect.maxY))
            return CGRect(x: min(a.x, b.x), y: 1 - max(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        }
    }

    public let focus: Focus?
    /// EXIF orientation, 1 to 8. The full-size JPEG has the sensor's orientation too.
    public let orientation: Int
    /// The creative look or picture profile the camera applied to its JPEG, such as `Standard`.
    public let creativeLook: String?
    /// Pixel size of the full-size JPEG, or nil when the file has none.
    public let fullSizeJPEGSize: CGSize?
    let fullSizeJPEG: Range<Int64>?
    /// The camera model, such as `ILCE-7M4`.
    let model: String?
    /// The JPEG of about 1616 pixels that the camera shows for this photo.
    let screenJPEG: Range<Int64>?

    /// Reads the directories of the ARW at `url`, or returns nil when it is not one. Runs on a reader queue rather than the
    /// caller's actor.
    public static func read(_ url: URL) async throws -> SonyRawFile? {
        try await read(url, on: MediaReaderQueue("sony.raw"))
    }

    /// The bytes of the full-size JPEG, usually 1 to 7 MB. Decode them with Image I/O and apply `orientation`.
    public static func fullSizeJPEG(of url: URL) async throws -> Data? {
        try await fullSizeJPEG(of: url, on: MediaReaderQueue("sony.raw"))
    }

    private static let directoryLimit = 1 << 20
    private static let maximumJPEG = 64 << 20

    private static func read(_ url: URL, on queue: isolated MediaReaderQueue) throws -> SonyRawFile? {
        try SonyByteSource.open(url, limit: directoryLimit).flatMap(SonyRawFile.init)
    }

    private static func fullSizeJPEG(of url: URL, on queue: isolated MediaReaderQueue) throws -> Data? {
        guard let source = try SonyByteSource.open(url, limit: directoryLimit + maximumJPEG),
              let range = try SonyRawFile(source)?.fullSizeJPEG else { return nil }
        return try source.read(at: range.lowerBound, count: Int(range.count)).map { Data($0) }
    }

    init?(_ source: SonyByteSource) throws {
        // Little-endian TIFF with the ordinary magic number, which is what Sony writes.
        guard let header = try source.read(at: 0, count: 8), Array(header[0..<4]) == [0x49, 0x49, 0x2A, 0],
              let first = header.u32(4, littleEndian: true) else { return nil }
        var chain: [Directory] = []
        var next = first
        while next != 0, chain.count < 8, let directory = try Directory(source, at: next) {
            chain.append(directory)
            next = directory.next
        }
        guard let main = chain.first, try main.text(0x010F, source)?.uppercased().hasPrefix("SONY") == true else { return nil }
        let turn = main.integer(0x0112) ?? 1
        orientation = (1...8).contains(turn) ? turn : 1

        // The third directory: tag 0201 is the offset and 0202 the length.
        var jpeg: (Range<Int64>, CGSize)?
        for directory in chain.dropFirst() {
            guard let width = directory.integer(0x0100), let height = directory.integer(0x0101), width > 0, height > 0,
                  let offset = directory.integer(0x0201), let length = directory.integer(0x0202),
                  (4...Self.maximumJPEG).contains(length), Int64(length) <= source.size - Int64(offset),
                  try source.read(at: Int64(offset), count: 2) == [0xFF, 0xD8] else { continue }
            jpeg = (Int64(offset)..<Int64(offset) + Int64(length), CGSize(width: width, height: height))
        }
        fullSizeJPEG = jpeg?.0
        fullSizeJPEGSize = jpeg?.1

        // The first directory names a smaller one with the same two tags.
        model = try main.text(0x0110, source)
        if let offset = main.integer(0x0201), let length = main.integer(0x0202), (4...Self.maximumJPEG).contains(length),
           Int64(length) <= source.size - Int64(offset), try source.read(at: Int64(offset), count: 2) == [0xFF, 0xD8] {
            screenJPEG = Int64(offset)..<Int64(offset) + Int64(length)
        } else {
            screenJPEG = nil
        }

        // Offsets inside the maker note count from the start of the file, not of the note.
        let exif = try main.integer(0x8769).flatMap { try Directory(source, at: $0) }
        let note = try exif?.offset(0x927C).flatMap { try Directory(source, at: $0) }
        creativeLook = try note?.text(0xB020, source)
        focus = try note.flatMap { note in
            guard let location = try note.bytes(0x2027, count: 8, source),
                  let width = location.u16(0, littleEndian: true), let height = location.u16(2, littleEndian: true),
                  let x = location.u16(4, littleEndian: true), let y = location.u16(6, littleEndian: true),
                  width > 0, height > 0, x <= width, y <= height, (x, y) != (0, 0) else { return nil }
            var frame: CGSize?
            if let size = try note.bytes(0x2037, count: 6, source), size[4] == 1, size[5] == 1,
               let across = size.u16(0, littleEndian: true), let down = size.u16(2, littleEndian: true),
               across > 0, down > 0, across <= width, down <= height {
                frame = CGSize(width: Double(across) / Double(width), height: Double(down) / Double(height))
            }
            return Focus(point: CGPoint(x: Double(x) / Double(width), y: Double(y) / Double(height)), frame: frame)
        }
    }

    private struct Directory {
        private struct Entry {
            let type: Int
            let count: Int
            /// The value itself, or the offset of a value longer than four bytes.
            let field: [UInt8]
        }

        private var entries: [Int: Entry] = [:]
        let next: Int

        init?(_ source: SonyByteSource, at offset: Int) throws {
            guard let count = try source.read(at: Int64(offset), count: 2)?.u16(0, littleEndian: true), (1...1024).contains(count),
                  let bytes = try source.read(at: Int64(offset) + 2, count: count * 12) else { return nil }
            for index in 0..<count {
                let start = index * 12
                guard let tag = bytes.u16(start, littleEndian: true), let type = bytes.u16(start + 2, littleEndian: true),
                      let length = bytes.u32(start + 4, littleEndian: true), let field = bytes.slice(start + 8, 4) else { return nil }
                entries[tag] = Entry(type: type, count: length, field: field)
            }
            // A maker note may end without this offset.
            next = try source.read(at: Int64(offset) + 2 + Int64(count * 12), count: 4)?.u32(0, littleEndian: true) ?? 0
        }

        func integer(_ tag: Int) -> Int? {
            guard let entry = entries[tag], entry.count == 1 else { return nil }
            switch entry.type {
            case 3: return entry.field.u16(0, littleEndian: true)
            case 4, 13: return entry.field.u32(0, littleEndian: true)
            default: return nil
            }
        }

        /// Where a value longer than four bytes is stored.
        func offset(_ tag: Int) -> Int? {
            entries[tag].flatMap { length($0) > 4 ? $0.field.u32(0, littleEndian: true) : nil }
        }

        func bytes(_ tag: Int, count: Int, _ source: SonyByteSource) throws -> [UInt8]? {
            guard let entry = entries[tag], length(entry) >= count else { return nil }
            guard length(entry) > 4 else { return entry.field.slice(0, count) }
            return try offset(tag).flatMap { try source.read(at: Int64($0), count: count) }
        }

        func text(_ tag: Int, _ source: SonyByteSource) throws -> String? {
            guard let entry = entries[tag], entry.type == 2 else { return nil }
            let value = try bytes(tag, count: min(entry.count, 64), source)?.nulTerminatedText
            return value?.trimmingCharacters(in: .whitespaces)
        }

        private func length(_ entry: Entry) -> Int {
            let size = switch entry.type {
            case 3, 8: 2
            case 4, 9, 11, 13: 4
            case 5, 10, 12: 8
            default: 1
            }
            return entry.count * size
        }
    }
}

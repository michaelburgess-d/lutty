import Foundation

/// Tells a complete photo or clip from one that was cut off, by what the file says about itself.
///
/// A camera that loses its connection may end a transfer exactly like one that finished it, so the end of the
/// connection proves nothing. The checks read a few small parts of the file, so a normal photo waits for nothing.
enum WholeFile {
    /// Kinds that can be checked, by file extension.
    static func canCheck(_ kind: CardFile.Kind, extension suffix: String) -> Bool { kind.isMedia && suffix.uppercased() != "MXF" }

    static func isWhole(_ url: URL, _ kind: CardFile.Kind) -> Bool {
        guard let file = try? CardFileReader(url) else { return false }
        return switch kind {
        case .jpeg: (try? isWholeJPEG(file)) ?? false
        case .heif: (try? isWholeBoxes(file, with: ["meta", "mdat"])) ?? false
        case .movie: (try? isWholeBoxes(file, with: ["moov", "mdat"])) ?? false
        case .raw: (try? isWholeRAW(file)) ?? false
        default: false
        }
    }

    /// The last bytes are the end marker, and zeros may follow. A preview behind the photo ends with one too, so a
    /// file cut between the two is found by the list of pictures at its start.
    private static func isWholeJPEG(_ file: CardFileReader) throws -> Bool {
        guard file.size >= 4, try file.bytes(at: 0, count: 2) == Data([0xFF, 0xD8]) else { return false }
        let header = try PhotoHeader(file)
        guard header.listedEnd <= file.size else { return false }
        var end = file.size
        while end > 0 {
            let count = min(end, 64 << 10), part = try file.bytes(at: end - count, count: count)
            if let last = part.lastIndex(where: { $0 != 0 }) {
                end -= count - (last - part.startIndex + 1)
                return try end >= 4 && file.bytes(at: end - 2, count: 2) == Data([0xFF, 0xD9])
            }
            end -= count
        }
        return false
    }

    /// The parts that make up the file say how long they are, and together they fill it exactly. The index and
    /// the pictures must both be there, in case the cut was between two parts.
    private static func isWholeBoxes(_ file: CardFileReader, with needed: Set<String>) throws -> Bool {
        var offset = 0, missing = needed
        while offset < file.size {
            let header = try file.bytes(at: offset, count: 8)
            let kind = String(decoding: header.suffix(4), as: UTF8.self)
            var size = header.prefix(4).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }, smallest: UInt64 = 8
            if size == 1 {
                size = try file.bytes(at: offset + 8, count: 8).reduce(0) { $0 << 8 | UInt64($1) }
                smallest = 16
            }
            guard size >= smallest, size <= UInt64(file.size - offset), offset > 0 || kind == "ftyp" else { return false }
            missing.remove(kind)
            offset += Int(size)
        }
        return missing.isEmpty
    }

    /// Every picture the file lists, among them the raw data, lies inside it.
    private static func isWholeRAW(_ file: CardFileReader) throws -> Bool {
        guard let tiff = try TIFFReader(file, base: 0) else { return false }
        var waiting = [tiff.first], seen: Set<Int> = [], hasPicture = false
        while let offset = waiting.popLast() {
            guard seen.insert(offset).inserted else { continue }
            guard seen.count <= 32 else { return false }
            let next = offset + 2 + (try tiff.integer(at: offset, bytes: 2)) * 12
            let entries = try tiff.directory(at: offset)
            // Raw data comes in strips, or in tiles when it is compressed without loss.
            for (starts, counts) in [(0x111, 0x117), (0x144, 0x145), (0x201, 0x202)] as [(UInt16, UInt16)] {
                guard let start = entries[starts], let count = entries[counts] else { continue }
                let pairs = try zip(tiff.numbers(start), tiff.numbers(count))
                guard pairs.allSatisfy({ $0 + $1 <= file.size }) else { return false }
                hasPicture = true
            }
            waiting += try entries[0x14A].map(tiff.numbers) ?? []
            let following = try tiff.integer(at: next, bytes: 4)
            if following != 0 { waiting.append(following) }
        }
        return hasPicture
    }
}

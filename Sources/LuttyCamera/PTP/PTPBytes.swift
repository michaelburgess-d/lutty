import Foundation

/// A reply from the camera that does not match its documented layout.
public enum PTPDecodingError: Error, Equatable, Sendable {
    case truncated(at: Int, needed: Int)
    case malformed(String)
}

/// Bounds-checked little-endian reader. Every read throws instead of trapping, whatever the camera sends.
struct PTPReader {
    private let bytes: [UInt8]
    private(set) var offset: Int
    var remaining: Int { bytes.count - offset }
    var count: Int { bytes.count }

    init(_ data: Data) { self.bytes = [UInt8](data); offset = 0 }

    mutating func integer<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        let size = MemoryLayout<T>.size
        try require(size)
        var value: T = 0
        for index in (0..<size).reversed() { value = (value << 8) | T(truncatingIfNeeded: bytes[offset + index]) }
        offset += size
        return value
    }

    mutating func u8() throws -> UInt8 { try integer(UInt8.self) }
    mutating func u16() throws -> UInt16 { try integer(UInt16.self) }
    mutating func u32() throws -> UInt32 { try integer(UInt32.self) }
    mutating func u64() throws -> UInt64 { try integer(UInt64.self) }
    mutating func i32() throws -> Int32 { try integer(Int32.self) }

    mutating func skip(_ size: Int) throws {
        try require(size)
        offset += size
    }

    mutating func seek(_ position: Int) throws {
        guard position >= 0, position <= bytes.count else {
            throw PTPDecodingError.truncated(at: offset, needed: position)
        }
        offset = position
    }

    mutating func take(_ size: Int) throws -> [UInt8] {
        try require(size)
        defer { offset += size }
        return Array(bytes[offset..<(offset + size)])
    }

    /// A count that is about to size a loop. Refuses counts the remaining bytes cannot hold.
    mutating func count(_ value: some FixedWidthInteger, minimumSize: Int) throws -> Int {
        guard let count = Int(exactly: value), count <= remaining / max(1, minimumSize) else {
            throw PTPDecodingError.malformed("A list claims more entries than the reply can hold.")
        }
        return count
    }

    /// PTP string: a character count that includes the NUL, then UTF-16LE.
    mutating func string() throws -> String {
        let length = Int(try u8())
        var units: [UInt16] = []
        units.reserveCapacity(length)
        for _ in 0..<length { units.append(try u16()) }
        return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
    }

    /// NUL-terminated UTF-8 in a field of `size` bytes.
    mutating func text(_ size: Int) throws -> String {
        String(decoding: try take(size).prefix { $0 != 0 }, as: UTF8.self)
    }

    private func require(_ size: Int) throws {
        guard size >= 0, size <= remaining else { throw PTPDecodingError.truncated(at: offset, needed: size) }
    }
}

struct PTPWriter {
    private(set) var data = Data()

    mutating func put<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    mutating func put(_ bytes: Data) { data.append(bytes) }
    mutating func zeros(_ count: Int) { data.append(Data(count: max(0, count))) }

    mutating func string(_ text: String) {
        guard !text.isEmpty else { return put(UInt8(0)) }
        let units = Array(text.utf16.prefix(254)) + [0]
        put(UInt8(units.count))
        units.forEach { put($0) }
    }
}

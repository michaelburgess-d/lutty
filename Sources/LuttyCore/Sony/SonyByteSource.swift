import Darwin
import Foundation
import LuttyFoundation

/// Random access to one file with a hard limit on the bytes a reader may take from it. Offsets and lengths in Sony
/// files are untrusted: a range outside the file, or beyond the limit, reads as nil. Only a real I/O error throws.
final class SonyByteSource {
    let size: Int64
    private(set) var bytesRead = 0
    private(set) var readCount = 0
    private let limit: Int
    private let load: (Int64, Int) throws -> [UInt8]

    init(size: Int64, limit: Int, load: @escaping (Int64, Int) throws -> [UInt8]) {
        self.size = size
        self.limit = limit
        self.load = load
    }

    convenience init(_ bytes: [UInt8], limit: Int = .max) {
        self.init(size: Int64(bytes.count), limit: limit) { offset, count in
            Array(bytes[Int(offset)..<Int(offset) + count])
        }
    }

    /// Nil when `file` is missing or not a regular file.
    static func open(_ file: URL, limit: Int) throws -> SonyByteSource? {
        guard file.isFileURL else { return nil }
        let descriptor = Darwin.open(file.mediaFile.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return SonyByteSource(size: info.st_size, limit: limit) { offset, count in
            var failure: Int32 = 0
            let bytes = [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
                while filled < count {
                    let got = pread(handle.fileDescriptor, buffer.baseAddress! + filled, count - filled,
                                    offset + Int64(filled))
                    if got < 0, errno == EINTR { continue }
                    if got < 0 { failure = errno }
                    if got <= 0 { break }
                    filled += got
                }
            }
            if failure != 0 { throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO) }
            return bytes
        }
    }

    func read(at offset: Int64, count: Int) throws -> [UInt8]? {
        guard offset >= 0, count >= 0, offset <= size, Int64(count) <= size - offset,
              count <= limit - bytesRead else { return nil }
        guard count > 0 else { return [] }
        let bytes = try load(offset, count)
        bytesRead += bytes.count
        readCount += 1
        // Shorter when the file shrank after it was opened.
        return bytes.count == count ? bytes : nil
    }

    /// Up to `count` bytes, fewer at the end of `range`.
    func prefix(of range: Range<Int64>, count: Int) throws -> [UInt8]? {
        try read(at: range.lowerBound, count: Int(min(Int64(count), Int64(range.count))))
    }
}

/// Bounds-checked integers in a byte array.
extension [UInt8] {
    func sonyInteger(at offset: Int, bytes: Int, littleEndian: Bool = false) -> UInt64? {
        guard offset >= 0, (0...8).contains(bytes), offset <= count - bytes else { return nil }
        var value: UInt64 = 0
        for index in 0..<bytes {
            value = value << 8 | UInt64(self[offset + (littleEndian ? bytes - 1 - index : index)])
        }
        return value
    }

    func u16(_ offset: Int, littleEndian: Bool = false) -> Int? {
        sonyInteger(at: offset, bytes: 2, littleEndian: littleEndian).map(Int.init)
    }

    func u32(_ offset: Int, littleEndian: Bool = false) -> Int? {
        sonyInteger(at: offset, bytes: 4, littleEndian: littleEndian).map(Int.init)
    }

    func f32(_ offset: Int) -> Float? {
        sonyInteger(at: offset, bytes: 4).map { Float(bitPattern: UInt32($0)) }
    }

    func slice(_ offset: Int, _ length: Int) -> [UInt8]? {
        guard offset >= 0, length >= 0, offset <= count, length <= count - offset else { return nil }
        return Array(self[offset..<offset + length])
    }

    func asciiText(_ offset: Int, _ length: Int) -> String? {
        slice(offset, length).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Text up to the first NUL. Nil when it is empty or not UTF-8.
    var nulTerminatedText: String? {
        let text = String(bytes: prefix { $0 != 0 }, encoding: .utf8)
        return text?.isEmpty == false ? text : nil
    }
}

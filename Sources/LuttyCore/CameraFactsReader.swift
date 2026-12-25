import Foundation
import LuttyFoundation
import ImageIO

/// Reads a photo's stars and capture time from its header, without decoding the picture or reading the rest of the
/// file. ImageIO takes about 10 ms for a RAW, which is too long for a whole shoot.
public enum CameraFactsReader {
    /// The facts of every still that could be read. Blocks until they are all done, so call it off the main thread.
    public static func read(_ urls: [URL]) -> [URL: CameraFacts] {
        let stills = urls.filter(MediaFormats.isStill)
        // A few at a time, so a slow disk or network share is not flooded.
        let facts = concurrentMap(stills, width: 6) { url in autoreleasepool { read(url) } }
        return Dictionary(zip(stills, facts).compactMap { url, facts in facts.map { (url, $0) } }) { $1 }
    }

    /// Nil when the file cannot be read now. A photo without stars or a time still has facts.
    public static func read(_ url: URL) -> CameraFacts? {
        guard let file = HeaderFile(url) else { return nil }
        let start = file.bytes(at: 0, count: 4) ?? Data()
        if start.starts(with: [0xFF, 0xD8]) { return jpeg(file) }
        if let tiff = TIFFHeader(file, base: 0) { return self.tiff(tiff, file) }
        return imageIO(url)
    }

    private static func jpeg(_ file: HeaderFile) -> CameraFacts {
        let exif = Data("Exif\0\0".utf8), xmp = Data("http://ns.adobe.com/xap/1.0/\0".utf8)
        var facts = CameraFacts(), offset = 2
        while let header = file.bytes(at: offset, count: 4).map([UInt8].init), header[0] == 0xFF {
            let length = Int(header[2]) << 8 | Int(header[3])
            // The picture itself starts at DA. Everything of interest comes before it.
            guard header[1] != 0xDA, header[1] != 0xD9, length >= 2 else { break }
            if header[1] == 0xE1, let block = file.bytes(at: offset + 4, count: length - 2) {
                if block.starts(with: exif), let tiff = TIFFHeader(file, base: offset + 4 + exif.count) {
                    facts.captured = tiff.captured ?? facts.captured
                } else if block.starts(with: xmp) {
                    facts.stars = stars(in: block) ?? facts.stars
                }
            }
            offset += 2 + length
        }
        return facts
    }

    private static func tiff(_ tiff: TIFFHeader, _ file: HeaderFile) -> CameraFacts {
        var facts = CameraFacts(captured: tiff.captured)
        if let packet = tiff.first[700], packet.count < 1 << 20, let xmp = file.bytes(at: packet.position, count: packet.count) {
            facts.stars = stars(in: xmp) ?? 0
        }
        return facts
    }

    /// HEIF, PNG and anything else.
    private static func imageIO(_ url: URL) -> CameraFacts? {
        guard let source = CGImageSourceCreateWithURL(url.mediaFile as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let tags = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let exif = tags[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let rating = CGImageSourceCopyMetadataAtIndex(source, 0, nil)
            .flatMap { CGImageMetadataCopyStringValueWithPath($0, nil, "xmp:Rating" as CFString) as String? }
        return CameraFacts(
            // The text can be anything, also a number too large for Int.
            stars: rating.flatMap { Double($0) }.flatMap { (1...5).contains($0) ? Int($0) : nil } ?? 0,
            captured: (exif?[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap {
                seconds($0, fraction: exif?[kCGImagePropertyExifSubsecTimeOriginal] as? String)
            })
    }

    /// Cameras write `<xmp:Rating>5</xmp:Rating>` and most programs write `xmp:Rating="5"`.
    static func stars(in packet: Data) -> Int? {
        guard let name = packet.range(of: Data("xmp:Rating".utf8)) else { return nil }
        let value = packet[name.upperBound...].prefix(16).drop { !(0x30...0x39).contains($0) && $0 != 0x2D }.first
        // A minus sign means rejected, which counts as no star here.
        guard let value, (0x31...0x35).contains(value) else { return 0 }
        return Int(value) - 0x30
    }

    /// "2026:12:23 14:05:09" as seconds. Only the difference between two photos matters, so no time zone is needed.
    static func seconds(_ text: String, fraction: String?) -> Double? {
        let numbers = text.split { !("0"..."9").contains($0) }.compactMap { Int($0) }
        guard numbers.count == 6, numbers[0] > 0, (1...12).contains(numbers[1]), (1...31).contains(numbers[2]) else { return nil }
        // Days since a fixed date, by the usual civil-calendar formula.
        let year = numbers[1] <= 2 ? numbers[0] - 1 : numbers[0], month = (numbers[1] + 9) % 12
        let days = year * 365 + year / 4 - year / 100 + year / 400 + (month * 306 + 5) / 10 + numbers[2]
        let whole = Double(days * 86_400 + numbers[3] * 3_600 + numbers[4] * 60 + numbers[5])
        return whole + (fraction.flatMap { Double("0." + $0.trimmingCharacters(in: .whitespaces)) } ?? 0)
    }
}

/// Reads parts of a file. It never maps the file, so a disk that goes away gives nothing instead of ending the app.
private final class HeaderFile {
    private let descriptor: Int32
    private let size: Int
    /// The start of the file, where almost every answer is.
    private let head: Data

    init?(_ url: URL) {
        descriptor = open(url.mediaFile.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let head = Self.read(descriptor, at: 0, count: min(Int(info.st_size), 128 << 10)) else {
            close(descriptor)
            return nil
        }
        size = Int(info.st_size)
        self.head = head
    }

    deinit { close(descriptor) }

    /// Exactly `count` bytes, or nil.
    func bytes(at offset: Int, count: Int) -> Data? {
        guard offset >= 0, count >= 0, offset <= size, count <= size - offset else { return nil }
        if offset + count <= head.count { return Data(head[offset..<(offset + count)]) }
        return Self.read(descriptor, at: offset, count: count)
    }

    private static func read(_ descriptor: Int32, at offset: Int, count: Int) -> Data? {
        var data = Data(count: count), done = 0
        while done < count {
            let got = data.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress! + done, count - done, off_t(offset + done)) }
            if got < 0, errno == EINTR { continue }
            guard got > 0 else { return nil }
            done += got
        }
        return data
    }
}

/// The little of TIFF that photo headers use. Offsets count from `base`, and bad ones give nothing.
private struct TIFFHeader {
    struct Entry {
        var type: Int
        /// Bytes, not values.
        var count: Int
        /// Where the value is in the file.
        var position: Int
    }

    private(set) var first: [Int: Entry] = [:]
    private let file: HeaderFile
    private let base: Int
    private let isLittle: Bool

    init?(_ file: HeaderFile, base: Int) {
        guard let start = file.bytes(at: base, count: 4).map([UInt8].init),
              start == [0x49, 0x49, 42, 0] || start == [0x4D, 0x4D, 0, 42] else { return nil }
        self.file = file
        self.base = base
        isLittle = start[0] == 0x49
        first = integer(at: base + 4, bytes: 4).map(directory) ?? [:]
    }

    var captured: Double? {
        guard let entry = first[0x8769], let offset = integer(at: entry.position, bytes: 4) else { return nil }
        let exif = directory(at: offset)
        return exif[0x9003].flatMap(text).flatMap { CameraFactsReader.seconds($0, fraction: exif[0x9291].flatMap(text)) }
    }

    private func integer(at position: Int, bytes: Int) -> Int? {
        file.bytes(at: position, count: bytes).map { data in
            (isLittle ? data.reversed() : Array(data)).reduce(0) { $0 << 8 | Int($1) }
        }
    }

    private func directory(at offset: Int) -> [Int: Entry] {
        let start = base + offset, sizes = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1, 9: 4, 10: 8, 13: 4]
        guard offset > 0, let count = integer(at: start, bytes: 2) else { return [:] }
        var entries: [Int: Entry] = [:]
        for index in 0..<count {
            let at = start + 2 + index * 12
            guard let tag = integer(at: at, bytes: 2), let type = integer(at: at + 2, bytes: 2),
                  let values = integer(at: at + 4, bytes: 4), let value = integer(at: at + 8, bytes: 4) else { break }
            let bytes = values * (sizes[type] ?? 1)
            entries[tag] = Entry(type: type, count: bytes, position: bytes <= 4 ? at + 8 : base + value)
        }
        return entries
    }

    private func text(_ entry: Entry) -> String? {
        guard entry.type == 2, entry.count <= 256, let data = file.bytes(at: entry.position, count: entry.count) else { return nil }
        return String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
    }
}

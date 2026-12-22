import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Reads parts of a file on a card. It never maps the file into memory: with a mapped file, pulling the card out
/// would end the whole program.
struct CardFileReader: Sendable {
    private static let headSize = 128 << 10

    let size: Int
    private let descriptor: Descriptor
    /// The start of the file, where almost every answer is. One read is much faster than many on a card.
    private let head: Data

    private final class Descriptor: Sendable {
        let number: Int32
        init(_ number: Int32) { self.number = number }
        deinit { close(number) }
    }

    init(_ url: URL) throws {
        let number = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard number >= 0 else { throw CardAccess.error(errno, at: url) }
        descriptor = Descriptor(number)
        var info = stat()
        guard fstat(number, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw CameraError.card("\(url.lastPathComponent) is not a file.")
        }
        size = Int(info.st_size)
        head = try Self.read(number, at: 0, count: min(size, Self.headSize))
    }

    /// Exactly `count` bytes, or an error.
    func bytes(at offset: Int, count: Int) throws -> Data {
        guard offset >= 0, count >= 0, offset <= size, count <= size - offset else { throw PTPDecodingError.malformed("Past the end.") }
        if offset + count <= head.count { return Data(head[offset..<(offset + count)]) }
        return try Self.read(descriptor.number, at: offset, count: count)
    }

    private static func read(_ descriptor: Int32, at offset: Int, count: Int) throws -> Data {
        var data = Data(count: count), done = 0
        while done < count {
            let got = data.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress! + done, count - done, off_t(offset + done)) }
            if got < 0, errno == EINTR { continue }
            guard got > 0 else { throw CameraError.card(got == 0 ? "A file on the card is shorter than it says." : CardAccess.removed) }
            done += got
        }
        return data
    }
}

/// Words for what goes wrong with a mounted card.
enum CardAccess {
    static let removed = "The card was removed or cannot be read."
    static let notAllowed = "macOS does not let Lutty read this card. Allow it in System Settings > Privacy & Security "
        + "> Files and Folders > Lutty > Removable Volumes, then try again."

    static func error(_ code: Int32, at url: URL) -> CameraError {
        switch code {
        case EPERM, EACCES: .card(notAllowed)
        case ENOENT, ENOTDIR: .card("\(url.lastPathComponent) is no longer on the card.")
        default: .card(removed)
        }
    }
}

/// What a photo's own file says about it, read without decoding the picture.
struct PhotoHeader: Equatable, Sendable {
    /// The camera's local time.
    var taken: CameraClock?
    var rating = 0
    /// The Exif orientation of the picture and of its embedded preview.
    var orientation = 1
    /// A screen-sized JPEG inside the file.
    var preview: Range<Int>?
    /// Where the last picture ends that a JPEG's list of pictures names, or 0.
    var listedEnd = 0

    init() {}

    /// Unreadable parts are left out. Only a failed read of the file itself is an error.
    init(_ file: CardFileReader) throws {
        guard file.size >= 12 else { return }
        let start = try file.bytes(at: 0, count: 4)
        if start.starts(with: [0xFF, 0xD8]) {
            try readJPEG(file)
        } else if let tiff = try TIFFReader(file, base: 0) {
            let first = try tiff.directory(at: tiff.first)
            try read(tiff, first)
            if let offset = first[0x201].flatMap(tiff.number), let count = first[0x202].flatMap(tiff.number) {
                keepPreview(at: offset, count: count, in: file)
            }
            if let entry = first[700], entry.count < 1 << 20, let packet = try? file.bytes(at: entry.position, count: entry.count) {
                readRating(packet)
            }
        }
    }

    /// For HEIF, whose layout macOS reads. The whole file goes to memory, so it is never mapped.
    init(imageIO file: CardFileReader) {
        guard let data = try? file.bytes(at: 0, count: file.size), let source = CGImageSourceCreateWithData(data as CFData, nil),
              let tags = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return }
        let exif = tags[kCGImagePropertyExifDictionary] as? [CFString: Any]
        taken = (exif?[kCGImagePropertyExifDateTimeOriginal] as? String).flatMap { CameraClock(wallTime: $0) }
        orientation = tags[kCGImagePropertyOrientation] as? Int ?? 1
        if let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
           let stars = CGImageMetadataCopyStringValueWithPath(metadata, nil, "xmp:Rating" as CFString) as String? {
            rating = min(5, max(0, Int(stars) ?? 0))
        }
    }

    private mutating func readJPEG(_ file: CardFileReader) throws {
        let exif = Data("Exif\0\0".utf8), xmp = Data("http://ns.adobe.com/xap/1.0/\0".utf8), mpf = Data("MPF\0".utf8)
        var offset = 2
        while offset + 4 <= file.size {
            let header = [UInt8](try file.bytes(at: offset, count: 4))
            let length = Int(header[2]) << 8 | Int(header[3])
            // Picture data starts at DA. Everything of interest comes before it.
            guard header[0] == 0xFF, header[1] != 0xDA, header[1] != 0xD9, length >= 2, offset + 2 + length <= file.size else { return }
            let body = offset + 4, count = length - 2
            if header[1] == 0xE1 || header[1] == 0xE2 {
                let block = try file.bytes(at: body, count: count)
                if block.starts(with: exif), let tiff = try TIFFReader(file, base: body + exif.count) {
                    try read(tiff, try tiff.directory(at: tiff.first))
                } else if block.starts(with: xmp) {
                    readRating(block)
                } else if block.starts(with: mpf), let tiff = try TIFFReader(file, base: body + mpf.count) {
                    try readPreviews(tiff, file)
                }
            }
            offset += 2 + length
        }
    }

    private mutating func read(_ tiff: TIFFReader, _ first: [UInt16: TIFFReader.Entry]) throws {
        if let value = first[0x112].flatMap(tiff.number), (1...8).contains(value) { orientation = value }
        guard let exif = try first[0x8769].flatMap(tiff.number).map(tiff.directory) else { return }
        let fraction = exif[0x9291].flatMap(tiff.text).map { String($0.prefix(3)) } ?? ""
        let milliseconds = UInt64(fraction.padding(toLength: 3, withPad: "0", startingAt: 0)) ?? 0
        taken = exif[0x9003].flatMap(tiff.text).flatMap { CameraClock(wallTime: $0, milliseconds: milliseconds) } ?? taken
    }

    /// The multi-picture list. Its first entry is the photo itself, and offsets of the others count from its start.
    private mutating func readPreviews(_ tiff: TIFFReader, _ file: CardFileReader) throws {
        guard let list = try tiff.directory(at: tiff.first)[0xB002], list.count >= 32, list.count <= 16 * 64 else { return }
        let others = (1..<(list.count / 16)).compactMap { index -> (offset: Int, count: Int)? in
            guard let count = try? tiff.integer(at: list.position + index * 16 + 4, bytes: 4),
                  let offset = try? tiff.integer(at: list.position + index * 16 + 8, bytes: 4), offset > 0 else { return nil }
            return (tiff.base + offset, count)
        }
        listedEnd = others.map { $0.offset + $0.count }.max() ?? 0
        if let largest = others.max(by: { $0.count < $1.count }) { keepPreview(at: largest.offset, count: largest.count, in: file) }
    }

    private mutating func keepPreview(at offset: Int, count: Int, in file: CardFileReader) {
        guard count > 1_000, count < 16 << 20, offset > 0, offset < file.size, count <= file.size - offset else { return }
        preview = offset..<(offset + count)
    }

    /// Cameras write `<xmp:Rating>5</xmp:Rating>` and most programs write `xmp:Rating="5"`.
    private mutating func readRating(_ packet: Data) {
        guard let name = packet.range(of: Data("xmp:Rating".utf8)) else { return }
        let digits = packet[name.upperBound...].prefix(16).drop { !(0x30...0x39).contains($0) && $0 != 0x2D }.prefix(1)
        // A minus sign means rejected, which counts as no star here.
        if let digit = digits.first, (0x31...0x35).contains(digit) { rating = Int(digit) - 0x30 }
    }
}

/// The little of TIFF that photo headers use. Offsets count from `base`, and bad ones give nothing.
struct TIFFReader {
    struct Entry {
        var type: Int
        /// Bytes, not values.
        var count: Int
        /// Where the value is in the file.
        var position: Int
    }

    let base: Int
    let first: Int
    private let file: CardFileReader
    private let isLittle: Bool

    init?(_ file: CardFileReader, base: Int) throws {
        guard base + 8 <= file.size else { return nil }
        let start = [UInt8](try file.bytes(at: base, count: 4))
        guard start == [0x49, 0x49, 42, 0] || start == [0x4D, 0x4D, 0, 42] else { return nil }
        self.file = file
        self.base = base
        isLittle = start[0] == 0x49
        first = Self.integer(try file.bytes(at: base + 4, count: 4), isLittle)
    }

    private static func integer(_ data: Data, _ isLittle: Bool) -> Int {
        (isLittle ? data.reversed() : Array(data)).reduce(0) { $0 << 8 | Int($1) }
    }

    func integer(at position: Int, bytes: Int) throws -> Int { Self.integer(try file.bytes(at: position, count: bytes), isLittle) }

    func directory(at offset: Int) throws -> [UInt16: Entry] {
        let start = base + offset
        guard offset > 0, start + 2 <= file.size, case let count = try integer(at: start, bytes: 2),
              start + 2 + count * 12 <= file.size else { return [:] }
        let sizes = [1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1, 9: 4, 10: 8, 13: 4]
        var entries: [UInt16: Entry] = [:]
        for index in 0..<count {
            let at = start + 2 + index * 12, type = try integer(at: at + 2, bytes: 2)
            let bytes = try integer(at: at + 4, bytes: 4) * (sizes[type] ?? 1)
            let position = bytes <= 4 ? at + 8 : base + (try integer(at: at + 8, bytes: 4))
            guard position + bytes <= file.size else { continue }
            entries[UInt16(try integer(at: at, bytes: 2))] = Entry(type: type, count: bytes, position: position)
        }
        return entries
    }

    func number(_ entry: Entry) -> Int? {
        switch entry.type {
        case 3 where entry.count >= 2: try? integer(at: entry.position, bytes: 2)
        case 4 where entry.count >= 4, 13 where entry.count >= 4: try? integer(at: entry.position, bytes: 4)
        default: nil
        }
    }

    /// All values of an entry that holds offsets or lengths.
    func numbers(_ entry: Entry) throws -> [Int] {
        let width = entry.type == 3 ? 2 : 4
        guard entry.count <= 1 << 20 else { throw PTPDecodingError.malformed("Too many values.") }
        return try (0..<(entry.count / width)).map { try integer(at: entry.position + $0 * width, bytes: width) }
    }

    func text(_ entry: Entry) -> String? {
        guard entry.type == 2, entry.count <= 256, let data = try? file.bytes(at: entry.position, count: entry.count) else { return nil }
        return String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
    }
}

/// What a clip's metadata says about it. Sony writes the same XML beside the clip and inside it.
struct ClipHeader: Equatable, Sendable {
    var taken: CameraClock?
    var isSLog3 = false
    var hasShotMarks = false

    init(xml: String) {
        func value(after text: String) -> Substring? {
            guard let start = xml.range(of: text)?.upperBound else { return nil }
            return xml[start...].prefix { $0 != "\"" }
        }
        taken = value(after: "<CreationDate value=\"").flatMap { CameraClock(wallTime: String($0)) }
        isSLog3 = value(after: "\"CaptureGammaEquation\" value=\"")?.lowercased().hasPrefix("s-log3") == true
        // Marks are named in hexadecimal: `_ShotMark1` and `_ShotMark2`.
        hasShotMarks = xml.range(of: "5F53686F744D61726B", options: .caseInsensitive) != nil || xml.contains("_ShotMark")
    }

    /// Reads the sidecar if there is one, else the copy at the end of the clip.
    static func read(clip: URL, sidecar: URL?) throws -> ClipHeader {
        if let sidecar, let file = try? CardFileReader(sidecar), file.size < 8 << 20,
           let data = try? file.bytes(at: 0, count: file.size) {
            let header = ClipHeader(xml: String(decoding: data, as: UTF8.self))
            if header.taken != nil { return header }
        }
        let file = try CardFileReader(clip), start = Data("<NonRealTimeMeta".utf8), end = Data("</NonRealTimeMeta>".utf8)
        for length in [64 << 10, 1 << 20] where length == 64 << 10 || file.size > 64 << 10 {
            let count = min(length, file.size)
            let tail = try file.bytes(at: file.size - count, count: count)
            if let from = tail.range(of: start), let to = tail.range(of: end, in: from.upperBound..<tail.endIndex) {
                return ClipHeader(xml: String(decoding: tail[from.lowerBound..<to.upperBound], as: UTF8.self))
            }
        }
        return ClipHeader(xml: "")
    }
}

/// Small pictures of a photo or clip, made without decoding the full picture where the file allows it.
enum CardPreview {
    static let tileSize = 320
    static let screenSize = 1616

    /// The JPEG the camera put inside the photo, else a reduced copy.
    static func screen(photo url: URL) throws -> Data {
        let file = try CardFileReader(url), header = try PhotoHeader(file)
        if let range = header.preview {
            let jpeg = try file.bytes(at: range.lowerBound, count: range.count)
            if jpeg.starts(with: [0xFF, 0xD8, 0xFF]) { return orient(jpeg, header.orientation) }
        }
        return try reduce(try file.bytes(at: 0, count: file.size), to: screenSize, name: url.lastPathComponent)
    }

    static func screen(clip url: URL) async throws -> Data {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: screenSize, height: screenSize)
        do { return try encode(try await generator.image(at: .zero).image) } catch let error as CameraError { throw error } catch {
            try Task.checkCancellation()
            throw CameraError.card("\(url.lastPathComponent) has no preview.")
        }
    }

    /// A smaller, upright copy of an encoded picture.
    static func reduce(_ data: Data, to size: Int, name: String = "The picture") throws -> Data {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw CameraError.card("\(name) cannot be shown.")
        }
        return try encode(image)
    }

    /// The camera's 160 by 120 thumbnail has black bars, which this cuts off. Its orientation tag stays.
    static func withoutBars(_ jpeg: Data, width: Int?, height: Int?) -> Data {
        guard let width, let height, width > 0, height > 0, let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return jpeg }
        let scale = min(Double(image.width) / Double(width), Double(image.height) / Double(height))
        let size = CGSize(width: (Double(width) * scale).rounded(.down), height: (Double(height) * scale).rounded(.down))
        guard size.width >= 1, size.height >= 1, Int(size.width) < image.width || Int(size.height) < image.height,
              let cut = image.cropping(to: CGRect(x: ((Double(image.width) - size.width) / 2).rounded(.up),
                                                  y: ((Double(image.height) - size.height) / 2).rounded(.up),
                                                  width: size.width, height: size.height)) else { return jpeg }
        let tags = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return (try? encode(cut, orientation: tags?[kCGImagePropertyOrientation] as? Int ?? 1)) ?? jpeg
    }

    private static func encode(_ image: CGImage, orientation: Int = 1) throws -> Data {
        let data = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CameraError.card("A preview could not be made.")
        }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.8,
                                                   kCGImagePropertyOrientation: orientation] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw CameraError.card("A preview could not be made.") }
        return data as Data
    }

    /// Embedded previews carry no orientation of their own, so the photo's is added in front of the picture data.
    static func orient(_ jpeg: Data, _ orientation: Int) -> Data {
        let start = [UInt8](jpeg.prefix(4))
        guard orientation != 1, (1...8).contains(orientation), start.count == 4, start[3] != 0xE1 else { return jpeg }
        let exif: [UInt8] = [0xFF, 0xE1, 0, 34] + Array("Exif\0\0".utf8)
            + [0x4D, 0x4D, 0, 42, 0, 0, 0, 8, 0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, UInt8(orientation), 0, 0, 0, 0, 0, 0]
        return Data(jpeg.prefix(2)) + Data(exif) + Data(jpeg.dropFirst(2))
    }
}

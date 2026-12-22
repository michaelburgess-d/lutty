import Foundation

/// A moment on the camera's own clock. The camera sends its local wall time counted as if it were UTC, so
/// this type never converts it to the Mac's time zone.
public struct CameraClock: Hashable, Comparable, Sendable, CustomStringConvertible {
    public var milliseconds: UInt64
    static let day: UInt64 = 86_400_000

    public init(milliseconds: UInt64) { self.milliseconds = milliseconds }

    /// Midnight at the start of `YYYY-MM-DD`.
    public init?(day text: String) {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard text.count == 10, parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]),
              let day = Int(parts[2]), year >= 1970 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let wanted = DateComponents(year: year, month: month, day: day)
        guard let date = calendar.date(from: wanted),
              calendar.dateComponents([.year, .month, .day], from: date) == wanted else { return nil }
        milliseconds = UInt64(date.timeIntervalSince1970 * 1000)
    }

    /// The time a camera writes in Exif, `2026:12:22 10:43:37`, or in a clip's XML, `2026-12-22T10:43:37`.
    init?(wallTime text: String, milliseconds extra: UInt64 = 0) {
        let text = Array(text.utf8.prefix(19))
        func number(_ range: Range<Int>) -> UInt64? { UInt64(String(decoding: text[range], as: UTF8.self)) }
        guard text.count == 19, let hour = number(11..<13), let minute = number(14..<16), let second = number(17..<19),
              hour < 24, minute < 60, second < 61, extra < 1000,
              let day = CameraClock(day: String(decoding: text.prefix(10), as: UTF8.self).replacingOccurrences(of: ":", with: "-"))
        else { return nil }
        milliseconds = day.milliseconds + ((hour * 60 + minute) * 60 + second) * 1000 + extra
    }

    /// A file's date as this Mac's clock shows it, for pictures that do not say when they were taken.
    init(fileDate date: Date, zone: TimeZone = .current) {
        milliseconds = UInt64(max(0, date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))) * 1000)
    }

    public static func < (a: Self, b: Self) -> Bool { a.milliseconds < b.milliseconds }

    public var startOfDay: CameraClock { CameraClock(milliseconds: milliseconds / Self.day * Self.day) }
    public var nextDay: CameraClock { CameraClock(milliseconds: startOfDay.milliseconds + Self.day) }

    /// `YYYY-MM-DDTHH:MM:SS`, without a zone because the camera does not state one here.
    public var description: String {
        let date = Date(timeIntervalSince1970: Double(min(milliseconds, 253_402_300_799_000)) / 1000)
        return String(date.ISO8601Format(.iso8601).prefix(19))
    }

    public var dayDescription: String { String(description.prefix(10)) }
}

public struct CardFile: Equatable, Sendable {
    public struct Video: Equatable, Sendable {
        /// Four-character code, such as H264.
        public var codec: String
        public var framesPerSecond: Double
        public var megabitsPerSecond: Int
        /// The clip's capture gamma code. 85 on S-Log3 clips from this body and 53 on normal ones.
        public var gamma: Int

        public init(codec: String, framesPerSecond: Double, megabitsPerSecond: Int, gamma: Int) {
            self.codec = codec
            self.framesPerSecond = framesPerSecond
            self.megabitsPerSecond = megabitsPerSecond
            self.gamma = gamma
        }

        public var isSLog3: Bool { gamma == 85 }
    }

    public enum Kind: String, CaseIterable, Sendable {
        case jpeg, raw, heif, movie, sidecar, sound, other

        init(format: UInt32) {
            self = switch format {
            case 0x3801: .jpeg
            case 0xB101: .raw
            case 0xB110: .heif
            case 0xB982: .movie
            case 0xBA82: .sidecar
            case 0x3008: .sound
            default: .other
            }
        }

        var format: UInt32 {
            switch self {
            case .jpeg: 0x3801
            case .raw: 0xB101
            case .heif: 0xB110
            case .movie: 0xB982
            case .sidecar: 0xBA82
            case .sound: 0x3008
            case .other: 0x3000
            }
        }
    }

    public var id: UInt16
    /// The path on the card, such as `B:/DCIM/100MSDCF/DSC00001.ARW`.
    public var path: String
    public var kind: Kind
    public var size: UInt64
    public var width: Int?
    public var height: Int?
    public var video: Video?

    public init(id: UInt16, path: String, kind: Kind, size: UInt64, width: Int? = nil, height: Int? = nil,
                video: Video? = nil) {
        self.id = id
        self.path = path
        self.kind = kind
        self.size = size
        self.width = width
        self.height = height
        self.video = video
    }

    public var name: String { String(path.split(separator: "/", omittingEmptySubsequences: true).last ?? "") }
    public var stem: String { (name as NSString).deletingPathExtension }

    /// The name to use on the Mac, or nil if the camera sent something that is not a plain file name.
    var safeName: String? { Self.safeName(name) }

    static func safeName(_ name: String) -> String? {
        guard !name.isEmpty, !name.hasPrefix("."), name.utf8.count <= 200,
              !name.contains(where: { $0 == "/" || $0 == ":" || $0.isNewline }),
              name.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }) else { return nil }
        return name
    }
}

/// One shot or clip on the card. A RAW+JPEG shot is one content with two files.
public struct CardContent: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case still, clip, other(UInt32)

        init(_ raw: UInt32) {
            self = switch raw {
            case 1: .still
            case 4: .clip
            default: .other(raw)
            }
        }

        var raw: UInt32 {
            switch self {
            case .still: 1
            case .clip: 4
            case .other(let raw): raw
            }
        }
    }

    public var id: UInt32
    public var kind: Kind
    public var createdUTC: CameraClock
    public var created: CameraClock
    public var rating: Int
    public var isProtected: Bool
    /// How many kinds of Shot Mark the clip has, 0 to 2. Not how many marks were set.
    public var shotMarks: Int
    public var files: [CardFile]

    public init(id: UInt32, kind: Kind, createdUTC: CameraClock, created: CameraClock, rating: Int = 0,
                isProtected: Bool = false, shotMarks: Int = 0, files: [CardFile]) {
        self.id = id
        self.kind = kind
        self.createdUTC = createdUTC
        self.created = created
        self.rating = rating
        self.isProtected = isProtected
        self.shotMarks = shotMarks
        self.files = files
    }

    public var stem: String { files.first?.stem ?? "" }
}

/// Codec for 0x923B and 0x923C. The media ID, database ID and UMIDs are read past and never kept.
enum CardListing {
    static let version: UInt16 = 100
    static let pageLimit = 100
    /// Offset of the content count: version, padding, time, two 64-byte IDs and the slot.
    private static let headerSize = 0x90

    /// One entry per day that has pictures.
    static func dates(_ data: Data) throws -> [CameraClock] {
        var reader = PTPReader(data)
        let count = try reader.count(try reader.u32(), minimumSize: 8)
        return try (0..<count).map { _ in CameraClock(milliseconds: try reader.u64()) }
    }

    static func encode(dates: [CameraClock]) -> Data {
        var writer = PTPWriter()
        writer.put(UInt32(dates.count))
        dates.forEach { writer.put($0.milliseconds) }
        return writer.data
    }

    static func decode(_ data: Data) throws -> [CardContent] {
        var reader = PTPReader(data)
        guard try reader.u16() == version else { throw PTPDecodingError.malformed("Unknown card list version.") }
        try reader.seek(headerSize)
        let count = try reader.count(try reader.u32(), minimumSize: 80)
        var contents: [CardContent] = []
        for _ in 0..<count {
            let raw = try reader.u32()
            let content = try content(kind: raw, from: &reader)
            // Type 0 marks a deleted entry.
            if raw != 0, !content.files.isEmpty { contents.append(content) }
        }
        return contents
    }

    private static func content(kind: UInt32, from reader: inout PTPReader) throws -> CardContent {
        let id = try reader.u32()
        try reader.skip(20)
        let createdUTC = CameraClock(milliseconds: try reader.u64())
        try reader.skip(8)
        let created = CameraClock(milliseconds: try reader.u64())
        try reader.skip(8)
        let rating = Int(try reader.i32())
        let isProtected = try reader.u32() != 0
        try reader.skip(4)
        // One byte for each kind of Shot Mark. A clip without any still sends two zero bytes.
        let marks = try reader.take(try reader.count(try reader.u32(), minimumSize: 1)).count { $0 != 0 }
        let fileCount = try reader.count(try reader.u32(), minimumSize: 64)
        let files = try (0..<fileCount).map { _ in try file(from: &reader) }
        return CardContent(id: id, kind: .init(kind), createdUTC: createdUTC, created: created, rating: rating,
                           isProtected: isProtected, shotMarks: marks, files: files)
    }

    private static func file(from reader: inout PTPReader) throws -> CardFile {
        let id = try reader.u16()
        try reader.skip(2)
        let pathSize = try reader.count(try reader.u32(), minimumSize: 1)
        let path = try reader.text(pathSize)
        let format = try reader.u32()
        let size = try reader.u64()
        try reader.skip(32)
        var file = CardFile(id: id, path: path, kind: .init(format: format), size: size)
        if try reader.u32() != 0 {
            file.width = Int(try reader.u32())
            file.height = Int(try reader.u32())
        }
        if try reader.u32() != 0 {
            let words = try (0..<19).map { _ in try reader.u32() }
            file.width = Int(words[5])
            file.height = Int(words[6])
            file.video = CardFile.Video(codec: fourCharacterCode(words[2]),
                                        framesPerSecond: Double(words[10]) / 1000,
                                        megabitsPerSecond: Int(words[12]), gamma: Int(words[16]))
        }
        if try reader.u32() != 0 { try reader.skip(16) }
        return file
    }

    private static func fourCharacterCode(_ word: UInt32) -> String {
        let bytes = (0..<4).map { UInt8(truncatingIfNeeded: word >> (24 - 8 * $0)) }
        guard bytes.allSatisfy({ (0x20..<0x7F).contains($0) }) else { return String(format: "0x%08X", Int(word)) }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    static func encode(_ contents: [CardContent]) -> Data {
        var writer = PTPWriter()
        writer.put(version)
        writer.zeros(headerSize - 2)
        writer.put(UInt32(contents.count))
        for content in contents {
            writer.put(content.kind.raw)
            writer.put(content.id)
            writer.zeros(20)
            for clock in [content.createdUTC, content.createdUTC, content.created, content.created] {
                writer.put(clock.milliseconds)
            }
            writer.put(Int32(content.rating))
            writer.put(UInt32(content.isProtected ? 1 : 0))
            writer.zeros(4)
            let marks = max(content.shotMarks, content.kind == .clip ? 2 : 0)
            writer.put(UInt32(marks))
            writer.put(Data((0..<marks).map { $0 < content.shotMarks ? 1 : 0 }))
            writer.put(UInt32(content.files.count))
            for file in content.files {
                writer.put(file.id)
                writer.zeros(2)
                let path = Data(file.path.utf8) + [0]
                writer.put(UInt32(path.count))
                writer.put(path)
                writer.put(file.kind.format)
                writer.put(file.size)
                writer.zeros(32)
                let image = file.video == nil ? file.width.flatMap { w in file.height.map { (w, $0) } } : nil
                writer.put(UInt32(image == nil ? 0 : 1))
                if let image {
                    writer.put(UInt32(image.0))
                    writer.put(UInt32(image.1))
                }
                writer.put(UInt32(file.video == nil ? 0 : 1))
                if let video = file.video {
                    var words = [UInt32](repeating: 0, count: 19)
                    words[2] = video.codec.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
                    words[5] = UInt32(file.width ?? 0)
                    words[6] = UInt32(file.height ?? 0)
                    words[10] = UInt32(video.framesPerSecond * 1000)
                    words[12] = UInt32(video.megabitsPerSecond)
                    words[16] = UInt32(video.gamma)
                    words.forEach { writer.put($0) }
                }
                writer.put(UInt32(0))
            }
        }
        return writer.data
    }
}

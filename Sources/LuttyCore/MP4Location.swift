import Foundation

/// Where an MP4 was filmed, for files whose location AVFoundation doesn't report. It is in the movie's user data: in a
/// `loci` box from ffmpeg, or in a QuickTime `©xyz` box. The file is untrusted, and a damaged box reads as nil.
enum MP4Location {
    private static let maximumBox = 1024

    /// The location as ISO 6709 text, such as `+37.77490-122.41940/`.
    static func read(_ file: URL) throws -> String? {
        guard let source = try SonyByteSource.open(file, limit: 64 << 10), let movie = try SonyMP4(source) else { return nil }
        let text = try movie.userData("loci", limit: maximumBox).flatMap(loci)
            ?? movie.userData("\u{A9}xyz", limit: maximumBox).flatMap(quickTimeText)
        return text.flatMap { MediaMetadataReader.iso6709Location($0) == nil ? nil : $0 }
    }

    /// Whether a drone's data track, with its serial numbers, is in the file.
    static func hasDroneTrack(_ file: URL) -> Bool {
        guard let source = try? SonyByteSource.open(file, limit: 64 << 10), let movie = try? SonyMP4(source) else { return false }
        return (try? movie.hasDroneTrack()) == true
    }

    /// 3GPP TS 26.244: version and flags, language, a name ended by NUL, role, then longitude and latitude in 16.16.
    private static func loci(_ box: [UInt8]) -> String? {
        let name = 6
        guard box.count > name + 1 else { return nil }
        let end: Int?
        if box[name] == 0xFE, box[name + 1] == 0xFF {
            // UTF-16 ends with a whole NUL character.
            end = stride(from: name, to: box.count - 1, by: 2).first { box[$0] == 0 && box[$0 + 1] == 0 }.map { $0 + 2 }
        } else {
            end = box[name...].firstIndex(of: 0).map { $0 + 1 }
        }
        guard let end, let longitude = box.u32(end + 1), let latitude = box.u32(end + 5) else { return nil }
        func degrees(_ fixed: Int) -> Double { Double(Int32(truncatingIfNeeded: fixed)) / 65_536 }
        return String(format: "%+09.5f%+010.5f/", degrees(latitude), degrees(longitude))
    }

    /// A 16-bit length and a language, then the text.
    private static func quickTimeText(_ box: [UInt8]) -> String? {
        box.u16(0).flatMap { box.asciiText(4, $0) }
    }
}

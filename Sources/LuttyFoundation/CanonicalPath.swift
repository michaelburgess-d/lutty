import Foundation

/// Path standardization without the URL round trip, which also stats the file, for paths that need no change.
package enum CanonicalPath {
    /// `URL(fileURLWithPath: path).standardizedFileURL.path`.
    package static func standardized(_ path: String) -> String {
        isStandardized(path) ? path : URL(fileURLWithPath: path).standardizedFileURL.path
    }

    /// True only for paths standardization returns unchanged. It says false for some of those, such as names that
    /// are not ASCII or start with a dot.
    package static func isStandardized(_ path: String) -> Bool {
        var path = path
        return path.withUTF8 { bytes in
            guard bytes.count > 1, bytes[0] == UInt8(ascii: "/"), bytes[bytes.count - 1] != UInt8(ascii: "/") else {
                return false
            }
            var previous: UInt8 = 0
            for byte in bytes {
                if byte == 0 || byte >= 0x80 { return false }
                if previous == UInt8(ascii: "/"), byte == UInt8(ascii: "/") || byte == UInt8(ascii: ".") { return false }
                previous = byte
            }
            // Standardization drops the /private prefix of some system folders.
            return !bytes.starts(with: "/private".utf8)
        }
    }
}

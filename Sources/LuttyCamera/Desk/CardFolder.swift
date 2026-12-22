import Foundation
import os

/// Lists folders on a card.
///
/// macOS's exFAT driver, tried on this camera's 256 GB card, fails with an I/O error or silently leaves files out
/// when one folder is listed twice at the same moment. So Lutty lists one folder at a time, and because Finder or
/// Spotlight may be reading too, it believes a list only when two in a row agree.
enum CardFolder {
    struct Entry: Sendable {
        var url: URL
        var isFolder: Bool
        var size: UInt64
        var modified: Date
        /// The read-only flag, which is how cameras mark a protected picture.
        var isLocked: Bool
    }

    private static let lock = NSLock()
    private static let attempts = 8

    /// Hidden files are left out, among them the `._` files macOS writes. A folder that does not exist is empty.
    /// Tests replace `list`, the one read of a folder's names.
    static func entries(_ folder: URL, on volume: URL,
                        list: (String) throws(Failure) -> [String] = { path throws(Failure) in try names(path) }) throws -> [Entry] {
        let path = folder.path(percentEncoded: false)
        let names: [String] = try lock.withLock {
            var last: [String]?, code: Int32 = 0
            for attempt in 0..<attempts {
                if attempt > 1 { usleep(useconds_t(20_000 * attempt)) }
                do throws(Failure) {
                    let names = try list(path)
                    if names == last { return names }
                    last = names
                } catch {
                    code = error.code
                    if [ENOENT, ENOTDIR, EPERM, EACCES].contains(code) { break }
                }
            }
            try requireVolume(volume)
            if code == ENOENT || code == ENOTDIR { return [] }
            guard code == 0, last == nil else { throw CardAccess.error(code == 0 ? EIO : code, at: folder) }
            throw CameraError.card("The card's folder keeps changing. Try again in a moment.")
        }
        return names.compactMap { name in
            var info = stat()
            guard lstat(path + "/" + name, &info) == 0 else { return nil }
            let kind = info.st_mode & S_IFMT
            guard kind == S_IFDIR || kind == S_IFREG else { return nil }
            let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
            return Entry(url: folder.appending(path: name, directoryHint: kind == S_IFDIR ? .isDirectory : .notDirectory),
                         isFolder: kind == S_IFDIR, size: UInt64(max(0, info.st_size)), modified: Date(timeIntervalSince1970: modified),
                         isLocked: info.st_flags & UInt32(UF_IMMUTABLE) != 0)
        }
    }

    struct Failure: Error { var code: Int32 }

    static func names(_ path: String) throws(Failure) -> [String] {
        guard let folder = opendir(path) else { throw Failure(code: errno) }
        defer { closedir(folder) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(folder) else {
                guard errno == 0 else { throw Failure(code: errno) }
                return names.sorted()
            }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if !name.hasPrefix(".") { names.append(name) }
        }
    }

    static func requireVolume(_ volume: URL) throws {
        var info = stat()
        guard stat(volume.path(percentEncoded: false), &info) == 0 else {
            throw CardAccess.error(errno == ENOENT ? EIO : errno, at: volume)
        }
    }
}

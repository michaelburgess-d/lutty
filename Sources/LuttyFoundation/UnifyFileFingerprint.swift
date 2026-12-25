import Darwin
import Foundation

/// A cache key for one revision of a local regular file. Reading it does not open or hash the file.
public struct UnifyFileFingerprint: Codable, Hashable, Sendable {
    private let device: Int32
    private let inode: UInt64
    private let size: Int64
    private let birthSeconds: Int
    private let birthNanoseconds: Int
    private let modifiedSeconds: Int
    private let modifiedNanoseconds: Int
    private let changedSeconds: Int
    private let changedNanoseconds: Int

    /// Follows symbolic links. Returns nil when the target is missing, unreadable by stat, or not a regular file.
    public static func resolved(_ url: URL) -> Self? {
        guard url.isFileURL else { return nil }
        var info = stat()
        let result = url.mediaFile.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return stat(path, &info)
        }
        guard result == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        return Self(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                    birthSeconds: info.st_birthtimespec.tv_sec, birthNanoseconds: info.st_birthtimespec.tv_nsec,
                    modifiedSeconds: info.st_mtimespec.tv_sec, modifiedNanoseconds: info.st_mtimespec.tv_nsec,
                    changedSeconds: info.st_ctimespec.tv_sec, changedNanoseconds: info.st_ctimespec.tv_nsec)
    }

    /// Whether `other` is probably this file in another place. A file moved on one disk keeps its number and birth
    /// time. A copy keeps its size and modified time, which some disks round to 2 seconds.
    public func isLikelySameFile(as other: Self) -> Bool {
        if device == other.device, inode == other.inode, birthSeconds == other.birthSeconds,
           birthNanoseconds == other.birthNanoseconds { return true }
        return size == other.size && abs(modifiedSeconds - other.modifiedSeconds) <= 2
    }
}

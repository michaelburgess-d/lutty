import Darwin
import Foundation

/// Named manifests and JSON options accept regular files, including symlinks to regular files.
package enum BoundedInput {
    package static let manifestByteLimit = 16 * 1024 * 1024
    package static let jsonOptionByteLimit = 4 * 1024 * 1024
    package static let chunkSize = 64 * 1024

    package struct Invalid: LocalizedError {
        package let message: String
        package var errorDescription: String? { message }
    }

    package static func readRegularFile(_ url: URL, limit: Int, limitMessage: String) throws -> Data {
        try Task.checkCancellation()
        // Open nonblocking before checking the descriptor's type, so a FIFO (even behind a
        // symlink or substituted just before open) cannot wait for a producer.
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw posixError(errno, at: url) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw posixError(errno, at: url) }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw Invalid(message: "Expected a regular file at \(url.path).")
        }
        guard info.st_size <= limit else { throw Invalid(message: limitMessage) }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while data.count <= limit {
            try Task.checkCancellation()
            let requested = min(limit + 1 - data.count, buffer.count)
            let count = Darwin.read(descriptor, &buffer, requested)
            if count == 0 { return data }
            if count < 0 {
                let code = errno
                if code == EINTR { continue }
                throw posixError(code, at: url)
            }
            data.append(contentsOf: buffer.prefix(count))
        }
        throw Invalid(message: limitMessage)
    }

    private static func posixError(_ code: Int32, at url: URL) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path])
    }
}

import Darwin
import Foundation

/// Serializes cooperating recipe readers and writers on the directory inode. The transaction directory
/// blocks reads after an interruption and retains displaced files for recovery. Only these two recipe
/// names and files created in the private directory are owned by the transaction.
enum UnifyRecipeTransaction {
    static let pending = ".lutty-recipe-transaction"

    struct Recovery: LocalizedError {
        let location: URL
        var cause: Error? = nil

        var errorDescription: String? {
            let reason = cause.map { " \($0.localizedDescription)" } ?? ""
            return "Check the interrupted recipe save in \(location.path) before opening or saving this recipe. "
                + "See previous-state.txt for the original state and previous-*.json for the files moved aside.\(reason)"
        }
    }

    static func withDirectory<T>(_ folder: URL, lock: Int32, _ body: (Int32) throws -> T) throws -> T {
        try Task.checkCancellation()
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw ExportPublication.error(errno, at: folder) }
        defer { close(directory) }
        while flock(directory, lock | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            guard code == EWOULDBLOCK else { throw ExportPublication.error(code, at: folder) }
            try Task.checkCancellation()
            // The lock covers only local file I/O. Check cancellation while another process holds it.
            usleep(10_000)
        }
        if try entry(pending, in: directory, at: folder) != nil {
            throw Recovery(location: folder.appending(path: pending))
        }
        return try body(directory)
    }

    static func write(_ files: [(String, Data)], in folder: URL, replacing: Bool,
                      beforePublishing: (URL) throws -> Void) throws {
        try withDirectory(folder, lock: LOCK_EX) { directory in
            var originals: [String: UnifyFileIdentity] = [:]
            for (name, _) in files {
                guard let original = try entry(name, in: directory, at: folder) else { continue }
                let url = folder.appending(path: name)
                guard replacing else { throw ExportPublication.error(EEXIST, at: url) }
                guard original.st_mode & S_IFMT == S_IFREG else { throw ExportPublication.error(EINVAL, at: url) }
                originals[name] = UnifyFileIdentity(original)
            }

            let stagingURL = folder.appending(path: pending)
            guard mkdirat(directory, pending, 0o700) == 0 else {
                let code = errno
                if code == EEXIST { throw Recovery(location: stagingURL) }
                throw ExportPublication.error(code, at: stagingURL)
            }
            let staging = openat(directory, pending, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard staging >= 0 else { throw Recovery(location: stagingURL, cause: ExportPublication.error(errno, at: stagingURL)) }
            defer { close(staging) }
            var info = stat()
            guard fstat(staging, &info) == 0 else {
                throw Recovery(location: stagingURL, cause: ExportPublication.error(errno, at: stagingURL))
            }
            let stagingIdentity = UnifyFileIdentity(info)
            var owned: [String: UnifyFileIdentity] = [:]
            var displaced: [String] = []
            var published: [String] = []

            do {
                // Identify the original pair even if the process stops between directory updates.
                let previous = files.map { name, _ in "\(name): \(originals[name] == nil ? "absent" : "present")" }
                let receipt = Data((previous.joined(separator: "\n") + "\n").utf8)
                try stage(receipt, name: "previous-state.txt", in: staging, at: stagingURL, owned: &owned)
                for (name, data) in files {
                    try stage(data, name: "new-" + name, in: staging, at: stagingURL, owned: &owned)
                }
                try sync(staging, at: stagingURL)
                try sync(directory, at: folder)

                for (name, _) in files {
                    if let original = originals[name] {
                        try require(original, name: name, in: directory, at: folder)
                        let backup = "previous-" + name
                        try move(name, from: directory, to: backup, in: staging, at: stagingURL)
                        displaced.append(name)
                        try require(original, name: backup, in: staging, at: stagingURL)
                        owned[backup] = original
                        try sync(staging, at: stagingURL)
                        try sync(directory, at: folder)
                    }
                    try beforePublishing(folder.appending(path: name))
                    let staged = "new-" + name
                    try require(owned[staged], name: staged, in: staging, at: stagingURL)
                    try move(staged, from: staging, to: name, in: directory, at: folder)
                    published.append(name)
                }
                for (name, _) in files {
                    try require(owned["new-" + name], name: name, in: directory, at: folder)
                }
                try sync(staging, at: stagingURL)
                try sync(directory, at: folder)
            } catch let cause {
                do {
                    for name in published.reversed() {
                        let staged = "new-" + name
                        try require(owned[staged], name: name, in: directory, at: folder)
                        try move(name, from: directory, to: staged, in: staging, at: stagingURL)
                    }
                    for name in displaced.reversed() {
                        let backup = "previous-" + name
                        try require(owned[backup], name: backup, in: staging, at: stagingURL)
                        try move(backup, from: staging, to: name, in: directory, at: folder)
                    }
                    try sync(staging, at: stagingURL)
                    try sync(directory, at: folder)
                    try retire(staging, identity: stagingIdentity, owned: owned, from: directory, at: folder)
                } catch {
                    let recovery = error as? Recovery
                    let reason = recovery?.cause ?? error
                    throw Recovery(location: recovery?.location ?? stagingURL, cause: LuttyError.message(
                        "\(cause.localizedDescription) Recipe recovery failed. \(reason.localizedDescription)"
                    ))
                }
                throw cause
            }
            try retire(staging, identity: stagingIdentity, owned: owned, from: directory, at: folder)
        }
    }

    private static func stage(_ data: Data, name: String, in directory: Int32, at folder: URL,
                              owned: inout [String: UnifyFileIdentity]) throws {
        let url = folder.appending(path: name)
        let descriptor = openat(directory, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw ExportPublication.error(errno, at: url) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw ExportPublication.error(errno, at: url) }
        owned[name] = UnifyFileIdentity(info)
        try file.write(contentsOf: data)
        try sync(descriptor, at: url)
        try file.close()
    }

    private static func retire(_ staging: Int32, identity: UnifyFileIdentity, owned: [String: UnifyFileIdentity],
                               from directory: Int32, at folder: URL) throws {
        var location = folder.appending(path: pending)
        do {
            try require(identity, name: pending, in: directory, at: folder)
            let retired = ".lutty-recipe-\(UUID().uuidString)"
            try move(pending, from: directory, to: retired, in: directory, at: folder)
            location = folder.appending(path: retired)
            // Keep the backups until the removal of the pending marker is durable.
            try sync(directory, at: folder)
            for (name, receipt) in owned {
                if (try? require(receipt, name: name, in: staging, at: location)) != nil {
                    unlinkat(staging, name, 0)
                }
            }
            if (try? require(identity, name: retired, in: directory, at: folder)) != nil {
                unlinkat(directory, retired, AT_REMOVEDIR)
            }
        } catch {
            throw Recovery(location: location, cause: error)
        }
    }

    private static func entry(_ name: String, in directory: Int32, at folder: URL) throws -> stat? {
        var info = stat()
        if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return info }
        let code = errno
        if code == ENOENT { return nil }
        throw ExportPublication.error(code, at: folder.appending(path: name))
    }

    private static func require(_ receipt: UnifyFileIdentity?, name: String, in directory: Int32,
                                at folder: URL) throws {
        guard let receipt, try entry(name, in: directory, at: folder).map(UnifyFileIdentity.init) == receipt else {
            throw ExportPublication.error(ESTALE, at: folder.appending(path: name))
        }
    }

    private static func move(_ name: String, from source: Int32, to target: String, in destination: Int32,
                             at folder: URL) throws {
        guard renameatx_np(source, name, destination, target, UInt32(RENAME_EXCL)) == 0 else {
            throw ExportPublication.error(errno, at: folder.appending(path: target))
        }
    }

    private static func sync(_ descriptor: Int32, at url: URL) throws {
        while fsync(descriptor) != 0 {
            let code = errno
            if code != EINTR { throw ExportPublication.error(code, at: url) }
        }
    }
}

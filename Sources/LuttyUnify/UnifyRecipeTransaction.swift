import Darwin
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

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

    struct Busy: LocalizedError {
        let folder: URL

        var errorDescription: String? {
            "Another process is opening or saving the reel recipe in \(folder.path). Try again shortly."
        }
    }

    struct UnsupportedVolume: LocalizedError {
        let folder: URL

        var errorDescription: String? {
            "The volume containing \(folder.path) cannot safely rename recipe files and folders without "
                + "overwriting occupied names. Save the reel recipe to a different volume."
        }
    }

    typealias ExclusiveRename = (Int32, String, Int32, String) -> Int32

    static func withDirectory<T>(_ folder: URL, lock: Int32, waitingForLock: Bool = true,
                                 _ body: (Int32) throws -> T) throws -> T {
        try Task.checkCancellation()
        let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard directory >= 0 else { throw ExportPublication.error(errno, at: folder) }
        defer { close(directory) }
        do {
            try POSIXFileLock.acquireFlock(
                descriptor: directory,
                operation: lock,
                timeout: nil,
                wait: waitingForLock,
                checkCancellation: true
            )
        } catch let error as POSIXError {
            if error.code == .EWOULDBLOCK && !waitingForLock {
                throw Busy(folder: folder)
            }
            throw ExportPublication.error(error.code.rawValue, at: folder)
        }
        if try entry(pending, in: directory, at: folder) != nil {
            throw Recovery(location: folder.appending(path: pending))
        }
        return try body(directory)
    }

    static func write(_ files: [(String, Data)], in folder: URL, replacing: Bool, waitingForLock: Bool = true,
                      rename: ExclusiveRename = renameExclusively, beforePublishing: (URL) throws -> Void) throws {
        try withDirectory(folder, lock: LOCK_EX, waitingForLock: waitingForLock) { directory in
            var originals: [String: UnifyFileIdentity] = [:]
            for (name, _) in files {
                guard let original = try entry(name, in: directory, at: folder) else { continue }
                let url = folder.appending(path: name)
                guard replacing else { throw ExportPublication.error(EEXIST, at: url) }
                guard original.st_mode & S_IFMT == S_IFREG else { throw ExportPublication.error(EINVAL, at: url) }
                originals[name] = UnifyFileIdentity(original)
            }

            let scratchName = ".lutty-recipe-\(UUID().uuidString)"
            let scratchURL = folder.appending(path: scratchName)
            let stagingURL = folder.appending(path: pending)
            guard mkdirat(directory, scratchName, 0o700) == 0 else {
                throw ExportPublication.error(errno, at: scratchURL)
            }
            let staging = openat(directory, scratchName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard staging >= 0 else {
                throw Recovery(location: scratchURL, cause: ExportPublication.error(errno, at: scratchURL))
            }
            defer { close(staging) }
            var info = stat()
            guard fstat(staging, &info) == 0 else {
                throw Recovery(location: scratchURL, cause: ExportPublication.error(errno, at: scratchURL))
            }
            let stagingIdentity = UnifyFileIdentity(info)
            var owned: [String: UnifyFileIdentity] = [:]
            var displaced: [String] = []
            var published: [String] = []

            do {
                // Test regular-file rename with the receipt inside scratch. Arm recovery with a directory
                // rename only after staging is complete. Neither operation touches a public recipe name.
                let previous = files.map { name, _ in "\(name): \(originals[name] == nil ? "absent" : "present")" }
                let receipt = Data((previous.joined(separator: "\n") + "\n").utf8)
                let probe = "prepared-state.txt"
                try stage(receipt, name: probe, in: staging, at: scratchURL, owned: &owned)
                owned["previous-state.txt"] = owned[probe]
                try move(probe, from: staging, to: "previous-state.txt", in: staging, at: scratchURL, rename: rename)
                owned.removeValue(forKey: probe)
                for (name, data) in files {
                    try stage(data, name: "new-" + name, in: staging, at: scratchURL, owned: &owned)
                }
                try sync(staging, at: scratchURL)
                try require(stagingIdentity, name: scratchName, in: directory, at: folder)
                try move(scratchName, from: directory, to: pending, in: directory, at: folder, rename: rename)
            } catch {
                guard (try? require(stagingIdentity, name: scratchName, in: directory, at: folder)) != nil else {
                    // If the rename's result cannot be verified, leave any staged data for inspection.
                    throw Recovery(location: stagingURL, cause: error)
                }
                clean(staging, identity: stagingIdentity, owned: owned, name: scratchName, in: directory, at: folder)
                if error is UnsupportedVolume { throw UnsupportedVolume(folder: folder) }
                throw error
            }

            do {
                try require(stagingIdentity, name: pending, in: directory, at: folder)
                try sync(directory, at: folder)
                for (name, _) in files {
                    if let original = originals[name] {
                        try require(original, name: name, in: directory, at: folder)
                        let backup = "previous-" + name
                        try move(name, from: directory, to: backup, in: staging, at: stagingURL, rename: rename)
                        displaced.append(name)
                        try require(original, name: backup, in: staging, at: stagingURL)
                        owned[backup] = original
                        try sync(staging, at: stagingURL)
                        try sync(directory, at: folder)
                    }
                    try beforePublishing(folder.appending(path: name))
                    let staged = "new-" + name
                    try require(owned[staged], name: staged, in: staging, at: stagingURL)
                    try move(staged, from: staging, to: name, in: directory, at: folder, rename: rename)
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
                        try move(name, from: directory, to: staged, in: staging, at: stagingURL, rename: rename)
                    }
                    for name in displaced.reversed() {
                        let backup = "previous-" + name
                        try require(owned[backup], name: backup, in: staging, at: stagingURL)
                        try move(backup, from: staging, to: name, in: directory, at: folder, rename: rename)
                    }
                    if !published.isEmpty || !displaced.isEmpty {
                        try sync(staging, at: stagingURL)
                        try sync(directory, at: folder)
                    }
                    try retire(staging, identity: stagingIdentity, owned: owned, from: directory, at: folder, rename: rename)
                } catch {
                    let recovery = error as? Recovery
                    let reason = recovery?.cause ?? error
                    // If the first public move failed and the original names still match, there is
                    // no displaced pair to protect. An empty marker can be removed without rename.
                    if displaced.isEmpty, published.isEmpty, recovery?.location == stagingURL,
                       reason is UnsupportedVolume,
                       files.allSatisfy({ name, _ in
                           (try? originalMatches(originals[name], name: name, in: directory, at: folder)) == true
                       }),
                       clean(staging, identity: stagingIdentity, owned: owned, name: pending, in: directory, at: folder) {
                        if cause is UnsupportedVolume { throw UnsupportedVolume(folder: folder) }
                        throw cause
                    }
                    throw Recovery(location: recovery?.location ?? stagingURL, cause: LuttyError.message(
                        "\(cause.localizedDescription) Recipe recovery failed. \(reason.localizedDescription)"
                    ))
                }
                throw cause
            }
            try retire(staging, identity: stagingIdentity, owned: owned, from: directory, at: folder, rename: rename)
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
        do {
            try file.write(contentsOf: data)
            try sync(descriptor, at: url)
        } catch {
            if fstat(descriptor, &info) == 0 { owned[name] = UnifyFileIdentity(info) }
            throw error
        }
        // Some filesystems assign the final inode only when data is allocated.
        guard fstat(descriptor, &info) == 0 else { throw ExportPublication.error(errno, at: url) }
        owned[name] = UnifyFileIdentity(info)
        try file.close()
    }

    private static func retire(_ staging: Int32, identity: UnifyFileIdentity, owned: [String: UnifyFileIdentity],
                               from directory: Int32, at folder: URL, rename: ExclusiveRename) throws {
        var location = folder.appending(path: pending)
        do {
            try require(identity, name: pending, in: directory, at: folder)
            let retired = ".lutty-recipe-\(UUID().uuidString)"
            try move(pending, from: directory, to: retired, in: directory, at: folder, rename: rename)
            location = folder.appending(path: retired)
            // Keep the backups until the removal of the pending marker is durable.
            try sync(directory, at: folder)
            clean(staging, identity: identity, owned: owned, name: retired, in: directory, at: folder)
        } catch {
            throw Recovery(location: location, cause: error)
        }
    }

    @discardableResult
    private static func clean(_ staging: Int32, identity: UnifyFileIdentity, owned: [String: UnifyFileIdentity],
                              name: String, in directory: Int32, at folder: URL) -> Bool {
        let location = folder.appending(path: name)
        guard (try? require(identity, name: name, in: directory, at: folder)) != nil else { return false }
        for (file, receipt) in owned {
            if (try? require(receipt, name: file, in: staging, at: location)) != nil {
                unlinkat(staging, file, 0)
            }
        }
        guard (try? require(identity, name: name, in: directory, at: folder)) != nil else { return false }
        return unlinkat(directory, name, AT_REMOVEDIR) == 0
    }

    private static func originalMatches(_ receipt: UnifyFileIdentity?, name: String, in directory: Int32,
                                        at folder: URL) throws -> Bool {
        try entry(name, in: directory, at: folder).map(UnifyFileIdentity.init) == receipt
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

    static func renameExclusively(_ source: Int32, _ name: String, _ destination: Int32, _ target: String) -> Int32 {
        renameatx_np(source, name, destination, target, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
    }

    private static func move(_ name: String, from source: Int32, to target: String, in destination: Int32,
                             at folder: URL, rename: ExclusiveRename) throws {
        let code = rename(source, name, destination, target)
        if code == ENOTSUP || code == ENOSYS || code == EINVAL {
            throw UnsupportedVolume(folder: folder)
        }
        guard code == 0 else { throw ExportPublication.error(code, at: folder.appending(path: target)) }
    }

    private static func sync(_ descriptor: Int32, at url: URL) throws {
        while fsync(descriptor) != 0 {
            let code = errno
            if code != EINTR { throw ExportPublication.error(code, at: url) }
        }
    }
}

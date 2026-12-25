import Darwin
import Foundation
import os

/// Publishes a finished, verified file under a new name.
package enum ExportPublication {
    package static func publish(_ staged: URL, expected: UnifyFileIdentity, to destination: URL) throws
        -> UnifyFileIdentity {
        try publish(staged, expected: expected, to: destination, using: .live)
    }

    static func publish(_ staged: URL, expected: UnifyFileIdentity, to destination: URL,
                        using fileSystem: UnifyFileSystem) throws -> UnifyFileIdentity {
        guard let file = UnifyObservedFile.regularFile(at: staged), file.identity == expected, file.size > 0 else {
            throw error(ESTALE, at: staged)
        }
        switch try AtomicPublication.publishExclusively(staged, movie: expected, to: destination, using: fileSystem) {
        case let .published(identity, _): return identity
        case let .failed(code): throw error(code, at: destination)
        }
    }

    /// Includes birth time and matches only regular files, including during worker recovery.
    package static func receipt(for identity: UnifyFileIdentity) -> String {
        "\(identity.device):\(identity.inode):\(identity.birth.tv_sec):\(identity.birth.tv_nsec)"
    }

    package static func matches(_ receipt: String, at url: URL, size: Int64? = nil) -> Bool {
        guard let file = UnifyObservedFile.regularFile(at: url), file.size > 0,
              size.map({ file.size == $0 }) ?? true else { return false }
        return self.receipt(for: file.identity) == receipt
    }

    package static func error(_ code: Int32, at url: URL) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path])
    }
}

/// Scratch files are private even when the destination volume ignores ownership. Cleanup is
/// limited to regular files observed at the writer boundary or already verified by a publisher.
package final class ExportStaging: Sendable {
    private let folder: UnifyPrivateFolder
    private let owned = OSAllocatedUnfairLock(initialState: [String: UnifyFileIdentity]())
    private struct Readback {
        var readers = 0
        var finishRequested = false
    }
    private let readback = OSAllocatedUnfairLock(initialState: Readback())

    final class ReadLease: Sendable {
        private let staging: ExportStaging

        fileprivate init(_ staging: ExportStaging) { self.staging = staging }

        deinit { staging.releaseReadback() }
    }
    package var url: URL { folder.url }

    package init(beside destination: URL, prefix: String = ".lutty-") throws {
        folder = try UnifyPrivateFolder(beside: destination, prefix: prefix)
    }

    package func requireUnused(_ file: URL) throws {
        guard folder.isIntact, file.deletingLastPathComponent().path == url.path else {
            throw ExportPublication.error(ESTALE, at: file)
        }
        switch UnifyPathState.at(file) {
        case .missing: return
        case .present: throw ExportPublication.error(EEXIST, at: file)
        case let .unreadable(code): throw ExportPublication.error(code, at: file)
        }
    }

    package func recordWritten(_ file: URL, expected: UnifyFileIdentity? = nil) throws {
        guard file.deletingLastPathComponent().path == url.path,
              let observed = folder.regularFile(file.lastPathComponent),
              expected.map({ $0 == observed.identity }) ?? true else {
            throw ExportPublication.error(ESTALE, at: file)
        }
        try owned.withLock { entries in
            let name = file.lastPathComponent
            guard entries[name].map({ $0 == observed.identity }) ?? true else {
                throw ExportPublication.error(ESTALE, at: file)
            }
            entries[name] = observed.identity
        }
    }

    /// Called synchronously around AVAssetWriter.startWriting(), before progress callbacks.
    package func writerEntries() throws -> Set<String> {
        guard folder.isIntact else { throw ExportPublication.error(ESTALE, at: url) }
        return try Set(FileManager.default.contentsOfDirectory(atPath: url.path))
    }

    package func recordMovie(_ file: URL, since beforeStart: Set<String>) throws {
        try recordWritten(file)
        let remakers = try writerEntries().subtracting(beforeStart).filter { name in
            guard name.hasPrefix("Remaker-") else { return false }
            let suffix = name.dropFirst("Remaker-".count)
            return suffix.count == 6 && suffix.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }
        if remakers.count == 1, let name = remakers.first, let scratch = folder.regularFile(name) {
            owned.withLock { $0[name] = scratch.identity }
        }
    }

    package func holdsRecordedFile(_ file: URL) -> Bool {
        guard file.deletingLastPathComponent().path == url.path,
              let identity = owned.withLock({ $0[file.lastPathComponent] }) else { return false }
        return folder.regularFile(file.lastPathComponent)?.identity == identity
    }

    package func verifiedFile(_ file: URL) throws -> UnifyObservedFile {
        guard file.deletingLastPathComponent().path == url.path,
              let identity = owned.withLock({ $0[file.lastPathComponent] }),
              let observed = folder.regularFile(file.lastPathComponent), observed.identity == identity,
              observed.size > 0 else {
            throw ExportPublication.error(ESTALE, at: file)
        }
        return observed
    }

    @discardableResult
    package func publish(_ file: URL, to destination: URL) throws -> UnifyFileIdentity {
        let encoded = try verifiedFile(file)
        try Task.checkCancellation()
        return try ExportPublication.publish(file, expected: encoded.identity, to: destination)
    }

    func discard(_ file: URL) throws {
        let name = file.lastPathComponent
        guard file.deletingLastPathComponent().path == url.path,
              let identity = owned.withLock({ $0[name] }), folder.remove(name, ifIdentity: identity) else {
            throw ExportPublication.error(ESTALE, at: file)
        }
        owned.withLock { $0[name] = nil }
    }

    /// Keeps the staging files in place if the export returns while a readback is still in AVFoundation.
    func holdForReadback() -> ReadLease {
        readback.withLock { $0.readers += 1 }
        return ReadLease(self)
    }

    private func releaseReadback() {
        let clean = readback.withLock { state in
            state.readers -= 1
            return state.readers == 0 && state.finishRequested
        }
        if clean { removeOwnedFiles() }
    }

    package func finish() {
        let clean = readback.withLock { state in
            guard !state.finishRequested else { return false }
            state.finishRequested = true
            return state.readers == 0
        }
        if clean { removeOwnedFiles() }
    }

    /// Cleans up partial files and nested staging folders after an abandoned attempt whose own cleanup
    /// never ran. Only touches entries inside this intact private folder.
    package func discardAbandoned() {
        finish()
        folder.removeAbandonedScratch()
    }

    private func removeOwnedFiles() {
        for (name, identity) in owned.withLock({ $0 }) {
            folder.remove(name, ifIdentity: identity)
        }
        folder.removeIfEmpty()
    }
}

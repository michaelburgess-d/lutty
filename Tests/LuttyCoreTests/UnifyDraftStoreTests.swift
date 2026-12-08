import Darwin
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyUnify

// Draft folder ownership: only confirmed drafts are deleted, never recursively, and only the folders of
// instances that have exited are cleaned. Interrupted renders are reported with what may remain on disk.

private func draftRoot() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: "LuttyDraftStore-\(UUID().uuidString)",
                                                                directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    return root
}

/// Whether anything, including a link, is at `url`.
private func exists(_ url: URL) -> Bool {
    var info = stat()
    return lstat(url.path, &info) == 0
}

/// A file written at `url`, standing in for a rendered draft, with its identity.
@discardableResult
private func file(_ url: URL, _ text: String = "movie") throws -> UnifyFileIdentity {
    try Data(text.utf8).write(to: url, options: .withoutOverwriting)
    return try #require(UnifyFileIdentity.regularFile(at: url))
}

private func draftName() -> String { "\(UUID().uuidString).mp4" }

/// The pid of a process that has exited.
private func exitedPID() throws -> pid_t {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/true")
    try process.run()
    process.waitUntilExit()
    return process.processIdentifier
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct UnifyDraftStoreTests {
    @Test func unifyDraftStoreDeletesOnlyConfirmedDraftsAndNeverUnknownEntries() throws {
        let root = try draftRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UnifyDraftStore(root: root)
        #expect(UnifyDraftStore.instanceOwner(store.folder.lastPathComponent) == getpid())

        let kept = store.newDraftURL()
        let draft = try #require(try store.adopt(kept, identity: try file(kept)))
        // A wrong identity, or a path outside this folder, is never adopted.
        let other = store.newDraftURL()
        try file(other)
        let unrelated = try #require(UnifyFileIdentity.regularFile(at: kept))
        #expect(try store.adopt(other, identity: unrelated) == nil)
        let outside = root.appending(path: draftName())
        #expect(try store.adopt(outside, identity: try file(outside)) == nil)

        // A file that took the draft's name is not the draft and survives disposal.
        let replaced = store.newDraftURL()
        let confirmed = try #require(try store.adopt(replaced, identity: try file(replaced)))
        try FileManager.default.removeItem(at: replaced)
        try file(replaced, "someone else's")
        #expect(!store.discard(confirmed))
        #expect(exists(replaced))

        // An occupied or refused output, a partial file core kept and unknown entries are all left by close.
        let marker = store.folder.appending(path: "marker.txt")
        try file(marker)
        #expect(store.discard(draft))
        #expect(!exists(kept))
        store.close()
        store.close()
        #expect(exists(other) && exists(replaced) && exists(marker) && exists(outside))
        #expect(exists(store.folder.appending(path: UnifyDraftStore.ownerName)))
        #expect(exists(store.folder), "A folder that still holds unknown entries is never removed")
    }

    @Test func ledgerCompletesShortWritesAndRetriesEINTR() throws {
        let root = try draftRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UnifyDraftStore(root: root)
        let draft = store.newDraftURL()
        let identity = try file(draft)
        var calls = 0
        let adopted = try store.adopt(draft, identity: identity) { fd, bytes, count in
            calls += 1
            if calls == 1 {
                errno = EINTR
                return -1
            }
            return Darwin.write(fd, bytes, min(7, count))
        }
        #expect(adopted != nil && calls > 2)
        store.releaseWithoutCleanup()
        #expect(UnifyDraftStore.removeAbandoned(in: root) == 1)
        #expect(!exists(draft))
    }

    @Test func failedAppendRemovesMovieAndLongLedgerPreservesUnknownEntries() throws {
        let root = try draftRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UnifyDraftStore(root: root)
        let failed = store.newDraftURL()
        let failedIdentity = try file(failed)
        let ledger = store.folder.appending(path: UnifyDraftStore.ownerName)
        let fd = try FileHandle(forWritingTo: ledger)
        defer { try? fd.close() }
        let missingRecord = "\(draftName())\t0 0 0 0\n"
        let prefix = Data(String(repeating: missingRecord, count: 22_000).utf8)
        #expect(prefix.count > 1 << 20)
        try fd.write(contentsOf: prefix)
        // Also exercise the bounded record scanner's resynchronization across read chunks.
        try fd.write(contentsOf: Data((String(repeating: "x", count: 9_000) + "\n").utf8))
        let offset = try fd.offset()
        var calls = 0
        let error = try #require(throws: NSError.self) {
            try store.adopt(failed, identity: failedIdentity) { descriptor, bytes, count in
                calls += 1
                if calls == 1 { return Darwin.write(descriptor, bytes, count - 1) }
                errno = ENOSPC
                return -1
            }
        }
        #expect(error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC))
        #expect(try fd.seekToEnd() == offset)
        #expect(!exists(failed))

        let recorded = store.newDraftURL()
        #expect(try store.adopt(recorded, identity: file(recorded)) != nil)
        let unknown = store.newDraftURL()
        let identity = try file(unknown, "keep uncommitted")
        try fd.seekToEnd()
        let tail = "\(unknown.lastPathComponent)\t\(identity.device) \(identity.inode) \(identity.birth.tv_sec) \(identity.birth.tv_nsec)"
        try fd.write(contentsOf: Data(tail.utf8))
        store.releaseWithoutCleanup()
        #expect(UnifyDraftStore.removeAbandoned(in: root) == 1)
        #expect(!exists(recorded) && !exists(failed) && exists(unknown))
        #expect(UnifyDraftStore.removeAbandoned(in: root) == 0)
        #expect(!exists(failed) && exists(unknown) && exists(ledger))
    }

    @Test func failedAppendPreservesReplacementAndReportsItsLastVerifiedLocation() throws {
        let root = try draftRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UnifyDraftStore(root: root)
        let output = store.newDraftURL()
        let identity = try file(output)
        let moved = store.newDraftURL()
        let replacement = store.newDraftURL()
        let replacementID = try file(replacement, "replacement")
        let unknown = store.folder.appending(path: "keep.txt")
        let unknownID = try file(unknown, "unknown")

        let recovery = try #require(throws: UnifyDraftStore.AdoptionRecovery.self) {
            try store.adopt(output, identity: identity, removeFile: { _, _ in
                Issue.record("Cleanup tried to remove a replacement")
                return -1
            }) { _, _, _ in
                if Darwin.rename(output.path, moved.path) != 0 || Darwin.rename(replacement.path, output.path) != 0 {
                    Issue.record("Could not substitute the replacement fixture")
                }
                errno = ENOSPC
                return -1
            }
        }
        #expect(recovery.url == output)
        #expect(UnifyDraftStore.userMessage(for: recovery, root: root).contains(output.path))
        store.releaseWithoutCleanup()
        for _ in 0..<2 { #expect(UnifyDraftStore.removeAbandoned(in: root) == 0) }
        try expectSurvivor(output, in: store.folder, identity: replacementID, bytes: "replacement")
        try expectSurvivor(moved, in: store.folder, identity: identity, bytes: "movie")
        try expectSurvivor(unknown, in: store.folder, identity: unknownID, bytes: "unknown")
    }

    @Test func failedAppendReportsTheMovieIfUnlinkFails() throws {
        let root = try draftRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UnifyDraftStore(root: root)
        let output = store.newDraftURL()
        let identity = try file(output)
        var cleanupCalls = 0
        let recovery = try #require(throws: UnifyDraftStore.AdoptionRecovery.self) {
            try store.adopt(output, identity: identity, removeFile: { _, name in
                cleanupCalls += 1
                #expect(name == output.lastPathComponent)
                errno = EACCES
                return -1
            }) { _, _, _ in
                errno = ENOSPC
                return -1
            }
        }
        #expect(cleanupCalls == 1 && recovery.url == output)
        let text = UnifyDraftStore.userMessage(for: recovery, root: root)
        #expect(text.contains(String(cString: strerror(ENOSPC))))
        #expect(text.contains(String(cString: strerror(EACCES))))
        #expect(text.contains(output.path))
        store.close()
        for _ in 0..<2 { #expect(UnifyDraftStore.removeAbandoned(in: root) == 0) }
        try expectSurvivor(output, in: store.folder, identity: identity, bytes: "movie")
    }

    @Test func unifyDraftStoreCloseRemovesItsDraftsAndEmptyFolder() throws {
        let root = try draftRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UnifyDraftStore(root: root)
        var adopted: [URL] = []
        for _ in 0..<2 {
            let url = store.newDraftURL()
            #expect(try store.adopt(url, identity: try file(url)) != nil)
            adopted.append(url)
        }
        store.close()
        #expect(adopted.allSatisfy { !exists($0) })
        #expect(!exists(store.folder))
        #expect(exists(root))
    }

    @Test func unifyDraftCleanupLeavesRunningInstancesAlone() throws {
        let root = try draftRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let running = try UnifyDraftStore(root: root)
        defer { running.close() }
        let url = running.newDraftURL()
        #expect(try running.adopt(url, identity: try file(url)) != nil)
        // An earlier version's folder whose process is still running.
        let legacy = root.appending(path: "\(getpid())-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: false)
        let legacyDraft = legacy.appending(path: draftName())
        try file(legacyDraft)

        #expect(UnifyDraftStore.removeAbandoned(in: root) == 0)
        #expect(exists(url) && exists(legacyDraft))
        #expect(exists(running.folder.appending(path: UnifyDraftStore.ownerName)))
    }

    @Test func unifyDraftCleanupRemovesOnlyRecordedDraftsOfExitedInstances() throws {
        let root = try draftRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let crashed = try UnifyDraftStore(root: root)
        let recorded = crashed.newDraftURL()
        #expect(try crashed.adopt(recorded, identity: try file(recorded)) != nil)
        let unconfirmed = crashed.newDraftURL()
        let unconfirmedIdentity = try file(unconfirmed, "unconfirmed")
        let marker = crashed.folder.appending(path: "marker.txt")
        let markerIdentity = try file(marker, "marker")
        let replaced = crashed.newDraftURL()
        #expect(try crashed.adopt(replaced, identity: try file(replaced)) != nil)
        crashed.releaseWithoutCleanup()
        try FileManager.default.removeItem(at: replaced)
        let replacementIdentity = try file(replaced, "replacement")
        let folder = try moveToExitedInstance(crashed.folder, in: root)

        let clean = try UnifyDraftStore(root: root)
        let only = clean.newDraftURL()
        #expect(try clean.adopt(only, identity: try file(only)) != nil)
        clean.releaseWithoutCleanup()

        #expect(UnifyDraftStore.removeAbandoned(in: root) == 2)
        #expect(!exists(folder.appending(path: recorded.lastPathComponent)) && !exists(clean.folder))
        #expect(UnifyDraftStore.removeAbandoned(in: root) == 0)
        #expect(exists(folder.appending(path: UnifyDraftStore.ownerName)))
        try expectSurvivor(unconfirmed, in: folder, identity: unconfirmedIdentity, bytes: "unconfirmed")
        try expectSurvivor(replaced, in: folder, identity: replacementIdentity, bytes: "replacement")
        try expectSurvivor(marker, in: folder, identity: markerIdentity, bytes: "marker")
    }

    @Test func unifyDraftCleanupAfterClosePreservesSurvivingIdentities() throws {
        let root = try draftRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UnifyDraftStore(root: root)
        let recorded = store.newDraftURL()
        #expect(try store.adopt(recorded, identity: try file(recorded)) != nil)
        let unconfirmed = store.newDraftURL()
        let unconfirmedIdentity = try file(unconfirmed, "unconfirmed")
        let replaced = store.newDraftURL()
        #expect(try store.adopt(replaced, identity: try file(replaced)) != nil)
        try FileManager.default.removeItem(at: replaced)
        let replacementIdentity = try file(replaced, "replacement")
        let marker = store.folder.appending(path: "marker.txt")
        let markerIdentity = try file(marker, "marker")

        store.close()
        let folder = try moveToExitedInstance(store.folder, in: root)
        #expect(UnifyDraftStore.removeAbandoned(in: root) == 0)
        #expect(!exists(folder.appending(path: recorded.lastPathComponent)))
        #expect(exists(folder.appending(path: UnifyDraftStore.ownerName)))
        try expectSurvivor(unconfirmed, in: folder, identity: unconfirmedIdentity, bytes: "unconfirmed")
        try expectSurvivor(replaced, in: folder, identity: replacementIdentity, bytes: "replacement")
        try expectSurvivor(marker, in: folder, identity: markerIdentity, bytes: "marker")
    }

    private func moveToExitedInstance(_ folder: URL, in root: URL) throws -> URL {
        let exited = root.appending(path: "\(try exitedPID())-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: folder, to: exited)
        return exited
    }

    private func expectSurvivor(_ original: URL, in folder: URL, identity: UnifyFileIdentity, bytes: String) throws {
        let url = folder.appending(path: original.lastPathComponent)
        #expect(UnifyFileIdentity.regularFile(at: url) == identity)
        #expect(try Data(contentsOf: url) == Data(bytes.utf8))
    }

    @Test func unifyDraftCleanupLimitsEarlierVersionsToDraftNames() throws {
        let root = try draftRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = root.appending(path: "\(try exitedPID())-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: false)
        let oldDraft = legacy.appending(path: draftName())
        try file(oldDraft)
        let notes = legacy.appending(path: "notes.txt")
        try file(notes)
        let nested = legacy.appending(path: ".lutty-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try file(nested.appending(path: "movie.mp4"))
        // An unrecognized folder at the root, and a link that resolves outside it.
        let foreign = root.appending(path: "Projects", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: false)
        let foreignDraft = foreign.appending(path: draftName())
        try file(foreignDraft)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "1-\(UUID().uuidString)"),
                                                   withDestinationURL: foreign)
        // Loose drafts from earlier versions: removed after an hour, and only with a draft's name.
        let stale = root.appending(path: draftName())
        let fresh = root.appending(path: draftName())
        let named = root.appending(path: "Holiday.mp4")
        for url in [stale, fresh, named] { try file(url) }
        let hourAgo = Date().addingTimeInterval(-7200)
        for url in [stale, named] {
            try FileManager.default.setAttributes([.modificationDate: hourAgo], ofItemAtPath: url.path)
        }

        #expect(UnifyDraftStore.removeAbandoned(in: root) == 2)
        #expect(!exists(oldDraft) && !exists(stale))
        #expect(exists(notes) && exists(nested.appending(path: "movie.mp4")) && exists(legacy))
        #expect(exists(foreignDraft) && exists(fresh) && exists(named))
    }

    @Test func unifyDraftStoreRefusesALinkedRoot() throws {
        let target = try draftRoot()
        defer { try? FileManager.default.removeItem(at: target) }
        let link = FileManager.default.temporaryDirectory.appending(path: "LuttyDraftLink-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        defer { try? FileManager.default.removeItem(at: link) }
        let stale = target.appending(path: draftName())
        try file(stale)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-7200)],
                                              ofItemAtPath: stale.path)
        #expect(throws: LuttyError.self) { try UnifyDraftStore(root: link) }
        #expect(UnifyDraftStore.removeAbandoned(in: link) == 0)
        #expect(exists(stale))
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == [stale.lastPathComponent])
    }

    @Test func unifyDraftMessagesHideTemporaryPaths() throws {
        let root = URL(filePath: "/var/folders/xy/T/Lutty Unify Drafts", directoryHint: .isDirectory)
        let error = LuttyError.message("Output already exists at /private/var/folders/xy/T/Lutty Unify Drafts/"
            + "123-\(UUID().uuidString)/\(draftName()).")
        let message = UnifyDraftStore.userMessage(for: error, root: root)
        #expect(message == "Output already exists at Lutty’s draft folder.")
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct UnifyInterruptionTests {
    private let destination = URL(filePath: "/Volumes/Card/Reel.mp4")

    @Test func unifyInterruptionReportsWhatRemainsAheadOfCancellation() {
        let unconfirmed = UnifyUnconfirmedPublication(url: destination)
        #expect(UnifyInterruption.classify(unconfirmed, cancelRequested: true, destination: destination)
            == .needsAttention(unconfirmed.localizedDescription, url: destination))
        let folder = URL(filePath: "/Volumes/Card/Lutty Recovery Reel 1234", directoryHint: .isDirectory)
        let recovery = UnifyPublicationRecovery(destination: destination, folder: folder)
        #expect(UnifyInterruption.classify(recovery, cancelRequested: true, destination: destination)
            == .needsAttention(recovery.localizedDescription, url: folder))
    }

    @Test func unifyInterruptionKeepsAFileSystemReasonWhenCancelled() {
        let full = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC), userInfo: [NSFilePathErrorKey: destination.path])
        #expect(UnifyInterruption.classify(full, cancelRequested: true, destination: destination)
            == .failed("Could not write to \(destination.path): \(String(cString: strerror(ENOSPC)))"))
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                              userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EIO))])
        #expect(UnifyInterruption.classify(wrapped, cancelRequested: false)
            == .failed("Could not save the video: \(String(cString: strerror(EIO)))."))
    }

    @Test func unifyInterruptionTreatsOtherFailuresAsCancelledOnlyWhenRequested() {
        #expect(UnifyInterruption.classify(CancellationError(), cancelRequested: false) == .cancelled)
        let stopped = LuttyError.message("The writer stopped.")
        #expect(UnifyInterruption.classify(stopped, cancelRequested: true) == .cancelled)
        #expect(UnifyInterruption.classify(stopped, cancelRequested: false) == .failed("The writer stopped."))
    }
}

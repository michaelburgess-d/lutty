import Darwin
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyUnify

// Draft folder ownership: only confirmed drafts are deleted, never recursively, and only the folders of
// instances that have exited are cleaned.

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
        let root = try scratchFolder()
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

        // Closing an instance whose folder holds only its drafts takes the drafts and the folder away.
        let tidy = try UnifyDraftStore(root: root)
        let drafts = [tidy.newDraftURL(), tidy.newDraftURL()]
        for url in drafts { #expect(try tidy.adopt(url, identity: try file(url)) != nil) }
        tidy.close()
        #expect(drafts.allSatisfy { !exists($0) } && !exists(tidy.folder) && exists(root))
    }

    @Test func failedAppendRemovesMovieAndLongLedgerPreservesUnknownEntries() throws {
        let root = try scratchFolder()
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

        // A record that is written in pieces, or interrupted, is still complete.
        let recorded = store.newDraftURL()
        calls = 0
        #expect(try store.adopt(recorded, identity: file(recorded)) { descriptor, bytes, count in
            calls += 1
            if calls == 1 {
                errno = EINTR
                return -1
            }
            return Darwin.write(descriptor, bytes, min(7, count))
        } != nil)
        #expect(calls > 2)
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

    /// A draft that can't be recorded, nor safely removed, is reported with its place and is never deleted later.
    @Test(arguments: [true, false])
    func aDraftThatCannotBeRecordedOrRemovedIsReported(replaced: Bool) throws {
        let root = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UnifyDraftStore(root: root)
        let output = store.newDraftURL()
        let identity = try file(output)
        let moved = store.newDraftURL()
        let replacement = store.newDraftURL()
        let replacementID = try file(replacement, "replacement")
        let unknown = store.folder.appending(path: "keep.txt")
        let unknownID = try file(unknown, "unknown")
        var removals: [String] = []
        let recovery = try #require(throws: UnifyDraftStore.AdoptionRecovery.self) {
            try store.adopt(output, identity: identity, removeFile: { _, name in
                removals.append(name)
                errno = EACCES
                return -1
            }) { _, _, _ in
                // Another file takes the draft's name before the record fails.
                if replaced, Darwin.rename(output.path, moved.path) != 0 || Darwin.rename(replacement.path, output.path) != 0 {
                    Issue.record("Could not substitute the replacement fixture")
                }
                errno = ENOSPC
                return -1
            }
        }
        #expect(removals == (replaced ? [] : [output.lastPathComponent]))
        #expect(recovery.url == output)
        let message = UnifyDraftStore.userMessage(for: recovery, root: root)
        #expect(message.contains(output.path))
        #expect(message.contains(String(cString: strerror(ENOSPC))))
        if !replaced { #expect(message.contains(String(cString: strerror(EACCES)))) }
        store.close()
        for _ in 0..<2 { #expect(UnifyDraftStore.removeAbandoned(in: root) == 0) }
        if replaced {
            try expectSurvivor(moved, in: store.folder, identity: identity, bytes: "movie")
        } else {
            try expectSurvivor(replacement, in: store.folder, identity: replacementID, bytes: "replacement")
        }
        try expectSurvivor(output, in: store.folder, identity: replaced ? replacementID : identity,
                           bytes: replaced ? "replacement" : "movie")
        try expectSurvivor(unknown, in: store.folder, identity: unknownID, bytes: "unknown")
    }

    /// `closed` is an instance that quit normally but had to leave files behind; otherwise it crashed.
    @Test(arguments: [false, true])
    func unifyDraftCleanupRemovesOnlyRecordedDraftsOfExitedInstances(closed: Bool) throws {
        let root = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: root) }

        // Two instances that are still running, one of them without an owner file.
        let running = try UnifyDraftStore(root: root)
        defer { running.close() }
        let inUse = running.newDraftURL()
        #expect(try running.adopt(inUse, identity: try file(inUse)) != nil)
        let unowned = root.appending(path: "\(getpid())-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: unowned, withIntermediateDirectories: false)
        let unownedDraft = unowned.appending(path: draftName())
        try file(unownedDraft)

        let exited = try UnifyDraftStore(root: root)
        let recorded = exited.newDraftURL()
        #expect(try exited.adopt(recorded, identity: try file(recorded)) != nil)
        let unconfirmed = exited.newDraftURL()
        let unconfirmedIdentity = try file(unconfirmed, "unconfirmed")
        let marker = exited.folder.appending(path: "marker.txt")
        let markerIdentity = try file(marker, "marker")
        let replaced = exited.newDraftURL()
        #expect(try exited.adopt(replaced, identity: try file(replaced)) != nil)
        try FileManager.default.removeItem(at: replaced)
        let replacementIdentity = try file(replaced, "replacement")
        if closed { exited.close() } else { exited.releaseWithoutCleanup() }
        let folder = try moveToExitedInstance(exited.folder, in: root)

        let clean = try UnifyDraftStore(root: root)
        let only = clean.newDraftURL()
        #expect(try clean.adopt(only, identity: try file(only)) != nil)
        clean.releaseWithoutCleanup()

        #expect(UnifyDraftStore.removeAbandoned(in: root) == (closed ? 1 : 2))
        #expect(!exists(folder.appending(path: recorded.lastPathComponent)) && !exists(clean.folder))
        #expect(UnifyDraftStore.removeAbandoned(in: root) == 0)
        #expect(exists(folder.appending(path: UnifyDraftStore.ownerName)))
        try expectSurvivor(unconfirmed, in: folder, identity: unconfirmedIdentity, bytes: "unconfirmed")
        try expectSurvivor(replaced, in: folder, identity: replacementIdentity, bytes: "replacement")
        try expectSurvivor(marker, in: folder, identity: markerIdentity, bytes: "marker")
        #expect(exists(inUse) && exists(running.folder.appending(path: UnifyDraftStore.ownerName)))
        #expect(exists(unownedDraft))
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

    @Test func unifyDraftStoreRefusesALinkedRoot() throws {
        let target = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: target) }
        let link = FileManager.default.temporaryDirectory.appending(path: "LuttyDraftLink-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        defer { try? FileManager.default.removeItem(at: link) }
        let stale = target.appending(path: draftName())
        try file(stale)
        #expect(throws: LuttyError.self) { try UnifyDraftStore(root: link) }
        #expect(UnifyDraftStore.removeAbandoned(in: link) == 0)
        #expect(exists(stale))
        #expect(try FileManager.default.contentsOfDirectory(atPath: target.path) == [stale.lastPathComponent])
    }
}

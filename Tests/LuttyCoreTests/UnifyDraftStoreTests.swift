import Darwin
import Foundation
import Testing
@testable import LuttyCore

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
        let draft = try #require(store.adopt(kept, identity: try file(kept)))
        // A wrong identity, or a path outside this folder, is never adopted.
        let other = store.newDraftURL()
        try file(other)
        let unrelated = try #require(UnifyFileIdentity.regularFile(at: kept))
        #expect(store.adopt(other, identity: unrelated) == nil)
        let outside = root.appending(path: draftName())
        #expect(store.adopt(outside, identity: try file(outside)) == nil)

        // A file that took the draft's name is not the draft and survives disposal.
        let replaced = store.newDraftURL()
        let confirmed = try #require(store.adopt(replaced, identity: try file(replaced)))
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

    @Test func unifyDraftStoreCloseRemovesItsDraftsAndEmptyFolder() throws {
        let root = try draftRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try UnifyDraftStore(root: root)
        var adopted: [URL] = []
        for _ in 0..<2 {
            let url = store.newDraftURL()
            #expect(store.adopt(url, identity: try file(url)) != nil)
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
        #expect(running.adopt(url, identity: try file(url)) != nil)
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
        #expect(crashed.adopt(recorded, identity: try file(recorded)) != nil)
        let unconfirmed = crashed.newDraftURL()
        let unconfirmedIdentity = try file(unconfirmed, "unconfirmed")
        let marker = crashed.folder.appending(path: "marker.txt")
        let markerIdentity = try file(marker, "marker")
        let replaced = crashed.newDraftURL()
        #expect(crashed.adopt(replaced, identity: try file(replaced)) != nil)
        crashed.releaseWithoutCleanup()
        try FileManager.default.removeItem(at: replaced)
        let replacementIdentity = try file(replaced, "replacement")
        let folder = try moveToExitedInstance(crashed.folder, in: root)

        let clean = try UnifyDraftStore(root: root)
        let only = clean.newDraftURL()
        #expect(clean.adopt(only, identity: try file(only)) != nil)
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
        #expect(store.adopt(recorded, identity: try file(recorded)) != nil)
        let unconfirmed = store.newDraftURL()
        let unconfirmedIdentity = try file(unconfirmed, "unconfirmed")
        let replaced = store.newDraftURL()
        #expect(store.adopt(replaced, identity: try file(replaced)) != nil)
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
            == .failed("Could not save Reel.mp4: \(String(cString: strerror(ENOSPC)))."))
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

import Foundation
import LuttyFoundation
import LuttyProject
import LuttyTestSupport
import LuttyUnify
import os
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ProjectSidecarWriterTests {
    private static func sidecars(named name: String) -> ProjectSidecars {
        ProjectSidecars(manifest: ProjectManifest(name: name, kind: .mediaEdit),
                        exportConfiguration: .defaultConfiguration(for: .mediaEdit))
    }

    private static func createPackage(at url: URL, named name: String) async throws {
        let opened = try await ProjectPackageStore.create(
            at: url, manifest: ProjectManifest(name: name, kind: .mediaEdit),
            exportConfiguration: .defaultConfiguration(for: .mediaEdit), overwrite: false)
        await opened.libraryStore.checkpointAndClose()
    }

    private static func savedName(in url: URL) throws -> String {
        let data = try Data(contentsOf: url.appending(path: ProjectPackageLayout.manifestFileName))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(object["name"] as? String)
    }

    @Test func aQueuedSaveCannotBringBackADeletedProject() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-sidecar-close") { root in
            let package = root.appending(path: "Unsaved.luttyproj", directoryHint: .isDirectory)
            try await Self.createPackage(at: package, named: "Before")
            let queue = DispatchQueue(label: "test.sidecars")
            let writer = ProjectSidecarWriter(queue: queue)

            queue.suspend()
            writer.enqueue(Self.sidecars(named: "Queued"), to: package) { _ in }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { queue.resume() }
            writer.close(package)
            #expect(try Self.savedName(in: package) == "Before")

            try FileManager.default.removeItem(at: package)
            writer.enqueue(Self.sidecars(named: "Late"), to: package) { _ in }
            writer.waitForPendingWrites()
            #expect(throws: ProjectError.self) { try writer.write(Self.sidecars(named: "Late"), to: package) }
            #expect(!FileManager.default.fileExists(atPath: package.path))

            // Even a folder that is back at the same path stays untouched until the project is opened again.
            try await Self.createPackage(at: package, named: "New")
            writer.enqueue(Self.sidecars(named: "Late"), to: package) { _ in }
            writer.waitForPendingWrites()
            #expect(try Self.savedName(in: package) == "New")
            writer.open(package)
            writer.enqueue(Self.sidecars(named: "Edited"), to: package) { _ in }
            writer.waitForPendingWrites()
            #expect(try Self.savedName(in: package) == "Edited")
        }
    }

    @Test func theNewestSaveWinsAndKeepsOlderSidecars() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-sidecar-order") { root in
            let package = root.appending(path: "Order.luttyproj", directoryHint: .isDirectory)
            try await Self.createPackage(at: package, named: "Before")
            let queue = DispatchQueue(label: "test.sidecars")
            let writer = ProjectSidecarWriter(queue: queue)
            let batchFile = package.appending(path: ProjectPackageLayout.batchStateFileName)
            #expect(!FileManager.default.fileExists(atPath: batchFile.path))

            queue.suspend()
            var first = Self.sidecars(named: "First")
            first.batch = ProjectBatchState(autoFocusDepth: true)
            writer.enqueue(first, to: package) { _ in }
            writer.enqueue(Self.sidecars(named: "Second"), to: package) { _ in }
            queue.resume()
            writer.waitForPendingWrites()
            #expect(try Self.savedName(in: package) == "Second")
            #expect(FileManager.default.fileExists(atPath: batchFile.path))

            writer.enqueue(Self.sidecars(named: "Third"), to: package) { _ in }
            try writer.write(Self.sidecars(named: "Fourth"), to: package)
            writer.waitForPendingWrites()
            #expect(try Self.savedName(in: package) == "Fourth")

            writer.enqueue(Self.sidecars(named: "Fifth"), to: package) { _ in }
            try writer.writeManifest(ProjectManifest(name: "Sixth", kind: .mediaEdit), to: package)
            #expect(try Self.savedName(in: package) == "Sixth")
        }
    }

    @Test func eachSaveReportsHowItEnded() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-sidecar-report") { root in
            let package = root.appending(path: "Report.luttyproj", directoryHint: .isDirectory)
            try await Self.createPackage(at: package, named: "Before")
            let writer = ProjectSidecarWriter(queue: DispatchQueue(label: "test.sidecars"))
            let endings = OSAllocatedUnfairLock(initialState: [String]())
            func save() {
                writer.enqueue(Self.sidecars(named: "Saved"), to: package) {
                    endings.withLock { $0.append("saved") }
                } onFailure: { _ in
                    endings.withLock { $0.append("failed") }
                }
                writer.waitForPendingWrites()
            }
            let manifest = package.appending(path: ProjectPackageLayout.manifestFileName)
            try FileManager.default.removeItem(at: manifest)
            try FileManager.default.createDirectory(at: manifest.appending(path: "blocks the save"),
                                                    withIntermediateDirectories: true)
            save()
            #expect(endings.withLock { $0 } == ["failed"])
            try FileManager.default.removeItem(at: manifest)
            save()
            #expect(endings.withLock { $0 } == ["failed", "saved"])
        }
    }

    // MARK: - Saving, copying and changing the open project

    private static func edit(_ look: String, for url: URL) -> LibraryMutationBatch {
        var batch = LibraryMutationBatch()
        batch.setEdit(LibrarySnapshot.Edit(look: look, strength: 0.5), forFilePath: url.path)
        return batch
    }

    private static func reel(_ url: URL, named name: String) -> ProjectSidecars {
        var sidecars = sidecars(named: name)
        sidecars.unify = ProjectUnifyState(commit: UnifyCommit(files: [url], options: UnifyOptions()))
        return sidecars
    }

    /// Everything the reel in `package` uses, by file name.
    private static func reelFiles(in package: OpenedProjectPackage) -> [String] {
        (package.unifyState?.commit.files ?? []).map(\.lastPathComponent)
    }

    @Test func aReadOnlyProjectTakesNoSaves() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-sidecar-read-only") { root in
            let package = root.appending(path: "Shared.luttyproj", directoryHint: .isDirectory)
            try await Self.createPackage(at: package, named: "Theirs")
            let writer = ProjectSidecarWriter(queue: DispatchQueue(label: "test.sidecars"))
            let readOnly = try await ProjectPackageStore.open(at: package, readOnly: true)
            writer.open(readOnly)
            writer.enqueue(Self.sidecars(named: "Mine"), to: package) { _ in }
            writer.waitForPendingWrites()
            #expect(throws: ProjectError.self) { try writer.write(Self.sidecars(named: "Mine"), to: package) }
            #expect(throws: ProjectError.self) { try writer.writeManifest(readOnly.manifest, to: package) }
            #expect(try Self.savedName(in: package) == "Theirs")
            await readOnly.libraryStore.close()

            // Opened for editing later, it takes them again.
            let editable = try await ProjectPackageStore.open(at: package)
            writer.open(editable)
            try writer.write(Self.sidecars(named: "Mine"), to: package)
            #expect(try Self.savedName(in: package) == "Mine")
            await editable.libraryStore.close()
        }
    }

    /// Changing the type writes the old type's work with the new type. An autosave still queued is older than that, and
    /// the next one holds only the new type's file.
    @Test func changingTheTypeKeepsEditsNotSavedYet() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-sidecar-kind") { root in
            let old = root.appending(path: "old.mov"), new = root.appending(path: "new.mov")
            let package = root.appending(path: "Kind.luttyproj", directoryHint: .isDirectory)
            try await Self.createPackage(at: package, named: "Reel")
            let queue = DispatchQueue(label: "test.sidecars")
            let writer = ProjectSidecarWriter(queue: queue)
            queue.suspend()
            var queued = Self.reel(old, named: "Reel")
            queued.manifest.kind = .reel
            writer.enqueue(queued, to: package) { _ in }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { queue.resume() }

            var changed = Self.reel(new, named: "Reel")
            changed.manifest.kind = .mediaEdit
            try writer.write(changed, to: package)
            var next = Self.sidecars(named: "Reel")
            next.batch = ProjectBatchState(autoFocusDepth: true)
            writer.enqueue(next, to: package) { _ in }
            writer.waitForPendingWrites()

            let reopened = try await ProjectPackageStore.open(at: package)
            #expect(reopened.manifest.kind == .mediaEdit)
            #expect(Self.reelFiles(in: reopened) == ["new.mov"])
            #expect(reopened.batchState?.autoFocusDepth == true)
            await reopened.libraryStore.close()
        }
    }

    @Test func saveAsCopiesWhatWasQueuedAndTheOriginalStaysGone() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-sidecar-saveas") { root in
            let clip = root.appending(path: "clip.mov")
            let package = root.appending(path: "Unsaved.luttyproj", directoryHint: .isDirectory)
            try await Self.createPackage(at: package, named: "Before")
            let queue = DispatchQueue(label: "test.sidecars")
            let writer = ProjectSidecarWriter(queue: queue)
            queue.suspend()
            writer.enqueue(Self.reel(clip, named: "Queued"), to: package) { _ in }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { queue.resume() }
            writer.waitForPendingWrites()

            let copyURL = root.appending(path: "Saved.luttyproj", directoryHint: .isDirectory)
            let copy = try await ProjectPackageStore.saveAs(from: package, sourceLibraryStore: nil, to: copyURL)
            #expect(copy.manifest.name == "Queued")
            #expect(Self.reelFiles(in: copy) == ["clip.mov"])

            // The original takes saves until the copy is complete, and none after that.
            try writer.write(Self.sidecars(named: "Still open"), to: package)
            writer.close(package)
            try FileManager.default.removeItem(at: package)
            writer.open(copy)
            writer.enqueue(Self.sidecars(named: "Late"), to: package) { _ in }
            writer.enqueue(Self.sidecars(named: "Edited"), to: copyURL) { _ in }
            writer.waitForPendingWrites()
            #expect(!FileManager.default.fileExists(atPath: package.path))
            #expect(try Self.savedName(in: copyURL) == "Edited")
            await copy.libraryStore.close()
        }
    }

    @Test func aQueuedSaveDoesNotUndoCopyingMediaIn() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-sidecar-copy-in") { root in
            let clip = root.appending(path: "clip.mov")
            try Data("media".utf8).write(to: clip)
            let package = root.appending(path: "Project.luttyproj", directoryHint: .isDirectory)
            let opened = try await ProjectPackageStore.create(at: package, manifest: ProjectManifest(
                name: "Project", kind: .mediaEdit,
                mediaItems: [ProjectPathResolver.makeMediaRef(for: clip, packageURL: package, createBookmark: false)]))
            let queue = DispatchQueue(label: "test.sidecars")
            let writer = ProjectSidecarWriter(queue: queue)
            queue.suspend()
            writer.enqueue(opened.sidecars, to: package) { _ in }
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { queue.resume() }
            writer.waitForPendingWrites()
            _ = try await ProjectPackageStore.consolidateMedia(in: package, libraryStore: opened.libraryStore)
            writer.waitForPendingWrites()
            await opened.libraryStore.checkpointAndClose()

            let reopened = try await ProjectPackageStore.open(at: package)
            #expect(reopened.manifest.mediaItems.map(\.packageRelativePath) == ["media/clip.mov"])
            await reopened.libraryStore.close()
        }
    }

    /// Save As stops when the edits can't be written first. They are still there for the next try, which copies them.
    @Test func editsAFailedSaveAsCouldNotWriteReachTheNextCopy() async throws {
        struct DiskFull: Error {}
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-sidecar-failed-write") { root in
            let clip = root.appending(path: "clip.mov")
            let package = root.appending(path: "Source.luttyproj", directoryHint: .isDirectory)
            let source = try await ProjectPackageStore.create(
                at: package, manifest: ProjectManifest(name: "Source", kind: .mediaEdit))
            let store = source.libraryStore
            let edits = await MainActor.run {
                let queue = LibraryWriteQueue()
                queue.beginJournal()
                queue.pending = Self.edit("film", for: clip)
                return queue
            }
            await #expect(throws: DiskFull.self) { try await edits.write { _ in throw DiskFull() } }
            await edits.endJournal()
            let isIdle = await edits.isIdle
            #expect(!isIdle)

            await edits.beginJournal()
            try await edits.write { try await store.saveMutations($0) }
            let copy = try await ProjectPackageStore.saveAs(
                from: package, sourceLibraryStore: store, to: root.appending(path: "Copy.luttyproj"))
            let key = LibraryPathKey.normalizedFilePath(clip.path)
            let look = try await copy.libraryStore.loadFiles([key]).edits[key]?.look
            #expect(look == "film")
            await copy.libraryStore.close()
            await store.close()
        }
    }
}

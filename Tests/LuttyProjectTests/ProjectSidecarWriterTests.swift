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

    /// Suspends `queue` for as long as something keeps the returned closure.
    private static func holding(_ queue: DispatchQueue) -> @Sendable (any Error) -> Void {
        let hold = QueueHold(queue)
        return { _ in _ = hold }
    }

    @Test func aQueuedSaveCannotBringBackADeletedProject() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-sidecar-close") { root in
            let package = root.appending(path: "Unsaved.luttyproj", directoryHint: .isDirectory)
            try await Self.createPackage(at: package, named: "Before")
            let queue = DispatchQueue(label: "test.sidecars")
            let writer = ProjectSidecarWriter(queue: queue)

            // The queue runs again when the writer lets go of the waiting save, so closing always finds it waiting.
            writer.enqueue(Self.sidecars(named: "Queued"), to: package, onFailure: Self.holding(queue))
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

    /// Whatever has the old file open, or looks after a power cut, finds it whole: a save is written beside it and then
    /// takes its place.
    @Test func eachSaveReplacesTheFileInOneStepAndReportsHowItEnded() async throws {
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
            let old = root.appending(path: "old project.json")
            try FileManager.default.linkItem(at: manifest, to: old)
            save()
            #expect(endings.withLock { $0 } == ["saved"])
            #expect(try Self.savedName(in: package) == "Saved")
            #expect(try String(contentsOf: old, encoding: .utf8).contains("\"Before\""))

            let files = try FileManager.default.contentsOfDirectory(atPath: package.path).sorted()
            try FileManager.default.removeItem(at: manifest)
            try FileManager.default.createDirectory(at: manifest.appending(path: "blocks the save"),
                                                    withIntermediateDirectories: true)
            save()
            #expect(endings.withLock { $0 } == ["saved", "failed"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: package.path).sorted() == files)
            try FileManager.default.removeItem(at: manifest)
            save()
            #expect(endings.withLock { $0 } == ["saved", "failed", "saved"])
        }
    }

    // MARK: - Saving, copying and changing the open project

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
            let writer = ProjectSidecarWriter(queue: DispatchQueue(label: "test.sidecars"))
            var queued = Self.reel(old, named: "Reel")
            queued.manifest.kind = .reel
            writer.enqueue(queued, to: package) { _ in }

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
            let writer = ProjectSidecarWriter(queue: DispatchQueue(label: "test.sidecars"))
            let isWritten = OSAllocatedUnfairLock(initialState: false)
            writer.enqueue(Self.reel(clip, named: "Queued"), to: package) {
                isWritten.withLock { $0 = true }
            } onFailure: { _ in }
            writer.waitForPendingWrites()
            #expect(isWritten.withLock { $0 })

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
            let writer = ProjectSidecarWriter(queue: DispatchQueue(label: "test.sidecars"))
            writer.enqueue(opened.sidecars, to: package) { _ in }
            writer.waitForPendingWrites()
            _ = try await ProjectPackageStore.consolidateMedia(in: package, libraryStore: opened.libraryStore)
            writer.waitForPendingWrites()
            await opened.libraryStore.checkpointAndClose()

            let reopened = try await ProjectPackageStore.open(at: package)
            #expect(reopened.manifest.mediaItems.map(\.packageRelativePath) == ["media/clip.mov"])
            await reopened.libraryStore.close()
        }
    }
}

private final class QueueHold: Sendable {
    private let queue: DispatchQueue
    private let isHeld = OSAllocatedUnfairLock(initialState: true)

    init(_ queue: DispatchQueue) {
        self.queue = queue
        queue.suspend()
        // If nothing lets go, the test should fail rather than wait for ever.
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [weak self] in self?.release() }
    }

    deinit { release() }

    private func release() {
        let wasHeld = isHeld.withLock { held in
            defer { held = false }
            return held
        }
        if wasHeld { queue.resume() }
    }
}

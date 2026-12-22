import Foundation
import LuttyProject
import LuttyTestSupport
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
}

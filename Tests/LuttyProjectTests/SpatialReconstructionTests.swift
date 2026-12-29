#if os(macOS)
import Foundation
@testable import LuttyProject
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SpatialReconstructionTests {
    @Test func stagesOnlySelectedPhotographsAsIndependentCopies() throws {
        try TempDirectory.withTemporaryDirectory { root in
            let photos = root.appending(path: "Photos")
            try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: false)
            let selected = root.appending(path: "private-name.png")
            let excluded = root.appending(path: "excluded.png")
            try ImageTestFixture.writeSolidPNG(to: selected)
            try ImageTestFixture.writeSolidPNG(to: excluded, rgba: (0, 0, 0, 255))
            let original = try Data(contentsOf: selected)
            var omitted = SpatialView(url: excluded)
            omitted.included = false
            let session = SpatialSession(name: "Test", views: [omitted, SpatialView(url: selected)])
            try SpatialReconstruction.stage(session.inputs, in: photos) { _, _ in }
            try Data().write(to: selected)
            let names = try FileManager.default.contentsOfDirectory(atPath: photos.path)
            #expect(names == ["000001.png"])
            #expect(try Data(contentsOf: photos.appending(path: "000001.png")) == original)
        }
    }

    @Test func rejectsLinksNonPhotosAndRemoteURLs() throws {
        try TempDirectory.withTemporaryDirectory { root in
            let image = root.appending(path: "original.png")
            let link = root.appending(path: "link.png")
            let fake = root.appending(path: "fake.jpg")
            try ImageTestFixture.writeSolidPNG(to: image)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: image)
            try Data("private text".utf8).write(to: fake)
            let remote = try #require(URL(string: "https://example.invalid/photo.png"))
            for input in [link, fake, remote, root] {
                #expect(throws: ProjectError.self) {
                    try SpatialReconstruction.stage([input], in: root) { _, _ in }
                }
            }
        }
    }

    @Test func publicationCannotReplaceWorkCreatedDuringReconstruction() throws {
        try TempDirectory.withTemporaryDirectory { root in
            let staged = root.appending(path: "staged.usdz")
            let output = root.appending(path: "output.usdz")
            let existing = Data("existing work".utf8)
            try existing.write(to: output)
            try Data("new work".utf8).write(to: staged)
            #expect(throws: ProjectError.self) {
                try SpatialReconstruction.publish(staged, to: output)
            }
            #expect(try Data(contentsOf: output) == existing)
        }
    }

    @Test func cancellationPrecedesHardwareAndInputChecks() async throws {
        try await TempDirectory.withTemporaryDirectory { (root: URL) async throws -> Void in
            let output = root.appending(path: "cancelled.usdz")
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                try await SpatialReconstruction.build(SpatialSession(name: "Test", views: []), to: output) { _, _ in }
            }
            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
    }
}
#endif

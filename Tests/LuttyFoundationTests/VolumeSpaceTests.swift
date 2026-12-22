import Foundation
import LuttyFoundationTestSupport
import Testing
@testable import LuttyFoundation

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct VolumeSpaceTests {
    @Test func unmountedVolumesPathReturnsNilInsteadOfBootDiskSpace() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lutty-volume-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let drive = "/Volumes/LuttyUnmounted-\(UUID().uuidString)", link = folder.appendingPathComponent("drive-link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: drive + "/Takes")

        for path in [drive, drive + "/Recordings/Take1", drive + "/Recordings/Take1/..", "/System" + drive + "/Sub", link.path] {
            let url = URL(fileURLWithPath: path)
            #expect(VolumeSpace.isUnmountedVolumePath(url), "\(path)")
            #expect(VolumeSpace.availableBytes(for: url) == nil, "\(path)")
        }
        // A folder that is still to be made on a disk that is there.
        #expect(!VolumeSpace.isUnmountedVolumePath(folder.appendingPathComponent("New")))
        #expect(try #require(VolumeSpace.availableBytes(for: folder.appendingPathComponent("New"))) > 0)

        // The search for an existing folder stops at the drive, and never goes on to the disk that holds the mount folder.
        func ancestor(_ path: String) -> String? {
            let existing: Set<String> = ["/", "/mnt", "/mnt/DriveA"]
            return VolumeSpace.nearestExistingAncestor(for: URL(fileURLWithPath: path, isDirectory: true), mountParents: ["/mnt"],
                                                       fileExists: { existing.contains($0) }, symlinkDestination: { _ in nil })?.path
        }
        #expect(ancestor("/mnt/DriveA/Takes/Take1") == "/mnt/DriveA")
        #expect(ancestor("/mnt/DriveB/Takes/Take1") == nil)
    }
}

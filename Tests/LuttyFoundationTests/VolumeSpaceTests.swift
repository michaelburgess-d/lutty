import Foundation
import Testing
@testable import LuttyFoundation

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct VolumeSpaceTests {
    @Test func availableBytesSucceedsForExistingDirectoryAndMissingChild() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-volume-space-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let rootBytes = try #require(VolumeSpace.availableBytes(for: tempRoot))
        #expect(rootBytes > 0)

        let nestedMissing = tempRoot
            .appendingPathComponent("FutureTake", isDirectory: true)
            .appendingPathComponent("Nested", isDirectory: true)
        let nestedBytes = try #require(VolumeSpace.availableBytes(for: nestedMissing))
        #expect(nestedBytes > 0)
    }

    @Test func unmountedVolumesPathReturnsNilInsteadOfBootDiskSpace() {
        let missingDrive = "LuttyUnmountedDrive-\(UUID().uuidString)"
        let volumeRoot = URL(fileURLWithPath: "/Volumes/\(missingDrive)", isDirectory: true)
        let nested = volumeRoot.appendingPathComponent("Recordings/Take1", isDirectory: true)
        let dotDot = nested.appendingPathComponent("..", isDirectory: true)

        #expect(VolumeSpace.isUnmountedVolumePath(volumeRoot))
        #expect(VolumeSpace.isUnmountedVolumePath(nested))
        #expect(VolumeSpace.isUnmountedVolumePath(dotDot))

        #expect(VolumeSpace.availableBytes(for: volumeRoot) == nil)
        #expect(VolumeSpace.availableBytes(for: nested) == nil)
        #expect(VolumeSpace.availableBytes(for: dotDot) == nil)
    }

    @Test func unmountedSystemVolumesPathReturnsNil() {
        let missing = URL(fileURLWithPath: "/System/Volumes/LuttyMissing-\(UUID().uuidString)/Sub", isDirectory: true)
        #expect(VolumeSpace.isUnmountedVolumePath(missing))
        #expect(VolumeSpace.availableBytes(for: missing) == nil)
    }

    @Test func danglingSymlinkToUnmountedVolumeReturnsNil() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-volume-symlink-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let link = tempRoot.appendingPathComponent("drive-link")
        let missingTarget = "/Volumes/LuttyMissingSymlinkTarget-\(UUID().uuidString)/Takes"
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: missingTarget)

        #expect(VolumeSpace.isUnmountedVolumePath(link))
        #expect(VolumeSpace.availableBytes(for: link) == nil)
    }

    @Test func walkUpStopsAtCustomMountParentBoundary() {
        let existing: Set<String> = ["/", "/mnt", "/mnt/DriveA"]
        let fileExists: (String) -> Bool = { existing.contains($0) }

        // Mounted drive child walks up to `/mnt/DriveA`.
        let mountedChild = URL(fileURLWithPath: "/mnt/DriveA/Takes/Take1", isDirectory: true)
        let resolvedMounted = VolumeSpace.nearestExistingAncestor(
            for: mountedChild,
            mountParents: ["/mnt"],
            fileExists: fileExists,
            symlinkDestination: { _ in nil }
        )
        #expect(resolvedMounted?.path == "/mnt/DriveA")

        // Unmounted drive stops before crossing `/mnt` to `/`.
        let unmountedChild = URL(fileURLWithPath: "/mnt/DriveB/Takes/Take1", isDirectory: true)
        let resolvedUnmounted = VolumeSpace.nearestExistingAncestor(
            for: unmountedChild,
            mountParents: ["/mnt"],
            fileExists: fileExists,
            symlinkDestination: { _ in nil }
        )
        #expect(resolvedUnmounted == nil)
    }
}

import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct QuickExportValidationTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-quick-export-validation-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func existingWritableDirectorySucceedsInBothModes() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let strict = try QuickExportValidation.validateDestination(root, allowCreatableParent: false)
        #expect(strict.exists == true)
        #expect(strict.willCreate == false)

        let dryRun = try QuickExportValidation.validateDestination(root, allowCreatableParent: true)
        #expect(dryRun.exists == true)
        #expect(dryRun.willCreate == false)
    }

    @Test func regularFileIsRejectedInBothModes() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let file = root.appending(path: "not-a-folder.txt")
        try Data("hello".utf8).write(to: file)

        #expect(throws: QuickExportDestinationError.notDirectory(name: "not-a-folder.txt")) {
            try QuickExportValidation.validateDestination(file, allowCreatableParent: false)
        }
        #expect(throws: QuickExportDestinationError.notDirectory(name: "not-a-folder.txt")) {
            try QuickExportValidation.validateDestination(file, allowCreatableParent: true)
        }
    }

    @Test func symlinksResolveTargetTypeAndRejectBrokenSymlink() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let targetDir = root.appending(path: "real-dir", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        let dirLink = root.appending(path: "dir-link")
        try FileManager.default.createSymbolicLink(at: dirLink, withDestinationURL: targetDir)

        let dirCheck = try QuickExportValidation.validateDestination(dirLink, allowCreatableParent: false)
        #expect(dirCheck.exists == true)
        #expect(dirCheck.willCreate == false)

        let targetFile = root.appending(path: "real-file")
        try Data("x".utf8).write(to: targetFile)
        let fileLink = root.appending(path: "file-link")
        try FileManager.default.createSymbolicLink(at: fileLink, withDestinationURL: targetFile)

        #expect(throws: QuickExportDestinationError.notDirectory(name: "file-link")) {
            try QuickExportValidation.validateDestination(fileLink, allowCreatableParent: true)
        }

        let brokenLink = root.appending(path: "broken-link")
        try FileManager.default.createSymbolicLink(at: brokenLink, withDestinationURL: root.appending(path: "gone"))

        #expect(throws: QuickExportDestinationError.notDirectory(name: "broken-link")) {
            try QuickExportValidation.validateDestination(brokenLink, allowCreatableParent: true)
        }
    }

    @Test func unwritableExistingDirectoryFailsInBothModes() throws {
        let root = try makeTempDir()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }

        let locked = root.appending(path: "locked-out", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        }

        // Skip if running as root where chmod 0555 remains writable.
        guard !FileManager.default.isWritableFile(atPath: locked.path) else { return }

        #expect(throws: QuickExportDestinationError.notWritable(name: "locked-out")) {
            try QuickExportValidation.validateDestination(locked, allowCreatableParent: false)
        }
        #expect(throws: QuickExportDestinationError.notWritable(name: "locked-out")) {
            try QuickExportValidation.validateDestination(locked, allowCreatableParent: true)
        }
    }

    @Test func missingDirectoryRequiresCreatableParentForDryRun() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let missing = root.appending(path: "nested/child/exports", directoryHint: .isDirectory)

        #expect(throws: QuickExportDestinationError.missing(name: "exports")) {
            try QuickExportValidation.validateDestination(missing, allowCreatableParent: false)
        }

        let check = try QuickExportValidation.validateDestination(missing, allowCreatableParent: true)
        #expect(check.exists == false)
        #expect(check.willCreate == true)
        #expect(!FileManager.default.fileExists(atPath: missing.path))
    }

    @Test func missingDirectoryUnderRegularFileOrUnwritableParentFails() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let blockingFile = root.appending(path: "blocker")
        try Data("x".utf8).write(to: blockingFile)
        let underFile = blockingFile.appending(path: "exports", directoryHint: .isDirectory)

        #expect(throws: QuickExportDestinationError.invalidParent(name: "blocker")) {
            try QuickExportValidation.validateDestination(underFile, allowCreatableParent: true)
        }

        let lockedParent = root.appending(path: "locked-parent", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: lockedParent, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedParent.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedParent.path)
        }

        guard !FileManager.default.isWritableFile(atPath: lockedParent.path) else { return }

        let underLocked = lockedParent.appending(path: "child/exports", directoryHint: .isDirectory)
        #expect(throws: QuickExportDestinationError.parentNotWritable(name: "locked-parent")) {
            try QuickExportValidation.validateDestination(underLocked, allowCreatableParent: true)
        }
    }

    @Test func unmountedVolumeAndNonFileURLAreRejected() throws {
        let missingVolume = URL(fileURLWithPath: "/Volumes/LuttyMissingVol_\(UUID().uuidString)/exports", isDirectory: true)
        #expect(throws: QuickExportDestinationError.unmountedVolume(volumeName: missingVolume.pathComponents[2])) {
            try QuickExportValidation.validateDestination(missingVolume, allowCreatableParent: true)
        }

        let remoteURL = try #require(URL(string: "https://example.com/exports"))
        #expect(throws: QuickExportDestinationError.notFileURL) {
            try QuickExportValidation.validateDestination(remoteURL, allowCreatableParent: true)
        }
    }

    @Test func configurationValidationChecksAspectAndNilDestination() throws {
        let besideSource = QuickExportConfiguration(
            preset: "custom",
            aspect: "keep",
            location: false,
            settings: ["format": "png", "longEdge": "64"],
            destination: nil
        )
        let check = try QuickExportValidation.validate(besideSource, allowCreatableParent: false)
        #expect(check == nil)

        let badAspect = QuickExportConfiguration(
            preset: "custom",
            aspect: "stretch",
            location: false,
            settings: [:]
        )
        #expect(throws: QuickExportValidationError.invalidAspect("stretch")) {
            try QuickExportValidation.validate(badAspect, allowCreatableParent: true)
        }
    }

    @Test func typedSettingsConvertKnownNumbersAndPreserveHexStrings() throws {
        let rawSettings: [String: String] = [
            "format": "jpg",
            "longEdge": "64",
            "bitrate": "8000000",
            "bitrateKbps": "4000",
            "bitDepth": "16",
            "targetBytes": "5000000000",
            "audioKbps": "160",
            "quality": "0.9",
            "jpegQuality": "0.85",
            "matteWidth": "0.04",
            "fillColor": "000000",
            "jpegBackground": "123456",
            "matteColor": "999999",
            "codec": "hevc-10bit",
        ]

        let typed = QuickExportValidation.typedSettings(from: rawSettings)
        #expect(typed["format"] == .string("jpg"))
        #expect(typed["longEdge"] == .int(64))
        #expect(typed["bitrate"] == .int(8_000_000))
        #expect(typed["bitrateKbps"] == .int(4000))
        #expect(typed["bitDepth"] == .int(16))
        #expect(typed["targetBytes"] == .int(5_000_000_000))
        #expect(typed["audioKbps"] == .int(160))
        #expect(typed["quality"] == .double(0.9))
        #expect(typed["jpegQuality"] == .double(0.85))
        #expect(typed["matteWidth"] == .double(0.04))
        #expect(typed["fillColor"] == .string("000000"))
        #expect(typed["jpegBackground"] == .string("123456"))
        #expect(typed["matteColor"] == .string("999999"))
        #expect(typed["codec"] == .string("hevc-10bit"))

        // Malformed numeric values degrade safely to strings.
        let fallback = QuickExportValidation.typedSettings(from: ["longEdge": "auto", "quality": "high"])
        #expect(fallback["longEdge"] == .string("auto"))
        #expect(fallback["quality"] == .string("high"))

        // JSONSerialization bridge preserves numeric types for CLI responses.
        let bridged = QuickExportValidation.jsonSettings(from: ["format": "png", "longEdge": "64", "fillColor": "000000"])
        let data = try JSONSerialization.data(withJSONObject: bridged)
        let parsed = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((parsed["longEdge"] as? NSNumber)?.int64Value == 64)
        #expect((parsed["fillColor"] as? String) == "000000")
        #expect((parsed["format"] as? String) == "png")
    }

    @Test func dryRunOutputEncodesTypedSettingsAndRoundTrips() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let targetDir = root.appending(path: "dry-run-dir", directoryHint: .isDirectory)
        let config = QuickExportConfiguration(
            preset: "custom",
            aspect: "keep",
            location: true,
            settings: ["format": "png", "longEdge": "64", "fillColor": "000000"],
            destination: targetDir,
            stillSettings: ["format": "png", "longEdge": "64"],
            videoSettings: ["codec": "hevc", "bitrate": "12000000"]
        )
        let check = try QuickExportValidation.validate(config, allowCreatableParent: true)
        let job = QuickExportDryRunOutput.Job(
            file: "/tmp/photo.png",
            output: targetDir.appending(path: "photo__custom.png").path,
            preset: config.preset,
            aspect: config.aspect,
            location: "include",
            settings: QuickExportValidation.typedSettings(from: config.settings(for: URL(fileURLWithPath: "/tmp/photo.png")))
        )
        let dryRun = QuickExportValidation.dryRunOutput(for: config, destinationCheck: check, jobs: [job])

        let encoded = try JSONEncoder().encode(dryRun)
        let decoded = try JSONDecoder().decode(QuickExportDryRunOutput.self, from: encoded)
        #expect(decoded == dryRun)
        #expect(decoded.destinationExists == false)
        #expect(decoded.willCreateDestination == true)
        #expect(decoded.settings["longEdge"] == .int(64))
        #expect(decoded.settings["fillColor"] == .string("000000"))
        #expect(decoded.videoSettings?["bitrate"] == .int(12_000_000))
        #expect(decoded.jobs.first?.settings["longEdge"] == .int(64))
    }
}

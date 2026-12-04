import Darwin
import Foundation
import Testing
@testable import LuttyCore

@Suite(.timeLimit(.minutes(1)))
struct ExportPublicationTests {
    private let bytes = Data("finished export".utf8)
    private let occupant = Data("another file".utf8)

    @Test(.fastTest, arguments: [ENOTSUP, EXDEV, EINVAL])
    func fallbackCopiesExclusively(_ code: Int32) throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "source.mp4")
        let destination = directory.appending(path: "output.mp4")
        try bytes.write(to: source)
        let expected = try #require(UnifyFileIdentity.regularFile(at: source))
        let fileSystem = UnifyFileSystem(rename: { _, _, _ in code })

        let copied = try ExportPublication.publish(source, expected: expected, to: destination, using: fileSystem)
        #expect(copied != expected)
        #expect(ExportPublication.matches(ExportPublication.receipt(for: copied), at: destination))
        #expect(try Data(contentsOf: destination) == bytes)
        #expect(try Data(contentsOf: source) == bytes)

        try occupant.write(to: destination)
        expectPOSIX(EEXIST) {
            _ = try ExportPublication.publish(source, expected: expected, to: destination, using: fileSystem)
        }
        #expect(try Data(contentsOf: destination) == occupant)

        try FileManager.default.removeItem(at: destination)
        let absent = directory.appending(path: "absent.mp4")
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: absent)
        expectPOSIX(EEXIST) {
            _ = try ExportPublication.publish(source, expected: expected, to: destination, using: fileSystem)
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: destination.path) == absent.path)
        #expect(!FileManager.default.fileExists(atPath: absent.path))
    }

    @Test(.fastTest) func copyFailureAndSubstitutionNeverSucceed() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "source.mp4")
        let destination = directory.appending(path: "output.mp4")
        try bytes.write(to: source)
        let expected = try #require(UnifyFileIdentity.regularFile(at: source))
        let full = UnifyFileSystem(rename: { _, _, _ in ENOTSUP }, copy: { _, _, _ in .failure(UnifyErrno(ENOSPC)) })
        do {
            _ = try ExportPublication.publish(source, expected: expected, to: destination, using: full)
            Issue.record("A failed copy was reported as published.")
        } catch {
            #expect(ExportFailure.isDiskFull(error))
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(try Data(contentsOf: source) == bytes)

        let otherBytes = occupant
        let displaced = directory.appending(path: "displaced.mp4")
        let substitute = UnifyFileSystem(rename: { _, _, _ in ENOTSUP }, copy: { source, expected, target in
            let result = UnifyFileSystem.copyExclusively(source, expected: expected, to: target)
            guard case .success = result else { return result }
            do {
                try FileManager.default.moveItem(at: target, to: displaced)
                try otherBytes.write(to: target)
            } catch {
                Issue.record(error)
                return .failure(UnifyErrno(EIO))
            }
            return result
        })
        let error = try #require(throws: UnifyUnconfirmedPublication.self) {
            try ExportPublication.publish(source, expected: expected, to: destination, using: substitute)
        }
        #expect(ExportJobOutcome.interrupted(by: error, cancelRequested: true, destination: destination)
            .remaining == destination)
        #expect(try Data(contentsOf: destination) == occupant)
        #expect(try Data(contentsOf: displaced) == bytes)
    }

    @Test(.fastTest, arguments: [ENOSPC, EDQUOT, EIO])
    func partialCopyWriteFailureRetainsItsClassification(_ code: Int32) throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "source.mp4")
        let destination = directory.appending(path: "output.mp4")
        try bytes.write(to: source)
        let expected = try #require(UnifyFileIdentity.regularFile(at: source))
        let fileSystem = UnifyFileSystem(rename: { _, _, _ in ENOTSUP }, copy: { source, expected, target in
            var started = false
            let io = UnifyFileSystem.CopyIO(write: { fd, buffer, count in
                if !started {
                    started = true
                    return Darwin.write(fd, buffer, min(4, count))
                }
                errno = code
                return -1
            })
            return UnifyFileSystem.copyExclusively(source, expected: expected, to: target, io: io)
        })

        let error = try #require(throws: UnifyPartialPublication.self) {
            try ExportPublication.publish(source, expected: expected, to: destination, using: fileSystem)
        }
        let reason = String(cString: strerror(code))
        let message = "Saving “output.mp4” did not finish (\(reason)). "
            + "A file from this attempt may remain. Check \(destination.path)."
        #expect(error.url == destination)
        #expect(error.localizedDescription == message)
        #expect(ExportFailure.isDiskFull(error) == (code == ENOSPC || code == EDQUOT))
        #expect(UnifyInterruption.classify(error, cancelRequested: true, destination: destination)
            == .needsAttention(message, url: destination))
        #expect(try Data(contentsOf: destination) == bytes.prefix(4))
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test(.fastTest) func partialCopyCancellationRetainsItsClassification() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "source.mp4")
        let destination = directory.appending(path: "output.mp4")
        try bytes.write(to: source)
        let expected = try #require(UnifyFileIdentity.regularFile(at: source))
        let fileSystem = UnifyFileSystem(rename: { _, _, _ in ENOTSUP }, copy: { source, expected, target in
            let io = UnifyFileSystem.CopyIO(write: { fd, buffer, count in
                let written = Darwin.write(fd, buffer, min(4, count))
                withUnsafeCurrentTask { $0?.cancel() }
                return written
            })
            return UnifyFileSystem.copyExclusively(source, expected: expected, to: target, io: io)
        })

        let task = Task {
            try ExportPublication.publish(source, expected: expected, to: destination, using: fileSystem)
        }
        let error = try await #require(throws: UnifyPartialPublication.self) { try await task.value }
        let message = "Saving “output.mp4” did not finish (export cancelled). "
            + "A file from this attempt may remain. Check \(destination.path)."
        #expect(error.url == destination)
        #expect(error.localizedDescription == message)
        #expect(!ExportFailure.isDiskFull(error))
        #expect(UnifyInterruption.classify(error, cancelRequested: true, destination: destination)
            == .needsAttention(message, url: destination))
        #expect(try Data(contentsOf: destination) == bytes.prefix(4))
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test(.fastTest) func stagingRetainsUnverifiedEntries() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appending(path: "published.mp4")
        let staging = try ExportStaging(beside: destination)
        let movie = staging.url.appending(path: "output.mp4")
        let displaced = staging.url.appending(path: "moved.mp4")
        let scratch = staging.url.appending(path: "Remaker-AB1234")
        try bytes.write(to: movie)
        try staging.recordWritten(movie)
        let written = try staging.verifiedFile(movie)
        try bytes.write(to: scratch)
        try staging.recordWritten(scratch)
        try FileManager.default.moveItem(at: movie, to: displaced)
        try occupant.write(to: movie)
        expectPOSIX(ESTALE) { try staging.recordWritten(movie, expected: written.identity) }
        expectPOSIX(ESTALE) { _ = try staging.verifiedFile(movie) }
        expectPOSIX(ESTALE) {
            _ = try ExportPublication.publish(movie, expected: written.identity, to: destination)
        }
        staging.finish()

        #expect(try Data(contentsOf: movie) == occupant)
        #expect(try Data(contentsOf: displaced) == bytes)
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(!ExportPublication.matches(ExportPublication.receipt(for: written.identity), at: movie))
    }

    @Test(.fastTest) func productionRefusesLateOccupantAndCleansStaging() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "source.mp4")
        let destination = directory.appending(path: "output.mp4")
        try await writeTestVideo(to: source, width: 64, height: 36)
        let otherBytes = occupant
        do {
            try await ProductionExport.run(source: source, grade: Grade(), destination: destination, preset: "custom",
                                           aspect: "keep", includeLocation: false, settings: [:]) { progress in
                if case .finalizing = progress {
                    do { try otherBytes.write(to: destination, options: .withoutOverwriting) }
                    catch { Issue.record(error) }
                }
            }
            Issue.record("A late collision was reported as published.")
        } catch {
            let failure = error as NSError
            #expect(failure.domain == NSPOSIXErrorDomain && failure.code == Int(EEXIST))
        }
        #expect(try Data(contentsOf: destination) == occupant)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: directory.path)) == ["source.mp4", "output.mp4"])
    }

    @Test(.fastTest) func productionCancellationBeforePublicationCleansStaging() async throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "source.mp4")
        let destination = directory.appending(path: "output.mp4")
        try await writeTestVideo(to: source)
        let exporting = Task {
            try await ProductionExport.run(source: source, grade: Grade(), destination: destination, preset: "custom",
                                           aspect: "keep", includeLocation: false, settings: [:]) { progress in
                if case .finalizing = progress {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        await #expect(throws: CancellationError.self) { try await exporting.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["source.mp4"])
    }

    @Test(.tags(.media), .mediaTest,
          .enabled(if: ProcessInfo.processInfo.environment["LUTTY_PRODUCTION_EXFAT_PROBE"] != nil))
    func productionPublicationOnExFAT() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["LUTTY_PRODUCTION_EXFAT_PROBE"])
        var volume = statfs()
        try #require(statfs(path, &volume) == 0)
        let fileSystem = withUnsafeBytes(of: volume.f_fstypename) {
            String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        try #require(fileSystem == "exfat")

        let sourceDirectory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: sourceDirectory) }
        let outputDirectory = URL(fileURLWithPath: path, isDirectory: true).appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: outputDirectory) }
        let source = sourceDirectory.appending(path: "source.mp4")
        let destination = outputDirectory.appending(path: "output.mp4")
        try await writeTestVideo(to: source)
        try await ProductionExport.run(source: source, grade: Grade(), destination: destination, preset: "custom",
                                       aspect: "keep", includeLocation: false, settings: [:])
        let decoded = try await GradeEngine().firstVideoFrame(from: destination, input: .display)
        #expect(decoded.extent.size == CGSize(width: 64, height: 36))

        // Check raw names because Foundation hides AppleDouble sidecars.
        let entries = try #require(opendir(outputDirectory.path))
        defer { closedir(entries) }
        let expected: Set<String> = [".", "..", "output.mp4", "._output.mp4"]
        while let entry = readdir(entries) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) {
                String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            #expect(expected.contains(name))
        }
    }

    private func expectPOSIX(_ code: Int32, sourceLocation: SourceLocation = #_sourceLocation,
                             _ operation: () throws -> Void) {
        do {
            try operation()
            Issue.record("Expected POSIX error \(code).", sourceLocation: sourceLocation)
        } catch {
            let failure = error as NSError
            #expect(failure.domain == NSPOSIXErrorDomain && failure.code == Int(code), sourceLocation: sourceLocation)
        }
    }

    private func scratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }
}

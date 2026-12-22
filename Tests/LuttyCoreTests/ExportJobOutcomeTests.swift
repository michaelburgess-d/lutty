import Darwin
import Dispatch
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

/// The ordinary export queue row and the quit prompt both read `ExportJobOutcome.run`, which wraps the
/// production publication call. These checks drive that wrapper with the real exclusive publication and an
/// injected copy, so a retained partial file, a clean cancellation and a known success are each reported
/// as the row and quit prompt will show them.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ExportJobOutcomeTests {
    private let bytes = Data("finished export".utf8)

    private struct Scratch {
        let directory: URL
        let source: URL
        let destination: URL
        let expected: UnifyFileIdentity

        init(_ bytes: Data) throws {
            directory = FileManager.default.temporaryDirectory
                .appending(path: "LuttyExportJobOutcome-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            source = directory.appending(path: "source.mp4")
            destination = directory.appending(path: "output.mp4")
            try bytes.write(to: source)
            expected = try #require(UnifyFileIdentity.regularFile(at: source))
        }

        /// Publication as the volume without exclusive rename sees it, with the copy's writes replaced.
        func publish(write: @escaping @Sendable (Int32, UnsafeRawPointer, Int) -> Int) throws {
            let fileSystem = UnifyFileSystem(rename: { _, _, _ in ENOTSUP }, copy: { source, expected, target in
                UnifyFileSystem.copyExclusively(source, expected: expected, to: target,
                                                io: UnifyFileSystem.CopyIO(write: write))
            })
            _ = try ExportPublication.publish(source, expected: expected, to: destination, using: fileSystem)
        }

        func run(_ body: @escaping @Sendable () throws -> Void) -> Task<ExportJobOutcome, Never> {
            let destination = destination
            return Task.detached { await ExportJobOutcome.run(destination: destination) { try body() } }
        }
    }

    private static func cancelCurrentTask() { withUnsafeCurrentTask { $0?.cancel() } }

    /// A copy that kept four bytes at the destination and then failed with `code` while the job was being
    /// cancelled, or (with `code` 0) stopped only because it was cancelled.
    @Test(arguments: [Int32(0), EIO, ENOSPC])
    func retainedCopyDuringCancellationKeepsItsLocationOnTheRow(_ code: Int32) async throws {
        let scratch = try Scratch(bytes)
        defer { try? FileManager.default.removeItem(at: scratch.directory) }
        let outcome = await scratch.run {
            try scratch.publish { fd, buffer, count in
                let written = Darwin.write(fd, buffer, min(4, count))
                Self.cancelCurrentTask()
                guard code != 0 else { return written }
                errno = code
                return -1
            }
        }.value
        let reason = code == 0 ? "export cancelled" : String(cString: strerror(code))
        let message = "Saving “output.mp4” did not finish (\(reason)). "
            + "A file from this attempt may remain. Check \(scratch.destination.path)."
        #expect(outcome == ExportJobOutcome(state: .failed, detail: message,
                                            remaining: scratch.destination.standardizedFileURL,
                                            diskFullVolume: code == ENOSPC ? ExportFailure.volume(for: scratch.destination) : nil))
        #expect(try Data(contentsOf: scratch.destination) == bytes.prefix(4))
        #expect(try Data(contentsOf: scratch.source) == bytes)
    }

    /// The quit prompt cancels the running job's task from outside and waits for it, as
    /// `Workspace.cancelAllExports` does. The retained file is then reported for the quit alert.
    @Test func quitCancellationDuringCopyReportsTheRetainedFile() async throws {
        let scratch = try Scratch(bytes)
        defer { try? FileManager.default.removeItem(at: scratch.directory) }
        let started = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let task = scratch.run {
            try scratch.publish { fd, buffer, count in
                let written = Darwin.write(fd, buffer, min(4, count))
                started.signal()
                _ = proceed.wait(timeout: .now() + 20)
                return written
            }
        }
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                _ = started.wait(timeout: .now() + 20)
                continuation.resume()
            }
        }
        task.cancel()
        proceed.signal()
        let outcome = await task.value
        #expect(outcome.state == .failed && outcome.remaining == scratch.destination.standardizedFileURL)
        #expect(outcome.detail == "Saving “output.mp4” did not finish (export cancelled). "
            + "A file from this attempt may remain. Check \(scratch.destination.path).")
        #expect(try Data(contentsOf: scratch.destination) == bytes.prefix(4))
    }

    /// Cancelled before the destination is created: a clean cancellation with nothing to report.
    @Test func cancellationBeforeCreationIsCleanOnTheRowAndAtQuit() async throws {
        let scratch = try Scratch(bytes)
        defer { try? FileManager.default.removeItem(at: scratch.directory) }
        let outcome = await scratch.run {
            Self.cancelCurrentTask()
            try scratch.publish { Darwin.write($0, $1, $2) }
        }.value
        #expect(outcome == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: scratch.destination.path))
        // Other ways a cancelled job stops cleanly.
        #expect(await scratch.run { throw CancellationError() }.value == .cancelled)
        #expect(await scratch.run {
            Self.cancelCurrentTask()
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ECANCELED))
        }.value == .cancelled)
        #expect(await scratch.run {
            Self.cancelCurrentTask()
            throw LuttyError.message("The writer stopped.")
        }.value == .cancelled)
    }

    /// A file-system failure before creation keeps its cause even when a cancellation was pending.
    @Test func creationFailureDuringCancellationKeepsItsCause() async throws {
        let scratch = try Scratch(bytes)
        defer { try? FileManager.default.removeItem(at: scratch.directory) }
        let fileSystem = UnifyFileSystem(rename: { _, _, _ in EIO })
        let outcome = await scratch.run {
            Self.cancelCurrentTask()
            _ = try ExportPublication.publish(scratch.source, expected: scratch.expected, to: scratch.destination,
                                              using: fileSystem)
        }.value
        #expect(outcome == ExportJobOutcome(state: .failed,
                                            detail: "Could not save output.mp4: \(String(cString: strerror(EIO))).",
                                            remaining: nil, diskFullVolume: nil))
        #expect(!FileManager.default.fileExists(atPath: scratch.destination.path))
    }

    /// A cancellation that arrives after publication does not undo a verified success.
    @Test func cancellationAfterPublicationKeepsTheSuccess() async throws {
        let scratch = try Scratch(bytes)
        defer { try? FileManager.default.removeItem(at: scratch.directory) }
        let outcome = await scratch.run {
            try scratch.publish { Darwin.write($0, $1, $2) }
            Self.cancelCurrentTask()
        }.value
        #expect(outcome == .done)
        #expect(try Data(contentsOf: scratch.destination) == bytes)
    }
}

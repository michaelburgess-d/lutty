import Darwin
import Dispatch
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

/// The export queue row and the quit prompt both read `ExportJobOutcome.run`, which wraps the production
/// publication call. These tests drive it with the real exclusive publication and an injected copy, and check
/// what the person is told against what is on disk.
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

    enum Interruption: CaseIterable {
        // Stopped after copying four bytes. The errors arrive while the job is also being cancelled.
        case cancelledWhileCopying, quitWhileCopying, diskFull, overQuota, diskError
        case failedBeforeCreatingTheFile, cancelledAfterTheFileWasSaved

        var errorCode: Int32? {
            switch self {
            case .diskFull: ENOSPC
            case .overQuota: EDQUOT
            case .diskError: EIO
            default: nil
            }
        }
    }

    @Test(arguments: Interruption.allCases)
    func anInterruptedExportSaysWhatItLeftBehind(_ interruption: Interruption) async throws {
        let scratch = try Scratch(bytes)
        defer { try? FileManager.default.removeItem(at: scratch.directory) }
        let destination = scratch.destination
        let outcome: ExportJobOutcome
        switch interruption {
        case .cancelledWhileCopying, .diskFull, .overQuota, .diskError:
            outcome = await scratch.run {
                try scratch.publish { fd, buffer, count in
                    let isFirstWrite = lseek(fd, 0, SEEK_CUR) == 0
                    guard let code = interruption.errorCode else {
                        Self.cancelCurrentTask()
                        return Darwin.write(fd, buffer, min(4, count))
                    }
                    if isFirstWrite { return Darwin.write(fd, buffer, min(4, count)) }
                    Self.cancelCurrentTask()
                    errno = code
                    return -1
                }
            }.value
        case .quitWhileCopying:
            // Quitting cancels the running job from outside and waits for it.
            let started = DispatchSemaphore(value: 0), proceed = DispatchSemaphore(value: 0)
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
            outcome = await task.value
        case .failedBeforeCreatingTheFile:
            outcome = await scratch.run {
                Self.cancelCurrentTask()
                _ = try ExportPublication.publish(scratch.source, expected: scratch.expected, to: destination,
                                                  using: UnifyFileSystem(rename: { _, _, _ in EIO }))
            }.value
        case .cancelledAfterTheFileWasSaved:
            outcome = await scratch.run {
                try scratch.publish { Darwin.write($0, $1, $2) }
                Self.cancelCurrentTask()
            }.value
        }

        #expect(try Data(contentsOf: scratch.source) == bytes)
        switch interruption {
        case .cancelledWhileCopying, .quitWhileCopying, .diskFull, .overQuota, .diskError:
            let reason = interruption.errorCode.map { String(cString: strerror($0)) } ?? "export cancelled"
            let message = "Saving “output.mp4” did not finish (\(reason)). "
                + "A file from this attempt may remain. Check \(destination.path)."
            let outOfSpace = interruption == .diskFull || interruption == .overQuota
            #expect(outcome == ExportJobOutcome(state: .failed, detail: message, remaining: destination.standardizedFileURL,
                                                diskFullVolume: outOfSpace ? ExportFailure.volume(for: destination) : nil))
            #expect(try Data(contentsOf: destination) == bytes.prefix(4))
        case .failedBeforeCreatingTheFile:
            #expect(outcome == ExportJobOutcome(state: .failed,
                                                detail: "Could not save output.mp4: \(String(cString: strerror(EIO))).",
                                                remaining: nil, diskFullVolume: nil))
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        case .cancelledAfterTheFileWasSaved:
            #expect(outcome == .done)
            #expect(try Data(contentsOf: destination) == bytes)
        }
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

    /// The banner over a finished run of several files.
    @Test func aPartialFailureNamesTheFileTheReasonAndTheNextStep() {
        let report = ExportRunReport(
            outputs: (0..<18).map { URL(fileURLWithPath: "/photos/export/file-\($0).jpg") }, done: 18,
            failures: [.init(file: "a.mov", reason: "The disk is full"), .init(file: "b.mov", reason: "Other")], cancelled: 0)
        #expect(report.outcome == .partly)
        #expect(report.title == "Exported 18 of 20 files")
        #expect(report.detail == "In “export”. 2 failed. The first was a.mov: The disk is full. Fix that, then choose Retry.")
    }
}

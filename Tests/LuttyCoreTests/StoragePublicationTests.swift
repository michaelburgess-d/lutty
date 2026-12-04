import AVFoundation
import Darwin
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct StoragePublicationTests {
    @Test(arguments: [ENOSPC, EDQUOT])
    func stagingFailureKeepsErrnoAndPathWhenCancellationIsPending(code: Int32) throws {
        let parent = FileManager.default.temporaryDirectory
        let error = try #require(throws: UnifyPublicationFailure.self) {
            try UnifyPrivateFolder(in: parent, prefix: ".lutty-test-") { _, _ in
                errno = code
                return -1
            }
        }
        #expect(error.errnoCode == code)
        #expect(error.url.deletingLastPathComponent().path == parent.path)
        #expect(error.url.lastPathComponent.hasPrefix(".lutty-test-"))
        #expect(error.localizedDescription.contains(String(cString: strerror(code))))
        #expect(error.localizedDescription.contains(error.url.path))
        let outcome = ExportJobOutcome.interrupted(
            by: error, cancelRequested: true, destination: parent.appending(path: "out.mp4")
        )
        #expect(outcome.state == .failed && outcome.diskFull)
        #expect(outcome.detail == error.localizedDescription)
        #expect(outcome.remaining == nil)
    }

    @Test(arguments: [ENOSPC, EDQUOT, EIO])
    func writerFailureUsesTheScratchVolumeAfterThePrivateFolderIsRemoved(code: Int32) {
        let parent = FileManager.default.temporaryDirectory
        let removed = parent.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let movie = removed.appending(path: "movie.mp4")
        let destination = parent.appending(path: "out.mp4")
        let error = NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                            userInfo: [NSFilePathErrorKey: movie.path])
        let outcome = ExportJobOutcome.interrupted(by: error, cancelRequested: true, destination: destination)
        let full = code != EIO
        #expect(outcome.state == .failed)
        #expect(outcome.diskFullVolume == (full ? ExportFailure.volume(for: destination) : nil))
        #expect((outcome.detail?.contains(movie.path) == true) == full)
        #expect(outcome.remaining == nil)
        #expect(!FileManager.default.fileExists(atPath: removed.path))
    }

    @Test func frameworkDiskFullKeepsScratchLocationEvenIfCancelled() async {
        let scratch = FileManager.default.temporaryDirectory
        let destination = scratch.appending(path: "external.mov")
        let outcome = await Task.detached {
            await ExportJobOutcome.run(destination: destination, scratch: scratch) {
                withUnsafeCurrentTask { $0?.cancel() }
                throw NSError(domain: AVFoundationErrorDomain, code: AVError.Code.diskFull.rawValue)
            }
        }.value
        #expect(outcome.state == .failed && outcome.diskFull)
        #expect(outcome.detail?.contains(scratch.path) == true)
        #expect(outcome.remaining == nil)
    }

    @Test(arguments: [ENOSPC, EDQUOT, EIO])
    func unifyWriterErrorAddsTheScratchPathOnlyForSpaceFailures(code: Int32) {
        let movie = FileManager.default.temporaryDirectory.appending(path: "unify-writer-test.mp4")
        let error = NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        let located = ExportFailure.locatingDiskFull(error, writing: movie)
        let full = code != EIO
        #expect(ExportFailure.isDiskFull(located) == full)
        #expect((located as NSError).code == Int(code))
        #expect((located.localizedDescription.contains(movie.path)) == full)
        if full {
            #expect(UnifyInterruption.classify(located, cancelRequested: true)
                == .failed("Could not write to \(movie.path): \(String(cString: strerror(code)))"))
        } else {
            #expect(ExportFailure.path(forDiskFull: located) == nil)
        }
    }

    @Test func sharedScratchPausesDependentJobsAndReservesOneWriterForRetry() {
        let scratch = URL(fileURLWithPath: "/scratch", isDirectory: true)
        let first = ExportFailure.Storage(destinationVolume: "/first", scratchVolume: "/scratch", scratchParent: scratch)
        let second = ExportFailure.Storage(destinationVolume: "/second", scratchVolume: "/scratch", scratchParent: scratch)
        let local = ExportFailure.Storage(destinationVolume: "/local", scratchVolume: "/local", scratchParent: scratch)
        let paused: Set<String> = ["/scratch", "/unrelated"]
        #expect(first.isPaused(in: paused, retrying: []))
        #expect(second.isPaused(in: paused, retrying: []))
        #expect(!local.isPaused(in: paused, retrying: []))
        #expect(!second.isPaused(in: ["/first"], retrying: []))
        let retry = first.pauses(in: paused)
        #expect(retry == ["/scratch"])
        #expect(!first.isPaused(in: paused, retrying: retry))
        #expect(first.isPaused(in: paused.union(["/first"]), retrying: retry))
        #expect(first.conflicts(with: second, retrying: [], otherRetry: []))
        #expect(first.conflicts(with: second, retrying: retry, otherRetry: []))
        #expect(second.conflicts(with: first, retrying: [], otherRetry: retry))
        #expect(!first.conflicts(with: local, retrying: retry, otherRetry: []))
        #expect(!local.conflicts(with: local, retrying: [], otherRetry: []))
        #expect(local.conflicts(with: local, retrying: ["/local"], otherRetry: []))
    }
}

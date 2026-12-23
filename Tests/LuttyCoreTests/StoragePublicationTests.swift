import AVFoundation
import Darwin
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct StoragePublicationTests {
    /// A full disk is reported as a failure, naming where it happened, even when the export was being cancelled.
    /// Other errors don't blame the disk.
    @Test(arguments: [ENOSPC, EDQUOT, EIO])
    func aFullDiskIsReportedWithItsPlaceWhicheverStepFindsIt(code: Int32) async throws {
        let scratch = FileManager.default.temporaryDirectory
        let destination = scratch.appending(path: "out.mp4")
        let full = code != EIO

        // Making the private folder.
        let staging = try #require(throws: UnifyPublicationFailure.self) {
            try UnifyPrivateFolder(in: scratch, prefix: ".lutty-test-") { _, _ in
                errno = code
                return -1
            }
        }
        #expect(staging.errnoCode == code)
        #expect(staging.url.deletingLastPathComponent().path == scratch.path)
        #expect(staging.url.lastPathComponent.hasPrefix(".lutty-test-"))
        #expect(staging.localizedDescription.contains(String(cString: strerror(code))))
        #expect(staging.localizedDescription.contains(staging.url.path))
        let unstaged = ExportJobOutcome.interrupted(by: staging, cancelRequested: true, destination: destination)
        #expect(unstaged.state == .failed && unstaged.diskFull == full)
        #expect(unstaged.remaining == nil)
        if full { #expect(unstaged.detail == staging.localizedDescription) }

        // Writing the movie, in a private folder that is gone by the time the error is read.
        let movie = scratch.appending(path: UUID().uuidString).appending(path: "movie.mp4")
        let writer = NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: movie.path])
        let unwritten = ExportJobOutcome.interrupted(by: writer, cancelRequested: true, destination: destination)
        #expect(unwritten.state == .failed)
        #expect(unwritten.diskFullVolume == (full ? ExportFailure.volume(for: destination) : nil))
        #expect((unwritten.detail?.contains(movie.path) == true) == full)
        #expect(unwritten.remaining == nil)

        // An error that names no file is given the one being written.
        let located = ExportFailure.locatingDiskFull(NSError(domain: NSPOSIXErrorDomain, code: Int(code)), writing: movie)
        #expect((located as NSError).code == Int(code))
        #expect(ExportFailure.isDiskFull(located) == full)
        #expect(ExportFailure.path(forDiskFull: located)?.path == (full ? movie.path : nil))
        if full {
            #expect(UnifyInterruption.classify(located, cancelRequested: true)
                == .failed("Could not write to \(movie.path): \(String(cString: strerror(code)))"))
        }
    }

    @Test func aFullDiskFoundByAVFoundationNamesTheScratchFolder() async {
        let scratch = FileManager.default.temporaryDirectory
        let outcome = await Task.detached {
            await ExportJobOutcome.run(destination: scratch.appending(path: "external.mov"), scratch: scratch) {
                withUnsafeCurrentTask { $0?.cancel() }
                throw NSError(domain: AVFoundationErrorDomain, code: AVError.Code.diskFull.rawValue)
            }
        }.value
        #expect(outcome.state == .failed && outcome.diskFull)
        #expect(outcome.detail?.contains(scratch.path) == true)
        #expect(outcome.remaining == nil)
    }
}

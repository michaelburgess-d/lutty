import AVFoundation
import Foundation
import os

/// One consumer, one outstanding read. After a timeout or cancellation discard this reader.
/// AVFoundation can crash if cancelReading races copyNextSampleBuffer. Queue cleanup behind
/// the read, so even a permanently stuck decoder retains only its own resources.
package final class VideoSampleReader: @unchecked Sendable {
    private let queue = DispatchQueue(label: "lutty.video.samples", qos: .userInitiated)
    private let read: () throws -> CMSampleBuffer?
    private let cleanup: () -> Void

    package convenience init(reader: AVAssetReader, output: AVAssetReaderTrackOutput) {
        self.init(read: {
            let sample = output.copyNextSampleBuffer()
            if sample == nil, let error = reader.error { throw error }
            return sample
        }, cleanup: {
            if reader.status == .reading { reader.cancelReading() }
        })
    }

    init(read: @escaping () throws -> CMSampleBuffer?, cleanup: @escaping () -> Void) {
        self.read = read
        self.cleanup = cleanup
    }

    package func next(timeout: Duration = .seconds(45)) async throws -> UncheckedBox<CMSampleBuffer>? {
        try Task.checkCancellation()
        let state = ExportPumpState(trackCount: 1, onAbort: {})
        let result = OSAllocatedUnfairLock<UncheckedBox<CMSampleBuffer>?>(initialState: nil)
        queue.async { [self] in
            guard !state.isAborted else { return }
            do {
                if let sample = try autoreleasepool(invoking: read) {
                    let boxed = UncheckedBox(sample)
                    result.withLock { $0 = boxed }
                }
                state.trackDidFinish()
            } catch {
                state.fail(error)
            }
        }
        try await state.wait(timeout: timeout, phase: "decoding video")
        try Task.checkCancellation()
        return result.withLock { $0 }
    }

    package func stop() {
        queue.async { [self] in cleanup() }
    }
}

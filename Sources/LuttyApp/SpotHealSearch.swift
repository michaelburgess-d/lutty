import CoreImage
import Dispatch
import LuttyCore
import os

/// The donor search for one finished Spot Heal stroke. It waits for the GPU, so it runs off the main thread.
final class SpotHealSearch: Sendable {
    private let done = DispatchGroup()
    private let offset = OSAllocatedUnfairLock<CGPoint?>(initialState: nil)

    init(for stroke: RetouchStroke, in image: CIImage, engine: GradeEngine, avoidingSpots: [RetouchSpot]) {
        DispatchQueue.global(qos: .userInitiated).async(group: done) { [offset] in
            let found = RetouchBrushEngine.resolveSpotHealOffset(for: stroke, in: image, engine: engine,
                                                                 avoidingSpots: avoidingSpots)
            offset.withLock { $0 = found }
        }
    }

    /// The offset, once the search has finished.
    func value() async -> CGPoint? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            done.notify(queue: .global(qos: .userInitiated)) { continuation.resume() }
        }
        return offset.withLock { $0 }
    }

    /// Blocks until the search has finished, for an action that must see the stroke committed first.
    func wait() -> CGPoint? {
        done.wait()
        return offset.withLock { $0 }
    }
}

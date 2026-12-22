import Dispatch
import Foundation

/// Maps a thread-safe function over `elements` on a few threads and returns the results in order. Short lists run
/// on the calling thread. The call returns only when every element is done.
package func concurrentMap<Element: Sendable, Output: Sendable>(
    _ elements: [Element], width: Int = 8, minimumCount: Int = 32, _ transform: @Sendable (Element) -> Output
) -> [Output] {
    let threads = min(width, ProcessInfo.processInfo.activeProcessorCount)
    guard elements.count >= minimumCount, threads > 1 else { return elements.map(transform) }
    return [Output](unsafeUninitializedCapacity: elements.count) { buffer, count in
        // Each thread initializes only its own slots, and concurrentPerform joins them before the array is read.
        nonisolated(unsafe) let slots = buffer
        DispatchQueue.concurrentPerform(iterations: threads) { thread in
            for index in stride(from: thread, to: elements.count, by: threads) {
                slots.initializeElement(at: index, to: transform(elements[index]))
            }
        }
        count = elements.count
    }
}

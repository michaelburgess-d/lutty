import Dispatch

/// Runs blocking AVFoundation reader work on a serial Dispatch queue. An isolated call
/// keeps the original Swift task, including its cancellation state, across the executor hop.
package actor MediaReaderQueue {
    private let queue: DispatchSerialQueue

    package init(_ operation: String) {
        queue = DispatchSerialQueue(label: "lutty.reader.\(operation)", qos: .userInitiated)
    }

    package nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
}

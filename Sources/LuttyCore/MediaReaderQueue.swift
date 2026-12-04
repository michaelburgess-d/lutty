import Dispatch

/// Runs blocking AVFoundation reader work on a serial Dispatch queue. An isolated call
/// keeps the original Swift task, including its cancellation state, across the executor hop.
actor MediaReaderQueue {
    private let queue: DispatchSerialQueue

    init(_ operation: String) {
        queue = DispatchSerialQueue(label: "lutty.reader.\(operation)", qos: .userInitiated)
    }

    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
}

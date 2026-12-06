import Foundation
import os

/// One-shot thread-safe continuation gate that supports immediate per-waiter cancellation
/// without leaking or double-resuming a `CheckedContinuation`.
package final class CancellableContinuationGate<Value: Sendable>: @unchecked Sendable {
    private enum State {
        case pending
        case waiting(CheckedContinuation<Value, any Error>)
        case cancelledBeforeWait
        case resolved(Result<Value, any Error>)
    }

    private let state = OSAllocatedUnfairLock<State>(initialState: .pending)

    package init() {}

    package func wait() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            let earlyResult: Result<Value, any Error>? = state.withLock { current in
                switch current {
                case .pending:
                    current = .waiting(continuation)
                    return nil
                case .cancelledBeforeWait:
                    current = .resolved(.failure(CancellationError()))
                    return .failure(CancellationError())
                case .resolved(let result):
                    return result
                case .waiting:
                    preconditionFailure("CancellableContinuationGate.wait() called more than once")
                }
            }
            if let earlyResult {
                continuation.resume(with: earlyResult)
            }
        }
    }

    package func cancel() {
        let continuation: CheckedContinuation<Value, any Error>? = state.withLock { current in
            switch current {
            case .pending:
                current = .cancelledBeforeWait
                return nil
            case .waiting(let cont):
                current = .resolved(.failure(CancellationError()))
                return cont
            case .cancelledBeforeWait, .resolved:
                return nil
            }
        }
        continuation?.resume(throwing: CancellationError())
    }

    @discardableResult
    package func resolve(_ result: Result<Value, any Error>) -> Bool {
        let outcome: (continuation: CheckedContinuation<Value, any Error>?, delivered: Bool) = state.withLock { current in
            switch current {
            case .waiting(let cont):
                current = .resolved(result)
                return (cont, true)
            case .pending:
                current = .resolved(result)
                return (nil, true)
            case .cancelledBeforeWait, .resolved:
                return (nil, false)
            }
        }
        if let continuation = outcome.continuation {
            continuation.resume(with: result)
        }
        return outcome.delivered
    }
}

/// Coalesces concurrent asynchronous work for the same `Key` while keeping per-waiter cancellation
/// immediate: if Caller A cancels while Caller B is still waiting, Caller A resumes immediately with
/// `CancellationError()` and the underlying operation is cancelled only when the last waiter leaves.
package final class SingleFlightGroup<Key: Hashable & Sendable, Value: Sendable>: @unchecked Sendable {
    private struct EmptyContext: Sendable {}

    private struct Flight {
        let id: UUID
        let key: Key
        let context: any Sendable
        var waiters: [UUID: CancellableContinuationGate<Value>]
        var task: Task<Void, Never>?
    }

    private struct State {
        var activeByKey: [Key: UUID] = [:]
        var flights: [UUID: Flight] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    package init() {}

    deinit {
        let drained: [Flight] = state.withLock { current in
            let all = Array(current.flights.values)
            current.activeByKey.removeAll()
            current.flights.removeAll()
            return all
        }
        for flight in drained {
            flight.task?.cancel()
            for gate in flight.waiters.values {
                gate.cancel()
            }
        }
    }

    /// Cancels and removes all in-flight operations for `key` (both active and superseded).
    /// Any suspended waiters for those flights immediately resume with `CancellationError()`.
    package func cancel(for key: Key) {
        let removed: [Flight] = state.withLock { current in
            current.activeByKey.removeValue(forKey: key)
            let matchingIDs = current.flights.compactMap { $0.value.key == key ? $0.key : nil }
            return matchingIDs.compactMap { current.flights.removeValue(forKey: $0) }
        }
        for flight in removed {
            flight.task?.cancel()
            for gate in flight.waiters.values {
                gate.cancel()
            }
        }
    }

    /// Synchronous handle returned by `startOrJoin(...)` so actor-isolated callers can atomically
    /// register/supersede a flight before their first `await` suspension point.
    package struct RegisteredFlight: Sendable {
        fileprivate let flightID: UUID
        fileprivate let waiterID: UUID
        fileprivate let gate: CancellableContinuationGate<Value>
        fileprivate let leaveOnce: @Sendable () -> Void
    }

    /// Runs or joins an in-flight operation for `key`.
    package func run(
        key: Key,
        coalesce: Bool = true,
        priority: TaskPriority? = .userInitiated,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await run(
            key: key,
            coalesce: coalesce,
            priority: priority,
            makeContext: { EmptyContext() },
            onJoin: { _, _ in },
            onLeave: { _, _ in },
            operation: { _ in try await operation() }
        )
    }

    /// Synchronously registers (or joins) an in-flight operation for `key` without suspending.
    /// When `coalesce == false`, any existing flights for `key` are atomically superseded and cancelled.
    package func startOrJoin<Context: Sendable>(
        key: Key,
        coalesce: Bool = true,
        priority: TaskPriority? = .userInitiated,
        makeContext: @Sendable () -> Context,
        onJoin: (UUID, Context) -> Void,
        onLeave: @escaping @Sendable (UUID, Context) -> Void,
        operation: @escaping @Sendable (Context) async throws -> Value
    ) throws -> RegisteredFlight {
        try Task.checkCancellation()

        let waiterID = UUID()
        let gate = CancellableContinuationGate<Value>()

        let (flightID, context, isCreator, superseded): (UUID, Context, Bool, [Flight]) = state.withLock { current in
            if coalesce,
               let existingID = current.activeByKey[key],
               var existing = current.flights[existingID],
               let existingContext = existing.context as? Context {
                existing.waiters[waiterID] = gate
                current.flights[existingID] = existing
                return (existingID, existingContext, false, [])
            }

            var cancelledFlights: [Flight] = []
            if !coalesce {
                let matchingIDs = current.flights.compactMap { $0.value.key == key ? $0.key : nil }
                cancelledFlights = matchingIDs.compactMap { current.flights.removeValue(forKey: $0) }
            }

            let flightID = UUID()
            let context = makeContext()
            let flight = Flight(
                id: flightID,
                key: key,
                context: context,
                waiters: [waiterID: gate],
                task: nil
            )
            current.flights[flightID] = flight
            current.activeByKey[key] = flightID
            return (flightID, context, true, cancelledFlights)
        }

        for oldFlight in superseded {
            oldFlight.task?.cancel()
            for oldGate in oldFlight.waiters.values {
                oldGate.cancel()
            }
        }

        // Register waiter observers before launching the worker task (for the creator)
        // and before installing the cancellation handler so `onLeave` always runs after `onJoin`.
        onJoin(waiterID, context)

        let leftLock = OSAllocatedUnfairLock(initialState: false)
        let leaveOnce: @Sendable () -> Void = {
            let shouldLeave = leftLock.withLock { already -> Bool in
                if already { return false }
                already = true
                return true
            }
            if shouldLeave {
                onLeave(waiterID, context)
            }
        }

        if isCreator {
            let task = Task.detached(priority: priority) { [weak self] in
                let result: Result<Value, any Error>
                do {
                    let value = try await operation(context)
                    result = .success(value)
                } catch {
                    result = .failure(error)
                }
                self?.finishFlight(flightID: flightID, result: result)
            }
            let shouldCancelImmediately: Bool = state.withLock { current in
                guard var flight = current.flights[flightID] else {
                    return true
                }
                flight.task = task
                current.flights[flightID] = flight
                return false
            }
            if shouldCancelImmediately {
                task.cancel()
            }
        }

        return RegisteredFlight(
            flightID: flightID,
            waiterID: waiterID,
            gate: gate,
            leaveOnce: leaveOnce
        )
    }

    /// Awaits a previously registered flight, ensuring `onLeave` runs on completion or cancellation.
    package func awaitFlight(_ registered: RegisteredFlight) async throws -> Value {
        defer {
            registered.leaveOnce()
        }

        let value = try await withTaskCancellationHandler {
            try await registered.gate.wait()
        } onCancel: {
            registered.leaveOnce()
            self.cancelWaiter(
                flightID: registered.flightID,
                waiterID: registered.waiterID,
                fallbackGate: registered.gate
            )
        }
        try Task.checkCancellation()
        return value
    }

    /// Runs or joins an in-flight operation for `key` with shared per-flight observer context
    /// (such as progress/checkpoint hubs shared across coalesced waiters).
    package func run<Context: Sendable>(
        key: Key,
        coalesce: Bool = true,
        priority: TaskPriority? = .userInitiated,
        makeContext: @Sendable () -> Context,
        onJoin: (UUID, Context) -> Void,
        onLeave: @escaping @Sendable (UUID, Context) -> Void,
        operation: @escaping @Sendable (Context) async throws -> Value
    ) async throws -> Value {
        let registered = try startOrJoin(
            key: key,
            coalesce: coalesce,
            priority: priority,
            makeContext: makeContext,
            onJoin: onJoin,
            onLeave: onLeave,
            operation: operation
        )
        return try await awaitFlight(registered)
    }

    private func cancelWaiter(
        flightID: UUID,
        waiterID: UUID,
        fallbackGate: CancellableContinuationGate<Value>
    ) {
        let outcome: (gate: CancellableContinuationGate<Value>, taskToCancel: Task<Void, Never>?) = state.withLock { current in
            guard var flight = current.flights[flightID],
                  let gate = flight.waiters.removeValue(forKey: waiterID) else {
                return (fallbackGate, nil)
            }
            if flight.waiters.isEmpty {
                current.flights.removeValue(forKey: flightID)
                if current.activeByKey[flight.key] == flightID {
                    current.activeByKey.removeValue(forKey: flight.key)
                }
                return (gate, flight.task)
            }
            current.flights[flightID] = flight
            return (gate, nil)
        }
        outcome.gate.cancel()
        outcome.taskToCancel?.cancel()
    }

    private func finishFlight(flightID: UUID, result: Result<Value, any Error>) {
        let gates: [CancellableContinuationGate<Value>] = state.withLock { current in
            guard let flight = current.flights.removeValue(forKey: flightID) else {
                return []
            }
            if current.activeByKey[flight.key] == flightID {
                current.activeByKey.removeValue(forKey: flight.key)
            }
            return Array(flight.waiters.values)
        }
        for gate in gates {
            gate.resolve(result)
        }
    }
}

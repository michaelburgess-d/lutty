import Foundation

/// Callers waiting for a limited resource, started in the order they arrived when a holder finishes.
/// The caller keeps the count of holders; the queue only decides who tries next.
@MainActor
public final class TurnQueue {
    private var waiting: [(id: UUID, start: @MainActor () -> Bool, continuation: CheckedContinuation<Bool, Never>)] = []

    public init() {}

    /// Returns true once `start` has claimed a place, or false when the task is cancelled before that.
    /// A caller that got a place must call `advance()` after giving it back, cancelled or not.
    public func wait(for start: @escaping @MainActor () -> Bool) async -> Bool {
        guard !Task.isCancelled else { return false }
        if start() { return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiting.append((id, start, $0)) }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    /// Starts every waiting caller that can claim a place now.
    public func advance() {
        var index = 0
        while index < waiting.count {
            if waiting[index].start() {
                waiting.remove(at: index).continuation.resume(returning: true)
            } else {
                index += 1
            }
        }
    }

    private func cancel(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).continuation.resume(returning: false)
    }
}

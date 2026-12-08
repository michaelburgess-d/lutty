import AppKit
import AVFoundation
import Foundation
import os

/// Transfers a non-`Sendable` token or handle into a `KeyedTaskBag` teardown cleanup safely.
package final class UncheckedSendableBox<Value>: @unchecked Sendable {
    package let value: Value

    package init(_ value: Value) {
        self.value = value
    }
}

/// Thread-safe keyed bag of tasks and teardown cleanups, safe to invoke from `nonisolated deinit`
/// on `@MainActor` controllers under Swift 6 strict concurrency.
package final class KeyedTaskBag: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var tasks: [String: Task<Void, Never>] = [:]
    private var cleanups: [String: @Sendable () -> Void] = [:]

    /// Cancels any previous task stored under `key` and stores `task`.
    package func replace(_ key: String, task: Task<Void, Never>) {
        lock.lock()
        let previous = tasks[key]
        tasks[key] = task
        lock.unlock()
        previous?.cancel()
    }

    /// Updates the tracked task under `key` without cancelling any previous task.
    /// Passing `nil` removes the entry without cancelling.
    package func track(_ key: String, task: Task<Void, Never>?) {
        lock.lock()
        if let task {
            tasks[key] = task
        } else {
            tasks.removeValue(forKey: key)
        }
        lock.unlock()
    }

    /// Cancels and removes the task stored under `key`, if any.
    package func cancel(_ key: String) {
        lock.lock()
        let existing = tasks.removeValue(forKey: key)
        lock.unlock()
        existing?.cancel()
    }

    /// Stores a cleanup closure (for observers, monitors, timers, or non-`Task<Void, Never>` handles)
    /// to run once when `cancelAll()` is called. Replaces any existing cleanup stored under `key`.
    package func storeCleanup(_ key: String, _ cleanup: @escaping @Sendable () -> Void) {
        lock.lock()
        cleanups[key] = cleanup
        lock.unlock()
    }

    /// Removes a stored cleanup closure without running it (e.g. when already cleaned up explicitly).
    package func removeCleanup(_ key: String) {
        lock.lock()
        _ = cleanups.removeValue(forKey: key)
        lock.unlock()
    }

    /// Tracks a `NotificationCenter.default` observer token for removal on `cancelAll()`.
    package func storeNotificationObserver(_ key: String, token: NSObjectProtocol?) {
        guard let token else {
            removeCleanup(key)
            return
        }
        let tokenBox = UncheckedSendableBox(token)
        storeCleanup(key) {
            NotificationCenter.default.removeObserver(tokenBox.value)
        }
    }

    /// Tracks a local/global `NSEvent` monitor token for main-thread removal on `cancelAll()`.
    package func storeEventMonitor(_ key: String, token: Any?) {
        guard let token else {
            removeCleanup(key)
            return
        }
        let tokenBox = UncheckedSendableBox(token)
        storeCleanup(key) {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    NSEvent.removeMonitor(tokenBox.value)
                }
            } else {
                Task { @MainActor in
                    NSEvent.removeMonitor(tokenBox.value)
                }
            }
        }
    }

    /// Tracks an `AVPlayer` periodic/boundary time observer token for removal on `cancelAll()`.
    package func storeTimeObserver(_ key: String, token: Any?, on player: AVPlayer) {
        guard let token else {
            removeCleanup(key)
            return
        }
        let playerBox = UncheckedSendableBox(player)
        let tokenBox = UncheckedSendableBox(token)
        storeCleanup(key) {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    playerBox.value.removeTimeObserver(tokenBox.value)
                }
            } else {
                Task { @MainActor in
                    playerBox.value.removeTimeObserver(tokenBox.value)
                }
            }
        }
    }

    /// Cancels every tracked task and runs every stored cleanup closure exactly once.
    /// Safe to call from `nonisolated deinit`.
    package func cancelAll() {
        lock.lock()
        let pendingTasks = Array(tasks.values)
        let pendingCleanups = Array(cleanups.values)
        tasks.removeAll()
        cleanups.removeAll()
        lock.unlock()

        for task in pendingTasks {
            task.cancel()
        }
        for cleanup in pendingCleanups {
            cleanup()
        }
    }

    package init() {}
}

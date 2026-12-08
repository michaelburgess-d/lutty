import Carbon.HIToolbox
import Foundation
import LuttyCore
import os
import LuttyRecord
import LuttyDesignSystem

/// Carbon `RegisterEventHotKey` wrapper for Stage 4 global recording cue keys (`⌃⌥1`–`⌃⌥9`, `⌃⌥Tab`,
/// `⌃⌥[`, `⌃⌥]`, `⌃⌥M`, `⌃⌥⌫`, `⌃⌥.`).
///
/// Requires zero Accessibility or Input Monitoring permission. Registered **only** while `RecordWorkspace`
/// is actively recording (`phase == .recording`), and unregistered immediately on stop, finalisation,
/// cancellation, or deallocation. Registration failures (e.g., another app holds a key) are tolerated
/// gracefully and reported in `failedActions` without disrupting recording.
@MainActor
package final class RecordGlobalHotKeys {
    /// Four-character signature `'LTRC'` (Lutty Record).
    private nonisolated static let signature: OSType = 0x4C545243

    private final class Storage: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock()
        private var handler: EventHandlerRef?
        private var hotKeyRefs: [EventHotKeyRef] = []
        private var actionsByID: [UInt32: RecordCueAction] = [:]
        private var onCue: (@MainActor @Sendable (RecordCueAction) -> Void)?

        func setCallback(_ callback: (@MainActor @Sendable (RecordCueAction) -> Void)?) {
            lock.lock()
            onCue = callback
            lock.unlock()
        }

        func installHandlerIfNeeded() -> Bool {
            lock.lock()
            if handler != nil {
                lock.unlock()
                return true
            }
            lock.unlock()

            var eventType = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            )
            var installed: EventHandlerRef?
            let selfPtr = Unmanaged.passUnretained(self).toOpaque()
            let status = InstallEventHandler(
                GetApplicationEventTarget(),
                { _, eventRef, userData -> OSStatus in
                    guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }
                    var hotKeyID = EventHotKeyID()
                    let err = GetEventParameter(
                        eventRef,
                        EventParamName(kEventParamDirectObject),
                        EventParamType(typeEventHotKeyID),
                        nil,
                        MemoryLayout<EventHotKeyID>.size,
                        nil,
                        &hotKeyID
                    )
                    guard err == noErr, hotKeyID.signature == RecordGlobalHotKeys.signature else {
                        return OSStatus(eventNotHandledErr)
                    }
                    let storage = Unmanaged<Storage>.fromOpaque(userData).takeUnretainedValue()
                    storage.dispatch(id: hotKeyID.id)
                    return noErr
                },
                1,
                &eventType,
                selfPtr,
                &installed
            )
            guard status == noErr, let installed else {
                return false
            }

            lock.lock()
            if handler == nil {
                handler = installed
                lock.unlock()
                return true
            } else {
                lock.unlock()
                RemoveEventHandler(installed)
                return true
            }
        }

        func registerBindings(
            _ bindings: [(action: RecordCueAction, chord: RecordGlobalCueChord)]
        ) -> (registered: Int, failed: [RecordCueAction]) {
            unregisterHotKeysOnly()
            guard !bindings.isEmpty else { return (0, []) }
            guard installHandlerIfNeeded() else {
                return (0, bindings.map(\.action))
            }

            var newRefs: [EventHotKeyRef] = []
            var newMap: [UInt32: RecordCueAction] = [:]
            var failed: [RecordCueAction] = []
            var nextID: UInt32 = 1

            for (action, chord) in bindings {
                guard chord.isValid, let keyCode = chord.carbonKeyCode else {
                    failed.append(action)
                    continue
                }
                let hotKeyID = EventHotKeyID(signature: RecordGlobalHotKeys.signature, id: nextID)
                var ref: EventHotKeyRef?
                let status = RegisterEventHotKey(
                    keyCode,
                    chord.carbonModifiers,
                    hotKeyID,
                    GetApplicationEventTarget(),
                    0,
                    &ref
                )
                if status == noErr, let ref {
                    newRefs.append(ref)
                    newMap[nextID] = action
                    nextID += 1
                } else {
                    failed.append(action)
                }
            }

            lock.lock()
            hotKeyRefs = newRefs
            actionsByID = newMap
            lock.unlock()
            return (newRefs.count, failed)
        }

        func unregisterHotKeysOnly() {
            lock.lock()
            let refs = hotKeyRefs
            hotKeyRefs = []
            actionsByID = [:]
            lock.unlock()

            for ref in refs {
                UnregisterEventHotKey(ref)
            }
        }

        func tearDown() {
            lock.lock()
            let refs = hotKeyRefs
            let existingHandler = handler
            hotKeyRefs = []
            actionsByID = [:]
            handler = nil
            onCue = nil
            lock.unlock()

            for ref in refs {
                UnregisterEventHotKey(ref)
            }
            if let existingHandler {
                RemoveEventHandler(existingHandler)
            }
        }

        private func dispatch(id: UInt32) {
            lock.lock()
            let action = actionsByID[id]
            let callback = onCue
            lock.unlock()

            guard let action, let callback else { return }
            Task { @MainActor in
                callback(action)
            }
        }
    }

    private let storage = Storage()
    package private(set) var isActive = false
    package private(set) var registeredCount = 0
    package private(set) var failedActions: [RecordCueAction] = []

    deinit {
        if Thread.isMainThread {
            storage.tearDown()
        } else {
            let storage = self.storage
            DispatchQueue.main.async {
                storage.tearDown()
            }
        }
    }

    /// Registers all active bindings from `profile` for the duration of an active recording.
    package func start(
        profile: RecordGlobalCueProfile,
        onCue: @escaping @MainActor @Sendable (RecordCueAction) -> Void
    ) {
        stop()
        guard profile.enabled else { return }
        let bindings = profile.activeBindings()
        guard !bindings.isEmpty else { return }

        storage.setCallback(onCue)
        let outcome = storage.registerBindings(bindings)
        registeredCount = outcome.registered
        failedActions = outcome.failed
        isActive = outcome.registered > 0
    }

    /// Unregisters every global hot key immediately. Safe to call repeatedly.
    package func stop() {
        storage.tearDown()
        isActive = false
        registeredCount = 0
        failedActions = []
    }

    package init() {}
}

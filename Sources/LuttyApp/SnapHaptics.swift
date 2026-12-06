import AppKit

/// View-only macOS alignment haptic helper for snap detents (Plan 65 UX-207).
///
/// Fires a single subtle `.alignment` tick per snap call and is a silent no-op in CLI, tests, and headless capture
/// runs. Owning UI waves wire this into crop edges, straighten/slider default detents, and timeline snap handles.
@MainActor
enum SnapHaptics {
    /// Fires one `.alignment` haptic tick when running in an interactive macOS app session.
    static func tick() {
        guard SystemFeedbackEnvironment.isInteractiveApp else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
    }

    /// Deduplicates continuous drag updates so a tick fires strictly once upon entering each non-nil snap target
    /// and remains silent during free movement (`nil`) or while resting on the same target.
    @MainActor struct Tracker<Target: Equatable> {
        private(set) var currentTarget: Target?

        init() {}

        /// Updates the active snap target, firing `SnapHaptics.tick()` only when transitioning onto a new target.
        mutating func update(_ target: Target?) {
            defer { currentTarget = target }
            guard let target, target != currentTarget else { return }
            SnapHaptics.tick()
        }

        /// Clears the tracked target when a drag or gesture ends so the next interaction starts fresh.
        mutating func reset() {
            currentTarget = nil
        }
    }
}

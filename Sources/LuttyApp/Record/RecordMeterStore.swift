import Combine
import Foundation
import LuttyCore
import Observation

/// High-frequency live audio meter readings, ballistics, recording timer, and disk-headroom telemetry
/// isolated from `RecordWorkspace.objectWillChange`.
///
/// Audio capture callbacks deliver at 20 Hz per stream (up to 40–80 writes/sec across microphone and
/// system audio), recording ticks update `elapsed` at 1 Hz, and disk telemetry refreshes every 2 s.
/// Keeping these properties on an `@Observable` store restricts SwiftUI redraws to the exact meter
/// and timer views reading them instead of invalidating every `RecordWorkspace` observer,
/// `MediaSelector.RecordChanges`, and `Workspace` view.
@MainActor @Observable
final class RecordMeterStore {
    var micLevel: RecordAudioMeterReading?
    var micMeterBallistics = RecordAudioMeterBallistics()
    var systemAudioLevel: RecordAudioMeterReading?
    var systemAudioMeterBallistics = RecordAudioMeterBallistics()
    var elapsed: TimeInterval = 0
    var freeBytes: Int64?
    var observedBytesPerMinute: Double?

    func ingestMicLevel(_ reading: RecordAudioMeterReading, elapsedSeconds: TimeInterval?) {
        micLevel = reading
        micMeterBallistics.ingest(reading, elapsedSeconds: elapsedSeconds)
    }

    func ingestSystemAudioLevel(_ reading: RecordAudioMeterReading, elapsedSeconds: TimeInterval?) {
        systemAudioLevel = reading
        systemAudioMeterBallistics.ingest(reading, elapsedSeconds: elapsedSeconds)
    }

    func clearMicLevel() {
        if micLevel != nil {
            micLevel = nil
        }
    }

    func resetMicMeter() {
        if micLevel != nil {
            micLevel = nil
        }
        micMeterBallistics.reset()
    }

    func resetSystemAudioMeter() {
        if systemAudioLevel != nil {
            systemAudioLevel = nil
        }
        systemAudioMeterBallistics.reset()
    }
}

/// Property wrapper preserving `RecordWorkspace.$elapsed` source compatibility for legacy Combine
/// subscribers (such as `WorkspaceComposite.recordLiveTrayObserver`) without broadcasting 1 Hz
/// `RecordWorkspace.objectWillChange` or `Workspace.objectWillChange` storms.
///
/// SwiftUI views reading `record.elapsed` or `record.elapsedText` automatically observe
/// `RecordMeterStore.elapsed` via Swift Observation.
@propertyWrapper
struct RecordMeterElapsedForwarding {
    private let store: RecordMeterStore
    let projectedValue: AnyPublisher<TimeInterval, Never> = Empty(completeImmediately: false).eraseToAnyPublisher()

    init(store: RecordMeterStore) {
        self.store = store
    }

    @MainActor
    var wrappedValue: TimeInterval {
        get { store.elapsed }
        nonmutating set {
            if store.elapsed != newValue {
                store.elapsed = newValue
            }
        }
    }
}

import Foundation
import LuttyCore
import Observation
import LuttyRecord
import LuttyDesignSystem

/// High-frequency live audio meter readings, ballistics, recording timer, and disk-headroom telemetry
/// isolated from `RecordWorkspace.objectWillChange`.
///
/// Audio capture callbacks deliver at 20 Hz per stream (up to 40–80 writes/sec across microphone and
/// system audio), recording ticks update `elapsed` at 1 Hz, and disk telemetry refreshes every 2 s.
/// Keeping these properties on an `@Observable` store restricts SwiftUI redraws to the exact meter
/// and timer views reading them instead of invalidating every `RecordWorkspace` observer,
/// `MediaSelector.RecordChanges`, and `Workspace` view.
@MainActor @Observable
package final class RecordMeterStore {
    package var micLevel: RecordAudioMeterReading?
    package var micMeterBallistics = RecordAudioMeterBallistics()
    package var systemAudioLevel: RecordAudioMeterReading?
    package var systemAudioMeterBallistics = RecordAudioMeterBallistics()
    package var elapsed: TimeInterval = 0
    package var freeBytes: Int64?
    package var observedBytesPerMinute: Double?

    package func ingestMicLevel(_ reading: RecordAudioMeterReading, elapsedSeconds: TimeInterval?) {
        micLevel = reading
        micMeterBallistics.ingest(reading, elapsedSeconds: elapsedSeconds)
    }

    package func ingestSystemAudioLevel(_ reading: RecordAudioMeterReading, elapsedSeconds: TimeInterval?) {
        systemAudioLevel = reading
        systemAudioMeterBallistics.ingest(reading, elapsedSeconds: elapsedSeconds)
    }

    package func clearMicLevel() {
        if micLevel != nil {
            micLevel = nil
        }
    }

    package func resetMicMeter() {
        if micLevel != nil {
            micLevel = nil
        }
        micMeterBallistics.reset()
    }

    package func resetSystemAudioMeter() {
        if systemAudioLevel != nil {
            systemAudioLevel = nil
        }
        systemAudioMeterBallistics.reset()
    }

    package init() {}
}

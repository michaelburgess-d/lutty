import LuttyRecord
import LuttyRecordCaptureUI
import SwiftUI

/// What Record will use, for the menu bar: the screen, the microphone, the folder and the time or space left.
///
/// It reads the saved setup, so opening the menu never starts Record, a camera or a microphone.
struct MenuBarRecordSetup: View {
    /// Nil until Record has been opened.
    let record: RecordWorkspace?
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var freeSpace = FreeSpace()

    @MainActor
    private final class FreeSpace: ObservableObject {
        @Published var text: String?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            line("display", "Screen", screen)
            HStack(spacing: 6) {
                line("mic", "Microphone", microphone)
                if let record, record.microphoneID != nil { MenuBarMicrophoneActivity(meters: record.meters) }
            }
            line("folder", "Saves to", [folder.lastPathComponent, space].compactMap { $0 }.joined(separator: " · "))
        }
        .task(id: folder) {
            let folder = folder
            record?.lookForMissingScreen()
            freeSpace.text = await Task.detached { Self.space(at: folder) }.value
        }
    }

    private func line(_ symbol: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(value)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(LuttyTheme.captionFont)
        .foregroundStyle(LuttyTheme.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    private var screen: String {
        if let record {
            if let missing = record.missingScreenMessage { return missing }
            return record.screen == .none ? "No screen" : record.screenDisplayLabel
        }
        guard let saved = settings.record.screen, RecordScreenSelection(saved: saved) != .none else { return "No screen" }
        return RecordDevicePreferenceStore.recentScreens.first { $0.savedValue == saved }?.title ?? "Your last screen"
    }

    private var microphone: String {
        if let record {
            return record.missingDevices[.microphone]?.message ?? record.selectedMicrophone?.name ?? "No microphone"
        }
        guard let id = settings.record.microphone else { return "Default microphone" }
        if id == RecordPreferences.none { return "No microphone" }
        return RecordDevicePreferenceStore.deviceNames[id] ?? "Your last microphone"
    }

    private var space: String? {
        if record?.saveVolumeMissing == true { return Self.missingDisk }
        return record?.minutesLeftText ?? freeSpace.text
    }

    nonisolated private static let missingDisk = "disk isn’t connected"

    private var folder: URL {
        record?.sessionsFolder ?? settings.record.sessionsFolder.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? RecordWorkspace.defaultSessionsFolder
    }

    /// The folder may not exist until the first recording, so its nearest existing parent is asked.
    nonisolated private static func space(at folder: URL) -> String? {
        if RecordDiskSpace.isVolumeMissing(for: folder) { return missingDisk }
        guard let bytes = RecordDiskSpace.availableBytes(near: folder) else { return nil }
        return "\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)) free"
    }
}

/// Says whether the microphone hears anything, while Record is already listening to it.
private struct MenuBarMicrophoneActivity: View {
    let meters: RecordMeterStore

    var body: some View {
        if let level = meters.micLevel {
            let hears = level.rmsDBFS >= MutedSpeechDetector.speechLevelDBFS
            Text(hears ? "Hearing sound" : "Quiet")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(hears ? LuttyTheme.accent : LuttyTheme.secondary)
        }
    }
}

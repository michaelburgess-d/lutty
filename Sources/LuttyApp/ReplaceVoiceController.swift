import AppKit
import Foundation
import LuttyCore
import LuttyDesignSystem
import LuttyProject
import LuttyRecord
import UniformTypeIdentifiers

/// Drives the Audio › Replace Voice… sheet: selects a passage range, records a new microphone take into the
/// active project's folder or picks an existing audio file, auditions it in place without mutating the clip's
/// saved edit, and commits Keep as one Undo step.
@MainActor
final class ReplaceVoiceController: ObservableObject {
    enum SourceMode: String, CaseIterable, Hashable {
        case record
        case file

        var title: String {
            switch self {
            case .record: "Record Take"
            case .file: "Choose Sound File"
            }
        }

        var symbol: String {
            switch self {
            case .record: "mic"
            case .file: "doc.badge.plus"
            }
        }

        var detail: String {
            switch self {
            case .record: "Record a new voice take using a microphone. The microphone is never played through the speakers."
            case .file: "Use an existing audio file to replace the sound of the selected range."
            }
        }
    }

    @Published var isPresented = false
    @Published var sourceMode: SourceMode = .record
    @Published var rangeStart: Double = 0
    @Published var rangeEnd: Double = 0
    @Published var clipDuration: Double = 0
    @Published var microphones: [RecordCaptureDeviceDescriptor] = []
    @Published var selectedMicrophoneID: String?
    @Published var micPermission: RecordCaptureAuthorizationStatus = .notDetermined
    @Published var isRecording = false
    @Published var recordedSeconds: Double = 0
    @Published var livePeakDBFS: Float = RecordAudioLevelMeter.silenceFloorDBFS
    @Published var candidateURL: URL?
    @Published var candidateDuration: Double?
    @Published var candidateIsRecorded = false
    @Published var sourceStart: Double = 0
    @Published var gainDB: Double = 0
    @Published var isAuditioning = false
    @Published var errorMessage: String?

    private var editingID: UUID?
    private var unkeptRecordedFiles: [URL] = []
    private let recorder = VoiceTakeRecorder()
    private let discovery = SystemRecordCaptureDeviceDiscovery()
    private let authorizer = SystemRecordCapturePermissionAuthorizer()
    private let previewPlayer = PassagePreviewPlayer()
    private var probeTask: Task<Void, Never>?

    var rangeDuration: Double { max(0, rangeEnd - rangeStart) }

    var hasValidRange: Bool {
        rangeStart.isFinite && rangeEnd.isFinite && rangeStart >= 0
            && rangeEnd <= max(clipDuration, VoiceReplacement.minimumDurationSeconds)
            && rangeDuration >= VoiceReplacement.minimumDurationSeconds
    }

    var currentFit: VoiceReplacement.Fit? {
        guard let candidateDuration else { return nil }
        return VoiceReplacement.Fit.evaluate(
            takeDuration: candidateDuration,
            sourceStart: sourceStart,
            rangeDuration: rangeDuration
        )
    }

    var maxSourceStart: Double {
        guard let candidateDuration else { return 0 }
        return max(0, candidateDuration - VoiceReplacement.minimumDurationSeconds)
    }

    var canKeep: Bool {
        !isRecording && candidateURL != nil && candidateDuration != nil && hasValidRange
    }

    func open(workspace: Workspace, editing existing: VoiceReplacement? = nil) {
        if workspace.playing { workspace.stopTransport() }
        previewPlayer.stop(workspace: workspace, isActive: isAuditioning)
        probeTask?.cancel()
        isAuditioning = false
        isRecording = false
        recordedSeconds = 0
        livePeakDBFS = RecordAudioLevelMeter.silenceFloorDBFS
        errorMessage = nil
        unkeptRecordedFiles = []

        clipDuration = max(0, workspace.duration)
        refreshDevices()

        if let existing {
            editingID = existing.id
            rangeStart = min(max(0, existing.start), clipDuration)
            rangeEnd = min(max(rangeStart + VoiceReplacement.minimumDurationSeconds, existing.end), clipDuration)
            sourceMode = .file
            candidateURL = existing.sourceURL
            candidateDuration = nil
            candidateIsRecorded = false
            sourceStart = max(0, existing.sourceStart)
            gainDB = min(VoiceReplacement.gainRange.upperBound, max(VoiceReplacement.gainRange.lowerBound, existing.gainDB))
            probeCandidate(url: existing.sourceURL, workspace: workspace)
        } else {
            editingID = nil
            sourceMode = .record
            candidateURL = nil
            candidateDuration = nil
            candidateIsRecorded = false
            sourceStart = 0
            gainDB = 0
            applyDefaultRange(workspace: workspace)
        }

        isPresented = true
    }

    func refreshDevices() {
        microphones = discovery.devices(for: .microphone)
        micPermission = authorizer.authorizationStatus(for: .microphone)
        if let selected = selectedMicrophoneID, microphones.contains(where: { $0.id == selected }) {
            return
        }
        selectedMicrophoneID = discovery.defaultDevice(for: .microphone)?.id ?? microphones.first?.id
    }

    func setRange(_ pair: (Double, Double), workspace: Workspace) {
        (rangeStart, rangeEnd) = pair
        syncPreview(workspace: workspace)
    }

    func updateSourceStart(_ value: Double, workspace: Workspace) {
        sourceStart = min(max(0, value), maxSourceStart)
        syncPreview(workspace: workspace)
    }

    func updateGainDB(_ value: Double, workspace: Workspace) {
        gainDB = min(VoiceReplacement.gainRange.upperBound, max(VoiceReplacement.gainRange.lowerBound, value))
        syncPreview(workspace: workspace)
    }

    func chooseAudioFile(workspace: Workspace) {
        guard !isRecording else { return }
        stopAudition(workspace: workspace)
        guard let chosen = PassageRangeState.chooseFile(title: "Choose Replacement Sound File", types: [.audio]) else { return }
        discardUnkeptTakes()
        candidateURL = chosen; candidateDuration = nil; candidateIsRecorded = false; sourceStart = 0; errorMessage = nil
        probeCandidate(url: chosen, workspace: workspace)
    }

    func toggleRecording(workspace: Workspace) {
        if isRecording {
            stopRecording(workspace: workspace)
        } else {
            startRecording(workspace: workspace)
        }
    }

    private func startRecording(workspace: Workspace) {
        guard !isRecording else { return }
        stopAudition(workspace: workspace)
        workspace.voiceReplacementPreview = nil
        errorMessage = nil
        recordedSeconds = 0
        livePeakDBFS = RecordAudioLevelMeter.silenceFloorDBFS

        let destinationURL = makeTakeDestinationURL(workspace: workspace)
        let deviceID = selectedMicrophoneID
        isRecording = true

        Task { [weak self] in
            guard let self else { return }
            do {
                try await recorder.start(
                    deviceID: deviceID,
                    destinationURL: destinationURL,
                    onLevel: { [weak self] reading, elapsed in
                        Task { @MainActor [weak self] in
                            guard let self, self.isRecording else { return }
                            self.livePeakDBFS = reading.peakDBFS
                            self.recordedSeconds = elapsed
                        }
                    },
                    onInterrupt: { [weak self] detail in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            await self.recorder.cancel()
                            self.isRecording = false
                            self.livePeakDBFS = RecordAudioLevelMeter.silenceFloorDBFS
                            self.errorMessage = FailureText(
                                doing: "record a voice take",
                                unaffected: "Your clip’s sound wasn’t changed.",
                                reason: FailureText.plain(detail)
                            ).text
                        }
                    }
                )
                self.micPermission = self.authorizer.authorizationStatus(for: .microphone)
            } catch {
                self.isRecording = false
                self.micPermission = self.authorizer.authorizationStatus(for: .microphone)
                self.errorMessage = FailureText(
                    doing: "start recording",
                    unaffected: "Your clip’s sound wasn’t changed.",
                    error: error
                ).text
            }
        }
    }

    private func stopRecording(workspace: Workspace) {
        guard isRecording else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let take = try await recorder.finish()
                self.isRecording = false
                self.livePeakDBFS = RecordAudioLevelMeter.silenceFloorDBFS
                self.unkeptRecordedFiles.append(take.url)
                self.candidateURL = take.url
                self.candidateDuration = take.durationSeconds
                self.candidateIsRecorded = true
                self.sourceStart = 0
                self.errorMessage = nil
                self.syncPreview(workspace: workspace)
            } catch {
                self.isRecording = false
                self.livePeakDBFS = RecordAudioLevelMeter.silenceFloorDBFS
                self.errorMessage = FailureText(
                    doing: "finish recording",
                    unaffected: "Your clip’s sound wasn’t changed.",
                    error: error
                ).text
            }
        }
    }

    func toggleAudition(workspace: Workspace) {
        if isAuditioning { stopAudition(workspace: workspace); return }
        guard canKeep else { return }
        syncPreview(workspace: workspace)
        isAuditioning = true
        previewPlayer.start(workspace: workspace, start: rangeStart, end: rangeEnd, clipDuration: clipDuration) { [weak self] in
            self?.isAuditioning = false
        }
    }

    func stopAudition(workspace: Workspace) {
        previewPlayer.stop(workspace: workspace, isActive: isAuditioning)
        isAuditioning = false
    }

    func retry(workspace: Workspace) {
        stopAudition(workspace: workspace)
        workspace.voiceReplacementPreview = nil
        discardUnkeptTakes()
        candidateURL = nil
        candidateDuration = nil
        candidateIsRecorded = false
        sourceStart = 0
        recordedSeconds = 0
        errorMessage = nil
    }

    func keep(workspace: Workspace) {
        guard canKeep, let url = candidateURL else { return }
        stopAudition(workspace: workspace)
        let normalizedPath = LibraryPathKey.normalizedFilePath(url.path)
        let replacement = VoiceReplacement(
            id: editingID ?? UUID(),
            start: rangeStart,
            end: rangeEnd,
            sourcePath: normalizedPath,
            sourceStart: sourceStart,
            gainDB: gainDB
        )
        guard replacement.isValid else {
            errorMessage = FailureText(
                doing: "keep this voice replacement",
                unaffected: "Your clip’s sound wasn’t changed.",
                reason: "Choose a valid range and sound file."
            ).text
            return
        }
        unkeptRecordedFiles.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        discardUnkeptTakes()
        workspace.voiceReplacementPreview = nil
        var next = workspace.grade
        next.audio.setVoiceReplacement(replacement)
        workspace.edit("Replace Voice", scope: .audio, grade: next)
        isPresented = false
    }

    func cancel(workspace: Workspace) {
        stopAudition(workspace: workspace)
        probeTask?.cancel()
        if isRecording {
            isRecording = false
            Task { await recorder.cancel() }
        }
        workspace.voiceReplacementPreview = nil
        discardUnkeptTakes()
        isPresented = false
    }

    func dismissError() {
        errorMessage = nil
    }

    private func applyDefaultRange(workspace: Workspace) {
        (rangeStart, rangeEnd) = PassageRangeState.defaultRange(
            workspace: workspace, clipDuration: clipDuration, minDuration: VoiceReplacement.minimumDurationSeconds
        )
    }

    private func probeCandidate(url: URL, workspace: Workspace) {
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let duration = try await VoiceReplacementMixer.probeAudioDuration(of: url)
                guard !Task.isCancelled else { return }
                self.candidateDuration = duration
                self.sourceStart = min(self.sourceStart, self.maxSourceStart)
                self.errorMessage = nil
                self.syncPreview(workspace: workspace)
            } catch {
                guard !Task.isCancelled else { return }
                self.candidateURL = nil
                self.candidateDuration = nil
                workspace.voiceReplacementPreview = nil
                self.errorMessage = FailureText(
                    doing: "read that sound file",
                    unaffected: "Your clip’s sound wasn’t changed.",
                    error: error
                ).text
            }
        }
    }

    private func syncPreview(workspace: Workspace) {
        guard let url = candidateURL, candidateDuration != nil, hasValidRange else {
            workspace.voiceReplacementPreview = nil
            return
        }
        let candidate = VoiceReplacement(
            id: editingID ?? UUID(),
            start: rangeStart,
            end: rangeEnd,
            sourcePath: LibraryPathKey.normalizedFilePath(url.path),
            sourceStart: sourceStart,
            gainDB: gainDB
        )
        workspace.voiceReplacementPreview = candidate.isValid ? candidate : nil
    }

    private func makeTakeDestinationURL(workspace: Workspace) -> URL {
        let baseDirectory = workspace.activeProject?.packageURL ?? FileManager.default.temporaryDirectory
        let takesDirectory = baseDirectory
            .appending(path: ProjectPackageLayout.takesDirectoryName, directoryHint: .isDirectory)
            .appending(path: "voice", directoryHint: .isDirectory)
        let stamp = Self.timestampSlug()
        let suffix = String(UUID().uuidString.prefix(6)).lowercased()
        return takesDirectory.appending(path: "voice-\(stamp)-\(suffix).wav")
    }

    private func discardUnkeptTakes() {
        for url in unkeptRecordedFiles {
            try? FileManager.default.removeItem(at: url)
        }
        unkeptRecordedFiles.removeAll()
    }

    private static func timestampSlug() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}

// MARK: - Workspace Voice Replacement Actions

extension Workspace {
    /// Voice replacements on the currently open clip whose audio files are missing or unreadable.
    var missingVoiceReplacements: [VoiceReplacement] {
        VoiceReplacementMixer.missingFiles(in: grade.audio.voiceReplacements)
    }

    /// Prompts for a replacement audio file to relink a missing voice replacement on the open clip.
    func relinkVoiceReplacement(id: UUID) {
        guard let existing = grade.audio.voiceReplacements.first(where: { $0.id == id }),
              let chosen = PassageRangeState.chooseFile(title: "Relink \(existing.sourceFileName)", types: [.audio]) else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await VoiceReplacementMixer.probeAudioDuration(of: chosen)
                guard let currentIndex = self.grade.audio.voiceReplacements.firstIndex(where: { $0.id == id }) else { return }
                var next = self.grade
                next.audio.voiceReplacements[currentIndex].sourcePath = LibraryPathKey.normalizedFilePath(chosen.path)
                self.edit("Relink Replacement Voice", scope: .audio, grade: next)
                self.succeeded(doing: "relink the replacement voice file")
            } catch {
                self.report(error, doing: "relink the replacement voice file", unaffected: "Your clip’s edits weren’t changed.")
            }
        }
    }

    /// Removes one voice replacement from the open clip in a single Undo step.
    func removeVoiceReplacement(id: UUID) {
        var next = grade
        guard next.audio.removeVoiceReplacement(id: id) else { return }
        edit("Remove Voice Replacement", scope: .audio, grade: next)
    }

    /// Removes every voice replacement from the open clip in a single Undo step.
    func clearVoiceReplacements() {
        guard grade.audio.hasVoiceReplacements else { return }
        var next = grade
        next.audio.clearVoiceReplacements()
        edit("Clear Voice Replacements", scope: .audio, grade: next)
    }

    /// Blocks video export when any clip in the current export scope references a missing replacement voice file.
    var exportVoiceReplacementBlocker: (message: String, detail: String, sectionID: String)? {
        missingReplacementBlocker(singular: "Replacement voice file", plural: "replacement voice files",
                                  sectionTitle: "Audio › Replace Voice", sectionID: "audio.replaceVoice", skipStills: true) { url in
            let audio = url == selection ? grade.audio : librarySlice.edits[LibraryPathKey.normalizedFilePath(url.path)]?.audio
            guard let audio, !audio.removed, !audio.voiceReplacements.isEmpty else { return [] }
            return VoiceReplacementMixer.missingFiles(in: audio.voiceReplacements).map(\.sourceFileName)
        }
    }
}

import AppKit
import Foundation
import LuttyCore
import LuttyDesignSystem
import LuttyProject
import LuttyRecord
import UniformTypeIdentifiers

/// Drives the Audio › Replace Voice… sheet: selects a passage range, records a new microphone take into the
/// active project's package or picks an existing audio file, auditions it in place without mutating the clip's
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
    @Published var isValidating = false
    @Published var errorMessage: String?

    private var editingID: UUID?
    private var openedClip: URL?
    private var unkeptRecordedFiles: [URL] = []
    private let recorder = VoiceTakeRecorder()
    private let discovery = SystemRecordCaptureDeviceDiscovery()
    private let authorizer = SystemRecordCapturePermissionAuthorizer()
    private let previewPlayer = PassagePreviewPlayer()
    private var probeTask: Task<Void, Never>?
    private var recordingTask: Task<Void, Never>?
    private var isStoppingRecording = false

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
        !isRecording && !isValidating && candidateURL != nil && candidateDuration != nil && hasValidRange
    }

    func open(workspace: Workspace, editing existing: VoiceReplacement? = nil) {
        if workspace.playing { workspace.stopTransport() }
        previewPlayer.stop(workspace: workspace, isActive: isAuditioning)
        probeTask?.cancel()
        recordingTask?.cancel()
        isAuditioning = false
        isRecording = false
        isStoppingRecording = false
        isValidating = false
        recordedSeconds = 0
        livePeakDBFS = RecordAudioLevelMeter.silenceFloorDBFS
        errorMessage = nil
        unkeptRecordedFiles = []

        openedClip = workspace.selection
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
            validateCandidate(url: existing.sourceURL, workspace: workspace, commit: false)
        } else {
            editingID = nil
            sourceMode = workspace.activeProject != nil ? .record : .file
            candidateURL = nil
            candidateDuration = nil
            candidateIsRecorded = false
            sourceStart = 0
            gainDB = 0
            (rangeStart, rangeEnd) = PassageRangeState.defaultRange(
                workspace: workspace, clipDuration: clipDuration, minDuration: VoiceReplacement.minimumDurationSeconds
            )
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
        candidateURL = chosen
        candidateDuration = nil
        candidateIsRecorded = false
        sourceStart = 0
        errorMessage = nil
        validateCandidate(url: chosen, workspace: workspace, commit: false)
    }

    func toggleRecording(workspace: Workspace) {
        if isRecording {
            stopRecording(workspace: workspace)
        } else {
            startRecording(workspace: workspace)
        }
    }

    private func startRecording(workspace: Workspace) {
        guard !isRecording, !isStoppingRecording else { return }
        guard let destinationURL = makeTakeDestinationURL(workspace: workspace) else {
            errorMessage = FailureText(
                doing: "start recording",
                unaffected: "Your clip’s sound wasn’t changed.",
                reason: "Open or save a project first so recorded takes can be saved inside it."
            ).text
            return
        }
        stopAudition(workspace: workspace)
        workspace.voiceReplacementPreview = nil
        errorMessage = nil
        recordedSeconds = 0
        livePeakDBFS = RecordAudioLevelMeter.silenceFloorDBFS

        let deviceID = selectedMicrophoneID
        isRecording = true
        workspace.isRecordingVoiceTake = true
        workspace.stopVoiceTakeForClose = { [weak self, weak workspace] in
            guard let self, let workspace else { return }
            await self.stopForProjectClose(workspace: workspace)
        }

        recordingTask?.cancel()
        recordingTask = Task { [weak self, weak workspace] in
            guard let self, let workspace else { return }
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
                    onInterrupt: { [weak self, weak workspace] _ in
                        Task { @MainActor [weak self, weak workspace] in
                            // Keeps what was recorded. The take says why it ended.
                            guard let self, let workspace else { return }
                            self.stopRecording(workspace: workspace)
                        }
                    }
                )
                guard !Task.isCancelled, self.isPresented, self.isRecording else {
                    await self.recorder.cancel()
                    self.clearRecordingState(workspace: workspace)
                    return
                }
                self.micPermission = self.authorizer.authorizationStatus(for: .microphone)
            } catch is CancellationError {
                await self.recorder.cancel()
                self.clearRecordingState(workspace: workspace)
            } catch {
                await self.recorder.cancel()
                self.clearRecordingState(workspace: workspace)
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
        guard isRecording, !isStoppingRecording else { return }
        isStoppingRecording = true
        recordingTask?.cancel()
        recordingTask = Task { [weak self, weak workspace] in
            guard let self, let workspace else { return }
            defer { self.isStoppingRecording = false }
            do {
                let take = try await recorder.finish()
                self.clearRecordingState(workspace: workspace)
                guard !Task.isCancelled, self.isPresented else {
                    try? FileManager.default.removeItem(at: take.url)
                    return
                }
                self.unkeptRecordedFiles.append(take.url)
                self.candidateURL = take.url
                self.candidateDuration = take.durationSeconds
                self.candidateIsRecorded = true
                self.sourceStart = 0
                self.errorMessage = take.interruption.map {
                    FailureText(
                        doing: "finish recording",
                        unaffected: "You still have everything recorded until then. Listen to it, then keep it or try again.",
                        reason: FailureText.plain($0)
                    ).text
                }
                self.syncPreview(workspace: workspace)
            } catch is CancellationError {
                await self.recorder.cancel()
                self.clearRecordingState(workspace: workspace)
            } catch {
                await self.recorder.cancel()
                self.clearRecordingState(workspace: workspace)
                self.errorMessage = FailureText(
                    doing: "finish recording",
                    unaffected: "Your clip’s sound wasn’t changed.",
                    error: error
                ).text
            }
        }
    }

    private func stopForProjectClose(workspace: Workspace) async {
        recordingTask?.cancel()
        await recorder.cancel()
        clearRecordingState(workspace: workspace)
        discardUnkeptTakes()
        workspace.voiceReplacementPreview = nil
        isPresented = false
    }

    private func clearRecordingState(workspace: Workspace?) {
        isRecording = false
        isStoppingRecording = false
        livePeakDBFS = RecordAudioLevelMeter.silenceFloorDBFS
        workspace?.isRecordingVoiceTake = false
        workspace?.stopVoiceTakeForClose = nil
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
        validateCandidate(url: url, workspace: workspace, commit: true)
    }

    func cancel(workspace: Workspace) {
        stopAudition(workspace: workspace)
        probeTask?.cancel()
        recordingTask?.cancel()
        let needsRecorderStop = isRecording || isStoppingRecording || recorder.isRecording
        clearRecordingState(workspace: workspace)
        if needsRecorderStop {
            Task { await recorder.cancel() }
        }
        workspace.voiceReplacementPreview = nil
        discardUnkeptTakes()
        isPresented = false
    }

    func dismissError() {
        errorMessage = nil
    }

    private func validateCandidate(url: URL, workspace: Workspace, commit: Bool) {
        guard let clipURL = openedClip else { return }
        let timeline = workspace.grade.timeline
        let reqStart = rangeStart
        let reqEnd = rangeEnd
        let reqOffset = sourceStart
        let reqGain = gainDB
        let id = editingID ?? UUID()
        let packageURL = workspace.activeProject?.packageURL
        isValidating = true
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isValidating = false }
            do {
                let candidate = VoiceReplacement(
                    id: id,
                    start: reqStart,
                    end: reqEnd,
                    sourcePath: LibraryPathKey.normalizedFilePath(url.path),
                    sourceStart: reqOffset,
                    gainDB: reqGain
                )
                let durations = try await VoiceReplacementMixer.validate(
                    [candidate], forClip: clipURL, timeline: timeline, audioRemoved: false, startsInSource: true
                )
                guard !Task.isCancelled, workspace.selection == clipURL else { return }
                let duration = durations[candidate.id]
                if commit {
                    let storedURL: URL
                    if let packageURL {
                        storedURL = try VoiceReplacementMixer.copyIntoProject(url, packageURL: packageURL)
                    } else {
                        storedURL = url
                    }
                    let finalReplacement = VoiceReplacement(
                        id: id,
                        start: reqStart,
                        end: reqEnd,
                        sourcePath: LibraryPathKey.normalizedFilePath(storedURL.path),
                        sourceStart: reqOffset,
                        gainDB: reqGain
                    )
                    self.unkeptRecordedFiles.removeAll { $0.standardizedFileURL == storedURL.standardizedFileURL }
                    self.discardUnkeptTakes()
                    workspace.voiceReplacementPreview = nil
                    var next = workspace.grade
                    next.audio.setVoiceReplacement(finalReplacement)
                    workspace.edit("Replace Voice", scope: .audio, grade: next)
                    self.isPresented = false
                } else {
                    self.candidateDuration = duration
                    self.sourceStart = min(self.sourceStart, self.maxSourceStart)
                    self.errorMessage = nil
                    self.syncPreview(workspace: workspace)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                if !commit {
                    self.candidateURL = nil
                    self.candidateDuration = nil
                    workspace.voiceReplacementPreview = nil
                }
                self.errorMessage = FailureText(
                    doing: commit ? "keep this voice replacement" : "use that sound file",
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

    private func makeTakeDestinationURL(workspace: Workspace) -> URL? {
        guard let packageURL = workspace.activeProject?.packageURL else { return nil }
        let takesDirectory = packageURL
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

    /// Prompts for a replacement audio file to relink a missing voice replacement on the open clip,
    /// updating undo history, virtual copies, and any other clips referencing the same missing take.
    func relinkVoiceReplacement(id: UUID) {
        guard let selectedClip = selection,
              let existing = grade.audio.voiceReplacements.first(where: { $0.id == id }),
              let chosen = PassageRangeState.chooseFile(title: "Relink \(existing.sourceFileName)", types: [.audio]) else { return }
        let timeline = grade.timeline
        let oldKey = LibraryPathKey.normalizedFilePath(existing.sourcePath)
        let packageURL = activeProject?.packageURL
        Task { [weak self] in
            guard let self else { return }
            do {
                var candidate = existing
                candidate.sourcePath = LibraryPathKey.normalizedFilePath(chosen.path)
                _ = try await VoiceReplacementMixer.validate(
                    [candidate], forClip: selectedClip, timeline: timeline, audioRemoved: false
                )
                guard self.selection == selectedClip,
                      let currentIndex = self.grade.audio.voiceReplacements.firstIndex(where: { $0.id == id }) else { return }
                let storedURL = try packageURL.map { try VoiceReplacementMixer.copyIntoProject(chosen, packageURL: $0) } ?? chosen
                let newPath = LibraryPathKey.normalizedFilePath(storedURL.path)
                let remap: (String) -> String? = { LibraryPathKey.normalizedFilePath($0) == oldKey ? newPath : nil }

                var next = self.grade
                next.audio.voiceReplacements[currentIndex].sourcePath = newPath
                next.audio.voiceReplacements = next.audio.voiceReplacements.movingReferences(remap)
                // Follow the relinked take across undo steps, virtual copies, and other clips in the project. The steps
                // follow it too, so the relink isn't one of them.
                let wasApplying = self.applyingEditHistory
                self.applyingEditHistory = true
                self.grade = next
                self.applyingEditHistory = wasApplying
                self.editHistory.moveReferences(from: URL(fileURLWithPath: oldKey), to: URL(fileURLWithPath: newPath))
                let pathRemap = ProjectPathRemap(files: [oldKey: newPath])
                for (url, decision) in self.decisions where url != selectedClip {
                    let moved = decision.movingReferences(remap)
                    if moved.audio != decision.audio { self.decisions[url] = moved }
                }
                var updatedLibrary = false
                for (path, savedEdit) in self.librarySlice.edits {
                    guard let moved = try? pathRemap.updated(savedEdit) else { continue }
                    self.librarySlice.edits[path] = moved
                    self.pendingLibraryMutations.setEdit(moved, forFilePath: path)
                    updatedLibrary = true
                }
                for (copy, saved) in self.projectSession.deletedVirtualCopies {
                    guard let moved = try? pathRemap.updated(saved.edit) else { continue }
                    self.projectSession.deletedVirtualCopies[copy]?.edit = moved
                }
                if updatedLibrary { self.scheduleLibraryWrite() }

                self.succeeded(doing: "relink the replacement voice file")
            } catch {
                guard self.selection == selectedClip else { return }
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

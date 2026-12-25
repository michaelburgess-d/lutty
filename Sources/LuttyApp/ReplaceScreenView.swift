import AppKit
import Foundation
import LuttyCore
import LuttyDesignSystem
import LuttyProject
import SwiftUI
import UniformTypeIdentifiers

/// Drives the Replace Screen sheet: chooses a passage range and replacement video file, previews it in place
/// without mutating the clip's saved edit, shows length/proportion notices, and commits Keep in one Undo step.
@MainActor
final class ReplaceScreenController: ObservableObject {
    @Published var isPresented = false
    @Published var rangeStart: Double = 0
    @Published var rangeEnd: Double = 0
    @Published var clipDuration: Double = 0
    @Published var clipSize: CGSize = .zero
    @Published var candidateURL: URL?
    @Published var candidateInfo: PictureReplacement.SourceInfo?
    @Published var sourceStart: Double = 0
    @Published var isPreviewing = false
    @Published var errorMessage: String?

    private var editingID: UUID?
    private var previewTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?

    var rangeDuration: Double { max(0, rangeEnd - rangeStart) }

    var hasValidRange: Bool {
        rangeStart.isFinite && rangeEnd.isFinite && rangeStart >= 0
            && rangeEnd <= max(clipDuration, PictureReplacement.minimumDurationSeconds)
            && rangeDuration >= PictureReplacement.minimumDurationSeconds
    }

    var currentFit: PictureReplacement.Fit? {
        guard let info = candidateInfo else { return nil }
        return PictureReplacement.Fit.evaluate(
            sourceDuration: info.durationSeconds,
            sourceStart: sourceStart,
            rangeDuration: rangeDuration,
            sourceSize: info.size,
            clipSize: clipSize
        )
    }

    var maxSourceStart: Double {
        guard let info = candidateInfo else { return 0 }
        return max(0, info.durationSeconds - PictureReplacement.minimumDurationSeconds)
    }

    var canKeep: Bool {
        candidateURL != nil && candidateInfo != nil && hasValidRange
    }

    func open(workspace: Workspace, editing existing: PictureReplacement? = nil) {
        if workspace.playing { workspace.stopTransport() }
        previewTask?.cancel()
        probeTask?.cancel()
        isPreviewing = false
        errorMessage = nil
        clipDuration = max(0, workspace.duration)
        clipSize = .zero

        if let selection = workspace.selection {
            Task { [weak self] in
                guard let info = try? await PictureReplacementRenderer.probeVideo(of: selection) else { return }
                self?.clipSize = info.size
            }
        }

        if let existing {
            editingID = existing.id
            rangeStart = min(max(0, existing.start), clipDuration)
            rangeEnd = min(max(rangeStart + PictureReplacement.minimumDurationSeconds, existing.end), clipDuration)
            candidateURL = existing.sourceURL
            candidateInfo = nil
            sourceStart = max(0, existing.sourceStart)
            probeCandidate(url: existing.sourceURL, workspace: workspace)
        } else {
            editingID = nil
            candidateURL = nil
            candidateInfo = nil
            sourceStart = 0
            applyDefaultRange(workspace: workspace)
        }
        isPresented = true
    }

    func useSelectedShot(workspace: Workspace) {
        guard let selectedID = workspace.selectedTimelineSegment,
              let segment = workspace.timelineSegments.first(where: { $0.id == selectedID && !$0.isGap }),
              segment.end - segment.start >= PictureReplacement.minimumDurationSeconds else { return }
        rangeStart = segment.start
        rangeEnd = min(clipDuration, segment.end)
        syncPreview(workspace: workspace)
    }

    func setStartToPlayhead(workspace: Workspace) {
        let clamped = min(max(0, workspace.playhead), max(0, clipDuration - PictureReplacement.minimumDurationSeconds))
        rangeStart = clamped
        if rangeEnd < rangeStart + PictureReplacement.minimumDurationSeconds {
            rangeEnd = min(clipDuration, rangeStart + PictureReplacement.minimumDurationSeconds)
        }
        syncPreview(workspace: workspace)
    }

    func setEndToPlayhead(workspace: Workspace) {
        let clamped = min(max(PictureReplacement.minimumDurationSeconds, workspace.playhead), clipDuration)
        rangeEnd = clamped
        if rangeStart > rangeEnd - PictureReplacement.minimumDurationSeconds {
            rangeStart = max(0, rangeEnd - PictureReplacement.minimumDurationSeconds)
        }
        syncPreview(workspace: workspace)
    }

    func updateRangeStart(_ value: Double, workspace: Workspace) {
        let maxStart = max(0, clipDuration - PictureReplacement.minimumDurationSeconds)
        rangeStart = min(max(0, value), maxStart)
        if rangeEnd < rangeStart + PictureReplacement.minimumDurationSeconds {
            rangeEnd = min(clipDuration, rangeStart + PictureReplacement.minimumDurationSeconds)
        }
        syncPreview(workspace: workspace)
    }

    func updateRangeEnd(_ value: Double, workspace: Workspace) {
        let minEnd = min(clipDuration, PictureReplacement.minimumDurationSeconds)
        rangeEnd = min(max(minEnd, value), clipDuration)
        if rangeStart > rangeEnd - PictureReplacement.minimumDurationSeconds {
            rangeStart = max(0, rangeEnd - PictureReplacement.minimumDurationSeconds)
        }
        syncPreview(workspace: workspace)
    }

    func updateSourceStart(_ value: Double, workspace: Workspace) {
        sourceStart = min(max(0, value), maxSourceStart)
        syncPreview(workspace: workspace)
    }

    func chooseVideoFile(workspace: Workspace) {
        stopPreview(workspace: workspace)
        let panel = NSOpenPanel()
        panel.title = "Choose Replacement Video File"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.movie, .video]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let chosen = url.standardizedFileURL
        candidateURL = chosen
        candidateInfo = nil
        sourceStart = 0
        errorMessage = nil
        probeCandidate(url: chosen, workspace: workspace)
    }

    func togglePreview(workspace: Workspace) {
        if isPreviewing {
            stopPreview(workspace: workspace)
            return
        }
        guard canKeep else { return }
        syncPreview(workspace: workspace)
        let preRoll = max(0, rangeStart - 1.0)
        let postRoll = min(clipDuration, rangeEnd + 0.5)
        if workspace.playing { workspace.stopTransport() }
        workspace.scrub(to: preRoll, precise: true)
        workspace.togglePlayback()
        isPreviewing = true
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                if !workspace.playing || workspace.playhead >= postRoll {
                    if workspace.playing { workspace.stopTransport() }
                    self.isPreviewing = false
                    return
                }
            }
        }
    }

    func stopPreview(workspace: Workspace) {
        previewTask?.cancel()
        previewTask = nil
        if isPreviewing {
            isPreviewing = false
            if workspace.playing { workspace.stopTransport() }
        }
    }

    func keep(workspace: Workspace) {
        guard canKeep, let url = candidateURL else { return }
        stopPreview(workspace: workspace)
        let replacement = PictureReplacement(
            id: editingID ?? UUID(),
            start: rangeStart,
            end: rangeEnd,
            sourcePath: LibraryPathKey.normalizedFilePath(url.path),
            sourceStart: sourceStart
        )
        guard replacement.isValid else {
            errorMessage = FailureText(
                doing: "keep this screen replacement",
                unaffected: "Your clip’s picture wasn’t changed.",
                reason: "Choose a valid range and video file."
            ).text
            return
        }
        workspace.pictureReplacementPreview = nil
        var next = workspace.grade
        next.setPictureReplacement(replacement)
        workspace.edit("Replace Screen", scope: .timeline, grade: next)
        isPresented = false
    }

    func cancel(workspace: Workspace) {
        stopPreview(workspace: workspace)
        probeTask?.cancel()
        workspace.pictureReplacementPreview = nil
        isPresented = false
    }

    func dismissError() {
        errorMessage = nil
    }

    private func applyDefaultRange(workspace: Workspace) {
        if let selectedID = workspace.selectedTimelineSegment,
           let segment = workspace.timelineSegments.first(where: { $0.id == selectedID && !$0.isGap }),
           segment.end - segment.start >= PictureReplacement.minimumDurationSeconds {
            rangeStart = max(0, segment.start)
            rangeEnd = min(clipDuration, segment.end)
            return
        }
        let maxStart = max(0, clipDuration - PictureReplacement.minimumDurationSeconds)
        let start = min(max(0, workspace.playhead), maxStart)
        let preferredEnd = min(clipDuration, start + min(3.0, clipDuration))
        if preferredEnd - start >= PictureReplacement.minimumDurationSeconds {
            rangeStart = start
            rangeEnd = preferredEnd
        } else {
            rangeStart = max(0, clipDuration - min(3.0, clipDuration))
            rangeEnd = clipDuration
        }
    }

    private func probeCandidate(url: URL, workspace: Workspace) {
        probeTask?.cancel()
        probeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let info = try await PictureReplacementRenderer.probeVideo(of: url)
                guard !Task.isCancelled else { return }
                self.candidateInfo = info
                self.sourceStart = min(self.sourceStart, self.maxSourceStart)
                self.errorMessage = nil
                self.syncPreview(workspace: workspace)
                if workspace.playhead < self.rangeStart || workspace.playhead >= self.rangeEnd {
                    workspace.scrub(to: self.rangeStart, precise: true)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.candidateURL = nil
                self.candidateInfo = nil
                workspace.pictureReplacementPreview = nil
                self.errorMessage = FailureText(
                    doing: "read that video file",
                    unaffected: "Your clip’s picture wasn’t changed.",
                    error: error
                ).text
            }
        }
    }

    private func syncPreview(workspace: Workspace) {
        guard let url = candidateURL, candidateInfo != nil, hasValidRange else {
            workspace.pictureReplacementPreview = nil
            return
        }
        let candidate = PictureReplacement(
            id: editingID ?? UUID(),
            start: rangeStart,
            end: rangeEnd,
            sourcePath: LibraryPathKey.normalizedFilePath(url.path),
            sourceStart: sourceStart
        )
        workspace.pictureReplacementPreview = candidate.isValid ? candidate : nil
    }
}

/// Sheet for Replace Screen…: choose a passage range and replacement video file, see it in the preview,
/// check length and proportion notices, and Keep or Cancel.
struct ReplaceScreenSheet: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var controller: ReplaceScreenController

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(16)
            LuttyDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let error = controller.errorMessage {
                        LuttyBanner(
                            severity: .error,
                            message: error,
                            dismissal: .dismiss { controller.dismissError() }
                        )
                    }
                    rangeSection
                    sourceSection
                    if controller.candidateURL != nil {
                        reviewSection
                    }
                }
                .padding(16)
            }
            LuttyDivider()
            footer
                .padding(16)
        }
        .luttyFormControls()
        .frame(minWidth: 500, idealWidth: 560, minHeight: 380, idealHeight: 460)
        .background(LuttyTheme.inspector)
        .foregroundStyle(LuttyTheme.primary)
        .onDisappear {
            if controller.isPresented {
                controller.cancel(workspace: workspace)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Replace Screen")
                    .font(LuttyTheme.sectionFont)
                    .accessibilityAddTraits(.isHeader)
                Text("Replace the picture of one passage with another video. The clip’s sound and length stay unchanged.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            LuttyCloseButton(label: "Close", detail: "Close without changing the clip’s picture.") {
                controller.cancel(workspace: workspace)
            }
        }
    }

    private var rangeSection: some View {
        let clipMax = max(controller.clipDuration, PictureReplacement.minimumDurationSeconds)
        let hasSelectedShot = workspace.selectedTimelineSegment.flatMap { id in
            workspace.timelineSegments.first { $0.id == id && !$0.isGap }
        } != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Passage")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 4)
                Text("\(Self.formatTime(controller.rangeStart)) – \(Self.formatTime(controller.rangeEnd)) (\(PictureReplacement.LengthFit.formatSeconds(controller.rangeDuration)))")
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
            }

            LuttySlider(
                title: "Start",
                value: Binding(get: { controller.rangeStart }, set: { controller.updateRangeStart($0, workspace: workspace) }),
                range: 0...max(0, clipMax - PictureReplacement.minimumDurationSeconds),
                step: 0.05,
                readout: Self.formatTime(controller.rangeStart),
                accessibilityTitle: "Passage start"
            )

            LuttySlider(
                title: "End",
                value: Binding(get: { controller.rangeEnd }, set: { controller.updateRangeEnd($0, workspace: workspace) }),
                range: PictureReplacement.minimumDurationSeconds...clipMax,
                step: 0.05,
                readout: Self.formatTime(controller.rangeEnd),
                accessibilityTitle: "Passage end"
            )

            HStack(spacing: 8) {
                Button("Start at Playhead") { controller.setStartToPlayhead(workspace: workspace) }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .accessibilityLabel("Set passage start to playhead")
                    .optionTooltip("Start at Playhead", detail: "Sets the passage start to the current playhead time.")

                Button("End at Playhead") { controller.setEndToPlayhead(workspace: workspace) }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .accessibilityLabel("Set passage end to playhead")
                    .optionTooltip("End at Playhead", detail: "Sets the passage end to the current playhead time.")

                if hasSelectedShot {
                    Button("Use Selected Shot") { controller.useSelectedShot(workspace: workspace) }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .accessibilityLabel("Use selected shot range")
                        .optionTooltip("Use Selected Shot", detail: "Sets the passage to the selected timeline shot.")
                }
            }
        }
        .padding(12)
        .background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
    }

    private var sourceSection: some View {
        HStack(spacing: 10) {
            Button {
                controller.chooseVideoFile(workspace: workspace)
            } label: {
                Label(controller.candidateURL == nil ? "Choose Video File…" : "Change Video File…", systemImage: "folder")
            }
            .buttonStyle(LuttyButtonStyle())
            .accessibilityLabel("Choose replacement video file")
            .optionTooltip("Choose Video File", detail: "Pick a recorded video to show during this range. Its sound is never used.")

            if let url = controller.candidateURL {
                VStack(alignment: .leading, spacing: 2) {
                    Text(url.lastPathComponent)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let info = controller.candidateInfo {
                        let dims = "\(Int(info.size.width.rounded()))×\(Int(info.size.height.rounded()))"
                        Text("Length \(PictureReplacement.LengthFit.formatSeconds(info.durationSeconds)) · \(dims)")
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                }
            } else {
                LuttyRowNote("Record the updated step with Record, then choose the video file here.", font: LuttyTheme.captionFont)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
    }

    private var reviewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Preview in Place")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)

            if let notice = controller.currentFit?.notice {
                LuttyBanner(
                    severity: .warning,
                    message: notice,
                    dismissal: .whileTrue("Shown while the replacement video’s length or proportions differ from the clip.")
                )
            }

            HStack(spacing: 10) {
                Button {
                    controller.togglePreview(workspace: workspace)
                } label: {
                    Label(
                        controller.isPreviewing ? "Stop Preview" : "Preview in Place",
                        systemImage: controller.isPreviewing ? "stop.fill" : "play.fill"
                    )
                }
                .buttonStyle(LuttyButtonStyle())
                .accessibilityLabel(controller.isPreviewing ? "Stop in-place preview" : "Preview replacement in place")
                .optionTooltip("Preview in Place", detail: "Plays the clip from 1 second before the passage with the replacement picture and original sound.")
                .luttyDisabled(reason: controller.canKeep ? nil : "Choose a valid video file first.", title: "Preview in Place")

                LuttyRowNote("Plays 1 s before to 0.5 s after the passage.", font: LuttyTheme.captionFont)
            }

            if controller.maxSourceStart > 0.05 {
                LuttySlider(
                    title: "Start Inside Video",
                    value: Binding(get: { controller.sourceStart }, set: { controller.updateSourceStart($0, workspace: workspace) }),
                    range: 0...controller.maxSourceStart,
                    step: 0.05,
                    readout: PictureReplacement.LengthFit.formatSeconds(controller.sourceStart),
                    resetTo: 0,
                    accessibilityTitle: "Start offset inside replacement video"
                )
            }
        }
        .padding(12)
        .background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
    }

    private var footer: some View {
        let keepReason: String? = controller.canKeep ? nil : "Choose a replacement video file first."
        return HStack(spacing: 10) {
            Button("Cancel") { controller.cancel(workspace: workspace) }
                .buttonStyle(LuttyButtonStyle())
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Cancel replacing screen")
                .optionTooltip("Cancel", detail: "Close and leave the clip’s picture unchanged.")

            Spacer(minLength: 0)

            Button("Keep") { controller.keep(workspace: workspace) }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .accessibilityLabel("Keep screen replacement")
                .optionTooltip("Keep", detail: "Save this screen replacement into the clip’s edits in one Undo step.")
                .luttyDisabled(reason: keepReason, title: "Keep")
        }
    }

    private static func formatTime(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let mins = Int(clamped) / 60
        let secs = clamped - Double(mins * 60)
        return String(format: "%d:%04.1f", mins, secs)
    }
}

// MARK: - Workspace Screen Replacement Actions

extension Workspace {
    /// Screen replacements on the currently open clip whose video files are missing or unreadable.
    var missingPictureReplacements: [PictureReplacement] {
        PictureReplacementRenderer.missingFiles(in: grade.pictureReplacements)
    }

    /// Missing screen replacement to announce over the preview stage (prefers the one at the playhead).
    var activeMissingPictureReplacement: PictureReplacement? {
        let missing = missingPictureReplacements
        guard !missing.isEmpty else { return nil }
        return missing.first { $0.contains(editedTime: playhead) } ?? missing.first
    }

    func preloadPictureReplacements() {
        var replacements = grade.pictureReplacements
        if let preview = pictureReplacementPreview {
            replacements.append(preview)
        }
        guard !replacements.isEmpty else { return }
        Task { [weak self] in
            await PictureReplacementRenderer.preloadAvailable(replacements)
            self?.viewerRedraw.send()
        }
    }

    func relinkPictureReplacement(id: UUID) {
        guard let index = grade.pictureReplacements.firstIndex(where: { $0.id == id }) else { return }
        let existing = grade.pictureReplacements[index]
        let panel = NSOpenPanel()
        panel.title = "Relink \(existing.sourceFileName)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.movie, .video]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let chosen = url.standardizedFileURL
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await PictureReplacementRenderer.probeVideo(of: chosen)
                guard let currentIndex = self.grade.pictureReplacements.firstIndex(where: { $0.id == id }) else { return }
                var next = self.grade
                next.pictureReplacements[currentIndex].sourcePath = LibraryPathKey.normalizedFilePath(chosen.path)
                self.edit("Relink Replacement Video", scope: .timeline, grade: next)
                self.succeeded(doing: "relink the replacement video")
            } catch {
                self.report(error, doing: "relink the replacement video", unaffected: "Your clip’s edits weren’t changed.")
            }
        }
    }

    func removePictureReplacement(id: UUID) {
        var next = grade
        guard next.removePictureReplacement(id: id) else { return }
        edit("Remove Screen Replacement", scope: .timeline, grade: next)
    }

    func clearPictureReplacements() {
        guard grade.hasPictureReplacements else { return }
        var next = grade
        next.clearPictureReplacements()
        edit("Clear Screen Replacements", scope: .timeline, grade: next)
    }

    /// Blocks export when any video in the current export scope references a missing replacement video file.
    var exportPictureReplacementBlocker: (message: String, detail: String, sectionID: String)? {
        let scoped = exportScopedURLs(for: exportScope)
        for url in scoped where GradeEngine.isVideo(url) {
            let replacements: [PictureReplacement]
            if url == selection {
                replacements = grade.pictureReplacements
            } else if let saved = librarySlice.edits[LibraryPathKey.normalizedFilePath(url.path)]?.pictureReplacements {
                replacements = saved
            } else {
                continue
            }
            guard !replacements.isEmpty else { continue }
            let missing = PictureReplacementRenderer.missingFiles(in: replacements)
            if let first = missing.first {
                let clipName = mediaTitle(url)
                let count = missing.count
                let message = count == 1
                    ? "Replacement video is missing"
                    : "\(count) replacement videos are missing"
                let detail = "“\(first.sourceFileName)” used on \(clipName) can’t be found. Relink or remove it in Audio › Replace Screen before exporting."
                return (message, detail, "audio.replaceScreen")
            }
        }
        return nil
    }
}

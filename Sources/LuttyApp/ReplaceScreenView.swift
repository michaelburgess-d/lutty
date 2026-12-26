import AppKit
import Foundation
import LuttyCore
import LuttyDesignSystem
import LuttyProject
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Shared Passage Replacement Helpers (Replace Voice & Replace Screen)

enum PassageRangeState {
    static func formatTime(_ seconds: Double) -> String {
        let c = max(0, seconds)
        return String(format: "%d:%04.1f", Int(c) / 60, c - Double((Int(c) / 60) * 60))
    }

    @MainActor
    static func selectedShotRange(workspace: Workspace, clipDuration: Double, minDuration: Double) -> (Double, Double)? {
        guard let id = workspace.selectedTimelineSegment,
              let seg = workspace.timelineSegments.first(where: { $0.id == id && !$0.isGap }),
              seg.end - seg.start >= minDuration else { return nil }
        return (max(0, seg.start), min(clipDuration, seg.end))
    }

    @MainActor
    static func defaultRange(workspace: Workspace, clipDuration: Double, minDuration: Double) -> (Double, Double) {
        if let shot = selectedShotRange(workspace: workspace, clipDuration: clipDuration, minDuration: minDuration) { return shot }
        let start = min(max(0, workspace.playhead), max(0, clipDuration - minDuration))
        let end = min(clipDuration, start + min(3.0, clipDuration))
        return end - start >= minDuration ? (start, end) : (max(0, clipDuration - min(3.0, clipDuration)), clipDuration)
    }

    static func clampedStart(_ value: Double, end: Double, clipDuration: Double, minDuration: Double) -> (Double, Double) {
        let s = min(max(0, value), max(0, clipDuration - minDuration))
        return (s, end < s + minDuration ? min(clipDuration, s + minDuration) : end)
    }

    static func clampedEnd(_ value: Double, start: Double, clipDuration: Double, minDuration: Double) -> (Double, Double) {
        let e = min(max(min(clipDuration, minDuration), value), clipDuration)
        return (start > e - minDuration ? max(0, e - minDuration) : start, e)
    }

    @MainActor
    static func chooseFile(title: String, types: [UTType]) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title; panel.canChooseFiles = true; panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false; panel.allowedContentTypes = types
        return panel.runModal() == .OK ? panel.url?.standardizedFileURL : nil
    }
}

@MainActor
final class PassagePreviewPlayer {
    private var task: Task<Void, Never>?

    func start(workspace: Workspace, start: Double, end: Double, clipDuration: Double, onStop: @escaping @MainActor () -> Void) {
        let preRoll = max(0, start - 1.0), postRoll = min(clipDuration, end + 0.5)
        if workspace.playing { workspace.stopTransport() }
        workspace.scrub(to: preRoll, precise: true); workspace.togglePlayback()
        task?.cancel()
        task = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled else { return }
                if !workspace.playing || workspace.playhead >= postRoll {
                    if workspace.playing { workspace.stopTransport() }
                    onStop(); return
                }
            }
        }
    }

    func stop(workspace: Workspace, isActive: Bool) {
        task?.cancel(); task = nil
        if isActive, workspace.playing { workspace.stopTransport() }
    }
}

struct PassageSheetMeta {
    let title, subtitle, closeDetail, cancelLabel, cancelDetail, keepLabel, keepDetail: String
    let keepDisabledReason: String?
    let minDuration: Double
    let minHeight, idealHeight: CGFloat
}

struct PassageReplacementSheet<Content: View, ExtraFooter: View>: View {
    @ObservedObject var workspace: Workspace
    let meta: PassageSheetMeta
    let isPresented: Bool
    /// Shows the edited picture in the sheet, which covers the one behind it.
    var showsPicture = false
    let errorMessage: String?
    let dismissError: () -> Void
    let start, end, clipDuration: Double
    let rangeDisabled, keepEnabled: Bool
    let onRange: ((Double, Double)) -> Void
    let onCancel, onKeep: () -> Void
    @ViewBuilder let content: () -> Content
    @ViewBuilder let extraFooter: () -> ExtraFooter

    var body: some View {
        let clipMax = max(clipDuration, meta.minDuration)
        let hasShot = workspace.selectedTimelineSegment.flatMap { id in workspace.timelineSegments.first { $0.id == id && !$0.isGap } } != nil
        let startBinding = Binding(get: { start }, set: { onRange(PassageRangeState.clampedStart($0, end: end, clipDuration: clipDuration, minDuration: meta.minDuration)) })
        let endBinding = Binding(get: { end }, set: { onRange(PassageRangeState.clampedEnd($0, start: start, clipDuration: clipDuration, minDuration: meta.minDuration)) })
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(meta.title).font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
                    Text(meta.subtitle).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
                LuttyCloseButton(label: "Close", detail: meta.closeDetail, action: onCancel)
            }.padding(16)
            LuttyDivider()
            if showsPicture {
                Viewer(workspace: workspace, cleanExternalOutput: true)
                    .frame(maxWidth: .infinity).frame(height: 240)
                    .background(LuttyTheme.canvas)
                    .accessibilityElement()
                    .accessibilityLabel("Picture at the playhead, with the replacement")
                LuttyDivider()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let errorMessage { LuttyBanner(severity: .error, message: errorMessage, dismissal: .dismiss(dismissError)) }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text("Passage").font(LuttyTheme.secondaryFont.weight(.semibold)).foregroundStyle(LuttyTheme.secondary)
                            Spacer(minLength: 4)
                            Text("\(PassageRangeState.formatTime(start)) – \(PassageRangeState.formatTime(end)) (\(PictureReplacement.Fit.formatSeconds(max(0, end - start))))")
                                .font(LuttyTheme.captionFont.monospacedDigit()).foregroundStyle(LuttyTheme.secondary)
                        }
                        LuttySlider(title: "Start", value: startBinding, range: 0...max(0, clipMax - meta.minDuration), step: 0.05,
                                    readout: PassageRangeState.formatTime(start), accessibilityTitle: "Passage start").disabled(rangeDisabled)
                        LuttySlider(title: "End", value: endBinding, range: meta.minDuration...clipMax, step: 0.05,
                                    readout: PassageRangeState.formatTime(end), accessibilityTitle: "Passage end").disabled(rangeDisabled)
                        HStack(spacing: 8) {
                            Button("Start at Playhead") { startBinding.wrappedValue = workspace.playhead }.buttonStyle(LuttyButtonStyle(compact: true)).disabled(rangeDisabled)
                                .accessibilityLabel("Set passage start to playhead").optionTooltip("Start at Playhead", detail: "Sets the passage start to the current playhead time.")
                            Button("End at Playhead") { endBinding.wrappedValue = workspace.playhead }.buttonStyle(LuttyButtonStyle(compact: true)).disabled(rangeDisabled)
                                .accessibilityLabel("Set passage end to playhead").optionTooltip("End at Playhead", detail: "Sets the passage end to the current playhead time.")
                            if hasShot {
                                Button("Use Selected Shot") {
                                    if let s = PassageRangeState.selectedShotRange(workspace: workspace, clipDuration: clipDuration, minDuration: meta.minDuration) { onRange(s) }
                                }.buttonStyle(LuttyButtonStyle(compact: true)).disabled(rangeDisabled)
                                    .accessibilityLabel("Use selected shot range").optionTooltip("Use Selected Shot", detail: "Sets the passage to the selected timeline shot.")
                            }
                        }
                    }.padding(12).background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
                    content()
                }.padding(16)
            }
            LuttyDivider()
            HStack(spacing: 10) {
                Button("Cancel", action: onCancel).buttonStyle(LuttyButtonStyle()).keyboardShortcut(.cancelAction)
                    .accessibilityLabel(meta.cancelLabel).optionTooltip("Cancel", detail: meta.cancelDetail)
                extraFooter()
                Spacer(minLength: 0)
                if let reason = meta.keepDisabledReason {
                    Button("Keep", action: onKeep).buttonStyle(LuttyButtonStyle(prominent: true)).keyboardShortcut(.defaultAction)
                        .accessibilityLabel(meta.keepLabel).optionTooltip("Keep", detail: meta.keepDetail)
                        .luttyDisabled(reason: keepEnabled ? nil : reason, title: "Keep")
                } else {
                    Button("Keep", action: onKeep).buttonStyle(LuttyButtonStyle(prominent: true)).disabled(!keepEnabled).keyboardShortcut(.defaultAction)
                        .accessibilityLabel(meta.keepLabel).optionTooltip("Keep", detail: meta.keepDetail)
                }
            }.padding(16)
        }
        .luttyFormControls()
        .frame(minWidth: 500, idealWidth: 560, minHeight: meta.minHeight, idealHeight: meta.idealHeight)
        .background(LuttyTheme.inspector).foregroundStyle(LuttyTheme.primary)
        .onDisappear { if isPresented { onCancel() } }
    }
}

struct PassageFileRow: View {
    let title, accessibilityLabel, tooltipTitle, tooltipDetail, emptyNote: String
    let url: URL?
    let detail: String?
    let onChoose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onChoose) { Label(title, systemImage: "folder") }
                .buttonStyle(LuttyButtonStyle()).accessibilityLabel(accessibilityLabel).optionTooltip(tooltipTitle, detail: tooltipDetail)
            if let url {
                VStack(alignment: .leading, spacing: 2) {
                    Text(url.lastPathComponent).font(LuttyTheme.secondaryFont.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    if let detail { Text(detail).font(LuttyTheme.captionFont.monospacedDigit()).foregroundStyle(LuttyTheme.secondary) }
                }
            } else {
                LuttyRowNote(emptyNote, font: LuttyTheme.captionFont)
            }
        }
    }
}

struct PassagePreviewCard<Extra: View>: View {
    var headerTrailing: String? = nil
    let notice: String?, noticeDismiss: String
    let isPreviewing: Bool, playLabel: String, playAccessibility: String, stopAccessibility: String
    let playTooltipTitle: String, playTooltipDetail: String
    let canPlay: Bool
    var playDisabledReason: String? = nil
    let onTogglePlay: () -> Void
    let maxSourceStart: Double
    let sourceStart: Binding<Double>
    let sourceStartTitle, sourceStartAccessibility: String
    var controlsDisabled = false
    @ViewBuilder let extra: () -> Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Preview in Place").font(LuttyTheme.secondaryFont.weight(.semibold)).foregroundStyle(LuttyTheme.secondary)
                if let headerTrailing {
                    Spacer(minLength: 4)
                    Text(headerTrailing).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            if let notice { LuttyBanner(severity: .warning, message: notice, dismissal: .whileTrue(noticeDismiss)) }
            HStack(spacing: 10) {
                let button = Button(action: onTogglePlay) {
                    Label(isPreviewing ? "Stop Preview" : playLabel, systemImage: isPreviewing ? "stop.fill" : "play.fill")
                }
                .buttonStyle(LuttyButtonStyle())
                .accessibilityLabel(isPreviewing ? stopAccessibility : playAccessibility)
                .optionTooltip(playTooltipTitle, detail: playTooltipDetail)
                if let playDisabledReason { button.luttyDisabled(reason: canPlay ? nil : playDisabledReason, title: playLabel) }
                else { button.disabled(!canPlay) }
                LuttyRowNote("Plays 1 s before to 0.5 s after the passage.", font: LuttyTheme.captionFont)
            }
            if maxSourceStart > 0.05 {
                LuttySlider(title: sourceStartTitle, value: sourceStart, range: 0...maxSourceStart, step: 0.05,
                            readout: PictureReplacement.Fit.formatSeconds(sourceStart.wrappedValue), resetTo: 0,
                            accessibilityTitle: sourceStartAccessibility).disabled(controlsDisabled)
            }
            extra()
        }.padding(12).background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
    }
}

/// The parts that the Replace Voice and Replace Screen sections of the inspector share.
@MainActor
enum PassageReplacementUI {
    static func detail(count: Int, missingCount: Int) -> String? {
        guard count > 0 else { return nil }
        if missingCount > 0 { return missingCount == 1 ? "1 missing" : "\(missingCount) missing" }
        return count == 1 ? "1 passage" : "\(count) passages"
    }

    static func content<Rows: View>(
        count: Int, missingCount: Int,
        missingOne: String, missingMany: String, missingDismiss: String,
        buttonTitle: String, buttonIcon: String, buttonDetail: String, buttonID: String,
        onOpen: @escaping () -> Void,
        @ViewBuilder rows: () -> Rows
    ) -> some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if missingCount > 0 {
                LuttyBanner(severity: .warning, message: missingCount == 1 ? missingOne : missingMany, dismissal: .whileTrue(missingDismiss))
            }
            LuttyIconButton(title: buttonTitle, systemImage: buttonIcon, detail: buttonDetail, showsTitle: true, action: onOpen)
                .accessibilityIdentifier(buttonID)
            if count > 0 { VStack(alignment: .leading, spacing: 6) { rows() } }
        }
    }

    static func row(
        fileName: String, subtitle: String, isMissing: Bool,
        relinkLabel: String, relinkDetail: String, editLabel: String, editDetail: String, removeLabel: String, removeDetail: String,
        onRelink: @escaping () -> Void, onEdit: @escaping () -> Void, onRemove: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(fileName).font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(isMissing ? LuttyTheme.warning : LuttyTheme.primary).lineLimit(1).truncationMode(.middle)
                Text(subtitle).font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(isMissing ? LuttyTheme.warning : LuttyTheme.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if isMissing {
                Button("Relink…", action: onRelink).buttonStyle(LuttyButtonStyle(compact: true))
                    .accessibilityLabel(relinkLabel).optionTooltip("Relink File", detail: relinkDetail)
            } else {
                Button("Edit…", action: onEdit).buttonStyle(LuttyButtonStyle(compact: true))
                    .accessibilityLabel(editLabel).optionTooltip("Edit Replacement", detail: editDetail)
            }
            Button("Remove", action: onRemove).buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel(removeLabel).optionTooltip("Remove Replacement", detail: removeDetail)
        }
        .padding(8)
        .background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
    }
}

// MARK: - Replace Screen Controller & Sheet

@MainActor
final class ReplaceScreenController: ObservableObject {
    @Published var isPresented = false
    @Published var rangeStart: Double = 0
    @Published var rangeEnd: Double = 0
    @Published var clipDuration: Double = 0
    @Published var sourceStart: Double = 0
    @Published var clipSize: CGSize = .zero
    @Published var candidateURL: URL?
    @Published var candidateInfo: PictureReplacement.SourceInfo?
    @Published var isPreviewing = false
    @Published var isValidating = false
    @Published var errorMessage: String?

    private var editingID: UUID?
    private var openedClip: URL?
    private var validationTask: Task<Void, Never>?
    private let previewPlayer = PassagePreviewPlayer()

    var maxSourceStart: Double { max(0, (candidateInfo?.durationSeconds ?? 0) - PictureReplacement.minimumDurationSeconds) }
    var hasValidRange: Bool {
        rangeStart.isFinite && rangeEnd.isFinite && rangeStart >= 0
            && rangeEnd <= max(clipDuration, PictureReplacement.minimumDurationSeconds)
            && rangeEnd - rangeStart >= PictureReplacement.minimumDurationSeconds
    }
    var canKeep: Bool { !isValidating && candidateURL != nil && candidateInfo != nil && hasValidRange }

    func currentFit(isStabilised: Bool) -> PictureReplacement.Fit? {
        candidateInfo.map {
            PictureReplacement.Fit.evaluate(sourceDuration: $0.durationSeconds, sourceStart: sourceStart,
                                            rangeDuration: max(0, rangeEnd - rangeStart),
                                            sourceSize: $0.size, clipSize: clipSize, isStabilised: isStabilised)
        }
    }

    func open(workspace: Workspace, editing existing: PictureReplacement? = nil) {
        if workspace.playing { workspace.stopTransport() }
        validationTask?.cancel(); previewPlayer.stop(workspace: workspace, isActive: isPreviewing)
        isPreviewing = false; isValidating = false; errorMessage = nil
        openedClip = workspace.selection; clipDuration = max(0, workspace.duration); clipSize = .zero
        if let existing {
            editingID = existing.id; rangeStart = min(max(0, existing.start), clipDuration)
            rangeEnd = min(max(rangeStart + PictureReplacement.minimumDurationSeconds, existing.end), clipDuration)
            candidateURL = existing.sourceURL; candidateInfo = nil; sourceStart = max(0, existing.sourceStart)
            runValidation(url: existing.sourceURL, workspace: workspace, commit: false)
        } else {
            editingID = nil; candidateURL = nil; candidateInfo = nil; sourceStart = 0
            (rangeStart, rangeEnd) = PassageRangeState.defaultRange(workspace: workspace, clipDuration: clipDuration, minDuration: PictureReplacement.minimumDurationSeconds)
        }
        isPresented = true
    }

    func setRange(_ pair: (Double, Double), workspace: Workspace) {
        let movedStart = pair.0 != rangeStart
        (rangeStart, rangeEnd) = pair
        syncPreview(workspace: workspace)
        guard !isPreviewing, candidateInfo != nil else { return }
        // Show the frame the passage starts or ends on, so its edges can be set by eye.
        workspace.scrub(to: movedStart ? rangeStart : max(rangeStart, rangeEnd - 0.05), precise: true)
    }
    func updateSourceStart(_ value: Double, workspace: Workspace) { sourceStart = min(max(0, value), maxSourceStart); syncPreview(workspace: workspace) }

    func chooseVideoFile(workspace: Workspace) {
        stopPreview(workspace: workspace)
        guard let chosen = PassageRangeState.chooseFile(title: "Choose Replacement Video File", types: [.movie, .video]) else { return }
        candidateURL = chosen; candidateInfo = nil; sourceStart = 0; errorMessage = nil
        runValidation(url: chosen, workspace: workspace, commit: false)
    }

    func togglePreview(workspace: Workspace) {
        if isPreviewing { stopPreview(workspace: workspace); return }
        guard canKeep else { return }
        syncPreview(workspace: workspace); isPreviewing = true
        previewPlayer.start(workspace: workspace, start: rangeStart, end: rangeEnd, clipDuration: clipDuration) { [weak self] in self?.isPreviewing = false }
    }

    func stopPreview(workspace: Workspace) { previewPlayer.stop(workspace: workspace, isActive: isPreviewing); isPreviewing = false }
    func keep(workspace: Workspace) { guard canKeep, let url = candidateURL else { return }; stopPreview(workspace: workspace); runValidation(url: url, workspace: workspace, commit: true) }
    func cancel(workspace: Workspace) { stopPreview(workspace: workspace); validationTask?.cancel(); workspace.pictureReplacementPreview = nil; isPresented = false }

    private func runValidation(url: URL, workspace: Workspace, commit: Bool) {
        guard let clipURL = openedClip else { return }
        let timeline = workspace.grade.timeline, input = workspace.grade.input
        let reqStart = rangeStart, reqEnd = rangeEnd, reqOffset = sourceStart, id = editingID ?? UUID()
        isValidating = true; validationTask?.cancel()
        validationTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isValidating = false }
            do {
                let snapped = try await PictureReplacementRenderer.snapRange(start: reqStart, end: reqEnd, forClip: clipURL, timeline: timeline)
                let rep = PictureReplacement(id: id, start: snapped.start, end: snapped.end,
                                             sourcePath: LibraryPathKey.normalizedFilePath(url.path), sourceStart: reqOffset)
                let v = try await PictureReplacementRenderer.validate([rep], forClip: clipURL, timeline: timeline, input: input, startsInSource: true)
                v.session.close()
                guard !Task.isCancelled, workspace.selection == clipURL else { return }
                if commit {
                    workspace.pictureReplacementPreview = nil
                    var next = workspace.grade; next.setPictureReplacement(rep)
                    workspace.edit("Replace Screen", scope: .timeline, grade: next); self.isPresented = false
                } else {
                    self.clipDuration = snapped.clipDuration; self.clipSize = snapped.clipSize
                    self.rangeStart = snapped.start; self.rangeEnd = snapped.end
                    self.candidateInfo = v.sources[rep.id]; self.sourceStart = min(self.sourceStart, self.maxSourceStart); self.errorMessage = nil
                    self.syncPreview(workspace: workspace)
                    if workspace.playhead < self.rangeStart || workspace.playhead >= self.rangeEnd { workspace.scrub(to: self.rangeStart, precise: true) }
                }
            } catch {
                guard !Task.isCancelled else { return }
                if !commit { self.candidateURL = nil; self.candidateInfo = nil; workspace.pictureReplacementPreview = nil }
                self.errorMessage = FailureText(doing: commit ? "keep this screen replacement" : "use that replacement video",
                                                unaffected: "Your clip’s picture wasn’t changed.", error: error).text
            }
        }
    }

    private func syncPreview(workspace: Workspace) {
        guard let url = candidateURL, candidateInfo != nil, hasValidRange else { workspace.pictureReplacementPreview = nil; return }
        let rep = PictureReplacement(id: editingID ?? UUID(), start: rangeStart, end: rangeEnd,
                                     sourcePath: LibraryPathKey.normalizedFilePath(url.path), sourceStart: sourceStart)
        workspace.pictureReplacementPreview = rep.isValid ? rep : nil
    }
}

struct ReplaceScreenSheet: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var controller: ReplaceScreenController
    private static let meta = PassageSheetMeta(
        title: "Replace Screen",
        subtitle: "Replace the picture of one passage with another video. The clip’s sound and length stay unchanged.",
        closeDetail: "Close without changing the clip’s picture.",
        cancelLabel: "Cancel replacing screen", cancelDetail: "Close and leave the clip’s picture unchanged.",
        keepLabel: "Keep screen replacement", keepDetail: "Save this screen replacement into the clip’s edits in one Undo step.",
        keepDisabledReason: "Choose a replacement video file first.",
        minDuration: PictureReplacement.minimumDurationSeconds, minHeight: 600, idealHeight: 740
    )

    var body: some View {
        PassageReplacementSheet(
            workspace: workspace, meta: Self.meta, isPresented: controller.isPresented, showsPicture: true,
            errorMessage: controller.errorMessage, dismissError: { controller.errorMessage = nil },
            start: controller.rangeStart, end: controller.rangeEnd, clipDuration: controller.clipDuration,
            rangeDisabled: controller.isValidating, keepEnabled: controller.canKeep,
            onRange: { controller.setRange($0, workspace: workspace) },
            onCancel: { controller.cancel(workspace: workspace) }, onKeep: { controller.keep(workspace: workspace) }
        ) {
            PassageFileRow(
                title: controller.candidateURL == nil ? "Choose Video File…" : "Change Video File…",
                accessibilityLabel: "Choose replacement video file",
                tooltipTitle: "Choose Video File", tooltipDetail: "Pick a recorded video to show during this range. Its sound is never used.",
                emptyNote: "Record the updated step with Record, then choose the video file here.",
                url: controller.candidateURL,
                detail: controller.candidateInfo.map { "Length \(PictureReplacement.Fit.formatSeconds($0.durationSeconds)) · \(Int($0.size.width.rounded()))×\(Int($0.size.height.rounded()))" },
                onChoose: { controller.chooseVideoFile(workspace: workspace) }
            ).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))

            if controller.candidateURL != nil {
                PassagePreviewCard(
                    notice: controller.currentFit(isStabilised: workspace.grade.stabilisation.enabled)?.notice,
                    noticeDismiss: "Shown while the replacement video differs in length or proportions, or while the clip is stabilised.",
                    isPreviewing: controller.isPreviewing, playLabel: "Preview in Place",
                    playAccessibility: "Preview replacement in place", stopAccessibility: "Stop in-place preview",
                    playTooltipTitle: "Preview in Place", playTooltipDetail: "Plays the clip from 1 second before the passage with the replacement picture and original sound.",
                    canPlay: controller.canKeep, playDisabledReason: "Choose a valid video file first.",
                    onTogglePlay: { controller.togglePreview(workspace: workspace) },
                    maxSourceStart: controller.maxSourceStart,
                    sourceStart: Binding(get: { controller.sourceStart }, set: { controller.updateSourceStart($0, workspace: workspace) }),
                    sourceStartTitle: "Start Inside Video", sourceStartAccessibility: "Start offset inside replacement video"
                ) { EmptyView() }
            }
        } extraFooter: { EmptyView() }
    }
}

// MARK: - Inspector Section

/// `Video › Edit › Replace Screen`. It changes the picture, so it sits with the cuts and not with the sound.
struct ReplaceScreenSection: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var controller = ReplaceScreenController()

    var body: some View {
        let items = workspace.grade.pictureReplacements, missingIDs = Set(workspace.missingPictureReplacements.map(\.id))
        return LuttyDisclosure(
            "Replace Screen",
            id: "video.replaceScreen",
            systemImage: "display",
            detail: PassageReplacementUI.detail(count: items.count, missingCount: missingIDs.count)
        ) {
            PassageReplacementUI.content(
                count: items.count, missingCount: missingIDs.count,
                missingOne: "A replacement video is missing. Relink or remove it before exporting.",
                missingMany: "\(missingIDs.count) replacement videos are missing. Relink or remove them before exporting.",
                missingDismiss: "Clears once every replacement video is found or removed.",
                buttonTitle: "Replace Screen…", buttonIcon: "video.badge.plus",
                buttonDetail: "Replace the picture of a passage with a chosen video file while keeping the original sound.",
                buttonID: "lutty.video.replaceScreen",
                onOpen: { controller.open(workspace: workspace) }
            ) {
                ForEach(items) { item in
                    let isMissing = missingIDs.contains(item.id)
                    let range = "\(PassageRangeState.formatTime(item.start)) – \(PassageRangeState.formatTime(item.end))"
                    PassageReplacementUI.row(
                        fileName: item.sourceFileName, subtitle: isMissing ? "\(range) · Missing file" : range, isMissing: isMissing,
                        relinkLabel: "Relink missing replacement video \(item.sourceFileName)", relinkDetail: "Locate the missing replacement video file on disk.",
                        editLabel: "Edit screen replacement \(item.sourceFileName)", editDetail: "Adjust this replacement’s range or start offset.",
                        removeLabel: "Remove screen replacement \(item.sourceFileName)", removeDetail: "Restore the original picture for this passage. ⌘Z undoes it.",
                        onRelink: { workspace.relinkPictureReplacement(id: item.id) },
                        onEdit: { controller.open(workspace: workspace, editing: item) },
                        onRemove: { workspace.removePictureReplacement(id: item.id) }
                    )
                }
            }
        }
        .resetAction(title: "Clear Screen Replacements", detail: "Remove all screen replacements on this clip. ⌘Z restores them.", disabled: items.isEmpty) {
            workspace.clearPictureReplacements()
        }
        .accessibilityHint("Replace the picture of one passage with another video file while keeping the clip’s sound.")
        .sheet(isPresented: $controller.isPresented) { ReplaceScreenSheet(workspace: workspace, controller: controller) }
    }
}

// MARK: - Workspace Screen Replacement Actions

extension Workspace {
    var missingPictureReplacements: [PictureReplacement] { PictureReplacementRenderer.missingFiles(in: grade.pictureReplacements) }

    func preloadPictureReplacements() {
        var replacements = grade.pictureReplacements
        if let preview = pictureReplacementPreview { replacements.append(preview) }
        pictureReplacementPreloadTask?.cancel()
        guard !replacements.isEmpty else { previewPictureReplacements.close(); return }
        let session = previewPictureReplacements
        pictureReplacementPreloadTask = Task { [weak self] in
            await session.preloadAvailable(replacements)
            guard !Task.isCancelled, let self else { return }
            pictureReplacementRevision += 1
            viewerRedraw.send()
        }
    }

    func relinkPictureReplacement(id: UUID) {
        guard let selectedClip = selection, let existing = grade.pictureReplacements.first(where: { $0.id == id }),
              let chosen = PassageRangeState.chooseFile(title: "Relink \(existing.sourceFileName)", types: [.movie, .video]) else { return }
        let timeline = grade.timeline, input = grade.input
        Task { [weak self] in
            guard let self else { return }
            do {
                var candidate = existing; candidate.sourcePath = LibraryPathKey.normalizedFilePath(chosen.path)
                let v = try await PictureReplacementRenderer.validate([candidate], forClip: selectedClip, timeline: timeline, input: input)
                v.session.close()
                guard self.selection == selectedClip, let idx = self.grade.pictureReplacements.firstIndex(where: { $0.id == id }) else { return }
                var next = self.grade; next.pictureReplacements[idx].sourcePath = candidate.sourcePath
                self.edit("Relink Replacement Video", scope: .timeline, grade: next)
                self.succeeded(doing: "relink the replacement video")
            } catch {
                guard self.selection == selectedClip else { return }
                self.report(error, doing: "relink the replacement video", unaffected: "Your clip’s edits weren’t changed.")
            }
        }
    }

    func removePictureReplacement(id: UUID) {
        var next = grade; guard next.removePictureReplacement(id: id) else { return }
        edit("Remove Screen Replacement", scope: .timeline, grade: next)
    }

    func clearPictureReplacements() {
        guard grade.hasPictureReplacements else { return }
        var next = grade; next.clearPictureReplacements()
        edit("Clear Screen Replacements", scope: .timeline, grade: next)
    }

    func missingReplacementBlocker(
        singular: String, plural: String, sectionTitle: String, sectionID: String, skipStills: Bool,
        missingFileNames: (URL) -> [String]
    ) -> (message: String, detail: String, sectionID: String)? {
        if skipStills, outputsStillInExportInspector { return nil }
        for url in exportScopedURLs(for: exportScope) where GradeEngine.isVideo(url) {
            let names = missingFileNames(url)
            guard let first = names.first else { continue }
            let message = names.count == 1 ? "\(singular) is missing" : "\(names.count) \(plural) are missing"
            return (message, "“\(first)” used on \(mediaTitle(url)) can’t be found. Relink or remove it in \(sectionTitle) before exporting.", sectionID)
        }
        return nil
    }

    var exportPictureReplacementBlocker: (message: String, detail: String, sectionID: String)? {
        missingReplacementBlocker(singular: "Replacement video", plural: "replacement videos",
                                  sectionTitle: "Edit › Replace Screen", sectionID: "video.replaceScreen", skipStills: false) { url in
            let reps = url == selection ? grade.pictureReplacements : (librarySlice.edits[LibraryPathKey.normalizedFilePath(url.path)]?.pictureReplacements ?? [])
            return PictureReplacementRenderer.missingFiles(in: reps).map(\.sourceFileName)
        }
    }
}

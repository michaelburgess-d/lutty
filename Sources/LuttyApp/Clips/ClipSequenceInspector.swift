import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// Pinned above the Clip Sequence inspector: Export Clips CTA, progress/Cancel, problem jump, and result banners.
@MainActor
struct ClipSequencePrimaryActionHeader: View {
    @ObservedObject var clips: ClipSequenceController

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            PrimaryActionHeader(
                title: clips.primaryExportTitle, systemImage: "square.and.arrow.up",
                consequence: clips.filmURL == nil ? "" : clips.exportConsequence,
                blockedReason: blockedReason, identifier: "lutty.clips.export",
                isBusy: clips.planning && !clips.exporting, running: running, action: { clips.startExport() }
            )
            .banner { exportBanner }

            if !clips.problemPlannedClips.isEmpty {
                let count = clips.problemPlannedClips.count
                let label = count == 1 ? "1 clip can’t be exported" : "\(count) clips can’t be exported"
                Button { if let first = clips.problemPlannedClips.first { clips.select(first.id) } } label: {
                    Label(label, systemImage: "exclamationmark.triangle.fill")
                        .font(LuttyTheme.captionFont.weight(.medium)).foregroundStyle(LuttyTheme.warning)
                }
                .buttonStyle(.plain)
                .optionTooltip("Select Problem Clip", detail: "Selects the first clip that can’t be exported.")
                .accessibilityLabel(label).accessibilityIdentifier("lutty.clips.problemLink")
            }

            if let film = clips.filmURL {
                HStack(spacing: 6) {
                    Image(systemName: "film").font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary).accessibilityHidden(true)
                    Text(film.lastPathComponent).font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if clips.filmDuration > 0 {
                        Text(FrameSearch.timecode(clips.filmDuration)).font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                }
                .accessibilityElement(children: .combine).accessibilityLabel("Film, \(film.lastPathComponent)")
            }
        }
    }

    private var running: PrimaryActionHeader.Running? {
        guard clips.exporting else { return nil }
        return .init(
            title: clips.exportedCount == 0 ? "Getting ready" : "Exporting \(clips.exportedCount) of \(clips.exportTotal)",
            fraction: clips.exportFraction > 0 ? clips.exportFraction : nil, cancelTitle: "Cancel Export",
            cancelDetail: "Stops this export. Clips already finished stay in the folder.", cancel: clips.cancelExport
        )
    }

    private var blockedReason: PrimaryActionHeader.BlockedReason? {
        if clips.canExport || clips.exporting { return nil }
        if clips.finding { return .init(message: "Wait for Find Clips to finish") }
        if clips.activeClips.isEmpty {
            return .init(message: "Find or add clips to export") { clips.workspace?.openInspectorSection("media.clips.setup") }
        }
        if clips.includedClips.isEmpty { return .init(message: "Tick at least one clip to export") }
        return .init(message: "Fix the clips marked in the list to export") {
            if let first = clips.problemPlannedClips.first { clips.select(first.id) }
        }
    }

    @ViewBuilder private var exportBanner: some View {
        if let error = clips.exportError {
            LuttyBanner(severity: .error, title: "Clips weren’t exported", message: error,
                        actionTitle: "Choose Another Folder…", action: { clips.chooseDestinationDirectoryPanel() },
                        dismissal: .dismiss { clips.exportError = nil })
        } else if let completion = clips.lastExportCompletion {
            let saved = completion.saved.count
            let title = saved > 0 ? "Exported \(saved) \(saved == 1 ? "clip" : "clips")" : "No clips were exported"
            let severity: LuttyNoticeSeverity = completion.failed.isEmpty ? .info : (saved > 0 ? .warning : .error)
            LuttyBanner(
                severity: severity, title: title, message: completionMessage(completion),
                systemImage: completion.failed.isEmpty ? "checkmark.circle" : nil,
                actionTitle: saved > 0 ? "Show in Finder" : nil,
                action: saved > 0 ? { clips.revealLastExportInFinder() } : nil,
                dismissal: .dismiss { clips.lastExportCompletion = nil }
            )
        }
    }

    private func completionMessage(_ completion: ClipSequenceController.ExportCompletion) -> String {
        var parts = completion.saved.isEmpty ? [] : ["Saved in “\(completion.folder.lastPathComponent)”."]
        if !completion.failed.isEmpty {
            let listed = completion.failed.prefix(4).map { "\($0.title) (\($0.reason))" }.joined(separator: "; ")
            let more = completion.failed.count > 4 ? " and \(completion.failed.count - 4) more" : ""
            parts.append("Failed (\(completion.failed.count)): \(listed)\(more).")
        }
        return parts.joined(separator: " ")
    }
}

/// Three-section Clip Sequence inspector: `Setup`, `Selected Clip`, and `Export`.
@MainActor
struct ClipSequenceInspector: View {
    @ObservedObject var clips: ClipSequenceController
    @StateObject private var patternDraft = ValueBox<String>("")
    @FocusState private var patternFocused: Bool

    var body: some View {
        setupSection
        selectedClipSection
        exportSection
    }

    private var setupSection: some View {
        let sequence = clips.activeSequence
        return LuttyDisclosure("Setup", id: "media.clips.setup", detail: sequence.split.displayTitle) {
            LuttySegments(title: "Split by", selection: Binding(get: { clips.activeSequence.split }, set: { clips.setSplit($0) }),
                          choices: ClipSplit.allCases.map { LuttyChoice($0, $0.displayTitle) },
                          showsTitle: true, detail: { $0.tooltipDetail })
                .accessibilityIdentifier("lutty.clips.setup.split")

            ruleSlider("Before", "Change Lead-In", sequence.rules.leadIn, 0...5, 0.1, 0.4,
                       "Seconds kept before each clip", "Seconds of footage kept before each found clip.", "leadIn") { $0.leadIn = $1 }
            ruleSlider("After", "Change Lead-Out", sequence.rules.leadOut, 0...5, 0.1, 0.4,
                       "Seconds kept after each clip", "Seconds of footage kept after each found clip.", "leadOut") { $0.leadOut = $1 }
            ruleSlider("Shortest clip", "Change Shortest Clip", sequence.rules.minimumLength, 0.5...30, 0.5, 2.0,
                       "Shortest clip length", "Clips shorter than this are joined onto a neighbour or left out.",
                       "minimumLength") { $0.minimumLength = $1 }

            LuttySegments(
                title: "Short clips",
                selection: Binding(get: { clips.activeSequence.rules.shortClips },
                                   set: { next in clips.updateRules(label: "Change Short Clips Rule", live: false) { $0.shortClips = next } }),
                choices: ClipRules.ShortClips.allCases.map { LuttyChoice($0, $0.displayTitle) },
                showsTitle: true, detail: { $0.tooltipDetail }
            )
            .accessibilityIdentifier("lutty.clips.setup.shortClips")

            if clips.finding {
                HStack(spacing: LuttyTheme.rowSpacing) {
                    ProgressView().controlSize(.small)
                    Text("Finding clips…").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 4)
                    Button("Cancel") { clips.cancelFind() }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .optionTooltip("Cancel Find Clips", detail: "Stops searching for clips.")
                        .accessibilityLabel("Cancel Find Clips").accessibilityIdentifier("lutty.clips.setup.cancelFind")
                }
            } else {
                let hasList = !clips.activeClips.isEmpty
                LuttyIconButton(
                    title: "Find Clips", systemImage: "wand.and.stars",
                    detail: hasList
                        ? "Finds clips with these rules and replaces the current list. Undo brings the old list back."
                        : "Finds clips in this video using the split method and rules above.",
                    prominent: false, showsTitle: true, action: { clips.findClips() }
                )
                .disabled(clips.filmURL == nil || clips.exporting)
                .luttyDisabled(reason: clips.exporting ? "Wait for the export to finish." : nil)
                .accessibilityIdentifier("lutty.clips.setup.findClips")
                if hasList { LuttyRowNote("Finding clips replaces the current list. Undo brings the old list back.") }
            }

            if let notice = clips.findNotice {
                LuttyBanner(severity: .info, message: notice, dismissal: .dismiss { clips.findNotice = nil })
            }
        }
    }

    private func ruleSlider(
        _ title: String, _ label: String, _ value: Double, _ range: ClosedRange<Double>, _ step: Double, _ resetTo: Double,
        _ spoken: String, _ detail: String, _ id: String, write: @escaping (inout ClipRules, Double) -> Void
    ) -> some View {
        LuttySlider(
            title: title, value: Binding(get: { value }, set: { next in clips.updateRules(label: label, live: true) { write(&$0, next) } }),
            range: range, step: step, readout: String(format: "%.1f s", value), resetTo: resetTo,
            accessibilityTitle: spoken, onEditingChanged: { if !$0 { clips.commitPendingGesture() } }
        )
        .optionTooltip(title, detail: detail).accessibilityIdentifier("lutty.clips.setup.\(id)")
    }

    private var selectedClipSection: some View {
        let clip = clips.selectedClip
        return LuttyDisclosure("Selected Clip", id: "media.clips.clip",
                               detail: clip.map { clips.activeSequence.displayTitle($0) } ?? "None selected") {
            if let clip {
                let planned = clips.plannedByID[clip.id], frameStep = 1.0 / max(1.0, clips.filmFPS)
                if let problem = planned?.problem {
                    LuttyBanner(severity: .warning, title: "This clip can’t be exported", message: problem,
                                dismissal: .whileTrue("Clears when this clip’s range fits the edited film."))
                }
                VStack(alignment: .leading, spacing: 4) {
                    timeRow("Range", "\(FrameSearch.timecode(clip.start)) – \(FrameSearch.timecode(clip.end))")
                    timeRow("Length", ClipSequenceController.formatLength(max(0, clip.end - clip.start)))
                    if let planned, planned.problem == nil, abs(planned.duration - (clip.end - clip.start)) > 0.05 {
                        timeRow("Exported length", ClipSequenceController.formatLength(planned.duration), secondary: true)
                    }
                }
                .accessibilityElement(children: .combine)
                LuttyFormRow("Start") { nudgeRow("Start", frameStep) { clips.nudge(clip.id, edge: .start, by: $0) } }
                LuttyFormRow("End") { nudgeRow("End", frameStep) { clips.nudge(clip.id, edge: .end, by: $0) } }
            } else {
                LuttyRowNote("Select a clip in the list to nudge its start or end by a frame or a second.")
            }
        }
    }

    private func timeRow(_ label: String, _ value: String, secondary: Bool = false) -> some View {
        HStack {
            Text(label).font(LuttyTheme.captionFont.weight(.medium)).foregroundStyle(LuttyTheme.secondary)
            Spacer(minLength: 4)
            Text(value).font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(secondary ? LuttyTheme.secondary : LuttyTheme.primary)
        }
    }

    private func nudgeRow(_ edge: String, _ frameStep: Double, onNudge: @escaping (Double) -> Void) -> some View {
        HStack(spacing: 4) {
            nudgeButton("−1s", edge, "1 second earlier") { onNudge(-1) }
            nudgeButton("−1f", edge, "1 frame earlier") { onNudge(-frameStep) }
            nudgeButton("+1f", edge, "1 frame later") { onNudge(frameStep) }
            nudgeButton("+1s", edge, "1 second later") { onNudge(1) }
        }
    }

    private func nudgeButton(_ title: String, _ edge: String, _ desc: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(LuttyButtonStyle(compact: true)).font(LuttyTheme.captionFont.monospacedDigit())
            .accessibilityLabel("\(edge) \(desc)").optionTooltip("\(edge) \(desc)", detail: "Moves \(edge.lowercased()) \(desc).")
    }

    private var exportSection: some View {
        let folderName = clips.resolvedExportDirectory?.lastPathComponent ?? "Clips"
        let pattern = clips.activeSequence.namePattern
        return LuttyDisclosure("Export", id: "media.clips.export", detail: clips.selectedPresetTitle) {
            LuttyPicker("Preset", selection: $clips.presetID,
                        choices: clips.videoPresets.map { LuttyChoice($0.id, $0.title) })
                .optionTooltip("Preset", detail: "Video format and quality for each exported clip.")
                .accessibilityIdentifier("lutty.clips.export.preset")

            VStack(alignment: .leading, spacing: 4) {
                Text("Name Pattern").font(LuttyTheme.captionFont.weight(.medium)).foregroundStyle(LuttyTheme.secondary)
                TextField("{index:02} - {title}", text: $patternDraft.value)
                    .textFieldStyle(.plain).font(LuttyTheme.secondaryFont).padding(.horizontal, 8)
                    .frame(height: LuttyTheme.formControlHeight)
                    .background { RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius).fill(LuttyTheme.canvas) }
                    .focused($patternFocused)
                    .onAppear { patternDraft.value = pattern }
                    .onChange(of: pattern) { _, next in if patternDraft.value != next { patternDraft.value = next } }
                    .onChange(of: patternDraft.value) { _, next in if patternFocused { clips.typeNamePattern(next) } }
                    .onChange(of: patternFocused) { _, focused in if !focused { clips.commitPendingGesture() } }
                    .onSubmit { clips.commitPendingGesture() }.onDisappear { clips.commitPendingGesture() }
                    .accessibilityLabel("File name pattern")
                    .optionTooltip("Name Pattern", detail: "Tokens: {index:02}, {index}, {title}, {source}.")
                    .accessibilityIdentifier("lutty.clips.export.namePattern")
                Text("Tokens: {index:02}, {index}, {title}, {source}").font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.muted)
            }

            LuttyFormRow("Folder") {
                HStack(spacing: 6) {
                    Text(folderName).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1).truncationMode(.middle)
                        .optionTooltip("Export Folder", detail: clips.resolvedExportDirectory?.path ?? folderName)
                    Spacer(minLength: 4)
                    Button("Choose…") { clips.chooseDestinationDirectoryPanel() }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .optionTooltip("Choose Folder", detail: "Choose where exported clips are saved.")
                        .accessibilityIdentifier("lutty.clips.export.chooseFolder")
                }
            }

            if let planError = clips.planError {
                LuttyBanner(severity: .warning, title: "Couldn’t preview file names", message: planError,
                            dismissal: .whileTrue("Clears when the export plan succeeds."))
            } else if !clips.plannedClips.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("PLANNED FILES").font(LuttyTheme.eyebrowFont).foregroundStyle(LuttyTheme.secondary)
                    ForEach(clips.plannedClips) { item in
                        HStack(alignment: .top, spacing: 6) {
                            if let problem = item.problem {
                                Image(systemName: "exclamationmark.triangle.fill").font(LuttyTheme.captionFont)
                                    .foregroundStyle(LuttyTheme.warning).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.file.lastPathComponent).font(LuttyTheme.captionFont.monospacedDigit())
                                        .foregroundStyle(LuttyTheme.secondary).lineLimit(1).truncationMode(.middle)
                                    Text(problem).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.warning)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            } else {
                                Text(item.file.lastPathComponent).font(LuttyTheme.captionFont.monospacedDigit())
                                    .foregroundStyle(LuttyTheme.primary).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 4)
                                Text(ClipSequenceController.formatLength(item.duration))
                                    .font(LuttyTheme.captionFont.monospacedDigit()).foregroundStyle(LuttyTheme.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Planned export files").accessibilityIdentifier("lutty.clips.export.plan")
            }
        }
    }
}

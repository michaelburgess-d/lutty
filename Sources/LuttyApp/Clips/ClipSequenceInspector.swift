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
                let noun = clips.hasMultipleShapes ? (count == 1 ? "file" : "files") : (count == 1 ? "clip" : "clips")
                let label = "\(count) \(noun) can’t be exported"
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
        if !clips.isExportingActiveFilm {
            let otherName = clips.exportingFilmURL?.lastPathComponent ?? "another film"
            return .init(
                title: "Exporting \(otherName)…",
                fraction: nil, cancelTitle: "Cancel Export",
                cancelDetail: "Stops the export running for \(otherName). Files already finished stay in the folder.",
                cancel: clips.cancelExport
            )
        }
        let unit = clips.exportTotal == 1 ? "file" : "files"
        let title = (clips.exportedCount == 0 && clips.exportFraction == 0)
            ? "Getting ready"
            : "Exporting \(clips.exportedCount) of \(clips.exportTotal) \(unit)"
        return .init(
            title: title,
            fraction: clips.exportFraction > 0 ? clips.exportFraction : nil, cancelTitle: "Cancel Export",
            cancelDetail: "Stops this export. Files already finished stay in the folder.", cancel: clips.cancelExport
        )
    }

    private var blockedReason: PrimaryActionHeader.BlockedReason? {
        if clips.canExport || clips.exporting { return nil }
        if clips.finding { return .init(message: "Wait for Find Clips to finish") }
        if clips.activeClips.isEmpty {
            return .init(message: "Find or add clips to export") { clips.workspace?.openInspectorSection("media.clips.setup") }
        }
        if clips.includedClips.isEmpty { return .init(message: "Tick at least one clip to export") }
        return .init(message: "Fix the items marked in the list to export") {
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
            let useFiles = clips.hasMultipleShapes || Set(completion.saved.map(\.id)).count != saved
            let noun = useFiles ? (saved == 1 ? "file" : "files") : (saved == 1 ? "clip" : "clips")
            let title = saved > 0 ? "Exported \(saved) \(noun)" : "No clips were exported"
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
        var parts: [String] = []
        if !completion.saved.isEmpty {
            let captionCount = completion.saved.count { $0.captionsFile != nil }
            if captionCount > 0 {
                let captionNoun = captionCount == 1 ? "caption file" : "caption files"
                parts.append("Saved in “\(completion.folder.lastPathComponent)” with \(captionCount) \(captionNoun).")
            } else if completion.captionsOmitted {
                parts.append("Saved in “\(completion.folder.lastPathComponent)”. No captions were written because subtitles were unavailable.")
            } else {
                parts.append("Saved in “\(completion.folder.lastPathComponent)”.")
            }
        }
        if !completion.failed.isEmpty {
            let showShape = clips.hasMultipleShapes
            let listed = completion.failed.prefix(4).map { failure in
                showShape ? "\(failure.title) · \(failure.shape.title) (\(failure.reason))" : "\(failure.title) (\(failure.reason))"
            }.joined(separator: "; ")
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
    @StateObject private var showAllPlanned = ValueBox<Bool>(false)
    @FocusState private var patternFocused: Bool

    var body: some View {
        setupSection
        selectedClipSection
        exportSection
    }

    private var setupSection: some View {
        let sequence = clips.activeSequence
        let findDisabledReason = clips.finding ? "Wait for Find Clips to finish." : nil
        return LuttyDisclosure("Setup", id: "media.clips.setup", detail: sequence.split.displayTitle) {
            LuttySegments(title: "Split by", selection: Binding(get: { clips.activeSequence.split }, set: { clips.setSplit($0) }),
                          choices: ClipSplit.allCases.map { LuttyChoice($0, $0.displayTitle) },
                          showsTitle: true, detail: { $0.tooltipDetail })
                .luttyDisabled(reason: findDisabledReason)
                .accessibilityIdentifier("lutty.clips.setup.split")

            ruleSlider("Before", "Change Lead-In", sequence.rules.leadIn, 0...5, 0.1, 0.4,
                       "Seconds kept before each clip", "Seconds of footage kept before each found clip.", "leadIn") { $0.leadIn = $1 }
                .luttyDisabled(reason: findDisabledReason)
            ruleSlider("After", "Change Lead-Out", sequence.rules.leadOut, 0...5, 0.1, 0.4,
                       "Seconds kept after each clip", "Seconds of footage kept after each found clip.", "leadOut") { $0.leadOut = $1 }
                .luttyDisabled(reason: findDisabledReason)
            ruleSlider("Shortest clip", "Change Shortest Clip", sequence.rules.minimumLength, 0.5...30, 0.5, 2.0,
                       "Shortest clip length", "Clips shorter than this are joined onto a neighbour or left out.",
                       "minimumLength") { $0.minimumLength = $1 }
                .luttyDisabled(reason: findDisabledReason)

            LuttySegments(
                title: "Short clips",
                selection: Binding(get: { clips.activeSequence.rules.shortClips },
                                   set: { next in clips.updateRules(label: "Change Short Clips Rule", live: false) { $0.shortClips = next } }),
                choices: ClipRules.ShortClips.allCases.map { LuttyChoice($0, $0.displayTitle) },
                showsTitle: true, detail: { $0.tooltipDetail }
            )
            .luttyDisabled(reason: findDisabledReason)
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

            if !clips.activeClips.isEmpty { titlesControls }

            if let notice = clips.findNotice {
                LuttyBanner(severity: .info, message: notice, dismissal: .dismiss { clips.findNotice = nil })
            }
        }
    }

    @ViewBuilder
    private var titlesControls: some View {
        if clips.suggestingTitles {
            HStack(spacing: LuttyTheme.rowSpacing) {
                ProgressView().controlSize(.small)
                Text("Suggesting titles…").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 4)
                Button("Cancel") { clips.cancelSuggestTitles() }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .optionTooltip("Cancel Suggest Titles", detail: "Stops reading what is said. No titles change.")
                    .accessibilityLabel("Cancel Suggest Titles").accessibilityIdentifier("lutty.clips.setup.cancelTitles")
            }
        } else {
            LuttyIconButton(
                title: "Suggest Titles", systemImage: "text.quote",
                detail: "Names each clip with the first sentence said in it. Titles you typed stay as they are.",
                prominent: false, showsTitle: true, action: { clips.suggestTitles() }
            )
            .luttyDisabled(reason: clips.suggestTitlesUnavailableReason, title: "Suggest Titles")
            .accessibilityIdentifier("lutty.clips.setup.suggestTitles")
        }
        if let notice = clips.titleNotice {
            LuttyBanner(
                severity: .info, message: notice.message,
                actionTitle: notice.needsWords ? "Open Transcript" : nil,
                action: notice.needsWords ? { clips.openTranscript() } : nil,
                dismissal: .dismiss { clips.titleNotice = nil }
            )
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
                let plannedItems = clips.plannedByClipID[clip.id] ?? []
                let problems = uniqueProblems(in: plannedItems)
                let notes = uniqueNotes(in: plannedItems)
                let readyDuration = plannedItems.first(where: { $0.problem == nil })?.duration
                let frameStep = 1.0 / max(1.0, clips.filmFPS)
                if !problems.isEmpty {
                    let allFailed = plannedItems.allSatisfy { $0.problem != nil }
                    LuttyBanner(
                        severity: .warning,
                        title: allFailed ? "This clip can’t be exported" : "Some shapes can’t be exported",
                        message: problems.joined(separator: " "),
                        dismissal: .whileTrue("Clears when this clip’s range and preset match the export.")
                    )
                }
                if !notes.isEmpty {
                    LuttyRowNote(notes.joined(separator: " "))
                }
                VStack(alignment: .leading, spacing: 4) {
                    timeRow("Range", "\(FrameSearch.timecode(clip.start)) – \(FrameSearch.timecode(clip.end))")
                    timeRow("Length", ClipSequenceController.formatLength(max(0, clip.end - clip.start)))
                    if let readyDuration, abs(readyDuration - (clip.end - clip.start)) > 0.05 {
                        timeRow("Exported length", ClipSequenceController.formatLength(readyDuration), secondary: true)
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

    private func uniqueProblems(in items: [PlannedClip]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for item in items {
            if let problem = item.problem, seen.insert(problem).inserted {
                result.append(problem)
            }
        }
        return result
    }

    private func uniqueNotes(in items: [PlannedClip]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for item in items where item.problem == nil {
            if let note = item.note, seen.insert(note).inserted {
                result.append(note)
            }
        }
        return result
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
        let sequence = clips.activeSequence
        let pattern = sequence.namePattern
        return LuttyDisclosure("Export", id: "media.clips.export", detail: clips.selectedPresetTitle) {
            LuttyPicker("Preset", selection: $clips.presetID,
                        choices: clips.videoPresets.map { LuttyChoice($0.id, $0.title) })
                .optionTooltip("Preset", detail: "Video format and quality for each exported clip.")
                .accessibilityIdentifier("lutty.clips.export.preset")

            shapesControls(selected: sequence.shapes)
            captionsControls(sequence: sequence)
            titleCardControls(sequence: sequence)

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
                    .optionTooltip("Name Pattern", detail: "Tokens: {index:02}, {index}, {title}, {source}, {shape}.")
                    .accessibilityIdentifier("lutty.clips.export.namePattern")
                Text("Tokens: {index:02}, {index}, {title}, {source}, {shape}")
                    .font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.muted)
            }

            LuttyFormRow("Folder") {
                HStack(spacing: 6) {
                    Text(folderName).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1).truncationMode(.middle)
                        .optionTooltip("Export Folder", detail: clips.resolvedExportDirectory?.path ?? folderName)
                    Spacer(minLength: 4)
                    Button("Choose…") { clips.chooseDestinationDirectoryPanel() }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .fixedSize()
                        .optionTooltip("Choose Folder", detail: "Choose where exported clips are saved.")
                        .accessibilityIdentifier("lutty.clips.export.chooseFolder")
                }
            }

            chaptersControls

            if let planError = clips.planError {
                LuttyBanner(severity: .warning, title: "Couldn’t preview file names", message: planError,
                            dismissal: .whileTrue("Clears when the export plan succeeds."))
            } else if !clips.plannedClips.isEmpty {
                plannedFilesView
            }
        }
    }

    private func shapesControls(selected: [ClipShape]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Shapes").font(LuttyTheme.captionFont.weight(.medium)).foregroundStyle(LuttyTheme.secondary)
            HStack(spacing: 4) {
                ForEach(ClipShape.allCases) { shape in
                    let isSelected = selected.contains(shape)
                    let isOnlySelected = isSelected && selected.count == 1
                    let shapePhrase = shape == .original ? "the original" : "a \(shape.title)"
                    Button { clips.toggleShape(shape) } label: {
                        HStack(spacing: 4) {
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(LuttyTheme.microFont.weight(.semibold))
                                    .foregroundStyle(LuttyTheme.accent)
                                    .accessibilityHidden(true)
                            }
                            Text(shape.title)
                                .font(LuttyTheme.secondaryFont.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? LuttyTheme.primary : LuttyTheme.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, minHeight: LuttyTheme.formControlHeight)
                        .background {
                            LuttyTheme.optionSurface(selected: isSelected, cornerRadius: LuttyTheme.fieldCornerRadius)
                        }
                        .luttySelectedUnderline(isSelected)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
                    .accessibilityLabel("\(shape.title) shape")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .optionTooltip(
                        shape.title,
                        detail: isOnlySelected
                            ? "Keep at least one shape selected. Choose another shape before turning this one off."
                            : (isSelected ? "Stop exporting \(shapePhrase) version of each clip." : "Also export \(shapePhrase) version of each clip.")
                    )
                    .accessibilityIdentifier("lutty.clips.export.shape.\(shape.rawValue)")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Export shapes")
            .accessibilityIdentifier("lutty.clips.export.shapes")
        }
    }

    @ViewBuilder
    private func captionsControls(sequence: ClipSequence) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(
                "Write .srt captions",
                isOn: Binding(
                    get: { clips.effectiveCaptionsEnabled },
                    set: { clips.setCaptions($0) }
                )
            )
            .optionTooltip("Write .srt Captions", detail: clips.captionsTooltipDetail)
            .luttyDisabled(reason: clips.captionsUnavailableReason, title: "Write .srt captions")
            .accessibilityIdentifier("lutty.clips.export.captions")

            if let reason = clips.captionsUnavailableReason {
                if sequence.captions && !clips.checkingSubtitles {
                    LuttyRowNote("Captions are turned on for this sequence, but unavailable right now. \(reason) Clips will export without captions until subtitles are available.")
                } else {
                    LuttyRowNote(reason)
                }
            } else if clips.effectiveCaptionsEnabled {
                if clips.embeddedSubtitleTracks.count > 1 {
                    LuttyPicker(
                        "Subtitle Track",
                        selection: Binding(
                            get: { clips.selectedCaptionTrackID },
                            set: { clips.setCaptionTrack($0) }
                        ),
                        choices: clips.embeddedSubtitleTracks.map { track in
                            let language = track.language.isEmpty || track.language == "und" ? "Track \(track.id)" : "Track \(track.id) (\(track.language))"
                            return LuttyChoice(track.id, language)
                        }
                    )
                    .optionTooltip("Subtitle Track", detail: "Embedded subtitle track to cut captions from.")
                    .accessibilityIdentifier("lutty.clips.export.captionTrack")
                } else if let summary = clips.subtitleSource?.summary(selectedTrack: sequence.captionTrack) {
                    LuttyRowNote(summary)
                }
            }
        }
    }

    @ViewBuilder
    private func titleCardControls(sequence: ClipSequence) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(
                "Title Card",
                isOn: Binding(get: { clips.activeSequence.titleCard }, set: { clips.setTitleCard($0) })
            )
            .optionTooltip("Title Card", detail: "Opens each clip with its title for about 2.5 seconds. The clip stays the same length, and your video isn’t changed.")
            .accessibilityIdentifier("lutty.clips.export.titleCard")

            if sequence.titleCard {
                LuttyPicker(
                    "Style",
                    selection: Binding(get: { clips.activeSequence.titleStyle }, set: { clips.setTitleStyle($0) }),
                    choices: ClipTitleCard.styles.map { LuttyChoice($0, $0.title) },
                    accessibilityTitle: "Title card style"
                )
                .optionTooltip("Title Card Style", detail: "Opening Title and Editorial sit over the picture. The others cover it.")
                .accessibilityIdentifier("lutty.clips.export.titleStyle")

                let untitled = clips.includedClips.count { !$0.hasTitle }
                if untitled > 0 {
                    LuttyRowNote(untitled == 1 ? "1 clip has no title, so it gets no card."
                        : "\(untitled) clips have no title, so they get no card.")
                }
                cardPreview
            }
        }
    }

    @ViewBuilder
    private var cardPreview: some View {
        if let clip = clips.selectedClip, clip.hasTitle {
            if !clips.cardPreviews.isEmpty {
                LuttyFlowLayout(spacing: LuttyTheme.rowSpacing, rowSpacing: LuttyTheme.rowSpacing) {
                    ForEach(clips.cardPreviews) { preview in
                        let ratio = Double(preview.image.width) / Double(max(1, preview.image.height))
                        let height = min(140, 250 / ratio)
                        VStack(spacing: 2) {
                            Image(decorative: preview.image, scale: 1).resizable().interpolation(.high)
                                .frame(width: height * ratio, height: height)
                                .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
                            Text(preview.shape.title).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.secondary)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Title card, \(preview.shape.title), \(clip.title)")
                    }
                }
                .accessibilityIdentifier("lutty.clips.export.titleCardPreview")
            } else if let error = clips.cardPreviewError {
                LuttyRowNote("The title card can’t be shown here. \(error)")
            } else if clips.loadingCardPreview {
                ProgressView().controlSize(.small).accessibilityLabel("Drawing the title card")
            }
        } else {
            LuttyRowNote("Select a clip with a title to see its card.")
        }
    }

    private var chaptersControls: some View {
        let unavailableReason = clips.chapterListUnavailableReason
        return VStack(alignment: .leading, spacing: 6) {
            Text("Chapter List and Contents").font(LuttyTheme.captionFont.weight(.medium)).foregroundStyle(LuttyTheme.secondary)
            LuttyFlowLayout(spacing: LuttyTheme.rowSpacing, rowSpacing: LuttyTheme.rowSpacing) {
                LuttyIconButton(
                    title: "Save Chapter List…",
                    systemImage: "doc.text",
                    detail: "Save a plain text chapter list for the full edited film.",
                    prominent: false,
                    showsTitle: true
                ) { clips.saveChapterList() }
                .luttyDisabled(reason: unavailableReason, title: "Save Chapter List")
                .accessibilityIdentifier("lutty.clips.export.saveChapters")

                LuttyIconButton(
                    title: "Copy Chapter List",
                    systemImage: "doc.on.doc",
                    detail: "Copy the chapter list for the full edited film to the clipboard.",
                    prominent: false,
                    showsTitle: true
                ) { clips.copyChapterList() }
                .luttyDisabled(reason: unavailableReason, title: "Copy Chapter List")
                .accessibilityIdentifier("lutty.clips.export.copyChapters")

                LuttyIconButton(
                    title: "Save Contents File…",
                    systemImage: "tablecells",
                    detail: "Save a table of the clips, with their times and file names, for Numbers or Excel.",
                    prominent: false,
                    showsTitle: true
                ) { clips.saveContentsFile() }
                .luttyDisabled(reason: clips.includedClips.isEmpty ? "Tick at least one clip first." : nil,
                               title: "Save Contents File")
                .accessibilityIdentifier("lutty.clips.export.saveContents")
            }
            if unavailableReason == nil, let warnings = clips.chapterList?.warnings, !warnings.isEmpty {
                LuttyBanner(
                    severity: .warning,
                    title: "Chapter list notice",
                    message: warnings.joined(separator: " "),
                    dismissal: .whileTrue("Clears when all included clips appear in the film and meet YouTube’s chapter rules.")
                )
            }
        }
    }

    private var plannedFilesView: some View {
        let limit = 20
        let total = clips.plannedClips.count
        let visibleItems: [PlannedClip] = (showAllPlanned.value || total <= limit)
            ? clips.plannedClips
            : Array(clips.plannedClips.prefix(limit))
        let readyVideos = clips.plannedClips.count { $0.problem == nil }
        let readyCaptions = clips.plannedClips.count { $0.problem == nil && $0.captionsFile != nil }
        let summary: String? = if readyCaptions > 0 {
            "\(readyVideos) video, \(readyCaptions) .srt"
        } else if clips.hasMultipleShapes {
            "\(readyVideos) video"
        } else {
            nil
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("PLANNED FILES").font(LuttyTheme.eyebrowFont).foregroundStyle(LuttyTheme.secondary)
                if let summary {
                    Spacer(minLength: 4)
                    Text(summary).font(LuttyTheme.captionFont.monospacedDigit()).foregroundStyle(LuttyTheme.muted)
                }
            }
            ForEach(visibleItems, id: \.planKey) { item in
                VStack(alignment: .leading, spacing: 2) {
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
                    if item.problem == nil {
                        if let note = item.titleCardNote {
                            Text(note).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.leading, 12)
                        }
                        if let note = item.note {
                            Text(note).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.leading, 12)
                        }
                        if let srt = item.captionsFile {
                            HStack(spacing: 4) {
                                Image(systemName: "captions.bubble").font(LuttyTheme.microFont)
                                    .foregroundStyle(LuttyTheme.secondary).accessibilityHidden(true)
                                Text(srt.lastPathComponent).font(LuttyTheme.captionFont.monospacedDigit())
                                    .foregroundStyle(LuttyTheme.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            .padding(.leading, 12)
                        } else if let note = item.captionsNote {
                            Text(note).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.leading, 12)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if total > limit {
                Button(showAllPlanned.value ? "Show fewer" : "Show all \(total) files") {
                    showAllPlanned.value.toggle()
                }
                .buttonStyle(.plain)
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.accent)
                .accessibilityIdentifier("lutty.clips.export.planToggle")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Planned export files").accessibilityIdentifier("lutty.clips.export.plan")
    }
}

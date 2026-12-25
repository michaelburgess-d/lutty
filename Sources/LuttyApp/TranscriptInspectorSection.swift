import AppKit
import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// `Text` inspector disclosure (`text.transcript`) for on-device speech transcription,
/// word-selection ripple cutting, and filler-word / long-pause review (Plan 20).
@MainActor
struct TranscriptInspectorSection: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var transcript: TranscriptController
    @StateObject private var localeCache = LocaleCache()
    @FocusState private var wordsFocused: Bool

    @MainActor private final class LocaleCache: ObservableObject {
        @Published private(set) var locales: [Locale] = []
        private var started = false

        func loadIfNeeded() {
            guard !started else { return }
            started = true
            Task { [weak self] in
                let supported = await Task.detached(priority: .utility) {
                    TranscriptAnalyzer.supportedLocales()
                }.value
                self?.locales = supported
            }
        }
    }

    private var currentVideo: URL? {
        transcript.currentVideo
    }

    private var detailText: String? {
        if transcript.isTranscribing {
            return "\(Int((transcript.progress * 100).rounded()))%"
        }
        guard let document = transcript.currentDocument else { return nil }
        if !document.hasAudio { return "No audio" }
        let count = transcript.visibleTokens.count
        if count == 0 { return "No speech" }
        return count == 1 ? "1 word" : "\(count) words"
    }

    var body: some View {
        LuttyDisclosure("Transcript", id: "text.transcript", systemImage: "text.quote",
                        detail: detailText, busy: transcript.isTranscribing) {
            if workspace.selection == nil {
                LuttyRowNote("Select a video clip to transcribe its dialogue and edit cuts from words.")
            } else if currentVideo == nil {
                LuttyRowNote("Transcript editing applies to video clips.")
            } else {
                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    headerControls
                    if let problem = transcript.setupProblem {
                        LuttyBanner(
                            severity: .warning,
                            title: problem.setting == .dictation ? "Turn On Dictation" : "Allow Speech Recognition",
                            message: problem.message,
                            actionTitle: "Open Settings",
                            action: { if let url = problem.settingsURL { NSWorkspace.shared.open(url) } },
                            dismissal: .dismiss { transcript.setupProblem = nil }
                        )
                        .accessibilityIdentifier("lutty.text.transcript.setupProblem")
                    }
                    if transcript.isTranscribing {
                        progressRow
                    } else if let document = transcript.currentDocument {
                        readyContent(document)
                    } else if let reason = transcript.transcribeDisabledReason {
                        LuttyRowNote(reason, font: LuttyTheme.captionFont)
                    } else {
                        LuttyRowNote(
                            "Transcribe speech on this Mac to select mistakes and cut picture and sound together.",
                            font: LuttyTheme.captionFont
                        )
                    }
                }
                .onAppear {
                    localeCache.loadIfNeeded()
                }
            }
        }
        .accessibilityHint("Transcribe speech on-device, select words to cut, or review filler words and pauses.")
    }

    // MARK: - Header & Progress

    private var headerControls: some View {
        HStack(spacing: 6) {
            Text("On-Device")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.secondary)

            Spacer(minLength: 0)

            LuttyTitleMenu(
                selectedLanguageTitle,
                systemImage: "globe",
                detail: "Choose the spoken language for on-device transcription."
            ) {
                Button("System Default") {
                    transcript.selectedLanguage = "auto"
                }
                if !localeCache.locales.isEmpty {
                    Divider()
                    ForEach(localeCache.locales, id: \.identifier) { locale in
                        Button(localeDisplayName(locale)) {
                            transcript.selectedLanguage = locale.identifier
                        }
                    }
                }
            }
            .disabled(transcript.isTranscribing)
            .accessibilityLabel("Transcription language")
            .accessibilityValue(selectedLanguageTitle)
            .accessibilityIdentifier("lutty.text.transcript.language")

            let hasDocument = transcript.currentDocument != nil
            LuttyIconButton(
                title: hasDocument ? "Re-transcribe…" : "Transcribe",
                systemImage: hasDocument ? "arrow.clockwise" : "waveform",
                detail: hasDocument
                    ? "Transcribe this video again with the selected language."
                    : "Transcribe dialogue on this Mac without uploading audio.",
                prominent: !hasDocument,
                showsTitle: true
            ) {
                transcript.transcribeCurrent(force: hasDocument)
            }
            .disabled(transcript.isTranscribing)
            .luttyDisabled(reason: transcript.transcribeDisabledReason, title: "Transcribe")
            .accessibilityIdentifier("lutty.text.transcript.transcribe")
        }
    }

    private var progressRow: some View {
        HStack(spacing: 6) {
            ProgressView(value: transcript.progress)
                .controlSize(.small)
            Text(transcript.progressStage.isEmpty ? "Transcribing…" : "\(transcript.progressStage)…")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button("Cancel Transcription") {
                transcript.cancelTranscription()
            }
            .buttonStyle(LuttyLinkButtonStyle(quiet: true))
            .optionTooltip("Cancel Transcription", detail: "Stop transcribing this clip. Nothing is changed.")
            .accessibilityIdentifier("lutty.text.transcript.cancel")
        }
    }

    // MARK: - Ready Transcript & Selection

    @ViewBuilder
    private func readyContent(_ document: TranscriptDocument) -> some View {
        if !document.hasAudio {
            LuttyRowNote("This video has no audio track.")
        } else {
            let visible = transcript.visibleTokens

            HStack(spacing: 6) {
                Text("Selected: \(localeDisplayName(Locale(identifier: document.language)))")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)

                Spacer(minLength: 0)

                LuttyIconButton(
                    title: "Follow Playhead",
                    systemImage: "location.fill",
                    detail: "Keep the transcript scrolled to the word currently playing.",
                    prominent: transcript.followPlayhead,
                    showsTitle: true
                ) {
                    transcript.followPlayhead.toggle()
                }
                .accessibilityIdentifier("lutty.text.transcript.followPlayhead")
            }

            if visible.isEmpty {
                LuttyRowNote(
                    document.tokens.isEmpty
                        ? "No speech found."
                        : "All transcribed words have been cut from this timeline."
                )
            } else {
                TranscriptWordListView(
                    workspace: workspace,
                    visibleTokens: visible,
                    selectedTokenIDs: transcript.selectedTokenIDs,
                    followPlayhead: transcript.followPlayhead,
                    onSelectToken: { id, extending in
                        wordsFocused = true
                        transcript.selectToken(id, extending: extending)
                    }
                )
                .focusable()
                .focused($wordsFocused)
                .luttyOwnsKeys(.delete, focused: wordsFocused)
                .onKeyPress(.escape) {
                    if transcript.review != nil {
                        transcript.dismissReview()
                        return .handled
                    }
                    if !transcript.selectedTokenIDs.isEmpty {
                        transcript.clearSelection()
                        return .handled
                    }
                    return .ignored
                }
                .onKeyPress(.delete) {
                    guard !transcript.selectedTokenIDs.isEmpty, transcript.review == nil else { return .ignored }
                    transcript.deleteSelectedWords()
                    return .handled
                }
            }

            if !transcript.selectedTokenIDs.isEmpty {
                selectionBar
            }

            HStack(spacing: 6) {
                LuttyIconButton(
                    title: "Remove Filler Words",
                    systemImage: "scissors",
                    detail: "Review suggested filler words such as “um” and “uh” before cutting.",
                    showsTitle: true
                ) {
                    transcript.openFillerReview()
                }
                .disabled(transcript.isBuildingReview || visible.isEmpty)
                .accessibilityIdentifier("lutty.text.transcript.removeFillers")

                LuttyIconButton(
                    title: "Remove Long Pauses",
                    systemImage: "scissors",
                    detail: "Review long silent pauses in the recording before cutting.",
                    showsTitle: true
                ) {
                    transcript.openPauseReview()
                }
                .disabled(transcript.isBuildingReview)
                .accessibilityIdentifier("lutty.text.transcript.removePauses")
            }

            if transcript.isBuildingReview {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Preparing cut suggestions…")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
            } else if let review = transcript.review {
                reviewPanel(review)
            }

            // Sound that runs past a cut can be heard over a picture that isn't its own.
            fileButtons(noWords: visible.isEmpty && !workspace.grade.timeline.hasTransitions)
        }
    }

    private func fileButtons(noWords: Bool) -> some View {
        let reason: String? = noWords ? "There are no words to save."
            : transcript.isSavingFile ? "Saving the last file." : nil
        return HStack(spacing: 6) {
            LuttyIconButton(
                title: "Save Captions…",
                systemImage: "captions.bubble",
                detail: "Save captions timed to the edited video, as a WebVTT file.",
                showsTitle: true
            ) {
                transcript.saveFile(.vtt)
            }
            .luttyDisabled(reason: reason, title: "Save Captions")
            .accessibilityIdentifier("lutty.text.transcript.saveCaptions")

            LuttyIconButton(
                title: "Save Transcript…",
                systemImage: "doc.text",
                detail: "Save the words left in the edited video, with times, as a Markdown file.",
                showsTitle: true
            ) {
                transcript.saveFile(.markdown)
            }
            .luttyDisabled(reason: reason, title: "Save Transcript")
            .accessibilityIdentifier("lutty.text.transcript.saveTranscript")
        }
    }

    private var selectionBar: some View {
        let count = transcript.selectedTokenIDs.count
        return HStack(spacing: 6) {
            LuttyIconButton(
                title: count == 1 ? "Delete 1 Word" : "Delete \(count) Words",
                systemImage: "trash",
                detail: "Remove the selected words from picture and sound together. ⌘Z restores them.",
                role: .destructive,
                prominent: true,
                showsTitle: true
            ) {
                transcript.deleteSelectedWords()
            }
            .accessibilityIdentifier("lutty.text.transcript.deleteSelection")

            Button("Clear Selection") {
                transcript.clearSelection()
            }
            .buttonStyle(LuttyLinkButtonStyle(quiet: true))
            .optionTooltip("Clear Selection", detail: "Deselect the highlighted transcript words.")
            .accessibilityIdentifier("lutty.text.transcript.clearSelection")
        }
    }

    // MARK: - Review Panel

    private func reviewPanel(_ review: TranscriptReview) -> some View {
        let stale = transcript.isReviewStale
        let checkedCount = transcript.checkedEnabledProposals.count

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if review.kind == .pauses {
                let pauseBinding = Binding<Double>(
                    get: { transcript.minimumPauseSeconds },
                    set: { transcript.updateMinimumPause($0) }
                )
                LuttyInlineSliderRow(
                    title: "Minimum Pause",
                    value: pauseBinding,
                    range: TranscriptReview.minimumPauseRange,
                    resetTo: TranscriptReview.defaultMinimumPauseSeconds,
                    step: 0.1,
                    readout: { String(format: "%.1f s", $0) },
                    labelWidth: 96,
                    undoable: false
                )
                .accessibilityIdentifier("lutty.text.transcript.minPause")
            }

            if stale {
                HStack(spacing: 6) {
                    Text("The timeline changed since these suggestions were built.")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Refresh Suggestions") {
                        transcript.refreshReview()
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .optionTooltip("Refresh Suggestions", detail: "Rebuild cut suggestions for the updated timeline.")
                    .accessibilityIdentifier("lutty.text.transcript.refresh")
                }
            }

            if review.kind == .fillers && !review.fillerSuggestionsAvailable {
                LuttyRowNote("Filler suggestions unavailable for this language.", font: LuttyTheme.captionFont)
            } else if review.proposals.isEmpty {
                LuttyRowNote(
                    review.kind == .fillers
                        ? "No filler words found in this clip."
                        : review.kind == .pauses
                            ? "No pauses longer than \(String(format: "%.1f", transcript.minimumPauseSeconds)) s found."
                            : "No cuts available for the selected words.",
                    font: LuttyTheme.captionFont
                )
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(review.proposals) { proposal in
                        proposalRow(proposal)
                    }
                }
            }

            HStack(spacing: 6) {
                Button("Cancel") {
                    transcript.dismissReview()
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .optionTooltip("Cancel", detail: "Close the review list without cutting the clip.")
                .accessibilityIdentifier("lutty.text.transcript.reviewCancel")

                Spacer(minLength: 0)

                Button(checkedCount == 1 ? "Apply 1 Cut" : "Apply \(checkedCount) Cuts") {
                    transcript.applyCheckedProposals()
                }
                .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
                .disabled(stale || checkedCount == 0)
                .optionTooltip(
                    "Apply Cuts",
                    detail: "Remove the ticked spans from picture and sound as one undoable edit."
                )
                .accessibilityIdentifier("lutty.text.transcript.reviewApply")
            }
        }
        .padding(LuttyTheme.rowSpacing)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(LuttyTheme.surface)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.text.transcript.review")
    }

    private func proposalRow(_ proposal: TranscriptCutProposal) -> some View {
        let isChecked = transcript.checkedProposalIDs.contains(proposal.id)
        let isAuditioning = transcript.auditioningProposalID == proposal.id
        let timeText = TranscriptWordListView.formatTimestamp(proposal.editedRange.start.seconds, showHundredths: true)
        let framesText = proposal.frames == 1 ? "1 frame" : "\(proposal.frames) frames"
        let durationText = String(format: "%.2f s", proposal.durationSeconds)

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Toggle(isOn: Binding(
                    get: { transcript.checkedProposalIDs.contains(proposal.id) },
                    set: { _ in transcript.toggleProposal(proposal.id) }
                )) {
                    HStack(spacing: 6) {
                        Text(timeText)
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)

                        Text(proposal.label)
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(proposal.enabled ? LuttyTheme.primary : LuttyTheme.muted)
                            .lineLimit(1)
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(!proposal.enabled)
                .optionTooltip(
                    isChecked ? "Exclude Cut" : "Include Cut",
                    detail: proposal.blockedReason ?? "Choose whether to remove \(proposal.label) at \(timeText)."
                )
                .accessibilityLabel("\(proposal.label) at \(timeText), \(framesText)")

                Spacer(minLength: 0)

                Text("\(framesText) · \(durationText)")
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)

                Button {
                    transcript.toggleAudition(for: proposal)
                } label: {
                    Label(isAuditioning ? "Stop" : "Listen", systemImage: isAuditioning ? "stop.fill" : "play.fill")
                        .font(LuttyTheme.captionFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .optionTooltip(
                    isAuditioning ? "Stop Listening" : "Listen",
                    detail: "Play 0.3 s before through 0.3 s after this proposed cut."
                )
                .accessibilityLabel(isAuditioning ? "Stop listening to \(proposal.label)" : "Listen to \(proposal.label) at \(timeText)")
            }

            if !proposal.contextBefore.isEmpty || !proposal.contextAfter.isEmpty {
                Text("\(proposal.contextBefore) [\(proposal.label)] \(proposal.contextAfter)"
                    .trimmingCharacters(in: .whitespaces))
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let reason = proposal.blockedReason {
                Text(reason)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.warning)
            } else if proposal.requiresEstimatedAcknowledgement {
                Text("Estimated timing or touches neighbouring speech — listen before applying.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
    }

    // MARK: - Formatting

    private var selectedLanguageTitle: String {
        if transcript.selectedLanguage == "auto" { return "System Default" }
        return localeDisplayName(Locale(identifier: transcript.selectedLanguage))
    }

    private func localeDisplayName(_ locale: Locale) -> String {
        Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
    }
}

/// Isolates `@Observable` `workspace.playhead` reads so playback frames only binary-search the active word
/// instead of re-evaluating the surrounding inspector controls or review state.
@MainActor
private struct TranscriptWordListView: View {
    let workspace: Workspace
    let visibleTokens: [ProjectedTranscriptToken]
    let selectedTokenIDs: Set<String>
    let followPlayhead: Bool
    let onSelectToken: (String, Bool) -> Void

    var body: some View {
        let activeID = TranscriptEditor.activeTokenID(at: workspace.playhead, in: visibleTokens)
        ScrollViewReader { proxy in
            ScrollView {
                LuttyFlowLayout(spacing: 4, rowSpacing: 4) {
                    ForEach(visibleTokens) { item in
                        wordChip(item, isActive: activeID == item.id, isSelected: selectedTokenIDs.contains(item.id))
                            .id(item.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(LuttyTheme.rowSpacing)
            }
            .frame(minHeight: 88, maxHeight: 190)
            .background {
                RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                    .fill(LuttyTheme.surface)
            }
            .onChange(of: activeID) { _, current in
                guard followPlayhead, let current else { return }
                luttyWithAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo(current, anchor: .center)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.text.transcript.words")
    }

    private func wordChip(_ item: ProjectedTranscriptToken, isActive: Bool, isSelected: Bool) -> some View {
        let timeText = item.editedRange.map { Self.formatTimestamp($0.start.seconds) } ?? "00:00"
        let estimated = item.token.precision != .word
            || (item.token.confidence ?? 0.0) < TranscriptAnalyzer.directCutConfidenceThreshold
        return Button {
            let extending = NSEvent.modifierFlags.contains(.shift)
            onSelectToken(item.id, extending)
        } label: {
            Text(item.token.text)
                .font(LuttyTheme.secondaryFont.weight(isActive ? .semibold : .regular))
                .foregroundStyle(isSelected ? LuttyTheme.accentInk : (isActive ? LuttyTheme.accent : LuttyTheme.primary))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(isSelected ? LuttyTheme.accent : (isActive ? LuttyTheme.elevated : Color.clear))
                }
        }
        .buttonStyle(.plain)
        .optionTooltip(
            item.token.text,
            detail: "\(timeText) — Click to seek, Shift-click to extend selection."
                + (estimated ? " Timing is estimated." : "")
        )
        .accessibilityLabel("\(item.token.text), \(timeText)" + (estimated ? ", estimated timing" : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    static func formatTimestamp(_ seconds: Double, showHundredths: Bool = false) -> String {
        let clamped = seconds.isFinite ? max(0, seconds) : 0
        let mins = Int(clamped) / 60
        let rem = clamped - Double(mins * 60)
        if showHundredths {
            return String(format: "%02d:%05.2f", mins, rem)
        }
        return String(format: "%02d:%02d", mins, Int(rem))
    }
}

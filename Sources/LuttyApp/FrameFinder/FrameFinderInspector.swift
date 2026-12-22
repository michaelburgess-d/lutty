import AppKit
import LuttyCore
import LuttyDesignSystem
import LuttySemantic
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Temporary Find Frames Inspector

/// Temporary inspector that replaces the current tab's inspector while Find Frames is open
/// and restores the previous inspector on close.
@MainActor
struct FrameFinderInspector: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var controller: FrameFinderController
    let inspectorWidth: CGFloat

    @StateObject private var dropTargeted = BoolBox(false)
    @StateObject private var advancedTimingOpen = BoolBox(false)
    @StateObject private var weightsSectionOpen = BoolBox(false)
    @StateObject private var deliveryOptionsOpen = BoolBox(false)
    @StateObject private var creditOptionsOpen = BoolBox(false)
    @StateObject private var treatmentsOpen = BoolBox(false)
    @FocusState private var subtitleSearchFocused: Bool
    @FocusState private var timeFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            inspectorHeader
            ScrollView {
                VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
                    statusBanners
                    locateSection
                    windowAndPickSection
                    deliverySection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, LuttyTheme.paneInset)
                .padding(.top, 10)
                .padding(.bottom, LuttyTheme.paneInset)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .overlay {
            if dropTargeted.value {
                RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius)
                    .strokeBorder(LuttyTheme.accent, lineWidth: 2)
                    .background(
                        RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius)
                            .fill(LuttyTheme.accent.opacity(0.08))
                    )
                    .padding(6)
                    .allowsHitTesting(false)
                    .overlay {
                        Text("Drop SRT or WebVTT subtitles to search")
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background {
                                Capsule().fill(LuttyTheme.elevated)
                            }
                    }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let subtitleURL = urls.first(where: {
                let ext = $0.pathExtension.lowercased()
                return ext == "srt" || ext == "vtt"
            }) else {
                return false
            }
            controller.loadExternalSubtitleFile(subtitleURL)
            return true
        } isTargeted: { targeted in
            dropTargeted.value = targeted
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Find Frames inspector")
        .accessibilityIdentifier("lutty.frameFinder.inspector")
    }

    // MARK: - Masthead

    private var inspectorHeader: some View {
        let metrics = LuttyTheme.mastheadMetrics(forInspectorWidth: inspectorWidth)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "film.stack")
                        .font(LuttyTheme.mastheadIconFont(for: metrics))
                        .foregroundStyle(LuttyTheme.accent)
                        .accessibilityHidden(true)
                    Text("Find Frames")
                        .font(LuttyTheme.mastheadFont(for: metrics))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 4)

                Button {
                    workspace.closeFrameFinder()
                } label: {
                    Image(systemName: "xmark")
                        .font(LuttyTheme.iconSmallFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 24, height: 24)
                        .background {
                            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                .fill(LuttyTheme.surface)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
                .accessibilityLabel("Close Find Frames")
                .accessibilityIdentifier("lutty.frameFinder.close")
                .optionTooltip("Close Find Frames", detail: "Return to the previous inspector and media selector (Esc).")
            }

            if let source = controller.activeSourceURL {
                HStack(spacing: 6) {
                    Text(source.lastPathComponent)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if controller.hasTimelineEdits {
                        LuttyStatusPill(
                            controller.renderMode == .edited ? "Edited clock" : "Source clock",
                            tint: controller.renderMode == .edited ? LuttyTheme.accent : LuttyTheme.secondary
                        )
                    }
                }
            }
        }
        .padding(.horizontal, LuttyTheme.paneInset)
        .padding(.top, LuttyPaneMasthead.verticalPadding + 2)
        .padding(.bottom, 6)
    }

    // MARK: - Quiet Dismissable Status Banners

    @ViewBuilder
    private var statusBanners: some View {
        if let notice = controller.noticeMessage {
            quietBanner(
                severity: .info,
                message: notice,
                dismiss: { controller.noticeMessage = nil }
            )
        }
        if let error = controller.planError {
            quietBanner(
                severity: .error,
                message: error,
                dismiss: { controller.clearPlanError() }
            )
        }
        if let exportError = controller.exportError {
            quietBanner(
                severity: .error,
                message: exportError,
                dismiss: { controller.clearExportError() }
            )
        }
        if let plan = controller.currentPlan, !plan.warnings.isEmpty, !controller.planWarningsDismissed {
            quietBanner(
                severity: .warning,
                message: plan.warnings.joined(separator: " "),
                dismiss: { controller.planWarningsDismissed = true }
            )
        }
        if let completion = controller.lastExportCompletion {
            exportCompletionBanner(completion)
        }
    }

    private func quietBanner(
        severity: LuttyNoticeSeverity,
        message: String,
        dismiss: @escaping () -> Void
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: severity.defaultSystemImage)
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(severity.tint)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(message)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
            .accessibilityLabel("Dismiss notice")
            .optionTooltip("Dismiss", detail: "Dismiss this notice.")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(LuttyTheme.surface)
        }
    }

    private func exportCompletionBanner(_ completion: FrameExportCompletion) -> some View {
        let headline: String = if completion.sheetURL != nil && completion.stillCount == 0 {
            "Saved labelled contact sheet."
        } else if completion.stillCount == 1 {
            "Exported 1 still."
        } else {
            "Exported \(completion.stillCount) stills."
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(LuttyTheme.iconSmallFont)
                    .foregroundStyle(LuttyTheme.success)
                    .accessibilityHidden(true)
                Text(headline)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                Spacer(minLength: 4)
                Button("Reveal in Finder") {
                    controller.revealLastExportInFinder()
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .optionTooltip("Reveal in Finder", detail: "Show the exported stills in Finder.")
                Button {
                    controller.clearLastExportCompletion()
                } label: {
                    Image(systemName: "xmark")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
                .accessibilityLabel("Dismiss export notice")
                .optionTooltip("Dismiss", detail: "Dismiss this export completion notice.")
            }
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius)
                .fill(LuttyTheme.surface)
        }
    }

    // MARK: - 1. Locate Section

    private var locateSection: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttyGroupLabel("LOCATE")

            LuttySegments(
                title: "Locate mode",
                selection: $controller.locateMode,
                choices: FrameLocateMode.allCases.map { LuttyChoice($0, $0.title) },
                showsTitle: true,
                symbol: { $0.symbol },
                detail: { mode in
                    switch mode {
                    case .subtitles: "Search dialogue from an embedded subtitle track or dropped SRT/VTT file."
                    case .time: "Jump to exact timestamps, comma-separated picks, or a time range."
                    case .moments: "Pick frames around marked Moments on this clip."
                    }
                }
            )
            .accessibilityIdentifier("lutty.frameFinder.locateMode")

            switch controller.locateMode {
            case .subtitles:
                subtitlesLocateView
            case .time:
                timeLocateView
            case .moments:
                momentsLocateView
            }
        }
    }

    // MARK: Subtitles Locate

    private var subtitlesLocateView: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                LuttyPicker(
                    "Subtitles",
                    selection: Binding(
                        get: { controller.selectedSubtitleSource },
                        set: { controller.selectSubtitleSource($0) }
                    ),
                    choices: controller.availableSubtitleSources.map { LuttyChoice($0, $0.displayTitle) },
                    showsTitle: false,
                    accessibilityTitle: "Subtitle track or sidecar file"
                )
                .optionTooltip(
                    "Subtitle Source",
                    detail: "Choose an embedded subtitle stream or a same-name SRT/VTT sidecar. Sources are kept separate."
                )

                Button("Open SRT…") {
                    controller.chooseSubtitleFilePanel()
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .accessibilityIdentifier("lutty.frameFinder.openSRT")
                .optionTooltip("Open Subtitle File", detail: "Choose an external .srt or .vtt file, or drop one onto this pane.")
            }

            if controller.loadingSubtitles {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading subtitles…")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }

            if !controller.loadedSubtitles.warnings.isEmpty && !controller.subtitleWarningsDismissed {
                quietBanner(
                    severity: .warning,
                    message: controller.loadedSubtitles.warnings.prefix(3).joined(separator: " "),
                    dismiss: { controller.subtitleWarningsDismissed = true }
                )
            }

            if let error = controller.subtitleSearchError {
                Text(error)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.error)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if controller.loadedSubtitles.cues.isEmpty && !controller.loadingSubtitles {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Drop an .srt or .vtt file here, or choose an embedded subtitle track above.")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                        .fill(LuttyTheme.surface)
                }
            } else {
                LuttySearchField(
                    "Search dialogue…",
                    text: $controller.subtitleQuery,
                    accessibilityIdentifier: "lutty.frameFinder.subtitleSearch",
                    focusBinding: $subtitleSearchFocused,
                    onSubmit: { controller.commitFocusedSubtitleMatch() }
                )
                .onKeyPress(.upArrow) {
                    controller.moveSubtitleSelection(by: -1)
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    controller.moveSubtitleSelection(by: 1)
                    return .handled
                }

                HStack(spacing: 6) {
                    LuttyChip(
                        "Regex",
                        detail: "Treat the search query as a regular expression.",
                        isSelected: controller.subtitleRegex
                    ) {
                        controller.subtitleRegex.toggle()
                    }
                    LuttyChip(
                        "Adjacent",
                        detail: "Match phrases split across two adjacent subtitle cues.",
                        isSelected: controller.subtitleAdjacent
                    ) {
                        controller.subtitleAdjacent.toggle()
                    }
                    Spacer(minLength: 4)
                    if controller.subtitleMatches.count > 1 {
                        Button("All \(controller.subtitleMatches.count) matches") {
                            controller.selectAllSubtitleMatches()
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .accessibilityIdentifier("lutty.frameFinder.allMatches")
                        .optionTooltip(
                            "Select All Matches",
                            detail: "Include all \(controller.subtitleMatches.count) matching cues for batch review."
                        )
                    }
                }

                LuttyFormRow("Anchor") {
                    LuttySegments(
                        title: "Cue anchor",
                        selection: $controller.cueAnchor,
                        choices: FrameCueAnchor.allCases.map { LuttyChoice($0, $0.title) },
                        showsTitle: true,
                        detail: { anchor in
                            switch anchor {
                            case .start: "Anchor sampling at the start of the subtitle cue."
                            case .middle: "Anchor sampling at the midpoint of the subtitle cue (default)."
                            case .end: "Anchor sampling at the end of the subtitle cue, useful for reactions."
                            }
                        }
                    )
                    .frame(width: 196)
                }

                subtitleResultsList
            }
        }
    }

    private var subtitleResultsList: some View {
        let matches = controller.subtitleMatches
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(matches.isEmpty ? "No matching cues" : "\(matches.count) \(matches.count == 1 ? "cue" : "cues") · \(controller.selectedSubtitleMatchIDs.count) selected")
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer()
                Text("⇧-click range · ⌘-click multi")
                    .font(LuttyTheme.microFont)
                    .foregroundStyle(LuttyTheme.muted)
            }

            if !matches.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(matches.prefix(200)) { row in
                            FrameSubtitleMatchRowView(
                                row: row,
                                query: controller.subtitleQuery,
                                isRegex: controller.subtitleRegex,
                                subtitleOffset: controller.subtitleOffsetSeconds,
                                isSelected: controller.selectedSubtitleMatchIDs.contains(row.id),
                                isFocused: controller.focusedSubtitleMatchID == row.id,
                                isExpanded: controller.expandedSubtitleMatchIDs.contains(row.id),
                                onSelect: { modifiers in
                                    controller.selectSubtitleMatch(row, modifiers: modifiers)
                                },
                                onToggleExpand: {
                                    controller.toggleExpandedSubtitleContext(row.id)
                                }
                            )
                        }
                    }
                }
                .frame(maxHeight: 196)
            }
        }
    }

    // MARK: Time Locate

    private var timeLocateView: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if controller.windowKind == .range {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("From")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .frame(width: 34, alignment: .leading)
                        TextField("00:00.000", text: $controller.rangeStartText)
                            .textFieldStyle(.plain)
                            .font(LuttyTheme.secondaryFont.monospaced())
                            .monospacedDigit()
                            .padding(.horizontal, 8)
                            .frame(height: LuttyTheme.formControlHeight)
                            .background {
                                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                                    .fill(LuttyTheme.canvas)
                            }
                            .onSubmit { controller.scheduleAutoPlan(immediate: true) }
                            .accessibilityLabel("Range start time")
                        Button("Playhead") {
                            controller.setRangeStartToPlayhead()
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .optionTooltip("Set Start to Playhead", detail: "Set range start to the current playhead time.")
                    }

                    HStack(spacing: 6) {
                        Text("To")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .frame(width: 34, alignment: .leading)
                        TextField("00:05.000", text: $controller.rangeEndText)
                            .textFieldStyle(.plain)
                            .font(LuttyTheme.secondaryFont.monospaced())
                            .monospacedDigit()
                            .padding(.horizontal, 8)
                            .frame(height: LuttyTheme.formControlHeight)
                            .background {
                                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                                    .fill(LuttyTheme.canvas)
                            }
                            .onSubmit { controller.scheduleAutoPlan(immediate: true) }
                            .accessibilityLabel("Range end time")
                        Button("Playhead") {
                            controller.setRangeEndToPlayhead()
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .optionTooltip("Set End to Playhead", detail: "Set range end to the current playhead time.")
                    }
                }
            } else {
                HStack(spacing: 6) {
                    TextField("62.125 or 05:40.375", text: $controller.timeInputText)
                        .textFieldStyle(.plain)
                        .font(LuttyTheme.secondaryFont.monospaced())
                        .monospacedDigit()
                        .focused($timeFieldFocused)
                        .padding(.horizontal, 8)
                        .frame(height: LuttyTheme.formControlHeight)
                        .background {
                            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                                .fill(LuttyTheme.canvas)
                        }
                        .onSubmit { controller.seekToTimeInput() }
                        .accessibilityLabel("Time or comma-separated times")
                        .accessibilityIdentifier("lutty.frameFinder.timeInput")

                    Button("Seek") {
                        controller.seekToTimeInput()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Seek to Time", detail: "Seek the preview to the entered time (seconds, MM:SS.mmm, or HH:MM:SS.mmm).")
                }

                HStack(spacing: 6) {
                    Button("Use Playhead") {
                        controller.usePlayheadForTime()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Use Playhead", detail: "Copy the current playhead time into the time field.")

                    Button("+ Add Point") {
                        controller.addTimePointFromInput()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Add Time Point", detail: "Add entered timestamp(s) to a multi-point pick list.")

                    Button("+ Playhead") {
                        controller.addPlayheadAsTimePoint()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Add Playhead to List", detail: "Append the current playhead timestamp to the pick list.")
                }

                if !controller.timePoints.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Pinned Times (\(controller.timePoints.count))")
                                .font(LuttyTheme.captionFont.weight(.medium))
                                .foregroundStyle(LuttyTheme.secondary)
                            Spacer()
                            Button("Clear") {
                                controller.clearTimePoints()
                            }
                            .buttonStyle(.plain)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.accent)
                            .optionTooltip("Clear Pinned Times", detail: "Remove all listed timestamps.")
                        }
                        LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                            ForEach(controller.timePoints) { point in
                                HStack(spacing: 4) {
                                    Text(point.label)
                                        .font(LuttyTheme.captionFont.monospaced())
                                        .monospacedDigit()
                                        .foregroundStyle(LuttyTheme.primary)
                                    Button {
                                        controller.removeTimePoint(point.id)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(LuttyTheme.microFont.weight(.semibold))
                                            .foregroundStyle(LuttyTheme.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Remove \(point.label)")
                                    .optionTooltip("Remove Timestamp", detail: "Remove \(point.label) from the pick list.")
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background {
                                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                        .fill(LuttyTheme.surface)
                                }
                            }
                        }
                    }
                }
            }

            if let error = controller.timeParseError {
                Text(error)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Moments Locate

    private var momentsLocateView: some View {
        let moments = controller.availableMoments
        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                Button("+ Add Moment") {
                    controller.addMomentAtPlayhead()
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .disabled(!workspace.canAddMoment)
                .accessibilityIdentifier("lutty.frameFinder.addMoment")
                .optionTooltip("Add Moment at Playhead", detail: "Persist an undoable Moment at the current playhead (M).")

                Button("Prev") {
                    workspace.navigateMoment(forward: false)
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .disabled(moments.isEmpty)
                .optionTooltip("Previous Moment", detail: "Jump to the previous Moment.")

                Button("Next") {
                    workspace.navigateMoment(forward: true)
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .disabled(moments.isEmpty)
                .optionTooltip("Next Moment", detail: "Jump to the next Moment.")

                Spacer(minLength: 4)

                LuttyChip(
                    controller.momentsKeptOnly ? "Kept only" : "All moments",
                    detail: "Toggle between kept Moments only or kept plus suggested Moments.",
                    isSelected: controller.momentsKeptOnly
                ) {
                    controller.momentsKeptOnly.toggle()
                }
            }

            LuttyFormRow("Moment Use") {
                LuttySegments(
                    title: "Moment scope",
                    selection: $controller.momentsScope,
                    choices: FrameMomentsScope.allCases.map { LuttyChoice($0, $0.title) },
                    showsTitle: true,
                    detail: { scope in
                        switch scope {
                        case .point: "Use the exact marked point (independent of the Moment's 2 s before / 3 s after span)."
                        case .wholeRange: "Sample across the Moment's entire stored range."
                        }
                    }
                )
                .frame(width: 196)
            }

            if moments.isEmpty {
                Text("No \(controller.momentsKeptOnly ? "kept " : "")Moments on this clip yet. Press M over visible footage or click + Add Moment.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                            .fill(LuttyTheme.surface)
                    }
            } else {
                HStack {
                    Text("\(moments.count) \(moments.count == 1 ? "moment" : "moments") · \(controller.selectedMomentIDs.count) selected")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                    Spacer()
                    if moments.count > 1 {
                        Button("All \(moments.count)") {
                            controller.selectAllMoments()
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .optionTooltip("Select All Moments", detail: "Sample around every listed Moment.")
                    }
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(moments) { moment in
                            let selected = controller.selectedMomentIDs.contains(moment.id)
                            let projection = controller.momentProjection(for: moment)
                            let cutAway = controller.renderMode == .edited && projection?.time == nil
                            Button {
                                controller.selectMomentRow(moment, modifiers: NSEvent.modifierFlags)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                                        .font(LuttyTheme.captionFont)
                                        .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(FrameSearch.timecode(moment.sourceTime.seconds))
                                                .font(LuttyTheme.captionFont.monospaced().weight(.semibold))
                                                .monospacedDigit()
                                                .foregroundStyle(LuttyTheme.primary)
                                            if let label = moment.label, !label.isEmpty {
                                                Text(label)
                                                    .font(LuttyTheme.captionFont)
                                                    .foregroundStyle(LuttyTheme.primary)
                                                    .lineLimit(1)
                                            }
                                            Spacer(minLength: 2)
                                            if cutAway {
                                                LuttyStatusPill("Cut", tint: LuttyTheme.warning)
                                            } else if moment.state == .suggested {
                                                LuttyStatusPill("Suggested", tint: LuttyTheme.secondary)
                                            }
                                        }
                                        Text("\(FrameSearch.timecode(moment.sourceStart.seconds)) – \(FrameSearch.timecode(moment.sourceEnd.seconds))")
                                            .font(LuttyTheme.microFont.monospaced())
                                            .monospacedDigit()
                                            .foregroundStyle(LuttyTheme.muted)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background {
                                    LuttyTheme.optionSurface(selected: selected, cornerRadius: LuttyTheme.fieldCornerRadius)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
                            .accessibilityLabel("Moment at \(FrameSearch.timecode(moment.sourceTime.seconds)), \(selected ? "selected" : "not selected")\(cutAway ? ", cut from edited timeline" : "")")
                            .optionTooltip("Select Moment", detail: "Click to preview, Shift-click for a range, or Command-click to toggle.")
                        }
                    }
                }
                .frame(maxHeight: 164)
            }
        }
    }

    // MARK: - 2. Window & Smart Pick Section

    private var windowAndPickSection: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttyGroupLabel("WINDOW & PICK")

            LuttySegments(
                title: "Window mode",
                selection: $controller.windowKind,
                choices: controller.availableWindowKinds.map { LuttyChoice($0, $0.title) },
                showsTitle: true,
                detail: { kind in
                    switch kind {
                    case .exact: "Capture one exact frame at the anchor."
                    case .sequence: "Start at the anchor and advance by a fixed number of source frames."
                    case .around: "Sample before and after the anchor."
                    case .duringCue: "Stay inside the subtitle cue duration."
                    case .range: "Sample across the full start-to-end range."
                    case .wholeFilm: "Run smart ranking across the entire video."
                    }
                }
            )
            .accessibilityIdentifier("lutty.frameFinder.windowKind")

            if controller.windowKind == .around {
                aroundControls
            }
            if controller.windowKind == .sequence {
                sequenceControls
            } else if (controller.renderMode == .edited || controller.pickMode.isSmart)
                        && (controller.locateMode != .moments || controller.momentsScope == .point) {
                Text("For a frame sequence, select Sample and Source.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let summary = controller.activeRulerSummary {
                FrameFinderWindowRuler(
                    summary: summary,
                    playheadSeconds: controller.currentClockTime(workspace: workspace),
                    picks: controller.reviewItems,
                    inspectedID: controller.inspectedPickID,
                    onSeek: { seconds in
                        if controller.renderMode == .edited {
                            workspace.stopTransport()
                            workspace.scrub(to: seconds, precise: true)
                        } else {
                            controller.seekViewer(toSourceTime: seconds)
                        }
                    },
                    onDragEndpoint: { leading, seconds in
                        controller.applyRulerEndpointDrag(leading: leading, toSeconds: seconds)
                    }
                )
            }

            // Pick mode (Sample vs Smart Pick modes)
            LuttyPicker(
                "Pick Mode",
                selection: $controller.pickMode,
                choices: FrameSmartPickMode.allCases.map { LuttyChoice($0, $0.title) },
                accessibilityTitle: "Frame pick mode"
            )
            .accessibilityIdentifier("lutty.frameFinder.pickMode")
            .optionTooltip("Pick Mode", detail: controller.pickMode.summary)

            if controller.windowKind != .exact && controller.windowKind != .sequence {
                countAndDistributionControls
            }

            if controller.pickMode.isSmart {
                smartPickOptionsView
            }

            // Render Clock & Frame FX
            LuttyFormRow("Render") {
                LuttySegments(
                    title: "Render mode",
                    selection: $controller.renderMode,
                    choices: FrameRenderClockMode.allCases.map { LuttyChoice($0, $0.title) },
                    showsTitle: true,
                    detail: { mode in
                        switch mode {
                        case .source: "Render unmodified source frames using original source timestamps."
                        case .edited: "Render with current grade, crop, overlays, and timeline cuts."
                        }
                    }
                )
                .frame(width: 170)
            }

            if controller.renderMode == .edited {
                Toggle("Include Frame FX", isOn: $controller.includeFrameFX)
                    .font(LuttyTheme.secondaryFont)
                    .accessibilityLabel("Include Frame FX")
                    .optionTooltip("Include Frame FX", detail: "Apply temporal denoise, motion blur, or super-resolution settings during export.")
            }

            // Advanced Timing disclosure (σ, seed, sync offsets) — collapsed by default
            FrameFinderDisclosureBox(
                title: controller.samplesInterval ? "Timing, σ & Sync" : "Timing & Sync",
                detail: advancedTimingSummary,
                isOpen: $advancedTimingOpen.value
            ) {
                advancedTimingControls
            }
        }
    }

    private var aroundControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack {
                LuttyChip(
                    controller.symmetricWindow ? "Symmetric ±" : "Before / After",
                    detail: "Switch between symmetric ± seconds around the anchor or independent Before and After windows.",
                    isSelected: !controller.symmetricWindow
                ) {
                    controller.symmetricWindow.toggle()
                }
                Spacer()
                Text(
                    controller.symmetricWindow
                        ? "±\(String(format: "%.1f", controller.beforeSeconds)) s"
                        : "-\(String(format: "%.1f", controller.beforeSeconds)) s / +\(String(format: "%.1f", controller.afterSeconds)) s"
                )
                .font(LuttyTheme.captionFont.monospaced())
                .monospacedDigit()
                .foregroundStyle(LuttyTheme.secondary)
            }

            if controller.symmetricWindow {
                LuttySlider(
                    title: "Around",
                    value: $controller.beforeSeconds,
                    range: 0.2...30.0,
                    step: 0.1,
                    readout: String(format: "±%.1f s", controller.beforeSeconds),
                    resetTo: 2.5
                )
            } else {
                LuttySlider(
                    title: "Before",
                    value: $controller.beforeSeconds,
                    range: 0.0...30.0,
                    step: 0.1,
                    readout: String(format: "%.1f s", controller.beforeSeconds),
                    resetTo: 2.5
                )
                LuttySlider(
                    title: "After",
                    value: $controller.afterSeconds,
                    range: 0.0...30.0,
                    step: 0.1,
                    readout: String(format: "%.1f s", controller.afterSeconds),
                    resetTo: 2.5
                )
            }
        }
    }

    private var sequenceControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            sequenceNumber("Count / Target", value: $controller.pickCount, maximum: 200,
                           label: "Frames per sequence")
            sequenceNumber("Step (frames)", value: $controller.sequenceStep, maximum: Int(Int32.max),
                           label: "Source frames per step")
            if controller.reviewItems.contains(where: { $0.pinned || $0.manuallyReplaced || !$0.included }) {
                Text("Use Regenerate to update reviewed rows and choose whether to keep pinned frames.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(controller.sequenceStep == 1
                 ? "Consecutive source frames starting at each anchor."
                 : "Start at each anchor and advance \(controller.sequenceStep) source frames between picks.")
                .font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sequenceNumber(_ title: String, value: Binding<Int>, maximum: Int, label: String) -> some View {
        let bounded = Binding<Int>(get: { value.wrappedValue }, set: { value.wrappedValue = min(maximum, max(1, $0)) })
        return LuttyFormRow(title, field: true) {
            HStack(spacing: 8) {
                TextField(label, value: bounded, format: .number.grouping(.never))
                    .textFieldStyle(.plain)
                    .font(LuttyTheme.secondaryFont.monospaced())
                    .multilineTextAlignment(.trailing)
                    .padding(.horizontal, 8)
                    .frame(width: 100, height: LuttyTheme.formControlHeight)
                    .luttyInputSurface()
                    .accessibilityLabel(label)
                Stepper(label, value: bounded, in: 1...maximum)
                    .labelsHidden()
                    .accessibilityLabel(label)
                    .accessibilityValue("\(value.wrappedValue)")
            }
        }
    }

    private var countAndDistributionControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if controller.pickMode == .perShot {
                Toggle("Uncapped (all detected shots)", isOn: $controller.uncappedPerShot)
                    .font(LuttyTheme.secondaryFont)
                    .accessibilityLabel("Uncapped per-shot picks")
                    .optionTooltip("Uncapped Per Shot", detail: "Sets count to 0 so every detected shot yields a pick.")
            }

            if !(controller.pickMode == .perShot && controller.uncappedPerShot) {
                LuttyFormRow("Count / Target") {
                    HStack(spacing: 8) {
                        Text("\(controller.pickCount)")
                            .font(LuttyTheme.secondaryFont.monospaced().weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(LuttyTheme.primary)
                            .frame(minWidth: 28, alignment: .trailing)
                        Stepper(
                            "Pick count",
                            value: $controller.pickCount,
                            in: 1...200
                        )
                        .labelsHidden()
                        .accessibilityLabel("Frames per target")
                        .accessibilityValue("\(controller.pickCount)")
                        .optionTooltip("Count per Target", detail: "Number of frames sampled or ranked for each target.")
                    }
                }
            }

            if controller.pickMode == .sample {
                LuttyFormRow("Spacing") {
                    LuttySegments(
                        title: "Sampling distribution",
                        selection: $controller.distribution,
                        choices: FrameDistributionKind.allCases.map { LuttyChoice($0, $0.title) },
                        showsTitle: true,
                        detail: { dist in
                            switch dist {
                            case .uniform: "Evenly spaced bins across the full window (default)."
                            case .normal: "Concentrates picks near the centre of the window."
                            }
                        }
                    )
                    .frame(width: 170)
                }
            }
        }
    }

    private var smartPickOptionsView: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if controller.pickMode == .visual {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Describe what to look for…", text: $controller.visualPrompt)
                        .textFieldStyle(.plain)
                        .font(LuttyTheme.secondaryFont)
                        .padding(.horizontal, 8)
                        .frame(height: LuttyTheme.formControlHeight)
                        .background {
                            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                                .fill(LuttyTheme.canvas)
                        }
                        .onSubmit { controller.scheduleAutoPlan(immediate: true) }
                        .accessibilityLabel("Visual description")
                        .optionTooltip("Visual Description", detail: "Optional text prompt for matching frames visually.")

                    HStack(spacing: 6) {
                        Button(controller.referenceImageURL == nil ? "Reference Image…" : controller.referenceImageURL!.lastPathComponent) {
                            controller.chooseReferenceImagePanel()
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .optionTooltip("Reference Image", detail: "Choose a still image to visually match against.")

                        if controller.referenceImageURL != nil {
                            Button {
                                controller.referenceImageURL = nil
                                controller.scheduleAutoPlan(immediate: true)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(LuttyTheme.captionFont)
                                    .foregroundStyle(LuttyTheme.secondary)
                            }
                            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                            .accessibilityLabel("Clear reference image")
                            .optionTooltip("Clear Reference", detail: "Remove the reference image.")
                        }

                        Spacer(minLength: 4)
                        Button("Apply") {
                            controller.scheduleAutoPlan(immediate: true)
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .optionTooltip("Run Visual Match", detail: "Re-rank frames with the visual description and reference image.")
                    }
                }
            }

            if controller.pickMode == .personal {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Button("Add Favourites…") {
                            controller.addFavouriteImagesPanel(directories: false)
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .optionTooltip("Add Favourite Stills", detail: "Choose reference stills that represent your preferred look.")

                        Button("Add Folder…") {
                            controller.addFavouriteImagesPanel(directories: true)
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .optionTooltip("Add Favourites Folder", detail: "Add all images from a folder as Personal ranking references.")

                        if !controller.favouriteImageURLs.isEmpty {
                            Button("Clear") {
                                controller.clearFavouriteURLs()
                            }
                            .buttonStyle(.plain)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .optionTooltip("Clear Favourites", detail: "Remove all favourite reference images.")
                        }
                    }

                    if !controller.favouriteImageURLs.isEmpty {
                        Text("\(controller.favouriteImageURLs.count) favourite \(controller.favouriteImageURLs.count == 1 ? "image" : "images") loaded")
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                }
            }

            FrameFinderDisclosureBox(
                title: "Smart Weights & Limit",
                detail: controller.hasNonDefaultWeights ? "Custom" : "Default",
                isOpen: $weightsSectionOpen.value
            ) {
                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    LuttySlider(
                        title: "Quality",
                        value: $controller.weightQuality,
                        range: 0.0...2.0,
                        step: 0.05,
                        readout: String(format: "%.2f×", controller.weightQuality),
                        resetTo: 1.0,
                        onEditingChanged: { editing in
                            if !editing { controller.scheduleAutoPlan() }
                        }
                    )
                    LuttySlider(
                        title: "Relevance",
                        value: $controller.weightRelevance,
                        range: 0.0...2.0,
                        step: 0.05,
                        readout: String(format: "%.2f×", controller.weightRelevance),
                        resetTo: 1.0,
                        onEditingChanged: { editing in
                            if !editing { controller.scheduleAutoPlan() }
                        }
                    )
                    LuttySlider(
                        title: "Diversity",
                        value: $controller.weightDiversity,
                        range: 0.0...2.0,
                        step: 0.05,
                        readout: String(format: "%.2f×", controller.weightDiversity),
                        resetTo: 1.0,
                        onEditingChanged: { editing in
                            if !editing { controller.scheduleAutoPlan() }
                        }
                    )
                    LuttySlider(
                        title: "Proximity",
                        value: $controller.weightProximity,
                        range: 0.0...2.0,
                        step: 0.05,
                        readout: String(format: "%.2f×", controller.weightProximity),
                        resetTo: 1.0,
                        onEditingChanged: { editing in
                            if !editing { controller.scheduleAutoPlan() }
                        }
                    )

                    LuttyFormRow("Candidate Limit") {
                        HStack(spacing: 8) {
                            Text("\(controller.candidateLimit)")
                                .font(LuttyTheme.captionFont.monospaced())
                                .monospacedDigit()
                                .foregroundStyle(LuttyTheme.primary)
                            Stepper("Candidate limit", value: $controller.candidateLimit, in: 20...1200, step: 40)
                                .labelsHidden()
                                .onChange(of: controller.candidateLimit) { _, _ in
                                    controller.scheduleAutoPlan()
                                }
                                .accessibilityLabel("Maximum smart candidates per target")
                                .optionTooltip("Candidate Limit", detail: "Maximum frames analysed per target (default 600).")
                        }
                    }

                    if controller.hasNonDefaultWeights {
                        Button("Reset Weights") {
                            controller.resetSmartWeights()
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .optionTooltip("Reset Smart Weights", detail: "Restore quality, relevance, diversity, proximity, and candidate limit to defaults.")
                    }
                }
            }
        }
    }

    private var advancedTimingSummary: String? {
        var parts: [String] = []
        if controller.samplesInterval, controller.distribution == .normal,
           !controller.sigmaText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("σ \(controller.sigmaText)s")
        }
        if controller.samplesInterval && controller.useRandomSampling {
            parts.append("Seed \(controller.seedText)")
        }
        if abs(controller.subtitleOffsetSeconds) > 0.0005 {
            parts.append(String(format: "Sync %+.2fs", controller.subtitleOffsetSeconds))
        }
        if abs(controller.targetOffsetSeconds) > 0.0005 {
            parts.append(String(format: "Offset %+.2fs", controller.targetOffsetSeconds))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var advancedTimingControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if controller.samplesInterval && controller.distribution == .normal {
                LuttyFormRow("Normal σ (s)", field: true) {
                    TextField("Default width ÷ 6", text: $controller.sigmaText)
                        .textFieldStyle(.plain)
                        .font(LuttyTheme.secondaryFont.monospaced())
                        .monospacedDigit()
                        .padding(.horizontal, 8)
                        .frame(height: LuttyTheme.formControlHeight)
                        .background {
                            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                                .fill(LuttyTheme.canvas)
                        }
                        .onSubmit { controller.scheduleAutoPlan(immediate: true) }
                        .accessibilityLabel("Normal distribution sigma in seconds")
                }
            }

            if controller.samplesInterval {
                Toggle("Random draw (seeded)", isOn: $controller.useRandomSampling)
                    .font(LuttyTheme.secondaryFont)
                    .accessibilityLabel("Random draw with seed")
                    .optionTooltip("Random Draw", detail: "Draw reproducible random samples using the seed below instead of deterministic quantiles.")

                if controller.useRandomSampling {
                    LuttyFormRow("Seed", field: true) {
                        HStack(spacing: 6) {
                            TextField("42", text: $controller.seedText)
                                .textFieldStyle(.plain)
                                .font(LuttyTheme.secondaryFont.monospaced())
                                .monospacedDigit()
                                .padding(.horizontal, 8)
                                .frame(height: LuttyTheme.formControlHeight)
                                .background {
                                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                                        .fill(LuttyTheme.canvas)
                                }
                                .onSubmit { controller.scheduleAutoPlan(immediate: true) }
                                .accessibilityLabel("Random seed")
                            Button("Roll") {
                                controller.rollRandomSeed()
                            }
                            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                            .optionTooltip("New Seed", detail: "Generate a new random seed and resample.")
                        }
                    }
                }
            }

            if controller.locateMode == .subtitles || controller.credit.hasSubtitles {
                LuttySlider(
                    title: "Subtitle Sync",
                    value: $controller.subtitleOffsetSeconds,
                    range: -10.0...10.0,
                    step: 0.05,
                    readout: String(format: "%+.2f s", controller.subtitleOffsetSeconds),
                    resetTo: 0.0
                )
            }

            LuttySlider(
                title: "Target Offset",
                value: $controller.targetOffsetSeconds,
                range: -10.0...10.0,
                step: 0.05,
                readout: String(format: "%+.2f s", controller.targetOffsetSeconds),
                resetTo: 0.0
            )
        }
    }

    // MARK: - 3. Delivery Section

    private static let creditFontChoices = FrameCredit.fontFamilies.map { LuttyChoice($0, $0) }

    private func fontPicker(_ label: String, family: Binding<String?>) -> some View {
        LuttyPicker(
            label,
            selection: Binding<String>(
                get: { family.wrappedValue ?? FrameCredit.defaultFont },
                set: { family.wrappedValue = $0 == FrameCredit.defaultFont ? nil : $0 }
            ),
            choices: Self.creditFontChoices
        )
    }

    private var creditControls: some View {
        FrameFinderDisclosureBox(
            title: "Credits & Subtitles",
            detail: controller.activeCredit == nil ? "Off" : "On",
            isOpen: $creditOptionsOpen.value
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                LuttyFormRow("Title", field: true) {
                    TextField("Film (year)", text: $controller.credit.title)
                        .textFieldStyle(.plain)
                        .font(LuttyTheme.secondaryFont)
                        .padding(.horizontal, 8)
                        .frame(height: LuttyTheme.formControlHeight)
                        .background {
                            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius).fill(LuttyTheme.canvas)
                        }
                        .accessibilityLabel("Film title and year")
                        .accessibilityIdentifier("lutty.frameFinder.creditTitle")
                }
                Text("The title and elapsed time appear at the top right. Leave the title blank to omit both.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if controller.activeCredit?.title.isEmpty == false {
                    fontPicker("Credit Font", family: $controller.credit.creditFont)
                        .accessibilityIdentifier("lutty.frameFinder.creditFont")
                }

                HStack(spacing: 6) {
                    LuttyPicker(
                        "Subtitle",
                        selection: Binding(get: { controller.creditSource }, set: { controller.selectCreditSource($0) }),
                        choices: controller.availableCreditSources.map { LuttyChoice($0, $0.displayTitle) },
                        showsTitle: true,
                        accessibilityTitle: "Burn in active subtitles"
                    )
                    .optionTooltip("Credit Subtitle", detail: "Centre up to two lines at the bottom of each frame. Choose None to omit subtitles.")
                    Button("Open…") { controller.chooseSubtitleFilePanel(forCredit: true) }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .accessibilityLabel("Open credit subtitles")
                }
                if controller.selectedSubtitleSource != .none && controller.creditSource != controller.selectedSubtitleSource {
                    Button("Use selected subtitles") { controller.selectCreditSource(controller.selectedSubtitleSource) }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                }
                if controller.credit.hasSubtitles {
                    fontPicker("Subtitle Font", family: $controller.credit.subtitleFont)
                        .accessibilityIdentifier("lutty.frameFinder.subtitleFont")
                }
                if controller.activeCredit != nil {
                    LuttySlider(
                        title: "Text Size",
                        value: $controller.credit.scale,
                        range: 0.75...1.5,
                        step: 0.05,
                        readout: String(format: "%.0f%%", controller.credit.scale * 100),
                        resetTo: 1.0
                    )
                }
            }
        }
    }

    private var deliverySection: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttyGroupLabel(
                "DELIVER",
                detail: controller.uniqueIncludedCount > 0 ? "\(controller.uniqueIncludedCount) unique" : nil
            )

            // Format & Destination
            LuttyFormRow("Format") {
                LuttySegments(
                    title: "Still format",
                    selection: $controller.outputFormat,
                    choices: FrameOutputFormat.allCases.map { LuttyChoice($0, $0.title) },
                    showsTitle: true,
                    detail: { fmt in
                        switch fmt {
                        case .png: "Lossless full-resolution PNG stills (default)."
                        case .jpeg: "High-quality JPEG stills."
                        }
                    }
                )
                .frame(width: 150)
            }

            if !controller.sheetOnly {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Destination")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                        Text(controller.destinationDirectory?.lastPathComponent ?? "Choose folder…")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Button("Choose…") {
                        controller.chooseDestinationDirectoryPanel()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Choose Destination", detail: "Select the folder where stills and frames.json will be written.")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background {
                    RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                        .fill(LuttyTheme.surface)
                }
            }

            FrameFinderDisclosureBox(
                title: "Still Colour & Looks",
                detail: controller.treatment.summary,
                isOpen: $treatmentsOpen.value
            ) {
                FrameTreatmentControls(controller: controller)
            }

            creditControls

            FrameFinderDisclosureBox(
                title: "Contact Sheet, Manifest & Plan",
                detail: deliverySummary,
                isOpen: $deliveryOptionsOpen.value
            ) {
                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    Toggle("Write labelled contact sheet", isOn: $controller.includeContactSheet)
                        .font(LuttyTheme.secondaryFont)
                        .disabled(controller.sheetOnly)
                        .accessibilityLabel("Write labelled contact sheet")
                        .optionTooltip("Labelled Contact Sheet", detail: "Generate a labelled contact sheet alongside the stills.")

                    Toggle("Contact sheet only (skip individual stills)", isOn: $controller.sheetOnly)
                        .font(LuttyTheme.secondaryFont)
                        .accessibilityLabel("Export contact sheet only")
                        .optionTooltip("Contact Sheet Only", detail: "Write only the labelled contact sheet image without individual still files.")

                    if controller.includeContactSheet || controller.sheetOnly {
                        HStack(spacing: 6) {
                            Text(controller.customSheetURL?.lastPathComponent ?? "Default filename")
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 4)
                            Button("Sheet Path…") {
                                controller.chooseCustomSheetPanel()
                            }
                            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                            .optionTooltip("Choose Sheet Path", detail: "Set a custom output path for the contact sheet.")
                        }
                    }

                    Toggle("Include dialogue text in manifest", isOn: $controller.includeTextInManifest)
                        .font(LuttyTheme.secondaryFont)
                        .accessibilityLabel("Include dialogue text in frames.json manifest")
                        .optionTooltip("Include Dialogue in Manifest", detail: "Store matched dialogue in frames.json independently of the text on each still.")

                    HStack(spacing: 6) {
                        Button("Save Plan…") {
                            controller.savePlanToFile()
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .disabled(!controller.canExport)
                        .optionTooltip("Save Plan", detail: "Save the reviewed selection to picks.json for exact CLI or app replay.")

                        Button("Load Plan…") {
                            controller.loadPlanFromFile()
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .optionTooltip("Load Plan", detail: "Load a saved picks.json file into the review strip.")
                    }
                }
            }

            // Primary CTA (strictly ONE prominent solid accent button in the inspector!)
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                if controller.exporting {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Exporting frames…")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.primary)
                        Spacer()
                        Button("Cancel") {
                            controller.cancelExport()
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .optionTooltip("Cancel Export", detail: "Cancel the running frame export job.")
                    }
                    .padding(10)
                    .background {
                        RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                            .fill(LuttyTheme.surface)
                    }
                } else {
                    Button {
                        controller.startExport()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.up")
                                .font(LuttyTheme.iconSmallFont.weight(.semibold))
                                .accessibilityHidden(true)
                            Text(controller.primaryExportTitle)
                                .font(LuttyTheme.secondaryFont.weight(.semibold))
                                .monospacedDigit()
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: true))
                    .disabled(!controller.canExport)
                    .accessibilityIdentifier("lutty.frameFinder.export")
                    .optionTooltip(
                        controller.primaryExportTitle,
                        detail: "Export the included stills with any chosen credits as a cancellable background job."
                    )
                }

                Button {
                    controller.copyCLICommand()
                } label: {
                    Label("Copy CLI Command", systemImage: "terminal")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(LuttyButtonStyle(prominent: false))
                .disabled(!controller.canExport)
                .accessibilityIdentifier("lutty.frameFinder.copyCLI")
                .optionTooltip(
                    "Copy CLI Command",
                    detail: "Copy the equivalent lutty-cli command (recipe when untouched, exact times or saved plan after review)."
                )
            }
        }
    }

    private var deliverySummary: String? {
        var parts: [String] = []
        if controller.sheetOnly {
            parts.append("Sheet only")
        } else if controller.includeContactSheet {
            parts.append("Contact sheet")
        }
        if controller.includeTextInManifest {
            parts.append("With text")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Subtitle Result Row with Highlighted Matches & Adjacent Context

@MainActor
private struct FrameSubtitleMatchRowView: View {
    let row: FrameSubtitleMatchRow
    let query: String
    let isRegex: Bool
    let subtitleOffset: Double
    let isSelected: Bool
    let isFocused: Bool
    let isExpanded: Bool
    let onSelect: (NSEvent.ModifierFlags) -> Void
    let onToggleExpand: () -> Void

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let adjustedStart = max(0, row.start + subtitleOffset)
        let adjustedEnd = max(adjustedStart, row.end + subtitleOffset)
        let cueLabel = row.number.map { "#\($0)" } ?? "ID \(row.primaryCueID)"

        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 6) {
                Button {
                    onSelect(NSEvent.modifierFlags)
                } label: {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
                            .padding(.top, 2)
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(FrameSearch.timecode(adjustedStart))
                                    .font(LuttyTheme.captionFont.monospaced().weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(LuttyTheme.primary)
                                Text("– \(FrameSearch.timecode(adjustedEnd))")
                                    .font(LuttyTheme.microFont.monospaced())
                                    .monospacedDigit()
                                    .foregroundStyle(LuttyTheme.muted)
                                Spacer(minLength: 2)
                                Text(cueLabel)
                                    .font(LuttyTheme.microFont.monospaced())
                                    .monospacedDigit()
                                    .foregroundStyle(LuttyTheme.muted)
                            }
                            Text(highlightedText(row.text, query: query, regex: isRegex))
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.primary)
                                .lineLimit(isExpanded ? 6 : 2)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
                .accessibilityLabel("Cue \(cueLabel) at \(FrameSearch.timecode(adjustedStart)), \(row.text), \(isSelected ? "selected" : "not selected")")

                if row.precedingCue != nil || row.followingCue != nil {
                    Button {
                        onToggleExpand()
                    } label: {
                        Text(isExpanded ? "Less" : "Ctx")
                            .font(LuttyTheme.microFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background {
                                RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius)
                                    .fill(LuttyTheme.canvas)
                            }
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
                    .accessibilityLabel(isExpanded ? "Hide adjacent lines" : "Show adjacent lines")
                    .optionTooltip("Adjacent Context", detail: "Show the neighbouring subtitle lines before and after this cue.")
                }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 3) {
                    if let prev = row.precedingCue {
                        contextLine(prefix: "Prev", cue: prev)
                    }
                    if let next = row.followingCue {
                        contextLine(prefix: "Next", cue: next)
                    }
                }
                .padding(.leading, 20)
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            let shape = RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
            let emphasise = differentiateWithoutColor || contrast == .increased
            ZStack {
                shape.fill(isSelected ? LuttyTheme.elevated : LuttyTheme.surface)
                if isFocused {
                    shape.strokeBorder(
                        emphasise ? LuttyTheme.primary : LuttyTheme.accent.opacity(0.45),
                        lineWidth: emphasise ? 1.5 : 1
                    )
                }
            }
        }
    }

    private func contextLine(prefix: String, cue: FrameCue) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(prefix)
                .font(LuttyTheme.microFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.muted)
                .frame(width: 28, alignment: .leading)
            Text(cue.text.replacingOccurrences(of: "\n", with: " "))
                .font(LuttyTheme.microFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func highlightedText(_ source: String, query: String, regex: Bool) -> AttributedString {
        let cleaned = source.replacingOccurrences(of: "\n", with: " ")
        var attr = AttributedString(cleaned)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return attr }

        let nsText = cleaned as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        var ranges: [NSRange] = []
        if regex {
            if let expr = try? NSRegularExpression(pattern: trimmed, options: [.caseInsensitive]) {
                ranges = expr.matches(in: cleaned, range: fullRange).map(\.range)
            }
        } else {
            var searchRange = fullRange
            while searchRange.location < nsText.length {
                let found = nsText.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange)
                if found.location == NSNotFound { break }
                ranges.append(found)
                let nextLoc = found.location + max(1, found.length)
                searchRange = NSRange(location: nextLoc, length: nsText.length - nextLoc)
            }
        }

        for nsRange in ranges {
            if let swiftRange = Range(nsRange, in: cleaned),
               let attrRange = Range(swiftRange, in: attr) {
                attr[attrRange][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = LuttyTheme.accent
                attr[attrRange].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        return attr
    }
}

// MARK: - Interactive Mini Window Ruler

/// Compact ruler shading the subtitle/moment duration, drawing resolved picks as ticks,
/// a taller playhead indicator, and draggable window endpoints.
@MainActor
private struct FrameFinderWindowRuler: View {
    let summary: FrameFinderController.RulerSummary
    let playheadSeconds: Double
    let picks: [FrameReviewItem]
    let inspectedID: Int?
    let onSeek: (Double) -> Void
    let onDragEndpoint: (Bool, Double) -> Void

    @StateObject private var activeHandle = ValueBox<Int>(0) // 0 = none, 1 = leading, 2 = trailing, 3 = scrub
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        let span = max(0.001, summary.spanEnd - summary.spanStart)
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                let xFor: (Double) -> CGFloat = { seconds in
                    let frac = (seconds - summary.spanStart) / span
                    return min(width, max(0, CGFloat(frac) * width))
                }
                let secondsFor: (CGFloat) -> Double = { x in
                    let frac = Double(min(width, max(0, x)) / width)
                    return summary.spanStart + frac * span
                }

                let winX0 = xFor(summary.windowStart)
                let winX1 = xFor(summary.windowEnd)
                let playheadX = xFor(playheadSeconds)

                ZStack(alignment: .leading) {
                    // Base track
                    RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius)
                        .fill(LuttyTheme.canvas)
                        .frame(height: 22)

                    // Shaded subtitle / moment duration
                    if let cs = summary.cueStart, let ce = summary.cueEnd, ce > cs {
                        let cx0 = xFor(cs)
                        let cx1 = xFor(ce)
                        RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius)
                            .fill(LuttyTheme.secondary.opacity(0.24))
                            .frame(width: max(3, cx1 - cx0), height: 14)
                            .offset(x: cx0)
                    }

                    // Active sampling window band
                    if winX1 > winX0 + 1 {
                        RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius)
                            .fill(LuttyTheme.accent.opacity(0.20))
                            .overlay {
                                RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius)
                                    .strokeBorder(LuttyTheme.accent.opacity(differentiateWithoutColor ? 0.9 : 0.45), lineWidth: 1)
                            }
                            .frame(width: max(4, winX1 - winX0), height: 22)
                            .offset(x: winX0)
                    }

                    // Pick ticks
                    ForEach(picks) { item in
                        let tx = xFor(item.pick.time)
                        let isInspected = item.id == inspectedID
                        let tickHeight: CGFloat = isInspected ? 20 : (item.included ? 14 : 8)
                        VStack(spacing: 0) {
                            if isInspected || item.pinned {
                                Circle()
                                    .fill(item.included ? LuttyTheme.primary : LuttyTheme.muted)
                                    .frame(width: 4, height: 4)
                            }
                            Rectangle()
                                .fill(item.included ? LuttyTheme.primary : LuttyTheme.muted)
                                .frame(width: isInspected ? 2 : 1.5, height: tickHeight)
                        }
                        .offset(x: tx - 2)
                    }

                    // Taller playhead indicator (distinguishable by height + top triangle/cap without colour)
                    VStack(spacing: 0) {
                        RoundedRectangle(cornerRadius: LuttyTheme.schematicCornerRadius)
                            .fill(LuttyTheme.warning)
                            .frame(width: 7, height: 4)
                        Rectangle()
                            .fill(LuttyTheme.warning)
                            .frame(width: 2, height: 28)
                    }
                    .offset(x: playheadX - 3.5)

                    // Draggable endpoints
                    if summary.isDraggable {
                        endpointHandle(x: winX0)
                        endpointHandle(x: winX1)
                    }
                }
                .frame(height: 32)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if activeHandle.value == 0 {
                                if summary.isDraggable {
                                    let distL = abs(value.startLocation.x - winX0)
                                    let distR = abs(value.startLocation.x - winX1)
                                    if distL <= 10 && distL <= distR {
                                        activeHandle.value = 1
                                    } else if distR <= 10 {
                                        activeHandle.value = 2
                                    } else {
                                        activeHandle.value = 3
                                    }
                                } else {
                                    activeHandle.value = 3
                                }
                            }
                            let t = secondsFor(value.location.x)
                            switch activeHandle.value {
                            case 1: onDragEndpoint(true, t)
                            case 2: onDragEndpoint(false, t)
                            default: onSeek(t)
                            }
                        }
                        .onEnded { _ in
                            activeHandle.value = 0
                        }
                )
            }
            .frame(height: 32)

            HStack {
                Text(FrameSearch.timecode(summary.windowStart))
                    .font(LuttyTheme.microFont.monospaced())
                    .monospacedDigit()
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer()
                Text("Anchor \(FrameSearch.timecode(summary.anchorTime))")
                    .font(LuttyTheme.microFont.monospaced())
                    .monospacedDigit()
                    .foregroundStyle(LuttyTheme.muted)
                Spacer()
                Text(FrameSearch.timecode(summary.windowEnd))
                    .font(LuttyTheme.microFont.monospaced())
                    .monospacedDigit()
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
        .padding(8)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(LuttyTheme.surface)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Sampling window ruler")
        .accessibilityValue("Window from \(FrameSearch.timecode(summary.windowStart)) to \(FrameSearch.timecode(summary.windowEnd)), \(picks.count) picks")
        .optionTooltip(
            "Sampling Ruler",
            detail: summary.isDraggable
                ? "Drag window handles to adjust start and end, or click to scrub the playhead. Shaded bar marks the cue duration."
                : "Shows cue duration, resolved frame ticks, and playhead. Click to seek."
        )
    }

    private func endpointHandle(x: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: LuttyTheme.schematicCornerRadius)
            .fill(LuttyTheme.primary)
            .frame(width: 4, height: 18)
            .offset(x: x - 2)
    }
}

// MARK: - Local Lightweight Collapsible Section (Outside LuttySectionRegistry)

@MainActor
private struct FrameFinderDisclosureBox<Content: View>: View {
    let title: String
    var detail: String? = nil
    @Binding var isOpen: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                luttyWithAnimation(.easeInOut(duration: 0.14)) {
                    isOpen.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text(title)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Image(systemName: "chevron.right")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 10)
                .frame(minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
            .accessibilityLabel(detail.map { "\(title), \($0)" } ?? title)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            .optionTooltip(title, detail: isOpen ? "Collapse \(title.lowercased())." : "Expand \(title.lowercased()).")

            if isOpen {
                content()
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    .padding(.top, 4)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .fill(LuttyTheme.surface)
        }
    }
}

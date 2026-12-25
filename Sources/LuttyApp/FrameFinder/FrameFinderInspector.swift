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
    @StateObject private var advancedOpen = BoolBox(false)
    @StateObject private var deliveryOptionsOpen = BoolBox(false)
    @StateObject private var creditOptionsOpen = BoolBox(false)
    @StateObject private var treatmentsOpen = BoolBox(false)
    @FocusState private var subtitleSearchFocused: Bool
    @FocusState private var timeFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            inspectorHeader
            exportHeader
                .padding(.horizontal, LuttyTheme.paneInset)
                .padding(.bottom, 6)
            if workspace.supportsCollections {
                addToCollectionControl
                    .padding(.horizontal, LuttyTheme.paneInset)
                    .padding(.bottom, 6)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
                    statusBanners
                    locateSection
                    whichFramesSection
                    saveAsSection
                    advancedSection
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

                LuttyCloseButton(
                    label: "Close Find Frames",
                    detail: "Goes back to what you were doing. The frames you chose stay until you open another video.",
                    accessibilityIdentifier: "lutty.frameFinder.close",
                    action: workspace.closeFrameFinder
                )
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
                            controller.renderMode == .edited ? "Edited times" : "Original times",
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

    // MARK: - Export, Always in View

    private var exportHeader: some View {
        PrimaryActionHeader(
            title: controller.primaryExportTitle,
            systemImage: "square.and.arrow.up",
            consequence: controller.exportConsequence,
            blockedReason: exportBlockedReason,
            identifier: "lutty.frameFinder.export",
            running: exportRunning
        ) {
            controller.startExport()
        }
        .banner { exportBanner }
    }

    private var addToCollectionControl: some View {
        let count = controller.uniqueIncludedCount
        let noun = count == 1 ? "Frame" : "Frames"
        let title = count > 0 ? "Add \(count) \(noun) to Collection" : "Add to Collection"
        let emptyTitle = count > 0 ? "Add \(count) \(noun) to New Collection…" : "Add to New Collection…"
        let disabledReason: String? = if controller.planning {
            "Wait for frame search to finish."
        } else if controller.planError != nil {
            "Fix the problem below first."
        } else if count == 0 {
            "Tick at least one frame under the preview first."
        } else {
            nil
        }
        return CollectionAddTrigger(
            collections: workspace.collections,
            title: title,
            emptyTitle: emptyTitle,
            detail: "Adds the ticked frames to a collection with their Film and Book looks.",
            fillsWidth: true,
            disabledReason: disabledReason,
            identifier: "lutty.frameFinder.addToCollection",
            onChooseExisting: { id in
                workspace.collections.addFromFindFrames(controller: controller, to: id)
            },
            onNewCollection: {
                workspace.collections.promptNewCollection(pendingFindFrames: true)
            }
        )
    }

    @ViewBuilder
    private var exportBanner: some View {
        if let error = controller.exportError {
            LuttyBanner(
                severity: .error,
                title: "The frames weren’t exported",
                message: error,
                actionTitle: controller.sheetOnly ? nil : "Choose Another Folder…",
                action: controller.sheetOnly ? nil : { controller.chooseDestinationDirectoryPanel() },
                dismissal: .dismiss { controller.clearExportError() }
            )
        } else if let completion = controller.lastExportCompletion {
            LuttyBanner(
                title: exportedHeadline(completion),
                message: exportedPlace(completion),
                systemImage: "checkmark.circle",
                actionTitle: "Show in Finder",
                action: { controller.revealLastExportInFinder() },
                dismissal: .dismiss { controller.clearLastExportCompletion() }
            )
        }
    }

    private func exportedPlace(_ completion: FrameExportCompletion) -> String {
        if let directory = completion.directory { return "In “\(directory.lastPathComponent)”." }
        if let sheet = completion.sheetURL { return "Saved as \(sheet.lastPathComponent)." }
        return ""
    }

    private var exportRunning: PrimaryActionHeader.Running? {
        guard controller.exporting else { return nil }
        let done = controller.exportedCount, total = controller.exportTotal
        return .init(
            title: done == 0 ? "Getting ready" : "Saving \(done) of \(total)",
            fraction: done > 0 && total > 0 ? Double(done) / Double(total) : nil,
            cancelDetail: "Stops this export. No files are kept from it.",
            cancel: controller.cancelExport
        )
    }

    private var exportBlockedReason: PrimaryActionHeader.BlockedReason? {
        if controller.canExport { return nil }
        if controller.planning { return .init(message: "Finding frames…") }
        if controller.planError != nil { return .init(message: "Fix the problem below to export") }
        if controller.reviewItems.isEmpty {
            return .init(message: "Find frames first", detail: "Choose where to look. The frames appear under the preview.")
        }
        return .init(message: "Tick at least one frame under the preview")
    }

    private func exportedHeadline(_ completion: FrameExportCompletion) -> String {
        if completion.sheetURL != nil && completion.stillCount == 0 { return "Exported a contact sheet" }
        return completion.stillCount == 1 ? "Exported 1 frame" : "Exported \(completion.stillCount) frames"
    }

    // MARK: - Notices

    @ViewBuilder
    private var statusBanners: some View {
        if let notice = controller.noticeMessage {
            LuttyBanner(message: notice, dismissal: .dismiss { controller.noticeMessage = nil })
        }
        if let error = controller.planError {
            LuttyBanner(severity: .error, message: error, dismissal: .dismiss { controller.clearPlanError() })
        }
        if !controller.planWarningsDismissed {
            let problems = controller.planProblems
            if !problems.isEmpty {
                LuttyBanner(severity: .warning, message: problems.joined(separator: " "),
                            dismissal: .dismiss { controller.planWarningsDismissed = true })
            }
        }
    }

    // MARK: - 1. Where

    private var locateSection: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttyGroupLabel("1  Where")

            LuttySegments(
                title: "Where to look",
                selection: $controller.locateMode,
                choices: FrameLocateMode.allCases.map { LuttyChoice($0, $0.title) },
                showsTitle: true,
                symbol: { $0.symbol },
                detail: { mode in
                    switch mode {
                    case .subtitles: "Look at the moment a word or line is spoken, using the video’s subtitles."
                    case .time: "Look at times you type, or between two times."
                    case .moments: "Look around the moments you marked in this video."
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
                    accessibilityTitle: "Subtitles to search"
                )
                .optionTooltip(
                    "Subtitles",
                    detail: "Use subtitles inside the video, or an SRT or VTT file with the same name beside it."
                )

                Button("Open File…") {
                    controller.chooseSubtitleFilePanel()
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .accessibilityIdentifier("lutty.frameFinder.openSRT")
                .optionTooltip("Open Subtitle File", detail: "Choose an SRT or VTT file, or drop one here.")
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
                LuttyBanner(
                    severity: .warning,
                    message: controller.loadedSubtitles.warnings.prefix(3).joined(separator: " "),
                    dismissal: .dismiss { controller.subtitleWarningsDismissed = true }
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
                    Text("Drop an SRT or VTT file here, or choose subtitles above.")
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
                        "Across Lines",
                        detail: "Also finds words split between two subtitle lines.",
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
                            detail: "Finds frames at all \(controller.subtitleMatches.count) matching lines."
                        )
                    }
                }

                LuttyFormRow("Moment") {
                    LuttySegments(
                        title: "Moment in the line",
                        selection: $controller.cueAnchor,
                        choices: FrameCueAnchor.allCases.map { LuttyChoice($0, $0.title) },
                        showsTitle: true,
                        detail: { anchor in
                            switch anchor {
                            case .start: "Look at the start of the line."
                            case .middle: "Look at the middle of the line."
                            case .end: "Look at the end of the line, where reactions often are."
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
                Text(matches.isEmpty ? "No matching lines" : "\(matches.count) \(matches.count == 1 ? "line" : "lines") · \(controller.selectedSubtitleMatchIDs.count) selected")
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer()
                Text("⇧ or ⌘-click for more")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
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
                        .optionTooltip("Set Start to Playhead", detail: "Starts looking at the playhead.")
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
                        .optionTooltip("Set End to Playhead", detail: "Stops looking at the playhead.")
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

                    Button("Go") {
                        controller.seekToTimeInput()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Go to Time", detail: "Shows this time in the preview. Type seconds, or minutes and seconds such as 5:40.")
                }

                HStack(spacing: 6) {
                    Button("Use Playhead") {
                        controller.usePlayheadForTime()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Use Playhead", detail: "Fills in the time at the playhead.")

                    Button("Add Time") {
                        controller.addTimePointFromInput()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Add Time", detail: "Adds the time you typed to a list, so you can look at several.")

                    Button("Add Playhead") {
                        controller.addPlayheadAsTimePoint()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Add Playhead", detail: "Adds the time at the playhead to the list.")
                }

                if !controller.timePoints.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Times (\(controller.timePoints.count))")
                                .font(LuttyTheme.captionFont.weight(.medium))
                                .foregroundStyle(LuttyTheme.secondary)
                            Spacer()
                            Button("Clear") {
                                controller.clearTimePoints()
                            }
                            .buttonStyle(LuttyLinkButtonStyle())
                            .optionTooltip("Clear Times", detail: "Empties the list.")
                        }
                        LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                            ForEach(controller.timePoints) { point in
                                HStack(spacing: 4) {
                                    Text(point.label)
                                        .font(LuttyTheme.captionFont.monospaced())
                                        .monospacedDigit()
                                        .foregroundStyle(LuttyTheme.primary)
                                    LuttyCloseButton(label: "Remove \(point.label)", detail: "Takes this time off the list.") {
                                        controller.removeTimePoint(point.id)
                                    }
                                }
                                .padding(.leading, 7)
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
                Button("Add Moment") {
                    controller.addMomentAtPlayhead()
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .disabled(!workspace.canAddMoment)
                .accessibilityIdentifier("lutty.frameFinder.addMoment")
                .optionTooltip("Add Moment at Playhead", detail: "Marks this place in the video, so you can come back to it.",
                               action: .addMoment)

                Button("Previous") {
                    workspace.navigateMoment(forward: false)
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .disabled(moments.isEmpty)
                .optionTooltip("Previous Moment", detail: "Shows the moment before this one.", action: .previousMoment)

                Button("Next") {
                    workspace.navigateMoment(forward: true)
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .disabled(moments.isEmpty)
                .optionTooltip("Next Moment", detail: "Shows the moment after this one.", action: .nextMoment)

                Spacer(minLength: 4)

                LuttyChip(
                    "Kept Only",
                    detail: "Leaves out moments Lutty suggested and you haven’t kept.",
                    isSelected: controller.momentsKeptOnly
                ) {
                    controller.momentsKeptOnly.toggle()
                }
            }

            LuttyFormRow("Look at") {
                LuttySegments(
                    title: "Look at",
                    selection: $controller.momentsScope,
                    choices: FrameMomentsScope.allCases.map { LuttyChoice($0, $0.title) },
                    showsTitle: true,
                    detail: { scope in
                        switch scope {
                        case .point: "Only the marked point."
                        case .wholeRange: "Everything from the moment’s start to its end."
                        }
                    }
                )
                .frame(width: 196)
            }

            if moments.isEmpty {
                Text("No \(controller.momentsKeptOnly ? "kept " : "")moments in this video yet. Find a place you like and click Add Moment.")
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
                        .optionTooltip("Select All Moments", detail: "Finds frames at every moment in the list.")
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
                                            .font(LuttyTheme.captionFont.monospaced())
                                            .monospacedDigit()
                                            .foregroundStyle(LuttyTheme.secondary)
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
                            .optionTooltip("Select Moment", detail: "Shows this moment. Shift-click or Command-click to choose several.")
                        }
                    }
                }
                .frame(maxHeight: 164)
            }
        }
    }

    // MARK: - 2. Which Frames

    private var whichFramesSection: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttyGroupLabel("2  Which Frames")

            LuttySegments(
                title: "Search around it",
                selection: $controller.windowKind,
                choices: controller.availableWindowKinds.map { LuttyChoice($0, $0.title) },
                showsTitle: true,
                detail: { kind in
                    switch kind {
                    case .exact: "The one frame at that moment."
                    case .sequence: "Several frames one after another, starting at that moment."
                    case .around: "A few seconds before and after that moment."
                    case .duringCue: "Only while the line is spoken."
                    case .range: "Everything between the start and the end."
                    case .wholeFilm: "The whole video."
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
                Text("To take frames one after another, choose By Time and the Original look.")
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

            LuttyPicker(
                "Which frames",
                selection: $controller.pickMode,
                choices: FrameSmartPickMode.allCases.map { LuttyChoice($0, $0.title) }
            )
            .accessibilityIdentifier("lutty.frameFinder.pickMode")
            .optionTooltip("Which Frames", detail: controller.pickMode.summary)

            if controller.windowKind != .exact && controller.windowKind != .sequence {
                countAndDistributionControls
            }

            if controller.pickMode.isSmart {
                smartPickOptionsView
            }

        }
    }

    /// How saved frames look: as filmed, or with this video's edits.
    @ViewBuilder
    private var lookControls: some View {
        LuttyFormRow("Look") {
            LuttySegments(
                title: "Look",
                selection: $controller.renderMode,
                choices: FrameRenderClockMode.allCases.map { LuttyChoice($0, $0.title) },
                showsTitle: true,
                detail: { mode in
                    switch mode {
                    case .source: "As filmed, without your edits. Times are the original video’s."
                    case .edited: "With your colour, crop, text and cuts. Times are the edited video’s."
                    }
                }
            )
            .frame(width: 170)
        }

        if controller.renderMode == .edited {
            Toggle("Include Frame FX", isOn: $controller.includeFrameFX)
                .font(LuttyTheme.secondaryFont)
                .optionTooltip("Include Frame FX", detail: "Adds this video’s noise reduction, motion blur and enlarging. Exporting takes longer.")
        }
    }

    private var aroundControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack {
                LuttyChip(
                    "Different Before and After",
                    detail: "Sets the time before and after the moment separately.",
                    isSelected: !controller.symmetricWindow
                ) {
                    controller.symmetricWindow.toggle()
                }
                Spacer()
                Text(
                    controller.symmetricWindow
                        ? "±\(String(format: "%.1f", controller.beforeSeconds)) s"
                        : "−\(String(format: "%.1f", controller.beforeSeconds)) s / +\(String(format: "%.1f", controller.afterSeconds)) s"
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
            sequenceNumber("How many", value: $controller.pickCount, maximum: 200,
                           label: "How many frames")
            sequenceNumber("Take one in every", value: $controller.sequenceStep, maximum: Int(Int32.max),
                           label: "Take one frame in every")
            if controller.reviewItems.contains(where: { $0.pinned || $0.manuallyReplaced || !$0.included }) {
                Text("You have already chosen frames. Click Find Again to update them; you can keep the ones you pinned.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(controller.sequenceStep == 1
                 ? "Every frame, one after another, from each moment."
                 : "One frame in every \(controller.sequenceStep), from each moment.")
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
                    .optionTooltip(label, detail: "Type a number, or use the arrows.")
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
                Toggle("Every shot", isOn: $controller.uncappedPerShot)
                    .font(LuttyTheme.secondaryFont)
                    .optionTooltip("Every Shot", detail: "Finds a frame in every shot, however many there are.")
            }

            if !(controller.pickMode == .perShot && controller.uncappedPerShot) {
                LuttyFormRow("How many") {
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
                        .accessibilityLabel("How many frames")
                        .accessibilityValue("\(controller.pickCount)")
                        .optionTooltip("How Many", detail: "How many frames to find at each moment.")
                    }
                }
            }

            if controller.pickMode == .sample {
                LuttyFormRow("Spacing") {
                    LuttySegments(
                        title: "Spacing",
                        selection: $controller.distribution,
                        choices: FrameDistributionKind.allCases.map { LuttyChoice($0, $0.title) },
                        showsTitle: true,
                        detail: { dist in
                            switch dist {
                            case .uniform: "The same time between frames."
                            case .normal: "More frames near the middle, fewer at the ends."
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
                    TextField("Describe what to look for, such as a red car", text: $controller.visualPrompt)
                        .textFieldStyle(.plain)
                        .font(LuttyTheme.secondaryFont)
                        .padding(.horizontal, 8)
                        .frame(height: LuttyTheme.formControlHeight)
                        .background {
                            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                                .fill(LuttyTheme.canvas)
                        }
                        .onSubmit { controller.scheduleAutoPlan(immediate: true) }
                        .accessibilityLabel("What to look for")
                        .optionTooltip("What to Look For", detail: "Lutty looks for frames that match these words. Nothing leaves this Mac.")

                    HStack(spacing: 6) {
                        Button(controller.referenceImageURL == nil ? "Match a Picture…" : controller.referenceImageURL!.lastPathComponent) {
                            controller.chooseReferenceImagePanel()
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .optionTooltip("Match a Picture", detail: "Finds frames that look like a picture you choose.")

                        if controller.referenceImageURL != nil {
                            LuttyCloseButton(label: "Stop Matching This Picture", detail: "Goes back to matching only your words.") {
                                controller.referenceImageURL = nil
                                controller.scheduleAutoPlan(immediate: true)
                            }
                        }

                        Spacer(minLength: 4)
                        Button("Find") {
                            controller.scheduleAutoPlan(immediate: true)
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .optionTooltip("Find", detail: "Looks again with these words and this picture.")
                    }
                    if let note = controller.planNote {
                        LuttyRowNote(note, font: LuttyTheme.captionFont)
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
                        .optionTooltip("Add Favourites", detail: "Choose pictures you like. Lutty finds frames that look like them.")

                        Button("Add Folder…") {
                            controller.addFavouriteImagesPanel(directories: true)
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .optionTooltip("Add Folder", detail: "Uses every picture in a folder.")

                        if !controller.favouriteImageURLs.isEmpty {
                            Button("Clear") {
                                controller.clearFavouriteURLs()
                            }
                            .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                            .optionTooltip("Clear Favourites", detail: "Forgets these pictures. The files stay where they are.")
                        }
                    }

                    if !controller.favouriteImageURLs.isEmpty {
                        Text("\(controller.favouriteImageURLs.count) \(controller.favouriteImageURLs.count == 1 ? "picture" : "pictures") to match")
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                }
            }

        }
    }

    private var qualityControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyGroupLabel("What Makes a Good Frame", detail: controller.hasNonDefaultWeights ? "Changed" : nil)
            LuttySlider(
                title: "Sharp",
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
                title: "Matches words",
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
                title: "Varied",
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
                title: "Close to the moment",
                value: $controller.weightProximity,
                range: 0.0...2.0,
                step: 0.05,
                readout: String(format: "%.2f×", controller.weightProximity),
                resetTo: 1.0,
                onEditingChanged: { editing in
                    if !editing { controller.scheduleAutoPlan() }
                }
            )

            LuttyFormRow("Frames to check") {
                HStack(spacing: 8) {
                    Text("\(controller.candidateLimit)")
                        .font(LuttyTheme.captionFont.monospaced())
                        .monospacedDigit()
                        .foregroundStyle(LuttyTheme.primary)
                    Stepper("Frames to check", value: $controller.candidateLimit, in: 20...1200, step: 40)
                        .labelsHidden()
                        .onChange(of: controller.candidateLimit) { _, _ in
                            controller.scheduleAutoPlan()
                        }
                        .accessibilityLabel("Frames to check at each moment")
                        .optionTooltip("Frames to Check", detail: "How many frames Lutty looks at for each moment. More takes longer and can find better ones. It starts at 600.")
                }
            }

            if controller.hasNonDefaultWeights {
                Button("Reset") {
                    controller.resetSmartWeights()
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .accessibilityLabel("Reset what makes a good frame")
                .optionTooltip("Reset", detail: "Puts these sliders and Frames to check back to how they started.")
            }
        }
    }

    // MARK: - Advanced

    /// Names what is set in Advanced, so a closed section never hides a change.
    private var advancedDetail: String? {
        let changed = (controller.locateMode == .subtitles && controller.subtitleRegex)
            || (controller.pickMode.isSmart && controller.hasNonDefaultWeights)
            || (controller.samplesInterval && controller.useRandomSampling)
            || (controller.samplesInterval && controller.distribution == .normal
                && !controller.sigmaText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            || abs(controller.subtitleOffsetSeconds) > 0.0005
            || abs(controller.targetOffsetSeconds) > 0.0005
        return changed ? "Changed" : nil
    }

    private var advancedSection: some View {
        LuttyDisclosure("Advanced", id: "video.frames.advanced", detail: advancedDetail, expanded: $advancedOpen.value) {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                if controller.locateMode == .subtitles {
                    Toggle("Use a regular expression", isOn: $controller.subtitleRegex)
                        .font(LuttyTheme.secondaryFont)
                        .accessibilityIdentifier("lutty.frameFinder.regex")
                        .optionTooltip("Regular Expression", detail: "Reads what you type in the search box as a pattern, such as colou?r.")
                }
                timingControls
                if controller.pickMode.isSmart {
                    qualityControls
                }
                planControls
            }
        }
    }

    private var timingControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if controller.samplesInterval && controller.distribution == .normal {
                LuttyFormRow("Spread (seconds)", field: true) {
                    TextField("Automatic", text: $controller.sigmaText)
                        .textFieldStyle(.plain)
                        .font(LuttyTheme.secondaryFont.monospaced())
                        .monospacedDigit()
                        .padding(.horizontal, 8)
                        .frame(height: LuttyTheme.formControlHeight)
                        .luttyInputSurface()
                        .onSubmit { controller.scheduleAutoPlan(immediate: true) }
                        .accessibilityLabel("How far frames spread from the middle, in seconds")
                        .optionTooltip("Spread", detail: "How far frames spread from the middle. A smaller number keeps them closer. This is the standard deviation.")
                }
            }

            if controller.samplesInterval {
                Toggle("Choose times at random", isOn: $controller.useRandomSampling)
                    .font(LuttyTheme.secondaryFont)
                    .optionTooltip("Choose Times at Random", detail: "Picks random times instead of evenly planned ones. The same number below always gives the same frames.")

                if controller.useRandomSampling {
                    LuttyFormRow("Seed", field: true) {
                        HStack(spacing: 6) {
                            TextField("42", text: $controller.seedText)
                                .textFieldStyle(.plain)
                                .font(LuttyTheme.secondaryFont.monospaced())
                                .monospacedDigit()
                                .padding(.horizontal, 8)
                                .frame(height: LuttyTheme.formControlHeight)
                                .luttyInputSurface()
                                .onSubmit { controller.scheduleAutoPlan(immediate: true) }
                                .accessibilityLabel("Random seed")
                                .optionTooltip("Seed", detail: "Keep this number to get the same random frames again.")
                            Button("New Seed") {
                                controller.rollRandomSeed()
                            }
                            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                            .optionTooltip("New Seed", detail: "Uses another number, so you get different random frames.")
                        }
                    }
                }
            }

            if controller.locateMode == .subtitles || controller.credit.hasSubtitles {
                LuttySlider(
                    title: "Subtitle timing",
                    value: $controller.subtitleOffsetSeconds,
                    range: -10.0...10.0,
                    step: 0.05,
                    readout: String(format: "%+.2f s", controller.subtitleOffsetSeconds),
                    resetTo: 0.0
                )
                .optionTooltip("Subtitle Timing", detail: "Moves the subtitles earlier or later when they don’t match the speech.")
            }

            LuttySlider(
                title: "Move every moment",
                value: $controller.targetOffsetSeconds,
                range: -10.0...10.0,
                step: 0.05,
                readout: String(format: "%+.2f s", controller.targetOffsetSeconds),
                resetTo: 0.0
            )
            .optionTooltip("Move Every Moment", detail: "Looks a little before or after each moment you chose. Use it to catch a reaction just after a line.")
        }
    }

    /// Repeating a search later, in Lutty or in Terminal.
    private var planControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyGroupLabel("Use Again")
            HStack(spacing: 6) {
                Button("Save Plan…") {
                    controller.savePlanToFile()
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .disabled(!controller.canExport)
                .optionTooltip("Save Plan", detail: "Saves the frames you chose to a file, so you can export the same ones again later.")

                Button("Load Plan…") {
                    controller.loadPlanFromFile()
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .optionTooltip("Load Plan", detail: "Brings back frames from a plan you saved for this video.")
            }

            Button {
                controller.copyCLICommand()
            } label: {
                Label("Copy CLI Command", systemImage: "terminal")
            }
            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
            .disabled(!controller.canExport)
            .accessibilityIdentifier("lutty.frameFinder.copyCLI")
            .optionTooltip(
                "Copy CLI Command",
                detail: "Copies a command that exports the same frames from Terminal."
            )
        }
    }

    // MARK: - 3. Save As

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
        .optionTooltip(label, detail: "Used for these words on every frame.")
    }

    private var creditControls: some View {
        LuttyDisclosure(
            "Credits & Subtitles",
            id: "video.frames.credits",
            detail: controller.activeCredit == nil ? "Off" : "On",
            level: .group,
            expanded: $creditOptionsOpen.value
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
                Text("The title and the time appear at the top right of each frame. Leave the title blank to leave both out.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if controller.activeCredit?.title.isEmpty == false {
                    fontPicker("Title font", family: $controller.credit.creditFont)
                        .accessibilityIdentifier("lutty.frameFinder.creditFont")
                }

                HStack(spacing: 6) {
                    LuttyPicker(
                        "Subtitles",
                        selection: Binding(get: { controller.creditSource }, set: { controller.selectCreditSource($0) }),
                        choices: controller.availableCreditSources.map { LuttyChoice($0, $0.displayTitle) },
                        showsTitle: true,
                        accessibilityTitle: "Subtitles to show on each frame"
                    )
                    .optionTooltip("Subtitles on Frames", detail: "Writes the line being spoken at the bottom of each frame, up to two lines. Choose None to leave it out.")
                    Button("Open…") { controller.chooseSubtitleFilePanel(forCredit: true) }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .accessibilityLabel("Open subtitles to show on each frame")
                        .optionTooltip("Open Subtitle File", detail: "Choose an SRT or VTT file for the words on each frame.")
                }
                if controller.selectedSubtitleSource != .none && controller.creditSource != controller.selectedSubtitleSource {
                    Button("Use the Ones You Searched") { controller.selectCreditSource(controller.selectedSubtitleSource) }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .optionTooltip("Use the Ones You Searched", detail: "Shows the subtitles chosen under Where on each frame.")
                }
                if controller.credit.hasSubtitles {
                    fontPicker("Subtitle font", family: $controller.credit.subtitleFont)
                        .accessibilityIdentifier("lutty.frameFinder.subtitleFont")
                }
                if controller.activeCredit != nil {
                    LuttySlider(
                        title: "Text size",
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

    private var saveAsSection: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            LuttyGroupLabel("3  Save As")

            lookControls

            LuttyFormRow("Format") {
                LuttySegments(
                    title: "Picture format",
                    selection: $controller.outputFormat,
                    choices: FrameOutputFormat.allCases.map { LuttyChoice($0, $0.title) },
                    showsTitle: true,
                    detail: { fmt in
                        switch fmt {
                        case .png: "Full size with nothing lost. The files are larger."
                        case .jpeg: "Full size in smaller files, good for sharing."
                        }
                    }
                )
                .frame(width: 150)
            }

            if !controller.sheetOnly {
                LuttyFormRow("Folder") {
                    HStack(spacing: 8) {
                        Text(controller.destinationDirectory?.lastPathComponent ?? "Not chosen yet")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(controller.destinationDirectory == nil ? LuttyTheme.secondary : LuttyTheme.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .optionTooltip("Folder", detail: controller.destinationDirectory?.path ?? "Lutty asks for a folder when you export.")
                        Button("Choose…") {
                            controller.chooseDestinationDirectoryPanel()
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .accessibilityLabel("Choose a folder for the frames")
                        .optionTooltip("Choose Folder", detail: "Choose where the frames are saved. A small file listing their times, frames.json, goes there too.")
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                LuttyDisclosure("Colour & Looks", id: "video.frames.looks", detail: controller.treatment.summary,
                                level: .group, expanded: $treatmentsOpen.value) {
                    FrameTreatmentControls(controller: controller)
                }

                creditControls

                LuttyDisclosure("Contact Sheet & Details", id: "video.frames.sheet", detail: deliverySummary,
                                level: .group, expanded: $deliveryOptionsOpen.value) {
                    sheetControls
                }
            }
        }
    }

    private var sheetControls: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            Toggle("Add a contact sheet", isOn: $controller.includeContactSheet)
                .font(LuttyTheme.secondaryFont)
                .disabled(controller.sheetOnly)
                .optionTooltip("Add a Contact Sheet", detail: "Also saves one picture showing every frame with its time.")

            Toggle("Contact sheet only", isOn: $controller.sheetOnly)
                .font(LuttyTheme.secondaryFont)
                .optionTooltip("Contact Sheet Only", detail: "Saves the one picture and leaves out the separate frames.")

            if controller.includeContactSheet || controller.sheetOnly {
                HStack(spacing: 6) {
                    Text(controller.customSheetURL?.lastPathComponent ?? "Named automatically")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button("Save Sheet To…") {
                        controller.chooseCustomSheetPanel()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Save Sheet To", detail: "Choose the contact sheet’s name and folder.")
                }
            }

            Toggle("List the spoken words", isOn: $controller.includeTextInManifest)
                .font(LuttyTheme.secondaryFont)
                .optionTooltip("List the Spoken Words", detail: "Adds the words spoken at each frame to frames.json, the file that lists the frames’ times. Nothing is written on the pictures.")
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
            parts.append("Spoken words")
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
                                    .font(LuttyTheme.captionFont.monospaced())
                                    .monospacedDigit()
                                    .foregroundStyle(LuttyTheme.secondary)
                                Spacer(minLength: 2)
                                Text(cueLabel)
                                    .font(LuttyTheme.captionFont.monospaced())
                                    .monospacedDigit()
                                    .foregroundStyle(LuttyTheme.secondary)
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
                .accessibilityLabel("Line \(cueLabel) at \(FrameSearch.timecode(adjustedStart)), \(row.text), \(isSelected ? "selected" : "not selected")")
                .optionTooltip("Select Line", detail: "Shows this line’s moment. Shift-click or Command-click to choose several.")

                if row.precedingCue != nil || row.followingCue != nil {
                    Button {
                        onToggleExpand()
                    } label: {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.secondary)
                            .frame(width: 24, height: 24)
                            .background {
                                RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius)
                                    .fill(LuttyTheme.canvas)
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
                    .accessibilityLabel(isExpanded ? "Hide nearby lines" : "Show nearby lines")
                    .optionTooltip(isExpanded ? "Hide Nearby Lines" : "Nearby Lines", detail: isExpanded ? "Shows only this line." : "Shows the lines just before and after this one.")
                }
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 3) {
                    if let prev = row.precedingCue {
                        contextLine(prefix: "Before", cue: prev)
                    }
                    if let next = row.followingCue {
                        contextLine(prefix: "After", cue: next)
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
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)
                .frame(width: 42, alignment: .leading)
            Text(cue.text.replacingOccurrences(of: "\n", with: " "))
                .font(LuttyTheme.captionFont)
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
                    .font(LuttyTheme.captionFont.monospaced())
                    .monospacedDigit()
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer()
                Text("Moment \(FrameSearch.timecode(summary.anchorTime))")
                    .font(LuttyTheme.captionFont.monospaced())
                    .monospacedDigit()
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer()
                Text(FrameSearch.timecode(summary.windowEnd))
                    .font(LuttyTheme.captionFont.monospaced())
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
        .accessibilityLabel("Where Lutty looks")
        .accessibilityValue("From \(FrameSearch.timecode(summary.windowStart)) to \(FrameSearch.timecode(summary.windowEnd)), \(picks.count) \(picks.count == 1 ? "frame" : "frames")")
        .optionTooltip(
            "Where Lutty Looks",
            detail: summary.isDraggable
                ? "Drag either end to look at more or less of the video. Click to show that moment. The grey bar is the line or moment, and the marks are the frames found."
                : "The grey bar is the line or moment, and the marks are the frames found. Click to show that moment."
        )
    }

    private func endpointHandle(x: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: LuttyTheme.schematicCornerRadius)
            .fill(LuttyTheme.primary)
            .frame(width: 4, height: 18)
            .offset(x: x - 2)
    }
}

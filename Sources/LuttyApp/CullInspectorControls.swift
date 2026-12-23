import LuttyCore
import SwiftUI

/// Cull mode's inspector section: progress, filter, burst grouping, the undoable bulk actions and the hand-offs to
/// Batch and Export. Laid out for the narrowest inspector (340 pt): rows wrap rather than truncate.
struct CullInspectorControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var cull: CullController

    var body: some View {
        let _ = workspace.workflow.markRevision
        if workspace.multiPreviewEffective {
            multiPreviewNotice
        }
        markingRow
        if workspace.cullingFullSize, workspace.batchSelection.count > 1 {
            LuttyRowNote("P, X and U mark the file on screen, not the \(workspace.batchSelection.count) selected. "
                + "To mark those, use Pick or Reject in the Media Tray.")
        }
        header
        filterPills
        quickActions
        footer
        LuttyDisclosure("Cull Options", id: "media.cull.options", level: .group) {
            LuttyPicker("Burst Grouping", selection: $cull.sensitivity,
                        choices: CullSensitivity.allCases.map { .init($0, $0.rawValue.capitalized) })
                .optionTooltip("Burst Grouping", detail: "How alike shots must be to count as one burst.")
            Toggle("Group Bursts", isOn: $cull.stacksEnabled)
                .accessibilityLabel("Group burst stacks")
                .optionTooltip("Group Bursts", detail: "Stack near-duplicate shots and surface the best frame.",
                               action: .toggleGroupStacks)
            Toggle("Auto-Advance on P, X and U", isOn: $cull.autoAdvance)
                .accessibilityLabel("Auto-advance after marking")
                .optionTooltip("Auto-Advance", detail: "Step to the next item immediately after pressing P or X.")
            Toggle("Show Eye Loupe", isOn: $cull.showFaceLoupe)
                .accessibilityLabel("Face and eye loupe")
                .optionTooltip("Eye Loupe", detail: "Inspect faces at 100% to check eye focus and blinks. It also opens "
                               + "on its own when eyes look closed or a face looks soft.", action: .toggleFaceLoupe)
            Toggle("Show Quality Overlay", isOn: $cull.showOverlay)
                .accessibilityLabel("Cull quality overlay")
                .optionTooltip("Toggle Quality Overlay", detail: "Score, best-in-group rank and issues over the preview. "
                               + "It never changes what exports.", action: .toggleCullOverlay)
        }
    }

    private var multiPreviewNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "info.circle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
                Text("Eye Loupe and Compare Best require Single preview.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LuttyIconButton(
                title: "Switch to Single",
                systemImage: "rectangle",
                detail: "Switch from Multi to Single preview so the Cull overlay, Eye Loupe, and Compare Best appear.",
                showsTitle: true
            ) {
                workspace.setPreviewArrangement(.single)
            }
            .accessibilityIdentifier("lutty.cull.switchToSingle")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.cull.multiPreviewNotice")
    }

    // MARK: Marking Row (UX-093)

    private var markingRow: some View {
        let currentMark = workspace.selection.map { workspace.workflow.mark(for: $0) }
        let currentAnalysis = workspace.selection.flatMap { cull.analyses[$0] }
        let signalsSuffix: String = {
            guard let currentAnalysis else { return "" }
            let scorePrefix = currentAnalysis.analysisFailed
                ? ""
                : "Score \(CullBrowsing.displayScore(currentAnalysis)) · "
            return "\n\(scorePrefix)\(CullBrowsing.signalSummary(currentAnalysis))"
        }()
        let marksLoaded = workspace.libraryMarksLoaded
        let hasTarget = !workspace.markTargets.isEmpty
        let disabled = !marksLoaded || !hasTarget
        let disabledReason = !marksLoaded ? "Loading marks…" : "Select a photo or video first."

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                markButton(title: "Reject (X)", symbol: "xmark.circle", tint: LuttyTheme.error,
                           selected: currentMark == .reject, disabled: disabled,
                           tooltip: disabled ? disabledReason : "Mark as Reject (X). Undoable with ⌘Z.\(signalsSuffix)") {
                    workspace.markCurrent(.reject)
                }
                .accessibilityIdentifier("lutty.cull.mark.reject")

                markButton(title: "Clear (U)", accessibilityTitle: "Clear Mark (U)", symbol: "circle", tint: LuttyTheme.secondary,
                           selected: currentMark == .unmarked, disabled: disabled,
                           tooltip: disabled ? disabledReason : "Clear Pick or Reject mark (U). Undoable with ⌘Z.\(signalsSuffix)") {
                    workspace.markCurrent(.unmarked)
                }
                .accessibilityIdentifier("lutty.cull.mark.clear")

                markButton(title: "Pick (P)", symbol: "flag.fill", tint: LuttyTheme.success,
                           selected: currentMark == .pick, disabled: disabled,
                           tooltip: disabled ? disabledReason : "Mark as Pick (P). Undoable with ⌘Z.\(signalsSuffix)") {
                    workspace.markCurrent(.pick)
                }
                .accessibilityIdentifier("lutty.cull.mark.pick")
            }
            if !marksLoaded {
                Text("Loading marks…")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cull marking controls")
    }

    private func markButton(title: String, accessibilityTitle: String? = nil, symbol: String, tint: Color, selected: Bool,
                            disabled: Bool, tooltip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .foregroundStyle(selected ? tint : LuttyTheme.secondary)
                    .font(LuttyTheme.captionFont.weight(.semibold))
                Text(title)
                    .font(LuttyTheme.captionFont.weight(selected ? .semibold : .medium))
                    .foregroundStyle(selected ? LuttyTheme.primary : LuttyTheme.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: LuttyTheme.segmentMinHeight)
            .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? LuttyTheme.disabledOpacity : 1)
        .accessibilityLabel(accessibilityTitle ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(accessibilityTitle ?? title, detail: tooltip)
    }

    // MARK: Header

    private var header: some View {
        let summary = cull.summary
        let failed = summary.failedURLs
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if cull.progress.running && !cull.progress.paused {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                }
                Text(cull.statusLine)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                LuttyIconButton(title: cull.progress.running ? "Stop Analysis" : "Analyse Again",
                                systemImage: cull.progress.running ? "stop.circle" : "arrow.clockwise",
                                detail: cull.progress.running ? "Stop scoring. Results so far are kept."
                                    : "Score files that are new or failed. Cached results are reused.") {
                    if cull.progress.running { cull.cancelAnalysis() } else { cull.startAnalysis(retryFailed: true) }
                }
                .disabled(workspace.media.isEmpty)
            }
            if cull.progress.running, cull.progress.total > 0 {
                ProgressView(value: Double(cull.progress.completed), total: Double(cull.progress.total))
                    .controlSize(.small)
                    .accessibilityLabel("Cull analysis progress")
            }
            Text("\(summary.picks) Picks · \(summary.rejects) Rejects · \(summary.unreviewed) Unreviewed")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .optionTooltip("Cull Score",
                               detail: "Score 0–10: sharpness, exposure, faces and look. Higher is better; ★ is best in its burst.")
            if !failed.isEmpty {
                Label("\(failed.count) file\(failed.count == 1 ? "" : "s") couldn't be analysed",
                      systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.warning)
                    .optionTooltip("Couldn't Analyse",
                                   detail: failed.prefix(8).map(\.lastPathComponent).joined(separator: "\n")
                                       + (failed.count > 8 ? "\n…" : ""))
            }
            if !CullScoring.isAestheticsAvailable {
                Label("Technical quality only", systemImage: "info.circle")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .optionTooltip("Technical Quality",
                                   detail: "Neural aesthetics require macOS 15 or later; using technical quality and heuristic utility detection.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cull status")
    }

    // MARK: Filter

    private var filterPills: some View {
        LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
            ForEach(CullFilter.allCases, id: \.self) { choice in
                LuttyChip(
                    choice.title,
                    detail: Self.filterDetail(choice),
                    isSelected: cull.filter == choice
                ) {
                    cull.filter = choice
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cull filter")
        .accessibilityValue(cull.filter.title)
    }

    private static func filterDetail(_ filter: CullFilter) -> String {
        switch filter {
        case .all: "Show every file."
        case .unreviewed: "Show files with no mark."
        case .picks: "Show files marked Pick."
        case .rejects: "Show files marked Reject."
        case .best: "Show the top-ranked shot of each burst."
        case .issues: "Show files with a detected issue or that couldn't be analysed."
        }
    }

    // MARK: Quick actions

    @ViewBuilder private var quickActions: some View {
        let preview = cull.autoPickPreview()
        let marksLoaded = workspace.libraryMarksLoaded
        let autoPickDisabled = !marksLoaded || preview.total == 0
        let autoPickTitle: String = if preview.total > 0 {
            "Auto-Pick Best in Groups (\(preview.picks) \(preview.picks == 1 ? "pick" : "picks") · \(preview.rejects) \(preview.rejects == 1 ? "reject" : "rejects"))"
        } else {
            "Auto-Pick Best in Groups"
        }
        let autoPickReason: String? = if !marksLoaded {
            "Loading marks…"
        } else if preview.total > 0 {
            nil
        } else if cull.progress.running {
            "Analysis still running…"
        } else if cull.groups.isEmpty {
            "No burst groups detected"
        } else {
            "Every burst is already marked"
        }

        VStack(alignment: .leading, spacing: 6) {
            LuttyIconButton(title: autoPickTitle, systemImage: "star",
                            detail: autoPickReason
                                ?? "Marks the top-ranked shot in each burst as Pick and others as Reject. Files you already marked keep their mark. Undoable with ⌘Z.",
                            showsTitle: true, action: workspace.cullAutoPick)
                .disabled(autoPickDisabled)
                .accessibilityLabel("Auto-pick best in groups")
            rejectMenu
        }
    }

    private var rejectMenu: some View {
        let primary = CullActions.defaultRejectIssues
        let marksLoaded = workspace.libraryMarksLoaded
        let flagged = cull.analyses.compactMap { $0.value.issues.isEmpty ? nil : $0.key }
        let primaryCount = cull.rejectFlaggedCount(issues: primary, among: flagged)
        let blurryCount = cull.rejectFlaggedCount(issues: [.blurry], among: flagged)
        let utilityCount = cull.rejectFlaggedCount(issues: [.utility], among: flagged)
        let eyesClosedCount = cull.rejectFlaggedCount(issues: [.eyesClosed], among: flagged)
        let exposureCount = cull.rejectFlaggedCount(issues: [.overexposed, .underexposed], among: flagged)
        let anyRejectable = primaryCount > 0 || blurryCount > 0 || utilityCount > 0
            || eyesClosedCount > 0 || exposureCount > 0
        let buttonTitle = "Reject Blurry & Screenshots (\(primaryCount))"
        let disabledReason: String? = if !marksLoaded {
            "Loading marks…"
        } else if primaryCount > 0 {
            nil
        } else if cull.progress.running {
            "Analysis still running…"
        } else if !CullScoring.isAestheticsAvailable && !anyRejectable {
            "No blurry shots or screenshots found. macOS 15 or later finds more."
        } else {
            "No blurry shots or screenshots found"
        }

        return Menu {
            Button("Blurry & Screenshots (\(primaryCount))") {
                workspace.cullRejectFlagged(primary, label: "Reject Blurry & Screenshots")
            }
            .disabled(!marksLoaded || primaryCount == 0)
            Button("Blurry Only (\(blurryCount))") {
                workspace.cullRejectFlagged([.blurry], label: "Reject Blurry")
            }
            .disabled(!marksLoaded || blurryCount == 0)
            Button("Screenshots & Documents Only (\(utilityCount))") {
                workspace.cullRejectFlagged([.utility], label: "Reject Screenshots & Documents")
            }
            .disabled(!marksLoaded || utilityCount == 0)
            Button("Eyes Closed (\(eyesClosedCount))") {
                workspace.cullRejectFlagged([.eyesClosed], label: "Reject Eyes Closed")
            }
            .disabled(!marksLoaded || eyesClosedCount == 0)
            Button("Exposure Problems (\(exposureCount))") {
                workspace.cullRejectFlagged([.overexposed, .underexposed], label: "Reject Exposure Problems")
            }
            .disabled(!marksLoaded || exposureCount == 0)
        } label: {
            HStack(spacing: 6) {
                // The menu exposes each part of its label, so the symbols would be a second control.
                Image(systemName: "xmark")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
                Text(buttonTitle)
                    .font(LuttyTheme.secondaryFont)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 9)
            .frame(minHeight: LuttyTheme.formControlHeight)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .contentShape(Rectangle())
        } primaryAction: {
            if marksLoaded && primaryCount > 0 {
                workspace.cullRejectFlagged(primary, label: "Reject Blurry & Screenshots")
            }
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(!marksLoaded || !anyRejectable)
        .opacity((!marksLoaded || !anyRejectable) ? LuttyTheme.disabledOpacity : 1)
        .accessibilityLabel("Reject flagged media")
        .optionTooltip("Reject Blurry & Screenshots",
                       detail: disabledReason
                           ?? "Marks blurry shots, screenshots, receipts and documents Reject. Files you already marked keep their mark. The menu has eyes closed and exposure. ⌘Z undoes it.")
    }

    // MARK: Footer

    private var footer: some View {
        let picks = cull.summary.picks
        let countValue = "\(picks) pick\(picks == 1 ? "" : "s")"
        let selectedPicks = workspace.batchSelection.count { workspace.workflow.mark(for: $0) == .pick }
        let selectionDiffersFromPicks = picks > 0 && !workspace.batchSelection.isEmpty
            && (selectedPicks != picks || selectedPicks != workspace.batchSelection.count)
        let batchDetail = selectionDiffersFromPicks
            ? "Open Batch with all picked items selected. \(picksVsSelectionNote(selectedPicks: selectedPicks, picksCount: picks))"
            : "Open Batch with all picked items selected."

        return VStack(alignment: .leading, spacing: 6) {
            LuttyIconButton(title: "Select \(picks) Pick\(picks == 1 ? "" : "s") for Batch", systemImage: "flag.fill",
                            detail: batchDetail, showsTitle: true,
                            action: workspace.selectPicksForBatch)
                .disabled(picks == 0)
                .accessibilityLabel("Select picks for batch")
                .accessibilityValue(countValue)
            LuttyIconButton(title: "Export \(picks) Pick\(picks == 1 ? "" : "s")…", systemImage: "square.and.arrow.up",
                            detail: "Open Export with your picks. The Files choice there goes back afterwards.", showsTitle: true,
                            action: workspace.exportPicks)
                .disabled(picks == 0)
                .accessibilityLabel("Export picks")
                .accessibilityValue(countValue)
        }
    }

    private func picksVsSelectionNote(selectedPicks: Int, picksCount: Int) -> String {
        let selectedCount = workspace.batchSelection.count
        let nonPicks = selectedCount - selectedPicks
        let picksLabel = "\(picksCount) \(picksCount == 1 ? "Pick" : "Picks")"
        var breakdown = "\(selectedPicks) \(selectedPicks == 1 ? "Pick" : "Picks")"
        if nonPicks == 1, let current = workspace.selection,
           workspace.batchSelection.contains(current), workspace.workflow.mark(for: current) != .pick {
            breakdown += " + current file"
        } else if nonPicks > 0 {
            breakdown += " + \(nonPicks) other\(nonPicks == 1 ? "" : "s")"
        }
        return "\(selectedCount) selected (\(breakdown)) — Select \(picksLabel) replaces the selection."
    }
}

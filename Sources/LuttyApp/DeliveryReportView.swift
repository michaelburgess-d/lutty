import AppKit
@preconcurrency import AVFoundation
import AVKit
import CoreMedia
import Foundation
import LuttyCore
import SwiftUI

/// Playback target requested when the person clicks Play on a timed delivery finding.
struct DeliveryPlaybackJump: Equatable {
    let id = UUID()
    let url: URL
    let range: DeliveryRange
}

/// Second page inside the Activity popover showing delivered-file inspection results, a full-scan progress bar,
/// an inline range player (only after jumping to a finding), grouped findings, and check coverage.
struct DeliveryReportView: View {
    let entry: BackgroundJob
    @ObservedObject var jobs: BackgroundJobs
    let isPopoverVisible: Bool
    let onBack: @MainActor () -> Void
    let onShow: @MainActor () -> Void
    let onPauseMainPlayback: @MainActor () -> Void

    @StateObject private var viewState = ReportState()
    @FocusState private var backButtonFocused: Bool

    @MainActor
    private final class ReportState: ObservableObject {
        @Published var expandedCheckKeys: Set<String> = []
        @Published var showsCoverage = false
        @Published var activeJump: DeliveryPlaybackJump? = nil
        var isVisible = true
    }

    @MainActor
    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private var activeScan: ActiveDeliveryScan? {
        jobs.activeDeliveryScans[entry.id]
    }

    private var headerTitle: String {
        if entry.deliveries.count == 1, let only = entry.deliveries.first {
            return only.url.lastPathComponent
        }
        return entry.title
    }

    private var isSingleFileReplaced: Bool {
        activeScan == nil
            && entry.deliveries.count == 1
            && entry.deliveries[0].fileState == .replaced
    }

    private var areAllFilesReplaced: Bool {
        activeScan == nil
            && !entry.deliveries.isEmpty
            && entry.deliveries.allSatisfy { $0.fileState == .replaced }
    }

    private var isInspectAgain: Bool {
        entry.deliveries.contains { $0.isFullScanned || $0.cancelledScan != nil || $0.fileState == .replaced }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            headerBar
            summarySection
            actionRow

            if let jump = viewState.activeJump {
                DeliveryPlayerView(
                    jump: jump,
                    onPlay: onPauseMainPlayback
                )
                .frame(maxWidth: .infinity)
                .frame(height: Self.isAudioOnly(jump.url) ? 54 : 180)
                .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
                .accessibilityLabel("Exported file, \(jump.url.lastPathComponent)")
                .accessibilityIdentifier("lutty.activity.report.player")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    findingsContent
                    coverageSection
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: viewState.activeJump == nil ? 300 : 210)
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(LuttyTheme.controlSpacing)
        .frame(width: 400, alignment: .leading)
        .background(LuttyTheme.inspector)
        .onAppear {
            viewState.isVisible = isPopoverVisible
            Task { @MainActor in
                backButtonFocused = true
            }
        }
        .onDisappear {
            viewState.isVisible = false
            viewState.activeJump = nil
        }
        .onChange(of: isPopoverVisible) { _, visible in
            viewState.isVisible = visible
            if !visible {
                viewState.activeJump = nil
            }
        }
        .onChange(of: entry.deliveries) { _, updated in
            guard let jump = viewState.activeJump else { return }
            if let file = updated.first(where: { $0.url == jump.url.standardizedFileURL }),
               file.fileState != .unchanged {
                viewState.activeJump = nil
            }
        }
        .onExitCommand {
            viewState.activeJump = nil
            onBack()
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 6) {
            LuttyIconButton(
                title: "All Activity",
                systemImage: "chevron.left",
                detail: "Goes back to the list."
            ) {
                viewState.activeJump = nil
                onBack()
            }
            .focused($backButtonFocused)
            .accessibilityLabel("All Activity")
            .accessibilityIdentifier("lutty.activity.report.back")

            Text(headerTitle)
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 4)
        }
    }

    // MARK: - Summary

    @ViewBuilder
    private var summarySection: some View {
        if let activeScan {
            VStack(alignment: .leading, spacing: 4) {
                let heading = activeScan.totalFiles > 1
                    ? "Inspecting \(activeScan.currentFileIndex + 1) of \(activeScan.totalFiles)… \(activeScan.percent)%"
                    : "Inspecting the whole file… \(activeScan.percent)%"
                Text(heading)
                    .font(LuttyTheme.secondaryFont.weight(.medium).monospacedDigit())
                    .foregroundStyle(LuttyTheme.primary)
                Text("You can close this and keep working.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                ProgressView(value: min(1, max(0, activeScan.fraction)))
                    .tint(LuttyTheme.accent)
                    .accessibilityLabel("Inspection progress")
                    .accessibilityValue("\(activeScan.percent)%")
                    .accessibilityIdentifier("lutty.activity.report.progress")
            }
        } else if isSingleFileReplaced {
            LuttyBanner(
                severity: .warning,
                title: "This file has changed since it was checked.",
                message: "Inspect it again to see results for this version.",
                actionTitle: "Inspect",
                action: { jobs.startFullDeliveryScan(for: entry.id) },
                dismissal: .whileTrue("Clears when the file is inspected again.")
            )
        } else if areAllFilesReplaced {
            LuttyBanner(
                severity: .warning,
                title: "These files have changed since they were checked.",
                message: "Inspect them again to see results for this version.",
                actionTitle: "Inspect",
                action: { jobs.startFullDeliveryScan(for: entry.id) },
                dismissal: .whileTrue("Clears when the file is inspected again.")
            )
        } else {
            let summary = resolvedSummaryCopy
            VStack(alignment: .leading, spacing: 2) {
                Text(summary.headline)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(summary.isError ? LuttyTheme.error : LuttyTheme.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(summary.detail)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var resolvedSummaryCopy: (headline: String, detail: String, isError: Bool) {
        if entry.deliveries.count == 1, let file = entry.deliveries.first {
            if file.fileState == .missing {
                return ("This file has been moved or deleted.", "Put it back, or export it again.", false)
            }
            if file.hasFault {
                return ("This file has a fault.", "Export it again before you share it.", true)
            }
            if file.hasTimeout && file.warningCount == 0 {
                return (
                    "The check took too long to finish.",
                    "Make sure the disk is connected, then inspect again.",
                    false
                )
            }
            if let cancelledText = file.cancelledCoverageSummary {
                return ("Inspection cancelled.", cancelledText, false)
            }
            if file.warningCount > 0 {
                let coverage = file.isFullScanned
                    ? "Whole file inspected at \(Self.clockTime(file.record.report.inspectedAt))."
                    : "Quick check only."
                return ("\(DeliveredFile.thingsToCheckPhrase(file.warningCount)).", coverage, false)
            }
            if file.isFullScanned && file.record.report.outcome == .passed {
                return (
                    "No problems found.",
                    "Whole file inspected at \(Self.clockTime(file.record.report.inspectedAt)).",
                    false
                )
            }
            if file.isPartlyChecked {
                return ("Partly checked.", "Some checks could not run on this file.", false)
            }
            if file.isNotChecked {
                return (
                    "Not checked.",
                    "Inspect plays through the whole file to look for black, frozen or silent parts.",
                    false
                )
            }
            return (
                "No problems in the quick check.",
                "Inspect plays through the whole file to look for black, frozen or silent parts.",
                false
            )
        }

        // Multi-file export (carousel or export set)
        if entry.allDeliveredFilesMissing {
            return ("These files have been moved or deleted.", "Put them back, or export them again.", false)
        }
        if entry.deliveryHasFault {
            return ("A file has a fault.", "Export it again before you share it.", true)
        }
        let unchanged = entry.deliveries.filter { $0.fileState == .unchanged }
        let warnings = entry.deliveryWarningCount
        if unchanged.contains(where: \.hasTimeout) && warnings == 0 {
            return (
                "The check took too long to finish.",
                "Make sure the disk is connected, then inspect again.",
                false
            )
        }
        if let cancelledFile = entry.deliveries.last(where: { $0.cancelledScan != nil }),
           let cancelledText = cancelledFile.cancelledCoverageSummary {
            return ("Inspection cancelled.", cancelledText, false)
        }
        if warnings > 0 {
            let allFull = unchanged.allSatisfy(\.isFullScanned)
            let latest = entry.deliveries.map(\.record.report.inspectedAt).max() ?? Date()
            let coverage = allFull ? "Whole files inspected at \(Self.clockTime(latest))." : "Quick check only."
            return ("\(DeliveredFile.thingsToCheckPhrase(warnings)).", coverage, false)
        }
        let missingCount = entry.deliveries.count(where: { $0.fileState == .missing })
        if missingCount > 0 {
            let headline = missingCount == 1
                ? "A file has been moved or deleted."
                : "\(missingCount) files have been moved or deleted."
            let detail = missingCount == 1
                ? "Put it back, or export it again."
                : "Put them back, or export them again."
            return (headline, detail, false)
        }
        let replacedCount = entry.deliveries.count(where: { $0.fileState == .replaced })
        if replacedCount > 0 {
            let headline = replacedCount == 1
                ? "A file has changed since it was checked."
                : "\(replacedCount) files have changed since they were checked."
            let detail = replacedCount == 1
                ? "Inspect it again to see results for this version."
                : "Inspect them again to see results for this version."
            return (headline, detail, false)
        }
        if entry.deliveries.allSatisfy({ $0.fileState == .unchanged && $0.isFullScanned && $0.record.report.outcome == .passed }) {
            let latest = entry.deliveries.map(\.record.report.inspectedAt).max() ?? Date()
            return ("No problems found.", "Whole files inspected at \(Self.clockTime(latest)).", false)
        }
        if entry.deliveries.contains(where: \.isPartlyChecked) {
            return ("Partly checked.", "Some checks could not run on these files.", false)
        }
        if entry.deliveries.allSatisfy(\.isNotChecked) {
            return (
                "Not checked.",
                "Inspect plays through every file to look for black, frozen or silent parts.",
                false
            )
        }
        if entry.deliveries.contains(where: \.isNotChecked) {
            return ("Partly checked.", "Some checks could not run on these files.", false)
        }
        return (
            "No problems in the quick check.",
            "Inspect plays through every file to look for black, frozen or silent parts.",
            false
        )
    }

    // MARK: - Actions

    private var actionRow: some View {
        let missing = entry.allDeliveredFilesMissing
        let missingReason = missing ? "The file has been moved or deleted." : nil

        return LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
            if activeScan != nil {
                Button {
                    jobs.cancelFullDeliveryScan(for: entry.id)
                } label: {
                    Text("Cancel")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .lineLimit(1)
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .optionTooltip("Cancel", detail: "Stops the scan. The file is not affected.")
                .accessibilityLabel("Cancel inspection")
                .accessibilityIdentifier("lutty.activity.report.cancel")
            } else if !isSingleFileReplaced && !areAllFilesReplaced {
                let buttonTitle = isInspectAgain ? "Inspect Again" : "Inspect"
                let spokenLabel = isInspectAgain ? "Inspect \(headerTitle) again" : "Inspect \(headerTitle)"
                let tooltipDetail = isInspectAgain
                    ? "Replaces this report."
                    : "Plays through the whole file to look for faults."
                Button {
                    jobs.startFullDeliveryScan(for: entry.id)
                } label: {
                    Text(buttonTitle)
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .lineLimit(1)
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .optionTooltip(buttonTitle, detail: tooltipDetail)
                .accessibilityLabel(spokenLabel)
                .accessibilityIdentifier("lutty.activity.report.inspect")
                .luttyDisabled(reason: missingReason, title: buttonTitle)
            }

            Button {
                revealDeliveredFiles()
            } label: {
                Label("Reveal", systemImage: "folder")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .lineLimit(1)
            }
            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
            .optionTooltip("Reveal in Finder", detail: "Reveal \(headerTitle) in Finder.")
            .accessibilityLabel("Reveal in Finder")
            .luttyDisabled(reason: missingReason, title: "Reveal in Finder")

            Button {
                viewState.activeJump = nil
                onShow()
            } label: {
                Text(showDestinationTitle)
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .lineLimit(1)
            }
            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
            .optionTooltip(showDestinationTitle, detail: showDestinationTooltipDetail)
        }
    }

    private var showDestinationTitle: String {
        switch entry.resolvedSourceDestination {
        case .unify: "Show in Reel"
        case .spatial: "Show in 3D"
        case .recordComposite: "Show in Composite"
        case .exportQueue: "Show in Export"
        case .media, .mediaMoments, .mediaCull, .photos: "Show in Media"
        case .generation: "Show in Cloud AI"
        case .workflowLastRun: "Show in Workflows"
        case .batchApply: "Show in Batch"
        case .picture: "Show in Styles"
        case .recordCapture: "Show in Record"
        case .models: "Show in Settings"
        }
    }

    private var showDestinationTooltipDetail: String {
        switch entry.resolvedSourceDestination {
        case .unify: "Open Reel."
        case .recordComposite: "Open Composite."
        default: "Open \(entry.resolvedSourceDestination.displayName)."
        }
    }

    private func revealDeliveredFiles() {
        let urls = entry.deliveries.map(\.url).filter { FileManager.default.fileExists(atPath: $0.path) }
        if !urls.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        } else {
            jobs.refreshDeliveryFileStates(for: entry.id)
        }
    }

    // MARK: - Findings

    @ViewBuilder
    private var findingsContent: some View {
        if entry.deliveries.count == 1, let file = entry.deliveries.first {
            if file.fileState == .unchanged {
                fileFindingsGroups(for: file, filePrefix: "")
            }
        } else if entry.deliveries.count > 1 && !areAllFilesReplaced {
            ForEach(entry.deliveries) { file in
                multiFileSection(for: file)
            }
        }

        if !entry.exportWarnings.isEmpty && !areAllFilesReplaced {
            LuttyGroupLabel("From the export")
            ForEach(Array(entry.exportWarnings.enumerated()), id: \.offset) { _, message in
                exportWarningCard(message)
            }
        }
    }

    @ViewBuilder
    private func multiFileSection(for file: DeliveredFile) -> some View {
        let hasContent = file.fileState != .unchanged || !Self.displayFindings(for: file).isEmpty
        if hasContent {
            VStack(alignment: .leading, spacing: 6) {
                Text(file.url.lastPathComponent)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)

                switch file.fileState {
                case .replaced:
                    LuttyBanner(
                        severity: .warning,
                        title: "This file has changed since it was checked.",
                        message: "Inspect it again to see results for this version.",
                        actionTitle: "Inspect",
                        action: { jobs.startFullDeliveryScan(for: entry.id) },
                        dismissal: .whileTrue("Clears when the file is inspected again.")
                    )
                case .missing:
                    Text("This file has been moved or deleted.")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                case .unchanged:
                    fileFindingsGroups(for: file, filePrefix: "\(file.id):")
                }
            }
        }
    }

    private static func displayFindings(for file: DeliveredFile) -> [DeliveryFinding] {
        var combined = file.record.report.findings
        if let partial = file.cancelledScan?.report.findings {
            for finding in partial where !combined.contains(finding) {
                combined.append(finding)
            }
        }
        return combined
    }

    @ViewBuilder
    private func fileFindingsGroups(for file: DeliveredFile, filePrefix: String) -> some View {
        let findings = Self.displayFindings(for: file)
        let problems = Self.orderedFindings(findings.filter { $0.severity == .failure })
        let toCheck = Self.orderedFindings(findings.filter { $0.severity == .warning })
        let notes = Self.orderedFindings(findings.filter { $0.severity == .note })

        if !problems.isEmpty {
            findingGroup(title: "Problems", findings: problems, file: file, keyPrefix: "\(filePrefix)failure:", baseNumber: 0)
        }
        if !toCheck.isEmpty {
            findingGroup(title: "To check", findings: toCheck, file: file, keyPrefix: "\(filePrefix)warning:", baseNumber: problems.count)
        }
        if !notes.isEmpty {
            findingGroup(title: "Notes", findings: notes, file: file, keyPrefix: "\(filePrefix)note:", baseNumber: problems.count + toCheck.count)
        }
    }

    private struct IndexedFinding: Identifiable {
        let id: String
        let number: Int
        let finding: DeliveryFinding
        let collapsedTotal: Int?
    }

    @ViewBuilder
    private func findingGroup(
        title: String,
        findings: [DeliveryFinding],
        file: DeliveredFile,
        keyPrefix: String,
        baseNumber: Int
    ) -> some View {
        let items = buildVisibleFindings(findings, keyPrefix: keyPrefix, baseNumber: baseNumber)
        LuttyGroupLabel(title)
        ForEach(items) { item in
            findingCard(item.finding, number: item.number, file: file)
            if let total = item.collapsedTotal {
                let expandKey = "\(keyPrefix)\(item.finding.check.rawValue)"
                Button("Show all \(total)") {
                    luttyWithAnimation(.easeInOut(duration: 0.16)) {
                        _ = viewState.expandedCheckKeys.insert(expandKey)
                    }
                }
                .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                .accessibilityLabel("Show all \(total), \(item.finding.title)")
                .accessibilityIdentifier("lutty.activity.finding.more.\(item.finding.check.rawValue)")
            }
        }
    }

    private func buildVisibleFindings(_ findings: [DeliveryFinding], keyPrefix: String, baseNumber: Int) -> [IndexedFinding] {
        var totalsByCheck: [DeliveryFinding.Check: Int] = [:]
        for finding in findings {
            totalsByCheck[finding.check, default: 0] += 1
        }
        var seenByCheck: [DeliveryFinding.Check: Int] = [:]
        var result: [IndexedFinding] = []
        for (index, finding) in findings.enumerated() {
            let check = finding.check
            let count = seenByCheck[check, default: 0] + 1
            seenByCheck[check] = count
            let total = totalsByCheck[check] ?? 1
            let expandKey = "\(keyPrefix)\(check.rawValue)"
            let isExpanded = viewState.expandedCheckKeys.contains(expandKey)
            if !isExpanded && total > 3 && count > 3 {
                continue
            }
            let showMoreTotal = (!isExpanded && total > 3 && count == 3) ? total : nil
            result.append(IndexedFinding(
                id: "\(keyPrefix)\(check.rawValue).\(index)",
                number: baseNumber + index + 1,
                finding: finding,
                collapsedTotal: showMoreTotal
            ))
        }
        return result
    }

    private func findingCard(_ finding: DeliveryFinding, number: Int, file: DeliveredFile) -> some View {
        let icon: String
        let iconColor: Color
        let severityWord: String
        switch finding.severity {
        case .failure:
            icon = "xmark.octagon"
            iconColor = LuttyTheme.error
            severityWord = "Problem"
        case .warning:
            icon = "exclamationmark.triangle"
            iconColor = LuttyTheme.warning
            severityWord = "Warning"
        case .note:
            icon = "info.circle"
            iconColor = LuttyTheme.secondary
            severityWord = "Note"
        }

        let detailLine = Self.findingDetailLine(finding)
        let spokenDetail = Self.findingSpokenDetail(finding)

        return HStack(alignment: .top, spacing: LuttyTheme.rowSpacing) {
            HStack(alignment: .top, spacing: LuttyTheme.rowSpacing) {
                Image(systemName: icon)
                    .font(LuttyTheme.iconSmallFont)
                    .foregroundStyle(iconColor)
                    .frame(width: 16, alignment: .center)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(finding.title)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    if !detailLine.isEmpty {
                        Text(detailLine)
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !finding.action.isEmpty {
                        Text(finding.action)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(severityWord), \(finding.title)")
            .accessibilityValue(spokenDetail)
            .accessibilityHint(finding.action)
            .accessibilityIdentifier("lutty.activity.finding.\(finding.check.rawValue).\(number)")

            if let range = finding.range {
                let startClock = LuttyTimeFormat.clock(range.start)
                let disabledReason = playDisabledReason(for: file)
                Button {
                    requestJump(to: range, in: file)
                } label: {
                    Text("Play \(startClock)")
                        .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                        .lineLimit(1)
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .optionTooltip("Play \(startClock)", detail: "Plays this part of the exported file.")
                .accessibilityLabel("Play from \(startClock), \(finding.title)")
                .accessibilityIdentifier("lutty.activity.finding.play.\(number)")
                .luttyDisabled(reason: disabledReason, title: "Play \(startClock)")
            }
        }
        .padding(LuttyTheme.rowSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
        .accessibilityElement(children: .contain)
    }

    private func exportWarningCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: LuttyTheme.rowSpacing) {
            Image(systemName: "exclamationmark.triangle")
                .font(LuttyTheme.iconSmallFont)
                .foregroundStyle(LuttyTheme.warning)
                .frame(width: 16, alignment: .center)
                .padding(.top, 1)
                .accessibilityHidden(true)

            Text(message)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(LuttyTheme.rowSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
        .accessibilityElement(children: .combine)
    }

    private func playDisabledReason(for file: DeliveredFile) -> String? {
        switch file.fileState {
        case .missing:
            return "The file has been moved or deleted."
        case .replaced:
            return "The file has changed. Inspect it again."
        case .unchanged:
            if !Self.canPlayInline(file.url) {
                return "Lutty can't play this type of file here."
            }
            return nil
        }
    }

    private func requestJump(to range: DeliveryRange, in file: DeliveredFile) {
        let jobID = entry.id
        let targetURL = file.url
        let state = viewState
        Task { @MainActor in
            let currentState = await jobs.checkDeliveryFileState(for: jobID, url: targetURL)
            guard state.isVisible, jobs.visibleDeliveryReportJobID == jobID else {
                state.activeJump = nil
                return
            }
            guard currentState == .unchanged else {
                state.activeJump = nil
                return
            }
            onPauseMainPlayback()
            state.activeJump = DeliveryPlaybackJump(url: targetURL, range: range)
        }
    }

    // MARK: - Coverage ("What was checked")

    @ViewBuilder
    private var coverageSection: some View {
        let unchangedFiles = entry.deliveries.filter { $0.fileState == .unchanged && !$0.record.report.coverage.isEmpty }
        if !unchangedFiles.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    luttyWithAnimation(.easeInOut(duration: 0.16)) {
                        viewState.showsCoverage.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: viewState.showsCoverage ? "chevron.down" : "chevron.right")
                            .font(LuttyTheme.microFont.weight(.semibold))
                            .accessibilityHidden(true)
                        Text("What was checked")
                    }
                }
                .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                .accessibilityLabel("What was checked")
                .accessibilityValue(viewState.showsCoverage ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("lutty.activity.report.coverage")

                if viewState.showsCoverage {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(unchangedFiles) { file in
                            if entry.deliveries.count > 1 {
                                Text(file.url.lastPathComponent)
                                    .font(LuttyTheme.captionFont.weight(.semibold))
                                    .foregroundStyle(LuttyTheme.primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            ForEach(Array(file.record.report.coverage.enumerated()), id: \.offset) { _, check in
                                coverageRow(check)
                            }
                        }
                    }
                    .padding(LuttyTheme.rowSpacing)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                }
            }
        }
    }

    private func coverageRow(_ result: DeliveryCheckResult) -> some View {
        let tint: Color = switch result.status {
        case .passed: LuttyTheme.secondary
        case .warning: LuttyTheme.warning
        case .failed: LuttyTheme.error
        case .incomplete, .notChecked: LuttyTheme.secondary
        }
        let statusWord: String = switch result.status {
        case .passed: "Passed"
        case .warning: "To check"
        case .failed: "Fault"
        case .incomplete: "Partly checked"
        case .notChecked: "Not checked"
        }

        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(Self.checkDisplayName(result.check))
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
                .frame(width: 112, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Text(result.coverage.isEmpty ? statusWord : result.coverage)
                .font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(tint)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(Self.checkDisplayName(result.check)): \(result.coverage.isEmpty ? statusWord : result.coverage)")
    }

    // MARK: - Formatting & Ordering Helpers

    private static func orderedFindings(_ findings: [DeliveryFinding]) -> [DeliveryFinding] {
        findings.sorted { lhs, rhs in
            switch (lhs.range, rhs.range) {
            case (nil, nil):
                return false
            case (nil, .some):
                return true
            case (.some, nil):
                return false
            case let (.some(a), .some(b)):
                if a.start != b.start { return a.start < b.start }
                return a.end < b.end
            }
        }
    }

    private static func findingDetailLine(_ finding: DeliveryFinding) -> String {
        if let range = finding.range {
            let startClock = LuttyTimeFormat.clock(range.start)
            let endClock = LuttyTimeFormat.clock(range.end)
            let rangeText = startClock == endClock
                ? "\(LuttyTimeFormat.tenths(range.start)) to \(LuttyTimeFormat.tenths(range.end))"
                : "\(startClock) to \(endClock)"
            return "\(rangeText) · \(formattedDuration(range.duration))"
        }
        let expected = finding.expected.trimmingCharacters(in: .whitespacesAndNewlines)
        let actual = finding.actual.trimmingCharacters(in: .whitespacesAndNewlines)
        if !expected.isEmpty && !actual.isEmpty {
            return "Planned \(expected) · Got \(actual)"
        }
        return finding.message.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func findingSpokenDetail(_ finding: DeliveryFinding) -> String {
        if let range = finding.range {
            let startClock = LuttyTimeFormat.clock(range.start)
            let endClock = LuttyTimeFormat.clock(range.end)
            let rangeText = startClock == endClock
                ? "\(LuttyTimeFormat.tenths(range.start)) to \(LuttyTimeFormat.tenths(range.end))"
                : "\(startClock) to \(endClock)"
            let secs = max(0, range.duration.isFinite ? range.duration : 0)
            let formatted = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), secs)
            let unit = formatted == "1.0" ? "second" : "seconds"
            return "\(rangeText), \(formatted) \(unit)"
        }
        return findingDetailLine(finding)
    }

    private static func formattedDuration(_ seconds: Double) -> String {
        let clamped = max(0, seconds.isFinite ? seconds : 0)
        return String(format: "%.1f s", locale: Locale(identifier: "en_US_POSIX"), clamped)
    }

    @MainActor
    private static func clockTime(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }

    private static func checkDisplayName(_ check: DeliveryFinding.Check) -> String {
        switch check {
        case .file: "File"
        case .container: "File type"
        case .dimensions: "Picture size"
        case .codec: "Video format"
        case .colorTags: "Colour tags"
        case .bitDepth: "Colour detail"
        case .streamInventory: "Tracks"
        case .timing: "Timing"
        case .decode: "Playback"
        case .timestamps: "Timestamps"
        case .blackInterval: "Black picture"
        case .frozenInterval: "Frozen picture"
        case .silentInterval: "Sound drops"
        case .loudness: "Loudness"
        case .truePeak: "Peak level"
        case .timeout: "Time limit"
        }
    }

    private static func canPlayInline(_ url: URL) -> Bool {
        let playable: Set<String> = ["mp4", "mov", "m4v", "m4a", "wav", "aif", "aiff", "mp3", "aac", "caf", "flac"]
        return playable.contains(url.pathExtension.lowercased())
    }

    private static func isAudioOnly(_ url: URL) -> Bool {
        let audio: Set<String> = ["m4a", "wav", "aif", "aiff", "mp3", "aac", "caf", "flac"]
        return audio.contains(url.pathExtension.lowercased())
    }
}

/// Small inline AVPlayerView for inspecting a timed finding on the delivered file.
/// Follows `GenerationVideoPreview`'s `AVPlayerView` wrapper (inline controls, `onPlay` hook, and cleanup on dismantle),
/// seeking 1 s before the finding's range and pausing 1 s after it (or starting 2 s before the end if the range runs past).
private struct DeliveryPlayerView: NSViewRepresentable {
    let jump: DeliveryPlaybackJump
    let onPlay: @MainActor () -> Void

    @MainActor
    final class Coordinator {
        var onPlay: @MainActor () -> Void
        var currentURL: URL?
        var lastJumpID: UUID?
        private weak var player: AVPlayer?
        private var rateObservation: NSKeyValueObservation?
        private var boundaryObserver: Any?
        private var seekTask: Task<Void, Never>?

        init(onPlay: @escaping @MainActor () -> Void) {
            self.onPlay = onPlay
        }

        func apply(jump: DeliveryPlaybackJump, in view: AVPlayerView) {
            guard lastJumpID != jump.id else { return }
            lastJumpID = jump.id
            seekTask?.cancel()
            seekTask = nil
            removeBoundaryObserver()

            let targetPlayer: AVPlayer
            if currentURL == jump.url, let existing = view.player {
                targetPlayer = existing
            } else {
                stopRateObservation()
                view.player?.pause()
                let asset = AVURLAsset(url: jump.url)
                let item = AVPlayerItem(asset: asset)
                let created = AVPlayer(playerItem: item)
                view.player = created
                player = created
                currentURL = jump.url
                observeRate(created)
                targetPlayer = created
            }

            let range = jump.range
            let jumpID = jump.id
            let asset = targetPlayer.currentItem?.asset
            seekTask = Task { @MainActor [weak self, weak targetPlayer] in
                let loadedDuration: Double?
                if let asset, let duration = try? await asset.load(.duration),
                   duration.isNumeric, duration.seconds.isFinite, duration.seconds > 0 {
                    loadedDuration = duration.seconds
                } else {
                    loadedDuration = nil
                }
                guard !Task.isCancelled, let self, let targetPlayer, self.lastJumpID == jumpID else { return }

                let startSeconds: Double
                let stopSeconds: Double?
                if let total = loadedDuration {
                    if range.start >= total || range.end > total + 0.05 {
                        startSeconds = max(0, total - 2.0)
                        stopSeconds = total
                    } else {
                        startSeconds = max(0, range.start - 1.0)
                        stopSeconds = min(total, range.end + 1.0)
                    }
                } else {
                    startSeconds = max(0, range.start - 1.0)
                    stopSeconds = range.end + 1.0
                }

                let startCM = CMTime(seconds: startSeconds, preferredTimescale: 600)
                await targetPlayer.seek(to: startCM, toleranceBefore: .zero, toleranceAfter: .zero)
                guard !Task.isCancelled, self.lastJumpID == jumpID else { return }

                if let stopSeconds, stopSeconds > startSeconds + 0.05 {
                    let stopCM = CMTime(seconds: stopSeconds, preferredTimescale: 600)
                    self.boundaryObserver = targetPlayer.addBoundaryTimeObserver(
                        forTimes: [NSValue(time: stopCM)],
                        queue: .main
                    ) { [weak self, weak targetPlayer] in
                        MainActor.assumeIsolated {
                            targetPlayer?.pause()
                            self?.removeBoundaryObserver()
                        }
                    }
                }

                self.onPlay()
                targetPlayer.play()
            }
        }

        private func observeRate(_ player: AVPlayer) {
            stopRateObservation()
            rateObservation = player.observe(\.rate, options: [.new]) { [weak self] _, change in
                guard let rate = change.newValue, rate != 0 else { return }
                Task { @MainActor in self?.onPlay() }
            }
        }

        private func stopRateObservation() {
            rateObservation?.invalidate()
            rateObservation = nil
        }

        private func removeBoundaryObserver() {
            if let observer = boundaryObserver {
                player?.removeTimeObserver(observer)
                boundaryObserver = nil
            }
        }

        func teardown(view: AVPlayerView) {
            seekTask?.cancel()
            seekTask = nil
            removeBoundaryObserver()
            stopRateObservation()
            view.player?.pause()
            view.player = nil
            player = nil
            currentURL = nil
            lastJumpID = nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onPlay: onPlay) }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = false
        view.allowsPictureInPicturePlayback = false
        view.videoGravity = .resizeAspect
        context.coordinator.apply(jump: jump, in: view)
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        context.coordinator.onPlay = onPlay
        context.coordinator.apply(jump: jump, in: view)
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Coordinator) {
        coordinator.teardown(view: view)
    }
}

@MainActor
extension Workspace {
    /// Pauses any active preview playback before the report's inline player starts.
    func pausePlaybackForDeliveryPlayer() {
        if playing { stopTransport() }
        if unifyLoaded { unify.pausePlayback() }
        loadedRecord?.composite.pause()
        loadedRecord?.pauseReviewPlayback()
    }

    /// The Activity job ID whose delivery report belongs to the open project's latest export result, if any.
    private var currentExportReportJobID: UUID? {
        guard hasActiveProject,
              exportRunning == nil,
              let result = currentExportResult,
              let jobID = result.activityJobID,
              jobs.entries.contains(where: { $0.id == jobID && !$0.deliveries.isEmpty }) else {
            return nil
        }
        return jobID
    }

    /// Why the latest export's delivery report cannot be opened right now, or `nil` when it can.
    var lastExportReportUnavailableReason: String? {
        if !hasActiveProject {
            return "Open or create a project first."
        }
        if exportRunning != nil {
            return "Wait for the current export to finish."
        }
        guard let result = currentExportResult else {
            return "Export a file first."
        }
        guard let jobID = result.activityJobID,
              jobs.entries.contains(where: { $0.id == jobID && !$0.deliveries.isEmpty }) else {
            return "There is no report for the last export."
        }
        return nil
    }

    /// Opens the Activity delivery report for the open project's latest export without starting a full scan.
    func showLastExportReport() {
        guard let jobID = currentExportReportJobID else { return }
        if previewFullscreen {
            leavePreviewFullscreen()
        }
        jobs.requestShowDeliveryReport(for: jobID, startFullScan: false)
    }

    /// Opens the Activity delivery report for the most recent completed export, starting a full scan
    /// when the file has only passed a quick check so far.
    func inspectLastExport() {
        guard let jobID = jobs.latestInspectableExportJobID,
              let job = jobs.entries.first(where: { $0.id == jobID }) else { return }
        let startScan = job.showsInspectAction(activeScan: jobs.activeDeliveryScans[jobID])
        jobs.requestShowDeliveryReport(for: jobID, startFullScan: startScan)
    }
}

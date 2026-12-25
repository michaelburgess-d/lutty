import Darwin
import Foundation
import LuttyCore
import LuttyDesignSystem
import os

/// One delivered file produced by a finished export job, together with its latest complete delivery record
/// and whether the person has opened its findings.
package struct DeliveredFile: Identifiable, Equatable, Sendable {
    /// Cached on-disk match state checked outside SwiftUI `body`.
    package enum FileState: String, Equatable, Hashable, Sendable {
        case unchanged
        case replaced
        case missing
    }

    /// Partial progress from a full scan stopped before completion. Kept alongside the last complete `record`
    /// so cancelling a scan never discards the earlier complete report or marks the file as inspected.
    package struct CancelledScan: Equatable, Sendable {
        package let report: DeliveryReport
        package let percent: Int

        package init(report: DeliveryReport, percent: Int) {
            self.report = report
            self.percent = percent
        }
    }

    package var id: String { url.standardizedFileURL.path }
    package let url: URL
    /// Last complete report (quick check or finished full scan) and what the export planned.
    package var record: DeliveryRecord
    /// True once the person has opened the report while this file had findings.
    package var findingsOpened: Bool
    /// On-disk state observed via `DeliveryReport.applies(to:)` outside `body`.
    package var fileState: FileState
    /// Partial report from the most recent cancelled full scan, if any.
    package var cancelledScan: CancelledScan?

    package init(
        url: URL,
        record: DeliveryRecord,
        findingsOpened: Bool = false,
        fileState: FileState = .unchanged,
        cancelledScan: CancelledScan? = nil
    ) {
        self.url = url.standardizedFileURL
        self.record = record
        self.findingsOpened = findingsOpened
        self.fileState = fileState
        self.cancelledScan = cancelledScan
    }

    package var failureCount: Int {
        record.report.findings.count(where: { $0.severity == .failure })
    }

    package var hasFault: Bool {
        record.report.outcome == .failed || failureCount > 0
    }

    package var warningCount: Int {
        record.report.findings.count(where: { $0.severity == .warning })
    }

    /// Count of actionable findings (faults and warnings) for pills, banners, notifications, and Export queue text.
    package var findingAlertCount: Int {
        failureCount + warningCount
    }

    package var hasUnopenedFindings: Bool {
        fileState == .unchanged && !findingsOpened && (hasFault || warningCount > 0)
    }

    package var hasTimeout: Bool {
        record.report.findings.contains(where: { $0.check == .timeout })
    }

    package var isNotChecked: Bool {
        record.report.coverage.isEmpty || record.report.coverage.allSatisfy { $0.status == .notChecked }
    }

    package var isPartlyChecked: Bool {
        !hasFault && warningCount == 0 && (record.report.outcome == .incomplete || hasTimeout)
    }

    package var isFullScanned: Bool {
        record.report.mode == .full && record.report.outcome != .cancelled
    }

    /// Observes whether `url` is missing, replaced, or still the exact file version that `report` inspected.
    /// Call off the main thread; never call inside SwiftUI `body`.
    package nonisolated static func observeFileState(url: URL, against report: DeliveryReport) -> FileState {
        guard url.isFileURL else { return .missing }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return .missing }
        return report.applies(to: url) ? .unchanged : .replaced
    }

    /// Plain-English summary of how far a cancelled full scan got, built from the engine's partial coverage entries.
    package var cancelledCoverageSummary: String? {
        guard let cancelledScan else { return nil }
        let parts = cancelledScan.report.coverage
            .filter { $0.status == .incomplete && !$0.coverage.isEmpty }
            .map(\.coverage)
        if !parts.isEmpty {
            return parts.joined(separator: " ")
        }
        return "Cancelled at \(cancelledScan.percent)%. This is not a full check."
    }

    /// Formats a finding count as `"1 thing to check"` or `"2 things to check"`.
    package static func thingsToCheckPhrase(_ count: Int) -> String {
        count == 1 ? "1 thing to check" : "\(count) things to check"
    }
}

/// Live progress for an in-flight full inspection scan tied to a finished export row.
package struct ActiveDeliveryScan: Equatable, Sendable {
    package let analysisJobID: UUID
    package let exportJobID: UUID
    package var fraction: Double
    package var currentFileIndex: Int
    package var totalFiles: Int
    package var currentFileName: String

    package var percent: Int {
        Int((min(1, max(0, fraction.isFinite ? fraction : 0)) * 100).rounded())
    }
}

package extension BackgroundJob {
    /// True when this finished export has delivered-file findings that have not yet been opened.
    var hasUnopenedDeliveryFindings: Bool {
        !state.isInFlight && deliveries.contains { $0.hasUnopenedFindings }
    }

    /// True when any unchanged delivered file in this finished export has a structural fault.
    var deliveryHasFault: Bool {
        !state.isInFlight && deliveries.contains { $0.fileState == .unchanged && $0.hasFault }
    }

    /// Warning count across unchanged delivered files (counting findings directly, never `outcome`).
    var deliveryWarningCount: Int {
        guard !state.isInFlight else { return 0 }
        return deliveries.reduce(0) { total, file in
            file.fileState == .unchanged ? total + file.warningCount : total
        }
    }

    /// Total actionable findings (faults + warnings) across unchanged delivered files.
    var deliveryFindingsAlertCount: Int {
        guard !state.isInFlight else { return 0 }
        return deliveries.reduce(0) { total, file in
            file.fileState == .unchanged ? total + file.findingAlertCount : total
        }
    }

    /// True when all delivered files for this finished export are known to be missing on disk.
    var allDeliveredFilesMissing: Bool {
        !state.isInFlight && !deliveries.isEmpty && deliveries.allSatisfy { $0.fileState == .missing }
    }

    /// True when any delivered file has changed on disk since it was last checked.
    var hasReplacedDeliveredFile: Bool {
        !state.isInFlight && deliveries.contains { $0.fileState == .replaced }
    }

    /// Returns whether `url` is present on disk according to cached `deliveries` state, or `nil` if `url` is not tracked.
    func cachedDeliveredFileExists(_ url: URL) -> Bool? {
        let standardized = url.standardizedFileURL
        guard let file = deliveries.first(where: { $0.url == standardized }) else { return nil }
        return file.fileState != .missing
    }

    /// True when the row's action button should read "Inspect" (opens the report and starts a full scan)
    /// rather than "See Report" (opens the report only).
    func showsInspectAction(activeScan: ActiveDeliveryScan?) -> Bool {
        guard state == .completed, !deliveries.isEmpty, activeScan == nil else { return false }
        guard exportWarnings.isEmpty else { return false }
        return deliveries.allSatisfy { file in
            file.fileState == .unchanged
                && !file.isFullScanned
                && !file.hasFault
                && file.warningCount == 0
                && file.cancelledScan == nil
                && file.record.report.outcome == .passed
        }
    }

    /// Plain-language status line for finished export rows carrying delivery reports.
    func deliveryStatusSummaryLine(activeScan: ActiveDeliveryScan?) -> String {
        guard state == .completed, !deliveries.isEmpty else { return statusSummaryLine }
        return "\(state.rawValue) · \(deliveryStatusPhrase(activeScan: activeScan))"
    }

    /// Status text after `"Completed ·"` matching the delivered-file copy table.
    func deliveryStatusPhrase(activeScan: ActiveDeliveryScan?) -> String {
        if let activeScan {
            return "Inspecting · \(activeScan.percent)%"
        }
        if allDeliveredFilesMissing {
            return deliveries.count == 1 ? "File moved or deleted" : "Files moved or deleted"
        }
        if deliveryHasFault {
            return deliveries.count == 1 ? "The file has a fault. Export it again." : "A file has a fault. Export it again."
        }
        let warnings = deliveryWarningCount
        if warnings > 0 {
            if deliveries.count == 1 {
                return "\(DeliveredFile.thingsToCheckPhrase(warnings)) in the file"
            }
            return DeliveredFile.thingsToCheckPhrase(warnings)
        }
        if deliveries.contains(where: { $0.fileState == .missing }) {
            return "File moved or deleted"
        }
        if deliveries.contains(where: { $0.fileState == .replaced }) {
            return "File changed since it was checked"
        }
        if let cancelled = deliveries.compactMap(\.cancelledScan).last {
            return "Inspection cancelled at \(cancelled.percent)%"
        }
        if deliveries.allSatisfy(\.isNotChecked) {
            return "Not checked"
        }
        if deliveries.contains(where: { $0.isNotChecked || $0.isPartlyChecked || $0.record.report.outcome != .passed }) {
            return "Partly checked"
        }
        if deliveries.allSatisfy(\.isFullScanned) {
            return "Inspected, no problems found"
        }
        return "Checked"
    }

    /// Concise VoiceOver value for the row's "See Report" button.
    func deliveryReportAccessibilityValue(activeScan: ActiveDeliveryScan?) -> String {
        if let activeScan {
            return "Inspecting, \(activeScan.percent) per cent"
        }
        if allDeliveredFilesMissing {
            return deliveries.count == 1 ? "File moved or deleted" : "Files moved or deleted"
        }
        if deliveryHasFault {
            return "Faulty"
        }
        let warnings = deliveryWarningCount
        if warnings > 0 {
            return "\(warnings) to check"
        }
        if deliveries.contains(where: { $0.fileState == .missing }) {
            return "File moved or deleted"
        }
        if deliveries.contains(where: { $0.fileState == .replaced }) {
            return "File changed since it was checked"
        }
        return deliveryStatusPhrase(activeScan: nil)
    }
}

extension BackgroundJobs {
    /// Most recent finished export job that has at least one delivered file to inspect.
    package var latestInspectableExportJobID: UUID? {
        entries.first { !$0.state.isInFlight && !$0.deliveries.isEmpty }?.id
    }

    /// Requests Activity to open straight to the delivery report for `jobID`, optionally starting a full scan.
    package func requestShowDeliveryReport(for jobID: UUID, startFullScan: Bool = false) {
        pendingDeliveryReportRequest = (jobID, startFullScan)
        var userInfo: [AnyHashable: Any] = [
            Self.reportJobIDUserInfoKey: jobID,
            Self.reportStartScanUserInfoKey: startFullScan,
        ]
        userInfo[Self.filterUserInfoKey] = ActivityFilter.exports.rawValue
        NotificationCenter.default.post(
            name: Self.showDeliveryReportRequestedNotification,
            object: nil,
            userInfo: userInfo
        )
    }

    /// Marks every delivered file's findings on `jobID` as opened, moving the row from Attention to Recent.
    package func markDeliveryFindingsOpened(for jobID: UUID) {
        reviseJob(jobID) { job in
            for index in job.deliveries.indices where !job.deliveries[index].findingsOpened {
                job.deliveries[index].findingsOpened = true
            }
        }
    }

    private struct RefreshedJobFileStates: Sendable {
        let jobID: UUID
        let states: [URL: DeliveredFile.FileState]
    }

    /// Refreshes on-disk `applies(to:)` state off the main thread for one export job (or every finished export job).
    package func refreshDeliveryFileStates(for jobID: UUID? = nil) {
        let targets: [(jobID: UUID, files: [(url: URL, report: DeliveryReport)])] = entries.compactMap { job in
            guard !job.state.isInFlight, !job.deliveries.isEmpty else { return nil }
            if let jobID, job.id != jobID { return nil }
            return (job.id, job.deliveries.map { ($0.url, $0.record.report) })
        }
        guard !targets.isEmpty else { return }
        Task.detached(priority: .utility) { [weak self] in
            var observed: [RefreshedJobFileStates] = []
            observed.reserveCapacity(targets.count)
            for target in targets {
                var states: [URL: DeliveredFile.FileState] = [:]
                for item in target.files {
                    states[item.url] = DeliveredFile.observeFileState(url: item.url, against: item.report)
                }
                observed.append(RefreshedJobFileStates(jobID: target.jobID, states: states))
            }
            let results = observed
            await MainActor.run { [weak self] in
                guard let self else { return }
                for entry in results {
                    self.reviseJob(entry.jobID) { job in
                        for index in job.deliveries.indices {
                            let url = job.deliveries[index].url
                            if let state = entry.states[url] {
                                job.deliveries[index].fileState = state
                            }
                        }
                    }
                }
            }
        }
    }

    /// Checks a single delivered file's on-disk revision right before playback jump, updating the job row if it changed.
    package func checkDeliveryFileState(for jobID: UUID, url: URL) async -> DeliveredFile.FileState {
        let standardized = url.standardizedFileURL
        guard let job = entries.first(where: { $0.id == jobID }),
              let file = job.deliveries.first(where: { $0.url == standardized }) else {
            return .missing
        }
        let report = file.record.report
        let state = await Task.detached(priority: .userInitiated) {
            DeliveredFile.observeFileState(url: standardized, against: report)
        }.value
        reviseJob(jobID) { job in
            if let index = job.deliveries.firstIndex(where: { $0.url == standardized }) {
                job.deliveries[index].fileState = state
            }
        }
        return state
    }

    /// Runs a full inspection scan across all delivered files of `exportJobID` as a cancellable `.analysis` job.
    /// Removes the `.analysis` job when done and writes complete, non-stale results back onto the export row.
    package func startFullDeliveryScan(for exportJobID: UUID) {
        guard activeDeliveryScans[exportJobID] == nil else { return }
        guard let exportJob = entries.first(where: { $0.id == exportJobID }),
              !exportJob.state.isInFlight,
              !exportJob.deliveries.isEmpty else { return }

        let targets = exportJob.deliveries.map { (url: $0.url, expectation: $0.record.expectation) }
        let total = targets.count
        let scanTitle = total == 1
            ? "Inspect \(targets[0].url.lastPathComponent)"
            : "Inspect \(exportJob.title)"

        let analysisJobID = start(
            scanTitle,
            kind: .analysis,
            detail: "Inspecting · 0%",
            outputURL: exportJob.outputURL,
            scope: exportJob.resolvedScope,
            sourceDestination: exportJob.resolvedSourceDestination
        ) { [weak self] in
            self?.cancelFullDeliveryScan(for: exportJobID)
        }

        activeDeliveryScans[exportJobID] = ActiveDeliveryScan(
            analysisJobID: analysisJobID,
            exportJobID: exportJobID,
            fraction: 0,
            currentFileIndex: 0,
            totalFiles: total,
            currentFileName: targets[0].url.lastPathComponent
        )

        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await runFullDeliveryScan(
                exportJobID: exportJobID,
                analysisJobID: analysisJobID,
                targets: targets,
                outputURL: exportJob.outputURL
            )
        }
        deliveryScanTasks[exportJobID] = task
    }

    /// Cancels an in-flight full inspection scan for `exportJobID`.
    package func cancelFullDeliveryScan(for exportJobID: UUID) {
        if let scan = activeDeliveryScans[exportJobID] {
            markCancelRequested(scan.analysisJobID)
        }
        deliveryScanTasks[exportJobID]?.cancel()
    }

    private struct SingleFileScanOutcome: Sendable {
        let url: URL
        let report: DeliveryReport?
        let fileExists: Bool
        let reportApplies: Bool
        let wasCancelled: Bool
        let failedUnexpectedly: Bool
    }

    private func runFullDeliveryScan(
        exportJobID: UUID,
        analysisJobID: UUID,
        targets: [(url: URL, expectation: DeliveryExpectation)],
        outputURL: URL?
    ) async {
        let total = max(1, targets.count)
        let lastSentPercent = OSAllocatedUnfairLock(initialState: -1)
        var anyCancelled = false
        var anyMissing = false
        var anyChanged = false
        var anyFault = false
        var totalFailures = 0
        var totalWarnings = 0
        var anyIncomplete = false

        for (index, target) in targets.enumerated() {
            if Task.isCancelled {
                anyCancelled = true
                break
            }

            if var scan = activeDeliveryScans[exportJobID] {
                scan.currentFileIndex = index
                scan.currentFileName = target.url.lastPathComponent
                activeDeliveryScans[exportJobID] = scan
            }

            // Propagate parent cancellation straight into the detached scan task so Cancel stops AVFoundation immediately.
            let scanTask = Task.detached(priority: .utility) { [self] in
                do {
                    let report = try await DeliveryInspector.full(
                        target.url,
                        expecting: target.expectation,
                        progress: { fileFraction in
                            let clamped = fileFraction.isFinite ? min(1, max(0, fileFraction)) : 0
                            let overall = (Double(index) + clamped) / Double(total)
                            let percent = Int((overall * 100).rounded())
                            let shouldReport = lastSentPercent.withLock { previous -> Bool in
                                guard percent != previous else { return false }
                                previous = percent
                                return true
                            }
                            guard shouldReport else { return }
                            Task { @MainActor in
                                guard var scan = self.activeDeliveryScans[exportJobID],
                                      scan.analysisJobID == analysisJobID else { return }
                                scan.fraction = overall
                                self.activeDeliveryScans[exportJobID] = scan
                                self.updateFraction(
                                    analysisJobID,
                                    fraction: overall,
                                    detail: "Inspecting · \(percent)%"
                                )
                            }
                        }
                    )
                    var info = stat()
                    let exists = target.url.isFileURL && lstat(target.url.path, &info) == 0
                    let applies = exists && report.applies(to: target.url)
                    return SingleFileScanOutcome(
                        url: target.url,
                        report: report,
                        fileExists: exists,
                        reportApplies: applies,
                        wasCancelled: report.outcome == .cancelled || Task.isCancelled,
                        failedUnexpectedly: false
                    )
                } catch is CancellationError {
                    var info = stat()
                    let exists = target.url.isFileURL && lstat(target.url.path, &info) == 0
                    return SingleFileScanOutcome(
                        url: target.url,
                        report: nil,
                        fileExists: exists,
                        reportApplies: false,
                        wasCancelled: true,
                        failedUnexpectedly: false
                    )
                } catch {
                    var info = stat()
                    let exists = target.url.isFileURL && lstat(target.url.path, &info) == 0
                    return SingleFileScanOutcome(
                        url: target.url,
                        report: nil,
                        fileExists: exists,
                        reportApplies: false,
                        wasCancelled: Task.isCancelled,
                        failedUnexpectedly: true
                    )
                }
            }
            let fileOutcome: SingleFileScanOutcome = await withTaskCancellationHandler {
                await scanTask.value
            } onCancel: {
                scanTask.cancel()
            }

            let currentPercent = activeDeliveryScans[exportJobID]?.percent
                ?? Int((Double(index) / Double(total) * 100).rounded())

            if fileOutcome.wasCancelled {
                anyCancelled = true
                // Keep the last complete report; only record the partial cancelled scan for display.
                let existingReport = entries.first(where: { $0.id == exportJobID })?
                    .deliveries.first(where: { $0.url == target.url })?.record.report
                let reobservedState: DeliveredFile.FileState
                if let existingReport {
                    reobservedState = await Task.detached(priority: .utility) {
                        DeliveredFile.observeFileState(url: target.url, against: existingReport)
                    }.value
                } else {
                    reobservedState = fileOutcome.fileExists ? .unchanged : .missing
                }
                let partialReport = fileOutcome.report ?? DeliveryReport(
                    mode: .full,
                    outcome: .cancelled,
                    findings: [],
                    coverage: [],
                    bytes: existingReport?.bytes ?? 0,
                    revision: existingReport?.revision ?? ""
                )
                reviseJob(exportJobID) { job in
                    guard let fileIndex = job.deliveries.firstIndex(where: { $0.url == target.url }) else { return }
                    job.deliveries[fileIndex].fileState = reobservedState
                    job.deliveries[fileIndex].cancelledScan = DeliveredFile.CancelledScan(
                        report: partialReport,
                        percent: currentPercent
                    )
                }
                break
            }

            if !fileOutcome.fileExists {
                anyMissing = true
                reviseJob(exportJobID) { job in
                    guard let fileIndex = job.deliveries.firstIndex(where: { $0.url == target.url }) else { return }
                    job.deliveries[fileIndex].fileState = .missing
                    job.deliveries[fileIndex].cancelledScan = nil
                }
                continue
            }

            guard let report = fileOutcome.report, !fileOutcome.failedUnexpectedly else {
                anyIncomplete = true
                continue
            }

            let changedDuringScan = !fileOutcome.reportApplies
                || report.findings.contains(where: { $0.check == .file && $0.severity == .note })
            if changedDuringScan {
                // Never let a stale scan mark a file as inspected.
                anyChanged = true
                reviseJob(exportJobID) { job in
                    guard let fileIndex = job.deliveries.firstIndex(where: { $0.url == target.url }) else { return }
                    job.deliveries[fileIndex].fileState = .replaced
                    job.deliveries[fileIndex].cancelledScan = nil
                }
                continue
            }

            let isVisibleNow = visibleDeliveryReportJobID == exportJobID
            reviseJob(exportJobID) { job in
                guard let fileIndex = job.deliveries.firstIndex(where: { $0.url == target.url }) else { return }
                job.deliveries[fileIndex].record.report = report
                job.deliveries[fileIndex].fileState = .unchanged
                job.deliveries[fileIndex].cancelledScan = nil
                let hasFindings = job.deliveries[fileIndex].hasFault || job.deliveries[fileIndex].warningCount > 0
                job.deliveries[fileIndex].findingsOpened = hasFindings ? isVisibleNow : true
            }

            let failureCount = report.findings.count(where: { $0.severity == .failure })
            if report.outcome == .failed || failureCount > 0 {
                anyFault = true
            }
            totalFailures += failureCount
            totalWarnings += report.findings.count(where: { $0.severity == .warning })
            if report.outcome == .incomplete {
                anyIncomplete = true
            }
        }

        deliveryScanTasks[exportJobID] = nil
        if activeDeliveryScans[exportJobID]?.analysisJobID == analysisJobID {
            activeDeliveryScans[exportJobID] = nil
        }

        let notificationDetail: String
        let announcement: String
        let finalState: BackgroundJob.State
        if anyCancelled {
            finalState = .cancelled
            notificationDetail = "Inspection cancelled"
            announcement = "Inspection cancelled."
        } else if anyMissing {
            finalState = .completed
            notificationDetail = "File moved or deleted"
            announcement = "Inspection stopped. The file was moved or deleted."
        } else if anyChanged {
            finalState = .completed
            notificationDetail = "File changed since it was checked"
            announcement = "The file changed during inspection. Inspect it again."
        } else if anyFault {
            finalState = .completed
            notificationDetail = "The file has a fault. Export it again."
            announcement = "Inspection finished. The file has a fault."
        } else if totalWarnings > 0 {
            finalState = .completed
            notificationDetail = DeliveredFile.thingsToCheckPhrase(totalWarnings)
            announcement = "Inspection finished. \(DeliveredFile.thingsToCheckPhrase(totalWarnings))."
        } else if anyIncomplete {
            finalState = .completed
            notificationDetail = "Partly checked"
            announcement = "Inspection finished. Some checks could not run."
        } else {
            finalState = .completed
            notificationDetail = "No problems found"
            announcement = "Inspection finished. No problems found."
        }

        removeFinishedDeliveryScan(
            analysisJobID,
            state: finalState,
            detail: notificationDetail,
            outputURL: outputURL,
            findingsCount: anyCancelled ? 0 : (totalFailures + totalWarnings),
            hasDeliveryFault: !anyCancelled && anyFault
        )
        luttyAnnounce(announcement, urgent: anyFault, group: "inspection")
    }
}

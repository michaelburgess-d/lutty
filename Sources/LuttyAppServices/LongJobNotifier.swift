import AppKit
import Foundation
import LuttyCore
@preconcurrency import UserNotifications
import LuttyDesignSystem

/// Posts a single macOS user notification per background-job batch when work running longer than 10 seconds finishes
/// or fails while Lutty is inactive and `appearance.notifications.longJobs` is enabled (Plan 65 UX-207 & Plan 58
/// UX-254). Requests notification permission lazily on the first relevant job — never at launch — and degrades
/// silently on ad-hoc/unsigned/headless builds.
@MainActor
package final class LongJobNotifier {
    package nonisolated static let settingKey = "appearance.notifications.longJobs"
    package nonisolated static let minimumDuration: TimeInterval = 10.0

    package nonisolated static let categoryWithOutputID = "com.lutty.longJob.withOutput"
    package nonisolated static let categoryDefaultID = "com.lutty.longJob.default"
    package nonisolated static let categoryLiveID = "com.lutty.live"
    package nonisolated static let showInFinderActionID = "com.lutty.action.showInFinder"
    package nonisolated static let showJobsActionID = "com.lutty.action.showJobs"
    package nonisolated static let outputPathUserInfoKey = "outputPath"

    package struct JobOutcome: Equatable, Sendable {
        package let id: UUID
        package let title: String
        package let kind: BackgroundJob.Kind
        package let state: BackgroundJob.State
        package let detail: String?
        package let outputURL: URL?
        package let duration: TimeInterval
        package let findingsCount: Int
        package let hasDeliveryFault: Bool

        package init(
            id: UUID,
            title: String,
            kind: BackgroundJob.Kind,
            state: BackgroundJob.State,
            detail: String?,
            outputURL: URL?,
            duration: TimeInterval,
            findingsCount: Int = 0,
            hasDeliveryFault: Bool = false
        ) {
            self.id = id
            self.title = title
            self.kind = kind
            self.state = state
            self.detail = detail
            self.outputURL = outputURL
            self.duration = duration
            self.findingsCount = findingsCount
            self.hasDeliveryFault = hasDeliveryFault
        }
    }

    package struct NotificationPayload: Equatable, Sendable {
        package let title: String
        package let body: String
        package let outputURL: URL?
    }

    private final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
        private struct CompletionBox: @unchecked Sendable {
            let call: () -> Void
        }

        private let onShowJobs: @Sendable @MainActor () -> Void
        private let onOpenLiveNotice: @Sendable @MainActor () -> Void

        init(onShowJobs: @escaping @Sendable @MainActor () -> Void,
             onOpenLiveNotice: @escaping @Sendable @MainActor () -> Void) {
            self.onShowJobs = onShowJobs
            self.onOpenLiveNotice = onOpenLiveNotice
        }

        func userNotificationCenter(
            _ center: UNUserNotificationCenter,
            didReceive response: UNNotificationResponse,
            withCompletionHandler completionHandler: @escaping () -> Void
        ) {
            let actionID = response.actionIdentifier
            let outputPath = response.notification.request.content.userInfo[LongJobNotifier.outputPathUserInfoKey] as? String
            let isLiveNotice = response.notification.request.content.categoryIdentifier == LongJobNotifier.categoryLiveID
            let showJobs = onShowJobs
            let openLiveNotice = onOpenLiveNotice
            let finish = CompletionBox(call: completionHandler)
            Task { @MainActor in
                defer { finish.call() }
                if isLiveNotice {
                    if actionID == UNNotificationDefaultActionIdentifier { openLiveNotice() }
                    return
                }
                switch actionID {
                case LongJobNotifier.showInFinderActionID:
                    if let outputPath {
                        Self.revealInFinder(path: outputPath)
                    }
                case LongJobNotifier.showJobsActionID, UNNotificationDefaultActionIdentifier:
                    NSApp?.activate()
                    showJobs()
                default:
                    break
                }
            }
        }

        func userNotificationCenter(
            _ center: UNUserNotificationCenter,
            willPresent notification: UNNotification,
            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
        ) {
            // Long-job notifications only target background completions; suppress if Lutty became active first.
            completionHandler([])
        }

        @MainActor
        private static func revealInFinder(path: String) {
            let url = URL(fileURLWithPath: path)
            let fileManager = FileManager.default
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
                if isDirectory.boolValue {
                    NSWorkspace.shared.open(url)
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                return
            }
            let parent = url.deletingLastPathComponent()
            if fileManager.fileExists(atPath: parent.path) {
                NSWorkspace.shared.open(parent)
            }
        }
    }

    private var startedAt: [UUID: Date] = [:]
    private var batchStartedAt: Date?
    private var batchOutcomes: [JobOutcome] = []
    private var centerConfigured = false
    private var notificationsUnavailable = false
    private var notificationDelegate: NotificationDelegate?

    /// Optional callback invoked when the user clicks the notification or its `Show Activity` action.
    /// Defaults to posting `BackgroundJobs.showJobsRequestedNotification`.
    package var onShowJobs: (@Sendable @MainActor () -> Void)?

    /// Called when the person clicks a notice posted with `postLiveNotice(title:body:)`.
    package var onOpenLiveNotice: (@Sendable @MainActor () -> Void)?

    /// Records active jobs entering `BackgroundJobs` so elapsed batch and job durations can be measured.
    package func recordStarted(_ ids: [UUID], now: Date = .now) {
        guard !ids.isEmpty else { return }
        if batchStartedAt == nil {
            batchStartedAt = now
        }
        for id in ids where startedAt[id] == nil {
            startedAt[id] = now
        }
    }

    /// Preserves start timing when `BackgroundJobs.useID(_:inPlaceOf:)` swaps a job's identifier.
    package func replaceID(_ oldID: UUID, with newID: UUID) {
        if let started = startedAt.removeValue(forKey: oldID) {
            startedAt[newID] = started
        }
    }

    /// Records a job reaching a terminal state; posts ONE notification once the active batch drains to zero.
    package func recordFinished(
        job: BackgroundJob,
        state: BackgroundJob.State,
        detail: String?,
        outputURL: URL?,
        remainingActiveCount: Int,
        findingsCount: Int? = nil,
        hasDeliveryFault: Bool? = nil,
        now: Date = .now
    ) {
        let start = startedAt.removeValue(forKey: job.id) ?? batchStartedAt ?? now
        let duration = max(0, now.timeIntervalSince(start))
        batchOutcomes.append(JobOutcome(
            id: job.id,
            title: job.title,
            kind: job.kind,
            state: state,
            detail: detail,
            outputURL: outputURL,
            duration: duration,
            findingsCount: findingsCount ?? job.deliveryFindingsAlertCount,
            hasDeliveryFault: hasDeliveryFault ?? job.deliveryHasFault
        ))

        guard remainingActiveCount == 0 else { return }

        let outcomes = batchOutcomes
        let batchElapsed = batchStartedAt.map { max(0, now.timeIntervalSince($0)) } ?? duration
        batchOutcomes.removeAll()
        batchStartedAt = nil
        startedAt.removeAll()

        let effectiveElapsed = max(batchElapsed, outcomes.map(\.duration).max() ?? 0)
        maybePostBatchNotification(outcomes: outcomes, elapsed: effectiveElapsed)
    }

    // MARK: - Pure decision & copy formatting (testable headlessly)

    package nonisolated static func shouldNotify(
        outcomes: [JobOutcome],
        elapsed: TimeInterval,
        minimumDuration: TimeInterval = minimumDuration,
        isAppActive: Bool,
        settingEnabled: Bool
    ) -> Bool {
        guard settingEnabled, !isAppActive, elapsed > minimumDuration else { return false }
        return outcomes.contains { $0.state == .completed || $0.state == .failed }
    }

    package nonisolated static func buildPayload(for outcomes: [JobOutcome]) -> NotificationPayload? {
        let completed = outcomes.filter { $0.state == .completed }
        let failed = outcomes.filter { $0.state == .failed }
        guard !completed.isEmpty || !failed.isEmpty else { return nil }

        let outputURL = completed.isEmpty ? nil : representativeOutputURL(from: completed)

        if !failed.isEmpty {
            return buildFailurePayload(completed: completed, failed: failed, outputURL: outputURL)
        }
        return buildSuccessPayload(completed: completed, outputURL: outputURL)
    }

    // MARK: - Delivery

    private func maybePostBatchNotification(outcomes: [JobOutcome], elapsed: TimeInterval) {
        guard !notificationsUnavailable, SystemFeedbackEnvironment.supportsUserNotifications, let app = NSApp else {
            return
        }
        let settingEnabled = SettingsStore.shared.bool(for: Self.settingKey)
        guard Self.shouldNotify(
            outcomes: outcomes,
            elapsed: elapsed,
            isAppActive: app.isActive,
            settingEnabled: settingEnabled
        ) else {
            return
        }
        guard let payload = Self.buildPayload(for: outcomes) else { return }
        deliver(payload)
    }

    private func configureCenterIfNeeded() {
        guard !centerConfigured else { return }
        centerConfigured = true

        let delegate: NotificationDelegate
        if let existing = notificationDelegate {
            delegate = existing
        } else {
            let created = NotificationDelegate(
                onShowJobs: { [weak self] in
                    if let handler = self?.onShowJobs {
                        handler()
                    } else {
                        NotificationCenter.default.post(name: BackgroundJobs.showJobsRequestedNotification, object: nil)
                    }
                },
                onOpenLiveNotice: { [weak self] in self?.onOpenLiveNotice?() }
            )
            notificationDelegate = created
            delegate = created
        }

        let center = UNUserNotificationCenter.current()
        let showInFinder = UNNotificationAction(
            identifier: Self.showInFinderActionID,
            title: "Reveal in Finder",
            options: [.foreground]
        )
        let showJobs = UNNotificationAction(
            identifier: Self.showJobsActionID,
            title: "Show Activity",
            options: [.foreground]
        )
        let withOutput = UNNotificationCategory(
            identifier: Self.categoryWithOutputID,
            actions: [showInFinder, showJobs],
            intentIdentifiers: [],
            options: []
        )
        let defaultCategory = UNNotificationCategory(
            identifier: Self.categoryDefaultID,
            actions: [showJobs],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([withOutput, defaultCategory])
        center.delegate = delegate
    }

    /// Tells someone working in another app that a recording or broadcast failed. It never asks for permission: it
    /// returns `false` when notifications are off or not allowed yet, so the caller can say it another way.
    package func postLiveNotice(title: String, body: String) async -> Bool {
        guard !notificationsUnavailable, SystemFeedbackEnvironment.supportsUserNotifications,
              SettingsStore.shared.bool(for: Self.settingKey) else { return false }
        configureCenterIfNeeded()
        return await Self.deliverLiveNotice(title: title, body: body)
    }

    private nonisolated static func deliverLiveNotice(title: String, body: String) async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized, settings.alertSetting == .enabled else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = categoryLiveID
        do {
            try await center.add(UNNotificationRequest(
                identifier: "lutty.live.\(UUID().uuidString)", content: content, trigger: nil))
            return true
        } catch {
            return false
        }
    }

    private func deliver(_ payload: NotificationPayload) {
        configureCenterIfNeeded()

        Task { [weak self] in
            let centerAvailable = await Self.deliverPayload(payload)
            if !centerAvailable {
                self?.notificationsUnavailable = true
            }
        }
    }

    private nonisolated static func deliverPayload(_ payload: NotificationPayload) async -> Bool {
        let center = UNUserNotificationCenter.current()

        let settings = await center.notificationSettings()
        let authorized: Bool
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            authorized = true
        case .notDetermined:
            do {
                authorized = try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                // Ad-hoc / unsigned builds or restricted sessions: degrade silently to Dock-only progress.
                return false
            }
        case .denied:
            return true
        @unknown default:
            return true
        }
        guard authorized else { return true }

        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.body = payload.body
        content.sound = .default
        if let outputURL = payload.outputURL {
            content.categoryIdentifier = categoryWithOutputID
            content.userInfo = [outputPathUserInfoKey: outputURL.path]
        } else {
            content.categoryIdentifier = categoryDefaultID
        }

        let request = UNNotificationRequest(
            identifier: "lutty.longJob.\(UUID().uuidString)",
            content: content,
            trigger: nil
        )
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }

    // MARK: - Payload helpers

    private nonisolated static func buildSuccessPayload(
        completed: [JobOutcome],
        outputURL: URL?
    ) -> NotificationPayload {
        if completed.count == 1, let job = completed.first {
            switch job.kind {
            case .export, .composite, .unify:
                let title = "\(job.kind.rawValue) Finished"
                let checkSuffix = deliveryCheckSuffix(for: [job], singleFile: true)
                if let folder = folderDisplayName(for: job.outputURL) {
                    return NotificationPayload(
                        title: title,
                        body: "Exported \(job.title) to \(folder)/\(checkSuffix)",
                        outputURL: outputURL
                    )
                }
                if !checkSuffix.isEmpty {
                    return NotificationPayload(
                        title: title,
                        body: "\(job.title)\(checkSuffix)",
                        outputURL: outputURL
                    )
                }
                let body = cleanedDetail(job.detail).map { "\(job.title) — \($0)" } ?? job.title
                return NotificationPayload(title: title, body: body, outputURL: outputURL)
            case .modelDownload:
                return NotificationPayload(title: "Model Downloaded", body: job.title, outputURL: outputURL)
            default:
                let title = "\(job.kind.rawValue) Finished"
                let body = cleanedDetail(job.detail).map { "\(job.title) — \($0)" } ?? job.title
                return NotificationPayload(title: title, body: body, outputURL: outputURL)
            }
        }

        let kinds = Set(completed.map(\.kind))
        if kinds.count == 1, let onlyKind = kinds.first {
            switch onlyKind {
            case .export, .composite, .unify:
                let title = "\(onlyKind.rawValue) Finished"
                let checkSuffix = deliveryCheckSuffix(for: completed, singleFile: false)
                if let folder = folderDisplayName(for: outputURL) {
                    return NotificationPayload(
                        title: title,
                        body: "Exported \(completed.count) files to \(folder)/\(checkSuffix)",
                        outputURL: outputURL
                    )
                }
                return NotificationPayload(
                    title: title,
                    body: "Exported \(completed.count) files\(checkSuffix)",
                    outputURL: outputURL
                )
            case .modelDownload:
                return NotificationPayload(
                    title: "Models Downloaded",
                    body: "\(completed.count) models downloaded",
                    outputURL: outputURL
                )
            case .analysis:
                let checkSuffix = deliveryCheckSuffix(for: completed, singleFile: false)
                return NotificationPayload(
                    title: "Analysis Finished",
                    body: "Finished \(completed.count) analysis jobs\(checkSuffix)",
                    outputURL: outputURL
                )
            case .generation:
                return NotificationPayload(
                    title: "Cloud AI Finished",
                    body: "Finished \(completed.count) Cloud AI jobs",
                    outputURL: outputURL
                )
            default:
                return NotificationPayload(
                    title: "\(onlyKind.rawValue) Finished",
                    body: "Finished \(completed.count) \(onlyKind.rawValue.lowercased()) jobs",
                    outputURL: outputURL
                )
            }
        }

        let checkSuffix = deliveryCheckSuffix(for: completed, singleFile: false)
        return NotificationPayload(
            title: "\(completed.count) Jobs Finished",
            body: "Finished \(completed.count) background jobs\(checkSuffix)",
            outputURL: outputURL
        )
    }

    private nonisolated static func deliveryCheckSuffix(
        for outcomes: [JobOutcome],
        singleFile: Bool
    ) -> String {
        if outcomes.contains(where: \.hasDeliveryFault) {
            return singleFile
                ? " — the file has a fault. Export it again."
                : " — a file has a fault. Export it again."
        }
        let totalFindings = outcomes.reduce(0) { $0 + $1.findingsCount }
        if totalFindings > 0 {
            return " — \(DeliveredFile.thingsToCheckPhrase(totalFindings))"
        }
        return ""
    }

    private nonisolated static func buildFailurePayload(
        completed: [JobOutcome],
        failed: [JobOutcome],
        outputURL: URL?
    ) -> NotificationPayload {
        if completed.isEmpty, failed.count == 1, let job = failed.first {
            let title = "\(job.kind.rawValue) Failed"
            let body: String
            if let cause = cleanedDetail(job.detail) {
                body = job.title.isEmpty || cause == job.title ? cause : "\(job.title) — \(cause)"
            } else {
                body = job.title.isEmpty ? "The background job could not be completed." : job.title
            }
            return NotificationPayload(title: title, body: body, outputURL: outputURL)
        }

        let title: String
        if completed.isEmpty {
            let kinds = Set(failed.map(\.kind))
            if kinds.count == 1, let onlyKind = kinds.first {
                title = "\(failed.count) \(pluralKindName(onlyKind)) Failed"
            } else {
                title = "\(failed.count) Jobs Failed"
            }
        } else {
            title = "\(completed.count) Finished, \(failed.count) Failed"
        }

        let primaryFailed = failed.first(where: { cleanedDetail($0.detail) != nil })
            ?? failed.first(where: { !$0.title.isEmpty })
            ?? failed[0]
        let body: String
        if let cause = cleanedDetail(primaryFailed.detail) {
            body = primaryFailed.title.isEmpty || cause == primaryFailed.title
                ? cause
                : "\(primaryFailed.title) — \(cause)"
        } else {
            body = primaryFailed.title.isEmpty ? "\(failed.count) background jobs failed." : primaryFailed.title
        }
        return NotificationPayload(title: title, body: body, outputURL: outputURL)
    }

    private nonisolated static func representativeOutputURL(from outcomes: [JobOutcome]) -> URL? {
        let urls = outcomes.compactMap(\.outputURL).map(\.standardizedFileURL)
        guard !urls.isEmpty else { return nil }
        if urls.count == 1 { return urls[0] }
        let directories = Set(urls.map { url -> URL in
            url.hasDirectoryPath ? url : url.deletingLastPathComponent()
        })
        if directories.count == 1 { return directories.first }
        return urls[0]
    }

    private nonisolated static func folderDisplayName(for url: URL?) -> String? {
        guard let url else { return nil }
        let standardized = url.standardizedFileURL
        let folder = standardized.hasDirectoryPath ? standardized : standardized.deletingLastPathComponent()
        let name = folder.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != "/" else { return nil }
        return name
    }

    private nonisolated static func cleanedDetail(_ detail: String?) -> String? {
        guard let trimmed = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private nonisolated static func pluralKindName(_ kind: BackgroundJob.Kind) -> String {
        switch kind {
        case .export: "Exports"
        case .modelDownload: "Model Downloads"
        case .analysis: "Analyses"
        case .automation: "Workflows"
        default: "\(kind.rawValue) Jobs"
        }
    }

    package init() {}
}

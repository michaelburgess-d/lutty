import Foundation
import LuttyAppServices
import LuttyCore
import LuttyDesignSystem
import SwiftUI

// What Lutty tells the person about the last thing they did: a failure, which stays until it is dismissed or the same
// action works, or a result, which fades. The status bar shows both; Full Screen Preview shows a failure that stops
// the picture. Report every error through `Workspace.report`, never by putting `localizedDescription` in a string.

/// Only the views that draw a notice watch this, so posting one never redraws the workspace.
@MainActor
final class WorkspaceNotices: ObservableObject {
    @Published private(set) var board = FailureBoard()
    /// What a command just did, for a few seconds.
    @Published private(set) var result: String?

    static let resultLifetime: Duration = .seconds(8)
    /// A failure that keeps repeating is spoken again only after this long.
    private static let repeatSpeechInterval: Duration = .seconds(10)

    private var remedies: [UUID: LuttyRemedy] = [:]
    private var lastSpoken: [UUID: ContinuousClock.Instant] = [:]
    private var expiry: Task<Void, Never>?

    func remedy(for id: UUID) -> LuttyRemedy? { remedies[id] }

    func post(_ failure: FailureText, remedy: LuttyRemedy?, blocksViewing: Bool) {
        let shown = board.post(FailureNotice(failure: failure, blocksViewing: blocksViewing))
        remedies[shown.id] = remedy
        forgetRemovedNotices()
        clearResult()
        let now = ContinuousClock.now
        if let last = lastSpoken[shown.id], now - last < Self.repeatSpeechInterval { return }
        lastSpoken[shown.id] = now
        luttyAnnounce(failure.text, urgent: true)
    }

    func resolve(_ doing: String) {
        guard board.notices.contains(where: { $0.failure.doing == doing }) else { return }
        board.resolve(doing)
        forgetRemovedNotices()
    }

    func showResult(_ text: String) {
        if result != text { result = text }
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: Self.resultLifetime) } catch { return }
            self?.clearResult()
        }
    }

    func clearResult() {
        expiry?.cancel()
        expiry = nil
        if result != nil { result = nil }
    }

    private func forgetRemovedNotices() {
        let kept = Set(board.notices.map(\.id))
        remedies = remedies.filter { kept.contains($0.key) }
        lastSpoken = lastSpoken.filter { kept.contains($0.key) }
    }
}

extension Workspace {
    /// The one way to tell the person that something failed. Shows, speaks and records it. Cancelled work is ignored.
    ///
    /// - Parameters:
    ///   - doing: what failed, to follow "Couldn’t": "save the project". Call `succeeded(doing:)` with the same words
    ///     when it works, so the old failure goes away.
    ///   - unaffected: what is safe, as a sentence. Say "Nothing was changed." only where the code shows it.
    ///   - next: one button that helps.
    ///   - jobID: the Activity job this failure ended. It is marked failed, with the technical text behind Details.
    ///   - delayed: the same for a job that shows in Activity only when it takes long.
    ///   - blocksViewing: the person asked to see or play something and can’t, so say so over Full Screen Preview too.
    func report(_ error: any Error, doing: String, unaffected: String? = nil, next: LuttyRemedy? = nil,
                job jobID: UUID? = nil, delayed: DelayedBackgroundJob? = nil, blocksViewing: Bool = false) {
        guard !FailureText.isCancellation(error) else {
            if let jobID { jobs.finish(jobID, state: .cancelled) }
            delayed?.cancel()
            return
        }
        report(FailureText(doing: doing, unaffected: unaffected, error: error), next: next, job: jobID,
               delayed: delayed, blocksViewing: blocksViewing)
    }

    /// The same for a failure whose reason is already in plain words. `isRecorded` means Activity has a row for it.
    func report(_ failure: FailureText, next: LuttyRemedy? = nil, job jobID: UUID? = nil,
                delayed: DelayedBackgroundJob? = nil, blocksViewing: Bool = false, isRecorded: Bool = false) {
        let hasRow = isRecorded || jobID != nil || delayed?.jobID != nil
        if let jobID { jobs.fail(jobID, with: failure) }
        delayed?.fail(with: failure)
        if !hasRow { jobs.recordProblem(failure) }
        notices.post(failure, remedy: next, blocksViewing: blocksViewing)
    }

    /// Clears the failure an earlier try at the same action left, here, in Activity and on the Project Hub. `doing` must
    /// match the words given to `report`; `Scripts/dev check` looks for the pair.
    func succeeded(doing: String) {
        notices.resolve(doing)
        jobs.settleFailure(doing: doing)
        projectSession.clearError(doing: doing)
    }

    /// The person has read a failure and put it away. It clears the same places as success does.
    func dismissFailure(_ failure: FailureText) { succeeded(doing: failure.doing) }

    /// Puts away the error on the Project Hub or in Project Settings.
    func dismissProjectError() {
        if let doing = projectSession.errorAction { succeeded(doing: doing) }
        projectSession.clearError()
    }

    /// Shows a status message as a result when it reads as one. See `StatusLine`.
    func showStatusResult(_ status: String) {
        guard let text = StatusLine.result(status, isToolHint: StatusTrayModel.isTransientToolHint(status)) else { return }
        notices.showResult(text)
    }
}

// MARK: - The line in the status bar

/// The failure to show now and what its buttons do.
@MainActor
struct FailureLine {
    let notice: FailureNotice
    let remedy: LuttyRemedy?
    let onShowActivity: () -> Void
    let onDismiss: () -> Void

    init?(_ workspace: Workspace) {
        let notices = workspace.notices
        guard let notice = notices.board.current else { return nil }
        self.notice = notice
        remedy = notices.remedy(for: notice.id)
        onShowActivity = { workspace.jobs.requestShowActivity(filter: .all) }
        onDismiss = { workspace.dismissFailure(notice.failure) }
    }
}

/// A failure in the status bar: an icon, one line, the next step and a dismiss button. Pressing the words opens the
/// whole message, because one line often can’t hold it.
struct FailureNoticeRow: View {
    let line: FailureLine
    var fixedWidth = false

    @StateObject private var showsMessage = BoolBox(false)

    private var notice: FailureNotice { line.notice }
    private var remedy: LuttyRemedy? { line.remedy }

    private var spokenText: String {
        notice.count > 1 ? "\(notice.failure.text) Happened \(notice.count) times." : notice.failure.text
    }

    var body: some View {
        HStack(spacing: 6) {
            Button { showsMessage.value.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: LuttyNoticeSeverity.error.defaultSystemImage)
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.error)
                        .accessibilityHidden(true)
                    Text(notice.failure.text)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if notice.count > 1 {
                        Text("×\(notice.count)")
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize()
                            .accessibilityHidden(true)
                    }
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .optionTooltip("Show the Whole Message", detail: notice.failure.text)
            .accessibilityLabel("Problem: \(spokenText)")
            .accessibilityIdentifier("lutty.status.problem")
            .popover(isPresented: $showsMessage.value, arrowEdge: .top) { message }

            if let remedy {
                Button(remedy.title, action: remedy.action)
                    .buttonStyle(LuttyLinkButtonStyle())
                    .fixedSize()
                    .optionTooltip(remedy.title, detail: remedy.detail)
                    .accessibilityIdentifier("lutty.status.problem.next")
            }
            LuttyCloseButton(label: "Dismiss Problem", detail: "Hides this message. It comes back only if this fails again.",
                             accessibilityIdentifier: "lutty.status.problem.dismiss", action: line.onDismiss)
                .fixedSize()
        }
        .frame(minHeight: 24)
        .fixedSize(horizontal: fixedWidth, vertical: false)
        .accessibilityElement(children: .contain)
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            Text(notice.failure.title)
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.primary)
                .fixedSize(horizontal: false, vertical: true)
            if !notice.failure.message.isEmpty {
                Text(notice.failure.message)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack(spacing: LuttyTheme.rowSpacing) {
                if let remedy {
                    Button(remedy.title) {
                        showsMessage.value = false
                        remedy.action()
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .optionTooltip(remedy.title, detail: remedy.detail)
                }
                if notice.failure.details != nil {
                    Button("Show Details in Activity") {
                        showsMessage.value = false
                        line.onShowActivity()
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .optionTooltip("Show Details in Activity",
                                   detail: "Opens Activity, which keeps the technical reason for this failure.")
                }
            }
        }
        .padding(LuttyTheme.controlSpacing)
        .frame(width: 320, alignment: .leading)
    }
}

/// Full Screen Preview hides the status bar, so a failure that stops the picture shows over it instead.
struct FullScreenFailureNotice: View {
    @ObservedObject var notices: WorkspaceNotices
    let onDismiss: (FailureText) -> Void

    var body: some View {
        if let notice = notices.board.notices.first(where: \.blocksViewing) {
            let remedy = notices.remedy(for: notice.id)
            LuttyBanner(
                severity: .error,
                title: notice.failure.title,
                message: notice.failure.message,
                actionTitle: remedy?.title,
                action: remedy?.action,
                dismissal: .dismiss { onDismiss(notice.failure) },
                announces: false
            )
            .frame(maxWidth: 520)
            .padding(24)
        }
    }
}

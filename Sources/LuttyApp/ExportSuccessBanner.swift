import AppKit
import Foundation
import LuttyCamera
import LuttyCore
import SwiftUI

/// Shared output-file copy check and plain-language messages used by the export banner, Style & Send,
/// and Copy for WhatsApp.
enum ExportClipboard {
    struct Outcome: Equatable {
        let succeeded: Bool
        let message: String
    }

    /// Reads the files off the main thread, then copies them. Returns nil, and copies nothing, when something else was
    /// copied meanwhile: the newer copy is the one wanted.
    @MainActor
    static func copy(_ files: [URL], to pasteboard: NSPasteboard) async -> Outcome? {
        guard !files.isEmpty else {
            return Outcome(succeeded: false, message: "Nothing to copy.")
        }
        let startedChangeCount = pasteboard.changeCount
        let (missing, contents) = await Task.detached(priority: .userInitiated) {
            let missing = files.filter { url in
                var isDirectory: ObjCBool = false
                return !FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) || isDirectory.boolValue
            }
            return (missing, missing.isEmpty ? DeskClipboard.read(files) : nil)
        }.value
        guard pasteboard.changeCount == startedChangeCount else { return nil }
        guard missing.isEmpty else {
            let message = missing.count == 1
                ? "\(missing[0].lastPathComponent) was moved or deleted."
                : "Some exported files were moved or deleted."
            return Outcome(succeeded: false, message: message)
        }
        guard let contents, DeskClipboard.write(contents, to: pasteboard) else {
            return Outcome(succeeded: false, message: "Could not copy to the clipboard. Try again.")
        }
        let message = files.count == 1
            ? "Copied. Press ⌘V in the chat."
            : "Copied \(files.count) files. Press ⌘V in the chat."
        return Outcome(succeeded: true, message: message)
    }
}

/// Describes a settled export shown in the floating `ExportSuccessBanner` HUD.
struct ExportSuccessNotice: Identifiable {
    enum CheckState: Equatable, Sendable {
        case checked
        case notChecked
        case partlyChecked
    }

    let id = UUID()
    let title: String
    let detail: String
    let outputs: [URL]
    var outcome = ExportRunReport.Outcome.done
    /// Runs what didn't finish again. Nil when everything did.
    var retry: (() -> Void)?
    /// Actionable delivery findings to check, if any.
    var findingsCount: Int = 0
    /// Post-export warnings reported for the finished files (such as exceeding WhatsApp’s size limit).
    var warnings: [String] = []
    /// Delivery check coverage when there are no actionable findings.
    var checkState: CheckState = .checked
    /// Opens the delivery report in Activity when there are findings or the check could not finish.
    var seeReport: (() -> Void)? = nil

    static func checkState(for deliveries: [DeliveredFile], outputs: [URL]) -> CheckState {
        guard !outputs.isEmpty else { return .checked }
        if deliveries.isEmpty || deliveries.allSatisfy(\.isNotChecked) {
            return .notChecked
        }
        let writtenURLs = Set(outputs.map(\.standardizedFileURL))
        let checkedURLs = Set(deliveries.map(\.url))
        let allWrittenPassed = writtenURLs.isSubset(of: checkedURLs)
            && deliveries.allSatisfy { file in
                file.fileState == .unchanged
                    && !file.isNotChecked
                    && !file.isPartlyChecked
                    && file.record.report.outcome == .passed
            }
        return allWrittenPassed ? .checked : .partlyChecked
    }
}

/// Holds and auto-expires the latest `ExportSuccessNotice` after an export completes.
@MainActor
final class ExportSuccessCenter: ObservableObject {
    static let shared = ExportSuccessCenter()
    static let didRevealNotification = Notification.Name("LuttyExportDidReveal")

    struct CopyFeedback: Equatable {
        let noticeID: UUID
        let text: String
        let succeeded: Bool
    }

    @Published private(set) var current: ExportSuccessNotice?
    @Published private(set) var copyFeedback: CopyFeedback?
    /// Pasteboard used by `copyOutputs(_:to:)`. Tests may override with a named pasteboard.
    var pasteboard: NSPasteboard = .general
    /// How long the export-complete toast stays visible before fading out. Read at `show` time.
    var lifetime: Duration = .seconds(8)

    private var expiry: Task<Void, Never>?

    /// One press of Export, however many files it made.
    func show(
        _ result: ExportRunResult,
        titleOverride: String? = nil,
        detailOverride: String? = nil,
        retry: (() -> Void)? = nil,
        seeReport: (() -> Void)? = nil
    ) {
        let checkNote: String? = if result.report.done > 0 && result.findingsCount == 0 {
            switch result.checkState {
            case .checked: nil
            case .notChecked: "Not checked."
            case .partlyChecked: "Partly checked."
            }
        } else {
            nil
        }
        let detail = [detailOverride ?? result.report.detail, checkNote]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        present(ExportSuccessNotice(
            title: titleOverride ?? result.report.title,
            detail: detail,
            outputs: result.outputs,
            outcome: result.report.outcome,
            retry: retry,
            findingsCount: result.findingsCount,
            warnings: result.report.warnings,
            checkState: result.checkState,
            seeReport: seeReport
        ))
    }

    func show(
        outputs: [URL],
        summary: String? = nil,
        findingsCount: Int = 0,
        checkState: ExportSuccessNotice.CheckState = .checked,
        seeReport: (() -> Void)? = nil
    ) {
        let title = "Export Complete"
        let baseDetail: String
        if let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            baseDetail = summary
        } else {
            baseDetail = Self.formatDetail(for: outputs)
        }
        let detail: String
        if findingsCount > 0 {
            let checkText = "\(DeliveredFile.thingsToCheckPhrase(findingsCount))."
            detail = baseDetail.isEmpty ? checkText : "\(baseDetail) · \(checkText)"
        } else if checkState != .checked {
            let checkText = checkState == .notChecked ? "Not checked." : "Partly checked."
            detail = baseDetail.isEmpty ? checkText : "\(baseDetail) · \(checkText)"
        } else {
            detail = baseDetail
        }
        present(ExportSuccessNotice(
            title: title,
            detail: detail,
            outputs: outputs,
            findingsCount: findingsCount,
            checkState: checkState,
            seeReport: seeReport
        ))
    }

    func present(_ notice: ExportSuccessNotice) {
        copyFeedback = nil
        current = notice
        expire(notice.id)
        var announcement = [notice.title, notice.detail].filter { !$0.isEmpty }.joined(separator: ". ")
        if !notice.warnings.isEmpty {
            announcement = ([announcement] + notice.warnings).filter { !$0.isEmpty }.joined(separator: " ")
        }
        luttyAnnounce(announcement, urgent: notice.outcome == .failed || notice.outcome == .partly)
    }

    private func expire(_ id: UUID) {
        expiry?.cancel()
        let wait = max(.zero, lifetime)
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard let self, self.current?.id == id else { return }
            self.current = nil
            self.expiry = nil
        }
    }

    /// Keeps the notice up while the pointer is over it, so its buttons don't vanish on the way to them. It gets its
    /// full time again once the pointer leaves.
    func hold(_ holding: Bool) {
        guard let current else { return }
        if holding {
            expiry?.cancel()
            expiry = nil
        } else {
            expire(current.id)
        }
    }

    func dismiss() {
        expiry?.cancel()
        expiry = nil
        copyFeedback = nil
        current = nil
    }

    /// Copies `outputs` and says so on the notice showing now. Returns nil when something else was copied meanwhile.
    @discardableResult
    func copyOutputs(_ outputs: [URL], to board: NSPasteboard? = nil) async -> ExportClipboard.Outcome? {
        let noticeID = current?.id
        guard let outcome = await ExportClipboard.copy(outputs, to: board ?? pasteboard) else { return nil }
        setCopyFeedback(outcome.message, succeeded: outcome.succeeded, on: noticeID)
        return outcome
    }

    private func setCopyFeedback(_ text: String, succeeded: Bool, on noticeID: UUID?) {
        if let id = noticeID, current?.id == id {
            copyFeedback = CopyFeedback(noticeID: id, text: text, succeeded: succeeded)
            if expiry != nil { expire(id) }
        }
        luttyAnnounce(text)
    }

    func revealOutputs(_ outputs: [URL]) {
        let existing = outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !existing.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(existing)
            NotificationCenter.default.post(name: Self.didRevealNotification, object: nil)
            return
        }
        if let parent = outputs.first?.deletingLastPathComponent(),
           FileManager.default.fileExists(atPath: parent.path) {
            NSWorkspace.shared.activateFileViewerSelecting([parent])
            NotificationCenter.default.post(name: Self.didRevealNotification, object: nil)
        }
    }

    private static func formatDetail(for outputs: [URL]) -> String {
        guard let first = outputs.first else {
            return "Saved exported files"
        }
        let firstFolder = folderDisplayName(for: first.deletingLastPathComponent())
        if outputs.count == 1 {
            if let firstFolder {
                return "Saved \(first.lastPathComponent) to \(firstFolder)"
            }
            return "Saved \(first.lastPathComponent)"
        }
        let firstDir = first.deletingLastPathComponent().standardizedFileURL
        let sameFolder = outputs.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL == firstDir }
        if sameFolder, let firstFolder {
            return "Saved \(outputs.count) files to \(firstFolder)"
        }
        return "Saved \(outputs.count) files"
    }

    private static func folderDisplayName(for directory: URL) -> String? {
        let name = directory.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != "/" else { return nil }
        return name
    }
}

/// Floating elevated Export Complete HUD toast mounted over the workspace stage.
struct ExportSuccessBanner: View {
    @ObservedObject private var center: ExportSuccessCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(center: ExportSuccessCenter = .shared) {
        self.center = center
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if let notice = center.current {
                bannerCard(for: notice)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .move(edge: .bottom).combined(with: .opacity)
                    )
            }
        }
        .animation(
            reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86),
            value: center.current?.id
        )
    }

    private func bannerCard(for notice: ExportSuccessNotice) -> some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius)
        let hasFindings = notice.outcome == .done && (notice.findingsCount > 0 || !notice.warnings.isEmpty)
        let isUnverified = notice.outcome == .done && !hasFindings && notice.checkState != .checked
        let iconName: String = if hasFindings {
            "exclamationmark.triangle.fill"
        } else if isUnverified {
            "info.circle"
        } else {
            ExportRunStyle.icon(notice.outcome)
        }
        let accentTint: Color = if hasFindings {
            LuttyTheme.warning
        } else if isUnverified {
            LuttyTheme.secondary
        } else {
            ExportRunStyle.tint(notice.outcome)
        }
        return HStack(spacing: 10) {
            Image(systemName: iconName)
                .font(LuttyTheme.largeIconRegularFont)
                .foregroundStyle(accentTint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                let feedback = center.copyFeedback?.noticeID == notice.id ? center.copyFeedback : nil
                let detailText = feedback?.text ?? notice.detail
                Text(notice.title)
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                if !detailText.isEmpty {
                    Text(detailText)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(feedback?.succeeded == false ? LuttyTheme.warning : LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(notice.warnings, id: \.self) { warning in
                    Text(warning)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            if let seeReport = notice.seeReport {
                Button("See Report") {
                    center.dismiss()
                    seeReport()
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .optionTooltip("See Report", detail: "Shows what was checked.")
                .accessibilityIdentifier("lutty.exportSuccess.seeReport")
            }

            if let retry = notice.retry {
                Button("Retry") {
                    center.dismiss()
                    retry()
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityHint("Exports only the files that didn't finish.")
                .accessibilityIdentifier("lutty.exportSuccess.retry")
            }

            if !notice.outputs.isEmpty {
                let copied = center.copyFeedback?.noticeID == notice.id && center.copyFeedback?.succeeded == true
                Button {
                    Task { await center.copyOutputs(notice.outputs) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .accessibilityHidden(true)
                        Text(copied ? "Copied" : "Copy")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .lineLimit(1)
                    }
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .optionTooltip("Copy", detail: notice.outputs.count == 1
                    ? "Copies the exported file to paste into a chat or app."
                    : "Copies all \(notice.outputs.count) exported files to paste into a chat or app.")
                .accessibilityLabel(copied ? "Copied" : "Copy")
                .accessibilityHint("Copies the exported files to the clipboard.")
                .accessibilityIdentifier("lutty.exportSuccess.copy")
            }

            if notice.outputs.count == 1, let only = notice.outputs.first {
                Button("Open") { NSWorkspace.shared.open(only) }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .accessibilityHint("Opens the exported file in its usual app.")
                    .accessibilityIdentifier("lutty.exportSuccess.open")
            }

            let shareable = ShareButton.shareableOutputs(finished: true, outputs: notice.outputs)
            if !shareable.isEmpty {
                ShareButton(urls: shareable, showsTitle: false)
                    .accessibilityIdentifier("lutty.exportSuccess.share")
            }

            if !notice.outputs.isEmpty {
                Button {
                    center.revealOutputs(notice.outputs)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .accessibilityHidden(true)
                        Text("Show in Finder")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .lineLimit(1)
                    }
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel("Show in Finder")
                .accessibilityHint("Open Finder and select the exported files.")
                .accessibilityIdentifier("lutty.exportSuccess.showInFinder")
            }

            LuttyCloseButton(label: "Dismiss", detail: "Hides this notice. The files stay where they are.",
                             accessibilityIdentifier: "lutty.exportSuccess.dismiss") {
                center.dismiss()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 680, alignment: .leading)
        .background {
            shape
                .fill(LuttyTheme.popoverSurface)
                .overlay(
                    shape.strokeBorder(accentTint.opacity(0.45), lineWidth: 1)
                )
        }
        .shadow(color: Color.black.opacity(0.35), radius: 14, y: 6)
        .onHover { center.hold($0) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.exportSuccessBanner")
    }
}

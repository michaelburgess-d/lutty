import AppKit
import Foundation
import LuttyCore
import SwiftUI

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

    @Published private(set) var current: ExportSuccessNotice?
    /// How long the export-complete toast stays visible before fading out. Read at `show` time.
    var lifetime: Duration = .seconds(8)

    private var expiry: Task<Void, Never>?

    /// One press of Export, however many files it made.
    func show(_ result: ExportRunResult, retry: (() -> Void)? = nil, seeReport: (() -> Void)? = nil) {
        let checkNote: String? = if result.report.done > 0 && result.findingsCount == 0 {
            switch result.checkState {
            case .checked: nil
            case .notChecked: "Not checked."
            case .partlyChecked: "Partly checked."
            }
        } else {
            nil
        }
        let detail = [result.report.detail, checkNote]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        present(ExportSuccessNotice(
            title: result.report.title,
            detail: detail,
            outputs: result.outputs,
            outcome: result.report.outcome,
            retry: retry,
            findingsCount: result.findingsCount,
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

    private func present(_ notice: ExportSuccessNotice) {
        current = notice
        expire(notice.id)
        luttyAnnounce(notice.detail.isEmpty ? notice.title : "\(notice.title). \(notice.detail)",
                      urgent: notice.outcome == .failed || notice.outcome == .partly)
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
        current = nil
    }

    func revealOutputs(_ outputs: [URL]) {
        let existing = outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !existing.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(existing)
            return
        }
        if let parent = outputs.first?.deletingLastPathComponent(),
           FileManager.default.fileExists(atPath: parent.path) {
            NSWorkspace.shared.activateFileViewerSelecting([parent])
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
        let hasFindings = notice.outcome == .done && notice.findingsCount > 0
        let isUnverified = notice.outcome == .done && notice.findingsCount == 0 && notice.checkState != .checked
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
                Text(notice.title)
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                if !notice.detail.isEmpty {
                    Text(notice.detail)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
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
        .frame(maxWidth: 600, alignment: .leading)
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

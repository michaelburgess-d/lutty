import AppKit
import Foundation
import LuttyCore
import SwiftUI

/// Describes a finished export shown in the floating `ExportSuccessBanner` HUD.
struct ExportSuccessNotice: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let detail: String
    let outputs: [URL]
}

/// Holds and auto-expires the latest `ExportSuccessNotice` after an export completes.
@MainActor
final class ExportSuccessCenter: ObservableObject {
    static let shared = ExportSuccessCenter()

    @Published private(set) var current: ExportSuccessNotice?
    /// How long the export-complete toast stays visible before fading out. Read at `show` time.
    var lifetime: Duration = .seconds(8)

    private var expiry: Task<Void, Never>?

    func show(outputs: [URL], summary: String? = nil) {
        let title = "Export Complete"
        let detail: String
        if let summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            detail = summary
        } else {
            detail = Self.formatDetail(for: outputs)
        }
        let notice = ExportSuccessNotice(title: title, detail: detail, outputs: outputs)
        current = notice
        expiry?.cancel()
        let wait = max(.zero, lifetime)
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard let self, self.current?.id == notice.id else { return }
            self.current = nil
            self.expiry = nil
        }
        AccessibilityNotification.Announcement("\(notice.title). \(notice.detail)").post()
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
        return HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(LuttyTheme.largeIconRegularFont)
                .foregroundStyle(LuttyTheme.success)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(notice.title)
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                Text(notice.detail)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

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

            Button {
                center.dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
            .accessibilityHint("Hide this export completion notice.")
            .accessibilityIdentifier("lutty.exportSuccess.dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 540, alignment: .leading)
        .background {
            shape
                .fill(LuttyTheme.popoverSurface)
                .overlay(
                    shape.strokeBorder(LuttyTheme.success.opacity(0.45), lineWidth: 1)
                )
        }
        .shadow(color: Color.black.opacity(0.35), radius: 14, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.exportSuccessBanner")
    }
}

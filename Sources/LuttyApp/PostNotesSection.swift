import LuttyCore
import SwiftUI

/// Collapsible `Post Notes` inspector section inside `ExportPanel` (`export.notes`, plan 88).
/// Stores per-item Instagram caption and alt text separately from visual `Grade` edits.
@MainActor
struct PostNotesSection: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var feedback = FeedbackState()

    @MainActor
    private final class FeedbackState: ObservableObject {
        @Published var copiedCaption = false
        @Published var copiedAltText = false
        private var captionTask: Task<Void, Never>?
        private var altTask: Task<Void, Never>?

        func flashCaption() {
            captionTask?.cancel()
            copiedCaption = true
            captionTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { return }
                self?.copiedCaption = false
            }
        }

        func flashAltText() {
            altTask?.cancel()
            copiedAltText = true
            altTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { return }
                self?.copiedAltText = false
            }
        }
    }

    private func headerDetail(for notes: PostNotes) -> String? {
        let hasCaption = !notes.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasAltText = !notes.altText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        switch (hasCaption, hasAltText) {
        case (true, true): return "Caption · Alt text"
        case (true, false): return "Caption"
        case (false, true): return "Alt text"
        case (false, false): return nil
        }
    }

    var body: some View {
        let notes = workspace.currentPostNotes
        let metrics = notes.metrics
        let hasSelection = workspace.selection != nil
        let isSocialPreset = workspace.activeExportBaseTarget.isSocialPreset
        LuttyDisclosure("Post Notes", id: "export.notes", systemImage: "text.quote",
                        detail: headerDetail(for: notes)) {
            if !hasSelection {
                Text("Select a photo or video to draft a caption and alt text.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Notes are saved per file. With several files, each keeps its own notes and gets its own sidecar.")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Caption")
                                .font(LuttyTheme.bodyFont.weight(.medium))
                            Spacer(minLength: 4)
                            if isSocialPreset {
                                Text("\(metrics.characterCount.formatted()) / 2,200")
                                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                                    .foregroundStyle(metrics.exceedsCaptionLimit ? Color.red : LuttyTheme.secondary)
                            }
                        }
                        TextEditor(text: captionBinding)
                            .font(LuttyTheme.bodyFont)
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .frame(minHeight: 74, maxHeight: 140)
                            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
                            .accessibilityLabel(isSocialPreset ? "Instagram caption" : "Caption")
                        if isSocialPreset {
                            HStack(spacing: 8) {
                                Text("\(metrics.hashtagCount) \(metrics.hashtagCount == 1 ? "hashtag" : "hashtags")")
                                    .foregroundStyle(
                                        metrics.exceedsHashtagGuidance ? Color.red
                                            : (metrics.exceedsRecommendedHashtags ? Color.orange : LuttyTheme.secondary)
                                    )
                                if metrics.exceedsHashtagGuidance {
                                    Text("Over 30 limit")
                                        .foregroundStyle(.red)
                                } else if metrics.exceedsRecommendedHashtags {
                                    Text("3–5 recommended")
                                        .foregroundStyle(.orange)
                                }
                                if metrics.foldsBeforeEnd {
                                    Spacer(minLength: 4)
                                    Text("Folds ~125 chars")
                                        .foregroundStyle(LuttyTheme.secondary)
                                }
                            }
                            .font(LuttyTheme.secondaryFont)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Alt Text")
                                .font(LuttyTheme.bodyFont.weight(.medium))
                            Spacer(minLength: 4)
                            if isSocialPreset {
                                Text("\(metrics.altTextCount.formatted()) / 100")
                                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                                    .foregroundStyle(
                                        metrics.exceedsAltTextLimit ? Color.red
                                            : (metrics.exceedsRecommendedAltText ? Color.orange : LuttyTheme.secondary)
                                    )
                            }
                        }
                        TextEditor(text: altTextBinding)
                            .font(LuttyTheme.bodyFont)
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .frame(minHeight: 48, maxHeight: 96)
                            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
                            .accessibilityLabel(isSocialPreset ? "Instagram alt text" : "Alt text")
                        if isSocialPreset {
                            if metrics.exceedsAltTextLimit {
                                Text("Exceeds Instagram's 1,000-character alt-text limit.")
                                    .font(LuttyTheme.secondaryFont)
                                    .foregroundStyle(.red)
                            } else if metrics.exceedsRecommendedAltText {
                                Text("Keep alt text concise (~100 characters recommended; 1,000 max).")
                                    .font(LuttyTheme.secondaryFont)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }

                    HStack(spacing: 6) {
                        LuttyIconButton(
                            title: feedback.copiedCaption ? "Copied" : "Copy Caption",
                            systemImage: feedback.copiedCaption ? "checkmark" : "doc.on.doc",
                            detail: "Copy caption to the clipboard (Universal Clipboard syncs to iPhone).",
                            shortcut: .copyCaption,
                            showsTitle: true
                        ) {
                            if workspace.copyCaptionToPasteboard() {
                                feedback.flashCaption()
                            }
                        }
                        .disabled(notes.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        LuttyIconButton(
                            title: feedback.copiedAltText ? "Copied" : "Copy Alt Text",
                            systemImage: feedback.copiedAltText ? "checkmark" : "text.bubble",
                            detail: "Copy alt text to the clipboard.",
                            showsTitle: true
                        ) {
                            if workspace.copyAltTextToPasteboard() {
                                feedback.flashAltText()
                            }
                        }
                        .disabled(notes.altText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        LuttyIconButton(
                            title: "Clear Notes",
                            systemImage: "trash",
                            detail: "Clear caption and alt text for this item.",
                            role: .destructive
                        ) {
                            workspace.clearPostNotes()
                        }
                        .disabled(notes.caption.isEmpty && notes.altText.isEmpty)
                    }

                    Toggle("Write caption .txt sidecar", isOn: $workspace.exportWriteCaptionSidecar)
                        .optionTooltip("Write Caption Sidecar", detail: "Writes a UTF-8 <stem>.txt sidecar file beside exported media when caption or alt text is non-empty.")
                }
            }
        }
        .resetAction(title: "Clear Post Notes",
                     detail: "Clear caption and alt text for this item.",
                     disabled: !hasSelection || (notes.caption.isEmpty && notes.altText.isEmpty)) {
            workspace.clearPostNotes()
        }
    }

    private var captionBinding: Binding<String> {
        Binding {
            workspace.currentPostNotes.caption
        } set: { nextCaption in
            guard let url = workspace.selection else { return }
            var notes = workspace.postNotes(for: url)
            notes.caption = nextCaption
            workspace.setPostNotes(notes, for: url, coalescingKey: "post-notes:caption:\(url.standardizedFileURL.path)")
        }
    }

    private var altTextBinding: Binding<String> {
        Binding {
            workspace.currentPostNotes.altText
        } set: { nextAlt in
            guard let url = workspace.selection else { return }
            var notes = workspace.postNotes(for: url)
            notes.altText = nextAlt
            workspace.setPostNotes(notes, for: url, coalescingKey: "post-notes:alt:\(url.standardizedFileURL.path)")
        }
    }
}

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
        let isSocialPreset = workspace.exportIsForPosting
        let showsMultiScopeNote = workspace.exportScope != .current
        LuttyDisclosure("Post Notes", id: "export.notes", systemImage: "text.quote",
                        detail: headerDetail(for: notes)) {
            if !hasSelection {
                LuttyRowNote("Select a photo or video to draft a caption and alt text.")
            } else {
                let captionTooltip: String = {
                    var parts = ["Instagram limit: 2,200 characters · 3–5 hashtags recommended (30 max)."]
                    if metrics.foldsBeforeEnd { parts.append("Folds after ~125 characters in feeds.") }
                    return parts.joined(separator: " ")
                }()
                let altTextTooltip = "Keep alt text concise (~100 characters recommended; 1,000 max)."
                let altTextDetail: String? = notes.altText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? nil
                    : "\(metrics.altTextCount.formatted()) characters"

                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    if showsMultiScopeNote, let currentFile = workspace.selection {
                        LuttyRowNote("Notes are saved per file. Editing notes for \(currentFile.lastPathComponent).")
                            .accessibilityIdentifier("lutty.export.postNotes.perFileNote")
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Caption")
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                            Spacer(minLength: 4)
                            if isSocialPreset {
                                let overHardLimit = metrics.exceedsCaptionLimit || metrics.exceedsHashtagGuidance
                                Text(ExportSummary.captionCount(characters: metrics.characterCount, limit: InstagramCaptionMetrics.captionLimit,
                                                                hashtags: metrics.hashtagCount))
                                    .font(LuttyTheme.captionFont.monospacedDigit())
                                    .foregroundStyle(overHardLimit ? LuttyTheme.error : LuttyTheme.secondary)
                                    .optionTooltip("Caption Limits", detail: captionTooltip)
                            } else if metrics.characterCount > 0 {
                                Text("\(metrics.characterCount.formatted()) characters")
                                    .font(LuttyTheme.captionFont.monospacedDigit())
                                    .foregroundStyle(LuttyTheme.secondary)
                            }
                        }
                        TextEditor(text: captionBinding)
                            .font(LuttyTheme.bodyFont)
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .frame(minHeight: 74, maxHeight: 140)
                            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                            .accessibilityLabel(isSocialPreset ? "Instagram caption" : "Caption")
                            .optionTooltip("Caption", detail: "The words to post with this file. Exporting can copy them for you.")
                    }
                    .tutorialTarget(.copyCaption)

                    LuttyDisclosure(
                        "Alt Text",
                        id: "export.postNotes.altText",
                        detail: altTextDetail,
                        level: .group
                    ) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Spacer(minLength: 4)
                                if isSocialPreset {
                                    Text("\(metrics.altTextCount.formatted()) of 1,000 characters")
                                        .font(LuttyTheme.captionFont.monospacedDigit())
                                        .foregroundStyle(metrics.exceedsAltTextLimit ? LuttyTheme.error : LuttyTheme.secondary)
                                        .optionTooltip("Alt Text Limits", detail: altTextTooltip)
                                } else if metrics.altTextCount > 0 {
                                    Text("\(metrics.altTextCount.formatted()) characters")
                                        .font(LuttyTheme.captionFont.monospacedDigit())
                                        .foregroundStyle(LuttyTheme.secondary)
                                }
                            }
                            TextEditor(text: altTextBinding)
                                .font(LuttyTheme.bodyFont)
                                .scrollContentBackground(.hidden)
                                .padding(6)
                                .frame(minHeight: 48, maxHeight: 96)
                                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                                .accessibilityLabel(isSocialPreset ? "Instagram alt text" : "Alt text")
                                .optionTooltip("Alt Text", detail: "Describes the picture for people who can’t see it.")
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
                                // The caption is finished, so ⌘↩ exports again.
                                NSApp.keyWindow?.makeFirstResponder(nil)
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
                    }

                    Toggle("Save caption as a text file", isOn: $workspace.exportWriteCaptionSidecar)
                        .optionTooltip("Save Caption as a Text File",
                                       detail: "Puts the caption and alt text beside the exported file, with the same name and .txt at the end.")

                    LuttyDivider()

                    ExportPhoneAndPhotosHandoffStrip()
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

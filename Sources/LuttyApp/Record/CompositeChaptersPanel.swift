import LuttyComposite
import LuttyCore
import LuttyFoundation
import SwiftUI

/// Inspector section content (`record.composite.chapters`) for adding, naming, jumping to, and deleting
/// chapter marks in exported time order.
struct CompositeChaptersPanelContent: View {
    @ObservedObject var composite: CompositeWorkspace

    @StateObject private var ui = Review()
    @MainActor private final class Review: ObservableObject {
        @Published var suggestions: [CompositeChapterSuggestion] = []
        @Published var notice: String?
        @Published var task: Task<Void, Never>?
    }

    var body: some View {
        let planned = composite.plannedChapters
        let plannedByMarkID: [String: CompositePlannedChapter] = Dictionary(
            uniqueKeysWithValues: planned.compactMap { chapter in
                chapter.markID.map { ($0, chapter) }
            }
        )
        let plannedBySecond: [Int: CompositePlannedChapter] = Dictionary(
            uniqueKeysWithValues: planned.compactMap { chapter in
                chapter.isSyntheticOpening ? nil : (ExportChapter.wholeSeconds(chapter.seconds), chapter)
            }
        )
        let sortedMarks = composite.project.marks.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.timeSeconds != rhs.element.timeSeconds {
                    return lhs.element.timeSeconds < rhs.element.timeSeconds
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
        let addDisabledReason = composite.duration <= 0 ? "Add a recording first." : nil

        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyIconButton(
                title: "Add Chapter",
                systemImage: "plus",
                detail: "Adds a chapter mark at the playhead without changing your scenes or layout.",
                showsTitle: true
            ) {
                composite.addChapterAtPlayhead()
            }
            .luttyDisabled(reason: addDisabledReason, title: "Add Chapter")
            .accessibilityIdentifier("lutty.composite.chapters.add")

            Button(ui.task == nil ? "Suggest from Transcript" : "Cancel Suggestions") {
                if let task = ui.task {
                    task.cancel()
                    return
                }
                guard let plan = composite.plan else { return }
                let directory = composite.baseDirectory
                ui.notice = nil
                ui.suggestions = []
                ui.task = Task {
                    defer { ui.task = nil }
                    do {
                        let result = try await plan.suggestedChapters(
                            baseDirectory: directory, allowAuthorizationPrompt: true)
                        guard !Task.isCancelled, plan == composite.plan else { return }
                        ui.suggestions = result
                        ui.notice = result.isEmpty ? "No new chapter names found." : "Review these excerpts before adding them."
                    } catch {
                        if !Task.isCancelled { ui.notice = FailureText.plainReason(for: error) }
                    }
                }
            }
            .disabled(ui.task == nil && composite.plan == nil)
            .help("Uses the primary voice transcript or transcribes it on this Mac.")
            .onDisappear { ui.task?.cancel() }
            .onChange(of: composite.plan?.clock) { _, _ in
                ui.suggestions = []
                ui.notice = nil
            }
            if let notice = ui.notice { LuttyRowNote(notice) }
            ForEach(ui.suggestions) { suggestion in
                HStack {
                    Button(ExportChapter.formatTimestamp(suggestion.seconds)) {
                        composite.seekToChapter(seconds: suggestion.seconds)
                    }
                    Text(suggestion.title).lineLimit(2)
                    Spacer()
                    Button(suggestion.markID == nil ? "Add" : "Name") {
                        if let id = suggestion.markID {
                            composite.renameChapter(id: id, to: suggestion.title)
                        } else {
                            composite.addChapter(at: suggestion.seconds, name: suggestion.title)
                        }
                        ui.suggestions.removeAll { $0.id == suggestion.id }
                    }
                    .disabled(sortedMarks.contains { mark in
                        if let id = suggestion.markID { return mark.id == id && ExportChapter.cleanedTitle(mark.label) != nil }
                        return ExportChapter.wholeSeconds(mark.timeSeconds) == ExportChapter.wholeSeconds(suggestion.seconds)
                    })
                }
            }

            if sortedMarks.isEmpty {
                LuttyRowNote("Marks pressed while recording appear here. Add a chapter at the playhead to name sections of the exported video.")
            } else {
                if planned.first?.isSyntheticOpening == true {
                    LuttyRowNote("Export starts with 0:00 Opening because the first chapter is later.")
                }

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(sortedMarks) { mark in
                        let resolved = plannedByMarkID[mark.id]
                        let placeholder = resolved?.title ?? "Chapter"
                        let note: String? = {
                            guard resolved == nil else { return nil }
                            if composite.duration > 0 && mark.timeSeconds >= composite.duration - 1e-9 {
                                return "Outside the exported video"
                            }
                            if let winner = plannedBySecond[ExportChapter.wholeSeconds(mark.timeSeconds)] {
                                return "Same second as \(winner.title)"
                            }
                            return nil
                        }()
                        CompositeChapterRow(
                            composite: composite,
                            mark: mark,
                            placeholderTitle: placeholder,
                            statusNote: note
                        )
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Chapters ordered by time")
                .accessibilityIdentifier("lutty.composite.chapters.list")
            }
        }
    }
}

/// One row in the Composite inspector's Chapters section: clickable timestamp, editable name, and delete button.
private struct CompositeChapterRow: View {
    @ObservedObject var composite: CompositeWorkspace
    let mark: CompositeMark
    let placeholderTitle: String
    let statusNote: String?

    @FocusState private var isNameFocused: Bool

    var body: some View {
        let timestamp = ExportChapter.formatTimestamp(mark.timeSeconds)
        let displayTitle = ExportChapter.cleanedTitle(mark.label) ?? placeholderTitle

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Button {
                    composite.seekToChapter(seconds: mark.timeSeconds)
                } label: {
                    Text(timestamp)
                        .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                        .foregroundStyle(LuttyTheme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background {
                            LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.badgeCornerRadius)
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Go to \(displayTitle) at \(timestamp)")
                .optionTooltip("Chapter Time", detail: "Moves the playhead to \(timestamp).")
                .accessibilityIdentifier("lutty.composite.chapters.seek.\(mark.id)")

                TextField(
                    "Chapter name",
                    text: Binding(
                        get: { mark.label ?? "" },
                        set: { composite.renameChapter(id: mark.id, to: $0) }
                    ),
                    prompt: Text(placeholderTitle)
                )
                .labelsHidden()
                .focused($isNameFocused)
                .onChange(of: isNameFocused) { _, focused in
                    if focused {
                        composite.beginEditingChapterName(id: mark.id)
                    } else {
                        composite.endEditingChapterName(id: mark.id)
                    }
                }
                .onSubmit { isNameFocused = false }
                .onDisappear { composite.endEditingChapterName(id: mark.id) }
                .accessibilityLabel("Chapter name at \(timestamp)")
                .accessibilityIdentifier("lutty.composite.chapters.name.\(mark.id)")
                .optionTooltip(
                    "Chapter Name",
                    detail: "Shown in the exported video’s chapters and description. Leave empty to use \(placeholderTitle)."
                )

                LuttyIconButton(
                    title: "Delete Chapter",
                    systemImage: "trash",
                    detail: "Remove this chapter mark.",
                    role: .destructive
                ) {
                    composite.deleteChapter(id: mark.id)
                }
                .accessibilityIdentifier("lutty.composite.chapters.delete.\(mark.id)")
            }

            if let statusNote {
                Text(statusNote)
                    .font(LuttyTheme.microFont)
                    .foregroundStyle(LuttyTheme.muted)
                    .padding(.leading, 2)
            }
        }
    }
}

import AppKit
import LuttyCore
import LuttyDesignSystem
import SwiftUI
import UniformTypeIdentifiers

/// Primary canvas for `Media › Clip Sequence`: top strip, empty state, and reorderable clip review list.
@MainActor
struct ClipSequencePageView: View {
    @ObservedObject var clips: ClipSequenceController
    @StateObject private var draggedID = ValueBox<UUID?>(nil)
    @StateObject private var dropTargetIndex = ValueBox<Int?>(nil)

    var body: some View {
        VStack(spacing: 0) {
            topStrip
            LuttyDivider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity).background(LuttyTheme.canvas)
        }
        .onAppear { clips.pageAppeared() }.onDisappear { clips.pageDisappeared() }
        .sheet(item: $clips.sheet) { ClipSequenceSheetView(clips: clips, sheet: $0) }
        .accessibilityElement(children: .contain).accessibilityLabel("Clip Sequence").accessibilityIdentifier("lutty.clips.page")
    }

    private var topStrip: some View {
        let selected = clips.selectedClip, canMerge = selected.map { clips.canMergeWithNext($0.id) } ?? false
        return PreviewTopStripBar {
            HStack(spacing: PreviewTopStripMetrics.itemSpacing) {
                PreviewTopStripButton("Back to Media", systemImage: "arrow.left", accessibilityLabel: "Back to Media") { clips.close() }
                    .optionTooltip("Back to Media", detail: "Return to the Media browser (Esc).")
                    .accessibilityIdentifier("lutty.clips.topStrip.back")
                PreviewTopStripDivider()
                PreviewTopStripButton("Add Clip…", systemImage: "plus", accessibilityLabel: "Add Clip") { clips.promptAddClip() }
                    .disabled(clips.filmURL == nil).optionTooltip("Add Clip", detail: "Add a clip range by hand.")
                    .accessibilityIdentifier("lutty.clips.topStrip.add")
                if let selected {
                    PreviewTopStripDivider()
                    PreviewTopStripButton("Split…", systemImage: "scissors", accessibilityLabel: "Split Selected Clip") {
                        clips.promptSplitClip(selected.id)
                    }
                    .optionTooltip("Split Clip", detail: "Split the selected clip into two at a chosen time.")
                    .accessibilityIdentifier("lutty.clips.topStrip.split")
                    PreviewTopStripButton("Merge with Next", systemImage: "arrow.triangle.merge",
                                          accessibilityLabel: "Merge with Next Clip") { clips.mergeWithNext(selected.id) }
                        .disabled(!canMerge)
                        .optionTooltip("Merge with Next", detail: canMerge
                            ? "Join the selected clip with the next clip when they are consecutive in the film."
                            : "There is no next clip to merge with.")
                        .accessibilityIdentifier("lutty.clips.topStrip.merge")
                    PreviewTopStripButton("Remove", systemImage: "trash", isDestructive: true,
                                          accessibilityLabel: "Remove Selected Clip") { clips.remove(selected.id) }
                        .optionTooltip("Remove Clip", detail: "Remove the selected clip from the sequence. The video itself is unchanged.")
                        .accessibilityIdentifier("lutty.clips.topStrip.remove")
                }
            }
        } trailing: {
            if !clips.activeClips.isEmpty {
                let included = clips.includedClips.count, total = clips.activeClips.count
                Text("\(included) of \(total) included · \(FrameSearch.timecode(clips.totalIncludedDuration))")
                    .font(LuttyTheme.captionFont.monospacedDigit()).foregroundStyle(LuttyTheme.secondary).lineLimit(1)
                    .accessibilityLabel("\(included) of \(total) clips included")
            }
        }
    }

    @ViewBuilder private var content: some View {
        let items = clips.activeClips
        if items.isEmpty {
            LuttyEmptyState(
                "Choose Moments, Silence or By Hand in Setup, then click Find Clips or add a clip yourself. Your video’s own edits are never changed here.",
                title: "No Clips Yet", systemImage: "film.stack"
            ) {
                HStack(spacing: LuttyTheme.rowSpacing) {
                    LuttyIconButton(title: "Find Clips", systemImage: "wand.and.stars",
                                    detail: "Find clips in this video using the Setup rules.",
                                    prominent: false, showsTitle: true) { clips.findClips() }
                        .disabled(clips.finding || clips.filmURL == nil).accessibilityIdentifier("lutty.clips.empty.find")
                    LuttyIconButton(title: "Add Clip…", systemImage: "plus",
                                    detail: "Add a clip by entering its start and end time.",
                                    prominent: false, showsTitle: true) { clips.promptAddClip() }
                        .disabled(clips.filmURL == nil).accessibilityIdentifier("lutty.clips.empty.add")
                }
            }
            .frame(maxWidth: 440).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let _ = clips.posterRevision
            let sequence = clips.activeSequence, plannedMap = clips.plannedByClipID
            let includedNumbers = items.filter(\.isIncluded).enumerated().reduce(into: [UUID: Int]()) { $0[$1.element.id] = $1.offset + 1 }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: LuttyTheme.rowSpacing) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, clip in
                            ClipSequenceRowView(
                                clips: clips, clip: clip, displayTitle: sequence.displayTitle(clip, number: index + 1),
                                index: index, totalCount: items.count, exportNumber: includedNumbers[clip.id],
                                isSelected: clips.selectedClipID == clip.id, isDropTarget: dropTargetIndex.value == index,
                                poster: clips.poster(for: clip), plannedItems: plannedMap[clip.id] ?? [],
                                lacksCard: sequence.titleCard && clip.isIncluded && !clip.hasTitle
                            )
                            .id(clip.id)
                            .onAppear { clips.rowAppeared(clip.id) }.onDisappear { clips.rowDisappeared(clip.id) }
                            .onDrag { draggedID.value = clip.id; clips.select(clip.id); return NSItemProvider(object: clip.id.uuidString as NSString) }
                            .onDrop(of: [UTType.plainText],
                                    delegate: ClipRowDropDelegate(targetIndex: index, draggedID: draggedID,
                                                                  dropTargetIndex: dropTargetIndex, clips: clips))
                        }
                        Color.clear
                            .frame(height: 18)
                            .overlay(alignment: .top) {
                                if dropTargetIndex.value == items.count {
                                    RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius)
                                        .fill(LuttyTheme.accent).frame(height: 2).padding(.horizontal, 6)
                                }
                            }
                            .contentShape(Rectangle())
                            .onDrop(of: [UTType.plainText],
                                    delegate: ClipRowDropDelegate(targetIndex: items.count, draggedID: draggedID,
                                                                  dropTargetIndex: dropTargetIndex, clips: clips))
                            .accessibilityHidden(true)
                    }
                    .padding(14)
                }
                .onChange(of: clips.selectedClipID) { _, id in if let id { scroll.scrollTo(id) } }
            }
            .accessibilityElement(children: .contain).accessibilityLabel("Clip list").accessibilityIdentifier("lutty.clips.list")
        }
    }
}

@MainActor
private struct ClipSequenceRowView: View {
    let clips: ClipSequenceController, clip: SequenceClip, displayTitle: String
    let index: Int, totalCount: Int, exportNumber: Int?, isSelected: Bool, isDropTarget: Bool
    let poster: CGImage?, plannedItems: [PlannedClip], lacksCard: Bool
    @StateObject private var hover = LuttyHoverBox()
    @StateObject private var titleDraft = ValueBox<String>("")
    @FocusState private var titleFocused: Bool
    private var rowPosition: Int { index + 1 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius)
        let length = max(0, clip.end - clip.start), playReason = clips.playInViewerUnavailableReason(for: clip)
        let readyItems = plannedItems.filter { $0.problem == nil }
        let problemItems = plannedItems.filter { $0.problem != nil }
        HStack(spacing: 10) {
            Button { clips.toggleIncluded(clip.id) } label: {
                Image(systemName: clip.isIncluded ? "checkmark.square.fill" : "square").font(LuttyTheme.iconMediumFont)
                    .foregroundStyle(clip.isIncluded ? LuttyTheme.accent : LuttyTheme.muted)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .optionTooltip(clip.isIncluded ? "Leave Out Clip" : "Include Clip",
                           detail: clip.isIncluded ? "Excludes this clip from the export." : "Includes this clip in the export.")
            .accessibilityLabel(clip.isIncluded ? "Included, \(displayTitle)" : "Left out, \(displayTitle)")
            .accessibilityAddTraits(clip.isIncluded ? .isSelected : [])
            .accessibilityIdentifier("lutty.clips.row.\(rowPosition).include")

            Text(exportNumber.map { String(format: "%02d", $0) } ?? "—")
                .font(LuttyTheme.secondaryFont.weight(.semibold).monospacedDigit())
                .foregroundStyle(clip.isIncluded ? LuttyTheme.primary : LuttyTheme.muted)
                .frame(width: 26, alignment: .trailing).accessibilityHidden(true)

            posterThumbnail

            VStack(alignment: .leading, spacing: 4) {
                TextField(displayTitle, text: $titleDraft.value)
                    .textFieldStyle(.plain).font(LuttyTheme.bodyFont.weight(.medium))
                    .foregroundStyle(clip.isIncluded ? LuttyTheme.primary : LuttyTheme.muted).focused($titleFocused)
                    .onAppear { titleDraft.value = clip.title }
                    .onChange(of: clip.title) { _, next in if titleDraft.value != next { titleDraft.value = next } }
                    .onChange(of: titleDraft.value) { _, next in if titleFocused { clips.typeTitle(next, for: clip.id) } }
                    .onChange(of: titleFocused) { _, focused in if focused { clips.select(clip.id) } else { clips.commitPendingGesture() } }
                    .onSubmit { clips.commitPendingGesture() }
                    .accessibilityLabel("Title for clip \(rowPosition)").accessibilityIdentifier("lutty.clips.row.\(rowPosition).title")

                HStack(spacing: 8) {
                    Text("\(FrameSearch.timecode(clip.start)) – \(FrameSearch.timecode(clip.end)) · \(ClipSequenceController.formatLength(length))")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(clip.isIncluded ? LuttyTheme.secondary : LuttyTheme.muted).lineLimit(1)
                    if lacksCard {
                        Text("No title card").font(LuttyTheme.captionFont.weight(.medium)).foregroundStyle(LuttyTheme.secondary)
                            .fixedSize()
                            .optionTooltip("No Title Card", detail: "This clip has no title. Type one, or use Suggest Titles in Setup.")
                    }
                    plannedStatusSummary(ready: readyItems, problems: problemItems)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 2) {
                rowButton("play.fill", "Play \(displayTitle) from start in viewer",
                          playReason ?? "Play this video from \(FrameSearch.timecode(clip.start)) in the normal viewer.",
                          disabled: playReason) { clips.playInViewer(clip) }
                rowButton("chevron.up", "Move \(displayTitle) up", "Move this clip earlier in the sequence (⌥↑).",
                          disabled: index <= 0 ? "Already first." : nil) { clips.moveClip(clip.id, toIndex: index - 1) }
                rowButton("chevron.down", "Move \(displayTitle) down", "Move this clip later in the sequence (⌥↓).",
                          disabled: index >= totalCount - 1 ? "Already last." : nil) { clips.moveClip(clip.id, toIndex: index + 1) }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background { shape.fill(isSelected ? LuttyTheme.elevated : (hover.isHovered ? LuttyTheme.surface : LuttyTheme.panel)) }
        .overlay { if isSelected { shape.strokeBorder(LuttyTheme.accent, lineWidth: 1.5) } }
        .overlay(alignment: .top) {
            if isDropTarget {
                RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius)
                    .fill(LuttyTheme.accent).frame(height: 2).padding(.horizontal, 6).offset(y: -4)
            }
        }
        .contentShape(Rectangle()).onHover { hover.isHovered = $0 }.onTapGesture { clips.select(clip.id) }
        .luttyContextMenu { contextMenu(playReason: playReason) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(["Clip \(rowPosition) of \(totalCount)", displayTitle, clip.isIncluded ? "Included" : "Left out",
                             "\(FrameSearch.timecode(clip.start)) to \(FrameSearch.timecode(clip.end)), \(ClipSequenceController.formatLength(length))",
                             lacksCard ? "No title card" : nil, problemItems.first?.problem].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAction(named: "Move Up") { clips.moveClip(clip.id, toIndex: index - 1) }
        .accessibilityAction(named: "Move Down") { clips.moveClip(clip.id, toIndex: index + 1) }
        .accessibilityAction(named: "Split Clip") { clips.promptSplitClip(clip.id) }
        .accessibilityAction(named: "Merge with Next") { clips.mergeWithNext(clip.id) }
        .accessibilityAction(named: "Remove Clip") { clips.remove(clip.id) }
        .accessibilityIdentifier("lutty.clips.row.\(rowPosition)")
    }

    @ViewBuilder
    private func plannedStatusSummary(ready: [PlannedClip], problems: [PlannedClip]) -> some View {
        if !problems.isEmpty && ready.isEmpty, let firstProblem = problems.first?.problem {
            Label(firstProblem, systemImage: "exclamationmark.triangle.fill")
                .font(LuttyTheme.captionFont.weight(.medium)).foregroundStyle(LuttyTheme.warning).lineLimit(1)
        } else if !problems.isEmpty {
            let detail = problems.compactMap { item in
                item.problem.map { "\(item.shape.title): \($0)" }
            }.joined(separator: " ")
            Label("\(ready.count) ready, \(problems.count) can’t export", systemImage: "exclamationmark.triangle.fill")
                .font(LuttyTheme.captionFont.weight(.medium)).foregroundStyle(LuttyTheme.warning).lineLimit(1)
                .optionTooltip("Some Shapes Unavailable", detail: detail)
        } else if ready.count == 1, let only = ready.first {
            let suffix = only.captionsFile != nil ? " + .srt" : ""
            Text(only.file.lastPathComponent + suffix)
                .font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.muted).lineLimit(1).truncationMode(.middle)
                .optionTooltip("Planned Output", detail: plannedFileTooltip(for: ready))
        } else if ready.count > 1 {
            let hasCaptions = ready.contains { $0.captionsFile != nil }
            let shapesText = ready.map(\.shape.title).joined(separator: ", ")
            let label = "\(ready.count) files (\(shapesText))\(hasCaptions ? " + .srt" : "")"
            Text(label)
                .font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.muted).lineLimit(1).truncationMode(.tail)
                .optionTooltip("Planned Outputs", detail: plannedFileTooltip(for: ready))
        }
    }

    private func plannedFileTooltip(for items: [PlannedClip]) -> String {
        var lines: [String] = []
        for item in items {
            lines.append(item.file.lastPathComponent)
            if let titleCardNote = item.titleCardNote {
                lines.append(titleCardNote)
            }
            if let note = item.note {
                lines.append(note)
            }
            if let srt = item.captionsFile {
                lines.append(srt.lastPathComponent)
            } else if let captionsNote = item.captionsNote {
                lines.append(captionsNote)
            }
        }
        return lines.joined(separator: "\n")
    }

    private var posterThumbnail: some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
        return ZStack {
            shape.fill(LuttyTheme.canvas)
            if let poster {
                Image(decorative: poster, scale: 2).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                    .frame(width: 88, height: 50).clipped().clipShape(shape).opacity(clip.isIncluded ? 1 : 0.45)
            } else {
                Image(systemName: "film").font(LuttyTheme.iconMediumFont).foregroundStyle(LuttyTheme.muted).accessibilityHidden(true)
            }
        }
        .frame(width: 88, height: 50).accessibilityHidden(true)
    }

    private func rowButton(_ symbol: String, _ label: String, _ detail: String, disabled: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(LuttyTheme.iconSmallFont)
                .foregroundStyle(disabled == nil ? LuttyTheme.secondary : LuttyTheme.muted)
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(disabled != nil).luttyDisabled(reason: disabled)
        .optionTooltip(label, detail: detail).accessibilityLabel(label)
    }

    private func contextMenu(playReason: String?) -> NSMenu {
        let menu = LuttyNativeMenu.menu(title: displayTitle)
        LuttyNativeMenu.addItem(to: menu, title: "Play from Start in Viewer", symbol: "play.fill",
                                enabled: playReason == nil, toolTip: playReason) { clips.playInViewer(clip) }
        LuttyNativeMenu.addItem(to: menu, title: clip.isIncluded ? "Leave Out of Export" : "Include in Export",
                                symbol: clip.isIncluded ? "minus.circle" : "checkmark.circle") { clips.toggleIncluded(clip.id) }
        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(to: menu, title: "Move Up", symbol: "chevron.up", enabled: index > 0) { clips.moveClip(clip.id, toIndex: index - 1) }
        LuttyNativeMenu.addItem(to: menu, title: "Move Down", symbol: "chevron.down", enabled: index < totalCount - 1) { clips.moveClip(clip.id, toIndex: index + 1) }
        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(to: menu, title: "Split Clip…", symbol: "scissors") { clips.promptSplitClip(clip.id) }
        LuttyNativeMenu.addItem(to: menu, title: "Merge with Next", symbol: "arrow.triangle.merge",
                                enabled: index < totalCount - 1) { clips.mergeWithNext(clip.id) }
        LuttyNativeMenu.addSeparator(to: menu)
        LuttyNativeMenu.addItem(to: menu, title: "Remove Clip", symbol: "trash") { clips.remove(clip.id) }
        return menu
    }
}

@MainActor
private struct ClipRowDropDelegate: DropDelegate {
    let targetIndex: Int, draggedID: ValueBox<UUID?>, dropTargetIndex: ValueBox<Int?>, clips: ClipSequenceController
    func dropEntered(info: DropInfo) { if draggedID.value != nil { dropTargetIndex.value = targetIndex } }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard draggedID.value != nil else { return DropProposal(operation: .forbidden) }
        dropTargetIndex.value = targetIndex; return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) { if dropTargetIndex.value == targetIndex { dropTargetIndex.value = nil } }
    func performDrop(info: DropInfo) -> Bool {
        defer { draggedID.value = nil; dropTargetIndex.value = nil }
        guard let dragged = draggedID.value, let provider = info.itemProviders(for: [UTType.plainText]).first else { return false }
        let insertionIndex = targetIndex
        _ = provider.loadObject(ofClass: String.self) { [clips] text, _ in
            guard text == dragged.uuidString else { return }
            Task { @MainActor in
                let current = clips.activeClips.firstIndex(where: { $0.id == dragged })
                let destination = current.map { $0 < insertionIndex ? insertionIndex - 1 : insertionIndex } ?? insertionIndex
                clips.moveClip(dragged, toIndex: destination)
            }
        }
        return true
    }
}

@MainActor
private struct ClipSequenceSheetView: View {
    @ObservedObject var clips: ClipSequenceController
    let sheet: ClipSequenceController.Sheet
    @StateObject private var startText: ValueBox<String>
    @StateObject private var endText: ValueBox<String>
    @StateObject private var titleText = ValueBox<String>("")
    @StateObject private var errorText = ValueBox<String?>(nil)
    @FocusState private var primaryFieldFocused: Bool

    init(clips: ClipSequenceController, sheet: ClipSequenceController.Sheet) {
        self.clips = clips; self.sheet = sheet
        switch sheet {
        case .add(let start, let end):
            _startText = StateObject(wrappedValue: ValueBox(FrameSearch.timecode(start)))
            _endText = StateObject(wrappedValue: ValueBox(FrameSearch.timecode(end)))
        case .split(_, _, _, _, let defaultTime):
            _startText = StateObject(wrappedValue: ValueBox(FrameSearch.timecode(defaultTime)))
            _endText = StateObject(wrappedValue: ValueBox(""))
        }
    }

    private var isAdd: Bool { if case .add = sheet { true } else { false } }

    var body: some View {
        let heading = isAdd ? "Add Clip" : "Split Clip", confirm = isAdd ? "Add Clip" : "Split"
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            Text(heading).font(LuttyTheme.sectionFont).foregroundStyle(LuttyTheme.primary).accessibilityAddTraits(.isHeader)
            switch sheet {
            case .add:
                labeledField("Start", text: $startText.value, placeholder: "00:00:00.000", focused: true)
                labeledField("End", text: $endText.value, placeholder: "00:00:10.000", focused: false)
                labeledField("Title (optional)", text: $titleText.value, placeholder: "Clip N", focused: false)
            case .split(_, let clipTitle, let start, let end, _):
                Text("Split “\(clipTitle)” between \(FrameSearch.timecode(start)) and \(FrameSearch.timecode(end)).")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary).fixedSize(horizontal: false, vertical: true)
                labeledField("Split time", text: $startText.value, placeholder: "HH:MM:SS.mmm", focused: true)
            }
            if let error = errorText.value {
                Text(error).font(LuttyTheme.captionFont).foregroundStyle(LuttyTheme.error).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: LuttyTheme.rowSpacing) {
                Spacer(minLength: 0)
                Button("Cancel") { clips.sheet = nil }
                    .keyboardShortcut(.cancelAction).buttonStyle(LuttyButtonStyle(prominent: false))
                    .optionTooltip("Cancel", detail: "Close without changing the clip sequence.")
                Button(confirm) { submit() }
                    .keyboardShortcut(.defaultAction).buttonStyle(LuttyButtonStyle(prominent: true))
                    .optionTooltip(confirm, detail: heading).accessibilityIdentifier("lutty.clips.sheet.confirm")
            }
        }
        .padding(LuttyTheme.paneInset).frame(width: 340).background(LuttyTheme.panel)
        .onAppear { primaryFieldFocused = true }
        .accessibilityElement(children: .contain).accessibilityIdentifier("lutty.clips.sheet")
    }

    private func labeledField(_ label: String, text: Binding<String>, placeholder: String, focused: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(LuttyTheme.captionFont.weight(.medium)).foregroundStyle(LuttyTheme.secondary)
            Group { if focused { TextField(placeholder, text: text).focused($primaryFieldFocused) } else { TextField(placeholder, text: text) } }
                .textFieldStyle(.plain).font(LuttyTheme.bodyFont.monospacedDigit()).padding(.horizontal, 10)
                .frame(height: LuttyTheme.formControlHeight)
                .background { RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius).fill(LuttyTheme.canvas) }
                .onSubmit { submit() }.accessibilityLabel(label)
        }
    }

    private func submit() {
        do {
            switch sheet {
            case .add:
                errorText.value = clips.addClip(start: try FrameSearch.seconds(startText.value),
                                                end: try FrameSearch.seconds(endText.value), title: titleText.value)
            case .split(let id, _, _, _, _):
                errorText.value = clips.splitClip(id, at: try FrameSearch.seconds(startText.value))
            }
        } catch { errorText.value = FailureText.plainReason(for: error) }
    }
}

/// Shown in Media's top strip after playing a clip from Clip Sequence in the normal viewer.
@MainActor
struct ClipSequenceReturnButton: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var clips: ClipSequenceController

    var body: some View {
        if workspace.supportsClips, !workspace.clipsActive, let film = clips.returnFilmURL {
            HStack(spacing: 0) {
                PreviewTopStripButton("Back to Clip Sequence", systemImage: "arrow.left", isSelected: true,
                                      action: clips.returnFromMedia)
                    .fixedSize()
                    .optionTooltip("Back to Clip Sequence", detail: "Return to the clip sequence for \(film.lastPathComponent).")
                    .accessibilityIdentifier("lutty.clips.return")
                LuttyCloseButton(label: "Stay Here", detail: "Hides this button. Open Make Clip Sequence… to return later.",
                                 accessibilityIdentifier: "lutty.clips.return.dismiss") { clips.returnFilmURL = nil }
            }
        }
    }
}

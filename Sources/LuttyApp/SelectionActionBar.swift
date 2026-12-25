import LuttyCore
import LuttyDesignSystem
import SwiftUI

/// What the tray shows in place of "20 selected" once two or more files are selected: the count, and the commands that
/// act on exactly those files. It is the same on every tab that chooses files.
struct SelectionActionBar: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var clipboard = EditClipboard.shared
    /// Scrolls the file on screen into view; nil when it isn't among the files shown.
    var reveal: (() -> Void)?

    var body: some View {
        let files = workspace.batchSelection
        let count = files.count
        let marksLoaded = workspace.libraryMarksLoaded
        HStack(spacing: 10) {
            Button { reveal?() } label: {
                Text(workspace.selectionSummary)
                    .font(LuttyTheme.captionFont.weight(.semibold).monospacedDigit())
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .selectionBarTarget()
            }
            .buttonStyle(.plain)
            .disabled(reveal == nil)
            .optionTooltip("\(count) Files Selected",
                           detail: "The commands here change these files. Click to scroll the file on screen into view.")
            .layoutPriority(1)

            applyEdits(files)

            command("Five Stars", detail: "Give these \(count) files five stars. ⌘Z undoes it.", key: .markPick, enabled: marksLoaded) {
                workspace.markSelection(.pick)
            }
            command("Reject", detail: "Reject these \(count) files. ⌘Z undoes it.", key: .markReject, enabled: marksLoaded) {
                workspace.markSelection(.reject)
            }
            if workspace.supportsCollections {
                addToCollectionButton(Array(files))
            }
            if (workspace.activeProject?.kind ?? .mediaEdit) == .mediaEdit {
                command("Export \(count)…", detail: "Open Export with these \(count) files.") {
                    workspace.openExport(once: .selected)
                }
            }
            command("Clear", detail: "Select nothing. No file changes.", key: .clearSelection, action: workspace.clearSelection)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(count) files selected")
        .accessibilityIdentifier("lutty.tray.selectionActions")
    }

    @ViewBuilder private func addToCollectionButton(_ files: [URL]) -> some View {
        let collections = workspace.collections
        if collections.recentCollections.isEmpty {
            command("Add to Collection…", detail: "Start a collection with these \(files.count) files.") {
                collections.promptNewCollection(pendingMedia: files)
            }
            .accessibilityIdentifier("lutty.tray.selectionActions.addToCollection")
        } else {
            Menu {
                CollectionAddMenuItems(
                    collections: collections,
                    onChooseExisting: { id in collections.addFromMedia(files: files, to: id) },
                    onNewCollection: { collections.promptNewCollection(pendingMedia: files) }
                )
            } label: {
                Text("Add to Collection")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.accent)
                    .lineLimit(1)
                    .selectionBarTarget()
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .optionTooltip(
                "Add to Collection",
                detail: "Add these \(files.count) files to an existing collection or start a new one."
            )
            .accessibilityIdentifier("lutty.tray.selectionActions.addToCollection")
        }
    }

    /// One click from "I have edited this one" to "make those match".
    @ViewBuilder private func applyEdits(_ files: Set<URL>) -> some View {
        if let current = workspace.selection {
            let others = files.subtracting([current]).count
            let name = LibrarySelection.shortened(workspace.mediaTitle(current), limit: 22)
            let edited = workspace.isEdited(current)
            command("Copy Edits from \(name)",
                    detail: edited
                        ? "Put the edits of the file on screen onto the \(others) other selected "
                            + "\(others == 1 ? "file" : "files"). Crop, audio and text stay as they are. ⌘Z undoes it."
                        : "Edit the file on screen first.",
                    enabled: edited && others > 0 && !clipboard.applying) {
                workspace.applyCurrentEditsToSelection()
            }
        }
    }

    private func command(_ title: String, detail: String, key: ShortcutAction? = nil, enabled: Bool = true,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(enabled ? LuttyTheme.accent : LuttyTheme.secondary)
                .lineLimit(1)
                .selectionBarTarget()
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .optionTooltip(title, detail: detail, action: key)
    }
}

private extension View {
    /// 24 pt to click, reaching past the text so the strip's bar keeps its height.
    func selectionBarTarget() -> some View {
        frame(minWidth: 24, minHeight: 24).contentShape(Rectangle()).padding(.vertical, -4)
    }
}

@MainActor
extension Workspace {
    /// Marks every selected file, whatever is on screen, as one undo step.
    func markSelection(_ mark: MediaMark) {
        markFiles(mark, urls: batchSelection)
    }

    /// Marks `urls` as one undo step and says how many changed.
    func markFiles(_ mark: MediaMark, urls: Set<URL>) {
        guard libraryMarksLoaded, !urls.isEmpty else { return }
        let changed = urls.count { workflow.mark(for: $0) != mark }
        if markMedia(mark, urls: urls) {
            reportWorkflowStatus(LibrarySelection.markStatus(mark, changed: changed))
        }
        tutorials.perform(.mark(mark))
    }

    /// Copies the usual edit groups of the file on screen onto the rest of the selection, leaving the clipboard alone.
    func applyCurrentEditsToSelection() {
        guard let selection else { return }
        applyEdits(from: selection, to: batchSelection.subtracting([selection]),
                   label: "Copy Edits from " + mediaTitle(selection))
    }
}

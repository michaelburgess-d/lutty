import AppKit
import LuttyCore
import SwiftUI

/// The one selection and the current file, shared by the tray's media selector, Media's catalogue and Batch's
/// inspector so each changes the same `Workspace` state the same way.
extension Workspace {
    /// Adds or removes one file, as command-click and the check badges do, or with `extends` (shift) adds every
    /// shown file between the anchor and this one. The current file does not change.
    func toggleSelection(_ url: URL, extends: Bool, shown: [URL]? = nil) {
        let activeShown = shown ?? shownMedia
        batchSelection = LibrarySelection.toggling(url, in: batchSelection, shown: activeShown,
                                                   anchor: selectionAnchor ?? selection, extends: extends)
        selectionAnchor = url
    }

    /// Command-click on a tile: the first one starts a selection that includes the file on screen, later ones add or
    /// remove the clicked file. The file on screen does not change.
    func commandClickSelection(_ url: URL) {
        batchSelection = LibrarySelection.commandClicking(url, in: batchSelection, current: selection)
        selectionAnchor = url
    }

    /// Adds every file shown to the selection. Selected files the filters hide stay selected.
    func selectShown() {
        batchSelection.formUnion(shownMedia)
    }

    func clearSelection() {
        batchSelection = []
        selectionAnchor = nil
    }

    /// Project-aware button title for handing off the current selection to a Reel.
    var reelSelectionHandoffTitle: String {
        activeTabPolicy.isVisible(.unify) ? "Add to Reel" : "New Reel Project from Selection…"
    }

    /// Project-aware button title for handing off the current selection to Talk & Composite.
    var compositeSelectionHandoffTitle: String {
        activeTabPolicy.isVisible(.composite) ? "Add to Composite" : "New Talk & Composite Project from Selection…"
    }

    /// Appends the selection to the Reel in library order and opens Reel, or spawns a new Reel project
    /// from the selection when the active project does not include a Reel tab.
    func makeReelFromSelection() {
        let ordered = LibrarySelection.ordered(batchSelection, shown: visibleMedia, library: media)
        guard !ordered.isEmpty else {
            status = "Select files to make a reel."
            return
        }
        guard activeTabPolicy.isVisible(.unify) else {
            Task { await spawnScratchProjectFromSelection(kind: .reel, urls: ordered) }
            return
        }
        let before = unify.selection.count
        unify.add(ordered)
        let added = unify.selection.count - before
        openUnifyTab()
        let skipped = ordered.count - added
        let files = "\(added) selected file\(added == 1 ? "" : "s")"
        status = if added == 0 {
            ordered.count == 1 ? "The selected file is already in the reel." : "All \(ordered.count) selected files are already in the reel."
        } else if skipped == 0 {
            "Added \(files) to the end of the reel."
        } else {
            "Added \(files) to the end of the reel. \(skipped) \(skipped == 1 ? "was" : "were") already in it."
        }
    }
}

/// The modifiers of the click that activated a media tile.
@MainActor
enum MediaTileClick {
    /// The mouse event being handled carries the keys held when it was made, while the global state is read at the
    /// moment the action runs and can miss a posted or quick click. Keyboard and accessibility activation fall back
    /// to the keys held now.
    static func modifiers() -> NSEvent.ModifierFlags {
        let mouse: Set<NSEvent.EventType> = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                             .otherMouseDown, .otherMouseUp]
        let flags = if let event = NSApp.currentEvent, mouse.contains(event.type) {
            event.modifierFlags
        } else {
            NSEvent.modifierFlags
        }
        return flags.intersection(.deviceIndependentFlagsMask)
    }
}

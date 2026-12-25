import Foundation
import LuttyCore
import LuttyFoundation

/// One missing file whose saved work moves to the file that replaces it. The app and its tests share this, so nothing
/// saved for a file is left behind when it is relinked.
public struct LibraryRelink: Equatable, Sendable {
    /// Normalised paths: the missing file, and the one that takes its place.
    public let from: String
    public let to: String

    /// Nil when both are the same file.
    public init?(from missing: URL, to replacement: URL) {
        let from = LibraryPathKey.normalizedFilePath(missing.standardizedFileURL.path)
        let to = LibraryPathKey.normalizedFilePath(replacement.standardizedFileURL.path)
        guard from != to else { return nil }
        self.from = from
        self.to = to
    }

    /// The same move for whatever else names the file: a Reel, a Composite, or the steps to undo in them.
    public var pathRemap: ProjectPathRemap { ProjectPathRemap(files: [from: to]) }

    /// Whether the replacement has work of its own, which the missing file's would write over. `slice` and `pending`
    /// are what is in memory, and `saved` is what the database holds for the replacement.
    /// - Parameter defaults: the missing file's own input defaults. The replacement may have the same ones.
    public func replacementHasOwnWork(
        in slice: LibraryFolderSlice,
        pending: LibraryMutationBatch,
        saved: LibraryFileRecordPresence?,
        movingDefaults defaults: LibrarySnapshot.FolderSettings?
    ) -> Bool {
        let hasEdit = pending.upsertEdits[to] != nil || slice.edits[to] != nil
            || (saved?.hasEdit == true && !pending.deleteEdits.contains(to))
        let hasMoments = pending.upsertMoments[to] != nil || slice.momentsByFile[to] != nil
            || (saved?.hasMoments == true && !pending.deleteMoments.contains(to))
        let hasEnhance = pending.upsertEnhance[to] != nil || slice.enhanceByFile[to] != nil
            || (saved?.hasEnhance == true && !pending.deleteEnhance.contains(to))
        let hasMark = pending.upsertMarks[to].map { $0 != .unmarked } == true || slice.marks[to] != nil
            || (saved?.hasMark == true && !pending.deleteMarks.contains(to))
        let hasPostNotes = pending.upsertPostNotes[to] != nil || slice.postNotes[to] != nil
            || (saved?.hasPostNotes == true && !pending.deletePostNotes.contains(to))
        let hasCopy = pending.upsertEdits.keys.contains { VirtualCopyKey.parts(of: $0)?.source == to }
            || slice.edits.keys.contains { VirtualCopyKey.parts(of: $0)?.source == to && !pending.deleteEdits.contains($0) }
            || saved?.hasVirtualCopies == true
        if hasEdit || hasMoments || hasEnhance || hasMark || hasPostNotes || hasCopy { return true }

        guard !pending.deleteInheritedDefaults.contains(to),
              let own = pending.upsertInheritedDefaults[to] ?? slice.inheritedDefaults[to] ?? saved?.inheritedDefaults
        else { return false }
        return own != LibrarySnapshot.FolderSettings() && own != defaults
    }

    /// Moves everything saved for the missing file and its virtual copies to the replacement, both as it is shown and as
    /// it will be written. `slice` must hold the missing file's records and the copies'.
    /// - Parameters:
    ///   - bookmark: how to find the replacement again if it moves.
    ///   - dropsOldBookmark: true when no bookmark is better than the one saved, which finds the other file.
    public func apply(to slice: inout LibraryFolderSlice, pending: inout LibraryMutationBatch, bookmark: Data?,
                      dropsOldBookmark: Bool = false) {
        move(from, to: to, in: &slice, pending: &pending, bookmark: bookmark, dropsOldBookmark: dropsOldBookmark)
        // A virtual copy goes where its file goes.
        for copy in slice.edits.keys {
            guard let parts = VirtualCopyKey.parts(of: copy), parts.source == from else { continue }
            move(copy, to: VirtualCopyKey.path(copying: to, id: parts.id), in: &slice, pending: &pending,
                 bookmark: bookmark, dropsOldBookmark: dropsOldBookmark)
        }
        // Other files' edits and snapshots can also name the moved file (for example, as a Shot Match reference).
        let remap = pathRemap
        for (path, edit) in slice.edits {
            guard let updated = try? remap.updated(edit) else { continue }
            slice.edits[path] = updated
            pending.setEdit(updated, forFilePath: path)
        }
    }

    private func move(_ from: String, to: String, in slice: inout LibraryFolderSlice,
                      pending: inout LibraryMutationBatch, bookmark: Data?, dropsOldBookmark: Bool) {
        let edit = slice.edits.removeValue(forKey: from)
        pending.removeEdit(forFilePath: from)
        if var edit {
            edit.bookmark = bookmark ?? (dropsOldBookmark ? nil : edit.bookmark)
            slice.edits[to] = edit
            pending.setEdit(edit, forFilePath: to)
        }
        let moments = slice.momentsByFile.removeValue(forKey: from)
        pending.removeMoments(forFilePath: from)
        if var moments {
            moments.bookmark = bookmark ?? (dropsOldBookmark ? nil : moments.bookmark)
            slice.momentsByFile[to] = moments
            pending.setMoments(moments, forFilePath: to)
        }
        let defaults = slice.inheritedDefaults.removeValue(forKey: from)
        pending.removeInheritedDefaults(forFilePath: from)
        if let defaults {
            slice.inheritedDefaults[to] = defaults
            pending.setInheritedDefaults(defaults, forFilePath: to)
        }
        let enhance = slice.enhanceByFile.removeValue(forKey: from)
        pending.setEnhance(EnhanceRecord(), forFilePath: from)
        if let enhance {
            slice.enhanceByFile[to] = enhance
            pending.setEnhance(enhance, forFilePath: to)
        }
        let mark = slice.marks.removeValue(forKey: from)
        pending.setMark(.unmarked, forFilePath: from)
        if let mark, mark != .unmarked {
            slice.marks[to] = mark
            pending.setMark(mark, forFilePath: to)
        }
        let notes = slice.postNotes.removeValue(forKey: from)
        pending.removePostNotes(forFilePath: from)
        if let notes {
            slice.postNotes[to] = notes
            pending.setPostNotes(notes, forFilePath: to)
        }
        // With its stars known, the file is not new, so a mark the person cleared stays cleared.
        let facts = slice.cameraFacts.removeValue(forKey: from)
        pending.removeCameraFacts(forFilePath: from)
        if let facts {
            slice.cameraFacts[to] = facts
            pending.setCameraFacts(facts, forFilePath: to)
        }
    }

    /// The profile grid's order with the replacement in the missing file's place, or nil when no grid shows it.
    public func updated(profileGridOrder orders: [String: [String]]) -> [String: [String]]? {
        var next = orders
        for (folder, list) in orders where list.contains(where: { pathRemap.newPath(for: $0) != nil }) {
            var seen: Set<String> = []
            next[folder] = list
                .map { pathRemap.newPath(for: $0) ?? $0 }
                .filter { seen.insert(LibraryPathKey.normalizedFilePath($0)).inserted }
        }
        return next == orders ? nil : next
    }
}

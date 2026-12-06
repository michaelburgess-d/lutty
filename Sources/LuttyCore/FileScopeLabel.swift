import Foundation

/// Canonical file-scope kinds corresponding to the stable CLI `--scope` values
/// (`current`, `selection`, `filtered`, `picked`, `all`) and the five approved display phrases (`UX-007`, `UXP-5`).
///
/// Raw values match the CLI `--scope` spellings and must stay stable; display text is produced exclusively
/// by `FileScopeLabel`.
public enum FileScope: String, CaseIterable, Codable, Identifiable, Hashable, Sendable {
    case current = "current"
    case selected = "selection"
    case shown = "filtered"
    case picked = "picked"
    case wholeFolder = "all"

    public var id: Self { self }
}

/// Live counts supplied by the caller's target resolver (`exportScopedURLs`, `selectedTargets`, library counts).
public struct FileScopeCounts: Equatable, Hashable, Sendable {
    /// Whether a current file is active.
    public var hasCurrent: Bool
    /// Number of files currently in the multi-selection.
    public var selected: Int
    /// Number of files currently passing the active library filter.
    public var shown: Int
    /// Number of files marked Pick across the library.
    public var picked: Int
    /// Total number of files in the open folder / library.
    public var total: Int

    public init(
        hasCurrent: Bool = false,
        selected: Int = 0,
        shown: Int = 0,
        picked: Int = 0,
        total: Int = 0
    ) {
        self.hasCurrent = hasCurrent
        self.selected = max(0, selected)
        self.shown = max(0, shown)
        self.picked = max(0, picked)
        self.total = max(0, total)
    }

    /// Number of target files that `scope` resolves to.
    public func count(for scope: FileScope) -> Int {
        switch scope {
        case .current: hasCurrent ? 1 : 0
        case .selected: selected
        case .shown: shown
        case .picked: picked
        case .wholeFolder: total
        }
    }
}

/// Display-only formatter for the five approved file scopes, live counts, and zero-count disabled reasons
/// (`UX-007`, `UXP-5`).
///
/// Persisted scope enums, Automation step fields, and CLI `--scope` flags stay stable; this type formats
/// user-facing display labels only.
public enum FileScopeLabel {
    // MARK: - Canonical five scope phrases

    /// `"Current file"`
    public static let currentFile = "Current file"

    /// `"Whole folder"`
    public static let wholeFolder = "Whole folder"

    /// `"Selected files (n)"`
    public static func selectedFiles(_ count: Int) -> String {
        "Selected files (\(max(0, count)))"
    }

    /// `"Shown files (x of y)"`
    public static func shownFiles(_ shown: Int, of total: Int) -> String {
        "Shown files (\(max(0, shown)) of \(max(0, total)))"
    }

    /// `"Picked files (n)"`
    public static func pickedFiles(_ count: Int) -> String {
        "Picked files (\(max(0, count)))"
    }

    /// Formats one of the five approved scope phrases using live counts from the caller's resolver:
    /// - `.current` -> `"Current file"`
    /// - `.selected` -> `"Selected files (n)"`
    /// - `.shown` -> `"Shown files (x of y)"`
    /// - `.picked` -> `"Picked files (n)"`
    /// - `.wholeFolder` -> `"Whole folder"`
    public static func label(for scope: FileScope, counts: FileScopeCounts) -> String {
        switch scope {
        case .current:
            currentFile
        case .selected:
            selectedFiles(counts.selected)
        case .shown:
            shownFiles(counts.shown, of: counts.total)
        case .picked:
            pickedFiles(counts.picked)
        case .wholeFolder:
            wholeFolder
        }
    }

    // MARK: - Zero-count availability and disabled reasons

    /// Availability for `scope` given live resolver counts.
    ///
    /// Any zero-count scope returns a disabled `ActionAvailability` with a plain-English reason following
    /// `UX-010`'s `"<Item> — <what to do first>"` wording.
    public static func availability(for scope: FileScope, counts: FileScopeCounts) -> ActionAvailability {
        let targetCount = counts.count(for: scope)
        guard targetCount == 0 else { return .enabled }

        let item = label(for: scope, counts: counts)
        switch scope {
        case .current:
            return .disabled(item: item, requirement: "open or select a file first")
        case .selected:
            return .disabled(item: item, requirement: "select files in the tray or open Batch")
        case .shown:
            if counts.total == 0 {
                return .disabled(item: item, requirement: "open a folder or add files first")
            }
            return .disabled(item: item, requirement: "clear filters to show files")
        case .picked:
            return .disabled(item: item, requirement: "mark files as Pick first")
        case .wholeFolder:
            return .disabled(item: item, requirement: "open a folder or add files first")
        }
    }

    /// Disabled reason for `scope` when it resolves to zero files, or `nil` when at least one file is targeted.
    public static func disabledReason(for scope: FileScope, counts: FileScopeCounts) -> String? {
        availability(for: scope, counts: counts).disabledReason
    }

    // MARK: - Point-of-action labels & filter state (`UXP-5`, `UX-007`)

    /// Formats a bulk-apply button label that makes Plan 55's target rule explicit at the point of action:
    /// - When `selectedCount > 0` and the current file is in the selection: `"Apply to 3 selected files"`
    /// - When `selectedCount > 0` and the current file is not in the selection:
    ///   `"Apply to current file only (not in selection)"`
    /// - When `selectedCount == 0`: `"Apply to current file"`
    public static func applyActionTitle(
        verb: String = "Apply to",
        selectedCount: Int,
        currentIsInSelection: Bool
    ) -> String {
        let prefix = verb.trimmingCharacters(in: .whitespacesAndNewlines)
        let clamped = max(0, selectedCount)
        if clamped == 0 {
            return "\(prefix) current file"
        }
        if !currentIsInSelection {
            return "\(prefix) current file only (not in selection)"
        }
        let noun = clamped == 1 ? "file" : "files"
        return "\(prefix) \(clamped) selected \(noun)"
    }

    /// Formats an action label naming target and count, e.g. `"Find Moments in 3 selected videos"`.
    public static func actionTargetLabel(
        verb: String,
        count: Int,
        singular: String = "file",
        plural: String = "files",
        qualifier: String? = "selected"
    ) -> String {
        let prefix = verb.trimmingCharacters(in: .whitespacesAndNewlines)
        let clamped = max(0, count)
        let noun = clamped == 1 ? singular : plural
        let trimmedQualifier = qualifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedQualifier.isEmpty {
            return "\(prefix) \(clamped) \(noun)"
        }
        return "\(prefix) \(clamped) \(trimmedQualifier) \(noun)"
    }

    /// Formats the library filter state chip (`UX-007`):
    /// `"Filtered · 6 of 240 shown"` when active, or `"Showing all files"` when unfiltered.
    public static func filterStateBadge(shown: Int, of total: Int, isFiltered: Bool) -> String {
        let clampedShown = max(0, shown)
        let clampedTotal = max(0, total)
        if isFiltered {
            return "Filtered · \(clampedShown) of \(clampedTotal) shown"
        }
        return "Showing all files"
    }

    // MARK: - Timeline shot scope helpers (`UXP-5`)

    /// Formats a single shot label: `"Shot 3"` when a 1-based shot index is known, or `"Current shot"`.
    public static func shotLabel(index: Int? = nil) -> String {
        if let index, index > 0 {
            return "Shot \(index)"
        }
        return "Current shot"
    }

    /// Formats a shot-count label: `"Current shot"` for 1, `"N shots"` for 0 or 2+.
    public static func shotsLabel(count: Int) -> String {
        let clamped = max(0, count)
        if clamped == 1 { return "Current shot" }
        return "\(clamped) shots"
    }

    /// Availability for a timeline shot action when zero shots are targeted.
    public static func shotAvailability(selectedCount: Int, hasCurrentShot: Bool) -> ActionAvailability {
        let active = max(0, selectedCount) > 0 || hasCurrentShot
        return .when(active, item: "Shot", requirement: "select a shot on the timeline first")
    }
}

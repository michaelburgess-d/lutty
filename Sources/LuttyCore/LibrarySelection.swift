import Foundation

/// The one filter over the library: file-name search, kind and mark. Media, the tray's media selector and the CLI list
/// the files it matches. The app's metadata filters and sort order apply on top of it.
public struct LibraryFilter: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case all, still, video
    }

    public var search: String
    public var kind: Kind
    public var mark: MediaMark?

    public init(search: String = "", kind: Kind = .all, mark: MediaMark? = nil) {
        self.search = search
        self.kind = kind
        self.mark = mark
    }

    /// True when the filter hides part of the library.
    public var isActive: Bool { !search.isEmpty || kind != .all || mark != nil }

    public func matches(name: String, isVideo: Bool, mark fileMark: MediaMark) -> Bool {
        (kind == .all || (kind == .video) == isVideo)
            && (search.isEmpty || name.localizedCaseInsensitiveContains(search))
            && (mark.map { $0 == fileMark } ?? true)
    }
}

extension LibraryFilter {
    /// What a filter leaves, for a closed section's header: "Photos · Five Stars · 12 of 240".
    public static func summary(kind: String?, mark: String?, searching: Bool, others: Int,
                               shown: Int, total: Int) -> String {
        let parts = [kind, mark, searching ? "Search" : nil, others > 0 ? "\(others) more" : nil]
        return (parts.compactMap { $0 } + ["\(shown) of \(total)"]).joined(separator: " · ")
    }
}

/// The rules of the one multi-selection, shared by the tray's media selector and Media's catalogue. A plain click
/// never changes the selection; these are the command-click, shift-click and check-badge changes. Every command that
/// can act on several files asks `targets` what it acts on, and `targetLabel` or `title` what to call it.
public enum LibrarySelection {
    /// Command-click or a check badge toggles `item`. With `extends` (shift-click) every shown item from `anchor`
    /// to `item` is added; with no anchor among the shown items, `item` alone is added. Shift never removes.
    public static func toggling<Item: Hashable>(_ item: Item, in selection: Set<Item>, shown: [Item], anchor: Item?,
                                                extends: Bool) -> Set<Item> {
        var result = selection
        if extends {
            if let anchor, let start = shown.firstIndex(of: anchor), let end = shown.firstIndex(of: item) {
                result.formUnion(shown[min(start, end)...max(start, end)])
            } else {
                result.insert(item)
            }
        } else if result.contains(item) {
            result.remove(item)
        } else {
            result.insert(item)
        }
        return result
    }

    /// A command-click on `item`. The first one starts a selection with the file on screen in it, as Finder and
    /// Photos do; later ones toggle `item` alone.
    public static func commandClicking<Item: Hashable>(_ item: Item, in selection: Set<Item>,
                                                       current: Item?) -> Set<Item> {
        if selection.isEmpty, let current, current != item { return [current, item] }
        return toggling(item, in: selection, shown: [], anchor: nil, extends: false)
    }

    /// What a command acts on: the selection when there is one, otherwise the item on screen. It never widens to
    /// anything else. When the item on screen isn't selected, the command's label has to say what it will change.
    public static func targets<Item: Hashable>(current: Item?, selection: Set<Item>) -> Set<Item> {
        guard selection.isEmpty else { return selection }
        return current.map { [$0] } ?? []
    }

    /// What five stars, reject and clear act on. The full-size Cull view shows one file at a time and decides on that
    /// one, so a selection left over from earlier is never marked out of sight.
    public static func markTargets<Item: Hashable>(current: Item?, selection: Set<Item>,
                                                   cullingFullSize: Bool) -> Set<Item> {
        cullingFullSize ? (current.map { [$0] } ?? []) : targets(current: current, selection: selection)
    }

    /// What a tile's context menu acts on: the selection the tile belongs to, or the tile alone.
    public static func targets<Item: Hashable>(clicked: Item, selection: Set<Item>) -> Set<Item> {
        selection.contains(clicked) ? selection : [clicked]
    }

    /// Names a command and what it changes: "Reject" for the file on screen alone, "Reject 20 Files", or
    /// "Reject 1 Selected File" when the one file isn't the one on screen.
    public static func title(_ verb: String, count: Int, includesCurrent: Bool = true) -> String {
        if count > 1 { return "\(verb) \(count) Files" }
        return count == 1 && !includesCurrent ? "\(verb) 1 Selected File" : verb
    }

    /// "Paste Edits from Lavender onto 3 Files". `source` is nil when the copy came from another process.
    public static func pasteTitle(_ verb: String = "Paste Edits", source: String?, count: Int,
                                  includesCurrent: Bool = true) -> String {
        let from = source.map { " from \(shortened($0))" } ?? ""
        if count > 1 { return "\(verb)\(from) onto \(count) Files" }
        return verb + from + (count == 1 && !includesCurrent ? " onto 1 Selected File" : "")
    }

    /// What a mark command reports. One file on screen needs no more than its mark; more than one can change files
    /// out of sight, so the message gives the count and the way back.
    public static func markStatus(_ mark: MediaMark, changed: Int) -> String {
        guard changed > 1 else {
            return switch mark {
            case .pick: "Five stars"
            case .reject: "Rejected"
            case .unmarked: "Cleared the stars"
            }
        }
        return switch mark {
        case .pick: "Gave \(changed) files five stars. Press ⌘Z to undo."
        case .reject: "Rejected \(changed) files. Press ⌘Z to undo."
        case .unmarked: "Cleared the stars on \(changed) files. Press ⌘Z to undo."
        }
    }

    /// A file name cut in the middle, so its number and its start both survive in a menu.
    public static func shortened(_ name: String, limit: Int = 28) -> String {
        guard name.count > limit, limit > 4 else { return name }
        let tail = (limit - 1) / 2
        return name.prefix(limit - 1 - tail) + "…" + name.suffix(tail)
    }

    /// The selected items in library order: the shown ones in the order shown, then those the filter hides in
    /// library order.
    public static func ordered<Item: Hashable>(_ selection: Set<Item>, shown: [Item], library: [Item]) -> [Item] {
        let visible = shown.filter(selection.contains)
        let placed = Set(visible)
        return visible + library.filter { selection.contains($0) && !placed.contains($0) }
    }

    /// Selected items that the filter hides.
    public static func hiddenCount<Item: Hashable>(_ selection: Set<Item>, shown: [Item]) -> Int {
        selection.count - Set(shown).intersection(selection).count
    }

    /// The same count for callers that can already look up whether an item is shown.
    public static func hiddenCount<Item: Hashable>(_ selection: Set<Item>, isShown: (Item) -> Bool) -> Int {
        selection.count(where: { !isShown($0) })
    }

    /// "12 selected (3 hidden by filters)", or "None selected".
    public static func summary(selected: Int, hidden: Int) -> String {
        guard selected > 0 else { return "None selected" }
        return "\(selected) selected" + (hidden > 0 ? " (\(hidden) hidden by filters)" : "")
    }
}

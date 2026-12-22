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

/// The rules of the one multi-selection, shared by the tray's media selector and Media's catalogue. A plain click
/// never changes the selection; these are the command-click, shift-click and check-badge changes.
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

    /// What a "Selected" command acts on: the selection when the current item is in it, otherwise the current item.
    public static func targets<Item: Hashable>(current: Item?, selection: Set<Item>) -> Set<Item> {
        guard let current else { return [] }
        return selection.contains(current) ? selection : [current]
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

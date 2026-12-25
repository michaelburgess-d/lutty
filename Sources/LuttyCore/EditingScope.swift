import Foundation

/// Words for the line at the top of an editing tab that names what its controls change.
public enum EditingScope {
    /// What follows the file's name: "Shot 2", or how many files are selected when the controls won't change them.
    ///
    /// - Parameters:
    ///   - part: The part of the file the controls change, such as "Shot 2". Nil for the whole file.
    ///   - selectedCount: How many files are selected.
    ///   - includesCurrent: Whether the file on screen is one of them.
    ///   - linkedCount: How many files share the look of the file on screen, itself included, on a tab with styles.
    /// - Returns: Nil when the name alone says everything.
    public static func detail(part: String?, selectedCount: Int, includesCurrent: Bool, linkedCount: Int = 0) -> String? {
        if linkedCount > 1 { return "styles change \(linkedCount) linked files, the rest this one" }
        var parts: [String] = []
        if let part, !part.isEmpty { parts.append(part) }
        // One selected file that is already on screen needs no warning.
        if selectedCount > 1 || (selectedCount == 1 && !includesCurrent) {
            parts.append("\(selectedCount) selected, changes \(parts.isEmpty ? "this file" : "this shot") only")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

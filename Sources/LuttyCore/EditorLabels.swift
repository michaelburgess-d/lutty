import Foundation

/// Labels that keep similar items apart in the editor: media with near-identical names, text layers with the same
/// content, and styles that share a title. The app shows them in rows, tooltips and VoiceOver; they are pure so the
/// rules can be tested without the app.
public enum EditorLabels {
    /// Numbers names that occur more than once, in the order given: `["Name", "Logo", "Name"]` becomes
    /// `["Name 1", "Logo", "Name 2"]`. Unique names are unchanged. Comparison ignores case and surrounding spaces.
    public static func numbered(_ names: [String]) -> [String] {
        func key(_ name: String) -> String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        var totals: [String: Int] = [:]
        for name in names { totals[key(name), default: 0] += 1 }
        var seen: [String: Int] = [:]
        return names.map { name in
            let k = key(name)
            guard totals[k, default: 0] > 1 else { return name }
            seen[k, default: 0] += 1
            return "\(name) \(seen[k]!)"
        }
    }

    /// Where a media file comes from, for tooltips and VoiceOver: its full file name and its folder, with the home
    /// folder shortened to `~`. Bundled examples say so instead of naming the app bundle.
    public static func mediaOrigin(_ url: URL, isExample: Bool, home: URL? = nil) -> String {
        let name = url.lastPathComponent
        if isExample { return "\(name) · Lutty example" }
        return "\(name) · \(shortened(url.deletingLastPathComponent(), home: home))"
    }

    /// A folder's path with the home folder shortened to `~`.
    static func shortened(_ folder: URL, home: URL? = nil) -> String {
        let path = folder.standardizedFileURL.path
        let homePath = (home ?? FileManager.default.homeDirectoryForCurrentUser).standardizedFileURL.path
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") { return "~" + path.dropFirst(homePath.count) }
        return path
    }

    /// Where generated files are saved, for the cost review: the folder's name, then the folder that holds it with
    /// the home folder shortened, so the name stays readable when a long path is truncated.
    public static func outputDestination(_ directory: URL, home: URL? = nil) -> (folder: String, location: String) {
        let standardized = directory.standardizedFileURL
        let name = standardized.lastPathComponent
        let parent = standardized.deletingLastPathComponent()
        if name.isEmpty || name == "/" { return (standardized.path, "") }
        return (name, "in " + shortened(parent, home: home))
    }

    /// Why Use Selected Media cannot add the selection as a generation reference, or nil when it can.
    /// `selection` is the selected file's name and `output` names the mode, such as "Video".
    public static func selectedReferenceBlocker(selection: String?, isStill: Bool, count: Int, limit: Int,
                                                output: String) -> String? {
        if limit <= 0 { return "This model takes no reference files." }
        if count >= limit { return "This model takes up to \(limit) reference \(limit == 1 ? "file" : "files")." }
        guard let selection else { return "Select a photo in the tray to add it." }
        if !isStill { return "\(selection) is a video. \(output) references are photos; select one to add it." }
        return nil
    }

    /// Titles shown more than once in a list, compared without case, so the duplicates can carry a qualifier.
    public static func repeatedTitles(_ titles: [String]) -> Set<String> {
        var counts: [String: Int] = [:]
        for title in titles { counts[title.lowercased(), default: 0] += 1 }
        return Set(counts.filter { $0.value > 1 }.keys)
    }
}

/// Why a generation draft cannot be reviewed yet. The Review Cost button is disabled until this is nil, and the
/// page shows the reason beside it, so the disabled state always says what to do next.
public enum GenerationReviewBlocker: Equatable, Sendable {
    case disconnected
    case busy
    case noModel
    case noPrompt
    case tooManyReferences(limit: Int)
    case needsOneSource

    /// The first unmet requirement, in the order a person would fix them.
    public static func first(hasCredential: Bool, working: Bool, hasModel: Bool, prompt: String,
                             referenceCount: Int, referenceLimit: Int?, cleanup: Bool) -> GenerationReviewBlocker? {
        if !hasCredential { return .disconnected }
        if working { return .busy }
        if !hasModel { return .noModel }
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .noPrompt }
        if let referenceLimit, referenceCount > referenceLimit { return .tooManyReferences(limit: referenceLimit) }
        if cleanup && referenceCount != 1 { return .needsOneSource }
        return nil
    }

    /// One short sentence for the page. `output` names the active mode's row, such as "Video".
    public func message(output: String, cleanup: Bool) -> String {
        switch self {
        case .disconnected: "Enable and connect OpenRouter in Settings › Cloud AI to review costs."
        case .busy: "Waiting for the current request to finish."
        case .noModel: cleanup ? "Choose a Cloud Edit model." : "Choose a model in the \(output) row."
        case .noPrompt: cleanup ? "Describe the changes to make." : "Describe what to make."
        case let .tooManyReferences(limit): "Remove references to meet this model’s limit of \(limit)."
        case .needsOneSource: "Choose one photo or frame for Cloud Edit."
        }
    }
}

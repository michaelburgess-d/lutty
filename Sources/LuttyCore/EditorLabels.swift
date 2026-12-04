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
        let folder = url.deletingLastPathComponent().standardizedFileURL.path
        let homePath = (home ?? FileManager.default.homeDirectoryForCurrentUser).standardizedFileURL.path
        let shown: String
        if folder == homePath {
            shown = "~"
        } else if folder.hasPrefix(homePath + "/") {
            shown = "~" + folder.dropFirst(homePath.count)
        } else {
            shown = folder
        }
        return "\(name) · \(shown)"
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
        case .disconnected: "Connect OpenRouter above to review costs."
        case .busy: "Waiting for the current request to finish."
        case .noModel: cleanup ? "Choose an editing model." : "Choose a model in the \(output) row."
        case .noPrompt: cleanup ? "Describe the changes to make." : "Describe what to make."
        case let .tooManyReferences(limit): "Remove references to meet this model’s limit of \(limit)."
        case .needsOneSource: "Choose one photo or frame to clean up."
        }
    }
}

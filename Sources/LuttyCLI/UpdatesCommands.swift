import Foundation
import LuttyCore

enum UpdatesCommands {
    static func run(_ invocation: Invocation) throws -> Any {
        let changelog = ReleaseChangelog.loadDefault()
        switch invocation.command.id {
        case "updates list":
            return ["releases": changelog.releases.map(summary)]
        case "updates show":
            let query = invocation.arguments[0]
            guard let release = changelog.release(matching: query) else {
                let versions = changelog.releases.map(\.version).joined(separator: ", ")
                if versions.isEmpty {
                    throw CLIError.usage("No changelog entries found.")
                }
                throw CLIError.usage("Unknown release '\(query)'. Available: \(versions).")
            }
            var record = summary(release)
            record["changes"] = release.changes.map(changeSummary)
            return record
        default:
            throw CLIError.usage("Unknown updates command.")
        }
    }

    private static func summary(_ release: ReleaseEntry) -> [String: Any] {
        var record: [String: Any] = [
            "version": release.version,
            "isUnreleased": release.isUnreleased,
            "changeCount": release.changes.count,
        ]
        if let date = release.date { record["date"] = date }
        if let displayDate = release.displayDate { record["displayDate"] = displayDate }
        if let subtitle = release.subtitle { record["subtitle"] = subtitle }
        return record
    }

    private static func changeSummary(_ change: ReleaseChange) -> [String: Any] {
        var record: [String: Any] = ["summary": change.summary]
        if let title = change.title { record["title"] = title }
        return record
    }
}

import Foundation
import LuttyCore

enum TutorialCommands {
    static func run(_ invocation: Invocation) throws -> Any {
        switch invocation.command.id {
        case "tutorial list":
            return ["tutorials": TutorialGuide.allCases.map(summary)]
        case "tutorial show":
            let guide = try guide(invocation.arguments[0])
            var record = summary(guide)
            record["recap"] = guide.recap
            record["steps"] = guide.steps.enumerated().map { presentation($0.element, index: $0.offset) }
            return record
        case "tutorial verify":
            let guide = try guide(invocation.arguments[0])
            return try verify(guide, input: invocation.arguments[1])
        default:
            throw CLIError.usage("Unknown tutorial command.")
        }
    }

    private static func guide(_ input: String) throws -> TutorialGuide {
        guard let guide = TutorialGuide(rawValue: input) else {
            let names = TutorialGuide.allCases.map(\.rawValue)
            throw CLIError.usage("Use \(names.dropLast().joined(separator: ", ")) or \(names.last ?? "") as the tutorial guide.")
        }
        return guide
    }

    private static func summary(_ guide: TutorialGuide) -> [String: Any] {
        ["id": guide.rawValue, "title": guide.title, "subtitle": guide.subtitle, "stepCount": guide.steps.count]
    }

    private static func presentation(_ step: TutorialStep, index: Int) -> [String: Any] {
        var record: [String: Any] = [
            "step": index + 1, "action": step.action.id, "title": step.title, "detail": step.detail
        ]
        if let page = step.requiredPage { record["page"] = page }
        // The bundled examples the step highlights and counts, by base name.
        if !step.samples.isEmpty { record["samples"] = step.samples }
        return record
    }

    private static func verify(_ guide: TutorialGuide, input: String) throws -> [String: Any] {
        let path = URL(fileURLWithPath: WorkspaceState.path(input))
        let file = try FileHandle(forReadingFrom: path)
        defer { try? file.close() }
        let limit = 64 * 1024
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit, let events = try? JSONDecoder().decode([String].self, from: data) else {
            throw CLIError.usage("Tutorial events must be a JSON array of action strings, up to 64 KiB.")
        }
        let actions = TutorialGuide.allCases.flatMap(\.steps).map(\.action)
        let known = Dictionary(actions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var completed = 0
        var ignored = 0
        for identifier in events {
            guard let action = known[identifier] else {
                throw CLIError.usage("Unknown tutorial event '\(identifier)'. Use the action IDs from tutorial show.")
            }
            let next = guide.index(after: completed, event: action)
            if next == completed { ignored += 1 }
            completed = next
        }
        let steps = guide.steps
        var result: [String: Any] = ["guide": guide.rawValue, "completedSteps": completed, "totalSteps": steps.count,
                                     "ignoredEvents": ignored, "complete": completed == steps.count]
        if completed < steps.count {
            result["nextStep"] = presentation(steps[completed], index: completed)
        }
        return result
    }
}

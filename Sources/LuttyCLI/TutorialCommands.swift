import Foundation
import LuttyCore

enum TutorialCommands {
    static func run(_ invocation: Invocation) throws -> Any {
        switch invocation.command.id {
        case "tutorial list":
            return try list(invocation)
        case "tutorial show":
            let guide = try guide(invocation.arguments[0])
            var record = summary(guide)
            record["recap"] = guide.recap
            record["steps"] = guide.steps.enumerated().map { presentation($0.element, index: $0.offset) }
            return record
        case "tutorial check":
            return try check(invocation)
        case "tutorial verify":
            let guide = try guide(invocation.arguments[0])
            return try verify(guide, input: invocation.arguments[1])
        default:
            throw CLIError.usage("Unknown tutorial command.")
        }
    }

    private static func list(_ invocation: Invocation) throws -> [String: Any] {
        let guides: [TutorialGuide]
        var result: [String: Any] = [:]
        if let rawGroup = invocation["group"] {
            guard let group = TutorialGroup.matching(rawGroup) else {
                let allowed = TutorialGroup.allCases.map(\.rawValue).joined(separator: ", ")
                throw CLIError.usage("Unknown tutorial group '\(rawGroup)'. Choose one of: \(allowed).")
            }
            guides = TutorialGuide.allCases.filter { $0.group == group }
            result["group"] = group.rawValue
            result["groupTitle"] = group.title
        } else {
            guides = TutorialGuide.allCases
        }
        result["tutorials"] = guides.map(summary)
        return result
    }

    private static func check(_ invocation: Invocation) throws -> [String: Any] {
        let guides: [TutorialGuide]
        if let requested = invocation.arguments.first {
            guides = [try guide(requested)]
        } else {
            guides = TutorialGuide.allCases
        }
        let checkedIDs: Set<String>? = invocation.arguments.isEmpty ? nil : Set(guides.map(\.rawValue))
        let problems = TutorialGuide.checkIntegrity(guides: guides)
            + ScenarioHelp.validateCommands(for: checkedIDs)
        let problemRecords: [[String: Any]] = problems.map { problem in
            var entry: [String: Any] = [
                "guide": problem.guide,
                "message": problem.message,
            ]
            if let step = problem.step {
                entry["step"] = step
            }
            return entry
        }
        let payload: [String: Any] = [
            "ok": problems.isEmpty,
            "checked": guides.count,
            "guides": guides.map(\.rawValue),
            "problems": problemRecords,
        ]
        if !problems.isEmpty {
            let summaryMessage = problems.map { problem in
                if let step = problem.step {
                    return "\(problem.guide)#\(step): \(problem.message)"
                }
                return "\(problem.guide): \(problem.message)"
            }.joined(separator: "; ")
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) {
                throw CLIError.partialFailure("E_TUTORIAL_CHECK", summaryMessage, data)
            }
            throw CLIError.failed("E_TUTORIAL_CHECK", summaryMessage)
        }
        return payload
    }

    private static func guide(_ input: String) throws -> TutorialGuide {
        guard let guide = TutorialGuide(rawValue: input) else {
            let names = TutorialGuide.allCases.map(\.rawValue)
            throw CLIError.usage("Use \(names.dropLast().joined(separator: ", ")) or \(names.last ?? "") as the tutorial guide.")
        }
        return guide
    }

    private static func summary(_ guide: TutorialGuide) -> [String: Any] {
        var record: [String: Any] = [
            "id": guide.rawValue,
            "title": guide.title,
            "subtitle": guide.subtitle,
            "stepCount": guide.steps.count,
            "group": guide.group.rawValue,
            "groupTitle": guide.group.title,
            "estimatedMinutes": guide.estimatedMinutes,
            "durationLabel": guide.durationAndStepLabel,
        ]
        if let next = guide.nextSuggested {
            record["nextSuggested"] = next.rawValue
        }
        return record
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
        let verification: TutorialVerificationResult
        do {
            verification = try guide.verify(events: events)
        } catch let error as LuttyError {
            throw CLIError.usage(error.localizedDescription)
        }
        let steps = guide.steps
        var result: [String: Any] = [
            "guide": verification.guide,
            "completedSteps": verification.completedSteps,
            "skippedSteps": verification.skippedSteps,
            "totalSteps": verification.totalSteps,
            "ignoredEvents": verification.ignoredEvents,
            "complete": verification.complete,
        ]
        if let nextIndex = verification.nextStepIndex, steps.indices.contains(nextIndex) {
            result["nextStep"] = presentation(steps[nextIndex], index: nextIndex)
        }
        return result
    }
}

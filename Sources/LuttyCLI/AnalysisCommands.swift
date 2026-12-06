import Foundation
import LuttyCore

enum AnalysisCommands {
    static func run(_ command: Invocation) async throws -> [String: Any] {
        switch command.command.id {
        case "analysis status":
            return try await status(command)
        case "analysis clear":
            return try clear(command)
        case "analysis resume", "analysis run-now":
            return try await resume(command)
        default:
            throw CLIError.usage("Unknown analysis subcommand '\(command.command.id)'.")
        }
    }

    private static func status(_ command: Invocation) async throws -> [String: Any] {
        let summary = await AnalysisScheduler.shared.statusSummary()
        var result: [String: Any] = [
            "pauseReason": summary.pauseReason?.cliSlug ?? "none",
            "pausedCount": summary.pausedCount,
            "activeCount": summary.activeCount,
            "runningCount": summary.runningCount,
            "queuedCount": summary.queuedCount,
            "pausedByReason": summary.pausedByReason,
            "isLowPowerModeEnabled": summary.isLowPowerModeEnabled,
            "isPlaybackActive": summary.isPlaybackActive,
        ]
        guard let cache = AnalysisCache.shared else {
            result["enabled"] = false
            return result
        }
        do {
            result["enabled"] = true
            result["directory"] = cache.directory.path
            result["stats"] = try json(cache.stats(feature: command["feature"]))
            return result
        } catch {
            throw CLIError.failed("E_ANALYSIS_CACHE", error.localizedDescription)
        }
    }

    private static func clear(_ command: Invocation) throws -> [String: Any] {
        guard let cache = AnalysisCache.shared else {
            throw CLIError.failed("E_ANALYSIS_CACHE", "The analysis cache is disabled.")
        }
        do {
            return ["enabled": true, "removed": try cache.clear(feature: command["feature"])]
        } catch {
            throw CLIError.failed("E_ANALYSIS_CACHE", error.localizedDescription)
        }
    }

    private static func resume(_ command: Invocation) async throws -> [String: Any] {
        let rawJobID = command.arguments.first
        let all = command["all"] != nil
        let rawReason = command["reason"]
        let isRunNow = command.command.id == "analysis run-now"

        if rawJobID != nil && (all || rawReason != nil) {
            throw CLIError.usage("Specify either a JOB_ID or --all/--reason, not both.")
        }

        let parsedReason: AnalysisScheduler.PauseReason?
        if let rawReason {
            guard let reason = AnalysisScheduler.PauseReason(cliSlug: rawReason) else {
                let allowed = AnalysisScheduler.PauseReason.allCases.map(\.cliSlug).joined(separator: ", ")
                throw CLIError.usage("reason must be one of \(allowed).")
            }
            parsedReason = reason
        } else {
            parsedReason = nil
        }

        let resumedIDs: [String]
        if let rawJobID {
            guard let uuid = UUID(uuidString: rawJobID) else {
                throw CLIError.usage("JOB_ID must be a valid UUID.")
            }
            let existed = await AnalysisScheduler.shared.activeJobs().contains { $0.id == uuid }
            await AnalysisScheduler.shared.runNow(jobID: uuid)
            resumedIDs = existed ? [uuid.uuidString] : []
        } else if all || parsedReason != nil || isRunNow {
            resumedIDs = await AnalysisScheduler.shared.runAllPausedNow(reason: parsedReason).map(\.uuidString)
        } else {
            throw CLIError.usage("Specify a JOB_ID, --all, or --reason.")
        }

        let summary = await AnalysisScheduler.shared.statusSummary()
        var result: [String: Any] = [
            "resumedIDs": resumedIDs,
            "resumedCount": resumedIDs.count,
            "pauseReason": summary.pauseReason?.cliSlug ?? "none",
            "pausedCount": summary.pausedCount,
            "activeCount": summary.activeCount,
            "pausedByReason": summary.pausedByReason,
        ]
        if let parsedReason {
            result["reason"] = parsedReason.cliSlug
        }
        return result
    }
}

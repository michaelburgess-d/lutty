import Foundation
import LuttyCore

enum AnalysisCommands {
    static func run(_ command: Invocation) throws -> [String: Any] {
        let clearing = command.command.id == "analysis clear"
        guard let cache = AnalysisCache.shared else {
            if clearing { throw CLIError.failed("E_ANALYSIS_CACHE", "The analysis cache is disabled.") }
            return ["enabled": false]
        }
        do {
            if clearing {
                return ["enabled": true, "removed": try cache.clear(feature: command["feature"])]
            }
            return ["enabled": true, "directory": cache.directory.path,
                    "stats": try json(cache.stats(feature: command["feature"]))]
        } catch {
            throw CLIError.failed("E_ANALYSIS_CACHE", error.localizedDescription)
        }
    }
}

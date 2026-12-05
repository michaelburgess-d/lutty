import Foundation
import LuttyCore

struct ExportRecipe: Codable {
    let preset: String
    let aspect: String
    let location: String
    let settings: [String: String]
    let decision: Decision
    let library: [String]?
}

enum ExportRunner {
    struct Output: Sendable {
        let metadata: [String: String]
        let identity: UnifyFileIdentity
    }

    static func result(for job: WorkspaceState.Job, at output: URL,
                       in staging: ExportStaging) async -> Result<Output, Error> {
        do {
            guard let recipe = job.recipe else { throw CLIError.failed("E_EXPORT", "This job has no export recipe.") }
            let source = URL(fileURLWithPath: job.file)
            let grade = try recipe.decision.grade(library: (recipe.library ?? []).map { URL(fileURLWithPath: $0) })
            try staging.requireUnused(output)
            let identity: UnifyFileIdentity
            var warnings: [String] = []
            if recipe.preset == "prototype", !grade.timeline.changesPlayback, grade.shotGrades.isEmpty {
                let render = Render()
                let prepared = try await render.prepare(grade, source: job.file)
                if GradeEngine.isVideo(source) {
                    identity = try await render.engine.exportVideoVerified(from: source, with: prepared, to: output)
                } else {
                    let frame = try await render.frame(job.file, at: nil, grade: prepared)
                    identity = try render.write(render.graded(frame, with: prepared), to: output.path)
                }
            } else {
                let published = try await ProductionExport.runVerified(
                    source: source, grade: grade, destination: output, preset: recipe.preset, aspect: recipe.aspect,
                    includeLocation: recipe.location == "include", settings: recipe.settings)
                identity = published.identity
                warnings = published.warnings
            }
            try staging.recordWritten(output, expected: identity)
            let written = try staging.verifiedFile(output)
            var metadata = ["locationPolicy": recipe.location, "actualBytes": String(written.size)]
            if !warnings.isEmpty {
                metadata["audioLoudnessWarning"] = warnings.joined(separator: "\n")
            }
            return .success(Output(metadata: metadata, identity: identity))
        } catch {
            return .failure(error)
        }
    }
}

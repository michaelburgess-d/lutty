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
    static func result(for job: WorkspaceState.Job, at output: URL) async -> Result<[String: String], Error> {
        do {
            guard let recipe = job.recipe else { throw CLIError.failed("E_EXPORT", "This job has no export recipe.") }
            let source = URL(fileURLWithPath: job.file)
            let grade = try recipe.decision.grade(library: (recipe.library ?? []).map { URL(fileURLWithPath: $0) })
            if recipe.preset == "prototype", !grade.timeline.changesPlayback {
                let render = Render()
                let prepared = try await render.prepare(grade, source: job.file)
                if GradeEngine.isVideo(source) {
                    try await render.engine.exportVideo(from: source, with: prepared, to: output)
                } else {
                    let frame = try await render.frame(job.file, at: nil, grade: prepared)
                    try render.write(render.graded(frame, with: prepared), to: output.path)
                }
            } else {
                try await ProductionExport.run(source: source, grade: grade, destination: output,
                                               preset: recipe.preset, aspect: recipe.aspect,
                                               includeLocation: recipe.location == "include", settings: recipe.settings)
            }
            var metadata = ["locationPolicy": recipe.location]
            if let size = try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                metadata["actualBytes"] = String(size)
            }
            return .success(metadata)
        } catch {
            return .failure(error)
        }
    }
}

import Foundation
import LuttyCore
import LuttyFoundation

extension ShootDraft {
    func verifiedSources(for picture: String, recipe: RawBurstRecipe) throws -> [URL] {
        guard ["tif", "tiff", "heic"].contains(URL(fileURLWithPath: picture).pathExtension.lowercased()) else {
            throw LuttyError.message("Only developed TIFF and HEIC pictures can be recovered.")
        }
        let urls = sources.filter { $0.value == picture }.keys.sorted().map { URL(fileURLWithPath: $0) }
        try recipe.verifyDraftSources(urls)
        return urls
    }

    mutating func recover(in folder: URL) async throws {
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw CLIError.usage("Choose an existing folder for --recover-missing.")
        }
        // Check every missing original and recipe before doing any development.
        try Self.requireInputs(missing.filter { sources[$0] != nil })
        let jobs = try missing.map { file in
            guard let recipe = recipes[file] else {
                throw CLIError.failed("E_MEDIA", "Missing draft input: \(file). No stored burst recipe. Restore or relink the file.")
            }
            do {
                let inputs = try verifiedSources(for: file, recipe: recipe)
                let ext = URL(fileURLWithPath: file).pathExtension.lowercased()
                let output = folder.appendingPathComponent("Recovered-\(UUID().uuidString).\(ext)")
                return (file: file, recipe: recipe, inputs: inputs, output: output)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw CLIError.failed("E_MEDIA", "Cannot recover \(file). \(error.localizedDescription)")
            }
        }
        // Keep partial renders private. Publish exclusively, never to a path from the draft.
        guard let first = jobs.first else { return }
        let staging = try ExportStaging(beside: first.output)
        defer { staging.discardAbandoned() }
        for (file, recipe, inputs, output) in jobs {
            let staged = staging.url.appendingPathComponent(output.lastPathComponent)
            do {
                try staging.requireUnused(staged)
                _ = try await BurstDelivery.save(for: inputs[0], in: inputs, to: staged, recipe: recipe)
                try staging.recordWritten(staged)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw CLIError.failed("E_MEDIA", "Cannot redevelop \(file). \(error.localizedDescription)")
            }
        }
        for (file, _, _, output) in jobs {
            _ = try staging.publish(staging.url.appendingPathComponent(output.lastPathComponent), to: output)
            recovered[file] = Self.path(output.path)
        }
        let mapping = recovered
        picks = picks.map { mapping[$0] ?? $0 }
        alternatives = alternatives.map { mapping[$0] ?? $0 }
        sources = sources.mapValues { mapping[$0] ?? $0 }
        for (old, new) in mapping {
            let recipe = recipes.removeValue(forKey: old)
            recipes[new] = recipe
        }
        metadata.decided += " Redeveloped from verified RAWs: " + mapping.values.sorted().map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ") + "."
    }
}

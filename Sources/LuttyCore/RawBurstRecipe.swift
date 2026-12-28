import CryptoKit
import Foundation
import LuttyFoundation

/// Local, non-destructive instructions. Never follow a path supplied by JSON.
package struct RawBurstRecipe: Codable, Sendable {
    struct Source: Codable, Equatable, Sendable {
        let name: String
        let seconds: Double
        let sha256: String
    }

    let version: Int
    let sources: [Source]
    package let referenceIndex: Int
    package let portrait: Bool

    package static func load(from url: URL) throws -> Self {
        guard UnifyFileFingerprint.resolved(url) != nil else {
            throw LuttyError.message("Choose a readable local recipe file.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        guard let data = try file.read(upToCount: 65537), data.count <= 65536,
              let recipe = try? JSONDecoder().decode(Self.self, from: data),
              recipe.version == 1, (3...8).contains(recipe.sources.count),
              recipe.sources.indices.contains(recipe.referenceIndex) else {
            throw LuttyError.message("Invalid or unsupported RAW burst recipe.")
        }
        return recipe
    }

    package func save(to url: URL) throws {
        guard url.pathExtension.lowercased() == "json" else {
            throw LuttyError.message("Choose a new .json file for the local recipe.")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let folder = try ExportStaging(beside: url)
        defer { folder.discardAbandoned() }
        let file = folder.url.appendingPathComponent("burst.json")
        try folder.requireUnused(file)
        try encoder.encode(self).write(to: file, options: .withoutOverwriting)
        try folder.recordWritten(file)
        try Task.checkCancellation()
        _ = try folder.publish(file, to: url)
    }

    struct Selection {
        let sources: [Source]
        let index: Int?
        let portrait: Bool

        func recipe(reference: Int) -> RawBurstRecipe {
            RawBurstRecipe(version: 1, sources: sources, referenceIndex: reference, portrait: portrait)
        }
    }

    // Resolve only within a complete, freshly grouped import. A folder move
    // preserves Sony counters and order. A same-name substitution must fail.
    static func resolve(_ frames: [SonyExposureBracket.Frame], recipe: Self?,
                        reference: URL?, portrait: Bool?) throws -> Selection {
        let times = Set(frames.map(\.shutterSeconds))
        let protect = portrait ?? recipe?.portrait ?? false
        let index = reference.map { url in frames.firstIndex { $0.url == url } ?? -1 } ?? recipe?.referenceIndex
        if let index {
            guard frames.indices.contains(index),
                  times.count != 2 || frames[index].shutterSeconds == times.min() else {
                throw LuttyError.message("Choose a reference in this burst. Night requires a short exposure.")
            }
        }
        guard !protect || times.count == 2 else {
            throw LuttyError.message("Night portrait needs a mixed Night burst.")
        }
        let sources = try frames.map { frame in
            guard UnifyFileFingerprint.resolved(frame.url) != nil else {
                throw LuttyError.message("Missing original: " + frame.url.lastPathComponent)
            }
            let handle = try FileHandle(forReadingFrom: frame.url)
            defer { try? handle.close() }
            var hash = SHA256()
            while let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty {
                try Task.checkCancellation()
                hash.update(data: data)
            }
            return Source(name: frame.url.lastPathComponent, seconds: frame.shutterSeconds,
                          sha256: SHA256Hex.encode(hash.finalize()))
        }
        guard Set(sources.map(\.sha256)).count == sources.count,
              recipe.map({ $0.sources == sources }) ?? true else {
            throw LuttyError.message("The RAWs are duplicated or do not match the recipe. Select the complete original burst.")
        }
        return Selection(sources: sources, index: index, portrait: protect)
    }
}

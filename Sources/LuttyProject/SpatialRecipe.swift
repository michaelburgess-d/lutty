#if os(macOS)
import Foundation
import LuttyCore
import LuttyFoundation

/// Replay only against media supplied by the operator. No paths, project IDs, or export actions.
public struct SpatialRecipe: Codable, Sendable {
    private struct Choice: Codable, Sendable {
        let file: String
        let included: Bool
        let group: UUID?
    }
    private let kind: String
    public let name: String
    private let views: [Choice]
    private let mask: Bool
    private let widthMetres: Double?
    private let movieDigest: String?
    private let samples: Int?
    public var needsMovie: Bool { movieDigest != nil }
    public var count: Int { views.count }
    private static let limit = 8 * 1024 * 1024

    public init(_ session: SpatialSession) throws {
        kind = "lutty.spatial"
        name = session.name
        views = session.views.map { Choice(file: $0.url.lastPathComponent, included: $0.included, group: $0.group) }
        mask = session.mask
        widthMetres = session.widthMetres
        movieDigest = session.movie?.digest
        samples = session.movie?.samples
        try validate()
    }

    private func validate() throws {
        guard kind == "lutty.spatial", !views.isEmpty, views.count <= 5000,
              Set(views.map(\.file)).count == views.count,
              views.allSatisfy({ !$0.file.contains("/") && !$0.file.contains("\0") && MediaFormats.isStill(URL(fileURLWithPath: $0.file)) }),
              widthMetres.map({ $0 > 0 && $0.isFinite }) ?? true,
              (movieDigest == nil && samples == nil) || (movieDigest?.count == 64 && (3...240).contains(samples ?? 0)) else {
            throw LuttyError.message("Use a valid 3D recipe with unique photo names.")
        }
    }

    public static func read(_ url: URL) throws -> Self {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw LuttyError.message("Recipe exceeds 8 MiB.") }
        let result = try JSONDecoder().decode(Self.self, from: data)
        try result.validate()
        return result
    }

    public func write(to output: URL) throws {
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.limit else { throw LuttyError.message("Recipe exceeds 8 MiB.") }
        try data.write(to: output, options: .withoutOverwriting)
    }

    public func replay(source: URL, project: URL, name override: String? = nil) async throws -> SpatialSession {
        try validate()
        var session: SpatialSession
        if let movieDigest, let samples {
            session = try await SpatialVideo.prepare(source, project: project, name: override ?? name,
                                                      samples: samples, expectedDigest: movieDigest)
        } else {
            let urls = try views.map { choice in
                let file = source.appendingPathComponent(choice.file)
                guard file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path ==
                        file.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL.path,
                      (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                    throw LuttyError.message("Missing or invalid photo “\(choice.file)”.")
                }
                return file
            }
            session = try await SpatialAnalysis.prepare(urls, name: override ?? name)
        }
        guard session.views.map({ $0.url.lastPathComponent }) == views.map(\.file) else {
            throw LuttyError.message("The extracted frames differ from the saved recipe.")
        }
        for i in views.indices {
            session.views[i].included = views[i].included
            session.views[i].group = views[i].group
        }
        session.mask = mask
        session.widthMetres = widthMetres
        return session
    }
}
#endif

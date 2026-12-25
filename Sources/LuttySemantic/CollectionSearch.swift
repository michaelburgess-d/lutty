import Foundation
import LuttyCollection
import LuttyCore
import LuttyFoundation

/// What a search found in a collection's own films and photos, and how much of each one it looked at.
public struct CollectionSearchResult: Codable, Equatable, Sendable {
    public struct Match: Codable, Equatable, Sendable {
        public enum Evidence: String, Codable, Sendable { case dialogue, picture }

        public var source: String
        public var evidence: Evidence
        /// The time to add a frame at. Nil for a photo.
        public var seconds: Double?
        public var start: Double?
        public var end: Double?
        public var text: String?
        /// The subtitle file or stream the words came from.
        public var track: String?
        public var score: Double?
        /// Whether a frame from this moment, or this photo, is in the collection.
        public var isPlaced: Bool
    }

    public struct Coverage: Codable, Equatable, Sendable {
        public var source: String
        /// Subtitle files and streams that were read.
        public var tracks: [String]
        /// Seconds between the pictures looked at. Nil when none were.
        public var pictureInterval: Double?
        /// Why part of the file could not be searched.
        public var problems: [String]
    }

    public var matches: [Match]
    public var coverage: [Coverage]
}

public enum CollectionSearch {
    /// Finds spoken words in the films' subtitles, and pictures too when `model` is there. Dialogue comes first, in
    /// the collection's order; pictures follow by how well they match.
    public static func find(_ query: String, in collection: MediaCollection, sources ids: Set<UUID>? = nil,
                            model: SemanticModel? = SemanticModel.fromEnvironment(),
                            store: SemanticIndexStore = SemanticIndexStore()) async throws -> CollectionSearchResult {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw LuttyError.message("Type what to look for.") }
        let sources = collection.sources.filter { ids?.contains($0.id) ?? true }
        let ready = sources.filter { $0.state() == .ready }
        var dialogue: [CollectionSearchResult.Match] = []
        var pictures: [CollectionSearchResult.Match] = []
        var coverage: [CollectionSearchResult.Coverage] = []

        var vector: [Float]?
        var indexed: [String: SemanticIndexStore.StoredItem] = [:]
        if let model, !ready.isEmpty {
            _ = try await SemanticIndexer().index(urls: ready.map(\.url), model: model, store: store)
            vector = try await model.embedQuery(query)
            for item in try store.fetchAll(modelID: model.modelID, modelVersion: model.modelVersion) {
                indexed[item.url.standardizedFileURL.path] = item
            }
        }

        for source in sources {
            try Task.checkCancellation()
            var row = CollectionSearchResult.Coverage(source: source.name, tracks: [], problems: [])
            defer { coverage.append(row) }
            guard ready.contains(where: { $0.id == source.id }) else {
                row.problems.append("The file is missing or changed.")
                continue
            }
            let placements = collection.placements.filter { $0.sourceID == source.id }
            if source.kind == .film {
                for (label, load) in await subtitles(of: source, problems: &row.problems) {
                    do {
                        let document = try await load()
                        row.tracks.append(label)
                        dialogue += try FrameSearch.matches(document.cues, text: query, adjacent: true).map { hit in
                            let start = hit.start ?? hit.time, end = hit.end ?? hit.time
                            return .init(source: source.name, evidence: .dialogue, seconds: hit.time, start: start, end: end,
                                         text: hit.label, track: label, isPlaced: placements.contains {
                                             $0.frame.map { (start...max(start, end)).contains($0.seconds) } ?? false
                                         })
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        row.problems.append("\(label): \(error.localizedDescription)")
                    }
                }
                if row.tracks.isEmpty, row.problems.isEmpty { row.problems.append("No subtitles.") }
            }
            guard let vector else {
                row.problems.append("Pictures were not searched: no search model is installed.")
                continue
            }
            guard let item = indexed[source.url.standardizedFileURL.path] else {
                row.problems.append("Its pictures could not be read.")
                continue
            }
            guard source.kind == .film else {
                let score = SemanticRanking.cosineSimilarity(vector, item.meanEmbedding)
                if score >= SemanticRanking.defaultThreshold {
                    pictures.append(.init(source: source.name, evidence: .picture, score: Double(score), isPlaced: !placements.isEmpty))
                }
                continue
            }
            let interval = zip(item.frames.dropFirst(), item.frames).map { $0.timeSeconds - $1.timeSeconds }.max() ?? 0
            row.pictureInterval = interval
            pictures += best(item.frames.map { ($0.timeSeconds, SemanticRanking.cosineSimilarity(vector, $0.vector)) },
                             apart: interval * 1.5).map { hit in
                .init(source: source.name, evidence: .picture, seconds: hit.time, score: Double(hit.score),
                      isPlaced: placements.contains { $0.frame.map { abs($0.seconds - hit.time) <= interval / 2 } ?? false })
            }
        }
        return CollectionSearchResult(matches: dialogue + pictures.sorted { ($0.score ?? 0) > ($1.score ?? 0) },
                                      coverage: coverage)
    }

    /// The strongest few, one for each stretch, so a long shot is listed once.
    static func best(_ scores: [(time: Double, score: Float)], apart: Double) -> [(time: Double, score: Float)] {
        var chosen: [(time: Double, score: Float)] = []
        for hit in scores.filter({ $0.score >= SemanticRanking.defaultThreshold }).sorted(by: { $0.score > $1.score }) {
            guard chosen.count < 5 else { break }
            if chosen.allSatisfy({ abs($0.time - hit.time) > apart }) { chosen.append(hit) }
        }
        return chosen
    }

    private typealias Subtitles = (label: String, load: () async throws -> FrameSubtitles)

    /// Subtitle files beside the film that share its name, then its own streams. The credit's choice is always read.
    private static func subtitles(of source: CollectionSource, problems: inout [String]) async -> [Subtitles] {
        let film = source.url
        let stem = film.deletingPathExtension().lastPathComponent.lowercased() + "."
        var files = ((try? FileManager.default.contentsOfDirectory(
            at: film.deletingLastPathComponent(), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
            .filter { ["srt", "vtt"].contains($0.pathExtension.lowercased()) && $0.lastPathComponent.lowercased().hasPrefix(stem) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        if let sidecar = source.credit?.sidecar, !files.contains(where: { $0.path == sidecar.path }) { files.insert(sidecar, at: 0) }
        var found: [Subtitles] = files.map { file in (file.lastPathComponent, { try await FrameSearch.load(file) }) }
        do {
            for track in try await FrameSearch.tracks(film) {
                found.append(("Stream \(track.id) (\(track.language))", { try await FrameSearch.load(film, track: track.id) }))
            }
        } catch {
            // Without FFmpeg only the subtitle files can be read.
            if found.isEmpty { problems.append(error.localizedDescription) }
        }
        return found
    }
}

import Foundation
import LuttyCollection
import LuttyCore
import LuttyFoundation

/// What a search found in a collection's own films and photos, and how much of each one it looked at.
public struct CollectionSearchResult: Codable, Equatable, Sendable {
    public struct Match: Codable, Equatable, Sendable {
        public enum Evidence: String, Codable, Sendable { case dialogue, text, picture }

        public var source: String
        /// The file's path, for when two have the same name.
        public var file: String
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
        /// The file's path, for when two have the same name.
        public var file: String
        /// Subtitle files and streams that were read.
        public var tracks: [String]
        /// Seconds between the frames read for on-screen text (0 for a photo or single frame). Nil when none were.
        public var textInterval: Double?
        /// Seconds between the pictures looked at (0 for a photo or single frame). Nil when none were.
        public var pictureInterval: Double?
        /// Why part of the file could not be searched.
        public var problems: [String]
    }

    public var matches: [Match]
    public var coverage: [Coverage]
}

public enum CollectionSearch {
    public enum Progress: Equatable, Sendable {
        /// Everything found in subtitles, which takes a moment. Pictures and on-screen text can take minutes.
        case subtitles(CollectionSearchResult)
        case readingText(current: Int, total: Int)
    }

    /// Finds spoken words in the films' subtitles, words shown in the picture, and pictures too when `model` is there.
    /// Dialogue comes first, then on-screen text in the collection's order; pictures follow by how well they match.
    public static func find(_ query: String, in collection: MediaCollection, sources ids: Set<UUID>? = nil,
                            includeText: Bool = true,
                            model: SemanticModel? = SemanticModel.fromEnvironment(),
                            store: SemanticIndexStore = SemanticIndexStore(),
                            progress: (@Sendable (Progress) -> Void)? = nil) async throws -> CollectionSearchResult {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw LuttyError.message("Type what to look for.") }
        let sources = collection.sources.filter { ids?.contains($0.id) ?? true }
        let ready = sources.filter { $0.state() == .ready }
        let readyIDs = Set(ready.map(\.id))
        var dialogue: [CollectionSearchResult.Match] = []
        var screenText: [CollectionSearchResult.Match] = []
        var pictures: [CollectionSearchResult.Match] = []
        var coverage: [CollectionSearchResult.Coverage] = []
        var textReadIndex = 0

        for source in sources {
            try Task.checkCancellation()
            var row = CollectionSearchResult.Coverage(source: source.name, file: source.path, tracks: [], problems: [])
            defer { coverage.append(row) }
            guard readyIDs.contains(source.id) else {
                row.problems.append("The file is missing or changed.")
                continue
            }
            let placements = collection.placements.filter { $0.sourceID == source.id }
            if source.kind == .film {
                for (label, offset, load) in try await subtitles(of: source, problems: &row.problems) {
                    do {
                        let document = try await load()
                        row.tracks.append(label)
                        dialogue += try FrameSearch.matches(document.cues, text: query, adjacent: true).map { hit in
                            let time = max(0, hit.time + offset)
                            let start = (hit.start ?? hit.time) + offset, end = (hit.end ?? hit.time) + offset
                            return .init(source: source.name, file: source.path, evidence: .dialogue, seconds: time, start: start, end: end,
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
        }
        if !dialogue.isEmpty {
            var soFar = coverage
            for index in soFar.indices where readyIDs.contains(sources[index].id) {
                soFar[index].problems.append("The search was stopped before it read the picture.")
            }
            progress?(.subtitles(CollectionSearchResult(matches: dialogue, coverage: soFar)))
        }

        var vector: [Float]?
        var indexed: [String: SemanticIndexStore.StoredItem] = [:]
        var pictureProblem = "no search model is installed."
        if let model, !ready.isEmpty {
            do {
                _ = try await SemanticIndexer().index(urls: ready.map(\.url), model: model, store: store)
                // By the file as it is now. A replaced film can still have its old pictures saved under the same path.
                let wanted = Dictionary(ready.compactMap { source in
                    (try? SemanticIndexStore.identityHash(for: source.url, modelID: model.modelID, modelVersion: model.modelVersion))
                        .map { ($0, source.path) }
                }, uniquingKeysWith: { first, _ in first })
                for item in try store.fetchAll(modelID: model.modelID, modelVersion: model.modelVersion) {
                    if let path = wanted[item.identityHash] { indexed[path] = item }
                }
                vector = try await model.embedQuery(query)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Subtitles can still be searched.
                pictureProblem = error.localizedDescription
            }
        }

        for (index, source) in sources.enumerated() where readyIDs.contains(source.id) {
            try Task.checkCancellation()
            var row = coverage[index]
            defer { coverage[index] = row }
            let placements = collection.placements.filter { $0.sourceID == source.id }
            if includeText {
                textReadIndex += 1
                progress?(.readingText(current: textReadIndex, total: ready.count))
                do {
                    let document = try await ScreenText.read(source.url, kind: source.kind)
                    // Reading a long film takes minutes, and it may have been replaced meanwhile.
                    guard source.state() == .ready else {
                        row.problems.append("The file changed during the search.")
                        continue
                    }
                    row.textInterval = document.interval
                    for stretch in document.stretches {
                        guard let matchedLine = try ScreenText.firstMatch(in: stretch, query: query) else { continue }
                        let isPlaced: Bool
                        if let start = stretch.start, let end = stretch.end {
                            // Absorb tiny timescale rounding between AVAssetImageGenerator and the saved frame time.
                            let epsilon = 0.002
                            isPlaced = placements.contains {
                                $0.frame.map { (start - epsilon...max(start, end) + epsilon).contains($0.seconds) } ?? false
                            }
                        } else {
                            isPlaced = !placements.isEmpty
                        }
                        screenText.append(.init(
                            source: source.name, file: source.path, evidence: .text,
                            seconds: stretch.start, start: stretch.start, end: stretch.end,
                            text: matchedLine, isPlaced: isPlaced
                        ))
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    row.problems.append("On-screen text could not be read: \(error.localizedDescription)")
                }
            }
            guard let vector else {
                row.problems.append("Pictures were not searched: \(pictureProblem)")
                continue
            }
            guard let item = indexed[source.path] else {
                row.problems.append("Its pictures could not be read.")
                continue
            }
            guard source.kind == .film else {
                row.pictureInterval = 0
                let score = SemanticRanking.cosineSimilarity(vector, item.meanEmbedding)
                if score >= SemanticRanking.defaultThreshold {
                    pictures.append(.init(source: source.name, file: source.path, evidence: .picture, score: Double(score), isPlaced: !placements.isEmpty))
                }
                continue
            }
            let interval = zip(item.frames.dropFirst(), item.frames).map { $0.timeSeconds - $1.timeSeconds }.max() ?? 0
            row.pictureInterval = interval
            pictures += best(item.frames.map { ($0.timeSeconds, SemanticRanking.cosineSimilarity(vector, $0.vector)) },
                             apart: interval * 1.5).map { hit in
                .init(source: source.name, file: source.path, evidence: .picture, seconds: hit.time, score: Double(hit.score),
                      isPlaced: placements.contains { $0.frame.map { abs($0.seconds - hit.time) <= interval / 2 } ?? false })
            }
        }
        return CollectionSearchResult(matches: dialogue + screenText + pictures.sorted { ($0.score ?? 0) > ($1.score ?? 0) },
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

    private typealias Subtitles = (label: String, offset: Double, load: () async throws -> FrameSubtitles)

    /// Subtitle files beside the film that share its name, then its own streams. The credit's choice is always read.
    private static func subtitles(of source: CollectionSource, problems: inout [String]) async throws -> [Subtitles] {
        let film = source.url
        let stem = film.deletingPathExtension().lastPathComponent.lowercased() + "."
        let beside = (try? FileManager.default.contentsOfDirectory(
            at: film.deletingLastPathComponent(), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        // "Film.2.srt" belongs to "Film.2.mov" when there is one, not to "Film.mov".
        let others = beside.filter(MediaFormats.isVideo)
            .map { $0.deletingPathExtension().lastPathComponent.lowercased() + "." }
            .filter { $0.count > stem.count && $0.hasPrefix(stem) }
        var files = beside.filter { file in
            let name = file.lastPathComponent.lowercased()
            return ["srt", "vtt"].contains(file.pathExtension.lowercased()) && name.hasPrefix(stem)
                && !others.contains(where: name.hasPrefix)
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let credit = source.credit
        let credited = credit?.sidecar.map { CanonicalPath.standardized($0.path) }
        if let sidecar = credit?.sidecar, !files.contains(where: { CanonicalPath.standardized($0.path) == credited }) {
            files.insert(sidecar, at: 0)
        }
        // The credit's own subtitles keep the shift they were given to match this film.
        var found: [Subtitles] = files.map { file in
            (file.lastPathComponent, CanonicalPath.standardized(file.path) == credited ? credit?.subtitleOffset ?? 0 : 0,
             { try await FrameSearch.load(file) })
        }
        do {
            for track in try await FrameSearch.tracks(film) {
                found.append(("Stream \(track.id) (\(track.language))", credit?.track == track.id ? credit?.subtitleOffset ?? 0 : 0,
                              { try await FrameSearch.load(film, track: track.id) }))
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Without FFmpeg only the subtitle files can be read.
            problems.append("The film’s own subtitle streams were not searched: \(error.localizedDescription)")
        }
        return found
    }
}

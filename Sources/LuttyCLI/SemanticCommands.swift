import CoreGraphics
import CoreImage
import Foundation
import LuttyCore
import LuttyFoundation
import LuttySemantic

extension WorkspaceOperation {
    private static let scenePrototypesFileName = "StyleScenePrototypes.json"

    mutating func mediaSearch() async throws -> (Any, WorkspaceState?) {
        let query = args[0]
        let mode = try command.choice(
            command["mode"] ?? "hybrid",
            from: ["hybrid", "filename", "semantic"],
            label: "mode"
        )
        let threshold: Float
        if let rawThreshold = command["threshold"] {
            threshold = Float(try command.number(rawThreshold, in: 0...1, label: "threshold"))
        } else {
            threshold = SemanticRanking.defaultThreshold
        }
        let limit = try command.integer(command["limit"] ?? "50", in: 0...10_000, label: "limit")
        let shouldSelect = command["select"] != nil

        if mode != "filename", let model = SemanticModel.fromEnvironment() {
            let store = SemanticIndexStore()
            let workspaceURLs = state.pictures.map { URL(fileURLWithPath: $0) }
            var workspacePathByStandardizedURL: [URL: String] = [:]
            workspacePathByStandardizedURL.reserveCapacity(state.pictures.count)
            for path in state.pictures {
                workspacePathByStandardizedURL[URL(fileURLWithPath: path).standardizedFileURL] = path
            }

            let indexer = SemanticIndexer()
            _ = try await indexer.index(urls: workspaceURLs, model: model, store: store)

            let storedItems = try store.fetchAll(modelID: model.modelID, modelVersion: model.modelVersion)
            let workspaceItems = storedItems.filter {
                workspacePathByStandardizedURL[$0.url.standardizedFileURL] != nil
            }

            var candidates: [SemanticRanking.Candidate] = []
            candidates.reserveCapacity(workspaceItems.reduce(0) { $0 + 1 + $1.frames.count })
            for item in workspaceItems {
                let path = workspacePathByStandardizedURL[item.url.standardizedFileURL] ?? item.url.path
                let itemURL = URL(fileURLWithPath: path)
                for frame in item.frames {
                    candidates.append(
                        SemanticRanking.Candidate(url: itemURL, vector: frame.vector, bestTime: frame.timeSeconds)
                    )
                }
                candidates.append(
                    SemanticRanking.Candidate(url: itemURL, vector: item.meanEmbedding, bestTime: nil)
                )
            }

            let semanticMatches: [SemanticMatch]
            if candidates.isEmpty {
                semanticMatches = []
            } else {
                let queryVector = try await model.embedQuery(query)
                semanticMatches = SemanticRanking.rank(
                    query: queryVector,
                    candidates: candidates,
                    threshold: threshold,
                    limit: mode == "semantic" ? limit : nil
                )
            }

            let finalMatches: [SemanticMatch]
            if mode == "hybrid" {
                let searchFilter = WorkspaceState.Filter(kind: "all", search: query, sort: "name", mark: nil)
                let filenameURLs = state.filtered(using: searchFilter).map { URL(fileURLWithPath: $0) }
                finalMatches = SemanticRanking.mergeHybrid(
                    filenameMatches: filenameURLs,
                    semanticMatches: semanticMatches,
                    limit: limit
                )
            } else {
                finalMatches = semanticMatches
            }

            if shouldSelect {
                state.select(finalMatches.map(\.url.path), extend: false)
            }

            let matchRows: [[String: Any]] = finalMatches.map { match in
                [
                    "file": match.url.path,
                    "source": match.source.rawValue,
                    "score": match.source == .filename ? NSNull() : match.score,
                    "bestTime": match.bestTime.map { $0 as Any } ?? NSNull(),
                ]
            }

            let result: [String: Any] = [
                "query": query,
                "mode": mode,
                "model": model.spaceID,
                "indexedCount": workspaceItems.count,
                "totalCount": state.pictures.count,
                "matches": matchRows,
            ]
            return (result, shouldSelect ? state : nil)
        }

        if mode == "semantic" {
            throw CLIError.failed(
                "E_MODEL_MISSING",
                "Semantic text search is unavailable: no semantic search model is installed or published in the Lutty model manifest. Use --mode filename or --mode hybrid for filename search, or media similar for on-device Apple Vision visual similarity."
            )
        }

        let searchFilter = WorkspaceState.Filter(kind: "all", search: query, sort: "name", mark: nil)
        let matchedFiles = Array(state.filtered(using: searchFilter).prefix(limit))
        if shouldSelect {
            state.select(matchedFiles, extend: false)
        }

        let matches: [[String: Any]] = matchedFiles.map { file in
            [
                "file": file,
                "source": SemanticMatch.Source.filename.rawValue,
                "score": NSNull(),
                "bestTime": NSNull(),
            ]
        }

        var result: [String: Any] = [
            "query": query,
            "mode": mode,
            "model": NSNull(),
            "indexedCount": state.pictures.count,
            "totalCount": state.pictures.count,
            "matches": matches,
        ]
        if mode == "hybrid" {
            result["semantic"] = "unavailable"
        }
        return (result, shouldSelect ? state : nil)
    }

    mutating func mediaSimilar() async throws -> (Any, WorkspaceState?) {
        let backend = try command.choice(
            command["backend"] ?? "auto",
            from: ["auto", "vision", "openclip"],
            label: "backend"
        )
        let limit = try command.integer(command["limit"] ?? "20", in: 0...10_000, label: "limit")

        if backend == "openclip" {
            guard let model = SemanticModel.fromEnvironment() else {
                throw CLIError.failed(
                    "E_MODEL_MISSING",
                    "The OpenCLIP similarity backend is unavailable: no semantic search model is installed or published in the Lutty model manifest. Use --backend auto or --backend vision for on-device Apple Vision visual similarity."
                )
            }

            let anchorPath = WorkspaceState.path(args[0])
            try Self.validateReadableMediaFile(at: anchorPath, label: "Anchor file")
            let anchorURL = URL(fileURLWithPath: anchorPath)

            let anchorVector: [Float]
            do {
                anchorVector = try await Self.embedPoster(at: anchorURL, using: model)
            } catch {
                throw CLIError.failed(
                    "E_MEDIA",
                    "Could not analyze anchor file \(anchorURL.lastPathComponent): \(error.localizedDescription)"
                )
            }

            let anchorCanonical = Self.canonicalURL(anchorURL)
            var filteredCandidates: [URL] = []
            filteredCandidates.reserveCapacity(state.pictures.count)
            var seenCanonical: Set<URL> = [anchorCanonical]
            seenCanonical.reserveCapacity(state.pictures.count + 1)
            for path in state.pictures {
                let url = URL(fileURLWithPath: path)
                let canonical = Self.canonicalURL(url)
                if seenCanonical.insert(canonical).inserted {
                    filteredCandidates.append(url)
                }
            }

            let rankedMatches: [SemanticMatch]
            if limit > 0, !filteredCandidates.isEmpty {
                let workerLimit = 2
                let candidates: [SemanticRanking.Candidate] = await withTaskGroup(of: (URL, [Float]?).self) { group in
                    var nextIndex = 0
                    var collected: [SemanticRanking.Candidate] = []
                    collected.reserveCapacity(filteredCandidates.count)

                    while nextIndex < min(workerLimit, filteredCandidates.count) {
                        let candidateURL = filteredCandidates[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            let vector = try? await Self.embedPoster(at: candidateURL, using: model)
                            return (candidateURL, vector)
                        }
                    }

                    while let (candidateURL, vector) = await group.next() {
                        if let vector, !vector.isEmpty {
                            collected.append(
                                SemanticRanking.Candidate(url: candidateURL, vector: vector, bestTime: nil)
                            )
                        }
                        if nextIndex < filteredCandidates.count {
                            let nextURL = filteredCandidates[nextIndex]
                            nextIndex += 1
                            group.addTask {
                                let nextVector = try? await Self.embedPoster(at: nextURL, using: model)
                                return (nextURL, nextVector)
                            }
                        }
                    }
                    return collected
                }

                rankedMatches = SemanticRanking.rank(
                    query: anchorVector,
                    candidates: candidates,
                    threshold: 0,
                    limit: limit
                )
            } else {
                rankedMatches = []
            }

            let shouldSelect = command["select"] != nil
            if shouldSelect {
                state.select(rankedMatches.map(\.url.path), extend: false)
            }

            let matchRows: [[String: Any]] = rankedMatches.map { match in
                [
                    "file": match.url.path,
                    "source": SemanticMatch.Source.similarity.rawValue,
                    "score": match.score,
                    "bestTime": NSNull(),
                ]
            }
            let result: [String: Any] = [
                "file": anchorPath,
                "backend": SemanticBackend.openCLIP.rawValue,
                "matches": matchRows,
            ]
            return (result, shouldSelect ? state : nil)
        }

        let anchorPath = WorkspaceState.path(args[0])
        try Self.validateReadableMediaFile(at: anchorPath, label: "Anchor file")

        let anchorURL = URL(fileURLWithPath: anchorPath)
        do {
            _ = try await VisionSimilarity.shared.featurePrint(for: anchorURL)
        } catch {
            throw CLIError.failed(
                "E_MEDIA",
                "Could not analyze anchor file \(anchorURL.lastPathComponent): \(error.localizedDescription)"
            )
        }

        let candidateURLs = state.pictures.map { URL(fileURLWithPath: $0) }
        let matches = await VisionSimilarity.shared.findSimilar(
            to: anchorURL,
            among: candidateURLs,
            limit: limit
        )
        let shouldSelect = command["select"] != nil
        if shouldSelect {
            state.select(matches.map(\.url.path), extend: false)
        }

        let matchRows: [[String: Any]] = matches.map { match in
            [
                "file": match.url.path,
                "source": match.source.rawValue,
                "score": match.score,
                "bestTime": match.bestTime.map { $0 as Any } ?? NSNull(),
            ]
        }
        let result: [String: Any] = [
            "file": anchorPath,
            "backend": VisionSimilarity.backend.rawValue,
            "matches": matchRows,
        ]
        return (result, shouldSelect ? state : nil)
    }

    func styleSuggest() async throws -> (Any, WorkspaceState?) {
        let limit = try command.integer(
            command["limit"] ?? "\(StyleSuggestionEngine.defaultLimit)",
            in: 0...100,
            label: "limit"
        )

        guard let model = SemanticModel.fromEnvironment() else {
            throw CLIError.failed(
                "E_MODEL_MISSING",
                "Style suggestions are unavailable: no semantic search model is installed or published in the Lutty model manifest."
            )
        }

        let file = try state.item(command["file"])
        try Self.validateReadableMediaFile(at: file, label: "Media file")
        let targetURL = URL(fileURLWithPath: file)

        let embedding: [Float]
        do {
            embedding = try await Self.embedPoster(at: targetURL, using: model)
        } catch {
            throw CLIError.failed(
                "E_MEDIA",
                "Could not analyze media file \(targetURL.lastPathComponent): \(error.localizedDescription)"
            )
        }

        let prototypesURL = model.modelDirectory.appendingPathComponent(Self.scenePrototypesFileName)
        let prototypes: ScenePrototypeSet?
        var prototypesIsDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: prototypesURL.path, isDirectory: &prototypesIsDirectory) {
            guard !prototypesIsDirectory.boolValue else {
                throw CLIError.failed(
                    "E_MEDIA",
                    "Invalid style scene prototypes at \(prototypesURL.path): expected a JSON file, found a directory."
                )
            }
            do {
                let data = try Data(contentsOf: prototypesURL)
                prototypes = try ScenePrototypeSet(jsonData: data)
            } catch {
                throw CLIError.failed(
                    "E_MEDIA",
                    "Invalid style scene prototypes at \(prototypesURL.path): \(error.localizedDescription)"
                )
            }
        } else {
            prototypes = nil
        }

        let history: [StyleUsageRecord] = []
        let engine = StyleSuggestionEngine()
        let suggestions = engine.suggest(
            for: embedding,
            embeddingSpaceID: model.spaceID,
            prototypes: prototypes,
            history: history,
            availableStyles: StyleSuggestionEngine.availableStockStyles(),
            now: Date().timeIntervalSince1970,
            limit: limit
        )

        let suggestionRows: [[String: Any]] = suggestions.map { item in
            [
                "styleKey": item.styleToken,
                "title": item.title,
                "score": item.score,
                "reason": item.reason,
            ]
        }

        var result: [String: Any] = [
            "file": file,
            "model": model.spaceID,
            "suggestions": suggestionRows,
        ]
        if prototypes == nil && history.isEmpty {
            result["prototypes"] = "missing"
        }
        return (result, nil)
    }

    func mediaIndex() async throws -> (Any, WorkspaceState?) {
        let force = command["force"] != nil
        let statusOnly = command["status"] != nil
        if force && statusOnly {
            throw CLIError.usage("Use either --force or --status, not both.")
        }

        if statusOnly {
            guard let cache = AnalysisCache.shared else {
                return ([
                    "feature": VisionSimilarity.featureID,
                    "backend": VisionSimilarity.backend.rawValue,
                    "workspaceFiles": state.pictures.count,
                    "cachedPrints": 0,
                    "cacheBytes": 0,
                    "cache": "off",
                ], nil)
            }
            do {
                let stats = try cache.stats(feature: VisionSimilarity.featureID)
                return ([
                    "feature": VisionSimilarity.featureID,
                    "backend": VisionSimilarity.backend.rawValue,
                    "workspaceFiles": state.pictures.count,
                    "cachedPrints": stats.entries,
                    "cacheBytes": stats.bytes,
                ], nil)
            } catch {
                throw CLIError.failed("E_ANALYSIS_CACHE", error.localizedDescription)
            }
        }

        let urls = state.pictures.map { URL(fileURLWithPath: $0) }
        let workerLimit = 2
        let (indexed, skipped): (Int, Int) = await withTaskGroup(of: Bool.self) { group in
            var nextIndex = 0
            var indexedCount = 0
            var skippedCount = 0

            while nextIndex < min(workerLimit, urls.count) {
                let url = urls[nextIndex]
                nextIndex += 1
                group.addTask {
                    let data = try? await VisionSimilarity.shared.featurePrint(for: url, forceRefresh: force)
                    return data.map { !$0.isEmpty } ?? false
                }
            }

            while let succeeded = await group.next() {
                if succeeded {
                    indexedCount += 1
                } else {
                    skippedCount += 1
                }
                if nextIndex < urls.count {
                    let url = urls[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let data = try? await VisionSimilarity.shared.featurePrint(for: url, forceRefresh: force)
                        return data.map { !$0.isEmpty } ?? false
                    }
                }
            }
            return (indexedCount, skippedCount)
        }

        return ([
            "indexed": indexed,
            "skipped": skipped,
            "total": urls.count,
        ], nil)
    }

    // MARK: - Private Helpers

    private static func validateReadableMediaFile(at path: String, label: String) throws {
        let source = VirtualCopyKey.sourcePath(of: path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw CLIError.failed("E_MEDIA", "\(label) not found: \(path)")
        }
        guard FileManager.default.isReadableFile(atPath: source) else {
            throw CLIError.failed("E_MEDIA", "\(label) is not readable: \(path)")
        }
    }

    private static func canonicalURL(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    private static func renderToSRGBCGImage(_ ciImage: CIImage) -> CGImage? {
        let extent = ciImage.extent.integral
        guard !extent.isEmpty, !extent.isInfinite else { return nil }
        let aligned = extent.origin == .zero
            ? ciImage
            : ciImage.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let targetBounds = CGRect(origin: .zero, size: extent.size)
        return SharedCIContexts.sRGBNoCache.createCGImage(
            aligned,
            from: targetBounds,
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        )
    }

    private static func embedPoster(at url: URL, using model: SemanticModel) async throws -> [Float] {
        let poster = try await PreviewMedia.poster(from: url, longEdge: SemanticIndexer.defaultLongEdge)
        guard let cgImage = renderToSRGBCGImage(poster.image) else {
            throw LuttyError.message("Could not render preview image for \(url.lastPathComponent).")
        }
        return try await model.embed(image: cgImage)
    }
}

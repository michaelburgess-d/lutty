import Foundation
import LuttyCore

extension WorkspaceOperation {
    mutating func mediaSearch() throws -> (Any, WorkspaceState?) {
        let query = args[0]
        let mode = try command.choice(
            command["mode"] ?? "hybrid",
            from: ["hybrid", "filename", "semantic"],
            label: "mode"
        )
        if let rawThreshold = command["threshold"] {
            _ = try command.number(rawThreshold, in: 0...1, label: "threshold")
        }
        let limit = try command.integer(command["limit"] ?? "50", in: 0...10_000, label: "limit")

        if mode == "semantic" {
            throw CLIError.failed(
                "E_MODEL_MISSING",
                "Semantic text search is unavailable: no semantic search model is installed or published in the Lutty model manifest. Use --mode filename or --mode hybrid for filename search, or media similar for on-device Apple Vision visual similarity."
            )
        }

        let searchFilter = WorkspaceState.Filter(kind: "all", search: query, sort: "name", mark: nil)
        let matchedFiles = Array(state.filtered(using: searchFilter).prefix(limit))
        let shouldSelect = command["select"] != nil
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
            "indexedCount": state.files.count,
            "totalCount": state.files.count,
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
            throw CLIError.failed(
                "E_MODEL_MISSING",
                "The OpenCLIP similarity backend is unavailable: no semantic search model is installed or published in the Lutty model manifest. Use --backend auto or --backend vision for on-device Apple Vision visual similarity."
            )
        }

        let anchorPath = WorkspaceState.path(args[0])
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: anchorPath, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw CLIError.failed("E_MEDIA", "Anchor file not found: \(anchorPath)")
        }
        guard FileManager.default.isReadableFile(atPath: anchorPath) else {
            throw CLIError.failed("E_MEDIA", "Anchor file is not readable: \(anchorPath)")
        }

        let anchorURL = URL(fileURLWithPath: anchorPath)
        do {
            _ = try await VisionSimilarity.shared.featurePrint(for: anchorURL)
        } catch {
            throw CLIError.failed(
                "E_MEDIA",
                "Could not analyze anchor file \(anchorURL.lastPathComponent): \(error.localizedDescription)"
            )
        }

        let candidateURLs = state.files.map { URL(fileURLWithPath: $0) }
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
                    "workspaceFiles": state.files.count,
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
                    "workspaceFiles": state.files.count,
                    "cachedPrints": stats.entries,
                    "cacheBytes": stats.bytes,
                ], nil)
            } catch {
                throw CLIError.failed("E_ANALYSIS_CACHE", error.localizedDescription)
            }
        }

        let urls = state.files.map { URL(fileURLWithPath: $0) }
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
}

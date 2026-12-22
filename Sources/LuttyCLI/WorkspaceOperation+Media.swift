import Foundation
import LuttyCore
import LuttyProject

extension WorkspaceOperation {
    func mediaInfo(_ file: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: file)
        return ["path": file, "name": url.lastPathComponent, "kind": GradeEngine.isVideo(url) ? "video" : "still",
                "selected": state.selected.contains(file), "dropped": state.dropped.contains(file),
                "missing": !FileManager.default.fileExists(atPath: file),
                "input": state.decision(file).input, "edited": state.decisions[file] != nil, "mark": state.mark(for: file).rawValue]
    }

    private func listing(_ filter: WorkspaceState.Filter? = nil) throws -> [String: Any] {
        try listing(files: state.filtered(using: filter))
    }

    private func listing(files: [String]) throws -> [String: Any] {
        ["folder": state.folder.map { $0 as Any } ?? NSNull(), "count": files.count,
         "current": state.current.map { $0 as Any } ?? NSNull(), "items": try files.map(mediaInfo)]
    }

    func mediaList() async throws -> [String: Any] {
        let order: MediaGrouping.Sort
        if let value = command["sort"] {
            let name = try command.choice(value, from: MediaGrouping.Sort.allCases.map(\.rawValue), label: "sort")
            order = MediaGrouping.Sort(rawValue: name) ?? .name
        } else {
            order = MediaGrouping.Sort(rawValue: state.filter.sort) ?? .name
        }
        let groupChoice = try command["group"].map { value in
            try command.choice(value, from: ["day", "event", "place", "camera", "orientation"], label: "group")
        }
        let groupByPlace = groupChoice == "place"
        let grouping = groupChoice.flatMap(MediaGrouping.Mode.init(rawValue:))
        var filter = state.filter
        try filter.update(command, includeSort: false)
        let (metadataFilter, extraFlag) = try mediaListMetadataFilter()
        let savedNames = state.savedPlaceNames
        let searchByPlace = !filter.search.isEmpty && !savedNames.isEmpty
        if metadataFilter.isEmpty, extraFlag == nil, grouping == nil, !groupByPlace, !searchByPlace, order == .name || order == .modified {
            filter.sort = order.rawValue
            return try listing(filter)
        }

        let searchQuery = filter.search
        if searchByPlace {
            filter.search = ""
        }
        filter.sort = "name"
        let files = state.filtered(using: filter).map { URL(fileURLWithPath: $0) }
        let metadata = try await MediaMetadataReader.readCatalog(files)
        var extraFlagAllowedPaths: Set<String>?
        if let extraFlag {
            let stacks: [MediaVersions.Stack]
            if extraFlag == .duplicates {
                // Compute version stacks across all native videos in the workspace (not pre-filtered `files`)
                // so combined filters like `--mark reject --flag duplicate` still see the keeper.
                let allVideos = state.files
                    .map { URL(fileURLWithPath: $0) }
                    .filter { MediaFormats.isVideo($0) && !MediaFormats.isMatroska($0) }
                let missingVideos = allVideos.filter { metadata[$0] == nil }
                var fullVideoCatalog = metadata
                if !missingVideos.isEmpty {
                    let extraMeta = try await MediaMetadataReader.readCatalog(missingVideos)
                    fullVideoCatalog.merge(extraMeta) { current, _ in current }
                }
                let candidates = MediaVersions.candidates(fullVideoCatalog)
                // Respect cached confirmation results without decoding any media.
                stacks = MediaVersionLocator.cachedConfirmations(for: candidates, strategy: .auto, cache: .shared)
            } else {
                stacks = []
            }
            let cullAnalyses: [URL: CullAnalysis]
            if extraFlag == .accidental {
                let analyzer = CullAnalyzer(cache: AnalysisCache.shared)
                cullAnalyses = try await analyzer.analyzeBatch(
                    files,
                    force: false,
                    inputProfileForURL: CullCommands.inputProfileResolver(for: files, state: state)
                )
            } else {
                cullAnalyses = [:]
            }
            let flagged = MediaVersions.flaggedURLs(
                in: files,
                catalog: metadata,
                stacks: stacks,
                cullAnalyses: cullAnalyses,
                category: extraFlag
            )
            extraFlagAllowedPaths = Set(flagged.map(MediaVersions.normalizedPath))
        }
        let needsMoments = order == .score || order == .interest || order == .moments || metadataFilter.moments != nil
        let needsCull = order == .score || order == .burst
        var cachedCullAnalyses: [URL: CullAnalysis] = [:]
        var cullMembership: [URL: CullGroup] = [:]
        if needsCull, !files.isEmpty {
            state.seedCameraLogTags()
            struct CullLookup {
                let key: AnalysisCacheKey
                let featurePrintKey: AnalysisCacheKey?
            }
            var lookups: [URL: CullLookup] = [:]
            var keysToFetch: [AnalysisCacheKey] = []
            for file in files {
                let standardized = file.standardizedFileURL
                guard let fp = SourceFingerprint(standardized) else { continue }
                let explicit = CullCommands.explicitInputProfile(for: file, in: state)
                let profile = await CullAnalyzer.resolvedInputProfile(for: file, inherited: explicit)
                if let key = CullAnalyzer.cacheKey(for: fp, inputProfile: profile) {
                    let fpKey = CullAnalyzer.featurePrintCacheKey(for: fp, inputProfile: profile)
                    lookups[file] = CullLookup(key: key, featurePrintKey: fpKey)
                    keysToFetch.append(key)
                    if let fpKey { keysToFetch.append(fpKey) }
                }
            }
            if !keysToFetch.isEmpty,
               let cache = AnalysisCache.shared,
               let snapshot = try? cache.get(keysToFetch, touchLRU: false) {
                let decoder = JSONDecoder()
                for file in files {
                    guard let lookup = lookups[file],
                          let data = snapshot.hits[lookup.key],
                          let decoded = try? decoder.decode(CullAnalysis.self, from: data),
                          decoded.version == CullAnalysis.currentVersion,
                          !decoded.analysisFailed else {
                        continue
                    }
                    if decoded.featurePrintData == nil,
                       let fpKey = lookup.featurePrintKey,
                       let fpData = snapshot.hits[fpKey] {
                        cachedCullAnalyses[file] = CullAnalysis(
                            version: decoded.version,
                            aestheticsScore: decoded.aestheticsScore,
                            isUtility: decoded.isUtility,
                            sharpnessScore: decoded.sharpnessScore,
                            faceSharpnessScore: decoded.faceSharpnessScore,
                            isBlurry: decoded.isBlurry,
                            clippedHighlights: decoded.clippedHighlights,
                            crushedShadows: decoded.crushedShadows,
                            meanLuminance: decoded.meanLuminance,
                            isOverexposed: decoded.isOverexposed,
                            isUnderexposed: decoded.isUnderexposed,
                            faces: decoded.faces,
                            compositeScore: decoded.compositeScore,
                            featurePrintData: fpData,
                            captureDate: decoded.captureDate,
                            analysisFailed: decoded.analysisFailed,
                            failureReason: decoded.failureReason,
                            anyChannelClippedHighlights: decoded.anyChannelClippedHighlights,
                            achromaticClippedHighlights: decoded.achromaticClippedHighlights,
                            faceMedianLuminance: decoded.faceMedianLuminance,
                            faceClippedHighlights: decoded.faceClippedHighlights
                        )
                    } else {
                        cachedCullAnalyses[file] = decoded
                    }
                }
            }
            if order == .burst, cachedCullAnalyses.count >= 2 {
                let analyzedURLs = files.filter { cachedCullAnalyses[$0] != nil }
                let burstGroups = CullGrouper.group(urls: analyzedURLs, analyses: cachedCullAnalyses, sensitivity: .normal)
                cullMembership = CullBrowsing.membership(burstGroups)
            }
        }
        let items = files.map { file in
            let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let interest: ClipInterest?
            if needsMoments {
                let committed = state.moments(for: file.path)
                if GradeEngine.isVideo(file) {
                    let decision = state.decision(file.path)
                    let cached = MomentAnalyzer.cachedResult(
                        for: file,
                        committed: committed,
                        timeline: decision.timeline ?? TimelineEdits(),
                        inputProfile: InputProfile(rawValue: decision.input),
                        cache: .shared
                    )
                    if let cached {
                        interest = cached.interest
                    } else {
                        let active = committed.moments.filter { $0.state != .dismissed }
                        interest = active.isEmpty ? nil : ClipInterest.summarize(moments: active)
                    }
                } else {
                    interest = nil
                }
            } else {
                interest = nil
            }
            let cullScore = cachedCullAnalyses[file].map { Double($0.compositeScore) }
            let group = cullMembership[file]
            let burstGroupID = group.map(CullBrowsing.groupKey)
            let burstRank = group.flatMap { $0.members.firstIndex(of: file) }
            return MediaGrouping.Item(
                url: file,
                modificationDate: modified,
                metadata: metadata[file],
                interest: interest,
                cullScore: cullScore,
                burstGroupID: burstGroupID,
                burstRank: burstRank
            )
        }.filter { item in
            guard metadataFilter.matches(item) else { return false }
            if let extraFlagAllowedPaths, !extraFlagAllowedPaths.contains(MediaVersions.normalizedPath(item.url)) {
                return false
            }
            guard searchByPlace else { return true }
            if item.url.lastPathComponent.localizedCaseInsensitiveContains(searchQuery) { return true }
            return MediaPlaces.Coordinate(item.metadata)
                .flatMap { savedNames.nearestName(for: $0) }?
                .localizedCaseInsensitiveContains(searchQuery) == true
        }
        if groupByPlace {
            let placeGroups = MediaGrouping.placeGroups(items, sortedBy: order)
            var listing = try listing(files: placeGroups.flatMap { $0.items.map(\.url.path) })
            listing["groups"] = try placeGroups.map { group -> [String: Any] in
                let title = group.center.map {
                    savedNames.nearestName(for: $0) ?? MediaPlaces.coordinateFallback($0)
                } ?? MediaPlaces.noLocationTitle
                var entry: [String: Any] = [
                    "title": title,
                    "count": group.count,
                    "seconds": group.seconds,
                    "items": try group.items.map { try mediaInfo($0.url.path) },
                ]
                if let center = group.center {
                    entry["key"] = center.storageKey
                    entry["latitude"] = center.latitude
                    entry["longitude"] = center.longitude
                }
                return entry
            }
            return listing
        }
        if let grouping {
            let groups = MediaGrouping.group(items, by: grouping, sortedBy: order, fallbackTimeZone: .current)
            var listing = try listing(files: groups.flatMap { $0.items.map(\.url.path) })
            listing["groups"] = try groups.map { group -> [String: Any] in
                ["title": groupTitle(group.key), "count": group.count, "seconds": group.seconds,
                 "items": try group.items.map { try mediaInfo($0.url.path) }]
            }
            return listing
        }
        return try listing(files: MediaGrouping.sort(items, by: order).map(\.url.path))
    }

    private func mediaListMetadataFilter() throws -> (MediaGrouping.Filter, MediaVersions.FlaggedCategory?) {
        let orientation = try command["orientation"].map { value in
            guard let orientation = MediaMetadata.Orientation(rawValue: value) else {
                throw CLIError.usage("orientation must be one of landscape, portrait, square.")
            }
            return orientation
        }
        var metadataFlag: MediaMetadata.Flag?
        var extraFlag: MediaVersions.FlaggedCategory?
        if let value = command["flag"] {
            switch value {
            case "too-short": metadataFlag = .tooShort
            case "duplicate": extraFlag = .duplicates
            case "accidental": extraFlag = .accidental
            default:
                throw CLIError.usage("flag must be one of too-short, duplicate, accidental.")
            }
        }
        func durationBound(_ option: String) throws -> Double? {
            guard let value = command[option] else { return nil }
            guard let seconds = Double(value) else {
                throw CLIError.usage("--\(option) must be a number of seconds.")
            }
            return seconds
        }

        let momentsFilter = try command["moments"].map { value -> MediaGrouping.MomentFilter in
            guard let parsed = MediaGrouping.MomentFilter(rawValue: value) else {
                throw CLIError.usage("moments must be one of has-moments, no-moments, not-analyzed.")
            }
            return parsed
        }
        let minimum = try durationBound("min-seconds")
        let maximum = try durationBound("max-seconds")
        do {
            let filter = try MediaGrouping.Filter(orientation: orientation, minSeconds: minimum, maxSeconds: maximum,
                                                  hasAudio: command["has-audio"] != nil, hdr: command["hdr"] != nil,
                                                  hasLocation: command["has-location"] != nil, flag: metadataFlag,
                                                  moments: momentsFilter)
            return (filter, extraFlag)
        } catch {
            throw CLIError.usage(error.localizedDescription)
        }
    }

    private func groupTitle(_ key: MediaGrouping.Group.Key) -> String {
        switch key {
        case .all: "All"
        case .undated: "Undated"
        case .day(let day): String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
        case .event(let first): "From \(first.lastPathComponent)"
        case .camera(let make, let model):
            make == nil && model == nil ? "Unknown camera" : [make, model].compactMap { $0 }.joined(separator: " ")
        case .orientation(let value): value?.rawValue.capitalized ?? "Unknown orientation"
        }
    }

    mutating func changeMedia() async throws -> (Any, WorkspaceState?) {
        switch id {
        case "media open": try state.open(args[0], recursive: command["recursive"] != nil)
        case "media add", "media drop": try state.add(args, drop: id == "media drop")
        case "media filter": try state.filter.update(command)
        case "media select": try state.select(args.map { try state.item($0) }, extend: command["extend"] != nil)
        case "media move":
            let direction = try command.choice(args[0], from: ["previous", "next"], label: "direction")
            let files = state.filtered()
            guard !files.isEmpty else { throw CLIError.failed("E_MEDIA", "The filter contains no media.") }
            let current = state.current.flatMap { files.firstIndex(of: $0) }
            let index = current.map { min(files.count - 1, max(0, $0 + (direction == "next" ? 1 : -1))) } ?? 0
            state.select([files[index]], extend: command["extend"] != nil)
        default: break
        }
        // New media lists the input the app would open it with.
        if ["media open", "media add", "media drop"].contains(id) { await state.refreshCameraLogTags() }
        if id == "media open", let folder = state.folder, state.folderDefaults?[folder]?.enhance == true {
            // Files from elsewhere stay in the workspace, but this is the folder's setting.
            let folderFiles = state.files.filter { LibraryPathKey.isDescendant(filePath: $0, ofFolderPath: folder) }
            let (_, updated) = try await runEnhance(folderFiles, steps: EnhanceStep.defaultSteps, unedited: true, dryRun: false)
            if let updated { state = updated }
        }
        return (try listing(), state)
    }

    /// Selects the media paths to analyse unlocked after `media open`, `media add`, or `media drop` commits.
    static func folderAnalysisCandidates(
        command: Invocation,
        before: WorkspaceState,
        after: WorkspaceState
    ) -> [String] {
        let id = command.command.id
        guard ["media open", "media add", "media drop"].contains(id),
              let folder = after.folder,
              after.folderDefaults?[folder]?.analyzeOnOpen == true else {
            return []
        }
        let folderPrefix = folder.hasSuffix("/") ? folder : folder + "/"
        let canonicalFolder = URL(fileURLWithPath: folder).resolvingSymlinksInPath().standardizedFileURL.path
        let canonicalPrefix = canonicalFolder.hasSuffix("/") ? canonicalFolder : canonicalFolder + "/"
        func isInOpenFolder(_ path: String) -> Bool {
            if path.hasPrefix(folderPrefix) { return true }
            let canonicalPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
            return canonicalPath.hasPrefix(canonicalPrefix)
        }

        let droppedDirectory = id == "media drop" && command.arguments.contains { arg in
            let url = URL(fileURLWithPath: WorkspaceState.path(arg))
            return (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        if id == "media open" || droppedDirectory {
            return after.files.filter(isInOpenFolder)
        }
        let previousFiles = Set(before.files)
        return after.files.filter { !previousFiles.contains($0) && isInOpenFolder($0) }
    }
}

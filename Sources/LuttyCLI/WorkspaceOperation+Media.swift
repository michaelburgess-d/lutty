import Foundation
import LuttyCore
import LuttyProject

extension WorkspaceOperation {
    func mediaInfo(_ file: String) throws -> [String: Any] {
        mediaInfo([file])[0]
    }

    private func mediaInfo(_ file: String, selected: Bool, dropped: Bool, cameraStars: Int, pair: String?) -> [String: Any] {
        let url = URL(filePath: file, directoryHint: .notDirectory)
        let decision = state.decisions[file]
        return ["path": file, "name": url.itemName, "kind": GradeEngine.isVideo(url) ? "video" : "still",
                "selected": selected, "dropped": dropped,
                "missing": !FileManager.default.fileExists(atPath: url.mediaFile.path),
                "input": decision?.input ?? AdditionalCommands.defaultInput(file, state: state), "edited": decision != nil,
                "mark": state.mark(for: file).rawValue,
                "stars": state.mark(for: file).stars(camera: cameraStars), "cameraStars": cameraStars,
                "pair": pair.map { $0 as Any } ?? NSNull()]
    }

    private func listing(_ filter: WorkspaceState.Filter? = nil) throws -> [String: Any] {
        try listing(files: state.filtered(using: filter))
    }

    private func listing(files: [String]) throws -> [String: Any] {
        listing(items: mediaInfo(files))
    }

    private func listing(items: [[String: Any]]) -> [String: Any] {
        ["folder": state.folder.map { $0 as Any } ?? NSNull(), "count": items.count,
         "current": state.current.map { $0 as Any } ?? NSNull(), "items": items]
    }

    private func mediaInfo(_ files: [String]) -> [[String: Any]] {
        let (selected, dropped) = (Set(state.selected), Set(state.dropped))
        let (pairs, stars) = (state.picturePairs, state.cameraStars)
        return files.map { file in
            mediaInfo(file, selected: selected.contains(file), dropped: dropped.contains(file), cameraStars: stars[file] ?? 0,
                      pair: pairs.mate(of: WorkspaceState.url(file))?.path)
        }
    }

    /// The listing of grouped files with each group's own items, which are the same entries.
    private func listing(groups: [[MediaGrouping.Item]]) -> (listing: [String: Any], groups: [[[String: Any]]]) {
        let items = mediaInfo(groups.flatMap { $0.map(\.url.path) })
        var start = 0
        let grouped = groups.map { group -> [[String: Any]] in
            defer { start += group.count }
            return Array(items[start..<(start + group.count)])
        }
        return (listing(items: items), grouped)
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
        // Stars, names and dates are known without reading every file's metadata.
        let onlyStars = try metadataFilter == MediaGrouping.Filter(minStars: metadataFilter.minStars)
        let needsMetadata = !onlyStars || extraFlag != nil || grouping != nil || groupByPlace || searchByPlace
            || ![.name, .modified, .stars].contains(order)
        let metadata = needsMetadata ? try await MediaMetadataReader.readCatalog(files) : [:]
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
                        cachedCullAnalyses[file] = decoded.withFeaturePrintData(fpData)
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
        let cameraStars = state.cameraStars
        var momentSignals: [URL: MomentSignalBundle] = [:]
        if needsMoments {
            let videos = files.filter { GradeEngine.isVideo($0) }
            let clips = videos.map { (url: $0, inputProfile: InputProfile(rawValue: state.decision($0.path).input)) }
            // An unreadable cache counts as no results, as it does for one clip.
            try? MomentAnalyzer.visitCachedSignals(for: clips) { index, signals in momentSignals[videos[index]] = signals }
        }
        let items = files.map { file in
            let modified = try? file.mediaFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let interest: ClipInterest?
            if needsMoments {
                let committed = state.moments(for: file.path)
                if GradeEngine.isVideo(file) {
                    let decision = state.decision(file.path)
                    let cached = momentSignals[file].map {
                        MomentAnalyzer.cachedResult(signals: $0, for: file, committed: committed,
                                                    timeline: decision.timeline ?? TimelineEdits())
                    }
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
                burstRank: burstRank,
                stars: state.mark(for: file.path).stars(camera: cameraStars[file.path] ?? 0),
                cameraClocks: state.resolvedCameraClocks
            )
        }.filter { item in
            guard metadataFilter.matches(item) else { return false }
            if let extraFlagAllowedPaths, !extraFlagAllowedPaths.contains(MediaVersions.normalizedPath(item.url)) {
                return false
            }
            guard searchByPlace else { return true }
            if item.url.itemName.localizedCaseInsensitiveContains(searchQuery) { return true }
            return MediaPlaces.Coordinate(item.metadata)
                .flatMap { savedNames.nearestName(for: $0) }?
                .localizedCaseInsensitiveContains(searchQuery) == true
        }
        if groupByPlace {
            let placeGroups = MediaGrouping.placeGroups(items, sortedBy: order)
            let listed = listing(groups: placeGroups.map(\.items))
            var response = listed.listing
            response["groups"] = zip(placeGroups, listed.groups).map { group, items -> [String: Any] in
                let title = group.center.map {
                    savedNames.nearestName(for: $0) ?? MediaPlaces.coordinateFallback($0)
                } ?? MediaPlaces.noLocationTitle
                var entry: [String: Any] = [
                    "title": title,
                    "count": group.count,
                    "seconds": group.seconds,
                    "items": items,
                ]
                if let center = group.center {
                    entry["key"] = center.storageKey
                    entry["latitude"] = center.latitude
                    entry["longitude"] = center.longitude
                }
                return entry
            }
            return response
        }
        if let grouping {
            let groups = MediaGrouping.group(items, by: grouping, sortedBy: order, fallbackTimeZone: .current)
            let listed = listing(groups: groups.map(\.items))
            var response = listed.listing
            response["groups"] = zip(groups, listed.groups).map { group, items -> [String: Any] in
                ["title": groupTitle(group.key), "count": group.count, "seconds": group.seconds, "items": items]
            }
            return response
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
        let minStars = try command["min-stars"].map { try command.integer($0, in: 1...5, label: "min-stars") }
        let minimum = try durationBound("min-seconds")
        let maximum = try durationBound("max-seconds")
        do {
            let filter = try MediaGrouping.Filter(orientation: orientation, minSeconds: minimum, maxSeconds: maximum,
                                                  hasAudio: command["has-audio"] != nil, hdr: command["hdr"] != nil,
                                                  hasLocation: command["has-location"] != nil, flag: metadataFlag,
                                                  moments: momentsFilter, minStars: minStars)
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
        case "media select":
            let clears = command["clear"] != nil
            guard clears == args.isEmpty, !(clears && command["extend"] != nil) else {
                throw CLIError.usage("Name the files to select, or use --clear by itself.")
            }
            if clears {
                // The current file stays, as it does in the app.
                state.selected = []
            } else {
                try state.select(state.items(args), extend: command["extend"] != nil)
            }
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
        if ["media open", "media add", "media drop"].contains(id) {
            await state.refreshCameraLogTags()
            await state.readNewCameraFacts()
        }
        if id == "media open", let folder = state.folder, state.folderDefaults?[folder]?.enhance == true {
            // Files from elsewhere stay in the workspace, but this is the folder's setting.
            let folderFiles = state.pictures.filter { LibraryPathKey.isDescendant(filePath: $0, ofFolderPath: folder) }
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
            return after.pictures.filter(isInOpenFolder)
        }
        let previousFiles = Set(before.files)
        return after.pictures.filter { !previousFiles.contains($0) && isInOpenFolder($0) }
    }
}

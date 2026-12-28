import Foundation
import LuttyCore
import LuttyFoundation

enum CullCommands {
    /// Resolves any explicit per-file or folder-default `InputProfile` from `WorkspaceState`,
    /// returning `nil` when none is explicitly set so container camera-log tags run first.
    static func explicitInputProfile(for url: URL, in state: WorkspaceState) -> InputProfile? {
        let path = url.standardizedFileURL.path
        if let raw = state.decisions[path]?.input {
            return InputProfile(rawValue: raw)
        }
        if let raw = state.inheritedDefaults?[path]?.input {
            return InputProfile(rawValue: raw)
        }
        if let raw = state.folderDefaults?[state.folder ?? ""]?.input {
            return InputProfile(rawValue: raw)
        }
        return nil
    }

    static func inputProfileResolver(for urls: [URL], state: WorkspaceState) -> @Sendable (URL) -> InputProfile? {
        state.seedCameraLogTags()
        var overrides: [URL: InputProfile] = [:]
        for url in urls {
            if let explicit = explicitInputProfile(for: url, in: state) {
                overrides[url] = explicit
                overrides[url.standardizedFileURL] = explicit
            }
        }
        let snapshot = overrides
        return { url in
            snapshot[url] ?? snapshot[url.standardizedFileURL]
        }
    }

    /// Warms `AnalysisCache` on an unlocked workspace snapshot before taking `WorkspaceLock`
    /// for mutating cull commands (`auto-pick`, `suggest`, and `reject-flagged`).
    static func warmCache(_ command: Invocation, state: WorkspaceState) async throws {
        if command.command.id == "media cull auto-pick" || command.command.id == "media cull suggest" {
            _ = try parseSensitivity(command["sensitivity"])
        }
        if command.command.id == "media cull suggest" {
            _ = try parseSuggestCount(command)
        }
        let urls = state.pictures.map { URL(fileURLWithPath: $0) }
        guard !urls.isEmpty else { return }
        let analyzer = CullAnalyzer(cache: AnalysisCache.shared)
        _ = try await analyzer.analyzeBatch(
            urls,
            force: false,
            inputProfileForURL: inputProfileResolver(for: urls, state: state)
        )
    }

    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        switch command.command.id {
        case "media cull analyze":
            return (try await analyze(command, state: state), nil)
        case "media cull list":
            return (try await list(command, state: state), nil)
        case "media cull brackets":
            return (try await brackets(state), nil)
        case "media cull develop":
            let selected = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
            let output = URL(fileURLWithPath: WorkspaceState.path(command.arguments[1]))
            guard ["tiff", "tif", "heic"].contains(output.pathExtension.lowercased()) else {
                throw CLIError.usage("Choose a new .tiff or .heic file.")
            }
            try Render.requireNewFile(output)
            do {
                let options = try burstOptions(command)
                let result = try await BurstDelivery.save(for: selected, in: rawURLs(state), to: output,
                                                          recipe: options.recipe, reference: options.reference,
                                                          portrait: options.portrait)
                let receipt: [String: Any] = [
                    "output": output.path, "mode": result.mode, "reference": result.reference.path,
                    "inputs": result.inputs.map(\.path), "orientation": result.orientation,
                    "offsets": result.offsets.map { [$0.x, $0.y] }, "shutterSeconds": result.shutterSeconds,
                    "width": result.width, "height": result.height,
                ]
                return (receipt, nil)
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as CLIError {
                throw error
            } catch {
                throw CLIError.failed("E_MEDIA", error.localizedDescription)
            }
        case "media cull proof":
            return (try await bracketProof(command, state: state), nil)
        case "media cull groups":
            return (try await groups(command, state: state), nil)
        case "media cull auto-pick":
            return try await autoPick(command, state: state)
        case "media cull suggest":
            return try await suggest(command, state: state)
        case "media cull reject-flagged":
            return try await rejectFlagged(command, state: state)
        default:
            throw CLIError.usage(command.command.usage)
        }
    }

    // MARK: - Subcommands

    private static func analyze(_ command: Invocation, state: WorkspaceState) async throws -> [String: Any] {
        let scopeName = try command.choice(
            command["scope"] ?? "all",
            from: ["all", "filtered", "selection"],
            label: "scope"
        )
        let force = command["force"] != nil
        let files = try state.scope(scopeName)
        let urls = files.map { URL(fileURLWithPath: $0) }
        let analyzer = CullAnalyzer(cache: AnalysisCache.shared)
        let analyses = try await analyzer.analyzeBatch(
            urls,
            force: force,
            inputProfileForURL: inputProfileResolver(for: urls, state: state)
        )
        let burstGroups = CullGrouper.group(urls: urls, analyses: analyses, sensitivity: .normal, cameraStars: ratings(urls, state))
        let groupMap = groupLookup(from: burstGroups)

        let items: [[String: Any]] = urls.map { url in
            let analysis = analyses[url] ?? .failed(reason: "Analysis unavailable.")
            let membership = groupMap[url]
            return describeItem(
                file: url.path,
                analysis: analysis,
                mark: state.mark(for: url.path),
                groupID: membership?.groupID,
                isBest: membership?.isBest,
                includeGroupFields: true
            )
        }
        let failedCount = urls.reduce(0) { $0 + ((analyses[$1]?.analysisFailed ?? true) ? 1 : 0) }
        let flaggedCount = urls.reduce(0) { count, url in
            guard let analysis = analyses[url], !analysis.analysisFailed else { return count }
            return count + (analysis.issues.isEmpty ? 0 : 1)
        }
        return [
            "aestheticsAvailable": CullScoring.isAestheticsAvailable,
            "scope": scopeName,
            "force": force,
            "analyzedCount": urls.count - failedCount,
            "failedCount": failedCount,
            "groupCount": burstGroups.count,
            "flaggedCount": flaggedCount,
            "items": items,
        ]
    }

    private static func list(_ command: Invocation, state: WorkspaceState) async throws -> [String: Any] {
        let filterName = try command.choice(
            command["filter"] ?? "all",
            from: ["review"] + CullFilter.allCases.map(\.rawValue),
            label: "filter"
        )
        let filter = CullFilter(name: filterName) ?? .all
        let sortName = try command.choice(
            command["sort"] ?? "pile",
            from: ["pile", "quality", "group", "name"],
            label: "sort"
        )

        // The order Media shows them in, which the piles build on.
        let order = WorkspaceState.Filter(kind: "all", search: "", sort: state.filter.sort, mark: nil)
        let urls = state.filtered(using: order).map { URL(fileURLWithPath: $0) }
        let analyzer = CullAnalyzer(cache: AnalysisCache.shared)
        let analyses = try await analyzer.analyzeBatch(
            urls,
            force: false,
            inputProfileForURL: inputProfileResolver(for: urls, state: state)
        )
        let burstGroups = CullGrouper.group(urls: urls, analyses: analyses, sensitivity: .normal, cameraStars: ratings(urls, state))
        let groupMap = groupLookup(from: burstGroups)
        let rows = CullBrowsing.rows(filter, of: candidates(urls, analyses: analyses, groups: burstGroups, state: state),
                                     analyses: analyses, membership: CullBrowsing.membership(burstGroups))
        let members = Dictionary(rows.map { ($0.id, $0.members.map(\.path)) }) { first, _ in first }

        // In the pile's own order a burst is one entry. The other orders list every picture by itself.
        let sorted = sortName == "pile" ? rows.map(\.id) : rows.flatMap(\.members).sorted { lhs, rhs in
            let scoreA = analyses[lhs]?.compositeScore ?? -1
            let scoreB = analyses[rhs]?.compositeScore ?? -1
            switch sortName {
            case "quality":
                if scoreA != scoreB { return scoreA > scoreB }
                return compareNames(lhs, rhs)
            case "group":
                let grpA = groupMap[lhs]
                let grpB = groupMap[rhs]
                switch (grpA, grpB) {
                case let (a?, b?):
                    if a.groupOrder != b.groupOrder { return a.groupOrder < b.groupOrder }
                    if a.memberOrder != b.memberOrder { return a.memberOrder < b.memberOrder }
                    return compareNames(lhs, rhs)
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    if scoreA != scoreB { return scoreA > scoreB }
                    return compareNames(lhs, rhs)
                }
            default:
                return compareNames(lhs, rhs)
            }
        }

        let stars = state.cameraStars
        let items: [[String: Any]] = sorted.map { url in
            let analysis = analyses[url] ?? .failed(reason: "Analysis unavailable.")
            let membership = groupMap[url]
            let mark = state.mark(for: url.path)
            var item = describeItem(
                file: url.path,
                analysis: analysis,
                mark: mark,
                groupID: membership?.groupID,
                isBest: membership?.isBest,
                includeGroupFields: true
            )
            item["stars"] = mark.stars(camera: stars[url.path] ?? 0)
            if sortName == "pile" { item["members"] = members[url] ?? [url.path] }
            return item
        }
        return [
            "aestheticsAvailable": CullScoring.isAestheticsAvailable,
            "filter": filterName,
            "sort": sortName,
            "count": items.count,
            "items": items,
        ]
    }

    private static func rawURLs(_ state: WorkspaceState) -> [URL] {
        state.files.filter { !VirtualCopyKey.isCopy($0) && $0.lowercased().hasSuffix(".arw") }
            .map { URL(fileURLWithPath: $0) }
    }

    private static func burstOptions(_ command: Invocation) throws
        -> (recipe: RawBurstRecipe?, reference: URL?, portrait: Bool?) {
        func file(_ path: String) -> URL { URL(fileURLWithPath: WorkspaceState.path(path)) }
        let portrait = try command["portrait"].map {
            try command.choice($0, from: ["on", "off"], label: "portrait") == "on"
        }
        return (try command["recipe"].map { try RawBurstRecipe.load(from: file($0)) },
                command["reference"].map(file), portrait)
    }

    private static func bracketProof(_ command: Invocation, state: WorkspaceState) async throws -> [String: Any] {
        let selected = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        let output = URL(fileURLWithPath: WorkspaceState.path(command.arguments[1]))
        guard output.pathExtension.lowercased() == "png" else {
            throw CLIError.usage("Choose a new .png path for the comparison.")
        }
        try Render.requireNewFile(output)
        let proof: RawBurstProof.Result
        do {
            let options = try burstOptions(command)
            proof = try await RawBurstProof.make(for: selected, in: rawURLs(state), recipe: options.recipe,
                                                 reference: options.reference, portrait: options.portrait,
                                                 enhanced: command["enhanced"] != nil)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as CLIError {
            throw error
        } catch {
            throw CLIError.failed("E_MEDIA", error.localizedDescription)
        }
        try Task.checkCancellation()
        let folder = try ExportStaging(beside: output)
        defer { folder.finish() }
        let staging = folder.url.appending(path: "proof.png")
        try folder.requireUnused(staging)
        try proof.png.write(to: staging, options: .withoutOverwriting)
        try folder.recordWritten(staging)
        try Task.checkCancellation()
        let recipeURL = command["save-recipe"].map { URL(fileURLWithPath: WorkspaceState.path($0)) }
        if let recipeURL {
            try Render.requireNewFile(recipeURL)
            try proof.recipe.save(to: recipeURL)
        }
        try Render.withNewOutput(output) { try folder.publish(staging, to: output) }
        func alignment(_ match: BracketProof.Registration) -> [String: Any] {
            ["dx": match.dx, "dy": match.dy, "confidence": match.confidence, "measuredRatio": match.measuredRatio]
        }
        var result: [String: Any] = [
            "output": output.path, "left": command["enhanced"] == nil ? "reference" : "enhanced", "right": "merged",
            "mode": proof.mode, "reference": proof.reference.path, "motionPixels": proof.motionPixels,
            "inputs": proof.inputs.map { ["file": $0.url.path, "shutterSeconds": $0.shutterSeconds] as [String: Any] },
        ]
        if let recipeURL { result["recipe"] = recipeURL.path }
        if let hdr = proof.hdr {
            result["short"] = alignment(hdr.short)
            result["long"] = alignment(hdr.long)
            result["recoveredPixels"] = hdr.recovered
            result["clippedPixels"] = hdr.clipped
        }
        return result
    }

    private static func brackets(_ state: WorkspaceState) async throws -> [String: Any] {
        let urls = rawURLs(state)
        let groups = try await RawBurstProof.groups(in: urls)
        func frame(_ source: SonyExposureBracket.Frame) -> [String: Any] {
            ["file": source.url.path, "shutterSeconds": source.shutterSeconds]
        }
        return [
            "arwCount": urls.count,
            "nightBursts": groups.night.map { $0.map(frame) },
            "cleanBursts": groups.clean.map { $0.map(frame) },
            "brackets": groups.hdr.map {
                ["short": frame($0.short), "reference": frame($0.reference), "long": frame($0.long)]
            },
        ]
    }

    private static func ratings(_ urls: [URL], _ state: WorkspaceState) -> [URL: Int] {
        let stars = state.cameraStars
        return Dictionary(urls.map { ($0, stars[$0.path] ?? 0) }) { first, _ in first }
    }

    private static func groups(_ command: Invocation, state: WorkspaceState) async throws -> [String: Any] {
        let sensitivity = try parseSensitivity(command["sensitivity"])
        let urls = state.pictures.map { URL(fileURLWithPath: $0) }
        let analyzer = CullAnalyzer(cache: AnalysisCache.shared)
        let analyses = try await analyzer.analyzeBatch(
            urls,
            force: false,
            inputProfileForURL: inputProfileResolver(for: urls, state: state)
        )
        let burstGroups = CullGrouper.group(urls: urls, analyses: analyses, sensitivity: sensitivity, cameraStars: ratings(urls, state))

        let groupEntries: [[String: Any]] = burstGroups.map { group in
            let members: [[String: Any]] = group.members.map { url in
                let analysis = analyses[url] ?? .failed(reason: "Analysis unavailable.")
                return describeItem(
                    file: url.path,
                    analysis: analysis,
                    mark: state.mark(for: url.path),
                    groupID: nil,
                    isBest: nil,
                    includeGroupFields: false
                )
            }
            return [
                "id": group.id,
                "best": group.bestURL.path,
                "captureOrder": BestMoment.captureOrder(group, analyses: analyses).map(\.path),
                "reason": BestMoment.reason(analyses[group.bestURL] ?? .failed(), stars: state.cameraStars[group.bestURL.path] ?? 0),
                "members": members,
            ]
        }

        return [
            "aestheticsAvailable": CullScoring.isAestheticsAvailable,
            "sensitivity": sensitivity.rawValue,
            "groupCount": burstGroups.count,
            "groups": groupEntries,
        ]
    }

    private static func autoPick(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let sensitivity = try parseSensitivity(command["sensitivity"])
        let overwrite = command["overwrite"] != nil
        let dryRun = command["dry-run"] != nil

        let urls = state.pictures.map { URL(fileURLWithPath: $0) }
        let analyzer = CullAnalyzer(cache: AnalysisCache.shared)
        // Reads from AnalysisCache warmed before locking; only analyzes items that became uncached or changed.
        let analyses = try await analyzer.analyzeBatch(
            urls,
            force: false,
            inputProfileForURL: inputProfileResolver(for: urls, state: state)
        )
        let burstGroups = CullGrouper.group(urls: urls, analyses: analyses, sensitivity: sensitivity, cameraStars: ratings(urls, state))

        let changes: [URL: MediaMark]
        if let path = command["keep"] {
            guard !overwrite else { throw CLIError.usage("Choose --keep FILE or --overwrite.") }
            let url = URL(fileURLWithPath: WorkspaceState.path(path))
            guard let group = burstGroups.first(where: { $0.members.contains(url) }) else {
                throw CLIError.usage("Choose a frame listed by media cull groups.")
            }
            changes = BestMoment.keep(url, in: group) { state.mark(for: $0.path) }
        } else {
            changes = CullActions.autoPickChanges(candidates(urls, analyses: analyses, groups: burstGroups, state: state),
                                                   overwrite: overwrite)
        }

        let sortedChanges = changes.keys.sorted { $0.path < $1.path }
        let changeEntries: [[String: Any]] = sortedChanges.compactMap { url in
            guard let after = changes[url] else { return nil }
            return [
                "file": url.path,
                "before": state.mark(for: url.path).rawValue,
                "after": after.rawValue,
            ]
        }

        let result: [String: Any] = [
            "aestheticsAvailable": CullScoring.isAestheticsAvailable,
            "sensitivity": sensitivity.rawValue,
            "overwrite": overwrite,
            "dryRun": dryRun,
            "groupCount": burstGroups.count,
            "pickCount": changes.values.count { $0 == .pick },
            "clearedCount": changes.values.count { $0 == .unmarked },
            "changedCount": changes.count,
            "changes": changeEntries,
        ]

        guard !dryRun, !changes.isEmpty else {
            return (result, nil)
        }
        var updated = state
        for mark in MediaMark.allCases {
            updated.setMark(mark, files: sortedChanges.filter { changes[$0] == mark }.map(\.path))
        }
        return (result, updated)
    }

    private static func suggest(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let count = try parseSuggestCount(command)
        let sensitivity = try parseSensitivity(command["sensitivity"])
        let dryRun = command["dry-run"] != nil

        let urls = state.pictures.map { URL(fileURLWithPath: $0) }
        let analyzer = CullAnalyzer(cache: AnalysisCache.shared)
        // Reads from AnalysisCache warmed before locking; only analyzes items that became uncached or changed.
        let analyses = try await analyzer.analyzeBatch(
            urls,
            force: false,
            inputProfileForURL: inputProfileResolver(for: urls, state: state)
        )
        let burstGroups = CullGrouper.group(urls: urls, analyses: analyses, sensitivity: sensitivity, cameraStars: ratings(urls, state))
        let photoCandidates = candidates(urls, analyses: analyses, groups: burstGroups, state: state)
        let existingPickCount = photoCandidates.count { $0.mark == .pick && MediaFormats.isStill($0.id) }
        let changes = CullActions.suggestChanges(photoCandidates, analyses: analyses, count: count)

        let sortedChanges = changes.keys.sorted { $0.path < $1.path }
        let changeEntries: [[String: Any]] = sortedChanges.compactMap { url in
            guard let after = changes[url] else { return nil }
            return [
                "file": url.path,
                "before": state.mark(for: url.path).rawValue,
                "after": after.rawValue,
            ]
        }

        let result: [String: Any] = [
            "aestheticsAvailable": CullScoring.isAestheticsAvailable,
            "count": count,
            "sensitivity": sensitivity.rawValue,
            "dryRun": dryRun,
            "groupCount": burstGroups.count,
            "existingPickCount": existingPickCount,
            "pickCount": changes.count,
            "changedCount": changes.count,
            "totalPickCount": existingPickCount + changes.count,
            "changes": changeEntries,
        ]

        guard !dryRun, !changes.isEmpty else {
            return (result, nil)
        }
        var updated = state
        updated.setMark(.pick, files: sortedChanges.map(\.path))
        return (result, updated)
    }

    private static func rejectFlagged(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let overwrite = command["overwrite"] != nil
        let dryRun = command["dry-run"] != nil

        var selectedIssues: Set<CullIssue> = []
        if command["blurry"] != nil { selectedIssues.insert(.blurry) }
        if command["utility"] != nil { selectedIssues.insert(.utility) }
        if command["eyes-closed"] != nil { selectedIssues.insert(.eyesClosed) }
        if command["exposure"] != nil {
            selectedIssues.insert(.overexposed)
            selectedIssues.insert(.underexposed)
        }
        if selectedIssues.isEmpty {
            selectedIssues = CullActions.defaultRejectIssues
        }

        let urls = state.pictures.map { URL(fileURLWithPath: $0) }
        let analyzer = CullAnalyzer(cache: AnalysisCache.shared)
        // Reads from AnalysisCache warmed before locking; only analyzes items that became uncached or changed.
        let analyses = try await analyzer.analyzeBatch(
            urls,
            force: false,
            inputProfileForURL: inputProfileResolver(for: urls, state: state)
        )

        let previewCount = CullActions.rejectFlaggedCount(
            urls: urls,
            analyses: analyses,
            issues: selectedIssues,
            existingMarks: { state.mark(for: $0.path) },
            overwrite: overwrite
        )
        let changes = CullActions.rejectFlaggedChanges(
            urls: urls,
            analyses: analyses,
            issues: selectedIssues,
            existingMarks: { state.mark(for: $0.path) },
            overwrite: overwrite
        )

        let sortedChanges = changes.keys.sorted { $0.path < $1.path }
        let changeEntries: [[String: Any]] = sortedChanges.compactMap { url in
            guard let after = changes[url] else { return nil }
            let matched = (analyses[url]?.issues ?? []).filter { selectedIssues.contains($0) }.map(\.rawValue)
            return [
                "file": url.path,
                "before": state.mark(for: url.path).rawValue,
                "after": after.rawValue,
                "matchedIssues": matched,
            ]
        }

        let orderedIssueNames = CullIssue.allCases.filter { selectedIssues.contains($0) }.map(\.rawValue)
        let result: [String: Any] = [
            "aestheticsAvailable": CullScoring.isAestheticsAvailable,
            "issues": orderedIssueNames,
            "overwrite": overwrite,
            "dryRun": dryRun,
            "changedCount": previewCount,
            "changes": changeEntries,
        ]

        guard !dryRun, !changes.isEmpty else {
            return (result, nil)
        }
        var updated = state
        for mark in MediaMark.allCases {
            updated.setMark(mark, files: sortedChanges.filter { changes[$0] == mark }.map(\.path))
        }
        return (result, updated)
    }

    // MARK: - Formatting & Helpers

    /// What the shared order of the piles needs to know about `urls`.
    private static func candidates(_ urls: [URL], analyses: [URL: CullAnalysis], groups: [CullGroup],
                                   state: WorkspaceState) -> [PickCandidate<URL>] {
        let stars = state.cameraStars
        return CullBrowsing.candidates(urls, analyses: analyses, bursts: CullBrowsing.burstKeys(groups),
                                       stars: { stars[$0.path] ?? 0 }, mark: { state.mark(for: $0.path) })
    }

    private struct GroupMembership {
        let groupID: String
        let groupOrder: Int
        let memberOrder: Int
        let isBest: Bool
    }

    private static func groupLookup(from groups: [CullGroup]) -> [URL: GroupMembership] {
        var map: [URL: GroupMembership] = [:]
        for (groupIdx, group) in groups.enumerated() {
            for (memberIdx, url) in group.members.enumerated() {
                map[url] = GroupMembership(
                    groupID: group.id,
                    groupOrder: groupIdx,
                    memberOrder: memberIdx,
                    isBest: url == group.bestURL
                )
            }
        }
        return map
    }

    private static func parseSuggestCount(_ command: Invocation) throws -> Int {
        guard let raw = command["count"] else { return CullActions.defaultSuggestCount }
        return try command.integer(raw, in: 1...50, label: "count")
    }

    private static func parseSensitivity(_ raw: String?) throws -> CullSensitivity {
        let value = try raw.map { candidate -> String in
            guard CullSensitivity(rawValue: candidate) != nil else {
                throw CLIError.usage("sensitivity must be one of tight, normal, loose.")
            }
            return candidate
        } ?? CullSensitivity.normal.rawValue
        return CullSensitivity(rawValue: value) ?? .normal
    }

    private static func compareNames(_ lhs: URL, _ rhs: URL) -> Bool {
        let order = lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent)
        return order == .orderedSame ? lhs.path < rhs.path : order == .orderedAscending
    }

    private static func finiteNumber(_ value: Float) -> Double {
        value.isFinite ? Double(value) : 0.0
    }

    private static func describeItem(
        file: String,
        analysis: CullAnalysis,
        mark: MediaMark,
        groupID: String?,
        isBest: Bool?,
        includeGroupFields: Bool
    ) -> [String: Any] {
        var item: [String: Any] = [
            "file": file,
            "mark": mark.rawValue,
            "compositeScore": finiteNumber(analysis.compositeScore),
            "aestheticsScore": analysis.aestheticsScore.map { finiteNumber($0) as Any } ?? NSNull(),
            "isUtility": analysis.isUtility.map { $0 as Any } ?? NSNull(),
            "sharpnessScore": finiteNumber(analysis.sharpnessScore),
            "eyesClosed": analysis.eyesClosed,
            "issues": analysis.issues.map(\.rawValue),
        ]
        if let faceSharpness = analysis.faceSharpnessScore {
            item["faceSharpnessScore"] = finiteNumber(faceSharpness)
        }
        if analysis.analysisFailed {
            item["analysisFailed"] = true
            if let reason = analysis.failureReason {
                item["failureReason"] = reason
            }
        }
        if includeGroupFields {
            item["group"] = groupID.map { $0 as Any } ?? NSNull()
            item["isBest"] = isBest ?? false
        }
        return item
    }
}

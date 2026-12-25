import AVFoundation
import CoreMedia
import Foundation
import LuttyCore

enum MediaVersionsCommands {
    /// Returns true when the command performs no workspace mutation (plain listing, `--confirm`, or any `--dry-run`).
    static func isReadOnly(_ command: Invocation) -> Bool {
        command["dry-run"] != nil
            || (command["reject-duplicates"] == nil && command["record-trim-moments"] == nil)
    }

    private static func validateOptions(_ command: Invocation) throws {
        if command["reject-duplicates"] != nil && command["record-trim-moments"] != nil {
            throw CLIError.usage("Use either --reject-duplicates or --record-trim-moments, not both.")
        }
    }

    /// Warms metadata and version-confirmation caches unlocked before taking `WorkspaceLock`
    /// for mutating `media versions` runs (`--reject-duplicates` or `--record-trim-moments`).
    static func warmCache(_ command: Invocation, state: WorkspaceState) async throws {
        try validateOptions(command)
        let files = versionableVideoURLs(in: state)
        guard !files.isEmpty else { return }
        let catalog = try await MediaMetadataReader.readCatalog(files, cache: .shared)
        let candidates = MediaVersions.candidates(catalog)
        guard !candidates.isEmpty else { return }
        _ = try await MediaVersionLocator.confirm(candidates, strategy: .auto, cache: .shared)
    }

    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        try validateOptions(command)

        let dryRun = command["dry-run"] != nil
        let rejectDuplicates = command["reject-duplicates"] != nil
        let recordTrimMoments = command["record-trim-moments"] != nil
        let shouldConfirm = command["confirm"] != nil || rejectDuplicates || recordTrimMoments
        let overwrite = command["overwrite"] != nil
        let readOnly = isReadOnly(command)

        let files = versionableVideoURLs(in: state)
        // Lock-free inspections and `--dry-run` write zero cache/workspace/lock bytes (`cache: nil`).
        let cache: AnalysisCache? = readOnly ? nil : .shared
        let catalog = try await MediaMetadataReader.readCatalog(files, cache: cache)
        let candidates = MediaVersions.candidates(catalog)
        let stacks = shouldConfirm
            ? try await MediaVersionLocator.confirm(candidates, strategy: .auto, cache: cache)
            : candidates

        if rejectDuplicates {
            return try applyRejectDuplicates(
                stacks: stacks,
                state: state,
                overwrite: overwrite,
                dryRun: dryRun
            )
        }

        if recordTrimMoments {
            return try await applyRecordTrimMoments(
                stacks: stacks,
                catalog: catalog,
                state: state,
                dryRun: dryRun
            )
        }

        return (["stacks": try json(stacks)], nil)
    }

    private static func versionableVideoURLs(in state: WorkspaceState) -> [URL] {
        state.files.map { URL(fileURLWithPath: $0) }
            .filter { MediaFormats.isVideo($0) && !MediaFormats.isMatroska($0) }
    }

    private static func applyRejectDuplicates(
        stacks: [MediaVersions.Stack],
        state: WorkspaceState,
        overwrite: Bool,
        dryRun: Bool
    ) throws -> (Any, WorkspaceState?) {
        var changesByPath: [String: MediaMark] = [:]
        for stack in stacks {
            for member in stack.members where member.isConfirmedDuplicate {
                let path = member.url.path
                let before = state.mark(for: path)
                guard before != .reject, overwrite || before == .unmarked else { continue }
                changesByPath[path] = .reject
            }
        }

        let sortedPaths = changesByPath.keys.sorted()
        let changeEntries: [[String: Any]] = sortedPaths.compactMap { path in
            guard let after = changesByPath[path] else { return nil }
            return [
                "file": path,
                "before": state.mark(for: path).rawValue,
                "after": after.rawValue,
            ]
        }

        let result: [String: Any] = [
            "stacks": try json(stacks),
            "dryRun": dryRun,
            "overwrite": overwrite,
            "changedCount": changeEntries.count,
            "changes": changeEntries,
        ]

        guard !dryRun, !sortedPaths.isEmpty else {
            return (result, nil)
        }
        var updated = state
        updated.setMark(.reject, files: sortedPaths)
        return (result, updated)
    }

    private static func applyRecordTrimMoments(
        stacks: [MediaVersions.Stack],
        catalog: [URL: MediaMetadata],
        state: WorkspaceState,
        dryRun: Bool
    ) async throws -> (Any, WorkspaceState?) {
        var updated = state
        var addedMoments: [[String: Any]] = []
        var anyChanged = false

        for stack in stacks {
            let trims = stack.members.filter { $0.isConfirmedTrim && $0.range?.isValid == true }
            guard !trims.isEmpty else { continue }
            let keeperURL = stack.keeperURL
            let keeperPath = keeperURL.path
            guard let keeperDuration = await resolvedDuration(for: keeperURL, catalog: catalog) else { continue }

            var moments = updated.moments(for: keeperPath)
            var keeperChanged = false

            for member in trims {
                guard let candidate = try MediaVersions.trimMoment(for: member, keeperDuration: keeperDuration),
                      !MediaVersions.hasMatchingTrimMoment(candidate, in: moments) else { continue }
                try moments.upsert(candidate)
                keeperChanged = true
                var entry: [String: Any] = [
                    "keeper": keeperPath,
                    "member": member.url.path,
                    "id": candidate.id.uuidString,
                    "sourceStart": candidate.sourceStart.seconds,
                    "sourceEnd": candidate.sourceEnd.seconds,
                ]
                if let label = candidate.label { entry["label"] = label }
                addedMoments.append(entry)
            }

            if keeperChanged {
                updated.setMoments(moments, for: keeperPath)
                anyChanged = true
            }
        }

        let result: [String: Any] = [
            "stacks": try json(stacks),
            "dryRun": dryRun,
            "addedMomentsCount": addedMoments.count,
            "addedMoments": addedMoments,
        ]

        guard !dryRun, anyChanged else {
            return (result, nil)
        }
        return (result, updated)
    }

    private static func resolvedDuration(for url: URL, catalog: [URL: MediaMetadata]) async -> CMTime? {
        if let seconds = catalog[url]?.duration ?? catalog[url.standardizedFileURL]?.duration,
           seconds.isFinite, seconds > 0 {
            return CMTime(seconds: seconds, preferredTimescale: 600)
        }
        let asset = AVURLAsset(url: url.mediaFile)
        if let loaded = try? await asset.load(.duration), loaded.isNumeric, loaded > .zero {
            return loaded
        }
        return nil
    }
}

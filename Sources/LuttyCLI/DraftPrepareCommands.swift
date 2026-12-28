import Darwin
import Foundation
import LuttyCamera
import LuttyCore
import LuttyFoundation
import LuttyProject

/// Implements `lutty-cli draft prepare`: prepares at most one draft from a camera card, iPhone, Apple Photos, or
/// folder, using the shared arrival record and cross-process lock.
enum DraftPrepareCommands {
    static let commands: [Command] = [
        .init(
            "draft prepare [--from card|iphone|photos|FOLDER] [--card VOLUME] [--shoot] [--with iphone|photos|FOLDER] [--offset SECONDS] [--reel] [--limit N] [--look LOOK] [--target NAME] [--dry-run] [--list] [--forget ID]",
            0...0, values: ["with", "offset", "from", "card", "limit", "look", "target", "forget"], flags: ["dry-run", "list", "shoot", "reel"], nameWords: 2
        ),
    ]

    static func run(_ command: Invocation) async throws -> Any {
        do {
            if command["list"] != nil { return try listHandled(command) }
            if let forgetID = command["forget"] { return try forgetItem(forgetID, command: command) }
            return try await prepare(command)
        } catch let error as CLIError { throw error }
        catch let error as ArrivalDraftError {
            switch error {
            case .droneNotSupported: throw CLIError.failed("E_CARD", error.localizedDescription)
            case .simulatedStopAfterDraft: throw CLIError.failed("E_OPERATION", error.localizedDescription)
            }
        } catch let error as PhotosError { throw PhotosCommands.failure(error) }
        catch let error as CameraError { throw CameraCommands.failure(error) }
        catch { throw ProjectWorkspaceBridge.mapProjectError(error) }
    }

    private static func listHandled(_ command: Invocation) throws -> [String: Any] {
        if let extra = ["shoot", "with", "offset", "reel", "from", "card", "limit", "look", "target", "forget"].first(where: { command[$0] != nil }) {
            throw CLIError.usage("--list cannot be combined with --\(extra).")
        }
        let store = ArrivalDraftStore.standard
        let snapshot = store.snapshot()
        let formatter = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let rows: [[String: Any]] = snapshot.items.map { item in
            [
                "id": item.id, "source": item.source.rawValue, "sourceKey": item.sourceKey,
                "outcome": item.outcome.rawValue, "draftID": item.draftID?.uuidString ?? NSNull(),
                "updatedAt": formatter.format(item.updatedAt),
            ]
        }
        let failures: [[String: Any]] = snapshot.sourceFailures.values
            .sorted { $0.updatedAt > $1.updatedAt }
            .map { f in
                [
                    "source": f.source.rawValue, "sourceKey": f.sourceKey,
                    "consecutiveFailures": f.consecutiveFailures, "lastReason": f.lastReason,
                    "reportedNotice": f.reportedNotice, "updatedAt": formatter.format(f.updatedAt),
                ]
            }
        return ["recordFile": store.file.path, "count": rows.count, "items": rows, "failures": failures]
    }

    private static func forgetItem(_ rawID: String, command: Invocation) throws -> [String: Any] {
        if let extra = ["shoot", "with", "offset", "reel", "from", "card", "limit", "look", "target", "list"].first(where: { command[$0] != nil }) {
            throw CLIError.usage("--forget cannot be combined with --\(extra).")
        }
        let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { throw CLIError.usage("--forget takes a non-empty item ID.") }
        let store = ArrivalDraftStore.standard
        if command["dry-run"] != nil {
            return ["action": "forget", "id": id, "found": store.snapshot().items.contains(where: { $0.id == id }), "dryRun": true]
        }
        return ["action": "forget", "id": id, "forgotten": try store.forget(id)]
    }

    private static func prepare(_ command: Invocation) async throws -> [String: Any] {
        guard let rawFrom = command["from"]?.trimmingCharacters(in: .whitespacesAndNewlines), !rawFrom.isEmpty else {
            throw CLIError.usage("Provide --from card|iphone|photos|FOLDER, --list, or --forget ID.")
        }
        let dryRun = command["dry-run"] != nil
        let limit = try command["limit"].map {
            try command.integer($0, in: 1...ArrivalDraftPlanner.maximumPhotosPerDraft, label: "limit")
        } ?? ArrivalDraftPlanner.maximumPhotosPerDraft

        let explicitLook = command["look"]
        let lookChoice = ArrivalDraftMaker.resolveLook(explicit: explicitLook)
        if explicitLook != nil, case .missing(let reason) = lookChoice { throw CLIError.failed("E_LOOK", reason) }

        let explicitTarget = command["target"]
        let targetChoice = ArrivalDraftMaker.resolveTarget(explicit: explicitTarget)
        if explicitTarget != nil, case .missing(let reason) = targetChoice { throw CLIError.usage(reason) }

        let store = ArrivalDraftStore.standard, now = Date()
        let resolved = try await resolveSource(rawFrom, command: command, store: store, dryRun: dryRun)
        let offset = try command["offset"].map { try command.integer($0, in: -86400...86400, label: "offset") }
        var additional: [ArrivalInput] = []
        if let other = command["with"] {
            guard !other.isEmpty, other.lowercased() != "card" else { throw CLIError.usage("Use --from card for a card.") }
            let second = try await resolveSource(other, command: command, store: store, dryRun: dryRun, secondary: true)
            guard second.sourceKey != resolved.sourceKey else { throw CLIError.usage("Choose two different sources.") }
            additional.append(ArrivalInput(kind: second.kind, key: second.sourceKey, offsetSeconds: offset ?? 0, scan: second.makeRoll))
        } else if offset != nil { throw CLIError.usage("--offset adjusts the source specified by --with.") }
        let reel = command["reel"] != nil
        let draftsDirectory = ProjectDraftStore.draftsDirectory()
        let projectsDirectory = ProjectDraftStore.defaultProjectsDirectory()
        let marksStore = RollMarkStore.standard
        let savedMarks = await marksStore.all()

        let result = try await ArrivalDraftRunner.prepare(
            source: resolved.kind, sourceKey: resolved.sourceKey, store: store,
            history: RollHistoryStore.standard, marks: marksStore, limit: limit,
            dryRun: dryRun, now: now,
            canOpenFile: { GradeEngine.isStill($0) || GradeEngine.isVideo($0) },
            describeError: { plainFailureReason($0, source: resolved.kind) },
            wholeShoot: command["shoot"] != nil || reel, additional: additional, makeRoll: resolved.makeRoll,
            draftExists: {
                ArrivalDraftMaker.projectExists(id: $0, draftsDirectory: draftsDirectory, projectsDirectory: projectsDirectory)
            },
            createDraft: { request in
                let starredPaths = Set(zip(request.items, request.files).compactMap { item, url -> String? in
                    MediaMark(chosen: savedMarks[item.id], cameraStars: item.rating) == .pick
                        ? LibraryPathKey.normalizedFilePath(url.standardizedFileURL.path) : nil
                })
                let prepared = try await ArrivalDraftMaker.createDraft(
                    sourceTitle: request.sourceTitles.count > 1 ? "Mixed shoot" : request.source.title,
                    sourcePhrase: request.sourceTitles.count > 1 ? request.sourceTitles.joined(separator: " and ") : request.source.phrase,
                    media: request.files, starredPaths: starredPaths,
                    companions: request.companions, offsets: request.offsets, ratings: request.items.map(\.rating),
                    suggestionLimit: request.reason == .shoot ? request.suggestionLimit : nil, reel: reel,
                    fiveStarOnly: request.reason == .fiveStars, skippedIncompleteCount: request.skippedGrowingCount,
                    projectID: request.projectID, look: lookChoice, target: targetChoice, now: request.now,
                    draftsDirectory: draftsDirectory
                )
                return ArrivalCreatedDraft(
                    projectID: prepared.projectID, name: prepared.name, packageURL: prepared.packageURL,
                    asked: prepared.asked, decided: prepared.decided, ready: prepared.ready,
                    look: prepared.look, target: prepared.target, missing: prepared.missing
                )
            }
        )
        return formatResult(result, look: lookChoice, target: targetChoice)
    }

    /// Plain-word reason matching `FailureText.cameraReason` in the app so shared failure banners never show system text.
    private static func plainFailureReason(_ error: any Error, source: ArrivalSourceKind) -> String {
        if case .refused(let step, _) = error as? CameraError { return "The camera refused \(step)." }
        return FailureText.loggedReason(for: error, doing: "prepare a draft from \(source.phrase)")
    }

    private struct ResolvedSource {
        var kind: ArrivalSourceKind
        var sourceKey: String
        var makeRoll: @Sendable () async throws -> ArrivalRollScan
    }

    private static func resolveSource(
        _ rawFrom: String, command: Invocation, store: ArrivalDraftStore, dryRun: Bool, secondary: Bool = false
    ) async throws -> ResolvedSource {
        let lowered = rawFrom.lowercased()
        if !secondary, lowered != "card", command["card"] != nil {
            throw CLIError.usage("--card can only be used with --from card.")
        }
        switch lowered {
        case "card":
            let volume = try await resolveCardVolume(command)
            if ArrivalDraftPlanner.looksLikeDroneCard(volume) { throw ArrivalDraftError.droneNotSupported }
            return ResolvedSource(
                kind: .card, sourceKey: ArrivalDraftPlanner.cardSourceKey(for: volume),
                makeRoll: { ArrivalRollScan(roll: VolumeRoll(volume: volume)) }
            )
        case "iphone":
            return ResolvedSource(
                kind: .iphone, sourceKey: "iphone",
                makeRoll: { ArrivalRollScan(roll: try await PhotosCommands.roll(.iphone)) }
            )
        case "photos":
            let savedSince = store.photoSince("photos")
            return ResolvedSource(
                kind: .photos, sourceKey: "photos",
                makeRoll: {
                    let sources = CameraHardware.current.photos
                    if dryRun {
                        guard sources.access().canRead else { throw PhotosError.notAllowed }
                        return ArrivalRollScan(roll: sources.photos(.init(limit: 500, sinceDate: savedSince)))
                    }
                    if sources.access() == .notAsked {
                        _ = try await PhotosCommands.roll(.photos, limit: 1, kind: .photo)
                    }
                    guard sources.access().canRead else { throw PhotosError.notAllowed }
                    return ArrivalRollScan(roll: sources.photos(.init(limit: 500, sinceDate: savedSince)))
                }
            )
        default:
            let folderURL = URL(fileURLWithPath: WorkspaceState.path(rawFrom), isDirectory: true).standardizedFileURL
            guard let info = FileStatIdentity.stat(at: folderURL) else {
                throw CLIError.failed("E_IO", "Folder ‘\(rawFrom)’ was not found.")
            }
            if (info.mode & S_IFMT) == S_IFLNK {
                throw CLIError.failed("E_IO", "Symbolic links are not supported as a watch folder.")
            }
            guard (info.mode & S_IFMT) == S_IFDIR else {
                throw CLIError.usage("‘\(rawFrom)’ is not a folder. Use card, iphone, photos, or a folder path.")
            }
            return ResolvedSource(
                kind: .folder, sourceKey: ArrivalDraftPlanner.folderSourceKey(for: folderURL),
                makeRoll: {
                    let roll = try await FolderArrivalRoll.scan(folder: folderURL)
                    return ArrivalRollScan(roll: roll, growingCount: roll.growingFiles.count)
                }
            )
        }
    }

    private static func resolveCardVolume(_ command: Invocation) async throws -> URL {
        if let path = command["card"] {
            let volume = URL(fileURLWithPath: WorkspaceState.path(path), isDirectory: true).standardizedFileURL
            guard let info = FileStatIdentity.stat(at: volume), (info.mode & S_IFMT) == S_IFDIR else {
                throw CLIError.failed("E_CARD", "\(path) is not a mounted card.")
            }
            return volume
        }
        let found = await CameraHardware.current.watcher.found(within: .seconds(3), grace: .milliseconds(200))
        let cards = found.flatMap(\.link.storageVolumes)
        guard !cards.isEmpty else {
            throw CLIError.failed("E_CARD", "No camera card is mounted. Insert a card or pass --card VOLUME.")
        }
        guard cards.count == 1 else {
            throw CLIError.usage("Several cards are mounted. Choose one with --card VOLUME.")
        }
        return cards[0]
    }

    private static func formatResult(
        _ result: ArrivalPrepareResult, look: ArrivalLookChoice, target: ArrivalTargetChoice
    ) -> [String: Any] {
        var payload: [String: Any] = [
            "source": result.source.rawValue, "sourceKey": result.sourceKey,
            "dryRun": result.dryRun, "created": result.created, "reason": result.plan.reason.rawValue,
            "chosen": result.plan.chosen.map { ["id": $0.id, "name": $0.name, "taken": $0.taken.description, "rating": $0.rating, "kind": $0.kind.rawValue] as [String: Any] },
            "passedOver": result.plan.passedOver.map(\.id),
            "look": look.cliName ?? NSNull(), "target": target.rawName ?? NSNull(),
        ]
        if result.plan.skippedGrowingCount > 0 { payload["growingCount"] = result.plan.skippedGrowingCount }
        if !result.reconciledDraftIDs.isEmpty { payload["reconciledDraftIDs"] = result.reconciledDraftIDs.map(\.uuidString) }

        if let draft = result.draft {
            payload["ready"] = draft.ready; payload["missing"] = draft.missing
            payload["asked"] = draft.asked; payload["decided"] = draft.decided
            payload["draft"] = [
                "id": draft.projectID.uuidString, "name": draft.name, "path": draft.packageURL.path,
                "asked": draft.asked, "decided": draft.decided, "ready": draft.ready,
            ] as [String: Any]
        } else if result.dryRun, !result.plan.chosen.isEmpty {
            let desc = ArrivalDraftMaker.describe(
                sourcePhrase: result.source.phrase, photoCount: result.plan.chosen.count,
                fiveStarOnly: result.plan.reason == .fiveStars, look: look, target: target,
                skippedIncompleteCount: result.plan.skippedGrowingCount, shoot: result.plan.reason == .shoot
            )
            payload["ready"] = desc.ready; payload["missing"] = desc.missing
            payload["asked"] = desc.asked
            payload["decided"] = result.plan.reason == .shoot
                ? "Would copy \(result.plan.chosen.count) captures. Picks and edits are calculated during preparation."
                : desc.decided
        } else {
            payload["ready"] = false; payload["missing"] = [String]()
            payload["message"] = result.plan.emptyMessage(for: result.source)
        }
        return payload
    }
}

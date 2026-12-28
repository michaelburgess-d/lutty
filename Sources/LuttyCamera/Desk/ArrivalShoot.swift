import Foundation
import LuttyFoundation

public struct ArrivalInput: Sendable {
    let kind: ArrivalSourceKind
    let key: String
    let since: Date?
    let offsetSeconds: Int
    let scan: @Sendable () async throws -> ArrivalRollScan

    public init(kind: ArrivalSourceKind, key: String, since: Date? = nil, offsetSeconds: Int = 0,
                scan: @escaping @Sendable () async throws -> ArrivalRollScan) {
        self.kind = kind
        self.key = key
        self.since = since
        self.offsetSeconds = offsetSeconds
        self.scan = scan
    }
}

extension ArrivalDraftRunner {
    private struct Capture {
        let item: RollItem
        let roll: any CameraRoll
        let time: Double
        let offset: Int
    }

    /// Keep alternatives in the project. Only the number of suggestions is limited.
    static func prepareShoot(
        _ inputs: [ArrivalInput], store: ArrivalDraftStore, history: any RollHistory, marks: any RollMarks,
        limit: Int, cutoff: CameraClock?, ignoreGrowing: Bool, dryRun: Bool, now: Date,
        canOpenFile: @escaping @Sendable (URL) -> Bool,
        draftExists: @escaping @Sendable (UUID) async -> Bool,
        createDraft: @escaping @Sendable (ArrivalDraftRequest) async throws -> ArrivalCreatedDraft
    ) async throws -> ArrivalPrepareResult {
        @Sendable func run() async throws -> ArrivalPrepareResult {
            let reconciled: [UUID] = dryRun ? [] : try await store.reconcilePending(draftExists: draftExists, now: now)
            let snapshot = store.snapshot(), projectID = UUID(), first = inputs[0]
            var records: [PendingArrivalDraft] = [], captures: [Capture] = []
            var ids = Set<String>(), keys = Set<String>(), seenFiles = Set<String>()
            var plan = ArrivalPlan(chosen: [], passedOver: [], reason: .noPhotos)
            for input in inputs where keys.insert(input.key).inserted {
                try Task.checkCancellation()
                let scan = try await input.scan()
                let items = try await listAll(from: scan.roll)
                let newCard = input.kind == .card && !snapshot.seenCards.contains(input.key)
                let part = await buildPlan(items: items, roll: scan.roll, snapshot: snapshot,
                    history: history, marks: marks, limit: limit, sinceDate: input.since ?? snapshot.photoSince[input.key],
                    firstCardCutoff: newCard ? (cutoff ?? ArrivalDraftPlanner.cutoffClock(before: now)) : nil,
                    cardEvictedThrough: snapshot.cardEvictedThrough[input.key], growingCount: scan.growingCount,
                    ignoreGrowing: ignoreGrowing, wholeShoot: true)
                plan.skippedGrowingCount += part.skippedGrowingCount
                plan.skippedUnsupportedCount += part.skippedUnsupportedCount
                plan.skippedAlreadySentCount += part.skippedAlreadySentCount
                plan.skippedTooOldCount += part.skippedTooOldCount
                plan.reason = part.reason
                if part.reason == .growing && !ignoreGrowing {
                    return ArrivalPrepareResult(source: first.kind, sourceKey: first.key, dryRun: dryRun,
                                                created: false, plan: plan, reconciledDraftIDs: reconciled)
                }
                let folder = scan.roll as? FolderArrivalRoll
                var fingerprints: [String: [String]] = [:]
                let chosen = part.chosen.filter { item in
                    guard ids.insert(item.id).inserted else { return false }
                    guard let folder else { return true }
                    let hashes = folder.contentFingerprints(for: item.id)
                    fingerprints[item.id] = hashes
                    guard hashes.isEmpty || !hashes.allSatisfy(seenFiles.contains) else { return false }
                    seenFiles.formUnion(hashes)
                    return true
                }
                let passed = part.passedOver.filter { !ids.contains($0.id) }
                plan.passedOver += passed
                for item in chosen {
                    let time = Double(item.taken.milliseconds) / 1000 + Double(input.offsetSeconds)
                    captures.append(Capture(item: item, roll: scan.roll, time: time, offset: input.offsetSeconds))
                }
                let all = chosen + passed
                records.append(PendingArrivalDraft(projectID: projectID, source: input.kind, sourceKey: input.key,
                    itemIDs: chosen.map(\.id), passedOverIDs: passed.map(\.id), itemFileKeys: fingerprints.isEmpty ? nil : fingerprints,
                    itemTakenMs: Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.taken.milliseconds) }), startedAt: now))
            }
            captures.sort { ($0.time, $0.item.name, $0.item.id) < ($1.time, $1.item.name, $1.item.id) }
            // A first-card cutoff must not settle a capture a second source actually supplied.
            for index in records.indices { records[index].passedOverIDs.removeAll(where: ids.contains) }
            plan.passedOver.removeAll { ids.contains($0.id) }
            plan.chosen = captures.map(\.item)
            if !captures.isEmpty { plan.reason = .shoot }
            var result = ArrivalPrepareResult(source: first.kind, sourceKey: first.key, dryRun: dryRun,
                                               created: false, plan: plan, reconciledDraftIDs: reconciled)
            guard !dryRun else { return result }
            guard !captures.isEmpty else {
                for record in records {
                    if record.source == .card {
                        try store.markCardSeen(record.sourceKey, passedOver: record.passedOverIDs.map {
                            ($0, record.itemTakenMs?[$0] ?? 0)
                        }, now: now)
                    }
                    try store.clearSourceFailure(sourceKey: record.sourceKey)
                }
                return result
            }
            var files: [URL] = [], companions: [URL] = []
            for capture in captures {
                try Task.checkCancellation()
                let item = capture.item
                let all = try await capture.roll.files(item, .all, progress: { _ in }).filter(canOpenFile)
                guard let primary = all.first(where: { $0.pathExtension.lowercased() == "arw" }) ?? all.first else {
                    throw CameraError.card("\(item.name) has no media Lutty can open.")
                }
                files.append(primary)
                companions += all.filter { $0 != primary }
            }
            var request = ArrivalDraftRequest(source: first.kind, sourceKey: first.key, items: plan.chosen,
                files: files, projectID: projectID, reason: .shoot, skippedGrowingCount: plan.skippedGrowingCount, now: now)
            request.sourceTitles = inputs.map { $0.kind.title }
            request.companions = companions
            request.offsets = captures.map(\.offset)
            request.suggestionLimit = max(1, min(limit, ArrivalDraftPlanner.maximumPhotosPerDraft))
            try Task.checkCancellation()
            try store.beginPending(records)
            do {
                result.draft = try await createDraft(request)
            } catch {
                if !(await draftExists(projectID)) { try? store.abortPending(projectID: projectID) }
                throw error
            }
            #if DEBUG
            if ProcessInfo.processInfo.environment["LUTTY_TEST_ARRIVAL_STOP_BEFORE_RECORD"] == "1", let draft = result.draft {
                throw ArrivalDraftError.simulatedStopAfterDraft(draft.packageURL)
            }
            #endif
            try store.completePending(projectID: projectID, now: now)
            result.created = true
            return result
        }
        if dryRun { return try await run() }
        return try await store.withPrepareLock { try await run() }
    }
}

import Foundation
@testable import LuttyCamera
import LuttyFoundation
import LuttyFoundationTestSupport
import os
import Testing

@Suite("Arrival drafts", .fastTest, .timeLimit(.minutes(1)))
struct ArrivalDraftTests {
    enum Case: String, CaseIterable, Sendable, CustomStringConvertible {
        case mixedShoot
        case sameCardTwiceWithOldFiveStarAndTrimSafety
        case twoCardsSameVolumeName
        case deletedPhotosItemAndUTCTimezoneShift
        case growingFileFinishesAndBoundedStuckLimit
        case renamedAndSyncedFolderFilesUseContentFingerprint
        case rawArrivesAfterJPEGInWatchedFolder
        case pauseMidCopyWrappedCancelNoFailureThenResume
        case switchOffMidCopyAndQuickOffOnOverlap
        case arrivalForSameSourceDuringCopy
        case launchWithConnectedCardHasNewPhoto
        case photosAndFolderAddedWhileSwitchOff
        case folderMissingThenComesBack
        case twoPreparesAtOnceMakeOneDraft
        case crashRecoveryOnWorkerStart
        case alreadySentPhotoIsNotDrafted
        case threeFailuresNotifyOnceThenReset

        var description: String { rawValue }
    }

    @Test("Arrival draft rules", arguments: Case.allCases)
    func rules(_ testCase: Case) async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "lutty-arrival-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = ArrivalDraftStore(file: root.appending(path: "arrival-drafts.json"))
        let history = RollHistoryStore(file: root.appending(path: "camera-history.json"))
        let marks = RollMarkStore(file: root.appending(path: "camera-marks.json"))

        switch testCase {
        case .mixedShoot:
            let shoot = (0..<200).map { i in
                RollItem(id: "item-\(i)", name: "item-\(i)", kind: i.isMultiple(of: 5) ? .clip : .photo,
                         taken: CameraClock(milliseconds: UInt64(i * 1000)), rating: i.isMultiple(of: 3) ? 5 : 0)
            }
            let full = ArrivalDraftPlanner.plan(items: shoot, marks: [:], handled: [], alreadySent: [], wholeShoot: true)
            #expect(full.chosen.count == 200 && full.passedOver.isEmpty)
            #expect(full.chosen.filter { $0.kind == .clip }.count == 40)
            let photo = RollItem(id: "still", name: "still", kind: .photo, taken: CameraClock(milliseconds: 6000))
            let clip = RollItem(id: "clip", name: "clip", kind: .clip, taken: CameraClock(milliseconds: 9000))
            let first = StubRoll(items: [photo], file: root.appending(path: "still.jpg"))
            let second = StubRoll(items: [clip, photo], file: root.appending(path: "clip.mov"))
            let other = ArrivalInput(kind: .iphone, key: "iphone", offsetSeconds: -5) { ArrivalRollScan(roll: second) }
            for pass in 0..<3 {
                let result = try await ArrivalDraftRunner.prepare(
                    source: .folder, sourceKey: "folder", store: store, history: history, marks: marks,
                    limit: 1, dryRun: pass == 0, additional: [other], makeRoll: { ArrivalRollScan(roll: first) },
                    draftExists: { _ in false }, createDraft: { request in
                        #expect(request.files.map(\.lastPathComponent) == ["clip.mov", "still.jpg"])
                        #expect(request.offsets == [-5, 0])
                        #expect(request.suggestionLimit == 1)
                        return Self.fakeDraft(for: request, in: root)
                    })
                #expect(result.created == (pass == 1))
                #expect(result.plan.chosen.map(\.id) == (pass == 2 ? [] : ["clip", "still"]))
                if pass == 0 { #expect(store.snapshot().items.isEmpty) }
            }
            let items = store.snapshot().items
            #expect(items.count == 2)
            #expect(Set(items.map(\.sourceKey)) == ["folder", "iphone"])
            #expect(Set(items.compactMap(\.draftID)).count == 1)
            #expect(store.snapshot().pending.isEmpty)

        case .sameCardTwiceWithOldFiveStarAndTrimSafety:
            let tightStore = ArrivalDraftStore(file: root.appending(path: "tight.json"), limit: 2)
            let card = try CardFixture()
            defer { card.remove() }
            try card.jpeg("DSC00000.JPG", "2026:12:10 10:00:00", stars: .element(5))
            try card.jpeg("DSC00001.JPG", "2026:12:24 10:00:00")
            let now = try #require(CardFixture.date("2026:12:25 12:00:00"))
            let cutoff = ArrivalDraftPlanner.cutoffClock(days: 7, before: now, zone: .gmt)
            let sourceKey = ArrivalDraftPlanner.cardSourceKey(for: card.root)

            let first = try await ArrivalDraftRunner.prepare(
                source: .card, sourceKey: sourceKey, store: tightStore, history: history, marks: marks,
                firstCardCutoff: cutoff, now: now,
                makeRoll: { ArrivalRollScan(roll: VolumeRoll(volume: card.root)) },
                draftExists: { _ in false }, createDraft: { Self.fakeDraft(for: $0, in: root) }
            )
            #expect(first.created && first.plan.chosen.map(\.name) == ["DSC00001"])
            #expect(tightStore.isCardSeen(sourceKey))

            // Second connection: old 5-star photo was recorded as passed over by ID and is never drafted.
            let second = try await ArrivalDraftRunner.prepare(
                source: .card, sourceKey: sourceKey, store: tightStore, history: history, marks: marks,
                now: now.addingTimeInterval(3600),
                makeRoll: { ArrivalRollScan(roll: VolumeRoll(volume: card.root)) },
                draftExists: { _ in false }, createDraft: { Self.fakeDraft(for: $0, in: root) }
            )
            #expect(!second.created && second.plan.reason == .alreadyHandled)

            // Evict card items by filling `limit = 2` with folder items; watermark still blocks old card photo,
            // while a brand-new photo taken with a slow camera clock (>7 days behind `now`) IS drafted.
            try tightStore.markFolderInitialised("folder:/other", seenItems: [
                ("F1-1", []), ("F2-2", []),
            ])
            // Both previous photos were evicted. The new shot must be later than the newer one.
            try card.jpeg("DSC00002.JPG", "2026:12:24 11:00:00")
            let third = try await ArrivalDraftRunner.prepare(
                source: .card, sourceKey: sourceKey, store: tightStore, history: history, marks: marks,
                now: now.addingTimeInterval(10 * 86_400),
                makeRoll: { ArrivalRollScan(roll: VolumeRoll(volume: card.root)) },
                draftExists: { _ in false }, createDraft: { Self.fakeDraft(for: $0, in: root) }
            )
            #expect(third.created && third.plan.chosen.map(\.name) == ["DSC00002"])

        case .twoCardsSameVolumeName:
            let mountPath = root.appending(path: "Untitled", directoryHint: .isDirectory)
            let keyA = ArrivalDraftPlanner.cardSourceKey(for: mountPath, volumeUUID: { _ in "CARD-UUID-A" })
            let keyB = ArrivalDraftPlanner.cardSourceKey(for: mountPath, volumeUUID: { _ in "CARD-UUID-B" })
            #expect(keyA != keyB && keyA == "card:uuid:CARD-UUID-A" && keyB == "card:uuid:CARD-UUID-B")

            let cardA = try CardFixture(), cardB = try CardFixture()
            defer { cardA.remove(); cardB.remove() }
            try cardA.jpeg("DSC00001.JPG", "2026:12:24 09:00:00")
            try cardB.jpeg("DSC00001.JPG", "2026:12:10 09:00:00", stars: .element(5))
            try cardB.jpeg("DSC00002.JPG", "2026:12:24 11:00:00")
            let now = try #require(CardFixture.date("2026:12:25 12:00:00"))
            let cutoff = ArrivalDraftPlanner.cutoffClock(days: 7, before: now, zone: .gmt)

            let resA = try await ArrivalDraftRunner.prepare(
                source: .card, sourceKey: keyA, store: store, history: history, marks: marks,
                firstCardCutoff: cutoff, now: now,
                makeRoll: { ArrivalRollScan(roll: VolumeRoll(volume: cardA.root)) },
                draftExists: { _ in false }, createDraft: { Self.fakeDraft(for: $0, in: root) }
            )
            #expect(resA.created)
            for _ in 0..<3 {
                _ = try store.recordSourceFailure(source: .card, sourceKey: keyA, reason: "Card A unreadable.", now: now)
            }

            let resB = try await ArrivalDraftRunner.prepare(
                source: .card, sourceKey: keyB, store: store, history: history, marks: marks,
                firstCardCutoff: cutoff, now: now,
                makeRoll: { ArrivalRollScan(roll: VolumeRoll(volume: cardB.root)) },
                draftExists: { _ in false }, createDraft: { Self.fakeDraft(for: $0, in: root) }
            )
            #expect(resB.created && resB.plan.chosen.map(\.name) == ["DSC00002"])
            #expect(store.snapshot().activeProblems.map(\.sourceKey) == [keyA])

        case .deletedPhotosItemAndUTCTimezoneShift:
            // Switch on at 09:00 UTC (e.g. 18:00 UTC+9). Move west to UTC+0 and shoot at 11:00 UTC (11:00 local).
            // Real UTC comparison keeps 11:00 UTC eligible and blocks older photo #501 (08:59 UTC) even when deleted items shift it into top 500.
            let switchOnUTC = Date(timeIntervalSince1970: 1_798_189_200) // 2026-12-25T09:00:00Z
            try store.setPhotoSince("photos", date: switchOnUTC, overwrite: true)

            let sampleFile = root.appending(path: "sample.jpg")
            try CardFixture.picture(width: 64, height: 36).write(to: sampleFile)

            let old501 = RollItem(
                id: "IMG_0501-old", name: "IMG_0501", kind: .photo,
                taken: CameraClock(milliseconds: 1_798_221_540_000), rating: 5, hasJPEG: true,
                createdAt: switchOnUTC.addingTimeInterval(-60)
            )
            let deletedPass = try await ArrivalDraftRunner.prepare(
                source: .photos, sourceKey: "photos", store: store, history: history, marks: marks,
                now: switchOnUTC.addingTimeInterval(30),
                makeRoll: { ArrivalRollScan(roll: StubRoll(items: [old501], file: sampleFile)) },
                draftExists: { _ in false }, createDraft: { Self.fakeDraft(for: $0, in: root) }
            )
            #expect(!deletedPass.created && deletedPass.plan.reason == .tooOld)

            // Photo taken at 11:00 UTC whose wall clock looks numerically earlier (11:00 vs 18:00) still passes UTC check.
            let westPhoto = RollItem(
                id: "IMG_0502-west", name: "IMG_0502", kind: .photo,
                taken: CameraClock(milliseconds: 1_798_196_400_000), rating: 5, hasJPEG: true,
                createdAt: switchOnUTC.addingTimeInterval(7200)
            )
            let westPass = try await ArrivalDraftRunner.prepare(
                source: .photos, sourceKey: "photos", store: store, history: history, marks: marks,
                now: switchOnUTC.addingTimeInterval(7260),
                makeRoll: { ArrivalRollScan(roll: StubRoll(items: [westPhoto, westPhoto, old501], file: sampleFile)) },
                draftExists: { _ in false }, createDraft: { Self.fakeDraft(for: $0, in: root) }
            )
            #expect(westPass.created && westPass.plan.chosen.map(\.name) == ["IMG_0502"])

        case .growingFileFinishesAndBoundedStuckLimit:
            let watchDir = root.appending(path: "watch", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
            let folderKey = ArrivalDraftPlanner.folderSourceKey(for: watchDir)
            try store.markFolderInitialised(folderKey, seenItems: [])

            let card = try CardFixture()
            defer { card.remove() }
            try card.jpeg("GOOD.JPG", "2026:12:25 10:00:00", in: watchDir)
            let fullJPEG = CardFixture.picture(width: 64, height: 36)
            let growing = watchDir.appending(path: "PARTIAL.JPG")
            try Data(fullJPEG.prefix(max(4, fullJPEG.count / 2))).write(to: growing)

            // Wait on the explicit `onGrowingWait` counter proving the worker saw `.growing` before finishing PARTIAL.JPG.
            let state = OSAllocatedUnfairLock(initialState: (growingWaits: 0, drafts: [ArrivalDraftRequest]()))
            let triggerBox = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
            let worker = ArrivalDraftWorker(
                dependencies: .init(
                    store: store, history: history, marks: marks, watcher: StubWatcher(),
                    photos: Self.passivePhotos(),
                    draftExists: { _ in false },
                    createDraft: { req in
                        state.withLock { $0.drafts.append(req) }
                        return Self.fakeDraft(for: req, in: root)
                    },
                    startFolderWatch: { _, _, onChange in
                        triggerBox.withLock { $0 = onChange }
                        return {}
                    },
                    onGrowingWait: { _ in state.withLock { $0.growingWaits += 1 } }
                ),
                timing: .init(
                    switchOnDeviceWait: .zero, folderDebounce: .milliseconds(5),
                    folderRestartDelay: .milliseconds(5), growingRetryDelay: .milliseconds(25),
                    maxGrowingRetries: 5, settleInterval: .milliseconds(5)
                )
            )
            await worker.apply(.init(folderOn: true, folderPath: watchDir.path))
            try await Self.waitUntil(timeout: .seconds(3)) { state.withLock { $0.growingWaits } >= 1 }
            #expect(state.withLock { $0.drafts.count } == 0)

            try card.jpeg("PARTIAL.JPG", "2026:12:25 10:01:00", stars: .element(5), in: watchDir)
            try await Self.waitUntil(timeout: .seconds(3)) { state.withLock { $0.drafts.count } == 1 }
            #expect(state.withLock { $0.drafts.first?.items.map(\.name) } == ["GOOD", "PARTIAL"])
            #expect(state.withLock { $0.drafts.first?.items.last?.rating } == 5)
            await worker.stop()

            // Permanently truncated file reaches `maxGrowingRetries`, then proceeds with GOOD2 and reports 1 skipped file.
            let stuckState = OSAllocatedUnfairLock(initialState: [ArrivalDraftRequest]())
            let stuckWorker = ArrivalDraftWorker(
                dependencies: .init(
                    store: store, history: history, marks: marks, watcher: StubWatcher(),
                    photos: Self.passivePhotos(),
                    draftExists: { _ in false },
                    createDraft: { req in
                        stuckState.withLock { $0.append(req) }
                        return Self.fakeDraft(for: req, in: root)
                    },
                    startFolderWatch: { _, _, _ in {} }
                ),
                timing: .init(
                    switchOnDeviceWait: .zero, folderDebounce: .milliseconds(5),
                    folderRestartDelay: .milliseconds(5), growingRetryDelay: .milliseconds(10),
                    maxGrowingRetries: 2, settleInterval: .milliseconds(5)
                )
            )
            try card.jpeg("GOOD2.JPG", "2026:12:25 10:05:00", in: watchDir)
            try Data(fullJPEG.prefix(max(4, fullJPEG.count / 2))).write(to: watchDir.appending(path: "STUCK.JPG"))
            await stuckWorker.apply(.init(folderOn: true, folderPath: watchDir.path))
            try await Self.waitUntil(timeout: .seconds(3)) { stuckState.withLock { $0.count } == 1 }
            let second = stuckState.withLock { $0[0] }
            #expect(second.items.map(\.name) == ["GOOD2"] && second.skippedGrowingCount == 1)
            await stuckWorker.stop()

        case .renamedAndSyncedFolderFilesUseContentFingerprint:
            let watchDir = root.appending(path: "fp-watch", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
            let card = try CardFixture()
            defer { card.remove() }
            let original = try card.jpeg("IMG_1001.JPG", "2026:12:25 10:00:00", in: watchDir)
            let originalBytes = try Data(contentsOf: original)
            let folderKey = ArrivalDraftPlanner.folderSourceKey(for: watchDir)

            let first = try await ArrivalDraftRunner.prepare(
                source: .folder, sourceKey: folderKey, store: store, history: history, marks: marks,
                makeRoll: {
                    let r = try await FolderArrivalRoll.scan(folder: watchDir, settleInterval: .zero)
                    return ArrivalRollScan(roll: r, growingCount: r.growingFiles.count)
                },
                draftExists: { _ in false }, createDraft: { Self.fakeDraft(for: $0, in: root) }
            )
            #expect(first.created && first.plan.chosen.map(\.name) == ["IMG_1001"])

            // 1. Renaming the drafted file must not draft it again.
            let renamed = watchDir.appending(path: "Sunset.JPG")
            try FileManager.default.moveItem(at: original, to: renamed)
            let afterRename = try await ArrivalDraftRunner.prepare(
                source: .folder, sourceKey: folderKey, store: store, history: history, marks: marks,
                makeRoll: {
                    let r = try await FolderArrivalRoll.scan(folder: watchDir, settleInterval: .zero)
                    return ArrivalRollScan(roll: r, growingCount: r.growingFiles.count)
                },
                draftExists: { _ in false }, createDraft: { Self.fakeDraft(for: $0, in: root) }
            )
            #expect(!afterRename.created && afterRename.plan.reason == .alreadyHandled)

            // 2. Atomic replacement (new inode + new name, identical content) must also not draft twice.
            try FileManager.default.removeItem(at: renamed)
            try originalBytes.write(to: watchDir.appending(path: "SyncedCopy.JPG"), options: .atomic)
            let afterSync = try await ArrivalDraftRunner.prepare(
                source: .folder, sourceKey: folderKey, store: store, history: history, marks: marks,
                makeRoll: {
                    let r = try await FolderArrivalRoll.scan(folder: watchDir, settleInterval: .zero)
                    return ArrivalRollScan(roll: r, growingCount: r.growingFiles.count)
                },
                draftExists: { _ in false }, createDraft: { Self.fakeDraft(for: $0, in: root) }
            )
            #expect(!afterSync.created && afterSync.plan.reason == .alreadyHandled)

        case .rawArrivesAfterJPEGInWatchedFolder:
            let watchDir = root.appending(path: "pair-watch", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
            let card = try CardFixture()
            defer { card.remove() }
            try card.jpeg("DSC00001.JPG", "2026:12:25 10:00:00", in: watchDir)
            let folderKey = ArrivalDraftPlanner.folderSourceKey(for: watchDir)

            let first = try await ArrivalDraftRunner.prepare(
                source: .folder, sourceKey: folderKey, store: store, history: history, marks: marks,
                makeRoll: {
                    let r = try await FolderArrivalRoll.scan(folder: watchDir, settleInterval: .zero)
                    return ArrivalRollScan(roll: r, growingCount: r.growingFiles.count)
                },
                draftExists: { _ in false }, createDraft: { Self.fakeDraft(for: $0, in: root) }
            )
            #expect(first.created && first.plan.chosen.map(\.name) == ["DSC00001"])

            let rawInCard = try card.raw("DSC00001.ARW", "2026:12:25 10:00:00")
            try FileManager.default.copyItem(at: rawInCard, to: watchDir.appending(path: "DSC00001.ARW"))
            let pairedRoll = try await FolderArrivalRoll.scan(folder: watchDir, settleInterval: .zero)
            let pairedItems = try await ArrivalDraftRunner.listAll(from: pairedRoll)
            #expect(pairedItems.count == 1 && pairedItems[0].hasRAW && pairedItems[0].hasJPEG)

            let second = try await ArrivalDraftRunner.prepare(
                source: .folder, sourceKey: folderKey, store: store, history: history, marks: marks,
                makeRoll: { ArrivalRollScan(roll: pairedRoll, growingCount: pairedRoll.growingFiles.count) },
                draftExists: { _ in false }, createDraft: { Self.fakeDraft(for: $0, in: root) }
            )
            #expect(!second.created && second.plan.reason == .alreadyHandled)

        case .pauseMidCopyWrappedCancelNoFailureThenResume:
            let card = try CardFixture()
            defer { card.remove() }
            try card.jpeg("DSC00001.JPG", "2026:12:25 10:00:00", stars: .element(5))
            let now = try #require(CardFixture.date("2026:12:25 12:00:00"))
            let state = OSAllocatedUnfairLock(initialState: (attempts: 0, cancelled: 0, completed: 0))

            let worker = ArrivalDraftWorker(
                dependencies: .init(
                    store: store, history: history, marks: marks, watcher: StubWatcher(),
                    photos: Self.passivePhotos(),
                    draftExists: { _ in false },
                    createDraft: { request in
                        let attempt = state.withLock { s -> Int in s.attempts += 1; return s.attempts }
                        if attempt == 1 {
                            do {
                                try await Task.sleep(for: .seconds(5))
                            } catch {
                                state.withLock { $0.cancelled += 1 }
                                // Wrapped non-CancellationError thrown when cancelled must NOT be recorded as a failure.
                                throw PhotosError.unreadable("DSC00001")
                            }
                        }
                        state.withLock { $0.completed += 1 }
                        return Self.fakeDraft(for: request, in: root)
                    },
                    now: { now }
                ),
                timing: .init(switchOnDeviceWait: .zero)
            )
            await worker.apply(.init(cardOn: true))
            await worker.enqueue(.card(card.root))

            try await Self.waitUntil(timeout: .seconds(2)) { state.withLock { $0.attempts } == 1 }
            await worker.setPaused(true)
            try await Self.waitUntil(timeout: .seconds(2)) { state.withLock { $0.cancelled } == 1 }
            await worker.waitUntilIdle()
            #expect(state.withLock { $0.completed } == 0)
            #expect(store.snapshot().sourceFailures.isEmpty)
            let queued = await worker.queuedSources
            #expect(queued == [.card(card.root)])

            await worker.setPaused(false)
            try await Self.waitUntil(timeout: .seconds(2)) { state.withLock { $0.completed } == 1 }
            await worker.waitUntilIdle()
            #expect(store.snapshot().sourceFailures.isEmpty)
            await worker.stop()

        case .switchOffMidCopyAndQuickOffOnOverlap:
            let card = try CardFixture()
            defer { card.remove() }
            try card.jpeg("DSC00001.JPG", "2026:12:25 10:00:00", stars: .element(5))
            let now = try #require(CardFixture.date("2026:12:25 12:00:00"))
            let unwindGate = CancellableContinuationGate<Void>()
            let state = OSAllocatedUnfairLock(initialState: (attempts: 0, cancelled: 0, completed: 0))

            let worker = ArrivalDraftWorker(
                dependencies: .init(
                    store: store, history: history, marks: marks, watcher: StubWatcher(),
                    photos: Self.passivePhotos(),
                    draftExists: { _ in false },
                    createDraft: { req in
                        let attempt = state.withLock { s -> Int in s.attempts += 1; return s.attempts }
                        if attempt == 1 {
                            do { try await Task.sleep(for: .seconds(5)) }
                            catch {
                                state.withLock { $0.cancelled += 1 }
                                throw error
                            }
                        } else if attempt == 2 {
                            do { try await Task.sleep(for: .seconds(5)) }
                            catch {
                                state.withLock { $0.cancelled += 1 }
                                // Hold unwinding until the quick off->on+enqueue happens, exercising the real overlap race.
                                _ = try? await unwindGate.wait()
                                throw error
                            }
                        }
                        state.withLock { $0.completed += 1 }
                        return Self.fakeDraft(for: req, in: root)
                    },
                    now: { now }
                ),
                timing: .init(switchOnDeviceWait: .zero)
            )
            // 1. Switch OFF mid-copy: cancels copy, leaves 0 drafts, 0 failures, empty queue.
            await worker.apply(.init(cardOn: true))
            await worker.enqueue(.card(card.root))
            try await Self.waitUntil(timeout: .seconds(2)) { state.withLock { $0.attempts } == 1 }
            await worker.apply(.init(cardOn: false))
            try await Self.waitUntil(timeout: .seconds(2)) { state.withLock { $0.cancelled } == 1 }
            await worker.waitUntilIdle()
            let hasPendingAfterOff = await worker.hasPendingWork
            #expect(!hasPendingAfterOff && state.withLock { $0.completed } == 0 && store.snapshot().sourceFailures.isEmpty)

            // 2. Quick off -> on overlap while attempt 2 is STILL unwinding in activeJob: new enqueue must NOT be dropped.
            await worker.apply(.init(cardOn: true))
            await worker.enqueue(.card(card.root))
            try await Self.waitUntil(timeout: .seconds(2)) { state.withLock { $0.attempts } == 2 }
            await worker.apply(.init(cardOn: false))
            try await Self.waitUntil(timeout: .seconds(2)) { state.withLock { $0.cancelled } == 2 }
            await worker.apply(.init(cardOn: true))
            await worker.enqueue(.card(card.root))
            unwindGate.resolve(.success(()))

            try await Self.waitUntil(timeout: .seconds(2)) { state.withLock { $0.completed } == 1 }
            await worker.waitUntilIdle()
            #expect(state.withLock { $0.completed } == 1 && store.snapshot().sourceFailures.isEmpty)
            await worker.stop()

        case .arrivalForSameSourceDuringCopy:
            let watchDir = root.appending(path: "active-arrival", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
            let folderKey = ArrivalDraftPlanner.folderSourceKey(for: watchDir)
            try store.markFolderInitialised(folderKey, seenItems: [])

            let card = try CardFixture()
            defer { card.remove() }
            try card.jpeg("IMG_0001.JPG", "2026:12:25 10:00:00", in: watchDir)

            let gate = CancellableContinuationGate<Void>()
            let state = OSAllocatedUnfairLock(initialState: (started: 0, draftedNames: [[String]]()))
            let worker = ArrivalDraftWorker(
                dependencies: .init(
                    store: store, history: history, marks: marks, watcher: StubWatcher(),
                    photos: Self.passivePhotos(),
                    draftExists: { _ in false },
                    createDraft: { req in
                        let idx = state.withLock { s -> Int in s.started += 1; return s.started }
                        if idx == 1 { try await gate.wait() }
                        state.withLock { $0.draftedNames.append(req.items.map(\.name)) }
                        return Self.fakeDraft(for: req, in: root)
                    },
                    startFolderWatch: { _, _, _ in {} }
                ),
                timing: .init(switchOnDeviceWait: .zero, folderRestartDelay: .milliseconds(5), settleInterval: .zero)
            )
            await worker.apply(.init(folderOn: true, folderPath: watchDir.path))
            try await Self.waitUntil(timeout: .seconds(2)) { state.withLock { $0.started } == 1 }

            // Second photo arrives while first copy is still in flight; enqueue for the same source must NOT be dropped.
            try card.jpeg("IMG_0002.JPG", "2026:12:25 10:02:00", in: watchDir)
            await worker.enqueue(.folder(watchDir))
            gate.resolve(.success(()))

            try await Self.waitUntil(timeout: .seconds(2)) { state.withLock { $0.draftedNames.count } == 2 }
            await worker.waitUntilIdle()
            #expect(state.withLock { $0.draftedNames } == [["IMG_0001"], ["IMG_0002"]])
            await worker.stop()

        case .launchWithConnectedCardHasNewPhoto:
            let card = try CardFixture()
            defer { card.remove() }
            try card.jpeg("DSC00001.JPG", "2026:12:25 09:00:00")
            let key = ArrivalDraftPlanner.cardSourceKey(for: card.root)
            let initial = try await ArrivalDraftRunner.listAll(from: VolumeRoll(volume: card.root))
            try store.markCardSeen(key, passedOver: initial.map { ($0.id, $0.taken.milliseconds) })

            // One new photo taken while Lutty was closed, card already connected at launch.
            try card.jpeg("DSC00002.JPG", "2026:12:25 10:00:00")
            let now = try #require(CardFixture.date("2026:12:25 12:00:00"))
            let watcher = StubWatcher()
            // The camera presents both slots together. The new photo is on the second card.
            let emptyCard = try CardFixture()
            defer { emptyCard.remove() }
            watcher.yield([CameraPresence(name: "Camera", link: .storage([emptyCard.root, card.root]))])

            let drafted = OSAllocatedUnfairLock(initialState: [[String]]())
            let worker = ArrivalDraftWorker(
                dependencies: .init(
                    store: store, history: history, marks: marks, watcher: watcher,
                    photos: Self.passivePhotos(),
                    draftExists: { _ in false },
                    createDraft: { req in
                        drafted.withLock { $0.append(req.items.map(\.name)) }
                        return Self.fakeDraft(for: req, in: root)
                    },
                    now: { now }
                ),
                timing: .init(switchOnDeviceWait: .seconds(5), cardDebounce: .milliseconds(5))
            )
            // First `apply` is startup with switch already ON -> no grace wait, card is an ordinary arrival.
            await worker.apply(.init(cardOn: true))
            try await Self.waitUntil(timeout: .seconds(2)) { drafted.withLock { $0.count } == 1 }
            #expect(drafted.withLock { $0 } == [["DSC00002"]])
            await worker.stop()

        case .photosAndFolderAddedWhileSwitchOff:
            let sampleFile = root.appending(path: "p.jpg")
            try CardFixture.picture(width: 64, height: 36).write(to: sampleFile)
            let t1 = Date(timeIntervalSince1970: 1_798_189_200)
            let t2WhileOff = t1.addingTimeInterval(60)
            let t3BackOn = t1.addingTimeInterval(120)
            let t4AfterOn = t1.addingTimeInterval(180)
            let clock = OSAllocatedUnfairLock(initialState: t1)
            let itemsBox = OSAllocatedUnfairLock(initialState: [RollItem]())
            let changeBus = StubTrigger()
            let drafted = OSAllocatedUnfairLock(initialState: [[String]]())

            let photos = PhotoSources(
                access: { .allowed }, requestAccess: { .allowed },
                photos: { query in
                    let list = itemsBox.withLock { $0 }.filter { item in
                        if let sinceDate = query.sinceDate, let c = item.createdAt, c < sinceDate { return false }
                        return true
                    }
                    return StubRoll(items: list, file: sampleFile)
                },
                iPhone: { StubRoll(items: [], file: nil) },
                isPhoneAvailable: { false },
                photosChanges: { changeBus.stream() }
            )

            let watchDir = root.appending(path: "off-on-folder", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
            let card = try CardFixture()
            defer { card.remove() }
            let folderTrigger = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

            let worker = ArrivalDraftWorker(
                dependencies: .init(
                    store: store, history: history, marks: marks, watcher: StubWatcher(),
                    photos: photos,
                    draftExists: { _ in false },
                    createDraft: { req in
                        drafted.withLock { $0.append(req.items.map(\.name)) }
                        return Self.fakeDraft(for: req, in: root)
                    },
                    startFolderWatch: { _, _, onChange in
                        folderTrigger.withLock { $0 = onChange }
                        return {}
                    },
                    now: { clock.withLock { $0 } }
                ),
                timing: .init(
                    switchOnDeviceWait: .zero, photosDebounce: .milliseconds(5),
                    folderDebounce: .milliseconds(5), folderRestartDelay: .milliseconds(5), settleInterval: .zero
                )
            )
            // Initial startup off, then switch both Photos and Folder ON at T1.
            await worker.apply(.init())
            await worker.apply(.init(photosOn: true, photosCanRead: true, folderOn: true, folderPath: watchDir.path))
            let folderKey = ArrivalDraftPlanner.folderSourceKey(for: watchDir)
            try await Self.waitUntil(timeout: .seconds(2)) {
                store.photoSince("photos") == t1 && store.isFolderInitialised(folderKey)
            }

            // Switch both OFF -> clears saved starting points. Add a Photos item and a folder photo while OFF.
            await worker.apply(.init(photosOn: false, photosCanRead: true, folderOn: false, folderPath: watchDir.path))
            #expect(store.photoSince("photos") == nil && !store.isFolderInitialised(folderKey))
            itemsBox.withLock {
                $0.append(RollItem(
                    id: "IMG_OFF-1", name: "IMG_OFF", kind: .photo,
                    taken: CameraClock(photoDate: t2WhileOff), hasJPEG: true, createdAt: t2WhileOff
                ))
            }
            try card.jpeg("WHILE_OFF.JPG", "2026:12:25 10:00:00", in: watchDir)

            // Switch both back ON at T3: items added while OFF must be skipped/passed over!
            clock.withLock { $0 = t3BackOn }
            await worker.apply(.init(photosOn: true, photosCanRead: true, folderOn: true, folderPath: watchDir.path))
            try await Self.waitUntil(timeout: .seconds(2)) {
                store.photoSince("photos") == t3BackOn && store.isFolderInitialised(folderKey)
            }

            // Add a brand-new Photos item at T4 and a brand-new folder file after switch-on -> ONLY those are drafted.
            itemsBox.withLock {
                $0.append(RollItem(
                    id: "IMG_NEW-1", name: "IMG_NEW", kind: .photo,
                    taken: CameraClock(photoDate: t4AfterOn), hasJPEG: true, createdAt: t4AfterOn
                ))
            }
            changeBus.fire()
            try card.jpeg("AFTER_ON.JPG", "2026:12:25 10:05:00", in: watchDir)
            folderTrigger.withLock { $0 }?()

            try await Self.waitUntil(timeout: .seconds(3)) { drafted.withLock { $0.count } == 2 }
            let allDrafted = Set(drafted.withLock { $0.flatMap { $0 } })
            #expect(allDrafted == ["IMG_NEW", "AFTER_ON"])
            await worker.stop()

        case .folderMissingThenComesBack:
            let missingDir = root.appending(path: "returns-later", directoryHint: .isDirectory)
            let card = try CardFixture()
            defer { card.remove() }
            let state = OSAllocatedUnfairLock(initialState: (
                problemNotices: 0, watchStarted: false, drafted: [[String]]()
            ))
            let triggerBox = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

            let worker = ArrivalDraftWorker(
                dependencies: .init(
                    store: store, history: history, marks: marks, watcher: StubWatcher(),
                    photos: Self.passivePhotos(),
                    draftExists: { _ in false },
                    createDraft: { req in
                        state.withLock { $0.drafted.append(req.items.map(\.name)) }
                        return Self.fakeDraft(for: req, in: root)
                    },
                    startFolderWatch: { _, _, onChange in
                        triggerBox.withLock { $0 = onChange }
                        state.withLock { $0.watchStarted = true }
                        return {}
                    },
                    onEvent: { event in
                        if case .problem = event { state.withLock { $0.problemNotices += 1 } }
                    }
                ),
                timing: .init(
                    switchOnDeviceWait: .zero, folderDebounce: .milliseconds(5),
                    folderRestartDelay: .milliseconds(5), settleInterval: .zero,
                    baselineRetryDelay: .milliseconds(10), slowRetryDelay: .milliseconds(15)
                )
            )
            // Start with folder missing -> reaches 3 failures, notifies ONCE, keeps retrying at slow pace.
            await worker.apply(.init(folderOn: true, folderPath: missingDir.path))
            try await Self.waitUntil(timeout: .seconds(3)) { state.withLock { $0.problemNotices } == 1 }
            #expect(store.snapshot().activeProblems.count == 1)

            // Folder comes back later -> worker recovers, clears failures, starts watching, and drafts a new photo.
            try FileManager.default.createDirectory(at: missingDir, withIntermediateDirectories: true)
            try await Self.waitUntil(timeout: .seconds(3)) {
                state.withLock { $0.watchStarted } && store.snapshot().activeProblems.isEmpty
            }
            #expect(state.withLock { $0.watchStarted })
            #expect(store.snapshot().activeProblems.isEmpty && state.withLock { $0.problemNotices } == 1)

            try card.jpeg("RETURNED.JPG", "2026:12:25 10:00:00", in: missingDir)
            triggerBox.withLock { $0 }?()
            try await Self.waitUntil(timeout: .seconds(3)) { state.withLock { $0.drafted.count } == 1 }
            #expect(state.withLock { $0.drafted } == [["RETURNED"]])
            await worker.stop()

        case .twoPreparesAtOnceMakeOneDraft:
            let card = try CardFixture()
            defer { card.remove() }
            try card.jpeg("DSC00001.JPG", "2026:12:25 10:00:00", stars: .element(5))
            let now = try #require(CardFixture.date("2026:12:25 12:00:00"))
            let creations = OSAllocatedUnfairLock(initialState: 0)
            let sourceKey = ArrivalDraftPlanner.cardSourceKey(for: card.root)

            let (first, second) = try await withThrowingTaskGroup(of: ArrivalPrepareResult.self) { group in
                for _ in 0..<2 {
                    group.addTask {
                        try await ArrivalDraftRunner.prepare(
                            source: .card, sourceKey: sourceKey, store: store, history: history, marks: marks, now: now,
                            makeRoll: { ArrivalRollScan(roll: VolumeRoll(volume: card.root)) },
                            draftExists: { _ in false },
                            createDraft: { req in
                                await Task.yield()
                                creations.withLock { $0 += 1 }
                                return Self.fakeDraft(for: req, in: root)
                            }
                        )
                    }
                }
                return (try #require(await group.next()), try #require(await group.next()))
            }
            #expect(creations.withLock { $0 } == 1)
            #expect([first.created, second.created].filter { $0 }.count == 1)

        case .crashRecoveryOnWorkerStart:
            // An unreadable record must never displace an earlier recovery copy.
            let earlier = root.appending(path: "arrival-drafts.damaged.json")
            try Data("first".utf8).write(to: earlier)
            try Data("second".utf8).write(to: store.file)
            let savedID = UUID(), abortedID = UUID()
            try store.beginPending([
                PendingArrivalDraft(projectID: savedID, source: .card, sourceKey: "card:/a",
                                    itemIDs: ["DSC00001-1"], passedOverIDs: ["DSC00002-1"]),
                PendingArrivalDraft(projectID: savedID, source: .iphone, sourceKey: "iphone",
                                    itemIDs: ["clip"], passedOverIDs: [])
            ])
            try store.beginPending(PendingArrivalDraft(
                projectID: abortedID, source: .folder, sourceKey: "folder:/b",
                itemIDs: ["IMG_0001-2"], passedOverIDs: []
            ))
            let backups = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasSuffix(".damaged.json") }
            let records = try backups.map { try String(contentsOf: $0, encoding: .utf8) }
            #expect(records.sorted() == ["first", "second"])
            let worker = ArrivalDraftWorker(
                dependencies: .init(
                    store: store, history: history, marks: marks, watcher: StubWatcher(),
                    photos: Self.passivePhotos(),
                    draftExists: { $0 == savedID },
                    createDraft: { Self.fakeDraft(for: $0, in: root) }
                )
            )
            await worker.start()
            #expect(store.snapshot().pending.isEmpty)
            #expect(store.snapshot().handledIDs == ["DSC00001-1", "DSC00002-1", "clip"])
            await worker.stop()

        case .alreadySentPhotoIsNotDrafted:
            let card = try CardFixture()
            defer { card.remove() }
            try card.jpeg("DSC00001.JPG", "2026:12:25 10:00:00", stars: .element(5))
            let items = try await ArrivalDraftRunner.listAll(from: VolumeRoll(volume: card.root))
            await history.markHandled(items.map(\.id))

            let result = try await ArrivalDraftRunner.prepare(
                source: .card, sourceKey: ArrivalDraftPlanner.cardSourceKey(for: card.root),
                store: store, history: history, marks: marks,
                makeRoll: { ArrivalRollScan(roll: VolumeRoll(volume: card.root)) },
                draftExists: { _ in false }, createDraft: { Self.fakeDraft(for: $0, in: root) }
            )
            #expect(!result.created && result.plan.reason == .alreadySent)

        case .threeFailuresNotifyOnceThenReset:
            let f1 = try store.recordSourceFailure(source: .iphone, sourceKey: "iphone", reason: "Unlock your iPhone.")
            let f2 = try store.recordSourceFailure(source: .iphone, sourceKey: "iphone", reason: "Unlock your iPhone.")
            let f3 = try store.recordSourceFailure(source: .iphone, sourceKey: "iphone", reason: "Unlock your iPhone.")
            let f4 = try store.recordSourceFailure(source: .iphone, sourceKey: "iphone", reason: "Unlock your iPhone.")
            #expect(!f1.shouldNotify && !f2.shouldNotify && f3.shouldNotify && !f4.shouldNotify)
            #expect(store.snapshot().activeProblems.count == 1)

            try store.clearSourceFailure(sourceKey: "iphone")
            #expect(store.snapshot().activeProblems.isEmpty)
            let afterReset = try store.recordSourceFailure(source: .iphone, sourceKey: "iphone", reason: "Disconnected.")
            #expect(afterReset.failure.consecutiveFailures == 1 && !afterReset.shouldNotify)
        }
    }

    private static func fakeDraft(for request: ArrivalDraftRequest, in root: URL) -> ArrivalCreatedDraft {
        ArrivalCreatedDraft(
            projectID: request.projectID, name: "\(request.source.title) Draft",
            packageURL: root.appending(path: "\(request.projectID.uuidString).luttyproj", directoryHint: .isDirectory),
            asked: "\(request.items.count) new photos from \(request.source.phrase)",
            decided: "Prepared draft.", ready: true
        )
    }

    private static func passivePhotos() -> PhotoSources {
        PhotoSources(
            access: { .refused }, requestAccess: { .refused },
            photos: { _ in StubRoll(items: [], file: nil) },
            iPhone: { StubRoll(items: [], file: nil) },
            isPhoneAvailable: { false }
        )
    }

    private static func waitUntil(timeout: Duration, condition: @Sendable () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline { break }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

private final class StubRoll: CameraRoll {
    private let list: [RollItem]
    private let file: URL?
    init(items: [RollItem], file: URL?) { self.list = items; self.file = file }

    func items() -> AsyncThrowingStream<[RollItem], any Error> {
        let list = list
        return AsyncThrowingStream { $0.yield(list); $0.finish() }
    }
    func preview(_ item: RollItem, _ size: RollPreview, _ urgency: RollUrgency) async throws -> Data { Data() }
    func files(_ item: RollItem, _ which: RollFile, progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        progress(1)
        return file.map { [$0] } ?? []
    }
    func inPlace(_ item: RollItem) async -> URL? { file }
    func copy(_ item: RollItem, _ which: RollFile, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        try await files(item, which, progress: progress)
    }
}

private final class StubWatcher: CameraWatching, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (
        continuations: [AsyncStream<[CameraPresence]>.Continuation](),
        buffered: [[CameraPresence]]()
    ))
    func presences() -> AsyncStream<[CameraPresence]> {
        AsyncStream { c in
            let replay = state.withLock { s -> [[CameraPresence]] in
                s.continuations.append(c)
                let items = s.buffered
                s.buffered = []
                return items
            }
            for list in replay { c.yield(list) }
        }
    }
    func yield(_ list: [CameraPresence]) {
        let targets = state.withLock { s -> [AsyncStream<[CameraPresence]>.Continuation] in
            if s.continuations.isEmpty { s.buffered.append(list); return [] }
            return s.continuations
        }
        for c in targets { c.yield(list) }
    }
}

private final class StubTrigger: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (
        continuations: [AsyncStream<Void>.Continuation](),
        pending: 0
    ))
    func stream() -> AsyncStream<Void> {
        AsyncStream { c in
            let count = state.withLock { s -> Int in
                s.continuations.append(c)
                let n = s.pending
                s.pending = 0
                return n
            }
            for _ in 0..<count { c.yield(()) }
        }
    }
    func fire() {
        let targets = state.withLock { s -> [AsyncStream<Void>.Continuation] in
            if s.continuations.isEmpty { s.pending += 1; return [] }
            return s.continuations
        }
        for c in targets { c.yield(()) }
    }
}

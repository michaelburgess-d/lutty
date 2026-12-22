import AVFoundation
import CoreImage
import Darwin
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ExportSetsTests {
    private func makeScratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-export-sets-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeQuadrantStill(to url: URL, width: Int = 64, height: Int = 36) throws {
        let engine = GradeEngine()
        let halfW = CGFloat(width / 2)
        let halfH = CGFloat(height / 2)
        let bottomLeft = CIImage(color: CIColor(red: 0.9, green: 0.1, blue: 0.1))
            .cropped(to: CGRect(x: 0, y: 0, width: halfW, height: halfH))
        let bottomRight = CIImage(color: CIColor(red: 0.1, green: 0.2, blue: 0.9))
            .cropped(to: CGRect(x: halfW, y: 0, width: CGFloat(width) - halfW, height: halfH))
        let topLeft = CIImage(color: CIColor(red: 0.1, green: 0.85, blue: 0.2))
            .cropped(to: CGRect(x: 0, y: halfH, width: halfW, height: CGFloat(height) - halfH))
        let topRight = CIImage(color: CIColor(red: 0.95, green: 0.85, blue: 0.1))
            .cropped(to: CGRect(x: halfW, y: halfH, width: CGFloat(width) - halfW, height: CGFloat(height) - halfH))
        let combined = topRight.composited(over: topLeft).composited(over: bottomRight).composited(over: bottomLeft)
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        try engine.context.writePNGRepresentation(of: combined, to: url, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }

    /// Export › Sets shows and Export uses the same set. A set that doesn't fit the current media kind isn't used just
    /// because it was the default or was chosen for another file; a deliberate Show All choice is kept.
    @Test func selectionResolvesToTheSetThatFitsTheMediaKind() {
        let prints = ExportSet(name: "Prints", members: [ExportSetMember(preset: "print-5x7", aspect: "keep")])
        let clips = ExportSet(name: "Clips", members: [ExportSetMember(preset: "youtube-1080p", aspect: "keep")])
        let sets = [prints, clips]
        #expect(prints.supports(.photo) && !prints.supports(.video))
        #expect(clips.supports(.video) && !clips.supports(.photo))
        #expect(ExportSet.sets(sets, matching: .video).map(\.id) == [clips.id])
        #expect(ExportSet.builtIn.allSatisfy { $0.supports(.photo) && $0.supports(.video) })

        // Prints was chosen for a photo; on a video, Clips is shown and used.
        #expect(ExportSet.resolveSelection(in: sets, selectedID: prints.id, mediaKind: .video, keepsUnmatchedChoice: false)?.id == clips.id)
        #expect(ExportSet.resolveSelection(in: sets, selectedID: nil, mediaKind: .video, keepsUnmatchedChoice: false)?.id == clips.id)
        // A fitting choice is kept.
        #expect(ExportSet.resolveSelection(in: sets, selectedID: prints.id, mediaKind: .photo, keepsUnmatchedChoice: false)?.id == prints.id)
        // A deliberate choice from Show All is kept even though it doesn't fit.
        #expect(ExportSet.resolveSelection(in: sets, selectedID: prints.id, mediaKind: .video, keepsUnmatchedChoice: true)?.id == prints.id)
        // Nothing fits: fall back to the chosen set, then the first set.
        #expect(ExportSet.resolveSelection(in: [prints], selectedID: prints.id, mediaKind: .video, keepsUnmatchedChoice: false)?.id == prints.id)
        #expect(ExportSet.resolveSelection(in: [prints], selectedID: UUID(), mediaKind: .video, keepsUnmatchedChoice: false)?.id == prints.id)
        #expect(ExportSet.resolveSelection(in: [], selectedID: nil, mediaKind: .photo, keepsUnmatchedChoice: false) == nil)
    }

    @Test func builtInsAndValidation() throws {
        #expect(ExportSet.builtIn.count == 2)
        for builtIn in ExportSet.builtIn {
            let validated = try builtIn.validated()
            #expect(validated.isBuiltIn)
            #expect(!validated.members.isEmpty)
        }
        #expect(ExportSet.validPresetIDs.contains("poster-frame"))
        #expect(!ExportSet.validPresetIDs.contains("prototype"))

        let trimmed = try ExportSet(
            name: "  My Pack  ",
            members: [ExportSetMember(preset: "poster-frame", aspect: "set")]
        ).validated()
        #expect(trimmed.name == "My Pack")

        #expect(throws: LuttyError.self) {
            try ExportSet(name: "   ", members: [ExportSetMember(preset: "poster-frame")]).validated()
        }
        #expect(throws: LuttyError.self) {
            try ExportSet(
                name: String(repeating: "a", count: ExportSet.maxNameLength + 1),
                members: [ExportSetMember(preset: "poster-frame")]
            ).validated()
        }
        #expect(throws: LuttyError.self) {
            try ExportSet(name: "Empty", members: []).validated()
        }
        #expect(throws: LuttyError.self) {
            let tooMany = (0..<(ExportSet.maxMemberCount + 1)).map { _ in ExportSetMember(preset: "poster-frame") }
            _ = try ExportSet(name: "Too Many", members: tooMany).validated()
        }
        #expect(throws: LuttyError.self) {
            try ExportSet(name: "Bad Preset", members: [ExportSetMember(preset: "not-a-preset")]).validated()
        }
        #expect(throws: LuttyError.self) {
            try ExportSet(name: "Prototype Preset", members: [ExportSetMember(preset: "prototype")]).validated()
        }
        #expect(throws: LuttyError.self) {
            try ExportSet(name: "Bad Aspect", members: [ExportSetMember(preset: "poster-frame", aspect: "stretch")]).validated()
        }
        #expect(throws: LuttyError.self) {
            let duplicateID = UUID()
            _ = try ExportSet(
                name: "Duplicate Member IDs",
                members: [
                    ExportSetMember(id: duplicateID, preset: "poster-frame"),
                    ExportSetMember(id: duplicateID, preset: "youtube-1080p"),
                ]
            ).validated()
        }
    }

    @Test func storePreservesUnknownPresetSetsAndFlagsCorruptEntries() throws {
        // 1. Unknown future-preset v1 set is preserved losslessly across save/remove.
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let setsURL = dir.appending(path: "sets.json")
        let knownID = UUID()
        let futureID = UUID()
        let payload = """
        {
          "version": 1,
          "sets": [
            {
              "id": "\(knownID.uuidString)",
              "name": "Known Pack",
              "isBuiltIn": false,
              "members": [
                {"id": "\(UUID().uuidString)", "preset": "poster-frame", "aspect": "set", "settings": {}}
              ]
            },
            {
              "id": "\(futureID.uuidString)",
              "name": "Future 8K Pack",
              "isBuiltIn": false,
              "futureField": {"nested": [1, 2, 3]},
              "members": [
                {"id": "\(UUID().uuidString)", "preset": "future-8k-master", "aspect": "set", "settings": {"codec": "av1"}}
              ]
            }
          ]
        }
        """
        try Data(payload.utf8).write(to: setsURL)
        let store = ExportSetStore(directory: dir)
        #expect(store.loadError == nil)
        #expect(store.userSets().map(\.name) == ["Known Pack"])

        // Attempting to overwrite the preserved unknown set name fails cleanly.
        #expect(throws: LuttyError.self) {
            try store.save(ExportSet(name: "Future 8K Pack", members: [ExportSetMember(preset: "poster-frame")]))
        }

        // Saving a new set and removing the known set must keep the future set verbatim on disk.
        _ = try store.save(ExportSet(name: "Second Pack", members: [ExportSetMember(preset: "instagram-feed")]))
        _ = try store.remove(id: knownID)
        let rawData = try Data(contentsOf: setsURL)
        let rawObj = try #require(try JSONSerialization.jsonObject(with: rawData) as? [String: Any])
        let rawSets = try #require(rawObj["sets"] as? [[String: Any]])
        let preserved = try #require(rawSets.first(where: { ($0["id"] as? String) == futureID.uuidString }))
        #expect((preserved["name"] as? String) == "Future 8K Pack")
        let futureField = try #require(preserved["futureField"] as? [String: Any])
        #expect((futureField["nested"] as? [Int]) == [1, 2, 3])

        // 2. Corrupt v1 entry (empty members / duplicate member IDs / prototype) sets loadError and refuses clobbering.
        for badJSON in [
            #"{"version":1,"sets":[{"id":"\#(UUID().uuidString)","name":"Empty","isBuiltIn":false,"members":[]}]}"#,
            #"{"version":1,"sets":[{"id":"\#(UUID().uuidString)","name":"Proto","isBuiltIn":false,"members":[{"id":"\#(UUID().uuidString)","preset":"prototype","aspect":"set","settings":{}}]}]}"#,
            #"{"version":1,"sets":[{"bad":"entry"}]}"#,
        ] {
            let badDir = try makeScratch()
            defer { try? FileManager.default.removeItem(at: badDir) }
            let badURL = badDir.appending(path: "sets.json")
            let badData = Data(badJSON.utf8)
            try badData.write(to: badURL)
            let badStore = ExportSetStore(directory: badDir)
            #expect(badStore.loadError != nil)
            #expect(throws: LuttyError.self) { try badStore.checkReadable() }
            #expect(throws: LuttyError.self) {
                try badStore.save(ExportSet(name: "Safe", members: [ExportSetMember(preset: "poster-frame")]))
            }
            #expect(try Data(contentsOf: badURL) == badData)
        }
    }

    @Test func quickExportValidationChecksExportSetMembersAndPresetSettings() throws {
        let validConfig = QuickExportConfiguration(
            preset: "youtube-1080p",
            aspect: "set",
            location: false,
            settings: [:],
            exportSetName: "Valid Set",
            exportSetMembers: [
                ExportSetMember(preset: "youtube-1080p", aspect: "set"),
                ExportSetMember(preset: "poster-frame", aspect: "keep"),
            ]
        )
        #expect(try QuickExportValidation.validate(validConfig, allowCreatableParent: true) == nil)

        let badPresetConfig = QuickExportConfiguration(
            preset: "youtube-1080p",
            aspect: "set",
            location: false,
            settings: [:],
            exportSetName: "Proto Set",
            exportSetMembers: [ExportSetMember(preset: "prototype", aspect: "set")]
        )
        #expect(throws: QuickExportValidationError.invalidPreset("prototype")) {
            try QuickExportValidation.validate(badPresetConfig, allowCreatableParent: true)
        }

        let badAspectConfig = QuickExportConfiguration(
            preset: "youtube-1080p",
            aspect: "set",
            location: false,
            settings: [:],
            exportSetName: "Bad Aspect Set",
            exportSetMembers: [ExportSetMember(preset: "poster-frame", aspect: "stretch")]
        )
        #expect(throws: QuickExportValidationError.invalidAspect("stretch")) {
            try QuickExportValidation.validate(badAspectConfig, allowCreatableParent: true)
        }

        let dupID = UUID()
        let dupMemberConfig = QuickExportConfiguration(
            preset: "youtube-1080p",
            aspect: "set",
            location: false,
            settings: [:],
            exportSetName: "Dup ID Set",
            exportSetMembers: [
                ExportSetMember(id: dupID, preset: "poster-frame", aspect: "set"),
                ExportSetMember(id: dupID, preset: "youtube-1080p", aspect: "set"),
            ]
        )
        #expect(throws: QuickExportValidationError.duplicateMemberID(dupID)) {
            try QuickExportValidation.validate(dupMemberConfig, allowCreatableParent: true)
        }

        // ProductionExport.validateSettings accepts valid preset settings and rejects mismatches.
        try ProductionExport.validateSettings(["format": "png", "longEdge": "1280", "time": "1.5"], forPreset: "poster-frame")
        try ProductionExport.validateSettings(["codec": "h264"], forPreset: "youtube-1080p")
        try ProductionExport.validateSettings(["format": "png", "bitDepth": "16"], forPreset: "custom")
        #expect(throws: LuttyError.self) {
            try ProductionExport.validateSettings(["format": "png"], forPreset: "youtube-1080p")
        }
        #expect(throws: LuttyError.self) {
            try ProductionExport.validateSettings(["time": "-1"], forPreset: "poster-frame")
        }
        #expect(throws: LuttyError.self) {
            try ProductionExport.validateSettings(["time": "nan"], forPreset: "poster-frame")
        }
        #expect(throws: LuttyError.self) {
            try ProductionExport.validateSettings(["time": "inf"], forPreset: "poster-frame")
        }
        #expect(throws: LuttyError.self) {
            try ProductionExport.validateSettings(["codec": "prores-422", "container": "mp4"], forPreset: "custom")
        }
    }

    @Test func storeCRUDPersistenceAndBuiltInProtection() throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ExportSetStore(directory: dir)
        #expect(store.loadError == nil)
        #expect(store.userSets().isEmpty)
        #expect(store.allSets().count == ExportSet.builtIn.count)

        let builtIn = try #require(store.set(named: "  video + vertical + poster "))
        #expect(builtIn.isBuiltIn)
        #expect(builtIn.members.map(\.preset) == ["youtube-1080p", "instagram-reel", "poster-frame"])

        // Built-in sets cannot be overwritten or removed.
        #expect(throws: LuttyError.self) {
            try store.save(ExportSet(name: "video + vertical + poster", members: [ExportSetMember(preset: "poster-frame")]))
        }
        #expect(throws: LuttyError.self) {
            try store.remove(named: "Social Photo Pack")
        }
        #expect(throws: LuttyError.self) {
            try store.remove(id: builtIn.id)
        }

        // Save custom sets and verify reload / persistence round-trip.
        let saved = try store.save(ExportSet(
            name: "Client Delivery",
            members: [
                ExportSetMember(preset: "youtube-1080p", aspect: "set"),
                ExportSetMember(preset: "poster-frame", aspect: "keep", settings: ["format": "png", "longEdge": "1280"]),
            ]
        ))
        #expect(!saved.isBuiltIn)
        #expect(store.userSets().count == 1)
        #expect(store.set(named: "CLIENT DELIVERY")?.id == saved.id)
        #expect(store.set(id: saved.id)?.members.count == 2)

        // Updating by name preserves ID and replaces members.
        let updated = try store.save(ExportSet(
            name: "client delivery",
            members: [ExportSetMember(preset: "instagram-feed", aspect: "set")]
        ))
        #expect(updated.id == saved.id)
        #expect(updated.members.map(\.preset) == ["instagram-feed"])

        let reloaded = ExportSetStore(directory: dir)
        #expect(reloaded.loadError == nil)
        #expect(reloaded.userSets().count == 1)
        #expect(reloaded.set(id: saved.id)?.members.map(\.preset) == ["instagram-feed"])

        // Remove unknown throws; remove custom succeeds and persists.
        #expect(throws: LuttyError.self) {
            try reloaded.remove(named: "Does Not Exist")
        }
        let removed = try reloaded.remove(named: "Client Delivery")
        #expect(removed?.id == saved.id)
        #expect(reloaded.userSets().isEmpty)

        try store.reload()
        #expect(store.userSets().isEmpty)
    }

    @Test func storeConcurrentWritesStayConsistent() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ExportSetStore(directory: dir)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for idx in 0..<12 {
                group.addTask {
                    _ = try store.save(ExportSet(
                        name: "Concurrent Set \(String(format: "%02d", idx))",
                        members: [ExportSetMember(preset: "poster-frame", aspect: "set")]
                    ))
                }
            }
            try await group.waitForAll()
        }

        let reloaded = ExportSetStore(directory: dir)
        #expect(reloaded.loadError == nil)
        #expect(reloaded.userSets().count == 12)
    }

    @Test func storeHardeningRefusesCorruptOversizedFutureAndFIFO() throws {
        // 1. Corrupt JSON
        let corruptDir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: corruptDir) }
        let corruptURL = corruptDir.appending(path: "sets.json")
        let corruptPayload = Data("{ not json".utf8)
        try corruptPayload.write(to: corruptURL)
        let corruptStore = ExportSetStore(directory: corruptDir)
        #expect(corruptStore.loadError != nil)
        #expect(throws: LuttyError.self) { try corruptStore.checkReadable() }
        #expect(throws: LuttyError.self) {
            try corruptStore.save(ExportSet(name: "New", members: [ExportSetMember(preset: "poster-frame")]))
        }
        // Corrupt file must not be clobbered.
        #expect(try Data(contentsOf: corruptURL) == corruptPayload)

        // 2. Oversized file (> 1 MiB)
        let bigDir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: bigDir) }
        let bigURL = bigDir.appending(path: "sets.json")
        try Data(repeating: 0x20, count: ExportSetStore.maximumFileBytes + 128).write(to: bigURL)
        let bigStore = ExportSetStore(directory: bigDir)
        #expect(bigStore.loadError?.contains("1 MiB") == true)
        #expect(throws: LuttyError.self) {
            try bigStore.save(ExportSet(name: "New", members: [ExportSetMember(preset: "poster-frame")]))
        }

        // 3. Future version
        let futureDir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: futureDir) }
        let futureURL = futureDir.appending(path: "sets.json")
        let futurePayload = Data(#"{"version":99,"sets":[]}"#.utf8)
        try futurePayload.write(to: futureURL)
        let futureStore = ExportSetStore(directory: futureDir)
        #expect(futureStore.loadError?.contains("version 99") == true)
        #expect(throws: LuttyError.self) {
            try futureStore.save(ExportSet(name: "New", members: [ExportSetMember(preset: "poster-frame")]))
        }
        #expect(try Data(contentsOf: futureURL) == futurePayload)

        // 4. Non-regular FIFO file must fail nonblockingly without hanging.
        let fifoDir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: fifoDir) }
        let fifoURL = fifoDir.appending(path: "sets.json")
        #expect(mkfifo(fifoURL.path, 0o600) == 0)
        let fifoStore = ExportSetStore(directory: fifoDir)
        #expect(fifoStore.loadError != nil)
        #expect(throws: LuttyError.self) { try fifoStore.checkReadable() }
    }

    @Test func groupSummaryProgressAndPartialFailure() {
        let groupID = UUID()

        let inProgress = ExportGroupSummary.summarize(id: groupID, name: "Launch Pack", items: [
            (.done, 1.0),
            (.rendering, 0.5),
            (.waiting, 0.0),
        ])
        #expect(inProgress.totalCount == 3)
        #expect(inProgress.completedCount == 1)
        #expect(inProgress.renderingCount == 1)
        #expect(inProgress.waitingCount == 1)
        #expect(!inProgress.isFinished)
        #expect(abs(inProgress.fraction - 0.5) < 1e-6)
        #expect(inProgress.statusText == "1 of 3 done")

        let partialFailure = ExportGroupSummary.summarize(id: groupID, name: "Launch Pack", items: [
            (.done, 1.0),
            (.failed, 0.2),
            (.done, 1.0),
        ])
        #expect(partialFailure.isFinished)
        #expect(partialFailure.completedCount == 2)
        #expect(partialFailure.failedCount == 1)
        #expect(abs(partialFailure.fraction - 1.0) < 1e-6)
        #expect(partialFailure.statusText == "2 done · 1 failed")

        let mixedActiveAndFailed = ExportGroupSummary.summarize(id: groupID, name: "Launch Pack", items: [
            (.failed, 0.0),
            (.rendering, .nan),
            (.cancelled, 0.0),
            (.waiting, 0.0),
        ])
        #expect(!mixedActiveAndFailed.isFinished)
        #expect(abs(mixedActiveAndFailed.fraction - 0.5) < 1e-6)
        #expect(mixedActiveAndFailed.statusText == "0 of 4 done · 1 failed · 1 cancelled")

        let allDone = ExportGroupSummary.summarize(id: groupID, name: "Launch Pack", items: [
            (.done, 1.0),
            (.done, 1.0),
        ])
        #expect(allDone.isFinished)
        #expect(allDone.statusText == "2 of 2 done")
    }

    /// Location became opt-in, but sets saved before then keep the behaviour they were saved with.
    @Test func savedMembersKeepTheLocationTheyWereSavedWith() throws {
        func decode(_ json: String) throws -> ExportSetMember {
            try JSONDecoder().decode(ExportSetMember.self, from: Data(json.utf8))
        }
        let id = UUID().uuidString
        let old = try decode(#"{"id": "\#(id)", "preset": "high-def-image"}"#)
        #expect(old.location == nil && old.includedLocationBeforeOptIn && old.defaultLocation(following: .omit))
        let oldWeb = try decode(#"{"id": "\#(id)", "preset": "web-2048"}"#)
        #expect(!oldWeb.defaultLocation(following: .omit))

        // Saving and reading it again changes nothing.
        let again = try JSONDecoder().decode(ExportSetMember.self, from: JSONEncoder().encode(old))
        #expect(again == old && again.defaultLocation(following: .omit))

        // A new member leaves location out, and still does after a save.
        let new = ExportSetMember(preset: "high-def-image", aspect: "keep")
        #expect(!new.defaultLocation(following: .omit))
        let newAgain = try JSONDecoder().decode(ExportSetMember.self, from: JSONEncoder().encode(new))
        #expect(newAgain == new && !newAgain.defaultLocation(following: .omit))

        // Choosing another preset drops the old default.
        var changed = old
        changed.preset = "web-2048"
        #expect(!changed.defaultLocation(following: .omit))
    }

    @Test func locationFollowsTheSettingUnlessTheMemberSays() {
        let quiet = ExportSetMember(preset: "web-2048")
        #expect(!quiet.defaultLocation(following: .omit))
        #expect(quiet.defaultLocation(following: .include))
        // The member's own choice wins over whatever the setting gives.
        let leavesOut = ExportSetMember(preset: "web-2048", location: false)
        #expect(!leavesOut.resolvedLocation(defaultLocation: leavesOut.defaultLocation(following: .include)))
        let includes = ExportSetMember(preset: "web-2048", location: true)
        #expect(includes.resolvedLocation(defaultLocation: includes.defaultLocation(following: .omit)))

        for definition in ExportPresetCatalog.all {
            #expect(!ExportSetMember.defaultLocation(forPreset: definition.id, following: .omit))
            // The prototype preset can't carry location.
            #expect(ExportSetMember.defaultLocation(forPreset: definition.id, following: .include)
                == (definition.id != "prototype"))
        }
        #expect(!ExportSetMember.defaultLocation(forPreset: "no-such-preset", following: .include))
    }

    @Test func quickExportConfigurationLegacyDecodeAndSetRoundTrip() throws {
        let legacyJSON = Data("""
        {
          "preset": "instagram-feed",
          "aspect": "keep",
          "location": false,
          "settings": {"autoFit8MB": "on"}
        }
        """.utf8)
        let legacy = try JSONDecoder().decode(QuickExportConfiguration.self, from: legacyJSON)
        #expect(!legacy.isExportSet)
        #expect(legacy.exportSetName == nil)
        #expect(legacy.exportSetMembers == nil)
        #expect(legacy.displayTitle == "Instagram Feed (4:5)")

        let setConfig = QuickExportConfiguration(
            preset: "youtube-1080p",
            aspect: "set",
            location: false,
            settings: [:],
            destination: URL(fileURLWithPath: "/tmp/out"),
            exportSetName: "Video + Vertical + Poster",
            exportSetMembers: ExportSet.builtIn[0].members
        )
        #expect(setConfig.isExportSet)
        #expect(setConfig.displayTitle == "Video + Vertical + Poster")
        let encoded = try JSONEncoder().encode(setConfig)
        let decoded = try JSONDecoder().decode(QuickExportConfiguration.self, from: encoded)
        #expect(decoded == setConfig)
        #expect(decoded.isExportSet)
        #expect(decoded.exportSetMembers?.count == 3)
    }

    @Test func posterFrameStillPlanningExportAndCropVariants() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appending(path: "quadrants.png")
        try writeQuadrantStill(to: source, width: 64, height: 36)

        #expect(try ProductionExport.outputExtensions(source: source, preset: "poster-frame") == ["jpg"])
        #expect(try ProductionExport.outputExtensions(source: source, preset: "poster-frame", settings: ["format": "png"]) == ["png"])
        #expect(throws: LuttyError.self) {
            try ProductionExport.outputExtensions(source: source, preset: "poster-frame", settings: ["format": "tiff"])
        }
        #expect(throws: LuttyError.self) {
            try ProductionExport.outputExtensions(source: source, preset: "poster-frame", settings: ["time": "-1"])
        }
        #expect(throws: LuttyError.self) {
            try ProductionExport.outputExtensions(source: source, preset: "poster-frame", settings: ["time": "nan"])
        }
        #expect(throws: LuttyError.self) {
            try ProductionExport.outputExtensions(source: source, preset: "poster-frame", settings: ["time": "inf"])
        }
        #expect(throws: LuttyError.self) {
            try ProductionExport.outputExtensions(source: source, preset: "poster-frame", settings: ["jpegQuality": "0.05"])
        }

        // Save distinct cropVariants for 16:9 (left-ish) and 9:16 (right-ish) and 4:5 (top-left).
        var grade = Grade()
        grade.crop = .original
        grade.cropRectangle = CGRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5) // current crop: bottom-left
        grade.cropVariants["16:9"] = CGRect(x: 0.0, y: 0.5, width: 0.5, height: 0.5) // top-left (16:9 in 64x36 = 32x18)
        grade.cropVariants["9:16"] = CGRect(x: 0.65, y: 0.0, width: 20.25 / 64.0, height: 1.0) // right strip (9:16 in 64x36)
        grade.cropVariants["4:5"] = CGRect(x: 0.1, y: 0.0, width: 28.8 / 64.0, height: 1.0) // 4:5 strip

        let posterJPG = dir.appending(path: "poster-16x9.jpg")
        let plan16x9 = try await ProductionExport.plan(
            source: source, grade: grade, destination: posterJPG,
            preset: "poster-frame", aspect: "set", settings: ["aspect": "16:9", "longEdge": "48"]
        )
        #expect(plan16x9.width == 48 && plan16x9.height == 27)
        #expect(plan16x9.codec == "jpeg")
        #expect(plan16x9.crop.minY >= 17) // used saved 16:9 variant in top half

        let storyJPG = dir.appending(path: "story.jpg")
        let plan9x16 = try await ProductionExport.plan(
            source: source, grade: grade, destination: storyJPG,
            preset: "instagram-story", aspect: "set"
        )
        #expect(plan9x16.width == 1080 && plan9x16.height == 1920)
        #expect(plan9x16.crop.minX >= 40) // used saved 9:16 variant on right side

        let feedJPG = dir.appending(path: "feed.jpg")
        let plan4x5 = try await ProductionExport.plan(
            source: source, grade: grade, destination: feedJPG,
            preset: "instagram-feed", aspect: "set"
        )
        #expect(plan4x5.width == 1080 && plan4x5.height == 1350)
        #expect(plan4x5.crop.minX <= 8) // used saved 4:5 variant near left

        // Fallback to current crop when no saved variant exists for 1:1 (or no aspect specified).
        let posterFallback = dir.appending(path: "poster-fallback.png")
        let planFallback = try await ProductionExport.plan(
            source: source, grade: grade, destination: posterFallback,
            preset: "poster-frame", aspect: "set", settings: ["format": "png"]
        )
        #expect(planFallback.codec == "png")
        #expect(planFallback.width == 32 && planFallback.height == 18) // matches current crop (0..0.5, 0..0.5)

        try await ProductionExport.run(
            source: source, grade: grade, destination: posterFallback,
            preset: "poster-frame", aspect: "set", includeLocation: false, settings: ["format": "png"]
        )
        let rendered = try GradeEngine().openStill(posterFallback)
        #expect(Int(rendered.extent.width) == 32 && Int(rendered.extent.height) == 18)
    }
}

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct ExportSetsMediaTests {
    private func makeScratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-export-sets-media-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Generates a tiny 1-second 128×72 clip with 3 distinct regions:
    /// top-left bright green (16:9 variant), bottom-left bright red (current-crop fallback), right half bright blue (9:16 variant).
    private func makeThreeColorClip(at url: URL) async throws {
        let width = 128
        let height = 72
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let engine = GradeEngine()
        let bottomLeftRed = CIImage(color: CIColor(red: 0.92, green: 0.12, blue: 0.12))
            .cropped(to: CGRect(x: 0, y: 0, width: width / 2, height: height / 2))
        let topLeftGreen = CIImage(color: CIColor(red: 0.12, green: 0.90, blue: 0.16))
            .cropped(to: CGRect(x: 0, y: height / 2, width: width / 2, height: height / 2))
        let rightBlue = CIImage(color: CIColor(red: 0.12, green: 0.22, blue: 0.92))
            .cropped(to: CGRect(x: width / 2, y: 0, width: width / 2, height: height))
        let frameImage = rightBlue.composited(over: topLeftGreen).composited(over: bottomLeftRed)
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))

        let pool = try #require(adaptor.pixelBufferPool)
        for index in 0..<24 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var pixelBuffer: CVPixelBuffer?
            #expect(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess)
            let buffer = try #require(pixelBuffer)
            engine.context.render(frameImage, to: buffer, bounds: frameImage.extent, colorSpace: GradeEngine.sRGB)
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 24)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    /// Generates a tiny 1.5-second 64×36 time-varying clip: 0.0–0.5s red, 0.5–1.0s green, 1.0–1.5s blue.
    private func makeTimeVaryingClip(at url: URL) async throws {
        let width = 64
        let height = 36
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let engine = GradeEngine()
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let red = CIImage(color: CIColor(red: 0.92, green: 0.12, blue: 0.12)).cropped(to: bounds)
        let green = CIImage(color: CIColor(red: 0.12, green: 0.90, blue: 0.16)).cropped(to: bounds)
        let blue = CIImage(color: CIColor(red: 0.12, green: 0.22, blue: 0.92)).cropped(to: bounds)

        let pool = try #require(adaptor.pixelBufferPool)
        for index in 0..<36 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            var pixelBuffer: CVPixelBuffer?
            #expect(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess)
            let buffer = try #require(pixelBuffer)
            let frameImage = index < 12 ? red : (index < 24 ? green : blue)
            engine.context.render(frameImage, to: buffer, bounds: bounds, colorSpace: GradeEngine.sRGB)
            #expect(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 24)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
    }

    private func sampleCenterRGB(_ image: CIImage) -> (r: UInt8, g: UInt8, b: UInt8) {
        let engine = GradeEngine()
        var pixel = [UInt8](repeating: 0, count: 4)
        let cx = floor(image.extent.midX)
        let cy = floor(image.extent.midY)
        pixel.withUnsafeMutableBytes { bytes in
            engine.context.render(
                image,
                toBitmap: bytes.baseAddress!,
                rowBytes: 4,
                bounds: CGRect(x: cx, y: cy, width: 1, height: 1),
                format: .RGBA8,
                colorSpace: GradeEngine.sRGB
            )
        }
        return (pixel[0], pixel[1], pixel[2])
    }

    @Test func threeOutputSetUsesDistinctCropVariantsAndNonCollidingNames() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clip = dir.appending(path: "clip.mov")
        try await makeThreeColorClip(at: clip)

        // Top-left (green) saved for 16:9; right half (blue) saved for 9:16; bottom-left (red) current-crop fallback.
        var grade = Grade()
        grade.crop = .original
        grade.cropRectangle = CGRect(x: 0.0, y: 0.0, width: 0.5, height: 0.5) // red bottom-left fallback for poster
        grade.cropVariants["16:9"] = CGRect(x: 0.0, y: 0.5, width: 0.5, height: 0.5) // green top-left 16:9 (64×36)
        grade.cropVariants["9:16"] = CGRect(x: 0.65, y: 0.0, width: 40.5 / 128.0, height: 1.0) // blue right 9:16

        let members = ExportSet.builtIn[0].members
        #expect(members.map(\.preset) == ["youtube-1080p", "instagram-reel", "poster-frame"])

        var names = ExportNames()
        var destinations: [String: URL] = [:]
        for member in members {
            let exts = try ProductionExport.outputExtensions(source: clip, preset: member.preset, settings: member.settings)
            #expect(exts.count == 1)
            let stem = clip.deletingPathExtension().lastPathComponent + "__" + member.preset
            let dest = names.allocate(dir.appending(path: "\(stem).\(exts[0])"))
            destinations[member.preset] = dest
            try await ProductionExport.run(
                source: clip,
                grade: grade,
                destination: dest,
                preset: member.preset,
                aspect: member.aspect,
                includeLocation: false,
                settings: member.settings
            )
        }

        // All 3 destinations are distinct and exist on disk.
        #expect(Set(destinations.values).count == 3)
        let ytURL = try #require(destinations["youtube-1080p"])
        let reelURL = try #require(destinations["instagram-reel"])
        let posterURL = try #require(destinations["poster-frame"])

        let engine = GradeEngine()
        let ytFrame = try await engine.videoFrame(from: ytURL, at: 0.2, input: .display).image
        let reelFrame = try await engine.videoFrame(from: reelURL, at: 0.2, input: .display).image
        let posterImage = try engine.openStill(posterURL)

        #expect(Int(ytFrame.extent.width) == 1920 && Int(ytFrame.extent.height) == 1080)
        #expect(Int(reelFrame.extent.width) == 1080 && Int(reelFrame.extent.height) == 1920)
        #expect(Int(posterImage.extent.width) == 64 && Int(posterImage.extent.height) == 36)

        let ytRGB = sampleCenterRGB(ytFrame)
        let reelRGB = sampleCenterRGB(reelFrame)
        let posterRGB = sampleCenterRGB(posterImage)
        // All 3 crops produce distinct primary colors: green (16:9), blue (9:16), red (current-crop fallback).
        #expect(ytRGB.g > 180 && ytRGB.r < 90 && ytRGB.b < 90, "ytRGB=\(ytRGB)")
        #expect(reelRGB.b > 180 && reelRGB.r < 90 && reelRGB.g < 90, "reelRGB=\(reelRGB)")
        #expect(posterRGB.r > 180 && posterRGB.g < 90 && posterRGB.b < 90, "posterRGB=\(posterRGB)")
    }

    @Test func posterFrameVideoTimeClampingCutsAndGaps() async throws {
        let dir = try makeScratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clip = dir.appending(path: "time-varying.mov")
        try await makeTimeVaryingClip(at: clip)

        let engine = GradeEngine()
        let baseGrade = Grade()

        // 1. Default (midpoint 0.75s) -> green
        let midOut = dir.appending(path: "mid.png")
        try await ProductionExport.run(
            source: clip, grade: baseGrade, destination: midOut,
            preset: "poster-frame", aspect: "keep", includeLocation: false, settings: ["format": "png"]
        )
        let midRGB = sampleCenterRGB(try engine.openStill(midOut))
        #expect(midRGB.g > 180 && midRGB.r < 90 && midRGB.b < 90, "midRGB=\(midRGB)")

        // 2. Explicit time (0.2s) -> red, and matches ProductionExport.posterVideoFrame
        let earlyOut = dir.appending(path: "early.png")
        try await ProductionExport.run(
            source: clip, grade: baseGrade, destination: earlyOut,
            preset: "poster-frame", aspect: "keep", includeLocation: false, settings: ["format": "png", "time": "0.2"]
        )
        let earlyRGB = sampleCenterRGB(try engine.openStill(earlyOut))
        #expect(earlyRGB.r > 180 && earlyRGB.g < 80 && earlyRGB.b < 80)
        let earlyPreview = try await ProductionExport.posterVideoFrame(source: clip, grade: baseGrade, settings: ["time": "0.2"])
        #expect(!earlyPreview.isGap)
        #expect(abs(earlyPreview.time - 0.2) < 1e-4)

        // 3. Time > duration clamps cleanly to the end -> blue
        let clampedOut = dir.appending(path: "clamped.png")
        try await ProductionExport.run(
            source: clip, grade: baseGrade, destination: clampedOut,
            preset: "poster-frame", aspect: "keep", includeLocation: false, settings: ["format": "png", "time": "99.0"]
        )
        let clampedRGB = sampleCenterRGB(try engine.openStill(clampedOut))
        #expect(clampedRGB.b > 180 && clampedRGB.r < 80 && clampedRGB.g < 80)

        // 4. Ripple-deleted first 0.5s: edited t=0.2s maps to source 0.7s -> green
        let asset = AVURLAsset(url: clip)
        let sourceDuration = try await asset.load(.duration)
        var cutGrade = Grade()
        cutGrade.timeline.rippleDelete = true
        let cutSplit = cutGrade.timeline.split(at: CMTime(value: 1, timescale: 2), sourceDuration: sourceDuration)
        let cutSecondID = try #require(cutSplit)
        let cutFirstID = try #require(cutGrade.timeline.segments(sourceDuration: sourceDuration.seconds).first?.id)
        #expect(cutFirstID != cutSecondID)
        let cutDeleted = cutGrade.timeline.delete(segmentID: cutFirstID, sourceDuration: sourceDuration.seconds)
        #expect(cutDeleted)
        let cutOut = dir.appending(path: "cut.png")
        try await ProductionExport.run(
            source: clip, grade: cutGrade, destination: cutOut,
            preset: "poster-frame", aspect: "keep", includeLocation: false, settings: ["format": "png", "time": "0.2"]
        )
        let cutRGB = sampleCenterRGB(try engine.openStill(cutOut))
        #expect(cutRGB.g > 180 && cutRGB.r < 90 && cutRGB.b < 90, "cutRGB=\(cutRGB)")

        // 5. Non-ripple gap over [0.5s, 1.0s): default midpoint (0.75s) lands inside gap -> black + isGap == true
        var gapGrade = Grade()
        gapGrade.timeline.rippleDelete = false
        let gapSplitStart = gapGrade.timeline.split(at: CMTime(value: 1, timescale: 2), sourceDuration: sourceDuration)
        let middleID = try #require(gapSplitStart)
        let gapSplitEnd = gapGrade.timeline.split(at: CMTime(value: 1, timescale: 1), sourceDuration: sourceDuration)
        _ = try #require(gapSplitEnd)
        let gapDeleted = gapGrade.timeline.delete(segmentID: middleID, sourceDuration: sourceDuration.seconds)
        #expect(gapDeleted)
        let gapPreview = try await ProductionExport.posterVideoFrame(source: clip, grade: gapGrade, settings: [:])
        #expect(gapPreview.isGap)
        let gapOut = dir.appending(path: "gap.png")
        try await ProductionExport.run(
            source: clip, grade: gapGrade, destination: gapOut,
            preset: "poster-frame", aspect: "keep", includeLocation: false, settings: ["format": "png"]
        )
        let gapRGB = sampleCenterRGB(try engine.openStill(gapOut))
        #expect(gapRGB.r < 15 && gapRGB.g < 15 && gapRGB.b < 15)
    }
}

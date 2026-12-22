import CoreImage
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyProject

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct Plan114ReusableEditsFoundationTests {

    // MARK: - 1. PortableEditRecipe v10 `.source` Group & Backwards Compatibility

    @Test func sourceGroupRoundTripsAtVersion10AndPreservesMinimalVersionWithoutSource() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-plan114-src-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cubeText = """
        TITLE "SLog3 Technical"
        LUT_3D_SIZE 2
        0 0 0
        1 0 0
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
        """
        let lutURL = dir.appending(path: "slog3-tech.cube")
        try cubeText.write(to: lutURL, atomically: true, encoding: .utf8)
        let techCube = try Cube(file: lutURL)

        var grade = Grade()
        grade.input = .slog3Cine
        grade.rendering = .punchy
        grade.technicalLook = techCube
        grade.layerStyles[lutURL.path] = techCube
        grade.picture.exposure = 0.25

        // Without `.source`, version stays minimal (v1 for plain picture).
        let pictureOnly = try PortableEditRecipe(name: "Picture Only", grade: grade, groups: [.picture])
        #expect(pictureOnly.version == 1)
        #expect(!pictureOnly.groups.contains(.source))

        // With `.source`, version bumps to 10 and encodes SourcePayload with LUT hash.
        let withSource = try PortableEditRecipe(name: "Log Base", grade: grade, groups: [.source, .picture])
        #expect(withSource.version == 10)
        #expect(withSource.groups == [.source, .picture])
        #expect(withSource.source?.input == .slog3Cine)
        #expect(withSource.source?.rendering == .punchy)
        #expect(withSource.source?.technicalLook == techCube.title)
        #expect(withSource.source?.technicalLookHash == (try PortableEditRecipe.styleFingerprint(of: lutURL)))

        let data = try JSONEncoder().encode(withSource)
        let decoded = try JSONDecoder().decode(PortableEditRecipe.self, from: data)
        #expect(decoded.version == 10)
        #expect(decoded == withSource)

        // Applying `.source` to a video resolves technicalLook by hash even if renamed on disk.
        let movedURL = dir.appending(path: "renamed-tech.cube")
        try cubeText.write(to: movedURL, atomically: true, encoding: .utf8)
        let preparedByHash = try decoded.prepared(
            groups: [.source],
            stylePaths: [movedURL.path],
            loadStyle: { try Cube(file: URL(fileURLWithPath: $0)) }
        )
        #expect(preparedByHash.applicableGroups(isVideo: true) == [.source])
        #expect(preparedByHash.applicableGroups(isVideo: false).isEmpty)

        let targetVideo = Grade()
        let appliedVideo = preparedByHash.applying(to: targetVideo, isVideo: true)
        #expect(appliedVideo.input == .slog3Cine)
        #expect(appliedVideo.rendering == .punchy)
        #expect(appliedVideo.technicalLook != nil)
        #expect(appliedVideo.layerStyles[movedURL.path] != nil)

        // Applying `.source` (log profile) to a still keeps the still's own input profile intact.
        let appliedStill = preparedByHash.applying(to: targetVideo, isVideo: false)
        #expect(appliedStill.input == .display)
        #expect(appliedStill.rendering == .standard)
        #expect(appliedStill.technicalLook == nil)

        // Missing technical LUT falls back cleanly to unresolvedTechnicalStyle instead of crashing.
        let preparedMissing = try decoded.prepared(groups: [.source], availableStyles: [:])
        let appliedMissing = preparedMissing.applying(to: targetVideo, isVideo: true)
        #expect(appliedMissing.input == .slog3Cine)
        #expect(appliedMissing.rendering == .punchy)
        #expect(appliedMissing.technicalLook == nil)
        #expect(appliedMissing.unresolvedTechnicalStyle == techCube.title)
    }

    @Test func sourceGroupRespectsCameraRawApplicabilityAndVersionValidation() throws {
        var rawGrade = Grade()
        rawGrade.input = .cameraRaw
        rawGrade.rendering = .neutral
        let rawRecipe = try PortableEditRecipe(name: "RAW Scene", grade: rawGrade, groups: [.source])
        let prepared = try rawRecipe.prepared(groups: [.source], availableStyles: [:])

        let arwURL = URL(fileURLWithPath: "/tmp/shot.ARW")
        let jpgURL = URL(fileURLWithPath: "/tmp/shot.jpg")
        let movURL = URL(fileURLWithPath: "/tmp/clip.mov")

        #expect(prepared.applicableGroups(isVideo: false, sourceURL: arwURL) == [.source])
        #expect(prepared.applicableGroups(isVideo: false, sourceURL: jpgURL).isEmpty)
        #expect(prepared.applicableGroups(isVideo: true, sourceURL: movURL).isEmpty)

        let appliedARW = prepared.applying(to: Grade(), sourceURL: arwURL)
        #expect(appliedARW.input == .cameraRaw)
        #expect(appliedARW.rendering == .neutral)

        let appliedJPG = prepared.applying(to: Grade(), sourceURL: jpgURL)
        #expect(appliedJPG.input == .display)

        // v10 envelope without `.source` downgrades to minimal version on decode.
        let v10WithoutSource = Data("""
            {"id":"942E1BCE-A060-46BA-A9C1-EC026E22DBBA","name":"Plain","picture":{"exposure":0.5},"version":10}
            """.utf8)
        let downgraded = try JSONDecoder().decode(PortableEditRecipe.self, from: v10WithoutSource)
        #expect(downgraded.version == 1)

        // Mislabelled v9 recipe carrying `source` payload is rejected in `prepared(...)`.
        let v9WithSource = Data("""
            {"id":"942E1BCE-A060-46BA-A9C1-EC026E22DBBA","name":"Bad","source":{"input":"slog3Cine","rendering":"punchy"},"version":9}
            """.utf8)
        let mislabelled = try JSONDecoder().decode(PortableEditRecipe.self, from: v9WithSource)
        #expect(throws: LuttyError.self) {
            _ = try mislabelled.prepared(groups: [.source], availableStyles: [:])
        }
    }

    // MARK: - 2. CustomAdjustmentStyle Hybrid Support & App-Wide CustomStyleStore

    @Test func customStyleBackwardsCompatibleV1AndHybridMakeLayer() throws {
        // Legacy v1 JSON without styleKey/texture/baseLayers decodes cleanly.
        let v1JSON = Data("""
            {
              "id": "11111111-1111-1111-1111-111111111111",
              "name": "Warm Glow",
              "adjustments": {"exposure": 0.3, "warmth": 0.2, "vignette": 0.4},
              "createdAt": 1000,
              "updatedAt": 1000
            }
            """.utf8)
        let legacy = try JSONDecoder().decode(CustomAdjustmentStyle.self, from: v1JSON)
        #expect(legacy.name == "Warm Glow")
        #expect(legacy.adjustments.exposure == 0.3)
        #expect(legacy.adjustments.vignette == 0)
        #expect(legacy.styleKey == nil)
        #expect(legacy.texture == nil)
        #expect(legacy.baseLayers == nil)
        #expect(legacy.isAdjustmentsOnly)
        #expect(!legacy.hasStyleOrTexture)

        // Hybrid Custom Style carrying styleKey + texture + adjustments.
        var adj = PictureAdjustments()
        adj.contrast = 0.15
        adj.vignette = 0.5
        let texture = StyleTexture(glow: 0.25, grain: 0.15, halation: 0.1)
        let hybrid = CustomAdjustmentStyle(
            name: "Film Hybrid",
            adjustments: adj,
            styleKey: StockLook.warm.rawValue,
            texture: texture
        )
        #expect(hybrid.hasStyleOrTexture)
        #expect(!hybrid.isAdjustmentsOnly)

        let layer = hybrid.makeLayer(mask: .brush, strength: 0.75)
        #expect(layer.isHybrid)
        #expect(layer.mask == .brush)
        #expect(layer.strength == 0.75)
        #expect(layer.styleKey == StockLook.warm.rawValue)
        #expect(layer.texture == texture)
        #expect(layer.adjustments?.contrast == 0.15)
        #expect(layer.adjustments?.vignette == 0)
        try layer.validateAdjustmentLayer()

        // Multi-LUT baseLayers sanitizes out non-whole layers and generates fresh IDs.
        let wholeA = StyleLayerDecision(name: "Base A", styleKey: StockLook.warm.rawValue, strength: 0.8, mask: .whole)
        let brushB = StyleLayerDecision(name: "Local Brush", styleKey: StockLook.cool.rawValue, strength: 1.0, mask: .brush)
        let multi = CustomAdjustmentStyle(name: "Stacked", baseLayers: [wholeA, brushB])
        #expect(multi.baseLayers?.count == 1)
        let built = multi.makeBaseLayers(strength: 0.5)
        #expect(built.count == 1)
        #expect(built[0].id != wholeA.id)
        #expect(built[0].mask == .whole)
        #expect(abs(built[0].strength - 0.4) < 1e-9)
    }

    @Test func customStyleStoreCRUDAndIdempotentLegacyMerge() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-plan114-cstyles-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = CustomStyleStore(directory: dir)
        #expect(store.load().isEmpty)

        var adj1 = PictureAdjustments()
        adj1.warmth = 0.2
        let s1 = CustomAdjustmentStyle(name: "Golden", adjustments: adj1, styleKey: StockLook.warm.rawValue)
        let afterUpsert = try store.upsert(s1)
        #expect(afterUpsert.count == 1)
        #expect(store.load().first?.styleKey == StockLook.warm.rawValue)

        let afterRename = try store.rename(id: s1.id, to: "Golden Hour")
        #expect(afterRename.first?.name == "Golden Hour")

        // Legacy merge: skips duplicate name (case-insensitive), imports new style, and is idempotent.
        var adj2 = PictureAdjustments()
        adj2.contrast = 0.25
        let legacyDupName = CustomAdjustmentStyle(name: "golden hour", adjustments: adj2)
        let legacyNew = CustomAdjustmentStyle(name: "Crisp Matte", adjustments: adj2)
        let merged1 = try store.mergeLegacyStyles([legacyDupName, legacyNew])
        #expect(merged1.count == 2)
        #expect(merged1.contains(where: { $0.id == legacyNew.id }))
        #expect(!merged1.contains(where: { $0.id == legacyDupName.id }))

        // Second merge is a no-op.
        let merged2 = try store.mergeLegacyStyles([legacyDupName, legacyNew])
        #expect(merged2.count == 2)

        // Removing a previously merged legacy style does not resurrect it on re-merge.
        let afterRemove = try store.remove(id: legacyNew.id)
        #expect(afterRemove.count == 1)
        let merged3 = try store.mergeLegacyStyles([legacyNew])
        #expect(merged3.count == 1)
    }

    @Test func restoringADeletedCustomStyleKeepsItsPlaceAndNeverOverwrites() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-style-restore-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CustomStyleStore(directory: dir)
        var warm = PictureAdjustments()
        warm.warmth = 0.2
        var crisp = PictureAdjustments()
        crisp.contrast = 0.3
        let first = CustomAdjustmentStyle(name: "First", adjustments: warm)
        let second = CustomAdjustmentStyle(name: "Second", adjustments: warm)
        let third = CustomAdjustmentStyle(name: "Third", adjustments: warm)
        try store.save([first, second, third])

        try store.remove(id: second.id)
        #expect(try store.restore(second, at: 1).map(\.id) == [first.id, second.id, third.id])
        // Pressing Undo twice adds nothing.
        #expect(try store.restore(second, at: 1).count == 3)

        // A style saved under the freed name since the delete keeps its name and its settings.
        try store.remove(id: second.id)
        let newer = CustomAdjustmentStyle(name: "second", adjustments: crisp)
        try store.upsert(newer)
        let styles = try store.restore(second, at: 1)
        #expect(styles.map(\.name) == ["First", "Second 2", "Third", "second"])
        #expect(styles.last?.adjustments.contrast == 0.3)

        // A place past the end, or a name already at the limit, still restores.
        try store.remove(id: third.id)
        #expect(try store.restore(third, at: 99).last?.id == third.id)
        let longName = String(repeating: "a", count: CustomAdjustmentStyle.maxNameLength)
        let long = CustomAdjustmentStyle(name: longName, adjustments: warm)
        try store.upsert(CustomAdjustmentStyle(name: longName, adjustments: crisp))
        let restoredLong = try store.restore(long, at: 0)
        #expect(restoredLong.first?.name.count == CustomAdjustmentStyle.maxNameLength)
        #expect(restoredLong.first?.name.hasSuffix(" 2") == true)
    }

    // MARK: - 3. App-Wide RecipeLibraryStore & SavedEditRecipe

    @Test func recipeLibraryStoreCRUDLookupAndLegacyImport() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-plan114-recipes-\(UUID())")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = RecipeLibraryStore(directory: dir)
        #expect(store.list().isEmpty)

        var grade = Grade()
        grade.picture.exposure = 0.35
        grade.picture.warmth = 0.12
        let r1 = try PortableEditRecipe(name: "Editorial Warm", grade: grade, groups: [.picture])
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let saved1 = try store.save(SavedEditRecipe(name: "Editorial Warm", recipe: r1, createdAt: t1, updatedAt: t1))
        #expect(FileManager.default.fileExists(atPath: store.fileURL(for: saved1.id).path))

        let r2 = try PortableEditRecipe(name: "Clean Cool", grade: grade, groups: [.picture])
        let t2 = Date(timeIntervalSince1970: 1_700_000_100)
        let saved2 = try store.save(SavedEditRecipe(name: "Clean Cool", recipe: r2, createdAt: t2, updatedAt: t2))

        // Sorted by updatedAt descending.
        let listed = store.list()
        #expect(listed.map(\.id) == [saved2.id, saved1.id])

        // Find by case-insensitive name and UUID.
        #expect(store.find(nameOrID: "editorial warm")?.id == saved1.id)
        #expect(store.find(nameOrID: saved2.id.uuidString)?.id == saved2.id)

        // Rename updates both SavedEditRecipe.name and recipe.name.
        let renamed = try store.rename(id: saved1.id, to: "Editorial Gold")
        #expect(renamed.name == "Editorial Gold")
        #expect(renamed.recipe.name == "Editorial Gold")
        #expect(store.find(nameOrID: "Editorial Gold")?.id == saved1.id)

        // Duplicate rename is rejected.
        #expect(throws: LuttyError.self) {
            _ = try store.rename(id: saved1.id, to: "clean cool")
        }

        // Remove deletes file.
        try store.remove(id: saved2.id)
        #expect(store.find(nameOrID: "Clean Cool") == nil)
        #expect(store.list().count == 1)

        // Idempotent legacy import.
        let legacyRecipe = try PortableEditRecipe(name: "Legacy Preset", grade: grade, groups: [.picture])
        let legacyEntry = SavedEditRecipe(name: "Legacy Preset", recipe: legacyRecipe)
        let firstCount = try store.importLegacyRecipesIfNeeded([legacyEntry])
        #expect(firstCount == 1)
        #expect(store.find(nameOrID: "Legacy Preset") != nil)
        let secondCount = try store.importLegacyRecipesIfNeeded([legacyEntry])
        #expect(secondCount == 0)

        // Removing an imported legacy recipe does not re-import it on subsequent migration call.
        try store.remove(id: legacyEntry.id)
        let thirdCount = try store.importLegacyRecipesIfNeeded([legacyEntry])
        #expect(thirdCount == 0)
        #expect(store.find(nameOrID: "Legacy Preset") == nil)
    }

    // MARK: - 4. Honest AutoBias in StyleControlsAuto & Enhance

    @Test func autoBiasAppliesSelectivelyWithClampingAndStepRounding() throws {
        let bias = try AutoBias(offsets: [
            .exposure: 0.23,    // exposure step is 0.05
            .warmth: 0.35,      // warmth step is 0.01
            .vibrance: 0.40,
            .saturation: 0.25,  // not a StyleAutoControl; must stay untouched
        ])

        var picture = PictureAdjustments()
        picture.exposure = 3.90
        picture.warmth = 0.20
        picture.vibrance = 0.10
        picture.saturation = 0.05

        // Tone-only shifts exposure (clamped to 4.0) and leaves warmth, vibrance, saturation alone.
        let toneOnly = bias.applying(to: picture, onlyControls: StyleAutoControl.tone)
        #expect(toneOnly.exposure == 4.0)
        #expect(toneOnly.warmth == 0.20)
        #expect(toneOnly.vibrance == 0.10)
        #expect(toneOnly.saturation == 0.05)

        // WB-only shifts warmth and leaves exposure, vibrance, saturation alone.
        let wbOnly = bias.applying(to: picture, onlyControls: StyleAutoControl.temperature)
        #expect(wbOnly.exposure == 3.90)
        #expect(wbOnly.warmth == 0.55)
        #expect(wbOnly.vibrance == 0.10)
        #expect(wbOnly.saturation == 0.05)

        // Step rounding on exposure (0.10 + 0.23 = 0.33 -> rounds to 0.35 on 0.05 step).
        var base = PictureAdjustments()
        base.exposure = 0.10
        let rounded = bias.applying(to: base, onlyControls: [.exposure])
        #expect(rounded.exposure == 0.35)
    }

    @Test func styleAutoEstimateAndEnhanceHonorAutoBiasByStepOwnership() async throws {
        var estAdjustments = PictureAdjustments()
        estAdjustments.exposure = 0.20
        estAdjustments.contrast = 0.10
        estAdjustments.warmth = -0.10
        estAdjustments.tint = 0.02
        estAdjustments.vibrance = 0.15
        let estimate = StyleAutoEstimate(
            method: .balanced,
            controls: StyleAutoMethod.balanced.controls,
            adjustments: estAdjustments,
            notes: [],
            measurement: .init(sampleCount: 1024, darkest: 0.1, shadows: 0.2, midtones: 0.45, brightest: 0.75, clipped: 0)
        )
        let bias = try AutoBias(offsets: [
            .exposure: 0.25,
            .warmth: 0.18,
            .vibrance: 0.10,
            .saturation: 0.30,
        ])

        // StyleAutoEstimate.applying with nil bias keeps exact estimate.
        let plain = estimate.applying(to: PictureAdjustments())
        #expect(plain.exposure == 0.20)
        #expect(plain.warmth == -0.10)
        #expect(plain.vibrance == 0.15)

        // StyleAutoEstimate.applying with bias shifts only requested & estimated controls.
        let biasedTone = estimate.applying(to: PictureAdjustments(), controls: StyleAutoControl.tone, autoBias: bias)
        #expect(biasedTone.exposure == 0.45)
        #expect(biasedTone.warmth == 0)
        #expect(biasedTone.vibrance == 0)
        #expect(biasedTone.saturation == 0)

        // `.levels` does not estimate `.vibrance`, so `.vibrance` bias is not applied.
        let levelsEst = StyleAutoEstimate(
            method: .levels,
            controls: StyleAutoMethod.levels.controls,
            adjustments: estAdjustments,
            notes: [],
            measurement: .init()
        )
        let biasedLevels = levelsEst.applying(to: PictureAdjustments(), controls: StyleAutoControl.all, autoBias: bias)
        #expect(biasedLevels.exposure == 0.45)
        #expect(biasedLevels.vibrance == 0)

        // Enhance.run applies autoBias selectively to enabled picture steps (.tone, .whiteBalance, .vibrance).
        let analyzers = Enhance.Analyzers(
            estimateStyleControls: { _, _, _ in estimate },
            frameAdvice: { _, _, _ in FrameAdvice(suggestion: nil, summary: "") },
            measureLoudness: { _, _, _ in .noAudio }
        )
        let stillURL = URL(fileURLWithPath: "/tmp/enhance-bias-test.jpg")

        let onlyWB = try await Enhance.run(
            Grade(),
            source: stillURL,
            options: Enhance.Options(steps: [.whiteBalance]),
            analyzers: analyzers,
            autoBias: bias
        )
        #expect(onlyWB.after.picture.warmth == 0.08)
        #expect(onlyWB.after.picture.exposure == 0)
        #expect(onlyWB.after.picture.vibrance == 0)

        let allThree = try await Enhance.run(
            Grade(),
            source: stillURL,
            options: Enhance.Options(steps: [.tone, .whiteBalance, .vibrance, .clarity], autoBias: bias),
            analyzers: analyzers
        )
        #expect(allThree.after.picture.exposure == 0.45)
        #expect(allThree.after.picture.warmth == 0.08)
        #expect(allThree.after.picture.vibrance == 0.25)
        #expect(allThree.after.picture.saturation == 0)
    }

    // MARK: - 5. Project Policy & Export Extensions

    @Test func mediaEditPolicyIncludesPickedAndReelCoverSettingsRoundTrip() throws {
        let policy = ProjectTabPolicy(kind: .mediaEdit)
        #expect(policy.allowedWorkflowRunScopes == ["current", "selected", "picked", "shown"])

        // Legacy ReelExportSettings JSON without cover fields decodes with safe defaults.
        let legacyReelJSON = Data(#"{"includeMetadata":true,"postCaption":"Hi"}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(ReelExportSettings.self, from: legacyReelJSON)
        #expect(!decodedLegacy.exportReelCover)
        #expect(decodedLegacy.coverTimeSeconds == nil)
        #expect(decodedLegacy.coverGridOffset == 0)

        // ReelExportSettings with cover fields round-trips and clamps coverGridOffset to -1...1.
        let reel = ReelExportSettings(
            filenameStem: "Trip",
            exportReelCover: true,
            coverTimeSeconds: 3.5,
            coverGridOffset: 2.4
        )
        #expect(reel.coverGridOffset == 1.0)
        let roundTripped = try JSONDecoder().decode(ReelExportSettings.self, from: JSONEncoder().encode(reel))
        #expect(roundTripped == reel)
        #expect(roundTripped.exportReelCover)
        #expect(roundTripped.coverTimeSeconds == 3.5)
        #expect(roundTripped.coverGridOffset == 1.0)

        // MediaEditExportSettings carouselSplitEnabled round-trips cleanly.
        var mediaEdit = MediaEditExportSettings()
        #expect(!mediaEdit.carouselSplitEnabled)
        mediaEdit.carouselSplitEnabled = true
        let decodedMedia = try JSONDecoder().decode(MediaEditExportSettings.self, from: JSONEncoder().encode(mediaEdit))
        #expect(decodedMedia.carouselSplitEnabled)
    }

    @Test func carouselDestinationHonorsProjectExportDestination() {
        let package = URL(fileURLWithPath: "/Users/test/Projects/Tokyo Shoot.luttyproj")
        let source = URL(fileURLWithPath: "/Users/test/Photos/IMG_0001.jpg")
        let files = [ProjectExportScopedFile(name: "IMG_0001.jpg", isVideo: false),
                     ProjectExportScopedFile(name: "IMG_0002.jpg", isVideo: false)]

        // 1. Saved project + default projectExportsFolder -> Exports/<Project>/<Project>-carousel/
        var savedCfg = ProjectExportConfiguration.defaultConfiguration(for: .mediaEdit)
        savedCfg.mediaEdit.mode = .carousel
        let savedPlan = ProjectExportPlan.resolveMediaEdit(
            projectName: "Tokyo Shoot", packageURL: package, isScratch: false, config: savedCfg,
            scopedFiles: files, currentFileName: "IMG_0001.jpg", exportSetName: nil, exportSetOutputCount: 0,
            photoPresetTitle: "Feed", videoPresetTitle: "Reel", activePresetTitle: "Feed"
        )
        #expect(savedPlan.destinationLabel == "Exports/Tokyo Shoot/Tokyo Shoot-carousel/")
        let savedURL = CarouselBatchPlan.destinationDirectory(
            configuration: savedCfg, projectName: "Tokyo Shoot", packageURL: package,
            isScratch: false, firstSourceURL: source
        )
        #expect(savedURL.path == "/Users/test/Projects/Exports/Tokyo Shoot/Tokyo Shoot-carousel")

        // 2. Scratch project -> export-carousel/
        let scratchPlan = ProjectExportPlan.resolveMediaEdit(
            projectName: "Untitled", packageURL: nil, isScratch: true, config: savedCfg,
            scopedFiles: files, currentFileName: "IMG_0001.jpg", exportSetName: nil, exportSetOutputCount: 0,
            photoPresetTitle: "Feed", videoPresetTitle: "Reel", activePresetTitle: "Feed"
        )
        #expect(scratchPlan.destinationLabel == "export-carousel/")
        let scratchURL = CarouselBatchPlan.destinationDirectory(
            configuration: savedCfg, projectName: "Untitled", packageURL: nil,
            isScratch: true, firstSourceURL: source
        )
        #expect(scratchURL.path == "/Users/test/Photos/export-carousel")

        // 3. Bundled example -> Documents/export-carousel/
        let examplePlan = ProjectExportPlan.resolveMediaEdit(
            projectName: "Examples", packageURL: nil, isScratch: true, config: savedCfg,
            scopedFiles: files, currentFileName: "IMG_0001.jpg", exportSetName: nil, exportSetOutputCount: 0,
            photoPresetTitle: "Feed", videoPresetTitle: "Reel", activePresetTitle: "Feed",
            isBundledExample: true
        )
        #expect(examplePlan.destinationLabel == "Documents/export-carousel/")

        // 4. Custom folder -> <CustomFolder>/
        var customCfg = savedCfg
        customCfg.destination = .customFolder(ProjectFolderRef(absolutePath: "/Volumes/Delivery/CarouselOut"))
        let customPlan = ProjectExportPlan.resolveMediaEdit(
            projectName: "Tokyo Shoot", packageURL: package, isScratch: false, config: customCfg,
            scopedFiles: files, currentFileName: "IMG_0001.jpg", exportSetName: nil, exportSetOutputCount: 0,
            photoPresetTitle: "Feed", videoPresetTitle: "Reel", activePresetTitle: "Feed"
        )
        #expect(customPlan.destinationLabel == "CarouselOut/")
        let customURL = CarouselBatchPlan.destinationDirectory(
            configuration: customCfg, projectName: "Tokyo Shoot", packageURL: package,
            isScratch: false, firstSourceURL: source
        )
        #expect(customURL.path == "/Volumes/Delivery/CarouselOut")

        // 5. Beside source -> export-carousel/ beside source
        var besideCfg = savedCfg
        besideCfg.destination = .besideSource
        let besidePlan = ProjectExportPlan.resolveMediaEdit(
            projectName: "Tokyo Shoot", packageURL: package, isScratch: false, config: besideCfg,
            scopedFiles: files, currentFileName: "IMG_0001.jpg", exportSetName: nil, exportSetOutputCount: 0,
            photoPresetTitle: "Feed", videoPresetTitle: "Reel", activePresetTitle: "Feed"
        )
        #expect(besidePlan.destinationLabel == "export-carousel/ beside source")
    }
}

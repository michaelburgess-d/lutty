import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyProject

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ReusableEditsTests {
    // MARK: - Recipes

    @Test func aRecipeCarriesTheLogProfileOnlyWhenAskedAndOnlyWhereItFits() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-recipe") { dir in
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

            // The Camera RAW profile only fits RAW photos.
            var rawGrade = Grade()
            rawGrade.input = .cameraRaw
            rawGrade.rendering = .neutral
            let raw = try PortableEditRecipe(name: "RAW Scene", grade: rawGrade, groups: [.source])
                .prepared(groups: [.source], availableStyles: [:])
            for (name, isVideo, input) in [("shot.ARW", false, InputProfile.cameraRaw), ("shot.jpg", false, .display),
                                           ("clip.mov", true, .display)] {
                let file = URL(fileURLWithPath: "/tmp/\(name)")
                #expect(raw.applicableGroups(isVideo: isVideo, sourceURL: file) == (input == .cameraRaw ? [.source] : []), "\(name)")
                let applied = raw.applying(to: Grade(), sourceURL: file)
                #expect(applied.input == input && applied.rendering == (input == .cameraRaw ? .neutral : .standard), "\(name)")
            }

            // A recipe that claims to be older than what it carries is refused.
            var mislabelled = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            mislabelled["version"] = 9
            let older = try JSONDecoder().decode(
                PortableEditRecipe.self, from: JSONSerialization.data(withJSONObject: mislabelled))
            #expect(throws: LuttyError.self) { _ = try older.prepared(groups: [.source], availableStyles: [:]) }
        }
    }

    // MARK: - Saved styles

    @Test func restoringADeletedCustomStyleKeepsItsPlaceAndNeverOverwrites() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-styles") { dir in
            let store = CustomStyleStore(directory: dir)
            var warm = PictureAdjustments()
            warm.warmth = 0.2
            var crisp = PictureAdjustments()
            crisp.contrast = 0.3
            let first = CustomAdjustmentStyle(name: "First", adjustments: warm, styleKey: StockLook.warm.rawValue)
            let second = CustomAdjustmentStyle(name: "Second", adjustments: warm)
            let third = CustomAdjustmentStyle(name: "Last", adjustments: warm)
            #expect(store.load().isEmpty)
            for style in [first, second, third] { try store.upsert(style) }
            try store.rename(id: third.id, to: "Third")
            #expect(store.load().map(\.name) == ["First", "Second", "Third"])
            #expect(store.load().map(\.styleKey) == [StockLook.warm.rawValue, nil, nil])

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
    }

    // MARK: - Saved recipes

    @Test func savedRecipesCanBeFoundRenamedAndRemoved() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-recipes") { dir in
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
        }
    }

    // MARK: - Auto Adjust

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
}

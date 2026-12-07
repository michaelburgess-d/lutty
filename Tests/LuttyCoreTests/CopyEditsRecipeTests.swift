import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CopyEditsRecipeTests {
    @Test func defaultPasteCopiesStylesPictureAndAuto() throws {
        var source = Grade()
        source.styleLayers = [
            StyleLayerDecision(name: "Brush", styleKey: StockLook.warm.rawValue, strength: 0.4, enabled: false,
                               mask: .inverseBrush,
                               strokes: [.init(points: [.init(x: 0.3, y: 0.4)], radius: 0.1)]),
            StyleLayerDecision(name: "Finish", styleKey: StockLook.cool.rawValue),
        ]
        source.picture.exposure = 0.5
        source.autoMode = .tone
        source.autoAdjustment = .init(mode: .tone, scope: .still, sampleCount: 1, exposureStops: 1)
        source.crop = .portrait
        source.audio.gainDB = 4
        source.textOverlays = [.init(kind: .watermark)]

        let copy = try PortableEditRecipe(copyingEditsFrom: source)
        let restored = try JSONDecoder().decode(PortableEditRecipe.self, from: JSONEncoder().encode(copy))
        #expect(restored.groups == Set(RecipeGroup.allCases).subtracting([.match, .retouch]))
        let prepared = try restored.prepared(groups: PortableEditRecipe.defaultCopyGroups, availableStyles: [:])

        var target = Grade()
        target.autoMode = .tone
        target.autoAdjustment = .init(mode: .tone, scope: .clip, sampleCount: 3, exposureStops: -1)
        target.input = .appleLog
        target.rendering = .punchy
        target.crop = .square
        target.audio.gainDB = -2
        target.textOverlays = [.init(kind: .title)]
        let cut = target.timeline.split(at: 0.5, sourceDuration: 1)
        #expect(cut != nil)

        let pasted = prepared.applying(to: target, isVideo: true)
        // Local brush layers are omitted on Copy/Paste instead of being promoted to `.whole`.
        let expectedStyles = [source.styleLayers[1]]
        #expect(pasted.styleLayers == expectedStyles)
        #expect(pasted.picture == source.picture)
        #expect(pasted.autoMode == .tone)
        #expect(pasted.autoAdjustment == nil)
        #expect(pasted.input == target.input && pasted.rendering == target.rendering)
        #expect(pasted.crop == target.crop)
        #expect(pasted.audio == target.audio && pasted.textOverlays == target.textOverlays)
        #expect(pasted.timeline == target.timeline)
    }

    @Test func specialPasteRefitsCropAndSkipsAudioOnStills() throws {
        var source = Grade()
        source.crop = .custom
        source.customCropRatio = 2
        let sourceRect = CGRect(x: 0, y: 0.25, width: 1, height: 0.5)
        source.cropRectangle = sourceRect
        source.geometry.flipHorizontal = true
        source.cropVariants = ["2:1": sourceRect]
        source.audio.gainDB = 4
        source.textOverlays = [.init(kind: .watermark)]

        let copy = try PortableEditRecipe(copyingEditsFrom: source, groups: [.crop, .audio, .text])
        let prepared = try copy.prepared(groups: copy.groups, availableStyles: [:])
        let audioOnly = try copy.prepared(groups: [.audio], availableStyles: [:])
        #expect(audioOnly.applicableGroups(isVideo: false).isEmpty)
        #expect(prepared.applicableGroups(isVideo: false) == [.crop, .text])
        #expect(prepared.applicableGroups(isVideo: true) == [.crop, .audio, .text])

        var target = Grade()
        target.geometry.quarterTurns = 1
        target.cropRectangle = CGRect(x: 0.2, y: 0, width: 0.6, height: 1)
        target.cropVariants = ["4:5": CGRect(x: 0, y: 0, width: 0.8, height: 1)]
        target.audio.gainDB = -2
        let still = prepared.applying(to: target, isVideo: false)
        let clip = prepared.applying(to: target, isVideo: true)
        #expect(still.crop == .custom && still.customCropRatio == 2)
        #expect(still.geometry == target.geometry && still.cropVariants == target.cropVariants)
        #expect(still.cropRectangle == nil)
        #expect(still.audio == target.audio && clip.audio == source.audio)
        #expect(still.textOverlays == source.textOverlays)

        for size in [CGSize(width: 64, height: 36), CGSize(width: 36, height: 64)] {
            let bounds = still.cropBounds(in: CGRect(origin: .zero, size: size))
            #expect(abs(bounds.width / bounds.height - 2) < 0.001)
        }
    }

    @Test func savedRecipeWithoutNewFieldsKeepsVersionAndAutoBehavior() throws {
        let fixture = Data("""
            {"version":1,"id":"942E1BCE-A060-46BA-A9C1-EC026E22DBBA","name":"Legacy","auto":"tone"}
            """.utf8)
        let legacy = try JSONDecoder().decode(PortableEditRecipe.self, from: fixture)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let sortedFixture = Data("""
            {"auto":"tone","id":"942E1BCE-A060-46BA-A9C1-EC026E22DBBA","name":"Legacy","version":1}
            """.utf8)
        #expect(try encoder.encode(legacy) == sortedFixture)

        var target = Grade()
        target.autoMode = .tone
        target.autoAdjustment = .init(mode: .tone, scope: .clip, sampleCount: 3)
        let applied = try legacy.applying(to: target, groups: [.auto], availableStyles: [:])
        #expect(applied.autoAdjustment == target.autoAdjustment)
        #expect(try PortableEditRecipe(copyingEditsFrom: target, groups: [.picture]).version == 1)
    }

    @Test func textPayloadValidatesDecodedOverlays() throws {
        var source = Grade()
        source.textOverlays = [.init(kind: .watermark)]
        let copy = try PortableEditRecipe(copyingEditsFrom: source, groups: [.text])
        #expect(copy.version == 3)
        let data = try JSONEncoder().encode(copy)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var overlays = try #require(object["text"] as? [[String: Any]])
        overlays[0]["start"] = 2.0
        overlays[0]["end"] = 1.0
        object["text"] = overlays
        let malformed = try JSONDecoder().decode(PortableEditRecipe.self,
                                                  from: JSONSerialization.data(withJSONObject: object))
        #expect(throws: LuttyError.self) { try malformed.prepared(groups: [.text], availableStyles: [:]) }
    }
}

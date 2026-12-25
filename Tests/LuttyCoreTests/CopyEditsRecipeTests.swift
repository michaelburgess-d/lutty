import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CopyEditsRecipeTests {
    @Test func defaultPasteCopiesStylesPictureAndAuto() throws {
        var source = Grade()
        source.lookLink = UUID()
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
        target.lookLink = UUID()

        let pasted = prepared.applying(to: target, isVideo: true)
        // Local brush layers are omitted on Copy/Paste instead of being promoted to `.whole`.
        let expectedStyles = [source.styleLayers[1]]
        #expect(pasted.styleLayers == expectedStyles)
        #expect(pasted.picture == source.picture)
        #expect(pasted.autoMode == .tone)
        #expect(pasted.autoAdjustment == nil)
        // A copy is independent: it neither brings a link nor takes the file's own away.
        #expect(pasted.lookLink == target.lookLink && prepared.applying(to: Grade(), isVideo: true).lookLink == nil)
        #expect(pasted.input == target.input && pasted.rendering == target.rendering)
        #expect(pasted.crop == target.crop)
        #expect(pasted.audio == target.audio && pasted.textOverlays == target.textOverlays)
        #expect(pasted.timeline == target.timeline)

        // Style & Send puts a look, Auto and a crop on a whole set. It replaces the look and keeps the person's own work.
        var worked = source
        worked.retouch = [try .init(center: .init(x: 0.5, y: 0.5), radius: 0.05, sourceOffset: .init(x: 0.2, y: 0))]
        worked.cropVariants = ["1:1": CGRect(x: 0.1, y: 0, width: 0.5, height: 1)]
        let look = Cube(stock: .warm)
        let styled = FinishEdit(look: .init((look, StockLook.warm.rawValue)), auto: true, crop: .square).applied(to: worked, subjects: nil)
        #expect(styled.styleLayers.map(\.styleKey) == [StockLook.warm.rawValue, StockLook.warm.rawValue])
        #expect(styled.styleLayers.last == source.styleLayers[0] && styled.finishLook { _ in nil } == .one(StockLook.warm.rawValue))
        #expect(styled.picture == source.picture && styled.retouch == worked.retouch && styled.textOverlays == source.textOverlays)
        #expect(styled.autoMode == .tone && styled.crop == .square && styled.cropRectangle == worked.cropVariants["1:1"])
        let plain = FinishEdit(look: .init(nil), auto: false, crop: .full).applied(to: styled, subjects: nil)
        #expect(plain.styleLayers == [source.styleLayers[0]] && plain.autoMode == .off && plain.finishCrop == .full)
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
}

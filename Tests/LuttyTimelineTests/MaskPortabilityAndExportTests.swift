import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyTimeline

/// Plan 15 Workstream C: copy/paste and recipe portability, export auto-track default,
/// brush history labels and shortcuts, hover audition parity, and NLE badge folding.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MaskPortabilityAndExportTests {
    private static let stroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.3, y: 0.4)], radius: 0.1)

    private static func smartPersonLayer() -> StyleLayerDecision {
        var config = SmartMaskConfig(
            kind: .person,
            instances: [1],
            sourceTime: 3.0,
            refinement: SmartMaskRefinement(feather: 0.15),
            trackedSegments: [UUID()]
        )
        config.excludedSegments = [UUID()]
        var layer = StyleLayerDecision(name: "Person Warm", styleKey: StockLook.warm.rawValue, strength: 0.7)
        SmartMaskEditing.apply(config, to: &layer)
        layer.strokes = [stroke]
        return layer
    }

    private static func sourceGrade() -> Grade {
        var grade = Grade()
        grade.styleLayers = [
            StyleLayerDecision(name: "Exit Sign", styleKey: StockLook.cool.rawValue, strength: 0.8,
                               mask: .brush, strokes: [stroke]),
            StyleLayerDecision(name: "Brush Out", styleKey: StockLook.warm.rawValue, strength: 0.5,
                               mask: .inverseBrush, strokes: [stroke]),
            StyleLayerDecision(name: "Global", styleKey: StockLook.warm.rawValue),
            smartPersonLayer(),
        ]
        return grade
    }

    @Test func copiedEditsOmitStaticBrushLayersInsteadOfPromotingToWhole() throws {
        let copy = try PortableEditRecipe(copyingEditsFrom: Self.sourceGrade(), groups: [.styles])
        let pasted = try copy.applying(to: Grade(), groups: [.styles], availableStyles: [:])

        #expect(pasted.styleLayers.map(\.name) == ["Global", "Person Warm"])
        #expect(!pasted.styleLayers.contains(where: { $0.mask.usesBrush }))
        #expect(pasted.styleLayers.allSatisfy { $0.strokes.isEmpty })
        #expect(pasted.styleLayers.allSatisfy { $0.brushTrack == nil })
        let smart = try #require(pasted.styleLayers.last)
        #expect(smart.mask == .smart)
        #expect(smart.smartMask?.instances == nil)
        #expect(smart.smartMask?.sourceTime == nil)
        #expect(smart.smartMask?.trackedSegments.isEmpty == true)
        #expect(smart.smartMask?.excludedSegments.isEmpty == true)
        #expect(smart.smartMask?.refinement.feather == 0.15)
    }

    @Test func savedRecipeStripsClipSpecificMaskDataAndStrokes() throws {
        let saved = try PortableEditRecipe(name: "Portrait Look", grade: Self.sourceGrade(), groups: [.styles])
        let roundTripped = try JSONDecoder().decode(PortableEditRecipe.self, from: JSONEncoder().encode(saved))
        let applied = try roundTripped.applying(to: Grade(), groups: [.styles], availableStyles: [:])

        #expect(applied.styleLayers.count == 4)
        #expect(applied.styleLayers[0].mask == .brush && applied.styleLayers[0].strokes.isEmpty)
        #expect(applied.styleLayers[1].mask == .inverseBrush && applied.styleLayers[1].strokes.isEmpty)
        #expect(applied.styleLayers.allSatisfy { $0.brushTrack == nil })
        let smart = try #require(applied.styleLayers.last)
        #expect(smart.smartMask?.instances == nil)
        #expect(smart.smartMask?.sourceTime == nil)
        #expect(smart.smartMask?.trackedSegments.isEmpty == true)
        #expect(smart.smartMask?.excludedSegments.isEmpty == true)
        #expect(smart.strokes.isEmpty)
    }

    @Test func sanitizedStyleLayersMatchCopyAndSavedModes() {
        let layers = Self.sourceGrade().styleLayers
        let copied = PortableEditRecipe.sanitizedStyleLayers(layers, copyingEdits: true)
        #expect(copied.count == 2)
        #expect(!copied.contains(where: { $0.mask.usesBrush }))

        let saved = PortableEditRecipe.sanitizedStyleLayers(layers, copyingEdits: false)
        #expect(saved.count == 4)
        #expect(saved.allSatisfy { $0.strokes.isEmpty && $0.brushTrack == nil })
        #expect(saved.last?.smartMask?.sourceTime == nil)
    }

    @Test func autoTrackMasksDefaultsOnForVideoExport() throws {
        let video = URL(fileURLWithPath: "/tmp/lutty-mask-portability-source.mov")
        let defaults = try ProductionExport.Configuration(source: video, preset: "instagram-story", settings: [:])
        #expect(defaults.autoTrackMasks)
        let off = try ProductionExport.Configuration(
            source: video, preset: "instagram-story", settings: ["autoTrackMasks": "off"]
        )
        #expect(!off.autoTrackMasks)
        let on = try ProductionExport.Configuration(
            source: video, preset: "instagram-story", settings: ["autoTrackMasks": "on"]
        )
        #expect(on.autoTrackMasks)
    }

    @Test func editHistoryLabelsBrushStrokeEdits() {
        let media = URL(fileURLWithPath: "/tmp/lutty-mask-history.jpg")
        func label(from before: Grade, to after: Grade) -> String {
            EditHistoryChange(media: media, before: before, after: after).inferredLabel
        }

        var brushBefore = Grade()
        brushBefore.styleLayers = [
            StyleLayerDecision(name: "Dodge", styleKey: StockLook.warm.rawValue, mask: .brush, strokes: []),
        ]
        var brushAfter = brushBefore
        brushAfter.styleLayers[0].strokes = [Self.stroke]
        #expect(label(from: brushBefore, to: brushAfter) == "Brush Stroke")

        var smartBefore = Grade()
        var smartLayer = Self.smartPersonLayer()
        smartLayer.strokes = []
        smartBefore.styleLayers = [smartLayer]
        var smartAfter = smartBefore
        smartAfter.styleLayers[0].strokes = [Self.stroke]
        #expect(label(from: smartBefore, to: smartAfter) == "Refine Mask Brush")

        var twoStrokes = brushBefore
        twoStrokes.styleLayers[0].strokes = [Self.stroke, Self.stroke]
        var oneStroke = brushBefore
        oneStroke.styleLayers[0].strokes = [Self.stroke]
        #expect(label(from: twoStrokes, to: oneStroke) == "Remove Last Stroke")
    }

    @Test func toggleBrushHasConflictFreeDefault() {
        #expect(ShortcutAction.toggleBrush.defaults == [ShortcutChord("k", .shift)])
        #expect(ShortcutAction.toggleBrush.scope == .styles)
        // The neighbours that ruled out plain K and B keep their bindings.
        #expect(ShortcutAction.stop.defaults == [ShortcutChord("k")])
        #expect(ShortcutAction.split.defaults == [ShortcutChord("b"), ShortcutChord("b", .command)])
        let profile = ShortcutProfile()
        #expect(profile.conflicts(for: ShortcutChord("k", .shift), assigning: .toggleBrush).isEmpty)
    }

    @Test func auditionMatchesMaskSemanticsWhileBrushing() {
        // Refining a smart-mask layer auditions the hovered style inside that layer's mask.
        var smart = StyleLayerDecision(name: "Warm Subject", styleKey: "warm")
        SmartMaskEditing.apply(SmartMaskConfig(kind: .subject), to: &smart)
        smart.strokes = [Self.stroke]
        let refined = StyleStackEditing.audition(
            key: "cool", name: "Cool", previewID: UUID(), brushTarget: smart.id, in: [smart]
        )
        #expect(refined.count == 1)
        #expect(refined[0].styleKey == "cool" && refined[0].mask == .smart && refined[0].enabled)

        // Painting an adjustment layer auditions the hovered style inside the mask while preserving adjustments (hybrid).
        var adjustments = PictureAdjustments()
        adjustments.exposure = 0.5
        let adjustment = StyleLayerDecision.adjustmentBrush(name: "Lift", adjustments: adjustments, mask: .brush)
        let hybridAudition = StyleStackEditing.audition(
            key: "cool", name: "Cool", previewID: UUID(), brushTarget: adjustment.id, in: [adjustment]
        )
        #expect(hybridAudition.count == 1)
        #expect(hybridAudition[0].styleKey == "cool" && hybridAudition[0].adjustments == adjustments && hybridAudition[0].isHybrid)

        // Painting a brush style layer still previews Original as the stack without that layer.
        let brush = StyleLayerDecision(name: "Warm Brush", styleKey: "warm", mask: .brush, strokes: [Self.stroke])
        let original = StyleStackEditing.audition(
            key: nil, name: "Original", previewID: UUID(), brushTarget: brush.id, in: [brush]
        )
        #expect(original.count == 1 && !original[0].enabled)
    }

    @Test func nleBadgesFoldMaskStateWithoutDuplicateBrushChips() throws {
        var grade = Grade()
        let painted = StyleLayerDecision(
            name: "Painted", styleKey: "warm", strength: 0.8, mask: .brush, strokes: [Self.stroke]
        )
        let unpainted = StyleLayerDecision(
            name: "Unpainted", styleKey: "cool", strength: 0.8, mask: .brush, strokes: []
        )
        let filled = StyleLayerDecision(
            name: "Filled", styleKey: "warm", strength: 0.8, mask: .inverseBrush, strokes: []
        )
        var smart = StyleLayerDecision(name: "Subject Warm", styleKey: "warm", strength: 0.9)
        SmartMaskEditing.apply(SmartMaskConfig(kind: .subject), to: &smart)
        grade.styleLayers = [painted, unpainted, filled, smart]

        let snapshot = SingleClipNLEAdapter.project(
            SingleClipNLEInput(isVideo: false, grade: grade, sourceDuration: 5)
        )
        let badges = snapshot.videoItems.flatMap(\.effects)

        #expect(!badges.contains { $0.label == "Brush" })
        #expect(!badges.contains { $0.id.hasPrefix("mask.") })
        #expect(!badges.contains { $0.category == .mask })
        for layer in grade.styleLayers {
            #expect(badges.count { $0.sourceEntityID == layer.id } == 1)
        }

        let paintedBadge = try #require(badges.first { $0.sourceEntityID == painted.id })
        #expect(paintedBadge.isActive && paintedBadge.detail.contains("1 stroke"))
        let unpaintedBadge = try #require(badges.first { $0.sourceEntityID == unpainted.id })
        #expect(!unpaintedBadge.isActive && unpaintedBadge.detail.contains("not painted"))
        let filledBadge = try #require(badges.first { $0.sourceEntityID == filled.id })
        #expect(filledBadge.isActive && filledBadge.detail.contains("fills frame"))
        let smartBadge = try #require(badges.first { $0.sourceEntityID == smart.id })
        #expect(smartBadge.isActive && smartBadge.detail.contains("Subject mask"))
    }
}

import Foundation
import LuttyCore
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EditHistoryTests {
    private let asset = URL(fileURLWithPath: "/clips/one.mov")
    private let other = URL(fileURLWithPath: "/clips/two.mov")

    @Test func tabUndoLeavesLaterIndependentFieldsUnchanged() throws {
        let initial = Grade()
        var styled = initial
        styled.styleLayers = [.init(name: "Warm", styleKey: "warm", strength: 0.42)]
        var cropped = styled
        cropped.crop = .square
        var history = EditHistory()
        let appliedStyle = history.record([.init(media: asset, before: initial, after: styled)], label: "Apply Warm", scope: .styles)
        let appliedCrop = history.record([.init(media: asset, before: styled, after: cropped)], label: "Square Crop", scope: .picture)
        #expect(appliedStyle)
        #expect(appliedCrop)

        let undo = try #require(history.perform(.undo, scope: .styles) { _ in cropped })
        let unstyled = try #require(undo.grades[asset])
        #expect(unstyled.styleLayers.isEmpty)
        #expect(unstyled.crop == .square)
        #expect(history.availability(.undo).entry?.label == "Square Crop")
        #expect(history.availability(.redo, scope: .styles).canApply)

        let redo = try #require(history.perform(.redo, scope: .styles) { _ in unstyled })
        #expect(redo.grades[asset]?.styleLayers == styled.styleLayers)
        #expect(redo.grades[asset]?.crop == .square)
    }

    @Test func timelineAndTimedTextAreHistoryDependenciesInBothDirections() throws {
        var history = EditHistory()
        let initial = Grade()
        var cut = initial
        #expect(cut.timeline.split(at: 1, sourceDuration: 4) != nil)
        var titled = cut
        var title = TextOverlay(kind: .title)
        title.start = 0.5
        title.end = 2
        titled.textOverlays = [title]

        history.record([.init(media: asset, before: initial, after: cut)], label: "Split", scope: .timeline)
        history.record([.init(media: asset, before: cut, after: titled)], label: "Title", scope: .text)
        #expect(history.availability(.undo, scope: .timeline).reason?.contains("Title") == true)
        #expect(history.perform(.undo, scope: .timeline) { _ in titled } == nil)

        let removeTitle = try #require(history.perform(.undo) { _ in titled })
        let removeCut = try #require(history.perform(.undo) { removeTitle.grades[$0] })
        #expect(removeCut.grades[asset]?.timeline.hasEdits == false)
        #expect(history.availability(.redo, scope: .text).reason?.contains("Split") == true)

        let redoID = try #require(history.choices(.redo).last?.id)
        let restored = try #require(history.perform(.redo, through: redoID) { removeCut.grades[$0] })
        #expect(restored.entries.map(\.label) == ["Split", "Title"])
        #expect(restored.grades[asset]?.textOverlays == [title])
        #expect(restored.grades[asset]?.timeline.segments(sourceDuration: 4).count == 2)
    }

    @Test func compoundChangesAreAtomicAndNewEditsClearRedo() throws {
        let initial = Grade()
        var batch = initial
        batch.crop = .square
        batch.styleLayers = [.init(name: "Warm", styleKey: "warm")]
        var history = EditHistory()
        history.record([
            .init(media: asset, before: initial, after: batch),
            .init(media: other, before: initial, after: batch)
        ], label: "Apply Recipe", scope: .batch)
        #expect(history.perform(.undo) { $0 == asset ? batch : initial } == nil)
        #expect(history.entries.last?.isApplied == true)

        let restored = try #require(history.perform(.undo) { _ in batch })
        #expect(restored.grades.count == 2)
        #expect(restored.grades[other]?.crop == .original)
        #expect(restored.grades[asset]?.styleLayers.isEmpty == true)

        var adjusted = initial
        adjusted.picture.warmth = 0.35
        history.record([.init(media: asset, before: initial, after: adjusted)], label: "Warmth", scope: .picture)
        #expect(history.entries.map(\.label) == ["Warmth"])
        #expect(history.choices(.redo).isEmpty)
    }

    @Test func coalescingPreservesOriginalValueAndBoundsTheJournal() throws {
        var history = EditHistory(limit: 2)
        let initial = Grade()
        var first = initial
        first.picture.exposure = 0.2
        var last = first
        last.picture.exposure = 0.7
        let start = ContinuousClock.now

        history.record([.init(media: asset, before: initial, after: first)], label: "Exposure", scope: .picture,
                       coalescingKey: "exposure", at: start)
        history.record([.init(media: asset, before: first, after: last)], label: "Exposure", scope: .picture,
                       coalescingKey: "exposure", at: start.advanced(by: .milliseconds(180)))
        #expect(history.entries.count == 1)
        let undo = try #require(history.perform(.undo) { _ in last })
        #expect(undo.grades[asset]?.picture == initial.picture)
        let redo = try #require(history.perform(.redo) { undo.grades[$0] })
        #expect(redo.grades[asset]?.picture == last.picture)

        var cropped = last
        cropped.crop = .square
        var titled = cropped
        titled.textOverlays = [TextOverlay(kind: .title)]
        history.record([.init(media: asset, before: last, after: cropped)], label: "Crop", scope: .picture)
        history.record([.init(media: asset, before: cropped, after: titled)], label: "Title", scope: .text)
        #expect(history.entries.map(\.label) == ["Crop", "Title"])
    }

    @Test func replayPreservesRuntimeStylesAndRipplePreference() throws {
        var history = EditHistory()
        let base = Grade()
        var preference = base
        preference.timeline.rippleDelete = false
        preference.layerStyles["imported"] = Cube(stock: .warm)
        let transient = EditHistoryChange(media: asset, before: base, after: preference)
        #expect(transient.inferredScope == nil)
        let recorded = history.record([transient], label: "Transient", scope: .timeline)
        #expect(!recorded)

        var cut = preference
        #expect(cut.timeline.split(at: 1.5, sourceDuration: 5) != nil)
        history.record([.init(media: asset, before: preference, after: cut)], label: "Split", scope: .timeline)
        #expect(history.entries.count == 1)

        cut.layerStyles["imported"] = Cube(stock: .cool)
        cut.timeline.rippleDelete = true
        let undo = try #require(history.perform(.undo) { _ in cut })
        #expect(undo.grades[asset]?.timeline.hasEdits == false)
        #expect(undo.grades[asset]?.timeline.rippleDelete == true)
        #expect(undo.grades[asset]?.layerStyles["imported"]?.title == "Cool")
    }
}

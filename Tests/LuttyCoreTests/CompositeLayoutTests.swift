import CoreGraphics
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CompositeLayoutTests {
    @Test func nineBuiltInLayoutsHaveUniqueIDsAndNumbers() throws {
        let layouts = CompositeLayout.builtIn
        #expect(layouts.count == 9)

        let expectedIDs = [
            "presenter",
            "presenter-thumbnail",
            "side-by-side",
            "screen",
            "picture-in-picture",
            "camera",
            "camera-panel",
            "two-up",
            "title-card",
        ]
        #expect(layouts.map(\.id) == expectedIDs)
        #expect(Set(layouts.map(\.id)).count == 9)
        #expect(layouts.map(\.number) == Array(1...9))
        #expect(Set(layouts.map(\.number)).count == 9)

        for id in expectedIDs {
            let found = try #require(CompositeLayout.builtIn(id: id))
            #expect(found.id == id)
            #expect(!found.name.isEmpty)
            #expect(!found.slots.isEmpty)
        }
        #expect(CompositeLayout.builtIn(id: "unknown") == nil)
    }

    @Test func resolvedFramesStayWithinCanvasAtMultipleAspectRatios() throws {
        let canvases: [(Double, Double)] = [
            (1920, 1080), // 16:9
            (1080, 1920), // 9:16
            (1080, 1080), // 1:1
        ]

        for layout in CompositeLayout.builtIn {
            for (width, height) in canvases {
                let resolved = layout.resolvedFrames(canvasWidth: width, canvasHeight: height)
                #expect(resolved.count == layout.slots.count)

                var previousZ = Int.min
                for (slot, rect) in resolved {
                    #expect(slot.zOrder >= previousZ)
                    previousZ = slot.zOrder

                    #expect(rect.width > 0)
                    #expect(rect.height > 0)
                    #expect(rect.minX >= -1e-6)
                    #expect(rect.minY >= -1e-6)
                    #expect(rect.maxX <= width + 1e-6)
                    #expect(rect.maxY <= height + 1e-6)
                }
            }
        }
    }

    @Test func circularSlotsStaySquareInPixelsAcrossAspectRatios() throws {
        let canvases: [(Double, Double)] = [
            (1920, 1080), // 16:9
            (1080, 1920), // 9:16
            (1080, 1080), // 1:1
        ]

        var circleSlotsChecked = 0
        for layout in CompositeLayout.builtIn {
            for (width, height) in canvases {
                for (slot, rect) in layout.resolvedFrames(canvasWidth: width, canvasHeight: height) {
                    if case .circle = slot.shape {
                        circleSlotsChecked += 1
                        #expect(abs(rect.width - rect.height) < 1e-9)
                        #expect(rect.width > 0)
                    }
                }
            }
        }
        // presenter, presenter-thumbnail, and screen each have a circle slot × 3 aspects = 9 checks
        #expect(circleSlotsChecked == 9)
    }

    @Test func codableRoundTripPreservesAllBuiltInLayouts() throws {
        let encoded = try JSONEncoder().encode(CompositeLayout.builtIn)
        let decoded = try JSONDecoder().decode([CompositeLayout].self, from: encoded)
        #expect(decoded == CompositeLayout.builtIn)
    }

    @Test func resolvedFramesUsesDeterministicTiebreakOnEqualZOrder() {
        let layout = CompositeLayout(
            id: "tie-test",
            name: "Tie Test",
            number: 10,
            slots: [
                CompositeSlot(role: .camera, frame: CompositeRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), zOrder: 1),
                CompositeSlot(role: .background, frame: .full, zOrder: 0),
                CompositeSlot(role: .focus, frame: CompositeRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5), zOrder: 1),
                CompositeSlot(role: .secondary, frame: CompositeRect(x: 0.7, y: 0.2, width: 0.2, height: 0.2), zOrder: 1),
                CompositeSlot(role: .card, frame: .full, zOrder: 0),
            ]
        )

        let resolved = layout.resolvedFrames(canvasWidth: 1000, canvasHeight: 500)
        // zOrder 0 slots preserve declaration order (background, card), then zOrder 1 slots (camera, focus, secondary).
        #expect(resolved.map { $0.0.role } == [.background, .card, .camera, .focus, .secondary])

        let zeroResolved = layout.resolvedFrames(canvasWidth: 0, canvasHeight: 500)
        #expect(zeroResolved.map { $0.0.role } == [.background, .card, .camera, .focus, .secondary])
    }
}

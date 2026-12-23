import CoreGraphics
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyComposite

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CompositeLayoutTests {
    @Test func builtInLayoutsFitEveryCanvasShape() throws {
        for layout in CompositeLayout.builtIn {
            try layout.validate()
            for (width, height) in [(1920.0, 1080.0), (1080.0, 1920.0), (1080.0, 1080.0)] {
                let place = "\(layout.id) on \(Int(width))x\(Int(height))"
                func frames(_ origin: CompositeCoordinateOrigin, snapped: Bool) -> [(slot: CompositeSlot, rect: CGRect)] {
                    layout.resolvedFrames(canvasWidth: width, canvasHeight: height, origin: origin, snapToPixels: snapped)
                        .map { ($0.0, $0.1) }
                }
                let exact = frames(.topLeft, snapped: false)
                #expect(exact.count == layout.slots.count && !exact.isEmpty, "\(place)")
                #expect(zip(exact, exact.dropFirst()).allSatisfy { $0.slot.zOrder <= $1.slot.zOrder }, "\(place)")
                for (top, bottom) in zip(exact, frames(.bottomLeft, snapped: false)) {
                    #expect(top.slot.id == bottom.slot.id, "\(place)")
                    #expect(abs(bottom.rect.minX - top.rect.minX) < 1e-9, "\(place)")
                    #expect(abs(bottom.rect.minY - (height - top.rect.maxY)) < 1e-9, "\(place)")
                    #expect(abs(bottom.rect.width - top.rect.width) < 1e-9, "\(place)")
                    #expect(abs(bottom.rect.height - top.rect.height) < 1e-9, "\(place)")
                    if case .circle = top.slot.shape {
                        #expect(abs(top.rect.width - top.rect.height) < 1e-9, "\(place)")
                    }
                }

                // Whole pixels, inside the canvas, from either origin.
                for (top, bottom) in zip(frames(.topLeft, snapped: true), frames(.bottomLeft, snapped: true)) {
                    for rect in [top.rect, bottom.rect] {
                        #expect(rect == CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(),
                                               width: rect.width.rounded(), height: rect.height.rounded()), "\(place)")
                        #expect(rect.width > 0 && rect.height > 0, "\(place)")
                        #expect(CGRect(x: 0, y: 0, width: width, height: height).contains(rect), "\(place)")
                        if case .circle = top.slot.shape {
                            #expect(rect.width == rect.height, "\(place)")
                        }
                    }
                    #expect(bottom.rect.minY == CGFloat(height) - top.rect.maxY, "\(place)")
                }
            }
        }
        let circles = CompositeLayout.builtIn.filter { layout in
            layout.slots.contains { if case .circle = $0.shape { true } else { false } }
        }
        #expect(circles.map(\.id) == ["presenter", "presenter-thumbnail", "screen"])

        // An upright canvas stacks its panels from the top, instead of squeezing them side by side.
        for (id, stack) in [("presenter", ["camera", "focus"]), ("side-by-side", ["camera", "focus"]),
                            ("two-up", ["focus", "secondary"])] {
            let layout = try #require(CompositeLayout.builtIn(id: id))
            let rects = try uprightFrames(layout, stack)
            #expect(rects[0].maxY < rects[1].minY, "\(id)")
            if id != "presenter" {
                #expect(rects.allSatisfy { $0.width >= 900 && $0.width / $0.height > 0.8 }, "\(id)")
            }
        }
        let thumbnail = try uprightFrames(#require(CompositeLayout.builtIn(id: "presenter-thumbnail")),
                                          ["camera", "secondary", "focus"])
        for (first, second) in [(0, 1), (0, 2), (1, 2)] {
            #expect(thumbnail[first].intersection(thumbnail[second]).isNull)
        }

        // A canvas that is nearly square still counts as wide or upright.
        #expect(CompositeAspectClass.classify(width: 1080, height: 1080) == .square)
        #expect(CompositeAspectClass.classify(width: 1200, height: 1000) == .landscape)
        #expect(CompositeAspectClass.classify(width: 800, height: 1000) == .portrait)
    }

    private func uprightFrames(_ layout: CompositeLayout, _ ids: [String]) throws -> [CGRect] {
        let frames = layout.resolvedFrames(canvasWidth: 1080, canvasHeight: 1920)
        return try ids.map { id in try #require(frames.first { $0.0.id == id }?.1) }
    }
}

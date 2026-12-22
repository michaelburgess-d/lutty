import CoreGraphics
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyComposite

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CompositeLayoutTests {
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

    @Test func aspectClassificationAndPortraitVariantsAreWellProportionedWithoutOverlap() throws {
        #expect(CompositeAspectClass.classify(width: 1920, height: 1080) == .landscape)
        #expect(CompositeAspectClass.classify(width: 1080, height: 1920) == .portrait)
        #expect(CompositeAspectClass.classify(width: 1080, height: 1080) == .square)
        #expect(CompositeAspectClass.classify(width: 1200, height: 1000) == .landscape)
        #expect(CompositeAspectClass.classify(width: 800, height: 1000) == .portrait)

        // All 9 built-in layouts validate cleanly and stay within 9:16 and 1:1 bounds.
        for layout in CompositeLayout.builtIn {
            try layout.validate()
            for (width, height) in [(1080.0, 1920.0), (1080.0, 1080.0)] {
                let resolved = layout.resolvedFrames(canvasWidth: width, canvasHeight: height)
                #expect(!resolved.isEmpty)
                for (_, rect) in resolved {
                    #expect(rect.width > 0)
                    #expect(rect.height > 0)
                    #expect(rect.minX >= -1e-6)
                    #expect(rect.minY >= -1e-6)
                    #expect(rect.maxX <= width + 1e-6)
                    #expect(rect.maxY <= height + 1e-6)
                }
            }
        }

        // Presenter on 9:16: camera circle sits cleanly above focus panel with zero overlap.
        let presenter = try #require(CompositeLayout.builtIn(id: "presenter"))
        let presenterPortrait = Dictionary(
            uniqueKeysWithValues: presenter.resolvedFrames(canvasWidth: 1080, canvasHeight: 1920)
                .map { ($0.0.id, $0.1) }
        )
        let presenterCamera = try #require(presenterPortrait["camera"])
        let presenterFocus = try #require(presenterPortrait["focus"])
        #expect(presenterCamera.intersection(presenterFocus).isNull)
        #expect(presenterCamera.maxY < presenterFocus.minY)
        #expect(abs(presenterCamera.width - presenterCamera.height) < 1e-9)

        // Presenter with thumbnail on 9:16: camera, secondary, and focus do not overlap.
        let presenterThumb = try #require(CompositeLayout.builtIn(id: "presenter-thumbnail"))
        let thumbPortrait = Dictionary(
            uniqueKeysWithValues: presenterThumb.resolvedFrames(canvasWidth: 1080, canvasHeight: 1920)
                .map { ($0.0.id, $0.1) }
        )
        let thumbCamera = try #require(thumbPortrait["camera"])
        let thumbSecondary = try #require(thumbPortrait["secondary"])
        let thumbFocus = try #require(thumbPortrait["focus"])
        #expect(thumbCamera.intersection(thumbFocus).isNull)
        #expect(thumbSecondary.intersection(thumbFocus).isNull)
        #expect(thumbCamera.intersection(thumbSecondary).isNull)

        // Side by side on 9:16: stacked vertically without narrow vertical slivers.
        let sideBySide = try #require(CompositeLayout.builtIn(id: "side-by-side"))
        let sbsPortrait = Dictionary(
            uniqueKeysWithValues: sideBySide.resolvedFrames(canvasWidth: 1080, canvasHeight: 1920)
                .map { ($0.0.id, $0.1) }
        )
        let sbsCamera = try #require(sbsPortrait["camera"])
        let sbsFocus = try #require(sbsPortrait["focus"])
        #expect(sbsCamera.intersection(sbsFocus).isNull)
        #expect(sbsCamera.maxY < sbsFocus.minY)
        #expect(sbsCamera.width >= 900)
        #expect(sbsFocus.width >= 900)
        #expect(sbsCamera.width / sbsCamera.height > 1.0)
        #expect(sbsFocus.width / sbsFocus.height > 0.8)

        // Two up on 9:16: stacked equal halves without narrow slivers.
        let twoUp = try #require(CompositeLayout.builtIn(id: "two-up"))
        let twoUpPortrait = Dictionary(
            uniqueKeysWithValues: twoUp.resolvedFrames(canvasWidth: 1080, canvasHeight: 1920)
                .map { ($0.0.id, $0.1) }
        )
        let twoUpFocus = try #require(twoUpPortrait["focus"])
        let twoUpSecondary = try #require(twoUpPortrait["secondary"])
        #expect(twoUpFocus.intersection(twoUpSecondary).isNull)
        #expect(twoUpFocus.maxY < twoUpSecondary.minY)
        #expect(abs(twoUpFocus.height - twoUpSecondary.height) < 1e-6)
        #expect(twoUpFocus.width >= 900)

        // aspectVariants encodes cleanly as a JSON object keyed by aspect class string (CodingKeyRepresentable).
        let encoded = try JSONEncoder().encode(presenter)
        let jsonObject = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let variantsObject = try #require(jsonObject["aspectVariants"] as? [String: Any])
        #expect(variantsObject["portrait"] is [Any])
    }

    @Test func coordinateOriginInvolutionAndPixelSnapping() throws {
        let canvases: [(Double, Double)] = [(1920, 1080), (1080, 1920), (1080, 1080)]
        for layout in CompositeLayout.builtIn {
            for (width, height) in canvases {
                let topLeft = layout.resolvedFrames(canvasWidth: width, canvasHeight: height, origin: .topLeft, snapToPixels: false)
                let bottomLeft = layout.resolvedFrames(canvasWidth: width, canvasHeight: height, origin: .bottomLeft, snapToPixels: false)
                #expect(topLeft.count == bottomLeft.count)
                for ((tlSlot, tlRect), (blSlot, blRect)) in zip(topLeft, bottomLeft) {
                    #expect(tlSlot.id == blSlot.id)
                    #expect(abs(blRect.minX - tlRect.minX) < 1e-9)
                    #expect(abs(blRect.minY - (CGFloat(height) - tlRect.maxY)) < 1e-9)
                    #expect(abs(blRect.width - tlRect.width) < 1e-9)
                    #expect(abs(blRect.height - tlRect.height) < 1e-9)

                    let roundTripped = PictureFit.flipped(blRect, height: CGFloat(height))
                    #expect(abs(roundTripped.minX - tlRect.minX) < 1e-9)
                    #expect(abs(roundTripped.minY - tlRect.minY) < 1e-9)
                    #expect(abs(roundTripped.width - tlRect.width) < 1e-9)
                    #expect(abs(roundTripped.height - tlRect.height) < 1e-9)
                }

                // Pixel snapping produces exact integer pixel coordinates inside canvas bounds for both origins.
                let snappedTL = layout.resolvedFrames(canvasWidth: width, canvasHeight: height, origin: .topLeft, snapToPixels: true)
                let snappedBL = layout.resolvedFrames(canvasWidth: width, canvasHeight: height, origin: .bottomLeft, snapToPixels: true)
                for ((slotTL, rectTL), (_, rectBL)) in zip(snappedTL, snappedBL) {
                    for rect in [rectTL, rectBL] {
                        #expect(rect.minX == rect.minX.rounded())
                        #expect(rect.minY == rect.minY.rounded())
                        #expect(rect.width == rect.width.rounded())
                        #expect(rect.height == rect.height.rounded())
                        #expect(rect.minX >= 0)
                        #expect(rect.minY >= 0)
                        #expect(rect.maxX <= CGFloat(width))
                        #expect(rect.maxY <= CGFloat(height))
                        if case .circle = slotTL.shape {
                            #expect(rect.width == rect.height)
                        }
                    }
                    #expect(rectBL.minY == CGFloat(height) - rectTL.maxY)
                }
            }
        }
    }

    @Test func optionalCompositorPropertiesRoundTripThroughJSON() throws {
        let slot = CompositeSlot(
            id: "camera-primary",
            role: .camera,
            frame: CompositeRect(x: 0.05, y: 0.05, width: 0.30, height: 0.30),
            shape: .rounded(cornerFraction: 0.08),
            fit: .fill,
            hasShadow: true,
            zOrder: 2,
            border: CompositeSlotBorder(widthFraction: 0.005, colorHex: "#FFFFFF"),
            shadow: CompositeSlotShadow(opacity: 0.4, blurFraction: 0.02, offsetYFraction: 0.01),
            isMirrored: true,
            anchor: CompositeSlotAnchor(x: 0.5, y: 0.35)
        )
        let layout = CompositeLayout(
            id: "custom-styled",
            name: "Custom Styled",
            number: 11,
            slots: [slot],
            aspectVariants: [
                .square: [slot],
            ]
        )
        try layout.validate()

        let data = try JSONEncoder().encode(layout)
        let decoded = try JSONDecoder().decode(CompositeLayout.self, from: data)
        #expect(decoded == layout)
        #expect(decoded.slots[0].id == "camera-primary")
        #expect(decoded.slots[0].border == CompositeSlotBorder(widthFraction: 0.005, colorHex: "#FFFFFF"))
        #expect(decoded.slots[0].shadow == CompositeSlotShadow(opacity: 0.4, blurFraction: 0.02, offsetYFraction: 0.01))
        #expect(decoded.slots[0].isMirrored == true)
        #expect(decoded.slots[0].anchor == CompositeSlotAnchor(x: 0.5, y: 0.35))
    }
}

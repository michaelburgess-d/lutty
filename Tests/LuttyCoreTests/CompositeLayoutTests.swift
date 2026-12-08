import CoreGraphics
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyComposite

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

    @Test func stableSlotIDsAndBackwardCompatibleDecode() throws {
        // Every built-in layout has unique, stable slot IDs across default slots and every aspect variant.
        for layout in CompositeLayout.builtIn {
            let defaultIDs = layout.slots.map(\.id)
            #expect(Set(defaultIDs).count == defaultIDs.count)
            #expect(defaultIDs.allSatisfy { !$0.isEmpty })
            for slot in layout.slots {
                #expect(slot.id == slot.role.rawValue)
            }
            if let variants = layout.aspectVariants {
                for (_, variantSlots) in variants {
                    let variantIDs = variantSlots.map(\.id)
                    #expect(Set(variantIDs).count == variantIDs.count)
                    #expect(variantIDs.allSatisfy { !$0.isEmpty })
                }
            }
        }

        // Legacy JSON omitting id, aspectVariants, border, shadow, isMirrored, anchor decodes cleanly.
        let legacyJSON = """
        {
            "id": "legacy-layout",
            "name": "Legacy",
            "number": 99,
            "slots": [
                {
                    "role": "background",
                    "frame": { "x": 0, "y": 0, "width": 1, "height": 1 },
                    "shape": { "kind": "rectangle" },
                    "fit": "fill",
                    "hasShadow": false,
                    "zOrder": 0
                },
                {
                    "role": "camera",
                    "frame": { "x": 0.05, "y": 0.05, "width": 0.25, "height": 0.25 },
                    "shape": { "kind": "circle" },
                    "fit": "fill",
                    "hasShadow": true,
                    "zOrder": 1
                }
            ]
        }
        """
        let decoded = try JSONDecoder().decode(CompositeLayout.self, from: Data(legacyJSON.utf8))
        #expect(decoded.aspectVariants == nil)
        #expect(decoded.slots.count == 2)
        #expect(decoded.slots[0].id == "background")
        #expect(decoded.slots[1].id == "camera")
        #expect(decoded.slots[1].isMirrored == false)
        #expect(decoded.slots[1].border == nil)
        #expect(decoded.slots[1].shadow == nil)
        #expect(decoded.slots[1].anchor == nil)
        try decoded.validate()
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

    @Test func invalidCodablePayloadsAndDuplicateSlotIDsAreRejected() throws {
        let nonConformingDecoder = JSONDecoder()
        nonConformingDecoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "Infinity",
            negativeInfinity: "-Infinity",
            nan: "NaN"
        )

        // Negative width / height rejected on decode.
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(
                CompositeRect.self,
                from: Data(#"{"x":0,"y":0,"width":-0.1,"height":0.5}"#.utf8)
            )
        }
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(
                CompositeRect.self,
                from: Data(#"{"x":0,"y":0,"width":0.5,"height":-0.2}"#.utf8)
            )
        }

        // NaN and Infinity coordinates rejected on decode.
        #expect(throws: DecodingError.self) {
            _ = try nonConformingDecoder.decode(
                CompositeRect.self,
                from: Data(#"{"x":"NaN","y":0,"width":0.5,"height":0.5}"#.utf8)
            )
        }
        #expect(throws: DecodingError.self) {
            _ = try nonConformingDecoder.decode(
                CompositeRect.self,
                from: Data(#"{"x":0,"y":"Infinity","width":0.5,"height":0.5}"#.utf8)
            )
        }

        // Negative cornerFraction rejected on decode.
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(
                CompositeSlotShape.self,
                from: Data(#"{"kind":"rounded","cornerFraction":-0.05}"#.utf8)
            )
        }

        // Out-of-range shadow opacity, negative blur, invalid border, out-of-range anchor rejected.
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(
                CompositeSlotShadow.self,
                from: Data(#"{"opacity":1.5,"blurFraction":0.02,"offsetYFraction":0.01}"#.utf8)
            )
        }
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(
                CompositeSlotShadow.self,
                from: Data(#"{"opacity":0.3,"blurFraction":-0.01,"offsetYFraction":0.01}"#.utf8)
            )
        }
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(
                CompositeSlotBorder.self,
                from: Data(##"{"widthFraction":-0.01,"colorHex":"#FFFFFF"}"##.utf8)
            )
        }
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(
                CompositeSlotAnchor.self,
                from: Data(#"{"x":1.2,"y":0.5}"#.utf8)
            )
        }

        // validate() catches duplicate slot IDs and empty layout ID.
        let duplicateSlotsLayout = CompositeLayout(
            id: "dup-test",
            name: "Duplicate",
            number: 12,
            slots: [
                CompositeSlot(id: "cam", role: .camera, frame: CompositeRect(x: 0, y: 0, width: 0.5, height: 0.5)),
                CompositeSlot(id: "cam", role: .focus, frame: CompositeRect(x: 0.5, y: 0, width: 0.5, height: 0.5)),
            ]
        )
        #expect(throws: CompositeLayoutValidationError.duplicateSlotID(id: "cam", scope: "default slots")) {
            try duplicateSlotsLayout.validate()
        }

        let emptyIDLayout = CompositeLayout(
            id: "   ",
            name: "Empty",
            number: 13,
            slots: []
        )
        #expect(throws: CompositeLayoutValidationError.emptyLayoutID) {
            try emptyIDLayout.validate()
        }
    }
}

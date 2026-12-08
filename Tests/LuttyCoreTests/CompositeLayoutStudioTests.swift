import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import ScreenCaptureKit
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore
@testable import LuttyRecord
@testable import LuttyComposite
@testable import LuttyProject
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CompositeLayoutStudioTests {
    // MARK: - Helpers

    private static func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir
    }

    private static func renderRGBA8(of image: CIImage, canvas: CGRect, engine: GradeEngine) -> [UInt8] {
        let width = Int(canvas.width)
        let height = Int(canvas.height)
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        engine.context.render(
            image,
            toBitmap: &rgba,
            rowBytes: width * 4,
            bounds: canvas,
            format: .RGBA8,
            colorSpace: GradeEngine.rec709
        )
        return rgba
    }

    private static func sampleTopLeftRGBA(
        in rgba: [UInt8],
        width: Int,
        height: Int,
        nx: Double,
        ny: Double
    ) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        let x = min(width - 1, max(0, Int((nx * Double(width)).rounded(.down))))
        let yRow = min(height - 1, max(0, Int((ny * Double(height)).rounded(.down))))
        let offset = (yRow * width + x) * 4
        return (rgba[offset], rgba[offset + 1], rgba[offset + 2], rgba[offset + 3])
    }

    /// Writes a synthetic RGBA PNG of `size × size` with a pure-red circular ring (between `innerRadiusFrac`
    /// and `outerRadiusFrac` of half-width) and strictly transparent (`alpha == 0`) interior cutout!
    private static func writeAlphaCutoutRedRingPNG(
        to url: URL,
        size: Int = 128,
        innerRadiusFrac: Double = 0.80,
        outerRadiusFrac: Double = 0.98
    ) throws {
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        let center = Double(size) * 0.5
        let half = Double(size) * 0.5
        let innerR = half * innerRadiusFrac
        let outerR = half * outerRadiusFrac

        for y in 0..<size {
            for x in 0..<size {
                let dx = (Double(x) + 0.5) - center
                let dy = (Double(y) + 0.5) - center
                let dist = hypot(dx, dy)
                let idx = (y * size + x) * 4
                if dist >= innerR && dist <= outerR {
                    bytes[idx + 0] = 255 // R
                    bytes[idx + 1] = 0   // G
                    bytes[idx + 2] = 0   // B
                    bytes[idx + 3] = 255 // A
                } else {
                    // Strictly transparent interior cutout & exterior
                    bytes[idx + 0] = 0
                    bytes[idx + 1] = 0
                    bytes[idx + 2] = 0
                    bytes[idx + 3] = 0
                }
            }
        }

        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let cgImage: CGImage = try bytes.withUnsafeMutableBytes { rawBuf in
            guard let ctx = CGContext(
                data: rawBuf.baseAddress,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: size * 4,
                space: GradeEngine.sRGB,
                bitmapInfo: bitmapInfo
            ), let img = ctx.makeImage() else {
                throw LuttyError.message("Could not construct synthetic ring CGImage.")
            }
            return img
        }

        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Could not create PNG destination.")
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw LuttyError.message("Could not finalize synthetic ring PNG.")
        }
    }

    private static func writeSolidSquarePNG(
        to url: URL,
        size: Int = 32,
        r: UInt8,
        g: UInt8,
        b: UInt8,
        a: UInt8 = 255
    ) throws {
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        for i in 0..<(size * size) {
            bytes[i * 4 + 0] = r
            bytes[i * 4 + 1] = g
            bytes[i * 4 + 2] = b
            bytes[i * 4 + 3] = a
        }
        let cgImage: CGImage = try bytes.withUnsafeMutableBytes { rawBuf in
            guard let ctx = CGContext(
                data: rawBuf.baseAddress,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: size * 4,
                space: GradeEngine.sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ), let img = ctx.makeImage() else {
                throw LuttyError.message("Could not construct solid test CGImage.")
            }
            return img
        }
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Could not create PNG destination.")
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw LuttyError.message("Could not finalize solid PNG.")
        }
    }

    private final class StubScreenAuthorizer: RecordCapturePermissionAuthorizer, @unchecked Sendable {
        let status: RecordCaptureAuthorizationStatus
        init(status: RecordCaptureAuthorizationStatus) { self.status = status }
        func authorizationStatus(for stream: RecordStreamKind) -> RecordCaptureAuthorizationStatus { status }
        func requestAccess(for stream: RecordStreamKind) async -> Bool { status == .authorized }
    }

    // MARK: - 1. Backwards Compatibility & Validation

    @Test func legacyV1AndV2JSONDecodeIdenticallyWithDefaultsAndZIndexAlias() throws {
        // Legacy v1/v2 JSON omitting id, visualBorder, styleID, opacity, backdropStyle, isLocked, isHidden, customParts
        // and using legacy "zIndex" alias + "squircle" without cornerFraction.
        let legacyJSON = """
        {
          "id": "legacy-studio",
          "name": "Legacy Studio",
          "number": 11,
          "slots": [
            {
              "role": "background",
              "frame": { "x": 0, "y": 0, "width": 1, "height": 1 },
              "shape": { "kind": "rectangle" },
              "zIndex": 0
            },
            {
              "id": "camera-main",
              "role": "camera",
              "frame": { "x": 0.05, "y": 0.05, "width": 0.25, "height": 0.35 },
              "shape": { "kind": "squircle" },
              "fit": "fill",
              "hasShadow": true,
              "zIndex": 7
            }
          ]
        }
        """

        let decoded = try JSONDecoder().decode(CompositeLayout.self, from: Data(legacyJSON.utf8))
        try decoded.validate()
        #expect(decoded.customParts == nil)
        #expect(decoded.slots.count == 2)

        let bg = decoded.slots[0]
        #expect(bg.id == "background")
        #expect(bg.zOrder == 0)
        #expect(bg.isLocked == false)
        #expect(bg.isHidden == false)
        #expect(bg.visualBorder == nil)
        #expect(bg.styleID == nil)
        #expect(bg.opacity == nil)
        #expect(bg.effectiveOpacity == 1.0)
        #expect(bg.backdropStyle == nil)

        let cam = decoded.slots[1]
        #expect(cam.id == "camera-main")
        #expect(cam.zOrder == 7)
        #expect(cam.shape == .squircle(cornerFraction: 0.18))
        #expect(cam.isLocked == false)
        #expect(cam.isHidden == false)

        // Encoding writes canonical zOrder (not zIndex) and round-trips identically.
        let reencoded = try JSONEncoder().encode(decoded)
        let roundTripped = try JSONDecoder().decode(CompositeLayout.self, from: reencoded)
        #expect(roundTripped == decoded)
        let rawObj = try #require(JSONSerialization.jsonObject(with: reencoded) as? [String: Any])
        let rawSlots = try #require(rawObj["slots"] as? [[String: Any]])
        #expect(rawSlots[1]["zOrder"] as? Int == 7)
        #expect(rawSlots[1]["zIndex"] == nil)
    }

    @Test func layoutValidationRejectsDuplicateCrossLayerIDsAndOutOfRangeValues() throws {
        let base = try #require(CompositeLayout.builtIn(id: "presenter"))

        // Duplicate ID between slot "camera" and customPart "camera"
        var dupLayout = base
        dupLayout.customParts = [
            CompositeOverlayPart(
                id: "camera",
                name: "Colliding Badge",
                content: .text(CompositeOverlayTextSpec(text: "Hello")),
                frame: CompositeRect(x: 0.1, y: 0.1, width: 0.2, height: 0.1)
            ),
        ]
        #expect(throws: CompositeLayoutValidationError.self) {
            try dupLayout.validate()
        }

        // Invalid opacity > 1
        var badOpacity = base
        badOpacity.slots[0].opacity = 1.5
        #expect(throws: CompositeLayoutValidationError.self) {
            try badOpacity.validate()
        }

        // Invalid VisualBorderSpec inset out of -0.20...0.20
        var badBorder = base
        badBorder.slots[0].visualBorder = VisualBorderSpec(assetID: "broadcast-accent-ring", insetFraction: 0.35)
        #expect(throws: CompositeLayoutValidationError.self) {
            try badBorder.validate()
        }

        // Invalid negative squircle cornerFraction
        var badSquircle = base
        badSquircle.slots[0].shape = .squircle(cornerFraction: -0.1)
        #expect(throws: CompositeLayoutValidationError.self) {
            try badSquircle.validate()
        }
    }

    // MARK: - 2. Z-Order Mutations Across Mixed Slots & Custom Parts

    @Test func zOrderMutationsWorkAcrossMixedSlotsAndCustomParts() throws {
        var layout = try #require(CompositeLayout.builtIn(id: "presenter"))
        let logo = CompositeOverlayPart(
            id: "logo",
            name: "Logo",
            content: .image(path: "/tmp/logo.png", fit: .fit),
            frame: CompositeRect(x: 0.8, y: 0.05, width: 0.12, height: 0.12),
            zOrder: 3
        )
        let label = CompositeOverlayPart(
            id: "label",
            name: "Speaker Label",
            content: .text(CompositeOverlayTextSpec(text: "Speaker")),
            frame: CompositeRect(x: 0.05, y: 0.85, width: 0.30, height: 0.08),
            zOrder: 4
        )
        layout = layout.addingCustomPart(logo).addingCustomPart(label)
        #expect(layout.unifiedLayerOrder() == ["background", "focus", "camera", "logo", "label"])

        // Bring "focus" to front (past camera, logo, and label)
        layout.bringToFront(id: "focus")
        #expect(layout.unifiedLayerOrder() == ["background", "camera", "logo", "label", "focus"])

        // Send "focus" backward one step (behind label)
        layout.sendBackward(id: "focus")
        #expect(layout.unifiedLayerOrder() == ["background", "camera", "logo", "focus", "label"])

        // Send "logo" to back (behind background)
        layout.sendToBack(id: "logo")
        #expect(layout.unifiedLayerOrder() == ["logo", "background", "camera", "focus", "label"])

        // Bring "logo" forward one step (in front of background)
        layout.bringForward(id: "logo")
        #expect(layout.unifiedLayerOrder() == ["background", "logo", "camera", "focus", "label"])

        try layout.validate()
    }

    // MARK: - 3. Quick-Resize Presets Across 16:9, 9:16, and 1:1

    @Test func quickResizePresetsProduceValidBoundsAcrossAspectRatios() {
        let canvases = [
            CGSize(width: 1920, height: 1080), // 16:9
            CGSize(width: 1080, height: 1920), // 9:16
            CGSize(width: 1080, height: 1080), // 1:1
        ]
        let start = CompositeRect(x: 0.12, y: 0.18, width: 0.30, height: 0.25)

        for canvas in canvases {
            let fill = CompositeLayoutGeometry.rect(for: .fillCanvas, currentFrame: start, canvasSize: canvas)
            #expect(fill == .full)

            let fit = CompositeLayoutGeometry.rect(for: .fitInsideCanvas(), currentFrame: start, canvasSize: canvas)
            #expect(fit.x > 0 && fit.y > 0 && fit.x + fit.width < 1.0 && fit.y + fit.height < 1.0)

            let halfL = CompositeLayoutGeometry.rect(for: .halfLeft, currentFrame: start, canvasSize: canvas)
            let halfR = CompositeLayoutGeometry.rect(for: .halfRight, currentFrame: start, canvasSize: canvas)
            #expect(halfL == CompositeRect(x: 0, y: 0, width: 0.5, height: 1))
            #expect(halfR == CompositeRect(x: 0.5, y: 0, width: 0.5, height: 1))

            let topH = CompositeLayoutGeometry.rect(for: .topHalf, currentFrame: start, canvasSize: canvas)
            let botH = CompositeLayoutGeometry.rect(for: .bottomHalf, currentFrame: start, canvasSize: canvas)
            #expect(topH == CompositeRect(x: 0, y: 0, width: 1, height: 0.5))
            #expect(botH == CompositeRect(x: 0, y: 0.5, width: 1, height: 0.5))

            let left3 = CompositeLayoutGeometry.rect(for: .leftThird, currentFrame: start, canvasSize: canvas)
            let right23 = CompositeLayoutGeometry.rect(for: .rightTwoThirds, currentFrame: start, canvasSize: canvas)
            #expect(abs(left3.width + right23.width - 1.0) < 1e-9)
            #expect(abs(right23.x - left3.width) < 1e-9)

            for corner in CompositeCorner.allCases {
                let q = CompositeLayoutGeometry.rect(for: .quarterCorner(corner), currentFrame: start, canvasSize: canvas)
                #expect(q.width == 0.5 && q.height == 0.5)
                #expect(q.x >= 0 && q.y >= 0 && q.x + q.width <= 1.0 + 1e-9 && q.y + q.height <= 1.0 + 1e-9)
            }

            // PiP sizes strictly grow small < medium < large in all corners
            for corner in CompositeCorner.allCases {
                let sm = CompositeLayoutGeometry.rect(for: .pip(.small, corner), currentFrame: start, canvasSize: canvas)
                let md = CompositeLayoutGeometry.rect(for: .pip(.medium, corner), currentFrame: start, canvasSize: canvas)
                let lg = CompositeLayoutGeometry.rect(for: .pip(.large, corner), currentFrame: start, canvasSize: canvas)
                #expect(sm.width < md.width && md.width < lg.width)
                #expect(sm.height < md.height && md.height < lg.height)
                for r in [sm, md, lg] {
                    #expect(r.x >= 0 && r.y >= 0 && r.x + r.width <= 1.0 + 1e-9 && r.y + r.height <= 1.0 + 1e-9)
                }
            }

            let centerH = CompositeLayoutGeometry.rect(for: .centerHorizontally, currentFrame: start, canvasSize: canvas)
            #expect(abs((centerH.x + centerH.width * 0.5) - 0.5) < 1e-9)
            #expect(abs(centerH.y - start.y) < 1e-9)

            let centerV = CompositeLayoutGeometry.rect(for: .centerVertically, currentFrame: start, canvasSize: canvas)
            #expect(abs((centerV.y + centerV.height * 0.5) - 0.5) < 1e-9)
            #expect(abs(centerV.x - start.x) < 1e-9)

            // Match a 4:3 source aspect ratio in canvas pixels
            let matched = CompositeLayoutGeometry.rect(
                for: .matchSourceAspect(sourceSize: CGSize(width: 1600, height: 1200)),
                currentFrame: CompositeRect(x: 0.1, y: 0.1, width: 0.6, height: 0.6),
                canvasSize: canvas
            )
            let resolvedAspect = (matched.width * Double(canvas.width)) / (matched.height * Double(canvas.height))
            #expect(abs(resolvedAspect - (4.0 / 3.0)) < 0.01)
        }
    }

    // MARK: - 4. 8-Point Resize Handle Math & Magnetic Snap Guides

    @Test func eightPointResizeHandlesAspectLockSymmetricScaleAndSnapping() {
        let canvas = CGSize(width: 1920, height: 1080)
        let frame = CompositeRect(x: 0.25, y: 0.25, width: 0.40, height: 0.40)
        let origPixelAspect = (frame.width * Double(canvas.width)) / (frame.height * Double(canvas.height))

        // Every handle produces valid clamped normalized coordinates
        for handle in CompositeResizeHandle.allCases {
            let resized = CompositeLayoutGeometry.resize(
                frame: frame,
                handle: handle,
                deltaX: 0.05,
                deltaY: -0.04,
                canvasSize: canvas,
                lockAspect: false,
                symmetricAroundCenter: false
            )
            #expect(resized.x >= 0 && resized.y >= 0)
            #expect(resized.width >= CompositeLayoutGeometry.minimumFraction - 1e-9)
            #expect(resized.height >= CompositeLayoutGeometry.minimumFraction - 1e-9)
            #expect(resized.x + resized.width <= 1.0 + 1e-9)
            #expect(resized.y + resized.height <= 1.0 + 1e-9)
        }

        // Aspect-locked corner resize preserves pixel aspect and anchors opposite top-left corner
        let locked = CompositeLayoutGeometry.resize(
            frame: frame,
            handle: .bottomRight,
            deltaX: 0.10,
            deltaY: 0.02,
            canvasSize: canvas,
            lockAspect: true,
            symmetricAroundCenter: false
        )
        let lockedAspect = (locked.width * Double(canvas.width)) / (locked.height * Double(canvas.height))
        #expect(abs(locked.x - frame.x) < 1e-9)
        #expect(abs(locked.y - frame.y) < 1e-9)
        #expect(abs(lockedAspect - origPixelAspect) < 1e-6)

        // Symmetric center resize keeps center fixed while expanding both sides equally
        let sym = CompositeLayoutGeometry.resize(
            frame: frame,
            handle: .bottomRight,
            deltaX: 0.05,
            deltaY: 0.05,
            canvasSize: canvas,
            lockAspect: false,
            symmetricAroundCenter: true
        )
        #expect(abs((sym.x + sym.width * 0.5) - (frame.x + frame.width * 0.5)) < 1e-9)
        #expect(abs((sym.y + sym.height * 0.5) - (frame.y + frame.height * 0.5)) < 1e-9)
        #expect(abs(sym.width - (frame.width + 0.10)) < 1e-9)
        #expect(abs(sym.height - (frame.height + 0.10)) < 1e-9)

        // Clamping handles out-of-bounds negative & oversized rects
        let clamped = CompositeLayoutGeometry.clamped(CompositeRect(x: -0.2, y: 0.98, width: 0.001, height: 2.0))
        #expect(clamped.x >= 0 && clamped.y >= 0)
        #expect(clamped.width >= CompositeLayoutGeometry.minimumFraction)
        #expect(clamped.height <= 1.0)
        #expect(clamped.x + clamped.width <= 1.0 + 1e-9)
        #expect(clamped.y + clamped.height <= 1.0 + 1e-9)

        // Magnetic snapToFrame snaps near canvas center (0.5) and sibling edge
        let sibling = CompositeRect(x: 0.62, y: 0.10, width: 0.20, height: 0.30)
        let nearCenter = CompositeRect(x: 0.404, y: 0.396, width: 0.20, height: 0.20) // center (0.504, 0.496)
        let snapped = CompositeLayoutGeometry.snapToFrame(nearCenter, canvasSize: canvas, siblingFrames: [sibling])
        #expect(abs((snapped.frame.x + snapped.frame.width * 0.5) - 0.5) < 1e-9)
        #expect(abs((snapped.frame.y + snapped.frame.height * 0.5) - 0.5) < 1e-9)
        #expect(snapped.activeGuides.contains { $0.axis == .vertical && $0.kind == .canvasCenter })
        #expect(snapped.activeGuides.contains { $0.axis == .horizontal && $0.kind == .canvasCenter })

        // Magnetic snapResize snaps right edge to sibling left edge (0.62)
        let nearSibling = CompositeRect(x: 0.20, y: 0.10, width: 0.415, height: 0.30) // right edge = 0.615
        let snappedResize = CompositeLayoutGeometry.snapResize(
            nearSibling,
            handle: .right,
            canvasSize: canvas,
            siblingFrames: [sibling]
        )
        #expect(abs((snappedResize.frame.x + snappedResize.frame.width) - 0.62) < 1e-9)
        #expect(snappedResize.activeGuides.contains { $0.axis == .vertical && $0.kind == .siblingEdge })
    }

    // MARK: - 5. Alpha-Cutout Visual Border Pixel Test (128×128 PNG + Built-In Procedural Borders)

    @Test func alphaCutoutPNGVisualBorderShowsRedRingAndPureGreenLiveSourceThroughCutout() throws {
        let dir = try Self.makeTempDir("lutty-alpha-border")
        defer { try? FileManager.default.removeItem(at: dir) }

        let ringURL = dir.appendingPathComponent("red-ring.png")
        try Self.writeAlphaCutoutRedRingPNG(to: ringURL, size: 128, innerRadiusFrac: 0.80, outerRadiusFrac: 0.98)

        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 128, height: 128)
        let brightGreen = CIImage(color: CIColor(red: 0.05, green: 0.92, blue: 0.08, alpha: 1.0)).cropped(to: canvas)

        let layout = CompositeLayout(
            id: "alpha-border-test",
            name: "Alpha Border Test",
            number: 99,
            slots: [
                CompositeSlot(
                    id: "camera",
                    role: .camera,
                    frame: .full,
                    shape: .circle,
                    fit: .fill,
                    hasShadow: false,
                    zOrder: 1,
                    visualBorder: VisualBorderSpec(relativePath: ringURL.path, insetFraction: 0, scale: 1.0, opacity: 1.0)
                ),
            ]
        )

        let composed = CompositeRenderer.compose(
            layout: layout,
            sources: [.camera: brightGreen],
            canvas: canvas,
            drawShadows: false,
            engine: engine
        )
        let pixels = Self.renderRGBA8(of: composed, canvas: canvas, engine: engine)

        // Center (0.5, 0.5) inside the 40%-radius alpha cutout -> pure green live camera source!
        let centerPx = Self.sampleTopLeftRGBA(in: pixels, width: 128, height: 128, nx: 0.5, ny: 0.5)
        #expect(centerPx.g > 180 && centerPx.r < 60 && centerPx.b < 60)

        // Ring top (0.5, 0.055) at distance ~0.445 from center (89% of radius, inside [80%, 98%]) -> pure red border!
        let ringPx = Self.sampleTopLeftRGBA(in: pixels, width: 128, height: 128, nx: 0.5, ny: 0.055)
        #expect(ringPx.r > 180 && ringPx.g < 60 && ringPx.b < 60)

        // Outer corner (0.03, 0.03) outside the circle -> black canvas background
        let cornerPx = Self.sampleTopLeftRGBA(in: pixels, width: 128, height: 128, nx: 0.03, ny: 0.03)
        #expect(cornerPx.r < 30 && cornerPx.g < 30 && cornerPx.b < 30)
    }

    @Test func builtInProceduralBordersHaveTransparentCenterCutoutAndRenderOverLiveSource() throws {
        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 128, height: 128)
        let brightGreen = CIImage(color: CIColor(red: 0.05, green: 0.90, blue: 0.10, alpha: 1.0)).cropped(to: canvas)

        for assetID in [RecordBuiltInBorders.broadcastAccentRingID, RecordBuiltInBorders.gradientGlowRingID] {
            let borderImg = try #require(
                RecordBuiltInBorders.borderImage(assetID: assetID, in: canvas.size, tintHex: nil)
            )
            let rawRGBA = Self.renderRGBA8(of: borderImg, canvas: canvas, engine: engine)
            // Center of procedural border must strictly have alpha == 0
            let rawCenter = Self.sampleTopLeftRGBA(in: rawRGBA, width: 128, height: 128, nx: 0.5, ny: 0.5)
            #expect(rawCenter.a == 0)

            // Compose over bright green circular slot
            let layout = CompositeLayout(
                id: "builtin-\(assetID)",
                name: assetID,
                number: 100,
                slots: [
                    CompositeSlot(
                        id: "camera",
                        role: .camera,
                        frame: .full,
                        shape: .circle,
                        fit: .fill,
                        zOrder: 1,
                        visualBorder: VisualBorderSpec(assetID: assetID)
                    ),
                ]
            )
            let composed = CompositeRenderer.compose(
                layout: layout,
                sources: [.camera: brightGreen],
                canvas: canvas,
                drawShadows: false,
                engine: engine
            )
            let pixels = Self.renderRGBA8(of: composed, canvas: canvas, engine: engine)

            // Live green video shows cleanly through the center cutout
            let center = Self.sampleTopLeftRGBA(in: pixels, width: 128, height: 128, nx: 0.5, ny: 0.5)
            #expect(center.g > 180 && center.r < 60)

            // Border rim differs from pure green (contains ring pigment)
            let rim = Self.sampleTopLeftRGBA(in: pixels, width: 128, height: 128, nx: 0.5, ny: 0.045)
            #expect(rim.b > 80 || rim.r > 80)
        }
    }

    // MARK: - 6. Shapes, Backdrops, Custom Overlay Parts, Part Styles, Asset Store & Automation

    @Test func squircleEllipsePillShapesAndBackdropsRenderAccurately() throws {
        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 120, height: 80)
        let blueBG = CIImage(color: CIColor(red: 0.05, green: 0.15, blue: 0.85, alpha: 1.0)).cropped(to: canvas)
        let yellowSlot = CIImage(color: CIColor(red: 0.95, green: 0.88, blue: 0.10, alpha: 1.0)).cropped(to: canvas)

        for shape in [CompositeSlotShape.squircle(cornerFraction: 0.24), .ellipse, .pill] {
            let layout = CompositeLayout(
                id: "shape-test",
                name: "Shape Test",
                number: 101,
                slots: [
                    CompositeSlot(id: "bg", role: .background, frame: .full, zOrder: 0),
                    CompositeSlot(id: "focus", role: .focus, frame: .full, shape: shape, fit: .fill, zOrder: 1),
                ]
            )
            let composed = CompositeRenderer.compose(
                layout: layout,
                sources: [.background: blueBG, .focus: yellowSlot],
                canvas: canvas,
                drawShadows: false,
                engine: engine
            )
            let pixels = Self.renderRGBA8(of: composed, canvas: canvas, engine: engine)
            // Center shows yellow slot
            let center = Self.sampleTopLeftRGBA(in: pixels, width: 120, height: 80, nx: 0.5, ny: 0.5)
            #expect(center.r > 180 && center.g > 160 && center.b < 80)
            // Extreme top-left corner is masked out to reveal blue background
            let corner = Self.sampleTopLeftRGBA(in: pixels, width: 120, height: 80, nx: 0.02, ny: 0.02)
            #expect(corner.b > 140 && corner.r < 80)
        }

        // Frosted glass & darkCard backdrops render visibly over bright background even without slot media
        for backdrop in [CompositeBackdropStyle.frostedGlass, .darkCard] {
            let layout = CompositeLayout(
                id: "backdrop-\(backdrop.rawValue)",
                name: "Backdrop",
                number: 102,
                slots: [
                    CompositeSlot(id: "bg", role: .background, frame: .full, zOrder: 0),
                    CompositeSlot(
                        id: "panel",
                        role: .secondary,
                        frame: CompositeRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
                        shape: .squircle(cornerFraction: 0.14),
                        zOrder: 1,
                        backdropStyle: backdrop
                    ),
                ]
            )
            let composed = CompositeRenderer.compose(
                layout: layout,
                sources: [.background: yellowSlot],
                canvas: canvas,
                drawShadows: false,
                engine: engine
            )
            let pixels = Self.renderRGBA8(of: composed, canvas: canvas, engine: engine)
            let outside = Self.sampleTopLeftRGBA(in: pixels, width: 120, height: 80, nx: 0.05, ny: 0.05)
            let inside = Self.sampleTopLeftRGBA(in: pixels, width: 120, height: 80, nx: 0.5, ny: 0.5)
            #expect(inside != outside)
        }
    }

    @Test func customImageAndTextOverlayPartsWithTokensAndVisibilityWorkInCompositeRenderer() throws {
        let dir = try Self.makeTempDir("lutty-overlay-parts")
        defer { try? FileManager.default.removeItem(at: dir) }

        let badgeURL = dir.appendingPathComponent("cyan-badge.png")
        try Self.writeSolidSquarePNG(to: badgeURL, size: 32, r: 10, g: 220, b: 240)

        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 160, height: 90)
        let darkBG = CIImage(color: CIColor(red: 0.04, green: 0.05, blue: 0.08, alpha: 1.0)).cropped(to: canvas)

        let imagePart = CompositeOverlayPart(
            id: "brand-bug",
            name: "Brand Bug",
            content: .image(path: badgeURL.path, fit: .fill),
            frame: CompositeRect(x: 0.75, y: 0.08, width: 0.18, height: 0.24),
            zOrder: 5
        )
        let textPart = CompositeOverlayPart(
            id: "speaker-pill",
            name: "Speaker Pill",
            content: .text(CompositeOverlayTextSpec(
                text: "{camera} LIVE",
                fontName: "HelveticaNeue-Bold",
                fontScale: 0.42,
                textColorHex: "#FFFFFF",
                alignment: .center,
                backgroundHex: "#D9264B",
                backgroundCornerFraction: 0.25,
                paddingFraction: 0.10
            )),
            frame: CompositeRect(x: 0.05, y: 0.62, width: 0.55, height: 0.28),
            shape: .pill,
            zOrder: 6
        )
        let hiddenPart = CompositeOverlayPart(
            id: "hidden-cover",
            name: "Hidden Cover",
            content: .image(path: badgeURL.path, fit: .fill),
            frame: .full,
            zOrder: 99,
            isHidden: true
        )

        let layout = CompositeLayout(
            id: "overlay-studio",
            name: "Overlay Studio",
            number: 103,
            slots: [CompositeSlot(id: "bg", role: .background, frame: .full, zOrder: 0)],
            customParts: [imagePart, textPart, hiddenPart]
        )
        try layout.validate()

        let tokenCtx = TextTokenContext(camera: "Sony FX3")
        let composed = CompositeRenderer.compose(
            layout: layout,
            sources: [.background: darkBG],
            canvas: canvas,
            tokenContext: tokenCtx,
            drawShadows: false,
            engine: engine
        )
        let pixels = Self.renderRGBA8(of: composed, canvas: canvas, engine: engine)

        // Brand bug at (0.84, 0.20) -> cyan
        let bugPx = Self.sampleTopLeftRGBA(in: pixels, width: 160, height: 90, nx: 0.84, ny: 0.20)
        #expect(bugPx.g > 150 && bugPx.b > 170 && bugPx.r < 80)

        // Speaker pill region has magenta/red pill pixels AND white text pixels rendered from resolved token
        var sawPillBG = false
        var sawBrightText = false
        for y in Int(0.64 * 90)..<Int(0.88 * 90) {
            for x in Int(0.10 * 160)..<Int(0.55 * 160) {
                let off = (y * 160 + x) * 4
                let r = pixels[off], g = pixels[off + 1], b = pixels[off + 2]
                if r > 160 && g < 80 && b < 110 { sawPillBG = true }
                if r > 210 && g > 210 && b > 210 { sawBrightText = true }
            }
        }
        #expect(sawPillBG)
        #expect(sawBrightText)

        // Background at (0.10, 0.15) stays dark because `hiddenPart` is skipped
        let bgPx = Self.sampleTopLeftRGBA(in: pixels, width: 160, height: 90, nx: 0.10, ny: 0.15)
        #expect(bgPx.r < 40 && bgPx.g < 40 && bgPx.b < 60)
    }

    @Test func partStyleBuiltInsApplyCaptureCodableAssetStoreAndAutomationRoundTrip() throws {
        // 6 built-in presets
        #expect(RecordPartStyle.builtIn.count == 6)
        let expectedIDs = [
            "minimal-dark-hairline",
            "soft-studio-elevation",
            "broadcast-accent-ring",
            "gradient-glow-ring",
            "rounded-frosted-card",
            "pill-callout",
        ]
        #expect(RecordPartStyle.builtIn.map(\.id) == expectedIDs)
        for style in RecordPartStyle.builtIn {
            try style.validate()
            #expect(RecordPartStyle.builtIn(id: style.id) == style)
        }

        // Codable round-trip
        let encoded = try JSONEncoder().encode(RecordPartStyle.builtIn)
        let decoded = try JSONDecoder().decode([RecordPartStyle].self, from: encoded)
        #expect(decoded == RecordPartStyle.builtIn)

        // Apply broadcast-accent-ring, then switch to minimal-dark-hairline (clears visualBorder)
        let baseSlot = CompositeSlot(id: "camera", role: .camera, frame: CompositeRect(x: 0.05, y: 0.05, width: 0.2, height: 0.3))
        let ringStyle = try #require(RecordPartStyle.builtIn(id: "broadcast-accent-ring"))
        let hairlineStyle = try #require(RecordPartStyle.builtIn(id: "minimal-dark-hairline"))
        let ringed = ringStyle.applying(to: baseSlot)
        #expect(ringed.shape == .circle)
        #expect(ringed.visualBorder?.assetID == RecordBuiltInBorders.broadcastAccentRingID)
        #expect(ringed.styleID == "broadcast-accent-ring")

        let captured = RecordPartStyle.capturing(from: ringed, id: "user-ring", name: "My Ring")
        #expect(!captured.isBuiltIn)
        #expect(captured.shape == .circle)
        #expect(captured.visualBorder == ringed.visualBorder)

        let switched = hairlineStyle.applying(to: ringed)
        #expect(switched.visualBorder == nil)
        #expect(switched.border != nil)
        #expect(switched.styleID == "minimal-dark-hairline")

        // Apply & capture on CompositeOverlayPart
        let textPart = CompositeOverlayPart(
            id: "callout",
            name: "Callout",
            content: .text(CompositeOverlayTextSpec(text: "Hello")),
            frame: CompositeRect(x: 0.1, y: 0.1, width: 0.3, height: 0.1)
        )
        let pillStyle = try #require(RecordPartStyle.builtIn(id: "pill-callout"))
        let styledPart = pillStyle.applying(to: textPart)
        #expect(styledPart.shape == .pill)
        #expect(styledPart.backdropStyle == .darkCard)
        let capturedPartStyle = RecordPartStyle.capturing(from: styledPart, id: "my-pill", name: "My Pill")
        #expect(capturedPartStyle.shape == .pill)
        #expect(capturedPartStyle.backdropStyle == .darkCard)

        // Portable Asset Store: import border image, deduplicate, resolve, save/load user styles, system fonts
        let storeRoot = try Self.makeTempDir("lutty-asset-store")
        defer { try? FileManager.default.removeItem(at: storeRoot) }
        let srcPNG = storeRoot.appendingPathComponent("src-ring.png")
        try Self.writeAlphaCutoutRedRingPNG(to: srcPNG, size: 64)

        let rel1 = try RecordLayoutAssetStore.importBorderImage(from: srcPNG, destinationDirectory: storeRoot)
        let rel2 = try RecordLayoutAssetStore.importBorderImage(from: srcPNG, destinationDirectory: storeRoot)
        #expect(rel1 == rel2)
        #expect(rel1.hasPrefix("Borders/"))
        let resolvedURL = RecordLayoutAssetStore.resolveAssetURL(rel1, relativeTo: storeRoot)
        #expect(FileManager.default.fileExists(atPath: resolvedURL.path))
        #expect(!RecordLayoutAssetStore.systemFontNames().isEmpty)

        let catalogURL = storeRoot.appendingPathComponent("styles.json")
        try RecordLayoutAssetStore.saveUserStyles([captured, capturedPartStyle], to: catalogURL)
        let loadedStyles = try RecordLayoutAssetStore.loadUserStyles(from: catalogURL)
        #expect(loadedStyles == [captured, capturedPartStyle])

        // AutomationCompositeStep (.layoutStudio & .partStyle) keep minimum workflow version 12
        #expect(AutomationWorkflow.currentVersion >= 12)
        var customLayout = try #require(CompositeLayout.builtIn(id: "presenter"))
        customLayout.id = "presenter-custom"
        customLayout.name = "Presenter Custom"
        customLayout = customLayout.addingCustomPart(styledPart)

        let studioStep = AutomationCompositeStep(title: "Save Studio Layout", change: .layoutStudio(customLayout))
        let styleStep = AutomationCompositeStep(title: "Ring Camera", change: .partStyle(targetID: "camera", style: ringStyle))
        let workflow = AutomationWorkflow(name: "Studio Flow", composite: [studioStep, styleStep])
        #expect(workflow.version == 12)
        try workflow.validate()

        let wfData = try JSONEncoder().encode(workflow)
        let wfDecoded = try JSONDecoder().decode(AutomationWorkflow.self, from: wfData)
        #expect(wfDecoded.version == 12)
        #expect(wfDecoded.composite == workflow.composite)

        let baseProject = CompositeProject(
            id: "proj-studio",
            name: "Studio Demo",
            sources: [
                CompositeSource(id: "cam", path: "/tmp/cam.mov", role: .camera, durationSeconds: 10),
                CompositeSource(id: "scr", path: "/tmp/scr.mov", role: .screen, durationSeconds: 10),
            ],
            scenes: [CompositeScene(id: "s1", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr")]
        )
        let replayed = try wfDecoded.applyingComposite(to: baseProject)
        #expect(replayed.scenes[0].layoutID == "presenter-custom")
        #expect(replayed.scenes[0].customLayout?.slot(id: "camera")?.visualBorder?.assetID == RecordBuiltInBorders.broadcastAccentRingID)
        #expect(replayed.scenes[0].customLayout?.customPart(id: "callout")?.shape == .pill)
    }

    // MARK: - 7. RecordScreenPreviewSupport & RecordScreenCaptureSizing Parity

    @Test func previewStreamConfigurationCapsEvenDimensionsAndMatchesPreviewContract() throws {
        // 5K Studio Display (5120×2880) -> capped to 1920×1080
        let cfg5K = RecordScreenPreviewSupport.makePreviewStreamConfiguration(
            pixelSize: RecordScreenPixelSize(width: 5120, height: 2880),
            showsCursor: true,
            frameRate: 30
        )
        #expect(cfg5K.width == 1920)
        #expect(cfg5K.height == 1080)
        #expect(cfg5K.pixelFormat == kCVPixelFormatType_32BGRA)
        #expect(cfg5K.capturesAudio == false)
        #expect(cfg5K.queueDepth == 3)
        #expect(cfg5K.scalesToFit == true)
        #expect(cfg5K.preservesAspectRatio == true)
        #expect(cfg5K.showsCursor == true)
        #expect(abs(cfg5K.minimumFrameInterval.seconds - (1.0 / 30.0)) < 1e-4)

        // MacBook Pro 14" Retina (3024×1964) -> aspect-preserving <= 1920×1080, even dimensions
        let cfgMBP = RecordScreenPreviewSupport.makePreviewStreamConfiguration(
            pixelSize: RecordScreenPixelSize(width: 3024, height: 1964),
            showsCursor: false,
            frameRate: 60
        )
        #expect(cfgMBP.width <= 1920 && cfgMBP.height <= 1080)
        #expect(cfgMBP.width % 2 == 0 && cfgMBP.height % 2 == 0)
        #expect(cfgMBP.showsCursor == false)
        #expect(abs(Double(cfgMBP.width) / Double(cfgMBP.height) - (3024.0 / 1964.0)) < 0.01)
        #expect(abs(cfgMBP.minimumFrameInterval.seconds - (1.0 / 60.0)) < 1e-4)

        // Portrait 4K (2160×3840) -> both dimensions <= 1920×1080, even, aspect preserved
        let cfgPortrait = RecordScreenPreviewSupport.makePreviewStreamConfiguration(
            pixelSize: RecordScreenPixelSize(width: 2160, height: 3840)
        )
        #expect(cfgPortrait.width <= 1920 && cfgPortrait.height <= 1080)
        #expect(cfgPortrait.width % 2 == 0 && cfgPortrait.height % 2 == 0)
        #expect(abs(Double(cfgPortrait.width) / Double(cfgPortrait.height) - (2160.0 / 3840.0)) < 0.01)

        // Small window (1001×501 odd) -> not upscaled beyond rounding to nearest even (matching RecordScreenCaptureSizing)
        let cfgSmall = RecordScreenPreviewSupport.makePreviewStreamConfiguration(
            pixelSize: RecordScreenPixelSize(width: 1001, height: 501)
        )
        #expect(cfgSmall.width == 1002 && cfgSmall.height == 502)
        #expect(cfgSmall.width % 2 == 0 && cfgSmall.height % 2 == 0)

        // Parity with RecordScreenCaptureSizing for 16:9 1920-capped sizing
        let sizing1080 = try RecordScreenCaptureSizing.resolvedPixelSize(
            sourceWidthPoints: 2560,
            sourceHeightPoints: 1440,
            pointPixelScale: 2.0,
            maxLongEdgePixels: 1920
        )
        let preview1080 = RecordScreenPreviewSupport.cappedPreviewPixelSize(
            widthPoints: 2560,
            heightPoints: 1440,
            pointPixelScale: 2.0
        )
        #expect(preview1080 == sizing1080)
        #expect(preview1080 == RecordScreenPixelSize(width: 1920, height: 1080))
    }

    @Test func buildPreviewFilterSupportsPrebuiltFilterAndGatesPermissionCleanly() async throws {
        // Prebuilt picker filter bypasses TCC preflight and returns capped preview pixel size
        let prebuilt = RecordPrebuiltScreenFilter(
            contentRectOverride: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            pointPixelScaleOverride: 2.0,
            displayName: "Studio Display",
            targetKind: .display
        )
        let deniedAuth = StubScreenAuthorizer(status: .denied)
        let resolved = try await RecordScreenPreviewSupport.buildPreviewFilter(
            choice: nil,
            prebuiltFilter: prebuilt,
            authorizer: deniedAuth
        )
        #expect(resolved.contentRect == CGRect(x: 0, y: 0, width: 2560, height: 1440))
        #expect(resolved.pointPixelScale == 2.0)
        #expect(resolved.pixelSize == RecordScreenPixelSize(width: 1920, height: 1080))
        #expect(resolved.metadata.displayName == "Studio Display")
        #expect(resolved.metadata.screenTargetKind == .display)

        // Missing both choice and prebuiltFilter throws invalidConfiguration
        await #expect(throws: RecordCaptureAdapterError.self) {
            _ = try await RecordScreenPreviewSupport.buildPreviewFilter(
                choice: nil,
                prebuiltFilter: nil,
                authorizer: deniedAuth
            )
        }

        // Denied permission with non-prebuilt choice throws permissionDenied cleanly without touching SCShareableContent
        do {
            _ = try await RecordScreenPreviewSupport.buildPreviewFilter(
                choice: .display(id: 1),
                prebuiltFilter: nil,
                authorizer: deniedAuth
            )
            Issue.record("Expected permissionDenied when screen authorization is denied.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .permissionDenied(stream: .screen, status: .denied))
        }
    }

    // MARK: - 8. Regression Coverage (R4, R5, R6, R11, R16.8, Plan 89 Persistence)

    @Test func fitFramingDecoratesFullSlotRectWhileKeepingMediaAspectFitted() throws {
        // R4: `.fit` on a wide 2:1 source inside a square slot with a darkCard backdrop and red border
        // must draw backdrop + border around the full slotRect while letterboxing the fitted media inside.
        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 120, height: 120)
        let whiteBG = CIImage(color: CIColor(red: 0.95, green: 0.95, blue: 0.95, alpha: 1.0)).cropped(to: canvas)
        let wideGreen = CIImage(color: CIColor(red: 0.05, green: 0.90, blue: 0.10, alpha: 1.0))
            .cropped(to: CGRect(x: 0, y: 0, width: 160, height: 40)) // 4:1 aspect

        let layout = CompositeLayout(
            id: "fit-decoration-test",
            name: "Fit Decoration Test",
            number: 110,
            slots: [
                CompositeSlot(id: "bg", role: .background, frame: .full, zOrder: 0),
                CompositeSlot(
                    id: "camera",
                    role: .camera,
                    frame: CompositeRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
                    shape: .rectangle,
                    fit: .fit,
                    zOrder: 1,
                    border: CompositeSlotBorder(widthFraction: 0.04, colorHex: "#FF0000"),
                    backdropStyle: .darkCard
                ),
            ]
        )

        let composed = CompositeRenderer.compose(
            layout: layout,
            sources: [.background: whiteBG, .camera: wideGreen],
            canvas: canvas,
            drawShadows: false,
            engine: engine
        )
        let pixels = Self.renderRGBA8(of: composed, canvas: canvas, engine: engine)

        // Center (0.5, 0.5) shows the fitted green media strip
        let center = Self.sampleTopLeftRGBA(in: pixels, width: 120, height: 120, nx: 0.5, ny: 0.5)
        #expect(center.g > 180 && center.r < 60)

        // Letterbox region inside full slotRect above the 4:1 strip (0.5, 0.22) shows darkCard backdrop, not white BG
        let letterbox = Self.sampleTopLeftRGBA(in: pixels, width: 120, height: 120, nx: 0.5, ny: 0.22)
        #expect(letterbox.r < 90 && letterbox.g < 90 && letterbox.b < 100)

        // Top rim of full slotRect (0.5, 0.115) shows the red border
        let borderRim = Self.sampleTopLeftRGBA(in: pixels, width: 120, height: 120, nx: 0.5, ny: 0.115)
        #expect(borderRim.r > 180 && borderRim.g < 80)

        // Outside the slot (0.02, 0.02) stays bright white background
        let outside = Self.sampleTopLeftRGBA(in: pixels, width: 120, height: 120, nx: 0.02, ny: 0.02)
        #expect(outside.r > 210 && outside.g > 210 && outside.b > 210)
    }

    @Test func svgAndPDFBorderAssetsRasterizeOnImportAndRenderDirectlyInCompositeRenderer() throws {
        // R5: Both `.svg` and `.pdf` alpha-cutout borders rasterize to PNG on import, reject corrupt files,
        // and render identically when referenced directly by CLI or via imported PNGs.
        let dir = try Self.makeTempDir("lutty-vector-borders")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Write a clean SVG red ring with transparent center
        let svgURL = dir.appendingPathComponent("red-ring.svg")
        let svgContent = """
        <svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="0 0 128 128">
          <circle cx="64" cy="64" r="56" fill="none" stroke="#FF0000" stroke-width="14"/>
        </svg>
        """
        try svgContent.write(to: svgURL, atomically: true, encoding: .utf8)

        // 2. Write a clean PDF red ring with transparent center via CoreGraphics PDF context
        let pdfURL = dir.appendingPathComponent("red-ring.pdf")
        var mediaBox = CGRect(x: 0, y: 0, width: 128, height: 128)
        let pdfCtx = try #require(CGContext(pdfURL as CFURL, mediaBox: &mediaBox, nil))
        pdfCtx.beginPDFPage(nil)
        pdfCtx.setStrokeColor(CGColor(colorSpace: GradeEngine.sRGB, components: [1, 0, 0, 1])!)
        pdfCtx.setLineWidth(14)
        pdfCtx.strokeEllipse(in: CGRect(x: 8, y: 8, width: 112, height: 112))
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()

        // 3. Corrupt PDF & SVG must throw on import
        let badPDF = dir.appendingPathComponent("corrupt.pdf")
        try Data("not-a-pdf".utf8).write(to: badPDF)
        #expect(throws: LuttyError.self) {
            _ = try RecordLayoutAssetStore.importBorderImage(from: badPDF, destinationDirectory: dir)
        }
        let badSVG = dir.appendingPathComponent("corrupt.svg")
        try Data("not-an-svg".utf8).write(to: badSVG)
        #expect(throws: LuttyError.self) {
            _ = try RecordLayoutAssetStore.importBorderImage(from: badSVG, destinationDirectory: dir)
        }

        // 4. Valid SVG & PDF import into `.png` inside Borders/
        let importedSVG = try RecordLayoutAssetStore.importBorderImage(from: svgURL, destinationDirectory: dir)
        let importedPDF = try RecordLayoutAssetStore.importBorderImage(from: pdfURL, destinationDirectory: dir)
        #expect(importedSVG.hasPrefix("Borders/") && importedSVG.hasSuffix(".png"))
        #expect(importedPDF.hasPrefix("Borders/") && importedPDF.hasSuffix(".png"))

        // 5. Direct CLI paths AND imported PNG paths both render green center + red rim!
        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 128, height: 128)
        let brightGreen = CIImage(color: CIColor(red: 0.05, green: 0.92, blue: 0.08, alpha: 1.0)).cropped(to: canvas)

        for borderPath in [svgURL.path, pdfURL.path, importedSVG, importedPDF] {
            let layout = CompositeLayout(
                id: "vec-test",
                name: "Vector Test",
                number: 111,
                slots: [
                    CompositeSlot(
                        id: "camera",
                        role: .camera,
                        frame: .full,
                        shape: .circle,
                        fit: .fill,
                        zOrder: 1,
                        visualBorder: VisualBorderSpec(relativePath: borderPath, insetFraction: 0, scale: 1, opacity: 1)
                    ),
                ]
            )
            let composed = CompositeRenderer.compose(
                layout: layout,
                sources: [.camera: brightGreen],
                canvas: canvas,
                baseDirectory: dir,
                drawShadows: false,
                engine: engine
            )
            let pixels = Self.renderRGBA8(of: composed, canvas: canvas, engine: engine)
            let center = Self.sampleTopLeftRGBA(in: pixels, width: 128, height: 128, nx: 0.5, ny: 0.5)
            #expect(center.g > 180 && center.r < 60, "Center occluded for \(borderPath): \(center)")
            let rim = Self.sampleTopLeftRGBA(in: pixels, width: 128, height: 128, nx: 0.5, ny: 0.06)
            #expect(rim.r > 180 && rim.g < 80, "Red rim missing for \(borderPath): \(rim)")
        }
    }

    @Test func sharedTextOverlayRendererResolvesTitleTokenAndHonorsLargeFontScaleWithoutClamp() throws {
        // R6: `CompositeRenderer.renderTextOverlayImage` shares the exact rendering path between Preview & Export,
        // resolves `{title}` / `{camera}`, and allows `fontScale > 0.45` without silently clamping at 0.45.
        let size = CGSize(width: 320, height: 120)
        let tokenCtx = TextTokenContext(camera: "Sony FX3", title: "LAUNCH")

        let smallSpec = CompositeOverlayTextSpec(
            text: "{title}",
            fontName: "HelveticaNeue-Bold",
            fontScale: 0.25,
            textColorHex: "#FFFFFF",
            alignment: .center,
            backgroundHex: "#00000000"
        )
        let largeSpec = CompositeOverlayTextSpec(
            text: "{title}",
            fontName: "HelveticaNeue-Bold",
            fontScale: 0.72,
            textColorHex: "#FFFFFF",
            alignment: .center,
            backgroundHex: "#00000000"
        )

        let smallImg = try #require(CompositeRenderer.renderTextOverlayImage(spec: smallSpec, in: size, tokenContext: tokenCtx))
        let largeImg = try #require(CompositeRenderer.renderTextOverlayImage(spec: largeSpec, in: size, tokenContext: tokenCtx))

        func countLitPixels(_ cg: CGImage) -> Int {
            let w = cg.width, h = cg.height
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            guard let ctx = CGContext(
                data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: GradeEngine.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return 0 }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            var count = 0
            for i in stride(from: 0, to: buf.count, by: 4) {
                if buf[i] > 120 && buf[i + 3] > 120 { count += 1 }
            }
            return count
        }

        let smallLit = countLitPixels(smallImg)
        let largeLit = countLitPixels(largeImg)
        #expect(smallLit > 20)
        #expect(largeLit > smallLit * 2, "Expected fontScale 0.72 (\(largeLit)) to be substantially larger than 0.25 (\(smallLit))")
    }

    @Test func gradientGlowRingAppliesTintToOuterHaloAndScreenPreviewHonorsCustomMaxCap() throws {
        // R16.8: Tint must tint the outer halo of `gradient-glow-ring` (pure red tint -> red dominates blue).
        let engine = GradeEngine()
        let canvas = CGRect(x: 0, y: 0, width: 128, height: 128)
        let redGlow = try #require(
            RecordBuiltInBorders.borderImage(
                assetID: RecordBuiltInBorders.gradientGlowRingID,
                in: canvas.size,
                tintHex: "#FF0000"
            )
        )
        let pixels = Self.renderRGBA8(of: redGlow, canvas: canvas, engine: engine)
        var totalR = 0
        var totalB = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            if pixels[i + 3] > 20 {
                totalR += Int(pixels[i])
                totalB += Int(pixels[i + 2])
            }
        }
        #expect(totalR > totalB * 3, "Expected red-tinted gradient-glow-ring halo to be predominantly red (R=\(totalR), B=\(totalB))")

        // R11: Custom `maxWidth`/`maxHeight` in `makePreviewStreamConfiguration` honors 4K (3840×2160) cap
        let cfg4K = RecordScreenPreviewSupport.makePreviewStreamConfiguration(
            pixelSize: RecordScreenPixelSize(width: 5120, height: 2880),
            maxWidth: 3840,
            maxHeight: 2160
        )
        #expect(cfg4K.width == 3840 && cfg4K.height == 2160)
    }

    @Test func userLayoutsAndCaptureActiveLayoutPersistenceRoundTripCleanly() throws {
        // Plan 89: Named user layouts catalog and Capture active layout persist cleanly across sessions.
        let dir = try Self.makeTempDir("lutty-layout-persist")
        defer { try? FileManager.default.removeItem(at: dir) }

        let layoutsURL = dir.appendingPathComponent("user-layouts.json")
        var saved1 = try #require(CompositeLayout.builtIn(id: "presenter"))
        saved1.id = "user-presenter-1"
        saved1.name = "My Broadcast"
        saved1 = saved1.updatingSlot(id: "camera") { $0.shape = .squircle(cornerFraction: 0.22) }

        try RecordLayoutAssetStore.saveUserLayouts([saved1], to: layoutsURL)
        let loaded = try RecordLayoutAssetStore.loadUserLayouts(from: layoutsURL)
        #expect(loaded == [saved1])

        let activeURL = dir.appendingPathComponent("capture-active-layout.json")
        try RecordLayoutAssetStore.saveCaptureActiveLayout(saved1, to: activeURL)
        let loadedActive = try RecordLayoutAssetStore.loadCaptureActiveLayout(from: activeURL)
        #expect(loadedActive == saved1)

        // Clearing with nil removes the persisted active layout
        try RecordLayoutAssetStore.saveCaptureActiveLayout(nil, to: activeURL)
        let cleared = try RecordLayoutAssetStore.loadCaptureActiveLayout(from: activeURL)
        #expect(cleared == nil)
    }
}

import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import ScreenCaptureKit
import LuttyTestSupport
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

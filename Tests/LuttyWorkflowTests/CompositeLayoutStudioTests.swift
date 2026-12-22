import CoreGraphics
@preconcurrency import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyRecord
@testable import LuttyComposite
@testable import LuttyProject
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CompositeLayoutStudioTests {
    private static func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-layout-studio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        return dir
    }

    @Test func layoutPartsDrawTheirShapesBackdropsPicturesAndText() throws {
        let dir = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let badgeURL = dir.appendingPathComponent("cyan-badge.png")
        try ImageTestFixture.writeSolidPNG(to: badgeURL, width: 32, height: 32, rgba: (10, 220, 240, 255))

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
        let pixels = RenderedPixels(composed, canvas: canvas, engine: engine)

        // The picture is where the layout puts it.
        let badge = pixels[0.84, 0.20]
        #expect(badge.g > 150 && badge.b > 170 && badge.r < 80)
        // The text part has its own background and white text.
        #expect(pixels.all.contains { $0.r > 160 && $0.g < 80 && $0.b < 110 })
        #expect(pixels.all.contains { $0.r > 210 && $0.g > 210 && $0.b > 210 })
        // The hidden part would have covered everything.
        let background = pixels[0.10, 0.15]
        #expect(background.r < 40 && background.g < 40 && background.b < 60)

        // Text resolves its tokens, and a large size is drawn large rather than held to a limit.
        func litPixels(_ text: String, fontScale: Double) throws -> Int {
            let image = try #require(CompositeRenderer.renderTextOverlayImage(
                spec: CompositeOverlayTextSpec(text: text, fontName: "HelveticaNeue-Bold", fontScale: fontScale,
                                               textColorHex: "#FFFFFF", alignment: .center, backgroundHex: "#00000000"),
                in: CGSize(width: 320, height: 120), tokenContext: TextTokenContext(title: "LAUNCH")))
            let drawn = CIImage(cgImage: image)
            return RenderedPixels(drawn, canvas: drawn.extent, engine: engine).all.count { $0.r > 120 }
        }
        let small = try litPixels("{title}", fontScale: 0.25)
        let large = try litPixels("{title}", fontScale: 0.72)
        #expect(small > 20 && large > small * 2, "\(small) and \(large) lit pixels")
        #expect(try litPixels("LAUNCH", fontScale: 0.25) == small)

        // Each shape shows its middle and cuts its corners away.
        let blue = CIImage(color: CIColor(red: 0.05, green: 0.15, blue: 0.85)).cropped(to: canvas)
        let yellow = CIImage(color: CIColor(red: 0.95, green: 0.88, blue: 0.10)).cropped(to: canvas)
        func render(_ slot: CompositeSlot, _ sources: [CompositeSlotRole: CIImage]) -> RenderedPixels {
            let layout = CompositeLayout(id: "slot", name: "Slot", number: 101, slots: [
                CompositeSlot(id: "bg", role: .background, frame: .full, zOrder: 0), slot,
            ])
            return RenderedPixels(CompositeRenderer.compose(layout: layout, sources: sources, canvas: canvas,
                                                            drawShadows: false, engine: engine),
                                  canvas: canvas, engine: engine)
        }
        for shape in [CompositeSlotShape.squircle(cornerFraction: 0.24), .ellipse, .pill] {
            let shaped = render(CompositeSlot(id: "focus", role: .focus, frame: .full, shape: shape, fit: .fill, zOrder: 1),
                                [.background: blue, .focus: yellow])
            let (middle, corner) = (shaped[0.5, 0.5], shaped[0.02, 0.02])
            #expect(middle.r > 180 && middle.g > 160 && middle.b < 80, "\(shape)")
            #expect(corner.b > 140 && corner.r < 80, "\(shape)")
        }

        // A backdrop shows even in a slot that has no picture.
        for backdrop in [CompositeBackdropStyle.frostedGlass, .darkCard] {
            let panel = render(CompositeSlot(id: "panel", role: .secondary,
                                             frame: CompositeRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
                                             shape: .squircle(cornerFraction: 0.14), zOrder: 1, backdropStyle: backdrop),
                               [.background: yellow])
            #expect(panel[0.5, 0.5] != panel[0.05, 0.05], "\(backdrop)")
        }
    }

    @Test func userLayoutsAndCaptureActiveLayoutPersistenceRoundTripCleanly() throws {
        let dir = try Self.makeTempDir()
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

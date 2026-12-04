import CoreGraphics
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct WorkspaceStageTests {
    @Test func everyPageHasExactlyOneSurface() {
        let pages = WorkspaceSurface.allPages
        #expect(Set(pages).count == pages.count)
        #expect(pages.count == 13)
        #expect(WorkspaceSurface.stagePages == ["media", "looks", "picture", "audio", "text", "export"])
        for page in WorkspaceSurface.stagePages { #expect(WorkspaceSurface(page: page) == .stage) }
        #expect(WorkspaceSurface(page: "unify") == .workingSurface)
        #expect(WorkspaceSurface(page: "batch") == .workingSurface)
        #expect(WorkspaceSurface(page: "generation") == .page)
        #expect(WorkspaceSurface(page: "help") == .page)
        #expect(WorkspaceSurface(page: "styles") == nil)
        #expect(WorkspaceSurface.stage.keepsPlayback && !WorkspaceSurface.workingSurface.keepsPlayback)
    }

    /// Video on any stage tab: the layout no longer depends on the tab, so transport and selector stay put.
    @Test func videoShelfAndSelectorKeepTheirPlaceForEveryGallery() {
        let size = CGSize(width: 840, height: 700)
        let filmstrip = PreviewLayout(in: size, video: true, displaySize: CGSize(width: 1920, height: 1080),
                                      mode: .editor, hasFilmstrip: true, mediaGallery: .filmstrip)
        let portrait = PreviewLayout(in: size, video: true, displaySize: CGSize(width: 1080, height: 1920),
                                     mode: .editor, hasFilmstrip: true, mediaGallery: .filmstrip)
        let grid = PreviewLayout(in: size, video: true, mode: .editor, hasFilmstrip: true, mediaGallery: .grid)
        let legacy = PreviewLayout(in: size, video: true, mode: .editor, hasFilmstrip: true)
        for layout in [portrait, grid, legacy] {
            #expect(layout.canvasHeight == filmstrip.canvasHeight)
            #expect(layout.filmstripHeight == filmstrip.filmstripHeight)
            #expect(layout.mediaSelectorTop == filmstrip.mediaSelectorTop)
        }
        #expect(filmstrip.filmstripHeight == PreviewLayout.mediaSelectorHeight)
        #expect(filmstrip.shelfTop == 700 - PreviewLayout.mediaSelectorHeight - PreviewLayout.videoShelfHeight)
        #expect(filmstrip.mediaSelectorTop + filmstrip.filmstripHeight == 700)
    }

    /// A still on Media fills the shelf slot with styles; other tabs give it to the canvas. The selector stays put
    /// and lines up with the selector shown for a clip.
    @Test func stillStyleShelfOnlyMovesTheCanvasEdge() {
        let size = CGSize(width: 840, height: 700)
        let media = PreviewLayout(in: size, video: false, mode: .editor, hasFilmstrip: true, hasPhotoStyles: true,
                                  mediaGallery: .filmstrip)
        let looks = PreviewLayout(in: size, video: false, mode: .editor, hasFilmstrip: true, mediaGallery: .filmstrip)
        let clip = PreviewLayout(in: size, video: true, mode: .editor, hasFilmstrip: true, mediaGallery: .filmstrip)
        #expect(media.styleCarouselHeight == PreviewLayout.videoShelfHeight)
        #expect(looks.styleCarouselHeight == 0)
        #expect(media.filmstripHeight == looks.filmstripHeight)
        #expect(media.mediaSelectorTop == looks.mediaSelectorTop)
        #expect(media.mediaSelectorTop == clip.mediaSelectorTop)
        #expect(media.shelfTop == clip.shelfTop)
        #expect(looks.canvasHeight == media.canvasHeight + media.styleCarouselHeight)
    }

    @Test func fullscreenEmptyAndTinyStagesStayValid() {
        let fullscreen = PreviewLayout(in: CGSize(width: 900, height: 600), video: true, mode: .fullscreen,
                                       hasFilmstrip: true, hasPhotoStyles: true, mediaGallery: .grid)
        #expect(fullscreen.filmstripHeight == 0 && fullscreen.styleCarouselHeight == 0)
        #expect(fullscreen.canvasHeight == 600 - PreviewLayout.videoShelfHeight)

        let empty = PreviewLayout(in: CGSize(width: 900, height: 600), video: false, mode: .editor, hasFilmstrip: false)
        #expect(empty.canvasHeight == 600 && empty.filmstripHeight == 0)

        for height in [1.0, 40, 133, 150, 250] {
            for (video, styles) in [(false, false), (false, true), (true, false)] {
                let layout = PreviewLayout(in: CGSize(width: 300, height: height), video: video, mode: .editor,
                                           hasFilmstrip: true, hasPhotoStyles: styles, mediaGallery: .filmstrip)
                #expect(layout.canvasHeight >= 1)
                #expect(layout.filmstripHeight >= 0 && layout.styleCarouselHeight >= 0)
                #expect(layout.filmstripHeight <= PreviewLayout.mediaSelectorHeight)
            }
        }
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TextOverlayHitTestTests {
    private let canvas = CGRect(x: 0, y: 0, width: 640, height: 360)

    private func overlay(_ content: String, at position: CGPoint, kind: TextOverlay.Kind = .text) -> TextOverlay {
        var overlay = TextOverlay(kind: kind)
        overlay.content = content
        overlay.position = position
        return overlay
    }

    @Test func rightClickTargetsTheOverlayUnderThePointer() throws {
        let left = overlay("Left", at: CGPoint(x: 0.25, y: 0.5))
        let right = overlay("Right", at: CGPoint(x: 0.75, y: 0.5))
        let targets = TextOverlayHitTest.targets(for: [left, right], canvas: canvas, transform: .identity)
        #expect(targets.map(\.overlay.id) == [left.id, right.id])
        let leftFrame = try #require(targets.first).bounds
        let rightFrame = try #require(targets.last).bounds
        #expect(TextOverlayHitTest.topmost(at: CGPoint(x: leftFrame.midX, y: leftFrame.midY), in: targets)?.overlay.id == left.id)
        #expect(TextOverlayHitTest.topmost(at: CGPoint(x: rightFrame.midX, y: rightFrame.midY), in: targets)?.overlay.id == right.id)
        #expect(TextOverlayHitTest.topmost(at: CGPoint(x: 320, y: 5), in: targets) == nil)
    }

    @Test func overlappingOverlaysResolveToTheOneDrawnLast() throws {
        let lower = overlay("Lower", at: CGPoint(x: 0.5, y: 0.5))
        let upper = overlay("Upper", at: CGPoint(x: 0.5, y: 0.5))
        let scale = CGAffineTransform(scaleX: 0.5, y: 0.5)
        let targets = TextOverlayHitTest.targets(for: [lower, upper], canvas: canvas, transform: scale)
        let frame = try #require(targets.last).bounds
        #expect(frame.maxX <= 320.5 && frame.maxY <= 180.5)
        #expect(TextOverlayHitTest.topmost(at: CGPoint(x: frame.midX, y: frame.midY), in: targets)?.overlay.id == upper.id)
    }

    @Test func opaqueTitleCardHidesTheOverlaysBeneathIt() {
        let below = overlay("Hidden", at: CGPoint(x: 0.5, y: 0.5))
        var card = overlay("Card", at: CGPoint(x: 0.5, y: 0.2), kind: .title)
        card.background = .black
        let above = overlay("Above", at: CGPoint(x: 0.5, y: 0.8))
        let targets = TextOverlayHitTest.targets(for: [below, card, above], canvas: canvas, transform: .identity)
        #expect(targets.map(\.overlay.id) == [card.id, above.id])

        var translucent = card
        translucent.background = OverlayColor(red: 0, green: 0, blue: 0, alpha: 0.5)
        let visible = TextOverlayHitTest.targets(for: [below, translucent], canvas: canvas, transform: .identity)
        #expect(visible.map(\.overlay.id) == [below.id, translucent.id])
    }

    @Test func hiddenAndEmptyOverlaysAreNotTargets() {
        var hidden = overlay("Hidden", at: CGPoint(x: 0.5, y: 0.5))
        hidden.enabled = false
        let empty = overlay("", at: CGPoint(x: 0.5, y: 0.5))
        #expect(TextOverlayHitTest.targets(for: [hidden, empty], canvas: canvas, transform: .identity).isEmpty)
    }
}

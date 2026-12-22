import CoreGraphics
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct WorkspaceStageTests {
    @Test func everyPageResolvesRegionsAndControlsConsistently() {
        let expectedPages: [(page: String, surface: WorkspaceSurface, role: TraySelectorRole,
                             clipTransport: TrayTransport, stillTransport: TrayTransport,
                             hasStyleShelf: Bool, showsPreviewControls: Bool)] = [
            ("media", .stage, .choose, .clip, .none, true, true),
            ("looks", .stage, .choose, .clip, .none, true, true),
            ("touchup", .stage, .choose, .clip, .none, false, true),
            ("picture", .stage, .choose, .clip, .none, false, true),
            ("video", .stage, .choose, .clip, .none, false, true),
            ("video-effects", .stage, .choose, .clip, .none, false, true),
            ("audio", .stage, .choose, .clip, .none, false, true),
            ("text", .stage, .choose, .clip, .none, false, true),
            ("export", .stage, .choose, .clip, .none, false, true),
            ("record", .stage, .recordAttachments, .none, .none, false, false),
            ("unify", .storyboard, .storyboardMembership, .storyboard, .storyboard, false, false),
            ("batch", .stage, .choose, .clip, .none, false, true),
            ("generation", .stage, .choose, .clip, .none, false, true),
            ("automation", .stage, .choose, .clip, .none, false, true),
            ("settings", .stage, .choose, .clip, .none, false, true),
            ("help", .stage, .choose, .clip, .none, false, true),
            ("updates", .stage, .choose, .clip, .none, false, true),
            ("unknown", .page, .choose, .clip, .none, false, false),
            ("workflows", .page, .choose, .clip, .none, false, false),
            ("styles", .page, .choose, .clip, .none, false, false),
        ]
        #expect(Array(expectedPages.prefix(WorkspaceSurface.allPages.count).map(\.page)) == WorkspaceSurface.allPages)
        for row in expectedPages {
            #expect(WorkspaceSurface.resolved(page: row.page) == row.surface, "\(row.page)")
            #expect(WorkspaceSurface.hasPhotoStyleShelf(page: row.page) == row.hasStyleShelf, "\(row.page)")
            for media in PreviewMediaKind.allCases {
                for hasLibraryMedia in [false, true] {
                    for mode in [PreviewMode.editor, .fullscreen] {
                        let regions = PreviewLayout.resolve(PreviewLayout.Inputs(
                            page: row.page, mode: mode, media: media, hasLibraryMedia: hasLibraryMedia
                        ))
                        let label = "\(row.page) \(media) lib:\(hasLibraryMedia) \(mode)"
                        let expectedTransport = media == .video ? row.clipTransport : row.stillTransport
                        let expectedPlacement: PreviewControlsPlacement = if row.showsPreviewControls {
                            media == .video ? .clipTransport : .standaloneRow
                        } else {
                            .none
                        }
                        #expect(regions.surface == row.surface, "\(label)")
                        #expect(regions.selectorRole == row.role, "\(label)")
                        #expect(regions.transport == expectedTransport, "\(label)")
                        #expect(regions.controlsPlacement == expectedPlacement, "\(label)")
                        #expect(regions.showsPreviewControls == row.showsPreviewControls, "\(label)")
                        #expect(regions.controlsRowHeight == (expectedPlacement == .standaloneRow ? 34 : 0), "\(label)")
                        #expect(regions.showsStyleCarousel == (mode == .editor && row.hasStyleShelf
                                                               && media == .still), "\(label)")
                        let expectedLanes = expectedTransport.supportsLanes && !WorkspaceSurface.lanesStartHidden(page: row.page)
                        #expect(regions.showsLanes == expectedLanes, "\(label)")
                    }
                }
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

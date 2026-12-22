import CoreGraphics
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct WorkspaceStageTests {
    @Test func everyPageHasExactlyOneSurface() {
        let pages = WorkspaceSurface.allPages
        #expect(Set(pages).count == pages.count)
        #expect(pages.count == 17)
        // Workflows and Repeat are one page, named `automation`; the CLI accepts `workflows` as an alias for it.
        #expect(WorkspaceSurface.previewPages.contains("generation"))
        #expect(WorkspaceSurface.previewPages.contains("automation"))
        #expect(WorkspaceSurface.previewPages.contains("updates"))
        #expect(Set(WorkspaceSurface.previewPages + WorkspaceSurface.storyboardPages) == Set(pages))
        #expect(WorkspaceSurface.previewPages.count + WorkspaceSurface.storyboardPages.count == pages.count)
        #expect(WorkspaceSurface(page: "workflows") == nil)
        #expect(WorkspaceSurface(page: "changelog") == nil)
        #expect(WorkspaceSurface.stagePages == ["media", "looks", "touchup", "picture", "video", "video-effects", "audio", "text", "export"])
        #expect(WorkspaceSurface(page: "video") == .stage)
        #expect(WorkspaceSurface(page: "video-effects") == .stage)
        #expect(WorkspaceSurface.keepsPlayback(for: "video"))
        #expect(WorkspaceSurface.historyDocument(page: "video") == .edits)
        #expect(WorkspaceSurface(page: "touchup") == .stage)
        #expect(WorkspaceSurface.keepsPlayback(for: "touchup"))
        #expect(WorkspaceSurface.historyDocument(page: "touchup") == .edits)
        for page in WorkspaceSurface.previewPages { #expect(WorkspaceSurface(page: page) == .stage) }
        #expect(WorkspaceSurface(page: "batch") == .stage)
        #expect(WorkspaceSurface(page: "generation") == .stage)
        #expect(WorkspaceSurface(page: "automation") == .stage)
        #expect(WorkspaceSurface(page: "settings") == .stage)
        #expect(WorkspaceSurface(page: "help") == .stage)
        #expect(WorkspaceSurface(page: "updates") == .stage)
        #expect(WorkspaceSurface(page: "record") == .stage)
        #expect(WorkspaceSurface(page: "unify") == .storyboard)
        #expect(WorkspaceSurface(page: "styles") == nil)
        #expect(WorkspaceSurface.resolved(page: "styles") == .page)
        #expect(WorkspaceSurface.resolved(page: "workflows") == .page)
        for surface in WorkspaceSurface.allCases { #expect(surface.showsTray) }
        #expect(WorkspaceSurface.stage.keepsPlayback && WorkspaceSurface.page.keepsPlayback)
        #expect(!WorkspaceSurface.storyboard.keepsPlayback)
    }

    /// Every tab routes the tray: the clip on editing/utility tabs, Record-aware transport on Record, the storyboard on
    /// Unify, and one selector action per tab.
    @Test func everyPageRoutesTheSharedTray() throws {
        for page in WorkspaceSurface.allPages {
            let surface = try #require(WorkspaceSurface(page: page))
            let unify = page == "unify"
            #expect(surface.transport(video: true) == (unify ? .storyboard : .clip), "\(page)")
            #expect(surface.transport(video: false) == (unify ? .storyboard : TrayTransport.none), "\(page)")
            let expectedPageTransport: TrayTransport = switch page {
            case "unify": .storyboard
            case "record": .none
            default: .clip
            }
            #expect(surface.transport(video: true, page: page) == expectedPageTransport, "\(page)")
            let expectedRole: TraySelectorRole = switch page {
            case "unify": .storyboardMembership
            case "record": .recordAttachments
            default: .choose
            }
            #expect(TraySelectorRole(page: page) == expectedRole, "\(page)")
        }
        #expect(TrayTransport.clip.height == PreviewLayout.videoShelfHeight)
        #expect(TrayTransport.storyboard.height == PreviewLayout.transportHeight + PreviewLayout.unifyLanesHeight)
        #expect(TrayTransport.composite.height == PreviewLayout.transportHeight + PreviewLayout.compositeLanesHeight)
        #expect(TrayTransport.recordReview.height == PreviewLayout.transportHeight + PreviewLayout.reviewCueStripHeight)
        #expect(TrayTransport.none.height == 0)
    }

    /// The tray is the same on every tab for the same media: same selector top, same transport top and the same
    /// tray height. Only Media adds its still style shelf, which sits above the tray, not in it.
    @Test func trayKeepsItsPlaceOnEveryTab() throws {
        let size = CGSize(width: 840, height: 700)
        for video in [true, false] {
            var selectorTops: Set<CGFloat> = []
            var clipTrays: Set<CGFloat> = []
            for page in WorkspaceSurface.allPages {
                let surface = try #require(WorkspaceSurface(page: page))
                let layout = PreviewLayout(in: size, transport: surface.transport(video: video), mode: .editor,
                                           hasFilmstrip: true, hasPhotoStyles: page == "media" && !video,
                                           mediaGallery: .grid)
                selectorTops.insert(layout.mediaSelectorTop)
                #expect(layout.mediaSelectorTop + layout.filmstripHeight == 700, "\(page)")
                #expect(layout.trayTop + layout.trayHeight == 700, "\(page)")
                #expect(layout.trayHeight == layout.videoControlsHeight + layout.filmstripHeight, "\(page)")
                #expect(layout.canvasHeight + layout.styleCarouselHeight == layout.trayTop, "\(page)")
                if page != "unify" { clipTrays.insert(layout.trayTop) }
                if page == "media" && !video {
                    #expect(layout.styleCarouselHeight == PreviewLayout.videoShelfHeight)
                } else {
                    #expect(layout.styleCarouselHeight == 0, "\(page)")
                }
            }
            #expect(selectorTops.count == 1)
            #expect(clipTrays.count == 1)
        }
    }

    /// Switching media type moves only the canvas edge while the full strip is kept for video: the selector stays,
    /// the transport slot grows above it.
    @Test func mediaTypeChangesOnlyMoveTheCanvasEdge() {
        let size = CGSize(width: 1120 - 330, height: 740 - 40)
        let still = PreviewLayout(in: size, transport: .none, mode: .editor, hasFilmstrip: true)
        let clip = PreviewLayout(in: size, preferences: LayoutPreferences(fullStripForVideo: true), transport: .clip,
                                 mode: .editor, hasFilmstrip: true)
        let storyboard = PreviewLayout(in: size, transport: .storyboard, mode: .editor, hasFilmstrip: true)
        #expect(still.mediaSelectorTop == clip.mediaSelectorTop && clip.mediaSelectorTop == storyboard.mediaSelectorTop)
        #expect(still.canvasHeight - clip.canvasHeight == PreviewLayout.videoShelfHeight)
        #expect(still.canvasHeight - storyboard.canvasHeight == PreviewLayout.transportHeight + PreviewLayout.unifyLanesHeight)
        #expect(clip.transportTop == clip.mediaSelectorTop - PreviewLayout.videoShelfHeight)
        #expect(storyboard.transportTop == storyboard.mediaSelectorTop - (PreviewLayout.transportHeight + PreviewLayout.unifyLanesHeight))
        // The legacy initializer still describes the clip tray.
        let legacy = PreviewLayout(in: size, video: true, mode: .editor, hasFilmstrip: true)
        let slim = PreviewLayout(in: size, transport: .clip, mode: .editor, hasFilmstrip: true)
        #expect(legacy.transport == .clip && legacy.trayTop == slim.trayTop)
        #expect(slim.canvasHeight - clip.canvasHeight == PreviewLayout.mediaSelectorHeight - PreviewLayout.mediaRowHeight)
    }

    @Test func momentsLaneKeepsTheMediaSelectorAnchored() {
        let size = CGSize(width: 840, height: 700)
        let plain = PreviewLayout(in: size, transport: .clip, mode: .editor, hasFilmstrip: true)
        let moments = PreviewLayout(in: size, transport: .clip, mode: .editor, hasFilmstrip: true, hasMoments: true)
        let reel = PreviewLayout(in: size, transport: .storyboard, mode: .editor, hasFilmstrip: true, hasMoments: true)
        #expect(moments.momentsLaneHeight == PreviewLayout.momentLaneHeight)
        #expect(moments.mediaSelectorTop == plain.mediaSelectorTop)
        #expect(moments.canvasHeight == plain.canvasHeight - moments.momentsLaneHeight)
        #expect(reel.momentsLaneHeight == 0)
    }

    /// Planned window sizes, from the minimum window to a large display. The column is the window less the
    /// inspector and rail; every tab keeps a usable primary area above the tray.
    @Test func plannedWindowSizesLeaveRoomAboveTheTray() {
        for (width, height) in [(820.0, 570.0), (1120, 740), (1280, 800), (1440, 900), (2560, 1600)] {
            // Leave room for the rail, inspector and status line; the exact inspector width does not matter here.
            let column = CGSize(width: width * 0.6, height: height - 40)
            for transport in TrayTransport.allCases {
                let layout = PreviewLayout(in: column, transport: transport, mode: .editor, hasFilmstrip: true,
                                           hasPhotoStyles: transport == .none, mediaGallery: .filmstrip)
                let expected = transport == .clip ? PreviewLayout.mediaRowHeight : PreviewLayout.mediaSelectorHeight
                #expect(layout.filmstripHeight == expected, "\(width)x\(height) \(transport)")
                #expect(layout.canvasHeight >= 150, "\(width)x\(height) \(transport)")
            }
        }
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
        for layout in [portrait, legacy] {
            #expect(layout.canvasHeight == filmstrip.canvasHeight)
            #expect(layout.filmstripHeight == filmstrip.filmstripHeight)
            #expect(layout.mediaSelectorTop == filmstrip.mediaSelectorTop)
        }
        #expect(filmstrip.filmstripHeight == PreviewLayout.mediaRowHeight)
        #expect(filmstrip.shelfTop == 700 - PreviewLayout.mediaRowHeight - PreviewLayout.videoShelfHeight)
        // Two rows need the full height.
        #expect(grid.filmstripHeight == PreviewLayout.mediaSelectorHeight)
        #expect(filmstrip.mediaSelectorTop + filmstrip.filmstripHeight == 700)
    }

    /// A still on Media shows its style shelf directly above the tray; other tabs give that room to the canvas.
    /// The selector stays put and lines up with the full strip shown for a clip.
    @Test func stillStyleShelfOnlyMovesTheCanvasEdge() {
        let size = CGSize(width: 840, height: 700)
        let media = PreviewLayout(in: size, video: false, mode: .editor, hasFilmstrip: true, hasPhotoStyles: true,
                                  mediaGallery: .filmstrip)
        let looks = PreviewLayout(in: size, video: false, mode: .editor, hasFilmstrip: true, mediaGallery: .filmstrip)
        let clip = PreviewLayout(in: size, preferences: LayoutPreferences(fullStripForVideo: true), transport: .clip,
                                 mode: .editor, hasFilmstrip: true)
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

    @Test func filteredToEmptyLibraryKeepsSelectorAndTrayAnchored() {
        let size = CGSize(width: 840, height: 700)
        for selector in SelectorSize.allCases {
            var filteredSelectorTops: Set<CGFloat> = []
            for page in WorkspaceSurface.allPages {
                let filtered = PreviewLayout(in: size, inputs: PreviewLayout.Inputs(
                    page: page, preferences: LayoutPreferences(selector: selector),
                    media: .none, hasLibraryMedia: true
                ))
                let empty = PreviewLayout(in: size, inputs: PreviewLayout.Inputs(
                    page: page, preferences: LayoutPreferences(selector: selector),
                    media: .none, hasLibraryMedia: false
                ))
                let label = "\(page) \(selector)"
                // Empty library has no selector and is never marked collapsed.
                #expect(!empty.showsSelector && empty.filmstripHeight == 0 && !empty.selectorCollapsed, "\(label)")
                #expect(empty.pictureAnchor == .center, "\(label)")
                // Filtered-to-empty library keeps the selector anchored and reports collapse only when hidden.
                #expect(filtered.selectorCollapsed == (selector == .hidden), "\(label)")
                #expect(filtered.showsSelector == (selector != .hidden), "\(label)")
                #expect(filtered.pictureAnchor == .center, "\(label)")
                if selector != .hidden {
                    filteredSelectorTops.insert(filtered.mediaSelectorTop)
                    #expect(filtered.mediaSelectorTop + filtered.filmstripHeight == size.height, "\(label)")
                }
            }
            if selector != .hidden {
                #expect(filteredSelectorTops.count == 1, "\(selector)")
            }
        }
    }

    @Test func resolvedLayoutMatchesLegacyInitializerAcrossAllPages() {
        func expectMeasuredFieldsMatch(_ resolved: PreviewLayout, _ legacy: PreviewLayout, _ label: String) {
            #expect(resolved.mode == legacy.mode
                    && resolved.preferences == legacy.preferences
                    && resolved.transport == legacy.transport
                    && resolved.controlsPlacement == legacy.controlsPlacement
                    && resolved.showsRail == legacy.showsRail
                    && resolved.showsInspector == legacy.showsInspector
                    && resolved.canvasHeight == legacy.canvasHeight
                    && resolved.filmstripHeight == legacy.filmstripHeight
                    && resolved.styleCarouselHeight == legacy.styleCarouselHeight
                    && resolved.videoControlsHeight == legacy.videoControlsHeight
                    && resolved.momentsLaneHeight == legacy.momentsLaneHeight
                    && resolved.showsMomentsLane == legacy.showsMomentsLane
                    && resolved.lanesHeight == legacy.lanesHeight
                    && resolved.showsLanes == legacy.showsLanes
                    && resolved.selectorCollapsed == legacy.selectorCollapsed
                    && resolved.showsPreviewControls == legacy.showsPreviewControls
                    && resolved.controlsRowHeight == legacy.controlsRowHeight
                    && resolved.pictureAnchor == legacy.pictureAnchor
                    && resolved.trayTop == legacy.trayTop
                    && resolved.trayHeight == legacy.trayHeight
                    && resolved.mediaSelectorTop == legacy.mediaSelectorTop
                    && resolved.previewControlsTop == legacy.previewControlsTop
                    && resolved.momentsLaneTop == legacy.momentsLaneTop
                    && resolved.timelineTop == legacy.timelineTop
                    && resolved.audioLaneTop == legacy.audioLaneTop, "\(label)")
        }

        let size = CGSize(width: 840, height: 700)
        for page in WorkspaceSurface.allPages {
            let surface = WorkspaceSurface.resolved(page: page)
            for media in PreviewMediaKind.allCases {
                for mode in [PreviewMode.editor, .fullscreen] {
                    for selector in SelectorSize.allCases {
                        for lanes in [true, false] {
                            for hasMoments in [false, true] {
                                let preferences = LayoutPreferences(selector: selector, lanes: lanes)
                                let resolved = PreviewLayout(in: size, inputs: PreviewLayout.Inputs(
                                    page: page, preferences: preferences, mode: mode, media: media,
                                    hasLibraryMedia: true, hasStoredMoments: hasMoments, durationReady: true
                                ))
                                let effectiveLanes = WorkspaceSurface.effectiveLanes(for: page, storedLanes: lanes)
                                let legacyPreferences = LayoutPreferences(selector: selector, lanes: effectiveLanes)
                                let legacy = PreviewLayout(
                                    in: size, preferences: legacyPreferences,
                                    transport: surface.transport(video: media == .video, page: page),
                                    mode: mode, hasFilmstrip: true,
                                    hasPhotoStyles: WorkspaceSurface.hasPhotoStyleShelf(page: page) && media == .still,
                                    hasMoments: media == .video && hasMoments,
                                    previewControls: surface.showsStage && page != "record"
                                )
                                let label = "\(page) \(media) \(mode) \(selector) lanes:\(lanes) moments:\(hasMoments)"
                                // On Record, `Inputs(page: "record")` resolves `.stage`, `.recordAttachments`, and
                                // page-independent `momentsReady` while the page-less legacy init reports `.page`,
                                // `.choose`, and `!momentsReady`. On Unify with video+moments, `resolved.momentsReady`
                                // reflects clip readiness while `legacy` only receives `transport: .storyboard`.
                                // On Settings/Help/Updates with stored `lanes == true` (`UX-020`), `resolved.preferences.lanes`
                                // stays untouched (`true`) while `resolved.effectiveLanes` is `false`.
                                // Every measured and visible field still matches across all pages.
                                if page == "record" {
                                    #expect(resolved.surface == .stage && legacy.surface == .page, "\(label)")
                                    #expect(resolved.selectorRole == .recordAttachments && legacy.selectorRole == .choose, "\(label)")
                                    #expect(resolved.momentsReady == (media == .video && hasMoments) && !legacy.momentsReady, "\(label)")
                                    expectMeasuredFieldsMatch(resolved, legacy, label)
                                } else if page == "unify" && media == .video && hasMoments {
                                    #expect(resolved.surface == legacy.surface && resolved.selectorRole == legacy.selectorRole, "\(label)")
                                    #expect(resolved.momentsReady && !legacy.momentsReady, "\(label)")
                                    expectMeasuredFieldsMatch(resolved, legacy, label)
                                } else if WorkspaceSurface.lanesStartHidden(page: page) && lanes {
                                    #expect(resolved.preferences == preferences && !resolved.effectiveLanes, "\(label)")
                                    #expect(resolved.surface == legacy.surface && resolved.selectorRole == legacy.selectorRole, "\(label)")
                                    #expect(resolved.canvasHeight == legacy.canvasHeight
                                            && resolved.trayHeight == legacy.trayHeight
                                            && resolved.lanesHeight == legacy.lanesHeight
                                            && resolved.showsLanes == legacy.showsLanes
                                            && resolved.pictureAnchor == legacy.pictureAnchor, "\(label)")
                                } else {
                                    #expect(resolved == legacy, "\(label)")
                                }
                            }
                        }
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

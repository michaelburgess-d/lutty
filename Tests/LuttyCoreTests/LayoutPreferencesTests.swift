import CoreGraphics
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct LayoutPreferencesTests {
    private func decode(_ json: String) throws -> LayoutPreferences {
        try JSONDecoder().decode(LayoutPreferences.self, from: Data(json.utf8))
    }

    @Test func defaultsMatchThePlan() {
        let defaults = LayoutPreferences.defaults
        #expect(defaults.selector == .strip && defaults.gridFraction == 0.45)
        #expect(defaults.lanes && defaults.inspector && defaults.arrangement == .single && defaults.multiPerPage == 4)
        #expect(defaults.placement(for: .controls) == PreviewOverlayPlacement(anchor: .topTrailing))
        #expect(defaults.placement(for: .info) == PreviewOverlayPlacement(anchor: .bottomLeading, hidden: true))
        #expect(defaults.normalized() == defaults)
    }

    @Test func decodingIsTolerant() throws {
        #expect(try decode("{}") == .defaults)
        let invalid = try decode("""
        {"selector": "huge", "gridFraction": "wide", "lanes": 3, "inspector": null, "arrangement": "stack",
         "multiPerPage": 5, "overlays": {"controls": {"anchor": "nowhere", "locked": true}, "scopes": {"hidden": true},
         "info": 7}, "extra": [1, 2]}
        """)
        var expected = LayoutPreferences.defaults
        expected.setPlacement(PreviewOverlayPlacement(anchor: .topTrailing, locked: true), for: .controls)
        #expect(invalid == expected)
        #expect(try decode(#"{"gridFraction": 3}"#).gridFraction == 0.8)
        #expect(try decode(#"{"gridFraction": 0}"#).gridFraction == 0.2)
        #expect(try decode(#"{"overlays": []}"#) == .defaults)
        // A whole layout that is not an object still decodes to the defaults.
        #expect(try decode("[]") == .defaults)
    }

    @Test func encodingRoundTripsWithStringKeys() throws {
        var layout = LayoutPreferences(selector: .grid, gridFraction: 0.6, lanes: false, inspector: false,
                                       arrangement: .multi, multiPerPage: 9)
        layout.setPlacement(PreviewOverlayPlacement(anchor: .bottom, hidden: false, locked: true), for: .info)
        let data = try JSONEncoder().encode(layout)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let overlays = try #require(object["overlays"] as? [String: [String: Any]])
        #expect(Set(overlays.keys) == ["controls", "info"])
        #expect(overlays["info"]?["anchor"] as? String == "bottom")
        #expect(object["selector"] as? String == "grid")
        #expect(try JSONDecoder().decode(LayoutPreferences.self, from: data) == layout)
    }

    @Test func normalizingClampsAndSnaps() {
        var layout = LayoutPreferences(gridFraction: 2, multiPerPage: 5, overlays: [:])
        layout = layout.normalized()
        #expect(layout.gridFraction == 0.8 && layout.multiPerPage == 4)
        #expect(layout.overlays == LayoutPreferences.defaultOverlays)
        #expect(LayoutPreferences.allowedMultiPerPage(8) == 9 && LayoutPreferences.allowedMultiPerPage(1) == 2)
        #expect(LayoutPreferences.clampedGridFraction(.nan) == 0.45)
    }

    @Test func galleryMapsOntoTheSelector() {
        #expect(SelectorSize(gallery: .filmstrip) == .strip && SelectorSize(gallery: .grid) == .rows)
        #expect(SelectorSize.strip.gallery == .filmstrip && SelectorSize.rows.gallery == .grid)
        #expect(SelectorSize.hidden.gallery == nil && SelectorSize.grid.gallery == nil)
        for gallery in PreviewGallery.allCases {
            let size = SelectorSize(gallery: gallery)
            #expect(size.rowCount == gallery.rowCount && size.thumbnailScale == gallery.thumbnailScale)
        }
        #expect(LayoutPreferences(gallery: nil) == .defaults)
        #expect(LayoutPreferences(gallery: .grid).selector == .rows)
    }

    @Test func anchorsSnapToTheNearestOfNine() {
        let size = CGSize(width: 400, height: 200)
        #expect(OverlayAnchor.nearest(to: CGPoint(x: 10, y: 10), in: size) == .topLeading)
        #expect(OverlayAnchor.nearest(to: CGPoint(x: 210, y: 5), in: size) == .top)
        #expect(OverlayAnchor.nearest(to: CGPoint(x: 390, y: 40), in: size) == .topTrailing)
        #expect(OverlayAnchor.nearest(to: CGPoint(x: 50, y: 100), in: size) == .leading)
        #expect(OverlayAnchor.nearest(to: CGPoint(x: 200, y: 100), in: size) == .center)
        #expect(OverlayAnchor.nearest(to: CGPoint(x: 350, y: 120), in: size) == .trailing)
        #expect(OverlayAnchor.nearest(to: CGPoint(x: 0, y: 200), in: size) == .bottomLeading)
        #expect(OverlayAnchor.nearest(to: CGPoint(x: 180, y: 190), in: size) == .bottom)
        #expect(OverlayAnchor.nearest(to: CGPoint(x: 900, y: 900), in: size) == .bottomTrailing)
        #expect(OverlayAnchor.nearest(to: CGPoint(x: -50, y: -50), in: size) == .topLeading)
        #expect(OverlayAnchor.nearest(to: CGPoint(x: 5, y: 5), in: .zero) == .center)
        for anchor in OverlayAnchor.allCases {
            #expect(OverlayAnchor.nearest(to: anchor.point(in: size), in: size) == anchor)
        }
        #expect(OverlayAnchor.topLeading.unitPoint == .zero)
        #expect(OverlayAnchor.center.unitPoint == CGPoint(x: 0.5, y: 0.5))
        #expect(OverlayAnchor.bottomTrailing.unitPoint == CGPoint(x: 1, y: 1))
        #expect(OverlayAnchor.top.unitPoint == CGPoint(x: 0.5, y: 0))
    }

    /// The existing initializers are the default preferences with the gallery mapped onto the selector.
    @Test func existingInitializersMatchTheDefaults() {
        for height in [1.0, 133, 250, 570, 700, 1560] {
            let size = CGSize(width: 840, height: height)
            for transport in TrayTransport.allCases {
                for mode in [PreviewMode.editor, .fullscreen] {
                    for gallery in [PreviewGallery?.none, .filmstrip, .grid] {
                        for (filmstrip, styles, moments) in [(true, false, false), (true, true, false),
                                                             (false, false, true), (true, false, true)] {
                            let legacy = PreviewLayout(in: size, transport: transport, mode: mode,
                                                       hasFilmstrip: filmstrip, hasPhotoStyles: styles,
                                                       mediaGallery: gallery, hasMoments: moments)
                            let preferred = PreviewLayout(in: size, preferences: LayoutPreferences(gallery: gallery),
                                                          transport: transport, mode: mode, hasFilmstrip: filmstrip,
                                                          hasPhotoStyles: styles, hasMoments: moments)
                            #expect(legacy == preferred, "\(height) \(transport) \(mode)")
                        }
                    }
                }
            }
        }
        // The values the existing tests rely on, unchanged.
        let clip = PreviewLayout(in: CGSize(width: 840, height: 700), transport: .clip, mode: .editor, hasFilmstrip: true)
        #expect(clip.filmstripHeight == 112 && clip.videoControlsHeight == 132 && clip.canvasHeight == 456)
        #expect(clip.showsLanes && clip.selector == .strip && clip.lanesTop == 456 + 34)
    }

    /// Every selector size, lanes setting, transport and mode in a few sizes: the parts fill the column, the tray
    /// is anchored at the bottom, and the grid leaves the canvas at least 120 points.
    @Test func everyLayoutFillsTheColumn() {
        for height in [300.0, 570, 700, 900, 1560] {
            let size = CGSize(width: 840, height: height)
            for selector in SelectorSize.allCases {
                for lanes in [true, false] {
                    for transport in TrayTransport.allCases {
                        for mode in [PreviewMode.editor, .fullscreen] {
                            for (styles, moments) in [(false, false), (true, false), (false, true)] {
                                check(size: size, selector: selector, lanes: lanes, transport: transport, mode: mode,
                                      styles: styles, moments: moments)
                            }
                        }
                    }
                }
            }
        }
    }

    private func check(size: CGSize, selector: SelectorSize, lanes: Bool, transport: TrayTransport, mode: PreviewMode,
                       styles: Bool, moments: Bool) {
        let preferences = LayoutPreferences(selector: selector, gridFraction: 0.45, lanes: lanes)
        let layout = PreviewLayout(in: size, preferences: preferences, transport: transport, mode: mode,
                                   hasFilmstrip: true, hasPhotoStyles: styles, hasMoments: moments)
        let label = "\(size.height) \(selector) lanes:\(lanes) \(transport) \(mode) styles:\(styles) moments:\(moments)"
        #expect(abs(layout.canvasHeight + layout.styleCarouselHeight + layout.trayHeight - size.height) < 0.001, "\(label)")
        #expect(abs(layout.mediaSelectorTop + layout.filmstripHeight - size.height) < 0.001, "\(label)")
        #expect(layout.selector == selector)
        #expect(layout.showsLanes == (transport == .clip && lanes), "\(label)")
        let slot: CGFloat = switch transport {
        case .none: 0
        case .storyboard: PreviewLayout.transportHeight
        case .clip: lanes ? PreviewLayout.videoShelfHeight + (moments ? PreviewLayout.momentLaneHeight : 0)
            : PreviewLayout.transportHeight
        }
        #expect(layout.videoControlsHeight == slot, "\(label)")
        if !lanes || transport != .clip { #expect(layout.momentsLaneHeight == 0 && layout.lanesTop == nil, "\(label)") }
        guard mode == .editor else {
            #expect(layout.filmstripHeight == 0 && layout.styleCarouselHeight == 0, "\(label)")
            return
        }
        let usable = size.height - slot
        switch selector {
        case .hidden:
            #expect(layout.filmstripHeight == 0 && !layout.showsSelector, "\(label)")
        case .strip, .rows:
            #expect(layout.filmstripHeight == PreviewLayout.mediaSelectorHeight, "\(label)")
        case .grid:
            #expect(layout.filmstripHeight >= PreviewLayout.mediaSelectorHeight, "\(label)")
            let carousel = styles && transport == .none ? PreviewLayout.videoShelfHeight : 0
            if usable - carousel - 120 >= 160 {
                #expect(layout.filmstripHeight >= 160, "\(label)")
                #expect(layout.canvasHeight >= 120, "\(label)")
                #expect(layout.filmstripHeight == min(max(160, 0.45 * size.height), usable - carousel - 120), "\(label)")
            }
        }
    }

    @Test func gridFollowsItsFractionAndKeepsTheCanvas() {
        let size = CGSize(width: 840, height: 700)
        for fraction in [0.2, 0.45, 0.8] {
            let layout = PreviewLayout(in: size, preferences: LayoutPreferences(selector: .grid, gridFraction: fraction),
                                       transport: .clip, mode: .editor, hasFilmstrip: true)
            let usable = 700 - PreviewLayout.videoShelfHeight
            #expect(layout.filmstripHeight == min(max(160, CGFloat(fraction) * 700), usable - 120))
            #expect(layout.canvasHeight >= 120)
        }
        let tall = PreviewLayout(in: CGSize(width: 840, height: 1500), preferences: LayoutPreferences(selector: .grid),
                                 transport: .none, mode: .editor, hasFilmstrip: true)
        #expect(tall.filmstripHeight == 1500 * 0.45)
        // The grid's share is of the whole column, so a still and a clip put it in the same place.
        let clip = PreviewLayout(in: CGSize(width: 840, height: 1500), preferences: LayoutPreferences(selector: .grid),
                                 transport: .clip, mode: .editor, hasFilmstrip: true)
        #expect(clip.mediaSelectorTop == tall.mediaSelectorTop)
        // No media: no selector, whatever its size.
        let empty = PreviewLayout(in: size, preferences: LayoutPreferences(selector: .grid), transport: .none,
                                  mode: .editor, hasFilmstrip: false)
        #expect(empty.filmstripHeight == 0 && empty.canvasHeight == 700)
    }

    /// The selector size is global: for one preference, every tab and media type puts the selector in the same
    /// place, the grid included.
    @Test func selectorKeepsItsPlaceOnEveryTab() throws {
        let size = CGSize(width: 840, height: 700)
        for selector in SelectorSize.allCases {
            for lanes in [true, false] {
                var selectorTops: Set<CGFloat> = []
                for video in [true, false] {
                    var clipTrays: Set<CGFloat> = []
                    for page in WorkspaceSurface.allPages {
                        let surface = try #require(WorkspaceSurface(page: page))
                        let layout = PreviewLayout(in: size,
                                                   preferences: LayoutPreferences(selector: selector, lanes: lanes),
                                                   transport: surface.transport(video: video), mode: .editor,
                                                   hasFilmstrip: true, hasPhotoStyles: page == "media" && !video)
                        selectorTops.insert(layout.mediaSelectorTop)
                        if page != "unify" { clipTrays.insert(layout.trayTop) }
                        if selector == .grid { #expect(layout.canvasHeight >= 120, "\(page) \(video)") }
                    }
                    #expect(clipTrays.count == 1, "\(selector) \(lanes) \(video)")
                }
                #expect(selectorTops.count == 1, "\(selector) \(lanes)")
            }
        }
    }

    @Test func multiGridsFitTheArea() {
        let wide = CGSize(width: 800, height: 500)
        let tall = CGSize(width: 500, height: 800)
        func grid(_ count: Int, _ size: CGSize) -> [Int] {
            let result = MultiPreviewLayout.grid(for: count, in: size)
            return [result.columns, result.rows]
        }
        #expect(grid(2, wide) == [2, 1] && grid(2, tall) == [1, 2])
        #expect(grid(4, wide) == [2, 2] && grid(4, CGSize(width: 600, height: 600)) == [2, 2])
        #expect(grid(6, wide) == [3, 2] && grid(6, tall) == [2, 3])
        #expect(grid(9, CGSize(width: 800, height: 600)) == [3, 3])
        #expect(grid(1, wide) == [1, 1] && grid(0, wide) == [0, 0])
        #expect(grid(3, wide) == [3, 1] || grid(3, wide) == [2, 2])
    }

    @Test func multiPagesAndCells() {
        let size = CGSize(width: 800, height: 500)
        let first = MultiPreviewLayout(in: size, fileCount: 5, perPage: 4, page: 0)
        #expect(first.columns == 2 && first.rows == 2 && first.pageCount == 2 && first.page == 0)
        #expect(first.visibleCount == 4 && first.visibleRange == 0..<4)
        #expect(first.cells[0] == CGRect(x: 0, y: 0, width: 398, height: 248))
        #expect(first.cells[3] == CGRect(x: 402, y: 252, width: 398, height: 248))
        for cell in first.cells { #expect(cell.maxX <= 800.001 && cell.maxY <= 500.001) }
        // The last page keeps the grid and shows fewer cells.
        let last = MultiPreviewLayout(in: size, fileCount: 5, perPage: 4, page: 1)
        #expect(last.columns == 2 && last.rows == 2 && last.visibleCount == 1 && last.visibleRange == 4..<5)
        #expect(last.cells[0] == first.cells[0])
        // Pages clamp, and a page size larger than the selection fits the selection.
        #expect(MultiPreviewLayout(in: size, fileCount: 5, perPage: 4, page: 9).page == 1)
        #expect(MultiPreviewLayout(in: size, fileCount: 5, perPage: 4, page: -3).page == 0)
        let pair = MultiPreviewLayout(in: size, fileCount: 2, perPage: 9, page: 0)
        #expect(pair.columns == 2 && pair.rows == 1 && pair.pageCount == 1 && pair.visibleCount == 2)
        let nine = MultiPreviewLayout(in: CGSize(width: 800, height: 600), fileCount: 40, perPage: 9, page: 4)
        #expect(nine.columns == 3 && nine.rows == 3 && nine.pageCount == 5 && nine.visibleCount == 4)
        #expect(nine.visibleRange == 36..<40)
        // Cells per page snap to an allowed count.
        #expect(MultiPreviewLayout(in: size, fileCount: 12, perPage: 5, page: 0).perPage == 4)
        let none = MultiPreviewLayout(in: size, fileCount: 0, perPage: 4, page: 2)
        #expect(none.pageCount == 0 && none.page == 0 && none.cells.isEmpty && none.columns == 0)
    }

    @Test func multiIsEffectiveOnlyWithASelectionAndNoCanvasTool() {
        #expect(MultiPreviewLayout.isEffective(arrangement: .multi, fileCount: 2, singleCanvasToolActive: false))
        #expect(!MultiPreviewLayout.isEffective(arrangement: .multi, fileCount: 1, singleCanvasToolActive: false))
        #expect(!MultiPreviewLayout.isEffective(arrangement: .multi, fileCount: 0, singleCanvasToolActive: false))
        #expect(!MultiPreviewLayout.isEffective(arrangement: .multi, fileCount: 5, singleCanvasToolActive: true))
        #expect(!MultiPreviewLayout.isEffective(arrangement: .single, fileCount: 5, singleCanvasToolActive: false))
        #expect(!MultiPreviewLayout.isEffective(arrangement: .multi, fileCount: 5, singleCanvasToolActive: false,
                                                currentIsSelected: false))
        #expect(MultiPreviewLayout.isEffective(arrangement: .multi, fileCount: 5, singleCanvasToolActive: false,
                                               currentIsSelected: true))
    }
}

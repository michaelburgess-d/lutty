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
        // Info is the only overlay: the preview's controls sit in a row below the preview.
        #expect(PreviewOverlay.allCases == [.info])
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
        // An invalid anchor keeps the default, and the retired `locked` key is ignored.
        #expect(invalid == .defaults)
        // Preferences saved while the controls were an overlay still load; the retired `controls` key is ignored.
        let retired = try decode("""
        {"selector": "rows", "overlays": {"controls": {"anchor": "bottomLeading", "hidden": true},
         "info": {"anchor": "top", "hidden": false}}}
        """)
        #expect(retired.selector == .rows && retired.overlays.count == 1)
        #expect(retired.placement(for: .info) == PreviewOverlayPlacement(anchor: .top, hidden: false))
        #expect(try decode(#"{"gridFraction": 3}"#).gridFraction == 0.8)
        #expect(try decode(#"{"gridFraction": 0}"#).gridFraction == 0.2)
        #expect(try decode(#"{"overlays": []}"#) == .defaults)
        // A whole layout that is not an object still decodes to the defaults.
        #expect(try decode("[]") == .defaults)
    }

    @Test func encodingRoundTripsWithStringKeys() throws {
        var layout = LayoutPreferences(selector: .grid, gridFraction: 0.6, lanes: false, inspector: false,
                                       arrangement: .multi, multiPerPage: 9)
        layout.setPlacement(PreviewOverlayPlacement(anchor: .bottom, hidden: false), for: .info)
        let data = try JSONEncoder().encode(layout)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let overlays = try #require(object["overlays"] as? [String: [String: Any]])
        #expect(Set(overlays.keys) == ["info"])
        #expect(overlays["info"]?["anchor"] as? String == "bottom")
        #expect(overlays["info"]?["locked"] == nil)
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

    @Test func anchorsAreUnitPoints() {
        let size = CGSize(width: 400, height: 200)
        #expect(OverlayAnchor.bottomTrailing.point(in: size) == CGPoint(x: 400, y: 200))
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
                                for controls in [false, true] {
                                    check(size: size, selector: selector, lanes: lanes, transport: transport,
                                          mode: mode, styles: styles, moments: moments, controls: controls)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func check(size: CGSize, selector: SelectorSize, lanes: Bool, transport: TrayTransport, mode: PreviewMode,
                       styles: Bool, moments: Bool, controls: Bool) {
        let preferences = LayoutPreferences(selector: selector, gridFraction: 0.45, lanes: lanes)
        let layout = PreviewLayout(in: size, preferences: preferences, transport: transport, mode: mode,
                                   hasFilmstrip: true, hasPhotoStyles: styles, hasMoments: moments,
                                   previewControls: controls)
        let label = "\(size.height) \(selector) lanes:\(lanes) \(transport) \(mode) styles:\(styles) "
            + "moments:\(moments) controls:\(controls)"
        // A still or no media on a preview tab has its own controls row; a clip's controls share its transport row.
        let row = controls && transport == .none ? PreviewLayout.transportHeight : 0
        #expect(layout.controlsRowHeight == row, "\(label)")
        #expect(layout.showsPreviewControls == (controls && transport != .storyboard), "\(label)")
        #expect(abs(layout.canvasHeight + row + layout.styleCarouselHeight + layout.trayHeight - size.height) < 0.001,
                "\(label)")
        #expect(layout.trayTop == layout.canvasHeight + row + layout.styleCarouselHeight, "\(label)")
        #expect(layout.styleCarouselTop == layout.canvasHeight + row, "\(label)")
        #expect(abs(layout.mediaSelectorTop + layout.filmstripHeight - size.height) < 0.001, "\(label)")
        #expect(layout.selector == selector)
        #expect(layout.showsLanes == (transport == .clip && lanes), "\(label)")
        #expect(layout.lanesCollapsed == (transport == .clip && !lanes), "\(label)")
        #expect(layout.selectorCollapsed == (selector == .hidden && mode == .editor), "\(label)")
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
        let usable = size.height - slot - row
        switch selector {
        case .hidden:
            // Hidden takes no room: the canvas gets it, and the status line offers Show Media.
            #expect(layout.filmstripHeight == 0 && !layout.showsSelector, "\(label)")
            #expect(layout.trayHeight == slot, "\(label)")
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

    /// The preview's controls sit directly below the canvas on the tabs that show it: at the end of a clip's
    /// transport row, or in a row of their own for a still or no media. Other tabs have none.
    @Test func previewControlsSitBelowTheCanvas() throws {
        let size = CGSize(width: 840, height: 700)
        func layout(_ page: String, video: Bool, media: Bool = true, mode: PreviewMode = .editor,
                    preferences: LayoutPreferences = .defaults) throws -> PreviewLayout {
            let surface = try #require(WorkspaceSurface(page: page))
            return PreviewLayout(in: size, preferences: preferences, transport: surface.transport(video: video),
                                 mode: mode, hasFilmstrip: media, hasPhotoStyles: page == "media" && media && !video,
                                 previewControls: surface.showsStage)
        }
        for page in WorkspaceSurface.previewPages {
            let clip = try layout(page, video: true)
            // A clip: the controls join the transport row, so nothing moves.
            #expect(clip.showsPreviewControls && clip.controlsRowHeight == 0, "\(page)")
            #expect(clip.previewControlsTop == clip.transportTop && clip.canvasHeight == 700 - 132 - 112, "\(page)")
            // A still: one row below the canvas, above Media's style carousel and the selector.
            let still = try layout(page, video: false)
            #expect(still.showsPreviewControls && still.controlsRowHeight == PreviewLayout.transportHeight, "\(page)")
            #expect(still.previewControlsTop == still.canvasHeight, "\(page)")
            #expect(still.mediaSelectorTop == clip.mediaSelectorTop && still.trayHeight == 112, "\(page)")
            let carousel: CGFloat = page == "media" ? PreviewLayout.videoShelfHeight : 0
            #expect(still.styleCarouselHeight == carousel, "\(page)")
            #expect(still.canvasHeight == 700 - 34 - carousel - 112, "\(page)")
            #expect(still.styleCarouselTop == still.canvasHeight + 34, "\(page)")
            // No media: the same row, so the controls keep their place.
            let empty = try layout(page, video: false, media: false)
            #expect(empty.controlsRowHeight == 34 && empty.canvasHeight == 700 - 34 && empty.trayHeight == 0, "\(page)")
            // Full screen keeps the row, so Exit Full Screen stays in reach for a still as it does for a clip.
            let full = try layout(page, video: false, mode: .fullscreen)
            #expect(full.controlsRowHeight == 34 && full.canvasHeight == 700 - 34 && full.filmstripHeight == 0, "\(page)")
            // A hidden selector and hidden lanes give their room to the canvas.
            let bare = try layout(page, video: true, preferences: LayoutPreferences(selector: .hidden, lanes: false))
            #expect(bare.canvasHeight == 700 - 34 && bare.selectorCollapsed && bare.lanesCollapsed, "\(page)")
            #expect(bare.previewControlsTop == bare.canvasHeight, "\(page)")
        }
        for page in WorkspaceSurface.storyboardPages + WorkspaceSurface.fullPages {
            for video in [true, false] {
                let other = try layout(page, video: video)
                #expect(!other.showsPreviewControls && other.controlsRowHeight == 0, "\(page)")
                #expect(other.previewControlsTop == nil, "\(page)")
            }
        }
        // The grid still leaves the canvas its minimum above the controls row.
        let grid = try layout("looks", video: false, preferences: LayoutPreferences(selector: .grid, gridFraction: 0.8))
        #expect(grid.canvasHeight == 120 && grid.filmstripHeight == 700 - 34 - 120)
    }

    /// Plan 57: the picture sits on the bottom edge while the tray shows a region (the clip's lanes, or the media
    /// selector at any size but Hidden), and is centred otherwise: both hidden, no media, and full screen. The rule
    /// without bounds (`PreviewLayout.pictureAnchor(preferences:…)`) agrees with every measured layout.
    @Test func pictureAnchorFollowsTheTrayRegions() {
        for height in [300.0, 700, 1560] {
            let size = CGSize(width: 840, height: height)
            for selector in SelectorSize.allCases {
                for lanes in [true, false] {
                    for transport in TrayTransport.allCases {
                        for mode in [PreviewMode.editor, .fullscreen] {
                            for media in [true, false] {
                                for (styles, moments, controls) in [(false, false, true), (true, false, true),
                                                                    (false, true, true), (false, false, false)] {
                                    let preferences = LayoutPreferences(selector: selector, lanes: lanes)
                                    let layout = PreviewLayout(in: size, preferences: preferences, transport: transport,
                                                               mode: mode, hasFilmstrip: media, hasPhotoStyles: styles,
                                                               hasMoments: moments, previewControls: controls)
                                    let label = "\(height) \(selector) lanes:\(lanes) \(transport) \(mode) media:\(media) "
                                        + "styles:\(styles) moments:\(moments) controls:\(controls)"
                                    let shown = mode == .editor && (layout.showsLanes || layout.showsSelector)
                                    #expect(layout.pictureAnchor == (shown ? .bottom : .center), "\(label)")
                                    let unmeasured = PreviewLayout.pictureAnchor(preferences: preferences,
                                                                                 transport: transport, mode: mode,
                                                                                 hasFilmstrip: media)
                                    #expect(unmeasured == layout.pictureAnchor, "\(label)")
                                }
                            }
                        }
                    }
                }
            }
        }
        let size = CGSize(width: 840, height: 700)
        func anchor(_ transport: TrayTransport, _ preferences: LayoutPreferences = .defaults, media: Bool = true,
                    mode: PreviewMode = .editor) -> PictureAnchor {
            PreviewLayout(in: size, preferences: preferences, transport: transport, mode: mode, hasFilmstrip: media,
                          previewControls: true).pictureAnchor
        }
        let bare = LayoutPreferences(selector: .hidden, lanes: false)
        // The owner's cases: both regions hidden centres a clip and a still; either one shown puts it on the tray.
        #expect(anchor(.clip, bare) == .center && anchor(.none, bare) == .center)
        #expect(anchor(.clip) == .bottom && anchor(.none) == .bottom)
        #expect(anchor(.clip, LayoutPreferences(selector: .hidden, lanes: true)) == .bottom)
        #expect(anchor(.clip, LayoutPreferences(selector: .grid, lanes: false)) == .bottom)
        // Lanes are a clip's: a still with the selector hidden is centred whatever the lanes preference says.
        #expect(anchor(.none, LayoutPreferences(selector: .hidden, lanes: true)) == .center)
        // No media has no selector, and full screen centres even while a clip's lanes show.
        #expect(anchor(.none, media: false) == .center)
        #expect(anchor(.clip, mode: .fullscreen) == .center && anchor(.none, mode: .fullscreen) == .center)
        // The Unify storyboard row is not a region of its own.
        #expect(anchor(.storyboard, LayoutPreferences(selector: .hidden)) == .center)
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

    @Test func repeatedRegionTogglesPreserveGridFraction() {
        for region in [LayoutRegion.lanes, .inspector] {
            for start in [true, false] {
                var layout = LayoutPreferences(gridFraction: 0.62)
                layout.setShown(start, region)
                layout.toggle(region)
                #expect(layout.isShown(region) == !start)
                layout.toggle(region)
                #expect(layout.isShown(region) == start)
                #expect(layout.gridFraction == 0.62)
            }
        }
        for initial in [SelectorSize.strip, .rows, .grid] {
            var layout = LayoutPreferences(selector: initial, gridFraction: 0.62)
            layout.toggle(.selector)
            #expect(layout.selector == .hidden && !layout.isShown(.selector) && layout.gridFraction == 0.62)
            layout.toggle(.selector)
            #expect(layout.selector == .strip && layout.isShown(.selector) && layout.gridFraction == 0.62)
        }
    }

    @Test func setShownPreservesSelectorSizeAndMatchesIsShown() {
        for initial in [SelectorSize.strip, .rows, .grid] {
            var layout = LayoutPreferences(selector: initial)
            #expect(layout.isShown(.selector))
            layout.setShown(true, .selector)
            #expect(layout.selector == initial && layout.isShown(.selector))
        }
        var hidden = LayoutPreferences(selector: .hidden, lanes: false, inspector: false)
        for region in LayoutRegion.allCases {
            #expect(!hidden.isShown(region))
            let before = hidden
            hidden.setShown(false, region)
            #expect(hidden == before && !hidden.isShown(region))
        }
        hidden.setShown(true, .selector)
        #expect(hidden.selector == .strip && hidden.isShown(.selector))
        hidden.setShown(true, .lanes)
        #expect(hidden.lanes && hidden.isShown(.lanes))
        hidden.setShown(true, .inspector)
        #expect(hidden.inspector && hidden.isShown(.inspector))
    }

    @Test func togglingEachRegionChangesOnlyThatField() {
        let base = LayoutPreferences(selector: .rows, gridFraction: 0.55, lanes: true, inspector: true,
                                     arrangement: .multi, multiPerPage: 6)
        for region in LayoutRegion.allCases {
            var copy = base
            copy.toggle(region)
            #expect(copy.isShown(region) == !base.isShown(region), "\(region)")
            #expect(copy.gridFraction == base.gridFraction, "\(region)")
            #expect(copy.arrangement == base.arrangement, "\(region)")
            #expect(copy.multiPerPage == base.multiPerPage, "\(region)")
            #expect(copy.overlays == base.overlays, "\(region)")
            for other in LayoutRegion.allCases where other != region {
                #expect(copy.isShown(other) == base.isShown(other), "\(region) touched \(other)")
            }
            if region != .selector { #expect(copy.selector == base.selector, "\(region)") }
        }
    }

    @Test func cycleSelectorMatchesCycled() {
        var layout = LayoutPreferences(selector: .hidden)
        let expected: [SelectorSize] = [.strip, .rows, .grid, .strip]
        for next in expected {
            let fromProperty = layout.selector.cycled
            layout.cycleSelector()
            #expect(layout.selector == next && layout.selector == fromProperty)
        }
    }

    @Test func setGridFractionClampsAndHandlesNonFiniteValues() {
        var layout = LayoutPreferences.defaults
        layout.setGridFraction(0.95)
        #expect(layout.gridFraction == LayoutPreferences.gridFractionRange.upperBound)
        layout.setGridFraction(0.05)
        #expect(layout.gridFraction == LayoutPreferences.gridFractionRange.lowerBound)
        for value in [Double.nan, .infinity, -.infinity] {
            layout.setGridFraction(0.6)
            layout.setGridFraction(value)
            #expect(layout.gridFraction == LayoutPreferences.defaultGridFraction)
        }
    }

    @Test func gridFractionForHeightMatchesDragBounds() {
        #expect(LayoutPreferences.gridFraction(forHeight: 50, columnHeight: 1000, maximumHeight: 600) == 0.2)
        #expect(LayoutPreferences.gridFraction(forHeight: 450, columnHeight: 1000, maximumHeight: 600) == 0.45)
        #expect(LayoutPreferences.gridFraction(forHeight: 900, columnHeight: 1000, maximumHeight: 600) == 0.6)
        // Maximum below minimumGridSelectorHeight (160) uses 160 as the ceiling.
        #expect(LayoutPreferences.gridFraction(forHeight: 400, columnHeight: 500, maximumHeight: 100) == 0.32)
        #expect(LayoutPreferences.gridFraction(forHeight: 400, columnHeight: 1000, maximumHeight: 100) == 0.2)
        // Non-positive column or non-finite inputs return nil.
        #expect(LayoutPreferences.gridFraction(forHeight: 450, columnHeight: 0, maximumHeight: 600) == nil)
        #expect(LayoutPreferences.gridFraction(forHeight: 450, columnHeight: -100, maximumHeight: 600) == nil)
        #expect(LayoutPreferences.gridFraction(forHeight: .nan, columnHeight: 1000, maximumHeight: 600) == nil)
        #expect(LayoutPreferences.gridFraction(forHeight: 450, columnHeight: .infinity, maximumHeight: 600) == nil)
        #expect(LayoutPreferences.gridFraction(forHeight: 450, columnHeight: 1000, maximumHeight: .nan) == nil)
        // Fraction clamps to the maximum (0.8) even when the height fits under maximumHeight.
        #expect(LayoutPreferences.gridFraction(forHeight: 290, columnHeight: 300, maximumHeight: 290) == 0.8)
    }

    @Test func setGridHeightUsesDragThreshold() {
        var layout = LayoutPreferences(gridFraction: 0.45)
        // 0.0005 change is within the 0.001 threshold and leaves gridFraction unchanged.
        layout.setGridHeight(450.5, columnHeight: 1000, maximumHeight: 600)
        #expect(layout.gridFraction == 0.45)
        // 0.01 change exceeds the threshold and updates gridFraction.
        layout.setGridHeight(460, columnHeight: 1000, maximumHeight: 600)
        #expect(layout.gridFraction == 0.46)
        // Invalid column height leaves gridFraction unchanged.
        layout.setGridHeight(500, columnHeight: 0, maximumHeight: 600)
        #expect(layout.gridFraction == 0.46)
    }

    @Test func stepGridHeightStepsFromDisplayedHeightWithinCeiling() {
        var layout = LayoutPreferences(gridFraction: 0.45)
        layout.stepGridHeight(by: 1, from: 450, columnHeight: 1000, maximumHeight: 600)
        #expect(abs(layout.gridFraction - 0.5) < 0.0001)
        layout.stepGridHeight(by: -1, from: 450, columnHeight: 1000, maximumHeight: 600)
        #expect(abs(layout.gridFraction - 0.4) < 0.0001)

        var atCeiling = LayoutPreferences(gridFraction: 0.6)
        atCeiling.stepGridHeight(by: 1, from: 600, columnHeight: 1000, maximumHeight: 600)
        #expect(atCeiling.gridFraction == 0.6)

        // Incrementing at a clamped ceiling leaves a larger stored fraction unchanged.
        var clampedCeiling = LayoutPreferences(gridFraction: 0.8)
        clampedCeiling.stepGridHeight(by: 1, from: 600, columnHeight: 1000, maximumHeight: 600)
        #expect(clampedCeiling.gridFraction == 0.8)

        var tightCeiling = LayoutPreferences(gridFraction: 0.8)
        tightCeiling.stepGridHeight(by: 1, from: 254, columnHeight: 540, maximumHeight: 254)
        #expect(tightCeiling.gridFraction == 0.8)

        // Decrementing from a clamped ceiling steps down from the displayed height.
        var decrementFromCeiling = LayoutPreferences(gridFraction: 0.8)
        decrementFromCeiling.stepGridHeight(by: -1, from: 600, columnHeight: 1000, maximumHeight: 600)
        #expect(abs(decrementFromCeiling.gridFraction - 0.55) < 0.0001)

        // Decrementing at the 160 pt floor leaves a smaller stored fraction unchanged.
        var atFloor = LayoutPreferences(gridFraction: 0.2)
        atFloor.stepGridHeight(by: -1, from: 160, columnHeight: 540, maximumHeight: 400)
        #expect(atFloor.gridFraction == 0.2)

        // Incrementing from the 160 pt floor moves up from the displayed height (187 / 540).
        var fromFloor = LayoutPreferences(gridFraction: 0.2)
        fromFloor.stepGridHeight(by: 1, from: 160, columnHeight: 540, maximumHeight: 400)
        #expect(abs(fromFloor.gridFraction - 0.346296) < 0.0001)

        // Zero steps never changes the stored fraction, even at clamped bounds or mismatched height.
        var zeroAtCeiling = LayoutPreferences(gridFraction: 0.8)
        zeroAtCeiling.stepGridHeight(by: 0, from: 600, columnHeight: 1000, maximumHeight: 600)
        #expect(zeroAtCeiling.gridFraction == 0.8)

        var zeroAtFloor = LayoutPreferences(gridFraction: 0.2)
        zeroAtFloor.stepGridHeight(by: 0, from: 160, columnHeight: 540, maximumHeight: 400)
        #expect(zeroAtFloor.gridFraction == 0.2)

        var zeroMid = LayoutPreferences(gridFraction: 0.45)
        zeroMid.stepGridHeight(by: 0, from: 500, columnHeight: 1000, maximumHeight: 600)
        #expect(zeroMid.gridFraction == 0.45)
    }

    @Test func setMultiPerPageSnapsToAllowedChoices() {
        var layout = LayoutPreferences.defaults
        for (input, expected) in [(5, 4), (3, 2), (9, 9), (100, 9)] {
            layout.setMultiPerPage(input)
            #expect(layout.multiPerPage == expected)
            #expect(layout.multiPerPage == LayoutPreferences.allowedMultiPerPage(input))
        }
    }

    @Test func overlayOperationsPreserveIndependentFieldsAndResetPositions() throws {
        var layout = LayoutPreferences.defaults
        #expect(layout.placement(for: .info) == PreviewOverlayPlacement(anchor: .bottomLeading, hidden: true))

        layout.moveOverlay(.info, to: .topTrailing)
        #expect(layout.placement(for: .info) == PreviewOverlayPlacement(anchor: .topTrailing, hidden: true))

        layout.setOverlayHidden(false, for: .info)
        #expect(layout.placement(for: .info) == PreviewOverlayPlacement(anchor: .topTrailing, hidden: false))

        layout.resetOverlayPosition(.info)
        #expect(layout.placement(for: .info) == PreviewOverlayPlacement(anchor: .bottomLeading, hidden: false))

        layout.moveOverlay(.info, to: .center)
        layout.resetOverlayPositions()
        #expect(layout.placement(for: .info) == PreviewOverlayPlacement(anchor: .bottomLeading, hidden: false))

        var decodedEmpty = try decode(#"{"overlays":{}}"#)
        decodedEmpty.resetOverlayPositions()
        #expect(decodedEmpty.overlays == LayoutPreferences.defaultOverlays)

        var missingOverlays = LayoutPreferences(overlays: [:])
        missingOverlays.resetOverlayPositions()
        #expect(missingOverlays.overlays == LayoutPreferences.defaultOverlays)
    }

    @Test func resetRestoresDefaults() {
        var layout = LayoutPreferences(selector: .grid, gridFraction: 0.72, lanes: false, inspector: false,
                                       arrangement: .multi, multiPerPage: 9)
        layout.moveOverlay(.info, to: .top)
        layout.setOverlayHidden(false, for: .info)
        layout.reset()
        #expect(layout == .defaults)
    }

    @Test func legacyDataWorksWithLayoutOperations() throws {
        var fromGallery = LayoutPreferences(gallery: .grid)
        #expect(fromGallery.selector == .rows)
        fromGallery.toggle(.selector)
        #expect(fromGallery.selector == .hidden)
        fromGallery.toggle(.selector)
        #expect(fromGallery.selector == .strip)

        var decoded = try decode(#"{"selector":"grid","gridFraction":5,"lanes":false,"inspector":false}"#)
        #expect(decoded.selector == .grid && decoded.gridFraction == LayoutPreferences.gridFractionRange.upperBound)
        decoded.setShown(true, .selector)
        #expect(decoded.selector == .grid)
        let once = decoded.normalized()
        #expect(once.normalized() == once)
    }

    @Test func resolvedLayoutTableCoversMediaMomentsAndPreferences() {
        let size = CGSize(width: 840, height: 700)
        let pages = ["media", "looks", "record", "batch", "settings", "help", "unify", "generation", "automation"]
        for page in pages {
            for media in PreviewMediaKind.allCases {
                for hasLibraryMedia in [false, true] {
                    for (hasStoredMoments, durationReady) in [(false, false), (true, false), (true, true)] {
                        for selector in SelectorSize.allCases {
                            for lanes in [true, false] {
                                for inspector in [true, false] {
                                    for mode in [PreviewMode.editor, .fullscreen] {
                                        let inputs = PreviewLayout.Inputs(
                                            page: page,
                                            preferences: LayoutPreferences(selector: selector, lanes: lanes,
                                                                           inspector: inspector),
                                            mode: mode,
                                            media: media,
                                            hasLibraryMedia: hasLibraryMedia,
                                            hasStoredMoments: hasStoredMoments,
                                            durationReady: durationReady
                                        )
                                        let regions = PreviewLayout.resolve(inputs)
                                        let layout = regions.measured(in: size)
                                        #expect(layout == PreviewLayout(in: size, inputs: inputs))
                                        let label = "\(page) \(media) lib:\(hasLibraryMedia) m:\(hasStoredMoments)/\(durationReady) \(selector) lanes:\(lanes) insp:\(inspector) \(mode)"

                                        // Regions and measured layout agree on every shared field at normal height.
                                        #expect(layout.surface == regions.surface, "\(label)")
                                        #expect(layout.mode == regions.mode, "\(label)")
                                        #expect(layout.preferences == regions.preferences, "\(label)")
                                        #expect(layout.selectorRole == regions.selectorRole, "\(label)")
                                        #expect(layout.transport == regions.transport, "\(label)")
                                        #expect(layout.controlsPlacement == regions.controlsPlacement, "\(label)")
                                        #expect(layout.showsRail == regions.showsRail, "\(label)")
                                        #expect(layout.showsInspector == regions.showsInspector, "\(label)")
                                        #expect(layout.showsTransport == regions.showsTransport, "\(label)")
                                        #expect(layout.showsLanes == regions.showsLanes, "\(label)")
                                        #expect(layout.lanesCollapsed == regions.lanesCollapsed, "\(label)")
                                        #expect(layout.momentsReady == regions.momentsReady, "\(label)")
                                        #expect(layout.showsMomentsLane == regions.showsMomentsLane, "\(label)")
                                        #expect(layout.momentsLaneHeight == regions.momentsLaneHeight, "\(label)")
                                        #expect(layout.lanesHeight == regions.lanesHeight, "\(label)")
                                        #expect(layout.videoControlsHeight == regions.videoControlsHeight, "\(label)")
                                        #expect(layout.showsPreviewControls == regions.showsPreviewControls, "\(label)")
                                        #expect(layout.controlsRowHeight == regions.controlsRowHeight, "\(label)")
                                        #expect(layout.selector == regions.selector, "\(label)")
                                        #expect(layout.selectorCollapsed == regions.selectorCollapsed, "\(label)")
                                        #expect(layout.showsSelector == regions.showsSelector, "\(label)")
                                        #expect(layout.showsStyleCarousel == regions.showsStyleCarousel, "\(label)")
                                        #expect(layout.pictureAnchor == regions.pictureAnchor, "\(label)")

                                        // Height conservation and derived metrics.
                                        #expect(abs(layout.canvasHeight + layout.controlsRowHeight
                                                    + layout.styleCarouselHeight + layout.trayHeight - size.height) < 0.001,
                                                "\(label)")
                                        #expect(abs(layout.columnHeight - size.height) < 0.001, "\(label)")
                                        #expect(layout.maximumGridHeight == layout.filmstripHeight + layout.canvasHeight
                                                - PreviewLayout.minimumCanvasHeightWithGrid, "\(label)")

                                        // Controls placement rule.
                                        let expectedPlacement: PreviewControlsPlacement = if regions.surface.showsStage {
                                            media == .video ? .clipTransport : .standaloneRow
                                        } else {
                                            .none
                                        }
                                        #expect(layout.controlsPlacement == expectedPlacement, "\(label)")

                                        // Lanes heights and vertical offsets.
                                        if layout.showsLanes {
                                            let lanesTop = layout.lanesTop
                                            #expect(lanesTop == layout.transportTop + PreviewLayout.transportHeight, "\(label)")
                                            #expect(layout.momentsLaneTop == (layout.showsMomentsLane ? lanesTop : nil), "\(label)")
                                            #expect(layout.timelineTop == lanesTop.map { $0 + layout.momentsLaneHeight }, "\(label)")
                                            #expect(layout.audioLaneTop == layout.timelineTop.map { $0 + PreviewLayout.videoLaneHeight }, "\(label)")
                                            #expect(layout.audioLaneTop.map { $0 + PreviewLayout.audioLaneHeight } == layout.mediaSelectorTop, "\(label)")
                                        } else {
                                            #expect(layout.lanesHeight == 0 && layout.momentsLaneHeight == 0, "\(label)")
                                            #expect(layout.lanesTop == nil && layout.momentsLaneTop == nil
                                                    && layout.timelineTop == nil && layout.audioLaneTop == nil, "\(label)")
                                            let expectedSlot: CGFloat = layout.transport == .none ? 0 : PreviewLayout.transportHeight
                                            #expect(layout.videoControlsHeight == expectedSlot, "\(label)")
                                        }

                                        // Empty library and fullscreen suppression.
                                        if !hasLibraryMedia {
                                            #expect(!regions.selectorEligible && !layout.selectorCollapsed
                                                    && !layout.showsSelector && layout.filmstripHeight == 0, "\(label)")
                                        }
                                        if mode == .fullscreen {
                                            #expect(!layout.showsRail && !layout.showsInspector && !layout.showsSelector
                                                    && !layout.showsStyleCarousel && layout.filmstripHeight == 0
                                                    && layout.styleCarouselHeight == 0 && layout.pictureAnchor == .center,
                                                    "\(label)")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @Test func momentReadinessGatesMomentsLaneOnDurationAndLanes() {
        let size = CGSize(width: 840, height: 700)
        let loadingClip = PreviewLayout(in: size, inputs: PreviewLayout.Inputs(
            page: "media", media: .video, hasLibraryMedia: true, hasStoredMoments: true, durationReady: false
        ))
        let readyClip = PreviewLayout(in: size, inputs: PreviewLayout.Inputs(
            page: "media", media: .video, hasLibraryMedia: true, hasStoredMoments: true, durationReady: true
        ))
        #expect(!loadingClip.momentsReady && !loadingClip.showsMomentsLane && loadingClip.momentsLaneHeight == 0)
        #expect(loadingClip.momentsLaneTop == nil)
        #expect(loadingClip.timelineTop == loadingClip.lanesTop)
        #expect(loadingClip.audioLaneTop == loadingClip.lanesTop.map { $0 + PreviewLayout.videoLaneHeight })
        #expect(loadingClip.lanesHeight == PreviewLayout.videoLaneHeight + PreviewLayout.audioLaneHeight)
        #expect(loadingClip.videoControlsHeight == PreviewLayout.videoShelfHeight)

        #expect(readyClip.momentsReady && readyClip.showsMomentsLane
                && readyClip.momentsLaneHeight == PreviewLayout.momentLaneHeight)
        #expect(readyClip.momentsLaneTop == readyClip.lanesTop)
        #expect(readyClip.timelineTop == readyClip.lanesTop.map { $0 + PreviewLayout.momentLaneHeight })
        #expect(readyClip.audioLaneTop == readyClip.lanesTop.map {
            $0 + PreviewLayout.momentLaneHeight + PreviewLayout.videoLaneHeight
        })
        #expect(readyClip.lanesHeight == PreviewLayout.momentLaneHeight + PreviewLayout.videoLaneHeight
                + PreviewLayout.audioLaneHeight)
        #expect(readyClip.videoControlsHeight == PreviewLayout.videoShelfHeight + PreviewLayout.momentLaneHeight)
        #expect(readyClip.mediaSelectorTop == loadingClip.mediaSelectorTop)

        // Hidden lanes suppress the moments lane height and tops even while moments are ready.
        let lanesOff = PreviewLayout(in: size, inputs: PreviewLayout.Inputs(
            page: "media", preferences: LayoutPreferences(lanes: false), media: .video,
            hasLibraryMedia: true, hasStoredMoments: true, durationReady: true
        ))
        #expect(lanesOff.momentsReady && !lanesOff.showsMomentsLane && lanesOff.momentsLaneHeight == 0)
        #expect(lanesOff.momentsLaneTop == nil && lanesOff.timelineTop == nil && lanesOff.audioLaneTop == nil)
        #expect(lanesOff.lanesHeight == 0 && lanesOff.videoControlsHeight == PreviewLayout.transportHeight)
        #expect(lanesOff.mediaSelectorTop == readyClip.mediaSelectorTop)

        // Stills never have moments ready or lanes.
        let still = PreviewLayout(in: size, inputs: PreviewLayout.Inputs(
            page: "media", media: .still, hasLibraryMedia: true, hasStoredMoments: true, durationReady: true
        ))
        #expect(!still.momentsReady && !still.showsMomentsLane && still.momentsLaneHeight == 0)
        #expect(still.momentsLaneTop == nil && still.timelineTop == nil && still.audioLaneTop == nil)

        // Unify storyboard hides clip lanes even while the clip's moments are ready.
        let unify = PreviewLayout(in: size, inputs: PreviewLayout.Inputs(
            page: "unify", media: .video, hasLibraryMedia: true, hasStoredMoments: true, durationReady: true
        ))
        #expect(unify.momentsReady && !unify.showsMomentsLane && unify.momentsLaneHeight == 0)
        #expect(unify.momentsLaneTop == nil && unify.timelineTop == nil && unify.audioLaneTop == nil)
        #expect(unify.lanesHeight == 0 && unify.videoControlsHeight == PreviewLayout.transportHeight)
        #expect(unify.mediaSelectorTop == readyClip.mediaSelectorTop)
    }

    @Test func columnWidthSubtractsInspectorOnlyWhenShown() {
        for mode in [PreviewMode.editor, .fullscreen] {
            for inspector in [true, false] {
                let regions = PreviewLayout.resolve(PreviewLayout.Inputs(
                    page: "media", preferences: LayoutPreferences(inspector: inspector), mode: mode
                ))
                let expected: CGFloat = (mode == .editor && inspector) ? 1000 - 340 - 1 : 1000
                #expect(regions.columnWidth(in: 1000, inspectorWidth: 340) == expected, "\(mode) \(inspector)")
                #expect(regions.columnWidth(in: 200, inspectorWidth: 340) == ((mode == .editor && inspector) ? 1 : 200))
                let customDivider: CGFloat = (mode == .editor && inspector) ? 1000 - 340 - 2 : 1000
                #expect(regions.columnWidth(in: 1000, inspectorWidth: 340, dividerWidth: 2) == customDivider)
            }
        }
    }

    @Test func previewMediaKindClassifiesURLs() {
        #expect(PreviewMediaKind(url: nil) == .none)
        for ext in ["mp4", "mov", "MOV", "mkv", "m4v"] {
            #expect(PreviewMediaKind(url: URL(fileURLWithPath: "/tmp/clip.\(ext)")) == .video, "\(ext)")
        }
        for ext in ["jpg", "jpeg", "png", "arw", "ARW", "heic", "heif", "tif", "tiff"] {
            #expect(PreviewMediaKind(url: URL(fileURLWithPath: "/tmp/photo.\(ext)")) == .still, "\(ext)")
        }
        for ext in ["txt", "cube", "json", ""] {
            let path = ext.isEmpty ? "/tmp/file" : "/tmp/file.\(ext)"
            #expect(PreviewMediaKind(url: URL(fileURLWithPath: path)) == .none, "\(ext)")
        }
    }

    @Test func tinyColumnKeepsInvariantsWhenSelectorOrStyleShelfCollapses() {
        for height in [1.0, 20, 40, 100, 150] {
            let size = CGSize(width: 300, height: height)
            for media in PreviewMediaKind.allCases {
                for selector in SelectorSize.allCases {
                    let inputs = PreviewLayout.Inputs(
                        page: "media", preferences: LayoutPreferences(selector: selector),
                        media: media, hasLibraryMedia: true, hasStoredMoments: media == .video, durationReady: true
                    )
                    let regions = PreviewLayout.resolve(inputs)
                    let layout = PreviewLayout(in: size, inputs: inputs)
                    #expect(layout.canvasHeight >= 1, "\(height) \(media) \(selector)")
                    #expect(layout.showsSelector == (layout.filmstripHeight > 0), "\(height) \(media) \(selector)")
                    #expect(layout.showsStyleCarousel == (layout.styleCarouselHeight > 0), "\(height) \(media) \(selector)")
                    #expect(layout.pictureAnchor == regions.pictureAnchor, "\(height) \(media) \(selector)")
                }
            }
        }
    }
}

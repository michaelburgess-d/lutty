import CoreGraphics
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct LayoutPreferencesTests {
    private func decode(_ json: String) throws -> LayoutPreferences {
        try JSONDecoder().decode(LayoutPreferences.self, from: Data(json.utf8))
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
        let hasPreviewControls = controls && (transport == .none || transport == .clip)
        #expect(layout.showsPreviewControls == hasPreviewControls, "\(label)")
        #expect(abs(layout.canvasHeight + row + layout.styleCarouselHeight + layout.trayHeight - size.height) < 0.001,
                "\(label)")
        #expect(layout.trayTop == layout.canvasHeight + row + layout.styleCarouselHeight, "\(label)")
        #expect(layout.styleCarouselTop == layout.canvasHeight + row, "\(label)")
        #expect(abs(layout.mediaSelectorTop + layout.filmstripHeight - size.height) < 0.001, "\(label)")
        #expect(layout.selector == selector)
        #expect(layout.showsLanes == (transport.supportsLanes && lanes), "\(label)")
        #expect(layout.lanesCollapsed == (transport.supportsLanes && !lanes), "\(label)")
        #expect(layout.selectorCollapsed == (selector == .hidden && mode == .editor), "\(label)")
        let slot: CGFloat = switch transport {
        case .none: 0
        case .storyboard: lanes ? PreviewLayout.transportHeight + PreviewLayout.unifyLanesHeight
            : PreviewLayout.transportHeight
        case .clip: lanes ? PreviewLayout.videoShelfHeight + (moments ? PreviewLayout.momentLaneHeight : 0)
            : PreviewLayout.transportHeight
        case .composite: lanes ? PreviewLayout.transportHeight + PreviewLayout.compositeLanesHeight
            : PreviewLayout.transportHeight
        case .recordReview: lanes ? PreviewLayout.transportHeight + PreviewLayout.reviewCueStripHeight
            : PreviewLayout.transportHeight
        }
        #expect(layout.videoControlsHeight == slot, "\(label)")
        if !lanes || !transport.supportsLanes { #expect(layout.momentsLaneHeight == 0 && layout.lanesTop == nil, "\(label)") }
        if transport != .clip {
            #expect(layout.momentsLaneHeight == 0 && layout.timelineTop == nil && layout.audioLaneTop == nil, "\(label)")
        }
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
        case .strip:
            #expect(layout.usesMediaRow == (transport == .clip), "\(label)")
            #expect(layout.filmstripHeight == (transport == .clip ? PreviewLayout.mediaRowHeight
                                                : PreviewLayout.mediaSelectorHeight), "\(label)")
        case .rows:
            #expect(!layout.usesMediaRow && layout.filmstripHeight == PreviewLayout.mediaSelectorHeight, "\(label)")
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
            #expect(clip.previewControlsTop == clip.transportTop && clip.canvasHeight == 700 - 132 - 48, "\(page)")
            // A still: one row below the canvas, above Media's style carousel and the selector.
            let still = try layout(page, video: false)
            #expect(still.showsPreviewControls && still.controlsRowHeight == PreviewLayout.transportHeight, "\(page)")
            #expect(still.previewControlsTop == still.canvasHeight, "\(page)")
            #expect(clip.mediaSelectorTop == 700 - 48 && still.mediaSelectorTop == 700 - 112
                    && still.trayHeight == 112, "\(page)")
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
        for page in WorkspaceSurface.storyboardPages {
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
    /// place, the grid included, for someone who keeps the full strip for video.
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
                                                   preferences: LayoutPreferences(selector: selector, lanes: lanes,
                                                                                  fullStripForVideo: true),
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

    @Test func resolvedLayoutTableCoversMediaMomentsAndPreferences() {
        let size = CGSize(width: 840, height: 700)
        let pages = ["media", "looks", "record", "batch", "settings", "help", "updates", "unify", "generation", "automation"]
        let stagePages: Set<String> = [
            "media", "looks", "picture", "audio", "text", "export", "record", "batch", "generation", "automation",
            "settings", "help", "updates",
        ]
        for page in pages {
            for media in PreviewMediaKind.allCases {
                for hasLibraryMedia in [false, true] {
                    for (hasStoredMoments, durationReady) in [(false, false), (false, true), (true, false), (true, true)] {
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
                                        #expect(layout.regions == regions, "\(label)")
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
                                        #expect(layout.selectorEligible == regions.selectorEligible, "\(label)")
                                        #expect(layout.selectorCollapsed == regions.selectorCollapsed, "\(label)")
                                        #expect(layout.showsSelector == regions.showsSelector, "\(label)")
                                        #expect(layout.showsStyleCarousel == regions.showsStyleCarousel, "\(label)")
                                        #expect(layout.showsTray == (layout.trayHeight > 0), "\(label)")
                                        #expect(layout.pictureAnchor == regions.pictureAnchor, "\(label)")

                                        // Height conservation and derived metrics.
                                        #expect(abs(layout.canvasHeight + layout.controlsRowHeight
                                                    + layout.styleCarouselHeight + layout.trayHeight - size.height) < 0.001,
                                                "\(label)")
                                        #expect(abs(layout.columnHeight - size.height) < 0.001, "\(label)")
                                        #expect(layout.maximumGridHeight == layout.filmstripHeight + layout.canvasHeight
                                                - PreviewLayout.minimumCanvasHeightWithGrid, "\(label)")

        // Controls placement rule (derived from explicit stage-page list, not production helpers).
        // Record draws its own stage and never mounts the shared preview controls row.
        let expectedPlacement: PreviewControlsPlacement = if stagePages.contains(page) && page != "record" {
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
                                            if layout.transport == .clip {
                                                #expect(layout.timelineTop == lanesTop.map { $0 + layout.momentsLaneHeight }, "\(label)")
                                                #expect(layout.audioLaneTop == layout.timelineTop.map { $0 + PreviewLayout.videoLaneHeight }, "\(label)")
                                                #expect(layout.audioLaneTop.map { $0 + PreviewLayout.audioLaneHeight } == layout.mediaSelectorTop, "\(label)")
                                            } else {
                                                #expect(layout.timelineTop == nil && layout.audioLaneTop == nil, "\(label)")
                                                #expect(lanesTop.map { $0 + layout.lanesHeight } == layout.mediaSelectorTop, "\(label)")
                                            }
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

        // Unify storyboard shows its own NLE lanes (not clip moments/timeline/audio tops) even while the clip's moments are ready.
        let unify = PreviewLayout(in: size, inputs: PreviewLayout.Inputs(
            page: "unify", media: .video, hasLibraryMedia: true, hasStoredMoments: true, durationReady: true
        ))
        #expect(unify.momentsReady && !unify.showsMomentsLane && unify.momentsLaneHeight == 0)
        #expect(unify.momentsLaneTop == nil && unify.timelineTop == nil && unify.audioLaneTop == nil)
        #expect(unify.showsLanes && unify.lanesHeight == PreviewLayout.unifyLanesHeight
                && unify.videoControlsHeight == PreviewLayout.transportHeight + PreviewLayout.unifyLanesHeight)
        // Reel keeps the full strip; a clip has the slim row.
        #expect(unify.mediaSelectorTop == 700 - PreviewLayout.mediaSelectorHeight)
        #expect(readyClip.mediaSelectorTop == 700 - PreviewLayout.mediaRowHeight)
    }
}

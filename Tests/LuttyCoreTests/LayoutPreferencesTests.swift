import CoreGraphics
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct LayoutPreferencesTests {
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

    /// What a column 700 points high holds, top to bottom. The preview's controls sit right below the canvas: in a clip's
    /// transport row, or in a row of their own.
    @Test func eachMediaTypeHasItsPlaceInTheColumn() {
        typealias Inputs = PreviewLayout.Inputs
        struct Places: Equatable, CustomStringConvertible {
            var canvas: CGFloat, controls, moments, timeline, audio: CGFloat?, selector: CGFloat
            var description: String {
                "canvas \(canvas), controls \(controls as Any), moments \(moments as Any), timeline \(timeline as Any), "
                    + "audio \(audio as Any), selector \(selector)"
            }
        }
        func clip(_ preferences: LayoutPreferences = .defaults, moments: Bool = false, ready: Bool = true) -> Inputs {
            Inputs(page: "media", preferences: preferences, media: .video, hasLibraryMedia: true,
                   hasStoredMoments: moments, durationReady: ready)
        }
        func still(_ page: String, _ preferences: LayoutPreferences = .defaults, mode: PreviewMode = .editor) -> Inputs {
            Inputs(page: page, preferences: preferences, mode: mode, media: .still, hasLibraryMedia: true)
        }
        let plainClip = Places(canvas: 520, controls: 520, moments: nil, timeline: 554, audio: 594, selector: 652)
        let bare = Places(canvas: 666, controls: 666, moments: nil, timeline: nil, audio: nil, selector: 700)
        let cases: [(name: String, inputs: Inputs, places: Places)] = [
            ("clip", clip(), plainClip),
            ("clip with moments", clip(moments: true),
             Places(canvas: 496, controls: 496, moments: 530, timeline: 554, audio: 594, selector: 652)),
            ("clip whose length isn't known yet", clip(moments: true, ready: false), plainClip),
            ("clip with lanes hidden", clip(LayoutPreferences(lanes: false), moments: true),
             Places(canvas: 618, controls: 618, moments: nil, timeline: nil, audio: nil, selector: 652)),
            ("clip with lanes and media hidden", clip(LayoutPreferences(selector: .hidden, lanes: false)), bare),
            ("still above its styles", still("media"),
             Places(canvas: 422, controls: 422, moments: nil, timeline: nil, audio: nil, selector: 588)),
            ("still", still("picture"),
             Places(canvas: 554, controls: 554, moments: nil, timeline: nil, audio: nil, selector: 588)),
            ("still in full screen", still("picture", mode: .fullscreen), bare),
            ("still above its styles and a tall grid", still("looks", LayoutPreferences(selector: .grid, gridFraction: 0.8)),
             Places(canvas: 120, controls: 120, moments: nil, timeline: nil, audio: nil, selector: 286)),
            ("still with a tall grid", still("picture", LayoutPreferences(selector: .grid, gridFraction: 0.8)),
             Places(canvas: 120, controls: 120, moments: nil, timeline: nil, audio: nil, selector: 154)),
            ("nothing open", Inputs(page: "looks"), bare),
            ("reel", Inputs(page: "unify", media: .video, hasLibraryMedia: true, hasStoredMoments: true),
             Places(canvas: 432, controls: nil, moments: nil, timeline: nil, audio: nil, selector: 588)),
        ]
        for item in cases {
            let layout = PreviewLayout(in: CGSize(width: 840, height: 700), inputs: item.inputs)
            #expect(Places(canvas: layout.canvasHeight, controls: layout.previewControlsTop, moments: layout.momentsLaneTop,
                           timeline: layout.timelineTop, audio: layout.audioLaneTop, selector: layout.mediaSelectorTop)
                    == item.places, "\(item.name)")
        }
    }

    /// Changing tab never moves the selector, for someone who keeps the full strip for video.
    @Test func selectorKeepsItsPlaceOnEveryTab() throws {
        for selector in SelectorSize.allCases {
            for lanes in [true, false] {
                var tops: Set<CGFloat> = []
                for page in WorkspaceSurface.allPages {
                    let surface = try #require(WorkspaceSurface(page: page))
                    for video in [true, false] {
                        tops.insert(PreviewLayout(
                            in: CGSize(width: 840, height: 700),
                            preferences: LayoutPreferences(selector: selector, lanes: lanes, fullStripForVideo: true),
                            transport: surface.transport(video: video), mode: .editor, hasFilmstrip: true,
                            hasPhotoStyles: page == "media" && !video).mediaSelectorTop)
                    }
                }
                #expect(tops.count == 1, "\(selector) lanes:\(lanes)")
            }
        }
    }
}

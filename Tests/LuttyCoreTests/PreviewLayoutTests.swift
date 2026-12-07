import CoreGraphics
import CoreMedia
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyTimeline

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct PreviewLayoutTests {
    @Test func recordSubtabsAndPhasesResolveTransportLanesSelectorAndHeightConservation() {
        let size = CGSize(width: 840, height: 700)

        struct CaseSpec {
            let section: RecordSection?
            let phase: RecordPhaseKind?
            let expectedTransport: TrayTransport
            let expectedRole: TraySelectorRole
            let expectedExpandedLanesHeight: CGFloat
        }

        let cases: [CaseSpec] = [
            .init(section: nil, phase: nil, expectedTransport: .none, expectedRole: .recordAttachments, expectedExpandedLanesHeight: 0),
            .init(section: .capture, phase: .idle, expectedTransport: .none, expectedRole: .recordAttachments, expectedExpandedLanesHeight: 0),
            .init(section: .capture, phase: .countdown, expectedTransport: .none, expectedRole: .recordAttachments, expectedExpandedLanesHeight: 0),
            .init(section: .capture, phase: .recording, expectedTransport: .none, expectedRole: .recordAttachments, expectedExpandedLanesHeight: 0),
            .init(section: .capture, phase: .finalising, expectedTransport: .none, expectedRole: .recordAttachments, expectedExpandedLanesHeight: 0),
            .init(section: .capture, phase: .review, expectedTransport: .recordReview, expectedRole: .recordAttachments, expectedExpandedLanesHeight: PreviewLayout.reviewCueStripHeight),
            .init(section: .composite, phase: .idle, expectedTransport: .composite, expectedRole: .compositeSources, expectedExpandedLanesHeight: PreviewLayout.compositeLanesHeight),
            .init(section: .composite, phase: .review, expectedTransport: .composite, expectedRole: .compositeSources, expectedExpandedLanesHeight: PreviewLayout.compositeLanesHeight),
            .init(section: .stream, phase: .idle, expectedTransport: .none, expectedRole: .recordAttachments, expectedExpandedLanesHeight: 0),
            .init(section: .stream, phase: .review, expectedTransport: .none, expectedRole: .recordAttachments, expectedExpandedLanesHeight: 0),
        ]

        for spec in cases {
            for lanes in [true, false] {
                for selector in SelectorSize.allCases {
                    let inputs = PreviewLayout.Inputs(
                        page: "record",
                        preferences: LayoutPreferences(selector: selector, lanes: lanes),
                        mode: .editor,
                        media: .video,
                        hasLibraryMedia: true,
                        hasStoredMoments: true,
                        durationReady: true,
                        recordSection: spec.section,
                        recordPhase: spec.phase
                    )
                    let layout = PreviewLayout(in: size, inputs: inputs)
                    let label = "sec:\(String(describing: spec.section)) phase:\(String(describing: spec.phase)) lanes:\(lanes) sel:\(selector)"

                    #expect(layout.transport == spec.expectedTransport, "\(label)")
                    #expect(layout.selectorRole == spec.expectedRole, "\(label)")
                    #expect(layout.controlsPlacement == .none, "\(label)")
                    #expect(!layout.showsPreviewControls && layout.controlsRowHeight == 0 && layout.previewControlsTop == nil, "\(label)")
                    #expect(layout.styleCarouselHeight == 0 && !layout.showsStyleCarousel, "\(label)")

                    let supportsLanes = spec.expectedTransport.supportsLanes
                    #expect(layout.showsLanes == (supportsLanes && lanes), "\(label)")
                    #expect(layout.lanesCollapsed == (supportsLanes && !lanes), "\(label)")

                    let expectedLanesHeight = (supportsLanes && lanes) ? spec.expectedExpandedLanesHeight : 0
                    #expect(layout.lanesHeight == expectedLanesHeight, "\(label)")

                    let expectedSlotHeight: CGFloat = spec.expectedTransport == .none
                        ? 0
                        : PreviewLayout.transportHeight + expectedLanesHeight
                    #expect(layout.videoControlsHeight == expectedSlotHeight, "\(label)")

                    // Clip-only lanes never report tops on Record transports.
                    #expect(!layout.showsMomentsLane && layout.momentsLaneHeight == 0 && layout.momentsLaneTop == nil, "\(label)")
                    #expect(layout.timelineTop == nil && layout.audioLaneTop == nil, "\(label)")
                    if layout.showsLanes {
                        #expect(layout.lanesTop == layout.transportTop + PreviewLayout.transportHeight, "\(label)")
                    } else {
                        #expect(layout.lanesTop == nil, "\(label)")
                    }

                    // Height conservation & selector anchoring.
                    #expect(abs(layout.canvasHeight + layout.trayHeight - size.height) < 0.001, "\(label)")
                    #expect(abs(layout.mediaSelectorTop + layout.filmstripHeight - size.height) < 0.001, "\(label)")
                    if selector == .grid {
                        #expect(layout.canvasHeight >= PreviewLayout.minimumCanvasHeightWithGrid, "\(label)")
                    }
                }
            }
        }
    }

    @Test func trayTransportPropertiesAndWorkspaceSurfaceRules() {
        #expect(!TrayTransport.none.supportsLanes && TrayTransport.none.height == 0)
        #expect(TrayTransport.clip.supportsLanes && TrayTransport.clip.height == PreviewLayout.videoShelfHeight)
        #expect(TrayTransport.storyboard.supportsLanes && TrayTransport.storyboard.height == PreviewLayout.transportHeight + PreviewLayout.unifyLanesHeight)
        #expect(TrayTransport.composite.supportsLanes && TrayTransport.composite.height == 34 + 122)
        #expect(TrayTransport.recordReview.supportsLanes && TrayTransport.recordReview.height == 34 + 44)

        // keepsPlayback(for:recordSection:)
        #expect(!WorkspaceSurface.keepsPlayback(for: "unify"))
        #expect(!WorkspaceSurface.keepsPlayback(for: "record"))
        for section in RecordSection.allCases {
            #expect(!WorkspaceSurface.keepsPlayback(for: "record", recordSection: section))
        }
        for page in WorkspaceSurface.allPages where page != "unify" && page != "record" {
            #expect(WorkspaceSurface.keepsPlayback(for: page), "\(page)")
        }

        // historyDocument(page:recordSection:recordPhase:) & transport(video:page:recordSection:recordPhase:)
        #expect(WorkspaceSurface.historyDocument(page: "unify") == .reel)
        #expect(WorkspaceSurface.historyDocument(page: "unify", recordSection: .composite) == .composite)
        #expect(WorkspaceSurface.resolved(page: "unify").transport(video: true, page: "unify", recordSection: nil) == .storyboard)
        #expect(WorkspaceSurface.resolved(page: "unify").transport(video: true, page: "unify", recordSection: .composite) == .composite)
        #expect(WorkspaceSurface.historyDocument(page: "media") == .edits)
        #expect(WorkspaceSurface.historyDocument(page: "looks") == .edits)
        #expect(WorkspaceSurface.historyDocument(page: "record", recordSection: .composite) == .composite)
        #expect(WorkspaceSurface.historyDocument(page: "record", recordSection: .stream, recordPhase: nil) == .recordCapture)
        #expect(WorkspaceSurface.historyDocument(page: "record", recordSection: .stream, recordPhase: .idle) == .recordCapture)
        #expect(WorkspaceSurface.historyDocument(page: "record", recordSection: .capture, recordPhase: nil) == .recordCapture)
        #expect(WorkspaceSurface.historyDocument(page: "record", recordSection: .capture, recordPhase: .idle) == .recordCapture)
        #expect(WorkspaceSurface.historyDocument(page: "record", recordSection: nil, recordPhase: nil) == .recordCapture)
        for activePhase in [RecordPhaseKind.countdown, .recording, .finalising, .review] {
            #expect(WorkspaceSurface.historyDocument(page: "record", recordSection: .capture, recordPhase: activePhase) == .edits)
            #expect(WorkspaceSurface.historyDocument(page: "record", recordSection: .stream, recordPhase: activePhase) == .edits)
        }

        // TraySelectorRole(page:recordSection:)
        #expect(TraySelectorRole(page: "unify") == .storyboardMembership)
        #expect(TraySelectorRole(page: "record", recordSection: .composite) == .compositeSources)
        #expect(TraySelectorRole(page: "record", recordSection: .capture) == .recordAttachments)
        #expect(TraySelectorRole(page: "record", recordSection: .stream) == .recordAttachments)
        #expect(TraySelectorRole(page: "record") == .recordAttachments)
        #expect(TraySelectorRole(page: "media") == .choose)
    }

    @Test func compositeProjectRoleInferenceStarterLayoutsBadgesAndUniqueIDs() {
        let videoA = URL(fileURLWithPath: "/tmp/screen.mov")
        let videoB = URL(fileURLWithPath: "/tmp/camera.mp4")
        let videoC = URL(fileURLWithPath: "/tmp/slides.mkv")
        let stillA = URL(fileURLWithPath: "/tmp/bg.png")
        let stillB = URL(fileURLWithPath: "/tmp/slide.jpg")
        let audioA = URL(fileURLWithPath: "/tmp/voice.wav")
        let audioB = URL(fileURLWithPath: "/tmp/music.m4a")

        var sources: [CompositeSource] = []
        let firstVideoRole = CompositeProject.inferSourceRole(for: videoA, existingSources: sources)
        #expect(firstVideoRole == .screen)
        sources.append(CompositeSource(id: "screen", path: videoA.path, role: firstVideoRole))

        let secondVideoRole = CompositeProject.inferSourceRole(for: videoB, existingSources: sources)
        #expect(secondVideoRole == .camera)
        sources.append(CompositeSource(id: "camera", path: videoB.path, role: secondVideoRole))

        let thirdVideoRole = CompositeProject.inferSourceRole(for: videoC, existingSources: sources)
        #expect(thirdVideoRole == .content)
        sources.append(CompositeSource(id: "content", path: videoC.path, role: thirdVideoRole))

        let firstStillRole = CompositeProject.inferSourceRole(for: stillA, existingSources: sources)
        #expect(firstStillRole == .background)
        sources.append(CompositeSource(id: "background", path: stillA.path, role: firstStillRole, isStillImage: true))

        let secondStillRole = CompositeProject.inferSourceRole(for: stillB, existingSources: sources)
        #expect(secondStillRole == .content)

        let firstAudioRole = CompositeProject.inferSourceRole(for: audioA, existingSources: sources)
        #expect(firstAudioRole == .voice)
        sources.append(CompositeSource(id: "voice", path: audioA.path, role: firstAudioRole, hasAudio: true))

        let secondAudioRole = CompositeProject.inferSourceRole(for: audioB, existingSources: sources)
        #expect(secondAudioRole == .music)

        // Starter layout recommendations + built-in validity.
        func makeSources(_ roles: [CompositeSourceRole]) -> [CompositeSource] {
            roles.enumerated().map { idx, role in
                CompositeSource(id: "\(role.rawValue)-\(idx)", path: "/tmp/\(idx).mov", role: role)
            }
        }
        let recommendations: [([CompositeSourceRole], String)] = [
            ([.screen, .camera, .content], "presenter-thumbnail"),
            ([.screen, .camera], "presenter"),
            ([.screen, .content], "two-up"),
            ([.camera, .content], "side-by-side"),
            ([.camera], "camera"),
            ([.screen], "screen"),
            ([.content], "screen"),
            ([], "presenter"),
            ([.background, .voice], "presenter"),
        ]
        for (roles, expectedID) in recommendations {
            let layoutID = CompositeProject.recommendedStarterLayoutID(for: makeSources(roles))
            #expect(layoutID == expectedID, "roles \(roles)")
            #expect(CompositeLayout.builtIn(id: layoutID) != nil, "built-in layout must exist for \(layoutID)")
        }

        // Badge titles.
        #expect(CompositeProject.badgeTitle(for: .camera) == "Cam")
        #expect(CompositeProject.badgeTitle(for: .screen) == "Screen")
        #expect(CompositeProject.badgeTitle(for: .content) == "Slides")
        #expect(CompositeProject.badgeTitle(for: .background) == "BG")
        #expect(CompositeProject.badgeTitle(for: .voice) == "Audio")
        #expect(CompositeProject.badgeTitle(for: .music) == "Audio")
        #expect(CompositeProject.badgeTitle(for: .camera, hasRegion: true) == "Region")

        // Unique source IDs.
        #expect(CompositeProject.uniqueSourceID(for: .camera, existing: []) == "camera")
        #expect(CompositeProject.uniqueSourceID(for: .camera, existing: ["camera"]) == "camera-2")
        #expect(CompositeProject.uniqueSourceID(for: .camera, existing: ["camera", "camera-2"]) == "camera-3")
    }

    @Test func compositeNLEAdapterProjectsPlannedScenesTransitionsMarksAndAudio() throws {
        let project = CompositeProject(
            name: "Demo",
            sources: [
                CompositeSource(id: "screen", path: "screen.mov", role: .screen, label: "Screen Share", offsetSeconds: 0, durationSeconds: 20, hasAudio: false),
                CompositeSource(id: "camera", path: "camera.mov", role: .camera, label: "Host Cam", offsetSeconds: 1.5, durationSeconds: 18, hasAudio: true),
                CompositeSource(id: "music", path: "bed.m4a", role: .music, label: "Bed", offsetSeconds: 0, durationSeconds: 20, hasAudio: true),
            ],
            scenes: [
                CompositeScene(
                    id: "intro",
                    name: "Intro Card",
                    startSeconds: 0,
                    durationSeconds: 3,
                    layoutID: "title-card",
                    titleCard: CompositeTitleCard(title: "Welcome"),
                    transitionIn: .cut
                ),
                CompositeScene(
                    id: "main",
                    name: "Presenter Main",
                    startSeconds: 3,
                    durationSeconds: 10,
                    layoutID: "presenter",
                    focusSourceID: "screen",
                    cameraSourceID: "camera",
                    transitionIn: .crossfade(durationSeconds: 0.5)
                ),
                CompositeScene(
                    id: "outro",
                    startSeconds: 13,
                    layoutID: "camera",
                    cameraSourceID: "camera",
                    transitionIn: .cut
                ),
            ],
            audio: CompositeAudioSettings(primaryVoiceSourceID: "camera", musicDuckDB: -12),
            marks: [
                CompositeMark(id: "m1", timeSeconds: 5.25, label: "Key Insight"),
                CompositeMark(id: "m2", timeSeconds: 14.0, label: nil),
            ]
        )

        let plan = try CompositePlanner.plan(project)
        let baseDir = URL(fileURLWithPath: "/tmp/demo-project")
        let snapshot = CompositeNLEAdapter.project(CompositeNLEInput(
            project: project,
            plan: plan,
            playheadTime: 4.5,
            selectedSceneID: "main",
            selectedSourceID: "camera",
            sourceDurations: ["screen": 20, "camera": 18, "music": 20],
            baseDirectory: baseDir
        ))

        #expect(snapshot.capabilities == .compositeProject)
        #expect(snapshot.playheadTime == 4.5)
        #expect(abs(snapshot.totalDuration - 20.0) < 0.01)
        #expect(snapshot.frameRate == 30.0)

        // Scenes lane
        let videoLane = try #require(snapshot.lane(for: .video))
        #expect(snapshot.videoItems.count == 3)
        #expect(snapshot.videoItems[0].id == "intro" && snapshot.videoItems[0].kind == .chapterCard && snapshot.videoItems[0].sourceURL == nil)
        #expect(snapshot.videoItems[1].id == "main" && snapshot.videoItems[1].kind == .scene && snapshot.videoItems[1].isSelected)
        #expect(snapshot.videoItems[1].sourceURL == baseDir.appendingPathComponent("screen.mov").standardizedFileURL)
        #expect(snapshot.videoItems[2].id == "outro" && !snapshot.videoItems[2].isSelected)

        // Transitions
        #expect(videoLane.joins.count == 2)
        #expect(videoLane.joins[0].kind == .crossfade && abs(videoLane.joins[0].duration - 0.5) < 1e-6 && videoLane.joins[0].isEditable)
        #expect(videoLane.joins[1].kind == .cut && videoLane.joins[1].duration == 0)

        // Marks -> moments lane
        let momentsLane = try #require(snapshot.lane(for: .moments))
        #expect(momentsLane.items.count == 2)
        if case let .overlay(firstMark) = momentsLane.items[0] {
            #expect(firstMark.id == "mark:m1" && firstMark.title == "Key Insight" && firstMark.anchorTime == 5.25)
        } else {
            Issue.record("Expected overlay mark item")
        }

        // Sources -> audio lane with offsets, durations, primary voice & ducking metadata
        let audioLane = try #require(snapshot.lane(for: .audio))
        #expect(audioLane.items.count == 3)
        let audioItems: [NLEAudioItem] = audioLane.items.compactMap {
            if case let .audio(item) = $0 { return item }
            return nil
        }
        let cameraItem = try #require(audioItems.first { $0.id == "source:camera" })
        #expect(abs(cameraItem.timeRange.start - 1.5) < 1e-6)
        #expect(abs(cameraItem.timeRange.end - 19.5) < 1e-6)
        #expect(cameraItem.effects.contains { $0.shortCode == "VOX" })
        #expect(cameraItem.statusMessage?.contains("Primary voice") == true)

        let musicItem = try #require(audioItems.first { $0.id == "source:music" })
        #expect(musicItem.ducked)
        #expect(musicItem.effects.contains { $0.shortCode == "DCK" })

        // Fallback single scene when plan == nil and scenes is empty
        let emptyProject = CompositeProject(
            sources: [CompositeSource(id: "cam", path: "/tmp/cam.mov", role: .camera, durationSeconds: 12, hasAudio: true)]
        )
        let fallbackSnapshot = CompositeNLEAdapter.project(CompositeNLEInput(
            project: emptyProject,
            plan: nil,
            selectedSceneID: "scene-1"
        ))
        #expect(fallbackSnapshot.videoItems.count == 1)
        #expect(fallbackSnapshot.videoItems[0].id == "scene-1" && fallbackSnapshot.videoItems[0].title == "Camera" && fallbackSnapshot.videoItems[0].isSelected)
        #expect(fallbackSnapshot.totalDuration == 12)
        #expect(fallbackSnapshot.lane(for: .moments) == nil)
    }

    @Test func compositeNLEAdapterHandlesRegionsTrimsNegativeOffsetsUnplannedScenesAndOverrides() throws {
        let regionSource = CompositeSource(
            id: "cam-region",
            path: "/tmp/one-rec.mov",
            role: .camera,
            label: "Camera Region",
            offsetSeconds: 0,
            durationSeconds: 30,
            hasAudio: true,
            region: CompositeSourceRegion(
                rect: CompositeRect(x: 0.7, y: 0.7, width: 0.25, height: 0.25),
                startSeconds: 4.0,
                endSeconds: 12.0,
                label: "Stretch 2"
            )
        )
        let trimmedSource = CompositeSource(
            id: "screen-trimmed",
            path: "/tmp/screen.mov",
            role: .screen,
            label: "Trimmed Screen",
            offsetSeconds: 2.0,
            durationSeconds: 20,
            hasAudio: false,
            trimStartSeconds: 3.0,
            trimEndSeconds: 13.0
        )
        let negativeOffsetSource = CompositeSource(
            id: "voice-preroll",
            path: "/tmp/voice.wav",
            role: .voice,
            label: "Pre-roll Voice",
            offsetSeconds: -2.0,
            durationSeconds: 10,
            hasAudio: true
        )

        let project = CompositeProject(
            name: "Edge Cases",
            sources: [regionSource, trimmedSource, negativeOffsetSource],
            scenes: [
                CompositeScene(
                    id: "s1",
                    name: "Opening",
                    startSeconds: 0,
                    durationSeconds: 6,
                    layoutID: "presenter",
                    focusSourceID: "screen-trimmed",
                    cameraSourceID: "cam-region",
                    transitionIn: .cut
                ),
                CompositeScene(
                    id: "s2",
                    name: "Focus Cam",
                    startSeconds: 6,
                    durationSeconds: 8,
                    layoutID: "camera",
                    cameraSourceID: "cam-region",
                    transitionIn: .crossfade(durationSeconds: 0.75)
                ),
            ]
        )

        // Unplanned (`plan == nil`) with explicit `sourceDurations` override precedence.
        // `screen-trimmed` has stored duration 20, override 25 (trim 3..13 -> edited 10, offset +2 -> ends at 12).
        // `cam-region` has stored duration 30, override 16 (region 4..12 -> clamped inside 0..16 -> 4..12).
        // `voice-preroll` has offset -2, override 10 -> starts clamped at 0, ends at -2 + 10 = 8.
        let snapshot = CompositeNLEAdapter.project(CompositeNLEInput(
            project: project,
            plan: nil,
            playheadTime: 7.0,
            selectedSceneID: "s2",
            selectedSourceID: "cam-region",
            sourceDurations: [
                "cam-region": 16.0,
                "screen-trimmed": 25.0,
                "voice-preroll": 10.0,
            ]
        ))

        // Total duration comes from max(sources, scenes) -> cam-region ends at 16.0.
        #expect(abs(snapshot.totalDuration - 16.0) < 1e-6)

        let videoLane = try #require(snapshot.lane(for: .video))
        #expect(snapshot.videoItems.count == 2)
        #expect(snapshot.videoItems[0].id == "s1" && snapshot.videoItems[0].timeRange == NLETimeRange(start: 0, end: 6))
        #expect(snapshot.videoItems[1].id == "s2" && snapshot.videoItems[1].timeRange == NLETimeRange(start: 6, end: 14) && snapshot.videoItems[1].isSelected)
        #expect(videoLane.joins.count == 1)
        #expect(videoLane.joins[0].kind == .crossfade && abs(videoLane.joins[0].duration - 0.75) < 1e-6)
        #expect(snapshot.videoItems[1].effects.contains { $0.shortCode == "XF" })

        let audioLane = try #require(snapshot.lane(for: .audio))
        let audioItems: [NLEAudioItem] = audioLane.items.compactMap {
            if case let .audio(item) = $0 { return item }
            return nil
        }

        // Plan 81 virtual region clamps start/end to [4.0, 12.0].
        let regionItem = try #require(audioItems.first { $0.id == "source:cam-region" })
        #expect(abs(regionItem.timeRange.start - 4.0) < 1e-6)
        #expect(abs(regionItem.timeRange.end - 12.0) < 1e-6)

        // Trimmed source uses edited duration (13 - 3 = 10) starting at offset 2 -> [2.0, 12.0].
        let trimmedItem = try #require(audioItems.first { $0.id == "source:screen-trimmed" })
        #expect(abs(trimmedItem.timeRange.start - 2.0) < 1e-6)
        #expect(abs(trimmedItem.timeRange.end - 12.0) < 1e-6)

        // Negative offset clamps start to 0 and computes end as offset + edited (-2 + 10 = 8).
        let voiceItem = try #require(audioItems.first { $0.id == "source:voice-preroll" })
        #expect(abs(voiceItem.timeRange.start - 0.0) < 1e-6)
        #expect(abs(voiceItem.timeRange.end - 8.0) < 1e-6)

        // Verify sourceDurations override precedence over stored durationSeconds when untrimmed.
        let untrimmedProject = CompositeProject(
            sources: [
                CompositeSource(id: "clip", path: "/tmp/clip.mov", role: .screen, durationSeconds: 5, hasAudio: true),
            ]
        )
        let overriddenSnapshot = CompositeNLEAdapter.project(CompositeNLEInput(
            project: untrimmedProject,
            plan: nil,
            sourceDurations: ["clip": 14.5]
        ))
        #expect(abs(overriddenSnapshot.totalDuration - 14.5) < 1e-6)
    }

    @Test func recordPreviewLayoutFullscreenShortHeightsAndPictureAnchor() {
        let sectionsAndPhases: [(RecordSection?, RecordPhaseKind?, TrayTransport)] = [
            (.capture, .idle, .none),
            (.capture, .recording, .none),
            (.capture, .review, .recordReview),
            (.composite, .idle, .composite),
            (.stream, .idle, .none),
        ]

        // 1. Picture anchor across all Record subtabs, phases, lanes, and selector states in editor mode.
        let normalSize = CGSize(width: 840, height: 700)
        for (section, phase, expectedTransport) in sectionsAndPhases {
            for lanes in [true, false] {
                for selector in SelectorSize.allCases {
                    let layout = PreviewLayout(
                        in: normalSize,
                        inputs: PreviewLayout.Inputs(
                            page: "record",
                            preferences: LayoutPreferences(selector: selector, lanes: lanes),
                            mode: .editor,
                            media: .video,
                            hasLibraryMedia: true,
                            recordSection: section,
                            recordPhase: phase
                        )
                    )
                    let expectsBottom = (expectedTransport.supportsLanes && lanes) || selector != .hidden
                    let expectedAnchor: PictureAnchor = expectsBottom ? .bottom : .center
                    #expect(layout.pictureAnchor == expectedAnchor, "sec:\(String(describing: section)) phase:\(String(describing: phase)) lanes:\(lanes) sel:\(selector)")
                }
            }
        }

        // 2. Fullscreen mode on Record hides rail/selector and centers picture even when lanes show.
        for (section, phase, expectedTransport) in sectionsAndPhases {
            let fs = PreviewLayout(
                in: normalSize,
                inputs: PreviewLayout.Inputs(
                    page: "record",
                    preferences: LayoutPreferences(selector: .grid, lanes: true, inspector: true),
                    mode: .fullscreen,
                    media: .video,
                    hasLibraryMedia: true,
                    recordSection: section,
                    recordPhase: phase
                )
            )
            #expect(!fs.showsRail && !fs.showsInspector)
            #expect(!fs.selectorEligible && !fs.showsSelector && fs.filmstripHeight == 0)
            #expect(fs.transport == expectedTransport)
            #expect(fs.pictureAnchor == .center)
            #expect(fs.controlsPlacement == .none)
            #expect(abs(fs.canvasHeight + fs.trayHeight - normalSize.height) < 0.001)
        }

        // 3. Compact / short window heights (840x240 and 840x120) stay non-negative and keep canvas >= 1 pt.
        for shortSize in [CGSize(width: 840, height: 240), CGSize(width: 840, height: 120)] {
            for (section, phase, _) in sectionsAndPhases {
                for selector in [SelectorSize.strip, .rows, .grid, .hidden] {
                    let layout = PreviewLayout(
                        in: shortSize,
                        inputs: PreviewLayout.Inputs(
                            page: "record",
                            preferences: LayoutPreferences(selector: selector, lanes: true),
                            mode: .editor,
                            media: .video,
                            hasLibraryMedia: true,
                            recordSection: section,
                            recordPhase: phase
                        )
                    )
                    #expect(layout.canvasHeight >= 1, "\(shortSize) \(String(describing: section)) \(selector)")
                    #expect(layout.filmstripHeight >= 0, "\(shortSize) \(String(describing: section)) \(selector)")
                    #expect(layout.videoControlsHeight >= 0, "\(shortSize) \(String(describing: section)) \(selector)")
                    if shortSize.height >= layout.videoControlsHeight + 1 {
                        #expect(abs(layout.canvasHeight + layout.trayHeight - shortSize.height) < 0.001)
                    }
                }
            }
        }
    }

    // MARK: - UX-020: Per-surface tray starting state & Media/Styles still style shelf

    @Test func photoStyleShelfShowsForStillsInSinglePreviewOnMediaAndStylesOnly() {
        let size = CGSize(width: 840, height: 700)

        for page in WorkspaceSurface.allPages {
            let expectedPageEligible = (page == "media" || page == "looks")
            #expect(WorkspaceSurface.hasPhotoStyleShelf(page: page) == expectedPageEligible, "\(page)")

            for media in PreviewMediaKind.allCases {
                for arrangement in PreviewArrangement.allCases {
                    let expected = expectedPageEligible && media == .still && arrangement == .single
                    #expect(
                        WorkspaceSurface.hasPhotoStyleShelf(page: page, media: media, arrangement: arrangement) == expected,
                        "\(page) \(media) \(arrangement)"
                    )

                    let layout = PreviewLayout(
                        in: size,
                        inputs: PreviewLayout.Inputs(
                            page: page,
                            preferences: LayoutPreferences(arrangement: arrangement),
                            mode: .editor,
                            media: media,
                            hasLibraryMedia: true
                        )
                    )
                    #expect(layout.showsStyleCarousel == expected, "\(page) \(media) \(arrangement)")
                    #expect(
                        layout.styleCarouselHeight == (expected ? PreviewLayout.videoShelfHeight : 0),
                        "\(page) \(media) \(arrangement)"
                    )
                }
            }
        }

        // Fullscreen preview always suppresses the photo style shelf on both Media and Styles.
        for page in ["media", "looks"] {
            let fullscreen = PreviewLayout(
                in: size,
                inputs: PreviewLayout.Inputs(
                    page: page,
                    preferences: LayoutPreferences(arrangement: .single),
                    mode: .fullscreen,
                    media: .still,
                    hasLibraryMedia: true
                )
            )
            #expect(!fullscreen.showsStyleCarousel && fullscreen.styleCarouselHeight == 0, "\(page)")
        }
    }

    @Test func settingsAndHelpStartWithClipLanesHiddenWithoutMutatingPreferences() {
        let size = CGSize(width: 840, height: 700)
        let globalPrefs = LayoutPreferences(selector: .strip, lanes: true)

        // Media -> Settings -> Help -> Styles round-trip with untouched global preferences.
        let media = PreviewLayout(
            in: size,
            inputs: PreviewLayout.Inputs(
                page: "media",
                preferences: globalPrefs,
                mode: .editor,
                media: .video,
                hasLibraryMedia: true,
                hasStoredMoments: true,
                durationReady: true
            )
        )
        #expect(media.effectiveLanes && media.showsLanes && !media.lanesCollapsed)
        #expect(media.showsMomentsLane && media.lanesHeight == 122)

        for destination in ["settings", "help"] {
            #expect(WorkspaceSurface.lanesStartHidden(page: destination), "\(destination)")
            #expect(!WorkspaceSurface.effectiveLanes(for: destination, storedLanes: true), "\(destination)")

            let arrival = PreviewLayout(
                in: size,
                inputs: PreviewLayout.Inputs(
                    page: destination,
                    preferences: globalPrefs,
                    mode: .editor,
                    media: .video,
                    hasLibraryMedia: true,
                    hasStoredMoments: true,
                    durationReady: true
                )
            )
            // Clip lanes start hidden without mutating stored preferences.lanes; transport row stays visible.
            #expect(arrival.preferences.lanes == true, "\(destination)")
            #expect(!arrival.effectiveLanes && !arrival.showsLanes && arrival.lanesCollapsed, "\(destination)")
            #expect(arrival.showsTransport && arrival.transport == .clip, "\(destination)")
            #expect(arrival.lanesHeight == 0 && arrival.videoControlsHeight == PreviewLayout.transportHeight, "\(destination)")
            #expect(!arrival.showsMomentsLane && arrival.momentsReady, "\(destination)")
            #expect(arrival.pictureAnchor == .bottom, "\(destination)") // selector is shown

            // With selector hidden too, hidden lanes centre the picture.
            let hiddenSelector = PreviewLayout(
                in: size,
                inputs: PreviewLayout.Inputs(
                    page: destination,
                    preferences: LayoutPreferences(selector: .hidden, lanes: true),
                    mode: .editor,
                    media: .video,
                    hasLibraryMedia: true
                )
            )
            #expect(!hiddenSelector.showsLanes && hiddenSelector.pictureAnchor == .center, "\(destination)")

            // Explicit per-visit override shows lanes cleanly on Settings / Help.
            let overriddenOn = PreviewLayout(
                in: size,
                inputs: PreviewLayout.Inputs(
                    page: destination,
                    preferences: globalPrefs,
                    mode: .editor,
                    media: .video,
                    hasLibraryMedia: true,
                    hasStoredMoments: true,
                    durationReady: true,
                    lanesOverride: true
                )
            )
            #expect(overriddenOn.effectiveLanes && overriddenOn.showsLanes && !overriddenOn.lanesCollapsed, "\(destination)")
            #expect(overriddenOn.showsMomentsLane && overriddenOn.lanesHeight == 122, "\(destination)")
            #expect(overriddenOn.videoControlsHeight == PreviewLayout.transportHeight + 122, "\(destination)")
        }

        // Returning to Styles with untouched globalPrefs restores clip lanes cleanly.
        let styles = PreviewLayout(
            in: size,
            inputs: PreviewLayout.Inputs(
                page: "looks",
                preferences: globalPrefs,
                mode: .editor,
                media: .video,
                hasLibraryMedia: true,
                hasStoredMoments: true,
                durationReady: true
            )
        )
        #expect(styles.preferences.lanes && styles.effectiveLanes && styles.showsLanes && styles.lanesHeight == 122)
    }

    @Test func customTimelineLanesHeightAndExtraTrayHeightConserveHeightAndRespectMinimumCanvas() {
        let size = CGSize(width: 840, height: 700)
        let inputs = PreviewLayout.Inputs(
            page: "media",
            preferences: LayoutPreferences(selector: .strip, lanes: true),
            mode: .editor,
            media: .video,
            hasLibraryMedia: true,
            hasStoredMoments: true,
            durationReady: true
        )

        // Default remains unchanged.
        let baseline = PreviewLayout(in: size, inputs: inputs)
        #expect(baseline.lanesHeight == 122)
        #expect(baseline.extraTrayHeight == 0)
        #expect(baseline.videoControlsHeight == PreviewLayout.transportHeight + 122)
        #expect(abs(baseline.canvasHeight + baseline.trayHeight - size.height) < 0.001)

        // Custom clip lanes height (e.g. Standard NLE stack with ruler + moments + 2 text rows + video + audio = 194 pt)
        // plus extra tray banners/pills (e.g. 52 pt).
        let expanded = PreviewLayout(
            in: size,
            inputs: inputs,
            timelineLanesHeight: 194,
            extraTrayHeight: 52
        )
        #expect(expanded.lanesHeight == 194)
        #expect(expanded.extraTrayHeight == 52)
        #expect(expanded.videoControlsHeight == PreviewLayout.transportHeight + 194)
        #expect(expanded.trayHeight == PreviewLayout.transportHeight + 194 + 52 + expanded.filmstripHeight)
        #expect(abs(expanded.canvasHeight + expanded.trayHeight - size.height) < 0.001)
        #expect(abs(expanded.mediaSelectorTop + expanded.filmstripHeight - size.height) < 0.001)
        #expect(expanded.canvasHeight < baseline.canvasHeight)

        // Custom timelineLanesHeight is ignored when lanes are hidden, while extraTrayHeight (e.g. hidden-edits trace) still applies.
        let collapsedInputs = PreviewLayout.Inputs(
            page: "media",
            preferences: LayoutPreferences(selector: .strip, lanes: false),
            mode: .editor,
            media: .video,
            hasLibraryMedia: true
        )
        let collapsed = PreviewLayout(
            in: size,
            inputs: collapsedInputs,
            timelineLanesHeight: 194,
            extraTrayHeight: 24
        )
        #expect(!collapsed.showsLanes && collapsed.lanesHeight == 0)
        #expect(collapsed.extraTrayHeight == 24)
        #expect(collapsed.trayHeight == PreviewLayout.transportHeight + 24 + collapsed.filmstripHeight)
        #expect(abs(collapsed.canvasHeight + collapsed.trayHeight - size.height) < 0.001)

        // Short window still respects minimum canvas floor (>= 1 pt).
        let short = PreviewLayout(
            in: CGSize(width: 400, height: 260),
            inputs: inputs,
            timelineLanesHeight: 194,
            extraTrayHeight: 52
        )
        #expect(short.canvasHeight >= 1)

        // Unify storyboard supports custom timelineLanesHeight (e.g. 152 pt with soundtrack music lane) when lanes are shown.
        let unifyInputs = PreviewLayout.Inputs(
            page: "unify",
            preferences: LayoutPreferences(selector: .strip, lanes: true),
            mode: .editor,
            media: .none,
            hasLibraryMedia: true
        )
        let unifyDefault = PreviewLayout(in: size, inputs: unifyInputs)
        #expect(unifyDefault.showsLanes && unifyDefault.lanesHeight == PreviewLayout.unifyLanesHeight)
        #expect(unifyDefault.videoControlsHeight == PreviewLayout.transportHeight + PreviewLayout.unifyLanesHeight)

        let unifyWithMusic = PreviewLayout(in: size, inputs: unifyInputs, timelineLanesHeight: 152)
        #expect(unifyWithMusic.showsLanes && unifyWithMusic.lanesHeight == 152)
        #expect(unifyWithMusic.videoControlsHeight == PreviewLayout.transportHeight + 152)
        #expect(abs(unifyWithMusic.canvasHeight + unifyWithMusic.trayHeight - size.height) < 0.001)

        let unifyCollapsed = PreviewLayout(
            in: size,
            inputs: PreviewLayout.Inputs(
                page: "unify",
                preferences: LayoutPreferences(selector: .strip, lanes: false),
                mode: .editor,
                media: .none,
                hasLibraryMedia: true
            ),
            timelineLanesHeight: 152
        )
        #expect(!unifyCollapsed.showsLanes && unifyCollapsed.lanesCollapsed && unifyCollapsed.lanesHeight == 0)
        #expect(unifyCollapsed.videoControlsHeight == PreviewLayout.transportHeight)
    }

    @Test func mediaCullSuppressesPhotoStyleShelfAndSelectorOverrideRevealsHiddenTray() {
        let hiddenPrefs = LayoutPreferences(selector: .hidden, lanes: true)
        let size = CGSize(width: 1100, height: 800)

        // Browse on Media with a still shows PhotoStyleCarousel; Cull suppresses it (Plan 115).
        let browseRegions = PreviewLayout.resolve(PreviewLayout.Inputs(
            page: "media",
            preferences: LayoutPreferences(selector: .strip),
            media: .still,
            hasLibraryMedia: true,
            cullActive: false
        ))
        let cullRegions = PreviewLayout.resolve(PreviewLayout.Inputs(
            page: "media",
            preferences: LayoutPreferences(selector: .strip),
            media: .still,
            hasLibraryMedia: true,
            cullActive: true
        ))
        #expect(browseRegions.showsStyleCarousel)
        #expect(!cullRegions.showsStyleCarousel)
        #expect(PreviewLayout(in: size, inputs: PreviewLayout.Inputs(
            page: "media", preferences: LayoutPreferences(selector: .strip),
            media: .still, hasLibraryMedia: true, cullActive: true
        )).styleCarouselHeight == 0)

        // Temporary selectorOverride reveals the tray on Media when user preference is .hidden (Decision 2A).
        let revealed = PreviewLayout.resolve(PreviewLayout.Inputs(
            page: "media",
            preferences: hiddenPrefs,
            media: .still,
            hasLibraryMedia: true,
            selectorOverride: .strip
        ))
        #expect(revealed.showsSelector)
        #expect(revealed.selector == .strip)

        // Leaving Media (no override) respects the untouched hidden preference.
        let onStyles = PreviewLayout.resolve(PreviewLayout.Inputs(
            page: "looks",
            preferences: hiddenPrefs,
            media: .still,
            hasLibraryMedia: true,
            selectorOverride: nil
        ))
        #expect(!onStyles.showsSelector)
        #expect(onStyles.selector == .hidden)
    }
}

import CoreGraphics
import CoreMedia
import Foundation
import os
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct NLETimelineTests {
    // MARK: - NLETimeRange

    @Test func timeRangeSanitizesAndClamps() throws {
        let inverted = NLETimeRange(start: 5, end: 2)
        #expect(inverted.start == 5)
        #expect(inverted.end == 5)
        #expect(inverted.duration == 0)
        #expect(inverted.isEmpty)

        let nonFinite = NLETimeRange(start: .nan, end: .infinity)
        #expect(nonFinite == .zero)

        let span = NLETimeRange(start: 1.5, end: 6.5)
        #expect(span.duration == 5.0)
        #expect(!span.isEmpty)
        #expect(span.contains(1.5))
        #expect(span.contains(4.0))
        #expect(span.contains(6.5))
        #expect(!span.contains(1.49))
        #expect(!span.contains(.nan))

        let clamped = span.clamped(to: NLETimeRange(start: 2.0, end: 5.0))
        #expect(clamped == NLETimeRange(start: 2.0, end: 5.0))

        let overlap = span.intersection(with: NLETimeRange(start: 4.0, end: 9.0))
        #expect(overlap == NLETimeRange(start: 4.0, end: 6.5))
        #expect(span.intersection(with: NLETimeRange(start: 6.5, end: 8.0)) == nil)

        // Codable round-trip preserves values and sanitizes inverted JSON
        let rawJSON = Data(#"{"start":8.0,"end":3.0}"#.utf8)
        let decoded = try JSONDecoder().decode(NLETimeRange.self, from: rawJSON)
        #expect(decoded == NLETimeRange(start: 8.0, end: 8.0))
    }

    // MARK: - Zoom & Coordinate Math

    @Test func zoomBoundsAndPixelSnapping() {
        let fit = NLETimelineGeometry.fitPixelsPerSecond(duration: 10.0, viewportWidth: 800.0)
        #expect(abs(fit - 80.0) < 1e-9)
        #expect(NLETimelineGeometry.minPixelsPerSecond(duration: 10.0, viewportWidth: 800.0) == fit)

        // Very long duration clamps down to 0.1 pt/s floor
        let longFit = NLETimelineGeometry.minPixelsPerSecond(duration: 50_000.0, viewportWidth: 500.0)
        #expect(longFit == NLETimelineGeometry.absoluteMinPixelsPerSecond)

        // Very short duration caps at maxPixelsPerSecond (600)
        let shortFit = NLETimelineGeometry.fitPixelsPerSecond(duration: 0.2, viewportWidth: 800.0)
        #expect(shortFit == NLETimelineGeometry.maxPixelsPerSecond)

        let zoomedIn = NLETimelineGeometry.zoomIn(80.0, duration: 10.0, viewportWidth: 800.0)
        #expect(abs(zoomedIn - 80.0 * 1.35) < 1e-9)
        let zoomedOut = NLETimelineGeometry.zoomOut(zoomedIn, duration: 10.0, viewportWidth: 800.0)
        #expect(abs(zoomedOut - 80.0) < 1e-6)
        let flooredOut = NLETimelineGeometry.zoomOut(80.0, duration: 10.0, viewportWidth: 800.0)
        #expect(abs(flooredOut - 80.0) < 1e-9)

        #expect(NLETimelineGeometry.contentWidth(duration: 10, pixelsPerSecond: 100, viewportWidth: 800) == 1000)
        #expect(NLETimelineGeometry.contentWidth(duration: 10, pixelsPerSecond: 50, viewportWidth: 800) == 800)

        // 1x and 2x pixel snapping
        #expect(NLETimelineGeometry.x(forTime: 1.0 / 3.0, pixelsPerSecond: 100, displayScale: 1.0) == 33.0)
        #expect(NLETimelineGeometry.x(forTime: 1.0 / 3.0, pixelsPerSecond: 100, displayScale: 2.0) == 33.5)
        #expect(abs(NLETimelineGeometry.time(forX: 250, pixelsPerSecond: 100, duration: 10) - 2.5) < 1e-9)
        #expect(NLETimelineGeometry.time(forX: 5000, pixelsPerSecond: 100, duration: 10) == 10.0)
        #expect(NLETimelineGeometry.time(forX: -50, pixelsPerSecond: 100, duration: 10) == 0.0)

        let rect = NLETimelineGeometry.rect(
            for: NLETimeRange(start: 1.0, end: 3.5),
            pixelsPerSecond: 100.0,
            height: 44.0,
            displayScale: 2.0
        )
        #expect(rect == CGRect(x: 100, y: 0, width: 250, height: 44))
    }

    @Test func scrollAnchorAndPlayheadVisibility() {
        // Keep time 4.0s at viewport x = 200 when zooming to 150 pt/s (content 1500, viewport 600)
        let scroll = NLETimelineGeometry.scrollOffsetPreservingAnchor(
            anchorTime: 4.0,
            viewportAnchorX: 200.0,
            newPixelsPerSecond: 150.0,
            contentWidth: 1500.0,
            viewportWidth: 600.0
        )
        #expect(abs(scroll - 400.0) < 1e-9)

        // Clamped to 0..maxOffset
        let clampedLow = NLETimelineGeometry.scrollOffsetPreservingAnchor(
            anchorTime: 0.5,
            viewportAnchorX: 300.0,
            newPixelsPerSecond: 100.0,
            contentWidth: 1000.0,
            viewportWidth: 600.0
        )
        #expect(clampedLow == 0)

        // Playhead inside visible window doesn't move scroll
        let unchanged = NLETimelineGeometry.scrollOffsetToKeepPlayheadVisible(
            playheadTime: 3.0,
            currentScrollOffset: 100.0,
            pixelsPerSecond: 100.0,
            contentWidth: 1200.0,
            viewportWidth: 500.0,
            margin: 24.0
        )
        #expect(unchanged == 100.0)

        // Playhead past right edge scrolls forward
        let scrolledRight = NLETimelineGeometry.scrollOffsetToKeepPlayheadVisible(
            playheadTime: 7.0,
            currentScrollOffset: 100.0,
            pixelsPerSecond: 100.0,
            contentWidth: 1200.0,
            viewportWidth: 500.0,
            margin: 24.0
        )
        #expect(abs(scrolledRight - (700.0 - (500.0 - 24.0))) < 1e-9)
    }

    // MARK: - Adaptive Ruler Ticks

    @Test func adaptiveRulerTicksAcrossFrameRatesAndZooms() {
        for fps in [24.0, 30.0, 60.0] {
            // Frame-level zoom -> MM:SS:fr labels
            let frameZoomPPS = fps * 80.0
            let frameTicks = NLETimelineGeometry.rulerTicks(
                duration: 2.0,
                frameRate: fps,
                pixelsPerSecond: frameZoomPPS,
                visibleRange: NLETimeRange(start: 0, end: 0.5)
            )
            let majorFrameTicks = frameTicks.filter(\.isMajor)
            #expect(!majorFrameTicks.isEmpty)
            #expect(majorFrameTicks.allSatisfy { ($0.label ?? "").split(separator: ":").count == 3 })

            // Sub-second zoom -> MM:SS.ff labels
            let subSecTicks = NLETimelineGeometry.rulerTicks(
                duration: 10.0,
                frameRate: fps,
                pixelsPerSecond: 300.0,
                visibleRange: NLETimeRange(start: 1.0, end: 3.0)
            )
            let majorSubSec = subSecTicks.filter(\.isMajor)
            #expect(!majorSubSec.isEmpty)
            #expect(majorSubSec.allSatisfy { ($0.label ?? "").contains(".") })
            #expect(subSecTicks.contains { !$0.isMajor })

            // Multi-second zoom -> MM:SS labels
            let coarseTicks = NLETimelineGeometry.rulerTicks(
                duration: 120.0,
                frameRate: fps,
                pixelsPerSecond: 15.0
            )
            let majorCoarse = coarseTicks.filter(\.isMajor)
            #expect(!majorCoarse.isEmpty)
            #expect(majorCoarse.allSatisfy { label in
                let text = label.label ?? ""
                return !text.contains(".") && text.split(separator: ":").count == 2
            })
        }
    }

    // MARK: - Magnetic Snapping

    @Test func magneticSnappingThresholdsExclusionsAndPriority() {
        let segA = NLEVideoItem(
            id: "a",
            title: "A",
            timeRange: NLETimeRange(start: 0, end: 5),
            sourceTimeRange: NLETimeRange(start: 0, end: 5),
            kind: .clip
        )
        let segB = NLEVideoItem(
            id: "b",
            title: "B",
            timeRange: NLETimeRange(start: 5, end: 10),
            sourceTimeRange: NLETimeRange(start: 5, end: 10),
            kind: .clip
        )
        let join = NLETransitionItem(
            id: "join:a:b",
            afterItemID: "a",
            beforeItemID: "b",
            joinTime: 5.0,
            duration: 0,
            kind: .cut,
            kindTitle: "Cut",
            icon: "scissors"
        )
        let moment = NLEOverlayItem(
            id: "m1",
            title: "Hook",
            timeRange: NLETimeRange(start: 2.0, end: 4.0),
            anchorTime: 2.5,
            category: .moment
        )
        let snapshot = NLETimelineSnapshot(
            totalDuration: 10.0,
            playheadTime: 7.0,
            frameRate: 30,
            beatGrid: [1.0, 3.0, 5.0],
            lanes: [
                NLELane(id: "moments", kind: .moments, title: "Moments", items: [.overlay(moment)]),
                NLELane(id: "video", kind: .video, title: "Video", items: [.video(segA), .video(segB)], joins: [join]),
            ],
            capabilities: .singleClipVideo,
            suggestedCutTimes: [8.5]
        )

        let targets = NLETimelineGeometry.snapTargets(from: snapshot, includePlayhead: true)
        #expect(targets.contains { $0.kind == .cut && abs($0.time - 5.0) < 1e-6 })
        #expect(targets.contains { $0.kind == .moment && abs($0.time - 2.5) < 1e-6 })
        #expect(targets.contains { $0.kind == .beat && abs($0.time - 3.0) < 1e-6 })
        #expect(targets.contains { $0.kind == .playhead && abs($0.time - 7.0) < 1e-6 })

        // At 100 pt/s, 8 pt threshold = 0.08 s. 5.05 s snaps to cut at 5.0 (cut beats beat & itemEdge at 5.0).
        let hit = NLETimelineGeometry.snap(time: 5.05, targets: targets, pixelsPerSecond: 100.0)
        #expect(hit?.snappedTime == 5.0)
        #expect(hit?.target.kind == .cut)
        #expect(abs((hit?.deltaSeconds ?? 0) - (-0.05)) < 1e-9)

        // Outside 8 pt threshold -> nil
        #expect(NLETimelineGeometry.snap(time: 5.15, targets: targets, pixelsPerSecond: 100.0) == nil)

        // Disabled snapping -> nil
        #expect(NLETimelineGeometry.snap(time: 5.01, targets: targets, pixelsPerSecond: 100.0, enabled: false) == nil)

        // Excluding .playhead skips 7.0
        #expect(NLETimelineGeometry.snap(time: 7.02, targets: targets, pixelsPerSecond: 100.0)?.target.kind == .playhead)
        #expect(NLETimelineGeometry.snap(time: 7.02, targets: targets, pixelsPerSecond: 100.0, excludingKinds: [.playhead]) == nil)
    }

    // MARK: - Deterministic Hit Testing

    @Test func hitTestFollowsStrictPriorityOrder() {
        let badge1 = NLEEffectBadge(
            id: "style.look",
            category: .style,
            label: "Warm",
            shortCode: "LUT",
            detail: "Warm",
            targetInspectorSection: "styles.layers"
        )
        let badge2 = NLEEffectBadge(
            id: "stabilise.clip",
            category: .stabilise,
            label: "Stabilised",
            shortCode: "STB",
            detail: "Smooth",
            targetInspectorSection: "picture.stabilisation",
            canToggleBypass: true
        )
        let itemA = NLEVideoItem(
            id: "segA",
            title: "A",
            timeRange: NLETimeRange(start: 0, end: 2),
            sourceTimeRange: NLETimeRange(start: 0, end: 2),
            kind: .clip,
            effects: [badge1, badge2]
        )
        let itemB = NLEVideoItem(
            id: "segB",
            title: "B",
            timeRange: NLETimeRange(start: 2, end: 4),
            sourceTimeRange: NLETimeRange(start: 2, end: 4),
            kind: .clip,
            effects: []
        )
        let join = NLETransitionItem(
            id: "join:segA:segB",
            afterItemID: "segA",
            beforeItemID: "segB",
            joinTime: 2.0,
            duration: 0.2,
            kind: .crossfade,
            kindTitle: "Crossfade",
            icon: "arrow.left.and.right",
            isEditable: true
        )
        let snapshot = NLETimelineSnapshot(
            totalDuration: 4.0,
            lanes: [NLELane(id: "video", kind: .video, title: "Video", items: [.video(itemA), .video(itemB)], joins: [join])],
            capabilities: .unifyReel
        )
        let laneRect = CGRect(x: 0, y: 100, width: 400, height: 60)
        let pps = 100.0

        // 1. Transition join zone beats trim handles and items (join at x=200, width=22 -> [189, 211])
        #expect(
            NLETimelineGeometry.hitTest(point: CGPoint(x: 200, y: 150), in: snapshot, videoLaneRect: laneRect, pixelsPerSecond: pps)
                == .transition(id: "join:segA:segB")
        )

        // 2. Leading trim handle on segA (x=4) when canTrim == true
        #expect(
            NLETimelineGeometry.hitTest(point: CGPoint(x: 4, y: 150), in: snapshot, videoLaneRect: laneRect, pixelsPerSecond: pps)
                == .trimHandle(itemID: "segA", edge: .leading)
        )

        // Trailing trim handle on segB (x=396)
        #expect(
            NLETimelineGeometry.hitTest(point: CGPoint(x: 396, y: 120), in: snapshot, videoLaneRect: laneRect, pixelsPerSecond: pps)
                == .trimHandle(itemID: "segB", edge: .trailing)
        )

        // When canTrim == false, x=4 inside bottom strip falls through to effect badge
        #expect(
            NLETimelineGeometry.hitTest(
                point: CGPoint(x: 4, y: 150),
                in: snapshot,
                videoLaneRect: laneRect,
                pixelsPerSecond: pps,
                capabilities: .singleClipVideo
            ) == .effectBadge(itemID: "segA", badgeID: "style.look")
        )

        // 3. Bottom effect badge strip: first half hits badge1, second half hits badge2
        #expect(
            NLETimelineGeometry.hitTest(point: CGPoint(x: 50, y: 152), in: snapshot, videoLaneRect: laneRect, pixelsPerSecond: pps)
                == .effectBadge(itemID: "segA", badgeID: "style.look")
        )
        #expect(
            NLETimelineGeometry.hitTest(point: CGPoint(x: 150, y: 152), in: snapshot, videoLaneRect: laneRect, pixelsPerSecond: pps)
                == .effectBadge(itemID: "segA", badgeID: "stabilise.clip")
        )

        // 4. Upper body hits videoItem
        #expect(
            NLETimelineGeometry.hitTest(point: CGPoint(x: 50, y: 120), in: snapshot, videoLaneRect: laneRect, pixelsPerSecond: pps)
                == .videoItem(id: "segA")
        )

        // 5. Outside lane rect hits background
        #expect(
            NLETimelineGeometry.hitTest(point: CGPoint(x: 50, y: 20), in: snapshot, videoLaneRect: laneRect, pixelsPerSecond: pps)
                == .background
        )
    }

    // MARK: - SingleClipNLEAdapter

    @Test func uneditedVideoAndStillProduceNoEffectsAndConditionalLanes() {
        let videoSnapshot = GradeTimelineAdapter.project(
            SingleClipNLEInput(
                sourceURL: URL(fileURLWithPath: "/tmp/clip.mov"),
                isVideo: true,
                grade: Grade(),
                sourceDuration: 4.0,
                frameRate: 30
            )
        )
        #expect(videoSnapshot.schemaVersion == 1)
        #expect(videoSnapshot.totalDuration == 4.0)
        #expect(videoSnapshot.capabilities == .singleClipVideo)
        #expect(videoSnapshot.lanes.map(\.kind) == [.video, .audio])
        #expect(videoSnapshot.videoItems.count == 1)
        #expect(videoSnapshot.videoItems[0].effects.isEmpty)
        #expect(videoSnapshot.transitions.isEmpty)
        #expect(videoSnapshot.activeEffectSummary.isEmpty)

        let stillSnapshot = SingleClipNLEAdapter.project(
            SingleClipNLEInput(
                sourceURL: URL(fileURLWithPath: "/tmp/photo.png"),
                isVideo: false,
                grade: Grade(),
                sourceDuration: 0
            )
        )
        #expect(stillSnapshot.totalDuration == SingleClipNLEAdapter.defaultStillDuration)
        #expect(stillSnapshot.capabilities == .singleClipStill)
        #expect(stillSnapshot.lanes.map(\.kind) == [.video])
        #expect(stillSnapshot.videoItems.count == 1)
        #expect(stillSnapshot.videoItems[0].kind == .still)
        #expect(stillSnapshot.videoItems[0].effects.isEmpty)
        #expect(stillSnapshot.activeEffectSummary.isEmpty)
    }

    @Test func adapterProjectsAllEffectCategoriesBypassedLayersAudioEnvelopeAndLanes() throws {
        var grade = Grade()
        grade.look = Cube(stock: .warm)
        grade.strength = 0.85
        grade.autoMode = .auto
        grade.picture.exposure = 0.5
        grade.picture.rgb.shadows.red = 0.1
        grade.picture.depth = DepthAdjustments(
            blur: LensBlurSettings(amount: 0.45),
            haze: AtmosphericHazeSettings(amount: 0.25)
        )
        grade.retouch = [
            try RetouchSpot(center: CGPoint(x: 0.5, y: 0.5), radius: 0.02, sourceOffset: CGPoint(x: 0.1, y: 0.0)),
            try RetouchSpot(center: CGPoint(x: 0.3, y: 0.4), radius: 0.02, sourceOffset: CGPoint(x: -0.1, y: 0.0)),
        ]
        grade.crop = .square
        grade.geometry.straighten = 2.5
        grade.stabilisation.enabled = true
        grade.stabilisation.mode = .tripod

        // Active smart-masked style layer + bypassed style layer
        let activeLayer = StyleLayerDecision(
            name: "Subject Pop",
            styleKey: "warm",
            strength: 0.7,
            enabled: true,
            mask: .smart,
            smartMask: SmartMaskConfig(kind: .subject)
        )
        let bypassedLayer = StyleLayerDecision(
            name: "Cool Wash",
            styleKey: "cool",
            strength: 0.5,
            enabled: false,
            mask: .whole
        )
        grade.styleLayers = [activeLayer, bypassedLayer]

        // Clip-level shot match
        grade.shotMatch = ShotMatchLayer(
            reference: ShotMatchReference(sourceSummary: "Ref.jpg"),
            parameters: ShotMatchParameters(exposureEV: 0.6),
            options: ShotMatchOptions(enabled: true)
        )

        // Audio edits
        grade.audio.voiceMode = .isolate
        grade.audio.noiseReduction = 0.4
        grade.audio.normalizeLoudness = true
        grade.audio.gainDB = 6.0
        grade.audio.highPassHz = 80.0

        // Timed + untimed text overlays
        var timedText = TextOverlay(kind: .text)
        timedText.content = "Lower Third"
        timedText.start = 1.0
        timedText.end = 3.0
        var untimedTitle = TextOverlay(kind: .title)
        untimedTitle.content = "Opening"
        grade.textOverlays = [timedText, untimedTitle]

        // Timeline edits: split at 3.0s, speed 2x on segment 0, freeze at 3.0s, delete trailing gap
        let sourceDuration = CMTime(value: 6, timescale: 1)
        let splitResult = grade.splitTimeline(at: CMTime(value: 3, timescale: 1), sourceDuration: sourceDuration)
        let secondSection = try #require(splitResult)
        let segsBefore = grade.timeline.segments(sourceDuration: sourceDuration)
        let speedApplied = grade.timeline.setSpeed(
            segmentID: segsBefore[0].id,
            rate: RationalRate(numerator: 2, denominator: 1)!,
            sourceDuration: sourceDuration
        )
        #expect(speedApplied)
        let freezeID = grade.insertTimelineFreezeFrame(at: CMTime(value: 3, timescale: 1), duration: CMTime(value: 1, timescale: 1), sourceDuration: sourceDuration)
        #expect(freezeID != nil)

        // Per-shot picture override on second section
        var delta = ShotPictureDelta()
        try delta.set(0.3, for: .contrast)
        try grade.shotGrades.setPictureDelta(delta, for: secondSection)

        let segments = grade.timeline.segments(sourceDuration: sourceDuration)
        let keptMoment = try Moment(
            sourceTime: CMTime(value: 1, timescale: 1),
            sourceStart: CMTime(value: 0, timescale: 1),
            sourceEnd: CMTime(value: 2, timescale: 1),
            origin: .user,
            score: 1.0,
            reasons: [.manual],
            state: .kept,
            label: "Intro"
        )
        let dismissedMoment = try Moment(
            sourceTime: CMTime(value: 4, timescale: 1),
            sourceStart: CMTime(value: 3, timescale: 1),
            sourceEnd: CMTime(value: 5, timescale: 1),
            origin: .auto,
            score: 0.8,
            reasons: [.speech],
            state: .dismissed
        )

        let snapshot = SingleClipNLEAdapter.project(
            SingleClipNLEInput(
                sourceURL: URL(fileURLWithPath: "/tmp/scene.mov"),
                isVideo: true,
                grade: grade,
                sourceDuration: 6.0,
                frameRate: 30,
                playheadTime: 1.25,
                segments: segments,
                selectedSegmentID: segments.first?.id,
                moments: [keptMoment, dismissedMoment],
                audioWaveform: StereoWaveform(left: [0.1, 0.5, 0.2], right: [0.1, 0.4, 0.2], channelCount: 2),
                audioChannelCount: 2,
                depthFocusKeyframes: [NLEFocusKeyframeInput(sourceTime: 1.0, editedTime: 0.5, focusDepth: 0.35)],
                showShotIndices: true
            )
        )

        // Conditional lanes: moments, overlays, keyframes, video, audio (no music/scenes)
        #expect(snapshot.lanes.map(\.kind) == [.moments, .overlays, .keyframes, .video, .audio])

        // Non-overlapping video segments and exact consecutive cut transitions
        let videos = snapshot.videoItems
        #expect(videos.count == segments.count)
        for index in 0..<(videos.count - 1) {
            #expect(videos[index].timeRange.end <= videos[index + 1].timeRange.start + 1e-9)
        }
        #expect(snapshot.transitions.count == videos.count - 1)
        #expect(snapshot.transitions.allSatisfy { $0.kind == .cut && !$0.isEditable })

        // Verify expected categories across activeEffectSummary
        let categories = Set(snapshot.activeEffectSummary.map(\.category))
        #expect(categories.contains(.style))
        #expect(categories.contains(.colour))
        #expect(categories.contains(.mask))
        #expect(categories.contains(.retouch))
        #expect(categories.contains(.depth))
        #expect(categories.contains(.framing))
        #expect(categories.contains(.stabilise))
        #expect(categories.contains(.retime))
        #expect(categories.contains(.audio))

        // Bypassed style layer stays visible & toggleable
        let bypassedBadge = try #require(snapshot.activeEffectSummary.first { $0.sourceEntityID == bypassedLayer.id && $0.category == .style })
        #expect(!bypassedBadge.isActive)
        #expect(bypassedBadge.isBypassed)
        #expect(bypassedBadge.canToggleBypass)

        // Retouch count label, Tripod Lock label, and Shot Grade override
        #expect(snapshot.activeEffectSummary.contains { $0.id == "retouch.spots" && $0.label == "Retouch 2" })
        #expect(snapshot.activeEffectSummary.contains { $0.id == "stabilise.clip" && $0.label == "Tripod Lock" && $0.canToggleBypass })
        #expect(snapshot.activeEffectSummary.contains { $0.label == "Shot Grade" && $0.sourceEntityID == secondSection })

        // Moments lane excludes dismissed moment
        let momentLane = try #require(snapshot.lane(for: .moments))
        #expect(momentLane.items.count == 1)

        // Overlays lane spans full duration for untimed title
        let overlayLane = try #require(snapshot.lane(for: .overlays))
        #expect(overlayLane.items.count == 2)
        if case .overlay(let untimed) = overlayLane.items[1] {
            #expect(abs(untimed.timeRange.start) < 1e-9)
            #expect(abs(untimed.timeRange.end - snapshot.totalDuration) < 1e-9)
        } else {
            Issue.record("Expected overlay item")
        }

        // Audio gain envelope drops to 0.0 during freeze segment and uses +6 dB (~2.0) on playable segments
        let audioLane = try #require(snapshot.lane(for: .audio))
        if case .audio(let audioItem) = audioLane.items.first {
            #expect(audioItem.channelCount == 2)
            #expect(audioItem.gainEnvelope.contains { abs($0.gainLinear - 0.0) < 1e-6 })
            #expect(audioItem.gainEnvelope.contains { abs($0.gainLinear - pow(10.0, 6.0 / 20.0)) < 1e-3 })
            #expect(audioItem.effects.count == 5)
        } else {
            Issue.record("Expected audio item")
        }

        // Snapshot Codable round-trip
        let encoded = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(NLETimelineSnapshot.self, from: encoded)
        #expect(decoded == snapshot)
    }

    @Test func tonalRGBOnlyUsesTonalRGBBadge() {
        var grade = Grade()
        grade.picture.rgb.midtones.blue = 0.25
        let snapshot = SingleClipNLEAdapter.project(
            SingleClipNLEInput(isVideo: false, grade: grade, sourceDuration: 5.0)
        )
        let colourBadges = snapshot.activeEffectSummary.filter { $0.category == .colour }
        #expect(colourBadges.count == 1)
        #expect(colourBadges[0].label == "Tonal RGB")
        #expect(colourBadges[0].targetPaletteDestination == "tonalRGB")
    }

    // MARK: - Interaction Handler & PaletteDestination Mapping

    @Test func actionHandlerDispatchesEveryAction() {
        let log = OSAllocatedUnfairLock(initialState: [String]())
        let badge = NLEEffectBadge(
            id: "b1",
            category: .style,
            label: "Warm",
            shortCode: "LUT",
            detail: "Warm",
            targetInspectorSection: "styles.layers"
        )
        let handler = NLETimelineActionHandler(
            onSelectItem: { id in log.withLock { $0.append("selectItem:\(id ?? "nil")") } },
            onDeleteItem: { id in log.withLock { $0.append("deleteItem:\(id)") } },
            onSelectTransition: { id in log.withLock { $0.append("selectTransition:\(id ?? "nil")") } },
            onSelectEffectBadge: { itemID, b, bypass in log.withLock { $0.append("badge:\(itemID):\(b.id):\(bypass)") } },
            onScrub: { t, phase in log.withLock { $0.append("scrub:\(Int(t)):\(phase.rawValue)") } },
            onTrimEdge: { id, edge, delta in log.withLock { $0.append("trim:\(id):\(edge.rawValue):\(Int(delta))") } },
            onResizeTransition: { id, dur in log.withLock { $0.append("resize:\(id):\(Int(dur))") } },
            onReorderItem: { from, to in log.withLock { $0.append("reorder:\(from)->\(to)") } },
            onSplitAtPlayhead: { log.withLock { $0.append("splitPlayhead") } },
            onSplitAtTime: { t in log.withLock { $0.append("splitAt:\(Int(t))") } },
            onSelectSuggestedCut: { t in log.withLock { $0.append("cut:\(Int(t))") } }
        )

        handler.dispatch(.selectItem(id: "seg1"))
        handler.dispatch(.deleteItem(id: "seg1"))
        handler.dispatch(.selectTransition(id: "tr1"))
        handler.dispatch(.selectEffectBadge(itemID: "seg1", badge: badge, toggleBypass: true))
        handler.dispatch(.scrub(time: 3, phase: .changed))
        handler.dispatch(.trimEdge(id: "seg1", edge: .trailing, deltaSeconds: 2))
        handler.dispatch(.resizeTransition(id: "tr1", duration: 1))
        handler.dispatch(.reorderItem(fromIndex: 0, toIndex: 2))
        handler.dispatch(.splitAtPlayhead)
        handler.dispatch(.splitAtTime(4))
        handler.dispatch(.selectSuggestedCut(time: 5))

        let recorded = log.withLock { $0 }
        #expect(recorded == [
            "selectItem:seg1",
            "deleteItem:seg1",
            "selectTransition:tr1",
            "badge:seg1:b1:true",
            "scrub:3:changed",
            "trim:seg1:trailing:2",
            "resize:tr1:1",
            "reorder:0->2",
            "splitPlayhead",
            "splitAt:4",
            "cut:5",
        ])
    }

    @Test func paletteDestinationForInspectorSectionMapping() {
        // Explicit badge destination takes precedence over section fallback
        #expect(PaletteDestination.forInspectorSection("styles.controls", badgeDestination: "tonalRGB") == .tonalRGB)
        #expect(PaletteDestination.forInspectorSection("styles.controls", badgeDestination: "shotMatch") == .shotMatch)
        #expect(PaletteDestination.forInspectorSection("styles.controls", badgeDestination: nil) == .exposure)
        #expect(PaletteDestination.forInspectorSection("styles.layers") == .styleLayers)
        #expect(PaletteDestination.forInspectorSection("styles.source") == .sourceAuto)
        #expect(PaletteDestination.forInspectorSection("picture.crop") == .cropPresets)
        #expect(PaletteDestination.forInspectorSection("picture.geometry") == .straighten)
        #expect(PaletteDestination.forInspectorSection("picture.viewer") == .viewerZoom)
        #expect(PaletteDestination.forInspectorSection("picture.stabilisation") == .stabilisation)
        #expect(PaletteDestination.forInspectorSection("audio.equalizer") == .audioEqualizer)
        #expect(PaletteDestination.forInspectorSection("audio.level") == .audioGain)
        #expect(PaletteDestination.forInspectorSection("audio.cleanup") == .voiceIsolation)
        #expect(PaletteDestination.forInspectorSection("audio.match") == .audioMatch)
        #expect(PaletteDestination.forInspectorSection("text.layers") == .textLayers)
        #expect(PaletteDestination.forInspectorSection("text.presets") == .textPresets)
        #expect(PaletteDestination.forInspectorSection("media.moments") == .mediaMoments)
        #expect(PaletteDestination.forInspectorSection("unknown.section") == nil)
    }

    @Test func retouchOperationsEmitActiveOnlyBadges() throws {
        var stillGrade = Grade()
        let activeDodge = try RetouchStroke(
            tool: .dodge,
            points: [RetouchPoint(x: 0.4, y: 0.5)],
            visible: true
        )
        let hiddenBurn = try RetouchStroke(
            tool: .burn,
            points: [RetouchPoint(x: 0.6, y: 0.5)],
            visible: false
        )
        stillGrade.retouchOperations = [.stroke(activeDodge), .stroke(hiddenBurn)]
        let stillSnap = SingleClipNLEAdapter.project(
            SingleClipNLEInput(isVideo: false, grade: stillGrade, sourceDuration: 0)
        )
        let stillRetouch = stillSnap.videoItems[0].effects.filter { $0.category == .retouch }
        #expect(stillRetouch.count == 1)
        #expect(stillRetouch[0].label == "Retouch")

        var hiddenOnly = Grade()
        hiddenOnly.retouchOperations = [.stroke(hiddenBurn)]
        let hiddenSnap = SingleClipNLEAdapter.project(
            SingleClipNLEInput(isVideo: false, grade: hiddenOnly, sourceDuration: 0)
        )
        #expect(hiddenSnap.videoItems[0].effects.isEmpty)

        // Timed operation overlaps only segment 0 (0...2s), not segment 1 (2...4s)
        var videoGrade = Grade()
        let sourceDuration = CMTime(value: 4, timescale: 1)
        _ = videoGrade.splitTimeline(at: CMTime(value: 2, timescale: 1), sourceDuration: sourceDuration)
        videoGrade.retouchOperations = [
            .stroke(
                try RetouchStroke(
                    tool: .heal,
                    points: [RetouchPoint(x: 0.5, y: 0.5)],
                    sourceOffset: CGPoint(x: 0.1, y: 0.0),
                    visible: true,
                    start: 0.5,
                    end: 1.5
                )
            )
        ]
        let videoSnap = SingleClipNLEAdapter.project(
            SingleClipNLEInput(isVideo: true, grade: videoGrade, sourceDuration: 4.0)
        )
        #expect(videoSnap.videoItems.count == 2)
        #expect(videoSnap.videoItems[0].effects.contains { $0.category == .retouch })
        #expect(!videoSnap.videoItems[1].effects.contains { $0.category == .retouch })
    }
}

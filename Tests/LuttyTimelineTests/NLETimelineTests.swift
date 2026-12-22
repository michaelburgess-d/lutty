import CoreGraphics
import CoreMedia
import Foundation
import os
import Testing
@testable import LuttyCore
@testable import LuttyTimeline
@testable import LuttyUnify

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

        // Short duration fits cleanly without capping at legacy 600 pt/s
        let oneSecFit = NLETimelineGeometry.fitPixelsPerSecond(duration: 1.0, viewportWidth: 900.0)
        #expect(abs(oneSecFit - 900.0) < 1e-9)
        let shortFit = NLETimelineGeometry.fitPixelsPerSecond(duration: 0.2, viewportWidth: 800.0)
        #expect(abs(shortFit - 4000.0) < 1e-9)
        // Ultra-short duration caps at absoluteMaxPixelsPerSecond (100_000)
        let ultraShortFit = NLETimelineGeometry.fitPixelsPerSecond(duration: 0.001, viewportWidth: 800.0)
        #expect(ultraShortFit == NLETimelineGeometry.absoluteMaxPixelsPerSecond)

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

    @Test func rulerLabelsWriteTimesAsTheTransportDoes() {
        func label(_ time: Double, step: Double) -> String {
            NLETimelineGeometry.formatRulerLabel(time: time, step: step, frameRate: 30, isFrameStep: false)
        }
        #expect(label(65, step: 5) == "1:05")
        #expect(label(3.5, step: 0.5) == "0:03.5")
        #expect(label(3.25, step: 0.25) == "0:03.25")
        #expect(NLETimelineGeometry.formatRulerLabel(time: 61.5, step: 1 / 30.0, frameRate: 30) == "1:01:15")
    }

    @Test func adaptiveRulerTicksAcrossFrameRatesAndZooms() {
        for fps in [24.0, 30.0, 60.0] {
            // Frame-level zoom -> M:SS:FF labels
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

            // Sub-second zoom -> M:SS.t labels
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

            // Multi-second zoom -> M:SS labels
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

        // 2. Bottom effect badge strip beats trim handles when point.y is in bottom strip
        #expect(
            NLETimelineGeometry.hitTest(point: CGPoint(x: 4, y: 150), in: snapshot, videoLaneRect: laneRect, pixelsPerSecond: pps)
                == .effectBadge(itemID: "segA", badgeID: "style.look")
        )

        // 3. Leading trim handle on segA (x=4, y=120 above bottom strip) when canTrim == true
        #expect(
            NLETimelineGeometry.hitTest(point: CGPoint(x: 4, y: 120), in: snapshot, videoLaneRect: laneRect, pixelsPerSecond: pps)
                == .trimHandle(itemID: "segA", edge: .leading)
        )

        // Trailing trim handle on segB (x=396)
        #expect(
            NLETimelineGeometry.hitTest(point: CGPoint(x: 396, y: 120), in: snapshot, videoLaneRect: laneRect, pixelsPerSecond: pps)
                == .trimHandle(itemID: "segB", edge: .trailing)
        )

        // Inside the bottom badge strip, effect badges win over trim handles even when canTrim == true
        #expect(NLETimelineCapabilities.singleClipVideo.canTrim == true)
        #expect(
            NLETimelineGeometry.hitTest(
                point: CGPoint(x: 4, y: 150),
                in: snapshot,
                videoLaneRect: laneRect,
                pixelsPerSecond: pps,
                capabilities: .singleClipVideo
            ) == .effectBadge(itemID: "segA", badgeID: "style.look")
        )
        // When canTrim == false (e.g. still), x=4 in upper body hits videoItem instead of trim handle
        #expect(
            NLETimelineGeometry.hitTest(
                point: CGPoint(x: 4, y: 120),
                in: snapshot,
                videoLaneRect: laneRect,
                pixelsPerSecond: pps,
                capabilities: .singleClipStill
            ) == .videoItem(id: "segA")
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
        #expect(snapshot.transitions.allSatisfy { $0.kind == .cut && $0.isEditable })

        // Verify expected categories across activeEffectSummary (masks fold into their owning style layer badge)
        let categories = Set(snapshot.activeEffectSummary.map(\.category))
        #expect(categories.contains(.style))
        #expect(categories.contains(.colour))
        #expect(!categories.contains(.mask))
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

    // MARK: - Adversarial Geometry, Model Sanitization & Hit-Testing Coverage

    @Test func geometryAndModelsSanitizeZeroNegativeNonFiniteAndHugeValues() throws {
        // Negative start clamps to >= 0
        let negativeRange = NLETimeRange(start: -5.0, end: 2.0)
        #expect(negativeRange.start == 0)
        #expect(negativeRange.end == 2.0)
        let bothNegative = NLETimeRange(start: -5.0, end: -2.0)
        #expect(bothNegative == .zero)
        let hugeRange = NLETimeRange(start: 1e12, end: .greatestFiniteMagnitude)
        #expect(hugeRange.start.isFinite && hugeRange.end.isFinite)

        // Geometry edge inputs never return NaN/Inf or overflow Double -> Int
        let extremeValues: [Double] = [0, -1, -1e12, .nan, .infinity, -.infinity, 1e12, .greatestFiniteMagnitude]
        for v in extremeValues {
            #expect(NLETimelineGeometry.fitPixelsPerSecond(duration: v, viewportWidth: 800).isFinite)
            #expect(NLETimelineGeometry.fitPixelsPerSecond(duration: 10, viewportWidth: v).isFinite)
            #expect(NLETimelineGeometry.maxPixelsPerSecond(duration: v, viewportWidth: 800, frameRate: v).isFinite)
            #expect(NLETimelineGeometry.clampPixelsPerSecond(v, duration: 10, viewportWidth: 800, frameRate: v).isFinite)
            #expect(NLETimelineGeometry.zoomIn(v, duration: 10, viewportWidth: 800, factor: v, frameRate: v).isFinite)
            #expect(NLETimelineGeometry.zoomOut(v, duration: 10, viewportWidth: 800, factor: v, frameRate: v).isFinite)
            #expect(NLETimelineGeometry.contentWidth(duration: v, pixelsPerSecond: v, viewportWidth: v).isFinite)
            #expect(NLETimelineGeometry.snapToPixel(v, displayScale: v).isFinite)
            #expect(NLETimelineGeometry.x(forTime: v, pixelsPerSecond: v, displayScale: v).isFinite)
            #expect(NLETimelineGeometry.time(forX: v, pixelsPerSecond: v, duration: v).isFinite)
            let r = NLETimelineGeometry.rect(for: NLETimeRange(start: 0, end: v), pixelsPerSecond: v, height: v, y: v)
            #expect(r.origin.x.isFinite && r.origin.y.isFinite && r.width.isFinite && r.height.isFinite)
            #expect(NLETimelineGeometry.scrollOffsetPreservingAnchor(
                anchorTime: v, viewportAnchorX: v, newPixelsPerSecond: v, contentWidth: v, viewportWidth: v
            ).isFinite)
            #expect(NLETimelineGeometry.scrollOffsetToKeepPlayheadVisible(
                playheadTime: v, currentScrollOffset: v, pixelsPerSecond: v, contentWidth: v, viewportWidth: v, margin: v
            ).isFinite)
            let label = NLETimelineGeometry.formatRulerLabel(time: v, step: 0.03, frameRate: v)
            #expect(!label.isEmpty)
            let subSecLabel = NLETimelineGeometry.formatRulerLabel(time: v, step: 0.5, frameRate: 30, isFrameStep: false)
            #expect(!subSecLabel.isEmpty)
            let secLabel = NLETimelineGeometry.formatRulerLabel(time: v, step: 5.0, frameRate: 30, isFrameStep: false)
            #expect(!secLabel.isEmpty)
            let ticks = NLETimelineGeometry.rulerTicks(duration: v, frameRate: v, pixelsPerSecond: 100)
            #expect(ticks.allSatisfy { $0.time.isFinite && $0.time >= 0 })
        }

        // Custom init(from:) sanitization for non-conforming / out-of-range decoded values
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(
            positiveInfinity: "Inf", negativeInfinity: "-Inf", nan: "NaN"
        )

        let badTick = try decoder.decode(NLERulerTick.self, from: Data(#"{"time":"NaN","isMajor":true,"label":"00:00"}"#.utf8))
        #expect(badTick.time == 0)
        let negTick = try decoder.decode(NLERulerTick.self, from: Data(#"{"time":-4.0,"isMajor":false}"#.utf8))
        #expect(negTick.time == 0)

        let badRamp = try decoder.decode(NLESpeedRampSample.self, from: Data(#"{"sourceFraction":"Inf","rate":"NaN"}"#.utf8))
        #expect(badRamp.sourceFraction == 0 && badRamp.rate == 1)

        let badOverlay = try decoder.decode(
            NLEOverlayItem.self,
            from: Data(#"{"id":"o1","title":"T","timeRange":{"start":-2,"end":3},"anchorTime":"NaN","category":"moment"}"#.utf8)
        )
        #expect(badOverlay.timeRange == NLETimeRange(start: 0, end: 3))
        #expect(badOverlay.anchorTime == nil)

        let badSnap = try decoder.decode(
            NLETimelineSnapshot.self,
            from: Data(#"{"totalDuration":"NaN","playheadTime":"Inf","frameRate":-5,"beatGrid":[1.0,"NaN"],"suggestedCutTimes":["Inf",2.0]}"#.utf8)
        )
        #expect(badSnap.totalDuration == 0)
        #expect(badSnap.playheadTime == 0)
        #expect(badSnap.frameRate == 30)
        #expect(badSnap.beatGrid == [1.0])
        #expect(badSnap.suggestedCutTimes == [2.0])
    }

    @Test func dynamicMaxZoomFrameTicksLowFPSSortingAndLongZoomVisibleRange() {
        // 1-frame ruler ticks reachable under clamped maxPixelsPerSecond at 24/29.97/30/60 fps
        for fps in [24.0, 29.97, 30.0, 60.0] {
            let maxPPS = NLETimelineGeometry.maxPixelsPerSecond(duration: 60.0, viewportWidth: 800.0, frameRate: fps)
            let clamped = NLETimelineGeometry.clampPixelsPerSecond(1_000_000.0, duration: 60.0, viewportWidth: 800.0, frameRate: fps)
            #expect(clamped == maxPPS)
            let frameTicks = NLETimelineGeometry.rulerTicks(
                duration: 60.0,
                frameRate: fps,
                pixelsPerSecond: clamped,
                visibleRange: NLETimeRange(start: 10.0, end: 10.5)
            )
            let majors = frameTicks.filter(\.isMajor)
            #expect(!majors.isEmpty)
            #expect(majors.allSatisfy { ($0.label ?? "").split(separator: ":").count == 3 })
        }

        // < 10 fps candidate sorting: 1/fps (0.25s at 4 fps, 0.5s at 2 fps) sorts above 0.1s
        for lowFPS in [2.0, 4.0, 5.0] {
            let ticks = NLETimelineGeometry.rulerTicks(
                duration: 20.0,
                frameRate: lowFPS,
                pixelsPerSecond: 1000.0,
                visibleRange: NLETimeRange(start: 0.0, end: 2.0)
            )
            #expect(!ticks.isEmpty)
            for idx in 1..<ticks.count {
                #expect(ticks[idx].time >= ticks[idx - 1].time)
            }
            // At 1000 pt/s, 0.1s gives 100 pt spacing (within 70-140 pt), so 0.1s sub-second ticks should be selected
            let majors = ticks.filter(\.isMajor)
            #expect(majors.count >= 15)
        }

        // > 300 s zoomed visibleRange ticks never vanish past 200 s
        let lateTicks = NLETimelineGeometry.rulerTicks(
            duration: 600.0,
            frameRate: 30.0,
            pixelsPerSecond: 600.0,
            visibleRange: NLETimeRange(start: 350.0, end: 355.0)
        )
        #expect(!lateTicks.isEmpty)
        #expect(lateTicks.contains { $0.isMajor && $0.time >= 350.0 && $0.time <= 355.0 })
    }

    @Test func audioWaveformSanitizationAndHitTestGapAndBadgePrecedence() throws {
        // Non-finite & out-of-range waveform samples sanitize to 0...1
        let item = NLEAudioItem(
            id: "a1",
            title: "Clip Audio",
            timeRange: NLETimeRange(start: 0, end: 4),
            waveformSamples: [.nan, .infinity, -.infinity, -0.4, 0.5, 2.2],
            secondaryWaveformSamples: [.nan, 1.8, -1.0, 0.25],
            channelCount: 2,
            isLeftMuted: true,
            isRightMuted: false
        )
        #expect(item.waveformSamples == [0, 0, 0, 0, 0.5, 1.0])
        #expect(item.secondaryWaveformSamples == [0, 1.0, 0, 0.25])
        #expect(item.isLeftMuted)
        #expect(!item.isRightMuted)

        // Codable round-trip & backward compatibility without isLeftMuted/isRightMuted keys
        let roundTripped = try JSONDecoder().decode(NLEAudioItem.self, from: try JSONEncoder().encode(item))
        #expect(roundTripped == item)

        let legacyJSON = Data(#"{"id":"legacy","title":"Audio","timeRange":{"start":0,"end":2},"waveformSamples":[-0.5,0.4,3.0],"secondaryWaveformSamples":[],"channelCount":1,"gainEnvelope":[],"fadeIn":-1,"fadeOut":-2,"ducked":false,"isMuted":false,"isRemoved":false,"effects":[]}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(NLEAudioItem.self, from: legacyJSON)
        #expect(decodedLegacy.waveformSamples == [0, 0.4, 1.0])
        #expect(decodedLegacy.fadeIn == 0 && decodedLegacy.fadeOut == 0)
        #expect(!decodedLegacy.isLeftMuted && !decodedLegacy.isRightMuted)

        // .gap exclusion in hitTest + bottom badge strip beats trim handles
        let badge = NLEEffectBadge(
            id: "style.look",
            category: .style,
            label: "Warm",
            shortCode: "LUT",
            detail: "Warm",
            targetInspectorSection: "styles.layers"
        )
        let gapItem = NLEVideoItem(
            id: "gap1",
            title: "Gap",
            timeRange: NLETimeRange(start: 0, end: 2),
            sourceTimeRange: .zero,
            kind: .gap
        )
        let clipItem = NLEVideoItem(
            id: "clip1",
            title: "Clip",
            timeRange: NLETimeRange(start: 2, end: 4),
            sourceTimeRange: NLETimeRange(start: 2, end: 4),
            kind: .clip,
            effects: [badge]
        )
        let snapshot = NLETimelineSnapshot(
            totalDuration: 4.0,
            lanes: [NLELane(id: "video", kind: .video, title: "Video", items: [.video(gapItem), .video(clipItem)])],
            capabilities: .unifyReel
        )
        let laneRect = CGRect(x: 0, y: 100, width: 400, height: 60)

        // Gap leading/trailing edges never return .trimHandle
        #expect(
            NLETimelineGeometry.hitTest(point: CGPoint(x: 3, y: 120), in: snapshot, videoLaneRect: laneRect, pixelsPerSecond: 100)
                == .videoItem(id: "gap1")
        )
        #expect(
            NLETimelineGeometry.hitTest(point: CGPoint(x: 197, y: 120), in: snapshot, videoLaneRect: laneRect, pixelsPerSecond: 100)
                == .videoItem(id: "gap1")
        )
        // Clip leading edge in bottom badge strip returns .effectBadge; above strip returns .trimHandle
        #expect(
            NLETimelineGeometry.hitTest(point: CGPoint(x: 204, y: 150), in: snapshot, videoLaneRect: laneRect, pixelsPerSecond: 100)
                == .effectBadge(itemID: "clip1", badgeID: "style.look")
        )
        #expect(
            NLETimelineGeometry.hitTest(point: CGPoint(x: 204, y: 120), in: snapshot, videoLaneRect: laneRect, pixelsPerSecond: 100)
                == .trimHandle(itemID: "clip1", edge: .leading)
        )
    }

    @Test func adapterStyleMasksShotMatchGeometryCropAndBypassInvariant() throws {
        // 1. technicalLook, natural/zero-strength look, zero-strength & empty adjustment layer, masks
        var grade = Grade()
        grade.technicalLook = Cube(stock: .warm)
        grade.look = Cube(stock: .natural)
        grade.strength = 0.9

        let zeroCreative = StyleLayerDecision(name: "Zero", styleKey: "warm", strength: 0.0, enabled: true, mask: .smart)
        let emptyAdj = StyleLayerDecision(name: "Empty Adj", styleKey: nil, strength: 1.0, enabled: true, mask: .whole, adjustments: PictureAdjustments())
        var effectiveAdjPic = PictureAdjustments()
        effectiveAdjPic.exposure = 0.4
        let validAdj = StyleLayerDecision(
            name: "Brighten",
            styleKey: nil,
            strength: 1.0,
            enabled: true,
            mask: .brush,
            strokes: [StyleBrushStroke(points: [StyleMaskPoint(x: 0.5, y: 0.5)], radius: 0.1)],
            adjustments: effectiveAdjPic
        )
        let emptyBrushLayer = StyleLayerDecision(
            name: "No Strokes",
            styleKey: "cool",
            strength: 0.8,
            enabled: true,
            mask: .brush,
            strokes: []
        )
        let noContentSmartMask = StyleLayerDecision(
            name: "Empty Smart",
            styleKey: nil,
            strength: 1.0,
            enabled: true,
            mask: .smart,
            smartMask: SmartMaskConfig(kind: .subject)
        )
        let bypassedWithMask = StyleLayerDecision(
            name: "Bypassed Masked",
            styleKey: "warm",
            strength: 0.6,
            enabled: false,
            mask: .smart,
            smartMask: SmartMaskConfig(kind: .subject)
        )
        grade.styleLayers = [zeroCreative, emptyAdj, validAdj, emptyBrushLayer, noContentSmartMask, bypassedWithMask]
        grade.crop = .original
        grade.cropRectangle = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)

        let snap = SingleClipNLEAdapter.project(
            SingleClipNLEInput(isVideo: false, grade: grade, sourceDuration: 5.0)
        )
        let badges = snap.videoItems[0].effects
        #expect(badges.contains { $0.id == "style.technical" && $0.shortCode == "IN" })
        #expect(!badges.contains { $0.id == "style.look" }) // .natural look omitted
        #expect(!badges.contains { $0.sourceEntityID == zeroCreative.id }) // strength == 0 omitted for both style & mask
        #expect(!badges.contains { $0.sourceEntityID == emptyAdj.id }) // empty adjustment layer omitted
        #expect(badges.contains { $0.id == "style.layer.\(validAdj.id.uuidString)" && $0.shortCode == "ADJ" && $0.detail.contains("Brush") })
        #expect(!badges.contains { $0.id == "mask.\(validAdj.id.uuidString)" }) // mask state folded into style badge
        #expect(badges.contains { $0.id == "style.layer.\(emptyBrushLayer.id.uuidString)" && !$0.isActive })
        #expect(!badges.contains { $0.id == "mask.\(emptyBrushLayer.id.uuidString)" })
        #expect(!badges.contains { $0.sourceEntityID == noContentSmartMask.id }) // !hasActiveContent smart mask omitted
        #expect(badges.contains { $0.id == "style.layer.\(bypassedWithMask.id.uuidString)" && $0.isBypassed && $0.canToggleBypass && $0.detail.contains("Subject") })
        #expect(!badges.contains { $0.id == "mask.\(bypassedWithMask.id.uuidString)" })
        #expect(badges.contains { $0.id == "framing.crop" && $0.label == "Crop" })

        // Zero-strength non-natural look is also omitted
        var zeroLookGrade = Grade()
        zeroLookGrade.look = Cube(stock: .warm)
        zeroLookGrade.strength = 0
        let zeroLookSnap = SingleClipNLEAdapter.project(SingleClipNLEInput(isVideo: false, grade: zeroLookGrade, sourceDuration: 5))
        #expect(zeroLookSnap.activeEffectSummary.isEmpty)

        // Geometry destination variants: straighten, perspective, lensCorrection
        var perspGrade = Grade()
        perspGrade.geometry.vertical = 0.2
        let perspSnap = SingleClipNLEAdapter.project(SingleClipNLEInput(isVideo: false, grade: perspGrade, sourceDuration: 5))
        #expect(perspSnap.activeEffectSummary.first { $0.id == "framing.geometry" }?.targetPaletteDestination == "perspective")

        var lensGrade = Grade()
        lensGrade.geometry.removeVignetting = true
        let lensSnap = SingleClipNLEAdapter.project(SingleClipNLEInput(isVideo: false, grade: lensGrade, sourceDuration: 5))
        #expect(lensSnap.activeEffectSummary.first { $0.id == "framing.geometry" }?.targetPaletteDestination == "lensCorrection")

        // Per-shot ShotMatch active and bypassed
        var shotMatchGrade = Grade()
        let dur = CMTime(value: 4, timescale: 1)
        let splitSec2 = shotMatchGrade.splitTimeline(at: CMTime(value: 2, timescale: 1), sourceDuration: dur)
        let sec2 = try #require(splitSec2)
        let segs = shotMatchGrade.timeline.segments(sourceDuration: dur)
        let sec1 = segs[0].sectionID
        shotMatchGrade.shotGrades.setShotMatch(
            ShotMatchLayer(
                reference: ShotMatchReference(sourceSummary: "ShotA"),
                parameters: ShotMatchParameters(exposureEV: 0.5),
                options: ShotMatchOptions(enabled: true)
            ),
            for: sec1
        )
        shotMatchGrade.shotGrades.setShotMatch(
            ShotMatchLayer(
                reference: ShotMatchReference(sourceSummary: "ShotB"),
                parameters: ShotMatchParameters(exposureEV: 0.4),
                options: ShotMatchOptions(enabled: false)
            ),
            for: sec2
        )
        let smSnap = SingleClipNLEAdapter.project(SingleClipNLEInput(isVideo: true, grade: shotMatchGrade, sourceDuration: 4.0))
        let sm1 = try #require(smSnap.videoItems[0].effects.first { $0.id == "style.shotMatch.\(sec1.uuidString)" })
        #expect(sm1.isActive && !sm1.isBypassed && sm1.canToggleBypass)
        let sm2 = try #require(smSnap.videoItems[1].effects.first { $0.id == "style.shotMatch.\(sec2.uuidString)" })
        #expect(!sm2.isActive && sm2.isBypassed && sm2.canToggleBypass)

        // Exhaustive canToggleBypass safety invariant across all generated badges
        let allowedBypassPrefixes = ["style.layer.", "style.shotMatch"]
        let allowedBypassIDs: Set<String> = [
            "style.shotMatch", "stabilise.clip",
            "audio.removed", "audio.muted", "audio.leftMuted", "audio.rightMuted", "audio.loudness",
        ]
        for badge in snap.activeEffectSummary + smSnap.activeEffectSummary {
            if badge.category == .mask {
                #expect(!badge.canToggleBypass)
            }
            if badge.canToggleBypass {
                let valid = allowedBypassIDs.contains(badge.id) || allowedBypassPrefixes.contains { badge.id.hasPrefix($0) }
                #expect(valid, "Unexpected bypassable badge ID: \(badge.id)")
            }
        }
    }

    @Test func adapterSpeedRampConformFreezeShotNumberingAudioMutesGapsRetouchAndMoments() throws {
        // 1. Speed ramp + 1:1 conform + freeze-split shot numbering + gap/mute audio envelope
        var rampGrade = Grade()
        let sourceDur = CMTime(value: 6, timescale: 1)
        let segsInit = rampGrade.timeline.segments(sourceDuration: sourceDur)
        let rampApplied = rampGrade.timeline.setSpeedRamp(segmentID: segsInit[0].id, ramp: .easeIn(), audioMode: .mute, sourceDuration: sourceDur)
        #expect(rampApplied)
        let rampSnap = SingleClipNLEAdapter.project(SingleClipNLEInput(isVideo: true, grade: rampGrade, sourceDuration: 6.0))
        let rampSummary = try #require(rampSnap.videoItems[0].speedSummary)
        #expect(rampSummary.kind == .ramp)
        #expect(!rampSummary.rampPoints.isEmpty)
        #expect(rampSnap.videoItems[0].effects.contains { $0.shortCode == "RMP" })
        if case .audio(let audioItem) = rampSnap.lane(for: .audio)?.items.first {
            // segment.audioMode == .mute drops gainEnvelope to 0.0
            #expect(audioItem.gainEnvelope.allSatisfy { abs($0.gainLinear) < 1e-6 })
        } else {
            Issue.record("Expected audio item")
        }

        // 1:1 High-FPS conform
        var conformGrade = Grade()
        let conformed = conformGrade.timeline.conform(sourceFPS: 60.0, to: FrameRate(numerator: 30, denominator: 1), sourceDuration: sourceDur)
        #expect(conformed)
        let conformSnap = SingleClipNLEAdapter.project(SingleClipNLEInput(isVideo: true, grade: conformGrade, sourceDuration: 6.0, frameRate: 30.0))
        let conformSummary = try #require(conformSnap.videoItems[0].speedSummary)
        #expect(conformSummary.kind == .conformed && conformSummary.isConformed)
        #expect(conformSnap.videoItems[0].effects.contains { $0.shortCode == "CNF" })

        // Freeze-split shot numbering keeps identical Shot N on both sides sharing a sectionID,
        // while a freeze inserted mid-clip introduces a new sectionID (Shot 2).
        var freezeGrade = Grade()
        let freezeID = freezeGrade.insertTimelineFreezeFrame(at: CMTime(value: 2, timescale: 1), duration: CMTime(value: 1, timescale: 1), sourceDuration: sourceDur)
        #expect(freezeID != nil)
        let freezeSnap = SingleClipNLEAdapter.project(
            SingleClipNLEInput(isVideo: true, grade: freezeGrade, sourceDuration: 6.0, showShotIndices: true)
        )
        #expect(freezeSnap.videoItems.count == 3)
        #expect(freezeSnap.videoItems[0].kind == .clip && freezeSnap.videoItems[0].shotIndex == 1 && freezeSnap.videoItems[0].title == "Shot 1")
        #expect(freezeSnap.videoItems[1].kind == .freeze && freezeSnap.videoItems[1].shotIndex == nil)
        #expect(freezeSnap.videoItems[2].kind == .clip && freezeSnap.videoItems[2].shotIndex == 2 && freezeSnap.videoItems[2].title == "Shot 2")

        let sharedSection = UUID()
        let splitSameShotSegments: [TimelineSegment] = [
            TimelineSegment(
                id: UUID(),
                sectionID: sharedSection,
                kind: .clip,
                startTime: CMTime(value: 0, timescale: 1),
                endTime: CMTime(value: 2, timescale: 1),
                sourceStartTime: CMTime(value: 0, timescale: 1),
                sourceEndTime: CMTime(value: 2, timescale: 1)
            ),
            TimelineSegment(
                id: UUID(),
                sectionID: sharedSection,
                kind: .freeze,
                startTime: CMTime(value: 2, timescale: 1),
                endTime: CMTime(value: 3, timescale: 1),
                sourceStartTime: CMTime(value: 2, timescale: 1),
                sourceEndTime: CMTime(value: 2, timescale: 1)
            ),
            TimelineSegment(
                id: UUID(),
                sectionID: sharedSection,
                kind: .clip,
                startTime: CMTime(value: 3, timescale: 1),
                endTime: CMTime(value: 6, timescale: 1),
                sourceStartTime: CMTime(value: 2, timescale: 1),
                sourceEndTime: CMTime(value: 5, timescale: 1)
            ),
        ]
        let sharedShotSnap = SingleClipNLEAdapter.project(
            SingleClipNLEInput(isVideo: true, grade: Grade(), sourceDuration: 5.0, segments: splitSameShotSegments, showShotIndices: true)
        )
        #expect(sharedShotSnap.videoItems[0].shotIndex == 1 && sharedShotSnap.videoItems[0].title == "Shot 1")
        #expect(sharedShotSnap.videoItems[1].kind == .freeze && sharedShotSnap.videoItems[1].shotIndex == nil)
        #expect(sharedShotSnap.videoItems[2].shotIndex == 1 && sharedShotSnap.videoItems[2].title == "Shot 1")

        // .gap segment drops audio envelope to 0.0
        var gapGrade = Grade()
        _ = gapGrade.splitTimeline(at: CMTime(value: 2, timescale: 1), sourceDuration: sourceDur)
        let gapSegs = gapGrade.timeline.segments(sourceDuration: sourceDur)
        gapGrade.timeline.rippleDelete = false
        let gapDeleted = gapGrade.timeline.delete(segmentID: gapSegs[0].id, sourceDuration: 6.0)
        #expect(gapDeleted)
        let gapSnap = SingleClipNLEAdapter.project(SingleClipNLEInput(isVideo: true, grade: gapGrade, sourceDuration: 6.0))
        #expect(gapSnap.videoItems[0].kind == .gap)
        if case .audio(let gapAudio) = gapSnap.lane(for: .audio)?.items.first {
            #expect(gapAudio.gainEnvelope.contains { $0.time < 2.0 && abs($0.gainLinear) < 1e-6 })
            #expect(gapAudio.gainEnvelope.contains { $0.time >= 2.0 && abs($0.gainLinear - 1.0) < 1e-6 })
        } else {
            Issue.record("Expected audio item")
        }

        // 2. audio.removed suppresses all other audio badges; per-channel L/R mute emits L-M / R-M / MUT
        var removedAudioGrade = Grade()
        removedAudioGrade.audio.removed = true
        removedAudioGrade.audio.muted = true
        removedAudioGrade.audio.leftMuted = true
        removedAudioGrade.audio.voiceMode = .isolate
        removedAudioGrade.audio.noiseReduction = 0.5
        removedAudioGrade.audio.normalizeLoudness = true
        removedAudioGrade.audio.gainDB = 4.0
        removedAudioGrade.audio.highPassHz = 80
        let removedSnap = SingleClipNLEAdapter.project(SingleClipNLEInput(isVideo: true, grade: removedAudioGrade, sourceDuration: 4.0))
        if case .audio(let remAudio) = removedSnap.lane(for: .audio)?.items.first {
            #expect(remAudio.effects.map(\.id) == ["audio.removed"])
        }

        var leftMuteGrade = Grade()
        leftMuteGrade.audio.leftMuted = true
        let leftSnap = SingleClipNLEAdapter.project(SingleClipNLEInput(isVideo: true, grade: leftMuteGrade, sourceDuration: 4.0))
        if case .audio(let leftAudio) = leftSnap.lane(for: .audio)?.items.first {
            #expect(leftAudio.isLeftMuted && !leftAudio.isRightMuted && !leftAudio.isMuted)
            #expect(leftAudio.effects.map(\.id) == ["audio.leftMuted"])
            #expect(leftAudio.effects.first?.shortCode == "L-M")
            #expect(leftAudio.effects.first?.canToggleBypass == true)
        }

        var rightMuteGrade = Grade()
        rightMuteGrade.audio.rightMuted = true
        let rightSnap = SingleClipNLEAdapter.project(SingleClipNLEInput(isVideo: true, grade: rightMuteGrade, sourceDuration: 4.0))
        if case .audio(let rightAudio) = rightSnap.lane(for: .audio)?.items.first {
            #expect(!rightAudio.isLeftMuted && rightAudio.isRightMuted && !rightAudio.isMuted)
            #expect(rightAudio.effects.map(\.id) == ["audio.rightMuted"])
            #expect(rightAudio.effects.first?.shortCode == "R-M")
        }

        var bothChMuteGrade = Grade()
        bothChMuteGrade.audio.leftMuted = true
        bothChMuteGrade.audio.rightMuted = true
        let bothSnap = SingleClipNLEAdapter.project(SingleClipNLEInput(isVideo: true, grade: bothChMuteGrade, sourceDuration: 4.0))
        if case .audio(let bothAudio) = bothSnap.lane(for: .audio)?.items.first {
            #expect(bothAudio.isMuted && bothAudio.isLeftMuted && bothAudio.isRightMuted)
            #expect(bothAudio.effects.map(\.id) == ["audio.muted"])
        }

        // 3. RetouchOperation (.patch, .spot, opacity==0, boundary-touching, inverted/empty ranges, still timed)
        var retouchVideoGrade = Grade()
        _ = retouchVideoGrade.splitTimeline(at: CMTime(value: 2, timescale: 1), sourceDuration: CMTime(value: 4, timescale: 1))
        let validPatch = try RetouchPatch(
            contour: [CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.4, y: 0.2), CGPoint(x: 0.3, y: 0.4)],
            sourceOffset: CGPoint(x: 0.1, y: 0.0),
            opacity: 0.8,
            visible: true,
            start: 0.5,
            end: 1.5
        )
        let zeroOpacitySpot = try RetouchSpot(
            center: CGPoint(x: 0.5, y: 0.5),
            radius: 0.05,
            opacity: 0.0,
            sourceOffset: CGPoint(x: 0.1, y: 0.0)
        )
        let boundaryTouchingStroke = try RetouchStroke(
            tool: .dodge,
            points: [RetouchPoint(x: 0.5, y: 0.5)],
            opacity: 1.0,
            visible: true,
            start: 0.0,
            end: 2.0
        )
        var emptyRangeStroke = try RetouchStroke(
            tool: .dodge,
            points: [RetouchPoint(x: 0.5, y: 0.5)],
            opacity: 1.0,
            visible: true,
            start: 2.5,
            end: 3.0
        )
        emptyRangeStroke.end = 2.5
        var invertedRangeStroke = try RetouchStroke(
            tool: .dodge,
            points: [RetouchPoint(x: 0.5, y: 0.5)],
            opacity: 1.0,
            visible: true,
            start: 2.5,
            end: 3.5
        )
        invertedRangeStroke.start = 3.5
        invertedRangeStroke.end = 2.5
        retouchVideoGrade.retouchOperations = [
            .patch(validPatch),
            .spot(zeroOpacitySpot),
            .stroke(boundaryTouchingStroke),
            .stroke(emptyRangeStroke),
            .stroke(invertedRangeStroke),
        ]
        let retouchVideoSnap = SingleClipNLEAdapter.project(
            SingleClipNLEInput(isVideo: true, grade: retouchVideoGrade, sourceDuration: 4.0)
        )
        // Segment 0 (0...2): validPatch + boundaryTouchingStroke => Retouch 2 (zeroOpacitySpot excluded)
        #expect(retouchVideoSnap.videoItems[0].effects.first { $0.category == .retouch }?.label == "Retouch 2")
        // Segment 1 (2...4): boundaryTouchingStroke ends at 2.0 (excluded), empty & inverted excluded => no retouch badge!
        #expect(!retouchVideoSnap.videoItems[1].effects.contains { $0.category == .retouch })

        // Still with timed operation excludes it, while untimed .spot emits badge
        var retouchStillGrade = Grade()
        let activeSpotOp = try RetouchSpot(center: CGPoint(x: 0.5, y: 0.5), radius: 0.05, sourceOffset: CGPoint(x: 0.1, y: 0))
        retouchStillGrade.retouchOperations = [.patch(validPatch), .spot(activeSpotOp)]
        let retouchStillSnap = SingleClipNLEAdapter.project(
            SingleClipNLEInput(isVideo: false, grade: retouchStillGrade, sourceDuration: 0)
        )
        #expect(retouchStillSnap.videoItems[0].effects.first { $0.category == .retouch }?.label == "Retouch")

        // 4. Moments isClipped parity: intact, one-sided trimmed, split, and cut-point
        var momentGrade = Grade()
        let mDur = CMTime(value: 10, timescale: 1)
        _ = momentGrade.splitTimeline(at: CMTime(value: 3, timescale: 1), sourceDuration: mDur)
        _ = momentGrade.splitTimeline(at: CMTime(value: 5, timescale: 1), sourceDuration: mDur)
        let mSegs = momentGrade.timeline.segments(sourceDuration: mDur)
        // Delete middle [3...5] so source [0...3] and [5...10] remain
        let mDeleted = momentGrade.timeline.delete(segmentID: mSegs[1].id, sourceDuration: 10.0)
        #expect(mDeleted)

        let intactMoment = try Moment(
            sourceTime: CMTime(value: 1, timescale: 1),
            sourceStart: CMTime(value: 0, timescale: 1),
            sourceEnd: CMTime(value: 2, timescale: 1),
            origin: .user,
            score: 1.0,
            reasons: [.manual],
            state: .kept,
            label: "Intact"
        )
        let oneSidedTrimmed = try Moment(
            sourceTime: CMTime(value: 2, timescale: 1),
            sourceStart: CMTime(value: 1, timescale: 1),
            sourceEnd: CMTime(value: 4, timescale: 1), // right side 3...4 cut away!
            origin: .user,
            score: 1.0,
            reasons: [.manual],
            state: .kept,
            label: "Trimmed"
        )
        let splitMoment = try Moment(
            sourceTime: CMTime(value: 2, timescale: 1),
            sourceStart: CMTime(value: 1, timescale: 1),
            sourceEnd: CMTime(value: 7, timescale: 1), // split across deleted 3...5
            origin: .user,
            score: 1.0,
            reasons: [.manual],
            state: .kept,
            label: "Split"
        )
        let pointCutMoment = try Moment(
            sourceTime: CMTime(value: 4, timescale: 1), // anchor point in deleted 3...5
            sourceStart: CMTime(value: 2, timescale: 1),
            sourceEnd: CMTime(value: 6, timescale: 1),
            origin: .user,
            score: 1.0,
            reasons: [.manual],
            state: .kept,
            label: "PointCut"
        )

        let mSnap = SingleClipNLEAdapter.project(
            SingleClipNLEInput(
                isVideo: true,
                grade: momentGrade,
                sourceDuration: 10.0,
                moments: [intactMoment, oneSidedTrimmed, splitMoment, pointCutMoment]
            )
        )
        let mLane = try #require(mSnap.lane(for: .moments))
        let projectedMoments: [String: NLEOverlayItem] = Dictionary(uniqueKeysWithValues: mLane.items.compactMap { item in
            guard case .overlay(let ov) = item else { return nil }
            return (ov.title, ov)
        })
        #expect(projectedMoments["Intact"]?.isClipped == false)
        #expect(projectedMoments["Trimmed"]?.isClipped == true)
        #expect(projectedMoments["Split"]?.isClipped == true)
        #expect(projectedMoments["PointCut"]?.isClipped == true)
    }

    // MARK: - Plan 62 UX Overhaul (UX-080, UX-083, UX-084, UX-087, UX-091, UX-283)

    @Test func singleClipShotNamingNumbersShotsUniquelyAcrossFreezes() throws {
        var grade = Grade()
        let source = CMTime(value: 12, timescale: 1)
        let s1 = grade.splitTimeline(at: CMTime(value: 3, timescale: 1), sourceDuration: source)
        let s2 = grade.splitTimeline(at: CMTime(value: 6, timescale: 1), sourceDuration: source)
        let s3 = grade.splitTimeline(at: CMTime(value: 9, timescale: 1), sourceDuration: source)
        #expect(s1 != nil && s2 != nil && s3 != nil)
        let freezeID = grade.insertTimelineFreezeFrame(
            at: CMTime(value: 9, timescale: 1),
            duration: CMTime(value: 2, timescale: 1),
            sourceDuration: source
        )
        #expect(freezeID != nil)

        let segments = grade.timeline.segments(sourceDuration: source)
        let titles = segments.map { SingleClipShotNaming.shotTitle(for: $0, in: segments) }
        #expect(titles == ["Shot 1", "Shot 2", "Shot 3", "Freeze · 2.0 s", "Shot 4"])

        // Ensure no duplicate "Shot 4" exists in either titles or AX labels.
        let shot4Count = titles.filter { $0 == "Shot 4" }.count
        #expect(shot4Count == 1)

        let freezeSeg = try #require(segments.first { $0.isFreeze })
        #expect(SingleClipShotNaming.precedingShotNumber(before: freezeSeg, in: segments) == 3)
        #expect(SingleClipShotNaming.freezePopoverTitle(for: freezeSeg, in: segments) == "Freeze · after Shot 3")
        let freezeAX = SingleClipShotNaming.accessibilityLabel(for: freezeSeg, in: segments, hasPerShotOverride: false)
        #expect(freezeAX.contains("Freeze after Shot 3"))
        #expect(!freezeAX.contains("Shot 4"))
    }

    @Test func singleClipAdapterSeparatesFileWideAndShotOnlyBadgesWithOwnerNamedMasks() throws {
        var grade = Grade()
        let baseLayer = StyleLayerDecision(
            name: "Base Warm",
            styleKey: "warm",
            strength: 0.7,
            enabled: true,
            mask: .whole
        )
        let sampleStroke = StyleBrushStroke(points: [StyleMaskPoint(x: 0.5, y: 0.5)], radius: 0.05)
        let etherealLayer = StyleLayerDecision(
            name: "Ethereal",
            styleKey: "cool",
            strength: 0.6,
            enabled: true,
            mask: .brush,
            strokes: [sampleStroke]
        )
        var exposureAdj = PictureAdjustments()
        exposureAdj.exposure = 0.3
        let adjustmentLayer = StyleLayerDecision(
            name: "Exposure Lift",
            styleKey: nil,
            strength: 0.8,
            enabled: true,
            mask: .brush,
            strokes: [sampleStroke],
            adjustments: exposureAdj
        )
        grade.styleLayers = [baseLayer, etherealLayer, adjustmentLayer]
        grade.audio.normalizeLoudness = true

        let source = CMTime(value: 6, timescale: 1)
        let splitID = grade.splitTimeline(at: CMTime(value: 3, timescale: 1), sourceDuration: source)
        let secondSection = try #require(splitID)
        let segsBefore = grade.timeline.segments(sourceDuration: source)
        let setSpeedOK = grade.timeline.setSpeed(
            segmentID: segsBefore[0].id,
            rate: RationalRate(numerator: 2, denominator: 1)!,
            audioMode: .mute,
            sourceDuration: source
        )
        #expect(setSpeedOK)
        var delta = ShotPictureDelta()
        try delta.set(0.25, for: .exposure)
        try grade.shotGrades.setPictureDelta(delta, for: secondSection)

        let segments = grade.timeline.segments(sourceDuration: source)
        let snapshot = SingleClipNLEAdapter.project(
            SingleClipNLEInput(
                sourceURL: URL(fileURLWithPath: "/tmp/clip.mov"),
                isVideo: true,
                grade: grade,
                sourceDuration: 6.0,
                frameRate: 30,
                segments: segments,
                showShotIndices: true
            )
        )

        // File-wide effects appear at snapshot.fileWideEffects, ordered top-first for style layers.
        let fileStyleLabels = snapshot.fileWideEffects.filter { $0.category == .style }.map(\.label)
        #expect(fileStyleLabels.first == "Exposure Lift")
        #expect(fileStyleLabels.contains("Ethereal"))
        #expect(fileStyleLabels.last == "Base Warm")

        // Mask state is folded directly into each owning layer's badge detail (no separate mask.* badges).
        #expect(snapshot.fileWideEffects.filter { $0.category == .mask }.isEmpty)
        let etherealBadge = try #require(snapshot.fileWideEffects.first { $0.label == "Ethereal" })
        #expect(etherealBadge.detail.contains("Brush"))
        let exposureBadge = try #require(snapshot.fileWideEffects.first { $0.label == "Exposure Lift" })
        #expect(exposureBadge.detail.contains("Brush"))

        // Shot 1 has time badge first + per-shot Silent audio badge; Shot 2 has Shot Grade badge.
        let videos = snapshot.videoItems
        #expect(videos.count == 2)
        let shot1Badges = videos[0].shotOnlyEffects
        #expect(shot1Badges.first?.category == .retime)
        #expect(shot1Badges.contains { $0.label == "Silent" && $0.category == .audio })
        #expect(shot1Badges.allSatisfy { $0.scope == .shot })

        let shot2Badges = videos[1].shotOnlyEffects
        #expect(shot2Badges.contains { $0.label == "Shot Grade" })
        #expect(!shot2Badges.contains { $0.label == "Base Warm" })
    }

    @Test func singleClipTimelineOperationsTrimRollHealAndCloseGap() throws {
        var timeline = TimelineEdits()
        let source = CMTime(value: 10, timescale: 1)
        let splitID = timeline.split(at: CMTime(value: 4, timescale: 1), sourceDuration: source)
        #expect(splitID != nil)
        let initialSegs = timeline.segments(sourceDuration: source)
        #expect(initialSegs.count == 2)

        // 1. Interior cut roll: dragging Shot 1's trailing edge by +1.0 s moves cut from 4 s -> 5 s, preserving 10 s total.
        let rolled = try #require(
            SingleClipTimelineOperations.trimEdge(
                timeline: timeline,
                segments: initialSegs,
                segmentID: initialSegs[0].id,
                edge: .trailing,
                deltaSeconds: 1.0,
                sourceDuration: 10.0
            )
        )
        let rolledSegs = rolled.timeline.segments(sourceDuration: source)
        #expect(rolledSegs.count == 2)
        #expect(abs(rolledSegs[0].end - 5.0) < 0.05)
        #expect(abs((rolledSegs.last?.end ?? 0) - 10.0) < 0.05)

        // 2. Outer head trim: trimming Shot 1's leading edge by +1.0 s trims 1 s off the head.
        let headTrimmed = try #require(
            SingleClipTimelineOperations.trimEdge(
                timeline: rolled.timeline,
                segments: rolledSegs,
                segmentID: rolledSegs[0].id,
                edge: .leading,
                deltaSeconds: 1.0,
                sourceDuration: 10.0
            )
        )
        let headSegs = headTrimmed.timeline.segments(sourceDuration: source)
        #expect(abs((headSegs.last?.end ?? 0) - 9.0) < 0.05)

        // 3. Remove Cut heals contiguous join between Shot 1 and Shot 2.
        let joinID = "join:\(rolledSegs[0].id.uuidString)->\(rolledSegs[1].id.uuidString)"
        let healed = try #require(
            SingleClipTimelineOperations.removeCut(
                timeline: rolled.timeline,
                segments: rolledSegs,
                joinID: joinID,
                sourceDuration: 10.0
            )
        )
        let healedSegs = healed.timeline.segments(sourceDuration: source)
        #expect(healedSegs.count == 1)
        #expect(abs(healedSegs[0].end - 10.0) < 0.05)

        // 4. Retained gap + Close Gap (`UX-087`): delete Shot 1 with rippleDelete == false, then closeGap.
        var gapped = rolled.timeline
        gapped.rippleDelete = false
        let deleted = gapped.delete(segmentID: rolledSegs[0].id, sourceDuration: 10.0)
        #expect(deleted)
        let gappedSegs = gapped.segments(sourceDuration: source)
        let gapSeg = try #require(gappedSegs.first { $0.isGap })
        let closed = try #require(
            SingleClipTimelineOperations.closeGap(
                timeline: gapped,
                segments: gappedSegs,
                gapSegmentID: gapSeg.id,
                sourceDuration: 10.0
            )
        )
        let closedSegs = closed.timeline.segments(sourceDuration: source)
        #expect(closedSegs.allSatisfy { !$0.isGap })
        #expect(abs((closedSegs.last?.end ?? 0) - 5.0) < 0.05)
    }

    @Test func trimmingAndRemovingCutsKeepTheOtherTransitions() throws {
        let source = CMTime(value: 12, timescale: 1)
        var timeline = TimelineEdits()
        for cut in [3, 6, 9] {
            _ = timeline.split(at: CMTime(value: CMTimeValue(cut), timescale: 1), sourceDuration: source)
        }
        let shots = timeline.segments(sourceDuration: source)
        try #require(shots.count == 4)
        let transitions = [1, 3].map {
            TimelineTransition(incomingSectionID: shots[$0].sectionID, duration: 0.4, audioSplitOffset: -0.2)
        }
        timeline.transitions = transitions

        // A head trim, two cut rolls and a tail trim leave every cut in place, so every transition stays.
        let trims: [(shot: Int, edge: NLETrimEdge, delta: Double)] = [
            (0, .leading, 0.5), (1, .trailing, 0.5), (2, .leading, -0.5), (3, .trailing, -0.5),
        ]
        for trim in trims {
            let outcome = try #require(SingleClipTimelineOperations.trimEdge(
                timeline: timeline, segments: shots, segmentID: shots[trim.shot].id, edge: trim.edge,
                deltaSeconds: trim.delta, sourceDuration: 12))
            #expect(outcome.timeline.transitions == transitions, "shot \(trim.shot) \(trim.edge)")
        }

        // Removing a cut takes only that cut's own transition.
        func removing(_ left: Int) throws -> [TimelineTransition] {
            let join = "join:\(shots[left].id.uuidString)->\(shots[left + 1].id.uuidString)"
            return try #require(SingleClipTimelineOperations.removeCut(
                timeline: timeline, segments: shots, joinID: join, sourceDuration: 12)).timeline.transitions
        }
        #expect(try removing(1) == transitions)
        #expect(try removing(0) == [transitions[1]])
    }

    @Test func overlayLaneLayoutStacksOverlappingTitlesAndCountsOverflow() {
        let a = NLEOverlayItem(id: "a", title: "Intro", timeRange: NLETimeRange(start: 0, end: 4), category: .textOverlay)
        let b = NLEOverlayItem(id: "b", title: "Subtitle", timeRange: NLETimeRange(start: 1, end: 5), category: .textOverlay)
        let c = NLEOverlayItem(id: "c", title: "Watermark", timeRange: NLETimeRange(start: 2, end: 6), category: .textOverlay)
        let d = NLEOverlayItem(id: "d", title: "Outro", timeRange: NLETimeRange(start: 5, end: 8), category: .textOverlay)

        let layout = NLEOverlayLaneLayout.assignRows(items: [a, b, c, d], maxRows: 2)
        #expect(layout.rowCount == 2)
        #expect(layout.placements.count == 3)
        #expect(layout.overflowItems.map(\.id) == ["c"])
        let rowByID = Dictionary(uniqueKeysWithValues: layout.placements.map { ($0.item.id, $0.row) })
        #expect(rowByID["a"] == 0)
        #expect(rowByID["b"] == 1)
        #expect(rowByID["d"] == 0)
    }

    @Test func trimEdgePreservesOppositeDispositionSpansAndProtectsAttachedFreeze() throws {
        let source = CMTime(value: 10, timescale: 1)

        // 1. Leading trim inward with rippleDelete=true next to a retained "gap" span preserves the gap
        //    and removes ONLY the newly trimmed delta.
        var leadingGapTimeline = TimelineEdits()
        leadingGapTimeline.rippleDelete = false
        let initialSeg = try #require(leadingGapTimeline.segments(sourceDuration: source).first)
        let afterGapHead = try #require(
            SingleClipTimelineOperations.trimEdge(
                in: leadingGapTimeline,
                segmentID: initialSeg.id,
                edge: .leading,
                deltaSeconds: 2.0,
                sourceDuration: source,
                rippleDelete: false
            )
        )
        let gapHeadSegs = afterGapHead.timeline.segments(sourceDuration: source)
        #expect(gapHeadSegs.count == 2)
        #expect(gapHeadSegs[0].isGap && abs(gapHeadSegs[0].end - 2.0) < 0.05)
        #expect(gapHeadSegs[1].kind == .clip && abs(gapHeadSegs[1].sourceStart - 2.0) < 0.05)

        // Now trim the clip's leading edge inward by +1.0 s with rippleDelete=true ("remove").
        // Existing [0..2] gap MUST remain a 2.0 s gap, while [2..3] is ripple-removed (total edited = 9.0 s).
        let afterOppositeLeading = try #require(
            SingleClipTimelineOperations.trimEdge(
                in: afterGapHead.timeline,
                segmentID: gapHeadSegs[1].id,
                edge: .leading,
                deltaSeconds: 1.0,
                sourceDuration: source,
                rippleDelete: true
            )
        )
        let oppLeadSegs = afterOppositeLeading.timeline.segments(sourceDuration: source)
        #expect(oppLeadSegs.count == 2)
        #expect(oppLeadSegs[0].isGap && abs((oppLeadSegs[0].end - oppLeadSegs[0].start) - 2.0) < 0.05)
        #expect(oppLeadSegs[1].kind == .clip && abs(oppLeadSegs[1].sourceStart - 3.0) < 0.05)
        #expect(abs((oppLeadSegs.last?.end ?? 0) - 9.0) < 0.05)

        // Outward untrim (-0.5 s) into an existing gap with rippleDelete=true preserves the remaining gap.
        let afterUntrimGap = try #require(
            SingleClipTimelineOperations.trimEdge(
                in: afterGapHead.timeline,
                segmentID: gapHeadSegs[1].id,
                edge: .leading,
                deltaSeconds: -0.5,
                sourceDuration: source,
                rippleDelete: true
            )
        )
        let untrimGapSegs = afterUntrimGap.timeline.segments(sourceDuration: source)
        #expect(untrimGapSegs.count == 2)
        #expect(untrimGapSegs[0].isGap && abs((untrimGapSegs[0].end - untrimGapSegs[0].start) - 1.5) < 0.05)

        // 2. Trailing trim inward with rippleDelete=false ("gap") next to a ripple-removed tail preserves
        //    the existing removed tail and inserts a gap ONLY for the newly trimmed delta.
        var trailingRemovedTimeline = TimelineEdits()
        trailingRemovedTimeline.rippleDelete = true
        let tailInitSeg = try #require(trailingRemovedTimeline.segments(sourceDuration: source).first)
        let afterRemovedTail = try #require(
            SingleClipTimelineOperations.trimEdge(
                in: trailingRemovedTimeline,
                segmentID: tailInitSeg.id,
                edge: .trailing,
                deltaSeconds: -2.0,
                sourceDuration: source,
                rippleDelete: true
            )
        )
        let remTailSegs = afterRemovedTail.timeline.segments(sourceDuration: source)
        #expect(remTailSegs.count == 1 && abs(remTailSegs[0].end - 8.0) < 0.05)

        let afterOppositeTrailing = try #require(
            SingleClipTimelineOperations.trimEdge(
                in: afterRemovedTail.timeline,
                segmentID: remTailSegs[0].id,
                edge: .trailing,
                deltaSeconds: -1.0,
                sourceDuration: source,
                rippleDelete: false
            )
        )
        let oppTailSegs = afterOppositeTrailing.timeline.segments(sourceDuration: source)
        #expect(oppTailSegs.count == 2)
        #expect(oppTailSegs[0].kind == .clip && abs(oppTailSegs[0].end - 7.0) < 0.05)
        #expect(oppTailSegs[1].isGap && abs((oppTailSegs[1].end - oppTailSegs[1].start) - 1.0) < 0.05)
        #expect(abs((oppTailSegs.last?.end ?? 0) - 8.0) < 0.05)

        // 3. Leading trim on a section carrying an attached freeze frame (`holdID != nil`) is rejected.
        var freezeTimeline = TimelineEdits()
        let freezeID = freezeTimeline.insertFreezeFrame(
            at: CMTime(value: 4, timescale: 1),
            duration: CMTime(value: 2, timescale: 1),
            sourceDuration: source
        )
        #expect(freezeID != nil)
        let freezeSegs = freezeTimeline.segments(sourceDuration: source)
        let postFreezeClip = try #require(freezeSegs.last { $0.kind == .clip })
        let rejected = SingleClipTimelineOperations.trimEdge(
            in: freezeTimeline,
            segmentID: postFreezeClip.id,
            edge: .leading,
            deltaSeconds: 0.5,
            sourceDuration: source,
            rippleDelete: true
        )
        #expect(rejected == nil)
    }

    @Test func removeCutRejectsMismatchedSpeedAudioOrRamp() throws {
        let source = CMTime(value: 10, timescale: 1)

        // 1. Mismatched speed (2x vs 1x) must be rejected.
        var speedTimeline = TimelineEdits()
        _ = speedTimeline.split(at: CMTime(value: 5, timescale: 1), sourceDuration: source)
        let speedSegs = speedTimeline.segments(sourceDuration: source)
        #expect(speedSegs.count == 2)
        let setRight2x = speedTimeline.setSpeed(
            segmentID: speedSegs[1].id,
            rate: RationalRate(numerator: 2, denominator: 1)!,
            sourceDuration: source
        )
        #expect(setRight2x)
        let updatedSpeedSegs = speedTimeline.segments(sourceDuration: source)
        #expect(
            SingleClipTimelineOperations.removeCut(
                in: speedTimeline,
                afterSegmentID: updatedSpeedSegs[0].id,
                beforeSegmentID: updatedSpeedSegs[1].id,
                sourceDuration: source
            ) == nil
        )

        // Matching speed (2x and 2x) heals cleanly and preserves total duration.
        let setLeft2x = speedTimeline.setSpeed(
            segmentID: updatedSpeedSegs[0].id,
            rate: RationalRate(numerator: 2, denominator: 1)!,
            sourceDuration: source
        )
        #expect(setLeft2x)
        let matchedSegs = speedTimeline.segments(sourceDuration: source)
        let healedMatched = try #require(
            SingleClipTimelineOperations.removeCut(
                in: speedTimeline,
                afterSegmentID: matchedSegs[0].id,
                beforeSegmentID: matchedSegs[1].id,
                sourceDuration: source
            )
        )
        let healedMatchedSegs = healedMatched.timeline.segments(sourceDuration: source)
        #expect(healedMatchedSegs.count == 1)
        #expect(abs(healedMatchedSegs[0].end - 5.0) < 0.05)

        // 2. Speed ramp on either side must be rejected (even if both sides have a ramp).
        var rampTimeline = TimelineEdits()
        _ = rampTimeline.split(at: CMTime(value: 5, timescale: 1), sourceDuration: source)
        let rampSegs = rampTimeline.segments(sourceDuration: source)
        let setRamp = rampTimeline.setSpeedRamp(segmentID: rampSegs[0].id, ramp: .easeIn(), sourceDuration: source)
        #expect(setRamp)
        let rampedSegs = rampTimeline.segments(sourceDuration: source)
        #expect(
            SingleClipTimelineOperations.removeCut(
                in: rampTimeline,
                afterSegmentID: rampedSegs[0].id,
                beforeSegmentID: rampedSegs[1].id,
                sourceDuration: source
            ) == nil
        )

        // 3. Mismatched audioMode (.mute vs .keepPitch) must be rejected.
        var audioTimeline = TimelineEdits()
        _ = audioTimeline.split(at: CMTime(value: 5, timescale: 1), sourceDuration: source)
        let audioSegs = audioTimeline.segments(sourceDuration: source)
        let setLeftMute = audioTimeline.setSpeed(
            segmentID: audioSegs[0].id,
            rate: RationalRate(numerator: 2, denominator: 1)!,
            audioMode: .mute,
            sourceDuration: source
        )
        #expect(setLeftMute)
        let setRightKeepPitch = audioTimeline.setSpeed(
            segmentID: audioSegs[1].id,
            rate: RationalRate(numerator: 2, denominator: 1)!,
            audioMode: .keepPitch,
            sourceDuration: source
        )
        #expect(setRightKeepPitch)
        let mismatchedAudioSegs = audioTimeline.segments(sourceDuration: source)
        #expect(
            SingleClipTimelineOperations.removeCut(
                in: audioTimeline,
                afterSegmentID: mismatchedAudioSegs[0].id,
                beforeSegmentID: mismatchedAudioSegs[1].id,
                sourceDuration: source
            ) == nil
        )
    }

    @Test func overlayLaneLayoutSelectedLateTitleDoesNotSpillEarlierNonOverlappingTitles() {
        let earlyA = NLEOverlayItem(id: "earlyA", title: "Opening", timeRange: NLETimeRange(start: 0, end: 2), category: .textOverlay)
        let earlyB = NLEOverlayItem(id: "earlyB", title: "Sub", timeRange: NLETimeRange(start: 1, end: 3), category: .textOverlay)
        let mid = NLEOverlayItem(id: "mid", title: "Middle", timeRange: NLETimeRange(start: 4, end: 6), category: .textOverlay)
        let selectedLate = NLEOverlayItem(
            id: "late",
            title: "Credits",
            timeRange: NLETimeRange(start: 8, end: 10),
            category: .textOverlay,
            isSelected: true
        )

        let layout = NLEOverlayLaneLayout.assignRows(items: [earlyA, earlyB, mid, selectedLate], maxRows: 2)
        #expect(layout.overflowItems.isEmpty)
        #expect(layout.placements.count == 4)
        #expect(layout.rowCount == 2)
        let rowByID = Dictionary(uniqueKeysWithValues: layout.placements.map { ($0.item.id, $0.row) })
        #expect(rowByID["late"] == 0)
        #expect(rowByID["earlyA"] == 0)
        #expect(rowByID["mid"] == 0)
        #expect(rowByID["earlyB"] == 1)
    }

    // MARK: - UnifyNLEAdapter

    @Test func unifyNLEAdapterProjectsCardsMediaTransitionsBeatGridAudioAndMusic() throws {
        let photoURL = URL(fileURLWithPath: "/tmp/sunset.jpg")
        let clipURL = URL(fileURLWithPath: "/tmp/waves.mov")
        let soundtrackURL = URL(fileURLWithPath: "/tmp/groove.m4a")

        let activity = UnifyActivity(
            binSeconds: 0.25,
            levels: [0.1, 0.3, 0.6, 0.8, 0.5, 0.2, 0.7, 0.9, 0.4, 0.3, 0.2, 0.1, 0.6, 0.5, 0.4, 0.2]
        )
        let items: [UnifyItem] = [
            UnifyItem(url: photoURL, kind: .photo, width: 1920, height: 1080),
            UnifyItem(url: clipURL, kind: .clip, width: 1920, height: 1080, duration: 4.0, fps: 30, hasAudio: true, activity: activity),
        ]

        var options = UnifyOptions(style: .cinematic)
        options.title = UnifyCard(title: "Summer", seconds: 2.0)
        options.endCard = UnifyCard(title: "Fin", seconds: 2.0)
        options.beforeAfter = true
        options.audio.soundtrack = soundtrackURL
        options.audio.soundtrackVolume = 0.8
        options.audio.duck = true
        options.audio.fadeOutSeconds = 1.5

        let soundtrack = UnifySoundtrack(duration: 4.0, tempo: 120, beats: [0.0, 0.5, 1.0, 1.5, 2.0, 2.5, 3.0, 3.5])
        let plan = try Unify.plan(items: items, options: options, soundtrack: soundtrack)

        let snapshot = UnifyNLEAdapter.project(
            UnifyNLEInput(
                plan: plan,
                options: options,
                items: items,
                sourceURLs: [photoURL, clipURL],
                sourceTitles: [photoURL: "Sunset", clipURL: "Waves"],
                soundtrack: soundtrack,
                playheadTime: 3.5,
                selectedSegmentIndex: 1,
                failedURLs: [photoURL]
            )
        )

        #expect(snapshot.capabilities == .unifyReel)
        #expect(abs(snapshot.totalDuration - plan.duration) < 1e-6)
        #expect(snapshot.playheadTime == 3.5)
        #expect(snapshot.frameRate == Double(plan.fps))
        #expect(snapshot.lanes.map(\.kind) == [.video, .audio, .music])

        // Beat grid loops soundtrack.beats across 0..<plan.duration.
        let beatGrid = try #require(snapshot.beatGrid)
        #expect(beatGrid.count > soundtrack.beats.count)
        #expect(beatGrid.allSatisfy { $0 >= 0 && $0 <= plan.duration + 1e-6 })

        // Video lane: Title (.chapterCard, locked, nil thumb/shotIndex), Photo (.still, unlocked, shot 1),
        // Clip (.clip, unlocked, shot 2), End (.chapterCard, locked, nil thumb/shotIndex).
        let videoLane = try #require(snapshot.lane(for: .video))
        #expect(snapshot.videoItems.count == 4)
        let titleItem = snapshot.videoItems[0]
        let photoItem = snapshot.videoItems[1]
        let clipItem = snapshot.videoItems[2]
        let endItem = snapshot.videoItems[3]

        #expect(titleItem.kind == .chapterCard && titleItem.isLocked && titleItem.thumbnailRequest == nil && titleItem.shotIndex == nil)
        #expect(photoItem.kind == .still && !photoItem.isLocked && photoItem.isSelected && photoItem.shotIndex == 1)
        #expect(photoItem.thumbnailRequest?.isStill == true && photoItem.thumbnailRequest?.sourceURL == photoURL)
        #expect(photoItem.hasWarning)
        #expect(photoItem.effects.contains { $0.category == .style })
        #expect(photoItem.effects.contains { $0.category == .colour && $0.label == "Before / After" })

        #expect(clipItem.kind == .clip && !clipItem.isLocked && !clipItem.isSelected && clipItem.shotIndex == 2)
        #expect(clipItem.thumbnailRequest?.isStill == false && clipItem.thumbnailRequest?.sourceURL == clipURL)
        #expect(endItem.kind == .chapterCard && endItem.isLocked && endItem.thumbnailRequest == nil && endItem.shotIndex == nil)
        #expect(UnifyNLEAdapter.segmentIndex(fromItemID: photoItem.id) == 1)

        // Transitions: 3 joins between 4 segments, Cinematic uses fadeBlack -> .dipToBlack, all editable.
        #expect(videoLane.joins.count == 3)
        #expect(videoLane.joins.allSatisfy { $0.isEditable })
        #expect(videoLane.joins.contains { $0.kind == .dipToBlack })

        // Audio lane: clip audio waveform sliced from item.activity.levels.
        let audioLane = try #require(snapshot.lane(for: .audio))
        let audioItems: [NLEAudioItem] = audioLane.items.compactMap {
            if case let .audio(item) = $0 { return item }
            return nil
        }
        #expect(audioItems.count == 1)
        #expect(!audioItems[0].waveformSamples.isEmpty)
        #expect(abs(audioItems[0].timeRange.start - clipItem.timeRange.start) < 1e-6)

        // Music lane: full-reel soundtrack with ducking, fadeOut, and gain envelope.
        let musicLane = try #require(snapshot.lane(for: .music))
        if case let .audio(music)? = musicLane.items.first {
            #expect(music.ducked)
            #expect(abs(music.fadeOut - 1.5) < 1e-6)
            #expect(music.gainEnvelope.count >= 4)
            #expect(music.gainEnvelope.contains { $0.gainLinear < 0.5 })
            #expect(music.gainEnvelope.last?.gainLinear == 0)
        } else {
            Issue.record("Expected music item")
        }

        // Snapshot Codable round-trip.
        let encoded = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(NLETimelineSnapshot.self, from: encoded)
        #expect(decoded == snapshot)
    }

    @Test func unifyNLEAdapterMapsAllTransitionsOrderLockingAndBeatSyncCuts() throws {
        let a = URL(fileURLWithPath: "/tmp/a.jpg")
        let b = URL(fileURLWithPath: "/tmp/b.jpg")
        let items = [
            UnifyItem(url: a, kind: .photo, width: 1920, height: 1080),
            UnifyItem(url: b, kind: .photo, width: 1920, height: 1080),
        ]

        let cases: [(UnifyTransition, NLETransitionItem.Kind)] = [
            (.cut, .cut),
            (.dissolve, .dissolve),
            (.fadeBlack, .dipToBlack),
            (.slide, .slide),
            (.flash, .wipe),
        ]
        for (transition, expectedKind) in cases {
            var options = UnifyOptions(style: .slideshow)
            options.transition = transition
            options.order = .shuffle
            let plan = try Unify.plan(items: items, options: options)
            let snap = UnifyNLEAdapter.project(UnifyNLEInput(plan: plan, options: options, items: items))
            #expect(snap.lanes.map(\.kind) == [.video, .audio])
            #expect(snap.beatGrid == nil)
            #expect(snap.videoItems.allSatisfy { $0.isLocked })
            #expect(snap.transitions.count == 1)
            #expect(snap.transitions[0].kind == expectedKind)
        }

        // Beat Sync cuts map .cut -> .beatCut and emit beats badges.
        var beatOptions = UnifyOptions(style: .beatSync)
        beatOptions.audio.soundtrack = URL(fileURLWithPath: "/tmp/beats.m4a")
        let soundtrack = UnifySoundtrack(duration: 8.0, tempo: 120, beats: stride(from: 0.0, to: 8.0, by: 0.5).map { $0 })
        let beatPlan = try Unify.plan(items: items, options: beatOptions, soundtrack: soundtrack)
        let beatSnap = UnifyNLEAdapter.project(
            UnifyNLEInput(plan: beatPlan, options: beatOptions, items: items, soundtrack: soundtrack)
        )
        #expect(beatPlan.beatSynced)
        #expect(beatSnap.transitions.first?.kind == .beatCut)
        #expect(beatSnap.videoItems.first?.effects.contains { $0.shortCode == "BPM" } == true)
    }
}

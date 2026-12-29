import CoreGraphics
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyComposite

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CompositePlannerTests {
    @Test func planPlacesSlotsAndPicksSourceTimesThroughOffsetsCutsAndCrossfades() throws {
        // Build a per-source TimelineTimeMap for camera: 2x speed over source [1, 3) -> edited [0, 1)
        let doubleRate = try #require(RationalRate(numerator: 2, denominator: 1))
        let camMap = TimelineTimeMap(
            segments: [
                TimelineSegment(
                    kind: .clip,
                    rationalRate: doubleRate,
                    startTime: .zero,
                    endTime: CMTime(value: 1, timescale: 1),
                    sourceStartTime: CMTime(value: 1, timescale: 1),
                    sourceEndTime: CMTime(value: 3, timescale: 1)
                ),
            ],
            sourceDuration: CMTime(value: 4, timescale: 1)
        )

        var project = CompositeProject(
            id: "plan-2",
            name: "Timing & Crossfade",
            sources: [
                CompositeSource(id: "cam", path: "/cam.mov", role: .camera, offsetSeconds: 1.0, durationSeconds: 4.0),
                CompositeSource(id: "scr", path: "/scr.mov", role: .screen, offsetSeconds: 0.0, durationSeconds: 4.0),
                CompositeSource(id: "bg", path: "/bg.png", role: .background, isStillImage: true),
            ],
            scenes: [
                CompositeScene(
                    id: "s1", startSeconds: 0.0, layoutID: "presenter", focusSourceID: "scr",
                    focusRegion: CompositeRect(x: 0.25, y: 0.10, width: 0.50, height: 0.40), transitionIn: .cut
                ),
                CompositeScene(id: "s2", startSeconds: 2.0, layoutID: "side-by-side", focusSourceID: "scr", transitionIn: .crossfade(durationSeconds: 0.5)),
            ],
            output: CompositeOutputSettings(endPolicy: .showBackground)
        )

        let edits: [String: CompositeSourceEditOverrides] = [
            "cam": CompositeSourceEditOverrides(timeMap: camMap),
        ]
        let planShowBG = try CompositePlanner.plan(project, sourceEdits: edits)
        #expect(try CompositePlanner.plan(project, sourceEdits: edits) == planShowBG)

        // At t = 0.5: camera hasn't started (offset 1.0), screen at 0.5, background still active
        let atHalf = try #require(planShowBG.frameState(at: CMTime(value: 1, timescale: 2)))
        #expect(atHalf.scene.sceneID == "s1")
        #expect(atHalf.slotSamples[.camera] == nil)
        #expect(atHalf.slotSamples[.focus]?.sampleTime.sourceTime == CMTime(value: 1, timescale: 2))
        #expect(atHalf.slotSamples[.background]?.sourceID == "bg")
        #expect(atHalf.outgoingScene == nil)

        // At t = 1.5: camera local time 0.5 at 2x speed from source 1.0 -> sourceTime 2.0
        let atOneHalf = try #require(planShowBG.frameState(at: CMTime(value: 3, timescale: 2)))
        let camSample = try #require(atOneHalf.slotSamples[.camera])
        #expect(camSample.sampleTime.sourceTime == CMTime(value: 2, timescale: 1))
        #expect(camSample.sampleTime.instantaneousRate == 2.0)

        // At t = 2.25 (halfway through 0.5s crossfade starting at 2.0):
        // incoming scene is s2, outgoing scene is s1, transitionProgress == 0.5.
        // Also camera edited duration ended at master 1.0 + 1.0 = 2.0 -> omitted under .showBackground.
        let atCrossfade = try #require(planShowBG.frameState(at: CMTime(value: 9, timescale: 4)))
        #expect(atCrossfade.scene.sceneID == "s2")
        #expect(atCrossfade.outgoingScene?.sceneID == "s1")
        #expect(abs(atCrossfade.transitionProgress - 0.5) < 1e-6)
        #expect(atCrossfade.slotSamples[.camera] == nil)

        // Switch endPolicy to .holdLastFrame -> camera stays active past t = 2.0 held at source 3.0
        project.output.endPolicy = .holdLastFrame
        let planHold = try CompositePlanner.plan(project, sourceEdits: edits)
        let atThree = try #require(planHold.frameState(at: CMTime(value: 3, timescale: 1)))
        let heldCam = try #require(atThree.slotSamples[.camera])
        #expect(heldCam.sampleTime.isHeld == true)
        #expect(heldCam.sampleTime.sourceTime == CMTime(value: 3, timescale: 1))
        #expect(atThree.outgoingScene == nil)
        #expect(atThree.transitionProgress == 1.0)

        // The zoomed part of the source, from either origin.
        let focus = try #require(planShowBG.scenes[0].slot(for: .focus))
        #expect(focus.sourceID == "scr")
        #expect(abs(focus.frameBottomLeft.minY - (1080 - focus.frameTopLeft.maxY)) < 1e-6)
        let source = CGRect(x: 0, y: 0, width: 1000, height: 500)
        #expect(focus.sourceCropRect(for: source, origin: .topLeft) == CGRect(x: 250, y: 50, width: 500, height: 200))
        #expect(focus.sourceCropRect(for: source, origin: .bottomLeft) == CGRect(x: 250, y: 250, width: 500, height: 200))

        // The output's shape picks the camera's place: a round camera at the left, or centred on an upright canvas.
        for (width, height, isCentred) in [(1920, 1080, false), (1080, 1920, true), (1080, 1080, false)] {
            project.output.width = width
            project.output.height = height
            let camera = try #require(try CompositePlanner.plan(project).scenes[0].slot(for: .camera)).frameTopLeft
            #expect(camera.width == camera.height, "\(width)x\(height)")
            #expect((abs(camera.midX - Double(width) / 2) <= 2) == isCentred, "\(width)x\(height)")
        }

        try cutKeepsEveryRecordingInStep()
        try cutRecordingKeepsShowingTheRightRegion()
        try videoTimingMismatchWarningChecks()
    }

    /// One cut through a take whose screen started a second late and whose camera is already trimmed.
    private func cutKeepsEveryRecordingInStep() throws {
        let take = CompositeProject(
            id: "take", name: "Take",
            sources: [
                CompositeSource(id: "cam", path: "/cam.mov", role: .camera, durationSeconds: 30, hasAudio: true, trimStartSeconds: 2),
                CompositeSource(id: "scr", path: "/scr.mov", role: .screen, offsetSeconds: 1, durationSeconds: 28),
                CompositeSource(id: "late", path: "/late.mov", role: .content, offsetSeconds: 14, durationSeconds: 5),
                CompositeSource(id: "music", path: "/music.m4a", role: .music, durationSeconds: 28),
            ],
            scenes: [
                CompositeScene(id: "a", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr", cameraSourceID: "cam"),
                CompositeScene(id: "b", startSeconds: 11, layoutID: "screen", focusSourceID: "scr"),
                CompositeScene(id: "c", startSeconds: 13, layoutID: "presenter", focusSourceID: "scr", cameraSourceID: "cam"),
            ]
        )
        // The camera already has a cut of its own from Video, 4–6 s in. That replaces the project's trim.
        let length = TimelineEdits.roundedTime(30)
        var video = TimelineEdits()
        let isCut = video.keepOnly(sourceRanges: [.zero..<TimelineEdits.roundedTime(4), TimelineEdits.roundedTime(6)..<length],
                                   sourceDuration: length)
        #expect(isCut)
        for edits in [[:], ["cam": CompositeSourceEditOverrides(timeMap: video.timeMap(sourceDuration: length), timeline: video)]] {
            func shown(_ project: CompositeProject, at time: Double) throws -> [String: Double] {
                let plan = try CompositePlanner.plan(project, sourceEdits: edits)
                #expect(try CompositePlanner.plan(project, sourceEdits: edits) == plan)
                return Dictionary(uniqueKeysWithValues: project.sources.compactMap { source in
                    plan.clock.sampleTime(for: SourceSlotID(source.id), at: TimelineEdits.roundedTime(time))
                        .map { (source.id, ($0.sourceTime.seconds * 1000).rounded() / 1000) }
                })
            }
            let once = try CompositePlanner.removing([10..<15], from: take, sourceEdits: edits)
            #expect(try shown(once, at: 9) == shown(take, at: 9))
            var after = try shown(take, at: 17)
            after["music"] = 12 // Music plays on.
            #expect(try shown(once, at: 12) == after)
            #expect(once.scenes.map(\.id) == ["a", "c"])
            #expect(once.scenes.map(\.startSeconds) == [0, 10])
            let voice = try #require(try CompositePlanner.plan(once, sourceEdits: edits).audioVoices.first { $0.sourceID == "cam" })
            #expect(voice.timeMap == (try CompositePlanner.plan(once, sourceEdits: edits)).clock.source(for: "cam")?.timeMap)

            // A second cut is measured on what plays after the first, and two at once give the same as one by one.
            let twice = try CompositePlanner.removing([4..<6], from: once, sourceEdits: edits)
            after["music"] = 10
            #expect(try shown(twice, at: 10) == after)
            #expect(try CompositePlanner.removing([4..<6, 10..<15], from: take, sourceEdits: edits) == twice)
            #expect(try JSONDecoder().decode(CompositeProject.self, from: JSONEncoder().encode(twice)) == twice)
            #expect(throws: (any Error).self) { try CompositePlanner.removing([0..<60], from: take, sourceEdits: edits) }
        }

        // Callouts stay on what they point at. One wholly inside the cut goes.
        var noted = take
        noted.annotations = [("before", nil, 8.0, 12.0), ("inside", nil, 11, 14), ("after", nil, 16, 18), ("screen", "scr", 18, 20)].map {
            CompositeAnnotation(id: $0.0, kind: .highlight, anchor: $0.1.map { .source(sourceID: $0) } ?? .canvas,
                                startSeconds: $0.2, endSeconds: $0.3, rect: CompositeRect(x: 0.2, y: 0.2, width: 0.2, height: 0.2))
        }
        let shownNotes = try CompositePlanner.plan(CompositePlanner.removing([10..<15], from: noted)).annotations.filter(\.isShown)
        #expect(shownNotes.map(\.id) == ["before", "after", "screen"])
        #expect(shownNotes.map { ($0.startSeconds * 1000).rounded() / 1000 } == [8, 11, 14])
        #expect(shownNotes.map { ($0.endSeconds * 1000).rounded() / 1000 } == [10, 13, 16])

        // After a cut back to a redo marker, footage before the start doesn't count as something left to show.
        let recut = CompositeProject(
            id: "redo", name: "Redo", sources: [CompositeSource(id: "cam", path: "/cam.mov", role: .camera, offsetSeconds: -5, durationSeconds: 15)],
            scenes: [CompositeScene(id: "a", startSeconds: 0, layoutID: "camera", cameraSourceID: "cam")])
        #expect(throws: (any Error).self) { try CompositePlanner.removing([0..<10], from: recut) }
        #expect(try CompositePlanner.plan(CompositePlanner.removing([0..<9], from: recut)).duration == TimelineEdits.roundedTime(1))

        // A gap and a frozen frame from Video stay where they are, and a cut through either is refused.
        var paused = TimelineEdits()
        let camLength = TimelineEdits.roundedTime(20)
        let splits = [14.0, 16].map { paused.split(at: TimelineEdits.roundedTime($0), sourceDuration: camLength) }
        try #require(!splits.contains(nil))
        let gapID = try #require(paused.segments(sourceDuration: camLength).first { $0.sourceStartTime == TimelineEdits.roundedTime(14) }?.id)
        paused.rippleDelete = false
        let hasGap = paused.delete(segmentID: gapID, sourceDuration: 20)
        try #require(hasGap)
        let freezeID = paused.insertFreezeFrame(at: TimelineEdits.roundedTime(5), duration: TimelineEdits.roundedTime(2), sourceDuration: camLength)
        try #require(freezeID != nil)
        let pausedEdits = ["cam": CompositeSourceEditOverrides(timeMap: paused.timeMap(sourceDuration: camLength), timeline: paused)]
        let still = CompositeProject(
            id: "still", name: "Still",
            sources: [CompositeSource(id: "cam", path: "/cam.mov", role: .camera, durationSeconds: 20),
                      CompositeSource(id: "scr", path: "/scr.mov", role: .screen, durationSeconds: 22)],
            scenes: [CompositeScene(id: "a", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr", cameraSourceID: "cam")])
        #expect(throws: (any Error).self) { try CompositePlanner.removing([4..<7], from: still, sourceEdits: pausedEdits) }
        #expect(throws: (any Error).self) { try CompositePlanner.removing([15..<17], from: still, sourceEdits: pausedEdits) }
        let clear = try CompositePlanner.plan(CompositePlanner.removing([2..<3], from: still, sourceEdits: pausedEdits), sourceEdits: pausedEdits)
        let clearMap = try #require(clear.clock.source(for: "cam")?.timeMap)
        #expect(clearMap.editedDuration == TimelineEdits.roundedTime(21))
        #expect(clearMap.segments.filter { $0.kind != .clip }.map(\.startTime.seconds) == [4, 15])
        // Replaced screens and text keep the time they have in Video: before, in and after the freeze, and when held.
        func gradeTime(at seconds: Double, in plan: CompositePlan, _ edit: CompositeSourceEditOverrides) throws -> Double {
            let sample = try #require(plan.clock.sampleTime(for: "cam", at: TimelineEdits.roundedTime(seconds)))
            return try #require(edit.gradeTime(for: sample, cutMap: plan.cutMap(forSourceID: "cam")))
        }
        let edit = try #require(pausedEdits["cam"])
        for (time, wanted) in [(1.0, 1.0), (3, 4), (4, 5), (5.5, 6.5), (6, 7), (6.5, 7.5), (21.5, 22)] {
            #expect(abs(try gradeTime(at: time, in: clear, edit) - wanted) < 0.002, "\(time)")
        }
        // Held at the end, the time stays inside the clip, whether or not Video changed it.
        #expect(try gradeTime(at: 21.5, in: clear, edit) < 22)
        #expect(try gradeTime(at: 21, in: CompositePlanner.plan(still), CompositeSourceEditOverrides()) < 20)
    }

    /// A recording of a class: gallery, then code, then a learner, then code again. Cuts move the code earlier.
    private func cutRecordingKeepsShowingTheRightRegion() throws {
        let spans = [("s1", 0.0, 10.0), ("s2", 10, 20), ("s3", 20, 30), ("s4", 30, 40)]
        var project = CompositeProject(
            id: "class", name: "Class",
            sources: spans.map { id, start, end in
                CompositeSource(id: id, path: "/class.mp4", role: .screen, durationSeconds: 40,
                                region: CompositeSourceRegion(rect: .full, startSeconds: start, endSeconds: end))
            },
            scenes: spans.map { id, start, _ in
                CompositeScene(id: "scene-" + id, startSeconds: start, layoutID: "screen", focusSourceID: id)
            }
        )
        func shown(cutting removed: [Range<Double>]) throws -> [String?] {
            var timeline = TimelineEdits()
            let kept = stride(from: 0.0, to: 40, by: 1).filter { second in !removed.contains { $0.contains(second) } }
                .map { TimelineEdits.roundedTime($0)..<TimelineEdits.roundedTime($0 + 1) }
            let length = TimelineEdits.roundedTime(40)
            let isCut = timeline.keepOnly(sourceRanges: kept, sourceDuration: length)
            #expect(isCut == (kept.count < 40))
            let edit = CompositeSourceEditOverrides(timeMap: timeline.timeMap(sourceDuration: length))
            let plan = try CompositePlanner.plan(
                project, sourceEdits: Dictionary(uniqueKeysWithValues: project.sources.map { ($0.id, edit) }))
            #expect(plan.duration == TimelineEdits.roundedTime(Double(kept.count)))
            return stride(from: 0.5, to: Double(kept.count), by: 5).map {
                plan.frameState(at: TimelineEdits.roundedTime($0))?.slotSamples[.focus]?.sourceID
            }
        }
        #expect(try shown(cutting: []) == ["s1", "s1", "s2", "s2", "s3", "s3", "s4", "s4"])
        #expect(try shown(cutting: [0..<5, 15..<30]) == ["s1", "s2", "s4", "s4"])
        // A scene made to start late hides the learner until then, before and after a cut.
        let onTime = project
        project.scenes[2].startSeconds = 25
        #expect(try shown(cutting: []) == ["s1", "s1", "s2", "s2", nil, "s3", "s4", "s4"])
        #expect(try shown(cutting: [0..<5]) == ["s1", "s2", "s2", nil, "s3", "s4", "s4"])
        // Trimming silence after a passage was removed moves scenes only by what was still playing.
        var checked = onTime
        checked.checkedRanges = [CompositeRecordingCheckedRanges(
            sourcePath: "/class.mp4", ranges: [CompositeCheckedTimeRange(startSeconds: 0, endSeconds: 40)])]
        checked.regionStretches = spans.map { id, start, end in
            CompositeRegionStretchState(sourcePath: "/class.mp4", startSeconds: start, endSeconds: end,
                                        review: .shownAsFound, shownScreenID: id)
        }
        let tidied = CompositeRegions.applyCleanupPreset(
            .tidy, to: try CompositePlanner.removing([1..<4], from: checked), silenceTrim: (start: 5, end: 35))
        #expect(tidied.scenes.map(\.startSeconds) == [0, 5, 15, 25])
        #expect(tidied.scenes.map(\.focusSourceID) == ["s1", "s2", "s3", "s4"])
        project = onTime
        // A stretch whose scene was deleted stays hidden, wherever cuts move it.
        project.scenes.removeAll { $0.id == "scene-s3" }
        #expect(try shown(cutting: [0..<5]) == ["s1", "s2", "s2", nil, nil, "s4", "s4"])
    }

    /// Per-file Video timing edits warn only when recordings of one take map time differently.
    private func videoTimingMismatchWarningChecks() throws {
        let dur20 = TimelineEdits.roundedTime(20)
        let dur19 = TimelineEdits.roundedTime(19)
        let take = CompositeProject(
            id: "mismatch", name: "Mismatch",
            sources: [
                CompositeSource(id: "cam", path: "/cam.mov", role: .camera, offsetSeconds: 0, durationSeconds: 20, hasAudio: true),
                CompositeSource(id: "scr", path: "/scr.mov", role: .screen, offsetSeconds: 1, durationSeconds: 19),
                CompositeSource(id: "music", path: "/music.m4a", role: .music, durationSeconds: 20),
                CompositeSource(id: "bg", path: "/bg.mov", role: .background, durationSeconds: 20),
                CompositeSource(id: "still", path: "/slide.png", role: .content, isStillImage: true),
            ],
            scenes: [CompositeScene(id: "s1", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr", cameraSourceID: "cam")]
        )

        func cutEdit(keeping ranges: [Range<Double>], duration: CMTime) throws -> CompositeSourceEditOverrides {
            var timeline = TimelineEdits()
            let isCut = timeline.keepOnly(
                sourceRanges: ranges.map { TimelineEdits.roundedTime($0.lowerBound)..<TimelineEdits.roundedTime($0.upperBound) },
                sourceDuration: duration
            )
            try #require(isCut)
            return CompositeSourceEditOverrides(timeMap: timeline.timeMap(sourceDuration: duration), timeline: timeline)
        }

        // Unedited recordings, or edits that don't change timing (colour, audio, shot volumes), never warn.
        #expect(CompositePlanner.videoTimingMismatchWarning(for: take, sourceEdits: [:]) == nil)
        var colourAndVolume = Grade()
        colourAndVolume.picture.exposure = 0.5
        colourAndVolume.audio.gainDB = 3.0
        var shotVolTimeline = TimelineEdits()
        _ = shotVolTimeline.split(at: TimelineEdits.roundedTime(5), sourceDuration: dur20)
        let firstSegID = try #require(shotVolTimeline.segments(sourceDuration: dur20).first?.id)
        let isLouder = shotVolTimeline.setShotVolume(segmentID: firstSegID, gainDB: 3.0, sourceDuration: dur20)
        #expect(isLouder)
        colourAndVolume.timeline = shotVolTimeline
        let nonTimingOverride = CompositeSourceEditOverrides.from(grade: colourAndVolume, sourceDuration: dur20)
        #expect(nonTimingOverride.timeMap != nil)
        #expect(CompositePlanner.videoTimingMismatchWarning(for: take, sourceEdits: ["cam": nonTimingOverride]) == nil)

        // During an opening card the screen has yet to start. Never fall
        // back to the original first frame after trimming sensitive material.
        let delayed = try CompositePlanner.plan(take, sourceEdits: [
            "scr": try cutEdit(keeping: [3..<19], duration: dur19)
        ])
        let firstKept = delayed.blurredCardSample(forSourceID: "scr", at: .zero)
        #expect(firstKept.sourceTime == TimelineEdits.roundedTime(3))
        #expect(firstKept.localEditedTime == .zero)

        // Music or background cuts alone do not trigger a take mismatch.
        let musicCut = try cutEdit(keeping: [2..<18], duration: dur20)
        #expect(CompositePlanner.videoTimingMismatchWarning(for: take, sourceEdits: ["music": musicCut, "bg": musicCut]) == nil)

        // Single edited recording beside an unedited one warns with the exact message.
        let camCut = try cutEdit(keeping: [0..<5, 8..<20], duration: dur20)
        let warning = CompositePlanner.videoTimingMismatchWarning(for: take, sourceEdits: ["cam": camCut])
        #expect(warning == "Camera and Screen were cut differently in Video, so they may be out of step. Undo those cuts, then use Remove Passage here.")

        // Matching cut on Screen, accounting for its +1 s offset (native 4..<7 == master 5..<8), clears the warning.
        let scrMatchingCut = try cutEdit(keeping: [0..<4, 7..<19], duration: dur19)
        #expect(CompositePlanner.videoTimingMismatchWarning(for: take, sourceEdits: ["cam": camCut, "scr": scrMatchingCut]) == nil)

        // A Record import only refuses shifts during simultaneous playback. A
        // shorter tail, a change in loudness or matching offset cuts are safe.
        let recording = CompositeProject(
            sources: [
                CompositeSource(id: "camera", path: "/cam.mov", role: .camera, durationSeconds: 20),
                CompositeSource(id: "screen", path: "/scr.mov", role: .screen, offsetSeconds: 1, durationSeconds: 19),
            ],
            scenes: [CompositeScene(id: "s", startSeconds: 0, layoutID: "presenter",
                                    focusSourceID: "screen", cameraSourceID: "camera")],
            sourceSessionDirectory: "/take"
        )
        func checkSync(_ edits: [String: CompositeSourceEditOverrides]) throws {
            let plan = try CompositePlanner.plan(recording, sourceEdits: edits)
            try CompositePlanner.requireRecordedSync(plan, sourceEdits: edits)
        }
        try checkSync(["camera": nonTimingOverride])
        try checkSync(["camera": cutEdit(keeping: [0..<15], duration: dur20)])
        try checkSync(["camera": camCut, "screen": scrMatchingCut])
        #expect(throws: (any Error).self) { try checkSync(["camera": camCut]) }

        // Same native timestamps (5..<8) on Screen with +1 s offset means master 6..<9, which is out of step -> warns.
        let scrOffsetWrongCut = try cutEdit(keeping: [0..<5, 8..<19], duration: dur19)
        #expect(CompositePlanner.videoTimingMismatchWarning(for: take, sourceEdits: ["cam": camCut, "scr": scrOffsetWrongCut]) == warning)

        // Speed change on Camera without matching speed on Screen warns.
        let doubleRate = try #require(RationalRate(numerator: 2, denominator: 1))
        let fastCamMap = TimelineTimeMap(
            segments: [TimelineSegment(kind: .clip, rationalRate: doubleRate, startTime: .zero,
                                       endTime: TimelineEdits.roundedTime(10), sourceStartTime: .zero, sourceEndTime: dur20)],
            sourceDuration: dur20
        )
        #expect(CompositePlanner.videoTimingMismatchWarning(for: take, sourceEdits: ["cam": CompositeSourceEditOverrides(timeMap: fastCamMap)]) == warning)

        // Two regions of the same recording file never warn against each other.
        let singleFileRegions = CompositeProject(
            id: "regions", name: "Regions",
            sources: [
                CompositeSource(id: "r1", path: "/class.mp4", role: .camera, durationSeconds: 20,
                                region: CompositeSourceRegion(rect: .full, startSeconds: 0, endSeconds: 10)),
                CompositeSource(id: "r2", path: "/class.mp4", role: .screen, durationSeconds: 20,
                                region: CompositeSourceRegion(rect: .full, startSeconds: 10, endSeconds: 20)),
            ],
            scenes: [CompositeScene(id: "s1", startSeconds: 0, layoutID: "screen", focusSourceID: "r1")]
        )
        #expect(CompositePlanner.videoTimingMismatchWarning(for: singleFileRegions, sourceEdits: ["r1": camCut]) == nil)

        // Composite's own Remove Passage cuts don't warn.
        let cutInComposite = try CompositePlanner.removing([5..<8], from: take)
        #expect(CompositePlanner.videoTimingMismatchWarning(for: cutInComposite, sourceEdits: [:]) == nil)
    }

    @Test func audioPlanningSuppressesDuplicatesDefaultsSecondaryOffAndDucksMusic() throws {
        var project = CompositeProject(
            id: "plan-audio",
            name: "Audio Rules",
            sources: [
                CompositeSource(id: "voice", path: "/voice.wav", role: .voice, offsetSeconds: 2.0, durationSeconds: 4.0, hasAudio: true),
                CompositeSource(id: "cam", path: "/cam.mov", role: .camera, offsetSeconds: 0.0, durationSeconds: 8.0, hasAudio: true, audioDuplicateOfSourceID: "voice", audioMuted: true),
                CompositeSource(id: "scr", path: "/scr.mov", role: .screen, offsetSeconds: 0.0, durationSeconds: 8.0, hasAudio: true),
                CompositeSource(id: "music", path: "/music.wav", role: .music, offsetSeconds: 0.0, durationSeconds: 8.0, hasAudio: true, audioGain: 0.6),
            ],
            scenes: [CompositeScene(id: "s1", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr")],
            audio: CompositeAudioSettings(
                primaryVoiceSourceID: "voice",
                musicDuckDB: -12.0,
                fadeInSeconds: 0.2,
                fadeOutSeconds: 0.3,
                ceilingDB: -1.0
            )
        )

        let plan = try CompositePlanner.plan(project)

        // Active voices: voice + music only (camera suppressed as duplicate; screen audio off by default)
        let voiceIDs = Set(plan.audioVoices.map(\.sourceID))
        #expect(voiceIDs == ["voice", "music"])

        let primary = try #require(plan.audioVoices.first { $0.sourceID == "voice" })
        #expect(primary.isPrimaryVoice == true)
        #expect(primary.isDucked == false)
        #expect(primary.fadeInDuration == 0.2)
        #expect(primary.fadeOutDuration == 0.3)

        let music = try #require(plan.audioVoices.first { $0.sourceID == "music" })
        #expect(music.isDucked == true)
        #expect(abs(music.baseGain - 0.6) < 1e-9)
        // Before voice (t = 0.5): unity (1.0)
        #expect(abs(music.gainEnvelope.gain(at: 0.5) - 1.0) < 1e-6)
        // During voice [2.0, 6.0] (t = 4.0): ducked by -12 dB (~0.2512)
        let expectedDuck = pow(10.0, -12.0 / 20.0)
        #expect(abs(music.gainEnvelope.gain(at: 4.0) - expectedDuck) < 1e-6)
        // After voice recovery (t = 7.0): back to unity (1.0)
        #expect(abs(music.gainEnvelope.gain(at: 7.0) - 1.0) < 1e-6)

        // Explicitly enabling screen audio level brings screen into the mix
        project.audio.sourceLevels["scr"] = 0.5
        let planWithScreen = try CompositePlanner.plan(project)
        #expect(Set(planWithScreen.audioVoices.map(\.sourceID)) == ["voice", "scr", "music"])

        // Speech-driven ducking when primary voice speech ranges are known (edited [0.5, 1.2), [1.5, 2.0), [3.2, 3.8) -> master +2.0 s).
        let speechRanges: [String: [SpeechActivityRange]] = [
            "voice": [
                SpeechActivityRange(start: 0.5, end: 1.2),
                SpeechActivityRange(start: 1.5, end: 2.0), // 0.30 s breath (< 0.45 s hold)
                SpeechActivityRange(start: 3.2, end: 3.8), // 1.20 s pause (> hold + release)
            ],
        ]
        let speechPlan = try CompositePlanner.plan(project, speechRanges: speechRanges)
        let speechMusic = try #require(speechPlan.audioVoices.first { $0.sourceID == "music" })
        #expect(speechMusic.isDucked == true)
        // Inside voice clip (t = 2.1) before first speech starts (2.5 - 0.12 = 2.38): music stays at unity.
        #expect(abs(speechMusic.gainEnvelope.gain(at: 2.1) - 1.0) < 1e-6)
        // During first speech (t = 2.8) and inside 0.30 s breath (t = 3.35): fully ducked to -12 dB.
        #expect(abs(speechMusic.gainEnvelope.gain(at: 2.8) - expectedDuck) < 1e-6)
        #expect(abs(speechMusic.gainEnvelope.gain(at: 3.35) - expectedDuck) < 1e-6)
        // Inside 1.20 s pause (4.0 + 0.45 + 0.50 = 4.95 < 5.0 < 5.2 - 0.12 = 5.08): recovered to unity.
        #expect(abs(speechMusic.gainEnvelope.gain(at: 5.0) - 1.0) < 1e-6)
        // During second speech (t = 5.5): ducked again.
        #expect(abs(speechMusic.gainEnvelope.gain(at: 5.5) - expectedDuck) < 1e-6)

        // Known empty speech ranges (e.g. non-speech ambience) leave music unducked.
        let silentSpeechPlan = try CompositePlanner.plan(project, speechRanges: ["voice": []])
        let unduckedMusic = try #require(silentSpeechPlan.audioVoices.first { $0.sourceID == "music" })
        #expect(unduckedMusic.isDucked == false)
        #expect(unduckedMusic.gainEnvelope == .unity)

        // Turning ducking off (musicDuckDB == 0) leaves music at unity even with active speech.
        var noDuckProject = project
        noDuckProject.audio.musicDuckDB = 0
        let noDuckPlan = try CompositePlanner.plan(noDuckProject, speechRanges: speechRanges)
        let noDuckMusic = try #require(noDuckPlan.audioVoices.first { $0.sourceID == "music" })
        #expect(noDuckMusic.isDucked == false)
        #expect(noDuckMusic.gainEnvelope == .unity)

        checkSourceEditOverrides()
    }

    private func checkSourceEditOverrides() {
        var neutral = Grade()
        #expect(CompositeSourceEditOverrides.from(grade: neutral).isEmpty)
        #expect(CompositeSourceEditOverrides.from(grade: neutral).effectiveVisualGrade() == nil)

        // S-Log3 (`rendersScene == true`) must yield a non-nil visual grade even with no creative LUT/picture tweaks.
        var slog3 = Grade()
        slog3.input = .slog3Cine
        #expect(slog3.rendersScene)
        let slogOverrides = CompositeSourceEditOverrides.from(grade: slog3)
        #expect(!slogOverrides.isEmpty)
        #expect(slogOverrides.inputProfile == .slog3Cine)
        let slogVisual = slogOverrides.effectiveVisualGrade()
        #expect(slogVisual != nil)
        #expect(slogVisual?.input == .slog3Cine)

        // Preset aspect crop (`.crop != .original`, with `cropRectangle == nil`) must yield a non-nil visual grade.
        var presetCrop = Grade()
        presetCrop.crop = .square
        let cropOverrides = CompositeSourceEditOverrides.from(grade: presetCrop)
        #expect(!cropOverrides.isEmpty)
        let cropVisual = cropOverrides.effectiveVisualGrade()
        #expect(cropVisual != nil)
        #expect(cropVisual?.crop == .square)

        // Neutral display grade with no edits stays empty.
        neutral.autoMode = .off
        #expect(CompositeSourceEditOverrides.from(grade: neutral).effectiveVisualGrade() == nil)
    }
}

extension CompositePlannerTests {
    @Test func transcriptChaptersUseSurvivingSpeechAndPreserveAuthoredNames() throws {
        let source = CompositeSource(id: "screen", path: "/lesson.mov", role: .screen, offsetSeconds: 2,
                                     durationSeconds: 400, hasAudio: true,
                                     removedRanges: [.init(startSeconds: 10, endSeconds: 310)])
        let project = CompositeProject(sources: [source], marks: [
            CompositeMark(id: "intro", timeSeconds: 2, label: "Welcome"),
            CompositeMark(id: "demo", timeSeconds: 22),
        ])
        let plan = try CompositePlanner.plan(project)
        func word(_ time: Double, _ text: String) -> TranscriptToken {
            let range = TimelineEdits.roundedTime(time)..<TimelineEdits.roundedTime(time + 0.25)
            return TranscriptToken(id: text, text: text, sourceRange: TranscriptTimeRange(range))
        }
        let transcript = TranscriptDocument(
            sourceFingerprintDigest: "test", audioTrackID: nil,
            sourceDuration: RationalTimestamp(TimelineEdits.roundedTime(400)), language: "en",
            languageProvenance: "fixture", engine: "fixture", modelVersion: "1", hasAudio: true,
            tokens: [word(0, "Introduction"), word(250, "Private"), word(320, "Painting"),
                     word(320.3, "shadows."), word(350, "Highlights")], audioActivity: nil)
        let captions = try plan.lessonCaptions(document: transcript, sourceID: source.id)
        #expect(!captions.contains("Private"))
        #expect(captions.contains("00:00:22.000") && captions.contains("Painting shadows."))
        #expect(captions.contains("00:00:52.000") && captions.contains("Highlights"))
        let proposals = plan.suggestedChapters(document: transcript, sourceID: source.id)
        #expect(proposals.map(\.title) == ["Painting shadows", "Highlights"])
        #expect(proposals.map(\.seconds) == [22, 52])
        #expect(proposals.first?.markID == "demo")
        #expect(proposals.last?.markID == nil)
        #expect(plan.chapters.contains { $0.title == "Welcome" })
    }
}

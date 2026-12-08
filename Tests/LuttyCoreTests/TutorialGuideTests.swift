import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyUnify

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TutorialGuideTests {
    /// The bundled examples the tutorials may name (Plans/55, Help tutorials).
    private static let bundledExamples: Set<String> = [
        "Lavender-Rec709", "Lavender-SLog3-Cine-Derived", "Lavender-Stereo-Demo", "Pacific-Arena-Cove-Stereo",
        "Sony-RX100V-Flower",
    ]

    @Test func guidesKeepTheHelpOrderAndIds() {
        #expect(TutorialGuide.allCases.map(\.rawValue) == [
            "video", "photo", "batch", "workflows", "unify", "cull", "shot-match", "stabilise", "speed",
            "smart-masks", "depth", "objectTracking", "frame-fx",
        ])
        #expect(TutorialGuide.speed.title == "Slow Motion & Freeze Frames")
        #expect(TutorialGuide.speed.subtitle == "Change clip speed and hold a frame")
        #expect(TutorialGuide.shotMatch.title == "Match Two Shots")
        #expect(TutorialGuide.shotMatch.subtitle == "Align colour and exposure to a reference")
        #expect(TutorialGuide.stabilise.title == "Stabilise Handheld Video")
        #expect(TutorialGuide.video.subtitle == "Cut, colour, crop, and export")
        #expect(TutorialGuide.batch.title == "Edit Many at Once")
        #expect(TutorialGuide.batch.subtitle == "Batch select, apply and export together")
        #expect(TutorialGuide.workflows.title == "Record a Workflow")
        #expect(TutorialGuide.workflows.subtitle == "Record steps into a workflow and run on many")
        #expect(TutorialGuide.unify.title == "Make a Reel")
        #expect(TutorialGuide.unify.subtitle == "Turn several files into one video")
        #expect(TutorialGuide.cull.title == "Cull a Shoot")
        #expect(TutorialGuide.cull.subtitle == "Review, group bursts and pick the best")
        #expect(TutorialGuide.smartMasks.title == "Mask a Subject")
        #expect(TutorialGuide.smartMasks.symbol == "person.crop.rectangle.badge.plus")
        #expect(TutorialGuide.smartMasks.subtitle == "Isolate a subject from its background")
        #expect(TutorialGuide.smartMasks.group == .fixPart)
        #expect(TutorialGuide.smartMasks.estimatedMinutes == 2)
        #expect(TutorialGuide.smartMasks.durationAndStepLabel == "~2 min · 11 steps")
        #expect(TutorialGuide.depth.title == "Depth Blur & Haze")
        #expect(TutorialGuide.depth.symbol == "camera.aperture")
        #expect(TutorialGuide.depth.subtitle == "Pick focus and add lens blur and haze")
        #expect(TutorialGuide.depth.group == .fixPart)
        #expect(TutorialGuide.depth.estimatedMinutes == 2)
        #expect(TutorialGuide.depth.durationAndStepLabel == "~2 min · 10 steps")
        #expect(TutorialGuide.objectTracking.title == "Follow an Object")
        #expect(TutorialGuide.objectTracking.symbol == "scope")
        #expect(TutorialGuide.objectTracking.subtitle == "Detect, bind, and follow one object")
        #expect(TutorialGuide.objectTracking.group == .fixPart)
        #expect(TutorialGuide.objectTracking.estimatedMinutes == 3)
        #expect(TutorialGuide.objectTracking.durationAndStepLabel == "~3 min · 12 steps")
        for guide in TutorialGuide.allCases {
            #expect(!guide.steps.isEmpty && !guide.recap.isEmpty && !guide.symbol.isEmpty, "\(guide)")
            #expect((1...3).contains(guide.estimatedMinutes), "\(guide)")
            #expect(guide.durationAndStepLabel == "~\(guide.estimatedMinutes) min · \(guide.steps.count) steps", "\(guide)")
        }
        #expect(Set(TutorialGuide.allCases.map(\.title)).count == TutorialGuide.allCases.count)
    }

    @Test func tutorialGroupsAndCurriculumProgressionMatchSpec() {
        #expect(TutorialGroup.allCases.map(\.rawValue) == [
            "start-here", "photos", "video", "fix-part", "many-files", "automate",
        ])
        #expect(TutorialGroup.allCases.map(\.title) == [
            "Start Here", "Photos", "Video", "Fix Part of a Picture", "Many Files", "Automate",
        ])
        #expect(TutorialGroup.matching("start-here") == .startHere)
        #expect(TutorialGroup.matching("start here") == .startHere)
        #expect(TutorialGroup.matching("Start Here") == .startHere)
        #expect(TutorialGroup.matching("fix-part-of-a-picture") == .fixPart)
        #expect(TutorialGroup.matching("Fix Part of a Picture") == .fixPart)
        #expect(TutorialGroup.matching("many files") == .manyFiles)
        #expect(TutorialGroup.matching("PHOTOS") == .photos)
        #expect(TutorialGroup.matching("video") == .video)
        #expect(TutorialGroup.matching("automate") == .automate)
        #expect(TutorialGroup.matching("   ") == nil)
        #expect(TutorialGroup.matching("nonexistent-group") == nil)

        #expect(TutorialGuide.video.group == .startHere)
        #expect(TutorialGuide.photo.group == .startHere)
        #expect(TutorialGuide.shotMatch.group == .photos)
        #expect(TutorialGuide.stabilise.group == .video)
        #expect(TutorialGuide.speed.group == .video)
        #expect(TutorialGuide.frameFX.group == .video)
        #expect(TutorialGuide.smartMasks.group == .fixPart)
        #expect(TutorialGuide.depth.group == .fixPart)
        #expect(TutorialGuide.objectTracking.group == .fixPart)
        #expect(TutorialGuide.cull.group == .manyFiles)
        #expect(TutorialGuide.batch.group == .manyFiles)
        #expect(TutorialGuide.unify.group == .manyFiles)
        #expect(TutorialGuide.workflows.group == .automate)

        var chain: [TutorialGuide] = []
        var cursor: TutorialGuide? = .video
        while let current = cursor {
            chain.append(current)
            cursor = current.nextSuggested
            #expect(chain.count <= TutorialGuide.allCases.count, "Cycle detected in nextSuggested")
        }
        #expect(chain == [
            .video, .photo, .smartMasks, .depth, .objectTracking, .shotMatch, .stabilise, .speed, .frameFX, .cull, .batch, .unify, .workflows,
        ])
        #expect(Set(chain) == Set(TutorialGuide.allCases))
    }

    @Test func newGuidesFollowTheContractSteps() {
        #expect(TutorialGuide.video.steps.count == 14 && TutorialGuide.photo.steps.count == 11)
        #expect(TutorialGuide.batch.steps.map(\.action.id) == [
            "tab:batch", "select:2", "apply-kind:Enhance", "apply", "tab:export", "preset:whatsapp-480p", "export",
        ])
        #expect(TutorialGuide.workflows.steps.map(\.action.id) == [
            "tab:media", "example:video", "tab:automation", "record", "tab:looks", "style:warm", "pause",
            "tab:automation", "save-workflow", "select:2", "run-workflow",
        ])
        #expect(TutorialGuide.unify.steps.map(\.action.id) == [
            "tab:unify", "reel-add:3", "reel-style:memories", "reel-draft", "reel-export",
        ])
        #expect(TutorialGuide.cull.steps.map(\.action.id) == [
            "tab:media", "cull:enter", "mark:pick", "cull:select-picks",
        ])
        #expect(TutorialGuide.shotMatch.steps.map(\.action.id) == [
            "tab:media", "example:video", "tab:looks", "open-match-picker", "select-match-reference",
            "adjust-match-strength",
        ])
        #expect(TutorialGuide.speed.steps.map(\.action.id) == [
            "tab:media", "example:video", "split", "speed", "freeze", "tab:export",
            "preset:whatsapp-480p", "export-scope", "export",
        ])
        #expect(TutorialGuide.smartMasks.steps.map(\.action.id) == [
            "tab:media", "example:photo", "tab:looks", "add-style-layer", "mask-subject",
            "mask-overlay", "duplicate-inverted-mask", "tab:export", "preset:instagram-feed",
            "export-scope", "export",
        ])
        #expect(TutorialGuide.smartMasks.steps[1].samples == ["Sony-RX100V-Flower"])
        #expect(TutorialGuide.smartMasks.steps[3...6].allSatisfy { $0.requiredPage == "looks" })
        #expect(TutorialGuide.depth.steps.map(\.action.id) == [
            "tab:media", "example:photo", "tab:picture", "depth-pick-focus", "depth-blur",
            "depth-haze", "tab:export", "preset:instagram-feed", "export-scope", "export",
        ])
        #expect(TutorialGuide.depth.steps[1].samples == ["Sony-RX100V-Flower"])
        #expect(TutorialGuide.depth.steps[3...5].allSatisfy { $0.requiredPage == "picture" })
        #expect(TutorialGuide.objectTracking.steps.map(\.action.id) == [
            "tab:media", "example:photo", "tab:looks", "add-style-layer", "mask-objects",
            "mask-object-select", "mask-sticky", "duplicate-inverted-mask", "tab:export",
            "preset:instagram-feed", "export-scope", "export",
        ])
        #expect(TutorialGuide.objectTracking.steps[1].samples == ["Sony-RX100V-Flower"])
        #expect(TutorialGuide.objectTracking.steps[3...7].allSatisfy { $0.requiredPage == "looks" })
        #expect(TutorialGuide.objectTracking.steps[9...11].allSatisfy { $0.requiredPage == "export" })
        #expect(TutorialGuide.shotMatch.steps[4].samples == ["Sony-RX100V-Flower"])
        #expect(TutorialGuide.shotMatch.steps[4].detail.contains("Sony RX100 V · RAW"))
        #expect(TutorialGuide.shotMatch.steps.dropFirst(3).allSatisfy { $0.requiredPage == "looks" })
        #expect(UnifyStyle(rawValue: "memories") == .memories)
        #expect(StockLook(rawValue: "warm") == .warm)
    }

    @Test func newKindsUseTheContractRawValues() {
        let expected: [TutorialAction.Kind: String] = [
            .select: "select", .applyKind: "apply-kind", .apply: "apply", .batchPreset: "batch-preset",
            .batchExport: "batch-export", .reelAdd: "reel-add", .reelStyle: "reel-style", .reelDraft: "reel-draft",
            .reelExport: "reel-export", .record: "record", .pause: "pause", .saveWorkflow: "save-workflow",
            .runWorkflow: "run-workflow", .cull: "cull", .mark: "mark",
            .openMatchPicker: "open-match-picker",
            .selectMatchReference: "select-match-reference", .adjustMatchStrength: "adjust-match-strength",
            .speed: "speed", .freeze: "freeze",
            .addStyleLayer: "add-style-layer", .maskSubject: "mask-subject", .maskOverlay: "mask-overlay",
            .duplicateInvertedMask: "duplicate-inverted-mask", .depthPickFocus: "depth-pick-focus",
            .depthBlur: "depth-blur", .depthHaze: "depth-haze",
            .maskObjects: "mask-objects", .maskObjectSelect: "mask-object-select", .maskSticky: "mask-sticky",
            .motionBlur: "motion-blur", .previewFrameFX: "preview-frame-fx", .enhanceResolution: "enhance-resolution",
        ]
        for (kind, raw) in expected { #expect(kind.rawValue == raw) }
        #expect(Set(TutorialAction.Kind.allCases.map(\.rawValue)).count == TutorialAction.Kind.allCases.count)
    }

    @Test func everyStepActionRoundTripsThroughRawValues() {
        for guide in TutorialGuide.allCases {
            for step in guide.steps {
                let action = step.action
                let kind = TutorialAction.Kind(rawValue: action.kind.rawValue)
                #expect(kind == action.kind, "\(guide) \(action.id)")
                // The id is the kind's raw value, then the value after the first colon (crop values contain one).
                let parts = action.id.split(separator: ":", maxSplits: 1).map(String.init)
                let parsed = TutorialAction(TutorialAction.Kind(rawValue: parts[0])!, parts.count > 1 ? parts[1] : nil)
                #expect(parsed == action, "\(guide) \(action.id)")
            }
        }
    }

    @Test func indexAdvancesOnlyOnTheMatchingEvent() {
        for guide in TutorialGuide.allCases {
            let steps = guide.steps
            for (index, step) in steps.enumerated() {
                #expect(guide.index(after: index, event: step.action) == index + 1, "\(guide) \(step.action.id)")
                for other in steps where other.action != step.action {
                    #expect(guide.index(after: index, event: other.action) == index, "\(guide) \(other.action.id)")
                }
            }
            #expect(guide.index(after: steps.count, event: steps[0].action) == steps.count)
        }
        // A count-valued step matches only its own count.
        let batch = TutorialGuide.batch
        #expect(batch.index(after: 1, event: .init(.select, "2")) == 2)
        #expect(batch.index(after: 1, event: .init(.select, "1")) == 1)
        #expect(batch.index(after: 1, event: .init(.select, "3")) == 1)
        #expect(batch.index(after: 1, event: .init(.select)) == 1)
        #expect(TutorialGuide.unify.index(after: 1, event: .init(.reelAdd, "2")) == 1)
    }

    @Test func countValuedStepsNameAsManySamplesAsTheyCount() {
        var counted = 0
        for guide in TutorialGuide.allCases {
            for step in guide.steps where [.select, .reelAdd].contains(step.action.kind) {
                counted += 1
                let count = step.action.value.flatMap(Int.init)
                #expect(count != nil && count == step.samples.count, "\(guide) \(step.action.id)")
                #expect(Set(step.samples).count == step.samples.count)
            }
        }
        #expect(counted == 3)
        #expect(TutorialGuide.batch.steps[1].action == .init(.select, "2"))
        #expect(TutorialGuide.batch.steps[1].samples == ["Lavender-Rec709", "Pacific-Arena-Cove-Stereo"])
        #expect(TutorialGuide.workflows.steps[9].action == .init(.select, "2"))
        #expect(TutorialGuide.workflows.steps[9].samples == ["Lavender-Stereo-Demo", "Pacific-Arena-Cove-Stereo"])
        #expect(TutorialGuide.unify.steps[1].action == .init(.reelAdd, "3"))
        #expect(TutorialGuide.unify.steps[1].samples == ["Sony-RX100V-Flower", "Lavender-Rec709", "Pacific-Arena-Cove-Stereo"])
    }

    @Test func samplesNameBundledExamples() {
        for guide in TutorialGuide.allCases {
            for step in guide.steps {
                for name in step.samples {
                    #expect(Self.bundledExamples.contains(name), "\(guide) \(step.action.id) \(name)")
                }
            }
        }
        #expect(TutorialGuide.workflows.steps[1].samples == ["Lavender-Rec709"])
        // The repository's sample folder holds each named example.
        let extra = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Samples/Extra")
        if let files = try? FileManager.default.contentsOfDirectory(atPath: extra.path) {
            let names = Set(files.map { ($0 as NSString).deletingPathExtension })
            #expect(Self.bundledExamples.isSubset(of: names))
        }
    }

    @Test func checkIntegrityPassesForAllGuidesAndFlagsInvalidSteps() {
        #expect(TutorialGuide.checkIntegrity().isEmpty)
        #expect(TutorialGuide.checkIntegrity(guides: [.smartMasks, .depth, .objectTracking]).isEmpty)

        let badSteps: [TutorialStep] = [
            .init(.init(.tab, "nonexistent-tab"), on: "bad-page", samples: [""], "", ""),
            .init(.init(.preset, "no-such-preset"), on: "export", "Bad preset", "Detail"),
        ]
        let problems = TutorialGuide.checkGuideIntegrity(
            guideID: "broken",
            title: "",
            subtitle: "Sub",
            recap: "Recap",
            steps: badSteps
        )
        #expect(!problems.isEmpty)
        #expect(problems.contains { $0.step == nil && $0.message.contains("title") })
        #expect(problems.contains { $0.step == 1 && $0.message.contains("requiredPage") })
        #expect(problems.contains { $0.step == 1 && $0.message.contains("Invalid tab page") })
        #expect(problems.contains { $0.step == 2 && $0.message.contains("Unknown export preset") })
    }

    @Test func verifyHandlesExactSkippedAndUnknownEvents() throws {
        for guide in [TutorialGuide.smartMasks, .depth, .objectTracking, .video] {
            let exact = try guide.verify(events: guide.steps.map(\.action.id))
            #expect(exact.guide == guide.rawValue)
            #expect(exact.complete)
            #expect(exact.completedSteps == guide.steps.count)
            #expect(exact.skippedSteps == 0)
            #expect(exact.ignoredEvents == 0)
            #expect(exact.nextStepIndex == nil)
        }

        var smartMaskEvents = TutorialGuide.smartMasks.steps.map(\.action.id)
        smartMaskEvents[4] = TutorialGuide.skippedEventToken
        smartMaskEvents[5] = "skip"
        let withSkips = try TutorialGuide.smartMasks.verify(events: smartMaskEvents)
        #expect(withSkips.complete)
        #expect(withSkips.completedSteps == TutorialGuide.smartMasks.steps.count)
        #expect(withSkips.skippedSteps == 2)
        #expect(withSkips.ignoredEvents == 0)
        #expect(withSkips.nextStepIndex == nil)

        var objectTrackingEvents = TutorialGuide.objectTracking.steps.map(\.action.id)
        objectTrackingEvents[6] = TutorialGuide.skippedEventToken
        let objectWithSkip = try TutorialGuide.objectTracking.verify(events: objectTrackingEvents)
        #expect(objectWithSkip.complete)
        #expect(objectWithSkip.completedSteps == TutorialGuide.objectTracking.steps.count)
        #expect(objectWithSkip.skippedSteps == 1)
        #expect(objectWithSkip.ignoredEvents == 0)
        #expect(objectWithSkip.nextStepIndex == nil)

        let partial = try TutorialGuide.depth.verify(events: ["tab:media", "skipped", "tab:picture"])
        #expect(!partial.complete)
        #expect(partial.completedSteps == 3)
        #expect(partial.skippedSteps == 1)
        #expect(partial.nextStepIndex == 3)

        #expect(throws: Error.self) {
            _ = try TutorialGuide.depth.verify(events: ["tab:media", "not-a-real-event"])
        }
    }

    @Test func paletteEntriesExposeGroupsDurationsKeywordsAndResumeEntry() {
        let entries = PaletteIndex.tutorialEntries()
        #expect(entries.count == TutorialGuide.allCases.count)
        let smartMasksEntry = entries.first { $0.id == "tutorial:smart-masks" }
        let depthEntry = entries.first { $0.id == "tutorial:depth" }
        let objectTrackingEntry = entries.first { $0.id == "tutorial:objectTracking" }
        #expect(smartMasksEntry?.subtitle == "Fix Part of a Picture · ~2 min · 11 steps")
        #expect(depthEntry?.subtitle == "Fix Part of a Picture · ~2 min · 10 steps")
        #expect(objectTrackingEntry?.subtitle == "Fix Part of a Picture · ~3 min · 12 steps")

        let index = PaletteIndex(entries: entries)
        #expect(index.search("smart mask").contains { $0.id == "tutorial:smart-masks" })
        #expect(index.search("subject").contains { $0.id == "tutorial:smart-masks" })
        #expect(index.search("bokeh").contains { $0.id == "tutorial:depth" })
        #expect(index.search("haze").contains { $0.id == "tutorial:depth" })
        #expect(index.search("object").contains { $0.id == "tutorial:objectTracking" })

        let resume = PaletteIndex.resumeTutorialEntry(guide: .video, stepIndex: 3)
        #expect(resume.id == "tutorial:resume:video")
        #expect(resume.kind == .tutorial)
        #expect(resume.title == "Resume: Edit a Video, step 4")
        #expect(resume.subtitle == "Resume Tutorial")
    }
}

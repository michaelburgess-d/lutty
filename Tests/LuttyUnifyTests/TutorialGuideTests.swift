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

    @Test func allGuidesSatisfyStructuralInvariants() {
        let guides = TutorialGuide.allCases
        #expect(!guides.isEmpty)

        // Unique IDs and titles.
        #expect(Set(guides.map(\.rawValue)).count == guides.count)
        #expect(Set(guides.map(\.title)).count == guides.count)

        let validGroups = Set(TutorialGroup.allCases)
        for guide in guides {
            #expect(!guide.rawValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(guide)")
            #expect(!guide.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(guide)")
            #expect(!guide.subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(guide)")
            #expect(!guide.recap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(guide)")
            #expect(!guide.symbol.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(guide)")
            #expect(!guide.steps.isEmpty, "\(guide)")
            #expect(validGroups.contains(guide.group), "\(guide)")
            #expect(guide.estimatedMinutes > 0 && guide.estimatedMinutes <= 10, "\(guide)")
            #expect(guide.durationAndStepLabel == "~\(guide.estimatedMinutes) min · \(guide.steps.count) steps", "\(guide)")
            for step in guide.steps {
                #expect(!step.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(guide) \(step.action.id)")
                #expect(!step.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(guide) \(step.action.id)")
            }
        }
    }

    @Test func tutorialGroupsMatchCaseInsensitivelyAndCurriculumChainCoversAllGuides() {
        let groups = TutorialGroup.allCases
        #expect(!groups.isEmpty)
        #expect(Set(groups.map(\.rawValue)).count == groups.count)
        for group in groups {
            #expect(!group.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(TutorialGroup.matching(group.rawValue) == group)
            #expect(TutorialGroup.matching(group.title) == group)
            #expect(TutorialGroup.matching(group.title.uppercased()) == group)
            #expect(TutorialGroup.matching(group.rawValue.replacingOccurrences(of: "-", with: " ")) == group)
        }
        #expect(TutorialGroup.matching("   ") == nil)
        #expect(TutorialGroup.matching("nonexistent-group") == nil)

        // Acyclic nextSuggested chain starting from `.video` visits every guide exactly once.
        var chain: [TutorialGuide] = []
        var cursor: TutorialGuide? = .video
        while let current = cursor {
            chain.append(current)
            cursor = current.nextSuggested
            #expect(chain.count <= TutorialGuide.allCases.count, "Cycle detected in nextSuggested")
        }
        #expect(chain.count == TutorialGuide.allCases.count)
        #expect(Set(chain) == Set(TutorialGuide.allCases))
    }

    @Test func everyStepActionRoundTripsThroughRawValues() {
        #expect(Set(TutorialAction.Kind.allCases.map(\.rawValue)).count == TutorialAction.Kind.allCases.count)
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

    @Test func countValuedStepsAndSamplesReferenceValidBundledExamples() {
        var counted = 0
        for guide in TutorialGuide.allCases {
            for step in guide.steps {
                for name in step.samples {
                    #expect(Self.bundledExamples.contains(name), "\(guide) \(step.action.id) \(name)")
                }
                if [.select, .reelAdd].contains(step.action.kind) {
                    counted += 1
                    let count = step.action.value.flatMap(Int.init)
                    #expect(count != nil && count == step.samples.count, "\(guide) \(step.action.id)")
                    #expect(Set(step.samples).count == step.samples.count)
                }
            }
        }
        #expect(counted >= 3)

        // The repository's sample folder holds each named example when present.
        let extra = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Samples/Extra")
        if let files = try? FileManager.default.contentsOfDirectory(atPath: extra.path) {
            let names = Set(files.map { ($0 as NSString).deletingPathExtension })
            #expect(Self.bundledExamples.isSubset(of: names))
        }
    }

    /// Steps name controls by their label, so a renamed or removed one must not linger in the text.
    @Test func stepsDoNotNameControlsThatAreGone() {
        let gone = ["Output Settings", "Frame Processing", "Export which files", "Quick Export", "Export Video…"]
        for guide in TutorialGuide.allCases {
            for text in guide.steps.map(\.detail) + [guide.recap] {
                #expect(!gone.contains(where: text.contains), "\(guide): \(text)")
            }
        }
    }

    @Test func checkIntegrityPassesForAllGuidesAndFlagsInvalidSteps() {
        #expect(TutorialGuide.checkIntegrity().isEmpty)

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

    @Test func verifyHandlesExactSkippedPartialAndUnknownEvents() throws {
        for guide in TutorialGuide.allCases {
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

        let partial = try TutorialGuide.depth.verify(events: ["tab:media", "skipped", "tab:touchup"])
        #expect(!partial.complete)
        #expect(partial.completedSteps == 3)
        #expect(partial.skippedSteps == 1)
        #expect(partial.nextStepIndex == 3)

        #expect(throws: Error.self) {
            _ = try TutorialGuide.depth.verify(events: ["tab:media", "not-a-real-event"])
        }
    }

    @Test func paletteEntriesExposeAllGuidesKeywordsAndResumeEntry() {
        let entries = PaletteIndex.tutorialEntries()
        #expect(entries.count == TutorialGuide.allCases.count)
        for guide in TutorialGuide.allCases {
            let entry = entries.first { $0.id == "tutorial:\(guide.rawValue)" }
            #expect(entry != nil, "Missing palette entry for \(guide.rawValue)")
            #expect(entry?.subtitle == "\(guide.group.title) · \(guide.durationAndStepLabel)")
        }

        let index = PaletteIndex(entries: entries)
        #expect(index.search("smart mask").contains { $0.id == "tutorial:smart-masks" })
        #expect(index.search("bokeh").contains { $0.id == "tutorial:depth" })
        #expect(index.search("object").contains { $0.id == "tutorial:objectTracking" })

        let resume = PaletteIndex.resumeTutorialEntry(guide: .video, stepIndex: 3)
        #expect(resume.id == "tutorial:resume:video")
        #expect(resume.kind == .tutorial)
        #expect(resume.title.contains(TutorialGuide.video.title) && resume.title.contains("4"))
        #expect(!(resume.subtitle ?? "").isEmpty)
    }

    // MARK: STYLES & TOUCHUP tutorials

    @Test func stylesAndTouchUpGuidesVerifyAndStayListedInHelp() throws {
        let expected: [(TutorialGuide, String, TutorialGroup, [String])] = [
            (.touchUp, "touch-up", .fixPart, [
                "tab:media", "example:photo", "tab:touchup", "start-retouch", "retouch-heal", "section-compare",
                "tab:export", "preset:instagram-feed", "export-scope", "export",
            ]),
            (.localBrush, "local-brush", .fixPart, [
                "tab:media", "example:photo", "tab:looks", "add-brush-mask", "brush-stroke", "local-adjust",
                "tab:export", "preset:instagram-feed", "export-scope", "export",
            ]),
            (.stackLooks, "stack-looks", .photos, [
                "tab:media", "example:photo", "tab:looks", "style:warm", "stack-look:rich-contrast", "look-strength",
                "tab:export", "preset:instagram-feed", "export-scope", "export",
            ]),
        ]
        for (guide, id, group, actionIDs) in expected {
            #expect(guide.rawValue == id)
            #expect(guide.group == group)
            #expect(TutorialGuide(rawValue: id) == guide)
            #expect(TutorialGuide.checkIntegrity(guides: [guide]).isEmpty, "\(guide)")
            #expect(guide.steps.map(\.action.id) == actionIDs, "\(guide)")
            #expect((4...11).contains(guide.steps.count), "\(guide)")
            #expect(guide.steps[1].samples == ["Sony-RX100V-Flower"], "\(guide)")
            #expect(guide.steps.last?.action.kind == .export, "\(guide)")

            let verified = try guide.verify(events: actionIDs)
            #expect(verified.complete && verified.ignoredEvents == 0, "\(guide)")
            // Out-of-order events are ignored rather than advancing the guide.
            let shuffled = try guide.verify(events: [actionIDs[4], actionIDs[0]])
            #expect(shuffled.completedSteps == 1 && shuffled.ignoredEvents == 1, "\(guide)")

            let entry = PaletteIndex.tutorialEntries(guides: [guide]).first
            #expect(entry?.id == "tutorial:\(id)")
        }

        // TouchUp is a page of its own: its steps validate against the known page names.
        #expect(TutorialGuide.knownPageNames.contains("touchup"))
        #expect(TutorialGuide.touchUp.steps.contains { $0.requiredPage == "touchup" })

        // `stack-look` carries a stock look; an unknown one is flagged.
        let badStack: [TutorialStep] = [.init(.init(.stackLook, "no-such-look"), on: "looks", "Stack", "Detail")]
        let problems = TutorialGuide.checkGuideIntegrity(
            guideID: "bad-stack", title: "T", subtitle: "S", recap: "R", steps: badStack
        )
        #expect(problems.contains { $0.step == 1 && $0.message.contains("Unknown stock look") })

        let index = PaletteIndex(entries: PaletteIndex.tutorialEntries())
        #expect(index.search("retouch").contains { $0.id == "tutorial:touch-up" })
        #expect(index.search("brush mask").contains { $0.id == "tutorial:local-brush" })
        #expect(index.search("stack looks").contains { $0.id == "tutorial:stack-looks" })
    }
}

// VIDEO, AUDIO & TEXT tutorials
extension TutorialGuideTests {
    private static let videoAudioTextGuides: [TutorialGuide] = [.audioCleanup, .addTitle, .videoFX]

    @Test func videoAudioTextGuidesAreIntactAndVerifyFromTheirActionIDs() throws {
        #expect(TutorialGuide.checkIntegrity(guides: Self.videoAudioTextGuides).isEmpty)
        #expect(Self.videoAudioTextGuides.map(\.rawValue) == ["audio-cleanup", "add-title", "video-fx"])
        for guide in Self.videoAudioTextGuides {
            #expect(guide.group == .video, "\(guide)")
            #expect((4...11).contains(guide.steps.count), "\(guide)")
            #expect(guide.steps.first?.action == TutorialAction(.tab, "media"), "\(guide)")
            #expect(guide.steps.last?.action == TutorialAction(.export), "\(guide)")
            #expect(TutorialGuide.guides(in: .video).contains(guide), "\(guide) must be listed in Help › Tutorials")
            let result = try guide.verify(events: guide.steps.map(\.action.id))
            #expect(result.complete && result.ignoredEvents == 0 && result.skippedSteps == 0, "\(guide)")
        }

        #expect(TutorialGuide.audioCleanup.steps.map(\.action.id) == [
            "tab:media", "example:video", "tab:audio", "audio-denoise", "audio-rumble", "audio-normalize",
            "tab:export", "preset:whatsapp-480p", "export-scope", "export",
        ])
        #expect(TutorialGuide.audioCleanup.steps[1].samples == ["Pacific-Arena-Cove-Stereo"])
        #expect(TutorialGuide.addTitle.steps.map(\.action.id) == [
            "tab:media", "example:video", "tab:text", "add-text:opening-title", "edit-text", "move-text",
            "text-timing", "tab:export", "preset:whatsapp-480p", "export-scope", "export",
        ])
        #expect(TutorialGuide.videoFX.steps.map(\.action.id) == [
            "tab:media", "example:video", "tab:video-effects", "add-video-fx:lightLeak", "video-fx-intensity",
            "tab:export", "preset:whatsapp-480p", "export-scope", "export",
        ])

        // Steps advance strictly in order: an out-of-order Normalise is ignored until Denoise and Rumble are done.
        let partial = try TutorialGuide.audioCleanup.verify(events: ["tab:media", "example:video", "tab:audio", "audio-normalize"])
        #expect(!partial.complete && partial.completedSteps == 3 && partial.ignoredEvents == 1 && partial.nextStepIndex == 3)
        // A different preset or effect does not complete a valued step.
        #expect(TutorialGuide.addTitle.index(after: 3, event: .init(.addText, TextPreset.lowerThird.rawValue)) == 3)
        #expect(TutorialGuide.videoFX.index(after: 3, event: .init(.addVideoFX, VideoFXKind.glitch.rawValue)) == 3)
    }

    @Test func videoAudioTextIntegrityFlagsUnknownTextPresetsAndVideoFX() {
        let problems = TutorialGuide.checkGuideIntegrity(
            guideID: "broken-video",
            title: "Title",
            subtitle: "Sub",
            recap: "Recap",
            steps: [
                .init(.init(.addText, "no-such-preset"), on: "text", "Bad preset", "Detail"),
                .init(.init(.addVideoFX), on: "video-effects", "Missing effect", "Detail"),
                .init(.init(.audioDenoise), on: "audio", "Denoise", "Detail"),
            ]
        )
        #expect(problems.count == 2)
        #expect(problems.contains { $0.step == 1 && $0.message.contains("Unknown text preset") })
        #expect(problems.contains { $0.step == 2 && $0.message.contains("Unknown video FX") })
    }

    @Test func videoAudioTextGuidesAreFoundInThePalette() {
        let index = PaletteIndex(entries: PaletteIndex.tutorialEntries())
        #expect(index.search("denoise").contains { $0.id == "tutorial:audio-cleanup" })
        #expect(index.search("lower third").contains { $0.id == "tutorial:add-title" })
        #expect(index.search("light leak").contains { $0.id == "tutorial:video-fx" })
    }
}

// MEDIA, PROJECTS & EXPORT tutorials
extension TutorialGuideTests {
    private static let mediaProjectsExportGuides: [(TutorialGuide, String, TutorialGroup, [String])] = [
        (.projects, "projects", .startHere, [
            "close-project", "new-project", "example:photo", "tab:looks", "style:rich-contrast", "save-project",
            "close-project", "open-project",
        ]),
        (.copyEdits, "copy-edits", .manyFiles, [
            "tab:media", "example:video", "tab:looks", "style:warm", "tab:media", "copy-edits", "select:3",
            "paste-edits",
        ]),
        (.findSimilar, "find-similar", .manyFiles, ["tab:media", "example:video", "find-similar", "clear-similar"]),
        (.enhance, "enhance", .photos, [
            "tab:media", "example:photo", "enhance", "enhance-result", "tab:export", "preset:instagram-feed",
            "export-scope", "export",
        ]),
        (.exportSets, "export-sets", .video, [
            "tab:media", "example:video", "tab:export", "export-sets", "export-scope", "export",
        ]),
    ]

    @Test func mediaProjectsExportGuidesAreIntactListedAndVerify() throws {
        let guides = Self.mediaProjectsExportGuides.map(\.0)
        #expect(TutorialGuide.checkIntegrity(guides: guides).isEmpty)
        for (guide, id, group, actionIDs) in Self.mediaProjectsExportGuides {
            #expect(guide.rawValue == id)
            #expect(TutorialGuide(rawValue: id) == guide)
            #expect(guide.group == group, "\(guide)")
            #expect(TutorialGuide.guides(in: group).contains(guide), "\(guide) must be listed in Help › Tutorials")
            #expect((4...11).contains(guide.steps.count), "\(guide)")
            #expect(guide.steps.map(\.action.id) == actionIDs, "\(guide)")
            let verified = try guide.verify(events: actionIDs)
            #expect(verified.complete && verified.ignoredEvents == 0 && verified.skippedSteps == 0, "\(guide)")
            // An out-of-order final action is ignored rather than finishing the guide.
            let early = try guide.verify(events: [actionIDs[0], actionIDs[actionIDs.count - 1]])
            #expect(!early.complete && early.completedSteps == 1 && early.ignoredEvents == 1, "\(guide)")
            #expect(PaletteIndex.tutorialEntries(guides: [guide]).first?.id == "tutorial:\(id)")
        }

        // The Project Hub tour closes twice; each close advances one step, so saving is still required.
        let projects = try TutorialGuide.projects.verify(events: ["close-project", "close-project", "new-project"])
        #expect(projects.completedSteps == 2 && projects.ignoredEvents == 1 && projects.nextStepIndex == 2)
        // Pasting needs the source and both other clips selected first.
        #expect(TutorialGuide.copyEdits.index(after: 6, event: .init(.select, "2")) == 6)
        #expect(TutorialGuide.copyEdits.steps[6].samples
            == ["Lavender-Rec709", "Lavender-Stereo-Demo", "Pacific-Arena-Cove-Stereo"])
        // Find Similar names the other samples, so they are in the library to be ranked.
        #expect(TutorialGuide.findSimilar.steps[2].samples.count == 4)
        #expect(!TutorialGuide.findSimilar.steps[2].samples.contains("Lavender-Rec709"))

        // Action IDs stay unique across every guide's kinds.
        let kinds = TutorialAction.Kind.allCases.map(\.rawValue)
        #expect(Set(kinds).count == kinds.count)
    }

    @Test func mediaProjectsExportGuidesAreFoundInThePalette() {
        let index = PaletteIndex(entries: PaletteIndex.tutorialEntries())
        #expect(index.search("luttyproj").contains { $0.id == "tutorial:projects" })
        #expect(index.search("paste edits").contains { $0.id == "tutorial:copy-edits" })
        #expect(index.search("find similar").contains { $0.id == "tutorial:find-similar" })
        #expect(index.search("enhance").contains { $0.id == "tutorial:enhance" })
        #expect(index.search("export set").contains { $0.id == "tutorial:export-sets" })
    }
}

// VIDEO tutorials (round 2)
extension TutorialGuideTests {
    private static let videoRound2Guides: [(TutorialGuide, String, [String])] = [
        (.transitions, "transitions", [
            "tab:media", "example:video", "tab:video", "split", "add-transition:dissolve", "transition-duration",
            "tab:export", "preset:whatsapp-480p", "export-scope", "export",
        ]),
        (.clipMotion, "clip-motion", [
            "tab:media", "example:video", "tab:video-effects", "clip-motion-preset:kenBurnsIn", "clip-motion-keyframe",
            "tab:export", "preset:whatsapp-480p", "export-scope", "export",
        ]),
        (.moments, "moments", [
            "tab:media", "example:video", "tab:video", "add-moment", "keep-only-moments",
            "tab:export", "preset:whatsapp-480p", "export-scope", "export",
        ]),
    ]

    @Test func videoRound2GuidesAreIntactListedInHelpAndVerify() throws {
        #expect(TutorialGuide.checkIntegrity(guides: Self.videoRound2Guides.map(\.0)).isEmpty)
        #expect(TutorialGuide.knownPageNames.contains("video"))
        for (guide, id, actionIDs) in Self.videoRound2Guides {
            #expect(guide.rawValue == id)
            #expect(TutorialGuide(rawValue: id) == guide)
            #expect(guide.group == .video, "\(guide)")
            #expect(TutorialGuide.guides(in: .video).contains(guide), "\(guide) must be listed in Help › Tutorials")
            #expect((4...11).contains(guide.steps.count), "\(guide)")
            #expect(guide.steps.map(\.action.id) == actionIDs, "\(guide)")
            let verified = try guide.verify(events: actionIDs)
            #expect(verified.complete && verified.ignoredEvents == 0 && verified.skippedSteps == 0, "\(guide)")
            // An out-of-order final action is ignored rather than finishing the guide.
            let early = try guide.verify(events: [actionIDs[0], actionIDs[actionIDs.count - 1]])
            #expect(!early.complete && early.completedSteps == 1 && early.ignoredEvents == 1, "\(guide)")
            #expect(PaletteIndex.tutorialEntries(guides: [guide]).first?.id == "tutorial:\(id)")
        }
        #expect(TutorialGuide.transitions.steps[1].samples == ["Lavender-Rec709"])
        #expect(TutorialGuide.moments.steps[1].samples == ["Pacific-Arena-Cove-Stereo"])

        // A transition needs a cut first, and a different style does not complete the Cross Dissolve step.
        let early = try TutorialGuide.transitions.verify(events: ["tab:media", "example:video", "tab:video", "add-transition:dissolve"])
        #expect(early.completedSteps == 3 && early.ignoredEvents == 1 && early.nextStepIndex == 3)
        #expect(TutorialGuide.transitions.index(after: 4, event: .init(.addTransition, TimelineTransitionKind.wipe.rawValue)) == 4)
        #expect(TutorialGuide.clipMotion.index(after: 3, event: .init(.clipMotionPreset, ClipMotionPreset.driftLeft.rawValue)) == 3)
        // Keep Only Moments needs a moment first.
        #expect(TutorialGuide.moments.index(after: 3, event: .init(.keepOnlyMoments)) == 3)

        // The round-2 video guides sit in the curriculum after the effects they build on.
        #expect(TutorialGuide.videoFX.nextSuggested == .clipMotion)
        #expect(TutorialGuide.clipMotion.nextSuggested == .stabilise)
        #expect(TutorialGuide.speed.nextSuggested == .transitions)
        #expect(TutorialGuide.transitions.nextSuggested == .moments)
        #expect(TutorialGuide.moments.nextSuggested == .frameFX)
    }

    @Test func videoRound2IntegrityFlagsUnknownTransitionsAndUnusablePresets() {
        let problems = TutorialGuide.checkGuideIntegrity(
            guideID: "broken-video-2",
            title: "Title",
            subtitle: "Sub",
            recap: "Recap",
            steps: [
                .init(.init(.addTransition, "no-such-transition"), on: "video", "Bad transition", "Detail"),
                .init(.init(.clipMotionPreset, ClipMotionPreset.followSubject.rawValue), on: "video-effects", "Needs tracking", "Detail"),
                .init(.init(.clipMotionPreset, ClipMotionPreset.none.rawValue), on: "video-effects", "Removes motion", "Detail"),
                .init(.init(.addMoment), on: "video", "Moment", "Detail"),
            ]
        )
        #expect(problems.count == 3)
        #expect(problems.contains { $0.step == 1 && $0.message.contains("Unknown transition") })
        #expect(problems.contains { $0.step == 2 && $0.message.contains("Unknown clip motion preset") })
        #expect(problems.contains { $0.step == 3 && $0.message.contains("Unknown clip motion preset") })
    }

    @Test func videoRound2GuidesAreFoundInThePalette() {
        let index = PaletteIndex(entries: PaletteIndex.tutorialEntries())
        #expect(index.search("cross dissolve").contains { $0.id == "tutorial:transitions" })
        #expect(index.search("ken burns").contains { $0.id == "tutorial:clip-motion" })
        #expect(index.search("keep only moments").contains { $0.id == "tutorial:moments" })
    }
}

// PICTURE tutorials (round 2)
extension TutorialGuideTests {
    private static let pictureGuides: [(TutorialGuide, String, [String])] = [
        (.adjustPhoto, "adjust-photo", [
            "tab:media", "example:photo", "tab:looks", "auto-adjust", "adjust-light", "adjust-colour", "section-compare",
            "tab:export", "preset:instagram-feed", "export-scope", "export",
        ]),
        (.customStyle, "custom-style", [
            "tab:media", "example:photo", "tab:looks", "adjust-colour", "save-custom-style", "tab:media",
            "example:video", "tab:looks", "apply-custom-style",
        ]),
        (.straightenLens, "straighten-lens", [
            "tab:media", "example:photo", "tab:picture", "straighten", "perspective", "lens-correction",
            "section-compare", "tab:export", "preset:instagram-feed", "export-scope", "export",
        ]),
    ]

    @Test func pictureGuidesAreIntactListedInPhotosAndVerify() throws {
        let guides = Self.pictureGuides.map(\.0)
        #expect(TutorialGuide.checkIntegrity(guides: guides).isEmpty)
        for (guide, id, actionIDs) in Self.pictureGuides {
            #expect(guide.rawValue == id)
            #expect(TutorialGuide(rawValue: id) == guide)
            #expect(guide.group == .photos, "\(guide)")
            #expect(TutorialGuide.guides(in: .photos).contains(guide), "\(guide) must be listed in Help › Tutorials")
            #expect((4...11).contains(guide.steps.count), "\(guide)")
            #expect(guide.steps.map(\.action.id) == actionIDs, "\(guide)")
            #expect(guide.steps[1].samples == ["Sony-RX100V-Flower"], "\(guide)")
            let verified = try guide.verify(events: actionIDs)
            #expect(verified.complete && verified.ignoredEvents == 0 && verified.skippedSteps == 0, "\(guide)")
            // An out-of-order final action is ignored rather than finishing the guide.
            let early = try guide.verify(events: [actionIDs[0], actionIDs[actionIDs.count - 1]])
            #expect(!early.complete && early.completedSteps == 1 && early.ignoredEvents == 1, "\(guide)")
            #expect(PaletteIndex.tutorialEntries(guides: [guide]).first?.id == "tutorial:\(id)")
        }

        // Fine-tuning waits for Auto Adjust: a Light change before it is ignored.
        let adjust = try TutorialGuide.adjustPhoto.verify(events: ["tab:media", "example:photo", "tab:looks", "adjust-light", "auto-adjust"])
        #expect(adjust.completedSteps == 4 && adjust.ignoredEvents == 1 && adjust.nextStepIndex == 4)
        // The Frame steps run on Styles › Frame, whose automation page name is `picture`.
        #expect(TutorialGuide.straightenLens.steps[3...6].allSatisfy { $0.requiredPage == "picture" })
        // The custom style is applied to a second file: the video sample becomes the source.
        #expect(TutorialGuide.customStyle.steps[6].samples == ["Lavender-Rec709"])
        // The chain runs Enhance → Adjust → Custom Style → Straighten → Stack Looks.
        #expect(TutorialGuide.enhance.nextSuggested == .adjustPhoto)
        #expect(TutorialGuide.adjustPhoto.nextSuggested == .customStyle)
        #expect(TutorialGuide.customStyle.nextSuggested == .straightenLens)
        #expect(TutorialGuide.straightenLens.nextSuggested == .stackLooks)
    }

    @Test func pictureGuidesAreFoundInThePalette() {
        let index = PaletteIndex(entries: PaletteIndex.tutorialEntries())
        #expect(index.search("auto adjust").contains { $0.id == "tutorial:adjust-photo" })
        #expect(index.search("custom style").contains { $0.id == "tutorial:custom-style" })
        #expect(index.search("perspective").contains { $0.id == "tutorial:straighten-lens" })
        #expect(index.search("horizon").contains { $0.id == "tutorial:straighten-lens" })
    }
}

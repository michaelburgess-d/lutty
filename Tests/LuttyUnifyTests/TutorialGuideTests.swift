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

        let partial = try TutorialGuide.depth.verify(events: ["tab:media", "skipped", "tab:picture"])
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
}

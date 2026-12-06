import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TutorialGuideTests {
    /// The bundled examples the tutorials may name (Plans/55, Help tutorials).
    private static let bundledExamples: Set<String> = [
        "Lavender-Rec709", "Lavender-SLog3-Cine-Derived", "Lavender-Stereo-Demo", "Pacific-Arena-Cove-Stereo",
        "Sony-RX100V-Flower",
    ]

    @Test func guidesKeepTheHelpOrderAndIds() {
        #expect(TutorialGuide.allCases.map(\.rawValue) == ["video", "photo", "batch", "workflows", "unify", "cull", "shot-match", "stabilise", "speed"])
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
        for guide in TutorialGuide.allCases {
            #expect(!guide.steps.isEmpty && !guide.recap.isEmpty && !guide.symbol.isEmpty, "\(guide)")
        }
        #expect(Set(TutorialGuide.allCases.map(\.title)).count == TutorialGuide.allCases.count)
    }

    @Test func newGuidesFollowTheContractSteps() {
        #expect(TutorialGuide.video.steps.count == 14 && TutorialGuide.photo.steps.count == 11)
        #expect(TutorialGuide.batch.steps.map(\.action.id) == [
            "tab:batch", "select:2", "apply-kind:Enhance", "apply", "batch-preset:whatsapp-480p", "batch-export",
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
}

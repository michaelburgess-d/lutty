import Foundation
import LuttyCore
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct PaletteIndexTests {
    @Test func ranksExactTitleThenPrefixThenWordStartsThenSubsequence() {
        let index = PaletteIndex(entries: [
            entry("fuzzy", "A Complete Timeline Adjustment"),
            entry("initials", "Make This My Auto"),
            entry("word", "Find MTA"),
            entry("prefix", "MTA Tools"),
            entry("exact", "MTA"),
        ])
        let usage = ["fuzzy": PaletteIndex.Usage(lastUsed: Date(timeIntervalSince1970: 100), count: 50)]

        #expect(index.search("mta", usage: usage).map(\.id) == ["exact", "prefix", "word", "initials", "fuzzy"])
        #expect(index.search("this my").map(\.id) == ["initials"])
    }

    @Test func foldsCaseAndDiacriticsAndCollapsesWhitespace() {
        let index = PaletteIndex(entries: [
            entry("style", "Crème\tBrûlée"),
            entry("keyword", "Paint", keywords: ["École", "👩🏽‍🎨"]),
            entry("word", "Picture — Auto Frame"),
        ])

        #expect(index.search("\n CRE\u{0300}ME  BRULEE \t").map(\.id) == ["style"])
        #expect(index.search("ECOLE").map(\.id) == ["keyword"])
        #expect(index.search("👩🏽‍🎨").map(\.id) == ["keyword"])
        #expect(index.search("auto fr").map(\.id) == ["word"])
        #expect(index.search("🧪").isEmpty)
    }

    @Test func usesTheBestKeywordMatchWithoutJoiningSeparateKeywords() {
        let index = PaletteIndex(entries: [
            entry("fuzzy", "Catalog", keywords: ["a curated tour"]),
            entry("keyword", "Section", keywords: ["Remove Range", "Trim Clips"]),
            entry("split", "Section", keywords: ["Timeline", "Render"]),
            entry("title", "Trim Video"),
        ])

        #expect(index.search("trim").map(\.id) == ["title", "keyword"])
        #expect(index.search("range").map(\.id) == ["keyword"])
        #expect(index.search("crtd").map(\.id) == ["fuzzy"])
        #expect(index.search("timeline render").isEmpty)
    }

    @Test func breaksTiesByRecencyThenCountThenTitleThenID() {
        let index = PaletteIndex(entries: [
            entry("b", "Warm Amber"),
            entry("z", "Warm Blue"),
            entry("a", "Warm Amber"),
            entry("frequent", "Warm Film"),
            entry("older", "Warm Paper"),
            entry("also-recent", "Warm Grain"),
            entry("recent", "Warm Gold"),
        ])
        let recent = Date(timeIntervalSince1970: 200)
        let usage: [String: PaletteIndex.Usage] = [
            "recent": .init(lastUsed: recent, count: 2),
            "also-recent": .init(lastUsed: recent, count: 1),
            "older": .init(lastUsed: Date(timeIntervalSince1970: 100), count: 100),
            "frequent": .init(count: 200),
        ]
        let expected = ["recent", "also-recent", "older", "frequent", "a", "b", "z"]

        #expect(index.search("warm", usage: usage).map(\.id) == expected)
        #expect(index.search("\t \n", usage: usage).map(\.id) == expected)
        #expect(index.search("", usage: usage, limit: 2).map(\.id) == Array(expected.prefix(2)))
        #expect(index.search("warm", limit: 0).isEmpty)
        #expect(index.search("", limit: Int.min).isEmpty)
    }

    @Test func keepsTheFirstDuplicateID() {
        let first = entry("style:café", "Warm")
        let duplicate = entry("style:cafe\u{0301}", "Cool")
        let index = PaletteIndex(entries: [first, duplicate, first])

        #expect(index.search("") == [first])
        #expect(index.search("cool").isEmpty)
    }

    @Test func boundsNormalizationOfLongUnicodeTextWithoutPromotingAPrefixToExact() {
        let query = String(repeating: "é", count: 512)
        let longTitle = query + String(repeating: "more", count: 4_000)
        let longGrapheme = "e" + String(repeating: "\u{0301}", count: 4_000)
        let index = PaletteIndex(entries: [
            entry("a-prefix", longTitle),
            entry("z-exact", query),
            entry("keyword", "Color", keywords: ["École " + longGrapheme]),
        ])

        #expect(index.search(query).map(\.id) == ["z-exact", "a-prefix"])
        #expect(index.search("ecole").map(\.id) == ["keyword"])
        #expect(index.search(longTitle).isEmpty)
        #expect(index.search(longGrapheme).isEmpty)
    }

    @Test func derivesEveryShortcutAndLeavesDisabledActionsSearchable() throws {
        var profile = ShortcutProfile()
        profile.set(nil, for: .undo)
        profile.set(.init("i", .option), for: .openFolder)
        let entries = PaletteIndex.shortcutEntries(profile: profile) { action in
            action.scope == .video ? "Needs a video" : nil
        }
        let actions = ShortcutAction.allCases
        #expect(entries.compactMap(\.shortcutAction) == actions)
        #expect(entries.map(\.id) == actions.map { "action:\($0.rawValue)" })
        #expect(Set(entries.map(\.id)).count == entries.count)
        #expect(entries.allSatisfy { $0.kind == .action })
        #expect(entries.first { $0.shortcutAction == .openFolder }?.shortcutText == "⌥I")
        #expect(entries.first { $0.shortcutAction == .undo }?.shortcutText == nil)
        #expect(entries.first { $0.shortcutAction == .deleteSection }?.shortcutText == "⌫, ⌦")

        let index = PaletteIndex(entries: entries)
        let split = try #require(index.search("slice").first)
        #expect(split.shortcutAction == .split)
        #expect(split.title == ShortcutAction.split.title)
        #expect(split.suggestedAction == "Run")
        #expect(split.disabledReason == "Needs a video")
        #expect(!split.isEnabled)
        #expect(index.search("trim").first?.shortcutAction == .deleteSection)
        #expect(index.search("directory").first?.isEnabled == true)
    }

    @Test func controlDestinationsHaveStableKindsAndAvailability() {
        let destinations = PaletteDestination.allCases
        let entries = destinations.map { $0.entry(hasSelection: false, isVideo: false) }
        #expect(Set(entries.map(\.id)).count == destinations.count)
        let index = PaletteIndex(entries: entries)
        let warmth = index.search("warmth", limit: 1).first
        #expect(warmth?.id == "control:warmth")
        #expect(warmth?.kind == .control && warmth?.isEnabled == false)
        #expect(PaletteDestination.warmth.pageName == "looks")
        let keyboard = index.search("keyboard shortcuts", limit: 1).first
        #expect(keyboard?.id == "setting:keyboardSettings")
        #expect(keyboard?.kind == .setting && keyboard?.isEnabled == true)
        let models = index.search("models", limit: 1).first
        #expect(models?.id == "setting:modelsSettings")
        #expect(models?.kind == .setting && models?.isEnabled == true)
        #expect(PaletteDestination.modelsSettings.pageName == "settings")
        #expect(!PaletteDestination.normalizeLoudness.entry(hasSelection: true, isVideo: false).isEnabled)
        #expect(PaletteDestination.normalizeLoudness.entry(hasSelection: true, isVideo: true).isEnabled)

        let genJobs = index.search("ai generation jobs", limit: 1).first
        #expect(genJobs?.id == "control:generationJobs")
        #expect(genJobs?.kind == .control && genJobs?.isEnabled == true)
        #expect(PaletteDestination.generationJobs.pageName == "generation")

        let wfSteps = index.search("workflow steps", limit: 1).first
        #expect(wfSteps?.id == "control:workflowSteps")
        #expect(wfSteps?.kind == .control && wfSteps?.isEnabled == true)
        #expect(PaletteDestination.workflowSteps.pageName == "automation")

        let wfGraph = index.search("workflow graph", limit: 1).first
        #expect(wfGraph?.id == "control:workflowGraph")
        #expect(wfGraph?.kind == .control && wfGraph?.isEnabled == true)
        #expect(PaletteDestination.workflowGraph.pageName == "automation")

        let wfLastRun = index.search("workflow last run", limit: 1).first
        #expect(wfLastRun?.id == "control:workflowLastRun")
        #expect(wfLastRun?.kind == .control && wfLastRun?.isEnabled == true)
        #expect(PaletteDestination.workflowLastRun.pageName == "automation")
    }

    @Test func everyShortcutActionHasDistinctNaturalSynonyms() throws {
        let entries = PaletteIndex.shortcutEntries()
        let index = PaletteIndex(entries: entries)

        for action in ShortcutAction.allCases {
            let entry = try #require(entries.first { $0.shortcutAction == action })
            let normalizedDefault = Set([action.rawValue.lowercased(), action.group.rawValue.lowercased()])
            let aliases = entry.keywords
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty && !normalizedDefault.contains($0) }
            let uniqueAliases = Set(aliases)
            #expect(uniqueAliases.count >= 2,
                    "ShortcutAction.\(action.rawValue) needs at least 2 distinct synonyms; got \(aliases)")
            #expect(uniqueAliases.count == aliases.count,
                    "ShortcutAction.\(action.rawValue) has duplicate synonyms: \(aliases)")
        }

        // Representative synonym searches across navigation, playback, timeline, retouch, cull, styles,
        // composite, record, and export actions.
        let checks: [(query: String, expected: ShortcutAction)] = [
            ("quick open", .commandPalette),
            ("rewind", .shuttleReverse),
            ("razor", .split),
            ("blemish", .retouch),
            ("culling", .toggleCullMode),
            ("paint mask", .toggleBrush),
            ("multicam", .recordCompositeTab),
            ("begin capture", .startRecording),
            ("cut transition", .compositeCutScene),
            ("instant export", .quickExport),
            ("snapshot", .grabFrame),
            ("shot match", .matchToReference),
            ("rolling shutter", .toggleStabilisation),
        ]
        for (query, expected) in checks {
            let matches = index.search(query)
            #expect(matches.contains(where: { $0.shortcutAction == expected }),
                    "Expected query '\(query)' to match \(expected.rawValue); got \(matches.prefix(5).map(\.id))")
        }
    }

    @Test func allPaletteDestinationsHaveValidMetadataSynonymsAndAvailability() throws {
        let validPages = Set(WorkspaceSurface.allPages)
        let destinations = PaletteDestination.allCases
        #expect(Set(destinations.map(\.entryID)).count == destinations.count)

        for destination in destinations {
            #expect(validPages.contains(destination.pageName),
                    "Invalid pageName '\(destination.pageName)' on \(destination.rawValue)")
            #expect(!destination.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            let uniqueSynonyms = Set(destination.synonyms.map { $0.lowercased() })
            #expect(uniqueSynonyms.count >= 2,
                    "PaletteDestination.\(destination.rawValue) should have at least 2 distinct synonyms")
            #expect(uniqueSynonyms.count == destination.synonyms.count,
                    "PaletteDestination.\(destination.rawValue) has duplicate synonyms")
        }

        // Folder-dependent controls require an open folder.
        for folderControl in [PaletteDestination.folderEnhance, .folderAnalyze] {
            #expect(folderControl.unavailableReason(hasSelection: false, isVideo: false, hasFolder: false) == "Open a folder first")
            #expect(folderControl.unavailableReason(hasSelection: false, isVideo: false, hasFolder: true) == nil)
        }

        // Video-only controls require a selected video.
        let videoControls: [PaletteDestination] = [
            .stabilisation, .audioEqualizer, .audioGain, .normalizeLoudness, .audioDenoise, .voiceIsolation, .audioMatch,
        ]
        for videoControl in videoControls {
            #expect(videoControl.unavailableReason(hasSelection: true, isVideo: false) == "Needs a selected video")
            #expect(videoControl.unavailableReason(hasSelection: true, isVideo: true) == nil)
        }

        // Always-available inspector controls remain enabled without a media selection.
        for alwaysOn in [PaletteDestination.mediaFilter, .safeZoneGuide, .exportPresets, .exportSets,
                         .exportSettings, .exportQueue, .compositeRegions, .recordStream, .batchApply, .batchExport] {
            #expect(alwaysOn.unavailableReason(hasSelection: false, isVideo: false, hasFolder: false) == nil)
        }

        // Media-dependent controls require a selection.
        for needsMedia in [PaletteDestination.styleLayers, .tonalRGB, .shotMatch,
                           .cropScale, .straighten, .perspective, .lensCorrection, .viewerZoom,
                           .textPresets, .textLayers] {
            #expect(needsMedia.unavailableReason(hasSelection: false, isVideo: false) == "Needs selected media")
            #expect(needsMedia.unavailableReason(hasSelection: true, isVideo: false) == nil)
        }

        // Spot-check synonym search across newly indexed controls.
        let index = PaletteIndex(entries: destinations.map { $0.entry(hasSelection: true, isVideo: true, hasFolder: true) })
        #expect(index.search("keystone").first?.id == "control:perspective")
        #expect(index.search("rgb channels").first?.id == "control:tonalRGB")
        #expect(index.search("watch folder").first?.id == "control:folderAnalyze")
        #expect(index.search("multi preset").first?.id == "control:exportSets")
        #expect(index.search("dialogue").first?.id == "control:voiceIsolation")
        #expect(index.search("carousel export").first?.id == "control:batchExport")
        #expect(index.search("camera shake").first?.id == "control:stabilisation")
        #expect(index.search("single recording").first?.id == "control:compositeRegions")
        #expect(index.search("hide others").first?.id == "control:compositeRegions")
        #expect(PaletteDestination.compositeRegions.pageName == "record")
        #expect(index.search("virtual display").first?.id == "control:recordStream")
        #expect(PaletteDestination.recordStream.pageName == "record")
        #expect(index.search("node editor").first?.id == "control:workflowGraph")
        #expect(index.search("flowchart").first?.id == "control:workflowGraph")
        #expect(PaletteDestination.workflowGraph.pageName == "automation")
        #expect(PaletteDestination.workflowGraph.unavailableReason(hasSelection: false, isVideo: false, hasFolder: false) == nil)
    }

    private func entry(_ id: String, _ title: String, keywords: [String] = []) -> PaletteEntry {
        PaletteEntry(id: id, kind: .style, title: title, keywords: keywords, suggestedAction: "Apply")
    }
}

import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct WorkflowGraphTests {
    /// What the node inspector shows is what gets saved: these presets have no "Default", and start at leaving
    /// location out.
    @Test func choosingAPresetThatOnceIncludedLocationWritesAnExplicitChoice() {
        let start = WorkflowExportTarget(presetID: "youtube-4k", kind: .video)
        #expect(!start.needsLocationChoice)
        for preset in ExportPresetCatalog.includedLocationBeforeOptIn {
            let chosen = start.choosing(presetID: preset)
            #expect(chosen.needsLocationChoice)
            #expect(chosen.includeLocation == false)
            #expect(chosen.kind == .video)
        }
        #expect(start.choosing(presetID: "web-2048").includeLocation == nil)
        // A choice already made stays.
        let including = WorkflowExportTarget(presetID: "web-2048", includeLocation: true)
        #expect(including.choosing(presetID: "high-def-image").includeLocation == true)
    }

    // MARK: - Helpers

    private static func makeMetadata(
        width: Int? = 1920,
        height: Int? = 1080,
        duration: Double? = nil,
        frameRate: Double? = nil,
        transfer: VideoTransfer? = nil,
        audioTracks: [MediaMetadata.AudioTrack]? = nil,
        make: String? = nil,
        model: String? = nil,
        captureDate: Date? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil
    ) -> MediaMetadata {
        var meta = MediaMetadata()
        if let width, let height {
            meta.pixelSize = .init(width: width, height: height)
        }
        meta.duration = duration
        meta.frameRate = frameRate
        meta.transfer = transfer
        meta.audioTracks = audioTracks
        meta.make = make
        meta.model = model
        meta.captureDate = captureDate
        meta.latitude = latitude
        meta.longitude = longitude
        return meta
    }

    // MARK: - Refusing broken workflows

    @Test func structuralAndSchemaValidationRejectsMalformedGraphs() throws {
        let input = WorkflowNode(kind: .input), second = WorkflowNode(kind: .input)
        let disabledInput = WorkflowNode(kind: .input, enabled: false)
        let lift = try WorkflowNode.step("Lift") { $0.picture.exposure = 0.5 }
        let pop = try WorkflowNode.step("Pop") { $0.picture.saturation = 0.3 }
        let branch = WorkflowNode.ifElse(.isRAW(true)), merge = WorkflowNode(kind: .merge)

        let cycles = "Workflow graphs cannot contain cycles."
        let graphs: [(name: String, graph: WorkflowGraph, message: String?)] = [
            ("no input", WorkflowGraph(nodes: [lift]), nil),
            ("two inputs", WorkflowGraph(nodes: [input, second]), nil),
            ("disabled input", WorkflowGraph(nodes: [disabledInput, lift]), nil),
            ("wire into the input", WorkflowGraph(nodes: [input, lift], edges: [WorkflowEdge(lift, to: input)]), nil),
            ("two wires into a step", WorkflowGraph(nodes: [input, branch, lift], edges: [
                WorkflowEdge(input, to: branch), WorkflowEdge(branch, .trueBranch, to: lift),
                WorkflowEdge(branch, .falseBranch, to: lift),
            ]), nil),
            ("two wires out of one port", WorkflowGraph(nodes: [input, lift, pop], edges: [
                WorkflowEdge(input, to: lift), WorkflowEdge(input, to: pop),
            ]), nil),
            ("a port the node doesn't have", WorkflowGraph(nodes: [input, lift], edges: [
                WorkflowEdge(input, .trueBranch, to: lift),
            ]), nil),
            ("position that isn't a number", WorkflowGraph(nodes: [
                input, WorkflowNode(kind: .merge, position: .init(x: .nan, y: 0)),
            ]), nil),
            ("node wired to itself", WorkflowGraph(nodes: [input, merge], edges: [
                WorkflowEdge(input, to: merge), WorkflowEdge(merge, to: merge),
            ]), nil),
            ("loop the input doesn't reach", WorkflowGraph(nodes: [input, merge, lift, pop], edges: [
                WorkflowEdge(input, to: merge), WorkflowEdge(lift, to: pop), WorkflowEdge(pop, to: lift),
            ]), cycles),
        ]
        for row in graphs {
            let error = #expect(throws: LuttyError.self, "\(row.name)") { try row.graph.validate() }
            if let message = row.message { #expect(error?.localizedDescription == message, "\(row.name)") }
        }

        // Wiring a loop is refused and leaves the graph as it was.
        var graph = WorkflowGraph.chain(input, merge, lift)
        try graph.validate()
        let before = graph
        let loop = #expect(throws: LuttyError.self) { try graph.connect(from: lift.id, port: .out, to: merge.id) }
        #expect(loop?.localizedDescription == cycles)
        #expect(graph == before)

        // Conditions: limits on depth and size, on both saving and loading, and numbers that make sense.
        var deepest: WorkflowCondition = .predicate(.isRAW(true))
        for _ in 1..<WorkflowCondition.maxDepth { deepest = .not(deepest) }
        try deepest.validate()
        _ = try JSONDecoder().decode(WorkflowCondition.self, from: JSONEncoder().encode(deepest))
        let tooMany = Array(repeating: WorkflowCondition.predicate(.isRAW(true)), count: WorkflowCondition.maxPredicates + 1)
        for (name, condition) in [("too deep", WorkflowCondition.not(deepest)), ("too many", .all(tooMany))] {
            #expect(throws: LuttyError.self, "\(name)") { try condition.validate() }
            let data = try JSONEncoder().encode(condition)
            #expect(throws: DecodingError.self, "\(name)") { try JSONDecoder().decode(WorkflowCondition.self, from: data) }
        }
        #expect(throws: LuttyError.self) { try WorkflowCondition.all([]).validate() }
        #expect(throws: LuttyError.self) { try WorkflowCondition.any([]).validate() }
        for comparison in [NumericComparison.gt(.nan), .lt(.infinity), .between(min: 10, max: 5),
                           .within(target: 1, tolerance: -0.1)] {
            #expect(throws: LuttyError.self, "\(comparison)") { try comparison.validate() }
        }
        #expect(throws: LuttyError.self) { try DateComparison.withinDays(-1).validate() }

        // Saved files with something this version doesn't know are refused, not read in part.
        func refuses<T: Decodable>(_ type: T.Type, _ json: String) {
            #expect(throws: DecodingError.self, "\(json)") { try JSONDecoder().decode(type, from: Data(json.utf8)) }
        }
        refuses(WorkflowPort.self, #""route:-1""#)
        refuses(WorkflowPort.self, #""unknown-port""#)
        refuses(WorkflowGraph.self, #"{"nodes":[],"edges":[],"bogus":1}"#)
        refuses(WorkflowCondition.self, #"{"kind":"predicate","predicate":{"kind":"isRAW","value":true},"extra":1}"#)
        refuses(NumericComparison.self, #"{"kind":"gt","value":10,"extra":true}"#)
        var rawNode = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(lift)) as? [String: Any])
        var rawKind = try #require(rawNode["kind"] as? [String: Any])
        var rawStep = try #require(rawKind["step"] as? [String: Any])
        rawStep["unexpectedExtraField"] = 123
        rawKind["step"] = rawStep
        rawNode["kind"] = rawKind
        let unknownStepField = try JSONSerialization.data(withJSONObject: rawNode)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(WorkflowNode.self, from: unknownStepField) }

        // The version must be the graph's own, and a list of steps beside the graph must be the same steps.
        let step = try recordedStep("Lift") { $0.picture.exposure = 0.5 }
        let linear = WorkflowGraph.fromLinear(steps: [step])
        let saved = try JSONEncoder().encode(AutomationWorkflow(name: "Graph", graph: linear))
        try JSONDecoder().decode(AutomationWorkflow.self, from: saved).validate()
        var raw = try #require(try JSONSerialization.jsonObject(with: saved) as? [String: Any])
        for version in [AutomationWorkflow.graphVersion - 1, AutomationWorkflow.currentVersion + 1] {
            raw["version"] = version
            let workflow = try JSONDecoder().decode(AutomationWorkflow.self, from: JSONSerialization.data(withJSONObject: raw))
            #expect(throws: LuttyError.self, "version \(version)") { try workflow.validate() }
        }
        let other = try recordedStep("Pop") { $0.picture.saturation = 0.3 }
        #expect(throws: LuttyError.self) {
            try AutomationWorkflow(name: "Input only", steps: [step], graph: WorkflowGraph(nodes: [input])).validate()
        }
        #expect(throws: LuttyError.self) {
            try AutomationWorkflow(name: "Other steps", steps: [other], graph: linear).validate()
        }
    }

    // MARK: - Editing the graph

    @Test func graphMutationsAndTidyLayout() throws {
        let stepA = try recordedStep("Step A") { $0.picture.exposure = 0.5 }
        let stepB = try recordedStep("Step B") { $0.picture.saturation = 0.4 }
        var graph = WorkflowGraph.fromLinear(steps: [stepA])
        let input = try #require(graph.inputNode)

        let added = WorkflowNode(kind: .step(stepB), title: "Mid")
        try graph.insertNode(added, ontoEdge: try #require(graph.edges.first).id)
        try graph.validate()
        #expect(graph.linearEquivalence()?.map(\.title) == ["Step B", "Step A"])

        // Any node but the input can be switched off, copied and deleted.
        #expect(throws: LuttyError.self) { try graph.setEnabled(false, forNode: input.id) }
        #expect(throws: LuttyError.self) { try graph.duplicateNode(input.id) }
        #expect(throws: LuttyError.self) { try graph.deleteNode(input.id) }
        try graph.setEnabled(false, forNode: added.id)
        #expect(graph.node(id: added.id)?.enabled == false)
        try graph.setEnabled(true, forNode: added.id)

        // A copied step is a step of its own.
        let copy = try graph.duplicateNode(added.id, offset: .init(x: 30, y: 50))
        #expect(copy.id != added.id)
        guard case .step(let copiedStep) = copy.kind else {
            Issue.record("The copy isn't a step.")
            return
        }
        #expect(copiedStep.id != stepB.id && copiedStep.title == stepB.title)
        try graph.deleteNode(copy.id, healConnections: false)

        // Deleting a step joins its neighbours, unless asked not to.
        try graph.deleteNode(added.id, healConnections: true)
        #expect(graph.linearEquivalence()?.map(\.title) == ["Step A"])
        let remaining = try #require(graph.nodes.first { !$0.isInput })
        let extra = WorkflowNode(kind: .step(stepB))
        try graph.addNode(extra)
        try graph.connect(from: remaining.id, port: .out, to: extra.id)
        try graph.deleteNode(remaining.id, healConnections: false)
        #expect(graph.edges.isEmpty)

        // Deleting a merge passes both of its wires on to another merge. A step takes only one, so it gets neither.
        let branch = WorkflowNode.ifElse(.isRAW(true)), middle = WorkflowNode(kind: .merge)
        for (next, wires) in [(WorkflowNode(kind: .merge), 2), (WorkflowNode(kind: .step(stepA)), 0)] {
            var merging = WorkflowGraph(nodes: [input, branch, middle, next], edges: [
                WorkflowEdge(input, to: branch), WorkflowEdge(branch, .trueBranch, to: middle),
                WorkflowEdge(branch, .falseBranch, to: middle), WorkflowEdge(middle, to: next),
            ])
            try merging.deleteNode(middle.id, healConnections: true)
            try merging.validate()
            #expect(merging.edges.count { $0.toNode == next.id } == wires, "\(next.displayTitle)")
        }

        // Tidying runs left to right, with True above False.
        let yes = WorkflowNode(kind: .merge, position: .init(x: 0, y: 900)), no = WorkflowNode(kind: .merge)
        let start = WorkflowNode(kind: .input, position: .init(x: 900, y: 500))
        var untidy = WorkflowGraph(nodes: [start, branch, no, yes], edges: [
            WorkflowEdge(start, to: branch), WorkflowEdge(branch, .trueBranch, to: yes),
            WorkflowEdge(branch, .falseBranch, to: no),
        ])
        untidy.tidyLayout(horizontalSpacing: 260, verticalSpacing: 140)
        let places = try [start, branch, yes, no].map { try #require(untidy.node(id: $0.id)?.position) }
        #expect(places[0].x < places[1].x && places[1].x < places[2].x)
        #expect(places[2].x == places[3].x && places[2].y < places[3].y)
    }

    // MARK: - Conditions

    @Test func conditionEvaluationCoversAllCategoriesAndMissingValues() throws {
        let refDate = Date(timeIntervalSince1970: 1_800_000_000)
        let captureDate = refDate.addingTimeInterval(-3 * 86_400) // 3 days before referenceDate

        var editedGrade = Grade()
        editedGrade.input = .slog3Cine
        editedGrade.look = Cube(stock: .warm)
        editedGrade.crop = .wide
        _ = editedGrade.timeline.split(at: 1, sourceDuration: 10)
        editedGrade.retouch = [try RetouchSpot(center: .init(x: 0.5, y: 0.5), radius: 0.05, sourceOffset: .init(x: 0.1, y: 0.1))]
        var maskedLayer = StyleLayerDecision(name: "Subject", styleKey: "warm")
        maskedLayer.mask = .smart
        editedGrade.styleLayers = [maskedLayer]

        let richVideo = WorkflowMediaContext(
            url: URL(fileURLWithPath: "/Shoots/KyotoTrip/A001_Kyoto_Night.MOV"),
            grade: editedGrade,
            metadata: Self.makeMetadata(
                width: 3840,
                height: 2160,
                duration: 24.5,
                frameRate: 59.94,
                transfer: .hlg,
                audioTracks: [.init(id: 1, channels: 2, channelLabels: nil)],
                make: "Sony",
                model: "ILCE-7M4",
                captureDate: captureDate,
                latitude: 35.0116,
                longitude: 135.7681
            ),
            videoCodec: "prores-422-hq",
            hasAlpha: false,
            lens: "FE 35mm F1.4 GM",
            iso: 3200,
            placeName: "Kyoto",
            hasSpeech: true,
            integratedLUFS: -16.2,
            mark: .pick,
            isBestInBurst: true,
            cullQualityScore: 0.88,
            momentsCount: 3,
            namedLibraryFilters: ["Night Clips": LibraryFilter(search: "night", kind: .video, mark: .pick)],
            referenceDate: refDate
        )

        let answers: [(WorkflowPredicate, Bool)] = [
            // Media Kind & Format
            (.mediaKind(.equals, .video), true),
            (.isRAW(true), false),
            (.fileExtension(.inSet, [".mov", "MP4"]), true),
            (.videoCodec(.equals, ["prores"]), true),
            (.videoCodec(.equals, ["prores-422-hq"]), true),
            (.videoCodec(.equals, ["hevc"]), false),
            (.hasAlpha(false), true),
            (.dynamicRange(.equals, [.slog3]), true),
            (.dynamicRange(.equals, [.log]), true),
            (.dynamicRange(.equals, [.sdrRec709]), false),
            // Geometry & Timing
            (.orientation(.equals, .landscape), true),
            (.aspectRatio(.eq(16.0 / 9.0)), true),
            (.aspectRatio(.within(target: 1.78, tolerance: 0.02)), true),
            (.width(.gte(3840)), true),
            (.height(.eq(2160)), true),
            (.longEdge(.gte(3840)), true),
            (.duration(.between(min: 10, max: 30)), true),
            (.frameRate(.gte(50)), true),
            // Metadata & File Filters
            (.filename(.matches("a00?_kyoto_*.mov")), true),
            (.filename(.matches("a00?_kyoto_*.mov", caseSensitive: true)), false),
            (.folderName(.contains("kyoto")), true),
            (.cameraMake(.equals("sony")), true),
            (.cameraModel(.prefix("ILCE")), true),
            (.lens(.contains("35mm")), true),
            (.iso(.gte(3200)), true),
            (.captureDate(.withinDays(7)), true),
            (.captureDate(.withinDays(2)), false),
            (.hasGPS(true), true),
            (.placeName(.equals("Kyoto")), true),
            (.libraryFilter(.init(preset: "picks")), true),
            (.libraryFilter(.init(preset: "Night Clips")), true),
            (.libraryFilter(.init(kind: .video, orientation: .landscape, minSeconds: 10, hasAudio: true)), true),
            // Audio & Analysis
            (.hasAudio(true), true),
            (.hasSpeech(true), true),
            (.integratedLoudnessLUFS(.between(min: -20, max: -12)), true),
            (.cullMark(.equals, [.pick]), true),
            (.isBestInBurst(true), true),
            (.cullQualityScore(.gte(0.8)), true),
            (.momentsCount(.gt(0)), true),
            // Edit State
            (.hasStyle(true), true),
            (.hasCrop(true), true),
            (.hasTimelineEdits(true), true),
            (.hasRetouch(true), true),
            (.hasSmartMask(true), true),
            (.isEdited(true), true),
        ]
        for (predicate, matches) in answers {
            #expect(predicate.evaluate(against: richVideo).matched == matches, "\(predicate)")
        }

        // Codecs go by more than one name.
        let hevc10 = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/h.mp4"), videoCodec: "hevc-10bit")
        #expect(WorkflowPredicate.videoCodec(.equals, ["hevc"]).evaluate(against: hevc10).matched)
        #expect(WorkflowPredicate.videoCodec(.equals, ["h265"]).evaluate(against: hevc10).matched)
        let avc = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/a.mp4"), videoCodec: "avc1")
        #expect(WorkflowPredicate.videoCodec(.equals, ["h264"]).evaluate(against: avc).matched)
        #expect(WorkflowPredicate.videoCodec(.equals, ["avc"]).evaluate(against: avc).matched)

        // A fact the file doesn't have never matches, and is reported as missing.
        let bareStill = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/DSC0001.ARW"))
        #expect(WorkflowPredicate.isRAW(true).evaluate(against: bareStill).matched)
        #expect(WorkflowPredicate.hasAudio(false).evaluate(against: bareStill).matched)
        #expect(!WorkflowPredicate.hasGPS(true).evaluate(against: bareStill).matched)
        #expect(WorkflowPredicate.isEdited(false).evaluate(against: bareStill).matched)
        #expect(WorkflowPredicate.dynamicRange(.equals, [.sdrRec709]).evaluate(against: bareStill).matched)

        let missingDuration = WorkflowPredicate.duration(.lt(60)).evaluate(against: bareStill)
        #expect(!missingDuration.matched)
        #expect(missingDuration.missingValue)
        #expect(missingDuration.observedValue == nil)

        let missingISO = WorkflowPredicate.iso(.gte(800)).evaluate(against: bareStill)
        #expect(!missingISO.matched)
        #expect(missingISO.missingValue)

        // Not reverses the answer.
        let notEdited = WorkflowCondition.not(.predicate(.isEdited(true))).evaluate(against: bareStill)
        #expect(notEdited.matched)
        let notReject = WorkflowCondition.not(.predicate(.cullMark(.equals, [.reject]))).evaluate(against: bareStill)
        #expect(notReject.matched)

        // Whether a video has sound is unknown until its metadata is read.
        let unreadVideo = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/unscanned.mov"))
        let unreadAudio = WorkflowPredicate.hasAudio(false).evaluate(against: unreadVideo)
        #expect(!unreadAudio.matched)
        #expect(unreadAudio.missingValue)

        // A log clip that opened with its measured input hasn't been edited.
        var log = Grade()
        log.input = .appleLog
        let unedited = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/iphone_log.mov"), grade: log,
                                            baselineInput: .appleLog, baselineAutoMode: .folderDefault)
        #expect(WorkflowPredicate.isEdited(false).evaluate(against: unedited).matched)
        #expect(!WorkflowPredicate.isEdited(true).evaluate(against: unedited).matched)
    }

    // MARK: - Runs

    private func still(_ name: String, grade: Grade = Grade(), mark: MediaMark = .unmarked) -> WorkflowMediaContext {
        WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/\(name)"), grade: grade,
                             metadata: Self.makeMetadata(width: 4000, height: 3000), mark: mark)
    }

    private func video(_ name: String, width: Int, height: Int, duration: Double) -> WorkflowMediaContext {
        WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/\(name)"),
                             metadata: Self.makeMetadata(width: width, height: height, duration: duration))
    }

    /// Runs the workflow on each file and checks that it did what the dry run said.
    private func run(_ workflow: AutomationWorkflow, on items: [WorkflowMediaContext],
                     expecting report: WorkflowDryRunReport) async throws -> [WorkflowGraphEvaluator.ExecutionResult] {
        let prepared = try workflow.prepared(availableStyles: [:])
        try #require(report.itemTraces.count == items.count)
        var results: [WorkflowGraphEvaluator.ExecutionResult] = []
        for (item, planned) in zip(items, report.itemTraces) {
            let name = item.filename
            let duration = item.metadata?.duration
            let result = try await prepared.applyGraph(
                to: item, sourceDuration: duration,
                exactSourceDuration: duration.map { CMTime(seconds: $0, preferredTimescale: 600) })
            #expect(result.trace.visitedNodeIDs == planned.visitedNodeIDs, "\(name)")
            #expect(result.trace.exportTargets == planned.exportTargets, "\(name)")
            #expect(result.trace.droppedByFilterNodeID == planned.droppedByFilterNodeID, "\(name)")
            #expect(result.filteredOut == (planned.droppedByFilterNodeID != nil), "\(name)")
            #expect(result.scheduledExports.map(\.target) == (result.filteredOut ? [] : planned.exportTargets), "\(name)")
            results.append(result)
        }
        return results
    }

    @Test func branchedDryRunAndExecutionParity() async throws {
        // Rejects are dropped, each format has its own step and export, then all meet for a shared step and export.
        func video(_ orientation: MediaMetadata.Orientation) -> WorkflowRouteCase {
            WorkflowRouteCase(label: "\(orientation)", condition: .all([
                .predicate(.mediaKind(.equals, .video)), .predicate(.orientation(.equals, orientation)),
            ]))
        }
        let input = WorkflowNode(kind: .input), merge = WorkflowNode(kind: .merge)
        let skipRejects = WorkflowNode(kind: .filter(.not(.predicate(.cullMark(.equals, [.reject])))))
        let route = WorkflowNode(kind: .switchRoute([video(.portrait), video(.landscape)]))
        let lift = try WorkflowNode.step("Lift Portrait") { $0.picture.exposure = 0.6 }
        let split = try WorkflowNode.step("Video Split") { _ = $0.timeline.split(at: 2, sourceDuration: 10) }
        let pop = try WorkflowNode.step("Shared Pop") { $0.picture.saturation = 0.35 }
        let reel = WorkflowNode.export("instagram-reel", .video), wide = WorkflowNode.export("youtube-4k", .video)
        let photo = WorkflowNode.export("high-def-image", .photo), archive = WorkflowNode.export("archive", .any)
        let edited = WorkflowNode.ifElse(.isEdited(true))
        let graph = WorkflowGraph(
            nodes: [input, skipRejects, route, lift, reel, split, wide, photo, merge, pop, edited, archive],
            edges: [
                WorkflowEdge(input, to: skipRejects), WorkflowEdge(skipRejects, to: route),
                WorkflowEdge(route, .route(0), to: lift), WorkflowEdge(lift, to: reel), WorkflowEdge(reel, to: merge),
                WorkflowEdge(route, .route(1), to: split), WorkflowEdge(split, to: wide), WorkflowEdge(wide, to: merge),
                WorkflowEdge(route, .elseBranch, to: photo), WorkflowEdge(photo, to: merge),
                WorkflowEdge(merge, to: pop), WorkflowEdge(pop, to: edited), WorkflowEdge(edited, .trueBranch, to: archive),
            ])
        let workflow = AutomationWorkflow(name: "Mixed Pipeline", graph: graph)
        try workflow.validate()
        // Photos can go through it, although one branch is only for video.
        #expect(!workflow.requiresVideo)

        let items = [self.video("reel.mov", width: 1080, height: 1920, duration: 15),
                     self.video("wide.mov", width: 3840, height: 2160, duration: 10),
                     still("still.jpg"), still("reject.jpg", mark: .reject)]
        let report = try WorkflowGraphEvaluator.dryRun(workflow: workflow, items: items)
        #expect(report.completedItems == 3 && report.filteredOutItems == 1 && report.failedItems == 0)
        #expect(report.nodeCounts[skipRejects.id] == 4 && report.nodeCounts[route.id] == 3)
        #expect(report.portItems[route.id] == ["route:0": ["/tmp/reel.mov"], "route:1": ["/tmp/wide.mov"],
                                               "else": ["/tmp/still.jpg"]])
        #expect(report.portCounts[route.id] == ["route:0": 1, "route:1": 1, "else": 1])
        // The later condition sees the edit the shared step made.
        #expect(report.portCounts[edited.id] == ["true": 3])
        #expect(report.itemTraces.map { $0.exportTargets.map(\.presetID) } == [
            ["instagram-reel", "archive"], ["youtube-4k", "archive"], ["high-def-image", "archive"], [],
        ])
        #expect(report.itemTraces[3].droppedByFilterNodeID == skipRejects.id)

        let results = try await run(workflow, on: items, expecting: report)
        #expect(results.map(\.grade.picture.exposure) == [0.6, 0, 0, 0])
        #expect(results.map(\.grade.picture.saturation) == [0.35, 0.35, 0.35, 0])
        #expect(results.map(\.grade.timeline.hasEdits) == [false, true, false, false])

        // Switched off, the filter lets the reject through, and the step and the export do nothing.
        var bypassed = graph
        for node in [skipRejects, lift, reel] { try bypassed.setEnabled(false, forNode: node.id) }
        let bypassedWorkflow = AutomationWorkflow(name: "Bypassed", graph: bypassed)
        let pair = [items[0], items[3]]
        let bypassReport = try WorkflowGraphEvaluator.dryRun(workflow: bypassedWorkflow, items: pair)
        #expect(bypassReport.filteredOutItems == 0 && bypassReport.completedItems == 2)
        #expect(bypassReport.itemTraces[0].exportTargets.map(\.presetID) == ["archive"])
        let bypassResults = try await run(bypassedWorkflow, on: pair, expecting: bypassReport)
        #expect(bypassResults.map(\.grade.picture.exposure) == [0, 0])
        #expect(bypassResults.map(\.grade.picture.saturation) == [0.35, 0.35])

        // A switched-off route sends everything to its first wired port.
        let off = WorkflowNode(kind: .switchRoute([video(.portrait), video(.landscape)]), enabled: false)
        let offGraph = WorkflowGraph(nodes: [input, off, photo], edges: [
            WorkflowEdge(input, to: off), WorkflowEdge(off, .route(1), to: photo),
        ])
        let offReport = try WorkflowGraphEvaluator.dryRun(
            workflow: AutomationWorkflow(name: "Route off", graph: offGraph), items: [items[2]])
        #expect(offReport.itemTraces.first?.exportTargets.map(\.presetID) == ["high-def-image"])

        // A file whose step fails doesn't stop the others, and an export for photos skips a video with a warning.
        let failing = AutomationWorkflow(name: "One bad file", graph: .chain(input, split, photo))
        let mixed = [still("a.jpg"), items[1]]
        let failReport = try WorkflowGraphEvaluator.dryRun(workflow: failing, items: mixed)
        #expect(failReport.failedItems == 1 && failReport.completedItems == 1)
        #expect(failReport.itemTraces.map { $0.error != nil } == [true, false])
        #expect(failReport.itemTraces[1].exportTargets.isEmpty && !failReport.itemTraces[1].warnings.isEmpty)
        let failingRun = try failing.prepared(availableStyles: [:])
        await #expect(throws: LuttyError.self) { try await failingRun.applyGraph(to: mixed[0]) }
        #expect(try await failingRun.applyGraph(to: mixed[1], sourceDuration: 10).scheduledExports.isEmpty)
    }

    @Test func preparedApplyGuardsBranchedGraphWhileAllowingLinearEquivalentV18() async throws {
        let lift = try WorkflowNode.step("Lift") { $0.picture.exposure = 0.45 }
        let pop = try WorkflowNode.step("Pop") { $0.picture.saturation = 0.25 }
        let input = WorkflowNode(kind: .input), branch = WorkflowNode.ifElse(.isRAW(true))
        let source = URL(fileURLWithPath: "/tmp/sample.jpg")

        // Running a branched workflow as a plain list of steps would apply both branches, so it is refused.
        let branched = try AutomationWorkflow(name: "Branched", graph: WorkflowGraph(nodes: [input, branch, lift, pop], edges: [
            WorkflowEdge(input, to: branch), WorkflowEdge(branch, .trueBranch, to: lift),
            WorkflowEdge(branch, .falseBranch, to: pop),
        ])).prepared(availableStyles: [:])
        #expect(throws: LuttyError.self) { try branched.apply(to: Grade(), isVideo: false) }
        #expect(throws: LuttyError.self) { try branched.apply(to: Grade(), moments: ClipMoments(), isVideo: false) }
        await #expect(throws: LuttyError.self) { try await branched.apply(to: Grade(), source: source) }
        await #expect(throws: LuttyError.self) {
            try await branched.apply(to: Grade(), moments: ClipMoments(), source: source)
        }

        // A graph without branches is the same as its list.
        let straight = AutomationWorkflow(name: "Straight", graph: .chain(input, lift, pop))
        #expect(straight.hasGraph && !straight.hasBranchingGraph)
        let prepared = try straight.prepared(availableStyles: [:])
        for grade in [try prepared.apply(to: Grade(), isVideo: false), try await prepared.apply(to: Grade(), source: source)] {
            #expect(grade.picture.exposure == 0.45)
            #expect(grade.picture.saturation == 0.25)
        }
    }

    @Test func midChainExportPresetSnapshotsDistinctGrades() async throws {
        let archival = WorkflowNode.export("high-def-image"), web = WorkflowNode.export("whatsapp")
        let workflow = AutomationWorkflow(name: "Mid-Chain Exports", graph: .chain(
            WorkflowNode(kind: .input), try .step("Exposure") { $0.picture.exposure = 0.5 }, archival,
            try .step("Contrast") { $0.picture.contrast = 0.4 }, web))
        let exports = try await workflow.prepared(availableStyles: [:]).applyGraph(to: still("photo.jpg")).scheduledExports
        #expect(exports.map(\.nodeID) == [archival.id, web.id])
        #expect(exports.map(\.target.presetID) == ["high-def-image", "whatsapp"])
        #expect(exports.map(\.grade.picture.exposure) == [0.5, 0.5])
        #expect(exports.map(\.grade.picture.contrast) == [0, 0.4])
    }

    @Test func momentsCountPropagationAndPostStepFilterDiscard() async throws {
        func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }
        var found = ClipMoments()
        try found.upsert(try Moment(sourceTime: time(2), sourceStart: time(1), sourceEnd: time(3), origin: .user,
                                    score: 1, reasons: [], state: .kept))
        let addMoment = try #require(try AutomationStep.capture(
            before: Grade(), after: Grade(), title: "Add Moment", moments: (before: ClipMoments(), after: found)))

        // A moment one step adds is seen by the condition after it.
        let input = WorkflowNode(kind: .input), add = WorkflowNode(kind: .step(addMoment))
        let hasMoments = WorkflowNode.ifElse(.momentsCount(.gt(0)))
        let yes = WorkflowNode.export("youtube-4k", .video), no = WorkflowNode.export("instagram-reel", .video)
        let counting = AutomationWorkflow(name: "Moments", graph: WorkflowGraph(nodes: [input, add, hasMoments, yes, no], edges: [
            WorkflowEdge(input, to: add), WorkflowEdge(add, to: hasMoments),
            WorkflowEdge(hasMoments, .trueBranch, to: yes), WorkflowEdge(hasMoments, .falseBranch, to: no),
        ]))
        let clip = video("clip.mov", width: 1920, height: 1080, duration: 10)
        let countingReport = try WorkflowGraphEvaluator.dryRun(workflow: counting, items: [clip])
        #expect(countingReport.itemTraces.first?.exportTargets.map(\.presetID) == ["youtube-4k"])
        let counted = try await run(counting, on: [clip], expecting: countingReport)
        #expect(counted.first?.moments.moments.count == 1)

        // A file filtered out after an edit and an export keeps its own edits and exports nothing.
        let drop = WorkflowNode(kind: .filter(.predicate(.isRAW(true))))
        let filtering = AutomationWorkflow(name: "Late filter", graph: .chain(
            input, try .step("Lift") { $0.picture.exposure = 0.75 }, .export("whatsapp"), drop))
        var own = Grade()
        own.picture.warmth = 0.1
        let dropped = try await filtering.prepared(availableStyles: [:]).applyGraph(to: still("plain.jpg", grade: own))
        #expect(dropped.filteredOut)
        #expect(dropped.grade.picture.exposure == 0)
        #expect(dropped.grade.picture.warmth == 0.1)
        #expect(dropped.scheduledExports.isEmpty)
        #expect(dropped.trace.droppedByFilterNodeID == drop.id)
    }
}

@Suite(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct WorkflowGraphTestsMedia {
    /// A see-through photo with the facts a camera writes.
    private func writePhoto(to url: URL, width: Int, height: Int, iso: Int, lens: String) throws {
        let picture = CIImage(color: CIColor(red: 0.4, green: 0.6, blue: 0.8, alpha: 0.9))
            .cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(GradeEngine().context.createCGImage(picture, from: picture.extent))
        try writePicture(image, to: url, properties: [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifISOSpeedRatings: [iso], kCGImagePropertyExifLensModel: lens],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Sony", kCGImagePropertyTIFFModel: "ILCE-7M4"],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 35.6762, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 139.6503, kCGImagePropertyGPSLongitudeRef: "E",
            ],
        ])
    }

    /// A tenth of a second of silence in a movie file, enough to have a sound track.
    private func writeSound(to url: URL) async throws {
        let sound = try makePCMSampleBuffer([Float](repeating: 0, count: 4_800), at: 0)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let track = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: sound.formatDescription)
        writer.add(track)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        try #require(track.append(sound))
        track.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed)
    }

    @Test func inspectBatchAndBranchedGraphExecutionOnGeneratedMedia() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "LuttyWorkflowGraphMedia-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cacheDir = dir.appending(path: "cache")
        let cache = AnalysisCache(directory: cacheDir)

        let highISOPNG = dir.appending(path: "night_portrait.png")
        let cleanPNG = dir.appending(path: "day_landscape.png")
        let clipMOV = dir.appending(path: "clip_h264.mov")
        let soundMOV = dir.appending(path: "voice.mov")

        try writePhoto(to: highISOPNG, width: 36, height: 64, iso: 6400, lens: "FE 50mm F1.2 GM")
        try writePhoto(to: cleanPNG, width: 64, height: 36, iso: 100, lens: "FE 24mm F1.4 GM")
        try await writeTestVideo(to: clipMOV, width: 64, height: 36, frameRate: .rate30, frameCount: 30)
        try await writeSound(to: soundMOV)

        // What earlier analysis left in the cache: speech in the clip, loudness of the sound, and scores for the photos.
        let audioSignals = MomentAudioSignals(
            duration: 1.0,
            binDuration: 0.5,
            loudnessNovelty: [0.8, 0.7],
            speech: [0.9, 0.2],
            laughter: [0, 0],
            shout: [0, 0],
            noisePenalty: [0, 0],
            speechGapTimes: []
        )
        let visualSignals = MomentVisualSignals(
            duration: 1.0,
            binDuration: 0.5,
            cameraInstability: [0, 0],
            subjectMotion: [0.5, 0.5],
            facePresence: [0.6, 0.6],
            saliency: [0.5, 0.5]
        )
        try MomentAnalyzer.seedCache(for: clipMOV, audio: audioSignals, visual: visualSignals, into: cache)

        let fpVector = CullGrouper.encodeFeaturePrint(floats: [1, 0, 0, 0])
        func analysis(sharpness: Float, score: Float) throws -> Data {
            try JSONEncoder().encode(CullAnalysis(
                sharpnessScore: sharpness, isBlurry: false, clippedHighlights: 0, crushedShadows: 0, meanLuminance: 0.5,
                isOverexposed: false, isUnderexposed: false, compositeScore: score, featurePrintData: fpVector))
        }
        func cullKey(_ url: URL) throws -> AnalysisCacheKey {
            let fingerprint = try #require(SourceFingerprint(url.standardizedFileURL))
            return try #require(CullAnalyzer.cacheKey(for: fingerprint, inputProfile: .display))
        }
        var wholeClip = TimelineEdits()
        wholeClip.rippleDelete = true
        let soundTrack = try #require(try await AVURLAsset(url: soundMOV).loadTracks(withMediaType: .audio).first)
        let loudnessKey = try AnalysisCacheKey(
            source: #require(SourceFingerprint(soundMOV.standardizedFileURL)), featureID: AudioMatchProfiler.featureID,
            modelID: AudioMatchProfiler.modelID, modelVersion: AudioMatchProfiler.modelVersion,
            parameters: AudioMatchProfiler.CacheParameters(trackID: soundTrack.trackID, timeline: wholeClip),
            schemaVersion: AudioMatchProfiler.schemaVersion)
        try cache.put([
            (cullKey(highISOPNG), analysis(sharpness: 0.9, score: 0.92)),
            (cullKey(cleanPNG), analysis(sharpness: 0.7, score: 0.61)),
            (loudnessKey, JSONEncoder().encode(AudioMatchProfile(clipClass: .speech, integratedLUFS: -14))),
        ], generation: cache.generation())

        var savedPlaces = MediaPlaces.SavedNames()
        savedPlaces.setName("Tokyo", for: try #require(MediaPlaces.RoundedCoordinate(latitude: 35.6762, longitude: 139.6503)))

        let inspected = await WorkflowMediaContext.inspectBatch(
            [
                (url: highISOPNG, grade: Grade(), moments: ClipMoments(), mark: .pick),
                (url: cleanPNG, grade: Grade(), moments: ClipMoments(), mark: .unmarked),
                (url: clipMOV, grade: Grade(), moments: ClipMoments(), mark: .pick),
                (url: soundMOV, grade: Grade(), moments: ClipMoments(), mark: .unmarked),
            ],
            savedPlaceNames: savedPlaces,
            cache: cache
        )

        let ctxHighISO = try #require(inspected[highISOPNG])
        let ctxClean = try #require(inspected[cleanPNG])
        let ctxVideo = try #require(inspected[clipMOV])
        let ctxSound = try #require(inspected[soundMOV])

        #expect(ctxHighISO.metadata?.orientation == .portrait)
        #expect(ctxHighISO.iso == 6400)
        #expect(ctxHighISO.lens == "FE 50mm F1.2 GM")
        #expect(ctxHighISO.hasAlpha == true)
        #expect(ctxHighISO.placeName == "Tokyo")
        #expect(ctxHighISO.cullQualityScore.map { abs($0 - 0.92) < 0.01 } == true)
        #expect(ctxHighISO.isBestInBurst == true)

        #expect(ctxClean.metadata?.orientation == .landscape)
        #expect(ctxClean.iso == 100)
        #expect(ctxClean.isBestInBurst == false)

        #expect(ctxVideo.isVideo)
        #expect(ctxVideo.videoCodec == "h264")
        #expect(ctxVideo.hasSpeech == true)
        #expect(ctxVideo.metadata?.pixelSize == .init(width: 64, height: 36))

        #expect(ctxVideo.metadata?.audioTracks?.isEmpty != false)
        #expect(ctxSound.metadata?.audioTracks?.count == 1)
        #expect(ctxSound.integratedLUFS == -14)

        // Reading only the facts a predicate needs must not change what it decides or shows. The second read also
        // takes the headers from the cache.
        let text = StringComparison(op: .contains, value: "a")
        var predicates: [WorkflowPredicate] = [
            .mediaKind(.equals, .video), .isRAW(true), .fileExtension(.inSet, ["png"]), .videoCodec(.inSet, ["h264"]),
            .hasAlpha(true), .dynamicRange(.inSet, [.sdrRec709]), .orientation(.equals, .landscape),
            .aspectRatio(.gt(1)), .width(.gt(40)), .height(.gt(40)), .longEdge(.gt(40)), .duration(.gt(0.5)),
            .frameRate(.gt(20)), .filename(text), .folderName(text), .cameraMake(text), .cameraModel(text), .lens(text),
            .iso(.gt(200)), .captureDate(.after(Date(timeIntervalSince1970: 0))), .hasGPS(true), .placeName(text),
            .hasAudio(true), .hasSpeech(true), .integratedLoudnessLUFS(.gt(-20)), .cullMark(.inSet, [.pick]),
            .isBestInBurst(true), .cullQualityScore(.gt(0.7)), .momentsCount(.gt(0)), .hasStyle(true), .hasCrop(true),
            .hasTimelineEdits(true), .hasRetouch(true), .hasSmartMask(true), .isEdited(true),
        ]
        for preset in ["has-moments", "hdr", "too-short"] {
            predicates.append(.libraryFilter(WorkflowLibraryFilterSpec(preset: preset)))
        }
        for moments in MediaGrouping.MomentFilter.allCases {
            predicates.append(.libraryFilter(WorkflowLibraryFilterSpec(moments: moments)))
        }
        let inputs = [highISOPNG, cleanPNG, clipMOV, soundMOV].map { url in
            (url: url, grade: Grade(), moments: ClipMoments(), mark: inspected[url]?.mark ?? .unmarked)
        }
        for predicate in predicates {
            let narrow = await WorkflowMediaContext.inspectBatch(inputs, savedPlaceNames: savedPlaces, cache: cache,
                                                                 facts: predicate.requiredFacts)
            for url in inputs.map(\.url) {
                let full = try #require(inspected[url]), reduced = try #require(narrow[url])
                #expect(predicate.evaluate(against: reduced) == predicate.evaluate(against: full), "\(predicate)")
                #expect(predicate.observedFactText(in: reduced) == predicate.observedFactText(in: full), "\(predicate)")
            }
        }

        // Videos are warmed and exported. Of the photos, only the one taken at high ISO is denoised and exported.
        let input = WorkflowNode(kind: .input)
        let isVideo = WorkflowNode.ifElse(.mediaKind(.equals, .video)), isNoisy = WorkflowNode.ifElse(.iso(.gte(3200)))
        let warm = try WorkflowNode.step("Warm Video") { $0.picture.warmth = 0.25 }
        let denoise = try WorkflowNode.step("Denoise") { $0.picture.noiseReduction = 0.5 }
        let videoExport = WorkflowNode.export("youtube-4k", .video), photoExport = WorkflowNode.export("high-def-image")
        let graph = WorkflowGraph(nodes: [input, isVideo, warm, videoExport, isNoisy, denoise, photoExport], edges: [
            WorkflowEdge(input, to: isVideo),
            WorkflowEdge(isVideo, .trueBranch, to: warm), WorkflowEdge(warm, to: videoExport),
            WorkflowEdge(isVideo, .falseBranch, to: isNoisy),
            WorkflowEdge(isNoisy, .trueBranch, to: denoise), WorkflowEdge(denoise, to: photoExport),
        ])
        let prepared = try AutomationWorkflow(name: "Media Branched", graph: graph).prepared(availableStyles: [:])

        let resHighISO = try await prepared.applyGraph(to: ctxHighISO, shotMatchCache: cache)
        let resClean = try await prepared.applyGraph(to: ctxClean, shotMatchCache: cache)
        let resVideo = try await prepared.applyGraph(to: ctxVideo, shotMatchCache: cache)

        #expect(resHighISO.grade.picture.noiseReduction == 0.5)
        #expect(resHighISO.grade.picture.warmth == 0)
        #expect(resHighISO.trace.exportTargets.map(\.presetID) == ["high-def-image"])

        #expect(resClean.grade.picture.noiseReduction == 0)
        #expect(resClean.trace.exportTargets.isEmpty)

        #expect(resVideo.grade.picture.warmth == 0.25)
        #expect(resVideo.grade.picture.noiseReduction == 0)
        #expect(resVideo.trace.exportTargets.map(\.presetID) == ["youtube-4k"])
    }
}

import AudioToolbox
@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
@preconcurrency import CoreMedia
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct WorkflowGraphTests {
    // MARK: - Location in saved export targets

    /// Location became opt-in, but workflows saved before then keep the behaviour they were saved with.
    @Test func savedExportTargetsKeepTheLocationTheyWereSavedWith() throws {
        func decode(_ json: String) throws -> WorkflowExportTarget {
            try JSONDecoder().decode(WorkflowExportTarget.self, from: Data(json.utf8))
        }
        #expect(try decode(#"{"presetID": "high-def-image"}"#).includeLocation == true)
        #expect(try decode(#"{"presetID": "high-def-image", "includeLocation": false}"#).includeLocation == false)
        #expect(try decode(#"{"presetID": "web-2048"}"#).includeLocation == nil)

        let new = WorkflowExportTarget(presetID: "high-def-image")
        let saved = try JSONDecoder().decode(WorkflowExportTarget.self, from: JSONEncoder().encode(new))
        #expect(saved.includeLocation == false)
        let old = try decode(#"{"presetID": "archival-tiff"}"#)
        #expect(try JSONDecoder().decode(WorkflowExportTarget.self, from: JSONEncoder().encode(old)) == old)
    }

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

    private static func exposureStep(title: String = "Exposure", value: Double = 0.5) throws -> AutomationStep {
        var after = Grade()
        after.picture.exposure = value
        return try #require(try AutomationStep.capture(before: Grade(), after: after, title: title))
    }

    private static func saturationStep(title: String = "Saturation", value: Double = 0.3) throws -> AutomationStep {
        var after = Grade()
        after.picture.saturation = value
        return try #require(try AutomationStep.capture(before: Grade(), after: after, title: title))
    }

    private static func cropStep(title: String = "Crop", aspect: FrameCrop = .vertical) throws -> AutomationStep {
        var after = Grade()
        after.crop = aspect
        return try #require(try AutomationStep.capture(before: Grade(), after: after, title: title))
    }

    private static func videoTimelineStep(title: String = "Split") throws -> AutomationStep {
        var after = Grade()
        _ = after.timeline.split(at: 2, sourceDuration: 10)
        return try #require(try AutomationStep.capture(before: Grade(), after: after, title: title))
    }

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

    // MARK: - 1. Linear v1–v16 Compatibility & Equivalence

    @Test func linearBackwardCompatibilityAndEquivalence() async throws {
        let step1 = try Self.exposureStep(title: "Lift", value: 0.75)
        let step2 = try Self.saturationStep(title: "Pop", value: 0.25)
        let linear = AutomationWorkflow(name: "Classic Linear", steps: [step1, step2])

        #expect(linear.version == 1)
        #expect(!linear.hasGraph)
        #expect(!linear.hasBranchingGraph)

        let encoded = try JSONEncoder().encode(linear)
        let jsonObject = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(jsonObject["version"] as? Int == 1)
        #expect(jsonObject["graph"] == nil)

        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
        try decoded.validate()
        #expect(decoded.version == 1)
        #expect(decoded.graph == nil)

        // Materialize linear chain via fromLinear and check round-trip equivalence.
        let graph = WorkflowGraph.fromLinear(steps: [step1, step2])
        try graph.validate()
        #expect(!graph.requiresGraphStorage)
        #expect(graph.linearEquivalence() == [step1, step2])

        // v16 depth workflow without graph stays v16.
        var depthAfter = Grade()
        depthAfter.picture.depth = DepthAdjustments(blur: .init(amount: 0.4, focus: 0.5))
        let depthStep = try #require(try AutomationStep.capture(before: Grade(), after: depthAfter, title: "Depth"))
        let v16Workflow = AutomationWorkflow(name: "Depth Linear", steps: [depthStep])
        #expect(v16Workflow.version == 16)
        #expect(v16Workflow.graph == nil)

        // Execution parity between linear Prepared.apply and graph Prepared.applyGraph.
        let graphWorkflow = AutomationWorkflow(name: "Graph Linear", graph: graph)
        #expect(graphWorkflow.version == AutomationWorkflow.graphVersion)
        #expect(graphWorkflow.hasGraph)
        #expect(!graphWorkflow.hasBranchingGraph)

        let sourceURL = URL(fileURLWithPath: "/tmp/sample.jpg")
        let linearPrepared = try linear.prepared(availableStyles: [:])
        let graphPrepared = try graphWorkflow.prepared(availableStyles: [:])

        let linearGrade = try await linearPrepared.apply(to: Grade(), source: sourceURL)
        let graphResult = try await graphPrepared.applyGraph(to: WorkflowMediaContext(url: sourceURL))

        #expect(!graphResult.filteredOut)
        #expect(graphResult.grade.picture.exposure == linearGrade.picture.exposure)
        #expect(graphResult.grade.picture.saturation == linearGrade.picture.saturation)
        #expect(graphResult.trace.visitedNodeIDs.count == 3)
        #expect(graphResult.trace.traversedEdgeIDs.count == 2)
    }

    @Test func linearEquivalenceReturnsNilForNonLinearGraphs() throws {
        let step = try Self.exposureStep()

        // Disabled node breaks linear equivalence.
        var disabledGraph = WorkflowGraph.fromLinear(steps: [step])
        let stepNodeID = try #require(disabledGraph.nodes.first(where: { !$0.isInput })?.id)
        try disabledGraph.setEnabled(false, forNode: stepNodeID)
        #expect(disabledGraph.linearEquivalence() == nil)
        #expect(disabledGraph.requiresGraphStorage)

        // Disconnected node breaks linear equivalence.
        var disconnected = WorkflowGraph.fromLinear(steps: [step])
        try disconnected.addNode(WorkflowNode(kind: .step(try Self.saturationStep())))
        #expect(disconnected.linearEquivalence() == nil)

        // Trailing set-level node after step IS linear-equivalent, but step after set-level node is NOT.
        let withUnify = WorkflowGraph.fromLinear(
            steps: [step],
            unify: [AutomationUnifyStep(title: "Style", change: .style(.noir))]
        )
        #expect(withUnify.linearEquivalence() == [step])

        var badOrder = withUnify
        let unifyID = try #require(badOrder.nodes.last?.id)
        let trailingStepNode = WorkflowNode(kind: .step(try Self.saturationStep()))
        try badOrder.addNode(trailingStepNode)
        try badOrder.connect(from: unifyID, port: .out, to: trailingStepNode.id)
        #expect(badOrder.linearEquivalence() == nil)
    }

    // MARK: - 2. Cycle Rejection & Atomic Connect

    @Test func cycleRejectionAndAtomicConnect() throws {
        let input = WorkflowNode(kind: .input, position: .init(x: 0, y: 0))
        let nodeA = WorkflowNode(kind: .merge, title: "A", position: .init(x: 200, y: 0))
        let nodeB = WorkflowNode(kind: .step(try Self.exposureStep()), title: "B", position: .init(x: 400, y: 0))

        // Self-loop rejected.
        let selfLoop = WorkflowGraph(
            nodes: [input, nodeA],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: nodeA.id),
                WorkflowEdge(fromNode: nodeA.id, fromPort: .out, toNode: nodeA.id),
            ]
        )
        #expect(throws: LuttyError.self) { try selfLoop.validate() }

        // 2-node cycle A -> B -> A rejected via atomic connect, preserving valid graph state.
        var validGraph = WorkflowGraph(
            nodes: [input, nodeA, nodeB],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: nodeA.id),
                WorkflowEdge(fromNode: nodeA.id, fromPort: .out, toNode: nodeB.id),
            ]
        )
        try validGraph.validate()
        let snapshot = validGraph
        do {
            try validGraph.connect(from: nodeB.id, port: .out, to: nodeA.id)
            Issue.record("Expected cycle connection to throw.")
        } catch let error as LuttyError {
            #expect(error.localizedDescription == "Workflow graphs cannot contain cycles.")
        }
        #expect(validGraph == snapshot)

        // Disconnected cycle (B -> C -> B) not reachable from Input must still be rejected.
        let nodeC = WorkflowNode(kind: .step(try Self.saturationStep()), title: "C", position: .init(x: 200, y: 200))
        let nodeD = WorkflowNode(kind: .step(try Self.cropStep()), title: "D", position: .init(x: 400, y: 200))
        let disconnectedCycle = WorkflowGraph(
            nodes: [input, nodeA, nodeC, nodeD],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: nodeA.id),
                WorkflowEdge(fromNode: nodeC.id, fromPort: .out, toNode: nodeD.id),
                WorkflowEdge(fromNode: nodeD.id, fromPort: .out, toNode: nodeC.id),
            ]
        )
        do {
            try disconnectedCycle.validate()
            Issue.record("Expected disconnected cycle to fail validation.")
        } catch let error as LuttyError {
            #expect(error.localizedDescription == "Workflow graphs cannot contain cycles.")
        }
    }

    // MARK: - 3. Structural & Schema Validation

    @Test func structuralAndSchemaValidationRejectsMalformedGraphs() throws {
        let step = try Self.exposureStep()
        let input = WorkflowNode(kind: .input)
        let stepNode = WorkflowNode(kind: .step(step))

        // 0 inputs rejected.
        #expect(throws: LuttyError.self) { try WorkflowGraph(nodes: [stepNode]).validate() }

        // 2 inputs rejected.
        #expect(throws: LuttyError.self) {
            try WorkflowGraph(nodes: [input, WorkflowNode(kind: .input)]).validate()
        }

        // Disabled input rejected.
        let disabledInput = WorkflowNode(kind: .input, enabled: false)
        #expect(throws: LuttyError.self) { try WorkflowGraph(nodes: [disabledInput, stepNode]).validate() }

        // Incoming edge into input rejected.
        #expect(throws: LuttyError.self) {
            try WorkflowGraph(
                nodes: [input, stepNode],
                edges: [WorkflowEdge(fromNode: stepNode.id, fromPort: .out, toNode: input.id)]
            ).validate()
        }

        // Non-merge fan-in rejected.
        let branch = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))))
        let nonMergeFanIn = WorkflowGraph(
            nodes: [input, branch, stepNode],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: branch.id),
                WorkflowEdge(fromNode: branch.id, fromPort: .trueBranch, toNode: stepNode.id),
                WorkflowEdge(fromNode: branch.id, fromPort: .falseBranch, toNode: stepNode.id),
            ]
        )
        #expect(throws: LuttyError.self) { try nonMergeFanIn.validate() }

        // Duplicate outgoing wire from same port rejected.
        let stepNode2 = WorkflowNode(kind: .step(try Self.saturationStep()))
        let dupPort = WorkflowGraph(
            nodes: [input, stepNode, stepNode2],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: stepNode.id),
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: stepNode2.id),
            ]
        )
        #expect(throws: LuttyError.self) { try dupPort.validate() }

        // Invalid outgoing port rejected.
        let invalidPort = WorkflowGraph(
            nodes: [input, stepNode],
            edges: [WorkflowEdge(fromNode: input.id, fromPort: .trueBranch, toNode: stepNode.id)]
        )
        #expect(throws: LuttyError.self) { try invalidPort.validate() }

        // Invalid port token on JSON decode rejected.
        let badPortData = Data(#""route:-1""#.utf8)
        #expect(throws: DecodingError.self) { _ = try JSONDecoder().decode(WorkflowPort.self, from: badPortData) }
        let badPortData2 = Data(#""unknown-port""#.utf8)
        #expect(throws: DecodingError.self) { _ = try JSONDecoder().decode(WorkflowPort.self, from: badPortData2) }

        // Unknown JSON fields rejected across graph and condition types.
        let unknownGraphJSON = Data(#"{"nodes":[],"edges":[],"bogus":1}"#.utf8)
        #expect(throws: DecodingError.self) { _ = try JSONDecoder().decode(WorkflowGraph.self, from: unknownGraphJSON) }
        let unknownCondJSON = Data(#"{"kind":"predicate","predicate":{"kind":"isRAW","value":true},"extra":1}"#.utf8)
        #expect(throws: DecodingError.self) { _ = try JSONDecoder().decode(WorkflowCondition.self, from: unknownCondJSON) }
        let unknownNumJSON = Data(#"{"kind":"gt","value":10,"extra":true}"#.utf8)
        #expect(throws: DecodingError.self) { _ = try JSONDecoder().decode(NumericComparison.self, from: unknownNumJSON) }

        // Mislabelled graph version (< graphVersion) rejected by validate().
        let validGraph = WorkflowGraph.fromLinear(steps: [step])
        let vGraphWorkflow = AutomationWorkflow(name: "V18", graph: validGraph)
        let vGraphData = try JSONEncoder().encode(vGraphWorkflow)
        var rawObj = try #require(try JSONSerialization.jsonObject(with: vGraphData) as? [String: Any])
        rawObj["version"] = AutomationWorkflow.graphVersion - 1
        let mislabelledData = try JSONSerialization.data(withJSONObject: rawObj)
        let mislabelled = try JSONDecoder().decode(AutomationWorkflow.self, from: mislabelledData)
        #expect(throws: LuttyError.self) { try mislabelled.validate() }

        // Future version (currentVersion + 1) decodes and fails validate().
        rawObj["version"] = AutomationWorkflow.currentVersion + 1
        let futureData = try JSONSerialization.data(withJSONObject: rawObj)
        let futureWorkflow = try JSONDecoder().decode(AutomationWorkflow.self, from: futureData)
        #expect(throws: LuttyError.self) { try futureWorkflow.validate() }

        // Condition depth > 16 rejected on both validate() and decode.
        var depth16: WorkflowCondition = .predicate(.isRAW(true))
        for _ in 1..<WorkflowCondition.maxDepth {
            depth16 = .not(depth16)
        }
        try depth16.validate()
        let depth16Data = try JSONEncoder().encode(depth16)
        _ = try JSONDecoder().decode(WorkflowCondition.self, from: depth16Data)

        let depth17: WorkflowCondition = .not(depth16)
        #expect(throws: LuttyError.self) { try depth17.validate() }
        let depth17Data = try JSONEncoder().encode(depth17)
        #expect(throws: DecodingError.self) { _ = try JSONDecoder().decode(WorkflowCondition.self, from: depth17Data) }

        // Predicate count > 128 rejected on validate() and decode.
        let tooManyPreds = WorkflowCondition.all(Array(repeating: .predicate(.isRAW(true)), count: WorkflowCondition.maxPredicates + 1))
        #expect(throws: LuttyError.self) { try tooManyPreds.validate() }
        let tooManyData = try JSONEncoder().encode(tooManyPreds)
        #expect(throws: DecodingError.self) { _ = try JSONDecoder().decode(WorkflowCondition.self, from: tooManyData) }

        // Empty all / any rejected.
        #expect(throws: LuttyError.self) { try WorkflowCondition.all([]).validate() }
        #expect(throws: LuttyError.self) { try WorkflowCondition.any([]).validate() }

        // NaN / Inf & invalid bounds rejected.
        #expect(throws: LuttyError.self) { try NumericComparison.gt(.nan).validate() }
        #expect(throws: LuttyError.self) { try NumericComparison.lt(.infinity).validate() }
        #expect(throws: LuttyError.self) { try NumericComparison.between(min: 10, max: 5).validate() }
        #expect(throws: LuttyError.self) { try NumericComparison.within(target: 1.0, tolerance: -0.1).validate() }
        #expect(throws: LuttyError.self) { try DateComparison.withinDays(-1).validate() }
        let badPosNode = WorkflowNode(kind: .merge, position: .init(x: .nan, y: 0))
        #expect(throws: LuttyError.self) { try WorkflowGraph(nodes: [input, badPosNode]).validate() }
    }

    // MARK: - 4. Graph Mutations & Tidy Layout

    @Test func graphMutationsAndTidyLayout() throws {
        let stepA = try Self.exposureStep(title: "Step A", value: 0.5)
        let stepB = try Self.saturationStep(title: "Step B", value: 0.4)
        var graph = WorkflowGraph.fromLinear(steps: [stepA])

        let initialEdge = try #require(graph.edges.first)
        let midNode = WorkflowNode(kind: .step(stepB), title: "Mid")
        try graph.insertNode(midNode, ontoEdge: initialEdge.id)
        try graph.validate()

        let linearAfterInsert = try #require(graph.linearEquivalence())
        #expect(linearAfterInsert.map(\.title) == ["Step B", "Step A"])

        // Bypass toggling works on non-input, fails on input.
        let inputID = try #require(graph.inputNode?.id)
        #expect(throws: LuttyError.self) { try graph.setEnabled(false, forNode: inputID) }
        try graph.setEnabled(false, forNode: midNode.id)
        #expect(graph.node(id: midNode.id)?.enabled == false)
        try graph.setEnabled(true, forNode: midNode.id)

        // Duplicating a step clones its AutomationStep with a fresh UUID.
        let dup = try graph.duplicateNode(midNode.id, offset: .init(x: 30, y: 50))
        #expect(dup.id != midNode.id)
        if case .step(let dupStep) = dup.kind {
            #expect(dupStep.id != stepB.id)
            #expect(dupStep.title == stepB.title)
        } else {
            Issue.record("Expected duplicated node to be a step.")
        }
        #expect(throws: LuttyError.self) { _ = try graph.duplicateNode(inputID) }

        // Remove the unconnected duplicate cleanly.
        try graph.deleteNode(dup.id, healConnections: false)

        // Delete midNode with healConnections: true reconnects Input -> Step A.
        try graph.deleteNode(midNode.id, healConnections: true)
        #expect(graph.linearEquivalence()?.map(\.title) == ["Step A"])

        // Delete without healing leaves Step A disconnected.
        let stepANodeID = try #require(graph.nodes.first(where: { !$0.isInput })?.id)
        let extra = WorkflowNode(kind: .step(stepB))
        try graph.addNode(extra)
        try graph.connect(from: stepANodeID, port: .out, to: extra.id)
        try graph.deleteNode(stepANodeID, healConnections: false)
        #expect(graph.edges.isEmpty)
        #expect(throws: LuttyError.self) { try graph.deleteNode(inputID) }

        // Tidy layout places True above False and Switch routes in order above Else.
        let root = WorkflowNode(kind: .input, position: .init(x: 900, y: 500))
        let ifNode = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))), position: .init(x: 100, y: 800))
        let trueChild = WorkflowNode(kind: .exportPreset(.init(presetID: "t")), position: .init(x: 0, y: 900))
        let falseChild = WorkflowNode(kind: .exportPreset(.init(presetID: "f")), position: .init(x: 0, y: 0))
        var branchGraph = WorkflowGraph(
            nodes: [root, ifNode, falseChild, trueChild],
            edges: [
                WorkflowEdge(fromNode: root.id, fromPort: .out, toNode: ifNode.id),
                WorkflowEdge(fromNode: ifNode.id, fromPort: .trueBranch, toNode: trueChild.id),
                WorkflowEdge(fromNode: ifNode.id, fromPort: .falseBranch, toNode: falseChild.id),
            ]
        )
        branchGraph.tidyLayout(horizontalSpacing: 260, verticalSpacing: 140)
        let rootPos = try #require(branchGraph.node(id: root.id)?.position)
        let ifPos = try #require(branchGraph.node(id: ifNode.id)?.position)
        let truePos = try #require(branchGraph.node(id: trueChild.id)?.position)
        let falsePos = try #require(branchGraph.node(id: falseChild.id)?.position)
        #expect(rootPos.x < ifPos.x)
        #expect(ifPos.x < truePos.x)
        #expect(truePos.x == falsePos.x)
        #expect(truePos.y < falsePos.y)
    }

    // MARK: - 5. Compound WorkflowCondition Across All 5 Categories & Missing-Value Semantics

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

        // Category 1: Media Kind & Format
        #expect(WorkflowPredicate.mediaKind(.equals, .video).evaluate(against: richVideo).matched)
        #expect(!WorkflowPredicate.isRAW(true).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.fileExtension(.inSet, [".mov", "MP4"]).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.videoCodec(.equals, ["prores"]).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.videoCodec(.equals, ["prores-422-hq"]).evaluate(against: richVideo).matched)
        #expect(!WorkflowPredicate.videoCodec(.equals, ["hevc"]).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.hasAlpha(false).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.dynamicRange(.equals, [.slog3]).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.dynamicRange(.equals, [.log]).evaluate(against: richVideo).matched)
        #expect(!WorkflowPredicate.dynamicRange(.equals, [.sdrRec709]).evaluate(against: richVideo).matched)

        // Category 2: Geometry & Timing
        #expect(WorkflowPredicate.orientation(.equals, .landscape).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.aspectRatio(.eq(16.0 / 9.0)).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.aspectRatio(.within(target: 1.78, tolerance: 0.02)).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.width(.gte(3840)).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.height(.eq(2160)).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.longEdge(.gte(3840)).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.duration(.between(min: 10, max: 30)).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.frameRate(.gte(50)).evaluate(against: richVideo).matched)

        // Category 3: Metadata & File Filters
        #expect(WorkflowPredicate.filename(.matches("a00?_kyoto_*.mov")).evaluate(against: richVideo).matched)
        #expect(!WorkflowPredicate.filename(.matches("a00?_kyoto_*.mov", caseSensitive: true)).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.folderName(.contains("kyoto")).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.cameraMake(.equals("sony")).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.cameraModel(.prefix("ILCE")).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.lens(.contains("35mm")).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.iso(.gte(3200)).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.captureDate(.withinDays(7)).evaluate(against: richVideo).matched)
        #expect(!WorkflowPredicate.captureDate(.withinDays(2)).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.hasGPS(true).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.placeName(.equals("Kyoto")).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.libraryFilter(.init(preset: "picks")).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.libraryFilter(.init(preset: "Night Clips")).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.libraryFilter(.init(kind: .video, orientation: .landscape, minSeconds: 10, hasAudio: true)).evaluate(against: richVideo).matched)

        // Category 4: Audio & Analysis
        #expect(WorkflowPredicate.hasAudio(true).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.hasSpeech(true).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.integratedLoudnessLUFS(.between(min: -20, max: -12)).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.cullMark(.equals, [.pick]).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.isBestInBurst(true).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.cullQualityScore(.gte(0.8)).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.momentsCount(.gt(0)).evaluate(against: richVideo).matched)

        // Category 5: Edit State
        #expect(WorkflowPredicate.hasStyle(true).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.hasCrop(true).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.hasTimelineEdits(true).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.hasRetouch(true).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.hasSmartMask(true).evaluate(against: richVideo).matched)
        #expect(WorkflowPredicate.isEdited(true).evaluate(against: richVideo).matched)

        // Codec aliases: hevc / h265 / h264 / avc
        let hevc10 = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/h.mp4"), videoCodec: "hevc-10bit")
        #expect(WorkflowPredicate.videoCodec(.equals, ["hevc"]).evaluate(against: hevc10).matched)
        #expect(WorkflowPredicate.videoCodec(.equals, ["h265"]).evaluate(against: hevc10).matched)
        let avc = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/a.mp4"), videoCodec: "avc1")
        #expect(WorkflowPredicate.videoCodec(.equals, ["h264"]).evaluate(against: avc).matched)
        #expect(WorkflowPredicate.videoCodec(.equals, ["avc"]).evaluate(against: avc).matched)

        // Missing-value semantics & .not negation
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

        // .not strictly negates inner.matched
        let notEdited = WorkflowCondition.not(.predicate(.isEdited(true))).evaluate(against: bareStill)
        #expect(notEdited.matched)
        let notReject = WorkflowCondition.not(.predicate(.cullMark(.equals, [.reject]))).evaluate(against: bareStill)
        #expect(notReject.matched)

        // Unread video metadata makes hasAudio missing (nil -> false + missingValue: true).
        let unreadVideo = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/unscanned.mov"))
        let unreadAudio = WorkflowPredicate.hasAudio(false).evaluate(against: unreadVideo)
        #expect(!unreadAudio.matched)
        #expect(unreadAudio.missingValue)
    }

    // MARK: - 6. Branched Dry-Run, Switch, Filter, Merge, Bypass & Execution Parity

    @Test func branchedDryRunAndExecutionParity() async throws {
        let liftStep = try Self.exposureStep(title: "Lift Portrait", value: 0.6)
        let satStep = try Self.saturationStep(title: "Shared Pop", value: 0.35)
        let videoOnlyStep = try Self.videoTimelineStep(title: "Video Split")

        let input = WorkflowNode(kind: .input)
        let filterRejects = WorkflowNode(
            kind: .filter(.not(.predicate(.cullMark(.equals, [.reject])))),
            title: "Skip Rejects"
        )
        let switchKind = WorkflowNode(
            kind: .switchRoute([
                WorkflowRouteCase(
                    label: "Portrait Video",
                    condition: .all([
                        .predicate(.mediaKind(.equals, .video)),
                        .predicate(.orientation(.equals, .portrait)),
                    ])
                ),
                WorkflowRouteCase(
                    label: "Landscape Video",
                    condition: .all([
                        .predicate(.mediaKind(.equals, .video)),
                        .predicate(.orientation(.equals, .landscape)),
                    ])
                ),
            ]),
            title: "Route by Format"
        )
        let portraitStepNode = WorkflowNode(kind: .step(liftStep))
        let reelExport = WorkflowNode(kind: .exportPreset(.init(presetID: "instagram-reel", kind: .video)))
        let landscapeStepNode = WorkflowNode(kind: .step(videoOnlyStep))
        let ytExport = WorkflowNode(kind: .exportPreset(.init(presetID: "youtube-4k", kind: .video)))
        let photoExport = WorkflowNode(kind: .exportPreset(.init(presetID: "high-def-image", kind: .photo)))
        let merge = WorkflowNode(kind: .merge)
        let sharedStepNode = WorkflowNode(kind: .step(satStep))
        let postEditCheck = WorkflowNode(kind: .ifElse(.predicate(.isEdited(true))), title: "Check Edited")
        let finalExport = WorkflowNode(kind: .exportPreset(.init(presetID: "archive", kind: .any)))

        var graph = WorkflowGraph(
            nodes: [
                input, filterRejects, switchKind,
                portraitStepNode, reelExport,
                landscapeStepNode, ytExport,
                photoExport,
                merge, sharedStepNode, postEditCheck, finalExport,
            ],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: filterRejects.id),
                WorkflowEdge(fromNode: filterRejects.id, fromPort: .out, toNode: switchKind.id),
                WorkflowEdge(fromNode: switchKind.id, fromPort: .route(0), toNode: portraitStepNode.id),
                WorkflowEdge(fromNode: portraitStepNode.id, fromPort: .out, toNode: reelExport.id),
                WorkflowEdge(fromNode: reelExport.id, fromPort: .out, toNode: merge.id),
                WorkflowEdge(fromNode: switchKind.id, fromPort: .route(1), toNode: landscapeStepNode.id),
                WorkflowEdge(fromNode: landscapeStepNode.id, fromPort: .out, toNode: ytExport.id),
                WorkflowEdge(fromNode: ytExport.id, fromPort: .out, toNode: merge.id),
                WorkflowEdge(fromNode: switchKind.id, fromPort: .elseBranch, toNode: photoExport.id),
                WorkflowEdge(fromNode: photoExport.id, fromPort: .out, toNode: merge.id),
                WorkflowEdge(fromNode: merge.id, fromPort: .out, toNode: sharedStepNode.id),
                WorkflowEdge(fromNode: sharedStepNode.id, fromPort: .out, toNode: postEditCheck.id),
                WorkflowEdge(fromNode: postEditCheck.id, fromPort: .trueBranch, toNode: finalExport.id),
            ]
        )
        graph.tidyLayout()

        let workflow = AutomationWorkflow(name: "Mixed Pipeline", graph: graph)
        try workflow.validate()
        #expect(workflow.version == AutomationWorkflow.graphVersion)
        // Branched workflow mixing photo & video branches must not force requiresVideo == true unconditionally.
        #expect(!workflow.requiresVideo)

        let portraitVideo = WorkflowMediaContext(
            url: URL(fileURLWithPath: "/tmp/reel.mov"),
            metadata: Self.makeMetadata(width: 1080, height: 1920, duration: 15)
        )
        let landscapeVideo = WorkflowMediaContext(
            url: URL(fileURLWithPath: "/tmp/wide.mov"),
            metadata: Self.makeMetadata(width: 3840, height: 2160, duration: 10)
        )
        let photo = WorkflowMediaContext(
            url: URL(fileURLWithPath: "/tmp/still.jpg"),
            metadata: Self.makeMetadata(width: 4000, height: 3000)
        )
        let rejected = WorkflowMediaContext(
            url: URL(fileURLWithPath: "/tmp/reject.jpg"),
            metadata: Self.makeMetadata(width: 4000, height: 3000),
            mark: .reject
        )

        let report = try WorkflowGraphEvaluator.dryRun(
            workflow: workflow,
            items: [portraitVideo, landscapeVideo, photo, rejected]
        )

        #expect(report.totalItems == 4)
        #expect(report.completedItems == 3)
        #expect(report.filteredOutItems == 1)
        #expect(report.failedItems == 0)
        #expect(report.nodeCounts[input.id] == 4)
        #expect(report.nodeCounts[filterRejects.id] == 4)
        #expect(report.nodeCounts[switchKind.id] == 3)
        #expect(report.portCounts[switchKind.id]?["route:0"] == 1)
        #expect(report.portCounts[switchKind.id]?["route:1"] == 1)
        #expect(report.portCounts[switchKind.id]?["else"] == 1)
        #expect(report.portItems[switchKind.id]?["route:0"] == ["/tmp/reel.mov"])
        #expect(report.portItems[switchKind.id]?["route:1"] == ["/tmp/wide.mov"])
        #expect(report.portItems[switchKind.id]?["else"] == ["/tmp/still.jpg"])
        // Downstream isEdited condition saw the upstream sharedStepNode mutation!
        #expect(report.portCounts[postEditCheck.id]?["true"] == 3)
        #expect(report.nodeCounts[finalExport.id] == 3)

        #expect(report.itemTraces[0].exportTargets.map(\.presetID) == ["instagram-reel", "archive"])
        #expect(report.itemTraces[1].exportTargets.map(\.presetID) == ["youtube-4k", "archive"])
        #expect(report.itemTraces[2].exportTargets.map(\.presetID) == ["high-def-image", "archive"])
        #expect(report.itemTraces[3].droppedByFilterNodeID == filterRejects.id)

        // Real execution via Prepared.applyGraph matches dry-run routing and mutates grades accurately.
        let prepared = try workflow.prepared(availableStyles: [:])
        let portraitExec = try await prepared.applyGraph(to: portraitVideo, sourceDuration: 15)
        #expect(!portraitExec.filteredOut)
        #expect(portraitExec.grade.picture.exposure == 0.6)
        #expect(portraitExec.grade.picture.saturation == 0.35)
        #expect(portraitExec.trace.exportTargets.map(\.presetID) == ["instagram-reel", "archive"])

        let photoExec = try await prepared.applyGraph(to: photo)
        #expect(!photoExec.filteredOut)
        #expect(photoExec.grade.picture.exposure == 0)
        #expect(photoExec.grade.picture.saturation == 0.35)
        #expect(photoExec.trace.exportTargets.map(\.presetID) == ["high-def-image", "archive"])

        let rejectedExec = try await prepared.applyGraph(to: rejected)
        #expect(rejectedExec.filteredOut)
        #expect(rejectedExec.grade.picture.saturation == 0)
        #expect(rejectedExec.trace.droppedByFilterNodeID == filterRejects.id)

        // Bypass behavior: bypassing filter lets reject through; bypassing portraitStep skips lift.
        var bypassedGraph = graph
        try bypassedGraph.setEnabled(false, forNode: filterRejects.id)
        try bypassedGraph.setEnabled(false, forNode: portraitStepNode.id)
        try bypassedGraph.setEnabled(false, forNode: reelExport.id)
        let bypassedWorkflow = AutomationWorkflow(name: "Bypassed", graph: bypassedGraph)
        let bypassReport = try WorkflowGraphEvaluator.dryRun(workflow: bypassedWorkflow, items: [portraitVideo, rejected])
        #expect(bypassReport.filteredOutItems == 0)
        #expect(bypassReport.completedItems == 2)
        #expect(bypassReport.itemTraces[0].exportTargets.map(\.presetID) == ["archive"])
        let bypassExec = try await bypassedWorkflow.prepared(availableStyles: [:]).applyGraph(to: portraitVideo)
        #expect(bypassExec.grade.picture.exposure == 0)
        #expect(bypassExec.grade.picture.saturation == 0.35)
    }

    @Test func dryRunIsolatesPerItemStepErrorsAndSkipsMismatchedExportScopes() throws {
        let videoOnly = try Self.videoTimelineStep(title: "Video Cut")
        let input = WorkflowNode(kind: .input)
        let cutNode = WorkflowNode(kind: .step(videoOnly))
        let photoOnlyExport = WorkflowNode(kind: .exportPreset(.init(presetID: "jpeg-web", kind: .photo)))

        let graph = WorkflowGraph(
            nodes: [input, cutNode, photoOnlyExport],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: cutNode.id),
                WorkflowEdge(fromNode: cutNode.id, fromPort: .out, toNode: photoOnlyExport.id),
            ]
        )
        let workflow = AutomationWorkflow(name: "Isolate", graph: graph)
        let still = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/a.jpg"))
        let video = WorkflowMediaContext(
            url: URL(fileURLWithPath: "/tmp/b.mov"),
            metadata: Self.makeMetadata(width: 1920, height: 1080, duration: 10)
        )

        let report = try WorkflowGraphEvaluator.dryRun(workflow: workflow, items: [still, video])
        #expect(report.totalItems == 2)
        #expect(report.failedItems == 1)
        #expect(report.completedItems == 1)
        #expect(report.itemTraces[0].error != nil)
        #expect(report.itemTraces[1].error == nil)
        #expect(report.itemTraces[1].exportTargets.isEmpty)
        #expect(!report.itemTraces[1].warnings.isEmpty)
    }

    // MARK: - 7. Starter Templates

    @Test func starterTemplatesValidateAndRouteSamples() throws {
        let templates = WorkflowGraph.starterTemplates()
        #expect(templates.count == 3)

        for template in templates {
            try template.validate()
            #expect(template.version == AutomationWorkflow.graphVersion)
            #expect(template.hasGraph)
            #expect(template.hasBranchingGraph)
            // JSON round-trip check
            let data = try JSONEncoder().encode(template)
            let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
            try decoded.validate()
            #expect(decoded.graph == template.graph)
        }

        // Template 1: Portrait -> Reel / Landscape -> YouTube
        let shortPortrait = WorkflowMediaContext(
            url: URL(fileURLWithPath: "/tmp/short_vertical.mov"),
            metadata: Self.makeMetadata(width: 1080, height: 1920, duration: 25)
        )
        let wideVideo = WorkflowMediaContext(
            url: URL(fileURLWithPath: "/tmp/wide.mov"),
            metadata: Self.makeMetadata(width: 3840, height: 2160, duration: 120)
        )
        let r1 = try WorkflowGraphEvaluator.dryRun(workflow: templates[0], items: [shortPortrait, wideVideo])
        #expect(r1.itemTraces[0].exportTargets.map(\.presetID) == ["instagram-reel"])
        #expect(r1.itemTraces[1].exportTargets.map(\.presetID) == ["youtube-4k"])

        // Template 2: RAW Archival Master + JPEG Web
        let rawPhoto = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/IMG_001.ARW"))
        let jpgPhoto = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/IMG_002.JPG"))
        let r2 = try WorkflowGraphEvaluator.dryRun(workflow: templates[1], items: [rawPhoto, jpgPhoto])
        #expect(r2.itemTraces[0].exportTargets.map(\.presetID) == ["high-def-image", "whatsapp"])
        #expect(r2.itemTraces[1].exportTargets.map(\.presetID) == ["whatsapp"])

        // Template 3: Skip Rejects & Denoise Low-Light Clips
        let rejectItem = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/bad.jpg"), mark: .reject)
        let highISOItem = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/night.jpg"), iso: 6400)
        let daylightItem = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/day.jpg"), iso: 100)
        let r3 = try WorkflowGraphEvaluator.dryRun(workflow: templates[2], items: [rejectItem, highISOItem, daylightItem])
        #expect(r3.filteredOutItems == 1)
        #expect(r3.completedItems == 2)
        #expect(r3.itemTraces[0].droppedByFilterNodeID != nil)
        #expect(r3.itemTraces[1].nodeTraces.contains(where: { $0.appliedGradeChange }))
        #expect(!r3.itemTraces[2].nodeTraces.contains(where: { $0.appliedGradeChange }))
    }

    // MARK: - 8. Stage 5 Regression & Edge-Case Coverage

    @Test func v17RetouchOperationsBackwardCompatAndGraphGradeDiff() async throws {
        let spot = try RetouchSpot(center: .init(x: 0.4, y: 0.6), radius: 0.04, sourceOffset: .init(x: 0.1, y: 0.1))
        var after = Grade()
        after.retouchOperations = [.spot(spot)]
        let retouchOpStep = try #require(try AutomationStep.capture(before: Grade(), after: after, title: "Retouch Op"))

        // Linear workflow with retouchOperations stays version 17 and round-trips cleanly.
        let linearV17 = AutomationWorkflow(name: "Retouch Ops Linear", steps: [retouchOpStep])
        #expect(linearV17.version == 17)
        let encoded = try JSONEncoder().encode(linearV17)
        let decoded = try JSONDecoder().decode(AutomationWorkflow.self, from: encoded)
        try decoded.validate()
        #expect(decoded.version == 17)
        #expect(decoded.steps == [retouchOpStep])

        // Same v17 step inside a v18 graph marks appliedGradeChange == true in both dryRun and execute.
        let graph = WorkflowGraph.fromLinear(steps: [retouchOpStep])
        let v18 = AutomationWorkflow(name: "Retouch Ops Graph", graph: graph)
        #expect(v18.version == AutomationWorkflow.graphVersion)

        let still = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/retouch.jpg"))
        let dryReport = try WorkflowGraphEvaluator.dryRun(workflow: v18, items: [still])
        let dryStepTrace = try #require(dryReport.itemTraces.first?.nodeTraces.first(where: { $0.nodeKind == "step" }))
        #expect(dryStepTrace.appliedGradeChange)

        let prepared = try v18.prepared(availableStyles: [:])
        let execResult = try await prepared.applyGraph(to: still)
        let execStepTrace = try #require(execResult.trace.nodeTraces.first(where: { $0.nodeKind == "step" }))
        #expect(execStepTrace.appliedGradeChange)
        #expect(execResult.grade.retouchOperations == [.spot(spot)])
    }

    @Test func preparedApplyGuardsBranchedGraphWhileAllowingLinearEquivalentV18() async throws {
        let step1 = try Self.exposureStep(title: "Lift", value: 0.45)
        let step2 = try Self.saturationStep(title: "Pop", value: 0.25)

        // Branched v18 graph: linear Prepared.apply (both async and sync) must throw LuttyError.
        let input = WorkflowNode(kind: .input)
        let branch = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))))
        let left = WorkflowNode(kind: .step(step1))
        let right = WorkflowNode(kind: .step(step2))
        let branchedGraph = WorkflowGraph(
            nodes: [input, branch, left, right],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: branch.id),
                WorkflowEdge(fromNode: branch.id, fromPort: .trueBranch, toNode: left.id),
                WorkflowEdge(fromNode: branch.id, fromPort: .falseBranch, toNode: right.id),
            ]
        )
        let branchedWorkflow = AutomationWorkflow(name: "Branched Guard", graph: branchedGraph)
        let branchedPrepared = try branchedWorkflow.prepared(availableStyles: [:])
        let sourceURL = URL(fileURLWithPath: "/tmp/sample.jpg")

        #expect(throws: LuttyError.self) {
            _ = try branchedPrepared.apply(to: Grade(), isVideo: false)
        }
        #expect(throws: LuttyError.self) {
            _ = try branchedPrepared.apply(to: Grade(), moments: ClipMoments(), isVideo: false)
        }
        await #expect(throws: LuttyError.self) {
            _ = try await branchedPrepared.apply(to: Grade(), source: sourceURL)
        }
        await #expect(throws: LuttyError.self) {
            _ = try await branchedPrepared.apply(to: Grade(), moments: ClipMoments(), source: sourceURL)
        }

        // Linear-equivalent v18 graph (with top-level steps empty) succeeds via Prepared.apply.
        let linearGraph = WorkflowGraph.fromLinear(steps: [step1, step2])
        let linearV18 = AutomationWorkflow(name: "Linear V18", graph: linearGraph)
        #expect(linearV18.hasGraph)
        #expect(!linearV18.hasBranchingGraph)
        let linearPrepared = try linearV18.prepared(availableStyles: [:])
        let syncGrade = try linearPrepared.apply(to: Grade(), isVideo: false)
        #expect(syncGrade.picture.exposure == 0.45)
        #expect(syncGrade.picture.saturation == 0.25)
        let asyncGrade = try await linearPrepared.apply(to: Grade(), source: sourceURL)
        #expect(asyncGrade.picture.exposure == 0.45)
        #expect(asyncGrade.picture.saturation == 0.25)
    }

    @Test func fromLinearGeneratesDeterministicUUIDs() throws {
        let step1 = try Self.exposureStep(title: "Lift", value: 0.3)
        let step2 = try Self.saturationStep(title: "Pop", value: 0.2)
        let unifyStep = AutomationUnifyStep(title: "Style", change: .style(.noir))

        let g1 = WorkflowGraph.fromLinear(steps: [step1, step2], unify: [unifyStep])
        let g2 = WorkflowGraph.fromLinear(steps: [step1, step2], unify: [unifyStep])
        #expect(g1 == g2)
        #expect(g1.nodes.map(\.id) == g2.nodes.map(\.id))
        #expect(g1.edges.map(\.id) == g2.edges.map(\.id))
        #expect(Set(g1.nodes.map(\.id)).count == g1.nodes.count)
        #expect(Set(g1.edges.map(\.id)).count == g1.edges.count)
    }

    @Test func midChainExportPresetSnapshotsDistinctGrades() async throws {
        let expStep = try Self.exposureStep(title: "Exposure", value: 0.5)
        var contrastAfter = Grade()
        contrastAfter.picture.contrast = 0.4
        let contrastStep = try #require(try AutomationStep.capture(before: Grade(), after: contrastAfter, title: "Contrast"))

        let input = WorkflowNode(kind: .input)
        let step1Node = WorkflowNode(kind: .step(expStep))
        let archivalExport = WorkflowNode(kind: .exportPreset(.init(presetID: "high-def-image", kind: .photo)), title: "Archival")
        let step2Node = WorkflowNode(kind: .step(contrastStep))
        let webExport = WorkflowNode(kind: .exportPreset(.init(presetID: "whatsapp", kind: .photo)), title: "Web")

        let graph = WorkflowGraph(
            nodes: [input, step1Node, archivalExport, step2Node, webExport],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: step1Node.id),
                WorkflowEdge(fromNode: step1Node.id, fromPort: .out, toNode: archivalExport.id),
                WorkflowEdge(fromNode: archivalExport.id, fromPort: .out, toNode: step2Node.id),
                WorkflowEdge(fromNode: step2Node.id, fromPort: .out, toNode: webExport.id),
            ]
        )
        let workflow = AutomationWorkflow(name: "Mid-Chain Exports", graph: graph)
        let prepared = try workflow.prepared(availableStyles: [:])
        let result = try await prepared.applyGraph(to: WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/photo.jpg")))

        #expect(result.scheduledExports.count == 2)
        #expect(result.scheduledExports[0].nodeID == archivalExport.id)
        #expect(result.scheduledExports[0].target.presetID == "high-def-image")
        #expect(result.scheduledExports[0].grade.picture.exposure == 0.5)
        #expect(result.scheduledExports[0].grade.picture.contrast == 0)

        #expect(result.scheduledExports[1].nodeID == webExport.id)
        #expect(result.scheduledExports[1].target.presetID == "whatsapp")
        #expect(result.scheduledExports[1].grade.picture.exposure == 0.5)
        #expect(result.scheduledExports[1].grade.picture.contrast == 0.4)
    }

    @Test func ranEnabledAudioMatchReflectsBypassAndUntakenBranches() async throws {
        let input = WorkflowNode(kind: .input)
        let branch = WorkflowNode(kind: .ifElse(.predicate(.mediaKind(.equals, .video))))
        let audioMatchNode = WorkflowNode(kind: .audioMatch, title: "Match Audio")
        let stepNode = WorkflowNode(kind: .step(try Self.exposureStep()))

        var graph = WorkflowGraph(
            nodes: [input, branch, audioMatchNode, stepNode],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: branch.id),
                WorkflowEdge(fromNode: branch.id, fromPort: .trueBranch, toNode: audioMatchNode.id),
                WorkflowEdge(fromNode: branch.id, fromPort: .falseBranch, toNode: stepNode.id),
            ]
        )

        let video = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/clip.mov"))
        let photo = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/still.jpg"))

        let workflow = AutomationWorkflow(name: "AudioMatch Routing", graph: graph)
        let prepared = try workflow.prepared(availableStyles: [:])

        let videoExec = try await prepared.applyGraph(to: video)
        #expect(videoExec.trace.ranEnabledAudioMatch)

        let photoExec = try await prepared.applyGraph(to: photo)
        #expect(!photoExec.trace.ranEnabledAudioMatch)

        // Bypassing the audioMatch node sets ranEnabledAudioMatch == false even on the video branch.
        try graph.setEnabled(false, forNode: audioMatchNode.id)
        let bypassedWorkflow = AutomationWorkflow(name: "AudioMatch Bypassed", graph: graph)
        let bypassedExec = try await bypassedWorkflow.prepared(availableStyles: [:]).applyGraph(to: video)
        #expect(!bypassedExec.trace.ranEnabledAudioMatch)
    }

    @Test func unknownStepKeysAndMismatchedTopLevelStepsRejected() throws {
        // Unknown key inside WorkflowNode.Kind.step rejected on decode.
        let step = try Self.exposureStep()
        let node = WorkflowNode(kind: .step(step))
        let encodedNode = try JSONEncoder().encode(node)
        var rawNode = try #require(try JSONSerialization.jsonObject(with: encodedNode) as? [String: Any])
        var rawKind = try #require(rawNode["kind"] as? [String: Any])
        var rawStep = try #require(rawKind["step"] as? [String: Any])
        rawStep["unexpectedExtraField"] = 123
        rawKind["step"] = rawStep
        rawNode["kind"] = rawKind
        let tamperedNodeData = try JSONSerialization.data(withJSONObject: rawNode)
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(WorkflowNode.self, from: tamperedNodeData)
        }

        // Input-only graph with non-empty top-level steps rejected by validate().
        let inputOnlyGraph = WorkflowGraph(nodes: [WorkflowNode(kind: .input)], edges: [])
        let inputOnlyWorkflow = AutomationWorkflow(name: "Input Only", steps: [step], graph: inputOnlyGraph)
        #expect(throws: LuttyError.self) {
            try inputOnlyWorkflow.validate()
        }

        // Mismatched top-level steps on a graph workflow rejected by validate().
        let otherStep = try Self.saturationStep()
        let linearGraph = WorkflowGraph.fromLinear(steps: [step])
        let mismatched = AutomationWorkflow(name: "Mismatched Steps", steps: [otherStep], graph: linearGraph)
        #expect(throws: LuttyError.self) {
            try mismatched.validate()
        }
    }

    @Test func momentsCountPropagationAndPostStepFilterDiscard() async throws {
        let moment = try Moment(
            sourceTime: CMTime(seconds: 2, preferredTimescale: 600),
            sourceStart: CMTime(seconds: 1, preferredTimescale: 600),
            sourceEnd: CMTime(seconds: 3, preferredTimescale: 600),
            origin: .user,
            score: 1.0,
            reasons: [],
            state: .kept
        )
        var afterMoments = ClipMoments()
        try afterMoments.upsert(moment)
        let addMomentStep = try #require(try AutomationStep.capture(
            before: Grade(),
            after: Grade(),
            title: "Add Moment",
            moments: (before: ClipMoments(), after: afterMoments)
        ))

        let input = WorkflowNode(kind: .input)
        let addMomentNode = WorkflowNode(kind: .step(addMomentStep))
        let checkMoments = WorkflowNode(kind: .ifElse(.predicate(.momentsCount(.gt(0)))), title: "Has Moments?")
        let trueExport = WorkflowNode(kind: .exportPreset(.init(presetID: "youtube-4k", kind: .video)))
        let falseExport = WorkflowNode(kind: .exportPreset(.init(presetID: "instagram-reel", kind: .video)))

        let momentsGraph = WorkflowGraph(
            nodes: [input, addMomentNode, checkMoments, trueExport, falseExport],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: addMomentNode.id),
                WorkflowEdge(fromNode: addMomentNode.id, fromPort: .out, toNode: checkMoments.id),
                WorkflowEdge(fromNode: checkMoments.id, fromPort: .trueBranch, toNode: trueExport.id),
                WorkflowEdge(fromNode: checkMoments.id, fromPort: .falseBranch, toNode: falseExport.id),
            ]
        )
        let momentsWorkflow = AutomationWorkflow(name: "Moment Propagation", graph: momentsGraph)
        let videoCtx = WorkflowMediaContext(
            url: URL(fileURLWithPath: "/tmp/clip.mov"),
            metadata: Self.makeMetadata(width: 1920, height: 1080, duration: 10)
        )

        // Dry-run sees the added moment and routes to trueBranch.
        let dryReport = try WorkflowGraphEvaluator.dryRun(workflow: momentsWorkflow, items: [videoCtx])
        #expect(dryReport.itemTraces.first?.exportTargets.map(\.presetID) == ["youtube-4k"])

        // Execute also sees the added moment and routes to trueBranch.
        let execResult = try await momentsWorkflow.prepared(availableStyles: [:]).applyGraph(
            to: videoCtx,
            exactSourceDuration: CMTime(seconds: 10, preferredTimescale: 600),
            shotMatchCache: nil
        )
        #expect(execResult.moments.moments.count == 1)
        #expect(execResult.trace.exportTargets.map(\.presetID) == ["youtube-4k"])

        // Input -> Step(Exposure) -> Export -> Filter(false) discards mutations and returns originalGrade.
        let expStep = try Self.exposureStep(title: "Pre-Filter Lift", value: 0.75)
        let fInput = WorkflowNode(kind: .input)
        let fStep = WorkflowNode(kind: .step(expStep))
        let fExport = WorkflowNode(kind: .exportPreset(.init(presetID: "whatsapp", kind: .photo)))
        let fDrop = WorkflowNode(kind: .filter(.predicate(.isRAW(true))))
        let filterGraph = WorkflowGraph(
            nodes: [fInput, fStep, fExport, fDrop],
            edges: [
                WorkflowEdge(fromNode: fInput.id, fromPort: .out, toNode: fStep.id),
                WorkflowEdge(fromNode: fStep.id, fromPort: .out, toNode: fExport.id),
                WorkflowEdge(fromNode: fExport.id, fromPort: .out, toNode: fDrop.id),
            ]
        )
        let filterWorkflow = AutomationWorkflow(name: "Post-Step Filter", graph: filterGraph)
        var initialGrade = Grade()
        initialGrade.picture.warmth = 0.1
        let stillCtx = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/plain.jpg"), grade: initialGrade)
        let dropped = try await filterWorkflow.prepared(availableStyles: [:]).applyGraph(to: stillCtx)
        #expect(dropped.filteredOut)
        #expect(dropped.grade.picture.exposure == 0)
        #expect(dropped.grade.picture.warmth == 0.1)
        #expect(dropped.scheduledExports.isEmpty)
        #expect(dropped.trace.droppedByFilterNodeID == fDrop.id)
    }

    @Test func baselineIsEditedSwitchBypassDeleteHealAndSchemaRoundTrips() throws {
        // 1. Unedited Apple Log clip reports isEdited(false) == true when baselineInput == .appleLog.
        var appleLogGrade = Grade()
        appleLogGrade.input = .appleLog
        let uneditedAppleLog = WorkflowMediaContext(
            url: URL(fileURLWithPath: "/tmp/iphone_log.mov"),
            grade: appleLogGrade,
            baselineInput: .appleLog,
            baselineAutoMode: .folderDefault
        )
        #expect(WorkflowPredicate.isEdited(false).evaluate(against: uneditedAppleLog).matched)
        #expect(!WorkflowPredicate.isEdited(true).evaluate(against: uneditedAppleLog).matched)

        // 2. Bypassed switchRoute falls through to .route(1) when .elseBranch and .route(0) are unwired.
        let sInput = WorkflowNode(kind: .input)
        let sSwitch = WorkflowNode(
            kind: .switchRoute([
                WorkflowRouteCase(label: "Case 0", condition: .predicate(.isRAW(true))),
                WorkflowRouteCase(label: "Case 1", condition: .predicate(.isRAW(false))),
            ]),
            enabled: false
        )
        let route1Export = WorkflowNode(kind: .exportPreset(.init(presetID: "whatsapp", kind: .photo)))
        let switchBypassGraph = WorkflowGraph(
            nodes: [sInput, sSwitch, route1Export],
            edges: [
                WorkflowEdge(fromNode: sInput.id, fromPort: .out, toNode: sSwitch.id),
                WorkflowEdge(fromNode: sSwitch.id, fromPort: .route(1), toNode: route1Export.id),
            ]
        )
        let switchWorkflow = AutomationWorkflow(name: "Switch Bypass", graph: switchBypassGraph)
        let switchReport = try WorkflowGraphEvaluator.dryRun(
            workflow: switchWorkflow,
            items: [WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/img.jpg"))]
        )
        #expect(switchReport.itemTraces.first?.exportTargets.map(\.presetID) == ["whatsapp"])

        // 3. deleteNode healing onto .merge downstream vs non-merge downstream.
        let mInput = WorkflowNode(kind: .input)
        let mIf = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))))
        let mMidMerge = WorkflowNode(kind: .merge, title: "Mid Merge")
        let mEndMerge = WorkflowNode(kind: .merge, title: "End Merge")
        var mergeHealGraph = WorkflowGraph(
            nodes: [mInput, mIf, mMidMerge, mEndMerge],
            edges: [
                WorkflowEdge(fromNode: mInput.id, fromPort: .out, toNode: mIf.id),
                WorkflowEdge(fromNode: mIf.id, fromPort: .trueBranch, toNode: mMidMerge.id),
                WorkflowEdge(fromNode: mIf.id, fromPort: .falseBranch, toNode: mMidMerge.id),
                WorkflowEdge(fromNode: mMidMerge.id, fromPort: .out, toNode: mEndMerge.id),
            ]
        )
        try mergeHealGraph.deleteNode(mMidMerge.id, healConnections: true)
        #expect(mergeHealGraph.edges.filter { $0.toNode == mEndMerge.id }.count == 2)

        let nmInput = WorkflowNode(kind: .input)
        let nmIf = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))))
        let nmMidMerge = WorkflowNode(kind: .merge)
        let nmNonMerge = WorkflowNode(kind: .step(try Self.exposureStep()))
        var nonMergeHealGraph = WorkflowGraph(
            nodes: [nmInput, nmIf, nmMidMerge, nmNonMerge],
            edges: [
                WorkflowEdge(fromNode: nmInput.id, fromPort: .out, toNode: nmIf.id),
                WorkflowEdge(fromNode: nmIf.id, fromPort: .trueBranch, toNode: nmMidMerge.id),
                WorkflowEdge(fromNode: nmIf.id, fromPort: .falseBranch, toNode: nmMidMerge.id),
                WorkflowEdge(fromNode: nmMidMerge.id, fromPort: .out, toNode: nmNonMerge.id),
            ]
        )
        // Downstream is non-merge with 2 incoming wires on deleted merge: must stay valid and NOT fan-in onto non-merge.
        try nonMergeHealGraph.deleteNode(nmMidMerge.id, healConnections: true)
        try nonMergeHealGraph.validate()
        #expect(nonMergeHealGraph.edges.filter { $0.toNode == nmNonMerge.id }.isEmpty)

        // 4. Full JSON round-trip for DateComparison, WorkflowLibraryFilterSpec, WorkflowRouteCase,
        // WorkflowExportTarget, and StringComparison(caseSensitive: true).
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let d1 = Date(timeIntervalSince1970: 1_700_000_000)
        let d2 = Date(timeIntervalSince1970: 1_750_000_000)
        for cmp in [DateComparison.before(d1), .after(d1), .between(start: d1, end: d2), .withinDays(14)] {
            let data = try encoder.encode(cmp)
            #expect(try decoder.decode(DateComparison.self, from: data) == cmp)
        }
        let libSpec = WorkflowLibraryFilterSpec(
            preset: "picks",
            search: "kyoto",
            kind: .video,
            mark: .pick,
            orientation: .landscape,
            minSeconds: 2,
            maxSeconds: 60,
            hasAudio: true,
            hdr: false,
            hasLocation: true,
            flag: .tooShort,
            moments: .hasMoments
        )
        #expect(try decoder.decode(WorkflowLibraryFilterSpec.self, from: try encoder.encode(libSpec)) == libSpec)

        let routeCase = WorkflowRouteCase(label: "Sony RAW", condition: .predicate(.cameraMake(.equals("Sony", caseSensitive: true))))
        #expect(try decoder.decode(WorkflowRouteCase.self, from: try encoder.encode(routeCase)) == routeCase)

        let exportTarget = WorkflowExportTarget(
            presetID: "instagram-feed",
            kind: .photo,
            aspect: "keep",
            includeLocation: true,
            settings: ["quality": "92"]
        )
        #expect(try decoder.decode(WorkflowExportTarget.self, from: try encoder.encode(exportTarget)) == exportTarget)

        let strCmp = StringComparison(op: .matches, value: "IMG_*.ARW", caseSensitive: true)
        #expect(try decoder.decode(StringComparison.self, from: try encoder.encode(strCmp)) == strCmp)
    }

    @Test func executeStopAfterNodeIDReturnsIntermediateGradeAndDryRunMergingMatchesSinglePass() async throws {
        let step1 = try Self.exposureStep(title: "Exposure", value: 0.4)
        let step2 = try Self.saturationStep(title: "Saturation", value: 0.35)
        var contrastAfter = Grade()
        contrastAfter.picture.contrast = 0.5
        let step3 = try #require(try AutomationStep.capture(before: Grade(), after: contrastAfter, title: "Contrast"))

        let input = WorkflowNode(kind: .input)
        let branch = WorkflowNode(kind: .ifElse(.predicate(.isRAW(true))), title: "RAW?")
        let n1 = WorkflowNode(kind: .step(step1))
        let n2 = WorkflowNode(kind: .step(step2))
        let nFalse = WorkflowNode(kind: .step(step3))

        let graph = WorkflowGraph(
            nodes: [input, branch, n1, n2, nFalse],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: branch.id),
                WorkflowEdge(fromNode: branch.id, fromPort: .trueBranch, toNode: n1.id),
                WorkflowEdge(fromNode: n1.id, fromPort: .out, toNode: n2.id),
                WorkflowEdge(fromNode: branch.id, fromPort: .falseBranch, toNode: nFalse.id),
            ]
        )
        let workflow = AutomationWorkflow(name: "StopAfter & Merge", graph: graph)
        let prepared = try workflow.prepared(availableStyles: [:])

        let rawCtx = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/shot.arw"))
        let jpgCtx = WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/shot.jpg"))

        // Stopping at `.input` returns unmodified baseGrade.
        let atInput = try await prepared.applyGraph(to: rawCtx, stopAfterNodeID: input.id)
        #expect(atInput.trace.visitedNodeIDs == [input.id])
        #expect(atInput.grade.picture.exposure == 0 && atInput.grade.picture.saturation == 0)

        // Stopping at upstream step `n1` applies `step1` ONLY (not downstream `step2`).
        let atN1 = try await prepared.applyGraph(to: rawCtx, stopAfterNodeID: n1.id)
        #expect(atN1.trace.visitedNodeIDs == [input.id, branch.id, n1.id])
        #expect(atN1.grade.picture.exposure == 0.4)
        #expect(atN1.grade.picture.saturation == 0)

        // Stopping at unreached branch node `nFalse` for a RAW item does not contain `nFalse` in visitedNodeIDs.
        let atUnreached = try await prepared.applyGraph(to: rawCtx, stopAfterNodeID: nFalse.id)
        #expect(!atUnreached.trace.visitedNodeIDs.contains(nFalse.id))
        #expect(atUnreached.grade.picture.contrast == 0)

        // WorkflowDryRunReport.empty + merging chunk reports equals single-pass dryRun exactly.
        let allItems = [
            rawCtx,
            jpgCtx,
            WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/shot2.dng")),
            WorkflowMediaContext(url: URL(fileURLWithPath: "/tmp/shot2.png")),
        ]
        let singlePass = try WorkflowGraphEvaluator.dryRun(workflow: workflow, items: allItems)
        let chunk1 = try WorkflowGraphEvaluator.dryRun(workflow: workflow, items: Array(allItems[0..<2]))
        let chunk2 = try WorkflowGraphEvaluator.dryRun(workflow: workflow, items: Array(allItems[2..<4]))
        let merged = WorkflowDryRunReport.empty.merging(chunk1).merging(chunk2)
        #expect(merged == singlePass)

        // usesBurstGrouping detects .isBestInBurst across nested conditions and returns false otherwise.
        #expect(!graph.usesBurstGrouping)
        let burstGraph = WorkflowGraph(
            nodes: [
                WorkflowNode(kind: .input),
                WorkflowNode(kind: .filter(.not(.predicate(.isBestInBurst(false))))),
            ]
        )
        #expect(burstGraph.usesBurstGrouping)
    }

    // MARK: - 9. UX-241 / UX-242 Core Sentence Formatter, Switch Port Summary & Batch Consequence

    @Test func conditionSentenceFormatterAndLiveEvaluationSummary() throws {
        // Core plain-English sentences using UX-001 glossary terms.
        #expect(WorkflowPredicate.orientation(.equals, .portrait).sentence == "Orientation is Portrait")
        #expect(WorkflowPredicate.duration(.lt(60)).sentence == "Duration is under 60 s")
        #expect(WorkflowPredicate.cullMark(.equals, [.pick]).sentence == "Cull Mark is Pick")
        #expect(WorkflowPredicate.dynamicRange(.inSet, [.hdrHLG, .hdrPQ]).sentence == "Input Profile is HDR HLG or HDR PQ")
        #expect(WorkflowPredicate.cullQualityScore(.gte(0.7)).sentence == "Score is at least 0.70")
        #expect(WorkflowPredicate.integratedLoudnessLUFS(.lt(-24)).sentence == "Audio Loudness is under -24 LUFS")
        #expect(WorkflowPredicate.isRAW(true).sentence == "Is RAW")

        // Group headers match UX-241 wording.
        #expect(WorkflowCondition.allGroupHeader == "Match all of these")
        #expect(WorkflowCondition.anyGroupHeader == "Match any of these")
        #expect(WorkflowCondition.noneGroupHeader == "Match none of these")

        let compound: WorkflowCondition = .all([
            .predicate(.orientation(.equals, .portrait)),
            .predicate(.duration(.lt(60))),
        ])
        #expect(compound.sentence == "Orientation is Portrait and Duration is under 60 s")
        #expect(compound.summary == compound.sentence)
        #expect(WorkflowCondition.not(.predicate(.cullMark(.equals, [.reject]))).sentence == "not (Cull Mark is Reject)")

        // Analysis-dependent field metadata flags.
        #expect(WorkflowPredicate.integratedLoudnessLUFS(.lt(-20)).needsAnalysis)
        #expect(WorkflowPredicate.hasSpeech(true).needsAnalysis)
        #expect(WorkflowPredicate.cullQualityScore(.gte(0.5)).needsAnalysis)
        #expect(WorkflowPredicate.momentsCount(.gt(0)).needsAnalysis)
        #expect(WorkflowPredicate.cameraModel(.contains("A7")).needsAnalysis)
        #expect(WorkflowPredicate.placeName(.contains("Kyoto")).needsAnalysis)
        #expect(!WorkflowPredicate.orientation(.equals, .portrait).needsAnalysis)
        #expect(!WorkflowPredicate.duration(.lt(60)).needsAnalysis)
        #expect(WorkflowPredicate.integratedLoudnessLUFS(.lt(-20)).missingExplanation.contains("evaluates as unavailable"))

        // Live current-file evaluation summary format.
        let landscapeLongVideo = WorkflowMediaContext(
            url: URL(fileURLWithPath: "/tmp/clip.mov"),
            metadata: Self.makeMetadata(width: 1920, height: 1080, duration: 134)
        )
        let evalLine = compound.liveEvaluationSummary(for: landscapeLongVideo)
        #expect(evalLine == "This file: Landscape · 2:14 → False (goes to the False branch)")

        let shortPortrait = WorkflowMediaContext(
            url: URL(fileURLWithPath: "/tmp/reel.mov"),
            metadata: Self.makeMetadata(width: 1080, height: 1920, duration: 30)
        )
        let trueLine = compound.liveEvaluationSummary(for: shortPortrait)
        #expect(trueLine == "This file: Portrait · 30 s → True (goes to the True branch)")
    }

    @Test func switchPortSummaryReplacesGenericCaseLabelsAndFormatsBatchConsequence() throws {
        let genericCase1 = WorkflowRouteCase(
            label: "Case 1",
            condition: .predicate(.orientation(.equals, .portrait))
        )
        let genericCase2 = WorkflowRouteCase(
            label: "  ",
            condition: .predicate(.isRAW(true))
        )
        let customCase = WorkflowRouteCase(
            label: "Portrait",
            condition: .predicate(.orientation(.equals, .portrait))
        )
        let landscapeCase = WorkflowRouteCase(
            label: "Landscape",
            condition: .predicate(.orientation(.equals, .landscape))
        )

        #expect(genericCase1.hasGenericLabel)
        #expect(genericCase1.portSummary == "Orientation is Portrait")
        #expect(genericCase2.hasGenericLabel)
        #expect(genericCase2.portSummary == "Is RAW")
        #expect(!customCase.hasGenericLabel)
        #expect(customCase.portSummary == "Portrait")

        let switchGenericNode = WorkflowNode(kind: .switchRoute([genericCase1, genericCase2]))
        #expect(switchGenericNode.portDisplayLabel(for: .route(0)) == "Orientation is Portrait")
        #expect(switchGenericNode.portDisplayLabel(for: .route(1)) == "Is RAW")
        #expect(switchGenericNode.portDisplayLabel(for: .elseBranch) == "Else")

        // Build a branched graph and verify nodeSentenceSummaries, branchDryRunSummary, and Batch consequence line.
        let input = WorkflowNode(kind: .input)
        let router = WorkflowNode(kind: .switchRoute([customCase, landscapeCase]), title: "Shape Router")
        let reelExport = WorkflowNode(kind: .exportPreset(.init(presetID: "instagram-reel", kind: .video)))
        let ytExport = WorkflowNode(kind: .exportPreset(.init(presetID: "youtube-4k", kind: .video)))
        let graph = WorkflowGraph(
            nodes: [input, router, reelExport, ytExport],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: router.id),
                WorkflowEdge(fromNode: router.id, fromPort: .route(0), toNode: reelExport.id),
                WorkflowEdge(fromNode: router.id, fromPort: .route(1), toNode: ytExport.id),
            ]
        )
        let workflow = AutomationWorkflow(name: "Sort by Shape", graph: graph)
        #expect(graph.nodeSentenceSummaries[router.id] == "Portrait · Landscape · Else")

        let portrait = WorkflowMediaContext(
            url: URL(fileURLWithPath: "/tmp/p.mov"),
            metadata: Self.makeMetadata(width: 1080, height: 1920, duration: 20)
        )
        let landscape = WorkflowMediaContext(
            url: URL(fileURLWithPath: "/tmp/l.mov"),
            metadata: Self.makeMetadata(width: 3840, height: 2160, duration: 90)
        )
        let report = try WorkflowGraphEvaluator.dryRun(workflow: workflow, items: [portrait, landscape])

        #expect(graph.branchDryRunSummary(for: router, in: report) == "2 in → Portrait 1 · Landscape 1")
        let consequence = graph.batchBranchConsequenceSummary(
            workflowName: workflow.name,
            report: report,
            presetTitle: { id in
                switch id {
                case "instagram-reel": "Reel"
                case "youtube-4k": "YouTube 4K"
                default: id
                }
            }
        )
        #expect(consequence == "Apply 'Sort by Shape' to 2: Portrait (1) → Reel · Landscape (1) → YouTube 4K")
    }
}

// MARK: - Media Inspection & End-to-End Branched Execution Test

@Suite(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct WorkflowGraphTestsMedia {
    private static func writePNGWithEXIF(
        to url: URL,
        width: Int,
        height: Int,
        iso: Int,
        lens: String,
        make: String,
        model: String,
        latitude: Double,
        longitude: Double
    ) throws {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw LuttyError.message("Could not create CGContext.")
        }
        ctx.setFillColor(red: 0.4, green: 0.6, blue: 0.8, alpha: 0.9)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Could not create PNG destination.")
        }
        let properties: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifISOSpeedRatings: [iso],
                kCGImagePropertyExifLensModel: lens,
            ],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: make,
                kCGImagePropertyTIFFModel: model,
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: abs(latitude),
                kCGImagePropertyGPSLatitudeRef: latitude >= 0 ? "N" : "S",
                kCGImagePropertyGPSLongitude: abs(longitude),
                kCGImagePropertyGPSLongitudeRef: longitude >= 0 ? "E" : "W",
            ],
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw LuttyError.message("Could not finalize PNG.")
        }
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

        try Self.writePNGWithEXIF(
            to: highISOPNG,
            width: 36,
            height: 64,
            iso: 6400,
            lens: "FE 50mm F1.2 GM",
            make: "Sony",
            model: "ILCE-7M4",
            latitude: 35.6762,
            longitude: 139.6503
        )
        try Self.writePNGWithEXIF(
            to: cleanPNG,
            width: 64,
            height: 36,
            iso: 100,
            lens: "FE 24mm F1.4 GM",
            make: "Sony",
            model: "ILCE-7M4",
            latitude: 35.6762,
            longitude: 139.6503
        )
        try await writeTestVideo(to: clipMOV, width: 64, height: 36, frameRate: .rate30, frameCount: 30)

        // Seed cached MomentAnalyzer speech signal + CullAnalysis scores with zero Vision/SoundAnalysis execution.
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
        if let fp1 = SourceFingerprint(highISOPNG.standardizedFileURL),
           let key1 = CullAnalyzer.cacheKey(for: fp1, inputProfile: .display),
           let fp2 = SourceFingerprint(cleanPNG.standardizedFileURL),
           let key2 = CullAnalyzer.cacheKey(for: fp2, inputProfile: .display) {
            let analysis1 = CullAnalysis(
                sharpnessScore: 0.9,
                isBlurry: false,
                clippedHighlights: 0,
                crushedShadows: 0,
                meanLuminance: 0.5,
                isOverexposed: false,
                isUnderexposed: false,
                compositeScore: 0.92,
                featurePrintData: fpVector
            )
            let analysis2 = CullAnalysis(
                sharpnessScore: 0.7,
                isBlurry: false,
                clippedHighlights: 0,
                crushedShadows: 0,
                meanLuminance: 0.5,
                isOverexposed: false,
                isUnderexposed: false,
                compositeScore: 0.61,
                featurePrintData: fpVector
            )
            let gen = try cache.generation()
            try cache.put([
                (key1, try JSONEncoder().encode(analysis1)),
                (key2, try JSONEncoder().encode(analysis2)),
            ], generation: gen)
        }

        var savedPlaces = MediaPlaces.SavedNames()
        if let coord = MediaPlaces.RoundedCoordinate(latitude: 35.6762, longitude: 139.6503) {
            savedPlaces.setName("Tokyo", for: coord)
        }

        let inspected = await WorkflowMediaContext.inspectBatch(
            [
                (url: highISOPNG, grade: Grade(), moments: ClipMoments(), mark: .pick),
                (url: cleanPNG, grade: Grade(), moments: ClipMoments(), mark: .unmarked),
                (url: clipMOV, grade: Grade(), moments: ClipMoments(), mark: .pick),
            ],
            savedPlaceNames: savedPlaces,
            cache: cache
        )

        let ctxHighISO = try #require(inspected[highISOPNG])
        let ctxClean = try #require(inspected[cleanPNG])
        let ctxVideo = try #require(inspected[clipMOV])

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
        let inputs = [highISOPNG, cleanPNG, clipMOV].map { url in
            (url: url, grade: Grade(), moments: ClipMoments(), mark: inspected[url]?.mark ?? .unmarked)
        }
        for predicate in predicates {
            let narrow = await WorkflowMediaContext.inspectBatch(inputs, savedPlaceNames: savedPlaces, cache: cache,
                                                                 facts: predicate.requiredFacts)
            for url in inputs.map(\.url) {
                let full = try #require(inspected[url]), reduced = try #require(narrow[url])
                #expect(predicate.evaluate(against: reduced) == predicate.evaluate(against: full))
                #expect(predicate.observedFactText(in: reduced) == predicate.observedFactText(in: full))
            }
        }

        // Build a branched workflow and execute via Prepared.applyGraph.
        var denoiseGrade = Grade()
        denoiseGrade.picture.noiseReduction = 0.5
        let denoiseStep = try #require(try AutomationStep.capture(before: Grade(), after: denoiseGrade, title: "Denoise"))

        var warmGrade = Grade()
        warmGrade.picture.warmth = 0.25
        let warmStep = try #require(try AutomationStep.capture(before: Grade(), after: warmGrade, title: "Warm Video"))

        let input = WorkflowNode(kind: .input)
        let route = WorkflowNode(kind: .ifElse(.predicate(.mediaKind(.equals, .video))))
        let videoStepNode = WorkflowNode(kind: .step(warmStep))
        let videoExport = WorkflowNode(kind: .exportPreset(.init(presetID: "youtube-4k", kind: .video)))
        let isoBranch = WorkflowNode(kind: .ifElse(.predicate(.iso(.gte(3200)))))
        let denoiseNode = WorkflowNode(kind: .step(denoiseStep))
        let photoExport = WorkflowNode(kind: .exportPreset(.init(presetID: "high-def-image", kind: .photo)))

        let graph = WorkflowGraph(
            nodes: [input, route, videoStepNode, videoExport, isoBranch, denoiseNode, photoExport],
            edges: [
                WorkflowEdge(fromNode: input.id, fromPort: .out, toNode: route.id),
                WorkflowEdge(fromNode: route.id, fromPort: .trueBranch, toNode: videoStepNode.id),
                WorkflowEdge(fromNode: videoStepNode.id, fromPort: .out, toNode: videoExport.id),
                WorkflowEdge(fromNode: route.id, fromPort: .falseBranch, toNode: isoBranch.id),
                WorkflowEdge(fromNode: isoBranch.id, fromPort: .trueBranch, toNode: denoiseNode.id),
                WorkflowEdge(fromNode: denoiseNode.id, fromPort: .out, toNode: photoExport.id),
            ]
        )

        let workflow = AutomationWorkflow(name: "Media Branched", graph: graph)
        let prepared = try workflow.prepared(availableStyles: [:])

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

    @Test func inspectBatchPopulatesCachedIntegratedLUFSWithoutPCMDecode() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "LuttyWorkflowGraphLUFS-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let sampleRate: Double = 48_000
        let seconds: Double = 1.0
        let frames = Int((seconds * sampleRate).rounded())
        let duration = CMTime(value: CMTimeValue(frames), timescale: CMTimeScale(sampleRate))

        let videoOnlyURL = dir.appending(path: "video.mp4")
        try await writeTestVideo(to: videoOnlyURL, width: 64, height: 36, frameRate: .rate30, frameCount: 30)

        let audioCAF = dir.appending(path: "tone.caf")
        let layout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_Stereo))
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channelLayout: layout)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = buffer.frameCapacity
        let channels = try #require(buffer.floatChannelData)
        for ch in 0..<2 {
            for frame in 0..<frames {
                channels[ch][frame] = Float(0.15 * sin(2.0 * .pi * 997.0 * Double(frame) / sampleRate))
            }
        }
        do {
            let file = try AVAudioFile(forWriting: audioCAF, settings: format.settings)
            try file.write(from: buffer)
        }

        let composition = AVMutableComposition()
        let vAsset = AVURLAsset(url: videoOnlyURL)
        let vIn = try #require(try await vAsset.loadTracks(withMediaType: .video).first)
        let vOut = try #require(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        let vDur = try await vAsset.load(.duration)
        try vOut.insertTimeRange(CMTimeRange(start: .zero, duration: min(duration, vDur)), of: vIn, at: .zero)

        let aAsset = AVURLAsset(url: audioCAF)
        let aIn = try #require(try await aAsset.loadTracks(withMediaType: .audio).first)
        let aOut = try #require(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        let aDur = try await aAsset.load(.duration)
        try aOut.insertTimeRange(CMTimeRange(start: .zero, duration: min(duration, aDur)), of: aIn, at: .zero)

        let movURL = dir.appending(path: "tone_clip.mov")
        let exportSession = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
        exportSession.outputURL = movURL
        exportSession.outputFileType = .mov
        await exportSession.export()
        guard exportSession.status == .completed else {
            throw exportSession.error ?? LuttyError.message("Failed to export synthetic audio-video MOV.")
        }

        // Before profiling (cache cold), inspectBatch must NOT decode PCM (integratedLUFS stays nil).
        let cold = await WorkflowMediaContext.inspectBatch(
            [(url: movURL, grade: Grade(), moments: ClipMoments(), mark: .unmarked)],
            cache: cache
        )
        #expect(cold[movURL]?.integratedLUFS == nil)

        // Seed the AudioMatchProfiler cache on the synthetic clip.
        let profiled = try await AudioMatchProfiler.profile(url: movURL, cache: cache)
        let expectedLUFS = try #require(profiled.profile.integratedLUFS)
        #expect(expectedLUFS.isFinite)

        // Now inspectBatch reads cached integratedLUFS with zero PCM decode.
        let warm = await WorkflowMediaContext.inspectBatch(
            [(url: movURL, grade: Grade(), moments: ClipMoments(), mark: .unmarked)],
            cache: cache
        )
        let observedLUFS = try #require(warm[movURL]?.integratedLUFS)
        #expect(abs(observedLUFS - expectedLUFS) < 0.01)

        let narrow = await WorkflowMediaContext.inspectBatch(
            [(url: movURL, grade: Grade(), moments: ClipMoments(), mark: .unmarked)],
            cache: cache,
            facts: WorkflowPredicate.integratedLoudnessLUFS(.gt(-20)).requiredFacts
        )
        #expect(narrow[movURL]?.integratedLUFS == observedLUFS)
    }
}

import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

private struct AutomationCodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

public struct AutomationWorkflow: Codable, Identifiable, Sendable {
    public static let fileSizeLimit = 8 * 1024 * 1024
    public static let stepLimit = 1_000
    /// The newest workflow format this build reads. Version 2 adds `unify` steps. Version 3 adds the content records
    /// of LUTs that darktable and RawTherapee presets reference. Version 4 adds moment operations.
    /// Version 5 adds saved Personal Auto offset changes. Version 6 adds per-source Enhance requests.
    /// Version 7 adds changes to still-image retouch spots. Version 8 adds timeline speed and hold changes.
    /// Version 9 adds optional exact per-shot Picture deltas. Version 10 adds set-level Match Audio steps.
    /// Version 11 adds smart masks on style layers and Shot Match steps (clip-level and per-shot).
    /// Version 12 adds adjustment brush layers, tonal-range RGB controls, and Composite steps.
    /// Version 13 adds automatic Moments actions (`findMoments` and `keepOnlyMoments`) and per-clip Reel Cover changes.
    /// Version 14 adds video stabilisation settings.
    /// Version 15 adds speed ramps, audio pitch modes, slow-motion methods, and high-FPS conform.
    /// Version 16 adds Depth Effects (Lens Blur & Atmospheric Haze) and Depth Masks.
    /// Version 17 adds retouch brush, patch, and timed video retouch operations.
    /// Version 18 adds visual workflow DAG graphs (`WorkflowGraph`), conditional branching, and export routing.
    /// Version 19 adds cut-boundary transitions, Clip Motion keyframes, creative Video FX spans, time-ranged
    /// style layers, and styled/animated text overlays.
    /// Version 20 adds per-shot timeline volume changes, and Composite scene and title card edits.
    public static let graphVersion = 18
    public static let currentVersion = 20

    public enum MomentsAction: Codable, Equatable, Sendable {
        case findMoments(force: Bool = false)
        case keepOnlyMoments(scope: TimelineEdits.MomentKeepOnlyScope = .auto)

        private enum Kind: String, Codable {
            case findMoments, keepOnlyMoments
        }

        private enum CodingKeys: String, CodingKey {
            case kind, force, scope
        }

        public init(from decoder: Decoder) throws {
            let raw = try decoder.container(keyedBy: AutomationCodingKey.self)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let kind = try container.decode(Kind.self, forKey: .kind)
            let allowed: Set<String> = switch kind {
            case .findMoments: ["kind", "force"]
            case .keepOnlyMoments: ["kind", "scope"]
            }
            if let unknown = raw.allKeys.first(where: { !allowed.contains($0.stringValue) }) {
                throw DecodingError.dataCorrupted(.init(codingPath: raw.codingPath + [unknown],
                                                        debugDescription: "Unknown momentsAction field \(unknown.stringValue)."))
            }
            switch kind {
            case .findMoments:
                let force = try container.decodeIfPresent(Bool.self, forKey: .force) ?? false
                self = .findMoments(force: force)
            case .keepOnlyMoments:
                let scope = try container.decodeIfPresent(TimelineEdits.MomentKeepOnlyScope.self, forKey: .scope) ?? .auto
                self = .keepOnlyMoments(scope: scope)
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .findMoments(let force):
                try container.encode(Kind.findMoments, forKey: .kind)
                if force { try container.encode(force, forKey: .force) }
            case .keepOnlyMoments(let scope):
                try container.encode(Kind.keepOnlyMoments, forKey: .kind)
                try container.encode(scope, forKey: .scope)
            }
        }
    }

    public let id: UUID
    /// The oldest format that holds this workflow.
    public var version: Int {
        if allSteps.contains(where: \.usesShotVolumes) || composite.contains(where: \.changesScenes) { return 20 }
        if allSteps.contains(where: \.usesVideoFXOrTransitions) { return 19 }
        if graph != nil { return Self.graphVersion }
        if steps.contains(where: \.changesRetouchOperations) { return 17 }
        if steps.contains(where: \.usesDepth) { return 16 }
        if steps.contains(where: \.usesSpeedRampOrConform) { return 15 }
        if steps.contains(where: \.changesStabilisation) { return 14 }
        if steps.contains(where: { $0.momentsAction != nil || $0.changesReelCover }) { return 13 }
        if !composite.isEmpty || steps.contains(where: { $0.usesAdjustmentLayers || $0.usesTonalRGB }) { return 12 }
        if steps.contains(where: { $0.usesSmartMasks || $0.changesShotMatch }) { return 11 }
        if !audioMatch.isEmpty { return 10 }
        if steps.contains(where: \.changesShotGrades) { return 9 }
        if steps.contains(where: \.usesExactTimelineTimes) { return 8 }
        if steps.contains(where: \.changesRetouch) { return 7 }
        if steps.contains(where: { $0.enhance != nil }) { return 6 }
        if steps.contains(where: \.changesAutoBias) { return 5 }
        if hasMomentSteps { return 4 }
        if steps.contains(where: \.recordsLUTs) { return 3 }
        return unify.isEmpty ? 1 : 2
    }
    /// The version the file declared. A newer one is refused by `validate()`.
    private let declaredVersion: Int
    /// True when a file declared a version before 3 yet holds preset LUT records. Steps recorded later, into a
    /// workflow loaded from an older file, raise the version written instead.
    private let mislabelledLUTRecords: Bool
    private let mislabelledMomentSteps: Bool
    private let mislabelledAutoBiasChanges: Bool
    private let mislabelledEnhanceSteps: Bool
    private let mislabelledRetouchChanges: Bool
    private let mislabelledRetimeChanges: Bool
    private let mislabelledShotGradeChanges: Bool
    private let mislabelledAudioMatchSteps: Bool
    private let mislabelledSmartMaskSteps: Bool
    private let mislabelledShotMatchSteps: Bool
    private let mislabelledAdjustmentLayers: Bool
    private let mislabelledTonalRGB: Bool
    private let mislabelledCompositeSteps: Bool
    private let mislabelledMomentsActionSteps: Bool
    private let mislabelledReelCoverChanges: Bool
    private let mislabelledStabilisation: Bool
    private let mislabelledSpeedRampConformSteps: Bool
    private let mislabelledDepthSteps: Bool
    private let mislabelledRetouchOperations: Bool
    private let mislabelledGraph: Bool
    private let mislabelledVideoFXOrTransitions: Bool
    private let mislabelledShotVolumes: Bool
    private let mislabelledSceneSteps: Bool
    public var name: String
    /// Edits and analysis requests replayed on each file.
    public var steps: [AutomationStep]
    /// Changes replayed on a Unify reel, after the grade steps (see AutomationUnify.swift).
    public var unify: [AutomationUnifyStep]
    /// Set-level Match Audio steps replayed across clips (see AutomationAudioMatch.swift).
    public var audioMatch: [AutomationAudioMatchStep]
    /// Composite project settings and scene steps replayed on a Composite project (see AutomationComposite.swift).
    public var composite: [AutomationCompositeStep]
    /// Optional visual DAG with conditional branching, filters, merges, and export routing (version 18).
    public var graph: WorkflowGraph?

    public init(id: UUID = UUID(), name: String, steps: [AutomationStep] = [],
                unify: [AutomationUnifyStep] = [], audioMatch: [AutomationAudioMatchStep] = [],
                composite: [AutomationCompositeStep] = [], graph: WorkflowGraph? = nil) {
        self.id = id
        self.declaredVersion = Self.currentVersion
        self.mislabelledLUTRecords = false
        self.mislabelledMomentSteps = false
        self.mislabelledAutoBiasChanges = false
        self.mislabelledEnhanceSteps = false
        self.mislabelledRetouchChanges = false
        self.mislabelledRetimeChanges = false
        self.mislabelledShotGradeChanges = false
        self.mislabelledAudioMatchSteps = false
        self.mislabelledSmartMaskSteps = false
        self.mislabelledShotMatchSteps = false
        self.mislabelledAdjustmentLayers = false
        self.mislabelledTonalRGB = false
        self.mislabelledCompositeSteps = false
        self.mislabelledMomentsActionSteps = false
        self.mislabelledReelCoverChanges = false
        self.mislabelledStabilisation = false
        self.mislabelledSpeedRampConformSteps = false
        self.mislabelledDepthSteps = false
        self.mislabelledRetouchOperations = false
        self.mislabelledGraph = false
        self.mislabelledVideoFXOrTransitions = false
        self.mislabelledShotVolumes = false
        self.mislabelledSceneSteps = false
        self.name = name
        self.steps = steps
        self.unify = unify
        self.audioMatch = audioMatch
        self.composite = composite
        self.graph = graph
    }

    private enum CodingKeys: String, CodingKey {
        case id, version, name, steps, unify, audioMatch, composite, graph
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        declaredVersion = try container.decode(Int.self, forKey: .version)
        name = try container.decode(String.self, forKey: .name)
        // A newer format is reported by validate() rather than as a decoding failure.
        guard (1...Self.currentVersion).contains(declaredVersion) else {
            steps = []
            unify = []
            audioMatch = []
            composite = []
            graph = nil
            mislabelledLUTRecords = false
            mislabelledMomentSteps = false
            mislabelledAutoBiasChanges = false
            mislabelledEnhanceSteps = false
            mislabelledRetouchChanges = false
            mislabelledRetimeChanges = false
            mislabelledShotGradeChanges = false
            mislabelledAudioMatchSteps = false
            mislabelledSmartMaskSteps = false
            mislabelledShotMatchSteps = false
            mislabelledAdjustmentLayers = false
            mislabelledTonalRGB = false
            mislabelledCompositeSteps = false
            mislabelledMomentsActionSteps = false
            mislabelledReelCoverChanges = false
            mislabelledStabilisation = false
            mislabelledSpeedRampConformSteps = false
            mislabelledDepthSteps = false
            mislabelledRetouchOperations = false
            mislabelledGraph = false
            mislabelledVideoFXOrTransitions = false
            mislabelledShotVolumes = false
            mislabelledSceneSteps = false
            return
        }
        if declaredVersion >= 6 {
            let raw = try decoder.container(keyedBy: AutomationCodingKey.self)
            if let unknown = raw.allKeys.first(where: { CodingKeys(rawValue: $0.stringValue) == nil }) {
                throw DecodingError.dataCorrupted(.init(codingPath: raw.codingPath + [unknown],
                                                        debugDescription: "Unknown workflow field \(unknown.stringValue)."))
            }
        }
        if declaredVersion >= 4, container.contains(.steps) {
            var rawSteps = try container.nestedUnkeyedContainer(forKey: .steps)
            while !rawSteps.isAtEnd {
                let raw = try rawSteps.nestedContainer(keyedBy: AutomationCodingKey.self)
                if let unknown = raw.allKeys.first(where: { AutomationStep.CodingKeys(rawValue: $0.stringValue) == nil }) {
                    throw DecodingError.dataCorrupted(.init(codingPath: raw.codingPath + [unknown],
                                                            debugDescription: "Unknown workflow step field \(unknown.stringValue)."))
                }
            }
        }
        if declaredVersion >= Self.graphVersion, !container.contains(.steps) {
            steps = []
        } else {
            steps = try container.decode([AutomationStep].self, forKey: .steps)
        }
        unify = try container.decodeIfPresent([AutomationUnifyStep].self, forKey: .unify) ?? []
        audioMatch = try container.decodeIfPresent([AutomationAudioMatchStep].self, forKey: .audioMatch) ?? []
        composite = try container.decodeIfPresent([AutomationCompositeStep].self, forKey: .composite) ?? []
        graph = try container.decodeIfPresent(WorkflowGraph.self, forKey: .graph)
        mislabelledLUTRecords = declaredVersion < 3 && steps.contains(where: \.recordsLUTs)
        mislabelledMomentSteps = declaredVersion < 4 && steps.contains(where: { $0.moments != nil })
        mislabelledAutoBiasChanges = declaredVersion < 5 && steps.contains(where: \.changesAutoBias)
        mislabelledEnhanceSteps = declaredVersion < 6 && steps.contains(where: { $0.enhance != nil })
        mislabelledRetouchChanges = declaredVersion < 7 && steps.contains(where: \.changesRetouch)
        mislabelledRetimeChanges = declaredVersion < 8 && steps.contains(where: \.usesExactTimelineTimes)
        mislabelledShotGradeChanges = declaredVersion < 9 && steps.contains(where: \.changesShotGrades)
        mislabelledAudioMatchSteps = declaredVersion < 10 && !audioMatch.isEmpty
        mislabelledSmartMaskSteps = declaredVersion < 11 && steps.contains(where: \.usesSmartMasks)
        mislabelledShotMatchSteps = declaredVersion < 11 && steps.contains(where: \.changesShotMatch)
        mislabelledAdjustmentLayers = declaredVersion < 12 && steps.contains(where: \.usesAdjustmentLayers)
        mislabelledTonalRGB = declaredVersion < 12 && steps.contains(where: \.usesTonalRGB)
        mislabelledCompositeSteps = declaredVersion < 12 && !composite.isEmpty
        mislabelledMomentsActionSteps = declaredVersion < 13 && steps.contains(where: { $0.momentsAction != nil })
        mislabelledReelCoverChanges = declaredVersion < 13 && steps.contains(where: \.changesReelCover)
        mislabelledStabilisation = declaredVersion < 14 && steps.contains(where: \.changesStabilisation)
        mislabelledSpeedRampConformSteps = declaredVersion < 15 && steps.contains(where: \.usesSpeedRampOrConform)
        mislabelledDepthSteps = declaredVersion < 16 && steps.contains(where: \.usesDepth)
        mislabelledRetouchOperations = declaredVersion < 17 && steps.contains(where: \.changesRetouchOperations)
        mislabelledGraph = declaredVersion < Self.graphVersion && graph != nil
        let decodedAllSteps = graph?.allSteps ?? steps
        mislabelledVideoFXOrTransitions = declaredVersion < 19 && decodedAllSteps.contains(where: \.usesVideoFXOrTransitions)
        mislabelledShotVolumes = declaredVersion < 20 && decodedAllSteps.contains(where: \.usesShotVolumes)
        mislabelledSceneSteps = declaredVersion < 20 && composite.contains(where: \.changesScenes)
    }

    /// Version 1 workflows encode exactly as before: `id`, `version`, `name` and `steps`.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(version, forKey: .version)
        try container.encode(name, forKey: .name)
        try container.encode(steps, forKey: .steps)
        if !unify.isEmpty { try container.encode(unify, forKey: .unify) }
        if !audioMatch.isEmpty { try container.encode(audioMatch, forKey: .audioMatch) }
        if !composite.isEmpty { try container.encode(composite, forKey: .composite) }
        if let graph { try container.encode(graph, forKey: .graph) }
    }

    public var hasGraph: Bool { graph != nil }
    public var hasBranchingGraph: Bool { graph?.requiresGraphStorage ?? false }
    public var effectiveGraph: WorkflowGraph {
        graph ?? WorkflowGraph.fromLinear(steps: steps, unify: unify, audioMatch: audioMatch, composite: composite)
    }
    public var allSteps: [AutomationStep] { graph?.allSteps ?? steps }

    /// Only active, non-skipped steps that will run (excludes disabled graph nodes when `hasGraph`).
    package var enabledSteps: [AutomationStep] {
        if let graph {
            let ordered = (try? graph.topologicalOrder()) ?? graph.nodes
            return ordered.compactMap { node in
                guard node.enabled, case .step(let step) = node.kind else { return nil }
                return step
            }
        }
        return steps
    }

    public var actionableCount: Int {
        if let graph {
            let nonInputCount = graph.nodes.count(where: { !$0.isInput })
            guard nonInputCount > 0 else { return 0 }
            let hasAudioMatchNode = graph.nodes.contains {
                if case .audioMatch = $0.kind { return true }
                return false
            }
            let hasUnifyNode = graph.nodes.contains {
                if case .unify = $0.kind { return true }
                return false
            }
            let hasCompositeNode = graph.nodes.contains {
                if case .composite = $0.kind { return true }
                return false
            }
            let extraAudioMatch = hasAudioMatchNode ? max(0, audioMatch.count - 1) : 0
            let extraUnify = hasUnifyNode ? max(0, unify.count - 1) : 0
            let extraComposite = hasCompositeNode ? max(0, composite.count - 1) : 0
            return nonInputCount + extraAudioMatch + extraUnify + extraComposite
        }
        return stepCount
    }

    public var runsOnFiles: Bool {
        if let graph {
            return graph.nodes.contains { node in
                switch node.kind {
                case .step, .ifElse, .switchRoute, .filter, .merge, .exportPreset, .audioMatch:
                    true
                case .input, .unify, .composite:
                    false
                }
            }
        }
        return !steps.isEmpty || !audioMatch.isEmpty
    }

    public mutating func setGraph(_ newGraph: WorkflowGraph?) {
        guard let newGraph else {
            self.graph = nil
            return
        }
        self.graph = newGraph
        if let linear = newGraph.linearEquivalence() {
            self.steps = linear
        } else {
            self.steps = []
        }
    }

    public var requiresVideo: Bool {
        if let graph {
            let hasAudioMatchNode = graph.nodes.contains {
                if case .audioMatch = $0.kind { return true }
                return false
            }
            return !hasBranchingGraph && (allSteps.contains(where: \.requiresVideo) || (hasAudioMatchNode && !audioMatch.isEmpty))
        }
        return steps.contains(where: \.requiresVideo) || !audioMatch.isEmpty
    }
    public var requiresSourceDuration: Bool { allSteps.contains(where: \.requiresSourceDuration) }
    /// True when a moment add or range edit may need the full source duration as a CMTime.
    public var requiresExactSourceDuration: Bool { allSteps.contains(where: \.requiresExactSourceDuration) }
    public var hasMomentSteps: Bool { allSteps.contains(where: \.hasMomentOperations) }
    package var hasRetouchSteps: Bool { allSteps.contains(where: { $0.changesRetouch || $0.changesRetouchOperations }) }
    public var momentStepCount: Int { allSteps.count(where: \.hasMomentOperations) }
    public var gradeStepCount: Int { allSteps.count(where: \.hasGradeOperations) }

    public var hasClickSmartMasks: Bool { allSteps.contains(where: \.usesClickSmartMasks) }
    public var hasObjectSmartMasks: Bool { allSteps.contains(where: \.usesObjectSmartMasks) }
    public var hasPointFocusDepth: Bool { allSteps.contains(where: \.usesPointFocusDepth) }

    public func smartMaskWarnings() -> [String] {
        var warnings: [String] = []
        if hasClickSmartMasks {
            warnings.append("Click mask is specific to source framing; review prompts on target media.")
        }
        if hasObjectSmartMasks {
            warnings.append("Object mask is specific to source framing; review seeds or map to Subject on target media.")
        }
        if hasPointFocusDepth {
            warnings.append("Depth focus point is specific to source framing; consider Auto Foreground for batch replay.")
        }
        return warnings
    }

    /// Standardized file paths of any `.resolveWhenAvailable` Shot Match references in this workflow.
    public var shotMatchReferencePaths: Set<String> {
        var paths: Set<String> = []
        for step in allSteps {
            if let match = step.shotMatch, match.replayMode == .resolveWhenAvailable,
               let path = match.layer?.reference.path, !path.isEmpty {
                paths.insert(URL(fileURLWithPath: path).standardizedFileURL.path)
            }
            if let shotGrades = step.shotGradesForReplay {
                for section in shotGrades.sections {
                    if let match = section.shotMatch, match.replayMode == .resolveWhenAvailable,
                       let path = match.layer?.reference.path, !path.isEmpty {
                        paths.insert(URL(fileURLWithPath: path).standardizedFileURL.path)
                    }
                }
            }
        }
        return paths
    }

    public func validate() throws {
        guard (1...Self.currentVersion).contains(declaredVersion) else {
            throw LuttyError.message("This workflow needs a newer version of Lutty.")
        }
        guard declaredVersion >= 2 || unify.isEmpty else {
            throw LuttyError.message("Reel steps need a version 2 workflow.")
        }
        guard !mislabelledLUTRecords else {
            throw LuttyError.message("Preset LUT records need a version 3 workflow.")
        }
        guard !mislabelledMomentSteps else {
            throw LuttyError.message("Moment operations need a version 4 workflow.")
        }
        guard !mislabelledAutoBiasChanges else {
            throw LuttyError.message("Personal Auto offset changes need a version 5 workflow.")
        }
        guard !mislabelledEnhanceSteps else {
            throw LuttyError.message("Enhance steps need a version 6 workflow.")
        }
        guard !mislabelledRetouchChanges else {
            throw LuttyError.message("Retouch changes need a version 7 workflow.")
        }
        guard !mislabelledRetimeChanges else {
            throw LuttyError.message("Exact timeline changes need a version 8 workflow.")
        }
        guard !mislabelledShotGradeChanges else {
            throw LuttyError.message("Per-shot Picture changes need a version 9 workflow.")
        }
        guard !mislabelledAudioMatchSteps else {
            throw LuttyError.message("Match Audio steps need a version 10 workflow.")
        }
        guard !mislabelledSmartMaskSteps else {
            throw LuttyError.message("Smart masks need a version 11 workflow.")
        }
        guard !mislabelledShotMatchSteps else {
            throw LuttyError.message("Shot Match steps need a version 11 workflow.")
        }
        guard !mislabelledAdjustmentLayers else {
            throw LuttyError.message("Adjustment layers need a version 12 workflow.")
        }
        guard !mislabelledTonalRGB else {
            throw LuttyError.message("Tonal RGB adjustments need a version 12 workflow.")
        }
        guard !mislabelledCompositeSteps else {
            throw LuttyError.message("Composite steps need a version 12 workflow.")
        }
        guard !mislabelledMomentsActionSteps else {
            throw LuttyError.message("Automatic Moments steps need a version 13 workflow.")
        }
        guard !mislabelledReelCoverChanges else {
            throw LuttyError.message("Reel cover steps need a version 13 workflow.")
        }
        guard !mislabelledStabilisation else {
            throw LuttyError.message("Video stabilisation steps need a version 14 workflow.")
        }
        guard !mislabelledSpeedRampConformSteps else {
            throw LuttyError.message("Speed ramps, pitch modes, slow-motion methods, and high-FPS conform need a version 15 workflow.")
        }
        guard !mislabelledDepthSteps else {
            throw LuttyError.message("Depth effects and depth masks need a version 16 workflow.")
        }
        guard !mislabelledRetouchOperations else {
            throw LuttyError.message("Retouch brush and patch steps need a version 17 workflow.")
        }
        guard !mislabelledVideoFXOrTransitions else {
            throw LuttyError.message("Transitions, clip motion, video FX, time-ranged layers, and animated text need a version 19 workflow.")
        }
        guard !mislabelledShotVolumes else {
            throw LuttyError.message("Per-shot volume changes need a version 20 workflow.")
        }
        guard !mislabelledSceneSteps else {
            throw LuttyError.message("Composite scene and title card edits need a version 20 workflow.")
        }
        guard !mislabelledGraph else {
            throw LuttyError.message("Workflow graphs need a version \(Self.graphVersion) workflow.")
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf8.count <= 512 else {
            throw LuttyError.message("Give the workflow a name of up to 512 bytes.")
        }
        if let graph {
            try graph.validate()
            guard graph.nodes.contains(where: { !$0.isInput }) else {
                throw LuttyError.message("A workflow graph needs at least one node after Input.")
            }
            guard steps.count <= Self.stepLimit,
                  Set(steps.map(\.id)).count == steps.count else {
                throw LuttyError.message("A workflow needs distinct step identifiers and at most \(Self.stepLimit) steps.")
            }
            let linearEquivalent = graph.linearEquivalence()
            guard steps.isEmpty || (linearEquivalent != nil && steps == linearEquivalent) else {
                throw LuttyError.message("Top-level workflow steps must be empty or match the graph's linear steps.")
            }
            let graphSteps = graph.allSteps
            let count = graphSteps.count + unify.count + audioMatch.count + composite.count
            guard count <= Self.stepLimit,
                  Set(graphSteps.map(\.id) + unify.map(\.id) + audioMatch.map(\.id) + composite.map(\.id)).count == count else {
                throw LuttyError.message("A workflow needs distinct step identifiers and at most \(Self.stepLimit) steps.")
            }
            for step in steps {
                try Task.checkCancellation()
                try step.validate()
            }
        } else {
            let count = steps.count + unify.count + audioMatch.count + composite.count
            guard (1...Self.stepLimit).contains(count),
                  Set(steps.map(\.id) + unify.map(\.id) + audioMatch.map(\.id) + composite.map(\.id)).count == count else {
                throw LuttyError.message("A workflow needs one to \(Self.stepLimit) steps with distinct identifiers.")
            }
            for step in steps {
                try Task.checkCancellation()
                try step.validate()
            }
        }
        _ = try recordedLUTs()
        for step in unify {
            try Task.checkCancellation()
            try step.validate()
        }
        for step in audioMatch {
            try Task.checkCancellation()
            try step.validate()
        }
        for step in composite {
            try Task.checkCancellation()
            try step.validate()
        }
    }

    public static func load(from url: URL) throws -> Self {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw LuttyError.message("Choose a local workflow file.")
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: fileSizeLimit + 1) ?? Data()
        guard data.count <= fileSizeLimit else { throw LuttyError.message("The workflow exceeds the 8 MiB limit.") }
        let workflow: Self
        do { workflow = try JSONDecoder().decode(Self.self, from: data) }
        catch { throw LuttyError.message("The file is not a valid Lutty workflow.") }
        try workflow.validate()
        return workflow
    }

    public func prepared(availableStyles: [String: Cube],
                         enhanceAnalyzers: Enhance.Analyzers? = nil) throws -> Prepared {
        try prepared(stylePaths: Array(availableStyles.keys), enhanceAnalyzers: enhanceAnalyzers) { availableStyles[$0] }
    }

    public func prepared(stylePaths: [String], enhanceAnalyzers: Enhance.Analyzers? = nil,
                         loadStyle: (String) throws -> Cube?) throws -> Prepared {
        try validate()
        let activeSteps = allSteps
        let required = Set(activeSteps.flatMap { $0.styleDependencies })
        let recorded = try recordedLUTs()
        var resolved: [String: ResolvedAutomationStyle] = [:]
        var differing: Set<String> = []
        if !required.isEmpty {
            for path in Set(stylePaths).sorted() {
                try Task.checkCancellation()
                let url = URL(fileURLWithPath: path)
                guard let key = try? PortableEditRecipe.styleFingerprint(of: url),
                      required.contains(key), resolved[key] == nil, let style = try loadStyle(path) else { continue }
                // The same preset file renders differently when the library's LUTs it names differ. Workflows
                // recorded before version 3 hold no such record and match on the preset file alone.
                if let expected = recorded[key], style.lutDependencies != expected {
                    differing.insert(key)
                    continue
                }
                resolved[key] = ResolvedAutomationStyle(path: url.path, cube: style)
                if resolved.count == required.count { break }
            }
            let missing = required.subtracting(resolved.keys)
            func titles(_ keys: Set<String>) -> String {
                Set(activeSteps.flatMap { step in keys.compactMap { step.dependencyNames[$0] } }).sorted()
                    .joined(separator: ", ")
            }
            let changed = missing.intersection(differing)
            if !changed.isEmpty {
                throw LuttyError.message("The library's LUTs for the workflow styles differ from those it was " +
                                         "recorded with: \(titles(changed)).")
            }
            if !missing.isEmpty {
                throw LuttyError.message("Import the missing workflow styles: \(titles(missing)).")
            }
        }
        return Prepared(
            steps: graph?.linearEquivalence() ?? steps,
            graph: graph,
            hasBranchingGraph: hasBranchingGraph,
            styles: resolved,
            enhanceAnalyzers: enhanceAnalyzers
        )
    }

    /// The LUT content each recorded preset baked in, by preset fingerprint, across all steps.
    package func recordedLUTs() throws -> [String: [String: String]] {
        var recorded: [String: [String: String]] = [:]
        for step in allSteps {
            for (key, luts) in step.lutDependencies ?? [:] {
                if let earlier = recorded[key], earlier != luts {
                    throw LuttyError.message("The workflow records different LUTs for the same style.")
                }
                recorded[key] = luts
            }
        }
        return recorded
    }

    public struct Prepared: Sendable {
        fileprivate let steps: [AutomationStep]
        fileprivate let graph: WorkflowGraph?
        public let hasBranchingGraph: Bool
        fileprivate let styles: [String: ResolvedAutomationStyle]
        fileprivate let enhanceAnalyzers: Enhance.Analyzers?

        package struct StepExecutionState {
            package var grade: Grade
            package var moments: ClipMoments
            package var skippedMomentOperations: Int = 0
            /// What the replay couldn't do as recorded, each once.
            package private(set) var warnings: [String] = []
            fileprivate var sharedEngine: GradeEngine?
            var latestSuggestedMoments: [Moment]?

            package init(grade: Grade, moments: ClipMoments) {
                self.grade = grade
                self.moments = moments
            }

            fileprivate mutating func warn(_ warning: String) {
                if !warnings.contains(warning) { warnings.append(warning) }
            }

            fileprivate mutating func engine() -> GradeEngine {
                if let sharedEngine { return sharedEngine }
                let created = GradeEngine()
                sharedEngine = created
                return created
            }
        }

        private var allGraphOrLinearSteps: [AutomationStep] { graph?.allSteps ?? steps }
        public var hasGraph: Bool { graph != nil }
        public var effectiveGraph: WorkflowGraph { graph ?? WorkflowGraph.fromLinear(steps: steps) }
        public var requiresVideo: Bool {
            if graph != nil {
                return !hasBranchingGraph && steps.contains(where: \.requiresVideo)
            }
            return steps.contains(where: \.requiresVideo)
        }
        public var requiresSourceDuration: Bool { allGraphOrLinearSteps.contains(where: \.requiresSourceDuration) }
        public var requiresExactSourceDuration: Bool { allGraphOrLinearSteps.contains(where: \.requiresExactSourceDuration) }
        public var hasMomentSteps: Bool { allGraphOrLinearSteps.contains(where: \.hasMomentOperations) }

        /// `warnings` say what the replay couldn't do as recorded, such as match to a missing reference.
        public typealias ReplayResult = (grade: Grade, moments: ClipMoments, skippedMomentOperations: Int, warnings: [String])

        /// Executes this workflow's graph (or linear chain materialized as a graph) against `context`,
        /// sharing the exact same step execution path as linear `apply`.
        public func applyGraph(
            to context: WorkflowMediaContext,
            sourceDuration: Double? = nil,
            exactSourceDuration: CMTime? = nil,
            enhanceDeclined: Set<EnhanceStep> = [],
            referenceGrade: (@Sendable (URL) -> Grade?)? = nil,
            stopAfterNodeID: UUID? = nil
        ) async throws -> WorkflowGraphEvaluator.ExecutionResult {
            try await applyGraph(
                to: context,
                sourceDuration: sourceDuration,
                exactSourceDuration: exactSourceDuration,
                enhanceDeclined: enhanceDeclined,
                referenceGrade: referenceGrade,
                shotMatchCache: AnalysisCache.shared,
                stopAfterNodeID: stopAfterNodeID
            )
        }

        package func applyGraph(
            to context: WorkflowMediaContext,
            sourceDuration: Double? = nil,
            exactSourceDuration: CMTime? = nil,
            enhanceDeclined: Set<EnhanceStep> = [],
            referenceGrade: (@Sendable (URL) -> Grade?)? = nil,
            shotMatchCache: AnalysisCache?,
            stopAfterNodeID: UUID? = nil
        ) async throws -> WorkflowGraphEvaluator.ExecutionResult {
            try await WorkflowGraphEvaluator.execute(
                graph: effectiveGraph,
                prepared: self,
                context: context,
                sourceDuration: sourceDuration,
                exactSourceDuration: exactSourceDuration,
                enhanceDeclined: enhanceDeclined,
                referenceGrade: referenceGrade,
                shotMatchCache: shotMatchCache,
                stopAfterNodeID: stopAfterNodeID
            )
        }

        /// Replay on one source using that target's Enhance opt-outs.
        public func apply(to original: Grade, source: URL, sourceDuration: Double? = nil,
                          enhanceDeclined: Set<EnhanceStep> = [],
                          referenceGrade: (@Sendable (URL) -> Grade?)? = nil) async throws -> Grade {
            try await applyReportingWarnings(to: original, source: source, sourceDuration: sourceDuration,
                                             enhanceDeclined: enhanceDeclined, referenceGrade: referenceGrade).grade
        }

        /// The same replay, with what it couldn't do as recorded.
        public func applyReportingWarnings(
            to original: Grade, source: URL, sourceDuration: Double? = nil, enhanceDeclined: Set<EnhanceStep> = [],
            referenceGrade: (@Sendable (URL) -> Grade?)? = nil
        ) async throws -> (grade: Grade, warnings: [String]) {
            try requireLinear()
            try requireGradeOnly()
            let result = try await apply(to: original, moments: ClipMoments(), source: source,
                                         sourceDuration: sourceDuration, exactSourceDuration: nil,
                                         enhanceDeclined: enhanceDeclined,
                                         referenceGrade: referenceGrade,
                                         shotMatchCache: AnalysisCache.shared)
            return (result.grade, result.warnings)
        }

        /// Replay grade and moment edits in order using that target's Enhance opt-outs.
        public func apply(to original: Grade, moments: ClipMoments, source: URL,
                          sourceDuration: CMTime? = nil, enhanceDeclined: Set<EnhanceStep> = [],
                          referenceGrade: (@Sendable (URL) -> Grade?)? = nil) async throws -> ReplayResult {
            try requireLinear()
            return try await apply(to: original, moments: moments, source: source,
                                   sourceDuration: sourceDuration?.seconds, exactSourceDuration: sourceDuration,
                                   enhanceDeclined: enhanceDeclined,
                                   referenceGrade: referenceGrade,
                                   shotMatchCache: AnalysisCache.shared)
        }

        package func apply(to original: Grade, source: URL, sourceDuration: Double? = nil,
                           enhanceDeclined: Set<EnhanceStep> = [],
                           referenceGrade: (@Sendable (URL) -> Grade?)? = nil,
                           shotMatchCache: AnalysisCache?) async throws -> Grade {
            try requireLinear()
            try requireGradeOnly()
            return try await apply(to: original, moments: ClipMoments(), source: source,
                                   sourceDuration: sourceDuration, exactSourceDuration: nil,
                                   enhanceDeclined: enhanceDeclined,
                                   referenceGrade: referenceGrade,
                                   shotMatchCache: shotMatchCache).grade
        }

        package func apply(to original: Grade, moments: ClipMoments, source: URL,
                           sourceDuration: CMTime? = nil, enhanceDeclined: Set<EnhanceStep> = [],
                           referenceGrade: (@Sendable (URL) -> Grade?)? = nil,
                           shotMatchCache: AnalysisCache?) async throws -> ReplayResult {
            try requireLinear()
            return try await apply(to: original, moments: moments, source: source,
                                   sourceDuration: sourceDuration?.seconds, exactSourceDuration: sourceDuration,
                                   enhanceDeclined: enhanceDeclined,
                                   referenceGrade: referenceGrade,
                                   shotMatchCache: shotMatchCache)
        }

        package func executeStep(
            _ step: AutomationStep,
            state: inout StepExecutionState,
            source: URL,
            isVideo: Bool,
            sourceDuration: Double?,
            exactSourceDuration: CMTime?,
            enhanceDeclined: Set<EnhanceStep>,
            referenceGrade: (@Sendable (URL) -> Grade?)?,
            shotMatchCache: AnalysisCache?
        ) async throws {
            if let action = step.momentsAction {
                guard isVideo else {
                    // Stills skip automatic Moments steps gracefully.
                    state.skippedMomentOperations += 1
                    return
                }
                switch action {
                case .findMoments(let force):
                    let analysis = try await MomentAnalyzer.analyze(
                        url: source,
                        committed: state.moments,
                        timeline: state.grade.timeline,
                        inputProfile: state.grade.input,
                        force: force,
                        cache: shotMatchCache
                    )
                    state.latestSuggestedMoments = analysis.suggested
                case .keepOnlyMoments(let scope):
                    guard let exactSourceDuration,
                          TimelineTimeMath.isTimelineTime(exactSourceDuration),
                          exactSourceDuration > .zero else {
                        throw LuttyError.message("The clip's exact source duration is needed for Keep Only Moments.")
                    }
                    let needsSuggestions = scope == .all || (scope == .auto && !state.moments.moments.contains { $0.state == .kept })
                    let suggested: [Moment]
                    if needsSuggestions {
                        if let latestSuggestedMoments = state.latestSuggestedMoments {
                            suggested = latestSuggestedMoments
                        } else if let cached = MomentAnalyzer.cachedResult(
                            for: source,
                            committed: state.moments,
                            timeline: state.grade.timeline,
                            inputProfile: state.grade.input,
                            cache: shotMatchCache
                        ) {
                            suggested = cached.suggested
                            state.latestSuggestedMoments = suggested
                        } else {
                            let analysis = try await MomentAnalyzer.analyze(
                                url: source,
                                committed: state.moments,
                                timeline: state.grade.timeline,
                                inputProfile: state.grade.input,
                                force: false,
                                cache: shotMatchCache
                            )
                            suggested = analysis.suggested
                            state.latestSuggestedMoments = suggested
                        }
                    } else {
                        suggested = []
                    }
                    let resolved = ClipMoments.resolve(committed: state.moments, suggested: suggested)
                    let previousTimeline = state.grade.timeline
                    if state.grade.timeline.keepOnlyMoments(resolved, scope: scope, sourceDuration: exactSourceDuration) {
                        TimelineEdits.syncShotGrades(&state.grade.shotGrades, from: previousTimeline, to: state.grade.timeline)
                        state.grade.keepTimedItemsInStep(from: previousTimeline, sourceDuration: exactSourceDuration)
                    } else {
                        state.skippedMomentOperations += 1
                    }
                }
                return
            }
            if let request = step.enhance {
                let styleAutoMethod = SettingsStore.shared.string(for: "editing.styleAuto.method")
                    .flatMap(StyleAutoMethod.init(rawValue:)) ?? .standard
                let options = Enhance.Options(steps: request.steps, declined: enhanceDeclined,
                                              automaticLoudnessTarget: request.automaticLoudnessTarget ?? .podcast,
                                              styleAutoMethod: styleAutoMethod)
                let analyzed = try await Enhance.run(state.grade, source: source, options: options,
                                                    analyzers: enhanceAnalyzers ?? .live(engine: state.engine()))
                state.grade = analyzed.after
                return
            }
            let previousMatch = state.grade.shotMatch
            let previousShots = state.grade.shotGrades
            try step.apply(to: &state.grade, styles: styles, isVideo: isVideo, sourceDuration: sourceDuration)
            if let matchStep = step.shotMatch, matchStep.replayMode == .resolveWhenAvailable {
                let capturedEngine = state.engine()
                let resolved = try await matchStep.resolvedLayer(
                    for: source,
                    targetGrade: state.grade,
                    engine: { capturedEngine },
                    referenceGrade: referenceGrade,
                    cache: shotMatchCache
                )
                // Without a match but with a reason, the file was left out, so it keeps what it had.
                let skipped = resolved.layer == nil && resolved.warning != nil
                state.grade.shotMatch = skipped ? previousMatch : resolved.layer
                if let warning = resolved.warning { state.warn(warning) }
            }
            if let shotGrades = step.shotGradesForReplay, shotGrades.changesShotMatch {
                let capturedEngine = state.engine()
                let warnings = try await shotGrades.applyResolvingShotMatch(
                    to: &state.grade,
                    source: source,
                    engine: { capturedEngine },
                    previous: previousShots,
                    referenceGrade: referenceGrade,
                    cache: shotMatchCache
                )
                for warning in warnings { state.warn(warning) }
            }
            if let request = step.autoFrameRequest, let mode = AutoFrameMode(rawValue: request.mode) {
                state.grade = try await state.engine().autoFramed(state.grade, source: source, mode: mode)
            }
            if let request = step.styleAutoRequest {
                let estimate = try await state.engine().estimateStyleControls(source: source, grade: state.grade,
                                                                     method: request.method)
                state.grade.picture = estimate.applying(to: state.grade.picture, controls: request.controls)
            }
            let skipped = try step.moments?.apply(to: &state.moments, timeline: state.grade.timeline,
                                                  sourceDuration: exactSourceDuration)
            state.skippedMomentOperations += skipped ?? 0
        }

        package func validateRetouchDonorsIfChanged(
            original: Grade,
            state: inout StepExecutionState,
            source: URL
        ) throws {
            guard GradeEngine.isStill(source) else { return }
            if state.grade.retouch != original.retouch, !state.grade.retouch.isEmpty {
                try Task.checkCancellation()
                let input = state.grade.input.supported(for: source)
                let image = try state.engine().openStill(source, lensCorrection: state.grade.geometry.rawLensCorrection,
                                                         input: input)
                for spot in state.grade.retouch where !original.retouch.contains(spot) {
                    try Task.checkCancellation()
                    try state.engine().validateRetouchDonor(spot, in: image)
                }
            }
        }

        private func apply(to original: Grade, moments: ClipMoments, source: URL, sourceDuration: Double?,
                           exactSourceDuration: CMTime?, enhanceDeclined: Set<EnhanceStep>,
                           referenceGrade: (@Sendable (URL) -> Grade?)?,
                           shotMatchCache: AnalysisCache?) async throws -> ReplayResult {
            try requireLinear()
            var state = StepExecutionState(grade: original, moments: moments)
            let isVideo = GradeEngine.isVideo(source)
            for (index, step) in steps.enumerated() {
                try Task.checkCancellation()
                do {
                    try await executeStep(
                        step,
                        state: &state,
                        source: source,
                        isVideo: isVideo,
                        sourceDuration: sourceDuration,
                        exactSourceDuration: exactSourceDuration,
                        enhanceDeclined: enhanceDeclined,
                        referenceGrade: referenceGrade,
                        shotMatchCache: shotMatchCache
                    )
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard hasMomentSteps else { throw error }
                    throw LuttyError.message("Step \(index + 1) (\(step.title)): \(error.localizedDescription)")
                }
            }
            try validateRetouchDonorsIfChanged(original: original, state: &state, source: source)
            return (state.grade, state.moments, state.skippedMomentOperations, state.warnings)
        }

        public func apply(to original: Grade, isVideo: Bool, sourceDuration: Double? = nil) throws -> Grade {
            try requireLinear()
            try requireGradeOnly()
            return try apply(to: original, moments: ClipMoments(), isVideo: isVideo,
                             sourceDuration: sourceDuration, exactSourceDuration: nil).grade
        }

        public func apply(to original: Grade, moments: ClipMoments, isVideo: Bool,
                          sourceDuration: CMTime? = nil) throws -> ReplayResult {
            try requireLinear()
            return try apply(to: original, moments: moments, isVideo: isVideo,
                             sourceDuration: sourceDuration?.seconds, exactSourceDuration: sourceDuration)
        }

        private func apply(to original: Grade, moments: ClipMoments, isVideo: Bool, sourceDuration: Double?,
                           exactSourceDuration: CMTime?) throws -> ReplayResult {
            try requireLinear()
            if steps.contains(where: { $0.enhance != nil }) {
                try Task.checkCancellation()
                throw LuttyError.message("Enhance requires source media.")
            }
            var result: ReplayResult = (original, moments, 0, [])
            for (index, step) in steps.enumerated() {
                try Task.checkCancellation()
                do {
                    if let action = step.momentsAction {
                        guard isVideo else {
                            result.skippedMomentOperations += 1
                            continue
                        }
                        switch action {
                        case .findMoments:
                            throw LuttyError.message("Find Moments requires source media.")
                        case .keepOnlyMoments(let scope):
                            guard let exactSourceDuration,
                                  TimelineTimeMath.isTimelineTime(exactSourceDuration),
                                  exactSourceDuration > .zero else {
                                throw LuttyError.message("The clip's exact source duration is needed for Keep Only Moments.")
                            }
                            let kept = result.moments.moments.filter { $0.state == .kept }
                            guard scope == .kept || !kept.isEmpty else {
                                throw LuttyError.message("Keep Only Moments requires source media or kept moments.")
                            }
                            let previousTimeline = result.grade.timeline
                            if result.grade.timeline.keepOnlyMoments(kept, scope: scope, sourceDuration: exactSourceDuration) {
                                TimelineEdits.syncShotGrades(&result.grade.shotGrades, from: previousTimeline, to: result.grade.timeline)
                                result.grade.keepTimedItemsInStep(from: previousTimeline, sourceDuration: exactSourceDuration)
                            } else {
                                result.skippedMomentOperations += 1
                            }
                        }
                        continue
                    }
                    guard step.autoFrameRequest == nil else {
                        throw LuttyError.message("Auto Frame requires source media.")
                    }
                    guard step.styleAutoRequest == nil else {
                        throw LuttyError.message("Auto Adjust requires source media.")
                    }
                    try step.apply(to: &result.grade, styles: styles, isVideo: isVideo, sourceDuration: sourceDuration)
                    let skipped = try step.moments?.apply(to: &result.moments, timeline: result.grade.timeline,
                                                          sourceDuration: exactSourceDuration)
                    result.skippedMomentOperations += skipped ?? 0
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw LuttyError.message("Step \(index + 1) (\(step.title)): \(error.localizedDescription)")
                }
            }
            return result
        }

        private func requireLinear() throws {
            guard !hasBranchingGraph else {
                throw LuttyError.message("Branched workflow graphs must be evaluated with applyGraph.")
            }
        }

        private func requireGradeOnly() throws {
            guard !hasMomentSteps else {
                try Task.checkCancellation()
                throw LuttyError.message("This workflow contains moment operations. Replay it with the clip's moments.")
            }
        }
    }
}

public struct AutomationStep: Codable, Identifiable, Sendable {
    public let id: UUID
    public var title: String

    private let picture: [String: Double]?
    private let selectiveColours: [ColourChange]?
    private let brightnessCurve: BrightnessCurveChange?
    private let depth: DepthChange?
    private let temporalNoiseReduction: Bool?
    private let retouch: RetouchChange?
    private let retouchOperations: RetouchOperationsChange?
    private let crop: CropChange?
    private let stabilisation: StabilisationSettings?
    private let clipMotion: ClipMotion?
    private let videoFX: [VideoFXSpan]?
    private let auto: AutoMode?
    private let autoBias: AutoBiasChange?
    private let input: String?
    private let rendering: LogRendering?
    private let technical: StyleChange?
    private let look: StyleChange?
    private let strength: Double?
    private let styles: AutomationStackChange<StyleLayerDecision>?
    private let text: AutomationStackChange<TextOverlay>?
    private let timeline: TimelineEdits.AutomationChange?
    /// Set when the edit left everything timed (titles, effects, motion keyframes, and style layers and retouching with
    /// a time range) where it was. Otherwise a timeline change moves each target's own with its footage, instead of
    /// copying the recorded times.
    private let leavesTimedItems: Bool?
    private let shotGrades: ShotGrades.AutomationChange?
    /// Recorded Shot Match layer apply, update, or removal (version 11).
    public let shotMatch: ShotMatchAutomation?
    private let audio: AudioEdits.Change?
    private let reelCover: ReelCoverChange?
    let moments: MomentAutomation?
    /// Automatic Moments action (`findMoments` or `keepOnlyMoments`, version 13).
    public let momentsAction: AutomationWorkflow.MomentsAction?
    /// Estimates Style Controls again on each target, instead of copying the recorded numbers.
    private let styleAuto: StyleAutoRequest?
    /// The analyses to run against the target during replay.
    public let enhance: EnhanceRequest?
    let dependencyNames: [String: String]
    /// For a recorded preset fingerprint, the LUTs the preset names, with the fingerprint of the content it baked in
    /// or `Cube.unavailableLUT` (version 3). Absent in steps recorded by earlier builds.
    let lutDependencies: [String: [String: String]]?

    fileprivate enum CodingKeys: String, CodingKey, CaseIterable {
        case id, title, picture, selectiveColours, brightnessCurve, depth, temporalNoiseReduction, crop, stabilisation, clipMotion, videoFX, auto, autoBias, input, rendering, technical, look, strength
        case styles, text, timeline, leavesTimedItems, shotGrades, shotMatch, audio, reelCover, moments, momentsAction, styleAuto, enhance, retouch, retouchOperations, dependencyNames, lutDependencies
    }

    package static let allowedCodingKeys: Set<String> = Set(CodingKeys.allCases.map(\.rawValue))

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if fields.contains(.enhance) {
            let raw = try decoder.container(keyedBy: AutomationCodingKey.self)
            let allowed: Set<CodingKeys> = [.id, .title, .dependencyNames, .enhance]
            if let extra = raw.allKeys.first(where: { key in
                CodingKeys(rawValue: key.stringValue).map(allowed.contains) != true
            }) {
                throw DecodingError.dataCorrupted(.init(codingPath: raw.codingPath + [extra],
                                                        debugDescription: "Enhance cannot include other edit fields."))
            }
            enhance = try fields.decode(EnhanceRequest.self, forKey: .enhance)
        } else {
            enhance = nil
        }
        id = try fields.decode(UUID.self, forKey: .id)
        title = try fields.decode(String.self, forKey: .title)
        picture = try fields.decodeIfPresent([String: Double].self, forKey: .picture)
        selectiveColours = try fields.decodeIfPresent([ColourChange].self, forKey: .selectiveColours)
        brightnessCurve = try BrightnessCurveChange(from: fields, forKey: .brightnessCurve)
        depth = try DepthChange(from: fields, forKey: .depth)
        temporalNoiseReduction = try fields.decodeIfPresent(Bool.self, forKey: .temporalNoiseReduction)
        retouch = fields.contains(.retouch) ? try fields.decode(RetouchChange.self, forKey: .retouch) : nil
        retouchOperations = fields.contains(.retouchOperations) ? try fields.decode(RetouchOperationsChange.self, forKey: .retouchOperations) : nil
        crop = try fields.decodeIfPresent(CropChange.self, forKey: .crop)
        stabilisation = try fields.decodeIfPresent(StabilisationSettings.self, forKey: .stabilisation)
        clipMotion = try fields.decodeIfPresent(ClipMotion.self, forKey: .clipMotion)
        videoFX = try fields.decodeIfPresent([VideoFXSpan].self, forKey: .videoFX)
        auto = try fields.decodeIfPresent(AutoMode.self, forKey: .auto)
        autoBias = try AutoBiasChange(from: fields, forKey: .autoBias)
        input = try fields.decodeIfPresent(String.self, forKey: .input)
        rendering = try fields.decodeIfPresent(LogRendering.self, forKey: .rendering)
        technical = try fields.decodeIfPresent(StyleChange.self, forKey: .technical)
        look = try fields.decodeIfPresent(StyleChange.self, forKey: .look)
        strength = try fields.decodeIfPresent(Double.self, forKey: .strength)
        styles = try fields.decodeIfPresent(AutomationStackChange<StyleLayerDecision>.self, forKey: .styles)
        text = try fields.decodeIfPresent(AutomationStackChange<TextOverlay>.self, forKey: .text)
        timeline = try fields.decodeIfPresent(TimelineEdits.AutomationChange.self, forKey: .timeline)
        leavesTimedItems = try fields.decodeIfPresent(Bool.self, forKey: .leavesTimedItems)
        shotGrades = fields.contains(.shotGrades) ? try fields.decode(ShotGrades.AutomationChange.self, forKey: .shotGrades) : nil
        shotMatch = fields.contains(.shotMatch) ? try fields.decode(ShotMatchAutomation.self, forKey: .shotMatch) : nil
        audio = try fields.decodeIfPresent(AudioEdits.Change.self, forKey: .audio)
        reelCover = fields.contains(.reelCover) ? try fields.decode(ReelCoverChange.self, forKey: .reelCover) : nil
        moments = fields.contains(.moments) ? try fields.decode(MomentAutomation.self, forKey: .moments) : nil
        momentsAction = fields.contains(.momentsAction)
            ? try fields.decode(AutomationWorkflow.MomentsAction.self, forKey: .momentsAction) : nil
        styleAuto = try fields.decodeIfPresent(StyleAutoRequest.self, forKey: .styleAuto)
        dependencyNames = try fields.decode([String: String].self, forKey: .dependencyNames)
        lutDependencies = try fields.decodeIfPresent([String: [String: String]].self, forKey: .lutDependencies)
    }

    fileprivate var recordsLUTs: Bool { lutDependencies != nil }
    fileprivate var changesAutoBias: Bool { autoBias != nil }
    fileprivate var changesRetouch: Bool { retouch != nil }
    fileprivate var changesRetouchOperations: Bool { retouchOperations != nil }
    fileprivate var usesExactTimelineTimes: Bool { timeline?.usesExactTimes == true }
    fileprivate var usesSpeedRampOrConform: Bool { timeline?.usesSpeedRampOrConform == true }
    fileprivate var changesShotGrades: Bool { shotGrades != nil }
    fileprivate var usesSmartMasks: Bool {
        guard let styles else { return false }
        if styles.upserts.contains(where: { $0.mask == .smart || $0.smartMask != nil }) { return true }
        return styles.changedFields?.values.contains(where: { $0.contains("smartMask") }) == true
    }
    fileprivate var usesAdjustmentLayers: Bool {
        guard let styles else { return false }
        if styles.upserts.contains(where: \.isAdjustmentLayer) { return true }
        return styles.changedFields?.values.contains(where: { $0.contains("adjustments") }) == true
    }
    fileprivate var usesTonalRGB: Bool {
        if picture?.keys.contains(where: { $0.hasPrefix("rgb.") }) == true { return true }
        if styles?.upserts.contains(where: { $0.adjustments?.rgb.isIdentity == false }) == true { return true }
        return false
    }
    public var usesClickSmartMasks: Bool {
        styles?.upserts.contains(where: { $0.mask == .smart && $0.smartMask?.kind == .click }) == true
    }
    package var appliesClickSmartMasks: Bool {
        styles?.upserts.contains(where: { $0.enabled && $0.mask == .smart && $0.smartMask?.kind == .click }) == true
    }
    public var usesObjectSmartMasks: Bool {
        styles?.upserts.contains(where: { $0.mask == .smart && $0.smartMask?.kind == .object }) == true
    }
    package var appliesObjectSmartMasks: Bool {
        styles?.upserts.contains(where: { $0.enabled && $0.mask == .smart && $0.smartMask?.kind == .object }) == true
    }
    fileprivate var changesStabilisation: Bool { stabilisation != nil }
    fileprivate var usesVideoFXOrTransitions: Bool {
        if clipMotion != nil || videoFX != nil { return true }
        if timeline?.usesTransitions == true { return true }
        if styles?.upserts.contains(where: { $0.isTimeRanged || $0.blendMode != .normal }) == true { return true }
        if text?.upserts.contains(where: { $0.hasAnimation || $0.backingStyle != .none || $0.strokeWidth > 0 || $0.shadowOpacity > 0 }) == true { return true }
        return false
    }
    fileprivate var usesShotVolumes: Bool { timeline?.usesShotVolumes == true }
    fileprivate var usesDepth: Bool {
        if depth != nil { return true }
        if styles?.upserts.contains(where: { $0.smartMask?.kind == .depth }) == true { return true }
        return false
    }
    package var appliesDepthEffects: Bool {
        guard let value = depth?.value else { return false }
        return !value.isIdentity
    }
    package var appliesDepthSmartMasks: Bool {
        styles?.upserts.contains(where: { $0.enabled && $0.mask == .smart && $0.smartMask?.kind == .depth }) == true
    }
    public var usesPointFocusDepth: Bool {
        guard let d = depth?.value, !d.blur.isIdentity else { return false }
        return d.blur.focusMode == .point
    }
    fileprivate var changesShotMatch: Bool { shotMatch != nil || shotGrades?.changesShotMatch == true }
    public var changesReelCover: Bool { reelCover != nil }
    fileprivate var shotGradesForReplay: ShotGrades.AutomationChange? { shotGrades }

    private struct ReelCoverChange: Codable, Sendable {
        let before: ReelCover?
        let after: ReelCover?

        private enum CodingKeys: String, CodingKey {
            case before, after
        }

        private enum CoverCodingKeys: String, CodingKey {
            case timeSeconds, sourceTimeSeconds, gridOffset
        }

        init(before: ReelCover?, after: ReelCover?) {
            self.before = before
            self.after = after
        }

        init(from decoder: Decoder) throws {
            let raw = try decoder.container(keyedBy: AutomationCodingKey.self)
            if let unknown = raw.allKeys.first(where: { CodingKeys(rawValue: $0.stringValue) == nil }) {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: raw.codingPath + [unknown],
                    debugDescription: "Unknown reel cover step field \(unknown.stringValue)."
                ))
            }
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            before = try Self.decodeStrictCover(from: fields, forKey: .before)
            after = try Self.decodeStrictCover(from: fields, forKey: .after)
        }

        private static func decodeStrictCover(
            from container: KeyedDecodingContainer<CodingKeys>,
            forKey key: CodingKeys
        ) throws -> ReelCover? {
            guard container.contains(key) else { return nil }
            if try container.decodeNil(forKey: key) { return nil }
            let raw = try container.nestedContainer(keyedBy: AutomationCodingKey.self, forKey: key)
            if let unknown = raw.allKeys.first(where: { CoverCodingKeys(rawValue: $0.stringValue) == nil }) {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: raw.codingPath + [unknown],
                    debugDescription: "Unknown reel cover field \(unknown.stringValue)."
                ))
            }
            let fields = try container.nestedContainer(keyedBy: CoverCodingKeys.self, forKey: key)
            let rawTime = try fields.decode(Double.self, forKey: .timeSeconds)
            guard rawTime.isFinite, rawTime >= 0 else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: fields.codingPath + [CoverCodingKeys.timeSeconds],
                    debugDescription: "Reel cover timeSeconds must be finite and >= 0."
                ))
            }
            let rawSource = try fields.decodeIfPresent(Double.self, forKey: .sourceTimeSeconds)
            if let rawSource {
                guard rawSource.isFinite, rawSource >= 0 else {
                    throw DecodingError.dataCorrupted(.init(
                        codingPath: fields.codingPath + [CoverCodingKeys.sourceTimeSeconds],
                        debugDescription: "Reel cover sourceTimeSeconds must be finite and >= 0."
                    ))
                }
            }
            let rawOffset: Double = fields.contains(.gridOffset)
                ? try fields.decode(Double.self, forKey: .gridOffset)
                : 0
            guard rawOffset.isFinite, (-1.0...1.0).contains(rawOffset) else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: fields.codingPath + [CoverCodingKeys.gridOffset],
                    debugDescription: "Reel cover gridOffset must be within -1...1."
                ))
            }
            return ReelCover(timeSeconds: rawTime, sourceTimeSeconds: rawSource, gridOffset: rawOffset)
        }

        func validate() throws {
            guard before != after else {
                throw LuttyError.message("A reel cover step needs a change.")
            }
            for cover in [before, after].compactMap({ $0 }) {
                guard cover.timeSeconds.isFinite, cover.timeSeconds >= 0,
                      cover.sourceTimeSeconds.map({ $0.isFinite && $0 >= 0 }) ?? true,
                      cover.gridOffset.isFinite, (-1.0...1.0).contains(cover.gridOffset) else {
                    throw LuttyError.message("The workflow contains an invalid reel cover.")
                }
            }
        }

        func apply(to grade: inout Grade, isVideo: Bool, sourceDuration: Double?) {
            guard isVideo else { return }
            guard let after else {
                grade.reelCover = nil
                return
            }
            if let sourceDuration, sourceDuration.isFinite, sourceDuration > 0 {
                let resolved = after.resolvedTime(in: grade.timeline, sourceDuration: sourceDuration)
                let src = grade.timeline.sourceTime(at: resolved.editedSeconds, sourceDuration: sourceDuration)
                grade.reelCover = ReelCover(
                    timeSeconds: resolved.editedSeconds,
                    sourceTimeSeconds: src,
                    gridOffset: after.gridOffset
                )
            } else {
                grade.reelCover = after
            }
        }
    }

    private struct RetouchChange: Codable, Sendable {
        let before: [RetouchSpot]
        let after: [RetouchSpot]

        func validate() throws {
            guard before != after else { throw LuttyError.message("A retouch step needs a change.") }
            for spots in [before, after] {
                guard spots.count <= RetouchSpot.maximumCount,
                      Set(spots.map(\.id)).count == spots.count else {
                    throw LuttyError.message("A retouch step needs at most \(RetouchSpot.maximumCount) distinct spots.")
                }
                for spot in spots { try spot.validate() }
            }
        }

        func apply(to grade: inout Grade, isVideo: Bool) throws {
            if !isVideo, after.contains(where: \.isTimed) {
                throw LuttyError.message("Timed retouch spots require a video.")
            }
            guard grade.retouch == before || grade.retouch == after else {
                throw LuttyError.message("The image has other retouch spots. Start with the recorded spots before replaying this step.")
            }
            grade.retouch = after
        }
    }

    private struct RetouchOperationsChange: Codable, Sendable {
        let before: [RetouchOperation]
        let after: [RetouchOperation]

        func validate() throws {
            guard before != after else { throw LuttyError.message("A retouch operations step needs a change.") }
            try RetouchOperation.validateList(before)
            try RetouchOperation.validateList(after)
        }

        func apply(to grade: inout Grade) throws {
            guard grade.retouchOperations == before || grade.retouchOperations == after else {
                throw LuttyError.message("The media has other retouch operations. Start with the recorded operations before replaying this step.")
            }
            grade.retouchOperations = after
        }
    }

    public struct EnhanceRequest: Codable, Sendable {
        public let steps: [EnhanceStep]
        /// Fallback for a target whose loudness is set to Automatic. Absent means Podcast.
        public let automaticLoudnessTarget: AudioEdits.LoudnessTarget?

        private enum CodingKeys: String, CodingKey {
            case steps, automaticLoudnessTarget
        }

        fileprivate init(steps: [EnhanceStep], automaticLoudnessTarget: AudioEdits.LoudnessTarget?) {
            let selected = Set(steps)
            self.steps = EnhanceStep.allCases.filter(selected.contains)
            self.automaticLoudnessTarget = automaticLoudnessTarget
        }

        public init(from decoder: Decoder) throws {
            let raw = try decoder.container(keyedBy: AutomationCodingKey.self)
            if let unknown = raw.allKeys.first(where: { CodingKeys(rawValue: $0.stringValue) == nil }) {
                throw DecodingError.dataCorrupted(.init(codingPath: raw.codingPath + [unknown],
                                                        debugDescription: "Unknown Enhance field \(unknown.stringValue)."))
            }
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            let rawTokens = try fields.decode([String].self, forKey: .steps)
            var expandedSteps: [EnhanceStep] = []
            for token in rawTokens {
                guard let expanded = EnhanceStep.expandToken(token) else {
                    throw DecodingError.dataCorruptedError(forKey: .steps, in: fields,
                                                           debugDescription: "Unknown Enhance step \(token).")
                }
                expandedSteps.append(contentsOf: expanded)
            }
            steps = expandedSteps
            automaticLoudnessTarget = fields.contains(.automaticLoudnessTarget)
                ? try fields.decode(AudioEdits.LoudnessTarget.self, forKey: .automaticLoudnessTarget) : nil
        }
    }

    /// Records the analyses to run on each replay target.
    public static func enhanceStep(id: UUID = UUID(), title: String = "Enhance", steps: [EnhanceStep],
                                   automaticLoudnessTarget: AudioEdits.LoudnessTarget? = nil) throws -> Self {
        let request = EnhanceRequest(steps: steps, automaticLoudnessTarget: automaticLoudnessTarget)
        let step = try Self(id: id, before: Grade(), after: Grade(), title: title, availableStyles: [:],
                            resetCuts: false, autoFrameMode: nil, enhance: request)
        try step.validate()
        return step
    }

    private struct StyleAutoRequest: Codable, Sendable {
        let method: StyleAutoMethod
        let controls: [StyleAutoControl]
    }

    public var styleAutoRequest: (method: StyleAutoMethod, controls: Set<StyleAutoControl>)? {
        styleAuto.map { (method: $0.method, controls: Set($0.controls)) }
    }

    /// A step that runs Auto Adjust on each target with the given method and controls.
    public static func autoStyleControlsStep(id: UUID = UUID(), title: String = "Auto Adjust",
                                             method: StyleAutoMethod = .standard,
                                             controls: Set<StyleAutoControl> = StyleAutoControl.all) throws -> Self {
        let request = StyleAutoRequest(method: method,
                                       controls: StyleAutoControl.allCases.filter(controls.contains))
        let step = try Self(id: id, before: Grade(), after: Grade(), title: title, availableStyles: [:],
                            resetCuts: false, autoFrameMode: nil, styleAuto: request)
        try step.validate()
        return step
    }

    private struct CropChange: Codable, Sendable {
        let aspect: String
        let rectangle: CGRect?
        var customRatio: Double?
        var variants: [String: CGRect]?
        /// Present only when the step changed rotation, mirroring, perspective or stretch.
        var geometry: PictureGeometry?
        /// When set, re-runs Auto Frame with this mode (`auto`, `level`, `frame`, `compose`) instead of freezing numbers.
        var autoFrameMode: String?
    }

    public var autoFrameRequest: (mode: String, aspect: FrameCrop, customRatio: Double?)? {
        guard let crop, let mode = crop.autoFrameMode, let aspect = FrameCrop(rawValue: crop.aspect) else { return nil }
        return (mode, aspect, crop.customRatio)
    }

    private enum StyleChange: Codable, Sendable {
        case clear
        case use(String)

        var key: String? {
            if case let .use(key) = self { return key }
            return nil
        }
    }

    public var requiresVideo: Bool {
        timeline != nil || shotGrades != nil || audio != nil || stabilisation != nil || moments != nil ||
            temporalNoiseReduction != nil || picture?.keys.contains("motionBlur") == true ||
            input.flatMap(InputProfile.init(rawValue:))?.requiresVideo == true ||
            text?.upserts.contains { $0.start != nil || $0.end != nil } == true ||
            retouch?.after.contains(where: \.isTimed) == true ||
            retouchOperations?.after.contains(where: \.isTimed) == true
    }

    public var requiresSourceDuration: Bool {
        timeline?.requiresSourceDuration == true || shotGrades?.requiresSourceDuration == true ||
            reelCover?.after != nil || requiresExactSourceDuration
    }
    public var requiresExactSourceDuration: Bool {
        moments?.requiresSourceDuration == true || {
            if case .keepOnlyMoments = momentsAction { return true }
            return false
        }()
    }
    public var hasMomentOperations: Bool { moments != nil || momentsAction != nil }

    public static func capture(id: UUID = UUID(), before: Grade, after: Grade, title: String,
                               availableStyles: [String: Cube] = [:], resetCuts: Bool = false,
                               leavesTimedItems: Bool = false) throws -> Self? {
        try capture(id: id, before: before, after: after, title: title, availableStyles: availableStyles,
                    resetCuts: resetCuts, leavesTimedItems: leavesTimedItems, moments: nil)
    }

    public static func capture(id: UUID = UUID(), before: Grade, after: Grade, title: String,
                               availableStyles: [String: Cube] = [:], resetCuts: Bool = false,
                               leavesTimedItems: Bool = false,
                               moments: (before: ClipMoments, after: ClipMoments)?) throws -> Self? {
        let step = try Self(id: id, before: before, after: after, title: title, availableStyles: availableStyles,
                            resetCuts: resetCuts, leavesTimedItems: leavesTimedItems, autoFrameMode: nil,
                            moments: moments.flatMap { MomentAutomation.capture(before: $0.before, after: $0.after) })
        guard !step.isEmpty else { return nil }
        try step.validate()
        return step
    }

    public static func autoFrameStep(id: UUID = UUID(), title: String = "Auto Frame",
                                     aspect: FrameCrop = .original, customRatio: Double? = nil,
                                     mode: String = "auto") throws -> Self {
        var after = Grade()
        after.crop = aspect
        after.customCropRatio = customRatio
        let step = try Self(id: id, before: Grade(), after: after, title: title, availableStyles: [:],
                            resetCuts: false, autoFrameMode: mode)
        try step.validate()
        return step
    }

    /// Creates a step that runs Find Moments on each video target (stills are skipped gracefully).
    public static func findMomentsStep(id: UUID = UUID(), title: String = "Find Moments",
                                       force: Bool = false) throws -> Self {
        let step = try Self(id: id, before: Grade(), after: Grade(), title: title, availableStyles: [:],
                            resetCuts: false, autoFrameMode: nil, momentsAction: .findMoments(force: force))
        try step.validate()
        return step
    }

    /// Creates a step that trims each video target down to its moments (stills are skipped gracefully).
    public static func keepOnlyMomentsStep(id: UUID = UUID(), title: String = "Keep Only Moments",
                                           scope: TimelineEdits.MomentKeepOnlyScope = .auto) throws -> Self {
        let step = try Self(id: id, before: Grade(), after: Grade(), title: title, availableStyles: [:],
                            resetCuts: false, autoFrameMode: nil, momentsAction: .keepOnlyMoments(scope: scope))
        try step.validate()
        return step
    }

    /// Creates a step that applies, replaces, or clears a clip-level Shot Match layer.
    public static func shotMatchStep(id: UUID = UUID(), title: String = "Shot Match",
                                     layer: ShotMatchLayer?,
                                     replayMode: ShotMatchAutomation.ReplayMode = .reuseRecorded) throws -> Self {
        let change = ShotMatchAutomation(layer: layer, replayMode: replayMode)
        let step = try Self(id: id, before: Grade(), after: Grade(), title: title, availableStyles: [:],
                            resetCuts: false, autoFrameMode: nil, explicitShotMatch: change)
        try step.validate()
        return step
    }

    private init(id: UUID, before: Grade, after: Grade, title: String, availableStyles: [String: Cube],
                 resetCuts: Bool, leavesTimedItems: Bool = false, autoFrameMode: String?, styleAuto: StyleAutoRequest? = nil,
                 moments: MomentAutomation? = nil, momentsAction: AutomationWorkflow.MomentsAction? = nil,
                 enhance: EnhanceRequest? = nil,
                 explicitShotMatch: ShotMatchAutomation? = nil) throws {
        self.id = id
        self.title = title
        self.styleAuto = styleAuto
        self.moments = moments
        self.momentsAction = momentsAction
        self.enhance = enhance
        timeline = after.timeline.automationChange(from: before.timeline, resetCuts: resetCuts)
        self.leavesTimedItems = timeline != nil && leavesTimedItems ? true : nil
        // A timeline change moves the target's own timed items, so what only moved here isn't recorded.
        let movesTimedItems = timeline != nil && timeline?.changesOnlyCovers != true && !leavesTimedItems
        let retouchOnlyMoved = movesTimedItems
            && Self.onlyMoved(before.retouch, after.retouch, isTimed: { $0.isTimed },
                              untimed: { $0.start = nil; $0.end = nil })
        retouch = before.retouch == after.retouch || retouchOnlyMoved
            ? nil : RetouchChange(before: before.retouch, after: after.retouch)
        let operationsOnlyMoved = movesTimedItems
            && Self.onlyMoved(before.retouchOperations, after.retouchOperations, isTimed: { $0.isTimed },
                              untimed: { $0.start = nil; $0.end = nil })
        retouchOperations = before.retouchOperations == after.retouchOperations || operationsOnlyMoved
            ? nil : RetouchOperationsChange(before: before.retouchOperations, after: after.retouchOperations)
        let changedPicture = Self.pictureFields.compactMap { field -> (String, Double)? in
            let value = after.picture[keyPath: field.keyPath]
            return before.picture[keyPath: field.keyPath] == value ? nil : (field.name, value)
        }
        picture = changedPicture.isEmpty ? nil : Dictionary(uniqueKeysWithValues: changedPicture)
        let beforeColours = before.picture.colours.map { $0.normalized() }
        let afterColours = after.picture.colours.map { $0.normalized() }
        selectiveColours = beforeColours == afterColours ? nil : afterColours
        let beforeCurve = before.picture.curve?.normalized()
        let afterCurve = after.picture.curve?.normalized()
        brightnessCurve = beforeCurve == afterCurve ? nil : BrightnessCurveChange(value: afterCurve)
        let beforeDepth = before.picture.depth?.normalized()
        let afterDepth = after.picture.depth?.normalized()
        depth = beforeDepth == afterDepth ? nil : DepthChange(value: afterDepth)
        temporalNoiseReduction = before.picture.temporalNoiseReduction == after.picture.temporalNoiseReduction
            ? nil : after.picture.temporalNoiseReduction
        let reframed = before.geometry.normalized != after.geometry.normalized
        let variantsChanged = before.cropVariants != after.cropVariants
        if let autoFrameMode {
            crop = CropChange(aspect: after.crop.rawValue, rectangle: nil,
                              customRatio: after.crop == .custom ? after.effectiveCropRatio : nil,
                              variants: nil, geometry: nil, autoFrameMode: autoFrameMode)
        } else {
            crop = before.crop == after.crop && before.cropRectangle == after.cropRectangle &&
                before.customCropRatio == after.customCropRatio && !reframed && !variantsChanged ? nil
                : CropChange(aspect: after.crop.rawValue, rectangle: after.cropRectangle,
                             customRatio: after.crop == .custom ? after.effectiveCropRatio : nil,
                             variants: variantsChanged ? after.cropVariants : nil,
                             geometry: reframed ? after.geometry.normalized : nil, autoFrameMode: nil)
        }
        auto = before.autoMode == after.autoMode ? nil : after.autoMode
        stabilisation = before.stabilisation == after.stabilisation ? nil : after.stabilisation
        autoBias = before.autoBias == after.autoBias ? nil : AutoBiasChange(value: after.autoBias)
        input = before.input == after.input ? nil : after.input.rawValue
        rendering = before.rendering == after.rendering ? nil : after.rendering
        let textOnlyMoved = movesTimedItems
            && Self.onlyMoved(before.textOverlays, after.textOverlays, isTimed: { $0.start != nil || $0.end != nil },
                              untimed: { $0.start = nil; $0.end = nil })
        text = try textOnlyMoved ? nil
            : .capture(before: before.textOverlays, after: after.textOverlays, fields: Self.textFields)
        let motionOnlyMoved = movesTimedItems && Self.onlyMoved(before.clipMotion, after.clipMotion)
        clipMotion = before.clipMotion == after.clipMotion || motionOnlyMoved ? nil : after.clipMotion
        let effectsOnlyMoved = movesTimedItems
            && Self.onlyMoved(before.videoFX, after.videoFX, isTimed: { $0.startTime != nil || $0.endTime != nil },
                              untimed: { $0.startTime = nil; $0.endTime = nil; $0.intensityTrack = .init() })
        videoFX = before.videoFX == after.videoFX || effectsOnlyMoved ? nil : after.videoFX
        shotGrades = ShotGrades.AutomationChange.capture(
            before: before.shotGrades, beforeTimeline: before.timeline,
            after: after.shotGrades, afterTimeline: after.timeline,
            resetCuts: resetCuts
        )
        if let explicitShotMatch {
            shotMatch = explicitShotMatch
        } else {
            shotMatch = before.shotMatch == after.shotMatch ? nil : ShotMatchAutomation(layer: after.shotMatch)
        }
        audio = .init(before: before.audio, after: after.audio)
        let coverOnlyMoved = movesTimedItems && Self.onlyMoved(before.reelCover, after.reelCover)
        reelCover = before.reelCover == after.reelCover || coverOnlyMoved ? nil : ReelCoverChange(before: before.reelCover, after: after.reelCover)

        let library = availableStyles.merging(after.layerStyles) { _, current in current }
        var keys: [String: String] = [:]
        var dependencies: [String: String] = [:]
        var luts: [String: [String: String]] = [:]
        func portable(_ key: String, name: String, style: Cube?) throws -> String {
            if StockLook(rawValue: key) != nil { return key }
            if let saved = keys[key] { return saved }
            let url = URL(fileURLWithPath: key)
            let fingerprint = try PortableEditRecipe.styleFingerprint(of: url)
            // A style kept only as an unresolved reference has no loaded content to record; its step matches on
            // the style file alone, as steps recorded before version 3 do.
            if let style, !style.lutDependencies.isEmpty { luts[fingerprint] = style.lutDependencies }
            keys[key] = fingerprint
            dependencies[fingerprint] = name
            return fingerprint
        }
        func styleChange(_ cube: Cube?, unresolved: String?) throws -> StyleChange {
            if let unresolved {
                return try .use(portable(unresolved, name: URL(fileURLWithPath: unresolved).lastPathComponent,
                                         style: nil))
            }
            guard let cube else { return .clear }
            if let stock = cube.stockLook { return .use(stock.rawValue) }
            guard let path = library.first(where: { $0.value.id == cube.id })?.key else {
                throw LuttyError.message("Import \(cube.title) before recording it.")
            }
            return try .use(portable(path, name: cube.title, style: cube))
        }
        let technicalChanged = before.technicalLook?.id != after.technicalLook?.id ||
            before.unresolvedTechnicalStyle != after.unresolvedTechnicalStyle
        technical = technicalChanged ? try styleChange(after.technicalLook, unresolved: after.unresolvedTechnicalStyle) : nil
        let lookChanged = before.look?.id != after.look?.id || before.unresolvedCreativeStyle != after.unresolvedCreativeStyle
        look = lookChanged ? try styleChange(after.look, unresolved: after.unresolvedCreativeStyle) : nil
        let hasLook = after.look != nil || after.unresolvedCreativeStyle != nil
        strength = (hasLook && (lookChanged || after.strength != before.strength)) ? after.strength : nil
        let layersOnlyMoved = movesTimedItems
            && Self.onlyMoved(before.styleLayers, after.styleLayers, isTimed: { $0.isTimeRanged },
                              untimed: { $0.startTime = nil; $0.endTime = nil })
        if !layersOnlyMoved, var layers = try AutomationStackChange.capture(
            before: before.styleLayers, after: after.styleLayers, fields: Self.styleFields) {
            for index in layers.upserts.indices {
                layers.upserts[index] = SmartMaskEditing.portable(layers.upserts[index])
                if let key = layers.upserts[index].styleKey {
                    layers.upserts[index].styleKey = try portable(key, name: layers.upserts[index].name,
                                                                  style: library[key])
                }
            }
            styles = layers
        } else {
            styles = nil
        }
        dependencyNames = dependencies
        lutDependencies = luts.isEmpty ? nil : luts
    }

    fileprivate var styleDependencies: [String] {
        ([technical?.key, look?.key] + (styles?.upserts.map(\.styleKey) ?? []))
            .compactMap { $0 }.filter { StockLook(rawValue: $0) == nil }
    }

    package var styleDependenciesList: [String] { styleDependencies }

    package var requiresSourceMediaInDryRun: Bool {
        enhance != nil || autoFrameRequest != nil || styleAutoRequest != nil || momentsAction != nil ||
            shotMatch?.replayMode == .resolveWhenAvailable || shotGrades?.changesShotMatch == true
    }

    package func parameterSummary(availableStyleTitles: [String: String] = [:]) -> String {
        if let enhance {
            let names = enhance.steps.map(\.title)
            return names.isEmpty ? "Enhance" : "Enhance: \(names.joined(separator: ", "))"
        }
        if let momentsAction {
            switch momentsAction {
            case .findMoments(let force):
                return force ? "Find Moments (re-run)" : "Find Moments"
            case .keepOnlyMoments(let scope):
                return "Keep Only Moments (\(scope.rawValue.capitalized))"
            }
        }
        if let shotMatch {
            guard shotMatch.layer != nil else { return "Clear Shot Match" }
            let mode = shotMatch.replayMode == .resolveWhenAvailable ? "Live" : "Recorded"
            return "Shot Match · \(mode)"
        }
        if let autoFrame = autoFrameRequest {
            let modeSuffix = autoFrame.mode == "auto" ? "" : " (\(autoFrame.mode.capitalized))"
            return "Crop: \(autoFrame.aspect.rawValue) Auto Frame\(modeSuffix)"
        }
        if let styleAuto = styleAutoRequest {
            let scope = styleAuto.controls.count == StyleAutoControl.all.count
                ? "All"
                : "\(styleAuto.controls.count) controls"
            return "Auto Style · \(styleAuto.method.title) · \(scope)"
        }

        var parts: [String] = []

        if let look {
            switch look {
            case .clear:
                parts.append("Clear Style")
            case .use(let key):
                let name = availableStyleTitles[key] ?? StockLook(rawValue: key)?.title ?? dependencyNames[key] ?? key
                if let strength {
                    let pct = Int((strength * 100).rounded())
                    parts.append("Style: \(name) · \(pct)%")
                } else {
                    parts.append("Style: \(name)")
                }
            }
        } else if let strength {
            parts.append("Style Strength · \(Int((strength * 100).rounded()))%")
        }

        if let technical {
            switch technical {
            case .clear:
                parts.append("Clear Input LUT")
            case .use(let key):
                let name = availableStyleTitles[key] ?? StockLook(rawValue: key)?.title ?? dependencyNames[key] ?? key
                parts.append("Input LUT: \(name)")
            }
        }

        if let styles {
            if styles.upserts.count == 1, let layer = styles.upserts.first {
                parts.append("Layer: \(layer.name)")
            } else if !styles.upserts.isEmpty {
                parts.append("\(styles.upserts.count) style layers")
            } else {
                parts.append("Styles")
            }
        }

        if let auto {
            parts.append("Auto: \(auto.title)")
        }

        if let input, let profile = InputProfile(rawValue: input) {
            parts.append("Input: \(profile.title)")
        }

        if let crop {
            if crop.aspect != FrameCrop.original.rawValue {
                parts.append("Crop: \(crop.aspect)")
            } else if crop.geometry != nil {
                parts.append("Geometry")
            } else {
                parts.append("Crop: \(crop.aspect)")
            }
        }

        if let picture, !picture.isEmpty {
            if picture.count == 1, let (key, value) = picture.first {
                let label = Self.pictureSummaryLabel(for: key)
                let formatted = String(format: "%+.2f", locale: Locale(identifier: "en_US_POSIX"), value)
                parts.append("\(label) \(formatted)")
            } else if picture.count == 2 {
                let labels = picture.keys.sorted().map(Self.pictureSummaryLabel(for:))
                parts.append(labels.joined(separator: ", "))
            } else {
                parts.append("\(picture.count) picture adjustments")
            }
        }

        if let selectiveColours {
            parts.append(selectiveColours.isEmpty ? "Clear Selective Colour" : "Selective Colour")
        }
        if let brightnessCurve {
            parts.append(brightnessCurve.value == nil ? "Reset Curve" : "Brightness Curve")
        }
        if let depth {
            parts.append(depth.value == nil ? "Clear Depth" : "Depth Effects")
        }
        if let temporalNoiseReduction {
            parts.append(temporalNoiseReduction ? "Temporal Denoise" : "Spatial Denoise")
        }
        if stabilisation != nil {
            parts.append("Stabilisation")
        }
        if clipMotion != nil {
            parts.append("Clip Motion")
        }
        if videoFX != nil {
            parts.append("Video FX")
        }
        if audio != nil {
            parts.append("Audio")
        }
        if let text {
            if text.upserts.count == 1, let overlay = text.upserts.first {
                let trimmed = overlay.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let clipped = trimmed.count > 24 ? String(trimmed.prefix(23)) + "…" : trimmed
                    parts.append("Text: \(clipped)")
                } else {
                    parts.append("Text Overlay")
                }
            } else {
                parts.append("Text Overlays")
            }
        }
        if let timeline {
            parts.append(timeline.changesOnlyCovers ? "Remove Regions" : "Timeline")
        }
        if retouch != nil || retouchOperations != nil {
            parts.append("Retouch")
        }
        if shotGrades != nil {
            parts.append("Shot Grades")
        }
        if reelCover != nil {
            parts.append("Reel Cover")
        }
        if moments != nil {
            parts.append("Moments")
        }
        if autoBias != nil {
            parts.append("Personal Auto")
        }
        if rendering != nil {
            parts.append("Rendering")
        }

        if parts.isEmpty {
            return title
        }
        return parts.prefix(2).joined(separator: " · ")
    }

    private static func pictureSummaryLabel(for key: String) -> String {
        switch key {
        case "exposure": "Exposure"
        case "contrast": "Contrast"
        case "brilliance": "Brilliance"
        case "blackPoint": "Black Point"
        case "saturation": "Saturation"
        case "vibrance": "Vibrance"
        case "highlights": "Highlights"
        case "shadows": "Shadows"
        case "warmth": "Warmth"
        case "tint": "Tint"
        case "definition": "Definition"
        case "noiseReduction": "Noise Reduction"
        case "sharpness": "Sharpness"
        case "vignette": "Vignette"
        case "motionBlur": "Motion Blur"
        default:
            key.hasPrefix("rgb.") ? "Tonal RGB" : key.capitalized
        }
    }

    package func withID(_ newID: UUID) -> AutomationStep {
        AutomationStep(
            id: newID,
            title: title,
            picture: picture,
            selectiveColours: selectiveColours,
            brightnessCurve: brightnessCurve,
            depth: depth,
            temporalNoiseReduction: temporalNoiseReduction,
            retouch: retouch,
            retouchOperations: retouchOperations,
            crop: crop,
            stabilisation: stabilisation,
            clipMotion: clipMotion,
            videoFX: videoFX,
            auto: auto,
            autoBias: autoBias,
            input: input,
            rendering: rendering,
            technical: technical,
            look: look,
            strength: strength,
            styles: styles,
            text: text,
            timeline: timeline,
            leavesTimedItems: leavesTimedItems,
            shotGrades: shotGrades,
            shotMatch: shotMatch,
            audio: audio,
            reelCover: reelCover,
            moments: moments,
            momentsAction: momentsAction,
            styleAuto: styleAuto,
            enhance: enhance,
            dependencyNames: dependencyNames,
            lutDependencies: lutDependencies
        )
    }

    private init(
        id: UUID,
        title: String,
        picture: [String: Double]?,
        selectiveColours: [ColourChange]?,
        brightnessCurve: BrightnessCurveChange?,
        depth: DepthChange?,
        temporalNoiseReduction: Bool?,
        retouch: RetouchChange?,
        retouchOperations: RetouchOperationsChange?,
        crop: CropChange?,
        stabilisation: StabilisationSettings?,
        clipMotion: ClipMotion? = nil,
        videoFX: [VideoFXSpan]? = nil,
        auto: AutoMode?,
        autoBias: AutoBiasChange?,
        input: String?,
        rendering: LogRendering?,
        technical: StyleChange?,
        look: StyleChange?,
        strength: Double?,
        styles: AutomationStackChange<StyleLayerDecision>?,
        text: AutomationStackChange<TextOverlay>?,
        timeline: TimelineEdits.AutomationChange?,
        leavesTimedItems: Bool?,
        shotGrades: ShotGrades.AutomationChange?,
        shotMatch: ShotMatchAutomation?,
        audio: AudioEdits.Change?,
        reelCover: ReelCoverChange?,
        moments: MomentAutomation?,
        momentsAction: AutomationWorkflow.MomentsAction?,
        styleAuto: StyleAutoRequest?,
        enhance: EnhanceRequest?,
        dependencyNames: [String: String],
        lutDependencies: [String: [String: String]]?
    ) {
        self.id = id
        self.title = title
        self.picture = picture
        self.selectiveColours = selectiveColours
        self.brightnessCurve = brightnessCurve
        self.depth = depth
        self.temporalNoiseReduction = temporalNoiseReduction
        self.retouch = retouch
        self.retouchOperations = retouchOperations
        self.crop = crop
        self.stabilisation = stabilisation
        self.clipMotion = clipMotion
        self.videoFX = videoFX
        self.auto = auto
        self.autoBias = autoBias
        self.input = input
        self.rendering = rendering
        self.technical = technical
        self.look = look
        self.strength = strength
        self.styles = styles
        self.text = text
        self.timeline = timeline
        self.leavesTimedItems = leavesTimedItems
        self.shotGrades = shotGrades
        self.shotMatch = shotMatch
        self.audio = audio
        self.reelCover = reelCover
        self.moments = moments
        self.momentsAction = momentsAction
        self.styleAuto = styleAuto
        self.enhance = enhance
        self.dependencyNames = dependencyNames
        self.lutDependencies = lutDependencies
    }

    fileprivate var hasGradeOperations: Bool {
        picture != nil || selectiveColours != nil || brightnessCurve != nil || depth != nil || temporalNoiseReduction != nil || crop != nil || stabilisation != nil || clipMotion != nil || videoFX != nil || auto != nil || changesAutoBias || input != nil || rendering != nil ||
            technical != nil || look != nil || strength != nil || styles != nil || text != nil ||
            timeline != nil || shotGrades != nil || shotMatch != nil || audio != nil || reelCover != nil || styleAuto != nil || enhance != nil || changesRetouch || changesRetouchOperations
    }

    private var isEmpty: Bool { !hasGradeOperations && moments == nil && momentsAction == nil }

    package func validate() throws {
        guard !isEmpty, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 512,
              Set(dependencyNames.keys) == Set(styleDependencies),
              dependencyNames.values.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 512 }),
              styleDependencies.allSatisfy(Self.validFingerprint),
              (lutDependencies ?? [:]).allSatisfy({ key, luts in
                  dependencyNames[key] != nil && !luts.isEmpty && luts.count <= 64 && luts.allSatisfy { reference, value in
                      reference.utf8.count <= 4_096 && (value == Cube.unavailableLUT || Self.validFingerprint(value))
                  }
              }),
              input.map({ InputProfile(rawValue: $0) != nil }) ?? true,
              strength.map({ (0...1).contains($0) }) ?? true else {
            throw LuttyError.message("The workflow contains an invalid edit step.")
        }
        if let crop, FrameCrop(rawValue: crop.aspect) == nil || !(crop.rectangle.map(CropGeometry.isValid) ?? true) ||
            !(crop.customRatio.map { $0.isFinite && FrameCrop.customRatioRange.contains($0) } ?? true) ||
            !(crop.variants?.values.allSatisfy(CropGeometry.isValid) ?? true) ||
            !(crop.autoFrameMode.map { ["auto", "level", "frame", "compose"].contains($0) } ?? true) ||
            !(crop.geometry?.isValid ?? true) {
            throw LuttyError.message("The workflow contains an invalid crop.")
        }
        if let styleAuto, styleAuto.controls.isEmpty || Set(styleAuto.controls).count != styleAuto.controls.count {
            throw LuttyError.message("The workflow contains an invalid Auto Adjust step.")
        }
        if let enhance, enhance.steps.isEmpty || Set(enhance.steps).count != enhance.steps.count {
            throw LuttyError.message("An Enhance step needs at least one distinct analysis.")
        }
        if momentsAction != nil {
            guard !hasGradeOperations && moments == nil else {
                throw LuttyError.message("Automatic Moments steps cannot be combined with grade or manual moment edits.")
            }
        }
        if let picture {
            let valid = picture.allSatisfy { key, value in
                Self.pictureFields.first(where: { $0.name == key })?.range.contains(value) == true
            }
            guard valid, !picture.isEmpty else { throw LuttyError.message("The workflow contains invalid Picture values.") }
        }
        if let selectiveColours {
            guard selectiveColours.count <= ColourChange.maxCount,
                  selectiveColours.allSatisfy(\.hasValidBounds) else {
                throw LuttyError.message("The workflow contains invalid Selective Colour values.")
            }
        }
        if let brightnessCurve, let value = brightnessCurve.value {
            guard value.hasValidBounds else {
                throw LuttyError.message("The workflow contains an invalid Brightness Curve.")
            }
        }
        if let depth, let value = depth.value {
            guard value.hasValidBounds else {
                throw LuttyError.message("The workflow contains invalid Depth Effects values.")
            }
        }
        if let styles {
            try styles.validate(fields: Self.styleFields)
            guard styles.upserts.allSatisfy({ (0...1).contains($0.strength) }) else {
                throw LuttyError.message("The workflow contains an invalid style strength.")
            }
            for layer in styles.upserts {
                try SmartMaskEditing.validate(layer)
                try layer.validateAdjustmentLayer()
                if layer.mask == .smart,
                   let changed = styles.changedFields?[layer.id.uuidString],
                   changed.contains("mask"), !changed.contains("smartMask") {
                    throw LuttyError.message("A smart mask change must include smartMask configuration.")
                }
            }
        }
        if let text {
            try text.validate(fields: Self.textFields)
            guard text.upserts.allSatisfy(Self.validOverlay) else {
                throw LuttyError.message("The workflow contains an invalid text overlay.")
            }
        }
        if let audio {
            var edits = AudioEdits()
            audio.apply(to: &edits)
            guard !audio.isEmpty, edits.isValid else {
                throw LuttyError.message("The workflow contains invalid audio adjustments.")
            }
        }
        if let stabilisation, !stabilisation.isValid {
            throw LuttyError.message("The workflow contains invalid stabilisation settings.")
        }
        try retouch?.validate()
        try retouchOperations?.validate()
        try timeline?.validate()
        try shotGrades?.validate()
        try shotMatch?.validate()
        try reelCover?.validate()
    }

    package func apply(to grade: inout Grade, styles resolved: [String: ResolvedAutomationStyle],
                           isVideo: Bool, sourceDuration: Double?) throws {
        guard isVideo || !requiresVideo else { throw LuttyError.message("This edit requires a video.") }
        try retouch?.apply(to: &grade, isVideo: isVideo)
        try retouchOperations?.apply(to: &grade)
        // RAW scene development applies only to stills; a video keeps its input. Rendering falls back to
        // Display for a still that is not a Sony RAW.
        if let input, let profile = InputProfile(rawValue: input), grade.input != profile,
           !(profile == .cameraRaw && isVideo) {
            grade.input = profile
            grade.autoAdjustment = nil
        }
        if let rendering { grade.rendering = rendering }
        if let technical {
            grade.technicalLook = try resolve(technical, styles: resolved, into: &grade)
            if grade.technicalLook?.canBeTechnical == false {
                throw LuttyError.message("The input style must be a .cube LUT.")
            }
            grade.autoAdjustment = nil
        }
        if let auto, grade.autoMode != auto {
            grade.autoMode = auto
            grade.autoAdjustment = nil
        }
        if let autoBias { grade.autoBias = autoBias.value }
        if let look {
            grade.look = try resolve(look, styles: resolved, into: &grade)
            if grade.look == nil { grade.strength = 1 }
        }
        if let strength { grade.strength = strength }
        if var layers = styles {
            for index in layers.upserts.indices {
                if let key = layers.upserts[index].styleKey, let style = resolved[key] {
                    layers.upserts[index].styleKey = style.path
                    grade.layerStyles[style.path] = style.cube
                }
            }
            grade.styleLayers = layers.applying(to: grade.styleLayers, fields: Self.styleFields)
            for index in grade.styleLayers.indices {
                try grade.styleLayers[index].validateAdjustmentLayer()
                if grade.styleLayers[index].mask != .smart {
                    grade.styleLayers[index].smartMask = nil
                } else if grade.styleLayers[index].smartMask == nil {
                    grade.styleLayers[index].mask = .whole
                }
            }
        }
        if let crop, let aspect = FrameCrop(rawValue: crop.aspect) {
            grade.crop = aspect
            grade.customCropRatio = crop.customRatio
            if crop.autoFrameMode == nil {
                grade.cropRectangle = crop.rectangle
                if let geometry = crop.geometry { grade.geometry = geometry }
            }
            if let variants = crop.variants { grade.cropVariants = variants }
            grade.stabilisationSolution = nil
        }
        if let stabilisation {
            grade.stabilisation = stabilisation
            grade.stabilisationSolution = nil
        }
        if let clipMotion, isVideo {
            grade.clipMotion = clipMotion
        }
        if let videoFX, isVideo {
            grade.videoFX = videoFX
        }
        if let picture {
            for field in Self.pictureFields {
                if let value = picture[field.name] { grade.picture[keyPath: field.keyPath] = value }
            }
        }
        if let selectiveColours {
            grade.picture.colours = Array(selectiveColours.prefix(ColourChange.maxCount)).map { $0.normalized() }
        }
        if let brightnessCurve {
            grade.picture.curve = brightnessCurve.value?.normalized()
        }
        if let depth {
            grade.picture.depth = depth.value?.normalized()
        }
        if let temporalNoiseReduction {
            grade.picture.temporalNoiseReduction = temporalNoiseReduction
        }
        if let text {
            let overlays = text.applying(to: grade.textOverlays, fields: Self.textFields)
            let affected = Set(text.upserts.map(\.id))
            guard overlays.filter({ affected.contains($0.id) }).allSatisfy(Self.validOverlay) else {
                throw LuttyError.message("The resulting text overlay has an invalid time range.")
            }
            grade.textOverlays = overlays
        }
        if let timeline, timeline.changesOnlyCovers {
            try grade.timeline.applyAutomationChange(timeline, sourceDuration: sourceDuration)
        } else if let timeline {
            let previousTimeline = grade.timeline
            try grade.timeline.applyAutomationChange(timeline, sourceDuration: sourceDuration)
            if timeline.resetsCuts {
                grade.shotGrades.resetAll()
            } else {
                TimelineEdits.syncShotGrades(&grade.shotGrades, from: previousTimeline, to: grade.timeline)
            }
            if isVideo, let sourceDuration {
                // Times this step recorded are already the ones for the edited clip.
                // Picture and voice replacements always move with their content.
                var moved = grade
                moved.keepTimedItemsInStep(
                    from: previousTimeline,
                    sourceDuration: TimelineEdits.roundedTime(sourceDuration),
                    includeOverlays: leavesTimedItems != true
                )
                if leavesTimedItems != true {
                    if text == nil { grade.textOverlays = moved.textOverlays }
                    if videoFX == nil { grade.videoFX = moved.videoFX }
                    if clipMotion == nil { grade.clipMotion = moved.clipMotion }
                    if styles == nil { grade.styleLayers = moved.styleLayers }
                    if retouch == nil { grade.retouch = moved.retouch }
                    if retouchOperations == nil { grade.retouchOperations = moved.retouchOperations }
                    if reelCover == nil { grade.reelCover = moved.reelCover }
                }
                grade.audio.voiceReplacements = moved.audio.voiceReplacements
                grade.pictureReplacements = moved.pictureReplacements
            }
            grade.stabilisationSolution = nil
        }
        if let shotGrades {
            try shotGrades.apply(to: &grade.shotGrades, timeline: grade.timeline, sourceDuration: sourceDuration)
        }
        shotMatch?.applyRecorded(to: &grade)
        audio?.apply(to: &grade.audio)
        reelCover?.apply(to: &grade, isVideo: isVideo, sourceDuration: sourceDuration)
    }

    private func resolve(_ change: StyleChange, styles: [String: ResolvedAutomationStyle], into grade: inout Grade) throws -> Cube? {
        guard let key = change.key else { return nil }
        if let stock = StockLook(rawValue: key) { return Cube(stock: stock) }
        guard let style = styles[key] else { throw LuttyError.message("A workflow style could not be resolved.") }
        grade.layerStyles[style.path] = style.cube
        return style.cube
    }

    /// Whether `before` became `after` only by moving in time, or by losing timed items whose footage has gone.
    private static func onlyMoved<Item: Equatable & Identifiable>(
        _ before: [Item], _ after: [Item], isTimed: (Item) -> Bool, untimed: (inout Item) -> Void
    ) -> Bool where Item.ID == UUID {
        let left = Set(after.map { $0.id })
        guard before.allSatisfy({ left.contains($0.id) || isTimed($0) }) else { return false }
        func bare(_ items: [Item]) -> [Item] {
            items.map { item in
                var item = item
                untimed(&item)
                return item
            }
        }
        return bare(before.filter { left.contains($0.id) }) == bare(after)
    }

    private static func onlyMoved(_ before: ClipMotion, _ after: ClipMotion) -> Bool {
        before.preset == after.preset && before.autoEdgeClamp == after.autoEdgeClamp
    }

    private static func onlyMoved(_ before: ReelCover?, _ after: ReelCover?) -> Bool {
        guard let before, let after, before.sourceTimeSeconds == nil, after.sourceTimeSeconds == nil else { return false }
        return before.gridOffset == after.gridOffset
    }

    private static func validFingerprint(_ value: String) -> Bool {
        value.hasPrefix("sha256:") && value.utf8.count == 71 &&
            value.utf8.dropFirst(7).allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func validOverlay(_ overlay: TextOverlay) -> Bool {
        overlay.content.utf8.count <= 16_384 && overlay.fontName.utf8.count <= 512 &&
            (overlay.scaleX.map(TextOverlay.canvasScaleRange.contains) ?? true) &&
            (overlay.scaleY.map(TextOverlay.canvasScaleRange.contains) ?? true) &&
            (overlay.start.map { $0.isFinite && $0 >= 0 } ?? true) &&
            (overlay.end.map { $0.isFinite && $0 > (overlay.start ?? 0) } ?? true)
    }

    private static var pictureFields: [(name: String, keyPath: WritableKeyPath<PictureAdjustments, Double>, range: ClosedRange<Double>)] {
        [
            ("exposure", \.exposure, -4...4), ("contrast", \.contrast, -1...1),
            ("brilliance", \.brilliance, -1...1), ("blackPoint", \.blackPoint, -1...1),
            ("saturation", \.saturation, -1...1), ("vibrance", \.vibrance, -1...1),
            ("highlights", \.highlights, -1...1), ("shadows", \.shadows, -1...1),
            ("warmth", \.warmth, -1...1), ("tint", \.tint, -1...1),
            ("definition", \.definition, 0...1), ("noiseReduction", \.noiseReduction, 0...1),
            ("sharpness", \.sharpness, 0...1), ("vignette", \.vignette, 0...1),
            ("motionBlur", \.motionBlur, 0...1),
            ("rgb.all.red", \.rgb.all.red, -1...1),
            ("rgb.all.green", \.rgb.all.green, -1...1),
            ("rgb.all.blue", \.rgb.all.blue, -1...1),
            ("rgb.shadows.red", \.rgb.shadows.red, -1...1),
            ("rgb.shadows.green", \.rgb.shadows.green, -1...1),
            ("rgb.shadows.blue", \.rgb.shadows.blue, -1...1),
            ("rgb.midtones.red", \.rgb.midtones.red, -1...1),
            ("rgb.midtones.green", \.rgb.midtones.green, -1...1),
            ("rgb.midtones.blue", \.rgb.midtones.blue, -1...1),
            ("rgb.highlights.red", \.rgb.highlights.red, -1...1),
            ("rgb.highlights.green", \.rgb.highlights.green, -1...1),
            ("rgb.highlights.blue", \.rgb.highlights.blue, -1...1),
        ]
    }

    private static var styleFields: [AutomationField<StyleLayerDecision>] {
        [
            .init("name", \.name), .init("style", \.styleKey), .init("strength", \.strength),
            .init("enabled", \.enabled), .init("mask", \.mask), .init("strokes", \.strokes),
            .init("smartMask", \.smartMask), .init("adjustments", \.adjustments),
            .init("glow", \.automationGlow), .init("grain", \.automationGrain),
            .init("halation", \.automationHalation),
            .init("startTime", \.startTime), .init("endTime", \.endTime),
            .init("fadeIn", \.fadeIn), .init("fadeOut", \.fadeOut),
            .init("blendMode", \.blendMode),
        ]
    }

    private static var textFields: [AutomationField<TextOverlay>] {
        [
            .init("kind", \.kind), .init("content", \.content), .init("enabled", \.enabled),
            .init("font", \.fontName), .init("fontScale", \.fontScale),
            .init("scaleX", \.scaleX), .init("scaleY", \.scaleY), .init("presetID", \.presetID), .init("color", \.color),
            .init("background", \.background), .init("position", \.position), .init("alignment", \.alignment),
            .init("opacity", \.opacity), .init("start", \.start), .init("end", \.end),
            .init("backingStyle", \.backingStyle), .init("backingColor", \.backingColor),
            .init("backingOpacity", \.backingOpacity), .init("accentColor", \.accentColor),
            .init("strokeColor", \.strokeColor), .init("strokeWidth", \.strokeWidth),
            .init("shadowOpacity", \.shadowOpacity),
            .init("enterAnimation", \.enterAnimation), .init("exitAnimation", \.exitAnimation),
            .init("enterDuration", \.enterDuration), .init("exitDuration", \.exitDuration),
        ]
    }
}

/// Recorded Brightness Curve change in an `AutomationStep`. Omitted keeps target curve,
/// `null` resets the curve, and a `BrightnessCurve` replaces it.
struct BrightnessCurveChange: Encodable, Sendable {
    let value: BrightnessCurve?

    init(value: BrightnessCurve?) {
        self.value = value?.normalized()
    }

    init?<Key: CodingKey>(from fields: KeyedDecodingContainer<Key>, forKey key: Key) throws {
        guard fields.contains(key) else { return nil }
        value = try fields.decodeIfPresent(BrightnessCurve.self, forKey: key)?.normalized()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let value {
            try container.encode(value)
        } else {
            try container.encodeNil()
        }
    }
}

/// Recorded Depth Effects change in an `AutomationStep` (version 16). Omitted keeps target depth,
/// `null` clears depth effects, and a `DepthAdjustments` object replaces them.
struct DepthChange: Encodable, Sendable {
    let value: DepthAdjustments?

    init(value: DepthAdjustments?) {
        self.value = value?.normalized()
    }

    init?<Key: CodingKey>(from fields: KeyedDecodingContainer<Key>, forKey key: Key) throws {
        guard fields.contains(key) else { return nil }
        value = try fields.decodeIfPresent(DepthAdjustments.self, forKey: key)?.normalized()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let value {
            try container.encode(value)
        } else {
            try container.encodeNil()
        }
    }
}

private extension StyleLayerDecision {
    var automationGlow: Double {
        get { texture?.glow ?? 0 }
        set {
            var value = texture ?? StyleTexture()
            value.glow = newValue
            texture = value
        }
    }

    var automationGrain: Double {
        get { texture?.grain ?? 0 }
        set {
            var value = texture ?? StyleTexture()
            value.grain = newValue
            texture = value
        }
    }

    var automationHalation: Double {
        get { texture?.halation ?? 0 }
        set {
            var value = texture ?? StyleTexture()
            value.halation = newValue
            texture = value
        }
    }
}

package struct ResolvedAutomationStyle: Sendable {
    package let path: String
    package let cube: Cube
}

extension AutomationStep: Equatable {
    public static func == (lhs: AutomationStep, rhs: AutomationStep) -> Bool {
        guard lhs.id == rhs.id,
              lhs.title == rhs.title,
              lhs.picture == rhs.picture,
              lhs.temporalNoiseReduction == rhs.temporalNoiseReduction,
              lhs.input == rhs.input,
              lhs.rendering == rhs.rendering,
              lhs.strength == rhs.strength,
              lhs.stabilisation == rhs.stabilisation,
              lhs.clipMotion == rhs.clipMotion,
              lhs.videoFX == rhs.videoFX,
              lhs.auto == rhs.auto,
              lhs.shotMatch == rhs.shotMatch,
              lhs.momentsAction == rhs.momentsAction,
              lhs.dependencyNames == rhs.dependencyNames,
              lhs.lutDependencies == rhs.lutDependencies,
              lhs.selectiveColours == rhs.selectiveColours,
              (lhs.brightnessCurve == nil) == (rhs.brightnessCurve == nil),
              (lhs.depth == nil) == (rhs.depth == nil),
              (lhs.retouch == nil) == (rhs.retouch == nil),
              (lhs.retouchOperations == nil) == (rhs.retouchOperations == nil),
              (lhs.crop == nil) == (rhs.crop == nil),
              (lhs.autoBias == nil) == (rhs.autoBias == nil),
              (lhs.technical == nil) == (rhs.technical == nil),
              (lhs.look == nil) == (rhs.look == nil),
              (lhs.styles == nil) == (rhs.styles == nil),
              (lhs.text == nil) == (rhs.text == nil),
              (lhs.timeline == nil) == (rhs.timeline == nil),
              (lhs.shotGrades == nil) == (rhs.shotGrades == nil),
              (lhs.audio == nil) == (rhs.audio == nil),
              (lhs.reelCover == nil) == (rhs.reelCover == nil),
              (lhs.moments == nil) == (rhs.moments == nil),
              (lhs.styleAuto == nil) == (rhs.styleAuto == nil),
              (lhs.enhance == nil) == (rhs.enhance == nil) else {
            return false
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let lhsData = try? encoder.encode(lhs),
              let rhsData = try? encoder.encode(rhs) else {
            return false
        }
        return lhsData == rhsData
    }
}

private struct AutomationField<Value> {
    let name: String
    let differs: (Value, Value) -> Bool
    let copy: (inout Value, Value) -> Void

    init<Field: Equatable>(_ name: String, _ keyPath: WritableKeyPath<Value, Field>) {
        self.name = name
        differs = { $0[keyPath: keyPath] != $1[keyPath: keyPath] }
        copy = { $0[keyPath: keyPath] = $1[keyPath: keyPath] }
    }
}

private struct AutomationStackChange<Item: Codable & Equatable & Identifiable & Sendable>: Codable, Sendable where Item.ID == UUID {
    var upserts: [Item]
    let removes: [UUID]
    let order: [UUID]?
    let changedFields: [String: [String]]?

    static func capture(before: [Item], after: [Item], fields: [AutomationField<Item>]) throws -> Self? {
        guard before != after else { return nil }
        let previous = before.map(\.id)
        let next = after.map(\.id)
        let nextIDs = Set(next)
        guard Set(previous).count == previous.count, nextIDs.count == next.count else {
            throw LuttyError.message("Layers and overlays need distinct identifiers.")
        }
        let original = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0) })
        let upserts = after.filter { original[$0.id] != $0 }
        var changed: [String: [String]] = [:]
        for update in upserts {
            if let before = original[update.id] {
                changed[update.id.uuidString] = fields.filter { $0.differs(before, update) }.map(\.name)
            }
        }
        return Self(upserts: upserts, removes: previous.filter { !nextIDs.contains($0) },
                    order: previous == next ? nil : next, changedFields: changed.isEmpty ? nil : changed)
    }

    func validate(fields: [AutomationField<Item>]) throws {
        let upsertIDs = Set(upserts.map(\.id))
        let removalIDs = Set(removes)
        let orderedIDs = Set(order ?? [])
        guard upserts.count <= 2_048, removes.count <= 2_048, orderedIDs.count <= 2_048,
              upsertIDs.count == upserts.count, removalIDs.count == removes.count,
              order == nil || orderedIDs.count == order?.count, upsertIDs.isDisjoint(with: removalIDs),
              orderedIDs.isDisjoint(with: removalIDs) else {
            throw LuttyError.message("The workflow contains an invalid layer or overlay change.")
        }
        if let changedFields {
            let names = Set(fields.map(\.name))
            guard changedFields.allSatisfy({ id, changes in
                UUID(uuidString: id).map { $0.uuidString == id && upsertIDs.contains($0) } == true &&
                    !changes.isEmpty && Set(changes).count == changes.count && Set(changes).isSubset(of: names)
            }) else { throw LuttyError.message("The workflow contains an invalid layer or overlay field.") }
        }
    }

    func applying(to original: [Item], fields: [AutomationField<Item>]) -> [Item] {
        let removed = Set(removes)
        let updates = Dictionary(uniqueKeysWithValues: upserts.map { ($0.id, $0) })
        let originalIDs = Set(original.map(\.id))
        var values = original.filter { !removed.contains($0.id) }.map { earlier in
            guard let update = updates[earlier.id] else { return earlier }
            guard let changed = changedFields?[earlier.id.uuidString] else { return update }
            var merged = earlier
            for field in fields where changed.contains(field.name) { field.copy(&merged, update) }
            return merged
        }
        values += upserts.filter { !originalIDs.contains($0.id) }
        guard let order else { return values }
        let indexed = Dictionary(values.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let requested = Set(order)
        let slots = values.indices.filter { requested.contains(values[$0].id) }
        for (slot, item) in zip(slots, order.compactMap { indexed[$0] }) { values[slot] = item }
        return values
    }
}

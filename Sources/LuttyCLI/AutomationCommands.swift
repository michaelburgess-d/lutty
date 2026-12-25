import CoreMedia
import Foundation
import LuttyCore
import LuttyUnify
import LuttyWorkflow

enum AutomationCommands {
    private static let librarySizeLimit = 32 * 1024 * 1024

    static func load(_ path: String) throws -> AutomationWorkflow {
        do { return try AutomationWorkflow.load(from: URL(fileURLWithPath: WorkspaceState.path(path))) }
        catch is CancellationError { throw CancellationError() }
        catch { throw CLIError.failed("E_AUTOMATION", error.localizedDescription) }
    }

    static func describe(_ workflow: AutomationWorkflow) -> [String: Any] {
        var summary: [String: Any] = [
            "name": workflow.name, "id": workflow.id.uuidString, "version": workflow.version,
            "requiresVideo": workflow.requiresVideo, "requiresSourceDuration": workflow.requiresSourceDuration,
            "steps": workflow.steps.map { ["id": $0.id.uuidString, "title": $0.title] },
        ]
        // Version 1 summaries are unchanged; Unify steps are listed only when present.
        if workflow.hasUnifySteps {
            summary["unifySteps"] = workflow.unify.map {
                ["id": $0.id.uuidString, "title": $0.title, "namesFiles": $0.namesFiles] as [String: Any]
            }
        }
        if workflow.hasAudioMatchSteps {
            summary["audioMatchSteps"] = workflow.audioMatch.map {
                [
                    "id": $0.id.uuidString,
                    "title": $0.title,
                    "mode": $0.mode.rawValue,
                    "missingTargetPolicy": $0.missingTargetPolicy.rawValue,
                    "entryCount": $0.entries.count,
                ] as [String: Any]
            }
        }
        if workflow.hasCompositeSteps {
            summary["compositeSteps"] = workflow.composite.map {
                [
                    "id": $0.id.uuidString,
                    "title": $0.title,
                ] as [String: Any]
            }
        }
        if let graph = workflow.graph {
            summary["hasGraph"] = true
            summary["graphNodeCount"] = graph.nodes.count
            summary["graphEdgeCount"] = graph.edges.count
            summary["branchNodeCount"] = graph.nodes.count { node in
                switch node.kind {
                case .ifElse, .switchRoute, .filter: true
                default: false
                }
            }
        }
        return summary
    }

    static func savedWorkflows(at path: String?) throws -> [AutomationWorkflow] {
        let file = path.map { URL(fileURLWithPath: WorkspaceState.path($0)) } ??
            URL.applicationSupportDirectory.appending(path: "Lutty/Automations/workflows.json")
        if path == nil, !FileManager.default.fileExists(atPath: file.path) { return [] }
        do {
            guard try file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw LuttyError.message("Choose a local workflow library file.")
            }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: librarySizeLimit + 1) ?? Data()
            guard data.count <= librarySizeLimit else {
                throw LuttyError.message("The workflow library exceeds the 32 MiB limit.")
            }
            let workflows = try JSONDecoder().decode([AutomationWorkflow].self, from: data)
            try workflows.forEach { try $0.validate() }
            guard Set(workflows.map(\.id)).count == workflows.count else {
                throw LuttyError.message("The workflow library has duplicate identifiers.")
            }
            return workflows
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CLIError.failed("E_AUTOMATION", "Could not read the workflow library. \(error.localizedDescription)")
        }
    }

    static func resolve(_ reference: String, saved: Bool, libraryPath: String?) throws -> AutomationWorkflow {
        guard saved else {
            guard libraryPath == nil else { throw CLIError.usage("--library needs --saved or --workflow.") }
            return try load(reference)
        }
        let workflows = try savedWorkflows(at: libraryPath)
        if let id = UUID(uuidString: reference), let workflow = workflows.first(where: { $0.id == id }) {
            return workflow
        }
        let matches = workflows.filter { $0.name.caseInsensitiveCompare(reference) == .orderedSame }
        if matches.count == 1, let workflow = matches.first { return workflow }
        if matches.isEmpty { throw CLIError.failed("E_AUTOMATION", "No saved workflow matches “\(reference)”.") }
        throw CLIError.failed("E_AUTOMATION", "More than one saved workflow matches “\(reference)”. Use a workflow ID from automation list.")
    }

    static func exportSaved(_ workflow: AutomationWorkflow, to destination: String) throws -> [String: Any] {
        let output = URL(fileURLWithPath: WorkspaceState.path(destination))
        try Render.requireNewFile(output)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(workflow)
        guard data.count <= AutomationWorkflow.fileSizeLimit else {
            throw CLIError.failed("E_AUTOMATION", "The workflow exceeds the 8 MiB portable file limit.")
        }
        try data.write(to: output, options: .withoutOverwriting)
        return ["output": output.path, "workflow": describe(workflow)]
    }

    static func inspectGraph(_ command: Invocation) throws -> [String: Any] {
        let workflow = try resolve(command.arguments[0], saved: command["saved"] != nil, libraryPath: command["library"])
        do {
            try workflow.validate()
        } catch {
            throw CLIError.failed("E_AUTOMATION", error.localizedDescription)
        }
        let graph = workflow.effectiveGraph
        let order: [WorkflowNode]
        do {
            order = try graph.topologicalOrder()
        } catch {
            throw CLIError.failed("E_AUTOMATION", error.localizedDescription)
        }
        let nodeSentences = Dictionary(
            uniqueKeysWithValues: graph.nodeSentenceSummaries.map { ($0.key.uuidString, $0.value) }
        )
        let portLabels: [String: [String: String]] = Dictionary(
            uniqueKeysWithValues: graph.nodes.map { node in
                var labels: [String: String] = [:]
                if !node.isInput {
                    labels[WorkflowPort.in.rawToken] = node.portDisplayLabel(for: .in)
                }
                for port in node.allowedOutgoingPorts {
                    labels[port.rawToken] = node.portDisplayLabel(for: port)
                }
                return (node.id.uuidString, labels)
            }
        )
        return [
            "workflow": describe(workflow),
            "hasExplicitGraph": workflow.hasGraph,
            "hasBranchingGraph": workflow.hasBranchingGraph,
            "linearEquivalentStepCount": graph.linearEquivalence()?.count ?? NSNull(),
            "topologicalOrder": order.map { $0.id.uuidString },
            "nodeSentences": nodeSentences,
            "portLabels": portLabels,
            "graph": try json(graph),
        ]
    }

    static func graphTemplates() throws -> [String: Any] {
        let templates = WorkflowGraph.starterTemplates()
        let items: [[String: Any]] = try templates.map { template in
            [
                "name": template.name,
                "summary": describe(template),
                "workflow": try json(template),
            ]
        }
        return ["templates": items]
    }

    static func setGraph(_ command: Invocation) throws -> [String: Any] {
        let workflow = try resolve(command.arguments[0], saved: command["saved"] != nil, libraryPath: command["library"])
        let graphJSON = try BatchInput.jsonOption(command, name: "graph")
        let conditionJSON = try BatchInput.jsonOption(command, name: "condition")
        let rawNodeID = command["node-id"]
        let rawEnabled = command["enabled"]
        let tidy = command["tidy"] != nil

        guard graphJSON != nil || rawNodeID != nil || conditionJSON != nil || rawEnabled != nil || tidy else {
            throw CLIError.usage("Specify --graph/--graph-file, --node-id with --condition/--enabled, or --tidy.")
        }
        if graphJSON != nil && (rawNodeID != nil || conditionJSON != nil || rawEnabled != nil) {
            throw CLIError.usage("Do not combine --graph/--graph-file with --node-id, --condition, or --enabled.")
        }
        if (conditionJSON != nil || rawEnabled != nil) && rawNodeID == nil {
            throw CLIError.usage("--condition and --enabled require --node-id.")
        }
        if rawNodeID != nil && conditionJSON == nil && rawEnabled == nil {
            throw CLIError.usage("--node-id requires --condition/--condition-file or --enabled.")
        }

        let targetNodeID: UUID?
        if let rawNodeID {
            guard let parsed = UUID(uuidString: rawNodeID) else {
                throw CLIError.usage("--node-id must be a valid UUID.")
            }
            targetNodeID = parsed
        } else {
            targetNodeID = nil
        }

        let enabledValue: Bool?
        if let rawEnabled {
            switch rawEnabled {
            case "true": enabledValue = true
            case "false": enabledValue = false
            default: throw CLIError.usage("--enabled must be true or false.")
            }
        } else {
            enabledValue = nil
        }

        var editedGraph: WorkflowGraph
        if let graphJSON {
            do {
                editedGraph = try JSONDecoder().decode(WorkflowGraph.self, from: Data(graphJSON.utf8))
            } catch {
                throw CLIError.failed("E_AUTOMATION", "Invalid workflow graph JSON: \(error.localizedDescription)")
            }
        } else {
            editedGraph = workflow.effectiveGraph
        }

        if let targetNodeID {
            guard let index = editedGraph.nodes.firstIndex(where: { $0.id == targetNodeID }) else {
                throw CLIError.failed("E_AUTOMATION", "No workflow graph node matches ID \(targetNodeID.uuidString).")
            }
            if let conditionJSON {
                let condition: WorkflowCondition
                do {
                    condition = try JSONDecoder().decode(WorkflowCondition.self, from: Data(conditionJSON.utf8))
                    try condition.validate()
                } catch {
                    throw CLIError.failed("E_AUTOMATION", "Invalid workflow condition JSON: \(error.localizedDescription)")
                }
                switch editedGraph.nodes[index].kind {
                case .ifElse:
                    editedGraph.nodes[index].kind = .ifElse(condition)
                case .filter:
                    editedGraph.nodes[index].kind = .filter(condition)
                default:
                    throw CLIError.failed("E_AUTOMATION", "--condition can only update an ifElse or filter node.")
                }
            }
            if let enabledValue {
                do {
                    try editedGraph.setEnabled(enabledValue, forNode: targetNodeID)
                } catch {
                    throw CLIError.failed("E_AUTOMATION", error.localizedDescription)
                }
            }
        }

        do {
            try editedGraph.validate()
        } catch {
            throw CLIError.failed("E_AUTOMATION", error.localizedDescription)
        }
        if tidy {
            editedGraph.tidyLayout()
        }

        let updated = AutomationWorkflow(
            id: workflow.id,
            name: workflow.name,
            steps: editedGraph.linearEquivalence() ?? [],
            unify: workflow.unify,
            audioMatch: workflow.audioMatch,
            composite: workflow.composite,
            graph: editedGraph
        )
        do {
            try updated.validate()
        } catch {
            throw CLIError.failed("E_AUTOMATION", error.localizedDescription)
        }

        var exported = try exportSaved(updated, to: command.arguments[1])
        exported["graph"] = try json(editedGraph)
        return exported
    }

    static func mediaContexts(for files: [String], in state: WorkspaceState,
                              graph: WorkflowGraph) async -> [String: WorkflowMediaContext] {
        guard !files.isEmpty else { return [:] }
        let library = state.styleURLs
        let items: [(url: URL, grade: Grade, moments: ClipMoments, mark: MediaMark)] = files.map { file in
            let url = URL(fileURLWithPath: file)
            let grade = (try? state.decision(file).grade(library: library)) ?? Grade()
            return (url: url, grade: grade, moments: state.moments(for: file), mark: state.mark(for: file))
        }
        let inspected = await WorkflowMediaContext.inspectBatch(
            items, savedPlaceNames: state.savedPlaceNames,
            includeBurstGrouping: graph.usesBurstGrouping, facts: graph.requiredFacts
        )
        var result: [String: WorkflowMediaContext] = [:]
        result.reserveCapacity(files.count)
        for (file, item) in zip(files, items) {
            var context = inspected[item.url] ?? WorkflowMediaContext(
                url: item.url,
                grade: item.grade,
                moments: item.moments,
                mark: item.mark
            )
            let baseline = AdditionalCommands.defaultDecision(file, state: state)
            context.baselineInput = InputProfile(rawValue: baseline.input)
            context.baselineAutoMode = AutoMode(rawValue: baseline.auto)
            result[file] = context
        }
        return result
    }

    private static func isReadableRegularFile(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path).mediaFile
        return (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            && FileManager.default.isReadableFile(atPath: url.path)
    }

    private static func resolveScopeFiles(
        _ command: Invocation,
        state: WorkspaceState,
        selectedFiles: [String]?,
        defaultScope: String = "current"
    ) throws -> [String] {
        if let selectedFiles { return selectedFiles }
        let rawScope = command["scope"] ?? defaultScope
        let mappedScope: String = switch rawScope {
        case "selected": "selection"
        case "shown": "filtered"
        default: rawScope
        }
        return try state.scope(mappedScope)
    }

    static func dryRun(
        _ command: Invocation,
        state: WorkspaceState,
        selectedFiles: [String]?
    ) async throws -> (Any, WorkspaceState?) {
        let workflow = try resolve(command.arguments[0], saved: command["saved"] != nil, libraryPath: command["library"])
        let files = try resolveScopeFiles(command, state: state, selectedFiles: selectedFiles)

        var readableFiles: [String] = []
        var readableFlags: [Bool] = []
        readableFiles.reserveCapacity(files.count)
        readableFlags.reserveCapacity(files.count)
        for file in files {
            let readable = isReadableRegularFile(file)
            readableFlags.append(readable)
            if readable { readableFiles.append(file) }
        }

        if selectedFiles != nil {
            let registered = Set(state.files)
            let outside = readableFiles.filter { !registered.contains($0) }
            if !outside.isEmpty { await CameraTagIngest.prepare(outside, state: state) }
        }

        let contextsByFile = await mediaContexts(for: readableFiles, in: state, graph: workflow.effectiveGraph)
        let orderedReadableContexts: [WorkflowMediaContext] = readableFiles.map { file in
            contextsByFile[file] ?? WorkflowMediaContext(
                url: URL(fileURLWithPath: file),
                moments: state.moments(for: file),
                mark: state.mark(for: file)
            )
        }

        var availableStyles: [String: Cube] = [:]
        if workflow.allSteps.contains(where: { !$0.styleDependenciesList.isEmpty }) {
            let library = state.styleURLs
            for url in library {
                if let cube = try? Cube(file: url, library: library) {
                    availableStyles[url.path] = cube
                }
            }
        }

        let baseReport: WorkflowDryRunReport
        do {
            baseReport = try WorkflowGraphEvaluator.dryRun(
                workflow: workflow,
                items: orderedReadableContexts,
                availableStyles: availableStyles
            )
        } catch {
            throw CLIError.failed("E_AUTOMATION", error.localizedDescription)
        }

        let mergedTraces: [WorkflowItemTrace]
        let unreadableCount = files.count - readableFiles.count
        if unreadableCount == 0 {
            mergedTraces = baseReport.itemTraces
        } else {
            var traces: [WorkflowItemTrace] = []
            traces.reserveCapacity(files.count)
            var readableIndex = 0
            for (file, readable) in zip(files, readableFlags) {
                if readable {
                    traces.append(baseReport.itemTraces[readableIndex])
                    readableIndex += 1
                } else {
                    traces.append(WorkflowItemTrace(
                        file: file,
                        visitedNodeIDs: [],
                        traversedEdgeIDs: [],
                        error: "The source is unavailable."
                    ))
                }
            }
            mergedTraces = traces
        }

        let response: [String: Any] = [
            "workflow": describe(workflow),
            "totalItems": files.count,
            "completedItems": baseReport.completedItems,
            "filteredOutItems": baseReport.filteredOutItems,
            "failedItems": baseReport.failedItems + unreadableCount,
            "nodeCounts": Dictionary(uniqueKeysWithValues: baseReport.nodeCounts.map { ($0.key.uuidString, $0.value) }),
            "edgeCounts": Dictionary(uniqueKeysWithValues: baseReport.edgeCounts.map { ($0.key.uuidString, $0.value) }),
            "portCounts": Dictionary(uniqueKeysWithValues: baseReport.portCounts.map { ($0.key.uuidString, $0.value) }),
            "portItems": Dictionary(uniqueKeysWithValues: baseReport.portItems.map { ($0.key.uuidString, $0.value) }),
            "itemTraces": try json(mergedTraces),
        ]
        return (response, nil)
    }

    struct Replay {
        let workflow: AutomationWorkflow
        private let prepared: AutomationWorkflow.Prepared
        private let library: [URL]
        private let referenceGrade: (@Sendable (URL) -> Grade?)?

        private static func hasExecutableMediaGraph(_ workflow: AutomationWorkflow) -> Bool {
            guard let graph = workflow.graph else { return false }
            return graph.nodes.contains { node in
                switch node.kind {
                case .step, .ifElse, .switchRoute, .filter, .merge, .exportPreset, .audioMatch:
                    true
                case .input, .unify, .composite:
                    false
                }
            }
        }

        /// Grade steps only. Without `allowingUnifyOnly`, a workflow with no grade steps is refused, since its Unify
        /// steps replay only through `unify plan|frame|run|recipe --workflow`.
        init(workflow: AutomationWorkflow, library: [URL], allowingUnifyOnly: Bool = false,
             referenceGrade: (@Sendable (URL) -> Grade?)? = nil) throws {
            guard allowingUnifyOnly || Self.hasExecutableMediaGraph(workflow) || !workflow.steps.isEmpty || workflow.hasAudioMatchSteps else {
                if workflow.hasCompositeSteps && !workflow.hasUnifySteps {
                    throw CLIError.failed("E_AUTOMATION", "“\(workflow.name)” has only Composite steps. " +
                        "Replay it with lutty-cli composite plan|frame|run --workflow.")
                }
                throw CLIError.failed("E_AUTOMATION", "“\(workflow.name)” has only Reel steps. " +
                    "Replay it with lutty-cli unify plan|frame|run|recipe --workflow.")
            }
            self.workflow = workflow
            self.library = library
            self.referenceGrade = referenceGrade
            do {
                prepared = try workflow.prepared(stylePaths: library.map(\.path)) { path in
                    try Cube(file: URL(fileURLWithPath: path), library: library)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { throw CLIError.failed("E_AUTOMATION", error.localizedDescription) }
        }

        struct ScheduledExport {
            let nodeID: UUID
            let target: WorkflowExportTarget
            let decision: Decision
        }

        struct Result {
            let decision: Decision
            let gradeChanged: Bool
            let moments: ClipMoments
            let skippedMomentOperations: Int
            /// What the replay couldn't do as recorded, such as match to a missing reference.
            let warnings: [String]
            let trace: WorkflowItemTrace?
            let filteredOut: Bool
            let scheduledExports: [ScheduledExport]

            init(
                decision: Decision,
                gradeChanged: Bool,
                moments: ClipMoments,
                skippedMomentOperations: Int,
                warnings: [String] = [],
                trace: WorkflowItemTrace? = nil,
                filteredOut: Bool = false,
                scheduledExports: [ScheduledExport] = []
            ) {
                self.decision = decision
                self.gradeChanged = gradeChanged
                self.moments = moments
                self.skippedMomentOperations = skippedMomentOperations
                self.warnings = warnings
                self.trace = trace
                self.filteredOut = filteredOut
                self.scheduledExports = scheduledExports
            }
        }

        func applyGraph(
            to original: Decision,
            file: String,
            context: WorkflowMediaContext,
            enhanceDeclined: Set<EnhanceStep> = []
        ) async throws -> Result {
            try Task.checkCancellation()
            let source = URL(fileURLWithPath: file)
            guard try source.mediaFile.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                  FileManager.default.isReadableFile(atPath: source.mediaFile.path) else {
                throw LuttyError.message("The source is unavailable.")
            }
            let video = GradeEngine.isVideo(source)
            let originalGrade = try original.grade(library: library)
            var updatedContext = context
            updatedContext.grade = originalGrade

            let sourceDuration: Double?
            let exactSourceDuration: CMTime?
            if video && workflow.requiresSourceDuration {
                if workflow.hasMomentSteps || workflow.requiresExactSourceDuration {
                    let exact = try await GradeEngine.videoDuration(source)
                    exactSourceDuration = exact
                    sourceDuration = exact.seconds
                } else {
                    exactSourceDuration = nil
                    sourceDuration = try await GradeEngine.videoInfo(source).duration
                }
            } else {
                sourceDuration = nil
                exactSourceDuration = nil
            }

            let applied = try await prepared.applyGraph(
                to: updatedContext,
                sourceDuration: sourceDuration,
                exactSourceDuration: exactSourceDuration,
                enhanceDeclined: enhanceDeclined,
                referenceGrade: referenceGrade
            )

            if applied.filteredOut {
                return Result(
                    decision: original,
                    gradeChanged: false,
                    moments: updatedContext.moments,
                    skippedMomentOperations: applied.skippedMomentOperations,
                    trace: applied.trace,
                    filteredOut: true
                )
            }

            let gradeChanged = EditHistoryChange(media: source, before: originalGrade, after: applied.grade).inferredScope != nil
            let decision = gradeChanged ? try Decision(edited: applied.grade, source: original) : original
            let scheduledExports: [ScheduledExport] = try applied.scheduledExports.map { scheduled in
                let scheduledChanged = EditHistoryChange(media: source, before: originalGrade, after: scheduled.grade).inferredScope != nil
                let scheduledDecision = scheduledChanged ? try Decision(edited: scheduled.grade, source: original) : original
                return ScheduledExport(nodeID: scheduled.nodeID, target: scheduled.target, decision: scheduledDecision)
            }
            return Result(
                decision: decision,
                gradeChanged: gradeChanged,
                moments: applied.moments,
                skippedMomentOperations: applied.skippedMomentOperations,
                warnings: applied.warnings,
                trace: applied.trace,
                filteredOut: false,
                scheduledExports: scheduledExports
            )
        }

        func apply(to original: Decision, file: String, moments: ClipMoments,
                   enhanceDeclined: Set<EnhanceStep> = []) async throws -> Result {
            try Task.checkCancellation()
            guard !workflow.hasBranchingGraph else {
                throw LuttyError.message("Branched workflow graphs must be evaluated with applyGraph.")
            }
            let source = URL(fileURLWithPath: file)
            guard try source.mediaFile.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                  FileManager.default.isReadableFile(atPath: source.mediaFile.path) else {
                throw LuttyError.message("The source is unavailable.")
            }
            let video = GradeEngine.isVideo(source)
            guard video || !workflow.requiresVideo else { throw LuttyError.message("This workflow requires video.") }
            let replaySteps = workflow.graph?.linearEquivalence() ?? workflow.steps
            if replaySteps.isEmpty {
                return Result(decision: original, gradeChanged: false, moments: moments, skippedMomentOperations: 0)
            }
            let originalGrade = try original.grade(library: library)
            if workflow.hasMomentSteps {
                let duration = (workflow.requiresSourceDuration && video) ? try await GradeEngine.videoDuration(source) : nil
                let applied = try await prepared.apply(to: originalGrade, moments: moments, source: source,
                                                       sourceDuration: duration, enhanceDeclined: enhanceDeclined,
                                                       referenceGrade: referenceGrade)
                let changed = EditHistoryChange(media: source, before: originalGrade, after: applied.grade).inferredScope != nil
                let decision = changed ? try Decision(edited: applied.grade, source: original) : original
                return Result(decision: decision, gradeChanged: changed, moments: applied.moments,
                              skippedMomentOperations: applied.skippedMomentOperations, warnings: applied.warnings)
            }
            let duration = (workflow.requiresSourceDuration && video) ? try await GradeEngine.videoInfo(source).duration : nil
            let (grade, warnings) = try await prepared.applyReportingWarnings(
                to: originalGrade, source: source, sourceDuration: duration, enhanceDeclined: enhanceDeclined,
                referenceGrade: referenceGrade)
            let needsChangeCheck = workflow.hasRetouchSteps
                || replaySteps.contains { $0.enhance != nil || $0.changesReelCover }
            let changed = !needsChangeCheck ||
                EditHistoryChange(media: source, before: originalGrade, after: grade).inferredScope != nil
            return Result(decision: changed ? try Decision(edited: grade, source: original) : original, gradeChanged: changed,
                          moments: moments, skippedMomentOperations: 0, warnings: warnings)
        }
    }

    static func referenceGradeLookup(for workflow: AutomationWorkflow,
                                     in state: WorkspaceState) -> (@Sendable (URL) -> Grade?)? {
        let refPaths = workflow.shotMatchReferencePaths
        guard !refPaths.isEmpty else { return nil }
        let libraryURLs = state.styleURLs
        var savedRefGrades: [URL: Grade] = [:]
        for path in refPaths where state.files.contains(path) || state.decisions[path] != nil {
            if let resolved = try? state.decision(path).grade(library: libraryURLs) {
                savedRefGrades[URL(fileURLWithPath: path).standardizedFileURL] = resolved
            }
        }
        guard !savedRefGrades.isEmpty else { return nil }
        let capturedRefGrades = savedRefGrades
        return { url in capturedRefGrades[url.standardizedFileURL] }
    }

    static func run(_ command: Invocation, state: WorkspaceState, selectedFiles: [String]?,
                    preview: Bool) async throws -> (Any, WorkspaceState?) {
        let workflow = try resolve(command.arguments[0], saved: command["saved"] != nil, libraryPath: command["library"])
        let refGradeLookup = referenceGradeLookup(for: workflow, in: state)
        let replay = try Replay(workflow: workflow, library: state.styleURLs, referenceGrade: refGradeLookup)
        let files = try resolveScopeFiles(command, state: state, selectedFiles: selectedFiles)
        let registered = Set(state.files)
        let graphContexts: [String: WorkflowMediaContext] = if workflow.hasGraph {
            await mediaContexts(for: files.filter { registered.contains($0) }, in: state, graph: workflow.effectiveGraph)
        } else {
            [:]
        }
        var rows: [[String: Any]] = []
        var compatibleTargets: [(rowIndex: Int, file: String, url: URL, decision: Decision, ranAudioMatch: Bool)] = []
        var next = state
        var changed = false
        var changedGradeFiles: [String] = []
        var sourceRevisions: [String: UnifyFileFingerprint] = [:]
        let checkRevisions = workflow.hasMomentSteps || workflow.hasRetouchSteps || workflow.allSteps.contains { $0.enhance != nil }
        for file in files {
            do {
                guard registered.contains(file) else {
                    throw LuttyError.message("Add this source to the workspace before previewing or applying its edits.")
                }
                if checkRevisions, !preview {
                    guard let revision = UnifyFileFingerprint.resolved(URL(fileURLWithPath: file)) else {
                        throw LuttyError.message("The source is unavailable.")
                    }
                    sourceRevisions[file] = revision
                }
                let originalMoments = state.moments(for: file)
                let originalDecision = state.decision(file)
                let result: Replay.Result
                if workflow.hasGraph {
                    let context = graphContexts[file] ?? WorkflowMediaContext(
                        url: URL(fileURLWithPath: file),
                        moments: originalMoments,
                        mark: state.mark(for: file)
                    )
                    result = try await replay.applyGraph(
                        to: originalDecision,
                        file: file,
                        context: context,
                        enhanceDeclined: state.enhanceRecord(for: file).declined
                    )
                } else {
                    result = try await replay.apply(
                        to: originalDecision,
                        file: file,
                        moments: originalMoments,
                        enhanceDeclined: state.enhanceRecord(for: file).declined
                    )
                }
                if result.filteredOut {
                    var row: [String: Any] = [
                        "file": file,
                        "compatible": true,
                        "filteredOut": true,
                        "decision": try json(originalDecision),
                    ]
                    if let trace = result.trace {
                        row["trace"] = try json(trace)
                    }
                    rows.append(row)
                    continue
                }
                var row: [String: Any] = ["file": file, "compatible": true, "decision": try json(result.decision)]
                if let trace = result.trace {
                    row["trace"] = try json(trace)
                }
                let warnings = (preview ? workflow.smartMaskWarnings() : []) + result.warnings
                if !warnings.isEmpty { row["warnings"] = warnings }
                if workflow.hasMomentSteps {
                    row["moments"] = try json(result.moments.moments)
                    row["skippedMomentOperations"] = result.skippedMomentOperations
                }
                let rowIndex = rows.count
                rows.append(row)
                let ranAudioMatch = !workflow.hasGraph || (result.trace?.ranEnabledAudioMatch == true)
                compatibleTargets.append((
                    rowIndex: rowIndex,
                    file: file,
                    url: URL(fileURLWithPath: file).standardizedFileURL,
                    decision: result.decision,
                    ranAudioMatch: ranAudioMatch
                ))
                if !preview {
                    if result.gradeChanged {
                        next.decisions[file] = result.decision
                        changedGradeFiles.append(file)
                        changed = true
                    }
                    if result.moments != originalMoments {
                        next.setMoments(result.moments, for: file)
                        changed = true
                    }
                }
            } catch is CancellationError { throw CancellationError() }
            catch {
                if !preview {
                    throw CLIError.failed("E_AUTOMATION",
                        "\(URL(fileURLWithPath: file).lastPathComponent): \(error.localizedDescription)")
                }
                rows.append(["file": file, "compatible": false, "error": error.localizedDescription])
            }
        }
        var audioMatchSummary: [String: Any]?
        var audioMatchError: String?
        let audioMatchTargets = compatibleTargets.filter(\.ranAudioMatch)
        let shouldRunAudioMatch: Bool = if workflow.hasGraph {
            workflow.hasAudioMatchSteps && !audioMatchTargets.isEmpty
        } else {
            workflow.hasAudioMatchSteps && (!audioMatchTargets.isEmpty || files.isEmpty)
        }
        if shouldRunAudioMatch {
            let targetURLs = audioMatchTargets.map(\.url)
            var audioMap: [URL: AudioEdits] = [:]
            audioMap.reserveCapacity(audioMatchTargets.count)
            for item in audioMatchTargets {
                audioMap[item.url] = item.decision.audio ?? AudioEdits()
            }
            do {
                let outcome = try workflow.applyingAudioMatch(to: audioMap, orderedTargets: targetURLs)
                for item in audioMatchTargets {
                    let beforeAudio = item.decision.audio ?? AudioEdits()
                    guard let updatedAudio = outcome.updatedAudioEdits[item.url], updatedAudio != beforeAudio else {
                        continue
                    }
                    var updatedDecision = item.decision
                    updatedDecision.audio = updatedAudio
                    rows[item.rowIndex]["decision"] = try json(updatedDecision)
                    if !preview {
                        next.decisions[item.file] = updatedDecision
                        changed = true
                    }
                }
                audioMatchSummary = [
                    "matchedTargets": outcome.matchedTargets.map(\.path),
                    "changedTargets": outcome.changedTargets.map(\.path),
                    "skippedMissingEntries": outcome.skippedMissingEntries.map(\.target.relativePath),
                    "unmatchedTargets": outcome.unmatchedTargets.map(\.path),
                ]
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if !preview {
                    throw CLIError.failed("E_AUTOMATION", error.localizedDescription)
                }
                audioMatchError = error.localizedDescription
                for item in audioMatchTargets {
                    rows[item.rowIndex] = ["file": item.file, "compatible": false, "error": error.localizedDescription]
                }
            }
        }
        if !preview, !changedGradeFiles.isEmpty {
            next.spreadLinkedLooks(from: state, changedFiles: changedGradeFiles)
            for index in rows.indices {
                if let file = rows[index]["file"] as? String, rows[index]["decision"] != nil {
                    rows[index]["decision"] = try json(next.decision(file))
                }
            }
        }
        if changed {
            for file in files {
                guard let earlier = sourceRevisions[file] else { continue }
                if UnifyFileFingerprint.resolved(URL(fileURLWithPath: file)) != earlier {
                    throw CLIError.failed("E_AUTOMATION",
                        "\(URL(fileURLWithPath: file).lastPathComponent): The source changed while the workflow was running.")
                }
            }
        }
        let skippedCount = rows.count { row in
            (row["compatible"] as? Bool) == false || (row["filteredOut"] as? Bool) == true
        }
        var response: [String: Any] = [
            "workflow": describe(replay.workflow),
            "items": rows,
            "skipped": skippedCount,
        ]
        let workflowWarnings = workflow.smartMaskWarnings()
        if preview && !workflowWarnings.isEmpty { response["warnings"] = workflowWarnings }
        if let audioMatchSummary { response["audioMatch"] = audioMatchSummary }
        if let audioMatchError { response["audioMatchError"] = audioMatchError }
        return (response, changed ? next : nil)
    }
}

extension Decision {
    /// The decision that stores `grade`, keeping the stored form of `original` where the grade leaves it unchanged.
    /// Automation replay and portable edit recipes both read their result back through it.
    init(edited grade: Grade, source original: Decision) throws {
        self = original
        func key(for style: Cube) throws -> String {
            if let stock = style.stockLook { return stock.rawValue }
            if let path = grade.layerStyles.first(where: { $0.value.id == style.id })?.key { return path }
            throw LuttyError.message("Could not identify an imported workflow style.")
        }
        input = grade.input.rawValue
        look = try grade.look.map(key(for:))
        inputLut = try grade.technicalLook.map(key(for:))
        rendering = grade.rendering == .standard && original.rendering == nil ? nil : grade.rendering.rawValue
        strength = grade.strength
        crop = grade.crop == .original ? "original" : grade.crop.rawValue
        rectangle = grade.cropRectangle.map { [$0.minX, $0.minY, $0.width, $0.height] }
        customCropRatio = grade.customCropRatio
        cropVariants = grade.cropVariants.isEmpty ? nil : grade.cropVariants.mapValues { [$0.minX, $0.minY, $0.width, $0.height] }
        geometry = grade.geometry.isIdentity && original.geometry == nil ? nil : (grade.geometry.isIdentity ? nil : grade.geometry.normalized)
        stabilisation = grade.stabilisation.isDefault && original.stabilisation == nil ? nil : (grade.stabilisation.isDefault ? nil : grade.stabilisation)
        clipMotion = (grade.clipMotion.isNeutral && grade.clipMotion.autoEdgeClamp) && original.clipMotion == nil
            ? nil
            : ((grade.clipMotion.isNeutral && grade.clipMotion.autoEdgeClamp) ? nil : grade.clipMotion)
        videoFX = grade.videoFX.isEmpty && original.videoFX == nil ? nil : (grade.videoFX.isEmpty ? nil : grade.videoFX)
        auto = grade.autoMode.rawValue
        autoBias = grade.autoBias
        shotMatch = grade.shotMatch
        retouch = grade.retouch.isEmpty ? nil : grade.retouch
        retouchOperations = grade.retouchOperations.isEmpty ? nil : grade.retouchOperations
        picture = grade.picture == PictureAdjustments() && original.picture == nil ? nil : grade.picture
        styleLayers = grade.styleLayers.isEmpty && original.styleLayers == nil ? nil : grade.styleLayers
        textOverlays = grade.textOverlays.isEmpty && original.textOverlays == nil ? nil : grade.textOverlays
        timeline = grade.timeline == TimelineEdits() && original.timeline == nil ? nil : grade.timeline
        shotGrades = grade.shotGrades.isEmpty && original.shotGrades == nil ? nil : (grade.shotGrades.isEmpty ? nil : grade.shotGrades)
        audio = grade.audio.isNeutral && original.audio == nil ? nil : grade.audio
        pictureReplacements = grade.pictureReplacements.isEmpty && original.pictureReplacements == nil ? nil : (grade.pictureReplacements.isEmpty ? nil : grade.pictureReplacements)
        reelCover = grade.reelCover
    }
}

import Foundation
import LuttyCore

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

    struct Replay {
        let workflow: AutomationWorkflow
        private let prepared: AutomationWorkflow.Prepared
        private let library: [URL]
        private let referenceGrade: (@Sendable (URL) -> Grade?)?

        /// Grade steps only. Without `allowingUnifyOnly`, a workflow with no grade steps is refused, since its Unify
        /// steps replay only through `unify plan|frame|run|recipe --workflow`.
        init(workflow: AutomationWorkflow, library: [URL], allowingUnifyOnly: Bool = false,
             referenceGrade: (@Sendable (URL) -> Grade?)? = nil) throws {
            guard allowingUnifyOnly || !workflow.steps.isEmpty || workflow.hasAudioMatchSteps else {
                if workflow.hasCompositeSteps && !workflow.hasUnifySteps {
                    throw CLIError.failed("E_AUTOMATION", "“\(workflow.name)” has only Composite steps. " +
                        "Replay it with lutty-cli composite plan|frame|run --workflow.")
                }
                throw CLIError.failed("E_AUTOMATION", "“\(workflow.name)” has only Unify steps. " +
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

        struct Result {
            let decision: Decision
            let gradeChanged: Bool
            let moments: ClipMoments
            let skippedMomentOperations: Int
        }

        func apply(to original: Decision, file: String, moments: ClipMoments,
                   enhanceDeclined: Set<EnhanceStep> = []) async throws -> Result {
            try Task.checkCancellation()
            let source = URL(fileURLWithPath: file)
            guard try source.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                  FileManager.default.isReadableFile(atPath: file) else {
                throw LuttyError.message("The source is unavailable.")
            }
            let video = GradeEngine.isVideo(source)
            guard video || !workflow.requiresVideo else { throw LuttyError.message("This workflow requires video.") }
            if workflow.steps.isEmpty {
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
                              skippedMomentOperations: applied.skippedMomentOperations)
            }
            let duration = (workflow.requiresSourceDuration && video) ? try await GradeEngine.videoInfo(source).duration : nil
            let grade = try await prepared.apply(to: originalGrade, source: source, sourceDuration: duration,
                                                 enhanceDeclined: enhanceDeclined,
                                                 referenceGrade: referenceGrade)
            let needsChangeCheck = workflow.hasRetouchSteps
                || workflow.steps.contains { $0.enhance != nil || $0.changesReelCover }
            let changed = !needsChangeCheck ||
                EditHistoryChange(media: source, before: originalGrade, after: grade).inferredScope != nil
            return Result(decision: changed ? try Decision(edited: grade, source: original) : original, gradeChanged: changed,
                          moments: moments, skippedMomentOperations: 0)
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
        let files = try selectedFiles ?? state.scope(command["scope"] ?? "current")
        let registered = Set(state.files)
        var rows: [[String: Any]] = []
        var compatibleTargets: [(rowIndex: Int, file: String, url: URL, decision: Decision)] = []
        var next = state
        var changed = false
        var sourceRevisions: [String: UnifyFileFingerprint] = [:]
        let checkRevisions = workflow.hasMomentSteps || workflow.hasRetouchSteps || workflow.steps.contains { $0.enhance != nil }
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
                let result = try await replay.apply(to: state.decision(file), file: file, moments: originalMoments,
                                                    enhanceDeclined: state.enhanceRecord(for: file).declined)
                var row: [String: Any] = ["file": file, "compatible": true, "decision": try json(result.decision)]
                let maskWarnings = workflow.smartMaskWarnings()
                if preview && !maskWarnings.isEmpty {
                    row["warnings"] = maskWarnings
                }
                if workflow.hasMomentSteps {
                    row["moments"] = try json(result.moments.moments)
                    row["skippedMomentOperations"] = result.skippedMomentOperations
                }
                let rowIndex = rows.count
                rows.append(row)
                compatibleTargets.append((
                    rowIndex: rowIndex,
                    file: file,
                    url: URL(fileURLWithPath: file).standardizedFileURL,
                    decision: result.decision
                ))
                if !preview {
                    if result.gradeChanged {
                        next.decisions[file] = result.decision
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
        if workflow.hasAudioMatchSteps, !compatibleTargets.isEmpty || files.isEmpty {
            let targetURLs = compatibleTargets.map(\.url)
            var audioMap: [URL: AudioEdits] = [:]
            audioMap.reserveCapacity(compatibleTargets.count)
            for item in compatibleTargets {
                audioMap[item.url] = item.decision.audio ?? AudioEdits()
            }
            do {
                let outcome = try workflow.applyingAudioMatch(to: audioMap, orderedTargets: targetURLs)
                for item in compatibleTargets {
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
                for item in compatibleTargets {
                    rows[item.rowIndex] = ["file": item.file, "compatible": false, "error": error.localizedDescription]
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
        var response: [String: Any] = ["workflow": describe(replay.workflow), "items": rows]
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
        reelCover = grade.reelCover
    }
}

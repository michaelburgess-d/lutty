@preconcurrency import AVFoundation
import CoreImage
import Darwin
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyUnify
import LuttyProject
import LuttyWorkflow

/// `unify styles|plan|frame|run`: package ordered photos and videos into one finished movie.
/// Plan, frame and run share one input path so their segment indices always refer to the same sources.
enum UnifyCommands {
    static let styleChoices = UnifyStyle.allCases.map(\.rawValue).joined(separator: "|")

    static func run(_ command: Invocation, workspace: String?, project: ProjectManifest? = nil,
                    projectPath: String? = nil) async throws -> Any {
        if command.command.id == "unify styles" { return try styles() }
        if command.command.id == "unify recipe" { return try await recipe(command, input: Input(command, workspace: workspace)) }
        if command.command.id == "unify run" {
            return try await withRunSignals {
                let input = try await Input(command, workspace: workspace).applyingWorkflowGrades()
                return try await input.reportingWorkflow(in: render(command, input: input, project: project, projectPath: projectPath))
            }
        }
        let input = try await Input(command, workspace: workspace).applyingWorkflowGrades()
        switch command.command.id {
        case "unify plan":
            let resolved = try await resolveReel(input, collectingIssues: true)
            return try input.reportingWorkflow(in: describe(input, resolved: resolved))
        case "unify frame":
            return try await input.reportingWorkflow(in: frame(command, input: input))
        default:
            throw CLIError.usage("Unsupported Unify command.")
        }
    }

    // MARK: Inventory

    static func styles() throws -> [String: Any] {
        let styles: [[String: Any]] = UnifyStyle.allCases.map { style in
            let recipe = style.recipe
            var defaults: [String: Any] = [
                "photoSeconds": recipe.photoSeconds, "maxClipSeconds": recipe.maxClipSeconds,
                "transition": recipe.transition.rawValue, "transitionSeconds": recipe.transitionSeconds,
                "motion": recipe.motion.rawValue, "edgeFadeSeconds": recipe.edgeFadeSeconds,
                "clipAudio": recipe.keepsClipAudio ? "keep" : "mute", "bassDB": recipe.bassDB, "trebleDB": recipe.trebleDB,
                "noiseReduction": recipe.noiseReduction, "letterbox": recipe.letterbox,
                "beforeAfter": recipe.beforeAfter, "beatSync": recipe.beatSync,
                "titleFont": recipe.titleFont, "subtitleFont": recipe.subtitleFont,
            ]
            defaults["targetSeconds"] = recipe.targetSeconds ?? NSNull()
            return ["id": style.rawValue, "title": style.title, "icon": style.icon, "detail": style.detail,
                    "recipe": defaults]
        }
        return [
            "styles": styles,
            "canvases": UnifyOptions.Canvas.allCases.map {
                ["id": $0.rawValue, "title": $0.title, "width": Int($0.size.width), "height": Int($0.size.height)]
            },
            "transitions": UnifyTransition.allCases.map { ["id": $0.rawValue, "title": $0.title] },
            "motions": UnifyMotion.allCases.map { ["id": $0.rawValue, "title": $0.title] },
            "framings": UnifyOptions.Framing.allCases.map(\.rawValue),
            "orders": UnifyOptions.Order.allCases.map(\.rawValue),
            "stylings": UnifyOptions.Styling.allCases.map(\.rawValue),
            "captions": UnifyOptions.Captions.allCases.map(\.rawValue),
            "codecs": UnifyOptions.Codec.allCases.map(\.rawValue),
            "frameRates": UnifyOptions.frameRates,
            "defaults": try json(UnifyOptions()),
        ]
    }

    // MARK: Input

    struct Input {
        /// Ordered sources. Plan segment `item` indices refer to this array.
        let sources: [UnifySource]
        let options: UnifyOptions
        /// The workflow given with `--workflow`. Its Unify steps have shaped `sources` and `options`; its grade steps
        /// apply in `applyingWorkflowGrades()`.
        let workflow: AutomationWorkflow?
        /// Pre-analysis per-file read issues isolated during `unify plan` (`UX-292`).
        let preflightIssues: [UnifyPlan.ItemIssue]
        /// Whether `--edit-for-me` was passed on `unify plan` or `unify run`.
        let editForMe: Bool
        /// Marks, stars and saved Moments the workspace has, by standardized file path.
        let evidence: [String: UnifyEditEvidence]
        /// Per-camera clock corrections from the workspace/project for Date ordering.
        let cameraClocks: CameraClocks
        /// Each source's saved decision, and the imported styles they resolve against.
        private let decisions: [Decision]
        func sharedInput(for source: UnifySource) -> SharedReelInput {
            let grade = source.grade
            let edit = SharedHistoryStore.libraryEdit(
                from: grade,
                lookToken: grade.layerStyles.first { $0.value.id == grade.look?.id }?.key,
                technicalToken: grade.layerStyles.first { $0.value.id == grade.technicalLook?.id }?.key
            )
            return SharedReelInput(source, edit: edit)
        }

        private let library: [URL]
        private let moments: [ClipMoments]
        private let enhanceDeclines: [Set<EnhanceStep>]
        private let skippedMomentOperations: Int
        /// The saved edits of the workflow's Shot Match references.
        private let referenceGrade: (@Sendable (URL) -> Grade?)?
        /// What the workflow couldn't do as recorded, by file.
        private let warnings: [String]

        init(_ command: Invocation, workspace: String?) async throws {
            let id = command.command.id
            let paths = id == "unify plan" ? command.arguments : Array(command.arguments.dropFirst())
            let manifest = command["files-from"]
            let scope = command["scope"]
            let workflow = try UnifyCommands.workflow(command)
            let chosen = [!paths.isEmpty, manifest != nil, scope != nil].filter { $0 }.count
            // A workflow that records its own media may start from an empty reel.
            let bringsMedia = workflow?.unify.contains { step in
                if case .sources = step.change { true } else { false }
            } == true
            guard chosen == 1 || (chosen == 0 && bringsMedia) else {
                throw CLIError.usage("Give media paths, --files-from, or --scope (exactly one).")
            }
            if scope != nil, workspace == nil {
                throw CLIError.usage("--scope needs --workspace FILE before the command.")
            }
            // Read a streamed manifest before touching the workspace (its producer may need the workspace).
            let readInput = {
                let files = try manifest.map { try BatchInput.paths(from: $0, interruptible: id == "unify run", deduplicate: false) }
                    ?? UnifyCommands.ordered(paths)
                return (files, try UnifyCommands.options(command))
            }
            var (files, options) = if let folder = UnifyCommands.recipeFolder(command) {
                try UnifyCommit.withRecipeRead(in: folder, readInput)
            } else {
                try readInput()
            }
            try Task.checkCancellation()
            // Hold the workspace lock only while reading the snapshot, never while rendering.
            let state: WorkspaceState? = if let workspace {
                try await WorkspaceLock.acquire(WorkspaceState.path(workspace), interruptible: id == "unify run").load()
            } else {
                nil
            }
            if let scope, let state { files = try await state.orderedScope(scope) }
            if let workflow {
                // The same replay the app's "Apply to Unify" uses, from the reel these arguments describe.
                let draft = options.draft
                let start = UnifyCommit(files: files.map { URL(fileURLWithPath: $0) }, options: options)
                let result: UnifyCommit
                do { result = try workflow.applyingUnify(to: start) }
                catch is CancellationError { throw CancellationError() }
                catch { throw CLIError.failed("E_AUTOMATION", error.localizedDescription) }
                files = result.files.map(\.path)
                options = result.options
                // Recipe commits omit the quality setting chosen for this invocation.
                options.draft = draft
                try UnifyCommands.checkSoundtrack(options)
            }
            guard !files.isEmpty else { throw CLIError.failed("E_MEDIA", "Choose at least one photo or video for Unify.") }
            var preflightIssues: [UnifyPlan.ItemIssue] = []
            let editForMe = command["edit-for-me"] != nil
            if id == "unify plan" || editForMe {
                var readableFiles: [String] = []
                var readableIndices: [Int] = []
                var seenIssuePaths: Set<String> = []
                var firstError: Error?
                for (index, file) in files.enumerated() {
                    try Task.checkCancellation()
                    do {
                        try UnifyCommands.checkSource(file)
                        readableFiles.append(file)
                        readableIndices.append(index)
                    } catch {
                        // Edit for Me leaves out files it can't read, but never a kept shot.
                        if editForMe, options.shotSettings(at: index, for: URL(fileURLWithPath: file))?.kept == true { throw error }
                        if firstError == nil { firstError = error }
                        let normalizedPath = URL(fileURLWithPath: file).standardizedFileURL.path
                        if seenIssuePaths.insert(normalizedPath).inserted {
                            preflightIssues.append(UnifyPlan.ItemIssue(
                                file: URL(fileURLWithPath: file).itemName,
                                readError: error.localizedDescription
                            ))
                        }
                    }
                }
                if readableFiles.isEmpty {
                    if let firstError { throw firstError }
                    throw CLIError.failed("E_MEDIA", "Choose at least one photo or video for Unify.")
                }
                if let ids = options.shotIDs, ids.count == files.count {
                    options.shotIDs = readableIndices.map { ids[$0] }
                }
                files = readableFiles
            } else {
                for file in files {
                    try Task.checkCancellation()
                    try UnifyCommands.checkSource(file)
                }
            }
            let library = state?.styleURLs ?? []
            // Never-opened clips default to their camera log tag, as in the app.
            await CameraTagIngest.prepare(files, state: state,
                                          beforeRead: id == "unify run" ? UnifyCommands.tagReadTestPause : nil)
            try Task.checkCancellation()
            let decisions = files.map { state?.decision($0) ?? Decision(file: $0) }
            let moments = files.map { state?.moments(for: $0) ?? ClipMoments() }
            let sources = try files.indices.map { index in
                let file = files[index]
                let decision = decisions[index]
                try Task.checkCancellation()
                do {
                    return UnifySource(
                        url: URL(fileURLWithPath: file),
                        grade: try decision.grade(library: library),
                        moments: moments[index]
                    )
                } catch {
                    throw CLIError.failed("E_LOOK", "Could not load the saved grade for \(file). \(error.localizedDescription)")
                }
            }
            let enhanceDeclines = files.map { state?.enhanceRecord(for: $0).declined ?? [] }
            var evidence: [String: UnifyEditEvidence] = [:]
            if editForMe {
                let marksTable = MediaMarkTable(state?.marks)
                let cameraStars = state?.cameraStars ?? [:]
                for (index, file) in files.enumerated() {
                    let key = URL(fileURLWithPath: file).standardizedFileURL.path
                    let mark = marksTable.mark(forPath: key)
                    // Stars nobody has read yet are looked up, as in the app.
                    let facts = state?.cameraFacts?[file] ?? state?.cameraFacts?[key]
                    let stars = facts.map { mark.stars(camera: max($0.stars, cameraStars[file] ?? cameraStars[key] ?? 0)) }
                    evidence[key] = UnifyEditEvidence(mark: mark, stars: stars, moments: moments[index])
                }
            }
            self.init(sources: sources, options: options, workflow: workflow, preflightIssues: preflightIssues,
                      editForMe: editForMe, evidence: evidence,
                      cameraClocks: state?.resolvedCameraClocks ?? CameraClocks(),
                      decisions: decisions, library: library, moments: moments, enhanceDeclines: enhanceDeclines,
                      skippedMomentOperations: 0, referenceGrade: workflow.flatMap { workflow in
                          state.flatMap { AutomationCommands.referenceGradeLookup(for: workflow, in: $0) }
                      }, warnings: [])
        }

        private init(sources: [UnifySource], options: UnifyOptions, workflow: AutomationWorkflow?,
                     preflightIssues: [UnifyPlan.ItemIssue], editForMe: Bool,
                     evidence: [String: UnifyEditEvidence], cameraClocks: CameraClocks,
                     decisions: [Decision], library: [URL],
                     moments: [ClipMoments], enhanceDeclines: [Set<EnhanceStep>], skippedMomentOperations: Int,
                     referenceGrade: (@Sendable (URL) -> Grade?)?, warnings: [String]) {
            self.sources = sources
            self.options = options
            self.workflow = workflow
            self.preflightIssues = preflightIssues
            self.editForMe = editForMe
            self.evidence = evidence
            self.cameraClocks = cameraClocks
            self.decisions = decisions
            self.library = library
            self.moments = moments
            self.enhanceDeclines = enhanceDeclines
            self.skippedMomentOperations = skippedMomentOperations
            self.referenceGrade = referenceGrade
            self.warnings = warnings
        }

        /// The output with what the workflow left out: moments it would have saved, and matches it couldn't solve again.
        func reportingWorkflow(in output: [String: Any]) -> [String: Any] {
            var result = output
            if !warnings.isEmpty { result["warnings"] = (result["warnings"] as? [String] ?? []) + warnings }
            guard let workflow, workflow.hasMomentSteps else { return result }
            result["unsavedMomentSteps"] = workflow.momentStepCount
            result["skippedMomentOperations"] = skippedMomentOperations
            return result
        }

        /// Apply the workflow's grade steps to each source's saved grade, as `automation preview` would, without
        /// saving them. Without grade steps the input is unchanged.
        func applyingWorkflowGrades() async throws -> Input {
            guard let workflow else { return self }
            if workflow.hasBranchingGraph {
                throw CLIError.failed("E_AUTOMATION", "Branched workflow graphs are not supported directly in unify --workflow; apply the workflow with automation apply first.")
            }
            let effectiveSteps = workflow.graph?.linearEquivalence() ?? workflow.steps
            guard !effectiveSteps.isEmpty else { return self }
            let replay = try AutomationCommands.Replay(workflow: workflow, library: library, allowingUnifyOnly: true,
                                                       referenceGrade: referenceGrade)
            var graded: [UnifySource] = []
            var skippedMoments = 0
            var warnings: [String] = []
            for (index, source) in sources.enumerated() {
                try Task.checkCancellation()
                do {
                    let applied = try await replay.apply(to: decisions[index], file: source.url.path, moments: moments[index],
                                                         enhanceDeclined: enhanceDeclines[index])
                    skippedMoments += applied.skippedMomentOperations
                    warnings += applied.warnings.map { "\(source.url.itemName): \($0)" }
                    graded.append(UnifySource(url: source.url, grade: try applied.decision.grade(library: library),
                                              moments: moments[index]))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw CLIError.failed("E_AUTOMATION", "\(source.url.itemName): \(error.localizedDescription)")
                }
            }
            return Input(sources: graded, options: options, workflow: workflow, preflightIssues: preflightIssues,
                         editForMe: editForMe, evidence: evidence, cameraClocks: cameraClocks,
                         decisions: decisions, library: library, moments: moments, enhanceDeclines: enhanceDeclines,
                         skippedMomentOperations: skippedMoments, referenceGrade: referenceGrade, warnings: warnings)
        }
    }

    /// The workflow named by `--workflow`, read like `automation validate` reads it.
    static func workflow(_ command: Invocation) throws -> AutomationWorkflow? {
        guard let reference = command["workflow"] else {
            if command["saved"] != nil || command["library"] != nil {
                throw CLIError.usage("--saved and --library need --workflow.")
            }
            return nil
        }
        return try AutomationCommands.resolve(reference, saved: command["saved"] != nil, libraryPath: command["library"])
    }

    /// `unify recipe DIRECTORY`: write the reel as `files.json` and `options.json`, which the app's Open Reel Recipe
    /// and `unify run --files-from DIRECTORY/files.json --options-file DIRECTORY/options.json` both replay.
    /// Grades are not part of a recipe; workflow grade steps are reported, not written.
    static func recipe(_ command: Invocation, input: Input) throws -> [String: Any] {
        let folder = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]), isDirectory: true)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw CLIError.usage("The recipe folder does not exist: \(folder.path).")
        }
        let commit = UnifyCommit(files: input.sources.map(\.url), options: input.options)
        let files = folder.appending(path: UnifyCommit.filesName)
        let options = folder.appending(path: UnifyCommit.optionsName)
        do {
            try commit.write(to: folder, replacing: false)
        } catch {
            let failure = error as NSError
            let path = failure.userInfo[NSFilePathErrorKey] as? String
            let collision = failure.domain == NSPOSIXErrorDomain && failure.code == Int(EEXIST)
                && (path == files.path || path == options.path)
            throw CLIError.failed(collision ? "E_EXISTS" : "E_IO", error.localizedDescription)
        }
        var result: [String: Any] = [
            "directory": folder.path, "filesPath": files.path, "optionsPath": options.path,
            "inputs": commit.files.map(\.path), "options": try json(commit.options),
        ]
        if let workflow = input.workflow {
            result["workflow"] = AutomationCommands.describe(workflow)
            result["unappliedGradeSteps"] = workflow.gradeStepCount
            if workflow.hasMomentSteps { result["unappliedMomentSteps"] = workflow.momentStepCount }
        }
        return result
    }

    static func checkSoundtrack(_ options: UnifyOptions) throws {
        if let soundtrack = options.audio.soundtrack {
            var info = stat()
            guard stat(soundtrack.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                throw CLIError.failed("E_MEDIA", "Soundtrack file is missing: \(soundtrack.path).")
            }
        }
    }

    /// Absolute paths in the given order, preserving repeated files so a file given twice becomes two shots.
    static func ordered(_ paths: [String]) -> [String] {
        paths.map(WorkspaceState.path)
    }

    static func checkSource(_ file: String) throws {
        guard !VirtualCopyKey.isCopy(file) else {
            throw CLIError.failed("E_MEDIA", "A Reel can’t use a virtual copy. Name its original file instead: \(VirtualCopyKey.sourcePath(of: file)).")
        }
        var info = stat()
        guard stat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, FileManager.default.isReadableFile(atPath: file) else {
            throw CLIError.failed("E_MEDIA", "Unify source is missing or unreadable: \(file).")
        }
        guard MediaFiles.isMedia(URL(fileURLWithPath: file)) else {
            throw CLIError.failed("E_MEDIA", "Unify source is not a supported photo or video: \(file).")
        }
    }

    /// Decode partial options with the core decoder, apply `--style`, and validate ranges.
    /// A relative soundtrack path in an options file resolves against that file's folder.
    static func options(_ command: Invocation) throws -> UnifyOptions {
        var options = UnifyOptions()
        if let text = try BatchInput.jsonOption(command, name: "options") {
            let base = command["options-file"].map {
                URL(fileURLWithPath: WorkspaceState.path($0)).deletingLastPathComponent()
            } ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            options = try decodeOptions(Data(text.utf8), base: base)
        }
        if let style = command["style"] {
            guard let value = UnifyStyle(rawValue: style) else {
                throw CLIError.usage("Unify style must be one of \(UnifyStyle.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            options.style = value
        }
        do { try options.validate() } catch { throw CLIError.usage(error.localizedDescription) }
        try checkSoundtrack(options)
        return options
    }

    static func decodeOptions(_ data: Data, base: URL) throws -> UnifyOptions {
        do {
            return try UnifyCommit.decodeOptions(data, base: base)
        } catch let error as LuttyError {
            throw CLIError.usage(error.localizedDescription)
        } catch {
            throw CLIError.usage("Unify options could not be read. \(error.localizedDescription)")
        }
    }

    private static func recipeFolder(_ command: Invocation) -> URL? {
        guard let files = command["files-from"], files != "-", let options = command["options-file"] else { return nil }
        let manifest = URL(fileURLWithPath: WorkspaceState.path(files))
        let settings = URL(fileURLWithPath: WorkspaceState.path(options))
        guard manifest.lastPathComponent == UnifyCommit.filesName, settings.lastPathComponent == UnifyCommit.optionsName else {
            return nil
        }
        let folder = manifest.deletingLastPathComponent().resolvingSymlinksInPath()
        return folder.path == settings.deletingLastPathComponent().resolvingSymlinksInPath().path ? folder : nil
    }

    // MARK: Commands

    static func prepare(_ input: Input, measuresSpeech: Bool? = nil,
                        progress: (@Sendable (Double) async -> Void)? = nil) async throws -> UnifyProject {
        do {
            return try await Unify.prepare(input.sources, options: input.options,
                                           measuresSpeech: measuresSpeech, cameraClocks: input.cameraClocks,
                                           progress: progress)
        } catch is CancellationError {
            throw CLIError.failed("E_CANCELLED", "The Unify job was cancelled.")
        } catch {
            throw CLIError.failed("E_UNIFY", error.localizedDescription)
        }
    }

    static func prepareCollectingIssues(_ input: Input, measuresSpeech: Bool? = nil,
                                        progress: (@Sendable (Double) async -> Void)? = nil) async throws -> UnifyProject {
        do {
            return try await Unify.prepareCollectingIssues(
                input.sources,
                options: input.options,
                initialIssues: input.preflightIssues,
                measuresSpeech: measuresSpeech,
                cameraClocks: input.cameraClocks,
                progress: progress
            )
        } catch is CancellationError {
            throw CLIError.failed("E_CANCELLED", "The Unify job was cancelled.")
        } catch {
            throw CLIError.failed("E_UNIFY", error.localizedDescription)
        }
    }

    struct PlannedReel {
        let sources: [UnifySource]
        let options: UnifyOptions
        let project: UnifyProject
        let editForMe: UnifyEditForMeResult?
    }

    static func resolveReel(
        _ input: Input,
        collectingIssues: Bool,
        progress: (@Sendable (Double) async -> Void)? = nil
    ) async throws -> PlannedReel {
        guard input.editForMe else {
            let project = collectingIssues
                ? try await prepareCollectingIssues(input, progress: progress)
                : try await prepare(input, progress: progress)
            return PlannedReel(sources: input.sources, options: input.options, project: project, editForMe: nil)
        }
        do {
            let pool = try await Unify.editForMePool(input.sources, reelCount: input.sources.count, options: input.options,
                                                     evidence: input.evidence)
            var measureOptions = input.options
            measureOptions.shotIDs = nil
            let measured = try await Unify.prepareCollectingIssues(pool.sources, options: measureOptions,
                                                                   cameraClocks: input.cameraClocks, progress: progress)
            let result = try await Unify.editForMe(pool, items: measured.items, options: input.options,
                                                   soundtrack: measured.soundtrack)
            var options = result.commit.options
            options.draft = input.options.draft
            let grades = Dictionary(pool.sources.map { ($0.url, $0.grade) }) { first, _ in first }
            let sources = result.items.map { UnifySource(url: $0.url, grade: grades[$0.url] ?? Grade()) }
            let project = UnifyProject(items: result.items, soundtrack: measured.soundtrack, plan: result.plan)
            return PlannedReel(sources: sources, options: options, project: project, editForMe: result)
        } catch is CancellationError {
            throw CLIError.failed("E_CANCELLED", "The Unify job was cancelled.")
        } catch {
            throw CLIError.failed("E_UNIFY", error.localizedDescription)
        }
    }

    static func describe(_ input: Input, resolved: PlannedReel) throws -> [String: Any] {
        let plan = resolved.project.plan
        var result: [String: Any] = [
            "inputs": resolved.sources.map(\.url.path),
            "options": try json(resolved.options),
            "plan": try json(plan),
            "items": try items(resolved.project.items),
            "summary": summary(plan),
        ]
        result["soundtrack"] = try resolved.project.soundtrack.map { try json($0) } ?? NSNull()
        if !plan.itemIssues.isEmpty { result["itemIssues"] = try json(plan.itemIssues) }
        if let workflow = input.workflow { result["workflow"] = AutomationCommands.describe(workflow) }
        addEditForMeFields(to: &result, resolved: resolved)
        return result
    }

    private static func addEditForMeFields(to result: inout [String: Any], resolved: PlannedReel) {
        let plan = resolved.project.plan
        let hasEditDetails = resolved.editForMe != nil || !resolved.options.shots.isEmpty
        guard hasEditDetails else { return }
        if let edit = resolved.editForMe {
            result["editForMe"] = true
            if let notice = edit.notice { result["notice"] = notice }
            var shotAlternatives: [[String: Any]] = []
            for segment in plan.segments where segment.kind == .photo || segment.kind == .clip {
                guard let itemIndex = segment.item,
                      edit.alternatives.indices.contains(itemIndex),
                      let source = segment.source else { continue }
                let choices: [[String: Any]] = edit.alternatives[itemIndex].map { alt in
                    var entry: [String: Any] = ["file": alt.file, "duration": alt.duration]
                    if let start = alt.start { entry["start"] = start }
                    if let reason = alt.reason { entry["reason"] = reason }
                    return entry
                }
                shotAlternatives.append([
                    "index": segment.index,
                    "file": source,
                    "alternatives": choices,
                ])
            }
            result["alternatives"] = shotAlternatives
        }
        var keptShots: [[String: Any]] = []
        var reasons: [[String: Any]] = []
        for segment in plan.segments where segment.kind == .photo || segment.kind == .clip {
            if segment.kept, let source = segment.source {
                var entry: [String: Any] = ["file": source, "duration": segment.duration]
                if let start = segment.sourceStart { entry["sourceStart"] = start }
                if let reason = segment.reason { entry["reason"] = reason }
                keptShots.append(entry)
            }
            if let reason = segment.reason, let source = segment.source {
                reasons.append([
                    "index": segment.index,
                    "file": source,
                    "reason": reason,
                    "kept": segment.kept,
                ])
            }
        }
        result["keptShots"] = keptShots
        result["reasons"] = reasons
    }

    static func summary(_ plan: UnifyPlan) -> [String: Any] {
        var summary: [String: Any] = [
            "style": plan.style.rawValue, "width": plan.width, "height": plan.height, "fps": plan.fps,
            "duration": plan.duration, "frameCount": plan.frameCount, "segments": plan.segments.count,
            "hasAudio": plan.hasAudio, "beatSynced": plan.beatSynced, "warnings": plan.warnings,
        ]
        summary["tempo"] = plan.tempo ?? NSNull()
        if !plan.itemIssues.isEmpty {
            summary["itemIssues"] = plan.itemIssues.map { ["file": $0.file, "readError": $0.readError] }
        }
        return summary
    }

    /// Items with ISO 8601 dates and without the raw audio activity envelope or speech ranges, which can be long.
    static func items(_ items: [UnifyItem]) throws -> Any {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let objects = try JSONSerialization.jsonObject(with: encoder.encode(items)) as? [[String: Any]] ?? []
        return objects.map { item in
            var item = item
            item.removeValue(forKey: "activity")
            item.removeValue(forKey: "speechRanges")
            item.removeValue(forKey: "knownMoments")
            if let rate = item["fps"] as? Double { item.merge(frameRate(rate)) { $1 } }
            return item
        }
    }

    /// `fps` as a whole number when the measured rate is within a thousandth of one (29.999998 reports 30), or the
    /// measured rate to three decimals (29.97). `measuredFps` keeps the exact rate whenever `fps` rounds it.
    static func frameRate(_ rate: Double) -> [String: Any] {
        let nominal = Unify.nominalFrameRate(rate)
        var result: [String: Any] = ["fps": nominal == nominal.rounded() ? Int(nominal) as Any : nominal as Any]
        if nominal != rate { result["measuredFps"] = rate }
        return result
    }

    static func frame(_ command: Invocation, input: Input) async throws -> [String: Any] {
        let output = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        guard ["jpg", "jpeg", "png"].contains(output.pathExtension.lowercased()) else {
            throw CLIError.usage("Use a .jpg, .jpeg, or .png output path.")
        }
        try Render.requireNewFile(output)
        let requested = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") }
        let project = try await prepare(input, measuresSpeech: false)
        let plan = project.plan
        // Without --time, show the middle of the first segment, past the opening fade.
        let time = requested ?? plan.segments.first.map { $0.start + $0.duration / 2 } ?? 0
        guard time <= plan.duration else {
            throw CLIError.usage("time must be between 0 and \(plan.duration) seconds for this plan.")
        }
        let render = Render()
        let image: CIImage
        do {
            image = try await Unify.frame(sources: input.sources, plan: plan, options: input.options, at: time,
                                          engine: render.engine)
        } catch {
            throw CLIError.failed("E_UNIFY", error.localizedDescription)
        }
        try render.write(image, to: output.path)
        var result = render.stillResult(image, file: output.path, time: time)
        result["segments"] = plan.activeSegments(at: time).map(\.index)
        result["summary"] = summary(plan)
        if let workflow = input.workflow { result["workflow"] = AutomationCommands.describe(workflow) }
        return result
    }

    static func render(_ command: Invocation, input: Input, project: ProjectManifest? = nil,
                       projectPath: String? = nil) async throws -> [String: Any] {
        let output = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        guard output.pathExtension.lowercased() == "mp4" else {
            throw CLIError.usage("Unify videos are written as .mp4 files.")
        }
        try Render.requireNewFile(output)
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: output.deletingLastPathComponent().path, isDirectory: &isFolder),
              isFolder.boolValue else {
            throw CLIError.usage("The output folder does not exist: \(output.deletingLastPathComponent().path).")
        }
        let resolved = try await resolveReel(input, collectingIssues: false, progress: analysisTestPause)
        let plan = resolved.project.plan
        let (sources, options) = (resolved.sources, resolved.options)
        do {
            _ = try await Unify.render(sources: sources, plan: plan, options: options, to: output)
        } catch is CancellationError {
            throw CLIError.failed("E_CANCELLED", "The Unify render was cancelled.")
        } catch let failure as UnifyPublicationFailure where failure.errnoCode == EEXIST && failure.url == output {
            throw CLIError.failed("E_EXISTS", "Output already exists at \(output.path).")
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST)
            && (error.userInfo[NSFilePathErrorKey] as? String) == output.path {
            throw CLIError.failed("E_EXISTS", "Output already exists at \(output.path).")
        } catch {
            throw CLIError.failed("E_UNIFY", error.localizedDescription)
        }
        if !options.draft {
            await SharedCommands.recordReel(
                sources.map { input.sharedInput(for: $0) }, options: options, output: output,
                projectID: project?.id, projectPath: projectPath, projectMedia: project?.mediaItems
            )
        }
        var result = try await inspect(output)
        result["inputs"] = sources.map(\.url.path)
        result["options"] = try json(options)
        result["summary"] = summary(plan)
        result["plan"] = try json(plan)
        if let workflow = input.workflow { result["workflow"] = AutomationCommands.describe(workflow) }
        addEditForMeFields(to: &result, resolved: resolved)
        return result
    }

    /// Both signal sources cancel the task that owns input, analysis and rendering. Gate that task
    /// until dispatch has registered the sources, and restore the exact previous dispositions.
    private static func withRunSignals(
        _ run: @escaping @Sendable () async throws -> [String: Any]
    ) async throws -> [String: Any] {
        let (start, gate) = AsyncStream<Void>.makeStream()
        // JSON is only emitted by the caller. Transfer ownership of the result across the task boundary.
        let job = Task { () throws -> Data in
            for await _ in start { break }
            try Task.checkCancellation()
            let result = try await run()
            return try JSONSerialization.data(withJSONObject: result)
        }
        var interrupts: [(Int32, sigaction, DispatchSourceSignal)] = []
        defer {
            gate.finish()
            job.cancel()
            for (number, previous, source) in interrupts.reversed() {
                source.cancel()
                var previous = previous
                sigaction(number, &previous, nil)
            }
        }
        for number in [SIGINT, SIGTERM] {
            var previous = sigaction()
            var ignored = sigaction()
            ignored.__sigaction_u.__sa_handler = SIG_IGN
            sigemptyset(&ignored.sa_mask)
            guard sigaction(number, &ignored, &previous) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { job.cancel() }
            interrupts.append((number, previous, source))
            await withCheckedContinuation { (registered: CheckedContinuation<Void, Never>) in
                source.setRegistrationHandler { registered.resume() }
                source.resume()
            }
        }
        gate.yield(())
        gate.finish()
        do {
            let result = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
            guard let object = try JSONSerialization.jsonObject(with: result) as? [String: Any] else {
                throw CLIError.failed("E_UNIFY", "Could not read the Unify result.")
            }
            return object
        } catch is CancellationError {
            throw CLIError.failed("E_CANCELLED", "The Unify job was cancelled.")
        }
    }

    private static var tagReadTestPause: (@Sendable (URL) async throws -> Void)? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["LUTTY_TEST_UNIFY_TAG_READ_PAUSE"] == "1" {
            return { source in
                FileHandle.standardError.write(Data("Unify tag read paused for \(source.lastPathComponent)\n".utf8))
                try await Task.sleep(for: .seconds(15))
            }
        }
        #endif
        return nil
    }

    private static var analysisTestPause: (@Sendable (Double) async -> Void)? {
        #if DEBUG
        // CLI acceptance synchronizes after the first completed source, while analysis owns the task.
        if ProcessInfo.processInfo.environment["LUTTY_TEST_UNIFY_ANALYSIS_PAUSE"] == "1" {
            return { progress in
                guard progress < 0.75 else { return }
                FileHandle.standardError.write(Data("Unify analysis paused\n".utf8))
                try? await Task.sleep(for: .seconds(15))
            }
        }
        #endif
        return nil
    }

    /// What was actually written, read back from the movie rather than taken from the plan.
    static func inspect(_ movie: URL) async throws -> [String: Any] {
        do {
            return try await inspectTracks(movie)
        } catch where Task.isCancelled {
            // Publication already succeeded. Keep the saved path in the error if cancellation interrupts readback.
            throw CLIError.failed("E_UNIFY", "The movie was saved at \(movie.path), but its metadata could not be read. \(error.localizedDescription)")
        }
    }

    private static func inspectTracks(_ movie: URL) async throws -> [String: Any] {
        let asset = AVURLAsset(url: movie)
        let duration = try await asset.load(.duration).seconds
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw CLIError.failed("E_UNIFY", "The Unify movie has no video track.")
        }
        let (size, transform, rate, frames) = try await video.load(.naturalSize, .preferredTransform,
                                                                  .nominalFrameRate, .timeRange)
        let oriented = CGRect(origin: .zero, size: size).applying(transform).size
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let bytes = (try? movie.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        var result: [String: Any] = [
            "output": movie.path, "width": Int(abs(oriented.width).rounded()), "height": Int(abs(oriented.height).rounded()),
            "duration": duration, "frameCount": Int((frames.duration.seconds * Double(rate)).rounded()),
            "hasAudio": !audio.isEmpty, "fileSize": bytes,
        ]
        result.merge(frameRate(Double(rate))) { $1 }
        return result
    }
}

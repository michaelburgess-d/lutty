import CoreMedia
import Foundation
import LuttyComposite
import LuttyCore
import LuttyFoundation
import LuttyWorkflow

extension CompositeCommands {
    // MARK: - composite chapter list

    static func chapterList(_ command: Invocation, workspace: String?) async throws -> [String: Any] {
        let (project, url) = try loadProject(at: command.arguments[0])
        if command["suggest"] != nil || command["captions"] != nil {
            let plan = try await chapterPlan(for: project, projectURL: url, workspace: workspace)
            let base = effectiveBaseDirectory(for: project, projectURL: url)
            var result: [String: Any] = ["path": url.path, "chapters": plan.chapters.map(chapterPayload),
                                         "count": plan.chapters.count, "text": ExportChapter.formattedList(plan.exportChapters)]
            if command["suggest"] != nil {
                result["suggestions"] = try json(await plan.suggestedChapters(baseDirectory: base, allowAuthorizationPrompt: false))
            }
            if let file = command["captions"] {
                let output = URL(fileURLWithPath: WorkspaceState.path(file))
                guard output.pathExtension.lowercased() == "vtt" else { throw CLIError.usage("Choose a new .vtt file.") }
                try Render.requireNewFile(output)
                let text = try await plan.lessonCaptions(baseDirectory: base, allowAuthorizationPrompt: false)
                try Task.checkCancellation()
                try TranscriptFile.save(text, to: output, replacing: false)
                result["captions"] = output.path
            }
            return result
        }
        let planned = try await resolvePlannedChapters(for: project, projectURL: url, workspace: workspace)
        let items = planned.map(chapterPayload)
        return [
            "path": url.path,
            "count": items.count,
            "chapters": items,
            "text": ExportChapter.formattedList(planned.map(\.exportChapter)),
        ]
    }

    // MARK: - composite chapter add

    static func chapterAdd(_ command: Invocation, workspace: String?) async throws -> [String: Any] {
        let (loaded, url) = try loadProject(at: command.arguments[0])
        guard let rawTime = command["time"] else {
            throw CLIError.usage("--time SECONDS is required.")
        }
        let timeSeconds = try command.number(rawTime, in: 0...86_400, label: "time")

        let id: String
        if let requestedID = command["id"] {
            let trimmed = requestedID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw CLIError.usage("--id must not be empty.")
            }
            guard loaded.mark(forID: trimmed) == nil else {
                throw CLIError.usage("A chapter mark with id '\(trimmed)' already exists.")
            }
            id = trimmed
        } else {
            id = loaded.nextMarkID()
        }

        let label = ExportChapter.cleanedTitle(command["name"])
        let created = CompositeMark(id: id, timeSeconds: timeSeconds, label: label)
        let updated = loaded.addingMark(created)
        return try await commitChapterEdit(
            command, title: "Add Chapter \(id)", before: loaded, after: updated,
            url: url, workspace: workspace, result: ["id": id, "mark": try json(created)]
        )
    }

    // MARK: - composite chapter rename

    static func chapterRename(_ command: Invocation, workspace: String?) async throws -> [String: Any] {
        let (loaded, url) = try loadProject(at: command.arguments[0])
        let id = command.arguments[1]
        guard loaded.mark(forID: id) != nil else {
            throw CLIError.usage("Unknown chapter id '\(id)'.")
        }

        let positionalName = command.arguments.count > 2 ? command.arguments[2] : nil
        let optionName = command["name"]
        let clearName = command["clear-name"] != nil

        if positionalName != nil && optionName != nil {
            throw CLIError.usage("Pass either a positional name or --name, not both.")
        }
        if clearName && (positionalName != nil || optionName != nil) {
            throw CLIError.usage("Use either --name or --clear-name, not both.")
        }

        let nextLabel: String?
        if clearName {
            nextLabel = nil
        } else if let rawName = optionName ?? positionalName {
            nextLabel = ExportChapter.cleanedTitle(rawName)
        } else {
            throw CLIError.usage("Pass a chapter name with --name TEXT (or positional NAME), or pass --clear-name.")
        }

        let updated = loaded.renamingMark(id: id, label: nextLabel)
        guard let storedMark = updated.mark(forID: id) else {
            throw CLIError.failed("E_COMPOSITE", "Updated chapter '\(id)' could not be read back.")
        }
        return try await commitChapterEdit(
            command, title: "Rename Chapter \(id)", before: loaded, after: updated,
            url: url, workspace: workspace, result: ["id": id, "mark": try json(storedMark)]
        )
    }

    // MARK: - composite chapter remove

    static func chapterRemove(_ command: Invocation, workspace: String?) async throws -> [String: Any] {
        let (loaded, url) = try loadProject(at: command.arguments[0])
        let id = command.arguments[1]
        guard loaded.mark(forID: id) != nil else {
            throw CLIError.usage("Unknown chapter id '\(id)'.")
        }

        let updated = loaded.removingMark(id: id)
        return try await commitChapterEdit(
            command, title: "Remove Chapter \(id)", before: loaded, after: updated,
            url: url, workspace: workspace, result: ["removedID": id]
        )
    }

    // MARK: - Helpers

    private static func commitChapterEdit(
        _ command: Invocation, title: String, before: CompositeProject, after: CompositeProject,
        url: URL, workspace: String?, result: [String: Any]
    ) async throws -> [String: Any] {
        let planned = try await resolvePlannedChapters(for: after, projectURL: url, workspace: workspace)
        var response = result
        response["path"] = url.path
        response["chapters"] = planned.map(chapterPayload)
        response["project"] = try json(after)
        if let path = command["emit-workflow"] {
            response["workflowPath"] = try emitCompositeWorkflowStep(
                AutomationCompositeStep(title: title, change: .marks(after.marks)), to: path
            )
        }
        let recorded = try await saveCompositeEdit(
            command, label: title, before: before, after: after, to: url, workspace: workspace
        )
        if workspace != nil { response["historyRecorded"] = recorded }
        return response
    }

    private static func resolvePlannedChapters(
        for project: CompositeProject,
        projectURL: URL,
        workspace: String?
    ) async throws -> [CompositePlannedChapter] {
        guard !project.marks.isEmpty else { return [] }
        do {
            return try await chapterPlan(for: project, projectURL: projectURL, workspace: workspace).chapters
        } catch is CompositeProjectError {
            return project.plannedChapters()
        }
    }

    private static func chapterPlan(
        for project: CompositeProject, projectURL: URL, workspace: String?
    ) async throws -> CompositePlan {
        var sourceDurations: [String: CMTime] = [:]
        var sourceEdits: [String: CompositeSourceEditOverrides] = [:]
        if !project.sources.isEmpty {
            let baseDir = effectiveBaseDirectory(for: project, projectURL: projectURL)
            let (probes, _) = await CompositeRender.probeSourceMetadataResilient(for: project, baseDirectory: baseDir)
            for (sourceID, probe) in probes {
                if let dur = probe.duration, dur.isNumeric, dur > .zero {
                    sourceDurations[sourceID] = dur
                }
            }
            // Trims made in Video change where the export ends, so they count here too.
            if let workspace {
                let state = try await WorkspaceLock.acquire(WorkspaceState.path(workspace)).load()
                sourceEdits = try resolveWorkspaceSourceEdits(
                    for: project.sources, baseDirectory: baseDir, sourceDurations: sourceDurations, state: state)
            }
        }
        return try CompositePlanner.plan(project, sourceDurations: sourceDurations, sourceEdits: sourceEdits)
    }

    static func chapterPayload(_ chapter: CompositePlannedChapter) -> [String: Any] {
        [
            "id": chapter.markID ?? NSNull(),
            "seconds": chapter.seconds,
            "timestamp": chapter.timestamp,
            "title": chapter.title,
        ]
    }
}

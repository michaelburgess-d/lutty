import Foundation
import LuttyComposite
import LuttyCore
import LuttyFoundation
import LuttyWorkflow

/// CLI handlers for reusable Composite lesson themes (`composite theme list|show|save|rename|remove|apply`).
enum CompositeThemeCommands {
    static let storeOnlyCommandIDs: Set<String> = [
        "composite theme list",
        "composite theme show",
        "composite theme rename",
        "composite theme remove",
    ]

    static let readOnlyStoreCommandIDs: Set<String> = [
        "composite theme list",
        "composite theme show",
    ]

    // MARK: - Store-only commands

    static func list(store: CompositeLessonThemeStore = .shared) throws -> [String: Any] {
        do {
            let themes = try store.load()
            return [
                "themes": try themes.map { try savedThemePayload($0) },
                "count": themes.count,
            ]
        } catch {
            throw mapThemeError(error)
        }
    }

    static func show(_ command: Invocation, store: CompositeLessonThemeStore = .shared) throws -> [String: Any] {
        do {
            try store.checkReadable()
            let name = command.arguments[0]
            guard let saved = store.theme(named: name) else {
                throw CLIError.failed("E_COMPOSITE", "There is no saved theme named “\(name)”.")
            }
            return try savedThemePayload(saved)
        } catch {
            throw mapThemeError(error)
        }
    }

    static func rename(_ command: Invocation, store: CompositeLessonThemeStore = .shared) throws -> [String: Any] {
        do {
            let previous = command.arguments[0]
            let updated = try store.rename(previous, to: command.arguments[1])
            var payload = try savedThemePayload(updated)
            payload["previousName"] = previous
            return payload
        } catch {
            throw mapThemeError(error)
        }
    }

    static func remove(_ command: Invocation, store: CompositeLessonThemeStore = .shared) throws -> [String: Any] {
        do {
            let removed = try store.remove(named: command.arguments[0])
            return ["removed": try savedThemePayload(removed)]
        } catch {
            throw mapThemeError(error)
        }
    }

    // MARK: - Save & Apply

    static func save(
        _ command: Invocation,
        workspace: String?,
        store: CompositeLessonThemeStore = .shared
    ) throws -> [String: Any] {
        let project: CompositeProject
        let baseDirectory: URL?
        let fromLabel: String

        if let rawFrom = command["from"] {
            let loaded = try CompositeCommands.loadProject(at: rawFrom)
            project = loaded.project
            baseDirectory = CompositeCommands.effectiveBaseDirectory(for: loaded.project, projectURL: loaded.url)
            fromLabel = loaded.url.path
        } else if let workspace {
            let state = try WorkspaceLock.loadSnapshot(at: URL(fileURLWithPath: WorkspaceState.path(workspace)))
            guard let activeProject = state.compositeProject else {
                throw CLIError.usage("No Composite project in workspace. Pass --from PROJECT.json.")
            }
            project = activeProject
            if let sessionDir = activeProject.sourceSessionDirectory,
               !sessionDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                baseDirectory = URL(fileURLWithPath: sessionDir, isDirectory: true).standardizedFileURL
            } else {
                baseDirectory = nil
            }
            fromLabel = activeProject.name
        } else {
            throw CLIError.usage("Name the source project with --from PROJECT.json.")
        }

        do {
            let saved = try store.save(
                from: project,
                baseDirectory: baseDirectory,
                named: command.arguments[0],
                replace: command["replace"] != nil
            )
            var payload = try savedThemePayload(saved)
            payload["from"] = fromLabel
            payload["replaced"] = command["replace"] != nil
            return payload
        } catch {
            throw mapThemeError(error)
        }
    }

    static func apply(
        _ command: Invocation,
        workspace: String?,
        store: CompositeLessonThemeStore = .shared
    ) async throws -> [String: Any] {
        let saved: SavedCompositeLessonTheme
        do {
            try store.checkReadable()
            let themeName = command.arguments[0]
            guard let found = store.theme(named: themeName) else {
                throw CLIError.failed("E_COMPOSITE", "There is no saved theme named “\(themeName)”.")
            }
            saved = found
        } catch {
            throw mapThemeError(error)
        }

        let missingList = saved.theme.missingFonts()
        var fontReplacements: [String: String] = [:]
        var overrideAllFontsWith: String?

        if let requestedFont = command["font"] {
            let trimmedFont = requestedFont.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let resolvedFont = CompositeLessonTheme.resolveInstalledFontName(trimmedFont) else {
                throw CLIError.failed(
                    "E_COMPOSITE",
                    "Font “\(trimmedFont)” is not installed on this Mac. Choose an installed font family or PostScript name for --font."
                )
            }
            if !missingList.isEmpty {
                for missing in missingList {
                    fontReplacements[missing] = resolvedFont
                }
            } else {
                overrideAllFontsWith = resolvedFont
            }
        } else if !missingList.isEmpty {
            let names = missingList.map { "“\($0)”" }.joined(separator: ", ")
            let verb = missingList.count == 1 ? "is" : "are"
            throw CLIError.failed(
                "E_COMPOSITE",
                "Font \(names) \(verb) not installed on this Mac. Pass --font NAME to use a replacement."
            )
        }

        let projectPathArg = command.arguments.count > 1 ? command.arguments[1] : nil
        let projectURL = projectPathArg.map { URL(fileURLWithPath: WorkspaceState.path($0)) }

        let beforeProject: CompositeProject
        let applyResult: CompositeLessonTheme.ApplyResult
        let changed: Bool
        var historyRecorded = false

        if let workspace {
            let lock = try await WorkspaceLock.acquire(workspace)
            var state = try lock.load()
            let previousWorkspaceProject = state.compositeProject
            if let projectURL {
                beforeProject = try CompositeCommands.loadProject(at: projectURL.path).project
            } else if let existing = state.compositeProject {
                beforeProject = existing
            } else {
                throw CLIError.usage("No Composite project in workspace. Pass PROJECT.json or create a Composite project first.")
            }

            do {
                applyResult = try store.apply(
                    saved.theme,
                    to: beforeProject,
                    fontReplacements: fontReplacements,
                    overrideAllFontsWith: overrideAllFontsWith
                )
                try applyResult.project.validate()
            } catch {
                throw mapThemeError(error)
            }

            changed = applyResult.project != beforeProject
            if changed {
                let beforeState = state
                state.compositeProject = applyResult.project
                let workspaceBeforeOverride: CompositeProject?? = (projectURL != nil && previousWorkspaceProject != beforeProject)
                    ? .some(previousWorkspaceProject)
                    : nil
                try WorkspaceHistory.recordCompositeProject(
                    command: command.command.id,
                    label: "Apply Theme \(saved.name)",
                    before: beforeProject,
                    after: applyResult.project,
                    projectFilePath: projectURL?.path,
                    workspaceBefore: workspaceBeforeOverride,
                    in: &state
                )
                try lock.save(state)
                if let projectURL {
                    do {
                        try CompositeCommands.saveProject(applyResult.project, to: projectURL)
                    } catch {
                        try? lock.save(beforeState)
                        throw error
                    }
                }
                historyRecorded = true
            }
        } else if let projectURL {
            beforeProject = try CompositeCommands.loadProject(at: projectURL.path).project
            do {
                applyResult = try store.apply(
                    saved.theme,
                    to: beforeProject,
                    fontReplacements: fontReplacements,
                    overrideAllFontsWith: overrideAllFontsWith
                )
                try applyResult.project.validate()
            } catch {
                throw mapThemeError(error)
            }
            changed = applyResult.project != beforeProject
            if changed {
                try CompositeCommands.saveProject(applyResult.project, to: projectURL)
            }
        } else {
            throw CLIError.usage("Provide a Composite project path (PROJECT.json), --project PATH.luttyproj, or --workspace FILE.")
        }

        let workflowPath = try command["emit-workflow"].map {
            try CompositeCommands.emitCompositeWorkflowStep(
                AutomationCompositeStep(
                    title: "Apply Theme \(saved.name)",
                    change: .lessonTheme(applyResult.replayTheme)
                ),
                to: $0
            )
        }

        var response: [String: Any] = [
            "theme": saved.name,
            "changed": changed,
            "historyRecorded": historyRecorded,
            "project": try json(applyResult.project),
            "updatedLayouts": applyResult.updatedLayoutIDs,
            "preservedCustomScenes": applyResult.preservedCustomSceneIDs,
            "keptCustomSceneCount": applyResult.preservedCustomSceneIDs.count,
            "keptUnmatchedScenes": applyResult.keptUnmatchedSceneIDs,
            "updatedTitleCards": applyResult.updatedTitleCardCount,
            "updatedBackground": applyResult.updatedBackground,
        ]
        if let note = applyResult.keptOwnLayoutMessage {
            response["note"] = note
        }
        if let projectURL {
            response["path"] = projectURL.path
        }
        if !applyResult.replacedFonts.isEmpty {
            response["replacedFonts"] = applyResult.replacedFonts
        }
        if let workflowPath {
            response["workflowPath"] = workflowPath
        }
        return response
    }

    // MARK: - Payloads & Error Mapping

    static func savedThemePayload(_ saved: SavedCompositeLessonTheme) throws -> [String: Any] {
        var payload: [String: Any] = [
            "name": saved.name,
            "summary": saved.theme.summary,
            "layoutIDs": saved.theme.layouts.map(\.id),
            "layoutCount": saved.theme.layouts.count,
            "hasTitleCardStyle": saved.theme.titleCardStyle != nil,
            "hasBackgroundImage": saved.theme.backgroundImage != nil,
            "fonts": saved.theme.referencedFonts(),
            "theme": try json(saved.theme),
        ]
        let missing = saved.theme.missingFonts()
        if !missing.isEmpty {
            payload["missingFonts"] = missing
        }
        return payload
    }

    private static func mapThemeError(_ error: Error) -> CLIError {
        if let cli = error as? CLIError {
            return cli
        }
        if let exists = error as? CompositeLessonThemeExistsError {
            return .failed("E_EXISTS", "\(exists.errorDescription ?? "That theme already exists.") Pass --replace to overwrite it.")
        }
        if let projectError = error as? CompositeProjectError {
            return ProjectWorkspaceBridge.mapProjectError(projectError)
        }
        if let luttyError = error as? LuttyError {
            return .failed("E_COMPOSITE", luttyError.localizedDescription)
        }
        return .failed("E_COMPOSITE", error.localizedDescription)
    }
}

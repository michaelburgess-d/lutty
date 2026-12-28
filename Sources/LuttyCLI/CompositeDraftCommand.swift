import CoreGraphics
import CoreMedia
import Foundation
import LuttyComposite
import LuttyCore
import LuttyWorkflow

extension CompositeCommands {
    /// `composite draft PROJECT.json [--session FOLDER | --recording PATH [--samples N]] [--disable CHANGES] [--changes-only] [--emit-workflow PATH] [--force]`
    ///
    /// Builds or updates an improved Composite draft from a recorded take session, an imported single recording,
    /// or an existing Composite project, returning the plain list of applied changes without touching originals.
    static func draftProject(_ command: Invocation) async throws -> [String: Any] {
        let projectURL = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        let force = command["force"] != nil
        let changesOnly = command["changes-only"] != nil

        if command["session"] != nil && command["recording"] != nil {
            throw CLIError.usage("Do not combine --session with --recording.")
        }

        let samples: Int? = try command["samples"].map {
            try command.integer($0, in: 1...120, label: "samples")
        }
        let disabledKinds = try parseDisabledDraftChanges(command["disable"])

        let sourceKind: String
        let original: CompositeProject
        let baseDirectory: URL?
        if command["session"] != nil || command["recording"] != nil, !changesOnly {
            if force {
                try requireNotDirectory(projectURL)
            } else {
                try Render.requireNewFile(projectURL)
            }
        }
        if let rawSession = command["session"] {
            sourceKind = "session"
            let sessionDir = URL(fileURLWithPath: WorkspaceState.path(rawSession), isDirectory: true)
            baseDirectory = sessionDir
            let existingForSession = force ? try? CompositeProject.load(from: projectURL) : nil
            do {
                original = try await CompositeProject.fromSession(at: sessionDir, preservingMarksFrom: existingForSession)
            } catch let error as RecordSessionError {
                switch error {
                case .ioFailed:
                    throw CLIError.failed("E_IO", error.localizedDescription)
                default:
                    throw CLIError.failed("E_INVALID", error.localizedDescription)
                }
            } catch let error as CompositeProjectError {
                throw mapProjectError(error)
            } catch {
                throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
            }
        } else if let rawRecording = command["recording"] {
            sourceKind = "recording"
            baseDirectory = nil
            original = try await projectFromRecording(at: WorkspaceState.path(rawRecording), samples: samples ?? 8)
        } else {
            sourceKind = "project"
            let loaded = try loadProject(at: command.arguments[0])
            original = loaded.project
            baseDirectory = effectiveBaseDirectory(for: original, projectURL: loaded.url)
        }

        var proposal: CompositeDraftProposal
        do {
            proposal = try await CompositeDraft.analyze(
                for: original,
                baseDirectory: baseDirectory,
                screenSampleCount: samples ?? 4
            )
        } catch is CancellationError {
            throw CLIError.failed("E_CANCELLED", "Composite draft analysis was cancelled.")
        } catch {
            throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
        }
        proposal.kinds.removeAll { disabledKinds.contains($0) }

        // A project that has a draft already loses the changes that are now disabled.
        let turnedOff = CompositeDraft.changes(in: original).map(\.kind).filter { disabledKinds.contains($0) }
        let kept = CompositeDraft.turningOff(turnedOff, in: original)
        let improved = CompositeDraft.apply(proposal, to: kept)
        do {
            try improved.validate()
        } catch let error as CompositeProjectError {
            throw mapProjectError(error)
        } catch {
            throw CLIError.failed("E_INVALID", error.localizedDescription)
        }

        if !changesOnly {
            try saveProject(improved, to: projectURL)
        }

        var response: [String: Any] = [
            "path": projectURL.path,
            "sourceKind": sourceKind,
            "written": !changesOnly,
            "changes": try json(CompositeDraft.changes(in: improved)),
            "project": try json(improved),
        ]
        if let rawWorkflow = command["emit-workflow"] {
            var steps: [AutomationCompositeStep] = []
            if !turnedOff.isEmpty {
                steps.append(AutomationCompositeStep(title: "Turn Off Draft Changes", change: .turnOffDraft(turnedOff)))
            }
            if let made = proposal.made(from: kept, to: improved) {
                steps.append(AutomationCompositeStep(title: "Improve Recording Draft", change: .improveDraft(made)))
            }
            if !steps.isEmpty {
                response["workflowPath"] = try emitCompositeWorkflowSteps(steps, to: rawWorkflow)
            }
        }
        return response
    }

    /// The project Compose would open for one recording, before any improvement.
    private static func projectFromRecording(at path: String, samples: Int) async throws -> CompositeProject {
        try requireReadableFile(path)
        let url = URL(fileURLWithPath: path)
        let probe = try? await CompositeRender.probeSource(
            CompositeSource(id: "recording", path: path, role: .screen), baseDirectory: nil
        )
        let detection: CompositeRegionDetectionResult
        do {
            detection = try await CompositeAnalysis.detectRegions(at: url, sampleCount: samples)
        } catch is CancellationError {
            throw CLIError.failed("E_CANCELLED", "Composite region detection was cancelled.")
        } catch {
            throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
        }

        var durationSeconds = detection.durationSeconds > 0 ? detection.durationSeconds : nil
        if let probed = probe?.duration, probed.isNumeric, probed > .zero { durationSeconds = probed.seconds }
        let detectedSize = detection.frameWidth > 0 && detection.frameHeight > 0 ? detection.naturalSize : nil
        var project = CompositeProject.fromSingleRecording(
            name: nil,
            recordingPath: path,
            stretches: detection.stretches,
            durationSeconds: durationSeconds,
            naturalSize: probe?.naturalSize ?? detectedSize,
            hasAudio: probe?.hasAudio ?? detection.hasAudio,
            preset: nil,
            silenceTrim: nil,
            hideIgnoredRegions: false
        )
        if probe?.isStillImage ?? MediaFormats.isStill(url) {
            for index in project.sources.indices { project.sources[index].isStillImage = true }
        }
        return project
    }

    private static func parseDisabledDraftChanges(_ raw: String?) throws -> Set<CompositeDraftChange.Kind> {
        guard let raw else { return [] }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CLIError.usage("--disable requires one or more comma-separated change kinds.")
        }
        let validList = CompositeDraftChange.Kind.allCases.map(\.rawValue).joined(separator: ", ")
        var kinds: Set<CompositeDraftChange.Kind> = []
        for token in trimmed.split(separator: ",") {
            let value = token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let kind = CompositeDraftChange.Kind(rawValue: value) else {
                throw CLIError.usage("Unknown draft change kind '\(value)'. Valid kinds: \(validList).")
            }
            kinds.insert(kind)
        }
        return kinds
    }
}

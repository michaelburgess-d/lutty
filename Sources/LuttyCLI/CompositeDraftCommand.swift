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
        let baseline: CompositeProject
        var improved: CompositeProject
        let changes: [CompositeDraftChange]
        let skippedChanges: [CompositeDraftChange]
        let workflowSilenceStart: Double?
        let workflowSilenceEnd: Double?
        let workflowHideOverride: Bool?

        if let rawSession = command["session"] {
            sourceKind = "session"
            if !changesOnly {
                if !force {
                    try Render.requireNewFile(projectURL)
                } else {
                    try requireNotDirectory(projectURL)
                }
            }
            let sessionDir = URL(fileURLWithPath: WorkspaceState.path(rawSession), isDirectory: true)
            do {
                baseline = try await CompositeProject.fromSession(at: sessionDir)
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

            let proposal: CompositeDraftProposal
            do {
                proposal = try await CompositeDraft.analyze(
                    for: baseline,
                    baseDirectory: sessionDir,
                    screenSampleCount: samples ?? 4
                )
            } catch is CancellationError {
                throw CLIError.failed("E_CANCELLED", "Composite draft analysis was cancelled.")
            } catch {
                throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
            }

            let applied = CompositeDraft.apply(
                proposal,
                baseline: baseline,
                to: baseline,
                disabling: disabledKinds
            )
            improved = applied.project
            changes = CompositeDraft.summarizeChanges(from: baseline, to: improved)
            skippedChanges = applied.skippedChanges
            let activeKinds = Set(changes.map(\.kind))
            workflowSilenceStart = activeKinds.contains(.trimLeadingSilence) ? proposal.leadingSilenceMasterSeconds : nil
            let rawEnd = activeKinds.contains(.trimTrailingSilence) ? proposal.trailingSilenceMasterSeconds : nil
            workflowSilenceEnd = validatedSilenceEnd(start: workflowSilenceStart, end: rawEnd)
            workflowHideOverride = activeKinds.contains(.hideIgnoredRegions) ? true : nil

        } else if let rawRecording = command["recording"] {
            sourceKind = "recording"
            if !changesOnly {
                if !force {
                    try Render.requireNewFile(projectURL)
                } else {
                    try requireNotDirectory(projectURL)
                }
            }
            let recordingPath = WorkspaceState.path(rawRecording)
            try requireReadableFile(recordingPath)
            let recordingURL = URL(fileURLWithPath: recordingPath)

            let probeSource = CompositeSource(id: "recording", path: recordingPath, role: .screen)
            let probe = try? await CompositeRender.probeSource(probeSource, baseDirectory: nil)

            let detection: CompositeRegionDetectionResult
            do {
                detection = try await CompositeAnalysis.detectRegions(
                    at: recordingURL,
                    sampleCount: samples ?? 8
                )
            } catch is CancellationError {
                throw CLIError.failed("E_CANCELLED", "Composite region detection was cancelled.")
            } catch {
                throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
            }

            let silenceTrim: (start: Double?, end: Double?)? =
                (detection.silenceTrimStart != nil || detection.silenceTrimEnd != nil)
                ? (detection.silenceTrimStart, detection.silenceTrimEnd)
                : nil
            let naturalSize = probe?.naturalSize ?? (detection.frameWidth > 0 && detection.frameHeight > 0 ? detection.naturalSize : nil)
            let durationSeconds: Double? = {
                if let dur = probe?.duration, dur.isNumeric, dur > .zero {
                    return dur.seconds
                }
                return detection.durationSeconds > 0 ? detection.durationSeconds : nil
            }()
            let hasAudio = probe?.hasAudio ?? detection.hasAudio

            var baseProj = CompositeProject.fromSingleRecording(
                name: nil,
                recordingPath: recordingPath,
                stretches: detection.stretches,
                durationSeconds: durationSeconds,
                naturalSize: naturalSize,
                hasAudio: hasAudio,
                preset: nil,
                silenceTrim: nil,
                hideIgnoredRegions: false
            )
            if probe?.isStillImage ?? MediaFormats.isStill(recordingURL) {
                for idx in baseProj.sources.indices {
                    baseProj.sources[idx].isStillImage = true
                }
            }
            baseline = baseProj

            let naturalSizes: [String: CGSize] = naturalSize.map { size in
                var map: [String: CGSize] = [recordingPath: size, recordingURL.standardizedFileURL.path: size]
                for src in baseline.sources { map[src.id] = size }
                return map
            } ?? [:]

            var candidate = CompositeRegions.applyCleanupPreset(
                .tidy,
                to: baseline,
                naturalSizes: naturalSizes,
                silenceTrim: silenceTrim
            )
            for kind in disabledKinds {
                candidate = CompositeDraft.reverting(kind, in: candidate, baseline: baseline)
            }
            improved = candidate
            changes = CompositeDraft.summarizeChanges(from: baseline, to: improved)
            skippedChanges = []
            let activeKinds = Set(changes.map(\.kind))
            workflowSilenceStart = activeKinds.contains(.trimLeadingSilence) ? silenceTrim?.start : nil
            let rawEnd = activeKinds.contains(.trimTrailingSilence) ? silenceTrim?.end : nil
            workflowSilenceEnd = validatedSilenceEnd(start: workflowSilenceStart, end: rawEnd)
            workflowHideOverride = activeKinds.contains(.hideIgnoredRegions) ? true : nil

        } else {
            sourceKind = "project"
            let loaded = try loadProject(at: command.arguments[0])
            baseline = loaded.project
            let baseDir = effectiveBaseDirectory(for: baseline, projectURL: loaded.url)

            let proposal: CompositeDraftProposal
            do {
                proposal = try await CompositeDraft.analyze(
                    for: baseline,
                    baseDirectory: baseDir,
                    screenSampleCount: samples ?? 4
                )
            } catch is CancellationError {
                throw CLIError.failed("E_CANCELLED", "Composite draft analysis was cancelled.")
            } catch {
                throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
            }

            let applied = CompositeDraft.apply(
                proposal,
                baseline: baseline,
                to: baseline,
                disabling: disabledKinds
            )
            improved = applied.project
            changes = CompositeDraft.summarizeChanges(from: baseline, to: improved)
            skippedChanges = applied.skippedChanges
            let activeKinds = Set(changes.map(\.kind))
            workflowSilenceStart = activeKinds.contains(.trimLeadingSilence) ? proposal.leadingSilenceMasterSeconds : nil
            let rawEnd = activeKinds.contains(.trimTrailingSilence) ? proposal.trailingSilenceMasterSeconds : nil
            workflowSilenceEnd = validatedSilenceEnd(start: workflowSilenceStart, end: rawEnd)
            workflowHideOverride = activeKinds.contains(.hideIgnoredRegions) ? true : nil
        }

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

        let workflowPath: String?
        if let rawWorkflow = command["emit-workflow"] {
            let step = AutomationCompositeStep(
                title: "Improve Recording Draft",
                change: .cleanupPreset(
                    .tidy,
                    silenceTrimStart: workflowSilenceStart,
                    silenceTrimEnd: workflowSilenceEnd,
                    hideIgnoredRegionsOverride: workflowHideOverride
                )
            )
            workflowPath = try emitCompositeWorkflowSteps([step], to: rawWorkflow)
        } else {
            workflowPath = nil
        }

        var response: [String: Any] = [
            "path": projectURL.path,
            "sourceKind": sourceKind,
            "written": !changesOnly,
            "changes": try json(changes),
            "skippedChanges": try json(skippedChanges),
            "project": try json(improved),
        ]
        if let workflowPath {
            response["workflowPath"] = workflowPath
        }
        return response
    }

    private static func validatedSilenceEnd(start: Double?, end: Double?) -> Double? {
        if let start, let end, end <= start {
            return nil
        }
        return end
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

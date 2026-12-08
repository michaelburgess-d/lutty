import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// Shared local ML model preflight evaluator for Batch, Export, Workflows and CLI (`UX-215`, Plan 00).
///
/// Inspects queued grades, recipes or workflows against installed models in `ModelStore` (or live
/// `ModelStatus` snapshots supplied by the UI) and computes:
/// - which downloadable models are missing and their remaining download size in bytes;
/// - whether the action is fully blocked (every target needs a missing model) or partially
///   eligible (some targets can run while others would be skipped);
/// - offline remediation text and a structured CLI `model-missing` payload naming the exact
///   `lutty-cli models fetch …` command to run.
package enum ModelPreflight {
    /// Well-known downloadable model IDs referenced by Lutty features.
    package static let subjectMasksModelID = "sam2.1-small"
    package static let depthModelID = "depth-anything-v2-small"

    /// One missing downloadable model required by one or more target files.
    package struct Requirement: Equatable, Hashable, Identifiable, Sendable {
        package let modelID: String
        package let displayName: String
        package let shortName: String
        package let totalBytes: Int64
        package let remainingBytes: Int64
        package let stepNames: [String]
        package let affectedFileCount: Int
        package let totalFileCount: Int

        package var id: String { modelID }

        /// Exact CLI command a user can run to fetch this model.
        package var fetchCommand: String { "lutty-cli models fetch \(modelID)" }

        package init(
            modelID: String,
            displayName: String,
            shortName: String,
            totalBytes: Int64,
            remainingBytes: Int64,
            stepNames: [String],
            affectedFileCount: Int,
            totalFileCount: Int
        ) {
            self.modelID = modelID
            self.displayName = displayName
            self.shortName = shortName
            self.totalBytes = max(0, totalBytes)
            self.remainingBytes = max(0, remainingBytes)
            self.stepNames = stepNames
            self.affectedFileCount = max(0, affectedFileCount)
            self.totalFileCount = max(0, totalFileCount)
        }
    }

    /// Whether missing models block the entire run or leave a subset of files eligible.
    package enum BlockingMode: Equatable, Sendable {
        /// Every required model is installed (or no target uses a downloadable model).
        case none
        /// Only some target files need a missing model; the remaining `readyCount` files can proceed.
        case partial(readyCount: Int, skippedCount: Int, totalCount: Int)
        /// Every target file requires at least one missing model; disable the primary action.
        case full(totalCount: Int)
    }

    /// Structured failure payload for CLI `export batch` and `automation run` (`UX-215`).
    package struct StructuredError: Codable, Equatable, Sendable {
        package let code: String
        package let message: String
        package let missingModels: [String]
        package let totalDownloadBytes: Int64
        package let fetchCommand: String
        package let isOffline: Bool

        package init(
            code: String = "model-missing",
            message: String,
            missingModels: [String],
            totalDownloadBytes: Int64,
            fetchCommand: String,
            isOffline: Bool
        ) {
            self.code = code
            self.message = message
            self.missingModels = missingModels
            self.totalDownloadBytes = max(0, totalDownloadBytes)
            self.fetchCommand = fetchCommand
            self.isOffline = isOffline
        }
    }

    /// Per-target input describing which downloadable model IDs one file requires.
    package struct FileRequirement: Equatable, Sendable {
        package let fileID: String
        package let modelIDs: Set<String>
        /// Maps a required model ID to the user-facing step name (e.g. `"Click mask"`, `"Depth Effects"`).
        package let stepHints: [String: String]

        package init(fileID: String, modelIDs: Set<String>, stepHints: [String: String] = [:]) {
            self.fileID = fileID
            self.modelIDs = modelIDs
            self.stepHints = stepHints
        }
    }

    /// Complete preflight report consumed by Batch, Export, Workflows and CLI.
    package struct Report: Equatable, Sendable {
        package let missing: [Requirement]
        package let totalDownloadBytes: Int64
        package let totalFileCount: Int
        package let affectedFileCount: Int
        package let readyFileCount: Int
        package let isOffline: Bool
        package let blockingMode: BlockingMode
        package let blockedFileIDs: Set<String>

        package init(
            missing: [Requirement],
            totalDownloadBytes: Int64,
            totalFileCount: Int,
            affectedFileCount: Int,
            readyFileCount: Int,
            isOffline: Bool,
            blockingMode: BlockingMode,
            blockedFileIDs: Set<String> = []
        ) {
            self.missing = missing
            self.totalDownloadBytes = totalDownloadBytes
            self.totalFileCount = totalFileCount
            self.affectedFileCount = affectedFileCount
            self.readyFileCount = readyFileCount
            self.isOffline = isOffline
            self.blockingMode = blockingMode
            self.blockedFileIDs = blockedFileIDs
        }

        package static let ready = Report(
            missing: [],
            totalDownloadBytes: 0,
            totalFileCount: 0,
            affectedFileCount: 0,
            readyFileCount: 0,
            isOffline: false,
            blockingMode: .none,
            blockedFileIDs: []
        )

        package var isReady: Bool { missing.isEmpty }

        package func isFileBlocked(_ fileID: String) -> Bool {
            blockedFileIDs.contains(fileID)
        }

        package func readyFileIDs(from fileIDs: [String]) -> [String] {
            fileIDs.filter { !blockedFileIDs.contains($0) }
        }

        package var isFullyBlocked: Bool {
            if case .full = blockingMode { return true }
            return false
        }

        package var isPartiallyBlocked: Bool {
            if case .partial = blockingMode { return true }
            return false
        }

        package var missingModelIDs: [String] { missing.map(\.modelID) }

        /// Formatted total download size such as `"94 MB"` or `"144 MB"`.
        package var formattedDownloadSize: String {
            ModelPreflight.formatDownloadSize(totalDownloadBytes)
        }

        /// Button title for the inline header download action, or `nil` when nothing is missing.
        package var downloadButtonTitle: String? {
            guard !missing.isEmpty else { return nil }
            let noun = missing.count == 1 ? "Model" : "Models"
            return "Download Required \(noun) · \(formattedDownloadSize)"
        }

        /// Primary-header status line naming missing models, size, or offline remediation.
        package var headerSummary: String? {
            guard !missing.isEmpty else { return nil }
            if isOffline {
                let steps = Array(Set(missing.flatMap(\.stepNames))).sorted()
                let stepPhrase: String
                if let only = steps.first, steps.count == 1 {
                    stepPhrase = "the \(only) step"
                } else if !steps.isEmpty {
                    stepPhrase = steps.joined(separator: " or ")
                } else {
                    stepPhrase = "the ML step"
                }
                return "Offline — connect to download, or remove \(stepPhrase)."
            }
            let names = missing.map(\.shortName).joined(separator: " & ")
            let noun = missing.count == 1 ? "model" : "models"
            return "Needs \(names) \(noun) (\(formattedDownloadSize))"
        }

        /// Partial-blocking primary button title, e.g. `"Export 8 of 12 — 4 need the model"`.
        package func partialActionTitle(verb: String) -> String? {
            guard case let .partial(readyCount, skippedCount, totalCount) = blockingMode, readyCount > 0 else {
                return nil
            }
            let noun = missing.count == 1 ? "the model" : "models"
            let needVerb = skippedCount == 1 ? "needs" : "need"
            return "\(verb) \(readyCount) of \(totalCount) — \(skippedCount) \(needVerb) \(noun)"
        }

        /// CLI fetch command for all missing models.
        package var fetchCommand: String? {
            guard !missing.isEmpty else { return nil }
            if missing.count == 1 {
                return missing[0].fetchCommand
            }
            return missing.map(\.fetchCommand).joined(separator: " && ")
        }

        /// Structured error payload for CLI commands, or `nil` when ready.
        package var cliError: StructuredError? {
            guard !missing.isEmpty, let fetchCommand else { return nil }
            let summary = headerSummary ?? "Missing required ML models."
            return StructuredError(
                message: "\(summary) Run `\(fetchCommand)`.",
                missingModels: missingModelIDs,
                totalDownloadBytes: totalDownloadBytes,
                fetchCommand: fetchCommand,
                isOffline: isOffline
            )
        }
    }

    // MARK: - Feature-to-model discovery

    /// Determines which downloadable ML models a committed `Grade` requires when rendered or exported.
    package static func requiredModels(for grade: Grade) -> (modelIDs: Set<String>, stepHints: [String: String]) {
        var models: Set<String> = []
        var hints: [String: String] = [:]

        for layer in grade.styleLayers where layer.enabled && layer.mask == .smart {
            guard let kind = layer.smartMask?.kind else { continue }
            if kind == .click {
                models.insert(subjectMasksModelID)
                hints[subjectMasksModelID] = "Click mask"
            } else if kind == .depth {
                models.insert(depthModelID)
                hints[depthModelID] = "Depth mask"
            }
        }

        if let depth = grade.picture.depth, !depth.isIdentity {
            models.insert(depthModelID)
            if hints[depthModelID] == nil {
                hints[depthModelID] = "Depth Effects"
            }
        }

        return (models, hints)
    }

    /// Determines which downloadable ML models a `PortableEditRecipe` requires for the ticked `groups`.
    package static func requiredModels(
        for recipe: PortableEditRecipe,
        groups: Set<RecipeGroup>
    ) -> (modelIDs: Set<String>, stepHints: [String: String]) {
        var models: Set<String> = []
        var hints: [String: String] = [:]

        if groups.contains(.styles) && recipe.hasClickSmartMasks {
            models.insert(subjectMasksModelID)
            hints[subjectMasksModelID] = "Click mask"
        }
        if groups.contains(.picture) && recipe.hasDepthEffects {
            models.insert(depthModelID)
            hints[depthModelID] = "Depth Effects"
        }
        if groups.contains(.styles) && recipe.hasDepthSmartMasks {
            models.insert(depthModelID)
            if hints[depthModelID] == nil {
                hints[depthModelID] = "Depth mask"
            }
        }

        return (models, hints)
    }

    /// Determines which downloadable ML models an `AutomationWorkflow` requires when applied.
    package static func requiredModels(
        for workflow: AutomationWorkflow
    ) -> (modelIDs: Set<String>, stepHints: [String: String]) {
        var models: Set<String> = []
        var hints: [String: String] = [:]

        for step in workflow.enabledSteps {
            if step.appliesClickSmartMasks {
                models.insert(subjectMasksModelID)
                hints[subjectMasksModelID] = "Click mask"
            }
            if step.appliesDepthEffects {
                models.insert(depthModelID)
                hints[depthModelID] = "Depth Effects"
            }
            if step.appliesDepthSmartMasks {
                models.insert(depthModelID)
                if hints[depthModelID] == nil {
                    hints[depthModelID] = "Depth mask"
                }
            }
        }

        return (models, hints)
    }

    // MARK: - Evaluation

    /// Evaluates per-file model requirements against a live status lookup (used by UI and unit tests).
    package static func evaluate(
        targets: [FileRequirement],
        statusForModel: (String) -> ModelStatus,
        isOffline: Bool = false,
        catalog: [ModelDescriptor] = ModelManifest.models
    ) -> Report {
        guard !targets.isEmpty else { return .ready }
        let byID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })

        var affectedByModel: [String: Int] = [:]
        var hintsByModel: [String: Set<String>] = [:]
        var missingByModel: [String: (descriptor: ModelDescriptor, remaining: Int64, total: Int64)] = [:]
        var affectedFiles = 0
        var blockedFileIDs: Set<String> = []

        for target in targets {
            var fileMissingAny = false
            for modelID in target.modelIDs {
                guard let descriptor = byID[modelID],
                      case let .download(package) = descriptor.delivery else {
                    continue
                }
                let status = statusForModel(modelID)
                let remaining: Int64
                switch status {
                case .installed, .bundled:
                    continue
                case .partial(let downloaded):
                    remaining = max(0, package.downloadBytes - downloaded)
                case .notInstalled, .corrupt:
                    remaining = package.downloadBytes
                }
                fileMissingAny = true
                affectedByModel[modelID, default: 0] += 1
                if let hint = target.stepHints[modelID], !hint.isEmpty {
                    hintsByModel[modelID, default: []].insert(hint)
                }
                if missingByModel[modelID] == nil {
                    missingByModel[modelID] = (descriptor, remaining, package.downloadBytes)
                }
            }
            if fileMissingAny {
                affectedFiles += 1
                blockedFileIDs.insert(target.fileID)
            }
        }

        guard !missingByModel.isEmpty else {
            return Report(
                missing: [],
                totalDownloadBytes: 0,
                totalFileCount: targets.count,
                affectedFileCount: 0,
                readyFileCount: targets.count,
                isOffline: isOffline,
                blockingMode: .none,
                blockedFileIDs: []
            )
        }

        // Keep manifest catalog order for deterministic display across UI and CLI.
        let orderedIDs = catalog.map(\.id).filter { missingByModel[$0] != nil }
        let requirements: [Requirement] = orderedIDs.compactMap { id in
            guard let entry = missingByModel[id] else { return nil }
            let short = shortDisplayName(for: entry.descriptor)
            let steps = Array(hintsByModel[id] ?? []).sorted()
            return Requirement(
                modelID: id,
                displayName: entry.descriptor.displayName,
                shortName: short,
                totalBytes: entry.total,
                remainingBytes: entry.remaining,
                stepNames: steps.isEmpty ? [short] : steps,
                affectedFileCount: affectedByModel[id, default: 0],
                totalFileCount: targets.count
            )
        }

        let totalBytes = requirements.reduce(Int64(0)) { $0 + $1.remainingBytes }
        let readyFiles = max(0, targets.count - affectedFiles)
        let mode: BlockingMode = affectedFiles >= targets.count
            ? .full(totalCount: targets.count)
            : .partial(readyCount: readyFiles, skippedCount: affectedFiles, totalCount: targets.count)

        return Report(
            missing: requirements,
            totalDownloadBytes: totalBytes,
            totalFileCount: targets.count,
            affectedFileCount: affectedFiles,
            readyFileCount: readyFiles,
            isOffline: isOffline,
            blockingMode: mode,
            blockedFileIDs: blockedFileIDs
        )
    }

    /// Merges multiple preflight reports (for example Batch Apply + Batch Export) into one combined
    /// report preserving every unique missing model in deterministic catalog order.
    package static func merge(
        _ reports: [Report],
        catalog: [ModelDescriptor] = ModelManifest.models
    ) -> Report {
        let nonReady = reports.filter { !$0.isReady }
        guard !nonReady.isEmpty else { return .ready }
        if nonReady.count == 1 { return nonReady[0] }

        var byID: [String: Requirement] = [:]
        for report in nonReady {
            for req in report.missing {
                if let existing = byID[req.modelID] {
                    let mergedSteps = Array(Set(existing.stepNames).union(req.stepNames)).sorted()
                    byID[req.modelID] = Requirement(
                        modelID: req.modelID,
                        displayName: existing.displayName,
                        shortName: existing.shortName,
                        totalBytes: max(existing.totalBytes, req.totalBytes),
                        remainingBytes: max(existing.remainingBytes, req.remainingBytes),
                        stepNames: mergedSteps,
                        affectedFileCount: max(existing.affectedFileCount, req.affectedFileCount),
                        totalFileCount: max(existing.totalFileCount, req.totalFileCount)
                    )
                } else {
                    byID[req.modelID] = req
                }
            }
        }

        let catalogOrder = catalog.map(\.id)
        let orderedFromCatalog = catalogOrder.compactMap { byID.removeValue(forKey: $0) }
        let remaining = byID.values.sorted { $0.modelID < $1.modelID }
        let mergedMissing = orderedFromCatalog + remaining

        let totalBytes = mergedMissing.reduce(Int64(0)) { $0 + $1.remainingBytes }
        let totalFiles = nonReady.map(\.totalFileCount).max() ?? 0
        let affectedFiles = nonReady.map(\.affectedFileCount).max() ?? 0
        let readyFiles = max(0, totalFiles - affectedFiles)
        let isOffline = nonReady.contains(where: \.isOffline)
        let blockedFileIDs = nonReady.reduce(into: Set<String>()) { $0.formUnion($1.blockedFileIDs) }
        let mode: BlockingMode = nonReady.contains(where: \.isFullyBlocked)
            ? .full(totalCount: totalFiles)
            : .partial(readyCount: readyFiles, skippedCount: affectedFiles, totalCount: totalFiles)

        return Report(
            missing: mergedMissing,
            totalDownloadBytes: totalBytes,
            totalFileCount: totalFiles,
            affectedFileCount: affectedFiles,
            readyFileCount: readyFiles,
            isOffline: isOffline,
            blockingMode: mode,
            blockedFileIDs: blockedFileIDs
        )
    }

    /// Convenience evaluator backed directly by `ModelStore` (for CLI and headless tests).
    package static func evaluate(
        targets: [FileRequirement],
        store: ModelStore = .shared,
        isOffline: Bool = ModelStore.defaultIsOffline(),
        catalog: [ModelDescriptor] = ModelManifest.models
    ) async -> Report {
        var uniqueIDs = Set<String>()
        for target in targets {
            uniqueIDs.formUnion(target.modelIDs)
        }
        var statuses: [String: ModelStatus] = [:]
        for id in uniqueIDs {
            statuses[id] = await store.status(for: id)
        }
        return evaluate(
            targets: targets,
            statusForModel: { statuses[$0] ?? .notInstalled },
            isOffline: isOffline,
            catalog: catalog
        )
    }

    /// Evaluates a list of `(fileID, Grade)` pairs for Batch or Export preflight.
    package static func evaluateGrades(
        _ items: [(fileID: String, grade: Grade)],
        statusForModel: (String) -> ModelStatus,
        isOffline: Bool = false,
        catalog: [ModelDescriptor] = ModelManifest.models
    ) -> Report {
        let requirements = items.map { item -> FileRequirement in
            let req = requiredModels(for: item.grade)
            return FileRequirement(fileID: item.fileID, modelIDs: req.modelIDs, stepHints: req.stepHints)
        }
        return evaluate(targets: requirements, statusForModel: statusForModel, isOffline: isOffline, catalog: catalog)
    }

    /// Evaluates applying a recipe to `fileCount` target files.
    package static func evaluateRecipe(
        _ recipe: PortableEditRecipe,
        groups: Set<RecipeGroup>,
        fileCount: Int,
        statusForModel: (String) -> ModelStatus,
        isOffline: Bool = false,
        catalog: [ModelDescriptor] = ModelManifest.models
    ) -> Report {
        guard fileCount > 0 else { return .ready }
        let req = requiredModels(for: recipe, groups: groups)
        guard !req.modelIDs.isEmpty else { return .ready }
        let targets = (0..<fileCount).map {
            FileRequirement(fileID: "target-\($0)", modelIDs: req.modelIDs, stepHints: req.stepHints)
        }
        return evaluate(targets: targets, statusForModel: statusForModel, isOffline: isOffline, catalog: catalog)
    }

    /// Evaluates running a workflow on `fileCount` target files.
    package static func evaluateWorkflow(
        _ workflow: AutomationWorkflow,
        fileCount: Int,
        statusForModel: (String) -> ModelStatus,
        isOffline: Bool = false,
        catalog: [ModelDescriptor] = ModelManifest.models
    ) -> Report {
        guard fileCount > 0 else { return .ready }
        let req = requiredModels(for: workflow)
        guard !req.modelIDs.isEmpty else { return .ready }
        let targets = (0..<fileCount).map {
            FileRequirement(fileID: "target-\($0)", modelIDs: req.modelIDs, stepHints: req.stepHints)
        }
        return evaluate(targets: targets, statusForModel: statusForModel, isOffline: isOffline, catalog: catalog)
    }

    // MARK: - Formatting helpers

    package static func shortDisplayName(for descriptor: ModelDescriptor) -> String {
        descriptor.displayName.split(separator: " (").first.map(String.init) ?? descriptor.displayName
    }

    package static func formatDownloadSize(_ bytes: Int64) -> String {
        let clamped = max(0, bytes)
        if clamped >= 1_000_000_000 {
            let gb = Double(clamped) / 1_000_000_000.0
            return String(format: "%.1f GB", locale: Locale(identifier: "en_GB"), gb)
        }
        let mb = max(1, Int((Double(clamped) / 1_000_000.0).rounded()))
        return "\(mb) MB"
    }
}

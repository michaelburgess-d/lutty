import CoreGraphics
import CoreImage
import Foundation
import LuttyCore
import LuttyFoundation

/// Cache hit status recorded during an unlocked `AnalysisCache` warm pass ahead of `WorkspaceLock`.
struct ShotMatchCacheWarmResult: Sendable {
    let referenceCacheHit: Bool
    let targetCacheHits: [String: Bool]
}

extension WorkspaceOperation {
    func shotMatch() async throws -> (Any, WorkspaceState?) {
        guard command["file"] == nil || command["scope"] == nil else {
            throw CLIError.usage("Choose either --file or --scope.")
        }
        switch id {
        case "grade match apply":
            return try await applyShotMatch()
        case "grade match show":
            return try await showShotMatch()
        case "grade match set":
            return try await setShotMatch()
        case "grade match remove":
            return try await removeShotMatch()
        default:
            throw CLIError.usage(command.command.usage)
        }
    }

    /// Pre-warms `AnalysisCache` for `grade match apply` on an unlocked workspace snapshot before acquiring
    /// `WorkspaceLock`: prepares the reference once and extracts target stats with bounded concurrency.
    func warmShotMatchCache() async throws -> ShotMatchCacheWarmResult {
        guard command["file"] == nil || command["scope"] == nil else {
            throw CLIError.usage("Choose either --file or --scope.")
        }
        let spec = try await prepareApplySpec()
        let matcher = ShotMatcher(engine: GradeEngine(context: SharedCIContexts.working), useCache: true)

        let preparedRef: PreparedShotMatchReference
        do {
            preparedRef = try await matcher.prepareReference(
                spec.referenceInput,
                referenceMode: spec.referenceMode,
                useCache: true
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CLIError.failed("E_SHOT_MATCH", "\(spec.refURL.lastPathComponent): \(error.localizedDescription)")
        }

        let targetEntries: [(key: String, target: ShotMatchTarget, input: ShotMatchInput)] = try spec.targets.map { target in
            let decision = state.decision(target.file)
            let targetGrade = try decision.grade(library: state.styleURLs)
            let input = ShotMatchInput(
                url: target.url,
                grade: spec.referenceMode == .light ? targetGrade.withoutLook : targetGrade,
                frameTime: nil,
                shotSectionID: target.shotID
            )
            return (Self.warmTargetKey(target), target, input)
        }

        let concurrency = min(4, max(1, ProcessInfo.processInfo.activeProcessorCount))
        let targetHits: [String: Bool] = try await withThrowingTaskGroup(of: (String, Bool).self) { group in
            var nextIndex = 0
            func enqueueNext() {
                guard !Task.isCancelled, nextIndex < targetEntries.count else { return }
                let entry = targetEntries[nextIndex]
                nextIndex += 1
                group.addTask {
                    try Task.checkCancellation()
                    do {
                        let hit = try await matcher.warmTargetCache(for: entry.input, useCache: true)
                        return (entry.key, hit)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        throw CLIError.failed("E_SHOT_MATCH", "\(entry.target.url.lastPathComponent): \(error.localizedDescription)")
                    }
                }
            }
            for _ in 0..<min(concurrency, targetEntries.count) { enqueueNext() }
            var hits: [String: Bool] = [:]
            hits.reserveCapacity(targetEntries.count)
            for try await (key, hit) in group {
                hits[key] = hit
                enqueueNext()
            }
            return hits
        }

        return ShotMatchCacheWarmResult(referenceCacheHit: preparedRef.cacheHit, targetCacheHits: targetHits)
    }

    // MARK: - grade match apply

    private struct ShotMatchApplySpec {
        let refURL: URL
        let referenceTime: Double?
        let referenceMode: ShotMatchReference.Mode
        let options: ShotMatchOptions
        let skinAwareMode: ShotMatchSkinAwareMode
        let dryRun: Bool
        let useCache: Bool
        let targets: [ShotMatchTarget]
        let referenceInput: ShotMatchInput
    }

    private func prepareApplySpec() async throws -> ShotMatchApplySpec {
        guard let rawReference = command["reference"] else {
            throw CLIError.usage("Provide --reference PATH.")
        }
        guard command["skin-aware"] == nil || command["no-skin-aware"] == nil else {
            throw CLIError.usage("Use either --skin-aware or --no-skin-aware, not both.")
        }

        let refPath = WorkspaceState.mediaPath(rawReference)
        let refURL = URL(fileURLWithPath: refPath).standardizedFileURL
        let sourceFile = refURL.mediaFile
        let isRegular = (try? sourceFile.resolvingSymlinksInPath()
            .resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        guard isRegular, FileManager.default.isReadableFile(atPath: sourceFile.path) else {
            throw CLIError.failed("E_MEDIA", "Reference file is unavailable: \(refURL.itemName).")
        }
        guard MediaFiles.isMedia(refURL) else {
            throw CLIError.failed("E_MEDIA", "Unsupported reference media: \(refURL.itemName).")
        }

        let referenceTime = try command["reference-time"].map {
            try command.number($0, in: 0...86_400, label: "reference-time")
        }
        if referenceTime != nil && !GradeEngine.isVideo(refURL) {
            throw CLIError.usage("--reference-time requires a video reference.")
        }

        let defaultModeName = SettingsStore.shared.string(for: "editing.shotMatch.defaultMode")
            ?? ShotMatchReference.Mode.graded.rawValue
        let modeName = try command.choice(
            command["reference-mode"] ?? defaultModeName,
            from: ShotMatchReference.Mode.allCases.map(\.rawValue),
            label: "reference-mode"
        )
        let referenceMode = ShotMatchReference.Mode(rawValue: modeName) ?? .graded

        let strength = try command["strength"].map {
            try command.number($0, in: ShotMatchOptions.strengthRange, label: "strength")
        } ?? 1.0
        let toneStrength = try command["tone-strength"].map {
            try command.number($0, in: ShotMatchOptions.unitRange, label: "tone-strength")
        } ?? 1.0
        let colorStrength = try command["color-strength"].map {
            try command.number($0, in: ShotMatchOptions.unitRange, label: "color-strength")
        } ?? 1.0
        let skinAwareDefaultOn = SettingsStore.shared.value(for: "editing.shotMatch.skinAwareWhenFacesFound")?.boolValue ?? true
        let skinAwareMode: ShotMatchSkinAwareMode = if command["skin-aware"] != nil {
            .on
        } else if command["no-skin-aware"] != nil {
            .off
        } else {
            skinAwareDefaultOn ? .auto : .off
        }
        let skinAware = skinAwareMode == .on
        let skinProtection = try command["skin-protection"].map {
            try command.number($0, in: ShotMatchOptions.unitRange, label: "skin-protection")
        } ?? 0.65

        let options = ShotMatchOptions(
            strength: strength,
            toneStrength: toneStrength,
            colorStrength: colorStrength,
            skinAware: skinAware,
            skinProtection: skinProtection,
            enabled: true
        )

        let dryRun = command["dry-run"] != nil
        // Keep `--dry-run` free of AnalysisCache disk writes (including LRU access updates).
        let useCache = command["no-cache"] == nil && !dryRun
        let targets = try await resolveShotMatchTargets()

        // Ensure default-input videos (e.g. Apple Log) resolve their camera log tags even in read-only `--dry-run`
        // mode and for external reference clips outside the workspace.
        let cameraTagCandidates = Array(Set(targets.map(\.file) + [refPath]))
        await CameraTagIngest.prepare(cameraTagCandidates, state: state)

        let referenceGrade: Grade
        if state.files.contains(refPath) || state.decisions[refPath] != nil {
            referenceGrade = try state.decision(refPath).grade(library: state.styleURLs)
        } else {
            var external = Grade()
            external.input = PreviewMedia.defaultInput(for: refURL, inherited: nil)
            external.autoMode = .off
            referenceGrade = external
        }
        let referenceInput = ShotMatchInput(
            url: refURL,
            grade: referenceGrade,
            frameTime: referenceTime,
            shotSectionID: nil
        )
        return ShotMatchApplySpec(
            refURL: refURL,
            referenceTime: referenceTime,
            referenceMode: referenceMode,
            options: options,
            skinAwareMode: skinAwareMode,
            dryRun: dryRun,
            useCache: useCache,
            targets: targets,
            referenceInput: referenceInput
        )
    }

    private func applyShotMatch() async throws -> (Any, WorkspaceState?) {
        let spec = try await prepareApplySpec()
        let matcher = ShotMatcher(engine: GradeEngine(context: SharedCIContexts.working), useCache: spec.useCache)
        let preparedReference: PreparedShotMatchReference
        do {
            preparedReference = try await matcher.prepareReference(
                spec.referenceInput,
                referenceMode: spec.referenceMode,
                useCache: spec.useCache
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw CLIError.failed("E_SHOT_MATCH", "\(spec.refURL.lastPathComponent): \(error.localizedDescription)")
        }

        var next = state
        var changed = false
        var rows: [[String: Any]] = []
        rows.reserveCapacity(spec.targets.count)
        var skipped: [[String: Any]] = []
        var targetGrades: [Grade] = []
        targetGrades.reserveCapacity(spec.targets.count)
        var referenceFacesDetected = preparedReference.facesDetected
        var referenceCacheHit = preparedReference.cacheHit && (shotMatchWarm?.referenceCacheHit ?? true)

        for target in spec.targets {
            try Task.checkCancellation()
            var decision = next.decision(target.file)
            let targetGrade = try decision.grade(library: state.styleURLs)
            targetGrades.append(targetGrade)
            let targetInput = ShotMatchInput(
                url: target.url,
                grade: targetGrade,
                frameTime: nil,
                shotSectionID: target.shotID
            )
            let result: ShotMatchResult
            do {
                result = try await matcher.match(
                    target: targetInput,
                    preparedReference: preparedReference,
                    options: spec.options,
                    skinAwareMode: spec.skinAwareMode,
                    useCache: spec.useCache
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw CLIError.failed("E_SHOT_MATCH", "\(target.url.lastPathComponent): \(error.localizedDescription)")
            }

            referenceFacesDetected = result.referenceFacesDetected
            referenceCacheHit = result.referenceCacheHit && (shotMatchWarm?.referenceCacheHit ?? true)
            let reportedTargetCacheHit = result.targetCacheHit && (shotMatchWarm?.targetCacheHits[Self.warmTargetKey(target)] ?? true)

            if let skippedReason = result.skippedReason {
                skipped.append([
                    "target": target.file,
                    "shotID": target.shotID?.uuidString ?? NSNull(),
                    "reason": skippedReason,
                ])
            } else if let shotID = target.shotID {
                var shotGrades = decision.shotGrades ?? ShotGrades()
                if shotGrades.shotMatch(for: shotID) != result.layer {
                    shotGrades.setShotMatch(result.layer, for: shotID)
                    decision.shotGrades = shotGrades.isEmpty ? nil : shotGrades
                    next.decisions[target.file] = decision
                    changed = true
                }
            } else {
                if decision.shotMatch != result.layer {
                    decision.shotMatch = result.layer
                    next.decisions[target.file] = decision
                    changed = true
                }
            }

            rows.append(try Self.applyResultRow(target: target, result: result, reportedCacheHit: reportedTargetCacheHit))
        }

        let warnings = await collectShotMatchWarnings(spec: spec, targetGrades: targetGrades)
        let payload: [String: Any] = [
            "dryRun": spec.dryRun,
            "reference": [
                "path": spec.refURL.path,
                "frameTime": spec.referenceTime.map { $0 as Any } ?? NSNull(),
                "mode": spec.referenceMode.rawValue,
                "facesDetected": referenceFacesDetected,
                "cacheHit": referenceCacheHit,
            ] as [String: Any],
            "warnings": warnings,
            "skipped": skipped,
            "results": rows,
        ]
        return (payload, changed && !spec.dryRun ? next : nil)
    }

    // MARK: - grade match show

    private func showShotMatch() async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        let url = URL(fileURLWithPath: file).standardizedFileURL
        let decision = state.decision(file)
        let shotID = try await resolveOptionalShotID(for: url, decision: decision)
        let layer: ShotMatchLayer? = if let shotID {
            decision.shotGrades?.shotMatch(for: shotID)
        } else {
            decision.shotMatch
        }
        var payload: [String: Any] = [
            "file": file,
            "shotID": shotID?.uuidString ?? NSNull(),
            "hasMatch": layer != nil,
            "match": try layer.map(json) ?? NSNull(),
        ]
        if let layer {
            payload["isIdentity"] = layer.isIdentity
            payload["effective"] = Self.effectiveParametersPayload(layer.parameters)
        }
        return (payload, nil)
    }

    // MARK: - grade match set

    private func setShotMatch() async throws -> (Any, WorkspaceState?) {
        guard command["skin-aware"] == nil || command["no-skin-aware"] == nil else {
            throw CLIError.usage("Use either --skin-aware or --no-skin-aware, not both.")
        }

        let strength = try command["strength"].map {
            try command.number($0, in: ShotMatchOptions.strengthRange, label: "strength")
        }
        let toneStrength = try command["tone-strength"].map {
            try command.number($0, in: ShotMatchOptions.unitRange, label: "tone-strength")
        }
        let colorStrength = try command["color-strength"].map {
            try command.number($0, in: ShotMatchOptions.unitRange, label: "color-strength")
        }
        let skinProtection = try command["skin-protection"].map {
            try command.number($0, in: ShotMatchOptions.unitRange, label: "skin-protection")
        }
        let skinAware: Bool? = if command["skin-aware"] != nil {
            true
        } else if command["no-skin-aware"] != nil {
            false
        } else {
            nil
        }
        let enabled: Bool? = try command["enabled"].map { raw in
            try parseCLIBool(raw, option: "enabled", command: command)
        }
        let exposureEV = try command["exposure"].map {
            try command.number($0, in: ShotMatchParameters.effectiveExposureRange, label: "exposure")
        }
        let warmth = try command["warmth"].map {
            try command.number($0, in: ShotMatchParameters.effectiveWhiteBalanceRange, label: "warmth")
        }
        let tint = try command["tint"].map {
            try command.number($0, in: ShotMatchParameters.effectiveWhiteBalanceRange, label: "tint")
        }
        let contrast = try command["contrast"].map {
            try command.number($0, in: ShotMatchParameters.bipolarRange, label: "contrast")
        }

        let hasUpdate = strength != nil || toneStrength != nil || colorStrength != nil ||
            skinProtection != nil || skinAware != nil || enabled != nil ||
            exposureEV != nil || warmth != nil || tint != nil || contrast != nil
        guard hasUpdate else {
            throw CLIError.usage("Provide at least one Shot Match option or fine-tune value to update.")
        }

        let dryRun = command["dry-run"] != nil
        let targets = try await resolveShotMatchTargets()

        var next = state
        var anyChanged = false
        var rows: [[String: Any]] = []
        rows.reserveCapacity(targets.count)

        for target in targets {
            var decision = next.decision(target.file)
            let existing: ShotMatchLayer? = if let shotID = target.shotID {
                decision.shotGrades?.shotMatch(for: shotID)
            } else {
                decision.shotMatch
            }
            guard var layer = existing else {
                let scopeLabel = target.shotID.map { "shot \($0.uuidString) of " } ?? ""
                throw CLIError.failed(
                    "E_SHOT_MATCH",
                    "No Shot Match layer on \(scopeLabel)\(target.url.lastPathComponent). Apply one first with grade match apply."
                )
            }

            let before = layer
            if let strength { layer.options.strength = strength }
            if let toneStrength { layer.options.toneStrength = toneStrength }
            if let colorStrength { layer.options.colorStrength = colorStrength }
            if let skinAware { layer.options.skinAware = skinAware }
            if let skinProtection { layer.options.skinProtection = skinProtection }
            if let enabled { layer.options.enabled = enabled }
            if let exposureEV { layer.parameters.effectiveExposureEV = exposureEV }
            if let warmth { layer.parameters.effectiveWarmth = warmth }
            if let tint { layer.parameters.effectiveTint = tint }
            if let contrast { layer.parameters.effectiveContrast = contrast }

            let itemChanged = layer != before
            if itemChanged {
                if let shotID = target.shotID {
                    var shotGrades = decision.shotGrades ?? ShotGrades()
                    shotGrades.setShotMatch(layer, for: shotID)
                    decision.shotGrades = shotGrades.isEmpty ? nil : shotGrades
                } else {
                    decision.shotMatch = layer
                }
                next.decisions[target.file] = decision
                anyChanged = true
            }

            rows.append([
                "target": target.file,
                "shotID": target.shotID?.uuidString ?? NSNull(),
                "changed": itemChanged,
                "strength": layer.options.strength,
                "toneStrength": layer.options.toneStrength,
                "colorStrength": layer.options.colorStrength,
                "skinAware": layer.options.skinAware,
                "skinProtection": layer.options.skinProtection,
                "enabled": layer.options.enabled,
                "effective": Self.effectiveParametersPayload(layer.parameters),
                "match": try json(layer),
            ])
        }

        let payload: [String: Any] = [
            "dryRun": dryRun,
            "files": targets.map(\.file),
            "results": rows,
        ]
        return (payload, anyChanged && !dryRun ? next : nil)
    }

    // MARK: - grade match remove

    private func removeShotMatch() async throws -> (Any, WorkspaceState?) {
        let dryRun = command["dry-run"] != nil
        let targets = try await resolveShotMatchTargets()

        var next = state
        var removedFiles: [String] = []
        var anyChanged = false

        for target in targets {
            var decision = next.decision(target.file)
            if let shotID = target.shotID {
                guard var shotGrades = decision.shotGrades, shotGrades.shotMatch(for: shotID) != nil else { continue }
                shotGrades.setShotMatch(nil, for: shotID)
                decision.shotGrades = shotGrades.isEmpty ? nil : shotGrades
                next.decisions[target.file] = decision
                removedFiles.append(target.file)
                anyChanged = true
            } else {
                guard decision.shotMatch != nil else { continue }
                decision.shotMatch = nil
                next.decisions[target.file] = decision
                removedFiles.append(target.file)
                anyChanged = true
            }
        }

        let payload: [String: Any] = [
            "dryRun": dryRun,
            "files": targets.map(\.file),
            "removed": removedFiles,
            "shotID": targets.count == 1 ? (targets[0].shotID?.uuidString ?? NSNull()) : NSNull(),
        ]
        return (payload, anyChanged && !dryRun ? next : nil)
    }

    // MARK: - Target Resolution & Formatting Helpers

    private struct ShotMatchTarget: Sendable {
        let file: String
        let url: URL
        let shotID: UUID?
    }

    private static func warmTargetKey(_ target: ShotMatchTarget) -> String {
        "\(target.file)#\(target.shotID?.uuidString ?? "")"
    }

    private func resolveShotMatchTargets() async throws -> [ShotMatchTarget] {
        let files = try command["file"].map { [try state.item($0)] } ?? state.scope(command["scope"] ?? "current")
        guard !files.isEmpty else {
            throw CLIError.failed("E_MEDIA", "Select a media item in the workspace.")
        }
        if command["shot"] != nil && files.count > 1 {
            throw CLIError.usage("--shot applies to a single video item; use --file or a single-item scope.")
        }
        var targets: [ShotMatchTarget] = []
        targets.reserveCapacity(files.count)
        for file in files {
            let url = URL(fileURLWithPath: file).standardizedFileURL
            let shotID = try await resolveOptionalShotID(for: url, decision: state.decision(file))
            targets.append(ShotMatchTarget(file: file, url: url, shotID: shotID))
        }
        return targets
    }

    private func resolveOptionalShotID(for url: URL, decision: Decision) async throws -> UUID? {
        guard let selector = command["shot"] else { return nil }
        guard GradeEngine.isVideo(url) else {
            throw CLIError.usage("--shot requires a video item.")
        }
        let timeline = decision.timeline ?? TimelineEdits()
        let shots = try await ShotGradingCommands.resolvedShots(for: url, timeline: timeline)
        return try ShotGradingCommands.resolveShot(selector, in: shots).sectionID
    }

    private static func effectiveParametersPayload(_ parameters: ShotMatchParameters) -> [String: Any] {
        [
            "exposureEV": parameters.effectiveExposureEV,
            "warmth": parameters.effectiveWarmth,
            "tint": parameters.effectiveTint,
            "contrast": parameters.effectiveContrast,
        ]
    }

    // MARK: - Reference & Mismatch Diagnostics (UX-213, UX-280)

    private func collectShotMatchWarnings(
        spec: ShotMatchApplySpec,
        targetGrades: [Grade]
    ) async -> [String] {
        var warnings: [String] = []
        var seen: Set<String> = []
        func appendWarning(_ message: String) {
            if seen.insert(message).inserted {
                warnings.append(message)
            }
        }

        // 1. Weak reference frame luminance diagnostics.
        let render = Render()
        let refFrame: Render.Frame? = try? await render.frame(
            spec.refURL.path,
            at: spec.referenceTime,
            grade: spec.referenceInput.grade
        )
        if let refFrame {
            let refGrade = ShotMatchReferenceDiagnostics.diagnosticReferenceGrade(
                from: spec.referenceInput.grade,
                mode: spec.referenceMode
            )
            let rendered = render.graded(refFrame, with: refGrade, includeText: false)
            if let frameWarning = ShotMatchReferenceDiagnostics.frameWarning(
                for: rendered,
                context: render.engine.context
            ) {
                appendWarning(frameWarning.pickerMessage)
            }
        }

        // 2. Shared creative Style warning in `.graded` mode.
        if spec.referenceMode == .graded {
            for targetGrade in targetGrades {
                if let sharedStyle = ShotMatchReferenceDiagnostics.sharedCreativeStyleName(
                    targetGrade: targetGrade,
                    referenceGrade: spec.referenceInput.grade,
                    referenceMode: spec.referenceMode
                ) {
                    appendWarning("Both use \(sharedStyle) — matching to the source avoids applying it twice.")
                }
            }
        }

        // 3. HDR/SDR dynamic-range mismatch diagnostic between reference and targets.
        let refIsHDR: Bool
        if let refFrame {
            refIsHDR = refFrame.sourceIsHDR
        } else if GradeEngine.isVideo(spec.refURL) {
            let taggedHDR = (try? await MediaMetadataReader.read(spec.refURL))?.transfer?.isHDR ?? false
            refIsHDR = ViewerSurface.isHighDynamicRange(
                sourceIsTaggedHDR: taggedHDR,
                input: spec.referenceInput.grade.input
            )
        } else {
            refIsHDR = false
        }
        for (target, targetGrade) in zip(spec.targets, targetGrades) {
            let targetIsHDR: Bool
            if GradeEngine.isVideo(target.url) {
                let taggedHDR = (try? await MediaMetadataReader.read(target.url))?.transfer?.isHDR ?? false
                targetIsHDR = ViewerSurface.isHighDynamicRange(
                    sourceIsTaggedHDR: taggedHDR,
                    input: targetGrade.input
                )
            } else {
                targetIsHDR = false
            }
            if let hdrWarning = ShotMatchReferenceDiagnostics.hdrMismatchWarning(
                referenceIsHDR: refIsHDR,
                targetIsHDR: targetIsHDR
            ) {
                appendWarning(hdrWarning)
            }
        }

        return warnings
    }

    private static func applyResultRow(
        target: ShotMatchTarget,
        result: ShotMatchResult,
        reportedCacheHit: Bool
    ) throws -> [String: Any] {
        if let skippedReason = result.skippedReason {
            return [
                "target": target.file,
                "shotID": target.shotID?.uuidString ?? NSNull(),
                "skipped": true,
                "reason": skippedReason,
                "facesDetected": result.targetFacesDetected,
                "cacheHit": reportedCacheHit,
                "elapsedMs": result.elapsedMilliseconds,
                "match": NSNull(),
            ]
        }
        let layer = result.layer
        let params = layer.parameters
        return [
            "target": target.file,
            "shotID": target.shotID?.uuidString ?? NSNull(),
            "skipped": false,
            "facesDetected": result.targetFacesDetected,
            "cacheHit": reportedCacheHit,
            "computed": [
                "exposureEV": params.exposureEV,
                "warmth": params.warmth,
                "tint": params.tint,
                "contrast": params.contrast,
                "toneCurveL": params.toneCurveL,
                "mklMatrix": params.mklMatrix,
            ] as [String: Any],
            "effective": effectiveParametersPayload(params),
            "strength": layer.options.strength,
            "toneStrength": layer.options.toneStrength,
            "colorStrength": layer.options.colorStrength,
            "skinAware": layer.options.skinAware,
            "skinProtection": layer.options.skinProtection,
            "enabled": layer.options.enabled,
            "elapsedMs": result.elapsedMilliseconds,
            "match": try json(layer),
        ]
    }
}

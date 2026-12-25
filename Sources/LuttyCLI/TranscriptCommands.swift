import CoreMedia
import Foundation
import LuttyCore

enum TranscriptCommands {
    private static let maxReviewFileBytes = 4 * 1024 * 1024

    private struct EnvelopeReview: Decodable {
        let result: TranscriptReview
    }

    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        let url = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(url.mediaFile) else {
            throw CLIError.usage("Choose a video for transcript commands.")
        }
        guard FileManager.default.fileExists(atPath: VirtualCopyKey.sourcePath(of: file)) else {
            throw CLIError.failed("E_MEDIA", "The media file could not be read.")
        }

        switch command.command.id {
        case "transcript analyze":
            return (try await analyze(command, file: file, url: url), nil)
        case "transcript show":
            return (try await show(command, file: file, url: url, state: state), nil)
        case "transcript review":
            return (try await review(command, file: file, url: url, state: state), nil)
        case "transcript apply":
            return try await apply(command, file: file, url: url, state: state)
        case "transcript export":
            return (try await export(command, file: file, url: url, state: state), nil)
        default:
            throw CLIError.usage("Unknown transcript command.")
        }
    }

    // MARK: - transcript analyze

    private static func analyze(_ command: Invocation, file: String, url: URL) async throws -> [String: Any] {
        let engineRaw = try command.choice(command["engine"] ?? "auto", from: ["auto", "apple"], label: "engine")
        let engine = TranscriptEngine(rawValue: engineRaw) ?? .auto
        let language = command["language"] ?? "auto"
        let force = command["force"] != nil

        let result: TranscriptAnalysisResult
        do {
            result = try await TranscriptAnalyzer.analyze(
                url: url,
                language: language,
                engine: engine,
                force: force,
                allowAuthorizationPrompt: false
            )
        } catch let error as LuttyError {
            throw CLIError.failed("E_OPERATION", error.localizedDescription)
        } catch let error as TranscriptSetupError {
            throw CLIError.failed("E_OPERATION", error.message)
        } catch {
            throw CLIError.failed("E_OPERATION", "Transcript analysis failed: \(error.localizedDescription)")
        }

        if let saveError = result.cacheSaveError {
            throw CLIError.failed("E_ANALYSIS_CACHE", saveError)
        }

        let doc = result.document
        let status: String = if !doc.hasAudio {
            "no-audio"
        } else if doc.tokens.isEmpty {
            "no-speech"
        } else {
            "ready"
        }

        return [
            "file": file,
            "analysisKey": result.cacheKeyDigest,
            "status": status,
            "hasAudio": doc.hasAudio,
            "engine": doc.engine,
            "model": doc.modelVersion,
            "language": doc.language,
            "languageProvenance": doc.languageProvenance,
            "tokenCount": doc.tokens.count,
            "estimatedCount": doc.estimatedTokenCount,
            "groupCount": doc.groupTokenCount,
            "cacheHit": result.cacheHit,
        ]
    }

    // MARK: - transcript show

    private static func show(
        _ command: Invocation,
        file: String,
        url: URL,
        state: WorkspaceState
    ) async throws -> [String: Any] {
        let limit = try command.integer(command["limit"] ?? "250", in: 1...1_000, label: "limit")
        guard let doc = TranscriptAnalyzer.cachedDocument(for: url) else {
            throw CLIError.failed("E_OPERATION", "No transcript is cached for this video. Transcribe the clip first.")
        }

        let decision = state.decision(file)
        let timeline = decision.timeline ?? TimelineEdits()
        let frames = try await loadFrames(for: url)
        let segments = try await resolvedSegments(timeline: timeline, frames: frames)
        let projected = TranscriptEditor.projectTokens(document: doc, segments: segments)

        let startIndex: Int
        if let afterID = command["after"] {
            guard let found = projected.firstIndex(where: { $0.id == afterID }) else {
                throw CLIError.usage("Unknown token ID '\(afterID)' for --after.")
            }
            startIndex = found + 1
        } else {
            startIndex = 0
        }

        let slice = startIndex < projected.count
            ? Array(projected[startIndex..<min(projected.count, startIndex + limit)])
            : []
        let hasMore = startIndex + slice.count < projected.count
        let nextAfter: Any = hasMore ? (slice.last?.id ?? NSNull()) : NSNull()

        let tokenRows: [[String: Any]] = slice.map { item in
            var row: [String: Any] = [
                "id": item.id,
                "text": item.token.text,
                "sourceRange": encodeRange(item.token.sourceRange),
                "editedRange": item.editedRange.map(encodeRange) ?? NSNull(),
                "confidence": item.token.confidence ?? NSNull(),
                "precision": item.token.precision.rawValue,
                "visible": item.isVisible,
                "isFiller": item.isFiller,
            ]
            if let segmentID = item.segmentID {
                row["segmentID"] = segmentID.uuidString
            }
            return row
        }

        return [
            "file": file,
            "language": doc.language,
            "engine": doc.engine,
            "hasAudio": doc.hasAudio,
            "totalTokens": projected.count,
            "tokens": tokenRows,
            "nextAfter": nextAfter,
        ]
    }

    // MARK: - transcript review

    private static func review(
        _ command: Invocation,
        file: String,
        url: URL,
        state: WorkspaceState
    ) async throws -> Any {
        let kindRaw = try command.choice(command.arguments[0], from: ["fillers", "pauses", "selection"], label: "review kind")
        guard let kind = TranscriptReviewKind(rawValue: kindRaw) else {
            throw CLIError.usage("Choose fillers, pauses, or selection.")
        }

        let fromID = command["from"]
        let throughID = command["through"]
        let minPauseRaw = command["min-pause"]

        switch kind {
        case .selection:
            guard fromID != nil, throughID != nil else {
                throw CLIError.usage("transcript review selection requires both --from ID and --through ID.")
            }
            guard minPauseRaw == nil else {
                throw CLIError.usage("--min-pause applies only to transcript review pauses.")
            }
        case .pauses:
            guard fromID == nil, throughID == nil else {
                throw CLIError.usage("--from and --through apply only to transcript review selection.")
            }
        case .fillers:
            guard fromID == nil, throughID == nil else {
                throw CLIError.usage("--from and --through apply only to transcript review selection.")
            }
            guard minPauseRaw == nil else {
                throw CLIError.usage("--min-pause applies only to transcript review pauses.")
            }
        }

        let minPause: Double
        if let minPauseRaw {
            minPause = try command.number(minPauseRaw, in: TranscriptReview.minimumPauseRange, label: "min-pause")
        } else {
            minPause = TranscriptReview.defaultMinimumPauseSeconds
        }

        guard let doc = TranscriptAnalyzer.cachedDocument(for: url) else {
            throw CLIError.failed("E_OPERATION", "No transcript is cached for this video. Transcribe the clip first.")
        }

        let decision = state.decision(file)
        let timeline = decision.timeline ?? TimelineEdits()
        let frames = try await loadFrames(for: url)
        let review: TranscriptReview
        do {
            try TranscriptEditor.requireWholeTake(url)
            review = try await TranscriptEditor.buildReview(
                kind: kind,
                document: doc,
                timeline: timeline,
                frames: frames,
                minPause: minPause,
                fromTokenID: fromID,
                throughTokenID: throughID
            )
        } catch let error as LuttyError {
            throw CLIError.failed("E_OPERATION", error.localizedDescription)
        }

        return try encodeReviewObject(review)
    }

    // MARK: - transcript apply

    private static func apply(
        _ command: Invocation,
        file: String,
        url: URL,
        state: WorkspaceState
    ) async throws -> (Any, WorkspaceState?) {
        let reviewPath = WorkspaceState.path(command.arguments[0])
        guard let idsRaw = command["ids"] else {
            throw CLIError.usage("Specify --ids ID,ID from transcript review.")
        }
        let ids = idsRaw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !ids.isEmpty else {
            throw CLIError.usage("Provide at least one proposal ID to --ids.")
        }
        let acceptEstimated = command["accept-estimated"] != nil

        let savedReview = try readSavedReview(at: reviewPath)
        guard let doc = TranscriptAnalyzer.cachedDocument(for: url) else {
            throw CLIError.failed("E_OPERATION", "No transcript is cached for this video. Transcribe the clip first.")
        }

        let decision = state.decision(file)
        let previousTimeline = decision.timeline ?? TimelineEdits()
        let frames = try await loadFrames(for: url)
        let sourceDuration = await frames.durationTime

        let regenerated: TranscriptReview
        do {
            try TranscriptEditor.requireWholeTake(url)
            regenerated = try await TranscriptEditor.buildReview(
                kind: savedReview.kind,
                document: doc,
                timeline: previousTimeline,
                frames: frames,
                minPause: savedReview.minPause ?? TranscriptReview.defaultMinimumPauseSeconds,
                fromTokenID: savedReview.fromTokenID,
                throughTokenID: savedReview.throughTokenID
            )
        } catch let error as LuttyError {
            throw CLIError.failed("E_OPERATION", error.localizedDescription)
        }

        guard regenerated.basis == savedReview.basis else {
            throw CLIError.failed("E_OPERATION", "The saved review is out of date because the timeline or transcript changed. Run transcript review again.")
        }

        let applied: TranscriptApplyResult
        do {
            applied = try TranscriptEditor.apply(
                review: regenerated,
                proposalIDs: ids,
                acceptEstimated: acceptEstimated,
                document: doc,
                timeline: previousTimeline,
                sourceDuration: sourceDuration
            )
        } catch let error as LuttyError {
            throw CLIError.failed("E_OPERATION", error.localizedDescription)
        }

        let updatedSegments = try await resolvedSegments(timeline: applied.timeline, frames: frames)
        let updatedDuration = updatedSegments.last?.end ?? applied.editedDuration

        var updatedState = state
        var updatedDecision = decision
        updatedDecision.timeline = applied.timeline
        if var shotGrades = updatedDecision.shotGrades, !shotGrades.isEmpty {
            TimelineEdits.syncShotGrades(&shotGrades, from: previousTimeline, to: applied.timeline)
            updatedDecision.shotGrades = shotGrades.isEmpty ? nil : shotGrades
        }
        updatedDecision.keepTimedItemsInStep(from: previousTimeline, sourceDuration: sourceDuration)
        updatedState.decisions[file] = updatedDecision
        if file == updatedState.current {
            updatedState.transport.time = min(updatedState.transport.time, updatedDuration)
        }

        let segmentRows: [[String: Any]] = updatedSegments.map { segment in
            let kind = segment.isGap ? "gap" : segment.isFreeze ? "freeze" : "clip"
            let rate = segment.isGap || segment.isFreeze ? 0 : segment.rationalRate?.value ?? 1
            return [
                "id": segment.id.uuidString,
                "kind": kind,
                "rate": rate,
                "start": segment.start,
                "end": segment.end,
                "sourceStart": segment.sourceStart,
                "sourceEnd": segment.sourceEnd,
                "isGap": segment.isGap,
            ]
        }

        let payload: [String: Any] = [
            "file": file,
            "basis": regenerated.basis,
            "appliedProposalIDs": applied.appliedProposalIDs,
            "committedRanges": applied.committedSourceRanges.map(encodeRange),
            "editedDuration": updatedDuration,
            "sourceDuration": sourceDuration.seconds,
            "firstJoinEditedTime": applied.firstJoinEditedTime,
            "historyLabel": applied.historyLabel,
            "segments": segmentRows,
        ]
        return (payload, updatedState)
    }

    // MARK: - transcript export

    private static func export(
        _ command: Invocation,
        file: String,
        url: URL,
        state: WorkspaceState
    ) async throws -> [String: Any] {
        guard let formatRaw = command["format"], let outputRaw = command["output"] else {
            throw CLIError.usage("Specify --format vtt|markdown and --output PATH.")
        }
        guard let format = TranscriptFile(rawValue: formatRaw) else {
            throw CLIError.usage("format must be one of vtt, markdown.")
        }
        let output = URL(fileURLWithPath: WorkspaceState.path(outputRaw))
        // The extension also keeps --overwrite away from the video itself.
        guard output.pathExtension.lowercased() == format.fileExtension else {
            throw CLIError.usage("Use a .\(format.fileExtension) output path with --format \(formatRaw).")
        }
        let overwrite = command["overwrite"] != nil
        if !overwrite { try Render.requireNewFile(output) }
        guard let doc = TranscriptAnalyzer.cachedDocument(for: url) else {
            throw CLIError.failed("E_OPERATION", "There is no transcript for this version of the video, so nothing was saved. Run transcript analyze first, and again whenever the file changes.")
        }

        let decision = state.decision(file)
        let text: String
        do {
            text = try await format.text(for: url, document: doc, timeline: decision.timeline ?? TimelineEdits(),
                                         audio: decision.audio ?? AudioEdits())
        } catch let error as LuttyError {
            throw CLIError.failed("E_OPERATION", "\(error.localizedDescription) Nothing was saved.")
        }
        do {
            try Render.withNewOutput(output) { try TranscriptFile.save(text, to: output, replacing: overwrite) }
        } catch let error as CLIError {
            throw error
        } catch {
            throw CLIError.failed("E_IO", FailureText(doing: "save \(output.lastPathComponent)", unaffected: "No file was changed.", error: error).text)
        }
        return ["file": file, "format": formatRaw, "output": output.path]
    }

    // MARK: - Helpers

    private static func loadFrames(for url: URL) async throws -> VideoFrameTimeline {
        do {
            return try await VideoFrameTimeline.load(from: url)
        } catch {
            throw CLIError.failed("E_MEDIA", "The media file could not be read.")
        }
    }

    private static func resolvedSegments(
        timeline: TimelineEdits,
        frames: VideoFrameTimeline
    ) async throws -> [TimelineSegment] {
        let sourceDuration = await frames.durationTime
        if timeline.hasRetimeEdits {
            return try await frames.retimedSegments(for: timeline)
        }
        if let snapped = try? await frames.snappedSegments(for: timeline), !snapped.isEmpty {
            return snapped
        }
        return timeline.segments(sourceDuration: sourceDuration)
    }

    private static func readSavedReview(at path: String) throws -> TranscriptReview {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CLIError.usage("Review file does not exist: \(path)")
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0, size <= maxReviewFileBytes else {
            throw CLIError.usage("Review file is empty or exceeds the 4 MiB limit.")
        }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        if let direct = try? decoder.decode(TranscriptReview.self, from: data) {
            return direct
        }
        if let wrapped = try? decoder.decode(EnvelopeReview.self, from: data) {
            return wrapped.result
        }
        throw CLIError.usage("Invalid transcript review JSON in \(url.lastPathComponent).")
    }

    private static func encodeRange(_ range: TranscriptTimeRange) -> [String: Any] {
        [
            "start": ["value": range.start.value, "timescale": range.start.timescale],
            "end": ["value": range.end.value, "timescale": range.end.timescale],
        ]
    }

    private static func encodeReviewObject(_ review: TranscriptReview) throws -> Any {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(review)
        return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }
}

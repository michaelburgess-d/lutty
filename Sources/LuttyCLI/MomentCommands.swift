import AVFoundation
import Foundation
import LuttyCore

enum MomentCommands {
    /// Warms the `AnalysisCache` before acquiring `WorkspaceLock` when `keep-only` needs
    /// automatic suggestions for a clip whose signals are not yet cached.
    static func warmCache(_ command: Invocation, state: WorkspaceState) async throws {
        guard command.command.id == "media moments keep-only", command["dry-run"] == nil else { return }
        state.seedCameraLogTags()
        let file = try state.item(command["file"])
        let url = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(url) else { return }
        let scopeName = try command.choice(command["state"] ?? "auto", from: ["auto", "kept", "all"], label: "moment state")
        let scope = TimelineEdits.MomentKeepOnlyScope(rawValue: scopeName) ?? .auto
        let committed = state.moments(for: file)
        let needsSuggestions = scope == .all || (scope == .auto && !committed.moments.contains { $0.state == .kept })
        guard needsSuggestions else { return }
        let followsTag = state.inputFollowsCameraTag(file)
        if followsTag {
            await PreviewMedia.CameraLogTags.shared.inspect(url)
        }
        let decision = state.decision(file)
        let timeline = decision.timeline ?? TimelineEdits()
        let input: InputProfile? = followsTag ? nil : InputProfile(rawValue: decision.input)
        if MomentAnalyzer.cachedResult(for: url, committed: committed, timeline: timeline, inputProfile: input, cache: .shared) == nil {
            _ = try await MomentAnalyzer.analyze(url: url, committed: committed, timeline: timeline,
                                                 inputProfile: input, force: false, cache: .shared)
        }
    }

    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        state.seedCameraLogTags()
        if command.command.id == "media moments analyze" {
            return (try await analyze(command, state: state), nil)
        }

        let file = try state.item(command["file"])
        let url = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(url) else { throw CLIError.usage("Choose a video for moments.") }
        let followsTag = state.inputFollowsCameraTag(file)
        if followsTag {
            await PreviewMedia.CameraLogTags.shared.inspect(url)
        }
        let decision = state.decision(file)
        let timeline = decision.timeline ?? TimelineEdits()
        let inputProfile: InputProfile? = followsTag ? nil : InputProfile(rawValue: decision.input)
        let asset = try await MediaFormats.prepareVideoAsset(url, preciseTiming: timeline.hasRetimeEdits)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw CLIError.failed("E_MEDIA", "This file has no video track.")
        }
        let sourceDuration = try await asset.load(.duration)
        guard sourceDuration.isNumeric, sourceDuration > .zero else {
            throw CLIError.failed("E_MEDIA", "Video duration is unavailable.")
        }

        let segments = if timeline.hasRetimeEdits {
            try await timeline.snappedSegments(sourceDuration: sourceDuration, track: video)
        } else {
            timeline.segments(sourceDuration: sourceDuration)
        }
        let duration = segments.last?.endTime ?? .zero
        let before = state.moments(for: file)
        var moments = before

        func editedTime(_ value: String, label: String) throws -> CMTime {
            let seconds = try command.number(value, in: 0...duration.seconds, label: label)
            if seconds == duration.seconds { return duration }
            return CMTime(seconds: seconds, preferredTimescale: 30_000_000)
        }

        func describe(_ moment: Moment) -> [String: Any] {
            Self.describeMoment(moment, segments: segments)
        }

        let result: [String: Any]
        switch command.command.id {
        case "media moments list":
            let filter = try command.choice(command["state"] ?? "all",
                                            from: ["all", "suggested", "kept", "dismissed"], label: "moment state")
            let cached = MomentAnalyzer.cachedResult(
                for: url,
                committed: before,
                timeline: timeline,
                inputProfile: inputProfile,
                cache: .shared
            )
            // Shot Marks need no analysis: the camera wrote them into the clip.
            let suggested = cached?.suggested ?? ShotMarkMoments.suggestions(for: url, timeline: timeline)
            let resolved = ClipMoments.resolve(committed: before, suggested: suggested)
            let dismissed = before.moments.filter { $0.state == .dismissed }
            let listed: [Moment]
            switch filter {
            case "suggested":
                listed = resolved.filter { $0.state == .suggested }
            case "kept":
                listed = resolved.filter { $0.state == .kept }
            case "dismissed":
                listed = dismissed
            default:
                listed = (resolved + dismissed).sorted { lhs, rhs in
                    if lhs.sourceStart != rhs.sourceStart { return lhs.sourceStart < rhs.sourceStart }
                    if lhs.sourceTime != rhs.sourceTime { return lhs.sourceTime < rhs.sourceTime }
                    return lhs.id.uuidString < rhs.id.uuidString
                }
            }
            let interest = cached?.interest ?? ClipInterest.summarize(moments: resolved)
            var payload: [String: Any] = [
                "file": file,
                "moments": listed.map(describe),
                "analyzed": cached != nil,
                "interest": Self.describeInterest(interest),
            ]
            if let cached {
                payload["usedAudioCache"] = cached.usedAudioCache
                payload["usedVisualCache"] = cached.usedVisualCache
            }
            return (payload, nil)

        case "media moments add":
            let point = try editedTime(command.arguments[0], label: "moment time")
            let start = try command["start"].map { try editedTime($0, label: "moment start") }
            let end = try command["end"].map { try editedTime($0, label: "moment end") }
            let moment = try Moment.manual(at: point, start: start, end: end, label: command["label"],
                                           segments: segments)
            try moments.upsert(moment)
            result = ["file": file, "moment": describe(moment)]

        case "media moments set", "media moments remove":
            guard let momentID = UUID(uuidString: command.arguments[0]) else {
                throw CLIError.usage("Use the ID from media moments list.")
            }
            if command.command.id == "media moments remove" {
                guard moments.moments.contains(where: { $0.id == momentID }) else {
                    throw CLIError.failed("E_MOMENT", "That moment was not found in the current clip.")
                }
                moments.remove(id: momentID)
                result = ["file": file, "removed": momentID.uuidString]
            } else {
                let existingCommitted = moments.moments.first(where: { $0.id == momentID })
                let existingSuggested: Moment?
                if existingCommitted == nil {
                    let cached = MomentAnalyzer.cachedResult(
                        for: url,
                        committed: before,
                        timeline: timeline,
                        inputProfile: inputProfile,
                        cache: .shared
                    )
                    let suggested = cached?.suggested ?? ShotMarkMoments.suggestions(for: url, timeline: timeline)
                    existingSuggested = suggested.first(where: { $0.id == momentID })
                } else {
                    existingSuggested = nil
                }
                guard var moment = existingCommitted ?? existingSuggested else {
                    throw CLIError.failed("E_MOMENT", "That moment was not found in the current clip.")
                }
                let adjustingBounds = command["start"] != nil || command["end"] != nil
                if adjustingBounds {
                    let projection = moment.projection(segments: segments)
                    let current = projection.fragments.count == 1 ? projection.fragments.first : nil
                    let start = try command["start"].map { try editedTime($0, label: "moment start") } ?? current?.lowerBound
                    let end = try command["end"].map { try editedTime($0, label: "moment end") } ?? current?.upperBound
                    guard let start, let end else {
                        throw CLIError.usage("Provide both bounds when the moment has no single visible range.")
                    }
                    moment = try moment.adjusted(start: start, end: end, segments: segments)
                }
                if let requested = command["state"] {
                    let name = try command.choice(requested, from: ["kept", "dismissed"], label: "moment state")
                    if let requestedState = Moment.State(rawValue: name) { moment.state = requestedState }
                } else if moment.state == .suggested {
                    throw CLIError.usage("Provide --state kept|dismissed or --start/--end for a suggested moment.")
                }
                try moments.upsert(moment)
                result = ["file": file, "moment": describe(moment)]
            }

        case "media moments keep-only":
            let scopeName = try command.choice(command["state"] ?? "auto", from: ["auto", "kept", "all"], label: "moment state")
            let scope = TimelineEdits.MomentKeepOnlyScope(rawValue: scopeName) ?? .auto
            let dryRun = command["dry-run"] != nil
            let needsSuggestions = scope == .all || (scope == .auto && !before.moments.contains { $0.state == .kept })
            let suggested: [Moment]
            if needsSuggestions {
                if let cached = MomentAnalyzer.cachedResult(
                    for: url,
                    committed: before,
                    timeline: timeline,
                    inputProfile: inputProfile,
                    cache: .shared
                ) {
                    suggested = cached.suggested
                } else {
                    suggested = try await MomentAnalyzer.analyze(
                        url: url,
                        committed: before,
                        timeline: timeline,
                        inputProfile: inputProfile,
                        force: false,
                        cache: .shared
                    ).suggested
                }
            } else {
                suggested = []
            }
            let resolved = ClipMoments.resolve(committed: before, suggested: suggested)
            let ranges = TimelineEdits.sourceRanges(for: resolved, scope: scope)
            var updatedTimeline = timeline
            let changed = updatedTimeline.keepOnly(sourceRanges: ranges, sourceDuration: sourceDuration)
            let updatedSegments = if !changed {
                segments
            } else if updatedTimeline.hasRetimeEdits {
                try await updatedTimeline.snappedSegments(sourceDuration: sourceDuration, track: video)
            } else {
                updatedTimeline.segments(sourceDuration: sourceDuration)
            }
            let newDuration = updatedSegments.last?.end ?? 0
            let segmentPayload: [[String: Any]] = updatedSegments.map { segment in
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
                "scope": scope.rawValue,
                "dryRun": dryRun,
                "changed": changed,
                "retainedMomentCount": ranges.count,
                "duration": newDuration,
                "sourceDuration": sourceDuration.seconds,
                "segments": segmentPayload,
            ]
            if dryRun || !changed {
                return (payload, nil)
            }
            var updatedState = state
            var updatedDecision = decision
            updatedDecision.timeline = updatedTimeline
            if var shotGrades = updatedDecision.shotGrades, !shotGrades.isEmpty {
                TimelineEdits.syncShotGrades(&shotGrades, from: timeline, to: updatedTimeline)
                updatedDecision.shotGrades = shotGrades.isEmpty ? nil : shotGrades
            }
            updatedDecision.keepTimedItemsInStep(from: timeline, sourceDuration: sourceDuration)
            updatedState.decisions[file] = updatedDecision
            if file == updatedState.current {
                updatedState.transport.time = min(updatedState.transport.time, newDuration)
            }
            return (payload, updatedState)

        default:
            throw CLIError.usage("Choose a supported moments command.")
        }

        guard moments != before else { return (result, nil) }
        var updated = state
        updated.setMoments(moments, for: file)
        return (result, updated)
    }

    // MARK: - Analyze

    private static func analyze(_ command: Invocation, state: WorkspaceState) async throws -> [String: Any] {
        let scopeName = try command.choice(command["scope"] ?? "current",
                                           from: ["all", "filtered", "selection", "current"], label: "scope")
        let force = command["force"] != nil
        let dumpPath = command["dump-signals"].map(WorkspaceState.path)
        if let dumpPath {
            try Render.requireNewFile(URL(fileURLWithPath: dumpPath))
        }

        let files = try state.scope(scopeName)
        let videos = files.filter { GradeEngine.isVideo(URL(fileURLWithPath: $0)) }
        if scopeName == "current", videos.isEmpty {
            throw CLIError.usage("Choose a video for moments.")
        }

        struct SignalDumpClip: Encodable {
            let file: String
            let duration: Double
            let usedAudioCache: Bool
            let usedVisualCache: Bool
            let signals: MomentSignalBundle
            let suggested: [Moment]
            let interest: ClipInterest
        }

        var clipRows: [[String: Any]] = []
        var dumpClips: [SignalDumpClip] = []
        var totalSuggested = 0

        for file in videos {
            let url = URL(fileURLWithPath: file)
            let decision = state.decision(file)
            let timeline = decision.timeline ?? TimelineEdits()
            let inputProfile: InputProfile? = state.inputFollowsCameraTag(file) ? nil : InputProfile(rawValue: decision.input)
            let committed = state.moments(for: file)

            let analysis = try await MomentAnalyzer.analyze(
                url: url,
                committed: committed,
                timeline: timeline,
                inputProfile: inputProfile,
                force: force,
                cache: .shared
            )

            let sourceDuration = TimelineEdits.roundedTime(analysis.signals.duration)
            let segments: [TimelineSegment]
            if timeline.hasRetimeEdits {
                let asset = try await MediaFormats.prepareVideoAsset(url, preciseTiming: true)
                if let videoTrack = try await asset.loadTracks(withMediaType: .video).first {
                    let exactDuration = try await asset.load(.duration)
                    segments = try await timeline.snappedSegments(sourceDuration: exactDuration, track: videoTrack)
                } else {
                    segments = timeline.segments(sourceDuration: sourceDuration)
                }
            } else {
                segments = timeline.segments(sourceDuration: sourceDuration)
            }

            let activeSuggested = ClipMoments.resolve(committed: committed, suggested: analysis.suggested)
                .filter { $0.state == .suggested }
            let describedSuggested = activeSuggested.map { Self.describeMoment($0, segments: segments) }
            totalSuggested += activeSuggested.count

            clipRows.append([
                "file": file,
                "duration": analysis.signals.duration,
                "usedAudioCache": analysis.usedAudioCache,
                "usedVisualCache": analysis.usedVisualCache,
                "interest": Self.describeInterest(analysis.interest),
                "suggested": describedSuggested,
            ])

            if dumpPath != nil {
                dumpClips.append(SignalDumpClip(
                    file: file,
                    duration: analysis.signals.duration,
                    usedAudioCache: analysis.usedAudioCache,
                    usedVisualCache: analysis.usedVisualCache,
                    signals: analysis.signals,
                    suggested: activeSuggested,
                    interest: analysis.interest
                ))
            }
        }

        var response: [String: Any] = [
            "scope": scopeName,
            "force": force,
            "analyzedCount": videos.count,
            "skippedNonVideo": files.count - videos.count,
            "suggestedCount": totalSuggested,
            "clips": clipRows,
        ]

        if let dumpPath {
            let outputURL = URL(fileURLWithPath: dumpPath)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(["clips": dumpClips])
            try data.write(to: outputURL, options: .withoutOverwriting)
            response["signalsDump"] = outputURL.path
        }

        return response
    }

    // MARK: - Formatting

    private static func describeMoment(_ moment: Moment, segments: [TimelineSegment]) -> [String: Any] {
        let projection = moment.projection(segments: segments)
        let projectedTime = projection.time.map { $0.seconds as Any } ?? NSNull()
        var result: [String: Any] = [
            "id": moment.id.uuidString,
            "origin": moment.origin.rawValue,
            "score": moment.score,
            "reasons": moment.reasons.map(\.rawValue),
            "state": moment.state.rawValue,
            "sourceTime": moment.sourceTime.seconds,
            "sourceStart": moment.sourceStart.seconds,
            "sourceEnd": moment.sourceEnd.seconds,
            "time": projectedTime,
            "fragments": projection.fragments.map { ["start": $0.lowerBound.seconds, "end": $0.upperBound.seconds] },
        ]
        if let label = moment.label { result["label"] = label }
        if let first = projection.fragments.first, let last = projection.fragments.last {
            result["start"] = first.lowerBound.seconds
            result["end"] = last.upperBound.seconds
        }
        return result
    }

    private static func describeInterest(_ interest: ClipInterest) -> [String: Any] {
        [
            "score": interest.interest,
            "momentCount": interest.momentCount,
            "interestingSeconds": interest.interestingSeconds,
            "reasons": interest.reasons.map(\.rawValue),
            "heatBins": interest.heatBins.map { Double($0) },
        ]
    }
}

import CoreMedia
import Foundation
import LuttyCore

enum ShotCommands {
    static func detect(_ command: Invocation) async throws -> [String: Any] {
        let url = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        let result = try await analyze(url, command: command)
        return [
            "media": url.path,
            "engine": "heuristic",
            "durationSeconds": result.sourceDuration.seconds,
            "boundaries": result.boundaries.enumerated().map { index, boundary -> [String: Any] in
                [
                    "index": index + 1,
                    "kind": "cut",
                    "confidence": boundary.score,
                    "sourceTimeSeconds": boundary.sourceTime.seconds,
                    "sourceTimeValue": boundary.sourceTime.value,
                    "sourceTimeScale": boundary.sourceTime.timescale,
                ]
            },
        ]
    }

    static func split(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command.arguments[0])
        let url = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(url), !MediaFormats.isMatroska(url) else {
            throw CLIError.usage("Choose a native video file for shot splits.")
        }
        let rawTimes = command["at"]
        let useDetector = command["from-detect"] != nil
        guard (rawTimes != nil) != useDetector else {
            throw CLIError.usage("Choose one of --at or --from-detect.")
        }
        if !useDetector, ["engine", "sensitivity", "min-shot-seconds", "no-cache"].contains(where: { command[$0] != nil }) {
            throw CLIError.usage("Detector options require --from-detect.")
        }
        guard let fingerprint = SourceFingerprint(url) else {
            throw CLIError.failed("E_MEDIA", "The source video is unavailable.")
        }
        let frames = try await VideoFrameTimeline.load(from: url)
        let duration = await frames.durationTime
        let times: [CMTime]
        if let rawTimes {
            let fields = rawTimes.split(separator: ",", omittingEmptySubsequences: false)
            guard !fields.isEmpty, fields.count <= 4_096 else {
                throw CLIError.usage("Provide up to 4096 comma-separated source times.")
            }
            var snapped: [CMTime] = []
            for field in fields {
                try Task.checkCancellation()
                let seconds = try command.number(field.trimmingCharacters(in: .whitespaces),
                                                 in: 0...duration.seconds, label: "source time")
                if seconds == 0 || seconds == duration.seconds {
                    snapped.append(seconds == 0 ? .zero : duration)
                } else {
                    snapped.append(try await TimelineEdits.nearestSampleTime(to: seconds, in: frames))
                }
            }
            times = snapped
        } else {
            times = try await analyze(url, command: command).boundaries.map(\.sourceTime)
        }
        var decision = state.decision(file)
        let beforeTimeline = decision.timeline ?? TimelineEdits()
        var timeline = beforeTimeline
        let splits = try await timeline.applySplits(atSourceTimes: times, using: frames)
        guard SourceFingerprint(url) == fingerprint else {
            throw CLIError.failed("E_MEDIA", "The source video changed during shot analysis. Run the command again.")
        }
        let result: [String: Any] = [
            "media": file,
            "splits": splits.map { split -> [String: Any] in
                var row: [String: Any] = ["sourceTimeSeconds": split.sourceTime.seconds,
                                          "sourceTimeValue": split.sourceTime.value,
                                          "sourceTimeScale": split.sourceTime.timescale]
                if let sectionID = split.sectionID { row["sectionID"] = sectionID.uuidString }
                if let skip = split.skip { row["skip"] = skip.rawValue }
                return row
            },
        ]
        guard splits.contains(where: { $0.sectionID != nil }) else { return (result, nil) }
        decision.timeline = timeline
        if var shotGrades = decision.shotGrades, !shotGrades.isEmpty {
            TimelineEdits.syncShotGrades(&shotGrades, from: beforeTimeline, to: timeline)
            decision.shotGrades = shotGrades.isEmpty ? nil : shotGrades
        }
        var updated = state
        updated.decisions[file] = decision
        return (result, updated)
    }

    private static func analyze(_ url: URL, command: Invocation) async throws -> ShotDetection.Result {
        guard GradeEngine.isVideo(url), !MediaFormats.isMatroska(url) else {
            throw CLIError.usage("Choose a native video file for shot detection.")
        }
        _ = try command.choice(command["engine"] ?? "auto", from: ["auto", "heuristic"], label: "shot detector")
        let sensitivityName = try command.choice(command["sensitivity"] ?? "balanced",
                                                 from: ["low", "balanced", "high"], label: "shot sensitivity")
        guard let sensitivity = ShotDetection.Sensitivity(rawValue: sensitivityName) else {
            throw CLIError.usage("Choose low, balanced or high shot sensitivity.")
        }
        let minimum = try command.number(command["min-shot-seconds"] ?? "0.5", in: 0...60, label: "minimum shot duration")
        return try await ShotDetection.detect(url, sensitivity: sensitivity, minimumShotDuration: minimum,
                                              cache: command["no-cache"] == nil ? .shared : nil)
    }
}

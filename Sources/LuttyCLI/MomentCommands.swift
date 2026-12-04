import AVFoundation
import Foundation
import LuttyCore

enum MomentCommands {
    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        let url = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(url) else { throw CLIError.usage("Choose a video for moments.") }
        let timeline = state.decision(file).timeline ?? TimelineEdits()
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
            let projection = moment.projection(segments: segments)
            let projectedTime = projection.time.map { $0.seconds as Any } ?? NSNull()
            var result: [String: Any] = [
                "id": moment.id.uuidString, "origin": moment.origin.rawValue, "score": moment.score,
                "reasons": moment.reasons.map(\.rawValue), "state": moment.state.rawValue,
                "sourceTime": moment.sourceTime.seconds, "sourceStart": moment.sourceStart.seconds,
                "sourceEnd": moment.sourceEnd.seconds, "time": projectedTime,
                "fragments": projection.fragments.map { ["start": $0.lowerBound.seconds, "end": $0.upperBound.seconds] }
            ]
            if let label = moment.label { result["label"] = label }
            if let first = projection.fragments.first, let last = projection.fragments.last {
                result["start"] = first.lowerBound.seconds
                result["end"] = last.upperBound.seconds
            }
            return result
        }

        let result: [String: Any]
        switch command.command.id {
        case "media moments list":
            let filter = try command.choice(command["state"] ?? "all",
                                            from: ["all", "suggested", "kept", "dismissed"], label: "moment state")
            let listed = moments.moments.filter { filter == "all" || $0.state.rawValue == filter }
            return (["file": file, "moments": listed.map(describe)], nil)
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
            guard var moment = moments.moments.first(where: { $0.id == momentID }) else {
                throw CLIError.failed("E_MOMENT", "That moment was not found in the current clip.")
            }
            if command.command.id == "media moments remove" {
                moments.remove(id: momentID)
                result = ["file": file, "removed": momentID.uuidString]
            } else {
                if command["start"] != nil || command["end"] != nil {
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
                    if let requested = Moment.State(rawValue: name) { moment.state = requested }
                }
                try moments.upsert(moment)
                result = ["file": file, "moment": describe(moment)]
            }
        default:
            throw CLIError.usage("Choose a supported moments command.")
        }

        guard moments != before else { return (result, nil) }
        var updated = state
        updated.setMoments(moments, for: file)
        return (result, updated)
    }
}

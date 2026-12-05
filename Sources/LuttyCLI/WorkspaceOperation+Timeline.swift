import CoreMedia
import Foundation
import LuttyCore

extension WorkspaceOperation {
    mutating func editAudio() async throws -> (Any, WorkspaceState?) {
        if id == "audio set" || id == "audio preset" {
            let files = try state.scope(command["scope"] ?? "current")
            guard files.allSatisfy({ GradeEngine.isVideo(URL(fileURLWithPath: $0)) }) else {
                throw CLIError.usage("Audio settings require video assets.")
            }
            let update: (AudioEdits) throws -> AudioEdits
            if id == "audio preset" {
                guard let preset = AudioEQPreset(rawValue: args[0].lowercased()) else {
                    throw CLIError.usage("Choose an EQ preset from audio presets.")
                }
                guard let channel = AudioEdits.EQChannel(rawValue: command["channel"] ?? "both") else {
                    throw CLIError.usage("Use both, left, or right for audio channels.")
                }
                update = { audio in
                    var edited = audio
                    preset.apply(to: &edited, channel: channel)
                    return edited
                }
            } else {
                guard let updates = try? JSONSerialization.jsonObject(with: Data(args[0].utf8), options: [.fragmentsAllowed]) else {
                    throw CLIError.usage("Provide an audio settings JSON object or null to reset.")
                }
                update = { try EditRecipe.updatingAudio($0, with: updates) }
            }
            var applied: [String: AudioEdits] = [:]
            for file in files {
                var decision = state.decision(file)
                let edits = try update(decision.audio ?? AudioEdits())
                decision.audio = edits
                state.decisions[file] = decision
                applied[file] = edits
            }
            return (["files": files, "audio": try json(applied)], state)
        }
        let file = try state.item(command["file"])
        let source = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(source) else { throw CLIError.usage("Choose a video.") }
        let decision = state.decision(file)
        if id == "audio show" { return (try json(decision.audio ?? AudioEdits()), nil) }
        let bins = try command.integer(command["bins"] ?? "256", in: 1...2_048, label: "waveform bins")
        let waveform = try await AudioEditing.waveform(from: source, timeline: decision.timeline ?? TimelineEdits(), bins: bins)
        return (["channelCount": waveform?.channelCount ?? 0, "left": waveform?.left ?? [],
                 "right": waveform?.right ?? []], nil)
    }

    mutating func editTimeline() async throws -> (Any, WorkspaceState?) {
        let video = try state.video()
        if ["timeline speed", "timeline freeze"].contains(id), MediaFormats.isMatroska(video) {
            throw CLIError.usage("Timeline speed and freeze edits do not support MKV input.")
        }
        let frames = try await VideoFrameTimeline.load(from: video)
        let sourceTime = await frames.durationTime
        let sourceDuration = sourceTime.seconds
        var decision = state.decision(video.path)
        var timeline = decision.timeline ?? TimelineEdits()
        let previous = timeline
        let before = if timeline.hasRetimeEdits {
            try await frames.retimedSegments(for: timeline)
        } else {
            timeline.segments(sourceDuration: sourceTime)
        }
        let previousDuration = before.last?.end ?? 0
        var newSection: UUID?
        var freeze: UUID?
        switch id {
        case "timeline split":
            let time = try command.number(args[0], in: 0...previousDuration, label: "time")
            guard let split = try await timeline.split(at: time, using: frames) else {
                throw CLIError.usage("Split inside a playable section.")
            }
            newSection = split.id
        case "timeline speed":
            let section = UUID(uuidString: args[0])
                ?? Int(args[0]).flatMap { before.indices.contains($0) ? before[$0].id : nil }
            guard let section, let rate = Self.timelineRate(args[1]),
                  timeline.setSpeed(segmentID: section, rate: rate, sourceDuration: sourceTime) else {
                throw CLIError.usage("Choose a clip ID or index and a decimal or fraction rate from 0.1× to 16×.")
            }
        case "timeline freeze":
            let time = try command.number(args[0], in: 0...previousDuration, label: "time")
            let seconds: Double
            if let rawDuration = command["duration"] {
                seconds = try command.number(rawDuration, in: 0.001...86_400, label: "hold duration")
            } else {
                seconds = SettingsStore.shared.double(for: "timeline.freezeFrame.defaultSeconds")
            }
            freeze = try await timeline.insertFreezeFrame(
                atEditedTime: TimelineEdits.roundedTime(time, scale: 1_000_000_000),
                duration: TimelineEdits.roundedTime(seconds), sourceDuration: sourceTime, using: frames
            )
            guard freeze != nil else { throw CLIError.usage("Choose a playable frame without an existing hold.") }
        case "timeline delete":
            guard let segment = UUID(uuidString: args[0]) else { throw CLIError.usage("Use the section ID from timeline list.") }
            if !timeline.removeFreezeFrame(segmentID: segment) {
                timeline.rippleDelete = command["keep-gap"] == nil
                guard timeline.delete(segmentID: segment, sourceDuration: sourceDuration) else {
                    throw CLIError.usage("The section cannot be deleted. Keep at least one playable section.")
                }
            }
        case "timeline reset": timeline.reset()
        default: break
        }
        let resolved = if timeline == previous {
            before
        } else if timeline.hasRetimeEdits {
            try await frames.retimedSegments(for: timeline)
        } else {
            timeline.segments(sourceDuration: sourceTime)
        }
        if let freeze, !resolved.contains(where: { $0.id == freeze }) {
            throw CLIError.usage("The hold could not be placed on an original video sample.")
        }
        let duration = resolved.last?.end ?? 0
        let segments: [[String: Any]] = resolved.map { segment in
            let kind = segment.isGap ? "gap" : segment.isFreeze ? "freeze" : "clip"
            let rate = segment.isGap || segment.isFreeze ? 0 : segment.rationalRate?.value ?? 1
            return ["id": segment.id.uuidString, "kind": kind, "rate": rate,
                    "start": segment.start, "end": segment.end,
                    "sourceStart": segment.sourceStart, "sourceEnd": segment.sourceEnd, "isGap": segment.isGap]
        }
        var result: [String: Any] = ["duration": duration, "sourceDuration": sourceDuration,
                                     "sourceFps": await frames.fps, "segments": segments]
        if let newSection { result["splitID"] = newSection.uuidString }
        if let freeze { result["freezeID"] = freeze.uuidString }
        guard id != "timeline list", timeline != previous else { return (result, nil) }
        decision.timeline = timeline
        if var shotGrades = decision.shotGrades, !shotGrades.isEmpty {
            TimelineEdits.syncShotGrades(&shotGrades, from: previous, to: timeline)
            decision.shotGrades = shotGrades.isEmpty ? nil : shotGrades
        }
        state.decisions[video.path] = decision
        state.transport.time = min(state.transport.time, duration)
        return (result, state)
    }

    private static func timelineRate(_ text: String) -> RationalRate? {
        let fraction = text.split(separator: "/", omittingEmptySubsequences: false)
        if fraction.count == 2, let numerator = Int32(fraction[0]), let denominator = Int32(fraction[1]) {
            return RationalRate(numerator: numerator, denominator: denominator)
        }
        let decimal = text.split(separator: ".", omittingEmptySubsequences: false)
        guard decimal.count == 1 || decimal.count == 2 else { return nil }
        var digits = decimal.count == 2 ? String(decimal[1]) : ""
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        while digits.last == "0" { digits.removeLast() }
        guard digits.count <= 9,
              let numerator = Int64(decimal[0] + digits) else { return nil }
        let denominator = (0..<digits.count).reduce(Int64(1)) { value, _ in value * 10 }
        guard numerator > 0 else { return nil }
        var a = numerator
        var b = denominator
        while b != 0 { (a, b) = (b, a % b) }
        guard let reducedNumerator = Int32(exactly: numerator / a),
              let reducedDenominator = Int32(exactly: denominator / a) else { return nil }
        return RationalRate(numerator: reducedNumerator, denominator: reducedDenominator)
    }
}

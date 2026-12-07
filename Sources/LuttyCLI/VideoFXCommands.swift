import Foundation
import LuttyCore

enum VideoFXCommands {
    static func run(_ command: Invocation, state: WorkspaceState) throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        let url = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(url) else {
            throw CLIError.usage("Video FX require a video.")
        }

        var decision = state.decision(file)
        let before = decision.videoFX ?? []
        var spans = before
        var changedSpan: VideoFXSpan?

        switch command.command.id {
        case "fx list":
            return (["file": file, "spans": try json(spans)], nil)

        case "fx add":
            let kind = try parseKind(command.arguments[0])
            let intensity = try command["intensity"].map {
                try command.number($0, in: VideoFXSpan.intensityRange, label: "intensity")
            } ?? 0.6
            let start = try command["start"].map {
                try command.number($0, in: 0...86_400, label: "start")
            }
            let end = try command["end"].map {
                try command.number($0, in: 0...86_400, label: "end")
            }
            let fadeIn = try command["fade-in"].map {
                try command.number($0, in: 0...60, label: "fade-in")
            } ?? 0.25
            let fadeOut = try command["fade-out"].map {
                try command.number($0, in: 0...60, label: "fade-out")
            } ?? 0.25
            let rate = try command["rate"].map {
                try command.number($0, in: VideoFXSpan.rateRange, label: "rate")
            } ?? 1.0
            let blurStyle = try command["blur-style"].map(parseBlurStyle) ?? .gaussian
            let seed: UInt32
            if let rawSeed = command["seed"] {
                guard let parsed = UInt32(rawSeed) else {
                    throw CLIError.usage("seed must be an unsigned 32-bit integer.")
                }
                seed = parsed
            } else {
                seed = 1
            }
            try validateTimeRange(start: start, end: end)
            let span = VideoFXSpan(
                kind: kind,
                enabled: true,
                intensity: intensity,
                rate: rate,
                seed: seed,
                startTime: start,
                endTime: end,
                fadeIn: fadeIn,
                fadeOut: fadeOut,
                blurStyle: blurStyle
            )
            spans.append(span)
            changedSpan = span

        case "fx set":
            let index = try spanIndex(command.arguments[0], in: spans)
            var span = spans[index]
            var updatedAny = false
            if let rawEnabled = command["enabled"] {
                span.enabled = try parseBool(rawEnabled, label: "enabled")
                updatedAny = true
            }
            if let rawIntensity = command["intensity"] {
                span.intensity = try command.number(rawIntensity, in: VideoFXSpan.intensityRange, label: "intensity")
                updatedAny = true
            }
            if let rawStart = command["start"] {
                span.startTime = try parseOptionalTime(rawStart, command: command, label: "start")
                updatedAny = true
            }
            if let rawEnd = command["end"] {
                span.endTime = try parseOptionalTime(rawEnd, command: command, label: "end")
                updatedAny = true
            }
            if let rawFadeIn = command["fade-in"] {
                span.fadeIn = try command.number(rawFadeIn, in: 0...60, label: "fade-in")
                updatedAny = true
            }
            if let rawFadeOut = command["fade-out"] {
                span.fadeOut = try command.number(rawFadeOut, in: 0...60, label: "fade-out")
                updatedAny = true
            }
            if let rawRate = command["rate"] {
                span.rate = try command.number(rawRate, in: VideoFXSpan.rateRange, label: "rate")
                updatedAny = true
            }
            if let rawBlurStyle = command["blur-style"] {
                span.blurStyle = try parseBlurStyle(rawBlurStyle)
                updatedAny = true
            }
            guard updatedAny else {
                throw CLIError.usage("Specify at least one option to update on the video FX span.")
            }
            try validateTimeRange(start: span.startTime, end: span.endTime)
            spans[index] = span
            changedSpan = span

        case "fx remove":
            let index = try spanIndex(command.arguments[0], in: spans)
            spans.remove(at: index)

        case "fx clear":
            spans.removeAll()

        default:
            throw CLIError.usage("Choose a video FX command.")
        }

        var result: [String: Any] = ["file": file, "spans": try json(spans)]
        if let changedSpan {
            result["span"] = try json(changedSpan)
        }
        guard spans != before else { return (result, nil) }
        decision.videoFX = spans.isEmpty ? nil : spans
        var next = state
        next.decisions[file] = decision
        return (result, next)
    }

    private static func spanIndex(_ raw: String, in spans: [VideoFXSpan]) throws -> Int {
        guard let id = UUID(uuidString: raw), let index = spans.firstIndex(where: { $0.id == id }) else {
            throw CLIError.failed("E_FX", "Choose an existing video FX span ID.")
        }
        return index
    }

    private static func validateTimeRange(start: Double?, end: Double?) throws {
        if let start, !start.isFinite || start < 0 {
            throw CLIError.usage("start must be a nonnegative number of seconds.")
        }
        if let end, !end.isFinite || end <= (start ?? 0) {
            throw CLIError.usage("end must be greater than start.")
        }
    }

    private static func parseOptionalTime(_ raw: String, command: Invocation, label: String) throws -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed == "none" || trimmed == "null" {
            return nil
        }
        return try command.number(raw, in: 0...86_400, label: label)
    }

    private static func parseBool(_ raw: String, label: String) throws -> Bool {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "on", "1": return true
        case "false", "off", "0": return false
        default: throw CLIError.usage("\(label) must be true or false.")
        }
    }

    private static func parseKind(_ raw: String) throws -> VideoFXKind {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "camera-shake", "camerashake": return .cameraShake
        case "zoom-pulse", "zoompulse": return .zoomPulse
        case "light-leak", "lightleak": return .lightLeak
        case "prism-split", "prismsplit": return .prismSplit
        case "blur": return .blur
        case "vhs-retro", "vhsretro": return .vhsRetro
        case "glitch": return .glitch
        case "glow-pulse", "glowpulse": return .glowPulse
        case "freeze-pop", "freezepop": return .freezePop
        default:
            throw CLIError.usage("FX kind must be one of camera-shake, zoom-pulse, light-leak, prism-split, blur, vhs-retro, glitch, glow-pulse, freeze-pop.")
        }
    }

    private static func parseBlurStyle(_ raw: String) throws -> VideoBlurStyle {
        guard let style = VideoBlurStyle(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
            throw CLIError.usage("Blur style must be one of gaussian, directional, radial.")
        }
        return style
    }
}
